;;; docx.el --- Lossless DOCX editing -*- lexical-binding: t; -*-

;; Author: Huy Pham
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: wp, files, outlines
;; URL: https://github.com/pnhuy/emacs-docx
;;
;;; Commentary:
;;
;; Edit Microsoft Word DOCX documents in Emacs without converting them.
;; The package operates directly on the Office Open XML parts inside the
;; ZIP container and preserves every component the user did not modify.
;;
;; The public entry point is `docx-open'.  See README.md and the
;; quickstart for usage.
;;
;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'json)

(defconst docx-version "0.1.0"
  "Version of the docx package.")

;;; Error hierarchy

(define-error 'docx-error "DOCX error")

(define-error 'docx-unsupported-document
  "Unsupported DOCX document"
  'docx-error)

(define-error 'docx-unsafe-archive
  "Unsafe DOCX archive"
  'docx-error)

(define-error 'docx-parse-error
  "Malformed OOXML component"
  'docx-error)

(define-error 'docx-protected-region
  "Protected DOCX region"
  'docx-error)

(define-error 'docx-validation-error
  "DOCX validation failed"
  'docx-error)

(define-error 'docx-preservation-error
  "DOCX preservation invariant violated"
  'docx-validation-error)

(define-error 'docx-external-modification
  "DOCX source changed on disk"
  'docx-error)

(define-error 'docx-save-error
  "DOCX save failed"
  'docx-error)

;;; Customization

(defgroup docx nil
  "Lossless editing of Microsoft Word DOCX documents."
  :group 'wp
  :prefix "docx-"
  :link '(url-link "https://github.com/pnhuy/emacs-docx"))

(defcustom docx-max-archive-size (* 50 1024 1024)
  "Largest DOCX archive accepted, in bytes."
  :type 'integer
  :group 'docx
  :safe #'integerp)

(defcustom docx-max-total-uncompressed-size (* 500 1024 1024)
  "Largest total uncompressed size accepted, in bytes."
  :type 'integer
  :group 'docx
  :safe #'integerp)

(defcustom docx-max-entry-size (* 100 1024 1024)
  "Largest uncompressed archive entry accepted, in bytes."
  :type 'integer
  :group 'docx
  :safe #'integerp)

(defcustom docx-max-entry-count 10000
  "Largest number of archive entries accepted."
  :type 'integer
  :group 'docx
  :safe #'integerp)

(defcustom docx-max-compression-ratio 100
  "Largest allowed uncompressed/compressed ratio per archive entry."
  :type 'integer
  :group 'docx
  :safe #'integerp)

(defcustom docx-max-paragraphs 100000
  "Largest number of paragraphs projected into a buffer."
  :type 'integer
  :group 'docx
  :safe #'integerp)

(defcustom docx-max-dirty-part-size (* 32 1024 1024)
  "Largest single modified part the MVP will serialize, in bytes."
  :type 'integer
  :group 'docx
  :safe #'integerp)

(defcustom docx-workspace-root nil
  "Directory under which per-document workspaces are created.
When nil, use the variable `temporary-file-directory'."
  :type '(choice (const :tag "System temporary directory" nil) directory)
  :group 'docx)

(defcustom docx-keep-workspace-on-success nil
  "If non-nil, keep the workspace after a successful save."
  :type 'boolean
  :group 'docx)

(defcustom docx-confirm-external-overwrite t
  "Require confirmation before overwriting an externally modified file.
When nil, accepting the overwrite choice is enough."
  :type 'boolean
  :group 'docx)

(defcustom docx-protected-face 'docx-protected
  "Face used to display read-only DOCX regions."
  :type 'face
  :group 'docx)

(defface docx-protected
  '((((class color) (background light)) :background "#f5e6c8")
    (((class color) (background dark)) :background "#4a3c20")
    (t :inverse-video t))
  "Face for protected, read-only DOCX regions."
  :group 'docx)

;;; Session state

(defvar-local docx--session nil
  "The `docx-session' attached to the current buffer.")

(cl-defstruct (docx-session (:constructor docx-session-create))
  "State for one open DOCX document."
  package
  source-path
  fingerprint
  projection
  ops
  dirty-parts
  state
  workspace
  read-only
  blocked-reason)

;;; Load-time guard

(unless (version<= "29.1" emacs-version)
  (signal 'docx-unsupported-document
          (list (format "docx requires Emacs 29.1 or later; this is Emacs %s"
                        emacs-version))))

;;; Entry points

(declare-function docx-mode--open-session "docx-mode")
(declare-function docx-save-commit "docx-save")
(declare-function docx-save-as-file "docx-save")
(declare-function docx-save-revert "docx-save")
(declare-function docx-package-limit "docx-package")

(defun docx-limit (session option)
  "Return the value of OPTION captured for SESSION, or its global value."
  (let ((package (docx-session-package session)))
    (if package
        (docx-package-limit package option)
      (symbol-value option))))

;;;###autoload
(defun docx-open (file &optional read-only)
  "Open FILE, a DOCX document, for lossless editing.
When READ-ONLY is non-nil, open an inspection-only session.
Return the session buffer."
  (interactive "fDOCX file: \nP")
  (require 'docx-mode)
  (require 'docx-package)
  (require 'docx-project)
  (require 'docx-save)
  (require 'docx-validate)
  (let ((buffer (docx-mode--open-session (expand-file-name file) read-only)))
    (when (called-interactively-p 'interactive)
      (pop-to-buffer buffer))
    buffer))

;;;###autoload
(defun docx-save ()
  "Commit the current document's changes if every check passes."
  (interactive)
  (require 'docx-save)
  (docx-save-commit))

;;;###autoload
(defun docx-save-as (file)
  "Commit the current document's changes to FILE."
  (interactive "FSave DOCX as: ")
  (require 'docx-save)
  (docx-save-as-file (expand-file-name file)))

;;;###autoload
(defun docx-revert ()
  "Discard all pending changes in the current DOCX session."
  (interactive)
  (require 'docx-save)
  (docx-save-revert))

(provide 'docx)
;;; docx.el ends here
