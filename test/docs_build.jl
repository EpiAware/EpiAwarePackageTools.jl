# Unit tests for the generic docs-build machinery
# (EpiAwarePackageTools.DocsBuild). These exercise the page generators in
# isolation. One testitem ("build_docs: benchmarks pipeline + shipped nav")
# drives the full `build_docs` orchestration, for the two steps with no other
# observable surface: which directory each Literate pipeline renders into, and
# which nav the shipped VitePress sidebar carries.

@testitem "DocsBuild page generators" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    sample_readme = """
    # Pkg <img src="docs/src/assets/logo.svg" width="150" align="right">

    <!-- badges:start -->
    | **Docs** |
    |:---:|
    | [![x](y)](z) |
    <!-- badges:end -->

    Tagline.

    ```julia
    using Pkg
    ```

    ## Keep me

    Body kept.

    ## Comparison

    | A | B |
    |---|---|
    | 1 | 2 |

    ## Drop me

    gone

    ### sub of drop

    also gone

    ## After

    stays
    """

    @testset "build_index: badges, logo, @example, rewrites" begin
        dir = mktempdir()
        readme = joinpath(dir, "README.md")
        write(readme, sample_readme)
        dest = joinpath(dir, "index.md")
        DB.build_index(;
            readme = readme, dest = dest, repo = "Org/Pkg.jl",
            execute = true,
            rewrites = ["Tagline." => "REWRITTEN"], strip_sections = String[]
        )
        out = read(dest, String)
        # EditURL meta block points at the README.
        @test occursin(
            "EditURL = \"https://github.com/Org/Pkg.jl/blob/main/README.md\"",
            out
        )
        # Badges (between the markers) and the markers themselves are gone.
        @test !occursin("badges:start", out)
        @test !occursin("[![x](y)](z)", out)
        # Inline logo image stripped from the title, title text kept.
        @test !occursin("logo.svg", out)
        @test occursin("# Pkg", out)
        # ```julia -> ```@example readme.
        @test occursin("```@example readme", out)
        @test !occursin("```julia", out)
        # Line rewrite applied.
        @test occursin("REWRITTEN", out)
        # With no strip sections, content tables are kept.
        @test occursin("| 1 | 2 |", out)
    end

    @testset "build_index: pasted output after a run block is dropped" begin
        mktempdir() do dir
            readme = joinpath(dir, "README.md")
            dest = joinpath(dir, "index.md")
            write(
                readme, """
                ```julia
                1 + 1
                ```

                ```
                pasted untagged
                ```

                ```julia
                2 + 2
                ```
                ```text
                pasted text
                ```

                ```julia
                using Pkg
                Pkg.add("Example")
                ```

                ```
                kept after code that did not run
                ```

                The layout:

                ```
                kept listing
                ```
                """
            )
            DB.build_index(; readme = readme, dest = dest, repo = "Org/Pkg.jl")
            page = read(dest, String)
            @test !occursin("pasted", page)
            @test occursin("kept after code that did not run", page)
            @test occursin("kept listing", page)
            @test count("```@example readme", page) == 2

            DB.build_index(;
                readme = readme, dest = dest, repo = "Org/Pkg.jl",
                execute = false
            )
            @test occursin("pasted untagged", read(dest, String))
        end
    end

    @testset "build_index: named-section stripping" begin
        dir = mktempdir()
        readme = joinpath(dir, "README.md")
        write(readme, sample_readme)
        dest = joinpath(dir, "index.md")
        DB.build_index(;
            readme = readme, dest = dest, repo = "Org/Pkg.jl",
            strip_sections = ["Drop me"]
        )
        out = read(dest, String)
        # The named section and its deeper subsection are removed...
        @test !occursin("## Drop me", out)
        @test !occursin("### sub of drop", out)
        @test !occursin("also gone", out)
        # ...but a same-level heading after it ends the strip and is kept.
        @test occursin("## After", out)
        @test occursin("stays", out)
        # Earlier sections and the comparison table are untouched.
        @test occursin("## Keep me", out)
        @test occursin("| 1 | 2 |", out)
    end

    @testset "build_index: strips HTML comments outside the badges block (#297)" begin
        # The managed-section markers (single-line) and the MANAGED header
        # (a multi-line comment) survive verbatim in the README for
        # `update`'s own resync, but DocumenterVitepress' typographic pass
        # turns their `--` into an en-dash, breaking comment syntax so they
        # render as literal text on the generated docs index page. The
        # transform must drop every HTML comment -- single- or multi-line --
        # while keeping the real content around them.
        readme_with_comments = """
        # Pkg

        Tagline.

        <!-- standard-sections:start -->
        <!-- MANAGED by EpiAwarePackageTools.scaffold -- do not edit between
             the markers. These standard sections are re-rendered on every
             update; edit the package-owned sections outside them. -->

        ## Contributing

        See CONTRIBUTING.md.
        <!-- standard-sections:end -->

        ## Other

        content
        """
        dir = mktempdir()
        readme = joinpath(dir, "README.md")
        write(readme, readme_with_comments)
        dest = joinpath(dir, "index.md")
        DB.build_index(; readme = readme, dest = dest, repo = "Org/Pkg.jl")
        out = read(dest, String)
        @test !occursin("<!--", out)
        @test !occursin("<!–", out)
        @test !occursin("standard-sections", out)
        @test !occursin("MANAGED by EpiAwarePackageTools.scaffold", out)
        # Stripping the multi-line comment leaves no more than one blank
        # line behind (collapsed from the several the removed lines left).
        @test !occursin("\n\n\n", out)
        # The real content around the stripped comments survives.
        @test occursin("## Contributing", out)
        @test occursin("See CONTRIBUTING.md.", out)
        @test occursin("## Other", out)
        @test occursin("content", out)
    end

    @testset "build_index: a comment shown as fence example text survives (#301)" begin
        # A README teaching a reader what the managed markers look like, by
        # quoting them inside a fence -- the fence content must survive
        # verbatim; only the real, unfenced markers below it are stripped.
        readme_with_fenced_comment = """
        # Pkg

        Here's how the managed markers look:

        ```html
        <!-- standard-sections:start -->
        some content
        <!-- standard-sections:end -->
        ```

        <!-- standard-sections:start -->
        real content
        <!-- standard-sections:end -->
        """
        dir = mktempdir()
        readme = joinpath(dir, "README.md")
        write(readme, readme_with_fenced_comment)
        dest = joinpath(dir, "index.md")
        DB.build_index(; readme = readme, dest = dest, repo = "Org/Pkg.jl")
        out = read(dest, String)
        # The fenced example markers survive, verbatim, inside the fence.
        @test occursin("```html", out)
        @test occursin(
            "<!-- standard-sections:start -->\nsome content\n" *
                "<!-- standard-sections:end -->",
            out
        )
        # The real, unfenced markers below are still stripped.
        @test occursin("real content", out)
        @test count("<!-- standard-sections:start -->", out) == 1
        @test count("<!-- standard-sections:end -->", out) == 1
    end

    @testset "build_index: a comment inside a tilde fence survives too (#301 review)" begin
        # `~~~` is valid CommonMark fence syntax alongside triple backticks;
        # the fence-delimiter check must recognise both.
        readme_with_tilde_fence = """
        # Pkg

        ~~~html
        <!-- standard-sections:start -->
        some content
        <!-- standard-sections:end -->
        ~~~

        <!-- standard-sections:start -->
        real content
        <!-- standard-sections:end -->
        """
        dir = mktempdir()
        readme = joinpath(dir, "README.md")
        write(readme, readme_with_tilde_fence)
        dest = joinpath(dir, "index.md")
        DB.build_index(; readme = readme, dest = dest, repo = "Org/Pkg.jl")
        out = read(dest, String)
        @test occursin("~~~html", out)
        @test occursin(
            "<!-- standard-sections:start -->\nsome content\n" *
                "<!-- standard-sections:end -->",
            out
        )
        @test occursin("real content", out)
        @test count("<!-- standard-sections:start -->", out) == 1
        @test count("<!-- standard-sections:end -->", out) == 1
    end

    @testset "build_index: a comment spanning a fence boundary stays comment interior (#301)" begin
        # Pathological case the issue asks to define and test either way:
        # comment state wins over fence state, so a fence-looking delimiter
        # inside a still-open multi-line comment does not toggle `in_fence`
        # -- it is swallowed as more comment text, and fence tracking only
        # resumes once the comment actually closes.
        readme_spanning = """
        # Pkg

        <!-- comment opens here
        ```
        still inside the comment
        -->

        real content after
        """
        dir = mktempdir()
        readme = joinpath(dir, "README.md")
        write(readme, readme_spanning)
        dest = joinpath(dir, "index.md")
        DB.build_index(; readme = readme, dest = dest, repo = "Org/Pkg.jl")
        out = read(dest, String)
        @test !occursin("<!--", out)
        @test !occursin("comment opens here", out)
        @test !occursin("still inside the comment", out)
        @test occursin("real content after", out)
    end

    @testset "build_index: a comment shown in an indented code block survives (#306)" begin
        # A README showing the markers via a classic 4-space indented code
        # block instead of a fence -- CommonMark's other block-code syntax,
        # not recognised by #301/PR#304's fence-only tracking.
        readme_with_indented_comment = """
        # Pkg

        Here's how the managed markers look:

            <!-- standard-sections:start -->
            some content
            <!-- standard-sections:end -->

        <!-- standard-sections:start -->
        real content
        <!-- standard-sections:end -->
        """
        dir = mktempdir()
        readme = joinpath(dir, "README.md")
        write(readme, readme_with_indented_comment)
        dest = joinpath(dir, "index.md")
        DB.build_index(; readme = readme, dest = dest, repo = "Org/Pkg.jl")
        out = read(dest, String)
        # The indented example markers survive, verbatim, 4-space-indented.
        @test occursin(
            "    <!-- standard-sections:start -->\n    some content\n" *
                "    <!-- standard-sections:end -->",
            out
        )
        # The real, unindented markers below are still stripped.
        @test occursin("real content", out)
        @test count("<!-- standard-sections:start -->", out) == 1
        @test count("<!-- standard-sections:end -->", out) == 1
    end

    @testset "build_index: a comment shown in an inline code span survives (#306)" begin
        # A README showing a marker inline, via a single-backtick code span,
        # instead of a block -- the other CommonMark code form #301/PR#304's
        # fence-only tracking does not recognise.
        readme_with_inline_comment = """
        # Pkg

        Use `<!-- standard-sections:start -->` inline to show the syntax.

        <!-- standard-sections:start -->
        real content
        <!-- standard-sections:end -->
        """
        dir = mktempdir()
        readme = joinpath(dir, "README.md")
        write(readme, readme_with_inline_comment)
        dest = joinpath(dir, "index.md")
        DB.build_index(; readme = readme, dest = dest, repo = "Org/Pkg.jl")
        out = read(dest, String)
        # The inline example span survives, verbatim, inside the backticks.
        @test occursin(
            "Use `<!-- standard-sections:start -->` inline to show the syntax.",
            out
        )
        # The real markers below are still stripped: the only surviving start
        # marker is the one in the span, and no end marker appears anywhere
        # (the span shows the start marker alone).
        @test occursin("real content", out)
        @test count("<!-- standard-sections:start -->", out) == 1
        @test count("<!-- standard-sections:end -->", out) == 0
    end

    @testset "build_index: execute=false leaves ```julia" begin
        dir = mktempdir()
        readme = joinpath(dir, "README.md")
        write(readme, sample_readme)
        dest = joinpath(dir, "index.md")
        DB.build_index(;
            readme = readme, dest = dest, repo = "Org/Pkg.jl",
            execute = false
        )
        out = read(dest, String)
        @test occursin("```julia", out)
        @test !occursin("@example readme", out)
    end

    # A minimal package-owned header, and the releases page every generated
    # release-notes page links back to.
    _plain_header = "const RELEASE_NOTES_HEADER = \"# Release notes\\n\\n\"\n"
    _releases_url = "https://github.com/Org/Pkg.jl/releases"

    @testset "build_release_notes: renders the fetched GitHub releases" begin
        dir = mktempdir()
        header = joinpath(dir, "header.jl")
        write(header, _plain_header)
        # The shape `_fetch_releases` returns: the decoded API array, already
        # converted to plain containers.
        releases = Any[
            Dict{String, Any}(
                "tag_name" => "v1.1.0",
                "published_at" => "2026-02-03T09:00:00Z",
                "html_url" => "$(_releases_url)/tag/v1.1.0",
                "body" =>
                    "## Pkg v1.1.0\n\nA milestone.\n\n" *
                    "**Merged pull requests:**\n- one (#1)\n"
            ),
            Dict{String, Any}(
                "tag_name" => "v1.0.0-rc1",
                "published_at" => "2026-01-02T09:00:00Z", "prerelease" => true,
                "body" => ""
            ),
            Dict{String, Any}(
                "tag_name" => "v0.9.0-draft", "draft" => true,
                "body" => "never published"
            ),
        ]
        dest = joinpath(dir, "release-notes.md")
        @test DB.build_release_notes(;
            repo = "Org/Pkg.jl",
            header_file = header, dest = dest, releases = releases
        ) == dest
        out = read(dest, String)
        @test startswith(out, "# Release notes")
        # Newest first, one `##` heading per tag, with date and release link.
        @test occursin("## v1.1.0", out)
        @test occursin("Released 2026-02-03.", out)
        @test occursin(
            "[Read it on GitHub]($(_releases_url)/tag/v1.1.0).",
            out
        )
        @test findfirst("## v1.1.0", out) < findfirst("## v1.0.0-rc1", out)
        # TagBot repeats the tag as the body's own title; it is dropped rather
        # than rendered directly under the heading that already says it.
        @test !occursin("Pkg v1.1.0", out)
        @test occursin("A milestone.", out)
        # A prerelease says so; an empty body still gets a line of its own.
        @test occursin("Pre-release.", out)
        @test occursin("This release was published without notes.", out)
        # Drafts are not published, so they are not release notes.
        @test !occursin("v0.9.0-draft", out)
        # The page always ends with the way to the rest.
        @test occursin("https://github.com/Org/Pkg.jl/releases)", out)
    end

    @testset "build_release_notes: heading demotion and comment stripping" begin
        dir = mktempdir()
        header = joinpath(dir, "header.jl")
        write(header, _plain_header)
        body = "# Top level\n\nprose\n\n<!-- a hidden note -->\n" *
            "## Second level\n\n```\n# not a heading\n" *
            "<!-- not a comment -->\n```\n"
        dest = joinpath(dir, "release-notes.md")
        DB.build_release_notes(;
            repo = "Org/Pkg.jl", header_file = header,
            dest = dest,
            releases = Any[
                Dict{String, Any}(
                    "tag_name" => "v2.0.0",
                    "body" => body
                ),
            ]
        )
        out = read(dest, String)
        @test occursin("### Top level", out)
        @test occursin("#### Second level", out)
        # HTML comments would render as literal text once VitePress turns the
        # `--` into an en-dash (#297), so they are stripped outside code.
        @test !occursin("a hidden note", out)
        # Fenced code survives verbatim, comment syntax and all.
        @test occursin("# not a heading", out)
        @test occursin("<!-- not a comment -->", out)
    end

    @testset "build_release_notes: an @ref in release text is not a link" begin
        dir = mktempdir()
        header = joinpath(dir, "header.jl")
        write(header, _plain_header)
        dest = joinpath(dir, "release-notes.md")
        body = "- Fix [](@ref) links (#1)\n- [`f`](@ref Pkg.f) too\n" *
            "- quoted `[](@ref)` stays\n\n```\n[](@ref)\n```\n"
        DB.build_release_notes(;
            repo = "Org/Pkg.jl", header_file = header, dest = dest,
            releases = Any[
                Dict{String, Any}("tag_name" => "v2.0.0", "body" => body),
            ]
        )
        out = read(dest, String)
        @test occursin("Fix [] (@ref) links", out)
        @test occursin("[`f`] (@ref Pkg.f) too", out)
        @test occursin("quoted `[](@ref)` stays", out)
        @test occursin("```\n[](@ref)\n```", out)
    end

    @testset "build_release_notes: an open fence cannot swallow the page" begin
        dir = mktempdir()
        header = joinpath(dir, "header.jl")
        write(header, _plain_header)
        dest = joinpath(dir, "release-notes.md")
        # Release bodies are concatenated onto one page, so a body that never
        # closes its fence would take every release below it with it.
        DB.build_release_notes(;
            repo = "Org/Pkg.jl", header_file = header,
            dest = dest,
            releases = Any[
                Dict{String, Any}(
                    "tag_name" => "v2.0.0",
                    "body" => "```julia\nf(x) = x\n"
                ),
                Dict{String, Any}(
                    "tag_name" => "v1.0.0",
                    "body" => "Still readable.\n"
                ),
            ]
        )
        out = read(dest, String)
        @test count("```", out) == 2
        @test occursin("## v1.0.0", out)
        @test occursin("Still readable.", out)
    end

    @testset "build_release_notes: degrades without a fetch" begin
        dir = mktempdir()
        header = joinpath(dir, "header.jl")
        write(header, _plain_header)
        # Fetch failed (`releases === nothing`): the page is still written.
        dest = joinpath(dir, "release-notes.md")
        @test DB.build_release_notes(;
            repo = "Org/Pkg.jl",
            header_file = header, dest = dest, fetch = false
        ) == dest
        out = read(dest, String)
        @test startswith(out, "# Release notes")
        @test occursin("could not be fetched", out)
        @test occursin("https://github.com/Org/Pkg.jl/releases)", out)
        # Fetched successfully but the repo has no releases yet: a different
        # message, because nothing is wrong.
        empty_dest = joinpath(dir, "empty.md")
        DB.build_release_notes(;
            repo = "Org/Pkg.jl", header_file = header,
            dest = empty_dest, releases = Any[]
        )
        empty_out = read(empty_dest, String)
        @test occursin("No releases have been published yet.", empty_out)
        @test occursin("https://github.com/Org/Pkg.jl/releases)", empty_out)
        # No header file at all -> the standard header, still a whole page.
        no_header = joinpath(dir, "no-header.md")
        DB.build_release_notes(;
            repo = "Org/Pkg.jl",
            header_file = joinpath(dir, "missing.jl"), dest = no_header,
            fetch = false
        )
        @test occursin("# Release notes", read(no_header, String))
    end

    @testset "build_release_notes: a NEWS.md header is replaced" begin
        dir = mktempdir()
        header = joinpath(dir, "header.jl")
        # The pre-#286 seed, still shipped in every adopter that predates this
        # change: it introduces a changelog file the page no longer renders.
        write(
            header,
            "const RELEASE_NOTES_HEADER = " *
                "\"# Old\\n\\nSee NEWS.md below.\\n\\n\"\n"
        )
        dest = joinpath(dir, "release-notes.md")
        @test_logs (
            :warn,
            r"NEWS.md",
        ) match_mode = :any DB.build_release_notes(;
            repo = "Org/Pkg.jl", header_file = header, dest = dest,
            fetch = false
        )
        out = read(dest, String)
        @test !occursin("See NEWS.md below.", out)
        @test occursin("# Release notes", out)
        @test occursin("EditURL = \"$(_releases_url)\"", out)
    end

    @testset "_fetch_releases: an unreachable API is not an error" begin
        # Port 1 on the loopback interface refuses immediately, so this is the
        # offline path without waiting for a network timeout.
        @test DB._fetch_releases("Org/Pkg.jl"; api = "http://127.0.0.1:1") ===
            nothing
    end

    # A `file://` URL for a fixed body, so the `Downloads.download` + `JSON`
    # decode path in `_fetch_releases` runs against a real response without
    # depending on the network. `api` plus the fixed `/repos/$repo/releases`
    # suffix `_fetch_releases` builds must resolve to the file on disk.
    _file_url(path) = "file://" * (Sys.iswindows() ? "/" : "") *
        replace(abspath(path), "\\" => "/")

    @testset "_fetch_releases: decodes a well-formed response" begin
        dir = mktempdir()
        endpoint = joinpath(dir, "repos", "Org", "Pkg.jl")
        mkpath(endpoint)
        write(
            joinpath(endpoint, "releases"),
            "[{\"tag_name\": \"v1.0.0\", \"draft\": false}]"
        )
        releases = DB._fetch_releases(
            "Org/Pkg.jl"; api = _file_url(dir),
            token = nothing
        )
        @test releases isa AbstractVector
        @test length(releases) == 1
        @test releases[1]["tag_name"] == "v1.0.0"
    end

    @testset "_fetch_releases: a non-array response is not an error" begin
        dir = mktempdir()
        endpoint = joinpath(dir, "repos", "Org", "Pkg.jl")
        mkpath(endpoint)
        write(joinpath(endpoint, "releases"), "{\"message\": \"nope\"}")
        @test DB._fetch_releases(
            "Org/Pkg.jl"; api = _file_url(dir),
            token = nothing
        ) === nothing
    end

    @testset "_github_token: GITHUB_TOKEN, then GH_TOKEN, else nothing" begin
        withenv("GITHUB_TOKEN" => nothing, "GH_TOKEN" => nothing) do
            @test DB._github_token() === nothing
        end
        withenv("GITHUB_TOKEN" => "ghtok", "GH_TOKEN" => nothing) do
            @test DB._github_token() == "ghtok"
        end
        withenv("GITHUB_TOKEN" => nothing, "GH_TOKEN" => "ghcli") do
            @test DB._github_token() == "ghcli"
        end
    end

    @testset "build_benchmark_page: tight skeleton + fallback" begin
        dir = mktempdir()
        run(pipeline(`git -C $dir init -q`; stdout = devnull, stderr = devnull))
        prose = joinpath(dir, "benchmarks.md")
        write(prose, "Narrative here.\n\n## Structure\nstuff\n")
        dest = joinpath(dir, "src", "benchmarks.md")
        lc = DB.build_benchmark_page(;
            dest = dest, repo = "Org/Pkg.jl",
            package = "Pkg", prose_file = prose, project_root = dir
        )
        out = read(dest, String)
        # Managed skeleton: anchored heading + a one-line intro.
        @test occursin("# [Performance over time](@id benchmarks)", out)
        @test !occursin("## Performance history", out)
        # Prose hook spliced verbatim, at the FOOT of the page under its own
        # heading, so the results lead and the narrative supports them (#305).
        @test occursin("## About these benchmarks", out)
        @test occursin("Narrative here.", out)
        @test occursin("## Structure", out)
        @test !occursin("## Running benchmarks", out)
        @test first(findfirst("## About these benchmarks", out)) <
            first(findfirst("Narrative here.", out))
        # No benchmarks branch yet -> graceful fallback link.
        @test occursin("`benchmarks` branch", out)
        @test occursin(
            "https://github.com/Org/Pkg.jl/tree/benchmarks/history", out
        )
        # Linkcheck-ignore regexes returned for the history URLs.
        @test any(
            r -> occursin(
                r,
                "raw.githubusercontent.com/Org/Pkg.jl/benchmarks"
            ), lc
        )
    end

    @testset "build_benchmark_page: project_root/notes_file defaults " begin
        dir = mktempdir()
        run(pipeline(`git -C $dir init -q`; stdout = devnull, stderr = devnull))
        mkpath(joinpath(dir, "docs"))
        prose = joinpath(dir, "docs", "benchmarks.md")
        write(prose, "Narrative here.\n")
        notes = joinpath(dir, "docs", "benchmarks_notes.md")
        write(notes, "Some skipped-benchmark note.\n")
        dest = joinpath(dir, "docs", "src", "benchmarks", "over-time.md")
        # Neither `project_root` nor `notes_file` is passed: the defaults
        # must resolve `dir` (project_root) and
        # `dir/docs/benchmarks_notes.md` (notes_file) from `dest` alone, one
        # directory deeper than the pre-#305 `docs/src/benchmarks.md` shape.
        DB.build_benchmark_page(;
            dest = dest, repo = "Org/Pkg.jl",
            package = "Pkg", prose_file = prose
        )
        out = read(dest, String)
        @test occursin("# [Performance over time](@id benchmarks)", out)
        @test occursin("Narrative here.", out)
        @test occursin("Some skipped-benchmark note.", out)
    end

    @testset "build_benchmark_page: strips the seed's leading comment" begin
        dir = mktempdir()
        run(pipeline(`git -C $dir init -q`; stdout = devnull, stderr = devnull))
        prose = joinpath(dir, "benchmarks.md")
        # The scaffolded seed opens with an HTML authoring-guidance comment.
        write(
            prose,
            "<!-- PACKAGE-OWNED — your benchmark narrative.\n" *
                "spans multiple lines. -->\n\nReal narrative.\n"
        )
        dest = joinpath(dir, "src", "benchmarks.md")
        DB.build_benchmark_page(;
            dest = dest, repo = "Org/Pkg.jl",
            package = "Pkg", prose_file = prose, project_root = dir
        )
        out = read(dest, String)
        # The leading comment is gone; the real narrative survives (#145).
        @test !occursin("<!--", out)
        @test !occursin("PACKAGE-OWNED", out)
        @test occursin("Real narrative.", out)
        # The heading still leads the page (comment did not push it down).
        @test startswith(out, "# [Performance over time](@id benchmarks)")
    end

    @testset "build_benchmark_page: renders grouped published history" begin
        dir = mktempdir()
        run(pipeline(`git -C $dir init -q`; stdout = devnull, stderr = devnull))
        run(`git -C $dir config user.email t@t`)
        run(`git -C $dir config user.name t`)
        write(joinpath(dir, "f.txt"), "x")
        run(`git -C $dir add -A`)
        run(
            pipeline(
                `git -C $dir commit -qm init`;
                stdout = devnull, stderr = devnull
            )
        )
        sha = strip(read(`git -C $dir rev-parse HEAD`, String))
        short = sha[1:14]
        cdate = strip(
            read(
                `git -C $dir show -s --date=short --format=%cd $sha`, String
            )
        )
        main = strip(read(`git -C $dir rev-parse --abbrev-ref HEAD`, String))
        run(`git -C $dir checkout -q --orphan benchmarks`)
        run(
            pipeline(
                `git -C $dir reset -q --hard`;
                stdout = devnull, stderr = devnull
            )
        )
        hist = joinpath(dir, "history")
        mkpath(hist)
        # A realistic multi-suite table: slash-path row names, a truncated
        # commit-hash column header (matching benchpkgtable output).
        write(
            joinpath(hist, "table.md"),
            "|   | $short...  |\n" *
                "|:--|:---------:|\n" *
                "| AD gradients/Enzyme forward | 1.0 |\n" *
                "| AD gradients/ForwardDiff | 2.0 |\n" *
                "| Baseline/allocations | 3.0 |\n" *
                "| time_to_load | 4.0 |\n"
        )
        write(joinpath(hist, "plot_Pkg_1.png"), "PNG")
        write(joinpath(hist, "plot_Pkg_2.png"), "PNG")
        run(`git -C $dir add -A`)
        run(
            pipeline(
                `git -C $dir commit -qm hist`;
                stdout = devnull, stderr = devnull
            )
        )
        run(`git -C $dir checkout -q $main`)
        prose = joinpath(dir, "benchmarks.md")
        write(prose, "Narrative.\n")
        dest = joinpath(dir, "src", "benchmarks.md")
        DB.build_benchmark_page(;
            dest = dest, repo = "Org/Pkg.jl",
            package = "Pkg", prose_file = prose, project_root = dir
        )
        out = read(dest, String)
        # Ratio tables grouped into per-suite sections (#193), now open `##`
        # sections of the page rather than a collapsed `<details>` block
        # (#305): the measurements ARE the page.
        @test occursin("## AD gradients", out)
        @test occursin("## Baseline", out)
        @test !occursin("<summary>Per-suite detail</summary>", out)
        # The summary leads, the suites follow.
        @test first(findfirst("## Summary", out)) <
            first(findfirst("## AD gradients", out))
        # Row labels have the suite prefix stripped.
        @test occursin("| Enzyme forward | 1.0 |", out)
        @test occursin("| ForwardDiff | 2.0 |", out)
        @test occursin("| allocations | 3.0 |", out)
        # The flat slash-path row name is no longer spliced verbatim.
        @test !occursin("AD gradients/Enzyme forward", out)
        # Column relabelled from raw hash to commit date.
        @test occursin(cdate, out)
        @test !occursin("$short...", out)
        # Plots collapsed behind <details>, each still embedded (sorted).
        @test occursin("## Per-benchmark timelines", out)
        @test occursin("<details>", out)
        @test occursin("<summary>", out)
        @test occursin(
            "![plot_Pkg_1.png](https://raw.githubusercontent.com/Org/Pkg.jl/benchmarks/history/plot_Pkg_1.png)",
            out
        )
        @test !occursin("tree/benchmarks/history", out)  # not the fallback
        # No emitted table carries an empty leading header cell (`|   |`):
        # DocumenterVitepress's inventory writer turns one into an anchored
        # header with an empty anchor id and aborts the deploy build (#204).
        # The reshaped tables lead with `| Benchmark |`/`| Suite |`.
        @test !occursin(r"(?m)^[ \t]*\|[ \t]*\|", out)
    end

    @testset "build_benchmark_page: history_suites filters suites" begin
        dir = mktempdir()
        run(pipeline(`git -C $dir init -q`; stdout = devnull, stderr = devnull))
        run(`git -C $dir config user.email t@t`)
        run(`git -C $dir config user.name t`)
        write(joinpath(dir, "f.txt"), "x")
        run(`git -C $dir add -A`)
        run(
            pipeline(
                `git -C $dir commit -qm init`;
                stdout = devnull, stderr = devnull
            )
        )
        main = strip(read(`git -C $dir rev-parse --abbrev-ref HEAD`, String))
        run(`git -C $dir checkout -q --orphan benchmarks`)
        run(
            pipeline(
                `git -C $dir reset -q --hard`;
                stdout = devnull, stderr = devnull
            )
        )
        hist = joinpath(dir, "history")
        mkpath(hist)
        write(
            joinpath(hist, "table.md"),
            "|   | c1 |\n|:--|:--:|\n" *
                "| AD gradients/ForwardDiff | 2.0 |\n" *
                "| Baseline/allocations | 3.0 |\n"
        )
        run(`git -C $dir add -A`)
        run(
            pipeline(
                `git -C $dir commit -qm hist`;
                stdout = devnull, stderr = devnull
            )
        )
        run(`git -C $dir checkout -q $main`)
        prose = joinpath(dir, "benchmarks.md")
        write(prose, "Narrative.\n")
        dest = joinpath(dir, "src", "benchmarks.md")
        DB.build_benchmark_page(;
            dest = dest, repo = "Org/Pkg.jl",
            package = "Pkg", prose_file = prose, project_root = dir,
            history_suites = ["AD gradients"]
        )
        out = read(dest, String)
        # Only the named headline suite is rendered.
        @test occursin("## AD gradients", out)
        @test !occursin("## Baseline", out)
        @test !occursin("allocations", out)
    end

    @testset "_parse_metric_value: leading number from a table.md cell" begin
        @test DB._parse_metric_value("1.0") == 1.0
        @test DB._parse_metric_value("0.112 ± 0.0006 ms") == 0.112
        @test DB._parse_metric_value("3 ns") == 3.0
        @test DB._parse_metric_value("—") === nothing
        @test DB._parse_metric_value("") === nothing
        @test DB._parse_metric_value("not a number") === nothing
    end

    @testset "_suite_column_medians: per-column median, skips bad cells" begin
        subrows = ["a" => ["1.0", "3.0"], "b" => ["3.0", "not a number"]]
        medians = DB._suite_column_medians(subrows, 2)
        @test medians[1] == 2.0   # median(1.0, 3.0)
        @test medians[2] == 3.0   # only "3.0" parses in column 2
        # A column where nothing parses is `missing`, not zero or NaN.
        subrows2 = ["a" => ["x", "y"]]
        @test all(ismissing, DB._suite_column_medians(subrows2, 2))
    end

    @testset "_suite_column_medians: mismatched-width row skipped" begin
        # `_cap_columns` leaves a malformed row's ORIGINAL (uncapped) cells
        # untouched (#193): a well-formed row here has exactly `ncol = 2`
        # values (already capped to the newest 2 columns), but a malformed
        # row still carries all 5 of its original, oldest-first values.
        # Reading `cellvals[j]` positionally against `1:ncol` would silently
        # pair the malformed row's stale oldest values with the newest
        # columns; it must be skipped instead.
        subrows = [
            "ok" => ["40.0", "50.0"],   # well-formed, capped
            "malformed" => ["1.0", "2.0", "3.0", "4.0", "5.0"],  # uncapped
        ]
        medians = DB._suite_column_medians(subrows, 2)
        # Only the well-formed row contributes; the malformed row's stale
        # `"1.0"`/`"2.0"` never leak into the (newest) capped columns.
        @test medians == [40.0, 50.0]
    end

    @testset "_suite_ratio_series: normalised to the first finite value" begin
        @test DB._suite_ratio_series([2.0, 4.0, 1.0]) == [1.0, 2.0, 0.5]
        # Leading `missing` columns are skipped when picking the baseline.
        series = DB._suite_ratio_series(
            Union{Float64, Missing}[missing, 2.0, 4.0]
        )
        @test ismissing(series[1])
        @test series[2] == 1.0
        @test series[3] == 2.0
        # No finite value at all -> every entry stays `missing`.
        @test all(
            ismissing,
            DB._suite_ratio_series(Vector{Union{Float64, Missing}}(missing, 3))
        )
    end

    @testset "_suite_ratio_series: zero baseline never divides by zero" begin
        # A leading `0.0` (a legitimate value, e.g. "0 bytes allocated") must
        # not become the denominator: `0/0` and `x/0` would produce
        # `NaN`/`Inf`, breaking "1.0 at the oldest revision" and silently
        # defeating the finite-value checks downstream.
        series = DB._suite_ratio_series([0.0, 2.0, 4.0])
        @test all(isfinite, skipmissing(series))
        @test series[2] == 1.0   # 2.0 is the real baseline
        @test series[3] == 2.0
        # All-zero series: no non-zero baseline exists -> all `missing`.
        @test all(ismissing, DB._suite_ratio_series([0.0, 0.0, 0.0]))
    end

    @testset "_suite_trend_status: arrow + regression flag" begin
        # A clear regression: doubled since the oldest shown revision.
        ratio, trend, status = DB._suite_trend_status([1.0, 2.0])
        @test ratio == 2.0
        @test trend == "↗"
        @test status == "⚠ reg"
        # A clear improvement: halved.
        ratio, trend, status = DB._suite_trend_status([1.0, 0.5])
        @test ratio == 0.5
        @test trend == "↘"
        @test status == "ok"
        # Within the flat threshold (2%) counts as unchanged, and below the
        # regression threshold is "ok" even though it did tick up.
        ratio, trend, status = DB._suite_trend_status([1.0, 1.01])
        @test trend == "→"
        @test status == "ok"
        # A custom (stricter) regression threshold.
        _, _, status = DB._suite_trend_status(
            [1.0, 1.06];
            regression_threshold = 1.05
        )
        @test status == "⚠ reg"
        # Fewer than two finite points -> no signal.
        ratio, trend, status = DB._suite_trend_status(
            Vector{Union{Float64, Missing}}([1.0, missing])
        )
        @test ismissing(ratio)
        @test trend == "→"
        @test status == "n/a"
        # Exactly at the regression threshold flags (>=, not >).
        _, _, status = DB._suite_trend_status(
            [1.0, 1.1];
            regression_threshold = 1.1
        )
        @test status == "⚠ reg"
        # A non-finite entry (defence in depth alongside the zero-baseline
        # guard in `_suite_ratio_series`) never reaches the threshold
        # comparisons: it is excluded like `missing`, not compared as `NaN`
        # (which would silently evaluate every `>=`/`<=` to `false`).
        ratio, trend, status = DB._suite_trend_status([1.0, NaN, 2.0])
        @test ratio == 2.0
        @test trend == "↗"
        ratio, trend, _ = DB._suite_trend_status([1.0, NaN])
        @test ismissing(ratio)
        @test trend == "→"
    end

    @testset "_write_benchmark_summary: markdown table + legend" begin
        io = IOBuffer()
        rows = [
            (
                suite = "AD gradients", ratio = 2.0, trend = "↗",
                status = "⚠ reg",
            ),
            (
                suite = "Baseline",
                ratio = missing, trend = "→", status = "n/a",
            ),
        ]
        DB._write_benchmark_summary(io, rows)
        out = String(take!(io))
        @test occursin("## Summary", out)
        @test occursin("| AD gradients | 2.0 | ↗ | ⚠ reg |", out)
        @test occursin("| Baseline | n/a | → | n/a |", out)
        # Empty input still writes the heading + a graceful message.
        io2 = IOBuffer()
        DB._write_benchmark_summary(io2, [])
        @test occursin("## Summary", String(take!(io2)))
        # Every suite `n/a` (single-revision) -> a note replaces the table
        # (#282), never a wall of `n/a` rows.
        io5 = IOBuffer()
        DB._write_benchmark_summary(
            io5,
            [
                (
                    suite = "Baseline", ratio = missing, trend = "→",
                    status = "n/a",
                ),
                (suite = "AD", ratio = missing, trend = "→", status = "n/a"),
            ]
        )
        out5 = String(take!(io5))
        @test occursin("Not enough comparable revisions", out5)
        @test !occursin("| Baseline |", out5)
        # `_fmt_ratio` never prints a literal "NaN"/"Inf" -- both degrade to
        # "n/a" like a `missing` ratio, defence in depth alongside the
        # zero-baseline guard in `_suite_ratio_series`.
        @test DB._fmt_ratio(NaN) == "n/a"
        @test DB._fmt_ratio(Inf) == "n/a"
        @test DB._fmt_ratio(2.0) == "2.0"
    end

    @testset "build_benchmark_page: overall summary table + trend plot" begin
        dir = mktempdir()
        run(pipeline(`git -C $dir init -q`; stdout = devnull, stderr = devnull))
        run(`git -C $dir config user.email t@t`)
        run(`git -C $dir config user.name t`)
        write(joinpath(dir, "f.txt"), "x")
        run(`git -C $dir add -A`)
        run(
            pipeline(
                `git -C $dir commit -qm init`;
                stdout = devnull, stderr = devnull
            )
        )
        main = strip(read(`git -C $dir rev-parse --abbrev-ref HEAD`, String))
        run(`git -C $dir checkout -q --orphan benchmarks`)
        run(
            pipeline(
                `git -C $dir reset -q --hard`;
                stdout = devnull, stderr = devnull
            )
        )
        hist = joinpath(dir, "history")
        mkpath(hist)
        # Two revisions: "AD gradients" doubles (regression), "Baseline"
        # halves (improvement), "time_to_load" stays flat.
        write(
            joinpath(hist, "table.md"),
            "|   | aaaa1111...  | bbbb2222...  |\n" *
                "|:--|:-----------:|:-----------:|\n" *
                "| AD gradients/Enzyme forward | 1.0 | 2.0 |\n" *
                "| AD gradients/ForwardDiff | 1.0 | 2.2 |\n" *
                "| Baseline/allocations | 4.0 | 2.0 |\n" *
                "| time_to_load | 5.0 | 5.05 |\n"
        )
        run(`git -C $dir add -A`)
        run(
            pipeline(
                `git -C $dir commit -qm hist`;
                stdout = devnull, stderr = devnull
            )
        )
        run(`git -C $dir checkout -q $main`)
        prose = joinpath(dir, "benchmarks.md")
        write(prose, "Narrative.\n")
        dest = joinpath(dir, "src", "benchmarks.md")
        DB.build_benchmark_page(;
            dest = dest, repo = "Org/Pkg.jl",
            package = "Pkg", prose_file = prose, project_root = dir
        )
        out = read(dest, String)
        # The across-the-package summary leads the page, above the per-suite
        # sections.
        summary_pos = findfirst("## Summary", out)
        detail_pos = findfirst("## AD gradients", out)
        @test summary_pos !== nothing
        @test detail_pos !== nothing
        @test first(summary_pos) < first(detail_pos)
        @test occursin("| AD gradients | 2.1 | ↗ | ⚠ reg |", out)
        @test occursin("| Baseline | 0.5 | ↘ | ok |", out)
        @test occursin("| time_to_load | 1.01 | → | ok |", out)
        # The revision-window caption closes the summary section, above the
        # first per-suite section it describes (#305).
        caption_pos = findfirst("Tables below show the most recent", out)
        @test caption_pos !== nothing
        @test first(summary_pos) < first(caption_pos) < first(detail_pos)
        # The per-suite tables are open sections, not a collapsed block.
        @test !occursin("<summary>Per-suite detail</summary>", out)
        # The combined trend plot was generated and embedded.
        png = joinpath(dirname(dest), "overall_trend.png")
        @test isfile(png)
        @test filesize(png) > 0
        @test occursin("![Overall benchmark trend](overall_trend.png)", out)
    end

    @testset "_write_overall_trend_plot: render failure degrades to false" begin
        # Plots loads fine (plenty of comparable data), but the destination
        # is unwritable: `blocker` exists as a regular file, so `mkpath` on
        # a path nested under it throws inside the render `try`. This must
        # hit the render-failure `@warn` branch (not the "Plots missing"
        # `@info` branch) and return `false` without propagating.
        series_by_suite = [("A", [1.0, 2.0]), ("B", [1.0, 0.9])]
        col_labels = ["2024-01-01", "2024-01-02"]
        blocker = joinpath(mktempdir(), "blocker")
        write(blocker, "not a directory")
        bad_dest = joinpath(blocker, "sub", "overall_trend.png")
        @test DB._write_overall_trend_plot(
            bad_dest, col_labels, series_by_suite
        ) == false
        @test !isfile(bad_dest)
    end

    @testset "build_benchmark_page: single revision skips the trend plot" begin
        # Mirrors the existing "renders grouped published history" fixture
        # (one column) -- fewer than two comparable points means nothing to
        # plot, so no `Plots` dependency is touched and no PNG is written.
        dir = mktempdir()
        run(pipeline(`git -C $dir init -q`; stdout = devnull, stderr = devnull))
        run(`git -C $dir config user.email t@t`)
        run(`git -C $dir config user.name t`)
        write(joinpath(dir, "f.txt"), "x")
        run(`git -C $dir add -A`)
        run(
            pipeline(
                `git -C $dir commit -qm init`;
                stdout = devnull, stderr = devnull
            )
        )
        main = strip(read(`git -C $dir rev-parse --abbrev-ref HEAD`, String))
        run(`git -C $dir checkout -q --orphan benchmarks`)
        run(
            pipeline(
                `git -C $dir reset -q --hard`;
                stdout = devnull, stderr = devnull
            )
        )
        hist = joinpath(dir, "history")
        mkpath(hist)
        write(
            joinpath(hist, "table.md"),
            "|   | c1 |\n|:--|:--:|\n| Baseline/allocations | 3.0 |\n"
        )
        run(`git -C $dir add -A`)
        run(
            pipeline(
                `git -C $dir commit -qm hist`;
                stdout = devnull, stderr = devnull
            )
        )
        run(`git -C $dir checkout -q $main`)
        prose = joinpath(dir, "benchmarks.md")
        write(prose, "Narrative.\n")
        dest = joinpath(dir, "src", "benchmarks.md")
        DB.build_benchmark_page(;
            dest = dest, repo = "Org/Pkg.jl",
            package = "Pkg", prose_file = prose, project_root = dir
        )
        out = read(dest, String)
        @test occursin("## Summary", out)
        # Single revision -> no ratios, so a note replaces the all-`n/a`
        # table (#282) rather than a row of `n/a` cells.
        @test occursin("Not enough comparable revisions", out)
        @test !occursin("| Baseline | n/a | → | n/a |", out)
        # No heading on the page is ever empty: the managed intro sits under
        # the page title (#282), and a lead line sits under `## Summary`.
        title_pos = findfirst("# [Performance over time](@id benchmarks)", out)
        intro_pos = findfirst("benchmark suites have moved", out)
        summary_pos = findfirst("## Summary", out)
        lead_pos = findfirst("headline timing across recent revisions", out)
        @test all(!isnothing, (title_pos, intro_pos, summary_pos, lead_pos))
        @test first(title_pos) < first(intro_pos) < first(summary_pos) <
            first(lead_pos)
        @test !isfile(joinpath(dirname(dest), "overall_trend.png"))
        @test !occursin("Overall benchmark trend", out)
    end

    @testset "_write_benchmark_notes: user prose + auto-detected rows" begin
        io = IOBuffer()
        DB._write_benchmark_notes(io, "`slow_path` is skipped: see #123.")
        out = String(take!(io))
        @test occursin("## Skipped & broken benchmarks", out)
        @test occursin("`slow_path` is skipped", out)
        # Auto-detected rows are appended, quoted, comma-joined.
        io2 = IOBuffer()
        DB._write_benchmark_notes(io2, "", ["Baseline/flaky", "time_to_load"])
        out2 = String(take!(io2))
        @test occursin("## Skipped & broken benchmarks", out2)
        @test occursin("`Baseline/flaky`", out2)
        @test occursin("`time_to_load`", out2)
        # Neither prose nor an auto-detection -> nothing rendered at all.
        io3 = IOBuffer()
        DB._write_benchmark_notes(io3, "")
        @test isempty(String(take!(io3)))
        io4 = IOBuffer()
        DB._write_benchmark_notes(io4, "   ")  # blank/whitespace-only prose
        @test isempty(String(take!(io4)))
    end

    @testset "_unparsed_benchmarks: leaf rows with no parseable data" begin
        groups = [
            "AD gradients" => [
                "Enzyme forward" => ["1.0", "2.0"],   # parses fine
                "broken" => ["—", "—"],                # never parses
            ],
            "time_to_load" => [
                "time_to_load" => ["—", "—"],
            ],
        ]
        out = DB._unparsed_benchmarks(groups)
        @test "AD gradients/broken" in out
        @test "time_to_load" in out  # no `/` -> label alone, no suite prefix
        @test "AD gradients/Enzyme forward" ∉ out
    end

    @testset "build_benchmark_page: notes block + auto-detected skip" begin
        dir = mktempdir()
        run(pipeline(`git -C $dir init -q`; stdout = devnull, stderr = devnull))
        run(`git -C $dir config user.email t@t`)
        run(`git -C $dir config user.name t`)
        write(joinpath(dir, "f.txt"), "x")
        run(`git -C $dir add -A`)
        run(
            pipeline(
                `git -C $dir commit -qm init`;
                stdout = devnull, stderr = devnull
            )
        )
        main = strip(read(`git -C $dir rev-parse --abbrev-ref HEAD`, String))
        run(`git -C $dir checkout -q --orphan benchmarks`)
        run(
            pipeline(
                `git -C $dir reset -q --hard`;
                stdout = devnull, stderr = devnull
            )
        )
        hist = joinpath(dir, "history")
        mkpath(hist)
        # One benchmark never parses across either shown revision (a
        # realistic "errored in CI" signature) alongside normal data.
        write(
            joinpath(hist, "table.md"),
            "|   | c1 | c2 |\n|:--|:--:|:--:|\n" *
                "| Baseline/allocations | 1.0 | 1.0 |\n" *
                "| Baseline/broken | — | — |\n"
        )
        run(`git -C $dir add -A`)
        run(
            pipeline(
                `git -C $dir commit -qm hist`;
                stdout = devnull, stderr = devnull
            )
        )
        run(`git -C $dir checkout -q $main`)
        prose = joinpath(dir, "benchmarks.md")
        write(prose, "Narrative.\n")
        notes = joinpath(dir, "benchmarks_notes.md")
        write(
            notes,
            "<!-- guidance -->\n\n`weird_scenario` intentionally excluded.\n"
        )
        dest = joinpath(dir, "src", "benchmarks.md")
        DB.build_benchmark_page(;
            dest = dest, repo = "Org/Pkg.jl",
            package = "Pkg", prose_file = prose, project_root = dir,
            notes_file = notes
        )
        out = read(dest, String)
        @test occursin("## Skipped & broken benchmarks", out)
        @test occursin("`weird_scenario` intentionally excluded.", out)
        @test !occursin("<!-- guidance -->", out)
        # The auto-detected no-data benchmark is appended alongside the
        # hand-written note.
        @test occursin("`Baseline/broken`", out)
        # A missing notes_file degrades gracefully: no section, no error.
        dest2 = joinpath(dir, "src2", "benchmarks.md")
        DB.build_benchmark_page(;
            dest = dest2, repo = "Org/Pkg.jl",
            package = "Pkg", prose_file = prose, project_root = dir,
            notes_file = joinpath(dir, "no_such_file.md")
        )
        out2 = read(dest2, String)
        @test occursin("`Baseline/broken`", out2)  # auto-detection still runs
        @test !occursin("intentionally excluded", out2)
    end

    @testset "_label_empty_leading_header labels a blank first header cell" begin
        # benchpkgtable's leaf-name column has a blank header; label it so a
        # verbatim splice cannot produce an empty anchor id (#204).
        md = "|   | c1 | c2 |\n|:--|:--:|:--:|\n| a/b | 1.0 | 2.0 |\n"
        out = DB._label_empty_leading_header(md)
        @test occursin("| Benchmark | c1 | c2 |", out)
        @test !occursin(r"(?m)^[ \t]*\|[ \t]*\|", out)
        # Only the header (first blank-leading row) is relabelled; the
        # alignment and data rows are untouched.
        @test occursin("|:--|:--:|:--:|", out)
        @test occursin("| a/b | 1.0 | 2.0 |", out)
        @test count("Benchmark", out) == 1
        # A table already carrying a label is left unchanged.
        labelled = "| Suite | c1 |\n|:--|:--:|\n"
        @test DB._label_empty_leading_header(labelled) == labelled
    end

    @testset "build_benchmark_page: verbatim fallback has no empty anchor" begin
        # A published table.md that parses to a header but no data rows takes
        # the verbatim-splice fallback; the spliced table must still carry no
        # empty leading header cell (#204).
        dir = mktempdir()
        run(pipeline(`git -C $dir init -q`; stdout = devnull, stderr = devnull))
        run(`git -C $dir config user.email t@t`)
        run(`git -C $dir config user.name t`)
        write(joinpath(dir, "f.txt"), "x")
        run(`git -C $dir add -A`)
        run(
            pipeline(
                `git -C $dir commit -qm init`;
                stdout = devnull, stderr = devnull
            )
        )
        main = strip(read(`git -C $dir rev-parse --abbrev-ref HEAD`, String))
        run(`git -C $dir checkout -q --orphan benchmarks`)
        run(
            pipeline(
                `git -C $dir reset -q --hard`;
                stdout = devnull, stderr = devnull
            )
        )
        hist = joinpath(dir, "history")
        mkpath(hist)
        # Header + alignment only: no parseable data rows, so the reshaper
        # falls back to splicing the table verbatim.
        write(joinpath(hist, "table.md"), "|   | c1 | c2 |\n|:--|:--:|:--:|\n")
        run(`git -C $dir add -A`)
        run(
            pipeline(
                `git -C $dir commit -qm hist`;
                stdout = devnull, stderr = devnull
            )
        )
        run(`git -C $dir checkout -q $main`)
        prose = joinpath(dir, "benchmarks.md")
        write(prose, "Narrative.\n")
        dest = joinpath(dir, "src", "benchmarks.md")
        DB.build_benchmark_page(;
            dest = dest, repo = "Org/Pkg.jl",
            package = "Pkg", prose_file = prose, project_root = dir
        )
        out = read(dest, String)
        @test occursin("| Benchmark | c1 | c2 |", out)
        @test !occursin(r"(?m)^[ \t]*\|[ \t]*\|", out)
    end

    @testset "api_bindings + build_api_pages split public/private" begin
        public, private = DB.api_bindings(EpiAwarePackageTools)
        @test :scaffold in public
        @test !(:scaffold in private)
        # Every documented binding lands in exactly one bucket.
        @test isempty(intersect(public, private))
        # The module's own docstring is deliberately excluded from this split
        # (#313) -- `build_api_pages` renders it separately, below.
        @test !(:EpiAwarePackageTools in public)
        @test !(:EpiAwarePackageTools in private)
        dir = mktempdir()
        lib = joinpath(dir, "lib")
        DB.build_api_pages(EpiAwarePackageTools, lib)
        pub = read(joinpath(lib, "public.md"), String)
        @test occursin("# [Public Documentation](@id public-api)", pub)
        @test occursin("```@docs", pub)
        @test occursin("EpiAwarePackageTools.scaffold", pub)
        # The module's own docstring is prepended ahead of Contents/Index
        # (#313), not folded into the alphabetical Public API list.
        @test occursin(
            "```@docs\nEpiAwarePackageTools.EpiAwarePackageTools\n```",
            pub
        )
        @test findfirst("EpiAwarePackageTools.EpiAwarePackageTools", pub)[1] <
            findfirst("## Contents", pub)[1]
        intr = read(joinpath(lib, "internals.md"), String)
        @test occursin("# Internal Documentation", intr)
        @test !occursin("@id public-api", intr)
        # Only the public page gets the module's own docstring prepended.
        @test !occursin("EpiAwarePackageTools.EpiAwarePackageTools", intr)
    end

    @testset "_check_index_not_truncated fails on a short copy (#91)" begin
        mktempdir() do dir
            src = joinpath(dir, "index.md")
            write(
                src,
                join(
                    (
                        "# Title", "", "one", "two", "three", "four",
                        "five", "six", "seven", "eight", "nine", "ten",
                    ),
                    "\n"
                )
            )
            built_dir = joinpath(dir, "build", ".documenter")
            mkpath(built_dir)
            # A suspiciously short copy (the #91 failure mode) errors loudly
            # instead of silently shipping a half-built home page.
            write(joinpath(built_dir, "index.md"), "# Title\n\none\ntwo\n")
            @test_throws ErrorException DB._check_index_not_truncated(
                src, built_dir
            )

            # A complete (here: identical) copy is fine.
            cp(src, joinpath(built_dir, "index.md"); force = true)
            @test DB._check_index_not_truncated(src, built_dir) === nothing

            # Documenter's real pipeline only ever ADDS lines (docstring /
            # cross-reference expansion), which must never be flagged.
            write(
                joinpath(built_dir, "index.md"),
                read(src, String) * "\nexpanded content\nmore\n"
            )
            @test DB._check_index_not_truncated(src, built_dir) === nothing
        end
    end

    @testset "_check_index_not_truncated no-ops when nothing to check" begin
        mktempdir() do dir
            # No source index.md yet.
            @test DB._check_index_not_truncated(
                joinpath(dir, "index.md"), joinpath(dir, "build")
            ) === nothing

            # Source exists but the built copy is absent (e.g. a caller that
            # skips the Documenter build entirely).
            src = joinpath(dir, "index.md")
            write(src, "# Title\n")
            @test DB._check_index_not_truncated(
                src, joinpath(dir, "nobuild")
            ) === nothing
        end
    end

    @testset "_documenter loads the real Documenter module" begin
        # Documenter is already a test dependency (for `test_doctest`), so
        # this is cheap and exercises the lazy-load wrapper for real.
        Documenter = DB._documenter()
        @test Documenter isa Module
        @test nameof(Documenter) == :Documenter
    end

    @testset "_write_tutorial_stubs writes each stub, no-ops when empty" begin
        mktempdir() do dir
            tdir = joinpath(dir, "tutorials")
            DB._write_tutorial_stubs(
                tdir, ["a.md" => "# A", "b.md" => "# B"]
            )
            @test isfile(joinpath(tdir, "a.md"))
            @test isfile(joinpath(tdir, "b.md"))
            a = read(joinpath(tdir, "a.md"), String)
            @test occursin("# A", a)
            @test occursin("fast documentation", a)

            # Empty stubs: no directory created, no error.
            empty_dir = joinpath(dir, "untouched")
            DB._write_tutorial_stubs(empty_dir, Pair{String, String}[])
            @test !isdir(empty_dir)
        end
    end

    @testset "_write_tutorial_stubs keeps the source's section headings" begin
        mktempdir() do dir
            tdir = mkpath(joinpath(dir, "tutorials"))
            write(
                joinpath(tdir, "a.jl"),
                """
                # # [A](@id a)

                ## a code comment, not a heading
                x = 1

                # ## Fitting the model

                md\"\"\"
                ### [Choosing](@id choosing)

                ```
                ## inside a fence
                ```
                \"\"\"

                # ## [Retitled below](@id kept)
                """
            )
            stub = "# [A](@id a)\n\n## [Kept](@id kept)"
            DB._write_tutorial_stubs(tdir, ["a.md" => stub])
            out = read(joinpath(tdir, "a.md"), String)
            @test occursin("\n## Fitting the model\n", out)
            @test occursin("\n### [Choosing](@id choosing)\n", out)
            @test count("(@id a)", out) == 1
            @test count("(@id kept)", out) == 1
            @test !occursin("code comment", out)
            @test !occursin("inside a fence", out)
            @test !occursin("x = 1", out)
        end
    end

    @testset "_render_tutorials: skip_notebooks stubs only heavy" begin
        # Calls the exact `build_docs` tutorial step (`_render_tutorials`)
        # directly, rather than the full makedocs pipeline: under
        # `skip_notebooks`, light tutorials still run through
        # `_process_tutorials` (executed in-process by Literate), and only
        # heavy tutorials fall back to `_write_tutorial_stubs`.
        mktempdir() do dir
            docs_dir = joinpath(dir, "docs")
            tutorials_dir = joinpath(docs_dir, "src", "tutorials")
            mkpath(tutorials_dir)
            write(
                joinpath(tutorials_dir, "light.jl"),
                """
                # # A light tutorial

                x = 1 + 1
                """
            )

            light = ["light.jl"]
            heavy = ["heavy.jl"]
            stubs = Pair{String, String}[
                "light.md" => "# A light tutorial",
                "heavy.md" => "# A heavy tutorial",
            ]

            DB._render_tutorials(
                docs_dir, tutorials_dir, true, light, heavy,
                stubs
            )

            light_out = read(joinpath(tutorials_dir, "light.md"), String)
            heavy_out = read(joinpath(tutorials_dir, "heavy.md"), String)

            # Light tutorial went through Literate: real content, not a stub.
            @test occursin("x = 1 + 1", light_out)
            @test occursin("```@example", light_out)
            @test !occursin("fast documentation", light_out)

            # Heavy tutorial is the bare heading stub, never Literate-run.
            @test occursin("# A heavy tutorial", heavy_out)
            @test occursin("fast documentation", heavy_out)
            @test !occursin("x = 1 + 1", heavy_out)
        end
    end

    @testset "_render_tutorials: !skip_notebooks delegates through" begin
        # With skip_notebooks=false, no stubbing/filtering happens at all —
        # `_render_tutorials` is a thin pass-through to `_process_tutorials`.
        # `heavy` is empty here so the (separately tested) subprocess runner
        # path is not exercised by this call.
        mktempdir() do dir
            docs_dir = joinpath(dir, "docs")
            tutorials_dir = joinpath(docs_dir, "src", "tutorials")
            mkpath(tutorials_dir)
            write(
                joinpath(tutorials_dir, "light.jl"),
                """
                # # A light tutorial

                x = 1 + 1
                """
            )

            DB._render_tutorials(
                docs_dir, tutorials_dir, false,
                ["light.jl"], String[], Pair{String, String}[]
            )

            light_out = read(joinpath(tutorials_dir, "light.md"), String)
            @test occursin("x = 1 + 1", light_out)
            @test !occursin("fast documentation", light_out)
        end
    end

    @testset "_render_tutorials: force_stub stubs named heavy tutorials" begin
        # `force_stub` stubs the named heavy tutorials independent of
        # `skip_notebooks` — here under `!skip_notebooks`, where every other
        # heavy tutorial would otherwise execute for real. `heavy` is
        # entirely force-stubbed in this call, so no subprocess is spawned
        # (a heavy tutorial NOT force-stubbed still executes via
        # `_process_tutorials`'s subprocess path — not re-exercised here, per
        # the kit's stated test philosophy: that pipeline is
        # integration-tested by each package's own docs build).
        mktempdir() do dir
            docs_dir = joinpath(dir, "docs")
            tutorials_dir = joinpath(docs_dir, "src", "tutorials")
            mkpath(tutorials_dir)
            write(
                joinpath(tutorials_dir, "light.jl"),
                """
                # # A light tutorial

                x = 1 + 1
                """
            )

            stubs = Pair{String, String}[
                "light.md" => "# A light tutorial",
                "heavy.md" => "# A heavy tutorial",
            ]

            DB._render_tutorials(
                docs_dir, tutorials_dir, false, ["light.jl"],
                ["heavy.jl"], stubs; force_stub = ["heavy.jl"]
            )

            light_out = read(joinpath(tutorials_dir, "light.md"), String)
            heavy_out = read(joinpath(tutorials_dir, "heavy.md"), String)

            # Light still renders for real; force-stubbed heavy never runs.
            @test occursin("x = 1 + 1", light_out)
            @test occursin("# A heavy tutorial", heavy_out)
            # A deployed page must not mention build modes or `task`.
            @test !occursin("fast documentation", heavy_out)
            @test !occursin("task docs", heavy_out)
            @test occursin("not yet available", heavy_out)
        end
    end

    @testset "_tutorial_md_name(s) map .jl sources to Literate .md output" begin
        @test DB._tutorial_md_name("ad-backends.jl") == "ad-backends.md"
        @test DB._tutorial_md_name("composer-toolkit.jl") ==
            "composer-toolkit.md"
        @test DB._tutorial_md_names(["a.jl", "b.jl"]) ==
            Set(["a.md", "b.md"])
    end

    @testset "_copy_tutorial_data copies data/*-data dirs, skips others" begin
        mktempdir() do dir
            src_root = joinpath(dir, "src")
            build_root = joinpath(dir, "build")
            mkpath(joinpath(src_root, "tutorials", "data"))
            write(
                joinpath(src_root, "tutorials", "data", "sample.csv"),
                "a,b\n1,2\n"
            )
            mkpath(joinpath(src_root, "tutorials", "other-data"))
            write(joinpath(src_root, "tutorials", "other-data", "x.txt"), "x")
            mkpath(joinpath(src_root, "tutorials", "not-data-dir"))
            write(
                joinpath(src_root, "tutorials", "not-data-dir", "y.txt"),
                "y"
            )

            DB._copy_tutorial_data(src_root, build_root)

            @test isfile(
                joinpath(build_root, "tutorials", "data", "sample.csv")
            )
            @test isfile(
                joinpath(build_root, "tutorials", "other-data", "x.txt")
            )
            @test !isdir(
                joinpath(build_root, "tutorials", "not-data-dir")
            )
        end
    end
end

@testitem "api_bindings covers re-exports + public-only (#160)" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    # A dependency owning the docstrings, and a package that re-exports part
    # of that surface and declares its own public-but-unexported binding —
    # the shape that produced broken @refs (EpiAware/ComposedDistributions#72).
    module Dep
    export owned_reexport
    "owned_reexport docstring"
    owned_reexport
    owned_reexport(x) = x
    "dep_public docstring"
    dep_public
    dep_public(x) = x
    end

    # `public` is a Julia >=1.11 parse feature, so build the fixture module from
    # a string (parsed only at eval time) and drop the `public` lines on older
    # Julia — otherwise the whole testitem is a parse error on lts (1.10). The
    # re-export / native / internal cases run on every version; the public-only
    # binding is asserted only where `public` parses.
    _pub(name) = VERSION >= v"1.11" ? "public $name" : ""
    Base.include_string(
        @__MODULE__, """
        module Pkg160
        using ..Dep: owned_reexport, dep_public
        export owned_reexport            # re-export a dep-owned binding
        $(_pub("dep_public"))            # surface a dep-owned binding as public (>=1.11)
        "native docstring"
        native
        native() = 1
        export native
        "guts docstring"
        guts
        guts() = 2                       # documented, unexported -> internal
        undoc_public() = 3               # public but carries no docstring
        $(_pub("undoc_public"))          # -> must be dropped from @docs (>=1.11)
        end
        """
    )

    pubs, privs = DB.api_bindings(Pkg160)
    # Re-exported and native bindings now appear in the public API (were
    # missed).
    @test :owned_reexport in pubs
    @test :native in pubs
    # Documented-but-unexported bindings stay internal.
    @test :guts in privs
    # A public name with no resolvable docstring is dropped (keeps @docs safe).
    @test !(:undoc_public in pubs)
    @test !(:undoc_public in privs)
    @test isempty(intersect(pubs, privs))
    if VERSION >= v"1.11"
        # A public-but-unexported dep-owned binding surfaces only where `public`
        # parses (>=1.11).
        @test :dep_public in pubs
    end

    # The rendered @docs block lists the re-exported binding, so its @ref
    # resolves instead of producing a broken link.
    dir = mktempdir()
    lib = joinpath(dir, "lib")
    DB.build_api_pages(Pkg160, lib)
    pub = read(joinpath(lib, "public.md"), String)
    @test occursin("Pkg160.owned_reexport", pub)
    if VERSION >= v"1.11"
        # `dep_public` is only public where the `public` keyword parses
        # (>=1.11), so it appears as a documented public binding on the API page
        # only there.
        @test occursin("Pkg160.dep_public", pub)
    end
end

@testitem "re-exports resolve without checkdocs flooding (#175)" begin
    using Test
    using Documenter
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild
    # `Logging` is not a declared test dep; its API lives in `Base.CoreLogging`
    # (always loadable), and `TestLogger` comes from `Test`.
    const CL = Base.CoreLogging

    # A dependency that owns docstrings, one of which (`dep_only`) the package
    # never surfaces, and a package re-exporting part of the dep (the
    # ComposedDistributions <- ConvolvedDistributions shape from #175).
    module Dep175
    export owned_reexport
    "owned_reexport docstring"
    owned_reexport
    owned_reexport(x) = x
    "dep_only docstring — documented in the dep, never surfaced by the pkg"
    dep_only
    dep_only(x) = x
    end

    # Re-export a dep-owned binding: its docstring stays in `Dep175`, so
    # resolving the pkg's `@docs` entry for it needs `Dep175` in makedocs'
    # `modules` — the crux of #175. (No `public` keyword here, so the fixture
    # parses on lts (1.10) as a plain module.)
    module Pkg175
    using ..Dep175: owned_reexport
    export owned_reexport
    "native docstring"
    native
    native() = 1
    export native
    end

    # Auto-discovery finds the dep as the owner of the re-exported docstring,
    # and never lists the package itself.
    owners = DB.api_owning_modules(Pkg175)
    @test Dep175 in owners
    @test !(Pkg175 in owners)
    # Same-package submodules are already reachable from `mod`, so they are not
    # reported as external owners. Otherwise a package that re-exports from its
    # own submodule (as the kit does from `DocsBuild`) would needlessly flip its
    # own checkdocs off. The kit re-exports `build_docs` from `DocsBuild`.
    @test isempty(DB.api_owning_modules(EpiAwarePackageTools))

    # Mirror build_docs' module widening + checkdocs scoping so the test guards
    # the exact resolution/completeness behaviour makedocs runs with.
    doc_modules = Module[Pkg175]
    append!(doc_modules, collect(owners))
    checkdocs = length(doc_modules) > 1 ? :none : :all
    @test checkdocs === :none

    # Build the API pages (the @docs blocks listing the re-export) and run a
    # real makedocs pass, collecting its warnings.
    function makedocs_warnings(modules; checkdocs = :all)
        dir = mktempdir()
        src = joinpath(dir, "src")
        DB.build_api_pages(Pkg175, joinpath(src, "lib"))
        write(joinpath(src, "index.md"), "# Home\n\nHome.\n")
        pages = [
            "Home" => "index.md",
            "Public" => "lib/public.md", "Internals" => "lib/internals.md",
        ]
        logger = Test.TestLogger(; min_level = CL.Debug)
        CL.with_logger(logger) do
            Documenter.makedocs(;
                root = dir, sitename = "Pkg175",
                modules = modules, pages = pages, remotes = nothing,
                doctest = false, warnonly = true, checkdocs = checkdocs,
                format = Documenter.HTML()
            )
        end
        return [
            string(r.message) for r in logger.logs
                if r.level >= CL.Warn
        ]
    end

    nodocs(msgs) = count(m -> occursin("no docs found", m), msgs)
    missingdocs(msgs) = count(
        m -> occursin("not included in the manual", m), msgs
    )

    # Control: the un-widened build reproduces the #175 bug — the re-exported
    # @docs entry raises "no docs found" (a broken @ref in the built HTML).
    narrow = makedocs_warnings(Module[Pkg175])
    @test nodocs(narrow) > 0

    # The fix: widening resolution to the owning modules resolves the re-export
    # (no "no docs found")...
    widened = makedocs_warnings(doc_modules; checkdocs = checkdocs)
    @test nodocs(widened) == 0
    # ...and disabling the (redundant) completeness check keeps the package off
    # the hook for the dependency's own missing docstring (`Dep175.dep_only`).
    @test missingdocs(widened) == 0

    # Guard the scoping decision: widening *without* the checkdocs relaxation
    # would flood the package's log with the dependency's own hygiene — the
    # exact failure the :none scoping prevents.
    widened_checked = makedocs_warnings(doc_modules; checkdocs = :all)
    @test nodocs(widened_checked) == 0
    @test any(m -> occursin("Dep175.dep_only", m), widened_checked)
end

@testitem "module's own docstring counted by checkdocs :all (#313)" begin
    using Test
    using Documenter
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild
    const CL = Base.CoreLogging

    # A package with no re-exports (so `build_docs` keeps the default `:all`
    # checkdocs) whose own `module Pkg313 ... end` line carries a docstring --
    # the shape #313 reported: `api_bindings` deliberately never lists the
    # module's own docstring (its `v === nameof(mod) && continue`), so before
    # the fix nothing ever put it in a `@docs` block and a `:all` scan always
    # flagged it, however tidy the rest of the docs were.
    @doc raw"""
    Pkg313 docstring.
    """
    module Pkg313
    "native docstring"
    native
    native() = 1
    export native
    end

    # The module's own docstring is rendered -- prepended to `public.md`,
    # ahead of Contents/Index -- so a visitor actually gets to read it.
    dir = mktempdir()
    src = joinpath(dir, "src")
    DB.build_api_pages(Pkg313, joinpath(src, "lib"))
    pub = read(joinpath(src, "lib", "public.md"), String)
    # `Pkg313` is nested inside this testitem's anonymous evaluation module,
    # so the emitted entry carries that full prefix (`string(mod)`); a real
    # top-level package gets the bare `Pkg.Pkg` form.
    @test occursin("```@docs\n$(Pkg313).Pkg313\n```", pub)

    # And it counts towards a real `:all` completeness scan: no
    # "not included in the manual" warning for a package with nothing else
    # missing.
    write(joinpath(src, "index.md"), "# Home\n\nHome.\n")
    pages = [
        "Home" => "index.md",
        "Public" => "lib/public.md", "Internals" => "lib/internals.md",
    ]
    logger = Test.TestLogger(; min_level = CL.Debug)
    CL.with_logger(logger) do
        Documenter.makedocs(;
            root = dir, sitename = "Pkg313",
            modules = Module[Pkg313], pages = pages, remotes = nothing,
            doctest = false, warnonly = true, checkdocs = :all,
            format = Documenter.HTML()
        )
    end
    msgs = [string(r.message) for r in logger.logs if r.level >= CL.Warn]
    @test !any(m -> occursin("not included in the manual", m), msgs)
end

@testitem "benchmark history table reshaping (#193)" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    # A representative `table.md` matching benchpkgtable's real output: an empty
    # first (name) column header, truncated commit-hash column headers, and
    # slash-path leaf-benchmark row names spanning several suites.
    tbl = """
    |                                   | aaaa1111...  | bbbb2222...  |
    |:----------------------------------|:------------:|:------------:|
    | AD gradients/Enzyme forward       | 1.0          | 1.2          |
    | AD gradients/ForwardDiff          | 2.0          | 1.9          |
    | Baseline/allocations              | 3.0          | 3.0          |
    | time_to_load                      | 4.0          | 4.1          |
    """

    @testset "_parse_pipe_table / _history_table_parts" begin
        cols, entries = DB._history_table_parts(tbl)
        # The alignment row is dropped; the two hash columns survive.
        @test cols == ["aaaa1111...", "bbbb2222..."]
        # One entry per leaf benchmark, name => values.
        @test length(entries) == 4
        @test entries[1] == ("AD gradients/Enzyme forward" => ["1.0", "1.2"])
        @test entries[end] == ("time_to_load" => ["4.0", "4.1"])
    end

    @testset "_cap_columns keeps the most recent n" begin
        cols, entries = DB._history_table_parts(tbl)
        capped_cols, capped = DB._cap_columns(cols, entries, 1)
        # Only the newest (rightmost) column is retained.
        @test capped_cols == ["bbbb2222..."]
        @test capped[1] == ("AD gradients/Enzyme forward" => ["1.2"])
        # n >= column count is a no-op.
        @test DB._cap_columns(cols, entries, 5) == (cols, entries)
    end

    @testset "_group_rows_by_suite groups + strips the prefix" begin
        _, entries = DB._history_table_parts(tbl)
        groups = DB._group_rows_by_suite(entries)
        suites = first.(groups)
        # First-seen suite order, one group per first `/`-segment.
        @test suites == ["AD gradients", "Baseline", "time_to_load"]
        adrows = groups[1].second
        # The suite prefix is stripped from each row label.
        @test first.(adrows) == ["Enzyme forward", "ForwardDiff"]
        # A name with no `/` forms its own single-row suite (label == name).
        @test groups[3].second == ["time_to_load" => ["4.0", "4.1"]]
    end

    @testset "_render_ratio_table: grouped, capped, all suites" begin
        io = IOBuffer()
        # `project_root` here is not a git repo, so the hash columns stay as-is
        # (date relabelling is exercised in the git-backed page test).
        DB._render_ratio_table(
            io, tbl, mktempdir(); last_n = 5,
            suites = String[]
        )
        out = String(take!(io))
        @test occursin("### AD gradients", out)
        @test occursin("### Baseline", out)
        @test occursin("### time_to_load", out)
        @test occursin("| Enzyme forward | 1.0 | 1.2 |", out)
        # The flat slash-path is not spliced verbatim.
        @test !occursin("AD gradients/Enzyme forward", out)
    end

    @testset "_render_ratio_table: history_suites filter" begin
        io = IOBuffer()
        DB._render_ratio_table(
            io, tbl, mktempdir(); last_n = 5,
            suites = ["AD gradients"]
        )
        out = String(take!(io))
        @test occursin("### AD gradients", out)
        @test !occursin("### Baseline", out)
        @test !occursin("allocations", out)
    end

    @testset "_render_ratio_table: unparseable table spliced verbatim" begin
        io = IOBuffer()
        DB._render_ratio_table(io, "not a table at all", mktempdir())
        @test occursin("not a table at all", String(take!(io)))
    end
end

@testitem "benchmark history: stacked timing+allocation tables (#204)" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    # benchpkgtable's real `--mode time,memory` output: TWO stacked pipe
    # tables (timings, then allocations), separated by a blank line, each
    # with its own header row whose leading (benchmark-name) cell is empty.
    # Parsed as one table, the second header row becomes a data row named
    # "", which groups into a phantom empty-named suite and renders as a
    # bare `### ` heading — an anchored header with an empty anchor id,
    # which aborts the DocumenterVitepress deploy build (#204).
    tbl = """
    |                             | aaaa1111...  | bbbb2222...  |
    |:----------------------------|:------------:|:------------:|
    | AD gradients/Enzyme forward | 10.3 ± 0.1 μs | 10.5 ± 0.2 μs |
    | Composition/compose         | 2.0 ms       | 1.9 ms       |
    | time_to_load                | 0.865 s      | 0.870 s      |

    |                             | aaaa1111...  | bbbb2222...  |
    |:----------------------------|:------------:|:------------:|
    | AD gradients/Enzyme forward | 24 allocs: 1.3 kB | 24 allocs: 1.3 kB |
    | Composition/compose         | 10 allocs: 500 B | 10 allocs: 500 B |
    | time_to_load                | 3 allocs: 100 B | 3 allocs: 100 B |
    """

    @testset "the second table's header is not parsed as a data row" begin
        cols, entries = DB._history_table_parts(tbl)
        @test cols == ["aaaa1111...", "bbbb2222..."]
        # No entry may carry an empty name: that is the leaked header row.
        @test !any(isempty(first(e)) for e in entries)
        # Both tables' data rows survive (timings AND allocations).
        @test length(entries) == 6
        @test any(e -> occursin("allocs", first(last(e))), entries)
    end

    @testset "no empty-named suite reaches the rendered page" begin
        _, entries = DB._history_table_parts(tbl)
        groups = DB._group_rows_by_suite(entries)
        @test !any(isempty(first(g)) for g in groups)
        @test first.(groups) == ["AD gradients", "Composition", "time_to_load"]
    end

    @testset "_render_ratio_table emits no empty heading" begin
        io = IOBuffer()
        DB._render_ratio_table(
            io, tbl, mktempdir(); last_n = 5,
            suites = String[]
        )
        out = String(take!(io))
        # A heading with no title is the empty-anchor node that kills the
        # deploy build; there must be none.
        @test !any(!isnothing(match(r"^#+\s*$", ln)) for ln in split(out, '\n'))
        @test occursin("### AD gradients", out)
        @test occursin("### Composition", out)
    end

    @testset "_group_rows_by_suite drops an empty-named row defensively" begin
        # Belt and braces: whatever the input, no empty-named suite is formed.
        groups = DB._group_rows_by_suite(["" => ["x"], "A/b" => ["1"]])
        @test first.(groups) == ["A"]
    end

    @testset "the overall summary carries no empty-named row" begin
        io = IOBuffer()
        DB._render_benchmark_overview(
            io, tbl, mktempdir(), String[],
            "EpiAware/Example.jl"; last_n = 5
        )
        out = String(take!(io))
        @test !any(!isnothing(match(r"^#+\s*$", ln)) for ln in split(out, '\n'))
        # The phantom suite previously showed up as an empty `|  | n/a |` row.
        @test !occursin(r"(?m)^\|\s*\|\s*n/a", out)
    end
end

@testitem "benchmark history: timing and allocation rows stay separate (#231)" begin
    using Test
    using Statistics
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    # benchpkgtable's `--mode time,memory` output: a timing table stacked on
    # an allocation table. Before #231 both tables' rows were concatenated
    # into ONE flat suite, so each leaf appeared twice (once timing, once
    # allocation) with no indication which was which, and the headline
    # summary median folded microsecond timings together with allocation
    # COUNTS (`24 allocs: ...` parses to its leading `24`).
    time_only = """
    |                             | aaaa1111...  | bbbb2222...  |
    |:----------------------------|:------------:|:------------:|
    | AD gradients/Enzyme forward | 10.3 ± 0.1 μs | 10.5 ± 0.2 μs |
    | AD gradients/ForwardDiff    | 20.0 μs      | 30.0 μs      |
    | Composition/compose         | 2.0 ms       | 1.9 ms       |
    | time_to_load                | 0.865 s      | 0.870 s      |
    """
    memory = """
    |                             | aaaa1111...  | bbbb2222...  |
    |:----------------------------|:------------:|:------------:|
    | AD gradients/Enzyme forward | 24 allocs: 1.3 kB | 24 allocs: 1.3 kB |
    | AD gradients/ForwardDiff    | 40 allocs: 2.6 kB | 40 allocs: 2.6 kB |
    | Composition/compose         | 10 allocs: 500 B | 10 allocs: 500 B |
    | time_to_load                | 3 allocs: 100 B | 3 allocs: 100 B |
    """
    stacked = time_only * "\n" * memory

    @testset "_looks_like_memory / _block_metric classify by cell content" begin
        @test DB._looks_like_memory("24 allocs: 1.3 kB")
        @test DB._looks_like_memory("500 B")
        @test DB._looks_like_memory("1.30 KiB")
        @test !DB._looks_like_memory("10.3 ± 0.1 μs")
        @test !DB._looks_like_memory("0.865 s")
        @test DB._block_metric(["a" => ["24 allocs: 1.3 kB"]]) == "Memory"
        @test DB._block_metric(["a" => ["2.0 ms"]]) == "Time"
        # An all-blank block defaults to the headline metric.
        @test DB._block_metric(["a" => ["", ""]]) == "Time"
    end

    @testset "_history_metric_blocks splits Time and Memory" begin
        cols, blocks = DB._history_metric_blocks(stacked)
        @test cols == ["aaaa1111...", "bbbb2222..."]
        @test first.(blocks) == ["Time", "Memory"]
        # Each block keeps its own 4 data rows, with no cross-contamination.
        @test length(blocks[1].second) == 4
        @test length(blocks[2].second) == 4
        @test all(!occursin("alloc", first(v)) for (_, v) in blocks[1].second)
        @test all(occursin("alloc", first(v)) for (_, v) in blocks[2].second)
        # A single (timing-only) table collapses to one "Time" block.
        @test first.(DB._history_metric_blocks(time_only)[2]) == ["Time"]
    end

    @testset "no duplicate leaf labels within a rendered suite" begin
        io = IOBuffer()
        DB._render_ratio_table(io, stacked, mktempdir(); last_n = 5)
        out = String(take!(io))
        # One suite heading, both metric sub-tables nested beneath it.
        @test occursin("### AD gradients", out)
        @test occursin("#### Time", out)
        @test occursin("#### Memory", out)
        # `Enzyme forward` appears once per metric sub-table (Time + Memory),
        # never as an ambiguous pair of rows inside a single table.
        @test count(
            l -> startswith(strip(l), "| Enzyme forward |"),
            split(out, '\n')
        ) == 2
        # No emitted heading is empty (the #204 empty-anchor guard still holds).
        @test !any(!isnothing(match(r"^#+\s*$", ln)) for ln in split(out, '\n'))
    end

    @testset "summary ratio is computed from timings only" begin
        # The headline (summary/plot) series must be identical with or without
        # the allocation table: the allocation rows never touch it.
        _, mg_stacked = DB._reshape_history_metrics(stacked, mktempdir())
        _, mg_time = DB._reshape_history_metrics(time_only, mktempdir())
        s_stacked = DB._suite_ratio_series_by_group(
            DB._headline_groups(mg_stacked), 2
        )
        s_time = DB._suite_ratio_series_by_group(
            DB._headline_groups(mg_time), 2
        )
        @test s_stacked == s_time
        # Concretely: the AD gradients column-1 median is the TIMING median
        # (median(10.3, 20.0) = 15.15), not the old mixed-unit
        # median(10.3, 20.0, 24, 40).
        ad = DB._headline_groups(mg_stacked)[1]
        @test ad.first == "AD gradients"
        @test DB._suite_column_medians(ad.second, 2)[1] ==
            Statistics.median([10.3, 20.0])
    end

    @testset "a real slowdown is flagged, not masked by alloc counts" begin
        # The headline consequence of the bug, at the Status level: a 2x
        # slowdown alongside an unchanged allocation row whose leading number
        # (2400) dwarfs the timings. Merged into one suite, the median ratio
        # comes out 1.0 and the page reports `ok` for a doubling in runtime.
        masking = """
        |                             | aaaa1111... | bbbb2222... |
        |:----------------------------|:-----------:|:-----------:|
        | AD gradients/Enzyme forward | 10.3 ms     | 20.6 ms     |

        |                             | aaaa1111...         | bbbb2222...         |
        |:----------------------------|:-------------------:|:-------------------:|
        | AD gradients/Enzyme forward | 2400 allocs: 1.3 kB | 2400 allocs: 1.3 kB |
        """
        io = IOBuffer()
        DB._render_benchmark_overview(
            io, masking, mktempdir(), String[],
            "EpiAware/Example.jl"; last_n = 5, regression_threshold = 1.1
        )
        summary = first(split(String(take!(io)), "<details>"))
        # The ratio is the timing ratio (20.6 / 10.3 == 2.0) and the suite is
        # flagged as a regression — not diluted to 1.0 / `ok`.
        @test occursin("| AD gradients | 2.0 |", summary)
        @test occursin("⚠ reg", summary)
        @test !occursin("| AD gradients | 1.0 |", summary)
    end

    @testset "an all-blank second block is dropped, not merged" begin
        # A block with no measurements has no metric to detect: it would
        # default to `Time`, merge into the timing block, and add a blank
        # duplicate row plus a spurious no-data note.
        blank = """
        |                             | aaaa1111... | bbbb2222... |
        |:----------------------------|:-----------:|:-----------:|
        | AD gradients/Enzyme forward | 10.3 ms     | 20.6 ms     |

        |                             | aaaa1111... | bbbb2222... |
        |:----------------------------|:-----------:|:-----------:|
        | AD gradients/Enzyme forward |             |             |
        """
        _, blocks = DB._history_metric_blocks(blank)
        @test length(blocks) == 1
        @test blocks[1].first == "Time"
        @test length(blocks[1].second) == 1
    end
end

@testitem "benchmarks branch fetched via explicit refspec (#192)" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    mktempdir() do root
        origin = joinpath(root, "origin.git")
        work = joinpath(root, "work")
        clone = joinpath(root, "clone")
        q = (; stdout = devnull, stderr = devnull)
        run(pipeline(`git init -q --bare $origin`; q...))
        run(pipeline(`git init -q $work`; q...))
        run(`git -C $work config user.email t@t`)
        run(`git -C $work config user.name t`)
        write(joinpath(work, "f"), "x")
        run(`git -C $work add -A`)
        run(pipeline(`git -C $work commit -qm init`; q...))
        run(`git -C $work branch -M main`)
        run(`git -C $work checkout -q --orphan benchmarks`)
        run(pipeline(`git -C $work reset -q --hard`; q...))
        mkpath(joinpath(work, "history"))
        write(
            joinpath(work, "history", "table.md"),
            "|  | c1 |\n|:-|:-:|\n| a/b | 1 |\n"
        )
        run(`git -C $work add -A`)
        run(pipeline(`git -C $work commit -qm hist`; q...))
        run(`git -C $work checkout -q main`)
        run(`git -C $work remote add origin $origin`)
        run(pipeline(`git -C $work push -q origin main benchmarks`; q...))

        # A single-branch clone tracking only `main` — the CI docs checkout
        # shape. `origin/benchmarks` is absent until an explicit fetch.
        clone_main = `git clone -q --single-branch --branch main $origin $clone`
        run(pipeline(clone_main; q...))
        @test DB._benchmarks_ref(clone; fetch = false) === nothing
        # The refspec fetch creates the `origin/benchmarks` tracking ref so the
        # lookup resolves it. A bare `git fetch origin benchmarks` (the old
        # behaviour) would only populate FETCH_HEAD and still return nothing —
        # the #192 failure that blanked the deployed history page.
        @test DB._benchmarks_ref(clone; fetch = true) == "origin/benchmarks"
        @test !isempty(DB._history_files(clone, "origin/benchmarks"))
    end
end

@testitem "api_remotes maps owning modules to source remotes (#190)" begin
    using Test
    using Documenter
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    @testset "_github_org_repo parses the GitHub URL forms" begin
        @test DB._github_org_repo(
            "https://github.com/EpiAware/ConvolvedDistributions.jl.git"
        ) ==
            ("EpiAware", "ConvolvedDistributions.jl")
        @test DB._github_org_repo(
            "https://github.com/EpiAware/ConvolvedDistributions.jl"
        ) ==
            ("EpiAware", "ConvolvedDistributions.jl")
        @test DB._github_org_repo(
            "git@github.com:EpiAware/ConvolvedDistributions.jl.git"
        ) ==
            ("EpiAware", "ConvolvedDistributions.jl")
        # Non-GitHub hosts have no GitHub remote to derive.
        @test DB._github_org_repo(
            "https://gitlab.com/x/Y.jl.git"
        ) === nothing
        @test DB._github_org_repo("") === nothing
    end

    @testset "_remote_spec picks the revision, else the version tag" begin
        url = "https://github.com/EpiAware/ConvolvedDistributions.jl.git"
        # A git-tracked dependency links against the tracked revision.
        @test DB._remote_spec(url, "main", v"0.1.0") ==
            ("EpiAware", "ConvolvedDistributions.jl", "main")
        # With no revision, the installed version's tag names a tagged tree.
        @test DB._remote_spec(url, nothing, v"0.1.0") ==
            ("EpiAware", "ConvolvedDistributions.jl", "v0.1.0")
        # Nothing derivable without a URL, a ref, or a GitHub host.
        @test DB._remote_spec(url, nothing, nothing) === nothing
        @test DB._remote_spec(nothing, "main", v"0.1.0") === nothing
        @test DB._remote_spec("https://gitlab.com/x/Y.jl", "main", v"0.1.0") ===
            nothing
    end

    @testset "api_remotes: extra_remotes escape hatch" begin
        dir = mktempdir()
        # An "Org/Repo.jl" string is expanded into a GitHub remote...
        remotes = DB.api_remotes(
            Module[]; extra_remotes = Dict(
                dir => "Org/Repo.jl"
            )
        )
        remote, ref = remotes[realpath(dir)]
        @test remote == Documenter.Remotes.GitHub("Org", "Repo.jl")
        @test ref == "main"
        # ...and an explicit Documenter remote/ref pair passes straight through.
        explicit = (Documenter.Remotes.GitHub("Org", "Other.jl"), "v1.2.3")
        remotes = DB.api_remotes(
            Module[]; extra_remotes = Dict(
                dir => explicit
            )
        )
        @test remotes[realpath(dir)] == explicit
    end

    @testset "api_remotes: skips modules with no derivable remote" begin
        # The kit is `develop`ed in its own test environment: its source tree is
        # a git checkout Documenter resolves by itself, so no remote is added.
        @test isempty(DB.api_remotes([EpiAwarePackageTools]))
        # A module with no package directory (Base) is skipped, not an error.
        @test isempty(DB.api_remotes([Base]))
    end
end

@testitem "empty-anchor inventory guard (#232)" begin
    using Test

    # DocumenterVitepress' writer pushes an inventory entry for every anchored
    # header, and `DocInventories.InventoryItem` rejects an empty `name`, so a
    # header with an empty anchor id (e.g. from a third-party docstring
    # rendered through the widened `modules` list) aborts the whole docs
    # build. The kit installs a warn-and-skip guard before `makedocs`.
    #
    # The guard mutates process-global state (DocumenterVitepress' method
    # table), and the "unguarded writer aborts" assertion below only holds
    # while nothing else in the process has patched it. So the whole scenario
    # runs in a fresh subprocess, which reports its observations as `key=value`
    # lines that the assertions here read back; no test-item ordering can
    # perturb it, and nothing leaks into the rest of the suite.
    script = """
    using Test
    using EpiAwarePackageTools
    DB = EpiAwarePackageTools.DocsBuild
    Documenter = DB._documenter()
    DocumenterVitepress = DB._vitepress()

    println("version=", pkgversion(DocumenterVitepress))
    aborts = DB._empty_anchor_aborts(Documenter, DocumenterVitepress)
    println("aborts=", aborts)
    patched = DB._guard_empty_anchors()
    println("patched=", patched)

    # A writer that still aborts but is newer than the shim's bound is left
    # unpatched on purpose, so every probe below would throw the very
    # ArgumentError the guard exists to prevent — taking the whole subprocess
    # down and reporting it as an opaque `failed process`. Stop here instead and
    # let the assertions name the actual problem: the bound needs refreshing.
    if aborts && !patched
        println("stale_bound=true")
        exit(0)
    end

    # An empty anchor id now warns (naming the page and the heading) and skips
    # the inventory entry instead of throwing.
    logs, (out, items) = Test.collect_test_logs() do
        DB._anchor_probe_render(Documenter, DocumenterVitepress;
            id = "", heading = "Culprit heading")
    end
    warns = filter(l -> l.level == Base.CoreLogging.Warn, logs)
    println("empty_items=", length(items))
    println("empty_out=", occursin("Culprit heading", out))
    println("empty_warns=", length(warns))
    if length(warns) == 1
        kw = Dict(warns[1].kwargs)
        println("warn_msg=", warns[1].message)
        println("warn_page=", kw[:page])
        println("warn_heading=", kw[:heading])
    end

    # A non-empty anchor id still produces its inventory entry, with no
    # warning.
    logs, (out, items) = Test.collect_test_logs() do
        DB._anchor_probe_render(Documenter, DocumenterVitepress;
            id = "real-anchor", heading = "Real heading")
    end
    println("real_items=", length(items))
    println("real_name=", isempty(items) ? "" : items[1].name)
    println("real_out=", occursin("{#real-anchor}", out))
    println("real_warns=",
        length(filter(l -> l.level == Base.CoreLogging.Warn, logs)))

    # Idempotent + self-retiring: with the writer no longer aborting (here
    # because the guard is in place; upstream, once
    # LuxDL/DocumenterVitepress.jl#375 lands) the kit does not patch again.
    println("aborts_after=",
        DB._empty_anchor_aborts(Documenter, DocumenterVitepress))
    println("patched_again=", DB._guard_empty_anchors())
    """
    file = joinpath(mktempdir(), "guard232.jl")
    write(file, script)
    output = read(`$(Base.julia_cmd()) --project=$(Base.active_project()) \
        --startup-file=no $file`, String)
    obs = Dict{String, String}()
    for line in eachsplit(output, '\n')
        occursin('=', line) || continue
        key, value = split(line, '='; limit = 2)
        obs[strip(key)] = strip(value)
    end

    if obs["aborts"] == "false"
        # Upstream fixed (or the writer changed): the shim is dead weight and
        # should be deleted, but that is a maintenance task, not a red suite on
        # an unrelated PR — so record it loudly and assert only that the kit
        # stops monkey-patching.
        @info "DocumenterVitepress $(obs["version"]) no longer aborts on an " *
            "empty anchor id: delete the DocsBuild empty-anchor shim (#232)"
        @test obs["patched"] == "false"
    elseif get(obs, "stale_bound", "false") == "true"
        # The writer still aborts, but its version is newer than the one the
        # shim's copied body was taken from, so `_vitepress_patchable` declined
        # to overwrite it — correctly. That is not a bug in the guard; it is the
        # guard telling us the bound is stale. Fail with that, in those words,
        # rather than letting the unpatched writer throw a bare ArgumentError
        # from inside a subprocess.
        @test false ||
            error(
            "DocumenterVitepress $(obs["version"]) still aborts on an " *
                "empty anchor id but is newer than " *
                "_VITEPRESS_LAST_KNOWN_BROKEN, so the guard declined to " *
                "patch it. Diff its render(::AnchoredHeader) against the " *
                "shim's copy; if unchanged, raise the bound to " *
                "$(obs["version"]) (#232)."
        )
    else
        # The guard installs, and the warning names the culprit.
        @test obs["patched"] == "true"
        @test obs["empty_items"] == "0"
        @test obs["empty_out"] == "true"
        @test obs["empty_warns"] == "1"
        @test occursin("empty anchor id", obs["warn_msg"])
        @test occursin("probe.md", obs["warn_page"])
        @test occursin("Culprit heading", obs["warn_heading"])

        # A non-empty anchor id is untouched.
        @test obs["real_items"] == "1"
        @test obs["real_name"] == "real-anchor"
        @test obs["real_out"] == "true"
        @test obs["real_warns"] == "0"

        # Idempotent, and no second patch once the writer no longer aborts.
        @test obs["aborts_after"] == "false"
        @test obs["patched_again"] == "false"
    end
end

@testitem "empty-anchor guard refuses to patch (#232)" begin
    using Test
    using EpiAwarePackageTools

    # The two branches on which the guard declines to touch the writer. Neither
    # patches anything, so unlike the guard's happy path (above) these need no
    # subprocess isolation: `_vitepress_patchable` is a pure predicate of the
    # version, and the probe below is driven with a stand-in module, leaving the
    # real DocumenterVitepress method table untouched.
    DB = EpiAwarePackageTools.DocsBuild

    # Too new to patch: the shim's body is a copy of
    # `_VITEPRESS_LAST_KNOWN_BROKEN`'s method, so overwriting a newer writer
    # would silently revert unseen upstream changes to it. Refuse, loudly.
    broken = DB._VITEPRESS_LAST_KNOWN_BROKEN
    @test DB._vitepress_patchable(broken)
    # An older version is patchable. Written as a literal rather than as
    # `broken.patch - 1`: the fields are `UInt32`, so once the bound is
    # refreshed to an `x.y.0` (the likely next value, and exactly what the
    # shim's own comment tells the next maintainer to do) that subtraction
    # underflows and throws an InexactError from a test about something else.
    @test DB._vitepress_patchable(v"0.0.1")
    newer = VersionNumber(broken.major, broken.minor, broken.patch + 1)
    msg = (:warn, r"newer than the version this shim copies")
    @test_logs msg @test !DB._vitepress_patchable(newer)
    @test_logs msg @test !DB._vitepress_patchable(v"1.0.0")

    # Unknown version: `pkgversion` returns `nothing` for a module carrying no
    # version, and an unknown version is the same question as a too-new one —
    # we cannot show the installed writer is the one we copied, so we decline.
    @test_logs (:warn, r"[Cc]ould not determine the installed") begin
        @test !DB._vitepress_patchable(nothing)
    end

    # Upstream API drift: the probe fails in a way that is not the known
    # `InventoryItem` abort, so the kit does not claim the writer is broken and
    # does not overwrite a method it no longer understands. Driven with a
    # stand-in for DocumenterVitepress whose `render` fails some other way, so
    # the real writer is neither probed nor patched here.
    @eval module DriftedVitepress
    render(args...; kwargs...) = error("upstream renamed the writer")
    end
    Documenter = DB._documenter()
    @test_logs (:warn, r"probe failed unexpectedly") begin
        @test !DB._empty_anchor_aborts(Documenter, DriftedVitepress)
    end
end

# Behaviour guard for the managed StarUs star-count loader (#277). The loader
# must never fail a docs build over a transient GitHub API error: a 5xx / 429 /
# network blip is retried then degraded to an unknown count, and only a genuine
# 404 (misconfigured repo) throws. The assertions live in a Node harness
# (test/stargazers_loader_behaviour.mjs) that imports the real loader with an
# injected fetch; here we run it against both the template and the dogfooded
# copy so a future edit reintroducing throw-on-5xx fails the suite.
@testitem "stargazers loader degrades on transient errors (#277)" begin
    using Test
    using EpiAwarePackageTools

    node = Sys.which("node")
    if node === nothing
        # Node is present on every GitHub-hosted runner and any docs-building
        # environment; skip only where it is genuinely absent.
        @warn "node not found; skipping the stargazers loader behaviour test"
        @test_skip false
    else
        root = pkgdir(EpiAwarePackageTools)
        harness = joinpath(@__DIR__, "stargazers_loader_behaviour.mjs")
        copies = [
            joinpath(root, "docs", "src", "components", "stargazers.data.ts"),
            joinpath(
                root, "templates", "docs", "src", "components",
                "stargazers.data.ts"
            ),
        ]
        for path in copies
            # The template ships a `{{REPO}}` placeholder that is not valid JS;
            # substitute a stand-in so both copies import identically. Node
            # imports `.mjs`, so stage the (plain-JS) loader under that name.
            src = replace(read(path, String), "{{REPO}}" => "Org/Pkg.jl")
            mktempdir() do d
                mjs = joinpath(d, "loader.mjs")
                write(mjs, src)
                @test success(
                    pipeline(
                        `$node $harness $mjs`;
                        stdout = stdout, stderr = stderr
                    )
                )
            end
        end
    end
end

@testitem "build_api_pages: qualified @docs for extended generics (#290)" begin
    using Test
    using EpiAwarePackageTools
    using Statistics: Statistics, mean
    const DB = EpiAwarePackageTools.DocsBuild

    # A package that adds its own method (with its own docstring) to an
    # upstream generic function it does not own. A bare `@docs Pkg290.mean`
    # entry resolves with an implicit `typesig = Union{}`; since
    # `Union{} <: anything`, Documenter's subtype fallback then matches every
    # signature registered under the binding it aliases to (`Statistics.mean`)
    # -- including Statistics' own, unrelated docstring for `mean(itr)` and
    # its own cross-references, which is exactly the CensoredDistributions#881
    # break this issue tracks. The fix must instead emit one
    # signature-qualified entry per method `Pkg290` itself documents.
    module Pkg290
    using Statistics: Statistics, mean
    struct OwnType
        x::Float64
    end
    "Pkg290's own docstring for mean(::OwnType)."
    function Statistics.mean(d::OwnType)
        return d.x
    end
    export OwnType, mean
    end

    pubs, privs = DB.api_bindings(Pkg290)
    @test :mean in pubs

    dir = mktempdir()
    lib = joinpath(dir, "lib")
    DB.build_api_pages(Pkg290, lib)
    pub = read(joinpath(lib, "public.md"), String)

    # The qualified, signature-specific entry is present...
    @test occursin("Pkg290.mean(::", pub)
    @test occursin("OwnType", pub)
    # ...and the bleed-prone bare form -- which would have pulled in
    # Statistics' own `mean` docstring wholesale -- is absent.
    @test !occursin("Pkg290.mean\n", pub)
    @test !occursin("Pkg290.mean\r\n", pub)
end

@testitem "build_api_pages: an operator method is quoted" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    # `Pkg.*(::T, ::T)` is a broadcast, not a method, so Documenter cannot
    # resolve it.
    module PkgOperator
    struct OwnType end
    "PkgOperator's own product."
    Base.:*(::OwnType, ::OwnType) = OwnType()
    "PkgOperator's own equality."
    Base.:(==)(::OwnType, ::OwnType) = true
    export OwnType
    end

    lib = joinpath(mktempdir(), "lib")
    @test_logs match_mode = :any min_level = Base.CoreLogging.Warn begin
        DB.build_api_pages(PkgOperator, lib)
    end
    text = join(read.(readdir(lib; join = true), String), "\n")
    @test occursin("PkgOperator.:(*)(::", text)
    @test occursin("PkgOperator.:(==)(::", text)
    @test !occursin("PkgOperator.*", text)
end

@testitem "build_api_pages: a UnionAll signature stays qualified" begin
    using Test
    using EpiAwarePackageTools
    using Statistics: Statistics, mean
    const DB = EpiAwarePackageTools.DocsBuild

    # `AbstractVector{>:Missing}` printed and evaluated again gives a type
    # that is equal to the recorded signature but not identical to it.
    module PkgUnionAll
    using Statistics: Statistics, mean
    struct OwnType end
    "PkgUnionAll's own docstring."
    Statistics.mean(::OwnType, ::AbstractVector{>:Missing}) = 0.0
    export OwnType, mean
    end

    lib = joinpath(mktempdir(), "lib")
    @test_logs match_mode = :any min_level = Base.CoreLogging.Warn begin
        DB.build_api_pages(PkgUnionAll, lib)
    end
    pub = read(joinpath(lib, "public.md"), String)
    @test occursin("PkgUnionAll.mean(::", pub)
    @test occursin(">:Missing", pub)
    @test !occursin("PkgUnionAll.mean\n", pub)
end

@testitem "build_api_pages: an optional-arg method falls back, not crashes" begin
    using Test
    using EpiAwarePackageTools
    using Statistics: Statistics, mean
    const DB = EpiAwarePackageTools.DocsBuild

    # A method with a default value for a positional argument is recorded by
    # Julia's docsystem as one `Union{Tuple{...}, Tuple{...}}` signature, not
    # a `Tuple` -- `unwrap_unionall` passes a `Union` through unchanged (it is
    # not a `UnionAll`), and `Union` carries no `.parameters` field. Building
    # the qualified entry must not crash on this shape (#303 review); it
    # should fall back to the bare form (with a warning) for this one name
    # instead of erroring the whole `build_api_pages` call.
    module Pkg303
    using Statistics: Statistics, mean
    struct Plain
        x::Float64
    end
    "Pkg303's own docstring for mean(::Plain, ::Real)."
    function Statistics.mean(w::Plain, scale::Real = 1.0)
        return w.x * scale
    end
    export Plain, mean
    end

    dir = mktempdir()
    lib = joinpath(dir, "lib")
    @test_logs (:warn,) match_mode = :any DB.build_api_pages(Pkg303, lib)
    pub = read(joinpath(lib, "public.md"), String)
    # Falls back to the bare form rather than raising.
    @test occursin("Pkg303.mean\n", pub)
end

@testitem "_strip_extensions_nav drops entries with no page (#319)" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    mktempdir() do src_dir
        mkpath(joinpath(src_dir, "extensions"))
        write(joinpath(src_dir, "extensions", "plots.md"), "# Plots\n")
        pages = [
            "Home" => "index.md",
            "Extensions" => [
                "Plots" => "extensions/plots.md",
                "Tables" => "extensions/tables.md",
            ],
            "Benchmarks" => "benchmarks/over-time.md",
        ]
        out = DB._strip_extensions_nav(pages, src_dir)
        # The page that exists is kept; the one that does not is dropped, so
        # the built nav carries no dangling link.
        @test length(out) == 3
        exts = only(e.second for e in out if e.first == "Extensions")
        @test exts == ["Plots" => "extensions/plots.md"]
        # Nothing outside the extensions pages is touched.
        @test out[1] == ("Home" => "index.md")
        @test out[end] == ("Benchmarks" => "benchmarks/over-time.md")

        # With no pages at all the group itself goes: an empty dropdown is
        # worse than none. This is the package-scaffolded-before-#319 case.
        gone = DB._strip_extensions_nav(
            [
                "Home" => "index.md",
                "Extensions" => ["Tables" => "extensions/tables.md"],
            ], src_dir
        )
        @test gone == ["Home" => "index.md"]

        # A tree with no extensions entries is returned unchanged in shape.
        plain = [
            "Home" => "index.md",
            "API reference" => ["Public API" => "lib/public.md"],
        ]
        @test DB._strip_extensions_nav(plain, src_dir) == plain
    end
end

@testitem "_strip_extensions_nav handles the single Extensions page (#560)" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    mktempdir() do src_dir
        pages = [
            "Home" => "index.md",
            "Reference" => [
                "Public API" => "lib/public.md",
                "Extensions" => "extensions.md",
            ],
        ]
        # No page yet: the leaf goes, the rest of the group stays.
        out = DB._strip_extensions_nav(pages, src_dir)
        ref = only(e.second for e in out if e.first == "Reference")
        @test ref == ["Public API" => "lib/public.md"]
        # Page present: kept.
        write(joinpath(src_dir, "extensions.md"), "# Extensions\n")
        @test DB._strip_extensions_nav(pages, src_dir) == pages
    end
end

@testitem "extension trigger packages are loaded for the docs build (#381)" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "\n[weakdeps]\n" *
                "Random = \"9a3f8284-a2c9-5f9e-8ec3-ae3acd1f3a1c\"\n" *
                "AbsentTrigger = \"11111111-1111-1111-1111-111111111111\"\n" *
                "\n[extensions]\n" *
                "WombatRandomExt = \"Random\"\n" *
                "WombatBothExt = [\"Random\", \"AbsentTrigger\"]\n"
        )
        res = @test_logs (
            :warn,
            r"AbsentTrigger",
        ) DB._load_extension_triggers(dir)
        @test res.loaded == ["Random"]
        @test res.skipped == ["AbsentTrigger"]
        # The extension module is only present once its trigger loaded; a
        # package without it yields no module rather than an error.
        @test DB._extension_modules(EpiAwarePackageTools) == Module[]
        # No Project.toml, or no `[extensions]`: nothing to do, no warning.
        @test @test_logs DB._load_extension_triggers(joinpath(dir, "none")) ==
            (loaded = String[], skipped = String[])
    end
end

@testitem "build_docs: benchmarks pipeline + shipped nav (#305)" begin
    using Test
    using EpiAwarePackageTools

    # The only test that drives `build_docs` end to end. Two of its steps
    # have no other observable surface: which directory each Literate
    # pipeline renders into, and which nav the shipped VitePress sidebar
    # ends up carrying. `build_vitepress = false` skips the npm pass and
    # `deploy = false` the gh-pages push, so this needs nothing but git.
    # `realpath` collapses macOS's `/var` -> `/private/var` symlink up
    # front. Without it, Documenter/DocumenterVitepress compute some
    # absolute paths from the unresolved `/var/folders/...` form and others
    # (via `realpath`) from the resolved `/private/var/folders/...` form;
    # the two disagree on directory depth, so a relative path meant to
    # reach `docs/build/release-notes.md` climbs one level too far and 404s
    # (`SystemError: opening file ".../release-notes.md": No such file or
    # directory`) -- macOS-only, since Linux/Windows runners don't symlink
    # their temp dirs this way.
    root = realpath(mktempdir())
    write(
        joinpath(root, "Project.toml"),
        """
        name = "NavProbe"
        uuid = "8b1b9c1e-5c1d-4f4a-9f0e-2a1f6d5c7b31"
        version = "0.1.0"
        """
    )
    mkpath(joinpath(root, "src"))
    write(
        joinpath(root, "src", "NavProbe.jl"),
        """
        \"\"\"
        NavProbe docstring.
        \"\"\"
        module NavProbe
        "probe docstring"
        probe
        probe() = 1
        export probe
        end
        """
    )
    write(joinpath(root, "README.md"), "# NavProbe\n\nA probe package.\n")
    write(joinpath(root, "NEWS.md"), "# Changelog\n\n## Unreleased\n\n- x.\n")
    docs = mkpath(joinpath(root, "docs"))
    write(
        joinpath(docs, "release_notes_header.jl"),
        "const RELEASE_NOTES_HEADER = \"\"\"\n# Release notes\n\n\"\"\"\n"
    )
    mkpath(joinpath(docs, "src"))
    # Documenter needs a git origin and a commit to resolve source links.
    run(pipeline(`git -C $root init -q`; stdout = devnull, stderr = devnull))
    run(
        pipeline(
            `git -C $root remote add origin
                  https://github.com/Org/NavProbe.jl.git`;
            stdout = devnull, stderr = devnull
        )
    )
    run(pipeline(`git -C $root add -A`; stdout = devnull, stderr = devnull))
    run(
        pipeline(
            `git -C $root -c user.name=t -c user.email=t@t
         commit -qm init`; stdout = devnull, stderr = devnull
        )
    )

    # `pkgdir(mod)` is how `build_docs` finds the project, so the probe has
    # to be loaded as a real package rather than defined inline.
    push!(LOAD_PATH, root)
    try
        # In `Main`, as `using` in a `docs/make.jl` puts it.
        @eval Main import NavProbe
        mod = Base.invokelatest(getfield, Main, :NavProbe)

        # A nav that names both benchmark pages, but only `ad-comparison.md`
        # is ever registered for rendering (`benchmark_page = false` skips
        # the performance-history page). That is the half-remediated adopter
        # `_strip_benchmark_nav` exists for.
        pages = [
            "Home" => "index.md",
            "Getting started" => [
                "Tutorials" => ["Guide" => "tutorials/guide.md"],
            ],
            "Benchmarks" => [
                "Performance over time" => "benchmarks/over-time.md",
                "AD comparison" => "benchmarks/ad-comparison.md",
            ],
            "Release notes" => "release-notes.md",
        ]

        bench_stub = "# [AD comparison](@id ad-comparison)"
        Base.invokelatest(
            EpiAwarePackageTools.build_docs, mod;
            repo = "Org/NavProbe.jl", authors = "Nobody", pages = pages,
            skip_notebooks = true, tutorials_subdir = "tutorials",
            heavy_tutorials = ["guide.jl"],
            tutorial_stubs = ["guide.md" => "# [Guide](@id guide)"],
            heavy_benchmarks = ["ad-comparison.jl"],
            benchmark_stubs = ["ad-comparison.md" => bench_stub],
            benchmark_page = false, build_vitepress = false, deploy = false
        )

        # The two pipelines render into their own directories: a benchmark
        # page lands under `src/benchmarks/`, never under the tutorials
        # subdir, and neither list leaks into the other's directory.
        src = joinpath(docs, "src")
        @test isfile(joinpath(src, "benchmarks", "ad-comparison.md"))
        @test isfile(joinpath(src, "tutorials", "guide.md"))
        @test !isfile(joinpath(src, "tutorials", "ad-comparison.md"))
        @test !isfile(joinpath(src, "benchmarks", "guide.md"))

        # And the nav the site actually ships: the "Benchmarks" group keeps
        # the page that exists and drops the one that was never rendered,
        # rather than shipping a dangling sidebar link.
        cfg = joinpath(
            docs, "build", ".documenter", ".vitepress",
            "config.mts"
        )
        @test isfile(cfg)
        nav = read(cfg, String)
        @test occursin("text: 'Benchmarks'", nav)
        @test occursin("link: '/benchmarks/ad-comparison'", nav)
        @test !occursin("over-time", nav)

        # An unresolved `@ref` fails the build.
        broken = "# [Guide](@id guide)\n\n[gone](@ref nowhere)"
        @test_throws "cross_references" Base.invokelatest(
            EpiAwarePackageTools.build_docs, mod;
            repo = "Org/NavProbe.jl", authors = "Nobody",
            pages = ["Guide" => "tutorials/guide.md"],
            skip_notebooks = true, tutorials_subdir = "tutorials",
            heavy_tutorials = ["guide.jl"],
            tutorial_stubs = ["guide.md" => broken],
            benchmark_page = false, build_vitepress = false, deploy = false
        )
    finally
        filter!(!=(root), LOAD_PATH)
    end
end

@testitem "per-tutorial environment: subprocess project selection" begin
    using Test
    using EpiAwarePackageTools
    using Literate
    const DB = EpiAwarePackageTools.DocsBuild

    # The one behaviour that cannot be observed anywhere else: which project
    # the heavy-tutorial subprocess resolves against. Each case runs the real
    # `run_literate_tutorial.jl` over a tutorial whose whole body records
    # `Base.active_project()`, so the assertion is on what the subprocess
    # actually resolved, not on the command line the kit assembled.
    runner_src = joinpath(
        pkgdir(EpiAwarePackageTools), "templates", "docs",
        "run_literate_tutorial.jl"
    )

    # A minimal but real environment for the launcher to build against:
    # `Literate` pinned to the version this session already has, so resolving
    # it needs no download and the cached precompile is reused.
    function literate_env(dir)
        mkpath(dir)
        write(
            joinpath(dir, "Project.toml"),
            """
            [deps]
            Literate = "98b081ad-f1c9-55d3-8b20-4c87d4299306"

            [compat]
            Literate = "=$(pkgversion(Literate))"
            """
        )
        return dir
    end

    # A tutorial whose body writes the project it ran under to `marker`.
    function record_project_tutorial(tutorials_dir, marker)
        mkpath(tutorials_dir)
        write(
            joinpath(tutorials_dir, "heavy.jl"),
            """
            # # A heavy tutorial

            write($(repr(marker)), Base.active_project())
            """
        )
        return tutorials_dir
    end

    @testset "opted-in tutorial resolves against its own environment" begin
        mktempdir() do dir
            # `docs_dir` is deliberately NOT a project here, so the tutorial
            # can only have resolved through the environment it named.
            docs_dir = mkpath(joinpath(dir, "docs"))
            cp(runner_src, joinpath(docs_dir, "run_literate_tutorial.jl"))
            env = literate_env(joinpath(docs_dir, "environments", "own"))
            tutorials_dir = joinpath(docs_dir, "src", "tutorials")
            marker = joinpath(dir, "active.txt")
            record_project_tutorial(tutorials_dir, marker)

            DB._render_tutorials(
                docs_dir, tutorials_dir, false, String[], ["heavy.jl"],
                Pair{String, String}[];
                envs = ["heavy.jl" => joinpath("environments", "own")]
            )

            @test isfile(joinpath(tutorials_dir, "heavy.md"))
            @test read(marker, String) == joinpath(env, "Project.toml")
            # It rendered as a real page, not a stub.
            out = read(joinpath(tutorials_dir, "heavy.md"), String)
            @test occursin("# A heavy tutorial", out)
            @test !occursin("fast documentation", out)
        end
    end

    @testset "a sub-folder tutorial's environment, keyed by its path (#569)" begin
        mktempdir() do dir
            docs_dir = mkpath(joinpath(dir, "docs"))
            cp(runner_src, joinpath(docs_dir, "run_literate_tutorial.jl"))
            env = literate_env(joinpath(docs_dir, "environments", "own"))
            tutorials_dir = joinpath(docs_dir, "src", "tutorials")
            marker = joinpath(dir, "active.txt")
            record_project_tutorial(
                joinpath(tutorials_dir, "transmission"), marker
            )

            DB._render_tutorials(
                docs_dir, tutorials_dir, false, String[],
                ["transmission/heavy.jl"], Pair{String, String}[];
                envs = [
                    "transmission/heavy.jl" => joinpath("environments", "own"),
                ]
            )

            @test read(marker, String) == joinpath(env, "Project.toml")
            # Rendered next to its source, not at the top of the folder.
            out = joinpath(tutorials_dir, "transmission", "heavy.md")
            @test occursin("# A heavy tutorial", read(out, String))
            @test !isfile(joinpath(tutorials_dir, "heavy.md"))
        end
    end

    @testset "a tutorial naming no environment is built as before" begin
        mktempdir() do dir
            # The shared docs environment, instantiated by the managed
            # `make.jl` before the build starts rather than by the kit.
            docs_dir = literate_env(joinpath(dir, "docs"))
            cp(runner_src, joinpath(docs_dir, "run_literate_tutorial.jl"))
            run(
                pipeline(
                    `$(Base.julia_cmd()) --project=$docs_dir -e
                    "using Pkg; Pkg.instantiate()"`;
                    stdout = devnull
                )
            )
            tutorials_dir = joinpath(docs_dir, "src", "tutorials")
            marker = joinpath(dir, "active.txt")
            record_project_tutorial(tutorials_dir, marker)

            DB._render_tutorials(
                docs_dir, tutorials_dir, false, String[], ["heavy.jl"],
                Pair{String, String}[]
            )

            @test read(marker, String) == joinpath(docs_dir, "Project.toml")
        end
    end
end

@testitem "per-tutorial environment: validation and stub paths" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    @testset "_tutorial_env_map resolves relative dirs against docs/" begin
        docs_dir = joinpath("root", "docs")
        absolute = joinpath(homedir(), "elsewhere")
        map = DB._tutorial_env_map(
            docs_dir,
            ["a.jl" => joinpath("environments", "a"), "b.jl" => absolute]
        )
        @test map["a.jl"] == joinpath(docs_dir, "environments", "a")
        @test map["b.jl"] == absolute
        @test isempty(DB._tutorial_env_map(docs_dir, Pair{String, String}[]))
    end

    @testset "_declares_literate reads the environment's deps" begin
        mktempdir() do dir
            with_lit = joinpath(dir, "with.toml")
            write(
                with_lit,
                """
                [deps]
                Literate = "98b081ad-f1c9-55d3-8b20-4c87d4299306"
                """
            )
            @test DB._declares_literate(with_lit)

            without = joinpath(dir, "without.toml")
            write(
                without,
                """
                [deps]
                Documenter = "e30172f5-a6a5-5a46-863b-614d45cd2de4"
                """
            )
            @test !DB._declares_literate(without)

            # Unreadable or malformed reads as "not declared": the caller's
            # error then names the same fix.
            @test !DB._declares_literate(joinpath(dir, "absent.toml"))
            malformed = joinpath(dir, "malformed.toml")
            write(malformed, "[deps\n")
            @test !DB._declares_literate(malformed)
        end
    end

    @testset "a missing environment fails loudly" begin
        mktempdir() do dir
            docs_dir = mkpath(joinpath(dir, "docs"))
            tutorials_dir = mkpath(joinpath(docs_dir, "src", "tutorials"))
            err = try
                DB._render_tutorials(
                    docs_dir, tutorials_dir, false, String[], ["heavy.jl"],
                    Pair{String, String}[];
                    envs = ["heavy.jl" => "environments/absent"]
                )
                nothing
            catch e
                e
            end
            @test err isa ErrorException
            @test occursin("environments/absent", err.msg)
            @test occursin("Project.toml", err.msg)
            # It failed instead of quietly leaving the reader a stub.
            @test !isfile(joinpath(tutorials_dir, "heavy.md"))
        end
    end

    @testset "an environment without Literate fails loudly" begin
        mktempdir() do dir
            docs_dir = mkpath(joinpath(dir, "docs"))
            tutorials_dir = mkpath(joinpath(docs_dir, "src", "tutorials"))
            env = mkpath(joinpath(docs_dir, "environments", "own"))
            write(
                joinpath(env, "Project.toml"),
                """
                [deps]
                Documenter = "e30172f5-a6a5-5a46-863b-614d45cd2de4"
                """
            )
            err = try
                DB._render_tutorials(
                    docs_dir, tutorials_dir, false, String[], ["heavy.jl"],
                    Pair{String, String}[];
                    envs = ["heavy.jl" => "environments/own"]
                )
                nothing
            catch e
                e
            end
            @test err isa ErrorException
            @test occursin("Literate", err.msg)
            @test occursin("environments/own", err.msg)
        end
    end

    @testset "a light tutorial cannot name an environment" begin
        mktempdir() do dir
            docs_dir = mkpath(joinpath(dir, "docs"))
            tutorials_dir = mkpath(joinpath(docs_dir, "src", "tutorials"))
            write(joinpath(tutorials_dir, "light.jl"), "x = 1 + 1\n")
            err = try
                DB._render_tutorials(
                    docs_dir, tutorials_dir, false, ["light.jl"], String[],
                    Pair{String, String}[];
                    envs = ["light.jl" => "environments/own"]
                )
                nothing
            catch e
                e
            end
            @test err isa ErrorException
            @test occursin("light.jl", err.msg)
        end
    end

    @testset "stub paths never touch the environment" begin
        # Under `--skip-notebooks`, and for a `force_stub` entry, an
        # opted-in tutorial stubs exactly as it did before. The environment
        # it names does not exist, so a build that reached for it would
        # error rather than write the stub.
        stubs = Pair{String, String}["heavy.md" => "# A heavy tutorial"]
        envs = ["heavy.jl" => "environments/absent"]

        mktempdir() do dir
            docs_dir = mkpath(joinpath(dir, "docs"))
            tutorials_dir = joinpath(docs_dir, "src", "tutorials")
            DB._render_tutorials(
                docs_dir, tutorials_dir, true, String[], ["heavy.jl"],
                stubs; envs = envs
            )
            out = read(joinpath(tutorials_dir, "heavy.md"), String)
            @test occursin("# A heavy tutorial", out)
            @test occursin("fast documentation", out)
        end

        mktempdir() do dir
            docs_dir = mkpath(joinpath(dir, "docs"))
            tutorials_dir = joinpath(docs_dir, "src", "tutorials")
            DB._render_tutorials(
                docs_dir, tutorials_dir, false, String[], ["heavy.jl"],
                stubs; force_stub = ["heavy.jl"], envs = envs
            )
            out = read(joinpath(tutorials_dir, "heavy.md"), String)
            @test occursin("# A heavy tutorial", out)
            @test occursin("not yet available", out)
            @test !occursin("fast documentation", out)
        end
    end
end

@testitem "heavy tutorial workers: thread budget" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    @testset "a serial build passes JULIA_NUM_THREADS through verbatim" begin
        withenv("JULIA_NUM_THREADS" => "8") do
            @test DB._tutorial_thread_budget(1) == "8"
        end
        # Including a setting that is not a number at all.
        withenv("JULIA_NUM_THREADS" => "auto") do
            @test DB._tutorial_thread_budget(1) == "auto"
        end
        withenv("JULIA_NUM_THREADS" => nothing) do
            @test DB._tutorial_thread_budget(1) == "4"
        end
    end

    @testset "a parallel build divides that budget between workers" begin
        withenv("JULIA_NUM_THREADS" => "8") do
            @test DB._tutorial_thread_budget(2) == "4"
            @test DB._tutorial_thread_budget(4) == "2"
            # Never below one thread, however many workers are asked for.
            @test DB._tutorial_thread_budget(16) == "1"
        end
        # `auto` cannot be divided as text, so it resolves first.
        withenv("JULIA_NUM_THREADS" => "auto") do
            @test DB._tutorial_thread_budget(2) ==
                string(max(1, Sys.CPU_THREADS ÷ 2))
        end
        withenv("JULIA_NUM_THREADS" => nothing) do
            @test DB._tutorial_thread_budget(2) == "2"
        end
    end

    @testset "fewer than one worker is a config mistake" begin
        err = try
            DB._execute_heavy_tutorials(
                "docs", "tutorials", ["heavy.jl"], Dict{String, String}(), 0
            )
            nothing
        catch e
            e
        end
        @test err isa ErrorException
        @test occursin("at least 1", err.msg)
    end
end

@testitem "heavy tutorial workers: concurrency and failure reporting" begin
    using Test
    using EpiAwarePackageTools
    using Literate
    const DB = EpiAwarePackageTools.DocsBuild

    # These cases assert what the subprocesses actually did, not the command
    # line the kit assembled: each tutorial records when it ran, whether its
    # sibling was running at the same time, and how many threads it was given.
    runner_src = joinpath(
        pkgdir(EpiAwarePackageTools), "templates", "docs",
        "run_literate_tutorial.jl"
    )

    # A docs environment the launcher can really build against: `Literate`
    # pinned to the version this session already has, so resolving it needs no
    # download and the cached precompile is reused.
    function docs_env(dir)
        docs_dir = mkpath(joinpath(dir, "docs"))
        write(
            joinpath(docs_dir, "Project.toml"),
            """
            [deps]
            Literate = "98b081ad-f1c9-55d3-8b20-4c87d4299306"

            [compat]
            Literate = "=$(pkgversion(Literate))"
            """
        )
        cp(runner_src, joinpath(docs_dir, "run_literate_tutorial.jl"))
        run(
            pipeline(
                `$(Base.julia_cmd()) --project=$docs_dir -e
                "using Pkg; Pkg.instantiate()"`;
                stdout = devnull
            )
        )
        return docs_dir
    end

    # A tutorial that touches `marker` while it runs and waits up to `timeout`
    # seconds for its sibling's marker to appear, which can only happen while
    # that sibling's subprocess is alive. It then records its own interval,
    # what it saw, and its thread count.
    function witness_tutorial(
            tutorials_dir, name; marker, peer, result, timeout
        )
        write(
            joinpath(tutorials_dir, name),
            """
            # # $(name)

            function wait_for_peer(path, timeout)
                deadline = time() + timeout
                while time() < deadline
                    isfile(path) && return true
                    sleep(0.05)
                end
                return false
            end

            started = time()
            touch($(repr(marker)))
            saw_peer = wait_for_peer($(repr(peer)), $(timeout))
            sleep(0.5)
            rm($(repr(marker)); force = true)
            write(
                $(repr(result)),
                string(
                    started, "\\n", time(), "\\n", saw_peer, "\\n",
                    Threads.nthreads()
                )
            )
            """
        )
        return nothing
    end

    function witness(path)
        lines = readlines(path)
        return (
            start = parse(Float64, lines[1]),
            stop = parse(Float64, lines[2]),
            saw_peer = parse(Bool, lines[3]),
            threads = parse(Int, lines[4]),
        )
    end

    # Two witness tutorials wired to watch each other, run through the real
    # `_render_tutorials` entry point with the given worker count.
    function run_pair(dir, workers, timeout)
        docs_dir = docs_env(dir)
        tutorials_dir = mkpath(joinpath(docs_dir, "src", "tutorials"))
        markers = Dict(n => joinpath(dir, "$(n).running") for n in ("a", "b"))
        results = Dict(n => joinpath(dir, "$(n).result") for n in ("a", "b"))
        witness_tutorial(
            tutorials_dir, "a.jl"; marker = markers["a"],
            peer = markers["b"], result = results["a"], timeout = timeout
        )
        witness_tutorial(
            tutorials_dir, "b.jl"; marker = markers["b"],
            peer = markers["a"], result = results["b"], timeout = timeout
        )
        DB._render_tutorials(
            docs_dir, tutorials_dir, false, String[], ["a.jl", "b.jl"],
            Pair{String, String}[]; workers = workers
        )
        return (
            a = witness(results["a"]), b = witness(results["b"]),
            tutorials_dir = tutorials_dir,
        )
    end

    @testset "the default runs one tutorial at a time" begin
        mktempdir() do dir
            # `timeout = 0`: nothing to wait for, since under the default no
            # sibling can be running to be seen.
            res = withenv("JULIA_NUM_THREADS" => "4") do
                run_pair(dir, 1, 0)
            end
            @test !res.a.saw_peer
            @test !res.b.saw_peer
            # The two intervals do not overlap at all.
            @test res.a.stop <= res.b.start || res.b.stop <= res.a.start
            # Each got the whole thread budget, as it always has.
            @test res.a.threads == 4
            @test res.b.threads == 4
            # Both still rendered.
            @test isfile(joinpath(res.tutorials_dir, "a.md"))
            @test isfile(joinpath(res.tutorials_dir, "b.md"))
        end
    end

    @testset "two workers run two tutorials at once" begin
        mktempdir() do dir
            res = withenv("JULIA_NUM_THREADS" => "4") do
                run_pair(dir, 2, 60)
            end
            # Each subprocess saw the other's marker, so both were alive
            # together; the intervals agree.
            @test res.a.saw_peer
            @test res.b.saw_peer
            @test res.a.start < res.b.stop && res.b.start < res.a.stop
            # The thread budget was divided, not multiplied: two workers of
            # two threads against the four a serial build would have used.
            @test res.a.threads == 2
            @test res.b.threads == 2
            @test isfile(joinpath(res.tutorials_dir, "a.md"))
            @test isfile(joinpath(res.tutorials_dir, "b.md"))
        end
    end

    @testset "more workers than tutorials keeps the full budget" begin
        mktempdir() do dir
            docs_dir = docs_env(dir)
            tutorials_dir = mkpath(joinpath(docs_dir, "src", "tutorials"))
            result = joinpath(dir, "only.result")
            witness_tutorial(
                tutorials_dir, "only.jl"; marker = joinpath(dir, "only.run"),
                peer = joinpath(dir, "absent"), result = result, timeout = 0
            )
            withenv("JULIA_NUM_THREADS" => "4") do
                DB._render_tutorials(
                    docs_dir, tutorials_dir, false, String[], ["only.jl"],
                    Pair{String, String}[]; workers = 4
                )
            end
            # One tutorial cannot be spread over four workers, so it keeps
            # the four threads rather than being cut to one.
            @test witness(result).threads == 4
        end
    end
end

@testitem "heavy tutorial workers: a failure names its tutorial" begin
    using Test
    using EpiAwarePackageTools
    using Literate
    const DB = EpiAwarePackageTools.DocsBuild

    runner_src = joinpath(
        pkgdir(EpiAwarePackageTools), "templates", "docs",
        "run_literate_tutorial.jl"
    )

    function docs_env(dir)
        docs_dir = mkpath(joinpath(dir, "docs"))
        write(
            joinpath(docs_dir, "Project.toml"),
            """
            [deps]
            Literate = "98b081ad-f1c9-55d3-8b20-4c87d4299306"

            [compat]
            Literate = "=$(pkgversion(Literate))"
            """
        )
        cp(runner_src, joinpath(docs_dir, "run_literate_tutorial.jl"))
        run(
            pipeline(
                `$(Base.julia_cmd()) --project=$docs_dir -e
                "using Pkg; Pkg.instantiate()"`;
                stdout = devnull
            )
        )
        return docs_dir
    end

    # A tutorial whose body throws, so its subprocess exits non-zero.
    function failing_tutorial(tutorials_dir, name)
        write(
            joinpath(tutorials_dir, name),
            """
            # # $(name)

            error("this tutorial is broken")
            """
        )
        return nothing
    end

    @testset "serial: the failure is attributed to the tutorial" begin
        mktempdir() do dir
            docs_dir = docs_env(dir)
            tutorials_dir = mkpath(joinpath(docs_dir, "src", "tutorials"))
            failing_tutorial(tutorials_dir, "broken.jl")
            err = try
                DB._render_tutorials(
                    docs_dir, tutorials_dir, false, String[], ["broken.jl"],
                    Pair{String, String}[]
                )
                nothing
            catch e
                e
            end
            @test err isa ErrorException
            @test occursin("broken.jl", err.msg)
        end
    end

    @testset "parallel: every failure is reported, not just the first" begin
        mktempdir() do dir
            docs_dir = docs_env(dir)
            tutorials_dir = mkpath(joinpath(docs_dir, "src", "tutorials"))
            failing_tutorial(tutorials_dir, "first.jl")
            failing_tutorial(tutorials_dir, "second.jl")
            err = try
                DB._render_tutorials(
                    docs_dir, tutorials_dir, false, String[],
                    ["first.jl", "second.jl"], Pair{String, String}[];
                    workers = 2
                )
                nothing
            catch e
                e
            end
            @test err isa ErrorException
            # Neither failure masks the other.
            @test occursin("first.jl", err.msg)
            @test occursin("second.jl", err.msg)
        end
    end

    @testset "parallel: a good tutorial still renders beside a bad one" begin
        mktempdir() do dir
            docs_dir = docs_env(dir)
            tutorials_dir = mkpath(joinpath(docs_dir, "src", "tutorials"))
            failing_tutorial(tutorials_dir, "broken.jl")
            write(
                joinpath(tutorials_dir, "fine.jl"),
                """
                # # A working tutorial

                x = 1 + 1
                """
            )
            err = try
                DB._render_tutorials(
                    docs_dir, tutorials_dir, false, String[],
                    ["broken.jl", "fine.jl"], Pair{String, String}[];
                    workers = 2
                )
                nothing
            catch e
                e
            end
            @test err isa ErrorException
            @test occursin("broken.jl", err.msg)
            @test !occursin("fine.jl", err.msg)
            @test isfile(joinpath(tutorials_dir, "fine.md"))
            @test !isfile(joinpath(tutorials_dir, "broken.md"))
        end
    end
end

@testitem "tutorial sub-folders: keyed by relative path (#569)" begin
    using Test
    using EpiAwarePackageTools
    using Literate
    const DB = EpiAwarePackageTools.DocsBuild

    function _write(path, text)
        mkpath(dirname(path))
        write(path, text)
        return path
    end

    @testset "sources found recursively, data folders skipped" begin
        mktempdir() do dir
            _write(joinpath(dir, "index.md"), "# Overview\n")
            _write(joinpath(dir, "top.jl"), "x = 1\n")
            _write(joinpath(dir, "getting-started", "first.jl"), "x = 1\n")
            _write(joinpath(dir, "a", "b", "deep.jl"), "x = 1\n")
            _write(joinpath(dir, "a", "data", "make.jl"), "x = 1\n")
            _write(joinpath(dir, "a", "cases-data", "load.jl"), "x = 1\n")
            @test DB._tutorial_sources(dir) ==
                ["a/b/deep.jl", "getting-started/first.jl", "top.jl"]
            @test isempty(DB._tutorial_sources(joinpath(dir, "missing")))
        end
    end

    @testset "an unregistered source is warned about by its path" begin
        mktempdir() do dir
            _write(joinpath(dir, "transmission", "renewal.jl"), "x = 1\n")
            _write(joinpath(dir, "transmission", "delay.jl"), "x = 1\n")
            @test_logs (:warn, r"transmission/delay\.jl") begin
                DB._warn_unregistered_tutorials(
                    dir, ["transmission/renewal.jl"], String[]
                )
            end
            @test_logs DB._warn_unregistered_tutorials(
                dir, ["transmission/renewal.jl"], ["transmission/delay.jl"]
            )
        end
    end

    @testset "a light tutorial renders next to its source" begin
        mktempdir() do dir
            docs_dir = joinpath(dir, "docs")
            tutorials_dir = joinpath(docs_dir, "src", "tutorials")
            _write(
                joinpath(tutorials_dir, "getting-started", "first.jl"),
                "# # A first tutorial\n\nx = 1 + 1\n"
            )
            DB._render_tutorials(
                docs_dir, tutorials_dir, false,
                ["getting-started/first.jl"], String[], Pair{String, String}[]
            )
            out = joinpath(tutorials_dir, "getting-started", "first.md")
            @test isfile(out)
            @test occursin("x = 1 + 1", read(out, String))
            @test !isfile(joinpath(tutorials_dir, "first.md"))
        end
    end

    @testset "stubs and force-stubs land in the sub-folder" begin
        mktempdir() do dir
            docs_dir = joinpath(dir, "docs")
            tutorials_dir = joinpath(docs_dir, "src", "tutorials")
            mkpath(tutorials_dir)
            stubs = [
                "transmission/heavy.md" => "# A heavy tutorial",
                "places/parked.md" => "# A parked tutorial",
            ]
            # Fast build: every heavy tutorial stubs, each in its folder.
            DB._render_tutorials(
                docs_dir, tutorials_dir, true, String[],
                ["transmission/heavy.jl", "places/parked.jl"], stubs
            )
            heavy = joinpath(tutorials_dir, "transmission", "heavy.md")
            @test occursin("# A heavy tutorial", read(heavy, String))
            @test isfile(joinpath(tutorials_dir, "places", "parked.md"))
            @test !isfile(joinpath(tutorials_dir, "heavy.md"))
        end
        mktempdir() do dir
            docs_dir = joinpath(dir, "docs")
            tutorials_dir = joinpath(docs_dir, "src", "tutorials")
            mkpath(tutorials_dir)
            # Full build: the force-stubbed one, named by its relative path,
            # never executes and is the only heavy tutorial, so nothing runs.
            DB._render_tutorials(
                docs_dir, tutorials_dir, false, String[],
                ["places/parked.jl"],
                ["places/parked.md" => "# A parked tutorial"];
                force_stub = ["places/parked.jl"]
            )
            parked = read(
                joinpath(tutorials_dir, "places", "parked.md"), String
            )
            @test occursin("not yet available", parked)
            @test !occursin("fast documentation", parked)
        end
    end

    @testset "the subprocess renders into the source's folder" begin
        tdir = joinpath("docs", "src", "tutorials")
        cmd = DB._tutorial_command(
            `julia`, "runner.jl", "docs", tdir, "transmission/heavy.jl",
            nothing, "1"
        )
        input = joinpath(tdir, "transmission", "heavy.jl")
        @test cmd.exec[(end - 1):end] ==
            [input, joinpath(tdir, "transmission")]
    end

    @testset "environments are keyed by relative path" begin
        envs = ["transmission/heavy.jl" => "environments/heavy"]
        map = DB._tutorial_env_map("docs", envs)
        # The directory is joined as written, so compare normalised paths
        # (`/` and `\` both appear on Windows).
        @test normpath(map["transmission/heavy.jl"]) ==
            normpath(joinpath("docs", "environments", "heavy"))
        # A bare file name does not reach a tutorial in a sub-folder.
        @test !haskey(map, "heavy.jl")
        # A light tutorial named by its relative path is still refused.
        @test_throws ErrorException DB._reject_light_tutorial_envs(
            ["transmission/heavy.jl"], map
        )
    end
end

@testitem "DOCS_SKIP_DEPLOY and deploy_built_docs contract (#522)" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    withenv("DOCS_SKIP_DEPLOY" => nothing) do
        @test !DB._skip_deploy()
    end
    withenv("DOCS_SKIP_DEPLOY" => "true") do
        @test DB._skip_deploy()
    end
    withenv("DOCS_SKIP_DEPLOY" => "false") do
        @test !DB._skip_deploy()
    end
    # No repo given and none in the environment: a clear error, not a
    # deploy to a malformed target.
    withenv("GITHUB_REPOSITORY" => nothing) do
        @test_throws ErrorException deploy_built_docs()
    end
end

@testitem "deploy_built_docs resolves the directory holding build/ (#522)" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    mktempdir() do dir
        # Run from inside `docs/`, or with no build at all: the directory.
        @test DB._default_deploy_root(dir) == dir
        mkpath(joinpath(dir, "build"))
        @test DB._default_deploy_root(dir) == dir
        # Run from the repository root: `docs/`.
        mkpath(joinpath(dir, "docs", "build"))
        @test DB._default_deploy_root(dir) == joinpath(dir, "docs")
    end
end

@testitem "the bibliography page is written from refs.bib" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild
    mktempdir() do dir
        bib = joinpath(dir, "refs.bib")
        dest = joinpath(dir, "reference", "references.md")
        # No refs.bib: no page.
        @test !DB.build_references_page(; bib, dest)
        @test !isfile(dest)
        write(bib, "@article{a, title = {A}, year = {2026}}\n")
        @test DB.build_references_page(; bib, dest)
        page = read(dest, String)
        @test startswith(page, "# [References](@id references)")
        @test occursin("```@bibliography\n```", page)
        # A page the package wrote is kept.
        write(dest, "# Our works\n")
        @test !DB.build_references_page(; bib, dest)
        @test read(dest, String) == "# Our works\n"
    end
end

@testitem "DocsBuild.build_llms_txt emits progressive-disclosure llms.txt and clean per-page Markdown (#637)" begin
    using Test
    using Documenter
    using DocumenterVitepress
    using EpiAwarePackageTools
    using EpiAwarePackageTools: scaffold_inputs
    const DB = EpiAwarePackageTools.DocsBuild

    @eval module _LlmsFixturePkg
    @doc raw"""
        _LlmsFixturePkg

    Module summary fallback for llms.txt.
    """
    _LlmsFixturePkg

    @doc raw"""
        greet(name)

    Return a friendly greeting for `name` of type `T<:AbstractString`.

    Longer second paragraph that should not appear in the llms.txt one-liner.
    """
    greet(name) = "Hello, \$name"

    @doc raw"""
        farewell(name)

    Return a farewell message for `name`.
    """
    farewell(name) = "Bye, \$name"

    @doc raw"""
        _secret()

    Internal helper that must stay out of public API listings.
    """
    _secret() = 42

    export greet, farewell
    end

    @testset "base URL normalisation across subdomain, EpiAware project path, and other orgs" begin
        # Subdomain form (explicit deploy_url)
        @test DB._llms_base_url(
            "censoreddistributions.epiaware.org",
            "EpiAware/CensoredDistributions.jl", "stable"
        ) ==
            "https://censoreddistributions.epiaware.org/stable/"
        @test DB._llms_base_url("https://censoreddistributions.epiaware.org/", "EpiAware/CensoredDistributions.jl", "stable") ==
            "https://censoreddistributions.epiaware.org/stable/"
        # EpiAware project-path form (`deploy_url = nothing` derives
        # `epiaware.org/<Repo>` via `_docs_pages_apex`)
        @test DB._llms_base_url(
            nothing, "EpiAware/ScoringRules.jl",
            "stable"
        ) ==
            "https://epiaware.org/ScoringRules.jl/stable/"
        @test DB._llms_base_url(nothing, "EpiAware/skills", "dev") ==
            "https://epiaware.org/skills/dev/"
        # Non-EpiAware org fallback uses `<owner>.github.io/<Repo>`
        @test DB._llms_base_url(nothing, "OtherOrg/MyPkg.jl", "stable") ==
            "https://otherorg.github.io/MyPkg.jl/stable/"
        @test DB._llms_base_url("epiaware.org/skills", "EpiAware/skills", "") ==
            "https://epiaware.org/skills/"
        @test DB._llms_base_url(nothing, "", "") == ""
    end

    @testset "page path to clean relative Markdown URL mapping (llmstxt.org v2.1)" begin
        @test DB._llms_page_url("index.md") == "index.md"
        @test DB._llms_page_url("/tutorials/index.md") == "tutorials/index.md"
        @test DB._llms_page_url("tutorials\\intro.md") == "tutorials/intro.md"
    end

    @testset "standalone build_llms_txt generation, per-page .md emission, and markdown cleaning" begin
        mktempdir() do dir
            src_dir = joinpath(dir, "src")
            dest_dir = joinpath(dir, "out")
            mkpath(joinpath(src_dir, "tutorials"))
            mkpath(joinpath(src_dir, "lib"))

            write(
                joinpath(src_dir, "index.md"),
                """
                ```@meta
                EditURL = "https://github.com/EpiAware/Fixture.jl/blob/main/README.md"
                ```

                # _LlmsFixturePkg <img src="assets/logo.svg" width="100">

                <!-- badges:start -->
                [![CI](https://example.com/badge.svg)](https://example.com)
                <!-- badges:end -->

                Composable epidemiological helpers in Julia. Second sentence stays out of the blockquote.

                ## Quickstart {#quickstart}

                ```julia
                <!-- literal comment inside fence survives -->
                using _LlmsFixturePkg
                greet("world")
                ```
                """
            )
            write(
                joinpath(src_dir, "tutorials", "intro.md"),
                """
                # Getting started {#intro-anchor}

                ::: tip
                Read this tip.
                :::

                Walk through a minimal greeting workflow. Further details follow below.

                ```@raw html
                <div class="widget">ignore me</div>
                ```
                """
            )
            write(
                joinpath(src_dir, "lib", "public.md"),
                """
                # Public Documentation

                ```@docs
                greet
                ```
                """
            )
            write(
                joinpath(src_dir, "lib", "internals.md"),
                """
                # Internal Documentation

                ```@docs
                _secret
                ```
                """
            )

            pages = Any[
                "Home" => "index.md",
                "Tutorials" => Any["Intro" => "tutorials/intro.md"],
                "Reference" => Any[
                    "Public API" => "lib/public.md",
                    "Internals" => "lib/internals.md",
                ],
            ]

            res = DB.build_llms_txt(
                _LlmsFixturePkg;
                pages = pages,
                src_dir = src_dir,
                dest_dir = dest_dir,
                repo = "EpiAware/Fixture.jl",
                deploy_url = "fixture.epiaware.org",
                base = "stable",
            )
            @test isfile(res.llms)
            @test res.llms == joinpath(dest_dir, "llms.txt")
            # Progressive disclosure: never emit a monolithic llms-full.txt
            # bundle
            @test !isfile(joinpath(dest_dir, "llms-full.txt"))
            # src_dir must never be dirtied with llms.txt
            @test !isfile(joinpath(src_dir, "llms.txt"))

            txt = read(res.llms, String)
            @test startswith(txt, "# _LlmsFixturePkg.jl\n")
            @test occursin(
                "> Composable epidemiological helpers in Julia.",
                txt
            )
            @test !occursin("Second sentence stays out", txt)
            @test occursin("Base URL: https://fixture.epiaware.org/stable/", txt)
            @test occursin("https://github.com/EpiAware/Fixture.jl", txt)
            @test occursin("@doc _LlmsFixturePkg.", txt)
            # llmstxt.org v2.1: H3 preamble note appears before the first H2
            # file-list section
            @test occursin("### Public API", txt)
            @test !occursin(r"^## Public API"m, txt)
            @test findfirst("### Public API", txt) < findfirst(
                "## Tutorials",
                txt
            )
            @test occursin("## Tutorials", txt)
            @test occursin(
                "- [Intro](tutorials/intro.md): Walk through a minimal " *
                    "greeting workflow.",
                txt,
            )
            @test occursin("- [Public API](lib/public.md)", txt)
            # One-line signature / opening docstring line only (not full
            # docstring body)
            @test occursin("`greet`", txt)
            @test occursin(
                "Return a friendly greeting for `name` of type " *
                    "`T<:AbstractString`.", txt
            )
            @test !occursin("Longer second paragraph", txt)
            @test !occursin("`_secret`", txt)

            # Cleaned individual per-page Markdown files land alongside HTML
            # routes in dest_dir
            idx_md = read(joinpath(dest_dir, "index.md"), String)
            @test occursin(
                "Composable epidemiological helpers in Julia.",
                idx_md
            )
            @test !occursin("EditURL =", idx_md)
            @test !occursin("badges:start", idx_md)
            @test !occursin("logo.svg", idx_md)
            @test !occursin("{#quickstart}", idx_md)
            @test occursin(
                "<!-- literal comment inside fence survives -->",
                idx_md
            )

            intro_md = read(joinpath(dest_dir, "tutorials", "intro.md"), String)
            @test occursin(
                "Walk through a minimal greeting workflow.",
                intro_md
            )
            @test !occursin("{#intro-anchor}", intro_md)
            @test !occursin("::: tip", intro_md)
            @test !occursin("<div class=\"widget\">", intro_md)

            pub_md = read(joinpath(dest_dir, "lib", "public.md"), String)
            @test occursin(
                "Return a friendly greeting for `name` of type " *
                    "`T<:AbstractString`.", pub_md
            )
            @test occursin("Longer second paragraph", pub_md)
            @test !occursin("Internal helper that must stay out", pub_md)

            # Public API preamble cap: above `max_api_summaries`, list names
            # compactly without per-symbol descriptions to keep `llms.txt`
            # concise.
            dest_capped = joinpath(dir, "out_capped")
            res_capped = DB.build_llms_txt(
                _LlmsFixturePkg;
                pages = pages,
                src_dir = src_dir,
                dest_dir = dest_capped,
                repo = "EpiAware/Fixture.jl",
                deploy_url = "fixture.epiaware.org",
                base = "stable",
                max_api_summaries = 1,
            )
            txt_capped = read(res_capped.llms, String)
            @test occursin(
                "Public symbols (2): `farewell`, `greet`.",
                txt_capped
            )
            @test !occursin("Return a friendly greeting", txt_capped)
            @test occursin("[Public API](lib/public.md)", txt_capped)
        end
    end

    @testset "nested VitePress containers track depth without inverting trailing prose" begin
        raw = """
        # Nested callouts

        :::: tip Outer tip
        Outer line.

        ::: details Inner details
        Inner line.
        :::

        Still inside outer tip.
        ::::

        Normal trailing paragraph stays unquoted.
        """
        cleaned = DB._clean_markdown_for_llms(raw)
        @test !occursin(":::", cleaned)
        @test occursin("> Outer line.", cleaned)
        @test occursin("> Inner line.", cleaned)
        @test occursin("> Still inside outer tip.", cleaned)
        @test occursin("\nNormal trailing paragraph stays unquoted.\n", cleaned)
        @test !occursin("> Normal trailing paragraph", cleaned)
    end

    @testset "real DocumenterVitepress .documenter/ output strips all HTML/Vue tags outside code" begin
        # `@docs` blocks resolve `EpiAwarePackageTools.…` in `Main`, which a
        # TestItemRunner sandbox does not populate. Bind it as `run_doctests`
        # does, only when absent, so the docstrings are found whatever ran
        # before this item.
        isdefined(Main, :EpiAwarePackageTools) ||
            Core.eval(
            Main, :(const EpiAwarePackageTools = $EpiAwarePackageTools)
        )
        mktempdir() do raw_dir
            # Resolve macOS `/var` -> `/private/var` symlink so
            # DocumenterVitepress's `relpath(page.build, builddir)` sees a
            # single canonical root.
            dir = realpath(raw_dir)
            docs_dir = joinpath(dir, "docs")
            src_dir = joinpath(docs_dir, "src")
            mkpath(joinpath(src_dir, "tutorials"))
            mkpath(joinpath(src_dir, "lib"))
            # The oldest DocumenterVitepress the downgrade job resolves runs
            # `git tag` without catching its failure, which outside a
            # repository aborts the build.
            run(
                pipeline(`git init -q $dir`; stdout = devnull, stderr = devnull)
            )

            write(
                joinpath(src_dir, "index.md"),
                """
                # EpiAwarePackageTools

                Shared test and documentation tooling for EpiAware Julia packages.
                """
            )
            write(
                joinpath(src_dir, "tutorials", "guide.md"),
                """
                # Guide

                Walk through `build_llms_txt` with type bound `T<:AbstractString`.

                !!! tip "Careful"
                    Prefer `build_llms_txt` over custom HTML scrapers.

                ```@docs
                EpiAwarePackageTools.DocsBuild.build_llms_txt
                ```
                """
            )
            write(
                joinpath(src_dir, "lib", "public.md"),
                """
                # Public API

                ```@docs
                EpiAwarePackageTools.scaffold
                ```
                """
            )
            write(
                joinpath(src_dir, "lib", "internals.md"),
                """
                # Internals

                ```@docs
                EpiAwarePackageTools.DocsBuild._guard_empty_anchors
                ```
                """
            )

            pages = Any[
                "Home" => "index.md",
                "Tutorials" => Any["Guide" => "tutorials/guide.md"],
                "Reference" => Any[
                    "Public API" => "lib/public.md",
                    "Internals" => "lib/internals.md",
                ],
            ]

            Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do
                Documenter.makedocs(;
                    root = docs_dir,
                    sitename = "EpiAwarePackageTools.jl",
                    modules = [
                        EpiAwarePackageTools,
                        EpiAwarePackageTools.DocsBuild,
                    ],
                    pages = pages,
                    clean = true,
                    doctest = false,
                    checkdocs = :none,
                    remotes = nothing,
                    warnonly = true,
                    format = DocumenterVitepress.MarkdownVitepress(;
                        repo = "github.com/EpiAware/EpiAwarePackageTools.jl",
                        devbranch = "main",
                        devurl = "dev",
                        deploy_url = nothing,
                        build_vitepress = false,
                        install_npm = false,
                    ),
                )
            end

            built_md_dir = joinpath(docs_dir, "build", ".documenter")
            @test isdir(built_md_dir)
            raw_guide = read(
                joinpath(built_md_dir, "tutorials", "guide.md"),
                String
            )
            # Confirm real DocumenterVitepress staged Markdown actually emits
            # `<details>`, `<summary>`, `<Badge>`, `<a ...>` HTML chrome.
            @test occursin(
                "<details class='jldocstring custom-block'",
                raw_guide
            )
            @test occursin("<summary>", raw_guide)
            @test occursin("<Badge", raw_guide)

            dest_dir = joinpath(dir, "out")
            res = DB.build_llms_txt(
                EpiAwarePackageTools;
                pages = pages,
                src_dir = src_dir,
                dest_dir = dest_dir,
                repo = "EpiAware/EpiAwarePackageTools.jl",
                deploy_url = nothing,
                base = "stable",
                built_md_dir = built_md_dir,
            )

            # Strip fenced code blocks and inline backtick code spans, then
            # assert zero HTML/Vue tags (and zero bare `<` on Documenter-staged
            # pages) remain.
            function prose_without_code(md::AbstractString)
                out = IOBuffer()
                in_fence = false
                for l in split(md, '\n')
                    if occursin(r"^\s*(`{3,}|~{3,})", l)
                        in_fence = !in_fence
                        continue
                    end
                    in_fence && continue
                    println(out, replace(l, r"`[^`]*`" => ""))
                end
                return String(take!(out))
            end

            for rel in ("index.md", "tutorials/guide.md", "lib/internals.md")
                cleaned = read(joinpath(dest_dir, split(rel, '/')...), String)
                prose = prose_without_code(cleaned)
                @test !occursin("<", prose)
                @test !startswith(cleaned, "---\n")
            end
            pub_cleaned = read(joinpath(dest_dir, "lib", "public.md"), String)
            html_tags = Regex(
                raw"</?(?:details|summary|Badge|a|span|div|img|script|style|" *
                    raw"ClientOnly|video)\b",
                "i"
            )
            @test !occursin(html_tags, prose_without_code(pub_cleaned))

            guide_cleaned = read(
                joinpath(dest_dir, "tutorials", "guide.md"),
                String
            )
            @test occursin("build_llms_txt", guide_cleaned)
            @test occursin("`T<:AbstractString`", guide_cleaned)
            @test occursin("progressive-disclosure", guide_cleaned)
            @test !occursin("<details", guide_cleaned)
            @test !occursin("<Badge", guide_cleaned)
            @test !occursin("<summary", guide_cleaned)

            internals_cleaned = read(
                joinpath(dest_dir, "lib", "internals.md"),
                String
            )
            @test occursin("_guard_empty_anchors", internals_cleaned)
            @test occursin("empty anchor id", internals_cleaned)
            @test !occursin("<details", internals_cleaned)

            # Project-pages canonical URL derived automatically when deploy_url
            # === nothing
            llms_txt = read(res.llms, String)
            @test occursin("Base URL: https://epiaware.org/EpiAwarePackageTools.jl/stable/", llms_txt)
        end
    end

    @testset "_emit_llms_to_build writes .nojekyll, handles multi-base, and isolates failures" begin
        mktempdir() do dir
            src_dir = joinpath(dir, "src")
            build_dir = joinpath(dir, "build")
            mkpath(src_dir)
            write(
                joinpath(src_dir, "index.md"), "# _LlmsFixturePkg\n\nShort " *
                    "summary.\n"
            )
            pages = Any["Home" => "index.md"]

            # Case 1: VitePress multi-base build (`bases.txt` -> build/1,
            # build/2)
            mkpath(joinpath(build_dir, "1"))
            mkpath(joinpath(build_dir, "2"))
            write(joinpath(build_dir, "bases.txt"), "v1.0.0\nstable\n")

            emitted = DB._emit_llms_to_build(
                _LlmsFixturePkg;
                pages = pages,
                src_dir = src_dir,
                build_dir = build_dir,
                repo = "EpiAware/Fixture.jl",
                deploy_url = "fixture.epiaware.org",
            )
            @test length(emitted) == 2
            @test isfile(joinpath(build_dir, "1", "llms.txt"))
            @test isfile(joinpath(build_dir, "1", "index.md"))
            @test isfile(joinpath(build_dir, "1", ".nojekyll"))
            @test !isfile(joinpath(build_dir, "1", "llms-full.txt"))
            @test isfile(joinpath(build_dir, "2", "llms.txt"))
            @test isfile(joinpath(build_dir, "2", "index.md"))
            @test isfile(joinpath(build_dir, "2", ".nojekyll"))
            @test !isfile(joinpath(build_dir, "2", "llms-full.txt"))
            @test occursin("Base URL: https://fixture.epiaware.org/v1.0.0/", read(joinpath(build_dir, "1", "llms.txt"), String))
            @test occursin(
                "- [Home](index.md)", read(
                    joinpath(
                        build_dir, "1",
                        "llms.txt"
                    ), String
                )
            )
            @test occursin("Base URL: https://fixture.epiaware.org/stable/", read(joinpath(build_dir, "2", "llms.txt"), String))
            @test !isfile(joinpath(src_dir, "llms.txt"))

            # Case 2: Non-VitePress build (`build_vitepress = false`, no
            # bases.txt)
            build_plain = joinpath(dir, "build_plain")
            mkpath(build_plain)
            emitted_plain = DB._emit_llms_to_build(
                _LlmsFixturePkg;
                pages = pages,
                src_dir = src_dir,
                build_dir = build_plain,
                repo = "EpiAware/Fixture.jl",
                deploy_url = nothing,
            )
            @test length(emitted_plain) == 1
            @test isfile(joinpath(build_plain, "llms.txt"))
            @test isfile(joinpath(build_plain, "index.md"))
            @test isfile(joinpath(build_plain, ".nojekyll"))
            @test !isfile(joinpath(build_plain, "llms-full.txt"))
            @test occursin("Base URL: https://epiaware.org/Fixture.jl/", read(joinpath(build_plain, "llms.txt"), String))

            # Case 3: Failure isolation — an unwritable path logs a warning and
            # returns cleanly instead of aborting the docs deploy.
            blocker = joinpath(dir, "not_a_dir")
            write(blocker, "blocking file")
            emitted_err = @test_logs (
                :warn,
                r"Failed to generate llms\.txt",
            ) DB._emit_llms_to_build(
                _LlmsFixturePkg;
                pages = pages,
                src_dir = src_dir,
                build_dir = blocker,
                repo = "EpiAware/Fixture.jl",
            )
            @test isempty(emitted_err)
            @test_throws Exception DB._emit_llms_to_build(
                _LlmsFixturePkg;
                pages = pages,
                src_dir = src_dir,
                build_dir = blocker,
                repo = "EpiAware/Fixture.jl",
                strict = true,
            )
        end
    end

    @testset "_ensure_gh_pages_nojekyll adds .nojekyll idempotently on gh-pages" begin
        # Without GITHUB_TOKEN and without an explicit remote_url, it is a safe
        # no-op.
        withenv("GITHUB_TOKEN" => nothing) do
            @test DB._ensure_gh_pages_nojekyll("EpiAware/Fixture.jl") == false
        end

        mktempdir() do dir
            bare = joinpath(dir, "remote.git")
            seed = joinpath(dir, "seed")
            run(
                pipeline(
                    `git init --bare --quiet $bare`; stdout = devnull,
                    stderr = devnull
                )
            )
            run(
                pipeline(
                    `git clone --quiet $bare $seed`; stdout = devnull,
                    stderr = devnull
                )
            )
            run(
                pipeline(
                    `git -C $seed checkout --quiet -b gh-pages`;
                    stdout = devnull, stderr = devnull
                )
            )
            write(
                joinpath(seed, "index.html"),
                "<meta http-equiv=\"refresh\" " *
                    "content=\"0; url=./stable/\"/>\n"
            )
            run(
                pipeline(
                    `git -C $seed add index.html`; stdout = devnull,
                    stderr = devnull
                )
            )
            committer = `-c user.name=test -c user.email=test@example.com`
            run(
                pipeline(
                    `git -C $seed $committer commit -q -m seed`;
                    stdout = devnull, stderr = devnull
                )
            )
            run(
                pipeline(
                    `git -C $seed push --quiet origin gh-pages`;
                    stdout = devnull, stderr = devnull
                )
            )

            # First run adds `.nojekyll` to gh-pages root and pushes.
            ensure() = DB._ensure_gh_pages_nojekyll(
                "EpiAware/Fixture.jl"; remote_url = bare
            )
            @test ensure() == true
            listing = `git -C $bare ls-tree --name-only gh-pages`
            tree_files = split(readchomp(listing), '\n')
            @test ".nojekyll" in tree_files
            rev_after_first = readchomp(`git -C $bare rev-parse gh-pages`)

            # Second run is a clean no-op (no extra commit).
            @test ensure() == false
            rev_now = readchomp(`git -C $bare rev-parse gh-pages`)
            @test rev_now == rev_after_first

            # Non-existent branch returns false cleanly without throwing.
            @test DB._ensure_gh_pages_nojekyll(
                "EpiAware/Fixture.jl";
                branch = "missing-branch", remote_url = bare
            ) == false
        end
    end

    @testset "real EpiAwarePackageTools module (DocStringExtensions templates + public bindings)" begin
        mktempdir() do dir
            src_dir = joinpath(dir, "src")
            dest_dir = joinpath(dir, "out")
            mkpath(src_dir)
            write(
                joinpath(src_dir, "index.md"), "# " *
                    "EpiAwarePackageTools\n\nShared test tooling.\n"
            )
            pages = Any[
                "Home" => "index.md",
                "Reference" => Any["Public API" => "lib/public.md"],
            ]
            res = DB.build_llms_txt(
                EpiAwarePackageTools;
                pages = pages,
                src_dir = src_dir,
                dest_dir = dest_dir,
                repo = "EpiAware/EpiAwarePackageTools.jl",
                deploy_url = "epiawarepackagetools.epiaware.org",
                base = "stable",
            )
            txt = read(res.llms, String)
            @test startswith(txt, "# EpiAwarePackageTools.jl\n")
            @test occursin("`scaffold`", txt)
            @test occursin("`build_docs`", txt)
            @test !occursin("Template{:before}", txt)
            if VERSION >= v"1.11"
                @test occursin("`update`", txt)
            end
            pub_md = read(joinpath(dest_dir, "lib", "public.md"), String)
            @test occursin("## `scaffold`", pub_md)
            @test !occursin("Template{:before}", pub_md)

            # Multi-line indented signatures containing interpolated literals
            # (e.g. `org = $(repr(DEFAULT_ORG))`) must be skipped cleanly and
            # `(@ref)` wrappers stripped from one-liners.
            si_one = DB._docstring_one_liner(
                DB._binding_doc_markdown(EpiAwarePackageTools, :scaffold_inputs)
            )
            @test startswith(
                si_one, "Resolve the placeholder substitution " *
                    "values"
            )
            @test !occursin("(@ref)", si_one)
            sc_one = DB._docstring_one_liner(
                DB._binding_doc_markdown(EpiAwarePackageTools, :setup_checklist)
            )
            @test startswith(sc_one, "Print the manual setup steps")
            @test !occursin("(@ref)", sc_one)
        end
    end
end

@testitem "a crashed heavy tutorial keeps its output (#662)" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild
    jl = Base.julia_cmd()

    @testset "_run_tail keeps the last lines and the exit status" begin
        loop = `$jl -e 'for i in 1:5; println("line ", i); end'`
        res = DB._run_tail(loop; n = 3)
        @test res.ok
        @test res.tail == ["line 3", "line 4", "line 5"]
        res = DB._run_tail(`$jl -e 'println("before"); exit(3)'`)
        @test !res.ok
        @test res.exitcode == 3
        @test res.signal == 0
        @test res.tail == ["before"]
        @test DB._describe_exit(res) == "exit code 3"
    end

    if !Sys.iswindows()
        @testset "a signalled tutorial reports the signal and its output" begin
            mktempdir() do dir
                docs_dir = joinpath(dir, "docs")
                tutorials_dir = joinpath(docs_dir, "src", "tutorials")
                mkpath(tutorials_dir)
                runner = joinpath(docs_dir, "runner.jl")
                write(
                    runner,
                    "println(\"entering cell two\")\n" *
                        "ccall(:raise, Cint, (Cint,), 9)\n"
                )
                write(joinpath(tutorials_dir, "crashy.jl"), "nothing\n")
                err = try
                    DB._run_heavy_tutorials_serially(
                        jl, runner, docs_dir, tutorials_dir, ["crashy.jl"],
                        Dict{String, String}(), "1"
                    )
                    nothing
                catch e
                    e
                end
                @test err isa ErrorException
                @test occursin("crashy.jl failed to execute", err.msg)
                @test occursin("killed by signal 9", err.msg)
                @test occursin("entering cell two", err.msg)
            end
        end
    end

    @testset "an ordinary failure reports its last output without a rerun" begin
        mktempdir() do dir
            docs_dir = joinpath(dir, "docs")
            tutorials_dir = joinpath(docs_dir, "src", "tutorials")
            mkpath(tutorials_dir)
            runner = joinpath(docs_dir, "runner.jl")
            write(runner, "println(\"rendering failed here\"); exit(1)\n")
            write(
                joinpath(tutorials_dir, "plain.jl"),
                "println(\"never printed\")\n"
            )
            err = try
                DB._run_heavy_tutorials_serially(
                    jl, runner, docs_dir, tutorials_dir, ["plain.jl"],
                    Dict{String, String}(), "1"
                )
                nothing
            catch e
                e
            end
            @test err isa ErrorException
            @test occursin("exit code 1", err.msg)
            @test occursin("rendering failed here", err.msg)
            @test !occursin("never printed", err.msg)
        end
    end
end

@testitem "build_index strips a logo picture block whole" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    mktempdir() do dir
        readme = joinpath(dir, "README.md")
        write(
            readme,
            """
            # Pkg

            <picture>
              <source media="(prefers-color-scheme: dark)"
                srcset="docs/src/assets/logo-dark.svg">
              <img src="docs/src/assets/logo.svg" width="150" alt="Pkg logo">
            </picture>

            Body text.

            <picture><img src="other.png" alt="kept"></picture>
            """
        )
        dest = joinpath(dir, "index.md")
        DB.build_index(;
            readme = readme, dest = dest, repo = "Org/Pkg.jl",
            execute = false
        )
        out = read(dest, String)
        @test !occursin("logo", out)
        @test !occursin("<source", out)
        @test occursin("Body text.", out)
        # A picture that is not the logo stays.
        @test occursin("other.png", out)
    end
end

@testitem "build_index keeps the contributors table as raw HTML" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    mktempdir() do dir
        readme = joinpath(dir, "README.md")
        write(
            readme,
            """
            # Pkg

            ## Contributors

            <!-- ALL-CONTRIBUTORS-LIST:START - Do not remove or modify -->
            <!-- prettier-ignore-start -->
            <table>
              <tbody><tr><td>ada</td></tr></tbody>
            </table>
            <!-- prettier-ignore-end -->

            <!-- ALL-CONTRIBUTORS-LIST:END -->
            """
        )
        dest = joinpath(dir, "index.md")
        DB.build_index(;
            readme = readme, dest = dest, repo = "Org/Pkg.jl",
            execute = false
        )
        out = read(dest, String)
        @test occursin("```@raw html\n<table>\n", out)
        @test occursin("</table>\n```\n", out)
        @test !occursin("<!--", out)
    end
end

@testitem "build_index leaves environment-changing and REPL fences as code" begin
    using Test
    using EpiAwarePackageTools
    const DB = EpiAwarePackageTools.DocsBuild

    mktempdir() do dir
        readme = joinpath(dir, "README.md")
        fence = "```"
        write(
            readme,
            """
            # Pkg

            $(fence)julia
            using Pkg
            Pkg.add(url = "https://github.com/Org/Pkg.jl")
            $(fence)

            $(fence)julia
            x = 1 + 1
            $(fence)

            $(fence)julia-repl
            julia> 1 + 1
            2
            $(fence)

            $(fence)julia
            using Pkg
            Pkg.status()
            $(fence)
            """
        )
        dest = joinpath(dir, "index.md")
        DB.build_index(;
            readme = readme, dest = dest, repo = "Org/Pkg.jl", execute = true
        )
        out = read(dest, String)
        # Only the plain computation and the read-only Pkg call run.
        @test count("```@example readme", out) == 2
        @test occursin("x = 1 + 1", split(out, "```@example readme")[2])
        @test occursin("Pkg.status()", split(out, "```@example readme")[3])
        # The install snippet and the REPL transcript stay plain code.
        @test occursin("```julia\nusing Pkg\nPkg.add(url", out)
        @test occursin("```julia-repl\njulia> 1 + 1", out)
        # Without `execute` nothing changes.
        DB.build_index(;
            readme = readme, dest = dest, repo = "Org/Pkg.jl", execute = false
        )
        @test !occursin("@example", read(dest, String))
    end
end

@testitem "build_api_pages: signatures may name modules Main lacks" begin
    using Test
    using Documenter: Documenter
    using EpiAwarePackageTools
    using Random
    const DB = EpiAwarePackageTools.DocsBuild

    module PkgSig
    using Random: Random
    "A thing."
    struct OwnType end
    "PkgSig's own docstring."
    Random.rand(::Random.AbstractRNG, ::OwnType) = 1
    export OwnType
    end

    dir = mktempdir()
    src = joinpath(dir, "src")
    DB.build_api_pages(PkgSig, joinpath(src, "lib"))
    write(joinpath(src, "index.md"), "# Home\n\nHome.\n")
    Documenter.makedocs(;
        root = dir, sitename = "PkgSig", modules = [PkgSig],
        pages = ["index.md", "lib/public.md", "lib/internals.md"],
        remotes = nothing, doctest = false, warnonly = true,
        format = Documenter.HTML(; prettyurls = false, edit_link = nothing)
    )
    html = read(joinpath(dir, "build", "lib", "internals.html"), String) *
        read(joinpath(dir, "build", "lib", "public.html"), String)
    @test occursin("own docstring", html)
end

@testitem "build_api_pages: a type imported by name, not its module" begin
    using Test
    using Documenter: Documenter
    using EpiAwarePackageTools
    using Random
    const DB = EpiAwarePackageTools.DocsBuild

    module PkgNamed
    using Random: AbstractRNG
    "A thing."
    struct OwnType end
    "PkgNamed's own docstring."
    Base.rand(::AbstractRNG, ::OwnType) = 1
    export OwnType
    end

    dir = mktempdir()
    src = joinpath(dir, "src")
    @test_logs match_mode = :any min_level = Base.CoreLogging.Warn begin
        DB.build_api_pages(PkgNamed, joinpath(src, "lib"))
    end
    pages = read(joinpath(src, "lib", "internals.md"), String) *
        read(joinpath(src, "lib", "public.md"), String)
    @test occursin("PkgNamed.rand(::AbstractRNG", pages)

    write(joinpath(src, "index.md"), "# Home\n\nHome.\n")
    Documenter.makedocs(;
        root = dir, sitename = "PkgNamed", modules = [PkgNamed],
        pages = ["index.md", "lib/public.md", "lib/internals.md"],
        remotes = nothing, doctest = false, warnonly = true,
        format = Documenter.HTML(; prettyurls = false, edit_link = nothing)
    )
    html = read(joinpath(dir, "build", "lib", "internals.html"), String) *
        read(joinpath(dir, "build", "lib", "public.html"), String)
    @test occursin("own docstring", html)
end
