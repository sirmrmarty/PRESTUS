function params_thermal = thermal_parameters(parameters, silent)
% THERMAL_PARAMETERS  Compute time-stepping parameters for a multi-level thermal sonication protocol
%
% Discretizes a hierarchical pulse protocol into integer time steps at two
% temporal resolutions: fine steps (pt_timestep) covering each pulse ON
% and OFF interval within a pulse train (PT), and coarse steps
% (post_pt_timestep) covering the inter-train OFF periods (PTRI-OFF) and
% the optional post-PTRD steady-state cool-off. All step counts are
% verified to be integers (error if not). The hierarchy is:
%   pulse (pd / pri) -> pulse train (ptd) -> PTRI reps (ptrd) -> post-PTRD
%
% Use as:
%   params_thermal = thermal_parameters(parameters)
%   params_thermal = thermal_parameters(parameters, silent)
%
% Input:
%   parameters - PRESTUS config; must contain timing sub-struct:
%                timing.pd [s], timing.pri [s], timing.ptd [s],
%                timing.pt_timestep [s], timing.ptri [s], timing.ptrd [s],
%                timing.post_pt_timestep [s], timing.post_ptri_dur [s],
%                timing.equal_step_duration; optional pulse ramp:
%                timing.ramp_shape ('linear'|'tukey'|'sigmoid'),
%                timing.ramp_dur [s] per edge, inside PD (default 0);
%                optional irregular train: timing.pri_list [s], one
%                onset-to-onset interval per pulse, sum(pri_list) == ptd
%                (needs equal_step_duration = 0; pri is then their mean)
%   silent    - suppress console summary printout (optional, default: false)
%
% Output:
%   params_thermal - struct with fields:
%                    pri, pd, ptd, pt_dt [s], dc (duty cycle), prf [Hz],
%                    pt_on_steps_n, pt_on_steps_dur [s],
%                    pt_off_steps_n, pt_off_steps_dur [s],
%                    n_pulses_per_pt, ptri_off [s], ptri_off_steps_n,
%                    n_ptri_reps, post_ptri_steps_n, post_ptri_step_dur [s],
%                    ramp_shape, ramp_dur [s], ramp_env (handle, t in [0,pd]),
%                    pt_on_segments (N x 3: [steps_n, step_dur, q_scale]),
%                    ramp_eta (integral(env^2)/pd), dc_eff (dc*ramp_eta);
%                    with timing.pri_list also pri_list and
%                    pt_off_dur_list (per-pulse OFF duration [s])
%
% See also: THERMAL_SIMULATION, THERMAL_PLOT_PROTOCOL

arguments
    parameters (1,1) struct
    silent     (1,1) logical = false
end

if ~silent
    disp('Implementing thermal protocol...');
end

timing  = parameters.timing;

% === Pulse / Pulse Train (fine timestep: pt_timestep) ===

pri = timing.pri;
pd  = timing.pd;
ptd = timing.ptd;
pt_dt = timing.pt_timestep;

% Optional irregular train: per-pulse onset-to-onset intervals [s] (e.g. a
% closed-loop trigger log). pri then holds their mean, and each OFF period
% gets its own length (pt_off_dur_list).
pri_list = [];
if isfield(timing, 'pri_list') && ~isempty(timing.pri_list)
    pri_list = double(timing.pri_list(:));
    if timing.equal_step_duration ~= 0
        error('PRESTUS:thermal:timing', 'timing.pri_list needs timing.equal_step_duration = 0.');
    end
    if abs(sum(pri_list) - ptd) > 1e-6
        error('PRESTUS:thermal:timing', 'sum(timing.pri_list) (%g s) must equal timing.ptd (%g s).', sum(pri_list), ptd);
    end
    pri = mean(pri_list);
end
pri_min = min([pri; pri_list]);

if ~(pd > 0)
    error('PRESTUS:thermal:timing', 'timing.pd must be > 0 for thermal simulations (got %g s).', pd);
end
if pd > pri_min*(1+1e-9)
    error('PRESTUS:thermal:timing', 'timing.pd (%g s) must not exceed timing.pri (%g s).', pd, pri_min);
end
if timing.ptri > 0 && ptd > timing.ptri*(1+1e-9)
    error('PRESTUS:thermal:timing', 'timing.ptd (%g s) must not exceed timing.ptri (%g s).', ptd, timing.ptri);
end

dc = pd / pri;  % Duty cycle (computed)

% encode the above in params_thermal
params_thermal.pri = pri;
params_thermal.pd = pd;
params_thermal.ptd = ptd;
params_thermal.pt_dt = pt_dt;
params_thermal.dc = dc;

if timing.equal_step_duration == 0
    % Different durations, fixed steps=1
    params_thermal.pt_on_steps_n   = 1;
    params_thermal.pt_on_steps_dur = pd;
    params_thermal.pt_off_steps_n  = 1;
    params_thermal.pt_off_steps_dur= pri - pd;
else
    % Equal duration, variable steps
    params_thermal.pt_on_steps_dur  = pt_dt;
    params_thermal.pt_off_steps_dur = pt_dt;
    
    params_thermal.pt_on_steps_n  = round_if_integer(pd  / pt_dt, 'ON steps must be integer');
    params_thermal.pt_off_steps_n = round_if_integer((pri-pd) / pt_dt, 'OFF steps must be integer');
end
if ~isempty(pri_list)
    params_thermal.pri_list        = pri_list;
    params_thermal.pt_off_dur_list = pri_list - pd;   % per-pulse OFF; pt_off_steps_dur is their mean
end

% === Pulse envelope ramp (inside PD) ===
% The heat source scales with pressure^2, i.e. with envelope^2. The ON phase
% is split into piecewise-constant segments [steps_n, step_dur, q_scale];
% q_scale is the mean of env^2 over each segment, so the delivered energy is
% exact for any ramp shape. Unramped pulses keep the single original segment.

ramp_dur   = 0;
ramp_shape = 'linear';
if isfield(timing, 'ramp_dur') && ~isempty(timing.ramp_dur), ramp_dur = timing.ramp_dur; end
if isfield(timing, 'ramp_shape') && ~isempty(timing.ramp_shape), ramp_shape = lower(char(timing.ramp_shape)); end

if ~isscalar(ramp_dur) || ~isnumeric(ramp_dur) || ramp_dur < 0
    error('PRESTUS:thermal:ramp', 'timing.ramp_dur must be a non-negative scalar [s].');
end
if 2*ramp_dur > pd*(1+1e-9)
    error('PRESTUS:thermal:ramp', 'timing.ramp_dur (%g s) must satisfy 2*ramp_dur <= pd (%g s).', ramp_dur, pd);
end
env_edge = ramp_edge(ramp_shape);

params_thermal.ramp_shape = ramp_shape;
params_thermal.ramp_dur   = ramp_dur;

if ramp_dur == 0
    params_thermal.ramp_env = @(t) ones(size(t));
    params_thermal.pt_on_segments = [params_thermal.pt_on_steps_n, params_thermal.pt_on_steps_dur, 1];
else
    env = @(t) env_edge(max(0, min(1, min(t, pd - t) ./ ramp_dur)));
    params_thermal.ramp_env = env;

    % ponytail: fixed 10 ramp sub-steps per edge; make configurable if ramp-resolved T matters
    n_sub = 10;
    sub_dur = ramp_dur / n_sub;
    t_edges = (0:n_sub) * sub_dur;
    q_up = zeros(n_sub, 1);
    for k = 1:n_sub
        q_up(k) = integral(@(t) env(t).^2, t_edges(k), t_edges(k+1)) / sub_dur;
    end
    up = [ones(n_sub,1), repmat(sub_dur, n_sub, 1), q_up];

    plateau_dur = pd - 2*ramp_dur;
    if plateau_dur > 1e-12
        plateau = [params_thermal.pt_on_steps_n, plateau_dur / params_thermal.pt_on_steps_n, 1];
    else
        plateau = zeros(0, 3);
    end
    params_thermal.pt_on_segments = [up; plateau; flipud(up)];
end

% Energy factor of the envelope: integral(env^2)/pd (1 for rectangular pulses)
seg = params_thermal.pt_on_segments;
params_thermal.ramp_eta = sum(seg(:,1) .* seg(:,2) .* seg(:,3)) / pd;
params_thermal.dc_eff   = dc * params_thermal.ramp_eta;

% Pulses per PT
if isempty(pri_list)
    params_thermal.n_pulses_per_pt = round_if_integer(ptd / pri, 'Pulses per PT must be integer');
else
    params_thermal.n_pulses_per_pt = numel(pri_list);
end

% === PTRI repetition ===

params_thermal.ptrd        = timing.ptrd;
params_thermal.ptri        = timing.ptri;
params_thermal.ptri_off    = timing.ptri - ptd;

params_thermal.n_ptri_reps = round_if_integer(params_thermal.ptrd / params_thermal.ptri, ...
                                             'PTRI reps in PTRD must be integer');

% === PTRI-off & post-PTRI (coarse timestep: post_pt_timestep) ===

params_thermal.post_pt_timestep = timing.post_pt_timestep;
post_dt = timing.post_pt_timestep;

% PTRI-OFF (between PTs)
if params_thermal.ptri_off <= 0
    params_thermal.ptri_off_steps_n  = 0;
    params_thermal.ptri_off_step_dur = 0;
else
    params_thermal.ptri_off_step_dur = post_dt;
    params_thermal.ptri_off_steps_n  = round_if_integer(params_thermal.ptri_off / post_dt, ...
                                                       'PTRI-OFF steps must be integer');
end

% Post PTRD steady-state
post_dur = timing.post_ptri_dur;
params_thermal.post_ptri_dur = post_dur;
if post_dur <= 0
    params_thermal.post_ptri_steps_n  = 0;
    params_thermal.post_ptri_step_dur = 0;
else
    params_thermal.post_ptri_step_dur = post_dt;
    params_thermal.post_ptri_steps_n  = round_if_integer(post_dur / post_dt, ...
                                                        'Post-PTRD steps must be integer');
end

% Store derived scalars for convenience (optional)
params_thermal.dc  = dc;
params_thermal.prf = 1 / pri;

%% Protocol Summary

if ~silent
    fprintf('\n========================================\n');
    fprintf('THERMAL PROTOCOL \n');
    fprintf('========================================\n');
    fprintf('Pulse:        PD=%.3fs, PRI=%.3fs (DC=%.1f%%, PRF=%.1fHz)\n', ...
        params_thermal.pd, params_thermal.pri, params_thermal.dc*100, params_thermal.prf);
    if ~isempty(pri_list)
        fprintf('Irregular:    %d intervals, PRI = mean; min %.3fs, max %.3fs\n', ...
            numel(pri_list), min(pri_list), max(pri_list));
    end

    fprintf('Pulse Train:  PTD=%.2fs = %d pulses (%d ON + %d OFF steps @ %.2g s)\n', ...
        params_thermal.ptd, params_thermal.n_pulses_per_pt, ...
        params_thermal.pt_on_steps_n, params_thermal.pt_off_steps_n, params_thermal.pt_dt);
    
    if params_thermal.ramp_dur > 0
        fprintf('Ramp:         %s, %.3gs per edge (energy factor %.3f, effective DC=%.1f%%)\n', ...
            params_thermal.ramp_shape, params_thermal.ramp_dur, params_thermal.ramp_eta, params_thermal.dc_eff*100);
    end

    fprintf('PTRI:         PTRI=%.1fs (%d reps/PTD, PTRI-OFF=%.1fs = %d coarse steps @ %.2fs)\n', ...
        params_thermal.ptri, params_thermal.n_ptri_reps, params_thermal.ptri_off, ...
        params_thermal.ptri_off_steps_n, params_thermal.post_pt_timestep);
    
    fprintf('PTRD:         PTRD=%.1fs s total sonication\n', params_thermal.ptrd);
    
    if params_thermal.post_ptri_steps_n > 0
        fprintf('Steady-state:     %.0fs post-PTRD (%d steps @ %.1fs)\n', ...
            params_thermal.post_ptri_dur, params_thermal.post_ptri_steps_n, params_thermal.post_ptri_step_dur);
    else
        fprintf('Steady-state:     None requested\n');
    end
    
    total_fine_steps = params_thermal.n_pulses_per_pt * ...
        (sum(params_thermal.pt_on_segments(:,1)) + params_thermal.pt_off_steps_n) * params_thermal.n_ptri_reps;
    total_coarse_steps = params_thermal.ptri_off_steps_n * params_thermal.n_ptri_reps + params_thermal.post_ptri_steps_n;
    
    fprintf('Simulation steps:  %d fine + %d coarse = %d total\n', total_fine_steps, total_coarse_steps, total_fine_steps + total_coarse_steps);
    fprintf('========================================\n\n');
end
end

function f = ramp_edge(shape)
% Rising edge of the ramp envelope on u in [0,1], with f(0)=0 and f(1)=1.
switch shape
    case 'linear'
        f = @(u) u;
    case 'tukey'
        f = @(u) (1 - cos(pi*u)) / 2;
    case 'sigmoid'
        k = 10;  % logistic steepness, rescaled to hit exactly 0 and 1
        s = @(u) 1 ./ (1 + exp(-k*(u - 0.5)));
        f = @(u) (s(u) - s(0)) ./ (s(1) - s(0));
    otherwise
        error('PRESTUS:thermal:ramp', 'Unknown timing.ramp_shape ''%s'' (use linear, tukey or sigmoid).', shape);
end
end