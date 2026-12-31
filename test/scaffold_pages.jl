# Focused tests for the managed `docs/pages.jl` base + `docs_config.jl`
# extension points (#170/#328/#354) and the documentation skeleton (#569):
# regeneration/idempotence, each extension point splicing into the right
# slot with absence a no-op, the pre-#569 constants still placed at their
# old paths, the migration report,
# migration-safety (a bespoke file preserved + warned about, a managed one
# refreshed), and the self-healing this whole redesign exists for (a stale
# `BENCHMARKS_NAV`/orphaned AD tutorial fixed by `update`, not only by a
# fresh `scaffold`).

@testitem "managed docs/pages.jl base + docs_config.jl extension points (#170/#328/#354)" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _MANAGED_PAGES_MARKER, update
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)

    function _fake_pkg(dir; name = "Wombat")
        write(
            joinpath(dir, "Project.toml"),
            "name = \"$name\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        return dir
    end

    # Add a constant the seeded config no longer carries (the pre-#569
    # `PACKAGE_TUTORIALS`/`GETTING_STARTED_FAQ`), as an older adopter's file
    # has it.
    _add_cfg(cfg, name, value_src) =
        write(cfg, read(cfg, String) * "\nconst $(name) = $(value_src)\n")

    # Set one of `docs_config.jl`'s extension-point constants, the way an
    # adopter does: rewrite the seeded `const` in place. Appending a second
    # `const` of a different type instead is an error before Julia 1.12
    # ("invalid redefinition of constant"), which `_read_docs_config` catches
    # and turns into "no config at all" — so every extension point would read
    # as unset and the test would fail on lts for a reason of its own making.
    function _set_cfg(cfg, name, value_src)
        write(
            cfg,
            replace(
                read(cfg, String),
                Regex("(?m)^const $(name) = .*\$") => "const $(name) = " *
                    value_src
            )
        )
        return cfg
    end

    @testset "regenerated on update, and idempotent" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            pgs = _dest(dir, "docs/pages.jl")
            before = read(pgs, String)
            @test occursin(_MANAGED_PAGES_MARKER, before)
            res = update(dir)
            @test res.pages == :unchanged
            @test read(pgs, String) == before

            # A hand-edit to a MANAGED file is reverted on the next sync,
            # exactly like any other managed template.
            write(
                pgs,
                replace(
                    before,
                    "\"Home\" => \"index.md\"" => "\"Homepage\" => \"index.md\""
                )
            )
            res2 = update(dir)
            @test res2.pages == :refreshed
            @test read(pgs, String) == before
        end
    end

    @testset "pre-#569 PACKAGE_TUTORIALS keep their paths under Tutorials" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; ad = false)
            cfg = _dest(dir, "docs/docs_config.jl")
            fresh = read(_dest(dir, "docs/pages.jl"), String)
            @test !occursin("Fitting a Wombat", fresh)
            _add_cfg(
                cfg, "PACKAGE_TUTORIALS",
                "[\n    \"Fitting a Wombat\" => " *
                    "\"getting-started/tutorials/fitting.md\"\n]"
            )
            res = update(dir; ad = false)
            @test res.pages == :refreshed
            pgs = read(_dest(dir, "docs/pages.jl"), String)
            @test occursin(
                "\"Tutorials\" => [\n" *
                    "        \"Overview\" => \"tutorials/index.md\",\n" *
                    "        \"Fitting a Wombat\" => " *
                    "\"getting-started/tutorials/fitting.md\",\n    ],", pgs
            )
        end
    end

    @testset "pre-#569 GETTING_STARTED_FAQ is placed under How-to guides" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; ad = false)
            cfg = _dest(dir, "docs/docs_config.jl")
            _add_cfg(cfg, "GETTING_STARTED_FAQ", "\"getting-started/faq.md\"")
            update(dir; ad = false)
            pgs = read(_dest(dir, "docs/pages.jl"), String)
            @test occursin(
                "\"How-to guides\" => [\n" *
                    "        \"FAQ\" => \"getting-started/faq.md\",\n    ],",
                pgs
            )
        end
    end

    @testset "PACKAGE_SECTIONS adds whole top-level groups, in slot" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; ad = false, benchmarks = false)
            fresh = read(_dest(dir, "docs/pages.jl"), String)
            @test !occursin("\"Tools\"", fresh)
            cfg = _dest(dir, "docs/docs_config.jl")
            _set_cfg(
                cfg, "PACKAGE_SECTIONS",
                "[\n    \"Tools\" => [\n" *
                    "        \"Charter\" => \"tools/index.md\",\n" *
                    "        \"Widget\" => \"tools/widget.md\"\n" *
                    "    ]\n]"
            )
            update(dir; ad = false, benchmarks = false)
            pgs = read(_dest(dir, "docs/pages.jl"), String)
            @test occursin(
                "\"Tools\" => [\n        \"Charter\" => \"tools/index.md\"," *
                    "\n        \"Widget\" => \"tools/widget.md\",\n    ]", pgs
            )
            # After Reference (Benchmarks is the base's own slot in
            # between), before Release notes.
            api_at = first(findfirst("\"Reference\"", pgs))
            tools_at = first(findfirst("\"Tools\"", pgs))
            rel_at = first(findfirst("\"Release notes\"", pgs))
            @test api_at < tools_at < rel_at
        end
    end

    @testset "Development shows by default; DEVELOPMENT_EXTEND_PAGE adds a leaf" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            pgs = read(_dest(dir, "docs/pages.jl"), String)
            @test occursin(
                "\"Development\" => [\n" *
                    "        \"Overview\" => \"developer/index.md\",\n" *
                    "        \"Contributing\" => " *
                    "\"developer/contributing.md\",\n" *
                    "        \"Release process\" => " *
                    "\"developer/release-process.md\",\n    ]",
                pgs
            )
            # Every page the group names is on disk, and no FAQ is seeded.
            for page in ("index", "contributing", "release-process")
                @test isfile(_dest(dir, "docs/src/developer/$page.md"))
            end
            @test !isfile(_dest(dir, "docs/src/developer/faq.md"))
            cfg = _dest(dir, "docs/docs_config.jl")
            _set_cfg(
                cfg, "DEVELOPMENT_EXTEND_PAGE",
                "\"Adding a workaround\" => \"developer/adding-a-tool.md\""
            )
            update(dir)
            pgs = read(_dest(dir, "docs/pages.jl"), String)
            @test occursin(
                "\"Development\" => [\n" *
                    "        \"Overview\" => \"developer/index.md\",\n" *
                    "        \"Contributing\" => " *
                    "\"developer/contributing.md\",\n" *
                    "        \"Adding a workaround\" => " *
                    "\"developer/adding-a-tool.md\",\n" *
                    "        \"Release process\" => " *
                    "\"developer/release-process.md\",\n    ]",
                pgs
            )
            # A package that writes its own developer FAQ keeps it in the nav.
            write(_dest(dir, "docs/src/developer/faq.md"), "# FAQ\n")
            update(dir)
            nav = Dict(include(_dest(dir, "docs/pages.jl")))
            @test last(nav["Development"]) ==
                ("Developer FAQ" => "developer/faq.md")
        end
    end

    @testset "an AD-enabled package's nav links the AD page (no orphan)" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; ad = true)
            pgs = read(_dest(dir, "docs/pages.jl"), String)
            @test occursin("benchmarks/ad-comparison.md", pgs)
            @test isfile(
                _dest(dir, "docs/src/benchmarks/ad-comparison.jl")
            )
            # The retired tutorial leaves no nav entry behind (the header
            # comment still names it, so match the path).
            @test !occursin("getting-started/tutorials/ad-backends", pgs)
            # Still linked after a resync, not just at first scaffold.
            update(dir; ad = true)
            @test occursin(
                "benchmarks/ad-comparison.md",
                read(_dest(dir, "docs/pages.jl"), String)
            )
        end
    end

    @testset "Benchmarks nav self-heals on update, not only scaffold (#305)" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; benchmarks = true)
            pgs = _dest(dir, "docs/pages.jl")
            fresh = read(pgs, String)
            # Simulate a MANAGED pages.jl (marker present) that has drifted
            # from what `_benchmarks_nav` currently renders -- e.g. a package
            # synced with an older kit version.
            stale = replace(
                fresh,
                r"\"Benchmarks\" => \[.*?\]"s => "\"Benchmarks\" => " *
                    "\"benchmarks.md\""
            )
            @test stale != fresh
            write(pgs, stale)
            res = update(dir; benchmarks = true)
            @test res.pages == :refreshed
            @test read(pgs, String) == fresh
            @test isempty(filter(w -> occursin("pages.jl", w), res.warnings))
        end
    end

    @testset "a bespoke pages.jl is preserved; warning names the lost groups" begin
        mktempdir() do dir
            _fake_pkg(dir; name = "EpiAwareADTools")
            # `ad = false, benchmarks = false` keeps `_benchmarks_nav_gap`
            # from also firing on this bespoke file (it has no "Benchmarks"
            # group at all) -- unrelated to what this test is about, the
            # groups-at-risk warning below.
            scaffold(dir; ad = false, benchmarks = false)
            # A realistic bespoke file predating this redesign: no
            # `_MANAGED_PAGES_MARKER`, and a "Tools" group (real content, in
            # the shape EpiAwareADTools.jl's actual pages.jl carries) the
            # generated base has no slot for without `PACKAGE_SECTIONS`.
            # "Development" is reproduced: the base carries it by default.
            bespoke = """
            # PACKAGE-OWNED — scaffold writes this once and never overwrites it.
            pages = [
                "Home" => "index.md",
                "Getting started" => [
                    "Overview" => "getting-started/index.md",
                    "Installation" => "getting-started/installation.md",
                    "FAQ" => "getting-started/faq.md"
                ],
                "Tools" => [
                    "Charter and status" => "tools/index.md",
                    "Tape-strip: primal" => "tools/tape-strip.md"
                ],
                "API reference" => [
                    "Public API" => "lib/public.md",
                    "Internal API" => "lib/internals.md"
                ],
                "Development" => [
                    "Overview" => "developer/index.md",
                    "Contributing" => "developer/contributing.md",
                    "Adding a workaround" => "developer/adding-a-tool.md",
                    "Release process" => "developer/release-process.md",
                    "Developer FAQ" => "developer/faq.md"
                ]
            ]
            """
            pgs = _dest(dir, "docs/pages.jl")
            write(pgs, bespoke)
            res = update(dir; ad = false, benchmarks = false)
            @test res.pages == :preserved
            # Untouched, byte for byte.
            @test read(pgs, String) == bespoke
            w = only(filter(m -> occursin("pages.jl", m), res.warnings))
            @test occursin("Tools", w)
            @test occursin("PACKAGE_SECTIONS", w)
            @test occursin("docs_config.jl", w)
            # "Getting started"/"API reference" (still placed by the base,
            # under Tutorials and Reference) are not named as at risk.
            at_risk = split(
                match(r"reproduced: ([^.]*)\.", w).captures[1], ", "
            )
            @test at_risk == ["Tools"]

            # A further sync leaves it preserved too -- `force` does not
            # reach it either, unlike every other package-owned skeleton.
            res2 = scaffold(dir; force = true, ad = false, benchmarks = false)
            @test res2.pages == :preserved
            @test read(pgs, String) == bespoke
        end
    end
end

@testitem "documentation skeleton: groups, order and folders (#569)" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update, _docs_layout_migration
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)

    function _fake_pkg(dir; name = "Wombat")
        write(
            joinpath(dir, "Project.toml"),
            "name = \"$name\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        return dir
    end

    function _set_cfg(cfg, name, value_src)
        write(
            cfg,
            replace(
                read(cfg, String),
                Regex("(?m)^const $(name) = .*\$") => "const $(name) = " *
                    value_src
            )
        )
        return cfg
    end

    # The top-level labels of a `pages.jl`, in order, read by evaluating it.
    labels(file) = [first(e) for e in include(file)]

    @testset "a fresh package: Home, Tutorials overview, Reference" begin
        mktempdir() do dir
            _fake_pkg(dir)
            res = scaffold(dir; ad = false, benchmarks = false)
            pgs = _dest(dir, "docs/pages.jl")
            # Groups with no pages are left out.
            @test labels(pgs) == [
                "Home", "Tutorials", "Reference", "Development",
                "Release notes",
            ]
            nav = include(pgs)
            @test nav[2] ==
                ("Tutorials" => Any["Overview" => "tutorials/index.md"])
            @test isfile(_dest(dir, "docs/src/tutorials/index.md"))
            @test !ispath(_dest(dir, "docs/src/getting-started"))
            # A fresh package is on the skeleton: nothing to migrate.
            @test _docs_layout_migration(dir) === nothing
            @test !any(
                w -> occursin("still in the old layout", w),
                res.warnings
            )
            @test occursin(
                "const TUTORIALS_SUBDIR = \"tutorials\"",
                read(_dest(dir, "docs/docs_config.jl"), String)
            )
        end
    end

    @testset "every group in order, pages placed in their folders" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; ad = true, benchmarks = true)
            cfg = _dest(dir, "docs/docs_config.jl")
            # Listed out of order: the getting-started sub-group still goes
            # first.
            _set_cfg(
                cfg, "TUTORIALS",
                "[\n    \"Transmission\" => [\"Renewal\" => " *
                    "\"transmission/renewal.md\"],\n" *
                    "    \"Getting started\" => [\"First fit\" => " *
                    "\"getting-started/first-fit.md\"],\n]"
            )
            _set_cfg(cfg, "HOW_TO_GUIDES", "[\"FAQ\" => \"faq.md\"]")
            _set_cfg(
                cfg, "EXPLANATION",
                "[\"Operators\" => \"operators.md\"]"
            )
            _set_cfg(
                cfg, "REFERENCE",
                "[\"Bibliography\" => \"bibliography.md\"]"
            )
            _set_cfg(
                cfg, "BENCHMARK_PAGES",
                "[\"Performance\" => \"performance.md\"]"
            )
            _set_cfg(cfg, "PACKAGE_SECTIONS", "[\"Tools\" => \"tools.md\"]")
            _set_cfg(
                cfg, "DEVELOPMENT_EXTEND_PAGE",
                "\"Extending\" => \"developer/extending.md\""
            )
            res = update(dir; ad = true, benchmarks = true)
            @test res.pages == :refreshed
            pgs = _dest(dir, "docs/pages.jl")
            @test labels(pgs) == [
                "Home", "Tutorials", "How-to guides", "Explanation",
                "Reference", "Benchmarks", "Tools", "Development",
                "Release notes",
            ]
            nav = Dict(include(pgs))
            @test nav["Tutorials"] == Any[
                "Overview" => "tutorials/index.md",
                "Getting started" => Any[
                    "First fit" => "tutorials/getting-started/first-fit.md",
                ],
                "Transmission" => Any[
                    "Renewal" => "tutorials/transmission/renewal.md",
                ],
            ]
            @test nav["How-to guides"] == Any["FAQ" => "how-to/faq.md"]
            @test nav["Explanation"] ==
                Any["Operators" => "explanation/operators.md"]
            ref = nav["Reference"]
            @test ref[1] == ("Public API" => "lib/public.md")
            @test ref[2] == ("Internal API" => "lib/internals.md")
            @test ref[end] == ("Bibliography" => "reference/bibliography.md")
            # The kit's Benchmarks pages come first, then the package's.
            @test nav["Benchmarks"] == Any[
                "Performance over time" => "benchmarks/over-time.md",
                "AD comparison" => "benchmarks/ad-comparison.md",
                "Performance" => "benchmarks/performance.md",
            ]
            @test nav["Tools"] == "tools.md"
            @test nav["Development"][3] ==
                ("Extending" => "developer/extending.md")
            # Regenerating changes nothing.
            @test update(dir; ad = true, benchmarks = true).pages == :unchanged
        end
    end

    @testset "Extensions sit under Reference, before package pages" begin
        mktempdir() do dir
            write(
                joinpath(dir, "Project.toml"),
                "name = \"Wombat\"\n" *
                    "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                    "authors = [\"Ada Lovelace\"]\n" *
                    "\n[weakdeps]\n" *
                    "Plots = \"91a5bcdd-55d7-5caf-9e0b-520d859cae80\"\n" *
                    "\n[extensions]\nWombatPlotsExt = \"Plots\"\n"
            )
            scaffold(dir; ad = false, benchmarks = false)
            cfg = _dest(dir, "docs/docs_config.jl")
            _set_cfg(
                cfg, "REFERENCE",
                "[\"Bibliography\" => \"bibliography.md\"]"
            )
            update(dir; ad = false, benchmarks = false)
            nav = Dict(include(_dest(dir, "docs/pages.jl")))
            @test !haskey(nav, "Extensions")
            @test nav["Reference"][3] ==
                ("Extensions" => Any["Plots" => "extensions/plots.md"])
            @test nav["Reference"][4] ==
                ("Bibliography" => "reference/bibliography.md")
        end
    end
end

@testitem "documentation skeleton: moving a pre-#569 package (#569)" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update, _docs_layout_migration
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)

    function _fake_pkg(dir; name = "Wombat")
        write(
            joinpath(dir, "Project.toml"),
            "name = \"$name\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        return dir
    end

    function _write(dir, rel, text)
        path = _dest(dir, rel)
        mkpath(dirname(path))
        write(path, text)
        return path
    end

    # Every file under `docs/src` with its content, to show `update` moved,
    # deleted and rewrote none of the package's pages.
    function _snapshot(dir)
        root = _dest(dir, "docs/src")
        snap = Dict{String, String}()
        for (r, _, files) in walkdir(root), f in files
            path = joinpath(r, f)
            snap[relpath(path, root)] = read(path, String)
        end
        return snap
    end

    # A package laid out as an adopter was before #569, shaped like
    # ComposableRecurrences.jl: the overview and FAQ in `getting-started/`,
    # every Literate source flat in `getting-started/tutorials/`, themed
    # sub-groups in `PACKAGE_TUTORIALS`, a Development leaf naming a
    # tutorial page, and a "How it works" section of explanation pages.
    function _legacy_pkg(dir)
        _fake_pkg(dir)
        scaffold(dir; ad = false, benchmarks = false)
        rm(_dest(dir, "docs/src/tutorials"); recursive = true)
        _write(dir, "docs/src/getting-started/index.md", "# Start\n")
        _write(dir, "docs/src/getting-started/faq.md", "# FAQ\n")
        _write(dir, "docs/src/getting-started/three-towns.md", "# Towns\n")
        old = "docs/src/getting-started/tutorials"
        _write(dir, "$old/renewal.jl", "# # Renewal\nx = 1\n")
        _write(dir, "$old/forward.md", "# Forward\n")
        _write(dir, "$old/case-study.jl", "# # Case study\nx = 2\n")
        _write(dir, "docs/src/explanation/operators.md", "# Operators\n")
        cfg = _dest(dir, "docs/docs_config.jl")
        text = read(cfg, String)
        text = replace(
            text,
            "const TUTORIALS_SUBDIR = \"tutorials\"" =>
                "const TUTORIALS_SUBDIR = joinpath(\"getting-started\", " *
                "\"tutorials\")",
            "const HEAVY_TUTORIALS = String[]" =>
                "const HEAVY_TUTORIALS = [\"renewal.jl\", \"case-study.jl\"]",
            "const TUTORIAL_STUBS = Pair{String, String}[]" =>
                "const TUTORIAL_STUBS = [\"renewal.md\" => \"# Renewal\"]",
            r"(?m)^const TUTORIALS = .*$" => "",
            r"(?m)^const HOW_TO_GUIDES = .*$" => "",
            r"(?m)^const PACKAGE_SECTIONS = .*$" =>
                "const PACKAGE_SECTIONS = [\"How it works\" => " *
                "[\"Operators\" => \"explanation/operators.md\"]]",
            r"(?m)^const DEVELOPMENT_EXTEND_PAGE = .*$" =>
                "const DEVELOPMENT_EXTEND_PAGE = \"Case study\" => " *
                "\"getting-started/tutorials/case-study.md\"",
        )
        text *= """
        const PACKAGE_TUTORIALS = [
            "Three towns" => "getting-started/three-towns.md",
            "Delays and reporting" => [
                "Renewal" => "getting-started/tutorials/renewal.md",
                "Forward" => "getting-started/tutorials/forward.md",
            ],
        ]
        const GETTING_STARTED_FAQ = "getting-started/faq.md"
        """
        write(cfg, text)
        return dir
    end

    @testset "update keeps it building, moves nothing, says what to move" begin
        mktempdir() do dir
            _legacy_pkg(dir)
            before = _snapshot(dir)
            local res
            @test_logs (
                :warn,
                r"still in the old layout",
            ) match_mode = :any begin
                res = update(dir; ad = false, benchmarks = false)
            end
            # Nothing moved, deleted or rewritten, and no overview seeded.
            @test _snapshot(dir) == before
            # The nav uses the new groups with the pages at their old paths.
            nav = Dict(include(_dest(dir, "docs/pages.jl")))
            @test nav["Tutorials"] == Any[
                "Overview" => "getting-started/index.md",
                "Three towns" => "getting-started/three-towns.md",
                "Delays and reporting" => Any[
                    "Renewal" => "getting-started/tutorials/renewal.md",
                    "Forward" => "getting-started/tutorials/forward.md",
                ],
            ]
            @test nav["How-to guides"] == Any["FAQ" => "getting-started/faq.md"]
            # Every page it names there exists, or is a registered
            # tutorial's rendered page.
            leaves = EpiAwarePackageTools._nav_leaves(
                vcat(nav["Tutorials"], nav["How-to guides"])
            )
            rendered = "getting-started/tutorials/renewal.md"
            @test all(
                l -> l == rendered || isfile(_dest(dir, "docs/src/" * l)),
                leaves
            )
            w = only(
                filter(
                    m -> occursin("still in the old layout", m),
                    res.warnings
                )
            )
            for move in (
                    "docs/src/getting-started/index.md -> " *
                        "docs/src/tutorials/index.md",
                    "docs/src/getting-started/three-towns.md -> " *
                        "docs/src/tutorials/getting-started/three-towns.md",
                    "docs/src/getting-started/tutorials/renewal.jl -> " *
                        "docs/src/tutorials/delays-and-reporting/renewal.jl",
                    "docs/src/getting-started/tutorials/forward.md -> " *
                        "docs/src/tutorials/delays-and-reporting/forward.md",
                    "docs/src/getting-started/faq.md -> " *
                        "docs/src/how-to/faq.md",
                    "docs/src/getting-started/tutorials/case-study.jl -> " *
                        "docs/src/tutorials/case-study.jl",
                )
                @test occursin(move, w)
            end
            @test occursin("const TUTORIALS_SUBDIR = \"tutorials\"", w)
            @test occursin(
                "\"Getting started\" => [\n" *
                    "            \"Three towns\" => " *
                    "\"getting-started/three-towns.md\",", w
            )
            @test occursin(
                "\"Renewal\" => \"delays-and-reporting/renewal.md\"", w
            )
            @test occursin("\"FAQ\" => \"faq.md\"", w)
            @test occursin(
                "\"renewal.jl\" -> \"delays-and-reporting/renewal.jl\"", w
            )
            @test occursin(
                "\"getting-started/tutorials/case-study.md\" -> " *
                    "\"tutorials/case-study.md\"", w
            )
            @test occursin(
                "move \"How it works\" from PACKAGE_SECTIONS into Explanation",
                w
            )
            @test occursin("\"Operators\" => \"operators.md\"", w)
            # A re-run says the same and still moves nothing.
            res2 = update(dir; ad = false, benchmarks = false)
            @test res2.pages == :unchanged
            @test only(
                filter(
                    m -> occursin("still in the old layout", m),
                    res2.warnings
                )
            ) == w
            @test _snapshot(dir) == before
        end
    end

    @testset "scaffold does not seed an overview beside the old one" begin
        mktempdir() do dir
            _legacy_pkg(dir)
            scaffold(dir; ad = false, benchmarks = false)
            @test !isfile(_dest(dir, "docs/src/tutorials/index.md"))
            @test read(
                _dest(dir, "docs/src/getting-started/index.md"), String
            ) == "# Start\n"
        end
    end

    @testset "after the moves the warning stops and the check passes" begin
        mktempdir() do dir
            _legacy_pkg(dir)
            mv_src(a, b) = (
                mkpath(dirname(_dest(dir, "docs/src/" * b)));
                mv(_dest(dir, "docs/src/" * a), _dest(dir, "docs/src/" * b))
            )
            mv_src("getting-started/index.md", "tutorials/index.md")
            mv_src(
                "getting-started/three-towns.md",
                "tutorials/getting-started/three-towns.md"
            )
            old = "getting-started/tutorials"
            topic = "tutorials/delays-and-reporting"
            mv_src("$old/renewal.jl", "$topic/renewal.jl")
            mv_src("$old/forward.md", "$topic/forward.md")
            mv_src("$old/case-study.jl", "tutorials/case-study.jl")
            mv_src("getting-started/faq.md", "how-to/faq.md")
            # The Development skeleton's own pages, which this package writes.
            for page in ("index", "contributing", "release-process", "faq")
                _write(dir, "docs/src/developer/$page.md", "# $page\n")
            end
            cfg = _dest(dir, "docs/docs_config.jl")
            text = read(cfg, String)
            cut = first(findfirst("const PACKAGE_TUTORIALS", text))
            text = text[1:(cut - 1)]
            text = replace(
                text,
                "const TUTORIALS_SUBDIR = joinpath(\"getting-started\", " *
                    "\"tutorials\")" => "const TUTORIALS_SUBDIR = " *
                    "\"tutorials\"",
                "[\"renewal.jl\", \"case-study.jl\"]" =>
                    "[\"delays-and-reporting/renewal.jl\", \"case-study.jl\"]",
                "[\"renewal.md\" => \"# Renewal\"]" =>
                    "[\"delays-and-reporting/renewal.md\" => \"# Renewal\"]",
                r"(?m)^const PACKAGE_SECTIONS = .*$" =>
                    "const PACKAGE_SECTIONS = Pair{String, Any}[]",
                r"(?m)^const EXPLANATION = .*$" => "",
                "\"getting-started/tutorials/case-study.md\"" =>
                    "\"tutorials/case-study.md\"",
            )
            text *= """
            const TUTORIALS = [
                "Getting started" => [
                    "Three towns" => "getting-started/three-towns.md",
                ],
                "Delays and reporting" => [
                    "Renewal" => "delays-and-reporting/renewal.md",
                    "Forward" => "delays-and-reporting/forward.md",
                ],
            ]
            const HOW_TO_GUIDES = ["FAQ" => "faq.md"]
            const EXPLANATION = ["Operators" => "operators.md"]
            """
            write(cfg, text)
            res = update(dir; ad = false, benchmarks = false)
            @test !any(
                w -> occursin("still in the old layout", w),
                res.warnings
            )
            @test _docs_layout_migration(dir) === nothing
            nav = Dict(include(_dest(dir, "docs/pages.jl")))
            @test nav["Tutorials"][1] == ("Overview" => "tutorials/index.md")
            @test nav["Tutorials"][3] == (
                "Delays and reporting" => Any[
                    "Renewal" => "tutorials/delays-and-reporting/renewal.md",
                    "Forward" => "tutorials/delays-and-reporting/forward.md",
                ]
            )
            @test nav["Development"][3] ==
                ("Case study" => "tutorials/case-study.md")
            # The generated pages are ignored by their own paths; the
            # authored page beside them stays tracked.
            gi = read(_dest(dir, ".gitignore"), String)
            @test occursin(
                "\ndocs/src/tutorials/delays-and-reporting/renewal.md\n", gi
            )
            @test occursin("\ndocs/src/tutorials/case-study.md\n", gi)
            @test !occursin("forward.md", gi)
            @test !occursin("docs/src/tutorials/index.md", gi)
            @test !occursin("*.md", gi)
            # The docs standards check agrees.
            test_docs_layout(dir)
        end
    end
end

@testitem "test_docs_layout flags each docs gap (#569)" begin
    using Test
    using EpiAwarePackageTools
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)

    # Tallies Fail/Error from the check's own nested testsets without letting
    # them reach this suite; see the same helper in test/qa.jl.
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
        if Test.get_testset_depth() > 0
            Test.record(Test.get_testset(), ts)
        end
        return ts
    end
    function flags(f)
        ts = @testset CountingTestSet "flags" begin
            f()
        end
        return ts.fails > 0
    end

    function _write(dir, rel, text)
        path = _dest(dir, rel)
        mkpath(dirname(path))
        write(path, text)
        return path
    end

    # A fresh package, with `edits` applied to its docs_config.jl as
    # `old => new` pairs and `update` re-run so pages.jl follows.
    function _pkg(dir, edits...)
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = false, benchmarks = false)
        cfg = _dest(dir, "docs/docs_config.jl")
        isempty(edits) || write(cfg, replace(read(cfg, String), edits...))
        EpiAwarePackageTools.update(dir; ad = false, benchmarks = false)
        return dir
    end

    registered = "const LIGHT_TUTORIALS = String[]" =>
        "const LIGHT_TUTORIALS = [\"transmission/renewal.jl\"]"
    in_nav = "const TUTORIALS = Pair{String, Any}[]" =>
        "const TUTORIALS = [\"Transmission\" => " *
        "[\"Renewal\" => \"transmission/renewal.md\"]]"
    source = "docs/src/tutorials/transmission/renewal.jl"

    @testset "a fresh package and a registered sub-folder tutorial pass" begin
        mktempdir() do dir
            _pkg(dir)
            @test !flags(() -> test_docs_layout(dir))
        end
        mktempdir() do dir
            _pkg(dir, registered, in_nav)
            _write(dir, source, "x = 1\n")
            @test !flags(() -> test_docs_layout(dir))
        end
    end

    @testset "an unregistered source, but not a helper in a data folder" begin
        mktempdir() do dir
            _pkg(dir)
            # A helper in a data folder is skipped, as the docs build skips it.
            _write(
                dir, "docs/src/tutorials/transmission/data/load.jl", "x = 1\n"
            )
            @test !flags(() -> test_docs_layout(dir))
            _write(dir, source, "x = 1\n")
            @test flags(() -> test_docs_layout(dir))
        end
    end

    @testset "a registration with no source at that relative path" begin
        mktempdir() do dir
            _pkg(dir, registered, in_nav)
            # The source is at the top of the folder, not in the sub-folder
            # its registration names.
            _write(dir, "docs/src/tutorials/renewal.jl", "x = 1\n")
            @test flags(() -> test_docs_layout(dir))
        end
    end

    @testset "a registered tutorial missing from the nav" begin
        mktempdir() do dir
            _pkg(dir, registered)
            _write(dir, source, "x = 1\n")
            @test flags(() -> test_docs_layout(dir))
        end
    end

    @testset "a nav page that is not on disk" begin
        mktempdir() do dir
            _pkg(
                dir,
                "const HOW_TO_GUIDES = Pair{String, Any}[]" =>
                    "const HOW_TO_GUIDES = [\"FAQ\" => \"faq.md\"]"
            )
            @test flags(() -> test_docs_layout(dir))
            _write(dir, "docs/src/how-to/faq.md", "# FAQ\n")
            @test !flags(() -> test_docs_layout(dir))
        end
    end

    @testset "stubs and force-stubs keyed by file name, not path" begin
        mktempdir() do dir
            _pkg(
                dir, registered, in_nav,
                "const TUTORIAL_STUBS = Pair{String, String}[]" =>
                    "const TUTORIAL_STUBS = [\"renewal.md\" => \"# R\"]"
            )
            _write(dir, source, "x = 1\n")
            @test flags(() -> test_docs_layout(dir))
        end
        mktempdir() do dir
            _pkg(
                dir, registered, in_nav,
                "const FORCE_STUB_TUTORIALS = String[]" =>
                    "const FORCE_STUB_TUTORIALS = [\"renewal.jl\"]"
            )
            _write(dir, source, "x = 1\n")
            @test flags(() -> test_docs_layout(dir))
        end
    end

    @testset "the pre-#569 layout, unless layout = false" begin
        mktempdir() do dir
            _pkg(dir)
            rm(_dest(dir, "docs/src/tutorials"); recursive = true)
            _write(dir, "docs/src/getting-started/index.md", "# Start\n")
            EpiAwarePackageTools.update(dir; ad = false, benchmarks = false)
            @test flags(() -> test_docs_layout(dir))
            @test !flags(() -> test_docs_layout(dir; layout = false))
        end
    end
end

@testitem "the kit's own docs follow the skeleton (#569)" begin
    using Test
    using EpiAwarePackageTools
    # The kit is its own first example: its docs pass the check it ships.
    test_docs_layout(pkgdir(EpiAwarePackageTools))
end

@testitem "test_docs_pages_in_sync flags a stale managed pages.jl" begin
    using Test
    using EpiAwarePackageTools
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)

    # Tallies Fail/Error from the check's own nested testsets without letting
    # them reach this suite; see the same helper above.
    mutable struct CountingTestSet <: Test.AbstractTestSet
        description::String
        fails::Int
        results::Int
    end
    CountingTestSet(desc::String; kwargs...) = CountingTestSet(desc, 0, 0)
    function Test.record(ts::CountingTestSet, child::CountingTestSet)
        ts.fails += child.fails
        ts.results += child.results
        return child
    end
    function Test.record(ts::CountingTestSet, res::Test.Result)
        ts.results += 1
        (res isa Test.Fail || res isa Test.Error) && (ts.fails += 1)
        return res
    end
    function Test.finish(ts::CountingTestSet)
        if Test.get_testset_depth() > 0
            Test.record(Test.get_testset(), ts)
        end
        return ts
    end
    function tally(f)
        ts = @testset CountingTestSet "tally" begin
            f()
        end
        return (fails = ts.fails, results = ts.results)
    end

    function _pkg(dir)
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = false, benchmarks = false)
        return dir
    end

    # A page added to docs_config.jl with no sync since.
    function _add_page(dir)
        cfg = _dest(dir, "docs/docs_config.jl")
        write(
            cfg,
            replace(
                read(cfg, String),
                "const HOW_TO_GUIDES = Pair{String, Any}[]" =>
                    "const HOW_TO_GUIDES = [\"FAQ\" => \"faq.md\"]"
            )
        )
        return dir
    end

    @testset "a freshly synced package passes" begin
        mktempdir() do dir
            _pkg(dir)
            t = tally(() -> test_docs_pages_in_sync(dir))
            @test t.fails == 0
            @test t.results == 1
        end
    end

    @testset "a page added to docs_config.jl without a sync fails" begin
        mktempdir() do dir
            _add_page(_pkg(dir))
            @test tally(() -> test_docs_pages_in_sync(dir)).fails == 1
            # `update` brings it back in sync.
            EpiAwarePackageTools.update(dir; ad = false, benchmarks = false)
            @test tally(() -> test_docs_pages_in_sync(dir)).fails == 0
        end
    end

    @testset "the benchmark flags follow what update detects" begin
        mktempdir() do dir
            _pkg(dir)
            @test tally(
                () -> test_docs_pages_in_sync(dir; benchmarks = true)
            ).fails == 1
        end
    end

    @testset "a package-owned or absent pages.jl is skipped" begin
        mktempdir() do dir
            _pkg(dir)
            pages = _dest(dir, "docs/pages.jl")
            write(pages, "pages = [\"Home\" => \"index.md\"]\n")
            _add_page(dir)
            @test test_docs_pages_in_sync(dir) === nothing
            rm(pages)
            @test test_docs_pages_in_sync(dir) === nothing
        end
    end
end

@testitem "default developer pages: seeded, managed and never clobbered" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)
    _read(dir, rel) = read(_dest(dir, rel), String)

    function _fake_pkg(dir; name = "Wombat")
        write(
            joinpath(dir, "Project.toml"),
            "name = \"$name\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        return dir
    end

    function _set_cfg(cfg, name, value_src)
        write(
            cfg,
            replace(
                read(cfg, String),
                Regex("(?m)^const $(name) = .*\$") => "const $(name) = " *
                    value_src
            )
        )
        return cfg
    end

    index = "docs/src/developer/index.md"
    contributing = "docs/src/developer/contributing.md"
    release = "docs/src/developer/release-process.md"
    owned_warning(res) = filter(
        w -> occursin("DEVELOPMENT_OWNED_PAGES", w), res.warnings
    )

    @testset "scaffold writes the three pages with real commands" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; ad = false, benchmarks = false)
            ov = _read(dir, index)
            @test occursin("Wombat", ov)
            @test !occursin("{{", ov)
            for cmd in (
                    "task test-fast", "task format", "task precommit",
                    "julia --project=test test/runtests.jl skip_quality",
                    "--project=test/formatter", "pre-commit install",
                )
                @test occursin(cmd, ov)
            end
            co = _read(dir, contributing)
            @test occursin(
                "https://github.com/EpiAware/.github/blob/main/CONTRIBUTING.md",
                co
            )
            @test occursin("https://github.com/SciML/ColPrac", co)
            @test occursin("github.com/EpiAware/Wombat.jl", co)
            @test occursin("## Use of AI tools", co)
            @test occursin("CONTRIBUTING.md#use-of-ai-tools", co)
            @test occursin("DEVELOPMENT_OWNED_PAGES", co)
            @test !occursin("{{", co)
            rp = _read(dir, release)
            for term in ("/version", "/register", "TagBot", "release notes")
                @test occursin(term, rp)
            end
            @test !occursin("{{", rp)
            # No visible ownership line on any page.
            for text in (ov, co, rp)
                @test !occursin("kept in sync by EpiAwarePackageTools", text)
            end
        end
    end

    @testset "a non-EpiAware org gets a page that stands on its own" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; org = "Acme", ad = false, benchmarks = false)
            cfg = read(_dest(dir, "docs/docs_config.jl"), String)
            @test occursin("const ORG_BRANDING = false", cfg)
            co = _read(dir, contributing)
            @test occursin("## Use of AI tools", co)
            @test occursin("responsible", co)
            @test !occursin("github.com/EpiAware", co)
            @test occursin("github.com/Acme/Wombat.jl", co)
            @test occursin("https://github.com/SciML/ColPrac", co)
            @test !occursin("{{", co)
        end
    end

    @testset "update seeds what is missing and refreshes managed pages" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; ad = false, benchmarks = false)
            fresh_co = _read(dir, contributing)
            rm(_dest(dir, "docs/src/developer"); recursive = true)
            res = update(dir; ad = false, benchmarks = false)
            for rel in (index, contributing, release)
                @test isfile(_dest(dir, rel))
            end
            @test _dest(dir, index) in res.created
            # A stale kit page is brought back in line, without a warning.
            write(_dest(dir, contributing), fresh_co * "\nStale line.\n")
            res = update(dir; ad = false, benchmarks = false)
            @test _read(dir, contributing) == fresh_co
            @test _dest(dir, contributing) in res.updated
            @test isempty(owned_warning(res))
            # A second sync is a fixed point.
            before = Dict(rel => _read(dir, rel) for rel in (index, release))
            res = update(dir; ad = false, benchmarks = false)
            @test isempty(
                filter(p -> occursin("developer", p), res.created)
            )
            for (rel, text) in before
                @test _read(dir, rel) == text
            end
        end
    end

    @testset "DEVELOPMENT_OWNED_PAGES hands a page to the package" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; ad = false, benchmarks = false)
            cfg = _dest(dir, "docs/docs_config.jl")
            @test occursin(
                "const DEVELOPMENT_OWNED_PAGES = String[]",
                read(cfg, String)
            )
            _set_cfg(cfg, "DEVELOPMENT_OWNED_PAGES", "[\"contributing.md\"]")
            # Listed and missing: seeded once.
            rm(_dest(dir, contributing))
            update(dir; ad = false, benchmarks = false)
            @test isfile(_dest(dir, contributing))
            # Listed and edited, even keeping the kit's heading: left alone.
            edited = _read(dir, contributing) * "\nOur own policy.\n"
            write(_dest(dir, contributing), edited)
            res = update(dir; ad = false, benchmarks = false)
            @test _read(dir, contributing) == edited
            @test isempty(owned_warning(res))
            # An unlisted page is still the kit's.
            write(_dest(dir, release), _read(dir, release) * "\nStale.\n")
            update(dir; ad = false, benchmarks = false)
            @test !occursin("Stale.", _read(dir, release))
        end
    end

    @testset "an unlisted page the package wrote is kept, with a warning" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; ad = false, benchmarks = false)
            own = Dict(
                index => "# Overview\n\nOurs.\n",
                contributing => "# Contributing\n\nOurs too.\n",
                release => "# Release process\n\nAlso ours.\n",
            )
            for (rel, text) in own
                write(_dest(dir, rel), text)
            end
            res = update(dir; ad = false, benchmarks = false)
            for (rel, text) in own
                @test _read(dir, rel) == text
            end
            w = only(owned_warning(res))
            @test occursin(contributing, w)
            @test occursin(release, w)
            @test occursin(
                "const DEVELOPMENT_OWNED_PAGES = " *
                    "[\"contributing.md\", \"release-process.md\"]", w
            )
            # Nor does `force` reach it.
            scaffold(dir; force = true, ad = false, benchmarks = false)
            @test _read(dir, contributing) == own[contributing]
            @test _read(dir, release) == own[release]
            # Listing them ends the warning.
            _set_cfg(
                _dest(dir, "docs/docs_config.jl"), "DEVELOPMENT_OWNED_PAGES",
                "[\"contributing.md\", \"release-process.md\"]"
            )
            res = update(dir; ad = false, benchmarks = false)
            @test isempty(owned_warning(res))
            @test _read(dir, contributing) == own[contributing]
        end
    end
end

@testitem "a refs.bib puts the References page under Reference" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _render_pages
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)
    function _fake_pkg(dir)
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        return dir
    end
    reference(dir) = last(
        only(
            filter(
                e -> first(e) == "Reference",
                include_string(
                    Module(), _render_pages(dir; benchmarks = false, ad = false)
                )
            )
        )
    )
    mktempdir() do dir
        _fake_pkg(dir)
        scaffold(dir; ad = false, benchmarks = false)
        @test !("References" in first.(reference(dir)))
        write(_dest(dir, "docs/src/refs.bib"), "")
        @test last(reference(dir)) ==
            ("References" => "reference/references.md")
        # Named in REFERENCE already: listed once, where the package put it.
        cfg = _dest(dir, "docs/docs_config.jl")
        write(
            cfg,
            replace(
                read(cfg, String),
                r"(?m)^const REFERENCE = .*$" =>
                    "const REFERENCE = [\"Works cited\" => \"references.md\"]"
            )
        )
        entries = reference(dir)
        @test count(e -> last(e) == "reference/references.md", entries) == 1
        @test last(entries) == ("Works cited" => "reference/references.md")
    end
end

@testitem "update stops when docs_config.jl fails to load" begin
    using Test
    using EpiAwarePackageTools

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = false, benchmarks = false)
        pages = joinpath(dir, "docs", "pages.jl")
        before = read(pages, String)
        cfg = joinpath(dir, "docs", "docs_config.jl")
        write(cfg, "using NotAPackage\n" * read(cfg, String))
        err = try
            EpiAwarePackageTools.update(dir; ad = false, benchmarks = false)
        catch e
            sprint(showerror, e)
        end
        @test occursin("docs/docs_config.jl failed to load", err)
        @test occursin("NotAPackage", err)
        @test read(pages, String) == before
    end
end
