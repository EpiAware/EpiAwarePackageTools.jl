# Getting started

EpiAwarePackageTools (the kit) writes and keeps in sync the CI, docs build, quality checks and AD-gradient harness for EpiAware Julia packages. This page is a quickstart for a maintainer adopting it. If your package already uses the kit, skip to [Keeping a package in sync](/tutorials/index#Keeping-a-package-in-sync).

>
> The navigation, theme, GitHub-stars widget, API reference, release notes page and home-page badges are what `scaffold` and `update` write for any package. See [Infrastructure and template sync](/explanation/infrastructure#infrastructure) for how they stay current.
>

## Adopting the kit

You need a package with a `Project.toml` and a `src/` module. The `Project.toml` needs an `authors` entry, which the licence and docs are written from. Add EpiAwarePackageTools to its test environment, then scaffold once:

```julia
using EpiAwarePackageTools

scaffold(pkgdir(MyPackage))

# A non-numerical package without AD tests.
scaffold(pkgdir(MyTooling); ad = false)

# A package hosted outside the EpiAware org.
scaffold(pkgdir(MyPackage); org = "epiforecasts")
```

_Managed_ files, such as CI callers, the docs build and QA wiring, are rewritten on every sync. _Package-owned_ files, such as your tests, QA config, AD scenarios, `LICENSE` and docs pages, are written once and then yours to edit.

>
> `org` sets the owner in every generated repo URL, so badges, docs and workflow links point at your repo. `scaffold` writes it into `template-sync.yaml`, which passes it to `update` on each sync.
>

## Keeping a package in sync

`update` rewrites only the managed files and reports what changed. It is `public` but not exported, so that it cannot clash with a package's own `update`:

```julia
EpiAwarePackageTools.update(pkgdir(MyPackage))
```

The scheduled template-sync workflow calls it, so kit changes reach every package. See [Infrastructure and template sync](/explanation/infrastructure#infrastructure).

## Starting a fresh package

`scaffold_generate` writes a new `Project.toml` and module, then scaffolds it:

```julia
scaffold_generate("path/to/NewPkg", "NewPkg")
```

## Learning more
- The home page documents every helper, the managed and package-owned split, and AD opt-in.

- The [Public API](/lib/public#public-api) lists the public functions.

- [Customising your docs](/how-to/customising#customising) covers making the seeded pages your own.

- Report problems on the [GitHub repository](https://github.com/EpiAware/EpiAwarePackageTools.jl).
