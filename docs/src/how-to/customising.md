# [Customising your docs](@id customising)

`scaffold` seeds a starting set of docs source pages once; after that they belong to the adopting package, not to the kit.
This page explains which files are yours to rewrite and where to start.
It is for a maintainer whose package has already been scaffolded.

## What's package-owned here

`update` never rewrites these, no matter how many times it runs:

- `tutorials/index.md`: the Tutorials overview, the quickstart a new user lands on first.
- Any further page added under `docs/src/`.
- `docs/docs_config.jl`: where the package names its pages for the navigation; see [Documentation layout](@ref docs-layout).
- The README body.
  The badge block and the standard sections between their managed markers are rewritten on sync, and everything else is package-owned.
- `CITATION.cff`: your citation metadata (authors, DOI, version).
  Seeded once so GitHub renders a "Cite this repository" widget, then never rewritten; edit it as the package is released.
- `docs/src/extensions/*.md`: one page per package extension, seeded from the `[extensions]` your `Project.toml` declared at scaffold time.
  See [Documenting extensions](@ref documenting-extensions) below.

See [Infrastructure and template sync](@ref infrastructure) for the full managed-versus-package-owned breakdown.

## Making it your own

- Replace the seeded quickstart in `tutorials/index.md` with the package's real installation steps and a runnable first example.
- Add new pages in the folder of the group they belong to (tutorials, how-to guides, explanation, reference), then name them in `docs/docs_config.jl`; `update` writes them into `docs/pages.jl`.
- Order the pages within a group as you list them; the kit owns the order of the groups themselves.

The kit's own copies of these pages are the worked example.
This site is a real adopter of the scaffold, seeded once and then hand-edited the same way any adopting package's docs would be.

## [Documenting extensions](@id documenting-extensions)

A package that declares `[extensions]` gets an `Extensions` group in its nav when it is scaffolded, one entry per extension, each pointing at a seeded page under `docs/src/extensions/`.
The entry is labelled with the weakdep that triggers the extension, so a reader sees `Plots`, not `MyPackagePlotsExt`.

Each page is yours: write what the extension adds and what a reader has to load to get it.
The public-API block is seeded inert, shown as a code sample rather than run, because an extension module exists only once its weakdeps are loaded.
A live `@autodocs` block would fail the docs build of a package whose docs environment does not carry them.
To turn it on, add the weakdep to `docs/Project.toml` and replace the outer block with the one inside it.
The docs build loads every trigger package the docs environment carries and adds the extension modules to Documenter, so their docstrings resolve.
A trigger the environment lacks is skipped with a warning.

To get one `docs/src/extensions.md` page with a section per extension, set `const EXTENSIONS_SINGLE_PAGE = true` in `docs/docs_config.jl`.
It defaults to `false`, one page per extension.

The `Extensions` group sits under Reference.
`update` rewrites it from the current `[extensions]` on every sync, so an extension added after scaffolding gets its nav entry; only `scaffold` seeds the page itself.
A build drops any `Extensions` entry whose page is missing, so a nav never carries a dangling link, and the group disappears entirely once nothing is left in it.

## [Tutorials with their own environment](@id tutorial-environments)

Every tutorial resolves against the shared `docs/` environment by default.
Some cannot.
A dependency may cap a shared package below the version your own extension needs, leaving the two unable to co-resolve at all.

`TUTORIAL_ENVIRONMENTS` in `docs/docs_config.jl` opts one heavy tutorial out, as a `"dir/file.jl" => "environment/dir"` pair keyed by the tutorial's path relative to the tutorials folder.
The directory is relative to `docs/` unless absolute, and the tutorial's subprocess resolves against it instead.

Put it under `environments/`, so `docs/environments/my-tutorial/` on disk.
Give each tutorial that needs one its own, so two tutorials can hold incompatible versions without either having to bend.
Each resolves standalone rather than joining the root `[workspace]`, which is also why the managed Dependabot config watches that path specifically.
An environment elsewhere still builds, but nothing will ever update its dependencies.

That environment is yours, like `docs/Project.toml` is.
The kit never writes it.
Create the directory with a `Project.toml` declaring the tutorial's dependencies plus `Literate`, and a `[sources]` entry pointing at the package root so `using` your package resolves:

```toml
[deps]
Literate = "98b081ad-f1c9-55d3-8b20-4c87d4299306"

[sources]
MyPackage = {path = "../.."}
```

The `[sources]` entry is what lets the tutorial's `using MyPackage` load the local checkout.

The build instantiates it before the tutorial runs.
A missing directory, a `Project.toml` without `Literate`, or one that will not resolve fails the build with a message naming the environment.
It does not fall back to the shared environment: a page that quietly becomes its stub shows the reader a fast-build notice where the content should be.

Reach for this only when a dependency genuinely cannot co-resolve.
Everything else belongs in `docs/Project.toml`, and a tutorial listed here pays for a second environment to resolve and precompile on every build.

## [Running heavy tutorials in parallel](@id parallel-tutorials)

Heavy tutorials run one after another by default.
Nothing orders them: each runs in its own subprocess against its own project, with no shared state.
A package with several of them can therefore run them at once.

`HEAVY_TUTORIAL_WORKERS` in `docs/docs_config.jl` sets how many execute concurrently.
It defaults to `1`, which runs them one at a time.

The default stays serial because memory, not cores, is what bounds a sampling tutorial.
Two concurrent Turing subprocesses can each hold several GB, and a runner that runs out of memory kills the build outright.
Whether that is affordable depends on the package's own tutorials, so it is a per-package choice rather than an ecosystem-wide one.

The thread budget is divided, not multiplied.
Each worker is launched with `JULIA_NUM_THREADS ÷ workers` threads, at least one, so two workers on a four-core runner get two threads each rather than four apiece.
Total demand stays what a serial build already asked for.
This trades parallelism within a tutorial (chains under `MCMCThreads()`) for parallelism between tutorials, so it wins when there are more tutorials than there are chains to spread across the cores.

Output stays attributable.
Under a parallel build each tutorial's output is captured and printed as a single block when it finishes, headed by the tutorial's name, rather than interleaved with whatever else was sampling at the time.
A failure does not cancel its siblings, and every failure is named at the end, so one broken tutorial cannot hide another.

Raise it when the docs build is running long against a CI time limit, and watch memory before going above `2` on a standard runner.

## What stays managed

- `docs/make.jl`, the thin caller into the kit's build logic.
- `docs/pages.jl`, the navigation tree, regenerated from `docs/docs_config.jl`.
- The VitePress theme, config, and components under `docs/src/.vitepress/` and `docs/src/components/`.
- The API reference pages, generated fresh from the module's docstrings on every build rather than stored as source.
- The README standard sections (Contributing, How to cite, Code of conduct) between the `standard-sections` markers, so their wording stays consistent across adopters.
  Put package-specific prose outside the markers, and your citation details in `CITATION.cff`.

Editing a managed file directly works until the next `update` or template-sync run reverts it.
Put customisation in the package-owned files above instead.
If a package genuinely has to own a managed file, add an `EPIAWARE_MANAGED_OVERRIDE` comment to it and the sync preserves it; see [Infrastructure and template sync](@ref infrastructure).
