# PACKAGE-OWNED — scaffold writes this once and never overwrites it.
#
# Minimal AD-fixture registry implementing the EpiAwarePackageTools
# `ADRegistry` contract: scenarios (each with a ForwardDiff reference), a
# backend list, and broken/skip bookkeeping, consumed by the shared harness
# (`test/ad/setup.jl`). Replace the placeholder scenario with the package's
# own differentiable log densities and add the backends it supports.
#
# If the package's log densities use EpiAwareADTools' AD-safe hooks
# (`cdf_ad_safe`, `primal`, ...), add scenarios here that exercise those
# paths so the per-backend matrix covers them. See
# https://github.com/EpiAware/EpiAwareADTools.jl.
module ADFixtures

using ADTypes: {{AD_ADTYPES_IMPORTS}}
using DifferentiationInterface: DifferentiationInterface, Constant
import DifferentiationInterfaceTest as DIT
import {{AD_BACKEND_PACKAGES}}
using {{PACKAGE}}

export scenarios, backends, broken_scenario_names,
    backend_broken_scenarios, backend_skip_scenarios, reference_skip_scenarios

# ForwardDiff reference gradient for a scenario function.
function _reference(f, θ, contexts)
    return DifferentiationInterface.gradient(
        f, AutoForwardDiff(), θ, contexts...
    )
end

@doc raw"""
    scenarios(; with_reference = false, category = :marginal)

The AD gradient scenarios. Each is a `DIT.Scenario{:gradient, :out}` whose
`res1` carries a ForwardDiff reference when `with_reference = true`. Replace the
placeholder with the package's own differentiable log densities; group them by
`category` if the package distinguishes scenario groups (e.g. `:marginal` vs
`:latent`).

Give a scenario's data a length the compiler cannot see, such as that of a
`Vector`, and longer than a few elements: some AD faults only appear then.
"""
function scenarios(; with_reference::Bool = false, category::Symbol = :marginal)
    out = DIT.Scenario{:gradient, :out}[]
    # Placeholder: a plain differentiable function so the harness runs out of
    # the box. Swap for a real log density, e.g.
    #   f = (θ, obs) -> sum(x -> logpdf(SomeDist(θ...), x), obs)
    θ = collect(1.0:20.0)
    f = θ -> sum(abs2, θ)
    push!(
        out,
        DIT.Scenario{:gradient, :out}(
            f, θ; name = "placeholder sum_squares",
            res1 = with_reference ? _reference(f, θ, ()) : nothing
        )
    )
    return out
end

@doc raw"""
    backends()

The AD backends to test, as `(; name, backend)` named tuples. Seeded to match
every backend `test/ad/scenarios.jl` emits a testitem for, so a fresh package
passes its AD suite out of the box; trim to the subset the package actually
supports.
"""
function backends()
    return [
{{AD_BACKEND_ENTRIES}}
    ]
end

@doc raw"""
Scenarios broken on every backend, as `name => reason`.

Every entry states its cause, and a scenario that starts passing fails the
suite until it is removed from here.
"""
broken_scenario_names() = Dict{String, String}()

@doc raw"""
Per-backend broken scenarios, as `backend => Dict(scenario => reason)`, for
example `Dict("Enzyme reverse" => Dict("AR" => "needs runtime activity"))`.
"""
backend_broken_scenarios() = Dict{String, Dict{String, String}}()

@doc raw"""
Per-backend scenarios too unstable to run at all, in the same shape, with the
reason each cannot run.
"""
backend_skip_scenarios() = Dict{String, Dict{String, String}}()

# Optional, so it is not defined here: define `benchmark_scenario_names()` in
# this module to return the scenario names the docs benchmark page measures,
# when the full registry makes that build too slow. The managed page reads it
# when it exists.

@doc raw"""
Scenarios whose ForwardDiff reference is not cross-checked against finite
differences (non-smooth ones), as `name => reason`.
"""
reference_skip_scenarios() = Dict{String, String}()

end # module ADFixtures
