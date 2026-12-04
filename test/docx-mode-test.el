;;; docx-mode-test.el --- Tests for docx-mode -*- lexical-binding: t; -*-

;;; Commentary:

;;; Code:

(require 'ert)
(require 'docx)
(require 'docx-mode)
(require 'docx-test-helper)

(ert-deftest docx-mode-test-renders-text-and-protects-newlines ()
  "The buffer shows paragraph text and paragraph separators are read-only."
  (docx-test-with-temp-dir dir
    (let* ((body (concat "<w:p><w:r><w:t>One</w:t></w:r></w:p>"
                         "<w:p><w:r><w:t>Two</w:t></w:r></w:p>"))
           (file (expand-file-name "doc.docx" dir))
           (buffer nil))
      (docx-test-write (docx-test-build-docx
                        (list (cons "word/document.xml" (docx-test-document body))))
                       file)
      (setq buffer (docx-open file))
      (with-current-buffer buffer
        (should (equal (buffer-string) "One\nTwo"))
        (should (eq major-mode 'docx-mode))
        (should-not buffer-read-only)
        (let ((newline (1+ (string-match "\n" (buffer-string)))))
          (should (eq (get-text-property newline 'read-only) t)))
        (kill-buffer buffer)))))

(ert-deftest docx-mode-test-protected-face-and-help ()
  "Protected regions carry the face and a reason."
  (docx-test-with-temp-dir dir
    (let* ((body "<w:p><w:ins><w:r><w:t>x</w:t></w:r></w:ins></w:p>")
           (file (expand-file-name "doc.docx" dir))
           (buffer nil))
      (docx-test-write (docx-test-build-docx
                        (list (cons "word/document.xml" (docx-test-document body))))
                       file)
      (setq buffer (docx-open file))
      (with-current-buffer buffer
        (should (eq (get-text-property (point-min) 'face) docx-protected-face))
        (should (string-match-p "tracked change"
                                (get-text-property (point-min) 'help-echo)))
        (kill-buffer buffer)))))

(ert-deftest docx-mode-test-read-only-session ()
  "A read-only session refuses buffer modification."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir))
          (buffer nil))
      (docx-test-write (docx-test-build-docx) file)
      (setq buffer (docx-open file t))
      (with-current-buffer buffer
        (should buffer-read-only)
        (should (docx-session-read-only docx--session))
        (should-error (insert "!") :type 'buffer-read-only)
        (kill-buffer buffer)))))

(ert-deftest docx-mode-test-inspect-lists-parts ()
  "The inventory lists every component."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir))
          (buffer nil))
      (docx-test-write (docx-test-build-docx) file)
      (setq buffer (docx-open file))
      (with-current-buffer buffer
        (let ((inventory (docx-inspect)))
          (with-current-buffer inventory
            (should (string-match-p "word/document.xml" (buffer-string)))
            (should (string-match-p "\\[Content_Types\\].xml" (buffer-string)))))
        (kill-buffer buffer)))))

(provide 'docx-mode-test)
;;; docx-mode-test.el ends here
