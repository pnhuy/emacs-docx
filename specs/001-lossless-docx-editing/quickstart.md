# Quickstart: Lossless DOCX Editing in Emacs

**Feature**: `001-lossless-docx-editing` | **Date**: 2026-12-04

## Requirements

- Emacs 29.1 or later
- A local DOCX file
- No external programs (no `unzip`, no `zip`, no LibreOffice)

## Installation

From this repository:

```elisp
(add-to-list 'load-path "/path/to/emacs-docx")
(require 'docx)
```

If installed as a package, `(require 'docx)` is enough; all commands are autoloaded.

## Opening a document

```elisp
(docx-open "/home/user/Documents/report.docx")
```

Interactively, `M-x docx-open` prompts for a file. The buffer shows the document's text;
everything the package cannot safely edit is read-only and highlighted with the
`docx-protected` face.

To inspect without any possibility of editing:

```elisp
(docx-open "/home/user/Documents/report.docx" t)
```

## Editing

Type in a normal paragraph. Insertions are attributed to the run where the cursor started;
deletions are removed from the runs that own the characters. If an edit would merge runs with
different formatting, the package refuses it instead of silently flattening the text:

```text
docx-protected-region: Refusing to merge runs with different formatting
at "document.xml" (paragraph 12). Edit within one run instead.
```

Fields, tracked changes, content controls, hyperlinks, comments, bookmarks, tables, drawings,
and embedded objects are read-only for the MVP. The `help-echo` on a protected range names the
structure.

## Saving

```elisp
(docx-save)
```

or `C-c C-s`. What happens, in order:

1. The source fingerprint is checked. If the file changed on disk, the save stops and offers:
   reload from disk, save to a new file, or overwrite after confirmation.
2. A candidate is written to a temporary file **in the same directory** as the source.
3. Archive, package, and preservation checks run.
4. Only if all pass is the candidate renamed over the source.

If nothing was edited, `docx-save` returns `:unchanged` and does not touch the file at all.

Save elsewhere with:

```elisp
(docx-save-as "/home/user/Documents/report-edited.docx")
```

## Validating without saving

```elisp
(docx-validate)
```

or `C-c C-v`. This builds a candidate in the workspace, runs every check, and returns a
report you can print:

```elisp
(let ((report (docx-validate)))
  (message "Validation: %s"
           (docx-validation-report-summary report)))
```

A report with a failed or skipped check can never be committed.

## Inspecting the package

```elisp
(docx-inspect)
```

or `C-c C-i`. The inventory lists every part with its content type, size, kind, and whether it
has been modified. Unknown parts appear as `unsupported` and are preserved verbatim.

## Reverting and closing

```elisp
(docx-revert)   ; C-c C-r
(docx-close)    ; C-c C-q
```

`docx-close` prompts when the session is dirty and never saves implicitly.

## Recovering after a failed save

A failed save leaves the original file untouched and keeps the working data:

```elisp
(docx-list-recovery)
;; => ((:workspace "/tmp/docx-8f3a2c/" :source "/home/user/Documents/report.docx"
;;      :created-at (27400 12345 0 0) :dirty-parts ("/word/document.xml")
;;      :source-exists t))

(docx-recover "/tmp/docx-8f3a2c/")
```

The manifest is plain JSON at `<workspace>/manifest.json`, so recovery is possible even
without Emacs.

When you no longer need it:

```elisp
(docx-discard-recovery "/tmp/docx-8f3a2c/")
```

## Configuration

All options live in the `docx` customization group (`M-x customize-group RET docx`).

```elisp
(use-package docx
  :custom
  ;; Refuse documents larger than 25 MB.
  (docx-max-archive-size (* 25 1024 1024))
  ;; Keep working data after a successful save (default nil).
  (docx-keep-workspace-on-success t)
  ;; Put workspaces on a fast local disk.
  (docx-workspace-root "/var/tmp/docx-workspaces/")
  ;; Skip the extra overwrite confirmation when accepting an external change.
  (docx-confirm-external-overwrite nil))
```

Limits are read when a document is opened, so changing them never affects an open session.

## Keybindings

| Key | Command |
|-----|---------|
| `C-c C-s` | `docx-save` |
| `C-c C-w` | `docx-save-as` |
| `C-c C-r` | `docx-revert` |
| `C-c C-v` | `docx-validate` |
| `C-c C-i` | `docx-inspect` |
| `C-c C-q` | `docx-close` |
| `q` | `quit-window` |

The package installs no global keys. Add your own if you prefer:

```elisp
(keymap-set global-map "C-c d" #'docx-open)
```

## Running the tests

```bash
make test        # ERT in batch mode
make compile     # byte-compile, warnings are errors
make lint        # package-lint and checkdoc
```

Equivalent to:

```bash
emacs -Q --batch -L . -l test/docx-test.el -f ert-run-tests-batch-and-exit
```

## Limitations (MVP)

- Only text in ordinary paragraphs is editable.
- Formatting is preserved but not rendered.
- Modified parts are stored uncompressed, so the file grows slightly.
- Crash durability depends on the filesystem; the recovery manifest is the safety net.
- Macro-enabled documents are editable, and their macros are preserved unexecuted.

## Troubleshooting

**"Unsupported document: archive uses unsupported compression method 12"**
The file uses bzip2/LZMA compression inside the ZIP. Re-save it with a tool that uses deflate,
or open a copy produced by Word or LibreOffice.

**"Unsupported document: package is encrypted"**
The file is password-protected. Remove the password in a word processor and save a plain copy;
the package does not attempt decryption and never opens an encrypted file partially.

**"Opened read-only: main document part is malformed"**
The text cannot be projected safely. The component inventory is available for inspection, and
saving is disabled. Repair the file in a word processor; the package will not rewrite it.

**"Refusing to edit: tracked change"**
The paragraph contains revision markup. Accept or reject revisions in a word processor first;
the package will not guess how to rewrite revision history.

**"Source changed on disk"**
Another program wrote the file. Choose reload, save-as, or explicit overwrite.

**"Validation failed: preservation-bytes"**
This should be impossible in normal use and indicates a bug. Keep the workspace, and report it
with the validation report attached.
