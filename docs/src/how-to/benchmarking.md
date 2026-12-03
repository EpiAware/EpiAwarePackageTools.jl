# [Benchmarking](@id benchmarking)

Benchmarking is opt-in.
A package that ships a real performance suite enables it, and everything else
skips the benchmark CI, the suite skeleton, and the benchmark docs page.
This page describes what the kit sets up when benchmarks are enabled, how the
two benchmark workflows differ, and how to add scenarios.
See [Infrastructure and template sync](@ref infrastructure) for the
managed-versus-package-owned split.

## Opting in

Pass `benchmarks = true` to `scaffold` (or `update`).

```julia
scaffold(pkgdir(MyPackage); benchmarks = true)
```

This writes the benchmark CI callers, the `benchmark/` suite skeleton, and the
package-owned benchmark docs prose hook.
Without the flag none of these are written, so a package that does not track
performance carries no benchmark machinery at all.

## The `benchmark/` suite

`scaffold` lays down a `benchmark/` directory.

- `benchmark/benchmarks.jl` (package-owned) defines the suite.
  It builds a BenchmarkTools `BenchmarkGroup` named `SUITE`, which the runners
  consume.
- `benchmark/run.jl` (managed) runs this checkout's suite and saves the results
  to JSON through the shared benchmark harness.
- `benchmark/compare.jl` (managed) builds the base-versus-head comparison
  comment.
- `benchmark/Project.toml` (package-owned) is the benchmark environment.

You write the measurements in `benchmarks.jl` and leave the runners alone.
Group evaluation benchmarks under their own keys, and put AD-gradient
benchmarks under an `"AD gradients"` group so the comparison comment folds them
into a compact per-scenario-by-backend matrix.

```julia
const SUITE = BenchmarkGroup()
SUITE["Evaluation"]["logpdf"] = @benchmarkable logpdf(d, x)
SUITE["AD gradients"]["logpdf"]["ForwardDiff"] = @benchmarkable gradient(...)
```

Run the suite locally with `julia --project=benchmark benchmark/run.jl`.

## Two workflows, disjoint triggers

The kit ships two benchmark workflows that never run on the same event.

### PR comparison

`benchmark.yaml` runs on pull requests that touch `src`, `ext`, `benchmark`, or
the AD fixtures, and posts a single comparison comment.
It benchmarks each revision in its own job, so the base branch runs the base
branch's sources and fixtures while the pull request runs its own.
That separation is what lets the AD-gradient benchmarks be compared across an
API change, where staging one set of fixtures against both revisions could not.
It also keeps a single runner from loading two heavy AD stacks at once.

The comparison job builds the comment through
`EpiAwarePackageTools.Benchmarks.compare_comment`, which produces a bucketed
summary plus collapsed detail tables split into evaluation and AD-gradient
sections.
The comment carries a marker so a re-run updates the existing comment rather
than posting a new one.

The comparison is informational by default.
To make a slow pull request fail the check, set a regression threshold, e.g. `update("."; benchmark_regression_threshold = 1.2)`.
The threshold is a ratio of pull request to base minimum time, so `1.2` flags any benchmark at least 20% slower.
It uses the same rule as the regression flag on the history page.
The comment still posts, then ends with a regression gate section naming the benchmarks that reached the threshold, and a final step fails the job listing them.
Pick a threshold above the run-to-run noise of your suite, or noisy benchmarks will fail the check at random.
A bare `update` keeps the committed threshold.
To turn the gate off, delete the `BENCHMARK_REGRESSION_THRESHOLD` line from `benchmark.yaml`.

### Performance history

`benchmark-history.yaml` runs on pushes to `main` and on tags, and accumulates
a timeline rather than posting a comment.
It benchmarks the last few tagged releases plus the pushed commit with
AirspeedVelocity, renders a per-benchmark plot and a ratio table, and deploys
them to a dedicated `benchmarks` branch under `history/`.

The history deploy is deliberately separate from the documentation deploy.
Documenter force-pushes the `gh-pages` branch on every docs build, so writing
the timeline there would clobber it;
a dedicated branch keeps the two independent.

The `benchmarks` branch needs no cleanup workflow, unlike the documentation
previews.
Nothing pull-request-scoped is written there: `benchmark.yaml` keeps its results
as job artifacts, which GitHub expires on its own, and only pushes to `main`,
tags and a manual dispatch reach the branch at all.
Each deploy replaces the published folder rather than adding to it, so the
branch holds one run's output and does not grow.
Concurrent writers are serialised on the `benchmark-history-deploy` concurrency
group without cancelling, so a tag push and a `main` push queue rather than lose
each other's commits;
anything else that writes the branch must join that group.

The raw per-revision result files are published under `history/results/`,
alongside a `latest.json` copy of the revision the run measured.
The AD-comparison docs page reads its gradient numbers from there rather than
measuring the whole backend grid again during the docs build.

The rendered timeline becomes the "Performance over time" page under the
site's Benchmarks section.
That page is a presentation of results, not a how-to.
It opens with a summary across the package (one row per suite, its ratio
against the oldest shown revision, a trend arrow and a regression flag) and a
combined trend plot, then gives each benchmark suite its own section with the
timing and allocation tables for that suite.
The trend plot needs `Plots` in the documentation environment.
`scaffold` seeds it there when `benchmarks = true`.
Where it is absent the plot degrades to an `@info` note and the rest of the
page still builds, so a docs environment without `Plots` loses the plot rather
than the build.
Your package-owned prose in `docs/benchmarks.md` is spliced at the foot of the
page under "About these benchmarks", so what the suite covers and how to run
it is there without standing between the reader and the numbers.

### Unregistered `[sources]` dependencies

Both benchmark workflows install the package as a *dependency*, and Pkg honours
only the active project's `[sources]` section.
A package that pins a dependency there by git url and revision because that
dependency is not yet registered (an EpiAware package in its pre-registration
window, say) would therefore fail to resolve it, with `has no known versions!`.
AirspeedVelocity's `benchpkg` hits the same wall in the temp project it builds
per revision, which is why the existing staging trick for *path* sources cannot
help: this is registry-level absence, not a relative path.

Both workflows head this off with a step that calls
`EpiAwarePackageTools.Benchmarks.bootstrap_sources_registry`.
It reads the package's `[sources]`, clones each unregistered git pin at its
revision, and registers it into a throwaway `LocalRegistry` in the runner's
depot.
Registries, unlike sources, are depot-level, so the dependency then resolves by
name in every environment on that runner, including benchpkg's temp projects.
Nothing is pushed anywhere and the registry dies with the runner.

A package with no `[sources]` section skips the step in shell, before anything
is installed, so it pays nothing for machinery it does not use.
A package whose `[sources]` are all path pins or already-registered names runs
the check and does no registry work: nothing is cloned and no registry is
created.
Either way the step needs no configuration, and it retires itself as
dependencies reach the General registry.

The scratch registry is removed and rebuilt on every run, including runs with
nothing to register.
A runner restores its depot from a cache, so the previous run's registry is
often still sitting there, and an unregistered dependency does not bump its
version when its revision moves;
reusing the cached registry would therefore pin the benchmark to whatever
revision was registered first.
Removing it unconditionally is also what lets the step retire itself: once the
dependency reaches a registry and the package drops its pin, a leftover scratch
registry carrying that name would fail the whole depot with a registry hash
mismatch.

Two limits are worth knowing.
A `[sources]` pin on a package that a registry already knows cannot be
honoured, because the benchmark environment resolves that dependency from the
registry rather than from the pin;
the step warns rather than leaving you to infer it from the numbers.
Registration is also not transitive: a pinned dependency that itself pins an
unregistered dependency must have that inner pin repeated in the benchmarked
package.

## Adding scenarios

Add benchmarks by extending `SUITE` in `benchmark/benchmarks.jl`.
New evaluation measurements go under an evaluation group;
new gradient measurements go under the `"AD gradients"` group so they fold into
the comparison matrix.
Because the comparison workflow benchmarks each revision from its own checkout,
a new scenario is measured on both sides of a pull request automatically once it
is on the pull request branch.
Describe what the suite covers and how to read the timeline in
`docs/benchmarks.md`, which is spliced verbatim at the foot of the generated
"Performance over time" page.
