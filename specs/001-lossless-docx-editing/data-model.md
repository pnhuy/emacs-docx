# Phase 1 Data Model: Lossless DOCX Editing in Emacs

**Feature**: `001-lossless-docx-editing` | **Date**: 2026-12-04

All state is held in `cl-defstruct` values passed explicitly between modules. No global
mutable registry exists; the only buffer-local state is the session handle and the projection
map. Field names below are the slots; accessors are prefixed `docx-<struct>-`.

## Core package entities

### `docx-entry` — one ZIP member

| Field | Type | Meaning |
|-------|------|---------|
| `name` | string | Raw entry name, bytes as stored |
| `method` | integer | 0 = stored, 8 = deflate |
| `crc` | integer | CRC-32 from the central directory |
| `compressed-size` | integer | Declared compressed size |
| `uncompressed-size` | integer | Declared uncompressed size |
| `local-offset` | integer | Offset of the local header |
| `flags` | integer | General-purpose bit flags (data descriptor, UTF-8, encryption) |
| `mtime`/`mtime-date` | integer/list | DOS time as stored and a decoded value |
| `external-attrs` | integer | Includes Unix mode; used to detect symlink entries |
| `compressed-bytes` | string or nil | Raw payload, lazily read |
| `content` | string or nil | Decompressed bytes, memoized |

**Validation rules**

- `name` MUST NOT be absolute, contain `..` as a path segment, contain a backslash, or start
  with a drive letter (FR-023).
- `flags` MUST NOT indicate encryption (bit 0); encrypted entries cause the document to be
  refused as unsupported.
- `method` MUST be 0 or 8; any other method marks the whole document unsupported.
- Entries whose `external-attrs` indicate a symbolic link are refused (FR-023).
- `compressed-size` and `uncompressed-size` MUST be within the `defcustom` limits (D16).

### `docx-archive` — archive view

| Field | Type | Meaning |
|-------|------|---------|
| `path` | string | Absolute source path (never written by the archive layer) |
| `entries` | hash-table | name → `docx-entry` |
| `order` | list of string | Central-directory order, preserved for emission |
| `comment` | string | Archive comment, preserved |
| `size` | integer | Source file size at open |

**Invariants**

- Duplicate names are a hard error (FR-015).
- `order` is authoritative for reconstruction; entries are never reordered.

### `docx-content-type` — content-type declaration

| Field | Type | Meaning |
|-------|------|---------|
| `part-name` | string | Either an exact part name (`/word/document.xml`) or a `Default` extension pattern |
| `type` | string | Media type |
| `kind` | symbol | `override` or `default` |

**Invariant**: every part in the archive MUST be covered by an override or a matching default
(FR-016). Missing coverage is a validation failure, never silently repaired.

### `docx-rel` — a relationship

| Field | Type | Meaning |
|-------|------|---------|
| `id` | string | `Id` attribute |
| `type` | string | Relationship type URI |
| `target` | string | Target, internal or external |
| `target-mode` | symbol | `internal` or `external` |
| `source-part` | string | Owning part; the package root is `""` |

**Validation rules**

- `target-mode` `external` targets are recorded and never fetched or resolved (FR-024).
- Internal targets resolve relative to `source-part`'s directory; a target escaping the
  package root or missing from the archive is a validation failure (FR-016).

### `docx-package` — the OOXML package view

| Field | Type | Meaning |
|-------|------|---------|
| `archive` | `docx-archive` | Underlying archive |
| `parts` | hash-table | part name → `docx-part` |
| `content-types` | list of `docx-content-type` | Declarations |
| `rels` | hash-table | source part → list of `docx-rel` |
| `main-part` | string | Part name of the main document |
| `main-kind` | symbol | `document`, `template`, `macro-enabled`, or `unknown` |

**Derivation rules**

- `main-part` comes from the package relationship of type
  `http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument`
  (transitional) or its strict equivalent; a fixed `word/document.xml` fallback is used only
  if exactly that part exists and is declared as a main document.
- `main-kind` is derived from the main part's content type. Macro-enabled documents are
  editable; macro parts are opaque and preserved.

### `docx-part` — one component

| Field | Type | Meaning |
|-------|------|---------|
| `name` | string | Part name including leading `/` |
| `content-type` | string | Declared media type |
| `kind` | symbol | `xml`, `binary`, `media`, `macro`, `unsupported` |
| `original-bytes` | string | **Immutable** decompressed bytes |
| `original-sha256` | string | Hash of `original-bytes`, used by preservation checks |
| `document` | `docx-xml-document` or nil | Parsed tree, only for parts the MVP reads |
| `state` | symbol | `unmodified`, `dirty`, `preserved-opaque` |

**Invariants**

- `original-bytes` is never mutated. Serialization always produces a new string (I1).
- `state` becomes `dirty` only when at least one authorized operation targets this part.
- A part with `kind` `unsupported` is never parsed and never serialized (FR-002, FR-005).

## XML entities

### `docx-xml-attr`

| Field | Type | Meaning |
|-------|------|---------|
| `qname` | string | Spelling as it appears in source |
| `local-name` | string | Local part |
| `namespace-uri` | string or nil | Resolved URI |
| `value` | string | Decoded attribute value |
| `value-start`/`value-end` | integer | Byte spans of the raw value inside the source string |

### `docx-xml-node`

| Field | Type | Meaning |
|-------|------|---------|
| `type` | symbol | `element`, `text`, `cdata`, `comment`, `pi` |
| `qname` | string or nil | Source spelling for elements |
| `local-name` | string or nil | Local name |
| `namespace-uri` | string or nil | Resolved URI |
| `prefix` | string or nil | Prefix in scope |
| `attrs` | list of `docx-xml-attr` | In source order |
| `children` | list of `docx-xml-node` | In document order |
| `start`/`end` | integer | Absolute byte span covering the node |
| `content-start`/`content-end` | integer | Span between the start and end tags |
| `self-closing` | boolean | Whether source used `<x/>` |
| `parent` | node or nil | Back-pointer for run/paragraph context |

**Invariants**

- Child spans are strictly ordered and contained within the parent's content span.
- Reconstructing a node's source by slicing `start`–`end` yields the original bytes exactly.
- Text-node content is never trimmed, normalized, or entity-decoded in place.

### `docx-xml-document`

| Field | Type | Meaning |
|-------|------|---------|
| `part-name` | string | Owning part |
| `source` | string | Immutable original string |
| `root` | `docx-xml-node` | Document element |
| `well-formed` | boolean | Parse result |
| `errors` | list | `(position . message)` pairs |

**Invariants**

- Serialization = apply a validated splice list to `source`; there is no tree printer.
- A document with `well-formed` nil is never edited (FR-005).

## Editing entities

### `docx-run` — run context for text mapping

| Field | Type | Meaning |
|-------|------|---------|
| `id` | integer | Stable ordinal within the paragraph |
| `start`/`end` | integer | Run element span |
| `text-span` | cons or nil | Span of the run's text content |
| `format-key` | string | Canonical digest of the run properties (`w:rPr`), used to decide merge refusal |

### `docx-paragraph`

| Field | Type | Meaning |
|-------|------|---------|
| `id` | integer | Stable ordinal in document order |
| `start`/`end` | integer | Paragraph element span |
| `runs` | list of `docx-run` | Text-bearing runs in order |
| `editable` | boolean | False when any protected structure is present (D10) |
| `protected-reason` | string or nil | User-facing reason, e.g. "tracked change" |

### `docx-segment` — buffer↔source mapping

| Field | Type | Meaning |
|-------|------|---------|
| `buffer-start`/`buffer-end` | integer | Region in the projection buffer |
| `part` | string | Owning part |
| `node-start`/`node-end` | integer | Text node span in the part source |
| `paragraph-id`/`run-id` | integer | Context for the cross-run rule |
| `editable` | boolean | Whether edits are authorized here |

### `docx-projection`

| Field | Type | Meaning |
|-------|------|---------|
| `segments` | list of `docx-segment` | Ordered, non-overlapping |
| `protected-ranges` | list of `(start end reason)` | Buffer ranges forced read-only |
| `buffer` | buffer | Projection buffer |
| `stale` | boolean | Set when the buffer text no longer matches the segments |

### `docx-op` — one authorized modification

| Field | Type | Meaning |
|-------|------|---------|
| `part` | string | Target part |
| `start`/`end` | integer | Byte range in the **original** part source |
| `replacement` | string | Bytes to substitute (empty for deletion) |
| `kind` | symbol | `insert`, `delete`, `replace` |
| `paragraph-id`/`run-id` | integer | Attribution |
| `authorized-span` | cons | The editable span the operation was checked against |
| `timestamp` | list | For the recovery manifest |

**Validation rules**

- `start` ≤ `end`, both within `authorized-span`, and `authorized-span` within one editable
  text node (FR-008, I2).
- Operations MUST NOT overlap; overlapping operations are an internal error, never merged.
- A `replace` whose span crosses runs with differing `format-key` is refused (clarified rule).

### `docx-session` — the editing session

| Field | Type | Meaning |
|-------|------|---------|
| `package` | `docx-package` | Loaded document |
| `source-path` | string | Absolute path |
| `fingerprint` | `docx-fingerprint` | Open-time identity |
| `projection` | `docx-projection` | Buffer map |
| `ops` | list of `docx-op` | Append-only operation log |
| `dirty-parts` | hash-table | Set of part names with operations |
| `state` | symbol | See lifecycle |
| `workspace` | `docx-workspace` | Recovery data |
| `read-only` | boolean | Inspection-only session |
| `blocked-reason` | string or nil | User-facing reason when a structural problem (parse failure, unsupported container) forces read-only mode; shown in the mode line and by `docx-inspect` |

### `docx-fingerprint`

| Field | Type | Meaning |
|-------|------|---------|
| `size` | integer | Bytes at open |
| `mtime` | list | `file-attributes` mtime |
| `sha256` | string | `secure-hash 'sha256` of the file |

**Rule**: a commit proceeds only if all three still match at pre-rename time (FR-014).

## Save entities

### `docx-candidate`

| Field | Type | Meaning |
|-------|------|---------|
| `path` | string | Staged temp path in the target directory |
| `entries` | list | Emission plan, in original order |
| `serialized-parts` | hash-table | part name → new bytes |
| `fingerprint-at-build` | `docx-fingerprint` | Source identity when built |

### `docx-check` / `docx-validation-report`

| Field | Type | Meaning |
|-------|------|---------|
| `name` | symbol | e.g. `zip-crc`, `content-types`, `preservation-bytes` |
| `status` | symbol | `pass`, `fail`, `skipped` |
| `detail` | string | Human-readable evidence |
| `fr` | string or nil | Requirement the check enforces |

`docx-validation-report` holds `checks`, `summary` (`pass` only if every check passes), and
`failed` (list). A `skipped` check blocks commit exactly like a `fail` (SC-010).

### `docx-workspace`

| Field | Type | Meaning |
|-------|------|---------|
| `root` | string | Per-document temp directory |
| `manifest-path` | string | `manifest.json` |
| `spilled-parts` | hash-table | part name → temp file path |
| `created-at` | list | Timestamp |
| `recovered` | boolean | Whether it was loaded from a previous session |

### Recovery manifest (JSON on disk)

```json
{
  "version": 1,
  "source": "/abs/path/report.docx",
  "fingerprint": {"size": 12345, "mtime": "...", "sha256": "..."},
  "created_at": "2026-12-04T10:00:00Z",
  "ops": [
    {"part": "/word/document.xml", "start": 812, "end": 820, "replacement": "fixed", "kind": "replace"}
  ],
  "dirty_parts": ["/word/document.xml"]
}
```

The manifest is written with `json-serialize` and is readable without Emacs, satisfying the
"recovery data available" clause of FR-013.

## Lifecycle state machine

```text
                 open (safe to edit)
   ┌──────────────────────────────────────────┐
   │                                          ▼
[unopened] ──open──► [inspecting] ──ok──► [editing] ──edit──► [dirty]
   │                     │                                   │
   │                     └──unsafe/unsupported──► [read-only] │
   │                                                          │
   │                                        save ◄────────────┘
   │                                          │
   │                          ┌───────────────┴───────────────┐
   │                          ▼                               ▼
   │                    [validating] ──pass──► [committed] ──► [closed]
   │                          │
   │                       fail/abort
   │                          ▼
   │                      [failed] ──retain workspace──► recovery available
   │                          │
   └──────────────────────────┴──reload/discard──► [editing] or [closed]
```

| From | Event | To | Guard |
|------|-------|----|-------|
| unopened | open | inspecting | file readable |
| inspecting | package unsafe | read-only | never editable |
| inspecting | scan ok | editing | main part found |
| editing | authorized op | dirty | op passes authorization |
| dirty | save | validating | — |
| validating | all checks pass + rename ok | committed | fingerprint matches |
| validating | any check fails | failed | original untouched |
| failed | user keeps working | dirty | workspace retained |
| failed | reload | editing | new fingerprint |
| any | close with dirty buffer | — | prompt; never auto-save |

## Cross-entity invariants

1. `session.ops` is append-only and ordered by buffer position; undo truncates the tail.
2. `dirty-parts` equals the set of `op.part` values, never inferred from comparison.
3. A part is serialized only if it is in `dirty-parts`, and only its own ops apply (I4).
4. Every untouched entry in the candidate is byte-identical in uncompressed content and
   retains its original compressed payload (I3).
5. `candidate.fingerprint-at-build` must equal the current source fingerprint, re-checked
   before rename.
6. A `committed` session has no remaining ops and no workspace directory.
