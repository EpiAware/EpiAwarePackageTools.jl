# Auditing compat bounds

A workspace shares one manifest between the package, `test/` and `docs/`. That hides two problems from the usual tooling.
- A dependency can resolve below the highest version its compat permits, because another workspace member or a package in the manifest caps it. The compat already admits the newer version, so Dependabot never opens a pull request.

- A workspace member can declare a higher floor than the package. The shared resolve takes the tightest floor, so the downgrade-compat job never tests the package's declared floor.

[`compat_audit`](/lib/public#EpiAwarePackageTools.compat_audit) reports both.

## Running the audit

Instantiate the package first, so the shared manifest exists, and update the registry for an up-to-date answer.

```julia
using Pkg
Pkg.Registry.update()
Pkg.instantiate()

using EpiAwarePackageTools
compat_audit(".")
```

The report lists each dependency that resolves below its compat, with what holds it back. A holder is one of the following.
- A workspace member whose own compat excludes the newer version.

- A package in the manifest whose registered compat excludes it.

- A dependency of the newer version that the manifest resolves outside its compat.

- The manifest's Julia version, when the newer version needs a later Julia.

When the audit finds no holder, `Pkg.update()` will often lift the dependency. A stale manifest, one that no longer satisfies a compat entry, is reported as such. Run `Pkg.resolve()` and audit again.

The report then lists each floor a workspace member raises above the package's.

## Acting on the report

A holder that is a docs-only or test-only dependency is often the easiest fix. It can hold the whole workspace a breaking version behind on a source dependency. A holder elsewhere in the ecosystem is usually not actionable locally, and is worth noting and leaving.

For a raised floor, either lower the member's floor to the package's, or raise the package's floor to match, so the downgrade-compat job tests what users install.

The result is a [`CompatAudit`](/lib/public#EpiAwarePackageTools.CompatAudit), so a script can act on its `held_back` and `raised_floors` fields. `isempty` on it is `true` when there is nothing to report.
