# A bare `update(dir)` recovers the choices a package committed, so a
# scheduled sync stays idempotent (#462, #335, #372, #455).

@testitem "update recovers repo and docs_timeout (#462)" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: scaffold, update, scaffold_inputs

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
    function _git_remote!(dir, url)
        run(pipeline(`git -C $dir init -q`; stderr = devnull))
        run(`git -C $dir remote add origin $url`)
        return dir
    end

    @testset "repo comes back from the git remote" begin
        mktempdir() do dir
            _fake_pkg(dir)
            _git_remote!(dir, "https://github.com/seabbs/Wombat.jl.git")
            @test scaffold_inputs(dir).REPO == "seabbs/Wombat.jl"
        end
        mktempdir() do dir
            _fake_pkg(dir)
            _git_remote!(dir, "git@github.com:seabbs/Wombat.jl.git")
            @test scaffold_inputs(dir).REPO == "seabbs/Wombat.jl"
            # An explicit value still wins.
            @test scaffold_inputs(dir; repo = "x/Wombat.jl").REPO ==
                "x/Wombat.jl"
        end
    end

    @testset "repo falls back to the committed badge slug" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; repo = "seabbs/Wombat.jl")
            @test scaffold_inputs(dir).REPO == "seabbs/Wombat.jl"
            update(dir)
            @test occursin(
                "seabbs/Wombat.jl",
                read(_dest(dir, "README.md"), String)
            )
            @test !occursin(
                "EpiAware/Wombat.jl",
                read(_dest(dir, "README.md"), String)
            )
        end
    end

    @testset "the badge wins over a fork origin" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; repo = "seabbs/Wombat.jl")
            _git_remote!(dir, "https://github.com/contributor/Wombat.jl.git")
            @test scaffold_inputs(dir).REPO == "seabbs/Wombat.jl"
        end
    end

    @testset "no remote and no badge keeps the org default" begin
        mktempdir() do dir
            _fake_pkg(dir)
            @test scaffold_inputs(dir).REPO == "EpiAware/Wombat.jl"
            @test scaffold_inputs(dir; org = "foo").REPO == "foo/Wombat.jl"
        end
    end

    @testset "docs_timeout is read back from the document caller" begin
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir; docs_timeout = 90)
            doc = _dest(dir, ".github/workflows/document.yaml")
            @test occursin("timeout_minutes: 90", read(doc, String))
            update(dir)
            @test occursin("timeout_minutes: 90", read(doc, String))
            # An explicit value wins over the committed one.
            update(dir; docs_timeout = 60)
            @test occursin("timeout_minutes: 60", read(doc, String))
        end
        mktempdir() do dir
            _fake_pkg(dir)
            scaffold(dir)
            update(dir)
            @test !occursin(
                "timeout_minutes",
                read(
                    _dest(dir, ".github/workflows/document.yaml"), String
                )
            )
        end
    end
end

@testitem "downgrade-compat detection ignores the caller filename (#335)" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: scaffold, _detect_downgrade_compat

    _dest(dir, rel) = joinpath(dir, split(rel, '/')...)
    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = false)
        tf = _dest(dir, ".github/workflows/test.yaml")
        txt = read(tf, String)
        @test _detect_downgrade_compat(dir)
        local_caller = replace(
            txt,
            r"uses: EpiAware/\.github/\.github/workflows/downgrade\.yml@\S+" =>
                "uses: ./.github/workflows/downgrade.yaml"
        )
        @test local_caller != txt
        write(tf, local_caller)
        @test _detect_downgrade_compat(dir)
        # Job removed outright: still an opt-out.
        write(tf, replace(txt, r"\n\n  downgrade-compat:.*"s => "\n"))
        @test !_detect_downgrade_compat(dir)
    end
end

@testitem "ad = false then ad = true warns about the missing registration (#372)" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: scaffold, update

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; ad = false)
        cfg = read(joinpath(dir, "docs", "docs_config.jl"), String)
        @test !occursin("\"ad-comparison.jl\"", cfg)
        local res
        @test_logs (:warn, r"ad-comparison\.jl") match_mode = :any begin
            res = update(dir; ad = true)
        end
        gap = filter(w -> occursin("HEAVY_BENCHMARKS", w), res.warnings)
        @test length(gap) == 1
        @test occursin("BENCHMARK_STUBS", only(gap))
    end
end

@testitem "template-sync names the kit at EpiAware for any org (#455)" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: scaffold

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; org = "seabbs", ad = false)
        txt = read(
            joinpath(dir, ".github", "workflows", "template-sync.yaml"),
            String
        )
        @test !occursin("github.com/seabbs/EpiAwarePackageTools", txt)
    end
end
