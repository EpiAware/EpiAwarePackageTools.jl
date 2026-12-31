# Public API — EpiAwarePackageTools.jl

    EpiAwarePackageTools

Shared, package-agnostic test utilities for EpiAware Julia packages.

The helpers here are deliberately generic: they take a target module or a
backend/scenario registry and run a standard check over it, so each EpiAware
package can reuse one implementation rather than copying the same boilerplate.

Two groups are provided.

  - Package-quality wrappers ([`test_aqua`](@ref), [`test_jet`](@ref),
    [`test_explicit_imports`](@ref)) run Aqua, JET, and ExplicitImports over a
    target module. Aqua and ExplicitImports run in-process; JET runs in an
    isolated environment to avoid version clashes. Further QA helpers cover
    docstring conventions ([`test_docstring_format`](@ref)), per-extension
    method ambiguities ([`test_ext_ambiguities`](@ref)), doctests
    ([`test_doctest`](@ref)), and formatting/linting ([`test_formatting`](@ref),
    [`test_linting`](@ref)). README structure and wording have their own set:
    [`test_readme_sections`](@ref) for the standard section structure, plus
    [`test_readme_placeholders`](@ref), [`test_readme_prose`](@ref), and
    [`test_readme_bullets`](@ref) for the wording. The scaffolded quality
    testset runs all three by default, and a package switches one off with
    `placeholders = false`, `prose = false` or `bullets = false` in the
    `readme` field of its `qa_config.jl`. [`test_docs_layout`](@ref) for the
    documentation skeleton remains opt-in. [`test_docs_pages_in_sync`](@ref)
    checks the managed `docs/pages.jl` is current with `docs/docs_config.jl`
    and runs by default.
  - An AD-gradient harness ([`check_broken`](@ref),
    [`test_working_backend`](@ref), [`test_partial_backend`](@ref)) checks a
    package's reverse/forward AD backends against a ForwardDiff reference. It
    works on any registry satisfying the [`ADRegistry`](@ref) contract, and
    [`ad_backend_support_table`](@ref) renders that registry's broken/skip
    declarations as a support table for a package that wants one in its own
    docs. [`run_selected`](@ref) runs a named subset of scenarios against a
    named subset of backends for fast diagnosis, and backs the scaffolded
    `test/ad/run_selected.jl` driver.

A [`scaffold`](@ref) helper writes the shipped standard configuration and test
infrastructure into a package — root dev config, CI caller workflows +
dependabot, and the QA/AD/benchmark test-infra drivers that call these
helpers — so a package adopts the whole kit at once. [`scaffold_generate`](@ref) does the
same for a brand-new package, laying down its `Project.toml` and source module
first. [`update`](@ref) re-applies the managed standard files (the scheduled
template-sync entry point), leaving package-owned tests, AD scenarios, and QA
config values untouched.

[`compat_audit`](@ref) reports dependencies that resolve below their declared
compat in a workspace's shared manifest, and floors a workspace member raises
above the root's.

[`setup_checklist`](@ref) prints the handful of manual, dashboard-only setup
steps `scaffold`/`scaffold_generate` cannot do for us (Codecov, GitHub Pages,
the `DOCUMENTER_KEY` deploy key, branch protection, the first registry
registration), plus a ready-to-paste tracking issue body.

The AD harness + AD CI are opt-in: `scaffold`/`scaffold_generate`/`update` take an
`ad::Bool` keyword (default `true`). A numerical package keeps `ad = true`; a
tooling/non-numerical package passes `ad = false` to scaffold none of the AD
infrastructure. The kit manages its own repo with `ad = false`.

A `Benchmarks` submodule supplies the
generic benchmark-reporting harness: turning BenchmarkTools results into a
legible Markdown PR comment. A package keeps its own
benchmark definitions and calls into this module to run and report them.

A `DocsBuild` submodule supplies the
generic documentation-build machinery: [`build_docs`](@ref) runs the standard
Documenter + DocumenterVitepress build (README→index, release notes, benchmark
page, API split, Literate tutorials) for a package module, so the managed
`docs/make.jl` is a thin caller.

Package-specific fixtures (the actual distributions, models, or interface
checklists a package wants to exercise) stay in that package. This module only
supplies the reusable scaffolding.

## `ADRegistry`



    ADRegistry

The contract a package's AD-fixture module must satisfy to drive the harness.

A registry `reg` is any object (commonly a package's `ADFixtures` module)
responding to:

  - `scenarios(reg; with_reference = true, kwargs...)` returning a vector of
    scenarios. Each scenario `s` exposes `s.name::String`, `s.f`, `s.x`,
    `s.contexts` (a tuple, possibly empty), and `s.res1` (the ForwardDiff
    reference gradient, or `nothing`). This matches a
    `DifferentiationInterfaceTest` scenario. Extra keyword arguments (e.g. a
    package's own scenario-group selector) are forwarded from the runners'
    `scenario_kwargs`.

    `scenarios` returns each function as a benchmark should time it: the bare
    function of the parameter vector, with no wrapper. A wrapper (for example a
    closure that adds a transform or a log-density shell) is returned only on
    request, through a keyword the package's own `scenarios` defines and the
    caller passes as `scenario_kwargs`.

    A package's checks prepare a backend at the scenario's `prep_args` (a DIT
    scenario defaults them to `zero(s.x)` and zeroed contexts) and then
    evaluate at `s.x`, so a backend may do its preparation (tracing a tape, compiling a rule) at
    that point. A scenario function must therefore be defined at the zero
    vector as well as at `s.x`. [`run_selected`](@ref) prepares at the same
    point as the package's own checks, so the two agree on which scenarios are
    valid.
  - `backends(reg)` returning a vector of named-tuples `(; name, backend)`,
    where `backend` is an `ADTypes` backend.

The remaining bookkeeping accessors are optional: a registry that owns no broken
or skipped scenarios may omit them, and the harness treats the missing accessor
as "none". Define them only when a package actually has such scenarios.

  - `broken_scenario_names(reg)` (optional) returning the scenarios broken on
    every backend, as a `Dict` from scenario name to the reason it is broken.
    Default: empty.
  - `backend_broken_scenarios(reg)` (optional) returning a `Dict` from backend
    name to a `Dict` of scenario name to reason, for scenarios broken on that
    backend. Default: empty.
  - `backend_skip_scenarios(reg)` (optional) returning the same shape for
    scenarios too unstable to run at all. Default: empty.
  - `reference_skip_scenarios(reg)` (optional) returning a `Dict` from scenario
    name to the reason its ForwardDiff reference is not cross-checked against
    finite differences, for a non-smooth scenario. It is an open failure and is
    reported with the others. Default: empty.
  - `reference_function_overrides(reg)` (optional) returning a `Dict` from
    scenario name to a function with the same signature as the scenario's own
    `f`, which the finite-difference reference differentiates instead. It is for
    a scenario that deliberately holds part of the computation out of
    differentiation, so that `f` itself is not what the gradient is of. Say why
    in a comment beside the entry. Default: none.

  - `zero_gradient_scenarios(reg)` (optional) returning the names of the
    scenarios whose gradient is meant to be zero, as a `Dict` from name to
    reason. The compiled ReverseDiff replay fails any other scenario whose
    gradient is zero at every point it evaluates.

  - `replay_points(reg)` (optional) returning a `Dict` from scenario name to
    a vector of points at which a compiled ReverseDiff tape is replayed, such
    as one on each side of a switch in the function. Default: the scenario's
    `x` scaled and shifted, together and one element at a time. Points where
    the function has no finite value are dropped, and a scenario with none
    left fails, as does one with a finite value and no finite gradient.
    Values must match ForwardDiff to a relative
    `1e-6` and gradients to `1e-4`.

A broken or skipped entry is an open failure, and it carries its cause. A plain
collection of names is still read, but an entry with no reason fails
[`test_ad_broken_reasons`](@ref), which [`test_working_backend`](@ref) runs, so
a gap is never recorded without saying why. A declared-broken scenario that
passes also fails, so a fixed gap cannot stay on the list.
  - `gradient_tolerance(reg)` (optional) returning the `(; rtol, atol)` a
    gradient must meet against its reference, either one for every backend
    or a `Dict` from backend name to one. A missing backend or field takes
    `DEFAULT_GRADIENT_RTOL` and `DEFAULT_GRADIENT_ATOL`.
    Loosen it only for a backend that needs it, with a comment saying why.

A package may implement these as plain functions taking the registry, or (the
common case) expose them as zero-argument functions on a module and pass the
module as `reg`; the harness calls `reg.f(...)` either way via property access.

This is a documentation-only marker; the harness duck-types on the methods
above.



---
## Fields

## `BANNED_README_WORDS`

    BANNED_README_WORDS

Words and phrases the EpiAware writing standard keeps out of prose, used as the
default `banned` list by [`test_readme_prose`](@ref).

Each entry is matched case-insensitively at a word boundary by stem, with any
suffix allowed, so listing `leverage` also catches `leverages` and `leveraging`,
and `practitioner` catches `practitioners`. A few entries carry a hand-written
stem instead, where the general one either overreaches (`novel` must not match
`novelist`) or falls short (`synergy` has to reach `synergies` and
`synergistic`, `current approaches` the singular `current approach`).

`describe what this extension adds` is the placeholder that older kit versions
seeded into each extension page, so a page that still has it fails the docs
prose check.

`framework` and `harness` are the two context-sensitive entries: both are
legitimate when they name a specific thing (a test harness, a named framework)
and padding when they stand in for one. A package that uses either as a domain
term drops it from its own `banned` list rather than dropping the check.

## `CompatAudit`



The result of [`compat_audit`](@ref).

It prints as a readable report. `isempty` on it is `true` when the audit found
nothing to report.

# Fields

  - `package`: the package name from the root `Project.toml`.
  - `manifest`: the shared manifest the audit read, relative to the root.
  - `held_back`: dependencies resolved below their declared compat, as
    [`HeldBackDependency`](@ref) values.
  - `raised_floors`: floors raised by workspace members, as
    [`RaisedFloor`](@ref) values.



---
## Fields

## `DEFAULT_GRADIENT_ATOL`

    DEFAULT_GRADIENT_ATOL

Default absolute tolerance for an AD gradient against its reference.

## `DEFAULT_GRADIENT_RTOL`

    DEFAULT_GRADIENT_RTOL

Default relative tolerance for an AD gradient against its ForwardDiff
reference. Correct backends agree to around `1e-14`, so this leaves a wide
margin while still catching a wrong coordinate.

## `HeldBackDependency`



A dependency that resolves below the highest registered version its declared
compat permits.

Built by [`compat_audit`](@ref).

# Fields

  - `name`: the dependency's name.
  - `project`: the `Project.toml` whose compat entry was audited, relative to
    the root.
  - `compat`: the declared compat entry, as written.
  - `resolved`: the version resolved in the shared manifest.
  - `permitted`: the highest registered version the declared compat permits.
  - `held_by`: what the audit found holding the dependency back, empty if it
    found nothing.



---
## Fields

## `MANAGED_README_SECTIONS`

    MANAGED_README_SECTIONS

The standard sections the kit manages, in the order `update` renders
them between the `standard-sections` markers (see [`scaffold`](@ref)).

The managed block is *appended* to a README that carries none of these sections
yet, so a package-owned section (commonly `## License`) can end up above,
between, or below the sections the kit writes. Only the order *within* the block
is the kit's to guarantee, and that is what [`test_readme_sections`](@ref)
checks when the markers are present.

## `RaisedFloor`



A dependency whose floor in a workspace member is above the root's floor, so
the shared resolve never tests the root's floor.

Built by [`compat_audit`](@ref).

# Fields

  - `name`: the dependency's name.
  - `member`: the workspace member, as listed in the root `[workspace]` table.
  - `member_compat`: the member's compat entry, as written.
  - `member_floor`: the lowest version the member's compat admits.
  - `root_compat`: the root's compat entry, as written.
  - `root_floor`: the lowest version the root's compat admits.



---
## Fields

## `STALE_README_HEADINGS`

    STALE_README_HEADINGS

Retired README headings, each paired with the heading that replaced it, reported
as drift by [`test_readme_sections`](@ref).

A renamed section would otherwise be caught only as a missing section, which
says what is absent but not what to rename. Each entry is a
`Regex => replacement` pair; the regex is matched against every `##`-level (and
deeper) heading text, so a heading that carries the package name still matches.

The one entry today is the old `What packages work well with X?`, replaced
by `## Related packages`.

## `STANDARD_README_SECTIONS`

    STANDARD_README_SECTIONS

The standard EpiAware README section structure, in order, used as the default
`required` set by [`test_readme_sections`](@ref).

The order mirrors the sections the kit itself renders into a managed README —
Contributing, then the citation section (`## How to cite`), then Code of
conduct — so a freshly scaffolded package passes the `order = true` check out of
the box. The Contributing group therefore precedes the citing/license group by
design; a README that hand-places a `## License` or `## Supporting and citing`
section *above* Contributing must move it below to conform, rather than this
order being flipped (flipping it would fail every fresh scaffold, whose managed
block renders Contributing first).

Each entry is a tuple of accepted `##`-heading texts (case-insensitive,
substring match), and the check passes if any variant is present; the H1 title
and the badge block (between the markers, refreshed by `update`) precede these
and are checked separately. A package may title the equivalent section
differently (e.g. "Getting started" vs "Usage"), so a tuple lists the accepted
alternatives. Extend or relax it per package via the `required` keyword of
[`test_readme_sections`](@ref).

## `ad_backend_support_table`



    ad_backend_support_table(reg; scenario_kwargs = (;)) -> String

Render a Markdown table summarising, per registry backend, how many of the
registry's scenarios it supports and which are declared broken or skipped.

One row per `backends(reg)` entry, with the scenario coverage count
(`supported/total`) and the sorted names from the optional bookkeeping
accessors (`broken_scenario_names`, `backend_broken_scenarios`,
`backend_skip_scenarios`; a missing accessor means none — see
[`ADRegistry`](@ref)). Call it from a package's own docs page to publish the
table: reading the registry at docs-build time keeps the broken-scenario
declarations in one place, so the published table cannot drift from what the
gradient tests mark broken. No managed page calls it — the kit reports
per-backend coverage in the README badge row instead.

`scenario_kwargs` is forwarded to the registry's `scenarios` call, as in
[`test_working_backend`](@ref).

## `ad_benchmark_note`

    ad_benchmark_note(r::ADBenchmarkResults) -> String

Markdown prose describing what `r` is missing, or `""` when it is complete.

The page renders this above its tables so a gap is stated rather than showing
as a silently short table. Two things get their own sentence: no gradient
measurements at all, and backends the published run carried no numbers for.

Plain paragraphs rather than an admonition, because the page emits this through
Literate as captured `text/markdown` output.

## `ad_excluded_scenarios`



    ad_excluded_scenarios(reg, name)

The scenario names backend `name` does not run: those declared broken on every
backend, broken on `name`, or skipped on it. The managed AD-comparison page uses
it to leave those out of the backend's benchmark rows.

## `ad_open_failures`



    ad_open_failures(reg, name = nothing)

The open failures a registry declares: one `(; backend, scenario, kind, reason)`
per broken or skipped entry, for backend `name` or, when it is `nothing`, for
every backend. `kind` is `:broken`, `:skip`, or `:reference_skip` (a scenario
whose ForwardDiff reference is not cross-checked, listed under the ForwardDiff
backend), and `reason` is the stated cause (`""` when none is given). A scenario
broken on every backend appears once per backend.

## `ad_shard_filter`



    ad_shard_filter(dir, wanted = _ -> true; env = ENV)

A TestItemRunner `filter` predicate that keeps this shard's part of the AD test
items under `dir`. The managed `test/ad/runtests.jl` calls it.

With `AD_SHARD=k/n` set (the reusable `ad.yml` sets it when a backend has
`ad_shards`), the items `wanted` matches are sorted by file then name and dealt
in turn, so shard `k` runs every nth item and the `n` parts are disjoint and
together complete. An item that splits its own work by `AD_SHARD` is not dealt.
That is one whose body calls [`test_working_backend`](@ref),
[`run_selected`](@ref) or a function named `ad_shard`, or names `AD_SHARD`,
directly or through a function defined in a file under `dir`. It runs on every
shard and takes only its own share there, as the harness does for the registry
scenarios. That keeps one level of splitting per item,
and spreads a long registry item over every shard rather than putting it on
one. An item the kit cannot read from the files is kept on every shard, so no
item is dropped.

Unset or `1/1` keeps every item, as before sharding.

The predicate takes TestItemRunner's `(; filename, name, tags)` item.

## `build_docs`

    build_docs(mod; repo, authors, pages, deploy_url=nothing,
               skip_notebooks=false, tutorials_subdir, light_tutorials=[],
               heavy_tutorials=[], tutorial_stubs=[], force_stub_tutorials=[],
               tutorial_environments=[], heavy_tutorial_workers=1,
               heavy_benchmarks=[], benchmark_stubs=[],
               ad_benchmark_results=nothing, ad_benchmark_tier=nothing,
               linkcheck_ignore=[], index_rewrites=[], readme_execute=true,
               index_strip_sections=[], benchmark_page=true,
               history_suites=[], history_commits=5,
               history_regression_threshold=1.1, extra_modules=[],
               extra_remotes=Dict(), build_vitepress=true, deploy=true,
               llms_txt=true)

Run the standard EpiAware documentation build for package module `mod`. All
paths derive from `pkgdir(mod)`, so the managed `docs/make.jl` only forwards
the package-owned config. Generates the home page, release notes, benchmark
page and API pages, processes the Literate tutorials, then renders with
`DocumenterVitepress` and (when `deploy`) deploys. The release-notes page is
fetched from `repo`'s GitHub releases at build time and degrades to a link
when they cannot be read (see `build_release_notes`).

Tutorials may sit in sub-folders of `tutorials_subdir`. Every
tutorial list names a tutorial by its path relative to that folder (e.g.
`"transmission/renewal.jl"`, and `"transmission/renewal.md"` in
`tutorial_stubs`), and each page renders next to its source. A source under
`tutorials_subdir` that no list registers is warned about.

Under `skip_notebooks` the light tutorials still render in-process and only
the heavy ones fall back to `tutorial_stubs` headings. Independent of that,
any `heavy_tutorials` entry named in `force_stub_tutorials` never executes:
for one with a problem of its own (e.g. a model that does not terminate), so
it need not block its siblings.

`tutorial_environments` is a list of `"dir/file.jl" => "environment/dir"` pairs
naming heavy tutorials that resolve against their own environment rather than
the shared `docs/` one, for a dependency that cannot co-resolve with the rest
of the docs environment. The directory is relative to `docs/` unless
absolute, is package-owned (the kit never writes it, as it never writes
`docs/Project.toml`), and must declare Literate alongside the tutorial's own
dependencies. It is instantiated before the tutorial runs; a missing,
Literate-less or unresolvable environment fails the build rather than
quietly stubbing the page. Every tutorial not named here is built against
`docs/` exactly as before.

`heavy_tutorial_workers` runs that many heavy tutorials concurrently, each
still in its own subprocess. It defaults to `1`, one after another as
before: memory rather than cores is what bounds a sampling tutorial, so
raising it is a judgement about one package's own tutorials. The thread
budget is divided rather than multiplied — each worker is launched with
`JULIA_NUM_THREADS ÷ workers` threads (at least one), so the total stays what
a serial build already asked for. Under it, each tutorial's output is
captured and printed as one block when it finishes rather than interleaved,
and every failure is reported by name at the end rather than the first
masking the rest.

`heavy_benchmarks`/`benchmark_stubs` drive the
same pipeline again over `src/benchmarks/`, so a benchmark report renders
under its own top-level "Benchmarks" nav group rather than under Tutorials.

`ad_benchmark_results` names where the scaffolded AD-comparison page's gradient
numbers are, so it renders what the package's benchmark run already measured
rather than measuring every (backend, scenario) pair again during the build. It
is a results file or a directory of them; a relative path resolves against
`docs/`, and the `AD_BENCHMARK_RESULTS` environment variable overrides it so CI
can name a checkout without the package editing its config. See
`ad_benchmark_results_path` and `load_ad_benchmarks`.

It defaults to `nothing`, which falls back to the results the package's
benchmark run deploys to its `benchmarks` branch (see
`published_ad_benchmark_results`), and leaves the page measuring live
only where that branch carries no gradient numbers. `ad_benchmark_tier` names
the benchmark tier read from that branch, such as an extra tier the history
workflow times on its schedule. It defaults to the tier every push times.

`deploy=false`, or the environment variable `DOCS_SKIP_DEPLOY=true`, builds
without deploying; [`deploy_built_docs`](@ref) then deploys the built
`docs/build` separately.
`deploy=false` builds without deploying and `build_vitepress=false` runs
Documenter without the final npm pass; both are used by tests and fast local
builds. On the benchmark page, `history_suites` (when non-empty) restricts the
summary and detail to the named headline suites, `history_commits` caps both
to that many most-recent revisions, and `history_regression_threshold` sets
the regression-flag cutoff (see `_embed_benchmark_history`).

Each extension's trigger packages (the `[extensions]` weakdeps) that the
docs environment can load are loaded before the build, and the extension
modules join Documenter's `modules`, so `@docs`/`@autodocs` blocks over them
render. Add a trigger to `docs/Project.toml` to document its
extension. One the environment lacks is skipped with a warning.

The owning modules of `mod`'s re-exported docstrings are auto-discovered (see
`api_owning_modules`) and folded into Documenter's `modules` so those `@docs`
blocks resolve; `extra_modules` adds any owner auto-discovery cannot
reach. Documenter drives its missing-docstring completeness check off the same
list, with no way to scope one without the other, so widening the resolution
set disables the check — a package is never held responsible for a
dependency's docstring hygiene, and `mod`'s own completeness is guaranteed by
`build_api_pages` rendering every docstring it owns.

Each owning module also needs a source remote, which Documenter cannot derive
for a dependency installed from a git URL. `api_remotes`
derives one from the recorded git source URL; `extra_remotes` supplies the
rest, e.g. `Dict(SomeDep => "EpiAware/SomeDep.jl")`.

When `llms_txt=true` (the default), `build_llms_txt` writes a
progressive-disclosure `llms.txt` index and cleaned per-page `.md` files into
each built output directory (each versioned base in `docs/build/bases.txt`, or
`docs/build/` when `build_vitepress=false`) without modifying `docs/src/`.

## `check_broken`



    check_broken(scenarios_list, backend; rtol = 1e-6, atol = 1e-6,
        strict = false, label = "", reg = nothing)

Run each scenario as the correctness tests do and record whether it matches
its reference.
The gradient is prepared at `prep_args` (by default `zero(x)`) and taken at
`x`.
With the registry as `reg`, a compiled ReverseDiff tape must also pass the
replay check away from `x`.

A scenario passes (`@test true`) when the gradient is a finite vector matching
`scen.res1` within tolerance, and is marked `@test_broken` otherwise. This lets
a partial backend record the coverage it does have without an all-or-nothing
result. With `strict = true` the list is a set of declared failures, so a
scenario that passes is a failure: the declaration is stale and should be
removed. The failure names the scenario and `label` (the backend). `strict` is
what [`test_working_backend`](@ref) uses for its broken entries.
`DifferentiationInterface` must be loaded by the caller.

## `compat_audit`



    compat_audit(project_root = "."; registry)

Audit a package's declared compat against its shared workspace manifest.

It reports two things Dependabot and the downgrade-compat job cannot see.

  - **Held-back dependencies.** A dependency whose version in the shared
    manifest is below the highest registered version its declared compat
    permits. For each, the audit names what it found holding it back: a
    workspace member whose own compat excludes that version, a package in the
    manifest whose registered compat excludes it, a dependency of that version
    the manifest resolves outside its compat, or the manifest's Julia version.
  - **Raised floors.** A dependency whose floor in a workspace member's
    `Project.toml` is above the root's floor. The shared resolve takes the
    tightest floor, so the root's declared floor is never tested.

Each compat entry is audited once, from the root `Project.toml` first and
then from each project listed in its `[workspace]` table. Dependencies the
registry does not know, such as most standard libraries, are skipped.

`registry` defaults to the registries already installed in the depot. They
are read as they are, so run `Pkg.Registry.update()` first for an up-to-date
answer. Any object with `versions(name, uuid)` and
`compat(name, uuid, version)` functions can stand in for testing.

The manifest must exist, so instantiate the project first.

Returns a `CompatAudit`. It prints as a readable report, and
`isempty` on it is `true` when there is nothing to report.

# Example

```julia
using EpiAwarePackageTools
compat_audit(".")
```

## `deploy_built_docs`

    deploy_built_docs(repo = ENV["GITHUB_REPOSITORY"]; root = nothing)

Run `deploydocs` on an existing `docs/build`, with the arguments `build_docs`
itself uses (`target = "build"`, `branch = "gh-pages"`, `devbranch = "main"`,
`push_preview = true`). `build_docs` calls this function, so the two cannot
drift.

Together with the `DOCS_SKIP_DEPLOY=true` environment variable, which makes
`build_docs` build without deploying, this splits a docs run into a build job
and a deploy job. Run it from the same working directory `docs/make.jl`
runs in, or pass `root` (the directory containing `build/`) explicitly.
`root` defaults to `docs/` under the working directory when `docs/build`
exists there (the usual run from the repository root), else the working
directory itself (a run from inside `docs/`).
`repo` is `"owner/Package.jl"` and defaults to `GITHUB_REPOSITORY`.

## `dynamicppl_model_filter`



    dynamicppl_model_filter(report) -> Bool

A `report_filter` for [`test_jet`](@ref) that drops reports arising inside a
DynamicPPL `@model`-generated method (matched on the model-evaluator signature
`(::Model, ::AbstractVarInfo, ...)`), and keeps every other report.

Use this for a Turing/DynamicPPL package whose public surface is `@model`
functions: `test_jet(MyPkg; report_filter = dynamicppl_model_filter)`. Without
it, JET reports a false `UndefVarErrorReport` for every `~`-assigned variable
(and `MethodErrorReport`s through the `:=` tracker), none of which is a real
defect.

## `load_ad_benchmarks`

    load_ad_benchmarks(source, expected_backends; group = "AD gradients",
                       scenarios = nothing) -> ADBenchmarkResults

Read the AD gradient measurements published by the package's benchmark run.

`source` is a benchmark results JSON file, or a directory holding one or more
of them, in which case a `latest.json` wins and otherwise the most recently
written file does. `group` is the benchmark group the gradient benchmarks live
under, the same convention
`EpiAwarePackageTools.Benchmarks.compare_comment` folds into its AD
matrix, so one suite definition feeds both the pull request comment and this
page.

`expected_backends` is the registry's backend labels, in the order the page
wants them. It fixes the row order and is what "missing" is measured against,
so a benchmark's last key segment must be the registry label exactly.

`scenarios`, when given, is the scenario names to keep, such as a package's
registry scenarios. Measurements of any other scenario are dropped before the
backends are counted, so a backend measured only outside them is missing.

Each row's time is the minimum of the benchmark's samples, the estimator
`DifferentiationInterfaceTest.benchmark_differentiation` reports, so a page
rendering these numbers states the same statistic as one measuring its own.

Nothing here is fatal. A missing file, one that is not valid JSON, and a suite
with no gradient group all produce an `ADBenchmarkResults` describing what was
found; the page renders that and reports the gap in prose. Measurements for a
backend outside `expected_backends` are kept and listed after the expected
ones.

## `on_surface_ambiguities`



    on_surface_ambiguities(mod, extname; prefixes = (string(nameof(mod)),))

The ambiguous method pairs over `(mod, ext)` that `mod` or its extension owns:
both methods live in a module whose name starts with one of `prefixes`. This
drops pairs owned by an unrelated third party (e.g. a `::Num` overload from a
Symbolics integration that collides with every concrete `f(::Dist, ::Real)`),
keeping only ambiguities the package or its extension actually introduces.

`prefixes` defaults to the package name (which also covers its extensions, since
extension modules are named `<Package>...Ext`); pass extra prefixes for trigger
packages whose methods participate in a legitimate pair (e.g.
`("MyPkg", "Distributions")`).

## `raw_ambiguity_count`



    raw_ambiguity_count(mod, extname)

Total (unfiltered) method-ambiguity count over `(mod, ext)`, where `ext` is the
loaded extension named `extname`. Useful as a sanity check that third-party
phantom ambiguities are present before [`test_ext_ambiguities`](@ref) filters
them out (so the on-surface filter is doing real work, not trivially empty).

## `report_ad_open_failures`



    report_ad_open_failures(reg, name; io = stderr)

Print backend `name`'s open failures, one line each with its cause, and append
them to the GitHub Actions job summary when `GITHUB_STEP_SUMMARY` is set, so a
gap is visible in the CI output rather than only as a broken-test count.
Does nothing when the backend has none. Returns the number of open failures.

## `run_selected`



    run_selected(reg; backends = String[], scenarios = String[],
        rtol = nothing, atol = nothing, scenario_kwargs = (;), verbose = true)

Run a named subset of scenarios against a named subset of backends, for
fast diagnosis of a single scenario/backend combination outside the full
per-backend suite.

`backends` and `scenarios` are repeatable, case-insensitive substring
filters against `backends(reg)`/`scenarios(reg)` names; an empty filter
(the default) selects everything. Errors when a filter matches nothing, so
a typo'd name fails loudly rather than silently running zero cases.

For each selected `(scenario, backend)` pair already declared in
`backend_skip_scenarios(reg)` for that backend, records `:skipped` without
attempting the call — those skips exist for combinations that can crash
the process rather than merely throw, so a diagnostic tool must not
attempt them either. Otherwise prepares the backend with
`DifferentiationInterface.prepare_gradient` at the scenario's `prep_args`
(`x` and `contexts`, which a DIT scenario defaults to `zero(x)` and zeroed
contexts; `zero(scen.x)` when it has none) and calls
`DifferentiationInterface.gradient` on `scen.f`, the preparation, the backend,
`scen.x`, and `scen.contexts...` inside a `try`/`catch`, so a scenario whose
function is undefined at the zero vector fails here as it does in the package's
own checks (see [`ADRegistry`](@ref)). The result is classified
result `:pass` when the gradient is a finite vector matching `scen.res1`
within tolerance, `:mismatch` when it is not or when the gradient changed the
point or a constant context, and `:error` on an exception.
A pair that is not skipped is a `:mismatch` if its scenario holds a boxed
variable, with the result of the gradient kept in `detail`.

Returns a `Vector{<:NamedTuple}` of `(scenario, backend, status, detail)`
so a caller can assert on results directly; the padded PASS/MISMATCH/
ERROR/SKIPPED table is only printed when `verbose = true`.

`scenario_kwargs` is forwarded to the registry's `scenarios` call, as in
[`test_working_backend`](@ref). `DifferentiationInterface` must be loaded
by the caller.

With `AD_SHARD=k/n` set (the reusable `ad.yml` does this when a backend is
sharded) only the kth of n disjoint parts of the selected pairs runs, split by
position in scenario-major order; unset or `1/1` runs everything.
[`test_working_backend`](@ref) shards its scenarios the same way.

## `scaffold`



    scaffold(target_dir; force = false, ad = true, benchmarks = nothing,
        authorship_labels = nothing, freshen_reusable_refs = false, kwargs...)

Adopt the standard EpiAware package tooling in `target_dir` (a package root).

Writes the shipped standard configuration and test infrastructure so a package
adopts the whole kit in one call. Two kinds of file are written:

  - managed standard infra — always written (overwriting any existing copy):
    root dev config (`Taskfile.yml`, `.pre-commit-config.yaml`,
    `.gitattributes`, `.secrets.baseline`, `codecov.yml`), CI
    caller workflows + `.github/dependabot.yml` (which invoke the org reusables,
    including the opt-in per-backend `ad.yaml` matrix), and the test-infra
    drivers and
    isolated-env manifests (`test/package/quality.jl`, `test/jet/runtests.jl` +
    `test/jet/Project.toml`, `test/formatter/runtests.jl` +
    `test/formatter/Project.toml`, `test/ad/setup.jl`, `test/ad/runtests.jl`,
    `benchmark/run.jl`, `benchmark/compare.jl`).
  - package-owned skeletons — written only when absent, never overwritten:
    `test/runtests.jl`, `test/Project.toml` (the test env), `test/package/
    qa_config.jl` (the QA config values the managed testset reads), `LICENSE`
    (the `license`-selected licence text — see below),
    `docs/src/assets/logo.svg` (a placeholder logo —
    see the `logo` return value below), `test/ad/scenarios.jl` +
    `test/ad/Project.toml`, an `ADFixtures` registry skeleton implementing the
    `ADRegistry` contract (`test/ADFixtures/Project.toml` +
    `src/ADFixtures.jl`), `benchmark/benchmarks.jl` (the `SUITE`), and
    `CITATION.cff` (the citation metadata the managed "How to cite" README
    section points at — see the `citation` return value below). These
    are where a package's own unit tests, AD scenarios, registry, citation, and
    config values live.

Placeholders (`{{PACKAGE}}`, `{{AUTHORS}}`, `{{HOLDER}}`, `{{ORG}}`, `{{REPO}}`,
`{{REVIEWER}}`, `{{YEAR}}`) are filled by [`scaffold_inputs`](@ref): each
defaults from the target `Project.toml` or a sensible org default and is
overridable by keyword (e.g. `scaffold(dir; org = "MyOrg")`). No person, org, or
repo name is hardcoded in any template.

`LICENSE` is package-owned and write-once: the `license` keyword (one of
`
MIT, Apache-2.0, GPL-2.0-or-later
`, default `
"MIT"
`)
selects the bundled licence text, written with `{{YEAR}}`/`{{HOLDER}}` filled
only when the repo carries no licence file yet under any of its conventional
names (`LICENSE`, `LICENCE`, `COPYING`, with or without a `.md`/`.txt`
suffix). [`update`](@ref) never rewrites it, so a package that deliberately
changes its licence is not reverted on a sync.

The managed `.github/workflows/Register.yml` triggers General Registry
registration from a `/register` comment or a `workflow_dispatch` run, gated on
the actor having write access. See [`setup_checklist`](@ref) for the rest of
the one-off manual setup a fresh repo needs.

`ad` controls whether the AD CI caller and AD test infrastructure are
scaffolded, so a numerical package opts in and a tooling package opts out. It
defaults to `true`. When `ad = true` one managed docs page is written, the
AD-comparison report under `docs/src/benchmarks/`, which benchmarks what each
backend costs and carries the choosing/debugging narrative. Its body stays
kit-current across syncs, while the scenarios, backends and broken/skip
declarations it reports are read at docs-build time from the package-owned
`test/ADFixtures` registry, and its registration plus docs-env deps are seeded
into the package-owned docs seeds.
When `ad = false` none of the AD infra is written, and the files whose content
depends on AD (`Taskfile.yml`, `codecov.yml`, `test/Project.toml`, the docs
seeds) are emitted in their no-AD variants. Pass the same `ad` value to
[`update`](@ref).

`benchmarks` controls the opt-in benchmark suite: the benchmark CI callers,
the `benchmark/` suite + compare script, and the docs performance-over-time
page (`docs/src/benchmarks/over-time.md`) with its nav entry and the two
package-owned prose hooks. It defaults to `nothing`, which detects the
target's current state from the benchmark workflows so re-scaffolding
preserves an opt-in; a fresh package has none, so the default is opt-out.
[`update`](@ref) detects and preserves the state.

`downgrade_compat` controls the opt-in `downgrade-compat` CI job in
`test.yaml`, which resolves the oldest compatible dep versions. A package
pinned to a Julia floor, or one depending on an unregistered
`[sources]`-pinned package the downgrade resolver cannot see, can never pass
it. It defaults to `nothing`, detecting the state from the committed
`test.yaml` so a resync preserves the choice; a fresh package keeps the job.
The `julia_versions` inputs are separately preserved as a package-owned
`with:` override (see `_preserve_caller_with_inputs`).

`unregistered_sources` declares that the package pins a dependency of its own
by git `[sources]` — an ecosystem sibling awaiting registration. It defaults to
`nothing`, detecting the state from the committed environments (any `[sources]`
entry with a `url`, other than one on the kit itself), so a resync preserves an
adopter's position rather than resetting it. On, the `downgrade-compat` job is
not written: the minimum-version resolve ignores `[sources]`, so it cannot
resolve a dependency only available at a pinned commit.

`authorship_labels` controls the issue forms
(`.github/ISSUE_TEMPLATE/`), the pull request template and the managed
`authorship-labels.yaml` workflow, which labels each issue and pull request
`bot`, `ai-supported` or `human`. The forms and template are package-owned
seeds, written only into a repo with no templates of its own; the workflow is
managed. It defaults to `nothing`, which reads the choice recorded in the
managed `template-sync.yaml` and treats a repo with no record as on. Pass
`false` to turn it off: the workflow is removed, and so is any seed still
identical to what the kit wrote.

The README body is package-owned, but the standard badge set is managed: a block
between `
<!-- badges:start -->
` / `
<!-- badges:end -->
` markers carries the docs/CI/coverage/
quality/license badges (plus per-backend AD CI + coverage badges when
`ad = true`), parameterised from `{{REPO}}`/`{{PACKAGE}}` (no owner/repo
hardcoded). The block is injected after the README's `# ` title when the markers
are absent and refreshed in place when present; nothing outside the markers is
touched. A missing README is created with a title and the block.

`.gitignore` follows the same managed-block pattern: the standard ignore rules
live between `
# managed:start
` / `
# managed:end
` markers and are
(re)rendered on every scaffold/update, but anything after the end marker is a
package-owned tail that is never touched — add your own ignore rules there. A
pre-existing `.gitignore` with no markers (e.g. one written by a kit version
before this behaviour existed) is treated the same way a legacy README is:
the managed block is inserted at the top and the whole existing file is kept
below as the tail, so nothing a package added is ever silently dropped.

`.git-blame-ignore-revs` follows the same managed-block pattern between
`
# managed:start
` / `
# managed:end
`, but only the
explanatory header is managed: the SHA list below the closing marker is
package-owned, one entry per repo's own formatting-only reformat commit
(e.g. the Runic migration's `style:` commit), so it is never rendered or
touched by `scaffold`/`update`.

`AGENTS.md` works the same way. The managed block between `
<!-- epiaware-standards:start MANAGED by EpiAwarePackageTools.scaffold -->
`
and `
<!-- epiaware-standards:end -->
` points at the human-facing docs rather than restating
them, and `CLAUDE.md` points at `AGENTS.md`. Both files reach an agent's
context in full on every session, so the block spends one word on saying it is
managed and leaves the rest to the infrastructure docs page. Package-specific
notes go after the end marker and survive every sync.

`docs_subdomain` selects how the docs site is hosted. The default (`nothing`)
is a project-pages deploy: `deploy_url = nothing`, so DocumenterVitepress
derives the base from the repo name and the site renders at
`epiaware.org/<Repo>.jl/` with no DNS to wire. Pass `docs_subdomain = true` for
the conventional `<pkg>.epiaware.org`, or a host string for a bespoke domain,
which also needs a DNS record and the repo's Pages custom domain set; until
both exist the site will not resolve. With no explicit choice the hosting is
recovered from the repo's existing `deploy_url`, so [`update`](@ref) preserves
a subdomain-hosted package and self-heals a drifted one. Only a
never-scaffolded target falls back to the default, and the kit itself dogfoods
the opt-in path.

The three managed README sections (Contributing, How to cite, Code of conduct)
follow the same managed-block pattern between `
<!-- standard-sections:start -->
` /
`
<!-- standard-sections:end -->
`: appended to a freshly seeded README and refreshed
in place thereafter. A marker-less README that already carries bespoke prose
for one of them is left untouched. `CITATION.cff` is package-owned and
write-once, seeded when absent by both `scaffold` and [`update`](@ref) and
never rewritten, so the real author list and DOI stand.

`docs/pages.jl` (the docs nav tree) is a MANAGED base, not a package-owned
skeleton: it is regenerated in full on every `scaffold`/`update`, owning
group labels, ordering and placement. The top level is the documentation
skeleton: Home, Tutorials, How-to guides, Explanation, Reference,
Benchmarks, `PACKAGE_SECTIONS`, Development and Release notes, with a group
that has no pages left out. A package names its pages in
`docs/docs_config.jl` (`TUTORIALS`, `HOW_TO_GUIDES`, `EXPLANATION`,
`REFERENCE`, `BENCHMARK_PAGES`, `PACKAGE_SECTIONS`,
`DEVELOPMENT_EXTEND_PAGE`) rather than editing the generated file.
A package still on the earlier layout keeps its pages at
their old paths under the new groups, and gets a warning listing the moves
and config edits that finish the job; nothing is moved for it. The one exception in the
whole kit: unlike every other managed file, this is never reset by
`force` either. A committed file is only ever regenerated when it already
carries `_MANAGED_PAGES_MARKER` in its header (what a kit-generated file
always has) or does not exist yet; otherwise — a bespoke, forked `pages.jl`
from before this redesign — it is preserved untouched and a warning names
which of its existing top-level nav groups the generated base would not
reproduce, with the `PACKAGE_SECTIONS` snippet to carry them across. See
[`update`](@ref) for the same rule on a resync.

The CI callers are seeded from `_REUSABLE_SEED_REF`, one commit of the shared
workflows when the seed was last refreshed. `freshen_reusable_refs = true` resolves them live instead, over the
GitHub API; see [`update`](@ref), which is where it earns its keep.

`force = true` overwrites the package-owned skeletons too, and lays every
managed file down fresh regardless of any `
EPIAWARE_MANAGED_OVERRIDE
` marker
(see [`update`](@ref)), so a new package always starts fully managed.
`docs/pages.jl` is the one file `force` does not reset — see above.
`target_dir` must exist. Use [`update`](@ref) to re-apply only the managed
files later.

Returns a `(created, updated, preserved, removed, readme, license, workspace,
gitignore, git_blame_ignore, logo, standard_sections, citation, org_branding,
extension_pages, pages, warnings, suppressed)` named tuple: destination paths newly
written, managed files overwritten, package-owned files left in place,
retired managed paths deleted (`RETIRED_PATHS`), then the action taken
by each of the region appliers
(`:created`/`:injected`/`:refreshed`/`:preserved`/`:skipped`, as each
docstring records), the seeded per-extension docs pages as a
`(created, preserved)` pair of path vectors, the `docs/pages.jl`
action (`:created`/`:refreshed`/`:unchanged`/`:preserved`, see above), the
non-fatal `warnings`, and the `suppressed` warnings as
`(warning, reason)` pairs (see [`update`](@ref) for the opt-out).

## `scaffold_generate`



    scaffold_generate(target_dir, package;
        authors = ["$package contributors"], uuid = <fresh>, ad = true,
        benchmarks = false, unregistered_sources = false, kwargs...)

Generate a fresh package at `target_dir` and adopt the standard tooling.

Creates the target directory if needed, writes a minimal package skeleton (a
`Project.toml` naming `package` with a fresh UUID, and a `src/<package>.jl`
module stub), then runs [`scaffold`](@ref) over it so the new package starts
fully managed. Unlike [`scaffold`](@ref), which adopts the tooling into an
existing package, this also lays down the package's own `Project.toml` and
source module, so it works from an empty or non-existent directory.

  - `package` — the package name (no `.jl` suffix).
  - `authors` — author entries (a `Vector{String}`); written to the new
    `Project.toml` and used for `{{AUTHORS}}`/`{{HOLDER}}` substitution. An
    empty list is an error.
  - `uuid` — the package UUID; a fresh `uuid4()` by default.
  - `ad` — forwarded to [`scaffold`](@ref): `true` (default) scaffolds the AD
    infra, `false` opts out. See [`scaffold`](@ref) for the full AD-opt-in
    behaviour.
  - `benchmarks` — forwarded to [`scaffold`](@ref): opt into the benchmark CI +
    suite + docs page. A fresh package has no benchmark workflows to detect, so
    this defaults to `false` (opt-out); pass `benchmarks = true` to enable.
  - `unregistered_sources` — forwarded to [`scaffold`](@ref). The new
    `Project.toml` is seeded with `julia = "
1.12
"` either way. A
    fresh package has no environments to detect a pin from, so this defaults to
    `false` rather than `nothing`.

Remaining keyword arguments (`org`, `repo`, `reviewer`, `year`, `license`, ...)
are forwarded to [`scaffold_inputs`](@ref); e.g. `license = "Apache-2.0"` writes
the Apache licence. Returns the `scaffold` manifest.

## `scaffold_inputs`



    scaffold_inputs(target_dir; package = nothing, authors = nothing,
        holder = nothing, org = 
"EpiAware"
, repo = nothing,
        reviewer = nothing, year = <current year>,
        license = nothing) -> NamedTuple

Resolve the placeholder substitution values for [`scaffold`](@ref) /
[`update`](@ref).

Every value defaults from the target `Project.toml` (or a sensible org default)
and is overridable by keyword, so no person, org, or repository name is baked
into a template:

  - `package` — the package name (`{{PACKAGE}}`); default the `Project.toml`
    `name`. The package UUID (`{{UUID}}`) is read from `Project.toml` `uuid`.
  - `authors` — `{{AUTHORS}}`; default the joined `Project.toml` `authors`.
  - `holder` — copyright holder (`{{HOLDER}}`); default `authors`.
  - `org` — GitHub org (`{{ORG}}`); default the one in the committed
    `template-sync.yaml`, else `
"EpiAware"
`. Names the
    package's own repo: badges, docs links and the repo slug. Docs are served
    from `epiaware.org/<Repo>.jl` for `
"EpiAware"
` and from
    `<org>.github.io/<Repo>.jl` otherwise. Pass the owning org for a package
    hosted elsewhere. The managed `template-sync.yaml` passes it to the scheduled
    [`update`](@ref) so it survives a resync. The reusable workflows the CI
    callers `uses:` are not among them: those always come from
    `
"EpiAware"
/.github`, like the Code of Conduct link.
  - `repo` — `owner/name` slug (`{{REPO}}`); default `"{org}/{package}.jl"`.
  - `reviewer` — the GitHub handle (`{{REVIEWER}}`) that drives every place a
    real reviewer/code-owner is needed: the `.github/CODEOWNERS` rule
    (`* @{{REVIEWER}}`), the Dependabot `reviewers` and the version-bump
    assignee. A username or `org/team` slug — GitHub
    cannot assign a bare org. When omitted (`nothing`), the handle persisted in
    CODEOWNERS is kept, and an EpiAware package with none gets
    `
seabbs
`.
    Any other package gets no owner (CODEOWNERS ships a commented placeholder,
    Dependabot gets no `reviewers`), so a bare org is never hardcoded. `""`
    omits the owner for an EpiAware package too.
  - `year` — copyright year (`{{YEAR}}`); default the current year.
  - `license` — the SPDX licence identifier selecting which README badge is
    rendered and which bundled text a new `LICENSE` gets. One of
    `
MIT, Apache-2.0, GPL-2.0-or-later
`. Default `nothing`, in which case the
    licence the repo declares is recovered and kept, falling back to
    `
"MIT"
` when it declares none. A `Project.toml`
    `license` field outside the supported set is an error rather than a
    relabelling, so a sync cannot badge a package with a licence it did not
    choose. The `LICENSE` text itself is written once and never overwritten by
    [`update`](@ref).
  - `doi` / `zenodo_badge` — an optional Zenodo DOI and badge id; when both are
    given a DOI badge is added to the README "License & DOI" cell. Both default
    to `nothing`, in which case any DOI badge already committed to the README is
    recovered and preserved. Passing either supplies or overrides it.
  - `docs_timeout` — an optional docs-build job timeout in minutes for the
    managed `document.yaml` caller. Default `nothing`, which renders 90 minutes,
    since the reusable's own 45 is too short once the AD comparison page
    measures each backend in its own process. A package-owned
    `with:` block hand-added to `document.yaml` survives a resync (see
    `_preserve_caller_with_inputs`).
  - `integration_branch` — the branch whose pull requests into `main` also
    run `ad-floor.yaml`. Default `nothing`, which keeps the branch already in
    that workflow, or `"dev"`. A package without the workflow ignores it.
  - `ad_timeout` — an optional per-backend job timeout in minutes for the
    managed `ad.yaml` caller. Default `nothing`, which passes no
    `timeout_minutes` so the reusable's own cap applies. Set it when a
    package's slowest AD backend runs close to that cap. The value written
    into the caller's `with:` block survives a later resync that does not
    re-pass it (see `_preserve_caller_with_inputs`). The reusable ref the
    caller is pinned to must declare a `timeout_minutes` input.
  - `downgrade_timeout` — an optional job timeout in minutes for the opt-in
    `downgrade-compat` job in `test.yaml`. Default `nothing` renders no
    `timeout_minutes`, so the reusable's own default applies. Survives a resync
    that does not re-pass it, as `ad_timeout` does.
    The reusable ref the caller is pinned to must declare a `timeout_minutes`
    input.
  - `test_timeout` — an optional job timeout in minutes for each leg of the
    `test` job in `test.yaml`. Default `nothing` renders no `timeout_minutes`,
    so the reusable's own default applies. Survives a resync that does not
    re-pass it, as `ad_timeout` does.
    The reusable ref the caller is pinned to must declare a `timeout_minutes`
    input.
  - `test_os` / `test_os_pull_request` — optional runner operating systems
    for the `test` job in `test.yaml`, each a vector of strings or a single
    string, for example `test_os_pull_request = ["ubuntu-latest"]`. They are
    rendered as the caller's `os` and `os_pull_request` inputs. The second
    applies to pull request runs only, so a package can test pull requests on
    fewer systems than pushes to `main`. Default `nothing` renders nothing, so
    the reusable's own defaults apply (all three systems, and pull requests
    following `os`). Survives a resync as above. Dropping a system that
    branch protection requires leaves pull requests waiting on a check that
    never runs.
  - `test_julia_threads` / `ad_julia_threads` — an optional `julia_threads`
    input for the `test.yaml` and `ad.yaml` callers. Default `nothing`
    renders nothing, leaving the thread count unset. Survives a resync as above.
    The reusable ref the caller is pinned to must declare a `julia_threads`
    input.
  - `ad_julia_versions` — an optional list of Julia versions for the managed
    `ad.yaml` caller, as a vector of strings or a single string, for example
    `["1", "lts"]`. Each backend then runs on each version, with coverage
    from the first. Default `nothing` renders nothing, so the reusable's own
    default (Julia `1`) applies. Survives a resync as above.
    The reusable ref the caller is pinned to must declare a `julia_versions`
    input.
  - `benchmark_threads` — `JULIA_NUM_THREADS` for the benchmark workflows.
    Default `1`, or the value committed in the workflow.
  - `benchmark_layout` — how the pull request comparison runs.
    `"interleaved"` (default) runs base and pull request in one job, each in
    a fresh process from its own checkout, alternating for several rounds and
    keeping the minimum of each. `"separate"` runs each revision in its own
    job, for suites too slow for one job. Recovered from the committed
    `benchmark.yaml`.
  - `benchmark_split` — how the interleaved layout spreads the suite over a
    matrix. `"groups"` (default) gives each top-level benchmark group its own
    runner, `"none"` runs the whole suite in one job. Recovered from the
    committed `benchmark.yaml`.
  - `benchmark_rounds` — the rounds of the interleaved comparison. Default
    `2`, or the committed value. Unused with the `"separate"` layout.
  - `benchmark_history_tags` — how many of the newest tags
    `benchmark-history.yaml` benchmarks besides the pushed commit. Default `5`,
    or the committed value.
  - `benchmark_history_tiers` — the benchmark tiers `benchmark-history.yaml`
    times, as a vector of names or a comma-separated string. `"default"`, the
    tier pushes and tags time, is always included. Each other name is an
    extra tier, timed on the pushed commit once a day on a schedule only,
    never on a pull request, with `BENCHMARK_TIER` set to its name. Its
    results go to `history/tiers/<name>/results/` on the `benchmarks` branch,
    so they never replace the default tier's. Names are lowercase letters,
    digits and `_`, starting with a letter. Default `["default"]`, or the
    committed value.
  - `benchmark_history_max_samples` — an opt-in cap on the samples each
    benchmark keeps in the results `benchmark-history.yaml` publishes, for
    every tier. A benchmark with more keeps that many order statistics, evenly
    spaced from its fastest sample to its slowest, so its minimum is exact and
    its quartiles close, and the file size no longer grows with the samples
    taken. Default `0` (keep every sample), or the committed value.
  - `benchmark_regression_threshold` — an opt-in gate on the pull request
    comparison: a ratio above 1 (`1.2` means 20% slower) at or above which a
    benchmark's PR/base minimum time fails the check, after the comment is
    posted. Rendered as `BENCHMARK_REGRESSION_THRESHOLD` in `benchmark.yaml`.
    Default `nothing` (off), or the committed value. To turn it off, delete
    that line from `benchmark.yaml`.
  - `ad_shards` — an optional `Dict` of backend key => shard count, rendered as
    the caller's `shards:` input (a count above 1 splits that backend's job,
    and the reusable sets `AD_SHARD=k/n` on each part). The managed
    `test/ad/runtests.jl` deals the backend's test items across the parts
    with [`ad_shard_filter`](@ref), and `run_selected` and
    `test_working_backend` split their scenarios. Default empty, which renders
    nothing.
    The committed value is recovered on a bare resync. To remove sharding,
    delete the `shards:` line from `ad.yaml`. The reusable ref must declare a
    `shards` input.
  - `test_folders` — names of folders under `test/` that have their own
    environment, for tests whose dependencies can't be installed beside the
    main test ones, for example `["algebraic_petri"]`. Each folder holds a
    `Project.toml` and a `runtests.jl`, and gets its own job in `test.yaml`
    that runs on the current Julia release, with coverage uploaded under a flag
    of the same name. `update` copies the root's git `[sources]` pins into the
    folder's `Project.toml` and `test_source_pins` checks it. The main test run
    finds `@testitem`s in every folder under `test/`, so tag the folder's items
    and leave that tag out of the filters in `test/runtests.jl`. The committed
    jobs are kept on a resync, and `test_folders = String[]` removes them.
    Default none.
  - `ad_backends` — the AD backends to turn on, a vector of keys (or a
    comma-separated string) from the kit's catalogue: `forwarddiff`,
    `reversediff`, `reversediff_compiled`, `enzyme_forward`, `enzyme_reverse`,
    `enzyme_forward_runtime`, `enzyme_reverse_runtime`, `mooncake_reverse`,
    `mooncake_forward` and `reactant` (which
    DifferentiationInterface cannot differentiate yet, so its job fails and
    a warning says so). It drives the README coverage table, the
    `codecov.yml` flags, the `ad.yaml` jobs and the seeded `ADFixtures`. The
    default for a never-scaffolded package is every backend except `reactant`
    and the two `*_runtime` Enzyme variants. With none passed, the set committed
    in `ad.yaml` is kept, so a bare `update` never changes it, and a backend
    added to the catalogue later stays off until the package lists it. plain
    `enzyme_*` uses `Enzyme.Forward`/`Enzyme.Reverse`; the `*_runtime` keys use
    `Enzyme.set_runtime_activity`. Unknown keys and an empty list error.

Returns a `NamedTuple` of `placeholder => value` pairs (plus `LICENSE`, the
resolved SPDX identifier).

## `scaffold_update`

    scaffold_update

Transitional alias for [`update`](@ref), which was called `scaffold_update`
earlier, so an existing qualified caller keeps working across the rename.
`public` like `update` itself, so neither can cause a `Main`-binding
collision. New code should call `update`; this alias is removed in a future
cleanup once adopters have moved off it.

## `setup_checklist`



    setup_checklist(target_dir = "."; package = nothing, repo = nothing,
        org = 
"EpiAware"
, io = stdout)

Print the manual setup steps left after [`scaffold`](@ref)/[`scaffold_generate`](@ref).

`scaffold` writes every file-based standard, but a handful of one-off steps
need a human with dashboard access and no file-writer can do them for us:
enabling Codecov and adding its `CODECOV_TOKEN` secret, wiring a docs custom
domain (when one was chosen), enabling GitHub Pages, adding the
`DOCUMENTER_KEY` deploy key that lets TagBot push release tags over SSH,
protecting `main`, and running the first Julia General Registry registration
(via the managed `Register.yml` workflow — see its docstring in
[`scaffold`](@ref)). This prints that checklist, followed by a ready-to-paste
tracking-issue body.

`package`/`repo`/`org` resolve exactly as in [`scaffold_inputs`](@ref)
(defaulting from `target_dir`'s `Project.toml`), so the checklist reads
naturally for the target package with no arguments in the common case
(`setup_checklist()` from the package root).

This prints only: it never shells out to the `gh` CLI or calls the GitHub API,
so it has no extra dependency and works offline. The suggested issue body is
meant to be copied into a new issue by hand, or piped straight through, e.g.
`gh issue create --body-file -`, if the `gh` CLI happens to be installed —
[`setup_checklist`](@ref) itself makes no such assumption.

Returns `nothing`; everything is written to `io`.

# Example

```julia
setup_checklist()
```

## `test_ad_broken_reasons`



    test_ad_broken_reasons(reg)

Assert every broken or skipped entry in the registry states why, and names a
scenario and backend that exist.

A broken entry with no reason, or one left over for a scenario or backend that
has gone, is a gap nobody can act on. Each is a failure, so a registry cannot
record a known gap without its cause. A registry whose backend list depends on
what is loaded can name every backend in an optional `backend_names()`.
[`test_working_backend`](@ref) checks only the reasons (`check_names = false`),
since a name may legitimately refer to a backend loaded elsewhere.

## `test_aqua`



    test_aqua(mod; kwargs...)

Run the standard Aqua.jl quality suite over `mod`.

Wraps the individual `Aqua.test_*` checks (unbound args, undefined exports,
project extras, stale deps, deps compat, undocumented names, piracies,
ambiguities) in one `@testset`. Keyword arguments forward to each check that
accepts them, so a package can relax a single check without re-listing the rest
(e.g. `test_aqua(MyPkg; ambiguities = false)` to skip the ambiguity check).

`stale_deps` also accepts a `NamedTuple` of keywords forwarded to
`Aqua.test_stale_deps` (e.g. `stale_deps = (; ignore = [:LinearAlgebra])`), so
a package that deliberately keeps a dependency ahead of using it can
allow just that one rather than disabling the whole check with `false`.

Aqua must be a dependency of the calling test environment.

## `test_comment_history`



    test_comment_history(root; dirs = ("src", "ext"), ignore = String[])

Assert no source comment names an issue or pull request.

A comment says what is true now. The discussion that led to it is in the
commit and the pull request, and a second copy in the source is the one that
goes stale. This flags a hash and digits (bare or after a repository name), a
`GH-` prefix, issue and pull URLs, and the words issue or PR followed by a
number, in a `#` comment or a docstring of any `.jl` file under `dirs` of the
package at `root`.

# Keyword Arguments
  - `dirs`: directories under `root` to scan.
  - `ignore`: file paths, relative to `root`, to skip.

```julia
test_comment_history(pkgdir(MyPackage))
```

## `test_docs_layout`



    test_docs_layout(path; layout = true)

Assert the docs of the package at `path` follow the documentation skeleton
and that their navigation resolves.

The skeleton is the one the managed `docs/pages.jl` writes: Home,
Tutorials, How-to guides, Explanation, Reference, Benchmarks and
Development, with tutorials in sub-folders of the tutorials folder. Keep
helper `.jl` files a tutorial `include`s outside the tutorials folder, or in
a `data` or `<name>-data` folder, which the docs build also skips. The
checks are:

  - every page `docs/pages.jl` names is on disk under `docs/src`, or is one
    the docs build writes (the home page, release notes, API pages, the
    performance history page and the page of each registered Literate
    source);
  - every Literate source under the tutorials folder, found recursively, is
    registered in `LIGHT_TUTORIALS` or `HEAVY_TUTORIALS` by its relative
    path, and every registration names a source on disk;
  - every registered tutorial's page is in the navigation;
  - `TUTORIAL_STUBS`, `FORCE_STUB_TUTORIALS` and `TUTORIAL_ENVIRONMENTS` name
    registered sources, by the same relative paths;
  - with `layout = true`, `update` would ask for no file move or
    `docs_config.jl` edit to reach the skeleton (its warning lists them).

`docs/docs_config.jl` is evaluated on its own, so a config that needs a
package loaded (e.g. `EXTRA_MODULES`) fails the first check.

# Arguments
  - `path`: the package root.

# Keyword Arguments
  - `layout`: also require the skeleton's folders; default `true`.

```julia
test_docs_layout(pkgdir(MyPackage))
```

## `test_docs_logo`



    test_docs_logo(root)

Assert the package at `root` ships a logo of its own at
`docs/src/assets/logo.svg`, with `favicon.svg` and `favicon.ico` beside it.

The docs navbar, the home page and the README title all read that file, so a
package without it builds a site with a broken logo. `update` seeds a
placeholder, so a missing file means it was deleted or never synced. The
placeholder fails too, by its `logo placeholder` title, in a new package as in
an old one.
A package may add `docs/src/assets/logo-dark.svg` for dark backgrounds, which
the docs
and the README title then pick up.

```julia
test_docs_logo(pkgdir(MyPackage))
```

## `test_docs_pages_in_sync`



    test_docs_pages_in_sync(path; ad, benchmarks)

Assert the managed `docs/pages.jl` of the package at `path` matches what
`update` would write from its current `docs/docs_config.jl`.

`update` regenerates `docs/pages.jl` from `docs/docs_config.jl`, so a page
added to the config between syncs is missing from the docs sidebar until the
next sync. This check catches that: on failure, run
`EpiAwarePackageTools.update(".")` and commit the regenerated file. The
failure lists the nav pages the two files disagree on.

A `docs/pages.jl` without the managed header is package-owned, and `update`
never rewrites it, so the check does nothing for it, nor when the file is
absent.

# Arguments
  - `path`: the package root.

# Keyword Arguments
  - `ad`: render the AD-comparison benchmarks page; defaults to whether the
    package has the managed AD workflow, as `update` detects it.
  - `benchmarks`: render the benchmarks history page; defaults to whether the
    package has the managed benchmark workflows, as `update` detects it.

```julia
test_docs_pages_in_sync(pkgdir(MyPackage))
```

## `test_docs_prose`



    test_docs_prose(root; dirs = ("docs/src",), banned = BANNED_README_WORDS,
        max_sentence_words = 40, ignore = String[])

Assert the documentation pages under `dirs` of the package at `root` read as
plain prose: no banned word, no overlong sentence, one sentence per line.

The same rules as [`test_readme_prose`](@ref) apply to each Markdown page and
to the `# ` comment lines of each Literate tutorial (a `.jl` file). Code
fences, tables, inline code, link URLs and bare URLs are not prose. Git-ignored
files, such as the generated index and release notes, are skipped.

# Keyword Arguments
  - `dirs`: directories under `root` to scan.
  - `banned`: the words and phrases to reject; default
    `BANNED_README_WORDS`.
  - `max_sentence_words`: the longest sentence accepted, in words.
  - `ignore`: file paths, relative to `root`, to skip.

```julia
test_docs_prose(pkgdir(MyPackage))
```

## `test_docstring_format`



    test_docstring_format(mod; exported_only_examples = true,
        require_field_docs = true, crossref_ignore = ())

Check the docstrings of every exported and public symbol in `mod` against the
EpiAware docstring conventions.

For each documented symbol with a meaningful docstring the checks are:

  - structs document each field name somewhere in the docstring (when
    `require_field_docs`);
  - functions with positional arguments include an `# Arguments` section, and
    functions with keyword arguments include a `# Keyword Arguments` section
    (both skipped when `require_arg_sections = false`, for a package whose API
    docs are reference-style rather than sectioned);
  - exported (and public) functions include an `# Examples` section holding a
    `jldoctest` block or a plain `julia` block (skipped when
    `exported_only_examples` is `false`, which requires examples of every
    function instead; set `require_examples = false` to drop the requirement
    entirely, e.g. for a tooling package whose helpers need external fixtures to
    exemplify). An `@example`
    block is flagged, because Documenter never expands
    one inside a docstring, so it would render as literal text and never run.
    Prefer `jldoctest`, which [`test_doctest`](@ref) runs;
  - the docstring carries either a `TYPEDSIGNATURES` directive or the symbol's
    own name (i.e. a signature is shown);
  - `[`name`](@ref)` cross-references resolve to another exported/public symbol;
    names in `crossref_ignore` (a tuple of `Symbol`s for upstream names a
    package legitimately links to, e.g. `:pdf`, `:cdf`) are allowed.

Symbols without a docstring are skipped here by default (leave existence to
Aqua's `undocumented_names` check). `require_docstrings = true` makes each such
symbol a failure instead, for a package that has no undocumented names left.
The cross-reference check warns rather than fails, matching the original
package-level check.

The documentation standard this check enforces is
[Package standards](@ref standards).

## `test_doctest`



    test_doctest(mod)

Run Documenter's `doctest` over `mod`.

A thin wrapper that runs the package doctests in one `@testset`. Documenter must
be a dependency of the calling test environment.
Docstring `jldoctest` blocks are run too, with `using <mod>` as the default
`DocTestSetup` when the module sets none.
Docs pages are doctested only when the package has a `docs/src` directory.

`Documenter.doctest` evaluates each docs page's `@meta CurrentModule = <mod>`
block against `Main`. Under `TestItemRunner` the `@testitem` body runs in a
sandbox module, so `Main` has no binding for the package and every `@meta` block
fails with `UndefVarError: <mod> not defined in Main`. To make the standard
`@meta CurrentModule` idiom work under TestItemRunner, the module is bound into
`Main` (under its own name) before doctesting, so the `@meta` blocks resolve.

The active environment is precompiled first, so extension precompile output
cannot end up inside an example's captured output.

## `test_explicit_imports`



    test_explicit_imports(mod; ignore = (), implicit_ignore = ignore)

Run the ExplicitImports.jl conformance checks over `mod`.

Asserts there are no stale explicit imports, no implicit imports, that every
explicit import is public in its source module, and that imports come from their
owning module.

  - `ignore` — a tuple of `Symbol`s for unavoidable non-public explicit
    imports (e.g. an upstream internal used by an extension); forwarded to
    `check_all_explicit_imports_are_public`.
  - `implicit_ignore` — a tuple of names that are legitimately implicit and
    must not fail `check_no_implicit_imports`; defaults to `ignore`. The common
    case is a `@reexport using SomePkg`, which makes the bare module name
    `SomePkg` an implicit import that no amount of explicit listing removes —
    pass `implicit_ignore = (:SomePkg,)` so a reexporting package conforms.

Package extensions are handled automatically: an extension imports its parent's
(and its trigger's) internals by design, and ExplicitImports walks an extension
only when it is loaded, so the verdict would otherwise flip with
extension-load order.
The names a loaded extension imports are folded into every check's
`ignore` here, so the verdict is independent of whether extensions are loaded and
adopters do not need to enumerate their extensions' import lists by hand.

ExplicitImports must be a dependency of the calling test environment.

## `test_ext_ambiguities`



    test_ext_ambiguities(mod, extname; prefixes = (string(nameof(mod)),),
        expect_phantoms = false, broken = false)

Assert the loaded extension `extname` of `mod` introduces no method ambiguity on
the package's own surface.

`Aqua.test_ambiguities` runs in a subprocess with no extensions loaded, so it
never sees an extension's method table; this check loads in-process and filters
to ambiguities `mod` or its extension owns (see
[`on_surface_ambiguities`](@ref)). The caller is responsible for `import`-ing
the extension's trigger package(s) before calling so the extension is loaded.

  - `prefixes` is the set of allowed surface module-name prefixes (see
    [`on_surface_ambiguities`](@ref)).
  - `expect_phantoms = true` additionally asserts the raw count is positive,
    proving third-party phantom pairs exist and the on-surface filter is doing
    real work (use for an extension pulling in e.g. a Symbolics integration).
  - `broken = true` records the no-ambiguity assertion as `@test_broken`, for
    quarantining a known, issue-tracked extension-only ambiguity without
    silencing it; the test flips green when the bug is fixed.

## `test_extensions_load`



    test_extensions_load(mod; root = pkgdir(mod),
        env = joinpath(root, "test", "ad"))

Assert every package extension that the environment at `env` can trigger loads.

When an extension fails to precompile or load, Julia logs a warning and the
package carries on without it, so tests of what the package computes can pass
on its generic path while the extension's own methods are gone. This loads the
trigger packages of each extension and asserts `Base.get_extension` returns a
module, naming the extension and the error loading it threw when it does not.

An extension is checked when every one of its triggers is a dependency of the
environment at `env`; any other is not checked and produces no test, skipped or
otherwise. The managed `test/ad/setup.jl` runs this once, in the first backend's
job.

```julia
EpiAwarePackageTools.test_extensions_load(MyPackage)
```

## `test_formatting`



    test_formatting(dirs; verbose = true)
    test_formatting(mod; ...)

Check that the given source trees are Runic-clean.

`dirs` is a collection of directory paths; non-existent entries are skipped, and
each existing directory is checked without modification. Passing a `Module`
defaults to checking the `src`, `test`, `docs`, `benchmark`, and `ext`
directories of the package that owns `mod`. Runic is unconfigurable — there is
one canonical style, so no `style` argument and no per-package config file.

The test passes when every directory is already formatted. Runic must be a
dependency of the calling environment; to keep its `JuliaSyntax` pin from
clashing with JET, run this from an isolated formatter environment (see the
`templates/Taskfile.yml` `test-formatting` target).

Pass `env` (the path to an isolated formatter project directory holding Runic)
to run the check in a subprocess via that project's `runtests.jl`, exactly as
[`test_jet`](@ref) isolates JET. The test then passes when the subprocess exits
zero, and Runic need not be a dependency of the calling environment — the
recommended layout when the test items share an environment with JET.
`verbose`/`dirs` are ignored in `env` mode (the isolated `runtests.jl` owns
that configuration).

The formatting standard is in [Package standards](@ref standards).

## `test_import_centralisation`



    test_import_centralisation(mod::Module)

Assert every genuine `using`/`import` in `mod`'s package sits in the
top-level module file, not scattered across `include`d source files.

Walks every `.jl` file under `mod`'s package `src/` directory (as located
via `pathof(mod)`) and parses it looking for a `using`/`import` that shares
the file's own top-level scope — exactly the scope an `include`d file's
statements run in once spliced into the parent module. The main module
file itself is exempt (that is precisely where imports should live). A
nested `module`/`baremodule` block defined inside an included file (e.g. a
`Benchmarks`- or `DocsBuild`-style helper submodule) starts its own fresh
scope, so its own top-level `using`/`import` is exempt too.

Lazy, call-time dependency loads (`_require_pkg(...)`, `Base.require(...)`
inside a function body) are ordinary function calls, not `using`/`import`
syntax — and Julia disallows `using`/`import` inside a function entirely —
so they never trigger this check.

## `test_jet`



    test_jet(mod; target_modules = (mod,), env = nothing,
        skip_experimental = true, report_filter = nothing)

Run JET over `mod`.

JET is run in an isolated environment to keep its `JuliaSyntax` / dependency
pins from clashing with the rest of the test environment. Pass `env` as the path
to a project directory holding JET plus the package; that project's
`runtests.jl` is run in a subprocess and the test passes if it exits zero. When
`env` is `nothing` JET is loaded into the current environment and run directly
(simpler, but only safe when JET coexists with the test deps).

`report_filter` is an optional predicate `report -> Bool`: when supplied, JET is
run via `report_package` and the test asserts that no report for which the
predicate returns `true` survives (a report is kept when the predicate returns
`true`). This lets a package suppress known false positives without silencing
the whole check. For a DynamicPPL `@model` package, pass
[`dynamicppl_model_filter`](@ref), which drops the macro's spurious
`~`/`:=` reports. When `report_filter` is `nothing` (default), JET runs via
`test_package` and fails on any report. `report_filter` is ignored in `env` mode
(the isolated `runtests.jl` owns that configuration).

By default JET is skipped on pre-release Julia (`VERSION.prerelease` is not
empty) and when `JULIA_CI_EXPERIMENTAL=true`, where JET often lags the
compiler. There is no fixed version bound, so JET runs on whichever stable
Julia is current. In `env` mode, the test is skipped with the reason if JET has
no version that resolves in the isolated environment, as on a new release it
does not support yet. Any other resolve failure, such as a dependency with no
`[sources]` pin, is an error.

## `test_linting`



    test_linting(mod; kwargs...)

Run JET static analysis (code linting) over `mod`.

An alias for [`test_jet`](@ref) under the "linting" name used by the standard
package test layout; all keyword arguments forward unchanged. Prefer running JET
in an isolated environment via `env = joinpath(@__DIR__, "jet")` to keep JET's
dependency pins from clashing with the rest of the test environment.

## `test_no_news_file`



    test_no_news_file(root)

Assert the package at `root` keeps no release-notes file (`NEWS.md`,
`CHANGELOG.md`, `CHANGES.md`, `HISTORY.md` and the like, in any case or
extension).

Write the notes on the GitHub release instead, where they cannot drift from
what shipped. The docs build fetches them from there.

```julia
test_no_news_file(pkgdir(MyPackage))
```

## `test_option_validation`



    test_option_validation(f, valid; n = 50, rng = Random.default_rng())

Fuzz `f`'s eager validation of a named option.

Calls `f(bad)` with `n` random names outside `valid` and asserts each call
throws, with an error message naming the rejected value and listing every
entry of `valid` (the convention `scaffold`'s own licence check follows) —
so a caller who mistypes an option name gets an immediate, self-explaining
failure rather than a value silently ignored and the mistake surfacing
later, far from its cause.

`f` is any single-argument callable performing the validation itself (and
throwing on rejection). A function that accepts a whole bag of named
options (keyword arguments, a scenario/backend registry, a set of sweep
axes) is exercised by wrapping it so one bad key reaches it, e.g.
`test_option_validation(k -> configure(; Dict(k => true)...), VALID_KEYS)`.

`valid` is the collection of legitimate values `f` accepts (`Symbol`s or
`AbstractString`s); fuzzed names are drawn from the same flavour so they
round-trip through `f`'s own formatting.

```julia
test_option_validation(
    lic -> EpiAwarePackageTools._validate_license(lic),
    EpiAwarePackageTools.SUPPORTED_LICENSES)
```

## `test_partial_backend`



    test_partial_backend(reg, name; rtol = nothing, atol = nothing)

Test a partially-supported backend by running every scenario through
[`check_broken`].

Each scenario the backend supports passes; the rest are marked `@test_broken`.
Tolerances resolve as in [`test_working_backend`](@ref). Use this for a
backend that cannot run the full `test_differentiation` sweep without
crashing.

## `test_readme_bullets`



    test_readme_bullets(path; heading = first(STANDARD_README_SECTIONS),
        min_bullets = 3, max_bullets = 6)

Assert the README's Why section is a short list of motivation sentences.

`path` is a README file or the directory containing a `README.md`. The check
reads the bullets under the Why (or Overview) heading, folding each bullet's
wrapped continuation lines into it, and asserts three things.

  - No bullet opens with a bold label followed by a colon
    (`**Primary event censoring**: ...`). That form is a feature inventory; the
    standard asks for a sentence saying why a reader needs the package.
  - The bullet count is within `min_bullets:max_bullets`. Too few does not
    justify the package; too many is a feature list again.
  - No bullet runs to more than one sentence. Detail beyond the first sentence
    belongs in the documentation, not the pitch.

When the README has no Why section at all the check skips: that absence is
[`test_readme_sections`](@ref)' report to make, and failing here too would
report one drift twice.

# Keyword Arguments
  - `heading`: the accepted heading texts of the section to read, as a tuple
    matched case-insensitively by substring; default the standard set's first
    group (Why / Overview / Features / About).
  - `min_bullets`, `max_bullets`: the accepted bullet count range.

```julia
test_readme_bullets(pkgdir(MyPackage))
```

## `test_readme_placeholders`



    test_readme_placeholders(path; patterns = _seed_readme_placeholders())

Assert the README at `path` carries no unfilled scaffold placeholder text.

`path` is a README file or the directory containing a `README.md`. A freshly
scaffolded README is a skeleton with the package-specific wording left as
placeholders: an opening sentence and italic spans such as
`_List the package's key features here._`. Shipping
one unfilled publishes the template rather than the package, which is what
this check catches.

The patterns are derived from the seeded skeleton itself rather than listed
here, so adding a placeholder to the scaffold extends the check with it. Apart
from the opening sentence, a placeholder must be written as an italic `_..._`
span to be tracked.

# Keyword Arguments
  - `patterns`: the placeholder regexes to search for; default the ones
    derived from the scaffolded skeleton.

```julia
test_readme_placeholders(pkgdir(MyPackage))
```

## `test_readme_prose`



    test_readme_prose(path; banned = BANNED_README_WORDS,
        max_sentence_words = 40)

Assert the README at `path` reads as plain prose: no banned word, no
overlong sentence, one sentence per line.

`path` is a README file or the directory containing a `README.md`. Only prose
is in scope — fenced code blocks, tables (the managed badge table included),
HTML comments, inline code spans, link URLs, and bare URLs are all removed
before the check runs, so a banned word inside an identifier or a URL is not a
failure while the same word in a sentence is. Link text is kept: a reader reads
it.

Sentence length is measured in words over the prose lines of a block (a run of
lines a wrapped sentence can span), so a sentence split across three source
lines is measured once, whole.
A line holding more than one sentence also fails: write one sentence per line.

# Keyword Arguments
  - `banned`: the words and phrases to reject; default
    `BANNED_README_WORDS`. Each is matched case-insensitively at a word
    boundary with any suffix allowed.
  - `max_sentence_words`: the longest sentence accepted, in words.

```julia
test_readme_prose(pkgdir(MyPackage))
# a package whose domain term is on the default list:
test_readme_prose(pkgdir(MyPackage);
    banned = filter(!=("harness"), EpiAwarePackageTools.BANNED_README_WORDS))
```

## `test_readme_sections`



    test_readme_sections(path; required = STANDARD_README_SECTIONS,
        order = true, stale = STALE_README_HEADINGS)

Assert the README at `path` carries the standard EpiAware section structure.

`path` is a README file or the directory containing a `README.md`. The check
reads the `##`-level (and deeper) headings, skipping the H1 title and any
heading inside a fenced code block, then asserts each entry of `required` is
present and (when `order = true`) that the present sections appear as an ordered
subsequence of the headings.

Ordering is a subsequence, not an exact sequence: a package-owned section may
sit anywhere, including one whose heading also matches a `required` group (a
`## License` above the managed standard-sections block does not stand in for the
managed `## How to cite` below it). When the README carries the managed
markers, the sections inside the block are additionally required to be all
present and in the order the kit renders them
([`MANAGED_README_SECTIONS`](@ref)) — the block's internal order is the only
section order the kit itself guarantees, since it appends the block to a README
whose own sections it does not move.

`required` is a vector of heading groups; each group is a tuple of accepted
heading texts matched case-insensitively as a substring, so a package may title
the section to taste (e.g. `("Getting started", "Usage")`). The default is the
standard structure ([`STANDARD_README_SECTIONS`](@ref)): a Why/Overview section,
a Getting started / Usage section, a Related packages section, a Documentation
section, a Contributing section, and a Citing / License section. A package
overrides or extends the list via its `qa_config.jl` (pass its own `required`).

A heading retired by a design change is reported as drift, naming the heading
that replaced it, rather than only as a missing section
([`STALE_README_HEADINGS`](@ref)) — today the old
`What packages work well with X?` against `## Related packages`.

The H1 title and the managed badge block are checked here too: the README must
open with a single `#` title and contain the badge markers the scaffolder
manages (see [`scaffold`](@ref)).

The opening, the text between the badges and the first section, fails when it
runs to more than one sentence or reads "PackageName is a ...". A heading that
asks "Why PackageName.jl?" fails too; write it without the `.jl`.

The README standards this check exists to hold a package to, and the ones no
check covers, are listed in [Package standards](@ref standards).

# Keyword Arguments
  - `required`: the ordered heading groups to require; default the standard set.
  - `order`: when `true`, also assert the present sections are in order.
  - `stale`: `Regex => replacement` pairs for retired headings; default
    [`STALE_README_HEADINGS`](@ref). Pass `[]` to skip the drift report.

```julia
test_readme_sections(pkgdir(MyPackage))
# extend the standard set with a package-specific section:
test_readme_sections(pkgdir(MyPackage);
    required = vcat(EpiAwarePackageTools.STANDARD_README_SECTIONS,
        [("Benchmarks",)]))
```

## `test_reference_gradients`



    test_reference_gradients(reg; max_dim = 20, rtol = 1e-4, atol = 1e-6,
        scenario_kwargs = (;))

Cross-check each scenario's ForwardDiff reference gradient against finite
differences (`FiniteDifferences.central_fdm(5, 1)`). `FiniteDifferences` must
be in the calling environment; a package's `test/ad` environment carries it.

Every backend is compared to the ForwardDiff reference, so an error specific to
ForwardDiff would pass unseen everywhere. This catches it.

An input of at most `max_dim` entries is checked entry by entry. A longer one
is checked along 10 random directions, the same on every run, which costs
little at any size. An entry at the end of its range, where the function has a
finite value on one side only, is differenced to that side.

`rtol` is loose (`1e-4`), as a scenario with noise or a solver tolerance cannot
match finite differences more closely. A non-smooth scenario, where finite
differences are meaningless, is opted out by the registry's
`reference_skip_scenarios()`, with the reason.
A scenario that holds part of its computation out of differentiation names the
function to difference instead in `reference_function_overrides()`.
[`test_working_backend`](@ref) runs this on the ForwardDiff entry; pass
`check_reference = false` there to turn it off.

It logs how many scenarios it compared, and names those it did not compare.

## `test_source_paths`



    test_source_paths(root)

Assert no `Project.toml` under `root` has a `[sources]` entry with an absolute
`path`.

A `Pkg.develop` or `Pkg.resolve` run in a sandbox can rewrite a relative
`path = ".."` to the absolute path of the checkout, and a commit of that file
breaks every other clone. A path that starts with `/`, `~`, a drive letter or a
UNC share is flagged. Hidden directories and `node_modules` are skipped.

```julia
EpiAwarePackageTools.test_source_paths(pkgdir(MyPackage))
```

## `test_source_pins`



    test_source_pins(root; ignore = String[])

Assert every org package that a dependency pins by git `[sources]` is also
pinned in the environment's own `[sources]`.

Pkg reads `[sources]` from the dependencies of an environment, but a pin in the
environment itself wins. A package that only a dependency pins therefore takes
that dependency's rev, and with two such dependencies one of them wins
silently. For the root, `test`, `test/ad`, `test/jet`, `docs`, `benchmark` and
`test/ADFixtures` environments that have a `Project.toml`, and each folder the
package names in `test_folders`, the check reads the
git sources of the `EpiAware` org in the project and in each dependency of its
`Manifest.toml`.

  - It fails for a package that is a direct dependency or extra of the
    environment, when dependencies pin it and the environment does not. The
    message names the package and the revs they pin.
  - It fails for a package that is only a transitive dependency of the
    environment, when dependencies pin it at different revs, since Pkg takes
    one silently. The message names the package, each rev and the dependency
    that pins it.
  - It fails for a package the `Manifest.toml` resolved from git at a rev that
    its pins no longer name, as `Pkg.resolve` keeps the old rev without saying.
    The message names the manifest, the package, the resolved rev and the pins.
  - It warns for a package that is only a transitive dependency of the
    environment and that dependencies all pin at one rev, since Pkg accepts no
    `[sources]` entry for it. It also warns when the environment's own pin
    differs from a dependency's, since upstream pins lag routinely.

An environment with no `Manifest.toml`, and a dependency whose checkout is not
on the machine, cannot be read. Each is logged with its environment and the
reason, and counts as `Broken` in the test summary rather than as a pass, so a
passing check is one that read the pins. It does not fail. Run the check after
the environments are instantiated. A folder with no `Project.toml` has nothing
to check, and the package itself is never reported.

# Keyword Arguments
  - `ignore`: package names to leave out of the check.
  - `envs`: the environments to check, as paths relative to `root` (the root
    itself is `""`). The default is every environment the kit manages.
    `docs` brings the instantiated environments under `docs/environments`.

```julia
EpiAwarePackageTools.test_source_pins(pkgdir(MyPackage))
# One environment, right after it is instantiated:
EpiAwarePackageTools.test_source_pins(pkgdir(MyPackage); envs = ("docs",))
```

## `test_source_style`



    test_source_style(root; dirs = ("src", "ext", "test", "benchmark"),
        max_width = 80, ignore = String[])

Assert the Julia source of the package at `root` follows the line and docstring
standards.

Each `.jl` file under `dirs` is checked for three things:

  - A line over `max_width` characters. A line inside a docstring or other
    triple-quoted string is exempt (prose is one sentence per line), and so is a
    line with a URL and a `@testitem` or `@testset` title line.
  - A space or tab at the end of a line.
  - A docstring opened by a bare triple quote. Write it as `@doc raw` followed
    by the triple quote, or as `@doc` with the triple quote where the docstring
    interpolates with `$`.

# Keyword Arguments
  - `dirs`: directories under `root` to scan.
  - `max_width`: the longest line, in characters.
  - `ignore`: file paths, relative to `root`, to skip.

```julia
EpiAwarePackageTools.test_source_style(pkgdir(MyPackage))
```

## `test_working_backend`



    test_working_backend(reg, name; rtol = nothing, atol = nothing,
        scenario_intact = false)

Hard-test a working backend on the scenarios it supports.

Looks up the backend named `name` in `reg`, runs
`DifferentiationInterfaceTest.test_differentiation` (correctness only) over the
scenarios not listed as globally or per-backend broken and not in the backend's
skip set, then runs the broken scenarios through [`check_broken`] so they record
as `@test_broken`.
It then takes each working scenario's gradient once more and fails if the point
or a constant context has changed.

`rtol` and `atol` default to the registry's `gradient_tolerance()`, then to
`DEFAULT_GRADIENT_RTOL` and `DEFAULT_GRADIENT_ATOL` (see
[`ADRegistry`](@ref)). The comparison is `isapprox` on the whole gradient
vector, so the tolerance bounds the error relative to the gradient's norm,
not each coordinate. Keep it tight: one large coordinate can hide a wrong
small one.

`scenario_intact` is forwarded to `test_differentiation`; it defaults to `false`
because a scenario carrying a `Missing`-bearing context trips DIT's default
post-run equality check (comparing a `missing`-containing vector with `==`
errors in a boolean context), while the gradients themselves stay correct.

`scenario_kwargs` is a `NamedTuple` of extra keyword arguments forwarded to the
registry's `scenarios` call, e.g. a package's own scenario-group selector
(`scenario_kwargs = (; category = :latent)`).

`DifferentiationInterface` and `DifferentiationInterfaceTest` must be loaded.

## `update`



    update(target_dir; ad = nothing, benchmarks = nothing,
        downgrade_compat = nothing, unregistered_sources = nothing,
        authorship_labels = nothing, freshen_reusable_refs = false, kwargs...)

Re-apply only the managed standard files to an already-adopted package and
report the drift.

`update` is `public`, not `export`ed: call it qualified
(`EpiAwarePackageTools.update(...)`) or with an explicit
`using EpiAwarePackageTools: update`. An `export`ed generic verb collides with
a package's own same-named export, and a `public`-not-`export`ed name is
never brought into scope by a bare `using`, so it cannot. The old name is kept
reachable as [`scaffold_update`](@ref).

This is the entry point the scheduled template-sync workflow calls: it rewrites
every managed standard file from the bundled templates, leaving package-owned
files (unit tests, `qa_config.jl`, AD scenarios, `benchmarks.jl`, `LICENSE`)
untouched, so a deliberate licence change is never reverted. `CITATION.cff` and
`docs/src/developer/index.md` are the exceptions: each is seeded when absent,
because the managed "How to cite" section and the managed "Development" nav
group link to them on every sync. The managed developer pages
(`developer/contributing.md`, `developer/release-process.md`) are refreshed
unless listed in `DEVELOPMENT_OWNED_PAGES` in `docs/docs_config.jl`. A page a
package wrote itself at one of those paths is kept, with a warning naming the
line to add.
The issue forms and pull request template are seeded too, into a repo with
none of its own, so an adopter predating them gets the templates the
authorship labelling reads (see `authorship_labels` in [`scaffold`](@ref)).
Placeholder inputs resolve exactly as in [`scaffold`](@ref); pass the same
overrides to keep substitution stable across a sync. `org` is the one that
cannot be left to its default by a package hosted elsewhere, so the managed
`template-sync.yaml` caller passes the scaffolded value as a `with:` input to
the shared `EpiAware/.github` template-sync reusable, which re-passes it. Scaffold a package outside the EpiAware
org with `org = "<owner>"` and every later sync keeps that owner.

`ad`, `benchmarks`, `downgrade_compat`, `unregistered_sources` and
`authorship_labels` all default to `nothing`, detecting the package's current state from the committed workflows
and environments so a resync preserves an adopter's opt-in rather than
stripping it, or reintroducing a job the package deliberately removed.
Pass `true`/`false` to force any of them. See [`scaffold`](@ref) for what
`unregistered_sources` changes.

A package whose environments still pin EpiAwarePackageTools by git `[sources]`
is warned: the kit is registered, so a managed environment depends on the
release through `[compat]` instead. The managed `test/jet/Project.toml`
is fixed by the sync itself; the package-owned environments (`test`, `test/ad`,
`docs`, `benchmark`) `update` cannot rewrite, so it names them.

`freshen_reusable_refs = true` additionally moves each managed CI caller's
`EpiAware/.github` reusable-workflow ref forwards to the newest commit that
touched the workflow it wraps, resolved over the GitHub API. It is
opt-in because it is the one thing `update` does that needs the network: the
default keeps `update` hermetic, so a local run offline, the kit's own
`self-drift` check and the test suite all behave identically whatever the API
says. The scheduled template-sync workflow, which runs with a token, passes
it. Freshening only ever moves a ref forwards — a ref that already contains
the workflow's newest commit (as a Dependabot bump to the `.github` head
does), a branch or tag ref, and any ref that cannot be resolved or compared
are all left exactly as committed, with a warning rather than an error. So it
composes with Dependabot instead of fighting it, and needs neither network nor
credentials to be correct.

The README badge block, the managed `.gitignore` block, the
`.git-blame-ignore-revs` header, the standard-sections block and the README
logo title are all refreshed as in [`scaffold`](@ref), without the
package-owned parts of those files being touched.

Every managed file written from a template has a package-owned opt-out:
`
EPIAWARE_MANAGED_OVERRIDE
` in a comment tells `update()` to preserve it
(reporting it in `preserved`) instead of resyncing. Remove the marker to hand
management back. Use it sparingly — an overridden file no longer tracks the
standard, which is the point of the kit. Three deliberate limits:

  - It covers whole template-emitted files, not the marker-delimited regions
    the kit injects into package-owned files. Those are refreshed regardless;
    customise them by editing outside their markers.
  - It opts a file out of resyncing, not of retirement: a marked file on a
    retired path (`RETIRED_PATHS`) is still deleted.
  - It must appear in a comment, so the two managed JSON files
    (`docs/package.json`, `.secrets.baseline`) cannot carry it. The match is
    case-sensitive.

The AD-harness driver `test/ad/setup.jl` is where this began and still
honours its original marker `
EPIAWARE_AD_SETUP_OWNED
` as well; either
preserves it. A committed driver that has diverged but carries no marker is
still overwritten, with a message in `warnings`, rather than clobbered
silently. That warning is scoped to this one file, whose clobber is silently
fatal: divergence is the normal state of a managed file on an adopter running
an older kit, so a generic check would fire on every sync and mean nothing.

Managed files the kit has retired (`RETIRED_PATHS`) are deleted, so a sync
converges on the current standard instead of leaving dead infra behind.

`docs/pages.jl` is regenerated here too, in full, from the same managed base
plus the package's `docs/docs_config.jl` extension points as `scaffold`,
so docs nav changes reach an existing package and not only a fresh scaffold.
The migration-safety
rule applies here too, unweakened by anything `update` normally does more
freely than `scaffold`: a committed `pages.jl` without `_MANAGED_PAGES_MARKER`
in its header is preserved untouched and warned about rather than
regenerated, exactly as under [`scaffold`](@ref).

Returns the same named tuple as [`scaffold`](@ref). `license` is always
`:skipped` here, `citation` is `:created` or `:preserved`, and
`extension_pages` lists the package-owned extension pages it seeded, which it
never rewrites, and the ones already there. `pages` can still be `:created` here: a
missing `docs/pages.jl` (e.g. deleted by hand) is written fresh rather than
left absent, self-healing rather than requiring a full `scaffold` re-run.

A `Manifest.toml` keeps the kit rev it resolved when the pin moves, so each
one still holding another rev is named in `warnings`, to delete.

`warnings` holds the non-fatal issues the sync found, each also logged with
`@warn`. The scheduled template-sync workflow lists them in a single issue
labelled `sync-warnings`, which it closes once a sync raises none.
A package that has decided not to act on a warning opts out of it in the
package-owned `
.github/sync-warnings-ignore.toml
`, which the kit never writes:

```toml
[[ignore]]
match = "reversediff_compiled"   # substring of the warning text
reason = "why this package does not act on it"
```

A warning containing any entry's `match` moves from `warnings` into
`suppressed`, a vector of `(warning, reason)` named tuples, and is not logged.
Every entry needs a non-empty `reason`, so the decision stays explained.
An entry without one, or a file that is not valid TOML, is an error naming the
file.
A missing file suppresses nothing.
