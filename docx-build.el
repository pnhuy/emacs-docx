;;; docx-build.el --- Candidate reconstruction for docx -*- lexical-binding: t; -*-

;;; Commentary:
;;
;; Reconstructs a candidate archive by copying every untouched entry's
;; compressed payload verbatim and serializing only the parts that were
;; edited.  A part is serialized by applying its derived splices to the
;; immutable original bytes, so bytes outside an edited text node are
;; never touched.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'docx)
(require 'docx-zip)
(require 'docx-package)
(require 'docx-xml)
(require 'docx-edit)

(cl-defstruct (docx-candidate (:constructor docx-candidate-create))
  "A staged candidate document."
  path
  replacements
  parts
  fingerprint-at-build)

(defun docx-build-part-bytes (session part)
  "Return the serialized bytes of PART for SESSION."
  (let* ((package (docx-session-package session))
         (original (docx-package-part-bytes package part))
         (operations (docx-edit-part-operations session part))
         (result (docx-xml-splice original operations))
         (limit (docx-package-limit package 'docx-max-dirty-part-size)))
    (when (> (length result) limit)
      (signal 'docx-validation-error
              (list (format "serialized %s is %d bytes, above the %d byte limit"
                            part (length result) limit))))
    result))

(defun docx-build-staging-path (source)
  "Return a candidate path in the directory of SOURCE."
  (let* ((directory (file-name-directory source))
         (base (file-name-nondirectory source))
         (token (substring (secure-hash 'sha256
                                        (format "%s-%s-%s"
                                                source (float-time) (random)))
                           0 12)))
    (expand-file-name (format ".%s.%s.tmp" base token) directory)))

(defun docx-build-candidate (session destination)
  "Build SESSION's candidate at DESTINATION and return a `docx-candidate'."
  (let* ((package (docx-session-package session))
         (parts (docx-edit-dirty-parts session))
         (replacements
          (mapcar (lambda (part)
                    (cons part (docx-build-part-bytes session part)))
                  parts))
         (candidate (docx-candidate-create
                     :path destination
                     :replacements replacements
                     :parts parts
                     :fingerprint-at-build
                     (docx-session-fingerprint session))))
    (docx-zip-write (docx-package-archive package) destination replacements)
    (setf (docx-candidate-path candidate) destination)
    candidate))

(provide 'docx-build)
;;; docx-build.el ends here
