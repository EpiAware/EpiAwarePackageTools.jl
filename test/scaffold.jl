# Scaffolding into a fresh temp package writes every managed standard file plus
# the package-owned skeletons; `update` re-applies only the managed files and is
# idempotent, never touching package-owned files.

@testitem "scaffold + update (logic)" begin
    using Test
    using Pkg
    using EpiAwarePackageTools
    using EpiAwarePackageTools: STANDARD_README_SECTIONS
    using EpiAwarePackageTools: SCAFFOLD_TEMPLATES, _templates_dir,
        scaffold_inputs, update, scaffold_update,
        _ad_selected, _bench_selected, _backend_extension_files
    using Dates: year, now

    # Absolute native path of a scaffold destination, mirroring the scaffold's
    # own `_dest_path`. Destinations are written posix-style (`docs/make.jl`),
    # so `joinpath(dir, "docs/make.jl")` keeps the inner `/` and is a mixed
    # separator path on Windows, which never compares equal to the native path
    # the scaffold results report. Splitting on `/` gives the platform
    # separator, so these assertions mean the same thing on every OS.
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)

    # Build a minimal package root with a Project.toml so placeholder
    # substitution (name, authors) has values to resolve.
    function _fake_pkg(
            dir; name = "FakePkg",
            authors = "[\"Ada Lovelace\", \"FakeOrg contributors\"]"
        )
        write(
            joinpath(dir, "Project.toml"),
            "name = \"$name\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = $authors\n"
        )
        return dir
    end

    # A minimal README carrying the managed License badge for `label`, the
    # shape a declaration is read back from.
    function _badge_readme(label)
        return "# Wombat\n\n" *
            EpiAwarePackageTools._license_badge(label) * "\n"
    end

    # Set `dir`'s top-level `license` key, above any table header so it reads
    # as the package's own declaration rather than a key inside a table.
    function _declare_license(dir, id)
        path = joinpath(dir, "Project.toml")
        # A declaration already there is replaced, not shadowed.
        lines = filter(
            l -> !occursin(r"^\s*license\s*=", l), readlines(path)
        )
        at = findfirst(l -> startswith(strip(l), "["), lines)
        insert!(
            lines, at === nothing ? length(lines) + 1 : at,
            "license = \"$id\""
        )
        write(path, join(lines, "\n") * "\n")
        return path
    end

    # Actually `Pkg.instantiate` a generated environment in an isolated
    # subprocess (kit issue #59): file-presence and text-substitution checks
    # never prove an emitted Project.toml/[compat]/[sources] table actually
    # resolves, so a broken template can pass every check above and only
    # fail once a downstream adopter runs `Pkg.instantiate` for real. On
    # failure the resolve/install log is printed for diagnosis.
    function _env_instantiates(env::AbstractString)
        isfile(joinpath(env, "Project.toml")) || return false
        exe = joinpath(Sys.BINDIR, Base.julia_exename())
        out = IOBuffer()
        ok = try
            # Resolution/installation is what this proves; auto-precompiling
            # the resolved set adds minutes (the ad=true docs env now carries
            # the CairoMakie plotting stack for the AD-backends page) without
            # adding proof, so it is disabled for the subprocess.
            run(
                pipeline(
                    addenv(
                        `$exe --startup-file=no --history-file=no --project=$env
                     -e "using Pkg; Pkg.instantiate()"`,
                        "JULIA_PKG_PRECOMPILE_AUTO" => "0"
                    );
                    stdout = out, stderr = out
                )
            )
            true
        catch
            false
        end
        ok || println(
            stderr,
            "Pkg.instantiate failed for $env:\n", String(take!(out))
        )
        return ok
    end

    # The templates emitted for a given (`ad`, `benchmarks`) pair. AD/no-AD and
    # benchmark-gated variants writing to the same `dest` collapse to one entry.
    # The bulk of the suite exercises the full standard (ad = true,
    # benchmarks = true); the opt-in benchmark gating (on/off) is covered
    # separately in the `benchmarks_gating` testitem, so tests here scaffold
    # with `benchmarks = true` where they assert the benchmark surface.
    function _selected(ad, benchmarks)
        return [
            t
                for t in SCAFFOLD_TEMPLATES
                if _ad_selected(t, ad) && _bench_selected(t, benchmarks)
        ]
    end

    # The managed / package-owned destination paths for the full standard.
    const MANAGED_DESTS = [t.dest for t in _selected(true, true) if t.managed]
    const OWNED_DESTS = [t.dest for t in _selected(true, true) if !t.managed]

    @testset "scaffold + update" begin
        @testset "scaffold_update is a transitional alias for update (#294)" begin
            # Same generic function, not a wrapper -- so an already-qualified
            # caller (EpiAwarePackageTools.scaffold_update, or an explicit
            # `using EpiAwarePackageTools: scaffold_update`) keeps working
            # unchanged across the rename.
            @test scaffold_update === update
            mktempdir() do dir
                _fake_pkg(dir)
                scaffold(dir)
                res = scaffold_update(dir)
                @test res == update(dir)
            end
        end

        @testset "scaffold writes managed + owned" begin
            mktempdir() do dir
                _fake_pkg(dir)
                res = scaffold(dir; benchmarks = true)
                # Everything selected for the full standard is newly created;
                # nothing updated or preserved. (Variant pairs map to one dest.)
                @test length(res.created) == length(_selected(true, true))
                @test isempty(res.updated)
                @test isempty(res.preserved)
                for t in _selected(true, true)
                    @test isfile(joinpath(dir, t.dest))
                end
            end
        end

        @testset "managed CI callers + test infra present" begin
            mktempdir() do dir
                _fake_pkg(dir)
                scaffold(dir; benchmarks = true)
                # A representative slice of the managed infra.
                for f in (
                        ".github/workflows/test.yaml",
                        ".github/workflows/document.yaml",
                        ".github/dependabot.yml",
                        "test/package/quality.jl",
                        "test/jet/runtests.jl",
                        "test/formatter/runtests.jl",
                        "test/ad/setup.jl",
                        "test/ad/runtests.jl",
                        "benchmark/run.jl",
                        "benchmark/compare.jl",
                    )
                    @test isfile(joinpath(dir, f))
                end
                # CI callers invoke the org reusables; `{{ORG}}` defaults to
                # EpiAware (no Project.toml org field), so the slug is filled.
                test_yaml = read(
                    _dest(dir, ".github/workflows/test.yaml"),
                    String
                )
                @test occursin(
                    "EpiAware/.github/.github/workflows/tests.yml",
                    test_yaml
                )
                @test occursin("downgrade.yml", test_yaml)
                @test !occursin("{{ORG}}", test_yaml)

                # Every managed workflow + dependabot + CODEOWNERS
                # self-identifies with the managed-by header so an adopter never
                # edits it by hand.
                hdr = "MANAGED by EpiAwarePackageTools.scaffold"
                for f in (
                        ".github/workflows/test.yaml",
                        ".github/workflows/ad.yaml",
                        ".github/workflows/document.yaml",
                        ".github/workflows/downstream.yaml",
                        ".github/workflows/pre-commit.yaml",
                        ".github/workflows/TagBot.yaml",
                        ".github/workflows/docpreviewcleanup.yaml",
                        ".github/workflows/cancel-on-close.yaml",
                        ".github/workflows/registrability.yaml",
                        ".github/workflows/release-nudge.yaml",
                        ".github/workflows/try-this-pr.yaml",
                        ".github/dependabot.yml", ".github/CODEOWNERS",
                        "codecov.yml", ".pre-commit-config.yaml",
                        "Taskfile.yml",
                    )
                    @test occursin(
                        hdr,
                        read(joinpath(dir, f), String)
                    )
                end
                # The org-standard bot/dev-experience callers are managed and
                # parameterised (no repo-specific literal left hardcoded).
                tpr = read(
                    _dest(dir, ".github/workflows/try-this-pr.yaml"),
                    String
                )
                @test occursin("github.com/EpiAware/FakePkg.jl", tpr)
                @test occursin("using FakePkg", tpr)
                # No kit placeholder remains (GitHub `${{ }}` expressions stay).
                @test !occursin(r"\{\{[A-Z_]+\}\}", tpr)
                coc = read(
                    _dest(dir, ".github/workflows/cancel-on-close.yaml"),
                    String
                )
                @test occursin(
                    "EpiAware/.github/.github/workflows/cancel-on-close.yml",
                    coc
                )
                # The registrability caller invokes the org reusable, pins it
                # by SHA (like the other callers, so Dependabot can bump it),
                # and triggers only on a Project.toml change / dispatch / main.
                reg = read(
                    joinpath(dir, ".github/workflows/registrability.yaml"),
                    String
                )
                @test occursin(
                    "EpiAware/.github/.github/workflows/registrability.yml@",
                    reg
                )
                @test occursin("workflow_dispatch", reg)
                @test occursin("'Project.toml'", reg)
                @test !occursin("{{ORG}}", reg)
                # The release-nudge caller invokes the org reusable, pins
                # it by SHA (like the other callers), runs on a weekly
                # schedule plus `workflow_dispatch`, and leaves no
                # repo-specific placeholder unfilled.
                rn = read(
                    joinpath(dir, ".github/workflows/release-nudge.yaml"),
                    String
                )
                @test occursin(
                    "EpiAware/.github/.github/workflows/release-nudge.yml@",
                    rn
                )
                @test occursin("workflow_dispatch", rn)
                @test occursin(r"cron: '\d+ \d+ \* \* \d+'", rn)
                @test !occursin("{{ORG}}", rn)
                # The single test caller collects and uploads coverage from
                # its own ubuntu leg rather than a separate coverage caller
                # running the whole suite a second time.
                @test occursin("upload_coverage: true", test_yaml)
                @test !occursin("upload_coverage: false", test_yaml)
                @test !isfile(_dest(dir, ".github/workflows/codecoverage.yaml"))
            end
        end

        @testset "a bare update keeps the committed AD choice" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "NoAD")
                scaffold(dir; ad = false)
                update(dir)
                @test !isfile(_dest(dir, ".github/workflows/ad.yaml"))
                @test !isdir(joinpath(dir, "test", "ad"))
            end
            mktempdir() do dir
                _fake_pkg(dir; name = "WithAD")
                scaffold(dir)
                update(dir)
                @test isfile(_dest(dir, ".github/workflows/ad.yaml"))
            end
        end

        @testset "formatter version is single-sourced (#114)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "FmtPkg")
                scaffold(dir; ad = false)
                ver = EpiAwarePackageTools._RUNIC_VERSION
                prerev = EpiAwarePackageTools._RUNIC_PRE_COMMIT_REV
                # The standard holds Runic to a floor, not an exact pin: an
                # exact pin has to move in lockstep across every file that
                # names it in every repo, and drifted apart in practice.
                @test occursin(r"^\d+(\.\d+)?$", ver)
                # The pre-commit CI caller passes the Runic bound to
                # `runic-check.yml`, which greps the local
                # `.pre-commit-config.yaml` for the literal string
                # `Runic@<runic_version>` rather than installing its own.
                pc = read(
                    _dest(dir, ".github/workflows/pre-commit.yaml"),
                    String
                )
                @test occursin("runic_version: '$ver'", pc)
                # No kit placeholder remains (GitHub `${{ }}` expressions stay).
                @test !occursin(r"\{\{[A-Z_]+\}\}", pc)
                # The local pre-commit hook `additional_dependencies` spec,
                # the `runic-pre-commit` hook `rev`, and the isolated
                # formatter env compat bound all agree with the same single
                # sources.
                cfg = read(joinpath(dir, ".pre-commit-config.yaml"), String)
                @test occursin("rev: $prerev", cfg)
                @test occursin("additional_dependencies: ['Runic@$ver']", cfg)
                # The merge-conflict check runs on every commit, not only
                # mid-merge (`--assume-in-merge`), and the diff3 base marker the
                # stock hook misses is forbidden explicitly — the two halves of
                # the gap that let a marker reach CI on #250 (#251).
                @test occursin("--assume-in-merge", cfg)
                @test occursin("forbid-diff3-base-marker", cfg)
                fmt = read(_dest(dir, "test/formatter/Project.toml"), String)
                @test occursin("Runic = \"$ver\"", fmt)
                # A caret bound, so the environment floats above the floor.
                @test !occursin("Runic = \"=", fmt)
                @test !occursin("{{", fmt)
                # Formatting runs only in test/formatter, so the shared test
                # environment carries no second Runic pin.
                tp = read(_dest(dir, "test/Project.toml"), String)
                @test !occursin("Runic", tp)
                @test !occursin("{{", tp)
            end
        end

        @testset "P0 runnability files present" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                # The pre-commit baseline, codecov flags, ad CI caller, and the
                # isolated-env manifests the managed runners need.
                for f in (
                        ".secrets.baseline", "codecov.yml",
                        ".github/workflows/ad.yaml",
                        "test/Project.toml", "test/jet/Project.toml",
                        "test/formatter/Project.toml", "test/ad/Project.toml",
                        "test/ADFixtures/Project.toml",
                        "test/ADFixtures/src/ADFixtures.jl",
                    )
                    @test isfile(joinpath(dir, f))
                end
                # codecov has the unit + ad-* flags; ad caller invokes the
                # reusable.
                cov = read(joinpath(dir, "codecov.yml"), String)
                @test occursin("ad-forwarddiff", cov)
                @test occursin("carryforward", cov)
                # The ad=true codecov gates status until every flag upload lands
                # (unit + seven AD backends = eight), parameterised by backend
                # count.
                @test occursin("after_n_builds: 8", cov)
                @test occursin("wait_for_ci: true", cov)
                @test occursin("target: auto", cov)
                @test !occursin("{{", cov)
                adyaml = read(_dest(dir, ".github/workflows/ad.yaml"), String)
                @test occursin(
                    "EpiAware/.github/.github/workflows/ad.yml",
                    adyaml
                )
                # Docs-only changes skip the heavy 7-backend AD sweep on both
                # push and pull_request (a mixed docs+src PR still runs it).
                @test count("paths-ignore:", adyaml) == 2
                @test occursin("'docs/**'", adyaml)
                @test occursin("'**/*.md'", adyaml)
                @test occursin("'LICENSE'", adyaml)

                # The seeded ADFixtures registry and the AD env agree on its
                # UUID.
                reg = read(_dest(dir, "test/ADFixtures/Project.toml"), String)
                adenv = read(_dest(dir, "test/ad/Project.toml"), String)
                m = match(r"uuid = \"([^\"]+)\"", reg)
                @test m !== nothing
                @test occursin("ADFixtures = \"$(m.captures[1])\"", adenv)
                @test !occursin("{{ADFIXTURES_UUID}}", reg)
                # Every dependency of the AD environments is bounded, so
                # Dependabot widens a bound rather than inventing a patch floor.
                for (f, txt) in (("ADFixtures", reg), ("ad", adenv))
                    toml = Pkg.TOML.parse(txt)
                    unbounded = setdiff(
                        keys(toml["deps"]), keys(toml["compat"]),
                        ("ADFixtures", "Wombat")
                    )
                    @test isempty(unbounded)
                end
                @test occursin("Mooncake = \"0.5\"", adenv)
                # The jet env references the package by name + UUID.
                jetenv = read(_dest(dir, "test/jet/Project.toml"), String)
                @test occursin(
                    "Wombat = \"00000000-0000-0000-0000-000000000000\"",
                    jetenv
                )
            end
        end

        @testset "main/AD test-env templates are is_kit-aware, like the JET env (#60)" begin
            # `test/Project.toml` (+ `.noad.toml`) and `test/ad/Project.toml`
            # hardcoded an EpiAwarePackageTools `[deps]`/`[sources]` entry with
            # no `is_kit` switch, unlike the JET env (`KIT_DEP_LINE`/
            # `KIT_COMPAT_LINE`). Scaffolding the kit onto itself would then
            # render `EpiAwarePackageTools = "<uuid>"` twice in `[deps]` (once
            # from the hardcoded line, once from `{{PACKAGE}}`) — a duplicate
            # TOML key — and a self-referential `[compat]` bound on the very
            # package the env path-pins. These templates now share the same
            # `is_kit` placeholders as the JET env.
            mktempdir() do dir
                _fake_pkg(dir; name = EpiAwarePackageTools.KIT_NAME)
                scaffold(dir; ad = true)
                for f in ("test/Project.toml", "test/ad/Project.toml")
                    path = joinpath(dir, f)
                    txt = read(path, String)
                    @test !occursin("rev = \"main\"", txt)
                    @test !occursin("{{KIT_DEP_LINE}}", txt)
                    @test !occursin("{{KIT_COMPAT_LINE}}", txt)
                    @test !occursin("{{AD_ENV_COMPAT_SECTION}}", txt)
                    # The kit never bounds itself in its own environments.
                    @test !occursin(
                        "$(EpiAwarePackageTools.KIT_NAME) = " *
                            "\"$(EpiAwarePackageTools.KIT_COMPAT)\"", txt
                    )
                    # Valid TOML: a duplicate `EpiAwarePackageTools` [deps] key
                    # (the pre-#60 bug — the hardcoded line plus `{{PACKAGE}}`
                    # both resolving to the kit's own name) is a parse error.
                    parsed = try
                        Pkg.TOML.parsefile(path)
                    catch err
                        err
                    end
                    @test parsed isa AbstractDict
                end
            end
            # A normal (non-kit) adopter is unaffected: it still gets the kit
            # dep, now bounded in `[compat]` rather than git-pinned (#361).
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = true)
                for f in ("test/Project.toml", "test/ad/Project.toml")
                    path = joinpath(dir, f)
                    txt = read(path, String)
                    @test !occursin("rev = \"main\"", txt)
                    @test occursin(
                        "$(EpiAwarePackageTools.KIT_NAME) = " *
                            "\"$(EpiAwarePackageTools.KIT_UUID)\"", txt
                    )
                    @test occursin(
                        "$(EpiAwarePackageTools.KIT_NAME) = " *
                            "\"$(EpiAwarePackageTools.KIT_COMPAT)\"", txt
                    )
                    @test Pkg.TOML.parsefile(path) isa AbstractDict
                end
            end
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = false)
                path = _dest(dir, "test/Project.toml")
                txt = read(path, String)
                @test !occursin("rev = \"main\"", txt)
                @test occursin(
                    "$(EpiAwarePackageTools.KIT_NAME) = " *
                        "\"$(EpiAwarePackageTools.KIT_COMPAT)\"", txt
                )
                @test Pkg.TOML.parsefile(path) isa AbstractDict
            end
        end

        @testset "DocumenterVitepress docs setup present + parameterised" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                # The standard org docs build (Documenter +
                # DocumenterVitepress).
                for f in (
                        "docs/make.jl", "docs/Project.toml", "docs/pages.jl",
                        "docs/package.json", "docs/versions.js",
                        "docs/src/.vitepress/config.mts",
                        "docs/src/.vitepress/theme/index.ts",
                        "docs/src/.vitepress/theme/style.css",
                        "docs/src/components/VersionPicker.vue",
                        # The GitHub-stars navbar widget + its star-count
                        # loader.
                        "docs/src/components/StarUs.vue",
                        "docs/src/components/stargazers.data.ts",
                        # The Tutorials overview, the authored quickstart
                        # (#569).
                        "docs/src/tutorials/index.md",
                    )
                    @test isfile(joinpath(dir, f))
                end
                # The stars widget targets the adopting repo (no owner/repo
                # hardcoded) and its theme + package.json wiring is present.
                star = read(
                    _dest(dir, "docs/src/components/StarUs.vue"),
                    String
                )
                @test occursin("github.com/EpiAware/Wombat.jl", star)
                @test !occursin("{{REPO}}", star)
                data_ts = read(
                    _dest(dir, "docs/src/components/stargazers.data.ts"),
                    String
                )
                @test occursin("EpiAware/Wombat.jl", data_ts)
                theme = read(
                    _dest(dir, "docs/src/.vitepress/theme/index.ts"), String
                )
                @test occursin("StarUs", theme)
                # Without these, displayed maths is not centred and a citation
                # has no hover preview.
                @test occursin("import 'virtual:mathjax-styles.css'", theme)
                for marker in ("IMPORTS", "REGISTRATIONS")
                    line = "// __DV_PLUGIN_COMPONENT_$(marker)__"
                    @test occursin(line, theme)
                end
                @test occursin(
                    "d3-format",
                    read(_dest(dir, "docs/package.json"), String)
                )
                # The quickstart is authored, package-owned, and substituted
                # (no unresolved placeholders). It does not repeat the install
                # instructions the README-derived home page already carries
                # (#194), and it points at the kit's site rather than a seeded
                # copy of the kit's docs.
                gs = read(
                    _dest(dir, "docs/src/tutorials/index.md"),
                    String
                )
                @test occursin("@id tutorials", gs)
                @test occursin("using Wombat", gs)
                @test !occursin("Pkg.add(\"Wombat\")", gs)
                @test !occursin("## Installation", gs)
                @test occursin("epiawarepackagetools.epiaware.org", gs)
                @test !occursin("{{", gs)
                # One sentence per line, none wrapped, and no mention of
                # GitHub Discussions, which the org does not use.
                @test !occursin("discussion", lowercase(gs))
                for line in split(gs, '\n')
                    isempty(line) || startswith(line, "#") ||
                        startswith(line, "```") || startswith(line, "using ") ||
                        @test endswith(line, r"[.)_]")
                end
                # The nav opens Tutorials with the overview (#569).
                pgs = read(_dest(dir, "docs/pages.jl"), String)
                @test occursin("\"Overview\" => \"tutorials/index.md\"", pgs)
                # Kit meta-docs (customising the generated site, infrastructure
                # and template sync) describe the kit, not the adopting package,
                # so they are neither seeded nor navigated to (#194).
                for f in (
                        "docs/src/how-to/customising.md",
                        "docs/src/explanation/infrastructure.md",
                    )
                    @test !ispath(joinpath(dir, f))
                end
                @test !occursin("customising.md", pgs)
                @test !occursin("infrastructure.md", pgs)
                # make.jl is a thin caller into the kit's DocsBuild machinery
                # (DocumenterVitepress/Literate/makedocs all live in the kit
                # now), and is fully substituted.
                mk = read(_dest(dir, "docs/make.jl"), String)
                @test occursin("using EpiAwarePackageTools", mk)
                @test occursin("build_docs(", mk)
                @test occursin("using Wombat", mk)
                @test occursin("EpiAware/Wombat.jl", mk)
                @test !occursin("makedocs", mk)
                # Default docs hosting is project-pages: deploy_url = nothing
                # (no custom subdomain), so DocumenterVitepress derives the base
                # from the repo name and the site needs no DNS.
                @test occursin("deploy_url = nothing", mk)
                @test !occursin("wombat.epiaware.org", mk)
                @test !occursin("Documenter.HTML", mk)
                @test !occursin("{{", mk)
                # The docs env depends on DocumenterVitepress with compat.
                dp = read(_dest(dir, "docs/Project.toml"), String)
                @test occursin("DocumenterVitepress", dp)
                @test occursin("Wombat = \"00000000", dp)
                @test !occursin("{{", dp)
                # make.jl does `using EpiAwarePackageTools`, so the docs env
                # must carry the kit as a dep with a registry bound, or the
                # docs build fails with "package not found" (#115, #361).
                @test occursin(
                    "EpiAwarePackageTools = \"7aaea248", dp
                )
                @test occursin(
                    "EpiAwarePackageTools = " *
                        "\"$(EpiAwarePackageTools.KIT_COMPAT)\"", dp
                )
                @test !occursin("rev = \"main\"", dp)
                # The VitePress config keeps the DocumenterVitepress markers and
                # points social links at the package repo.
                cfg = read(
                    _dest(dir, "docs/src/.vitepress/config.mts"),
                    String
                )
                @test occursin("REPLACE_ME_DOCUMENTER_VITEPRESS", cfg)
                @test occursin("github.com/EpiAware/Wombat.jl", cfg)
                @test !occursin("{{", cfg)
                # Every sidebar group starts folded: the groups
                # DocumenterVitepress writes open are closed once the sidebar
                # is in place, and the markers are still filled first.
                @test occursin("collapsed: true", cfg)
                @test occursin("foldSidebar(config.themeConfig!.sidebar)", cfg)
                marker = "sidebar: 'REPLACE_ME_DOCUMENTER_VITEPRESS'"
                @test occursin(marker, cfg)
                # The node deps pin vitepress + DocumenterVitepress plugins.
                pj = read(_dest(dir, "docs/package.json"), String)
                @test occursin("vitepress", pj)
            end
        end

        @testset "every seeded nav entry resolves to a page (#194)" begin
            # The nav used to point at `getting-started/customising.md`, a page
            # the scaffold never wrote: a fresh adopter's docs build started
            # with a dead nav entry and a dangling `@ref`. Hold the seeded nav
            # to pages the package writes or `make.jl` generates, for both the
            # AD and no-AD navs.
            generated = [
                "index.md", "lib/public.md", "lib/internals.md",
                "benchmarks/over-time.md", "release-notes.md",
            ]
            for ad in (true, false)
                mktempdir() do dir
                    _fake_pkg(dir; name = "Wombat")
                    scaffold(dir; ad = ad, benchmarks = true)
                    src = joinpath(dir, "docs", "src")
                    pgs = read(_dest(dir, "docs/pages.jl"), String)
                    targets = [
                        String(m.captures[1])
                            for m in eachmatch(r"\"([^\"]+\.md)\"", pgs)
                    ]
                    @test !isempty(targets)
                    for t in targets
                        t in generated && continue
                        # A Literate page is written as its `.jl` source and
                        # rendered to `.md` at build time.
                        @test isfile(joinpath(src, t)) ||
                            isfile(joinpath(src, replace(t, r"\.md$" => ".jl")))
                    end
                end
            end
        end

        @testset "docs_subdomain opts into a custom subdomain deploy" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                # `true` selects the conventional <pkg>.epiaware.org host.
                scaffold(dir; docs_subdomain = true)
                mk = read(_dest(dir, "docs/make.jl"), String)
                # deploy_url carries an https:// scheme so DocumenterVitepress
                # builds a root base (a scheme-less host is baked into the base
                # and 404s every asset).
                @test occursin(
                    "deploy_url = \"https://wombat.epiaware.org\"", mk
                )
                @test !occursin("deploy_url = nothing", mk)
                @test !occursin("{{", mk)
                txt = read(joinpath(dir, "README.md"), String)
                # Badges link the bare host (no scheme baked into the path).
                @test occursin("wombat.epiaware.org/stable/", txt)
                @test occursin("wombat.epiaware.org/dev/", txt)
                @test !occursin("epiaware.org/Wombat.jl/stable/", txt)
            end
        end

        @testset "docs_subdomain accepts a bespoke host string" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; docs_subdomain = "docs.example.org")
                mk = read(_dest(dir, "docs/make.jl"), String)
                @test occursin(
                    "deploy_url = \"https://docs.example.org\"", mk
                )
                txt = read(joinpath(dir, "README.md"), String)
                @test occursin("docs.example.org/stable/", txt)
            end
        end

        @testset "managed docs/quality tolerate unseeded config (#163)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                # Simulate an adopter predating the build_docs / readme-field
                # migrations: the package-owned config is absent, but update()
                # (managed_only) re-emits the managed make.jl/quality.jl.
                rm(_dest(dir, "docs/docs_config.jl"))
                rm(_dest(dir, "docs/pages.jl"))
                res = update(dir)
                # `docs/pages.jl` self-heals: managed (unlike docs_config.jl,
                # which stays absent -- managed_only skips package-owned
                # templates), so a missing one is written fresh rather than
                # left for a full `scaffold` re-run (#170/#328/#354).
                @test res.pages == :created
                @test isfile(_dest(dir, "docs/pages.jl"))
                # Removed again so the guarded-fallback prelude below still
                # exercises the "both configs absent" path it is named for.
                rm(_dest(dir, "docs/pages.jl"))
                # make.jl no longer hard-includes the missing config; the
                # include is guarded and pages falls back to a default.
                mk = read(_dest(dir, "docs/make.jl"), String)
                @test occursin("isfile(joinpath(@__DIR__, _f))", mk)
                @test !occursin("\ninclude(\"docs_config.jl\")", mk)
                @test !occursin("\ninclude(\"pages.jl\")", mk)
                @test occursin("_cfg(:pages,", mk)
                # The guarded prelude actually loads with the config absent and
                # returns defaults rather than erroring on the missing files.
                prelude = joinpath(dir, "docs", "_prelude163.jl")
                write(
                    prelude,
                    "for _f in (\"pages.jl\", \"docs_config.jl\")\n" *
                        "    isfile(joinpath(@__DIR__, _f)) &&\n" *
                        "        include(joinpath(@__DIR__, _f))\n" *
                        "end\n" *
                        "_cfg(sym, default) = isdefined(@__MODULE__, sym) ?\n" *
                        "                     getfield(@__MODULE__, sym) : " *
                        "default\n"
                )
                m = Module()
                Base.include(m, prelude)
                @test Base.invokelatest(
                    getproperty(m, :_cfg), :pages, ["Home" => "index.md"]
                ) ==
                    ["Home" => "index.md"]
                # quality.jl defaults a missing QA_CONFIG.readme field.
                ql = read(_dest(dir, "test/package/quality.jl"), String)
                @test occursin("hasproperty(QA_CONFIG, :readme)", ql)
            end
        end

        @testset "quality.jl runs formatting in the isolated formatter env (#321)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                # The formatting testitem must pass the pinned formatter
                # environment through, or Runic resolves from the shared
                # (unpinned) test environment and floats with the CI Julia
                # in use rather than the exact pin (#321).
                ql = read(_dest(dir, "test/package/quality.jl"), String)
                @test occursin("test_formatting(QA_CONFIG.mod; env = env)", ql)
                @test occursin("hasproperty(QA_CONFIG, :formatter_env)", ql)
                cfg = read(_dest(dir, "test/package/qa_config.jl"), String)
                @test occursin(
                    "formatter_env = joinpath(@__DIR__, \"..\", \"formatter\")",
                    cfg
                )

                # An adopter's pre-existing qa_config.jl (package-owned, never
                # re-applied by `update`) can predate the `formatter_env` key.
                # The guard must default to the isolated `test/formatter`
                # environment, without warning, rather than erroring on the
                # missing field or falling back to the shared environment's
                # floating Runic version (#321, #519).
                lines = split(ql, "\n")
                i = findfirst(l -> occursin("env = if hasproperty", l), lines)
                j = findfirst(
                    l -> occursin(
                        "test_formatting(QA_CONFIG.mod; env = env)",
                        l
                    ), lines
                )
                prelude = joinpath(dir, "test", "package", "_prelude321.jl")
                write(
                    prelude,
                    "const QA_CONFIG = (; mod = Base)\n" *
                        join(lines[i:(j - 1)], "\n") * "\n"
                )
                m = Module()
                @test_logs Base.include(m, prelude)
                env = Base.invokelatest(getproperty, m, :env)
                @test basename(env) == "formatter"
            end
        end

        @testset "guarded config fallbacks warn when they engage (#188)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                # The docs fallback is loud: a bad sync that drops `pages.jl`
                # must not publish a Home-only nav from a green docs build.
                mk = read(_dest(dir, "docs/make.jl"), String)
                @test occursin("@warn", mk)
                # The QA fallback is loud too: a typoed `readme` key must not
                # silently revert to the repo-root defaults.
                ql = read(_dest(dir, "test/package/quality.jl"), String)
                @test occursin("@warn", ql)

                # The docs guard actually warns (and still returns the
                # default) when the package-owned config is absent.
                rm(_dest(dir, "docs/pages.jl"))
                rm(_dest(dir, "docs/docs_config.jl"))
                lines = split(mk, "\n")
                i = findfirst(l -> occursin("for _f in (", l), lines)
                j = findfirst(
                    l -> occursin("getfield(@__MODULE__, sym)", l), lines
                )
                prelude = joinpath(dir, "docs", "_prelude188.jl")
                write(prelude, join(lines[i:j], "\n") * "\n")
                m = Module()
                @test_logs (:warn,) (:warn,) match_mode = :any Base.include(
                    m, prelude
                )
                @test Base.invokelatest(
                    getproperty(m, :_cfg), :pages, ["Home" => "index.md"]
                ) ==
                    ["Home" => "index.md"]
            end
        end

        @testset "update preserves docs_subdomain without re-passing it (#123)" begin
            # A subdomain-hosted package is not reverted to project-pages when a
            # resync (the scheduled template-sync's `update`) omits the kwarg.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; docs_subdomain = true)
                mk = _dest(dir, "docs/make.jl")
                @test occursin(
                    "deploy_url = \"https://wombat.epiaware.org\"",
                    read(mk, String)
                )
                # The common maintenance call: no docs_subdomain kwarg. The
                # scheme form round-trips (read back as a bare host, re-emitted
                # with the scheme), so a resync neither reverts to project-pages
                # nor churns the literal.
                update(dir)
                @test occursin(
                    "deploy_url = \"https://wombat.epiaware.org\"",
                    read(mk, String)
                )
                @test !occursin("deploy_url = nothing", read(mk, String))
                # The README badges stay on the subdomain host too.
                @test occursin(
                    "wombat.epiaware.org/stable/",
                    read(joinpath(dir, "README.md"), String)
                )
            end
            # A project-pages package stays project-pages across a resync.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)  # default: project-pages
                mk = _dest(dir, "docs/make.jl")
                @test occursin("deploy_url = nothing", read(mk, String))
                update(dir)
                @test occursin("deploy_url = nothing", read(mk, String))
            end
        end

        @testset "_detect_docs_subdomain reads the committed deploy_url" begin
            using EpiAwarePackageTools: _detect_docs_subdomain
            mktempdir() do dir
                # No docs/make.jl yet -> :missing (fall back to the default).
                @test _detect_docs_subdomain(dir) === :missing
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; docs_subdomain = "docs.example.org")
                @test _detect_docs_subdomain(dir) == "docs.example.org"
            end
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)  # project-pages
                @test _detect_docs_subdomain(dir) === nothing
            end
            # A committed scheme-carrying deploy_url reads back as the bare host
            # (so badges and re-emission stay scheme-free / single-scheme).
            mktempdir() do dir
                mkpath(joinpath(dir, "docs"))
                write(
                    joinpath(dir, "docs", "make.jl"),
                    "build_docs(Foo; " *
                        "deploy_url = \"https://docs.example.org\")\n"
                )
                @test _detect_docs_subdomain(dir) == "docs.example.org"
            end
        end

        @testset "update heals a scheme-less deploy_url (DVP base)" begin
            # An older bare-host `deploy_url` builds a `/<host>/dev/` base that
            # 404s every asset; a resync must rewrite it to the `https://` form
            # that yields a root base.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; docs_subdomain = true)
                mk = _dest(dir, "docs/make.jl")
                # Simulate a repo carrying the old scheme-less literal.
                old = replace(
                    read(mk, String),
                    "deploy_url = \"https://wombat.epiaware.org\"" => "deploy_url = \"wombat.epiaware.org\""
                )
                write(mk, old)
                @test occursin(
                    "deploy_url = \"wombat.epiaware.org\"",
                    read(mk, String)
                )
                update(dir)  # no docs_subdomain kwarg
                @test occursin(
                    "deploy_url = \"https://wombat.epiaware.org\"",
                    read(mk, String)
                )
                @test !occursin(
                    "deploy_url = \"wombat.epiaware.org\",",
                    read(mk, String)
                )
            end
        end

        @testset "recovers the subdomain from a gh-pages CNAME" begin
            using EpiAwarePackageTools: _detect_docs_subdomain, _gh_pages_cname
            _run(dir, cmd) = run(Cmd(cmd; dir = dir))
            mktempdir() do dir
                mkpath(joinpath(dir, "docs"))
                # Project-pages make.jl (`deploy_url = nothing`) in a git repo.
                write(
                    joinpath(dir, "docs", "make.jl"),
                    "build_docs(Foo; deploy_url = nothing)\n"
                )
                _run(dir, `git init -q -b main`)
                _run(dir, `git config user.email t@t.t`)
                _run(dir, `git config user.name t`)
                _run(dir, `git add -A`)
                _run(dir, `git commit -qm init`)
                # No gh-pages CNAME yet -> genuine project-pages, unchanged.
                @test _gh_pages_cname(dir) === nothing
                @test _detect_docs_subdomain(dir) === nothing
                # A Pages custom domain set out of band writes a gh-pages CNAME.
                _run(dir, `git checkout -q --orphan gh-pages`)
                _run(dir, `git reset -q`)
                write(joinpath(dir, "CNAME"), "wombat.example.org\n")
                _run(dir, `git add CNAME`)
                _run(dir, `git commit -qm cname`)
                # `_gh_pages_cname` reads `git show gh-pages:CNAME` and
                # `_detect_docs_subdomain` reads docs/make.jl off disk, so
                # neither needs a particular branch checked out.
                # deploy_url is still `nothing`, but the CNAME now heals the
                # subdomain so the drifted base does not ship a CSS-less site.
                @test _gh_pages_cname(dir) == "wombat.example.org"
                @test _detect_docs_subdomain(dir) == "wombat.example.org"
            end
        end

        @testset "_detect_doi recovers a committed DOI badge (#161)" begin
            using EpiAwarePackageTools: _detect_doi
            # No README yet -> nothing/nothing (a never-configured repo).
            mktempdir() do dir
                @test _detect_doi(dir) === (nothing, nothing)
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)  # no doi passed -> no DOI badge
                @test _detect_doi(dir) === (nothing, nothing)
            end
            # A DOI-bearing README reads back the (doi, zenodo_badge) pair.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(
                    dir; doi = "10.5281/zenodo.18474651",
                    zenodo_badge = "862539324"
                )
                @test _detect_doi(dir) ==
                    ("10.5281/zenodo.18474651", "862539324")
            end
        end

        @testset "update preserves an adopter's DOI badge (#161)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(
                    dir; doi = "10.5281/zenodo.18474651",
                    zenodo_badge = "862539324"
                )
                txt = read(joinpath(dir, "README.md"), String)
                @test occursin("zenodo.org/badge/862539324.svg", txt)
                # A bare update (as the scheduled template-sync runs) must not
                # strip the DOI badge.
                update(dir)
                txt2 = read(joinpath(dir, "README.md"), String)
                @test occursin("zenodo.org/badge/862539324.svg", txt2)
                @test occursin("doi.org/10.5281/zenodo.18474651", txt2)
            end
        end

        @testset "kit dogfoods its own subdomain by default" begin
            mktempdir() do dir
                # The kit's own subdomain is DNS-wired, so with no explicit
                # choice the kit (and only the kit) defaults to it.
                _fake_pkg(dir; name = "EpiAwarePackageTools")
                inp = scaffold_inputs(dir)
                @test inp.DOCS_DEPLOY_URL ==
                    "\"https://epiawarepackagetools.epiaware.org\""
                @test inp.DOCS_URL == "epiawarepackagetools.epiaware.org"
                # An explicit opt-out still wins, even for the kit.
                inp2 = scaffold_inputs(dir; docs_subdomain = false)
                @test inp2.DOCS_DEPLOY_URL == "nothing"
                @test inp2.DOCS_URL == "epiaware.org/EpiAwarePackageTools.jl"
            end
        end

        @testset ".gitignore present and ignores Manifest + docs build" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                gi = joinpath(dir, ".gitignore")
                @test isfile(gi)
                txt = read(gi, String)
                @test occursin("Manifest.toml", txt)
                @test occursin("docs/build", txt)
                @test occursin("docs/node_modules", txt)
                # Both worktree layouts: the sibling `worktree-*` glob and the
                # nested `worktrees/<name>/` convention these repos actually use
                # (#247), so a live worktree is never one `git add -A` from
                # being committed.
                @test occursin("worktree-*", txt)
                @test occursin(r"(?m)^worktrees/\s*$", txt)
                # Generated docs pages: the release-notes page is generic; a
                # rendered tutorial page is ignored by its own path (#569), so
                # no glob reaches the authored pages, and a fresh package has
                # none registered.
                @test occursin("docs/src/release-notes.md", txt)
                @test !occursin("*.md", txt)
                @test !occursin("docs/src/tutorials", txt)
                # The benchmark-history page's Plots.jl chart (#114) is also
                # generated by docs/make.jl and must not be committed. It is
                # written beside that page (`joinpath(dirname(dest),
                # "overall_trend.png")`), so moving the page under
                # `docs/src/benchmarks/` moved the chart with it (#299/#305).
                @test occursin(
                    "docs/src/benchmarks/overall_trend.png", txt
                )
                @test !occursin("{{", txt)
            end
        end

        @testset ".gitignore tutorial ignores track TUTORIALS_SUBDIR" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                # docs_config.jl is package-owned; register tutorials (one in
                # a sub-folder), rewrite TUTORIALS_SUBDIR and re-run update —
                # the managed .gitignore names each rendered page under it.
                cfg = joinpath(dir, "docs", "docs_config.jl")
                write(
                    cfg,
                    replace(
                        read(cfg, String),
                        "const TUTORIALS_SUBDIR = \"tutorials\"" =>
                            "const TUTORIALS_SUBDIR = \"how-to/walkthroughs\"",
                        "const LIGHT_TUTORIALS = String[]" =>
                            "const LIGHT_TUTORIALS = [\"intro.jl\"]",
                        "const HEAVY_TUTORIALS = String[]" =>
                            "const HEAVY_TUTORIALS = [\"fits/mcmc.jl\"]"
                    )
                )
                update(dir)
                txt = read(joinpath(dir, ".gitignore"), String)
                @test occursin(
                    "\ndocs/src/how-to/walkthroughs/fits/mcmc.md\n" *
                        "docs/src/how-to/walkthroughs/intro.md\n", txt
                )
                # The AD-comparison report is ignored by its own path, and a
                # package's own benchmark pages are not.
                @test occursin("\ndocs/src/benchmarks/ad-comparison.md\n", txt)
                @test !occursin("docs/src/benchmarks/*.md", txt)
                @test !occursin("{{", txt)
            end
        end

        @testset ".gitignore package-owned tail survives update (#65)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                res = scaffold(dir)
                @test res.gitignore === :created
                gi = joinpath(dir, ".gitignore")
                # A package adds its own ignore rule after the managed block.
                keep = "!docs/src/getting-started/tutorials/data/**"
                write(
                    gi, read(
                        gi,
                        String
                    ) * "\n# Keep bundled data.\n" * keep * "\n"
                )
                res2 = update(dir)
                @test res2.gitignore === :refreshed
                txt = read(gi, String)
                @test occursin(keep, txt)
                # The managed block is still correctly refreshed alongside it.
                @test occursin("Manifest.toml", txt)
                # A further no-op update changes nothing (idempotent with a
                # package-owned tail present).
                before = read(gi, String)
                res3 = update(dir)
                @test res3.gitignore === :refreshed
                @test read(gi, String) == before
            end
        end

        @testset ".gitignore legacy (marker-less) file migrates without data loss" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                # Simulate a pre-fix kit version: a flat, marker-less .gitignore
                # with a package-owned keep-rule mixed into the managed copy
                # (the real CensoredDistributions.jl#65 scenario).
                keep = "!docs/src/getting-started/tutorials/data/**"
                write(
                    joinpath(dir, ".gitignore"),
                    "# MANAGED by EpiAwarePackageTools.scaffold — do not " *
                        "edit by hand.\n" *
                        "Manifest.toml\n" *
                        "docs/src/release-notes.md\n" *
                        "docs/src/getting-started/tutorials/*.md\n" *
                        "# Keep the bundled tutorial data (redistributed " *
                        "with the docs).\n" *
                        keep * "\n"
                )
                res = update(dir)
                @test res.gitignore === :injected
                txt = read(joinpath(dir, ".gitignore"), String)
                @test occursin(keep, txt)
                @test occursin("# managed:start", txt)
                @test occursin("# managed:end", txt)
                # Idempotent once markers exist.
                before = txt
                update(dir)
                @test read(joinpath(dir, ".gitignore"), String) == before
            end
        end

        @testset ".gitignore carries the managed-by header" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                txt = read(joinpath(dir, ".gitignore"), String)
                @test occursin("MANAGED by EpiAwarePackageTools.scaffold", txt)
            end
        end

        @testset ".git-blame-ignore-revs is seeded with a managed header only" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                res = scaffold(dir)
                @test res.git_blame_ignore === :created
                path = joinpath(dir, ".git-blame-ignore-revs")
                @test isfile(path)
                txt = read(path, String)
                @test occursin("MANAGED by EpiAwarePackageTools.scaffold", txt)
                @test occursin("blame.ignoreRevsFile", txt)
                @test occursin("# managed:start", txt)
                @test occursin("# managed:end", txt)
                # No SHA is seeded — that is package-owned, added on the repo's
                # own reformat commit.
                @test !occursin(r"^[0-9a-f]{40}$"m, txt)
            end
        end

        @testset ".git-blame-ignore-revs SHA list survives update" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                path = joinpath(dir, ".git-blame-ignore-revs")
                # A repo appends its own reformat SHA below the managed block.
                sha = "a"^40
                write(path, read(path, String) * sha * "\n")
                res2 = update(dir)
                @test res2.git_blame_ignore === :refreshed
                txt = read(path, String)
                @test occursin(sha, txt)
                @test occursin("MANAGED by EpiAwarePackageTools.scaffold", txt)
                # A further no-op update changes nothing (idempotent with a
                # package-owned SHA list present).
                before = read(path, String)
                res3 = update(dir)
                @test res3.git_blame_ignore === :refreshed
                @test read(path, String) == before
            end
        end

        @testset "AGENTS.md points at the docs, CLAUDE.md at AGENTS.md" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                res = scaffold(dir)
                @test res.agents === :created
                txt = read(joinpath(dir, "AGENTS.md"), String)
                @test occursin("MANAGED by EpiAwarePackageTools.scaffold", txt)
                @test occursin("<!-- epiaware-standards:start", txt)
                @test occursin("<!-- epiaware-standards:end -->", txt)
                # Both files land in an agent's context whole on every
                # session, so the block spends one line on saying it is
                # managed rather than a separate comment block. Asserted
                # against the preamble above the package heading, not the
                # whole file, so adding a standards link stays free.
                preamble = first(split(txt, "\n# "))
                @test count(==('\n'), preamble) <= 1
                @test !occursin("<!--\nMANAGED by", txt)
                # The block points at the standards docs rather than
                # restating them, so a second copy cannot drift (#370).
                @test occursin("Package standards", txt)
                @test occursin(
                    "epiawarepackagetools.epiaware.org/stable/reference/" *
                        "standards", txt
                )
                @test occursin("epiaware.org/approaches", txt)
                # Substituted, so it names the package and its own docs.
                @test occursin("# Wombat", txt)
                # CLAUDE.md is a pointer at AGENTS.md, nothing more.
                claude = read(joinpath(dir, "CLAUDE.md"), String)
                @test occursin("[AGENTS.md](AGENTS.md)", claude)
                @test !occursin("Package standards", claude)
                # A one-line pointer, so the wrapper around it stays smaller
                # than the line it wraps.
                @test count(==('\n'), claude) <= 4
                # The standards themselves are NOT copied in.
                @test !occursin("Comment the reason, not the action.", txt)
            end
        end

        @testset "AGENTS.md package-owned tail survives update" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                path = joinpath(dir, "AGENTS.md")
                notes = "## Wombat notes\n\nThe kernel cache is not " *
                    "thread-safe."
                write(path, read(path, String) * "\n" * notes * "\n")
                res = update(dir)
                @test res.agents === :refreshed
                @test occursin(notes, read(path, String))
                # Idempotent with a tail present.
                before = read(path, String)
                update(dir)
                @test read(path, String) == before
            end
        end

        @testset "AGENTS.md a package already had is kept below the block" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                own = "# Wombat\n\nRun the slow suite with `task test-ad`.\n"
                write(joinpath(dir, "AGENTS.md"), own)
                res = update(dir)
                @test res.agents === :injected
                txt = read(joinpath(dir, "AGENTS.md"), String)
                @test occursin(own, txt)
                @test occursin("<!-- epiaware-standards:start", txt)
                # Idempotent once the markers exist.
                before = txt
                update(dir)
                @test read(joinpath(dir, "AGENTS.md"), String) == before
            end
        end

        @testset "the older multi-line agent header is retired on sync" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                path = joinpath(dir, "AGENTS.md")
                # What an adopter scaffolded before this change carries: a
                # bare start marker followed by the five-line header comment.
                # The marker is matched on its prefix, so the whole region is
                # rewritten rather than the old header surviving below a new
                # marker.
                legacy = string(
                    "<!-- epiaware-standards:start -->\n",
                    "<!--\n",
                    "MANAGED by EpiAwarePackageTools.scaffold — do not edit ",
                    "by hand.\n",
                    "Edit it in the kit's `templates/AGENTS.md`. ",
                    "Package-specific notes\n",
                    "go after the closing marker; they are preserved across ",
                    "updates.\n",
                    "-->\n\n# Wombat\n",
                    "<!-- epiaware-standards:end -->\n",
                    "\n## Wombat notes\n"
                )
                write(path, legacy)
                @test update(dir).agents === :refreshed
                txt = read(path, String)
                @test !occursin("<!--\nMANAGED by", txt)
                @test !occursin("do not edit by hand", txt)
                @test occursin("## Wombat notes", txt)
            end
        end

        @testset "AGENTS.md stale block is overwritten" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                path = joinpath(dir, "AGENTS.md")
                stale = replace(
                    read(path, String),
                    "Package standards" => "Stale wording."
                )
                write(path, stale)
                res = update(dir)
                @test res.agents === :refreshed
                txt = read(path, String)
                @test occursin("Package standards", txt)
                @test !occursin("Stale wording.", txt)
            end
        end

        @testset "benchmark env present so --project=benchmark resolves" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; benchmarks = true)
                bp = _dest(dir, "benchmark/Project.toml")
                @test isfile(bp)
                txt = read(bp, String)
                @test occursin("BenchmarkTools", txt)
                @test occursin("EpiAwarePackageTools", txt)
                @test occursin("Wombat = \"00000000", txt)
                @test !occursin("{{", txt)
            end
        end

        @testset "test envs bound EpiAwarePackageTools in [compat]" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; benchmarks = true)
                # Every env that depends on the kit must resolve it. The kit is
                # registered, so that is an ordinary registry bound rather than
                # a git `[sources]` pin (#361).
                bound = "EpiAwarePackageTools = " *
                    "\"$(EpiAwarePackageTools.KIT_COMPAT)\""
                for f in (
                        "test/Project.toml", "test/ad/Project.toml",
                        "test/jet/Project.toml", "benchmark/Project.toml",
                    )
                    txt = read(joinpath(dir, f), String)
                    @test occursin(bound, txt)
                    @test !occursin(
                        r"(?m)^EpiAwarePackageTools = \{url = ", txt
                    )
                end
                # The jet runner depends on the kit (for the report filter).
                jp = read(_dest(dir, "test/jet/Project.toml"), String)
                @test occursin("EpiAwarePackageTools =", jp)
            end
        end

        @testset "license badge reflects the selected licence" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                write(joinpath(dir, "README.md"), "# Wombat\n\nbody\n")
                scaffold(dir; license = "Apache-2.0", ad = false)
                txt = read(joinpath(dir, "README.md"), String)
                @test occursin("License: Apache-2.0", txt)
                @test !occursin("License: MIT", txt)
            end
        end

        @testset "package-owned skeletons present" begin
            mktempdir() do dir
                _fake_pkg(dir)
                scaffold(dir; benchmarks = true)
                for f in (
                        "test/runtests.jl", "test/package/qa_config.jl",
                        "test/ad/scenarios.jl", "benchmark/benchmarks.jl",
                    )
                    @test isfile(joinpath(dir, f))
                end
            end
        end

        @testset "{{PACKAGE}} substitution" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                cfg = read(_dest(dir, "test/package/qa_config.jl"), String)
                @test occursin("using Wombat", cfg)
                @test !occursin("{{PACKAGE}}", cfg)
                jet = read(_dest(dir, "test/jet/runtests.jl"), String)
                @test occursin(r"JET\.test_package\(\s*Wombat", jet)
            end
        end

        @testset "author/holder/org/repo/reviewer placeholders" begin
            mktempdir() do dir
                _fake_pkg(
                    dir; name = "Wombat",
                    authors = "[\"Ada Lovelace <ada@x.org>\", \"Wombat team\"]"
                )
                scaffold(dir; reviewer = "")

                # LICENSE holder defaults to the joined Project.toml authors
                # (emails stripped), with the current year.
                lic = read(joinpath(dir, "LICENSE"), String)
                @test occursin("Ada Lovelace, Wombat team", lic)
                @test occursin(string(year(now())), lic)
                @test !occursin("{{HOLDER}}", lic)
                @test !occursin("{{YEAR}}", lic)

                # With no `reviewer` handle, Dependabot sets no reviewers and
                # CODEOWNERS ships a commented placeholder: GitHub cannot assign
                # a bare org, so a person is never hardcoded.
                dep = read(_dest(dir, ".github/dependabot.yml"), String)
                @test !occursin("reviewers:", dep)
                @test !occursin("assignees:", dep)
                @test !occursin("{{REVIEWER}}", dep)
                @test !occursin("{{DEPENDABOT_REVIEWERS}}", dep)
                @test !occursin("seabbs", dep)
                co = read(_dest(dir, ".github/CODEOWNERS"), String)
                @test !occursin(r"^\* @", co)  # no active owner line
                @test !occursin("{{CODEOWNERS_LINE}}", co)
                # The increment-version assignee default must be empty (never
                # the bare org) so a bump PR does not fail with
                # `replaceActorsForAssignable` on the update path (#122). The
                # action skips the `--assignee` flag when empty.
                act = read(
                    _dest(
                        dir,
                        ".github/actions/increment-version/action.yaml"
                    ), String
                )
                @test occursin("default: ''", act)
                @test !occursin("default: 'EpiAware'", act)
                @test !occursin("{{ASSIGNEE_DEFAULT}}", act)
                @test !occursin("{{REVIEWER}}", act)
                @test occursin("ASSIGNEE_ARGS", act)
                # A pre-release/build suffix is stripped (release what the
                # number says) rather than incremented, so an unregistered
                # package at `X.Y.Z-DEV` does not get a maiden bump that skips
                # `X.Y.Z` (#255). Parsing off the suffix-free base also stops
                # `$(( PATCH + 1 ))` coercing a "0-DEV" patch field to 1.
                @test occursin(
                    "BASE_VERSION=\"\${CURRENT_VERSION%%[-+]*}\"",
                    act
                )
                @test occursin("suffix stripped, no increment", act)
            end
            # With a `reviewer` handle the same input drives CODEOWNERS, the
            # Dependabot reviewers and the version assignee.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; reviewer = "octocat")
                co = read(_dest(dir, ".github/CODEOWNERS"), String)
                @test occursin("* @octocat", co)
                @test !occursin("{{", co)
                dep = read(_dest(dir, ".github/dependabot.yml"), String)
                @test occursin("reviewers:", dep)
                @test occursin("- \"octocat\"", dep)
                @test !occursin("{{", dep)
                # The version-bump assignee default is the handle (a real user
                # GitHub can assign), not empty.
                act = read(
                    _dest(
                        dir,
                        ".github/actions/increment-version/action.yaml"
                    ), String
                )
                @test occursin("default: 'octocat'", act)
            end
        end

        @testset "input overrides win over Project.toml + defaults" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(
                    dir; org = "MyOrg", holder = "The Holder",
                    reviewer = "octocat"
                )
                lic = read(joinpath(dir, "LICENSE"), String)
                @test occursin("The Holder", lic)
                test_yaml = read(
                    _dest(dir, ".github/workflows/test.yaml"),
                    String
                )
                # `org` names the package's own repo, never the
                # reusable-workflow caller: the reusables always come from
                # EpiAware/.github.
                @test !occursin("MyOrg/.github", test_yaml)
                @test occursin(
                    "EpiAware/.github/.github/workflows/tests.yml",
                    test_yaml
                )
            end
        end

        @testset "reusable callers stay at EpiAware for any org" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                # A package hosted outside EpiAware: `org` names its repo,
                # badges and community links, while every reusable-workflow
                # caller resolves to EpiAware/.github, which is where the
                # reusables are.
                scaffold(dir; org = "seabbs", ad = false)
                for f in (
                        ".github/workflows/test.yaml",
                        ".github/workflows/document.yaml",
                        ".github/workflows/release-nudge.yaml",
                    )
                    txt = read(_dest(dir, f), String)
                    @test occursin("EpiAware/.github/.github/workflows/", txt)
                    @test !occursin("seabbs/.github/.github/", txt)
                end
                readme = read(joinpath(dir, "README.md"), String)
                @test occursin("github.com/seabbs/Wombat.jl", readme)
                @test occursin(
                    "https://github.com/EpiAware/.github/blob/main/" *
                        "CODE_OF_CONDUCT.md",
                    readme
                )
                @test !occursin("seabbs/.github", readme)
                # Docs are served from the owner's GitHub Pages.
                @test occursin("seabbs.github.io/Wombat.jl/stable/", readme)
                @test !occursin("epiaware.org/Wombat.jl", readme)
            end
        end

        @testset "callers name their secrets instead of inheriting" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; org = "seabbs", ad = true)
                wf(f) = read(_dest(dir, ".github/workflows/" * f), String)
                tok = "CODECOV_TOKEN: \${{ secrets.CODECOV_TOKEN }}"
                key = "DOCUMENTER_KEY: \${{ secrets.DOCUMENTER_KEY }}"
                for f in ("test.yaml", "ad.yaml", "downstream.yaml")
                    @test occursin(tok, wf(f))
                end
                for f in ("document.yaml", "TagBot.yaml", "release-nudge.yaml")
                    @test occursin(key, wf(f))
                end
                for f in (
                        "pre-commit.yaml", "registrability.yaml",
                        "cancel-on-close.yaml", "docpreviewcleanup.yaml",
                        "version-pr-reaper.yaml",
                    )
                    @test !occursin("secrets:", wf(f))
                    @test occursin("EpiAware/.github/.github/workflows/", wf(f))
                end
                # A with: override on a caller without secrets survives.
                caller = _dest(dir, ".github/workflows/cancel-on-close.yaml")
                txt = read(caller, String)
                write(
                    caller,
                    replace(
                        txt,
                        r"(uses: \S+/cancel-on-close\.yml@\S+\n)" =>
                            s"\1    with:\n      foo: bar\n"
                    )
                )
                update(dir; org = "seabbs", ad = true)
                @test occursin("foo: bar", read(caller, String))
            end
        end

        @testset "scaffold_inputs derives repo + defaults" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                inp = scaffold_inputs(dir)
                @test inp.PACKAGE == "Wombat"
                @test inp.ORG == "EpiAware"
                @test inp.REPO == "EpiAware/Wombat.jl"
                # An EpiAware package with no handle gets the org's reviewer;
                # any other org gets none, never a hardcoded person.
                @test inp.REVIEWER == "seabbs"
                @test scaffold_inputs(dir; org = "Acme").REVIEWER == "Acme"
                # The org's reviewer follows the resolved slug, not the default
                # `org` argument.
                @test scaffold_inputs(dir; repo = "alice/Wombat.jl").REVIEWER ==
                    "EpiAware"
                inp2 = scaffold_inputs(dir; org = "Acme", reviewer = "")
                @test inp2.REPO == "Acme/Wombat.jl"
                @test inp2.REVIEWER == ""
            end
        end

        @testset "no managed template hardcodes a person or owner" begin
            # The templates are the source of truth; none may carry a literal
            # person/owner name. (The kit's own name `EpiAwarePackageTools` and
            # the `EpiAware` org appear only via the `{{ORG}}`/`using
            # EpiAwarePackageTools` references, which are checked separately.)
            # `seabbs-bot` is the organisation's bot account, which the AI
            # policy workflow exempts by login.
            forbidden = ("seabbs", "Sam Abbott")
            tdir = _templates_dir()
            for (root, _, files) in walkdir(tdir), f in files

                path = joinpath(root, f)
                content = replace(read(path, String), "'seabbs-bot'" => "")
                for bad in forbidden
                    @test !occursin(bad, content)
                end
            end
        end

        @testset "update re-applies only managed files, idempotently" begin
            mktempdir() do dir
                _fake_pkg(dir)
                scaffold(dir; benchmarks = true)

                # Mutate a package-owned file and a managed file to simulate
                # drift.
                owned = _dest(dir, "test/package/qa_config.jl")
                managed = _dest(dir, "test/package/quality.jl")
                owned_marker = "# PACKAGE EDIT — keep me\n"
                write(owned, owned_marker * read(owned, String))
                write(managed, "# drifted\n")

                res = update(dir; benchmarks = true)
                # Only managed files are touched; all of them already existed,
                # so they are `updated`, none `created`, none `preserved`.
                @test isempty(res.created)
                @test Set(res.updated) ==
                    Set(_dest(dir, d) for d in MANAGED_DESTS)
                @test isempty(res.preserved)

                # The managed file's drift was overwritten back to the template.
                @test occursin("Quality: Aqua", read(managed, String))
                # The package-owned file's edit was preserved (update skips it).
                @test occursin(owned_marker, read(owned, String))
                # No package-owned file appears in the update manifest at all.
                for d in OWNED_DESTS
                    @test _dest(dir, d) ∉ res.updated
                end

                # Idempotent: a second update produces no content change.
                before = Dict(
                    f => read(joinpath(dir, f), String)
                        for f in MANAGED_DESTS
                )
                update(dir; benchmarks = true)
                for (f, c) in before
                    @test read(joinpath(dir, f), String) == c
                end
            end
        end

        @testset "reviewer handle persists across resyncs (#72)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; reviewer = "octocat")

                codeowners = _dest(dir, ".github/CODEOWNERS")
                dependabot = _dest(dir, ".github/dependabot.yml")
                action = _dest(
                    dir,
                    ".github/actions/increment-version/action.yaml"
                )

                # scaffold writes the handle into every managed reviewer
                # surface.
                @test occursin("* @octocat", read(codeowners, String))
                @test occursin("- \"octocat\"", read(dependabot, String))
                @test occursin("default: 'octocat'", read(action, String))

                # A scheduled resync does not re-pass `reviewer`; the handle
                # must be recovered from the destination (#72), not reverted to
                # the org placeholder. Two updates confirm it stays put.
                update(dir)
                update(dir)

                co = read(codeowners, String)
                dep = read(dependabot, String)
                act = read(action, String)
                @test occursin("* @octocat", co)
                @test occursin("reviewers:", dep)
                @test occursin("- \"octocat\"", dep)
                @test occursin("default: 'octocat'", act)
                # No reversion to the commented org placeholder / bare-org
                # assignee, the bug this guards.
                @test !occursin("# * @EpiAware/maintainers", co)
                @test !occursin("default: 'EpiAware'", act)
            end
        end

        @testset "scaffold preserves owned, rewrites managed on re-run" begin
            mktempdir() do dir
                _fake_pkg(dir)
                scaffold(dir; benchmarks = true)
                res = scaffold(dir; benchmarks = true)  # second adopt, no force
                @test isempty(res.created)
                @test Set(res.updated) ==
                    Set(_dest(dir, d) for d in MANAGED_DESTS)
                @test Set(res.preserved) ==
                    Set(_dest(dir, d) for d in OWNED_DESTS)
            end
        end

        @testset "force overwrites owned too" begin
            mktempdir() do dir
                _fake_pkg(dir)
                scaffold(dir; benchmarks = true)
                res = scaffold(dir; benchmarks = true, force = true)
                @test isempty(res.created)
                @test isempty(res.preserved)
                @test length(res.updated) == length(_selected(true, true))
            end
        end

        @testset "errors on missing target" begin
            @test_throws ErrorException scaffold(
                joinpath(tempdir(), "no-such-scaffold-target-xyz")
            )
        end

        @testset "errors when substitution needs a name but none given" begin
            mktempdir() do dir
                # No Project.toml, so `{{PACKAGE}}` cannot be resolved.
                @test_throws ErrorException scaffold(dir)
            end
        end

        @testset "ad = false opts out of the AD infra" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Tooly")
                res = scaffold(dir; ad = false)
                # None of the AD-only infra is written.
                for f in (
                        ".github/workflows/ad.yaml",
                        "test/ad/setup.jl", "test/ad/runtests.jl",
                        "test/ad/run_selected.jl",
                        "test/ad/scenarios.jl", "test/ad/Project.toml",
                        "test/ADFixtures/Project.toml",
                        "test/ADFixtures/src/ADFixtures.jl",
                    )
                    @test !isfile(joinpath(dir, f))
                end
                @test !isdir(_dest(dir, "test/ad"))
                @test !isdir(_dest(dir, "test/ADFixtures"))
                # The non-AD infra is still written.
                for f in (
                        "Taskfile.yml", "codecov.yml", "test/Project.toml",
                        ".github/workflows/test.yaml",
                        "test/package/quality.jl",
                    )
                    @test isfile(joinpath(dir, f))
                end
                # The no-AD variants are emitted: no per-backend codecov flags,
                # no test-ad task, no AD deps in the test env.
                cov = read(joinpath(dir, "codecov.yml"), String)
                @test occursin("unit:", cov)
                @test !occursin("ad-forwarddiff", cov)
                # Single upload, so no multi-build status gate (ad=true only).
                @test !occursin("after_n_builds", cov)
                tf = read(joinpath(dir, "Taskfile.yml"), String)
                @test !occursin("test-ad:", tf)
                @test !occursin("test/ad", tf)
                tp = read(_dest(dir, "test/Project.toml"), String)
                @test !occursin("DifferentiationInterface", tp)
                @test !occursin("ForwardDiff", tp)
                # No AD-backends docs page, and the docs seeds carry none of
                # its wiring: no Literate registration (the seeds' comments
                # may mention the entry, so match the quoted entries), no nav
                # entry, no AD deps.
                @test !isfile(
                    _dest(
                        dir,
                        "docs/src/getting-started/tutorials/ad-backends.jl"
                    )
                )
                # Nor the AD-comparison benchmark page split out of it
                # (#299/#305, now under docs/src/benchmarks/).
                @test !isfile(
                    _dest(
                        dir,
                        "docs/src/benchmarks/ad-comparison.jl"
                    )
                )
                cfg = read(_dest(dir, "docs/docs_config.jl"), String)
                @test occursin("const HEAVY_TUTORIALS = String[]", cfg)
                @test occursin("const HEAVY_BENCHMARKS = String[]", cfg)
                @test !occursin("\"ad-backends.jl\"", cfg)
                @test !occursin("\"ad-backends.md\"", cfg)
                @test !occursin("\"ad-comparison.jl\"", cfg)
                @test !occursin("\"ad-comparison.md\"", cfg)
                pgs = read(_dest(dir, "docs/pages.jl"), String)
                @test !occursin("ad-backends.md", pgs)
                @test !occursin("ad-comparison", pgs)
                dp = read(_dest(dir, "docs/Project.toml"), String)
                @test !occursin("ADFixtures = ", dp)
                @test !occursin("CairoMakie = ", dp)
                @test !occursin("{{", dp)
                # The manifest count matches the ad=false, benchmarks=false
                # selection (the fresh default opts out of both).
                @test length(res.created) == length(_selected(false, false))
            end
        end

        @testset "ad = true still ships the AD infra (default)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Numeric")
                scaffold(dir)   # default ad = true
                for f in (
                        ".github/workflows/ad.yaml", "test/ad/setup.jl",
                        "test/ad/run_selected.jl",
                        "test/ad/scenarios.jl",
                        "test/ADFixtures/src/ADFixtures.jl",
                    )
                    @test isfile(joinpath(dir, f))
                end
                cov = read(joinpath(dir, "codecov.yml"), String)
                @test occursin("ad-forwarddiff", cov)
            end
        end

        @testset "ad = true force-rewrites run_selected.jl on update() (#384)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Selectra")
                scaffold(dir)  # default ad = true
                runner = _dest(dir, "test/ad/run_selected.jl")
                @test occursin("run_selected", read(runner, String))
                write(runner, "# drifted, hand-edited\n")
                res = update(dir)
                @test runner in res.updated
                txt = read(runner, String)
                @test occursin("MANAGED by EpiAwarePackageTools.scaffold", txt)
                @test occursin("EpiAwarePackageTools.run_selected", txt)
                @test occursin("--backend", txt)
                @test occursin("--scenario", txt)
            end
        end

        @testset "ext is flagged under `unit` only (#180)" begin
            # AD jobs run without the weakdeps loaded, so an `ext` path under
            # an `ad-*` flag reports 0% and drags the aggregate down; the
            # unit job (which loads them) may claim extension coverage. The
            # two Enzyme AD jobs are the exception, but they name the Enzyme
            # extension file rather than the directory (#416), so a package
            # with no Enzyme extension claims no `ext` path under any AD flag.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = true)
                cov = read(joinpath(dir, "codecov.yml"), String)
                @test count("      - ext", cov) == 1
                unit = split(cov, "  unit:")[2]
                @test occursin("- ext", split(unit, "carryforward")[1])
            end

            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = false)
                cov = read(joinpath(dir, "codecov.yml"), String)
                @test count("      - ext", cov) == 1
                unit = split(cov, "  unit:")[2]
                @test occursin("- ext", split(unit, "carryforward")[1])
            end
        end

        @testset "the AD-backends tutorial is retired" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                # Neither the page nor any trace of its registration.
                @test !isfile(
                    _dest(
                        dir,
                        "docs/src/getting-started/tutorials/ad-backends.jl"
                    )
                )
                cfg = read(_dest(dir, "docs/docs_config.jl"), String)
                # No Literate registration and no stub for it. The string
                # "ad-backends" does still appear, as the anchor the
                # AD-comparison stub carries, so match the registration.
                @test !occursin("ad-backends.jl", cfg)
                @test !occursin("\"ad-backends.md\" =>", cfg)
                @test occursin("const HEAVY_TUTORIALS = String[]", cfg)
                @test occursin(
                    "const TUTORIAL_STUBS = Pair{String, String}[]",
                    cfg
                )
                pgs = read(_dest(dir, "docs/pages.jl"), String)
                @test !occursin("getting-started/tutorials/ad-backends", pgs)
                # Tutorials holds the overview alone: no AD tutorial (#569).
                nav = Dict(include(_dest(dir, "docs/pages.jl")))
                @test nav["Tutorials"] ==
                    ["Overview" => "tutorials/index.md"]
            end
            # An adopter carrying the page and its registration has the page
            # deleted, and is told to drop the registration `update` cannot
            # reach (docs_config.jl is package-owned).
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                tut = _dest(
                    dir,
                    "docs/src/getting-started/tutorials/ad-backends.jl"
                )
                mkpath(dirname(tut))
                write(tut, "# stale managed page\n")
                write(
                    joinpath(dirname(tut), "ad-backends.md"),
                    "# stale rendered page\n"
                )
                cfg = _dest(dir, "docs/docs_config.jl")
                write(
                    cfg,
                    replace(
                        read(cfg, String),
                        "const HEAVY_TUTORIALS = String[]" =>
                            "const HEAVY_TUTORIALS = String[\"ad-backends.jl\"]"
                    )
                )
                local res
                @test_logs (:warn, r"ad-backends"i) match_mode = :any begin
                    res = update(dir)
                end
                @test !isfile(tut)
                @test !isfile(joinpath(dirname(tut), "ad-backends.md"))
                @test any(w -> occursin("ad-backends", w), res.warnings)
                @test any(w -> occursin("HEAVY_TUTORIALS", w), res.warnings)
            end
        end

        @testset "ad = true ships the AD-comparison benchmark page (#299/#305)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                tut = _dest(dir, "docs/src/benchmarks/ad-comparison.jl")
                @test isfile(tut)
                txt = read(tut, String)
                # Managed, substituted, and anchored for cross-references.
                @test occursin("MANAGED by EpiAwarePackageTools.scaffold", txt)
                @test occursin("@id ad-comparison", txt)
                @test occursin("using Wombat", txt)
                @test !occursin("{{", txt)
                # Carries the retired tutorial's anchor, so the @ref links
                # package pages across the org already hold keep resolving.
                @test occursin("@id ad-backends", txt)
                # The benchmark computation itself.
                @test occursin("benchmark_differentiation", txt)
                # DIT 0.11 needs Chairmarks loaded explicitly for
                # `benchmark_differentiation`/`run_benchmark!` to resolve.
                @test occursin("using Chairmarks", txt)
                # The substituted script is valid Julia (Literate executes it
                # in the docs build): parse it whole and require no error or
                # incomplete trailing expression.
                parsed = Meta.parseall(txt)
                @test parsed isa Expr
                @test !any(
                    ex -> ex isa Expr && ex.head in (:error, :incomplete),
                    parsed.args
                )

                # The summary table is emitted through the wrapper, never as
                # a bare DataFrame. Neither of the frames behind it is
                # ever the emitted value of a cell either.
                @test occursin("markdown_table(with_crashes(summarise(", txt)
                @test !occursin(r"(?m)^rel$", txt)
                @test !occursin(r"(?m)^bench_long$", txt)

                # ...and the wrapper behaves: a DataFrame is `showable` as
                # `text/html`, and Literate and DocumenterVitepress both take
                # that branch first, so returning one drops DataFrames' own
                # styled `<table>` into the page as raw HTML, outside
                # VitePress's table styling. `MarkdownOutput` is showable ONLY
                # as `text/markdown`, so both writers emit a plain pipe table
                # that VitePress renders natively. Evaluate the substituted
                # definitions in a sandbox against a stand-in frame, so the
                # kit's own tests need no DataFrames dependency.
                helper_start = first(
                    findfirst("struct MarkdownOutput", txt)
                )
                helper_stop = first(
                    findfirst(
                        "backend_entries = ADFixtures.backends()", txt
                    )
                ) - 1
                helpers = txt[helper_start:helper_stop]
                mock = """
                struct MockFrame
                    cols::Vector{String}
                    rows::Vector{Vector{Any}}
                end
                Base.names(d::MockFrame) = d.cols
                Base.eachrow(d::MockFrame) =
                    [Dict{String, Any}(zip(d.cols, r)) for r in d.rows]
                """
                sandbox = Module(:ADComparisonSandbox)
                Core.eval(sandbox, Meta.parseall(mock * "\n" * helpers))
                # Probe from inside the sandbox: the definitions above land
                # in a newer world age than this test body, so `showable`
                # and `show` called from here would not see them.
                probe = Core.eval(
                    sandbox,
                    quote
                        tbl = markdown_table(
                            MockFrame(
                                ["Backend", "Relative time"],
                                [
                                    Any["ForwardDiff", 1.0],
                                    Any["Enzyme reverse", 3.39],
                                ]
                            )
                        )
                        (
                            html = showable(MIME("text/html"), tbl),
                            png = showable(MIME("image/png"), tbl),
                            md = showable(MIME("text/markdown"), tbl),
                            text = sprint(show, MIME("text/markdown"), tbl),
                        )
                    end
                )
                @test !probe.html
                @test !probe.png
                @test probe.md
                @test occursin("| Backend | Relative time |", probe.text)
                @test occursin("|:---|---:|", probe.text)
                @test occursin("| ForwardDiff | 1.0 |", probe.text)
                @test occursin("| Enzyme reverse | 3.39 |", probe.text)
                # No DataFrames chrome: no `N×M DataFrame` caption, no `Row`
                # index column, no column-type row, no inline styles.
                @test !occursin("DataFrame", probe.text)
                @test !occursin("style =", probe.text)
                # A `|` in a cell is escaped, so a registry backend name
                # carrying one cannot split the row into extra columns.
                piped = Core.eval(
                    sandbox,
                    quote
                        t = markdown_table(
                            MockFrame(
                                ["Backend"], [Any["Enzyme|reverse"]]
                            )
                        )
                        sprint(show, MIME("text/markdown"), t)
                    end
                )
                @test occursin("| Enzyme\\|reverse |", piped)

                # Registered in the package-owned docs seeds: its own
                # `docs/src/benchmarks/` Literate pipeline (heavy + stub,
                # not HEAVY_TUTORIALS/TUTORIAL_STUBS) and the top-level
                # Benchmarks nav (not Tutorials -- the whole point of the
                # split, #305).
                cfg = read(_dest(dir, "docs/docs_config.jl"), String)
                @test occursin("\"ad-comparison.jl\"", cfg)
                # The stub carries both anchors: `ad-comparison` for this
                # page and `ad-backends` for the retired tutorial, whose
                # cross-references must keep resolving in a fast build.
                @test occursin(
                    "\"ad-comparison.md\" => \"# [AD backend " *
                        "comparison](@id ad-comparison)\\n\\n## " *
                        "[Choosing a backend](@id ad-backends)\"", cfg
                )
                @test occursin(
                    "HEAVY_BENCHMARKS = String[\n    " *
                        "\"ad-comparison.jl\"", cfg
                )
                pgs = read(_dest(dir, "docs/pages.jl"), String)
                @test occursin("benchmarks/ad-comparison.md", pgs)
                @test occursin("\"Benchmarks\"", pgs)
                @test !occursin("{{", pgs)
            end
        end

        # Nests the performance-over-time and AD-comparison pages under one
        # "Benchmarks" entry when both suites are on (#299/#305).
        @testset "Benchmarks nav nests both suites when both are on" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; benchmarks = true)
                pgs = read(_dest(dir, "docs/pages.jl"), String)
                @test occursin(
                    "\"Performance over time\" => \"benchmarks/over-time.md\"",
                    pgs
                )
                @test occursin(
                    "\"AD comparison\" => \"benchmarks/ad-comparison.md\"",
                    pgs
                )
                @test !occursin("{{", pgs)
            end
        end

        @testset "Benchmarks nav is a lone AD-comparison dropdown (#305)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; benchmarks = false)
                pgs = read(_dest(dir, "docs/pages.jl"), String)
                # Scope to the substituted `pages` array itself, not the
                # header comment above it (which mentions "benchmarks.md" as
                # prose describing the benchmarks=true case).
                arr = pgs[findfirst("pages = [", pgs)[1]:end]
                # Always a dropdown group, even with a single page (#305):
                # "its own header drop down", not a bare flat link.
                @test occursin(
                    "\"Benchmarks\" => [\n        \"AD comparison\" => " *
                        "\"benchmarks/ad-comparison.md\",\n    ]",
                    arr
                )
                @test !occursin("benchmarks/over-time.md", arr)
                @test !occursin("Performance over time", arr)
            end
        end

        @testset "Benchmarks nav is absent with neither ad nor benchmarks" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = false, benchmarks = false)
                pgs = read(_dest(dir, "docs/pages.jl"), String)
                arr = pgs[findfirst("pages = [", pgs)[1]:end]
                @test !occursin("\"Benchmarks\"", arr)
            end
        end

        @testset "Benchmarks nav is a lone performance-over-time dropdown (#305)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = false, benchmarks = true)
                pgs = read(_dest(dir, "docs/pages.jl"), String)
                arr = pgs[findfirst("pages = [", pgs)[1]:end]
                @test occursin(
                    "\"Benchmarks\" => [\n        \"Performance over time\"" *
                        " => \"benchmarks/over-time.md\",\n    ]", arr
                )
                @test !occursin("ad-comparison", arr)
            end
        end

        @testset "update() refreshes the managed AD comparison page" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                tut = _dest(dir, "docs/src/benchmarks/ad-comparison.jl")
                # A drifted page body is re-applied from the kit (that is the
                # point: the page stays kit-current; declarations live in the
                # package-owned ADFixtures registry instead).
                write(tut, "# drifted by hand\n")
                res = update(dir)
                @test tut in res.updated
                @test occursin("@id ad-backends", read(tut, String))
            end
        end

        @testset "ad setup opt-out preserves a package-owned driver (#162)" begin
            using EpiAwarePackageTools: _detect_ad_setup_owned,
                _AD_SETUP_OWNED_MARKER
            mktempdir() do dir
                _fake_pkg(dir; name = "Numeric")
                scaffold(dir)  # default ad = true, managed driver
                setup = _dest(dir, "test/ad/setup.jl")
                # A freshly scaffolded driver is managed, not opted out.
                @test !_detect_ad_setup_owned(dir)
                # A bare update() force-overwrites the managed driver.
                write(setup, "# hand-edited, no marker\n")
                res = update(dir)
                @test setup in res.updated
                @test occursin("test_working_backend", read(setup, String))
                # Marking the driver package-owned makes update() preserve it.
                owned = "# $(_AD_SETUP_OWNED_MARKER): keep this driver\n" *
                    "@testsnippet ADHelpers begin\n    # legacy driver\nend\n"
                write(setup, owned)
                @test _detect_ad_setup_owned(dir)
                res2 = update(dir)
                @test setup in res2.preserved
                @test read(setup, String) == owned
                # scaffold(force = true) still re-lays the managed driver.
                scaffold(dir; force = true)
                @test occursin("test_working_backend", read(setup, String))
            end
        end

        @testset "update warns before clobbering a diverged, unmarked ad setup.jl" begin
            # A managed test/ad/setup.jl that diverges from the fresh render
            # but carries no ownership marker is a strong signal it was
            # customised and the marker was simply never added — the exact
            # footgun that nearly broke CensoredDistributions' AD CI:
            # update silently overwrote a heavily customised,
            # unmarked driver. It still overwrites (managed files always
            # resync), but now warns rather than proceeding silently.
            mktempdir() do dir
                _fake_pkg(dir; name = "Numeric2")
                scaffold(dir)
                setup = _dest(dir, "test/ad/setup.jl")
                write(setup, "# hand-edited, no marker\n")
                local res
                @test_logs (
                    :warn,
                    r"test/ad/setup\.jl.*no.*marker"i,
                ) match_mode = :any begin
                    res = update(dir)
                end
                @test !isempty(res.warnings)
                @test occursin("test/ad/setup.jl", res.warnings[1])
                @test setup in res.updated
            end
            # A never-touched managed driver (fresh scaffold, never
            # hand-edited) matches its own render exactly — no warning.
            mktempdir() do dir
                _fake_pkg(dir; name = "Numeric3")
                scaffold(dir)
                res = update(dir)
                @test isempty(res.warnings)
            end
        end

        @testset "update warns when Project.toml carries a comment" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Numeric3b")
                scaffold(dir)
                proj = joinpath(dir, "Project.toml")
                write(
                    proj,
                    replace(
                        read(proj, String),
                        "[workspace]" => "# pinned for a reason\n[workspace]"
                    )
                )
                res = update(dir)
                @test any(
                    w -> occursin("Project.toml", w) && occursin("comment", w),
                    res.warnings
                )
            end
            # A clean, never-commented Project.toml raises nothing.
            mktempdir() do dir
                _fake_pkg(dir; name = "Numeric3c")
                scaffold(dir)
                @test isempty(update(dir).warnings)
            end
        end

        @testset "update warns when docs_config.jl lacks HEAVY_BENCHMARKS (#305)" begin
            # An `ad = true` adopter who synced before the ad-comparison.jl
            # split (#299/#305) has no HEAVY_BENCHMARKS/BENCHMARK_STUBS
            # consts at all (they did not exist yet). `update` cannot add the
            # missing registration itself (docs_config.jl is package-owned), so
            # it should warn that the new managed page it just wrote is never
            # rendered rather than leaving the gap undiscovered.
            mktempdir() do dir
                _fake_pkg(dir; name = "PreSplit")
                scaffold(dir)
                cfg = _dest(dir, "docs/docs_config.jl")
                txt = read(cfg, String)
                txt = replace(
                    txt,
                    "const HEAVY_BENCHMARKS = String[\n" *
                        "    \"ad-comparison.jl\",\n]" => "const " *
                        "HEAVY_BENCHMARKS = String[]"
                )
                # Matched by regex rather than by the literal seeded text:
                # the stub heading carries two anchors now (ad-comparison and
                # the retired tutorial's ad-backends), so pinning the exact
                # string here would make this fixture track the wording.
                txt = replace(
                    txt,
                    r"const BENCHMARK_STUBS = Pair[^=]*?\n\]"s =>
                        "const BENCHMARK_STUBS = Pair{String, String}[]"
                )
                write(cfg, txt)
                local res
                @test_logs (
                    :warn,
                    r"ad-comparison\.jl"i,
                ) match_mode = :any begin
                    res = update(dir)
                end
                @test !isempty(res.warnings)
                @test any(w -> occursin("ad-comparison.jl", w), res.warnings)
                @test any(w -> occursin("HEAVY_BENCHMARKS", w), res.warnings)
                # The managed ad-comparison.jl page is still written — the
                # warning flags a docs-build gap, not a template omission.
                @test isfile(
                    _dest(
                        dir,
                        "docs/src/benchmarks/ad-comparison.jl"
                    )
                )
            end
            # A fresh scaffold registers both entries, so no warning fires.
            mktempdir() do dir
                _fake_pkg(dir; name = "FreshSplit")
                scaffold(dir)
                res = update(dir)
                @test isempty(res.warnings)
            end
            # `ad = false` never expects the registration, so no warning.
            mktempdir() do dir
                _fake_pkg(dir; name = "NoAD")
                scaffold(dir; ad = false)
                res = update(dir; ad = false)
                @test isempty(res.warnings)
            end
        end

        @testset "update warns when a managed AD backend has no test item" begin
            # A backend added to `_AD_BACKENDS` after a package scaffolded
            # reaches its managed ad.yaml matrix, codecov flags and README
            # badge row on the next sync, but not the package-owned
            # `test/ad/scenarios.jl` seed. The job then runs zero tests,
            # reports green, and uploads an empty coverage flag (#415).

            # The seed writes one `tags = [.., :<tag>]` item per backend, so
            # retagging that list drops exactly that backend's items, as an
            # adopter scaffolded before the backend existed would have.
            # `count` leaves the file's trailing commented example alone.
            function _drop_backend(dir, tag; count = typemax(Int))
                scen = _dest(dir, "test/ad/scenarios.jl")
                txt = read(scen, String)
                write(
                    scen,
                    replace(
                        txt, ":$(tag)]" => ":placeholder_other]"; count = count
                    )
                )
                return scen
            end
            mktempdir() do dir
                _fake_pkg(dir; name = "PreBackend")
                scaffold(dir)
                _drop_backend(dir, "reversediff_compiled")
                local res
                pat = r"reversediff_compiled"
                @test_logs (:warn, pat) match_mode = :any begin
                    res = update(dir)
                end
                @test any(
                    w -> occursin(":reversediff_compiled", w), res.warnings
                )
                @test any(
                    w -> occursin("behind a public README badge", w),
                    res.warnings
                )
            end
            # The same boundary the other way round. Dropping `:reversediff`
            # while the `:reversediff_compiled` items remain must still warn,
            # or a tag that merely prefixes another looks covered by it.
            mktempdir() do dir
                _fake_pkg(dir; name = "PrefixBackend")
                scaffold(dir)
                _drop_backend(dir, "reversediff")
                res = update(dir)
                @test any(w -> occursin(r":reversediff\b", w), res.warnings)
                @test !any(
                    w -> occursin(":reversediff_compiled", w), res.warnings
                )
            end
            # A commented-out item is not an item. The seed ships a commented
            # `:forwarddiff` example below the live items, so dropping only
            # the live one must still warn.
            mktempdir() do dir
                _fake_pkg(dir; name = "CommentedBackend")
                scaffold(dir)
                _drop_backend(dir, "forwarddiff"; count = 1)
                res = update(dir)
                @test occursin(
                    ":forwarddiff",
                    read(_dest(dir, "test/ad/scenarios.jl"), String)
                )
                @test any(w -> occursin(":forwarddiff", w), res.warnings)
            end
            # A freshly scaffolded package seeds an item per managed backend.
            mktempdir() do dir
                _fake_pkg(dir; name = "FreshBackends")
                scaffold(dir)
                @test isempty(update(dir).warnings)
            end
            # `ad = false` ships no ad.yaml matrix, so there is no gap.
            mktempdir() do dir
                _fake_pkg(dir; name = "NoADBackends")
                scaffold(dir; ad = false)
                @test isempty(update(dir; ad = false).warnings)
            end
        end

        @testset "update warns when package-owned prose names a retired tool" begin
            # A sync converges the managed files and says nothing about the
            # package's own docs, so prose describing the old standard
            # survives every sync with nothing reporting it (#328). The
            # observed case: EpiAwareADTools took the kit's Runic migration
            # and kept telling contributors to run JuliaFormatter.
            mktempdir() do dir
                _fake_pkg(dir; name = "StaleProse")
                scaffold(dir)
                page = _dest(dir, "docs/src/getting-started/index.md")
                mkpath(dirname(page))
                write(
                    page,
                    "# Getting started\n\nFormat with JuliaFormatter " *
                        "before opening a pull request.\n"
                )
                local res
                @test_logs (:warn, r"JuliaFormatter"i) match_mode = :any begin
                    res = update(dir)
                end
                @test any(w -> occursin("JuliaFormatter", w), res.warnings)
                @test any(w -> occursin("Runic", w), res.warnings)
                @test any(
                    w -> occursin("getting-started", w), res.warnings
                )
                # It reports only. The wording is the package's, so the file
                # is left exactly as it was.
                @test occursin("JuliaFormatter", read(page, String))
            end
            # A retired path should not still be documented either, so every
            # RETIRED_PATHS entry gets a prose check without being listed
            # twice.
            mktempdir() do dir
                _fake_pkg(dir; name = "StalePath")
                scaffold(dir)
                write(
                    _dest(dir, "CONTRIBUTING.md"),
                    "Formatting settings live in `.JuliaFormatter.toml`.\n"
                )
                res = update(dir)
                @test any(
                    w -> occursin(".JuliaFormatter.toml", w), res.warnings
                )
                # One mention, one complaint. `.JuliaFormatter.toml` matches
                # both the retired path and the retired tool name inside it,
                # and naming it twice reads as two problems.
                @test sum(
                    length(findall("CONTRIBUTING.md still mentions", w))
                        for w in res.warnings
                ) == 1
            end
            # A changelog records what the package used to do, so naming a
            # retired tool there is correct. `docs/src/release-notes.md` is
            # generated by the docs build and is this kit's NEWS.md successor,
            # so it is excluded on the same grounds.
            mktempdir() do dir
                _fake_pkg(dir; name = "ChangelogProse")
                scaffold(dir)
                for rel in (
                        "NEWS.md", "docs/src/release-notes.md",
                        "docs/src/CHANGELOG.md",
                    )
                    path = _dest(dir, rel)
                    mkpath(dirname(path))
                    write(path, "Moved off JuliaFormatter in v2.\n")
                end
                @test isempty(update(dir).warnings)
            end
            # A package with no docs/src at all is scanned without error.
            mktempdir() do dir
                _fake_pkg(dir; name = "NoDocsProse")
                scaffold(dir)
                rm(_dest(dir, "docs/src"); recursive = true)
                write(
                    _dest(dir, "CONTRIBUTING.md"),
                    "Run JuliaFormatter before pushing.\n"
                )
                res = update(dir)
                @test any(w -> occursin("JuliaFormatter", w), res.warnings)
            end
            # A page naming a retired tool to explain the retirement is not
            # drift, so the marker opts it out.
            mktempdir() do dir
                _fake_pkg(dir; name = "ExplainsProse")
                scaffold(dir)
                write(
                    _dest(dir, "CONTRIBUTING.md"),
                    "<!-- EPIAWARE_PROSE_OK -->\n\nWe moved off " *
                        "JuliaFormatter in v2.\n"
                )
                @test isempty(update(dir).warnings)
            end
            # A freshly scaffolded package's own prose is clean.
            mktempdir() do dir
                _fake_pkg(dir; name = "FreshProse")
                scaffold(dir)
                @test isempty(update(dir).warnings)
            end
        end

        @testset "update leaves a package-owned AlgebraOfGraphics dep alone" begin
            # AlgebraOfGraphics 0.13.2 resolves alongside FlexiChains, so the
            # dep is seeded for every AD package and never reported as stale.
            mktempdir() do dir
                _fake_pkg(dir; name = "OwnedAoG")
                scaffold(dir)
                proj = _dest(dir, "docs/Project.toml")
                txt = read(proj, String)
                @test occursin("AlgebraOfGraphics = \"0.13.2\"", txt)
                local res = update(dir)
                @test !any(w -> occursin("AlgebraOfGraphics", w), res.warnings)
                @test read(proj, String) == txt
            end
            # A fresh scaffold never carries the dep, so no warning fires.
            mktempdir() do dir
                _fake_pkg(dir; name = "FreshDeps")
                scaffold(dir)
                @test isempty(update(dir).warnings)
            end
            # `ad = false` has no AD docs env to be stale.
            mktempdir() do dir
                _fake_pkg(dir; name = "NoADDeps")
                scaffold(dir; ad = false)
                @test isempty(update(dir; ad = false).warnings)
            end
            # The other direction: a dep the managed AD pages load is absent,
            # because docs/Project.toml is write-once and the kit added it
            # after this package was scaffolded.
            mktempdir() do dir
                _fake_pkg(dir; name = "MissingDeps")
                scaffold(dir)
                proj = joinpath(dir, "docs", "Project.toml")
                write(
                    proj,
                    replace(
                        read(proj, String), r"Chairmarks = \"[^\"]*\"\n" => ""
                    )
                )
                @test_logs (
                    :warn,
                    r"missing Chairmarks"i,
                ) match_mode = :any begin
                    global res = update(dir)
                end
                @test any(w -> occursin("Chairmarks", w), res.warnings)
                # Package-owned, so the warning is the whole remedy here too.
                @test !occursin("Chairmarks", read(proj, String))
            end
        end

        @testset "the AD page uses AlgebraOfGraphics unless the docs env lacks it" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "PlainPkg")
                scaffold(dir)
                page = read(
                    _dest(dir, "docs/src/benchmarks/ad-comparison.jl"), String
                )
                @test occursin(r"^using AlgebraOfGraphics"m, page)
                @test !occursin("{{", page)
                @test isempty(update(dir).warnings)
            end
            # docs/Project.toml is write-once, so an older docs env without
            # AlgebraOfGraphics keeps the CairoMakie page and is told to add it.
            mktempdir() do dir
                _fake_pkg(dir; name = "OldAdopter")
                scaffold(dir)
                proj = _dest(dir, "docs/Project.toml")
                write(
                    proj,
                    replace(
                        read(proj, String),
                        r"AlgebraOfGraphics = \"[^\"]*\"\n" => ""
                    )
                )
                local res = update(dir)
                page = read(
                    _dest(dir, "docs/src/benchmarks/ad-comparison.jl"), String
                )
                @test !occursin(r"^using AlgebraOfGraphics"m, page)
                @test occursin("boxplot!", page)
                @test any(
                    w -> occursin("missing AlgebraOfGraphics", w), res.warnings
                )
            end
        end

        @testset "every dep the AD docs env seeds is loaded by the page" begin
            # A dep seeded for a page the kit has since retired is not inert:
            # `_ad_docs_deps_gap` requires back every name this fragment
            # declares, so a leftover makes the sync tell adopters to add
            # something no managed page loads. Hold the fragment to the page
            # it exists for.
            mktempdir() do dir
                _fake_pkg(dir; name = "SeededDeps")
                scaffold(dir)
                page = read(
                    _dest(dir, "docs/src/benchmarks/ad-comparison.jl"), String
                )
                loaded = Set{String}()
                for line in eachline(IOBuffer(page))
                    m = match(
                        r"^\s*(?:using|import)\s+([A-Za-z][A-Za-z0-9_]*)",
                        line
                    )
                    m === nothing ||
                        push!(loaded, String(something(m.captures[1])))
                end
                seeded = EpiAwarePackageTools._declared_dep_names(
                    EpiAwarePackageTools._ad_docs_deps(
                        true, "00000000-0000-0000-0000-000000000000"
                    )
                )
                @test !isempty(seeded)
                for dep in seeded
                    @test dep in loaded
                end
            end
        end

        @testset "update warns when a bespoke pages.jl lacks Benchmarks nav entries (#305)" begin
            # `docs/pages.jl` is now MANAGED: `update` regenerates a fresh
            # `BENCHMARKS_NAV` in full on every sync, so this gap only survives
            # in a bespoke, preserved `pages.jl` -- one with no
            # `_MANAGED_PAGES_MARKER` header, exactly what every adopter's
            # `pages.jl` looked like before #170/#328/#354 landed. Two ways it
            # can be stale: an `ad = true` adopter who forked before the
            # ad-comparison.jl split has no nav entry pointing at the new page
            # at all, and a `benchmarks = true` adopter who forked before #305
            # still has the pre-#305 nav pointing at a path the build no
            # longer writes.
            using EpiAwarePackageTools: _MANAGED_PAGES_MARKER
            # Strip the managed marker line, turning a freshly scaffolded
            # `pages.jl` into the bespoke, pre-redesign shape this test needs.
            _unmark(txt) = replace(
                txt,
                "# " * _MANAGED_PAGES_MARKER * "\n" => ""
            )
            mktempdir() do dir
                _fake_pkg(dir; name = "PreSplitNav")
                scaffold(dir)
                pages = _dest(dir, "docs/pages.jl")
                txt = read(pages, String)
                @test occursin(
                    "\"Benchmarks\" => [\n        \"AD comparison\" => " *
                        "\"benchmarks/ad-comparison.md\",\n    ]",
                    txt
                )
                txt = replace(
                    txt,
                    "    \"Benchmarks\" => [\n        \"AD comparison\" " *
                        "=> \"benchmarks/ad-comparison.md\",\n    ],\n" => ""
                )
                write(pages, _unmark(txt))
                local res
                @test_logs (:warn, r"pages\.jl"i) match_mode = :any begin
                    res = update(dir)
                end
                # Bespoke, so preserved verbatim -- not silently regenerated.
                @test res.pages == :preserved
                @test read(pages, String) == _unmark(txt)
                @test !isempty(res.warnings)
                @test any(res.warnings) do w
                    occursin("pages.jl", w) && occursin("ad-comparison", w)
                end
            end
            # A `benchmarks = true` adopter's stale pre-#305 flat entry
            # (pointing at the path the build no longer writes) also warns,
            # even with `ad = false` so no AD entry is expected at all.
            mktempdir() do dir
                _fake_pkg(dir; name = "PreSplitHistoryNav")
                scaffold(dir; ad = false, benchmarks = true)
                pages = _dest(dir, "docs/pages.jl")
                txt = read(pages, String)
                txt = replace(
                    txt,
                    "\"Benchmarks\" => [\n        \"Performance over time\"" *
                        " => \"benchmarks/over-time.md\",\n    ]" =>
                        "\"Benchmarks\" => \"benchmarks.md\""
                )
                write(pages, _unmark(txt))
                local res
                @test_logs (:warn, r"pages\.jl"i) match_mode = :any begin
                    res = update(dir; ad = false, benchmarks = true)
                end
                @test res.pages == :preserved
                @test !isempty(res.warnings)
                @test any(res.warnings) do w
                    occursin("pages.jl", w) &&
                        occursin("over-time.md", w)
                end
            end
            # A fresh (still managed) scaffold self-heals instead of warning,
            # even after the same hand-edit: `update` just regenerates it.
            # Covered for all four (ad, benchmarks) combinations -- this is
            # exactly the class of gap (#305 built on top of #299) that has
            # already bitten this branch once when only one combination was
            # exercised.
            for (ad, benchmarks) in (
                    (true, false), (false, true), (true, true), (
                        false, false,
                    ),
                )
                mktempdir() do dir
                    _fake_pkg(
                        dir;
                        name = "Fresh$(ad)$(benchmarks)Nav"
                    )
                    scaffold(dir; ad = ad, benchmarks = benchmarks)
                    res = update(dir; ad = ad, benchmarks = benchmarks)
                    @test isempty(res.warnings)
                    @test res.pages in (:unchanged, :refreshed)
                end
            end
        end

        @testset "override marker preserves any managed file (#224)" begin
            using EpiAwarePackageTools: _detect_managed_override,
                _MANAGED_OVERRIDE_MARKER,
                _AD_SETUP_OWNED_MARKER
            # The third argument is the fresh render of the template, which the
            # guard reads only to check the kit is not itself shipping the
            # marker (see the template-marker testset below); a marker-free
            # stand-in is enough here.
            unmarked_render = "name: Test\n"
            mktempdir() do dir
                _fake_pkg(dir; name = "Override")
                scaffold(dir)
                wf = _dest(dir, ".github/workflows/test.yaml")
                # A freshly scaffolded managed file carries no marker, so a
                # resync overwrites it (the load-bearing "managed files always
                # resync" rule).
                @test !_detect_managed_override(
                    dir, ".github/workflows/test.yaml", unmarked_render
                )
                write(wf, "# hand-edited, no marker\n")
                res = update(dir)
                @test wf in res.updated
                @test occursin("jobs:", read(wf, String))
                # Marking it makes update() preserve it verbatim.
                owned = "# $(_MANAGED_OVERRIDE_MARKER): package-owned CI\n" *
                    "name: Test\non: [push]\n"
                write(wf, owned)
                @test _detect_managed_override(
                    dir, ".github/workflows/test.yaml", unmarked_render
                )
                res2 = update(dir)
                @test wf in res2.preserved
                @test wf ∉ res2.updated
                @test read(wf, String) == owned
                # A marked, diverged file is a deliberate opt-out: no warning.
                @test isempty(res2.warnings)
                # The match is case-sensitive, as documented: a mis-cased
                # marker is not an opt-out and the file resyncs as usual.
                write(wf, "# epiaware_managed_override\nname: Test\n")
                @test !_detect_managed_override(
                    dir, ".github/workflows/test.yaml", unmarked_render
                )
                @test wf in update(dir).updated
                # scaffold(force = true) still re-lays the managed file, so a
                # new package always starts managed.
                write(wf, owned)
                scaffold(dir; force = true)
                @test occursin("jobs:", read(wf, String))
            end
            # The marker works on any managed file, including test/ad/setup.jl,
            # whose older file-specific marker keeps working (back-compat).
            mktempdir() do dir
                _fake_pkg(dir; name = "Override2")
                scaffold(dir)
                setup = _dest(dir, "test/ad/setup.jl")
                legacy = "# $(_AD_SETUP_OWNED_MARKER): legacy driver\n"
                write(setup, legacy)
                @test _detect_managed_override(
                    dir, "test/ad/setup.jl", unmarked_render
                )
                res = update(dir)
                @test setup in res.preserved
                @test read(setup, String) == legacy
                # The generic marker is accepted on the same file.
                generic = "# $(_MANAGED_OVERRIDE_MARKER): kept driver\n"
                write(setup, generic)
                res2 = update(dir)
                @test setup in res2.preserved
                @test read(setup, String) == generic
            end
        end

        @testset "no bundled template ships the override marker (#224)" begin
            using EpiAwarePackageTools: _MANAGED_OVERRIDE_MARKER
            # A managed template carrying the marker literal would hand every
            # adopter a permanently self-preserving copy of that file on the
            # next sync: the kit would silently stop managing its own file,
            # everywhere. `_detect_managed_override` ignores a marker the fresh
            # render also carries, and this test fails loudly if a template ever
            # adds one, so the case is fixed in the kit rather than absorbed.
            mktempdir() do dir
                _fake_pkg(dir; name = "MarkerFree")
                inputs = scaffold_inputs(dir)
                for t in SCAFFOLD_TEMPLATES
                    src = joinpath(_templates_dir(), t.src)
                    @test !occursin(_MANAGED_OVERRIDE_MARKER, read(src, String))
                end
                # ... and nothing a real render produces carries it either.
                scaffold(dir)
                for (root, _, files) in walkdir(dir), f in files

                    path = joinpath(root, f)
                    @test !occursin(
                        _MANAGED_OVERRIDE_MARKER, read(path, String)
                    )
                end
            end
            # A marker in the template itself means nothing: the file stays
            # managed rather than pinning itself in every adopter forever.
            mktempdir() do dir
                _fake_pkg(dir; name = "MarkerInTemplate")
                scaffold(dir)
                wf = _dest(dir, ".github/workflows/test.yaml")
                marked = "# $(_MANAGED_OVERRIDE_MARKER) in the template\n"
                write(wf, marked)
                @test !EpiAwarePackageTools._detect_managed_override(
                    dir, ".github/workflows/test.yaml", marked
                )
                @test EpiAwarePackageTools._detect_managed_override(
                    dir, ".github/workflows/test.yaml", "name: Test\n"
                )
            end
        end

        @testset "override marker does not cover managed regions (#224)" begin
            using EpiAwarePackageTools: _MANAGED_OVERRIDE_MARKER
            # The marker governs whole template-emitted files. The
            # marker-delimited regions the kit injects into otherwise
            # package-owned files (the .gitignore managed block, the README
            # badge and standard-sections blocks, Project.toml's [workspace])
            # have their own appliers and are refreshed regardless — as the
            # docs now say. Customisation there goes outside the markers.
            mktempdir() do dir
                _fake_pkg(dir; name = "Regions")
                scaffold(dir; repo = "FakeOrg/Regions.jl")
                gi = joinpath(dir, ".gitignore")
                readme = joinpath(dir, "README.md")
                write(gi, "# $(_MANAGED_OVERRIDE_MARKER)\nmy-own-rule\n")
                write(readme, "# Regions\n\n# $(_MANAGED_OVERRIDE_MARKER)\n")
                update(dir; repo = "FakeOrg/Regions.jl")
                # The managed blocks come back despite the marker.
                @test occursin(
                    EpiAwarePackageTools.GITIGNORE_START, read(gi, String)
                )
                body = read(readme, String)
                @test occursin(EpiAwarePackageTools.BADGES_START, body)
                @test occursin(
                    EpiAwarePackageTools.STANDARD_SECTIONS_START, body
                )
            end
        end

        @testset "no divergence warning for stale managed files (#224)" begin
            # A managed file that diverges from a fresh render is the *normal*
            # state right before a routine update (the adopter is
            # simply on an older kit version), so divergence alone cannot
            # distinguish "customised" from "stale". Only test/ad/setup.jl —
            # where a clobber breaks every AD CI job — warns.
            mktempdir() do dir
                _fake_pkg(dir; name = "Stale")
                scaffold(dir)
                wf = _dest(dir, ".github/workflows/test.yaml")
                write(wf, "# an older template version\nname: Test\n")
                res = update(dir)
                @test wf in res.updated
                @test isempty(res.warnings)
            end
        end

        @testset "AD backends single source of truth (#821)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Numeric")
                scaffold(dir)
                n = length(EpiAwarePackageTools._ad_default_backends())

                # One `ad-*` codecov flag block per backend; the build-count
                # gate is that count plus the `unit` upload — the two can
                # never desync since both derive from `_AD_BACKENDS`.
                cov = read(joinpath(dir, "codecov.yml"), String)
                @test count(r"(?m)^  ad-", cov) == n
                @test occursin("after_n_builds: $(n + 1)", cov)

                # The `ad.yaml` caller's `backends:` JSON carries one entry
                # per backend too, so the actual CI matrix matches.
                adyaml = read(
                    _dest(dir, ".github/workflows/ad.yaml"),
                    String
                )
                @test occursin("backends:", adyaml)
                @test count("\"tag\":", adyaml) == n

                # `test/ad/setup.jl`'s `using` line covers every distinct
                # package a backend needs.
                setup = read(_dest(dir, "test/ad/setup.jl"), String)
                default_backends = EpiAwarePackageTools._ad_default_backends()
                for pkg in unique(b.pkg for b in default_backends)
                    @test occursin(pkg, setup)
                end

                # The `test/ad/scenarios.jl` starter seed has one `@testitem`
                # per backend.
                scenarios = read(
                    _dest(dir, "test/ad/scenarios.jl"),
                    String
                )
                @test count(r"(?m)^@testitem", scenarios) == n
            end

            @testset "reversediff compiled family tag (#386)" begin
                mktempdir() do dir
                    _fake_pkg(dir; name = "NumericRD")
                    scaffold(dir)
                    scenarios = read(
                        _dest(dir, "test/ad/scenarios.jl"), String
                    )
                    # The compiled variant carries only its own tag: no
                    # bare `:reversediff` family tag, since that would
                    # collide with the tape entry's own standalone tag and
                    # filtering by `:reversediff` would silently also
                    # select the compiled backend.
                    @test occursin(
                        "tags = [:ad, :reversediff_compiled]", scenarios
                    )
                    @test !occursin(
                        "tags = [:ad, :reversediff, :reversediff_compiled]",
                        scenarios
                    )
                    # The tape entry is unaffected.
                    @test occursin("tags = [:ad, :reversediff]", scenarios)
                end
            end

            @testset "enzyme codecov flags name the Enzyme ext (#386/#416)" begin
                # The Enzyme jobs are the only AD jobs that load one of the
                # package's extensions, so they are the only AD flags that
                # may claim anything under `ext/`. They claim the Enzyme
                # extension file, not the directory: a directory claim
                # charges them for every OTHER extension too, which is #180
                # one level down (#416).
                mktempdir() do dir
                    _fake_pkg(dir; name = "NumericEnzyme")
                    proj = joinpath(dir, "Project.toml")
                    write(
                        proj,
                        read(proj, String) *
                            "\n[weakdeps]\n" *
                            "Enzyme = " *
                            "\"7da242da-08ed-463a-9acd-ee780be4f1d9\"\n" *
                            "Plots = " *
                            "\"91a5bcdd-55d7-5caf-9e0b-520d859cae80\"\n" *
                            "\n[extensions]\n" *
                            "NumericEnzymeEnzymeExt = \"Enzyme\"\n" *
                            "NumericEnzymePlotsExt = \"Plots\"\n"
                    )
                    scaffold(dir)
                    cov = read(joinpath(dir, "codecov.yml"), String)
                    blocks = split(cov, r"(?=^  ad-)"m)
                    tested = String[]
                    for block in blocks
                        m = match(r"^  (ad-\S+):", block)
                        m === nothing && continue
                        flag = m.captures[1]
                        push!(tested, flag)
                        enzyme = flag in
                            ("ad-enzyme-forward", "ad-enzyme-reverse")
                        @test occursin(
                            "ext/NumericEnzymeEnzymeExt.jl", block
                        ) == enzyme
                        # Never the bare directory, and never the unrelated
                        # extension, under any AD flag.
                        @test !occursin("      - ext\n", block)
                        @test !occursin("NumericEnzymePlotsExt", block)
                    end
                    @test "ad-enzyme-forward" in tested
                    @test "ad-enzyme-reverse" in tested
                    # `unit` still claims the whole directory: that job loads
                    # every weakdep.
                    unit = split(cov, "  unit:")[2]
                    @test occursin("- ext", split(unit, "carryforward")[1])
                end
                # An extension triggered by Enzyme plus another weakdep still
                # matches, and a package with no Enzyme extension claims none.
                mktempdir() do dir
                    _fake_pkg(dir; name = "NumericMulti")
                    proj = joinpath(dir, "Project.toml")
                    write(
                        proj,
                        read(proj, String) *
                            "\n[weakdeps]\n" *
                            "Enzyme = " *
                            "\"7da242da-08ed-463a-9acd-ee780be4f1d9\"\n" *
                            "ChainRulesCore = " *
                            "\"d360d2e6-b24c-11e9-a2a3-2a2ae2dbcce4\"\n" *
                            "\n[extensions]\n" *
                            "NumericMultiRulesExt = [\"ChainRulesCore\", " *
                            "\"Enzyme\"]\n"
                    )
                    scaffold(dir)
                    cov = read(joinpath(dir, "codecov.yml"), String)
                    fwd = split(cov, "  ad-enzyme-forward:")[2]
                    @test occursin(
                        "ext/NumericMultiRulesExt.jl",
                        split(fwd, "carryforward")[1]
                    )
                end
                mktempdir() do dir
                    _fake_pkg(dir; name = "NumericNoExt")
                    scaffold(dir)
                    cov = read(joinpath(dir, "codecov.yml"), String)
                    for block in split(cov, r"(?=^  ad-)"m)
                        occursin(r"^  ad-", block) || continue
                        @test !occursin("- ext", block)
                    end
                end
                # Reading the `[extensions]` table must degrade to "no
                # extension paths" rather than throwing. The unparseable case
                # is the real one: an unsubstituted template still holding
                # `{{PLACEHOLDER}}` tokens is not valid TOML.
                mktempdir() do dir
                    @test _backend_extension_files(dir, "Enzyme") == String[]
                    proj = joinpath(dir, "Project.toml")
                    write(proj, "name = \"{{PACKAGE}}\"\nuuid = {{UUID}}\n")
                    @test _backend_extension_files(dir, "Enzyme") == String[]
                    write(proj, "name = \"Gadget\"\n")
                    @test _backend_extension_files(dir, "Enzyme") == String[]
                    # `extensions` present but not a table at all.
                    write(proj, "name = \"Gadget\"\nextensions = \"nope\"\n")
                    @test _backend_extension_files(dir, "Enzyme") == String[]
                    # A bare-string trigger is matched, not dropped, and a
                    # non-Enzyme backend never claims anything.
                    write(
                        proj,
                        "name = \"Gadget\"\n\n[extensions]\n" *
                            "GadgetEnzymeExt = \"Enzyme\"\n"
                    )
                    @test _backend_extension_files(dir, "Enzyme") ==
                        ["ext/GadgetEnzymeExt.jl"]
                    @test _backend_extension_files(dir, "ForwardDiff") ==
                        String[]
                end
            end

            @testset "round-trip: adding a 7th backend" begin
                n_all = length(EpiAwarePackageTools._AD_BACKENDS)
                n = length(EpiAwarePackageTools._ad_default_backends())
                push!(
                    EpiAwarePackageTools._AD_BACKENDS,
                    (
                        alt = "FakeAD", header = "FakeAD", slug = "ad-fakead",
                        tag = "fakead", pkg = "FakeADPkg",
                    )
                )
                try
                    mktempdir() do dir
                        _fake_pkg(dir; name = "Numeric7")
                        scaffold(dir)
                        n7 = length(EpiAwarePackageTools._ad_default_backends())
                        @test n7 == n + 1

                        cov = read(joinpath(dir, "codecov.yml"), String)
                        @test count(r"(?m)^  ad-", cov) == n7
                        @test occursin("after_n_builds: $(n7 + 1)", cov)
                        @test occursin("ad-fakead", cov)

                        adyaml = read(
                            _dest(dir, ".github/workflows/ad.yaml"),
                            String
                        )
                        @test count("\"tag\":", adyaml) == n7
                        @test occursin("\"fakead\"", adyaml)

                        setup = read(
                            _dest(dir, "test/ad/setup.jl"),
                            String
                        )
                        @test occursin("FakeADPkg", setup)

                        scenarios = read(
                            _dest(dir, "test/ad/scenarios.jl"), String
                        )
                        @test count(r"(?m)^@testitem", scenarios) == n7
                        @test occursin("fakead", scenarios)
                    end
                finally
                    pop!(EpiAwarePackageTools._AD_BACKENDS)
                end
                @test length(EpiAwarePackageTools._AD_BACKENDS) == n_all
            end

            @testset "update() refreshes an already-adopted package" begin
                # A package scaffolds against the current backend set, then a
                # 7th backend is added and `update()` is run again — the
                # managed `ad.yaml` `with: backends:` block must refresh to
                # 7, not freeze at whatever `scaffold` first wrote (the #73
                # with:-preservation mechanism must not treat this
                # kit-managed value as a package-owned override).
                # A bare sync keeps the committed backend set (#566), so the
                # new backend stays off until the package opts in with
                # `ad_backends`.
                n_all = length(EpiAwarePackageTools._AD_BACKENDS)
                n = length(EpiAwarePackageTools._ad_default_backends())
                mktempdir() do dir
                    _fake_pkg(dir; name = "Numeric7Update")
                    scaffold(dir)
                    adyaml = read(
                        _dest(dir, ".github/workflows/ad.yaml"), String
                    )
                    @test count("\"tag\":", adyaml) == n

                    push!(
                        EpiAwarePackageTools._AD_BACKENDS,
                        (
                            alt = "FakeAD", header = "FakeAD",
                            slug = "ad-fakead", tag = "fakead",
                            pkg = "FakeADPkg",
                        )
                    )
                    try
                        update(dir)
                        adyaml2 = read(
                            _dest(dir, ".github/workflows/ad.yaml"),
                            String
                        )
                        @test count("\"tag\":", adyaml2) == n
                        @test !occursin("\"fakead\"", adyaml2)
                        keys = vcat(
                            EpiAwarePackageTools._ad_default_backend_keys(),
                            ["fakead"]
                        )
                        update(dir; ad_backends = keys)
                        adyaml3 = read(
                            _dest(dir, ".github/workflows/ad.yaml"),
                            String
                        )
                        @test count("\"tag\":", adyaml3) == n + 1
                        @test occursin("\"fakead\"", adyaml3)
                        cov2 = read(joinpath(dir, "codecov.yml"), String)
                        @test occursin("after_n_builds: $(n + 2)", cov2)
                    finally
                        pop!(EpiAwarePackageTools._AD_BACKENDS)
                    end
                end
                @test length(EpiAwarePackageTools._AD_BACKENDS) == n_all
            end
        end

        @testset "ad_backends selection (#566, #436, #437)" begin
            keysof(dir) = EpiAwarePackageTools._detect_ad_backends(dir)
            @testset "default set leaves Reactant and runtime variants off" begin
                mktempdir() do dir
                    _fake_pkg(dir; name = "AdDefault")
                    scaffold(dir)
                    got = keysof(dir)
                    @test "reactant" ∉ got
                    @test "enzyme_forward_runtime" ∉ got
                    @test "enzyme_forward" in got
                    ad = read(_dest(dir, ".github/workflows/ad.yaml"), String)
                    @test !occursin("Reactant", ad)
                end
            end
            @testset "selection drives every surface" begin
                mktempdir() do dir
                    _fake_pkg(dir; name = "AdPick")
                    sel = ["forwarddiff", "reactant", "enzyme_reverse_runtime"]
                    scaffold(dir; ad_backends = sel)
                    @test keysof(dir) == [
                        b.tag for b in EpiAwarePackageTools._AD_BACKENDS
                            if b.tag in sel
                    ]
                    cov = read(joinpath(dir, "codecov.yml"), String)
                    @test count(r"(?m)^  ad-", cov) == 3
                    @test occursin("ad-reactant", cov)
                    @test occursin("ad-enzyme-reverse-runtime", cov)
                    @test occursin("after_n_builds: 4", cov)
                    readme = read(joinpath(dir, "README.md"), String)
                    @test occursin(
                        "| ForwardDiff | Enzyme reverse (runtime) " *
                            "| Reactant |", readme
                    )
                    @test !occursin("Mooncake", readme)
                    seed = read(
                        _dest(
                            dir,
                            "test/ADFixtures/src/ADFixtures.jl"
                        ), String
                    )
                    @test occursin("AutoReactant()", seed)
                    @test occursin(
                        "Enzyme.set_runtime_activity(Enzyme.Reverse)", seed
                    )
                    @test occursin(
                        "using ADTypes: AutoForwardDiff, " *
                            "AutoEnzyme, AutoReactant", seed
                    )
                    proj = read(_dest(dir, "test/ad/Project.toml"), String)
                    @test occursin("Reactant = ", proj)
                    @test occursin("Enzyme = ", proj)
                    @test !occursin("Mooncake", proj)
                    @test !occursin("ReverseDiff", proj)
                end
            end
            @testset "plain Enzyme is the default constructor" begin
                ctors = EpiAwarePackageTools._AD_BACKEND_CTORS
                @test ctors["enzyme_forward"] ==
                    "AutoEnzyme(mode = Enzyme.Forward)"
            end
            @testset "a bare update keeps the committed choice" begin
                mktempdir() do dir
                    _fake_pkg(dir; name = "AdKeep")
                    sel = ["forwarddiff", "reactant"]
                    scaffold(dir; ad_backends = sel)
                    update(dir)
                    @test keysof(dir) == sel
                    # A comma-separated string is accepted too.
                    update(dir; ad_backends = "forwarddiff,mooncake_forward")
                    @test keysof(dir) == ["forwarddiff", "mooncake_forward"]
                end
            end
            @testset "Enzyme reverse also runs on the oldest Julia (#784)" begin
                floor = ".github/workflows/ad-floor.yaml"
                mktempdir() do dir
                    _fake_pkg(dir; name = "AdFloor")
                    scaffold(dir; ad_shards = Dict("enzyme_reverse" => 2))
                    yaml = read(_dest(dir, floor), String)
                    tags = [
                        m.captures[1]
                            for m in eachmatch(r"\"tag\":\"([^\"]+)\"", yaml)
                    ]
                    @test tags == ["enzyme_reverse"]
                    @test occursin("julia_versions: '[\"min\"]'", yaml)
                    @test occursin("coverage: false", yaml)
                    @test occursin("shards: '{\"enzyme_reverse\":2}'", yaml)
                    # Pull requests into `dev` do not wait for it.
                    @test occursin("branches: [main]", yaml)
                    @test occursin("github.head_ref == 'dev'", yaml)
                    # A push to the open release pull request does not start it.
                    @test !occursin("synchronize", yaml)
                    @test !occursin("{{AD_", yaml)
                end
                mktempdir() do dir
                    _fake_pkg(dir; name = "AdFloorBranch")
                    scaffold(dir; integration_branch = "next/release")
                    head = "github.head_ref == 'next/release'"
                    @test occursin(head, read(_dest(dir, floor), String))
                    # A sync with nothing passed keeps the branch.
                    update(dir)
                    @test occursin(head, read(_dest(dir, floor), String))
                    update(dir; integration_branch = "dev")
                    yaml = read(_dest(dir, floor), String)
                    @test occursin("github.head_ref == 'dev'", yaml)
                    @test_throws ErrorException update(
                        dir; integration_branch = "it's"
                    )
                end
                mktempdir() do dir
                    _fake_pkg(dir; name = "NoEnzyme")
                    scaffold(dir; ad_backends = ["forwarddiff"])
                    @test !isfile(_dest(dir, floor))
                end
                mktempdir() do dir
                    _fake_pkg(dir; name = "NoADFloor")
                    scaffold(dir; ad = false)
                    @test !isfile(_dest(dir, floor))
                end
            end

            @testset "test_folders adds a job per folder (opt-in)" begin
                mktempdir() do dir
                    _fake_pkg(dir; name = "OwnEnv")
                    scaffold(dir)
                    yaml() = read(
                        _dest(dir, ".github/workflows/test.yaml"), String
                    )
                    codecov() = read(joinpath(dir, "codecov.yml"), String)
                    before = (yaml(), codecov())
                    @test !occursin("ad-backend.yml", before[1])
                    # Empty, the default, changes nothing.
                    res = update(dir; test_folders = String[])
                    @test (yaml(), codecov()) == before
                    @test !(".github/workflows/test.yaml" in res.updated) ||
                        yaml() == before[1]

                    env = joinpath(dir, "test", "petri")
                    mkpath(env)
                    @test_throws "test/petri/Project.toml" update(
                        dir; test_folders = ["petri"]
                    )
                    write(
                        joinpath(env, "Project.toml"),
                        "[deps]\nOwnEnv = " *
                            "\"00000000-0000-0000-0000-000000000000\"\n"
                    )
                    write(joinpath(env, "runtests.jl"), "")
                    update(dir; test_folders = ["petri"])
                    job = yaml()
                    @test count("ad-backend.yml@", job) == 1
                    @test occursin("\n  petri:\n", job)
                    @test occursin("name: Tests\n", job)
                    @test occursin("test_project: test/petri\n", job)
                    @test occursin("flag: petri\n", job)
                    n = length(EpiAwarePackageTools._ad_default_backends())
                    @test occursin("after_n_builds: $(n + 2)", codecov())
                    # A bare resync keeps the job.
                    update(dir)
                    @test yaml() == job
                    # An empty list removes it.
                    update(dir; test_folders = String[])
                    @test yaml() == before[1]
                    @test codecov() == before[2]
                end
            end

            @testset "test_folders names are checked and pins mirrored" begin
                mktempdir() do dir
                    _fake_pkg(dir; name = "OwnEnv")
                    for name in ("ad", "jet", "minimum", "test/petri", "a b")
                        @test_throws "test_folders" scaffold_inputs(
                            dir; test_folders = [name]
                        )
                    end
                    proj = joinpath(dir, "Project.toml")
                    open(proj, "a") do io
                        print(
                            io, "\n[deps]\nSib = ",
                            "\"11111111-1111-1111-1111-111111111111\"\n",
                            "[sources]\nSib = {url = ",
                            "\"https://github.com/EpiAware/Sib.jl\", ",
                            "rev = \"abc\"}\n"
                        )
                    end
                    env = joinpath(dir, "test", "petri")
                    mkpath(env)
                    write(
                        joinpath(env, "Project.toml"),
                        "[deps]\nOwnEnv = " *
                            "\"00000000-0000-0000-0000-000000000000\"\n"
                    )
                    write(joinpath(env, "runtests.jl"), "")
                    scaffold(dir; test_folders = ["petri"])
                    held = Pkg.TOML.parsefile(joinpath(env, "Project.toml"))
                    @test held["sources"]["Sib"]["rev"] == "abc"
                    @test EpiAwarePackageTools._detect_test_folders(dir) ==
                        ["petri"]
                end
            end

            @testset "ad_shards renders only when set and is recovered" begin
                mktempdir() do dir
                    _fake_pkg(dir; name = "AdShard")
                    scaffold(dir)
                    ad = read(_dest(dir, ".github/workflows/ad.yaml"), String)
                    @test !occursin("shards:", ad)
                    update(dir; ad_shards = Dict("enzyme_reverse" => 2))
                    ad = read(_dest(dir, ".github/workflows/ad.yaml"), String)
                    @test occursin("shards: '{\"enzyme_reverse\":2}'", ad)
                    update(dir)
                    ad = read(_dest(dir, ".github/workflows/ad.yaml"), String)
                    @test occursin("shards: '{\"enzyme_reverse\":2}'", ad)
                    @test_throws ArgumentError update(
                        dir; ad_shards = Dict("reactant" => 2)
                    )
                    # Codecov counts one upload per shard (#567).
                    n = length(EpiAwarePackageTools._ad_default_backends())
                    cov = read(joinpath(dir, "codecov.yml"), String)
                    @test occursin("after_n_builds: $(n + 2)", cov)
                    update(dir; ad_shards = Dict("enzyme_reverse" => 3))
                    cov = read(joinpath(dir, "codecov.yml"), String)
                    @test occursin("after_n_builds: $(n + 3)", cov)
                    # Recovered shards for a backend that `ad_backends` turns
                    # off are dropped silently, not an error.
                    update(
                        dir; ad_backends = ["forwarddiff", "mooncake_reverse"]
                    )
                    ad = read(_dest(dir, ".github/workflows/ad.yaml"), String)
                    @test !occursin(r"(?m)^\s*shards:", ad)
                    cov = read(joinpath(dir, "codecov.yml"), String)
                    @test occursin("after_n_builds: 3", cov)
                end
            end
            @testset "warns on reactant and on missing env deps" begin
                mktempdir() do dir
                    _fake_pkg(dir; name = "AdWarn")
                    scaffold(dir)
                    # Enabling reactant on an existing package: its seeded
                    # envs have no Reactant dep, and DI has no Reactant backend.
                    quiet = Base.CoreLogging.NullLogger()
                    r = Base.CoreLogging.with_logger(quiet) do
                        update(
                            dir;
                            ad_backends = vcat(
                                EpiAwarePackageTools._ad_default_backend_keys(),
                                ["reactant"]
                            )
                        )
                    end
                    ws = join(r.warnings, "\n")
                    @test occursin("no Reactant backend", ws)
                    @test occursin(
                        "test/ad/Project.toml has no [deps] entry for Reactant",
                        ws
                    )
                    @test occursin("Reactant = \"3c362404", ws)
                    @test occursin("test/ADFixtures/Project.toml has no", ws)
                    @test any(w -> occursin("Reactant", w), r.warnings)
                end
                mktempdir() do dir
                    _fake_pkg(dir; name = "AdNoWarn")
                    scaffold(dir)
                    r = update(dir)
                    @test !any(w -> occursin("[deps] entry", w), r.warnings)
                end
            end
            @testset "unknown or empty selections error clearly" begin
                mktempdir() do dir
                    _fake_pkg(dir; name = "AdBad")
                    @test_throws ArgumentError scaffold(
                        dir; ad_backends = ["nope"]
                    )
                    @test_throws ArgumentError scaffold(
                        dir; ad_backends = String[]
                    )
                    err = try
                        scaffold(dir; ad_backends = ["nope"])
                    catch e
                        e
                    end
                    @test occursin("unknown", err.msg)
                    @test occursin("forwarddiff", err.msg)
                end
            end
        end

        @testset "update respects ad = false" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Tooly")
                scaffold(dir; ad = false)
                res = update(dir; ad = false)
                # No AD managed file appears in the update manifest.
                # Compared as whole native paths, not by `/`-bearing substring:
                # the manifest holds platform-separated paths, so an
                # `occursin("test/ad/", p)` here would simply never match on
                # Windows and the assertion would pass whatever the manifest
                # said.
                @test _dest(dir, ".github/workflows/ad.yaml") ∉ res.updated
                ad_dir = _dest(dir, "test/ad")
                @test !any(p -> startswith(p, ad_dir), res.updated)
                # The no-AD codecov is re-applied (not the AD-flagged one).
                @test !occursin(
                    "ad-forwarddiff",
                    read(joinpath(dir, "codecov.yml"), String)
                )
            end
        end

        @testset "scaffold_generate makes a fresh package then scaffolds it" begin
            mktempdir() do base
                dir = joinpath(base, "FreshPkg")
                res = scaffold_generate(
                    dir, "FreshPkg"; authors = [
                        "Ada " *
                            "Lovelace",
                    ]
                )
                # The package skeleton is laid down.
                @test isfile(joinpath(dir, "Project.toml"))
                @test isfile(joinpath(dir, "src", "FreshPkg.jl"))
                proj = read(joinpath(dir, "Project.toml"), String)
                @test occursin("name = \"FreshPkg\"", proj)
                # Substitution drew the new package's name through.
                qa = read(_dest(dir, "test/package/qa_config.jl"), String)
                @test occursin("using FreshPkg", qa)
                @test !occursin("{{", qa)
                # ad = true by default, so AD infra is present.
                @test isfile(_dest(dir, ".github/workflows/ad.yaml"))
            end
        end

        @testset "scaffold_generate without authors names contributors" begin
            mktempdir() do base
                dir = joinpath(base, "NoAuthors")
                scaffold_generate(dir, "NoAuthors")
                proj = read(joinpath(dir, "Project.toml"), String)
                @test occursin("\"NoAuthors contributors\"", proj)
                other = joinpath(base, "EmptyAuthors")
                @test_throws ArgumentError scaffold_generate(
                    other, "EmptyAuthors"; authors = String[]
                )
                @test !ispath(other)
            end
        end

        @testset "scaffold_generate seeds a passing ad = true AD suite out of the box (#217)" begin
            mktempdir() do base
                dir = joinpath(base, "FreshAdPkg")
                scaffold_generate(dir, "FreshAdPkg"; authors = ["Ada Lovelace"])
                fixtures = read(
                    _dest(dir, "test/ADFixtures/src/ADFixtures.jl"), String
                )
                scenarios = read(_dest(dir, "test/ad/scenarios.jl"), String)
                # Every backend `test/ad/scenarios.jl` calls
                # `test_working_backend(...)` for must have a matching seeded
                # `backends()` entry, or a fresh scaffold errors
                # (`ArgumentError: Collection is empty...`) on that backend
                # out of the box (#217). Before this the seed only ever
                # registered ForwardDiff.
                backend_calls = [
                    String(m.captures[1])
                        for m in eachmatch(
                            r"test_working_backend\(\"([^\"]+)\"\)", scenarios
                        )
                ]
                @test !isempty(backend_calls)
                for name in backend_calls
                    @test occursin("name = \"$name\"", fixtures)
                end
                @test !occursin("{{", fixtures)
                @test Meta.parseall(fixtures) isa Expr
                # The isolated AD env + ADFixtures env both carry every
                # backend package the seeded `backends()` now constructs.
                ad_proj = read(_dest(dir, "test/ad/Project.toml"), String)
                adfix_proj = read(
                    _dest(dir, "test/ADFixtures/Project.toml"), String
                )
                for pkg in ("Enzyme", "Mooncake", "ReverseDiff", "ForwardDiff")
                    @test occursin(pkg, ad_proj)
                    @test occursin(pkg, adfix_proj)
                end
            end
        end

        @testset "scaffold_generate's module docstring includes an example (#217)" begin
            mktempdir() do base
                dir = joinpath(base, "FreshDocPkg")
                scaffold_generate(
                    dir,
                    "FreshDocPkg"; authors = ["Ada Lovelace"]
                )
                src = read(_dest(dir, "src/FreshDocPkg.jl"), String)
                # `test_docstring_format` treats the module's own exported
                # symbol like any other and requires an Examples section with
                # a julia or jldoctest block (`@example` never expands in a
                # docstring, so it is not used).
                @test occursin("# Examples", src)
                @test occursin("```julia", src)
                @test !occursin("@example", src)
            end
        end

        @testset "scaffold_generate with ad = false opts out" begin
            mktempdir() do base
                dir = joinpath(base, "ToolPkg")
                scaffold_generate(dir, "ToolPkg"; authors = ["Ada"], ad = false)
                @test isfile(joinpath(dir, "src", "ToolPkg.jl"))
                @test !isfile(_dest(dir, ".github/workflows/ad.yaml"))
                @test !isdir(_dest(dir, "test/ad"))
            end
        end

        @testset "managed README badge block" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                body = "# Wombat\n\nIntro paragraph.\n\n## Usage\nstuff\n"
                readme = joinpath(dir, "README.md")
                write(readme, body)

                # First update injects the marker block after the title and
                # leaves the body untouched.
                res = update(dir; ad = false)
                @test res.readme === :injected
                txt = read(readme, String)
                @test occursin("<!-- badges:start -->", txt)
                @test occursin("<!-- badges:end -->", txt)
                @test occursin("Intro paragraph.", txt)
                @test occursin("## Usage", txt)
                # Parameterised from REPO/PACKAGE — no hardcoded owner/repo.
                @test occursin("EpiAware/Wombat.jl", txt)
                # CD's five-column badge table shape with the Downloads column.
                @test occursin("**Documentation**", txt)
                @test occursin("**Downloads**", txt)
                @test occursin("juliapkgstats.com/pkg/Wombat", txt)
                # Default docs badges point at the project-pages URL, not a
                # custom subdomain.
                @test occursin("epiaware.org/Wombat.jl/stable/", txt)
                @test occursin("epiaware.org/Wombat.jl/dev/", txt)
                @test !occursin("wombat.epiaware.org", txt)
                # ad = false: no per-backend AD badge rows.
                @test !occursin("AD ForwardDiff", txt)
                @test !occursin("ad-forwarddiff", txt)

                # A second update is idempotent (refresh, no content change).
                before = read(readme, String)
                res2 = update(dir; ad = false)
                @test res2.readme === :refreshed
                @test read(readme, String) == before

                # Editing only outside the markers is preserved; the block is
                # re-rendered in place without disturbing the surrounding text.
                edited = replace(
                    read(readme, String),
                    "Intro paragraph." => "Edited intro."
                )
                write(readme, edited * "\n\nNew trailing section.\n")
                update(dir; ad = false)
                final = read(readme, String)
                @test occursin("Edited intro.", final)
                @test occursin("New trailing section.", final)
                @test count("<!-- badges:start -->", final) == 1
            end
        end

        @testset "badge block opts into AD rows with ad = true" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Numeric")
                write(joinpath(dir, "README.md"), "# Numeric\n\nbody\n")
                update(dir; ad = true)
                txt = read(joinpath(dir, "README.md"), String)
                # One aggregate AD status badge in Build Status (we ship a
                # single `ad.yaml`, not six per-backend workflows).
                @test occursin(
                    "[![AD](https://github.com/EpiAware/Numeric.jl/actions/" *
                        "workflows/ad.yaml/badge.svg?branch=main)]", txt
                )
                # The six per-backend coverage flag badges are kept.
                @test occursin("cov ForwardDiff", txt)
                @test occursin("flag=ad-forwarddiff", txt)
                @test occursin("cov Mooncake forward", txt)
                # No per-backend status badges (those URLs would 404).
                @test !occursin("AD ForwardDiff", txt)
                @test !occursin("workflows/ad-forwarddiff.yaml", txt)
            end
        end

        @testset "scaffold creates a README with badges when absent" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Fresh")
                res = scaffold(dir; ad = false)
                @test res.readme === :created
                txt = read(joinpath(dir, "README.md"), String)
                @test occursin("# Fresh", txt)
                @test occursin("<!-- badges:start -->", txt)
                # The package-owned seed carries the body sections.
                @test occursin("## Why Fresh?", txt)
                @test occursin("## Getting started", txt)
                # The install step reads as for a registered package.
                @test occursin("Pkg.add(\"Fresh\")", txt)
                @test findfirst("## Installation", txt)[1] <
                    findfirst("## Getting started", txt)[1]
                # Seeded in the slot #292 puts it in: after Getting started,
                # before the Documentation section.
                @test occursin("## Related packages", txt)
                @test findfirst("## Getting started", txt)[1] <
                    findfirst("## Related packages", txt)[1] <
                    findfirst("## Where to learn more", txt)[1]
                @test occursin("## Where to learn more", txt)
                # The org does not use GitHub Discussions.
                @test !occursin("discussions", lowercase(txt))
                @test occursin("[GitHub Repository](https://github.com/", txt)
                # The BibTeX citation is no longer inlined in the seed — the
                # citation content lives in CITATION.cff (#67).
                @test !occursin("```bibtex", txt)
            end
        end

        @testset "scaffold appends the managed standard sections" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Fresh")
                res = scaffold(dir; ad = false)
                @test res.standard_sections === :injected
                txt = read(joinpath(dir, "README.md"), String)
                # The three managed sections sit between the markers.
                @test occursin("<!-- standard-sections:start -->", txt)
                @test occursin("<!-- standard-sections:end -->", txt)
                @test occursin("## Contributing", txt)
                @test occursin("## How to cite", txt)
                @test occursin("## Code of conduct", txt)
                # Contributing precedes the citation section (the order
                # STANDARD_README_SECTIONS requires).
                @test findfirst("## Contributing", txt)[1] <
                    findfirst("## How to cite", txt)[1]
                # How to cite names CITATION.cff and links the repository page,
                # not the file: a link to the file on `main` is a 404 until the
                # file is released, and a bare relative link fails Documenter
                # linkcheck. CoC at the org COC.
                @test occursin("`CITATION.cff` in the repository root", txt)
                @test occursin(
                    "[repository page](https://github.com/EpiAware/Fresh.jl)",
                    txt
                )
                @test !occursin("blob/main/CITATION.cff", txt)
                @test occursin("CODE_OF_CONDUCT.md", txt)
                # Parameterised, no hardcoded owner/repo.
                @test occursin("EpiAware/Fresh.jl", txt)
                @test occursin(
                    "EpiAware/.github/blob/main/CODE_OF_CONDUCT.md",
                    txt
                )
                # ad = false and no DOI passed: no version-DOI line.
                @test !occursin("doi.org", txt)

                # The managed `## How to cite` heading satisfies the citation
                # group of STANDARD_README_SECTIONS, so the scaffolded README
                # passes the kit's own README-sections quality check out of the
                # box, with no hand-authored License/Supporting section (#201).
                headings = EpiAwarePackageTools._readme_headings(txt)
                @test EpiAwarePackageTools._has_section(
                    headings,
                    EpiAwarePackageTools.STANDARD_README_SECTIONS[end]
                )

                # A second update refreshes the block in place, idempotently.
                before = read(joinpath(dir, "README.md"), String)
                ures = update(dir; ad = false)
                @test ures.standard_sections === :refreshed
                @test read(joinpath(dir, "README.md"), String) == before
                @test count("<!-- standard-sections:start -->", before) == 1

                # An edit outside the markers survives the refresh.
                edited = replace(before, "## Why Fresh?" => "## Why Fresh?!")
                write(
                    joinpath(dir, "README.md"),
                    edited * "\n\n## Extra package section\n"
                )
                update(dir; ad = false)
                final = read(joinpath(dir, "README.md"), String)
                @test occursin("## Why Fresh?!", final)
                @test occursin("## Extra package section", final)
                @test count("<!-- standard-sections:start -->", final) == 1
            end
        end

        @testset "standard-sections DOI line follows a persisted DOI" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Fresh")
                scaffold(
                    dir; ad = false, doi = "10.5281/zenodo.18474651",
                    zenodo_badge = "1046740844"
                )
                txt = read(joinpath(dir, "README.md"), String)
                # The How-to-cite section references the version DOI, recovered
                # from the README DOI badge on the next sync.
                @test occursin("https://doi.org/10.5281/zenodo.18474651", txt)
                update(dir; ad = false)  # no doi re-passed -> read back
                @test occursin(
                    "https://doi.org/10.5281/zenodo.18474651",
                    read(joinpath(dir, "README.md"), String)
                )
            end
        end

        @testset "a marker-less README with its own sections is left alone" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Fresh")
                body = "# Fresh\n\nIntro.\n\n## Contributing\n\n" *
                    "Our own prose.\n\n## Usage\n\nKeep me.\n"
                write(joinpath(dir, "README.md"), body)
                res = update(dir; ad = false)
                @test res.standard_sections === :unmarked
                txt = read(joinpath(dir, "README.md"), String)
                @test occursin("Our own prose.", txt)
                @test !occursin("standard-sections:start", txt)
                @test any(
                    w -> occursin("standard-sections:start", w), res.warnings
                )
            end
        end

        @testset "CITATION.cff is package-owned and write-once (#67)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Fresh")
                res = scaffold(dir; ad = false)
                @test res.citation === :created
                cff = joinpath(dir, "CITATION.cff")
                @test isfile(cff)
                txt = read(cff, String)
                @test occursin("cff-version: 1.2.0", txt)
                @test occursin("title: \"Fresh.jl\"", txt)
                @test occursin("EpiAware/Fresh.jl", txt)
                # Authors threaded from Project.toml as CFF author entries.
                @test occursin("- name: \"Ada Lovelace\"", txt)
                # No placeholder DOI: the doi field is omitted until a real one
                # is known, never seeded as `XXXXXXX` (release-prep, #67).
                @test !occursin("XXXXXXX", txt)
                @test !occursin("doi:", txt)

                # When a DOI is known it is written as a real doi field.
                mktempdir() do d2
                    _fake_pkg(d2; name = "Cited")
                    scaffold(
                        d2; ad = false, doi = "10.5281/zenodo.18474651",
                        zenodo_badge = "1046740844"
                    )
                    ctxt = read(joinpath(d2, "CITATION.cff"), String)
                    @test occursin("doi: \"10.5281/zenodo.18474651\"", ctxt)
                    @test !occursin("XXXXXXX", ctxt)
                end

                # A hand-edited CITATION.cff survives update untouched. `update`
                # seeds a missing file (#322, tested separately below) but still
                # never rewrites one that already exists.
                custom = txt * "\nversion: 1.2.3\n"
                write(cff, custom)
                ures = update(dir; ad = false)
                @test ures.citation === :preserved
                @test read(cff, String) == custom

                # A second scaffold preserves it too.
                sres = scaffold(dir; ad = false)
                @test sres.citation === :preserved
                @test read(cff, String) == custom
            end
        end

        @testset "update seeds a missing CITATION.cff (#322)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "PreCitation")
                scaffold(dir; ad = false)
                cff = joinpath(dir, "CITATION.cff")
                @test isfile(cff)
                # Simulate a package that adopted the template before CITATION
                # seeding existed (#67): the managed "How to cite" section
                # `update` re-renders on every sync links to CITATION.cff
                # unconditionally, so without this, `update` could never make
                # that link resolve -- a permanent 404 once the README reaches
                # a linkchecked docs build.
                rm(cff)
                res = update(dir; ad = false)
                @test res.citation === :created
                @test isfile(cff)
                txt = read(cff, String)
                @test occursin("title: \"PreCitation.jl\"", txt)

                # Write-once still holds: a second update never rewrites the
                # file it just created.
                custom = txt * "\nversion: 1.2.3\n"
                write(cff, custom)
                res2 = update(dir; ad = false)
                @test res2.citation === :preserved
                @test read(cff, String) == custom
            end
        end

        @testset "LICENSE is package-owned and write-once" begin
            mktempdir() do dir
                _fake_pkg(
                    dir; name = "Wombat",
                    authors = "[\"Ada Lovelace\"]"
                )
                # scaffold writes the MIT licence by default with holder + year.
                res = scaffold(dir)
                @test res.license === :created
                lic = joinpath(dir, "LICENSE")
                @test isfile(lic)
                txt = read(lic, String)
                @test occursin("MIT License", txt)
                @test occursin("Ada Lovelace", txt)
                @test occursin(string(year(now())), txt)
                @test !occursin("{{HOLDER}}", txt)
                @test !occursin("{{YEAR}}", txt)

                # A deliberate licence change must not be reverted by update.
                custom = "Custom proprietary licence — all rights reserved.\n"
                write(lic, custom)
                ures = update(dir)
                @test ures.license === :skipped
                @test read(lic, String) == custom

                # A second scaffold preserves the existing LICENSE too.
                sres = scaffold(dir)
                @test sres.license === :preserved
                @test read(lic, String) == custom
            end
        end

        @testset "scaffold license = Apache-2.0 writes Apache text" begin
            mktempdir() do dir
                _fake_pkg(
                    dir; name = "Wombat",
                    authors = "[\"Ada Lovelace\"]"
                )
                res = scaffold(dir; license = "Apache-2.0")
                @test res.license === :created
                txt = read(joinpath(dir, "LICENSE"), String)
                @test occursin("Apache License", txt)
                @test occursin("Version 2.0", txt)
                @test occursin("Ada Lovelace", txt)
                @test !occursin("MIT License", txt)
                @test !occursin("{{HOLDER}}", txt)
                @test !occursin("{{YEAR}}", txt)
            end
        end

        @testset "scaffold_inputs rejects an unsupported license" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                @test_throws ErrorException scaffold_inputs(
                    dir; license = "GPL-3.0"
                )
            end
        end

        @testset "scaffold_generate writes the license too" begin
            mktempdir() do base
                dir = joinpath(base, "GenPkg")
                res = scaffold_generate(
                    dir, "GenPkg"; authors = ["Ada"],
                    license = "Apache-2.0"
                )
                @test res.license === :created
                @test occursin(
                    "Apache License",
                    read(joinpath(dir, "LICENSE"), String)
                )
            end
        end

        @testset "update preserves a Dependabot-bumped reusable ref" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                caller = _dest(dir, ".github/workflows/test.yaml")
                # Simulate Dependabot bumping the reusable SHA in the live
                # caller (the case that used to fail self-drift).
                bumped = replace(
                    read(caller, String),
                    r"(tests\.yml@)\S+" =>
                        s"\1deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
                )
                write(caller, bumped)
                update(dir)
                after = read(caller, String)
                # update keeps the bumped ref (never reverts Dependabot) ...
                @test occursin(
                    "tests.yml@deadbeefdeadbeefdeadbeefdeadbeefdeadbeef", after
                )
                # ... the rest of the caller is still re-applied managed, and a
                # second update is idempotent on the preserved ref.
                update(dir)
                @test read(caller, String) == after
            end
        end

        @testset "update preserves a package-owned with: input (#73)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                caller = _dest(dir, ".github/workflows/test.yaml")
                # Simulate a package pinning a Julia floor/matrix on the
                # managed `test`/`downgrade-compat` callers, exactly the
                # override #73 reports being silently reverted.
                #
                # Both callers now carry a kit-seeded `with:` block (#246),
                # so a package overrides the seeded key rather than adding a
                # block of its own — the key is a seed default, and the
                # destination wins on it.
                before = read(caller, String)
                overridden = replace(
                    before,
                    r"(?m)^      julia_versions: .*$" => "      " *
                        "julia_versions: '[\"1.11\", \"1\"]'";
                    count = 1
                )
                overridden = replace(
                    overridden,
                    r"(?m)^      julia_version: .*$" =>
                        "      julia_version: '1.12'"
                )
                @test overridden != before
                write(caller, overridden)
                update(dir)
                after = read(caller, String)
                # The `with:` overrides survive the resync ...
                @test occursin("julia_versions: '[\"1.11\", \"1\"]'", after)
                @test occursin("julia_version: '1.12'", after)
                # ... the rest of the caller is still managed and re-applied,
                # and a second update is idempotent on the preserved inputs.
                update(dir)
                @test read(caller, String) == after
            end
        end

        @testset "update preserves a with: input on release-nudge.yaml" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                caller = _dest(dir, ".github/workflows/release-nudge.yaml")
                before = read(caller, String)
                # Unlike test.yaml/ad.yaml, this caller renders with no
                # `with:` block at all, so a package customising e.g.
                # `stale_days` adds one from scratch, directly between
                # `uses:` and `secrets:` (the exact shape #73 protects on
                # the other callers). Guards against a caller job with no
                # `secrets:` block ever again silently dropping this
                # override by falling outside `_CALLER_JOB`'s match.
                @test !occursin("with:", before)
                overridden = replace(
                    before,
                    r"(uses: \S+/release-nudge\.yml@\S+\r?\n)" =>
                        SubstitutionString(
                        "\\1    with:\n      stale_days: 30\n"
                    )
                )
                @test overridden != before
                write(caller, overridden)
                update(dir)
                after = read(caller, String)
                # The override survives the resync ...
                @test occursin("stale_days: 30", after)
                # ... and the rest of the caller (the SHA pin, the
                # trailing named secret) is still managed.
                @test occursin(
                    "EpiAware/.github/.github/workflows/release-nudge.yml@",
                    after
                )
                @test occursin(
                    "DOCUMENTER_KEY: \${{ secrets.DOCUMENTER_KEY }}", after
                )
                @test !occursin("secrets: inherit", after)
                # A second update is idempotent on the preserved input.
                update(dir)
                @test read(caller, String) == after
            end
        end

        @testset "no managed workflow installs the kit from git" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = true, benchmarks = true)
                series = EpiAwarePackageTools._kit_series()
                for f in readdir(
                        joinpath(
                            dir, ".github",
                            "workflows"
                        ); join = true
                    )
                    txt = read(f, String)
                    @test !occursin("EpiAwarePackageTools.jl\",", txt)
                    @test !occursin("{{KIT_SERIES}}", txt)
                end
                bench = read(
                    _dest(dir, ".github/workflows/benchmark.yaml"),
                    String
                )
                @test occursin("version = \"$series\"", bench)
            end
        end

        @testset "update keeps a Dependabot-widened compat bound" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                jet = _dest(dir, "test/jet/Project.toml")
                seeded = only(
                    match(
                        r"\[compat\][\s\S]*?JET = \"([^\"]*)\"", read(
                            jet,
                            String
                        )
                    ).captures
                )
                widened = seeded * ", 9.9"
                write(
                    jet, replace(
                        read(jet, String),
                        "JET = \"$seeded\"" => "JET = \"$widened\""
                    )
                )
                update(dir)
                @test occursin("JET = \"$widened\"", read(jet, String))
                # A bound that does not extend the kit's is the kit's to set.
                write(
                    jet, replace(
                        read(jet, String),
                        "JET = \"$widened\"" => "JET = \"0.1\""
                    )
                )
                update(dir)
                @test occursin("JET = \"$seeded\"", read(jet, String))
                # Runic stays in step with the pre-commit hook.
                fmt = _dest(dir, "test/formatter/Project.toml")
                ver = EpiAwarePackageTools._RUNIC_VERSION
                write(
                    fmt, replace(
                        read(fmt, String),
                        "Runic = \"$ver\"" => "Runic = \"$ver, 9\""
                    )
                )
                update(dir)
                @test occursin("Runic = \"$ver\"\n", read(fmt, String))
                # Dependabot leaves Runic and the stdlibs alone.
                dbot = read(_dest(dir, ".github/dependabot.yml"), String)
                @test occursin("dependency-name: \"Runic\"", dbot)
                @test occursin("dependency-name: \"Statistics\"", dbot)
            end
        end

        @testset "update preserves a Dependabot-bumped action pin (#215)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                # A managed workflow that directly pins third-party actions (not
                # only the org reusables). Dependabot's github-actions ecosystem
                # bumps these pins in the live repo just like a reusable SHA.
                wf = _dest(dir, ".github/workflows/version-on-demand.yaml")
                before = read(wf, String)
                @test occursin("actions/checkout@v7", before)
                # Simulate Dependabot bumping the third-party pin in the live
                # workflow (the case #215 reports being reverted on resync).
                bumped = replace(
                    before,
                    r"(uses:\s*actions/checkout@)\S+" => s"\1v99"
                )
                @test bumped != before
                write(wf, bumped)
                update(dir)
                after = read(wf, String)
                # update keeps the bumped pin (never reverts Dependabot,
                # regardless of the branch the resync runs on) ...
                @test occursin("actions/checkout@v99", after)
                @test !occursin("actions/checkout@v7", after)
                # ... and a second update is idempotent on the pin.
                update(dir)
                @test read(wf, String) == after
            end
        end

        @testset "update merges a package key into a managed with: block (#183)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                # `test.yaml`'s test caller renders its own non-empty `with:`
                # block from the template, so a package key added alongside it
                # used to be replaced wholesale on resync.
                caller = _dest(dir, ".github/workflows/test.yaml")
                before = read(caller, String)
                @test occursin("with:", before)
                # Also flip the managed `upload_coverage` value itself, so the
                # assertion below is on the VALUE the merge restores, not
                # merely a key the edit never touched.
                overridden = replace(
                    before,
                    r"([ \t]+)upload_coverage: true\r?\n" =>
                        s"\1upload_coverage: false\n\1coverage_flags: 'x'\n"
                )
                @test overridden != before
                write(caller, overridden)
                update(dir)
                after = read(caller, String)
                # The package key survives ...
                @test occursin("coverage_flags: 'x'", after)
                # ... and the kit-rendered key in the same block is still
                # managed (the template's value wins on a key collision).
                @test occursin("upload_coverage: true", after)
                @test !occursin("upload_coverage: false", after)
                # Idempotent on the merged block.
                update(dir)
                @test read(caller, String) == after
            end
        end

        @testset "update preserves a comment documenting a merged with: key (#212)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                # Symptom 1 (ad.yaml): a package-owned key preceded by a
                # multi-line guard comment, added alongside a job whose
                # `with:` block the template renders from scratch (`backends:`
                # only, no comment of its own). Before #212 the comment was
                # attached to the *preceding* key (`backends`) during parsing,
                # so it was dropped wholesale when that seeded key won.
                ad_caller = _dest(dir, ".github/workflows/ad.yaml")
                ad_before = read(ad_caller, String)
                @test occursin("backends:", ad_before)
                guard_comment = string(
                    "      # Count extension lines too (the Mooncake ext is " *
                        "exercised by\n",
                    "      # this suite). Re-added by hand (#88).\n"
                )
                ad_overridden = replace(
                    ad_before,
                    r"([ \t]+)(backends:[^\r\n]*\r?\n)" =>
                        SubstitutionString(
                        "\\1\\2" * guard_comment *
                            "\\1coverage_directories: 'src,ext'\n"
                    );
                    count = 1  # the `ad` job only, not the pinned Enzyme job
                )
                @test ad_overridden != ad_before
                write(ad_caller, ad_overridden)

                # Symptom 2 (test.yaml): a package-owned key inserted *before*
                # a template-rendered key that itself already carries a
                # preceding comment (`upload_coverage`). Before #212 the
                # package's own preceding comment was captured as a
                # continuation of the *previous* key instead of attached to
                # `coverage_directories`, and the template's own
                # `upload_coverage` comment was then duplicated onto the
                # relocated package key.
                cov_caller = _dest(dir, ".github/workflows/test.yaml")
                cov_before = read(cov_caller, String)
                @test occursin("upload_coverage:", cov_before)
                pkg_comment = string(
                    "      # Package extensions carry real code; count their\n",
                    "      # lines too. Re-added by hand (#88).\n"
                )
                cov_overridden = replace(
                    cov_before,
                    r"([ \t]+)(julia_versions:[^\r\n]*\r?\n)" =>
                        SubstitutionString(
                        "\\1\\2" * pkg_comment *
                            "\\1coverage_directories: 'src,ext'\n"
                    );
                    count = 1
                )
                @test cov_overridden != cov_before
                write(cov_caller, cov_overridden)

                update(dir)
                ad_after = read(ad_caller, String)
                cov_after = read(cov_caller, String)

                # The package key and its own guard comment both survive ...
                @test occursin("coverage_directories: 'src,ext'", ad_after)
                @test occursin("Count extension lines too", ad_after)
                @test occursin("coverage_directories: 'src,ext'", cov_after)
                @test occursin("Package extensions carry real code", cov_after)
                # ... exactly once each (no duplication) ...
                @test count("Count extension lines too", ad_after) == 1
                @test count(
                    "Package extensions carry real code",
                    cov_after
                ) == 1
                # ... and the template's own comment/key are neither dropped
                # nor duplicated by the merge.
                @test count("Collect coverage on the ubuntu leg", cov_after) ==
                    1
                @test occursin("upload_coverage:", cov_after)
                @test occursin("backends:", ad_after)

                # Idempotent on the merged block.
                update(dir)
                @test read(ad_caller, String) == ad_after
                @test read(cov_caller, String) == cov_after
            end
        end

        @testset "_merge_with_blocks keeps a destination's own dangling trailing comment" begin
            using EpiAwarePackageTools: _merge_with_blocks
            # A comment with no key after it at all (nothing between it and
            # the block's end) is package-owned unmatched content, exactly
            # like an extra key — it must survive the merge, not be dropped.
            seed = "    with:\n      backends: '[\"A\"]'\n"
            existing = "    with:\n      backends: '[\"A\"]'\n" *
                "      # dangling comment, no key follows\n"
            merged = _merge_with_blocks(seed, existing)
            @test occursin("dangling comment, no key follows", merged)
            @test count("dangling comment, no key follows", merged) == 1
            @test occursin("backends:", merged)
            # Idempotent: re-merging the already-merged block against the
            # same seed leaves it unchanged.
            @test _merge_with_blocks(seed, merged) == merged
        end

        @testset "_merge_with_blocks keeps a package-only key's multi-line value intact" begin
            using EpiAwarePackageTools: _merge_with_blocks
            # A package-owned key whose value spans multiple lines (e.g. a
            # YAML block list) has continuation lines that are neither a key
            # nor a comment/blank — they must stay attached to that key
            # through the merge, not get dropped or misfiled.
            seed = "    with:\n      backends: '[\"A\"]'\n"
            existing = "    with:\n      backends: '[\"A\"]'\n" *
                "      extra_matrix:\n        - x\n        - y\n"
            merged = _merge_with_blocks(seed, existing)
            @test occursin(
                "extra_matrix:\n        - x\n        - y", merged
            )
            @test occursin("backends:", merged)
            @test _merge_with_blocks(seed, merged) == merged
        end

        @testset "update preserves the downstreams list (#234)" begin
            using EpiAwarePackageTools: _preserve_downstreams
            entry = "'[{\"repo\":\"FakeOrg/Downstream.jl\"}]'"
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                wf = _dest(dir, ".github/workflows/downstream.yaml")
                before = read(wf, String)
                # The template seeds an empty list; the list itself is adopter
                # configuration, not managed content (#234).
                @test occursin("downstreams: '[]'", before)
                owned = replace(
                    before, "downstreams: '[]'" =>
                        "downstreams: " * entry
                )
                # Also drift the managed part of the file, to prove the resync
                # still repairs everything except the owned input.
                owned = replace(owned, "name: Downstream" => "name: Bogus")
                write(wf, owned)
                res = update(dir)
                after = read(wf, String)
                # The package-owned list survives the resync ...
                @test occursin("downstreams: " * entry, after)
                @test !occursin("downstreams: '[]'", after)
                # ... the rest of the workflow is still managed and re-applied
                # (the file stays a resynced managed file, not a preserved one)
                @test occursin("name: Downstream", after)
                @test !occursin("name: Bogus", after)
                @test wf in res.updated
                @test wf ∉ res.preserved
                # ... and a second update is idempotent on the list.
                update(dir)
                @test read(wf, String) == after
                # scaffold(force = true) re-lays the managed workflow but, like
                # every other destination-reading pass in `_emit` (Dependabot
                # pins, package-owned `with:` inputs), still keeps the committed
                # list: `force` overwrites package-owned *files*, it does not
                # discard configuration recovered from the repo.
                scaffold(dir; force = true)
                @test occursin("downstreams: " * entry, read(wf, String))
            end
            # A package that never set a list keeps the seed default: no
            # spurious preservation.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat2")
                scaffold(dir)
                wf = _dest(dir, ".github/workflows/downstream.yaml")
                before = read(wf, String)
                update(dir)
                @test read(wf, String) == before
                @test occursin("downstreams: '[]'", read(wf, String))
            end
            # First adoption (no destination yet) and a committed workflow that
            # sets no list at all both leave the template's seed alone.
            mktempdir() do dir
                seed = "    with:\n      downstreams: '[]'\n"
                dest = joinpath(dir, "downstream.yaml")
                @test _preserve_downstreams(seed, dest) == seed
                write(dest, "jobs:\n  downstream:\n    uses: x\n")
                @test _preserve_downstreams(seed, dest) == seed
                # A template with no `downstreams:` key is untouched.
                plain = "name: Test\n"
                @test _preserve_downstreams(plain, dest) == plain
            end
        end

        @testset "_detect_license recovers a committed licence (#235)" begin
            using EpiAwarePackageTools: _detect_license
            # A never-scaffolded target has nothing to recover.
            mktempdir() do dir
                @test _detect_license(dir) === nothing
                _fake_pkg(dir; name = "Wombat")
                @test _detect_license(dir) === nothing
            end
            # The managed README badge carries the value when Project.toml
            # declares nothing ...
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; license = "Apache-2.0", ad = false)
                @test _detect_license(dir) == "Apache-2.0"
            end
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = false)
                @test _detect_license(dir) == "MIT"
            end
            # ... with the Project.toml `license` field as a fallback for a
            # repo whose README carries no badge block yet.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                open(joinpath(dir, "Project.toml"), "a") do io
                    write(io, "license = \"Apache-2.0\"\n")
                end
                @test _detect_license(dir) == "Apache-2.0"
            end
        end

        @testset "_detect_license reads a committed licence file (S11)" begin
            using EpiAwarePackageTools: _detect_license
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                badge = "[![License: MIT](https://img.shields.io/badge/" *
                    "License-MIT-yellow.svg)](LICENSE)\n"
                write(joinpath(dir, "README.md"), badge)
                @test _detect_license(dir) == "MIT"
                # The file wins over a badge that says otherwise.
                write(
                    joinpath(dir, "LICENSE"),
                    "Apache License\nVersion 2.0, January 2004\n"
                )
                @test _detect_license(dir) == "Apache-2.0"
                # A file the kit does not recognise falls through to the badge.
                write(joinpath(dir, "LICENSE"), "Some other terms.\n")
                @test _detect_license(dir) == "MIT"
            end
        end

        @testset "_detect_license recovers a supported GPL licence" begin
            using EpiAwarePackageTools: _detect_license, _license_badge
            # A GPL adopter (a port of GPL'd code, whose licence is inherited
            # rather than the kit's to change) keeps its badge instead of
            # having it reset to the default.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                readme = "# Wombat\n\n" *
                    _license_badge("GPL-2.0-or-later") * "\n"
                write(joinpath(dir, "README.md"), readme)
                @test _detect_license(dir) == "GPL-2.0-or-later"
            end
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                open(joinpath(dir, "Project.toml"), "a") do io
                    write(io, "license = \"GPL-2.0-or-later\"\n")
                end
                @test _detect_license(dir) == "GPL-2.0-or-later"
            end
        end

        @testset "_detect_license canonicalises the spelling it finds" begin
            using EpiAwarePackageTools: _detect_license
            # SPDX identifiers are case-insensitive, so a declaration in
            # another case is the same licence and resolves to the canonical
            # spelling the badge and the bundled text are keyed on.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                open(joinpath(dir, "Project.toml"), "a") do io
                    write(io, "license = \"gpl-2.0-OR-later\"\n")
                end
                @test _detect_license(dir) == "GPL-2.0-or-later"
            end
        end

        @testset "_detect_license rejects an unsupported declaration" begin
            using EpiAwarePackageTools: _detect_license
            # A Project.toml licence the kit cannot badge stops the run,
            # naming the file and the value, rather than being replaced by the
            # default and published as a badge the package never chose.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                open(joinpath(dir, "Project.toml"), "a") do io
                    write(io, "license = \"GPL-3.0-only\"\n")
                end
                err = try
                    _detect_license(dir)
                catch e
                    e
                end
                @test err isa ErrorException
                @test occursin("Project.toml", err.msg)
                @test occursin("GPL-3.0-only", err.msg)
                @test occursin("not one of", err.msg)
            end
            # A string naming no licence at all cannot be resolved and cannot
            # be read as the default either, so it is refused with a message
            # saying what is wrong with it.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                open(joinpath(dir, "Project.toml"), "a") do io
                    write(io, "license = \"see the LICENSE file\"\n")
                end
                err = try
                    _detect_license(dir)
                catch e
                    e
                end
                @test err isa ErrorException
                @test occursin("not an SPDX identifier", err.msg)
                @test occursin("see the LICENSE file", err.msg)
            end
        end

        @testset "_detect_license reads the field over the badge" begin
            using EpiAwarePackageTools: _detect_license
            # The badge is rendered from the resolved licence, so it cannot
            # also decide it: the Project.toml field is what the package
            # declares and wins wherever the two disagree.
            for (badge, field) in
                (("MIT", "Apache-2.0"), ("Apache-2.0", "MIT"))
                mktempdir() do dir
                    _fake_pkg(dir; name = "Wombat")
                    write(joinpath(dir, "README.md"), _badge_readme(badge))
                    open(joinpath(dir, "Project.toml"), "a") do io
                        write(io, "license = \"$field\"\n")
                    end
                    @test _detect_license(dir) == field
                end
            end
            # A supported badge does not rescue an unsupported field.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                write(joinpath(dir, "README.md"), _badge_readme("MIT"))
                open(joinpath(dir, "Project.toml"), "a") do io
                    write(io, "license = \"GPL-3.0-only\"\n")
                end
                @test_throws ErrorException _detect_license(dir)
            end
        end

        @testset "_detect_license ignores an unbadgeable badge" begin
            using EpiAwarePackageTools: _detect_license
            # The badge is kit output, so a label the kit cannot render is
            # warned about and dropped, leaving the sync free to rewrite it.
            # A package with a hand-edited badge can repair itself.
            for label in ("GPL-3.0-only", "MIT License")
                mktempdir() do dir
                    _fake_pkg(dir; name = "Wombat")
                    write(joinpath(dir, "README.md"), _badge_readme(label))
                    detected = @test_logs(
                        (:warn,), match_mode = :any, _detect_license(dir)
                    )
                    @test detected === nothing
                end
            end
            # With a supported field to read, the bad badge is not consulted
            # and nothing is warned about.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                write(
                    joinpath(dir, "README.md"), _badge_readme("BSD-3-Clause")
                )
                open(joinpath(dir, "Project.toml"), "a") do io
                    write(io, "license = \"MIT\"\n")
                end
                @test (@test_logs _detect_license(dir)) == "MIT"
            end
        end

        @testset "_detect_license reads only a top-level license key" begin
            using EpiAwarePackageTools: _detect_license, scaffold_inputs
            # A `license` key under a table belongs to that table. Only the
            # top-level key is the package's own declaration.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                open(joinpath(dir, "Project.toml"), "a") do io
                    write(io, "\n[extras]\nlicense = \"GPL-3.0-only\"\n")
                end
                @test _detect_license(dir) === nothing
                @test scaffold_inputs(dir).LICENSE == "MIT"
            end
        end

        @testset "update stops on an unsupported declared licence" begin
            # A bare resync of a package declaring a licence the kit cannot
            # write stops rather than publishing a badge that contradicts the
            # package's own LICENSE file.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; license = "Apache-2.0", ad = false)
                _declare_license(dir, "GPL-3.0-only")
                @test_throws ErrorException update(dir; ad = false)
                readme = read(joinpath(dir, "README.md"), String)
                @test occursin("License: Apache-2.0", readme)
                @test !occursin("License: MIT", readme)
            end
        end

        @testset "update rewrites a badge naming another licence" begin
            # The badge the sync would repair cannot be what blocks the sync,
            # or a package carrying a hand-edited one has no way back.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = false)
                _declare_license(dir, "MIT")
                readme_path = joinpath(dir, "README.md")
                write(
                    readme_path,
                    replace(
                        read(readme_path, String),
                        "License: MIT" => "License: BSD-3-Clause",
                        "License-MIT" => "License-BSD--3--Clause"
                    )
                )
                update(dir; ad = false)
                readme = read(readme_path, String)
                @test occursin("License: MIT", readme)
                @test !occursin("BSD-3-Clause", readme)
            end
        end

        @testset "scaffold_inputs accepts only the supported licences" begin
            using EpiAwarePackageTools: scaffold_inputs, SUPPORTED_LICENSES
            # Named here rather than read from the constant, so dropping an
            # entry from it fails this test instead of shrinking what the
            # test checks.
            supported = ("MIT", "Apache-2.0", "GPL-2.0-or-later")
            @test Set(SUPPORTED_LICENSES) == Set(supported)
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                for good in supported
                    @test scaffold_inputs(dir; license = good).LICENSE == good
                    @test isfile(
                        joinpath(_templates_dir(), "LICENSE.$good")
                    )
                end
            end
            # A committed licence file does not widen the set: an id the kit
            # does not support is rejected whether or not the text is there.
            for bad in ("", "GPL-3.0-only", "not a licence")
                mktempdir() do dir
                    _fake_pkg(dir; name = "Wombat")
                    @test_throws ErrorException scaffold_inputs(
                        dir; license = bad
                    )
                    write(joinpath(dir, "LICENSE"), "licence text...\n")
                    @test_throws ErrorException scaffold_inputs(
                        dir; license = bad
                    )
                end
            end
        end

        @testset "scaffold license = GPL-2.0-or-later writes GPL text" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                res = scaffold(dir; license = "GPL-2.0-or-later", ad = false)
                @test res.license === :created
                txt = read(joinpath(dir, "LICENSE"), String)
                @test occursin("GNU GENERAL PUBLIC LICENSE", txt)
                @test occursin("Version 2, June 1991", txt)
                @test occursin("any later version", txt)
                @test !occursin("{{", txt)
                readme = read(joinpath(dir, "README.md"), String)
                @test occursin("License: GPL-2.0-or-later", readme)
            end
        end

        @testset "a COPYING repo is not given a second licence file" begin
            # `COPYING` is the GNU convention, so a GPL adopter's licence text
            # is already there and the kit must leave it alone.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                write(joinpath(dir, "COPYING"), "GPL licence text...\n")
                res = scaffold(dir; license = "GPL-2.0-or-later", ad = false)
                @test res.license === :preserved
                @test !isfile(joinpath(dir, "LICENSE"))
                @test read(joinpath(dir, "COPYING"), String) ==
                    "GPL licence text...\n"
            end
        end

        @testset "update keeps a GPL badge across a sync" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                write(joinpath(dir, "LICENSE"), "GPL licence text...\n")
                open(joinpath(dir, "Project.toml"), "a") do io
                    write(io, "license = \"GPL-2.0-or-later\"\n")
                end
                scaffold(dir; ad = false)
                readme = read(joinpath(dir, "README.md"), String)
                @test occursin("License: GPL-2.0-or-later", readme)
                # A bare resync (as the scheduled template-sync runs, with no
                # `license` kwarg) must not flip the badge to MIT.
                update(dir; ad = false)
                readme2 = read(joinpath(dir, "README.md"), String)
                @test occursin("License: GPL-2.0-or-later", readme2)
                @test !occursin("License: MIT", readme2)
            end
        end

        @testset "update preserves a non-MIT licence badge (#235)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; license = "Apache-2.0", ad = false)
                # A bare update (as the scheduled template-sync runs,
                # with no `license` kwarg) must not flip the badge to MIT.
                update(dir; ad = false)
                txt = read(joinpath(dir, "README.md"), String)
                @test occursin("License: Apache-2.0", txt)
                @test !occursin("License: MIT", txt)
                # An explicit licence still overrides the detected one.
                update(dir; ad = false, license = "MIT")
                txt2 = read(joinpath(dir, "README.md"), String)
                @test occursin("License: MIT", txt2)
            end
            # An MIT package is unaffected (no spurious preservation).
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat2")
                scaffold(dir; ad = false)
                update(dir; ad = false)
                txt = read(joinpath(dir, "README.md"), String)
                @test occursin("License: MIT", txt)
                @test !occursin("License: Apache-2.0", txt)
            end
        end

        @testset "override marker keeps a bespoke docs/make.jl (#237)" begin
            using EpiAwarePackageTools: _MANAGED_OVERRIDE_MARKER
            mktempdir() do dir
                _fake_pkg(dir; name = "Bespoke")
                scaffold(dir)
                mk = joinpath(dir, "docs", "make.jl")
                @test occursin("build_docs", read(mk, String))
                # A bespoke DocumenterVitepress build, unmarked, is still
                # force-migrated to the managed `build_docs` entry point.
                bespoke = "using Documenter\nmakedocs(; sitename = " *
                    "\"Bespoke\")\n"
                write(mk, bespoke)
                res = update(dir)
                @test mk in res.updated
                @test occursin("build_docs", read(mk, String))
                # Marking the file package-owned (#224) keeps it: the answer to
                # the docs-migration opt-out #237 asks for.
                marked = "# $(_MANAGED_OVERRIDE_MARKER): bespoke docs build\n" *
                    bespoke
                write(mk, marked)
                res2 = update(dir)
                @test mk in res2.preserved
                @test mk ∉ res2.updated
                @test read(mk, String) == marked
                # No divergence warning for a deliberate, marked opt-out.
                @test isempty(res2.warnings)
                # scaffold(force = true) still lays the managed make.jl down
                # fresh, so a new package always starts managed.
                scaffold(dir; force = true)
                @test occursin("build_docs", read(mk, String))
            end
        end

        @testset "update removes retired managed paths (#185)" begin
            using EpiAwarePackageTools: RETIRED_PATHS
            # The kit retires managed files (the `benchmark/comment/` env went
            # with #126/#157). An adopter kept the dead env because
            # `update` only ever wrote files, never removed them.
            @test "benchmark/comment" in RETIRED_PATHS
            # No retired path is also a live template destination.
            dests = Set(t.dest for t in SCAFFOLD_TEMPLATES)
            for p in RETIRED_PATHS
                @test !(p in dests)
                @test !any(startswith(d, p * "/") for d in dests)
            end

            # Destinations are relative posix paths, so `_dest_path` can split
            # them into path segments. A leading/trailing slash or an empty
            # segment would make it emit a malformed path (and would defeat the
            # `p * "/"` prefix check above), so hold the manifests to that.
            for d in union(dests, Set(RETIRED_PATHS))
                @test !startswith(d, '/')
                @test !endswith(d, '/')
                @test !occursin("//", d)
                @test !isempty(d)
            end
        end

        @testset "update drops the duplicate coverage caller" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                # A fresh scaffold never writes the retired caller.
                @test !isfile(_dest(dir, ".github/workflows/codecoverage.yaml"))
                # An adopter scaffolded by an older kit still carries it; a
                # sync must remove it rather than leave it running a second
                # full test suite alongside `test.yaml`'s own upload.
                stale = _dest(dir, ".github/workflows/codecoverage.yaml")
                write(stale, "name: Code coverage\n")
                res = update(dir)
                @test !isfile(stale)
                @test stale in res.removed
            end
        end

        @testset "update drops the Claude workflows" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                # An adopter scaffolded by an older kit still carries both
                # workflows, marked managed; without its token secret the
                # review job fails on every PR, so a sync must remove them.
                for wf in (
                        ".github/workflows/claude.yml",
                        ".github/workflows/claude-code-review.yml",
                    )
                    @test !isfile(_dest(dir, wf))
                    write(_dest(dir, wf), "name: Claude\n")
                end
                res = update(dir)
                for wf in (
                        ".github/workflows/claude.yml",
                        ".github/workflows/claude-code-review.yml",
                    )
                    @test !isfile(_dest(dir, wf))
                    @test _dest(dir, wf) in res.removed
                end
            end
        end

        @testset "scaffold results report native paths (#237)" begin
            using EpiAwarePackageTools: _dest_path
            # Destinations are stored posix-style, so joining one onto a root
            # with a plain `joinpath` keeps the inner `/` and yields a mixed
            # separator path on Windows (`C:\pkg\docs/make.jl`). Windows
            # tolerates that for io, so the scaffold still works — but the
            # result manifests are public API, and a caller comparing against
            # their own `joinpath(dir, "docs", "make.jl")` would never match.
            # Asserted OS-independently (both sides are native by
            # construction), so a regression to plain `joinpath` fails here and
            # not only on Windows CI.
            @test _dest_path("root", "docs/make.jl") ==
                joinpath("root", "docs", "make.jl")
            @test _dest_path("root", ".github/workflows/test.yaml") ==
                joinpath("root", ".github", "workflows", "test.yaml")
            # A slash-free destination is just a child of the root.
            @test _dest_path("root", "Taskfile.yml") ==
                joinpath("root", "Taskfile.yml")
            # And every reported path is already normalised: `normpath` rewrites
            # a separator that is not the platform's own, so a mixed path like
            # `C:\pkg\docs/make.jl` is not a fixed point of it. On a posix
            # platform `/` is the native separator, so this holds trivially —
            # it is the Windows run that has teeth.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                res = scaffold(dir)
                reported = vcat(
                    res.created, res.updated, res.preserved,
                    res.removed
                )
                @test !isempty(reported)
                @test all(p -> p == normpath(p), reported)
            end
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; benchmarks = true)
                stale = _dest(dir, "benchmark/comment")
                mkpath(stale)
                write(
                    joinpath(stale, "Project.toml"), "name = " *
                        "\"benchmark_comment\"\n"
                )
                res = update(dir; benchmarks = true)
                @test !ispath(stale)
                @test stale in res.removed
                # Nothing to remove on the next sync: idempotent, and a package
                # with no retired path reports none.
                res2 = update(dir; benchmarks = true)
                @test isempty(res2.removed)
            end
        end

        @testset "managed files are writable after update (#187)" begin
            # A `Pkg.add`ed kit lives in the read-only depot; copying a template
            # verbatim used to preserve mode 444, so pre-commit hooks failed
            # with a PermissionError on the emitted file.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                # Simulate the read-only depot: mark an emitted managed file
                # read-only, then resync it as a `Pkg.add`ed kit would.
                fmt = joinpath(dir, ".pre-commit-config.yaml")
                chmod(fmt, 0o444)
                update(dir)
                for f in (
                        ".pre-commit-config.yaml", ".gitattributes",
                        ".github/workflows/test.yaml", "Taskfile.yml",
                    )
                    path = joinpath(dir, f)
                    @test isfile(path)
                    @test filemode(path) & 0o200 != 0
                end
            end
        end

        @testset "reusable-workflow seed refs are single-sourced (#186)" begin
            using EpiAwarePackageTools: _REUSABLE_SEED_REFS, _seed_ref,
                _downgrade_compat_job, _templates_dir
            # Every bundled caller pins the one seed ref, so the templates and
            # `_REUSABLE_SEED_REF` cannot drift apart (#186). The ref is a
            # commit of `.github` that holds every workflow a caller wraps.
            #
            # Every ref is a full SHA, `downstream.yaml`'s included (#425).
            # A floating `@main` ref is moved by nothing — Dependabot cannot
            # bump a branch ref and freshening leaves it alone — so an
            # org-side edit reaches every adopter untested.
            wf = joinpath(_templates_dir(), ".github", "workflows")
            seen = String[]
            for f in readdir(wf; join = true)
                for m in eachmatch(
                        r"/\.github/\.github/workflows/([^@\s]+)@(\S+)",
                        read(f, String)
                    )
                    workflow = String(m.captures[1])
                    @test String(m.captures[2]) == _seed_ref(workflow)
                    push!(seen, workflow)
                end
            end
            @test !isempty(seen)
            @test allequal(values(_REUSABLE_SEED_REFS))
            @test only(unique(values(_REUSABLE_SEED_REFS))) ==
                EpiAwarePackageTools._REUSABLE_SEED_REF
            # The opt-in downgrade-compat job is rendered, not templated, and
            # is seeded from the same table.
            @test occursin(
                "downgrade.yml@" * _seed_ref("downgrade.yml"),
                _downgrade_compat_job(true)
            )
            # No stale entry: every seed recorded is one a caller wraps.
            @test issetequal(
                union(seen, ["ad-backend.yml", "downgrade.yml"]),
                keys(_REUSABLE_SEED_REFS)
            )
        end

        @testset "docs_timeout sets the Documenter build timeout (#154)" begin
            using EpiAwarePackageTools: _docs_timeout_with
            # A committed timeout is kept and the kit adds none.
            @test _docs_timeout_with(nothing; committed = true) == ""
            @test _docs_timeout_with(nothing) ==
                "    with:\n      timeout_minutes: 90\n"
            # The kit default outlasts the reusable's 45 min.
            @test _docs_timeout_with(nothing; split_deploy = true) ==
                "    with:\n      split_deploy: true\n" *
                "      timeout_minutes: 90\n"
            @test occursin("timeout_minutes: 90", _docs_timeout_with(90))
            @test_throws ErrorException _docs_timeout_with(0)
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)  # default: the kit's 90 minutes
                doc = _dest(dir, ".github/workflows/document.yaml")
                @test occursin("timeout_minutes: 90", read(doc, String))
                # Setting docs_timeout renders the with: block on the caller.
                scaffold(dir; force = true, docs_timeout = 120)
                txt = read(doc, String)
                @test occursin("with:", txt)
                @test occursin("timeout_minutes: 120", txt)
                # A bare resync (never re-passes docs_timeout) preserves it via
                # the package-owned with:-block mechanism (#73).
                update(dir)
                txt = read(doc, String)
                @test occursin("timeout_minutes: 120", txt)
                @test count("split_deploy: true", txt) == 1
                # A caller pinned at a ref the kit did not seed, whatever the
                # ref, gains `split_deploy` and moves to the template's ref,
                # because a reusable from before the input rejects it.
                seed = EpiAwarePackageTools._seed_ref("documentation.yml")
                stale = "documentation.yml@" * "0"^40
                write(
                    doc, replace(
                        replace(txt, r"\n *split_deploy: true" => ""),
                        r"documentation\.yml@\S+" => stale
                    )
                )
                update(dir)
                moved = read(doc, String)
                @test count("split_deploy: true", moved) == 1
                @test occursin("documentation.yml@" * seed, moved)
                @test !occursin(stale, moved)
                # Once it passes the input, a newer pin is the package's.
                newer = "documentation.yml@" * "1"^40
                write(doc, replace(moved, r"documentation\.yml@\S+" => newer))
                update(dir)
                kept = read(doc, String)
                @test occursin(newer, kept)
                @test count("split_deploy: true", kept) == 1
            end
        end

        @testset "ad_timeout sets the per-backend AD job timeout" begin
            using EpiAwarePackageTools: _ad_timeout_line
            # No timeout -> no key, so the reusable's own cap applies.
            @test _ad_timeout_line(nothing) == ""
            @test occursin("timeout_minutes: 90", _ad_timeout_line(90))
            @test_throws ErrorException _ad_timeout_line(0)
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = true)  # default: no explicit timeout
                ad = _dest(dir, ".github/workflows/ad.yaml")
                # The caller's header names the input; what must be absent
                # is the key itself.
                @test !occursin(r"^\s*timeout_minutes:"m, read(ad, String))
                # Setting ad_timeout adds the key to the caller's existing
                # `with:` block, alongside the managed `backends`.
                scaffold(dir; force = true, ad = true, ad_timeout = 120)
                txt = read(ad, String)
                @test occursin("backends:", txt)
                @test occursin("timeout_minutes: 120", txt)
                # A bare resync (never re-passes ad_timeout) keeps it, by
                # the package-owned with:-block mechanism.
                update(dir)
                @test occursin("timeout_minutes: 120", read(ad, String))
            end
        end

        @testset "test and AD runs on main are not cancelled" begin
            # A pull request shares a group per ref, so a new push cancels the
            # older run; every other run has a group of its own. pre-commit
            # also runs on `dev`, which shares a group the same way.
            pr = "github.event_name == 'pull_request'"
            groups = (
                "test.yaml" => pr,
                "ad.yaml" => pr,
                "pre-commit.yaml" => "($pr || github.ref == 'refs/heads/dev')",
            )
            for (wf, shared) in groups
                txt = read(
                    joinpath(_templates_dir(), ".github", "workflows", wf),
                    String
                )
                @test occursin(
                    "group: \${{ github.workflow }}-\${{ $shared && " *
                        "github.ref || github.run_id }}",
                    txt
                )
            end
        end

        @testset "update preserves a with: block documented by comments (#117)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                caller = _dest(dir, ".github/workflows/test.yaml")
                # A package documents its Julia floor override with a rationale
                # comment between `uses:` and `with:` (as EpiAwarePrototype.jl
                # does). #117: comments between the two used to break the
                # `uses:`->`with:` adjacency and silently drop the override.
                # The caller now carries a kit-seeded `with:` block (#246), so
                # the package's rationale comments sit above it and its override
                # replaces the seeded key.
                before = read(caller, String)
                overridden = replace(
                    before,
                    r"(uses: \S+/tests\.yml@\S+\r?\n)" =>
                        s"""\1    # Floor is Julia 1.11 (Turing 0.45 needs it).
                            # Test the floor and the latest release.
                        """
                )
                overridden = replace(
                    overridden,
                    r"(?m)^      julia_versions: .*$" => "      " *
                        "julia_versions: '[\"1.11\", \"1\", \"pre\"]'";
                    count = 1
                )
                @test overridden != before
                write(caller, overridden)
                update(dir)
                after = read(caller, String)
                # Both the override and its rationale comment survive the
                # resync.
                @test occursin(
                    "julia_versions: '[\"1.11\", \"1\", \"pre\"]'",
                    after
                )
                @test occursin("Floor is Julia 1.11", after)
                # Idempotent on the preserved block.
                update(dir)
                @test read(caller, String) == after
            end
        end

        @testset "a reworded template comment does not linger in a caller head" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = false)
                caller = _dest(dir, ".github/workflows/pre-commit.yaml")
                fresh = read(caller, String)
                # An earlier kit wrote its own explanation of the
                # `runic_version` input between `uses:` and `with:`, where a
                # package's rationale for an override lives. The block carries
                # no override, so on resync the stale wording goes rather than
                # being kept as package rationale beside the template's current
                # text.
                stale = replace(
                    fresh,
                    r"(uses: \S+/runic-check\.yml@\S+\r?\n)" =>
                        s"""\1    # `runic-check.yml` greps this repo for the literal string
                            # `Runic@1.7.0`, so this input and that pin must
                            # agree.
                        """
                )
                @test stale != fresh
                write(caller, stale)
                update(dir; ad = false)
                after = read(caller, String)
                @test !occursin("Runic@1.7.0", after)
                @test after == fresh
            end
            # A head comment above an override is the package's, and stays.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = false)
                caller = _dest(dir, ".github/workflows/pre-commit.yaml")
                fresh = read(caller, String)
                overridden = replace(
                    fresh,
                    r"(uses: \S+/runic-check\.yml@\S+\r?\n)" =>
                        s"""\1    # Only the changed files: the tree is large.
                        """
                )
                overridden *= "      extra_args: '--from-ref origin/main " *
                    "--to-ref HEAD'\n"
                @test overridden != fresh
                write(caller, overridden)
                update(dir; ad = false)
                after = read(caller, String)
                @test occursin("Only the changed files", after)
                @test occursin(
                    "extra_args: '--from-ref origin/main --to-ref " *
                        "HEAD'", after
                )
                update(dir; ad = false)
                @test read(caller, String) == after
            end
        end

        @testset "downgrade-compat job opt-out survives sync (#121)" begin
            using EpiAwarePackageTools: _detect_downgrade_compat
            # Default: a fresh scaffold keeps the downgrade-compat job.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = false)
                tf = _dest(dir, ".github/workflows/test.yaml")
                @test occursin("downgrade-compat:", read(tf, String))
                @test occursin("downgrade.yml", read(tf, String))
                @test _detect_downgrade_compat(dir)
                # Exactly one trailing newline (pre-commit end-of-file-fixer).
                @test endswith(read(tf, String), "secret\n")
                @test !endswith(read(tf, String), "\n\n")
            end
            # Opt out: the job is not emitted, and a resync (no kwarg) keeps it
            # out instead of unconditionally reintroducing a permanently-red
            # job.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = false, downgrade_compat = false)
                tf = _dest(dir, ".github/workflows/test.yaml")
                txt = read(tf, String)
                @test !occursin("downgrade-compat:", txt)
                @test !occursin("downgrade.yml", txt)
                # The test job itself is still present and well-formed.
                @test occursin("tests.yml", txt)
                @test endswith(txt, "secrets.CODECOV_TOKEN }}\n")
                @test !endswith(txt, "\n\n")
                @test !_detect_downgrade_compat(dir)
                # The common maintenance call: no downgrade_compat kwarg.
                update(dir; ad = false)
                @test !occursin("downgrade-compat:", read(tf, String))
                # Idempotent.
                after = read(tf, String)
                update(dir; ad = false)
                @test read(tf, String) == after
                # The sync workflow passes the opt-out to the reusable.
                sync = read(
                    _dest(dir, ".github/workflows/template-sync.yaml"),
                    String
                )
                @test occursin("downgrade_compat: 'false'", sync)
            end
        end

        @testset "scaffold_update warns before dropping a caller repointed at a local reusable workflow (#325)" begin
            # The regression #325 reports: a package repoints a managed
            # caller job at a repo-local copy of the reusable workflow (so
            # it can pass an input the shared reusable does not expose,
            # e.g. `downgrade-compat` → `./.github/workflows/downgrade.yaml`
            # with `projects: '., test'`). `_CALLER_JOB` keys only the
            # org's shared-reusable shape, so `_preserve_caller_with_inputs`
            # cannot see the job and the next resync silently reverts it,
            # dropping the input with no trace in the sync output. Option 2
            # from the issue: still revert (no change to preservation
            # behaviour — the caller cannot be kept without teaching
            # `_CALLER_JOB` to key local paths too), but warn so the loss is
            # visible.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = false)
                caller = _dest(dir, ".github/workflows/test.yaml")
                before = read(caller, String)
                @test occursin(
                    "uses: EpiAware/.github/.github/workflows/downgrade.yml",
                    before
                )
                localised = replace(
                    before,
                    Regex(
                        raw"uses: EpiAware/\.github/\.github/workflows/" *
                            raw"downgrade\.yml@\S+"
                    ) => "uses: ./.github/workflows/downgrade.yaml",
                    r"(?m)^(      )julia_version: '1'$" =>
                        s"\1projects: '., test'"
                )
                @test occursin(
                    "uses: ./.github/workflows/downgrade.yaml", localised
                )
                @test occursin("projects: '., test'", localised)
                write(caller, localised)
                # `downgrade_compat = true` explicitly, matching what the
                # scheduled `template-sync.yaml` actually bakes in and
                # calls (see the "scheduled sync is managed" testset
                # below) — the real regression's trigger, rather than
                # `_detect_downgrade_compat`'s own `occursin("downgrade.yml",
                # ...)` heuristic, which a `downgrade.yaml`-named local
                # file (deliberately not `.yml`, to prove path/extension
                # do not matter to this warning) does not satisfy.
                local res
                @test_logs (
                    :warn,
                    r"downgrade-compat.*local reusable workflow"is,
                ) match_mode = :any begin
                    res = scaffold_update(
                        dir; ad = false,
                        downgrade_compat = true
                    )
                end
                # The loss is now visible ...
                @test !isempty(res.warnings)
                @test any(
                    w -> occursin(".github/workflows/test.yaml", w) &&
                        occursin("downgrade-compat", w), res.warnings
                )
                # ... but the job still reverts: no change to what gets
                # emitted, only new diagnostic output.
                after = read(caller, String)
                @test occursin(
                    "uses: EpiAware/.github/.github/workflows/downgrade.yml",
                    after
                )
                @test !occursin("projects:", after)
                @test caller in res.updated
            end
            # A local caller with no `with:` block (nothing package-owned
            # to lose) does not warn.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat2")
                scaffold(dir; ad = false)
                caller = _dest(dir, ".github/workflows/test.yaml")
                before = read(caller, String)
                localised = replace(
                    before,
                    Regex(
                        raw"(?m)^  downgrade-compat:\n    uses: " *
                            raw"EpiAware/\.github/\.github/workflows/" *
                            raw"downgrade\.yml@\S+\n    with:\n" *
                            raw"      julia_version: '1'\n" *
                            raw"    secrets: inherit  " *
                            raw"# pragma: allowlist secret$"
                    ) =>
                        "  downgrade-compat:\n" *
                        "    uses: ./.github/workflows/downgrade.yaml\n" *
                        "    secrets: inherit  # pragma: allowlist secret"
                )
                @test occursin(
                    "uses: ./.github/workflows/downgrade.yaml", localised
                )
                @test !occursin("with:", localised) ||
                    !occursin(
                    r"uses: \./\.github/workflows/downgrade\.yaml\n    with:",
                    localised
                )
                write(caller, localised)
                res = scaffold_update(dir; ad = false)
                @test isempty(res.warnings)
            end
            # A normal org-reusable caller repointed via
            # `_preserve_caller_with_inputs` (the #73 case) is unaffected: it is
            # preserved, not reverted, and does not spuriously trigger this
            # warning.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat3")
                scaffold(dir; ad = false)
                caller = _dest(dir, ".github/workflows/test.yaml")
                before = read(caller, String)
                overridden = replace(
                    before,
                    r"(?m)^      julia_version: .*$" =>
                        "      julia_version: '1.12'"
                )
                write(caller, overridden)
                res = scaffold_update(dir; ad = false)
                @test isempty(res.warnings)
                @test occursin("julia_version: '1.12'", read(caller, String))
            end
            # A repo-local *composite action* step (`uses:
            # ./.github/actions/<name>`, e.g. `auto-version-increment.yaml`'s
            # `increment-version` call), a routine, unrelated shape that
            # also has a `with:` block, must not be mistaken for a
            # local-reusable-workflow caller job.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat4")
                res = scaffold(dir; ad = false)
                @test isempty(res.warnings)
                res2 = scaffold_update(dir; ad = false)
                @test isempty(res2.warnings)
            end
        end

        @testset "scheduled sync is managed; community health not shipped" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = false)
                @test isfile(
                    _dest(dir, ".github/workflows/template-sync.yaml")
                )
                # The org-level community health files come from
                # EpiAware/.github org-wide, so the kit must not ship them
                # (shipping them would shadow the org defaults and drift).
                # The issue forms and pull request template are the
                # exception, covered by the authorship-labels testitem.
                for f in (
                        ".github/ISSUE_TEMPLATE/bug_report.md",
                        ".github/ISSUE_TEMPLATE/feature_request.md",
                        ".github/ISSUE_TEMPLATE/scientific_improvement.md",
                        "CONTRIBUTING.md", "CODE_OF_CONDUCT.md", "SUPPORT.md",
                    )
                    @test !ispath(joinpath(dir, f))
                end
                # The sync workflow is a thin caller of the shared reusable
                # workflow, pinned to a commit, passing the package's own
                # `org` + `ad` + `benchmarks` + `downgrade_compat` values and
                # fully substituted (fresh package keeps downgrade-compat).
                sync = read(
                    _dest(dir, ".github/workflows/template-sync.yaml"),
                    String
                )
                @test occursin(
                    r"uses: EpiAware/\.github/\.github/workflows/" *
                        r"template-sync\.yml@[0-9a-f]{40}\n",
                    sync
                )
                @test occursin("      org: 'EpiAware'\n", sync)
                @test occursin("      ad: false\n", sync)
                @test occursin("      benchmarks: 'false'\n", sync)
                @test occursin("      downgrade_compat: 'true'\n", sync)
                @test occursin("      unregistered_sources: 'false'\n", sync)
                @test !occursin(r"\{\{[A-Z_]+\}\}", sync)
                # Where the kit comes from is the reusable's concern, which
                # uses the registered release for an adopter and its own
                # checkout for the kit, never `main` (#541).
                @test !occursin("rev = \"main\"", sync)
                @test !occursin("Pkg.add", sync)
                # No App token is minted: workflow drift is reported as an
                # issue by the reusable instead (#364, #454).
                @test !occursin("create-github-app-token", sync)
                @test !occursin("TEMPLATE_SYNC", sync)
                # It is managed: an update re-applies it.
                res = update(dir; ad = false)
                @test _dest(dir, ".github/workflows/template-sync.yaml") in
                    res.updated
            end
        end

        @testset "the kit's own sync is the same thin caller (#541)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "EpiAwarePackageTools")
                scaffold(dir; ad = false)
                sync = read(
                    _dest(dir, ".github/workflows/template-sync.yaml"),
                    String
                )
                @test occursin("template-sync.yml@", sync)
                @test !occursin("rev = \"main\"", sync)
            end
        end

        @testset "a package outside EpiAware keeps its org on a sync" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = false, org = "epiforecasts")
                readme = read(joinpath(dir, "README.md"), String)
                @test occursin("epiforecasts/Wombat.jl", readme)
                @test !occursin("EpiAware/Wombat.jl", readme)
                # A bare `update(".")` would leave `org` on the kit default
                # and rewrite every repo URL back to EpiAware on each weekly
                # run, so the sync states the owner it was scaffolded with.
                sync = read(
                    _dest(dir, ".github/workflows/template-sync.yaml"),
                    String
                )
                @test occursin("      org: 'epiforecasts'\n", sync)
                # Running what the sync runs leaves the owner untouched.
                update(dir; org = "epiforecasts", ad = false)
                @test read(joinpath(dir, "README.md"), String) == readme
                # So does a bare `update`, which reads it from the sync caller.
                @test scaffold_inputs(dir).ORG == "epiforecasts"
                update(dir)
                @test read(
                    _dest(dir, ".github/workflows/template-sync.yaml"),
                    String
                ) == sync
                @test read(joinpath(dir, "README.md"), String) == readme
            end
        end

        @testset "sync grants what the reusable needs (#215, #352)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = false)
                sync = read(
                    joinpath(dir, ".github/workflows/template-sync.yaml"),
                    String
                )
                # The caller never commits or pushes itself.
                @test !occursin("git push", sync)
                @test !occursin("git commit", sync)
                # The reusable opens a PR and a tracking issue, so the caller
                # must grant those scopes. Anchored so a comment cannot stand
                # in for the grant.
                @test occursin(r"^  contents: write$"m, sync)
                @test occursin(r"^  pull-requests: write$"m, sync)
                @test occursin(r"^  issues: write$"m, sync)
                # Scheduled, manual and (no-op) pull-request triggers remain.
                @test occursin("schedule:", sync)
                @test occursin("workflow_dispatch:", sync)
                @test occursin("  pull_request:\n", sync)
            end
        end

        @testset "root [workspace] stanza injected + preserved" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                res = scaffold(dir; ad = false)
                @test res.workspace === :injected
                proj = read(joinpath(dir, "Project.toml"), String)
                @test occursin("[workspace]", proj)
                @test occursin("projects = [\"test\"]", proj)
                # Injected once; a later update preserves it (a package may
                # extend `projects`, so it is never reverted).
                res2 = update(dir; ad = false)
                @test res2.workspace === :preserved
                @test read(joinpath(dir, "Project.toml"), String) == proj
            end
        end

        @testset "update mirrors root git pins into docs outside the workspace" begin
            sibling = "22222222-2222-2222-2222-222222222222"
            pin = "Sibling = {url = \"https://example.org/Sibling.jl\", " *
                "rev = \"abc123\"}"
            root_pins = string(
                "\n[deps]\nSibling = \"", sibling, "\"\n",
                "Local = \"33333333-3333-3333-3333-333333333333\"\n",
                "\n[sources]\n", pin, "\n",
                "Local = {path = \"../Local\"}\n",
                "\n[compat]\nSibling = \"0.3\"\n"
            )
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = true)
                path = joinpath(dir, "Project.toml")
                write(path, read(path, String) * root_pins)
                res = update(dir; ad = true)
                @test "docs/Project.toml" in res.updated
                docs = Pkg.TOML.parsefile(joinpath(dir, "docs", "Project.toml"))
                @test docs["deps"]["Sibling"] == sibling
                @test docs["sources"]["Sibling"] ==
                    Dict("url" => "https://example.org/Sibling.jl", "rev" => "abc123")
                @test docs["compat"]["Sibling"] == "0.3"
                # A path pin is not copied, and the package keeps its own.
                @test !haskey(docs["sources"], "Local")
                @test !haskey(docs["deps"], "Local")
                @test docs["sources"]["Wombat"] == Dict("path" => "..")
                # A second sync changes nothing.
                before = read(joinpath(dir, "docs", "Project.toml"), String)
                @test !("docs/Project.toml" in update(dir; ad = true).updated)
                after = read(joinpath(dir, "docs", "Project.toml"), String)
                @test after == before
            end
            # Docs inside a package-extended workspace reads the root pins:
            # nothing is copied.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = false)
                path = joinpath(dir, "Project.toml")
                write(
                    path,
                    replace(
                        read(path, String),
                        "projects = [\"test\"]" =>
                            "projects = [\"test\", \"docs\", \"bench\"]"
                    ) * root_pins
                )
                update(dir; ad = false)
                docs = Pkg.TOML.parsefile(joinpath(dir, "docs", "Project.toml"))
                @test !haskey(docs["sources"], "Sibling")
            end
            # An entry the package already holds in docs is kept as written.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = true)
                path = joinpath(dir, "Project.toml")
                write(path, read(path, String) * root_pins)
                docs_path = joinpath(dir, "docs", "Project.toml")
                mine = "Sibling = {url = \"https://example.org/Fork.jl\"}"
                header = "[sources]\n"
                text = replace(
                    read(docs_path, String), header => header * mine * "\n"
                )
                write(docs_path, text)
                update(dir; ad = true)
                docs = Pkg.TOML.parsefile(docs_path)
                @test docs["sources"]["Sibling"] ==
                    Dict("url" => "https://example.org/Fork.jl")
            end
        end

        @testset "the workspace holds only test (#639)" begin
            # The retired default migrates for any package, once, and spacing
            # the kit did not write still migrates.
            for ad in (false, true)
                mktempdir() do dir
                    _fake_pkg(dir; name = "Wombat")
                    scaffold(dir; ad)
                    path = joinpath(dir, "Project.toml")
                    write(
                        path,
                        replace(
                            read(path, String),
                            "projects = [\"test\"]" =>
                                "projects = [\"test\",\"docs\"]"
                        )
                    )
                    @test update(dir; ad).workspace === :migrated
                    proj = read(path, String)
                    @test occursin("projects = [\"test\"]", proj)
                    @test update(dir; ad).workspace === :preserved
                    @test read(path, String) == proj
                end
            end
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                res = scaffold(dir)
                @test res.workspace === :injected
                proj = read(joinpath(dir, "Project.toml"), String)
                @test occursin("projects = [\"test\"]", proj)
                @test !occursin("\"docs\"", proj)
            end
            # A package-extended list is left alone.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                path = joinpath(dir, "Project.toml")
                write(
                    path,
                    replace(
                        read(path, String),
                        "projects = [\"test\"]" =>
                            "projects = [\"test\", \"docs\", \"bench\"]"
                    )
                )
                before = read(path, String)
                @test update(dir).workspace === :preserved
                @test read(path, String) == before
            end
        end

        @testset "benchmark CI workflows present, no comment env" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; benchmarks = true)
                for f in (
                        ".github/workflows/benchmark.yaml",
                        ".github/workflows/benchmark-history.yaml",
                    )
                    @test isfile(joinpath(dir, f))
                end
                # No `benchmark/comment` env is scaffolded: the PR
                # comment comes from the BenchmarkTools `benchmark/compare.jl`
                # path, and the history workflow renders via benchpkg directly.
                @test !ispath(_dest(dir, "benchmark/comment"))
                bench = read(
                    _dest(dir, ".github/workflows/benchmark.yaml"),
                    String
                )
                # `pull_request` (not `pull_request_target`): the comparison
                # runs the PR's own code, keeping the comment-posting token
                # scoped to same-repo PRs (#821 gap 1).
                @test occursin("on:\n  pull_request:", bench)
                @test !occursin("pull_request_target:", bench)
                # Triggers on every path that affects performance: sources, the
                # extensions, the benchmark suite, and the AD fixtures.
                for p in (
                        "'src/**'", "'ext/**'", "'benchmark/**'",
                        "'test/ADFixtures/**'",
                    )
                    @test occursin(p, bench)
                end
                # Each cell (one suite group) benchmarks the PR head and the
                # main base in turn, each in a fresh process from its own
                # checkout, so a runner never loads two AD stacks at once.
                @test occursin("  benchmark:", bench)
                @test occursin("  compare:", bench)
                @test occursin("matrix.group", bench)
                @test occursin("github.event.pull_request.head.sha", bench)
                @test occursin("github.event.pull_request.base.sha", bench)
                # The compare job runs the scaffolded, kit-backed script.
                @test occursin("benchmark/compare.jl", bench)
                # No kit placeholder remains (GitHub `${{ }}` expressions stay).
                @test !occursin(r"\{\{[A-Z_]+\}\}", bench)
                # benchmark-history resolves an unregistered package via --url
                # and bootstraps before the first tag without a leading-comma
                # revs list benchpkg rejects (#125).
                hist = read(
                    _dest(dir, ".github/workflows/benchmark-history.yaml"),
                    String
                )
                @test occursin(
                    "--url=\"https://github.com/\${{ github.repository }}\"",
                    hist
                )
                @test occursin("revs=\${GITHUB_SHA}", hist)
                @test !occursin(r"\{\{[A-Z_]+\}\}", hist)
            end
        end

        @testset "kit self-install stays at EpiAware for any org" begin
            # The benchmark workflows install the kit's registered release,
            # never a fork named after the adopting package's org.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; org = "seabbs", benchmarks = true)
                for f in (
                        ".github/workflows/benchmark.yaml",
                        ".github/workflows/benchmark-history.yaml",
                    )
                    txt = read(_dest(dir, f), String)
                    @test occursin("name = \"EpiAwarePackageTools\"", txt)
                    @test !occursin(
                        "github.com/seabbs/EpiAwarePackageTools", txt
                    )
                end
            end
        end

        @testset "version automation workflows + action present" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; reviewer = "octocat")
                for f in (
                        ".github/workflows/auto-version-increment.yaml",
                        ".github/workflows/version-on-demand.yaml",
                        ".github/actions/increment-version/action.yaml",
                        ".github/workflows/version-pr-reaper.yaml",
                    )
                    @test isfile(joinpath(dir, f))
                end
                act = read(
                    _dest(dir, ".github/actions/increment-version/action.yaml"),
                    String
                )
                # The assignee default resolves to the reviewer handle (never a
                # hardcoded person or the bare org).
                @test occursin("octocat", act)
                @test !occursin("seabbs", act)
                # No kit placeholder remains (GitHub `${{ }}` expressions stay).
                @test !occursin(r"\{\{[A-Z_]+\}\}", act)
            end
        end

        @testset "auto-version-increment stays safe under races and blocked PRs" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; reviewer = "octocat")
                wf = read(
                    _dest(dir, ".github/workflows/auto-version-increment.yaml"),
                    String
                )
                # Concurrent runs queue rather than cancel: a cancelled
                # queued run would skip observing the version the previous
                # run just landed.
                @test occursin(
                    "group: \${{ github.workflow }}-\${{ github.ref }}", wf
                )
                @test occursin("cancel-in-progress: false", wf)

                act = read(
                    _dest(
                        dir,
                        ".github/actions/increment-version/action.yaml"
                    ), String
                )
                # The push is leased against the SHA `git ls-remote` reports
                # for the branch, rather than blindly forced or gated on a
                # PR-title search that cannot see a branch whose PR was
                # closed or never created.
                @test occursin("git ls-remote origin", act)
                @test occursin("force-with-lease=", act)
                @test !occursin("in:title", act)
                @test occursin("gh pr list --state open --head", act)
                # The direct-commit fallback is reachable both by the
                # deliberate create-pr=false configuration and by the
                # create-pr step's own outcome, so a `gh pr create` failure
                # (e.g. the org disallows Actions opening PRs) still lands
                # the version bump.
                @test occursin("continue-on-error: true", act)
                # Matched loosely enough to survive a reformat of the
                # YAML, while still pinning that both operands reach the
                # same condition rather than two separate ones.
                @test occursin(
                    r"inputs\.create-pr == 'false'\s*\|\|\s*" *
                        r"steps\.create-pr\.outcome == 'failure'",
                    act
                )
                # A `gh pr create` output that cannot be parsed for a PR
                # number fails loudly rather than silently.
                @test occursin("Could not parse a PR number", act)
            end
        end

        @testset "version PR reaper caller wraps the org reusable" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; reviewer = "octocat")
                path = _dest(
                    dir, ".github/workflows/version-pr-reaper.yaml"
                )
                @test isfile(path)
                wf = read(path, String)

                # A thin caller: the reaping itself lives in the org
                # reusable, pinned by SHA like every other caller so
                # Dependabot can bump it.
                @test occursin(
                    "EpiAware/.github/.github/workflows/" *
                        "version-pr-reaper.yml@",
                    wf
                )
                @test occursin(r"version-pr-reaper\.yml@[0-9a-f]{40}\b", wf)
                # The reusable reads only GITHUB_TOKEN; nothing is passed.
                @test !occursin("secrets:", wf)

                # Triggered by a landed release (push to main), a schedule
                # for a version that moved by another route, and an
                # on-demand run.
                @test occursin("branches: [main]", wf)
                @test occursin("cron: '0 5 * * 1'", wf)
                @test occursin("workflow_dispatch:", wf)
                @test occursin("dry_run:", wf)

                # The reusable honours `dry_run` on whatever trigger
                # fires, so the caller decides which runs preview: a
                # dispatch with the box ticked. Push and schedule pass
                # `false`, and either way the value is the string the
                # reusable's input takes.
                @test occursin(
                    "dry_run: \${{ inputs.dry_run && 'true' || 'false' }}",
                    wf
                )

                @test occursin(
                    "group: \${{ github.workflow }}-\${{ github.ref }}", wf
                )
                # The caller caps what the reusable's own job-level grant
                # can reach: closing PRs and deleting branches.
                @test occursin("contents: write", wf)
                @test occursin("pull-requests: write", wf)

                # None of the reaping script is carried here. It belongs
                # to the reusable, which is where it is tested.
                @test !occursin("runs-on:", wf)
                @test !occursin("semver_key", wf)
                @test !occursin("gh pr close", wf)
                @test !occursin("git push origin --delete", wf)

                # No kit placeholder remains (GitHub `${{ }}` expressions
                # stay).
                @test !occursin(r"\{\{[A-Z_]+\}\}", wf)
            end
        end

        @testset "docs build reproduces CD (Literate + citations + helpers)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; benchmarks = true)
                for f in (
                        "docs/run_literate_tutorial.jl", "docs/docs_config.jl",
                        "docs/release_notes_header.jl",
                    )
                    @test isfile(joinpath(dir, f))
                end
                # The thin make.jl forwards the package-owned config into
                # build_docs; the Literate / citations / benchmark machinery
                # lives in the kit (tested in the DocsBuild testitem).
                mk = read(_dest(dir, "docs/make.jl"), String)
                @test occursin("build_docs(", mk)
                # The package-owned config is wired in via a guarded include so
                # a missing file falls back to defaults rather than erroring
                # (#163); both files are still referenced.
                @test occursin("(\"pages.jl\", \"docs_config.jl\")", mk)
                @test occursin("isfile(joinpath(@__DIR__, _f))", mk)
                @test occursin("benchmark_page", mk)
                @test !occursin("{{", mk)
                # The docs env still carries the citation + Literate deps (the
                # kit lazy-loads them from the package's docs environment).
                dp = read(_dest(dir, "docs/Project.toml"), String)
                @test occursin("DocumenterCitations", dp)
                @test occursin("Literate", dp)
                # The release-notes header is parameterised on the repo and
                # introduces the fetched GitHub releases, not a changelog file.
                rh = read(_dest(dir, "docs/release_notes_header.jl"), String)
                @test occursin("EpiAware/Wombat.jl", rh)
                @test !occursin("{{", rh)
                @test !occursin("NEWS", rh)
                @test occursin("EpiAware/Wombat.jl/releases", rh)
                # The generated page is in the nav, so the releases are
                # reachable from the site rather than only by URL.
                @test occursin(
                    "\"Release notes\" => \"release-notes.md\"",
                    read(_dest(dir, "docs/pages.jl"), String)
                )
                # The benchmark-history page: a package-owned prose hook, a nav
                # entry, and the managed make.jl generation + config flag.
                @test isfile(_dest(dir, "docs/benchmarks.md"))
                bh = read(_dest(dir, "docs/benchmarks.md"), String)
                @test occursin("Wombat", bh)
                @test !occursin("{{", bh)
                @test occursin(
                    "benchmarks/over-time.md", read(
                        _dest(dir, "docs/pages.jl"), String
                    )
                )
                # The "Skipped & broken benchmarks" notes: a second
                # package-owned hook, seeded with a placeholder (#202).
                @test isfile(_dest(dir, "docs/benchmarks_notes.md"))
                bn = read(_dest(dir, "docs/benchmarks_notes.md"), String)
                @test occursin("No known skipped or broken benchmarks", bn)
                @test !occursin("{{", bn)
                # The docs env carries the trend-plot dependency (matching the
                # `[deps]` key line, not just the explanatory comment prose
                # above it, which also mentions "Plots").
                @test occursin("Plots =", dp)
                # The home page strip is package-config driven (no hardcoded
                # named strip in the managed build), and the benchmark page is
                # config-gated.
                dc = read(_dest(dir, "docs/docs_config.jl"), String)
                @test occursin("BENCHMARK_PAGE", dc)
                @test occursin("HISTORY_REGRESSION_THRESHOLD", dc)
                @test occursin("INDEX_STRIP_SECTIONS", dc)
                @test !occursin("README_STRIP_TABLES", dc)
            end
        end

        @testset "benchmarks_notes.md round-trips update (#202)" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; benchmarks = true)
                notes = _dest(dir, "docs/benchmarks_notes.md")
                edit = "\n## Known-broken\n\n`slow_path` skipped: see #123.\n"
                write(notes, read(notes, String) * edit)
                update(dir; benchmarks = true)
                @test occursin(edit, read(notes, String))
            end
            # `benchmarks = false` writes neither benchmark docs seed.
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; benchmarks = false)
                @test !isfile(_dest(dir, "docs/benchmarks.md"))
                @test !isfile(_dest(dir, "docs/benchmarks_notes.md"))
                # No trend-plot dependency without a benchmark page either
                # (the `[deps]` key line; the explanatory comment above it
                # mentions "Plots" regardless of `benchmarks`).
                @test !occursin(
                    "Plots =",
                    read(_dest(dir, "docs/Project.toml"), String)
                )
            end
        end

        @testset "test env carries bounded [compat]" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                tp = read(_dest(dir, "test/Project.toml"), String)
                @test occursin("[compat]", tp)
                @test occursin("Aqua = \"0.8\"", tp)
                @test occursin("ForwardDiff =", tp)
                # The path-pinned package under test carries no compat bound;
                # the kit, being registered, does (#361). Matched on the
                # section header, not the bare word: the file's own header
                # comment mentions `[compat]` too.
                compat = tp[first(findfirst(r"(?m)^\[compat\]", tp)):end]
                compat = split(compat, "[sources]")[1]
                @test !occursin("Wombat", compat)
                @test occursin(
                    "EpiAwarePackageTools = " *
                        "\"$(EpiAwarePackageTools.KIT_COMPAT)\"", compat
                )
            end
            mktempdir() do dir
                _fake_pkg(dir; name = "Tooly")
                scaffold(dir; ad = false)
                tp = read(_dest(dir, "test/Project.toml"), String)
                @test occursin("[compat]", tp)
                @test occursin("Aqua = \"0.8\"", tp)
                # No AD deps in the no-AD compat block.
                @test !occursin("ForwardDiff", tp)
                @test !occursin("DifferentiationInterface", tp)
            end
        end

        @testset "docstrings template shipped + wired by scaffold_generate" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir; ad = false, reviewer = "")
                # The @template conventions ship as a package-owned src file.
                ds = _dest(dir, "src/docstrings.jl")
                @test isfile(ds)
                txt = read(ds, String)
                @test occursin("@template", txt)
                @test occursin("TYPEDSIGNATURES", txt)
                # The `using` lives in the module file, not this
                # package-owned, write-once template (#105). (A worked
                # example inside the header comment mentions the phrase, so
                # match a genuine top-level statement, not any occurrence.)
                @test !occursin(r"(?m)^using DocStringExtensions", txt)
                # CODEOWNERS is managed; with no reviewer handle it ships a
                # commented placeholder (a bare org is never a code owner).
                co = read(_dest(dir, ".github/CODEOWNERS"), String)
                @test occursin("MANAGED by EpiAwarePackageTools", co)
                @test occursin("# * @", co)
                @test !occursin("{{", co)
            end
            mktempdir() do base
                dir = joinpath(base, "FreshPkg")
                scaffold_generate(
                    dir, "FreshPkg"; authors = ["Ada"],
                    ad = false
                )
                # scaffold_generate wires the dep + include automatically.
                proj = read(joinpath(dir, "Project.toml"), String)
                @test occursin("DocStringExtensions", proj)
                mod = read(_dest(dir, "src/FreshPkg.jl"), String)
                @test occursin("include(\"docstrings.jl\")", mod)
                @test isfile(_dest(dir, "src/docstrings.jl"))
                # scaffold_generate wires the `using` into the module's own
                # import block, before the docstrings.jl include (#105).
                @test occursin("using DocStringExtensions", mod)
                using_idx = findfirst("using DocStringExtensions", mod)
                include_idx = findfirst("include(\"docstrings.jl\")", mod)
                @test first(using_idx) < first(include_idx)
                ds_txt = read(_dest(dir, "src/docstrings.jl"), String)
                @test !occursin(r"(?m)^using DocStringExtensions", ds_txt)
            end
        end

        @testset "generated environments actually resolve" begin
            mktempdir() do base
                dir = joinpath(base, "EnvPkg")
                scaffold_generate(dir, "EnvPkg"; authors = ["Ada Lovelace"])

                # Every emitted Project.toml must round-trip through a real
                # TOML parser: a duplicate key, an unbalanced `[sources]`
                # table, or a malformed compat string passes every
                # `occursin`-based check above but not this.
                proj_files = String[]
                for (root, _, files) in walkdir(dir)
                    "Project.toml" in files &&
                        push!(proj_files, joinpath(root, "Project.toml"))
                end
                @test !isempty(proj_files)
                for f in proj_files
                    parsed = try
                        Pkg.TOML.parsefile(f)
                    catch err
                        err
                    end
                    @test parsed isa AbstractDict
                end

                # Instantiating the generated environments needs Pkg
                # `[sources]` (the path pin on the package under test), which
                # only exists on Julia >= 1.11. On the LTS (1.10) `[sources]`
                # is ignored, so these envs cannot resolve their local pins at
                # all. The TOML round-trip above still runs on every version.
                if VERSION >= v"1.11"
                    # The ADFixtures registry skeleton carries no
                    # EpiAwarePackageTools dependency at all, so instantiating
                    # it exercises nothing beyond the generated package +
                    # registry deps already primed by the kit's own test run.
                    for env in ("test/ADFixtures",)
                        @test _env_instantiates(joinpath(dir, env))
                    end

                    # The remaining envs bound EpiAwarePackageTools in
                    # `[compat]` at the kit's current minor (#361), which the
                    # registry only carries once that minor is released. Point
                    # each at the local kit checkout with a `[sources]` path
                    # entry instead — the same switch a maintainer developing
                    # the kit alongside a package makes — so the rest of every
                    # env is proven to resolve hermetically, with no network
                    # fetch and no dependency on the release having landed.
                    # A path-sourced kit still has to satisfy the bound, so
                    # this also proves `KIT_COMPAT` admits the kit's own
                    # version.
                    #
                    # Forward-slash the absolute path: a backslashed Windows
                    # path (`C:\...`) in a TOML basic string is an invalid
                    # escape sequence, and Julia/Pkg resolve forward slashes on
                    # every platform.
                    kit_root = replace(
                        pkgdir(EpiAwarePackageTools), '\\' => '/'
                    )
                    kit_path = "EpiAwarePackageTools = {path = \"" *
                        kit_root * "\"}"
                    for env in ("test", "test/jet", "docs")
                        proj = joinpath(dir, env, "Project.toml")
                        txt = read(proj, String)
                        # Every one of these envs already has a `[sources]`
                        # table (the path pin on the package under test), so
                        # the entry goes under the existing header.
                        @test occursin(r"(?m)^\[sources\]", txt)
                        patched = replace(
                            txt, r"(?m)^\[sources\]" =>
                                "[sources]\n" * kit_path; count = 1
                        )
                        @test patched != txt
                        write(proj, patched)
                        @test _env_instantiates(joinpath(dir, env))
                    end
                end
            end
        end

        @testset "Register.yml is managed and self-identifying" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                reg = _dest(dir, ".github/workflows/Register.yml")
                @test isfile(reg)
                txt = read(reg, String)
                @test occursin("MANAGED by EpiAwarePackageTools.scaffold", txt)
                @test occursin("workflow_dispatch", txt)
                @test occursin("issue_comment", txt)
                @test occursin("@JuliaRegistrator register", txt)
                # No kit `{{PLACEHOLDER}}`s remain (the `${{ ... }}` GitHub
                # Actions expression syntax is not one).
                @test !occursin(r"\{\{[A-Z_]+\}\}", txt)
                # The job needs `contents: write` (the commit-comment API
                # call that triggers JuliaRegistrator) and `issues: write`
                # (the permission-denied reaction). A `permissions:` block
                # zeroes every unlisted scope, so both must be listed
                # explicitly or the workflow 403s on every real run.
                @test occursin(r"(?m)^\s*contents:\s*write\s*$", txt)
                @test occursin(r"(?m)^\s*issues:\s*write\s*$", txt)
                @test !occursin(r"(?m)^\s*contents:\s*read\s*$", txt)
                # Managed: `update` re-applies it (not merely preserved).
                res = update(dir)
                @test _dest(dir, ".github/workflows/Register.yml") in
                    res.updated
            end
        end

        @testset "no NEWS.md is seeded, and an existing one is left alone" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                scaffold(dir)
                news = joinpath(dir, "NEWS.md")
                # Release notes live on the GitHub release, so there is no
                # changelog file to seed.
                @test !isfile(news)
                # A repo that already has one keeps it: the kit no longer
                # writes, reads, or removes it.
                write(news, "## v1.0.0\n\nFirst release.\n")
                res = update(dir)
                @test news ∉ res.updated
                @test read(news, String) == "## v1.0.0\n\nFirst release.\n"
            end
        end

        @testset "logo.svg is package-owned and substituted" begin
            mktempdir() do dir
                _fake_pkg(dir; name = "Wombat")
                res = scaffold(dir)
                logo = _dest(dir, "docs/src/assets/logo.svg")
                @test isfile(logo)
                @test logo in res.created
                txt = read(logo, String)
                @test occursin("Wombat", txt)
                @test !occursin("{{", txt)
                # Package-owned: a real logo the caller drops in survives
                # `update`.
                write(logo, "<svg><!-- real logo --></svg>\n")
                update(dir)
                @test occursin("real logo", read(logo, String))
            end
        end

        @testset "README logo title" begin
            @testset "no logo file: title is left alone" begin
                mktempdir() do dir
                    _fake_pkg(dir; name = "Wombat")
                    write(joinpath(dir, "README.md"), "# Wombat\n\nbody\n")
                    # `update` never writes package-owned files (including the
                    # logo), so this exercises the no-logo-yet path directly.
                    res = update(dir)
                    @test res.logo === :skipped
                    txt = read(joinpath(dir, "README.md"), String)
                    @test !occursin("<img", txt)
                end
            end

            @testset "logo present: title gets the img tag once" begin
                mktempdir() do dir
                    _fake_pkg(dir; name = "Wombat")
                    res = scaffold(dir)
                    @test res.logo === :injected
                    txt = read(joinpath(dir, "README.md"), String)
                    # The kit derives a dark logo, so the tag is a picture.
                    @test occursin(
                        "# Wombat <picture><source media=\"(prefers-color-" *
                            "scheme: dark)\" srcset=\"docs/src/assets/" *
                            "logo-dark.svg\"><img src=\"docs/src/assets/" *
                            "logo.svg\"",
                        txt
                    )
                    # Idempotent: re-scaffolding does not duplicate the tag.
                    res2 = scaffold(dir)
                    @test res2.logo === :preserved
                    txt2 = read(joinpath(dir, "README.md"), String)
                    @test count("<img", txt2) == 1
                end
            end

            @testset "custom title tag is never overwritten" begin
                mktempdir() do dir
                    _fake_pkg(dir; name = "Wombat")
                    mkpath(_dest(dir, "docs/src/assets"))
                    write(
                        _dest(dir, "docs/src/assets/logo.svg"),
                        "<svg></svg>\n"
                    )
                    write(
                        joinpath(dir, "README.md"),
                        "# Wombat <img src=\"docs/src/assets/logo.svg\" " *
                            "width=\"50\">\n\nbody\n"
                    )
                    res = update(dir)
                    @test res.logo === :preserved
                    txt = read(joinpath(dir, "README.md"), String)
                    @test occursin("width=\"50\"", txt)
                end
            end
        end
    end # @testset "scaffold + update"
end # @testitem "scaffold + update (logic)"

@testitem "update warnings can be suppressed by a package-owned file" begin
    using Test
    using EpiAwarePackageTools: scaffold, update
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)
    function _fake_pkg(dir; name = "FakePkg")
        write(
            joinpath(dir, "Project.toml"),
            "name = \"$name\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        return dir
    end
    ignore_path(dir) = _dest(dir, ".github/sync-warnings-ignore.toml")
    # A scaffolded package whose AD driver has diverged without a marker, so
    # `update` raises exactly one known warning.
    function _warning_pkg(dir)
        _fake_pkg(dir; name = "Quiet")
        scaffold(dir)
        write(_dest(dir, "test/ad/setup.jl"), "# hand-edited, no marker\n")
        return dir
    end

    @testset "a missing file suppresses nothing" begin
        mktempdir() do dir
            _warning_pkg(dir)
            local res
            @test_logs (:warn, r"test/ad/setup\.jl") match_mode = :any begin
                res = update(dir)
            end
            @test length(res.warnings) == 1
            @test isempty(res.suppressed)
            @test !isfile(ignore_path(dir))
        end
    end

    @testset "a matching entry moves the warning into suppressed" begin
        mktempdir() do dir
            _warning_pkg(dir)
            body = """
            [[ignore]]
            match = "test/ad/setup.jl differs"
            reason = "the driver is hand-maintained here"

            [[ignore]]
            match = "a warning that never fires"
            reason = "kept to show non-matching entries are harmless"
            """
            write(ignore_path(dir), body)
            local res
            # Nothing is logged for a suppressed warning.
            @test_logs res = update(dir)
            @test isempty(res.warnings)
            @test length(res.suppressed) == 1
            s = only(res.suppressed)
            @test occursin("test/ad/setup.jl", s.warning)
            @test s.reason == "the driver is hand-maintained here"
            # Package-owned: the kit leaves the file exactly as written.
            @test read(ignore_path(dir), String) == body
        end
    end

    @testset "scaffold returns suppressed too and keeps the file" begin
        mktempdir() do dir
            _fake_pkg(dir; name = "Quiet2")
            body = "[[ignore]]\nmatch = \"x\"\nreason = \"y\"\n"
            mkpath(dirname(ignore_path(dir)))
            write(ignore_path(dir), body)
            res = scaffold(dir; force = true)
            @test res.suppressed isa Vector
            @test read(ignore_path(dir), String) == body
        end
    end

    @testset "an entry without a reason is an error naming the file" begin
        for entry in (
                "[[ignore]]\nmatch = \"setup.jl\"\n",
                "[[ignore]]\nmatch = \"setup.jl\"\nreason = \"  \"\n",
            )
            mktempdir() do dir
                _warning_pkg(dir)
                write(ignore_path(dir), entry)
                err = try
                    update(dir)
                    nothing
                catch e
                    e
                end
                @test err isa ErrorException
                @test occursin("sync-warnings-ignore.toml", err.msg)
                @test occursin("reason", err.msg)
            end
        end
    end

    @testset "malformed files are errors naming the file" begin
        for body in (
                "[[ignore]]\nreason = \"no match\"\n",
                "ignore = \"not a table\"\n",
                "this is not toml = = \n",
            )
            mktempdir() do dir
                _warning_pkg(dir)
                write(ignore_path(dir), body)
                @test_throws r"sync-warnings-ignore\.toml" update(dir)
            end
        end
    end
end

@testitem "Julia floors in the managed standard (#246)" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _JULIA_FLOOR, _JULIA_COMPAT, update

    function _fake_pkg(dir; name = "Wombat", julia = nothing)
        compat = julia === nothing ? "" : "\n[compat]\njulia = \"$(julia)\"\n"
        write(
            joinpath(dir, "Project.toml"),
            "name = \"$name\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n" * compat
        )
        return dir
    end
    _p(dir, rel) = joinpath(dir, split(rel, '/')...)

    @testset "the floors" begin
        # The ecosystem floor is 1.12, where `[workspace]` loading starts.
        @test _JULIA_FLOOR == v"1.12"
        @test _JULIA_COMPAT == "1.12"
    end

    # The `test.yaml` job called `name`, up to the next job or the end.
    function job(wf, name)
        m = match(Regex("(?ms)^  $name:\n.*?(?=^  [\\w-]+:\n|\\z)"), wf)
        return m === nothing ? nothing : String(m.match)
    end
    workflow(dir) = read(_p(dir, ".github/workflows/test.yaml"), String)

    @testset "the floor has its own Linux job, read from compat" begin
        for julia in (nothing, "1.10, 1.11, 1.12", "1.13")
            mktempdir() do dir
                _fake_pkg(dir; julia)
                scaffold(dir)
                wf = workflow(dir)
                main, minimum = job(wf, "test"), job(wf, "minimum")
                @test occursin("julia_versions: '[\"1\", \"pre\"]'", main)
                @test occursin("julia_versions: '[\"min\"]'", minimum)
                @test occursin("os: '[\"ubuntu-latest\"]'", minimum)
                # No version is typed for the floor.
                @test !occursin("1.1", main * minimum)
            end
        end
    end

    @testset "update adds the job without the test job's settings" begin
        mktempdir() do dir
            _fake_pkg(dir; julia = "1.12")
            scaffold(dir)
            caller = _p(dir, ".github/workflows/test.yaml")
            wf = workflow(dir)
            old = replace(
                wf, job(wf, "minimum") => "",
                "      upload_coverage: true\n" =>
                    "      upload_coverage: true\n" *
                    "      os_pull_request: '[\"macOS-latest\"]'\n"
            )
            write(caller, old)
            update(dir)
            after = workflow(dir)
            minimum = job(after, "minimum")
            @test occursin("os_pull_request: ''", minimum)
            @test !occursin("macOS", minimum)
            update(dir)
            @test workflow(dir) == after
        end
    end

    @testset "the floor job takes the test job's limits" begin
        mktempdir() do dir
            _fake_pkg(dir; julia = "1.12")
            scaffold(dir)
            caller = _p(dir, ".github/workflows/test.yaml")
            limits = "      timeout_minutes: 120\n" *
                "      julia_threads: '4'\n"
            # Set by hand on the `test` job, as a slow package does.
            write(
                caller, replace(
                    workflow(dir),
                    "      upload_coverage: true\n" =>
                        "      upload_coverage: true\n" * limits;
                    count = 1
                )
            )
            update(dir)
            after = workflow(dir)
            @test occursin("timeout_minutes: 120", job(after, "minimum"))
            @test occursin("julia_threads: '4'", job(after, "minimum"))
            update(dir)
            @test workflow(dir) == after
            # A change to the `test` job's limit moves the floor job's.
            write(caller, replace(after, "120" => "90"; count = 1))
            update(dir)
            floor = job(workflow(dir), "minimum")
            @test occursin("timeout_minutes: 90", floor)
            @test !occursin("timeout_minutes: 120", floor)
        end
    end

    @testset "committed versions the floor job covers are dropped" begin
        using EpiAwarePackageTools: _raised_value
        low = v"1.13"
        @test _raised_value("[\"1.13\", \"1\", \"pre\"]", low) ==
            "[\"1\", \"pre\"]"
        # `lts` goes once 1.10 is out of range, as does all below the floor.
        @test _raised_value("[\"1.11\", \"1.12\", \"lts\"]", low) ==
            "[\"1\"]"
        @test _raised_value("1.12", low) == "1.13"
        # A single entry that is not `X.Y` is the package's own.
        @test _raised_value("1", low) == "1"
        @test _raised_value("[\"min\"]", low) == "[\"min\"]"
        @test _raised_value("[\"1.14\", \"1\"]", low) ==
            "[\"1.14\", \"1\"]"
    end

    @testset "the downgrade caller is pinned above the floor" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; downgrade_compat = true)
            wf = read(_p(dir, ".github/workflows/test.yaml"), String)
            @test occursin("downgrade-compat:", wf)
            # downgrade.yml's own default is '1.10', which the managed test env
            # cannot resolve on, so the job must be given a version above the
            # floor. The current release, not the floor itself: the
            # standard's test env cannot resolve on 1.11 (JET ships nothing for
            # 1.11 past 0.9.20, and that needs JuliaSyntax 0.4, which Runic 1
            # rules out), so pinning the job to the floor would
            # only go red on a conflict unrelated to the package.
            @test occursin("julia_version: '1'", wf)
            @test !occursin("julia_version: '1.10'", wf)
        end
    end

    @testset "the seeded test env leaves JET to the isolated environment" begin
        # DifferentiationInterfaceTest bounds JET below 0.12, but Julia 1.13
        # needs 0.12 or later, so seeding both makes the env unresolvable there.
        # JET runs in test/jet and neither variant lists it.
        for ad in (true, false)
            mktempdir() do dir
                _fake_pkg(dir)
                scaffold(dir; ad = ad)
                proj = read(_p(dir, "test/Project.toml"), String)
                @test !occursin("JET", proj)
                @test occursin(
                    "JET", read(
                        _p(dir, "test/jet/Project.toml"),
                        String
                    )
                )
            end
        end
    end

    @testset "update warns about JET beside DifferentiationInterfaceTest" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            @test !any(w -> occursin("lists JET", w), update(dir).warnings)
            tp = _p(dir, "test/Project.toml")
            write(
                tp, replace(
                    read(tp, String),
                    "[deps]\n" => "[deps]\nJET = " *
                        "\"c3a54625-cd67-489e-a8e7-0a5a0ff4e31b\"\n"
                )
            )
            ws = filter(w -> occursin("lists JET", w), update(dir).warnings)
            @test length(ws) == 1
            @test occursin("Julia 1.13", only(ws))
        end
    end

    @testset "a generated package is seeded at the ecosystem floor" begin
        mktempdir() do dir
            scaffold_generate(dir, "Fresh"; authors = ["Ada Lovelace"])
            proj = read(joinpath(dir, "Project.toml"), String)
            @test occursin("julia = \"1.12\"", proj)
        end
        # Unless the package declares it pins something unregistered.
        mktempdir() do dir
            scaffold_generate(
                dir, "Fresh"; authors = ["Ada Lovelace"],
                unregistered_sources = true
            )
            proj = read(joinpath(dir, "Project.toml"), String)
            @test occursin("julia = \"1.12\"", proj)
            @test !occursin("1.10", proj)
        end
    end

    @testset "the seeded matrix is a default, not a diktat (#73/#117)" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            caller = _p(dir, ".github/workflows/test.yaml")
            # A package may still choose its own matrix, with its rationale —
            # that is what #73/#117 exist for. The kit seeds the floor; it does
            # not overwrite a deliberate choice.
            before = read(caller, String)
            write(
                caller,
                replace(
                    before,
                    r"(?m)^      julia_versions: .*$" =>
                        "      # Pin the floor explicitly (Turing needs " *
                        "it).\n" *
                        "      julia_versions: '[\"1.11\", \"1\", \"pre\"]'";
                    count = 1
                )
            )
            res = update(dir)
            after = read(caller, String)
            @test occursin(
                "julia_versions: '[\"1.11\", \"1\", \"pre\"]'",
                after
            )
            @test occursin("Pin the floor explicitly", after)
            # An override at or above the floor draws no warning.
            @test !any(w -> occursin("below the", w), res.warnings)
            # Idempotent on the preserved override.
            update(dir)
            @test read(caller, String) == after
        end
    end

    @testset "seed-defaults are scoped to their caller, not the key name" begin
        using EpiAwarePackageTools: _merge_with_blocks
        # Two different reusable callers can render a same-named key
        # (`julia_version`): the kit's stake is only in `downgrade.yml`'s,
        # which a package may point at a different release. Scoping
        # seed-defaults to the workflow that renders the key, not the bare
        # key name, keeps any other reusable rendering a `julia_version` of
        # its own fully managed even though the name collides.
        seed = "    with:\n      julia_version: '1'\n"
        existing = "    with:\n      julia_version: '1.10'\n"
        # `downgrade.yml` seeds this key: the destination's override wins.
        @test occursin(
            "julia_version: '1.10'",
            _merge_with_blocks(seed, existing, "downgrade.yml")
        )
        # A different reusable rendering the same key name does not seed it:
        # the kit reclaims its managed value even though the bare key
        # matches.
        other = _merge_with_blocks(seed, existing, "some-other-reusable.yml")
        @test occursin("julia_version: '1'", other)
        @test !occursin("julia_version: '1.10'", other)
    end
end

@testitem "the kit is depended on as a registered package (#361)" begin
    using Test
    using Pkg
    using EpiAwarePackageTools
    using EpiAwarePackageTools: KIT_NAME, KIT_COMPAT,
        _detect_unregistered_sources, _SOURCES_ENVS, update

    function _fake_pkg(dir; name = "Wombat")
        write(
            joinpath(dir, "Project.toml"),
            "name = \"$name\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        return dir
    end
    _p(dir, rel) = joinpath(dir, split(rel, '/')...)

    # A `[sources]` entry pinning `name` by git, appended to an env.
    function _git_pin!(path, name; url = "https://example.invalid/$name.jl")
        pin = "$name = {url = \"$url\", rev = \"main\"}"
        text = read(path, String)
        text = if occursin(r"(?m)^\[sources\]", text)
            replace(text, r"(?m)^\[sources\]" => "[sources]\n$pin"; count = 1)
        else
            text * "\n[sources]\n$pin\n"
        end
        return write(path, text)
    end

    @testset "the managed bound admits the kit's own version" begin
        # The bound reaches back a minor so an adopter can resolve it before
        # this one is registered, which is what lets the ecosystem move off
        # its git pins ahead of a release rather than after. Two properties
        # matter, and both are asserted rather than trusted.
        proj = Pkg.TOML.parsefile(
            joinpath(pkgdir(EpiAwarePackageTools), "Project.toml")
        )
        v = VersionNumber(proj["version"])
        # It admits what the templates are written against.
        @test v in Pkg.Types.semver_spec(KIT_COMPAT)
        # And its newest minor is this one, so a release that moves `version`
        # has to move this too and the bound cannot silently lag behind.
        @test endswith(KIT_COMPAT, "$(v.major).$(v.minor)")
    end

    @testset "every managed env bounds the kit instead of git-pinning it" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; ad = true, benchmarks = true)
            for rel in _SOURCES_ENVS
                path = _p(dir, rel)
                isfile(path) || continue
                parsed = Pkg.TOML.parsefile(path)
                # No git pin anywhere, on the kit or otherwise.
                for (_, spec) in get(parsed, "sources", Dict{String, Any}())
                    @test !(spec isa AbstractDict && haskey(spec, "url"))
                end
                # And where the kit is a dep, it is bounded.
                if haskey(get(parsed, "deps", Dict{String, Any}()), KIT_NAME)
                    @test get(
                        get(parsed, "compat", Dict{String, Any}()),
                        KIT_NAME, nothing
                    ) == KIT_COMPAT
                end
            end
            # A freshly scaffolded package is not read as needing the floor.
            @test !_detect_unregistered_sources(dir)
        end
    end

    @testset "a leftover kit pin is dropped from every environment" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; ad = true)
            _git_pin!(_p(dir, "test/jet/Project.toml"), KIT_NAME)
            _git_pin!(_p(dir, "test/Project.toml"), KIT_NAME)
            res = update(dir)
            for rel in ("test/jet/Project.toml", "test/Project.toml")
                sources = get(
                    Pkg.TOML.parsefile(_p(dir, rel)), "sources", Dict()
                )
                @test !haskey(sources, KIT_NAME)
            end
            @test !any(w -> occursin(KIT_NAME, w), res.warnings)
            # A pin on the kit is not itself a reason to hold the floor.
            @test !_detect_unregistered_sources(dir)
        end
    end

    @testset "a package on the registry stays silent" begin
        mktempdir() do dir
            _fake_pkg(dir)
            res = scaffold(dir; ad = true)
            @test !any(w -> occursin(KIT_NAME, w), res.warnings)
            @test !any(
                w -> occursin(
                    "blocks this package's own registration",
                    w
                ), update(dir).warnings
            )
        end
    end

    @testset "a genuine unregistered pin is detected and preserved" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            @test !_detect_unregistered_sources(dir)
            # An ecosystem sibling awaiting registration, pinned by the package
            # itself: a resync must not reset the detection.
            _git_pin!(_p(dir, "Project.toml"), "Sibling")
            @test _detect_unregistered_sources(dir)
            # An explicit `false` still wins over the detection.
            @test !any(
                w -> occursin("downgrade-compat", w),
                update(dir; unregistered_sources = false).warnings
            )
        end
    end

    @testset "a path pin is not an unregistered pin" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; ad = true)
            # Every managed env path-pins the package under test. Counting
            # those would put the whole fleet on the floor for nothing.
            @test occursin(
                "{path =", read(_p(dir, "test/Project.toml"), String)
            )
            @test !_detect_unregistered_sources(dir)
        end
    end
end

@testitem "undeclared stdlib test deps are flagged (#263)" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _undeclared_test_stdlibs, _used_module_names,
        _declared_deps, _julia_stdlibs,
        _manifest_packages, update, _workspace_projects,
        _workspace_manifest_path, _workspace_member
    _p(dir, rel) = joinpath(dir, split(rel, '/')...)
    # A minimal resolved test manifest naming `pkgs` — the availability oracle
    # the scan reads (a real Manifest lists the full transitive set). Only the
    # `[[deps.Name]]` headers matter to `_manifest_packages`.
    _manifest(pkgs) = "manifest_format = \"2.0\"\n\n" *
        join(["[[deps.$n]]" for n in pkgs], "\n") * "\n"

    @testset "_julia_stdlibs reads the running Julia's stdlib set" begin
        libs = _julia_stdlibs()
        # A few load-bearing stdlibs are always present; JLL wrappers never are.
        @test "LinearAlgebra" in libs
        @test "Statistics" in libs
        @test "Test" in libs
        @test !any(endswith("_jll"), libs)
    end

    @testset "_used_module_names parses the using/import forms" begin
        src = """
        using Test
        using LinearAlgebra: dot
        using Statistics, Random
        import Printf as PF
        using Base.Threads
        # using Serialization
        using LibGit2  # trailing comment
        """
        names = _used_module_names(src)
        for n in (
                "Test", "LinearAlgebra", "Statistics", "Random", "Printf",
                "Base", "LibGit2",
            )
            @test n in names
        end
        # A commented-out line is not a use.
        @test !("Serialization" in names)
    end

    @testset "_declared_deps reads [deps], tolerates placeholders" begin
        mktempdir() do dir
            f = joinpath(dir, "Project.toml")
            write(f, "[deps]\nA = \"x\"\nB = \"y\"\n[compat]\nA = \"1\"\n")
            @test _declared_deps(f) == Set(["A", "B"])
            # A raw (unsubstituted) template is not valid TOML; skip it.
            write(f, "[deps]\n{{PACKAGE}} = \"{{UUID}}\"\nReal = \"z\"\n")
            @test _declared_deps(f) == Set(["Real"])
            @test _declared_deps(joinpath(dir, "nope.toml")) == Set{String}()
        end
    end

    @testset "_manifest_packages reads header names (both formats)" begin
        mktempdir() do dir
            f = joinpath(dir, "Manifest.toml")
            write(
                f,
                "manifest_format = \"2.0\"\n\n[[deps.Aqua]]\n" *
                    "uuid = \"x\"\n\n[[deps.Random]]\nuuid = \"y\"\n"
            )
            @test _manifest_packages(f) == Set(["Aqua", "Random"])
            # Format 1 headers (`[[Name]]`) parse too.
            write(f, "[[LinearAlgebra]]\nuuid = \"z\"\n")
            @test _manifest_packages(f) == Set(["LinearAlgebra"])
            @test _manifest_packages(joinpath(dir, "no.toml")) == Set{String}()
        end
    end

    @testset "the scan names only stdlibs absent from the resolved env" begin
        mktempdir() do dir
            mkpath(joinpath(dir, "test"))
            write(
                joinpath(dir, "Project.toml"),
                "name = \"Foo\"\n[deps]\n" *
                    "Distributions = \"31c24e10-a181-5473-b8eb-7969acd0382f\"\n"
            )
            write(
                _p(dir, "test/Project.toml"),
                "[deps]\nTest = \"8dfed614-e22c-5e08-85e1-65c5234f0b40\"\n"
            )
            # Resolved env: Test + Distributions, and Random pulled in
            # transitively by Distributions — but NOT LinearAlgebra/Statistics/
            # Printf. So Random must not be flagged though it is in no `[deps]`.
            write(
                _p(dir, "test/Manifest.toml"),
                _manifest(["Test", "Distributions", "Random"])
            )
            write(
                _p(dir, "test/runtests.jl"), """
                using Test
                using LinearAlgebra: dot
                using Statistics
                using Random          # transitive via Distributions -> available
                import Printf as PF
                using SomeThirdParty  # not a stdlib -> never flagged
                # using Serialization # commented -> not a use
                """
            )
            @test _undeclared_test_stdlibs(dir) ==
                ["LinearAlgebra", "Printf", "Statistics"]
        end
    end

    @testset "a transitively-available stdlib is not warned (#263 review)" begin
        # The narrow case a69e flagged: a stdlib reachable only through a
        # third-party main dep (never in any `[deps]` line) is available and
        # must not be flagged. Reading only `[deps]` used to warn it.
        mktempdir() do dir
            mkpath(joinpath(dir, "test"))
            write(
                joinpath(dir, "Project.toml"),
                "name = \"Foo\"\n[deps]\n" *
                    "Distributions = \"31c24e10-a181-5473-b8eb-7969acd0382f\"\n"
            )
            write(_p(dir, "test/Project.toml"), "[deps]\n")
            write(
                _p(dir, "test/Manifest.toml"),
                _manifest(["Distributions", "Random"])
            )
            write(_p(dir, "test/runtests.jl"), "using Random\n")
            @test _undeclared_test_stdlibs(dir) == String[]
        end
    end

    @testset "a stdlib in test/Project.toml [deps] is not flagged" begin
        mktempdir() do dir
            mkpath(joinpath(dir, "test"))
            write(
                _p(dir, "test/Project.toml"),
                "[deps]\nLinearAlgebra = " *
                    "\"37e2e46d-f89d-539d-b4ee-838fcccc9c8e\"\n"
            )
            # Manifest present (so the scan runs) but without LinearAlgebra;
            # the direct `[deps]` entry is what keeps it off the list.
            write(_p(dir, "test/Manifest.toml"), _manifest(["Test"]))
            write(_p(dir, "test/runtests.jl"), "using LinearAlgebra\n")
            @test _undeclared_test_stdlibs(dir) == String[]
        end
    end

    @testset "no manifest / no test dir means no warning" begin
        # Without a resolved manifest, transitive availability is unknowable, so
        # the scan stays silent rather than false-flag (a bare CI checkout).
        mktempdir() do dir
            mkpath(joinpath(dir, "test"))
            write(_p(dir, "test/Project.toml"), "[deps]\n")
            write(_p(dir, "test/runtests.jl"), "using LinearAlgebra\n")
            @test _undeclared_test_stdlibs(dir) == String[]
        end
        # No test/ directory at all: nothing to scan.
        mktempdir() do dir
            @test _undeclared_test_stdlibs(dir) == String[]
        end
    end

    @testset "the workspace projects list is bounded by its table" begin
        mktempdir() do dir
            proj = joinpath(dir, "Project.toml")
            write(
                proj,
                "name = \"Foo\"\n\n[workspace]\n" *
                    "projects = [\"test\", \"docs\"]\n"
            )
            @test _workspace_projects(proj) == ["test", "docs"]
            # A `projects` key belonging to a later table is not the
            # workspace's, and an empty `[workspace]` declares no members.
            write(
                proj,
                "name = \"Foo\"\n\n[workspace]\n\n[extras]\n" *
                    "projects = [\"docs\"]\n"
            )
            @test _workspace_projects(proj) == String[]
            write(proj, "name = \"Foo\"\n")
            @test _workspace_projects(proj) == String[]
            @test _workspace_projects(joinpath(dir, "none.toml")) == String[]
        end
    end

    @testset "workspace members match the way Pkg matches" begin
        # Pkg joins each `projects` entry to the workspace root and compares
        # it with `samefile`, so every spelling of one directory is a member.
        mktempdir() do dir
            mkpath(joinpath(dir, "test"))
            mkpath(joinpath(dir, "docs"))
            for entry in ("test", "./test", "test/", "./test/")
                write(
                    joinpath(dir, "Project.toml"),
                    "name = \"Foo\"\n\n[workspace]\nprojects = [\"" *
                        entry * "\"]\n"
                )
                @test _workspace_member(dir, "test")
                @test !_workspace_member(dir, "docs")
            end
            # A listed directory that is not on disk answers no member, and
            # so does a subdirectory the table never names.
            write(
                joinpath(dir, "Project.toml"),
                "name = \"Foo\"\n\n[workspace]\n" *
                    "projects = [\"bench\", \"docs\"]\n"
            )
            @test !_workspace_member(dir, "bench")
            @test !_workspace_member(dir, "test")
        end
    end

    @testset "the resolved manifest follows Pkg's workspace rule" begin
        # A subdirectory listed in the root `[workspace] projects` shares the
        # root resolve from 1.12. Both sides of that boundary are asked for
        # by version, so one run pins the rule in either direction.
        mktempdir() do dir
            mkpath(joinpath(dir, "test"))
            write(
                joinpath(dir, "Project.toml"),
                "name = \"Foo\"\n\n[workspace]\nprojects = [\"test\"]\n"
            )
            @test _workspace_manifest_path(
                dir, "test"; version = v"1.12.0"
            ) == joinpath(dir, "Manifest.toml")
            @test _workspace_manifest_path(
                dir, "test"; version = v"1.11.6"
            ) == _p(dir, "test/Manifest.toml")
        end
        # A subdirectory the workspace does not list keeps its own resolve.
        mktempdir() do dir
            mkpath(joinpath(dir, "test"))
            mkpath(joinpath(dir, "docs"))
            write(
                joinpath(dir, "Project.toml"),
                "name = \"Foo\"\n\n[workspace]\nprojects = [\"docs\"]\n"
            )
            @test _workspace_manifest_path(
                dir, "test"; version = v"1.12.0"
            ) == _p(dir, "test/Manifest.toml")
        end
    end

    @testset "workspace layout: the shared root manifest is the oracle" begin
        # The managed shape lists `test` in the root `[workspace] projects`,
        # so from 1.12 Pkg resolves it into the root Manifest.toml. Each case
        # asks for both sides of that boundary in the same run.
        _ws(dir) = write(
            joinpath(dir, "Project.toml"),
            "name = \"Foo\"\n\n[workspace]\n" *
                "projects = [\"test\", \"docs\"]\n"
        )
        # A stdlib the root resolve does not carry is flagged.
        mktempdir() do dir
            mkpath(joinpath(dir, "test"))
            _ws(dir)
            write(_p(dir, "test/Project.toml"), "[deps]\n")
            write(joinpath(dir, "Manifest.toml"), _manifest(["Test"]))
            write(_p(dir, "test/runtests.jl"), "using LinearAlgebra\n")
            @test _undeclared_test_stdlibs(dir; version = v"1.12.0") ==
                ["LinearAlgebra"]
            # Below the boundary the absent `test/Manifest.toml` is the
            # resolve, and no manifest means no verdict.
            @test _undeclared_test_stdlibs(dir; version = v"1.11.6") ==
                String[]
        end
        # One the root resolve does carry is not flagged, even with a
        # `test/Manifest.toml` that lacks it sitting alongside.
        mktempdir() do dir
            mkpath(joinpath(dir, "test"))
            _ws(dir)
            write(_p(dir, "test/Project.toml"), "[deps]\n")
            write(joinpath(dir, "Manifest.toml"), _manifest(["LinearAlgebra"]))
            write(_p(dir, "test/Manifest.toml"), _manifest(["Test"]))
            write(_p(dir, "test/runtests.jl"), "using LinearAlgebra\n")
            @test _undeclared_test_stdlibs(dir; version = v"1.12.0") ==
                String[]
            @test _undeclared_test_stdlibs(dir; version = v"1.11.6") ==
                ["LinearAlgebra"]
        end
        # A `test/Manifest.toml` carrying the stdlib is not the resolve from
        # 1.12, so the root's verdict stands and the stdlib stays flagged.
        mktempdir() do dir
            mkpath(joinpath(dir, "test"))
            _ws(dir)
            write(_p(dir, "test/Project.toml"), "[deps]\n")
            write(joinpath(dir, "Manifest.toml"), _manifest(["Test"]))
            write(
                _p(dir, "test/Manifest.toml"), _manifest(["LinearAlgebra"])
            )
            write(_p(dir, "test/runtests.jl"), "using LinearAlgebra\n")
            @test _undeclared_test_stdlibs(dir; version = v"1.12.0") ==
                ["LinearAlgebra"]
            @test _undeclared_test_stdlibs(dir; version = v"1.11.6") ==
                String[]
        end
    end

    @testset "update warns on an adopter's undeclared stdlib" begin
        mktempdir() do dir
            write(
                joinpath(dir, "Project.toml"),
                "name = \"Wombat\"\n" *
                    "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                    "authors = [\"Ada Lovelace\"]\n"
            )
            scaffold(dir)
            # A freshly scaffolded package uses no undeclared stdlib (and has no
            # manifest yet either) — no warning.
            res = update(dir)
            @test !any(
                w -> occursin(
                    "declared in neither test/Project.toml",
                    w
                ), res.warnings
            )
            # A contributor adds `using LinearAlgebra` without declaring it, in
            # an instantiated env (manifest present) that does not resolve it.
            # `scaffold` writes the `[workspace]` shape, so the resolve lands
            # at the root from 1.12 and in `test/` before it; both are seeded
            # so the warning is checked whichever one is read.
            write(
                _p(dir, "test/renewal_tests.jl"),
                "using LinearAlgebra: dot\n"
            )
            write(
                joinpath(dir, "Manifest.toml"),
                _manifest(["Test", "Aqua", "JET"])
            )
            write(
                _p(dir, "test/Manifest.toml"),
                _manifest(["Test", "Aqua", "JET"])
            )
            res2 = update(dir)
            hit = filter(
                w -> occursin(
                    "declared in neither test/Project.toml",
                    w
                ), res2.warnings
            )
            @test length(hit) == 1
            @test occursin("LinearAlgebra", only(hit))
            # The kit never edits the package-owned test/Project.toml.
            @test !occursin(
                "LinearAlgebra",
                read(_p(dir, "test/Project.toml"), String)
            )
        end
    end

    @testset "update reads the manifests under the layout they hold" begin
        mktempdir() do dir
            write(
                joinpath(dir, "Project.toml"),
                "name = \"Wombat\"\n" *
                    "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                    "authors = [\"Ada Lovelace\"]\n"
            )
            scaffold(dir)
            proj = joinpath(dir, "Project.toml")
            # An adopter without the `[workspace]` stanza: its test env
            # resolved into `test/Manifest.toml`, and the root manifest holds
            # only the package's own deps.
            write(
                proj,
                replace(
                    read(proj, String),
                    r"(?ms)^\[workspace\]\n.*?(?=^\[|\z)" => ""
                )
            )
            @test !occursin("[workspace]", read(proj, String))
            write(
                _p(dir, "test/renewal_tests.jl"),
                "using LinearAlgebra: dot\n"
            )
            write(
                _p(dir, "test/Manifest.toml"),
                _manifest(["Test", "Aqua", "JET", "LinearAlgebra"])
            )
            write(
                joinpath(dir, "Manifest.toml"),
                _manifest(["Test", "Aqua", "JET"])
            )
            res = update(dir)
            # LinearAlgebra is resolved in the env that is actually read, so
            # nothing is flagged.
            @test !any(w -> occursin("LinearAlgebra", w), res.warnings)
            # The same call injects the stanza, so the next resolve moves to
            # the root and a later sync judges against that.
            @test occursin("[workspace]", read(proj, String))
        end
    end
end

@testitem "opt-in EpiAware org branding (#242)" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _detect_org_branding, _org_footer_message,
        _ORG_LOGO_REL, _ORG_SITE, _ORG_GITHUB,
        update

    function _fake_pkg(dir; name = "Wombat")
        write(
            joinpath(dir, "Project.toml"),
            "name = \"$name\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        return dir
    end
    _p(dir, rel) = joinpath(dir, split(rel, '/')...)
    _cfg(dir) = joinpath(dir, "docs", "docs_config.jl")
    # Flip the package-owned opt-in, the one line an adopter writes.
    function _set_branding!(dir, on::Bool)
        cfg = _cfg(dir)
        text = read(cfg, String)
        write(
            cfg,
            replace(
                text, r"const ORG_BRANDING = (true|false)" => "const " *
                    "ORG_BRANDING = $(on)"
            )
        )
        return dir
    end

    @testset "default is off: a third-party adopter gets no branding" begin
        mktempdir() do dir
            _fake_pkg(dir)
            res = scaffold(dir)
            # The scaffolded config carries the flag, defaulted off.
            @test occursin(
                "const ORG_BRANDING = false", read(
                    _cfg(dir),
                    String
                )
            )
            @test !_detect_org_branding(dir)
            @test res.org_branding == :skipped
            # No org logo asset, and the package's own logo is untouched.
            @test !isfile(_p(dir, _ORG_LOGO_REL))
            @test isfile(_p(dir, "docs/src/assets/logo.svg"))
            # No org line in the managed README block.
            readme = read(joinpath(dir, "README.md"), String)
            @test !occursin("EpiAware ecosystem", readme)
            @test occursin("## Contributing", readme)
            # No org branding in the docs footer, just the standard credit.
            mts = read(_p(dir, "docs/src/.vitepress/config.mts"), String)
            @test occursin("DocumenterVitepress.jl", mts)
            @test !occursin("epiaware-logo.svg", mts)
            @test !occursin(_ORG_SITE, mts)
            # And no placeholder survives into the emitted file.
            @test !occursin("{{ORG_FOOTER_MESSAGE}}", mts)
        end
    end

    @testset "opting in adds the README section, footer and logo" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            _set_branding!(dir, true)
            @test _detect_org_branding(dir)
            res = update(dir)
            @test res.org_branding == :created

            # The kit-provided org logo lands, distinct from the package logo.
            org_logo = _p(dir, _ORG_LOGO_REL)
            @test isfile(org_logo)
            @test occursin("EpiAware", read(org_logo, String))
            @test read(org_logo, String) !=
                read(_p(dir, "docs/src/assets/logo.svg"), String)

            # The README gains the managed org section, inside the markers.
            readme = read(joinpath(dir, "README.md"), String)
            @test occursin("## Part of the EpiAware ecosystem", readme)
            @test occursin(_ORG_SITE, readme)
            si = findfirst("<!-- standard-sections:start -->", readme)
            ei = findlast("<!-- standard-sections:end -->", readme)
            bi = findfirst("Part of the EpiAware ecosystem", readme)
            @test first(si) < first(bi) < first(ei)
            # The other managed sections are still there.
            @test occursin("## Contributing", readme)
            @test occursin("## Code of conduct", readme)

            # The docs footer gains the logo + org links, keeping the credit.
            mts = read(_p(dir, "docs/src/.vitepress/config.mts"), String)
            @test occursin("epiaware-logo.svg", mts)
            @test occursin(_ORG_SITE, mts)
            @test occursin(_ORG_GITHUB, mts)
            @test occursin("DocumenterVitepress.jl", mts)
            # Referenced through the site base, not root-absolute: a versioned
            # deploy is served under /Package.jl/vX.Y/, where /logo.svg 404s.
            @test occursin("\${baseTemp.base}epiaware-logo.svg", mts)
            @test !occursin("\"/epiaware-logo.svg\"", mts)
        end
    end

    @testset "idempotent, and opting back out removes the branding" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            _set_branding!(dir, true)
            update(dir)
            readme_on = read(joinpath(dir, "README.md"), String)
            mts_on = read(_p(dir, "docs/src/.vitepress/config.mts"), String)

            # A second sync writes nothing — the sync is a fixed point with
            # branding on.
            res2 = update(dir)
            @test res2.org_branding == :unchanged
            @test read(joinpath(dir, "README.md"), String) == readme_on
            @test read(_p(dir, "docs/src/.vitepress/config.mts"), String) ==
                mts_on
            @test isfile(_p(dir, _ORG_LOGO_REL))

            # Turning it back off withdraws every trace of the branding.
            _set_branding!(dir, false)
            res3 = update(dir)
            @test res3.org_branding == :removed
            @test !isfile(_p(dir, _ORG_LOGO_REL))
            readme_off = read(joinpath(dir, "README.md"), String)
            @test !occursin("EpiAware ecosystem", readme_off)
            @test occursin("## Contributing", readme_off)
            mts_off = read(_p(dir, "docs/src/.vitepress/config.mts"), String)
            @test !occursin("epiaware-logo.svg", mts_off)
            @test occursin("DocumenterVitepress.jl", mts_off)

            # And off is itself a fixed point: nothing left to remove.
            res4 = update(dir)
            @test res4.org_branding == :skipped
        end
    end

    @testset "the flag is package-owned: a sync never flips it" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            _set_branding!(dir, true)
            # update passes no branding kwarg — it must read the
            # package's committed choice, not revert it to the default. This is
            # the scheduled template-sync's path.
            update(dir)
            @test _detect_org_branding(dir)
            @test occursin("const ORG_BRANDING = true", read(_cfg(dir), String))
            # An unforced re-scaffold leaves the package-owned config alone too.
            scaffold(dir)
            @test _detect_org_branding(dir)
            @test occursin(
                "## Part of the EpiAware ecosystem",
                read(joinpath(dir, "README.md"), String)
            )
        end
    end

    @testset "force re-lays the config, and the result is self-consistent" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            _set_branding!(dir, true)
            update(dir)
            @test isfile(_p(dir, _ORG_LOGO_REL))

            # `force` re-lays the package-owned files, docs_config.jl included,
            # so it resets the flag to the template default — that is what force
            # means. What must NOT happen is the flag being reset while the
            # branding is applied from the pre-reset value: that leaves a repo
            # with a branded footer, an unbranded README and a flag saying off,
            # whose next sync then strips the branding it never agreed to lose.
            # Every surface must agree with the flag left on disk.
            res = scaffold(dir; force = true)
            @test !_detect_org_branding(dir)
            @test occursin(
                "const ORG_BRANDING = false", read(
                    _cfg(dir),
                    String
                )
            )
            @test res.org_branding == :removed
            @test !isfile(_p(dir, _ORG_LOGO_REL))
            @test !occursin(
                "EpiAware ecosystem",
                read(joinpath(dir, "README.md"), String)
            )
            mts = read(_p(dir, "docs/src/.vitepress/config.mts"), String)
            @test !occursin("epiaware-logo.svg", mts)

            # And the following sync agrees: nothing left to strip.
            res2 = update(dir)
            @test res2.org_branding == :skipped
            @test !_detect_org_branding(dir)
        end
    end

    @testset "a commented-out flag reads as off, not on" begin
        mktempdir() do dir
            mkpath(joinpath(dir, "docs"))
            # Commenting the const out is the obvious way to turn branding off.
            # An unanchored match would read this as still on and brand a repo
            # whose owner had just opted out.
            write(
                _cfg(dir),
                "# To join the org, uncomment:\n" *
                    "# const ORG_BRANDING = true\n"
            )
            @test !_detect_org_branding(dir)
            # A commented-out line above the real one does not win either.
            write(
                _cfg(dir),
                "# const ORG_BRANDING = true\n" *
                    "const ORG_BRANDING = false\n"
            )
            @test !_detect_org_branding(dir)
            # And the live line is still read when it is genuinely set.
            write(
                _cfg(dir),
                "# const ORG_BRANDING = false\n" *
                    "const ORG_BRANDING = true\n"
            )
            @test _detect_org_branding(dir)
        end
    end

    @testset "opting out never deletes a file the kit did not write" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            # Branding is off, but the package has its own file at the org
            # logo's path. It is not the kit's to delete.
            own = _p(dir, _ORG_LOGO_REL)
            mkpath(dirname(own))
            write(own, "<svg><!-- the package's own file --></svg>")
            res = @test_logs (:warn, r"not the logo this kit ships") begin
                update(dir)
            end
            @test res.org_branding == :skipped
            @test isfile(own)
            @test occursin("the package's own file", read(own, String))
        end
    end

    @testset "footer message rendering" begin
        # Off: the DocumenterVitepress credit alone, exactly as before #242.
        off = _org_footer_message(false)
        @test occursin("DocumenterVitepress.jl", off)
        @test !occursin("EpiAware", off)
        # On: logo + org links, and the credit is kept.
        on = _org_footer_message(true)
        @test occursin("epiaware-logo.svg", on)
        @test occursin(_ORG_SITE, on)
        @test occursin(_ORG_GITHUB, on)
        @test occursin("DocumenterVitepress.jl", on)
        # Spliced into a backtick template literal in config.mts, so it must
        # carry no backtick of its own, and the `${...}` it does carry is the
        # deliberate base interpolation.
        @test !occursin('`', on)
        @test !occursin('`', off)
    end

    @testset "detection defaults off and tolerates an older config" begin
        mktempdir() do dir
            # No docs_config.jl at all (a package predating the docs seed).
            @test !_detect_org_branding(dir)
            mkpath(joinpath(dir, "docs"))
            # A config predating the key defaults off rather than erroring.
            write(_cfg(dir), "const LIGHT_TUTORIALS = String[]\n")
            @test !_detect_org_branding(dir)
            write(_cfg(dir), "const ORG_BRANDING = true\n")
            @test _detect_org_branding(dir)
            write(_cfg(dir), "const ORG_BRANDING = false\n")
            @test !_detect_org_branding(dir)
        end
    end
end

@testitem "dependabot groups bumps into one PR per ecosystem (#249)" begin
    using Test
    using EpiAwarePackageTools
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir)
        dep = read(_dest(dir, ".github/dependabot.yml"), String)
        # EVERY entry carries a `groups:` block with a wildcard pattern, so a
        # run's bumps land in one grouped PR each rather than a PR per workflow
        # file / per package — the storm Sam hit (#249). Asserted against the
        # entry count rather than a hardcoded number, so adding an ecosystem
        # entry cannot quietly add an *ungrouped* one: the invariant is
        # "grouped, one per entry", not "there are exactly N entries".
        entries = count("package-ecosystem:", dep)
        @test entries == 3
        @test count("groups:", dep) == entries
        @test count("patterns:", dep) == entries
        @test count("- \"*\"", dep) == entries
        @test occursin("      github-actions:\n", dep)
        @test occursin("      julia:\n", dep)
        # The isolated test environments (`test/jet`, `test/formatter`, and
        # with `ad = true` also `test/ad` / `test/ADFixtures`) are not
        # `[workspace]` members, so the `directory: "/"` julia entry never sees
        # them and their pins drift from `test/Project.toml`'s. A separate
        # entry over `/test/*` watches them, in its own group so a JET or
        # Runic minor — a breaking bump under 0.x semver — is reviewed
        # on its own rather than bundled with the workspace updates. A glob
        # because which of those directories exist is per-package.
        @test occursin("      julia-isolated:\n", dep)
        @test occursin("- \"/test/*\"", dep)
        # Every entry runs daily (#312). The grouping above is what makes that
        # affordable: a grouped PR is refreshed in place, so the shorter
        # interval buys faster updates rather than more open PRs. Asserted
        # here, on the same scaffold, because the two settings only make
        # sense together — daily and ungrouped is the storm #249 fixed.
        @test count("interval: \"daily\"", dep) == entries
        @test !occursin("interval: \"weekly\"", dep)
        # No placeholder survives into the emitted config.
        @test !occursin("{{", dep)
    end
end

@testitem "EXTENSIONS_SINGLE_PAGE gives one Extensions page (#560)" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n" *
                "\n[weakdeps]\n" *
                "Plots = \"91a5bcdd-55d7-5caf-9e0b-520d859cae80\"\n" *
                "DataFrames = \"a93c6f00-e57d-5684-b7b6-d8193f3e46c0\"\n" *
                "\n[extensions]\n" *
                "WombatPlotsExt = \"Plots\"\n" *
                "WombatTablesExt = \"DataFrames\"\n"
        )
        scaffold(dir)
        # The default is unchanged: one page per extension.
        @test isfile(_dest(dir, "docs/src/extensions/plots.md"))
        @test !isfile(_dest(dir, "docs/src/extensions.md"))

        cfg = _dest(dir, "docs/docs_config.jl")
        write(
            cfg, read(cfg, String) * "\nconst EXTENSIONS_SINGLE_PAGE = " *
                "true\n"
        )
        update(dir)
        nav = Dict(include(_dest(dir, "docs/pages.jl")))
        ref = nav["Reference"]
        @test ("Extensions" => "extensions.md") in ref
        @test !occursin(
            "extensions/plots.md", read(
                _dest(
                    dir,
                    "docs/pages.jl"
                ), String
            )
        )

        # `scaffold` seeds the one page, with a section per extension.
        rm(_dest(dir, "docs/src/extensions"); recursive = true)
        scaffold(dir)
        page = read(_dest(dir, "docs/src/extensions.md"), String)
        @test occursin("(@id extensions)", page)
        @test occursin("## DataFrames", page)
        @test occursin("## Plots", page)
        @test occursin("WombatPlotsExt", page)
        @test !isdir(_dest(dir, "docs/src/extensions"))
    end
end

@testitem "extensions get a docs nav group and seeded pages (#319)" begin
    using Test
    using Markdown
    import Pkg
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _package_extensions, _extensions_nav_entries,
        _extension_stem, _extension_slug
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)

    # The stem drops the two affixes that carry no information, so the nav and
    # the page name read as the feature rather than as a module name.
    @test _extension_stem("WombatPlotsExt", "Wombat") == "Plots"
    @test _extension_stem("WombatComposedDistributionsExt", "Wombat") ==
        "ComposedDistributions"
    # An extension named exactly `<Package>Ext` keeps its full name rather
    # than stemming to nothing.
    @test _extension_stem("WombatExt", "Wombat") == "WombatExt"
    @test _extension_slug("ComposedDistributions") == "composed-distributions"

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n" *
                "\n[weakdeps]\n" *
                "Plots = \"91a5bcdd-55d7-5caf-9e0b-520d859cae80\"\n" *
                "DataFrames = \"a93c6f00-e57d-5684-b7b6-d8193f3e46c0\"\n" *
                "\n[extensions]\n" *
                "WombatPlotsExt = \"Plots\"\n" *
                "WombatTablesExt = [\"DataFrames\", \"Plots\"]\n"
        )

        # Detected from Project.toml, with no opt-in kwarg: an extension is a
        # fact about the package, not a CI choice.
        pages = _package_extensions(dir)
        @test length(pages) == 2
        # Labelled by the weakdep(s) that trigger the extension, sorted so the
        # nav order does not depend on TOML table order.
        @test [p.title for p in pages] == ["DataFrames + Plots", "Plots"]
        @test [p.slug for p in pages] == ["tables", "plots"]

        @test _extensions_nav_entries(dir) == [
            "DataFrames + Plots" => "extensions/tables.md",
            "Plots" => "extensions/plots.md",
        ]

        scaffold(dir)
        pages_jl = read(_dest(dir, "docs/pages.jl"), String)
        @test occursin("\"Extensions\" => [", pages_jl)
        @test occursin("extensions/plots.md", pages_jl)
        @test occursin("extensions/tables.md", pages_jl)
        @test !occursin("{{", pages_jl)
        # The nav tree still evaluates: a malformed substitution would take
        # every adopter's docs build down at `include("pages.jl")`. The
        # Extensions group sits under Reference (#569).
        nav_pages = Dict(include(_dest(dir, "docs/pages.jl")))
        @test any(
            e -> e isa Pair && e.first == "Extensions", nav_pages["Reference"]
        )

        # Every entry resolves to a seeded page.
        plots_md = _dest(dir, "docs/src/extensions/plots.md")
        @test isfile(plots_md)
        @test isfile(_dest(dir, "docs/src/extensions/tables.md"))
        page = read(plots_md, String)
        @test occursin("(@id extension-plots)", page)
        @test occursin("WombatPlotsExt", page)
        # The extension's triggers are in the docs environment, so the seeded
        # `@autodocs` is live: the extension module exists once the build
        # loads them. Asserted against the parsed page, not the source text:
        # Documenter parses with the `Markdown` stdlib, which has no
        # CommonMark HTML-block handling (the parser quirk behind #301/#304).
        docs_deps = Pkg.TOML.parsefile(_dest(dir, "docs/Project.toml"))["deps"]
        @test haskey(docs_deps, "Plots")
        @test haskey(docs_deps, "DataFrames")
        parsed = Markdown.parse(page)
        blocks = [el for el in parsed.content if el isa Markdown.Code]
        @test any(b -> b.language == "@autodocs", blocks)
        @test !any(b -> b.language == "markdown", blocks)
        @test occursin(
            "Modules = [Base.get_extension(Wombat, " *
                ":WombatPlotsExt)]", page
        )

        # The pages are package-owned: authored scope prose survives a sync.
        authored = "# Plots extension\n\nAuthored prose.\n"
        write(plots_md, authored)
        EpiAwarePackageTools.update(dir)
        @test read(plots_md, String) == authored
        # ... and a re-scaffold, which does reach the package-owned seeds:
        # write-once means the authored page is preserved, not re-seeded.
        scaffold(dir)
        @test read(plots_md, String) == authored
        # `force` is the documented way back to the seeded page, as for every
        # other package-owned file.
        scaffold(dir; force = true)
        @test occursin("(@id extension-plots)", read(plots_md, String))
    end
end

@testitem "a package with no extensions gets no Extensions nav (#319)" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _package_extensions, _extensions_nav_entries
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        @test isempty(_package_extensions(dir))
        @test isempty(_extensions_nav_entries(dir))

        scaffold(dir)
        pages_jl = read(_dest(dir, "docs/pages.jl"), String)
        @test !occursin(
            "Extensions", pages_jl[
                (something(findfirst("pages = [", pages_jl)).start):end,
            ]
        )
        @test !isdir(_dest(dir, "docs/src/extensions"))
    end
end

@testitem "coverage task actually instruments the test run (#315)" begin
    using Test
    using EpiAwarePackageTools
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

    # `Pkg.test()` spawns its own child process for the actual test run, so an
    # outer `--code-coverage=user` on the driving `julia` process never reaches
    # it; only `Pkg.test(coverage=true, ...)` controls the child's
    # instrumentation. `coverage-ad` runs `runtests.jl` directly (no spawned
    # child), so its own `--code-coverage=user` is legitimate and left alone —
    # assertions below are scoped to the `coverage:` task's own recipe.
    function _check_coverage_recipe(dir)
        tf = read(_dest(dir, "Taskfile.yml"), String)
        cov_recipe = split(tf, "coverage-ad:")[1]
        @test occursin(
            "Pkg.test(coverage=true, test_args=[\"skip_quality\"])",
            cov_recipe
        )
        @test !occursin("--code-coverage=user", cov_recipe)
        # The post-processing step used to `Pkg.add("Coverage")` into
        # `--project=test`, dirtying the adopter's tracked `test/Project.toml`
        # (adds the dep, reorders entries) on every routine coverage run. A
        # shared environment keeps that dependency out of the tracked project
        # files.
        @test occursin("julia --project=@coverage -e", cov_recipe)
        @test !occursin(
            "julia --project=test -e 'using Pkg; Pkg.add(\"Coverage\")",
            cov_recipe
        )
    end

    @testset "ad = true (Taskfile.yml)" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; ad = true)
            _check_coverage_recipe(dir)
        end
    end

    @testset "ad = false (Taskfile.noad.yml)" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; ad = false)
            _check_coverage_recipe(dir)
        end
    end
end

@testitem "extension slugs and the manifest hold up at the edges (#319)" begin
    using Test
    using Markdown
    import Pkg
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _package_extensions
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)

    @testset "two extensions stemming alike keep separate pages" begin
        mktempdir() do dir
            # `WombatPlotsExt` loses the package prefix, `PlotsExt` never had
            # one: both stem to `Plots`. Left unresolved, two nav entries would
            # point at one page and one extension would be documented under the
            # other's label.
            write(
                joinpath(dir, "Project.toml"),
                "name = \"Wombat\"\n" *
                    "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                    "authors = [\"Ada Lovelace\"]\n" *
                    "\n[weakdeps]\n" *
                    "Plots = \"91a5bcdd-55d7-5caf-9e0b-520d859cae80\"\n" *
                    "DataFrames = \"a93c6f00-e57d-5684-b7b6-d8193f3e46c0\"\n" *
                    "\n[extensions]\n" *
                    "WombatPlotsExt = \"Plots\"\n" *
                    "PlotsExt = \"DataFrames\"\n"
            )
            pages = _package_extensions(dir)
            @test length(pages) == 2
            @test length(unique(p.slug for p in pages)) == 2

            # Uniqueness is enforced, not assumed: a fallback slug can itself
            # land on one that was free in the first pass, since
            # `WombatPlotsExtExt` stems to the `PlotsExt` a bare `PlotsExt`
            # slugs to.
            three = joinpath(dir, "three")
            mkpath(three)
            write(
                joinpath(three, "Project.toml"),
                "name = \"Wombat\"\n" *
                    "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                    "authors = [\"Ada Lovelace\"]\n" *
                    "\n[weakdeps]\n" *
                    "Plots = \"91a5bcdd-55d7-5caf-9e0b-520d859cae80\"\n" *
                    "DataFrames = \"a93c6f00-e57d-5684-b7b6-d8193f3e46c0\"\n" *
                    "Random = \"9a3f8284-a2c9-5f02-9a11-845980a1fd5c\"\n" *
                    "\n[extensions]\n" *
                    "WombatPlotsExt = \"Plots\"\n" *
                    "PlotsExt = \"DataFrames\"\n" *
                    "WombatPlotsExtExt = \"Random\"\n"
            )
            trio = _package_extensions(three)
            @test length(trio) == 3
            @test length(unique(p.slug for p in trio)) == 3
            @test all(!isempty(p.slug) for p in trio)

            scaffold(dir)
            # Every nav entry resolves to a page of its own.
            pgs = read(_dest(dir, "docs/pages.jl"), String)
            for p in pages
                @test occursin("extensions/" * p.slug * ".md", pgs)
                @test isfile(
                    _dest(
                        dir,
                        "docs/src/extensions/" * p.slug * ".md"
                    )
                )
                # The page documents its own extension, not its twin's.
                @test occursin(
                    p.name,
                    read(
                        _dest(dir, "docs/src/extensions/" * p.slug * ".md"),
                        String
                    )
                )
            end
        end
    end

    @testset "declaring an extension later is picked up automatically (#170/#328/#354)" begin
        mktempdir() do dir
            write(
                joinpath(dir, "Project.toml"),
                "name = \"Wombat\"\n" *
                    "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                    "authors = [\"Ada Lovelace\"]\n"
            )
            res = scaffold(dir)
            # No extensions: nothing to seed, nothing to warn about, and the
            # manifest still reports the pair.
            @test isempty(res.extension_pages.created)
            @test isempty(res.extension_pages.preserved)
            @test !any(w -> occursin("extensions/", w), res.warnings)

            # The package declares an extension after adopting the kit. A
            # re-scaffold seeds the page (absent, so write-once writes it)
            # and regenerates the managed `pages.jl`, which links it
            # automatically -- before #170/#328/#354, `pages.jl` was
            # write-once too, so this needed a warning plus a hand-pasted nav
            # entry (see the git history of this test).
            proj = joinpath(dir, "Project.toml")
            write(
                proj,
                read(proj, String) *
                    "\n[weakdeps]\n" *
                    "Plots = \"91a5bcdd-55d7-5caf-9e0b-520d859cae80\"\n" *
                    "\n[extensions]\n" *
                    "WombatPlotsExt = \"Plots\"\n"
            )
            res2 = scaffold(dir)
            @test length(res2.extension_pages.created) == 1
            @test isfile(_dest(dir, "docs/src/extensions/plots.md"))
            @test res2.pages == :refreshed
            pgs2 = read(_dest(dir, "docs/pages.jl"), String)
            @test occursin("\"Plots\" => \"extensions/plots.md\"", pgs2)
            # Already linked by the regeneration above, so nothing to warn
            # about.
            @test !any(w -> occursin("extensions/plots.md", w), res2.warnings)

            # A further re-scaffold changes nothing of substance: the page is
            # preserved (write-once), and the nav entry survives being
            # regenerated again.
            res3 = scaffold(dir)
            @test !any(w -> occursin("extensions/plots.md", w), res3.warnings)
            @test length(res3.extension_pages.preserved) == 1
            @test isempty(res3.extension_pages.created)
            @test occursin(
                "\"Plots\" => \"extensions/plots.md\"",
                read(_dest(dir, "docs/pages.jl"), String)
            )
        end
    end

    @testset "update seeds a missing extension page and the docs triggers" begin
        mktempdir() do dir
            write(
                joinpath(dir, "Project.toml"),
                "name = \"Wombat\"\n" *
                    "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                    "authors = [\"Ada Lovelace\"]\n"
            )
            scaffold(dir)
            # A package that adopted the kit before it seeded extension pages,
            # then declared an extension: `update` seeds the page, adds the
            # trigger to the docs environment (with the package's own bound),
            # and the managed nav already links it, so nothing is unreachable.
            proj = joinpath(dir, "Project.toml")
            write(
                proj,
                read(proj, String) *
                    "\n[weakdeps]\n" *
                    "Plots = \"91a5bcdd-55d7-5caf-9e0b-520d859cae80\"\n" *
                    "\n[extensions]\n" *
                    "WombatPlotsExt = \"Plots\"\n" *
                    "\n[compat]\n" *
                    "Plots = \"1\"\n"
            )
            res = EpiAwarePackageTools.update(dir)
            plots_md = _dest(dir, "docs/src/extensions/plots.md")
            @test isfile(plots_md)
            @test occursin("```@autodocs", read(plots_md, String))
            @test !any(w -> occursin("extensions/", w), res.warnings)
            @test res.extension_pages.created == [plots_md]
            docs = Pkg.TOML.parsefile(_dest(dir, "docs/Project.toml"))
            @test haskey(docs["deps"], "Plots")
            @test docs["compat"]["Plots"] == "1"
            # A further update changes nothing, and never rewrites the page.
            write(plots_md, "# Authored\n")
            res2 = EpiAwarePackageTools.update(dir)
            @test read(plots_md, String) == "# Authored\n"
            @test res2.extension_pages.created == String[]
            @test res2.extension_pages.preserved == [plots_md]
        end
    end

    @testset "a package can keep the triggers out of its docs environment" begin
        mktempdir() do dir
            write(
                joinpath(dir, "Project.toml"),
                "name = \"Wombat\"\n" *
                    "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                    "authors = [\"Ada Lovelace\"]\n" *
                    "\n[weakdeps]\n" *
                    "Plots = \"91a5bcdd-55d7-5caf-9e0b-520d859cae80\"\n" *
                    "\n[extensions]\n" *
                    "WombatPlotsExt = \"Plots\"\n"
            )
            scaffold(dir)
            cfg = _dest(dir, "docs/docs_config.jl")
            write(
                cfg,
                read(cfg, String) *
                    "\nconst EXTENSION_TRIGGERS_IN_DOCS = false\n"
            )
            rm(_dest(dir, "docs/src/extensions/plots.md"))
            docs_toml = _dest(dir, "docs/Project.toml")
            write(
                docs_toml,
                replace(
                    read(docs_toml, String),
                    r"(?m)^Plots = .*\n" => ""
                )
            )
            EpiAwarePackageTools.update(dir)
            docs = Pkg.TOML.parsefile(docs_toml)
            @test !haskey(docs["deps"], "Plots")
            # Without the trigger the seeded block is inert, as before.
            page = read(_dest(dir, "docs/src/extensions/plots.md"), String)
            content = Markdown.parse(page).content
            blocks = [el for el in content if el isa Markdown.Code]
            @test !any(b -> startswith(b.language, "@"), blocks)
            @test any(b -> b.language == "markdown", blocks)
        end
    end
end

@testitem "scaffolded output is Runic-clean (#344)" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: SCAFFOLD_TEMPLATES, _templates_dir
    using Runic

    # `templates/` itself is excluded from formatting (#363): several of its
    # `.jl` files carry a `{{PLACEHOLDER}}` in `using`/`import` position and
    # are hard parse errors until substituted, so Runic (AST-based) cannot
    # check the raw tree. Before Runic that gap was silent churn — a managed
    # file could land in a downstream repo already unclean, and that repo had
    # no way to fix it (JuliaFormatter.format just reformatted it locally on
    # every run). Under Runic an unclean managed file is a hard `--check`
    # failure in the adopter's own CI, which the adopter cannot fix (the file
    # is regenerated by `update`) and did not cause. So the guard runs here
    # instead: substitute every template through the real `scaffold` path,
    # across every combination of the flags that change which templates are
    # selected and what gets substituted into them, and Runic-check the
    # result. Every combination must already be `.jl`-clean.
    #
    # Checking the emitted tree rather than `templates/` is also the stricter
    # test, not just the only workable one. What an adopter's own formatter
    # job sees is the substituted file, and substitution can change the tree
    # Runic formats, so a raw template being clean neither implies nor is
    # implied by the emitted file being clean.
    #
    # `[extensions]` is part of the sweep because it is the one nav fragment
    # driven by the target's Project.toml rather than by a kwarg, and its
    # entries are the last thing in the Extensions group -- the position
    # Runic's trailing comma lands on (#413).

    # Where each destination came from, so a failure names the file to edit
    # rather than a path in a temp dir. `docs/pages.jl` is applied by
    # `_apply_pages` rather than copied, so it is not a table entry (#170).
    dest_to_src = Dict{String, String}(
        t.dest => t.src for t in SCAFFOLD_TEMPLATES if endswith(t.src, ".jl")
    )
    dest_to_src["docs/pages.jl"] = "docs/pages.jl"

    # Every `.jl` under `templates/` has to reach the sweep, or the guard is
    # silently partial: a template gated on a flag combination not swept, or
    # never wired into the scaffold at all, would go unchecked here and
    # unchecked everywhere (#420). Hold the two sets equal instead of
    # trusting the walk to have covered them.
    templates_root = _templates_dir()
    template_jl = Set{String}()
    for (root, _, files) in walkdir(templates_root), f in files
        endswith(f, ".jl") || continue
        push!(
            template_jl,
            join(splitpath(relpath(joinpath(root, f), templates_root)), '/')
        )
    end
    @test !isempty(template_jl)
    # Reported as two differences rather than one set equality, so a failure
    # prints the file that moved rather than both whole sets.
    @test setdiff(template_jl, Set(values(dest_to_src))) == Set{String}()
    @test setdiff(Set(values(dest_to_src)), template_jl) == Set{String}()

    # Destinations reached by at least one combination of the sweep, as posix
    # relative paths to compare against the template set.
    covered = Set{String}()

    for ad in (true, false), benchmarks in (true, false),
            extensions in (true, false)

        mktempdir() do dir
            ext_toml = extensions ?
                "\n[weakdeps]\n" *
                "Plots = \"91a5bcdd-55d7-5caf-9e0b-520d859cae80\"\n" *
                "Zed = \"00000000-0000-0000-0000-00000000000f\"\n" *
                "\n[extensions]\n" *
                "FakePkgPlotsExt = \"Plots\"\n" *
                "FakePkgZedExt = \"Zed\"\n" : ""
            write(
                joinpath(dir, "Project.toml"),
                "name = \"FakePkg\"\n" *
                    "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                    "authors = [\"Ada Lovelace\"]\n" * ext_toml
            )
            scaffold(dir; ad = ad, benchmarks = benchmarks)
            pages = read(joinpath(dir, "docs", "pages.jl"), String)
            # Guard against the sweep going vacuous: the Extensions group has
            # to actually be there for its formatting to mean anything.
            @test occursin("\"Extensions\" => [", pages) == extensions
            emitted = Tuple{String, String}[]
            for (root, _, files) in walkdir(dir), f in files
                endswith(f, ".jl") || continue
                path = joinpath(root, f)
                rel = join(splitpath(relpath(path, dir)), '/')
                push!(covered, rel)
                push!(emitted, (rel, path))
            end
            code = Runic.main(["--check", "--diff", dir])
            # The diff is against a temp dir nobody can edit, so on failure
            # re-check per file and report the templates behind it. Only on
            # failure: the whole-tree pass is one walk, this is one Runic run
            # per emitted file. The exit code is still asserted below, so a
            # non-zero run no single file reproduces (a parse error, say)
            # cannot pass as an empty list.
            unclean = code == 0 ? String[] :
                sort(
                    [
                        "templates/" * get(dest_to_src, rel, rel)
                        for (rel, path) in emitted
                        if Runic.main(["--check", path]) != 0
                    ]
                )
            @test isempty(unclean)
            @test code == 0
        end
    end

    # No `.jl` template escaped the sweep above. Compared on destinations,
    # since a template is free to be written somewhere other than its own
    # path (the AD/no-AD pairs do exactly that).
    @test setdiff(Set(keys(dest_to_src)), covered) == Set{String}()
end

# Freshening moves a managed caller's reusable-workflow ref forwards to the
# newest commit that touched the workflow it wraps, and does nothing else: a
# ref that is already current or ahead, one that floats on a branch, and one
# the resolver cannot speak to are all left exactly as committed (#425).
@testitem "reusable-workflow refs are freshened forwards only (#425)" begin
    using Test
    # `Base.CoreLogging`, not the `Logging` stdlib: `Logging` is not a
    # declared dep of the managed test environment, and declaring one
    # here would push it to every adopter for the sake of a test.
    using Base.CoreLogging: NullLogger, with_logger
    using EpiAwarePackageTools
    using EpiAwarePackageTools: scaffold, update, ReusableRefSource,
        _REUSABLE_SEED_REFS

    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)

    function _fake_pkg(dir)
        write(
            joinpath(dir, "Project.toml"),
            "name = \"FakePkg\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        return dir
    end

    # A stubbed resolver, so the policy is exercised with no network. `latest`
    # answers from `refs`, falling back to the workflow's own seed so every
    # caller the test is not about resolves to what it already pins and stays
    # quiet; `nothing` in `refs` models an unresolvable workflow. `is_newer`
    # answers from `ahead`, keyed by the (committed, candidate) pair, and
    # `nothing` (the default) models a pair that cannot be compared. Both
    # record their calls, so a test can assert none were made.
    function _stub_source(refs::Dict, ahead::Dict = Dict())
        calls = String[]
        latest = function (workflow)
            push!(calls, "latest:" * workflow)
            return haskey(refs, workflow) ? refs[workflow] :
                get(_REUSABLE_SEED_REFS, workflow, nothing)
        end
        is_newer = function (current, candidate)
            push!(calls, "is_newer:" * current * ":" * candidate)
            return get(ahead, (current, candidate), nothing)
        end
        return ReusableRefSource(latest, is_newer), calls
    end

    committed = "a"^40
    newest = "b"^40

    # Pin `test.yaml`'s `tests.yml` caller at `ref`, as Dependabot or an
    # earlier adoption would have left it.
    function _pin_tests_caller(dir, ref)
        caller = _dest(dir, ".github/workflows/test.yaml")
        write(
            caller,
            replace(
                read(caller, String),
                r"(tests\.yml@)\S+" => SubstitutionString("\\1" * ref)
            )
        )
        return caller
    end

    # A docs caller that already passes `split_deploy` and `timeout_minutes`
    # at a ref from before the input existed, as a repo that took the kit's
    # input through an earlier `update` has it. Only freshening can move it
    # without naming the ref, and it takes the workflow's newest commit.
    @testset "a docs caller with split_deploy at a stale ref is advanced" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            caller = _dest(dir, ".github/workflows/document.yaml")
            text = read(caller, String)
            @test occursin("split_deploy: true", text)
            pinned = replace(
                text,
                r"(documentation\.yml@)\S+" =>
                    SubstitutionString("\\g<1>" * committed)
            )
            write(caller, pinned)
            # Without freshening the pin is the package's and stays.
            update(dir)
            kept = read(caller, String)
            @test occursin("documentation.yml@" * committed, kept)
            source, _ = _stub_source(
                Dict("documentation.yml" => newest),
                Dict((committed, newest) => true)
            )
            with_logger(NullLogger()) do
                update(dir; freshen_reusable_refs = true, ref_source = source)
            end
            moved = read(caller, String)
            @test occursin("documentation.yml@" * newest, moved)
            @test !occursin(committed, moved)
            @test count("split_deploy: true", moved) == 1
            @test occursin("timeout_minutes: 90", moved)
        end
    end

    @testset "a ref behind the workflow's newest commit is advanced" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            caller = _pin_tests_caller(dir, committed)
            source, calls = _stub_source(
                Dict("tests.yml" => newest), Dict((committed, newest) => true)
            )
            res = with_logger(NullLogger()) do
                update(dir; freshen_reusable_refs = true, ref_source = source)
            end
            @test occursin("tests.yml@" * newest, read(caller, String))
            @test isempty(res.warnings)
            @test "is_newer:" * committed * ":" * newest in calls
            # Idempotent: a second run has nothing left to move.
            after = read(caller, String)
            source2, _ = _stub_source(
                Dict("tests.yml" => newest), Dict((committed, newest) => true)
            )
            with_logger(NullLogger()) do
                update(dir; freshen_reusable_refs = true, ref_source = source2)
            end
            @test read(caller, String) == after
        end
    end

    @testset "freshening ignores the package's own org" begin
        # The reusables live at EpiAware/.github whatever org the package
        # itself sits in, so a custom `org` leaves the caller freshened.
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; org = "SomeOtherOrg")
            caller = _pin_tests_caller(dir, committed)
            source, _ = _stub_source(
                Dict("tests.yml" => newest), Dict((committed, newest) => true)
            )
            with_logger(NullLogger()) do
                update(
                    dir; org = "SomeOtherOrg", freshen_reusable_refs = true,
                    ref_source = source
                )
            end
            txt = read(caller, String)
            @test occursin(
                "EpiAware/.github/.github/workflows/tests.yml@" * newest, txt
            )
        end
    end

    @testset "a ref already at the newest commit is left alone" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            caller = _dest(dir, ".github/workflows/test.yaml")
            before = read(caller, String)
            source, calls = _stub_source(Dict())
            res = with_logger(NullLogger()) do
                update(dir; freshen_reusable_refs = true, ref_source = source)
            end
            @test read(caller, String) == before
            @test isempty(res.warnings)
            # Nothing to compare when the candidate is what is already there.
            @test !any(startswith(c, "is_newer:") for c in calls)
        end
    end

    @testset "a ref ahead of the newest commit is never rewound" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            # The Dependabot case: it bumps to the `.github` head, which is a
            # descendant of the newest commit touching any one workflow. A
            # freshener that took the newest per-file commit unconditionally
            # would revert every such bump.
            caller = _pin_tests_caller(dir, committed)
            source, _ = _stub_source(
                Dict("tests.yml" => newest), Dict((committed, newest) => false)
            )
            res = with_logger(NullLogger()) do
                update(dir; freshen_reusable_refs = true, ref_source = source)
            end
            @test occursin("tests.yml@" * committed, read(caller, String))
            @test isempty(res.warnings)
        end
    end

    @testset "an unresolvable workflow keeps its committed ref" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            caller = _pin_tests_caller(dir, committed)
            before = read(caller, String)
            # Offline, unauthenticated, rate-limited or simply absent
            # upstream: all reach `update` as an unresolved candidate.
            source, _ = _stub_source(Dict("tests.yml" => nothing))
            res = with_logger(NullLogger()) do
                update(dir; freshen_reusable_refs = true, ref_source = source)
            end
            @test read(caller, String) == before
            @test any(
                occursin("could not resolve", w) && occursin("tests.yml", w)
                    for w in res.warnings
            )
        end
    end

    @testset "an uncomparable ref keeps its committed ref" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            # A SHA the org repository does not know (e.g. taken from a fork)
            # cannot be shown to be older, so it is not moved.
            caller = _pin_tests_caller(dir, committed)
            source, _ = _stub_source(Dict("tests.yml" => newest))
            res = with_logger(NullLogger()) do
                update(dir; freshen_reusable_refs = true, ref_source = source)
            end
            @test occursin("tests.yml@" * committed, read(caller, String))
            @test any(occursin("could not compare", w) for w in res.warnings)
        end
    end

    @testset "a branch or tag ref is never resolved or replaced" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            caller = _pin_tests_caller(dir, "main")
            source, calls = _stub_source(Dict("tests.yml" => newest))
            res = with_logger(NullLogger()) do
                update(dir; freshen_reusable_refs = true, ref_source = source)
            end
            @test occursin("tests.yml@main", read(caller, String))
            @test isempty(res.warnings)
            @test !("latest:tests.yml" in calls)
        end
    end

    @testset "update makes no network call by default" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            caller = _pin_tests_caller(dir, committed)
            before = read(caller, String)
            source, calls = _stub_source(
                Dict("tests.yml" => newest), Dict((committed, newest) => true)
            )
            update(dir; ref_source = source)
            @test read(caller, String) == before
            @test isempty(calls)
        end
    end
end

# `update` reports a retired name found in a package's own prose, but it only
# reads the package's files. A retired name in one of the kit's templates is
# written into every adopter on each sync, and the adopter cannot correct it
# because the next sync reverts the edit, so the templates are held to the
# same standard here.
@testitem "templates name no retired tool or path" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: RETIRED_PATHS, RETIRED_PROSE,
        _PROSE_OK_MARKER, _templates_dir

    terms = vcat(RETIRED_PATHS, [e.term for e in RETIRED_PROSE])
    root = _templates_dir()
    hits = String[]
    for (dir, _, names) in walkdir(root), name in names
        path = joinpath(dir, name)
        text = read(path, String)
        # A template that names a retired tool to explain the retirement
        # opts out the same way package-owned prose does.
        (isvalid(text) && !occursin(_PROSE_OK_MARKER, text)) || continue
        for term in terms
            occursin(term, text) &&
                push!(hits, string(relpath(path, root), ": ", term))
        end
    end
    # Compared against the empty vector rather than asserted empty, so a
    # failure names the file and the term.
    @test sort(hits) == String[]
end

# The managed callers must work on a repo whose default workflow permissions
# are read-only, and the Taskfile must not mutate package-owned files.
@testitem "workflow templates: permissions, coverage-ad, dependabot (#468 #458 #452)" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)
    _proj() = "name = \"Wombat\"\n" *
        "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
        "authors = [\"Ada Lovelace\"]\n"

    mktempdir() do dir
        write(joinpath(dir, "Project.toml"), _proj())
        scaffold(dir)
        # #468: the nested Documenter job asks for write scopes, so the
        # caller job has to grant them.
        doc = read(_dest(dir, ".github/workflows/document.yaml"), String)
        @test occursin(
            "    permissions:\n      contents: write\n" *
                "      statuses: write\n      pull-requests: write\n" *
                "      issues: write\n", doc
        )
        # #458: the coverage-ad processing step runs in an isolated env.
        tf = read(_dest(dir, "Taskfile.yml"), String)
        ad_line = only(
            filter(
                l -> occursin("lcov-ad.info\", cov", l),
                split(tf, '\n')
            )
        )
        @test occursin("--project=@coverage", ad_line)
        @test !occursin("--project=test ", ad_line)
        # #452: no benchmark/ directory, so dependabot must not name it.
        dep = read(_dest(dir, ".github/dependabot.yml"), String)
        @test !occursin("\"/benchmark\"", dep)
    end

    mktempdir() do dir
        write(joinpath(dir, "Project.toml"), _proj())
        scaffold(dir; benchmarks = true)
        dep = read(_dest(dir, ".github/dependabot.yml"), String)
        @test occursin("      - \"/benchmark\"\n", dep)
        # The comment must not claim the workspace covers benchmark/.
        @test !occursin("and (when benchmarks are", dep)
        # `update` keeps it, recovered from the committed benchmark/.
        update(dir)
        dep2 = read(_dest(dir, ".github/dependabot.yml"), String)
        @test occursin("      - \"/benchmark\"\n", dep2)
    end
end

# Optional reusable inputs are rendered only when set and survive a resync.
@testitem "workflow templates: optional timeout and thread inputs (#521 #536 #557)" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: scaffold_inputs
    using EpiAwarePackageTools: update
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; downgrade_compat = true)
        t = read(_dest(dir, ".github/workflows/test.yaml"), String)
        ad = read(_dest(dir, ".github/workflows/ad.yaml"), String)
        # Defaults render nothing.
        @test !occursin("julia_threads", t * ad)
        @test !occursin("timeout_minutes", t)
        ds = read(_dest(dir, ".github/workflows/downstream.yaml"), String)
        @test occursin("test_args", ds)
        @test occursin("timeout_minutes", ds)
    end

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(
            dir; downgrade_compat = true, downgrade_timeout = 90,
            test_timeout = 75, test_julia_threads = 2,
            ad_julia_threads = "auto"
        )
        t = read(_dest(dir, ".github/workflows/test.yaml"), String)
        ad = read(_dest(dir, ".github/workflows/ad.yaml"), String)
        @test occursin(
            "      timeout_minutes: 75\n      julia_threads: '2'\n" *
                "    secrets:",
            t
        )
        @test occursin("      timeout_minutes: 90\n    secrets:", t)
        @test occursin("      julia_threads: 'auto'\n    secrets:", ad)
        # A bare resync keeps them.
        update(dir)
        t2 = read(_dest(dir, ".github/workflows/test.yaml"), String)
        ad2 = read(_dest(dir, ".github/workflows/ad.yaml"), String)
        @test occursin("julia_threads: '2'", t2)
        @test occursin("timeout_minutes: 90", t2)
        @test occursin("timeout_minutes: 75", t2)
        @test occursin("julia_threads: 'auto'", ad2)
        @test_throws ErrorException scaffold_inputs(dir; downgrade_timeout = 0)
        @test_throws ErrorException scaffold_inputs(dir; test_timeout = 0)
        @test_throws ErrorException scaffold_inputs(
            dir; test_julia_threads = "x"
        )
    end
end

@testitem "workflow templates: ad_julia_versions sets the AD Julia versions" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: scaffold_inputs
    using EpiAwarePackageTools: update, _ad_julia_versions_line
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)

    # Unset renders nothing, so the reusable's own default applies.
    @test _ad_julia_versions_line(nothing) == ""
    @test _ad_julia_versions_line(["1", "lts"]) ==
        "      julia_versions: '[\"1\",\"lts\"]'\n"
    # A single string is one version.
    @test _ad_julia_versions_line("pre") ==
        "      julia_versions: '[\"pre\"]'\n"
    @test_throws ErrorException _ad_julia_versions_line(String[])
    @test_throws ErrorException _ad_julia_versions_line([""])
    @test_throws ErrorException _ad_julia_versions_line(["1", "1"])
    @test_throws ErrorException _ad_julia_versions_line(["1'"])

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        ad_path = _dest(dir, ".github/workflows/ad.yaml")
        scaffold(dir; ad = true)
        @test !occursin("julia_versions", read(ad_path, String))
        scaffold(dir; force = true, ad = true, ad_julia_versions = ["1", "lts"])
        ad = read(ad_path, String)
        @test occursin("backends:", ad)
        @test occursin(
            "      julia_versions: '[\"1\",\"lts\"]'\n    secrets:", ad
        )
        # A bare resync keeps it.
        update(dir)
        @test occursin(
            "julia_versions: '[\"1\",\"lts\"]'", read(ad_path, String)
        )
        @test_throws ErrorException scaffold_inputs(
            dir; ad_julia_versions = String[]
        )
        @test_throws TypeError scaffold_inputs(
            dir; ad_julia_versions = [1]
        )
    end
end

@testitem "update keeps a package's own entries in test/jet/Project.toml" begin
    using Test
    using Pkg
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = false)
        path = joinpath(dir, "test", "jet", "Project.toml")
        seeded = read(path, String)
        # A hard dependency pinned by git, as the package itself declares it.
        extra = replace(
            seeded,
            "[sources]\n" => "[sources]\nOther = {url = " *
                "\"https://github.com/Org/Other.jl\", rev = \"dev\"}\n",
            "[deps]\n" => "[deps]\nOther = " *
                "\"11111111-1111-1111-1111-111111111111\"\n",
            "[compat]\n" => "[compat]\nOther = \"0.1\"\n"
        )
        @test extra != seeded
        write(path, extra)
        update(dir)
        after = read(path, String)
        @test occursin(
            "Other = \"11111111-1111-1111-1111-111111111111\"", after
        )
        @test Pkg.TOML.parse(after)["sources"]["Other"] ==
            Dict("url" => "https://github.com/Org/Other.jl", "rev" => "dev")
        @test occursin("Other = \"0.1\"", after)
        # Managed entries stay where the kit renders them, and a second sync
        # changes nothing.
        @test Pkg.TOML.parse(after)["sources"]["Wombat"] ==
            Dict("path" => "../..")
        update(dir)
        @test read(path, String) == after
        # Without extras the file is exactly what the template renders.
        write(path, seeded)
        update(dir)
        @test read(path, String) == seeded
    end
end

@testitem "sync helpers handle absent and unreadable inputs" begin
    using Test
    using Pkg
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _preserve_project, _without_julia_versions,
        _target_julia_compat_lowest, _raise_env_floors!, _compat_lowest,
        _caller_job_name, _CALLER_JOB

    mktempdir() do dir
        # No Project.toml, or no julia compat, means no lowest version.
        @test _target_julia_compat_lowest(dir) === nothing
        write(joinpath(dir, "Project.toml"), "name = \"X\"\n")
        @test _target_julia_compat_lowest(dir) === nothing
        write(
            joinpath(dir, "Project.toml"), "[compat]\njulia = \"1.10, 1.12\"\n"
        )
        @test _target_julia_compat_lowest(dir) == v"1.10"
        # Nothing to raise without the environments.
        @test isempty(_raise_env_floors!(dir))
        mkpath(joinpath(dir, "test"))
        write(
            joinpath(dir, "test", "Project.toml"),
            "[compat]\nTestItemRunner = \"^1.0\"\nOther = \"weird\"\n"
        )
        @test _raise_env_floors!(dir) == ["test/Project.toml"]
        test_project = read(joinpath(dir, "test", "Project.toml"), String)
        @test occursin("TestItemRunner = \"1.3\"", test_project)
        @test _compat_lowest("weird") === nothing
    end

    # A table the template does not render is appended with the package's
    # entries, and a path that is not the JET environment is untouched.
    mktempdir() do dir
        jet = joinpath(dir, "test", "jet")
        mkpath(jet)
        path = joinpath(jet, "Project.toml")
        write(path, "[deps]\nA = \"1\"\n\n[sources]\nB = {path = \"..\"}\n")
        content = "[deps]\nA = \"1\"\n"
        out = _preserve_project(content, path)
        @test Pkg.TOML.parse(out)["sources"]["B"] == Dict("path" => "..")
        @test _preserve_project(
            content, joinpath(dir, "Project.toml")
        ) == content
        @test _preserve_project(
            content, joinpath(jet, "absent", "Project.toml")
        ) == content
    end

    # A widened bound is kept, a bound the template raised is replaced, and
    # unparsable input is returned as rendered.
    mktempdir() do dir
        path = joinpath(dir, "Project.toml")
        content = "[compat]\nA = \"1.2\"\nB = \"2\"\n"
        write(path, "[compat]\nA = \"1.2, 3\"\nB = \"1\"\n")
        out = _preserve_project(content, path)
        @test occursin("A = \"1.2, 3\"", out)
        @test occursin("B = \"2\"", out)
        write(path, "not [ toml")
        @test _preserve_project(content, path) == content
    end

    # A block with no `with:` or only Julia-version keys.
    @test _without_julia_versions("") == ""
    @test _without_julia_versions("    uses: x\n") == "    uses: x\n"
    kept = _without_julia_versions(
        "    with:\n      a: 1\n      julia_versions: '[\"1\"]'\n" *
            "      julia-version: '1.12'\n"
    )
    @test occursin("a: 1", kept)
    @test !occursin("julia", kept)
end

@testitem "test environment floors are raised on a sync (#640)" begin
    using Test
    import Pkg
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update, _compat_lowest

    @test _compat_lowest("1") == v"1"
    @test _compat_lowest("1.1, 1.2") == v"1.1"
    @test _compat_lowest("^1.2.3") == v"1.2.3"
    # An upper-bound range reads as the lowest version it admits.
    @test _compat_lowest("1, < 0.0.1") == v"0"
    @test _compat_lowest("f8b46487-2199") === nothing

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = true)
        path = joinpath(dir, "test", "Project.toml")
        seeded = read(path, String)
        @test occursin("TestItemRunner = \"1.3\"", seeded)
        # An adopter that seeded a looser bound is raised, and told so.
        loose = replace(
            seeded, "TestItemRunner = \"1.3\"" => "TestItemRunner = \"1\""
        )
        write(path, loose)
        res = update(dir)
        @test "test/Project.toml" in replace.(res.updated, "\\" => "/") ||
            any(endswith("test/Project.toml"), res.updated)
        # Written back with Pkg's layout, so compared as data.
        @test Pkg.TOML.parsefile(path) == Pkg.TOML.parse(seeded)
        # The kit bound is raised to the series that syncs the file, in each
        # environment that carries one.
        kit = EpiAwarePackageTools.KIT_COMPAT
        @test occursin("EpiAwarePackageTools = \"$kit\"", seeded)
        write(
            path,
            replace(
                seeded,
                "EpiAwarePackageTools = \"$kit\"" =>
                    "EpiAwarePackageTools = \"0.5.3\""
            )
        )
        res = update(dir)
        @test occursin("EpiAwarePackageTools = \"$kit\"", read(path, String))
        # A newer major the package admits survives the raise.
        write(
            path,
            replace(
                seeded,
                "TestItemRunner = \"1.3\"" => "TestItemRunner = \"1, 2\""
            )
        )
        update(dir)
        @test occursin("TestItemRunner = \"1.3, 2\"", read(path, String))
        # The `[deps]` UUID line is untouched, and a bound already at or
        # above the floor is left alone.
        write(
            path,
            replace(
                seeded,
                "TestItemRunner = \"1.3\"" => "TestItemRunner = \"1.4\""
            )
        )
        update(dir)
        @test occursin("TestItemRunner = \"1.4\"", read(path, String))
        @test occursin("TestItemRunner = \"f8b46487", read(path, String))
    end
end

@testitem "unregistered [sources] pins: no downgrade job or flag (#645)" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update
    _p(dir, rel) = joinpath(dir, split(rel, '/')...)

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = false, downgrade_compat = true)
        test_yaml = _p(dir, ".github/workflows/test.yaml")
        @test occursin("downgrade-compat:", read(test_yaml, String))
        # A git pin on a sibling: the downgrade job is dropped, with a warning.
        write(
            joinpath(dir, "Project.toml"),
            read(joinpath(dir, "Project.toml"), String) *
                "\n[sources]\nSib = " *
                "{url = \"https://github.com/Org/Sib.jl\", " *
                "rev = \"0123456789abcdef0123456789abcdef01234567\"}\n"
        )
        res = update(dir; ad = false, downgrade_compat = true)
        @test !occursin("downgrade-compat:", read(test_yaml, String))
        @test any(
            w -> occursin("downgrade-compat is not written", w), res.warnings
        )
        # The pre-commit hook skips `rev = "<hex>"` lines, short commits too.
        hook = read(_p(dir, ".pre-commit-config.yaml"), String)
        @test occursin("--exclude-lines", hook)
        @test occursin("[0-9a-f]{7,40}", hook)
    end
end

@testitem "update writes the licence declaration once" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update, _license_from_text, _apply_license_field

    @test _license_from_text("MIT License\n\nCopyright") == "MIT"
    @test _license_from_text("Apache License\n Version 2.0, January 2004") ==
        "Apache-2.0"
    @test _license_from_text(
        "GNU GENERAL PUBLIC LICENSE\n Version 2, June 1991"
    ) == "GPL-2.0-or-later"
    @test _license_from_text("Proprietary") === nothing

    mktempdir() do dir
        proj = joinpath(dir, "Project.toml")
        write(
            proj,
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\nversion = \"0.1.0\"\n"
        )
        res = scaffold(dir; ad = false)
        text = read(proj, String)
        @test occursin("license = \"MIT\"\nversion = \"0.1.0\"", text)
        @test any(endswith("Project.toml"), res.created) ||
            any(endswith("Project.toml"), res.updated)
        # Written once, and a declared value is the package's own.
        @test _apply_license_field(dir, "MIT") === :preserved
        update(dir; ad = false)
        @test read(proj, String) == text
    end
    # A committed licence file decides the identifier; an unrecognised one
    # is left for the package to declare.
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "version = \"0.1.0\"\n"
        )
        write(
            joinpath(dir, "LICENSE"),
            "Apache License\n Version 2.0, January 2004\n"
        )
        # The licence the sync resolves agrees with the file, so it is written;
        # one that names another licence is left for the package to declare.
        @test _apply_license_field(dir, "MIT") === :skipped
        @test _apply_license_field(dir, "Apache-2.0") === :injected
        project = read(joinpath(dir, "Project.toml"), String)
        @test occursin("license = \"Apache-2.0\"", project)
    end
    # An empty or single-quoted declaration is still a declaration.
    for decl in ("license = \"\"", "license = 'MIT'")
        mktempdir() do dir
            write(
                joinpath(dir, "Project.toml"),
                "name = \"Wombat\"\n$decl\nversion = \"0.1.0\"\n"
            )
            @test _apply_license_field(dir, "MIT") === :preserved
        end
    end
    mktempdir() do dir
        write(joinpath(dir, "Project.toml"), "name = \"Wombat\"\n")
        write(joinpath(dir, "LICENSE"), "Proprietary\n")
        @test _apply_license_field(dir, "MIT") === :skipped
        @test !occursin("license", read(joinpath(dir, "Project.toml"), String))
        @test _apply_license_field(joinpath(dir, "absent"), "MIT") === :skipped
    end
end

@testitem "unregistered_sources reads only the test and root environments" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _detect_unregistered_sources

    pin = "[sources]\nSib = {url = \"https://github.com/Org/Sib.jl\", " *
        "rev = \"0123456789abcdef0123456789abcdef01234567\"}\n"
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n"
        )
        for rel in ("docs", "benchmark", "test/jet", "test/ad")
            mkpath(joinpath(dir, rel))
            write(joinpath(dir, rel, "Project.toml"), pin)
        end
        @test !_detect_unregistered_sources(dir)
        mkpath(joinpath(dir, "test"))
        write(joinpath(dir, "test", "Project.toml"), pin)
        @test _detect_unregistered_sources(dir)
        rm(joinpath(dir, "test", "Project.toml"))
        project = joinpath(dir, "Project.toml")
        write(project, read(project, String) * pin)
        @test _detect_unregistered_sources(dir)
    end
end

@testitem "the comparison backend order follows the backend catalogue" begin
    using Test
    using EpiAwarePackageTools

    compare = joinpath(
        pkgdir(EpiAwarePackageTools), "templates", "benchmark", "compare.jl"
    )
    src = read(compare, String)
    order = match(r"const BACKEND_ORDER = \[(.*?)\]"s, src)
    quoted = eachmatch(r"\"([^\"]+)\"", order.captures[1])
    listed = [String(m.captures[1]) for m in quoted]
    headers = [b.header for b in EpiAwarePackageTools._AD_BACKENDS]
    # Every catalogue backend is ordered, so none falls to the end unnamed.
    @test Set(headers) ⊆ Set(listed)
    @test "ReverseDiff (compiled)" in listed
end

@testitem "ad.yaml runs every backend in one job on the default Julia" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        ad_path = _dest(dir, ".github/workflows/ad.yaml")
        scaffold(dir; ad = true)
        ad = read(ad_path, String)
        jobs = split(ad, "\njobs:\n")[2]
        # One job, with the Enzyme reverse backends beside the others and no
        # Julia version of its own.
        @test occursin("\"tag\":\"enzyme_reverse\"", jobs)
        @test occursin("\"tag\":\"enzyme_forward\"", jobs)
        @test !occursin("ad-enzyme-reverse:", jobs)
        @test !occursin("julia-version", jobs)
        @test count("    uses:", jobs) == 1
        # A resync changes nothing, and a package-owned input stays.
        update(dir)
        @test read(ad_path, String) == ad
        update(dir; ad_timeout = 90)
        @test occursin("timeout_minutes: 90", read(ad_path, String))
        # An `ad.yaml` written when Enzyme reverse had a job of its own is
        # rendered back to the single job.
        old = ad * "\n  ad-enzyme-reverse:\n" *
            "    uses: EpiAware/.github/.github/workflows/ad.yml@abc\n" *
            "    with:\n      julia-version: '1.12'\n"
        write(ad_path, old)
        update(dir; ad_timeout = 90)
        @test !occursin("ad-enzyme-reverse:", read(ad_path, String))
        @test !occursin("julia-version", read(ad_path, String))
    end
end

@testitem "workflow templates: test_os sets the Test operating systems" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: scaffold_inputs
    using EpiAwarePackageTools: update, _test_os_line
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)

    # Unset renders nothing, so the reusable's own default applies.
    @test _test_os_line("os", nothing) == ""
    @test _test_os_line("os", ["ubuntu-latest", "macOS-latest"]) ==
        "      os: '[\"ubuntu-latest\",\"macOS-latest\"]'\n"
    # A single string is one system.
    @test _test_os_line("os_pull_request", "ubuntu-latest") ==
        "      os_pull_request: '[\"ubuntu-latest\"]'\n"
    @test_throws ErrorException _test_os_line("os", String[])
    @test_throws ErrorException _test_os_line("os", [""])
    @test_throws ErrorException _test_os_line("os", ["a", "a"])
    @test_throws ErrorException _test_os_line("os", ["ubuntu'"])

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        path = _dest(dir, ".github/workflows/test.yaml")
        scaffold(dir)
        # Omitting both keywords renders neither input on the `test` job.
        main(text) = first(split(text, "\n  minimum:\n"))
        @test !occursin(r"^\s*os(_pull_request)?:"m, main(read(path, String)))
        scaffold(
            dir; force = true, test_timeout = 75,
            test_os = ["ubuntu-latest", "windows-latest", "macOS-latest"],
            test_os_pull_request = "ubuntu-latest"
        )
        t = read(path, String)
        @test occursin(
            "      os: '[\"ubuntu-latest\",\"windows-latest\"," *
                "\"macOS-latest\"]'\n" *
                "      os_pull_request: '[\"ubuntu-latest\"]'\n" *
                "      timeout_minutes: 75\n    secrets:", t
        )
        # A bare resync keeps them, unchanged.
        update(dir)
        @test read(path, String) == t
        # Re-passing one replaces it and keeps the other.
        update(dir; test_os_pull_request = ["ubuntu-latest", "windows-latest"])
        t2 = read(path, String)
        @test occursin(
            "os_pull_request: '[\"ubuntu-latest\",\"windows-latest\"]'", t2
        )
        @test count("os_pull_request:", main(t2)) == 1
        @test occursin("\"macOS-latest\"]'", t2)
        # The floor job stays on Linux, with the same time limit.
        floor_job = split(t2, "\n  minimum:\n")[2]
        @test occursin("os: '[\"ubuntu-latest\"]'", floor_job)
        @test occursin("os_pull_request: ''", floor_job)
        @test occursin("timeout_minutes: 75", floor_job)
        @test_throws ErrorException scaffold_inputs(dir; test_os = String[])
        @test_throws ErrorException scaffold_inputs(
            dir; test_os_pull_request = ["ubuntu latest"]
        )
    end
end

@testitem "benchmark_regression_threshold gates the PR benchmark check" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update

    function fake_pkg(dir)
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        return dir
    end
    rd(dir) = read(
        joinpath(dir, ".github", "workflows", "benchmark.yaml"),
        String
    )
    line = "  BENCHMARK_REGRESSION_THRESHOLD: '1.2'"

    @testset "off by default" begin
        mktempdir() do dir
            scaffold(fake_pkg(dir); benchmarks = true)
            pr = rd(dir)
            @test !occursin("  BENCHMARK_REGRESSION_THRESHOLD:", pr)
            # The gate step is rendered but skipped without the env value.
            @test occursin("name: Regression gate", pr)
            @test occursin("regressions.txt", pr)
            @test occursin(
                "BENCHMARK_REGRESSION_THRESHOLD", read(
                    joinpath(dir, "benchmark", "compare.jl"), String
                )
            )
        end
    end

    for layout in ("interleaved", "separate")
        @testset "rendered and recovered ($layout)" begin
            mktempdir() do dir
                scaffold(
                    fake_pkg(dir); benchmarks = true, benchmark_layout = layout,
                    benchmark_regression_threshold = 1.2
                )
                pr = rd(dir)
                @test occursin(line, pr)
                @test occursin("name: Regression gate", pr)
                # The gate step comes after the comment is posted.
                @test findfirst("Regression gate", pr).start >
                    findfirst("Post comparison comment", pr).start
                before = pr
                update(dir)
                @test rd(dir) == before
                update(dir; benchmark_regression_threshold = 1.5)
                @test occursin("BENCHMARK_REGRESSION_THRESHOLD: '1.5'", rd(dir))
            end
        end
    end

    @testset "a ratio of 1 or below is rejected" begin
        mktempdir() do dir
            fake_pkg(dir)
            for bad in (1, 1.0, 0.8, -2, Inf)
                @test_throws Exception scaffold(
                    dir; benchmarks = true, benchmark_regression_threshold = bad
                )
            end
        end
    end
end

# The issue forms, pull request template and authorship-labelling workflow:
# rendered, parameterised, gated by `authorship_labels`, and recovered by a
# bare `update` so the choice survives a sync.
@testitem "authorship labels: templates and workflow" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update

    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)
    rd(dir, rel) = read(_dest(dir, rel), String)
    function fake_pkg(dir; name = "FakePkg")
        write(
            joinpath(dir, "Project.toml"),
            "name = \"$name\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        return dir
    end

    const FORMS = [
        ".github/ISSUE_TEMPLATE/bug_report.yml",
        ".github/ISSUE_TEMPLATE/feature_request.yml",
        ".github/ISSUE_TEMPLATE/scientific_improvement.yml",
    ]
    const SEEDS = vcat(
        FORMS, [
            ".github/ISSUE_TEMPLATE/config.yml",
            ".github/pull_request_template.md",
        ]
    )
    const WF = ".github/workflows/authorship-labels.yaml"
    const ALL = vcat(SEEDS, [WF])
    const HOW = "How was this issue written?"
    const HUMAN = "By me, without AI tools"
    const AI = "By me, with AI support (I have read and understood it)"
    const DETAIL = "AI-supported detail (tools and models used, logs, analysis)"

    # A `{{PLACEHOLDER}}` left unfilled, ignoring GitHub's `${{ }}`.
    unfilled(txt) = occursin(r"(?<!\$)\{\{", txt)

    @testset "scaffold writes the forms, PR template and workflow" begin
        mktempdir() do dir
            scaffold(fake_pkg(dir); org = "SomeOrg")
            for f in ALL
                @test isfile(_dest(dir, f))
                @test !unfilled(rd(dir, f))
            end
            for f in FORMS
                txt = rd(dir, f)
                @test occursin(HOW, txt)
                @test occursin(HUMAN, txt)
                @test occursin(AI, txt)
                @test occursin(DETAIL, txt)
                @test occursin("type: dropdown", txt)
                @test occursin("required: true", txt)
                @test occursin("dropdown", lowercase(txt))
            end
            @test occursin(r"labels:\s*\[\s*\"?bug\"?\s*\]", rd(dir, FORMS[1]))
            @test occursin(
                r"labels:\s*\[\s*\"?enhancement\"?\s*\]", rd(dir, FORMS[2])
            )
            @test occursin(
                r"labels:\s*\[\s*\"?enhancement\"?\s*\]", rd(dir, FORMS[3])
            )
            cfg = rd(dir, ".github/ISSUE_TEMPLATE/config.yml")
            @test occursin("blank_issues_enabled: false", cfg)
            @test occursin(
                "https://github.com/SomeOrg/FakePkg.jl/security", cfg
            )
            @test occursin("discourse.julialang.org", cfg)
            @test !occursin("EpiAware", cfg)
            pr = rd(dir, ".github/pull_request_template.md")
            @test occursin("Closes #", pr)
            @test occursin("- [ ] No AI tools were used", pr)
            @test occursin(
                "- [ ] AI tools were used (name the tools and models " *
                    "below, and what they did)", pr
            )
            @test occursin(
                "<details><summary>AI-supported detail</summary>", pr
            )
            # No Development docs section and no CONTRIBUTING file: the
            # README's managed Contributing section.
            @test occursin(
                "https://github.com/SomeOrg/FakePkg.jl#contributing", pr
            )
        end
    end

    @testset "contributing link follows the docs and the repo" begin
        mktempdir() do dir
            fake_pkg(dir)
            write(joinpath(dir, "CONTRIBUTING.md"), "# Contributing\n")
            scaffold(dir)
            @test occursin(
                "https://github.com/EpiAware/FakePkg.jl/blob/main/" *
                    "CONTRIBUTING.md",
                rd(dir, ".github/pull_request_template.md")
            )
        end
        mktempdir() do dir
            fake_pkg(dir)
            mkpath(joinpath(dir, "docs"))
            write(
                joinpath(dir, "docs", "docs_config.jl"),
                "const DEVELOPMENT_EXTEND_PAGE = " *
                    "\"Extending\" => \"developer/extending.md\"\n"
            )
            scaffold(dir)
            pr = rd(dir, ".github/pull_request_template.md")
            @test occursin(
                "https://epiaware.org/FakePkg.jl/dev/developer/" *
                    "contributing", pr
            )
        end
    end

    @testset "the workflow is minimal and never runs PR code" begin
        mktempdir() do dir
            scaffold(fake_pkg(dir))
            wf = rd(dir, WF)
            @test occursin("MANAGED by EpiAwarePackageTools.scaffold", wf)
            @test occursin(r"(?m)^  issues:\n    types: \[opened, edited\]", wf)
            @test occursin(
                r"(?m)^  pull_request_target:\n    types: \[opened, edited\]",
                wf
            )
            @test !occursin(r"(?m)^  pull_request:", wf)
            m = match(r"(?m)^permissions:\n((?:  .*\n)+)", wf)
            @test m !== nothing
            perms = sort(strip.(split(strip(m.captures[1]), '\n')))
            @test perms == ["issues: write", "pull-requests: write"]
            # Only the top-level block: no job widens it.
            @test length(collect(eachmatch(r"permissions:", wf))) == 1
            @test !occursin("actions/checkout", wf)
            @test !occursin("head.sha", wf)
            @test !occursin("head.ref", wf)
            @test occursin(r"actions/github-script@[0-9a-f]{40}\b", wf)
            for l in ("bot", "ai-supported", "human")
                @test occursin("'$l'", wf)
            end
            @test occursin(AI, wf)
        end
    end

    @testset "authorship_labels = false writes none of it" begin
        mktempdir() do dir
            scaffold(fake_pkg(dir); authorship_labels = false)
            for f in ALL
                @test !isfile(_dest(dir, f))
            end
            sync = rd(dir, ".github/workflows/template-sync.yaml")
            @test occursin("# authorship_labels: false", sync)
            # A bare update recovers the opt-out.
            update(dir)
            update(dir)
            for f in ALL
                @test !isfile(_dest(dir, f))
            end
        end
    end

    @testset "turning it off removes the workflow and unedited seeds" begin
        mktempdir() do dir
            scaffold(fake_pkg(dir))
            @test occursin(
                "# authorship_labels: true",
                rd(dir, ".github/workflows/template-sync.yaml")
            )
            edited = _dest(dir, FORMS[1])
            write(edited, read(edited, String) * "# our own field\n")
            res = update(dir; authorship_labels = false)
            @test !isfile(_dest(dir, WF))
            @test _dest(dir, WF) in res.removed
            @test isfile(edited)
            for f in SEEDS[2:end]
                @test !isfile(_dest(dir, f))
            end
            update(dir)
            @test !isfile(_dest(dir, WF))
        end
    end

    @testset "seeds are package-owned; the workflow is managed" begin
        mktempdir() do dir
            scaffold(fake_pkg(dir))
            bug = _dest(dir, FORMS[1])
            write(bug, "name: Our bug form\n")
            rm(_dest(dir, FORMS[2]))
            wf = _dest(dir, WF)
            before = read(wf, String)
            write(wf, "drifted\n")
            update(dir)
            @test read(bug, String) == "name: Our bug form\n"
            # A form the package deleted stays deleted.
            @test !isfile(_dest(dir, FORMS[2]))
            @test read(wf, String) == before
            # Idempotent.
            snap = Dict(f => rd(dir, f) for f in ALL if isfile(_dest(dir, f)))
            update(dir)
            for (f, txt) in snap
                @test rd(dir, f) == txt
            end
        end
    end

    @testset "an adopter predating the feature gets it on update" begin
        mktempdir() do dir
            scaffold(fake_pkg(dir))
            rm(joinpath(dir, ".github", "ISSUE_TEMPLATE"); recursive = true)
            rm(_dest(dir, ".github/pull_request_template.md"))
            rm(_dest(dir, WF))
            sync = _dest(dir, ".github/workflows/template-sync.yaml")
            write(
                sync,
                replace(
                    read(sync, String),
                    r"(?m)^# authorship_labels: \w+\n" => ""
                )
            )
            update(dir)
            for f in ALL
                @test isfile(_dest(dir, f))
            end
        end
    end

    @testset "a repo with its own issue templates keeps them alone" begin
        mktempdir() do dir
            fake_pkg(dir)
            own = mkpath(joinpath(dir, ".github", "ISSUE_TEMPLATE"))
            write(joinpath(own, "bug.md"), "---\nname: Bug\n---\n")
            own_pr = mkpath(joinpath(dir, ".github", "PULL_REQUEST_TEMPLATE"))
            write(joinpath(own_pr, "change.md"), "Ours\n")
            scaffold(dir)
            update(dir)
            for f in SEEDS
                @test !isfile(_dest(dir, f))
            end
            @test read(joinpath(own, "bug.md"), String) ==
                "---\nname: Bug\n---\n"
            @test isfile(_dest(dir, WF))
        end
    end

    @testset "rendered YAML parses" begin
        py = Sys.which("python3")
        ok = py !== nothing &&
            success(pipeline(`$py -c "import yaml"`; stderr = devnull))
        if !ok
            @warn "python3 with PyYAML not found; skipping the YAML parse check"
            @test_skip false
        else
            mktempdir() do dir
                scaffold(fake_pkg(dir))
                files = [
                    _dest(dir, f) for f in ALL if endswith(f, ".yml") ||
                        endswith(f, ".yaml")
                ]
                load_yaml = "import sys, yaml; " *
                    "[yaml.safe_load(open(f)) for f in sys.argv[1:]]"
                @test success(
                    `$py -c $load_yaml $files`
                )
            end
        end
    end

    @testset "the labelling rules (node)" begin
        node = Sys.which("node")
        if node === nothing
            @warn "node not found; skipping the authorship labelling test"
            @test_skip false
        else
            harness = joinpath(@__DIR__, "authorship_labels_behaviour.mjs")
            root = pkgdir(EpiAwarePackageTools)
            for path in (
                    joinpath(root, "templates", split(WF, '/')...),
                    joinpath(root, split(WF, '/')...),
                )
                @test success(
                    pipeline(
                        `$node $harness $path`;
                        stdout = stdout, stderr = stderr
                    )
                )
            end
        end
    end
end

@testitem "update keeps a committed unregistered_sources value" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        sync = joinpath(dir, ".github", "workflows", "template-sync.yaml")
        scaffold(dir; unregistered_sources = true)
        @test occursin("unregistered_sources: 'true'", read(sync, String))
        # A bare resync keeps `true`, and an explicit `false` still wins.
        update(dir)
        @test occursin("unregistered_sources: 'true'", read(sync, String))
        update(dir; unregistered_sources = false)
        @test occursin("unregistered_sources: 'false'", read(sync, String))
        update(dir)
        @test occursin("unregistered_sources: 'false'", read(sync, String))
    end
end

@testitem "the generated package skeleton passes Runic" begin
    using Test
    using EpiAwarePackageTools

    mktempdir() do dir
        pkg = joinpath(dir, "Foo")
        scaffold_generate(pkg, "Foo"; authors = ["Ada Lovelace"])
        text = read(joinpath(pkg, "src", "Foo.jl"), String)
        @test occursin(
            "using DocStringExtensions: @template, DOCSTRING, EXPORTS, " *
                "IMPORTS,\n    TYPEDEF",
            text
        )
    end
end

@testitem "the push workflows run on main and dev" begin
    using Test
    using EpiAwarePackageTools

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        wf = joinpath(dir, ".github", "workflows")
        scaffold(dir)
        for n in ("pre-commit", "registrability")
            @test occursin(
                "  push:\n    branches: [main, dev]\n",
                read(joinpath(wf, n * ".yaml"), String)
            )
        end
        # Test, AD and docs test `dev` through the pull request to `main`.
        for n in ("test", "ad", "document")
            @test occursin(
                "  push:\n    branches: [main]\n",
                read(joinpath(wf, n * ".yaml"), String)
            )
        end
        # The version workflows stay on `main`.
        @test occursin(
            "branches: [main]",
            read(joinpath(wf, "auto-version-increment.yaml"), String)
        )
    end
end

@testitem "update adds FiniteDifferences to an existing test/ad env" begin
    using Test
    using Pkg
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = true)
        env = joinpath(dir, "test", "ad", "Project.toml")
        # A fresh scaffold seeds it.
        @test occursin("FiniteDifferences = \"26cc04aa", read(env, String))
        @test occursin("FiniteDifferences = \"0.12\"", read(env, String))
        # An environment seeded before the reference check gains it, once.
        text = read(env, String)
        old = replace(
            text,
            r"FiniteDifferences = \"26cc04aa[^\n]*\n" => "",
            "FiniteDifferences = \"0.12\"\n" => ""
        )
        write(env, old)
        @test !occursin("FiniteDifferences", read(env, String))
        update(dir)
        synced = read(env, String)
        @test count("FiniteDifferences = \"26cc04aa", synced) == 1
        @test count("FiniteDifferences = \"0.12\"", synced) == 1
        update(dir)
        @test read(env, String) == synced
        # A CRLF file with a commented header and no `[compat]` is read and
        # written back valid.
        crlf = "[deps] # tools\r\n" *
            "Test = \"8dfed614-e22c-5e08-85e1-65c5234f0b40\"\r\n"
        write(env, crlf)
        @test EpiAwarePackageTools._ensure_ad_env_deps!(dir) ==
            ["test/ad/Project.toml"]
        parsed = Pkg.TOML.parsefile(env)
        @test haskey(parsed["deps"], "FiniteDifferences")
        @test parsed["compat"]["FiniteDifferences"] == "0.12"
        # A name only in `[weakdeps]` still gets a `[deps]` entry.
        write(
            env,
            "[deps]\nTest = \"8dfed614-e22c-5e08-85e1-65c5234f0b40\"\n\n" *
                "[weakdeps]\n" *
                "FiniteDifferences = \"26cc04aa-876d-5657-8c51-4c34ba976000\"\n"
        )
        @test EpiAwarePackageTools._ensure_ad_env_deps!(dir) ==
            ["test/ad/Project.toml"]
    end
end

@testitem "workflow Julia versions follow the package's julia compat" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update

    proj(julia) = "name = \"Wombat\"\n" *
        "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
        "authors = [\"Ada Lovelace\"]\n\n[compat]\njulia = \"$julia\"\n"

    mktempdir() do dir
        write(joinpath(dir, "Project.toml"), proj("1.13"))
        wf = joinpath(dir, ".github", "workflows", "test.yaml")
        scaffold(dir)
        # A workflow that types an older floor loses it on the next sync, the
        # package's own entries (no `pre` here) staying, `lts` dropped.
        text = read(wf, String)
        text = replace(
            text, "julia_versions: '[\"1\", \"pre\"]'" =>
                "julia_versions: '[\"1.12\", \"1\", \"lts\"]'"
        )
        text = replace(text, "julia_version: '1'" => "julia_version: '1.12'")
        write(wf, text)
        update(dir)
        synced = read(wf, String)
        @test occursin("julia_versions: '[\"1\"]'", synced)
        @test occursin("julia_versions: '[\"min\"]'", synced)
        @test occursin("julia_version: '1.13'", synced)
        update(dir)
        @test read(wf, String) == synced
    end

    # A list that needs no change stays as written, whatever its spacing, and
    # an emptied list falls back to the current release.
    mktempdir() do dir
        write(joinpath(dir, "Project.toml"), proj("1.13"))
        wf = joinpath(dir, ".github", "workflows", "test.yaml")
        scaffold(dir)
        seeded = read(wf, String)
        function with_versions(v)
            return replace(
                seeded, "julia_versions: '[\"1\", \"pre\"]'" =>
                    "julia_versions: '$v'"
            )
        end
        write(wf, with_versions("[1.12, \"1\"]"))
        update(dir)
        @test occursin("julia_versions: '[\"1\"]'", read(wf, String))
        write(wf, with_versions("[\"1.14\",\"1\"]"))
        update(dir)
        @test occursin("julia_versions: '[\"1.14\",\"1\"]'", read(wf, String))
        write(wf, with_versions("[\"lts\"]"))
        update(dir)
        @test occursin("julia_versions: '[\"1\"]'", read(wf, String))
    end

    # A package still at the ecosystem floor is left alone.
    mktempdir() do dir
        write(joinpath(dir, "Project.toml"), proj("1.12"))
        wf = joinpath(dir, ".github", "workflows", "test.yaml")
        scaffold(dir)
        @test occursin(
            "julia_versions: '[\"1\", \"pre\"]'", read(wf, String)
        )
        before = read(wf, String)
        update(dir)
        @test read(wf, String) == before
    end
end

@testitem "an unreleased kit is pinned by git in managed environments" begin
    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)
    function _fake_pkg(dir; name = "FakePkg")
        write(
            joinpath(dir, "Project.toml"),
            "name = \"$name\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        return dir
    end
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _kit_spec
    using EpiAwarePackageTools: _ensure_kit_sources!, _with_kit_pin, _kit_pin
    using EpiAwarePackageTools: KIT_URL, KIT_UUID, KIT_NAME, _kit_registered
    using Pkg

    rev = "0123456789abcdef0123456789abcdef01234567"
    pin = (; url = KIT_URL, rev = rev)

    @testset "the workflow spec selects a release or a commit" begin
        @test occursin("version = \"", _kit_spec(nothing))
        @test _kit_spec(pin) == "url = \"$KIT_URL\", rev = \"$rev\""
    end

    @testset "only environments that depend on the kit are pinned" begin
        mktempdir() do dir
            mkpath(joinpath(dir, "test", "jet"))
            mkpath(joinpath(dir, "docs"))
            write(
                joinpath(dir, "test", "jet", "Project.toml"),
                "[deps]\nEpiAwarePackageTools = \"$KIT_UUID\"\n"
            )
            write(joinpath(dir, "docs", "Project.toml"), "[deps]\nA = \"1\"\n")
            @test _ensure_kit_sources!(dir, nothing) == String[]
            @test _ensure_kit_sources!(dir, pin) == ["test/jet/Project.toml"]
            @test _ensure_kit_sources!(dir, pin) == String[]
            jet_toml = joinpath(dir, "test", "jet", "Project.toml")
            jet = Pkg.TOML.parsefile(jet_toml)
            @test jet["sources"]["EpiAwarePackageTools"]["rev"] == rev
            docs = Pkg.TOML.parsefile(joinpath(dir, "docs", "Project.toml"))
            @test !haskey(docs, "sources")
        end
    end

    @testset "the kit's own environments keep their path source" begin
        mktempdir() do dir
            mkpath(joinpath(dir, "test", "jet"))
            write(joinpath(dir, "Project.toml"), "name = \"$KIT_NAME\"\n")
            jet = joinpath(dir, "test", "jet", "Project.toml")
            text = "[deps]\nEpiAwarePackageTools = \"$KIT_UUID\"\n\n" *
                "[sources]\nEpiAwarePackageTools = {path = \"../..\"}\n"
            write(jet, text)
            @test _ensure_kit_sources!(dir, pin) == String[]
            @test read(jet, String) == text
        end
    end

    @testset "update pins the kit and workflows only while it is unreleased" begin
        mktempdir() do dir
            _fake_pkg(dir; name = "Wombat")
            _with_kit_pin(pin) do
                scaffold(dir; ad = true, benchmarks = true)
                for rel in ("test/jet", "test/ad", "docs", "benchmark")
                    path = joinpath(dir, rel, "Project.toml")
                    toml = Pkg.TOML.parsefile(path)
                    @test toml["sources"]["EpiAwarePackageTools"]["rev"] == rev
                end
                bench_yaml = _dest(dir, ".github/workflows/benchmark.yaml")
                bench = read(bench_yaml, String)
                @test occursin("rev = \"$rev\"", bench)
                @test !occursin("{{KIT_SPEC}}", bench)
            end
        end
        mktempdir() do dir
            _fake_pkg(dir; name = "Wombat")
            _with_kit_pin(nothing) do
                scaffold(dir; ad = true, benchmarks = true)
                jet_toml = joinpath(dir, "test", "jet", "Project.toml")
                jet = Pkg.TOML.parsefile(jet_toml)
                sources = get(jet, "sources", Dict())
                @test !haskey(sources, "EpiAwarePackageTools")
                bench_yaml = _dest(dir, ".github/workflows/benchmark.yaml")
                bench = read(bench_yaml, String)
                @test occursin("version = \"", bench)
            end
        end
    end

    @testset "a manifest holding another kit rev is named" begin
        using EpiAwarePackageTools: _stale_kit_manifests, update
        manifest(held) = """
        [[deps.EpiAwarePackageTools]]
        repo-rev = "$held"
        repo-url = "$KIT_URL"
        uuid = "$KIT_UUID"
        """
        old = "f"^40
        mktempdir() do dir
            _fake_pkg(dir; name = "Wombat")
            _with_kit_pin(pin) do
                scaffold(dir; ad = true)
                write(joinpath(dir, "Manifest.toml"), manifest(old))
                write(joinpath(dir, "docs", "Manifest.toml"), manifest(rev))
                jet = joinpath(dir, "test", "jet", "Manifest-v1.12.toml")
                write(jet, manifest(old))
                stale = filter(
                    contains("instantiate again"), update(dir).warnings
                )
                @test length(stale) == 2
                @test startswith(stale[1], "Manifest.toml holds")
                @test startswith(stale[2], "test/jet/Manifest-v1.12.toml")
                @test all(contains(old), stale)
            end
            # A release is wanted, so any git rev is stale.
            @test length(_stale_kit_manifests(dir, nothing)) == 3
        end
    end

    @testset "a kit added by URL is pinned from Pkg's record of it" begin
        using EpiAwarePackageTools: _installed_pin
        info = (; git_revision = rev, git_source = KIT_URL)
        @test _installed_pin(info) == (; url = KIT_URL, rev = rev)
        @test _installed_pin(nothing) === nothing
        # A branch name resolves to its commit, since a branch moves.
        mktempdir() do repo
            git = `git -C $repo -c user.name=t -c user.email=t@example.com`
            run(pipeline(`git init -q -b main $repo`; stdout = devnull))
            run(pipeline(`$git commit -q --allow-empty -m x`; stdout = devnull))
            sha = readchomp(`git -C $repo rev-parse HEAD`)
            branch = (; git_revision = "main", git_source = repo)
            @test _installed_pin(branch) == (; url = repo, rev = sha)
            tip = (; git_revision = sha, git_source = repo)
            @test _installed_pin(tip).rev == sha
            gone = (; git_revision = "no-such-branch", git_source = repo)
            @test _installed_pin(gone).rev == "no-such-branch"
        end
        no_rev = (; git_revision = nothing, git_source = KIT_URL)
        @test _installed_pin(no_rev) === nothing
        no_url = (; git_revision = rev, git_source = nothing)
        @test _installed_pin(no_url) === nothing
    end

    @testset "a registry lookup answers true or false without throwing" begin
        @test _kit_registered() isa Bool
        @test (_kit_pin() === nothing) || haskey(_kit_pin(), :rev)
    end

    @testset "the pragma comment on a source pin is explained" begin
        mktempdir() do dir
            write(
                joinpath(dir, "Project.toml"),
                "name = \"Wombat\"\n[sources]\n" *
                    "X = {url = \"u\", rev = \"" * "a"^40 * "\"}  " *
                    "# pragma: allowlist secret\n"
            )
            gap = EpiAwarePackageTools._project_toml_comment_gap(dir)
            @test occursin("comment on line 3", gap)
            @test occursin("not needed", gap)
            write(joinpath(dir, "Project.toml"), "name = \"W\" # note\n")
            gap = EpiAwarePackageTools._project_toml_comment_gap(dir)
            @test !occursin("not needed", gap)
        end
    end
end

@testitem "the managed README sections put one sentence on each line" begin
    using EpiAwarePackageTools: _render_standard_sections
    for branding in (false, true)
        text = _render_standard_sections(
            "Wombat", "Org/Wombat.jl"; doi = "10.5281/zenodo.1",
            org_branding = branding
        )
        for line in split(text, '\n')
            @test !occursin(r"[a-z)`\]][.!?] [A-Z\[`]", line)
        end
    end
end

@testitem "the AD extensions load item carries the :ad tag" begin
    using Test
    using EpiAwarePackageTools

    # Without `:ad` the main test runner picks the item up in the test
    # environment, which has none of the AD backends, and it errors.
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = true)
        setup = read(joinpath(dir, "test", "ad", "setup.jl"), String)
        rx = r"@testitem \"AD extensions load\" tags = \[([^\]]*)\]"
        m = match(rx, setup)
        @test m !== nothing
        tags = strip.(split(m.captures[1], ','))
        @test ":ad" in tags
        @test ":ad_extensions" in tags
    end
end

@testitem "AD items with no backend tag run in the first backend's job" begin
    using Test
    using EpiAwarePackageTools

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = true)
        entry = read(joinpath(dir, "test", "ad", "runtests.jl"), String)
        rules = match(r"backend_tags = .*?\nwanted[^\n]*"s, entry).match

        # Which of the items a job given `args` runs.
        function ran(args)
            job = Module()
            Core.eval(job, :(selected = $(Symbol.(args))))
            include_string(job, rules)
            wanted = Base.invokelatest(getglobal, job, :wanted)
            items = (
                plain = [:ad],
                extensions = [:ad, :ad_extensions],
                mistagged = [:ad, :reversediff_tape],
                reverse = [:ad, :reversediff],
                enzyme = [:ad, :enzyme, :enzyme_reverse],
            )
            return [
                k for (k, tags) in pairs(items)
                    if Base.invokelatest(wanted, (; tags))
            ]
        end

        @test ran(["forwarddiff"]) == [:plain, :extensions, :mistagged]
        @test ran(["reversediff"]) == [:reverse]
        @test ran(["enzyme_reverse"]) == [:enzyme]
        @test length(ran(String[])) == 5
    end
end

@testitem "a scaffolded package has no unfilled template placeholder" begin
    using Test
    using EpiAwarePackageTools

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = true, benchmarks = true)
        # The pre-commit config names the placeholder it scans for.
        skip = joinpath(dir, ".pre-commit-config.yaml")
        unfilled = String[]
        for (root, _, files) in walkdir(dir), name in files
            file = joinpath(root, name)
            file == skip && continue
            occursin(joinpath(dir, ".git") * "/", file) && continue
            text = try
                read(file, String)
            catch
                continue
            end
            occursin(r"\{\{[A-Z][A-Z0-9_]*\}\}", text) &&
                push!(unfilled, relpath(file, dir))
        end
        @test isempty(unfilled)
    end
end

@testitem "drafts skip heavy CI and benchmarks run only on a label" begin
    using Test
    using EpiAwarePackageTools

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = true, benchmarks = true)
        wf(name) = read(joinpath(dir, ".github", "workflows", name), String)
        # A pull request that leaves draft runs, so the types name it.
        for name in ("test.yaml", "ad.yaml", "document.yaml")
            @test occursin(
                "types: [opened, synchronize, reopened, ready_for_review]",
                wf(name)
            )
        end
        for name in ("benchmark.yaml",)
            text = wf(name)
            @test occursin(
                "types: [opened, synchronize, reopened, ready_for_review, " *
                    "labeled]", text
            )
            # Gated on the label and on not being a draft, and a label other
            # than the benchmark one neither runs nor cancels a run.
            @test occursin("'run-benchmarks'", text)
            @test occursin("github.event.pull_request.draft != true", text)
            @test occursin("github.event.action != 'labeled'", text)
            @test occursin(
                "github.event.label.name != 'run-benchmarks' && " *
                    "github.run_id || github.ref",
                text
            )
            @test occursin("ensure-label:", text)
        end
    end
end

@testitem "extension pages take their scope from the module docstring" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _extension_scope

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\nversion = \"0.1.0\"\n\n" *
                "[weakdeps]\n" *
                "Plots = \"91a5bcdd-55d7-5caf-9e0b-520d859cae80\"\n" *
                "Tables = \"bd369af6-aec1-5ad0-b16a-f7cc5008161c\"\n\n" *
                "[extensions]\n" *
                "WombatPlotsExt = \"Plots\"\n" *
                "WombatTablesExt = \"Tables\"\n"
        )
        mkpath(joinpath(dir, "ext", "WombatTablesExt"))
        write(
            joinpath(dir, "ext", "WombatPlotsExt.jl"),
            "\"\"\"\n    WombatPlotsExt\n\nPlot recipes for a wombat. " *
                "They draw the burrow.\n\n# Details\n\nmore\n\"\"\"\n" *
                "module WombatPlotsExt\nend\n"
        )
        write(
            joinpath(dir, "ext", "WombatTablesExt", "WombatTablesExt.jl"),
            "module WombatTablesExt\nend\n"
        )
        @test _extension_scope(dir, "WombatPlotsExt") ==
            "Plot recipes for a wombat.\nThey draw the burrow."
        @test _extension_scope(dir, "WombatTablesExt") == ""
        @test _extension_scope(dir, "WombatMissingExt") == ""

        scaffold(dir)
        pages = joinpath(dir, "docs", "src", "extensions")
        plots = read(joinpath(pages, "plots.md"), String)
        @test occursin("## Scope\n\nPlot recipes for a wombat.\nThey", plots)
        tables = read(joinpath(pages, "tables.md"), String)
        # No docstring: no placeholder section to fill by hand.
        @test !occursin("## Scope", tables)
        @test !occursin("Describe what", tables)
        @test occursin("## Public API", tables)
    end
end

@testitem "managed Julia files stay within 80 columns for a long package name" begin
    using Test
    using EpiAwarePackageTools

    # A package name is substituted into the templates, so a long one must not
    # push a managed line over the width the source-style check enforces.
    name = "ReparameterisedDistributionsWithAVeryLongName"
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"$name\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = true, benchmarks = true)
        hits = EpiAwarePackageTools._source_style_hits(
            dir; dirs = ("src", "ext", "test", "benchmark"),
            max_width = 80, ignore = String[]
        )
        @test isempty(hits)
    end
end

@testitem "docs, benchmark and AD runners check source pins after instantiate" begin
    using Test
    using EpiAwarePackageTools

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = true, benchmarks = true)
        read_file(rel) = read(joinpath(dir, split(rel, '/')...), String)
        # Each runs the check for its own environment, once that environment
        # is instantiated, so its manifest can be read.
        make = read_file("docs/make.jl")
        @test occursin(
            "test_source_pins(dirname(@__DIR__); envs = (\"docs\",))", make
        )
        @test findfirst("Pkg.instantiate()", make) !== nothing
        @test first(findfirst("Pkg.instantiate()", make)) <
            first(findfirst("test_source_pins", make))
        bench = read_file("benchmark/run.jl")
        @test occursin("envs = (\"benchmark\",)", bench)
        ad = read_file("test/ad/runtests.jl")
        @test occursin("envs = (\"test/ad\",)", ad)
    end
end

@testitem "the benchmark page reads an optional benchmark_scenario_names" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = true)
        page = read(
            joinpath(dir, "docs", "src", "benchmarks", "ad-comparison.jl"),
            String
        )
        # The page keeps the scenarios the accessor names, when it exists.
        @test occursin("isdefined(ADFixtures, :benchmark_scenario_names)", page)
        @test occursin("filter(s -> s.name in keep_names, scenario_list)", page)
        # A selection is reported on the page, with a link to the registry.
        @test occursin("if length(scenario_list) < n_registry", page)
        @test occursin("/tree/main/test/ADFixtures)", page)
        @test !occursin("{{REPO}}", page)
        @test occursin("[selection_note, status_note]", page)
        # The seed leaves the accessor undefined, so the full registry runs.
        fixtures = read(
            joinpath(dir, "test", "ADFixtures", "src", "ADFixtures.jl"), String
        )
        @test !occursin(
            "benchmark_scenario_names()", replace(
                fixtures, r"(?m)^#.*$" => ""
            )
        )
        # A resync leaves the page as the template renders it.
        update(dir)
        @test read(
            joinpath(dir, "docs", "src", "benchmarks", "ad-comparison.jl"),
            String
        ) == page
    end
end

@testitem "update mirrors root git pins into every environment that loads the package" begin
    using Test
    using Pkg
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update

    sibling = "22222222-2222-2222-2222-222222222222"
    pin = "Sibling = {url = \"https://example.org/Sibling.jl\", rev = \"abc123\"}"
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = true, benchmarks = true)
        root = joinpath(dir, "Project.toml")
        write(
            root,
            read(root, String) * string(
                "\n[deps]\nSibling = \"", sibling, "\"\n",
                "\n[sources]\n", pin, "\n",
                "\n[compat]\nSibling = \"0.3\"\n"
            )
        )
        parse_env(rel) = Pkg.TOML.parsefile(joinpath(dir, split(rel, '/')...))
        update(dir; ad = true, benchmarks = true)
        # Each environment that depends on the package pins what the package
        # pins, at the same rev, so the pin is no longer reached only through
        # the package.
        for rel in (
                "docs/Project.toml", "test/jet/Project.toml",
                "test/ad/Project.toml", "benchmark/Project.toml",
            )
            env = parse_env(rel)
            @test env["deps"]["Sibling"] == sibling
            @test env["sources"]["Sibling"] ==
                Dict("url" => "https://example.org/Sibling.jl", "rev" => "abc123")
            @test env["compat"]["Sibling"] == "0.3"
        end
        # The test environment is a workspace member and reads the root pin.
        @test !haskey(
            get(parse_env("test/Project.toml"), "sources", Dict()), "Sibling"
        )
        # A second sync changes nothing, including the managed jet environment.
        before = read(joinpath(dir, "test", "jet", "Project.toml"), String)
        res = update(dir; ad = true, benchmarks = true)
        @test read(joinpath(dir, "test", "jet", "Project.toml"), String) ==
            before
        @test !("docs/Project.toml" in res.updated)
    end
end

@testitem "a package can leave named extension triggers out of its docs" begin
    using Test
    using Pkg
    using EpiAwarePackageTools

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n" *
                "\n[weakdeps]\n" *
                "Plots = \"91a5bcdd-55d7-5caf-9e0b-520d859cae80\"\n" *
                "Tables = \"bd369af6-aec1-5ad0-b16a-f7cc5008161c\"\n" *
                "\n[extensions]\n" *
                "WombatPlotsExt = \"Plots\"\n" *
                "WombatTablesExt = \"Tables\"\n"
        )
        scaffold(dir)
        docs_toml = joinpath(dir, "docs", "Project.toml")
        # Start from a docs environment with neither trigger.
        triggers = r"(?m)^(Plots|Tables) = .*\n"
        write(docs_toml, replace(read(docs_toml, String), triggers => ""))
        cfg = joinpath(dir, "docs", "docs_config.jl")
        write(
            cfg,
            read(cfg, String) *
                "\nconst EXTENSION_TRIGGERS_NOT_IN_DOCS = [\"Plots\"]\n"
        )
        EpiAwarePackageTools.update(dir)
        docs = Pkg.TOML.parsefile(docs_toml)
        # The named trigger stays out and the other is added with its bound.
        @test !haskey(docs["deps"], "Plots")
        @test haskey(docs["deps"], "Tables")
    end
end

@testitem "local AD tasks run with code coverage on, with an opt-out" begin
    using Test
    using EpiAwarePackageTools

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = true)
        taskfile = read(joinpath(dir, "Taskfile.yml"), String)
        # Both local entry points pass the CI flag, and `COVERAGE` overrides it.
        flag = "--code-coverage={{.COVERAGE | default \"@.\"}} " *
            "test/ad/runtests.jl"
        @test count(flag, taskfile) == 2
        @test occursin("COVERAGE=none task test-ad", taskfile)
        # The one-off coverage task uses the same flag.
        @test occursin("--code-coverage=@. test/ad/runtests.jl", taskfile)
    end
end

@testitem "the AD comparison page measures each backend in its own process" begin
    using Test
    using EpiAwarePackageTools

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = true)
        page = read(
            joinpath(dir, "docs", "src", "benchmarks", "ad-comparison.jl"),
            String
        )
        # One fresh process per backend, so an abort in one cannot end the
        # build and its memory is returned between backends.
        @test occursin("const BACKEND_WORKER = raw\"\"\"", page)
        @test occursin("ignorestatus(cmd)", page)
        # Each scenario's objective is compiled by one gradient before any
        # timing, and that happens before the benchmark call.
        worker = match(r"const BACKEND_WORKER = raw\"\"\"(.*?)\"\"\""s, page)
        @test worker !== nothing
        body = worker.captures[1]
        call = "DIT.DI.gradient(s.f, entry.backend, s.x, s.contexts...)"
        warm = findfirst(call, body)
        bench = findfirst("DIT.benchmark_differentiation(", body)
        @test warm !== nothing
        @test bench !== nothing
        @test first(warm) < first(bench)
        # Collection is paused inside timed samples before anything is timed,
        # and the page says so.
        pause = findfirst("Chairmarks.DEFAULTS.gc = false", body)
        @test pause !== nothing
        @test first(pause) < first(bench)
        @test occursin("paused inside each timed sample", page)
        @test occursin("Bytes allocated are still reported.", page)
        @test occursin("Base.julia_cmd()", page)
        # Every backend is tried, then a backend that stopped fails the build,
        # so a real crash is never hidden.
        @test occursin("live_failures", page)
        @test occursin("stopped while being measured:", page)
        @test occursin("isempty(live_failures) || error(", page)
        # The page no longer benchmarks in its own process: the only call is
        # the worker's.
        outside = replace(page, body => "")
        @test !occursin("DIT.benchmark_differentiation(", outside)
    end
end

@testitem "a new push cancels older Test, AD and pre-commit runs on a PR or dev" begin
    using Test
    using EpiAwarePackageTools

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = true)
        # One group per workflow and ref for a pull request, and for
        # pre-commit on `dev` too, so a new push cancels the older run. Any
        # other run (`main`, a tag, a release, a merge queue) has a group of
        # its own and is never cancelled.
        for name in ("test.yaml", "ad.yaml", "pre-commit.yaml")
            wf = read(joinpath(dir, ".github", "workflows", name), String)
            @test occursin("group: \${{ github.workflow }}-\${{ ", wf)
            @test occursin("github.ref || github.run_id }}", wf)
            @test occursin("cancel-in-progress: true", wf)
        end
        # The docs workflow cancels only a superseded pull request build, so a
        # push to `main` is not cancelled by the next merge.
        docs = read(
            joinpath(dir, ".github", "workflows", "document.yaml"), String
        )
        @test occursin(
            "group: \${{ github.workflow }}-\${{ github.ref }}", docs
        )
        @test occursin(
            "cancel-in-progress: \${{ github.event_name == 'pull_request' }}",
            docs
        )
        @test !occursin("cancel-in-progress: true", docs)
    end
end

@testitem "the kit derives a dark logo and the README and docs use it" begin
    using Test
    using EpiAwarePackageTools

    light = """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">
      <path stroke="#71809a" fill="#8090A6"/>
      <path stroke="#94a3b8" fill="#123456"/>
    </svg>
    """
    function fresh(dir)
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir)
        assets = joinpath(dir, "docs", "src", "assets")
        write(joinpath(assets, "logo.svg"), light)
        return assets
    end
    mktempdir() do dir
        assets = fresh(dir)
        dark_path = joinpath(assets, "logo-dark.svg")
        EpiAwarePackageTools.update(dir)
        dark = read(dark_path, String)
        # The three shared greys swap, case-insensitively, and nothing else.
        @test startswith(dark, "<!-- GENERATED by EpiAwarePackageTools")
        @test occursin("stroke=\"#cbd5e1\" fill=\"#a8b3c4\"", dark)
        @test occursin("stroke=\"#7c8aa0\" fill=\"#123456\"", dark)
        @test !occursin("#71809a", dark)
        # The README title is a picture with a dark source, once.
        readme = joinpath(dir, "README.md")
        txt = read(readme, String)
        @test occursin("prefers-color-scheme: dark", txt)
        @test count("<img", txt) == 1
        EpiAwarePackageTools.update(dir)
        @test read(readme, String) == txt
        @test read(dark_path, String) == dark
        # The managed vitepress config picks the dark logo up too.
        cfg = read(
            joinpath(dir, "docs", "src", ".vitepress", "config.mts"), String
        )
        @test occursin("dark: '/logo-dark.svg'", cfg)
        # A change to the light logo reaches the file the kit wrote.
        write(
            joinpath(assets, "logo.svg"),
            replace(light, "#123456" => "#abcdef")
        )
        EpiAwarePackageTools.update(dir)
        @test occursin("#abcdef", read(dark_path, String))
        # Without the marker the file is the package's and is kept.
        own = "<svg><!-- my own --></svg>\n"
        write(dark_path, own)
        EpiAwarePackageTools.update(dir)
        @test read(dark_path, String) == own
    end
    # A hand-written picture in the README is the package's and is left alone.
    mktempdir() do dir
        fresh(dir)
        readme = joinpath(dir, "README.md")
        custom = replace(
            read(readme, String),
            r"<picture>.*</picture>" =>
                "<picture><img src=\"docs/src/assets/logo.svg\"></picture>"
        )
        write(readme, custom)
        EpiAwarePackageTools.update(dir)
        @test read(readme, String) == custom
    end
    # No light logo, no dark logo.
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir)
        assets = joinpath(dir, "docs", "src", "assets")
        rm(joinpath(assets, "logo.svg"))
        rm(joinpath(assets, "logo-dark.svg"))
        EpiAwarePackageTools.update(dir)
        @test !isfile(joinpath(assets, "logo-dark.svg"))
    end
end

@testitem "update moves a sub-environment pin to the root's re-pinned rev" begin
    using Test
    using Pkg
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update

    sibling = "22222222-2222-2222-2222-222222222222"
    other = "33333333-3333-3333-3333-333333333333"
    url = "https://example.org/Sibling.jl"
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = true, benchmarks = true)
        root = joinpath(dir, "Project.toml")
        base = read(root, String)
        function pin_root(rev)
            return write(
                root,
                base * string(
                    "\n[deps]\nSibling = \"", sibling, "\"\n",
                    "Other = \"", other, "\"\n",
                    "\n[sources]\n",
                    "Sibling = {url = \"", url, "\", rev = \"", rev, "\"}\n",
                    "Other = {url = \"https://example.org/Other.jl\", ",
                    "rev = \"root1\"}\n",
                    "\n[compat]\nSibling = \"0.3\"\n"
                )
            )
        end
        sources(rel) = get(
            Pkg.TOML.parsefile(joinpath(dir, split(rel, '/')...)),
            "sources", Dict()
        )
        envs = (
            "docs/Project.toml", "test/jet/Project.toml",
            "test/ad/Project.toml", "benchmark/Project.toml",
        )
        pin_root("old111")
        update(dir; ad = true, benchmarks = true)
        for rel in envs
            @test sources(rel)["Sibling"]["rev"] == "old111"
        end
        # Give one environment a fork and another a path of its own.
        fork = Dict("url" => "https://example.org/Fork.jl", "rev" => "fork1")
        edit(rel, name, spec) = begin
            file = joinpath(dir, split(rel, '/')...)
            proj = Pkg.TOML.parsefile(file)
            proj["sources"][name] = spec
            open(io -> Pkg.TOML.print(io, proj), file, "w")
        end
        edit("test/ad/Project.toml", "Sibling", fork)
        edit("benchmark/Project.toml", "Sibling", Dict("path" => "../Sib"))
        # Re-pin the root: entries with the root's url follow it.
        pin_root("new222")
        update(dir; ad = true, benchmarks = true)
        for rel in ("docs/Project.toml", "test/jet/Project.toml")
            @test sources(rel)["Sibling"] ==
                Dict("url" => url, "rev" => "new222")
            @test sources(rel)["Other"]["rev"] == "root1"
        end
        # A different url or a path belongs to the environment.
        @test sources("test/ad/Project.toml")["Sibling"] == fork
        @test sources("benchmark/Project.toml")["Sibling"] ==
            Dict("path" => "../Sib")
        # A second sync changes nothing.
        before = read(joinpath(dir, "docs", "Project.toml"), String)
        res = update(dir; ad = true, benchmarks = true)
        @test !("docs/Project.toml" in res.updated)
        @test read(joinpath(dir, "docs", "Project.toml"), String) == before
    end
end

@testitem "update mirrors root pins into test/ADFixtures" begin
    using Test
    using Pkg
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update

    sibling = "22222222-2222-2222-2222-222222222222"
    url = "https://example.org/Sibling.jl"
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = true)
        root = joinpath(dir, "Project.toml")
        base = read(root, String)
        function pin_root(rev)
            return write(
                root,
                base * string(
                    "\n[deps]\nSibling = \"", sibling, "\"\n",
                    "\n[sources]\n",
                    "Sibling = {url = \"", url, "\", rev = \"", rev, "\"}\n",
                    "\n[compat]\nSibling = \"0.3\"\n"
                )
            )
        end
        fixtures = joinpath(dir, "test", "ADFixtures", "Project.toml")
        pin_root("old111")
        update(dir; ad = true)
        env = Pkg.TOML.parsefile(fixtures)
        @test env["deps"]["Sibling"] == sibling
        @test env["sources"]["Sibling"] ==
            Dict("url" => url, "rev" => "old111")
        # The package's own path source is untouched.
        @test env["sources"]["Wombat"] == Dict("path" => "../..")
        # A re-pin at the root reaches it.
        pin_root("new222")
        update(dir; ad = true)
        env = Pkg.TOML.parsefile(fixtures)
        @test env["sources"]["Sibling"]["rev"] == "new222"
    end
end

@testitem "update moves a workspace member's own pin to the root's re-pinned rev" begin
    using Test
    using Pkg
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update

    sibling = "22222222-2222-2222-2222-222222222222"
    url = "https://example.org/Sibling.jl"
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir)
        root = joinpath(dir, "Project.toml")
        base = read(root, String)
        function pin_root(rev)
            return write(
                root,
                base * string(
                    "\n[deps]\nSibling = \"", sibling, "\"\n",
                    "\n[sources]\n",
                    "Sibling = {url = \"", url, "\", rev = \"", rev, "\"}\n"
                )
            )
        end
        member = joinpath(dir, "test", "Project.toml")
        function set_member(sources)
            proj = Pkg.TOML.parsefile(member)
            proj["sources"] = sources
            open(io -> Pkg.TOML.print(io, proj), member, "w")
        end
        sources() = get(Pkg.TOML.parsefile(member), "sources", Dict())
        pin_root("old111")
        # A member with no entry of its own gets none: it reads the root's.
        update(dir)
        @test !haskey(sources(), "Sibling")
        # A member with its own entry for the same url follows the root.
        set_member(Dict("Sibling" => Dict("url" => url, "rev" => "old111")))
        pin_root("new222")
        update(dir)
        @test sources()["Sibling"] == Dict("url" => url, "rev" => "new222")
        # An entry with another url or a path stays.
        fork = Dict("url" => "https://example.org/Fork.jl", "rev" => "fork1")
        set_member(Dict("Sibling" => fork))
        update(dir)
        @test sources()["Sibling"] == fork
        set_member(Dict("Sibling" => Dict("path" => "../Sib")))
        update(dir)
        @test sources()["Sibling"] == Dict("path" => "../Sib")
    end
end

@testitem "the managed AI policy workflow is minimal and never runs PR code" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: update

    const WF = ".github/workflows/ai-policy.yaml"
    const AUTHORSHIP = ".github/workflows/authorship-labels.yaml"
    rd(dir, rel) = read(joinpath(dir, split(rel, '/')...), String)
    function fake_pkg(dir)
        write(
            joinpath(dir, "Project.toml"),
            "name = \"FakePkg\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        return dir
    end

    mktempdir() do dir
        scaffold(fake_pkg(dir))
        wf = rd(dir, WF)
        @test occursin("MANAGED by EpiAwarePackageTools.scaffold", wf)
        @test !occursin(r"(?<!\$)\{\{", wf)
        trigger = "  pull_request_target:\n    types: [opened, edited, "
        @test occursin(trigger, wf)
        @test occursin("reopened]\n", wf)
        @test !occursin(r"(?m)^  pull_request:", wf)
        m = match(r"(?m)^permissions:\n((?:  .*\n)+)", wf)
        @test m !== nothing
        perms = sort(strip.(split(strip(m.captures[1]), '\n')))
        # `contents: read` is for reading CODEOWNERS at the base branch.
        @test perms ==
            ["contents: read", "issues: read", "pull-requests: write"]
        # Membership of the organisation exempts no one: only the code owners
        # and the named service bots do.
        @test occursin("CODEOWNERS", wf)
        @test !occursin("author_association", wf)
        @test !occursin("'MEMBER'", wf)
        @test !occursin("'COLLABORATOR'", wf)
        @test length(collect(eachmatch(r"permissions:", wf))) == 1
        @test !occursin("actions/checkout", wf)
        @test !occursin("head.sha", wf)
        @test !occursin("head.ref", wf)
        @test occursin(r"actions/github-script@[0-9a-f]{40}\b", wf)
        @test occursin(
            "https://github.com/EpiAware/.github/blob/main/CONTRIBUTING.md" *
                "#use-of-ai-tools", wf
        )
        # The `agreed` label exists in a repo that has the workflow.
        @test occursin("name: 'agreed'", rd(dir, AUTHORSHIP))
        # A resync keeps it. An opt-out of the authorship labelling, whose
        # pull request template holds the boxes it reads, leaves it out.
        update(dir)
        @test isfile(joinpath(dir, split(WF, '/')...))
    end
    mktempdir() do dir
        scaffold(fake_pkg(dir); authorship_labels = false)
        @test !isfile(joinpath(dir, split(WF, '/')...))
    end

    @testset "the policy rules (node)" begin
        node = Sys.which("node")
        if node === nothing
            @warn "node not found; skipping the AI policy rules test"
            @test_skip false
        else
            harness = joinpath(@__DIR__, "ai_policy_behaviour.mjs")
            root = pkgdir(EpiAwarePackageTools)
            for path in (
                    joinpath(root, "templates", split(WF, '/')...),
                    joinpath(root, split(WF, '/')...),
                )
                @test success(
                    pipeline(
                        `$node $harness $path`;
                        stdout = stdout, stderr = stderr
                    )
                )
            end
        end
    end
end

@testitem "the managed contributors workflow updates the table weekly" begin
    using Test
    using EpiAwarePackageTools

    const WF = ".github/workflows/contributors.yaml"
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"FakePkg\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir)
        wf = read(joinpath(dir, split(WF, '/')...), String)
        @test occursin("MANAGED by EpiAwarePackageTools.scaffold", wf)
        @test !occursin(r"(?<!\$)\{\{", wf)
        @test occursin("schedule:", wf)
        @test occursin(r"cron: '\d+ \d+ \* \* \d'", wf)
        @test occursin("workflow_dispatch:", wf)
        # Not triggered by anything a contributor controls.
        @test !occursin(r"(?m)^  pull_request", wf)
        @test !occursin(r"(?m)^  (issues|issue_comment|push):", wf)
        m = match(r"(?m)^permissions:\n((?:  .*\n)+)", wf)
        @test m !== nothing
        perms = sort(strip.(split(strip(m.captures[1]), '\n')))
        @test perms == ["contents: write", "pull-requests: write"]
        @test !occursin("actions/checkout", wf)
        @test occursin(r"actions/github-script@[0-9a-f]{40}\b", wf)
        for login in (
                "epiaware-agent[bot]", "dependabot[bot]", "github-actions[bot]",
            )
            @test occursin("'$login'", wf)
        end
        @test occursin(raw"/(\[bot\]|-bot)$/", wf)
        @test occursin(".github/contributors.toml", wf)
        # Co-authors named in a commit trailer are not read.
        @test !occursin("Co-authored-by", wf)
    end

    @testset "the filtering and rendering rules (node)" begin
        node = Sys.which("node")
        if node === nothing
            @warn "node not found; skipping the contributors rules test"
            @test_skip false
        else
            harness = joinpath(@__DIR__, "contributors_behaviour.mjs")
            root = pkgdir(EpiAwarePackageTools)
            for path in (
                    joinpath(root, "templates", split(WF, '/')...),
                    joinpath(root, split(WF, '/')...),
                )
                @test success(
                    pipeline(
                        `$node $harness $path`;
                        stdout = stdout, stderr = stderr
                    )
                )
            end
        end
    end
end

@testitem "the AD page reports a crashed backend and builds on" begin
    using Test
    using EpiAwarePackageTools

    root = pkgdir(EpiAwarePackageTools)
    page = read(
        joinpath(
            root, "templates", "docs", "src", "benchmarks", "ad-comparison.jl"
        ),
        String
    )
    first_line = first(findfirst("## crash-report:start", page))
    last_line = last(findfirst("## crash-report:end", page))
    section = page[first_line:last_line]

    # The page's own reporting code, run against a stand-in worker that writes
    # two scenarios and dies part way for some backends.
    worker = raw"""
    name, names_file, out_file = ARGS
    open(out_file, "w") do io
        println(io, "running\ts1")
        println(io, "row\ts1\t1.0e-6\t1024.0")
        println(io, "running\ts2")
        flush(io)
        # Windows has no such signals, so it exits with the shell's codes.
        name == "Killed" &&
            (Sys.iswindows() ? exit(137) : ccall(:raise, Cint, (Cint,), 9))
        name == "Aborted" &&
            (Sys.iswindows() ? exit(134) : ccall(:abort, Cvoid, ()))
        name == "Erroring" && error("a bug")
        println(io, "row\ts2\t2.0e-6\t2048.0")
    end
    """
    function load(names)
        m = Module(:CrashPage)
        Core.eval(m, :(DataFrame(x) = x))
        Core.eval(m, :(const BACKEND_WORKER = $worker))
        Core.eval(m, :(const backend_entries = [(; name) for name in $names]))
        scenarios = :([(; name = "s1"), (; name = "s2")])
        Core.eval(m, :(const scenario_list = $scenarios))
        include_string(m, section)
        return m
    end
    # The page's globals are newer than this test's world.
    recorded(m) = Base.invokelatest(getglobal, m, :crashes)

    annotations = tempname()
    withenv("EPIAWARE_ANNOTATIONS" => annotations) do
        m = load(["Good", "Killed", "Aborted", "AlsoGood"])
        rows = Base.invokelatest(m.measure_backends)
        # A crash does not fail the build, and every other backend's rows stay.
        @test unique(r.backend for r in rows) == ["Good", "AlsoGood"]
        @test length(rows) == 4
        @test rows[1] == (;
            backend = "Good", scenario = "s1", time_us = 1.0, bytes_kb = 1.0,
        )
        @test [(c.backend, c.reason, c.scenario) for c in recorded(m)] == [
            ("Killed", "signal 9", "s2"), ("Aborted", "signal 6", "s2"),
        ]
        note = Base.invokelatest(m.crash_note)
        @test occursin("`Killed` crashed (signal 9) while measuring `s2`", note)
        @test occursin("`Aborted` crashed (signal 6)", note)
        lines = readlines(annotations)
        @test lines[1] == "::warning title=AD backend crashed::Killed " *
            "crashed (signal 9) while measuring s2"
        @test length(lines) == 2

        # A Julia error is a bug, not a crash, and still fails the build.
        bug = load(["Good", "Erroring"])
        err = try
            Base.invokelatest(bug.measure_backends)
            nothing
        catch e
            e
        end
        @test err isa ErrorException
        @test occursin("Erroring (exit code 1)", err.msg)
        # The worker's exception and scenario are in the error itself.
        @test occursin("Erroring, on s2:\nERROR: a bug", err.msg)
        @test isempty(recorded(bug))
        @test Base.invokelatest(bug.crash_note) == ""
    end

    # The page shows a crashed backend, and the runner prints the annotations.
    @test occursin("\"crashed (\$(c.reason))\"", page)
    runner = read(
        joinpath(root, "templates", "docs", "run_literate_tutorial.jl"), String
    )
    @test occursin("ENV[\"EPIAWARE_ANNOTATIONS\"]", runner)
    @test occursin("print(read(annotations, String))", runner)

    # A page that fails still has its annotations printed.
    dir = mktempdir()
    input = joinpath(dir, "page.jl")
    write(
        input, """
        open(io -> println(io, "::warning::noted"),
            ENV["EPIAWARE_ANNOTATIONS"], "a")
        error("the page fails")
        """
    )
    script = joinpath(root, "templates", "docs", "run_literate_tutorial.jl")
    out, errs = IOBuffer(), IOBuffer()
    cmd = `$(Base.julia_cmd()) --project=$(Base.active_project()) $script
        $input $dir`
    proc = run(pipeline(ignorestatus(cmd); stdout = out, stderr = errs))
    @test !success(proc)
    @test occursin("::warning::noted", String(take!(out)))
    @test occursin("the page fails", String(take!(errs)))
end

@testitem "the managed contributing page links the governance document" begin
    using Test
    using EpiAwarePackageTools

    link = "https://github.com/EpiAware/.github/blob/main/GOVERNANCE.md"
    function page(; kwargs...)
        dir = mktempdir()
        write(
            joinpath(dir, "Project.toml"),
            "name = \"FakePkg\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; kwargs...)
        rel = joinpath("docs", "src", "developer", "contributing.md")
        return read(joinpath(dir, rel), String)
    end

    @test count(link, page()) == 1
    # Another organisation's page stands on its own.
    @test !occursin(link, page(; org = "Acme"))
end
