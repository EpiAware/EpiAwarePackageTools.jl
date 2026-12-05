@testitem "Benchmark history writes compact merged JSON (#624)" begin
    using EpiAwarePackageTools

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; benchmarks = true, benchmark_history_tiers = ["ad"])
        history = read(
            joinpath(dir, ".github", "workflows", "benchmark-history.yaml"),
            String
        )
        # Both merges, of the groups and of the extra tiers, write compact
        # JSON. Pretty-printing made a tier's file pass GitHub's 100 MB cap.
        merges = [m.match for m in eachmatch(r"jq [^\n]*reduce[^\n]*", history)]
        @test length(merges) == 2
        @test all(m -> startswith(m, "jq -c -s "), merges)

        # The command itself merges disjoint groups onto one line.
        jq = Sys.which("jq")
        if jq !== nothing
            a = joinpath(dir, "a.json")
            b = joinpath(dir, "b.json")
            write(a, "{\"x\": {\"p\": 1}}")
            write(b, "{\"x\": {\"q\": 2}, \"y\": 3}")
            filter = "reduce .[] as \$x ({}; . * \$x)"
            out = read(`$jq -c -s $filter $a $b`, String)
            @test out == "{\"x\":{\"p\":1,\"q\":2},\"y\":3}\n"
        end
    end
end
