# AD tooling

The kit checks each package's gradients against a ForwardDiff reference on every supported AD backend, in CI. See [Infrastructure and template sync](/explanation/infrastructure#infrastructure) for which files are managed and which the package owns.

>
> AD backends do not all agree. One can return a wrong gradient on a construct it mishandles while the model still evaluates and the sampler still runs. So every backend runs the same scenarios against the same reference, each as its own CI job. A scenario a backend cannot handle is recorded as broken rather than dropped.
>

## Opting in

Pass `ad = true` to `scaffold` (the default for a numerical package). A tooling or non-numerical package passes `ad = false`.

```julia
scaffold(pkgdir(MyPackage); ad = true)
```

This writes the AD CI caller, the `test/ad/` harness, the `ADFixtures` registry skeleton and the AD test environment.

> - `test/ad/setup.jl` (managed) wires the shared harness to the registry and exposes [`test_working_backend`](/lib/public#EpiAwarePackageTools.test_working_backend) and [`test_partial_backend`](/lib/public#EpiAwarePackageTools.test_partial_backend) as locals.
>
> - `test/ad/scenarios.jl` (package-owned) has one starter `@testitem` per backend, tagged so CI can select one backend by tag.
>
> - `test/ad/runtests.jl` (managed) discovers those items with TestItemRunner.
>
> - `test/ADFixtures/` (package-owned) is the registry skeleton, with a placeholder scenario that runs out of the box.
>
>
> The AD items have their own environment and CI, kept out of the main test run, because Enzyme, Mooncake and the rest are heavy dependencies.
>

## Registering scenarios

Replace the placeholder scenario in `test/ADFixtures/src/ADFixtures.jl` with the package's own differentiable log densities. Add the backends the package supports to `backends()`. You can group scenarios by category, for example marginal and latent, and select a category from a test item. Each backend is its own `@testitem` in `test/ad/scenarios.jl`.

```julia
@testitem "ForwardDiff gradients (latent)" tags=[:ad, :forwarddiff] setup=[ADHelpers] begin
    test_working_backend("ForwardDiff"; category = :latent)
end
```

## The registry contract

The harness talks to a package's fixtures through the [`ADRegistry`](/lib/public#EpiAwarePackageTools.ADRegistry) contract. A registry is any object, usually the package's `ADFixtures` module, that defines:
- `scenarios(; with_reference, kwargs...)` returning the gradient scenarios, each with its function, input, contexts and ForwardDiff reference.

- `backends()` returning the backends to test as `(; name, backend)` named tuples.

Optional accessors, which default to empty:
- `broken_scenario_names()` for scenarios broken on every backend.

- `backend_broken_scenarios()` for per-backend broken scenarios.

- `backend_skip_scenarios()` for per-backend scenarios too unstable to run at all.

- `reference_skip_scenarios()` for scenarios whose ForwardDiff reference is not cross-checked (see below).

Each is a `Dict` from scenario name to the reason it is broken, and the per-backend ones are keyed by backend name first.

A package can also define `benchmark_scenario_names()`, a vector of scenario names, to limit what the docs benchmark page measures when the full registry makes the docs build too slow. The seed does not define it, and the managed page reads it when it exists. The page then says how many of the scenarios it times. A docs build without published results times every scenario on every backend, and about a hundred scenarios can run past a 90 minute CI job.

```julia
backend_broken_scenarios() = Dict(
    "Enzyme reverse" => Dict("AR" => "needs runtime activity: ..."),
)
```

A broken or skipped scenario is an open failure, so it states its cause. `test_working_backend` fails an entry with no reason, and one that names a scenario or backend that no longer exists ([`test_ad_broken_reasons`](/lib/public#EpiAwarePackageTools.test_ad_broken_reasons)). It also fails when a gradient changes the point or a `Constant` context of a working scenario, so a buffer the backend writes to belongs in a `Cache`. It also fails an entry that now passes, naming the backend and scenario, so a fixed gap cannot stay on the list. Each backend's open failures are printed with their causes, and added to the GitHub Actions job summary, so the count is visible in the run. [`ad_backend_support_table`](/lib/public#EpiAwarePackageTools.ad_backend_support_table) shows the open-failure count and each cause.

### Checking the reference

Every backend is compared to the ForwardDiff reference, so an error specific to ForwardDiff would pass unseen. The ForwardDiff job therefore also checks each reference against finite differences ([`test_reference_gradients`](/lib/public#EpiAwarePackageTools.test_reference_gradients)). It checks a scenario of at most 20 inputs entry by entry, and a longer one along 10 random directions, at `rtol = 1e-4`. An input at the end of its range, where the function has a finite value on one side only, is differenced to that side. The check uses the 5-point methods of FiniteDifferences.jl. It therefore needs `FiniteDifferences` in the `test/ad` environment. `scaffold` seeds it, and `update` adds it to an existing `test/ad/Project.toml`. Where they are meaningless (a non-smooth scenario), name it in `reference_skip_scenarios()` with the reason. Where a scenario holds part of its computation out of differentiation, `f` is not what its gradient is of. Name the function to difference instead in `reference_function_overrides()`. It is a `Dict` from scenario name to a function with the signature of `f`. A skipped reference is an open failure and is reported with the others, under the ForwardDiff backend. Pass `check_reference = false` to `test_working_backend` to turn the check off.

### Gradient tolerance

By default a gradient must match its reference to `rtol = 1e-6` and `atol = 1e-6` (`DEFAULT_GRADIENT_RTOL`, `DEFAULT_GRADIENT_ATOL`). To change this, define the optional `gradient_tolerance()` accessor. It returns `(; rtol, atol)` for every backend, or a `Dict` from backend name to one.

```julia
gradient_tolerance() = Dict("Enzyme reverse" => (; rtol = 1e-4, atol = 1e-6))
```

Loosen it only for the backend that needs it, with a comment saying why. The match is on the whole gradient vector, so a loose `rtol` lets one large coordinate hide a wrong small one.

## Writing fixtures

Define what a scenario calls as a user's model would, with functions and types at module level. A function defined inside `scenarios()` can fail in one backend for reasons a user's model never meets.

## Boxed captures

A captured variable that is assigned again is held in a `Core.Box`. The function then sees the last value assigned, and Enzyme can give it a zero gradient with no error. The harness fails a scenario that holds one, in its function, its contexts or anything they hold. `run_selected` reports it as a mismatch.

## Replaying a compiled tape

A compiled ReverseDiff tape keeps the branches taken where it was recorded. For a compiled ReverseDiff backend, `test_working_backend` compiles a tape for each scenario, with its contexts as constants, and replays it at other points. Values must match ForwardDiff to a relative `1e-6` and gradients to `1e-4`. A point where the value is finite and ForwardDiff's gradient is not fails too. So does a scenario whose gradient is zero at every point, as every backend agrees on zero. List one that is meant to be zero, with the reason, in `zero_gradient_scenarios()`.

The points are the scenario's `x`, shifted and scaled, leaving out any that would take an element to zero. Define the optional `replay_points()` accessor to choose them, such as one each side of a switch, or where the default points are outside the function's domain.

```julia
# The formula changes at 1.
replay_points() = Dict("my scenario" => [[0.2], [1.8]])
```

## Checking that package extensions load

The managed `test/ad/setup.jl` carries an "AD extensions load" test item, which runs once, in the first backend's job. Any other item with no backend tag runs there too. It checks that each package extension whose trigger packages are all in the `test/ad` environment loads. Julia only logs a warning when an extension fails to load, and the package then falls back to its generic path, which the gradient tests can pass. A failure names the extension and the error from loading it. An extension whose triggers are not in that environment is not checked, and no test, skipped or otherwise, is recorded for it. `test_extensions_load` is the function behind it.

## Running AD tests locally
- `task test-ad` runs every backend in the AD environment.

- `TAG=enzyme_reverse task test-ad-backend` runs one backend by tag, as CI does.

Both run with the Julia flags of the CI AD job, so code coverage is on. Enzyme type failures show only with coverage on, and a run without it can pass what CI fails. For a quick run, set `COVERAGE=none`, for example `COVERAGE=none task test-ad`. Running one backend by tag is the fastest way to reproduce a CI failure that only one backend hits.

## The backend matrix

The kit tests seven backends. ForwardDiff is also the reference the others are checked against.

|                Backend |     Package |
| ----------------------:| -----------:|
|            ForwardDiff | ForwardDiff |
|     ReverseDiff (tape) | ReverseDiff |
| ReverseDiff (compiled) | ReverseDiff |
|         Enzyme forward |      Enzyme |
|         Enzyme reverse |      Enzyme |
|       Mooncake forward |    Mooncake |
|       Mooncake reverse |    Mooncake |

>
> The list is defined once in the kit, in `_AD_BACKENDS`. It generates the README coverage-flag badge table, the `codecov.yml` per-backend flags, the coverage gate, the starter scenario test items, the AD dependencies in the harness, and the `backends` matrix the CI caller passes to the reusable workflow. The caller passes the matrix explicitly rather than using the reusable's default, so the CI matrix cannot drift from the badges and coverage flags. Change `_AD_BACKENDS` and all of these regenerate on the next sync.
>

## The CI workflow and status badge

`ad.yaml` runs the per-backend matrix on pushes to `main`, pull requests and merge queues. It skips only AD-irrelevant changes such as prose docs. Each backend uploads coverage under its own flag, and the coverage gate waits until every flag has reported. The README has one AD status badge for the whole matrix, with a coverage badge per backend in the table below it.

`ad-floor.yaml` runs Enzyme reverse on the oldest supported Julia, once a week, by hand, and when a pull request from `dev` into `main` is opened, reopened or marked ready. Name another integration branch with `update(path; integration_branch = "next")`, and later syncs keep it. Later pushes to that pull request do not start it. It is written only when `enzyme_reverse` is one of the package's backends.

### Giving a slow backend more time

Raise the per-job timeout, in minutes, with `ad_timeout`.

```julia
using EpiAwarePackageTools
update("."; ad_timeout = 120)
```

>
> It is written as `timeout_minutes` in the caller's `with:` block and kept by later syncs, so you pass it once. Leaving it unset writes no `timeout_minutes`, so the reusable workflow's default applies. Check first whether the job is slow or hanging, since a higher cap only stops it being killed.
>

### Strict and runtime-activity Enzyme

The default backend set uses plain `Enzyme.Forward` and `Enzyme.Reverse`, so a bug in Enzyme's activity analysis fails the harness instead of reaching users. `enzyme_forward_runtime` and `enzyme_reverse_runtime` wrap the mode in `Enzyme.set_runtime_activity`, and are off by default. Do not wrap a strict row in `set_runtime_activity` inside the registry. A package that needs runtime activity lists the `*_runtime` backends in `ad_backends`, keeps the strict rows, and gives the strict failures a reason in `backend_broken_scenarios()`. The support table shows each variant on its own row.

### Running the backends on another Julia version

The backends run on Julia `1`, the current release. `ad_julia_versions` runs each backend on each listed version.

```julia
using EpiAwarePackageTools
update("."; ad_julia_versions = ["1", "1.12"])
```

>
> The value is written as `julia_versions` in the caller's `with:` block and kept by later syncs. Coverage is uploaded from the first listed version only, so each per-backend flag gets one report. With more than one version, each job name ends with the version, for example `ForwardDiff (Julia 1.12)`.
>
> Alternatively, add a second caller of your own beside the managed `ad.yaml`, which syncs leave alone. Turn coverage off in it, so each flag still gets one report. Copy `backends` from the managed `ad.yaml`.
>
```yaml
# .github/workflows/ad-112.yaml
name: AD (Julia 1.12)

on:
  push:
    branches: [main]
  pull_request:

jobs:
  ad:
    uses: EpiAware/.github/.github/workflows/ad.yml@24fcf1ef918d135df4a0675f57db15f6d572fd66
    with:
      backends: '...'
      julia-version: '1.12'
      coverage: false
```
>
>

## The AD docs page

An `ad = true` package gets one managed page, `AD comparison`, in its Benchmarks nav group. It reports what each backend costs on the package's scenarios and has a short section on choosing a backend. Link to that section with `@ref ad-backends`.

### Where the page's numbers come from

The page reads the gradient timings the benchmark suite already published to the `benchmarks` branch. If there are none, it measures them during the docs build. You do not need to configure anything.

To read a different run, set `AD_BENCHMARK_RESULTS` in `docs/docs_config.jl` or as an environment variable.

```julia
# docs/docs_config.jl
const AD_BENCHMARK_RESULTS = "bench-results"
```

```
AD_BENCHMARK_RESULTS=bench-results julia --project=docs docs/make.jl
```

>
> `benchmark/benchmarks.jl` builds its `"AD gradients"` group from the same `test/ADFixtures` registry the tests use, keyed `["AD gradients"][scenario][backend]`. The pull request benchmark comment uses the same keys, so one suite feeds both. `benchmark-history.yaml` runs the suite on each push to `main` and deploys raw per-revision results to `history/results/` on the `benchmarks` branch. `latest.json` there is the revision that run measured. The docs build resolves the branch with `git`, as the performance-history page does for `history/table.md`, so no checkout step is needed.
>
> If the run has no gradient numbers, the docs build measures every (backend, scenario) pair itself. That is fine for a small registry but does not fit in a CI job for a large one. It measures each backend in a process of its own, so an abort inside one backend's compiler ends that process only and returns its memory. Every backend is tried. If a backend's process stops, the build log carries its reason and the last output. The docs build then fails naming the backends, so a real crash is never hidden.
>
> `AD_BENCHMARK_RESULTS` names a results file or a directory of them. In a directory, `latest.json` wins, otherwise the most recently written file. A git checkout gives every file the same modification time, which is why the run names its own revision. A relative path resolves against `docs/`. The environment variable overrides the const, so CI can point at a checkout without editing the package-owned config.
>
> When it reads results, the page renders what it finds and never measures:
> - Nothing found: the page says no measurements are available.
>
> - Some backends missing: the page renders those it has and names the rest. A gap means the suite does not cover that backend or names it differently from the registry. Both are package-owned and nothing checks that they agree.
>
>
> Costs are relative to ForwardDiff where it has numbers, otherwise to the first backend that does. Each time is the fastest sample of its benchmark, the estimator `DifferentiationInterfaceTest.benchmark_differentiation` reports.
>

## Making code AD-safe

This page is about testing that differentiable code works across backends. To make code differentiable in the first place, use [EpiAwareADTools.jl](https://github.com/EpiAware/EpiAwareADTools.jl). It holds the org's AD-safe evaluation hooks (`cdf_ad_safe`, `primal` and others) and AD workarounds, such as stripping an AD tape or giving a backend an analytic derivative for a `cdf` through `SpecialFunctions.gamma_inc`. A package imports it in its own source, and the scenarios registered here then test the result.

>
> The kit does not depend on EpiAwareADTools.jl. Each workaround there is documented against the upstream fix meant to replace it, and is deleted once that fix lands.
>
