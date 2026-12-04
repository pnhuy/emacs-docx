;;; docx-integration-test.el --- End-to-end tests for docx -*- lexical-binding: t; -*-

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

(defun docx-integration--hash (file)
  "Return the SHA-256 of FILE."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file)
    (secure-hash 'sha256 (current-buffer))))

(defun docx-integration--entry (file name)
  "Return the uncompressed bytes of NAME in FILE."
  (let* ((archive (docx-zip-open file))
         (entry (docx-zip-entry archive name)))
    (and entry (docx-zip-entry-content archive entry))))

(defun docx-integration--write (parts file)
  "Write a DOCX built from PARTS to FILE."
  (docx-test-write (docx-test-build-docx parts) file))

(defun docx-integration--edit (file text)
  "Open FILE, insert TEXT at the end, and return the session buffer."
  (let ((buffer (docx-open file)))
    (with-current-buffer buffer
      (goto-char (point-max))
      (insert text))
    buffer))

(ert-deftest docx-integration-test-open-close-preserves-bytes ()
  "Opening and closing without edits leaves the file byte-identical."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir)))
      (docx-integration--write nil file)
      (let ((before (docx-integration--hash file))
            (document-before (docx-integration--entry file "word/document.xml"))
            (rels-before (docx-integration--entry file "_rels/.rels")))
        (let ((buffer (docx-open file)))
          (with-current-buffer buffer
            (should (equal (buffer-string) "Hello"))
            (should (equal (docx-save) :unchanged))
            (docx-close)))
        (should (equal (docx-integration--hash file) before))
        (should (equal (docx-integration--entry file "word/document.xml")
                       document-before))
        (should (equal (docx-integration--entry file "_rels/.rels")
                       rels-before))))))

(ert-deftest docx-integration-test-edit-and-save ()
  "Editing text changes only the edited document part."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir)))
      (docx-integration--write nil file)
      (let ((before-ct (docx-integration--entry file "[Content_Types].xml"))
            (before-rels (docx-integration--entry file "_rels/.rels")))
        (let ((buffer (docx-integration--edit file "!")))
          (with-current-buffer buffer
            (should (equal (buffer-string) "Hello!"))
            (should (equal (docx-save) :saved))
            (docx-close)))
        (should (equal (docx-integration--entry file "[Content_Types].xml")
                       before-ct))
        (should (equal (docx-integration--entry file "_rels/.rels")
                       before-rels))
        (should (string-match-p "Hello!"
                                (docx-integration--entry file "word/document.xml")))
        (let ((buffer (docx-open file)))
          (with-current-buffer buffer
            (should (equal (buffer-string) "Hello!"))
            (docx-close)))))))

(ert-deftest docx-integration-test-unknown-parts-survive ()
  "Unknown XML parts are preserved byte-for-byte across an edit."
  (docx-test-with-temp-dir dir
    (let* ((custom "<custom>keep me</custom>")
           (file (expand-file-name "doc.docx" dir)))
      (docx-integration--write (list (cons "word/custom.xml" custom)) file)
      (let ((buffer (docx-integration--edit file "!")))
        (with-current-buffer buffer
          (docx-save)
          (docx-close)))
      (should (equal (docx-integration--entry file "word/custom.xml")
                     (string-to-unibyte custom))))))

(ert-deftest docx-integration-test-noop-save-does-not-touch-file ()
  "A save without edits writes nothing."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir)))
      (docx-integration--write nil file)
      (let ((before (file-attribute-modification-time (file-attributes file)))
            (buffer (docx-open file)))
        (with-current-buffer buffer
          (should (eq (docx-save) :unchanged)))
        (should (equal (file-attribute-modification-time (file-attributes file))
                       before))
        (kill-buffer buffer)))))

(ert-deftest docx-integration-test-protected-edit-is-refused ()
  "An edit inside a protected structure signals `docx-protected-region'."
  (docx-test-with-temp-dir dir
    (let* ((body "<w:p><w:ins><w:r><w:t>x</w:t></w:r></w:ins></w:p>")
           (file (expand-file-name "doc.docx" dir)))
      (docx-integration--write (list (cons "word/document.xml"
                                           (docx-test-document body)))
                               file)
      (let ((buffer (docx-open file)))
        (with-current-buffer buffer
          (should-not (docx-edit-dirty-parts docx--session))
          (let ((inhibit-read-only t))
            (goto-char (point-min))
            (should-error (insert "!") :type 'docx-protected-region))
          (should (equal (buffer-string) "x"))
          (kill-buffer buffer))))))

(ert-deftest docx-integration-test-external-modification ()
  "A save over an externally changed file is refused."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir)))
      (docx-integration--write nil file)
      (let ((buffer (docx-integration--edit file "!")))
        (with-current-buffer buffer
          (docx-test-write (docx-test-build-docx
                            (list (cons "word/document.xml"
                                        (docx-test-document
                                         "<w:p><w:r><w:t>Other</w:t></w:r></w:p>"))))
                           file)
          (let ((external (docx-integration--hash file)))
            (should-error (docx-save) :type 'docx-external-modification)
            (should (equal (docx-integration--hash file) external)))
          (kill-buffer buffer))))))

(ert-deftest docx-integration-test-rename-failure-keeps-original ()
  "A rename failure leaves the source untouched and the workspace behind."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir)))
      (docx-integration--write nil file)
      (let ((before (docx-integration--hash file))
            (buffer (docx-integration--edit file "!")))
        (with-current-buffer buffer
          (cl-letf (((symbol-function 'rename-file)
                     (lambda (&rest _) (error "injected rename failure"))))
            (should-error (docx-save) :type 'docx-save-error))
          (should (equal (docx-integration--hash file) before))
          (should (docx-session-workspace docx--session))
          (should (file-directory-p
                   (docx-workspace-root (docx-session-workspace docx--session))))
          (kill-buffer buffer))))))

(ert-deftest docx-integration-test-validation-failure-blocks-commit ()
  "A failed validation report prevents the rename."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir)))
      (docx-integration--write nil file)
      (let ((before (docx-integration--hash file))
            (buffer (docx-integration--edit file "!")))
        (with-current-buffer buffer
          (cl-letf (((symbol-function 'docx-validate-candidate)
                     (lambda (&rest _)
                       (docx-validation-report-create
                        :checks nil :failed '(injected) :outcome 'fail))))
            (should-error (docx-save) :type 'docx-validation-error))
          (should (equal (docx-integration--hash file) before))
          (kill-buffer buffer))))))

(ert-deftest docx-integration-test-recovery-restores-edits ()
  "A retained workspace can be recovered after a failed save."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir)))
      (docx-integration--write nil file)
      (let ((buffer (docx-integration--edit file "!")))
        (with-current-buffer buffer
          (cl-letf (((symbol-function 'rename-file)
                     (lambda (&rest _) (error "injected rename failure"))))
            (ignore-errors (docx-save)))
          (let* ((workspace (docx-workspace-root
                             (docx-session-workspace docx--session)))
                 (descriptor (seq-find (lambda (item)
                                         (equal (file-name-as-directory
                                                 (plist-get item :workspace))
                                                workspace))
                                       (docx-list-recovery))))
            (should descriptor)
            (should (equal (plist-get descriptor :source) file))
            (let ((recovered (docx-recover workspace)))
              (with-current-buffer recovered
                (should (equal (buffer-string) "Hello!"))
                (should (docx-edit-dirty-parts docx--session)))
              (ignore-errors (delete-directory workspace t))
              (kill-buffer recovered)))
          (kill-buffer buffer))))))

(provide 'docx-integration-test)
;;; docx-integration-test.el ends here
