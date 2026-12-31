# The managed benchmark workflows take package-settable options: the Julia
# version and thread count they run on (#536), an opt-in interleaved
# same-runner comparison (#562) and a grid-and-cache history (#534, #539).
# Each defaults to the current behaviour and is recovered from the committed
# workflow so a bare `update` is idempotent.

@testitem "min_merge keeps the fastest trial of each benchmark" begin
    using Test
    using BenchmarkTools
    using EpiAwarePackageTools.Benchmarks: min_merge

    # A trial whose only sample takes `t` nanoseconds.
    function trial(t)
        tr = BenchmarkTools.Trial(BenchmarkTools.Parameters())
        push!(tr, t, 0.0, 0, 0)
        return tr
    end
    function group(a, b)
        g = BenchmarkGroup()
        g["eval"] = BenchmarkGroup()
        g["eval"]["x"] = trial(a)
        g["y"] = trial(b)
        return g
    end

    mktempdir() do dir
        f1 = joinpath(dir, "1.json")
        f2 = joinpath(dir, "2.json")
        out = joinpath(dir, "out.json")
        BenchmarkTools.save(f1, group(10.0, 50.0))
        BenchmarkTools.save(f2, group(20.0, 30.0))
        min_merge(out, [f1, f2])
        merged = BenchmarkTools.load(out)[1]
        @test minimum(merged["eval"]["x"]).time == 10.0
        @test minimum(merged["y"]).time == 30.0
    end
end

@testitem "min_merge works when BenchmarkTools is loaded lazily" begin
    using Test
    using BenchmarkTools

    # The compare job loads only the kit, so the kit loads BenchmarkTools
    # itself, in a newer world than the calling code.
    mktempdir() do dir
        files = map(1:2) do i
            g = BenchmarkGroup()
            g["x"] = BenchmarkTools.Trial(BenchmarkTools.Parameters())
            push!(g["x"], 10.0 * i, 0.0, 0, 0)
            f = joinpath(dir, "$i.json")
            BenchmarkTools.save(f, g)
            f
        end
        out = joinpath(dir, "out.json")
        script = """
        using EpiAwarePackageTools.Benchmarks: min_merge
        min_merge($(repr(out)), $(repr(files)))
        """
        cmd = `$(Base.julia_cmd()) --startup-file=no
            --project=$(Base.active_project()) -e $script`
        @test success(pipeline(cmd; stderr = devnull))
        @test minimum(BenchmarkTools.load(out)[1]["x"]).time == 10.0
    end
end

@testitem "benchmark workflow options default and survive update" begin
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
    wf(dir, name) = joinpath(dir, ".github", "workflows", name)
    rd(dir, name) = read(wf(dir, name), String)

    @testset "a failing base round is tolerated, a failing head is not" begin
        mktempdir() do dir
            scaffold(fake_pkg(dir); benchmarks = true)
            pr = rd(dir, "benchmark.yaml")
            @test occursin("main-failed-", pr)
            @test occursin("[ \"\$rev\" = main ] || exit 1", pr)
            @test occursin("::warning::The base revision failed to run", pr)
            @test occursin("BENCHMARK_BASE_FAILED", pr)
            cmp = read(joinpath(dir, "benchmark", "compare.jl"), String)
            @test occursin("BENCHMARK_BASE_FAILED", cmp)
            @test occursin("base_file = isempty(base_arg)", cmp)
            # Only the PR-or-base workflow changes; history is untouched.
            @test !occursin("main-failed", rd(dir, "benchmark-history.yaml"))
        end
    end

    @testset "defaults: interleaved, one job, two rounds" begin
        mktempdir() do dir
            scaffold(fake_pkg(dir); benchmarks = true)
            pr = rd(dir, "benchmark.yaml")
            @test !occursin("BENCHMARK_JULIA_VERSION", pr)
            @test occursin("version: '1'", pr)
            @test occursin("JULIA_NUM_THREADS: '1'", pr)
            @test occursin("BENCHMARK_ROUNDS: 2", pr)
            @test occursin("min_merge", pr)
            @test occursin("BENCHMARK_SPLIT: groups", pr)
            @test occursin("BENCHMARK_GROUP", pr)
            @test occursin("fromJSON", pr)
            @test occursin("benchmark-comparison", pr)
            hist = rd(dir, "benchmark-history.yaml")
            @test !occursin("BENCHMARK_JULIA_VERSION", hist)
            @test occursin("JULIA_NUM_THREADS: '1'", hist)
            @test occursin("BENCHMARK_HISTORY_TAGS: 5", hist)
            before = pr
            update(dir)
            @test rd(dir, "benchmark.yaml") == before
        end
    end

    @testset "threads are settable and recovered" begin
        mktempdir() do dir
            fake_pkg(dir)
            scaffold(dir; benchmarks = true, benchmark_threads = 4)
            for name in ("benchmark.yaml", "benchmark-history.yaml")
                txt = rd(dir, name)
                @test occursin("JULIA_NUM_THREADS: '4'", txt)
            end
            before = rd(dir, "benchmark.yaml")
            update(dir)
            @test rd(dir, "benchmark.yaml") == before
        end
        mktempdir() do dir
            fake_pkg(dir)
            @test_throws Exception scaffold(
                dir; benchmarks = true, benchmark_threads = 0
            )
        end
    end

    @testset "split can be turned off and is recovered" begin
        mktempdir() do dir
            fake_pkg(dir)
            scaffold(dir; benchmarks = true, benchmark_split = "none")
            @test occursin("BENCHMARK_SPLIT: none", rd(dir, "benchmark.yaml"))
            update(dir)
            @test occursin("BENCHMARK_SPLIT: none", rd(dir, "benchmark.yaml"))
        end
    end

    @testset "a pre-option benchmark.yaml moves to the default layout" begin
        # The shape the release branch shipped: no layout marker, no rounds.
        old = "name: Benchmark\n\njobs:\n  benchmark:\n    name: Benchmark " *
            "(\${{ matrix.name }})\n    runs-on: ubuntu-latest\n"
        mktempdir() do dir
            fake_pkg(dir)
            mkpath(joinpath(dir, ".github", "workflows"))
            write(wf(dir, "benchmark.yaml"), old)
            update(dir)
            pr = rd(dir, "benchmark.yaml")
            @test occursin("BENCHMARK_ROUNDS: 2", pr)
            @test !occursin("BENCHMARK_LAYOUT: separate", pr)
        end
    end

    @testset "separate layout is an opt-out and recovered" begin
        mktempdir() do dir
            fake_pkg(dir)
            scaffold(dir; benchmarks = true, benchmark_layout = "separate")
            pr = rd(dir, "benchmark.yaml")
            @test occursin("name: pr", pr)
            @test occursin("BENCHMARK_LAYOUT: separate", pr)
            @test occursin("matrix:", pr)
            @test !occursin("BENCHMARK_ROUNDS", pr)
            before = pr
            update(dir)
            @test rd(dir, "benchmark.yaml") == before
            update(dir; benchmark_layout = "interleaved", benchmark_rounds = 4)
            @test occursin("BENCHMARK_ROUNDS: 4", rd(dir, "benchmark.yaml"))
            update(dir)
            @test occursin("BENCHMARK_ROUNDS: 4", rd(dir, "benchmark.yaml"))
            @test_throws Exception update(dir; benchmark_layout = "grid")
            @test_throws Exception update(dir; benchmark_split = "all")
        end
    end

    @testset "history is a per-group grid with a per-revision cache" begin
        mktempdir() do dir
            scaffold(
                fake_pkg(dir); benchmarks = true,
                benchmark_history_tags = 3
            )
            hist = rd(dir, "benchmark-history.yaml")
            @test occursin("BENCHMARK_HISTORY_TAGS: 3", hist)
            @test occursin("matrix:", hist)
            @test occursin("fromJSON", hist)
            @test occursin("actions/cache", hist)

            @test occursin("BENCHMARK_SPLIT: groups", hist)
            @test occursin("--filter", hist)
            @test occursin("time_to_load", hist)
            @test occursin("BENCHMARK_CACHE_EPOCH", hist)
            @test occursin("steps.setup-julia.outputs.julia-version", hist)
            @test !occursin("--tune", hist)
            @test occursin("jq -c -s", hist)
            # The page reads the merged files from here.
            @test occursin("public/results/latest.json", hist)
            before = hist
            update(dir)
            @test rd(dir, "benchmark-history.yaml") == before
        end
    end
end

@testitem "benchmark history tiers run on a schedule only (#608)" begin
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
    wf(dir, name) = joinpath(dir, ".github", "workflows", name)
    rd(dir, name) = read(wf(dir, name), String)

    @testset "the default tier alone has no schedule" begin
        mktempdir() do dir
            scaffold(fake_pkg(dir); benchmarks = true)
            hist = rd(dir, "benchmark-history.yaml")
            @test occursin("BENCHMARK_HISTORY_TIERS: default\n", hist)
            @test !occursin("schedule:", hist)
            # Dispatch keeps its plain form, with no tier input.
            @test occursin(r"(?m)^  workflow_dispatch:\n\n", hist)
            # The default tier's deploy keeps the extra tiers' folder.
            @test occursin("tiers/", hist)
            @test occursin("public/results/latest.json", hist)
            # Listing the groups does not prepare the gradients.
            @test occursin("BENCHMARK_LIST_ONLY", hist)
            @test !occursin("BENCHMARK_TIER", rd(dir, "benchmark.yaml"))
            before = hist
            update(dir)
            @test rd(dir, "benchmark-history.yaml") == before
        end
    end

    @testset "an extra tier is timed on a schedule and recovered" begin
        mktempdir() do dir
            fake_pkg(dir)
            scaffold(dir; benchmarks = true, benchmark_history_tiers = ["full"])
            hist = rd(dir, "benchmark-history.yaml")
            @test occursin("BENCHMARK_HISTORY_TIERS: default,full\n", hist)
            @test occursin(r"(?m)^  schedule:\n    - cron: ", hist)
            # A maintainer can time one extra tier by hand.
            @test occursin(
                r"(?m)^  workflow_dispatch:\n    inputs:\n      tier:\n", hist
            )
            @test occursin("DISPATCH_TIER: \${{ inputs.tier }}", hist)
            @test occursin("BENCHMARK_TIER: \${{ matrix.tier }}", hist)
            @test occursin("history/tiers", hist)
            # The pull request comparison never runs an extra tier.
            pr = rd(dir, "benchmark.yaml")
            @test !occursin("BENCHMARK_TIER", pr)
            before = hist
            update(dir)
            @test rd(dir, "benchmark-history.yaml") == before
            # Listing `default` is the same as leaving it out.
            update(dir; benchmark_history_tiers = ["default", "full"])
            @test rd(dir, "benchmark-history.yaml") == before
            update(dir; benchmark_history_tiers = String[])
            hist = rd(dir, "benchmark-history.yaml")
            @test occursin("BENCHMARK_HISTORY_TIERS: default\n", hist)
            @test !occursin("schedule:", hist)
            @test !occursin(r"(?m)^    inputs:", hist)
            @test_throws Exception update(
                dir; benchmark_history_tiers = ["Full"]
            )
            @test_throws Exception update(
                dir; benchmark_history_tiers = ["a b"]
            )
        end
    end

    @testset "the seeded suite skips preparing gradients to list groups" begin
        mktempdir() do dir
            scaffold(fake_pkg(dir); benchmarks = true, ad = true)
            suite = read(joinpath(dir, "benchmark", "benchmarks.jl"), String)
            @test occursin("BENCHMARK_LIST_ONLY", suite)
            @test occursin("BENCHMARK_TIER", suite)
        end
    end

    @testset "a parked workflow gets no schedule" begin
        mktempdir() do dir
            fake_pkg(dir)
            scaffold(dir; benchmarks = true, benchmark_history_tiers = "full")
            f = wf(dir, "benchmark-history.yaml")
            txt = read(f, String)
            parked = replace(
                txt,
                r"(?ms)^on:\n.*?\n\n" => "on:\n  workflow_dispatch:\n\n"
            )
            write(f, parked)
            update(dir)
            hist = rd(dir, "benchmark-history.yaml")
            @test occursin("BENCHMARK_HISTORY_TIERS: default,full\n", hist)
            @test !occursin(r"(?m)^  push:", hist)
            @test !occursin("schedule:", hist)
            @test !occursin(r"(?m)^    inputs:", hist)
        end
    end
end

@testitem "benchmark history fixtures and merged JSON (#623, #624)" begin
    using Test
    using EpiAwarePackageTools

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; benchmarks = true)
        hist = read(
            joinpath(dir, ".github", "workflows", "benchmark-history.yaml"),
            String
        )

        @testset "fixtures come from the script's revision (#623)" begin
            # --bench-on pins the script to the pushed commit, so the
            # fixtures it loads must come from there too.
            @test occursin("--bench-on=\"\${{ github.sha }}\"", hist)
            @test occursin(
                "git archive \"\$GITHUB_SHA\" test/ADFixtures", hist
            )
            # No revision's own fixtures are staged.
            @test !occursin("\$candidate:test/ADFixtures", hist)
            @test !occursin("git archive \"\$src\"", hist)
            # Staged once, before the per-revision loop.
            run_step = hist[findfirst("- name: Run benchmarks", hist)[1]:end]
            stage = findfirst("git archive \"\$GITHUB_SHA\"", run_step)
            loop = findfirst(
                "for rev in \${REVS//,/ }; do\n" *
                    "            if [ \"\$rev\"", run_step
            )
            @test stage !== nothing && loop !== nothing
            @test stage[1] < loop[1]
        end

        @testset "merged JSON is compact (#624)" begin
            # A pretty-printed merge is about five times the size and
            # passes GitHub's 100 MB file limit.
            @test !occursin("jq -s", hist)
            @test count("jq -c -s", hist) == 2
            @test occursin("reduce .[] as \$x ({}; . * \$x)", hist)
        end
    end
end

@testitem "benchmark history sample cap and file size guard (#624)" begin
    using Test
    using JSON3
    using EpiAwarePackageTools
    using EpiAwarePackageTools: load_ad_benchmarks, update

    rd(dir) = read(
        joinpath(dir, ".github", "workflows", "benchmark-history.yaml"),
        String
    )
    function fake_pkg(dir)
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        return dir
    end
    # The indented block that follows `marker` in `text`, dedented.
    function block_after(text, marker)
        r = findfirst(marker, text)
        r === nothing && return nothing
        lines = split(text[(r[end] + 1):end], '\n')[2:end]
        indent = minimum(
            length(l) - length(lstrip(l)) for l in lines[1:1]
        )
        body = String[]
        for l in lines
            if !isempty(strip(l)) && length(l) - length(lstrip(l)) < indent
                break
            end
            push!(body, isempty(strip(l)) ? "" : l[(indent + 1):end])
        end
        return join(body, '\n')
    end

    @testset "the cap is off by default and recovered on update" begin
        mktempdir() do dir
            scaffold(fake_pkg(dir); benchmarks = true)
            @test occursin("  BENCHMARK_HISTORY_MAX_SAMPLES: 0\n", rd(dir))
            update(dir; benchmark_history_max_samples = 1000)
            @test occursin("  BENCHMARK_HISTORY_MAX_SAMPLES: 1000\n", rd(dir))
            before = rd(dir)
            update(dir)
            @test rd(dir) == before
            update(dir; benchmark_history_max_samples = 0)
            @test occursin("  BENCHMARK_HISTORY_MAX_SAMPLES: 0\n", rd(dir))
            @test_throws Exception update(
                dir; benchmark_history_max_samples = -1
            )
        end
    end

    mktempdir() do dir
        scaffold(fake_pkg(dir); benchmarks = true)
        hist = rd(dir)
        filter = block_after(hist, "MERGE_FILTER: |")

        @testset "both merges use the shared filter" begin
            @test filter !== nothing
            @test count("\"\$MERGE_FILTER\"", hist) == 2
            @test count(
                "--argjson max \"\$BENCHMARK_HISTORY_MAX_SAMPLES\"", hist
            ) == 2
        end

        @testset "the guard runs before every deploy" begin
            guard = findfirst("- name: Check published file sizes", hist)
            @test guard !== nothing
            for name in (
                    "- name: Deploy to benchmarks branch",
                    "- name: Deploy extra tiers to benchmarks branch",
                )
                @test guard[1] < findfirst(name, hist)[1]
            end
        end

        jq = Sys.which("jq")
        if jq === nothing || filter === nothing
            @info "jq not found: skipping the merge filter run"
        else
            # Two groups of one revision, as two cells write them.
            times = Float64[7, 3, 9, 1, 5, 8, 2, 6, 4, 10]
            gc = times ./ 10
            leaf(t, g) = Dict(
                "times" => t, "gctimes" => g, "memory" => 64, "allocs" => 2
            )
            cell1 = Dict(
                "data" => Dict(
                    "AD gradients" => Dict(
                        "data" => Dict(
                            "scen" => Dict(
                                "data" => Dict(
                                    "ForwardDiff" => leaf(times, gc)
                                )
                            )
                        )
                    )
                )
            )
            cell2 = Dict(
                "data" => Dict(
                    "eval" => Dict(
                        "data" => Dict("x" => leaf([4.0, 2.0], [0.0, 0.0]))
                    )
                )
            )
            f1 = joinpath(dir, "c1.json")
            f2 = joinpath(dir, "c2.json")
            write(f1, JSON3.write(cell1))
            write(f2, JSON3.write(cell2))
            merge(max) = JSON3.read(
                read(
                    `$jq -c -s --argjson max $max $filter $f1 $f2`, String
                )
            )

            @testset "a cap of 0 keeps every sample" begin
                m = merge(0)
                l = m["data"]["AD gradients"]["data"]["scen"]["data"]
                @test collect(l["ForwardDiff"]["times"]) == times
                @test collect(m["data"]["eval"]["data"]["x"]["times"]) ==
                    [4.0, 2.0]
            end

            @testset "a cap thins to order statistics" begin
                m = merge(4)
                l = m["data"]["AD gradients"]["data"]["scen"]["data"]
                fd = l["ForwardDiff"]
                kept = collect(fd["times"])
                @test length(kept) == 4
                # The fastest and slowest samples survive.
                @test minimum(kept) == minimum(times)
                @test maximum(kept) == maximum(times)
                # Kept in the order they ran, each with its own GC time.
                @test kept == [t for t in times if t in kept]
                @test collect(fd["gctimes"]) == kept ./ 10
                @test fd["memory"] == 64
                @test fd["allocs"] == 2
                # A leaf under the cap is untouched.
                @test collect(m["data"]["eval"]["data"]["x"]["times"]) ==
                    [4.0, 2.0]
                # The AD page reads the same time as from every sample.
                out = joinpath(dir, "capped.json")
                write(out, JSON3.write(m))
                full = joinpath(dir, "full.json")
                write(full, JSON3.write(merge(0)))
                capped = load_ad_benchmarks(out, ["ForwardDiff"])
                whole = load_ad_benchmarks(full, ["ForwardDiff"])
                @test only(capped.rows).time_us == only(whole.rows).time_us
            end

            @testset "a cap of 1 keeps the fastest sample" begin
                m = merge(1)
                l = m["data"]["AD gradients"]["data"]["scen"]["data"]
                @test collect(l["ForwardDiff"]["times"]) == [minimum(times)]
            end
        end

        @testset "the guard names an oversized file" begin
            guard = block_after(
                hist[
                    findfirst(
                        "- name: Check published file sizes",
                        hist
                    )[1]:end,
                ],
                "run: |"
            )
            @test guard !== nothing
            bash = Sys.which("bash")
            if bash !== nothing && guard !== nothing
                work = mkpath(joinpath(dir, "guard"))
                out = mkpath(joinpath(work, "public", "tiers", "ad", "results"))
                sparse(path, bytes) = open(path, "w") do io
                    seek(io, bytes - 1)
                    write(io, UInt8(0))
                end
                function run_guard()
                    buf = IOBuffer()
                    p = run(
                        pipeline(
                            ignorestatus(Cmd(`$bash -c $guard`; dir = work));
                            stdout = buf, stderr = buf
                        )
                    )
                    return p.exitcode, String(take!(buf))
                end
                write(joinpath(out, "small.json"), "{}")
                code, msg = run_guard()
                @test code == 0
                @test !occursin("::warning::", msg)
                @test !occursin("::error::", msg)

                sparse(joinpath(out, "latest.json"), 60 * 2^20)
                code, msg = run_guard()
                @test code == 0
                @test occursin("::warning::", msg)
                @test occursin("public/tiers/ad/results/latest.json", msg)

                sparse(joinpath(out, "latest.json"), 101 * 2^20)
                code, msg = run_guard()
                @test code != 0
                @test occursin("::error::", msg)
                @test occursin("public/tiers/ad/results/latest.json", msg)
                @test occursin("101", msg)
                @test occursin("benchmark_history_max_samples", msg)
            end
        end
    end
end
