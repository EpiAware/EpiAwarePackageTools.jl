# Exercise the generic benchmark-reporting harness over small synthetic
# inputs. The point is to check the reporting logic (ratio formatting, comment
# structure) without running any real benchmarks, so the inputs are hand-built
# result dicts and a tiny BenchmarkGroup.

@testitem "Benchmarks" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools.Benchmarks
    using EpiAwarePackageTools.Benchmarks: compare_comment, run_suite,
        fmt_time, fmt_ratio
    using BenchmarkTools

    @testset "fmt_time scales by magnitude" begin
        @test fmt_time(NaN) == "—"
        @test endswith(fmt_time(500.0), "ns")
        @test endswith(fmt_time(5.0e3), "μs")
        @test endswith(fmt_time(5.0e6), "ms")
        @test endswith(fmt_time(5.0e9), "s")
    end

    @testset "fmt_ratio rounds and handles NaN" begin
        @test fmt_ratio(NaN) == "—"
        @test fmt_ratio(1.23456) == "1.235"
    end

    @testset "compare_comment over two saved BenchmarkTools files" begin
        # Build two tiny suites that differ in timing only via the saved
        # trials; saving and reloading exercises the BenchmarkTools path.
        function save_group(path; op_evals)
            suite = BenchmarkTools.BenchmarkGroup()
            suite["core"]["op"] = @benchmarkable sum($(rand(op_evals)))
            tuned = BenchmarkTools.run(suite; samples = 5, seconds = 1)
            BenchmarkTools.save(path, tuned)
        end
        dir = mktempdir()
        base_f = joinpath(dir, "base.json")
        pr_f = joinpath(dir, "pr.json")
        save_group(base_f; op_evals = 10)
        save_group(pr_f; op_evals = 10)
        md = compare_comment(
            pr_f, base_f;
            backend_order = ["ForwardDiff"]
        )
        @test occursin("Benchmark comparison vs base", md)
        @test occursin("<!-- benchmark-comparison -->", md)
        @test occursin("Evaluation", md)
        @test occursin("core / op", md)
        @test occursin("<details>", md)
    end

    @testset "regressions flags benchmarks at or above the threshold" begin
        using EpiAwarePackageTools.Benchmarks: regressions
        # A trial whose only sample takes `t` nanoseconds.
        function trial(t)
            tr = BenchmarkTools.Trial(BenchmarkTools.Parameters())
            push!(tr, t, 0.0, 0, 0)
            return tr
        end
        function save(path, times)
            g = BenchmarkTools.BenchmarkGroup()
            g["core"] = BenchmarkTools.BenchmarkGroup()
            for (k, t) in times
                g["core"][k] = trial(t)
            end
            BenchmarkTools.save(path, g)
            return path
        end
        dir = mktempdir()
        base_f = save(
            joinpath(dir, "base.json"),
            [
                "same" => 100.0, "slow" => 150.0, "edge" => 100.0,
                "faster" => 100.0, "gone" => 100.0,
            ]
        )
        pr_f = save(
            joinpath(dir, "pr.json"),
            [
                "same" => 100.0, "slow" => 300.0, "edge" => 120.0,
                "faster" => 50.0, "new" => 1.0e6,
            ]
        )
        hits = regressions(pr_f, base_f, 1.2)
        @test first.(hits) == ["core / slow", "core / edge"]
        @test last(hits[1]) ≈ 2.0
        @test isempty(regressions(pr_f, base_f, 3.0))
        @test_throws ArgumentError regressions(pr_f, base_f, 1.0)
        @test_throws ArgumentError regressions(pr_f, base_f, 0.5)

        off = compare_comment(pr_f, base_f)
        @test !occursin("Regression gate", off)
        on = compare_comment(pr_f, base_f; regression_threshold = 1.2)
        @test occursin("Regression gate", on)
        @test occursin("2 benchmark(s) reached it", on)
        @test occursin("- core / slow (2.0×)", on)
        clean = compare_comment(pr_f, base_f; regression_threshold = 3.0)
        @test occursin("No benchmark reached it.", clean)
    end

    @testset "a base that failed to run gives a head-only comment" begin
        using EpiAwarePackageTools.Benchmarks: regressions
        function saved(path, t)
            tr = BenchmarkTools.Trial(BenchmarkTools.Parameters())
            push!(tr, t, 0.0, 0, 0)
            g = BenchmarkTools.BenchmarkGroup()
            g["core"] = BenchmarkTools.BenchmarkGroup()
            g["core"]["op"] = tr
            BenchmarkTools.save(path, g)
            return path
        end
        dir = mktempdir()
        pr_f = saved(joinpath(dir, "pr.json"), 200.0)
        base_f = saved(joinpath(dir, "base.json"), 100.0)
        # No base file at all: the PR time shows, with the note and no ratio.
        md = compare_comment(
            pr_f, nothing; base_failed = ["all"], regression_threshold = 1.2
        )
        @test occursin("The base revision failed to run for: all.", md)
        @test occursin("core / op *(new)*", md)
        @test occursin("200.0 ns", md)
        @test occursin("Nothing to compare with.", md)
        @test !occursin("Counts of benchmarks per bucket", md)
        @test occursin("The gate was not evaluated", md)
        @test !occursin("reached it:", md)
        @test isempty(regressions(pr_f, nothing, 1.2))
        # With a base, and nothing failed, the comment has no note.
        ok = compare_comment(pr_f, base_f; regression_threshold = 1.2)
        @test !occursin("failed to run", ok)
        @test !occursin("not evaluated", ok)
        @test occursin("Counts of benchmarks per bucket", ok)
        # A base that failed for some cells only names them.
        some = compare_comment(pr_f, base_f; base_failed = ["a", "b"])
        @test occursin("failed to run for: a, b.", some)
    end

    @testset "run_suite runs and optionally saves" begin
        suite = BenchmarkTools.BenchmarkGroup()
        suite["op"] = @benchmarkable sum($(rand(10)))
        dir = mktempdir()
        out = joinpath(dir, "out.json")
        results = run_suite(
            suite; out_file = out, seconds = 1,
            verbose = false
        )
        @test results isa BenchmarkTools.BenchmarkGroup
        @test isfile(out)
        # The saved file reloads as a comparable group.
        reloaded = BenchmarkTools.load(out)[1]
        @test haskey(reloaded, "op")
    end
end

@testitem "assert_checkout_under_test fails for another checkout" begin
    using Test
    using EpiAwarePackageTools.Benchmarks: assert_checkout_under_test
    import EpiAwarePackageTools

    # The kit is loaded from its own checkout.
    @test assert_checkout_under_test(pkgdir(EpiAwarePackageTools)) === nothing
    mktempdir() do dir
        # A different directory naming the same package: not the checkout.
        write(
            joinpath(dir, "Project.toml"),
            "name = \"EpiAwarePackageTools\"\n" *
                "uuid = \"7aaea248-0d11-4a0d-a7dc-86da30abb951\"\n"
        )
        err = try
            assert_checkout_under_test(dir)
            nothing
        catch e
            e
        end
        @test err isa ErrorException
        @test occursin("not the checkout", sprint(showerror, err))
        # A package that is not loaded at all.
        write(
            joinpath(dir, "Project.toml"),
            "name = \"NotLoaded\"\n" *
                "uuid = \"11111111-2222-3333-4444-555555555555\"\n"
        )
        @test_throws ErrorException assert_checkout_under_test(dir)
        @test_throws ErrorException assert_checkout_under_test(
            joinpath(dir, "none")
        )
    end
end
