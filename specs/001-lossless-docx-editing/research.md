# Phase 0 Research: Lossless DOCX Editing in Emacs

**Feature**: `001-lossless-docx-editing` | **Date**: 2026-12-04

All unknowns from the Technical Context are resolved below. Evidence was gathered against
the local GNU Emacs 31.1 development build; every version-sensitive decision carries an
explicit probe and fallback so the Emacs 29.1 floor remains valid.

## D1. ZIP access: pure Emacs Lisp, no required external binaries

**Decision**: Implement ZIP reading and writing in `docx-zip.el` using only Emacs Lisp.
No `unzip`, `zip`, `bsdtar`, or `7z` process is **required**. An optional `unzip -p`
fallback exists solely for the inflate capability probe failure described in D2; it is
never needed on a working build and is never used for writing.

**Rationale**: `zip-archive` is not bundled with Emacs (verified: `(require 'zip-archive nil t)`
returns nil on the local build), so depending on it would add a package dependency.
`arc-mode` is bundled but delegates extraction and creation to external Info-ZIP binaries,
which are not guaranteed on Windows and would violate the "no required external binaries"
rule.
A self-contained reader also lets us copy untouched compressed payloads byte-for-byte, which
is the core of invariant I3.

**Alternatives considered**:

- `zip-archive` (ELPA): rejected — external dependency, and it recompresses entries.
- `arc-mode`: rejected — shells out to `unzip`/`zip`.
- `tar`/`bsdtar` via `call-process`: rejected — not guaranteed on the minimum platform set,
  and cannot preserve per-entry ZIP metadata reliably.

## D2. Deflate decompression via `zlib-decompress-region` with a synthesized zlib wrapper

**Decision**: Decompress ZIP `deflate` entries by prepending the two-byte zlib header
`#x78 #x9c` and appending four placeholder Adler-32 bytes, then calling
`zlib-decompress-region` with `ALLOW-PARTIAL` non-nil on a unibyte buffer. Verify the
resulting length against the entry's declared uncompressed size.

**Rationale**: ZIP stores a **raw** deflate stream, while `zlib-decompress-region` expects a
zlib or gzip container. Empirically, the raw stream alone is left untouched with no error,
but the wrapped stream decompresses correctly even though the appended checksum is bogus,
because `ALLOW-PARTIAL` tolerates the trailing checksum failure. Measured on Emacs 31.1:

```text
raw deflate (12 bytes) -> buffer unchanged, no error
wrapped (12 + 6 bytes) -> "hello hello hello hello hello\n" (30 bytes), no error
```

**Rationale for the length check**: the wrapper trick depends on `zlib` ignoring the Adler-32
when `ALLOW-PARTIAL` is set. If a future or alternate build verifies it strictly, the
decompressed length will differ from the declared size; that is the detection signal.

**Fallback** (optional, never required): if the probe or the length check fails, and an
`unzip` executable happens to be present, use `unzip -p` for that entry. If neither path
works, refuse the document with an actionable `docx-unsupported-document` error. The
fallback lives behind `docx-zip--inflate`, so no other module knows which path ran.

**Alternatives considered**:

- Pure-Elisp inflate implementation: rejected for the MVP — hundreds of lines of bit-twiddling
  with a large correctness surface.
- `jka-compr`: rejected — handles whole files and containers, not raw member streams.
- External `unzip` only: rejected — violates portability and the no-binary constraint.

## D3. Candidate archive: copy untouched entries verbatim, store modified ones

**Decision**: Build the candidate by writing a new ZIP in which each untouched entry reuses
its original local header fields (name, method, CRC, sizes, time, external attributes) and
its original compressed bytes. Dirty parts are emitted with method 0 (`stored`) and a freshly
computed CRC-32.

**Rationale**: Copying the compressed payload guarantees uncompressed-byte equality for free
and avoids any recompression risk. Storing dirty parts avoids implementing a compressor.
Compression ratio is irrelevant for correctness, and a modified `document.xml` is small
relative to embedded media.

**Alternatives considered**:

- Recompress every entry: rejected — destroys the preservation guarantee and is slower.
- Copy the whole archive and patch bytes in place: rejected — ZIP offsets and the central
  directory would need rewriting anyway, and an interrupted patch risks corruption.
- Deflate dirty entries via an external `zip`: rejected — external binary.

## D4. CRC-32 in Emacs Lisp

**Decision**: Compute CRC-32 with a 256-entry lookup table and a byte loop, with progress
reporting and an MVP cap on the size of a single dirty part.

**Rationale**: ZIP requires a CRC-32 per entry and Emacs exposes no CRC-32 primitive;
`secure-hash` provides cryptographic digests only. The loop is O(n) with cheap fixnums.
A single edited `document.xml` (hundreds of kilobytes) is fast enough; a pathological dirty
part is bounded by the cap and refused rather than freezing the editor.

**Alternatives considered**:

- POSIX `cksum`: rejected — different polynomial and output framing; not ZIP-compatible.
- `gzip` trailer to obtain the CRC: rejected — external binary.
- Skip CRC for stored entries: rejected — produces archives that strict readers may reject
  and defeats corruption detection (FR-015).

## D5. Source-preserving XML representation

**Decision**: Parse XML into a tree whose nodes carry absolute byte spans into the immutable
original string. Each node records `start`, `end`, `qname`, `prefix`, `local-name`,
`namespace-uri`, attribute list (each with its own span), children, and whether it was
self-closing. Serialization is a string splice, never a tree walk.

**Rationale**: FR-008 forbids normalization and requires whitespace and ordering preservation.
A DOM-style parse-and-print cycle changes attribute quoting, namespace prefixes, empty-element
style, and entity spelling. Span annotations let us prove that everything outside an accepted
operation is copied unchanged, and let validation assert it byte-for-byte.

**Alternatives considered**:

- `libxml-parse-region`: rejected — absent in the local build, and lossy for source form.
- `xml.el` (`xml-parse-region`): rejected — returns a normalized sexp with no offsets.
- Regex-only editing: rejected — cannot verify well-formedness or nesting, and would allow
  splices that break structure.
- Full serialization with a canonical printer: rejected — directly violates FR-008 and I4.

## D6. Parser scope and well-formedness gate

**Decision**: Implement a single-pass, non-validating parser supporting elements, attributes,
text, CDATA, comments, and processing instructions. Reject DOCTYPE declarations and any
entity reference other than the five predefined XML entities and numeric character
references. Treat any parse error as fatal for that part.

**Rationale**: Rejecting DOCTYPE and custom entities closes the external-entity and
entity-expansion attack surface (FR-023) without needing a DTD engine. Non-validating is
sufficient because OOXML parts do not require DTD validation, and OOXML structural rules are
checked separately in `docx-validate.el`.

**Alternatives considered**:

- Allow DOCTYPE with entity resolution: rejected — unnecessary for OOXML and a security risk.
- Schema validation (XSD): rejected for the MVP — requires a schema engine Emacs does not
  provide; structural checks cover the needed invariants.

## D7. Namespace resolution across transitional and strict OOXML

**Decision**: Resolve prefixes against an in-scope namespace stack during parsing. Match
elements by resolved namespace URI plus local name, accepting both:

- transitional: `http://schemas.openxmlformats.org/wordprocessingml/2006/main`
- strict: `http://purl.oclc.org/ooxml/wordprocessingml/main`

**Rationale**: Documents come from Word, LibreOffice, and other producers (FR-026); strict
OOXML uses different URIs and is otherwise structurally similar. Matching on the URI rather
than the literal prefix avoids false negatives for documents that use a different prefix
binding.

**Alternatives considered**:

- Match on the literal `w:` prefix: rejected — prefix bindings are arbitrary.
- Match on local name only: rejected — risks confusing extension elements with core ones.

## D8. Editable text projection and buffer↔source mapping

**Decision**: Build an explicit segment map at open time. Each editable text node contributes
a segment `(buffer-start . buffer-end) ↔ (part, node-start, node-end, run-id, paragraph-id)`.
Segments are stored in a buffer-local struct and refreshed only on structural change; Emacs
markers are avoided for identity so that undo and revert remain predictable. Text outside the
mapped segments is read-only.

**Rationale**: The projection must survive editing without drifting. Anchoring to immutable
source offsets (not markers) makes the map stable across undo and redo, and lets the edit
layer compute exact splices. Read-only text properties enforce FR-010 at the buffer level as
a second line of defense behind the authorization check.

**Alternatives considered**:

- Markers only: rejected — markers move with text and lose the original-offset anchor needed
  to compute splices deterministically.
- Re-parse the buffer on every change: rejected — expensive and would silently reflow.
- Render to a derived read-only buffer and apply edits through a separate form: rejected for
  the MVP — more UI work without improving integrity.

## D9. Cross-run edit rule

**Decision**: Implement the clarified rule directly. Inserted text inherits the formatting of
the run containing the edit start; deleted characters are removed from the runs that own them;
an edit whose replacement would merge adjacent runs with differing formatting is refused with
`docx-protected-region` rather than flattened.

**Rationale**: This is the only rule that keeps typing natural while honoring the lossless
mandate. Refusing the genuinely lossy case is consistent with P0/P1 over P4.

**Alternatives considered**: as recorded in the spec's clarification session — one-run-at-a-time
editing (too awkward), flatten-on-save (loses formatting), best-effort redistribution
(produces surprising formatting).

## D10. Protected-structure detection for the MVP

**Decision**: Mark a paragraph non-editable if its subtree contains any of: `w:ins`, `w:del`,
`w:moveFrom`, `w:moveTo`, `w:fldSimple`, `w:instrText`, `w:sdt`, `w:hyperlink`,
`w:bookmarkStart`, `w:commentRangeStart`/`w:commentReference`, `w:drawing`, `w:object`,
`w:pict`, `w:footnoteReference`/`w:endnoteReference`, or a nested `w:tbl`. These elements stay
visible where they carry text and are read-only with a reason string.

**Rationale**: Each of these has internal relationships (bookmarks and comment ranges pair by
id, fields span instruction and result runs, tracked changes carry revision metadata) that a
text-node splice cannot preserve. Detection is structural and cheap, and it is conservative:
the MVP errs toward read-only.

**Alternatives considered**:

- Allow editing inside fields: rejected — field results are regenerated by Word and would be
  invalidated silently.
- Allow editing in tracked changes: rejected — would create ambiguous revision semantics.

## D11. Transactional save and atomic replacement

**Decision**: Stage the candidate in the target's directory as `.<name>.docx.<random>.tmp`,
write with `coding-system-for-write 'binary` and `inhibit-eol-conversion`, set its mode from
the source, then call `rename-file` with replace semantics. Re-check the source fingerprint
immediately before the rename. If the rename signals an error, delete the candidate only if
it is not the source, keep the workspace, and signal `docx-save-error`.

**Rationale**: `rename(2)` within a directory is atomic on POSIX filesystems, which is what
FR-012 asks for. Staging beside the target keeps source and candidate on the same filesystem.
Refusing when the rename fails satisfies the "safe fallback or refuse" clause instead of
falling back to copy-then-delete.

**Durability note**: Emacs exposes no `fsync`. We do not claim crash durability beyond what
`write-region` plus rename provides; the recovery manifest is the compensating control, and
the README states this limitation rather than overpromising.

**Alternatives considered**:

- Write directly over the source: rejected — violates FR-011/FR-012.
- Copy to a temp file then `copy-file` over the source: rejected — non-atomic and can leave a
  partial file.
- Delete-then-rename on Windows: rejected — creates a window with no file at all.

## D12. External-change detection

**Decision**: Fingerprint the source at open with size, mtime, and SHA-256, and re-check all
three immediately before commit. On mismatch, stop and offer exactly the three clarified
choices: reload, save to a new file, explicit overwrite.

**Rationale**: mtime alone misses same-second writes and clock skew; a content hash alone is
expensive to compute on every save. Combining size, mtime, and hash gives a cheap early
rejection with a strong confirmation.

**Alternatives considered**:

- mtime only: rejected — fragile on network filesystems.
- Inotify/file notifications: rejected — not portable and can miss events while Emacs is
  suspended.
- Advisory locking: rejected — other programs do not honor Emacs locks.

## D13. Validation strategy

**Decision**: Three independent tiers, all of which must pass:

1. **Archive**: end-of-central-directory present, offsets in range, no duplicate names, entry
   CRCs match for every emitted entry, no path traversal, limits respected.
2. **Package**: `[Content_Types].xml` present and covers every part; each `.rels` parses;
   every internal relationship target exists; the main document part exists and its root is a
   `w:document` with a `w:body`; dirty parts are well-formed.
3. **Preservation**: entry-name sets equal; every part not in the dirty set has byte-identical
   uncompressed content; the relationship graph is unchanged; no part was added or removed;
   content-type declarations are unchanged.

**Rationale**: FR-015 through FR-018 are not satisfied by "the ZIP opens". Each tier checks a
different failure mode, and the preservation tier is what makes the promise provable rather
than asserted.

**Alternatives considered**:

- Reuse the parser as validator: rejected — it would not catch emission bugs (circular).
- Trust the builder: rejected — the whole point of the gate is independence.
- External `unzip -t`: rejected — external binary and does not check OOXML.

## D14. Workspace and recovery

**Decision**: A per-document directory under `temporary-file-directory`, named with a random
token, holding `manifest.json` (source path, fingerprint, op log, timestamps) and any spilled
binary parts. Removed on successful commit or clean close; retained on failure until the user
dismisses it via `docx-discard-recovery`.

**Rationale**: The system temp directory is writable on all target platforms and does not
pollute the user's document folders. The manifest is plain JSON so a user can recover manually
without Emacs.

**Alternatives considered**:

- Beside the source: rejected — pollutes folders and fails on read-only source directories.
- Persistent cache under `user-emacs-directory`: rejected — accumulates and risks cross-document
  leakage.
- Memory only: rejected — impractical for 50 MB archives and offers no crash recovery.

## D15. Emacs 29.1 compatibility probes

**Decision**: At load, assert `(>= emacs-major-version 29)` with a clear error. Probe
`zlib-decompress-region` availability and behavior once (D2), caching the result. Avoid APIs
newer than 29.1; where an API is version-sensitive, isolate it behind a named function with a
fallback.

**Rationale**: The floor is now constitutional (Principle II, v2.0.0). A load-time assertion
turns an obscure void-function error into an actionable message, and a probe keeps the
decompression path honest on builds where zlib is compiled differently.

**Alternatives considered**:

- `(require 'zlib)` unconditionally: rejected — the feature is provided by C code that may be
  absent; probing is safer.
- Silent degradation: rejected — would risk emitting a corrupt candidate.

## D16. Security limits (initial values)

**Decision**: Default `defcustom` limits:

| Limit | Default | Enforced in |
|-------|---------|-------------|
| Archive file size | 50 MB | `docx-zip-open` |
| Total uncompressed size | 500 MB | `docx-zip-open` |
| Per-entry uncompressed size | 100 MB | `docx-zip-open` |
| Entry count | 10,000 | `docx-zip-open` |
| Compression ratio per entry | 100:1 | `docx-zip-open` |
| Paragraph count | 100,000 | `docx-project-build` |
| Dirty part size (MVP) | 32 MB | `docx-edit-authorize` |

**Rationale**: These stop path traversal, zip bombs, and runaway memory while comfortably
covering business documents. They are `defcustom`s, so an operator can raise them knowingly.

**Alternatives considered**: fixed constants — rejected; the constitution requires user
options to be customizable and the limits are policy, not invariants.

## D17. ZIP64 is rejected

**Decision**: Reject archives that require ZIP64 records (more than 65535 entries, or any
size or offset beyond 32-bit range) with `docx-unsafe-archive`.

**Rationale**: The supported envelope is 50 MB of archive data and 10,000 entries, both far
below ZIP64 thresholds. A ZIP64 document is therefore outside the supported scale, and
refusing it explicitly is clearer than silently misparsing offsets. The limit is documented
rather than emergent.

**Alternatives considered**:

- Implement ZIP64 parsing: rejected for the MVP — untestable within the envelope and adds
  offset-width complexity to every read path.
- Attempt to open and fail unpredictably: rejected — violates fail-closed and SC-010.

## D18. Independent deflate fixtures

**Decision**: Generate deflate test fixtures from a small set of **precomputed raw-deflate
byte blobs** stored as hex constants in `test/docx-test-helper.el`, covering empty, short
ASCII, multi-kilobyte, and highly repetitive payloads. The blobs are produced offline and
documented in the helper header.

**Rationale**: Emacs has no compression primitive (`zlib-compress-region` does not exist;
verified), and T006 deliberately avoids the production ZIP writer so preservation tests do
not validate the implementation against itself. Precomputed blobs give an independent,
deterministic, dependency-free source for the primary decompression path.

**Alternatives considered**:

- Use the production `docx-zip-write` to build deflate fixtures: rejected — circular; a bug in
  inflate and deflate could cancel out.
- Shell out to `zip` during tests: rejected — violates the no-required-binaries rule and
  fails on Windows CI.
- Implement a deflate encoder in the test helper: rejected — large correctness surface for a
  fixture concern.

## Resolved unknowns

| Technical Context field | Resolution |
|-------------------------|------------|
| ZIP library | None needed; pure Elisp (D1–D4) |
| XML parser | Custom span-annotated parser (D5–D7) |
| XML library availability | Not assumed; `libxml` absent locally (D5) |
| Projection mechanism | Offset-anchored segment map (D8) |
| Atomicity | Same-directory stage + rename, refuse on failure (D11) |
| Recovery storage | JSON manifest in temp workspace (D14) |
| Emacs 29.1 API risk | Load assertion + capability probe (D15) |
| ZIP64 archives | Rejected explicitly; outside the 50 MB envelope (D17) |
| Independent deflate fixtures | Precomputed raw-deflate blobs in the test helper (D18) |

No `NEEDS CLARIFICATION` markers remain.
