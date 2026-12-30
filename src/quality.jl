# Generic package-quality wrappers: Aqua, JET, and ExplicitImports over a
# target module. The only per-package input is the module (and an
# ExplicitImports `ignore` list for unavoidably non-public imports).

# Validate `env` is a usable isolated project (Project.toml + runtests.jl),
# returning the runner path. Raises directly (not via @test) so a malformed
# env fails immediately rather than as a Test.TestSetException. Shared by
# test_jet's env path and _test_formatting_env in qa.jl.
function _validate_isolated_env(env::AbstractString, label::AbstractString)
    isdir(env) && isfile(joinpath(env, "Project.toml")) ||
        error("$label env $env has no Project.toml")
    runner = joinpath(env, "runtests.jl")
    isfile(runner) || error("$label env $env has no runtests.jl")
    return runner
end

# Instantiate `env` (already `_validate_isolated_env`-checked) and run
# `runner` in a subprocess, returning whether it exited zero. Isolates a
# heavy QA dependency (JET / Runic) from the test environment;
# callers wrap the result in their own labelled @testset/@test.
function _run_isolated_env(env::AbstractString, runner::AbstractString)
    err = _instantiate_isolated_env(env)
    err === nothing || error(err)
    result = run(
        pipeline(
            `$(Base.julia_cmd()) --project=$env $runner`,
            stdout = stdout, stderr = stderr
        );
        wait = true
    )
    return result.exitcode == 0
end

# Resolve and, unless `instantiate = false`, instantiate `env`, returning
# `nothing` on success or the resolver failure message (for example a dependency
# that does not yet support this Julia). Any other error rethrows. The active
# project is always restored.
function _instantiate_isolated_env(
        env::AbstractString; instantiate::Bool = true
    )
    Pkg = _require_pkg("44cfe95a-1eb2-52ea-b672-e2afdf69b78f", "Pkg")
    current = Base.active_project()
    return try
        # See `test_aqua` for why this goes through `invokelatest`; masks
        # locally if Pkg was already loaded, but reproduces on a clean CI run.
        Base.invokelatest(Pkg.activate, env)
        # Resolve first: an environment that sources the package by path
        # records the package's dependencies in its manifest, and `instantiate`
        # alone keeps a manifest from before the package gained a dependency.
        Base.invokelatest(Pkg.resolve)
        instantiate && Base.invokelatest(Pkg.instantiate)
        nothing
    catch e
        # Only an unsatisfiable resolve (a dependency not yet supporting this
        # Julia) is reported. Network errors, interrupts and the like rethrow.
        e isa InterruptException && rethrow()
        Base.invokelatest(isa, e, Pkg.Resolve.ResolverError) || rethrow()
        sprint(showerror, e)
    finally
        Base.invokelatest(Pkg.activate, current)
    end
end

@doc raw"""
    test_aqua(mod; kwargs...)

Run the standard Aqua.jl quality suite over `mod`.

Wraps the individual `Aqua.test_*` checks (unbound args, undefined exports,
project extras, stale deps, deps compat, undocumented names, piracies,
ambiguities) in one `@testset`. Keyword arguments forward to each check that
accepts them, so a package can relax a single check without re-listing the rest
(e.g. `test_aqua(MyPkg; ambiguities = false)` to skip the ambiguity check).

`stale_deps` also accepts a `NamedTuple` of keywords forwarded to
`Aqua.test_stale_deps` (e.g. `stale_deps = (; ignore = [:LinearAlgebra])`), so
a package that deliberately keeps a dependency ahead of using it can
allow just that one rather than disabling the whole check with `false`.

Aqua must be a dependency of the calling test environment.
"""
function test_aqua(
        mod::Module; ambiguities = true, unbound_args = true,
        undefined_exports = true, project_extras = true, stale_deps = true,
        deps_compat = true, undocumented_names = true, piracies = true
    )
    Aqua = _require_pkg("4c88cf16-eb10-579e-8560-4a9242c79595", "Aqua")
    return @testset "Aqua.jl: $(nameof(mod))" begin
        unbound_args && @testset "unbound args" begin
            Base.invokelatest(Aqua.test_unbound_args, mod)
        end
        undefined_exports && @testset "undefined exports" begin
            Base.invokelatest(Aqua.test_undefined_exports, mod)
        end
        project_extras && @testset "project extras" begin
            Base.invokelatest(Aqua.test_project_extras, mod)
        end
        stale_deps !== false && @testset "stale deps" begin
            sd_kwargs = stale_deps isa NamedTuple ? stale_deps : NamedTuple()
            Base.invokelatest(Aqua.test_stale_deps, mod; sd_kwargs...)
        end
        deps_compat && @testset "deps compat" begin
            Base.invokelatest(Aqua.test_deps_compat, mod)
        end
        undocumented_names && @testset "undocumented names" begin
            Base.invokelatest(Aqua.test_undocumented_names, mod)
        end
        piracies && @testset "piracies" begin
            Base.invokelatest(Aqua.test_piracies, mod)
        end
        ambiguities && @testset "ambiguities" begin
            Base.invokelatest(Aqua.test_ambiguities, mod)
        end
    end
end

# A submodule found by `ExplicitImports.find_submodules(mod)` is a package
# extension (rather than a genuine submodule) exactly when `Base.get_extension`
# resolves its name back to it. Extensions are self-parented (their
# `parentmodule` is themselves), so they are never a true submodule of `mod`.
function _is_package_extension(EI, sub::Module, mod::Module)
    return sub !== mod && Base.get_extension(mod, nameof(sub)) === sub
end

# Names any loaded extension of `mod` imports in a way ExplicitImports would
# flag. `find_submodules` only sees an extension when it happens to be
# loaded, so folding these names into every check's `ignore` removes that
# load-order dependence; the actual pass/fail verdict still comes
# from the `check_*` functions below.
function _extension_ignore_names(EI, mod::Module)
    names = Symbol[]
    for (sub, path) in EI.find_submodules(mod)
        (path === nothing || !_is_package_extension(EI, sub, mod)) && continue
        for row in EI.improper_explicit_imports_nonrecursive(
                sub, path;
                strict = false
            )
            push!(names, row.name)
        end
        for row in EI.explicit_imports_nonrecursive(sub, path)
            push!(names, row.name)
        end
    end
    return Tuple(unique(names))
end

@doc raw"""
    test_explicit_imports(mod; ignore = (), implicit_ignore = ignore)

Run the ExplicitImports.jl conformance checks over `mod`.

Asserts there are no stale explicit imports, no implicit imports, that every
explicit import is public in its source module, and that imports come from their
owning module.

  - `ignore` — a tuple of `Symbol`s for unavoidable non-public explicit
    imports (e.g. an upstream internal used by an extension); forwarded to
    `check_all_explicit_imports_are_public`.
  - `implicit_ignore` — a tuple of names that are legitimately implicit and
    must not fail `check_no_implicit_imports`; defaults to `ignore`. The common
    case is a `@reexport using SomePkg`, which makes the bare module name
    `SomePkg` an implicit import that no amount of explicit listing removes —
    pass `implicit_ignore = (:SomePkg,)` so a reexporting package conforms.

Package extensions are handled automatically: an extension imports its parent's
(and its trigger's) internals by design, and ExplicitImports walks an extension
only when it is loaded, so the verdict would otherwise flip with
extension-load order.
The names a loaded extension imports are folded into every check's
`ignore` here, so the verdict is independent of whether extensions are loaded and
adopters do not need to enumerate their extensions' import lists by hand.

ExplicitImports must be a dependency of the calling test environment.
"""
function test_explicit_imports(
        mod::Module; ignore::Tuple = (),
        implicit_ignore::Tuple = ignore
    )
    EI = _require_pkg("7d51a73a-1435-4ff3-83d9-f097790105c7", "ExplicitImports")
    ext_ignore = Base.invokelatest(_extension_ignore_names, EI, mod)
    ei = (ignore..., ext_ignore...)
    ii = (implicit_ignore..., ext_ignore...)
    return @testset "ExplicitImports: $(nameof(mod))" begin
        @test Base.invokelatest(
            EI.check_no_stale_explicit_imports, mod;
            ignore = ext_ignore
        ) === nothing
        @test Base.invokelatest(
            EI.check_no_implicit_imports, mod;
            ignore = ii
        ) === nothing
        @test Base.invokelatest(
            EI.check_all_explicit_imports_are_public, mod;
            ignore = ei
        ) === nothing
        @test Base.invokelatest(
            EI.check_all_explicit_imports_via_owners, mod;
            ignore = ext_ignore
        ) === nothing
    end
end

# Walk a parsed expression tree looking for top-level `using`/`import`,
# tracking the current source line for reporting. Recurses only into forms
# that do not introduce a new scope (:toplevel, :block, :if, :macrocall);
# a `module`/`baremodule` node starts its own scope and is left un-recursed,
# since its own using/import is exempt. Other forms cannot lexically contain
# using/import (Julia rejects that at parse time).
function _scan_scope!(
        violations::Vector{Tuple{Int, String}}, expr,
        line::Base.RefValue{Int}
    )
    if expr isa LineNumberNode
        line[] = expr.line
        return violations
    end
    expr isa Expr || return violations
    if expr.head in (:using, :import)
        push!(violations, (line[], string(expr)))
    elseif expr.head in (:toplevel, :block, :if, :macrocall)
        for a in expr.args
            _scan_scope!(violations, a, line)
        end
    end
    return violations
end

# `(line, statement text)` for every `using`/`import` in `path` that sits in
# the file's own top-level (module) scope — see `_scan_scope!`.
function _toplevel_import_violations(path::AbstractString)
    parsed = Meta.parseall(read(path, String); filename = path)
    violations = Tuple{Int, String}[]
    _scan_scope!(violations, parsed, Ref(0))
    return violations
end

# `(path, line, statement text)` for every scattered top-level `using`/
# `import` under `root`, treating `main_file` as exempt (see `_scan_scope!`).
# A pure filesystem walk, unlike [`test_import_centralisation`](@ref) which
# resolves `root`/`main_file` from a live `Module` via `pathof`.
function _import_centralisation_violations(
        root::AbstractString,
        main_file::Union{Nothing, AbstractString} = nothing
    )
    violations = Tuple{String, Int, String}[]
    for (dirpath, _, files) in walkdir(root)
        for f in files
            endswith(f, ".jl") || continue
            path = joinpath(dirpath, f)
            path == main_file && continue
            for (line, text) in _toplevel_import_violations(path)
                push!(violations, (path, line, text))
            end
        end
    end
    return violations
end

@doc raw"""
    test_import_centralisation(mod::Module)

Assert every genuine `using`/`import` in `mod`'s package sits in the
top-level module file, not scattered across `include`d source files.

Walks every `.jl` file under `mod`'s package `src/` directory (as located
via `pathof(mod)`) and parses it looking for a `using`/`import` that shares
the file's own top-level scope — exactly the scope an `include`d file's
statements run in once spliced into the parent module. The main module
file itself is exempt (that is precisely where imports should live). A
nested `module`/`baremodule` block defined inside an included file (e.g. a
`Benchmarks`- or `DocsBuild`-style helper submodule) starts its own fresh
scope, so its own top-level `using`/`import` is exempt too.

Lazy, call-time dependency loads (`_require_pkg(...)`, `Base.require(...)`
inside a function body) are ordinary function calls, not `using`/`import`
syntax — and Julia disallows `using`/`import` inside a function entirely —
so they never trigger this check.
"""
function test_import_centralisation(mod::Module)
    main_file = pathof(mod)
    return @testset "Import centralisation: $(nameof(mod))" begin
        if main_file === nothing
            @test_skip "no source file for $(nameof(mod)) (pathof === nothing)"
            return nothing
        end
        offenders = _import_centralisation_violations(
            dirname(main_file), main_file
        )
        if !isempty(offenders)
            for (path, line, text) in offenders
                @error "Scattered top-level import" path line text
            end
        end
        @test isempty(offenders)
    end
end

# --- Eager option validation --------------------------------------

# A name outside `valid`, matching its element flavour (Symbol vs
# AbstractString) so it round-trips through the caller's own error
# formatting. Length exceeds every entry of `valid` by construction (the
# "fuzz_" prefix), so no retry loop is needed to guarantee exclusion.
function _random_name_excluding(valid, rng::Random.AbstractRNG)
    as_symbol = !isempty(valid) && first(valid) isa Symbol
    width = max(12, maximum(length ∘ string, valid; init = 0))
    candidate = "fuzz_" * Random.randstring(rng, 'a':'z', width)
    return as_symbol ? Symbol(candidate) : candidate
end

@doc raw"""
    test_option_validation(f, valid; n = 50, rng = Random.default_rng())

Fuzz `f`'s eager validation of a named option.

Calls `f(bad)` with `n` random names outside `valid` and asserts each call
throws, with an error message naming the rejected value and listing every
entry of `valid` (the convention `scaffold`'s own licence check follows) —
so a caller who mistypes an option name gets an immediate, self-explaining
failure rather than a value silently ignored and the mistake surfacing
later, far from its cause.

`f` is any single-argument callable performing the validation itself (and
throwing on rejection). A function that accepts a whole bag of named
options (keyword arguments, a scenario/backend registry, a set of sweep
axes) is exercised by wrapping it so one bad key reaches it, e.g.
`test_option_validation(k -> configure(; Dict(k => true)...), VALID_KEYS)`.

`valid` is the collection of legitimate values `f` accepts (`Symbol`s or
`AbstractString`s); fuzzed names are drawn from the same flavour so they
round-trip through `f`'s own formatting.

```julia
test_option_validation(
    lic -> EpiAwarePackageTools._validate_license(lic),
    EpiAwarePackageTools.SUPPORTED_LICENSES)
```
"""
function test_option_validation(
        f, valid; n::Integer = 50,
        rng::Random.AbstractRNG = Random.default_rng()
    )
    return @testset "option validation" begin
        for _ in 1:n
            bad = _random_name_excluding(valid, rng)
            caught = nothing
            try
                f(bad)
            catch err
                caught = err
            end
            @testset "rejects $(repr(bad))" begin
                @test caught !== nothing
                if caught !== nothing
                    msg = sprint(showerror, caught)
                    @test occursin(string(bad), msg)
                    for v in valid
                        @test occursin(string(v), msg)
                    end
                end
            end
        end
    end
end

# --- README section structure -----------------------------------------------

@doc raw"""
    STANDARD_README_SECTIONS

The standard EpiAware README section structure, in order, used as the default
`required` set by [`test_readme_sections`](@ref).

The order mirrors the sections the kit itself renders into a managed README —
Contributing, then the citation section (`## How to cite`), then Code of
conduct — so a freshly scaffolded package passes the `order = true` check out of
the box. The Contributing group therefore precedes the citing/license group by
design; a README that hand-places a `## License` or `## Supporting and citing`
section *above* Contributing must move it below to conform, rather than this
order being flipped (flipping it would fail every fresh scaffold, whose managed
block renders Contributing first).

Each entry is a tuple of accepted `##`-heading texts (case-insensitive,
substring match), and the check passes if any variant is present; the H1 title
and the badge block (between the markers, refreshed by `update`) precede these
and are checked separately. A package may title the equivalent section
differently (e.g. "Getting started" vs "Usage"), so a tuple lists the accepted
alternatives. Extend or relax it per package via the `required` keyword of
[`test_readme_sections`](@ref).
"""
const STANDARD_README_SECTIONS = [
    ("Why", "Overview", "Features", "About"),
    ("Getting started", "Usage", "Quickstart", "Quick start"),
    # One bullet per sibling package, placed after Getting started
    # and before Documentation. Replaces "What packages work well with X?",
    # which `STALE_README_HEADINGS` reports as drift.
    ("Related packages",),
    ("Documentation", "Where to learn more", "Learn more"),
    ("Contributing",),
    # "Cite" accepts the managed `## How to cite` heading
    # (`_render_standard_sections`), so a fresh scaffold passes out of the
    # box without a hand-authored License/Supporting section.
    ("Citing", "Citation", "Cite", "License", "Supporting"),
]

@doc raw"""
    MANAGED_README_SECTIONS

The standard sections the kit manages, in the order `update` renders
them between the `standard-sections` markers (see [`scaffold`](@ref)).

The managed block is *appended* to a README that carries none of these sections
yet, so a package-owned section (commonly `## License`) can end up above,
between, or below the sections the kit writes. Only the order *within* the block
is the kit's to guarantee, and that is what [`test_readme_sections`](@ref)
checks when the markers are present.
"""
const MANAGED_README_SECTIONS = [
    ("Contributing",), ("How to cite",), ("Code of conduct",),
]

@doc raw"""
    STALE_README_HEADINGS

Retired README headings, each paired with the heading that replaced it, reported
as drift by [`test_readme_sections`](@ref).

A renamed section would otherwise be caught only as a missing section, which
says what is absent but not what to rename. Each entry is a
`Regex => replacement` pair; the regex is matched against every `##`-level (and
deeper) heading text, so a heading that carries the package name still matches.

The one entry today is the old `What packages work well with X?`, replaced
by `## Related packages`.
"""
const STALE_README_HEADINGS = [
    r"what packages work well with"i => "Related packages",
]

# Render one section group as a human-readable label for failure messages.
_section_label(group::Tuple) = join(group, " / ")

# True when `heading` matches `group` (a tuple of accepted heading texts),
# case-insensitively as a substring.
function _matches_section(heading::AbstractString, group::Tuple)
    return any(v -> occursin(lowercase(v), lowercase(heading)), group)
end

# True when any heading line of `readme` matches `group` (a tuple of accepted
# heading texts), case-insensitively as a substring. `headings` is the ordered
# vector of heading texts already extracted from the README.
function _has_section(headings::Vector{String}, group::Tuple)
    return any(h -> _matches_section(h, group), headings)
end

# Index of the first heading at or after `from` matching `group`, or `nothing`
# when absent.
function _section_index(headings::Vector{String}, group::Tuple; from::Int = 1)
    return findnext(h -> _matches_section(h, group), headings, from)
end

# True when the `required` groups appear as an ordered *subsequence* of
# `headings`. Extra package-owned headings may interleave anywhere, including
# ones that also match a group — a `## License` above the managed block does
# not stand in for `## How to cite` below it. A group absent from
# `headings` is skipped here (reported by the presence check instead).
# Greedy earliest-match is optimal for subsequence containment.
function _sections_in_order(headings::Vector{String}, required)
    from = 1
    for group in required
        _has_section(headings, group) || continue
        i = _section_index(headings, group; from = from)
        i === nothing && return false
        from = i + 1
    end
    return true
end

# The headings inside the managed standard-sections block, or `nothing`
# when the README carries no markers. `scaffold.jl` owns the marker
# constants; this file is included first, so they are referenced at call
# time.
function _managed_block_headings(body::AbstractString)
    si = findfirst(STANDARD_SECTIONS_START, body)
    ei = findlast(STANDARD_SECTIONS_END, body)
    (si === nothing || ei === nothing || first(ei) <= last(si)) &&
        return nothing
    return _readme_headings(body[(last(si) + 1):(first(ei) - 1)])
end

# The README file a caller's `path` names: `path` itself when it is a file,
# otherwise the `README.md` inside it. Shared by every README check so they all
# accept a package root or a direct file path.
function _readme_file(path::AbstractString)
    return isdir(path) ? joinpath(path, "README.md") : path
end

# True when git ignores `file`. False when `file` is tracked, not ignored, or
# not inside a git repository (or git is unavailable), so the scans still run
# there. Generated docs pages are gitignored.
function _git_ignored(file::AbstractString)
    git = Sys.which("git")
    git === nothing && return false
    path = abspath(file)
    dir = dirname(path)
    isdir(dir) || return false
    cmd = ignorestatus(`$git -C $dir check-ignore -q $path`)
    return run(pipeline(cmd; stderr = devnull)).exitcode == 0
end

# The name a README check labels its testset with: the directory holding the
# README (i.e. the package root), which is what a caller recognises in the
# test output.
_readme_label(file::AbstractString) = basename(dirname(abspath(file)))

# The text between the badges (or the title, without a badge block) and the
# first section, as one line. Code, comments, quotes, tables, images and HTML
# are not part of the opening.
function _readme_lead(body::AbstractString)
    start = findfirst(BADGES_END, body)
    rest = start === nothing ? body :
        SubString(body, nextind(body, last(start)))
    kept = String[]
    in_fence = in_comment = false
    for line in split(rest, '\n')
        s = strip(line)
        startswith(s, "```") && (in_fence = !in_fence; continue)
        startswith(s, "<!--") && (in_comment = true)
        if in_comment
            occursin("-->", s) && (in_comment = false)
            continue
        end
        in_fence && continue
        startswith(s, r"##+\s") && break
        (isempty(s) || startswith(s, r"#|<|\||>|!|\[!")) && continue
        push!(kept, String(s))
    end
    return join(kept, " ")
end

# Whether `lead` reads "Name is a ...", for the package the title names.
function _opens_with_is_a(body::AbstractString, lead::AbstractString)
    title = match(r"(?m)^#[ \t]+([A-Za-z0-9_]+)", body)
    title === nothing && return false
    name = _regex_escape(something(title.captures[1]))
    pattern = "^[`*_]*" * name * "(\\.jl)?[`*_]*\\s+is\\s+an?\\b"
    return occursin(Regex(pattern), lead)
end

# Extract the ordered `##`-level (or deeper) Markdown heading texts from a
# README body, ignoring the H1 title and fenced code blocks (so a `#` inside a
# ```code``` block is not mistaken for a heading).
function _readme_headings(body::AbstractString)
    headings = String[]
    in_fence = false
    for line in split(body, '\n')
        s = strip(line)
        if startswith(s, "```")
            in_fence = !in_fence
            continue
        end
        in_fence && continue
        m = match(r"^(#{2,6})\s+(.+?)\s*$", s)
        m === nothing && continue
        # The capture is typed Union{Nothing, SubString} even though it
        # always matches here; the guard avoids a String(::Nothing) call
        # that JET would flag.
        text = m.captures[2]
        text === nothing || push!(headings, String(text))
    end
    return headings
end

@doc raw"""
    test_readme_sections(path; required = STANDARD_README_SECTIONS,
        order = true, stale = STALE_README_HEADINGS)

Assert the README at `path` carries the standard EpiAware section structure.

`path` is a README file or the directory containing a `README.md`. The check
reads the `##`-level (and deeper) headings, skipping the H1 title and any
heading inside a fenced code block, then asserts each entry of `required` is
present and (when `order = true`) that the present sections appear as an ordered
subsequence of the headings.

Ordering is a subsequence, not an exact sequence: a package-owned section may
sit anywhere, including one whose heading also matches a `required` group (a
`## License` above the managed standard-sections block does not stand in for the
managed `## How to cite` below it). When the README carries the managed
markers, the sections inside the block are additionally required to be all
present and in the order the kit renders them
([`MANAGED_README_SECTIONS`](@ref)) — the block's internal order is the only
section order the kit itself guarantees, since it appends the block to a README
whose own sections it does not move.

`required` is a vector of heading groups; each group is a tuple of accepted
heading texts matched case-insensitively as a substring, so a package may title
the section to taste (e.g. `("Getting started", "Usage")`). The default is the
standard structure ([`STANDARD_README_SECTIONS`](@ref)): a Why/Overview section,
a Getting started / Usage section, a Related packages section, a Documentation
section, a Contributing section, and a Citing / License section. A package
overrides or extends the list via its `qa_config.jl` (pass its own `required`).

A heading retired by a design change is reported as drift, naming the heading
that replaced it, rather than only as a missing section
([`STALE_README_HEADINGS`](@ref)) — today the old
`What packages work well with X?` against `## Related packages`.

The H1 title and the managed badge block are checked here too: the README must
open with a single `#` title and contain the badge markers the scaffolder
manages (see [`scaffold`](@ref)).

The opening, the text between the badges and the first section, fails when it
runs to more than one sentence or reads "PackageName is a ...". A heading that
asks "Why PackageName.jl?" fails too; write it without the `.jl`.

The README standards this check exists to hold a package to, and the ones no
check covers, are listed in [Package standards](@ref standards).

# Keyword Arguments
  - `required`: the ordered heading groups to require; default the standard set.
  - `order`: when `true`, also assert the present sections are in order.
  - `stale`: `Regex => replacement` pairs for retired headings; default
    [`STALE_README_HEADINGS`](@ref). Pass `[]` to skip the drift report.

```julia
test_readme_sections(pkgdir(MyPackage))
# extend the standard set with a package-specific section:
test_readme_sections(pkgdir(MyPackage);
    required = vcat(EpiAwarePackageTools.STANDARD_README_SECTIONS,
        [("Benchmarks",)]))
```
"""
function test_readme_sections(
        path::AbstractString;
        required = STANDARD_README_SECTIONS, order::Bool = true,
        stale = STALE_README_HEADINGS
    )
    file = _readme_file(path)
    return @testset "README sections: $(_readme_label(file))" begin
        if !isfile(file) || _git_ignored(file)
            @test_skip "no README at $file, or git ignores it"
            return nothing
        end
        body = read(file, String)
        # H1 title and the managed badge markers (`scaffold.jl` owns the marker
        # constants; this file is included before it, so reference them at call
        # time, not parse time).
        @test occursin(r"(?m)^#\s+\S", body)
        @test occursin(BADGES_START, body)
        @test occursin(BADGES_END, body)

        headings = _readme_headings(body)
        @testset "opening" begin
            lead = _readme_lead(body)
            sentences = length(_sentences(_scrub_markup(lead)))
            sentences > 1 && @error(
                "The README opening is one sentence, straight before \"Why\"",
                file, sentences, lead
            )
            @test sentences <= 1
            is_a = _opens_with_is_a(body, lead)
            is_a && @error(
                "The README opening starts with a verb and says what a " *
                    "reader can do, not what the package is", file, lead
            )
            @test !is_a
        end
        @testset "why heading" begin
            suffixed = filter(h -> occursin(r"^Why\s.*\.jl\b"i, h), headings)
            isempty(suffixed) || @error(
                "Write the heading without `.jl`", file, headings = suffixed
            )
            @test isempty(suffixed)
        end
        for group in required
            @testset "$(_section_label(group))" begin
                @test _has_section(headings, group)
            end
        end
        # Drift against a renamed section: report the retired heading and what
        # replaced it, so the fix is a rename rather than a hunt for what is
        # missing.
        @testset "stale headings" begin
            for (pattern, replacement) in stale
                found = filter(h -> occursin(pattern, h), headings)
                for h in found
                    @error "Retired README heading" heading = h replacement
                end
                @test isempty(found)
            end
        end
        if order
            @testset "section order" begin
                @test _sections_in_order(headings, required)
            end
            # When the managed markers are present, the block's internal order
            # is the kit's to guarantee, so check it directly: a package-owned
            # section outside the markers cannot mask a managed section that is
            # missing from, or out of order inside, the block.
            managed = _managed_block_headings(body)
            if managed !== nothing
                @testset "managed section order" begin
                    for group in MANAGED_README_SECTIONS
                        @test _has_section(managed, group)
                    end
                    @test _sections_in_order(managed, MANAGED_README_SECTIONS)
                end
            end
        end
    end
end

# --- docs layout ------------------------------------------------------------

# The `pages` value a package's `docs/pages.jl` binds, or `nothing` when the
# file is absent or does not evaluate (see `_eval_pages`).
function _read_pages(path::AbstractString)
    file = joinpath(path, "docs", "pages.jl")
    isfile(file) || return nothing
    return _eval_pages(read(file, String), file)
end

# The `.md` page a Literate source key renders to.
_rendered_page(src) = string(splitext(String(src))[1], ".md")

# Report the entries of `found` under `label` and assert there are none.
function _report_none(label::AbstractString, found)
    isempty(found) || @error label entries = collect(found)
    return @test isempty(found)
end

@doc raw"""
    test_docs_layout(path; layout = true)

Assert the docs of the package at `path` follow the documentation skeleton
and that their navigation resolves.

The skeleton is the one the managed `docs/pages.jl` writes: Home,
Tutorials, How-to guides, Explanation, Reference, Benchmarks and
Development, with tutorials in sub-folders of the tutorials folder. Keep
helper `.jl` files a tutorial `include`s outside the tutorials folder, or in
a `data` or `<name>-data` folder, which the docs build also skips. The
checks are:

  - every page `docs/pages.jl` names is on disk under `docs/src`, or is one
    the docs build writes (the home page, release notes, API pages, the
    performance history page and the page of each registered Literate
    source);
  - every Literate source under the tutorials folder, found recursively, is
    registered in `LIGHT_TUTORIALS` or `HEAVY_TUTORIALS` by its relative
    path, and every registration names a source on disk;
  - every registered tutorial's page is in the navigation;
  - `TUTORIAL_STUBS`, `FORCE_STUB_TUTORIALS` and `TUTORIAL_ENVIRONMENTS` name
    registered sources, by the same relative paths;
  - with `layout = true`, `update` would ask for no file move or
    `docs_config.jl` edit to reach the skeleton (its warning lists them).

`docs/docs_config.jl` is evaluated on its own, so a config that needs a
package loaded (e.g. `EXTRA_MODULES`) fails the first check.

# Arguments
  - `path`: the package root.

# Keyword Arguments
  - `layout`: also require the skeleton's folders; default `true`.

```julia
test_docs_layout(pkgdir(MyPackage))
```
"""
function test_docs_layout(path::AbstractString; layout::Bool = true)
    src = joinpath(path, "docs", "src")
    return @testset "docs layout: $(basename(abspath(path)))" begin
        cfg = _read_docs_config(path)
        nav = _read_pages(path)
        @testset "docs_config.jl and pages.jl evaluate" begin
            @test cfg !== nothing
            @test nav isa AbstractVector
        end
        (cfg === nothing || !(nav isa AbstractVector)) && return nothing
        subdir = _tutorials_subdir(path)
        tutorials_dir = joinpath(src, split(subdir, '/')...)
        list(sym) = String[String(x) for x in _docs_cfg_list(cfg, sym)]
        light, heavy = list(:LIGHT_TUTORIALS), list(:HEAVY_TUTORIALS)
        registered = vcat(light, heavy)
        benchmarks = list(:HEAVY_BENCHMARKS)
        env_pairs = _docs_cfg_list(cfg, :TUTORIAL_ENVIRONMENTS)
        envs = String[String(first(p)) for p in env_pairs]
        pages = Set{String}(
            string(subdir, "/", _rendered_page(s)) for s in registered
        )
        generated = union(
            pages,
            Set(string("benchmarks/", _rendered_page(s)) for s in benchmarks),
            Set(
                [
                    "index.md", "release-notes.md", "lib/public.md",
                    "lib/internals.md", "benchmarks/over-time.md",
                ]
            )
        )
        leaves = Set(_nav_leaves(nav))
        @testset "every nav page exists" begin
            _report_none(
                "docs/pages.jl names pages that are not under docs/src",
                sort!(
                    [
                        l for l in leaves if !(l in generated) &&
                            !isfile(joinpath(src, split(l, '/')...))
                    ]
                )
            )
        end
        @testset "tutorial sources registered by relative path" begin
            found = DocsBuild._tutorial_sources(tutorials_dir)
            _report_none(
                "Literate sources not registered in LIGHT_TUTORIALS or " *
                    "HEAVY_TUTORIALS",
                setdiff(found, registered)
            )
            _report_none(
                "registered tutorials with no source at that relative path",
                filter(
                    r -> !(r in envs) &&
                        !isfile(joinpath(tutorials_dir, split(r, '/')...)),
                    registered
                )
            )
        end
        @testset "tutorial pages in the nav" begin
            _report_none(
                "registered tutorials whose page is not in docs/pages.jl",
                sort!(collect(setdiff(pages, leaves)))
            )
        end
        @testset "stubs, force-stubs and environments keyed by path" begin
            sources = Set(vcat(registered, benchmarks))
            stub_keys = [
                String(first(p)) for p in _docs_cfg_list(cfg, :TUTORIAL_STUBS)
            ]
            _report_none(
                "TUTORIAL_STUBS keys naming no registered tutorial's page",
                setdiff(stub_keys, _rendered_page.(registered))
            )
            _report_none(
                "FORCE_STUB_TUTORIALS naming no registered source",
                setdiff(list(:FORCE_STUB_TUTORIALS), sources)
            )
            _report_none(
                "TUTORIAL_ENVIRONMENTS keys naming no registered source",
                setdiff(envs, sources)
            )
        end
        if layout
            @testset "documentation skeleton" begin
                gap = _docs_layout_migration(path, cfg)
                gap === nothing || @error gap
                @test gap === nothing
            end
        end
    end
end

@doc raw"""
    test_docs_pages_in_sync(path; ad, benchmarks)

Assert the managed `docs/pages.jl` of the package at `path` matches what
`update` would write from its current `docs/docs_config.jl`.

`update` regenerates `docs/pages.jl` from `docs/docs_config.jl`, so a page
added to the config between syncs is missing from the docs sidebar until the
next sync. This check catches that: on failure, run
`EpiAwarePackageTools.update(".")` and commit the regenerated file. The
failure lists the nav pages the two files disagree on.

A `docs/pages.jl` without the managed header is package-owned, and `update`
never rewrites it, so the check does nothing for it, nor when the file is
absent.

# Arguments
  - `path`: the package root.

# Keyword Arguments
  - `ad`: render the AD-comparison benchmarks page; defaults to whether the
    package has the managed AD workflow, as `update` detects it.
  - `benchmarks`: render the benchmarks history page; defaults to whether the
    package has the managed benchmark workflows, as `update` detects it.

```julia
test_docs_pages_in_sync(pkgdir(MyPackage))
```
"""
function test_docs_pages_in_sync(
        path::AbstractString; ad::Bool = _detect_ad(path),
        benchmarks::Bool = _detect_benchmarks(path)
    )
    file = joinpath(path, "docs", "pages.jl")
    isfile(file) || return nothing
    committed = replace(read(file, String), "\r\n" => "\n")
    occursin(_MANAGED_PAGES_MARKER, committed) || return nothing
    return @testset "docs pages in sync: $(basename(abspath(path)))" begin
        rendered = replace(
            _render_pages(path; benchmarks = benchmarks, ad = ad),
            "\r\n" => "\n"
        )
        in_sync = committed == rendered
        if !in_sync
            leaves(text) = Set(_nav_leaves(_eval_pages(text, file)))
            have, want = leaves(committed), leaves(rendered)
            missing_pages = sort!(collect(setdiff(want, have)))
            extra_pages = sort!(collect(setdiff(have, want)))
            @error string(
                "docs/pages.jl is out of date with docs/docs_config.jl. ",
                "Run `EpiAwarePackageTools.update(\".\")` and commit the ",
                "regenerated docs/pages.jl."
            ) missing_pages extra_pages
        end
        @test in_sync
    end
end

# --- README placeholders, prose, and Why bullets -----------------------
#
# None of these three checks is wired into the scaffolded quality testset:
# most adopting READMEs don't meet the standard yet, so a package opts in
# from its own tests until that rollout is decided.

# Characters a regex treats specially, escaped by `_regex_escape`. Base has no
# regex-escape helper, and the strings escaped here (a fragment of the seeded
# README skeleton, a banned word) legitimately carry `.`, `(`, `?`, `'`.
const _REGEX_SPECIAL = Set{Char}("\\^\$.|?*+()[]{}")

# `s` escaped so it matches itself literally inside a `Regex`.
function _regex_escape(s::AbstractString)
    io = IOBuffer()
    for c in s
        c in _REGEX_SPECIAL && print(io, '\\')
        print(io, c)
    end
    return String(take!(io))
end

# Stand-in package name (and repo slug, with an `EpiAware/` owner + `.jl`)
# used to render the seeded README skeleton for placeholder extraction: its
# occurrences mark the parts that vary per package.
const _README_SENTINEL = "PkgNameSentinel"

# The placeholder text the scaffolder seeds into a fresh README, as regexes
# matching it for any package name. Derived from `_seed_readme_body`
# (scaffold.jl, called at run time) rendered with a sentinel name, so the
# check tracks the template: sentinel occurrences become `.+` in the regex.
function _seed_readme_placeholders()
    body = _seed_readme_body(
        "EpiAware/" * _README_SENTINEL * ".jl",
        _README_SENTINEL, nothing
    )
    placeholders = [m.match for m in eachmatch(r"_[^_\n]+_", body)]
    push!(placeholders, _readme_opening(_README_SENTINEL))
    patterns = Regex[]
    for placeholder in placeholders
        parts = split(placeholder, _README_SENTINEL)
        push!(patterns, Regex(join(map(_regex_escape, parts), ".+")))
    end
    return unique(patterns)
end

@doc raw"""
    test_readme_placeholders(path; patterns = _seed_readme_placeholders())

Assert the README at `path` carries no unfilled scaffold placeholder text.

`path` is a README file or the directory containing a `README.md`. A freshly
scaffolded README is a skeleton with the package-specific wording left as
placeholders: an opening sentence and italic spans such as
`_List the package's key features here._`. Shipping
one unfilled publishes the template rather than the package, which is what
this check catches.

The patterns are derived from the seeded skeleton itself rather than listed
here, so adding a placeholder to the scaffold extends the check with it. Apart
from the opening sentence, a placeholder must be written as an italic `_..._`
span to be tracked.

# Keyword Arguments
  - `patterns`: the placeholder regexes to search for; default the ones
    derived from the scaffolded skeleton.

```julia
test_readme_placeholders(pkgdir(MyPackage))
```
"""
function test_readme_placeholders(
        path::AbstractString;
        patterns = _seed_readme_placeholders()
    )
    file = _readme_file(path)
    return @testset "README placeholders: $(_readme_label(file))" begin
        if !isfile(file) || _git_ignored(file)
            @test_skip "no README at $file, or git ignores it"
            return nothing
        end
        body = read(file, String)
        if isempty(patterns)
            @test_skip "no seeded placeholders to check for"
            return nothing
        end
        for pattern in patterns
            @testset "$(pattern.pattern)" begin
                found = [String(m.match) for m in eachmatch(pattern, body)]
                for text in found
                    @error "Unfilled README placeholder" file text
                end
                @test isempty(found)
            end
        end
    end
end

@doc raw"""
    BANNED_README_WORDS

Words and phrases the EpiAware writing standard keeps out of prose, used as the
default `banned` list by [`test_readme_prose`](@ref).

Each entry is matched case-insensitively at a word boundary by stem, with any
suffix allowed, so listing `leverage` also catches `leverages` and `leveraging`,
and `practitioner` catches `practitioners`. A few entries carry a hand-written
stem instead, where the general one either overreaches (`novel` must not match
`novelist`) or falls short (`synergy` has to reach `synergies` and
`synergistic`, `current approaches` the singular `current approach`).

`describe what this extension adds` is the placeholder that older kit versions
seeded into each extension page, so a page that still has it fails the docs
prose check.

`framework` and `harness` are the two context-sensitive entries: both are
legitimate when they name a specific thing (a test harness, a named framework)
and padding when they stand in for one. A package that uses either as a domain
term drops it from its own `banned` list rather than dropping the check.
"""
const BANNED_README_WORDS = [
    "comprehensive", "cornerstone", "crucial",
    "current approaches", "describe what this extension adds", "effortless",
    "facilitate", "foster", "framework",
    "full walkthrough", "harness", "in one place", "in various fields",
    "landscape", "leverage", "multifaceted", "novel", "nuanced", "overarching",
    "pivotal", "plays a role", "practitioner", "ready to", "robust",
    "seamless", "simply", "straight into", "streamline", "synergy",
    "through one", "utilise", "utilize", "welcome to",
]

# Entries the stem rule below gets wrong, as the body of their own regex.
# `novel` needs a closed suffix list, since an open one reaches `novelist`.
# `synergy` and `current approaches` need a shorter stem than trimming a
# trailing `e` gives, to reach `synergies`, `synergistic`, and the singular
# `current approach`.
const _BANNED_WORD_PATTERNS = Dict(
    "novel" => "novel(?:s|ly|ty|ties)?",
    "plays a role" => "play(?:s|ed|ing)?\\s+a\\s+role",
    "ready to" => "ready\\s+to",
    "straight into" => "straight\\s+into",
    "through one" => "through\\s+one",
    "welcome to" => "welcome\\s+to",
    "synergy" => "synerg(?:y|ies|i[sz]e[sd]?|i[sz]ing|istic(?:ally)?)",
    "current approaches" => "current\\s+approach(?:es)?"
)

# A banned word/phrase as a regex: case-insensitive, word-boundary anchored,
# any suffix allowed. A trailing `e` is trimmed off the final word so the
# `-ing`/`-ed` inflections are caught too (`leverage` must match
# `leveraging`); entries in `_BANNED_WORD_PATTERNS` carry their own body.
function _banned_word_regex(word::AbstractString)
    key = String(strip(word))
    body = get(_BANNED_WORD_PATTERNS, lowercase(key), nothing)
    if body === nothing
        stems = map(_regex_escape, split(key))
        stems[end] = replace(stems[end], r"e$" => "")
        body = join(stems, "\\s+") * "[a-z]*"
    end
    return Regex("\\b" * body * "\\b", "i")
end

# Markup scrubbed from one prose line: inline code spans, images, link targets
# (the link text stays, the URL goes), inline HTML tags, and bare URLs. Each is
# replaced by a space rather than deleted, so two words either side of it do not
# run together into one.
function _scrub_markup(line::AbstractString)
    # A capitalised placeholder, not a space: a sentence that starts with a code
    # span (`F` holds ...) must still read as a new sentence after the previous
    # one's full stop.
    text = replace(line, r"`[^`]*`" => " Code ")
    text = replace(text, r"!\[[^\]]*\]\([^)]*\)" => " ")
    text = replace(text, r"\[([^\]]*)\]\([^)]*\)" => s"\1")
    text = replace(text, r"<[^>]*>" => " ")
    text = replace(text, r"https?://\S+" => " ")
    return String(text)
end

# The prose lines of a README as `(line number, text)` pairs. Dropped whole:
# fenced code blocks, four-space-indented code blocks, HTML comments (the
# badge/section markers are HTML comments), table rows, and reference-style
# link definitions (`[label]: url`, markup rather than prose, the way a table
# row is). Scrubbed within a line: see `_scrub_markup`. Line numbers are the
# README's own, so a failure points at the source line.
function _readme_prose_lines(body::AbstractString)
    lines = Tuple{Int, String}[]
    in_fence = false
    in_comment = false
    # True while lines belong to an open list item, so a wrapped bullet's
    # continuation is not mistaken for an indented code block below. A
    # blank line, or a line with no leading whitespace that is not itself a
    # new list item, closes it.
    in_list = false
    for (i, raw) in enumerate(split(body, '\n'))
        line = String(raw)
        if in_comment
            closer = findfirst("-->", line)
            closer === nothing && continue
            line = line[(last(closer) + 1):end]
            in_comment = false
        end
        if startswith(strip(line), "```")
            in_fence = !in_fence
            continue
        end
        in_fence && continue
        stripped = strip(line)
        if isempty(stripped)
            in_list = false
        elseif occursin(r"^([-*+]|\d+[.)])\s", stripped)
            in_list = true
        elseif !occursin(r"^\s", line)
            in_list = false
        end
        (!in_list && occursin(r"^ {4,}\S", line)) && continue
        line = replace(line, r"<!--.*?-->" => " ")
        opener = findfirst("<!--", line)
        if opener !== nothing
            line = line[1:(first(opener) - 1)]
            in_comment = true
        end
        startswith(strip(line), "|") && continue
        occursin(r"^\s*\[[^\]]+\]:\s", line) && continue
        push!(lines, (i, _scrub_markup(line)))
    end
    return lines
end

# True when `text` (already stripped) starts a new prose block: a Markdown
# heading, or a list item.
function _starts_prose_block(text::AbstractString)
    return occursin(r"^#{1,6}\s", text) || occursin(r"^([-*+]|\d+[.)])\s", text)
end

# Group prose lines into blocks a sentence can span: a run of non-blank
# lines, broken at a blank line, heading, or list-item start. A sentence
# wrapped over three lines is measured whole; adjacent bullets never merge.
# Each block is `(first line number, joined text)`.
function _prose_blocks(lines)
    blocks = Tuple{Int, String}[]
    current = String[]
    start = 0
    for (i, text) in lines
        s = strip(text)
        if (isempty(s) || _starts_prose_block(s)) && !isempty(current)
            push!(blocks, (start, join(current, " ")))
            empty!(current)
        end
        isempty(s) && continue
        isempty(current) && (start = i)
        push!(current, String(s))
    end
    isempty(current) || push!(blocks, (start, join(current, " ")))
    return blocks
end

# Closed-class abbreviations whose full stop never ends a sentence, kept as a
# literal list because nothing about their shape sets them apart from an
# ordinary word (`approx.` reads exactly like `input.`). Commonly followed by
# a capital (`e.g. Gamma`), which would trip the capital rule below. Their
# dots are swapped for a one-dot leader before splitting, and back afterwards.
# `etc.` is deliberately absent: it does end sentences. The open-ended class
# (titles and cross-references) is instead matched by shape: see
# `_ABBREV_TOKEN`.
const _PROSE_ABBREVIATIONS = ("e.g.", "i.e.", "cf.", "vs.", "et al.", "approx.")

const _DOT_LEADER = '\u2024'

# A token that reads as an abbreviation by its shape, not by being enumerated:
# a run of two or more single capital letters each followed by a dot
# (initials, `U.S.`, `A.D.`), or a capitalised word of at most three letters
# whose remaining letters are lowercase (a title or a technical
# cross-reference: `Dr.`, `Mr.`, `Fig.`, `St.`). The lowercase-tail
# requirement is deliberate: it lets `Dr.`/`Fig.` through while leaving an
# all-caps acronym like `API.`/`URL.` alone, since those really do end
# sentences. This is the open-ended class `_PROSE_ABBREVIATIONS` can only ever
# chase one example at a time; the closed lowercase class (`approx.`)
# still needs that list, since it is indistinguishable from an ordinary word
# by shape alone.
#
# Known, accepted limitation: a short capitalised proper noun at a genuine
# sentence end has the same shape as a title (`Bob.` and `Dr.` both match), so
# `"I spoke to Bob. He agreed."` reads as one sentence rather than two. This
# is not fixable by a lookahead: a title and a sentence boundary are both
# followed by a capitalised word, so nothing distinguishes them by shape.
# Accepted rather than chased: it is the rarer of the two failures, and the
# split it replaces fired far more often.
const _ABBREV_TOKEN = r"\b(?:[A-Z]\.){2,}|\b[A-Z][a-z]{0,2}\."

# The end of a sentence: terminal punctuation, then whitespace, then something
# that can start a sentence. A dot with no whitespace after it is not a break
# (a version number, `Distributions.jl`), and neither is one followed by a
# lowercase word (`Gamma, LogNormal, etc. without extra work`).
const _SENTENCE_BREAK = r"(?<=[.!?])\s+(?=[A-Z0-9(\[\"'])"

# Split prose into sentences. An abbreviation's dot is protected from the
# capital rule above before splitting, then restored afterwards: the
# closed-class list `_PROSE_ABBREVIATIONS`, and the shape-matched
# `_ABBREV_TOKEN` for titles and cross-references.
function _sentences(text::AbstractString)
    protected = text
    for abbrev in _PROSE_ABBREVIATIONS
        # Not inside a longer word: `vs.` is an abbreviation, `revs.` is not.
        rx = Regex("(?<![A-Za-z])" * _regex_escape(abbrev))
        protected = replace(
            protected, rx => replace(abbrev, '.' => _DOT_LEADER)
        )
    end
    protected = replace(
        protected, _ABBREV_TOKEN => m -> replace(m, '.' => _DOT_LEADER)
    )
    sentences = String[]
    for part in split(protected, _SENTENCE_BREAK)
        sentence = strip(replace(part, _DOT_LEADER => '.'))
        isempty(sentence) || push!(sentences, String(sentence))
    end
    return sentences
end

# The `(line number, text)` of every prose line that holds more than one
# sentence. One sentence per line keeps a diff to the sentence that changed.
function _multi_sentence_lines(lines)
    hits = Tuple{Int, String}[]
    for (i, text) in lines
        s = strip(text)
        # A heading or list marker is not a sentence end (`1. Set ...`).
        body = strip(replace(s, r"^(?:(?:#{1,6}|[-*+]|\d+[.)])\s+)+" => ""))
        isempty(body) && continue
        length(_sentences(body)) > 1 && push!(hits, (i, String(s)))
    end
    return hits
end

@doc raw"""
    test_readme_prose(path; banned = BANNED_README_WORDS,
        max_sentence_words = 40)

Assert the README at `path` reads as plain prose: no banned word, no
overlong sentence, one sentence per line.

`path` is a README file or the directory containing a `README.md`. Only prose
is in scope — fenced code blocks, tables (the managed badge table included),
HTML comments, inline code spans, link URLs, and bare URLs are all removed
before the check runs, so a banned word inside an identifier or a URL is not a
failure while the same word in a sentence is. Link text is kept: a reader reads
it.

Sentence length is measured in words over the prose lines of a block (a run of
lines a wrapped sentence can span), so a sentence split across three source
lines is measured once, whole.
A line holding more than one sentence also fails: write one sentence per line.

# Keyword Arguments
  - `banned`: the words and phrases to reject; default
    `BANNED_README_WORDS`. Each is matched case-insensitively at a word
    boundary with any suffix allowed.
  - `max_sentence_words`: the longest sentence accepted, in words.

```julia
test_readme_prose(pkgdir(MyPackage))
# a package whose domain term is on the default list:
test_readme_prose(pkgdir(MyPackage);
    banned = filter(!=("harness"), EpiAwarePackageTools.BANNED_README_WORDS))
```
"""
function test_readme_prose(
        path::AbstractString;
        banned = BANNED_README_WORDS, max_sentence_words::Integer = 40
    )
    file = _readme_file(path)
    return @testset "README prose: $(_readme_label(file))" begin
        if !isfile(file) || _git_ignored(file)
            @test_skip "no README at $file, or git ignores it"
            return nothing
        end
        lines = _readme_prose_lines(read(file, String))
        @testset "banned words" begin
            hits = Tuple{Int, String, String}[]
            for word in banned
                pattern = _banned_word_regex(word)
                for (i, text) in lines
                    m = match(pattern, text)
                    m === nothing || push!(hits, (i, word, String(m.match)))
                end
            end
            for (line, word, found) in hits
                @error "Banned word in README prose" line word found
            end
            @test isempty(hits)
        end
        @testset "sentence length" begin
            long = Tuple{Int, Int, String}[]
            for (i, block) in _prose_blocks(lines)
                for sentence in _sentences(block)
                    words = length(split(sentence))
                    words > max_sentence_words &&
                        push!(long, (i, words, sentence))
                end
            end
            for (line, words, sentence) in long
                @error(
                    "README sentence over the word limit",
                    line, words, max_sentence_words, sentence
                )
            end
            @test isempty(long)
        end
        @testset "one sentence per line" begin
            hits = _multi_sentence_lines(lines)
            for (line, text) in hits
                @error "README line holds more than one sentence" line text
            end
            @test isempty(hits)
        end
    end
end

# The prose of a Literate tutorial as Markdown lines: each `# ` comment line,
# with the marker stripped, and a blank line in place of everything else, so
# line numbers stay the file's own. Literate directives (`#-`, `#src`, `#md`,
# `#nb`, `#hide`, `# %%`) are not prose.
function _literate_prose(body::AbstractString)
    out = String[]
    for raw in split(body, '\n')
        line = String(raw)
        directive = occursin(r"#(?:src|md|nb|hide)\b", line)
        if occursin(r"^# (?!%%)", line) && !directive
            push!(out, line[3:end])
        else
            push!(out, "")
        end
    end
    return join(out, "\n")
end

# A page's Markdown with a leading `---` front-matter block blanked.
function _without_front_matter(body::AbstractString)
    lines = split(body, '\n')
    (!isempty(lines) && strip(lines[1]) == "---") || return String(body)
    close = findnext(l -> strip(l) == "---", lines, 2)
    close === nothing && return String(body)
    return join(vcat(fill("", close), lines[(close + 1):end]), '\n')
end

# The `(relative path, file)` of every documentation page under `dirs` of
# `root`: Markdown pages and Literate tutorial sources. Git-ignored files
# (the generated index and release notes) and the `ignore` paths are left out.
function _docs_prose_files(root::AbstractString, dirs, ignore::AbstractVector)
    files = Tuple{String, String}[]
    skip = Set(normpath.(ignore))
    for dir in dirs
        base = joinpath(root, dir)
        isdir(base) || continue
        for (path, _, names) in walkdir(base), name in names
            endswith(name, ".md") || endswith(name, ".jl") || continue
            file = joinpath(path, name)
            rel = relpath(file, root)
            normpath(rel) in skip && continue
            _git_ignored(file) && continue
            push!(files, (rel, file))
        end
    end
    return sort!(files)
end

@doc raw"""
    test_docs_logo(root)

Assert the package at `root` ships a logo of its own at
`docs/src/assets/logo.svg`, with `favicon.svg` and `favicon.ico` beside it.

The docs navbar, the home page and the README title all read that file, so a
package without it builds a site with a broken logo. `update` seeds a
placeholder, so a missing file means it was deleted or never synced. The
placeholder fails too, by its `logo placeholder` title, in a new package as in
an old one.
A package may add `docs/src/assets/logo-dark.svg` for dark backgrounds, which
the docs
and the README title then pick up.

```julia
test_docs_logo(pkgdir(MyPackage))
```
"""
function test_docs_logo(root::AbstractString)
    return @testset "Docs logo: $(basename(abspath(root)))" begin
        logo = joinpath(root, "docs", "src", "assets", "logo.svg")
        found = isfile(logo)
        found || @error(
            "docs/src/assets/logo.svg is missing; run `update` to seed " *
                "a placeholder or add the package logo",
            root = abspath(root)
        )
        @test found
        if found
            seeded = occursin("logo placeholder</title>", read(logo, String))
            seeded && @error(
                "docs/src/assets/logo.svg is still the scaffold's " *
                    "placeholder; replace the file with the package's logo",
                root = abspath(root)
            )
            @test !seeded
        end
        for name in ("favicon.svg", "favicon.ico")
            present = isfile(joinpath(root, "docs", "src", "assets", name))
            present || @error(
                "docs/src/assets/$name is missing; add the package's favicon",
                root = abspath(root)
            )
            @test present
        end
    end
end

@doc raw"""
    test_docs_prose(root; dirs = ("docs/src",), banned = BANNED_README_WORDS,
        max_sentence_words = 40, ignore = String[])

Assert the documentation pages under `dirs` of the package at `root` read as
plain prose: no banned word, no overlong sentence, one sentence per line.

The same rules as [`test_readme_prose`](@ref) apply to each Markdown page and
to the `# ` comment lines of each Literate tutorial (a `.jl` file). Code
fences, tables, inline code, link URLs and bare URLs are not prose. Git-ignored
files, such as the generated index and release notes, are skipped.

# Keyword Arguments
  - `dirs`: directories under `root` to scan.
  - `banned`: the words and phrases to reject; default
    `BANNED_README_WORDS`.
  - `max_sentence_words`: the longest sentence accepted, in words.
  - `ignore`: file paths, relative to `root`, to skip.

```julia
test_docs_prose(pkgdir(MyPackage))
```
"""
function test_docs_prose(
        root::AbstractString; dirs = ("docs/src",),
        banned = BANNED_README_WORDS, max_sentence_words::Integer = 40,
        ignore::AbstractVector = String[]
    )
    return @testset "Docs prose: $(basename(abspath(root)))" begin
        patterns = [(word, _banned_word_regex(word)) for word in banned]
        for (rel, file) in _docs_prose_files(root, dirs, ignore)
            body = read(file, String)
            body = endswith(file, ".jl") ? _literate_prose(body) :
                _without_front_matter(body)
            lines = _readme_prose_lines(body)
            @testset "$rel" begin
                hits = Tuple{Int, String, String}[]
                for (word, pattern) in patterns, (i, text) in lines
                    m = match(pattern, text)
                    m === nothing || push!(hits, (i, word, String(m.match)))
                end
                for (line, word, found) in hits
                    @error(
                        "Banned word in docs prose",
                        file = rel, line, word, found
                    )
                end
                @test isempty(hits)
                long = Tuple{Int, Int, String}[]
                for (i, block) in _prose_blocks(lines)
                    for sentence in _sentences(block)
                        words = length(split(sentence))
                        words > max_sentence_words &&
                            push!(long, (i, words, sentence))
                    end
                end
                for (line, words, sentence) in long
                    @error(
                        "Docs sentence over the word limit",
                        file = rel, line, words, max_sentence_words, sentence
                    )
                end
                @test isempty(long)
                multi = _multi_sentence_lines(lines)
                for (line, text) in multi
                    @error(
                        "Docs line holds more than one sentence",
                        file = rel, line, text
                    )
                end
                @test isempty(multi)
            end
        end
    end
end

# The lines of the `##`-level section whose heading matches `group`, as
# `(line number, text)` pairs. A deeper (`###` or lower) heading inside the
# section is skipped rather than ending it; the next `##`-or-shallower heading
# ends it. Lines inside a fenced code block are dropped, so a bullet in a
# worked example is not read as a section bullet. Empty when the section is
# absent.
function _readme_section_lines(body::AbstractString, group::Tuple)
    lines = Tuple{Int, String}[]
    in_fence = false
    inside = false
    for (i, raw) in enumerate(split(body, '\n'))
        line = String(raw)
        stripped = strip(line)
        if startswith(stripped, "```")
            in_fence = !in_fence
            continue
        end
        in_fence && continue
        m = match(r"^(#{1,6})\s+(.+?)\s*$", stripped)
        if m !== nothing
            level = length(something(m.captures[1], ""))
            text = something(m.captures[2], "")
            if inside
                level <= 2 && break
                continue
            end
            inside = level == 2 && _matches_section(text, group)
            continue
        end
        inside && push!(lines, (i, line))
    end
    return lines
end

# The top-level bullets of a section as `(line number, text)` pairs, folding
# each bullet's indented continuation lines (and any nested bullet) into its
# text, so a wrapped bullet counts once and is measured whole. A blank line, or
# a non-indented line that is not itself a bullet, closes the bullet being
# folded, so prose framing the list is never mistaken for part of it.
function _section_bullets(lines)
    bullets = Tuple{Int, String}[]
    folding = false
    for (i, line) in lines
        if occursin(r"^[-*+]\s+\S", line)
            push!(bullets, (i, String(strip(line))))
            folding = true
        elseif folding && occursin(r"^\s+\S", line)
            j, text = bullets[end]
            bullets[end] = (j, text * " " * String(strip(line)))
        else
            folding = false
        end
    end
    return bullets
end

# A bullet in the disfavoured feature-inventory form: a bold label followed by a
# colon, in either placement of the colon (`**Label**: does X` or
# `**Label:** does X`). The Why section avoids this form in favour
# of a sentence saying why a reader needs the package.
const _BULLET_FEATURE_LABEL = r"""
^[-*+]\s+\*\*[^*]+\*\*\s*:   # **Label**: does X
|
^[-*+]\s+\*\*[^*]*:\*\*      # **Label:** does X
"""x

# A bullet's prose: the marker dropped and the markup scrubbed, ready to be
# split into sentences.
function _bullet_prose(text::AbstractString)
    return _scrub_markup(replace(text, r"^[-*+]\s+" => ""))
end

@doc raw"""
    test_readme_bullets(path; heading = first(STANDARD_README_SECTIONS),
        min_bullets = 3, max_bullets = 6)

Assert the README's Why section is a short list of motivation sentences.

`path` is a README file or the directory containing a `README.md`. The check
reads the bullets under the Why (or Overview) heading, folding each bullet's
wrapped continuation lines into it, and asserts three things.

  - No bullet opens with a bold label followed by a colon
    (`**Primary event censoring**: ...`). That form is a feature inventory; the
    standard asks for a sentence saying why a reader needs the package.
  - The bullet count is within `min_bullets:max_bullets`. Too few does not
    justify the package; too many is a feature list again.
  - No bullet runs to more than one sentence. Detail beyond the first sentence
    belongs in the documentation, not the pitch.

When the README has no Why section at all the check skips: that absence is
[`test_readme_sections`](@ref)' report to make, and failing here too would
report one drift twice.

# Keyword Arguments
  - `heading`: the accepted heading texts of the section to read, as a tuple
    matched case-insensitively by substring; default the standard set's first
    group (Why / Overview / Features / About).
  - `min_bullets`, `max_bullets`: the accepted bullet count range.

```julia
test_readme_bullets(pkgdir(MyPackage))
```
"""
function test_readme_bullets(
        path::AbstractString;
        heading::Tuple = first(STANDARD_README_SECTIONS),
        min_bullets::Integer = 3, max_bullets::Integer = 6
    )
    file = _readme_file(path)
    label = _section_label(heading)
    return @testset "README bullets: $(_readme_label(file))" begin
        if !isfile(file) || _git_ignored(file)
            @test_skip "no README at $file, or git ignores it"
            return nothing
        end
        section = _readme_section_lines(read(file, String), heading)
        if isempty(section)
            @test_skip "no $label section in $file"
            return nothing
        end
        bullets = _section_bullets(section)
        @testset "bullet count" begin
            found = length(bullets)
            in_range = min_bullets <= found <= max_bullets
            in_range || @error(
                "$label bullet count outside range",
                found, min_bullets, max_bullets
            )
            @test in_range
        end
        @testset "motivation, not a feature inventory" begin
            labelled = filter(
                b -> occursin(_BULLET_FEATURE_LABEL, b[2]),
                bullets
            )
            for (line, text) in labelled
                @error(
                    "$label bullet is a bold feature label rather than " *
                        "a motivation sentence", line, text
                )
            end
            @test isempty(labelled)
        end
        @testset "one sentence per bullet" begin
            multi = Tuple{Int, Int, String}[]
            for (i, text) in bullets
                sentences = _sentences(_bullet_prose(text))
                length(sentences) > 1 &&
                    push!(multi, (i, length(sentences), text))
            end
            for (line, sentences, text) in multi
                @error(
                    "$label bullet runs to more than one sentence",
                    line, sentences, text
                )
            end
            @test isempty(multi)
        end
    end
end

# Matched by type name (on the innermost frame's MethodInstance) so
# DynamicPPL need not be loaded here.
@doc raw"""
    dynamicppl_model_filter(report) -> Bool

A `report_filter` for [`test_jet`](@ref) that drops reports arising inside a
DynamicPPL `@model`-generated method (matched on the model-evaluator signature
`(::Model, ::AbstractVarInfo, ...)`), and keeps every other report.

Use this for a Turing/DynamicPPL package whose public surface is `@model`
functions: `test_jet(MyPkg; report_filter = dynamicppl_model_filter)`. Without
it, JET reports a false `UndefVarErrorReport` for every `~`-assigned variable
(and `MethodErrorReport`s through the `:=` tracker), none of which is a real
defect.
"""
function dynamicppl_model_filter(report)
    sig = try
        mi = report.vst[end].linfo
        mi.specTypes
    catch
        return true  # cannot classify: keep the report (fail closed)
    end
    params = try
        Base.unwrap_unionall(sig).parameters
    catch
        return true
    end
    length(params) >= 3 || return true
    is_model = _typename_is(params[2], "Model")
    is_vi = _typename_is(params[3], "AbstractVarInfo") ||
        _typename_is(params[3], "VarInfo") ||
        _occurs_varinfo(params[3])
    # Drop (return false) only when both the model and varinfo positions match.
    return !(is_model && is_vi)
end

# True when the type `t`'s name is exactly `name` (ignoring its defining
# module), tolerant of UnionAll/abstract wrappers.
function _typename_is(t, name::AbstractString)
    return try
        string(Base.unwrap_unionall(t).name.name) == name
    catch
        false
    end
end

_occurs_varinfo(t) = occursin("VarInfo", string(t))

# Why JET should be skipped on this Julia, or `nothing` to run it. Pre-release
# Julia and the experimental CI flag skip; a stable release never does.
function _jet_skip_reason(;
        version::VersionNumber = VERSION,
        experimental::AbstractString = get(
            ENV, "JULIA_CI_EXPERIMENTAL", "false"
        )
    )
    isempty(version.prerelease) ||
        return "pre-release Julia $version"
    experimental == "true" &&
        return "JULIA_CI_EXPERIMENTAL is true"
    return nothing
end

# Whether JET has no version that resolves on this Julia under the bound `env`
# gives it. It is resolved on its own, since the wording of a resolver error
# differs between Julia versions. If JET does resolve alone, the failure in
# `env`, such as a missing source pin, is the package's to fix.
function _jet_unsupported(env::AbstractString)
    project = Pkg.TOML.parsefile(joinpath(env, "Project.toml"))
    alone = Dict{String, Any}()
    for table in ("deps", "compat")
        entries = get(project, table, Dict{String, Any}())
        haskey(entries, "JET") &&
            (alone[table] = Dict("JET" => entries["JET"]))
    end
    haskey(alone, "deps") || return false
    return mktempdir() do dir
        open(joinpath(dir, "Project.toml"), "w") do io
            Pkg.TOML.print(io, alone)
        end
        return _instantiate_isolated_env(dir; instantiate = false) !== nothing
    end
end

@doc raw"""
    test_jet(mod; target_modules = (mod,), env = nothing,
        skip_experimental = true, report_filter = nothing)

Run JET over `mod`.

JET is run in an isolated environment to keep its `JuliaSyntax` / dependency
pins from clashing with the rest of the test environment. Pass `env` as the path
to a project directory holding JET plus the package; that project's
`runtests.jl` is run in a subprocess and the test passes if it exits zero. When
`env` is `nothing` JET is loaded into the current environment and run directly
(simpler, but only safe when JET coexists with the test deps).

`report_filter` is an optional predicate `report -> Bool`: when supplied, JET is
run via `report_package` and the test asserts that no report for which the
predicate returns `true` survives (a report is kept when the predicate returns
`true`). This lets a package suppress known false positives without silencing
the whole check. For a DynamicPPL `@model` package, pass
[`dynamicppl_model_filter`](@ref), which drops the macro's spurious
`~`/`:=` reports. When `report_filter` is `nothing` (default), JET runs via
`test_package` and fails on any report. `report_filter` is ignored in `env` mode
(the isolated `runtests.jl` owns that configuration).

By default JET is skipped on pre-release Julia (`VERSION.prerelease` is not
empty) and when `JULIA_CI_EXPERIMENTAL=true`, where JET often lags the
compiler. There is no fixed version bound, so JET runs on whichever stable
Julia is current. In `env` mode, the test is skipped with the reason if JET has
no version that resolves in the isolated environment, as on a new release it
does not support yet. Any other resolve failure, such as a dependency with no
`[sources]` pin, is an error.
"""
function test_jet(
        mod::Module; target_modules = (mod,),
        env::Union{Nothing, AbstractString} = nothing,
        skip_experimental::Bool = true,
        report_filter::Union{Nothing, Function} = nothing
    )
    return @testset "JET: $(nameof(mod))" begin
        reason = skip_experimental ? _jet_skip_reason() : nothing
        if reason !== nothing
            @info "JET skipped" reason
            @test_skip "JET skipped: $reason"
            return nothing
        end
        if env === nothing
            # See `test_aqua` for why this goes through `invokelatest`.
            JET = _require_pkg("c3a54625-cd67-489e-a8e7-0a5a0ff4e31b", "JET")
            if report_filter === nothing
                Base.invokelatest(
                    JET.test_package, mod;
                    target_modules = target_modules
                )
            else
                result = Base.invokelatest(
                    JET.report_package, mod;
                    target_modules = target_modules
                )
                reports = Base.invokelatest(JET.get_reports, result)
                kept = filter(report_filter, reports)
                if !isempty(kept)
                    for r in kept
                        @info "JET report (not filtered)" report = sprint(
                            show, r
                        )
                    end
                end
                @test isempty(kept)
            end
        else
            runner = _validate_isolated_env(env, "JET")
            err = _instantiate_isolated_env(env)
            if err === nothing
                @test _run_isolated_env(env, runner)
            elseif _jet_unsupported(env)
                @warn "JET has no version for this Julia" env err
                @test_skip "JET env cannot be instantiated on Julia " *
                    "$VERSION: $err"
            else
                error("JET env $env cannot be resolved:\n$err")
            end
        end
    end
end

# --- development history in comments and release-note files -----------------

# Ways a comment names an issue or pull request: a hash followed by digits
# (bare, or after a repository name), a `GH-` prefix, an issues or pull URL, or
# the word issue or PR followed by a number. An HTML entity such as an
# ampersand, hash and digits is not a reference, and a `#` inside a string is
# dropped by `_comment_text` first.
const _HISTORY_REFERENCE = [
    r"(?<![&\w])#\d+\b",
    r"\w#\d+\b",
    r"\bGH-\d+\b",
    r"/(?:issues|pull)/\d+\b",
    r"\b(?:issue|PR|pull request)s?\s+#?\d+\b"i,
]

# The comment part of a Julia source line, or `nothing`. String literals are
# blanked first, so a `#` inside one does not open a comment.
function _comment_text(line::AbstractString)
    code = replace(line, r"\"(?:[^\"\\]|\\.)*\"" => "\"\"")
    code = replace(code, r"'(?:[^'\\]|\\.)'" => "''")
    i = findfirst('#', code)
    i === nothing && return nothing
    return String(code[i:end])
end

@doc raw"""
    test_comment_history(root; dirs = ("src", "ext"), ignore = String[])

Assert no source comment names an issue or pull request.

A comment says what is true now. The discussion that led to it is in the
commit and the pull request, and a second copy in the source is the one that
goes stale. This flags a hash and digits (bare or after a repository name), a
`GH-` prefix, issue and pull URLs, and the words issue or PR followed by a
number, in a `#` comment or a docstring of any `.jl` file under `dirs` of the
package at `root`.

# Keyword Arguments
  - `dirs`: directories under `root` to scan.
  - `ignore`: file paths, relative to `root`, to skip.

```julia
test_comment_history(pkgdir(MyPackage))
```
"""
function test_comment_history(
        root::AbstractString; dirs = ("src", "ext"),
        ignore::AbstractVector = String[]
    )
    return @testset "Comment history: $(basename(abspath(root)))" begin
        hits = _comment_history_hits(root; dirs, ignore)
        for (file, line, text) in hits
            @error "Issue or pull request reference in a comment" file line text
        end
        @test isempty(hits)
    end
end

# The `(file, line, text)` of every comment or docstring line under `dirs` that
# names an issue or pull request. A line inside a triple-quoted string is read
# whole, since a docstring is as much prose as a comment.
function _comment_history_hits(
        root::AbstractString; dirs = ("src", "ext"),
        ignore::AbstractVector = String[]
    )
    hits = Tuple{String, Int, String}[]
    for (rel, file) in _jl_files(root, dirs, ignore)
        lines = readlines(file)
        in_string, _ = _triple_string_lines(lines)
        for (n, line) in enumerate(lines)
            text = in_string[n] ? line : _comment_text(line)
            text === nothing && continue
            any(rx -> occursin(rx, text), _HISTORY_REFERENCE) &&
                push!(hits, (rel, n, strip(text)))
        end
    end
    return hits
end

# The `(relative path, path)` of each `.jl` file under `dirs` of `root` that is
# not in `ignore`, shared by the source scanners.
function _jl_files(root::AbstractString, dirs, ignore::AbstractVector)
    files = Tuple{String, String}[]
    for dir in dirs
        base = joinpath(root, dir)
        isdir(base) || continue
        for (path, _, names) in walkdir(base), f in names
            endswith(f, ".jl") || continue
            file = joinpath(path, f)
            rel = replace(relpath(file, root), '\\' => '/')
            rel in ignore || push!(files, (rel, file))
        end
    end
    return files
end

# --- source style: line width, trailing whitespace, docstring form -----------

# A line that leaves its statement open, so a string on the next line is an
# argument or an operand, not a docstring.
function _leaves_open(line::AbstractString)
    return occursin(r"(?:[(\[{,=*]|&&|\|\||\|>)$", line)
end

# For each line of a file: whether it sits in a triple-quoted string (its
# opening and closing lines included), and the lines where a bare triple quote
# starts a docstring written without `@doc`.
function _triple_string_lines(lines::AbstractVector{<:AbstractString})
    in_string = falses(length(lines))
    bare_openers = Int[]
    inside = false
    previous = ""
    for (n, line) in enumerate(lines)
        fences = count("\"\"\"", line)
        in_string[n] = inside || fences > 0
        if !inside && strip(line) == "\"\"\"" && !_leaves_open(previous)
            push!(bare_openers, n)
        end
        isodd(fences) && (inside = !inside)
        s = strip(line)
        inside || isempty(s) || startswith(s, "#") || (previous = String(s))
    end
    return in_string, bare_openers
end

# A line over `max_width` characters that is not exempt. Prose in a docstring or
# string is held to one sentence per line instead, a URL cannot be wrapped, and
# a test item's or test set's title is one string.
function _is_long_line(
        line::AbstractString, in_string::Bool, max_width::Integer
    )
    length(line) > max_width || return false
    in_string && return false
    occursin("://", line) && return false
    return !occursin(r"^\s*@test(?:item|set) \"", line)
end

# The `(line, rule)` of every style problem in the lines of one file.
function _style_problems(
        lines::AbstractVector{<:AbstractString}, max_width::Integer
    )
    in_string, bare_openers = _triple_string_lines(lines)
    problems = Tuple{Int, Symbol}[(n, :docstring_form) for n in bare_openers]
    for (n, line) in enumerate(lines)
        _is_long_line(line, in_string[n], max_width) &&
            push!(problems, (n, :line_length))
        occursin(r"[ \t]$", line) && push!(problems, (n, :trailing_whitespace))
    end
    return sort!(problems)
end

@doc raw"""
    test_source_style(root; dirs = ("src", "ext", "test", "benchmark"),
        max_width = 80, ignore = String[])

Assert the Julia source of the package at `root` follows the line and docstring
standards.

Each `.jl` file under `dirs` is checked for three things:

  - A line over `max_width` characters. A line inside a docstring or other
    triple-quoted string is exempt (prose is one sentence per line), and so is a
    line with a URL and a `@testitem` or `@testset` title line.
  - A space or tab at the end of a line.
  - A docstring opened by a bare triple quote. Write it as `@doc raw` followed
    by the triple quote, or as `@doc` with the triple quote where the docstring
    interpolates with `$`.

# Keyword Arguments
  - `dirs`: directories under `root` to scan.
  - `max_width`: the longest line, in characters.
  - `ignore`: file paths, relative to `root`, to skip.

```julia
EpiAwarePackageTools.test_source_style(pkgdir(MyPackage))
```
"""
function test_source_style(
        root::AbstractString; dirs = ("src", "ext", "test", "benchmark"),
        max_width::Integer = 80, ignore::AbstractVector = String[]
    )
    return @testset "Source style: $(basename(abspath(root)))" begin
        hits = _source_style_hits(root; dirs, max_width, ignore)
        for (file, line, rule) in hits
            @error "Source style" file line rule
        end
        isempty(hits) || @error _style_summary(hits)
        @test length(hits) == 0
    end
end

# One line giving the total and the count in each file, so a long list of
# problems is not read as the first few.
function _style_summary(hits)
    counts = Dict{String, Int}()
    for (file, _, _) in hits
        counts[file] = get(counts, file, 0) + 1
    end
    per_file = join(("$f: $n" for (f, n) in sort!(collect(counts))), "; ")
    files = length(counts)
    return "$(length(hits)) source style problems in $files files ($per_file)"
end

# The `(file, line, rule)` of every style problem in the `.jl` files under
# `dirs`.
function _source_style_hits(
        root::AbstractString; dirs, max_width::Integer, ignore::AbstractVector
    )
    hits = Tuple{String, Int, Symbol}[]
    for (rel, file) in _jl_files(root, dirs, ignore)
        for (n, rule) in _style_problems(readlines(file), max_width)
            push!(hits, (rel, n, rule))
        end
    end
    return hits
end

# A `[sources]` path that only works on one machine: rooted, a drive letter, a
# UNC share or the home directory.
const _ABSOLUTE_PATH = r"^(?:/|\\|[A-Za-z]:|~)"

@doc raw"""
    test_source_paths(root)

Assert no `Project.toml` under `root` has a `[sources]` entry with an absolute
`path`.

A `Pkg.develop` or `Pkg.resolve` run in a sandbox can rewrite a relative
`path = ".."` to the absolute path of the checkout, and a commit of that file
breaks every other clone. A path that starts with `/`, `~`, a drive letter or a
UNC share is flagged. Hidden directories and `node_modules` are skipped.

```julia
EpiAwarePackageTools.test_source_paths(pkgdir(MyPackage))
```
"""
function test_source_paths(root::AbstractString)
    return @testset "Source paths: $(basename(abspath(root)))" begin
        hits = _source_path_hits(root)
        for (file, name, path) in hits
            @error "Absolute [sources] path" file name path
        end
        @test isempty(hits)
    end
end

# The `(file, name, path)` of every `[sources]` entry with an absolute `path`
# in the `Project.toml` files under `root`.
function _source_path_hits(root::AbstractString)
    hits = Tuple{String, String, String}[]
    for (dir, subdirs, files) in walkdir(root)
        filter!(d -> !startswith(d, ".") && d != "node_modules", subdirs)
        for f in files
            f in ("Project.toml", "JuliaProject.toml") || continue
            file = joinpath(dir, f)
            parsed = Pkg.TOML.tryparse(read(file, String))
            parsed isa AbstractDict || continue
            sources = get(parsed, "sources", nothing)
            sources isa AbstractDict || continue
            rel = replace(relpath(file, root), '\\' => '/')
            for name in sort!(collect(keys(sources)))
                spec = sources[name]
                spec isa AbstractDict || continue
                path = get(spec, "path", nothing)
                path isa AbstractString || continue
                occursin(_ABSOLUTE_PATH, path) &&
                    push!(hits, (rel, String(name), String(path)))
            end
        end
    end
    return hits
end

# The environments the kit manages, relative to the package root.
const _PIN_ENVS = (
    "", "test", "test/ad", "test/jet", "docs", "benchmark", "test/ADFixtures",
)

# `name => (rev, who)` for each git source of the org in a `[sources]` table.
function _org_git_pins(sources, who::AbstractString)
    pins = Pair{String, Tuple{String, String}}[]
    sources isa AbstractDict || return pins
    for name in sort!(collect(keys(sources)))
        spec = sources[name]
        spec isa AbstractDict || continue
        url = get(spec, "url", nothing)
        url isa AbstractString || continue
        occursin(string("/", WORKFLOWS_ORG, "/"), url) || continue
        rev = string(get(spec, "rev", "(default branch)"))
        push!(pins, String(name) => (rev, String(who)))
    end
    return pins
end

# Whether two revs name the same commit: equal, or two hex SHAs of at least 7
# digits where one is a prefix of the other (a short and a full SHA).
function _same_rev(a::AbstractString, b::AbstractString)
    a == b && return true
    sha = r"^[0-9a-fA-F]{7,40}$"
    (occursin(sha, a) && occursin(sha, b)) || return false
    x, y = lowercase(a), lowercase(b)
    return startswith(x, y) || startswith(y, x)
end

# Whether the revs in `revs` are not all the same commit.
_revs_disagree(revs) = any(r -> !_same_rev(first(revs), r), revs)

# The project directory of one `Manifest.toml` entry: its `path`, or the Pkg
# checkout of its tree, or `nothing` when that is not on this machine.
function _manifest_entry_dir(
        name::AbstractString, entry::AbstractDict, manifest_dir::AbstractString
    )
    path = get(entry, "path", nothing)
    if path isa AbstractString
        dir = normpath(manifest_dir, path)
        return isdir(dir) ? dir : nothing
    end
    tree = get(entry, "git-tree-sha1", nothing)
    uuid = get(entry, "uuid", nothing)
    (tree isa AbstractString && uuid isa AbstractString) || return nothing
    dir = try
        Pkg.Operations.find_installed(
            String(name), Base.UUID(uuid), Base.SHA1(tree)
        )
    catch
        nothing
    end
    return dir isa AbstractString && isdir(dir) ? dir : nothing
end

# How a manifest entry is named in a message: the package and its rev.
function _manifest_entry_label(name::AbstractString, entry::AbstractDict)
    rev = get(entry, "repo-rev", get(entry, "version", "?"))
    return string(name, "@", first(string(rev), 7))
end

# The org git pins held by the dependencies in the manifest of one
# environment, as `name => (rev, who)`.
function _dependency_pins(manifest::AbstractString)
    pins = Pair{String, Tuple{String, String}}[]
    parsed = Pkg.TOML.tryparse(read(manifest, String))
    parsed isa AbstractDict || return pins
    deps = get(parsed, "deps", parsed)
    deps isa AbstractDict || return pins
    for name in sort!(collect(keys(deps)))
        entries = deps[name]
        entries isa AbstractVector || continue
        for entry in entries
            entry isa AbstractDict || continue
            dir = _manifest_entry_dir(name, entry, dirname(manifest))
            dir === nothing && continue
            file = joinpath(dir, "Project.toml")
            isfile(file) || continue
            project = Pkg.TOML.tryparse(read(file, String))
            project isa AbstractDict || continue
            append!(
                pins,
                _org_git_pins(
                    get(project, "sources", nothing),
                    _manifest_entry_label(name, entry)
                )
            )
        end
    end
    return pins
end

# `name => rev` for each entry a manifest resolved from a git repo of the org.
function _resolved_org_revs(manifest::AbstractString)
    revs = Pair{String, String}[]
    parsed = Pkg.TOML.tryparse(read(manifest, String))
    parsed isa AbstractDict || return revs
    deps = get(parsed, "deps", parsed)
    deps isa AbstractDict || return revs
    for name in sort!(collect(keys(deps)))
        entries = deps[name]
        entries isa AbstractVector || continue
        for entry in entries
            entry isa AbstractDict || continue
            url = get(entry, "repo-url", nothing)
            rev = get(entry, "repo-rev", nothing)
            (url isa AbstractString && rev isa AbstractString) || continue
            occursin(string("/", WORKFLOWS_ORG, "/"), url) || continue
            push!(revs, String(name) => String(rev))
        end
    end
    return revs
end

# A problem for each org package a manifest holds at a rev its pins no longer
# name, which `Pkg.resolve` keeps without saying. The environment's own pin is
# the one that counts where it has one, and otherwise any dependency's.
function _stale_manifest_problems(
        root, manifest, rel, direct, reachable, skip
    )
    problems = String[]
    shown = replace(relpath(manifest, root), '\\' => '/')
    for (name, resolved) in _resolved_org_revs(manifest)
        name in skip && continue
        mine = [rev_who for (n, rev_who) in direct if n == name]
        pins = isempty(mine) ?
            [rev_who for (n, rev_who) in reachable if n == name] : mine
        isempty(pins) && continue
        # A pin with no rev follows a branch, which no rev here can name.
        any(
            ((r, _),) -> r == "(default branch)" || _same_rev(resolved, r),
            pins
        ) && continue
        named = join((string(r, " (", w, ")") for (r, w) in pins), ", ")
        push!(
            problems,
            string(
                name, ": ", shown, " resolved ", resolved,
                ", but the pin for ", rel, " is ", named, "; delete ", shown,
                " and instantiate the environment again"
            )
        )
    end
    return problems
end

# The environments under `docs/environments` that have been instantiated. One
# with no manifest holds nothing that could be out of date.
function _doc_envs(root::AbstractString)
    dir = joinpath(root, "docs", "environments")
    isdir(dir) || return String[]
    envs = ("docs/environments/" * name for name in sort!(readdir(dir)))
    return String[
        env for env in envs
            if isfile(joinpath(root, env, "Project.toml")) &&
            isfile(_workspace_manifest_path(root, env))
    ]
end

# The names of the dependencies in a manifest whose checkout is not on this
# machine, so their `[sources]` could not be read.
function _unread_dependencies(manifest::AbstractString)
    parsed = Pkg.TOML.tryparse(read(manifest, String))
    parsed isa AbstractDict || return String[]
    deps = get(parsed, "deps", parsed)
    deps isa AbstractDict || return String[]
    missing_ = String[]
    for name in sort!(collect(keys(deps)))
        entries = deps[name]
        entries isa AbstractVector || continue
        for entry in entries
            entry isa AbstractDict || continue
            haskey(entry, "path") || haskey(entry, "git-tree-sha1") || continue
            _manifest_entry_dir(name, entry, dirname(manifest)) === nothing &&
                push!(missing_, String(name))
        end
    end
    return unique(missing_)
end

# What the org git pins of one environment show: `problems` (errors),
# `warnings` and `skipped`, a reason the environment was not read or `nothing`.
#
# A pin in the environment's own `[sources]` wins over the `[sources]` of a
# dependency, so a package a dependency pins but the environment does not is a
# problem: Pkg falls back to the dependency's rev. A direct pin that differs
# from a dependency's pin only warns, since upstream pins lag routinely.
function _source_pin_report(
        root::AbstractString, env::AbstractString, ignore::AbstractVector
    )
    none = (; problems = String[], warnings = String[], skipped = nothing)
    rel = isempty(env) ? "Project.toml" : string(env, "/Project.toml")
    file = joinpath(root, split(rel, '/')...)
    isfile(file) || return none
    project = Pkg.TOML.tryparse(read(file, String))
    project isa AbstractDict || return none
    manifest = _workspace_manifest_path(root, env)
    isfile(manifest) || return (;
        problems = String[], warnings = String[],
        skipped = "no Manifest.toml, so the environment is not instantiated",
    )
    direct = _org_git_pins(get(project, "sources", nothing), rel)
    # Pkg accepts a `[sources]` entry only for a name in `[deps]` or `[extras]`.
    pinnable = Set{String}(
        vcat(
            collect(String, keys(get(project, "deps", Dict{String, Any}()))),
            collect(String, keys(get(project, "extras", Dict{String, Any}())))
        )
    )
    reachable = _dependency_pins(manifest)
    skip = Set{String}(vcat(String[get(project, "name", "")], String.(ignore)))
    problems = _stale_manifest_problems(
        root, manifest, rel, direct, reachable, skip
    )
    warnings = String[]
    for name in sort!(unique(first.(reachable)))
        name in skip && continue
        mine = [rev_who for (n, rev_who) in direct if n == name]
        theirs = [rev_who for (n, rev_who) in reachable if n == name]
        if isempty(mine)
            revs = join((string(r, " (", w, ")") for (r, w) in theirs), ", ")
            if name in pinnable
                push!(
                    problems,
                    string(
                        name, ": pinned only by dependencies, ", revs,
                        "; pin it in [sources] of ", rel
                    )
                )
            elseif _revs_disagree(first.(theirs))
                # Pkg takes one of the pins and drops the others silently.
                push!(
                    problems,
                    string(
                        name, ": a transitive dependency of ", rel,
                        " that dependencies pin at different revs, ", revs,
                        "; re-pin the disagreeing dependencies to one rev, ",
                        "or add ", name, " as a direct dependency or extra ",
                        "and pin it in [sources] of ", rel
                    )
                )
            else
                # Not a direct dependency, so Pkg would refuse a pin here.
                push!(
                    warnings,
                    string(
                        name, ": a transitive dependency of ", rel,
                        ", pinned by ", revs, ", all at one rev; consider ",
                        "adding it as a direct dependency and pinning it"
                    )
                )
            end
        elseif _revs_disagree(vcat(first(only(mine)), first.(theirs)))
            pins = vcat(mine, theirs)
            push!(
                warnings,
                string(
                    name, ": ",
                    join((string(r, " (", w, ")") for (r, w) in pins), ", ")
                )
            )
        end
    end
    unread = _unread_dependencies(manifest)
    skipped = isempty(unread) ? nothing :
        string("dependencies not installed, so not read: ", join(unread, ", "))
    return (; problems, warnings, skipped)
end

@doc raw"""
    test_source_pins(root; ignore = String[])

Assert every org package that a dependency pins by git `[sources]` is also
pinned in the environment's own `[sources]`.

Pkg reads `[sources]` from the dependencies of an environment, but a pin in the
environment itself wins. A package that only a dependency pins therefore takes
that dependency's rev, and with two such dependencies one of them wins
silently. For the root, `test`, `test/ad`, `test/jet`, `docs`, `benchmark` and
`test/ADFixtures` environments that have a `Project.toml`, and each folder the
package names in `test_folders`, the check reads the
git sources of the `EpiAware` org in the project and in each dependency of its
`Manifest.toml`.

  - It fails for a package that is a direct dependency or extra of the
    environment, when dependencies pin it and the environment does not. The
    message names the package and the revs they pin.
  - It fails for a package that is only a transitive dependency of the
    environment, when dependencies pin it at different revs, since Pkg takes
    one silently. The message names the package, each rev and the dependency
    that pins it.
  - It fails for a package the `Manifest.toml` resolved from git at a rev that
    its pins no longer name, as `Pkg.resolve` keeps the old rev without saying.
    The message names the manifest, the package, the resolved rev and the pins.
  - It warns for a package that is only a transitive dependency of the
    environment and that dependencies all pin at one rev, since Pkg accepts no
    `[sources]` entry for it. It also warns when the environment's own pin
    differs from a dependency's, since upstream pins lag routinely.

An environment with no `Manifest.toml`, and a dependency whose checkout is not
on the machine, cannot be read. Each is logged with its environment and the
reason, and counts as `Broken` in the test summary rather than as a pass, so a
passing check is one that read the pins. It does not fail. Run the check after
the environments are instantiated. A folder with no `Project.toml` has nothing
to check, and the package itself is never reported.

# Keyword Arguments
  - `ignore`: package names to leave out of the check.
  - `envs`: the environments to check, as paths relative to `root` (the root
    itself is `""`). The default is every environment the kit manages.
    `docs` brings the instantiated environments under `docs/environments`.

```julia
EpiAwarePackageTools.test_source_pins(pkgdir(MyPackage))
# One environment, right after it is instantiated:
EpiAwarePackageTools.test_source_pins(pkgdir(MyPackage); envs = ("docs",))
```
"""
function test_source_pins(
        root::AbstractString; ignore::AbstractVector = String[],
        envs = (
            _PIN_ENVS..., ("test/$f" for f in _detect_test_folders(root))...,
        )
    )
    return @testset "Source pins: $(basename(abspath(root)))" begin
        all_envs = "docs" in envs ? (envs..., _doc_envs(root)...) : envs
        for env in all_envs
            isfile(joinpath(root, env, "Project.toml")) || continue
            report = _source_pin_report(root, env, ignore)
            where_ = isempty(env) ? "." : env
            for warning in report.warnings
                @warn(
                    "Source pin differs from a dependency's",
                    env = where_, warning
                )
            end
            for problem in report.problems
                @error "Source pin" env = where_ problem
            end
            if report.skipped === nothing
                @test isempty(report.problems)
            else
                @info(
                    "Source pins not checked", env = where_,
                    reason = report.skipped
                )
                # What could be read still fails; a clean part is no pass.
                isempty(report.problems) || @test isempty(report.problems)
                @test_skip :source_pins_read
            end
        end
    end
end

# The release-note files a package keeps by hand. Release notes live on the
# GitHub release, so a file in the repository is a second copy that drifts.
const _NEWS_FILES = (
    "NEWS", "CHANGELOG", "CHANGES", "HISTORY", "RELEASES", "RELEASE_NOTES",
)

@doc raw"""
    test_no_news_file(root)

Assert the package at `root` keeps no release-notes file (`NEWS.md`,
`CHANGELOG.md`, `CHANGES.md`, `HISTORY.md` and the like, in any case or
extension).

Write the notes on the GitHub release instead, where they cannot drift from
what shipped. The docs build fetches them from there.

```julia
test_no_news_file(pkgdir(MyPackage))
```
"""
function test_no_news_file(root::AbstractString)
    return @testset "No release-notes file: $(basename(abspath(root)))" begin
        found = _news_files(root)
        for f in found
            @error "Release-notes file in the repository" file = f
        end
        @test isempty(found)
    end
end

# Whether a file name is a release-notes file: `NEWS.md`, `release-notes.md`,
# `CHANGELOG` and the like, in any case or extension.
function _is_news_file(name::AbstractString)
    stem = uppercase(replace(first(splitext(name)), '-' => '_'))
    return stem in _NEWS_FILES
end

# The release-notes files at the top of `root`.
function _news_files(root::AbstractString)
    names = filter(f -> isfile(joinpath(root, f)), readdir(root))
    return String[f for f in names if _is_news_file(f)]
end
