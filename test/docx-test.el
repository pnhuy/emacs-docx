;;; docx-test.el --- ERT suite loader for docx -*- lexical-binding: t; -*-

;;; Commentary:
;;
;; Loads the helper and every `docx-*-test.el' file in this directory.
;; Run with:
;;   emacs -Q --batch -L . -l test/docx-test.el -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'docx)

(let* ((this (or load-file-name buffer-file-name))
       (dir (file-name-directory this)))
  (load (expand-file-name "docx-test-helper.el" dir) nil t)
  (dolist (file (directory-files dir t "^docx-.*-test\\.el$"))
    (unless (string= (file-name-nondirectory file) "docx-test.el")
      (load file nil t))))

(ert-deftest docx-test-loads ()
  "The package loads and provides its feature."
  (should (featurep 'docx)))

(provide 'docx-test)
;;; docx-test.el ends here
