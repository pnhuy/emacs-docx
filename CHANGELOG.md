# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and this project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-12-04

### Added

- `docx-mode`, a read-only projection of DOCX text with protected regions.
- `docx-open`, `docx-save`, `docx-save-as`, `docx-revert`, `docx-validate`,
  `docx-inspect`, and `docx-close`.
- Lossless ZIP reconstruction: untouched entries keep their original compressed
  bytes and metadata.
- Span-annotated OOXML parsing and byte-range splicing, so untouched XML is
  never re-serialized.
- Three-tier validation: archive integrity, package structure, and preservation
  verification.
- Transactional save with same-directory staging and atomic replacement.
- External-modification detection with reload, save-as, and explicit-overwrite
  choices.
- Recovery workspaces with a plain-JSON manifest.

### Known limitations

- Editing is limited to text in ordinary paragraphs.
- Modified parts are stored uncompressed.
- Encrypted documents and ZIP64 archives are refused.
