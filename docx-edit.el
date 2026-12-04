;;; docx-edit.el --- Authorized edits for docx -*- lexical-binding: t; -*-

;;; Commentary:
;;
;; Translates buffer modifications into changes confined to one or more
;; authorized text nodes.  Inserted text takes the formatting of the run
;; where the edit begins; deletions are removed from the runs that own
;; them; an edit that would merge differently formatted runs is refused.
;;
;; The authoritative state is the projection's segment text.  Ops are
;; derived at save time by diffing each edited node against its original
;; bytes, so edits never shift offsets that later edits depend on.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'docx)
(require 'docx-project)
(require 'docx-package)

(defvar-local docx-edit--before-state nil
  "State captured by `before-change-functions'.")

(defvar-local docx-edit--inhibit nil
  "Non-nil while docx is restoring or rebuilding the buffer.")

(defun docx-edit-attach (session)
  "Attach edit tracking for SESSION to the current buffer."
  (setq-local docx--session session)
  (add-hook 'before-change-functions #'docx-edit--before-change nil t)
  (add-hook 'after-change-functions #'docx-edit--after-change nil t))

(defun docx-edit--before-change (beg end)
  "Record the text about to change between BEG and END."
  (unless docx-edit--inhibit
    (setq docx-edit--before-state
          (list beg end (buffer-substring-no-properties beg end)))))

(defun docx-edit--after-change (beg end old-length)
  "Apply the change between BEG and END, which replaced OLD-LENGTH chars."
  (unless docx-edit--inhibit
    (let ((state docx-edit--before-state)
          (session docx--session))
      (setq docx-edit--before-state nil)
      (when (and session state)
        (let ((old-text (nth 2 state)))
          (condition-case err
              (docx-edit--apply session beg end old-length)
            (docx-protected-region
             (docx-edit--restore beg end old-text)
             (signal (car err) (cdr err)))
            (error
             (docx-edit--restore beg end old-text)
             (signal (car err) (cdr err)))))))))

(defun docx-edit--restore (beg end old-text)
  "Restore OLD-TEXT between BEG and END without recording another edit."
  (let ((docx-edit--inhibit t)
        (inhibit-read-only t)
        (inhibit-modification-hooks t))
    (delete-region beg end)
    (goto-char beg)
    (insert old-text)))

(defun docx-edit--affected (projection start end)
  "Return the segments in PROJECTION touched by 0-based START to END."
  (if (= start end)
      (let ((segment (docx-project-segment-at projection start)))
        (and segment (list segment)))
    (seq-filter (lambda (segment)
                  (and (< (docx-segment-buffer-start segment) end)
                       (> (docx-segment-buffer-end segment) start)))
                (docx-projection-segments projection))))

(defun docx-edit--apply (session beg end old-length)
  "Apply the buffer change BEG..END of OLD-LENGTH to SESSION."
  (let* ((projection (docx-session-projection session))
         (start (1- beg))
         (old-end (+ (1- beg) old-length)))
    (when (docx-session-read-only session)
      (signal 'docx-protected-region (list "session is read-only")))
    (let ((affected (docx-edit--affected projection start old-end)))
      (unless affected
        (signal 'docx-protected-region
                (list "edit is outside an editable text node")))
      (dolist (segment affected)
        (unless (docx-segment-editable segment)
          (signal 'docx-protected-region
                  (list (format "refusing to edit %s"
                                (or (docx-paragraph-protected-reason
                                     (docx-project-paragraph
                                      projection (docx-segment-paragraph-id segment)))
                                    "a protected region"))))))
      (let ((keys (delete-dups (mapcar #'docx-segment-format-key affected))))
        (when (> (length keys) 1)
          (signal 'docx-protected-region
                  (list (format "refusing to merge runs with different formatting in %s"
                                (docx-segment-part (car affected)))))))
      (docx-edit--update-segments affected start old-end
                                  (buffer-substring-no-properties beg end))
      (docx-edit--reflow projection)
      (dolist (segment affected)
        (setf (docx-segment-edited segment) t)
        (puthash (docx-segment-part segment) t
                 (docx-session-dirty-parts session)))
      (set-buffer-modified-p t))))

(defun docx-edit--update-segments (segments start old-end new-text)
  "Rewrite SEGMENTS for the change START..OLD-END replaced by NEW-TEXT."
  (let* ((first (car segments))
         (first-start (docx-segment-buffer-start first))
         (from (- (max start first-start) first-start))
         (to (- (min old-end (docx-segment-buffer-end first)) first-start))
         (text (docx-segment-text first)))
    (setf (docx-segment-text first)
          (concat (substring text 0 (min from (length text)))
                  new-text
                  (substring text (min to (length text)))))
    (dolist (segment (cdr segments))
      (let* ((length (length (docx-segment-text segment)))
             (to (- (min old-end (docx-segment-buffer-end segment))
                    (docx-segment-buffer-start segment))))
        (setf (docx-segment-text segment)
              (substring (docx-segment-text segment) (min to length)))))))

(defun docx-edit--reflow (projection)
  "Recompute buffer positions and paragraph text for PROJECTION."
  (let ((position 0)
        (segments (docx-projection-segments projection))
        (ranges nil))
    (dolist (paragraph (docx-projection-paragraphs projection))
      (if (docx-paragraph-editable paragraph)
          (let ((paragraph-start position))
            (while (and segments
                        (= (docx-segment-paragraph-id (car segments))
                           (docx-paragraph-id paragraph)))
              (let ((segment (pop segments)))
                (setf (docx-segment-buffer-start segment) position
                      (docx-segment-buffer-end segment)
                      (+ position (length (docx-segment-text segment))))
                (setq position (docx-segment-buffer-end segment))))
            (setf (docx-paragraph-text paragraph)
                  (buffer-substring-no-properties (1+ paragraph-start)
                                                  (1+ position))))
        (let ((length (length (docx-paragraph-text paragraph))))
          (push (list (docx-paragraph-id paragraph)
                      position (+ position length)
                      (docx-paragraph-protected-reason paragraph))
                ranges)
          (setq position (+ position length))))
      (setq position (1+ position)))
    (setf (docx-projection-protected-ranges projection) (nreverse ranges)
          (docx-projection-text projection)
          (buffer-substring-no-properties (point-min) (point-max)))
    projection))

;;; Authorization and derived operations

(defun docx-edit-authorize (session part start end)
  "Signal `docx-protected-region' for unauthorized edits.
START and END must lie inside one editable text node of PART in SESSION."
  (let ((projection (docx-session-projection session)))
    (unless (seq-find (lambda (segment)
                        (and (equal (docx-segment-part segment) part)
                             (<= (docx-segment-node-start segment) start)
                             (<= end (docx-segment-node-end segment))))
                      (docx-projection-segments projection))
      (signal 'docx-protected-region
              (list (format "operation outside an authorized span in %s" part))))
    t))

(defun docx-edit--common-prefix (a b)
  "Return the length of the common prefix of A and B."
  (let ((length (min (length a) (length b)))
        (index 0))
    (while (and (< index length) (= (aref a index) (aref b index)))
      (setq index (1+ index)))
    index))

(defun docx-edit--common-suffix (a b prefix)
  "Return the common suffix length of A and B, at most PREFIX apart."
  (let ((ia (1- (length a)))
        (ib (1- (length b)))
        (count 0))
    (while (and (>= ia 0) (>= ib 0)
                (= (aref a ia) (aref b ib))
                (< (+ prefix count) (min (length a) (length b))))
      (setq count (1+ count)
            ia (1- ia)
            ib (1- ib)))
    count))

(defun docx-edit-part-operations (session part)
  "Return SESSION's derived (START END REPLACEMENT) operations for PART."
  (let (operations)
    (dolist (segment (docx-projection-segments (docx-session-projection session)))
      (when (and (equal (docx-segment-part segment)
                        (docx-package-normalize-name part))
                 (docx-segment-edited segment))
        (let* ((original (docx-segment-original-text segment))
               (replacement (encode-coding-string (docx-segment-text segment)
                                                  (docx-segment-encoding segment))))
          (unless (string= original replacement)
            (let* ((prefix (docx-edit--common-prefix original replacement))
                   (suffix (docx-edit--common-suffix original replacement prefix))
                   (start (+ (docx-segment-node-start segment) prefix))
                   (end (- (+ (docx-segment-node-start segment) (length original))
                           suffix))
                   (new (substring replacement prefix
                                   (- (length replacement) suffix))))
              (push (list start end new) operations))))))
    (nreverse operations)))

(defun docx-edit-dirty-parts (session)
  "Return the list of parts modified in SESSION."
  (let (parts)
    (maphash (lambda (part _) (push part parts))
             (docx-session-dirty-parts session))
    (nreverse parts)))

(defun docx-edit-reset (session)
  "Discard all edits in SESSION and rebuild its projection."
  (require 'docx-project)
(require 'docx-package)
  (let* ((buffer (and (docx-session-projection session)
                      (docx-projection-buffer (docx-session-projection session))))
         (projection (docx-project-build (docx-session-package session))))
    (setf (docx-session-projection session) projection
          (docx-session-dirty-parts session) (make-hash-table :test #'equal))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (let ((docx-edit--inhibit t)
              (inhibit-read-only t)
              (inhibit-modification-hooks t)
              (saved-point (point)))
          (erase-buffer)
          (insert (docx-projection-text projection))
          (setf (docx-projection-buffer projection) (current-buffer))
          (docx-edit--reflow projection)
          (set-buffer-modified-p nil)
          (goto-char (min saved-point (point-max))))))
    projection))

(defun docx-edit-apply-operation (session part start end replacement)
  "Apply one byte-range operation to SESSION's projection.
START and END are byte offsets in PART; REPLACEMENT is the new bytes.
Used by recovery to replay a manifest's operations."
  (let* ((part (docx-package-normalize-name part))
         (segment (seq-find
                   (lambda (candidate)
                     (and (equal (docx-segment-part candidate) part)
                          (<= (docx-segment-node-start candidate) start)
                          (<= end (docx-segment-node-end candidate))))
                   (docx-projection-segments
                    (docx-session-projection session)))))
    (unless segment
      (signal 'docx-protected-region
              (list (format "recovered operation outside %s" part))))
    (let* ((base (docx-segment-node-start segment))
           (original (docx-segment-original-text segment))
           (encoding (docx-segment-encoding segment))
           (char-start (length (decode-coding-string
                                (substring original 0 (- start base)) encoding)))
           (char-end (length (decode-coding-string
                              (substring original 0 (- end base)) encoding)))
           (decoded (decode-coding-string replacement encoding))
           (text (docx-segment-text segment)))
      (setf (docx-segment-text segment)
            (concat (substring text 0 char-start)
                    decoded
                    (substring text char-end))
            (docx-segment-edited segment) t)
      (puthash part t (docx-session-dirty-parts session))
      segment)))

(provide 'docx-edit)
;;; docx-edit.el ends here
