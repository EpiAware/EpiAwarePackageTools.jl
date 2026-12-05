@testitem "Benchmark history stages the script's own fixtures (#623)" begin
    using EpiAwarePackageTools

    mktempdir() do dir
        write(
            joinpath(dir, "Project.toml"),
            "name = \"Wombat\"\n" *
                "uuid = \"00000000-0000-0000-0000-000000000000\"\n" *
                "authors = [\"Ada Lovelace\"]\n"
        )
        scaffold(dir; benchmarks = true)
        history = read(
            joinpath(dir, ".github", "workflows", "benchmark-history.yaml"),
            String
        )
        step = history[findfirst("- name: Run benchmarks", history)[1]:end]
        step = step[1:(findfirst("- uses: actions/upload-artifact", step)[1] - 1)]
        # The script is the pushed commit's, so its fixtures must be too.
        @test occursin("--bench-on=\"\${{ github.sha }}\"", step)
        @test occursin("git archive \"\$GITHUB_SHA\" test/ADFixtures", step)
        # No revision being timed supplies its own fixtures.
        @test !occursin("\"\$rev\" \"\$GITHUB_SHA\"", step)
        @test !occursin(r"git archive \"\$(rev|src|candidate)\"", step)
        # The header no longer promises each revision its own fixtures.
        @test !occursin("that revision's own `test/ADFixtures`", history)
    end
end
