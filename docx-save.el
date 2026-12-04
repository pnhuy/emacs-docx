;;; docx-save.el --- Transactional save for docx -*- lexical-binding: t; -*-

;;; Commentary:
;;
;; Saving is transactional: a candidate is staged in the target's own
;; directory, validated, and only then renamed over the original.  The
;; source fingerprint is re-checked immediately before the rename.  Any
;; failure leaves the original untouched, keeps the workspace, and keeps
;; the user's edits available.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'json)
(require 'docx)
(require 'docx-zip)
(require 'docx-package)
(require 'docx-project)
(require 'docx-edit)
(require 'docx-build)
(require 'docx-validate)

(declare-function docx-mode--render "docx-mode")

;;; Fingerprints

(cl-defstruct (docx-fingerprint (:constructor docx-fingerprint-create))
  "Identity of a source file at open time."
  size
  mtime
  sha256)

(defun docx-save--fingerprint (path)
  "Return the `docx-fingerprint' of PATH."
  (let ((attributes (file-attributes path)))
    (docx-fingerprint-create
     :size (file-attribute-size attributes)
     :mtime (file-attribute-modification-time attributes)
     :sha256 (with-temp-buffer
               (set-buffer-multibyte nil)
               (insert-file-contents-literally path)
               (secure-hash 'sha256 (current-buffer))))))

(defun docx-save--fingerprint-equal-p (a b)
  "Return non-nil when fingerprints A and B match."
  (and a b
       (= (docx-fingerprint-size a) (docx-fingerprint-size b))
       (equal (docx-fingerprint-mtime a) (docx-fingerprint-mtime b))
       (equal (docx-fingerprint-sha256 a) (docx-fingerprint-sha256 b))))

;;; Workspaces

(cl-defstruct (docx-workspace (:constructor docx-workspace-create))
  "Recovery data for one open document."
  root
  manifest-path
  spilled-parts
  created-at
  recovered)

(defun docx-save--workspace-root ()
  "Return the directory under which workspaces are created."
  (let ((root (or docx-workspace-root temporary-file-directory)))
    (unless (file-directory-p root)
      (make-directory root t))
    root))

(defun docx-save--ensure-workspace (session)
  "Create SESSION's workspace when missing and return it."
  (or (docx-session-workspace session)
      (let ((workspace (docx-workspace-create
                        :root (file-name-as-directory
                               (make-temp-file
                                (expand-file-name "docx-" (docx-save--workspace-root))
                                t))
                        :manifest-path nil
                        :spilled-parts (make-hash-table :test #'equal)
                        :created-at (current-time)
                        :recovered nil)))
        (setf (docx-session-workspace session) workspace)
        workspace)))

(defun docx-save--part-file (workspace part)
  "Return the spill path for PART in WORKSPACE."
  (let ((name (replace-regexp-in-string
               "[/\\\\]" "!" (docx-package-normalize-name part))))
    (expand-file-name name (expand-file-name "parts/" (docx-workspace-root workspace)))))

(defun docx-save--spill-part (session part)
  "Spill PART's bytes to SESSION's workspace and return the path."
  (let* ((workspace (docx-save--ensure-workspace session))
         (path (docx-save--part-file workspace part))
         (bytes (docx-package-part-bytes (docx-session-package session) part)))
    (make-directory (file-name-directory path) t)
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (insert bytes)
      (let ((coding-system-for-write 'binary))
        (write-region (point-min) (point-max) path nil 'silent)))
    (puthash part path (docx-workspace-spilled-parts workspace))
    path))

(defun docx-save--restore-part (session part)
  "Restore a spilled PART into SESSION's package and return its bytes."
  (let* ((workspace (docx-session-workspace session))
         (path (and workspace (gethash part (docx-workspace-spilled-parts workspace)))))
    (when path
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (insert-file-contents-literally path)
        (let ((bytes (buffer-string))
              (record (docx-package-part (docx-session-package session) part)))
          (when record
            (setf (docx-part-original-bytes record) bytes
                  (docx-part-original-sha256 record) (secure-hash 'sha256 bytes)))
          bytes)))))

(defun docx-save--hex (string)
  "Return STRING encoded as lowercase hexadecimal."
  (mapconcat (lambda (byte) (format "%02x" byte)) (string-to-list string) ""))

(defun docx-save--unhex (hex)
  "Decode HEX into a unibyte string."
  (let (bytes (index 0))
    (while (< index (length hex))
      (push (string-to-number (substring hex index (+ index 2)) 16) bytes)
      (setq index (+ index 2)))
    (apply #'unibyte-string (nreverse bytes))))

(defun docx-save--manifest-object (session)
  "Return SESSION's manifest as a JSON-serializable object."
  (let (operations)
    (dolist (part (docx-edit-dirty-parts session))
      (dolist (operation (docx-edit-part-operations session part))
        (push (list :part part
                    :start (nth 0 operation)
                    :end (nth 1 operation)
                    :replacement (docx-save--hex (nth 2 operation)))
              operations)))
    (list :version 1
          :source (docx-session-source-path session)
          :fingerprint (list :size (docx-fingerprint-size
                                    (docx-session-fingerprint session))
                             :mtime (format-time-string
                                     "%Y-%m-%dT%H:%M:%SZ"
                                     (docx-fingerprint-mtime
                                      (docx-session-fingerprint session)) t)
                             :sha256 (docx-fingerprint-sha256
                                      (docx-session-fingerprint session)))
          :created_at (format-time-string "%Y-%m-%dT%H:%M:%SZ" nil t)
          :ops (vconcat (nreverse operations))
          :dirty_parts (vconcat (docx-edit-dirty-parts session)))))

(defun docx-save--write-manifest (session)
  "Write SESSION's recovery manifest."
  (let* ((workspace (docx-save--ensure-workspace session))
         (path (expand-file-name "manifest.json" (docx-workspace-root workspace)))
         (json (json-serialize (docx-save--manifest-object session))))
    (let ((coding-system-for-write 'utf-8))
      (with-temp-buffer
        (insert json)
        (write-region (point-min) (point-max) path nil 'silent)))
    (setf (docx-workspace-manifest-path workspace) path)
    path))

(defun docx-save--cleanup-workspace (session)
  "Remove SESSION's workspace unless the user asked to keep it."
  (let ((workspace (docx-session-workspace session)))
    (when (and workspace
               (not docx-keep-workspace-on-success)
               (file-directory-p (docx-workspace-root workspace)))
      (ignore-errors (delete-directory (docx-workspace-root workspace) t))
      (setf (docx-session-workspace session) nil))))

;;; External modifications

(defun docx-save--source-changed-p (session)
  "Return non-nil when SESSION's source changed on disk."
  (not (docx-save--fingerprint-equal-p
        (docx-save--fingerprint (docx-session-source-path session))
        (docx-session-fingerprint session))))

(defun docx-save--external-change (session)
  "Handle an external change to SESSION's source.
Signal `docx-external-modification' non-interactively.  Interactively,
offer reload, save-as, or explicit overwrite."
  (if noninteractive
      (signal 'docx-external-modification
              (list (format "%s changed on disk" (docx-session-source-path session))))
    (let ((choice (completing-read
                   "Source changed on disk. Action? "
                   '("reload" "save-as" "overwrite" "cancel") nil t)))
      (pcase choice
        ("reload"
         (docx-save--reload session (docx-session-source-path session))
         (signal 'docx-external-modification (list "reloaded from disk")))
        ("save-as"
         (let ((file (read-file-name "Save DOCX as: " nil nil nil
                                     (docx-session-source-path session))))
           (docx-save-as-file (expand-file-name file)))
         (signal 'docx-external-modification (list "saved to a new file")))
        ("overwrite"
         (when (and docx-confirm-external-overwrite
                    (not (yes-or-no-p "Overwrite the newer file on disk? ")))
           (signal 'docx-external-modification (list "cancelled")))
         (setf (docx-session-fingerprint session)
               (docx-save--fingerprint (docx-session-source-path session))))
        (_
         (signal 'docx-external-modification (list "cancelled")))))))

;;; Commit

(defun docx-save--reload (session destination)
  "Rebind SESSION to DESTINATION and rebuild its projection."
  (let* ((archive (docx-zip-open destination))
         (package (docx-package-load archive))
         (projection (docx-project-build package)))
    (setf (docx-session-package session) package
          (docx-session-source-path session) destination
          (docx-session-fingerprint session) (docx-save--fingerprint destination)
          (docx-session-projection session) projection
          (docx-session-dirty-parts session) (make-hash-table :test #'equal))
    (require 'docx-mode)
    (docx-mode--render session)
    :saved))

(defun docx-save--commit-to (session destination)
  "Build, validate, and commit SESSION's candidate to DESTINATION."
  (let* ((source (docx-session-source-path session))
         (staging (docx-build-staging-path destination)))
    (unwind-protect
        (let* ((candidate
                (condition-case err
                    (docx-build-candidate session staging)
                  (docx-error (signal (car err) (cdr err)))
                  (error
                   (signal 'docx-save-error
                           (list (format "candidate build failed: %s"
                                         (error-message-string err)))))))
               (report (docx-validate-candidate session candidate)))
          (when (docx-validation-report-failed report)
            (signal 'docx-validation-error
                    (list (format "candidate rejected: %s"
                                  (docx-validation-report-summary report)))))
          (when (and (equal destination source)
                     (docx-save--source-changed-p session))
            (signal 'docx-external-modification
                    (list "source changed before commit")))
          (ignore-errors (set-file-modes staging (file-modes source)))
          (condition-case err
              (rename-file staging destination t)
            (error
             (signal 'docx-save-error
                     (list (format "rename failed: %s"
                                   (error-message-string err))))))
          (docx-save--reload session destination)
          (docx-save--cleanup-workspace session)
          :saved)
      (ignore-errors (delete-file staging)))))

(defun docx-save-commit ()
  "Commit the current document's changes if every check passes."
  (unless docx--session
    (user-error "No DOCX session in this buffer"))
  (let ((session docx--session))
    (when (docx-session-read-only session)
      (signal 'docx-unsupported-document
              (list (or (docx-session-blocked-reason session)
                        "this document is read-only"))))
    (if (null (docx-edit-dirty-parts session))
        (progn (message "No changes to save") :unchanged)
      (when (docx-save--source-changed-p session)
        (docx-save--external-change session))
      (docx-save--ensure-workspace session)
      (docx-save--write-manifest session)
      (prog1 (docx-save--commit-to session
                                   (docx-session-source-path session))
        (message "Saved %s" (docx-session-source-path session))))))

(defun docx-save-as-file (file)
  "Commit the current document's changes to FILE."
  (unless docx--session
    (user-error "No DOCX session in this buffer"))
  (let ((session docx--session))
    (when (docx-session-read-only session)
      (signal 'docx-unsupported-document
              (list "this document is read-only")))
    (when (and (file-exists-p file)
               (not (yes-or-no-p (format "%s exists; overwrite? " file))))
      (signal 'docx-save-error (list "save cancelled")))
    (docx-save--ensure-workspace session)
    (docx-save--write-manifest session)
    (prog1 (docx-save--commit-to session file)
      (message "Saved %s" file))))

(defun docx-save-revert ()
  "Discard pending changes, reloading from disk when it changed."
  (unless docx--session
    (user-error "No DOCX session in this buffer"))
  (let ((session docx--session))
    (if (docx-save--source-changed-p session)
        (if noninteractive
            (signal 'docx-external-modification
                    (list "source changed on disk"))
          (when (yes-or-no-p "Source changed on disk; reload it? ")
            (docx-save--reload session (docx-session-source-path session))))
      (docx-edit-reset session))
    (message "Reverted %s" (docx-session-source-path session))
    :reverted))

;;; Recovery

(defun docx-save--read-manifest (workspace)
  "Read and return WORKSPACE's manifest plist, or nil."
  (let ((path (expand-file-name "manifest.json" workspace)))
    (when (file-readable-p path)
      (condition-case nil
          (json-parse-string
           (with-temp-buffer
             (insert-file-contents path)
             (buffer-string))
           :object-type 'plist :array-type 'list)
        (error nil)))))

(defun docx-list-recovery ()
  "Return descriptors for retained recovery workspaces."
  (let* ((root (docx-save--workspace-root))
         (directories (ignore-errors
                        (directory-files root t "\\`docx-")))
         (result nil))
    (dolist (directory directories)
      (when (file-directory-p directory)
        (let ((manifest (docx-save--read-manifest directory)))
          (when manifest
            (push (list :workspace directory
                        :source (plist-get manifest :source)
                        :created-at (plist-get manifest :created_at)
                        :dirty-parts (plist-get manifest :dirty_parts)
                        :source-exists (file-exists-p (plist-get manifest :source)))
                  result)))))
    (nreverse result)))

(defun docx-recover (workspace)
  "Recover a session from WORKSPACE and return its buffer.
Interactively, display the recovered buffer."
  (interactive "DWorkspace: ")
  (let ((manifest (docx-save--read-manifest workspace)))
    (unless manifest
      (signal 'docx-unsupported-document
              (list (format "no recovery manifest in %s" workspace))))
    (let ((buffer (docx-open (plist-get manifest :source))))
      (with-current-buffer buffer
        (dolist (operation (plist-get manifest :ops))
          (docx-edit-apply-operation
           docx--session
           (plist-get operation :part)
           (plist-get operation :start)
           (plist-get operation :end)
           (docx-save--unhex (plist-get operation :replacement))))
        (require 'docx-mode)
        (docx-mode--render docx--session))
      (when (called-interactively-p 'interactive)
        (pop-to-buffer buffer))
      buffer)))

(defun docx-discard-recovery (workspace)
  "Delete WORKSPACE after confirmation."
  (interactive "DWorkspace: ")
  (when (yes-or-no-p (format "Delete recovery data in %s? " workspace))
    (delete-directory workspace t)
    (message "Deleted %s" workspace)))

(provide 'docx-save)
;;; docx-save.el ends here
