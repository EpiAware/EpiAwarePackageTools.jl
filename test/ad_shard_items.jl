# The managed `test/ad/runtests.jl` deals the matched AD test items across
# `AD_SHARD=k/n` shards. These items check the dealing on plain lists and on a
# fake `test/ad` directory, without running any AD.

@testitem "AD shard dealing of test items" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: ad_shard_filter
    deal = EpiAwarePackageTools._deal_ad_items

    item(file, name; self = false) = (
        file = file, name = name,
        self_sharded = self,
    )
    key(x) = (x.file, x.name)

    @testset "parts are disjoint, complete and dealt in sorted order" begin
        items = [
            item("b.jl", "z"), item("a.jl", "y"), item("b.jl", "a"),
            item("a.jl", "x"), item("c.jl", "m"),
        ]
        for n in 1:4
            parts = [deal(items, k, n) for k in 1:n]
            all_keys = reduce(vcat, [collect(p) for p in parts])
            @test length(all_keys) == length(items)
            @test Set(all_keys) == Set(key.(items))
        end
        # Sorted by file then name, then dealt in turn.
        @test deal(items, 1, 2) == Set(
            [
                ("a.jl", "x"), ("b.jl", "a"), (
                    "c.jl",
                    "m",
                ),
            ]
        )
        @test deal(items, 2, 2) == Set([("a.jl", "y"), ("b.jl", "z")])
        # The deal does not depend on the order items arrive in.
        @test deal(reverse(items), 2, 2) == deal(items, 2, 2)
        @test deal(items, 1, 1) == Set(key.(items))
    end

    @testset "self-sharded items run on every shard and are not dealt" begin
        items = [
            item("adjoints.jl", "adjoints"), item("chunked.jl", "chunked"),
            item("scenarios.jl", "registry"; self = true),
            item("small.jl", "small"),
        ]
        parts = [deal(items, k, 2) for k in 1:2]
        @test all(p -> ("scenarios.jl", "registry") in p, parts)
        # The other three are dealt among themselves.
        @test parts[1] == Set(
            [
                ("adjoints.jl", "adjoints"), ("small.jl", "small"),
                ("scenarios.jl", "registry"),
            ]
        )
        @test parts[2] == Set(
            [
                ("chunked.jl", "chunked"), (
                    "scenarios.jl",
                    "registry",
                ),
            ]
        )
    end

    @testset "ad_shard_filter over a test directory" begin
        mktempdir() do dir
            write(
                joinpath(dir, "setup.jl"), """
                @testsnippet ADHelpers begin
                    function test_working_backend(name)
                        EpiAwarePackageTools.test_working_backend(REG, name)
                    end
                    run_registry(name) = test_working_backend(name)
                    plain_helper(x) = x + 1
                end
                """
            )
            write(
                joinpath(dir, "scenarios.jl"), """
                @testitem "Enzyme gradients" tags = [:ad, :enzyme] setup = [ADHelpers] begin
                    test_working_backend("Enzyme")
                end
                @testitem "Mooncake gradients" tags = [:ad, :mooncake] setup = [ADHelpers] begin
                    test_working_backend("Mooncake")
                end
                """
            )
            mkpath(joinpath(dir, "extra"))
            write(
                joinpath(dir, "extra", "adjoints.jl"), """
                @testitem "adjoints" tags = [:ad, :enzyme] begin
                    @test plain_helper(1) == 2
                end
                @testitem "chunked" tags = [:ad, :enzyme] begin
                    # Reaches the harness through a snippet helper.
                    run_registry("Enzyme")
                end
                @testitem "selected" tags = [:ad, :enzyme] begin
                    EpiAwarePackageTools.run_selected(REG)
                end
                @testitem "own slice" tags = [:ad, :enzyme] begin
                    # A package's own reader splits this item already.
                    ADFixtures.take_slice(xs, ADFixtures.ad_shard())
                end
                @testitem "env read" tags = [:ad, :enzyme] begin
                    shard = get(ENV, "AD_SHARD", "1/1")
                end
                @testitem "small one" tags = [:ad, :enzyme] begin
                    @test true
                end
                @testitem "small two" tags = [:ad, :enzyme] begin
                    @test true
                end
                for f in (:length,)
                    @eval Base.\$f(::Nothing) = 0
                    @eval function Base.\$f(::Missing) end
                end
                """
            )
            ti(file, name, tags) = (
                filename = joinpath(dir, file), name = name, tags = tags,
            )
            all_items = [
                ti("scenarios.jl", "Enzyme gradients", [:ad, :enzyme]),
                ti("scenarios.jl", "Mooncake gradients", [:ad, :mooncake]),
                ti("extra/adjoints.jl", "adjoints", [:ad, :enzyme]),
                ti("extra/adjoints.jl", "chunked", [:ad, :enzyme]),
                ti("extra/adjoints.jl", "selected", [:ad, :enzyme]),
                ti("extra/adjoints.jl", "own slice", [:ad, :enzyme]),
                ti("extra/adjoints.jl", "env read", [:ad, :enzyme]),
                ti("extra/adjoints.jl", "small one", [:ad, :enzyme]),
                ti("extra/adjoints.jl", "small two", [:ad, :enzyme]),
                # Not found by the kit's own reading: kept on every shard.
                ti("unknown.jl", "mystery", [:ad, :enzyme]),
            ]
            wanted(t) = :enzyme in t.tags
            enzyme = filter(wanted, all_items)

            # No `AD_SHARD`: everything is kept, as before.
            keep = ad_shard_filter(dir, wanted; env = Dict{String, String}())
            @test all(keep, all_items)
            keep11 = ad_shard_filter(
                dir,
                wanted; env = Dict("AD_SHARD" => "1/1")
            )
            @test all(keep11, all_items)

            parts = [
                filter(
                    ad_shard_filter(
                        dir,
                        wanted; env = Dict("AD_SHARD" => "$k/2")
                    ), enzyme
                )
                    for k in 1:2
            ]
            names(p) = Set(t.name for t in p)
            self = Set(
                [
                    "Enzyme gradients", "chunked", "selected", "own slice",
                    "env read", "mystery",
                ]
            )
            # Self-sharding and unknown items run on both shards.
            @test all(p -> issubset(self, names(p)), parts)
            # The rest are dealt whole, once each, in file then name order.
            dealt = [setdiff(names(p), self) for p in parts]
            @test dealt[1] == Set(["adjoints", "small two"])
            @test dealt[2] == Set(["small one"])
            @test isempty(intersect(dealt[1], dealt[2]))

            @test_throws ArgumentError ad_shard_filter(
                dir, wanted; env = Dict("AD_SHARD" => "3/2")
            )
        end
    end
end

@testitem "managed AD runner deals items across shards" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: ad_shard_filter
    tpl = read(
        joinpath(
            pkgdir(EpiAwarePackageTools), "templates", "test", "ad",
            "runtests.jl"
        ),
        String
    )
    @test occursin("ad_shard_filter(@__DIR__", tpl)
end
