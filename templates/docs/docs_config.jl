# PACKAGE-OWNED — scaffold writes this once and never overwrites it.
#
# Package-specific configuration read by the managed `make.jl`: the
# Literate.jl tutorial pipeline, README/index link rewrites, and linkcheck
# ignore list. Defaults below build a site with no tutorials, so a fresh
# package needs no edits here; fill these in as the docs grow.

# Tutorial source `.jl` files (Literate scripts), named by their path
# relative to `TUTORIALS_SUBDIR`, e.g. `"getting-started/first-fit.jl"`. Each
# renders to a `.md` next to its source. Every keyed list below
# (`TUTORIAL_STUBS`, `FORCE_STUB_TUTORIALS`, `TUTORIAL_ENVIRONMENTS`) uses the
# same relative path. Light tutorials emit `@example` blocks Documenter runs
# in-process; keep cheap tutorials here.
const LIGHT_TUTORIALS = String[]

# Heavy tutorials (live MCMC fits, multi-backend AD, plotting) each run once
# in a fresh subprocess so native/memory state cannot accumulate. The
# kit-managed AD-comparison page is registered in `HEAVY_BENCHMARKS` below
# instead, so this list starts empty and is yours to fill.
const HEAVY_TUTORIALS = String[]

# Where tutorial `.jl` sources and rendered `.md` pages live, relative to
# `docs/src`. The standard is `"tutorials"`; tutorials sit in its sub-folders.
const TUTORIALS_SUBDIR = "tutorials"

# Fast-build stubs (`--skip-notebooks`): `"dir/file.md" => "# Heading"`
# pairs, keyed by the rendered page's path relative to `TUTORIALS_SUBDIR`.
# Preserve the tutorial's `@id` in the heading (e.g. `"# [Title](@id
# my-anchor)"`) so cross-references still resolve in a fast build.
const TUTORIAL_STUBS = Pair{String, String}[]

# Heavy tutorials that always render from their `TUTORIAL_STUBS` heading and
# never execute, independent of `--skip-notebooks` — the escape hatch for a
# tutorial with its own problem (e.g. a model that never terminates). Leave
# empty; every heavy tutorial without such a problem should execute. Shared
# with the `docs/src/benchmarks/` pipeline below, so `ad-comparison.jl` is
# parked by naming it here too.
const FORCE_STUB_TUTORIALS = String[]

# Heavy tutorials that build against their own environment instead of the
# shared `docs/` one, as `"dir/file.jl" => "environment/dir"` pairs keyed by
# the source's path relative to `TUTORIALS_SUBDIR`. The directory
# is relative to `docs/` unless absolute. The escape hatch for a dependency
# that cannot co-resolve with the rest of the docs environment, e.g. one
# capping a shared dependency below the version this package's own extension
# needs; everything else belongs in `docs/Project.toml`.
#
# The environment is package-owned: the kit never writes it, exactly as it
# never writes `docs/Project.toml`. Create the directory with a
# `Project.toml` declaring the tutorial's dependencies plus `Literate` (the
# tutorial runs in a subprocess resolving against that environment alone),
# and a `[sources]` entry pointing at the package root so `using` this
# package resolves. It is instantiated before the tutorial runs, and a
# missing or incomplete one fails the build rather than quietly stubbing the
# page. Shared with the `docs/src/benchmarks/` pipeline below, matched by
# source file name.
#
# One environment per tutorial that needs one, under `environments/` (so
# `"environments/my-tutorial"` here, `docs/environments/my-tutorial/` on
# disk). Each resolves on its own manifest, so two tutorials wanting
# incompatible versions simply get one environment each. The managed
# Dependabot config watches that path and nowhere else: an environment
# elsewhere still builds, but its dependencies are never updated.
const TUTORIAL_ENVIRONMENTS = Pair{String, String}[]

# How many heavy tutorials execute at once, each still in its own subprocess.
# `1` runs them one after another, which is the right default: memory rather
# than cores is what bounds a sampling tutorial, and two concurrent Turing
# subprocesses can each hold several GB.
#
# Raise it when this package has several heavy tutorials and its docs build
# is running long — the tutorials have no ordering between them, so the wall
# clock falls close to linearly. The thread budget is divided, not
# multiplied: each worker is launched with `JULIA_NUM_THREADS ÷ workers`
# threads (at least one), so `2` on a 4-core runner gives two tutorials two
# threads each rather than four apiece. Chains within a tutorial then get
# fewer threads, so this trades intra-tutorial parallelism for
# inter-tutorial parallelism. It wins when there are more tutorials than
# there are chains to spread over.
#
# Watch memory before raising it above 2 on a standard CI runner. Under a
# parallel build each tutorial's output is printed as one block when it
# finishes, and every failure is named at the end.
const HEAVY_TUTORIAL_WORKERS = 1

# The `docs/src/benchmarks/` Literate pipeline: its own heavy list and stubs,
# mirroring `HEAVY_TUTORIALS`/`TUTORIAL_STUBS` above but rooted at
# `docs/src/benchmarks`, so a benchmark report gets its own top-level
# "Benchmarks" nav group rather than reading as a how-to under Tutorials. The
# `ad-comparison.jl` entry is seeded when scaffolded with `ad = true`: the
# page itself is kit-managed; only this registration is package-owned.
const HEAVY_BENCHMARKS = String[{{AD_HEAVY_BENCHMARKS}}]

# Fast-build stubs for `HEAVY_BENCHMARKS`, same convention as
# `TUTORIAL_STUBS`.
const BENCHMARK_STUBS = Pair{String, String}[{{AD_BENCHMARK_STUBS}}]

# Where the AD-comparison page finds the gradient numbers this package's
# benchmark run published, relative to `docs/` unless absolute. It is a
# benchmark results file, or a directory of them, in which case `latest.json`
# wins and otherwise the most recently written file does.
#
# `nothing` (the default) needs no change for the usual case. The build then
# reads the results `benchmark-history.yaml` deploys to the `benchmarks`
# branch under `history/results/`, and measures every (backend, scenario) pair
# itself only where that branch carries no gradient numbers. Measuring live is
# fine for a small registry and stops fitting in a CI job for a large one.
#
# The numbers come from the `"AD gradients"` group of `benchmark/benchmarks.jl`,
# the same group the pull request benchmark comment folds into its AD matrix, so
# one suite definition feeds both. Set this to name a different location, e.g. a
# results directory a workflow put on disk. The `AD_BENCHMARK_RESULTS`
# environment variable overrides it, so CI can name the location without this
# file changing.
#
# Named either way, the page never measures live: a build with no results
# renders with a note saying the numbers are not available, and a build whose
# run covered only some backends renders those and names the rest.
const AD_BENCHMARK_RESULTS = nothing

# The benchmark tier whose published results the AD comparison page reads from
# the `benchmarks` branch, when `AD_BENCHMARK_RESULTS` is `nothing`. `nothing`
# reads the tier every push times. Name an extra tier from the
# `benchmark_history_tiers` scaffold option, e.g. `"full"`, to read the grid
# the history workflow times on its schedule.
const AD_BENCHMARK_TIER = nothing

# Whether this package advertises itself as part of the EpiAware ecosystem: a
# "Part of the EpiAware ecosystem" README section, and the EpiAware logo + org
# links in the docs footer. Opt-in, off by default (the kit also scaffolds
# non-org packages). Set `true` in an EpiAware org package.
const ORG_BRANDING = false

# Whether a package with `[extensions]` gets one "Extensions" page
# (`docs/src/extensions.md`, a section per extension) rather than one page per
# extension under `docs/src/extensions/`. Opt-in; `false` keeps a page each.
# The pages are package-owned and seeded once, so switching later leaves the
# old pages in place for you to move or delete.
const EXTENSIONS_SINGLE_PAGE = false

# Whether `update` adds each extension's trigger packages to
# `docs/Project.toml`, so the seeded extension pages can render the extension's
# docstrings. Set `false` to keep heavy triggers out of the docs environment;
# the seeded pages then carry an inert `@autodocs` block to switch on by hand.
const EXTENSION_TRIGGERS_IN_DOCS = true

# Trigger packages `update` leaves out of `docs/Project.toml`, by name, for a
# trigger whose `[compat]` conflicts with another docs dependency. The other
# triggers are still added. The extension's seeded page then carries an inert
# `@autodocs` block, unless you add the trigger to `docs/Project.toml` yourself.
const EXTENSION_TRIGGERS_NOT_IN_DOCS = String[]

# Regexes for URLs to skip during the (full-build) linkcheck, e.g. a page
# published by a separate workflow that is not yet live.
const LINKCHECK_IGNORE = Regex[]

# README -> index.md link rewrites: `from => to` pairs applied line by line,
# e.g. rewriting an absolute docs URL to an in-site `@ref`.
const INDEX_REWRITES = Pair{String, String}[]

# Whether README ```julia blocks become runnable `@example readme` blocks on
# the home page. Keep `true` for real, runnable examples; set `false` when
# they are illustrative (placeholder names) and must not execute.
const README_EXECUTE = true

# README headings whose whole section (heading + body, to the next heading of
# the same or higher level) is dropped from the home page. The managed badge
# block is always stripped via its `<!-- badges:start/end -->` markers; this
# list is the package-owned hook for omitting any other named section. Leave
# empty to keep the whole README.
const INDEX_STRIP_SECTIONS = String[]

# Whether the build generates the benchmark page
# (`src/benchmarks/over-time.md`): the package-owned `docs/benchmarks.md`
# prose hook plus a summary table, trend plot, and one section per suite,
# rendered from the `benchmarks` branch timeline. Defaults to the
# `benchmarks` scaffold flag; `false` drops the page and its `pages.jl` nav
# entry. The trend plot needs `Plots` in `docs/Project.toml` (lazily loaded;
# degrades to a table-only page with an `@info` note when absent).
const BENCHMARK_PAGE = {{BENCHMARK_PAGE}}

# Headline benchmark suites to keep on the performance-history page. A suite
# is the first `/`-segment of a benchmark's name (e.g. "AD gradients" in
# "AD gradients/Convolved Normal+Normal/ForwardDiff"). Empty keeps every
# suite; name a few when the full list makes the page too long.
const HISTORY_SUITES = String[]

# How many of the most-recent revisions (columns) to show in the overall
# summary and history ratio table. The published `table.md` can carry every
# benchmarked release; this caps the rendered table (and trend plot) so it
# stays readable. Columns are relabelled with commit dates.
const HISTORY_COMMITS = 5

# Ratio (median benchmark value at the most recent shown revision, over its
# value at the oldest shown revision) at or above which a suite's `Status`
# flags "⚠ reg". 1.1 == a 10% increase counts as a regression; raise for a
# noisier suite, lower for a stricter one. Must be > 1.0, or a suite with no
# change (or an improvement) would flag.
const HISTORY_REGRESSION_THRESHOLD = 1.1

# --- docs/pages.jl: the documentation skeleton ------------------------------
#
# `docs/pages.jl` is MANAGED: `scaffold`/`update` regenerate it on every run.
# The kit owns the top-level groups and their order: Home, Tutorials, How-to
# guides, Explanation, Reference, Benchmarks, PACKAGE_SECTIONS below,
# Development and Release notes. A group with no pages is left out. Name the
# package's pages here instead of editing `pages.jl`, each as a
# `"Title" => "page.md"` pair relative to its group's folder under
# `docs/src`, or a `"Title" => [...]` sub-group of them. All are optional.

# Tutorials, under `TUTORIALS_SUBDIR` (`docs/src/tutorials/`). The overview,
# `tutorials/index.md`, comes first, then these sub-groups, one per
# sub-folder, e.g.
# `"Getting started" => ["First fit" => "getting-started/first-fit.md"]`.
# The getting-started sub-group is always placed first. A Literate page is
# named by its rendered `.md`, and its source is registered above by the same
# relative path (`"getting-started/first-fit.jl"`).
const TUTORIALS = Pair{String, Any}[]

# How-to guides: task pages and the FAQ, under `docs/src/how-to/`.
const HOW_TO_GUIDES = Pair{String, Any}[]

# Explanation: concept pages, under `docs/src/explanation/`.
const EXPLANATION = Pair{String, Any}[]

# Reference pages after the generated API pages and Extensions, under
# `docs/src/reference/`. A `docs/src/refs.bib` adds the generated
# "References" page at the foot of the group, so it is not named here.
const REFERENCE = Pair{String, Any}[]

# Benchmark pages after the kit's own, under `docs/src/benchmarks/`.
const BENCHMARK_PAGES = Pair{String, Any}[]

# Whole extra top-level groups for anything outside the skeleton, as
# `"Title" => content` pairs naming pages relative to `docs/src`. Placed after
# Benchmarks and before Development, in list order.
const PACKAGE_SECTIONS = Pair{String, Any}[]

# The managed "Development" group is always there: Overview
# (`developer/index.md`, seeded once and then yours), Contributing and
# Release process (`developer/contributing.md` and
# `developer/release-process.md`, re-rendered by the kit on every sync). Set
# this to add one page of the package's own after Contributing, e.g.
# `"Adding a workaround" => "developer/adding-a-tool.md"`, relative to
# `docs/src`. A `developer/faq.md` you write is listed last.
const DEVELOPMENT_EXTEND_PAGE = nothing

# The managed developer pages this package writes itself, by file name under
# `docs/src/developer/`, e.g. `["contributing.md"]` to set its own
# contributing guide or AI policy, in or outside EpiAware. A listed page is
# seeded once if missing and then never re-rendered.
const DEVELOPMENT_OWNED_PAGES = String[]
