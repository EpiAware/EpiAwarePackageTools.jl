# Scaffolder for the standard EpiAware package tooling. Writes/updates the
# shipped configuration and test infrastructure into a package so it adopts
# (and stays in sync with) the kit in one call. The templates live in
# `templates/` and are the single source of truth.
#
# Each template is either managed (re-applied on update, overwritten to remove
# drift) or package-owned (a skeleton written once and never touched again).
# `scaffold` adopts; `update` re-applies only the managed files. Both return a
# manifest of what was created, updated, preserved or removed.
#
# No person, org or repository name is baked into a template. Every such value
# is a `{{PLACEHOLDER}}` filled from `scaffold`/`update` inputs, which default
# to the target's `Project.toml` and an org default, and are overridable.

# A template entry. `src` is the path under `templates/`; `dest` the path under
# the target package root (usually equal). `managed = true` means standard
# infra (overwritten on update); `false` a package-owned skeleton (write once).
# `substitute = true` runs placeholder substitution on copy.
#
# `ad` gates a template on the `ad` flag, so a numerical package opts into the
# AD CI caller and test harness while a tooling package opts out: `:always`,
# `:ad_only` (`ad = true`), or `:noad_only` (`ad = false`). A file whose
# content depends on AD ships as an `:ad_only` + `:noad_only` pair writing to
# the same `dest`, so exactly one is emitted.
#
# `bench` mirrors that for the opt-in `benchmarks` flag: `:always` or
# `:bench_only`.
#
# `authorship` gates a template on the `authorship_labels` flag (on by
# default): `:always` or `:authorship_only`.
struct Template
    src::String
    dest::String
    managed::Bool
    substitute::Bool
    ad::Symbol
    bench::Symbol
    authorship::Symbol
end

# Convenience constructor: most templates are AD- and benchmark-agnostic.
function Template(src, dest, managed, substitute)
    return Template(src, dest, managed, substitute, :always, :always)
end

# AD-flavoured templates specify only `ad`; still benchmark-agnostic.
function Template(src, dest, managed, substitute, ad::Symbol)
    return Template(src, dest, managed, substitute, ad, :always)
end

# Templates that do not depend on `authorship_labels`.
function Template(src, dest, managed, substitute, ad::Symbol, bench::Symbol)
    return Template(src, dest, managed, substitute, ad, bench, :always)
end

# The standard template set. Order is informational only.
const SCAFFOLD_TEMPLATES = Template[
    # --- root dev config (managed) ---
    # Taskfile + codecov differ by AD content, so each ships as an
    # AD/no-AD pair writing to the same destination.
    Template("Taskfile.yml", "Taskfile.yml", true, false, :ad_only),
    Template("Taskfile.noad.yml", "Taskfile.yml", true, false, :noad_only),
    # Substituted for the single-source `{{RUNIC_VERSION}}`/
    # `{{RUNIC_PRE_COMMIT_REV}}` hook `rev`s.
    Template(".pre-commit-config.yaml", ".pre-commit-config.yaml", true, true),
    Template(".gitattributes", ".gitattributes", true, false),
    # Scopes TestItemRunner's discovery to the package's own `test/` tree, so
    # a nested worktree checked out under the root cannot inject test items or
    # shadow a same-named `@testsnippet`.
    Template("JuliaTestItems.toml", "JuliaTestItems.toml", true, false),
    # NOTE: `.gitignore` is not in this list. It is managed between markers
    # (see `_apply_gitignore`) so a package's own ignore-rule additions below
    # the managed block survive `update`, rather than being copied verbatim
    # and clobbered on the next sync.
    Template(".secrets.baseline", ".secrets.baseline", true, false),
    Template("codecov.yml", "codecov.yml", true, true, :ad_only),
    Template("codecov.noad.yml", "codecov.yml", true, false, :noad_only),
    # NOTE: `LICENSE` is not a managed template. It is written once from the
    # `license` input (see `_apply_license`) and never overwritten by `update`,
    # so a package that deliberately changes its licence is not silently
    # reverted on a sync. See the `license` field of `scaffold_inputs`.

    # --- CI caller workflows + dependabot (managed) ---
    Template(".github/dependabot.yml", ".github/dependabot.yml", true, true),
    # Repo-specific (GitHub serves no org-default CODEOWNERS) but fully
    # derived from the `reviewer` handle, so managed like any other file.
    Template(".github/CODEOWNERS", ".github/CODEOWNERS", true, true),
    Template(
        ".github/workflows/test.yaml",
        ".github/workflows/test.yaml", true, true
    ),
    # The AD CI caller is opt-in: only scaffolded when `ad = true`.
    Template(
        ".github/workflows/ad.yaml",
        ".github/workflows/ad.yaml", true, true, :ad_only
    ),
    Template(
        ".github/workflows/document.yaml",
        ".github/workflows/document.yaml", true, true
    ),
    Template(
        ".github/workflows/pre-commit.yaml",
        ".github/workflows/pre-commit.yaml", true, true
    ),
    Template(
        ".github/workflows/docpreviewcleanup.yaml",
        ".github/workflows/docpreviewcleanup.yaml", true, true
    ),
    Template(
        ".github/workflows/TagBot.yaml",
        ".github/workflows/TagBot.yaml", true, true
    ),
    # Triggers General Registry registration from a `/register` comment or a
    # `workflow_dispatch`. Every value comes from the Actions context, so it
    # ships unsubstituted.
    Template(
        ".github/workflows/Register.yml",
        ".github/workflows/Register.yml", true, false
    ),
    Template(
        ".github/workflows/downstream.yaml",
        ".github/workflows/downstream.yaml", true, true
    ),
    # Fails when a dependency is unregistrable (unregistered or
    # compat-unsatisfiable), and warns when an org reverse-dep's compat is
    # stranded by the version under test.
    Template(
        ".github/workflows/registrability.yaml",
        ".github/workflows/registrability.yaml", true, true
    ),
    # Opens/refreshes one issue when main has unreleased changes, saying
    # whether a version bump or only registration is outstanding.
    Template(
        ".github/workflows/release-nudge.yaml",
        ".github/workflows/release-nudge.yaml", true, true
    ),
    # Cancel a PR's in-flight runs on close/merge, freeing runners that
    # concurrency groups miss.
    Template(
        ".github/workflows/cancel-on-close.yaml",
        ".github/workflows/cancel-on-close.yaml", true, true
    ),
    # "Try this PR!": comments install instructions for the PR branch.
    Template(
        ".github/workflows/try-this-pr.yaml",
        ".github/workflows/try-this-pr.yaml", true, true
    ),
    # Scheduled template-sync: re-applies the managed standard and opens a PR
    # when the committed infra has drifted from the kit.
    Template(
        ".github/workflows/template-sync.yaml",
        ".github/workflows/template-sync.yaml", true, true
    ),
    # Labels each issue and pull request `bot`, `ai-supported` or `human`
    # from its author and the answers in the forms below. On by default; off
    # with `authorship_labels = false`.
    Template(
        ".github/workflows/authorship-labels.yaml",
        ".github/workflows/authorship-labels.yaml", true, false, :always,
        :always, :authorship_only
    ),

    # --- benchmark CI (managed, opt-in via `benchmarks = true`) ---
    # `benchmark.yaml` builds the PR base-vs-head comment from
    # `benchmark/compare.jl`; `benchmark-history.yaml` renders the persistent
    # timeline with AirspeedVelocity's `benchpkgtable`/`benchpkgplot`.
    Template(
        ".github/workflows/benchmark.yaml",
        ".github/workflows/benchmark.yaml", true, true, :always, :bench_only
    ),
    Template(
        ".github/workflows/benchmark-history.yaml",
        ".github/workflows/benchmark-history.yaml", true, true, :always,
        :bench_only
    ),

    # --- version automation (managed) ---
    # Auto-increment the patch version on an unbumped merge to main, plus an
    # on-demand `/version major|minor|patch` PR comment command. Both are
    # driven by the bundled `increment-version` composite action.
    Template(
        ".github/workflows/auto-version-increment.yaml",
        ".github/workflows/auto-version-increment.yaml", true, false
    ),
    Template(
        ".github/workflows/version-on-demand.yaml",
        ".github/workflows/version-on-demand.yaml", true, false
    ),
    Template(
        ".github/actions/increment-version/action.yaml",
        ".github/actions/increment-version/action.yaml", true, true
    ),
    # Closes an auto-increment PR, and deletes its branch, once the
    # package version on main reaches or passes what the PR proposes. A
    # thin caller of the org reusable, which owns the reaping rules.
    Template(
        ".github/workflows/version-pr-reaper.yaml",
        ".github/workflows/version-pr-reaper.yaml", true, true
    ),

    # NOTE: the org-level community health files (code of conduct, security
    # policy, contributing guide) are not scaffolded. GitHub serves them
    # org-wide from EpiAware/.github to any repo lacking its own copy, so
    # shipping them here would shadow the org defaults and drift. The issue
    # forms and pull request template are the exception: the authorship
    # labelling reads their answers, and a package outside the org gets no
    # org defaults. They are package-owned seeds, below.

    # --- shipped test infrastructure (managed) ---
    Template(
        "test/package/quality.jl",
        "test/package/quality.jl", true, false
    ),
    Template("test/jet/runtests.jl", "test/jet/runtests.jl", true, true),
    Template("test/jet/Project.toml", "test/jet/Project.toml", true, true),
    Template(
        "test/formatter/runtests.jl",
        "test/formatter/runtests.jl", true, false
    ),
    # Substituted for the single-source `{{RUNIC_VERSION}}` compat bound.
    Template(
        "test/formatter/Project.toml",
        "test/formatter/Project.toml", true, true
    ),
    # The AD harness drivers are opt-in (managed, but only when `ad = true`).
    Template("test/ad/setup.jl", "test/ad/setup.jl", true, true, :ad_only),
    Template(
        "test/ad/runtests.jl", "test/ad/runtests.jl", true, false,
        :ad_only
    ),
    # A named-filter diagnostic runner, thin over `run_selected`: fast
    # iteration on one scenario/backend without the full per-backend suite.
    Template(
        "test/ad/run_selected.jl", "test/ad/run_selected.jl", true, true,
        :ad_only
    ),
    # The benchmark suite drivers are opt-in (managed, only when
    # `benchmarks = true`).
    Template(
        "benchmark/run.jl", "benchmark/run.jl", true, false, :always,
        :bench_only
    ),
    Template(
        "benchmark/compare.jl", "benchmark/compare.jl", true, false,
        :always, :bench_only
    ),

    # --- documentation: Documenter + DocumenterVitepress (managed) ---
    # `make.jl`, the VitePress site config/theme/components, the node deps and
    # the version stub are managed; `Project.toml` is package-owned so a
    # package extends it. `docs/pages.jl` is not in this list: like
    # `.gitignore`, it needs bespoke merge logic (`_apply_pages`) rather than
    # a plain overwrite-or-preserve template, since overwriting a bespoke nav
    # would delete a package's real docs navigation.
    Template("docs/make.jl", "docs/make.jl", true, true),
    # The per-subprocess heavy-tutorial runner `make.jl` shells out to.
    Template(
        "docs/run_literate_tutorial.jl",
        "docs/run_literate_tutorial.jl", true, false
    ),
    Template("docs/package.json", "docs/package.json", true, false),
    Template("docs/versions.js", "docs/versions.js", true, false),
    Template(
        "docs/src/.vitepress/config.mts",
        "docs/src/.vitepress/config.mts", true, true
    ),
    Template(
        "docs/src/.vitepress/theme/index.ts",
        "docs/src/.vitepress/theme/index.ts", true, false
    ),
    Template(
        "docs/src/.vitepress/theme/style.css",
        "docs/src/.vitepress/theme/style.css", true, false
    ),
    Template(
        "docs/src/components/VersionPicker.vue",
        "docs/src/components/VersionPicker.vue", true, false
    ),
    # The GitHub-stars navbar widget (Vue component + its build-time star-count
    # loader). Both carry `{{REPO}}` so the widget targets the adopting repo.
    Template(
        "docs/src/components/StarUs.vue",
        "docs/src/components/StarUs.vue", true, true
    ),
    Template(
        "docs/src/components/stargazers.data.ts",
        "docs/src/components/stargazers.data.ts", true, true
    ),
    # The standard developer pages of the "Development" docs group. Managed
    # unless listed in `DEVELOPMENT_OWNED_PAGES`, and a page a package wrote
    # itself at the same path is left alone (see `_dev_page_is_kits`).
    Template(
        "docs/src/developer/contributing.md",
        "docs/src/developer/contributing.md", true, true
    ),
    Template(
        "docs/src/developer/release-process.md",
        "docs/src/developer/release-process.md", true, true
    ),
    # The AD backend-comparison benchmark. Managed so the body stays
    # kit-current; everything package-specific it reports (scenarios,
    # backends, broken/skip declarations) is read at docs-build time from the
    # package-owned `test/ADFixtures` registry, so a package never edits this
    # file. Its registration and docs-env deps live in the package-owned docs
    # seeds, filled via the `AD_*` fragments (see `_ad_heavy_benchmarks`).
    #
    # This was once two pages: a cost report here and an `ad-backends.jl`
    # tutorial under Getting started carrying a support table and a
    # how-to-choose narrative. The two were halves of one story, cross-linking
    # each other nine times, and everything the tutorial reported was already
    # somewhere else -- the coverage table in the README badge block, per-
    # backend scenario coverage in this page's own summary table, and the
    # generic choosing/debugging advice in no package in particular. The
    # tutorial is retired and this page carries the `ad-backends` anchor, so
    # the cross-references other packages' pages already hold keep resolving.
    Template(
        "docs/src/benchmarks/ad-comparison.jl",
        "docs/src/benchmarks/ad-comparison.jl", true, true,
        :ad_only
    ),

    # --- package-owned skeletons (written once, never overwritten) ---
    # The standard DocStringExtensions `@template` conventions. Package-owned
    # because it lives in `src/` and must be `include`d by the package module
    # before its docstrings are defined for the templates to take effect.
    Template("src/docstrings.jl", "src/docstrings.jl", false, false),
    # No NEWS.md seed: release notes are written on the GitHub release itself
    # and fetched at build time (see `docs/release_notes_header.jl` and
    # `build_release_notes`), so there is no changelog file to keep in step
    # with the tags. `test_no_news_file` fails a package that keeps one.
    Template("docs/Project.toml", "docs/Project.toml", false, true),
    # A placeholder logo, seeded at this exact path so a package can drop in a
    # real one without further wiring: the README -> index.md step already
    # strips an `<img ... assets/logo.svg ...>` tag from the generated home
    # page. Package-owned like LICENSE — replace the file, never regenerated.
    Template(
        "docs/src/assets/logo.svg",
        "docs/src/assets/logo.svg", false, true
    ),
    # The Tutorials overview, the authored quickstart distinct from the
    # README-derived home page. Not seeded beside an earlier
    # `getting-started/index.md`, which `update` asks the package to move
    # here instead. Docs about the kit itself are not seeded here: they
    # describe the kit, not the adopting package, so they live on the kit's
    # own site.
    Template(
        "docs/src/tutorials/index.md",
        "docs/src/tutorials/index.md", false, true
    ),
    # The Development group's overview: how to work on the package. Seeded
    # once and then the package's own. Unlike the other skeletons, `update`
    # also seeds it when absent, because the managed nav always names it.
    Template(
        "docs/src/developer/index.md",
        "docs/src/developer/index.md", false, true
    ),
    # The optional Literate/tutorial + README-rewrite config `make.jl` reads,
    # and the release-notes page header. Substituted so `BENCHMARK_PAGE`
    # defaults to the `benchmarks` flag.
    Template("docs/docs_config.jl", "docs/docs_config.jl", false, true),
    Template(
        "docs/release_notes_header.jl",
        "docs/release_notes_header.jl", false, true
    ),
    # The package-owned prose hook spliced into the generated benchmark page.
    # Opt-in: only written when `benchmarks = true` (no page, no hook
    # otherwise).
    Template(
        "docs/benchmarks.md", "docs/benchmarks.md", false, true, :always,
        :bench_only
    ),
    # The "Skipped & broken benchmarks" notes hook, spliced below the overall
    # trend plot. Same write-once/opt-in lifecycle as the prose hook above.
    Template(
        "docs/benchmarks_notes.md", "docs/benchmarks_notes.md", false,
        true, :always, :bench_only
    ),
    # The issue forms and pull request template the authorship labelling
    # reads. Package-owned seeds, so any repo can edit them; written with
    # the `authorship_labels` flag, and by `update` too for a repo that has
    # no issue templates (or no pull request template) of its own yet (see
    # `_authorship_seed_blocked`).
    Template(
        ".github/ISSUE_TEMPLATE/bug_report.yml",
        ".github/ISSUE_TEMPLATE/bug_report.yml", false, false, :always,
        :always, :authorship_only
    ),
    Template(
        ".github/ISSUE_TEMPLATE/feature_request.yml",
        ".github/ISSUE_TEMPLATE/feature_request.yml", false, false, :always,
        :always, :authorship_only
    ),
    Template(
        ".github/ISSUE_TEMPLATE/scientific_improvement.yml",
        ".github/ISSUE_TEMPLATE/scientific_improvement.yml", false, false,
        :always, :always, :authorship_only
    ),
    Template(
        ".github/ISSUE_TEMPLATE/config.yml",
        ".github/ISSUE_TEMPLATE/config.yml", false, true, :always,
        :always, :authorship_only
    ),
    Template(
        ".github/pull_request_template.md",
        ".github/pull_request_template.md", false, true, :always,
        :always, :authorship_only
    ),
    Template("test/runtests.jl", "test/runtests.jl", false, false),
    # The test env differs by AD deps, so it ships as an AD/no-AD pair.
    Template("test/Project.toml", "test/Project.toml", false, true, :ad_only),
    Template(
        "test/Project.noad.toml", "test/Project.toml", false, true,
        :noad_only
    ),
    Template(
        "test/package/qa_config.jl",
        "test/package/qa_config.jl", false, true
    ),
    # The optional JET report filter (e.g. for a DynamicPPL @model package).
    Template("test/jet/jet_config.jl", "test/jet/jet_config.jl", false, false),
    # The benchmark environment, so `--project=benchmark` resolves. Opt-in.
    Template(
        "benchmark/Project.toml", "benchmark/Project.toml", false, true,
        :always, :bench_only
    ),
    # The AD scenarios + registry skeleton are opt-in (only when `ad = true`).
    Template(
        "test/ad/scenarios.jl", "test/ad/scenarios.jl", false, true,
        :ad_only
    ),
    Template(
        "test/ad/Project.toml", "test/ad/Project.toml", false, true,
        :ad_only
    ),
    Template(
        "test/ADFixtures/Project.toml",
        "test/ADFixtures/Project.toml", false, true, :ad_only
    ),
    Template(
        "test/ADFixtures/src/ADFixtures.jl",
        "test/ADFixtures/src/ADFixtures.jl", false, true, :ad_only
    ),
    # The package-owned benchmark suite skeleton (the `SUITE`). Opt-in.
    Template(
        "benchmark/benchmarks.jl", "benchmark/benchmarks.jl", false, true,
        :always, :bench_only
    ),
]

# Managed paths the kit has retired. Without this list `update` would leave a
# dropped template behind, and adopters would keep dead infra no workflow
# invokes. Retiring is
# one-way — a path listed here is removed on sync and never written again, so
# it must not be (or contain) a live template destination, which the scaffold
# tests enforce. An entry may be a file or a directory.
const RETIRED_PATHS = String[
    "benchmark/comment",
    # Runic is unconfigurable, so this file has no meaning under the managed
    # standard now the formatter has moved from JuliaFormatter to Runic.
    # Retired rather than left behind, so an adopting package converges
    # instead of keeping a dead config file forever.
    ".JuliaFormatter.toml",
    # The AD-backends tutorial, folded into the AD-comparison benchmark page.
    # Both the Literate source and the `.md` a previous build rendered from
    # it: leaving the rendered page behind would keep publishing the retired
    # content on any package whose docs build does not clean `docs/src` first.
    "docs/src/getting-started/tutorials/ad-backends.jl",
    "docs/src/getting-started/tutorials/ad-backends.md",
    # The separate coverage caller duplicated a whole second run of the test
    # suite to collect coverage that `tests.yml`'s own ubuntu leg now
    # collects and uploads via its `upload_coverage` input. Retired rather
    # than left behind running an unnecessary suite alongside it.
    ".github/workflows/codecoverage.yaml",
    # The Claude review workflows need a token secret most adopters do not
    # have, and without it the review job fails on every pull request.
    ".github/workflows/claude.yml",
    ".github/workflows/claude-code-review.yml",
]

# --- stale package-owned prose ---------------------------------------
#
# A sync converges the managed files and says nothing about the package's own
# docs, so prose describing the old standard survives every sync and nothing
# reports it. EpiAwareADTools is the case that prompted this: after adopting
# the kit's Runic migration its `developer/contributing.md` and
# `developer/faq.md` still told contributors to run JuliaFormatter, against a
# `test/formatter/Project.toml` that pins Runic.
#
# `update` cannot rewrite package-owned prose — the wording is the package's —
# so it names the file and the term instead, the same way the write-once docs
# gaps above are reported.
#
# Two sources feed the scan. `RETIRED_PATHS` is free: a path the kit no longer
# ships should not still be documented, so every future retirement gets a
# prose check without anything being added here. `RETIRED_PROSE` covers what
# retiring a path cannot express, namely a tool or concept the standard has
# moved away from that was never a file in the package.
const RETIRED_PROSE = [
    (
        term = "JuliaFormatter",
        instead = "Runic",
        why = "the managed formatter moved to Runic; the isolated " *
            "test/formatter environment pins Runic and `task format` runs it",
    ),
]

# A page that names a retired tool in order to explain the retirement is not
# drift. Marking it opts it out of the scan, mirroring how
# `EPIAWARE_MANAGED_OVERRIDE` opts a file out of resyncing. In markdown put it
# in an HTML comment so it does not render.
const _PROSE_OK_MARKER = "EPIAWARE_PROSE_OK"

# Changelogs are never scanned: recording what a package used to do is the
# point of one, so naming a retired tool there is correct rather than drift.
# `docs/src/release-notes.md` is this kit's replacement for `NEWS.md` — it is
# generated by the docs build from the repo's GitHub releases and gitignored —
# so excluding one without the other would miss the successor and fire on any
# package whose release history mentions a retired tool.
const _PROSE_CHANGELOGS = ("NEWS.md", "CHANGELOG.md", "release-notes.md")

# Package-owned prose worth scanning, each paired with its contents so the file
# is read once rather than again in `_stale_prose_gap`: the README, a
# hand-written contributing guide, and the authored docs pages. Literate `.jl`
# sources count — they are prose that happens to execute.
function _package_prose_files(target_dir::AbstractString)
    files = Pair{String, String}[]
    for rel in ("README.md", "CONTRIBUTING.md")
        path = joinpath(target_dir, rel)
        isfile(path) || continue
        text = read(path, String)
        occursin(_PROSE_OK_MARKER, text) || push!(files, path => text)
    end
    src = joinpath(target_dir, "docs", "src")
    isdir(src) || return files
    for (root, _, names) in walkdir(src), name in names
        endswith(name, ".md") || endswith(name, ".jl") || continue
        name in _PROSE_CHANGELOGS && continue
        path = joinpath(root, name)
        text = read(path, String)
        # A kit-managed page carries the standard header and is rewritten by
        # this sync, so it is never the package's to fix.
        occursin("MANAGED by EpiAwarePackageTools", text) && continue
        occursin(_PROSE_OK_MARKER, text) && continue
        push!(files, path => text)
    end
    return files
end

# Scan package-owned prose for names the managed standard has retired,
# returning one warning per (file, term) or `nothing` when the prose is clean.
function _stale_prose_gap(target_dir::AbstractString)
    terms = vcat(
        [
            (term = p, instead = nothing, why = "the kit no longer ships it")
                for p in RETIRED_PATHS
        ],
        [
            (term = e.term, instead = e.instead, why = e.why)
                for e in RETIRED_PROSE
        ]
    )
    hits = String[]
    for (path, text) in _package_prose_files(target_dir)
        rel = relpath(path, target_dir)
        matched = filter(t -> occursin(t.term, text), terms)
        # One mention can match two terms: `.JuliaFormatter.toml` is both a
        # retired path and a superstring of the retired tool name, and naming
        # the same mention twice reads as two problems. Keep the longest match
        # and drop any term contained in one already kept.
        sort!(matched; by = t -> length(t.term), rev = true)
        for (i, t) in pairs(matched)
            any(o -> occursin(t.term, o.term), matched[1:(i - 1)]) && continue
            push!(
                hits, string(
                    rel, " still mentions ", t.term,
                    t.instead === nothing ? "" : " rather than $(t.instead)",
                    " (", t.why, ")"
                )
            )
        end
    end
    isempty(hits) && return nothing
    return string(
        "package-owned docs describe a standard this kit has retired: ",
        join(hits, "; "),
        ". A sync converges the managed files only, so this prose is yours ",
        "to update."
    )
end

# The extra sentence when a flagged comment is the detect-secrets pragma, which
# the managed pre-commit hook makes unnecessary on a `[sources]` commit pin.
function _pragma_hint(lines, hit_lines)
    any(i -> occursin("pragma: allowlist secret", lines[i]), hit_lines) ||
        return ""
    return string(
        " A `# pragma: allowlist secret` on a `[sources]` `rev` is not ",
        "needed: the managed pre-commit hook skips `rev = \"<40 hex>\"` lines."
    )
end

# Flag a comment in the package-owned Project.toml, returning one warning
# naming every hit line or `nothing` when the file is clean. Pkg silently
# drops any comment the next time it rewrites the file (Pkg.add,
# Pkg.compat!, a dependency bump), so one left there is a note that reads
# fine today and vanishes without a trace on the first routine edit.
# Weak on purpose: quoted `#`s inside a value are stripped line-by-line
# before the check, and the file itself is never touched, only reported.
function _project_toml_comment_gap(target_dir::AbstractString)
    path = joinpath(target_dir, "Project.toml")
    isfile(path) || return nothing
    hit_lines = Int[]
    for (i, line) in enumerate(eachline(path))
        bare = replace(replace(line, r"\"[^\"]*\"" => ""), r"'[^']*'" => "")
        occursin('#', bare) && push!(hit_lines, i)
    end
    isempty(hit_lines) && return nothing
    plural = length(hit_lines) == 1 ? "" : "s"
    return string(
        "Project.toml has a comment on line", plural, " ",
        join(hit_lines, ", "),
        ": Pkg silently drops it the next time something rewrites the file ",
        "(Pkg.add, Pkg.compat!, a dependency bump), so anything worth ",
        "keeping belongs in a commit message or the docs instead.",
        _pragma_hint(readlines(path), hit_lines)
    )
end

# Absolute native path of a template destination. Every `dest` is written
# posix-style, so a plain `joinpath` yields a mixed-separator path on Windows.
# Windows accepts that for io, but the scaffold results are public API that
# callers compare against their own backslash-separated `joinpath`, which would
# never match. Splitting on `/` and re-joining gives the native separator.
function _dest_path(target_dir::AbstractString, dest::AbstractString)
    return joinpath(target_dir, split(dest, '/')...)
end

# Remove the retired managed paths from `target_dir`, returning those actually
# deleted. Only paths the kit itself once shipped are listed, so this never
# reaches package-owned content.
function _remove_retired(target_dir::AbstractString)
    removed = String[]
    for rel in RETIRED_PATHS
        path = _dest_path(target_dir, rel)
        ispath(path) || continue
        rm(path; recursive = true, force = true)
        push!(removed, path)
    end
    return removed
end

# The default org used to derive `{{ORG}}`/`{{REPO}}` when a caller does not
# pass them. This is the only org default in the kit; it is overridable.
const DEFAULT_ORG = "EpiAware"

# The GitHub handle that owns and reviews an EpiAware package when none is
# given or already persisted in its CODEOWNERS.
const DEFAULT_REVIEWER = "seabbs"

# The org that hosts the shared tooling every managed package points at: the
# `.github` repo holding the reusable workflows each CI caller `uses:`, and
# this kit's own repo. Fixed, whatever org an adopting package lives in.
const WORKFLOWS_ORG = "EpiAware"

# The single source of truth for the Runic bound, feeding the
# `.pre-commit-config.yaml` hook `additional_dependencies` spec, the
# `runic_version` input the `pre-commit.yaml` caller passes to
# `runic-check.yml`, and the Runic compat entry of the isolated
# `test/formatter` environment, the only environment that runs Runic.
#
# A floor, not an exact pin: the release whose style the managed trees carry.
# Every environment resolves the newest Runic at or above it, so a Runic
# release reaches every package without a lockstep bump of three files in
# every repo, and Dependabot has nothing to move in the formatter
# environment. A Runic release that changes layout moves the floor here,
# alongside the reformat that goes with it.
#
# The cost is that two environments built at different times around such a
# release can hold different Runic versions, so one check disagrees with the
# other until the stale environment is rebuilt.
#
# `runic-check.yml` greps the calling repo's `.pre-commit-config.yaml` for the
# literal string `Runic@<runic_version>` and fails if absent, so the hook
# spec and this value have to agree to the character.
const _RUNIC_VERSION = "1.10"

# The single source of truth for the pinned `runic-pre-commit` hook revision,
# feeding the `.pre-commit-config.yaml` `rev`. Released independently of Runic
# itself, so tracked separately from `_RUNIC_VERSION`.
const _RUNIC_PRE_COMMIT_REV = "v2.2.0"

# --- the Julia floor -------------------------------------------
#
# `[sources]` is a Pkg 1.11 feature. On 1.10 it is silently ignored rather than
# an error, so Pkg resolves whatever a registry carries instead of the pin, and
# a job there exercises something other than what it claims to.
#
# The kit is registered in General, so a managed environment depends on it
# through an ordinary `[compat]` bound and nothing in the standard needs 1.11.
# Raising a package's user-facing `[compat] julia` on that basis would be for a
# reason internal to the kit's own release process, so the floor is not enforced
# by default.
#
# It still binds a package with an unregistered `[sources]` pin of its own — an
# ecosystem sibling awaiting registration — which is what the
# `unregistered_sources` flag on `scaffold`/`update` selects.
const _JULIA_FLOOR = v"1.11"

# The ecosystem's Julia floor, decided for every EpiAware package: 1.12, the
# first release whose code loading reads `[workspace]`, which the managed
# `test` and `docs` layout relies on. A package declaring it needs no `lts`
# leg (lts is 1.10) and no per-version workarounds below it.
const _ECOSYSTEM_JULIA_FLOOR = v"1.12"

# Compat for a newly generated package. Only `scaffold_generate` seeds a
# Project.toml, so this cannot rewrite an adopter's own compat;
# `_julia_compat_below_floor` warns about that instead, and only under
# `unregistered_sources`.
const _JULIA_COMPAT = "1.12"

# The `julia_versions` matrix for the `tests.yml` caller at the ecosystem floor:
# the floor itself (so it is tested), the current release and the pre-release.
# No `lts` leg, since lts (1.10) is
# below what the package declares, so it could not resolve.
#
# Seeded rather than managed (`_WITH_SEED_DEFAULT_KEYS`): which versions to
# test is the package's call, so an adopter naming its own matrix
# keeps it across a resync.
const _JULIA_TEST_VERSIONS = "'[\"1.12\", \"1\", \"pre\"]'"

# The matrix for a package that still declares a Julia below the ecosystem
# floor (an adopter not yet moved, with `[compat] julia` reaching 1.10): lts
# stays, so what it declares is what it tests.
const _JULIA_TEST_VERSIONS_BELOW_FLOOR = "'[\"1.12\", \"1\", \"lts\", \"pre\"]'"

# The lowest Julia a target's root `[compat] julia` admits, or `nothing` when
# it declares none (a package yet to be generated holds the floor).
function _target_julia_compat_lowest(target_dir::AbstractString)
    proj = joinpath(target_dir, "Project.toml")
    isfile(proj) || return nothing
    m = match(r"(?m)^julia\s*=\s*\"([^\"]*)\"", read(proj, String))
    m === nothing && return nothing
    return _compat_lowest(String(something(m.captures[1])))
end

# The seeded matrix for a target: the floor matrix, unless its own compat
# admits lts (1.10) and no `[sources]` pin forbids that leg.
function _julia_test_versions(
        unregistered_sources::Bool, target_dir::AbstractString
    )
    unregistered_sources && return _JULIA_TEST_VERSIONS
    lowest = _target_julia_compat_lowest(target_dir)
    lowest === nothing && return _JULIA_TEST_VERSIONS
    lowest <= v"1.10" && return _JULIA_TEST_VERSIONS_BELOW_FLOOR
    # A package whose `julia` compat sits above the ecosystem floor tests that
    # version as its floor leg.
    lowest > _ECOSYSTEM_JULIA_FLOOR && return string(
        "'[\"", lowest.major, ".", lowest.minor, "\", \"1\", \"pre\"]'"
    )
    return _JULIA_TEST_VERSIONS
end

# The `julia_version` for the `downgrade.yml` caller, overriding its own
# default `'1.10'`.
#
# Not about what the kit supports — its compat reaches 1.10, and the `tests.yml`
# matrix runs an lts leg. This job is different in kind: it resolves
# every dependency at the lowest version its `[compat]` admits, so the version
# it runs on has to be one where that floor-resolved environment still loads.
# JET publishes nothing for 1.11 beyond 0.9.19/0.9.20, which need JuliaSyntax
# 0.4 and cannot coexist with Runic 1 (JuliaSyntax 1). Pinning
# this job low would only make CI red on a conflict unrelated to the package
# under test, so it stays on the current release.
const _JULIA_DOWNGRADE_VERSION = "'1'"

# The Julia versions a `test.yaml` caller names that sit below the floor: an
# `lts` entry or an explicit `1.10`/older. A package may pick its own matrix
#, but under `unregistered_sources` such a leg silently ignores the pins
# the package depends on, so it is never left unremarked.
function _julia_versions_below_floor(content::AbstractString)
    below = String[]
    for m in eachmatch(
            r"(?m)^[ \t]*julia_versions?:[ \t]*(\S.*?)[ \t]*$",
            content
        )
        # Drop a trailing inline comment first: a note explaining which leg was
        # dropped would otherwise be read as the value.
        value = replace(String(something(m.captures[1])), r"\s+#.*$" => "")
        occursin("lts", value) && push!(below, "lts")
        for v in eachmatch(r"(\d+\.\d+)", value)
            text = String(something(v.captures[1]))
            # Reported as the workflow names it ("1.10"), not normalised, so
            # the warning names the leg the maintainer has to delete.
            VersionNumber(text) < _JULIA_FLOOR && push!(below, text)
        end
    end
    return unique(below)
end

# Whether a package's `[compat] julia` admits a version below the floor. `Pkg`
# is unavailable for a full semver parse here, so read the lowest bound each
# comma-separated range names: `"1.10, 1.11"` → 1.10 (below), `"1"` → 1.0
# (below). `nothing` when there is no julia compat at all.
function _julia_compat_below_floor(compat::AbstractString)
    lowest = nothing
    for range in split(compat, ',')
        m = match(r"(\d+)(?:\.(\d+))?", range)
        m === nothing && continue
        major = parse(Int, something(m.captures[1]))
        minor = m.captures[2] === nothing ? 0 : parse(
                Int,
                something(m.captures[2])
            )
        v = VersionNumber(major, minor)
        (lowest === nothing || v < lowest) && (lowest = v)
    end
    lowest === nothing && return nothing
    return lowest < _JULIA_FLOOR ? lowest : nothing
end

# The seed reusable-workflow refs a first scaffold commits, keyed by the
# workflow file each managed caller wraps in `<org>/.github`. Every entry is
# the newest commit that touched that file, not the `.github` repo head: a
# repo-head seed pins a caller to a commit that changed some other workflow,
# so the pin says nothing about the workflow it names.
#
# Seeding per workflow avoids a single shared seed, which would drift
# behind on some callers and not others precisely because a workflow that
# post-dated the shared seed had to carry its own newer ref anyway
# (`registrability.yml`, `release-nudge.yml`, `runic-check.yml`).
#
# After adoption Dependabot owns the live pins and `_preserve_reusable_refs`
# keeps them, so these are what a first scaffold commits and the floor that
# `update(...; freshen_reusable_refs = true)` freshens from.
#
# A ref must contain the workflow file it pins. One that does not is worse
# than useless: the caller scaffolds fine and then fails at run time with
# "workflow was not found". Resolving per workflow makes that hold by
# construction, but check any hand-edited entry:
#   gh api repos/<org>/.github/contents/.github/workflows/<name>?ref=<sha>
# `test/scaffold.jl` asserts every bundled template pins the ref recorded
# here, so refresh both together.
const _REUSABLE_SEED_REFS = Dict{String, String}(
    "ad.yml" =>
        "71983c1c783b3e7195a64ba2c34a6bb4c686c07f",  # pragma: allowlist secret
    "cancel-on-close.yml" =>
        "71983c1c783b3e7195a64ba2c34a6bb4c686c07f",  # pragma: allowlist secret
    "docs-preview-cleanup.yml" =>
        "71983c1c783b3e7195a64ba2c34a6bb4c686c07f",  # pragma: allowlist secret
    "documentation.yml" =>
        "71983c1c783b3e7195a64ba2c34a6bb4c686c07f",  # pragma: allowlist secret
    "downgrade.yml" =>
        "71983c1c783b3e7195a64ba2c34a6bb4c686c07f",  # pragma: allowlist secret
    # `downstream.yaml` tracked `@main` from its first commit, alone among the
    # callers and with nothing recording why. Pinned here for the same
    # reason as the rest: a floating ref means an org-side edit reaches every
    # adopter untested, and Dependabot cannot bump a branch ref, so it was the
    # one caller nothing kept current.
    "downstream.yml" =>
        "71983c1c783b3e7195a64ba2c34a6bb4c686c07f",  # pragma: allowlist secret
    "registrability.yml" =>
        "71983c1c783b3e7195a64ba2c34a6bb4c686c07f",  # pragma: allowlist secret
    "release-nudge.yml" =>
        "71983c1c783b3e7195a64ba2c34a6bb4c686c07f",  # pragma: allowlist secret
    "runic-check.yml" =>
        "71983c1c783b3e7195a64ba2c34a6bb4c686c07f",  # pragma: allowlist secret
    "template-sync.yml" =>
        "71983c1c783b3e7195a64ba2c34a6bb4c686c07f",  # pragma: allowlist secret
    "tagbot.yml" =>
        "71983c1c783b3e7195a64ba2c34a6bb4c686c07f",  # pragma: allowlist secret
    "tests.yml" =>
        "71983c1c783b3e7195a64ba2c34a6bb4c686c07f",  # pragma: allowlist secret
    "version-pr-reaper.yml" =>
        "71983c1c783b3e7195a64ba2c34a6bb4c686c07f",  # pragma: allowlist secret
)

# The seed ref for `workflow`, erroring rather than inventing one: a caller
# with no recorded seed would otherwise render `@nothing` into a workflow file
# that only fails once CI runs it.
function _seed_ref(workflow::AbstractString)
    haskey(_REUSABLE_SEED_REFS, workflow) || error(
        "no seed ref recorded for reusable workflow $(repr(workflow)); add " *
            "one to `_REUSABLE_SEED_REFS`"
    )
    return _REUSABLE_SEED_REFS[workflow]
end

# The kit's own name + UUID, used to source it into the managed JET env for an
# adopting package. When the adopting package is the kit (it dogfoods itself),
# these are omitted so the env does not depend on / source itself twice.
const KIT_NAME = "EpiAwarePackageTools"
const KIT_UUID = "7aaea248-0d11-4a0d-a7dc-86da30abb951"

# The release series of the running kit, such as "0.5". A managed workflow
# that loads the kit installs the newest registered release in this series,
# so a patch release reaches adopters without a sync and nothing runs the
# kit's unreleased `main`.
function _kit_series()
    # `pkgversion` is `nothing` when the source is `include`d rather than
    # loaded as a package (as `_run_isolated_env`'s fresh process does), so
    # fall back to the kit's own Project.toml.
    v = something(
        pkgversion(@__MODULE__),
        VersionNumber(
            Pkg.TOML.parsefile(
                joinpath(dirname(@__DIR__), "Project.toml")
            )["version"]
        )
    )
    return string(v.major, ".", v.minor)
end

# The running kit's version, from the loaded package or, when its source is
# `include`d, from its own Project.toml.
function _kit_version()
    return something(
        pkgversion(@__MODULE__),
        VersionNumber(
            Pkg.TOML.parsefile(
                joinpath(dirname(@__DIR__), "Project.toml")
            )["version"]
        )
    )
end

# The repository an unreleased kit is pinned to by git `[sources]`.
const KIT_URL = "https://github.com/EpiAware/EpiAwarePackageTools.jl"

# Whether a registry reachable from the depot lists this kit version. A lookup
# that fails counts as registered, so the pin only appears on clear evidence.
function _kit_registered()
    uuid = Base.UUID(KIT_UUID)
    version = _kit_version()
    try
        for reg in Pkg.Registry.reachable_registries()
            haskey(reg.pkgs, uuid) || continue
            entry = reg.pkgs[uuid]
            two_args = Tuple{typeof(reg), typeof(entry)}
            info = if hasmethod(Pkg.Registry.registry_info, two_args)
                Pkg.Registry.registry_info(reg, entry)
            else
                Pkg.Registry.registry_info(entry)
            end
            haskey(info.version_info, version) && return true
        end
        return false
    catch
        return true
    end
end

# The commit of the kit checkout the running code was loaded from, or `nothing`
# when it is not a git checkout.
function _kit_checkout_rev()
    root = dirname(@__DIR__)
    ispath(joinpath(root, ".git")) || return nothing
    rev = try
        readchomp(`git -C $root rev-parse HEAD`)
    catch
        ""
    end
    return occursin(r"^[0-9a-f]{40}$", rev) ? rev : nothing
end

# What the managed environments and workflows pin the kit to: `nothing` once
# this version is in General (they then bound it in `[compat]` and install the
# release), or the `(; url, rev)` of the checkout running `update` while it is
# not, so that an unreleased kit resolves the way its templates need.
const _KIT_PIN_OVERRIDE = Ref{Any}(:detect)

function _kit_pin()
    _KIT_PIN_OVERRIDE[] === :detect || return _KIT_PIN_OVERRIDE[]
    _kit_registered() && return nothing
    rev = _kit_checkout_rev()
    rev === nothing || return (; url = KIT_URL, rev = rev)
    return _installed_pin(get(Pkg.dependencies(), Base.UUID(KIT_UUID), nothing))
end

# The `(; url, rev)` of a kit added with `Pkg.add(url; rev)`, read from Pkg's
# record of it (a `PackageInfo`), or `nothing` for any other install. Such a
# copy has no `.git` directory, so `_kit_checkout_rev` cannot see its commit.
function _installed_pin(info)
    info === nothing && return nothing
    (info.git_revision === nothing || info.git_source === nothing) &&
        return nothing
    url = String(info.git_source)
    return (; url, rev = _remote_commit(url, String(info.git_revision)))
end

# The commit `rev` names at `url`: `rev` itself when it is a commit already, or
# what `git ls-remote` reports for a branch or tag. A pin must be a commit, and
# a branch name moves. When the remote cannot be asked, `rev` is kept.
function _remote_commit(url::AbstractString, rev::AbstractString)
    occursin(r"^[0-9a-f]{40}$", rev) && return rev
    listing = try
        readchomp(pipeline(`git ls-remote $url $rev`; stderr = devnull))
    catch
        ""
    end
    sha = first(split(listing, '\t'))
    return occursin(r"^[0-9a-f]{40}$", sha) ? String(sha) : rev
end

# Run `f` with the kit pin fixed to `pin` (`nothing` for a registered kit).
function _with_kit_pin(f, pin)
    old = _KIT_PIN_OVERRIDE[]
    _KIT_PIN_OVERRIDE[] = pin
    try
        return f()
    finally
        _KIT_PIN_OVERRIDE[] = old
    end
end

# The `Pkg.PackageSpec` arguments that select the kit in a managed workflow.
function _kit_spec(pin)
    pin === nothing && return string("version = \"", _kit_series(), "\"")
    return string("url = \"", pin.url, "\", rev = \"", pin.rev, "\"")
end

# The `[compat]` bound a managed environment carries on the kit: the release
# series that wrote its files, and nothing older. A template binding from this
# minor must not resolve against an earlier release, and under 0.x semver a
# minor is a breaking bump. A package moves to a new series at its next sync.
const KIT_COMPAT = _kit_series()

# The SPDX licence identifiers a package may select, each backed by a bundled
# `templates/LICENSE.<spdx>` file carrying `{{YEAR}}`/`{{HOLDER}}` placeholders.
# An explicit set, not any SPDX identifier: adding one is a decision about what
# the ecosystem carries, and comes with the text to write.
const SUPPORTED_LICENSES = ("MIT", "Apache-2.0", "GPL-2.0-or-later")
const DEFAULT_LICENSE = "MIT"

# The names a committed licence file conventionally takes, `COPYING` being the
# GNU convention. A repo carrying any of them already has its licence text.
const LICENSE_FILENAMES = (
    "LICENSE", "LICENSE.md", "LICENSE.txt",
    "LICENCE", "LICENCE.md", "LICENCE.txt",
    "COPYING", "COPYING.md", "COPYING.txt",
)

# The committed licence file, or `nothing` when the repo carries none.
function _license_file(target_dir::AbstractString)
    for name in LICENSE_FILENAMES
        path = joinpath(target_dir, name)
        isfile(path) && return path
    end
    return nothing
end

# The `SUPPORTED_LICENSES` entry `id` names, in its canonical spelling, or
# `nothing` when it names none. SPDX identifiers are case-insensitive, so a
# badge or `Project.toml` field spelling one differently still resolves.
function _supported_license(id::AbstractString)
    wanted = lowercase(strip(id))
    idx = findfirst(l -> lowercase(l) == wanted, SUPPORTED_LICENSES)
    return idx === nothing ? nothing : SUPPORTED_LICENSES[idx]
end

# Whether `id` is shaped like an SPDX identifier: an alphanumeric start, then
# alphanumerics separated by `.`, `-` or `+`. A shape check only, separating a
# licence the kit does not carry from a string naming no licence at all.
function _is_spdx_id(id::AbstractString)
    return occursin(r"^[A-Za-z0-9][A-Za-z0-9.+-]*$", strip(id))
end

# Reject an unsupported `license` eagerly, naming the value and the valid set,
# rather than letting it propagate into a substitution that fails later with no
# reference back to the bad input. The reference implementation
# `test_option_validation` fuzzes against; extend a new option-accepting entry
# point the same way.
function _validate_license(license::AbstractString)
    license in SUPPORTED_LICENSES || error(
        "unsupported license $(repr(license)); choose one of " *
            join(repr.(SUPPORTED_LICENSES), ", ")
    )
    return nothing
end

# Absolute path to the bundled `templates/` directory.
function _templates_dir()
    dir = pkgdir(EpiAwarePackageTools)
    dir === nothing && error(
        "could not locate EpiAwarePackageTools package " *
            "dir"
    )
    return joinpath(dir, "templates")
end

# Read a top-level scalar `key = "..."` from a Project.toml; `nothing` if
# absent. Scanning stops at the first table header, so a key of the same name
# under `[extras]` or `[compat]` is not read as the package's own.
function _project_string(proj::AbstractString, key::AbstractString)
    isfile(proj) || return nothing
    pat = Regex("^\\s*" * key * "\\s*=\\s*\"([^\"]+)\"")
    for line in eachline(proj)
        occursin(r"^\s*\[", line) && break
        m = match(pat, line)
        m === nothing || return m.captures[1]
    end
    return nothing
end

# Read the `authors = [...]` array from Project.toml as a vector of strings, or
# an empty vector if absent. Handles the common single-line array form
# `authors = ["A <a@x>", "B"]`.
function _project_authors(proj::AbstractString)
    isfile(proj) || return String[]
    txt = read(proj, String)
    m = match(r"authors\s*=\s*\[(.*?)\]"s, txt)
    m === nothing && return String[]
    inner = m.captures[1]
    inner === nothing && return String[]
    return [
        String(something(x.captures[1], ""))
            for x in eachmatch(r"\"([^\"]*)\"", inner)
    ]
end

# Strip a trailing `<email>` from an author entry, leaving the display name.
_author_name(a::AbstractString) = strip(replace(a, r"<[^>]*>" => ""))

@doc raw"""
    _logo_initial(pkg)

The single glyph shown on the placeholder logo
(`templates/docs/src/assets/logo.svg`): the package's first letter,
uppercased, or `"?"` when the package name is unknown, which keeps
`scaffold_inputs` total.
"""
function _logo_initial(pkg::Union{Nothing, AbstractString})
    (pkg === nothing || isempty(pkg)) && return "?"
    return uppercase(string(first(pkg)))
end

# The tutorial subdir assumed when a target's `docs_config.jl` is absent or
# predates `TUTORIALS_SUBDIR`: the earlier one, which the managed `make.jl`
# also falls back to. A fresh config names the skeleton's `tutorials`.
const _DEFAULT_TUTORIALS_SUBDIR = "getting-started/tutorials"

@doc raw"""
    _tutorials_subdir(target_dir)

Read `TUTORIALS_SUBDIR` from the package-owned `docs/docs_config.jl`: the
subdir (relative to `docs/src`) holding the Literate tutorial sources and
their rendered `.md` pages.

The managed `.gitignore` ignores those rendered pages and the managed
`docs/pages.jl` places the Tutorials pages under it, so both track whatever
path the package configures. The const is written as a quoted string
or a `joinpath` of quoted segments; every quoted segment is joined with `/`.
Falls back to the template default when the config is absent or omits it.
"""
function _tutorials_subdir(target_dir::AbstractString)
    cfg = joinpath(target_dir, "docs", "docs_config.jl")
    isfile(cfg) || return _DEFAULT_TUTORIALS_SUBDIR
    m = match(r"const\s+TUTORIALS_SUBDIR\s*=\s*([^\n]+)", read(cfg, String))
    m === nothing && return _DEFAULT_TUTORIALS_SUBDIR
    rhs = String(something(m.captures[1]))
    segs = [
        String(something(x.captures[1], ""))
            for x in eachmatch(r"\"([^\"]*)\"", rhs)
    ]
    isempty(segs) && return _DEFAULT_TUTORIALS_SUBDIR
    return join(segs, "/")
end

@doc raw"""
    _detect_reviewer(target_dir)

Recover a persisted reviewer handle from an already-scaffolded repo so a
resync (`update` with no `reviewer` kwarg) keeps it instead of reverting to
the org placeholder.

CODEOWNERS is managed and the scheduled template-sync never re-passes
`reviewer`, so the handle is read back from the destination, as
`_preserve_reusable_refs` does for reusable-workflow refs. Returns the first
`@handle` on the active CODEOWNERS owner line (leading `@` stripped, an
`org/team` slug kept whole), or `nothing` when CODEOWNERS is absent or carries
only the commented placeholder.
"""
function _detect_reviewer(target_dir::AbstractString)
    co = joinpath(target_dir, ".github", "CODEOWNERS")
    isfile(co) || return nothing
    for line in eachline(co)
        s = strip(line)
        (isempty(s) || startswith(s, "#")) && continue
        m = match(r"@(\S+)", s)
        m === nothing && continue
        return String(something(m.captures[1]))
    end
    return nothing
end

@doc raw"""
    _detect_docs_subdomain(target_dir)

Recover the docs-hosting choice from an already-scaffolded repo so a resync
(`update` with no `docs_subdomain` kwarg) keeps it instead of silently
reverting a subdomain-hosted package to project-pages.

The managed `docs/make.jl` carries the resolved `deploy_url` literal: a quoted
host means the custom-subdomain path, a bare `nothing` means project-pages.
Returns the host string, `nothing` (explicit project-pages), or `:missing`
when `docs/make.jl` is absent or carries no `deploy_url`, so the caller falls
back to the scaffold default.

When `deploy_url = nothing` but the repo has a gh-pages `CNAME` (a Pages
custom domain set out of band) the two disagree: the site is served from the
CNAME root while the build uses the `/<Repo>.jl/` base, so every asset 404s
and the docs render unstyled. CI cannot see it — the deploy passes — so the
CNAME is consulted in that one case and its host recovered as the subdomain.
"""
function _detect_docs_subdomain(target_dir::AbstractString)
    mk = joinpath(target_dir, "docs", "make.jl")
    isfile(mk) || return :missing
    m = match(r"deploy_url\s*=\s*(nothing|\"([^\"]*)\")", read(mk, String))
    m === nothing && return :missing
    if m.captures[2] === nothing  # `deploy_url = nothing` (project-pages)
        # No CNAME is a genuine project-pages repo, left unchanged; a CNAME is
        # the base mismatch described above, healed on the next `update`.
        cname = _gh_pages_cname(target_dir)
        cname === nothing && return nothing
        @warn "docs/make.jl has `deploy_url = nothing` (project-pages) but " *
            "the gh-pages CNAME is `$cname`, a custom domain served at its " *
            "root. That mismatch deploys the docs with the wrong VitePress " *
            "base, so every CSS/JS asset 404s and the site renders " *
            "unstyled. Recovering the subdomain from the CNAME. To force " *
            "project-pages instead, pass `docs_subdomain = nothing` and " *
            "remove the repo's Pages custom domain."
        return cname
    end
    # Strip any scheme so the recovered value is always a bare host, matching
    # the CNAME path and what the README badges expect. The managed literal
    # carries `https://` (DocumenterVitepress needs it to build a root base),
    # but an older bare-host literal must read back to the same host so a
    # resync re-emits the scheme form rather than churning.
    host = replace(String(something(m.captures[2])), r"^https?://" => "")
    return isempty(host) ? nothing : host
end

# The custom domain committed to the gh-pages `CNAME`, or `nothing` if no
# gh-pages branch / CNAME is reachable from this checkout. Read-only and
# offline-tolerant: a checkout without a fetched gh-pages ref (a shallow
# single-branch CI clone, say) yields `nothing`, so a repo with no custom
# domain keeps the project-pages default — this never changes existing
# behaviour there. The scheduled template-sync runs in a CI checkout, so the
# shared reusable it calls must fetch `origin gh-pages` for the recovery to
# fire; a maintainer's local checkout usually already has it.
function _gh_pages_cname(target_dir::AbstractString)
    for ref in ("gh-pages", "origin/gh-pages")
        host = try
            strip(readchomp(Cmd(`git show $ref:CNAME`; dir = target_dir)))
        catch
            continue
        end
        isempty(host) || return String(host)
    end
    return nothing
end

@doc raw"""
    _detect_doi(target_dir)

Recover a persisted Zenodo DOI and badge id from an already-scaffolded
repo so a resync (`update` with no `doi`/`zenodo_badge` kwargs) keeps an
adopter's DOI badge instead of stripping it.

The README "License & DOI" badge cell is fully managed and re-rendered
on every sync, but `doi`/`zenodo_badge` default to `nothing` and the
scheduled template-sync never re-passes them, so the values must be read
back from the destination — exactly as `_detect_reviewer` recovers the
code-owner handle. Reads the managed DOI badge the kit renders
(`[![DOI](https://zenodo.org/badge/<id>.svg)](https://doi.org/<doi>)`)
back from the existing README and returns the `(doi, zenodo_badge)`
pair, or `(nothing, nothing)` when the README is absent or carries no
DOI badge (so a never-configured repo stays unconfigured).
"""
function _detect_doi(target_dir::AbstractString)
    readme = joinpath(target_dir, "README.md")
    isfile(readme) || return (nothing, nothing)
    m = match(
        r"\[!\[DOI\]\(https://zenodo\.org/badge/([^)]+?)\.svg\)\]\(https://doi\.org/([^)]+?)\)",
        read(readme, String)
    )
    m === nothing && return (nothing, nothing)
    return (String(something(m.captures[2])), String(something(m.captures[1])))
end

# The label of the managed README License badge, or `nothing` when the README
# carries none.
function _badge_license(target_dir::AbstractString)
    readme = joinpath(target_dir, "README.md")
    isfile(readme) || return nothing
    m = match(
        r"\[!\[License: ([^\]]+)\]\(https://img\.shields\.io/badge/",
        read(readme, String)
    )
    m === nothing && return nothing
    return String(strip(String(something(m.captures[1]))))
end

@doc """
    _detect_license(target_dir)

The SPDX licence identifier `target_dir` declares, in the canonical spelling
of its `SUPPORTED_LICENSES` entry, or `nothing` when it declares none.

The scheduled sync runs [`update`](@ref) with no `license` keyword, so the
value has to be read back from the destination or the managed README badge
would be rewritten to `$(repr(DEFAULT_LICENSE))` on every run. Matching is
case-insensitive, so a differently-spelled declaration still resolves.

The declaration is the top-level `Project.toml` `license` field. A value
outside `SUPPORTED_LICENSES` throws, since the badge is rendered from it and
the default would publish a licence claim the package never made. Pass
`license` explicitly to relabel a package on purpose.

With no field to read, the managed README badge supplies the value. The badge
is kit output rather than a declaration, so a label naming no supported
licence is warned about and ignored, leaving the sync free to rewrite it.
"""
function _detect_license(target_dir::AbstractString)
    proj = _project_string(joinpath(target_dir, "Project.toml"), "license")
    if proj !== nothing
        declared = String(strip(proj))
        spdx = _supported_license(declared)
        spdx === nothing || return spdx
        supported = join(repr.(SUPPORTED_LICENSES), ", ")
        detail = _is_spdx_id(declared) ?
            "which is not one of $supported. Add it to SUPPORTED_LICENSES " *
            "with a bundled licence text" :
            "which is not an SPDX identifier. Correct it to one of $supported"
        error(
            "Project.toml declares license $(repr(declared)), $detail, or " *
                "pass `license` explicitly to relabel the package."
        )
    end
    badge = _badge_license(target_dir)
    badge === nothing && return nothing
    spdx = _supported_license(badge)
    spdx === nothing || return spdx
    @warn(
        "README License badge names an unsupported licence and is " *
            "ignored. Set the Project.toml `license` field or pass " *
            "`license` to keep it.",
        badge
    )
    return nothing
end

# The package name and `org/repo` slug for `target_dir`, each `nothing` when
# it is neither passed nor readable from `Project.toml`.
function _package_and_repo(
        target_dir::AbstractString,
        package::Union{Nothing, AbstractString},
        repo::Union{Nothing, AbstractString},
        org::AbstractString
    )
    pkg = package === nothing ?
        _project_string(joinpath(target_dir, "Project.toml"), "name") : package
    rp = repo
    # With no `repo` passed, recover the committed slug so a package hosted
    # outside `org` keeps its badges and links on a bare resync.
    rp === nothing && (rp = _detect_repo(target_dir))
    rp === nothing && pkg !== nothing && (rp = string(org, "/", pkg, ".jl"))
    return (pkg, rp)
end

const _GITHUB_REMOTE = Regex(
    raw"github\.com[:/]+([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(?:\.git)?" *
        raw"(?:[/?#\s]|$)"
)

# The `owner/name` slug a GitHub URL points at, or `nothing`.
function _github_slug(url::AbstractString)
    m = match(_GITHUB_REMOTE, url)
    return m === nothing ? nothing : String(something(m.captures[1]))
end

@doc raw"""
    _detect_repo(target_dir)

Recover the `owner/name` repository slug from an already-scaffolded repo, so a
resync (`update` with no `repo` kwarg) does not rewrite every badge and link
to `<org>/<Package>.jl` for a package hosted elsewhere.

The managed README test badge is read first, since it names the upstream
repository even in a fork clone. A repo with no badge falls back to the
`origin` git remote. Returns `nothing` when neither names a GitHub
repository.
"""
function _detect_repo(target_dir::AbstractString)
    readme = joinpath(target_dir, "README.md")
    if isfile(readme)
        m = match(
            r"https://github\.com/([^/\s)]+/[^/\s)]+)/actions/workflows/test\.ya?ml",
            read(readme, String)
        )
        m === nothing || return String(something(m.captures[1]))
    end
    ispath(joinpath(target_dir, ".git")) || return nothing
    url = try
        strip(
            readchomp(
                pipeline(
                    Cmd(`git remote get-url origin`; dir = target_dir);
                    stderr = devnull
                )
            )
        )
    catch
        ""
    end
    return _github_slug(url)
end

@doc """
    scaffold_inputs(target_dir; package = nothing, authors = nothing,
        holder = nothing, org = $(repr(DEFAULT_ORG)), repo = nothing,
        reviewer = nothing, year = <current year>,
        license = nothing) -> NamedTuple

Resolve the placeholder substitution values for [`scaffold`](@ref) /
[`update`](@ref).

Every value defaults from the target `Project.toml` (or a sensible org default)
and is overridable by keyword, so no person, org, or repository name is baked
into a template:

  - `package` — the package name (`{{PACKAGE}}`); default the `Project.toml`
    `name`. The package UUID (`{{UUID}}`) is read from `Project.toml` `uuid`.
  - `authors` — `{{AUTHORS}}`; default the joined `Project.toml` `authors`.
  - `holder` — copyright holder (`{{HOLDER}}`); default `authors`.
  - `org` — GitHub org (`{{ORG}}`); default `$(repr(DEFAULT_ORG))`. Names the
    package's own repo: badges, docs links and the repo slug. Docs are served
    from `epiaware.org/<Repo>.jl` for `$(repr(DEFAULT_ORG))` and from
    `<org>.github.io/<Repo>.jl` otherwise. Pass the owning org for a package
    hosted elsewhere. The managed `template-sync.yaml` passes it to the scheduled
    [`update`](@ref) so it survives a resync. The reusable workflows the CI
    callers `uses:` are not among them: those always come from
    `$(repr(WORKFLOWS_ORG))/.github`, like the Code of Conduct link.
  - `repo` — `owner/name` slug (`{{REPO}}`); default `"{org}/{package}.jl"`.
  - `reviewer` — the GitHub handle (`{{REVIEWER}}`) that drives every place a
    real reviewer/code-owner is needed: the `.github/CODEOWNERS` rule
    (`* @{{REVIEWER}}`), the Dependabot `reviewers` and the version-bump
    assignee. A username or `org/team` slug — GitHub
    cannot assign a bare org. When omitted (`nothing`), the handle persisted in
    CODEOWNERS is kept, and an EpiAware package with none gets
    `$(DEFAULT_REVIEWER)`.
    Any other package gets no owner (CODEOWNERS ships a commented placeholder,
    Dependabot gets no `reviewers`), so a bare org is never hardcoded. `""`
    omits the owner for an EpiAware package too.
  - `year` — copyright year (`{{YEAR}}`); default the current year.
  - `license` — the SPDX licence identifier selecting which README badge is
    rendered and which bundled text a new `LICENSE` gets. One of
    `$(join(SUPPORTED_LICENSES, ", "))`. Default `nothing`, in which case the
    licence the repo declares is recovered and kept, falling back to
    `$(repr(DEFAULT_LICENSE))` when it declares none. A `Project.toml`
    `license` field outside the supported set is an error rather than a
    relabelling, so a sync cannot badge a package with a licence it did not
    choose. The `LICENSE` text itself is written once and never overwritten by
    [`update`](@ref).
  - `doi` / `zenodo_badge` — an optional Zenodo DOI and badge id; when both are
    given a DOI badge is added to the README "License & DOI" cell. Both default
    to `nothing`, in which case any DOI badge already committed to the README is
    recovered and preserved. Passing either supplies or overrides it.
  - `docs_timeout` — an optional docs-build job timeout in minutes for the
    managed `document.yaml` caller. Default `nothing`, which renders no `with:`
    block so the reusable's own default (45 min) applies. A package-owned
    `with:` block hand-added to `document.yaml` survives a resync (see
    `_preserve_caller_with_inputs`).
  - `ad_timeout` — an optional per-backend job timeout in minutes for the
    managed `ad.yaml` caller. Default `nothing`, which passes no
    `timeout_minutes` so the reusable's own cap applies. Set it when a
    package's slowest AD backend runs close to that cap. The value written
    into the caller's `with:` block survives a later resync that does not
    re-pass it (see `_preserve_caller_with_inputs`). The reusable ref the
    caller is pinned to must declare a `timeout_minutes` input.
  - `downgrade_timeout` — an optional job timeout in minutes for the opt-in
    `downgrade-compat` job in `test.yaml`. Default `nothing` renders no
    `timeout_minutes`, so the reusable's own default applies. Survives a resync
    that does not re-pass it, as `ad_timeout` does.
    The reusable ref the caller is pinned to must declare a `timeout_minutes`
    input.
  - `test_timeout` — an optional job timeout in minutes for each leg of the
    `test` job in `test.yaml`. Default `nothing` renders no `timeout_minutes`,
    so the reusable's own default applies. Survives a resync that does not
    re-pass it, as `ad_timeout` does.
    The reusable ref the caller is pinned to must declare a `timeout_minutes`
    input.
  - `test_os` / `test_os_pull_request` — optional runner operating systems
    for the `test` job in `test.yaml`, each a vector of strings or a single
    string, for example `test_os_pull_request = ["ubuntu-latest"]`. They are
    rendered as the caller's `os` and `os_pull_request` inputs. The second
    applies to pull request runs only, so a package can test pull requests on
    fewer systems than pushes to `main`. Default `nothing` renders nothing, so
    the reusable's own defaults apply (all three systems, and pull requests
    following `os`). Survives a resync as above. Dropping a system that
    branch protection requires leaves pull requests waiting on a check that
    never runs.
  - `test_julia_threads` / `ad_julia_threads` — an optional `julia_threads`
    input for the `test.yaml` and `ad.yaml` callers. Default `nothing`
    renders nothing, leaving the thread count unset. Survives a resync as above.
    The reusable ref the caller is pinned to must declare a `julia_threads`
    input.
  - `push_branches` — the branches whose pushes trigger the managed `test.yaml`,
    `ad.yaml`, `pre-commit.yaml`, `document.yaml` and `registrability.yaml`.
    Default `["main"]`. A repository that integrates through another branch,
    such as `dev`, passes `["main", "dev"]`. Read back from the committed
    `test.yaml`, so a bare resync keeps it. The version workflows stay on
    `main`.
  - `ad_enzyme_reverse_julia` — the Julia the Enzyme reverse backends run on in
    `ad.yaml`: the default `1.12`, a version string, or `false` to run them with
    every other backend on the newest Julia. Enzyme reverse can segfault on
    Julia 1.13 until a package marks the quantities Enzyme should not trace as
    inactive, so a package that has done that sets `false`. Survives a resync as
    above (an unpinned choice is recorded as a comment in `ad.yaml`).
  - `ad_julia_versions` — an optional list of Julia versions for the managed
    `ad.yaml` caller, as a vector of strings or a single string, for example
    `["1", "lts"]`. Each backend then runs on each version, with coverage
    from the first. Default `nothing` renders nothing, so the reusable's own
    default (Julia `1`) applies. Survives a resync as above.
    The reusable ref the caller is pinned to must declare a `julia_versions`
    input.
  - `benchmark_threads` — `JULIA_NUM_THREADS` for the benchmark workflows.
    Default `1`, or the value committed in the workflow.
  - `benchmark_layout` — how the pull request comparison runs.
    `"interleaved"` (default) runs base and pull request in one job, each in
    a fresh process from its own checkout, alternating for several rounds and
    keeping the minimum of each. `"separate"` runs each revision in its own
    job, for suites too slow for one job. Recovered from the committed
    `benchmark.yaml`.
  - `benchmark_split` — how the interleaved layout spreads the suite over a
    matrix. `"groups"` (default) gives each top-level benchmark group its own
    runner, `"none"` runs the whole suite in one job. Recovered from the
    committed `benchmark.yaml`.
  - `benchmark_rounds` — the rounds of the interleaved comparison. Default
    `2`, or the committed value. Unused with the `"separate"` layout.
  - `benchmark_history_tags` — how many of the newest tags
    `benchmark-history.yaml` benchmarks besides the pushed commit. Default `5`,
    or the committed value.
  - `benchmark_history_tiers` — the benchmark tiers `benchmark-history.yaml`
    times, as a vector of names or a comma-separated string. `"default"`, the
    tier pushes and tags time, is always included. Each other name is an
    extra tier, timed on the pushed commit once a day on a schedule only,
    never on a pull request, with `BENCHMARK_TIER` set to its name. Its
    results go to `history/tiers/<name>/results/` on the `benchmarks` branch,
    so they never replace the default tier's. Names are lowercase letters,
    digits and `_`, starting with a letter. Default `["default"]`, or the
    committed value.
  - `benchmark_history_max_samples` — an opt-in cap on the samples each
    benchmark keeps in the results `benchmark-history.yaml` publishes, for
    every tier. A benchmark with more keeps that many order statistics, evenly
    spaced from its fastest sample to its slowest, so its minimum is exact and
    its quartiles close, and the file size no longer grows with the samples
    taken. Default `0` (keep every sample), or the committed value.
  - `benchmark_regression_threshold` — an opt-in gate on the pull request
    comparison: a ratio above 1 (`1.2` means 20% slower) at or above which a
    benchmark's PR/base minimum time fails the check, after the comment is
    posted. Rendered as `BENCHMARK_REGRESSION_THRESHOLD` in `benchmark.yaml`.
    Default `nothing` (off), or the committed value. To turn it off, delete
    that line from `benchmark.yaml`.
  - `ad_shards` — an optional `Dict` of backend key => shard count, rendered as
    the caller's `shards:` input (a count above 1 splits that backend's job,
    and the reusable sets `AD_SHARD=k/n` on each part). The managed
    `test/ad/runtests.jl` deals the backend's test items across the parts
    with [`ad_shard_filter`](@ref), and `run_selected` and
    `test_working_backend` split their scenarios. Default empty, which renders
    nothing.
    The committed value is recovered on a bare resync. To remove sharding,
    delete the `shards:` line from `ad.yaml`. The reusable ref must declare a
    `shards` input.
  - `ad_backends` — the AD backends to turn on, a vector of keys (or a
    comma-separated string) from the kit's catalogue: `forwarddiff`,
    `reversediff`, `reversediff_compiled`, `enzyme_forward`, `enzyme_reverse`,
    `enzyme_forward_runtime`, `enzyme_reverse_runtime`, `mooncake_reverse`,
    `mooncake_forward` and `reactant` (which
    DifferentiationInterface cannot differentiate yet, so its job fails and
    a warning says so). It drives the README coverage table, the
    `codecov.yml` flags, the `ad.yaml` jobs and the seeded `ADFixtures`. The
    default for a never-scaffolded package is every backend except `reactant`
    and the two `*_runtime` Enzyme variants. With none passed, the set committed
    in `ad.yaml` is kept, so a bare `update` never changes it, and a backend
    added to the catalogue later stays off until the package lists it. plain
    `enzyme_*` uses `Enzyme.Forward`/`Enzyme.Reverse`; the `*_runtime` keys use
    `Enzyme.set_runtime_activity`. Unknown keys and an empty list error.

Returns a `NamedTuple` of `placeholder => value` pairs (plus `LICENSE`, the
resolved SPDX identifier).
"""
function scaffold_inputs(
        target_dir::AbstractString;
        package::Union{Nothing, AbstractString} = nothing,
        authors::Union{Nothing, AbstractString} = nothing,
        holder::Union{Nothing, AbstractString} = nothing,
        org::AbstractString = DEFAULT_ORG,
        repo::Union{Nothing, AbstractString} = nothing,
        reviewer::Union{Nothing, AbstractString} = nothing,
        year::Union{Nothing, Integer} = nothing,
        license::Union{Nothing, AbstractString} = nothing,
        docs_subdomain::Union{Nothing, Bool, AbstractString} = nothing,
        doi::Union{Nothing, AbstractString} = nothing,
        zenodo_badge::Union{Nothing, AbstractString} = nothing,
        docs_timeout::Union{Nothing, Integer} = nothing,
        ad_timeout::Union{Nothing, Integer} = nothing,
        downgrade_timeout::Union{Nothing, Integer} = nothing,
        test_timeout::Union{Nothing, Integer} = nothing,
        test_os::Union{
            Nothing, AbstractString, AbstractVector{<:AbstractString},
        } = nothing,
        test_os_pull_request::Union{
            Nothing, AbstractString, AbstractVector{<:AbstractString},
        } = nothing,
        test_julia_threads::Union{Nothing, Integer, AbstractString} = nothing,
        ad_julia_threads::Union{Nothing, Integer, AbstractString} = nothing,
        ad_julia_versions::Union{
            Nothing, AbstractString, AbstractVector{<:AbstractString},
        } = nothing,
        ad_enzyme_reverse_julia::Union{Nothing, Bool, AbstractString} = nothing,
        push_branches::Union{
            Nothing, AbstractString, AbstractVector{<:AbstractString},
        } = nothing,
        benchmark_threads::Union{Nothing, Integer} = nothing,
        benchmark_layout::Union{Nothing, AbstractString} = nothing,
        benchmark_split::Union{Nothing, AbstractString} = nothing,
        benchmark_rounds::Union{Nothing, Integer} = nothing,
        benchmark_history_tags::Union{Nothing, Integer} = nothing,
        benchmark_history_tiers::Union{
            Nothing, AbstractString, AbstractVector{<:AbstractString},
        } = nothing,
        benchmark_regression_threshold::Union{Nothing, Real} = nothing,
        benchmark_history_max_samples::Union{Nothing, Integer} = nothing,
        ad_backends::Union{Nothing, AbstractString, AbstractVector} = nothing,
        ad_shards::Union{Nothing, AbstractDict} = nothing
    )
    # The AD backends the package turns on. With none passed, the
    # committed set is recovered from `ad.yaml` so a bare sync is idempotent;
    # a never-scaffolded target gets the default set.
    ad_bs = _ad_select_backends(
        ad_backends !== nothing ? ad_backends :
            something(
                _detect_ad_backends(target_dir),
                _ad_default_backend_keys()
            )
    )
    # Keep whatever licence the repo declares, so a bare sync cannot reset a
    # non-MIT adopter's badge to the default.
    license = license === nothing ?
        something(_detect_license(target_dir), DEFAULT_LICENSE) : license
    _validate_license(license)
    proj = joinpath(target_dir, "Project.toml")
    pkg, rp = _package_and_repo(target_dir, package, repo, org)
    auth, hold = _authors_and_holder(proj, authors, holder)
    owner = _owner_inputs(target_dir, rp, org, reviewer)
    yr = year === nothing ? Dates.year(Dates.now()) : year
    uuid = _project_string(proj, "uuid")
    # A fresh UUID for the seeded ADFixtures registry skeleton (a new path
    # package). Generated once per call; the author keeps it thereafter.
    adfix_uuid = string(UUIDs.uuid4())
    docs_deploy_url, docs_url = _docs_hosting(
        target_dir, docs_subdomain, pkg, rp
    )
    # Recover any DOI persisted in the README badge block so a scheduled
    # resync keeps it instead of stripping it.
    detect_doi = doi === nothing && zenodo_badge === nothing
    resolved_doi, resolved_zenodo = if detect_doi
        _detect_doi(target_dir)
    else
        (doi, zenodo_badge)
    end
    kit_dep, kit_compat, ad_test_extra = _kit_env_lines(pkg)
    bench_opts = _benchmark_options(
        target_dir, benchmark_threads,
        benchmark_layout, benchmark_split, benchmark_rounds,
        benchmark_history_tags, benchmark_regression_threshold,
        benchmark_history_tiers, benchmark_history_max_samples
    )
    # The managed `.gitignore` tracks the package's tutorial subdir, and the
    # ad=true `codecov.yml` gate holds the status notification until all flag
    # uploads (unit + one per AD backend) are in.
    tutorials_subdir = _tutorials_subdir(target_dir)
    # Codecov counts one upload per shard, plus the unit upload.
    ad_shard_map = _ad_resolve_shards(
        ad_shards === nothing ? _detect_ad_shards(target_dir) : ad_shards,
        ad_bs; explicit = ad_shards !== nothing
    )
    enzyme_pin = _resolve_ad_enzyme_pin(target_dir, ad_enzyme_reverse_julia)
    push_branch_list = _resolve_push_branches(target_dir, push_branches)
    ad_build_count = string(
        1 + sum(get(ad_shard_map, b.tag, 1) for b in ad_bs)
    )
    return (
        PACKAGE = pkg, UUID = uuid, ADFIXTURES_UUID = adfix_uuid,
        AUTHORS = auth, HOLDER = hold, ORG = org, REPO = rp,
        REVIEWER = owner.reviewer, YEAR = string(yr), LICENSE = license,
        DOCS_DEPLOY_URL = docs_deploy_url, DOCS_URL = docs_url,
        DOCS_TIMEOUT_WITH = _docs_timeout_with(
            docs_timeout; split_deploy = _docs_split_deploy(target_dir)
        ),
        AD_TIMEOUT_LINE = _ad_timeout_line(ad_timeout),
        DOWNGRADE_TIMEOUT_LINE = _downgrade_timeout_line(downgrade_timeout),
        TEST_TIMEOUT_LINE = _test_timeout_line(test_timeout),
        TEST_OS_LINE = _test_os_line("os", test_os),
        TEST_OS_PULL_REQUEST_LINE = _test_os_line(
            "os_pull_request", test_os_pull_request
        ),
        TEST_JULIA_THREADS_LINE = _julia_threads_line(test_julia_threads),
        AD_JULIA_THREADS_LINE = _julia_threads_line(ad_julia_threads),
        AD_JULIA_VERSIONS_LINE = _ad_julia_versions_line(ad_julia_versions),
        AD_SHARDS_LINE = _ad_shards_line(ad_shard_map),
        DOI = resolved_doi, ZENODO_BADGE = resolved_zenodo,
        TUTORIALS_SUBDIR = tutorials_subdir, AD_BUILD_COUNT = ad_build_count,
        AD_CODECOV_FLAGS = _ad_codecov_flags(target_dir, ad_bs),
        AD_BACKENDS_JSON = _ad_backends_json(
            _ad_main_backends(ad_bs, enzyme_pin)
        ),
        AD_ENZYME_JOB = _ad_enzyme_job(
            ad_bs,
            string(
                _ad_shards_line(ad_shard_map), _ad_timeout_line(ad_timeout),
                _julia_threads_line(ad_julia_threads)
            ),
            enzyme_pin
        ),
        AD_BACKEND_PACKAGES = _ad_backend_packages(ad_bs),
        AD_BACKEND_DEPS = _ad_backend_deps(ad_bs),
        AD_ADTYPES_IMPORTS = _ad_adtypes_imports(ad_bs),
        AD_BACKEND_ENTRIES = _ad_backend_entries(ad_bs),
        AD_SCENARIO_TESTITEMS = _ad_scenario_testitems(ad_bs),
        AD_BACKEND_TAGS = join((b.tag for b in ad_bs), _AD_BACKEND_KEYS_SEP),
        CODEOWNERS_LINE = owner.codeowners_line,
        DEPENDABOT_REVIEWERS = owner.dependabot_reviewers,
        ASSIGNEE_DEFAULT = owner.assignee_default,
        KIT_DEP_LINE = kit_dep, KIT_COMPAT_LINE = kit_compat,
        AD_ENV_COMPAT_SECTION = _ad_compat_section(ad_bs, ad_test_extra),
        ADFIXTURES_COMPAT_SECTION = _ad_compat_section(ad_bs),
        PUSH_BRANCHES = _push_branches_flow(push_branch_list),
        KIT_SPEC = _kit_spec(_kit_pin()),
        RUNIC_VERSION = _RUNIC_VERSION,
        RUNIC_PRE_COMMIT_REV = _RUNIC_PRE_COMMIT_REV,
        # The `tests.yml` caller's Julia matrix, the reusable's own default.
        # `_apply` narrows it for an `unregistered_sources` target, which this
        # function does not know about.
        JULIA_TEST_VERSIONS = _JULIA_TEST_VERSIONS,
        LOGO_INITIAL = _logo_initial(pkg),
        BENCHMARK_THREADS = string(bench_opts.threads),
        BENCHMARK_LAYOUT = bench_opts.layout,
        BENCHMARK_SPLIT = bench_opts.split,
        BENCHMARK_ROUNDS = string(bench_opts.rounds),
        BENCHMARK_HISTORY_TAGS = string(bench_opts.history_tags),
        BENCHMARK_HISTORY_TIERS = join(bench_opts.history_tiers, ","),
        BENCHMARK_HISTORY_MAX_SAMPLES = string(bench_opts.max_samples),
        BENCHMARK_REGRESSION_THRESHOLD_LINE = _bench_threshold_line(
            bench_opts.regression_threshold
        ),
    )
end

# The package authors as the text the README and licence use, and the copyright
# holder, which is the authors unless given.
function _authors_and_holder(proj::AbstractString, authors, holder)
    names = _author_name.(_project_authors(proj))
    from_project = isempty(names) ? nothing : join(names, ", ")
    auth = authors === nothing ? from_project : authors
    return auth, holder === nothing ? auth : holder
end

# The `reviewer` handle drives the CODEOWNERS line, the Dependabot `reviewers`
# and the version bump's assignee. It must be a username or `org/team` slug:
# GitHub cannot assign a bare org, so with no handle those owners are left
# empty rather than producing PRs that error with "can't assign <org> as a
# reviewer". With no `reviewer` passed, any handle persisted in the destination
# is recovered so a scheduled resync stays idempotent. An EpiAware package with
# none persisted gets the org's standard one; `reviewer = ""` still omits it.
function _owner_inputs(target_dir::AbstractString, rp, org, reviewer)
    handle = if reviewer !== nothing
        reviewer
    else
        detected = _detect_reviewer(target_dir)
        in_org = startswith(something(rp, ""), DEFAULT_ORG * "/")
        detected === nothing && in_org ? DEFAULT_REVIEWER : detected
    end
    has_handle = handle !== nothing && !isempty(handle)
    # Active when a handle is given, else a commented placeholder.
    codeowners_line = has_handle ? string("* @", handle) :
        string(
            "# * @", org, "/maintainers  # set the `reviewer` ",
            "input to a GitHub handle to enable"
        )
    # The template carries the indent before the following `commit-message:`
    # key, so this fragment supplies only the reviewers lines themselves.
    dependabot_reviewers = has_handle ?
        string("    reviewers:\n      - \"", handle, "\"\n") : ""
    return (
        # The org stands in for a missing handle in `{{REVIEWER}}`.
        reviewer = handle === nothing ? org : handle,
        codeowners_line = codeowners_line,
        dependabot_reviewers = dependabot_reviewers,
        # A user or bot handle or empty, never the bare org: assigning an org
        # fails the update-existing-PR path with `replaceActorsForAssignable`.
        assignee_default = has_handle ? handle : "",
    )
end

# How the docs site is hosted, as the `DOCS_DEPLOY_URL` literal substituted into
# `docs/make.jl` and the bare host `DOCS_URL` for badges. The default is a
# project-pages deploy, so DocumenterVitepress derives the base from the repo
# name and no DNS is wired. A custom subdomain (`true` for `<pkg>.epiaware.org`,
# or a bespoke host string) needs a DNS record and the repo's Pages custom
# domain. With no explicit value the committed choice is recovered, so a resync
# never reverts a subdomain-hosted package and serves a CSS-less site. Only a
# never-scaffolded target falls back to the default: the kit dogfoods its own
# subdomain, every other package gets project-pages.
function _docs_hosting(target_dir::AbstractString, docs_subdomain, pkg, rp)
    choice = if docs_subdomain !== nothing
        docs_subdomain
    else
        detected = _detect_docs_subdomain(target_dir)
        detected === :missing ? (pkg == KIT_NAME ? true : nothing) : detected
    end
    sub = _resolve_docs_subdomain(choice, pkg)
    return _docs_deploy_url(sub), _docs_url(rp, sub)
end

# The kit's own `[deps]` line and `[compat]` bound for a managed environment,
# and the bounds the seeded AD environments carry for every dependency, so
# Dependabot widens a bound rather than inventing one at the current patch.
# The kit is registered in General, so it is bounded in `[compat]` rather than
# pinned by git `[sources]`. When the adopting package is the kit, its own dep
# and source already cover it and a second would make an invalid env.
function _kit_env_lines(pkg)
    is_kit = pkg == KIT_NAME
    dep = is_kit ? "" : string(KIT_NAME, " = \"", KIT_UUID, "\"\n")
    compat = is_kit ? "" : string(KIT_NAME, " = \"", KIT_COMPAT, "\"\n")
    bounds = Dict(
        "Test" => "1", "TestItemRunner" => "1.3", "TestItems" => "1",
        "FiniteDifferences" => "0.12"
    )
    is_kit || (bounds[KIT_NAME] = KIT_COMPAT)
    return dep, compat, bounds
end

# Apply placeholder substitution to `content`. A template may use any subset of
# the placeholders; each used placeholder must resolve to a non-nothing value.
function _substitute(
        content::AbstractString, inputs::NamedTuple,
        from::AbstractString
    )
    for (key, val) in pairs(inputs)
        token = "{{" * string(key) * "}}"
        occursin(token, content) || continue
        val === nothing && error(
            "template $from uses $token but no value resolved; pass it to " *
                "scaffold/update or set the target Project.toml"
        )
        content = replace(content, token => val)
    end
    return content
end

# A reusable-workflow `uses:` line in a managed CI caller, capturing the prefix
# up to and including the `@`, the workflow filename, and the pinned ref, which
# Dependabot bumps in each adopting repo. See `_preserve_reusable_refs`.
const _REUSABLE_USES =
    r"(uses:\s*\S+/\.github/\.github/workflows/([^@\s]+)@)(\S+)"

# --- freshening reusable-workflow refs -------------------------------
#
# Preserving a committed ref keeps a repo from ever going backwards, but on
# its own it also keeps it from ever moving: a package whose Dependabot is
# off, throttled, or lagging stays on whatever it first adopted. Freshening
# offers each preserved ref the newest commit that touched the workflow it
# names, and takes it only when the committed ref is strictly older.
#
# Two properties make this compose with Dependabot rather than fight it:
#
#   - The candidate is the newest commit touching *that workflow file*, not
#     the `.github` repo head, so a change to an unrelated workflow does not
#     churn a pin that already means what it says.
#   - The candidate is taken only when the committed ref is an ancestor of
#     it. This is load-bearing, not belt-and-braces: Dependabot bumps a pin to
#     the head of the referenced branch, which is normally a *descendant* of
#     the newest commit touching any one file. Freshening naively would
#     rewind every Dependabot bump — the exact revert `_preserve_reusable_refs`
#     exists to prevent.

# A 40-hex commit SHA: the only ref shape freshening moves. A branch or tag
# (`@main`, `@v1`) is a deliberate float, and no comparison against it is
# meaningful, so it is left exactly as committed.
const _SHA_REF = r"^[0-9a-f]{40}$"

_is_sha_ref(ref::AbstractString) = occursin(_SHA_REF, ref)

@doc """
    ReusableRefSource(latest, is_newer)

Where `update` learns the current ref of a shared reusable workflow. Those
workflows live in `$(WORKFLOWS_ORG)/.github`, so neither callback is told
which repository to look in.

  - `latest(workflow)` returns the newest commit SHA touching
    `.github/workflows/<workflow>` there, or `nothing` when that cannot be
    resolved.
  - `is_newer(current, latest)` returns `true` when `latest` is strictly
    ahead of `current` in that repository's history, `false` when it is not
    (identical, behind, or diverged), and `nothing` when the question cannot
    be answered — e.g. either SHA is unknown there, as for one copied from a
    fork.

Injected rather than called directly so the freshening policy is testable
without network. The default, `_gh_ref_source()`, shells out to `gh`.
"""
struct ReusableRefSource{L, N}
    latest::L
    is_newer::N
end

# One run's freshening state: the injected `source`, a decision cache keyed by
# the (workflow, committed ref) pair so each is resolved once however many
# callers share it, and the `warnings` vector `_apply` returns, so an
# unresolvable ref is reported in the sync PR rather than only in the run log.
mutable struct _RefFreshener{S}
    source::S
    cache::Dict{Tuple{String, String}, String}
    warnings::Vector{String}
end

function _RefFreshener(source, warnings::Vector{String})
    return _RefFreshener(
        source, Dict{Tuple{String, String}, String}(), warnings
    )
end

function _freshen_warn!(f::_RefFreshener, msg::AbstractString)
    push!(f.warnings, msg)
    return nothing
end

# The ref to write for `workflow`, given the one that survived preservation.
# Freshening off (`nothing`) is the identity, so every caller can stay
# unconditional.
_freshened_ref(::Nothing, ::AbstractString, ref::AbstractString) = String(ref)

function _freshened_ref(
        f::_RefFreshener, workflow::AbstractString, ref::AbstractString
    )
    key = (String(workflow), String(ref))
    haskey(f.cache, key) && return f.cache[key]
    chosen = _resolve_fresh_ref(f, workflow, ref)
    f.cache[key] = chosen
    return chosen
end

# Every branch here that is not "take the newer SHA" returns `ref` unchanged,
# so an unavailable, unauthenticated or rate-limited API degrades to today's
# preserve-only behaviour rather than throwing or writing a ref that cannot be
# justified.
function _resolve_fresh_ref(
        f::_RefFreshener, workflow::AbstractString, ref::AbstractString
    )
    _is_sha_ref(ref) || return String(ref)
    latest = f.source.latest(workflow)
    if latest === nothing || !_is_sha_ref(latest)
        _freshen_warn!(
            f, string(
                "could not resolve the newest commit for ", WORKFLOWS_ORG,
                "/.github workflow ", workflow, "; keeping the committed ref ",
                ref, ". Freshening needs `gh` on PATH and a token that can ",
                "read that repository."
            )
        )
        return String(ref)
    end
    latest == ref && return String(ref)
    newer = f.source.is_newer(ref, latest)
    if newer === nothing
        _freshen_warn!(
            f, string(
                "could not compare the committed ref ", ref, " for ", workflow,
                " against ", latest, " in ", WORKFLOWS_ORG,
                "/.github; keeping the committed ref. A ref that repository ",
                "does not know (e.g. one taken from a fork) cannot be shown ",
                "to be older."
            )
        )
        return String(ref)
    end
    # `false` covers identical, behind and diverged. Behind is the common one:
    # a Dependabot bump to the repo head already contains this workflow's
    # newest commit, so there is nothing to freshen.
    return newer ? String(latest) : String(ref)
end

# Run `gh api <endpoint> --jq <filter>`, returning its trimmed stdout or
# `nothing` when `gh` is absent, unauthenticated, offline, rate-limited, or
# the endpoint 404s. Never throws: freshening is best-effort by construction.
function _gh_api(endpoint::AbstractString, filter::AbstractString)
    Sys.which("gh") === nothing && return nothing
    out = IOBuffer()
    ok = try
        success(
            pipeline(
                `gh api $endpoint --jq $filter`;
                stdout = out, stderr = devnull
            )
        )
    catch
        false
    end
    ok || return nothing
    text = strip(String(take!(out)))
    return isempty(text) ? nothing : String(text)
end

# The newest commit touching this one workflow file, which is the point: the
# repo head would churn every adopter's pin on a change to a workflow they do
# not call. The name comes out of a committed workflow file, so it is checked
# to be a plain filename before it is spliced into an API path.
function _gh_latest_workflow_ref(workflow::AbstractString)
    occursin(r"^[A-Za-z0-9][A-Za-z0-9._-]*$", workflow) || return nothing
    path = ".github/workflows/" * workflow
    return _gh_api(
        "repos/$WORKFLOWS_ORG/.github/commits?path=$path&per_page=1",
        ".[0].sha"
    )
end

# GitHub's compare reports `head` relative to `base`, so `ahead` is exactly
# "`latest` is a strict descendant of `current`".
function _gh_ref_is_newer(current::AbstractString, latest::AbstractString)
    status = _gh_api(
        "repos/$WORKFLOWS_ORG/.github/compare/$current...$latest", ".status"
    )
    status === nothing && return nothing
    return status == "ahead"
end

_gh_ref_source() = ReusableRefSource(_gh_latest_workflow_ref, _gh_ref_is_newer)

@doc raw"""
    _preserve_reusable_refs(content, dest; freshener = nothing)

Keep the destination's existing reusable-workflow refs when
re-emitting a managed CI caller.

Dependabot owns the EpiAware/.github reusable SHAs in every adopting repo, so
a hard-pinned template would report drift every time Dependabot moved the live
pin. When the destination already pins a ref for the same reusable, that ref
wins and only the rest of the caller body is re-applied; on first adoption the
template's seed ref is used.

A `freshener` (see `_RefFreshener`) then offers each surviving ref the newest
commit that touched the workflow it names, and takes it only when the ref
held here is strictly older. Preserving is still the floor: freshening can
move a ref forwards, never back.
"""
function _preserve_reusable_refs(
        content::AbstractString, dest::AbstractString;
        freshener::Union{Nothing, _RefFreshener} = nothing
    )
    occursin(_REUSABLE_USES, content) || return content
    existing = Dict{String, String}()
    if isfile(dest)
        for line in eachline(dest)
            m = match(_REUSABLE_USES, line)
            m === nothing && continue
            existing[_captured(m, 2)] = _captured(m, 3)
        end
    end
    # Nothing committed to preserve and no freshener: the template's own seeds
    # already are the answer.
    isempty(existing) && freshener === nothing && return content
    return replace(
        content,
        _REUSABLE_USES => function (s)
            m = match(_REUSABLE_USES, s)
            m === nothing && return String(s)
            prefix = String(something(m.captures[1]))
            workflow = String(something(m.captures[2]))
            seed = String(something(m.captures[3]))
            ref = get(existing, workflow, seed)
            return prefix * _freshened_ref(freshener, workflow, ref)
        end
    )
end

# A third-party action `uses:` pin in a managed workflow (e.g.
# `actions/checkout@v7`, `julia-actions/cache@v3`), capturing the prefix up to
# the action path, the action path, and the pinned ref. Local `./…` actions
# carry no `@ref` and never match; the org reusable callers do match this shape
# but are skipped in favour of `_preserve_reusable_refs`.
const _ACTION_USES = r"(uses:[ \t]*)([A-Za-z0-9][A-Za-z0-9._/-]*)@(\S+)"

@doc raw"""
    _preserve_action_pins(content, dest)

Keep the destination's existing third-party action pins when re-emitting a
managed workflow.

Dependabot owns the github-actions pins in every adopting repo, so a template
that hard-pins `actions/checkout@v7` would revert a Dependabot bump on every
resync — and when template-sync re-applies on a branch it did not open, that
revert rides silently into the merge. The destination's pin wins and
only the rest of the workflow is re-applied. Mirrors
`_preserve_reusable_refs`, which owns the org reusable-caller lines.
"""
function _preserve_action_pins(content::AbstractString, dest::AbstractString)
    occursin(_ACTION_USES, content) || return content
    isfile(dest) || return content
    existing = Dict{String, String}()
    for line in eachline(dest)
        # Reusable-workflow callers are `_preserve_reusable_refs`' job.
        occursin(_REUSABLE_USES, line) && continue
        m = match(_ACTION_USES, line)
        m === nothing && continue
        existing[_captured(m, 2)] = _captured(m, 3)
    end
    isempty(existing) && return content
    return replace(
        content,
        _ACTION_USES => function (s)
            occursin(_REUSABLE_USES, s) && return String(s)
            m = match(_ACTION_USES, s)
            m === nothing && return String(s)
            prefix = String(something(m.captures[1]))
            action = String(something(m.captures[2]))
            seed = String(something(m.captures[3]))
            return prefix * action * "@" * get(existing, action, seed)
        end
    )
end

# A managed CI caller job's reusable `uses:` line, any interspersed
# blank/comment lines, its optional `with:` block, and the following `secrets:`
# key. Group 3 is the preserved region; group 4 (the `with:` indent) is used
# only via the `\4` backreference, requiring input lines to be indented deeper
# than `with:` so the match does not swallow the sibling `secrets:` line. The
# lazy leading comment/blank run lets a documented override survive when a
# rationale comment sits between `uses:` and `with:`. See
# `_preserve_caller_with_inputs`.
const _CALLER_JOB = Regex(
    join(
        [
            raw"(uses:[ \t]*\S+/\.github/\.github/workflows/",
            raw"([^@\s]+)@\S+\r?\n)",
            raw"((?:[ \t]*(?:#[^\r\n]*)?\r?\n)*?",
            raw"(?:([ \t]+)with:\r?\n(?:\4[ \t]+\S.*\r?\n?)*)?)",
            raw"([ \t]*secrets:|(?m:(?=^[ ]{2}[\w-]+:|^\S|\z)))",
        ]
    )
)

# A `uses:` line repointed at a repo-local reusable *workflow* rather than the
# org's shared `.github` reusable. The `.github/workflows/` segment is
# load-bearing: several bundled templates call a repo-local *composite action*
# (`uses: ./.github/actions/<name>`) with its own `with:` block, a routine
# shape that must not be mistaken for the caller-job override this warns about.
#
# Matches `uses:` directly rather than scanning forward from a job-name line: a
# free-form line-skip prefix caused catastrophic backtracking on multi-job
# files, because false candidate starts (e.g. `concurrency:`'s nested keys)
# sent the lazy skip hunting to end-of-file on every attempt.
# `_warn_local_caller_override!` recovers the job name by a plain backward
# scan instead. Group 3 is the `with:` indent, used via `\3` exactly as in
# `_CALLER_JOB`.
const _LOCAL_CALLER_JOB = Regex(
    join(
        [
            raw"(uses:[ \t]*\.{1,2}/\.github/workflows/[^@\s]+\.ya?ml\r?\n)",
            raw"((?:[ \t]*(?:#[^\r\n]*)?\r?\n)*?",
            raw"(?:([ \t]+)with:\r?\n(?:\3[ \t]+\S.*\r?\n?)*)?)",
        ]
    )
)

# A non-empty `with:` block, telling a local caller that carries package-owned
# inputs (about to be lost) from one a resync would drop nothing from.
const _LOCAL_CALLER_HAS_INPUTS = r"with:\r?\n[ \t]+\S"

# A job's name: a bare `^  <name>:` line. Used to recover which job a
# `_LOCAL_CALLER_JOB` match belongs to by searching backward from the match.
const _JOB_NAME_LINE = r"(?m)^  ([\w-]+):[ \t]*(?:#[^\r\n]*)?\r?$"

# Keeping a package-owned `with:` block across `update()`. A package can
# override a reusable's defaults by adding a `with:` block to a managed caller;
# the template carries none for those jobs, so re-emitting it verbatim would
# drop the override. As in `_preserve_reusable_refs` the destination wins, and
# only the rest of the caller is re-applied.
#
# Where the template does render its own `with:` block (e.g. `ad.yaml`'s
# `backends:` passthrough from `_AD_BACKENDS`) those are managed values, so the
# blocks are merged per key: the template wins on a key it renders, and
# a key only the package carries is kept.

# The lines of a caller's preserved region, split into leading blank/comment
# lines and the `with:` inputs. `indent` is the `with:` line's indent, or
# `nothing` when there is no block. Each input is `key => lines`, keeping
# deeper continuation lines with their key so a block/list value survives. A
# comment/blank line is buffered and attached to the key it *precedes*, by the
# convention that a rationale comment documents the key below it; `trailing`
# catches any left dangling at the end. Attaching to the preceding key instead
# dropped the comment when that key was seeded and duplicated it onto the next
# template key.
function _parse_with_block(chunk::AbstractString)
    head = String[]
    inputs = Pair{String, Vector{String}}[]
    indent = nothing
    pending = String[]
    lines = split(chunk, '\n')
    endswith(chunk, "\n") && !isempty(lines) && pop!(lines)
    for line in lines
        if indent === nothing
            m = match(r"^([ \t]+)with:[ \t]*\r?$", line)
            if m === nothing
                push!(head, String(line))
            else
                indent = String(something(m.captures[1]))
            end
            continue
        end
        key = match(r"^[ \t]+([A-Za-z0-9_.-]+):", line)
        if key !== nothing
            name = String(something(key.captures[1]))
            push!(inputs, name => vcat(pending, String[String(line)]))
            empty!(pending)
        elseif occursin(r"^[ \t]*#", line) || isempty(strip(line))
            push!(pending, String(line))  # comment/blank: attach to next key
        elseif !isempty(inputs)
            push!(last(inputs).second, String(line))  # value continuation
        end
    end
    return (head = head, indent = indent, inputs = inputs, trailing = pending)
end

# Render a caller's preserved region back from its parts. `trailing` has no
# default: a default would generate an unreachable, uncovered 3-arg method.
function _render_with_block(
        head::Vector{String}, indent::AbstractString,
        inputs::Vector{Pair{String, Vector{String}}},
        trailing::Vector{String}
    )
    lines = copy(head)
    push!(lines, indent * "with:")
    for (_, value) in inputs
        append!(lines, value)
    end
    append!(lines, trailing)
    return join(lines, "\n") * "\n"
end

# Inputs the template *seeds* rather than manages: the kit supplies a default
# and a destination naming the key keeps its own value. Every other
# template-rendered key is managed and wins on merge. The Julia matrix
# differs in kind: which versions to test is a package's call, and
# the kit's stake is only that an `unregistered_sources` package does not test
# below the floor its pins need. So it seeds `_julia_test_versions` and
# `_julia_versions_below_floor` warns when such a package's override reaches
# back below the floor.
#
# Scoped to the reusable that renders the key, not global by name: another
# caller rendering a same-named key stays fully managed, since a bare-name
# set would un-manage that too.
const _WITH_SEED_DEFAULT_KEYS = Dict(
    "tests.yml" => Set(["julia_versions"]),
    "downgrade.yml" => Set(["julia_version"])
)

function _seed_default_keys(workflow::AbstractString)
    return get(_WITH_SEED_DEFAULT_KEYS, workflow, Set{String}())
end

# Caller inputs the kit renders only when set and recovers itself on a bare
# resync, keyed by reusable workflow. `ad.yml`'s `shards` comes from
# `_detect_ad_shards`, which drops shards for a backend that is turned off.
const _KIT_OPTIONAL_WITH_KEYS = Dict("ad.yml" => ("shards",))

# Merge the template's `with:` block (`seed`) with the destination's, keeping
# every key the template manages, letting the destination win on a seed-default
# key it names (scoped to `workflow`, the reusable being called), and appending
# the keys only the package carries.
function _merge_with_blocks(
        seed::AbstractString, existing::AbstractString,
        workflow::AbstractString = ""
    )
    s = _parse_with_block(seed)
    e = _parse_with_block(existing)
    e.indent === nothing && return seed
    # The template renders no `with:` for this job, so the whole block is a
    # package override: the destination's region stands, rationale comments
    # included.
    s.indent === nothing && return existing
    seeded = Set(first(p) for p in s.inputs)
    named = Dict(first(p) => p for p in e.inputs)
    # A seed-default key the destination names is the package's, comments and
    # all; every other seeded key is the kit's.
    defaults = _seed_default_keys(workflow)
    overridden = Set(k for k in keys(named) if k in defaults)
    merged = Pair{String, Vector{String}}[]
    for p in s.inputs
        key = first(p)
        push!(merged, key in overridden ? named[key] : p)
    end
    # A key the kit renders only when set is the kit's even when absent:
    # keeping the committed one would revive a value the kit dropped.
    kit_only = get(_KIT_OPTIONAL_WITH_KEYS, workflow, ())
    extra = [
        p for p in e.inputs if !(first(p) in seeded) && !(first(p) in kit_only)
    ]
    # A genuinely dangling comment in the destination (no key follows it) is
    # package-owned unmatched content, exactly like an extra key — keep it
    # alongside the seed's own trailing lines (if any) rather than dropping it.
    trailing = isempty(e.trailing) ? s.trailing : vcat(s.trailing, e.trailing)
    # The destination's leading comments are its rationale for an override
    #: a key only the package carries, or a seed-default key it names.
    # They are kept only when the block holds one. A block of managed keys
    # alone has nothing of the package's to explain, so its head is the
    # template's to re-render, and a comment the template has since reworded
    # does not linger beside the new wording in every adopter. Of a kept head,
    # only the lines the template does not emit itself survive: appending it
    # wholesale would re-append the template's own comments on every sync,
    # growing the file without bound.
    overrides = !isempty(extra) || !isempty(overridden)
    extra_head = overrides ? [l for l in e.head if !(l in s.head)] : String[]
    head = vcat(s.head, extra_head)
    isempty(extra) && isempty(e.trailing) && isempty(overridden) &&
        isempty(extra_head) && return seed
    return _render_with_block(head, s.indent, vcat(merged, extra), trailing)
end

@doc raw"""
    _preserve_compat(content, dest)

Keep the destination's committed `[compat]` bounds when re-emitting a managed
`Project.toml`.

Dependabot widens these bounds in every adopting repo, as it bumps action
pins and reusable refs. Re-applying the template's bound would revert that
bump on each sync and fail the drift check. Dependabot widens by appending
versions, so a committed bound that starts with the template's bound wins.
A committed bound that does not is replaced, so the kit can still raise a
floor. Runic is never kept: its floor is shared with the pre-commit hook,
and the two must move together.
"""
function _preserve_compat(content::AbstractString, dest::AbstractString)
    endswith(dest, "Project.toml") || return content
    isfile(dest) || return content
    committed = _compat_entries(read(dest, String))
    isempty(committed) && return content
    in_compat = false
    lines = map(split(content, '\n')) do line
        if startswith(line, '[')
            in_compat = strip(line) == "[compat]"
            return String(line)
        end
        in_compat || return String(line)
        m = match(_COMPAT_ENTRY, line)
        m === nothing && return String(line)
        name = String(something(m.captures[1]))
        seeded = String(something(m.captures[2]))
        kept = get(committed, name, nothing)
        (kept === nothing || name in _KIT_OWNED_COMPAT) && return String(line)
        _extends_bound(kept, seeded) || return String(line)
        return string(name, " = \"", kept, "\"")
    end
    return join(lines, '\n')
end

# The `[deps]`, `[sources]` and `[compat]` entries a package added to a managed
# environment it also needs: a hard dependency pinned by git `[sources]`, for
# instance, which the JET environment must resolve like the package does.
# Re-emitting the template would drop them, so the committed entries the
# template does not render are kept, except the kit's own, which the kit
# manages (a leftover git pin on it is fixed, not kept). Only the JET
# environment, whose package dependencies are the package's own.
const _EXTRAS_ENVS = r"[/\\]test[/\\]jet[/\\]Project\.toml$"
const _EXTRAS_TABLES = ("deps", "sources", "compat")

# The single-line `key = value` entries of each table in a TOML text.
function _table_entries(text::AbstractString)
    tables = Dict{String, Vector{Pair{String, String}}}()
    current = nothing
    for line in eachline(IOBuffer(text))
        h = match(r"^\[([^\]]+)\]\s*$", line)
        if h !== nothing
            current = String(something(h.captures[1]))
            continue
        end
        current === nothing && continue
        m = match(r"^([A-Za-z0-9_.-]+)\s*=", line)
        m === nothing && continue
        push!(
            get!(tables, current, Pair{String, String}[]),
            String(something(m.captures[1])) => String(line)
        )
    end
    return tables
end

function _preserve_env_extras(content::AbstractString, dest::AbstractString)
    occursin(_EXTRAS_ENVS, dest) || return content
    isfile(dest) || return content
    committed = _table_entries(read(dest, String))
    rendered = _table_entries(content)
    lines = split(String(content), '\n')
    for table in _EXTRAS_TABLES
        rendered_pairs = get(rendered, table, Pair{String, String}[])
        have = Set(first(p) for p in rendered_pairs)
        extra = [
            last(p) for p in get(committed, table, Pair{String, String}[])
                if !(first(p) in have) && first(p) != KIT_NAME
        ]
        isempty(extra) && continue
        header = findfirst(==("[" * table * "]"), lines)
        if header === nothing
            while !isempty(lines) && isempty(last(lines))
                pop!(lines)
            end
            append!(lines, ["", "[" * table * "]"], extra, [""])
            continue
        end
        stop = something(
            findnext(l -> startswith(l, "["), lines, header + 1),
            length(lines) + 1
        )
        # After the table's last entry, ahead of any trailing blank lines.
        at = stop
        while at - 1 > header && isempty(lines[at - 1])
            at -= 1
        end
        splice!(lines, at:(at - 1), extra)
    end
    return join(lines, '\n')
end

# --- package-local blocks in managed files ----------------------------------
#
# A package may need a few lines the template does not carry (a guard, an extra
# step, a workaround). Fenced between the two marker lines below, in whatever
# comment syntax the file uses, they survive a sync. The block is put back after
# the line it followed in the committed file, found in the re-rendered text by
# its stripped content; a block whose anchor line is gone goes at the end of the
# file. Everything outside the markers stays the template's.
const _LOCAL_BLOCK_START = "epiaware-local:start"
const _LOCAL_BLOCK_END = "epiaware-local:end"

# `(anchor, nth, lines)` for each local block in `text`: the nearest non-blank
# line before it that is not itself in a block (`""` at the top of the file),
# which occurrence of that line (by stripped content) the block followed, and
# the block's lines, markers included. A start marker with no end keeps the
# rest of the file, so nothing is silently dropped.
function _local_blocks(text::AbstractString)
    blocks = Tuple{String, Int, Vector{String}}[]
    anchor = ""
    seen = Dict{String, Int}()
    open_block = nothing
    open_anchor = ("", 0)
    for raw in split(text, '\n')
        line = String(rstrip(raw, '\r'))
        if open_block === nothing
            if occursin(_LOCAL_BLOCK_START, line)
                open_block = String[line]
                nth_seen = isempty(anchor) ? 0 : get(seen, anchor, 0)
                open_anchor = (anchor, nth_seen)
            elseif !isempty(strip(line))
                anchor = String(strip(line))
                seen[anchor] = get(seen, anchor, 0) + 1
            end
        else
            push!(open_block, line)
            if occursin(_LOCAL_BLOCK_END, line)
                push!(blocks, (open_anchor..., open_block))
                open_block = nothing
            end
        end
    end
    open_block === nothing || push!(blocks, (open_anchor..., open_block))
    return blocks
end

function _preserve_local_blocks(content::AbstractString, dest::AbstractString)
    isfile(dest) || return content
    committed = read(dest, String)
    occursin(_LOCAL_BLOCK_START, committed) || return content
    blocks = _local_blocks(committed)
    isempty(blocks) && return content
    lines = split(String(content), '\n')
    for (anchor, nth, block) in reverse(blocks)
        # A block the template already carries is left, so a repeat is stable.
        occursin(join(block, '\n'), content) && continue
        at = 0
        if !isempty(anchor)
            hits = findall(l -> strip(l) == anchor, lines)
            if length(hits) >= nth && nth > 0
                at = hits[nth]
            else
                @warn(
                    "A package-local block's anchor line is no longer in " *
                        "the template, so the block was put at the end of " *
                        "$dest",
                    anchor
                )
                # Ahead of the trailing newline.
                at = length(lines) - (isempty(last(lines)) ? 1 : 0)
            end
        end
        splice!(lines, (at + 1):at, block)
    end
    return join(lines, '\n')
end

# Compat bounds the kit always sets itself in a managed environment.
const _KIT_OWNED_COMPAT = ("Runic",)

# Whether `kept` is `seeded` with further versions appended, as Dependabot
# widens a bound. An identical bound counts.
function _extends_bound(kept::AbstractString, seeded::AbstractString)
    k = strip.(split(kept, ','))
    s = strip.(split(seeded, ','))
    return length(k) >= length(s) && k[1:length(s)] == s
end

# One `name = "bound"` line of a `[compat]` table.
const _COMPAT_ENTRY = r"^([A-Za-z_][A-Za-z0-9_]*)\s*=\s*\"([^\"]*)\"\s*$"

# The `[compat]` entries of a Project.toml's text, by dependency name.
function _compat_entries(text::AbstractString)
    out = Dict{String, String}()
    in_compat = false
    for line in eachline(IOBuffer(text))
        if startswith(line, '[')
            in_compat = strip(line) == "[compat]"
            continue
        end
        in_compat || continue
        m = match(_COMPAT_ENTRY, line)
        m === nothing && continue
        out[String(something(m.captures[1]))] = String(something(m.captures[2]))
    end
    return out
end

# The `downstreams:` input of the managed `downstream.yaml` caller: its indent
# and key (group 1) and its single-line value (group 2). Only that one template
# renders the key, so the `occursin` guard in `_preserve_downstreams` scopes the
# pass to it.
const _DOWNSTREAMS_INPUT = r"(?m)^([ \t]+downstreams:[ \t]*)(\S.*?)[ \t]*$"

@doc raw"""
    _preserve_downstreams(content, dest)

Keep the destination's reverse-dependency list when re-emitting the managed
`downstream.yaml`.

Which packages depend on this one is a fact about the adopting package, not a
standard the kit sets, but re-applying the template's `downstreams: '[]'` seed
reset an adopter's list on every sync. So the committed value wins, as
in `_preserve_reusable_refs`. Preferable to marking the whole file
package-owned, which would stop it tracking the standard for one line.

A bespoke pass rather than a `_preserve_caller_with_inputs` case: that keys
off the `uses:`→`with:`→`secrets:` shape, which this caller does not have (it
puts `secrets:` first), and the template renders the key itself so
`_merge_with_blocks` would let the seed win.
"""
function _preserve_downstreams(content::AbstractString, dest::AbstractString)
    occursin(_DOWNSTREAMS_INPUT, content) || return content
    isfile(dest) || return content
    m = match(_DOWNSTREAMS_INPUT, read(dest, String))
    m === nothing && return content
    value = String(something(m.captures[2]))
    return replace(
        content,
        _DOWNSTREAMS_INPUT => function (s)
            mm = match(_DOWNSTREAMS_INPUT, s)
            mm === nothing && return String(s)
            return String(something(mm.captures[1])) * value
        end
    )
end

function _preserve_caller_with_inputs(
        content::AbstractString,
        dest::AbstractString
    )
    occursin(_CALLER_JOB, content) || return content
    isfile(dest) || return content
    # Keyed by reusable and job, so two jobs calling the same reusable (the
    # AD caller's pinned Enzyme job) each keep their own block.
    existing = Dict{Tuple{String, String}, String}()
    first_block = Dict{String, String}()
    committed = read(dest, String)
    for m in eachmatch(_CALLER_JOB, committed)
        block = String(something(m.captures[3], ""))
        isempty(block) && continue
        get!(first_block, String(something(m.captures[2])), block)
        job = _caller_job_name(committed, m)
        existing[(String(something(m.captures[2])), job)] = block
    end
    isempty(existing) && return content
    out = IOBuffer()
    last = 1
    for m in eachmatch(_CALLER_JOB, content)
        write(out, SubString(content, last, m.offset - 1))
        prefix = String(something(m.captures[1]))
        workflow = String(something(m.captures[2]))
        seed = String(something(m.captures[3], ""))
        suffix = String(something(m.captures[5]))
        job = _caller_job_name(content, m)
        kept = get(existing, (workflow, job), "")
        if isempty(kept)
            # A job new to the committed file (the pinned Enzyme job, for an
            # adopter synced before it existed) inherits the package's inputs
            # from the first committed job calling the same reusable, less the
            # Julia versions, which the pin owns.
            kept = _without_julia_versions(get(first_block, workflow, ""))
        end
        replacement = isempty(kept) ? seed :
            _merge_with_blocks(seed, kept, workflow)
        write(out, prefix, replacement, suffix)
        last = m.offset + ncodeunits(m.match)
    end
    write(out, SubString(content, last))
    return String(take!(out))
end

# A `with:` block less the keys that choose the Julia versions.
function _without_julia_versions(block::AbstractString)
    isempty(block) && return String(block)
    parsed = _parse_with_block(block)
    parsed.indent === nothing && return String(block)
    inputs = [
        p for p in parsed.inputs
            if !(first(p) in ("julia_versions", "julia-version"))
    ]
    return _render_with_block(
        parsed.head, parsed.indent, inputs, parsed.trailing
    )
end

# The job a `_CALLER_JOB` match belongs to: the nearest `^  <name>:` line
# before it, found by a plain backward scan (see `_LOCAL_CALLER_JOB`).
function _caller_job_name(text::AbstractString, m::RegexMatch)
    job = ""
    for jm in eachmatch(_JOB_NAME_LINE, SubString(text, 1, m.offset - 1))
        job = String(something(jm.captures[1]))
    end
    return job
end

@doc raw"""
    _warn_local_caller_override!(warnings, to, dest)

Warn when the committed `to` (the managed workflow at relative path `dest`)
carries a caller job repointed at a repo-local reusable workflow with its own
`with:` inputs — a shape `_preserve_caller_with_inputs` cannot see, so the
resync silently drops those inputs and reverts the job to the shared reusable.

`_CALLER_JOB` matches only `uses: <org>/.github/.github/workflows/<file>@<ref>`.
A package needing an input the shared reusable does not expose points the
caller at a local copy instead, which never matches, so `_emit` re-renders the
job from the template and the inputs are gone with nothing to say so.

This does not change what is emitted; it only makes the loss visible in
`warnings` (logged by `_apply` unless suppressed), one message per matching
job, so it surfaces in the sync PR rather than as an unrelated-looking red check days later.
"""
function _warn_local_caller_override!(
        warnings::Vector{String},
        to::AbstractString, dest::AbstractString
    )
    isfile(to) || return nothing
    text = read(to, String)
    for m in eachmatch(_LOCAL_CALLER_JOB, text)
        block = String(something(m.captures[2], ""))
        occursin(_LOCAL_CALLER_HAS_INPUTS, block) || continue
        # The nearest `^  <name>:` line before the match: a plain backward
        # scan, not a free-form in-regex skip (see `_LOCAL_CALLER_JOB`).
        prefix = SubString(text, 1, m.offset - 1)
        job = nothing
        for jm in eachmatch(_JOB_NAME_LINE, prefix)
            job = String(something(jm.captures[1]))
        end
        job === nothing && continue
        msg = string(
            dest, " job \"", job, "\" has `uses:` pointing at a ",
            "repo-local reusable workflow with its own `with:` inputs. ",
            "`_CALLER_JOB` only keys the org's shared reusable, so this ",
            "job cannot be preserved — the next resync will silently drop ",
            "those inputs and revert it to the shared reusable."
        )
        push!(warnings, msg)
    end
    return nothing
end

# Make an emitted file writable by its owner. A `Pkg.add`ed kit ships
# its templates in the read-only depot, so `cp` hands the destination mode 444
# and the adopting repo cannot edit its own managed files.
function _make_writable(path::AbstractString)
    isfile(path) || return nothing
    mode = filemode(path)
    mode & 0o200 == 0 && chmod(path, mode | 0o200)
    return nothing
end

# The template's text as the kit would render it: placeholders substituted
# when the template takes substitution, verbatim otherwise. `_emit`'s
# `_preserve_*` passes are not applied — they merge the destination's own pins
# back in, so they say nothing about what the template itself contains, which
# is what the callers here ask about.
function _render(from::AbstractString, substitute::Bool, inputs::NamedTuple)
    text = read(from, String)
    return substitute ? _substitute(text, inputs, from) : text
end

# Copy one template to `to`, substituting placeholders when requested. Managed
# workflows additionally keep the destination's reusable-workflow refs, action
# pins, package-owned `with:` inputs and reverse-dependency list (see the
# `_preserve_*` passes), so neither a Dependabot bump nor a deliberate caller
# override is reverted.
function _emit(
        from::AbstractString, to::AbstractString, substitute::Bool,
        inputs::NamedTuple; freshener::Union{Nothing, _RefFreshener} = nothing
    )
    mkpath(dirname(to))
    # A previous sync from a read-only depot may have left `to` unwritable, so
    # restore the write bit before rewriting it.
    _make_writable(to)
    if substitute
        content = _substitute(read(from, String), inputs, from)
        content = _preserve_reusable_refs(content, to; freshener = freshener)
        content = _preserve_action_pins(content, to)
        content = _preserve_caller_with_inputs(content, to)
        content = _preserve_downstreams(content, to)
        content = _preserve_compat(content, to)
        content = _preserve_env_extras(content, to)
        content = _preserve_local_blocks(content, to)
        write(to, content)
    elseif endswith(to, ".yaml") || endswith(to, ".yml")
        # A verbatim workflow still keeps its Dependabot-bumped action pins.
        write(
            to,
            _preserve_local_blocks(
                _preserve_action_pins(read(from, String), to), to
            )
        )
    elseif isfile(to) && occursin(_LOCAL_BLOCK_START, read(to, String))
        write(to, _preserve_local_blocks(read(from, String), to))
    else
        cp(from, to; force = true)
    end
    _make_writable(to)
    return nothing
end

# --- package-owned LICENSE (write-once) -------------------------------------
#
# The `license` input selects a bundled `templates/LICENSE.<spdx>`, written
# once with `{{YEAR}}`/`{{HOLDER}}` filled. `update` never touches it, so a
# package that deliberately switches licence is not reverted on a sync.

# Write the selected LICENSE to `target_dir` if the repo carries no licence
# file yet (write-once). Any of `LICENSE_FILENAMES` counts, so a repo
# following the GNU `COPYING` convention keeps the one it has rather than
# gaining a second. `inputs` supplies `LICENSE` (the SPDX id) plus the
# `{{YEAR}}`/`{{HOLDER}}` values.
# Returns `:created`, `:preserved` (already present), or `:skipped`.
function _apply_license(target_dir::AbstractString, inputs::NamedTuple)
    _license_file(target_dir) === nothing || return :preserved
    dest = joinpath(target_dir, "LICENSE")
    spdx::String = String(inputs.LICENSE)::String
    from = joinpath(_templates_dir(), string("LICENSE.", spdx))
    isfile(from) || error("missing bundled LICENSE template for $spdx at $from")
    write(dest, _substitute(read(from, String), inputs, from))
    return :created
end

# The text of a Project.toml above its first table, where the package-level keys
# sit.
function _top_level_text(proj::AbstractString)
    text = read(proj, String)
    m = match(r"(?m)^\s*\[", text)
    return m === nothing ? text : text[1:(m.offset - 1)]
end

# The supported SPDX identifier a licence text carries, or `nothing`.
function _license_from_text(text::AbstractString)
    occursin(r"(?i)\bMIT License\b", text) && return "MIT"
    occursin(r"(?i)Apache License.{0,40}Version 2\.0"s, text) &&
        return "Apache-2.0"
    occursin(r"(?i)GNU GENERAL PUBLIC LICENSE.{0,40}Version 2"s, text) &&
        return "GPL-2.0-or-later"
    return nothing
end

# The `license` field of the root Project.toml is the declaration the licence
# badge and every later sync read back (see `_detect_license`). A package
# without one gets the resolved licence written once, after `uuid`/`authors`
# and before `version`; a field already there is the package's own and is never
# touched. Returns `:injected`, `:preserved` or `:skipped` (no Project.toml).
function _apply_license_field(target_dir::AbstractString, spdx::AbstractString)
    proj = joinpath(target_dir, "Project.toml")
    isfile(proj) || return :skipped
    occursin(r"(?m)^\s*license\s*=", _top_level_text(proj)) && return :preserved
    # A committed licence file decides the identifier; one the kit does not
    # recognise is left for the package to declare.
    file = _license_file(target_dir)
    if file !== nothing
        spdx = something(_license_from_text(read(file, String)), "")
        isempty(spdx) && return :skipped
    end
    lines = split(read(proj, String), '\n')
    first_table = findfirst(l -> occursin(r"^\s*\[", l), lines)
    top = something(first_table, length(lines) + 1)
    version = findfirst(
        l -> occursin(r"^\s*version\s*=", l), lines[1:(top - 1)]
    )
    at = version === nothing ? top : version
    # Never ahead of the first key, and never after a trailing blank line.
    while at > 1 && isempty(lines[at - 1]) && version === nothing
        at -= 1
    end
    insert!(lines, at, string("license = \"", spdx, "\""))
    write(proj, join(lines, '\n'))
    return :injected
end

# --- managed README badge block ---------------------------------------------
#
# The README body is package-owned, but the standard badge set is managed: it
# lives between the markers below and is (re)rendered from the placeholder
# inputs on every scaffold/update, so an adopting package gets and keeps the
# standard badges automatically. Nothing outside the markers is touched.

const BADGES_START = "<!-- badges:start -->"
const BADGES_END = "<!-- badges:end -->"

# The single source of truth for the kit's per-backend AD infra: the README
# coverage-flag badge table, the `codecov.yml` `ad-*` flags and
# `AD_BUILD_COUNT` gate, and the `backends` input the `ad.yaml` caller passes
# to the org reusable, so the actual CI matrix is driven from here too. Add,
# remove or reorder a backend and all of those regenerate on the next sync.
#
#   - `alt`: the `cov <alt>` badge alt text.
#   - `header`: the coverage-flag table column heading, and the AD job's
#     display name in the reusable workflow.
#   - `slug`: the `ad-*` codecov flag / reusable-workflow `flag`.
#   - `tag`: the `@testitem` tag `test/ad/runtests.jl` filters on, and the
#     reusable's `tag` selecting which backend to test.
#   - `pkg`: the package the backend loads from (Enzyme forward/reverse share
#     one), used to derive `test/ad/setup.jl`'s `using` line.
const _AD_BACKENDS = [
    (
        alt = "ForwardDiff", header = "ForwardDiff",
        slug = "ad-forwarddiff", tag = "forwarddiff", pkg = "ForwardDiff",
    ),
    (
        alt = "ReverseDiff", header = "ReverseDiff (tape)",
        slug = "ad-reversediff", tag = "reversediff", pkg = "ReverseDiff",
    ),
    (
        alt = "ReverseDiff compiled", header = "ReverseDiff (compiled)",
        slug = "ad-reversediff-compiled", tag = "reversediff_compiled",
        pkg = "ReverseDiff",
    ),
    (
        alt = "Enzyme forward", header = "Enzyme forward",
        slug = "ad-enzyme-forward", tag = "enzyme_forward", pkg = "Enzyme",
    ),
    (
        alt = "Enzyme reverse", header = "Enzyme reverse",
        slug = "ad-enzyme-reverse", tag = "enzyme_reverse", pkg = "Enzyme",
    ),
    (
        alt = "Enzyme forward (runtime)",
        header = "Enzyme forward (runtime)",
        slug = "ad-enzyme-forward-runtime", tag = "enzyme_forward_runtime",
        pkg = "Enzyme", default = false,
    ),
    (
        alt = "Enzyme reverse (runtime)",
        header = "Enzyme reverse (runtime)",
        slug = "ad-enzyme-reverse-runtime", tag = "enzyme_reverse_runtime",
        pkg = "Enzyme", default = false,
    ),
    (
        alt = "Mooncake reverse", header = "Mooncake reverse",
        slug = "ad-mooncake-reverse", tag = "mooncake_reverse",
        pkg = "Mooncake",
    ),
    (
        alt = "Mooncake forward", header = "Mooncake forward",
        slug = "ad-mooncake-forward", tag = "mooncake_forward",
        pkg = "Mooncake",
    ),
    (
        alt = "Reactant", header = "Reactant",
        slug = "ad-reactant", tag = "reactant", pkg = "Reactant",
        default = false,
    ),
]

# Which backends a package turns on is its own choice (`ad_backends`).
# `default = false` marks a core backend that a fresh scaffold leaves off
# (Reactant, and the Enzyme runtime-activity variants), so adding it to the
# catalogue never changes an existing package's CI on a bare sync. An entry
# with no `default` field is on by default.
const _AD_BACKEND_KEYS_SEP = ","

_ad_default_on(b) = get(b, :default, true)::Bool

_ad_default_backends() = [b for b in _AD_BACKENDS if _ad_default_on(b)]

# The backend keys (`tag`s) a fresh scaffold turns on.
function _ad_default_backend_keys()
    return String[b.tag for b in _AD_BACKENDS if _ad_default_on(b)]
end

# Normalise an `ad_backends` value (a vector of keys, or a comma-separated
# string) to a vector of catalogue entries in catalogue order. Unknown keys and
# an empty selection error with the list of valid keys.
function _ad_select_backends(keys)
    ks = keys isa AbstractString ?
        String[
            strip(k) for k in split(
                keys,
                _AD_BACKEND_KEYS_SEP
            ) if !isempty(strip(k))
        ] :
        String[string(k) for k in keys]
    valid = String[b.tag for b in _AD_BACKENDS]
    unknown = filter(k -> !(k in valid), ks)
    isempty(unknown) || throw(
        ArgumentError(
            "unknown `ad_backends` key(s) " *
                join(("\"$k\"" for k in unknown), ", ") *
                "; valid keys are " * join(("\"$k\"" for k in valid), ", ")
        )
    )
    isempty(ks) && throw(
        ArgumentError(
            "`ad_backends` is empty; pass at least one of " *
                join(("\"$k\"" for k in valid), ", ") *
                " or use `ad = false`"
        )
    )
    return [b for b in _AD_BACKENDS if b.tag in ks]
end

@doc raw"""
    _detect_ad_backends(target_dir)

The backend keys a package has committed, read from the `backends:` JSON of its
`.github/workflows/ad.yaml`, so a bare `update` keeps the choice instead of
resetting it to the default (the trap of a resync silently reverting an opt-in). `nothing` when there is no
`ad.yaml` or it names no known backend, so a never-scaffolded target gets the
default set.
"""
function _detect_ad_backends(target_dir::AbstractString)
    f = joinpath(target_dir, ".github", "workflows", "ad.yaml")
    isfile(f) || return nothing
    valid = Set(b.tag for b in _AD_BACKENDS)
    tags = String[]
    for line in eachline(f)
        occursin("backends:", line) || continue
        for m in eachmatch(r"\"tag\"\s*:\s*\"([^\"]+)\"", line)
            m.captures[1] in valid && push!(
                tags,
                String(something(m.captures[1]))
            )
        end
    end
    # The catalogue's order, whichever job a backend sits in.
    order = Dict(b.tag => i for (i, b) in enumerate(_AD_BACKENDS))
    sort!(unique!(tags); by = t -> order[t])
    return isempty(tags) ? nothing : tags
end

# The managed `codecov.yml` `flags:` entries for every AD backend, generated
# from `_AD_BACKENDS` so the list can never drift from `AD_BUILD_COUNT`.
#
# `src` only, except for the Enzyme backends: most AD jobs run without the
# package's weakdeps loaded, so no extension file executes under an `ad-*`
# flag. Listing `ext` there made every AD upload report the extension at 0%,
# redding codecov/patch even when the unit suite covered it fully. But
# an Enzyme rule-file extension only ever loads under the two Enzyme AD jobs,
# so those two flags must claim it, or that file is stuck at 0% forever.
#
# They claim that file, not the whole `ext/` directory. A directory
# claim would charge every extension to one flag, one level down: in a package
# with several extensions the Enzyme jobs execute one of them and are charged
# for all of them, so every non-Enzyme extension counts as uncovered under an
# Enzyme flag. Measured on EpiAwareADTools (seven extensions) as
# `ad-enzyme-forward -17.05%` and `ad-enzyme-reverse -17.00%`, with no change to
# what either job runs.
#
# Which files those are is read from the package's own `[extensions]` table
# rather than guessed from a naming convention, so an extension named against
# convention, or triggered by Enzyme plus other weakdeps, is still matched. A
# package with no Enzyme-triggered extension claims `src` alone: there is
# nothing under `ext/` those jobs can execute, so claiming any of it could
# only deflate them.
function _ad_codecov_flags(
        target_dir::AbstractString,
        bs = _ad_default_backends()
    )
    blocks = map(bs) do b
        paths = ["      - src\n"]
        for ext in _backend_extension_files(target_dir, b.pkg)
            push!(paths, "      - ", ext, "\n")
        end
        string(
            "  ", b.slug, ":\n", "    paths:\n", join(paths),
            "    carryforward: true"
        )
    end
    return join(blocks, "\n")
end

# The `ext/` files an AD job for `pkg` can actually execute: the extensions
# whose `[extensions]` trigger list names `pkg`. Sorted, so the generated
# `codecov.yml` does not depend on TOML table order.
#
# Only Enzyme has any, by construction: the other AD jobs install their
# backend but the package's weakdeps are not loaded there, which is the whole
# reason the flags claim `src` only. Keyed on `pkg` rather than
# hard-coded to Enzyme so that stays true by derivation if a backend's
# environment ever changes.
function _backend_extension_files(
        target_dir::AbstractString, pkg::AbstractString
    )
    pkg == "Enzyme" || return String[]
    proj = joinpath(target_dir, "Project.toml")
    isfile(proj) || return String[]
    # An unsubstituted template still carrying `{{PLACEHOLDER}}` is not valid
    # TOML; no extensions is the right answer there, as it is for a package
    # with no `[extensions]` table at all.
    parsed = try
        Pkg.TOML.parsefile(proj)
    catch
        return String[]
    end
    exts = get(parsed, "extensions", nothing)
    exts isa AbstractDict || return String[]
    files = String[]
    for (name, triggers) in exts
        # A `[extensions]` value is one weakdep or a list of them.
        weakdeps = triggers isa AbstractVector ? string.(triggers) :
            [string(triggers)]
        pkg in weakdeps || continue
        push!(files, "ext/" * string(name) * ".jl")
    end
    return sort!(files)
end

# The `backends` JSON array the `ad.yaml` caller passes to the org reusable,
# pinning the CI matrix to the same source as the badges and codecov flags.
# Emitted on one line and single-quoted by the template, so no block scalar
# can be mis-indented by the substitution.
function _ad_backends_json(bs = _ad_default_backends())
    entries = [
        string(
            "{\"name\":\"", b.header, "\",\"tag\":\"", b.tag, "\",\"flag\":\"",
            b.slug, "\"}"
        ) for b in bs
    ]
    return "[" * join(entries, ",") * "]"
end

# The Julia version the Enzyme reverse backends run on by default. Enzyme's
# reverse-mode compilation can segfault in LLVM 20 (`ADCEPass`) on Julia 1.13,
# which ships it; Julia 1.12 is unaffected. The cause in a package is usually
# Enzyme tracing something it should treat as inactive (primal-only quadrature
# hyperparameters, or a `const` array folded into a kernel), so a package that
# has fixed it sets `ad_enzyme_reverse_julia = false` and runs on the newest
# Julia with every other backend. Only the reverse backends move while pinned,
# so forward mode and every other backend always test the current release.
const _AD_ENZYME_REVERSE_JULIA = "1.12"

# The branches whose pushes trigger the managed test, AD, pre-commit,
# documentation and registrability workflows. Only `main` by default; a
# repository that integrates through another branch, such as `dev`, lists it.
const _DEFAULT_PUSH_BRANCHES = ["main"]

# The start of the `push:` trigger in `test.yaml` up to its `branches:` key.
# Other `push:` keys may sit before it.
const _PUSH_HEAD =
    "(?m)^  push:\\n(?:    (?!branches:)[^\\n]*\\n)*?    branches:"

# The raw branch tokens of the push trigger, in flow form (`[a, b]`) or in the
# block form older releases wrote (one `- name` line per branch), or `nothing`.
function _push_branch_tokens(text::AbstractString)
    flow = match(Regex(_PUSH_HEAD * " *\\[([^\\]\\n]*)\\]"), text)
    flow === nothing || return split(_captured(flow, 1), ',')
    block = match(Regex(_PUSH_HEAD * "[ \\t]*\\n((?:      - .*\\n)+)"), text)
    return block === nothing ? nothing : split(_captured(block, 1), '\n')
end

# A branch name without its list dash, trailing comment or quotes.
function _branch_name(token::AbstractString)
    bare = replace(token, r"^\s*-\s*" => "", r"\s+#.*$" => "")
    return String(strip(strip(bare), ['\'', '"']))
end

# The branches the target's committed `test.yaml` runs on push, or `nothing`.
# Read back so a bare `update` keeps a package's integration branches.
function _detect_push_branches(target_dir::AbstractString)
    f = joinpath(target_dir, ".github", "workflows", "test.yaml")
    isfile(f) || return nothing
    tokens = _push_branch_tokens(replace(read(f, String), "\r\n" => "\n"))
    tokens === nothing && return nothing
    names = filter(!isempty, _branch_name.(tokens))
    return isempty(names) ? nothing : names
end

function _resolve_push_branches(target_dir::AbstractString, given)
    names = if given === nothing
        something(_detect_push_branches(target_dir), _DEFAULT_PUSH_BRANCHES)
    elseif given isa AbstractString
        [String(given)]
    else
        String.(given)
    end
    isempty(names) && error("push_branches must name at least one branch")
    for n in names
        occursin(r"^[A-Za-z0-9][A-Za-z0-9._/*-]*$", n) || error(
            "push_branches entry $(repr(n)) is not a plain branch name"
        )
    end
    return unique(names)
end

_push_branches_flow(names) = string("[", join(names, ", "), "]")

# The `julia-version` of the `ad-enzyme-reverse` job in `ad.yaml`, shared with
# the AD open-failure report.
const _ENZYME_PIN_RE =
    r"(?s)\n  ad-enzyme-reverse:\n.*?julia-version: *['\"]?([^'\"\s]+)['\"]?"

# The comment that records an unpinned choice in `ad.yaml`, so a resync keeps
# it.
const _AD_ENZYME_UNPINNED_NOTE = string(
    "# ad_enzyme_reverse_julia = false: Enzyme reverse runs on the same Julia ",
    "as the other backends."
)

# The pin a target keeps: its committed `ad-enzyme-reverse` job's
# `julia-version`, `false` when it recorded that it runs unpinned, else
# `nothing` (the default pin applies).
function _detect_ad_enzyme_pin(target_dir::AbstractString)
    f = joinpath(target_dir, ".github", "workflows", "ad.yaml")
    isfile(f) || return nothing
    text = read(f, String)
    occursin(_AD_ENZYME_UNPINNED_NOTE, text) && return false
    m = match(_ENZYME_PIN_RE, text)
    return m === nothing ? nothing : String(something(m.captures[1]))
end

# The pin to render: an explicit keyword wins (`false` for none, `true` for the
# default), then what the target recorded, then the default. `nothing` is no
# pin.
function _resolve_ad_enzyme_pin(target_dir::AbstractString, given)
    pin = given === nothing ? _detect_ad_enzyme_pin(target_dir) : given
    pin === nothing && return _AD_ENZYME_REVERSE_JULIA
    pin === true && return _AD_ENZYME_REVERSE_JULIA
    pin === false && return nothing
    version = String(pin)
    occursin(r"^[0-9][0-9A-Za-z.+~^<>=-]*$", version) || error(
        "ad_enzyme_reverse_julia $(repr(version)) is not a Julia version spec"
    )
    return version
end

_ad_enzyme_reverse(b) = startswith(b.tag, "enzyme_reverse")

# The backends the `ad` job keeps: all of them, less the pinned ones that
# `_ad_enzyme_job` moves to a job of their own (none when unpinned).
function _ad_main_backends(bs, pin)
    pin === nothing && return bs
    main = [b for b in bs if !_ad_enzyme_reverse(b)]
    return isempty(main) ? bs : main
end

# The AD caller jobs after the first (`ad`): one more reusable call for the
# pinned Enzyme reverse backends, empty when none is selected. The reusable
# takes one Julia version per call, so a per-backend version is a second job.
# Built with the seed ref, which `_preserve_reusable_refs` overwrites with the
# destination's Dependabot-bumped ref, like the `downgrade-compat` job.
# Unpinned, it is only the note that records the choice (when Enzyme reverse is
# selected).
function _ad_enzyme_job(bs, extra_lines::AbstractString, pin)
    pinned = [b for b in bs if _ad_enzyme_reverse(b)]
    isempty(pinned) && return ""
    pin === nothing && return string("\n\n  ", _AD_ENZYME_UNPINNED_NOTE)
    # With nothing else selected the one `ad` job keeps them, on the
    # package's own versions, rather than leaving it with an empty matrix.
    length(pinned) == length(bs) && return ""
    return string(
        "\n\n  # Enzyme reverse can segfault on Julia 1.13 (LLVM 20 ADCE) ",
        "until a\n",
        "  # package marks the quantities Enzyme should not trace as ",
        "inactive.\n",
        "  # Set `ad_enzyme_reverse_julia = false` once this package has.\n",
        "  ad-enzyme-reverse:\n",
        "    uses: ", WORKFLOWS_ORG, "/.github/.github/workflows/ad.yml@",
        _seed_ref("ad.yml"), "\n",
        "    with:\n",
        "      backends: '", _ad_backends_json(pinned), "'\n",
        extra_lines,
        "      julia-version: '", pin, "'\n",
        "    secrets:\n",
        "      CODECOV_TOKEN: \${{ secrets.CODECOV_TOKEN }}"
    )
end

# The packages the scaffolded `test/ad/setup.jl` `using` line loads, derived
# from `_AD_BACKENDS` (deduplicated, first-seen order) so `setup.jl` can never
# over- or under-load relative to it.
function _ad_backend_pkg_list(bs = _ad_default_backends())
    # ForwardDiff is the seeded registry's reference backend, so it is always
    # loaded whichever backends are on.
    pkgs = String["ForwardDiff"]
    for b in bs
        b.pkg in pkgs || push!(pkgs, b.pkg)
    end
    return pkgs
end

function _ad_backend_packages(bs = _ad_default_backends())
    return join(_ad_backend_pkg_list(bs), ", ")
end

const _AD_PKG_UUIDS = Dict(
    "ForwardDiff" => "f6369f11-7733-5829-9624-2563aa707210",
    "ReverseDiff" => "37e2e3b7-166d-5795-8a7a-e32c996b4267",
    "Enzyme" => "7da242da-08ed-463a-9acd-ee780be4f1d9",
    "Mooncake" => "da2b9cff-9c12-43a0-ae48-6db2b0edb7d6",
    "Reactant" => "3c362404-f566-11ee-1572-e11a4b42c853",
)

# The `[deps]` lines (`Pkg = "uuid"`, one per line, no trailing newline) for the
# selected backends' packages, for the `test/ad` and `ADFixtures` environments.
# Major-level `[compat]` bounds for each AD backend package, seeded into the
# package-owned `test/ad` and `test/ADFixtures` environments. Without a bound
# Dependabot invents one at the current patch, and every patch release then
# opens a pull request.
const _AD_PKG_COMPAT = Dict(
    "ForwardDiff" => "0.10, 1",
    "ReverseDiff" => "1",
    "Enzyme" => "0.13",
    "Mooncake" => "0.5",
    "Reactant" => "0.2",
)

# Bounds shared by the AD environments, matching the seeded `test/Project.toml`.
const _AD_ENV_COMPAT = Dict(
    "ADTypes" => "1",
    "DifferentiationInterface" => "0.6, 0.7",
    "DifferentiationInterfaceTest" => "0.9, 0.10, 0.11",
)

# The `[compat]` section of a seeded AD environment: the shared AD bounds, the
# selected backends' bounds and `extra`, sorted by name. Carries its own
# leading blank line and no trailing newline.
function _ad_compat_section(
        bs, extra::Dict{String, String} = Dict{
            String,
            String,
        }()
    )
    bounds = merge(_AD_ENV_COMPAT, extra)
    for pkg in _ad_backend_pkg_list(bs)
        haskey(_AD_PKG_COMPAT, pkg) && (bounds[pkg] = _AD_PKG_COMPAT[pkg])
    end
    lines = (
        string(
            k, " = \"", bounds[k],
            "\""
        ) for k in sort!(collect(keys(bounds)))
    )
    return string("\n\n[compat]\n", join(lines, "\n"))
end

function _ad_backend_deps(bs = _ad_default_backends())
    pkgs = sort(_ad_backend_pkg_list(bs))
    return join(
        (
            string(p, " = \"", get(_AD_PKG_UUIDS, p, "UNKNOWN-UUID-$p"), "\"")
                for p in pkgs
        ), "\n"
    )
end

# The `using ADTypes: ...` list for the seeded `ADFixtures`: the constructor
# types of the selected backends plus `AutoForwardDiff` (the reference).
function _ad_adtypes_imports(bs = _ad_default_backends())
    names = String["AutoForwardDiff"]
    for b in bs
        ctor = get(_AD_BACKEND_CTORS, b.tag, "")
        m = match(r"^(Auto\w+)\(", ctor)
        m === nothing && continue
        m.captures[1] in names || push!(names, String(something(m.captures[1])))
    end
    return _wrap_names(names, length("using ADTypes: "))
end

# `names` joined by ", " and wrapped to 80 columns, given the `prefix_width` of
# text before the first name. Continuation lines indent four spaces.
function _wrap_names(names::AbstractVector{<:AbstractString}, prefix_width::Int)
    lines = String[]
    line = ""
    room = 80 - prefix_width
    for (i, name) in enumerate(names)
        piece = i < length(names) ? name * "," : name
        if !isempty(line) && length(line) + 1 + length(piece) > room
            push!(lines, line)
            line = piece
            room = 76
        else
            line = isempty(line) ? piece : line * " " * piece
        end
    end
    push!(lines, line)
    return join(lines, "\n    ")
end

# The `ADTypes` constructor call for each `_AD_BACKENDS` tag, matching what
# adopters hand-write in their own `ADFixtures.backends()`.
const _AD_BACKEND_CTORS = Dict(
    "forwarddiff" => "AutoForwardDiff()",
    "reversediff" => "AutoReverseDiff(compile = false)",
    "reversediff_compiled" => "AutoReverseDiff(compile = true)",
    "enzyme_forward" => "AutoEnzyme(mode = Enzyme.Forward)",
    "enzyme_reverse" => "AutoEnzyme(mode = Enzyme.Reverse)",
    "enzyme_forward_runtime" => "AutoEnzyme(mode = " *
        "Enzyme.set_runtime_activity(Enzyme.Forward))",
    "enzyme_reverse_runtime" => "AutoEnzyme(mode = " *
        "Enzyme.set_runtime_activity(Enzyme.Reverse))",
    "mooncake_reverse" => "AutoMooncake(config = nothing)",
    "mooncake_forward" => "AutoMooncakeForward()",
    "reactant" => "AutoReactant()"
)

# One `(; name, backend)` entry of `ADFixtures.backends()`, on one line or, when
# that is over 80 columns, one field per line.
function _ad_backend_entry(header::AbstractString, ctor::AbstractString)
    one_line = string("        (name = \"", header, "\", backend = ", ctor, ")")
    length(one_line) <= 80 && return one_line
    return string(
        "        (\n            name = \"", header, "\",\n",
        "            backend = ", ctor, ",\n        )"
    )
end

# The seeded `ADFixtures.backends()` body, one entry per `_AD_BACKENDS` entry,
# so a fresh package's AD registry matches every backend
# `test/ad/scenarios.jl` emits a testitem for. A tag with no known
# constructor gets `nothing` with an inline TODO rather than erroring, so
# `scaffold`/`update` still succeeds.
function _ad_backend_entries(bs = _ad_default_backends())
    entries = String[]
    for b in bs
        ctor = get(_AD_BACKEND_CTORS, b.tag) do
            "nothing  # TODO: add the ADTypes constructor for \"$(b.header)\""
        end
        push!(entries, _ad_backend_entry(b.header, ctor))
    end
    return join(entries, ",\n") * ","
end

# The family tag shared by a backend's forward/reverse variants (e.g.
# `:enzyme` for `enzyme_forward`/`enzyme_reverse`), or `nothing` when the
# backend's `tag` has no such split (`forwarddiff`, `reversediff`) or when
# the derived family would collide with another backend's own standalone
# tag (`reversediff_compiled` would derive `reversediff`, already the tape
# entry's tag, so filtering by `:reversediff` would silently also select
# the compiled variant).
function _ad_scenario_family(tag::AbstractString)
    parts = split(tag, '_')
    length(parts) <= 1 && return nothing
    family = first(parts)
    any(b -> b.tag == family, _AD_BACKENDS) && return nothing
    return family
end

# The `tags = ` list for a backend's scenario item. Shared by the scaffolded
# seed and by `_ad_backend_tag_gap`'s worked example, so the tags the warning
# tells an adopter to write are the ones the seed would have written.
function _ad_scenario_tags(b)
    family = _ad_scenario_family(b.tag)
    return family === nothing ? "[:ad, :$(b.tag)]" :
        "[:ad, :$(family), :$(b.tag)]"
end

# The scaffolded `test/ad/scenarios.jl` starter `@testitem` blocks, one per
# `_AD_BACKENDS` entry, so the seed never falls behind as backends are added.
function _ad_scenario_testitems(bs = _ad_default_backends())
    blocks = map(bs) do b
        string(
            "@testitem \"", b.header, " gradients (marginal)\" tags = ",
            _ad_scenario_tags(b), " setup = [ADHelpers] begin\n",
            "    test_working_backend(\"", b.header, "\")\n",
            "end"
        )
    end
    return join(blocks, "\n\n")
end

# The per-backend coverage-flag markdown table (header, separator, badge
# lines) from `_AD_BACKENDS`. Rendered into the README badge block, the
# one place the kit reports per-backend coverage.
function _ad_cov_flag_table(repo::AbstractString, bs = _ad_default_backends())
    cov = "https://codecov.io/gh/" * repo
    headers = "| " * join((b.header for b in bs), " | ") * " |"
    sep = "|" * join((":---:" for _ in bs), "|") * "|"
    badges = "| " *
        join(
        [
            "[![cov $(b.alt)]($cov/graph/badge.svg?flag=$(b.slug))]" *
                "(https://app.codecov.io/gh/$repo?flags%5B0%5D=" *
                "$(b.slug))" for b in bs
        ],
        " | "
    ) * " |"
    return (headers, sep, badges)
end

# --- the ad=true docs surface -----------------------------------------------
#
# The managed AD-comparison benchmark page needs three package-owned docs
# seeds: `docs/docs_config.jl` registers it with the `docs/src/benchmarks`
# Literate pipeline (`HEAVY_BENCHMARKS`), `docs/pages.jl` adds its nav entry,
# and `docs/Project.toml` reaches the `ADFixtures` registry by path and
# carries the page's execution deps. Each helper below renders the fragment
# substituted into those seeds, empty for `ad = false`.
#
# There was a second managed page here, the `ad-backends.jl` tutorial, with a
# `HEAVY_TUTORIALS`/`TUTORIAL_STUBS` pair and a nav fragment of its own. It is
# retired: see the `SCAFFOLD_TEMPLATES` entry above for why, and
# `RETIRED_PATHS` for its removal from adopters.

# The `HEAVY_BENCHMARKS` entry for `ad-comparison.jl` -- it executes DIT
# benchmarks over every registry backend plus CairoMakie plotting, exactly
# the workload the heavy (one fresh subprocess per page) pipeline exists
# for. Rendered under `docs/src/benchmarks/`, not `TUTORIALS_SUBDIR`.
function _ad_heavy_benchmarks(ad::Bool)
    ad || return ""
    return "\n    \"ad-comparison.jl\",\n"
end

# The fast-build stub, preserving BOTH of the page's `@id`s so cross-references
# still resolve under `--skip-notebooks`. `ad-backends` is the retired
# tutorial's anchor, which package-owned pages across the org already link to;
# a stub carrying only `ad-comparison` would dangle every one of them in a fast
# build.
function _ad_benchmark_stubs(ad::Bool)
    ad || return ""
    return "\n    \"ad-comparison.md\" => \"# [AD backend " *
        "comparison](@id ad-comparison)\\n\\n## [Choosing a backend](@id " *
        "ad-backends)\",\n"
end


# --- AlgebraOfGraphics plotting with a CairoMakie fallback ------------------
#
# The AD-comparison page draws with AlgebraOfGraphics. `docs/Project.toml` is
# package-owned and write-once while the page is managed, so a docs env that
# predates AlgebraOfGraphics being seeded cannot load it. For those the page
# keeps the same figures hand-built in plain CairoMakie, and `update` warns
# that AlgebraOfGraphics is missing.

const _AD_PLOT_RELATIVE_CAIRO = raw"""
## Facet order: time then allocations. Plain CairoMakie, because this
## package's docs/Project.toml does not list AlgebraOfGraphics. Add it there
## (the managed page then switches to it).
metric_order = ["Relative time", "Relative allocations"]

## With nothing measured the axes are left off entirely and the figure carries
## the reason instead: an empty log-scale box plot has no boxes to draw and
## would read as a rendering fault rather than as missing numbers.
fig_relative = Figure(size = (1200, 500))
if have_data
    for (col, metric) in enumerate(metric_order)
        sub = @rsubset plot_df :metric == metric
        backend_order = sort(unique(sub.backend))
        ax = Axis(
            fig_relative[1, col];
            title = metric,
            ylabel = col == 1 ? "Cost relative to $baseline" : "",
            yscale = log10,
            xticks = (1:length(backend_order), backend_order),
            xticklabelrotation = pi / 4
        )
        xs = [findfirst(==(b), backend_order) for b in sub.backend]
        boxplot!(ax, xs, sub.value)
    end
else
    Label(fig_relative[1, 1], no_data_text; tellwidth = false)
end;
"""

const _AD_PLOT_SCENARIOS_CAIRO = raw"""
palette = Makie.wong_colors()
marker_shapes = [:circle, :utriangle, :rect, :diamond, :star5]

## As above, the axes are skipped entirely when nothing was measured -- here a
## `Legend` built from an axis carrying no series would fail outright.
fig_scenarios = Figure(size = (1600, 800))
if have_data
    families = sort(unique(plot_df.family))
    modes = sort(unique(plot_df.mode))
    ## Axes built up front (one assignment per binding, not mutated in the
    ## loop below) so a top-level `@example` block -- which runs each
    ## statement in global scope -- can't hit Julia's soft-scope "ambiguous
    ## assignment in a for loop" trap.
    scenario_orders = [
        sort(unique((@rsubset plot_df :metric == m).scenario))
            for m in metric_order
    ]
    axes_scenarios = [
        Axis(
            fig_scenarios[1, col];
            title = metric_order[col],
            ylabel = col == 1 ? "Cost relative to $baseline" : "",
            yscale = log10,
            xticks = (
                1:length(scenario_orders[col]),
                scenario_orders[col],
            ),
            xticklabelrotation = pi / 4
        )
            for col in eachindex(metric_order)
    ]
    for (col, metric) in enumerate(metric_order)
        sub = @rsubset plot_df :metric == metric
        scenario_order = scenario_orders[col]
        ax = axes_scenarios[col]
        for (fi, fam) in enumerate(families), (mi, mode) in enumerate(modes)
            grp = @rsubset sub :family == fam && :mode == mode
            isempty(grp) && continue
            xs = [findfirst(==(s), scenario_order) for s in grp.scenario]
            scatter!(
                ax, xs, grp.value;
                color = palette[mod1(fi, length(palette))],
                marker = marker_shapes[mod1(mi, length(marker_shapes))],
                markersize = 11,
                label = "$fam ($mode)"
            )
        end
    end
    Legend(
        fig_scenarios[1, length(metric_order) + 1], axes_scenarios[1];
        merge = true, unique = true, title = "Backend family / Mode"
    )
else
    Label(fig_scenarios[1, 1], no_data_text; tellwidth = false)
end;
"""

const _AD_PLOT_RELATIVE_AOG = raw"""
## Facet order: time then allocations. AlgebraOfGraphics draws the facets.
metric_order = ["Relative time", "Relative allocations"]

## With nothing measured the axes are left off entirely and the figure carries
## the reason instead: an empty log-scale box plot has no boxes to draw and
## would read as a rendering fault rather than as missing numbers.
fig_relative = if have_data
    draw(
        data(plot_df) *
            mapping(
            :backend => "",
            :value => "Cost relative to $baseline",
            col = :metric => sorter(metric_order)
        ) *
            visual(BoxPlot);
        figure = (size = (1200, 500),),
        axis = (yscale = log10, xticklabelrotation = pi / 4),
        facet = (; linkyaxes = :none)
    )
else
    fig = Figure(size = (1200, 500))
    Label(fig[1, 1], no_data_text; tellwidth = false)
    fig
end;
"""

const _AD_PLOT_SCENARIOS_AOG = raw"""
## As above, the axes are skipped entirely when nothing was measured.
fig_scenarios = if have_data
    draw(
        data(plot_df) *
            mapping(
            :scenario => "",
            :value => "Cost relative to $baseline",
            color = :family => "Backend family",
            marker = :mode => "Mode",
            col = :metric => sorter(metric_order)
        ) *
            visual(Scatter, markersize = 11);
        figure = (size = (1600, 800),),
        axis = (yscale = log10, xticklabelrotation = pi / 4),
        facet = (; linkyaxes = :none)
    )
else
    fig = Figure(size = (1600, 800))
    Label(fig[1, 1], no_data_text; tellwidth = false)
    fig
end;
"""

# Whether the page falls back to plain CairoMakie: only when an existing
# `docs/Project.toml` does not list AlgebraOfGraphics. A fresh scaffold seeds
# it, so it always gets AlgebraOfGraphics.
function _ad_plot_cairo(target_dir::AbstractString)
    proj = joinpath(target_dir, "docs", "Project.toml")
    isfile(proj) || return false
    return !occursin("AlgebraOfGraphics", read(proj, String))
end

# The three placeholders in `ad-comparison.jl`: the extra `using`, and the two
# figure-building blocks.
function _ad_plot_fragments(ad::Bool, cairo::Bool)
    ad || return (
        AD_PLOT_USING = "", AD_PLOT_RELATIVE = "", AD_PLOT_SCENARIOS = "",
    )
    return if cairo
        (
            AD_PLOT_USING = "",
            AD_PLOT_RELATIVE = chomp(_AD_PLOT_RELATIVE_CAIRO),
            AD_PLOT_SCENARIOS = chomp(_AD_PLOT_SCENARIOS_CAIRO),
        )
    else
        (
            AD_PLOT_USING = "using AlgebraOfGraphics\n",
            AD_PLOT_RELATIVE = chomp(_AD_PLOT_RELATIVE_AOG),
            AD_PLOT_SCENARIOS = chomp(_AD_PLOT_SCENARIOS_AOG),
        )
    end
end

# The docs-env `[deps]` block the page executes against: the seeded
# `ADFixtures` registry (same fresh UUID as the AD test env, path-sourced
# below), DifferentiationInterfaceTest (the benchmark driver), Chairmarks
# (DIT 0.11+ needs it loaded explicitly for `benchmark_differentiation`),
# the DataFrames/plotting stack, and `Statistics`, the one stdlib the
# page loads.
function _ad_docs_deps(
        ad::Bool, adfix_uuid::AbstractString
    )
    ad || return ""
    return string(
        "ADFixtures = \"", adfix_uuid, "\"\n",
        "AlgebraOfGraphics = \"cbdf2221-f076-402e-a563-3d30da359d67\"\n",
        "CairoMakie = \"13f3f980-e62b-5c42-98c6-ff1f3baf88f0\"\n",
        "Chairmarks = \"0ca39b1e-fe0b-4e98-acfc-b1656634c4de\"\n",
        "DataFramesMeta = \"1313f7d8-7da2-5740-9ea0-a2ca25f37964\"\n",
        "DifferentiationInterfaceTest = ",
        "\"a82114a7-5aa3-49a8-9643-716bb13727a3\"\n",
        "Statistics = \"10745b16-79ce-11e8-11f9-7d13ad32a3b2\"\n"
    )
end

# --- the seeded benchmark environment and suite -----------------------------
#
# The benchmark templates are package-owned skeletons, written once. For an AD
# package they are seeded with the gradient grid the AD-comparison docs page
# renders and the pull request comment folds into its matrix, so a fresh
# package publishes gradient numbers from its first benchmark run. A non-AD
# package gets neither the deps nor the group.

# The `[deps]` the seeded gradient suite needs, each emitted where the sorted
# dep list puts it: the package-owned `ADFixtures` registry (path-sourced
# below, and carrying the backend packages itself) and the gradient driver.
function _ad_bench_fixtures_dep(ad::Bool, adfix_uuid::AbstractString)
    ad || return ""
    return string("ADFixtures = \"", adfix_uuid, "\"\n")
end

function _ad_bench_di_dep(ad::Bool)
    ad || return ""
    return string(
        "DifferentiationInterface = ",
        "\"a0c0ee7d-e4b9-4e03-894e-1c5f64a51d63\"\n"
    )
end

# `benchmark-history.yaml` stages `test/ADFixtures` where benchpkg's temp
# environment resolves this relative source from.
function _ad_bench_sources(ad::Bool)
    ad || return ""
    return "ADFixtures = {path = \"../test/ADFixtures\"}\n"
end

# ADFixtures is path-pinned, so it carries no bound. Written as a tail on the
# preceding line, so the template keeps the single trailing newline pre-commit
# requires whichever way this renders.
function _ad_bench_compat(ad::Bool)
    ad || return ""
    return "\nDifferentiationInterface = \"0.6, 0.7\""
end

# The seeded `"AD gradients"` group: every (scenario, backend) pair the
# registry declares, minus the pairs it declares broken or skipped, timed as
# the prepared per-call cost the docs page reports. A pair whose preparation
# throws and is not declared broken fails the suite, as it fails the gradient
# tests, so a silent gap cannot reach the report. Carries its own leading
# newline and none at the end, so the template keeps its single trailing
# newline.
function _ad_bench_suite(ad::Bool)
    ad || return string(
        "\n# Example AD-gradient group (folded into a matrix by ",
        "`compare.jl`):\n",
        "# SUITE[\"AD gradients\"][\"scenario\"][\"ForwardDiff\"] = ",
        "@benchmarkable ..."
    )
    return chomp(
        """

        # The AD gradient grid, read from the package-owned `test/ADFixtures`
        # registry: declare a scenario or a broken pair there, not here.
        using ADFixtures
        import DifferentiationInterface as DI

        let grad = BenchmarkGroup()
            # A declaration is a `Dict` of scenario => reason, or a plain
            # collection of names.
            names(x) = x isa AbstractDict ? Set(String.(keys(x))) :
                Set(String.(x))
            broken = names(ADFixtures.broken_scenario_names())
            per_backend = ADFixtures.backend_broken_scenarios()
            skipped = ADFixtures.backend_skip_scenarios()
            # The benchmark workflows give each backend its own runner and
            # name it here, so the other backends are never prepared.
            only = get(ENV, "BENCHMARK_AD_BACKEND", "")
            # The history workflow sets this when it reads only the group
            # names, so each gradient gets a placeholder and none is prepared.
            list_only = get(ENV, "BENCHMARK_LIST_ONLY", "") == "true"
            for entry in ADFixtures.backends()
                isempty(only) || entry.name == only || continue
                excluded = union(
                    broken,
                    names(get(per_backend, entry.name, String[])),
                    names(get(skipped, entry.name, String[]))
                )
                for scen in ADFixtures.scenarios()
                    scen.name in excluded && continue
                    if list_only
                        haskey(grad, scen.name) ||
                            (grad[scen.name] = BenchmarkGroup())
                        grad[scen.name][entry.name] = @benchmarkable nothing
                        continue
                    end
                    # A pair that fails to prepare and is not declared broken
                    # or skipped must stop the run, not drop out of the grid.
                    prep = try
                        DI.prepare_gradient(
                            scen.f, entry.backend, scen.x, scen.contexts...
                        )
                    catch err
                        error(
                            "gradient preparation failed for ", scen.name,
                            " on ", entry.name, "; declare it broken or ",
                            "skipped in test/ADFixtures with its reason. ",
                            sprint(showerror, err)
                        )
                    end
                    haskey(grad, scen.name) ||
                        (grad[scen.name] = BenchmarkGroup())
                    grad[scen.name][entry.name] = @benchmarkable DI.gradient(
                        \$(scen.f), \$prep, \$(entry.backend), \$(scen.x),
                        \$(scen.contexts)...
                    )
                end
            end
            SUITE["AD gradients"] = grad
        end
        """
    )
end

# --- the extensions docs surface --------------------------------------------
#
# A package that ships `[extensions]` gets an "Extensions" nav group, one entry
# per extension, each pointing at a package-owned page under
# `docs/src/extensions/`. The nav block is rendered into `docs/pages.jl` on
# every `scaffold`/`update` (`_apply_pages`), and
# `DocsBuild._strip_extensions_nav` keeps the built site honest when a page
# named there no longer exists.
#
# Detected from the target's Project.toml, not gated by a kwarg: an extension
# is a fact about the package, unlike the benchmark and AD opt-ins.

# One extension's docs page: the `[extensions]` key (the extension module
# name), the nav label, and the page basename under `docs/src/extensions`.
struct ExtensionPage
    name::String
    title::String
    slug::String
end

# The part of an extension module name that identifies it: the package prefix
# and the `Ext` suffix carry no information. Falls back to the full name when
# stripping would leave nothing. Not injective — `WombatPlotsExt` and a bare
# `PlotsExt` both stem to `Plots` — so `_package_extensions` resolves the
# resulting slug collision.
function _extension_stem(name::AbstractString, package::AbstractString)
    stem = String(name)
    startswith(stem, package) && (stem = stem[(ncodeunits(package) + 1):end])
    endswith(stem, "Ext") && (stem = stem[1:(end - 3)])
    return isempty(stem) ? String(name) : stem
end

# The page basename for an extension: its stem in kebab-case
# (`ComposedDistributions` -> `composed-distributions`), so the published URL
# reads like the rest of the site rather than like a module name.
function _extension_slug(stem::AbstractString)
    kebab = replace(String(stem), r"(?<=[a-z0-9])(?=[A-Z])" => "-")
    return lowercase(kebab)
end

# The extensions a package declares, as docs pages, sorted by title so the nav
# order is deterministic (TOML tables are unordered).
#
# The nav label comes from the weakdep(s) the extension loads on rather than
# from the extension module name: a reader recognises "Plots", not
# "CensoredDistributionsPlotsExt". An extension triggered by several weakdeps
# is labelled with all of them. Falls back to the stem for an extension whose
# `[weakdeps]` entry is missing.
#
# Returns empty when there is no Project.toml, no `[extensions]` table, or the
# file does not parse — an unsubstituted template still carrying
# `{{PLACEHOLDER}}` is not valid TOML, and is not worth an error here.
function _package_extensions(target_dir::AbstractString)
    proj = joinpath(target_dir, "Project.toml")
    isfile(proj) || return ExtensionPage[]
    parsed = try
        Pkg.TOML.parsefile(proj)
    catch
        return ExtensionPage[]
    end
    exts = get(parsed, "extensions", nothing)
    exts isa AbstractDict || return ExtensionPage[]
    package = string(get(parsed, "name", ""))
    pages = ExtensionPage[]
    for (name, triggers) in exts
        stem = _extension_stem(name, package)
        # A `[extensions]` value is one weakdep or a list of them.
        weakdeps = triggers isa AbstractVector ?
            String[string(t) for t in triggers] :
            String[string(triggers)]
        filter!(!isempty, weakdeps)
        title = isempty(weakdeps) ? stem : join(sort!(weakdeps), " + ")
        push!(pages, ExtensionPage(String(name), title, _extension_slug(stem)))
    end
    sort!(pages, by = p -> (p.title, p.name))
    # Stemming can map two extensions onto one slug, and the full-name
    # fallback can itself collide, so uniqueness is enforced rather than
    # assumed. Assignment walks the already-sorted pages, so the result
    # depends on the extension set alone, not on TOML order.
    return _uniquify_slugs(pages)
end

# Give every page a slug no other page holds, preferring its stem, then its
# full extension name, then a numbered variant. See `_package_extensions`.
function _uniquify_slugs(pages::Vector{ExtensionPage})
    taken = Set{String}()
    out = ExtensionPage[]
    for p in pages
        candidates = [p.slug, _extension_slug(p.name)]
        slug = nothing
        for c in candidates
            c in taken && continue
            slug = c
            break
        end
        if slug === nothing
            n = 2
            base = _extension_slug(p.name)
            while string(base, "-", n) in taken
                n += 1
            end
            slug = string(base, "-", n)
        end
        push!(taken, slug)
        push!(out, ExtensionPage(p.name, p.title, slug))
    end
    return out
end

# The seeded page for one extension. Package-owned: it carries scope prose the
# authors write, so the kit seeds a stub and never returns to it.
#
# The public-API block is seeded inert, inside an outer ````markdown fence. An
# extension module only exists once its weakdeps are loaded, so a live
# `@autodocs` over `Base.get_extension` kills the build of any docs env that
# lacks them — `nothing` makes Documenter's `DocSystem.getmeta` `MethodError`
# outside the `try` that `warnonly = [:autodocs_block]` catches. An HTML
# comment cannot do this job: Documenter parses with the `Markdown` stdlib,
# which has no HTML-block handling, so a fence inside `<!-- -->` is still live
# (Documenter's `Markdown` quirk).
function _render_extension_page(
        page::ExtensionPage, package::AbstractString; live::Bool = false
    )
    return string(
        "# [", page.title, " extension](@id extension-", page.slug, ")\n",
        "\n",
        "`", page.name, "` is loaded automatically when ", page.title,
        " is available alongside ", package, ".\n",
        "\n",
        "## Scope\n",
        "\n",
        "Describe what this extension adds, and what a reader needs to load ",
        "to get it.\n",
        "\n",
        "## Public API\n",
        "\n",
        _public_api_block(page, package, live)
    )
end

# The `@autodocs` block of an extension page. Live when the docs environment
# holds the extension's triggers, so the extension exists when the page is
# built; otherwise inert, with the steps to switch it on.
function _public_api_block(
        page::ExtensionPage, package::AbstractString, live::Bool
    )
    block = string(
        "```@autodocs\n",
        "Modules = [Base.get_extension(", package, ", :", page.name, ")]\n",
        "```\n"
    )
    live && return string(
        "The extension's docstrings render here.\n\n", block
    )
    return string(
        "Add ", page.title, " to `docs/Project.toml`, then replace this ",
        "block with the\n",
        "one inside it, and the extension's docstrings render here.\n",
        "\n",
        "````markdown\n", block, "````\n"
    )
end

# The extensions whose trigger packages are all dependencies of the docs
# environment, so a live `@autodocs` over them finds the extension module.
function _extensions_in_docs(target_dir::AbstractString)
    docs = _dest_path(target_dir, "docs/Project.toml")
    proj = joinpath(target_dir, "Project.toml")
    (isfile(docs) && isfile(proj)) || return Set{String}()
    deps = try
        get(Pkg.TOML.parsefile(docs), "deps", Dict{String, Any}())
    catch
        return Set{String}()
    end
    exts = get(Pkg.TOML.parsefile(proj), "extensions", Dict{String, Any}())
    triggers(t) = t isa AbstractVector ? string.(t) : [string(t)]
    in_docs(t) = all(x -> haskey(deps, x), triggers(t))
    return Set(String(name) for (name, t) in exts if in_docs(t))
end

# Whether the package opted into one `docs/src/extensions.md` page rather than
# one page per extension, via `const EXTENSIONS_SINGLE_PAGE = true` in the
# package-owned `docs/docs_config.jl`. `cfg` is the evaluated config.
_extensions_single_page(cfg) =
    _docs_cfg(cfg, :EXTENSIONS_SINGLE_PAGE, false) === true

# The single-page shape: one page, a section per extension, seeded with the
# same inert `@autodocs` fence as the per-extension pages.
function _render_extensions_page(
        pages::Vector{ExtensionPage}, package::AbstractString;
        live::Set{String} = Set{String}()
    )
    io = IOBuffer()
    print(
        io, "# [Extensions](@id extensions)\n\n",
        package, " loads these extensions automatically when their trigger ",
        "packages are available alongside it.\n"
    )
    for page in pages
        print(
            io, "\n## ", page.title, "\n\n",
            "`", page.name, "` is loaded when ", page.title,
            " is available.\n\n",
            "Describe what this extension adds.\n\n",
            _public_api_block(page, package, page.name in live)
        )
    end
    return String(take!(io))
end

# Seed the package-owned extension pages under `docs/src/extensions`, one per
# declared extension. Write-once, like LICENSE and CITATION.cff: an existing
# page is never rewritten, so authored scope prose survives every sync.
# Returns `(created, preserved)` destination paths.
function _apply_extension_pages(
        target_dir::AbstractString,
        inputs::NamedTuple; force::Bool
    )
    created = String[]
    preserved = String[]
    pkg = inputs.PACKAGE
    pkg === nothing && return (created, preserved)
    if _extensions_single_page(_read_docs_config(target_dir))
        pages = _package_extensions(target_dir)
        isempty(pages) && return (created, preserved)
        dest = _dest_path(target_dir, "docs/src/extensions.md")
        if isfile(dest) && !force
            push!(preserved, dest)
        else
            mkpath(dirname(dest))
            _make_writable(dest)
            write(
                dest,
                _render_extensions_page(
                    pages, String(pkg); live = _extensions_in_docs(target_dir)
                )
            )
            push!(created, dest)
        end
        return (created, preserved)
    end
    live = _extensions_in_docs(target_dir)
    for page in _package_extensions(target_dir)
        dest = _dest_path(
            target_dir,
            string("docs/src/extensions/", page.slug, ".md")
        )
        if isfile(dest) && !force
            push!(preserved, dest)
            continue
        end
        mkpath(dirname(dest))
        _make_writable(dest)
        write(
            dest,
            _render_extension_page(page, String(pkg); live = page.name in live)
        )
        push!(created, dest)
    end
    return (created, preserved)
end

# The extension pages a package has on disk that nothing in its nav points at.
#
# A managed `docs/pages.jl` (`_apply_pages` already ran by the time this is
# called) always reflects the current `[extensions]` table, so this only ever
# fires for a bespoke, preserved `pages.jl`: package-owned
# and write-once like before this redesign, so a package declaring an
# extension after forking it gets the page seeded but no nav entry, and
# nothing links to it. Name it, with the entry to add, rather than leaving it
# to be noticed on a published site. Returns a message, or `nothing`
# when all are reachable.
#
# Only pages on disk count: `update` never seeds them, so warning there would
# claim a file is unreachable when it was never written, and the remedy would
# be inert anyway since `_strip_extensions_nav` drops entries with no page.
function _extension_pages_unlinked(target_dir::AbstractString)
    pages = _package_extensions(target_dir)
    isempty(pages) && return nothing
    nav = _dest_path(target_dir, "docs/pages.jl")
    isfile(nav) || return nothing
    text = read(nav, String)
    if _extensions_single_page(_read_docs_config(target_dir))
        isfile(_dest_path(target_dir, "docs/src/extensions.md")) ||
            return nothing
        occursin("extensions.md", text) && return nothing
        return string(
            "docs/pages.jl has no nav entry for extensions.md, so it is ",
            "built but unreachable. This pages.jl carries no ",
            _MANAGED_PAGES_MARKER, " header, so the sync preserves it: add ",
            "\"Extensions\" => \"extensions.md\" to its Reference group by ",
            "hand, or adopt the managed base."
        )
    end
    missing_pages = [
        p
            for p in pages
            if isfile(
                _dest_path(
                    target_dir,
                    string("docs/src/extensions/", p.slug, ".md")
                )
            ) &&
            !occursin("extensions/" * p.slug * ".md", text)
    ]
    isempty(missing_pages) && return nothing
    entries = join(
        (
            string(
                "\"", p.title, "\" => \"extensions/", p.slug,
                ".md\""
            ) for p in missing_pages
        ), ", "
    )
    return string(
        "docs/pages.jl has no nav entry for ",
        length(missing_pages) == 1 ? "the extension page " : "the extension " *
            "pages ",
        join(
            (string("extensions/", p.slug, ".md") for p in missing_pages),
            ", "
        ),
        ", so ", length(missing_pages) == 1 ? "it is" : "they are",
        " built but unreachable. This pages.jl carries no ",
        _MANAGED_PAGES_MARKER, " header, so the sync preserves it instead ",
        "of regenerating its Extensions group: add ", entries,
        " to the \"Extensions\" group by hand, or adopt the managed base ",
        "."
    )
end

# The `[sources]` path pin from the docs env to the registry.
function _ad_docs_sources(ad::Bool)
    ad || return ""
    return "\nADFixtures = {path = \"../test/ADFixtures\"}"
end

# The `[compat]` bounds for the ad-only docs deps (ADFixtures is path-pinned,
# so it carries none). DifferentiationInterfaceTest mirrors the test-env pin.
function _ad_docs_compat(ad::Bool)
    ad || return ""
    return string(
        # 0.13.2 is the first release that resolves alongside FlexiChains.
        "AlgebraOfGraphics = \"0.13.2\"\n",
        "CairoMakie = \"0.15\"\n",
        "Chairmarks = \"1\"\n",
        "DataFramesMeta = \"0.15\"\n",
        "DifferentiationInterfaceTest = \"0.9, 0.10, 0.11\"\n",
        "Statistics = \"1\"\n"
    )
end

# `docs/docs_config.jl` is package-owned, so `update` can neither add the
# `ad-comparison.jl` Literate registration nor drop the retired
# `ad-backends.jl` one from an existing `ad = true` adopter's file: the
# `AD_HEAVY_BENCHMARKS`/`AD_BENCHMARK_STUBS` fragments above only reach a
# package-owned file on first scaffold. Two gaps follow, both
# detected the same way as the diverged `test/ad/setup.jl` case -- scan the
# destination and warn rather than leaving a page silently unbuilt.
#
#   - A registration for the retired `ad-backends.jl` names a source this
#     sync has just deleted. The docs build skips it (see
#     `_render_tutorials`), so the page is simply gone; the dead entry is
#     still the package's to remove.
#   - An adopter who synced before the split has no `HEAVY_BENCHMARKS`/
#     `BENCHMARK_STUBS` consts at all, so the managed `ad-comparison.jl` page
#     is written but never rendered, and every `@ref ad-comparison`/
#     `@ref ad-backends` in the package dangles -- the anchors now live on
#     that page.
function _ad_benchmarks_config_gap(target_dir::AbstractString, ad::Bool)
    ad || return nothing
    cfg = joinpath(target_dir, "docs", "docs_config.jl")
    isfile(cfg) || return nothing
    txt = read(cfg, String)
    msgs = String[]
    if occursin("\"ad-backends.jl\"", txt) || occursin(
            "\"ad-backends.md\"",
            txt
        )
        push!(
            msgs, string(
                "docs/docs_config.jl still registers the retired ",
                "ad-backends tutorial: its source is deleted by this sync, ",
                "so the entry names a file that no longer exists. Remove ",
                "\"ad-backends.jl\" from HEAVY_TUTORIALS and the ",
                "\"ad-backends.md\" pair from TUTORIAL_STUBS. Its content ",
                "now lives on the AD-comparison benchmark page, which ",
                "carries the ad-backends anchor so existing @ref links keep ",
                "resolving."
            )
        )
    end
    if !occursin("\"ad-comparison.jl\"", txt)
        push!(
            msgs, string(
                "docs/docs_config.jl has no HEAVY_BENCHMARKS entry for ",
                "\"ad-comparison.jl\": the managed ad-comparison.jl page is ",
                "written but never rendered, so every @ref ad-comparison and ",
                "@ref ad-backends in this package will dangle. Add ",
                "\"ad-comparison.jl\" to HEAVY_BENCHMARKS and ",
                "\"ad-comparison.md\" => \"# [AD backend comparison](@id ",
                "ad-comparison)\\n\\n## [Choosing a backend](@id ",
                "ad-backends)\" to BENCHMARK_STUBS (a docs_config.jl that ",
                "predates the AD comparison page has neither const yet -- " *
                    "add " *
                    "both)."
            )
        )
    end
    isempty(msgs) && return nothing
    return join(msgs, " ")
end

# The dependency names a rendered `[deps]` fragment declares, read back from
# the fragment itself so the required set cannot drift from what is seeded.
function _declared_dep_names(fragment::AbstractString)
    names = String[]
    for line in split(fragment, '\n')
        m = match(r"^([A-Za-z_][A-Za-z0-9_]*) = \"", line)
        m === nothing || push!(names, m.captures[1])
    end
    return names
end

function _ad_docs_deps_gap(
        target_dir::AbstractString, ad::Bool, adfix_uuid::AbstractString
    )
    ad || return nothing
    proj = joinpath(target_dir, "docs", "Project.toml")
    isfile(proj) || return nothing
    txt = read(proj, String)
    notes = String[]
    # The other direction, and the one an adopter actually hits: a dep the
    # kit seeds for the AD docs pages is missing, because `docs/Project.toml`
    # is package-owned and write-once, so a dep added to the kit after this
    # package was scaffolded never reaches it. The pages are managed, so they
    # `using` it regardless and the build fails on a name the adopter never
    # chose.
    required = _declared_dep_names(_ad_docs_deps(ad, adfix_uuid))
    missing_deps = filter(d -> !occursin(d, txt), required)
    isempty(missing_deps) || push!(
        notes,
        string(
            "docs/Project.toml is missing ", join(missing_deps, ", "),
            ", which the managed AD docs pages load. Add it to [deps] and ",
            "[compat] in docs/Project.toml; the kit cannot, because that ",
            "file is package-owned."
        )
    )
    isempty(notes) && return nothing
    return join(notes, " ")
end

# `test/ad/scenarios.jl` and `test/ADFixtures` are package-owned write-once
# seeds, but `_AD_BACKENDS` drives the managed `ad.yaml` matrix, the
# `codecov.yml` flags and the README badge row. So adding a backend to the kit
# reaches an existing adopter's CI, badges and coverage flags on the next
# sync, and reaches none of the files that make it test anything: the new job
# runs zero tests, reports green, and uploads an empty coverage flag behind a
# public badge (seen as `ad-reversediff-compiled` on
# EpiAwareADTools). `update` cannot write the test item itself, so scan for
# each managed tag and name the ones with nothing behind them.
#
# Detection is textual because the AD items live in their own environment with
# the heavy backends as deps, which `update` must not have to load. A tag is
# matched with a trailing word boundary so `:reversediff` is not satisfied by
# `:reversediff_compiled`.
function _ad_backend_tag_gap(
        target_dir::AbstractString, ad::Bool, bs = _ad_default_backends()
    )
    ad || return nothing
    dir = joinpath(target_dir, "test", "ad")
    isdir(dir) || return nothing
    # Walked recursively to match `run_tests(@__DIR__)`'s own discovery, so a
    # package that files its items under `test/ad/scenarios/` is not reported
    # as having none.
    sources = String[]
    for (root, _, files) in walkdir(dir), f in files
        endswith(f, ".jl") && push!(sources, joinpath(root, f))
    end
    isempty(sources) && return nothing
    # Comment lines are dropped before matching. The seeded `scenarios.jl`
    # ends with a commented example item tagged `:forwarddiff`, which would
    # otherwise read as a live item for a backend that has none.
    lines = mapreduce(readlines, vcat, sources)
    text = join(filter(l -> !startswith(lstrip(l), "#"), lines), "\n")
    # No items at all means the package has not seeded its AD suite yet,
    # which is the scaffold's own starting state rather than drift.
    occursin("@testitem", text) || return nothing
    gaps = filter(b -> !occursin(Regex(":$(b.tag)\\b"), text), bs)
    isempty(gaps) && return nothing
    example = first(gaps)
    return string(
        "test/ad/ has no @testitem tagged ",
        join((":$(b.tag)" for b in gaps), ", "),
        ", but the managed ad.yaml runs a job per backend: each of those ",
        "jobs runs zero tests, reports green, and uploads an empty ",
        join(("$(b.slug)" for b in gaps), ", "),
        " coverage flag behind a public README badge. ",
        "test/ad/scenarios.jl and test/ADFixtures are package-owned seeds ",
        "that update cannot extend. Add a test item per backend, e.g. ",
        "`@testitem \"", example.header, " gradients\" tags = ",
        _ad_scenario_tags(example), " setup = [ADHelpers] begin ",
        "test_working_backend(\"", example.header, "\") end`, and the ",
        "matching (; name, backend) entry to ADFixtures.backends()."
    )
end

# `test/ad/Project.toml` and `test/ADFixtures/Project.toml` are package-owned
# seeds, but the managed `test/ad/setup.jl` and `run_selected.jl` load every
# selected backend's package. Enabling a backend on an existing package
# therefore breaks every AD job unless its package is in both environments, so
# name the exact line to add for each package that is missing.
function _ad_backend_deps_gap(
        target_dir::AbstractString, ad::Bool, bs
    )
    ad || return nothing
    notes = String[]
    for rel in ("test/ad/Project.toml", "test/ADFixtures/Project.toml")
        f = joinpath(target_dir, rel)
        isfile(f) || continue
        deps = try
            get(Pkg.TOML.parsefile(f), "deps", Dict{String, Any}())
        catch
            continue
        end
        missing_pkgs = filter(
            p -> !haskey(deps, p), _ad_backend_pkg_list(bs)
        )
        isempty(missing_pkgs) && continue
        lines = join(
            (
                "$p = \"$(get(_AD_PKG_UUIDS, p, "<uuid>"))\""
                    for p in missing_pkgs
            ), "; "
        )
        push!(
            notes,
            "$rel has no [deps] entry for $(join(missing_pkgs, ", ")), but " *
                "the managed test/ad/setup.jl loads it for the selected " *
                "`ad_backends`, so every AD job will fail. Add to [deps]: " *
                lines
        )
    end
    isempty(notes) && return nothing
    return join(notes, " ")
end

# `reactant` is in the catalogue, but DifferentiationInterface has no Reactant
# extension yet, so `AutoReactant()` cannot differentiate through it.
const _AD_REACTANT_WARNING = "`ad_backends` includes \"reactant\", but " *
    "DifferentiationInterface has no Reactant backend yet (checked up to " *
    "0.7.22), so the Reactant AD job will fail until it does."

# The docs-env `[deps]` fragment the benchmark page's trend plot needs
# (`DocsBuild._write_overall_trend_plot`). Without it the plot degrades to an
# `@info` note, so a freshly scaffolded benchmark page would never render it.
function _bench_docs_deps(benchmarks::Bool)
    benchmarks || return ""
    return "Plots = \"91a5bcdd-55d7-5caf-9e0b-520d859cae80\"\n"
end

# The `[compat]` bound for the benchmark-only docs dep.
function _bench_docs_compat(benchmarks::Bool)
    benchmarks || return ""
    return "Plots = \"1.41\"\n"
end

# The top-level "Benchmarks" nav entry: its own group, a
# sibling of "Getting started"/"API reference"/"Extensions", never nested
# inside Tutorials -- the shape EpiAwareADTools asked for ("Benchmarks:
# Performance over time, AD comparison"), rather than five one-off per-repo
# nav edits. "Performance over time" appears with `benchmarks = true`, "AD
# comparison" with `ad = true`, both under `docs/src/benchmarks/`. Either
# alone still gets its own single-entry dropdown, like Extensions, so the
# group reads as its own header drop down regardless of how many pages it
# holds, rather than a bare flat link for the single-page case. A package
# with neither flag gets no entry and no group. See
# `_benchmarks_nav_entries`, with the rest of the skeleton below.

# A managed `docs/pages.jl` carries a current "Benchmarks" group on every
# `_apply_pages` run, so this only ever fires for a bespoke, preserved
# `pages.jl`: package-owned and write-once like
# `docs/docs_config.jl` (see `_ad_benchmarks_config_gap` above), so `update`
# cannot add the entry a fresh scaffold seeds to a forked file.
# Two ways an existing adopter's `pages.jl` can now be stale: an `ad = true`
# adopter who synced before the AD-comparison split has no nav entry pointing at
# `benchmarks/ad-comparison.md` at all, and ANY `benchmarks = true` adopter
# (regardless of `ad`) who synced before the AD-comparison split still has the
# flat `"Benchmarks" => "benchmarks.md"` entry, which now points at a path the
# build no longer writes (the performance-history page moved to
# `benchmarks/over-time.md`). Either gap leaves a page that still builds but
# does not appear in the docs sidebar. NEWS.md documents the fix; warn at update
# time too, so it is not discoverable only by reading NEWS.md.
function _benchmarks_nav_gap(
        target_dir::AbstractString, benchmarks::Bool, ad::Bool
    )
    (benchmarks || ad) || return nothing
    pages = joinpath(target_dir, "docs", "pages.jl")
    isfile(pages) || return nothing
    txt = read(pages, String)
    missing_history = benchmarks && !occursin("benchmarks/over-time.md", txt)
    missing_ad = ad && !occursin("benchmarks/ad-comparison.md", txt)
    (missing_history || missing_ad) || return nothing
    missing = String[]
    missing_history && push!(
        missing,
        "benchmarks/over-time.md (Performance over time)"
    )
    missing_ad && push!(
        missing,
        "benchmarks/ad-comparison.md (AD comparison)"
    )
    entry = lstrip(_benchmarks_nav(benchmarks, ad), [',', '\n', ' '])
    return string(
        "docs/pages.jl has no \"Benchmarks\" nav entry for ",
        join(missing, " or "), " -- a pages.jl that predates the " *
            "AD-comparison split may ",
        "still carry a stale flat \"Benchmarks\" => \"benchmarks.md\" ",
        "entry pointing at a path the build no longer writes. Replace any ",
        "existing \"Benchmarks\" entry in the pages array in ",
        "docs/pages.jl with: ", entry
    )
end

# --- the managed docs/pages.jl base + package extension points --------------
#
#
# A package-owned skeleton forked once at scaffold time and never touched
# again would drift, as a survey of every adopter showed: three orphaned
# AD-backends tutorials, a Benchmarks nav stale since the AD-comparison split
# (`_benchmarks_nav_gap` above can only warn about it, because the file is
# write-once), and label drift ("Modules" for "API reference", "Developer" for
# "Development") nothing could self-heal. It is a MANAGED template like any
# other: `scaffold`/`update` regenerate it in full on every run (`_docs_nav`,
# below). A package extends it through optional constants in the package-owned
# `docs/docs_config.jl` (see `templates/docs/docs_config.jl`) instead of editing
# the generated file, read below with the same isdefined-or-default fallback
# `make.jl`'s own `_cfg` applies at docs-build time.
#
# Migration safety is the part that must not be got wrong: overwriting a
# bespoke `pages.jl` would delete real docs navigation -- ten adopters have
# one (EpiAwareADTools' "Tools", ScoringRules' "Guide", ComposedDistributions'
# "Developer", ...). `_apply_pages` writes the managed base only when the
# committed file already carries `_MANAGED_PAGES_MARKER`, or no file exists
# yet, regardless of `force`: unlike every other package-owned skeleton,
# there is no forced reset back to the seeded version, because a forced reset
# here is exactly the clobber this whole redesign exists to prevent.
# Otherwise the file is preserved untouched and a warning names exactly which
# of its existing top-level groups the generated base would not reproduce,
# with the `docs_config.jl` snippet that would carry them across.

# Written into the header of every kit-generated `docs/pages.jl`, so a later
# `update` can tell a managed file (safe to regenerate) from a bespoke one
# (preserve and warn). This is the inverse of `_MANAGED_OVERRIDE_MARKER`:
# there the marker's presence keeps a managed file from resyncing; here the
# marker's absence is what keeps a package-owned file from being overwritten.
const _MANAGED_PAGES_MARKER = "EPIAWARE_MANAGED_PAGES"

# Evaluate a target's `docs/docs_config.jl` in a fresh, throwaway module so
# its constants -- including the four pages.jl extension points -- read back
# as real Julia values rather than being regex-scraped, the way
# `_package_extensions` parses Project.toml structurally instead of with a
# pattern. A real evaluation also resolves an adopter's own indirection (a
# `Vector{Pair}` built through intermediate variables) the same way reading
# `pages` back in `_pages_group_labels` below does. Returns `nothing` when
# the file is absent or fails to evaluate (e.g. an unsubstituted
# `{{PLACEHOLDER}}` template is not valid Julia, tolerated the same way
# `_package_extensions` tolerates a TOML parse failure).
function _read_docs_config(target_dir::AbstractString)
    cfg = _dest_path(target_dir, "docs/docs_config.jl")
    isfile(cfg) || return nothing
    mod = Module(:_EpiAwareDocsConfig)
    try
        Base.include_string(mod, read(cfg, String), cfg)
    catch
        return nothing
    end
    return mod
end

# A module built by `include_string` inside the very call that reads it back
# (as `_read_docs_config`/`_pages_group_labels` do) defines its bindings in a
# world newer than the calling frame's, and Julia 1.12 world-age-guards a
# global binding the same way it already guarded method dispatch -- both
# `isdefined` and `getfield` must run through `Base.invokelatest`, or the read
# warns now and errors on a future Julia. Shared by `_docs_cfg` below and
# `_pages_group_labels`.
_get_binding(mod::Module, sym::Symbol, default) =
    isdefined(mod, sym) ? getfield(mod, sym) : default

# The same isdefined-or-default fallback `make.jl`'s own `_cfg` applies at
# docs-build time, applied here at scaffold/update time instead: `mod` is
# `nothing` (no docs_config.jl, or it failed to evaluate) or lacks `sym` (a
# file written before this constant existed) both default quietly.
function _docs_cfg(mod, sym::Symbol, default)
    return mod === nothing ? default :
        Base.invokelatest(_get_binding, mod, sym, default)
end

# Render an arbitrary nav value -- a page path, or a nested vector of
# `"Title" => value` pairs -- as `pages.jl`-style Julia source, so a
# `PACKAGE_SECTIONS`/`DEVELOPMENT_EXTEND_PAGE` value (already resolved to a
# real Julia value by `_read_docs_config`) comes back out formatted like the
# rest of the managed base, rather than through `repr`, which does not follow
# this file's indentation convention. `indent` is the current entry's own
# indentation, so a nested vector's entries and closing bracket can be
# indented relative to it.
function _render_nav_value(value, indent::AbstractString)
    if value isa AbstractString
        return string("\"", value, "\"")
    elseif value isa Pair
        return string(
            "\"", String(value.first), "\" => ",
            _render_nav_value(value.second, indent)
        )
    elseif value isa AbstractVector
        inner = indent * "    "
        entries = [inner * _render_nav_value(v, inner) for v in value]
        return string("[\n", join(entries, ",\n"), ",\n", indent, "]")
    else
        error(
            "pages.jl nav value must be a String, Pair or Vector, got a " *
                string(typeof(value))
        )
    end
end

# --- the documentation skeleton ---------------------------------------------
#
# The top level follows the four kinds of documentation, then Benchmarks and
# Development: Home, Tutorials, How-to guides, Explanation, Reference,
# Benchmarks, the package's own `PACKAGE_SECTIONS`, Development and Release
# notes. A group with no pages is left out. A package names its pages in
# `docs/docs_config.jl`, each relative to its group's folder under `docs/src`;
# the kit owns the labels, the order and the folders.

# The tutorials folder the skeleton expects `TUTORIALS_SUBDIR` to name.
const _TUTORIALS_DIR = "tutorials"

# The tutorial sub-folder the kit always places first.
const _GETTING_STARTED_DIR = "getting-started"

# Where the Tutorials overview lived in the earlier layout, relative to
# `docs/src`.
const _LEGACY_OVERVIEW = "getting-started/index.md"

# Where the kit seeds the Tutorials overview (its `SCAFFOLD_TEMPLATES` dest).
const _OVERVIEW_DEST = "docs/src/tutorials/index.md"

# --- the Development group's pages ------------------------------------------
#
# The kit writes the three pages the "Development" group names. The overview
# is package-owned: seeded once, by `update` too, since the managed nav
# always names it. Contributing and Release process are managed and
# re-rendered on every sync, unless the package lists the file name in
# `DEVELOPMENT_OWNED_PAGES` in `docs/docs_config.jl`. A listed page is
# seeded once if missing and then left alone.
#
# Many packages wrote their own pages at these paths before the kit seeded
# any, and a sync must not replace them. An unlisted page whose heading is
# not the kit's is kept, and `update` warns with the line to add to keep it
# for good. The heading carries the kit's `@id` anchor, so a kit render is
# recognised without any marker on the page.
const _DEV_OVERVIEW_DEST = "docs/src/developer/index.md"
const _DEV_MANAGED_DESTS = (
    "docs/src/developer/contributing.md",
    "docs/src/developer/release-process.md",
)

# The file names a package owns under `docs/src/developer/`, read from its
# committed `docs/docs_config.jl`. Empty when absent or unset.
function _dev_owned_pages(target_dir::AbstractString)
    cfg = _read_docs_config(target_dir)
    pages = _docs_cfg_list(cfg, :DEVELOPMENT_OWNED_PAGES)
    return Set(String[String(p) for p in pages])
end

# Whether the page at `to` is a render of the kit's template: its first line
# (the heading with the kit's `@id`) matches the fresh render's.
function _dev_page_is_kits(to::AbstractString, rendered::AbstractString)
    first_line(text) = first(split(text, '\n'; limit = 2))
    return first_line(read(to, String)) == first_line(rendered)
end

# The `update` warning for unlisted developer pages kept because the package
# wrote them: which files, and the `docs_config.jl` line that keeps them.
function _dev_owned_warning(kept::Vector{String}, owned::Set{String})
    names = sort!(unique(vcat(collect(owned), basename.(kept))))
    list = join(("\"" * n * "\"" for n in names), ", ")
    return string(
        "docs: ", join(kept, " and "), " ",
        length(kept) == 1 ? "is" : "are",
        " the package's own, not the kit's managed page, so ",
        length(kept) == 1 ? "it was" : "they were",
        " kept. To keep ", length(kept) == 1 ? "it" : "them",
        ", add `const DEVELOPMENT_OWNED_PAGES = [", list,
        "]` to docs/docs_config.jl. To take the kit's ",
        length(kept) == 1 ? "page instead, delete the file" :
            "pages instead, delete the files",
        " and run `update` again."
    )
end

# The opening of the managed Contributing page. A package in the org that
# owns the shared `.github` repo, or one that opts into the org branding,
# follows that org's contributing guide. Any other package points at ColPrac
# alone rather than at a guide its org may not have.
function _contributing_guide(pkg, org, org_branding::Bool)
    name = pkg === nothing ? "This package" : string("`", pkg, "`")
    colprac = "[ColPrac](https://github.com/SciML/ColPrac)"
    if org_branding || org == WORKFLOWS_ORG
        return string(
            name, " follows the ", WORKFLOWS_ORG, " [contributing guide](",
            "https://github.com/", WORKFLOWS_ORG,
            "/.github/blob/main/CONTRIBUTING.md) and ", colprac, "."
        )
    end
    return string(name, " follows ", colprac, ".")
end

# The see-also line under the Contributing page's "Use of AI tools" section,
# under the same condition as `_contributing_guide`'s org link. Empty
# otherwise: the section stands on its own.
function _contributing_ai_see_also(org, org_branding::Bool)
    (org_branding || org == WORKFLOWS_ORG) || return ""
    return string(
        "See also the ", WORKFLOWS_ORG, " [policy on AI tools](",
        "https://github.com/", WORKFLOWS_ORG,
        "/.github/blob/main/CONTRIBUTING.md#use-of-ai-tools).\n"
    )
end

# The package-named groups after Tutorials: the `docs_config.jl` constant, the
# nav label and the folder under `docs/src` its pages live in.
const _DOCS_GROUPS = (
    (:HOW_TO_GUIDES, "How-to guides", "how-to"),
    (:EXPLANATION, "Explanation", "explanation"),
    (:REFERENCE, "Reference", "reference"),
    (:BENCHMARK_PAGES, "Benchmarks", "benchmarks"),
)

# The bibliography page, relative to `docs/src`: placed under Reference when
# the package has a `docs/src/refs.bib`, and written by the docs build.
const _REFERENCES_PAGE = "reference/references.md"

# Every page path in a nav value, depth first.
function _nav_leaves(value)
    leaves = String[]
    _nav_leaves!(leaves, value)
    return leaves
end

function _nav_leaves!(leaves::Vector{String}, value)
    if value isa AbstractString
        push!(leaves, String(value))
    elseif value isa Pair
        _nav_leaves!(leaves, value.second)
    elseif value isa AbstractVector
        for v in value
            _nav_leaves!(leaves, v)
        end
    end
    return leaves
end

# A nav value with every page path prefixed by `dir`: a package names a page
# relative to its group's folder and the kit places it.
function _prefix_nav(value, dir::AbstractString)
    if value isa AbstractString
        return string(dir, "/", value)
    elseif value isa Pair
        return String(value.first) => _prefix_nav(value.second, dir)
    elseif value isa AbstractVector
        return Any[_prefix_nav(v, dir) for v in value]
    end
    return error(
        "docs_config.jl nav value must be a String, Pair or Vector, got a " *
            string(typeof(value))
    )
end

# A list-valued `docs_config.jl` constant as a `Vector{Any}`, empty when the
# file is absent or predates the constant.
_docs_cfg_list(cfg, sym::Symbol) = collect(Any, _docs_cfg(cfg, sym, Any[]))

# Whether a tutorial sub-group is the getting-started one, which the kit
# places first whatever order the package lists them in: titled "Getting
# started", or holding only pages under `getting-started/`.
function _is_getting_started(entry)
    entry isa Pair || return false
    lowercase(strip(String(entry.first))) == "getting started" && return true
    leaves = _nav_leaves(entry.second)
    return !isempty(leaves) &&
        all(l -> startswith(l, _GETTING_STARTED_DIR * "/"), leaves)
end

# The Tutorials overview: `index.md` in the tutorials folder, or the earlier
# `getting-started/index.md` for a package that has not moved it yet.
# `nothing` when neither is on disk.
function _tutorials_overview(target_dir::AbstractString, subdir::AbstractString)
    for rel in (string(subdir, "/index.md"), _LEGACY_OVERVIEW)
        isfile(_dest_path(target_dir, "docs/src/" * rel)) && return rel
    end
    return nothing
end

# The Tutorials group: the overview, then the `TUTORIALS` sub-groups with the
# getting-started one first, then any earlier `PACKAGE_TUTORIALS` entries,
# which name their pages relative to `docs/src` and are kept where they are.
function _tutorials_nav(target_dir::AbstractString, cfg)
    subdir = _tutorials_subdir(target_dir)
    entries = Any[]
    overview = _tutorials_overview(target_dir, subdir)
    overview === nothing || push!(entries, "Overview" => overview)
    groups = _docs_cfg_list(cfg, :TUTORIALS)
    ordered = vcat(
        filter(_is_getting_started, groups),
        filter(!_is_getting_started, groups)
    )
    append!(entries, _prefix_nav(ordered, subdir))
    append!(entries, _docs_cfg_list(cfg, :PACKAGE_TUTORIALS))
    return entries
end

# The kit's own Benchmarks pages: "Performance over time" with
# `benchmarks = true`, the AD-comparison report with `ad = true`.
function _benchmarks_nav_entries(benchmarks::Bool, ad::Bool)
    entries = Pair{String, String}[]
    benchmarks && push!(
        entries, "Performance over time" => "benchmarks/over-time.md"
    )
    ad && push!(entries, "AD comparison" => "benchmarks/ad-comparison.md")
    return entries
end

# The kit's Benchmarks group as a `pages` entry, for the advice
# `_benchmarks_nav_gap` gives a bespoke `pages.jl`. Empty with neither flag.
function _benchmarks_nav(benchmarks::Bool, ad::Bool)
    entries = _benchmarks_nav_entries(benchmarks, ad)
    isempty(entries) && return ""
    return ",\n    " * _render_nav_value("Benchmarks" => entries, "    ")
end

# One entry per extension the package declares, each pointing at its page
# under `docs/src/extensions/`; with `EXTENSIONS_SINGLE_PAGE` set, the single
# `extensions.md` leaf instead. Empty when there are no extensions.
function _extensions_nav_entries(target_dir::AbstractString, cfg = nothing)
    pages = _package_extensions(target_dir)
    if _extensions_single_page(cfg)
        return isempty(pages) ? Pair{String, String}[] : "extensions.md"
    end
    return Pair{String, String}[
        p.title => string("extensions/", p.slug, ".md") for p in pages
    ]
end

# The "Development" group: Overview, Contributing, the package's own
# `DEVELOPMENT_EXTEND_PAGE` leaf when set, and Release process. The kit seeds
# all three fixed pages (see `_DEV_OVERVIEW_DEST` and `_DEV_MANAGED_DESTS`),
# so the group is always there. A package that wrote a `developer/faq.md`
# keeps it as a last "Developer FAQ" entry; the kit seeds no FAQ.
function _development_nav_entries(target_dir::AbstractString, extend_leaf)
    entries = Any[
        "Overview" => "developer/index.md",
        "Contributing" => "developer/contributing.md",
    ]
    extend_leaf === nothing || push!(entries, extend_leaf)
    push!(entries, "Release process" => "developer/release-process.md")
    isfile(_dest_path(target_dir, "docs/src/developer/faq.md")) &&
        push!(entries, "Developer FAQ" => "developer/faq.md")
    return entries
end

# Add a top-level group unless it has no pages.
function _push_group!(nav::Vector{Any}, title::AbstractString, entries)
    isempty(entries) || push!(nav, String(title) => entries)
    return nav
end

@doc raw"""
    _docs_nav(target_dir, cfg; benchmarks, ad)

The managed docs navigation tree for `target_dir`, as the value `pages`
binds to.

The top-level groups and their order are the kit's: Home, Tutorials, How-to
guides, Explanation, Reference, Benchmarks, the package's `PACKAGE_SECTIONS`,
Development and Release notes, with any group that has no pages left out.
`cfg` is the evaluated `docs/docs_config.jl` (or `nothing`), whose
`TUTORIALS`, `HOW_TO_GUIDES`, `EXPLANATION`, `REFERENCE` and
`BENCHMARK_PAGES` name pages relative to the group's folder. The earlier
`PACKAGE_TUTORIALS` and `GETTING_STARTED_FAQ` are still placed, at their old
paths, under Tutorials and How-to guides, so a package that has not moved
its pages keeps building. A package with a `docs/src/refs.bib` gets a
"References" page at the foot of Reference.
"""
function _docs_nav(target_dir::AbstractString, cfg; benchmarks::Bool, ad::Bool)
    nav = Any["Home" => "index.md"]
    _push_group!(nav, "Tutorials", _tutorials_nav(target_dir, cfg))
    group = Dict{Symbol, Vector{Any}}()
    for (sym, _, dir) in _DOCS_GROUPS
        group[sym] = _prefix_nav(_docs_cfg_list(cfg, sym), dir)
    end
    faq = _docs_cfg(cfg, :GETTING_STARTED_FAQ, nothing)
    faq === nothing || push!(group[:HOW_TO_GUIDES], "FAQ" => faq)
    _push_group!(nav, "How-to guides", group[:HOW_TO_GUIDES])
    _push_group!(nav, "Explanation", group[:EXPLANATION])
    reference = Any[
        "Public API" => "lib/public.md", "Internal API" => "lib/internals.md",
    ]
    extensions = _extensions_nav_entries(target_dir, cfg)
    isempty(extensions) || push!(reference, "Extensions" => extensions)
    append!(reference, group[:REFERENCE])
    # A package with a bibliography gets its page at the foot of Reference,
    # unless `REFERENCE` already names it. The docs build writes the page.
    if isfile(_dest_path(target_dir, "docs/src/refs.bib")) &&
            !(_REFERENCES_PAGE in _nav_leaves(reference))
        push!(reference, "References" => _REFERENCES_PAGE)
    end
    _push_group!(nav, "Reference", reference)
    bench = Any[_benchmarks_nav_entries(benchmarks, ad)...]
    append!(bench, group[:BENCHMARK_PAGES])
    _push_group!(nav, "Benchmarks", bench)
    append!(nav, _docs_cfg_list(cfg, :PACKAGE_SECTIONS))
    _push_group!(
        nav, "Development",
        _development_nav_entries(
            target_dir, _docs_cfg(cfg, :DEVELOPMENT_EXTEND_PAGE, nothing)
        )
    )
    push!(nav, "Release notes" => "release-notes.md")
    return nav
end

# --- moving a package onto the skeleton -------------------------------------
#
# `update` never moves or rewrites a package's pages. A package still on the
# earlier layout gets the new top-level groups with its pages at their old
# paths (see `_docs_nav`), so its site keeps building, plus one warning that
# lists the moves and the `docs_config.jl` edits that finish the job.

# The folder name for a tutorial sub-group title: "Populations and places" ->
# "populations-and-places".
function _group_folder(title::AbstractString)
    return strip(replace(lowercase(String(title)), r"[^a-z0-9]+" => "-"), '-')
end

# `value` with the leading `dir/` taken off every page path.
function _unprefix_nav(value, dir::AbstractString)
    if value isa AbstractString
        return startswith(value, dir * "/") ?
            String(value[(ncodeunits(dir) + 2):end]) : String(value)
    elseif value isa Pair
        return String(value.first) => _unprefix_nav(value.second, dir)
    elseif value isa AbstractVector
        return Any[_unprefix_nav(v, dir) for v in value]
    end
    return value
end

# Records the moves one migration needs. `subdir` is the package's current
# tutorials folder.
struct _LayoutMoves
    target_dir::String
    subdir::String
    moves::Vector{Pair{String, String}}
    rekeys::Vector{Pair{String, String}}
    renamed::Vector{Pair{String, String}}
end

_LayoutMoves(target_dir, subdir) = _LayoutMoves(
    String(target_dir), String(subdir), Pair{String, String}[],
    Pair{String, String}[], Pair{String, String}[]
)

# Plan the move of the page at `old` (relative to `docs/src`) to `new`
# (relative to the new tutorials folder), returning `new`. A Literate page
# moves as its `.jl` source, and a source in the current tutorials folder
# gets its registration key changed when its relative path changes.
function _plan_tutorial_move!(
        m::_LayoutMoves, old::AbstractString, new::AbstractString
    )
    old_stem, new_stem = splitext(old)[1], splitext(new)[1]
    jl = old_stem * ".jl"
    if isfile(_dest_path(m.target_dir, "docs/src/" * jl))
        push!(m.moves, jl => string(_TUTORIALS_DIR, "/", new_stem, ".jl"))
        prefix = m.subdir * "/"
        if startswith(jl, prefix)
            key = jl[(ncodeunits(prefix) + 1):end]
            key == new_stem * ".jl" || push!(m.rekeys, key => new_stem * ".jl")
        end
    else
        push!(m.moves, String(old) => string(_TUTORIALS_DIR, "/", new))
    end
    return String(new)
end

# `value` (a `PACKAGE_TUTORIALS` sub-group) with each page planned into
# `folder` and renamed to its path there.
function _plan_group_moves!(m::_LayoutMoves, value, folder::AbstractString)
    if value isa AbstractString
        new = string(folder, "/", basename(value))
        return _plan_tutorial_move!(m, value, new)
    elseif value isa Pair
        inner = _plan_group_moves!(m, value.second, folder)
        return String(value.first) => inner
    elseif value isa AbstractVector
        return Any[_plan_group_moves!(m, v, folder) for v in value]
    end
    return value
end

# Render one migration step's `docs_config.jl` constant.
_config_snippet(name, value) = string(
    "    const ", name, " = ", _render_nav_value(value, "    ")
)

@doc raw"""
    _docs_layout_migration(target_dir, cfg = _read_docs_config(target_dir))

What a package still on the earlier docs layout has to do to adopt the
skeleton, as an `update` warning, or `nothing` when there is nothing to do.

It lists the file moves (the Tutorials overview, each `PACKAGE_TUTORIALS`
page into a sub-folder named after its sub-group, the `GETTING_STARTED_FAQ`
page into `how-to/`, and any other page in the old tutorials folder) and the
`docs_config.jl` edits: the `TUTORIALS` and `HOW_TO_GUIDES` to write, the
tutorial registrations to re-key by their new relative paths, and the
`PACKAGE_SECTIONS` that fit one of the standard groups. Nothing is moved or
rewritten here.
"""
function _docs_layout_migration(
        target_dir::AbstractString, cfg = _read_docs_config(target_dir)
    )
    subdir = _tutorials_subdir(target_dir)
    m = _LayoutMoves(target_dir, subdir)
    on_disk(rel) = isfile(_dest_path(target_dir, "docs/src/" * rel))
    overview_dest = _TUTORIALS_DIR * "/index.md"
    on_disk(_LEGACY_OVERVIEW) && !on_disk(overview_dest) &&
        push!(m.moves, _LEGACY_OVERVIEW => overview_dest)
    edits = String[]
    subdir == _TUTORIALS_DIR ||
        push!(edits, "    const TUTORIALS_SUBDIR = \"$(_TUTORIALS_DIR)\"")
    append!(edits, _plan_legacy_tutorials!(m, cfg))
    subdir == _TUTORIALS_DIR || _plan_subdir_moves!(m, cfg, subdir, on_disk)
    isempty(m.moves) && isempty(edits) && return nothing
    return _layout_message(m, edits, _section_suggestions(cfg))
end

# Earlier-layout tutorials: a bare page joins Getting started, a sub-group gets
# a folder of its own, and the FAQ moves to How-to guides. Records the moves on
# `m` and returns the `docs_config.jl` edits they call for.
function _plan_legacy_tutorials!(m, cfg)
    legacy = _docs_cfg_list(cfg, :PACKAGE_TUTORIALS)
    faq = _docs_cfg(cfg, :GETTING_STARTED_FAQ, nothing)
    getting_started = Any[]
    tutorials = Any[]
    for entry in legacy
        if entry isa Pair && entry.second isa AbstractVector
            folder = _group_folder(String(entry.first))
            moved = _plan_group_moves!(m, entry.second, folder)
            push!(tutorials, String(entry.first) => moved)
        else
            push!(
                getting_started,
                _plan_group_moves!(m, entry, _GETTING_STARTED_DIR)
            )
        end
    end
    isempty(getting_started) ||
        pushfirst!(tutorials, "Getting started" => getting_started)
    edits = String[]
    isempty(tutorials) || push!(edits, _config_snippet("TUTORIALS", tutorials))
    if faq !== nothing
        page = basename(String(faq))
        push!(m.moves, String(faq) => "how-to/" * page)
        push!(edits, _config_snippet("HOW_TO_GUIDES", Any["FAQ" => page]))
    end
    (isempty(legacy) && faq === nothing) ||
        push!(edits, "    delete PACKAGE_TUTORIALS and GETTING_STARTED_FAQ")
    return edits
end

# Anything else in a custom tutorials folder keeps its relative path in the new
# one: pages other groups name, and registered sources.
function _plan_subdir_moves!(m, cfg, subdir::AbstractString, on_disk)
    prefix = subdir * "/"
    others = vcat(
        _nav_leaves(_docs_cfg_list(cfg, :PACKAGE_SECTIONS)),
        _nav_leaves(_docs_cfg(cfg, :DEVELOPMENT_EXTEND_PAGE, Any[]))
    )
    for leaf in unique(others)
        startswith(leaf, prefix) || continue
        new = _plan_tutorial_move!(m, leaf, leaf[(ncodeunits(prefix) + 1):end])
        push!(m.renamed, leaf => string(_TUTORIALS_DIR, "/", new))
    end
    moved = Set(first.(m.moves))
    sources = vcat(
        _docs_cfg_list(cfg, :LIGHT_TUTORIALS),
        _docs_cfg_list(cfg, :HEAVY_TUTORIALS)
    )
    for src in sources
        old = prefix * String(src)
        (old in moved || !on_disk(old)) && continue
        push!(m.moves, old => string(_TUTORIALS_DIR, "/", src))
    end
    return m
end

# PACKAGE_SECTIONS whose pages all sit in one standard group's folder, as text
# suggesting each moves into that group.
function _section_suggestions(cfg)
    suggestions = String[]
    for s in _docs_cfg_list(cfg, :PACKAGE_SECTIONS)
        s isa Pair || continue
        leaves = _nav_leaves(s.second)
        isempty(leaves) && continue
        for (sym, label, dir) in _DOCS_GROUPS
            all(l -> startswith(l, dir * "/"), leaves) || continue
            value = _unprefix_nav(s.second, dir)
            entries = value isa AbstractVector ? value :
                Any[String(s.first) => value]
            push!(
                suggestions,
                string(
                    "    move \"", s.first, "\" from PACKAGE_SECTIONS into ",
                    label, ":\n", _config_snippet(sym, entries)
                )
            )
        end
    end
    return suggestions
end

# `intro`, then one `"from" -> "to"` line for each distinct pair.
function _print_renames(io::IO, intro::AbstractString, pairs)
    isempty(pairs) && return
    print(io, intro)
    for (from, to) in unique(pairs)
        print(io, "\n      \"", from, "\" -> \"", to, "\"")
    end
    return
end

# The text of the migration warning: what to move, what to change in
# `docs_config.jl`, and what to update afterwards.
function _layout_message(m, edits, suggestions)
    io = IOBuffer()
    print(
        io,
        "docs: docs/pages.jl now uses the top-level groups Home, Tutorials, ",
        "How-to guides, Explanation, Reference, Benchmarks and Development. ",
        "This package's pages are still in the old layout, so ",
        "pages.jl names them at their current paths and the site builds ",
        "as before. Nothing was moved. To adopt the layout:"
    )
    if !isempty(m.moves)
        print(io, "\n  Move (e.g. with `git mv`):")
        for (from, to) in unique(m.moves)
            print(io, "\n    docs/src/", from, " -> docs/src/", to)
        end
    end
    config_edits = !isempty(edits) || !isempty(m.rekeys) ||
        !isempty(m.renamed) || !isempty(suggestions)
    config_edits && print(io, "\n  In docs/docs_config.jl:")
    for e in edits
        print(io, "\n", e)
    end
    _print_renames(
        io,
        string(
            "\n    re-key these tutorial sources by their new relative ",
            "path wherever they are named (LIGHT_TUTORIALS, HEAVY_TUTORIALS, ",
            "FORCE_STUB_TUTORIALS, TUTORIAL_ENVIRONMENTS, and as .md in ",
            "TUTORIAL_STUBS):"
        ),
        m.rekeys
    )
    _print_renames(
        io,
        string(
            "\n    name these pages by their new paths in PACKAGE_SECTIONS ",
            "or DEVELOPMENT_EXTEND_PAGE:"
        ),
        m.renamed
    )
    for s in suggestions
        print(io, "\n", s)
    end
    print(
        io,
        "\n  Then update links that name the old paths, such as docs URLs ",
        "in the README and the keys of INDEX_REWRITES."
    )
    return String(take!(io))
end

# The top-level nav group labels a `pages.jl` source (on disk, or a freshly
# rendered replacement) declares, read by evaluating the array `pages` binds
# to rather than pattern-matching the source -- real evaluation resolves an
# adopter's own indirection (e.g. `pages = ["Getting started" =>
# getting_started_pages, ...]`, as CensoredDistributions.jl's bespoke file
# does) the same way `_read_docs_config` does for `docs_config.jl`. Returns
# `nothing` when `text` fails to evaluate or does not bind `pages` to a
# vector.
function _pages_group_labels(text::AbstractString)
    val = _eval_pages(text)
    val === nothing && return nothing
    return String[String(e.first) for e in val if e isa Pair]
end

# The value a `pages.jl` source binds `pages` to, evaluated in a throwaway
# module, or `nothing` when it fails to evaluate or `pages` is not a vector.
# `file` names the source in any error it raises. Shared by
# `_pages_group_labels` and `test_docs_layout`.
function _eval_pages(text::AbstractString, file::AbstractString = "pages.jl")
    mod = Module(:_EpiAwarePages)
    try
        Base.include_string(mod, text, file)
    catch
        return nothing
    end
    val = Base.invokelatest(_get_binding, mod, :pages, nothing)
    return val isa AbstractVector ? val : nothing
end

# Earlier group labels whose pages the skeleton still places, under a new
# label: Getting started under Tutorials, the API reference and Extensions
# under Reference.
const _RENAMED_GROUPS = ("Getting started", "API reference", "Extensions")

# `update`'s migration-safety message when a bespoke `pages.jl` (no
# `_MANAGED_PAGES_MARKER`) is preserved rather than regenerated: names
# exactly which of its existing top-level groups the generated managed base
# would not reproduce, together with the `docs_config.jl` snippet
# (`PACKAGE_SECTIONS`) that would carry them across -- turning a silent
# clobber this never performs into an actionable migration instruction
# instead. `nothing` when every existing group would carry over unchanged, or
# when `bespoke_text` fails to evaluate (e.g. it does not even parse) --
# there is nothing specific to say in that case.
function _pages_groups_at_risk(
        bespoke_text::AbstractString,
        generated_text::AbstractString
    )
    bespoke = _pages_group_labels(bespoke_text)
    bespoke === nothing && return nothing
    generated = something(_pages_group_labels(generated_text), String[])
    at_risk = filter(
        l -> !(l in generated) && !(l in _RENAMED_GROUPS), unique(bespoke)
    )
    isempty(at_risk) && return nothing
    snippet = join(
        (string("\"", l, "\" => [...]") for l in at_risk), ", "
    )
    return string(
        "docs/pages.jl is package-owned (no ", _MANAGED_PAGES_MARKER,
        " header) and was preserved. If it were replaced by the managed ",
        "base, these existing top-level group", length(at_risk) == 1 ? "" : "s",
        " would not be reproduced: ", join(at_risk, ", "),
        ". Add ", length(at_risk) == 1 ? "it" : "them",
        " to docs/docs_config.jl: as TUTORIALS, HOW_TO_GUIDES, EXPLANATION, ",
        "REFERENCE or BENCHMARK_PAGES where they fit, otherwise as ",
        "PACKAGE_SECTIONS, e.g.: PACKAGE_SECTIONS = [", snippet, "]."
    )
end

# The managed `docs/pages.jl` text for `target_dir`, as `_apply_pages` would
# write it, without writing anything: the bundled template with the nav tree
# from `_docs_nav`, built from `docs/docs_config.jl` read fresh from disk.
# Shared by `_apply_pages` and `test_docs_pages_in_sync`.
function _render_pages(target_dir::AbstractString; benchmarks::Bool, ad::Bool)
    cfg = _read_docs_config(target_dir)
    nav = _docs_nav(target_dir, cfg; benchmarks = benchmarks, ad = ad)
    from = joinpath(_templates_dir(), "docs", "pages.jl")
    isfile(from) || error("missing bundled template docs/pages.jl at $from")
    return _render(from, true, (DOCS_NAV = _render_nav_value(nav, ""),))
end

@doc raw"""
    _apply_pages(target_dir, inputs)

Apply the managed `docs/pages.jl` to `target_dir`.

`docs/pages.jl` is MANAGED, but "managed" means something narrower here than
for any other template: `update`/`scaffold` only regenerate it when the
committed file already carries `_MANAGED_PAGES_MARKER` in its header, or no
file exists yet. A committed file without the marker is preserved untouched
no matter what `force` says -- see the section header above for why. The
regenerated tree is [`_docs_nav`](@ref), built from the `AD`/`BENCHMARKS`
flags in `inputs`, the package's `[extensions]`, and the `docs_config.jl`
constants read fresh from disk here, so a package's docs_config.jl edits and
a `force` reset of it (which happens before this runs) are both reflected.

Returns `(action, warning)`: `action` is `:created` (no prior file),
`:refreshed` (marker present, content changed), `:unchanged` (marker
present, content already current) or `:preserved` (no marker); `warning` is
the migration message from `_pages_groups_at_risk`, or `nothing`.
"""
function _apply_pages(target_dir::AbstractString, inputs::NamedTuple)
    rendered = _render_pages(
        target_dir;
        benchmarks = get(inputs, :BENCHMARKS, "false") == "true",
        ad = get(inputs, :AD, "false") == "true"
    )
    to = _dest_path(target_dir, "docs/pages.jl")
    if !isfile(to)
        mkpath(dirname(to))
        write(to, rendered)
        return (:created, nothing)
    end
    existing = read(to, String)
    if occursin(_MANAGED_PAGES_MARKER, existing)
        existing == rendered && return (:unchanged, nothing)
        _make_writable(to)
        write(to, rendered)
        return (:refreshed, nothing)
    end
    return (:preserved, _pages_groups_at_risk(existing, rendered))
end

# The conventional custom-subdomain docs host for a package, e.g.
# `MyPkg` -> `mypkg.epiaware.org`. Only used on the opt-in subdomain path
# (`docs_subdomain = true`); the default project-pages path needs no host.
_docs_host(pkg::AbstractString) = lowercase(pkg) * ".epiaware.org"

# The GitHub Pages domain EpiAware serves project pages from. A repo without a
# custom domain is reachable at `<this>/<Repo>.jl/`.
const DOCS_PAGES_APEX = "epiaware.org"

# The apex serving the project pages of a repo: `epiaware.org` for EpiAware
# packages, GitHub's default `<owner>.github.io` for any other owner.
function _docs_pages_apex(owner::AbstractString)
    return lowercase(owner) == lowercase(DEFAULT_ORG) ? DOCS_PAGES_APEX :
        lowercase(owner) * ".github.io"
end

@doc raw"""
    _resolve_docs_subdomain(spec, pkg)

Resolve the `docs_subdomain` input to either `nothing` (project-pages,
the default) or a concrete host string.

`true` selects the conventional `<pkg>.epiaware.org`; a string is taken
verbatim; `nothing`/`false` opt out. The `Bool` and `Nothing` cases dispatch
to their own methods so the `String` conversion only runs on a genuine string
input, which keeps JET type-stable.
"""
_resolve_docs_subdomain(::Nothing, pkg) = nothing
function _resolve_docs_subdomain(spec::Bool, pkg)
    spec || return nothing
    return pkg === nothing ? nothing : _docs_host(pkg)
end
function _resolve_docs_subdomain(spec, pkg)
    s = String(spec)
    return isempty(s) ? nothing : s
end

# The `deploy_url` Julia literal for `docs/make.jl`: a bare `nothing` on the
# project-pages path, else the quoted host with an `https://` scheme. The
# scheme is required — DocumenterVitepress only strips the host to build a
# root base when `deploy_url` starts with `https?://`, and a scheme-less host
# is baked into the base as a path, 404ing every asset. Returned as source
# text so the template substitutes a real literal.
_docs_deploy_url(sub::Nothing) = "nothing"
function _docs_deploy_url(sub::AbstractString)
    host = replace(String(sub), r"^https?://" => "")
    return repr("https://" * host)
end

# The bare host(+path) the docs badges link to. Project-pages packages live at
# `epiaware.org/<Repo>.jl`; a subdomain package at its own host. `nothing` when
# the repo slug is unknown (badges are then skipped upstream).
_docs_url(repo::Nothing, sub) = sub === nothing ? nothing : String(sub)
function _docs_url(repo::AbstractString, sub)
    sub === nothing || return String(sub)
    owner, name = split(repo, '/'; limit = 2)
    return _docs_pages_apex(owner) * "/" * name
end

# The optional `with: timeout_minutes:` override on the managed `document.yaml`
# caller. Empty by default, so the reusable applies its own 45 min. A
# package can equally hand-add the block, which `_preserve_caller_with_inputs`
# keeps across `update()`.
# Whether the documentation caller passes `split_deploy: true`. A new package
# gets it. An existing caller gets it only when pinned at the kit's seed ref,
# because an older pinned reusable does not declare the input and would
# reject it. Once committed, the caller-input pass keeps it on later syncs.
function _docs_split_deploy(target_dir::AbstractString)
    f = joinpath(target_dir, ".github", "workflows", "document.yaml")
    isfile(f) || return true
    m = match(_REUSABLE_USES, read(f, String))
    m === nothing && return true
    return String(something(m.captures[3])) == _seed_ref("documentation.yml")
end

function _docs_timeout_with(
        docs_timeout::Union{Nothing, Integer}; split_deploy::Bool = false
    )
    # Build and deploy run as separate jobs, so a cancelled pull request
    # build never interrupts a gh-pages push.
    split = split_deploy ? "      split_deploy: true\n" : ""
    head = "    with:\n" * split
    docs_timeout === nothing && return isempty(split) ? "" : head
    docs_timeout > 0 || error(
        "docs_timeout must be a positive integer (minutes), got " *
            repr(docs_timeout)
    )
    return string(head, "      timeout_minutes: ", docs_timeout, "\n")
end

# The backend => shard-count map committed in `ad.yaml`'s `shards:` input, or
# `nothing`. Read back so a bare `update` keeps a package's sharding.
function _detect_ad_shards(target_dir::AbstractString)
    f = joinpath(target_dir, ".github", "workflows", "ad.yaml")
    isfile(f) || return nothing
    shards = Dict{String, Int}()
    for line in eachline(f)
        occursin(r"^\s*shards:", line) || continue
        for m in eachmatch(r"\"([^\"]+)\"\s*:\s*(\d+)", line)
            shards[String(something(m.captures[1]))] = parse(
                Int,
                something(m.captures[2])
            )
        end
    end
    return isempty(shards) ? nothing : shards
end

# The backend tag => shard count map to render, with counts of 1 dropped.
# An explicit `ad_shards` naming a backend that is not enabled errors. Shards
# recovered from `ad.yaml` (`explicit = false`) silently drop keys for
# backends that `ad_backends` has since turned off.
function _ad_resolve_shards(shards, bs; explicit::Bool)
    out = Dict{String, Int}()
    shards === nothing && return out
    tags = Set(b.tag for b in bs)
    for (k, n) in shards
        key = string(k)
        if !(key in tags)
            explicit || continue
            throw(
                ArgumentError(
                    "`ad_shards` names \"$key\", which is not an enabled " *
                        "backend; enabled: " * join(sort!(collect(tags)), ", ")
                )
            )
        end
        n isa Integer && n >= 1 || throw(
            ArgumentError(
                "`ad_shards` count for \"$key\" must be an integer " *
                    ">= 1"
            )
        )
        n > 1 && (out[key] = Int(n))
    end
    return out
end

# The optional `shards:` input on the managed `ad.yaml` caller: a JSON object
# mapping backend tag to the number of shards its job is split into (the
# reusable sets `AD_SHARD=k/n` on each). Empty when there is nothing to shard.
function _ad_shards_line(resolved::AbstractDict)
    isempty(resolved) && return ""
    entries = [
        string(
            "\"", k, "\":",
            resolved[k]
        ) for k in sort!(collect(keys(resolved)))
    ]
    return string("      shards: '{", join(entries, ","), "}'\n")
end

# The optional `timeout_minutes:` input on the managed `ad.yaml` caller. Empty
# by default, so the reusable applies its own cap. Unlike `document.yaml` the
# AD caller always renders a `with:` block for `backends`, so this is the key
# line alone rather than the block. A package can equally hand-add the key,
# which `_preserve_caller_with_inputs` keeps across `update()`.
function _ad_timeout_line(ad_timeout::Union{Nothing, Integer})
    ad_timeout === nothing && return ""
    ad_timeout > 0 || error(
        "ad_timeout must be a positive integer (minutes), got " *
            repr(ad_timeout)
    )
    return string("      timeout_minutes: ", ad_timeout, "\n")
end

# A license-badge cell for an SPDX identifier (label, shields colour, and the
# opensource.org URL). Falls back to a plain SPDX label for an id without a
# dedicated entry, so the badge always matches the package's actual licence.
function _license_badge(spdx::AbstractString)
    label = replace(spdx, "-" => "--")  # shields escapes a literal dash as `--`
    url, colour = if spdx == "MIT"
        "https://opensource.org/licenses/MIT", "yellow"
    elseif spdx == "Apache-2.0"
        "https://opensource.org/licenses/Apache-2.0", "blue"
    else
        "https://spdx.org/licenses/$spdx.html", "green"
    end
    return "[![License: $spdx](https://img.shields.io/badge/License-" *
        "$label-$colour.svg)]($url)"
end

# The two juliapkgstats download badges (total + monthly). They render once the
# package is in the General registry and are harmless before then.
function _downloads_badges(pkg::AbstractString)
    base = "https://img.shields.io/badge/dynamic/json?url=" *
        "http%3A%2F%2Fjuliapkgstats.com%2Fapi%2Fv1%2F"
    page = "https://juliapkgstats.com/pkg/" * pkg
    total = "[![Downloads](" * base * "total_downloads%2F" * pkg *
        "&query=total_requests&label=Downloads)](" * page * ")"
    monthly = "[![Downloads](" * base * "monthly_downloads%2F" * pkg *
        "&query=total_requests&suffix=%2Fmonth&label=Downloads)](" *
        page * ")"
    return total * " " * monthly
end

@doc raw"""
    _render_badges(repo, pkg; ad, license = DEFAULT_LICENSE,
        docs_url = nothing, doi = nothing, zenodo_badge = nothing)

Render the standard badge block (without the markers) from resolved
inputs.

`repo` is the `owner/name.jl` slug; `pkg` the package name; `ad` adds the
per-backend AD CI + coverage badge table; `license` is the SPDX id whose badge
is shown. `doi`/`zenodo_badge` add a Zenodo DOI badge when both are given. The
layout is a five-column header table (Documentation, Build Status, Code
Quality, License & DOI, Downloads) plus the per-backend AD table. Every URL is
built from `repo`/`pkg`, so no owner/repo is hardcoded.
"""
function _render_badges(
        repo::AbstractString, pkg::AbstractString; ad::Bool,
        license::AbstractString = DEFAULT_LICENSE,
        docs_url::Union{Nothing, AbstractString} = nothing,
        doi::Union{Nothing, AbstractString} = nothing,
        zenodo_badge::Union{Nothing, AbstractString} = nothing,
        ad_backends = _ad_default_backends()
    )
    gh = "https://github.com/" * repo
    cov = "https://codecov.io/gh/" * repo
    # Default to the project-pages URL (`epiaware.org/<Repo>.jl`); a subdomain
    # package passes its host explicitly.
    host = docs_url === nothing ? _docs_url(repo, nothing) : docs_url
    docs = "[![Stable](https://img.shields.io/badge/docs-stable-blue.svg)]" *
        "(https://" * host * "/stable/) " *
        "[![Dev](https://img.shields.io/badge/docs-dev-blue.svg)]" *
        "(https://" * host * "/dev/)"
    ci = "[![Test](" * gh * "/actions/workflows/test.yaml/badge.svg" *
        "?branch=main)](" * gh * "/actions/workflows/test.yaml) " *
        "[![codecov](" * cov * "/graph/badge.svg)](" * cov * ")"
    # One aggregate `ad.yaml`, so one AD status badge; the per-backend detail
    # lives in the coverage-flag table below.
    if ad
        ci *= " [![AD](" * gh * "/actions/workflows/ad.yaml/badge.svg" *
            "?branch=main)](" * gh * "/actions/workflows/ad.yaml)"
    end
    quality = "[![code style: runic](https://img.shields.io/badge/" *
        "code_style-%E1%9A%B1%E1%9A%A2%E1%9A%BE%E1%9B%81%E1%9A%B2-black)]" *
        "(https://github.com/fredrikekre/Runic.jl) " *
        "[![Aqua QA](https://raw.githubusercontent.com/JuliaTesting/" *
        "Aqua.jl/master/badge.svg)](https://github.com/JuliaTesting/" *
        "Aqua.jl) " *
        "[![JET](https://img.shields.io/badge/" *
        "%E2%9C%88%EF%B8%8F%20tested%20with%20-%20JET.jl%20-%20red)]" *
        "(https://github.com/aviatesk/JET.jl)"
    license_doi = _license_badge(license)
    if doi !== nothing && zenodo_badge !== nothing
        license_doi *= " [![DOI](https://zenodo.org/badge/" * zenodo_badge *
            ".svg)](https://doi.org/" * doi * ")"
    end
    downloads = _downloads_badges(pkg)
    lines = String[
        "| **Documentation** | **Build Status** | **Code Quality** | " *
            "**License & DOI** | **Downloads** |",
        "|:-----------------:|:----------------:|:----------------:|" *
            ":-----------------:|:-------------:|",
        "| " * docs * " | " * ci * " | " * quality * " | " * license_doi *
            " | " * downloads * " |",
    ]
    if ad
        # Coverage flags only: per-backend *status* URLs would 404, since only
        # the aggregate `ad.yaml` exists.
        header_line, sep, cov_line = _ad_cov_flag_table(repo, ad_backends)
        push!(lines, "")
        push!(lines, header_line)
        push!(lines, sep)
        push!(lines, cov_line)
    end
    return join(lines, "\n")
end

# A starter README body for a package that has none yet, in the standard
# EpiAware section order (Why / Getting started / Related packages / Where to
# learn more); `_apply_standard_sections` then appends Contributing / How to
# cite / Code of conduct. Only seeded when no README exists; thereafter the
# body is package-owned.
#
# Every italic `_..._` span is a placeholder `test_readme_placeholders` derives
# its patterns from, so an unfilled skeleton is reported rather than published.
# Add a placeholder in that form. Only a heading and a placeholder are seeded
# for Related packages, whose bullets are package-specific. The Why
# section seeds three bullets, the minimum `test_readme_bullets` accepts, so a
# fresh skeleton fails only the placeholder check until it is filled in.
function _seed_readme_body(
        repo::AbstractString, pkg::AbstractString,
        docs_url::Union{Nothing, AbstractString}
    )
    host = docs_url === nothing ? _docs_url(repo, nothing) : docs_url
    stable = host === nothing ? nothing : "https://" * host * "/stable/"
    docs_link = stable === nothing ? "the documentation" :
        "[documentation](" * stable * ")"
    return string(
        "_One-line description of $pkg._\n\n",
        "## Why $pkg?\n\n",
        "- _List the package's key features here._\n",
        "- _Say which problem $pkg removes for its users._\n",
        "- _Say what a user gains over writing it by hand._\n\n",
        "## Getting started\n\n",
        "See $docs_link for a full walkthrough.\n\n",
        "```julia\nusing $pkg\n```\n\n",
        "## Related packages\n\n",
        "- _One bullet per sibling package with a real relationship to " *
            "$pkg, one sentence each, linked to that package's docs._\n\n",
        "## Where to learn more\n\n",
        "- [GitHub Discussions](https://github.com/$repo/discussions)\n",
        "- [GitHub Repository](https://github.com/$repo)\n"
    )
end

# Inject or refresh the managed badge block in a README. With the markers
# present the content between them is replaced; otherwise the block is
# inserted after the first `# ` H1 title, or at the top when there is none.
# Content outside the markers is never touched. Returns `(action, changed)`.
function _apply_badges(
        readme::AbstractString, repo, pkg; ad::Bool,
        license::AbstractString = DEFAULT_LICENSE,
        docs_url::Union{Nothing, AbstractString} = nothing,
        doi::Union{Nothing, AbstractString} = nothing,
        zenodo_badge::Union{Nothing, AbstractString} = nothing,
        ad_backends = _ad_default_backends()
    )
    badges = _render_badges(
        repo, pkg; ad = ad, license = license,
        docs_url = docs_url, doi = doi, zenodo_badge = zenodo_badge,
        ad_backends = ad_backends
    )
    block = BADGES_START * "\n" * badges * "\n" * BADGES_END
    if !isfile(readme)
        body = _seed_readme_body(repo, pkg, docs_url)
        write(readme, "# " * pkg * "\n\n" * block * "\n\n" * body)
        return (:created, true)
    end
    text = read(readme, String)
    si = findfirst(BADGES_START, text)
    ei = findfirst(BADGES_END, text)
    if si !== nothing && ei !== nothing && first(ei) > last(si)
        # Refresh: replace everything between (and including) the markers.
        new = text[1:(first(si) - 1)] * block * text[(last(ei) + 1):end]
        new == text && return (:refreshed, false)
        write(readme, new)
        return (:refreshed, true)
    end
    # Inject after the first H1 title, else at the very top.
    m = match(r"^(#[^\n]*\n)"m, text)
    if m !== nothing && m.offset == 1
        new = text[1:(m.offset + lastindex(m.match) - 1)] *
            "\n" * block * "\n" * text[(m.offset + lastindex(m.match)):end]
    else
        new = block * "\n\n" * text
    end
    write(readme, new)
    return (:injected, true)
end

# --- managed README logo title ----------------------------------------------
#
# Once a package has a `docs/src/assets/logo.svg`, the README's `# ` title gets
# an inline `<img>` tag pointing at it. Managed like the badge block, but it
# only ever adds the tag: a title that already references `assets/logo.svg` in
# any form is left as-is.

const _LOGO_REL = "docs/src/assets/logo.svg"

# The standard inline logo tag for a README title.
function _logo_img_tag(pkg::AbstractString)
    return string(
        "<img src=\"", _LOGO_REL, "\" width=\"150\" alt=\"", pkg,
        " logo\" align=\"right\">"
    )
end

# Add the logo `<img>` tag to the README's `# ` title when `docs/src/assets/
# logo.svg` exists and the title does not already reference it. Returns
# `:injected`, `:preserved`, or `:skipped` (no logo file, or no README title to
# amend).
function _apply_logo_title(target_dir::AbstractString, pkg::AbstractString)
    isfile(_dest_path(target_dir, _LOGO_REL)) || return :skipped
    readme = joinpath(target_dir, "README.md")
    isfile(readme) || return :skipped
    text = read(readme, String)
    m = match(r"^#[^\n]*"m, text)
    m === nothing && return :skipped
    title = m.match
    occursin("assets/logo.svg", title) && return :preserved
    write(
        readme, replace(
            text, title => title * " " * _logo_img_tag(pkg);
            count = 1
        )
    )
    return :injected
end

# --- managed README standard sections ---------------------------------------
#
# The README body is package-owned, but three sections are managed so their
# wording stays consistent and updates centrally: Contributing, How to cite,
# and Code of conduct. They live between the markers below and are re-rendered
# on every sync, like the badge block. The citation content stays package-owned
# in `CITATION.cff`; the managed section only points at it.

# --- opt-in EpiAware org branding ------------------------------------
#
# An EpiAware package can advertise that it is part of the org's ecosystem: a
# line in the managed README standard sections, and a logo + org links in the
# docs footer. Opt-in and default off, because the kit is usable by anyone and
# a third-party adopter must never be handed EpiAware branding. The flag is
# package-owned (`const ORG_BRANDING` in `docs/docs_config.jl`); the content it
# turns on is managed, so wording and links update centrally.

# The org's canonical site (`epiaware.github.io` redirects to it).
const _ORG_SITE = "https://epiaware.org"
const _ORG_GITHUB = "https://github.com/EpiAware"

# The bundled org logo, distinct from the package's own
# `docs/src/assets/logo.svg`. Written only when branding is on and removed
# again when it is turned off, so an opted-out repo carries no EpiAware asset.
const _ORG_LOGO_SRC = "docs/epiaware-logo.svg"
# Segments, so the destination is built with the platform separator.
const _ORG_LOGO_SEGMENTS = ("docs", "src", "assets", "epiaware-logo.svg")
const _ORG_LOGO_REL = join(_ORG_LOGO_SEGMENTS, "/")

@doc raw"""
    _detect_org_branding(target_dir)

Whether the package opted in to EpiAware org branding, via
`const ORG_BRANDING = true` in the package-owned `docs/docs_config.jl`.

Read from the destination rather than passed as a kwarg, the same
detect-from-the-file idempotency as `_detect_benchmarks`, so an `update` (or
the scheduled sync, which passes no kwargs) preserves the package's choice.
Defaults to off for a package with no config, or one predating the key.
"""
function _detect_org_branding(target_dir::AbstractString)
    cfg = joinpath(target_dir, "docs", "docs_config.jl")
    isfile(cfg) || return false
    # Line-anchored: commenting the const out is the obvious way to opt out,
    # and an unanchored match would read that as still on.
    m = match(
        r"(?m)^\s*const\s+ORG_BRANDING\s*=\s*(true|false)\s*$",
        read(cfg, String)
    )
    m === nothing && return false
    return something(m.captures[1]) == "true"
end

# The README line, rendered into the managed standard-sections block when
# branding is on and omitted entirely when it is off.
function _org_branding_section(pkg::AbstractString)
    return string(
        "## Part of the EpiAware ecosystem\n\n",
        pkg, " is part of [EpiAware](", _ORG_SITE, "), a set of composable ",
        "tools for infectious disease modelling. See the [other packages](",
        _ORG_GITHUB, ") in the ecosystem.\n"
    )
end

# The docs footer message spliced into the managed `config.mts`. VitePress
# renders `themeConfig.footer.message` as HTML, so branding is a logo + org
# links prepended to the DocumenterVitepress credit.
#
# The logo goes through the site's own `base`, not a root-absolute path, which
# 404s on a versioned deploy served under `/Package.jl/vX.Y/`. Spliced into a
# backtick template literal in `config.mts` — which is what lets
# `${baseTemp.base}` interpolate — so the HTML uses `"` throughout and must
# contain no backtick of its own.
const _DOCS_CREDIT = string(
    "Made with <a href=\"https://luxdl.github.io/DocumenterVitepress.jl/dev/\" ",
    "target=\"_blank\"><strong>DocumenterVitepress.jl</strong></a><br>"
)

function _org_footer_message(org_branding::Bool)
    org_branding || return _DOCS_CREDIT
    return string(
        "<a href=\"", _ORG_SITE, "\" target=\"_blank\">",
        # `\$` so a literal `\${baseTemp.base}` reaches config.mts, where the
        # backtick template literal interpolates the site base.
        "<img src=\"\${baseTemp.base}epiaware-logo.svg\" alt=\"EpiAware\" ",
        "width=\"48\" height=\"48\" style=\"display:inline-block\"></a><br>",
        "Part of the <a href=\"", _ORG_SITE, "\" target=\"_blank\">",
        "<strong>EpiAware</strong></a> ecosystem &middot; ",
        "<a href=\"", _ORG_GITHUB, "\" target=\"_blank\">GitHub</a><br>",
        _DOCS_CREDIT
    )
end

@doc raw"""
    _apply_org_branding(target_dir, org_branding)

Write (or remove) the bundled EpiAware org logo asset, following the package's
`ORG_BRANDING` opt-in.

Not a `SCAFFOLD_TEMPLATES` entry, like the `LICENSE` variants: the table is
emitted wholesale, and a third-party adopter must not be handed an EpiAware
logo.

Returns `:created`, `:refreshed` (drifted, rewritten), `:unchanged`,
`:removed` (branding off, the kit's asset withdrawn), or `:skipped` (branding
off, nothing of ours there), so `update` is a fixed point in both states.

Turning branding off deletes the asset only when it is byte-identical to the
one the kit shipped. A file the package put at that path is not the kit's to
remove, so it is left alone with a warning.
"""
function _apply_org_branding(target_dir::AbstractString, org_branding::Bool)
    dest = joinpath(target_dir, _ORG_LOGO_SEGMENTS...)
    from = joinpath(_templates_dir(), _ORG_LOGO_SRC)
    isfile(from) || error("missing bundled org logo at $from")
    content = read(from, String)
    if !org_branding
        isfile(dest) || return :skipped
        if read(dest, String) != content
            @warn "$(_ORG_LOGO_REL) is not the logo this kit ships, so it is " *
                "the package's, not the kit's to delete — leaving it in " *
                "place though ORG_BRANDING is off. Remove it by hand if it " *
                "is a leftover."
            return :skipped
        end
        rm(dest; force = true)
        return :removed
    end
    exists = isfile(dest)
    exists && read(dest, String) == content && return :unchanged
    mkpath(dirname(dest))
    write(dest, content)
    return exists ? :refreshed : :created
end

const STANDARD_SECTIONS_START = "<!-- standard-sections:start -->"
const STANDARD_SECTIONS_END = "<!-- standard-sections:end -->"

# The managed-block header written just inside the start marker, so it is part
# of the refreshed region (like the `.gitignore` header) and never duplicated on
# the preserved side of the file.
const _STANDARD_SECTIONS_HEADER = string(
    "<!-- MANAGED by EpiAwarePackageTools.scaffold — do not edit between the\n",
    "     markers. These standard sections are re-rendered on every update;\n",
    "     edit the package-owned sections outside them, or CITATION.cff. -->"
)

# The Code of Conduct URL. Every managed package links to the shared `.github`
# repo, whichever org owns the package.
function _coc_url()
    return "https://github.com/" * WORKFLOWS_ORG *
        "/.github/blob/main/CODE_OF_CONDUCT.md"
end

# Render the managed standard sections (Contributing / How to cite / Code of
# conduct) without the markers, parameterised by package and repo. `doi` adds a
# version-DOI line to the citation pointer when known (the value persisted in
# the README DOI badge); otherwise the section points only at `CITATION.cff`.
function _render_standard_sections(
        pkg::AbstractString, repo::AbstractString;
        doi::Union{Nothing, AbstractString} = nothing,
        org_branding::Bool = false
    )
    doi_line = doi === nothing ? "" :
        string(
            "A version-specific DOI is available at ",
            "[https://doi.org/", doi, "](https://doi.org/", doi, ").\n"
        )
    # Absent entirely when the package did not opt in, so a third-party
    # adopter's README is untouched.
    branding = org_branding ? _org_branding_section(pkg) * "\n" : ""
    return string(
        branding,
        "## Contributing\n\n",
        "We welcome contributions and new contributors! Please open an issue ",
        "or pull request on [GitHub](https://github.com/", repo, "). This ",
        "package follows [ColPrac](https://github.com/SciML/ColPrac) and is ",
        "formatted with [Runic](https://github.com/fredrikekre/Runic.jl).\n\n",
        "## How to cite\n\n",
        "If you use ", pkg, " in your work, please cite it. Citation metadata ",
        "lives in [`CITATION.cff`](https://github.com/", repo,
        "/blob/main/CITATION.cff), which GitHub renders as a ",
        "\"Cite this repository\" button on the repository page.\n",
        doi_line,
        "\n",
        "## Code of conduct\n\n",
        "Please note that the ", pkg, " project is released with a ",
        "[Contributor Code of Conduct](", _coc_url(), "). By contributing, ",
        "you agree to abide by its terms.\n"
    )
end

# Whether `text` already carries one of the managed standard section headings
# (Contributing / Code of conduct / a citation section), used to leave a
# marker-less README that has bespoke prose alone rather than duplicating them.
function _has_managed_section_heading(text::AbstractString)
    return occursin(r"(?mi)^#{2,6}\s+contributing\b", text) ||
        occursin(r"(?mi)^#{2,6}\s+code of conduct\b", text) ||
        occursin(
        r"(?mi)^#{2,6}\s+(how to cite|citation|citing|supporting)\b", text
    )
end

@doc raw"""
    _apply_standard_sections(target_dir, inputs)

Inject or refresh the managed README standard-sections block.

Returns `(action, changed)` where action is `:refreshed` (markers present),
`:injected` (appended to a README carrying none of these sections yet),
`:migrated` (a marker-less README's own Contributing / Code of conduct /
citation sections replaced by the block), or `:skipped` (no README or missing
inputs). As in `_apply_badges`, only the marked region is rewritten.
"""
function _apply_standard_sections(
        target_dir::AbstractString, inputs::NamedTuple;
        org_branding::Bool = false
    )
    readme = joinpath(target_dir, "README.md")
    isfile(readme) || return (:skipped, false)
    pkg = inputs.PACKAGE
    org = inputs.ORG
    repo = inputs.REPO
    (pkg === nothing || org === nothing || repo === nothing) &&
        return (:skipped, false)
    body = _render_standard_sections(
        String(pkg), String(repo);
        doi = inputs.DOI, org_branding = org_branding
    )
    block = STANDARD_SECTIONS_START * "\n" * _STANDARD_SECTIONS_HEADER *
        "\n\n" * body * STANDARD_SECTIONS_END
    text = read(readme, String)
    si = findfirst(STANDARD_SECTIONS_START, text)
    ei = findlast(STANDARD_SECTIONS_END, text)
    if si !== nothing && ei !== nothing && first(ei) > last(si)
        new = text[1:(first(si) - 1)] * block * text[(last(ei) + 1):end]
        new == text && return (:refreshed, false)
        write(readme, new)
        return (:refreshed, true)
    end
    # No markers. A README with none of these sections gets the block appended;
    # one with its own Contributing / Code of conduct / citation sections has
    # them replaced by the block, at the place the first of them stood, so the
    # standard is applied rather than skipped. The replaced prose is in git.
    if _has_managed_section_heading(text)
        migrated = _replace_standard_sections(text, block)
        migrated == text && return (:skipped, false)
        write(readme, migrated)
        return (:migrated, true)
    end
    endswith(text, "\n") || (text *= "\n")
    write(readme, text * "\n" * block * "\n")
    return (:injected, true)
end

# The whole titles of the sections the managed block replaces. Whole titles
# only: a heading such as "Supporting functions" is not one of them.
const _STANDARD_SECTION_TITLES = (
    "contributing", "code of conduct", "how to cite", "citation", "citing",
    "supporting and citing", "citing and supporting", "cite",
    "citing this package", "how to cite this package", "supporting",
)

# Whether a line is the `##` heading of one of the standard sections.
function _standard_section_heading(line::AbstractString)
    m = match(r"^##\s+(.+?)\s*#*\s*$", line)
    m === nothing && return false
    heading = String(something(m.captures[1]))
    title = lowercase(strip(replace(heading, r"[*_`]" => "")))
    return title in _STANDARD_SECTION_TITLES
end

# `text` with each `##` Contributing / Code of conduct / citation section
# removed and `block` put where the first of them was; `text` itself when it has
# none. A section runs from its heading to the next heading of level one or
# two, a horizontal rule, or an HTML block, so a footer after it is kept. Fenced
# code (backticks or tildes) and HTML comments are never read as headings.
function _replace_standard_sections(text::AbstractString, block::AbstractString)
    lines = split(String(text), '\n')
    # Mark the lines that are headings and the lines that end a section.
    in_fence = false
    fence = ""
    in_comment = false
    plain = falses(length(lines))
    for (i, line) in enumerate(lines)
        t = strip(line)
        if in_comment
            occursin("-->", t) && (in_comment = false)
            continue
        end
        if in_fence
            startswith(t, fence) && (in_fence = false)
            continue
        end
        if startswith(t, "```") || startswith(t, "~~~")
            in_fence = true
            fence = t[1:3]
            continue
        end
        if startswith(t, "<!--")
            occursin("-->", t) || (in_comment = true)
            continue
        end
        plain[i] = true
    end
    boundary(i) = plain[i] && (
        occursin(r"^#{1,2}\s", lines[i]) ||
            occursin(r"^\s{0,3}(?:-{3,}|\*{3,}|_{3,})\s*$", lines[i]) ||
            occursin(r"^<(?:p|div|img|a|br|table|details)\b"i, strip(lines[i]))
    )
    kept = String[]
    inserted = false
    i = 1
    while i <= length(lines)
        if plain[i] && _standard_section_heading(lines[i])
            j = i + 1
            while j <= length(lines) && !boundary(j)
                j += 1
            end
            if !inserted
                append!(kept, split(block, '\n'))
                push!(kept, "")
                inserted = true
            end
            i = j
        else
            push!(kept, String(lines[i]))
            i += 1
        end
    end
    return join(kept, '\n')
end

# --- package-owned CITATION.cff ---------------------------------------------
#
# A Citation File Format (https://citation-file-format.github.io) seed so
# GitHub renders a "Cite this repository" widget and the managed "How to cite"
# section has a file to point at. Package-owned and write-once, so a package's
# real author list, DOI and version are preserved. Unlike `LICENSE`, both
# `scaffold` and `update` seed it when absent: the section pointing at
# it is re-rendered by `update` regardless, so an unseeded file would leave a
# pre-CITATION adopter with a dangling link.

# The CFF `authors:` list from the author display names, one `- name:` entity
# entry each — a valid starting point the package refines into person
# `family-names`/`given-names`.
function _cff_authors(authors::Union{Nothing, AbstractString})
    names = authors === nothing ? String[] :
        [
            String(strip(a))
            for a in split(authors, r",|\band\b") if !isempty(strip(a))
        ]
    isempty(names) && (names = ["Author One", "Author Two"])
    return join(("  - name: \"" * n * "\"" for n in names), "\n")
end

# Render a package-owned CITATION.cff seed. `doi` fills the `doi:` field when
# known; otherwise it is omitted entirely, which is valid CFF, rather than
# carrying a placeholder value.
function _render_citation_cff(
        pkg::AbstractString, repo::AbstractString,
        authors::Union{Nothing, AbstractString},
        doi::Union{Nothing, AbstractString}
    )
    doi_line = doi === nothing ? "" : "doi: \"" * doi * "\"\n"
    return string(
        "cff-version: 1.2.0\n",
        "message: \"If you use this software, please cite it using these ",
        "metadata.\"\n",
        "title: \"", pkg, ".jl\"\n",
        "type: software\n",
        "authors:\n", _cff_authors(authors), "\n",
        "repository-code: \"https://github.com/", repo, "\"\n",
        "url: \"https://github.com/", repo, "\"\n",
        doi_line
    )
end

# Seed a package-owned CITATION.cff, write-once (like `_apply_license`): returns
# `:preserved` when one already exists, `:skipped` when the inputs are unknown,
# `:created` when freshly written.
function _apply_citation_cff(target_dir::AbstractString, inputs::NamedTuple)
    dest = joinpath(target_dir, "CITATION.cff")
    isfile(dest) && return :preserved
    pkg = inputs.PACKAGE
    repo = inputs.REPO
    (pkg === nothing || repo === nothing) && return :skipped
    write(
        dest, _render_citation_cff(
            String(pkg), String(repo),
            inputs.AUTHORS, inputs.DOI
        )
    )
    return :created
end

# --- managed [workspace] stanza in the root Project.toml --------------------
#
# The root Project.toml is package-owned, but the `[workspace]` table that
# makes the `test` and `docs` sub-projects share the root manifest is part of
# the standard. Injected once when absent and left alone thereafter, so a
# package may extend `projects` without it being reverted.

const WORKSPACE_PROJECTS = ["test", "docs"]

# With `ad = true` the docs environment carries `ADFixtures`, and so every AD
# backend (Mooncake, Enzyme, ...). `julia-buildpkg` resolves the whole root
# workspace, so a docs-only backend that allows no pre-release Julia (Mooncake
# on 1.14) made `test (pre)` unresolvable in every AD package. The docs
# environment then resolves standalone, like the other isolated environments,
# and the test job never sees its AD dependencies.
_workspace_projects_for(ad::Bool) = ad ? ["test"] : WORKSPACE_PROJECTS

_workspace_stanza(projects) =
    "[workspace]\nprojects = [" *
    join(("\"" * p * "\"" for p in projects), ", ") * "]\n"

# Ensure the root Project.toml declares a `[workspace]` table. Returns
# `:injected` when one was appended, `:migrated` when a stanza holding the
# retired `["test", "docs"]` default was narrowed for an `ad = true` package,
# `:preserved` when already present, or `:skipped` when there is no
# Project.toml to amend. Only that exact retired default is rewritten, so a
# package that extended `projects` keeps its list.
function _apply_workspace(target_dir::AbstractString; ad::Bool = false)
    proj = joinpath(target_dir, "Project.toml")
    isfile(proj) || return :skipped
    text = read(proj, String)
    if occursin(r"(?m)^\[workspace\]", text)
        ad || return :preserved
        _workspace_projects(proj) == WORKSPACE_PROJECTS || return :preserved
        # Rewritten by pattern, so spacing the kit did not write still migrates.
        rx = r"(?m)^(projects\s*=\s*)\[[^\]]*\]"
        occursin(rx, text) || return :preserved
        write(proj, replace(text, rx => s"\1[\"test\"]"; count = 1))
        return :migrated
    end
    endswith(text, "\n") || (text *= "\n")
    write(proj, text * "\n" * _workspace_stanza(_workspace_projects_for(ad)))
    return :injected
end

# --- managed floors in the package-owned test environments ------------------
#
# `test/Project.toml` and the other environments below are seeded once, so a
# bound the kit later raises never reaches an adopter that already has the file.
# The floors below are ones the managed CI cannot run without, so they are
# re-applied on every sync, and only ever raised.
#
# TestItemRunner before 1.3 depends on `Test.push_testset`, which Julia 1.13
# removed, so the downgrade job (resolving the lowest admitted version) and
# any 1.13 leg fail to run a single item.
#
# The kit itself is floored at the series that wrote the file, so a managed
# environment never keeps a bound that resolves an older kit than the one
# syncing it. That bound is only usable once the series is registered.
_env_floors() = (
    "TestItemRunner" => v"1.3",
    KIT_NAME => VersionNumber(_kit_series()),
)

# The environments a sync raises floors in: the package-owned ones that carry
# the managed dependencies.
const _FLOOR_ENVS = (
    "test/Project.toml", "test/ad/Project.toml", "docs/Project.toml",
    "benchmark/Project.toml",
)

# The lowest version a `[compat]` bound admits, read the way
# `_julia_compat_below_floor` reads one: the lowest of its comma-separated
# ranges, `"1"` meaning 1.0. `nothing` for a bound this cannot read.
function _compat_lowest(bound::AbstractString)
    lowest = nothing
    for range in split(bound, ',')
        m = match(r"^\s*[\^~=]?\s*(\d+)(?:\.(\d+))?(?:\.(\d+))?\s*$", range)
        m === nothing && return nothing
        v = VersionNumber(
            parse(Int, something(m.captures[1])),
            _captured_int(m, 2),
            _captured_int(m, 3)
        )
        (lowest === nothing || v < lowest) && (lowest = v)
    end
    return lowest
end

# The finite-difference package the AD reference check loads from the
# `test/ad` environment (see `_fd_gradient`).
const _FD_PKG = (
    "FiniteDifferences", "26cc04aa-876d-5657-8c51-4c34ba976000", "0.12",
)

# Add `FiniteDifferences` to an existing `test/ad/Project.toml` that lacks it,
# so a package seeded before the reference check used it gets the dependency on
# its next sync. Returns the relative paths rewritten.
# `text` with `entry` added to the `[section]` table, ahead of the first key
# that sorts after it (the order Pkg keeps), or at the end of the table. A
# comment on the header line stays where it is.
function _add_sorted(
        text::AbstractString, section::AbstractString, entry::AbstractString
    )
    nl = occursin("\r\n", text) ? "\r\n" : "\n"
    lines = split(text, nl)
    header = Regex("^\\[" * section * "\\][ \\t]*(?:#.*)?\$")
    start = findfirst(l -> occursin(header, l), lines)
    start === nothing && return text
    stop = something(
        findnext(l -> startswith(l, "["), lines, start + 1), length(lines) + 1
    )
    name = first(split(entry, " ="))
    at = start
    for i in (start + 1):(stop - 1)
        key = match(r"^([A-Za-z0-9_.-]+)[ \t]*=", lines[i])
        key === nothing && continue
        _captured(key, 1) > name && return _insert_line(lines, i - 1, entry, nl)
        at = i
    end
    return _insert_line(lines, at, entry, nl)
end

# `lines` joined by `nl` with `entry` inserted after line `at`.
function _insert_line(lines, at::Int, entry::AbstractString, nl::AbstractString)
    return join(vcat(lines[1:at], [rstrip(entry)], lines[(at + 1):end]), nl)
end

function _ensure_ad_env_deps!(target_dir::AbstractString)
    rel = "test/ad/Project.toml"
    path = _dest_path(target_dir, rel)
    isfile(path) || return String[]
    text = read(path, String)
    parsed = try
        Pkg.TOML.parse(text)
    catch
        return String[]
    end
    haskey(parsed, "deps") || return String[]
    name, uuid, bound = _FD_PKG
    haskey(parsed["deps"], name) && return String[]
    write(path, _with_dep(text, parsed, name, uuid, bound))
    return [rel]
end

# `text` (parsed as `parsed`) with `name = "uuid"` added to `[deps]` and, when
# `bound` is given, `name = "bound"` to `[compat]`, each in sorted position. The
# `[compat]` table is created when there is none.
function _with_dep(
        text::AbstractString, parsed::AbstractDict, name::AbstractString,
        uuid::AbstractString, bound::Union{Nothing, AbstractString}
    )
    nl = occursin("\r\n", text) ? "\r\n" : "\n"  # the file's own line ending
    text = _add_sorted(text, "deps", string(name, " = \"", uuid, "\"", nl))
    bound === nothing && return text
    compat = string(name, " = \"", bound, "\"", nl)
    haskey(parsed, "compat") && return _add_sorted(text, "compat", compat)
    return string(rstrip(text), nl, nl, "[compat]", nl, compat)
end

# The weak dependencies that trigger a package extension, as `name => uuid`,
# with the `[compat]` bound the package gives each (or `nothing`).
function _extension_trigger_deps(target_dir::AbstractString)
    proj = joinpath(target_dir, "Project.toml")
    isfile(proj) || return Pair{String, Tuple{String, Any}}[]
    parsed = try
        Pkg.TOML.parsefile(proj)
    catch
        return Pair{String, Tuple{String, Any}}[]
    end
    weak = get(parsed, "weakdeps", Dict{String, Any}())
    compat = get(parsed, "compat", Dict{String, Any}())
    triggers = Set{String}()
    for t in values(get(parsed, "extensions", Dict{String, Any}()))
        union!(triggers, t isa AbstractVector ? string.(t) : [string(t)])
    end
    return [
        t => (String(weak[t]), get(compat, t, nothing))
            for t in sort!(collect(triggers)) if haskey(weak, t)
    ]
end

# Add each extension's trigger packages to `docs/Project.toml`, so the seeded
# extension pages can render the extension's docstrings: an extension only
# exists once its triggers are loaded, and the docs build loads whatever its
# environment has. The bound is the package's own. A package that does not want
# the triggers in its docs sets `EXTENSION_TRIGGERS_IN_DOCS = false` in
# `docs/docs_config.jl`. Returns the files changed.
function _ensure_docs_extension_deps!(target_dir::AbstractString)
    rel = "docs/Project.toml"
    path = _dest_path(target_dir, rel)
    isfile(path) || return String[]
    cfg = _read_docs_config(target_dir)
    _docs_cfg(cfg, :EXTENSION_TRIGGERS_IN_DOCS, true) === true ||
        return String[]
    text = read(path, String)
    parsed = try
        Pkg.TOML.parse(text)
    catch
        return String[]
    end
    haskey(parsed, "deps") || return String[]
    changed = false
    for (name, (uuid, bound)) in _extension_trigger_deps(target_dir)
        haskey(parsed["deps"], name) && continue
        bound = bound === nothing ? nothing : string(bound)
        text = _with_dep(text, parsed, name, uuid, bound)
        parsed = Pkg.TOML.parse(text)
        changed = true
    end
    changed || return String[]
    write(path, text)
    return [rel]
end

# Raise each known floor in the target's test environments, returning the
# relative paths rewritten. A bound it cannot read is left for the package.
function _raise_env_floors!(target_dir::AbstractString)
    changed = String[]
    for rel in _FLOOR_ENVS
        path = _dest_path(target_dir, rel)
        isfile(path) || continue
        text = read(path, String)
        for (name, floor) in _env_floors()
            rx = Regex("(?m)^(" * name * "[ \\t]*=[ \\t]*\")([^\"]*)(\")")
            # The `[deps]` line of the same name holds a UUID, which
            # `_compat_lowest` cannot read, so only `[compat]` is rewritten.
            text = replace(
                text, rx => function (m)
                    mm = match(rx, m)
                    bound = String(something(mm.captures[2]))
                    lowest = _compat_lowest(bound)
                    (lowest === nothing || lowest >= floor) && return String(m)
                    # Keep any range that starts at or above the floor, so a
                    # newer major the package admits is not dropped.
                    kept = [
                        strip(r) for r in split(bound, ',')
                            if something(_compat_lowest(r), v"0") >= floor
                    ]
                    raised = join(
                        vcat(string(floor.major, ".", floor.minor), kept), ", "
                    )
                    return string(mm.captures[1], raised, mm.captures[3])
                end
            )
        end
        text == read(path, String) && continue
        write(path, text)
        push!(changed, rel)
    end
    return changed
end

# The explicit Julia versions a package's `test.yaml` names that sit below the
# lowest Julia its `[compat] julia` admits. Such a leg cannot resolve, so it
# is stale rather than a choice: a package that moves its floor up (1.12 to
# 1.13, say) would otherwise keep testing and downgrading on the old one until
# someone edits the workflow by hand. The `julia_versions` matrix and the
# downgrade job's `julia_version` are raised to the declared floor and any
# `lts` leg is dropped once lts (1.10) is below it; every other entry, such as
# `"1"` or `"pre"`, is the package's own and stays.
function _raise_workflow_julia_versions!(target_dir::AbstractString)
    return _raise_workflow_file_versions!(
        target_dir, ".github/workflows/test.yaml"
    )
end

# Group `i` of a regex match that is known to have taken part in it.
_captured(m::RegexMatch, i::Integer) = String(something(m.captures[i]))

# The integer a capture group holds, `0` when the group did not take part.
function _captured_int(m::RegexMatch, i::Integer)
    return m.captures[i] === nothing ? 0 : parse(Int, something(m.captures[i]))
end

# A matrix line (`julia_versions: '["1.12", "1"]'`) and a single-version line
# (`julia_version: '1.12'`) of a workflow caller.
const _MATRIX_LINE = r"(?m)^[ \t]*julia_versions:[ \t]*'\[[^\]\n]*\]'"
const _VERSION_LINE = r"(?m)^[ \t]*julia_version:[ \t]*'\d+\.\d+'"

# The version a workflow entry names as `X.Y`, or `nothing` for any other entry
# (`"1"`, `"lts"`, `"pre"`, `"1.12.7"`).
function _minor_version(entry::AbstractString)
    m = match(r"^(\d+)\.(\d+)$", entry)
    m === nothing && return nothing
    return VersionNumber(
        parse(Int, _captured(m, 1)), parse(Int, _captured(m, 2))
    )
end

_minor_text(v::VersionNumber) = string(v.major, ".", v.minor)

# `entries` with each `X.Y` below `lowest` raised to it, `lts` dropped once it
# is out of range and repeats removed. Never empty.
function _raised_entries(entries, lowest::VersionNumber)
    raised = String[]
    for entry in entries
        entry == "lts" && lowest > v"1.10" && continue
        v = _minor_version(entry)
        text = v !== nothing && v < lowest ? _minor_text(lowest) : entry
        text in raised || push!(raised, text)
    end
    return isempty(raised) ? [_minor_text(lowest)] : raised
end

# A matrix line with its entries raised. A line the kit cannot rebuild from its
# quoted entries (an unquoted token) or that needs no change is left as written.
function _raise_matrix_line(line::AbstractString, lowest::VersionNumber)
    m = match(
        r"^([ \t]*julia_versions:[ \t]*')\[([^\]\n]*)\]'$", line
    )::RegexMatch
    body = _captured(m, 2)
    entries = [_captured(x, 1) for x in eachmatch(r"\"([^\"]*)\"", body)]
    length(split(body, ',')) == length(entries) || return String(line)
    raised = _raised_entries(entries, lowest)
    raised == entries && return String(line)
    quoted = join(("\"" * e * "\"" for e in raised), ", ")
    return string(_captured(m, 1), "[", quoted, "]'")
end

# A single-version line, raised to `lowest` when it sits below it.
function _raise_version_line(line::AbstractString, lowest::VersionNumber)
    m = match(r"^(.*')(\d+\.\d+)'$", line)::RegexMatch
    v = _minor_version(_captured(m, 2))
    v < lowest || return String(line)
    return string(_captured(m, 1), _minor_text(lowest), "'")
end

function _raise_workflow_file_versions!(
        target_dir::AbstractString, rel::AbstractString
    )
    path = _dest_path(target_dir, rel)
    lowest = _target_julia_compat_lowest(target_dir)
    (isfile(path) && lowest !== nothing) || return String[]
    old = read(path, String)
    new = replace(old, _MATRIX_LINE => line -> _raise_matrix_line(line, lowest))
    new = replace(
        new, _VERSION_LINE => line -> _raise_version_line(line, lowest)
    )
    new == old && return String[]
    write(path, new)
    return [rel]
end

# --- warnings for a package that pins unregistered dependencies ---------------

const _DOWNGRADE_SKIPPED_WARNING = string(
    "downgrade-compat is not written for a package that pins an ",
    "unregistered dependency by git `[sources]`: the ",
    "minimum-version resolve ignores `[sources]`, so it cannot ",
    "resolve a dependency only available at a pinned commit. ",
    "The job returns once the pins are replaced by registered ",
    "releases."
)

# A package's `[compat] julia` is package-owned, and the managed standard no
# longer needs 1.11 of its own accord, so this fires only for a package that
# declared `unregistered_sources`, where the pins it depends on really are
# ignored below the floor. Better said here than discovered as an LTS job
# quietly resolving a registry instead of the pin.
function _compat_floor_warnings(target_dir::AbstractString)
    proj_path = joinpath(target_dir, "Project.toml")
    isfile(proj_path) || return String[]
    m = match(r"(?m)^julia\s*=\s*\"([^\"]*)\"", read(proj_path, String))
    m === nothing && return String[]
    below = _julia_compat_below_floor(_captured(m, 1))
    below === nothing && return String[]
    return [
        string(
            "Project.toml claims julia = \"", _captured(m, 1),
            "\", which admits ", below,
            ", but this package declares unregistered_sources and ",
            "so needs ", _JULIA_FLOOR, ": `[sources]` is silently ",
            "ignored before 1.11, so those pins resolve from a ",
            "registry instead. Set julia = \"", _JULIA_COMPAT, "\"."
        ),
    ]
end

# A package may pick its own Julia matrix and the kit does not overwrite it, but
# under `unregistered_sources` a leg below the floor ignores the pins the
# package depends on. Scanned across every managed caller, not just `test.yaml`,
# so a future workflow naming its own version stays covered too.
function _workflow_leg_warnings(target_dir::AbstractString)
    wf_dir = joinpath(target_dir, ".github", "workflows")
    isdir(wf_dir) || return String[]
    warnings = String[]
    for f in sort(readdir(wf_dir))
        endswith(f, ".yaml") || endswith(f, ".yml") || continue
        legs = _julia_versions_below_floor(read(joinpath(wf_dir, f), String))
        isempty(legs) && continue
        push!(
            warnings,
            string(
                ".github/workflows/", f, " tests Julia ",
                join(legs, ", "), ", below the ", _JULIA_FLOOR,
                " this package's unregistered `[sources]` pins need: ",
                "`[sources]` is ignored there, so that leg resolves them ",
                "from a registry and tests something stale while ",
                "appearing to test this one. Drop it."
            )
        )
    end
    return warnings
end

function _unregistered_sources_warnings(
        target_dir::AbstractString, downgrade_compat::Bool
    )
    warnings = downgrade_compat ? [_DOWNGRADE_SKIPPED_WARNING] : String[]
    append!(warnings, _compat_floor_warnings(target_dir))
    append!(warnings, _workflow_leg_warnings(target_dir))
    return warnings
end

# --- managed .gitignore block (package additions preserved) -----------------
#
# `.gitignore` follows the managed-block pattern of the README badges, so a
# package's own ignore-rule additions survive a sync. Anything outside the
# markers is left untouched, including a legacy marker-less file, which is kept
# as a package-owned tail below the freshly-inserted block.

const GITIGNORE_START = "# managed:start"
const GITIGNORE_END = "# managed:end"

# The `.gitignore` lines for the pages the docs build renders from Literate
# sources: one per source registered in `docs/docs_config.jl`, each next to
# its source, so authored pages in the same folders stay tracked.
# Read from disk when the block is applied, after a scaffold has written the
# config. Empty when the config is absent or does not evaluate.
function _generated_page_ignores(target_dir::AbstractString)
    cfg = _read_docs_config(target_dir)
    subdir = _tutorials_subdir(target_dir)
    page(dir, src) = string(
        "docs/src/", dir, "/", splitext(String(src))[1], ".md\n"
    )
    sources = vcat(
        _docs_cfg_list(cfg, :LIGHT_TUTORIALS),
        _docs_cfg_list(cfg, :HEAVY_TUTORIALS)
    )
    tutorials = unique(page(subdir, src) for src in sources)
    benchmarks = unique(
        page("benchmarks", src)
            for src in _docs_cfg_list(cfg, :HEAVY_BENCHMARKS)
    )
    return (
        TUTORIAL_PAGES_IGNORE = join(sort!(tutorials)),
        BENCHMARK_PAGES_IGNORE = join(sort!(benchmarks)),
    )
end

# Render the managed `.gitignore` body (without markers) from the bundled
# template, with the generated docs pages read from `target_dir`.
function _render_gitignore(target_dir::AbstractString, inputs::NamedTuple)
    from = joinpath(_templates_dir(), ".gitignore")
    isfile(from) || error("missing bundled template .gitignore at $from")
    inputs = merge(inputs, _generated_page_ignores(target_dir))
    return _substitute(read(from, String), inputs, from)
end

@doc raw"""
    _apply_gitignore(target_dir, inputs)

Apply the managed `.gitignore` block to `target_dir`.

Returns `(action, changed)` where action is `:created`, `:injected`
(markers added to an existing file, e.g. on first run of a kit version
with this fix), or `:refreshed` (markers already present; only the
marked region is touched). Mirrors `_apply_badges`.
"""
function _apply_gitignore(target_dir::AbstractString, inputs::NamedTuple)
    path = joinpath(target_dir, ".gitignore")
    body = _render_gitignore(target_dir, inputs)
    # The header lives inside the marker pair so the whole block is replaced as
    # one unit on refresh. Before the start marker it would sit in the
    # preserved prefix and be duplicated on each `update`.
    block = GITIGNORE_START * "\n" *
        "# MANAGED by EpiAwarePackageTools.scaffold — do not edit by hand.\n" *
        "# Standard ignore rules live between the markers below and are\n" *
        "# replaced on every update. Add package-specific rules after the\n" *
        "# closing marker — they are preserved across updates.\n" *
        body * GITIGNORE_END
    if !isfile(path)
        write(path, block * "\n")
        return (:created, true)
    end
    text = read(path, String)
    # `findlast` for the closing marker, so the real terminator is found even
    # if the package-owned tail mentions the marker text.
    si = findfirst(GITIGNORE_START, text)
    ei = findlast(GITIGNORE_END, text)
    if si !== nothing && ei !== nothing && first(ei) > last(si)
        new = text[1:(first(si) - 1)] * block * text[(last(ei) + 1):end]
        new == text && return (:refreshed, false)
        write(path, new)
        return (:refreshed, true)
    end
    # No markers yet (a copy without markers, or hand-written): insert the block
    # at the top and keep what was there as the package-owned tail.
    new = block * "\n\n" * text
    write(path, new)
    return (:injected, true)
end

# --- managed .git-blame-ignore-revs header (per-repo SHAs preserved) --------
#
# A new managed file (the Runic migration): only the explanatory header is
# managed, since each repo's own one-shot reformat commit has its own SHA.
# Follows the same managed-block pattern as `.gitignore` so the header stays
# current while the SHA list below it — package-owned, appended by hand on
# the reformat commit — is never touched by `scaffold`/`update`.

const GIT_BLAME_IGNORE_START = "# managed:start"
const GIT_BLAME_IGNORE_END = "# managed:end"

# Render the managed `.git-blame-ignore-revs` header (without markers) from
# the bundled template.
function _render_git_blame_ignore()
    from = joinpath(_templates_dir(), ".git-blame-ignore-revs")
    isfile(from) || error(
        "missing bundled template .git-blame-ignore-revs at " *
            "$from"
    )
    return read(from, String)
end

@doc raw"""
    _apply_git_blame_ignore(target_dir)

Apply the managed `.git-blame-ignore-revs` header block to `target_dir`.

Returns `(action, changed)` where action is `:created`, `:injected` (markers
added to an existing file), or `:refreshed` (markers already present; only
the marked region is touched). Mirrors `_apply_gitignore`.
"""
function _apply_git_blame_ignore(target_dir::AbstractString)
    path = joinpath(target_dir, ".git-blame-ignore-revs")
    body = _render_git_blame_ignore()
    block = GIT_BLAME_IGNORE_START * "\n" *
        "# MANAGED by EpiAwarePackageTools.scaffold — do not edit between\n" *
        "# the markers. Add a reformat commit's SHA after the closing\n" *
        "# marker — it is preserved across updates.\n" *
        body * GIT_BLAME_IGNORE_END
    if !isfile(path)
        write(path, block * "\n")
        return (:created, true)
    end
    text = read(path, String)
    si = findfirst(GIT_BLAME_IGNORE_START, text)
    ei = findlast(GIT_BLAME_IGNORE_END, text)
    if si !== nothing && ei !== nothing && first(ei) > last(si)
        new = text[1:(first(si) - 1)] * block * text[(last(ei) + 1):end]
        new == text && return (:refreshed, false)
        write(path, new)
        return (:refreshed, true)
    end
    # No markers yet (hand-written, or a pre-managed file): insert the block
    # at the top and keep what was there as the package-owned tail.
    new = block * "\n\n" * text
    write(path, new)
    return (:injected, true)
end

# --- managed agent-file blocks (package additions preserved) ----------------
#
# `AGENTS.md` carries links to the docs an agent should read; `CLAUDE.md` just
# points at `AGENTS.md`. Neither restates a standard: a copy drifts from the
# page it was copied from. A package's own notes go after the closing marker
# and are preserved, exactly as with `.gitignore` and the README sections.

# Both files are auto-loaded into an agent's context in every adopting
# package, so every line spent on provenance competes with the links that are
# the point of the file. The whole note is therefore the word MANAGED inside
# the start marker: enough to stop someone editing the block by hand, and the
# rest (which template to edit, that notes below the end marker survive) is on
# the infrastructure docs page, where whoever needs it is already looking.
#
# The marker is matched on its prefix, so a package carrying either older form
# — the bare marker plus a five-line header comment, or the one-line marker
# with the longer note — is rewritten to this one on the next sync.
const AGENTS_START_PREFIX = "<!-- epiaware-standards:start"
const AGENTS_END = "<!-- epiaware-standards:end -->"
const AGENTS_START = AGENTS_START_PREFIX *
    " MANAGED by EpiAwarePackageTools.scaffold -->"

# Render a managed agent-file body (without markers) from the bundled template.
# `{{PACKAGE}}`/`{{DOCS_URL}}` are substituted so the block can point at this
# package's own docs alongside the org-wide ones.
function _render_agent_file(template, inputs)
    from = joinpath(_templates_dir(), template)
    isfile(from) || error("missing bundled template $template at $from")
    return _substitute(read(from, String), inputs, from)
end

@doc """
    _apply_agent_file(target_dir, template, inputs)

Apply a managed pointer block to `target_dir/\$template`.

`AGENTS.md` points at the human-facing docs; `CLAUDE.md` points at `AGENTS.md`.
Neither restates a standard, so there is one copy of each and it cannot drift.

Returns `(action, changed)` where action is `:created`, `:injected` (markers
added to a file the package already had, whose content is kept below the
block), or `:refreshed` (markers present; only the marked region is touched).
Mirrors `_apply_gitignore`.
"""
function _apply_agent_file(target_dir::AbstractString, template, inputs)
    path = joinpath(target_dir, template)
    block = AGENTS_START * "\n\n" *
        _render_agent_file(template, inputs) * AGENTS_END
    if !isfile(path)
        write(path, block * "\n")
        return (:created, true)
    end
    text = read(path, String)
    # Matched on the prefix, so both the current one-line marker and the older
    # bare `<!-- epiaware-standards:start -->` are found; everything from there
    # to the end marker is replaced, which retires the old header comment.
    si = findfirst(AGENTS_START_PREFIX, text)
    ei = findlast(AGENTS_END, text)
    if si !== nothing && ei !== nothing && first(ei) > last(si)
        new = text[1:(first(si) - 1)] * block * text[(last(ei) + 1):end]
        new == text && return (:refreshed, false)
        write(path, new)
        return (:refreshed, true)
    end
    # No markers: a hand-written file. Put the block on top and keep what was
    # there as the package-owned tail rather than dropping it.
    write(path, block * "\n\n" * text)
    return (:injected, true)
end

# Whether a template is emitted for the requested `ad` value: `:always` always,
# `:ad_only` when `ad = true`, `:noad_only` when `ad = false`.
function _ad_selected(t::Template, ad::Bool)
    t.ad === :always && return true
    t.ad === :ad_only && return ad
    t.ad === :noad_only && return !ad
    error("template $(t.src) has unknown ad mode $(t.ad)")
end

# Whether a template is emitted for the requested `benchmarks` value:
# `:always` always, `:bench_only` only when `benchmarks = true`.
function _bench_selected(t::Template, benchmarks::Bool)
    t.bench === :always && return true
    t.bench === :bench_only && return benchmarks
    error("template $(t.src) has unknown bench mode $(t.bench)")
end

# Whether a template is emitted for the requested `authorship_labels` value:
# `:always` always, `:authorship_only` only when it is on.
function _authorship_selected(t::Template, authorship_labels::Bool)
    t.authorship === :always && return true
    t.authorship === :authorship_only && return authorship_labels
    error("template $(t.src) has unknown authorship mode $(t.authorship)")
end

# The `template-sync.yaml` comment line that records the `authorship_labels`
# choice. The shared sync reusable has no input for it, so the choice rides in
# the managed caller as a comment `update` reads back.
const _AUTHORSHIP_LABELS_LINE =
    r"(?m)^#[ \t]*authorship_labels:[ \t]*(true|false)[ \t]*$"

@doc raw"""
    _detect_authorship_labels(target_dir)

Whether a repo keeps the authorship labelling (the issue forms, pull request
template and `authorship-labels.yaml` workflow), so a resync (`update` with no
`authorship_labels` kwarg) keeps the package's choice.

The choice is recorded as a `# authorship_labels: true|false` comment in the
managed `template-sync.yaml`. The feature is on by default, so a repo with no
such line (one scaffolded before the option existed, or never scaffolded)
reads as on. Only a recorded `false` turns it off. The workflow file is not
the marker: an adopter predating the feature has no workflow yet and should
still receive it.
"""
function _detect_authorship_labels(target_dir::AbstractString)
    f = joinpath(target_dir, ".github", "workflows", "template-sync.yaml")
    isfile(f) || return true
    m = match(_AUTHORSHIP_LABELS_LINE, read(f, String))
    m === nothing && return true
    return something(m.captures[1]) == "true"
end

# Whether `dir` holds a file or folder named `name`, ignoring case, as GitHub
# does when it looks for issue and pull request templates.
function _has_entry_ci(dir::AbstractString, name::AbstractString)
    isdir(dir) || return false
    return any(e -> lowercase(e) == lowercase(name), readdir(dir))
end

# Whether the repo had issue templates, and a pull request template, of its
# own before this run wrote anything. Read once up front, because the run's
# own first issue form would otherwise block the rest.
function _authorship_seed_state(target_dir::AbstractString)
    gh = joinpath(target_dir, ".github")
    issue = _has_entry_ci(gh, "ISSUE_TEMPLATE")
    pr = any(
        d -> _has_entry_ci(d, "pull_request_template.md") ||
            _has_entry_ci(d, "PULL_REQUEST_TEMPLATE"),
        (gh, target_dir, joinpath(target_dir, "docs"))
    )
    return (issue = issue, pr = pr)
end

@doc raw"""
    _authorship_seed_blocked(t, state)

Whether an absent authorship seed `t` is left unwritten because the repo
already had templates of that kind before the run (`state`, from
`_authorship_seed_state`).

The issue forms are seeded only into a repo with no `.github/ISSUE_TEMPLATE/`
folder, so a form the package deleted is not re-added on the next sync and a
repo with its own Markdown templates is not handed a second set. The pull
request template is seeded only when the repo has none in any location GitHub
reads. `force` overrides this, like every package-owned file.
"""
function _authorship_seed_blocked(t::Template, state)
    t.managed && return false
    t.authorship === :authorship_only || return false
    startswith(t.dest, ".github/ISSUE_TEMPLATE/") && return state.issue
    return state.pr
end

@doc raw"""
    _remove_authorship(target_dir, inputs)

Withdraw the authorship labelling when `authorship_labels` is off. Returns the
paths removed.

The managed workflow is deleted unless it carries the ownership marker
(see `_detect_managed_override`). A package-owned seed is
deleted only when it is byte-identical to what the kit would write now: a form
the package edited is its own, so it stays.
"""
function _remove_authorship(target_dir::AbstractString, inputs::NamedTuple)
    removed = String[]
    src_dir = _templates_dir()
    for t in SCAFFOLD_TEMPLATES
        t.authorship === :authorship_only || continue
        to = _dest_path(target_dir, t.dest)
        isfile(to) || continue
        rendered = _render(joinpath(src_dir, t.src), t.substitute, inputs)
        keep = t.managed ?
            _detect_managed_override(target_dir, t.dest, rendered) :
            read(to, String) != rendered
        keep && continue
        rm(to)
        push!(removed, to)
    end
    issue_dir = _dest_path(target_dir, ".github/ISSUE_TEMPLATE")
    isdir(issue_dir) && isempty(readdir(issue_dir)) && rm(issue_dir)
    return removed
end

# Where the pull request template's "contributing guide" link points: the
# docs Contributing page when the package has the Development docs section,
# else a CONTRIBUTING file in the repo, else the README's managed
# Contributing section.
function _contributing_url(
        target_dir::AbstractString, repo, docs_url
    )
    repo === nothing && return nothing
    cfg = _read_docs_config(target_dir)
    if docs_url !== nothing &&
            _docs_cfg(cfg, :DEVELOPMENT_EXTEND_PAGE, nothing) !== nothing
        return string("https://", docs_url, "/dev/developer/contributing")
    end
    for rel in (
            "CONTRIBUTING.md", ".github/CONTRIBUTING.md",
            "docs/CONTRIBUTING.md",
        )
        isfile(_dest_path(target_dir, rel)) &&
            return string("https://github.com/", repo, "/blob/main/", rel)
    end
    return string("https://github.com/", repo, "#contributing")
end

@doc raw"""
    _detect_benchmarks(target_dir)

Whether a repo already has benchmarks enabled, so a resync (`update` with no
`benchmarks` kwarg) preserves an adopter's opt-in instead of stripping their
benchmark CI/suite/page (a resync must not revert an opt-in).

The scheduled template-sync caller passes `benchmarks` to the shared reusable
as an input, but a repo scaffolded before the flag passes nothing, so the
state must also be recoverable from the destination. The managed benchmark CI
workflows are the marker. A never-scaffolded target has neither and so
defaults to opt-out.
"""
function _detect_benchmarks(target_dir::AbstractString)
    wf = joinpath(target_dir, ".github", "workflows")
    return isfile(joinpath(wf, "benchmark.yaml")) ||
        isfile(joinpath(wf, "benchmark-history.yaml"))
end

@doc raw"""
    _detect_downgrade_compat(target_dir)

Whether a repo keeps the opt-in `downgrade-compat` CI job, so a resync
(`update` with no `downgrade_compat` kwarg) does not reintroduce a job the
package deliberately removed.

A package pinned to a Julia floor, or one adopting an unregistered
`[sources]`-pinned dependency, can never resolve `julia-downgrade-compat`, so
it disables the job in its `test.yaml`; regenerating it on every sync would
reintroduce a permanently-red job. The committed `downgrade-compat` job is the
marker, whatever workflow it calls. A target with no `test.yaml` defaults to keeping the job.
"""
function _detect_downgrade_compat(target_dir::AbstractString)
    tf = joinpath(target_dir, ".github", "workflows", "test.yaml")
    isfile(tf) || return true
    return occursin(r"(?m)^  downgrade-compat:", read(tf, String))
end

# The managed AD-harness driver (`test/ad/setup.jl`) and the opt-out marker a
# package writes into its own copy to keep a package-owned driver.
const _AD_SETUP_DEST = "test/ad/setup.jl"
const _AD_SETUP_OWNED_MARKER = "EPIAWARE_AD_SETUP_OWNED"

@doc """
    _detect_ad_setup_owned(target_dir)

Whether a package has opted its AD-harness driver (`test/ad/setup.jl`) out
of kit management by marking it package-owned.

`test/ad/setup.jl` is force-managed: `update()` overwrites it with the generic
driver, which assumes the package's `ADFixtures` registry satisfies the current
`ADRegistry` contract (its `scenarios` accepts a `category` keyword). A package
whose `ADFixtures` predates that contract would `MethodError` on `category=`,
so it must keep its own driver while it migrates. A comment containing
`$(_AD_SETUP_OWNED_MARKER)` in the committed file tells `update()` to preserve
it. An unmarked file is managed as before.
"""
function _detect_ad_setup_owned(target_dir::AbstractString)
    f = _dest_path(target_dir, _AD_SETUP_DEST)
    isfile(f) || return false
    return occursin(_AD_SETUP_OWNED_MARKER, read(f, String))
end

# The generic ownership marker any managed file may carry to opt out of kit
# management, generalising `test/ad/setup.jl`'s file-specific marker.
const _MANAGED_OVERRIDE_MARKER = "EPIAWARE_MANAGED_OVERRIDE"

@doc """
    _detect_managed_override(target_dir, dest, rendered)

Whether the template-emitted managed file at `dest` has been marked
package-owned, so `update()` preserves it rather than resyncing it.

Managed files always resync, which is what keeps an adopter on the current
standard. A package that must keep its own version of one says so in the file,
by putting `$(_MANAGED_OVERRIDE_MARKER)` in a comment. The match is a plain
case-sensitive `occursin`, so a mis-cased marker does nothing.

This governs whole template-emitted files only. The marker-delimited regions
the kit injects into otherwise package-owned files (the `.gitignore` block, the
README badge and standard-sections blocks, `[workspace]`) are refreshed by
their own appliers, which never consult this.

`rendered` is the freshly rendered template for `dest`, required rather than
defaulted: a managed template that itself contained the marker literal would
otherwise hand every adopter a self-preserving copy and the kit would stop
managing its own file everywhere. So a render carrying the marker keeps the
file managed, and the test suite asserts no bundled template renders it.

`test/ad/setup.jl` also still honours its original marker
`$(_AD_SETUP_OWNED_MARKER)`; either opts that file out.

`scaffold`/`scaffold_generate` (`force = true`) ignore the marker, so a new
package always starts managed. The marker opts a file out of resyncing, not of
retirement: a `RETIRED_PATHS` entry is still deleted.
"""
function _detect_managed_override(
        target_dir::AbstractString,
        dest::AbstractString, rendered::AbstractString
    )
    f = _dest_path(target_dir, dest)
    isfile(f) || return false
    occursin(_MANAGED_OVERRIDE_MARKER, rendered) && return false
    occursin(_MANAGED_OVERRIDE_MARKER, read(f, String)) && return true
    return dest == _AD_SETUP_DEST && _detect_ad_setup_owned(target_dir)
end

# The optional `timeout_minutes:` input of the `downgrade-compat` caller job.
# Empty unless set, so the reusable's own default applies.
function _downgrade_timeout_line(timeout::Union{Nothing, Integer})
    timeout === nothing && return ""
    timeout > 0 || error(
        "downgrade_timeout must be a positive integer (minutes), got " *
            repr(timeout)
    )
    return string("\n      timeout_minutes: ", timeout)
end

# The optional `timeout_minutes:` input on the `test.yaml` `test` caller.
# Empty unless set.
function _test_timeout_line(timeout::Union{Nothing, Integer})
    timeout === nothing && return ""
    timeout > 0 || error(
        "test_timeout must be a positive integer (minutes), got " *
            repr(timeout)
    )
    return string("      timeout_minutes: ", timeout, "\n")
end

# The optional `os:` / `os_pull_request:` inputs on the `test.yaml` `test`
# caller, each a JSON list of runner labels in the reusable. Empty unless set,
# so the reusable's own default applies. A single string is one system.
function _test_os_line(
        key::AbstractString,
        os::Union{Nothing, AbstractString, AbstractVector{<:AbstractString}}
    )
    os === nothing && return ""
    list = os isa AbstractString ? [os] : collect(os)
    stripped = String[strip(v) for v in list]
    ok = !isempty(stripped) && all(!isempty, stripped) &&
        all(v -> occursin(r"^[\w.-]+$", v), stripped) &&
        allunique(stripped)
    ok || error(
        "test_" * key * " must be a non-empty list of distinct runner " *
            "labels such as [\"ubuntu-latest\"], got " * repr(os)
    )
    json = join((string("\"", v, "\"") for v in stripped), ",")
    return string("      ", key, ": '[", json, "]'\n")
end

# The optional `julia_threads:` input on the `test.yaml` / `ad.yaml` callers,
# a string in the reusables. Empty unless set.
function _julia_threads_line(threads::Union{Nothing, Integer, AbstractString})
    threads === nothing && return ""
    str = string(threads)
    occursin(r"^(auto|[1-9][0-9]*(,[0-9]+)?)$", str) || error(
        "julia_threads must be a positive integer or `auto`, got " * repr(str)
    )
    return string("      julia_threads: '", str, "'\n")
end

# The optional `julia_versions:` input on the managed `ad.yaml` caller, a JSON
# list of version strings in the reusable. Empty unless set, so the reusable's
# own default applies. A single string is one version.
function _ad_julia_versions_line(
        versions::Union{
            Nothing, AbstractString, AbstractVector{<:AbstractString},
        }
    )
    versions === nothing && return ""
    list = versions isa AbstractString ? [versions] : collect(versions)
    stripped = String[strip(v) for v in list]
    ok = !isempty(stripped) && all(!isempty, stripped) &&
        all(v -> occursin(r"^[\w.+-]+$", v), stripped) &&
        allunique(stripped)
    ok || error(
        "ad_julia_versions must be a non-empty list of distinct Julia " *
            "version strings such as [\"1\", \"lts\"], got " * repr(versions)
    )
    json = join((string("\"", v, "\"") for v in stripped), ",")
    return string("      julia_versions: '[", json, "]'\n")
end

# The opt-in `downgrade-compat` caller job spliced into `test.yaml` after the
# `test` job's `secrets:` line, empty when a package opts out. Carries
# no trailing newline of its own — the template file keeps the single one the
# pre-commit end-of-file-fixer requires. Built with the seed ref, which
# `_preserve_reusable_refs` overwrites with the destination's
# Dependabot-bumped ref on every `update`.
function _downgrade_compat_job(keep::Bool, timeout_line::AbstractString = "")
    keep || return ""
    return string(
        "\n\n  downgrade-compat:\n",
        "    uses: ", WORKFLOWS_ORG,
        "/.github/.github/workflows/downgrade.yml@",
        _seed_ref("downgrade.yml"), "\n",
        "    with:\n",
        # The reusable defaults to '1.10'; see `_JULIA_DOWNGRADE_VERSION` for
        # why this job runs on the current release instead.
        "      julia_version: ", _JULIA_DOWNGRADE_VERSION, timeout_line, "\n",
        "    secrets: inherit  # pragma: allowlist secret"
    )
end

# A `template-sync.yaml` line that declares `unregistered_sources: 'true'`.
const _UNREGISTERED_TRUE =
    r"^\s*unregistered_sources:\s*['\"]?true['\"]?\s*$"m

# The environment `Project.toml`s a managed package carries, scanned for
# `[sources]` pins. A fixed list rather than a walk of the tree: a vendored or
# nested environment (a worktree checked out under the repo) is not this
# package's declared infrastructure and must not decide its Julia floor.
const _SOURCES_ENVS = (
    "Project.toml", "test/Project.toml", "test/jet/Project.toml",
    "test/ad/Project.toml", "test/ADFixtures/Project.toml",
    "docs/Project.toml", "benchmark/Project.toml",
)

# The environments whose git pins hold a package to the `[sources]` floor: the
# ones the test and downgrade jobs resolve. A pin in an isolated environment
# (`docs`, `benchmark`, `test/jet`, `test/ad`) does not affect those, so it does
# not flip `unregistered_sources` on a bare resync.
const _SOURCE_PIN_ENVS = ("Project.toml", "test/Project.toml")

# The names `path` pins in `[sources]` by git url, sorted. Delegates to the
# benchmark harness's `git_sources`, which the scratch-registry bootstrap
# already reads the same section with, so the two agree on what a git pin is.
#
# A `{path = ...}` pin is excluded there, and deliberately so here too: every
# managed environment path-pins the package under test, so counting those would
# put the whole fleet on the floor for nothing. A path pin also costs nothing
# when ignored — `Pkg.test` develops the package under test itself, and the
# sub-environments that rely on one (`test/jet`, `test/ad`, `docs`,
# `benchmark`) run only on the current release. A git pin is the one that
# silently resolves a registry instead.
function _git_source_names(path::AbstractString)
    isfile(path) || return String[]
    # An unparseable env (a half-edited file, an unsubstituted template) is not
    # evidence of a pin either way, and must not fail a whole sync.
    sources = try
        Benchmarks.git_sources(path)
    catch
        return String[]
    end
    return String[s.name for s in sources]
end

@doc raw"""
    _detect_unregistered_sources(target_dir)

Whether a repo pins an unregistered dependency by git `[sources]`, or committed
`unregistered_sources: 'true'` in `template-sync.yaml`, so a resync
(`update` with no `unregistered_sources` kwarg) preserves the Julia 1.11 floor
that pin genuinely needs. A committed `true` stays until `update` is called
with `unregistered_sources = false`.

`[sources]` is silently ignored before 1.11, so a package pinning an ecosystem
sibling that is not yet registered really cannot support 1.10: an LTS job would
resolve whatever a registry carries, or fail to resolve at all. That package
keeps the floor. Every other package does not, because the standard itself no
longer pins anything by git.

The kit's own name is skipped: a leftover git pin on `EpiAwarePackageTools` is
the thing `_kit_git_pin_gap` asks the package to remove, not a reason to
hold it at the floor.
"""
function _detect_unregistered_sources(target_dir::AbstractString)
    # A value the package committed in `template-sync.yaml` is kept, so a bare
    # resync does not flip a declared `true` back to `false`.
    sync = _dest_path(target_dir, ".github/workflows/template-sync.yaml")
    if isfile(sync) &&
            occursin(_UNREGISTERED_TRUE, read(sync, String))
        return true
    end
    for rel in _SOURCE_PIN_ENVS
        for name in _git_source_names(_dest_path(target_dir, rel))
            name == KIT_NAME || return true
        end
    end
    return false
end

# `text` with the kit's `[sources]` entry set to `entry`: the existing line
# replaced, or the entry added to the table, or a new table after the rest.
function _with_kit_source(text::AbstractString, entry::AbstractString)
    nl = occursin("\r\n", text) ? "\r\n" : "\n"
    lines = split(text, nl)
    start = findfirst(l -> startswith(l, "[sources]"), lines)
    start === nothing &&
        return string(rstrip(text), nl, nl, "[sources]", nl, entry, nl)
    stop = something(
        findnext(l -> startswith(l, "["), lines, start + 1), length(lines) + 1
    )
    at = findnext(l -> startswith(l, KIT_NAME * " ="), lines, start + 1)
    if at !== nothing && at < stop
        lines[at] = entry
        return join(lines, nl)
    end
    return _add_sorted(text, "sources", entry)
end

# Pin the kit by git `[sources]` in each managed environment that depends on it,
# while it is not in General (see `_kit_pin`). Returns the files changed.
function _ensure_kit_sources!(target_dir::AbstractString, pin)
    pin === nothing && return String[]
    # The kit's own environments reach it by path.
    root = joinpath(target_dir, "Project.toml")
    isfile(root) && get(Pkg.TOML.parsefile(root), "name", "") == KIT_NAME &&
        return String[]
    entry = string(
        KIT_NAME, " = {url = \"", pin.url, "\", rev = \"", pin.rev, "\"}"
    )
    changed = String[]
    for rel in _SOURCES_ENVS
        rel == "Project.toml" && continue
        path = _dest_path(target_dir, rel)
        isfile(path) || continue
        text = read(path, String)
        parsed = Pkg.TOML.tryparse(text)
        parsed isa AbstractDict || continue
        deps = get(parsed, "deps", Dict{String, Any}())
        haskey(deps, KIT_NAME) || continue
        new = _with_kit_source(text, entry)
        new == text && continue
        write(path, new)
        push!(changed, rel)
    end
    return changed
end

@doc raw"""
    _kit_git_pin_gap(target_dir)

The warning for a package still pinning EpiAwarePackageTools by git
`[sources]`, or `nothing` when none does.

The kit is registered in General, so a managed environment depends on the
released version through `[compat]`. Until a version is registered, the
managed environments pin it by git instead (see `_kit_pin`), and nothing is
reported. A leftover git pin resolves an unreleased
`main` instead, drags the environment onto the Julia 1.11 floor `[sources]`
needs, and blocks the package's own registration — a registrable repo cannot
reference an unreleased GitHub package from any TOML.

Run after the templates are applied, so the managed `test/jet/Project.toml` has
already been fixed by the sync and is not reported. What remains is
package-owned (`test/Project.toml`, `test/ad`, `docs`, `benchmark`) or carries
an ownership marker, which `update` will not rewrite — hence a warning rather
than a silent fix.
"""
function _kit_git_pin_gap(target_dir::AbstractString)
    _kit_pin() === nothing || return nothing
    pinned = String[
        rel for rel in _SOURCES_ENVS
            if KIT_NAME in _git_source_names(_dest_path(target_dir, rel))
    ]
    isempty(pinned) && return nothing
    return string(
        KIT_NAME, " is pinned by git `[sources]` in ", join(pinned, ", "),
        ", but it is registered in the General registry. `update` cannot ",
        "rewrite these files — they are package-owned. Drop the `[sources]` ",
        "entry and depend on the release instead, adding `", KIT_NAME,
        " = \"", KIT_COMPAT, "\"` under `[compat]`. A git pin resolves an ",
        "unreleased `main`, needs Julia 1.11 (where `[sources]` starts being ",
        "honoured), and blocks this package's own registration."
    )
end

# --- benchmark workflow options ---------------------------
#
# Each option is written into the managed benchmark workflows as a top-level
# `env:` value, so a resync recovers it from the committed file the way
# `_detect_benchmark_history_parked` recovers the parked triggers. An explicit
# keyword wins; with none, the committed value; with no file, the default.

const _BENCH_DEFAULT_THREADS = 1
const _BENCH_DEFAULT_ROUNDS = 2
const _BENCH_DEFAULT_HISTORY_TAGS = 5
# The tier pushes and tags time. A suite sees it as an empty `BENCHMARK_TIER`.
const _BENCH_DEFAULT_TIER = "default"

# The history tiers as given (a vector or a comma-separated string), with the
# default tier first and each name once.
function _benchmark_history_tiers(tiers)
    names = tiers isa AbstractString ? split(tiers, ",") : tiers
    out = String[_BENCH_DEFAULT_TIER]
    for n in names
        name = String(strip(n))
        isempty(name) && continue
        occursin(r"^[a-z][a-z0-9_]*$", name) || error(
            "benchmark_history_tiers: $(repr(name)) is not a tier name; ",
            "use lowercase letters, digits and `_`, starting with a letter"
        )
        name in out || push!(out, name)
    end
    return out
end

# The first capture of `rx` in the managed benchmark workflows, or `nothing`.
function _detect_bench_setting(target_dir::AbstractString, rx::Regex)
    for name in ("benchmark.yaml", "benchmark-history.yaml")
        f = joinpath(target_dir, ".github", "workflows", name)
        isfile(f) || continue
        m = match(rx, read(f, String))
        m === nothing || return String(something(m.captures[1]))
    end
    return nothing
end

# The layout of the committed `benchmark.yaml`. Only the separate-jobs layout
# is marked (`BENCHMARK_LAYOUT: separate`), so a file from before the option
# existed, and a missing file, both get the default interleaved layout.
function _detect_benchmark_layout(target_dir::AbstractString)
    f = joinpath(target_dir, ".github", "workflows", "benchmark.yaml")
    isfile(f) || return "interleaved"
    return occursin(r"(?m)^  BENCHMARK_LAYOUT: separate\b", read(f, String)) ?
        "separate" : "interleaved"
end

function _benchmark_options(
        target_dir::AbstractString, threads, layout, split,
        rounds, history_tags, regression_threshold = nothing,
        history_tiers = nothing, max_samples = nothing
    )
    intopt(x, rx, default) = x !== nothing ? Int(x) : something(
            let d = _detect_bench_setting(target_dir, rx)
                d === nothing ? nothing : parse(Int, d)
        end, default
        )
    nthreads = intopt(
        threads, r"(?m)^  JULIA_NUM_THREADS: '(\d+)'", _BENCH_DEFAULT_THREADS
    )
    nrounds = intopt(
        rounds, r"(?m)^  BENCHMARK_ROUNDS: (\d+)", _BENCH_DEFAULT_ROUNDS
    )
    ntags = intopt(
        history_tags, r"(?m)^  BENCHMARK_HISTORY_TAGS: (\d+)",
        _BENCH_DEFAULT_HISTORY_TAGS
    )
    layout = layout === nothing ? _detect_benchmark_layout(target_dir) : layout
    layout in ("interleaved", "separate") || error(
        "benchmark_layout must be \"interleaved\" or \"separate\", got ",
        repr(layout)
    )
    split = something(
        split,
        _detect_bench_setting(target_dir, r"(?m)^  BENCHMARK_SPLIT: (\w+)"),
        "groups"
    )
    split in ("groups", "none") || error(
        "benchmark_split must be \"groups\" or \"none\", got ", repr(split)
    )
    nthreads >= 1 || error("benchmark_threads must be at least 1")
    nrounds >= 1 || error("benchmark_rounds must be at least 1")
    ntags >= 0 || error("benchmark_history_tags must not be negative")
    nsamples = intopt(
        max_samples, r"(?m)^  BENCHMARK_HISTORY_MAX_SAMPLES: (\d+)", 0
    )
    nsamples >= 0 ||
        error("benchmark_history_max_samples must not be negative")
    threshold = if regression_threshold !== nothing
        Float64(regression_threshold)
    else
        let d = _detect_bench_setting(
                target_dir,
                r"(?m)^  BENCHMARK_REGRESSION_THRESHOLD: '([^'\n]+)'"
            )
            d === nothing ? nothing : parse(Float64, d)
        end
    end
    threshold === nothing || (isfinite(threshold) && threshold > 1) || error(
        "benchmark_regression_threshold must be a ratio above 1, got ",
        repr(threshold)
    )
    tiers = _benchmark_history_tiers(
        something(
            history_tiers,
            _detect_bench_setting(
                target_dir, r"(?m)^  BENCHMARK_HISTORY_TIERS: ([a-z0-9_,]+)"
            ),
            _BENCH_DEFAULT_TIER
        )
    )
    return (
        threads = nthreads, rounds = nrounds,
        history_tags = ntags, history_tiers = tiers, max_samples = nsamples,
        layout = String(layout), split = String(split),
        regression_threshold = threshold,
    )
end

# The optional `BENCHMARK_REGRESSION_THRESHOLD` env line of the PR benchmark
# workflows, which turns on the regression gate. Empty when off.
function _bench_threshold_line(threshold::Union{Nothing, Float64})
    threshold === nothing && return ""
    return string(
        "  # Fail the check when a benchmark is at least this many times its\n",
        "  # base time, set with `benchmark_regression_threshold`.\n",
        "  BENCHMARK_REGRESSION_THRESHOLD: '", threshold, "'\n"
    )
end

# The managed `benchmark.yaml` has a second, opt-out layout that runs each
# revision in its own job. It is a separate template rendered to the same
# destination.
function _template_src(t::Template, inputs::NamedTuple)
    t.dest == ".github/workflows/benchmark.yaml" &&
        inputs.BENCHMARK_LAYOUT == "separate" &&
        return ".github/workflows/benchmark-separate.yaml"
    return t.src
end

@doc raw"""
    _detect_benchmark_history_parked(target_dir)

Whether a package has parked `benchmark-history.yaml`'s push/tag triggers, so
a resync (`update`) preserves that state instead of re-enabling a permanently
failing `history` run.

benchpkg installs the package into a temp environment where a `[sources]` pin
does not apply, so an unregistered `[sources]`-pinned dependency never resolves
there and every push/tag-triggered `history` run fails. Parking drops the
`push`/`tags` triggers, keeping only `workflow_dispatch`, until the package is
registered.
The committed `on:` block is the marker: parked iff it carries no `push:`. A
target with no file defaults to the full triggers.
"""
function _detect_benchmark_history_parked(target_dir::AbstractString)
    f = joinpath(target_dir, ".github", "workflows", "benchmark-history.yaml")
    isfile(f) || return false
    return !occursin(r"(?m)^  push:", read(f, String))
end

# The `benchmark-history.yaml` `on:` trigger block: the full
# push/tags/dispatch triggers by default, or a `workflow_dispatch`-only block
# when the package has parked the workflow. Self-heals to the full triggers
# once the park is removed.
function _benchmark_history_triggers(parked::Bool, scheduled::Bool = false)
    parked && return string(
        "  # push/tags parked until this package is registered: an\n",
        "  # unregistered `[sources]`-pinned dependency never resolves in\n",
        "  # benchpkg's temp environment, so a push/tag `history` run always\n",
        "  # fails. Restore the push/tags triggers once registered.\n",
        "  workflow_dispatch:"
    )
    # The extra tiers run on this schedule, on the default branch, or by
    # hand through the dispatch's `tier` input. Empty, a dispatch times the
    # default tier as a push does.
    schedule = scheduled ? string(
            "  # The extra tiers (`benchmark_history_tiers`) run once a day.\n",
            "  schedule:\n",
            "    - cron: '23 2 * * *'\n"
        ) : ""
    dispatch = scheduled ? string(
            "  workflow_dispatch:\n",
            "    inputs:\n",
            "      tier:\n",
            "        description: >-\n",
            "          An extra tier to time instead of the default one.\n",
            "          Leave empty to time the default tier.\n",
            "        required: false\n",
            "        default: ''\n",
            "        type: string"
        ) : "  workflow_dispatch:"
    return string(
        "  push:\n",
        "    branches: [main]\n",
        "    tags: ['v*']\n",
        schedule,
        dispatch
    )
end

# The package-owned opt-out for `update` warnings. The kit reads it and never
# writes it; see `update`.
const _SYNC_WARNINGS_IGNORE = ".github/sync-warnings-ignore.toml"

const _IgnoreEntry = @NamedTuple{match::String, reason::String}
const _SuppressedWarning = @NamedTuple{warning::String, reason::String}

# Non-empty after stripping whitespace.
_filled(x) = x isa AbstractString && !isempty(strip(x))

# The `[[ignore]]` entries of `target_dir`'s `_SYNC_WARNINGS_IGNORE`, each a
# `(match, reason)` pair. A missing file suppresses nothing. A malformed file,
# or an entry without a non-empty `match` and `reason`, is an error naming the
# file: an unexplained suppression is indistinguishable from an oversight.
function _read_sync_warnings_ignore(target_dir::AbstractString)
    entries = _IgnoreEntry[]
    path = _dest_path(target_dir, _SYNC_WARNINGS_IGNORE)
    isfile(path) || return entries
    data = try
        Pkg.TOML.parsefile(path)
    catch err
        error(
            "$(_SYNC_WARNINGS_IGNORE) is not valid TOML: ",
            sprint(showerror, err)
        )
    end
    raw = get(data, "ignore", Any[])
    raw isa AbstractVector || error(
        "$(_SYNC_WARNINGS_IGNORE): `ignore` must be an array of tables ",
        "(`[[ignore]]`)."
    )
    for (i, e) in enumerate(raw)
        e isa AbstractDict || error(
            "$(_SYNC_WARNINGS_IGNORE): `ignore` entry $i is not a table."
        )
        m = get(e, "match", nothing)
        r = get(e, "reason", nothing)
        _filled(m) || error(
            "$(_SYNC_WARNINGS_IGNORE): `ignore` entry $i has no non-empty ",
            "`match`."
        )
        _filled(r) || error(
            "$(_SYNC_WARNINGS_IGNORE): `ignore` entry $i (match = \"", m,
            "\") has no non-empty `reason`. Record why this package does ",
            "not act on the warning."
        )
        push!(entries, (match = String(m), reason = String(r)))
    end
    return entries
end

# Split `warnings` into those still raised and those an `ignore` entry
# suppresses, the latter paired with the first matching entry's reason.
function _partition_warnings(
        warnings::Vector{String}, ignore::Vector{_IgnoreEntry}
    )
    kept = String[]
    suppressed = _SuppressedWarning[]
    for w in warnings
        i = findfirst(e -> occursin(e.match, w), ignore)
        if i === nothing
            push!(kept, w)
        else
            push!(suppressed, (warning = w, reason = ignore[i].reason))
        end
    end
    return kept, suppressed
end

@doc """
    _apply(target_dir; managed_only, force, ad, benchmarks,
        downgrade_compat, unregistered_sources, inputs,
        freshen_reusable_refs, ref_source)

Shared worker for `scaffold`/`update`.

`managed_only` restricts to managed templates (the `update` path). `force`
overwrites package-owned files too (only meaningful for `scaffold`). `ad`
selects the AD-enabled or AD-disabled standard; `benchmarks` gates the opt-in
benchmark CI/suite/docs page; `downgrade_compat` gates the opt-in
`downgrade-compat` CI job; `unregistered_sources` declares that the package
pins an unregistered dependency by git `[sources]`, which holds it to the Julia
1.11 floor. `freshen_reusable_refs` opts into moving each managed caller's
reusable-workflow ref forwards (see `_RefFreshener`), with `ref_source` the
injection point tests stub.

Returns a `(created, updated, preserved, removed, warnings, suppressed)`
manifest of destination paths. `removed` holds the retired managed paths
cleaned up (see `RETIRED_PATHS`); `warnings` the non-fatal issues raised while
applying, e.g. a diverged-but-unmarked `test/ad/setup.jl` about to be
overwritten; `suppressed` those the package opted out of in
`$(_SYNC_WARNINGS_IGNORE)`, with their reasons (see [`update`](@ref)).
"""
function _apply(
        target_dir::AbstractString; managed_only::Bool, force::Bool,
        ad::Bool, benchmarks::Bool, downgrade_compat::Bool,
        unregistered_sources::Bool, inputs::NamedTuple,
        authorship_labels::Bool = true,
        freshen_reusable_refs::Bool = false, ref_source = nothing
    )
    isdir(target_dir) || error("target_dir $target_dir does not exist")
    # Read before anything is written, so a malformed opt-out file fails the
    # run cleanly rather than after a partial sync.
    ignore = _read_sync_warnings_ignore(target_dir)
    # The org-branding opt-in, read once so every branding surface (README
    # section, docs footer, logo asset) agrees. It must be the value the config
    # holds when this run *finishes*: `docs/docs_config.jl` is package-owned,
    # and `force` re-lays it, resetting the flag to the template default.
    # Reading the destination naively would brand the footer from the old value
    # while `force` reset the flag underneath.
    org_branding = (force && !managed_only) ? false :
        _detect_org_branding(target_dir)
    inputs = _apply_inputs(
        target_dir, inputs; ad, benchmarks, downgrade_compat,
        unregistered_sources, org_branding, authorship_labels
    )
    created = String[]
    updated = String[]
    preserved = String[]
    warnings = String[]
    # One freshener per run, so its decision cache is shared across every
    # caller and each reusable is resolved at most once.
    freshener = if freshen_reusable_refs
        _RefFreshener(
            ref_source === nothing ? _gh_ref_source() : ref_source, warnings
        )
    else
        nothing
    end
    _apply_templates!(
        created, updated, preserved, warnings, target_dir, inputs;
        managed_only, force, ad, benchmarks, authorship_labels, freshener
    )
    # The managed docs nav base, spliced with the package's own extension
    # points read fresh from `docs/docs_config.jl` -- see `_apply_pages`.
    # Reported separately, not mixed into `created`/`updated`/`preserved`, as
    # for every bespoke applier below.
    pages_action, pages_warning = _apply_pages(target_dir, inputs)
    _push_gap!(warnings, pages_warning)
    # A package on the earlier docs layout: what to move, never moved here.
    _push_gap!(warnings, _docs_layout_migration(target_dir))
    readme_action, logo_action = _apply_readme_parts(target_dir, inputs; ad)
    # Contributing / How to cite / Code of conduct, refreshed within their
    # markers so a package's own body sections are preserved.
    sections_action = first(
        _apply_standard_sections(target_dir, inputs; org_branding)
    )
    # CITATION.cff is package-owned and write-once, so a package's real
    # citation metadata is preserved. Unlike LICENSE, `update` seeds it too:
    # the managed "How to cite" section links to it on every sync, so an
    # adopter predating citation seeding would otherwise carry a dangling link.
    citation_action = _apply_citation_cff(target_dir, inputs)
    # The per-extension docs pages are package-owned and write-once, and
    # `update` seeds a missing one like `scaffold` does, since the managed nav
    # lists every declared extension. Their triggers go into the docs
    # environment first, so a seeded page can render the extension's docs.
    docs_deps = _ensure_docs_extension_deps!(target_dir)
    for rel in docs_deps
        rel in updated || rel in created || push!(updated, rel)
    end
    ext_created, ext_preserved = _apply_extension_pages(
        target_dir, inputs; force = force && !managed_only
    )
    _push_gap!(warnings, _extension_pages_unlinked(target_dir))
    # LICENSE is package-owned and write-once: `update` never touches it, so a
    # deliberate licence stands.
    license_action =
        managed_only ? :skipped : _apply_license(target_dir, inputs)
    # The stdlib scan reads any manifest under the layout the root
    # Project.toml declared before `_apply_workspace` injects the workspace, so
    # it runs first.
    _push_gap!(warnings, _undeclared_stdlibs_warning(target_dir))
    _push_gap!(warnings, _test_env_jet_gap(target_dir))
    workspace_action = _apply_workspace(target_dir; ad)
    # The licence declaration the badge and later syncs read back.
    _apply_license_field(target_dir, String(inputs.LICENSE))
    # The managed floor under the package-owned test environments, raised on
    # every sync so an adopter that seeded a looser bound is brought up to it.
    for rel in vcat(
            _raise_env_floors!(target_dir), _ensure_ad_env_deps!(target_dir),
            _ensure_kit_sources!(target_dir, _kit_pin()),
            _raise_workflow_julia_versions!(target_dir)
        )
        rel in updated || rel in created || push!(updated, rel)
    end
    _push_package_gaps!(
        warnings, target_dir, inputs; ad, benchmarks, downgrade_compat,
        unregistered_sources
    )
    # Managed between markers so package-owned additions below the block
    # survive `update`.
    gitignore_action = first(_apply_gitignore(target_dir, inputs))
    # Only the header is managed; the SHA list below it is package-owned, one
    # entry per repo's own Runic reformat commit.
    git_blame_ignore_action = first(_apply_git_blame_ignore(target_dir))
    # `AGENTS.md` is managed the same way: the docs pointers live between the
    # markers, a package's own notes below them. `CLAUDE.md` just points at
    # `AGENTS.md`.
    agents_action = first(_apply_agent_file(target_dir, "AGENTS.md", inputs))
    _apply_agent_file(target_dir, "CLAUDE.md", inputs)
    # Retired files are deleted, not just left unwritten, so a sync converges
    # on the current standard rather than accreting dead infra.
    removed = _remove_retired(target_dir)
    # Turning authorship labelling off withdraws the workflow and any seed the
    # package has not edited.
    authorship_labels ||
        append!(removed, _remove_authorship(target_dir, inputs))
    # Written when branding is on, removed when off, so a package that opts out
    # carries no EpiAware asset.
    org_branding_action = _apply_org_branding(target_dir, org_branding)
    # Logged once here rather than at each site, so a warning the package has
    # opted out of stays out of the run log as well as out of `warnings`.
    warnings, suppressed = _partition_warnings(warnings, ignore)
    foreach(w -> @warn(w), warnings)
    return (
        created = created, updated = updated, preserved = preserved,
        removed = removed, readme = readme_action, license = license_action,
        workspace = workspace_action, gitignore = gitignore_action,
        git_blame_ignore = git_blame_ignore_action,
        agents = agents_action,
        logo = logo_action, standard_sections = sections_action,
        citation = citation_action, org_branding = org_branding_action,
        extension_pages = (created = ext_created, preserved = ext_preserved),
        pages = pages_action, warnings = warnings, suppressed = suppressed,
    )
end

# Push a warning onto `warnings` unless the check found nothing (`nothing`).
function _push_gap!(warnings::Vector{String}, gap)
    gap === nothing || push!(warnings, gap)
    return warnings
end

# The README badge block and title logo tag, both managed. Each is
# `:skipped` where the package has no `REPO`/`PACKAGE` to name.
function _apply_readme_parts(
        target_dir::AbstractString, inputs::NamedTuple; ad::Bool
    )
    repo = inputs.REPO
    pkg = inputs.PACKAGE
    readme_action = :skipped
    if repo !== nothing && pkg !== nothing
        readme_action = first(
            _apply_badges(
                joinpath(target_dir, "README.md"), repo, pkg; ad = ad,
                license = String(inputs.LICENSE), docs_url = inputs.DOCS_URL,
                doi = inputs.DOI, zenodo_badge = inputs.ZENODO_BADGE,
                ad_backends = _ad_select_backends(inputs.AD_BACKEND_TAGS)
            )
        )
    end
    # The title's inline logo tag is managed like the badge block: added once
    # a `docs/src/assets/logo.svg` exists, left alone otherwise.
    logo_action =
        pkg === nothing ? :skipped : _apply_logo_title(target_dir, pkg)
    return readme_action, logo_action
end

# A warning naming the standard libraries `test/` uses without declaring, or
# `nothing`. A Julia stdlib is not implicitly available in a test environment:
# a `using <stdlib>` added without a dep makes the whole env fail to resolve
# with an opaque error, invisible until CI reds. test/Project.toml is
# package-owned, so a warning naming the exact stdlib is the durable fix.
function _undeclared_stdlibs_warning(target_dir::AbstractString)
    stdlibs = _undeclared_test_stdlibs(target_dir)
    isempty(stdlibs) && return nothing
    return string(
        "test/ uses the standard librar",
        length(stdlibs) == 1 ? "y " : "ies ", join(stdlibs, ", "),
        " but ", length(stdlibs) == 1 ? "it is" : "they are",
        " declared in neither test/Project.toml nor Project.toml. A Julia ",
        "stdlib must be an explicit dep to load in the test environment, ",
        "so the whole env fails to resolve on every platform with an ",
        "opaque error. Add ", length(stdlibs) == 1 ? "it" : "them",
        " to test/Project.toml `[deps]`."
    )
end

# The non-fatal gaps `update` can only report, because the file at fault is
# package-owned. Each check is read-only and runs after the managed files
# above are written.
function _push_package_gaps!(
        warnings::Vector{String}, target_dir::AbstractString,
        inputs::NamedTuple; ad::Bool, benchmarks::Bool,
        downgrade_compat::Bool, unregistered_sources::Bool
    )
    # Pins that the downgrade job and any Julia leg below the floor cannot
    # honour.
    unregistered_sources && append!(
        warnings, _unregistered_sources_warnings(target_dir, downgrade_compat)
    )
    # A leftover git `[sources]` pin on the kit itself, now that the kit is
    # registered. The managed jet env is already fixed, so anything left is
    # package-owned and only the package can drop it.
    _push_gap!(warnings, _kit_git_pin_gap(target_dir))
    # A package-owned `docs/docs_config.jl` may predate the `ad-comparison.jl`
    # split, and a bespoke `docs/pages.jl` may lack the "Benchmarks" entry.
    _push_gap!(warnings, _ad_benchmarks_config_gap(target_dir, ad))
    _push_gap!(warnings, _benchmarks_nav_gap(target_dir, benchmarks, ad))
    # `docs/Project.toml` is write-once too, so a dep this kit version drops
    # from `_ad_docs_deps` stays in an existing adopter's env.
    _push_gap!(
        warnings, _ad_docs_deps_gap(target_dir, ad, inputs.ADFIXTURES_UUID)
    )
    # A backend added to `_AD_BACKENDS` since the package was scaffolded
    # reaches the managed ad.yaml matrix but not the package-owned test items,
    # so its CI job would report green on zero tests.
    backends = _ad_select_backends(inputs.AD_BACKEND_TAGS)
    _push_gap!(warnings, _ad_backend_tag_gap(target_dir, ad, backends))
    ad && any(b -> b.tag == "reactant", backends) &&
        push!(warnings, _AD_REACTANT_WARNING)
    _push_gap!(warnings, _ad_backend_deps_gap(target_dir, ad, backends))
    # The managed files converge on the current standard; the package's own
    # prose about that standard does not, and nothing else reports it.
    _push_gap!(warnings, _stale_prose_gap(target_dir))
    # A comment in the package-owned Project.toml reads fine until the next
    # Pkg-mediated rewrite silently drops it.
    _push_gap!(warnings, _project_toml_comment_gap(target_dir))
    return warnings
end

# `inputs` plus the values only known once the run's flags are. The
# AD/benchmarks/downgrade-compat flags are exposed as substitution values so
# the scheduled template-sync re-applies the standard with the same choices the
# package adopted; `_apply_pages` reads `AD` and `BENCHMARKS` back to write the
# "Benchmarks" nav group.
function _apply_inputs(
        target_dir::AbstractString, inputs::NamedTuple; ad::Bool,
        benchmarks::Bool, downgrade_compat::Bool, unregistered_sources::Bool,
        org_branding::Bool, authorship_labels::Bool
    )
    cairo = _ad_plot_cairo(target_dir)
    return merge(
        inputs,
        (
            AD = string(ad), BENCHMARKS = string(benchmarks),
            BENCHMARK_PAGE = string(benchmarks),
            DOWNGRADE_COMPAT = string(downgrade_compat),
            UNREGISTERED_SOURCES = string(unregistered_sources),
            # `scaffold_inputs` seeds the full matrix; only here is it known
            # whether this package's `[sources]` pins hold it above lts.
            JULIA_TEST_VERSIONS = _julia_test_versions(
                unregistered_sources, target_dir
            ),
            # The minimum-version resolve ignores `[sources]`, so it cannot
            # resolve a dependency only available at a pinned commit.
            DOWNGRADE_COMPAT_JOB = _downgrade_compat_job(
                downgrade_compat && !unregistered_sources,
                inputs.DOWNGRADE_TIMEOUT_LINE
            ),
            # The `benchmark-history.yaml` `on:` triggers preserve a package's
            # parked state across a resync, detected from the committed
            # workflow.
            BENCHMARK_HISTORY_TRIGGERS = _benchmark_history_triggers(
                _detect_benchmark_history_parked(target_dir),
                inputs.BENCHMARK_HISTORY_TIERS != _BENCH_DEFAULT_TIER
            ),
            # The AD-comparison page's registration in the sibling
            # `docs/src/benchmarks/` pipeline, not the Tutorials one; its nav
            # entry is part of the "Benchmarks" group (`_docs_nav`).
            AD_HEAVY_BENCHMARKS = _ad_heavy_benchmarks(ad),
            AD_BENCHMARK_STUBS = _ad_benchmark_stubs(ad),
            # The benchmark environment and suite seeds, so an AD
            # package's first benchmark run publishes gradient numbers for
            # the comparison page to read.
            AD_BENCH_FIXTURES_DEP = _ad_bench_fixtures_dep(
                ad, inputs.ADFIXTURES_UUID
            ),
            AD_BENCH_DI_DEP = _ad_bench_di_dep(ad),
            AD_BENCH_SOURCES = _ad_bench_sources(ad),
            AD_BENCH_COMPAT = _ad_bench_compat(ad),
            AD_BENCH_SUITE = _ad_bench_suite(ad),
            AD_DOCS_DEPS = _ad_docs_deps(ad, inputs.ADFIXTURES_UUID),
            AD_DOCS_SOURCES = _ad_docs_sources(ad),
            AD_DOCS_COMPAT = _ad_docs_compat(ad),
            _ad_plot_fragments(ad, cairo)...,
            BENCH_DOCS_DEPS = _bench_docs_deps(benchmarks),
            # `benchmark/` is not a workspace member, so dependabot needs it
            # named, but only when it exists (a missing path fails the run).
            DEPENDABOT_BENCHMARK_DIR = benchmarks ?
                "      - \"/benchmark\"\n" : "",
            BENCH_DOCS_COMPAT = _bench_docs_compat(benchmarks),
            ORG_FOOTER_MESSAGE = _org_footer_message(org_branding),
            # Recorded in `template-sync.yaml` and read back by
            # `_detect_authorship_labels`.
            AUTHORSHIP_LABELS = string(authorship_labels),
            CONTRIBUTING_URL = _contributing_url(
                target_dir, inputs.REPO, inputs.DOCS_URL
            ),
            CONTRIBUTING_GUIDE = _contributing_guide(
                inputs.PACKAGE, inputs.ORG, org_branding
            ),
            CONTRIBUTING_AI_SEE_ALSO = _contributing_ai_see_also(
                inputs.ORG, org_branding
            ),
        )
    )
end

# Render each selected template into `target_dir`, recording the destination in
# `created`, `updated` or `preserved`.
function _apply_templates!(
        created::Vector{String}, updated::Vector{String},
        preserved::Vector{String}, warnings::Vector{String},
        target_dir::AbstractString, inputs::NamedTuple; managed_only::Bool,
        force::Bool, ad::Bool, benchmarks::Bool, authorship_labels::Bool,
        freshener
    )
    # Read before the loop writes the first issue form.
    authorship_state = _authorship_seed_state(target_dir)
    src_dir = _templates_dir()
    # Read before the loop, which may re-lay `docs/docs_config.jl`.
    dev_owned = _dev_owned_pages(target_dir)
    dev_kept = String[]
    for t in SCAFFOLD_TEMPLATES
        _ad_selected(t, ad) || continue
        _bench_selected(t, benchmarks) || continue
        _authorship_selected(t, authorship_labels) || continue
        to = _dest_path(target_dir, t.dest)
        exists = isfile(to)
        # `update` writes no package-owned file, except two kinds when
        # missing: the developer overview, which the managed nav always
        # names, and the authorship seeds, in a repo with none of its own
        # (see `_authorship_seed_blocked`). One already there is not reported.
        managed_only && !t.managed && (
            exists || (
                t.authorship === :always && t.dest != _DEV_OVERVIEW_DEST
            )
        ) && continue
        from = joinpath(src_dir, _template_src(t, inputs))
        isfile(from) || error("missing bundled template $(t.src) at $from")
        decision = _template_decision!(
            warnings, dev_kept, t, to, from, exists, inputs;
            target_dir, force, dev_owned, authorship_state
        )
        decision === :skip && continue
        if decision === :preserve
            push!(preserved, to)
            continue
        end
        # `_emit` is about to drop the `with:` inputs of any caller job
        # repointed at a repo-local reusable workflow.
        exists && t.managed &&
            _warn_local_caller_override!(warnings, to, t.dest)
        _emit(from, to, t.substitute, inputs; freshener = freshener)
        push!(exists ? updated : created, to)
    end
    isempty(dev_kept) ||
        push!(warnings, _dev_owned_warning(dev_kept, dev_owned))
    return nothing
end

# What to do with one template: `:write`, `:preserve` (report it as
# preserved) or `:skip` (say nothing). May add to `warnings` and `dev_kept`.
function _template_decision!(
        warnings::Vector{String}, dev_kept::Vector{String}, t,
        to::AbstractString, from::AbstractString, exists::Bool,
        inputs::NamedTuple;
        target_dir::AbstractString, force::Bool, dev_owned, authorship_state
    )
    # A developer page the package owns, by listing it or by having written it
    # itself, is left alone, whatever `force` says.
    if exists && t.dest in _DEV_MANAGED_DESTS
        if basename(t.dest) in dev_owned
            return :preserve
        elseif !_dev_page_is_kits(to, _render(from, t.substitute, inputs))
            push!(dev_kept, t.dest)
            return :preserve
        end
    end
    # A committed file carrying an ownership marker is preserved rather than
    # overwritten; `force` still re-lays it. The fresh render is passed in so a
    # template that itself carried the marker literal cannot hand every adopter
    # a self-preserving file -- see `_detect_managed_override`.
    rendered = exists && !force && t.managed ?
        _render(from, t.substitute, inputs) : nothing
    if rendered !== nothing &&
            _detect_managed_override(target_dir, t.dest, rendered)
        return :preserve
    end
    rendered === nothing || _warn_unmarked_ad_driver!(warnings, t, to, rendered)
    # A package still on the earlier layout keeps its overview where it is:
    # seeding a second one would hide it from the nav.
    if t.dest == _OVERVIEW_DEST && !exists && !force && isfile(
            _dest_path(target_dir, "docs/src/" * _LEGACY_OVERVIEW)
        )
        return :skip
    end
    !exists && !force && _authorship_seed_blocked(t, authorship_state) &&
        return :skip
    # Package-owned files are written once and never overwritten (unless
    # `force`); managed files are always (re)written to remove drift.
    exists && !t.managed && !force && return :preserve
    return :write
end

# An unmarked AD driver that diverges from a fresh render is probably a
# customisation nobody marked. It is still overwritten, like every managed
# file, but warns first: this is the one file where a clobber is silently fatal
# (a `MethodError` in every AD CI job).
#
# Deliberately not generalised: divergence is the normal state of a managed
# file on an adopter running an older kit, so a generic check cannot tell
# "customised" from "behind" and would warn on every file on every sync.
function _warn_unmarked_ad_driver!(
        warnings::Vector{String}, t, to::AbstractString,
        rendered::AbstractString
    )
    t.dest == _AD_SETUP_DEST || return warnings
    read(to, String) == rendered && return warnings
    push!(
        warnings,
        string(
            _AD_SETUP_DEST,
            " differs from the managed driver but carries no ",
            "ownership marker — overwriting. If this divergence is ",
            "intentional, add a comment containing \"",
            _MANAGED_OVERRIDE_MARKER,
            "\" to keep it across future update calls."
        )
    )
    return warnings
end

# The non-JLL standard libraries shipped with the running Julia, read from
# `Sys.STDLIB` so the set tracks the Julia version rather than a hand-kept
# list. JLL wrappers are excluded: they arrive as transitive artefact deps and
# are never `using`d directly in a test.
function _julia_stdlibs()
    dir = Sys.STDLIB
    (dir isa AbstractString && isdir(dir)) || return Set{String}()
    entries = filter(readdir(dir)) do n
        !endswith(n, "_jll") && isdir(joinpath(dir, n))
    end
    return Set{String}(entries)
end

# Dep names in a Project.toml `[deps]` table. Empty when the file is absent or
# unparseable (an unsubstituted template is not valid TOML). A line scan rather
# than a TOML parse, matching how the rest of this file reads Project.toml.
function _declared_deps(path::AbstractString)
    isfile(path) || return Set{String}()
    names = Set{String}()
    in_deps = false
    for line in eachline(path)
        s = strip(line)
        if startswith(s, "[")
            in_deps = s == "[deps]"
            continue
        end
        in_deps || continue
        m = match(r"^([A-Za-z_][A-Za-z0-9_]*)\s*=", s)
        m === nothing || push!(names, String(something(m.captures[1])))
    end
    return names
end

# A warning when the package-owned test/Project.toml lists JET beside
# DifferentiationInterfaceTest, or `nothing`. DifferentiationInterfaceTest has
# JET as a weak dependency bounded below 0.12, but Julia 1.13 needs 0.12 or
# later, so the pair cannot resolve there. The managed linting test item runs
# JET in the isolated test/jet environment and the test env does not need it.
# The file is package-owned, so `update` can only warn.
function _test_env_jet_gap(target_dir::AbstractString)
    deps = _declared_deps(joinpath(target_dir, "test", "Project.toml"))
    ("JET" in deps && "DifferentiationInterfaceTest" in deps) || return nothing
    return string(
        "test/Project.toml lists JET beside DifferentiationInterfaceTest, ",
        "which cannot resolve on Julia 1.13. Remove JET from its `[deps]` ",
        "and `[compat]`; the linting test runs it from test/jet."
    )
end

# Top-level module names introduced by `using`/`import` lines in Julia source.
# A line-level heuristic, not a full parse: it drops a trailing comment, a
# `: names` selection and an `as alias`, splits comma clauses, and takes the
# head of a dotted path (`A.B` -> `A`). It only ever feeds the known-stdlib
# filter, so an over-broad match cannot invent a warning for a non-stdlib name.
function _used_module_names(src::AbstractString)
    names = Set{String}()
    for line in eachline(IOBuffer(src))
        m = match(r"^\s*(?:using|import)\s+(.+)$", line)
        m === nothing && continue
        body = split(String(something(m.captures[1])), '#')[1]  # drop comment
        clause = split(body, ':')[1]                            # drop `: sel`
        for part in split(clause, ',')
            tok = strip(String(first(split(strip(part), r"\s+as\s+"))))
            head = String(first(split(tok, '.')))               # dotted head
            occursin(r"^[A-Za-z_]", head) && push!(names, head)
        end
    end
    return names
end

# Every package named in a resolved Manifest.toml — the full transitive set, so
# a stdlib pulled in by a declared dependency (never named in a `[deps]` line)
# still reads as available. Header lines are `[[deps.Name]]` (manifest format
# 2) or `[[Name]]` (format 1). Empty when the file is absent. A line scan, like
# `_declared_deps`, to stay dependency-free.
function _manifest_packages(path::AbstractString)
    isfile(path) || return Set{String}()
    names = Set{String}()
    for line in eachline(path)
        m = match(r"^\[\[(?:deps\.)?([A-Za-z_][A-Za-z0-9_]*)\]\]", strip(line))
        m === nothing || push!(names, String(something(m.captures[1])))
    end
    return names
end

# The `projects = [...]` array from a root Project.toml's `[workspace]`
# table, or an empty vector when there is no such table (or no file). The
# table body is sliced out at the next header first, so a `projects` key
# belonging to a later table is not read as the workspace's.
function _workspace_projects(proj::AbstractString)
    isfile(proj) || return String[]
    text = read(proj, String)
    tbl = match(r"(?ms)^\[workspace\][^\n]*\n(.*?)(?=^\[|\z)", text)
    tbl === nothing && return String[]
    body = something(tbl.captures[1], "")
    m = match(r"(?ms)^projects\s*=\s*\[(.*?)\]", body)
    m === nothing && return String[]
    return [
        String(something(x.captures[1], ""))
            for x in eachmatch(r"\"([^\"]*)\"", something(m.captures[1], ""))
    ]
end

# The first Julia version whose code loading reads `[workspace]`.
const _WORKSPACE_JULIA = v"1.12"

# Whether `<target_dir>/<subdir>` is a member of the root `[workspace]`.
# Pkg joins each `projects` entry to the workspace root and compares it with
# `samefile`, so `"test"`, `"./test"` and `"test/"` all name one member, and a
# listed directory absent from disk names none.
function _workspace_member(
        target_dir::AbstractString, subdir::AbstractString
    )
    dir = joinpath(target_dir, subdir)
    isdir(dir) || return false
    proj = joinpath(target_dir, "Project.toml")
    for entry in _workspace_projects(proj)
        path = joinpath(target_dir, entry)
        isdir(path) && samefile(path, dir) && return true
    end
    return false
end

@doc raw"""
    _workspace_manifest_path(target_dir, subdir; version = VERSION)

The Manifest.toml path Pkg resolves for the `<subdir>/Project.toml`
environment, whether or not that file exists. `version` is the Julia version
the answer is wanted for.

From Julia 1.12 a subdirectory named in the root `Project.toml`'s
`[workspace] projects` shares the root resolve, so the root `Manifest.toml`
is where Pkg writes and reads that environment's dependencies and
`<subdir>/Manifest.toml` plays no part in it. Base's code loading falls back
to `<subdir>/Manifest.toml` only when the root `Manifest.toml` is absent, so
the shared root manifest is the oracle wherever one exists. This is the
managed shape `_apply_workspace` writes, sharing one resolve across `test`
and `docs`. Earlier Julia versions have no `[workspace]` support and always
read `<subdir>/Manifest.toml`.
"""
function _workspace_manifest_path(
        target_dir::AbstractString, subdir::AbstractString;
        version::VersionNumber = VERSION
    )
    if version >= _WORKSPACE_JULIA && _workspace_member(target_dir, subdir)
        return joinpath(target_dir, "Manifest.toml")
    end
    return joinpath(target_dir, subdir, "Manifest.toml")
end

# Standard libraries `using`d in a package's committed test sources but not
# available in the resolved test environment. Sorted; empty when test/ is
# absent. Drives the scaffold/sync warning.
#
# Availability is judged against the resolved manifest, not the `[deps]` lines
# alone: a stdlib pulled in transitively (e.g. LinearAlgebra via Aqua/JET) is
# genuinely loadable and must not be flagged. A Manifest is gitignored, so it
# exists only in an instantiated env. Without one, no warning: a missed hint
# in a bare CI checkout buys zero false positives.
function _undeclared_test_stdlibs(
        target_dir::AbstractString; version::VersionNumber = VERSION
    )
    test_dir = joinpath(target_dir, "test")
    isdir(test_dir) || return String[]
    stdlibs = _julia_stdlibs()
    isempty(stdlibs) && return String[]
    manifest = _workspace_manifest_path(
        target_dir, "test"; version = version
    )
    available = _manifest_packages(manifest)
    isempty(available) && return String[]
    # `[deps]` names too, so a declared-but-not-yet-resolved dep is not flagged.
    available = union(
        available,
        _declared_deps(joinpath(test_dir, "Project.toml")),
        _declared_deps(joinpath(target_dir, "Project.toml"))
    )
    used = Set{String}()
    for (root, _, files) in walkdir(test_dir)
        for f in files
            endswith(f, ".jl") || continue
            for name in _used_module_names(read(joinpath(root, f), String))
                name in stdlibs && push!(used, name)
            end
        end
    end
    return sort!(collect(setdiff(used, available)))
end

@doc """
    scaffold(target_dir; force = false, ad = true, benchmarks = nothing,
        authorship_labels = nothing, freshen_reusable_refs = false, kwargs...)

Adopt the standard EpiAware package tooling in `target_dir` (a package root).

Writes the shipped standard configuration and test infrastructure so a package
adopts the whole kit in one call. Two kinds of file are written:

  - managed standard infra — always written (overwriting any existing copy):
    root dev config (`Taskfile.yml`, `.pre-commit-config.yaml`,
    `.gitattributes`, `.secrets.baseline`, `codecov.yml`), CI
    caller workflows + `.github/dependabot.yml` (which invoke the org reusables,
    including the opt-in per-backend `ad.yaml` matrix), and the test-infra
    drivers and
    isolated-env manifests (`test/package/quality.jl`, `test/jet/runtests.jl` +
    `test/jet/Project.toml`, `test/formatter/runtests.jl` +
    `test/formatter/Project.toml`, `test/ad/setup.jl`, `test/ad/runtests.jl`,
    `benchmark/run.jl`, `benchmark/compare.jl`).
  - package-owned skeletons — written only when absent, never overwritten:
    `test/runtests.jl`, `test/Project.toml` (the test env), `test/package/
    qa_config.jl` (the QA config values the managed testset reads), `LICENSE`
    (the `license`-selected licence text — see below),
    `docs/src/assets/logo.svg` (a placeholder logo —
    see the `logo` return value below), `test/ad/scenarios.jl` +
    `test/ad/Project.toml`, an `ADFixtures` registry skeleton implementing the
    `ADRegistry` contract (`test/ADFixtures/Project.toml` +
    `src/ADFixtures.jl`), `benchmark/benchmarks.jl` (the `SUITE`), and
    `CITATION.cff` (the citation metadata the managed "How to cite" README
    section points at — see the `citation` return value below). These
    are where a package's own unit tests, AD scenarios, registry, citation, and
    config values live.

Placeholders (`{{PACKAGE}}`, `{{AUTHORS}}`, `{{HOLDER}}`, `{{ORG}}`, `{{REPO}}`,
`{{REVIEWER}}`, `{{YEAR}}`) are filled by [`scaffold_inputs`](@ref): each
defaults from the target `Project.toml` or a sensible org default and is
overridable by keyword (e.g. `scaffold(dir; org = "MyOrg")`). No person, org, or
repo name is hardcoded in any template.

`LICENSE` is package-owned and write-once: the `license` keyword (one of
`$(join(SUPPORTED_LICENSES, ", "))`, default `$(repr(DEFAULT_LICENSE))`)
selects the bundled licence text, written with `{{YEAR}}`/`{{HOLDER}}` filled
only when the repo carries no licence file yet under any of its conventional
names (`LICENSE`, `LICENCE`, `COPYING`, with or without a `.md`/`.txt`
suffix). [`update`](@ref) never rewrites it, so a package that deliberately
changes its licence is not reverted on a sync.

The managed `.github/workflows/Register.yml` triggers General Registry
registration from a `/register` comment or a `workflow_dispatch` run, gated on
the actor having write access. See [`setup_checklist`](@ref) for the rest of
the one-off manual setup a fresh repo needs.

`ad` controls whether the AD CI caller and AD test infrastructure are
scaffolded, so a numerical package opts in and a tooling package opts out. It
defaults to `true`. When `ad = true` one managed docs page is written, the
AD-comparison report under `docs/src/benchmarks/`, which benchmarks what each
backend costs and carries the choosing/debugging narrative. Its body stays
kit-current across syncs, while the scenarios, backends and broken/skip
declarations it reports are read at docs-build time from the package-owned
`test/ADFixtures` registry, and its registration plus docs-env deps are seeded
into the package-owned docs seeds.
When `ad = false` none of the AD infra is written, and the files whose content
depends on AD (`Taskfile.yml`, `codecov.yml`, `test/Project.toml`, the docs
seeds) are emitted in their no-AD variants. Pass the same `ad` value to
[`update`](@ref).

`benchmarks` controls the opt-in benchmark suite: the benchmark CI callers,
the `benchmark/` suite + compare script, and the docs performance-over-time
page (`docs/src/benchmarks/over-time.md`) with its nav entry and the two
package-owned prose hooks. It defaults to `nothing`, which detects the
target's current state from the benchmark workflows so re-scaffolding
preserves an opt-in; a fresh package has none, so the default is opt-out.
[`update`](@ref) detects and preserves the state.

`downgrade_compat` controls the opt-in `downgrade-compat` CI job in
`test.yaml`, which resolves the oldest compatible dep versions. A package
pinned to a Julia floor, or one depending on an unregistered
`[sources]`-pinned package the downgrade resolver cannot see, can never pass
it. It defaults to `nothing`, detecting the state from the committed
`test.yaml` so a resync preserves the choice; a fresh package keeps the job.
The `julia_versions` inputs are separately preserved as a package-owned
`with:` override (see `_preserve_caller_with_inputs`).

`unregistered_sources` declares that the package pins a dependency of its own
by git `[sources]` — an ecosystem sibling awaiting registration — and so is
held to the Julia $(_JULIA_FLOOR) floor, because `[sources]` is silently
ignored before then. It defaults to `nothing`, detecting the state from the
committed environments (any `[sources]` entry with a `url`, other than one on
the kit itself), so a resync preserves an adopter's position rather than
resetting it. On (or detected), a generated package is seeded at
`julia = "$(_JULIA_COMPAT)"` and a `[compat]`/CI matrix reaching below
the floor is warned about; off, neither happens and the package is free to
support $(_JULIA_COMPAT). The kit itself no longer needs the floor: it is
registered, so managed environments bound it in `[compat]`. The
`tests.yml` matrix drops its `lts` leg either way — the managed test
environment depends on the kit, whose own compat starts at $(_JULIA_FLOOR), so
that leg cannot resolve regardless of what the package declares.

`authorship_labels` controls the issue forms
(`.github/ISSUE_TEMPLATE/`), the pull request template and the managed
`authorship-labels.yaml` workflow, which labels each issue and pull request
`bot`, `ai-supported` or `human`. The forms and template are package-owned
seeds, written only into a repo with no templates of its own; the workflow is
managed. It defaults to `nothing`, which reads the choice recorded in the
managed `template-sync.yaml` and treats a repo with no record as on. Pass
`false` to turn it off: the workflow is removed, and so is any seed still
identical to what the kit wrote.

The README body is package-owned, but the standard badge set is managed: a block
between `$(BADGES_START)` / `$(BADGES_END)` markers carries the docs/CI/coverage/
quality/license badges (plus per-backend AD CI + coverage badges when
`ad = true`), parameterised from `{{REPO}}`/`{{PACKAGE}}` (no owner/repo
hardcoded). The block is injected after the README's `# ` title when the markers
are absent and refreshed in place when present; nothing outside the markers is
touched. A missing README is created with a title and the block.

`.gitignore` follows the same managed-block pattern: the standard ignore rules
live between `$(GITIGNORE_START)` / `$(GITIGNORE_END)` markers and are
(re)rendered on every scaffold/update, but anything after the end marker is a
package-owned tail that is never touched — add your own ignore rules there. A
pre-existing `.gitignore` with no markers (e.g. one written by a kit version
before this behaviour existed) is treated the same way a legacy README is:
the managed block is inserted at the top and the whole existing file is kept
below as the tail, so nothing a package added is ever silently dropped.

`.git-blame-ignore-revs` follows the same managed-block pattern between
`$(GIT_BLAME_IGNORE_START)` / `$(GIT_BLAME_IGNORE_END)`, but only the
explanatory header is managed: the SHA list below the closing marker is
package-owned, one entry per repo's own formatting-only reformat commit
(e.g. the Runic migration's `style:` commit), so it is never rendered or
touched by `scaffold`/`update`.

`AGENTS.md` works the same way. The managed block between `$(AGENTS_START)`
and `$(AGENTS_END)` points at the human-facing docs rather than restating
them, and `CLAUDE.md` points at `AGENTS.md`. Both files reach an agent's
context in full on every session, so the block spends one word on saying it is
managed and leaves the rest to the infrastructure docs page. Package-specific
notes go after the end marker and survive every sync.

`docs_subdomain` selects how the docs site is hosted. The default (`nothing`)
is a project-pages deploy: `deploy_url = nothing`, so DocumenterVitepress
derives the base from the repo name and the site renders at
`epiaware.org/<Repo>.jl/` with no DNS to wire. Pass `docs_subdomain = true` for
the conventional `<pkg>.epiaware.org`, or a host string for a bespoke domain,
which also needs a DNS record and the repo's Pages custom domain set; until
both exist the site will not resolve. With no explicit choice the hosting is
recovered from the repo's existing `deploy_url`, so [`update`](@ref) preserves
a subdomain-hosted package and self-heals a drifted one. Only a
never-scaffolded target falls back to the default, and the kit itself dogfoods
the opt-in path.

The three managed README sections (Contributing, How to cite, Code of conduct)
follow the same managed-block pattern between `$(STANDARD_SECTIONS_START)` /
`$(STANDARD_SECTIONS_END)`: appended to a freshly seeded README and refreshed
in place thereafter. A marker-less README that already carries bespoke prose
for one of them is left untouched. `CITATION.cff` is package-owned and
write-once, seeded when absent by both `scaffold` and [`update`](@ref) and
never rewritten, so the real author list and DOI stand.

`docs/pages.jl` (the docs nav tree) is a MANAGED base, not a package-owned
skeleton: it is regenerated in full on every `scaffold`/`update`, owning
group labels, ordering and placement. The top level is the documentation
skeleton: Home, Tutorials, How-to guides, Explanation, Reference,
Benchmarks, `PACKAGE_SECTIONS`, Development and Release notes, with a group
that has no pages left out. A package names its pages in
`docs/docs_config.jl` (`TUTORIALS`, `HOW_TO_GUIDES`, `EXPLANATION`,
`REFERENCE`, `BENCHMARK_PAGES`, `PACKAGE_SECTIONS`,
`DEVELOPMENT_EXTEND_PAGE`) rather than editing the generated file.
A package still on the earlier layout keeps its pages at
their old paths under the new groups, and gets a warning listing the moves
and config edits that finish the job; nothing is moved for it. The one exception in the
whole kit: unlike every other managed file, this is never reset by
`force` either. A committed file is only ever regenerated when it already
carries `_MANAGED_PAGES_MARKER` in its header (what a kit-generated file
always has) or does not exist yet; otherwise — a bespoke, forked `pages.jl`
from before this redesign — it is preserved untouched and a warning names
which of its existing top-level nav groups the generated base would not
reproduce, with the `PACKAGE_SECTIONS` snippet to carry them across. See
[`update`](@ref) for the same rule on a resync.

The CI callers are seeded from `_REUSABLE_SEED_REFS`, each the newest commit
touching the shared workflow that caller wraps when the seeds were last
refreshed. `freshen_reusable_refs = true` resolves them live instead, over the
GitHub API; see [`update`](@ref), which is where it earns its keep.

`force = true` overwrites the package-owned skeletons too, and lays every
managed file down fresh regardless of any `$(_MANAGED_OVERRIDE_MARKER)` marker
(see [`update`](@ref)), so a new package always starts fully managed.
`docs/pages.jl` is the one file `force` does not reset — see above.
`target_dir` must exist. Use [`update`](@ref) to re-apply only the managed
files later.

Returns a `(created, updated, preserved, removed, readme, license, workspace,
gitignore, git_blame_ignore, logo, standard_sections, citation, org_branding,
extension_pages, pages, warnings, suppressed)` named tuple: destination paths newly
written, managed files overwritten, package-owned files left in place,
retired managed paths deleted (`RETIRED_PATHS`), then the action taken
by each of the region appliers
(`:created`/`:injected`/`:refreshed`/`:preserved`/`:skipped`, as each
docstring records), the seeded per-extension docs pages as a
`(created, preserved)` pair of path vectors, the `docs/pages.jl`
action (`:created`/`:refreshed`/`:unchanged`/`:preserved`, see above), the
non-fatal `warnings`, and the `suppressed` warnings as
`(warning, reason)` pairs (see [`update`](@ref) for the opt-out).
"""
function scaffold(
        target_dir::AbstractString; force::Bool = false,
        ad::Bool = true, benchmarks::Union{Nothing, Bool} = nothing,
        downgrade_compat::Union{Nothing, Bool} = nothing,
        unregistered_sources::Union{Nothing, Bool} = nothing,
        authorship_labels::Union{Nothing, Bool} = nothing,
        freshen_reusable_refs::Bool = false, ref_source = nothing,
        kwargs...
    )
    inputs = scaffold_inputs(target_dir; kwargs...)
    al = authorship_labels === nothing ?
        _detect_authorship_labels(target_dir) : authorship_labels
    bench = benchmarks === nothing ? _detect_benchmarks(target_dir) : benchmarks
    dg = downgrade_compat === nothing ?
        _detect_downgrade_compat(target_dir) : downgrade_compat
    us = unregistered_sources === nothing ?
        _detect_unregistered_sources(target_dir) : unregistered_sources
    return _apply(
        target_dir; managed_only = false, force = force, ad = ad,
        benchmarks = bench, downgrade_compat = dg,
        unregistered_sources = us, inputs = inputs,
        authorship_labels = al, freshen_reusable_refs = freshen_reusable_refs,
        ref_source = ref_source
    )
end

@doc """
    update(target_dir; ad = nothing, benchmarks = nothing,
        downgrade_compat = nothing, unregistered_sources = nothing,
        authorship_labels = nothing, freshen_reusable_refs = false, kwargs...)

Re-apply only the managed standard files to an already-adopted package and
report the drift.

`update` is `public`, not `export`ed: call it qualified
(`EpiAwarePackageTools.update(...)`) or with an explicit
`using EpiAwarePackageTools: update`. An `export`ed generic verb collides with
a package's own same-named export, and a `public`-not-`export`ed name is
never brought into scope by a bare `using`, so it cannot. The old name is kept
reachable as [`scaffold_update`](@ref).

This is the entry point the scheduled template-sync workflow calls: it rewrites
every managed standard file from the bundled templates, leaving package-owned
files (unit tests, `qa_config.jl`, AD scenarios, `benchmarks.jl`, `LICENSE`)
untouched, so a deliberate licence change is never reverted. `CITATION.cff` and
`docs/src/developer/index.md` are the exceptions: each is seeded when absent,
because the managed "How to cite" section and the managed "Development" nav
group link to them on every sync. The managed developer pages
(`developer/contributing.md`, `developer/release-process.md`) are refreshed
unless listed in `DEVELOPMENT_OWNED_PAGES` in `docs/docs_config.jl`. A page a
package wrote itself at one of those paths is kept, with a warning naming the
line to add.
The issue forms and pull request template are seeded too, into a repo with
none of its own, so an adopter predating them gets the templates the
authorship labelling reads (see `authorship_labels` in [`scaffold`](@ref)).
Placeholder inputs resolve exactly as in [`scaffold`](@ref); pass the same
overrides to keep substitution stable across a sync. `org` is the one that
cannot be left to its default by a package hosted elsewhere, so the managed
`template-sync.yaml` caller passes the scaffolded value as a `with:` input to
the shared `EpiAware/.github` template-sync reusable, which re-passes it. Scaffold a package outside the EpiAware
org with `org = "<owner>"` and every later sync keeps that owner.

`ad`, `benchmarks`, `downgrade_compat`, `unregistered_sources` and
`authorship_labels` all default to `nothing`, detecting the package's current state from the committed workflows
and environments so a resync preserves an adopter's opt-in rather than
stripping it, or reintroducing a job the package deliberately removed.
Pass `true`/`false` to force any of them. See [`scaffold`](@ref) for what
`unregistered_sources` holds to the Julia $(_JULIA_FLOOR) floor and why the
standard itself no longer does.

A package whose environments still pin EpiAwarePackageTools by git `[sources]`
is warned: the kit is registered, so a managed environment depends on the
release through `[compat]` instead. The managed `test/jet/Project.toml`
is fixed by the sync itself; the package-owned environments (`test`, `test/ad`,
`docs`, `benchmark`) `update` cannot rewrite, so it names them.

`freshen_reusable_refs = true` additionally moves each managed CI caller's
`EpiAware/.github` reusable-workflow ref forwards to the newest commit that
touched the workflow it wraps, resolved over the GitHub API. It is
opt-in because it is the one thing `update` does that needs the network: the
default keeps `update` hermetic, so a local run offline, the kit's own
`self-drift` check and the test suite all behave identically whatever the API
says. The scheduled template-sync workflow, which runs with a token, passes
it. Freshening only ever moves a ref forwards — a ref that already contains
the workflow's newest commit (as a Dependabot bump to the `.github` head
does), a branch or tag ref, and any ref that cannot be resolved or compared
are all left exactly as committed, with a warning rather than an error. So it
composes with Dependabot instead of fighting it, and needs neither network nor
credentials to be correct.

The README badge block, the managed `.gitignore` block, the
`.git-blame-ignore-revs` header, the standard-sections block and the README
logo title are all refreshed as in [`scaffold`](@ref), without the
package-owned parts of those files being touched.

Every managed file written from a template has a package-owned opt-out:
`$(_MANAGED_OVERRIDE_MARKER)` in a comment tells `update()` to preserve it
(reporting it in `preserved`) instead of resyncing. Remove the marker to hand
management back. Use it sparingly — an overridden file no longer tracks the
standard, which is the point of the kit. Three deliberate limits:

  - It covers whole template-emitted files, not the marker-delimited regions
    the kit injects into package-owned files. Those are refreshed regardless;
    customise them by editing outside their markers.
  - It opts a file out of resyncing, not of retirement: a marked file on a
    retired path (`RETIRED_PATHS`) is still deleted.
  - It must appear in a comment, so the two managed JSON files
    (`docs/package.json`, `.secrets.baseline`) cannot carry it. The match is
    case-sensitive.

The AD-harness driver `test/ad/setup.jl` is where this began and still
honours its original marker `$(_AD_SETUP_OWNED_MARKER)` as well; either
preserves it. A committed driver that has diverged but carries no marker is
still overwritten, with a message in `warnings`, rather than clobbered
silently. That warning is scoped to this one file, whose clobber is silently
fatal: divergence is the normal state of a managed file on an adopter running
an older kit, so a generic check would fire on every sync and mean nothing.

Managed files the kit has retired (`RETIRED_PATHS`) are deleted, so a sync
converges on the current standard instead of leaving dead infra behind.

`docs/pages.jl` is regenerated here too, in full, from the same managed base
plus the package's `docs/docs_config.jl` extension points as `scaffold`,
so docs nav changes reach an existing package and not only a fresh scaffold.
The migration-safety
rule applies here too, unweakened by anything `update` normally does more
freely than `scaffold`: a committed `pages.jl` without `_MANAGED_PAGES_MARKER`
in its header is preserved untouched and warned about rather than
regenerated, exactly as under [`scaffold`](@ref).

Returns the same named tuple as [`scaffold`](@ref). `license` is always
`:skipped` here, `citation` is `:created` or `:preserved`, and
`extension_pages` lists the package-owned extension pages it seeded, which it
never rewrites, and the ones already there. `pages` can still be `:created` here: a
missing `docs/pages.jl` (e.g. deleted by hand) is written fresh rather than
left absent, self-healing rather than requiring a full `scaffold` re-run.

`warnings` holds the non-fatal issues the sync found, each also logged with
`@warn`. The scheduled template-sync workflow lists them in a single issue
labelled `sync-warnings`, which it closes once a sync raises none.
A package that has decided not to act on a warning opts out of it in the
package-owned `$(_SYNC_WARNINGS_IGNORE)`, which the kit never writes:

```toml
[[ignore]]
match = "reversediff_compiled"   # substring of the warning text
reason = "why this package does not act on it"
```

A warning containing any entry's `match` moves from `warnings` into
`suppressed`, a vector of `(warning, reason)` named tuples, and is not logged.
Every entry needs a non-empty `reason`, so the decision stays explained.
An entry without one, or a file that is not valid TOML, is an error naming the
file.
A missing file suppresses nothing.
"""
function update(
        target_dir::AbstractString; ad::Union{Nothing, Bool} = nothing,
        benchmarks::Union{Nothing, Bool} = nothing,
        downgrade_compat::Union{Nothing, Bool} = nothing,
        unregistered_sources::Union{Nothing, Bool} = nothing,
        authorship_labels::Union{Nothing, Bool} = nothing,
        freshen_reusable_refs::Bool = false, ref_source = nothing, kwargs...
    )
    ad = ad === nothing ? _detect_ad(target_dir) : ad
    inputs = scaffold_inputs(target_dir; kwargs...)
    al = authorship_labels === nothing ?
        _detect_authorship_labels(target_dir) : authorship_labels
    bench = benchmarks === nothing ? _detect_benchmarks(target_dir) : benchmarks
    dg = downgrade_compat === nothing ?
        _detect_downgrade_compat(target_dir) : downgrade_compat
    us = unregistered_sources === nothing ?
        _detect_unregistered_sources(target_dir) : unregistered_sources
    return _apply(
        target_dir; managed_only = true, force = false, ad = ad,
        benchmarks = bench, downgrade_compat = dg,
        unregistered_sources = us, inputs = inputs,
        authorship_labels = al, freshen_reusable_refs = freshen_reusable_refs,
        ref_source = ref_source
    )
end

# Whether the package runs the AD harness: its managed `ad.yaml` is committed.
# A bare `update` keeps that choice rather than turning AD on.
_detect_ad(target_dir::AbstractString) =
    isfile(joinpath(target_dir, ".github", "workflows", "ad.yaml"))

@doc raw"""
    scaffold_update

Transitional alias for [`update`](@ref), which was called `scaffold_update`
earlier, so an existing qualified caller keeps working across the rename.
`public` like `update` itself, so neither can cause a `Main`-binding
collision. New code should call `update`; this alias is removed in a future
cleanup once adopters have moved off it.
"""
const scaffold_update = update

# Write a minimal package skeleton (Project.toml + src/<Package>.jl) into
# `target_dir`, so a fresh package has the source files `scaffold` needs to
# substitute placeholders from. Returns nothing.
function _emit_package_skeleton(
        target_dir::AbstractString, package::AbstractString,
        uuid::AbstractString, authors_array::AbstractString;
        unregistered_sources::Bool = false
    )
    julia_compat = _JULIA_COMPAT
    mkpath(joinpath(target_dir, "src"))
    proj = joinpath(target_dir, "Project.toml")
    write(
        proj, """
        name = "$package"
        uuid = "$uuid"
        authors = $authors_array
        version = "0.1.0"

        [deps]
        DocStringExtensions = "ffbed154-4ef7-542d-bbb7-c09d3a79fcae"

        [compat]
        DocStringExtensions = "0.9.5"
        julia = "$(julia_compat)"
        """
    )
    write(
        joinpath(target_dir, "src", "$package.jl"), """
        @doc raw\"\"\"
            $package

        A fresh EpiAware package. Replace this skeleton with the package's API.

        # Examples

        ```julia
        using $package
        ```
        \"\"\"
        module $package

        # All genuine module-scope `using`/`import` statements live here, in
        # the main module file, rather than scattered across included files.
        using DocStringExtensions: @template, DOCSTRING, EXPORTS, IMPORTS,
            TYPEDEF, TYPEDFIELDS, TYPEDSIGNATURES

        # Register the standard EpiAware docstring conventions before any
        # docstrings are defined (see src/docstrings.jl).
        include("docstrings.jl")

        end # module $package
        """
    )
    return nothing
end

@doc """
    scaffold_generate(target_dir, package; authors = String[], uuid = <fresh>,
        ad = true, benchmarks = false, unregistered_sources = false, kwargs...)

Generate a fresh package at `target_dir` and adopt the standard tooling.

Creates the target directory if needed, writes a minimal package skeleton (a
`Project.toml` naming `package` with a fresh UUID, and a `src/<package>.jl`
module stub), then runs [`scaffold`](@ref) over it so the new package starts
fully managed. Unlike [`scaffold`](@ref), which adopts the tooling into an
existing package, this also lays down the package's own `Project.toml` and
source module, so it works from an empty or non-existent directory.

  - `package` — the package name (no `.jl` suffix).
  - `authors` — author entries (a `Vector{String}`); written to the new
    `Project.toml` and used for `{{AUTHORS}}`/`{{HOLDER}}` substitution.
  - `uuid` — the package UUID; a fresh `uuid4()` by default.
  - `ad` — forwarded to [`scaffold`](@ref): `true` (default) scaffolds the AD
    infra, `false` opts out. See [`scaffold`](@ref) for the full AD-opt-in
    behaviour.
  - `benchmarks` — forwarded to [`scaffold`](@ref): opt into the benchmark CI +
    suite + docs page. A fresh package has no benchmark workflows to detect, so
    this defaults to `false` (opt-out); pass `benchmarks = true` to enable.
  - `unregistered_sources` — forwarded to [`scaffold`](@ref). The new
    `Project.toml` is seeded with `julia = "$(_JULIA_COMPAT)"` either way,
    since `[sources]` is silently ignored below $(_JULIA_FLOOR). A fresh
    package has no environments to detect a pin from, so this defaults to
    `false` rather than `nothing`.

Remaining keyword arguments (`org`, `repo`, `reviewer`, `year`, `license`, ...)
are forwarded to [`scaffold_inputs`](@ref); e.g. `license = "Apache-2.0"` writes
the Apache licence. Returns the `scaffold` manifest.
"""
function scaffold_generate(
        target_dir::AbstractString, package::AbstractString;
        authors::AbstractVector{<:AbstractString} = String[],
        uuid::AbstractString = string(UUIDs.uuid4()),
        ad::Bool = true, benchmarks::Bool = false,
        unregistered_sources::Bool = false, kwargs...
    )
    mkpath(target_dir)
    authors_array = "[" * join(("\"" * a * "\"" for a in authors), ", ") * "]"
    _emit_package_skeleton(
        target_dir, package, uuid, authors_array;
        unregistered_sources = unregistered_sources
    )
    return scaffold(
        target_dir; ad = ad, benchmarks = benchmarks,
        unregistered_sources = unregistered_sources, kwargs...
    )
end
