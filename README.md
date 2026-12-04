# emacs-docx

Lossless editing of Microsoft Word `.docx` documents in Emacs.

`docx` opens a DOCX directly as an Office Open XML package, shows its text in a
buffer, and writes it back without converting it and without rewriting the parts
you did not touch. Document integrity outranks editing convenience: when the
package cannot prove an operation is safe, it refuses.

## Requirements

- Emacs 29.1 or later
- A local DOCX file
- No external programs

## Installation

```elisp
(add-to-list 'load-path "/path/to/emacs-docx")
(require 'docx)
```

Or install the file with `M-x package-install-file`.

## Usage

```elisp
(docx-open "/home/user/Documents/report.docx")
```

Edit text in ordinary paragraphs, then save with `C-c C-s`. Everything the
package cannot safely preserve is read-only and shown with the
`docx-protected` face.

| Key | Command |
|-----|---------|
| `C-c C-s` | `docx-save` |
| `C-c C-w` | `docx-save-as` |
| `C-c C-r` | `docx-revert` |
| `C-c C-v` | `docx-validate` |
| `C-c C-i` | `docx-inspect` |
| `C-c C-q` | `docx-close` |
| `q` | `quit-window` |

## What is guaranteed

A save either:

1. leaves the file completely untouched (no edits), or
2. writes a candidate that passes archive, package, and preservation checks and
   then replaces the file atomically.

Every entry whose part was not edited keeps its exact compressed bytes. Every
modification is confined to an authorized byte range in a specific part. If any
check fails or cannot be verified, nothing is committed and the workspace is
kept for recovery.

## Configuration

All options live in the `docx` group:

```elisp
(use-package docx
  :custom
  (docx-max-archive-size (* 25 1024 1024))
  (docx-keep-workspace-on-success t))
```

## Limitations

- Only text in ordinary paragraphs is editable.
- Formatting is preserved but not rendered.
- Modified parts are stored uncompressed.
- Crash durability depends on the filesystem; the recovery manifest is the
  safety net.
- Encrypted documents and ZIP64 archives are refused.

## Development

`package-lint` is the only dev-time dependency.

```bash
make test        # ERT in batch mode
make compile     # byte-compile, warnings are errors
make lint        # package-lint
make checkdoc    # documentation report
```

## License

GPL-3.0-or-later.
