<!--
Sync Impact Report
==================
Current version: 2.0.0 (ratified 2026-12-04, last amended 2026-12-04)

Version change: 1.0.0 → 2.0.0 (MAJOR)

Rationale: Principle II's minimum supported Emacs version is raised from 28.1 to
29.1. This narrows a stated compatibility guarantee, so Governance classifies it
as a redefinition of a principle and a breaking change.

Modified principles:
  - II. Compatibility — minimum supported Emacs version 28.1 → 29.1.

Added sections: none
Removed sections: none

Propagation:
  ✅ .specify/templates/plan-template.md      (technical context + gate)
  ✅ .specify/templates/tasks-template.md     (package header requirement)
  ✅ .specify/templates/spec-template.md      (requirement compatibility note)
  ✅ .specify/templates/checklist-template.md (compliance checklist item)
  ✅ specs/001-lossless-docx-editing/spec.md  (FR-025 and assumptions)

Deferred: README.md, CHANGELOG.md, and the test harness are still absent
(Principles VII, VIII, and IV).

History
-------
1.0.0 — Initial ratification (2026-12-04)
  Added: Core Principles I–VIII, Development Workflow, Quality Gates, Governance.
  Templates updated: plan, spec, tasks, checklist.

Follow-up TODOs: none. No bracket tokens remain.

Assumptions recorded (confirm or amend on first implementation plan):
  - Minimum supported Emacs version: 29.1.
  - Package namespace prefix: `docx-` (private: `docx--`).
  - MELPA publication is intended, so MELPA header and recipe rules apply.
-->

# emacs-docx Constitution

## Core Principles

### I. Idiomatic Emacs Lisp

All implementation code MUST follow established Emacs Lisp conventions and MUST
read like the surrounding standard library, not like a translated program.

- Every file MUST declare `lexical-binding: t` in its file-local variables and
  MUST be loaded with lexical binding in effect.
- Public symbols MUST use the project namespace prefix `docx-`; private symbols
  MUST use `docx--`. No unprefixed public symbols may be introduced.
- `cl-lib` MUST be used in preference to the obsolete `cl` compatibility
  library, and `cl-lib` functions MUST be called with their `cl-` prefix.
- Standard Emacs facilities MUST be preferred over hand-written equivalents
  (for example `seq`, `map`, `rx`, `subr-x`, `json-parse-buffer`, `xml-parse-region`).
- New dependencies MUST be justified in the implementing feature plan. A
  dependency is unnecessary if the same result is reachable with a built-in
  facility at comparable clarity.
- Code MUST byte-compile with zero warnings. Code SHOULD pass `package-lint`
  and `checkdoc` with zero errors.
- Dynamic binding of undeclared free variables, `eval` of constructed code, and
  advice on other packages' functions are prohibited unless the plan documents
  why no supported API exists.

**Rationale**: Idiomatic code is reviewable by any Emacs maintainer, survives
upgrades of the surrounding ecosystem, and keeps the package loadable inside
restricted environments such as batch CI and sandboxed editors.

### II. Compatibility

The minimum supported Emacs version MUST be explicitly declared and enforced.

- The minimum supported version is Emacs 29.1. It MUST appear in
  `Package-Requires` and MUST be asserted at load time with a clear
  `user-error`/`display-warning` path rather than a cryptic void-function
  failure.
- Every API used MUST exist in Emacs 29.1. When a newer API materially improves
  the feature, the code MUST provide a `(fboundp ...)`/`(boundp ...)` fallback
  or avoid the API entirely.
- Platform-specific behavior MUST be isolated in dedicated functions or
  modules. Path handling, subprocess invocation, archive/zip access, and
  newline conventions MUST NOT leak into general logic.
- The package SHOULD work on GNU/Linux, macOS, and Windows. Any platform
  intentionally unsupported MUST be named in the README and in the plan.
- Optional integrations MUST be soft dependencies loaded lazily and guarded;
  they MUST NOT be required at load time.

**Rationale**: Emacs installations are long-lived and pinned by distributions
and enterprises. Silent reliance on a newer API turns a working package into an
unexplained failure for the user least able to diagnose it.

### III. Modularity and Maintainability

Each module MUST have one clearly defined responsibility and a stable boundary.

- File names MUST map to their responsibility and carry the `docx-` prefix.
- Functions SHOULD be small and single-purpose; a function that both parses and
  renders, or both computes and displays, MUST be split.
- Internal implementation details MUST remain private (`docx--`). Public APIs
  MUST be deliberate, documented, and listed in the README.
- Breaking changes to a public API MUST be documented in `CHANGELOG.md` and
  accompanied by the appropriate semantic version bump.
- Global state MUST be avoided. Prefer lexical closures, buffer-local
  variables, and explicit state objects passed as arguments.
- Components SHOULD compose through explicit data (plists, structs, buffers)
  rather than reaching into each other's internals.

**Rationale**: A DOCX pipeline spans parsing, structure editing, packaging, and
rendering. Without enforced boundaries those concerns collapse into one
unmaintainable file that cannot be tested in isolation.

### IV. Test-Driven Development (NON-NEGOTIABLE)

Every behavior change is preceded by a test that would fail without it.

- All core functionality MUST have automated ERT tests.
- Every bug fix MUST include a regression test that fails before the fix and
  passes after it.
- Tests MUST be deterministic and isolated: no network access, no reliance on
  wall-clock time or randomness, no dependence on ambient user state.
- Tests MUST NOT read or modify the user's Emacs configuration. Tests MUST bind
  or rebind `user-emacs-directory`, `custom-file`, and any cache path to a
  temporary directory.
- Filesystem fixtures MUST be created in temporary directories and removed with
  guaranteed cleanup (`unwind-protect`, `ert-with-temp-directory`, or an
  equivalent `ert` fixture).
- External dependencies SHOULD be mocked or stubbed where a real invocation
  would be slow, nondeterministic, or unavailable.
- Tests MUST run in Emacs batch mode, for example
  `emacs -Q --batch -L . -l test/docx-test.el -f ert-run-tests-batch-and-exit`.
- The full suite MUST pass before any merge. CI SHOULD run the suite against
  every supported Emacs version.

**Rationale**: Emacs packages are distributed as source and exercised in
configurations the author never sees. Only a deterministic batch suite makes a
refactor or a compatibility claim verifiable.

### V. Performance and Responsiveness

Interactive commands MUST remain responsive; long work MUST be interruptible or
asynchronous.

- No interactive command may block the UI without progress feedback. Work
  exceeding roughly 100 ms SHOULD report progress via `progress-reporter` or
  `message`, and SHOULD remain interruptible with `C-g`.
- Long-running operations (archive extraction, large document conversion,
  subprocess calls) SHOULD use asynchronous mechanisms (process sentinels,
  timers, or a separate Emacs process) where practical. Cooperative threads may
  be used only when their limitations are documented.
- Buffers MUST NOT be rescanned repeatedly for the same information; parse once
  and cache, with explicit and documented invalidation.
- Load time MUST stay minimal: no heavy work at load, and optional features MUST
  be autoloaded or lazily required.
- Performance-sensitive operations SHOULD be benchmarked with `benchmark-run`
  or `elp`, and optimization MUST be justified by a measurement recorded in the
  plan or pull request.

**Rationale**: Users judge an editor by whether it stops responding. A correct
command that freezes the UI for several seconds reads as a bug.

### VI. User Experience and Customization

User-facing behavior MUST be discoverable, configurable, and non-intrusive.

- Every user configuration point MUST be a `defcustom` with `:type`, `:group`,
  a docstring describing valid values, and `:safe` where appropriate.
- All customization options MUST belong to an appropriate customization group,
  rooted at `docx`.
- User-facing commands MUST be `interactive` and MUST behave correctly when
  called from Lisp (`called-interactively-p` where behavior differs).
- Interactive commands SHOULD provide meaningful feedback on start, progress,
  and completion, including a summary of what changed.
- Errors MUST be actionable. User mistakes MUST signal `user-error` with text
  naming the problem and the remedy; internal failures MUST signal `error` with
  enough context to report a bug.
- The package MUST respect existing user configuration: it MUST NOT `setq` a
  user option, MUST NOT bind global keys outside its own modes, and MUST NOT
  modify global settings such as `default-directory`, `kill-ring`, or
  `buffer-file-coding-system` as a side effect.
- Entry points SHOULD be provided through documented minor or major modes and
  explicit setup snippets, not through load-time side effects.

**Rationale**: An Emacs package is a guest in a configuration the user has spent
years building. Silent global changes and unconfigurable behavior are the most
common reasons a package gets removed.

### VII. Documentation

Documentation is part of the implementation and MUST ship with it.

- Every public function, macro, variable, and `defcustom` MUST have a docstring
  that satisfies `checkdoc`.
- Every file MUST open with a `;;; Commentary:` section explaining its role and
  every file MUST close with the standard `;;; file.el ends here` marker.
- `README.md` MUST document installation, configuration, and basic usage.
- Every configuration example MUST be valid Emacs Lisp that the author has
  evaluated.
- All user-visible behavior changes MUST be documented in `CHANGELOG.md`.
- Documentation MUST remain synchronized with the implementation; a change that
  invalidates a documented example is incomplete until the example is updated.

**Rationale**: Emacs users read docstrings and READMEs before they read source.
Stale documentation is worse than none because it is trusted.

### VIII. Package Distribution

The package MUST be installable and releasable through standard Emacs tooling.

- The main file MUST carry a complete package header: `;;; docx.el --- summary`,
  `Author`, `Version`, `Package-Requires`, `Keywords`, and `URL`.
- Dependencies MUST be declared explicitly in `Package-Requires`. Implicit
  dependencies are a defect.
- The package SHOULD be compatible with `package.el` and MUST load correctly
  when installed through it.
- MELPA publication is intended, so MELPA header and recipe requirements MUST
  be followed: no unversioned dependencies, no packaging of generated files,
  and a resolvable upstream recipe.
- Releases MUST use semantic versioning in `MAJOR.MINOR.PATCH` form, tagged in
  Git, and the `Version` header MUST match the tag.
- Every release MUST include a corresponding `CHANGELOG.md` entry describing
  added, changed, fixed, and removed behavior.

**Rationale**: Distribution metadata is what makes a package installable for
strangers. An undeclared dependency or a version header that disagrees with the
tag turns installation into manual archaeology.

## Development Workflow

Every feature MUST proceed through these steps, in order:

1. Define the feature requirements before writing implementation code.
2. Identify the affected modules and every public API that changes.
3. Write or update the ERT tests that express the new behavior, and confirm
   they fail for the expected reason.
4. Implement the smallest maintainable solution that makes the tests pass.
5. Run the automated test suite in batch mode.
6. Byte-compile all files and run `package-lint` and `checkdoc`; resolve every
   warning rather than suppressing it.
7. Update the README, docstrings, and `CHANGELOG.md`.
8. Review compatibility against the minimum Emacs version and the performance
   implications of the change.

Steps 1 through 3 MUST NOT be skipped, and a step MAY NOT be considered
complete while its output contradicts a later step.

## Quality Gates

Before a feature is considered complete, all of the following MUST hold:

- All ERT tests pass in batch mode, including any new regression test.
- Byte-compilation produces no warnings, with `lexical-binding` enabled.
- `checkdoc` and `package-lint` report no errors.
- Every new or changed public API has a docstring and a README mention.
- Every new configuration option is a `defcustom` in the `docx` group.
- Existing functionality remains compatible, or the break is documented and
  versioned.
- No unnecessary dependency was introduced.
- The change complies with every principle in this constitution.

A gate that cannot be met MUST be recorded as an explicit, justified exception
in the feature plan rather than worked around silently.

## Governance

This constitution supersedes conflicting local habits, prior conventions, and
ad hoc instructions for this repository.

- Every feature specification and implementation plan MUST be checked against
  these principles, and the plan's Constitution Check section MUST record the
  result of that check.
- Amendments MUST be proposed in writing, reviewed before adoption, and applied
  together with the template and documentation updates they require.
- Constitutional changes MUST follow semantic versioning:
  - MAJOR: a principle is removed, redefined, or made backward incompatible.
  - MINOR: a principle or section is added, or guidance is materially expanded.
  - PATCH: clarifications, wording fixes, and other non-semantic corrections.
- Exceptions MUST be explicitly documented and justified, with a stated scope
  and, where applicable, a plan to remove the exception.
- Compliance MUST be verified during review. A reviewer MAY block a change that
  violates a principle without a recorded exception.

**Version**: 2.0.0 | **Ratified**: 2026-12-04 | **Last Amended**: 2026-12-04
