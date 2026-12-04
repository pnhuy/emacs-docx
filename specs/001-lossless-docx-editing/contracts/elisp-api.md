# Contract: Public Emacs Lisp API

**Feature**: `001-lossless-docx-editing` | **Version**: 1.0.0 (MVP)

This is the stable surface other code may depend on. Anything prefixed `docx--` is private
and may change without notice. All functions run synchronously unless marked otherwise, and
all errors are subtypes of `docx-error`.

## Error hierarchy

```text
error
└── docx-error                      ; base; message always actionable
    ├── docx-unsupported-document   ; not OOXML, encrypted, unknown method, limits exceeded
    ├── docx-unsafe-archive         ; traversal, symlink entry, bomb, duplicate names
    ├── docx-parse-error            ; malformed XML, unresolved namespace
    ├── docx-protected-region       ; edit requested inside a read-only structure
    ├── docx-validation-error       ; candidate failed a check
    │   └── docx-preservation-error ; a preservation invariant was violated
    ├── docx-external-modification  ; source changed on disk
    └── docx-save-error             ; staging, rename, or write failure
```

Contract rules:

1. Every error message names the part and the failing check where applicable.
2. No function signals a generic `error` for an anticipated failure; the specific subtype is
   mandatory.
3. A `docx-error` never leaves the source file modified.

## Opening and inspection

### `(docx-open file &optional read-only)`

Open `file` and return the session buffer. `file` MUST be an absolute or resolvable local
path to an existing DOCX.

- On success: returns a buffer in `docx-mode`, positioned at the start of the document body.
- `read-only` non-nil: builds the projection but disables all editing commands.
- Signals `docx-unsafe-archive` if any entry fails a safety rule.
- Signals `docx-unsupported-document` if the container is not a supported ZIP, is encrypted
  or password-protected, uses an unsupported compression method, or exceeds a configured
  limit.
- If the main part is not well-formed, the session opens **read-only** with the component
  inventory displayed and the reason recorded; it does not project text, does not signal on
  open, and refuses every save.
- Side effects: reads the file only; creates one temp workspace directory; never writes to
  `file`.

### `(docx-inspect)`

Interactive. Display a component inventory buffer: part name, content type, size, kind,
modified state, and relationship count. Returns the inventory buffer.

The inventory is read-only and never mutates the session.

### `(docx-validate &optional buffer)`

Interactive. Validate the **current in-memory state** by building a candidate in the
workspace and running every check, without committing. Returns a `docx-validation-report`.

- Signals `docx-validation-error` only if the report cannot be produced at all; a report with
  failures is returned normally so callers can inspect it.
- Interactive use displays the report in a read-only `*docx-validation*` buffer and echoes the
  one-line summary.
- Never touches the source file.

### `(docx-validation-report-summary report)`

Return a one-line human-readable summary of `report`, e.g.
`"3 passed, 1 failed (preservation-bytes), 0 skipped"`. Used by `docx-validate` and by
callers that log validation results. Never signals.

## Saving

### `(docx-save)`

Interactive. Commit the session's changes to the source path.

Guarantees, in order:

1. If there are no pending operations, returns `:unchanged` and performs no write.
2. If the source fingerprint changed, signals `docx-external-modification` **before** staging,
   after offering the three recovery choices interactively. In batch/non-interactive calls it
   signals immediately.
3. The candidate is staged in the source directory and validated; any failing or skipped
   check signals `docx-validation-error` and the source is untouched.
4. The fingerprint is re-checked immediately before the rename.
5. Only then is the candidate renamed over the source.

Returns `:saved` on commit. Leaves the buffer clean and refreshes the fingerprint.

### `(docx-save-as file)`

Interactive. Same validation as `docx-save`, but commits to `file`.

- `file` MUST NOT already exist unless the user confirms overwrite interactively.
- The session is rebound to `file` on success and its fingerprint is recomputed.
- Use case: resolving an external modification without overwriting the newer file.

### `(docx-revert)`

Interactive. Discard all operations and rebuild the projection from the original bytes.

- Signals `docx-external-modification` if the file changed on disk and the user declines to
  reload the newer content.
- Returns `:reverted`.

### `(docx-close)`

Interactive. Kill the session buffer. Prompts when the session is dirty; never saves
implicitly. Removes the workspace only when clean; retains it when dirty or failed.

## Recovery

### `(docx-list-recovery)`

Return a list of recovery descriptors, each a plist with `:workspace`, `:source`,
`:created-at`, `:dirty-parts`, and `:source-exists`.

### `(docx-recover workspace)`

Rebuild a session from a retained workspace manifest.

- If the source still matches the manifest fingerprint, opens the source and reapplies the
  operation log, leaving the session dirty.
- If the source changed, opens the current source and reports that the recovered edits are
  based on the older revision.
- Signals `docx-unsupported-document` if the manifest version is unknown.

### `(docx-discard-recovery workspace)`

Delete a retained workspace after confirmation. Interactive and irreversible.

## Customization options

All are `defcustom`s in the `docx` group.

| Option | Default | Type | Purpose |
|--------|---------|------|---------|
| `docx-max-archive-size` | `52428800` | integer (bytes) | Largest accepted source file |
| `docx-max-total-uncompressed-size` | `524288000` | integer | Decompression ceiling |
| `docx-max-entry-size` | `104857600` | integer | Per-entry ceiling |
| `docx-max-entry-count` | `10000` | integer | Entry-count ceiling |
| `docx-max-compression-ratio` | `100` | integer | Per-entry bomb guard |
| `docx-max-paragraphs` | `100000` | integer | Projection ceiling |
| `docx-max-dirty-part-size` | `33554432` | integer | MVP CRC/serialization ceiling |
| `docx-workspace-root` | nil → `temporary-file-directory` | directory | Where workspaces live |
| `docx-keep-workspace-on-success` | `nil` | boolean | Retain workspace after commit |
| `docx-protected-face` | `docx-protected` | face | Appearance of read-only regions |
| `docx-confirm-external-overwrite` | `t` | boolean | Extra confirmation before overwrite |

Setting an option never changes an open session's limits; limits are read at open time and
stored in the session, so an open document cannot be re-classified mid-edit.

## Mode and commands

Major mode `docx-mode`, derived from `special-mode`.

| Key | Command | Behavior |
|-----|---------|----------|
| `C-c C-s` | `docx-save` | Commit changes |
| `C-c C-w` | `docx-save-as` | Commit to another file |
| `C-c C-r` | `docx-revert` | Discard changes |
| `C-c C-v` | `docx-validate` | Build and validate without committing |
| `C-c C-i` | `docx-inspect` | Component inventory |
| `C-c C-q` | `docx-close` | Close session |
| `q` | `quit-window` | Bury the buffer |

Contract rules:

- The mode sets no global keybindings and changes no global variables.
- Text outside editable segments carries a read-only text property.
- Protected ranges carry `docx-protected-face` and a `help-echo` naming the structure.
- `docx-mode` sets `buffer-read-only` only in read-only sessions; editable sessions rely on
  text properties and command guards so that undo remains functional.

## Programmatic invariants

Any caller may rely on:

1. `docx-open` never writes to the source file.
2. `docx-save` never returns `:saved` unless every check passed and the rename succeeded.
3. After a failed save, the source file's bytes and the session's operation log are unchanged
   from immediately before the attempt.
4. Buffer text outside editable segments cannot be modified by any public command.
5. The session's `original-bytes` are immutable for the session lifetime.
