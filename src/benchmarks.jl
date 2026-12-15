# Generic benchmark-reporting harness; see the module docstring below for
# the public contract. `benchmark-history.yaml` renders the timeline via
# AirspeedVelocity's own `benchpkgtable`/`benchpkgplot`, separately from
# this module.

@doc raw"""
    EpiAwarePackageTools.Benchmarks

Generic benchmark-reporting harness shared across EpiAware packages.

Turns benchmark result data into a legible Markdown PR comment without knowing
which distributions or models a package benchmarks. Two result shapes are
supported:

  - AirspeedVelocity `results_<pkg>@<rev>.json` files, read by
    [`flatten_asv`](@ref) and compared by [`asv_comment`](@ref). This is a
    self-contained reporting path a package can wire up; the default scaffolded
    benchmark CI does not call it (it uses the BenchmarkTools path below).
  - A pair of in-process BenchmarkTools result files, compared by
    [`compare_comment`](@ref). [`run_suite`](@ref) runs a package's `SUITE` and
    saves such a file. The scaffolded `benchmark.yaml` posts its PR comment via
    this path (`benchmark/compare.jl`).

Per-(scenario x backend) AD-gradient rows are folded into a compact matrix via
the shared `"AD gradients/"` group convention; set the relevant `ad_prefix`
keyword to retarget or `""` to disable. A package keeps its own benchmark
definitions and calls into this module to run and report them.

`BenchmarkTools` and `JSON3` are loaded at call time, so they are only needed in
the environment that runs the benchmark job, not as package dependencies.
"""
module Benchmarks

import ..EpiAwarePackageTools: _require_pkg
import Pkg

export flatten_asv, asv_comment, compare_comment, run_suite, min_merge
export regressions, assert_checkout_under_test
export fmt_time, fmt_ratio
export git_sources, unregistered_sources, bootstrap_sources_registry

# ---- lazy dependency loading ----------------------------------------------

# Resolve JSON3 / BenchmarkTools at call time so they are not hard
# dependencies. Calls go through `invokelatest` (newer world age); shared
# `_require_pkg` is defined once in the parent module.
function _json3()
    return _require_pkg("0f8b85d8-7281-11e9-16c2-39a750bddbf1", "JSON3")
end

function _benchmarktools()
    return _require_pkg(
        "6e4b80f9-dd63-53aa-95a3-0cdb28fa8baf", "BenchmarkTools"
    )
end

function _localregistry()
    return _require_pkg(
        "89398ba2-070a-4b16-a995-9893c55d93cf", "LocalRegistry"
    )
end

# ---- shared formatting -----------------------------------------------------

const RATIO_THRESHOLD = 1.05   # |ratio - 1| >= 5% counts as "changed"
const TOP_N = 15               # rows shown in the "most changed" table

# Whether a new/old ratio counts as a regression at `threshold` (higher is
# worse). Shared by the PR regression gate and the docs history page, so both
# judge a regression the same way. A non-finite ratio (a new or removed
# benchmark) is never a regression.
_is_regression(ratio::Real, threshold::Real) =
    isfinite(ratio) && ratio >= threshold

@doc raw"""
    fmt_time(ns)

Format a nanosecond duration as a short human string (`ns`/`μs`/`ms`/`s`).
Returns `"—"` for `NaN`.
"""
function fmt_time(ns::Real)
    isnan(ns) && return "—"
    if ns < 1.0e3
        return string(round(ns; digits = 1), " ns")
    elseif ns < 1.0e6
        return string(round(ns / 1.0e3; digits = 2), " μs")
    elseif ns < 1.0e9
        return string(round(ns / 1.0e6; digits = 2), " ms")
    else
        return string(round(ns / 1.0e9; digits = 2), " s")
    end
end

@doc raw"""
    fmt_ratio(r)

Format a head/base ratio to three digits. Returns `"—"` for `NaN`.
"""
fmt_ratio(r::Real) = isnan(r) ? "—" : string(round(r; digits = 3))

# Ratio with a colour cue so notable moves catch the eye in Markdown.
function _ratio_cell(r::Real)
    isnan(r) && return "—"
    s = fmt_ratio(r)
    if r >= 1.1
        return "🔴 " * s        # slower by >=10%
    elseif r <= 0.91
        return "🟢 " * s        # faster by >=10%
    else
        return s
    end
end

# Median of a vector of times, robust to empties and unsorted input.
function _median(times)
    xs = sort(collect(Float64, times))
    n = length(xs)
    n == 0 && return NaN
    return isodd(n) ? xs[(n + 1) ÷ 2] : (xs[n ÷ 2] + xs[n ÷ 2 + 1]) / 2
end

# Split a full AD key "<prefix><scenario>/<backend>" into its parts.
function _ad_parts(key::AbstractString, prefix::AbstractString)
    rest = key[(length(prefix) + 1):end]
    idx = findlast('/', rest)
    idx === nothing && return (rest, "")
    return (rest[1:(idx - 1)], rest[(idx + 1):end])
end

# ---- AirspeedVelocity result loading --------------------------------------

# Recursively flatten a BenchmarkTools/JSON3 group into `path => median_ns`.
# Leaf groups have a "times" vector (nanoseconds); inner groups have "data".
function _flatten!(out::Dict{String, Float64}, node, prefix::String)
    (node isa AbstractDict || nameof(typeof(node)) === :Object) || return out
    if haskey(node, "times")
        times = node["times"]
        if !isempty(times)
            out[prefix] = _median(times)
        end
    elseif haskey(node, "data")
        for (k, v) in pairs(node["data"])
            key = String(k)
            next = isempty(prefix) ? key : prefix * "/" * key
            _flatten!(out, v, next)
        end
    end
    return out
end

# Locate `results_<pkg>@<rev>...json`, matching the rev as a prefix so a full
# SHA on the command line still finds a file benchpkg truncated.
function _find_results(
        dir::AbstractString, pkg::AbstractString,
        rev::AbstractString
    )
    candidates = filter(readdir(dir; join = true)) do f
        endswith(f, ".json") && occursin("results_" * pkg * "@", basename(f))
    end
    isempty(candidates) && error("no results json for $pkg in $dir")
    for f in candidates
        tag = match(r"@(.+)\.json$", basename(f))
        tag === nothing && continue
        t = tag.captures[1]
        t === nothing && continue
        if startswith(rev, t) || startswith(t, rev) || rev == t
            return f
        end
    end
    length(candidates) == 1 && return only(candidates)
    error("could not match rev $rev among $(basename.(candidates))")
end

@doc raw"""
    flatten_asv(dir, pkg, rev) -> Dict{String, Float64}

Read the AirspeedVelocity `results_<pkg>@<rev>.json` file in `dir` and return a
flat map from benchmark key path (joined with `/`) to its median time in
nanoseconds.

The `rev` is matched as a prefix of the rev embedded in the filename (and vice
versa), because the AirspeedVelocity action passes a full SHA while benchpkg
may truncate it on disk. `JSON3` must be available in the calling environment.
"""
function flatten_asv(
        dir::AbstractString, pkg::AbstractString,
        rev::AbstractString
    )
    JSON3 = _json3()
    file = _find_results(dir, pkg, rev)
    data = open(file, "r") do io
        Base.invokelatest(JSON3.read, read(io, String))
    end
    out = Dict{String, Float64}()
    _flatten!(out, data, "")
    return out
end

# ---- AirspeedVelocity comment sections ------------------------------------

function _most_changed_section(io, base, head)
    rows = Tuple{String, Float64, Float64, Float64}[]
    for (k, h) in head
        haskey(base, k) || continue
        b = base[k]
        (b <= 0 || h <= 0) && continue
        push!(rows, (k, b, h, h / b))
    end
    changed = filter(r -> abs(r[4] - 1) >= (RATIO_THRESHOLD - 1), rows)
    println(io, "### Most changed (median time)\n")
    if isempty(changed)
        println(
            io,
            "No benchmark moved by more than ",
            round(Int, (RATIO_THRESHOLD - 1) * 100),
            "%. ", length(rows), " benchmarks compared.\n"
        )
        return
    end
    sort!(changed; by = r -> abs(r[4] - 1), rev = true)
    println(io, "| Benchmark | base | PR | PR / base |")
    println(io, "|:--|--:|--:|--:|")
    for r in first(changed, TOP_N)
        println(
            io, "| `", r[1], "` | ", fmt_time(r[2]), " | ",
            fmt_time(r[3]), " | ", _ratio_cell(r[4]), " |"
        )
    end
    if length(changed) > TOP_N
        println(
            io, "\n", length(changed) - TOP_N,
            " further benchmarks changed (see full results below)."
        )
    end
    return println(io)
end

function _ad_section(io, base, head, prefix)
    isempty(prefix) && return
    ad_keys = filter(k -> startswith(k, prefix), keys(head))
    println(io, "### AD gradients (PR / base, median time)\n")
    if isempty(ad_keys)
        println(io, "No AD-gradient benchmarks in this run.\n")
        return
    end
    scenarios = String[]
    backends = String[]
    cell = Dict{Tuple{String, String}, Float64}()
    for k in ad_keys
        scen, back = _ad_parts(k, prefix)
        haskey(base, k) || continue
        b = base[k]
        h = head[k]
        (b <= 0 || h <= 0) && continue
        scen in scenarios || push!(scenarios, scen)
        back in backends || push!(backends, back)
        cell[(scen, back)] = h / b
    end
    if isempty(cell)
        println(
            io,
            "AD benchmarks ran but had no comparable base counterpart.\n"
        )
        return
    end
    sort!(scenarios)
    sort!(backends)
    print(io, "| Scenario |")
    for b in backends
        print(io, " ", b, " |")
    end
    println(io)
    print(io, "|:--|")
    for _ in backends
        print(io, "--:|")
    end
    println(io)
    for s in scenarios
        print(io, "| ", s, " |")
        for b in backends
            r = get(cell, (s, b), NaN)
            print(io, " ", _ratio_cell(r), " |")
        end
        println(io)
    end
    return println(
        io,
        "\nCells are PR median / base median. 🔴 ≥1.10 (slower), ",
        "🟢 ≤0.91 (faster). Blank = backend skipped on that scenario.\n"
    )
end

function _full_section(io, base, head, prefix)
    keys_all = sort(collect(keys(head)))
    has_ad = !isempty(prefix)
    non_ad = has_ad ? filter(k -> !startswith(k, prefix), keys_all) : keys_all
    ad = has_ad ? filter(k -> startswith(k, prefix), keys_all) : String[]
    println(io, "<details><summary>Full results</summary>\n")
    for (title, ks) in (
            ("Core benchmarks", non_ad),
            ("AD gradients (raw)", ad),
        )
        isempty(ks) && continue
        println(io, "\n#### ", title, "\n")
        println(io, "| Benchmark | base | PR | PR / base |")
        println(io, "|:--|--:|--:|--:|")
        for k in ks
            h = get(head, k, NaN)
            b = get(base, k, NaN)
            r = (b > 0 && h > 0) ? h / b : NaN
            println(
                io, "| `", k, "` | ", fmt_time(b), " | ",
                fmt_time(h), " | ", fmt_ratio(r), " |"
            )
        end
    end
    return println(io, "\n</details>")
end

@doc raw"""
    asv_comment(base, head; ad_prefix = "AD gradients/") -> String

Build a Markdown PR comment comparing two flat result maps (as returned by
[`flatten_asv`]).

`base` and `head` map benchmark key path to median nanoseconds. The comment
has three parts: a "most changed" summary (largest median-time moves), a
compact AD scenario x backend ratio matrix for keys under `ad_prefix`, and the
full table folded behind a `<details>` block. Set `ad_prefix = ""` to skip the
AD matrix and treat every benchmark as a core benchmark.
"""
function asv_comment(
        base::AbstractDict, head::AbstractDict;
        ad_prefix::AbstractString = "AD gradients/"
    )
    io = IOBuffer()
    println(io, "## Benchmark results\n")
    println(
        io,
        "Comparing PR head against the base branch ",
        "(median time; ratio = PR / base, <1 is faster).\n"
    )
    _most_changed_section(io, base, head)
    _ad_section(io, base, head, ad_prefix)
    _full_section(io, base, head, ad_prefix)
    println(
        io,
        "\n<sub>Generated from AirspeedVelocity results by ",
        "EpiAwarePackageTools.Benchmarks.</sub>"
    )
    return String(take!(io))
end

@doc raw"""
    asv_comment(dir, pkg, base_rev, head_rev; ad_prefix = "AD gradients/")
        -> String

Convenience wrapper that loads the AirspeedVelocity result files for `base_rev`
and `head_rev` from `dir` (via [`flatten_asv`]) and returns the comment.
"""
function asv_comment(
        dir::AbstractString, pkg::AbstractString,
        base_rev::AbstractString, head_rev::AbstractString;
        ad_prefix::AbstractString = "AD gradients/"
    )
    base = flatten_asv(dir, pkg, base_rev)
    head = flatten_asv(dir, pkg, head_rev)
    return asv_comment(base, head; ad_prefix = ad_prefix)
end

# ---- BenchmarkTools pair comparison ---------------------------------------

const CHANGE_THRESHOLD = 0.05  # 5% time change = ±5% bucket edge

# Time buckets for the summary table, keyed on PR time as a percentage of base
# (so < 100% is faster). Edges mirror around 100%.
const BUCKETS = [
    ("🟢 <50%", 50.0),
    ("🟢 50–75%", 75.0),
    ("🟢 75–95%", 95.0),
    ("⚪ 95–105%", 105.0),
    ("🔴 105–125%", 125.0),
    ("🔴 125–150%", 150.0),
    ("🔴 >150%", Inf),
]

# Map each benchmark key path (joined with " / ") to its minimum time (ns) and
# allocated memory (bytes). Minimum time is the stable like-for-like estimator.
function _index_results(BT, group)
    out = Dict{String, NamedTuple{(:time, :memory), Tuple{Float64, Float64}}}()
    for (keypath, trial) in Base.invokelatest(BT.leaves, group)
        name = join(string.(keypath), " / ")
        est = Base.invokelatest(minimum, trial)
        out[name] = (
            time = Float64(Base.invokelatest(BT.time, est)),
            memory = Float64(Base.invokelatest(BT.memory, est)),
        )
    end
    return out
end

struct _Row
    name::String
    base_time::Float64
    pr_time::Float64
    base_mem::Float64
    pr_mem::Float64
    time_ratio::Float64   # NaN when the benchmark is new or removed
    status::Symbol        # :both, :new (PR only), :removed (base only)
end

function _build_rows(pr, base)
    rows = _Row[]
    for name in sort(collect(union(keys(pr), keys(base))))
        inpr, inbase = haskey(pr, name), haskey(base, name)
        pt = inpr ? pr[name].time : NaN
        bt = inbase ? base[name].time : NaN
        pm = inpr ? pr[name].memory : NaN
        bm = inbase ? base[name].memory : NaN
        ratio = (inpr && inbase) ? pt / bt : NaN
        status = inpr && inbase ? :both : inpr ? :new : :removed
        push!(rows, _Row(name, bt, pt, bm, pm, ratio, status))
    end
    return rows
end

# `name => ratio` for each row whose PR/base time ratio is a regression at
# `threshold`, worst first.
function _regressed(rows, threshold::Real)
    hits = [
        r.name => r.time_ratio
            for r in rows if _is_regression(r.time_ratio, threshold)
    ]
    return sort(hits; by = last, rev = true)
end

function _check_threshold(threshold::Real)
    (isfinite(threshold) && threshold > 1) || throw(
        ArgumentError(
            "regression threshold must be a finite ratio above 1, got " *
                repr(threshold)
        )
    )
    return threshold
end

# The rows of a comparison. A `nothing` base is one that failed to run: every
# benchmark is then PR-only.
function _load_rows(
        pr_file::AbstractString, base_file::Union{Nothing, AbstractString}
    )
    BT = _benchmarktools()
    load_group(path) = Base.invokelatest(BT.load, path)[1]
    pr = _index_results(BT, load_group(pr_file))
    base = base_file === nothing ? empty(pr) :
        _index_results(BT, load_group(base_file))
    return _build_rows(pr, base)
end

@doc raw"""
    regressions(pr_file, base_file, threshold) -> Vector{Pair{String, Float64}}

The benchmarks that regressed between two BenchmarkTools result files.

Returns `name => ratio` for each benchmark whose PR/base minimum-time ratio is
at or above `threshold`, worst first. `threshold` is a ratio above 1, so `1.2`
flags a benchmark 20% or more slower than base. Benchmarks present in only one
file are never flagged, so a `nothing` `base_file` (a base that failed to run)
flags none. Names join the key path with `" / "`, as in
[`compare_comment`](@ref). `BenchmarkTools` must be available.
"""
function regressions(
        pr_file::AbstractString, base_file::Union{Nothing, AbstractString},
        threshold::Real
    )
    _check_threshold(threshold)
    return _regressed(_load_rows(pr_file, base_file), threshold)
end

function _gate_section(rows, threshold::Real, base_failed)
    hits = _regressed(rows, threshold)
    io = IOBuffer()
    println(
        io, "\n### Regression gate\n\nOn: the check fails when a benchmark ",
        "takes at least ", fmt_ratio(threshold), "× its base time."
    )
    if isempty(hits)
        println(io, "No benchmark reached it.")
    else
        println(io, length(hits), " benchmark(s) reached it:\n")
        for (name, ratio) in hits
            println(io, "- ", name, " (", fmt_ratio(ratio), "×)")
        end
    end
    isempty(base_failed) || println(
        io, "\nThe gate was not evaluated for the benchmarks whose base ",
        "failed to run."
    )
    return String(take!(io))
end

function _fmt_ratio_x(r)
    return isnan(r) ? "—" :
        string(
            r > 1 + CHANGE_THRESHOLD ? "🔴" :
            r < 1 - CHANGE_THRESHOLD ? "🟢" : "⚪",
            " ", round(r; digits = 2), "×"
        )
end

_sort_key(r) = isnan(r.time_ratio) ? Inf : abs(r.time_ratio - 1)

function _status_note(r)
    r.status === :new && return " *(new)*"
    r.status === :removed && return " *(removed)*"
    return ""
end

function _render_table(rows)
    isempty(rows) && return "_none_\n"
    io = IOBuffer()
    println(io, "| Benchmark | base | PR | time | memory |")
    println(io, "|---|---|---|---|---|")
    for r in rows
        memratio = (isnan(r.pr_mem) || isnan(r.base_mem) || r.base_mem == 0) ?
            NaN : r.pr_mem / r.base_mem
        println(
            io, "| ", r.name, _status_note(r),
            " | ", fmt_time(r.base_time),
            " | ", fmt_time(r.pr_time),
            " | ", _fmt_ratio_x(r.time_ratio),
            " | ", _fmt_ratio_x(memratio), " |"
        )
    end
    return String(take!(io))
end

function _bucket_index(pct)
    for (i, (_, edge)) in enumerate(BUCKETS)
        pct < edge && return i
    end
    return length(BUCKETS)
end

function _summary_table(rows, group_of, group_order)
    counts = Dict{String, Vector{Int}}()
    for r in rows
        isnan(r.time_ratio) && continue
        v = get!(counts, group_of(r.name), zeros(Int, length(BUCKETS)))
        v[_bucket_index(100 * r.time_ratio)] += 1
    end
    groups = String[]
    for g in group_order
        haskey(counts, g) && push!(groups, g)
    end
    for g in sort(collect(keys(counts)))
        g in groups || push!(groups, g)
    end
    io = IOBuffer()
    println(io, "| Group | ", join(first.(BUCKETS), " | "), " |")
    println(io, "|---|", repeat("---|", length(BUCKETS)))
    for g in groups
        cells = [c == 0 ? "·" : string(c) for c in counts[g]]
        println(io, "| ", g, " | ", join(cells, " | "), " |")
    end
    return String(take!(io))
end

@doc raw"""
    compare_comment(pr_file, base_file; ad_prefix = "AD gradients",
        backend_order = String[],
        marker = "<!-- benchmark-comparison -->",
        regression_threshold = nothing, base_failed = String[]) -> String

Compare two BenchmarkTools result files and build a Markdown PR comment.

`pr_file` and `base_file` are paths BenchmarkTools can `load`. `base_file` is
`nothing` when the base revision failed to run, and `base_failed` names the
benchmark groups (matrix cells) whose base failed: the comment then opens with
a note, and those benchmarks show the PR time only, marked *(new)*, with no
comparison. The comment
opens with `marker` (so the CI step can find and update its own comment), then
a bucketed summary table (counts of benchmarks per PR/base time bucket, grouped
into "Evaluation" plus one row per AD backend), then collapsed per-benchmark
tables for the non-AD ("Evaluation") and AD groups, each sorted by how much the
time moved.

Benchmarks whose key path starts with `ad_prefix` are treated as AD gradients,
grouped by their last path segment (the backend); pass `backend_order` to fix
the summary row order for known backends.

With `regression_threshold` set (a ratio above 1), the comment ends with a
regression gate section that names the benchmarks [`regressions`](@ref) flags
at that threshold. `BenchmarkTools` must be available.
"""
function compare_comment(
        pr_file::AbstractString, base_file::Union{Nothing, AbstractString};
        ad_prefix::AbstractString = "AD gradients",
        backend_order::AbstractVector{<:AbstractString} = String[],
        marker::AbstractString = "<!-- benchmark-comparison -->",
        regression_threshold::Union{Nothing, Real} = nothing,
        base_failed::AbstractVector{<:AbstractString} = String[]
    )
    regression_threshold === nothing || _check_threshold(regression_threshold)
    rows = _load_rows(pr_file, base_file)

    is_ad(name) = !isempty(ad_prefix) && startswith(name, ad_prefix)
    group_of(name) = is_ad(name) ?
        String(split(name, " / ")[end]) : "Evaluation"
    group_order = vcat(["Evaluation"], collect(String, backend_order))

    all_sorted = sort(rows; by = _sort_key, rev = true)
    eval_rows = filter(r -> !is_ad(r.name), all_sorted)
    ad_rows = filter(r -> is_ad(r.name), all_sorted)

    io = IOBuffer()
    println(io, marker)
    println(io, "## Benchmark comparison vs base\n")
    isempty(base_failed) || println(
        io, "> **The base revision failed to run for: ",
        join(base_failed, ", "), ".**\n> Those benchmarks show the PR time ",
        "only, marked *(new)*, and are not compared.\n"
    )
    if any(r -> !isnan(r.time_ratio), rows)
        println(
            io,
            "Minimum time per call. Buckets are **PR time as a % of base, so ",
            "lower is faster** (🟢 faster, ⚪ within ",
            round(Int, 100CHANGE_THRESHOLD),
            "%, 🔴 slower). Counts of benchmarks per bucket:\n"
        )
        print(io, _summary_table(rows, group_of, group_order))
    else
        println(io, "Minimum time per call. Nothing to compare with.")
    end
    println(
        io, "\n<details><summary><b>Evaluation</b> — ", length(eval_rows),
        " benchmarks (by time change)</summary>\n"
    )
    print(io, _render_table(eval_rows))
    println(io, "\n</details>")
    println(
        io, "\n<details><summary><b>AD gradients</b> — ", length(ad_rows),
        " benchmarks (by time change)</summary>\n"
    )
    print(io, _render_table(ad_rows))
    println(io, "\n</details>")
    regression_threshold === nothing ||
        print(io, _gate_section(rows, regression_threshold, base_failed))
    return String(take!(io))
end

# ---- in-process suite runner ----------------------------------------------

@doc raw"""
    assert_checkout_under_test(root)

Fail unless the package whose `Project.toml` is at `root` is loaded from `root`.

A benchmark environment that resolves the registered release instead of the
checkout times the wrong code: the before and after numbers then compare two
copies of the same release, and a comment reports them as if they tested the
pull request. This reads the package's name and UUID from `root/Project.toml`,
finds it among the loaded modules, and throws an error naming both directories
when its source is anywhere else. It also throws when the package is not loaded
at all, so a suite that never reached the package cannot pass either.
`benchmark/run.jl` calls it after loading the suite.
"""
function assert_checkout_under_test(root::AbstractString)
    toml = joinpath(root, "Project.toml")
    isfile(toml) || error("no Project.toml at $root: nothing to check")
    proj = Pkg.TOML.parsefile(toml)
    name, uuid = get(proj, "name", nothing), get(proj, "uuid", nothing)
    (name === nothing || uuid === nothing) &&
        error("$toml names no package, so no checkout can be under test")
    id = Base.PkgId(Base.UUID(uuid), name)
    mod = get(Base.loaded_modules, id, nothing)
    mod === nothing && error(
        "$name is not loaded, so the benchmarks did not exercise the " *
            "checkout at $root"
    )
    got = pkgdir(mod)
    got !== nothing && realpath(got) == realpath(root) && return nothing
    error(
        "the benchmark environment loaded $name from $(repr(got)), not the ",
        "checkout at $(repr(realpath(root))); these numbers would not test ",
        "the change. Develop the checkout into the benchmark environment ",
        "(`Pkg.develop(path = ...)`)."
    )
end

@doc raw"""
    run_suite(suite; out_file = nothing, seconds = 1, verbose = true)

Run a BenchmarkTools `BenchmarkGroup` and optionally save it to JSON.

`suite` is the package's own `SUITE` (built by its `benchmarks.jl`); this only
owns the run/save boilerplate. A short per-benchmark `seconds` budget keeps CI
affordable while the minimum-time estimator used in [`compare_comment`] stays
stable well below the BenchmarkTools default. Returns the results group; when
`out_file` is given it is also saved there. `BenchmarkTools` must be available.
"""
function run_suite(
        suite; out_file::Union{Nothing, AbstractString} = nothing,
        seconds::Real = 1, verbose::Bool = true
    )
    BT = _benchmarktools()
    results = Base.invokelatest(
        BT.run, suite; verbose = verbose, seconds = seconds
    )
    if out_file !== nothing
        Base.invokelatest(BT.save, out_file, results)
    end
    return results
end

# ---- interleaved rounds ----------------------------------------------------

# Combine `a` and `b`, two result nodes of the same shape, keeping the trial
# with the smaller minimum time at every leaf. A leaf present in only one of
# them is kept as it is.
function _min_node(BT, a, b)
    if a isa BT.BenchmarkGroup && b isa BT.BenchmarkGroup
        out = BT.BenchmarkGroup(copy(a.tags), Dict{Any, Any}())
        for k in union(keys(a.data), keys(b.data))
            out.data[k] = if haskey(a.data, k) && haskey(b.data, k)
                _min_node(BT, a.data[k], b.data[k])
            else
                get(a.data, k, get(b.data, k, nothing))
            end
        end
        return out
    end
    ta = Base.invokelatest(BT.time, Base.invokelatest(minimum, a))
    tb = Base.invokelatest(BT.time, Base.invokelatest(minimum, b))
    return tb < ta ? b : a
end

@doc raw"""
    min_merge(out_file, in_files)

Merge the BenchmarkTools result files `in_files`, one per round, into
`out_file`, keeping at each benchmark the trial with the smallest minimum time.

The interleaved benchmark workflow (`benchmark_interleaved = true`) runs the
base and the pull request revision alternately on one runner for several
rounds, then merges the rounds of each revision with this function. The
minimum is the estimator [`compare_comment`] already uses, so a round disturbed
by a noisy neighbour does not move the result. `BenchmarkTools` must be
available.
"""
function min_merge(
        out_file::AbstractString, in_files::AbstractVector{<:AbstractString}
    )
    isempty(in_files) && error("min_merge needs at least one results file")
    BT = _benchmarktools()
    groups = [Base.invokelatest(BT.load, f)[1] for f in in_files]
    # The whole walk runs in the latest world: `BT` was loaded after this
    # method was compiled, so its types and constructors are too new here.
    merged = Base.invokelatest(reduce, (a, b) -> _min_node(BT, a, b), groups)
    Base.invokelatest(BT.save, out_file, merged)
    return out_file
end

# ---- unregistered `[sources]` bootstrap ------------------------------------

# benchpkg installs the benchmarked package into its own temp project, and
# Pkg only honours `[sources]` of the *active* project — so a git-pinned,
# unregistered dependency fails there with "<Dep> has no known versions!"
# Registries are depot-level (visible everywhere), so the fix is a
# throwaway registry of the pinned revisions, built by
# [`bootstrap_sources_registry`] via `LocalRegistry` (lazily loaded). Path
# sources resolve relative to the environment or are staged in place, and are
# not registered. No-op when `[sources]` has only those.

@doc raw"""
The scratch registry the benchmark CI bootstraps into the runner's depot.
"""
const SCRATCH_REGISTRY = "EpiAwareScratch"

# The registry's git commits need an identity, and a bare CI runner has none
# configured. Pass it explicitly rather than depending on the runner's git
# config; the registry is thrown away with the runner, so the identity is
# cosmetic.
const _SCRATCH_GITCONFIG = Dict(
    "user.name" => "EpiAwarePackageTools",
    "user.email" => "noreply@epiaware.invalid"
)

const _Source = @NamedTuple{name::String, url::String, rev::String}

@doc raw"""
    git_sources(project) -> Vector{@NamedTuple{name, url, rev}}

The git-pinned entries of a project's `[sources]` section, sorted by name.

`project` is a package directory or a path to a `Project.toml`. Entries pinned
by `path` are skipped (they need no registration) and a missing file yields an
empty vector. `rev` is `""` when the pin names no revision.
"""
function git_sources(project::AbstractString)
    file = isdir(project) ? joinpath(project, "Project.toml") : project
    isfile(file) || return _Source[]
    toml = Pkg.TOML.parsefile(file)
    out = _Source[]
    for (name, entry) in get(toml, "sources", Dict{String, Any}())
        entry isa AbstractDict || continue
        haskey(entry, "url") || continue
        push!(
            out, (
                name = String(name), url = String(entry["url"]),
                rev = String(get(entry, "rev", "")),
            )
        )
    end
    sort!(out; by = s -> s.name)
    return out
end

# Whether any registry reachable from the current depot knows the name. A
# registered dependency resolves by name everywhere already, so the bootstrap
# leaves it alone.
function _is_registered(
        name::AbstractString;
        ignore_registry::AbstractString = SCRATCH_REGISTRY
    )
    for reg in Pkg.Registry.reachable_registries()
        reg.name == ignore_registry && continue
        any(p -> p.name == name, values(reg.pkgs)) && return true
    end
    return false
end

@doc raw"""
    unregistered_sources(project; ignore_registry = SCRATCH_REGISTRY)
        -> Vector{@NamedTuple{name, url, rev}}

The git-pinned `[sources]` entries of `project` ([`git_sources`](@ref)) whose
package name no registry reachable from the current depot knows.

These are the pins that cannot resolve in an environment that installs the
package as a dependency, and so the ones [`bootstrap_sources_registry`](@ref)
registers.

The scratch registry named by `ignore_registry` is not counted as knowing a
name. A CI runner restores its depot from a cache, so a scratch registry
written by an earlier run can still be sitting there; were it counted, a pin
moved to a new revision since would look "registered" and be skipped, and the
benchmark would silently resolve the stale revision.
"""
function unregistered_sources(
        project::AbstractString;
        ignore_registry::AbstractString = SCRATCH_REGISTRY
    )
    return filter(git_sources(project)) do s
        !_is_registered(s.name; ignore_registry = ignore_registry)
    end
end

@doc raw"""
    bootstrap_sources_registry(project = pwd(); depot, registry_name,
        work_dir, gitconfig) -> Vector{String}

Register `project`'s unregistered git-pinned `[sources]` dependencies into a
scratch registry in `depot`, and return the names registered.

Each pin is cloned at its `rev` and registered with `LocalRegistry` (loaded
at call time) into `<depot>/registries/<registry_name>`, without pushing
anywhere. Registries are depot-level, so the dependency then resolves *by
name* in every environment on that machine, including the temp project
`benchpkg` builds.

Any existing `<registry_name>` registry in `depot` is removed first, every
call: a scratch registry restored from a CI cache is stale by construction
(an unregistered pin's version never bumps when its revision moves), and a
leftover entry for a dependency that has since reached a real registry
causes a registry hash mismatch. Unconditional removal retires it cleanly.

A project with no unregistered git pins is a no-op. A pin on a name a real
registry already knows cannot be honoured (the benchmark environment
resolves it from the registry, not the pin), so it is warned about instead.

`git` must be on the path. Registration is not transitive: a pinned
dependency that itself pins an unregistered dependency needs both pinned
in the benchmarked package.
"""
function bootstrap_sources_registry(
        project::AbstractString = pwd();
        depot::AbstractString = first(DEPOT_PATH),
        registry_name::AbstractString = SCRATCH_REGISTRY,
        work_dir::AbstractString = mktempdir(),
        gitconfig::AbstractDict = _SCRATCH_GITCONFIG
    )
    registry = joinpath(depot, "registries", registry_name)
    # Decided before the scratch registry is removed, so `ignore_registry`
    # (not real absence) is what keeps a stale entry from masking a moved
    # pin as already registered.
    sources = unregistered_sources(project; ignore_registry = registry_name)
    # A pin a real registry already knows can't be honoured; warn
    # rather than silently pretend it took effect.
    for s in git_sources(project)
        any(u -> u.name == s.name, sources) && continue
        @warn "the [sources] pin on $(s.name) (a registered package) is " *
            "ignored by the benchmark environment, which resolves the " *
            "registered version rather than the pinned revision " *
            "\"$(s.rev)\" at $(s.url)"
    end
    # Unconditional, before the early return: see docstring for why.
    rm(registry; recursive = true, force = true)
    isempty(sources) && return String[]
    LR = _localregistry()
    config = Dict{String, String}(gitconfig)
    mkpath(dirname(registry))
    Base.invokelatest(
        LR.create_registry, registry, "file://" * registry;
        description = "Scratch registry for unregistered [sources] pins.",
        push = false, gitconfig = config
    )
    registered = String[]
    for s in sources
        clone = joinpath(work_dir, s.name)
        try
            run(`git clone --quiet $(s.url) $clone`)
            isempty(s.rev) || run(`git -C $clone checkout --quiet $(s.rev)`)
        catch e
            error(
                "could not clone the [sources] pin $(s.name) from " *
                    "$(s.url) at rev \"$(s.rev)\": $e"
            )
        end
        Base.invokelatest(
            LR.register, clone; registry = registry,
            repo = s.url, push = false, gitconfig = config
        )
        push!(registered, s.name)
    end
    return registered
end

end # module Benchmarks
