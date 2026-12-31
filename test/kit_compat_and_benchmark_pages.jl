@testitem "Kit compat admits only the series that wrote the files" begin
    using EpiAwarePackageTools
    # A compat-floor leg must not resolve an older kit than the one whose
    # templates the package carries.
    v = pkgversion(EpiAwarePackageTools)
    @test EpiAwarePackageTools.KIT_COMPAT == "$(v.major).$(v.minor)"
end

@testitem "Benchmark history merges the cells that finished" begin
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
        job = history[findfirst("\n  history:", history)[1]:end]
        head = job[1:(findfirst("steps:", job)[1] - 1)]
        # One failed cell must not stop every other backend publishing.
        @test occursin("!cancelled()", head)
        @test occursin("needs.revs.result == 'success'", head)
        # A cell with no results is named in a warning.
        @test occursin("::warning::", job)
        @test occursin(".include[].slug", job)
    end
end

@testitem "AD comparison page reads only its own scenarios" begin
    using EpiAwarePackageTools
    using EpiAwarePackageTools: load_ad_benchmarks
    page = read(
        joinpath(
            pkgdir(EpiAwarePackageTools), "templates", "docs", "src",
            "benchmarks", "ad-comparison.jl"
        ),
        String
    )
    call = page[findfirst("load_ad_benchmarks(", page)[1]:end]
    call = call[1:findfirst("\n    )", call)[1]]
    @test occursin("scenarios =", call)
end
