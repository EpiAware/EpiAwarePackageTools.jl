# Generic AD-gradient harness scaffolding: given gradient scenarios (each
# carrying a ForwardDiff reference) and a list of backends, drives
# `DifferentiationInterfaceTest.test_differentiation` over the working
# scenarios and marks the rest broken. Scenarios stay package-owned; the
# harness talks to them only through the `ADRegistry` contract below.

"""
    ADRegistry

The contract a package's AD-fixture module must satisfy to drive the harness.

A registry `reg` is any object (commonly a package's `ADFixtures` module)
responding to:

  - `scenarios(reg; with_reference = true, kwargs...)` returning a vector of
    scenarios. Each scenario `s` exposes `s.name::String`, `s.f`, `s.x`,
    `s.contexts` (a tuple, possibly empty), and `s.res1` (the ForwardDiff
    reference gradient, or `nothing`). This matches a
    `DifferentiationInterfaceTest` scenario. Extra keyword arguments (e.g. a
    package's own scenario-group selector) are forwarded from the runners'
    `scenario_kwargs`.

    `scenarios` returns each function as a benchmark should time it: the bare
    function of the parameter vector, with no wrapper. A wrapper (for example a
    closure that adds a transform or a log-density shell) is returned only on
    request, through a keyword the package's own `scenarios` defines and the
    caller passes as `scenario_kwargs`.

    A package's checks prepare a backend at the scenario's `prep_args` (a DIT
    scenario defaults them to `zero(s.x)` and zeroed contexts) and then
    evaluate at `s.x`, so a backend may do its preparation (tracing a tape, compiling a rule) at
    that point. A scenario function must therefore be defined at the zero
    vector as well as at `s.x`. [`run_selected`](@ref) prepares at the same
    point as the package's own checks, so the two agree on which scenarios are
    valid.
  - `backends(reg)` returning a vector of named-tuples `(; name, backend)`,
    where `backend` is an `ADTypes` backend.

The remaining bookkeeping accessors are optional: a registry that owns no broken
or skipped scenarios may omit them, and the harness treats the missing accessor
as "none". Define them only when a package actually has such scenarios.

  - `broken_scenario_names(reg)` (optional) returning a collection of scenario
    names broken on every backend. Default: empty.
  - `backend_broken_scenarios(reg)` (optional) returning a
    `Dict{String, Set{String}}` of per-backend broken scenario names. Default:
    empty.
  - `backend_skip_scenarios(reg)` (optional) returning a
    `Dict{String, Set{String}}` of per-backend scenario names too unstable to
    run at all. Default: empty.
  - `gradient_tolerance(reg)` (optional) returning the `(; rtol, atol)` a
    gradient must meet against its reference, either one for every backend
    or a `Dict` from backend name to one. A missing backend or field takes
    [`DEFAULT_GRADIENT_RTOL`](@ref) and [`DEFAULT_GRADIENT_ATOL`](@ref).
    Loosen it only for a backend that needs it, with a comment saying why.

A package may implement these as plain functions taking the registry, or (the
common case) expose them as zero-argument functions on a module and pass the
module as `reg`; the harness calls `reg.f(...)` either way via property access.

This is a documentation-only marker; the harness duck-types on the methods
above.
"""
abstract type ADRegistry end

# The `AD_SHARD=k/n` environment variable the reusable `ad.yml` sets on every AD
# job (`1/1` is the whole suite). Returns `(k, n)`; unset means `(1, 1)`.
function _ad_shard(env = ENV)
    raw = strip(get(env, "AD_SHARD", ""))
    isempty(raw) && return (1, 1)
    m = match(r"^(\d+)\s*/\s*(\d+)$", raw)
    m === nothing && throw(
        ArgumentError("AD_SHARD must look like \"k/n\", got \"$raw\"")
    )
    k, n = parse(Int, something(m.captures[1])), parse(Int, something(m.captures[2]))
    (1 <= k <= n) || throw(
        ArgumentError("AD_SHARD \"$raw\" needs 1 <= k <= n")
    )
    return (k, n)
end

# The items of shard `k` of `n`: those at 1-based positions `i` with
# `(i - 1) % n == k - 1`. The `n` shards are disjoint and together cover
# `items`, and the split depends only on the order of `items`.
function _shard_items(items, k::Integer, n::Integer)
    n == 1 && return collect(items)
    return [x for (i, x) in enumerate(items) if (i - 1) % n == k - 1]
end

"""
    ad_shard(env = ENV) -> (k, n)

The part `k` of `n` of a backend's AD job that this process runs.

The reusable `ad.yml` sets `AD_SHARD=k/n` on each job of a backend split by
the `ad_shards` scaffold option. Unset, the job is whole and this is
`(1, 1)`. A malformed value, or one outside `1 <= k <= n`, throws an
`ArgumentError`.

[`run_selected`](@ref) and [`test_working_backend`](@ref) split the registry
scenarios by it already. A package's own AD items run on every shard unless
they take their part, which [`ad_shard_items`](@ref) does.

# Examples

```jldoctest
julia> using EpiAwarePackageTools: ad_shard

julia> ad_shard(Dict("AD_SHARD" => "2/3"))
(2, 3)

julia> ad_shard(Dict{String, String}())
(1, 1)
```
"""
ad_shard(env = ENV) = _ad_shard(env)

"""
    ad_shard_items(items, shard = ad_shard()) -> Vector

The part of `items` that shard `shard = (k, n)` runs: every `n`th item from
the `k`th, in order.

The `n` parts are disjoint and together hold every item, and the split
depends only on the order of `items`. It is the split
[`run_selected`](@ref) and [`test_working_backend`](@ref) give the registry
scenarios. Use it in a package's own AD test items so a sharded backend runs
each case once rather than on every shard. Sort or otherwise fix the order
of `items`, so that every shard sees the same list.

# Examples

```jldoctest
julia> using EpiAwarePackageTools: ad_shard_items

julia> ad_shard_items(1:7, (2, 3))
2-element Vector{Int64}:
 2
 5
```

In a test item:

```julia
using EpiAwarePackageTools: ad_shard_items
for case in ad_shard_items(sort(cases; by = c -> c.name))
    check(case)
end
```
"""
function ad_shard_items(items, shard::Tuple{Integer, Integer} = ad_shard())
    k, n = shard
    (1 <= k <= n) || throw(
        ArgumentError("shard $k of $n needs 1 <= k <= n")
    )
    return _shard_items(items, k, n)
end

# The point a scenario is prepared at: its own `prep_args` when it has them
# (a DIT scenario defaults to `zero(x)` and zeroed contexts), else `zero(x)`
# with its contexts as given.
function _prep_args(s)
    pa = hasproperty(s, :prep_args) ? s.prep_args : nothing
    pa === nothing && return (zero(s.x), s.contexts)
    return (pa.x, pa.contexts)
end

# Internal: resolve a registry method, supporting both a module exposing the
# zero/one-arg functions as properties and a struct with methods of the same
# name. We call through `getproperty` so a module registry works directly.
function _scenarios(reg; with_reference = true, scenario_kwargs = (;))
    return reg.scenarios(; with_reference = with_reference, scenario_kwargs...)
end
_backends(reg) = reg.backends()

# True when `reg` exposes a callable `name` accessor. A module registry exposes
# its functions as properties; a struct registry would carry them as fields.
function _has_accessor(reg, name::Symbol)
    return reg isa Module ? isdefined(reg, name) : hasproperty(reg, name)
end

# The broken/skip bookkeeping accessors are optional (see `ADRegistry`): a
# registry that defines none of them is treated as having no broken or skipped
# scenarios, so a package without such scenarios need not define empty stubs.
function _global_broken(reg)
    return _has_accessor(reg, :broken_scenario_names) ?
        reg.broken_scenario_names() : String[]
end
function _per_backend_broken(reg)
    return _has_accessor(reg, :backend_broken_scenarios) ?
        reg.backend_broken_scenarios() : Dict{String, Set{String}}()
end
function _per_backend_skip(reg)
    return _has_accessor(reg, :backend_skip_scenarios) ?
        reg.backend_skip_scenarios() : Dict{String, Set{String}}()
end

_entry(reg, name) = only(filter(e -> e.name == name, _backends(reg)))

"""
    DEFAULT_GRADIENT_RTOL

Default relative tolerance for an AD gradient against its ForwardDiff
reference. Correct backends agree to around `1e-14`, so this leaves a wide
margin while still catching a wrong coordinate.
"""
const DEFAULT_GRADIENT_RTOL = 1.0e-6

"""
    DEFAULT_GRADIENT_ATOL

Default absolute tolerance for an AD gradient against its reference.
"""
const DEFAULT_GRADIENT_ATOL = 1.0e-6

# The tolerance for backend `name`: an explicit keyword wins, then the
# registry's optional `gradient_tolerance()`, then the defaults. The accessor
# returns either one `(; rtol, atol)` for every backend, or a `Dict` from
# backend name to one, where a missing backend takes the defaults.
function _gradient_tolerance(reg, name, rtol, atol)
    tol = _has_accessor(reg, :gradient_tolerance) ?
        reg.gradient_tolerance() : (;)
    if tol isa AbstractDict
        tol = get(tol, name, (;))
    end
    return (
        something(rtol, get(tol, :rtol, DEFAULT_GRADIENT_RTOL)),
        something(atol, get(tol, :atol, DEFAULT_GRADIENT_ATOL)),
    )
end

"""
    check_broken(scenarios_list, backend; rtol = 1e-6, atol = 1e-6)

Run each scenario through plain `DifferentiationInterface.gradient` and record
whether it matches its reference.

A scenario passes (`@test true`) when the gradient is a finite vector matching
`scen.res1` within tolerance, and is marked `@test_broken` otherwise. This lets
a partial backend record the coverage it does have without an all-or-nothing
result. `DifferentiationInterface` must be loaded by the caller.
"""
function check_broken(
        scenarios_list, backend;
        rtol = DEFAULT_GRADIENT_RTOL, atol = DEFAULT_GRADIENT_ATOL
    )
    DI = _require_pkg(
        "a0c0ee7d-e4b9-4e03-894e-1c5f64a51d63",
        "DifferentiationInterface"
    )
    for scen in scenarios_list
        ok = try
            g = Base.invokelatest(
                DI.gradient, scen.f, backend, scen.x, scen.contexts...
            )
            ref = scen.res1
            g isa AbstractVector && all(isfinite, g) && ref !== nothing &&
                isapprox(g, ref; rtol = rtol, atol = atol)
        catch
            false
        end
        ok ? (@test ok) : (@test_broken ok)
    end
    return nothing
end

"""
    test_working_backend(reg, name; rtol = nothing, atol = nothing,
        scenario_intact = false)

Hard-test a working backend on the scenarios it supports.

Looks up the backend named `name` in `reg`, runs
`DifferentiationInterfaceTest.test_differentiation` (correctness only) over the
scenarios not listed as globally or per-backend broken and not in the backend's
skip set, then runs the broken scenarios through [`check_broken`] so they record
as `@test_broken`.

`rtol` and `atol` default to the registry's `gradient_tolerance()`, then to
[`DEFAULT_GRADIENT_RTOL`](@ref) and [`DEFAULT_GRADIENT_ATOL`](@ref) (see
[`ADRegistry`](@ref)). The comparison is `isapprox` on the whole gradient
vector, so the tolerance bounds the error relative to the gradient's norm,
not each coordinate. Keep it tight: one large coordinate can hide a wrong
small one.

`scenario_intact` is forwarded to `test_differentiation`; it defaults to `false`
because a scenario carrying a `Missing`-bearing context trips DIT's default
post-run equality check (comparing a `missing`-containing vector with `==`
errors in a boolean context), while the gradients themselves stay correct.

`scenario_kwargs` is a `NamedTuple` of extra keyword arguments forwarded to the
registry's `scenarios` call, e.g. a package's own scenario-group selector
(`scenario_kwargs = (; category = :latent)`).

`DifferentiationInterface` and `DifferentiationInterfaceTest` must be loaded.
"""
function test_working_backend(
        reg, name::AbstractString;
        rtol = nothing, atol = nothing, scenario_intact::Bool = false,
        scenario_kwargs = (;)
    )
    DIT = _require_pkg(
        "a82114a7-5aa3-49a8-9643-716bb13727a3",
        "DifferentiationInterfaceTest"
    )
    backend = _entry(reg, name).backend
    rtol, atol = _gradient_tolerance(reg, name, rtol, atol)
    all_scenarios = _scenarios(
        reg; with_reference = true, scenario_kwargs = scenario_kwargs
    )
    global_broken = Set(_global_broken(reg))
    per_backend = get(_per_backend_broken(reg), name, Set{String}())
    skip = get(_per_backend_skip(reg), name, Set{String}())
    # Shard over the full scenario list so every shard sees the same order.
    k, n = _ad_shard()
    shard_scens = _shard_items(all_scenarios, k, n)
    runnable = filter(s -> !(s.name in skip), shard_scens)
    ok = filter(
        s -> !(s.name in global_broken) && !(s.name in per_backend), runnable
    )
    broken_scens = filter(
        s -> s.name in global_broken || s.name in per_backend, runnable
    )
    Base.invokelatest(
        DIT.test_differentiation,
        [backend], ok;
        correctness = true,
        type_stability = :none,
        logging = false,
        scenario_intact = scenario_intact,
        rtol = rtol,
        atol = atol
    )
    check_broken(broken_scens, backend; rtol = rtol, atol = atol)
    return nothing
end

"""
    ad_backend_support_table(reg; scenario_kwargs = (;)) -> String

Render a Markdown table summarising, per registry backend, how many of the
registry's scenarios it supports and which are declared broken or skipped.

One row per `backends(reg)` entry, with the scenario coverage count
(`supported/total`) and the sorted names from the optional bookkeeping
accessors (`broken_scenario_names`, `backend_broken_scenarios`,
`backend_skip_scenarios`; a missing accessor means none — see
[`ADRegistry`](@ref)). Call it from a package's own docs page to publish the
table: reading the registry at docs-build time keeps the broken-scenario
declarations in one place, so the published table cannot drift from what the
gradient tests mark broken. No managed page calls it — the kit reports
per-backend coverage in the README badge row instead.

`scenario_kwargs` is forwarded to the registry's `scenarios` call, as in
[`test_working_backend`](@ref).
"""
function ad_backend_support_table(reg; scenario_kwargs = (;))
    entries = _backends(reg)
    scens = _scenarios(
        reg; with_reference = false, scenario_kwargs = scenario_kwargs
    )
    names = [String(s.name) for s in scens]
    total = length(names)
    global_broken = Set(String.(_global_broken(reg)))
    per_broken = _per_backend_broken(reg)
    per_skip = _per_backend_skip(reg)
    fmt(v) = isempty(v) ? "none" : join(v, ", ")
    lines = [
        "| Backend | Scenarios | Declared broken | Skipped |",
        "|:---|:---:|:---|:---|",
    ]
    for e in entries
        broken = sort!(
            [
                n
                    for n in names
                    if n in global_broken ||
                    n in get(per_broken, e.name, Set{String}())
            ]
        )
        skipped = sort!(
            [
                n for n in names
                    if n in get(per_skip, e.name, Set{String}())
            ]
        )
        n_ok = total - length(union(Set(broken), Set(skipped)))
        push!(
            lines,
            "| " * e.name * " | " * string(n_ok) * "/" * string(total) *
                " | " * fmt(broken) * " | " * fmt(skipped) * " |"
        )
    end
    return join(lines, "\n")
end

"""
    test_partial_backend(reg, name; rtol = nothing, atol = nothing)

Test a partially-supported backend by running every scenario through
[`check_broken`].

Each scenario the backend supports passes; the rest are marked `@test_broken`.
Tolerances resolve as in [`test_working_backend`](@ref). Use this for a
backend that cannot run the full `test_differentiation` sweep without
crashing.
"""
function test_partial_backend(
        reg, name::AbstractString;
        rtol = nothing, atol = nothing, scenario_kwargs = (;)
    )
    backend = _entry(reg, name).backend
    rtol, atol = _gradient_tolerance(reg, name, rtol, atol)
    scens = _scenarios(
        reg; with_reference = true, scenario_kwargs = scenario_kwargs
    )
    check_broken(scens, backend; rtol = rtol, atol = atol)
    return nothing
end

"""
    run_selected(reg; backends = String[], scenarios = String[],
        rtol = nothing, atol = nothing, scenario_kwargs = (;), verbose = true)

Run a named subset of scenarios against a named subset of backends, for
fast diagnosis of a single scenario/backend combination outside the full
per-backend suite.

`backends` and `scenarios` are repeatable, case-insensitive substring
filters against `backends(reg)`/`scenarios(reg)` names; an empty filter
(the default) selects everything. Errors when a filter matches nothing, so
a typo'd name fails loudly rather than silently running zero cases.

For each selected `(scenario, backend)` pair already declared in
`backend_skip_scenarios(reg)` for that backend, records `:skipped` without
attempting the call — those skips exist for combinations that can crash
the process rather than merely throw, so a diagnostic tool must not
attempt them either. Otherwise prepares the backend with
`DifferentiationInterface.prepare_gradient` at the scenario's `prep_args`
(`x` and `contexts`, which a DIT scenario defaults to `zero(x)` and zeroed
contexts; `zero(scen.x)` when it has none) and calls
`DifferentiationInterface.gradient` on `scen.f`, the preparation, the backend,
`scen.x`, and `scen.contexts...` inside a `try`/`catch`, so a scenario whose
function is undefined at the zero vector fails here as it does in the package's
own checks (see [`ADRegistry`](@ref)). The result is classified
result `:pass` when the gradient is a finite vector matching `scen.res1`
within tolerance, `:mismatch` when it is not, and `:error` on an
exception.

Returns a `Vector{<:NamedTuple}` of `(scenario, backend, status, detail)`
so a caller can assert on results directly; the padded PASS/MISMATCH/
ERROR/SKIPPED table is only printed when `verbose = true`.

`scenario_kwargs` is forwarded to the registry's `scenarios` call, as in
[`test_working_backend`](@ref). `DifferentiationInterface` must be loaded
by the caller.

With `AD_SHARD=k/n` set (the reusable `ad.yml` does this when a backend is
sharded) only the kth of n disjoint parts of the selected pairs runs, split by
position in scenario-major order; unset or `1/1` runs everything.
[`test_working_backend`](@ref) shards its scenarios the same way.
"""
function run_selected(
        reg; backends::AbstractVector{<:AbstractString} = String[],
        scenarios::AbstractVector{<:AbstractString} = String[],
        rtol = nothing, atol = nothing, scenario_kwargs = (;),
        verbose::Bool = true
    )
    DI = _require_pkg(
        "a0c0ee7d-e4b9-4e03-894e-1c5f64a51d63",
        "DifferentiationInterface"
    )
    matches(filters, s) = isempty(filters) ||
        any(f -> occursin(lowercase(f), lowercase(s)), filters)

    all_scens = _scenarios(
        reg; with_reference = true, scenario_kwargs = scenario_kwargs
    )
    all_backends = _backends(reg)
    sel_scens = [s for s in all_scens if matches(scenarios, String(s.name))]
    sel_backends = [b for b in all_backends if matches(backends, b.name)]

    isempty(sel_scens) && error("no scenarios match: $scenarios")
    isempty(sel_backends) && error("no backends match: $backends")

    skip = _per_backend_skip(reg)
    results = NamedTuple[]
    # `AD_SHARD=k/n` runs the kth of n disjoint parts of the
    # (scenario, backend) pairs; unset or `1/1` runs them all.
    k, n = _ad_shard()
    pairs = _shard_items(
        [(s, b) for s in sel_scens for b in sel_backends], k, n
    )
    for (s, b) in pairs
        sname = String(s.name)
        begin
            if sname in get(skip, b.name, Set{String}())
                push!(
                    results,
                    (
                        scenario = sname, backend = b.name,
                        status = :skipped, detail = "SKIPPED",
                    )
                )
                continue
            end
            status, detail = try
                # As `DIT.test_differentiation` does: prepare with the
                # scenario's own `prep_args` (`x` and `contexts`) when it has
                # them, which a DIT scenario defaults to `zero(x)` with zeroed
                # contexts. A scenario without `prep_args` prepares at
                # `zero(x)` with its contexts as given.
                prep_x, prep_ctx = _prep_args(s)
                prep = Base.invokelatest(
                    DI.prepare_gradient, s.f, b.backend, prep_x, prep_ctx...
                )
                g = Base.invokelatest(
                    DI.gradient, s.f, prep, b.backend, s.x, s.contexts...
                )
                ref = s.res1
                finite = all(isfinite, g)
                b_rtol, b_atol = _gradient_tolerance(reg, b.name, rtol, atol)
                ok = g isa AbstractVector && finite && ref !== nothing &&
                    isapprox(g, ref; rtol = b_rtol, atol = b_atol)
                ok ? (:pass, "PASS") :
                    (:mismatch, "MISMATCH (finite=$finite)")
            catch e
                msg = replace(sprint(showerror, e), '\n' => ' ')
                (:error, "ERROR: " * first(msg, 90))
            end
            push!(
                results,
                (
                    scenario = sname, backend = b.name,
                    status = status, detail = detail,
                )
            )
        end
    end

    if verbose
        println(
            "Scenarios (", length(sel_scens), "): ",
            join([String(s.name) for s in sel_scens], "; ")
        )
        println(
            "Backends (", length(sel_backends), "): ",
            join([b.name for b in sel_backends], "; ")
        )
        println()
        for r in results
            println(rpad(r.scenario, 46), rpad(r.backend, 22), r.detail)
        end
        println()
        npass = count(r -> r.status == :pass, results)
        println("done: ", npass, " PASS")
    end

    return results
end
