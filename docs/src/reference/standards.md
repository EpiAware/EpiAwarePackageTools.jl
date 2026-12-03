# [Package standards](@id standards)

The standards an EpiAware package is held to.
It is for anyone writing or reviewing code or docs in an EpiAware package.
Each is three lines: the rule, why it exists, and how it is enforced.

The third line is the point of the page.
It names the check that catches a breach, or says the rule is reviewed by hand, so what CI will catch and what a reviewer has to catch is visible in one place.
Adding a check later replaces an enforcement line here rather than adding to it.

What each check does, and how a package configures it, lives with the check: see [Test infrastructure](@ref test-infrastructure) and the API reference.
This page does not restate any of it.

## Overview page and README

The README pitch and its equivalent on the getting-started overview page are what a user reads first, so they carry their own standard.
The wording checks among them ([`test_readme_placeholders`](@ref), [`test_readme_prose`](@ref), [`test_readme_bullets`](@ref)) run in the managed quality testset by default.
A package switches one off by setting `placeholders = false`, `prose = false` or `bullets = false` in the `readme` field of its `qa_config.jl`.
A freshly scaffolded README fails the placeholders check until its placeholder text is filled in, which is intended.

### 1. The "Why" section is a list of motivation bullets

- Rule: bullets stating why a user needs the package, not a feature inventory (`**Name**: does X`) and not prose paragraphs.
- Why: a reader deciding whether to install needs a reason to care before a list of parts.
- Enforced by [`test_readme_bullets`](@ref) for bullet shape, count (3 to 6 by default) and one sentence per bullet; whether a bullet states real motivation is not enforced, reviewed by hand.

### 2. The headline example earns its place

- Rule: real executed values, no placeholders and no bare booleans, showing genuine depth where the package has a nested or compositional concept, and using the package's natural-syntax macro in preference to the functional form.
- Why: a flat call with placeholder output shows the syntax and hides the reason the package exists.
- Enforced by [`test_readme_placeholders`](@ref) for unfilled scaffold text, and by the docs build, which runs the README's `julia` blocks as examples (`README_EXECUTE`) so a broken one fails the build; whether the example lands the package's point is not enforced, reviewed by hand.

### 3. No internal-facing caveats in the pitch

- Rule: scope apologies ("we don't support X") and org-internal detail stay out of the Why section and the first example; put them in a FAQ if anywhere.
- Why: a first-time reader should not meet an apology before a benefit.
- Not enforced, reviewed by hand.

### 4. A "Related packages" section

- Rule: one bullet per sibling package with a real relationship, one sentence each, linked to that sibling's live docs (`/stable/` once released, `/dev/` while not, the repo when no site is deployed).
- Why: the ecosystem is only navigable if each package points at its neighbours.
- The section is required by [`test_readme_sections`](@ref), through `STANDARD_README_SECTIONS`.
  The old "What packages work well with X?" heading is reported as drift.
- Link validity is checked by the Documenter linkcheck on the generated home page.
  Which siblings belong is reviewed by hand.

### 5. The overview page does not repeat the home page

- Rule: where a package has both a README-derived home page and a getting-started overview, the overview cross-links to the home page's Related packages section instead of repeating it.
- Why: two copies of one list drift apart.
- Not enforced, reviewed by hand.

## Prose and comments

### 6. Prose is direct

- Rule: UK English, short sentences, one sentence per line in Markdown, no adjective padding, no em dashes (—), and none of the banned filler words.
  Where an em dash would go, use a full stop, a comma, brackets, or a colon where one is genuinely needed.
- Why: docs that pad get skipped, so their content is lost.
  An em dash usually hides a second sentence or an aside, which standard 10 asks to split out.
- Enforced by [`test_readme_prose`](@ref), which owns the banned-word list and the sentence-length limit for the README.
  One sentence per line and the em-dash rule are not enforced, and prose elsewhere is reviewed by hand.

### 7. A page opens with its purpose and its reader

- Rule: the first lines of a docs page say what it is for and who it is for, and point a reader who needs something else to the right page.
- Why: a reader knows at once whether to stay, and an expert can skip ahead.
- Not enforced, reviewed by hand.

### 8. What the reader needs is stated before it is needed

- Rule: a tutorial or how-to guide lists what it assumes before its first step, such as an existing `Project.toml` or a working `test/` folder.
- Why: a reader who meets a missing prerequisite halfway has wasted the steps before it.
- Not enforced, reviewed by hand.

### 9. Each code block is followed by what to notice

- Rule: after a code block, one sentence says what the reader should take from it.
- Why: the code shows how, and that sentence shows why.
- Not enforced, reviewed by hand.

### 10. Asides get their own sentence

- Rule: no rationale inside dashes or brackets in the middle of an instruction.
  Give it its own sentence, or a collapsed `!!! details` block when it is optional depth.
- Why: an aside buries the instruction it interrupts.
- Not enforced, reviewed by hand.

### 11. A new term is defined where it first appears

- Rule: italicise a term the first time a page uses it and define it in the same sentence, for example "*Managed* files are rewritten on every sync."
- Why: the reader learns one term at a time instead of hunting for a definition.
- Not enforced, reviewed by hand.

### 12. Comments say why, not what

- Rule: a comment records a decision or a constraint that is not visible in the code; it does not narrate the lines beneath it.
  Keep it short: if a comment needs a paragraph, the code under it usually needs simplifying instead.
- Why: narration duplicates the code and then rots against it.
- Not enforced, reviewed by hand.

### 13. Comments and docs carry no development history

- Rule: a comment, a docstring or a docs page says what is true now.
  It carries no issue or pull request numbers, and no account of what the code used to do or which bug a change fixed.
  `git blame` and the pull request hold that.
- Why: history and issue numbers in the source are a second copy of the repository's own record, and it is the copy that rots.
  A reader who wants the discussion finds it through the commit.
- Not enforced, reviewed by hand.

### 14. Release notes live on the GitHub release

- Rule: notes are written on the release itself, on top of TagBot's merged-PR list, and the docs page renders them by fetching the published releases at build time, as set out in [Release notes convention](@ref release-notes).
- Why: a changelog file in the repo has to be kept in step with the tags by hand, and the shape it should take had already forked four ways across the org.
  The release is the one copy that cannot drift from what shipped.
- Not enforced, reviewed by hand.

## Code and design

### 15. Public API is documented and its examples run

- Rule: every public binding carries a docstring in the standard shape, with an `# Examples` section.
  The example is a `jldoctest` block, which runs, or a plain `julia` block when the example needs fixtures that a doctest cannot set up.
  An `@example` block is not used in a docstring.
- Why: an undocumented export is not a public API, and an example that no longer runs is worse than none.
  Documenter never expands `@example` inside a docstring, so it renders as literal text and is never executed.
  A `jldoctest` is rendered with its output and checked by [`test_doctest`](@ref), which loads the package as the default `DocTestSetup`.
- Enforced by [`test_docstring_format`](@ref), Aqua's undocumented-names check through [`test_aqua`](@ref), and [`test_doctest`](@ref).

### 16. Source is machine formatted

- Rule: [Runic](https://github.com/fredrikekre/Runic.jl), which is unconfigurable.
  There is one canonical style, so no per-package config file.
- Why: no review time is spent on layout, and diffs stay about the change.
- Enforced by the `runic` pre-commit hook and [`test_formatting`](@ref) (`task test-formatting`).

### 17. Extension points are `public`, not exported

- Rule: export the first tier of usage only, the handful of names a user reaches for to do the package's main job.
  A binding that exists so a developer can extend the package, or whose name is generic enough to collide, is marked `public` and documented, not exported.
- Why: a crowded export list stops saying which names matter, and a generic exported name collides on `using`.
  `public` still publishes the name and its docstring without putting it in every caller's namespace.
- Not enforced, reviewed by hand.

### 18. New variants arrive by dispatch

- Rule: a new variant of any component is a new type plus one or two methods, with no edit to the existing component's source; a component that still branches internally on a flag or a `Symbol` is recorded as a known deviation.
- Why: it turns "does this change respect the design?" into a reviewable criterion rather than a judgement call.
- Not enforced, reviewed by hand.

An audit against this rule found two deviations in the kit itself.

- `Template.ad::Symbol` and `Template.bench::Symbol` in `src/scaffold.jl`, read by `_ad_selected` and `_bench_selected`, gate every entry in `SCAFFOLD_TEMPLATES` through a `Symbol` switch; adding a new gating criterion means editing the struct and both selector chains.
  This is the primary deviation, and the mirror image of `ad_harness.jl`'s `ADRegistry`, which is duck-typed and method-based and stands as the worked example of the pattern this rule asks for.
- About eight private content generators in `src/scaffold.jl`, including the tutorial, benchmark and docs-dependency helpers, open with `ad || return ""` or `benchmarks || return ""`.
  This is a weaker deviation: real flag branching, but each function gates one fixed on/off feature rather than an extension point.

Not deviations: `_resolve_docs_subdomain` already dispatches on type rather than branching on a flag; `benchmarks.jl`'s `status::Symbol` is a closed three-state tag, not an extension point; `quality.jl`'s `expr.head in (...)` branches on someone else's API (Julia's own AST) rather than this package's; and an ordinary `::Bool` keyword option is not a deviation on its own.

### 19. Package hygiene has one implementation

- Rule: this kit is the single implementation of the shared checks and templates; a package that needs to differ does so through its package-owned `qa_config.jl` and docs config, not by forking a managed file.
- Why: a forked copy drifts, and the drift is invisible until the two disagree.
- Enforced by template sync, which rewrites every managed file on `update` (see [Infrastructure and template sync](@ref infrastructure)); a check reimplemented outside a managed file is not enforced, reviewed by hand.

### 20. Named options are validated where they enter

- Rule: a value passed by name is checked at the point of entry and rejected there rather than propagated.
- Why: a bad option that propagates surfaces as a confusing failure far from its cause.
- Not enforced; automated fuzz enforcement is proposed but not yet built.

### 21. Composed objects are conformant and queryable

- Rule: a composition agrees with itself (sampling matches density, leaf protocols are complete) or fails loudly, and can report how it will be evaluated with no silent fallback.
- Why: a composition that degrades quietly gives an answer that is trusted and wrong.
- Not enforced; the per-package checks are being added across the ecosystem over time.

### 22. Interfaces are duck-typed, not type-constrained

- Rule: a component asks for the methods it calls (e.g. `rand` and `logpdf` for "a distribution"), not a concrete type or a package's type hierarchy.
  The required methods are documented, typically in an `interfaces.jl`, with a conformance check a new implementation can run against itself.
  That latitude stops at performance: call sites stay type-stable regardless of which conforming type is passed in.
- Why: constraining to a concrete type locks out anything that satisfies the same contract another way; asking for the methods keeps the interface open without paying for it in dynamic dispatch.
- Not enforced, reviewed by hand.
