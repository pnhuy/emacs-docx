;;; docx-mode.el --- Major mode for docx -*- lexical-binding: t; -*-

;;; Commentary:
;;
;; Displays the editable projection of a DOCX document.  Editable text
;; nodes are writable; protected structures and paragraph separators are
;; read-only and carry the `docx-protected' face with a reason.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'docx)
(require 'docx-zip)
(require 'docx-package)
(require 'docx-project)
(require 'docx-edit)
(require 'docx-save)
(require 'docx-validate)

(defvar docx-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map text-mode-map)
    (define-key map (kbd "C-x C-s") #'docx-save)
    (define-key map (kbd "C-c C-s") #'docx-save)
    (define-key map (kbd "C-c C-w") #'docx-save-as)
    (define-key map (kbd "C-c C-r") #'docx-revert)
    (define-key map (kbd "C-c C-v") #'docx-validate)
    (define-key map (kbd "C-c C-i") #'docx-inspect)
    (define-key map (kbd "C-c C-q") #'docx-close)
    map)
  "Keymap for `docx-mode'.")

(define-derived-mode docx-mode text-mode "DOCX"
  "Major mode for lossless DOCX editing.
\\{docx-mode-map}"
  (setq-local buffer-read-only nil)
  (setq-local truncate-lines nil)
  (setq-local docx--session nil)
  (setq-local docx-edit--before-state nil))

;;; Rendering

(defun docx-mode--paragraph-texts (projection)
  "Return the buffer text pieces for PROJECTION, in document order."
  (let ((segments (docx-projection-segments projection))
        (pieces nil))
    (dolist (paragraph (docx-projection-paragraphs projection))
      (if (docx-paragraph-editable paragraph)
          (let (chunks)
            (while (and segments
                        (= (docx-segment-paragraph-id (car segments))
                           (docx-paragraph-id paragraph)))
              (push (docx-segment-text (pop segments)) chunks))
            (push (apply #'concat (nreverse chunks)) pieces))
        (push (docx-paragraph-text paragraph) pieces)))
    (nreverse pieces)))

(defun docx-mode--apply-properties (session)
  "Apply read-only properties and faces for SESSION's buffer."
  (let ((projection (docx-session-projection session))
        (inhibit-read-only t))
    (dolist (range (docx-projection-protected-ranges projection))
      (let ((start (1+ (nth 1 range)))
            (end (1+ (nth 2 range)))
            (reason (nth 3 range)))
        (add-text-properties start end
                             (list 'read-only t
                                   'rear-nonsticky t
                                   'face docx-protected-face
                                   'help-echo (format "Read-only: %s" reason)))))
    (save-excursion
      (goto-char (point-min))
      (while (search-forward "\n" nil t)
        (add-text-properties (1- (point)) (point)
                             '(read-only t rear-nonsticky t))))
    (setq buffer-read-only (docx-session-read-only session))))

(defun docx-mode--render-blocked (session)
  "Render SESSION's buffer when no projection is available."
  (let ((inhibit-read-only t))
    (insert (format "This document opened read-only.\n\nReason: %s\n\n"
                    (or (docx-session-blocked-reason session) "unsupported")))
    (docx-mode--insert-inventory session)
    (setq buffer-read-only t)
    (set-buffer-modified-p nil)))

(defun docx-mode--render (session)
  "Render SESSION into the current buffer."
  (let ((projection (docx-session-projection session))
        (inhibit-read-only t)
        (inhibit-modification-hooks t)
        (docx-edit--inhibit t)
        (saved-point (point)))
    (erase-buffer)
    (if (null projection)
        (docx-mode--render-blocked session)
      (let ((texts (docx-mode--paragraph-texts projection)))
        (insert (mapconcat #'identity texts "\n")))
      (setf (docx-projection-buffer projection) (current-buffer))
      (docx-edit--reflow projection)
      (docx-mode--apply-properties session)
      (set-buffer-modified-p nil)
      (unless (docx-session-read-only session)
        (docx-edit-attach session)))
    (goto-char (min saved-point (point-max)))))

;;; Inventory

(defun docx-mode--insert-inventory (session)
  "Insert the component inventory for SESSION at point."
  (let* ((package (docx-session-package session))
         (rels (docx-package-rels package)))
    (insert "Part\tType\tKind\tSize\tState\tRelationships\n")
    (dolist (entry (docx-zip-entries (docx-package-archive package)))
      (let* ((name (docx-entry-name entry))
             (part (docx-package-part package name)))
        (insert (format "%s\t%s\t%s\t%d\t%s\t%d\n"
                        name
                        (or (docx-part-content-type part) "-")
                        (or (docx-part-kind part) 'unsupported)
                        (docx-entry-uncompressed-size entry)
                        (or (docx-part-state part) 'unsupported)
                        (length (gethash name rels))))))))

(defun docx-inspect ()
  "Display a read-only inventory of the current document's components."
  (interactive)
  (unless docx--session
    (user-error "No DOCX session in this buffer"))
  (let ((session docx--session)
        (buffer (get-buffer-create "*docx-inspect*")))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (docx-mode--insert-inventory session)
        (special-mode)))
    (display-buffer buffer)
    buffer))

;;; Opening and closing

(defun docx-mode--open-session (file read-only)
  "Open FILE for lossless editing and return its buffer.
When READ-ONLY is non-nil, open an inspection-only session."
  (let* ((archive (docx-zip-open file))
         (package (docx-package-load archive))
         (session (docx-session-create
                   :package package
                   :source-path file
                   :fingerprint (docx-save--fingerprint file)
                   :ops nil
                   :dirty-parts (make-hash-table :test #'equal)
                   :state (if read-only 'read-only 'editing)
                   :read-only read-only)))
    (docx-save--ensure-workspace session)
    (let ((buffer (get-buffer-create
                   (generate-new-buffer-name
                    (format "*docx: %s*" (file-name-nondirectory file))))))
      (with-current-buffer buffer
        (docx-mode)
        (setq-local docx--session session)
        (setf (docx-session-projection session)
              (condition-case err
                  (docx-project-build package)
                (docx-parse-error
                 (setf (docx-session-read-only session) t
                       (docx-session-state session) 'read-only
                       (docx-session-blocked-reason session)
                       (error-message-string err))
                 nil)))
        (docx-mode--render session)
        (goto-char (point-min)))
      buffer)))

(defun docx-close ()
  "Close the current DOCX session."
  (interactive)
  (unless docx--session
    (user-error "No DOCX session in this buffer"))
  (when (and (buffer-modified-p)
             (not (yes-or-no-p "Discard unsaved changes? ")))
    (user-error "Close cancelled"))
  (let ((session docx--session))
    (when (and (not (buffer-modified-p))
               (docx-session-workspace session))
      (ignore-errors
        (delete-directory (docx-workspace-root (docx-session-workspace session)) t)))
    (kill-buffer (current-buffer))
    (message "Closed DOCX session")))

(provide 'docx-mode)
;;; docx-mode.el ends here
