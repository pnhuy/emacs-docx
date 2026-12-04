;;; docx-project.el --- Editable text projection for docx -*- lexical-binding: t; -*-

;;; Commentary:
;;
;; Projects the main document's paragraphs into a flat text string and
;; records, for every text node, the byte span it occupies in the
;; original component.  The projection is the only place the buffer and
;; the XML meet, so every edit can be traced back to an authorized span.
;;
;; Structures the MVP cannot rewrite (fields, tracked changes, content
;; controls, hyperlinks, comments, bookmarks, drawings, tables, and
;; entity-encoded text) are projected read-only.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'docx)
(require 'docx-xml)
(require 'docx-package)

(cl-defstruct (docx-run (:constructor docx-run-create))
  "A text-bearing run."
  id
  start
  end
  text-span
  format-key
  nodes)

(cl-defstruct (docx-paragraph (:constructor docx-paragraph-create))
  "One paragraph in document order."
  id
  start
  end
  runs
  editable
  protected-reason
  text)

(cl-defstruct (docx-segment (:constructor docx-segment-create))
  "A buffer range mapped to an XML text node."
  buffer-start
  buffer-end
  part
  node-start
  node-end
  paragraph-id
  run-id
  editable
  text
  source-start
  encoding
  format-key
  original-text
  edited)

(cl-defstruct (docx-projection (:constructor docx-projection-create))
  "The editable projection of a document."
  segments
  protected-ranges
  text
  paragraphs
  stale
  buffer)

(defconst docx-project--protected-names
  '(("ins" . "tracked change")
    ("del" . "tracked change")
    ("moveFrom" . "tracked change")
    ("moveTo" . "tracked change")
    ("fldSimple" . "field")
    ("instrText" . "field")
    ("sdt" . "content control")
    ("hyperlink" . "hyperlink")
    ("bookmarkStart" . "bookmark")
    ("bookmarkEnd" . "bookmark")
    ("commentRangeStart" . "comment")
    ("commentRangeEnd" . "comment")
    ("commentReference" . "comment")
    ("drawing" . "drawing")
    ("object" . "embedded object")
    ("pict" . "embedded object")
    ("footnoteReference" . "footnote reference")
    ("endnoteReference" . "endnote reference"))
  "Element local names that force a paragraph read-only, with a reason.")

(defun docx-project--protected-reason (node)
  "Return a reason string when NODE contains a protected structure."
  (let ((reason nil))
    (when (docx-xml-element-p node)
      (setq reason (cdr (assoc (docx-xml-node-local-name node)
                               docx-project--protected-names)))
      (unless reason
        (dolist (child (docx-xml-node-children node))
          (unless reason
            (setq reason (docx-project--protected-reason child))))))
    reason))

(defun docx-project--break-p (node)
  "Return non-nil when NODE contains a tab or explicit line break."
  (and (docx-xml-element-p node)
       (or (member (docx-xml-node-local-name node) '("tab" "br" "cr"))
           (seq-some #'docx-project--break-p (docx-xml-node-children node)))))

(defun docx-project--entity-text-p (document nodes)
  "Return non-nil when any of NODES in DOCUMENT contains an entity."
  (seq-some (lambda (node)
              (string-search "&"
                             (substring (docx-xml-document-source document)
                                        (docx-xml-node-start node)
                                        (docx-xml-node-end node))))
            nodes))

(defun docx-project--nested-reason (node body)
  "Return a reason when NODE is nested below BODY rather than a direct child."
  (let ((parent (docx-xml-node-parent node))
        (reason nil))
    (while (and parent (not (eq parent body)))
      (when (string= (docx-xml-node-local-name parent) "tbl")
        (setq reason "table"))
      (setq parent (docx-xml-node-parent parent)))
    (or reason
        (unless (eq (docx-xml-node-parent node) body)
          "nested structure"))))

(defun docx-project--attribute (node name)
  "Return the value of attribute NAME on NODE."
  (let ((attribute (seq-find (lambda (attr)
                               (equal (docx-xml-attr-qname attr) name))
                             (docx-xml-node-attrs node))))
    (and attribute (docx-xml-attr-value attribute))))

(defun docx-project--collect-paragraphs (node namespace inside-table acc)
  "Collect paragraphs under NODE into ACC.
NAMESPACE is the WordprocessingML namespace.  INSIDE-TABLE is non-nil
when NODE is within a table."
  (dolist (child (docx-xml-node-children node))
    (when (docx-xml-element-p child)
      (let ((local (docx-xml-node-local-name child))
            (element-ns (docx-xml-node-namespace-uri child)))
        (cond
         ((and (equal element-ns namespace) (string= local "p"))
          (push child acc))
         ((and (equal element-ns namespace) (string= local "tbl"))
          (setq acc (docx-project--collect-paragraphs child namespace t acc)))
         (t
          (setq acc (docx-project--collect-paragraphs
                     child namespace inside-table acc)))))))
  acc)

(defun docx-project--format-key (document run namespace)
  "Return a stable formatting key for RUN in DOCUMENT."
  (let ((properties (docx-xml-child run namespace "rPr")))
    (if properties
        (secure-hash 'sha256
                     (substring (docx-xml-document-source document)
                                (docx-xml-node-start properties)
                                (docx-xml-node-end properties)))
      "")))

(defun docx-project--run-nodes (document run namespace)
  "Return the decoded text nodes of RUN in DOCUMENT."
  (let (nodes)
    (dolist (child (docx-xml-node-children run))
      (when (and (docx-xml-element-p child)
                 (equal (docx-xml-node-local-name child) "t")
                 (equal (docx-xml-node-namespace-uri child) namespace))
        (push (cons child (docx-xml-text-content document child)) nodes)))
    (nreverse nodes)))

(defun docx-project--text-length (nodes)
  "Return the combined text length of NODES."
  (seq-reduce (lambda (total cell) (+ total (length (cdr cell)))) nodes 0))

(defun docx-project-build (package)
  "Build and return a `docx-projection' for PACKAGE."
  (let* ((main (docx-package-main-part package))
         (document (docx-package-part-document package main))
         (root (docx-xml-document-root document))
         (namespace (docx-xml-node-namespace-uri root))
         (body (docx-xml-child root namespace "body"))
         (limit (docx-package-limit package 'docx-max-paragraphs)))
    (unless body
      (signal 'docx-parse-error (list "main document has no w:body")))
    (let* ((paragraph-nodes (nreverse
                             (docx-project--collect-paragraphs
                              body namespace nil nil)))
           (count (length paragraph-nodes))
           (index 0)
           (position 0)
           (text-parts nil)
           (segments nil)
           (ranges nil)
           (paragraphs nil))
      (when (> count limit)
        (signal 'docx-unsupported-document
                (list (format "%d paragraphs exceeds the configured limit of %d"
                              count limit))))
      (dolist (paragraph-node paragraph-nodes)
        (let* ((nested (docx-project--nested-reason paragraph-node body))
               (protected (docx-project--protected-reason paragraph-node))
               (break (and (docx-project--break-p paragraph-node)
                           "tab or line break"))
               (runs nil)
               (all-nodes nil)
               (run-index 0))
          (dolist (child (docx-xml-node-children paragraph-node))
            (when (and (docx-xml-element-p child)
                       (equal (docx-xml-node-local-name child) "r")
                       (equal (docx-xml-node-namespace-uri child) namespace))
              (let* ((run-nodes (docx-project--run-nodes document child namespace))
                     (run (docx-run-create
                           :id run-index
                           :start (docx-xml-node-start child)
                           :end (docx-xml-node-end child)
                           :text-span (and run-nodes
                                           (cons (docx-xml-node-start
                                                  (caar run-nodes))
                                                 (docx-xml-node-end
                                                  (caar (last run-nodes)))))
                           :format-key (docx-project--format-key
                                        document child namespace)
                           :nodes run-nodes)))
                (push run runs)
                (setq all-nodes (append all-nodes run-nodes))
                (setq run-index (1+ run-index)))))
          (setq runs (nreverse runs))
          (let* ((entity (docx-project--entity-text-p
                          document (mapcar #'car all-nodes)))
                 (editable (not (or protected nested break entity)))
                 (reason (or protected nested break
                             (and entity "entity-encoded text"))))
            (setq text-parts
                  (cons (if editable
                            (mapconcat #'cdr all-nodes "")
                          (docx-xml-text-content document paragraph-node))
                        text-parts))
            (push (docx-paragraph-create
                   :id index
                   :start (docx-xml-node-start paragraph-node)
                   :end (docx-xml-node-end paragraph-node)
                   :runs runs
                   :editable editable
                   :protected-reason (unless editable reason)
                   :text (car text-parts))
                  paragraphs)
            (if editable
                (let ((offset position))
                  (dolist (run runs)
                    (dolist (cell (docx-run-nodes run))
                      (let* ((node (car cell))
                             (node-text (cdr cell))
                             (start offset)
                             (end (+ offset (length node-text))))
                        (push (docx-segment-create
                               :buffer-start start
                               :buffer-end end
                               :part main
                               :node-start (docx-xml-node-content-start node)
                               :node-end (docx-xml-node-content-end node)
                               :paragraph-id index
                               :run-id (docx-run-id run)
                               :editable t
                               :text node-text
                               :source-start (docx-xml-node-content-start node)
                               :encoding (docx-xml-document-encoding document)
                               :format-key (docx-run-format-key run)
                               :original-text (substring
                                               (docx-xml-document-source document)
                                               (docx-xml-node-content-start node)
                                               (docx-xml-node-content-end node))
                               :edited nil)
                              segments)
                        (setq offset end))))
                  (setq position offset))
              (let ((start position)
                    (end (+ position (length (car text-parts)))))
                (push (list start end reason) ranges)
                (setq position end)))
            (setq index (1+ index))))
        (setq position (1+ position)))
      (docx-projection-create
       :segments (nreverse segments)
       :protected-ranges (nreverse ranges)
       :text (mapconcat #'identity (nreverse text-parts) "\n")
       :paragraphs (nreverse paragraphs)
       :stale nil))))

;;; Querying

(defun docx-project-segment-at (projection position)
  "Return PROJECTION's editable segment containing 0-based POSITION, or nil.
A position exactly at a boundary belongs to the earlier segment, so an
insertion is attributed to the run where the edit begins."
  (let (found)
    (dolist (segment (docx-projection-segments projection))
      (unless found
        (when (and (<= (docx-segment-buffer-start segment) position)
                   (<= position (docx-segment-buffer-end segment)))
          (setq found segment))))
    found))

(defun docx-project-paragraph (projection id)
  "Return the paragraph with ID in PROJECTION, or nil."
  (seq-find (lambda (paragraph) (= (docx-paragraph-id paragraph) id))
            (docx-projection-paragraphs projection)))

(defun docx-project-byte-offset (segment character-offset)
  "Translate CHARACTER-OFFSET inside SEGMENT to a byte offset in its part."
  (+ (docx-segment-source-start segment)
     (length (encode-coding-string
              (substring (docx-segment-text segment) 0 character-offset)
              (docx-segment-encoding segment)))))

(provide 'docx-project)
;;; docx-project.el ends here
