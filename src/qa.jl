# Generic QA-helper wrappers that fill the gap left by `quality.jl`: docstring
# format conventions, per-extension method-ambiguity checks, doctests, and code
# formatting/linting. These checks are shared across EpiAware packages.
# The package-specific parts (ignore lists, extension names, allowed
# cross-references) are caller-supplied arguments, never baked in.

@doc raw"""
    test_doctest(mod)

Run Documenter's `doctest` over `mod`.

A thin wrapper that runs the package doctests in one `@testset`. Documenter must
be a dependency of the calling test environment.
Docstring `jldoctest` blocks are run too, with `using <mod>` as the default
`DocTestSetup` when the module sets none.
Docs pages are doctested only when the package has a `docs/src` directory.

`Documenter.doctest` evaluates each docs page's `@meta CurrentModule = <mod>`
block against `Main`. Under `TestItemRunner` the `@testitem` body runs in a
sandbox module, so `Main` has no binding for the package and every `@meta` block
fails with `UndefVarError: <mod> not defined in Main`. To make the standard
`@meta CurrentModule` idiom work under TestItemRunner, the module is bound into
`Main` (under its own name) before doctesting, so the `@meta` blocks resolve.
"""
function test_doctest(mod::Module)
    # See `test_aqua` for why this goes through `invokelatest`.
    Documenter = _require_pkg(
        "e30172f5-a6a5-5a46-863b-614d45cd2de4",
        "Documenter"
    )
    # A docstring `jldoctest` needs the package loaded. `build_docs` sets the
    # same `DocTestSetup`; mirror it here, leaving any module that carries its
    # own setup alone.
    setup = Expr(:using, Expr(:., nameof(mod)))
    for m in Base.invokelatest(Documenter.submodules, mod)
        Base.invokelatest(Documenter.DocMeta.getdocmeta, m, :DocTestSetup) ===
            nothing || continue
        Base.invokelatest(
            Documenter.DocMeta.setdocmeta!, m, :DocTestSetup, setup;
            recursive = false, warn = false
        )
    end
    # Bind `mod` into `Main` so `@meta CurrentModule` resolves under a
    # TestItemRunner sandbox; set only when absent so a real binding is
    # never clobbered.
    name = nameof(mod)
    isdefined(Main, name) ||
        Core.eval(Main, Expr(:(=), name, mod))
    return @testset "doctest: $(nameof(mod))" begin
        # A package with no `docs/src` still has docstrings to doctest.
        root = pkgdir(mod)
        manual = root !== nothing && isdir(joinpath(root, "docs", "src"))
        Base.invokelatest(Documenter.doctest, mod; manual)
    end
end

@doc raw"""
    test_formatting(dirs; verbose = true)
    test_formatting(mod; ...)

Check that the given source trees are Runic-clean.

`dirs` is a collection of directory paths; non-existent entries are skipped, and
each existing directory is checked without modification. Passing a `Module`
defaults to checking the `src`, `test`, `docs`, `benchmark`, and `ext`
directories of the package that owns `mod`. Runic is unconfigurable — there is
one canonical style, so no `style` argument and no per-package config file.

The test passes when every directory is already formatted. Runic must be a
dependency of the calling environment; to keep its `JuliaSyntax` pin from
clashing with JET, run this from an isolated formatter environment (see the
`templates/Taskfile.yml` `test-formatting` target).

Pass `env` (the path to an isolated formatter project directory holding Runic)
to run the check in a subprocess via that project's `runtests.jl`, exactly as
[`test_jet`](@ref) isolates JET. The test then passes when the subprocess exits
zero, and Runic need not be a dependency of the calling environment — the
recommended layout when the test items share an environment with JET.
`verbose`/`dirs` are ignored in `env` mode (the isolated `runtests.jl` owns
that configuration).

The formatting standard is in [Package standards](@ref standards).
"""
function test_formatting(
        dirs; verbose::Bool = true,
        env::Union{Nothing, AbstractString} = nothing
    )
    env === nothing || return _test_formatting_env(env)
    # See `test_aqua` for why this goes through `invokelatest`.
    Runic = _require_pkg("62bfec6d-59d7-401d-8490-b29ee721c001", "Runic")
    existing = filter(isdir, collect(String, dirs))
    return @testset "formatting" begin
        if isempty(existing)
            @test_skip "no source directories found to format-check"
        else
            args = String["--check"]
            verbose && push!(args, "--diff")
            append!(args, existing)
            code = Base.invokelatest(Runic.main, args)
            @test code == 0
        end
    end
end

# Run the formatter check in an isolated subprocess via the shared
# `_validate_isolated_env`/`_run_isolated_env` (cf. `test_jet`'s `env` path
# in quality.jl). Validation happens before the `@testset` so a malformed
# `env` raises directly rather than as a testset failure.
function _test_formatting_env(env::AbstractString)
    runner = _validate_isolated_env(env, "formatter")
    return @testset "formatting" begin
        @test _run_isolated_env(env, runner)
    end
end

function test_formatting(mod::Module; kwargs...)
    src = pathof(mod)
    src === nothing && error("module $(nameof(mod)) has no source path")
    root = dirname(dirname(src))
    dirs = [
        joinpath(root, d)
            for d in ("src", "test", "docs", "benchmark", "ext")
    ]
    return test_formatting(dirs; kwargs...)
end

@doc raw"""
    test_linting(mod; kwargs...)

Run JET static analysis (code linting) over `mod`.

An alias for [`test_jet`](@ref) under the "linting" name used by the standard
package test layout; all keyword arguments forward unchanged. Prefer running JET
in an isolated environment via `env = joinpath(@__DIR__, "jet")` to keep JET's
dependency pins from clashing with the rest of the test environment.
"""
test_linting(mod::Module; kwargs...) = test_jet(mod; kwargs...)

# --- docstring format -------------------------------------------------------

@doc raw"""
    _docstr_text(docstr)

Render one `DocStr`'s text vector to a string, keeping only the
authored prose.

A `DocStr.text` is a vector of pieces: plain interpolation splits it
into several `AbstractString` fragments, and a registered `@template`
wraps each docstring as `[Template{:before}, "<prose>", Template{:after}]`,
so the prose is an interior element, not the last one. Joining only the
`AbstractString`/`Markdown.MD` pieces and dropping the `Template`
markers means a templated package reads the same as a plain one.
"""
function _docstr_text(docstr)
    text = try
        docstr.text
    catch
        return string(docstr)
    end
    pieces = String[]
    for t in text
        if t isa AbstractString || t isa Markdown.MD
            push!(pieces, string(t))
        end
    end
    # No authored prose survived the filter (e.g. a bare `@template`): fall
    # back to stringifying the whole `DocStr` rather than dropping it.
    return isempty(pieces) ? string(docstr) : join(pieces, "\n")
end

# Resolve a binding's docstring to a single string, collapsing the `MultiDoc`
# case (one entry per documented signature) into one block. Returns an empty
# string when nothing is documented, so callers test `isempty`.
function _docstring_content(mod::Module, name::Symbol)
    try
        # A documented submodule (e.g. a public `TestUtils`) stores its
        # docstring in its OWN meta keyed by its self-binding, not in the
        # parent's meta, so look it up there — otherwise the check always
        # reports the submodule as undocumented and records a permanent
        # `@test_skip`.
        val = try
            getfield(mod, name)
        catch
            nothing
        end
        if val isa Module
            mod = val
            name = nameof(val)
        end
        # A name the package defines or extends keeps its docs in the package's
        # own metadata. A pure re-export has them only in the module that owns
        # it, and a `const` alias of a function or type only under the name and
        # module of what it points to, so look in each place in turn.
        owner = try
            Base.binding_module(mod, name)
        catch
            mod
        end
        candidates = Tuple{Module, Module, Symbol}[
            (mod, owner, name), (owner, owner, name),
        ]
        # `parentmodule` has no method for a `Union` (a `const X = Union{...}`
        # alias), whose docstring is already in the package's own metadata.
        if val isa Union{Function, DataType, UnionAll}
            pm = parentmodule(val)
            push!(candidates, (pm, pm, nameof(val)))
        end
        found = nothing
        for (meta_mod, bind_mod, bind_name) in candidates
            binding = Base.Docs.Binding(bind_mod, bind_name)
            meta = Base.Docs.meta(meta_mod)
            haskey(meta, binding) && (found = meta[binding]; break)
        end
        found === nothing && return ""
        doc_obj = found
        if doc_obj isa Base.Docs.MultiDoc
            blocks = String[]
            for (_, docstr) in doc_obj.docs
                push!(blocks, _docstr_text(docstr))
            end
            return join(blocks, "\n\n")
        else
            return _docstr_text(doc_obj)
        end
    catch
        return ""
    end
end

# True when `name` in `mod` resolves to a type rather than a function/value.
function _is_type(mod::Module, name::Symbol)
    try
        return getfield(mod, name) isa Type
    catch
        return false
    end
end

# Distinct, user-meaningful positional argument names across all methods of a
# function, plus whether any method takes keyword arguments. Internal/generated
# names (`#...`, `var"..."`, `##...`) are filtered out.
function _method_args(obj)
    args = Set{Symbol}()
    has_kwargs = false
    for m in methods(obj)
        try
            names = Base.method_argnames(m)
            for arg in (length(names) > 1 ? names[2:end] : Symbol[])
                s = string(arg)
                if arg != Symbol("#unused#") && !startswith(s, "#") &&
                        !startswith(s, "var\"") && arg != Symbol("") &&
                        !occursin("##", s) && length(s) > 1
                    push!(args, arg)
                end
            end
            m.nkw > 0 && (has_kwargs = true)
        catch
            continue
        end
    end
    return collect(args), has_kwargs
end

@doc raw"""
    test_docstring_format(mod; exported_only_examples = true,
        require_field_docs = true, crossref_ignore = (),
        examples_exempt = (), arg_sections_exempt = ())

Check the docstrings of every exported and public symbol in `mod` against the
EpiAware docstring conventions.

For each documented symbol with a meaningful docstring the checks are:

  - structs document each field name somewhere in the docstring (when
    `require_field_docs`);
  - functions with positional arguments include an `# Arguments` section, and
    functions with keyword arguments include a `# Keyword Arguments` section
    (both skipped when `require_arg_sections = false`, for a package whose API
    docs are reference-style rather than sectioned, and for the symbols named
    in `arg_sections_exempt`);
  - exported (and public) functions include an `# Examples` section holding a
    `jldoctest` block or a plain `julia` block (skipped when
    `exported_only_examples` is `false`, which requires examples of every
    function instead; set `require_examples = false` to drop the requirement
    entirely, e.g. for a tooling package whose helpers need external fixtures to
    exemplify, or list the exempt symbols in `examples_exempt`). An `@example`
    block is flagged, because Documenter never expands
    one inside a docstring, so it would render as literal text and never run.
    Prefer `jldoctest`, which [`test_doctest`](@ref) runs;
  - the docstring carries either a `TYPEDSIGNATURES` directive or the symbol's
    own name (i.e. a signature is shown);
  - `[`name`](@ref)` cross-references resolve to another exported/public symbol;
    names in `crossref_ignore` (a tuple of `Symbol`s for upstream names a
    package legitimately links to, e.g. `:pdf`, `:cdf`) are allowed.

`examples_exempt` and `arg_sections_exempt` are tuples of `Symbol`s, strings
or `Regex`es. A symbol they name (or whose name a `Regex` matches) is exempt
from that one requirement while every other symbol is still held to it, so a
package can enforce the check except for a named family:

```julia
test_docstring_format(MyPackage; examples_exempt = (:internal_hook, r"^_?plot"))
```

Symbols without a docstring are skipped here by default (leave existence to
Aqua's `undocumented_names` check). `require_docstrings = true` makes each such
symbol a failure instead, for a package that has no undocumented names left.
The cross-reference check warns rather than fails, matching the original
package-level check.

The documentation standard this check enforces is
[Package standards](@ref standards).
"""
function test_docstring_format(
        mod::Module; exported_only_examples::Bool = true,
        require_field_docs::Bool = true, require_arg_sections::Bool = true,
        require_examples::Bool = true, crossref_ignore::Tuple = (),
        examples_exempt = (), arg_sections_exempt = (),
        require_docstrings::Bool = false
    )
    syms = names(mod)
    types = [s for s in syms if _is_type(mod, s)]
    funcs = [s for s in syms if !_is_type(mod, s)]
    ignore = Set{Symbol}(crossref_ignore)
    return @testset "docstring format: $(nameof(mod))" begin
        @testset "types" begin
            for name in types
                _check_type_docstring(
                    mod, name; require_field_docs, require_docstrings
                )
            end
        end
        @testset "functions" begin
            for name in funcs
                _check_func_docstring(
                    mod, name; exported_only_examples, require_docstrings,
                    require_arg_sections = require_arg_sections &&
                        !_name_exempt(name, arg_sections_exempt),
                    require_examples = require_examples &&
                        !_name_exempt(name, examples_exempt)
                )
            end
        end
        @testset "cross-references" begin
            _check_crossrefs(mod, vcat(types, funcs), ignore)
        end
    end
end

# Whether `name` matches an exemption list: each entry a `Symbol` or `String`
# naming one symbol, or a `Regex` matched against the name, so a package can
# enforce a requirement except for a named family.
function _name_exempt(name::Symbol, exempt)
    exempt isa Union{Tuple, AbstractVector} || (exempt = (exempt,))
    text = String(name)
    return any(exempt) do e
        e isa Regex ? occursin(e, text) : text == String(e)
    end
end

# A docstring counts as "meaningful" when it is more than the bare name plus a
# little boilerplate; mirrors the original per-package heuristic.
function _meaningful(doc::AbstractString, name::Symbol)
    return !isempty(doc) && length(strip(doc)) > length(string(name)) + 10
end

function _check_type_docstring(
        mod, name; require_field_docs, require_docstrings = false
    )
    return @testset "$name" begin
        obj = try
            getfield(mod, name)
        catch
            @test_skip "could not resolve $name"
            return
        end
        doc = _docstring_content(mod, name)
        if !_meaningful(doc, name)
            # A name with no docstring fails when the package asks for one,
            # and is recorded as skipped otherwise.
            require_docstrings ? (@test _meaningful(doc, name)) :
                (@test_skip "$name has no meaningful docstring")
            return
        end
        if require_field_docs && isstructtype(obj)
            fields = try
                fieldnames(obj)
            catch
                Symbol[]
            end
            for f in fields
                @test occursin(string(f), doc)
            end
            isempty(fields) && @test true
        else
            @test true
        end
    end
end

# Documenter never expands `@example` inside a docstring, so such a block would
# render as literal text and never run. A worked example therefore has to sit in
# an `# Examples` section as a `jldoctest` block (run by `test_doctest`) or a
# plain `julia` block (shown, not run).
const _EXAMPLES_HEADING = r"^#+[ \t]*Examples?[ \t]*$"m
const _EXAMPLE_FENCE = r"^[ \t]*```(?:jldoctest|julia)\b"m
const _ATEXAMPLE_FENCE = r"^[ \t]*```@example\b"m

# True when an `# Examples` section holds an example fence. The section ends at
# the next heading, so a block under a later heading does not count. Lines
# inside a fence are skipped, since a `# comment` there is not a heading.
function _has_example(doc::AbstractString)
    in_section = false
    in_fence = false
    for line in eachline(IOBuffer(doc))
        if occursin(r"^[ \t]*```", line)
            if !in_fence && in_section && occursin(_EXAMPLE_FENCE, line)
                return true
            end
            in_fence = !in_fence
        elseif !in_fence && occursin(r"^#+[ \t]", line)
            in_section = occursin(_EXAMPLES_HEADING, line)
        end
    end
    return false
end

function _check_example(name, doc)
    if occursin(_ATEXAMPLE_FENCE, doc)
        @error "$name: Documenter does not expand `@example` blocks in " *
            "docstrings, so it renders as literal text and never runs. " *
            "Put a `jldoctest` block under an `# Examples` heading instead."
        return @test false
    end
    ok = _has_example(doc)
    ok || @error "$name: the docstring needs an `# Examples` section with " *
        "a `jldoctest` (or plain `julia`) block."
    return @test ok
end

function _check_func_docstring(
        mod, name; exported_only_examples,
        require_arg_sections, require_examples, require_docstrings = false
    )
    return @testset "$name" begin
        obj = try
            getfield(mod, name)
        catch
            @test_skip "could not resolve $name"
            return
        end
        doc = _docstring_content(mod, name)
        if !_meaningful(doc, name)
            # A name with no docstring fails when the package asks for one,
            # and is recorded as skipped otherwise.
            require_docstrings ? (@test _meaningful(doc, name)) :
                (@test_skip "$name has no meaningful docstring")
            return
        end
        args, has_kwargs = _method_args(obj)
        if require_arg_sections
            !isempty(args) && @test occursin("# Arguments", doc)
            has_kwargs && @test occursin("# Keyword Arguments", doc)
        end
        if require_examples && (!exported_only_examples || name in names(mod))
            _check_example(name, doc)
        end
        @test occursin("TYPEDSIGNATURES", doc) || occursin(string(name), doc)
    end
end

# True when the qualified reference `Mod.name` resolves, as Documenter would:
# the first component is `mod` itself or a module bound in `mod`, each further
# component but the last is a module, and the last is a binding of that module.
# An unqualified name is not resolved here.
function _crossref_resolves(mod::Module, ref::AbstractString)
    parts = split(ref, '.')
    length(parts) >= 2 || return false
    any(isempty, parts) && return false
    first_sym = Symbol(parts[1])
    start = if first_sym === nameof(mod)
        mod
    elseif isdefined(mod, first_sym) && getfield(mod, first_sym) isa Module
        getfield(mod, first_sym)
    else
        nothing
    end
    start === nothing && return false
    current = start
    for part in parts[2:(end - 1)]
        sym = Symbol(part)
        isdefined(current, sym) || return false
        current = getfield(current, sym)
        current isa Module || return false
    end
    return isdefined(current, Symbol(parts[end]))
end

function _check_crossrefs(mod, allnames, ignore)
    nameset = Set{Symbol}(allnames)
    for name in allnames
        doc = _docstring_content(mod, name)
        _meaningful(doc, name) || continue
        for m in eachmatch(r"`([^`]+)`\]\(@ref\)", doc)
            cap = m.captures[1]
            cap === nothing && continue
            ref = Symbol(cap)
            if ref ∉ nameset && ref ∉ ignore &&
                    !_crossref_resolves(mod, cap)
                @warn "$name references unknown $ref in an @ref cross-reference"
            end
        end
    end
    # The cross-reference check is advisory (warnings), so it always passes.
    return @test true
end

# --- extension ambiguities --------------------------------------------------

# True when method `m` is defined in a module whose name starts with one of the
# allowed surface prefixes (the package, its extensions, or a named trigger).
function _on_surface(m, prefixes)
    mn = string(m.module)
    return any(p -> startswith(mn, p), prefixes)
end

@doc raw"""
    raw_ambiguity_count(mod, extname)

Total (unfiltered) method-ambiguity count over `(mod, ext)`, where `ext` is the
loaded extension named `extname`. Useful as a sanity check that third-party
phantom ambiguities are present before [`test_ext_ambiguities`](@ref) filters
them out (so the on-surface filter is doing real work, not trivially empty).
"""
function raw_ambiguity_count(mod::Module, extname::Symbol)
    ext = Base.get_extension(mod, extname)
    ext === nothing && error("extension $extname is not loaded")
    return length(detect_ambiguities(mod, ext; recursive = false))
end

@doc raw"""
    on_surface_ambiguities(mod, extname; prefixes = (string(nameof(mod)),))

The ambiguous method pairs over `(mod, ext)` that `mod` or its extension owns:
both methods live in a module whose name starts with one of `prefixes`. This
drops pairs owned by an unrelated third party (e.g. a `::Num` overload from a
Symbolics integration that collides with every concrete `f(::Dist, ::Real)`),
keeping only ambiguities the package or its extension actually introduces.

`prefixes` defaults to the package name (which also covers its extensions, since
extension modules are named `<Package>...Ext`); pass extra prefixes for trigger
packages whose methods participate in a legitimate pair (e.g.
`("MyPkg", "Distributions")`).
"""
function on_surface_ambiguities(
        mod::Module, extname::Symbol;
        prefixes = (string(nameof(mod)),)
    )
    ext = Base.get_extension(mod, extname)
    ext === nothing && error("extension $extname is not loaded")
    pre = collect(String, prefixes)
    amb = detect_ambiguities(mod, ext; recursive = false)
    return filter(
        p -> _on_surface(p[1], pre) && _on_surface(p[2], pre), amb
    )
end

@doc raw"""
    test_ext_ambiguities(mod, extname; prefixes = (string(nameof(mod)),),
        expect_phantoms = false, broken = false)

Assert the loaded extension `extname` of `mod` introduces no method ambiguity on
the package's own surface.

`Aqua.test_ambiguities` runs in a subprocess with no extensions loaded, so it
never sees an extension's method table; this check loads in-process and filters
to ambiguities `mod` or its extension owns (see
[`on_surface_ambiguities`](@ref)). The caller is responsible for `import`-ing
the extension's trigger package(s) before calling so the extension is loaded.

  - `prefixes` is the set of allowed surface module-name prefixes (see
    [`on_surface_ambiguities`](@ref)).
  - `expect_phantoms = true` additionally asserts the raw count is positive,
    proving third-party phantom pairs exist and the on-surface filter is doing
    real work (use for an extension pulling in e.g. a Symbolics integration).
  - `broken = true` records the no-ambiguity assertion as `@test_broken`, for
    quarantining a known, issue-tracked extension-only ambiguity without
    silencing it; the test flips green when the bug is fixed.
"""
function test_ext_ambiguities(
        mod::Module, extname::Symbol;
        prefixes = (string(nameof(mod)),), expect_phantoms::Bool = false,
        broken::Bool = false
    )
    return @testset "ext ambiguities: $extname" begin
        expect_phantoms && @test raw_ambiguity_count(mod, extname) > 0
        amb = on_surface_ambiguities(mod, extname; prefixes = prefixes)
        if broken
            @test_broken isempty(amb)
        else
            @test isempty(amb)
        end
    end
end
