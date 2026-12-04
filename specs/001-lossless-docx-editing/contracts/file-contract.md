# Contract: Committed Document Guarantees

**Feature**: `001-lossless-docx-editing` | **Version**: 1.0.0 (MVP)

This contract defines exactly what a file written by `docx-save` guarantees, and what it does
not. It is the reference for validation (`docx-validate.el`) and for the test suite.

## G1 — Source identity

A save proceeds only if, immediately before the rename, the source file still matches the
fingerprint captured at open (size, mtime, SHA-256). Otherwise no commit occurs.

## G2 — Entry set

The set of ZIP entry names in the candidate equals the set in the original.

- No entry is added.
- No entry is removed.
- No entry is renamed.
- Duplicate names remain a hard error on open, so the candidate cannot contain duplicates that
  the original did not.

## G3 — Untouched entries are preserved byte-for-byte at the uncompressed level

For every entry whose part has no accepted operation:

- Uncompressed content bytes are identical to the original.
- Compression method is identical to the original.
- The original compressed payload is copied verbatim.
- Entry order in the central directory is unchanged.

## G4 — Modified entries change only as authorized

For every entry whose part has accepted operations:

- The uncompressed bytes equal the original source string with exactly the accepted splices
  applied, in non-overlapping order.
- No byte outside an authorized span differs.
- The part is well-formed XML.
- Serialization uses method 0 (`stored`) and carries a correct CRC-32.

## G5 — Package metadata

- `[Content_Types].xml` is present and its declared content is unchanged, because the MVP never
  adds or removes parts.
- Every `.rels` part is either unchanged (if not dirty) or differs only in authorized regions.
- The relationship graph (ids, types, targets, target modes) is unchanged.
- The main document part is unchanged in identity.

## G6 — Structural validity

- The end-of-central-directory record is well-formed.
- Every local header offset is in range.
- Every entry's CRC-32 matches its uncompressed content.
- No entry name is absolute, contains `..`, contains a backslash, or starts with a drive
  letter.
- No entry is a symbolic link.
- No configured size, count, or ratio limit is exceeded.
- The main document part parses as a `w:document` with a `w:body`.

## G7 — Failure atomicity

If any step before the rename fails:

- The original file's bytes are unchanged.
- The candidate is removed.
- The workspace and manifest are retained.
- The session remains dirty with its operation log intact.
- No success is reported.

If the rename itself fails, the original file is unchanged (the rename is the only mutation),
the candidate is removed, and `docx-save-error` is signalled.

## G8 — No-op behavior

A session with no accepted operations performs no write at all. The file's bytes, mtime, and
inode are unchanged.

## What is explicitly NOT guaranteed

These are stated so users and tests do not assume more than the implementation provides:

1. **Archive-level byte identity after an edit.** Only untouched *entries* are byte-identical;
   the central directory and the archive as a whole are necessarily rewritten.
2. **Compression of modified parts.** They are stored uncompressed, which increases file size
   for those parts.
3. **Preservation of extra fields on modified entries.** Original per-entry extra fields and
   data-descriptor usage are not reproduced for dirty parts.
4. **Crash durability.** Emacs exposes no `fsync`; the rename is atomic with respect to
   concurrent readers, but a power loss immediately after commit is not guaranteed to have
   persisted. The recovery workspace is the compensating control.
5. **Filesystem metadata beyond the mode.** ACLs, extended attributes, and ownership are not
   copied to the candidate.
6. **Visual fidelity.** Formatting is preserved in XML, not rendered; the buffer is not a
   word-processor view.
7. **Updating cached fields.** Word may recompute fields, tables of contents, or page counts on
   next open; the package does not refresh them.

## Test obligations derived from this contract

| Contract clause | Required test |
|-----------------|---------------|
| G1 | Modify the file behind the session's back; assert `docx-external-modification` and unchanged hash |
| G2 | Open/save with an edit; assert equal name sets including unknown parts |
| G3 | Build a fixture with binary, media, and unknown parts; assert byte equality per untouched entry |
| G4 | Edit one paragraph; assert every differing byte lies inside the recorded op spans |
| G5 | Assert content types and relationship tables are identical before and after |
| G6 | Corrupt a candidate's CRC, offset, and a path; assert each is rejected with the right check |
| G7 | Inject failure at write, validate, and rename; assert original hash unchanged and workspace retained |
| G8 | Open and save unedited; assert mtime, size, and hash unchanged and no candidate file created |
