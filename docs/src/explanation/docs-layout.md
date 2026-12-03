# [Documentation layout](@id docs-layout)

Every package that adopts the kit gets the same documentation skeleton.
The top level follows the four kinds of documentation, then Benchmarks and Development.
A reader who knows one EpiAware package's docs can find their way around another's.
This page is for a maintainer adding pages to a package's docs or moving an older package onto the layout.

## The top-level groups

| Group | Holds | Folder under `docs/src` | Named in `docs_config.jl` by |
|---|---|---|---|
| Home | The README | `index.md` (generated) | — |
| Tutorials | An overview page, then sub-groups | `tutorials/` | `TUTORIALS` |
| How-to guides | Task pages and the FAQ | `how-to/` | `HOW_TO_GUIDES` |
| Explanation | Concept pages | `explanation/` | `EXPLANATION` |
| Reference | API reference, extensions, bibliography | `reference/` | `REFERENCE` |
| Benchmarks | Performance over time, AD comparison, package pages | `benchmarks/` | `BENCHMARK_PAGES` |
| Development | Contributing and extending | `developer/` | `DEVELOPMENT_EXTEND_PAGE` |
| Release notes | The published GitHub releases | `release-notes.md` (generated) | — |

The order is fixed.
A group with no pages is left out, so a small package shows only the groups it fills.
`PACKAGE_SECTIONS` adds whole groups for anything outside the skeleton, after Benchmarks and before Development.

`docs/pages.jl` is managed: `update` regenerates it from `docs/docs_config.jl`.
A package names its pages in the config and the kit owns the labels, the order and the folders.
Each page is named relative to its group's folder, so `"FAQ" => "faq.md"` in `HOW_TO_GUIDES` is `docs/src/how-to/faq.md`.

Reference opens with the generated Public API and Internal API pages, then one Extensions entry per extension the package declares.
The generated API pages stay at `lib/public.md` and `lib/internals.md`, and extension pages at `extensions/`, so their addresses do not change.
Benchmarks opens with the kit's own pages, then the package's.

## Tutorials

Tutorials open with an overview page, `tutorials/index.md`, which the kit seeds as the quickstart.
Each sub-folder of `docs/src/tutorials/` is a sidebar sub-group.
`getting-started/` is always the first; the rest are topics the package names.

```julia
const TUTORIALS_SUBDIR = "tutorials"

const TUTORIALS = [
    "Getting started" => [
        "A first model" => "getting-started/first-model.md",
    ],
    "Transmission" => [
        "Renewal then delay" => "transmission/renewal-then-delay.md",
    ],
]

const HEAVY_TUTORIALS = ["transmission/renewal-then-delay.jl"]
```

Notice that `HEAVY_TUTORIALS` names the Literate `.jl` source, while `TUTORIALS` names the rendered `.md` page.

A tutorial page can be written by hand or generated from a Literate source beside it.
The build finds Literate sources recursively and renders each page next to its source.
Every list that names a tutorial uses its path relative to the tutorials folder: `LIGHT_TUTORIALS`, `HEAVY_TUTORIALS`, `FORCE_STUB_TUTORIALS`, `TUTORIAL_ENVIRONMENTS`, and the `.md` form in `TUTORIAL_STUBS`.
A source in the tutorials folder that no list registers is warned about during the build.
The managed `.gitignore` names each registered tutorial's rendered page, so authored pages in the same folders stay tracked.

## Moving an existing package

`update` never moves or rewrites a package's pages.
A package on the earlier layout, with tutorials in `getting-started/tutorials/` and `PACKAGE_TUTORIALS` or `GETTING_STARTED_FAQ` in its config, keeps building after `update`.
Its regenerated `pages.jl` uses the new top-level groups and names the pages at their current paths.

`update` then warns with what is left to do:

- the files to move, such as `getting-started/index.md` to `tutorials/index.md` and each tutorial into a sub-folder named after its sub-group;
- the `TUTORIALS` and `HOW_TO_GUIDES` to write in place of `PACKAGE_TUTORIALS` and `GETTING_STARTED_FAQ`;
- the tutorial sources to re-key by their new relative paths;
- any `PACKAGE_SECTIONS` whose pages all sit in a standard group's folder, with the constant to move them to.

Move the files, make the edits, and update any links that name the old paths, such as docs URLs in the README and the keys of `INDEX_REWRITES`.
The warning stops once nothing is left to move.

## Checking a package's docs

[`test_docs_layout`](@ref) checks that a package's docs follow the skeleton and that every page in its navigation exists.
It also checks that every Literate source is registered, by its relative path, and that each registered tutorial is in the navigation.
It is opt-in, like the README prose checks: call it from the package's own tests.

```julia
test_docs_layout(pkgdir(MyPackage))
```

Pass the package root, not its `docs/` folder.

[`test_docs_pages_in_sync`](@ref) checks that the managed `docs/pages.jl` matches what `update` would write from the current `docs/docs_config.jl`.
A page added to the config between syncs is otherwise missing from the sidebar until the next sync.
When the check fails, run `EpiAwarePackageTools.update(".")` and commit the regenerated `docs/pages.jl`.
The managed quality testset runs it by default.
A package switches it off with `docs_pages_in_sync = false` in its `qa_config.jl`.
A package-owned `docs/pages.jl`, without the managed header, is skipped.
