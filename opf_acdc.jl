## Step 0: Activate environment
using Pkg
# Pkg.activate(@__DIR__)
# Pkg.instantiate()
# Pkg.update()
# Pkg.add("Ipopt")
# Pkg.add("PowerModels")
# Pkg.add("PowerModelsACDC")
# Pkg.add("JuMP")
using PowerModels,  Gurobi, JuMP, CSV, DataFrames, CairoMakie
# Pkg.add("Plots") # if Plots package not added yet, for plotting results


gurobi = optimizer_with_attributes(Gurobi.Optimizer)

##### Step 1: Import the grid data and initialize the JuMP model
# Select the MATPOWER case file
path = pwd()
# case_file = joinpath(path,"test_system_formato_NORDIC_solar.m")
case_file = joinpath(path,"test_system_NORDIC_GB_HVDC.m")


# For convenience, use the parser of Powermodels to convert the MATPOWER format file to a Julia dictionary
data = PowerModels.parse_file(case_file)

#Original dictionary with information from power models
old=copy(data["convdc"])
#New keys structure
new = Dict{String, Dict{String, Any}}(
    string(v["busdc_i"]) => Dict{String, Any}(v)
    for (_, v) in old
)
#Diccionary corresponding to converter dc associated with same numenclature bus dc
data["convdc"] = new



ts = CSV.read("Load_data_hvdc.csv", DataFrame)
tss= CSV.read("area_solar.csv", DataFrame)
tsw= CSV.read("area_wind.csv", DataFrame)

# Initialize the JuMP model (an empty JuMP model) with defined solver
m = Model(gurobi)
#set_optimizer_attribute(m, "MIPGap", 0.0003)

##### Step 2: create the JuMP model & pass data to model
include(joinpath(path,"init_model.jl")) # Define functions define_sets! and process_parameters!
define_sets!(m, data,ts,tsw,tss) # Pass the sets to the JuMP model
process_parameters!(m, data,ts,tsw,tss) # Pass the parameters to the JuMP model

##### Step 3: Build the model


# include(joinpath(path,"build_ac_opf_acdc_frequency_robust.jl")) # Define build_ac_opf_acdc! function
# build_ac_opf_acdc_frequency_robust!(m)

include(joinpath(path,"build_ac_opf_acdc_frequency_robust_electrolizer.jl")) # Define build_ac_opf_acdc! function
build_ac_opf_acdc_frequency_robust_electrolizer!(m)


##### Step 4: Solve the model


# set_optimizer_attribute(m, "DualReductions", 0)
# set_optimizer_attribute(m, "InfUnbdInfo", 1)
#set_optimizer_attribute(m, "MIPGap", 0.0001)
optimize!(m)

# Solver results of phase 1 (robust model), written by printparameters_robust! in section 21.
# safe(f) returns NaN when the solver cannot give that value (e.g. no MIP gap for a continuous model).
safe(f) = try f() catch; NaN end
m.ext[:phase1] = (objective = objective_value(m), status = termination_status(m), bound = safe(() -> objective_bound(m)), gap = safe(() -> relative_gap(m)), time = solve_time(m))






#functions for the modified version with the status of the electrolyzer as a second-stage decision
include(joinpath(path, "frequency_metrics_robust_electrolizer.jl"))
include(joinpath(path, "plotfunction_robust_electrolizer.jl"))
include(joinpath(path, "printparameters_robust_electrolizer.jl"))




# expost_costs_0!(m; ...)
#
# Post-processing of the robust (min-max) FCUC: lexicographic (Pareto robust) optimization, model (P1)-(P4).
#
# The robust problem (phase 1) minimizes C_I + sigma, with sigma = max_w C_II,w, so only the worst wind
# realization is optimized; the other realizations are feasible but not optimized. This function must be
# called after optimize!(m) of phase 1 and re-solves the same model with:
#   (P1) objective  min C_I + sum_w C_II,w            (first-stage cost plus the cost of every realization)
#   (P2) cap        C_I + sigma <= z* (1 + rel_tol) + abs_tol   (the worst-case cost cannot increase)
#   (P3) epigraph   sigma >= C_II,w  for all w        (already in the model)
#   (P4) all constraints of the robust model, with the first stage FREE (not fixed)
#
# z* is the optimal objective value of phase 1. The post-process does NOT start from the phase-1 solution:
# all start values are cleared and the solver model is rebuilt (reset_optimizer), so Gurobi cannot reuse the
# phase-1 incumbent and solves (P1)-(P4) from scratch.
# C_II,w uses the real costs (α/β redispatch, real electrolyzer start-ups, hydrogen deviations α_H/β_H and
# load shedding with VOLL), without the ε tie-breaking penalties.
#
# Keyword arguments:
#   α, β, α_H, β_H : redispatch and hydrogen price multipliers (must match the model)
#   VOLL           : value of lost load
#   rel_tol, abs_tol : relative and absolute tolerances of the worst-case cap (P2)
#   mip_gap_abs    : absolute MIP gap of the post-process (the relative gap is set to 0)
#   time_limit     : optional time limit in seconds
#
# Output:
#   m.ext[:postprocess] : solver status, objective, bound, gap and time (used by printparameters_robust!)
#   returns (costs = total cost C_I + C_II,w of each realization after the post-process,
#            costs_phase1 = the same costs in the phase-1 solution)
# A warning is printed if the post-process objective is worse than the phase-1 solution, which is feasible for
# (P1)-(P4) (unreliable solve).
# expost_costs_0!(m; ...)
#
# Post-processing of the robust (min-max) FCUC: lexicographic (Pareto robust) optimization, model (P1)-(P4).
#
# The robust problem (phase 1) minimizes C_I + sigma, with sigma = max_w C_II,w, so only the worst wind
# realization is optimized; the other realizations are feasible but not optimized. This function must be
# called after optimize!(m) of phase 1 and re-solves the same model with:
#   (P1) objective  min C_I + sum_w C_II,w            (first-stage cost plus the cost of every realization)
#   (P2) cap        C_I + sigma <= z* (1 + rel_tol) + abs_tol   (the worst-case cost cannot increase)
#   (P3) epigraph   sigma >= C_II,w  for all w        (already in the model)
#   (P4) all constraints of the robust model, with the first stage FREE (not fixed)
#
# z* is the optimal objective value of phase 1. The phase-1 solution is feasible for (P1)-(P4) and is passed
# to the solver as starting point (warm start); it does not fix any variable.
# C_II,w uses the real costs (α/β redispatch, real electrolyzer start-ups, hydrogen deviations α_H/β_H and
# load shedding with VOLL), without the ε tie-breaking penalties.
#
# Keyword arguments:
#   α, β, α_H, β_H : redispatch and hydrogen price multipliers (must match the model)
#   VOLL           : value of lost load
#   rel_tol, abs_tol : relative and absolute tolerances of the worst-case cap (P2)
#   mip_gap_abs    : absolute MIP gap of the post-process (the relative gap is set to 0)
#   time_limit     : optional time limit in seconds
#
# Output:
#   m.ext[:postprocess] : solver status, objective, bound, gap and time (used by printparameters_robust!)
#   returns (costs = total cost C_I + C_II,w of each realization after the post-process,
#            costs_phase1 = the same costs in the phase-1 solution)
# A warning is printed if the post-process objective is worse than its starting point (unreliable solve).
# function expost_costs_0!(m::Model; α = 1.1, β = 0.9, α_H = 1.1, β_H = 0.9, VOLL = 10000, rel_tol = 1e-6, abs_tol = 1.0, mip_gap_abs = 1.0, time_limit = nothing)
#     sets = m.ext[:sets]; par = m.ext[:parameters]; v = m.ext[:variables]
#     G, E, T, W = sets[:G], sets[:E], sets[:t], sets[:Wind_scenarios]
#     gen_cost, Hcost, Estartupcost = par[:gen_cost], par[:Hydrogencost], par[:Estartupcost]
#     baseKG, baseMVA = par[:baseKG], par[:baseMVA]
#     sigma = v[:sigma]
#     safe(f) = try f() catch; NaN end

#     # 1. Phase-1 results: optimal worst-case cost z* and first-stage cost as an expression (objective minus sigma)
#     has_values(m) || error("Phase 1 has no solution: run optimize!(m) first")
#     zstar = objective_value(m)
#     C_I = objective_function(m) - sigma

#     # 2. Second-stage cost of realization w (real costs, without ε penalties)
#     C_II_expr(w) = @expression(m,
#           sum(α * gen_cost[g][1] * v[:pg_ss_up][g, t, w] - β * gen_cost[g][1] * v[:pg_ss_dn][g, t, w] for g in G, t in T)
#         + sum(Estartupcost[e] * v[:zesu_ss][e, t, w] for e in E, t in T)          # real electrolyzer start-ups in scenario w
#         + sum(Hcost[e] * baseKG * (α_H * v[:hfgconsum_ss_up][e, t, w] - β_H * v[:hfgconsum_ss_dn][e, t, w]
#                                    - β_H * v[:hfginyect_ss_up][e, t, w] + α_H * v[:hfginyect_ss_dn][e, t, w]) for e in E, t in T)
#         + sum(VOLL * (v[:load_shed_1_ss][t, w] + v[:load_shed_2_ss][t, w]) for t in T) * baseMVA)
#     C_II = Dict(w => C_II_expr(w) for w in W)

#     # 3. Store the phase-1 solution and costs (read every value before modifying the model)
#     xs    = all_variables(m)
#     vals1 = value.(xs)
#     cost1 = Dict(w => value(C_I) + value(C_II[w]) for w in W)
#     obj1  = value(C_I) + sum(value(C_II[w]) for w in W)

#     # 4. Post-process (P1)-(P4): first stage free, worst-case cap (P2), objective C_I + sum_w C_II,w (P1)
#     set_start_value.(xs, vals1)                     # phase-1 solution is feasible for (P1)-(P4)
#     m.ext[:constraints][:worst_case_cap] = @constraint(m, C_I + sigma <= zstar * (1 + rel_tol) + abs_tol)
#     @objective(m, Min, C_I + sum(C_II[w] for w in W))
#     set_optimizer_attribute(m, "MIPGap", 0.0)
#     set_optimizer_attribute(m, "MIPGapAbs", mip_gap_abs)
#     time_limit === nothing || set_optimizer_attribute(m, "TimeLimit", time_limit)
#     optimize!(m)
#     println("Post-process (P1)-(P4): ", termination_status(m), "   objective = ", round(objective_value(m), digits = 2), "   bound = ", round(safe(() -> objective_bound(m)), digits = 2))

#     # 5. Solver results for printparameters_robust! (section 21)
#     m.ext[:postprocess] = (version = 2, name = "Post-process (P1)-(P4)", status = termination_status(m), objective = objective_value(m), bound = safe(() -> objective_bound(m)), gap = safe(() -> relative_gap(m)), time = solve_time(m), zstar = zstar, worst_phase2 = value(C_I) + value(sigma))

#     # 6. Cost of every realization: phase 1 vs post-process, check of the worst case and safeguard
#     cI = value(C_I)
#     costs = Dict{Any,Float64}()
#     for w in W
#         costs[w] = cI + value(C_II[w])
#         println(rpad(string(w), 12), " phase 1 total = ", round(cost1[w], digits = 2), "   post-process total = ", round(costs[w], digits = 2))
#     end
#     println("Worst case: phase 1 = ", round(zstar, digits = 2), "   post-process = ", round(cI + value(sigma), digits = 2))
#     objective_value(m) > obj1 + mip_gap_abs && println("WARNING: the post-process is worse than its starting point (", round(objective_value(m), digits = 2), " > ", round(obj1, digits = 2), "); the solver result is not reliable.")
#     return (costs = costs, costs_phase1 = cost1)
# end

# # Version 2 in two steps (lexicographic / Pareto robust post-processing), called after the robust solve (phase 1).
# #   Step A (Version 1, ex-post): the first stage of phase 1 is fixed and the second stage of every realization is
# #           optimized. It is fast, its solution is feasible for step B and it already has High wind well operated.
# #   Step B (Version 2, phase 2): the first stage is released (original bounds restored), the worst-case cap
# #           C_I + sigma <= z* (1 + rel_tol) + abs_tol is added and C_I + sum_w C_II,w is minimized, starting from the
# #           step-A solution. Starting from step A avoids the wrong "optimal" results obtained when starting from phase 1.
# #   If step B ever returned a worse objective than step A, a warning is printed (step-A costs are also returned).
# #   C_I is taken from the phase-1 objective (objective minus sigma), so the model file does not change.
# #   Requires ze_ss, zesu_ss and zestb_ss to be registered in m.ext[:variables]. Call it LAST: it modifies m.
# function expost_costs!(m::Model; α = 1.1, β = 0.9, α_H = 1.1, β_H = 0.9, VOLL = 10000, rel_tol = 1e-6, abs_tol = 1.0, mip_gap_abs = 1.0, time_limit = nothing)
#     sets = m.ext[:sets]; par = m.ext[:parameters]; v = m.ext[:variables]
#     G, E, T, W = sets[:G], sets[:E], sets[:t], sets[:Wind_scenarios]
#     gen_cost, Hcost, Estartupcost = par[:gen_cost], par[:Hydrogencost], par[:Estartupcost]
#     baseKG, baseMVA = par[:baseKG], par[:baseMVA]
#     sigma = v[:sigma]

#     # 1. Phase-1 results: optimal worst-case cost z* and first-stage cost as an expression (objective minus sigma)
#     has_values(m) || error("Phase 1 has no solution: run optimize!(m) first")
#     zstar = objective_value(m)
#     C_I = objective_function(m) - sigma

#     # 2. Second-stage cost of realization w (real costs, without ε penalties)
#     C_II_expr(w) = @expression(m,
#           sum(α * gen_cost[g][1] * v[:pg_ss_up][g, t, w] - β * gen_cost[g][1] * v[:pg_ss_dn][g, t, w] for g in G, t in T)
#         + sum(Estartupcost[e] * v[:zesu_ss][e, t, w] for e in E, t in T)          # real electrolyzer start-ups in scenario w
#         + sum(Hcost[e] * baseKG * (α_H * v[:hfgconsum_ss_up][e, t, w] - β_H * v[:hfgconsum_ss_dn][e, t, w]
#                                    - β_H * v[:hfginyect_ss_up][e, t, w] + α_H * v[:hfginyect_ss_dn][e, t, w]) for e in E, t in T)
#         + sum(VOLL * (v[:load_shed_1_ss][t, w] + v[:load_shed_2_ss][t, w]) for t in T) * baseMVA)
#     C_II = Dict(w => C_II_expr(w) for w in W)

#     # 3. Step A (Version 1): fix the first stage (variables ending in _fs and r_proc_*), keeping its original bounds
#     fs_vars = VariableRef[]
#     for (name, var) in v
#         s = String(name)
#         (endswith(s, "_fs") || startswith(s, "r_proc")) || continue
#         for x in (var isa VariableRef ? [var] : var)
#             push!(fs_vars, x)
#         end
#     end
#     fs_vals = Dict(x => (is_binary(x) ? round(value(x)) : value(x)) for x in fs_vars)
#     lb = Dict(x => lower_bound(x) for x in fs_vars if has_lower_bound(x))
#     ub = Dict(x => upper_bound(x) for x in fs_vars if has_upper_bound(x))
#     for x in fs_vars
#         fix(x, fs_vals[x]; force = true)
#     end
#     @objective(m, Min, sum(C_II[w] for w in W))
#     time_limit === nothing || set_optimizer_attribute(m, "TimeLimit", time_limit)
#     optimize!(m)
#     println("Step A (Version 1, ex-post): ", termination_status(m))

#     # 4. Store the step-A solution and costs (read every value before modifying the model)
#     costA = Dict(w => value(C_I) + value(C_II[w]) for w in W)
#     objA  = value(C_I) + sum(value(C_II[w]) for w in W)
#     xs    = all_variables(m)
#     valsA = value.(xs)
#     sigA  = maximum(value(C_II[w]) for w in W)

#     # 5. Step B (Version 2): release the first stage, restore its bounds, start from step A, add the cap and the new objective
#     for x in fs_vars
#         unfix(x)
#     end
#     for (x, b) in lb
#         set_lower_bound(x, b)
#     end
#     for (x, b) in ub
#         set_upper_bound(x, b)
#     end
#     set_start_value.(xs, valsA)
#     set_start_value(sigma, sigA)
#     m.ext[:constraints][:worst_case_cap] = @constraint(m, C_I + sigma <= zstar * (1 + rel_tol) + abs_tol)
#     @objective(m, Min, C_I + sum(C_II[w] for w in W))
#     set_optimizer_attribute(m, "MIPGap", 0.0)
#     set_optimizer_attribute(m, "MIPGapAbs", mip_gap_abs)
#     optimize!(m)
#     println("Step B (Version 2, phase 2): ", termination_status(m), "   objective = ", round(objective_value(m), digits = 2), "   bound = ", round(safe(() -> objective_bound(m)), digits = 2))

#     # 6. Solver results for printparameters_robust! (section 21)
#     m.ext[:postprocess] = (version = 2, name = "Version 2 (two steps: ex-post, then phase 2)", status = termination_status(m), objective = objective_value(m), bound = safe(() -> objective_bound(m)), gap = safe(() -> relative_gap(m)), time = solve_time(m), zstar = zstar, worst_phase2 = value(C_I) + value(sigma))

#     # 7. Cost of every realization: step A vs step B, check of the worst case and safeguard
#     cI = value(C_I)
#     costs = Dict{Any,Float64}()
#     for w in W
#         costs[w] = cI + value(C_II[w])
#         println(rpad(string(w), 12), " step A (Version 1) total = ", round(costA[w], digits = 2), "   step B (Version 2) total = ", round(costs[w], digits = 2))
#     end
#     println("Worst case: phase 1 = ", round(zstar, digits = 2), "   step B = ", round(cI + value(sigma), digits = 2))
#     objective_value(m) > objA + mip_gap_abs && println("WARNING: step B is worse than step A (", round(objective_value(m), digits = 2), " > ", round(objA, digits = 2), "); use the step-A costs.")
#     return (costs = costs, costs_stepA = costA)
# end


#res= expost_costs_0!(m)                          # res.costs = Version 1, res.costs_phase1 = Phase 1
#res = expost_costs!(m)                          # res.costs = Version 2, res.costs_stepA = Version 1

plotfunction_robust!(m) # Plot the results
printparameters_robust!(m) # Print the results
