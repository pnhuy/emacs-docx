;;; docx-validate-test.el --- Tests for docx-validate -*- lexical-binding: t; -*-

;;; Commentary:

;;; Code:

(require 'ert)
(require 'docx)
(require 'docx-zip)
(require 'docx-package)
(require 'docx-edit)
(require 'docx-build)
(require 'docx-validate)
(require 'docx-test-helper)

(defun docx-validate-test--candidate (dir &optional edit)
  "Create a session in DIR with EDIT applied and return (SESSION CANDIDATE)."
  (let* ((file (expand-file-name "doc.docx" dir))
         (candidate-file (expand-file-name "candidate.docx" dir)))
    (docx-test-write (docx-test-build-docx
                      (list (cons "word/custom.xml" "<custom/>")))
                     file)
    (let ((buffer (docx-open file)))
      (with-current-buffer buffer
        (when edit
          (goto-char (point-max))
          (insert edit))
        (let ((candidate (docx-build-candidate docx--session candidate-file)))
          (list docx--session candidate buffer))))))

(ert-deftest docx-validate-test-valid-candidate-passes ()
  "A correctly built candidate passes every tier."
  (docx-test-with-temp-dir dir
    (let* ((pair (docx-validate-test--candidate dir "!"))
           (session (nth 0 pair))
           (candidate (nth 1 pair))
           (buffer (nth 2 pair)))
      (let ((report (docx-validate-candidate session candidate)))
        (should (eq (docx-validation-report-outcome report) 'pass))
        (should-not (docx-validation-report-failed report))
        (should (equal (docx-validation-report-summary report)
                       "3 passed, 0 failed, 0 skipped")))
      (kill-buffer buffer))))

(ert-deftest docx-validate-test-detects-mutated-untouched-part ()
  "Changing an unmodified part fails the preservation tier."
  (docx-test-with-temp-dir dir
    (let* ((pair (docx-validate-test--candidate dir "!"))
           (session (nth 0 pair))
           (candidate (nth 1 pair))
           (buffer (nth 2 pair))
           (archive (docx-zip-open (docx-candidate-path candidate))))
      ;; Rewrite an untouched part inside the candidate.
      (docx-zip-write archive (docx-candidate-path candidate)
                      (list (cons "word/custom.xml" "<custom>tampered</custom>")))
      (let ((report (docx-validate-candidate session candidate)))
        (should (eq (docx-validation-report-outcome report) 'fail))
        (should (seq-find (lambda (check)
                            (and (eq (docx-check-name check) 'preservation)
                                 (eq (docx-check-status check) 'fail)))
                          (docx-validation-report-checks report))))
      (kill-buffer buffer))))

(ert-deftest docx-validate-test-detects-broken-zip ()
  "A truncated candidate fails the archive tier."
  (docx-test-with-temp-dir dir
    (let* ((pair (docx-validate-test--candidate dir "!"))
           (session (nth 0 pair))
           (candidate (nth 1 pair))
           (buffer (nth 2 pair))
           (path (docx-candidate-path candidate))
           (bytes (docx-test-read path)))
      (docx-test-write (substring bytes 0 (/ (length bytes) 2)) path)
      (let ((report (docx-validate-candidate session candidate)))
        (should (seq-find (lambda (check)
                            (and (eq (docx-check-name check) 'zip-integrity)
                                 (eq (docx-check-status check) 'fail)))
                          (docx-validation-report-checks report))))
      (kill-buffer buffer))))

(ert-deftest docx-validate-test-skipped-blocks ()
  "A skipped check is counted as blocking."
  (let ((report (docx-validation-report-create
                 :checks (list (docx-check-create :name 'only
                                                  :status 'skipped
                                                  :detail "cannot verify"))
                 :failed '(only)
                 :outcome 'fail)))
    (should (docx-validation-report-failed report))
    (should (equal (docx-validation-report-summary report)
                   "0 passed, 0 failed, 1 skipped"))))

(provide 'docx-validate-test)
;;; docx-validate-test.el ends here
