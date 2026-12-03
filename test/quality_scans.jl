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

@testitem "test_jet skips when the JET env cannot be instantiated" begin
    using Test
    using EpiAwarePackageTools
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "[deps]\nJSON = \"682c06a0-de6a-54ab-a142-c8b1cf79cde6\"\n" *
                "[compat]\nJSON = \"999\"\n"
        )
        write(joinpath(dir, "runtests.jl"), "exit(0)\n")
        err = EpiAwarePackageTools._instantiate_isolated_env(dir)
        @test err isa String
        # Skipped (broken), not failed or errored.
        ts = withenv("JULIA_CI_EXPERIMENTAL" => "false") do
            @testset "wrapper" begin
                test_jet(EpiAwarePackageTools; env = dir, skip_experimental = false)
            end
        end
        @test ts.n_passed == 0
    end
end

@testitem "README scans skip git-ignored files" begin
    using Test
    using EpiAwarePackageTools
    git = Sys.which("git")
    git === nothing && return
    mktempdir() do dir
        run(`$git -C $dir init -q`)
        write(joinpath(dir, ".gitignore"), "generated.md\n")
        banned = "A comprehensive, robust tool that leverages a novel landscape.\n"
        write(joinpath(dir, "generated.md"), "# T\n\n$banned")
        write(joinpath(dir, "tracked.md"), "# T\n\nA small tool.\n")
        @test EpiAwarePackageTools._git_ignored(joinpath(dir, "generated.md"))
        @test !EpiAwarePackageTools._git_ignored(joinpath(dir, "tracked.md"))
        # Would fail on the banned words if scanned.
        test_readme_prose(joinpath(dir, "generated.md"))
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
    body = read(joinpath(root, "templates", "test", "package", "quality.jl"), String)
    @test !occursin("in-process", body)
    @test occursin("\"formatter\"", body)
end
