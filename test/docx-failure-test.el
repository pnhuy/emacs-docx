;;; docx-failure-test.el --- Failure injection for docx -*- lexical-binding: t; -*-

;;; Commentary:

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'docx)
(require 'docx-save)
(require 'docx-test-helper)

(defun docx-failure-test--hash (file)
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file)
    (secure-hash 'sha256 (current-buffer))))

(ert-deftest docx-failure-test-build-failure ()
  "A candidate build failure leaves the source untouched."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir)))
      (docx-test-write (docx-test-build-docx) file)
      (let ((before (docx-failure-test--hash file))
            (buffer (docx-open file)))
        (with-current-buffer buffer
          (goto-char (point-max))
          (insert "!")
          (cl-letf (((symbol-function 'docx-zip-write)
                     (lambda (&rest _) (error "injected write failure"))))
            (should-error (docx-save) :type 'docx-save-error))
          (should (equal (docx-failure-test--hash file) before))
          (kill-buffer buffer))))))

(ert-deftest docx-failure-test-validation-failure ()
  "A failing validation report blocks the rename."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir)))
      (docx-test-write (docx-test-build-docx) file)
      (let ((before (docx-failure-test--hash file))
            (buffer (docx-open file)))
        (with-current-buffer buffer
          (goto-char (point-max))
          (insert "!")
          (cl-letf (((symbol-function 'docx-validate-candidate)
                     (lambda (&rest _)
                       (docx-validation-report-create
                        :checks nil :failed '(injected) :outcome 'fail))))
            (should-error (docx-save) :type 'docx-validation-error))
          (should (equal (docx-failure-test--hash file) before))
          (kill-buffer buffer))))))

(ert-deftest docx-failure-test-process-termination-recovery ()
  "Edits recorded before a process dies are recoverable."
  (docx-test-with-temp-dir dir
    (let ((file (expand-file-name "doc.docx" dir))
          (emacs (expand-file-name invocation-name invocation-directory))
          (load-path-root (file-name-directory (locate-library "docx"))))
      (docx-test-write (docx-test-build-docx) file)
      (let ((code (format (concat "(progn (require 'docx) (require 'docx-save)"
                                  " (let ((b (docx-open %S)))"
                                  " (with-current-buffer b"
                                  " (goto-char (point-max)) (insert \"!\")"
                                  " (docx-save--ensure-workspace docx--session)"
                                  " (docx-save--write-manifest docx--session))))")
                          file)))
        (should (= 0 (call-process emacs nil nil nil "-Q" "--batch"
                                   "-L" load-path-root "-l" "docx"
                                   "--eval" code))))
      (let* ((descriptor (seq-find (lambda (item)
                                     (equal (plist-get item :source) file))
                                   (docx-list-recovery)))
             (workspace (and descriptor
                             (plist-get descriptor :workspace))))
        (should descriptor)
        (let ((recovered (docx-recover workspace)))
          (with-current-buffer recovered
            (should (equal (buffer-string) "Hello!"))
            (should (docx-edit-dirty-parts docx--session)))
          (ignore-errors (delete-directory workspace t))
          (kill-buffer recovered))))))

(provide 'docx-failure-test)
;;; docx-failure-test.el ends here
