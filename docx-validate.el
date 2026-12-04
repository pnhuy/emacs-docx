;;; docx-validate.el --- Validation for docx -*- lexical-binding: t; -*-

;;; Commentary:
;;
;; Three independent checks must pass before a candidate may replace the
;; source: archive integrity, package structure, and preservation of
;; every unmodified component.  A check that cannot run is recorded as
;; failed-to-verify and blocks the commit exactly like a failure.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'docx)
(require 'docx-zip)
(require 'docx-package)
(require 'docx-xml)
(require 'docx-build)

(cl-defstruct (docx-check (:constructor docx-check-create))
  "One validation check."
  name
  status
  detail
  fr)

(cl-defstruct (docx-validation-report (:constructor docx-validation-report-create))
  "The result of validating a candidate."
  checks
  outcome
  failed)

;;; Archive checks

(defun docx-validate--archive (candidate)
  "Validate CANDIDATE's archive structure and every entry's CRC."
  (let ((archive (docx-zip-open (docx-candidate-path candidate))))
    (dolist (entry (docx-zip-entries archive))
      (docx-zip-entry-content archive entry))
    archive))

;;; Package checks

(defun docx-validate--package (session candidate)
  "Validate CANDIDATE's package structure for SESSION."
  (let* ((archive (docx-zip-open (docx-candidate-path candidate)))
         (package (docx-package-load archive))
         (problems (docx-package-validate package)))
    (when problems
      (signal 'docx-validation-error (list (mapconcat #'identity problems "; "))))
    (docx-package-part-document package (docx-package-main-part package))
    (dolist (part (docx-candidate-parts candidate))
      (when (string-suffix-p ".xml" part)
        (docx-package-part-document package part)))
    (ignore session)
    package))

;;; Preservation checks

(defun docx-validate--content-types (package)
  "Return a canonical content-type list for PACKAGE."
  (sort (mapcar (lambda (declaration)
                  (list (docx-content-type-kind declaration)
                        (docx-content-type-part-name declaration)
                        (docx-content-type-type declaration)))
                (docx-package-content-types package))
        (lambda (a b) (string< (format "%S" a) (format "%S" b)))))

(defun docx-validate--relationships (package)
  "Return a canonical relationship list for PACKAGE."
  (let (result)
    (maphash (lambda (source rels)
               (push (cons source
                           (sort (mapcar (lambda (rel)
                                           (list (docx-rel-id rel)
                                                 (docx-rel-type rel)
                                                 (docx-rel-target rel)
                                                 (docx-rel-target-mode rel)))
                                         rels)
                                 (lambda (a b) (string< (format "%S" a)
                                                        (format "%S" b)))))
                     result))
             (docx-package-rels package))
    (sort result (lambda (a b) (string< (car a) (car b))))))

(defun docx-validate--preservation-problems (session candidate)
  "Return preservation problems for CANDIDATE against SESSION."
  (let* ((candidate-archive (docx-zip-open (docx-candidate-path candidate)))
         (package (docx-session-package session))
         (original (docx-package-archive package))
         (dirty (docx-candidate-parts candidate))
         (original-names (sort (docx-archive-order original) #'string<))
         (candidate-names (sort (docx-archive-order candidate-archive) #'string<))
         (problems nil))
    (unless (equal original-names candidate-names)
      (push "entry name set changed" problems))
    (dolist (name original-names)
      (unless (member name dirty)
        (let ((original-entry (docx-zip-entry original name))
              (candidate-entry (docx-zip-entry candidate-archive name)))
          (unless (and original-entry candidate-entry
                       (string= (docx-zip-entry-content original original-entry)
                                (docx-zip-entry-content candidate-archive candidate-entry)))
            (push (format "unmodified part changed: %s" name) problems)))))
    (let ((candidate-package (docx-package-load candidate-archive)))
      (unless (equal (docx-validate--content-types package)
                     (docx-validate--content-types candidate-package))
        (push "content-type declarations changed" problems))
      (unless (equal (docx-validate--relationships package)
                     (docx-validate--relationships candidate-package))
        (push "relationship graph changed" problems))
      (unless (equal (docx-package-main-part package)
                     (docx-package-main-part candidate-package))
        (push "main document part changed" problems)))
    (nreverse problems)))

;;; Report assembly

(defun docx-validate-candidate (session candidate)
  "Validate CANDIDATE built from SESSION and return a report."
  (let ((checks nil)
        (candidate-archive nil))
    (cl-flet ((record (name status detail fr)
                (push (docx-check-create
                       :name name :status status :detail detail :fr fr)
                      checks)))
      (condition-case err
          (let ((archive (docx-validate--archive candidate)))
            (setq candidate-archive archive)
            (record 'zip-integrity 'pass "archive structure and CRCs are valid" "FR-015"))
        (docx-error
         (record 'zip-integrity 'fail (error-message-string err) "FR-015")))
      (condition-case err
          (progn (docx-validate--package session candidate)
                 (record 'package-integrity 'pass
                         "content types and relationships are valid" "FR-016"))
        (docx-error
         (record 'package-integrity 'fail (error-message-string err) "FR-016")))
      (condition-case err
          (if (null candidate-archive)
              (record 'preservation 'fail "candidate archive unavailable" "FR-017")
            (let ((problems (docx-validate--preservation-problems
                             session candidate)))
              (if problems
                  (record 'preservation 'fail
                          (mapconcat #'identity problems "; ") "FR-017")
                (record 'preservation 'pass
                        "every unmodified component is unchanged" "FR-017"))))
        (docx-error
         (record 'preservation 'fail (error-message-string err) "FR-017"))))
    (let* ((checks (nreverse checks))
           (failed (seq-filter (lambda (check)
                                 (not (eq (docx-check-status check) 'pass)))
                               checks)))
      (docx-validation-report-create
       :checks checks
       :failed failed
       :outcome (if failed 'fail 'pass)))))

(defun docx-validation-report-summary (report)
  "Return a one-line summary of REPORT."
  (let ((checks (docx-validation-report-checks report))
        (passed 0) (failed 0) (skipped 0))
    (dolist (check checks)
      (pcase (docx-check-status check)
        ('pass (setq passed (1+ passed)))
        ('skipped (setq skipped (1+ skipped)))
        (_ (setq failed (1+ failed)))))
    (format "%d passed, %d failed, %d skipped"
            passed failed skipped)))

(defun docx-validate--display (report)
  "Display REPORT in a read-only buffer and echo its summary."
  (let ((buffer (get-buffer-create "*docx-validation*")))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (format "DOCX validation: %s\n\n"
                        (docx-validation-report-summary report)))
        (dolist (check (docx-validation-report-checks report))
          (insert (format "[%s] %s (%s)\n    %s\n\n"
                          (pcase (docx-check-status check)
                            ('pass "PASS") ('skipped "SKIP") (_ "FAIL"))
                          (docx-check-name check)
                          (or (docx-check-fr check) "-")
                          (docx-check-detail check))))
        (special-mode)))
    (display-buffer buffer)
    (message "DOCX validation: %s" (docx-validation-report-summary report))
    report))

(defun docx-validate ()
  "Validate the current document without committing."
  (interactive)
  (unless docx--session
    (user-error "No DOCX session in this buffer"))
  (let* ((session docx--session)
         (staging (docx-build-staging-path (docx-session-source-path session))))
    (unwind-protect
        (let ((report (docx-validate-candidate
                       session (docx-build-candidate session staging))))
          (when (docx-validation-report-failed report)
            (message "DOCX validation failed; nothing was written"))
          (docx-validate--display report)
          report)
      (ignore-errors (delete-file staging)))))

(provide 'docx-validate)
;;; docx-validate.el ends here
