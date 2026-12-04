# Feature Specification: Lossless DOCX Editing in Emacs

**Feature Branch**: `001-lossless-docx-editing`

**Created**: 2026-12-04

**Status**: Draft

**Input**: User description: "Develop an Emacs package that opens, inspects, edits, and saves Microsoft Word DOCX documents directly by operating on the Office Open XML (OOXML) components inside the DOCX ZIP archive, without using document conversion as the editing mechanism, and preserving every component the user did not explicitly modify."

## Clarifications

### Session 2026-12-04

- Q: Which rule should govern text edits that cross run boundaries? → A: Inserted
  text takes the formatting of the run where the edit begins; deleted characters
  are removed from their own runs; an edit that would require merging runs with
  different formatting is refused rather than flattened.
- Q: Where should working data live and what is retained after a failure? → A: A
  unique per-document workspace under the system temporary directory; the
  candidate archive is staged in the target file's own directory for atomic
  replacement; both are removed on success or clean close, and the workspace is
  retained after a failure until the user dismisses it.
- Q: What document size must the initial version support? → A: Up to 50 MB per
  archive and roughly 100,000 paragraphs, opening a typical 50-page document
  within about 2 seconds; larger documents are refused with an actionable
  message.
- Q: What recovery options should be offered when the file changed outside
  Emacs? → A: Stop the save and offer exactly three choices: reload from disk
  (discarding buffer changes only after confirmation), save the buffer's version
  to a new file, or overwrite the file on disk after explicit confirmation.
- Q: How should the Emacs 29.1 target and the constitution's 28.1 floor be
  reconciled? → A: Keep Emacs 29.1 and amend the constitution's compatibility
  floor to 29.1, with the version bump and changelog entry governance requires.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Open and inspect a document without altering it (Priority: P1)

A user opens a DOCX file in Emacs to read it, review its structure, and see
which parts the package considers safe to edit. After browsing, they close the
buffer without making changes. The file on disk is exactly what it was before
they opened it, down to the byte.

**Why this priority**: Inspection is the most common action and the cheapest
place to prove the integrity promise. If simply opening a document can alter it,
no other guarantee in this specification is credible.

**Independent Test**: Open a fixture document, browse its text and component
inventory, close it, and compare the file's hash plus every uncompressed
component's bytes against a pre-open snapshot. All must match.

**Acceptance Scenarios**:

1. **Given** a valid DOCX file, **When** the user opens it and closes it with no
   edits, **Then** the file on disk is byte-identical to the original.
2. **Given** a DOCX containing components the package does not understand,
   **When** the user opens it, **Then** every component is discoverable and
   readable in the inspection view, and none is dropped or rewritten.
3. **Given** a DOCX containing protected structures such as tracked changes,
   content controls, or fields, **When** the user opens it, **Then** those
   regions are visible and clearly identified as read-only.

---

### User Story 2 - Edit ordinary paragraph text and save without collateral change (Priority: P2)

A user corrects a typo in an ordinary paragraph and saves. The saved document
opens correctly in a word processor, the corrected text appears, and every part
of the document they did not touch is unchanged.

**Why this priority**: Text editing is the minimal useful editing capability.
It exercises the whole round trip — extraction, representation, targeted
modification, reconstruction, validation, commit — and therefore proves the
architecture.

**Independent Test**: Edit text in one paragraph, save, then verify that only the
expected XML content changed, that all other uncompressed components are
byte-identical, and that the result passes every implemented validation check.

**Acceptance Scenarios**:

1. **Given** an open document, **When** the user edits text in an ordinary
   paragraph and saves, **Then** the visible text changes as intended.
2. **Given** the same edit, **When** the save completes, **Then** unrelated
   formatting, unknown elements, and all unmodified components are preserved.
3. **Given** a paragraph whose visible text is split across several XML runs,
   **When** the user edits that text, **Then** the edit is applied without
   assuming a one-to-one mapping between the paragraph and a single text node.
4. **Given** a document with no pending modifications, **When** the user invokes
   save, **Then** the original file is left untouched rather than rewritten.

---

### User Story 3 - Refuse unsafe edits instead of risking corruption (Priority: P3)

A user tries to edit inside a region the package cannot safely rewrite, such as
a field code, a tracked insertion, or an embedded object. The package declines
the operation, explains why, and leaves both the buffer and the document
unchanged.

**Why this priority**: Fail-closed behavior is the core safety promise. It must
exist before the package is offered to anyone editing real documents, because a
single silent corruption destroys trust permanently.

**Independent Test**: Attempt edits inside each protected structure category,
and verify each attempt is refused with an actionable message while the document
remains unmodified and valid.

**Acceptance Scenarios**:

1. **Given** the cursor is inside a protected structure, **When** the user
   attempts an edit, **Then** the operation is refused with a message naming the
   structure and the reason.
2. **Given** a refused edit, **When** the user then saves, **Then** the document
   is unchanged or contains only the changes that were actually accepted.
3. **Given** a document the package cannot safely edit at all, **When** the user
   opens it, **Then** it is available for read-only inspection and is never
   rewritten automatically.
4. **Given** an unknown or unsupported component, **When** any supported edit is
   saved, **Then** that component survives with its bytes intact.

---

### User Story 4 - Recover safely from a failed save or an external change (Priority: P4)

A save fails halfway through, or the file is modified by another program while
it is open in Emacs. The user gets an actionable error, keeps their unsaved
work, and the original file is never left half-written or silently overwritten.

**Why this priority**: Failures are inevitable. Recoverability is what separates
a lossless editor from one that merely works when nothing goes wrong.

**Independent Test**: Inject each failure mode — interrupted save, write error,
permission error, external modification — and verify the original file remains
intact, unsaved edits remain available, and no success is reported.

**Acceptance Scenarios**:

1. **Given** a save that fails at any step, **When** the failure occurs,
   **Then** the original file is intact, the error explains what failed and what
   to do, and the user's unsaved edits are still available.
2. **Given** an open document that has changed on disk since it was opened,
   **When** the user saves, **Then** the newer file is not silently overwritten
   and the user is offered exactly three choices: reload from disk, save to a new
   file, or overwrite after explicit confirmation.
3. **Given** a failed save, **When** the user retries or recovers manually,
   **Then** temporary working data is still available to reconstruct the work.

---

### Edge Cases

- An archive entry whose path escapes the extraction root, is absolute, or is a
  symbolic link.
- A compressed archive that expands beyond a safe limit (decompression bomb),
  or that declares a huge number of entries.
- Duplicate or conflicting entry names within one archive.
- A ZIP container that is truncated, corrupt, zero-length, or not a ZIP at all.
- A package missing a required component, or whose content-type declarations do
  not cover a present component.
- A relationship that points to a missing target, to an external resource, or
  outside the package.
- Malformed XML, including external entity references and entity expansion.
- A document that is encrypted or password-protected rather than a plain package.
- A save interrupted by user abort, process termination, or power loss.
- A filesystem or location where atomic replacement is unavailable (read-only
  volume, network mount, remote path over TRAMP).
- Insufficient disk space, permission denied, or a file locked by another
  program.
- A document modified externally between open and save, including replaced,
  deleted, or renamed while the buffer is open.
- Visible text distributed across multiple runs, or a paragraph containing no
  text at all.
- A document larger than the supported envelope (over 50 MB of archive data or
  about 100,000 paragraphs).
- Documents produced by LibreOffice or other OOXML-compatible tools whose
  component set or ordering differs from Microsoft Word's.

## Requirements *(mandatory)*

### Preservation and Non-Destructive Editing

- **FR-001**: The package MUST NOT modify the original document during
  extraction, inspection, or editing. All modifications MUST occur in an
  isolated workspace, and the original MUST remain untouched until a
  replacement has passed all required validation.
- **FR-002**: The package MUST preserve all unknown or unsupported components,
  including XML components, embedded media, images, charts, drawings,
  relationships, metadata, custom XML, embedded objects, content controls,
  comments, tracked changes, document properties, and unrecognized extensions.
  Unsupported components MUST NOT be silently removed.
- **FR-003**: Only components explicitly affected by an editing operation MAY be
  modified. Where technically feasible, untouched archive entries SHOULD retain
  their original uncompressed bytes and archive metadata. The package MUST NOT
  rewrite all XML components merely because a document was opened and saved.
- **FR-004**: Opening and saving a document without editing MUST NOT change its
  logical contents. The preferred behavior is to leave the original file
  completely unchanged when no modifications exist.
- **FR-005**: If an operation affects a structure the package cannot safely
  interpret or preserve, the operation MUST be rejected. Unsupported content MAY
  be displayed read-only, but the package MUST NOT guess how to rewrite it.

### Editing Architecture

- **FR-006**: When opening a document, the package MUST validate that the input
  is a supported archive, inspect entries for unsafe paths and structures, read
  the component manifest, identify relationships between components, extract
  required components into an isolated workspace, preserve untouched components,
  build an internal representation, and present editable content in a buffer.
  The workspace MUST be a unique per-document directory under the system
  temporary directory, and this process MUST NOT modify the original file.
- **FR-007**: The package MUST maintain a representation that distinguishes
  original document data, editable content, unsupported content, modified
  components, unmodified components, and package relationships, and that tracks
  which components have changed.
- **FR-008**: The package MUST support targeted editing of OOXML content while
  preserving namespace semantics, element relationships, text content,
  formatting, whitespace semantics, document ordering, unsupported elements,
  extension elements, and relationship references. It MUST NOT normalize or
  rewrite unrelated XML structures during editing.
- **FR-009**: The initial implementation SHOULD support editing text within
  ordinary paragraphs while preserving unrelated formatting and structure. It
  MUST recognize that visible text may be distributed across multiple XML
  elements and runs, and MUST NOT assume a paragraph maps to a single text node.
  Inserted text MUST take the formatting of the run in which the edit begins,
  and deleted characters MUST be removed from their own runs. An edit that would
  require merging runs with differing formatting MUST be refused rather than
  flattened.
- **FR-010**: The package MUST detect potentially unsafe editing regions —
  fields, tracked changes, content controls, bookmarks, hyperlinks, comments,
  complex tables, embedded objects, and drawing elements — and MUST keep any
  region it cannot safely preserve read-only.

### Saving

- **FR-011**: Saving MUST be transactional. The package MUST identify modified
  components, validate the requested changes, construct a candidate document in
  a temporary location, preserve all unrelated components, validate the
  candidate's archive integrity, validate the package structure and
  relationships, verify preservation invariants, and only then commit. The
  candidate MUST be staged in the target file's own directory so the commit can
  be an atomic replacement, and the original MUST NOT be overwritten during
  construction or validation.
- **FR-012**: Where the filesystem supports it, final replacement MUST be
  atomic. The package MUST NOT write a partially constructed archive over the
  original. If atomic replacement cannot be guaranteed, the package MUST use a
  safe fallback or refuse the operation.
- **FR-013**: If any save step fails, the original MUST remain intact, the user
  MUST receive an actionable error, unsaved modifications MUST remain available,
  temporary data SHOULD remain available for recovery, and the package MUST NOT
  report a successful save. The per-document workspace MUST be retained after a
  failure until the user explicitly dismisses it.
- **FR-014**: The package MUST detect whether the source document changed outside
  Emacs since it was opened. On detecting an external change it MUST stop the
  save and offer exactly three choices: reload the file from disk (discarding
  buffer changes only after confirmation), save the buffer's version to a new
  file, or overwrite the file on disk after explicit confirmation. It MUST NOT
  silently overwrite the newer file.

### Validation

- **FR-015**: Every generated document MUST be a structurally valid archive.
  Validation MUST detect corrupted entries, missing entries, duplicate or
  conflicting entry names, invalid archive structure, extraction failures, and
  unexpected archive modifications.
- **FR-016**: The package MUST validate required package components, content-type
  declarations, package relationships, internal relationship targets, XML
  well-formedness of affected components, and relevant structural constraints.
  Validation MUST NOT be limited to checking whether the archive can be opened.
- **FR-017**: Before committing, the package MUST compare original and candidate.
  For unmodified components, names, uncompressed content bytes, relationships,
  and unsupported content MUST remain identical. For modified components, only
  authorized changes are permitted, required structural invariants MUST hold,
  and unrelated content MUST remain unchanged.
- **FR-018**: If validation fails, the package MUST refuse to replace the
  original, MUST report the reason, and MUST NOT ignore any validation failure.

### Emacs Integration

- **FR-019**: The package SHOULD provide a dedicated major mode supporting
  opening documents, displaying editable text, navigating document structure,
  identifying protected regions, saving modifications, inspecting components,
  and reporting validation errors.
- **FR-020**: The editing interface SHOULD prioritize plain-text editing while
  preserving underlying structures. It is NOT required to reproduce a word
  processor's visual layout, but document structure and formatting MUST remain
  preserved even when not visually rendered.
- **FR-021**: When a document cannot be safely edited, the package SHOULD allow
  read-only inspection. Read-only inspection MUST at minimum expose the
  component inventory, even when the main document cannot be projected into a
  text buffer. Unsupported documents MUST NOT be automatically rewritten.
- **FR-022**: User-facing configuration MUST use user customization settings,
  and the package MUST NOT unexpectedly modify global editor settings.

### Security

- **FR-023**: The package MUST protect against archive path traversal, absolute
  archive paths, symbolic-link escape, decompression bombs, excessive
  decompression, malformed XML, external entity expansion, and unsafe external
  resource access.
- **FR-024**: Opening a document MUST NOT automatically execute embedded code or
  commands, make remote resource requests, or activate embedded active content.
  External relationships MUST be treated as untrusted.
- **FR-031**: Encrypted or password-protected packages MUST be refused with an
  actionable message. They MUST NOT be partially opened, projected, or
  rewritten.

### Compatibility

- **FR-025**: The minimum supported editor version MUST be documented. The
  minimum is Emacs 29.1, recorded in the project constitution (v2.0.0) and in
  `Package-Requires`. The package SHOULD minimize external dependencies.
- **FR-026**: The package MUST preserve valid components it does not understand
  and MUST NOT assume documents were created by Microsoft Word. Compatibility
  testing SHOULD include documents from Microsoft Word, LibreOffice, and other
  OOXML-compatible applications. The package MUST distinguish documents it can
  inspect, preserve, and safely edit from those it cannot.

### Testing

- **FR-027**: The project MUST use ERT for automated testing, covering opening,
  extraction, component discovery, XML editing, component preservation,
  reconstruction, validation, transactional saving, and failure recovery.
- **FR-028**: Every discovered document-corruption bug MUST receive a regression
  test.
- **FR-029**: Tests MUST verify that unmodified components remain byte-identical
  at the uncompressed component level, and that unsupported components survive
  editing operations.
- **FR-030**: Tests MUST simulate interrupted saves, invalid XML, corrupted
  archives, missing relationships, permission errors, write failures, external
  file modifications, and unexpected process termination. The original document
  MUST remain recoverable in every supported failure scenario.

### Scale

- **FR-032**: Documents outside the supported scale envelope (more than 50 MB of
  archive data or roughly 100,000 paragraphs) MUST be refused with an actionable
  message rather than opened partially or processed until resources are
  exhausted.

### Key Entities

- **Document Package**: the whole archive plus its discovered components and
  content-type declarations. Holds the source file identity used to detect
  external changes.
- **Component**: a named part with a content type, uncompressed bytes, and a
  modification state (unmodified, modified, or unsupported). The unit at which
  preservation is verified.
- **Relationship**: a typed link from one component to a target, either internal
  or external. External targets are untrusted.
- **Content Type Declaration**: the mapping that states what each component is;
  a required part of package integrity.
- **Editing Session**: the isolated workspace for one open document, containing
  the source fingerprint, extracted components, modification set, buffer, and
  protected-region map.
- **Protected Region**: a buffer range that must stay read-only, with the reason
  it is protected.
- **Candidate Document**: a complete, not-yet-committed replacement built in a
  temporary location.
- **Validation Report**: the per-check outcome for a candidate, including the
  preservation comparison between original and candidate.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Opening and closing a document without edits leaves the original
  file byte-identical (verified by hashing the file before and after).
- **SC-002**: A supported text edit preserves every unrelated component at the
  uncompressed byte level, with zero unexpected differences.
- **SC-003**: Unsupported components survive every supported edit without
  unintended modification, verified per component.
- **SC-004**: An invalid candidate document is never committed; the commit step
  fails closed in 100% of injected invalid-candidate trials.
- **SC-005**: A failed save never leaves the original partially overwritten; the
  original remains openable and hash-identical in every injected failure trial.
- **SC-006**: Every modified document passes all implemented archive and package
  validation checks before it replaces the original.
- **SC-007**: Unsupported editing operations fail safely, refusing the edit and
  leaving both buffer and document unchanged, in 100% of protected-region
  trials.
- **SC-008**: The full automated integrity and regression suite passes in a
  single batch run, with no flaky or order-dependent tests.
- **SC-009**: External modifications cannot be silently overwritten; a save over
  an externally changed file always stops and presents the three recovery choices
  (reload, save to new file, explicit overwrite) before any write occurs.
- **SC-010**: The package never claims to guarantee preservation when it cannot
  verify the required invariants; any unverifiable check is reported as
  unverified rather than assumed passing.
- **SC-011**: A document within the supported envelope (up to 50 MB of archive
  data, about 100,000 paragraphs) opens for editing within 2 seconds on the
  project's documented reference configuration (8 GB RAM, 2020-or-newer
  laptop-class CPU), and a document beyond the envelope is refused rather than
  partially opened.

## Priority Order

When requirements conflict, the following order decides, and no lower priority
may override a higher one:

- **P0**: Prevent data loss and document corruption.
- **P1**: Preserve unsupported and unmodified content.
- **P2**: Maintain document structural compatibility.
- **P3**: Ensure recoverability and safe saving.
- **P4**: Provide correct editing behavior.
- **P5**: Provide convenient editor integration.
- **P6**: Optimize performance.

## Out of Scope for the Initial Version

The initial version does not need to provide: full WYSIWYG rendering, advanced
page layout, editing embedded charts, editing equations, editing images, complex
table editing, track-changes authoring, collaborative editing, or DOCX-to-Markdown
conversion. All of these MUST still be preserved in documents even though they
cannot be edited.

## Assumptions

- **Editor baseline**: the minimum supported version is Emacs 29.1. The project
  constitution is amended from its original 28.1 floor to 29.1, recorded as a
  major constitutional change because it narrows a stated compatibility
  guarantee.
- **Editing scope**: the interface is text-oriented. Formatting is preserved, not
  rendered, and the user is not expected to see word-processor-style layout.
- **Scale envelope**: the initial version supports archives up to 50 MB and about
  100,000 paragraphs, and targets opening a typical 50-page document within 2
  seconds on the documented reference configuration (8 GB RAM, 2020-or-newer
  laptop-class CPU). Larger inputs are refused rather than partially processed.
- **Encrypted documents**: password-protected or encrypted packages are out of
  scope for the MVP and are refused rather than opened partially.
- **Document provenance**: documents may come from Microsoft Word, LibreOffice,
  or any other OOXML-compatible producer, and may contain additional components
  beyond the common set.
- **Local files**: documents are edited as local files. Remote or network
  locations may be supported through the safe fallback or refused.
- **Atomicity**: filesystems are assumed to offer atomic rename semantics for
  same-directory replacement. Where they do not, the package refuses rather than
  taking a risky path.
- **Preservation granularity**: preservation is verified at the uncompressed
  component level. Archive metadata and compression details are retained where
  feasible but are not part of the preservation guarantee.
- **No network**: opening, editing, and saving perform no network access.
- **Single user**: concurrent editing by multiple users or processes is out of
  scope; external modification detection is the guard that exists.
- **Backups**: the user remains responsible for their own backups; the package
  adds recovery data but does not replace a backup strategy.
