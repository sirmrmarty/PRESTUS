classdef test_reports < matlab.unittest.TestCase
% TEST_REPORTS  Unit/smoke tests for the HTML report generators.
%
%   Covers the report enhancements: the new safety metrics (TIC, ΔT-from-37),
%   the per-dimension image fix, the embedded config dump, and end-to-end
%   generation of both the per-subject and group reports from synthetic data
%   (no MRI / SimNIBS / GPU). The generators are pure HTML string builders
%   wrapped in per-section try/catch, so a successful run is asserted by the
%   absence of any "Section failed" marker plus the presence of the new
%   feature markup.
%
%   Run with:  results = runtests('tests/test_reports.m');

    properties
        tmp   % per-test temporary output directory
    end

    methods (TestMethodSetup)
        function setup(tc)
            tc.tmp = fullfile(tempdir, 'prestus_report_unittest');
            if exist(tc.tmp, 'dir'); rmdir(tc.tmp, 's'); end
            mkdir(tc.tmp);
        end
    end

    methods (TestMethodTeardown)
        function teardown(tc)
            if exist(tc.tmp, 'dir'); rmdir(tc.tmp, 's'); end
        end
    end

    methods (Test, TestTags = {'reports'})

        function test_risk_limits_has_new_metrics(tc)
            L = get_risk_limits(true);
            for f = {'riseT37_brain', 'riseT37_skull', 'riseT37_skin', 'TIC'}
                tc.verifyTrue(isfield(L, f{1}), sprintf('limit %s missing', f{1}));
            end
            tc.verifyEqual(L.riseT37_skull.limit, 2.0, 'AbsTol', 1e-9);
            tc.verifyTrue(isinf(L.TIC.limit), 'TIC should be informational (Inf limit)');
        end

        function test_risk_limits_mi_and_pressure(tc)
            % Skull/skin MI are CSV-only; peak pressure has no ITRUSST limit.
            for layered = [true false]
                L = get_risk_limits(layered);
                tc.verifyFalse(isfield(L, 'MI_skull'), 'MI_skull must not be reported');
                tc.verifyFalse(isfield(L, 'MI_skin'),  'MI_skin must not be reported');
                tc.verifyTrue(isfield(L, 'MI_tc'));
                tc.verifyTrue(isinf(L.Psptp.limit), 'Psptp should be informational (Inf limit)');
            end
            tc.verifyTrue(isfield(get_risk_limits(true), 'MI_brain'));
        end

        function test_compute_tic_valid(tc)
            tr = local_transducer();
            p  = struct('timing', struct('pd', 0.02, 'pri', 0.1));
            [v, info] = compute_tic(p, tr, 20);
            tc.verifyTrue(isfinite(v) && v > 0, 'TIC should be finite and positive');
            tc.verifyEqual(info.duty_cycle, 0.2, 'AbsTol', 1e-9);
            tc.verifyTrue(isfinite(info.Deq_cm) && info.Deq_cm > 0);
        end

        function test_compute_tic_source_model(tc)
            % With elem_amp, W0 comes from the source intensity; it must sit
            % well below the focal-Isppa upper bound for the same inputs.
            tr = local_transducer();
            p  = struct('timing', struct('pd', 0.02, 'pri', 0.1, 'ptd', 0.4, 'ptri', 0.8));
            [v, info] = compute_tic(p, tr, 20);
            tc.verifyTrue(contains(info.note, 'source intensity'), info.note);
            tc.verifyEqual(info.duty_cycle, 0.2 * 0.5, 'AbsTol', 1e-12);
            % hand check: ring areas x p^2/(2 rho c) x duty
            g = tr.annular; rho = 994; c = 1500;
            A = pi/4 * (g.elem_od_mm.^2 - g.elem_id_mm.^2) * 1e-6;
            W0_mW = sum(g.elem_amp^2 / (2*rho*c) * A) * 0.1 * 1000;
            tc.verifyEqual(info.W0_mW, W0_mW, 'RelTol', 1e-9);
            tc.verifyEqual(v, W0_mW / (40 * max(g.elem_od_mm) / 10), 'RelTol', 1e-9);
            tr2 = rmfield_nested(tr);
            v_fallback = compute_tic(p, tr2, 20);
            tc.verifyLessThan(v, v_fallback);
        end

        function test_compute_tic_fallback_without_amp(tc)
            tr = rmfield_nested(local_transducer());
            p  = struct('timing', struct('pd', 0.02, 'pri', 0.1));
            [v, info] = compute_tic(p, tr, 20);
            tc.verifyTrue(isfinite(v) && v > 0);
            tc.verifyTrue(contains(info.note, 'fallback'), info.note);
        end

        function test_compute_tic_missing_aperture_is_nan(tc)
            tr = struct('type', 'annular', 'annular', struct('curv_radius_mm', 63));
            p  = struct('timing', struct('pd', 0.02, 'pri', 0.1));
            v  = compute_tic(p, tr, 20);
            tc.verifyTrue(isnan(v), 'TIC should be NaN when aperture is unavailable');
        end

        function test_embed_image_dims_finds_slices(tc)
            base = 'sub-001_layered_maxT';
            suffix = '_test';
            for d = {'_x', '_y', '_z'}
                imwrite(uint8(zeros(4, 4, 3)), fullfile(tc.tmp, [base d{1} suffix '.png']));
            end
            html = html_utils.embed_image_dims(tc.tmp, base, suffix, 'alt', 'cap');
            tc.verifyEqual(numel(strfind(html, '<figure ')), 3, 'should embed all three slice images');
            tc.verifyTrue(contains(html, ['data-file="' base '_y' suffix '.png"']), 'figure should carry its filename');
        end

        function test_embed_image_dims_no_dim_file(tc)
            base = 'sub-001_layered_maxT';
            suffix = '_test';
            imwrite(uint8(zeros(4, 4, 3)), fullfile(tc.tmp, [base suffix '.png']));
            html = html_utils.embed_image_dims(tc.tmp, base, suffix, 'alt', 'cap');
            tc.verifyEqual(numel(strfind(html, '<figure ')), 1, '2D no-dim file should embed once');
        end

        function test_subject_report_debug_section(tc)
            % io.dir_debug (not io.debug_dir) must be honoured, else the
            % section always said "Debug directory not found".
            p = local_make_subject_params(tc.tmp);
            p.simulation.debug = 1;
            mkdir(fullfile(tc.tmp, 'debug', 'preproc'));
            imwrite(uint8(zeros(4, 4, 3)), fullfile(tc.tmp, 'debug', 'preproc', 'sub-601_t1_skin_skull_test.png'));
            txt = fileread(generate_simulation_report(p));
            tc.verifyTrue(contains(txt, 'data-file="sub-601_t1_skin_skull_test.png"'), 'debug plot not found');
            tc.verifyFalse(contains(txt, 'Debug directory not found'));
        end

        function test_config_dump_prunes_large_arrays(tc)
            p = struct('a', 1, 'big', rand(200, 1), 'nested', struct('b', 'hello'));
            html = build_config_dump(p);
            tc.verifyTrue(~isempty(html));
            tc.verifyTrue(~isempty(strfind(html, 'pruned')), 'large array should be pruned'); %#ok<STREMP>
        end

        function test_subject_report_generates(tc)
            p = local_make_subject_params(tc.tmp);
            rp = generate_simulation_report(p);
            tc.verifyTrue(~isempty(rp) && isfile(rp), 'no report produced');
            txt = fileread(rp);
            tc.verifyEqual(numel(strfind(txt, 'Section failed')), 0, 'a section builder errored');
            for m = {'<!DOCTYPE html>', 'id="safety"', 'id="other"', 'Mechanical', 'class="verdict', ...
                     'Cranial TI (TIC)', 'EP-to-focus', 'config-dump', 'theme-btn', ...
                     'id="lb-dl"', 'dlb.className="dl"', 'svg.chart'}
                tc.verifyTrue(~isempty(strfind(txt, m{1})), sprintf('missing %s', m{1})); %#ok<STREMP>
            end
            % Structural split: an MI tile sits in the Safety section, TIC in Other.
            iSafety = strfind(txt, 'id="safety"'); iOther = strfind(txt, 'id="other"');
            iMI = strfind(txt, 'MI (transcranial)'); iTIC = strfind(txt, 'Cranial TI (TIC)');
            tc.verifyTrue(iMI(1) > iSafety(1) && iMI(1) < iOther(1), 'MI should be in the Safety section');
            tc.verifyTrue(iTIC(1) > iOther(1), 'TIC should be in the Other section');
            local_verify_no_skull_skin_mi(tc, txt);
            % Max pressure is informational: Other section, shown in MPa, not in the verdict.
            iP = strfind(txt, 'Max pressure');
            tc.verifyTrue(~isempty(iP) && iP(1) > iOther(1), 'Max pressure should be in the Other section');
            tc.verifyTrue(contains(txt, 'MPa'), 'Max pressure should be displayed in MPa');
            tc.verifyTrue(contains(txt, 'class="verdict pass"'), 'Psptp > 2 MPa must not fail the verdict');
        end

        function test_water_thermal_report_has_no_failed_section(tc)
            % Water runs with heating: the Thermal Results section used an
            % undefined 'limits' variable and always failed.
            p = local_make_subject_params(tc.tmp);
            p.simulation.medium = 'water';
            txt = fileread(generate_simulation_report(p));
            tc.verifyEqual(numel(strfind(txt, 'Section failed')), 0, 'a section builder errored');
            tc.verifyTrue(contains(txt, 'id="thermal"'), 'thermal section missing');
        end

        function test_subject_report_protocol_section(tc)
            % Timing is read from parameters.timing (not .thermal) and the
            % protocol section lists timing, ramp and drive settings.
            p = local_make_subject_params(tc.tmp);
            txt = fileread(generate_simulation_report(p));
            tc.verifyEqual(numel(strfind(txt, 'Section failed')), 0, 'a section builder errored');
            tc.verifyTrue(contains(txt, 'id="protocol"'), 'protocol section missing');
            tc.verifyTrue(contains(txt, 'href="#protocol"'), 'protocol TOC link missing');
            tc.verifyFalse(contains(txt, 'Pulse timing parameters were not fully specified'), ...
                'methods text must read timing from parameters.timing');
            tc.verifyFalse(contains(txt, 'Derived timing unavailable'), 'thermal_parameters failed on the fixture');
            for m = {'<td>20 ms</td>', '<td>100 ms</td>', '<td>10 Hz</td>', 'tukey, 5 ms per edge', ...
                     '<td>0.6875</td>', 'Total pulses</th><td>4</td>', '<td>106000 Pa</td>', ...
                     'Time-averaged acoustic power W0', 'ISPTA (derived'}
                tc.verifyTrue(contains(txt, m{1}), sprintf('protocol section missing %s', m{1}));
            end
        end

        function test_group_report_generates_and_flags(tc)
            ids = local_make_group_dir(tc.tmp);
            % 3D runs save intensity/maxT as per-slice files; the cards must find them
            img = fullfile(tc.tmp, 'sub-601', 'img'); mkdir(img);
            for f = {'intensity_y', 'maxT_y'}
                imwrite(uint8(zeros(4, 4, 3)), fullfile(img, ['sub-601_layered_' f{1} '_test.png']));
            end
            p = struct('path', struct('sim', tc.tmp), ...
                       'simulation', struct('medium', 'layered'), ...
                       'io', struct('output_affix', '_test'), ...
                       'modules', struct('run_heating_sims', 1));
            rp = generate_group_report(p, ids);
            tc.verifyTrue(~isempty(rp) && isfile(rp), 'no group report produced');
            txt = fileread(rp);
            tc.verifyEqual(numel(strfind(txt, 'Section failed')), 0, 'a section builder errored');
            tc.verifyTrue(~isempty(strfind(txt, 'Data Analysis')), 'analysis section missing'); %#ok<STREMP>
            tc.verifyTrue(~isempty(strfind(txt, 'PRESTUS_SUBJECTS')), 'analysis payload missing'); %#ok<STREMP>
            tc.verifyTrue(contains(txt, 'id="an-plot" class="chart"'), 'analysis chart must be exportable');
            tc.verifyTrue(contains(txt, 'data-file="sub-601_layered_maxT_y_test.png"'), 'maxT slice not found in card');
            tc.verifyTrue(contains(txt, 'data-file="sub-601_layered_intensity_y_test.png"'), 'intensity slice not found in card');
            tc.verifyEqual(numel(strfind(txt, 'class="exceed"')), 1, 'exactly one subject should be flagged');
            % Structural split: Safety dashboard vs Other-metrics section.
            tc.verifyTrue(~isempty(strfind(txt, 'id="other-group"')), 'Other metrics section missing'); %#ok<STREMP>
            iDash = strfind(txt, 'id="dashboard"'); iOther = strfind(txt, 'id="other-group"');
            iMI = strfind(txt, 'MI (transcranial)'); iTIC = strfind(txt, 'Cranial TI (TIC)');
            tc.verifyTrue(iMI(1) > iDash(1) && iMI(1) < iOther(1), 'MI should be in the Safety dashboard');
            tc.verifyTrue(iTIC(1) > iOther(1), 'TIC should be in the Other section');
            local_verify_no_skull_skin_mi(tc, txt);
        end

    end
end

% =========================================================================
%  Local helpers
% =========================================================================
function tr = local_transducer()
    tr = struct('type', 'annular', 'name', 'CTX-500-026', 'freq_hz', 5e5);
    tr.annular = struct('elem_n', 4, 'curv_radius_mm', 63.2, 'elem_amp', 1.06e5, ...
        'elem_od_mm', [0 33.02 46.23 56.08], 'dist_geom_ep_mm', 51, 'elem_id_mm', [0 30 43 53]);
end

function row = local_csv_row(id, riseT_skull)
% One synthetic per-subject CSV row with the full safety-metric column set.
    row = table();
    row.subject_id = id; row.freq_Hz = 5e5;
    row.Isppa = 22.1; row.Ipa_target = 19.8;
    row.real_focal_distance_mm = 64.2; row.ep_focal_distance_mm = 12.8; row.ep_offset_mm = 51;
    row.MI_tc = 0.74; row.MI_brain = 0.71; row.MI_skull = 0.95; row.MI_skin = 0.42; row.TIC = 0.83;
    row.Psptp = 2.5e6;   % above the old 2 MPa threshold: must stay informational
    row.Isppa_brain = 21.4; row.Isppa_skull = 9.8; row.Isppa_skin = 9.0;
    row.maxT_skull = 38.8; row.maxT_brain = 38.2; row.maxT_skin = 37.4;
    row.riseT_skull = riseT_skull; row.riseT_brain = 1.2; row.riseT_skin = 0.4;
    row.riseT37_skull = riseT_skull; row.riseT37_brain = 1.2; row.riseT37_skin = 0.4;
    row.CEM43_skull = 11.4; row.CEM43_brain = 0.8; row.CEM43_skin = 5.9;
    row.CEM43iso_skull = 12; row.CEM43iso_brain = 0.9; row.CEM43iso_skin = 6;
end

function local_verify_no_skull_skin_mi(tc, txt)
% The CSV carries MI_skull / MI_skin, but no HTML surface may show them.
    for m = {'MI_skull', 'MI_skin', 'MI (skull)', 'MI (skin)'}
        tc.verifyFalse(contains(txt, m{1}), sprintf('report must not contain %s', m{1}));
    end
end

function tr = rmfield_nested(tr)
% Transducer without elem_amp (forces the compute_tic Isppa fallback).
    tr.annular = rmfield(tr.annular, 'elem_amp');
end

function p = local_make_subject_params(out)
    csv = fullfile(out, 'sub-601_layered_test.csv');
    writetable(local_csv_row(601, 1.9), csv);

    p = struct();
    p.subject_id = 601;
    p.simulation = struct('medium', 'layered', 'debug', 0, 'code_type', 'matlab_gpu');
    p.io = struct('output_affix', '_test', 'dir_output', out, 'filename_table', csv);
    p.modules = struct('run_source_setup', 1, 'run_acoustic_sims', 1, 'run_heating_sims', 1, ...
        'run_posthoc_water_sims', 0, 'generate_report', 1);
    p.thermal = struct('cem43_iso', 1);   % timing lives in p.timing, as in the configs
    p.thermal.temp_0 = struct('brain', 37, 'skull', 37, 'skin', 35.5);
    p.transducer = local_transducer();
    p.transducer.trans_pos = [100 100 30];
    p.transducer.focus_pos = [100 100 130];
    p.grid = struct('resolution_mm', 0.5, 'n_dims', 3, 'default_dims', [201 201 201], 'pml_size', 10, 'dims', [201 201 201]);
    p.timing = struct('pd', 0.02, 'pri', 0.1, 'dc', 0.2, 'ptd', 0.4, 'ptri', 0.8, 'ptrd', 0.8, ...
        'post_ptri_dur', 1, 'pt_timestep', 0.02, 'post_pt_timestep', 0.2, 'equal_step_duration', 0, ...
        'ramp_shape', 'tukey', 'ramp_dur', 0.005);
    p.analysis = struct('focus_area_radius', 5);
    p.layers = struct('skin', 1, 'skull', 2, 'brain', 3);
    p.medium_properties = struct();
    p.medium_properties.skin  = struct('sound_speed', 1610, 'density', 1090, 'thermal_conductivity', 0.4, 'specific_heat', 3500);
    p.medium_properties.skull = struct('sound_speed', 2800, 'density', 1900, 'thermal_conductivity', 0.32, 'specific_heat', 1300);
    p.medium_properties.brain = struct('sound_speed', 1560, 'density', 1040, 'thermal_conductivity', 0.51, 'specific_heat', 3630);
    p.pct = struct('enabled', 0);
end

function ids = local_make_group_dir(sim)
    ids = [601, 998, 11];           % sub-998 exceeds (riseT_skull = 2.3 > 2.0)
    rises = [1.9, 2.3, 1.4];
    for k = 1:numel(ids)
        d = fullfile(sim, sprintf('sub-%03d', ids(k)));
        if ~exist(d, 'dir'); mkdir(d); end
        row = local_csv_row(ids(k), rises(k));
        writetable(row, fullfile(d, sprintf('sub-%03d_layered_test.csv', ids(k))));
    end
end
