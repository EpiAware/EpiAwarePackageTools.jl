# [Test infrastructure](@id test-infrastructure)

The kit scaffolds a complete test setup so every adopting package runs the same checks the same way.
This page describes what it writes, how the pieces fit together, and how to run and configure them.
It is for a maintainer who needs to run, configure or debug a package's tests.
See [Infrastructure and template sync](@ref infrastructure) for the managed-versus-package-owned split that governs which of these files a sync rewrites, and [Package standards](@ref standards) for the standards these checks hold a package to (and the ones no check covers).

## The test tree

`scaffold` lays down a `test/` tree with a clear split between the standard harness and your own tests.

- `test/runtests.jl` (package-owned) is the entry point.
  It discovers `@testitem`s with TestItemRunner and runs them.
- `test/package/quality.jl` (managed) holds the standard quality testset.
- `test/package/qa_config.jl` (package-owned) supplies the package-specific inputs the quality testset needs.
- `test/jet/` and `test/formatter/` (managed runners, package-owned config) are isolated environments for the JET and Runic checks.
- `test/Project.toml` (package-owned) is the test environment, seeded with the dependencies the shared helpers need.

Your package's own unit tests live alongside these as further `@testitem`s anywhere under `test/`.

## TestItemRunner and `@testitem`

Tests are written as `@testitem` blocks rather than a nested tree of `include`d files.
Each item is an isolated unit that TestItemRunner discovers by walking the test directory, so there is no central file listing every test to keep up to date.
Items carry tags, and the runner selects which to run by filtering on those tags.

`test/runtests.jl` uses this to expose a few run modes through test arguments.

- No argument runs every item except the AD-tagged ones (see [AD tooling](@ref ad-tooling)).
- `skip_quality` skips the `:quality`-tagged items for fast local iteration.
- `quality_only` runs only the quality testset.
- `readme_only` runs only `:readme`-tagged items.

Discovery is scoped by the managed `JuliaTestItems.toml` at the package root, which selects `test/**` and nothing else.
A nested worktree checked out under the repo therefore contributes no test items, and no `@testsnippet` of its own.
That matters because snippets register globally by name with last-write-wins, so a stale copy would otherwise shadow the real one, and an item-level filter cannot help: it runs after discovery and never sees snippets.

The VS Code extension reads the same file, so the tests the editor lists and the tests `Pkg.test` runs are the same set.

## The quality testset

`test/package/quality.jl` routes every generic quality check through the shared `EpiAwarePackageTools` helpers, so a package gets the whole set without reimplementing any of it.
Each check is a `:quality`-tagged `@testitem`.

- Aqua ([`test_aqua`](@ref)) for method ambiguities, unbound type parameters, stale dependencies, and other common package defects.
- ExplicitImports ([`test_explicit_imports`](@ref)) so every used name is explicitly imported rather than pulled in implicitly.
- Import centralisation ([`test_import_centralisation`](@ref)) so `using` and `import` statements sit in the module file rather than scattered across sources.
- Docstring format ([`test_docstring_format`](@ref)) for the standard docstring conventions.
- README sections ([`test_readme_sections`](@ref)) so the standard README structure stays intact.
- Docs navigation ([`test_docs_pages_in_sync`](@ref)) so the managed `docs/pages.jl` matches `docs/docs_config.jl`.
  Switch it off with `docs_pages_in_sync = false` in `qa_config.jl`.
- Doctests ([`test_doctest`](@ref)) so the examples in docstrings still run.
- Formatting ([`test_formatting`](@ref)) so the source matches the pinned formatter.
- Linting with JET ([`test_linting`](@ref)) for static analysis.
- Extension ambiguities ([`test_ext_ambiguities`](@ref)) for packages that ship extensions.

The check logic is managed and stays in `quality.jl`.
Everything a check needs that is specific to your package lives in the package-owned `qa_config.jl` as a `QA_CONFIG` named tuple, so you tune the checks without editing the managed file.
`QA_CONFIG` carries the module under test, the JET and formatter environment paths, per-check Aqua relaxations, ExplicitImports ignore lists, docstring cross-reference ignores, the README requirements, and the list of extensions to ambiguity-check.

## README wording checks

Three README checks encode the overview-page design standard.
The managed quality testset runs all three by default.
A package that cannot meet one yet switches it off in the `readme` field of its `qa_config.jl`.
The flag is a visible, reviewable decision, so say why in a comment next to it.

```julia
readme = (;
    path = joinpath(@__DIR__, "..", ".."),
    # The Why section is a feature inventory pending a rewrite.
    bullets = false,
)
```

Notice the comment above the flag: it records why the check is off.

The flags are `placeholders`, `prose` and `bullets`, each `true` when omitted.
An older `qa_config.jl` with no flags gets all three checks.
A freshly scaffolded README fails the placeholders check until its placeholder text is filled in.
That is intended.
The seeded skeleton already passes the bullets and prose checks.

- Placeholders ([`test_readme_placeholders`](@ref)) fails when a README still carries the scaffold's unfilled placeholder text.
  The patterns come from the seeded skeleton itself, so a placeholder added to the scaffold is checked for without a change here.
- Prose ([`test_readme_prose`](@ref)) fails on the banned-word list ([`BANNED_README_WORDS`](@ref)) and on sentences over a configurable length.
  Only prose is read: code fences, tables, inline code, and link URLs are skipped, so a banned word in an identifier or a URL is not a failure.
- Why-section bullets ([`test_readme_bullets`](@ref)) fails on a bullet that opens with a bold label and a colon, on a bullet count outside 3-6, and on a bullet running to more than one sentence.
  A bold label and a colon marks a feature inventory rather than a reason to use the package.

A package can also call the checks from its own tests, for example to pass a non-default `banned` list.

## Eager option validation

Any function that accepts a set of *named options* should validate them eagerly.
Named options include keyword arguments, a scenario or backend registry, and a set of sweep axes.
On an unrecognised name, the function should raise an error that names every offending key and lists the valid set.
An option name that is silently ignored is a latent bug: a caller believes they set a value when they did not, and the mistake surfaces late, if at all, as a wrong result far from its cause.
The worst case is a sweep axis, where a mistyped name can send a whole run down the wrong path and only become visible deep inside it.

The reference implementation is `scaffold`'s own licence check (`EpiAwarePackageTools.SUPPORTED_LICENSES`, checked by the internal `_validate_license`):

```julia
license in SUPPORTED_LICENSES || error(
    "unsupported license $(repr(license)); choose one of " *
    join(repr.(SUPPORTED_LICENSES), ", "))
```

The error names the bad value and lists every valid one, so the caller can fix the call from the message alone.

Follow the same shape for every option-accepting entry point: name the offending value with `repr`, list the valid set the same way, and, where a plausible-looking option is deliberately excluded, explain why in a parenthetical (e.g. `` `:legacy_mode` is intentionally excluded; use `:mode` instead` ``).

[`test_option_validation`](@ref) enforces this by fuzzing a validating function.
It feeds `f` a run of random names outside the valid set and asserts each call raises an error naming the offending value and listing every valid entry.
A package inherits the check by pointing it at each option-accepting entry point rather than auditing by hand.

```julia
test_option_validation(k -> configure(; Dict(k => true)...), VALID_KEYS)
```

The closure turns each fuzzed name into a keyword call, so the same check fits any function that takes keywords.

Wire this into your own quality testset (or any `@testitem`) once per option-accepting entry point; it is not part of the generic checks in `test/package/quality.jl` above, since each entry point needs its own wrapper.

## Isolated JET and formatter environments

JET and Runic each pin their own version of JuliaSyntax, and those pins clash with each other and with the main test dependencies.
The kit therefore runs each in its own environment under `test/jet/` and `test/formatter/`, invoked as a subprocess by the quality testset.

The formatter check reports any file under `src`, `test`, `docs`, `benchmark`, or `ext` that is not formatted, without modifying it.
Runic is unconfigurable, so there is one canonical style and no per-package config file.
See [Package standards](@ref standards).
The kit holds Runic to a floor rather than an exact pin, in the pre-commit hook, the test environment and the formatter environment alike.
The floor names the release whose style the managed trees carry, so every environment resolves the newest Runic at or above it, and a Runic release that changes layout moves the floor together with the reformat.
The JET runner fails on any static-analysis report by default.
A package whose public surface is DynamicPPL `@model` functions can drop a package-owned `test/jet/jet_config.jl` defining a `JET_REPORT_FILTER` predicate to suppress the spurious reports the tilde macro produces; `dynamicppl_model_filter` is the ready-made filter for that case.

## Running the tests

From a Julia session, `Pkg.test()` runs the full suite.
The scaffolded `Taskfile.yml` wraps the common modes.

- `task test` runs the full suite including quality and AD gradient tests.
- `task test-fast` skips the quality checks for development.
- `task test-quality` runs only the quality checks.
- `task test-jet` and `task test-formatting` run those checks in their isolated environments.

The formatter gate also runs in CI through the managed `pre-commit.yaml` workflow, pinned to the same formatter version as the local pre-commit hook and the isolated formatter environment so a local format and CI never disagree.

## Running only what you need, and running slices at once

Reach for a filter (see "TestItemRunner and `@testitem`" above) instead of the full suite when you only care about one part of it.
`skip_quality` and `quality_only` cover the two halves the Taskfile already names; run any other tag combination directly:

```julia
Pkg.test(test_args=["readme_only"])
```

This runs only the `:readme`-tagged items.

Each mode is an independent, single-process run.
This kit's runner does not itself run test items concurrently within one process.
Nothing stops you starting several at once and letting your machine's cores do the rest.
`task test-parallel` does exactly this for the two built-in halves, using Task's own `deps:`, which runs listed tasks concurrently by default:

```yaml
test-parallel:
  desc: Run test-fast and test-quality concurrently (faster local iteration)
  deps: [test-fast, test-quality]
```

The two tasks under `deps:` start together, and `test-parallel` finishes when both have.

The same pattern extends to any filter combination Task doesn't name for you: background two `julia --project=. -e 'Pkg.test(test_args=[...])'` invocations and wait on both.
There is nothing to reconcile between them.
Each is a fully separate process and test report.
A package with a slow README or tutorial suite might, for example, run `skip_quality` and `readme_only` side by side rather than adding a third named task for a combination only one package needs.
