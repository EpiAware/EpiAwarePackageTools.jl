# [Contributing](@id developer-contributing)

This page is for anyone opening an issue or pull request on `EpiAwarePackageTools`.

`EpiAwarePackageTools` follows the EpiAware [contributing guide](https://github.com/EpiAware/.github/blob/main/CONTRIBUTING.md) and [ColPrac](https://github.com/SciML/ColPrac).
Open issues and pull requests on [GitHub](https://github.com/EpiAware/EpiAwarePackageTools.jl).

## What a pull request needs

- One change per pull request.
- Open an issue first for anything bigger than a small fix.
- Tests for the change, as `@testitem`s under `test/`.
- Code formatted with Runic. Run `task format` before you push.
- Docs that follow the [package standards](https://epiawarepackagetools.epiaware.org/stable/reference/standards).
- A passing CI run. The [developer overview](index.md) has the commands to run it locally.

## Managed files

Files with a `MANAGED by EpiAwarePackageTools` header are kept in sync by [EpiAwarePackageTools](https://epiawarepackagetools.epiaware.org).
Template sync reverts local edits to them.
Change them in EpiAwarePackageTools instead.

_This page is kept in sync by EpiAwarePackageTools._
