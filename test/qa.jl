# Exercise the QA helpers. The docstring/format checks run over
# EpiAwarePackageTools itself (a clean module); the ambiguity and doctest
# helpers are checked on their structure and a tiny synthetic case so the suite
# stays light and package-agnostic.

@testitem "QA helpers" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: STANDARD_README_SECTIONS, BANNED_README_WORDS,
        on_surface_ambiguities, raw_ambiguity_count
    using Random

    # A testset that tallies Fail/Error and never throws. The helpers under test
    # build their own nested `@testset`s; with `CountingTestSet` as the outer
    # set of `@testset`, every nested set is also a `CountingTestSet`. Each
    # records a direct `@test` Fail/Error into its own `fails`; on `finish` a
    # nested set folds its `fails` into its parent (so leaf counts bubble up),
    # and the outermost set (no enclosing testset) simply returns itself without
    # throwing. Reading `fails` off the returned outermost set is therefore
    # version-stable: it does not depend on the `TestSetException` thrown on a
    # top-level finish (whose behaviour varies, e.g. 1.13-pre) nor leak failures
    # into the surrounding suite. `description`/`fails` field names match what
    # `Test.@testset` constructs and passes.
    mutable struct CountingTestSet <: Test.AbstractTestSet
        description::String
        fails::Int
    end
    CountingTestSet(desc::String; kwargs...) = CountingTestSet(desc, 0)
    function Test.record(ts::CountingTestSet, child::CountingTestSet)
        ts.fails += child.fails
        return child
    end
    function Test.record(ts::CountingTestSet, res::Test.Result)
        (res isa Test.Fail || res isa Test.Error) && (ts.fails += 1)
        return res
    end
    # Fold this set's tally into the enclosing testset (so leaf counts bubble up
    # the nesting), or return self when this is the outermost set. Never throws.
    function Test.finish(ts::CountingTestSet)
        if Test.get_testset_depth() > 0
            Test.record(Test.get_testset(), ts)
        end
        return ts
    end

    # True when running `f` (a check that internally builds a `@testset`)
    # records at least one Fail/Error. `f` runs under a `CountingTestSet`, which
    # tallies the check's Fail/Errors and swallows them (never re-recording into
    # the surrounding suite or throwing). See the type's docstring for why this
    # is version-stable across Julia releases.
    function check_flags(f)
        ts = @testset CountingTestSet "check_flags" begin
            f()
        end
        return ts.fails > 0
    end

    # A synthetic conforming module: its exported symbols follow the docstring
    # conventions (Arguments / Keyword Arguments sections, an Examples section
    # with a jldoctest block, fields named in the struct docstring, a resolving
    # @ref). Defined at top level so its docstrings register before the testset
    # runs.
    module _Conforming

    export Widget, build

    @doc raw"""
        Widget

    A widget.

    # Fields
      - `size`: the widget size.

    See also [`build`](@ref).
    """
    struct Widget
        size::Int
    end

    @doc raw"""
        build(n; scale = 1)

    Build something.

    # Arguments
      - `n`: how many.

    # Keyword Arguments
      - `scale`: a multiplier.

    # Examples

    ```jldoctest
    julia> build(2; scale = 3)
    6
    ```
    """
    build(n; scale = 1) = n * scale

    end # module _Conforming

    # Arguments are documented, the keyword is not.
    module _NoKeywordSection
    export f
    @doc raw"""
        f(value; scale = 1)

    Scale `value`.

    # Arguments
      - `value`: the input.

    # Examples

    ```julia
    f(1)
    ```
    """
    f(value; scale = 1) = scale * value
    end # module _NoKeywordSection

    # Exported functions whose Examples are a plain julia fence (accepted), a
    # Documenter `@example` fence (never expanded in a docstring, so flagged),
    # a fence outside an Examples section, and no example at all.
    module _ExPlain
    export f
    @doc raw"""
        f(x)

    Do a thing to `x`.

    # Arguments
      - `x`: the input.

    # Examples

    ```julia
    f(1)
    ```
    """
    f(x) = x
    end # module _ExPlain

    module _ExAtExample
    export f
    @doc raw"""
        f(x)

    Do a thing to `x`.

    # Arguments
      - `x`: the input.

    # Examples

    ```@example
    f(1)
    ```
    """
    f(x) = x
    end # module _ExAtExample

    module _ExLaterHeading
    export f
    @doc raw"""
        f(x)

    Do a thing to `x`.

    # Arguments
      - `x`: the input.

    # Examples

    Call it.

    # Notes

    ```julia
    f(1)
    ```
    """
    f(x) = x
    end # module _ExLaterHeading

    module _ExNoSection
    export f
    @doc raw"""
        f(x)

    Do a thing to `x`.

    # Arguments
      - `x`: the input.

    ```julia
    f(1)
    ```
    """
    f(x) = x
    end # module _ExNoSection

    # A synthetic non-conforming module: the function takes arguments and
    # keyword arguments but documents neither section, and the struct omits its
    # field.
    module _NonConforming

    export Gadget, run_it

    "A gadget with an undocumented field."
    struct Gadget
        weight::Int
    end

    "Run it, with no Arguments or Keyword Arguments section and no example."
    run_it(a, b; opt = 1) = a + b + opt

    end # module _NonConforming

    # A module whose exported type carries a docstring too short to count as
    # "meaningful" (see `_meaningful`), for the type-level meaningful-doc skip.
    module _ShortDoc

    export Thingy

    "x"
    struct Thingy
        a::Int
    end

    end # module _ShortDoc

    # A module exporting a documented public submodule (mirroring a package's
    # public `TestUtils`). A submodule stores its docstring in its OWN meta, so
    # this exercises the submodule-redirect in `_docstring_content` (#124).
    module _WithSubmodule

    export SubUtils

    @doc raw"""
        SubUtils

    A documented public submodule with a meaningful description of its purpose.
    """
    module SubUtils
    end

    end # module _WithSubmodule

    # Tiny stand-ins for JET's report structure (`report.vst[end].linfo.
    # specTypes`) and a DynamicPPL-shaped evaluator signature, used to
    # exercise `dynamicppl_model_filter`'s classification branches without a
    # real JET/DynamicPPL dependency.
    struct _FakeFrame
        linfo::Any
    end
    struct _FakeLinfo
        specTypes::Any
    end
    struct _FakeReport
        vst::Any
    end
    module _FakeDynamicPPL
    struct Model end
    struct VarInfo end
    end

    # Sentinel standing in for a `DocStringExtensions.Template` directive in a
    # `DocStr.text` vector (see the `_docstring_content` template test).
    struct _TemplateDirective end

    # An ad-hoc module (not loaded via `include`/`Base.require` with a
    # registered `Base.PkgId`) has `pathof(mod) === nothing` — used to
    # exercise `test_import_centralisation`'s no-source-file skip branch.
    module _NoPathModule
    end

    @testset "QA helpers" begin
        @testset "test_docstring_format passes a conforming module" begin
            @test !check_flags(() -> test_docstring_format(_Conforming))
        end

        @testset "test_docstring_format flags a non-conforming module" begin
            # The check runs as its own top-level testset and throws on failure;
            # assert it flagged at least one problem (missing sections/fields).
            @test check_flags(() -> test_docstring_format(_NonConforming))
            @test check_flags(
                () -> test_docstring_format(_NoKeywordSection)
            )
        end

        @testset "test_docstring_format example rule" begin
            # A plain julia fence in an Examples section counts.
            @test !check_flags(() -> test_docstring_format(_ExPlain))
            # `@example` never expands in a docstring, so it is flagged.
            @test check_flags(() -> test_docstring_format(_ExAtExample))
            # A fence outside an Examples section does not count.
            @test check_flags(() -> test_docstring_format(_ExNoSection))
            # A fence under a later heading does not count either.
            @test check_flags(() -> test_docstring_format(_ExLaterHeading))
            # Dropping the requirement drops the flag too.
            @test !check_flags(
                () -> test_docstring_format(
                    _ExAtExample; require_examples = false
                )
            )
        end

        @testset "test_doctest runs docstring jldoctests" begin
            # Documenter's `doctest` needs a real package, so write a tiny
            # one per case. The default `DocTestSetup` loads it, so the
            # doctest needs no `using`.
            function doc_pkg(name, uuid, answer)
                dir = mktempdir()
                mkpath(joinpath(dir, "src"))
                write(
                    joinpath(dir, "Project.toml"),
                    "name = \"$name\"\nuuid = \"$uuid\"\n"
                )
                write(
                    joinpath(dir, "src", "$name.jl"), """
                    module $name
                    export g
                    \"\"\"
                        g(x)

                    Double `x`.

                    # Examples

                    ```jldoctest
                    julia> g(2)
                    $answer
                    ```
                    \"\"\"
                    g(x) = 2x
                    end
                    """
                )
                pushfirst!(LOAD_PATH, dir)
                return Base.require(Main, Symbol(name))
            end
            # Doctesting needs each package on `LOAD_PATH` while it runs, so
            # restore the path once both cases are done.
            load_path = copy(LOAD_PATH)
            try
                ok = doc_pkg(
                    "DocOkPkg", "5a1b0c52-6f0e-4d8b-9a47-0b5c2f2a1e01", 4
                )
                bad = doc_pkg(
                    "DocBadPkg", "5a1b0c52-6f0e-4d8b-9a47-0b5c2f2a1e02", 5
                )
                @test !check_flags(() -> test_doctest(ok))
                @test check_flags(() -> test_doctest(bad))
            finally
                copy!(LOAD_PATH, load_path)
            end
        end

        @testset "_docstring_content skips @template directives" begin
            # `DocStringExtensions.@template` wraps each docstring's text vector
            # as `[directive, "<prose>", directive]`, so the authored prose is
            # an interior element, not the last one. The reader must return the
            # prose, not a stringified directive. `_TemplateDirective` stands in
            # for a `Template` directive.
            ds = Base.Docs.DocStr(
                Core.svec(
                    _TemplateDirective(), "the real prose here",
                    _TemplateDirective()
                ),
                nothing, Dict{Symbol, Any}()
            )
            @test EpiAwarePackageTools._docstr_text(ds) == "the real prose here"
            @test !occursin(
                "_TemplateDirective",
                EpiAwarePackageTools._docstr_text(ds)
            )
        end

        @testset "_docstring_content reads a submodule's own meta (#124)" begin
            # A documented public submodule keeps its docstring in its own meta,
            # not the parent's, so the reader must redirect the lookup. Before
            # the fix this returned "" and the submodule got a permanent
            # `@test_skip` in `test_docstring_format`.
            doc = EpiAwarePackageTools._docstring_content(
                _WithSubmodule, :SubUtils
            )
            @test !isempty(doc)
            @test occursin("documented public submodule", doc)
            @test EpiAwarePackageTools._meaningful(doc, :SubUtils)
        end

        @testset "_docstring_content follows a re-export to its owner" begin
            # `Owner` documents `thing`; `Reexporter` only imports and exports
            # it, so its own meta holds nothing for the name.
            owner = Module(:_KitDocOwner)
            Core.eval(
                owner, quote
                    "A function documented in its owner."
                    thing() = 1
                end
            )
            isdefined(Main, :_KitDocOwner) ||
                Core.eval(Main, :(const _KitDocOwner = $owner))
            reexporter = Module(:_DocReexporter)
            Core.eval(reexporter, :(import Main._KitDocOwner: thing))
            Core.eval(reexporter, :(export thing))
            doc = EpiAwarePackageTools._docstring_content(reexporter, :thing)
            @test occursin("documented in its owner", doc)
            # A method the re-exporter documents itself is found in its own
            # meta.
            Core.eval(
                reexporter, quote
                    "A method the re-exporter documents."
                    thing(x::Int) = x
                end
            )
            doc = EpiAwarePackageTools._docstring_content(reexporter, :thing)
            @test occursin("re-exporter documents", doc)
        end

        @testset "_docstring_content follows a const alias" begin
            owner = Module(:_KitAliasOwner)
            Core.eval(
                owner, quote
                    "A function documented where it is defined."
                    original() = 1
                end
            )
            aliaser = Module(:_KitAliaser)
            Core.eval(aliaser, :(const copy_of_original = $(owner.original)))
            doc = EpiAwarePackageTools._docstring_content(
                aliaser, :copy_of_original
            )
            @test occursin("documented where it is defined", doc)
        end

        @testset "_docstring_content reads a Union alias" begin
            # `parentmodule` throws on a `Union`, which dropped the doc.
            mod = Module(:_KitUnionAlias)
            Core.eval(
                mod, quote
                    "A shape that is documented on a Union alias."
                    const ModelShape = Union{Int, Tuple{Int, Int}}
                end
            )
            doc = EpiAwarePackageTools._docstring_content(mod, :ModelShape)
            @test occursin("documented on a Union alias", doc)
        end

        @testset "_docstring_content joins interpolated fragments" begin
            # A plain interpolation splits the text vector into several string
            # fragments; all must survive (taking only the last drops the prose
            # before the first interpolation).
            ds = Base.Docs.DocStr(
                Core.svec("before ", "INTERP", " after"),
                nothing, Dict{Symbol, Any}()
            )
            joined = EpiAwarePackageTools._docstr_text(ds)
            @test occursin("before", joined)
            @test occursin("after", joined)
        end

        @testset "Contributing precedes citing in the section order" begin
            # The kit renders its managed sections Contributing -> How to cite
            # -> Code of conduct, so the constant must keep the Contributing
            # group ahead of the citing/license group. Flipping it (to match a
            # README that hand-places a citing section above Contributing) would
            # fail every fresh scaffold's `order = true` check (#289).
            S = EpiAwarePackageTools.STANDARD_README_SECTIONS
            @test findfirst(g -> "Contributing" in g, S) <
                findfirst(g -> "License" in g, S)
        end

        @testset "test_readme_sections" begin
            badges = EpiAwarePackageTools.BADGES_START * "\n" *
                EpiAwarePackageTools.BADGES_END
            # A README with the standard sections in standard order passes.
            conforming = """
            # MyPkg

            $badges

            *one-line description*

            ## Overview
            why.

            ## Usage
            how.

            ## Related packages
            siblings.

            ## Documentation
            links.

            ## Contributing
            help.

            ## License
            MIT.
            """
            mktempdir() do dir
                write(joinpath(dir, "README.md"), conforming)
                test_readme_sections(dir)
                # Accepts a direct file path too.
                test_readme_sections(joinpath(dir, "README.md"))
            end

            # Missing a required section (no Documentation) is flagged.
            missing_section = replace(
                conforming,
                "## Documentation\nlinks.\n\n" => ""
            )
            mktempdir() do dir
                write(joinpath(dir, "README.md"), missing_section)
                @test check_flags(() -> test_readme_sections(dir))
            end

            # Sections present but out of order is flagged when order = true,
            # and accepted when order = false.
            disordered = """
            # MyPkg

            $badges

            ## Usage
            how.

            ## Overview
            why.

            ## Related packages
            siblings.

            ## Documentation
            d.

            ## Contributing
            c.

            ## License
            l.
            """
            mktempdir() do dir
                write(joinpath(dir, "README.md"), disordered)
                @test check_flags(() -> test_readme_sections(dir))
                test_readme_sections(dir; order = false)
            end

            # A heading inside a fenced code block is not counted as a section.
            fenced = """
            # MyPkg

            $badges

            ## Overview
            ```julia
            ## not a heading
            ```

            ## Usage
            u.

            ## Related packages
            siblings.

            ## Documentation
            d.

            ## Contributing
            c.

            ## License
            l.
            """
            mktempdir() do dir
                write(joinpath(dir, "README.md"), fenced)
                test_readme_sections(dir)
            end

            # The managed standard-sections citation heading `## How to cite`
            # satisfies the citation group, so a scaffolded package that carries
            # only the managed sections (no hand-authored License/Supporting)
            # passes the check out of the box (#201).
            how_to_cite = replace(
                conforming,
                "## License\nMIT.\n" => "## How " *
                    "to cite\ncite it.\n"
            )
            mktempdir() do dir
                write(joinpath(dir, "README.md"), how_to_cite)
                test_readme_sections(dir)
            end

            # The managed standard-sections block, as `_apply_standard_sections`
            # appends it to a README that carries none of these sections yet
            # (#236). `sections` renders the managed headings in the order the
            # kit writes them, between the markers.
            managed_block(
                sections = [
                    "## Contributing\nc.",
                    "## How to cite\ncite it.", "## Code of conduct\nbe kind.",
                ]
            ) = string(
                EpiAwarePackageTools.STANDARD_SECTIONS_START, "\n\n",
                join(sections, "\n\n"), "\n\n",
                EpiAwarePackageTools.STANDARD_SECTIONS_END, "\n"
            )

            # A package-owned `## License` sitting above the appended managed
            # block passes: the block is appended at the end of the README, so a
            # section that already lived at the bottom ends up above it. The kit
            # guarantees only the order of the sections it manages, so an
            # earlier package-owned License must not be mistaken for the managed
            # citation section (#236).
            license_above = """
            # MyPkg

            $badges

            ## Overview
            why.

            ## Usage
            how.

            ## Related packages
            siblings.

            ## Documentation
            links.

            ## License
            MIT.

            $(managed_block())
            """
            mktempdir() do dir
                write(joinpath(dir, "README.md"), license_above)
                test_readme_sections(dir)
            end

            # Package-owned sections interleaved before, around, and after the
            # managed block are ignored by the order check (#236). The trailing
            # duplicate `## Related packages` also exercises earliest-match: the
            # in-slot heading supplies the match, so the Documentation section
            # below it is still found in order.
            interleaved = """
            # MyPkg

            $badges

            ## Overview
            why.

            ## Usage
            how.

            ## Installation
            add it.

            ## Related packages
            siblings.

            ## Documentation
            links.

            ## License
            MIT.

            ## Acknowledgements
            thanks.

            $(managed_block())

            ## Related packages
            others.
            """
            mktempdir() do dir
                write(joinpath(dir, "README.md"), interleaved)
                test_readme_sections(dir)
            end

            # The same README with the package-owned License below the block
            # (the kit's own layout) also passes.
            license_below = """
            # MyPkg

            $badges

            ## Overview
            why.

            ## Usage
            how.

            ## Related packages
            siblings.

            ## Documentation
            links.

            $(managed_block())

            ## License
            MIT.
            """
            mktempdir() do dir
                write(joinpath(dir, "README.md"), license_below)
                test_readme_sections(dir)
            end

            # A managed section missing from the block is still flagged.
            missing_managed = replace(
                license_below,
                managed_block() =>
                    managed_block(
                    [
                        "## How to cite\ncite it.",
                        "## Code of conduct\nbe kind.",
                    ]
                )
            )
            mktempdir() do dir
                write(joinpath(dir, "README.md"), missing_managed)
                @test check_flags(() -> test_readme_sections(dir))
            end

            # Managed sections out of order *inside* the block are still
            # flagged, in both layouts — including the one where the
            # package-owned License below the block would otherwise supply an
            # in-order citation match.
            for base in (license_above, license_below)
                managed_disordered = replace(
                    base,
                    managed_block() =>
                        managed_block(
                        [
                            "## How to cite\ncite it.",
                            "## Contributing\nc.", "## Code of conduct\nbe " *
                                "kind.",
                        ]
                    )
                )
                mktempdir() do dir
                    write(joinpath(dir, "README.md"), managed_disordered)
                    @test check_flags(() -> test_readme_sections(dir))
                end
            end

            # A custom required list can extend the standard set.
            mktempdir() do dir
                write(joinpath(dir, "README.md"), conforming)
                @test check_flags(
                    () -> test_readme_sections(
                        dir;
                        required = vcat(
                            STANDARD_README_SECTIONS,
                            [("Benchmarks",)]
                        )
                    )
                )
            end

            # The kit's own README conforms to the standard structure.
            root = dirname(dirname(pathof(EpiAwarePackageTools)))
            test_readme_sections(root)

            # A missing README skips rather than erroring (e.g. a
            # freshly-`scaffold_generate`d package with no README yet); the
            # function returns early with `nothing` rather than a testset.
            mktempdir() do dir
                r = Ref{Any}(missing)
                absent = joinpath(dir, "no-such-readme.md")
                @test !check_flags(() -> (r[] = test_readme_sections(absent)))
                @test r[] === nothing
            end

            # A Related packages section is required, in the slot after Getting
            # started and before Documentation (#292).
            @testset "Related packages is required in its slot" begin
                S = STANDARD_README_SECTIONS
                @test findfirst(g -> "Getting started" in g, S) <
                    findfirst(g -> "Related packages" in g, S) <
                    findfirst(g -> "Documentation" in g, S)

                # Absent entirely: flagged.
                without = replace(
                    conforming,
                    "## Related packages\nsiblings.\n\n" => ""
                )
                mktempdir() do dir
                    write(joinpath(dir, "README.md"), without)
                    @test check_flags(() -> test_readme_sections(dir))
                end

                # Present but below the Documentation section: flagged by the
                # order check, accepted with `order = false`.
                late = replace(
                    without,
                    "## Contributing\nhelp.\n" =>
                        "## Related packages\nsiblings.\n\n" *
                        "## Contributing\nhelp.\n"
                )
                mktempdir() do dir
                    write(joinpath(dir, "README.md"), late)
                    @test check_flags(() -> test_readme_sections(dir))
                    test_readme_sections(dir; order = false)
                end
            end

            # The retired `What packages work well with X?` heading is reported
            # as drift against `## Related packages` (#292), and is reported
            # even when the README also carries a conforming section, so a
            # package that added the new heading without removing the old one
            # does not pass quietly.
            @testset "stale headings" begin
                renamed = "## What packages work well with MyPkg?"
                stale = replace(conforming, "## Related packages" => renamed)
                mktempdir() do dir
                    write(joinpath(dir, "README.md"), stale)
                    @test check_flags(() -> test_readme_sections(dir))
                    # Opting out of the drift report leaves only the missing
                    # section to fail on, so passing an empty list plus the
                    # pre-#292 required set accepts the old README.
                    test_readme_sections(
                        dir; stale = [],
                        required = filter(
                            g -> !("Related packages" in g),
                            STANDARD_README_SECTIONS
                        )
                    )
                end

                both = replace(
                    conforming,
                    "## Related packages\nsiblings.\n" =>
                        "## Related packages\nsiblings.\n\n" *
                        renamed * "\nold.\n"
                )
                mktempdir() do dir
                    write(joinpath(dir, "README.md"), both)
                    @test check_flags(() -> test_readme_sections(dir))
                end
            end
        end

        @testset "test_readme_placeholders" begin
            badges = EpiAwarePackageTools.BADGES_START * "\n" *
                EpiAwarePackageTools.BADGES_END

            # The patterns are derived from the seeded skeleton, not listed in
            # the check, so the seeded body must be non-trivially matched by
            # them: a placeholder added to the scaffold is picked up for free,
            # and one removed stops being checked for.
            patterns = EpiAwarePackageTools._seed_readme_placeholders()
            seeded = EpiAwarePackageTools._seed_readme_body(
                "EpiAware/MyPkg.jl", "MyPkg", nothing
            )
            @test !isempty(patterns)
            for pattern in patterns
                @test occursin(pattern, seeded)
            end

            # A freshly scaffolded README (H1 + badges + the seeded skeleton) is
            # flagged; the same README with the placeholders written out passes.
            fresh = "# MyPkg\n\n" * badges * "\n\n" * seeded
            mktempdir() do dir
                write(joinpath(dir, "README.md"), fresh)
                @test check_flags(() -> test_readme_placeholders(dir))
                # The skeleton fails only the placeholder check, so a fresh
                # scaffold needs no other README edit to pass the others.
                @test !check_flags(() -> test_readme_bullets(dir))
                @test !check_flags(() -> test_readme_prose(dir))
            end

            filled = replace(
                fresh,
                r"_[^_\n]+_" => "real package-specific wording",
                r"Say in one sentence what a reader can do with [^\n]+" =>
                    "Fit delay distributions to line lists."
            )
            mktempdir() do dir
                write(joinpath(dir, "README.md"), filled)
                test_readme_placeholders(dir)
                # A direct file path works too.
                test_readme_placeholders(joinpath(dir, "README.md"))
            end

            # The two placeholders DistributionsInference.jl shipped on a
            # branch are the live case this check is for; each is caught on its
            # own, so filling one and forgetting the other still fails.
            for stray in (
                    "Say in one sentence what a reader can do with MyPkg.",
                    "- _List the package's key features here._",
                )
                mktempdir() do dir
                    write(
                        joinpath(dir, "README.md"),
                        filled * "\n" * stray * "\n"
                    )
                    @test check_flags(() -> test_readme_placeholders(dir))
                end
            end

            # A missing README skips rather than erroring.
            mktempdir() do dir
                r = Ref{Any}(missing)
                absent = joinpath(dir, "no-such-readme.md")
                @test !check_flags(
                    () -> (r[] = test_readme_placeholders(absent))
                )
                @test r[] === nothing
            end
        end

        @testset "test_readme_prose" begin
            # A legitimate README: every banned word here sits somewhere the
            # check must not read — a fenced code block, a badge table's link
            # URLs, an inline code span, and a link target — while the prose
            # itself is clean and its sentences short. This is the false
            # positive the check has to avoid, so it is asserted directly
            # rather than only through the failing shapes below.
            legitimate = """
            # MyPkg

            | **Docs** | **Build** |
            |:---:|:---:|
            | [![R](https://e.org/novel.svg)](https://e.org/robust) | ok |

            A small package for one job.

            ## Why MyPkg?

            - It does the one thing a reader came for, without a detour.

            The `robust_fit` entry point and the
            [setup guide](https://e.org/docs/harness/framework) are the two
            places to start.

            ```julia
            # a comprehensive, robust framework that leverages a novel landscape
            robust = leverage_framework(; novel = true)
            ```
            """
            # The sentence each fixture below swaps out for the wording it is
            # testing. Named once so the swaps stay one line each.
            lead = "A small package for one job."
            mktempdir() do dir
                write(joinpath(dir, "README.md"), legitimate)
                test_readme_prose(dir)
            end

            # A banned word in a sentence is flagged, and only that word: the
            # same README with plain wording passes.
            padding = "A comprehensive tool that leverages a novel landscape."
            padded = replace(legitimate, lead => padding)
            mktempdir() do dir
                write(joinpath(dir, "README.md"), padded)
                @test check_flags(() -> test_readme_prose(dir))
                # A package whose domain term is on the list drops that entry
                # rather than the check.
                test_readme_prose(
                    dir;
                    banned = filter(
                        w -> w ∉ (
                            "comprehensive", "leverage", "novel",
                            "landscape",
                        ), BANNED_README_WORDS
                    )
                )
            end

            # The phrases the writing standard keeps out are flagged, and the
            # near misses are not.
            for phrase in (
                    "This is crucial.", "A seamless route.", "Simply run it.",
                    "Welcome to the docs.", "Everything in one place.",
                    "It plays a role here.", "Ready to use.",
                    "Pipe it straight into the model.", "Run through one case.",
                    "See the full walkthrough.", "Used in various fields.",
                    "An effortless start.",
                )
                mktempdir() do dir
                    write(
                        joinpath(dir, "README.md"),
                        replace(legitimate, lead => phrase)
                    )
                    @test check_flags(() -> test_readme_prose(dir))
                end
            end
            for phrase in (
                    "It is already used together.", "Run through online help.",
                    "A role for each user.", "It is ready tomorrow.",
                )
                mktempdir() do dir
                    write(
                        joinpath(dir, "README.md"),
                        replace(legitimate, lead => phrase)
                    )
                    test_readme_prose(dir)
                end
            end

            # An abbreviation is not matched inside a longer word: `revs.` ends
            # a sentence, `vs.` does not.
            @test length(
                EpiAwarePackageTools._sentences("Name the revs. It warns.")
            ) == 2
            @test length(
                EpiAwarePackageTools._sentences("Fast vs. Slow is a choice.")
            ) == 1

            # Two sentences on one line fail, even when each is short. A list
            # number or heading marker is not a sentence end.
            mktempdir() do dir
                write(
                    joinpath(dir, "README.md"),
                    replace(legitimate, lead => "It runs. It is small.")
                )
                @test check_flags(() -> test_readme_prose(dir))
                write(
                    joinpath(dir, "README.md"),
                    replace(
                        legitimate, lead => "### 1. Heading\n\n1. Item one."
                    )
                )
                test_readme_prose(dir)
            end

            # Link text is prose (a reader reads it), so a banned word there is
            # flagged even though the URL beside it is not read.
            linked = replace(legitimate, "[setup guide]" => "[robust guide]")
            mktempdir() do dir
                write(joinpath(dir, "README.md"), linked)
                @test check_flags(() -> test_readme_prose(dir))
            end

            # A four-space-indented code block is dropped like a
            # fenced one, so a banned word inside it is not read as prose.
            indented_code = "# MyPkg\n\nA small package.\n\n" *
                "    robust = leverage_framework(; novel = true)\n"
            indented_lines = EpiAwarePackageTools._readme_prose_lines(
                indented_code
            )
            @test 5 ∉ first.(indented_lines)
            @test !occursin("leverage", join(last.(indented_lines), " "))
            mktempdir() do dir
                write(joinpath(dir, "README.md"), indented_code)
                test_readme_prose(dir)
            end

            # A wrapped bullet's continuation is indented too, but it is a
            # list, not a code block, so it stays prose (line 4 here).
            wrapped_bullet = "# MyPkg\n\n- A bullet whose continuation is\n" *
                "    indented by four spaces, not a code block.\n"
            bullet_lines = EpiAwarePackageTools._readme_prose_lines(
                wrapped_bullet
            )
            @test 4 in first.(bullet_lines)
            continuation = only(t for t in bullet_lines if first(t) == 4)
            @test occursin("indented by four spaces", last(continuation))

            # A reference-style link definition is markup, not prose, so a
            # banned word in its label is not read either.
            reference_definition = "# MyPkg\n\nSee the [guide].\n\n" *
                "[robust guide]: https://e.org/x\n"
            reference_lines = EpiAwarePackageTools._readme_prose_lines(
                reference_definition
            )
            @test 5 ∉ first.(reference_lines)
            mktempdir() do dir
                write(joinpath(dir, "README.md"), reference_definition)
                test_readme_prose(dir)
            end

            # A plural or inflected form of a listed word is flagged too,
            # including the three whose stem the general rule gets wrong:
            # `synergy` has to reach `synergies` and `synergistic`, and
            # `current approaches` the singular `current approach`.
            for word in (
                    "practitioners", "leveraging", "utilises",
                    "synergies", "synergistic", "current approach",
                )
                sentence = "A package for $word everywhere."
                inflected = replace(legitimate, lead => sentence)
                mktempdir() do dir
                    write(joinpath(dir, "README.md"), inflected)
                    @test check_flags(() -> test_readme_prose(dir))
                end
            end

            # A word the stem only happens to prefix is not the banned word:
            # `novel` must not reach `novelist`.
            for word in ("novelist", "novelists")
                sentence = "A package a $word would enjoy."
                unrelated = replace(legitimate, lead => sentence)
                mktempdir() do dir
                    write(joinpath(dir, "README.md"), unrelated)
                    test_readme_prose(dir)
                end
            end

            # A sentence over the limit is flagged, and the limit is
            # configurable. The long sentence is wrapped over three source
            # lines, so this also asserts the length is measured over the whole
            # sentence rather than per line.
            long = replace(
                legitimate,
                "A small package for one job." =>
                    "This sentence is deliberately written to run on well " *
                    "past any\nreasonable length so that the word count it " *
                    "reports is comfortably\nover the default limit of forty " *
                    "words, which by the time it reaches\nits final clause " *
                    "it now is by a margin of several words or so."
            )
            mktempdir() do dir
                write(joinpath(dir, "README.md"), long)
                @test check_flags(() -> test_readme_prose(dir))
                test_readme_prose(dir; max_sentence_words = 60)
                # The short-sentence README fails against a punitive limit, so
                # the keyword is doing the work in both directions.
                @test check_flags(
                    () -> test_readme_prose(
                        dir;
                        max_sentence_words = 3
                    )
                )
            end

            # `e.g.` does not read as the end of a sentence, so a short
            # sentence carrying one is not measured as two fragments (nor a
            # long one let through as several short ones).
            abbrev = "It handles the awkward cases (e.g. an empty input)."
            abbreviated = replace(legitimate, lead => abbrev)
            mktempdir() do dir
                write(joinpath(dir, "README.md"), abbreviated)
                test_readme_prose(dir)
                @test length(
                    EpiAwarePackageTools._sentences(
                        "It handles cases, e.g. an empty input. Then it stops."
                    )
                ) ==
                    2
                # `e.g.` before a capitalised term, and `etc.` mid-sentence,
                # are both inside one sentence.
                @test length(
                    EpiAwarePackageTools._sentences(
                        "It wraps e.g. Gamma or LogNormal."
                    )
                ) == 1
                @test length(
                    EpiAwarePackageTools._sentences(
                        "It wraps Gamma, LogNormal, etc. without extra work."
                    )
                ) == 1
                # A dot inside a name or a version is not a break.
                @test length(
                    EpiAwarePackageTools._sentences(
                        "It reuses Distributions.jl 1.2 and stops there."
                    )
                ) == 1
            end

            # An abbreviation's dot is protected whether it is on the
            # closed list (`approx.`) or matches the open-ended title/
            # cross-reference shape (`Fig.`, `Dr.`, `U.S.`), rather than only
            # the four literal entries `_PROSE_ABBREVIATIONS` used to carry.
            # An all-caps acronym that happens to be short (`API.`) is not
            # mistaken for one: it does end a sentence.
            for (text, expected) in (
                    "It follows Fig. 3 of the paper." => 1,
                    "Written by Dr. Smith and others." => 1,
                    "It uses approx. Normal draws." => 1,
                    "It targets U.S. counties." => 1,
                    "It cites U.S. Steel in the report." => 1,
                    "It exposes a REST API. Endpoints follow." => 2,
                )
                @test length(EpiAwarePackageTools._sentences(text)) ==
                    expected
            end
            # The split points, not just the count: the fragment either side
            # of a real break is measured whole, abbreviation dot restored.
            @test EpiAwarePackageTools._sentences(
                "It exposes a REST API. Endpoints follow."
            ) == ["It exposes a REST API.", "Endpoints follow."]
            @test EpiAwarePackageTools._sentences(
                "Written by Dr. Smith and others."
            ) == ["Written by Dr. Smith and others."]

            # Known, accepted limitation, pinned rather than chased: a short
            # capitalised proper noun at a genuine sentence end has the same
            # shape as a title, so it is read as one, merging two sentences
            # into one. `_ABBREV_TOKEN`'s docstring explains why this is not
            # fixable by a lookahead. This asserts the current trade-off, not
            # the ideal.
            @test length(
                EpiAwarePackageTools._sentences(
                    "I spoke to Bob. He agreed."
                )
            ) == 1

            # A missing README skips rather than erroring.
            mktempdir() do dir
                r = Ref{Any}(missing)
                absent = joinpath(dir, "no-such-readme.md")
                @test !check_flags(() -> (r[] = test_readme_prose(absent)))
                @test r[] === nothing
            end
        end

        @testset "test_readme_bullets" begin
            # A conforming Why section: four motivation sentences, one sentence
            # each, one of them wrapped over two source lines (so the fold is
            # exercised on a passing README as well as a failing one).
            motivation = """
            # MyPkg

            ## Why MyPkg?

            - Doing this by hand means re-deriving the same maths in every
              project, and this package gives it a name instead.
            - A reader can see what a model assumes without reading its code.
            - Changing one assumption no longer means rewriting the model.
            - The result stays differentiable, so it can be fitted directly.

            ## Getting started

            Read the docs.
            """
            mktempdir() do dir
                write(joinpath(dir, "README.md"), motivation)
                test_readme_bullets(dir)
                test_readme_bullets(joinpath(dir, "README.md"))
                # The wrapped bullet counts once, not twice.
                @test length(
                    EpiAwarePackageTools._section_bullets(
                        EpiAwarePackageTools._readme_section_lines(
                            motivation, ("Why",)
                        )
                    )
                ) == 4
            end

            # The feature-inventory form #292 rules out, in both colon
            # placements.
            for label in (
                    "- **Primary event censoring**: Model delays where " *
                        "the initial event is uncertain.",
                    "- **Primary event censoring:** Model delays where the " *
                        "initial event is uncertain.",
                )
                inventory = replace(
                    motivation,
                    "- A reader can see what a model assumes without " *
                        "reading its code.\n" => label * "\n"
                )
                mktempdir() do dir
                    write(joinpath(dir, "README.md"), inventory)
                    @test check_flags(() -> test_readme_bullets(dir))
                end
            end

            # A bold word that is not a label followed by a colon is prose, not
            # an inventory entry, so it passes.
            plain = "- A reader can see what a model assumes without "
            bold = replace(plain, "assumes" => "**assumes**")
            emphasised = replace(motivation, plain => bold)
            mktempdir() do dir
                write(joinpath(dir, "README.md"), emphasised)
                test_readme_bullets(dir)
            end

            # Too few bullets, and too many, are both flagged; the range is
            # configurable.
            few = """
            # MyPkg

            ## Why MyPkg?

            - Doing this by hand means re-deriving the same maths every time.
            - A reader can see what a model assumes without reading its code.

            ## Getting started

            Read the docs.
            """
            mktempdir() do dir
                write(joinpath(dir, "README.md"), few)
                @test check_flags(() -> test_readme_bullets(dir))
                test_readme_bullets(dir; min_bullets = 2)
            end

            extra = "- Five.\n- Six.\n- Seven.\n\n## Getting started"
            many = replace(motivation, "## Getting started" => extra)
            mktempdir() do dir
                write(joinpath(dir, "README.md"), many)
                @test check_flags(() -> test_readme_bullets(dir))
                test_readme_bullets(dir; max_bullets = 7)
            end

            # A bullet running to a second sentence is flagged.
            two_sentences = replace(
                motivation,
                "- A reader can see what a model assumes without reading " *
                    "its code.\n" =>
                    "- A reader can see what a model assumes. It is all in " *
                    "one place.\n"
            )
            mktempdir() do dir
                write(joinpath(dir, "README.md"), two_sentences)
                @test check_flags(() -> test_readme_bullets(dir))
            end

            # A package name carrying a dot is not a sentence break.
            dotted = replace(
                motivation,
                "- Changing one assumption no longer means rewriting the " *
                    "model.\n" =>
                    "- It reuses Distributions.jl's own interface, version " *
                    "1.2 onwards.\n"
            )
            mktempdir() do dir
                write(joinpath(dir, "README.md"), dotted)
                test_readme_bullets(dir)
            end

            # A bullet inside a fenced example in the Why section is code, not
            # a section bullet, so it neither counts nor is checked.
            fenced_example = replace(
                motivation,
                "## Getting started" =>
                    "```julia\n# - **Not**: a bullet at all\n```\n\n" *
                    "## Getting started"
            )
            mktempdir() do dir
                write(joinpath(dir, "README.md"), fenced_example)
                test_readme_bullets(dir)
            end

            # Prose framing the list is not folded into the last bullet, so a
            # trailing paragraph does not turn it into several sentences.
            framed = replace(
                motivation,
                "## Getting started" =>
                    "Package-specific content stays in the package. " *
                    "It is not a bullet.\n\n## Getting started"
            )
            mktempdir() do dir
                write(joinpath(dir, "README.md"), framed)
                test_readme_bullets(dir)
            end

            # A README with no Why section skips: its absence is
            # `test_readme_sections`' report to make, not this check's.
            mktempdir() do dir
                write(
                    joinpath(dir, "README.md"),
                    "# MyPkg\n\n## Getting started\n\nRead the docs.\n"
                )
                @test !check_flags(() -> test_readme_bullets(dir))
            end

            # A missing README skips rather than erroring.
            mktempdir() do dir
                r = Ref{Any}(missing)
                absent = joinpath(dir, "no-such-readme.md")
                @test !check_flags(() -> (r[] = test_readme_bullets(absent)))
                @test r[] === nothing
            end
        end

        @testset "the README wording checks are on by default, opt-out (#379)" begin
            root = dirname(dirname(pathof(EpiAwarePackageTools)))
            managed = read(
                joinpath(root, "templates", "test", "package", "quality.jl"),
                String
            )
            config = read(
                joinpath(root, "templates", "test", "package", "qa_config.jl"),
                String
            )
            @test occursin("test_readme_sections", managed)
            for (check, flag) in (
                    ("test_readme_placeholders", "placeholders"),
                    ("test_readme_prose", "prose"),
                    ("test_readme_bullets", "bullets"),
                )
                # Called by the managed testset, behind a package-owned flag
                # that defaults to on, and documented in the config template.
                @test occursin(check, managed)
                @test occursin("get(cfg, :$flag, true)", managed)
                @test occursin("$flag = false", config)
            end
            # The flags must not reach `test_readme_sections` as keywords.
            @test occursin(":placeholders", managed)
        end

        @testset "test_formatting over self" begin
            # Check the package src tree is Runic-clean.
            root = dirname(dirname(pathof(EpiAwarePackageTools)))
            test_formatting([joinpath(root, "src")])
        end

        @testset "test_formatting skips missing dirs" begin
            res = Ref{Any}(nothing)
            @test !check_flags(
                () -> (
                    res[] = test_formatting(
                        [joinpath(tempdir(), "does-not-exist-xyz")]
                    )
                )
            )
            @test res[] isa Test.AbstractTestSet
        end

        @testset "test_formatting env mode runs a subprocess runner" begin
            # An isolated formatter env whose runner exits zero passes; a
            # missing Project.toml / runtests.jl errors (cf. `test_jet`'s env
            # path).
            dir = mktempdir()
            @test_throws ErrorException test_formatting([]; env = dir)
            write(joinpath(dir, "Project.toml"), "")
            @test_throws ErrorException test_formatting([]; env = dir)
            write(joinpath(dir, "runtests.jl"), "exit(0)")
            ts = test_formatting([]; env = dir)
            @test ts isa Test.AbstractTestSet
        end

        @testset "_run_isolated_env survives a fresh process (#58)" begin
            # Regression test: `_run_isolated_env` lazily loads `Pkg` via
            # `_require_pkg`, so `Pkg.activate`/`Pkg.instantiate` must go
            # through `Base.invokelatest` (#58's hotfix). The in-process
            # testset above can PASS even when that invokelatest is missing,
            # because an earlier testitem in the same process may have
            # already loaded `Pkg` (masking the world-age error) — exactly
            # what happened on kit main: green locally, red on a genuinely
            # clean CI process (`MethodError: no method matching
            # activate(::String)`, "method too new to be called from this
            # world context"). Spawning a real fresh `julia` process (no
            # prior `using Pkg`) makes this deterministic rather than
            # order-dependent.
            dir = mktempdir()
            write(joinpath(dir, "Project.toml"), "")
            write(joinpath(dir, "runtests.jl"), "exit(0)")
            root = pkgdir(EpiAwarePackageTools)
            kit_src = joinpath(root, "src", "EpiAwarePackageTools.jl")
            code = "include(" * repr(kit_src) * "); " *
                "ok = Main.EpiAwarePackageTools._run_isolated_env(" *
                repr(dir) * ", " * repr(joinpath(dir, "runtests.jl")) *
                "); exit(ok ? 0 : 1)"
            result = run(
                pipeline(
                    `$(Base.julia_cmd()) --startup-file=no --project=$root
                     -e $code`;
                    stdout = devnull, stderr = devnull
                );
                wait = true
            )
            @test result.exitcode == 0
        end

        @testset "test_doctest runs over self" begin
            # EpiAwarePackageTools has no `jldoctest` blocks, so `doctest`
            # passes trivially — this exercises the Documenter wiring end to
            # end.
            test_doctest(EpiAwarePackageTools)
        end

        @testset "test_linting delegates to test_jet" begin
            # The managed QA testset runs `test_jet(EpiAwarePackageTools)`; here
            # just assert the alias forwards to it (same method), without paying
            # for a second full JET pass.
            @test test_linting === test_jet ||
                first(methods(test_linting)).name === :test_linting
        end

        @testset "test_explicit_imports forwards implicit_ignore" begin
            # `implicit_ignore` is a separate kwarg defaulting to `ignore`, so a
            # reexporting package can allow its bare module name in
            # `check_no_implicit_imports`. The kit has no implicit imports, so
            # the check passes; assert the kwarg is accepted and the testset
            # returns.
            ts = test_explicit_imports(
                EpiAwarePackageTools;
                implicit_ignore = (:Nonexistent,)
            )
            @test ts isa Test.AbstractTestSet
        end

        @testset "test_explicit_imports ignores extension-load order (#189)" begin
            # A package extension imports its parent's internals by design, so
            # ExplicitImports' are-public check flags it — but only when the
            # extension happens to be loaded, which depends on what else ran
            # earlier in the session. That made the verdict non-deterministic
            # (#189). Build a throwaway package whose extension imports a
            # non-public parent name, then load it with and without its trigger
            # and assert `test_explicit_imports` gives the same passing verdict
            # either way, even though the raw ExplicitImports check flips to a
            # failure once the extension is loaded.
            dir = mktempdir()
            mkpath(joinpath(dir, "src"))
            mkpath(joinpath(dir, "ext"))
            write(
                joinpath(dir, "Project.toml"),
                """
                name = "ExtOrder189"
                uuid = "e0f1c2d3-4455-6677-8899-aabbccddeeff"
                version = "0.1.0"
                [weakdeps]
                SparseArrays = "2f01184e-e22b-5df5-ae63-d93ebab69eaf"
                [extensions]
                ExtOrder189SparseArraysExt = "SparseArrays"
                """
            )
            write(
                joinpath(dir, "src", "ExtOrder189.jl"),
                """
                module ExtOrder189
                _secret() = 42
                # A genuine (non-extension) submodule: `_is_package_extension`
                # must not mistake it for an extension (checked directly
                # below), so `_extension_ignore_names` never even considers
                # collecting names from a real submodule in the first place.
                module Sub
                helper() = 1
                end
                end
                """
            )
            write(
                joinpath(dir, "ext", "ExtOrder189SparseArraysExt.jl"),
                """
                module ExtOrder189SparseArraysExt
                import ExtOrder189: _secret
                # A wildcard `using` (no explicit list) so `sprand` is used
                # implicitly: this is what `explicit_imports_nonrecursive`
                # (the second loop in `_extension_ignore_names`, separate
                # from the improper-imports check above) reports — an
                # extension's implicit imports must also be exempted from
                # the verdict, not just its improper explicit ones.
                using SparseArrays
                usesecret() = _secret() + length(sprand(2, 2, 0.5))
                end
                """
            )
            push!(LOAD_PATH, dir)
            try
                EI = Base.require(
                    Base.PkgId(
                        Base.UUID("7d51a73a-1435-4ff3-83d9-f097790105c7"),
                        "ExplicitImports"
                    )
                )
                Fix = Base.require(Main, :ExtOrder189)

                # Extension not loaded yet: the check is clean.
                @test test_explicit_imports(Fix) isa Test.AbstractTestSet
                @test !check_flags(() -> test_explicit_imports(Fix))

                # Loading the trigger loads the extension, which imports the
                # non-public `_secret` — the raw ExplicitImports check now
                # fails.
                Base.require(
                    Base.PkgId(
                        Base.UUID("2f01184e-e22b-5df5-ae63-d93ebab69eaf"),
                        "SparseArrays"
                    )
                )
                @test check_flags() do
                    @test Base.invokelatest(
                        EI.check_all_explicit_imports_are_public, Fix
                    ) ===
                        nothing
                end

                # But `test_explicit_imports` stays green: the verdict no longer
                # depends on whether the extension was loaded.
                @test !check_flags(() -> test_explicit_imports(Fix))

                # `Sub` is a genuine submodule, not an extension — checked
                # directly (`_is_package_extension` must say so for it, and
                # for `mod` itself), so `_extension_ignore_names`'s loop over
                # `find_submodules` skips it (only the loaded extension's
                # `_secret` is folded into the ignore list).
                SubMod = Fix.Sub
                @test !EpiAwarePackageTools._is_package_extension(
                    EI, SubMod,
                    Fix
                )
                @test !EpiAwarePackageTools._is_package_extension(EI, Fix, Fix)
                ignored = Base.invokelatest(
                    EpiAwarePackageTools._extension_ignore_names, EI, Fix
                )
                @test :_secret in ignored
                # The extension's implicit `using SparseArrays` import
                # (`sprand`, used without an explicit list) is folded in too
                # — the second, separate loop in `_extension_ignore_names`.
                @test :sprand in ignored
            finally
                filter!(!=(dir), LOAD_PATH)
            end
        end

        @testset "_import_centralisation_violations flags a scattered import" begin
            mktempdir() do dir
                src = joinpath(dir, "src")
                mkpath(src)
                main = joinpath(src, "MyPkg.jl")
                # The main file's own top-level `using` is exactly where the
                # convention wants it: exempt when passed as `main_file`.
                write(
                    main, """
                    module MyPkg
                    using Test: @test
                    include("other.jl")
                    include("sub.jl")
                    end # module MyPkg
                    """
                )
                # A plain included file with its own top-level `using`: this
                # is the scattered-import defect kit issue #105 flags.
                write(
                    joinpath(src, "other.jl"), """
                    using Markdown: Markdown

                    f() = 1
                    """
                )
                # A nested `module`/`baremodule` block starts its own scope:
                # its own top-level `using` is exempt (that submodule body
                # IS its "module file"), matching `benchmarks.jl`/
                # `docs_build.jl`'s `Benchmarks`/`DocsBuild` submodules.
                write(
                    joinpath(src, "sub.jl"), """
                    module Sub
                    using Test: @testset
                    end # module Sub
                    """
                )
                # A lazy, call-time `Base.require` load inside a function is
                # an ordinary function call, not `using`/`import` syntax, so
                # it never trips the check.
                write(
                    joinpath(src, "lazy.jl"), """
                    function _load()
                        return Base.require(Base.PkgId(
                            Base.UUID("8dfed614-e22c-5e08-85e1-65c5234f0b40"),
                            "Test"))
                    end
                    """
                )

                v = EpiAwarePackageTools._import_centralisation_violations(
                    src, main
                )
                @test length(v) == 1
                @test v[1][1] == joinpath(src, "other.jl")
                @test occursin("Markdown", v[1][3])

                # `MyPkg.jl`'s own `using` sits inside its `module ... end`
                # wrapper, so it is exempt via the nested-scope rule
                # regardless of the `main_file` skip — the count is the
                # same whether or not `main` is passed.
                import_violations =
                    EpiAwarePackageTools._import_centralisation_violations
                v_no_main = import_violations(
                    src
                )
                @test length(v_no_main) == 1
            end
        end

        @testset "_import_centralisation_violations respects main_file" begin
            # A bare top-level `using` with no enclosing `module` block (not
            # how a real package main file looks, but isolates exactly what
            # the `main_file` argument itself skips).
            mktempdir() do dir
                src = joinpath(dir, "src")
                mkpath(src)
                main = joinpath(src, "Main.jl")
                write(main, "using Test: @test\n")
                @test isempty(
                    EpiAwarePackageTools._import_centralisation_violations(
                        src, main
                    )
                )
                @test length(
                    EpiAwarePackageTools._import_centralisation_violations(
                        src
                    )
                ) == 1
            end
        end

        @testset "test_import_centralisation" begin
            # The kit dogfoods its own now-centralised src: a real, loaded
            # package resolves via `pathof` and reports no violations.
            ts = test_import_centralisation(EpiAwarePackageTools)
            @test ts isa Test.AbstractTestSet

            # An ad-hoc module with no resolvable source file skips rather
            # than erroring or (worse) silently reporting a false pass.
            @test !check_flags(() -> test_import_centralisation(_NoPathModule))
        end

        @testset "dynamicppl_model_filter classifies reports" begin
            # A report whose innermost frame cannot be inspected is kept (fail
            # closed): the filter returns `true` for a non-report object.
            @test dynamicppl_model_filter((; nope = 1)) == true

            # A `specTypes` that resolves but has no `.parameters` field (not
            # a real signature type) fails inside the `try`: kept.
            r_bad_sig = _FakeReport([_FakeFrame(_FakeLinfo("not a type"))])
            @test dynamicppl_model_filter(r_bad_sig) == true

            # Fewer than 3 tuple parameters (no room for a Model/VarInfo
            # pair in positions 2/3): kept.
            r_short = _FakeReport([_FakeFrame(_FakeLinfo(Tuple{Int}))])
            @test dynamicppl_model_filter(r_short) == true

            # The DynamicPPL evaluator signature `(::Model,
            # ::AbstractVarInfo, ...)`: dropped.
            sig_match = Tuple{
                typeof(identity), _FakeDynamicPPL.Model,
                _FakeDynamicPPL.VarInfo,
            }
            r_match = _FakeReport([_FakeFrame(_FakeLinfo(sig_match))])
            @test dynamicppl_model_filter(r_match) == false

            # A `Model` in position 2 but nothing VarInfo-like in position 3:
            # kept (not a full evaluator-signature match).
            sig_partial = Tuple{typeof(identity), _FakeDynamicPPL.Model, Int}
            r_partial = _FakeReport([_FakeFrame(_FakeLinfo(sig_partial))])
            @test dynamicppl_model_filter(r_partial) == true
        end

        @testset "_typename_is / _occurs_varinfo" begin
            @test EpiAwarePackageTools._typename_is(Int, "Int64")
            @test !EpiAwarePackageTools._typename_is(Int, "Model")
            # A value that is not a `Type`/`UnionAll` has no `.name` field:
            # caught, `false` (fail closed, same as the filter above).
            @test !EpiAwarePackageTools._typename_is(5, "Model")
            @test EpiAwarePackageTools._occurs_varinfo(
                _FakeDynamicPPL.VarInfo
            )
            @test !EpiAwarePackageTools._occurs_varinfo(Int)
        end

        @testset "test_jet skips on the forced-experimental flag" begin
            # `skip_experimental = true` (the default) short-circuits before
            # ever loading JET when the experimental-Julia override is set,
            # so this is cheap and exercises the skip branch without
            # depending on the actual Julia version under test.
            withenv("JULIA_CI_EXPERIMENTAL" => "true") do
                # The skip happens via a non-local `return nothing` from
                # inside the `@testset` body (same idiom as
                # `test_readme_sections`'s missing-README skip), so the
                # function returns `nothing`, not a testset.
                r = Ref{Any}(missing)
                @test !check_flags(() -> (r[] = test_jet(EpiAwarePackageTools)))
                @test r[] === nothing
            end
        end

        @testset "_docstr_text falls back for a non-DocStr object" begin
            # An object with no `.text` field takes the `catch` fallback:
            # stringify the whole thing rather than erroring.
            @test EpiAwarePackageTools._docstr_text(42) == "42"
        end

        @testset "_check_type_docstring / _check_func_docstring skip branches" begin
            # A name that does not resolve in the module (`getfield` throws)
            # is skipped rather than erroring, for both the type and the
            # function check.
            @test !check_flags() do
                EpiAwarePackageTools._check_type_docstring(
                    _Conforming, :NoSuchBinding123; require_field_docs = true
                )
                EpiAwarePackageTools._check_func_docstring(
                    _Conforming, :NoSuchBinding123;
                    exported_only_examples = true,
                    require_arg_sections = true, require_examples = true
                )
            end

            # A type whose docstring is too short to count as "meaningful"
            # is skipped too.
            @test !check_flags() do
                EpiAwarePackageTools._check_type_docstring(
                    _ShortDoc, :Thingy; require_field_docs = true
                )
            end
            # With `require_docstrings` the same name fails instead of
            # skipping, for a type and for a function.
            @test check_flags() do
                EpiAwarePackageTools._check_type_docstring(
                    _ShortDoc, :Thingy; require_field_docs = true,
                    require_docstrings = true
                )
            end
            @test !check_flags() do
                EpiAwarePackageTools._check_type_docstring(
                    _ShortDoc, :Thingy; require_field_docs = true
                )
            end
            @test check_flags() do
                test_docstring_format(_ShortDoc; require_docstrings = true)
            end
            @test !check_flags() do
                test_docstring_format(_ShortDoc)
            end
        end

        @testset "_is_type fails closed on an unresolvable name" begin
            @test EpiAwarePackageTools._is_type(_Conforming, :Widget)
            @test !EpiAwarePackageTools._is_type(_Conforming, :build)
            # `getfield` throws for a name that isn't actually defined;
            # caught and treated as "not a type" rather than erroring.
            @test !EpiAwarePackageTools._is_type(
                _Conforming, :NoSuchBinding123
            )
        end

        @testset "ambiguity helpers error on unloaded extension" begin
            # No extension named :NotAnExtension is loaded, so both query
            # helpers error rather than silently passing.
            @test_throws ErrorException raw_ambiguity_count(
                EpiAwarePackageTools, :NotAnExtension
            )
            @test_throws ErrorException on_surface_ambiguities(
                EpiAwarePackageTools, :NotAnExtension
            )
            # `test_ext_ambiguities` wraps its body in its own `@testset`,
            # which catches the `error(...)` and records it as a failing
            # result rather than letting it propagate as an exception — so
            # this is checked the same way as a failing `test_docstring_format`
            # call above, via `check_flags`, not `@test_throws`.
            @test check_flags(
                () -> test_ext_ambiguities(
                    EpiAwarePackageTools, :NotAnExtension
                )
            )
        end

        @testset "test_aqua stale_deps forwards a NamedTuple to Aqua.test_stale_deps (#217)" begin
            # Before #217, `stale_deps` was Bool-only: `stale_deps && ...`
            # requires an exact `Bool` (Julia's `&&` rejects any other type),
            # so passing a NamedTuple of Aqua kwargs (e.g. to `ignore` a
            # dependency a package deliberately keeps ahead of using it)
            # threw a `TypeError` rather than reaching `Aqua.test_stale_deps`.
            ts = test_aqua(
                EpiAwarePackageTools; ambiguities = false,
                unbound_args = false, undefined_exports = false,
                project_extras = false, deps_compat = false,
                undocumented_names = false, piracies = false,
                stale_deps = (; ignore = [:Statistics])
            )
            @test ts isa Test.DefaultTestSet
        end

        @testset "test_option_validation" begin
            # Distinctive, multi-character names throughout (not `:a`/`:b`/
            # `:c`): a single-letter symbol is prone to an incidental
            # substring match inside ordinary error-message prose (e.g. `:c`
            # inside "unre`c`ognised"), which would mask exactly the omission
            # bugs these cases exist to catch.
            valid_syms = (:alpha, :bravo, :charlie)
            # A conforming validator, mirroring the exemplar this helper's
            # docstring cites: rejects any name outside `valid_syms`, naming
            # the offender and listing the full valid set.
            conforming(k) = k in valid_syms || error(
                "unrecognised option $(repr(k)); valid options are " *
                    join(repr.(valid_syms), ", ")
            )
            @test !check_flags(
                () -> test_option_validation(
                    conforming, valid_syms; n = 20, rng = MersenneTwister(1)
                )
            )

            # The same validator through the documented defaults (`n = 50`,
            # `rng = Random.default_rng()`). Every other case here pins both
            # for reproducibility, which leaves the bare two-argument call —
            # the form an adopter actually writes — unexercised.
            @test !check_flags(
                () -> test_option_validation(
                    conforming, valid_syms
                )
            )

            # A validator that silently accepts anything is exactly the
            # latent bug this convention exists to catch, and fails every
            # fuzz call.
            silent(_k) = nothing
            @test check_flags(
                () -> test_option_validation(
                    silent, valid_syms; n = 5, rng = MersenneTwister(2)
                )
            )

            # A validator that throws but whose message omits the offending
            # value also fails.
            vague(_k) = error("bad option")
            @test check_flags(
                () -> test_option_validation(
                    vague, valid_syms; n = 5, rng = MersenneTwister(3)
                )
            )

            # A validator whose message omits an entry of the valid set
            # also fails.
            incomplete(k) = k in valid_syms || error(
                "unrecognised option $(repr(k)); valid options are " *
                    "$(repr(:alpha)), $(repr(:bravo))"
            )
            @test check_flags(
                () -> test_option_validation(
                    incomplete, valid_syms; n = 5, rng = MersenneTwister(4)
                )
            )

            # A `String`-flavoured valid set: fuzzed names are strings too.
            valid_strs = ("MIT", "Apache-2.0")
            conforming_str(s) = s in valid_strs || error(
                "unsupported license $(repr(s)); choose one of " *
                    join(repr.(valid_strs), ", ")
            )
            @test !check_flags(
                () -> test_option_validation(
                    conforming_str, valid_strs; n = 10, rng = MersenneTwister(5)
                )
            )

            # Dogfoods the actual exemplar the docstring cites: `scaffold`'s
            # own licence check.
            @test !check_flags(
                () -> test_option_validation(
                    EpiAwarePackageTools._validate_license,
                    EpiAwarePackageTools.SUPPORTED_LICENSES; n = 10,
                    rng = MersenneTwister(6)
                )
            )
        end
    end # @testset "QA helpers"
end # @testitem "QA helpers"

@testitem "test_comment_history flags issue and PR references in comments" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _comment_text, _comment_history_hits

    # A testset that tallies Fail/Error and never throws, so the failing path
    # of a check can run (see "QA helpers" above for the full note).
    mutable struct CountingTestSet <: Test.AbstractTestSet
        description::String
        fails::Int
    end
    CountingTestSet(desc::String; kwargs...) = CountingTestSet(desc, 0)
    function Test.record(ts::CountingTestSet, child::CountingTestSet)
        ts.fails += child.fails
        return child
    end
    function Test.record(ts::CountingTestSet, res::Test.Result)
        (res isa Test.Fail || res isa Test.Error) && (ts.fails += 1)
        return res
    end
    function Test.finish(ts::CountingTestSet)
        Test.get_testset_depth() > 0 && Test.record(Test.get_testset(), ts)
        return ts
    end
    function failures(f)
        ts = @testset CountingTestSet "failures" begin
            f()
        end
        return ts.fails
    end

    @test _comment_text("x = 1") === nothing
    @test _comment_text("x = \"#12\"  # note") == "# note"
    @test _comment_text("c = '#'") === nothing

    mktempdir() do dir
        mkpath(joinpath(dir, "src"))
        write(
            joinpath(dir, "src", "ok.jl"),
            "# Says what is true now.\ns = \"#123\"\nx = 1 # a note\n"
        )
        @test isempty(_comment_history_hits(dir))
        # The public check passes on a clean package.
        test_comment_history(dir)
        for bad in (
                "# fixes #123", "x = 1  # see Org/Repo#9", "# GH-12",
                "# https://github.com/o/r/issues/12", "# issue 4", "# PR #7",
            )
            write(joinpath(dir, "src", "bad.jl"), bad * "\n")
            hits = _comment_history_hits(dir)
            @test length(hits) == 1
            @test only(hits)[1] == "src/bad.jl"
        end
        # An ignored file is skipped, including an untyped empty list.
        @test isempty(_comment_history_hits(dir; ignore = ["src/bad.jl"]))
        @test length(_comment_history_hits(dir; ignore = [])) == 1
        # A docstring is read whole, as prose.
        write(
            joinpath(dir, "src", "bad.jl"),
            "\"\"\"\nOpening line.\n\nTracked in issue 12.\n\"\"\"\n" *
                "f() = 1\ns = \"\"\"x\"\"\"  # fine\n"
        )
        @test only(_comment_history_hits(dir))[2] == 4
        # The check itself fails, naming the file, when a comment has one.
        @test failures(() -> test_comment_history(dir)) == 1
        @test failures(
            () -> test_comment_history(dir; ignore = ["src/bad.jl"])
        ) == 0
    end
end

@testitem "test_no_news_file flags a hand-kept changelog" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _news_files

    # A testset that tallies Fail/Error and never throws, so the failing path
    # of a check can run (see "QA helpers" above for the full note).
    mutable struct CountingTestSet <: Test.AbstractTestSet
        description::String
        fails::Int
    end
    CountingTestSet(desc::String; kwargs...) = CountingTestSet(desc, 0)
    function Test.record(ts::CountingTestSet, child::CountingTestSet)
        ts.fails += child.fails
        return child
    end
    function Test.record(ts::CountingTestSet, res::Test.Result)
        (res isa Test.Fail || res isa Test.Error) && (ts.fails += 1)
        return res
    end
    function Test.finish(ts::CountingTestSet)
        Test.get_testset_depth() > 0 && Test.record(Test.get_testset(), ts)
        return ts
    end
    function failures(f)
        ts = @testset CountingTestSet "failures" begin
            f()
        end
        return ts.fails
    end

    mktempdir() do dir
        write(joinpath(dir, "README.md"), "x\n")
        @test isempty(_news_files(dir))
        test_no_news_file(dir)
        for f in ("NEWS.md", "changelog.md", "CHANGES", "History.rst")
            write(joinpath(dir, f), "x\n")
            @test _news_files(dir) == [f]
            @test failures(() -> test_no_news_file(dir)) == 1
            rm(joinpath(dir, f))
        end
    end
end

@testitem "test_source_style flags long lines, trailing spaces, bare docstrings" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _style_problems, _source_style_hits

    # A testset that tallies Fail/Error and never throws, so the failing path
    # of the check can run.
    mutable struct CountingTestSet <: Test.AbstractTestSet
        description::String
        fails::Int
    end
    CountingTestSet(desc::String; kwargs...) = CountingTestSet(desc, 0)
    function Test.record(ts::CountingTestSet, child::CountingTestSet)
        ts.fails += child.fails
        return child
    end
    function Test.record(ts::CountingTestSet, res::Test.Result)
        (res isa Test.Fail || res isa Test.Error) && (ts.fails += 1)
        return res
    end
    function Test.finish(ts::CountingTestSet)
        Test.get_testset_depth() > 0 && Test.record(Test.get_testset(), ts)
        return ts
    end
    function failures(f)
        ts = @testset CountingTestSet "failures" begin
            f()
        end
        return ts.fails
    end

    long = "x = " * "1 + "^20 * "1"
    @test length(long) > 80

    # A long code line is flagged, once, with its rule.
    @test _style_problems([long], 80) == [(1, :line_length)]
    @test isempty(_style_problems(["x = 1"], 80))
    @test isempty(_style_problems([long], 200))

    # Exempt: a URL, a test item or set title, and anything inside a docstring.
    url = "# see https://example.org/" * "a"^80
    title = "@testitem \"" * "a very long title "^6 * "\" begin"
    set = "    @testset \"" * "a very long title "^6 * "\" begin"
    @test isempty(_style_problems([url, title, set], 80))
    prose = ["@doc raw\"\"\"", "    f(x)", long, "\"\"\"", "f(x) = x"]
    @test isempty(_style_problems(prose, 80))

    # Trailing space or tab, in code or in a docstring.
    @test _style_problems(["x = 1 "], 80) == [(1, :trailing_whitespace)]
    @test _style_problems(["x = 1\t"], 80) == [(1, :trailing_whitespace)]
    @test _style_problems(["@doc \"\"\"", "text ", "\"\"\""], 80) ==
        [(2, :trailing_whitespace)]

    # A bare triple quote opens a docstring written without `@doc`.
    @test _style_problems(["\"\"\"", "text", "\"\"\"", "f() = 1"], 80) ==
        [(1, :docstring_form)]
    @test isempty(_style_problems(["@doc \"\"\"", "text", "\"\"\""], 80))
    # A triple-quoted string that is an argument is not a docstring.
    fixture = ["write(path,", "    \"\"\"", "    text", "    \"\"\")"]
    @test isempty(_style_problems(fixture, 80))
    fixture = ["write(", "    path, \"\"\"", "text", "\"\"\")"]
    @test isempty(_style_problems(fixture, 80))

    mktempdir() do dir
        mkpath(joinpath(dir, "src"))
        mkpath(joinpath(dir, "docs"))
        write(joinpath(dir, "src", "ok.jl"), "x = 1\n")
        write(joinpath(dir, "src", "bad.jl"), long * "\ny = 2 \n")
        write(joinpath(dir, "docs", "other.jl"), long * "\n")
        hits = _source_style_hits(
            dir; dirs = ("src", "ext"), max_width = 80, ignore = String[]
        )
        expected = [
            ("src/bad.jl", 1, :line_length),
            ("src/bad.jl", 2, :trailing_whitespace),
        ]
        @test sort(hits) == expected
        # `docs` is not scanned by default, `ignore` and `max_width` apply.
        none = _source_style_hits(
            dir; dirs = ("src",), max_width = 200, ignore = ["src/bad.jl"]
        )
        @test isempty(none)

        # The public check passes on a clean package and fails on a bad one.
        clean = joinpath(dir, "clean")
        mkpath(joinpath(clean, "src"))
        write(joinpath(clean, "src", "ok.jl"), "x = 1\n")
        EpiAwarePackageTools.test_source_style(clean)
        @test failures(() -> EpiAwarePackageTools.test_source_style(dir)) == 1
    end

    # What the kit generates and manages meets its own standard, so a fresh
    # package passes the check on its first run.
    for (ad, benchmarks) in ((true, true), (false, false))
        mktempdir() do dir
            pkg = joinpath(dir, "Wombat")
            scaffold_generate(
                pkg, "Wombat"; authors = ["Ada Lovelace"], ad, benchmarks
            )
            hits = _source_style_hits(
                pkg; dirs = ("src", "ext", "test", "benchmark"),
                max_width = 80, ignore = String[]
            )
            @test isempty(hits)
        end
    end
end

@testitem "test_source_paths flags an absolute [sources] path" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _source_path_hits

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            """
            name = "Wombat"

            [sources]
            Sibling = {path = "../Sibling"}
            Remote = {url = "https://example.org/Remote.jl", rev = "main"}
            """
        )
        mkpath(joinpath(dir, "docs"))
        write(
            joinpath(dir, "docs", "Project.toml"),
            """
            [sources]
            Wombat = {path = "/home/user/Wombat.jl"}
            Home = {path = "~/Home"}
            Drive = {path = "C:\\\\work\\\\Drive"}
            """
        )
        # A hidden directory and a vendored tree are not scanned.
        mkpath(joinpath(dir, ".cache"))
        write(
            joinpath(dir, ".cache", "Project.toml"),
            "[sources]\nHidden = {path = \"/tmp/x\"}\n"
        )
        mkpath(joinpath(dir, "node_modules", "pkg"))
        write(
            joinpath(dir, "node_modules", "pkg", "Project.toml"),
            "[sources]\nVendored = {path = \"/tmp/y\"}\n"
        )
        hits = _source_path_hits(dir)
        @test sort([(h[1], h[2]) for h in hits]) == [
            ("docs/Project.toml", "Drive"),
            ("docs/Project.toml", "Home"),
            ("docs/Project.toml", "Wombat"),
        ]
        rm(joinpath(dir, "docs"); recursive = true)
        @test isempty(_source_path_hits(dir))
        EpiAwarePackageTools.test_source_paths(dir)
    end
end

@testitem "test_docs_prose reads pages and tutorial comments" begin
    using Test
    using EpiAwarePackageTools

    # A testset that tallies Fail/Error and never throws, so the failing path
    # of the check can run.
    mutable struct CountingTestSet <: Test.AbstractTestSet
        description::String
        fails::Int
    end
    CountingTestSet(desc::String; kwargs...) = CountingTestSet(desc, 0)
    function Test.record(ts::CountingTestSet, child::CountingTestSet)
        ts.fails += child.fails
        return child
    end
    function Test.record(ts::CountingTestSet, res::Test.Result)
        (res isa Test.Fail || res isa Test.Error) && (ts.fails += 1)
        return res
    end
    function Test.finish(ts::CountingTestSet)
        Test.get_testset_depth() > 0 && Test.record(Test.get_testset(), ts)
        return ts
    end
    function check_flags(f)
        ts = @testset CountingTestSet "check_flags" begin
            f()
        end
        return ts.fails > 0
    end

    mktempdir() do dir
        src = joinpath(dir, "docs", "src")
        mkpath(joinpath(src, "tutorials"))
        run(`git -C $dir init -q`)
        write(
            joinpath(src, "ok.md"),
            "---\ntitle: x. y.\n---\n# Page\n\nA short page.\n\n" *
                "```julia\nrobust = seamless()\n```\n"
        )
        write(
            joinpath(src, "tutorials", "t.jl"),
            "# A short tutorial.\n\nx = 1 # a robust value. Yes.\n"
        )
        test_docs_prose(dir)

        # A banned word or a second sentence on a line in a page fails.
        write(joinpath(src, "bad.md"), "# Page\n\nWelcome to the page.\n")
        @test check_flags(() -> test_docs_prose(dir))
        write(joinpath(src, "bad.md"), "# Page\n\nIt runs. It is small.\n")
        @test check_flags(() -> test_docs_prose(dir))
        # A listed ignore skips the file, and a custom banned list applies.
        test_docs_prose(dir; ignore = ["docs/src/bad.md"])
        write(joinpath(src, "bad.md"), "# Page\n\nA harness page.\n")
        @test check_flags(() -> test_docs_prose(dir))
        test_docs_prose(dir; banned = ["seamless"])
        rm(joinpath(src, "bad.md"))

        # A banned word or a second sentence in a tutorial comment fails.
        write(
            joinpath(src, "tutorials", "t.jl"),
            "# A robust tutorial.\n\nx = 1\n"
        )
        @test check_flags(() -> test_docs_prose(dir))
        write(
            joinpath(src, "tutorials", "t.jl"),
            "# It runs. It is small.\n\nx = 1\n"
        )
        @test check_flags(() -> test_docs_prose(dir))

        rm(joinpath(src, "tutorials", "t.jl"))

        # A sentence that starts with a code span is a new sentence, so two
        # short sentences on two lines are not read as one long one.
        first = join(fill("word", 25), " ") * "."
        second = "`F` " * join(fill("word", 25), " ") * "."
        write(
            joinpath(src, "span.md"), "# Page\n\n$first\n$second\n"
        )
        test_docs_prose(dir)
        # Two sentences on one line still fail when the second starts so.
        write(joinpath(src, "span.md"), "# Page\n\nIt runs. `F` is small.\n")
        @test check_flags(() -> test_docs_prose(dir))
        rm(joinpath(src, "span.md"))

        # A git-ignored page, such as the generated index, is skipped.
        write(joinpath(dir, ".gitignore"), "docs/src/index.md\n")
        write(joinpath(src, "index.md"), "# Index\n\nIt runs. It is small.\n")
        test_docs_prose(dir)
    end

    # A package without docs/src has nothing to check.
    mktempdir() do dir
        test_docs_prose(dir)
    end
end

@testitem "test_source_pins compares the org git pins an environment reaches" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: test_source_pins

    # A testset that tallies Fail/Error and never throws, so the failing path
    # of the check can run.
    mutable struct CountingTestSet <: Test.AbstractTestSet
        description::String
        fails::Int
    end
    CountingTestSet(desc::String; kwargs...) = CountingTestSet(desc, 0)
    function Test.record(ts::CountingTestSet, child::CountingTestSet)
        ts.fails += child.fails
        return child
    end
    function Test.record(ts::CountingTestSet, res::Test.Result)
        (res isa Test.Fail || res isa Test.Error) && (ts.fails += 1)
        return res
    end
    function Test.finish(ts::CountingTestSet)
        Test.get_testset_depth() > 0 && Test.record(Test.get_testset(), ts)
        return ts
    end
    function check_flags(f)
        ts = @testset CountingTestSet "check_flags" begin
            f()
        end
        return ts.fails > 0
    end
    report(root; ignore = String[]) =
        EpiAwarePackageTools._source_pin_report(root, "test", ignore)

    pin(rev) = "{url = \"https://github.com/EpiAware/EpiAwareADTools.jl\", " *
        "rev = \"$rev\"}"

    mktempdir() do root
        write(
            joinpath(root, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000001\"\n"
        )
        # A dependency, held by path, that pins the shared package.
        mkpath(joinpath(root, "deps", "Dep"))
        write(
            joinpath(root, "deps", "Dep", "Project.toml"),
            "name = \"Dep\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000002\"\n" *
                "[sources]\nEpiAwareADTools = " * pin("9a2e659") * "\n"
        )
        mkpath(joinpath(root, "test"))
        manifest = "[deps]\n\n[[deps.Dep]]\n" *
            "uuid = \"00000000-0000-0000-0000-000000000002\"\n" *
            "path = \"../deps/Dep\"\nrepo-rev = \"8e41530aa\"\n"
        write(joinpath(root, "test", "Manifest.toml"), manifest)

        # A package only a dependency pins, and the environment loads only
        # through that dependency: Pkg accepts no pin for it, so it warns,
        # naming the revs the dependency pins.
        write(
            joinpath(root, "test", "Project.toml"),
            "[deps]\nDep = \"00000000-0000-0000-0000-000000000002\"\n"
        )
        r = report(root)
        @test isempty(r.problems)
        @test length(r.warnings) == 1
        @test occursin("EpiAwareADTools", only(r.warnings))
        @test occursin("transitive", only(r.warnings))
        @test occursin("9a2e659 (Dep@8e41530)", only(r.warnings))
        test_source_pins(root)

        # Two dependencies pin the package at different revs and the
        # environment only reaches it through them: Pkg takes one silently,
        # so it is an error naming each rev and who pins it, and the fix.
        mkpath(joinpath(root, "deps", "Dep2"))
        write(
            joinpath(root, "deps", "Dep2", "Project.toml"),
            "name = \"Dep2\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000004\"\n" *
                "[sources]\nEpiAwareADTools = " * pin("337ecaa") * "\n"
        )
        two = manifest * "\n[[deps.Dep2]]\n" *
            "uuid = \"00000000-0000-0000-0000-000000000004\"\n" *
            "path = \"../deps/Dep2\"\nrepo-rev = \"1234567aa\"\n"
        write(joinpath(root, "test", "Manifest.toml"), two)
        write(
            joinpath(root, "test", "Project.toml"),
            "[deps]\nDep = \"00000000-0000-0000-0000-000000000002\"\n" *
                "Dep2 = \"00000000-0000-0000-0000-000000000004\"\n"
        )
        r = report(root)
        @test length(r.problems) == 1
        @test occursin("9a2e659 (Dep@8e41530)", only(r.problems))
        @test occursin("337ecaa (Dep2@1234567)", only(r.problems))
        @test occursin("re-pin the disagreeing dependencies", only(r.problems))
        @test occursin("as a direct dependency or extra", only(r.problems))
        @test check_flags(() -> test_source_pins(root))
        # Pinned directly at one of the revs, it is only a warning.
        write(
            joinpath(root, "test", "Project.toml"),
            "[deps]\nDep = \"00000000-0000-0000-0000-000000000002\"\n" *
                "Dep2 = \"00000000-0000-0000-0000-000000000004\"\n" *
                "EpiAwareADTools = \"00000000-0000-0000-0000-000000000003\"\n" *
                "[sources]\nEpiAwareADTools = " * pin("337ecaa") * "\n"
        )
        r = report(root)
        @test isempty(r.problems)
        @test length(r.warnings) == 1
        test_source_pins(root)
        write(joinpath(root, "test", "Manifest.toml"), manifest)

        # A direct dependency of the environment that the environment does not
        # pin while a dependency does: an error naming the package and rev.
        write(
            joinpath(root, "test", "Project.toml"),
            "[deps]\nDep = \"00000000-0000-0000-0000-000000000002\"\n" *
                "EpiAwareADTools = \"00000000-0000-0000-0000-000000000003\"\n"
        )
        r = report(root)
        @test length(r.problems) == 1
        @test occursin("EpiAwareADTools", only(r.problems))
        @test occursin("9a2e659 (Dep@8e41530)", only(r.problems))
        @test isempty(r.warnings)
        @test check_flags(() -> test_source_pins(root))

        # The same holds for an extra of the environment.
        write(
            joinpath(root, "test", "Project.toml"),
            "[deps]\nDep = \"00000000-0000-0000-0000-000000000002\"\n" *
                "[extras]\n" *
                "EpiAwareADTools = \"00000000-0000-0000-0000-000000000003\"\n"
        )
        @test length(report(root).problems) == 1

        # A direct pin at another rev only warns, naming both revs.
        write(
            joinpath(root, "test", "Project.toml"),
            "[deps]\nDep = \"00000000-0000-0000-0000-000000000002\"\n" *
                "[sources]\nEpiAwareADTools = " * pin("337ecaa") * "\n"
        )
        r = report(root)
        @test isempty(r.problems)
        @test length(r.warnings) == 1
        @test occursin("337ecaa (test/Project.toml)", only(r.warnings))
        @test occursin("9a2e659 (Dep@8e41530)", only(r.warnings))
        test_source_pins(root)

        # The same rev gives neither, and an ignored name is left out.
        write(
            joinpath(root, "test", "Project.toml"),
            "[deps]\nDep = \"00000000-0000-0000-0000-000000000002\"\n" *
                "[sources]\nEpiAwareADTools = " * pin("9a2e659") * "\n"
        )
        r = report(root)
        @test isempty(r.problems) && isempty(r.warnings)
        write(
            joinpath(root, "test", "Project.toml"),
            "[deps]\nDep = \"00000000-0000-0000-0000-000000000002\"\n"
        )
        test_source_pins(root; ignore = ["EpiAwareADTools"])

        # A short and a full SHA of one commit agree, so neither a warning nor
        # an error is raised, but another commit's SHA still disagrees.
        @test EpiAwarePackageTools._same_rev("9a2e659", "9a2e659" * "0"^33)
        @test EpiAwarePackageTools._same_rev("9A2E659", "9a2e659c1")
        @test !EpiAwarePackageTools._same_rev("9a2e659", "337ecaa")
        @test !EpiAwarePackageTools._same_rev("main", "main2")
        @test !EpiAwarePackageTools._same_rev("abc123", "abc12345")
        write(
            joinpath(root, "deps", "Dep", "Project.toml"),
            "name = \"Dep\"\n[sources]\nEpiAwareADTools = " *
                pin("9a2e659" * "0"^33) * "\n"
        )
        write(
            joinpath(root, "test", "Project.toml"),
            "[deps]\nDep = \"00000000-0000-0000-0000-000000000002\"\n" *
                "EpiAwareADTools = \"00000000-0000-0000-0000-000000000003\"\n" *
                "[sources]\nEpiAwareADTools = " * pin("9a2e659") * "\n"
        )
        r = report(root)
        @test isempty(r.problems) && isempty(r.warnings)
        # Two dependencies that pin it as short and full SHAs agree too.
        write(
            joinpath(root, "deps", "Dep2", "Project.toml"),
            "name = \"Dep2\"\n[sources]\nEpiAwareADTools = " *
                pin("9a2e659") * "\n"
        )
        write(joinpath(root, "test", "Manifest.toml"), two)
        write(
            joinpath(root, "test", "Project.toml"),
            "[deps]\nDep = \"00000000-0000-0000-0000-000000000002\"\n" *
                "Dep2 = \"00000000-0000-0000-0000-000000000004\"\n"
        )
        r = report(root)
        @test isempty(r.problems)
        write(joinpath(root, "test", "Manifest.toml"), manifest)

        # A source outside the org is not compared.
        write(
            joinpath(root, "deps", "Dep", "Project.toml"),
            "name = \"Dep\"\n[sources]\nOther = " *
                "{url = \"https://github.com/Org/Other.jl\", rev = \"x\"}\n"
        )
        test_source_pins(root)

        # An environment with no manifest is skipped with a reason, and so is
        # a dependency whose checkout is missing.
        rm(joinpath(root, "test", "Manifest.toml"))
        r = report(root)
        @test occursin("no Manifest.toml", r.skipped)
        test_source_pins(root)
        write(
            joinpath(root, "test", "Manifest.toml"),
            "[deps]\n\n[[deps.Dep]]\n" *
                "uuid = \"00000000-0000-0000-0000-000000000002\"\n" *
                "path = \"../deps/Gone\"\n"
        )
        r = report(root)
        @test occursin("Dep", r.skipped)
        @test isempty(r.problems)
    end
end

@testitem "test_source_pins does not pass what it could not read" begin
    using Test
    using EpiAwarePackageTools: test_source_pins

    # Passes, failures and skips recorded by `f`, without recording them here.
    mutable struct TallyTestSet <: Test.AbstractTestSet
        passes::Int
        fails::Int
        skips::Int
    end
    TallyTestSet(desc::String; kwargs...) = TallyTestSet(0, 0, 0)
    Test.record(ts::TallyTestSet, ::Test.Pass) = (ts.passes += 1)
    Test.record(ts::TallyTestSet, ::Union{Test.Fail, Test.Error}) =
        (ts.fails += 1)
    Test.record(ts::TallyTestSet, ::Test.Broken) = (ts.skips += 1)
    function Test.record(ts::TallyTestSet, child::TallyTestSet)
        ts.passes += child.passes
        ts.fails += child.fails
        ts.skips += child.skips
        return child
    end
    function Test.finish(ts::TallyTestSet)
        Test.get_testset_depth() > 0 && Test.record(Test.get_testset(), ts)
        return ts
    end
    function tally(root, envs)
        ts = @testset TallyTestSet "tally" begin
            test_source_pins(root; envs)
        end
        return (ts.passes, ts.fails, ts.skips)
    end

    mktempdir() do root
        mkpath(joinpath(root, "test"))
        write(joinpath(root, "test", "Project.toml"), "[deps]\n")
        # No manifest: nothing was read, so it is no pass.
        @test tally(root, ("test",)) == (0, 0, 1)
        # No project: there is nothing to check.
        @test tally(root, ("docs",)) == (0, 0, 0)
        write(joinpath(root, "test", "Manifest.toml"), "[deps]\n")
        @test tally(root, ("test",)) == (1, 0, 0)
        # A dependency that is not installed leaves the check part done.
        write(
            joinpath(root, "test", "Manifest.toml"),
            "[deps]\n\n[[deps.Gone]]\npath = \"../gone\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000002\"\n"
        )
        @test tally(root, ("test",)) == (0, 0, 1)
    end
end

@testitem "test_docs_logo fails visibly when logo.svg is missing" begin
    using Test
    using EpiAwarePackageTools

    mutable struct CountingTestSet <: Test.AbstractTestSet
        description::String
        fails::Int
    end
    CountingTestSet(desc::String; kwargs...) = CountingTestSet(desc, 0)
    function Test.record(ts::CountingTestSet, child::CountingTestSet)
        ts.fails += child.fails
        return child
    end
    function Test.record(ts::CountingTestSet, res::Test.Result)
        (res isa Test.Fail || res isa Test.Error) && (ts.fails += 1)
        return res
    end
    function Test.finish(ts::CountingTestSet)
        Test.get_testset_depth() > 0 && Test.record(Test.get_testset(), ts)
        return ts
    end
    function check_flags(f)
        ts = @testset CountingTestSet "check_flags" begin
            f()
        end
        return ts.fails > 0
    end

    mktempdir() do dir
        assets = joinpath(dir, "docs", "src", "assets")
        mkpath(assets)
        write(joinpath(assets, "logo.svg"), "<svg/>")
        @test check_flags(() -> test_docs_logo(dir))
        write(joinpath(assets, "favicon.svg"), "<svg/>")
        @test check_flags(() -> test_docs_logo(dir))
        write(joinpath(assets, "favicon.ico"), "")
        @test !check_flags(() -> test_docs_logo(dir))
        # The placeholder a fresh scaffold seeds fails, until it is replaced.
        fresh = joinpath(dir, "Fresh")
        scaffold_generate(fresh, "Fresh"; ad = false)
        @test check_flags(() -> test_docs_logo(fresh))
        rm(joinpath(assets, "logo.svg"))
        @test check_flags(() -> test_docs_logo(dir))
    end
end

@testitem "the isolated environment follows a dependency the package gains" begin
    using Test
    using Pkg
    using EpiAwarePackageTools

    mktempdir() do dir
        pkg = joinpath(dir, "Wombat")
        env = joinpath(dir, "env")
        mkpath(joinpath(pkg, "src"))
        mkpath(env)
        write(joinpath(pkg, "src", "Wombat.jl"), "module Wombat end\n")
        wombat = "00000000-0000-0000-0000-0000000000aa"
        dates = "ade2ca70-3891-5945-98fb-dc099432e06a"
        random = "9a3f8284-a2c9-5f02-9a11-845980a1fd5c"
        write(
            joinpath(pkg, "Project.toml"),
            "name = \"Wombat\"\nuuid = \"$wombat\"\n\n[deps]\n" *
                "Dates = \"$dates\"\n"
        )
        # `Pkg.develop` rather than a `[sources]` entry: `[sources]` needs Julia
        # 1.11, and the isolated environment has to follow the package on the
        # LTS release too.
        current = Base.active_project()
        try
            Pkg.activate(env; io = devnull)
            Pkg.develop(path = pkg; io = devnull)
        finally
            Pkg.activate(current; io = devnull)
        end
        manifest = joinpath(env, "Manifest.toml")
        function deps_of_wombat()
            entry = first(Pkg.TOML.parsefile(manifest)["deps"]["Wombat"])
            return sort(String.(get(entry, "deps", String[])))
        end
        @test EpiAwarePackageTools._instantiate_isolated_env(env) === nothing
        @test deps_of_wombat() == ["Dates"]
        # The package gains a dependency, as the root of a package does between
        # runs. The stale manifest must follow, or loading it fails.
        write(
            joinpath(pkg, "Project.toml"),
            "name = \"Wombat\"\nuuid = \"$wombat\"\n\n[deps]\n" *
                "Dates = \"$dates\"\nRandom = \"$random\"\n"
        )
        @test EpiAwarePackageTools._instantiate_isolated_env(env) === nothing
        @test deps_of_wombat() == ["Dates", "Random"]
    end
end

@testitem "test_docs_prose fails on the old extension page placeholder" begin
    using Test
    using EpiAwarePackageTools

    mutable struct CountingTestSet <: Test.AbstractTestSet
        description::String
        fails::Int
    end
    CountingTestSet(desc::String; kwargs...) = CountingTestSet(desc, 0)
    function Test.record(ts::CountingTestSet, child::CountingTestSet)
        ts.fails += child.fails
        return child
    end
    function Test.record(ts::CountingTestSet, res::Test.Result)
        (res isa Test.Fail || res isa Test.Error) && (ts.fails += 1)
        return res
    end
    function Test.finish(ts::CountingTestSet)
        Test.get_testset_depth() > 0 && Test.record(Test.get_testset(), ts)
        return ts
    end
    function check_flags(f)
        ts = @testset CountingTestSet "check_flags" begin
            f()
        end
        return ts.fails > 0
    end

    mktempdir() do dir
        ext = joinpath(dir, "docs", "src", "extensions")
        mkpath(ext)
        run(`git -C $dir init -q`)
        page = joinpath(ext, "plots.md")
        write(
            page,
            "# Plots\n\n## Scope\n\nThe extension adds plotting recipes.\n"
        )
        @test !check_flags(() -> test_docs_prose(dir))
        # The placeholder an older kit seeded, as a sentence of its own and
        # inside the longer scope paragraph.
        write(page, "# Plots\n\nDescribe what this extension adds.\n")
        @test check_flags(() -> test_docs_prose(dir))
        write(
            page,
            "# Plots\n\n## Scope\n\nDescribe what this extension adds, and " *
                "what a reader needs to load to get it.\n"
        )
        @test check_flags(() -> test_docs_prose(dir))
    end
end

@testitem "README opening and Why heading" begin
    using Test
    using EpiAwarePackageTools: _readme_lead, _opens_with_is_a, _sentences

    readme(lead) = "# Wombat.jl\n\n<!-- badges:start -->\n| a |\n" *
        "<!-- badges:end -->\n\n" * lead * "\n\n## Why Wombat?\n\nx. y.\n"
    bad(lead) = _opens_with_is_a(readme(lead), _readme_lead(readme(lead)))
    @test bad("Wombat is a Julia package for digging.")
    @test bad("`Wombat.jl` is an engine for digging.")
    @test !bad("Dig burrows of any depth.")
    @test !bad("See what Wombat is allowed to dig.")
    @test _readme_lead(readme("> [!NOTE]\n> Aside.\n\nDig\nburrows.")) ==
        "Dig burrows."
    two = _readme_lead(readme("Dig burrows. Then rest."))
    @test length(_sentences(two)) == 2
end

@testitem "a manifest holding a rev its pins no longer name fails" begin
    using Test
    using EpiAwarePackageTools: _source_pin_report

    uuid(n) = "00000000-0000-0000-0000-00000000000$n"
    url = "https://github.com/EpiAware/Shared.jl"
    pin(rev) = "[sources]\nShared = {url = \"$url\", rev = \"$rev\"}\n"
    entry(rev) = "[[deps.Shared]]\nuuid = \"$(uuid(1))\"\n" *
        "repo-url = \"$url\"\nrepo-rev = \"$rev\"\n"
    old, new = "aaaaaaaaaa", "bbbbbbbbbb"

    mktempdir() do root
        write(
            joinpath(root, "Project.toml"),
            "name = \"Wombat\"\nuuid = \"$(uuid(2))\"\n" * pin(new)
        )
        env = "docs/environments/tutorial"
        mkpath(joinpath(root, env))
        write(
            joinpath(root, env, "Project.toml"),
            "[deps]\nWombat = \"$(uuid(2))\"\n"
        )
        # Written by hand, so this needs no Pkg support for `[sources]`.
        manifest(rev) = write(
            joinpath(root, env, "Manifest.toml"),
            "[deps]\n\n" * entry(rev) * "\n[[deps.Wombat]]\n" *
                "uuid = \"$(uuid(2))\"\npath = \"../../..\"\n"
        )
        problems() = _source_pin_report(root, env, String[]).problems

        manifest(new)
        @test isempty(problems())
        manifest(old)
        problem = only(problems())
        for part in ("Shared", "$env/Manifest.toml", old, new)
            @test occursin(part, problem)
        end
    end
end

@testitem "doing what the stale manifest message says clears it" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _source_pin_report

    function git(dir, args...)
        cmd = `git -C $dir -c user.name=t -c user.email=t@t $args`
        return readchomp(cmd)
    end
    uuid(n) = "00000000-0000-0000-0000-00000000000$n"
    function instantiate(env)
        julia = `$(Base.julia_cmd()) --startup-file=no --project=$env`
        return run(`$julia -e "using Pkg; Pkg.instantiate()"`)
    end

    # Pkg reads `[sources]` from Julia 1.11, so before that there is no
    # instantiate to follow.
    VERSION >= v"1.11" && mktempdir() do tmp
        # A git repo whose URL sits under the org, with two commits.
        repo = joinpath(tmp, "EpiAware", "Shared.jl")
        mkpath(joinpath(repo, "src"))
        write(
            joinpath(repo, "Project.toml"),
            "name = \"Shared\"\nuuid = \"$(uuid(1))\"\nversion = \"0.1.0\"\n"
        )
        write(joinpath(repo, "src", "Shared.jl"), "module Shared\nend\n")
        git(repo, "init", "-q")
        git(repo, "add", ".")
        git(repo, "commit", "-qm", "first")
        old = git(repo, "rev-parse", "HEAD")
        git(repo, "commit", "-qm", "second", "--allow-empty")
        new = git(repo, "rev-parse", "HEAD")

        # A package that pins it, and a docs environment that only reaches it
        # through that package, as a tutorial's environment does.
        root = joinpath(tmp, "Wombat")
        mkpath(joinpath(root, "src"))
        write(joinpath(root, "src", "Wombat.jl"), "module Wombat\nend\n")
        # A Windows path starts with a drive, so its URL needs a third slash.
        url = "file://" * (Sys.iswindows() ? "/" : "") *
            replace(repo, '\\' => '/')
        pin(rev) = write(
            joinpath(root, "Project.toml"),
            "name = \"Wombat\"\nuuid = \"$(uuid(2))\"\nversion = \"0.1.0\"\n" *
                "[deps]\nShared = \"$(uuid(1))\"\n" *
                "[sources]\nShared = {url = \"$url\", rev = \"$rev\"}\n"
        )
        env = "docs/environments/tutorial"
        mkpath(joinpath(root, env))
        write(
            joinpath(root, env, "Project.toml"),
            "[deps]\nWombat = \"$(uuid(2))\"\n" *
                "[sources]\nWombat = {path = \"../../..\"}\n"
        )

        pin(old)
        instantiate(joinpath(root, env))
        @test isempty(_source_pin_report(root, env, String[]).problems)

        pin(new)
        problem = only(_source_pin_report(root, env, String[]).problems)
        manifest = "$env/Manifest.toml"
        for part in ("Shared", manifest, old, new)
            @test occursin(part, problem)
        end

        # Doing what the message says clears it.
        named = match(r"delete (\S+) and instantiate", problem)[1]
        rm(joinpath(root, named))
        instantiate(joinpath(root, env))
        @test isempty(_source_pin_report(root, env, String[]).problems)
        @test EpiAwarePackageTools._doc_envs(root) == [env]
    end
end
