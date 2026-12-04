;;; docx-save-test.el --- Tests for docx-save -*- lexical-binding: t; -*-

;;; Commentary:

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'docx)
(require 'docx-zip)
(require 'docx-package)
(require 'docx-edit)
(require 'docx-save)
(require 'docx-test-helper)

(ert-deftest docx-save-test-fingerprint-detects-change ()
  "Fingerprints change when the file changes."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir)))
      (docx-test-write (docx-test-build-docx) file)
      (let ((before (docx-save--fingerprint file)))
        (should (docx-save--fingerprint-equal-p before
                                                (docx-save--fingerprint file)))
        (docx-test-write (docx-test-build-docx
                          (list (cons "word/extra.xml" "<x/>")))
                         file)
        (should-not (docx-save--fingerprint-equal-p
                     before (docx-save--fingerprint file)))))))

(ert-deftest docx-save-test-spill-and-restore ()
  "Spilling a part to the workspace and restoring it round-trips."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir))
          (buffer nil))
      (docx-test-write (docx-test-build-docx) file)
      (setq buffer (docx-open file))
      (with-current-buffer buffer
        (let* ((session docx--session)
               (original (docx-package-part-bytes
                          (docx-session-package session) "word/document.xml"))
               (path (docx-save--spill-part session "word/document.xml")))
          (should (file-exists-p path))
          (let ((record (docx-package-part (docx-session-package session)
                                           "word/document.xml")))
            (setf (docx-part-original-bytes record) nil))
          (should (equal (docx-save--restore-part session "word/document.xml")
                         original))))
      (kill-buffer buffer))))

(ert-deftest docx-save-test-manifest-roundtrip ()
  "The manifest records the source and the derived operations."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir))
          (buffer nil))
      (docx-test-write (docx-test-build-docx) file)
      (setq buffer (docx-open file))
      (with-current-buffer buffer
        (goto-char (point-max))
        (insert "!")
        (let* ((session docx--session)
               (workspace (docx-workspace-root
                           (docx-save--ensure-workspace session)))
               (path (docx-save--write-manifest session))
               (manifest (docx-save--read-manifest workspace)))
          (should (file-exists-p path))
          (should (equal (plist-get manifest :source) file))
          (should (equal (plist-get manifest :dirty_parts)
                         '("word/document.xml")))
          (should (equal (length (plist-get manifest :ops)) 1))
          (should (equal (plist-get (car (plist-get manifest :ops)) :part)
                         "word/document.xml"))))
      (kill-buffer buffer))))

(ert-deftest docx-save-test-revert-discards-edits ()
  "Revert restores the original projection and clears the dirty set."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir))
          (buffer nil))
      (docx-test-write (docx-test-build-docx) file)
      (setq buffer (docx-open file))
      (with-current-buffer buffer
        (goto-char (point-max))
        (insert "!")
        (should (docx-edit-dirty-parts docx--session))
        (docx-save-revert)
        (should (equal (buffer-string) "Hello"))
        (should-not (docx-edit-dirty-parts docx--session)))
      (kill-buffer buffer))))

(provide 'docx-save-test)
;;; docx-save-test.el ends here
