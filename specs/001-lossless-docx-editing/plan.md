# Implementation Plan: Lossless DOCX Editing in Emacs

**Branch**: `001-lossless-docx-editing` | **Date**: 2026-12-04 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `specs/001-lossless-docx-editing/spec.md`, plus the
architecture directive supplied for this planning cycle (preserve-first layering, immutable
original data, minimal serialization, explicit edit authorization, fail-closed commit, MVP
limited to simple text nodes).

## Summary

Build `docx.el`, an Emacs package that opens a DOCX as a ZIP package, discovers its OOXML
parts and relationships, and projects editable text into a buffer **without ever
re-serializing untouched XML**. The original archive bytes are held immutable for the whole
session. Edits are recorded as authorized byte-range splices against specific parts; a save
reconstructs a candidate archive by copying every untouched entry verbatim and re-emitting
only the edited parts, then runs ZIP, package, and preservation validation before atomically
replacing the original. If any check cannot be completed or fails, nothing is committed and
the original stays intact.

The MVP edits text inside simple `w:t` nodes of ordinary `w:p` paragraphs. Everything else —
tables, fields, tracked changes, content controls, drawings, comments — is discovered,
preserved, and made read-only. No document conversion is used at any point.

## Technical Context

**Language/Version**: Emacs Lisp with `lexical-binding: t`; minimum supported Emacs 29.1,
declared in `Package-Requires` and asserted at load time.

**Primary Dependencies**: None at runtime. Emacs built-ins used:
`cl-lib`, `seq`, `subr-x`, `json` (`json-serialize`/`json-parse-string`), `zlib`
(`zlib-decompress-region`), `secure-hash`, `rx`, `thingatpt`.

Not used, and why:

- `zip-archive` is **not bundled** with Emacs (verified absent in the local 31.1 build), so
  it would become an external dependency. ZIP reading and writing are implemented in
  `docx-zip.el`.
- `libxml-parse-region` is **not compiled in** in the local build and, when present, discards
  source spans, attribute spelling, and self-closing style. A purpose-built
  span-annotated parser in `docx-xml.el` is required for FR-008.
- `arc-mode` delegates to external `unzip`/`zip`; using it would add a process dependency.

**Storage**: Component bytes are held in memory (immutable strings) for the open session.
A per-document workspace under `temporary-file-directory` holds the recovery manifest and
large binary parts spilled to disk. The candidate archive is staged in the **target file's
own directory** so the commit is a single `rename(2)`.

**Testing**: ERT in batch mode:
`emacs -Q --batch -L . -l test/docx-test.el -f ert-run-tests-batch-and-exit`.
CI matrix: Emacs 29.1 (floor), 30.2, and the current release. Failure injection via
`cl-letf` on `write-region`, `rename-file`, `delete-file`, and the internal splice hook.

**Target Platform**: GNU/Linux, macOS, Windows. Platform-specific behavior is confined to
`docx-save--replace-file` (atomic rename) and `docx-zip--validate-entry-name`
(path legality). Everything else is portable Emacs Lisp.

**Performance Goals**: Open a 50-page document (≤50 MB archive, ~100k paragraphs)
in ≤2 s on the documented reference configuration (8 GB RAM, 2020-or-newer
laptop-class CPU); no interactive command blocks the UI for >100 ms without
progress feedback; save a single-paragraph edit in <1 s excluding full
validation, which reports progress.

**Constraints**: No network access; no *required* external binaries (the optional
`unzip -p` inflate fallback runs only when the built-in zlib probe fails, and its
absence never blocks opening); ZIP64 archives are rejected because the 50 MB
envelope never requires them; interruptible with `C-g`; byte-compiles
warning-free; `checkdoc` and `package-lint` clean; all preservation checks
verifiable rather than assumed.

**Scale/Scope**: 10 source modules, 6 interactive commands, 32 functional requirements,
4 prioritized user journeys, and a test suite covering open, edit, save, validate, and
failure recovery.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- [x] **I. Idiomatic Emacs Lisp**: every file uses `lexical-binding: t`; public symbols use
      `docx-`, private use `docx--`; `cl-lib` throughout; no new dependency; the design
      targets zero byte-compile warnings. Custom ZIP and XML code is justified in
      `research.md` (D1, D5): no bundled, dependency-free alternative preserves source bytes,
      which the lossless guarantee requires.
- [x] **II. Compatibility**: floor is Emacs 29.1 and is asserted at load. The one API with
      version-sensitive behavior (`zlib-decompress-region`'s `ALLOW-PARTIAL`) has an
      explicit capability probe and an external-`unzip` fallback behind the same interface.
      Platform code is isolated in two modules.
- [x] **III. Modularity**: one module per responsibility, mapped explicitly in
      *Architecture* below; no global mutable state; sessions are structs passed explicitly.
      Public API is a small, documented surface listed in `contracts/elisp-api.md`.
- [x] **IV. Test-Driven Development**: every FR maps to at least one ERT assertion; fixture
      documents are generated at test time, not committed binaries; preservation tests
      compare uncompressed bytes; failure-injection tests cover FR-030.
- [x] **V. Performance**: open/save are bounded by explicit limits; validation reports
      progress; parsing is single-pass; no re-serialization of untouched XML (which is also
      the fastest path).
- [x] **VI. User Experience**: all options are `defcustom`s in the `docx` group; commands
      are interactive; `user-error` for user mistakes; no global settings or keys changed.
- [x] **VII. Documentation**: plan, README, docstrings, and CHANGELOG entries are part of the
      task list; every module carries a `;;; Commentary:`.
- [x] **VIII. Package Distribution**: package header, `Package-Requires ((emacs "29.1"))`,
      SemVer, and a CHANGELOG entry per release are planned.

No violations. Complexity Tracking is empty.

## Architecture

The system is eight preservation-oriented layers plus a UI layer. Data flows one way; each
layer may refuse, but none may repair silently.

```text
  file
   │
   ▼
[1] docx-zip ── entries, raw deflate, CRC, safety limits
   │
   ▼
[2] docx-package ── content types, parts, relationship graph
   │
   ├──────────────► immutable original bytes (per part)
   ▼
[3] docx-xml ── span-annotated tree, namespace scope, splice engine
   │
   ▼
[4] docx-project ── buffer text ↔ (part, node) segments, protected ranges
   │
   ▼
[5] docx-edit ── authorized operations, dirty set, undo log
   │
   ▼
[6] docx-build ── candidate archive (copy untouched entries verbatim)
   │
   ▼
[7] docx-validate ── ZIP / package / preservation checks
   │
   ▼
[8] docx-save ── fingerprint check, atomic commit, recovery on failure
   │
   ▼
   file (unchanged unless every check passes)
```

### Module responsibilities

| # | Module | Responsibility | Must not |
|---|--------|----------------|----------|
| 1 | `docx-zip.el` | Read central directory, expose entry metadata, decompress `stored`/`deflate` entries, enforce zip-bomb and path limits, emit entries for reconstruction | Touch the source file; trust entry sizes or names |
| 2 | `docx-package.el` | Parse `[Content_Types].xml` and `_rels/*.rels`; build part and relationship tables; locate the main document part; classify parts as XML, binary, macro, unsupported | Assume fixed part names or ordering; drop unknown parts |
| 3 | `docx-xml.el` | Parse a component into a span-annotated tree; resolve namespace prefixes in scope; verify well-formedness; apply a splice list to the original string | Normalize, pretty-print, reorder attributes, or re-serialize untouched regions |
| 4 | `docx-project.el` | Build the editable projection: text segments, paragraph boundaries, run attribution, protected ranges, buffer↔source map | Flatten runs or lose whitespace semantics |
| 5 | `docx-edit.el` | Authorize and record operations; maintain the modified-part set and undo log; reject edits outside declared spans | Apply an operation that spans an unauthorized region or crosses a protected boundary |
| 6 | `docx-build.el` | Build the candidate: copy untouched entries' compressed bytes and metadata verbatim; re-emit only modified parts | Recompress or reorder untouched entries; renumber parts |
| 7 | `docx-validate.el` | Run ZIP, package, and preservation checks; produce a pass/fail/skipped report | Downgrade a failed check to a warning; treat "cannot verify" as pass |
| 8 | `docx-save.el` | Compare fingerprints, stage the candidate, validate, atomically replace, manage the workspace and recovery manifest | Overwrite the source before validation; delete recovery data after a failure |
| — | `docx-mode.el` | Major mode, font-lock for protected ranges, commands, inspectors, error presentation | Change global keymaps or settings |
| — | `docx.el` | Package header, customization group, autoloads, public entry points, error hierarchy | Contain parsing or save logic |

### Preservation invariants

These are enforced in code and asserted in tests. A candidate that violates any of them is
never committed.

- **I1 — Immutable source**: the bytes read at open are never mutated. All transformation
  happens on copies; the original string is retained for the session lifetime.
- **I2 — Authorized spans only**: every modification names a part and a byte range that lies
  wholly inside an authorized editable region. The splice engine rejects anything else,
  including overlapping or out-of-order operations.
- **I3 — Verbatim untouched entries**: unmodified ZIP entries are re-emitted from their
  original local header and compressed payload, so uncompressed bytes, compression method,
  timestamps, and external attributes survive.
- **I4 — No gratuitous serialization**: parts are serialized only if they have at least one
  accepted operation. A session with no operations performs no write at all.
- **I5 — Fail closed**: any error, unverifiable invariant, or interrupted step leaves the
  original file untouched and the workspace recoverable.

### Open flow

1. `docx-save--fingerprint` records size, mtime, and SHA-256 of the source.
2. `docx-zip-open` validates the end-of-central-directory record, entry count, total
   declared size, and compression ratio against `defcustom` limits; rejects absolute,
   `..`-containing, backslash-containing, drive-letter, and symlink entries.
3. `docx-package-load` reads `[Content_Types].xml`, every `.rels`, the main document part,
   and records unknown parts as opaque.
4. `docx-xml-parse` parses only the parts the MVP needs (`word/document.xml` plus any part
   referenced as the main document); all other XML stays as bytes and is preserved as-is.
   If the main part cannot be parsed, the session opens **read-only** with a component
   inventory and the parse error recorded as the blocking reason; it never falls back to
   rewriting or approximating.
5. `docx-project-build` walks `w:body`, extracts paragraphs, and records, for each text run,
   the node's byte span, the run span, and whether the paragraph is editable. It enforces
   `docx-max-paragraphs` and reports progress for large documents.
6. `docx-mode` displays the projection read-only except for authorized text ranges, with
   protected ranges carrying a face and a `help-echo` reason. In a blocked session it displays
   the component inventory instead.

Opening never writes to disk.

### Edit flow

1. A buffer change is translated to one or more candidate operations against the projection
   map. If the change touches a protected or unmapped range, the command signals
   `docx-protected-region` and reverts the change.
2. Cross-run edits follow the clarified rule: inserted text is attributed to the run where
   the edit begins; deletion removes characters from their own runs; an edit that would
   merge differently formatted runs is refused rather than flattened.
3. `docx-edit-authorize` checks that every operation lies within one authorized text-node
   span of one part, then appends it to the session log and marks the part dirty.
4. Operations are kept as an append-only log against original offsets, so undo is a log
   truncation, not a re-parse.

### Save flow

1. Recompute the source fingerprint; if it differs, stop and offer reload / save-to-new-file
   / explicit overwrite.
2. If no operations exist, report "no changes" and do not write.
3. `docx-build-candidate`: for each entry, copy the original local header and compressed
   payload verbatim unless its part is dirty; for dirty parts, serialize the original string
   with only the accepted splices applied, then emit as a `stored` entry with a computed
   CRC-32.
4. Validate, in order: ZIP structure and CRCs; package structure (`[Content_Types].xml`
   coverage, required parts, relationship targets, well-formedness of dirty parts);
   preservation (name set, uncompressed bytes of every untouched part, relationship set,
   no added-or-removed parts).
5. Only if every check passes: set the candidate's file mode from the source, `rename-file`
   with replace semantics, refresh the session fingerprint, clear the operation log, and
   remove the workspace.
6. On any failure: keep the workspace and manifest, leave the original untouched, signal an
   actionable error, and leave the buffer dirty.

## Project Structure

### Documentation (this feature)

```text
specs/001-lossless-docx-editing/
├── plan.md              # This file
├── spec.md              # Feature specification
├── research.md          # Phase 0 decisions and evidence
├── data-model.md        # Structs, validation rules, state machine
├── quickstart.md        # Install, edit, save, inspect, recover
├── contracts/
│   ├── elisp-api.md     # Public functions, options, errors, invariants
│   └── file-contract.md # What a committed DOCX must satisfy
├── checklists/
│   └── requirements.md
└── tasks.md             # Phase 2 output (/speckit.tasks — not created here)
```

### Source Code (repository root)

```text
docx.el                 # package header, customization, public entry points
docx-zip.el             # [1] archive inspection and emission
docx-package.el         # [2] content types, parts, relationship graph
docx-xml.el             # [3] span-annotated XML parser and splice engine
docx-project.el         # [4] editable text projection and buffer/source map
docx-edit.el            # [5] authorized operations and dirty tracking
docx-build.el           # [6] candidate reconstruction
docx-validate.el        # [7] ZIP, package, and preservation validation
docx-save.el            # [8] workspace, transactional commit, fingerprint, recovery
docx-mode.el            # major mode, commands, inspectors
test/
├── docx-test-helper.el   # independent fixture writer, temp dirs, offline deflate blobs
├── docx-test.el          # suite loader
├── docx-zip-test.el
├── docx-xml-test.el
├── docx-package-test.el
├── docx-project-test.el
├── docx-mode-test.el
├── docx-edit-test.el
├── docx-build-test.el
├── docx-validate-test.el
├── docx-save-test.el
├── docx-refusal-test.el
├── docx-integration-test.el
├── docx-failure-test.el
├── docx-bench.el
└── fixtures/
    └── generate.el       # builds fixture .docx files at test time
.github/workflows/ci.yml  # Emacs x OS matrix
.gitignore
Makefile                # test, compile, lint, checkdoc, fixtures
README.md
CHANGELOG.md
```

**Structure Decision**: A flat multi-file Emacs package at the repository root, matching the
Emacs convention that the main file is named after the package. Each of the eight mandated
responsibilities maps to exactly one `docx-*.el` file so that a reviewer can verify
separation by file, and so each layer can be tested in isolation. Each source module has a
matching test file, supplemented by shared helper, mode, refusal, and benchmark files;
cross-layer behavior lives in `docx-integration-test.el` and injected failures in
`docx-failure-test.el`.

## Risks and Mitigations

| Risk | Impact | Mitigation |
|------|--------|------------|
| Pure-Elisp inflate via a synthesized zlib wrapper misbehaves on some build | Documents cannot be opened | Capability probe at load compares inflated size with the entry's declared usize; on mismatch or error, fall back to `unzip -p` if present, otherwise refuse the document with an actionable message |
| Elisp CRC-32 over a large dirty part is slow | Save feels blocked | Table-driven CRC with progress reporting; measured by T068/T112 during implementation; hard limit on dirty-part size for the MVP |
| XML parser accepts malformed input or mis-resolves namespaces | Wrong spans, corruption | Well-formedness gate before any edit; parser tested against strict and transitional fixtures; refuse on any parse error |
| `rename-file` is not atomic on a given filesystem or OS | Partial overwrite | Same-directory staging; verify the candidate is complete and fsync-adjacent before rename; if rename fails, refuse and keep the original and workspace |
| Run attribution surprises users | Formatting applied to unexpected characters | Clarified rule implemented explicitly and covered by scenario tests |
| External change race between fingerprint check and rename | Lost update | Re-check the fingerprint immediately before rename; refuse on mismatch |
| OOXML variants (strict, LibreOffice) use different namespaces | Parts misclassified | Match on namespace URI plus local name, supporting both transitional and strict URIs; fixtures from both producers |

## Complexity Tracking

> **Fill ONLY if Constitution Check has violations that must be justified**

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| — | — | — |
