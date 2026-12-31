# Drive the AD harness over a tiny synthetic registry. The scenarios are plain
# differentiable functions with a ForwardDiff reference, so the test exercises
# the harness logic (working/partial backends, broken bookkeeping) without
# pulling in any package-specific distributions.

@testitem "AD harness" begin
    using Test
    using EpiAwarePackageTools
    using ADTypes: AutoForwardDiff, AutoReverseDiff
    using DifferentiationInterface: DifferentiationInterface, Constant
    import DifferentiationInterfaceTest as DIT
    import ForwardDiff, ReverseDiff

    # A registry exposing the `ADRegistry` contract as a module-like object.
    # `scenarios`, `backends`, etc. are closures captured in a NamedTuple, which
    # the harness reaches via property access just like a module.
    function build_registry()
        # Two simple gradient scenarios; the second uses a data context.
        f1(θ) = sum(abs2, θ)
        f2(θ, c) = sum(abs2, θ .- c)
        ref(f, θ, ctx) = DifferentiationInterface.gradient(
            f, AutoForwardDiff(), θ, ctx...
        )

        function make_scenarios(; with_reference = true)
            θ1 = [1.0, 2.0, 3.0]
            θ2 = [0.5, -0.5]
            c = Constant([0.1, 0.2])
            s1 = DIT.Scenario{:gradient, :out}(
                f1, θ1; name = "sum_squares",
                res1 = with_reference ? ref(f1, θ1, ()) : nothing
            )
            s2 = DIT.Scenario{:gradient, :out}(
                f2, θ2, c; name = "centred",
                res1 = with_reference ? ref(f2, θ2, (c,)) : nothing
            )
            return [s1, s2]
        end

        return (
            scenarios = make_scenarios,
            backends = () -> [
                (name = "ForwardDiff", backend = AutoForwardDiff()),
                (
                    name = "ReverseDiff",
                    backend = AutoReverseDiff(compile = false),
                ),
            ],
            broken_scenario_names = () -> Dict{String, String}(),
            backend_broken_scenarios = () ->
            Dict{String, Dict{String, String}}(),
            backend_skip_scenarios = () ->
            Dict{String, Dict{String, String}}(),
        )
    end

    # A testset that tallies Fail/Error and never throws, so a check that is
    # meant to fail can be asserted on (see test/qa.jl for the full note).
    mutable struct CountingTestSet <: Test.AbstractTestSet
        description::String
        fails::Int
    end
    CountingTestSet(desc::String; kwargs...) = CountingTestSet(desc, 0)
    function Test.record(ts::CountingTestSet, child::CountingTestSet)
        ts.fails += child.fails
        return child
    end
    function Test.record(ts::CountingTestSet, res::Test.Result)
        (res isa Test.Fail || res isa Test.Error) && (ts.fails += 1)
        return res
    end
    function Test.finish(ts::CountingTestSet)
        Test.get_testset_depth() > 0 && Test.record(Test.get_testset(), ts)
        return ts
    end
    function failures(f)
        ts = @testset CountingTestSet "failures" begin
            f()
        end
        return ts.fails
    end
    flags(f) = failures(f) > 0

    reg = build_registry()

    @testset "ADRegistry is an abstract marker" begin
        @test ADRegistry isa Type && isabstracttype(ADRegistry)
    end

    @testset "check_broken records coverage" begin
        scens = reg.scenarios(with_reference = true)
        # Both scenarios are differentiable by ForwardDiff and match the
        # reference, so each records as a passing test.
        check_broken(scens, AutoForwardDiff())
    end

    @testset "test_working_backend over a clean backend" begin
        test_working_backend(reg, "ForwardDiff")
        test_working_backend(reg, "ReverseDiff")
    end

    @testset "test_partial_backend marks supported scenarios" begin
        test_partial_backend(reg, "ReverseDiff")
    end

    @testset "broken entries need a reason and fail when they pass" begin
        # `centred` passes on ForwardDiff, so declaring it broken is stale: the
        # suite fails and says so, with a reason or without.
        stale = merge(
            reg,
            (broken_scenario_names = () -> Dict("centred" => "was broken"),)
        )
        @test failures(() -> test_working_backend(stale, "ForwardDiff")) == 1
        @test failures(
            () -> check_broken(
                reg.scenarios(with_reference = true), AutoForwardDiff();
                strict = true, label = "ForwardDiff"
            )
        ) == 2
        # Without `strict`, a pass is coverage and not a failure.
        @test failures(
            () -> check_broken(
                reg.scenarios(with_reference = true), AutoForwardDiff()
            )
        ) == 0

        # A genuinely failing scenario: the reference is wrong, so the gradient
        # never matches. (`check_reference = false` keeps the finite-difference
        # check out of it, so only the reason path is under test.)
        θ = [1.0, 2.0]
        bad = DIT.Scenario{:gradient, :out}(
            x -> sum(abs2, x), θ; name = "wrong_ref", res1 = [0.0, 0.0]
        )
        wrong = (
            scenarios = (; with_reference = true) -> [bad],
            backends = reg.backends,
            broken_scenario_names = () -> ["wrong_ref"],
        )
        # One failure per backend the entry applies to.
        @test failures(() -> test_ad_broken_reasons(wrong)) == 2
        @test failures(
            () -> test_working_backend(
                wrong, "ForwardDiff"; check_reference = false
            )
        ) == 2
        # With a reason, the suite passes and the open failure is reported.
        reasoned = merge(
            wrong,
            (
                broken_scenario_names = () ->
                Dict("wrong_ref" => "reference is wrong"),
            )
        )
        @test failures(() -> test_ad_broken_reasons(reasoned)) == 0
        @test failures(
            () -> test_working_backend(
                reasoned, "ForwardDiff"; check_reference = false
            )
        ) == 0
        buf = IOBuffer()
        @test EpiAwarePackageTools.report_ad_open_failures(
            reasoned, "ForwardDiff"; io = buf
        ) == 1
        @test occursin(
            "wrong_ref (broken): reference is wrong", String(take!(buf))
        )
        # The job summary escapes a pipe and a line break in a reason.
        summary = tempname()
        withenv("GITHUB_STEP_SUMMARY" => summary) do
            piped = merge(
                wrong,
                (broken_scenario_names = () -> Dict("wrong_ref" => "a | b\nc"),)
            )
            EpiAwarePackageTools.report_ad_open_failures(
                piped, "ForwardDiff"; io = IOBuffer()
            )
        end
        md = read(summary, String)
        @test occursin("| wrong_ref | broken | a \\| b c |", md)
        rm(summary)
        # A declaration naming a scenario or backend that no longer exists
        # fails the standalone check, but not the per-backend run.
        gone = merge(
            reg,
            (
                broken_scenario_names = () -> Dict("missing" => "gone"),
                backend_broken_scenarios = () -> Dict(
                    "Nope" => Dict("centred" => "x")
                ),
            )
        )
        @test failures(() -> test_ad_broken_reasons(gone)) == 3
        @test failures(
            () -> test_ad_broken_reasons(gone; check_names = false)
        ) == 0
        # A registry that names its loadable backends accepts them.
        named = merge(gone, (backend_names = () -> ["ForwardDiff", "Nope"],))
        @test failures(() -> test_ad_broken_reasons(named)) == 2
        # A plain registry has none, and reports none.
        @test EpiAwarePackageTools.report_ad_open_failures(
            reg, "ForwardDiff"; io = buf
        ) == 0
    end

    @testset "exclusions and open failures read both registry shapes" begin
        using EpiAwarePackageTools: ad_excluded_scenarios, ad_open_failures
        both = merge(
            reg,
            (
                broken_scenario_names = () -> ["sum_squares"],
                backend_skip_scenarios = () ->
                Dict("ReverseDiff" => Dict("centred" => "x")),
            )
        )
        @test ad_excluded_scenarios(both, "ForwardDiff") == Set(["sum_squares"])
        @test ad_excluded_scenarios(both, "ReverseDiff") ==
            Set(["sum_squares", "centred"])
        @test [f.reason for f in ad_open_failures(both, "ForwardDiff")] == [""]
        # `run_selected` skips a declared skip in either shape.
        results = run_selected(both; verbose = false)
        centred = filter(
            r -> r.scenario == "centred" && r.backend == "ReverseDiff", results
        )
        @test only(centred).status == :skipped
    end

    @testset "a held-out scenario is differenced through its override" begin
        θ = [1.0, 2.0]
        # ForwardDiff reads the value of `x[1]` for the second term, so it is
        # held out of the reference. Finite differences of `held` itself see it.
        held(x) = sum(abs2, x) + 3 * ForwardDiff.value(x[1])
        smooth(x) = sum(abs2, x)
        ref = DifferentiationInterface.gradient(held, AutoForwardDiff(), θ)
        @test ref == [2.0, 4.0]
        held_out = DIT.Scenario{:gradient, :out}(
            held, θ; name = "held_out", res1 = ref
        )
        plain = (
            scenarios = (; with_reference = true) -> [held_out],
            backends = reg.backends,
        )
        @test failures(() -> test_reference_gradients(plain)) == 1
        fixed = merge(
            plain,
            (reference_function_overrides = () -> Dict("held_out" => smooth),)
        )
        test_reference_gradients(fixed)
        # An override for a scenario the registry does not have is flagged.
        stale = merge(
            plain,
            (reference_function_overrides = () -> Dict("gone" => smooth),)
        )
        @test failures(() -> test_ad_broken_reasons(stale)) == 1
        @test failures(() -> test_ad_broken_reasons(fixed)) == 0
    end

    @testset "ForwardDiff reference is checked against finite differences" begin
        test_reference_gradients(reg)
        θ = [1.0, 2.0]
        wrong_ref = DIT.Scenario{:gradient, :out}(
            x -> sum(abs2, x), θ; name = "wrong_ref", res1 = [0.0, 0.0]
        )
        bad = (
            scenarios = (; with_reference = true) -> [wrong_ref],
            backends = reg.backends,
        )
        @test failures(() -> test_reference_gradients(bad)) == 1
        # A long input is checked along random directions instead.
        @test failures(() -> test_reference_gradients(bad; max_dim = 1)) == 1
        test_reference_gradients(reg; max_dim = 1)
        # An entry at the end of its range is differenced to one side.
        ends(x) = x[1] < 0 || x[2] > 1 ? -Inf : sum(abs2, x)
        at_end = DIT.Scenario{:gradient, :out}(
            ends, [0.0, 1.0]; name = "at_end", res1 = [0.0, 2.0]
        )
        ended = (
            scenarios = (; with_reference = true) -> [at_end],
            backends = reg.backends,
        )
        test_reference_gradients(ended)
        test_reference_gradients(ended; max_dim = 1)
        # The log names what was not compared, which a passing total hides.
        bare = DIT.Scenario{:gradient, :out}(
            x -> sum(abs2, x), θ; name = "bare"
        )
        mixed = (
            scenarios = (; with_reference = true) -> [at_end, wrong_ref, bare],
            backends = reg.backends,
            reference_skip_scenarios = () -> Dict("wrong_ref" => "kink"),
        )
        logs, _ = Test.collect_test_logs() do
            test_reference_gradients(mixed)
        end
        line = only(filter(l -> startswith(l.message, "Reference"), logs))
        @test line.kwargs[:compared] == 1
        @test line.kwargs[:in_reference_skip_scenarios] == ["wrong_ref"]
        @test line.kwargs[:without_a_reference] == ["bare"]

        # Opt out by the registry, with a reason.
        test_reference_gradients(
            merge(
                bad,
                (reference_skip_scenarios = () -> Dict("wrong_ref" => "kink"),)
            )
        )
        # An opt-out is an open failure, reported with its reason under the
        # ForwardDiff backend, and the benchmark rows still include it.
        skipped_reg = merge(
            reg, (reference_skip_scenarios = () -> Dict("centred" => "kink"),)
        )
        fails = EpiAwarePackageTools.ad_open_failures(
            skipped_reg, "ForwardDiff"
        )
        @test [(f.scenario, f.kind, f.reason) for f in fails] ==
            [("centred", :reference_skip, "kink")]
        @test isempty(
            EpiAwarePackageTools.ad_open_failures(skipped_reg, "ReverseDiff")
        )
        @test isempty(
            EpiAwarePackageTools.ad_excluded_scenarios(
                skipped_reg, "ForwardDiff"
            )
        )
        @test occursin(
            "reference unchecked: centred (kink)",
            ad_backend_support_table(skipped_reg)
        )
        @test failures(() -> test_ad_broken_reasons(skipped_reg)) == 0
        @test failures(
            () -> test_ad_broken_reasons(
                merge(reg, (reference_skip_scenarios = () -> ["centred"],))
            )
        ) == 1
    end

    @testset "ad_backend_support_table renders declarations" begin
        # No declarations: every backend supports the full set.
        tbl = ad_backend_support_table(reg)
        @test occursin(
            "| Backend | Scenarios | Open failures | Declared broken | " *
                "Skipped |",
            tbl
        )
        @test occursin("| ForwardDiff | 2/2 | 0 | none | none |", tbl)
        @test occursin("| ReverseDiff | 2/2 | 0 | none | none |", tbl)

        # Globally broken + per-backend broken + per-backend skip
        # declarations all land in the right row, and the coverage count
        # excludes the union (a name both broken and skipped counts once).
        declared = merge(
            reg,
            (
                broken_scenario_names = () -> Dict("centred" => "kink"),
                backend_broken_scenarios = () -> Dict(
                    "ReverseDiff" => Dict("sum_squares" => "tape")
                ),
                backend_skip_scenarios = () -> Dict(
                    "ReverseDiff" => Dict("centred" => "unstable")
                ),
            )
        )
        tbl2 = ad_backend_support_table(declared)
        @test occursin(
            "| ForwardDiff | 1/2 | 1 | centred (kink) | none |", tbl2
        )
        @test occursin(
            "| ReverseDiff | 0/2 | 2 | centred (kink), sum_squares (tape) | " *
                "centred (unstable) |",
            tbl2
        )

        # A registry with none of the optional accessors renders all-none,
        # mirroring the harness's missing-accessor defaults.
        minimal = (scenarios = reg.scenarios, backends = reg.backends)
        tbl3 = ad_backend_support_table(minimal)
        @test occursin("| ForwardDiff | 2/2 | 0 | none | none |", tbl3)
    end

    @testset "run_selected" begin
        @testset "filters and classifies PASS/MISMATCH/ERROR" begin
            # A tiny registry covering all three outcomes: a scenario whose
            # gradient matches its reference (PASS), one whose declared
            # reference is deliberately wrong (MISMATCH), and one whose
            # function always throws (ERROR).
            θ = [1.0, 2.0, 3.0]
            f_ok(θ) = sum(abs2, θ)
            # Plain evaluation on a `Float64` vector succeeds (so scenario
            # construction, which probes `f(x)` eagerly, does not itself
            # throw), but `Float64.(θ)` cannot accept a `Dual`/`TrackedReal`,
            # so differentiating this always throws — an AD-unsafe function.
            f_err(θ) = sum(abs2, Float64.(θ))
            wrong_ref = zeros(length(θ))
            true_ref = DifferentiationInterface.gradient(
                f_ok, AutoForwardDiff(), θ
            )
            s_ok = DIT.Scenario{:gradient, :out}(
                f_ok, θ; name = "ok", res1 = true_ref
            )
            s_mismatch = DIT.Scenario{:gradient, :out}(
                f_ok, θ; name = "mismatch", res1 = wrong_ref
            )
            s_error = DIT.Scenario{:gradient, :out}(
                f_err, θ; name = "erroring", res1 = nothing
            )
            run_reg = (
                scenarios = (; with_reference = true) -> [
                    s_ok, s_mismatch, s_error,
                ],
                backends = () -> [
                    (name = "ForwardDiff", backend = AutoForwardDiff()),
                    (
                        name = "ReverseDiff",
                        backend = AutoReverseDiff(compile = false),
                    ),
                ],
            )

            # Scenario and backend filters both narrow the run.
            filtered = run_selected(
                run_reg; scenarios = ["ok"], backends = ["forward"],
                verbose = false
            )
            @test length(filtered) == 1
            @test only(filtered).scenario == "ok"
            @test only(filtered).status == :pass

            results = run_selected(run_reg; verbose = false)
            @test length(results) == 6
            byname(scen, back) = only(
                filter(
                    r -> r.scenario == scen && r.backend == back, results
                )
            )
            @test byname("ok", "ForwardDiff").status == :pass
            @test byname("ok", "ReverseDiff").status == :pass
            @test byname("mismatch", "ForwardDiff").status == :mismatch
            err = byname("erroring", "ForwardDiff")
            @test err.status == :error
            @test startswith(err.detail, "ERROR: ")
            # ReverseDiff's tracked type is equally unconvertible to Float64.
            @test byname("erroring", "ReverseDiff").status == :error
        end

        @testset "a wrong small coordinate fails by default" begin
            # One large coordinate used to hide a 50% error in a small one.
            θ = [100.0, 1.0]
            ref = [2.0e4, 1.0]
            f_big(θ) = θ[1]^2 + 0.75 * θ[2]^2
            s_hidden = DIT.Scenario{:gradient, :out}(
                f_big, θ; name = "hidden", res1 = ref .* [0.01, 1.0]
            )
            hid_reg = (
                scenarios = (; with_reference = true) -> [s_hidden],
                backends = () -> [
                    (name = "ForwardDiff", backend = AutoForwardDiff()),
                ],
            )
            @test only(run_selected(hid_reg; verbose = false)).status ==
                :mismatch
            # A package can loosen the tolerance, per backend or for all.
            loose = (; rtol = 0.5, atol = 1.0e-6)
            for tol in (loose, Dict("ForwardDiff" => loose))
                tol_reg = merge(hid_reg, (gradient_tolerance = () -> tol,))
                @test only(run_selected(tol_reg; verbose = false)).status ==
                    :pass
            end
            # An explicit keyword wins over the registry.
            tol_reg = merge(hid_reg, (gradient_tolerance = () -> loose,))
            @test only(
                run_selected(tol_reg; rtol = 1.0e-6, verbose = false)
            ).status == :mismatch
        end

        @testset "prepares at zero(x), then evaluates at x (#568)" begin
            seen = Vector{Vector{Float64}}()
            # Records the plain points, leaving ForwardDiff's duals through.
            function f_rec(θ)
                v = ReverseDiff.value(θ)
                v isa Vector{Float64} && push!(seen, copy(v))
                return sum(abs2, θ)
            end
            θ = [1.0, 2.0]
            s_rec = DIT.Scenario{:gradient, :out}(
                f_rec, θ; name = "recorded", res1 = 2 .* θ
            )
            # The scenario constructor evaluates `f` once at `θ`.
            empty!(seen)
            rec_reg = (
                scenarios = (; with_reference = true) -> [s_rec],
                backends = () -> [
                    (
                        name = "ReverseDiff compiled",
                        backend = AutoReverseDiff(compile = true),
                    ),
                ],
            )
            results = run_selected(rec_reg; verbose = false)
            @test only(results).status == :pass
            # A compiled tape records at the preparation point, so the first
            # call is at the zero vector.
            @test first(seen) == zeros(2)
        end

        @testset "prepares with the scenario's prep_args and zeroed contexts" begin
            f_ctx = (θ, c) -> sum(abs2, θ) * c
            θ = [1.0, 2.0]
            C = DifferentiationInterface.Constant
            s1 = DIT.Scenario{:gradient, :out}(f_ctx, θ, C(3.0))
            px, pc = EpiAwarePackageTools._prep_args(s1)
            @test px == zeros(2)
            @test only(pc).data == 0.0
            s2 = DIT.Scenario{:gradient, :out}(
                f_ctx, θ, C(3.0);
                prep_args = (; x = [5.0, 6.0], contexts = (C(7.0),))
            )
            px, pc = EpiAwarePackageTools._prep_args(s2)
            @test px == [5.0, 6.0]
            @test only(pc).data == 7.0
            # A scenario with no `prep_args` prepares at zero(x).
            px, pc = EpiAwarePackageTools._prep_args((; x = θ, contexts = ()))
            @test px == zeros(2) && pc == ()
            # The runner passes the context scenario end to end.
            reg2 = (
                scenarios = (; with_reference = true) -> [
                    DIT.Scenario{:gradient, :out}(
                        f_ctx, θ, C(3.0); name = "ctx", res1 = 6 .* θ
                    ),
                ],
                backends = () -> [(name = "FD", backend = AutoForwardDiff())],
            )
            @test only(run_selected(reg2; verbose = false)).status == :pass
        end

        @testset "AD_SHARD splits into disjoint parts covering everything" begin
            shard = EpiAwarePackageTools._ad_shard
            @test shard(Dict{String, String}()) == (1, 1)
            @test shard(Dict("AD_SHARD" => "2/3")) == (2, 3)
            @test_throws ArgumentError shard(Dict("AD_SHARD" => "4/3"))
            @test_throws ArgumentError shard(Dict("AD_SHARD" => "x"))
            items = collect(1:10)
            parts = [
                EpiAwarePackageTools._shard_items(
                    items, k,
                    3
                ) for k in 1:3
            ]
            @test sort(vcat(parts...)) == items
            @test isempty(intersect(parts[1], parts[2]))
            @test EpiAwarePackageTools._shard_items(items, 1, 1) == items
            empty_shard = EpiAwarePackageTools._shard_items(Float64[], 2, 2)
            @test isempty(empty_shard) && eltype(empty_shard) == Float64
            # The runner honours the environment variable.
            full = run_selected(reg; verbose = false)
            withenv("AD_SHARD" => "1/2") do
                a = run_selected(reg; verbose = false)
                withenv("AD_SHARD" => "2/2") do
                    b = run_selected(reg; verbose = false)
                    @test length(a) + length(b) == length(full)
                    key(r) = (r.scenario, r.backend)
                    @test sort(key.(vcat(a, b))) == sort(key.(full))
                end
            end
        end

        @testset "errors when a filter matches nothing" begin
            @test_throws ErrorException run_selected(
                reg; scenarios = ["nope"], verbose = false
            )
            @test_throws ErrorException run_selected(
                reg; backends = ["nope"], verbose = false
            )
        end

        @testset "honours per-backend skip without attempting the call" begin
            # The skip set must short-circuit before the gradient call, not
            # merely catch a failure from attempting it — skips exist for
            # combinations that can crash the process outright.
            skip_reg = merge(
                reg,
                (
                    backend_skip_scenarios = () -> Dict(
                        "ForwardDiff" => Set(["centred"])
                    ),
                )
            )
            results = run_selected(skip_reg; verbose = false)
            is_skip(r) = r.scenario == "centred" && r.backend == "ForwardDiff"
            skipped = only(filter(is_skip, results))
            @test skipped.status == :skipped
            others = filter(!is_skip, results)
            @test all(r -> r.status == :pass, others)
        end
    end

    @testset "optional bookkeeping accessors default to empty" begin
        # A registry that owns no broken/skipped scenarios may omit all three
        # bookkeeping accessors; the harness must treat them as empty rather
        # than erroring on the missing property. This mirrors a package whose
        # AD fixtures only define `scenarios` and `backends` (e.g. CD `main`).
        minimal_reg = (
            scenarios = reg.scenarios,
            backends = reg.backends,
        )
        @test isempty(EpiAwarePackageTools._global_broken(minimal_reg))
        @test isempty(EpiAwarePackageTools._per_backend_broken(minimal_reg))
        @test isempty(EpiAwarePackageTools._per_backend_skip(minimal_reg))
        test_working_backend(minimal_reg, "ForwardDiff")
        test_partial_backend(minimal_reg, "ReverseDiff")
    end
end

@testitem "test_extensions_load checks only the extensions the environment can trigger" begin
    using Test
    using EpiAwarePackageTools
    using EpiAwarePackageTools: _extension_triggers, _loadable_extensions
    import Pkg

    @test _extension_triggers(Dict()) == []
    exts = Dict("ExtA" => "A", "ExtBC" => ["B", "C"])
    @test _extension_triggers(Dict("extensions" => exts)) ==
        ["ExtA" => ["A"], "ExtBC" => ["B", "C"]]

    mktempdir() do root
        mkpath(joinpath(root, "test", "ad"))
        write(
            joinpath(root, "Project.toml"),
            """
            name = "P"

            [weakdeps]
            A = "11111111-1111-1111-1111-111111111111"
            B = "22222222-2222-2222-2222-222222222222"
            C = "33333333-3333-3333-3333-333333333333"

            [extensions]
            ExtA = "A"
            ExtBC = ["B", "C"]
            """
        )
        env = joinpath(root, "test", "ad")
        write(
            joinpath(env, "Project.toml"),
            "[deps]\nA = \"11111111-1111-1111-1111-111111111111\"\n" *
                "B = \"22222222-2222-2222-2222-222222222222\"\n"
        )
        # `ExtBC` needs C as well, which the environment lacks: no item for it.
        loadable, weak = _loadable_extensions(root, env)
        @test loadable == [("ExtA", ["A"])]
        @test weak["B"] == "22222222-2222-2222-2222-222222222222"
        # A package with no extensions has nothing to check.
        write(joinpath(root, "Project.toml"), "name = \"P\"\n")
        @test isempty(first(_loadable_extensions(root, env)))
    end
end

@testitem "test_extensions_load fails for an extension that cannot load" begin
    using Test
    import Pkg

    kit = dirname(dirname(Base.find_package("EpiAwarePackageTools")))
    mktempdir() do dir
        trig = joinpath(dir, "Trig")
        pkg = joinpath(dir, "ExtPkg")
        env = joinpath(pkg, "test", "ad")
        for d in (joinpath(trig, "src"), joinpath(pkg, "src"))
            mkpath(d)
        end
        mkpath(joinpath(pkg, "ext"))
        mkpath(env)
        write(
            joinpath(trig, "Project.toml"),
            "name = \"Trig\"\nuuid = \"11111111-1111-1111-1111-111111111111\"\n"
        )
        write(joinpath(trig, "src", "Trig.jl"), "module Trig end\n")
        write(
            joinpath(pkg, "Project.toml"),
            """
            name = "ExtPkg"
            uuid = "33333333-3333-3333-3333-333333333333"

            [weakdeps]
            Trig = "11111111-1111-1111-1111-111111111111"

            [extensions]
            ExtPkgTrigExt = "Trig"
            """
        )
        write(joinpath(pkg, "src", "ExtPkg.jl"), "module ExtPkg end\n")
        ext = joinpath(pkg, "ext", "ExtPkgTrigExt.jl")
        # `Pkg.develop` rather than `[sources]`, which Julia 1.10 ignores.
        write(joinpath(env, "Project.toml"), "")
        script = joinpath(env, "check.jl")
        write(
            script, """
            using Test, ExtPkg, EpiAwarePackageTools
            try
                EpiAwarePackageTools.test_extensions_load(ExtPkg)
            catch
                exit(3)
            end
            """
        )
        run_check() = success(
            pipeline(
                `$(Base.julia_cmd()) --project=$env $script`;
                stdout = devnull, stderr = devnull
            )
        )
        develop = "using Pkg; Pkg.develop([" *
            "PackageSpec(path = ARGS[1]), PackageSpec(path = ARGS[2]), " *
            "PackageSpec(path = ARGS[3])])"
        julia = Base.julia_cmd()
        run(
            pipeline(
                `$julia --project=$env -e $develop $kit $trig $pkg`;
                stdout = devnull, stderr = devnull
            )
        )
        # An extension that loads passes.
        write(ext, "module ExtPkgTrigExt\nusing ExtPkg, Trig\nend\n")
        @test run_check()
        # One that throws when it loads fails the check.
        broken = "module ExtPkgTrigExt\nusing ExtPkg, Trig\nerror(\"boom\")\n" *
            "end\n"
        write(ext, broken)
        @test !run_check()
    end
end

@testitem "check_broken replays a tape prepared at the preparation point" begin
    using Test
    using EpiAwarePackageTools
    using ADTypes: AutoForwardDiff, AutoReverseDiff
    using DifferentiationInterface: DifferentiationInterface
    import DifferentiationInterfaceTest as DIT
    import ForwardDiff, ReverseDiff

    ref(f, θ) = DifferentiationInterface.gradient(f, AutoForwardDiff(), θ)
    # A branch on the value: a tape recorded at the zero vector takes the
    # linear branch, so it is stale at a point on the other side.
    branching(x) = x[1] > 0.5 ? sum(abs2, x) : sum(x)
    steady(x) = sum(abs2, x)
    θ = [1.0, 2.0]
    stale = DIT.Scenario{:gradient, :out}(
        branching, θ; name = "branching", res1 = ref(branching, θ)
    )
    fine = DIT.Scenario{:gradient, :out}(
        steady, θ; name = "steady", res1 = ref(steady, θ)
    )
    compiled = AutoReverseDiff(compile = true)
    # The tape is recorded at the zero vector, so a fresh gradient at `θ`
    # would be right and the replay is wrong.
    @test DifferentiationInterface.gradient(branching, compiled, θ) ≈
        ref(branching, θ)
    mutable struct Tally <: Test.AbstractTestSet
        description::String
        fails::Int
        broken::Int
    end
    Tally(desc::String; kwargs...) = Tally(desc, 0, 0)
    function Test.record(ts::Tally, child::Tally)
        ts.fails += child.fails
        ts.broken += child.broken
        return child
    end
    function Test.record(ts::Tally, res::Test.Result)
        (res isa Test.Fail || res isa Test.Error) && (ts.fails += 1)
        res isa Test.Broken && (ts.broken += 1)
        return res
    end
    function Test.finish(ts::Tally)
        Test.get_testset_depth() > 0 && Test.record(Test.get_testset(), ts)
        return ts
    end
    function tally(s, b; reg = nothing)
        return @testset Tally "t" begin
            check_broken([s], b; strict = true, label = "b", reg)
        end
    end
    # A declared-broken entry whose replay is wrong stays broken.
    r = tally(stale, compiled)
    @test (r.fails, r.broken) == (0, 1)
    # One that works is reported as fixed, a failure under `strict`.
    r = tally(fine, compiled)
    @test (r.fails, r.broken) == (1, 0)
    # A backend with no recorded tape is unchanged.
    r = tally(stale, AutoForwardDiff())
    @test (r.fails, r.broken) == (1, 0)

    # A branch the preparation point and `θ` are both short of is found only
    # by replaying elsewhere, which needs the registry's replay points.
    far(x) = x[1] > 1.5 ? sum(abs2, x) : sum(x)
    later = DIT.Scenario{:gradient, :out}(
        far, θ; name = "far", res1 = ref(far, θ)
    )
    r = tally(later, compiled)
    @test (r.fails, r.broken) == (1, 0)
    r = tally(later, compiled; reg = (;))
    @test (r.fails, r.broken) == (0, 1)
    r = tally(fine, compiled; reg = (;))
    @test (r.fails, r.broken) == (1, 0)
end

@testitem "AD harness flags an objective that does not infer a concrete type" begin
    using Test
    using EpiAwarePackageTools
    using ADTypes: AutoForwardDiff, AutoEnzyme
    using DifferentiationInterface: Constant
    import DifferentiationInterfaceTest as DIT
    import ForwardDiff

    mutable struct CountingTestSet <: Test.AbstractTestSet
        description::String
        fails::Int
    end
    CountingTestSet(desc::String; kwargs...) = CountingTestSet(desc, 0)
    function Test.record(ts::CountingTestSet, child::CountingTestSet)
        ts.fails += child.fails
        return child
    end
    function Test.record(ts::CountingTestSet, res::Test.Result)
        (res isa Test.Fail || res isa Test.Error) && (ts.fails += 1)
        return res
    end
    function Test.finish(ts::CountingTestSet)
        Test.get_testset_depth() > 0 && Test.record(Test.get_testset(), ts)
        return ts
    end
    function failures(f)
        ts = @testset CountingTestSet "failures" begin
            f()
        end
        return ts.fails
    end

    # A stable objective, one that infers `Any` because a `Ref{Any}` hides the
    # value's type, and a stable one with a context.
    stable(θ) = sum(abs2, θ)
    hidden(θ) = Ref{Any}(sum(abs2, θ))[]
    with_context(θ, c) = sum(abs2, θ .- c)
    θ = [1.0, 2.0]
    scen(f, name, args...) = DIT.Scenario{:gradient, :out}(
        f, θ, args...; name = name
    )
    ctx = Constant([0.5, 0.5])
    good = [scen(stable, "stable"), scen(with_context, "ctx", ctx)]
    bad = scen(hidden, "hidden")
    # A type built from a run-time `Int`, as in the case that returned a wrong
    # gradient on Enzyme forward: the compiler cannot see which method runs, and
    # the methods return different types.
    struct Flag{B} end
    flag(n::Int) = Flag{n > 0}()
    weigh(::Flag{true}, θ) = sum(abs2, θ)
    weigh(::Flag{false}, θ) = 0
    by_int(θ) = weigh(flag(length(θ)), θ)
    typed_by_int = scen(by_int, "typed_by_int")

    @testset "the helper names the scenarios that do not infer" begin
        gaps = EpiAwarePackageTools._ad_return_type_gaps
        @test isempty(gaps(good))
        @test gaps([good; bad]) == ["hidden"]
        @test gaps([typed_by_int]) == ["typed_by_int"]
    end

    # A stand-in for Enzyme forward: the check reads only the backend's type
    # and its mode's type name, so Enzyme need not be loaded.
    struct ForwardMode end
    struct ReverseMode end
    forward = AutoEnzyme(mode = ForwardMode())
    reverse_mode = AutoEnzyme(mode = ReverseMode())
    check = EpiAwarePackageTools._check_return_types

    @testset "Enzyme forward fails on an objective that infers Any" begin
        @test failures(() -> check("Enzyme", forward, [bad])) == 1
        @test failures(() -> check("Enzyme", forward, [bad, typed_by_int])) == 1
        @test failures(() -> check("Enzyme", forward, good)) == 0
    end

    @testset "other backends are not checked" begin
        @test_logs check("ForwardDiff", AutoForwardDiff(), [bad])
        @test_logs check("Enzyme reverse", reverse_mode, [bad])
        @test failures(() -> check("Enzyme reverse", reverse_mode, [bad])) == 0
    end
end

@testitem "the run_selected script fails on a bad or empty run" begin
    template = joinpath(
        dirname(@__DIR__), "templates", "test", "ad", "run_selected.jl"
    )
    mktempdir() do dir
        script = joinpath(dir, "run_selected.jl")
        write(
            script,
            replace(
                read(template, String),
                "{{AD_BACKEND_PACKAGES}}" => "ForwardDiff"
            )
        )
        mkpath(joinpath(dir, "ADFixtures", "src"))
        write(
            joinpath(dir, "ADFixtures", "Project.toml"),
            "name = \"ADFixtures\"\n" *
                "uuid = \"9d1b0a52-6f0e-4f39-9c5e-2f6b1a1f0c11\"\n"
        )
        write(
            joinpath(dir, "ADFixtures", "src", "ADFixtures.jl"),
            """
            module ADFixtures
            f_ok(θ) = sum(abs2, θ)
            f_throws(θ) = sum(abs2, Float64.(θ))
            scen(name, f, res1) = (;
                name, f, x = [1.0, 2.0], contexts = (), res1,
                prep_args = (; x = [0.0, 0.0], contexts = ()),
            )
            scenarios(; with_reference = true) = [
                scen("right", f_ok, [2.0, 4.0]),
                scen("wrong", f_ok, [0.0, 0.0]),
                scen("throwing", f_throws, [2.0, 4.0]),
                scen("skipped", f_ok, [2.0, 4.0]),
            ]
            backends() = [
                (name = "ForwardDiff", backend = Main.AutoForwardDiff()),
            ]
            backend_skip_scenarios() =
                Dict("ForwardDiff" => Set(["skipped"]))
            end
            """
        )
        sep = Sys.iswindows() ? ';' : ':'
        path = join([Base.load_path(); dir], sep)
        function run_script(scenario; shard = "1/1")
            out = IOBuffer()
            cmd = addenv(
                `$(Base.julia_cmd()) --color=no $script --scenario $scenario`,
                "JULIA_LOAD_PATH" => path, "AD_SHARD" => shard
            )
            proc = run(pipeline(ignorestatus(cmd); stdout = out, stderr = out))
            return proc.exitcode, String(take!(out))
        end

        code, log = run_script("right")
        @test code == 0
        @test occursin("test items in test/ad not run", log)
        @test occursin("done: 1 PASS, 0 MISMATCH, 0 ERROR, 0 SKIPPED", log)
        for (name, count) in (
                "wrong" => "1 MISMATCH, 0 ERROR",
                "throwing" => "0 MISMATCH, 1 ERROR",
            )
            code, log = run_script(name)
            @test code == 1
            summary = last(split(log, "done: "))
            @test occursin(count, summary)
            @test occursin(name, summary)
        end
        @test first(run_script("skipped")) == 1
        code, log = run_script("right"; shard = "2/2")
        @test code == 1
        @test occursin("done: 0 PASS", log)
    end
end

@testitem "a compiled ReverseDiff tape is replayed away from its record" begin
    using ADTypes: AutoForwardDiff, AutoReverseDiff
    import DifferentiationInterface as DI
    using ReverseDiff, ForwardDiff
    using EpiAwarePackageTools: run_selected, _replay_failures

    # A formula chosen by value: right at the record point, wrong past it.
    switch(θ, c) = θ[1] > 1 ? c * θ[1]^2 : c * θ[1]
    smooth(θ, c) = c * θ[1]^2
    scen(name, f) = (;
        name, f, x = [0.5], contexts = (DI.Constant(3.0),), res1 = nothing,
        prep_args = (; x = [0.0], contexts = (DI.Constant(3.0),)),
    )
    compiled = AutoReverseDiff(; compile = true)
    scens = [scen("switch", switch), scen("smooth", smooth)]
    reg = (; backends = () -> [(name = "compiled", backend = compiled)])

    failed = _replay_failures(reg, scens, compiled, 1.0e-10)
    @test first.(failed) == ["switch"]
    @test isempty(
        _replay_failures(
            reg, scens, AutoReverseDiff(; compile = false), 1.0e-10
        )
    )
    # Points from the registry replace the defaults.
    same_side = (;
        replay_points = () -> Dict("switch" => [[0.2], [0.9]]),
    )
    @test isempty(
        _replay_failures(same_side, scens, compiled, 1.0e-10)
    )

    # A wrong value with a right gradient is a failure too.
    offset(θ, c) = θ[1] + (θ[1] > 1 ? c : 0)
    failed = _replay_failures(
        reg, [scen("offset", offset)], compiled, 1.0e-10
    )
    @test first.(failed) == ["offset"]

    # A scalar point is replayed, and a function that evaluates nowhere else
    # is reported rather than passed.
    scalar = merge(scen("scalar", (θ, c) -> θ > 1 ? c * θ : θ), (; x = 0.5))
    failed = _replay_failures(reg, [scalar], compiled, 1.0e-10)
    @test first.(failed) == ["scalar"]
    at(v) = v isa ForwardDiff.Dual ? ForwardDiff.value(v) : v
    narrow(θ, c) = at(θ[1]) == 0.5 ? c * θ[1] : error("outside")
    failed = _replay_failures(
        reg, [scen("narrow", narrow)], compiled, 1.0e-10
    )
    @test occursin("nothing was replayed", last(only(failed)))

    # A scenario whose own point does not evaluate is replayed at the others.
    hole(θ, c) = θ[1] == 0.5 ? error("outside") : switch(θ, c)
    failed = _replay_failures(reg, [scen("hole", hole)], compiled, 1.0e-10)
    @test first.(failed) == ["hole"]

    # A tape recorded where the score is `-Inf` must not stay there.
    dead(θ, c) = θ[1] > 1 ? c * θ[1] : θ[1] - Inf
    failed = _replay_failures(reg, [scen("dead", dead)], compiled, 1.0e-10)
    @test first.(failed) == ["dead"]

    # A finite value with a `NaN` gradient fails rather than being skipped.
    spike(θ, c) = c * θ[1] + (θ[1] > 1 ? sqrt(θ[1] - θ[1]) : zero(θ[1]))
    failed = _replay_failures(reg, [scen("spike", spike)], compiled, 1.0e-10)
    @test occursin("no finite gradient", last(only(failed)))

    # A gradient that is zero everywhere fails unless the registry says so.
    flat(θ, c) = c + zero(θ[1])
    failed = _replay_failures(reg, [scen("flat", flat)], compiled, 1.0e-10)
    @test occursin("zero at every point", last(only(failed)))
    meant = (; zero_gradient_scenarios = () -> Dict("flat" => "a constant"))
    @test isempty(
        _replay_failures(meant, [scen("flat", flat)], compiled, 1.0e-10)
    )

    # Both gradients are 3 at the scenarios' own point.
    registry = (;
        scenarios = (; with_reference = true) -> [
            merge(s, (; res1 = [3.0])) for s in scens
        ],
        backends = reg.backends,
    )
    results = run_selected(registry; verbose = false)
    @test [r.status for r in results] == [:mismatch, :pass]
end

@testitem "a scenario that captures a boxed variable is named" begin
    using EpiAwarePackageTools: _boxed_scenarios

    function boxed()
        scale = 1.0
        scale = 2.0
        return θ -> scale * θ[1]
    end
    plain = let scale = 2.0
        θ -> scale * θ[1]
    end
    # The box sits under a captured function, a struct field or an array.
    nested = let g = boxed()
        θ -> g(θ)
    end
    field = Base.Fix1(map, boxed())
    held = let fs = Any[plain, boxed()]
        θ -> fs[1](θ)
    end
    # A function that holds itself through an array is walked once.
    cycle = let fs = Any[]
        f = θ -> length(fs) * θ[1]
        push!(fs, f)
        f
    end
    scenarios = [
        (; name, f, contexts = ()) for (name, f) in (
                ("boxed", boxed()), ("plain", plain), ("nested", nested),
                ("field", field), ("held", held), ("cycle", cycle),
            )
    ]
    context = (; name = "context", f = plain, contexts = (boxed(),))
    @test _boxed_scenarios([scenarios; context]) ==
        ["boxed", "nested", "field", "held", "context"]

    # The check says that it ran, and over how many.
    @test_logs (:info, "Scenarios checked for boxed captures") begin
        EpiAwarePackageTools._check_boxed_captures(scenarios[2:2])
    end
end

@testitem "run_selected reports a boxed capture as a mismatch" begin
    using EpiAwarePackageTools: run_selected
    using ADTypes: AutoForwardDiff
    using DifferentiationInterface: DifferentiationInterface
    using DifferentiationInterfaceTest: DifferentiationInterfaceTest as DIT
    using ForwardDiff: ForwardDiff

    function boxed()
        scale = 1.0
        scale = 2.0
        return θ -> scale * θ[1]
    end
    reg = (
        scenarios = (; with_reference = true) -> [
            DIT.Scenario{:gradient, :out}(
                boxed(), [1.0]; name = "boxed", res1 = [2.0]
            ),
        ],
        backends = () -> [(name = "FD", backend = AutoForwardDiff())],
    )
    result = only(run_selected(reg; verbose = false))
    @test result.status == :mismatch
    @test result.detail == "MISMATCH (boxed variable); was PASS"
end

@testitem "AD harness flags a gradient that changes a constant input" begin
    using Test
    using EpiAwarePackageTools
    using ADTypes: AutoForwardDiff
    using DifferentiationInterface: DifferentiationInterface, Constant, Cache
    import DifferentiationInterfaceTest as DIT
    import ForwardDiff

    # An objective that writes to its context, as a backend can.
    writes(θ, c) = (c[2] += 1; sum(abs2, θ) * c[1])
    keeps(θ, c) = sum(abs2, θ) * c[1]
    θ = [1.0, 2.0]
    scen(f, name, ctx) = DIT.Scenario{:gradient, :out}(
        f, θ, ctx; res1 = 2 .* θ, name = name
    )
    reg = (
        scenarios = (; with_reference = true) -> [
            scen(keeps, "keeps", Constant([1.0, 0.0])),
            scen(writes, "writes", Constant([1.0, 0.0])),
            scen(writes, "writes a cache", Cache([1.0, 0.0])),
        ],
        backends = () -> [(name = "ForwardDiff", backend = AutoForwardDiff())],
        backend_skip_scenarios = () -> Dict{String, Vector{String}}(),
    )

    results = run_selected(reg; verbose = false)
    details = Dict(r.scenario => r.detail for r in results)
    @test details["writes"] == "MISMATCH (changed an input)"
    @test details["keeps"] == "PASS"
    @test details["writes a cache"] != "MISMATCH (changed an input)"

    intact(s) = last(
        EpiAwarePackageTools._gradient(
            DifferentiationInterface, s, AutoForwardDiff()
        )
    )
    @test intact(scen(keeps, "keeps", Constant([1.0, 0.0])))
    @test !intact(scen(writes, "writes", Constant([1.0, 0.0])))
    @test intact(scen(writes, "cache", Cache([1.0, 0.0])))
    # `NaN` in a constant compares by bytes.
    @test intact(scen(keeps, "NaN", Constant([1.0, NaN])))
    # The check records a failure, which is collected here rather than raised.
    mutable struct Collect <: Test.AbstractTestSet
        description::String
        fails::Int
    end
    Collect(desc::String; kwargs...) = Collect(desc, 0)
    Test.record(ts::Collect, res::Test.Fail) = (ts.fails += 1; res)
    Test.record(ts::Collect, res) = res
    Test.finish(ts::Collect) = ts
    check(f) = EpiAwarePackageTools._check_inputs_intact(
        "ForwardDiff", AutoForwardDiff(), [scen(f, "s", Constant([1.0, 0.0]))]
    )
    logged = (:error, r"changed the point or a constant")
    @test_logs logged match_mode = :any begin
        ts = @testset Collect "collect" begin
            check(writes)
        end
        @test ts.fails == 1
    end
    @test_logs check(keeps)
end

@testitem "default replay points leave no element shifted to zero" begin
    using Test
    using EpiAwarePackageTools: _default_replay_points

    x = [0.4, 1.2, 0.0]
    points = _default_replay_points(x)
    # `0.4 - 0.4` and `1.2 - 1.2` would be zero.
    @test all(p -> !iszero(p[1]) && !iszero(p[2]), points)
    # An element that starts at zero may stay there.
    @test any(p -> iszero(p[3]), points)
    @test any(p -> p[1] < 0, points)
    @test !isempty(_default_replay_points(Float32[0.3, 2.5]))
    for x in (Float32[0.3, 2.5], Float32[0.3 1.0; 2.5 0.1])
        @test all(p -> eltype(p) == Float32, _default_replay_points(x))
    end
end
