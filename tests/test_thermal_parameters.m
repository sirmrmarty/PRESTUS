classdef test_thermal_parameters < matlab.unittest.TestCase
% TEST_THERMAL_PARAMETERS  Unit tests for thermal_parameters()
%
%   Run with:   results = runtests('tests/test_thermal_parameters.m');

    methods (TestMethodSetup)
        function setup(tc)
            % Minimal valid timing struct used as base for all tests
            tc.base = struct();
            tc.base.timing.pd              = 0.02;    % 20 ms pulse
            tc.base.timing.pri             = 0.1;     % 100 ms PRI  → DC = 0.2
            tc.base.timing.ptd             = 1.0;     % 1 s pulse train
            tc.base.timing.pt_timestep     = 0.02;
            tc.base.timing.ptri            = 2.0;     % 2 s PTRI
            tc.base.timing.ptrd            = 10.0;    % 10 s total
            tc.base.timing.post_pt_timestep = 1.0;
            tc.base.timing.post_ptri_dur   = 0.0;
            tc.base.timing.equal_step_duration = 0;
            tc.base.modules.run_heating_sims = 1;
            tc.base.thermal = struct();  % thermal_parameters also reads parameters.thermal
        end
    end

    properties
        base  % base parameter struct
    end

    methods (Test, TestTags = {'duty_cycle'})

        function test_duty_cycle(tc)
            p = thermal_parameters(tc.base, true);
            tc.verifyEqual(p.dc, tc.base.timing.pd / tc.base.timing.pri, 'AbsTol', 1e-10);
        end

        function test_prf(tc)
            p = thermal_parameters(tc.base, true);
            tc.verifyEqual(p.prf, 1 / tc.base.timing.pri, 'AbsTol', 1e-10);
        end

    end

    methods (Test, TestTags = {'pulse_counts'})

        function test_pulses_per_train(tc)
            p = thermal_parameters(tc.base, true);
            expected = round(tc.base.timing.ptd / tc.base.timing.pri);
            tc.verifyEqual(p.n_pulses_per_pt, expected);
        end

        function test_ptri_repetitions(tc)
            p = thermal_parameters(tc.base, true);
            expected_reps = round(tc.base.timing.ptrd / tc.base.timing.ptri);
            tc.verifyEqual(p.n_ptri_reps, expected_reps);
        end

    end

    methods (Test, TestTags = {'step_counts'})

        function test_on_off_steps_sum_to_pri(tc)
            % ON + OFF step durations should sum to PRI within one pulse
            p = thermal_parameters(tc.base, true);
            on_dur  = p.pt_on_steps_n  * p.pt_on_steps_dur;
            off_dur = p.pt_off_steps_n * p.pt_off_steps_dur;
            tc.verifyEqual(on_dur + off_dur, tc.base.timing.pri, 'AbsTol', 1e-9);
        end

    end

    methods (Test, TestTags = {'validation'})

        function test_non_integer_pulses_per_train_errors(tc)
            p = tc.base;
            p.timing.ptd = 0.15;  % 0.15 / 0.1 = 1.5 → not integer
            tc.verifyError(@() thermal_parameters(p, true), '');
        end

        function test_pd_longer_than_pri_errors(tc)
            p = tc.base;
            p.timing.pd = 0.2;  % > pri = 0.1 → negative OFF time
            tc.verifyError(@() thermal_parameters(p, true), 'PRESTUS:thermal:timing');
        end

        function test_zero_pd_errors(tc)
            p = tc.base;
            p.timing.pd = 0;  % config default: timing not set
            tc.verifyError(@() thermal_parameters(p, true), 'PRESTUS:thermal:timing');
        end

        function test_ptd_longer_than_ptri_errors(tc)
            p = tc.base;
            p.timing.ptd = 3.0;  % > ptri = 2
            tc.verifyError(@() thermal_parameters(p, true), 'PRESTUS:thermal:timing');
        end

    end

    methods (Test, TestTags = {'ramp'})

        function test_no_ramp_is_single_unit_segment(tc)
            % Default (no ramp fields) must reproduce the rectangular schedule
            p = thermal_parameters(tc.base, true);
            tc.verifyEqual(p.pt_on_segments, [p.pt_on_steps_n, p.pt_on_steps_dur, 1]);
            tc.verifyEqual(p.ramp_eta, 1, 'AbsTol', 1e-12);
            tc.verifyEqual(p.dc_eff, p.dc, 'AbsTol', 1e-12);
        end

        function test_segments_sum_to_pd(tc)
            for shape = {'linear', 'tukey', 'sigmoid'}
                b = tc.base;
                b.timing.ramp_shape = shape{1};
                b.timing.ramp_dur   = 0.005;
                p = thermal_parameters(b, true);
                seg = p.pt_on_segments;
                tc.verifyEqual(sum(seg(:,1) .* seg(:,2)), b.timing.pd, 'AbsTol', 1e-12, shape{1});
                tc.verifyTrue(all(seg(:,3) >= 0 & seg(:,3) <= 1), shape{1});
            end
        end

        function test_eta_matches_analytic(tc)
            b = tc.base;
            b.timing.ramp_dur = 0.005;
            tr = b.timing.ramp_dur; pd = b.timing.pd;

            b.timing.ramp_shape = 'linear';
            tc.verifyEqual(thermal_parameters(b, true).ramp_eta, 1 - 4*tr/(3*pd), 'AbsTol', 1e-6);

            b.timing.ramp_shape = 'tukey';
            tc.verifyEqual(thermal_parameters(b, true).ramp_eta, 1 - 5*tr/(4*pd), 'AbsTol', 1e-6);

            b.timing.ramp_shape = 'sigmoid';
            eta = thermal_parameters(b, true).ramp_eta;
            tc.verifyGreaterThan(eta, 0);
            tc.verifyLessThan(eta, 1);
        end

        function test_full_ramp_has_no_plateau(tc)
            % 2*ramp_dur == pd: triangle/cosine pulse, no plateau segment
            b = tc.base;
            b.timing.ramp_dur = b.timing.pd / 2;
            p = thermal_parameters(b, true);
            tc.verifyEqual(size(p.pt_on_segments, 1), 20);
            tc.verifyEqual(p.ramp_eta, 1/3, 'AbsTol', 1e-6);
        end

        function test_equal_step_duration_with_ramp(tc)
            b = tc.base;
            b.timing.equal_step_duration = 1;
            b.timing.pt_timestep = 0.005;
            b.timing.ramp_dur = 0.004;
            p = thermal_parameters(b, true);
            seg = p.pt_on_segments;
            tc.verifyEqual(sum(seg(:,1) .* seg(:,2)), b.timing.pd, 'AbsTol', 1e-12);
        end

        function test_ramp_too_long_errors(tc)
            b = tc.base;
            b.timing.ramp_dur = 0.011;  % 2*0.011 > pd = 0.02
            tc.verifyError(@() thermal_parameters(b, true), 'PRESTUS:thermal:ramp');
        end

        function test_unknown_shape_errors(tc)
            b = tc.base;
            b.timing.ramp_dur   = 0.005;
            b.timing.ramp_shape = 'gaussian';
            tc.verifyError(@() thermal_parameters(b, true), 'PRESTUS:thermal:ramp');
        end

    end

    methods (Test, TestTags = {'pri_list'})

        function test_constant_pri_list_matches_regular(tc)
            reg = thermal_parameters(tc.base, true);
            b = tc.base;
            b.timing.pri_list = repmat(b.timing.pri, 10, 1);   % ptd = 1 s = 10 x 0.1
            p = thermal_parameters(b, true);
            tc.verifyEqual(p.n_pulses_per_pt, reg.n_pulses_per_pt);
            tc.verifyEqual(p.dc, reg.dc, 'AbsTol', 1e-12);
            tc.verifyEqual(p.pt_off_dur_list, repmat(reg.pt_off_steps_dur, 10, 1), 'AbsTol', 1e-12);
        end

        function test_irregular_pri_list(tc)
            b = tc.base;
            b.timing.pri_list = [0.05 0.15 0.08 0.12 0.1 0.1 0.2 0.1 0.04 0.06];  % sum 1 s, mean 0.1
            p = thermal_parameters(b, true);
            tc.verifyEqual(p.n_pulses_per_pt, 10);
            tc.verifyEqual(p.pri, 0.1, 'AbsTol', 1e-12);
            tc.verifyEqual(sum(p.pt_off_dur_list + b.timing.pd), b.timing.ptd, 'AbsTol', 1e-12);
        end

        function test_pri_list_sum_must_equal_ptd(tc)
            b = tc.base;
            b.timing.pri_list = repmat(0.1, 9, 1);   % 0.9 s ~= ptd 1 s
            tc.verifyError(@() thermal_parameters(b, true), 'PRESTUS:thermal:timing');
        end

        function test_pri_list_entry_below_pd_errors(tc)
            b = tc.base;
            b.timing.pri_list = [0.01; repmat(0.11, 9, 1)];   % sum 1 s, first gap < pd 0.02
            tc.verifyError(@() thermal_parameters(b, true), 'PRESTUS:thermal:timing');
        end

    end

end
