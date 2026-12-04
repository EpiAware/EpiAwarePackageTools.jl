# PACKAGE-OWNED — scaffold writes this once and never overwrites it.
#
# Benchmark suite definition. Build a BenchmarkTools `BenchmarkGroup` named
# `SUITE`; the managed `run.jl` / `compare.jl` consume it. Put AD-gradient
# benchmarks under the `"AD gradients"` group so the comparison comment folds
# them into a compact per-(scenario x backend) matrix. Edit freely.

using BenchmarkTools
using {{PACKAGE}}

# One second per benchmark, matching the pull request workflow. benchpkg runs
# this script for every revision and has no flag for the budget, and an
# untuned run otherwise defaults to five seconds per benchmark.
BenchmarkTools.DEFAULT_PARAMETERS.seconds = 1

const SUITE = BenchmarkGroup()

# `benchmark-history.yaml` sets `BENCHMARK_TIER` to the tier it is timing:
# empty for the default tier, or a `benchmark_history_tiers` name on its daily
# schedule. Read it here to add a grid too slow for every push, e.g.
#   const FULL = get(ENV, "BENCHMARK_TIER", "") == "full"

# Example evaluation benchmark — replace with the package's own:
# SUITE["Evaluation"]["example"] = @benchmarkable sum(rand(100))
{{AD_BENCH_SUITE}}
