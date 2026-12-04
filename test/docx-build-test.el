;;; docx-build-test.el --- Tests for docx-build -*- lexical-binding: t; -*-

;;; Commentary:

;;; Code:

(require 'ert)
(require 'docx)
(require 'docx-zip)
(require 'docx-package)
(require 'docx-edit)
(require 'docx-build)
(require 'docx-test-helper)

(ert-deftest docx-build-test-preserves-untouched-entries ()
  "Untouched entries keep their bytes, order, and metadata."
  (docx-test-with-temp-dir dir
    (let* ((file (expand-file-name "doc.docx" dir))
           (candidate-file (expand-file-name "candidate.docx" dir)))
      (docx-test-write (docx-test-build-docx
                        (list (cons "word/custom.xml" "<custom/>")))
                       file)
      (let ((original (docx-zip-open file))
            (buffer (docx-open file)))
        (with-current-buffer buffer
          (goto-char (point-max))
          (insert "!")
          (let ((candidate (docx-build-candidate docx--session candidate-file)))
            (should (equal (docx-candidate-parts candidate)
                           '("word/document.xml")))
            (let ((written (docx-zip-open candidate-file)))
              (should (equal (docx-archive-order written)
                             (docx-archive-order original)))
              (should (equal (docx-zip-entry-content
                              written (docx-zip-entry written "word/custom.xml"))
                             (docx-zip-entry-content
                              original (docx-zip-entry original "word/custom.xml"))))
              (should (string-match-p
                       "Hello!"
                       (docx-zip-entry-content
                        written (docx-zip-entry written "word/document.xml"))))))
          (kill-buffer buffer))))))

(ert-deftest docx-build-test-serializes-only-edits ()
  "The serialized part differs from the original only at the edit."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir)))
      (docx-test-write (docx-test-build-docx) file)
      (let ((buffer (docx-open file)))
        (with-current-buffer buffer
          (goto-char (point-max))
          (insert "XY")
          (let* ((session docx--session)
                 (original (docx-package-part-bytes
                            (docx-session-package session) "word/document.xml"))
                 (built (docx-build-part-bytes session "word/document.xml")))
            (should (= (length built) (+ (length original) 2)))
            (should (string-match-p "<w:t>HelloXY</w:t>"
                                    (decode-coding-string built 'utf-8))))
          (kill-buffer buffer))))))

(ert-deftest docx-build-test-dirty-size-limit ()
  "A serialized part above the configured limit is refused."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir))
          (docx-max-dirty-part-size 100))
      (docx-test-write (docx-test-build-docx) file)
      (let ((buffer nil))
        (setq buffer (docx-open file))
        (with-current-buffer buffer
          (goto-char (point-max))
          (insert "!")
          ;; The limit is captured at open time, so rebuild the package view.
          (setf (docx-package-limits (docx-session-package docx--session))
                (docx-package-capture-limits))
          (should-error (docx-build-part-bytes docx--session "word/document.xml")
                        :type 'docx-validation-error)
          (kill-buffer buffer))))))

(provide 'docx-build-test)
;;; docx-build-test.el ends here
