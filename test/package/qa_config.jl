# PACKAGE-OWNED — scaffold writes this once and never overwrites it.
#
# QA configuration values the managed `quality.jl` testset reads. Fill in the
# package-specific inputs the shared helpers need; the standard testset logic
# stays in `quality.jl` (managed). Edit freely.

using EpiAwarePackageTools

const QA_CONFIG = (
    # The module under test.
    mod = EpiAwarePackageTools,

    # Path to the isolated JET environment (see test/jet/Project.toml).
    jet_env = joinpath(@__DIR__, "..", "jet"),

    # Path to the isolated formatter environment (see
    # test/formatter/Project.toml). Runs the formatting check in a subprocess
    # pinned to the exact Runic version, rather than whatever version the
    # shared test environment resolves on the CI Julia in use (#321).
    formatter_env = joinpath(@__DIR__, "..", "formatter"),

    # Per-check Aqua relaxations, e.g. (; ambiguities = false). Empty = all on.
    aqua = (;),

    # ExplicitImports `ignore`: symbols an extension legitimately imports
    # non-publicly. Tuple of Symbols, e.g. (:_internal_helper,).
    ei_ignore = (),

    # Docstring `crossref_ignore`: upstream names docstrings link to via
    # `[`name`](@ref)`, e.g. (:pdf, :cdf, :logpdf).
    crossref_ignore = (),

    # Extra docstring-format options. The kit's exported helpers are
    # reference-style API docs whose examples need external fixtures (a target
    # package, an AD registry, a temp dir) to run, so the sectioned
    # `# Arguments` / `# Keyword Arguments` and runnable `@example`
    # requirements are relaxed here; field docs, signatures, and
    # cross-references are still enforced.
    docstring = (; require_arg_sections = false, require_examples = false),

    # README section-structure check. `path` is the package root (its
    # README.md). Override `required`/`order` to extend or relax the standard
    # section set, e.g.
    #   (; required = vcat(
    #       EpiAwarePackageTools.STANDARD_README_SECTIONS, [("Benchmarks",)]))
    # Empty `(;)` uses the standard structure in standard order.
    #
    # The README wording checks (`test_readme_placeholders`,
    # `test_readme_prose`, `test_readme_bullets`) run by default. Switch one
    # off deliberately, with a comment saying why, by adding
    # `placeholders = false`, `prose = false` or `bullets = false` here.
    readme = (; path = joinpath(@__DIR__, "..", "..")),

    # Documentation prose check (`test_docs_prose`). The AD docs use "harness"
    # as the name of the shared test harness, so it is allowed here. The two
    # ignored pages describe how an adopter's older files behave, and the
    # kit's own docstrings are not held to the prose rules.
    docs = (;
        banned = filter(
            !=("harness"), EpiAwarePackageTools.BANNED_README_WORDS
        ),
        ignore = [
            "docs/src/how-to/benchmarking.md",
            "docs/src/explanation/infrastructure.md",
        ],
        source_dirs = (),
    ),

    # The kit writes about issue references and older adopters in its own
    # tests and templates, so only its source is held to this check.
    history = (; dirs = ("src", "ext")),

    # Whether to check the managed docs/pages.jl is current with
    # docs/docs_config.jl (`test_docs_pages_in_sync`). On by default; set
    # `false`, with a comment saying why, to switch it off.
    docs_pages_in_sync = true,

    # Package extensions to ambiguity-check. Each entry:
    #   (; name = :MyPkgSomeTriggerExt,
    #      triggers = ("SomeTrigger",),       # packages to load first
    #      prefixes = ("MyPkg", "SomeTrigger"),
    #      expect_phantoms = false,    # true if a third party adds phantoms
    #      broken = false)             # true to quarantine a known ambiguity
    extensions = (),
)
