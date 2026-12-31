# Generic AD-gradient harness scaffolding: given gradient scenarios (each
# carrying a ForwardDiff reference) and a list of backends, drives
# `DifferentiationInterfaceTest.test_differentiation` over the working
# scenarios and marks the rest broken. Scenarios stay package-owned; the
# harness talks to them only through the `ADRegistry` contract below.

@doc raw"""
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

  - `broken_scenario_names(reg)` (optional) returning the scenarios broken on
    every backend, as a `Dict` from scenario name to the reason it is broken.
    Default: empty.
  - `backend_broken_scenarios(reg)` (optional) returning a `Dict` from backend
    name to a `Dict` of scenario name to reason, for scenarios broken on that
    backend. Default: empty.
  - `backend_skip_scenarios(reg)` (optional) returning the same shape for
    scenarios too unstable to run at all. Default: empty.
  - `reference_skip_scenarios(reg)` (optional) returning a `Dict` from scenario
    name to the reason its ForwardDiff reference is not cross-checked against
    finite differences, for a non-smooth scenario. It is an open failure and is
    reported with the others. Default: empty.
  - `reference_function_overrides(reg)` (optional) returning a `Dict` from
    scenario name to a function with the same signature as the scenario's own
    `f`, which the finite-difference reference differentiates instead. It is for
    a scenario that deliberately holds part of the computation out of
    differentiation, so that `f` itself is not what the gradient is of. Say why
    in a comment beside the entry. Default: none.

  - `zero_gradient_scenarios(reg)` (optional) returning the names of the
    scenarios whose gradient is meant to be zero, as a `Dict` from name to
    reason. The compiled ReverseDiff replay fails any other scenario whose
    gradient is zero at every point it evaluates.

  - `replay_points(reg)` (optional) returning a `Dict` from scenario name to
    a vector of points at which a compiled ReverseDiff tape is replayed, such
    as one on each side of a switch in the function. Default: the scenario's
    `x` scaled and shifted, together and one element at a time. Points where
    the function has no finite value are dropped, and a scenario with none
    left fails, as does one with a finite value and no finite gradient.
    Values must match ForwardDiff to a relative
    `1e-6` and gradients to `1e-4`.

A broken or skipped entry is an open failure, and it carries its cause. A plain
collection of names is still read, but an entry with no reason fails
[`test_ad_broken_reasons`](@ref), which [`test_working_backend`](@ref) runs, so
a gap is never recorded without saying why. A declared-broken scenario that
passes also fails, so a fixed gap cannot stay on the list.
  - `gradient_tolerance(reg)` (optional) returning the `(; rtol, atol)` a
    gradient must meet against its reference, either one for every backend
    or a `Dict` from backend name to one. A missing backend or field takes
    `DEFAULT_GRADIENT_RTOL` and `DEFAULT_GRADIENT_ATOL`.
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
    k, n = parse(Int, something(m.captures[1])), parse(
            Int,
            something(m.captures[2])
        )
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
    return items[k:n:end]
end

# What marks code that splits its own work by `AD_SHARD`: the harness entry
# points that do, a package's own `ad_shard` reader, and the variable itself
# (a string naming it counts as `:AD_SHARD`, see `_mentioned_symbols!`).
const _SELF_SHARDING_CALLS = (
    :test_working_backend, :run_selected, :ad_shard, :_ad_shard, :AD_SHARD,
)

# Every symbol an expression mentions, including the field of `A.f`. A string
# that names `AD_SHARD` (an `ENV` read, say) adds `:AD_SHARD`.
function _mentioned_symbols!(acc::Set{Symbol}, ex)
    if ex isa Symbol
        push!(acc, ex)
    elseif ex isa AbstractString
        occursin("AD_SHARD", ex) && push!(acc, :AD_SHARD)
    elseif ex isa QuoteNode
        _mentioned_symbols!(acc, ex.value)
    elseif ex isa Expr
        foreach(a -> _mentioned_symbols!(acc, a), ex.args)
    end
    return acc
end
_mentioned_symbols(ex) = _mentioned_symbols!(Set{Symbol}(), ex)

# The name a function definition binds (`function f(...)`, `f(...) = ...`,
# `A.f(...) = ...`, with or without `where` and a return type), else nothing.
function _defined_name(ex)
    ex isa Expr || return nothing
    sig = if ex.head === :function && !isempty(ex.args)
        ex.args[1]
    elseif ex.head === :(=) && ex.args[1] isa Expr && ex.args[1].head in
            (:call, :where, :(::))
        ex.args[1]
    else
        return nothing
    end
    while sig isa Expr && sig.head in (:where, :(::))
        sig = sig.args[1]
    end
    sig isa Expr && sig.head === :call || return nothing
    f = sig.args[1]
    f isa Symbol && return f
    f isa Expr && f.head === :. && f.args[end] isa QuoteNode || return nothing
    # `Mod.$f` in an `@eval` loop names no single function.
    name = f.args[end].value
    return name isa Symbol ? name : nothing
end

# Collect function definitions (name => body) and `@testitem`s in `ex`.
function _collect_ad_defs!(defs, items, ex, file)
    ex isa Expr || return nothing
    if ex.head === :macrocall && ex.args[1] === Symbol("@testitem")
        args = filter(a -> !(a isa LineNumberNode), ex.args[2:end])
        if length(args) >= 2 && args[1] isa String
            tags = Symbol[]
            for a in args[2:(end - 1)]
                if a isa Expr && a.head === :(=) && a.args[1] === :tags &&
                        a.args[2] isa Expr
                    for t in a.args[2].args
                        t isa QuoteNode && t.value isa Symbol &&
                            push!(tags, t.value)
                    end
                end
            end
            push!(
                items,
                (filename = file, name = args[1], tags = tags, body = args[end])
            )
        end
        return nothing
    end
    name = _defined_name(ex)
    name === nothing || push!(defs, name => ex)
    foreach(a -> _collect_ad_defs!(defs, items, a, file), ex.args)
    return nothing
end

# The `@testitem`s in the `.jl` files under `dir`, each as
# `(; filename, name, tags, self_sharded)`. An item is self-sharded when its
# body reaches `test_working_backend`, `run_selected`, an `ad_shard` reader or
# the `AD_SHARD` variable, directly or through a function defined in any of
# those files (a `@testsnippet` helper, say), because it then splits its own
# work by `AD_SHARD`.
function _ad_test_items(dir::AbstractString)
    defs = Pair{Symbol, Any}[]
    raw = NamedTuple[]
    for (root, _, files) in walkdir(dir)
        for f in sort(files)
            endswith(f, ".jl") || continue
            path = joinpath(root, f)
            ex = try
                Meta.parseall(read(path, String); filename = path)
            catch
                continue
            end
            _collect_ad_defs!(defs, raw, ex, path)
        end
    end
    sharding = Set{Symbol}(_SELF_SHARDING_CALLS)
    grew = true
    while grew
        grew = false
        for (name, body) in defs
            name in sharding && continue
            if !isdisjoint(_mentioned_symbols(body), sharding)
                push!(sharding, name)
                grew = true
            end
        end
    end
    return [
        (
            filename = i.filename, name = i.name, tags = i.tags,
            self_sharded = !isdisjoint(_mentioned_symbols(i.body), sharding),
        ) for i in raw
    ]
end

# The `(file, name)` keys shard `k` of `n` runs: every self-sharded item (it
# splits its own scenarios), plus the kth of n parts of the rest, sorted by
# file then name and dealt in turn. The parts are disjoint and together cover
# the items that are not self-sharded.
function _deal_ad_items(items, k::Integer, n::Integer)
    self = [(i.file, i.name) for i in items if i.self_sharded]
    rest = sort!([(i.file, i.name) for i in items if !i.self_sharded])
    return Set(vcat(self, _shard_items(rest, k, n)))
end

@doc raw"""
    ad_shard_filter(dir, wanted = _ -> true; env = ENV)

A TestItemRunner `filter` predicate that keeps this shard's part of the AD test
items under `dir`. The managed `test/ad/runtests.jl` calls it.

With `AD_SHARD=k/n` set (the reusable `ad.yml` sets it when a backend has
`ad_shards`), the items `wanted` matches are sorted by file then name and dealt
in turn, so shard `k` runs every nth item and the `n` parts are disjoint and
together complete. An item that splits its own work by `AD_SHARD` is not dealt.
That is one whose body calls [`test_working_backend`](@ref),
[`run_selected`](@ref) or a function named `ad_shard`, or names `AD_SHARD`,
directly or through a function defined in a file under `dir`. It runs on every
shard and takes only its own share there, as the harness does for the registry
scenarios. That keeps one level of splitting per item,
and spreads a long registry item over every shard rather than putting it on
one. An item the kit cannot read from the files is kept on every shard, so no
item is dropped.

Unset or `1/1` keeps every item, as before sharding.

The predicate takes TestItemRunner's `(; filename, name, tags)` item.
"""
function ad_shard_filter(
        dir::AbstractString, wanted = _ -> true; env = ENV
    )
    k, n = _ad_shard(env)
    n == 1 && return _ -> true
    root = abspath(dir)
    rel(f) = relpath(abspath(f), root)
    found = _ad_test_items(root)
    matched = [
        (file = rel(i.filename), name = i.name, self_sharded = i.self_sharded)
            for i in found if wanted(i)
    ]
    keep = _deal_ad_items(matched, k, n)
    known = Set((rel(i.filename), i.name) for i in found)
    return function (ti)
        key = (rel(ti.filename), ti.name)
        return key in keep || !(key in known)
    end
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
        reg.broken_scenario_names() : Dict{String, String}()
end
function _per_backend_broken(reg)
    return _has_accessor(reg, :backend_broken_scenarios) ?
        reg.backend_broken_scenarios() : Dict{String, Dict{String, String}}()
end
function _per_backend_skip(reg)
    return _has_accessor(reg, :backend_skip_scenarios) ?
        reg.backend_skip_scenarios() : Dict{String, Dict{String, String}}()
end
function _reference_skip(reg)
    return _has_accessor(reg, :reference_skip_scenarios) ?
        reg.reference_skip_scenarios() : Dict{String, String}()
end
function _reference_function_overrides(reg)
    return _has_accessor(reg, :reference_function_overrides) ?
        reg.reference_function_overrides() : Dict{String, Function}()
end

# The scenario names in an entry collection: the keys of a `Dict` (name =>
# reason), or the items of a plain collection of names.
_entry_names(x::AbstractDict) = Set{String}(String.(keys(x)))
_entry_names(x) = Set{String}(String.(x))

# `name => reason` for each entry, with `""` for one declared without a reason.
function _entry_reasons(x::AbstractDict)
    return Dict{String, String}(String(k) => String(v) for (k, v) in x)
end
_entry_reasons(x) = Dict{String, String}(String(k) => "" for k in x)

_entry(reg, name) = only(filter(e -> e.name == name, _backends(reg)))

@doc raw"""
    DEFAULT_GRADIENT_RTOL

Default relative tolerance for an AD gradient against its ForwardDiff
reference. Correct backends agree to around `1e-14`, so this leaves a wide
margin while still catching a wrong coordinate.
"""
const DEFAULT_GRADIENT_RTOL = 1.0e-6

@doc raw"""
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

# The gradient at `scen.x` from a preparation at `scen.prep_args`, as
# `DifferentiationInterfaceTest` takes it.
function _prepared_gradient(DI, scen, backend)
    prep_x, prep_contexts = _prep_args(scen)
    prep = DI.prepare_gradient(scen.f, backend, prep_x, prep_contexts...)
    return DI.gradient(scen.f, prep, backend, scen.x, scen.contexts...)
end

@doc raw"""
    check_broken(scenarios_list, backend; rtol = 1e-6, atol = 1e-6,
        strict = false, label = "", reg = nothing)

Run each scenario as the correctness tests do and record whether it matches
its reference.
The gradient is prepared at `prep_args` (by default `zero(x)`) and taken at
`x`.
With the registry as `reg`, a compiled ReverseDiff tape must also pass the
replay check away from `x`.

A scenario passes (`@test true`) when the gradient is a finite vector matching
`scen.res1` within tolerance, and is marked `@test_broken` otherwise. This lets
a partial backend record the coverage it does have without an all-or-nothing
result. With `strict = true` the list is a set of declared failures, so a
scenario that passes is a failure: the declaration is stale and should be
removed. The failure names the scenario and `label` (the backend). `strict` is
what [`test_working_backend`](@ref) uses for its broken entries.
`DifferentiationInterface` must be loaded by the caller.
"""
function check_broken(
        scenarios_list, backend;
        rtol = DEFAULT_GRADIENT_RTOL, atol = DEFAULT_GRADIENT_ATOL,
        strict::Bool = false, label::AbstractString = "", reg = nothing
    )
    DI = _require_pkg(
        "a0c0ee7d-e4b9-4e03-894e-1c5f64a51d63",
        "DifferentiationInterface"
    )
    for scen in scenarios_list
        ok = try
            g = Base.invokelatest(_prepared_gradient, DI, scen, backend)
            ref = scen.res1
            g isa AbstractVector && all(isfinite, g) && ref !== nothing &&
                isapprox(g, ref; rtol = rtol, atol = atol)
        catch
            false
        end
        if ok && reg !== nothing
            ok = isempty(_replay_failures(reg, [scen], backend, atol))
        end
        if strict && ok
            @error(
                "A declared-broken AD entry now passes; remove it from " *
                    "the registry",
                backend = label, scenario = scen.name
            )
            @test !ok
        else
            ok ? (@test ok) : (@test_broken ok)
        end
    end
    return nothing
end

# This shard's scenarios for backend `name`, split into the ones expected to
# pass and the ones the registry declares broken. Declared skips are dropped.
# The shard is dealt from the full list so every shard sees the same order.
function _split_shard_scenarios(reg, name::AbstractString, all_scenarios)
    global_broken = _entry_names(_global_broken(reg))
    per_backend = _entry_names(get(_per_backend_broken(reg), name, String[]))
    skip = _entry_names(get(_per_backend_skip(reg), name, String[]))
    k, n = _ad_shard()
    shard_scens = _shard_items(all_scenarios, k, n)
    runnable = filter(s -> !(s.name in skip), shard_scens)
    is_broken(s) = s.name in global_broken || s.name in per_backend
    return filter(!is_broken, runnable), filter(is_broken, runnable)
end

# --- compiled ReverseDiff tapes ----------------------------------------------

# A compiled tape fixes the branches taken where it was recorded, so a function
# that picks a formula by value gives a wrong gradient elsewhere, with no
# error. `DifferentiationInterface` does not compile a tape for a scenario with
# contexts, and replays one only at the scenario's own point, so the tape is
# compiled and replayed here.

function _compiled_reversediff(backend)
    ADTypes = _require_pkg("47edcb42-4c32-4615-8424-f2b9edc5f35b", "ADTypes")
    return backend isa ADTypes.AutoReverseDiff{true}
end

# How far a replay may be from ForwardDiff, relative to its size, in values and
# in gradients. A lower precision than `Float64` cannot meet the first.
function _replay_tolerances(x)
    least = 100 * eps(float(real(eltype(x))))
    return max(1.0e-6, least), max(1.0e-4, least)
end

# Points to replay at when the registry gives none: `x` shifted and scaled,
# the whole of it and then each of the first six elements alone, which bounds
# the replays for a long `x`. The steps are large, so that a branch on a
# parameter is likely to change. A point where a shift takes an element to zero
# is left out, as a zero scale or rate has no gradient to compare with.
function _default_replay_points(x)
    base = float.(x)
    # The steps take the type of `x`, so that a `Float32` point stays one.
    T = real(eltype(base))
    points = [base .+ T(d) for d in (0.4, -0.4, 1.2, -1.2, 2.5, -2.5)]
    append!(points, [base .* T(m) for m in (0.1, 0.3, 3, 10)])
    for i in Iterators.take(eachindex(base), 6), d in (1.5, -1.5, 0.3, -0.3)
        y = copy(base)
        y[i] += T(d)
        push!(points, y)
    end
    atol = 100 * eps(float(real(eltype(x))))
    made_zero(a, b) = abs(a) <= atol && !iszero(b)
    return filter(p -> !any(splat(made_zero), zip(p, base)), points)
end

function _replay_points(reg, x, name::AbstractString)
    given = _has_accessor(reg, :replay_points) ? reg.replay_points() : Dict()
    haskey(given, name) && return given[name]
    return _default_replay_points(x)
end

# The result of `f`, or `nothing` where it cannot be evaluated.
function _evaluated(f)
    try
        return f()
    catch e
        e isa InterruptException && rethrow()
        return nothing
    end
end

function _zero_gradient_names(reg)
    _has_accessor(reg, :zero_gradient_scenarios) || return Set{String}()
    return _entry_names(reg.zero_gradient_scenarios())
end

# A description of the first replay of `scen`'s compiled tape that is wrong, or
# `nothing`. A tape is recorded at the first, a middle and the last usable
# point, and at the scenario's own, and replayed at the usable ones. A point
# with a finite value and no finite gradient fails the scenario. A replay
# counts as wrong only where a tape recorded at that point agrees with
# ForwardDiff, so an ordinary gradient error is left to the gradient test.
function _replay_failure(reg, scen, atol)
    DI = _require_pkg(
        "a0c0ee7d-e4b9-4e03-894e-1c5f64a51d63", "DifferentiationInterface"
    )
    RD = _require_pkg("37e2e3b7-166d-5795-8a7a-e32c996b4267", "ReverseDiff")
    FD = _require_pkg("f6369f11-7733-5829-9624-2563aa707210", "ForwardDiff")
    contexts = map(DI.unwrap, scen.contexts)
    scalar = scen.x isa Number
    x = scalar ? [float(scen.x)] : scen.x
    x isa AbstractArray || return "the replay check needs a number or an array"
    f = y -> scen.f(scalar ? only(y) : y, contexts...)
    # A finite value with no finite gradient is a fault in itself.
    no_gradient = String[]
    function reference(y)
        value = _evaluated(() -> f(y))
        value isa Real && isfinite(value) || return nothing
        g = _evaluated(() -> FD.gradient(f, y))
        g !== nothing && all(isfinite, g) && return (y, value, g)
        got = g === nothing ? "an error" : string(g)
        push!(
            no_gradient, "at $y the value is $value and ForwardDiff " *
                "gives $got"
        )
        return nothing
    end
    others = _replay_points(reg, x, String(scen.name))
    others = [reference(y) for y in others]
    others = filter(!isnothing, others)
    own = reference(x)
    broken = isempty(no_gradient) ? nothing :
        "there is no finite gradient: " * first(no_gradient)
    isempty(others) && return something(
        broken, "no other point could be evaluated, so nothing was " *
            "replayed; give `replay_points` for this scenario"
    )
    usable = own === nothing ? others : [own; others]
    # Every backend agrees on zero, so such a scenario tests nothing.
    if all(p -> all(iszero, last(p)), usable) &&
            !(String(scen.name) in _zero_gradient_names(reg))
        return "the gradient is zero at every point; move the scenario, or " *
            "list it in `zero_gradient_scenarios` if that is what it checks"
    end
    value_rtol, rtol = _replay_tolerances(x)
    matches(got, want) = isapprox(got, want; rtol, atol)
    # Whether a tape of its own gets the point right.
    function fresh_is_right((y, _, g))
        fresh = _evaluated(() -> RD.gradient(f, y))
        return fresh !== nothing && matches(fresh, g)
    end
    n = length(usable)
    records = [first(usable[i]) for i in unique([1, cld(n, 2), n])]
    # A tape is recorded at the scenario's own point even where the score
    # there is not finite, as it can keep the branch that gave it.
    own === nothing && push!(records, x)
    record(y) = RD.compile(RD.GradientTape(f, y))
    for recorded in records
        tape = recorded === x && own === nothing ?
            _evaluated(() -> record(recorded)) : record(recorded)
        tape === nothing && continue
        for point in usable
            y, value, g = point
            result = RD.DiffResults.GradientResult(float.(y))
            RD.gradient!(result, tape, y)
            got_value = RD.DiffResults.value(result)
            got = RD.DiffResults.gradient(result)
            matches(got, g) &&
                isapprox(got_value, value; rtol = value_rtol, atol) && continue
            fresh_is_right(point) || continue
            return "recorded at $recorded and replayed at $y gives value " *
                "$got_value and gradient $got, the right ones are $value " *
                "and $g"
        end
    end
    return broken
end

# The scenarios of a compiled ReverseDiff backend whose tape fails a replay, as
# `name => description`. A scenario with no trusted ForwardDiff reference is
# left out.
function _replay_failures(reg, scenarios, backend, atol)
    failures = Pair{String, String}[]
    _compiled_reversediff(backend) || return failures
    unchecked = _entry_names(_reference_skip(reg))
    for scen in scenarios
        String(scen.name) in unchecked && continue
        failure = try
            Base.invokelatest(_replay_failure, reg, scen, atol)
        catch e
            "the compiled tape errored: " * first(sprint(showerror, e), 200)
        end
        failure === nothing || push!(failures, String(scen.name) => failure)
    end
    return failures
end

function _check_replay(reg, name::AbstractString, backend, scenarios, atol)
    failures = _replay_failures(reg, scenarios, backend, atol)
    for (scenario, failure) in failures
        @error(
            "A compiled ReverseDiff tape gives a wrong gradient: the " *
                "function takes another branch away from the recorded point",
            backend = name, scenario, failure
        )
    end
    _compiled_reversediff(backend) && @test isempty(failures)
    return nothing
end

# --- boxed captures -----------------------------------------------------------

# A captured variable that is assigned again is held in a `Core.Box`. The
# function then sees the last value assigned, which may not be the one the
# scenario is named for, and Enzyme can give it a zero gradient with no error.
# The box can sit under a captured function or a field, so those are followed.
function _holds_box(x, seen = Base.IdSet{Any}())
    x isa Core.Box && return true
    (isbits(x) || x isa Union{Module, Type, Symbol, String} || x in seen) &&
        return false
    push!(seen, x)
    if x isa AbstractArray
        eltype(x) <: Union{Number, Symbol, String} && return false
        return any(
            i -> isassigned(x, i) && _holds_box(x[i], seen), eachindex(x)
        )
    end
    return any(
        i -> isdefined(x, i) && _holds_box(getfield(x, i), seen), 1:nfields(x)
    )
end

# The contexts are searched too, as a law or function may be passed as one.
_boxed_scenario(s) = _holds_box((s.f, s.contexts))

_boxed_scenarios(scenarios) =
    [String(s.name) for s in scenarios if _boxed_scenario(s)]

function _check_boxed_captures(scenarios)
    boxed = _boxed_scenarios(scenarios)
    isempty(boxed) || @error(
        "A scenario's function or contexts, or something they hold, has a " *
            "boxed variable. Do not reassign a captured variable.",
        scenarios = boxed
    )
    @info(
        "Scenarios checked for boxed captures",
        checked = length(scenarios), boxed = length(boxed)
    )
    @test isempty(boxed)
    return nothing
end

# --- inputs left as they were ------------------------------------------------

# The bytes of the point and the constant contexts, to compare after a gradient.
# Caches are left out, as a backend is meant to write to them. Bytes rather than
# `==`, which `missing` and structs holding arrays do not answer.
function _input_bytes(x, contexts)
    constants = [c.data for c in contexts if nameof(typeof(c)) === :Constant]
    io = IOBuffer()
    Serialization.serialize(io, (x, constants))
    return take!(io)
end

# The gradient of scenario `s`, prepared as `DIT.test_differentiation` prepares
# it, and whether it left the point and the constants as they were. It works on
# copies, so a backend that writes to them does not spoil the next one.
function _gradient(DI, s, backend)
    prep_x, prep_ctx = _prep_args(s)
    prep = Base.invokelatest(
        DI.prepare_gradient, s.f, backend, prep_x, prep_ctx...
    )
    x, contexts = deepcopy((s.x, s.contexts))
    before = _input_bytes(x, contexts)
    g = Base.invokelatest(DI.gradient, s.f, prep, backend, x, contexts...)
    return g, _input_bytes(x, contexts) == before
end

# A backend can write into a constant array, which `DIT` does not see as it
# differentiates a copy of the scenario.
function _check_inputs_intact(name::AbstractString, backend, scenarios)
    DI = _require_pkg(
        "a0c0ee7d-e4b9-4e03-894e-1c5f64a51d63",
        "DifferentiationInterface"
    )
    changed = String[]
    for s in scenarios
        _, intact = _gradient(DI, s, backend)
        intact || push!(changed, String(s.name))
    end
    isempty(changed) && return nothing
    @error(
        "A gradient changed the point or a constant context of these " *
            "scenarios. Pass a buffer the backend may write to as a `Cache`.",
        backend = name, scenarios = changed
    )
    @test isempty(changed)
    return nothing
end

# --- objective return types --------------------------------------------------

@doc raw"""
    _ad_return_type_gaps(scenarios) -> Vector{String}

The names of the scenarios whose objective does not infer a single concrete
return type when called as the scenario calls it, at the scenario's point `x`
and with its contexts unwrapped.

An objective that infers `Any` (for example one that builds a type from a
run-time `Int`) can make an AD backend return a wrong gradient without an
error. Enzyme forward does this: on such an objective it returned the true
gradient plus the function value on every entry. A scenario with a reference
gradient catches that by value, one without a reference passes. This check
needs no reference, and [`test_working_backend`](@ref) runs it over the
scenarios of an Enzyme forward backend, where it fails on any gap.
"""
function _ad_return_type_gaps(scenarios)
    DI = _require_pkg(
        "a0c0ee7d-e4b9-4e03-894e-1c5f64a51d63", "DifferentiationInterface"
    )
    gaps = String[]
    for scen in scenarios
        unwrapped = map(c -> Base.invokelatest(DI.unwrap, c), scen.contexts)
        argtypes = Tuple{typeof(scen.x), map(typeof, unwrapped)...}
        types = Base.invokelatest(Base.return_types, scen.f, argtypes)
        (length(types) == 1 && isconcretetype(only(types))) ||
            push!(gaps, String(scen.name))
    end
    return gaps
end

# Whether `backend` is Enzyme in forward mode, by the mode's type name so Enzyme
# need not be loaded.
function _enzyme_forward(backend)
    nameof(typeof(backend)) === :AutoEnzyme || return false
    mode = hasproperty(backend, :mode) ? backend.mode : nothing
    return mode !== nothing && occursin("Forward", string(nameof(typeof(mode))))
end

# The return-type gaps among `scenarios` for backend `name`. Enzyme forward
# fails on any: it can return a wrong gradient silently, so there is no
# exception list and the objective must be made type-stable. Another backend
# gives a right answer, so it is not checked.
function _check_return_types(name::AbstractString, backend, scenarios)
    _enzyme_forward(backend) || return nothing
    gaps = _ad_return_type_gaps(scenarios)
    isempty(gaps) && return nothing
    @error(
        "These objectives infer a non-concrete return type, and Enzyme " *
            "forward can return a wrong gradient silently for them. " *
            "Make each objective type-stable.",
        backend = name, scenarios = gaps
    )
    @test isempty(gaps)
    return nothing
end

@doc raw"""
    test_working_backend(reg, name; rtol = nothing, atol = nothing,
        scenario_intact = false)

Hard-test a working backend on the scenarios it supports.

Looks up the backend named `name` in `reg`, runs
`DifferentiationInterfaceTest.test_differentiation` (correctness only) over the
scenarios not listed as globally or per-backend broken and not in the backend's
skip set, then runs the broken scenarios through [`check_broken`] so they record
as `@test_broken`.
It then takes each working scenario's gradient once more and fails if the point
or a constant context has changed.

`rtol` and `atol` default to the registry's `gradient_tolerance()`, then to
`DEFAULT_GRADIENT_RTOL` and `DEFAULT_GRADIENT_ATOL` (see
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
        scenario_kwargs = (;), check_reference::Bool = true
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
    # The bookkeeping checks are about the registry, not the shard, so one
    # shard runs them and each registry and backend reports once.
    first_shard = _ad_shard()[1] == 1
    first_shard && test_ad_broken_reasons(reg; check_names = false)
    first_shard && _check_boxed_captures(all_scenarios)
    ok, broken_scens = _split_shard_scenarios(reg, name, all_scenarios)
    _check_return_types(name, backend, ok)
    _check_replay(reg, name, backend, ok, atol)
    isempty(ok) || Base.invokelatest(
        DIT.test_differentiation,
        [backend], ok;
        correctness = true,
        type_stability = :none,
        logging = false,
        scenario_intact = scenario_intact,
        rtol = rtol,
        atol = atol
    )
    _check_inputs_intact(name, backend, ok)
    check_broken(
        broken_scens, backend; rtol = rtol, atol = atol, strict = true,
        label = name, reg
    )
    key = (hash(reg), String(name))
    if first_shard && !(key in _REPORTED_AD)
        push!(_REPORTED_AD, key)
        report_ad_open_failures(reg, name)
    end
    # A ForwardDiff-specific error would go unseen, since every backend is
    # compared to that reference, so the ForwardDiff job also checks it.
    if first_shard && check_reference &&
            nameof(typeof(backend)) === :AutoForwardDiff
        test_reference_gradients(reg; scenario_kwargs = scenario_kwargs)
    end
    return nothing
end

# --- open failures: every broken or skipped entry, with its cause ------------

@doc raw"""
    ad_open_failures(reg, name = nothing)

The open failures a registry declares: one `(; backend, scenario, kind, reason)`
per broken or skipped entry, for backend `name` or, when it is `nothing`, for
every backend. `kind` is `:broken`, `:skip`, or `:reference_skip` (a scenario
whose ForwardDiff reference is not cross-checked, listed under the ForwardDiff
backend), and `reason` is the stated cause (`""` when none is given). A scenario
broken on every backend appears once per backend.
"""
function ad_open_failures(reg, name::Union{Nothing, AbstractString} = nothing)
    entries = collect(_backends(reg))
    name === nothing || (entries = filter(e -> e.name == name, entries))
    global_reasons = _entry_reasons(_global_broken(reg))
    ref_skips = _entry_reasons(_reference_skip(reg))
    out = NamedTuple{
        (:backend, :scenario, :kind, :reason),
        Tuple{String, String, Symbol, String},
    }[]
    for e in entries
        b = String(e.name)
        for (n, r) in sort!(collect(global_reasons); by = first)
            push!(
                out, (; backend = b, scenario = n, kind = :broken, reason = r)
            )
        end
        per = _entry_reasons(get(_per_backend_broken(reg), b, String[]))
        for (n, r) in sort!(collect(per); by = first)
            push!(
                out, (; backend = b, scenario = n, kind = :broken, reason = r)
            )
        end
        skip = _entry_reasons(get(_per_backend_skip(reg), b, String[]))
        for (n, r) in sort!(collect(skip); by = first)
            push!(out, (; backend = b, scenario = n, kind = :skip, reason = r))
        end
        # The reference is ForwardDiff's, so its unchecked scenarios belong to
        # that backend's list.
        if nameof(typeof(e.backend)) === :AutoForwardDiff
            for (n, r) in sort!(collect(ref_skips); by = first)
                push!(
                    out,
                    (;
                        backend = b, scenario = n, kind = :reference_skip,
                        reason = r,
                    )
                )
            end
        end
    end
    return out
end

@doc raw"""
    report_ad_open_failures(reg, name; io = stderr)

Print backend `name`'s open failures, one line each with its cause, and append
them to the GitHub Actions job summary when `GITHUB_STEP_SUMMARY` is set, so a
gap is visible in the CI output rather than only as a broken-test count.
Does nothing when the backend has none. Returns the number of open failures.
"""
function report_ad_open_failures(
        reg, name::AbstractString; io::IO = stderr
    )
    fails = collect(ad_open_failures(reg, name))
    isempty(fails) && return 0
    println(io, "AD open failures on ", name, ": ", length(fails))
    for f in fails
        reason = isempty(f.reason) ? "no reason given" : f.reason
        println(io, "  - ", f.scenario, " (", f.kind, "): ", reason)
    end
    summary = get(ENV, "GITHUB_STEP_SUMMARY", "")
    if !isempty(summary)
        open(summary, "a") do sio
            println(
                sio, "### AD open failures: ", name, " (", length(fails), ")"
            )
            println(sio)
            println(sio, "| Scenario | Kind | Cause |")
            println(sio, "|:---|:---|:---|")
            for f in fails
                println(
                    sio, "| ", _md_cell(f.scenario), " | ", f.kind, " | ",
                    _md_cell(isempty(f.reason) ? "no reason given" : f.reason),
                    " |"
                )
            end
            println(sio)
        end
    end
    return length(fails)
end

# A table cell: pipes escaped and line breaks folded, so a reason cannot break
# the row.
function _md_cell(text::AbstractString)
    return replace(replace(String(text), "|" => "\\|"), r"\s*\n\s*" => " ")
end

# What `test_working_backend` has already reported in this process, so a
# registry exercised twice (single and double precision, say) reports once.
const _REPORTED_AD = Set{Tuple{UInt, String}}()

@doc raw"""
    test_ad_broken_reasons(reg)

Assert every broken or skipped entry in the registry states why, and names a
scenario and backend that exist.

A broken entry with no reason, or one left over for a scenario or backend that
has gone, is a gap nobody can act on. Each is a failure, so a registry cannot
record a known gap without its cause. A registry whose backend list depends on
what is loaded can name every backend in an optional `backend_names()`.
[`test_working_backend`](@ref) checks only the reasons (`check_names = false`),
since a name may legitimately refer to a backend loaded elsewhere.
"""
function test_ad_broken_reasons(
        reg; scenario_kwargs = (;), check_names::Bool = true
    )
    fails = ad_open_failures(reg)
    overrides = _reference_function_overrides(reg)
    return @testset "AD broken entries state their cause" begin
        for f in fails
            @test !isempty(strip(f.reason))
        end
        if check_names
            scens = Set(
                String(s.name) for s in _scenarios(
                        reg; with_reference = false,
                        scenario_kwargs = scenario_kwargs
                    )
            )
            # A registry whose backend list depends on what is loaded may
            # name the full set in an optional `backend_names()`.
            known = if _has_accessor(reg, :backend_names)
                Set(String.(reg.backend_names()))
            else
                Set(String(e.name) for e in _backends(reg))
            end
            for f in fails
                @test f.scenario in scens
            end
            for n in keys(overrides)
                @test String(n) in scens
            end
            for table in (_per_backend_broken(reg), _per_backend_skip(reg))
                for b in keys(table)
                    @test String(b) in known
                end
            end
        end
    end
end

# How many random directions stand in for the entries of a long input.
const _REFERENCE_DIRECTIONS = 10

# The directions to difference along: each entry of a short input, and random
# ones, the same on every run, for a long one.
function _reference_directions(x, max_dim)
    if length(x) <= max_dim
        return map(eachindex(x)) do i
            v = zero(x)
            v[i] = 1
            v
        end
    end
    rng = Random.Xoshiro(1)
    return map(1:_REFERENCE_DIRECTIONS) do _
        v = convert(typeof(x), reshape(randn(rng, length(x)), size(x)))
        v ./ maximum(abs, v)
    end
end

# Which way each entry of `x` can be stepped: `0` both ways, else the one side
# where `f` has a finite value, as at the end of a parameter's range.
function _step_sides(f, x, step)
    function finite(i, s)
        y = copy(x)
        y[i] += s * step
        value = _evaluated(() -> f(y))
        return value isa Real && isfinite(value)
    end
    return map(eachindex(x)) do i
        up, down = finite(i, 1), finite(i, -1)
        up == down ? 0 : up ? 1 : -1
    end
end

# The derivative of `scen.res1` along each direction, and the same of `f` by
# finite differences. FiniteDifferences comes from the caller's environment, so
# the kit carries no hard dependency on it.
function _reference_derivatives(scen, f, max_dim)
    DI = _require_pkg(
        "a0c0ee7d-e4b9-4e03-894e-1c5f64a51d63", "DifferentiationInterface"
    )
    FD = try
        _require_pkg(
            "26cc04aa-876d-5657-8c51-4c34ba976000", "FiniteDifferences"
        )
    catch
        error(
            "The reference check needs FiniteDifferences in the test/ad ",
            "environment; run `EpiAwarePackageTools.update` to add it."
        )
    end
    contexts = map(DI.unwrap, scen.contexts)
    scalar = scen.x isa Number
    x = scalar ? [float(scen.x)] : float.(scen.x)
    g = y -> f(scalar ? only(y) : y, contexts...)
    # The packages may have loaded just now, in a newer world age. The step is
    # capped so a scenario near a boundary is not probed far from its input.
    range = 1.0e-3
    central = Base.invokelatest(FD.central_fdm, 5, 1; max_range = range)
    forward = Base.invokelatest(FD.forward_fdm, 5, 1; max_range = range)
    sides = Base.invokelatest(_step_sides, g, x, range)
    out = map(_reference_directions(x, max_dim)) do v
        one_sided = false
        for (i, side) in zip(eachindex(v), sides)
            (side == 0 || iszero(v[i])) && continue
            v[i] = side * abs(v[i])
            one_sided = true
        end
        fdm = one_sided ? forward : central
        got = Base.invokelatest(fdm, t -> g(x .+ t .* v), zero(eltype(x)))
        (sum(scen.res1 .* v), got)
    end
    return first.(out), last.(out)
end

@doc raw"""
    test_reference_gradients(reg; max_dim = 20, rtol = 1e-4, atol = 1e-6,
        scenario_kwargs = (;))

Cross-check each scenario's ForwardDiff reference gradient against finite
differences (`FiniteDifferences.central_fdm(5, 1)`). `FiniteDifferences` must
be in the calling environment; a package's `test/ad` environment carries it.

Every backend is compared to the ForwardDiff reference, so an error specific to
ForwardDiff would pass unseen everywhere. This catches it.

An input of at most `max_dim` entries is checked entry by entry. A longer one
is checked along 10 random directions, the same on every run, which costs
little at any size. An entry at the end of its range, where the function has a
finite value on one side only, is differenced to that side.

`rtol` is loose (`1e-4`), as a scenario with noise or a solver tolerance cannot
match finite differences more closely. A non-smooth scenario, where finite
differences are meaningless, is opted out by the registry's
`reference_skip_scenarios()`, with the reason.
A scenario that holds part of its computation out of differentiation names the
function to difference instead in `reference_function_overrides()`.
[`test_working_backend`](@ref) runs this on the ForwardDiff entry; pass
`check_reference = false` there to turn it off.

It logs how many scenarios it compared, and names those it did not compare.
"""
function test_reference_gradients(
        reg; max_dim::Integer = 20, rtol = 1.0e-4, atol = 1.0e-6,
        scenario_kwargs = (;)
    )
    skipped = _entry_names(_reference_skip(reg))
    overrides = _reference_function_overrides(reg)
    scens = _scenarios(
        reg; with_reference = true, scenario_kwargs = scenario_kwargs
    )
    unchecked = [String(s.name) for s in scens if s.res1 === nothing]
    compared = [
        s for s in scens
            if !(String(s.name) in skipped || s.res1 === nothing)
    ]
    # Passes fold into the item's total, so say what was and was not compared.
    @info(
        "Reference gradients compared with finite differences",
        compared = length(compared),
        in_reference_skip_scenarios =
            sort!([String(s.name) for s in scens if String(s.name) in skipped]),
        without_a_reference = unchecked
    )
    return @testset "ForwardDiff reference against finite differences" begin
        for s in compared
            @testset "$(s.name)" begin
                failure = nothing
                derivatives = try
                    f = get(overrides, String(s.name), s.f)
                    Base.invokelatest(_reference_derivatives, s, f, max_dim)
                catch err
                    @error(
                        "Finite differences failed for a scenario",
                        scenario = s.name, exception = err
                    )
                    # In the tested value, so the failure says why on its own.
                    failure = "no finite-difference reference for " *
                        "\"$(s.name)\": $(sprint(showerror, err))"
                    nothing
                end
                @test failure === nothing
                if derivatives !== nothing
                    want, got = derivatives
                    # Single precision cannot hold `1e-4` against differences.
                    single = eltype(s.x) <: Union{Float16, Float32}
                    tol = single ? max(rtol, 1.0e-2) : rtol
                    @test isapprox(want, got; rtol = tol, atol = atol)
                end
            end
        end
    end
end

@doc raw"""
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
    # `name (reason)`, so a gap shows its cause in the table.
    function fmt(fails)
        isempty(fails) && return "none"
        return join(
            (
                isempty(f.reason) ? f.scenario :
                    string(f.scenario, " (", _md_cell(f.reason), ")")
                    for f in fails
            ), ", "
        )
    end
    lines = [
        "| Backend | Scenarios | Open failures | Declared broken | Skipped |",
        "|:---|:---:|:---:|:---|:---|",
    ]
    for e in entries
        fails = filter(f -> f.scenario in names, ad_open_failures(reg, e.name))
        broken = filter(f -> f.kind === :broken, fails)
        skipped = filter(f -> f.kind === :skip, fails)
        n_ok = total - length(unique(f.scenario for f in [broken; skipped]))
        refs = filter(f -> f.kind === :reference_skip, fails)
        push!(
            lines,
            "| " * e.name * " | " * string(n_ok) * "/" * string(total) *
                " | " * string(length(unique(f.scenario for f in fails))) *
                " | " * fmt(broken) *
                " | " * fmt(skipped) * (
                isempty(refs) ? "" : "; reference unchecked: " * fmt(refs)
            ) * " |"
        )
    end
    return join(lines, "\n")
end

@doc raw"""
    ad_excluded_scenarios(reg, name)

The scenario names backend `name` does not run: those declared broken on every
backend, broken on `name`, or skipped on it. The managed AD-comparison page uses
it to leave those out of the backend's benchmark rows.
"""
function ad_excluded_scenarios(reg, name::AbstractString)
    fails = ad_open_failures(reg, name)
    return Set{String}(f.scenario for f in fails if f.kind in (:broken, :skip))
end

@doc raw"""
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
    _check_boxed_captures(scens)
    check_broken(scens, backend; rtol = rtol, atol = atol, reg)
    return nothing
end

@doc raw"""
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
within tolerance, `:mismatch` when it is not or when the gradient changed the
point or a constant context, and `:error` on an exception.
A pair that is not skipped is a `:mismatch` if its scenario holds a boxed
variable, with the result of the gradient kept in `detail`.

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
            if sname in _entry_names(get(skip, b.name, String[]))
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
                g, intact = _gradient(DI, s, b.backend)
                ref = s.res1
                finite = all(isfinite, g)
                b_rtol, b_atol = _gradient_tolerance(reg, b.name, rtol, atol)
                ok = g isa AbstractVector && finite && ref !== nothing &&
                    isapprox(g, ref; rtol = b_rtol, atol = b_atol)
                if !intact
                    (:mismatch, "MISMATCH (changed an input)")
                elseif !ok
                    (:mismatch, "MISMATCH (finite=$finite)")
                elseif !isempty(
                        _replay_failures(reg, [s], b.backend, b_atol)
                    )
                    (:mismatch, "MISMATCH (compiled tape replay)")
                else
                    (:pass, "PASS")
                end
            catch e
                msg = replace(sprint(showerror, e), '\n' => ' ')
                (:error, "ERROR: " * first(msg, 90))
            end
            # Over the gradient's own result, as a box can be its cause.
            if _boxed_scenario(s)
                status, detail = :mismatch,
                    "MISMATCH (boxed variable); was " * detail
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
        _print_ad_summary(results)
    end

    return results
end

# The count of every status on one line, then each failing pair again, so the
# end of a long log says what went wrong.
function _print_ad_summary(results)
    n(status) = count(r -> r.status == status, results)
    println(
        "done: ", n(:pass), " PASS, ", n(:mismatch), " MISMATCH, ",
        n(:error), " ERROR, ", n(:skipped), " SKIPPED"
    )
    for r in results
        r.status in (:mismatch, :error) || continue
        println(rpad(r.scenario, 46), rpad(r.backend, 22), r.detail)
    end
    return nothing
end

# --- package extensions load ------------------------------------------------

# The `(name, triggers)` of each extension in a parsed Project.toml.
function _extension_triggers(project::AbstractDict)
    exts = get(project, "extensions", Dict{String, Any}())
    return [
        String(name) => String.(t isa AbstractString ? [t] : t)
            for (name, t) in sort!(collect(exts); by = first)
    ]
end

# The extensions of the package at `root` whose trigger packages are all weak
# dependencies of it and dependencies of the environment at `env`, as `(name,
# triggers)`, and the `name => uuid` of its weak dependencies.
function _loadable_extensions(root::AbstractString, env::AbstractString)
    project = Pkg.TOML.parsefile(joinpath(root, "Project.toml"))
    weak = get(project, "weakdeps", Dict{String, Any}())
    env_deps = get(
        Pkg.TOML.parsefile(joinpath(env, "Project.toml")), "deps",
        Dict{String, Any}()
    )
    loadable = [
        (name, triggers) for (name, triggers) in _extension_triggers(project)
            if all(t -> haskey(weak, t) && haskey(env_deps, t), triggers)
    ]
    return loadable, weak
end

# What loading extension `ext` of `mod` throws, or `""` when it loads. The
# warning Julia logs when the triggers load names the extension but not why.
function _extension_error(mod::Module, ext::AbstractString)
    parent = something(Base.PkgId(mod).uuid)
    id = Base.PkgId(Base.uuid5(parent, String(ext)), String(ext))
    try
        Base.require(id)
        return ""
    catch err
        return sprint(showerror, err)
    end
end

@doc raw"""
    test_extensions_load(mod; root = pkgdir(mod),
        env = joinpath(root, "test", "ad"))

Assert every package extension that the environment at `env` can trigger loads.

When an extension fails to precompile or load, Julia logs a warning and the
package carries on without it, so tests of what the package computes can pass
on its generic path while the extension's own methods are gone. This loads the
trigger packages of each extension and asserts `Base.get_extension` returns a
module, naming the extension and the error loading it threw when it does not.

An extension is checked when every one of its triggers is a dependency of the
environment at `env`; any other is not checked and produces no test, skipped or
otherwise. The managed `test/ad/setup.jl` runs this once, in the first backend's
job.

```julia
EpiAwarePackageTools.test_extensions_load(MyPackage)
```
"""
function test_extensions_load(
        mod::Module; root::Union{Nothing, AbstractString} = nothing,
        env::Union{Nothing, AbstractString} = nothing
    )
    package_root = something(root, pkgdir(mod), "")
    isempty(package_root) && error("$(nameof(mod)) is not a loaded package")
    ad_env = something(env, joinpath(package_root, "test", "ad"))
    loadable, weak = _loadable_extensions(package_root, ad_env)
    return @testset "Extensions load: $(nameof(mod))" begin
        for (ext, triggers) in loadable
            @testset "$ext" begin
                for t in triggers
                    Base.require(Base.PkgId(Base.UUID(weak[t]), t))
                end
                loaded = Base.get_extension(mod, Symbol(ext))
                if !(loaded isa Module)
                    @error "Extension did not load" extension = ext error =
                        _extension_error(mod, ext)
                end
                @test loaded isa Module
            end
        end
    end
end
