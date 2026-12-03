# [Getting started](@id getting-started)

EpiAwarePackageTools (*the kit*) is the scaffolding toolkit for EpiAware Julia packages.
It writes and keeps in sync the standard CI, documentation build, quality checks, and AD-gradient harness a package would otherwise copy by hand.
This page is a quickstart for a maintainer adopting the kit.
If your package already uses it, skip to [Keeping a package in sync](#Keeping-a-package-in-sync).
The home page is the full reference.

!!! note "This site is a live example of the generated output"
    This documentation is itself produced by the kit's scaffold.
    The navigation, the VitePress theme, the GitHub-stars widget in the navbar, the API reference, the release-notes page, and the badge table on the home page are all what `scaffold`/`update` write for an adopting package.
    So this site doubles as a reference for what your package's docs will look like once it adopts the kit.
    See [Infrastructure and template sync](@ref infrastructure) for how the generated files are kept current.

## Adopting the kit

We assume your package already has a `Project.toml` and a `src/` module.
Add EpiAwarePackageTools to its test environment, then scaffold once:

```julia
using EpiAwarePackageTools

# Adopt the standard tooling into an existing package.
scaffold(pkgdir(MyPackage))

# A tooling / non-numerical package opts out of the AD infrastructure.
scaffold(pkgdir(MyTooling); ad = false)

# A package hosted outside the EpiAware org names its owner.
scaffold(pkgdir(MyPackage); org = "epiforecasts")
```

Each call writes two kinds of file.
*Managed* files are the standard CI callers, docs build, formatter and coverage config, and QA and AD wiring, and they are overwritten on every sync.
*Package-owned* files are skeletons for your own unit tests, QA config, AD scenarios, `LICENSE` and docs pages, and they are written once and left for you to edit.

`org` sets the owner in every generated repo URL, so a package hosted elsewhere gets its own badge, docs and workflow links.
`scaffold` writes the value into the generated `template-sync.yaml`, which passes it back to `update` on each scheduled sync, so the owner is stated once and holds.

## Keeping a package in sync

`update` re-applies only the managed files and reports what changed.
It is `public`, not exported, so call it qualified:

```julia
EpiAwarePackageTools.update(pkgdir(MyPackage))
```

The name is not exported because a domain package might export its own `update`.
This is the entry point the scheduled template-sync workflow calls, so an improvement made once in the kit reaches every adopting package.
See [Infrastructure and template sync](@ref infrastructure) for the full loop.

## Starting a fresh package

`scaffold_generate` lays down a new package's `Project.toml` and source module, then scaffolds it:

```julia
scaffold_generate("path/to/NewPkg", "NewPkg")
```

The first argument is the new package's directory and the second is its name.

## Learning more

- The home page documents every helper, the managed-versus-package-owned split, and the AD opt-in behaviour in full.
- The [Public API](@ref public-api) lists the public functions (exported and `public`-declared).
- See [Customising your docs](@ref customising) for how to make the seeded pages (this one included) your own.
- Questions or problems?
  Open an issue on the [GitHub repository](https://github.com/EpiAware/EpiAwarePackageTools.jl).
