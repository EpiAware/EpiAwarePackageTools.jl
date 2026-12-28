@testsnippet Tally begin
    using Test
    # A testset that tallies Pass and Fail/Error and drops Broken, so a check
    # that skips on purpose is asserted without adding to the suite's broken
    # count. A nested set folds its tally into its parent; the outermost set is
    # returned as it is, never throwing.
    mutable struct TallySet <: Test.AbstractTestSet
        description::String
        fails::Int
        passes::Int
    end
    TallySet(desc::String; kwargs...) = TallySet(desc, 0, 0)
    function Test.record(ts::TallySet, child::TallySet)
        ts.fails += child.fails
        ts.passes += child.passes
        return child
    end
    function Test.record(ts::TallySet, res::Test.Result)
        res isa Test.Pass && (ts.passes += 1)
        (res isa Test.Fail || res isa Test.Error) && (ts.fails += 1)
        return res
    end
    function Test.finish(ts::TallySet)
        Test.get_testset_depth() > 0 && Test.record(Test.get_testset(), ts)
        return ts
    end
    tally(f) = @testset TallySet "tally" begin
        f()
    end
end

# Quality-check behaviour: JET skip policy (#563), the managed formatting
# item's isolated env (#519), git-ignored files in the README scans (#565),
# and qualified cross-references (#535).

@testitem "test_jet skip policy follows the Julia in use" begin
    using Test
    using EpiAwarePackageTools
    skip = EpiAwarePackageTools._jet_skip_reason
    # A stable release is never skipped on a fixed version bound.
    @test skip(; version = v"1.13.0", experimental = "false") === nothing
    @test skip(; version = v"1.99.0", experimental = "false") === nothing
    # Pre-release Julia and the experimental flag are skipped.
    @test skip(; version = v"1.14.0-DEV.1", experimental = "false") isa String
    @test skip(; version = v"1.12.1", experimental = "true") isa String
end

@testitem "test_jet skips only when JET has no version" setup = [Tally] begin
    using Test
    using EpiAwarePackageTools
    const JET_UUID = "c3a54625-cd67-489e-a8e7-0a5a0ff4e31b"
    const JSON_UUID = "682c06a0-de6a-54ab-a142-c8b1cf79cde6"
    # An environment with each `(name, uuid, bound)` as a dependency.
    function jet_env(deps...)
        dir = mktempdir()
        write(
            joinpath(dir, "Project.toml"),
            "[deps]\n" * join("$n = \"$u\"\n" for (n, u, _) in deps) *
                "[compat]\n" *
                join("$n = \"$b\"\n" for (n, _, b) in deps if b != "")
        )
        write(joinpath(dir, "runtests.jl"), "exit(0)\n")
        return dir
    end
    function run_jet(dir)
        return withenv("JULIA_CI_EXPERIMENTAL" => "false") do
            tally() do
                test_jet(
                    EpiAwarePackageTools; env = dir,
                    skip_experimental = false
                )
            end
        end
    end
    # No JET version: skipped (broken), not failed or errored.
    ts = run_jet(jet_env(("JET", JET_UUID, "999")))
    @test ts.passes == 0
    @test ts.fails == 0
    # Another dependency that cannot resolve is an error.
    ts = run_jet(jet_env(("JSON", JSON_UUID, "999")))
    @test ts.passes == 0
    @test ts.fails == 1
    # So it is beside a JET that resolves on its own, on a Julia that has one.
    unsupported = EpiAwarePackageTools._jet_unsupported
    if !unsupported(jet_env(("JET", JET_UUID, "")))
        @test !unsupported(
            jet_env(("JET", JET_UUID, ""), ("JSON", JSON_UUID, "999"))
        )
    end
end

@testitem "README scans skip git-ignored files" setup = [Tally] begin
    using Test
    using EpiAwarePackageTools
    git = Sys.which("git")
    git === nothing && return
    mktempdir() do dir
        run(`$git -C $dir init -q`)
        write(joinpath(dir, ".gitignore"), "generated.md\n")
        banned = "A comprehensive, robust tool that leverages a novel " *
            "landscape.\n"
        write(joinpath(dir, "generated.md"), "# T\n\n$banned")
        write(joinpath(dir, "tracked.md"), "# T\n\nA small tool.\n")
        @test EpiAwarePackageTools._git_ignored(joinpath(dir, "generated.md"))
        @test !EpiAwarePackageTools._git_ignored(joinpath(dir, "tracked.md"))
        # Would fail on the banned words if scanned.
        generated = joinpath(dir, "generated.md")
        @test tally(() -> test_readme_prose(generated)).fails == 0
    end
    # Outside a git repository nothing is treated as ignored.
    mktempdir() do dir
        write(joinpath(dir, "a.md"), "x\n")
        @test !EpiAwarePackageTools._git_ignored(joinpath(dir, "a.md"))
    end
end

@testitem "qualified cross-references resolve against the module" begin
    using Test
    using EpiAwarePackageTools
    resolves = EpiAwarePackageTools._crossref_resolves
    M = EpiAwarePackageTools
    @test resolves(M, "EpiAwarePackageTools.test_jet")
    @test resolves(M, "EpiAwarePackageTools.DocsBuild._tutorial_sources")
    @test resolves(M, "DocsBuild._tutorial_sources")
    @test !resolves(M, "EpiAwarePackageTools.no_such_name")
    @test !resolves(M, "NoSuchModule.test_jet")
    @test !resolves(M, "test_jet")
end

@testitem "managed formatting item defaults to the isolated env" begin
    using Test
    using EpiAwarePackageTools
    root = pkgdir(EpiAwarePackageTools)
    body = read(
        joinpath(root, "templates", "test", "package", "quality.jl"),
        String
    )
    @test !occursin("in-process", body)
    @test occursin("\"formatter\"", body)
end
