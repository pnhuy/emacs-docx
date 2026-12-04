<!-- SPECKIT START -->
Current plan: `specs/001-lossless-docx-editing/plan.md`

Project context:
- Emacs Lisp package, lexical-binding, minimum Emacs 29.1 (constitution v2.0.0).
- No required external binaries or runtime dependencies; ZIP and XML handling are pure Elisp
  (an optional `unzip -p` fallback exists only if the built-in zlib probe fails).
- Tests are ERT in batch mode: `emacs -Q --batch -L . -l test/docx-test.el -f ert-run-tests-batch-and-exit`
  (or `make test`, `make compile`, `make lint`).
- Read the plan before implementing. Preservation invariants I1–I5 are non-negotiable,
  and no commit may occur unless every validation check passes.

Supporting design artifacts live beside the plan: `research.md`, `data-model.md`,
`contracts/elisp-api.md`, `contracts/file-contract.md`, and `quickstart.md`.
<!-- SPECKIT END -->
