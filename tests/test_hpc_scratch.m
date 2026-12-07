classdef test_hpc_scratch < matlab.unittest.TestCase
% TEST_HPC_SCRATCH  Unit tests for functions/hpc/hpc_scratch_setup and hpc_scratch_finalize
%
% A scheduler job is faked by setting SLURM_JOB_ID and pointing TMPDIR at a
% temporary folder, so no cluster is required.
%
%   Run with:   results = runtests('tests/test_hpc_scratch.m');

    properties
        Root         % temporary root created per test
        Scratch      % fake node-local scratch ($TMPDIR)
        Parameters   % minimal PRESTUS parameters struct
        OrigEnv      % environment variables before the test
    end

    properties (Constant)
        EnvVars = {'SLURM_JOB_ID', 'SLURM_JOB_NAME', 'PBS_JOBID', 'PRESTUS_SCRATCH', ...
                   'PRESTUS_SCRATCH_BASE', 'SLURM_TMPDIR', 'TMPDIR', 'USER'};
    end

    methods (TestMethodSetup)

        function setup(tc)
            tc.OrigEnv = cellfun(@getenv, tc.EnvVars, 'UniformOutput', false);
            for k = 1:numel(tc.EnvVars), setenv(tc.EnvVars{k}, ''); end

            tc.Root    = tempname;
            tc.Scratch = fullfile(tc.Root, 'scratch');
            mkdir(tc.Scratch);
            mkdir(fullfile(tc.Root, 'out', 'cache'));

            tc.Parameters.subject_id        = 1;
            tc.Parameters.io.output_affix   = '';
            tc.Parameters.io.dir_cache      = fullfile(tc.Root, 'out', 'cache');
            tc.Parameters.hpc.tmp_gb        = 50;
            tc.Parameters.hpc.scratch_dir   = 'auto';
            tc.Parameters.hpc.scratch_cache = 1;
            tc.Parameters.simulation.debug  = 0;
        end

    end

    methods (TestMethodTeardown)

        function teardown(tc)
            for k = 1:numel(tc.EnvVars), setenv(tc.EnvVars{k}, tc.OrigEnv{k}); end
            if isfolder(tc.Root), rmdir(tc.Root, 's'); end
        end

    end

    methods (Access = private)

        function fake_job(tc)
            setenv('SLURM_JOB_ID', '12345');
            setenv('TMPDIR', tc.Scratch);
        end

        function base = fake_user_scratch(tc, make_user_dir)
            % <Root>/base stands in for /scratch; user 'marwim', job 'PS_sub-001'
            base = fullfile(tc.Root, 'base');
            mkdir(base);
            if make_user_dir, mkdir(fullfile(base, 'marwim')); end
            setenv('PRESTUS_SCRATCH_BASE', base);
            setenv('USER', 'marwim');
            setenv('SLURM_JOB_NAME', 'PS_sub-001');
        end

    end

    methods (Test)

        function inactive_outside_job(tc)
            setenv('TMPDIR', tc.Scratch);
            [p, cleanup] = hpc_scratch_setup(tc.Parameters, struct());
            tc.verifyEmpty(cleanup);
            tc.verifyFalse(isfield(p.io, 'dir_scratch'));
            tc.verifyEqual(p.io.dir_cache, tc.Parameters.io.dir_cache);
        end

        function inactive_in_pbs_job(tc)
            setenv('PBS_JOBID', '678.server');
            setenv('TMPDIR', tc.Scratch);
            [p, cleanup] = hpc_scratch_setup(tc.Parameters, struct());
            tc.verifyEmpty(cleanup);
            tc.verifyFalse(isfield(p.io, 'dir_scratch'));
        end

        function on_by_default_in_config(tc)
            cfg = yaml.loadFile(fullfile(fileparts(fileparts(mfilename('fullpath'))), ...
                'config', 'config_default.yaml'));
            tc.verifyEqual(double(cfg.hpc.tmp_gb), 50);
            tc.verifyEqual(double(cfg.hpc.scratch_cache), 1);
        end

        function inactive_when_tmp_gb_zero(tc)
            tc.fake_job();
            tc.Parameters.hpc.tmp_gb = 0;
            [p, cleanup] = hpc_scratch_setup(tc.Parameters, struct());
            tc.verifyEmpty(cleanup);
            tc.verifyFalse(isfield(p.io, 'dir_scratch'));
        end

        function h5_and_cache_on_scratch(tc)
            tc.fake_job();
            [p, cleanup] = hpc_scratch_setup(tc.Parameters, struct()); %#ok<ASGLU>
            expected = fullfile(tc.Scratch, 'prestus_12345', 'sub-001');
            tc.verifyEqual(p.io.dir_scratch, expected);
            tc.verifyEqual(p.io.dir_cache, fullfile(expected, 'cache'));
            tc.verifyEqual(p.io.dir_cache_shared, tc.Parameters.io.dir_cache);
            tc.verifyTrue(isfolder(p.io.dir_cache));
        end

        function scratch_cache_off_keeps_shared_cache(tc)
            tc.fake_job();
            tc.Parameters.hpc.scratch_cache = 0;
            [p, cleanup] = hpc_scratch_setup(tc.Parameters, struct()); %#ok<ASGLU>
            tc.verifyTrue(startsWith(p.io.dir_scratch, tc.Scratch));
            tc.verifyEqual(p.io.dir_cache, tc.Parameters.io.dir_cache);
            tc.verifyFalse(isfield(p.io, 'dir_cache_shared'));
        end

        function sequential_run_keeps_shared_cache(tc)
            tc.fake_job();
            opts.sequential_configs = struct('seq1', struct());
            [p, cleanup] = hpc_scratch_setup(tc.Parameters, opts); %#ok<ASGLU>
            tc.verifyEqual(p.io.dir_cache, tc.Parameters.io.dir_cache);
            [p, cleanup2] = hpc_scratch_setup(tc.Parameters, struct('is_sequential_run', true)); %#ok<ASGLU>
            tc.verifyEqual(p.io.dir_cache, tc.Parameters.io.dir_cache);
        end

        function explicit_scratch_dir_expands_env(tc)
            tc.fake_job();
            setenv('PRESTUS_SCRATCH', fullfile(tc.Root, 'other'));
            tc.Parameters.hpc.scratch_dir = '${PRESTUS_SCRATCH}';
            [p, cleanup] = hpc_scratch_setup(tc.Parameters, struct()); %#ok<ASGLU>
            tc.verifyTrue(startsWith(p.io.dir_scratch, fullfile(tc.Root, 'other')));
        end

        function explicit_scratch_dir_with_unset_var_falls_back(tc)
            tc.fake_job();
            tc.Parameters.hpc.scratch_dir = fullfile(tc.Root, '${PRESTUS_UNSET_VAR}');
            [p, cleanup] = tc.verifyWarning(@() hpc_scratch_setup(tc.Parameters, struct()), ...
                'prestus:scratch'); %#ok<ASGLU>
            tc.verifyFalse(isfield(p.io, 'dir_scratch'));
            tc.verifyEqual(p.io.dir_cache, tc.Parameters.io.dir_cache);
        end

        function auto_creates_job_name_folder(tc)
            tc.fake_job();
            base = tc.fake_user_scratch(true);
            job_dir = fullfile(base, 'marwim', 'PS_sub-001');
            [p, cleanup] = hpc_scratch_setup(tc.Parameters, struct());
            tc.verifyEqual(p.io.dir_scratch, fullfile(job_dir, 'prestus_12345', 'sub-001'));
            delete(cleanup);
            tc.verifyFalse(isfolder(job_dir));                  % created by PRESTUS -> removed
            tc.verifyTrue(isfolder(fullfile(base, 'marwim')));  % user scratch untouched
        end

        function existing_job_folder_is_kept(tc)
            tc.fake_job();
            base = tc.fake_user_scratch(true);
            job_dir = fullfile(base, 'marwim', 'PS_sub-001');
            mkdir(job_dir);
            [p, cleanup] = hpc_scratch_setup(tc.Parameters, struct());
            tc.verifyTrue(startsWith(p.io.dir_scratch, job_dir));
            delete(cleanup);
            tc.verifyTrue(isfolder(job_dir));                   % not ours -> kept
        end

        function no_user_scratch_falls_back_to_tmpdir(tc)
            tc.fake_job();
            base = tc.fake_user_scratch(false);
            [p, cleanup] = hpc_scratch_setup(tc.Parameters, struct()); %#ok<ASGLU>
            tc.verifyTrue(startsWith(p.io.dir_scratch, tc.Scratch));
            tc.verifyFalse(isfolder(fullfile(base, 'marwim')));
        end

        function finalize_discards_cache(tc)
            tc.fake_job();
            [p, cleanup] = hpc_scratch_setup(tc.Parameters, struct());
            write_file(fullfile(p.io.dir_cache, 'grid.mat'));
            write_file(fullfile(p.io.dir_scratch, 'kwave_sub-001_input.h5'));
            delete(cleanup);
            tc.verifyFalse(isfolder(p.io.dir_scratch));
            tc.verifyFalse(isfile(fullfile(tc.Parameters.io.dir_cache, 'grid.mat')));
        end

        function debug_keeps_shared_cache(tc)
            tc.fake_job();
            tc.Parameters.simulation.debug = 1;
            [p, cleanup] = hpc_scratch_setup(tc.Parameters, struct());
            tc.verifyEqual(p.io.dir_cache, tc.Parameters.io.dir_cache);
            tc.verifyTrue(startsWith(p.io.dir_scratch, tc.Scratch));   % .h5 still on scratch
            write_file(fullfile(p.io.dir_cache, 'grid.mat'));
            delete(cleanup);
            tc.verifyFalse(isfolder(p.io.dir_scratch));
            tc.verifyTrue(isfile(fullfile(tc.Parameters.io.dir_cache, 'grid.mat')));
        end

        function nested_call_does_not_own_dir(tc)
            tc.fake_job();
            [p, outer] = hpc_scratch_setup(tc.Parameters, struct());
            [p2, inner] = hpc_scratch_setup(tc.Parameters, struct());
            tc.verifyEmpty(inner);
            tc.verifyEqual(p2.io.dir_scratch, p.io.dir_scratch);
            tc.verifyTrue(isfolder(p.io.dir_scratch));
            delete(outer);
            tc.verifyFalse(isfolder(p.io.dir_scratch));
        end

    end

end

function write_file(f)
    fid = fopen(f, 'w');
    fprintf(fid, 'x');
    fclose(fid);
end
