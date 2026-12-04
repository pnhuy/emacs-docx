;;; docx-package.el --- OOXML package discovery for docx -*- lexical-binding: t; -*-

;;; Commentary:
;;
;; Reads the component manifest ([Content_Types].xml) and the
;; relationship graph, then locates the main document part.  Unknown
;; parts are recorded and preserved; they are never guessed at.
;;
;; External relationships are recorded as untrusted and are never
;; resolved, fetched, or executed.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'docx)
(require 'docx-zip)
(require 'docx-xml)

(defconst docx-package-content-types-namespace
  "http://schemas.openxmlformats.org/package/2006/content-types"
  "Content-types namespace.")

(defconst docx-package-relationships-namespace
  "http://schemas.openxmlformats.org/package/2006/relationships"
  "Package relationships namespace.")

(defconst docx-package-transitional-main
  "http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument"
  "Transitional officeDocument relationship type.")

(defconst docx-package-strict-main
  "http://purl.oclc.org/ooxml/officeDocument/relationships/officeDocument"
  "Strict officeDocument relationship type.")

(cl-defstruct (docx-content-type (:constructor docx-content-type-create))
  "A content-type declaration."
  part-name
  type
  kind)

(cl-defstruct (docx-rel (:constructor docx-rel-create))
  "A package or part relationship."
  id
  type
  target
  target-mode
  source-part)

(cl-defstruct (docx-part (:constructor docx-part-create))
  "One OOXML component."
  name
  content-type
  kind
  original-bytes
  original-sha256
  document
  state)

(cl-defstruct (docx-package (:constructor docx-package-create))
  "The discovered OOXML package."
  archive
  parts
  content-types
  rels
  main-part
  main-kind
  limits)

;;; Limits

(defconst docx-package--limit-options
  '(docx-max-archive-size
    docx-max-total-uncompressed-size
    docx-max-entry-size
    docx-max-entry-count
    docx-max-compression-ratio
    docx-max-paragraphs
    docx-max-dirty-part-size)
  "Options captured when a document is opened.")

(defun docx-package-capture-limits ()
  "Return the current values of the limit options as an alist."
  (mapcar (lambda (option) (cons option (symbol-value option)))
          docx-package--limit-options))

(defun docx-package-limit (package option)
  "Return PACKAGE's captured value of OPTION."
  (or (alist-get option (docx-package-limits package))
      (symbol-value option)))

;;; Names

(defun docx-package-normalize-name (name)
  "Return NAME without a leading slash."
  (if (string-prefix-p "/" name) (substring name 1) name))

(defun docx-package-split-name (name)
  "Split NAME into its directory and base name."
  (let ((normalized (docx-package-normalize-name name)))
    (if (string-match "\\`\\(.*/\\)?\\([^/]+\\)\\'" normalized)
        (cons (or (match-string 1 normalized) "")
              (match-string 2 normalized))
      (cons "" normalized))))

(defun docx-package-extension (name)
  "Return the extension of NAME, without the dot."
  (let ((base (cdr (docx-package-split-name name))))
    (if (string-match "\\.\\([^.]+\\)\\'" base)
        (match-string 1 base)
      "")))

;;; Content types

(defun docx-package--parse-content-types (document)
  "Build content-type declarations from DOCUMENT."
  (let ((root (docx-xml-document-root document))
        (result nil))
    (dolist (node (docx-xml-node-children root))
      (when (docx-xml-element-p node)
        (let ((local (docx-xml-node-local-name node)))
          (cond
           ((string= local "Default")
            (let ((extension (docx-package--attr-value node "Extension"))
                  (type (docx-package--attr-value node "ContentType")))
              (when (and extension type)
                (push (docx-content-type-create
                       :part-name (concat "." extension)
                       :type type
                       :kind 'default)
                      result))))
           ((string= local "Override")
            (let ((part (docx-package--attr-value node "PartName"))
                  (type (docx-package--attr-value node "ContentType")))
              (when (and part type)
                (push (docx-content-type-create
                       :part-name part
                       :type type
                       :kind 'override)
                      result))))))))
    (nreverse result)))

(defun docx-package--attr-value (node name)
  "Return the value of NAME on NODE, or nil."
  (let ((attribute (seq-find (lambda (attr)
                               (equal (docx-xml-attr-qname attr) name))
                             (docx-xml-node-attrs node))))
    (and attribute (docx-xml-attr-value attribute))))

(defun docx-package-content-type-for (package name)
  "Return the declared content type for part NAME in PACKAGE, or nil."
  (let* ((normalized (docx-package-normalize-name name))
         (override (seq-find (lambda (declaration)
                               (and (eq (docx-content-type-kind declaration) 'override)
                                    (equal (docx-package-normalize-name
                                            (docx-content-type-part-name declaration))
                                           normalized)))
                             (docx-package-content-types package))))
    (or (and override (docx-content-type-type override))
        (let ((extension (docx-package-extension name)))
          (seq-find #'identity
                    (mapcar (lambda (declaration)
                              (when (and (eq (docx-content-type-kind declaration) 'default)
                                         (equal (docx-content-type-part-name declaration)
                                                (concat "." extension)))
                                (docx-content-type-type declaration)))
                            (docx-package-content-types package)))))))

;;; Relationships

(defun docx-package--source-part-for-rels (name)
  "Return the source part name for the relationships part NAME."
  (cond
   ((string= name "_rels/.rels") "")
   ((string-match "\\`\\(.*\\)/_rels/\\([^/]+\\)\\.rels\\'" name)
    (concat (match-string 1 name) "/" (match-string 2 name)))
   (t "")))

(defun docx-package--parse-rels (document source-part)
  "Build relationships from DOCUMENT belonging to SOURCE-PART."
  (let ((root (docx-xml-document-root document))
        (result nil))
    (dolist (node (docx-xml-node-children root))
      (when (and (docx-xml-element-p node)
                 (string= (docx-xml-node-local-name node) "Relationship"))
        (let ((id (docx-package--attr-value node "Id"))
              (type (docx-package--attr-value node "Type"))
              (target (docx-package--attr-value node "Target"))
              (mode (docx-package--attr-value node "TargetMode")))
          (when (and id type target)
            (push (docx-rel-create
                   :id id
                   :type type
                   :target target
                   :target-mode (if (and mode (string= mode "External"))
                                    'external
                                  'internal)
                   :source-part source-part)
                  result)))))
    (nreverse result)))

(defun docx-package--resolve-target (source-part target)
  "Resolve internal TARGET relative to SOURCE-PART."
  (cond
   ((string-prefix-p "/" target)
    (docx-package-normalize-name target))
   ((string= target "")
    (docx-package-normalize-name source-part))
   (t
    (let* ((directory (car (docx-package-split-name source-part)))
           (combined (concat directory target))
           (segments (split-string combined "/" t))
           (stack nil))
      (dolist (segment segments)
        (cond
         ((string= segment ".") nil)
         ((string= segment "..") (pop stack))
         (t (push segment stack))))
      (mapconcat #'identity (nreverse stack) "/")))))

(defun docx-package-relationship-target (rel)
  "Return the resolved target part name for REL, or nil when external."
  (when (eq (docx-rel-target-mode rel) 'internal)
    (docx-package--resolve-target (docx-rel-source-part rel)
                                  (docx-rel-target rel))))

;;; Classification

(defun docx-package--classify (content-type)
  "Return the part kind for CONTENT-TYPE."
  (cond
   ((null content-type) 'unsupported)
   ((string-match-p "macroEnabled\\|vbaProject" content-type) 'macro)
   ((string-match-p "\\(\\+xml\\|/xml\\)\\'" content-type) 'xml)
   ((string-match-p "\\`\\(image\\|audio\\|video\\)/" content-type) 'media)
   (t 'binary)))

(defun docx-package--main-kind (content-type)
  "Return the main-document kind for CONTENT-TYPE."
  (cond
   ((null content-type) 'unknown)
   ((string-match-p "template\\.main\\+xml" content-type) 'template)
   ((string-match-p "macroEnabled\\.main\\+xml" content-type) 'macro-enabled)
   ((string-match-p "document\\.main\\+xml" content-type) 'document)
   (t 'unknown)))

;;; Loading

(defun docx-package--entry-content (archive name)
  "Return the bytes of part NAME in ARCHIVE, or nil."
  (let ((entry (docx-zip-entry archive name)))
    (and entry (docx-zip-entry-content archive entry))))

(defun docx-package-load (archive)
  "Discover the OOXML package in ARCHIVE and return a `docx-package'."
  (let* ((content-types-bytes (docx-package--entry-content archive "[Content_Types].xml"))
         (content-types
          (if content-types-bytes
              (docx-package--parse-content-types
               (docx-xml-parse "[Content_Types].xml" content-types-bytes))
            (signal 'docx-unsupported-document
                    (list "missing [Content_Types].xml"))))
         (rels (make-hash-table :test #'equal))
         (parts (make-hash-table :test #'equal)))
    (dolist (entry (docx-zip-entries archive))
      (let ((name (docx-entry-name entry)))
        (when (string-suffix-p ".rels" name)
          (let* ((source (docx-package--source-part-for-rels name))
                 (document (docx-xml-parse name (docx-zip-entry-content archive entry))))
            (puthash source (docx-package--parse-rels document source) rels)))))
    (let* ((package (docx-package-create
                    :archive archive
                    :parts parts
                    :content-types content-types
                    :rels rels
                    :limits (docx-package-capture-limits)))
           (main (docx-package--find-main package)))
      (unless main
        (signal 'docx-unsupported-document
                (list "no main document part found")))
      (setf (docx-package-main-part package) main
            (docx-package-main-kind package)
            (docx-package--main-kind (docx-package-content-type-for package main)))
      (dolist (entry (docx-zip-entries archive))
        (puthash (docx-entry-name entry)
                 (docx-part-create
                  :name (docx-entry-name entry)
                  :content-type (docx-package-content-type-for
                                 package (docx-entry-name entry))
                  :kind (docx-package--classify
                         (docx-package-content-type-for
                          package (docx-entry-name entry)))
                  :state 'unmodified)
                 parts))
      package)))

(defun docx-package--find-main (package)
  "Return the main document part name for PACKAGE, or nil."
  (let* ((root-rels (gethash "" (docx-package-rels package)))
         (rel (seq-find (lambda (candidate)
                          (member (docx-rel-type candidate)
                                  (list docx-package-transitional-main
                                        docx-package-strict-main)))
                        root-rels)))
    (or (and rel (docx-package-relationship-target rel))
        (let ((fallback "word/document.xml"))
          (and (docx-zip-entry (docx-package-archive package) fallback)
               (string-match-p "document\\.main\\+xml"
                               (or (docx-package-content-type-for package fallback) ""))
               fallback)))))

;;; Part access

(defun docx-package-part (package name)
  "Return PACKAGE's `docx-part' named NAME, or nil."
  (gethash (docx-package-normalize-name name) (docx-package-parts package)))

(defun docx-package-part-bytes (package name)
  "Return the original bytes of part NAME in PACKAGE."
  (let ((part (docx-package-part package name)))
    (or (and part (docx-part-original-bytes part))
        (let ((bytes (docx-package--entry-content
                      (docx-package-archive package)
                      (docx-package-normalize-name name))))
          (when (and part bytes)
            (setf (docx-part-original-bytes part) bytes
                  (docx-part-original-sha256 part)
                  (secure-hash 'sha256 bytes)))
          bytes))))

(defun docx-package-part-document (package name)
  "Return the parsed XML document for part NAME in PACKAGE."
  (let ((part (docx-package-part package name)))
    (or (and part (docx-part-document part))
        (let ((bytes (docx-package-part-bytes package name)))
          (when (and part bytes)
            (setf (docx-part-document part)
                  (docx-xml-parse (docx-package-normalize-name name) bytes))
            (docx-part-document part))))))

;;; Validation helpers

(defun docx-package-validate (package)
  "Return a list of structural problems in PACKAGE."
  (let ((problems nil))
    (unless (docx-package-part package "[Content_Types].xml")
      (push "missing [Content_Types].xml" problems))
    (dolist (entry (docx-zip-entries (docx-package-archive package)))
      (let ((name (docx-entry-name entry)))
        (unless (or (string= name "[Content_Types].xml")
                    (docx-package-content-type-for package name))
          (push (format "no content type declared for %s" name) problems))))
    (dolist (source (hash-table-keys (docx-package-rels package)))
      (dolist (rel (gethash source (docx-package-rels package)))
        (when (eq (docx-rel-target-mode rel) 'internal)
          (let ((target (docx-package-relationship-target rel)))
            (unless (and target
                         (docx-zip-entry (docx-package-archive package) target))
              (push (format "dangling relationship %s -> %s"
                            (docx-rel-id rel) (docx-rel-target rel))
                    problems))))))
    (nreverse problems)))

(provide 'docx-package)
;;; docx-package.el ends here
