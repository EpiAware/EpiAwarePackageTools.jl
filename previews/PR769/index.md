# EpiAwarePackageTools.jl

Set up and check a Julia package's tests, documentation and CI in one call.

## Why EpiAwarePackageTools?
- Adopt the standard CI, documentation build, quality checks, and AD checks into a package in one call, instead of copying and maintaining them by hand.

- Re-apply the managed standard later and see where a package has drifted, with a scheduled workflow that carries each improvement to every adopting package.

- Run Aqua, ExplicitImports, JET, docstring, doctest, and formatting checks, plus AD gradient checks against a ForwardDiff reference, from one test setup.

- Keep every adopting package's documentation site looking and behaving the same, through a thin `docs/make.jl` over a shared Documenter and DocumenterVitepress build.

- Turn benchmark results into a readable PR comment, for packages that opt in to a performance suite.

Package-specific content — the actual distributions, models, or fixtures — stays in each adopting package; the kit only supplies the reusable machinery.

## Quick start

Add EpiAwarePackageTools to a package's test environment, then adopt the standard tooling:

```julia
using EpiAwarePackageTools

scaffold(pkgdir(MyPackage))   # adopt the standard tooling once

# re-apply managed files later, report drift; `update` is `public`,
# not exported, so call it qualified.
EpiAwarePackageTools.update(pkgdir(MyPackage))
```

## Installation

Install it from the General registry:

```julia
pkg> add EpiAwarePackageTools
```

or, equivalently:

```julia
using Pkg
Pkg.add("EpiAwarePackageTools")
```

## Related packages
- [EpiAwareADTools.jl](https://epiawareadtools.epiaware.org/dev/) hosts the org's AD-safety machinery, which the AD gradient checks scaffolded from here exercises across ForwardDiff, ReverseDiff, Enzyme, and Mooncake.

- Every package in the [EpiAware](https://github.com/EpiAware) org adopts this kit for its CI, documentation build, and quality checks, so a change made here reaches all of them through the scheduled template sync.

## Where to learn more
- Want to get started? See the [Getting started](/tutorials/index#getting-started) guide.

- Want to know what `scaffold`/`update` manage versus what stays package-owned? See [Infrastructure and template sync](/explanation/infrastructure#infrastructure).

- Want the full interface? Browse the [Public API](/lib/public#public-api) reference.

- Want to see the code or report a problem? Check out the [GitHub repository](https://github.com/EpiAware/EpiAwarePackageTools.jl).

## Part of the EpiAware ecosystem

EpiAwarePackageTools is part of [EpiAware](https://epiaware.org), a set of composable tools for infectious disease modelling. See the [other packages](https://github.com/EpiAware) in the ecosystem.

## Contributing

We welcome contributions and new contributors! Please open an issue or pull request on [GitHub](https://github.com/EpiAware/EpiAwarePackageTools.jl). This package follows [ColPrac](https://github.com/SciML/ColPrac) and is formatted with [Runic](https://github.com/fredrikekre/Runic.jl).

## How to cite

If you use EpiAwarePackageTools in your work, please cite it. Citation metadata lives in `CITATION.cff` in the repository root, which GitHub renders as a "Cite this repository" button on the [repository page](https://github.com/EpiAware/EpiAwarePackageTools.jl).

## Code of conduct

Please note that the EpiAwarePackageTools project is released with a [Contributor Code of Conduct](https://github.com/EpiAware/.github/blob/main/CODE_OF_CONDUCT.md). By contributing, you agree to abide by its terms.

## License

Released under the [MIT License](https://github.com/EpiAware/EpiAwarePackageTools.jl/blob/main/LICENSE).
