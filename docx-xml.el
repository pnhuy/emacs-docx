;;; docx-xml.el --- Source-preserving XML for docx -*- lexical-binding: t; -*-

;;; Commentary:
;;
;; A small non-validating XML parser that records absolute byte spans
;; into the original component.  Nothing is ever re-serialized from the
;; tree: edits are byte-range splices applied to the immutable source,
;; so attribute order, quoting, prefixes, whitespace, and self-closing
;; style survive untouched.
;;
;; DOCTYPE declarations and custom entities are rejected, closing the
;; external-entity and entity-expansion surface.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'docx)

(cl-defstruct (docx-xml-attr (:constructor docx-xml-attr-create))
  "One XML attribute with its source span."
  qname
  local-name
  namespace-uri
  value
  value-start
  value-end)

(cl-defstruct (docx-xml-node (:constructor docx-xml-node-create))
  "One XML node with absolute byte spans."
  type
  qname
  local-name
  namespace-uri
  prefix
  attrs
  children
  start
  end
  content-start
  content-end
  self-closing
  parent)

(cl-defstruct (docx-xml-document (:constructor docx-xml-document-create))
  "A parsed component."
  part-name
  source
  root
  well-formed
  errors
  encoding)

;;; Character helpers

(defun docx-xml--space-p (char)
  "Return non-nil when CHAR is XML whitespace."
  (memq char '(?\s ?\t ?\n ?\r)))

(defun docx-xml--detect-encoding (source)
  "Return the encoding declared in SOURCE, or utf-8."
  (let ((head (substring source 0 (min (length source) 1024))))
    (if (string-match "encoding=\"\\([^\"]+\\)\"" head)
        (intern (downcase (match-string 1 head)))
      'utf-8)))

(defun docx-xml--decode-entities (string part-name)
  "Decode the predefined and numeric entities in STRING for PART-NAME."
  (let ((out nil)
        (index 0)
        (length (length string)))
    (while (< index length)
      (let ((char (aref string index)))
        (if (/= char ?&)
            (progn
              (push (char-to-string char) out)
              (setq index (1+ index)))
          (let ((semi (string-search ";" string index)))
            (unless semi
              (signal 'docx-parse-error
                      (list (format "%s: unterminated entity" part-name))))
            (let* ((entity (substring string (1+ index) semi))
                   (decoded
                    (cond
                     ((string= entity "amp") "&")
                     ((string= entity "lt") "<")
                     ((string= entity "gt") ">")
                     ((string= entity "quot") "\"")
                     ((string= entity "apos") "'")
                     ((string-match "\\`#\\([0-9]+\\)\\'" entity)
                      (string (string-to-number (match-string 1 entity))))
                     ((string-match "\\`#x\\([0-9a-fA-F]+\\)\\'" entity)
                      (string (string-to-number (match-string 1 entity) 16)))
                     (t
                      (signal 'docx-parse-error
                              (list (format "%s: unsupported entity &%s;"
                                            part-name entity)))))))
              (push decoded out)
              (setq index (1+ semi)))))))
    (apply #'concat (nreverse out))))

;;; Parsing

(defun docx-xml-parse (part-name source)
  "Parse SOURCE, the bytes of PART-NAME, into a `docx-xml-document'.
Signal `docx-parse-error' on malformed input."
  (let ((pos 0)
        (len (length source))
        (stack nil)
        (ns-stack nil)
        (root nil)
        (encoding (docx-xml--detect-encoding source)))
    (cl-labels
        ((fail (message)
           (signal 'docx-parse-error
                   (list (format "%s:%d: %s" part-name pos message))))
         (looking-at-p (text)
           (and (<= (+ pos (length text)) len)
                (string= text (substring source pos (+ pos (length text))))))
         (skip-space ()
           (while (and (< pos len) (docx-xml--space-p (aref source pos)))
             (setq pos (1+ pos))))
         (read-name ()
           (let ((start pos))
             (while (and (< pos len)
                         (not (memq (aref source pos)
                                    '(?\s ?\t ?\n ?\r ?/ ?> ?=))))
               (setq pos (1+ pos)))
             (substring source start pos)))
         (resolve (prefix context)
           (cdr (assoc prefix context)))
         (detach-prefix (qname)
           (if (string-match "\\`\\([^:]+\\):" qname)
               (substring qname 0 (match-end 1))
             ""))
         (local-name (qname)
           (if (string-match ":\\([^:]+\\)\\'" qname)
               (substring qname (match-beginning 1))
             qname))
         (add-child (node)
           (let ((parent (car stack)))
             (when parent
               (push node (docx-xml-node-children parent)))))
         (finish (node end)
           (setf (docx-xml-node-children node)
                 (nreverse (docx-xml-node-children node))
                 (docx-xml-node-end node) end))
         (parse-start-tag ()
           (let ((tag-start pos))
             (setq pos (1+ pos))
             (let ((qname (read-name))
                   (attrs nil)
                   (declarations nil))
               (when (string-empty-p qname)
                 (fail "empty element name"))
               (skip-space)
               (while (and (< pos len)
                           (not (= (aref source pos) ?>))
                           (not (and (= (aref source pos) ?/)
                                     (< (1+ pos) len)
                                     (= (aref source (1+ pos)) ?>))))
                 (let ((attribute (read-name)))
                   (when (string-empty-p attribute)
                     (fail "invalid attribute"))
                   (skip-space)
                   (unless (and (< pos len) (= (aref source pos) ?=))
                     (fail "expected = after attribute name"))
                   (setq pos (1+ pos))
                   (skip-space)
                   (let ((quote (and (< pos len) (aref source pos))))
                     (unless (memq quote '(?\" ?'))
                       (fail "expected a quoted attribute value"))
                     (setq pos (1+ pos))
                     (let ((value-start pos))
                       (while (and (< pos len) (/= (aref source pos) quote))
                         (setq pos (1+ pos)))
                       (when (>= pos len)
                         (fail "unterminated attribute value"))
                       (let ((value (docx-xml--decode-entities
                                     (decode-coding-string
                                      (substring source value-start pos) encoding)
                                     part-name)))
                         (push (docx-xml-attr-create
                                :qname attribute
                                :local-name (local-name attribute)
                                :value value
                                :value-start value-start
                                :value-end pos)
                               attrs)
                         (when (string= attribute "xmlns")
                           (push (cons "" value) declarations))
                         (when (string-prefix-p "xmlns:" attribute)
                           (push (cons (substring attribute 6) value) declarations))
                         (setq pos (1+ pos))))))
                 (skip-space))
               (let* ((context (append declarations (car ns-stack)))
                      (prefix (detach-prefix qname))
                      (self-closing
                       (and (< (1+ pos) len)
                            (= (aref source pos) ?/)
                            (= (aref source (1+ pos)) ?>)))
                      (node (docx-xml-node-create
                             :type 'element
                             :qname qname
                             :local-name (local-name qname)
                             :prefix prefix
                             :namespace-uri (resolve prefix context)
                             :attrs (nreverse attrs)
                             :children nil
                             :start tag-start
                             :self-closing self-closing)))
                 (dolist (attribute (docx-xml-node-attrs node))
                   (unless (string-prefix-p "xmlns" (docx-xml-attr-qname attribute))
                     (let ((prefix (detach-prefix (docx-xml-attr-qname attribute))))
                     (setf (docx-xml-attr-namespace-uri attribute)
                           (unless (string= prefix "")
                             (resolve prefix context))))))
                 (cond
                  (self-closing
                   (setq pos (+ pos 2))
                   (setf (docx-xml-node-end node) pos
                         (docx-xml-node-content-start node) pos
                         (docx-xml-node-content-end node) pos)
                   (if stack
                       (add-child node)
                     (if root
                         (fail "multiple root elements")
                       (setq root node))))
                  (t
                   (setq pos (1+ pos))
                   (setf (docx-xml-node-content-start node) pos
                         (docx-xml-node-parent node) (car stack))
                   (if stack
                       (add-child node)
                     (if root
                         (fail "multiple root elements")
                       (setq root node)))
                   (push node stack)
                   (push context ns-stack)))))))
         (parse-end-tag ()
           (let ((content-end pos))
             (setq pos (+ pos 2))
             (let ((qname (read-name)))
               (skip-space)
               (unless (and (< pos len) (= (aref source pos) ?>))
                 (fail "malformed end tag"))
               (setq pos (1+ pos))
               (let ((node (car stack)))
                 (cond
                  ((null node) (fail "unexpected end tag"))
                  ((not (string= qname (docx-xml-node-qname node)))
                   (fail (format "mismatched end tag </%s> for <%s>"
                                 qname (docx-xml-node-qname node))))
                  (t
                   (setf (docx-xml-node-content-end node) content-end)
                   (finish node pos)
                   (pop stack)
                   (pop ns-stack)))))))
         (parse-text ()
           (let ((start pos))
             (while (and (< pos len) (/= (aref source pos) ?<))
               (setq pos (1+ pos)))
             (when (> pos start)
               (let ((raw (substring source start pos)))
                 ;; Validate entity references even though the decoded text
                 ;; is produced lazily by `docx-xml-text-content'.
                 (when (string-search "&" raw)
                   (docx-xml--decode-entities
                    (decode-coding-string raw encoding) part-name))
                 (let ((node (docx-xml-node-create
                              :type 'text
                              :start start
                              :end pos
                              :content-start start
                              :content-end pos)))
                   (if stack
                       (add-child node)
                     (unless (string-match-p "\\`[ \t\r\n]*\\'"
                                             raw)
                       (fail "text outside the root element"))))))))
         (parse-comment ()
           (let ((start pos))
             (setq pos (+ pos 4))
             (let ((end (string-search "-->" source pos)))
               (unless end (fail "unterminated comment"))
               (let ((node (docx-xml-node-create
                            :type 'comment :start start :end (+ end 3)
                            :content-start pos :content-end end)))
                 (when stack (add-child node)))
               (setq pos (+ end 3)))))
         (parse-cdata ()
           (let ((start pos))
             (setq pos (+ pos 9))
             (let ((end (string-search "]]>" source pos)))
               (unless end (fail "unterminated CDATA section"))
               (let ((node (docx-xml-node-create
                            :type 'cdata :start start :end (+ end 3)
                            :content-start pos :content-end end)))
                 (when stack (add-child node)))
               (setq pos (+ end 3)))))
         (parse-pi ()
           (let ((start pos))
             (setq pos (+ pos 2))
             (let ((end (string-search "?>" source pos)))
               (unless end (fail "unterminated processing instruction"))
               (let ((node (docx-xml-node-create
                            :type 'pi :start start :end (+ end 2)
                            :content-start pos :content-end end)))
                 (when stack (add-child node)))
               (setq pos (+ end 2))))))
      (while (< pos len)
        (cond
         ((looking-at-p "<!--") (parse-comment))
         ((looking-at-p "<![CDATA[") (parse-cdata))
         ((looking-at-p "<!DOCTYPE") (fail "DOCTYPE declarations are not allowed"))
         ((looking-at-p "<!") (fail "unsupported markup declaration"))
         ((looking-at-p "<?") (parse-pi))
         ((looking-at-p "</") (parse-end-tag))
         ((= (aref source pos) ?<) (parse-start-tag))
         (t (parse-text))))
      (when stack
        (fail (format "unclosed element <%s>" (docx-xml-node-qname (car stack)))))
      (unless root (fail "no root element"))
      (docx-xml-document-create
       :part-name part-name
       :source source
       :root root
       :well-formed t
       :errors nil
       :encoding encoding))))

;;; Navigation

(defun docx-xml-element-p (node)
  "Return non-nil when NODE is an element."
  (eq (docx-xml-node-type node) 'element))

(defun docx-xml-elements (node)
  "Return NODE's element children."
  (seq-filter #'docx-xml-element-p (docx-xml-node-children node)))

(defun docx-xml-child (node namespace-uri local-name)
  "Return NODE's first element child matching NAMESPACE-URI and LOCAL-NAME."
  (seq-find (lambda (child)
              (and (docx-xml-element-p child)
                   (equal (docx-xml-node-local-name child) local-name)
                   (equal (docx-xml-node-namespace-uri child) namespace-uri)))
            (docx-xml-node-children node)))

(defun docx-xml-children (node namespace-uri local-name)
  "Return all of NODE's children matching NAMESPACE-URI and LOCAL-NAME."
  (seq-filter (lambda (child)
                (and (docx-xml-element-p child)
                     (equal (docx-xml-node-local-name child) local-name)
                     (equal (docx-xml-node-namespace-uri child) namespace-uri)))
              (docx-xml-node-children node)))

(defun docx-xml-descendants (node namespace-uri local-name)
  "Return all descendants of NODE matching NAMESPACE-URI and LOCAL-NAME."
  (let (result)
    (dolist (child (docx-xml-node-children node))
      (when (and (docx-xml-element-p child)
                 (equal (docx-xml-node-local-name child) local-name)
                 (equal (docx-xml-node-namespace-uri child) namespace-uri))
        (push child result))
      (setq result (append (docx-xml-descendants child namespace-uri local-name)
                           result)))
    (nreverse result)))

(defun docx-xml-text-content (document node)
  "Return the decoded visible text of NODE in DOCUMENT."
  (let ((pieces nil))
    (dolist (child (docx-xml-node-children node))
      (cond
       ((eq (docx-xml-node-type child) 'text)
        (push (docx-xml--decode-entities
               (decode-coding-string
                (substring (docx-xml-document-source document)
                           (docx-xml-node-start child)
                           (docx-xml-node-end child))
                (docx-xml-document-encoding document))
               (docx-xml-document-part-name document))
              pieces))
       ((eq (docx-xml-node-type child) 'cdata)
        (push (decode-coding-string
               (substring (docx-xml-document-source document)
                          (docx-xml-node-content-start child)
                          (docx-xml-node-content-end child))
               (docx-xml-document-encoding document))
              pieces))
       ((eq (docx-xml-node-type child) 'element)
        (push (docx-xml-text-content document child) pieces))))
    (apply #'concat (nreverse pieces))))

;;; Serialization

(defun docx-xml-splice (source operations)
  "Apply OPERATIONS to SOURCE and return the new bytes.
Each operation is (START END REPLACEMENT-BYTES), with START and END
offsets into SOURCE.  Operations must be non-overlapping and ascending."
  (let ((sorted (sort (copy-sequence operations)
                      (lambda (a b) (< (car a) (car b)))))
        (last 0)
        (pieces nil))
    (dolist (operation sorted)
      (cl-destructuring-bind (start end replacement) operation
        (unless (and (integerp start) (integerp end)
                     (<= 0 start end (length source)))
          (signal 'docx-parse-error
                  (list "invalid edit span")))
        (when (< start last)
          (signal 'docx-parse-error
                  (list "overlapping edit spans")))
        (push (substring source last start) pieces)
        (push replacement pieces)
        (setq last end)))
    (push (substring source last) pieces)
    (apply #'concat (nreverse pieces))))

(defun docx-xml-serialize (document operations)
  "Serialize DOCUMENT by applying OPERATIONS to its immutable source."
  (docx-xml-splice (docx-xml-document-source document) operations))

(provide 'docx-xml)
;;; docx-xml.el ends here
