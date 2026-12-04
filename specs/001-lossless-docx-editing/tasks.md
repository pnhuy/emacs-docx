---
description: "Task list for lossless DOCX editing in Emacs"
---

# Tasks: Lossless DOCX Editing in Emacs

**Input**: Design documents from `specs/001-lossless-docx-editing/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/

**Tests**: MANDATORY. FR-027 through FR-030 require ERT coverage of every core path, and the
project constitution makes TDD non-negotiable. Test tasks below are not optional; write them
first and confirm they fail for the expected reason.

**Organization**: Tasks are grouped by user story so each story is independently
implementable and testable.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (US1–US4)
- Every task names the exact file it touches

## Path Conventions

- Source files at repository root: `docx.el`, `docx-<module>.el`
- Tests in `test/`, fixtures generated at test time by `test/fixtures/generate.el`
- Test suite entry point: `test/docx-test.el`

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Repository skeleton, build tooling, and an independent fixture generator.

- [X] T001 Create the source and test layout at repository root: `test/` and `test/fixtures/`, with `.gitkeep` placeholders
- [X] T002 Write the package skeleton in `docx.el`: `;;; docx.el --- Lossless DOCX editing`, `lexical-binding: t`, `;;; Commentary:`, `Package-Requires: ((emacs "29.1"))`, `Version: 0.1.0`, `Keywords`, `URL`, `;;; Code:`, `(provide 'docx)`, `;;; docx.el ends here`
- [X] T003 Write `Makefile` with `EMACS ?= emacs`, `BATCH = $(EMACS) -Q --batch -L .`, targets `test`, `compile`, `lint`, `checkdoc`, `fixtures`, `clean`, and a comment naming `package-lint` as the only dev-time dependency
- [X] T004 Add `.gitignore` for `*.elc`, `test/fixtures/*.docx`, and `test/fixtures/generated/`
- [X] T005 Add `.github/workflows/ci.yml` running `make compile test lint` on an Emacs × OS matrix: Emacs 29.1, 30.2, and latest, each on ubuntu-latest, macos-latest, and windows-latest. Windows runs the full functional suite but excludes the benchmark job.
- [X] T006 Write `test/docx-test-helper.el` with: an **independent** stored-only ZIP writer, a bitwise CRC-32 (no lookup table), a `docx-test-with-temp-dir` macro, a `docx-test-build-docx` assembler, and **precomputed raw-deflate blobs stored as hex constants** (empty, short ASCII, multi-kilobyte, highly repetitive) documented with how they were produced offline
- [X] T007 Write `test/fixtures/generate.el` producing fixture variants in a temp directory: minimal document, unknown/extension parts, extra media and binary parts, LibreOffice-style part ordering, strict-namespace document, and documents containing each protected structure
- [X] T008 Write `test/docx-test.el` as the suite loader that requires `test/docx-test-helper.el` and every `test/docx*-test.el`
- [X] T009 Write `README.md` with placeholders for install, usage, configuration, limitations, testing, and dev dependencies (`package-lint`)
- [X] T010 Write `CHANGELOG.md` with `## [Unreleased]` and Added/Changed/Fixed/Removed headings
- [X] T011 Add a minimal ERT smoke test in `test/docx-test.el` asserting `(featurep 'docx)` after load, and confirm `make test` runs it

**Checkpoint**: `make test` passes with one trivial test; fixtures can be generated without production code, including deflate members.

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Error model, customization, data structures, workspace, ZIP reading, and XML
parsing. Every user story depends on these.

**⚠️ CRITICAL**: No user story work can begin until this phase is complete.

### Error model, configuration, and workspace

- [X] T012 Define the error hierarchy in `docx.el`: `docx-error`, `docx-unsupported-document`, `docx-unsafe-archive`, `docx-parse-error`, `docx-protected-region`, `docx-validation-error`, `docx-preservation-error`, `docx-external-modification`, `docx-save-error`, each with a docstring naming its trigger
- [X] T013 Define the `docx` customization group and every option from `contracts/elisp-api.md` in `docx.el` with `:type`, `:group`, and docstring (`docx-max-archive-size`, `docx-max-total-uncompressed-size`, `docx-max-entry-size`, `docx-max-entry-count`, `docx-max-compression-ratio`, `docx-max-paragraphs`, `docx-max-dirty-part-size`, `docx-workspace-root`, `docx-keep-workspace-on-success`, `docx-confirm-external-overwrite`, `docx-protected-face`)
- [X] T014 Add the load-time version assertion and capability probe stub in `docx.el`, signalling `docx-unsupported-document` below Emacs 29.1 with an actionable message
- [X] T015 Define `docx-fingerprint` and `docx-save--fingerprint` / `docx-save--fingerprint-equal-p` in `docx-save.el` using size, mtime, and `secure-hash 'sha256`
- [X] T016 Implement workspace creation and part spilling in `docx-save.el`: a random-token directory under `docx-workspace-root`, atomic spill/restore of large parts with `insert-file-contents-literally`, and a `spilled-parts` table
- [X] T017 Add ERT tests for the error hierarchy, option defaults, workspace cleanup, and spill/restore round-trip in `test/docx-save-test.el`

### ZIP reading (`docx-zip.el`)

- [X] T018 Define `docx-entry` and `docx-archive` structs in `docx-zip.el` exactly as specified in `data-model.md`
- [X] T019 Implement end-of-central-directory discovery and parsing in `docx-zip.el`, rejecting ZIP64 and truncated archives with `docx-unsafe-archive`
- [X] T020 Implement central-directory iteration in `docx-zip.el`, building the entry hash table and preserving central-directory order in `docx-archive-order`
- [X] T021 Implement local-header parsing and raw payload extraction in `docx-zip.el` for methods 0 and 8
- [X] T022 Implement `docx-zip--inflate` and the cached capability probe `docx-zip--inflate-capable-p` in `docx-zip.el`, using the synthesized zlib header, `zlib-decompress-region` with `ALLOW-PARTIAL`, and a declared-size check
- [X] T023 Implement the optional `unzip -p` fallback path in `docx-zip--inflate` behind an executable check, used only when the probe or size check fails and never required for opening
- [X] T024 Implement the CRC-32 table and `docx-zip--crc32` in `docx-zip.el`
- [X] T025 Implement entry safety validation in `docx-zip.el`: absolute paths, `..` segments, backslashes, drive letters, symlink external attributes, encryption flag, unsupported methods, and all configured limits
- [X] T026 Write `test/docx-zip-test.el` covering EOCD parsing, truncated archives, ZIP64 rejection, entry ordering, stored extraction, unknown compression method, unsafe paths, symlinks, duplicate names, the encryption flag, and each limit
- [X] T027 Add deflate-roundtrip tests in `test/docx-zip-test.el` using the precomputed blobs from T006, asserting decompressed bytes and declared-size agreement for every payload size

### XML parsing (`docx-xml.el`)

- [X] T028 Define `docx-xml-attr`, `docx-xml-node`, and `docx-xml-document` structs in `docx-xml.el` exactly as specified in `data-model.md`
- [X] T029 Implement the tokenizer in `docx-xml.el`: start tags, end tags, self-closing tags, attributes with quoted values and spans, text, CDATA, comments, and processing instructions
- [X] T030 Implement the parser in `docx-xml.el`: element stack, absolute `start`/`end`/`content-start`/`content-end`, `parent` links, and child containment
- [X] T031 Implement namespace scoping in `docx-xml.el`: `xmlns` and `xmlns:*` declarations pushed per element and popped on exit, resolved into `namespace-uri`
- [X] T032 Implement well-formedness checks in `docx-xml.el`: tag matching, attribute quoting, duplicate attributes, unclosed elements, and byte-position error reporting
- [X] T033 Implement entity handling in `docx-xml.el`: decode only the five predefined entities and numeric references; signal `docx-parse-error` on `<!DOCTYPE` or any other entity reference
- [X] T034 Implement the splice engine `docx-xml-splice` in `docx-xml.el`: validate non-overlapping ascending spans inside the authorized region, then apply to the immutable source string
- [X] T035 Write `test/docx-xml-test.el` covering spans, attribute order, self-closing style, whitespace and CDATA preservation, namespace scope, malformed input positions, DOCTYPE rejection, entity rejection, and splice ordering/overlap rejection
- [X] T036 Add a test in `test/docx-xml-test.el` asserting that serializing a document with zero splices returns the original string byte-for-byte

### Package discovery (`docx-package.el`)

- [X] T037 Define `docx-content-type`, `docx-rel`, and `docx-package` structs in `docx-package.el` exactly as specified in `data-model.md`
- [X] T038 Implement `[Content_Types].xml` parsing in `docx-package.el` for both `Default` and `Override` declarations
- [X] T039 Implement `.rels` parsing in `docx-package.el`, resolving internal targets relative to the source part, recording external targets without resolution, and never spawning a process or network request
- [X] T040 Implement main-part resolution in `docx-package.el` using the transitional and strict officeDocument relationship types, with the documented fallback
- [X] T041 Implement part classification in `docx-package.el` into `xml`, `binary`, `media`, `macro`, and `unsupported`, deriving `main-kind` from the content type
- [X] T042 Write `test/docx-package-test.el` covering content types, missing coverage, relationship graphs, external targets, main-part resolution, strict-namespace documents, and LibreOffice-style ordering

**Checkpoint**: The package can open a DOCX into structured data, decompress every entry, spill large parts, and parse its XML without editing anything.

---

## Phase 3: User Story 1 — Open and inspect without altering the file (Priority: P1) 🎯 MVP

**Goal**: Open a DOCX, display its text, identify protected regions, enforce the scale
envelope, and prove the file is untouched on close.

**Independent Test**: Open a fixture, browse the text and component inventory, close it, and
compare SHA-256 plus every uncompressed part's bytes against a pre-open snapshot.

### Tests for User Story 1 (MANDATORY)

- [X] T043 [P] [US1] Write `test/docx-project-test.el` covering paragraph extraction, run attribution, segment offsets, and editable flags for simple paragraphs
- [X] T044 [US1] Write protected-structure detection tests in `test/docx-project-test.el` for tracked changes, fields, content controls, hyperlinks, comments, bookmarks, drawings, and nested tables
- [X] T045 [P] [US1] Write the no-op preservation test in `test/docx-integration-test.el`: open, inspect, close, and assert hash equality for both the file and every uncompressed part
- [X] T046 [P] [US1] Write `test/docx-mode-test.el` covering read-only text properties outside editable segments, protected face application, and `help-echo` reasons
- [X] T047 [P] [US1] Write `test/docx-package-test.el` security tests: an external relationship is recorded but never resolved, opening makes no network request, and no process is spawned; stub `docx-zip--inflate-capable-p` to non-nil so the optional `unzip` fallback is not exercised, and assert via `cl-letf` on `url-retrieve`, `call-process`, and `start-process`
- [X] T048 [US1] Write open-refusal tests in `test/docx-integration-test.el`: a document above `docx-max-paragraphs`, an encrypted package, a ZIP64 archive, and an unknown compression method are each refused with a specific actionable message and no partial projection

### Implementation for User Story 1

- [X] T049 [US1] Define `docx-run`, `docx-paragraph`, `docx-segment`, and `docx-projection` structs in `docx-project.el`
- [X] T050 [US1] Implement `w:body` traversal in `docx-project.el`, extracting ordinary `w:p` paragraphs and their `w:r`/`w:t` runs in document order
- [X] T051 [US1] Implement `format-key` derivation in `docx-project.el` from each run's `w:rPr` subtree, used later by the merge-refusal rule
- [X] T052 [US1] Implement protected-structure detection in `docx-project.el` per research D10, setting `editable` nil and a `protected-reason`
- [X] T053 [US1] Implement `docx-project-build` in `docx-project.el`, producing the segment list and protected buffer ranges with no gaps or overlaps, enforcing `docx-max-paragraphs`, and reporting progress for large documents
- [X] T054 [US1] Implement the session struct and `docx-open` orchestration in `docx.el`: fingerprint, `docx-zip-open`, `docx-package-load`, parse the main part, build the projection, create the workspace, and switch to `docx-mode`
- [X] T055 [US1] Add `progress-reporter` feedback to `docx-open` for extraction and projection, keeping every step interruptible with `C-g`
- [X] T056 [US1] Implement `docx-mode` in `docx-mode.el` derived from `special-mode`, with `docx-mode-map` bindings from `contracts/elisp-api.md`
- [X] T057 [US1] Implement projection rendering in `docx-mode.el`: insert text from segments, apply `read-only` text properties outside editable segments, and add `docx-protected-face` with `help-echo` to protected ranges
- [X] T058 [US1] Implement `docx-close` in `docx-mode.el` with a dirty prompt and workspace cleanup when clean
- [X] T059 [US1] Implement `docx-inspect` in `docx-mode.el` producing the read-only component inventory with name, content type, size, kind, modified state, and relationship count
- [X] T060 [US1] Wire the read-only session flag through `docx-open` so all editing commands refuse in inspection mode
- [X] T061 [US1] Make `docx-open` signal `docx-unsupported-document` for encrypted, non-ZIP, unknown-method, ZIP64, and over-limit inputs with messages naming the specific cause

**Checkpoint**: US1 is fully functional: a document opens, reads, reports its components, identifies protected regions, refuses oversized documents, and closes byte-identical.

---

## Phase 4: User Story 2 — Edit text and save without collateral change (Priority: P2)

**Goal**: Edit text in ordinary paragraphs, record authorized operations, build a candidate,
validate it, and commit atomically.

**Independent Test**: Edit one paragraph, save, verify only the expected XML differs, every
other uncompressed part is byte-identical, and all validation checks pass.

### Tests for User Story 2 (MANDATORY)

- [X] T062 [P] [US2] Write `test/docx-edit-test.el` covering operation creation, authorization bounds, overlap rejection, undo by log truncation, and dirty-part tracking
- [X] T063 [US2] Write cross-run rule tests in `test/docx-edit-test.el`: insertion attribution, deletion from owning runs, and refusal when formatting would merge
- [X] T064 [P] [US2] Write `test/docx-build-test.el` asserting untouched entries keep their compressed payload, order, and metadata, and dirty entries are stored with a correct CRC
- [X] T065 [P] [US2] Write `test/docx-validate-test.el` covering each archive, package, and preservation check, including a deliberately corrupted CRC, a dangling relationship, a missing content-type declaration, and a mutated untouched part
- [X] T066 [P] [US2] Write the end-to-end edit-and-save test in `test/docx-integration-test.el`: edit one paragraph, save, reopen, and assert text plus per-part byte equality
- [X] T067 [US2] Write the no-op save test in `test/docx-integration-test.el`: saving without edits returns `:unchanged` and leaves size, mtime, and hash untouched
- [X] T068 [P] [US2] Write the SC-011 benchmark in `test/docx-bench.el`: measure open time for a 50-page fixture and report it against the 2-second reference-configuration target. The test asserts only a generous 10-second regression ceiling on shared CI runners, so it cannot fail on runner jitter; the benchmark job is non-gating and excluded on Windows

### Implementation for User Story 2

- [X] T069 [US2] Define `docx-op` and the operation log in `docx-edit.el`, with `docx-edit-authorize` enforcing part membership, authorized span containment, and non-overlap
- [X] T070 [US2] Implement `docx-edit-after-change` in `docx-edit.el` translating a buffer modification into operations using the projection segment map, reverting the buffer change on any authorization failure
- [X] T071 [US2] Implement the cross-run attribution rule in `docx-edit.el` per research D9, comparing `format-key` values before accepting a replacement
- [X] T072 [US2] Implement undo and revert-to-original in `docx-edit.el` by truncating the log and rebuilding the projection
- [X] T073 [US2] Implement `docx-zip-write` in `docx-zip.el`: emit local headers, compressed-or-stored payloads, central directory in original order, and the EOCD, preserving untouched entries' raw payloads
- [X] T074 [US2] Implement `docx-build-candidate` in `docx-build.el`: compute the dirty set, serialize each dirty part by applying only its own operations, and assemble the emission plan
- [X] T075 [US2] Implement candidate staging in `docx-build.el`: write to `.<name>.<random>.tmp` in the target directory with `coding-system-for-write 'binary`, `inhibit-eol-conversion`, and the source file mode
- [X] T076 [US2] Implement the archive validation tier in `docx-validate.el`: EOCD integrity, offsets, duplicate names, CRCs of emitted entries, and safety limits
- [X] T077 [US2] Implement the package validation tier in `docx-validate.el`: content-type coverage, relationship parsing and target resolution, main-part presence, and well-formedness of dirty parts
- [X] T078 [US2] Implement the preservation validation tier in `docx-validate.el`: equal name sets, byte equality for unmodified parts, unchanged relationship and content-type declarations
- [X] T079 [US2] Implement `docx-validation-report` assembly and `docx-validation-report-summary` in `docx-validate.el`, treating `skipped` as blocking and never downgrading failures
- [X] T080 [US2] Implement `docx-validate` in `docx-validate.el` as the non-committing build-and-check command: display the report in a read-only `*docx-validation*` buffer and echo the one-line summary
- [X] T081 [US2] Implement `docx-save` orchestration in `docx-save.el`: no-op short circuit, candidate build, validation gate with progress reporting, pre-rename fingerprint check, mode copy, rename, and session cleanup
- [X] T082 [US2] Implement `docx-save-as` in `docx-save.el` with overwrite confirmation and session rebinding on success
- [X] T083 [US2] Wire `C-c C-s`, `C-c C-w`, and `C-c C-v` to the save and validate commands in `docx-mode-map`

**Checkpoint**: US2 delivers the full round trip: a text edit produces a valid file with every other part unchanged, within the documented time budget.

---

## Phase 5: User Story 3 — Refuse unsafe edits instead of risking corruption (Priority: P3)

**Goal**: Every unsafe edit is refused with an actionable message, unsupported or malformed
documents stay readable in inspection mode, and unknown parts survive edits.

**Independent Test**: Attempt edits inside each protected structure category and against an
unsupported or malformed document, verifying refusal, unchanged buffer, and unchanged file.

### Tests for User Story 3 (MANDATORY)

- [X] T084 [P] [US3] Write `test/docx-refusal-test.el` covering an edit attempt in each protected structure, asserting `docx-protected-region`, an unchanged buffer, and an unchanged operation log
- [X] T085 [P] [US3] Write unknown-component survival tests in `test/docx-integration-test.el`: edit a supported paragraph in a document with custom XML, charts, media, and an unrecognized extension, then assert each survives byte-identically
- [X] T086 [US3] Write read-only fallback tests in `test/docx-refusal-test.el`: documents that cannot be safely edited open for inspection and no command can write them
- [X] T087 [US3] Write the malformed-main-part test in `test/docx-refusal-test.el`: opening yields a read-only session with the component inventory, no text projection, and `docx-save` refuses
- [X] T088 [P] [US3] Write fail-closed tests in `test/docx-validate-test.el` asserting that a `skipped` check blocks the commit exactly like a failure

### Implementation for User Story 3

- [X] T089 [US3] Extend `docx-edit-after-change` in `docx-edit.el` to signal `docx-protected-region` with the structure name and paragraph id, and to restore the buffer text
- [X] T090 [US3] Implement command guards in `docx-mode.el` that refuse editing commands when the session is read-only or the point is on a protected range, with a `user-error` reason
- [X] T091 [US3] Implement the unsupported-document path in `docx.el`: open for inspection with `read-only` set, and ensure `docx-save` refuses with `docx-unsupported-document`
- [X] T092 [US3] Implement the malformed-main-part path in `docx.el`: record the parse error as the session's blocking reason, display `docx-inspect`, and refuse all edits and saves without signalling on open
- [X] T093 [US3] Add `help-echo` and documentation strings to protected ranges in `docx-mode.el` explaining why each structure is read-only
- [X] T094 [US3] Ensure unknown parts are never parsed, serialized, or reclassified in `docx-package.el` and `docx-build.el`, and add a defensive assertion that the dirty set only contains XML parts the MVP understands

**Checkpoint**: US3 makes the safety promise enforceable: nothing unsafe can be edited or written, and unprojectable documents remain inspectable.

---

## Phase 6: User Story 4 — Recover from failed saves and external changes (Priority: P4)

**Goal**: Detect external changes, refuse to clobber them, and keep work recoverable across
every failure mode.

**Independent Test**: Inject external modification, write failure, and rename failure; verify
the original is intact, the operation log survives, and no success is reported.

### Tests for User Story 4 (MANDATORY)

- [X] T095 [P] [US4] Write `test/docx-failure-test.el` injecting failures at write, validation, and rename via `cl-letf`, and simulating unexpected process termination by running a save in a child `emacs -Q --batch` process killed after the manifest is written; assert the source hash is unchanged, no success is signalled, and `docx-recover` restores the operation log
- [X] T096 [P] [US4] Write external-modification tests in `test/docx-save-test.el`: touch, rewrite, and delete the source behind the session, asserting `docx-external-modification` before any write
- [X] T097 [US4] Write recovery tests in `test/docx-save-test.el`: manifest contents, `docx-list-recovery`, `docx-recover` reapplying the log, and `docx-discard-recovery`
- [X] T098 [US4] Write a workspace-lifecycle test asserting removal on success, retention on failure, and correct handling of spilled parts

### Implementation for User Story 4

- [X] T099 [US4] Implement manifest serialization in `docx-save.el` with `json-serialize`, matching the schema in `data-model.md`
- [X] T100 [US4] Implement the pre-commit fingerprint re-check in `docx-save.el` immediately before `rename-file`
- [X] T101 [US4] Implement the three-choice external-change flow in `docx-save.el` (reload, save to new file, explicit overwrite) and signal `docx-external-modification` non-interactively
- [X] T102 [US4] Implement failure handling in `docx-save.el`: delete the candidate, retain the workspace, keep the session dirty, and signal `docx-save-error` with the failing step named
- [X] T103 [US4] Implement `docx-list-recovery`, `docx-recover`, and `docx-discard-recovery` in `docx-save.el` per `contracts/elisp-api.md`
- [X] T104 [US4] Implement `docx-revert` in `docx-save.el` with reload confirmation and fingerprint refresh

**Checkpoint**: US4 guarantees that no failure leaves the user worse off than before they pressed save.

---

## Phase 7: Polish & Cross-Cutting Concerns

**Purpose**: Documentation, lint gates, regression policy, benchmarks, and packaging.

- [X] T105 [P] Write `README.md` installation, configuration, usage, limitations, troubleshooting, and dev-dependency sections from `quickstart.md`
- [X] T106 [P] Write the `CHANGELOG.md` `0.1.0` entry describing added commands, options, and known limitations
- [X] T107 [P] Add `;;; Commentary:` sections and checkdoc-clean docstrings to every `docx-*.el` file
- [X] T108 Add file-local `lexical-binding: t` and `;;; docx-*.el ends here` markers to any file missing them
- [X] T109 Establish the regression-test convention in `README.md` and `AGENTS.md`: every corruption bug fix names the issue and adds a failing-before/passing-after ERT test in the owning `test/docx-*-test.el` file
- [X] T110 Run `make compile` and resolve every byte-compilation warning
- [X] T111 Run `make checkdoc` and `make lint` and resolve every reported error, documenting the `package-lint` dev dependency in `README.md`
- [X] T112 Add `benchmark-run` measurements for open and save of a 50-page fixture in `test/docx-bench.el`, and record results in `plan.md`
- [X] T113 Verify `(package-install-file "docx.el")` succeeds in a clean `emacs -Q` and that all commands are autoloaded
- [X] T114 Run the `quickstart.md` examples in a clean `emacs -Q` session and fix any that fail, updating `specs/001-lossless-docx-editing/quickstart.md` if behavior differs
- [X] T115 Review every preservation invariant I1–I5 in `plan.md` against the implementation and add a missing assertion wherever one is not covered

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: no dependencies
- **Foundational (Phase 2)**: depends on Setup; **blocks all user stories**
- **US1 (Phase 3)**: depends on Foundational
- **US2 (Phase 4)**: depends on US1 (needs the projection and session)
- **US3 (Phase 5)**: depends on US2 (needs the edit path to refuse on)
- **US4 (Phase 6)**: depends on US2 (needs the save path to harden)
- **Polish (Phase 7)**: depends on all desired stories

### User Story Dependencies

- **US1 (P1)**: standalone after Foundational
- **US2 (P2)**: needs US1's projection and segments
- **US3 (P3)**: needs US2's authorization path
- **US4 (P4)**: needs US2's save path; independent of US3

US3 and US4 can proceed in parallel once US2 is complete.

### Within Each User Story

- Tests are written first and must fail before implementation
- Structs before functions; parsing before editing; build before validation; validation before commit
- Story complete before moving to the next priority

### Parallel Opportunities

- All Setup tasks marked [P] can run in parallel
- Within Foundational, `docx-zip.el`, `docx-xml.el`, and `docx-package.el` are independent files and can be built in parallel after T012–T017
- Test tasks that touch different files are [P] and can be written in parallel; same-file tests are sequenced
- In US2, `docx-edit.el`, `docx-build.el`, and `docx-validate.el` are separate files and can be implemented in parallel once tests exist
- US3 and US4 run in parallel after US2

---

## Parallel Example: Foundational

```bash
# After the error model, options, workspace, and fingerprint exist (T012-T017):
Task: "Implement ZIP reading in docx-zip.el (T018-T025)"
Task: "Implement the XML parser in docx-xml.el (T028-T034)"
Task: "Implement package discovery in docx-package.el (T037-T041)"
```

## Parallel Example: User Story 2

```bash
# After T062-T068 tests are written and failing:
Task: "Implement operation authorization in docx-edit.el (T069-T072)"
Task: "Implement candidate emission in docx-build.el (T073-T075)"
Task: "Implement validation tiers in docx-validate.el (T076-T080)"
```

---

## Implementation Strategy

### MVP First (User Story 1 only)

1. Complete Phase 1: Setup
2. Complete Phase 2: Foundational (blocks everything)
3. Complete Phase 3: US1
4. **STOP and VALIDATE**: open, inspect, close, and prove byte identity
5. This is a usable read-only DOCX inspector with a proven integrity guarantee

### Incremental Delivery

1. Foundational + US1 → read-only inspector (MVP)
2. US2 → text editing with lossless save
3. US3 → fail-closed safety and inspection fallback
4. US4 → recovery and external-change handling
5. Polish → documentation, lint, packaging

### Notes

- [P] tasks touch different files and have no incomplete dependencies
- Never mark a story complete while a preservation test fails
- Commit after each task or logical group
- Stop at every checkpoint to validate the story independently
- Avoid: implementing protected structures before US3, adding structure editing beyond simple text nodes, or weakening a validation check to make a test pass
- Deflate fixtures must come from T006's precomputed blobs, never from the production writer
