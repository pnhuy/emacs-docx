;;; docx-xml-test.el --- Tests for docx-xml -*- lexical-binding: t; -*-

;;; Commentary:

;;; Code:

(require 'ert)
(require 'docx)
(require 'docx-xml)
(require 'docx-test-helper)

(defun docx-xml-test--parse (string &optional part)
  (docx-xml-parse (or part "test.xml") (string-to-unibyte string)))

(ert-deftest docx-xml-test-parses-root ()
  "The root element and its namespace are resolved."
  (let* ((doc (docx-xml-test--parse (docx-test-document)))
         (root (docx-xml-document-root doc)))
    (should (eq (docx-xml-node-type root) 'element))
    (should (equal (docx-xml-node-local-name root) "document"))
    (should (equal (docx-xml-node-namespace-uri root) docx-test-namespace))
    (should (docx-xml-child root docx-test-namespace "body"))))

(ert-deftest docx-xml-test-spans-round-trip ()
  "Slicing a node's span returns its original bytes."
  (let* ((source (string-to-unibyte (docx-test-document)))
         (doc (docx-xml-parse "test.xml" source))
         (root (docx-xml-document-root doc))
         (slice (substring source
                           (docx-xml-node-start root)
                           (docx-xml-node-end root))))
    (should (string= (docx-xml-document-source doc) source))
    (should (string-prefix-p "<w:document" slice))))

(ert-deftest docx-xml-test-attribute-order-and-quotes ()
  "Attributes keep their source order, spelling, and quoting."
  (let* ((source (string-to-unibyte
                  "<r xmlns:w=\"urn:w\" b='2' a=\"1\"/>"))
         (doc (docx-xml-parse "p" source))
         (root (docx-xml-document-root doc)))
    (should (equal (mapcar #'docx-xml-attr-qname (docx-xml-node-attrs root))
                   '("xmlns:w" "b" "a")))
    (should (string-match-p "b='2'" (docx-xml-document-source doc)))))

(ert-deftest docx-xml-test-text-decodes-entities ()
  "Text content decodes predefined and numeric entities."
  (let* ((doc (docx-xml-test--parse
               "<r xmlns:w=\"urn:w\"><w:t>a &amp; b &#65;</w:t></r>"))
         (t-node (docx-xml-descendants (docx-xml-document-root doc)
                                       "urn:w" "t")))
    (should (equal (docx-xml-text-content doc (car t-node)) "a & b A"))))

(ert-deftest docx-xml-test-whitespace-and-cdata-preserved ()
  "Whitespace and CDATA are preserved in the source spans."
  (let* ((source (string-to-unibyte
                  "<r xmlns:w=\"urn:w\"><w:t>  a <![CDATA[b<c]]> d  </w:t></r>"))
         (doc (docx-xml-parse "p" source)))
    (should (string-match-p "  a <!\\[CDATA\\[b<c\\]\\]> d  "
                            (docx-xml-document-source doc)))
    (should (string-match-p " a b<c d "
                            (docx-xml-text-content
                             doc
                             (car (docx-xml-descendants
                                   (docx-xml-document-root doc) "urn:w" "t")))))))

(ert-deftest docx-xml-test-strict-namespace ()
  "Strict OOXML namespaces resolve without special cases."
  (let* ((strict "http://purl.oclc.org/ooxml/wordprocessingml/main")
         (doc (docx-xml-test--parse
               (format "<w:document xmlns:w=\"%s\"><w:body/></w:document>" strict)))
         (root (docx-xml-document-root doc)))
    (should (equal (docx-xml-node-namespace-uri root) strict))
    (should (docx-xml-child root strict "body"))))

(ert-deftest docx-xml-test-malformed-is-rejected ()
  "Mismatched and unclosed tags signal `docx-parse-error'."
  (should-error (docx-xml-test--parse "<a><b></a></b>") :type 'docx-parse-error)
  (should-error (docx-xml-test--parse "<a><b>") :type 'docx-parse-error))

(ert-deftest docx-xml-test-doctype-is-rejected ()
  "DOCTYPE declarations are refused."
  (should-error (docx-xml-test--parse
                 "<!DOCTYPE x [<!ENTITY e \"x\">]><x>&e;</x>")
                :type 'docx-parse-error))

(ert-deftest docx-xml-test-unknown-entity-is-rejected ()
  "Custom entities are refused."
  (should-error (docx-xml-test--parse "<x>&nbsp;</x>") :type 'docx-parse-error))

(ert-deftest docx-xml-test-zero-splice-identity ()
  "Serializing with no operations returns the original bytes."
  (let* ((source (string-to-unibyte (docx-test-document)))
         (doc (docx-xml-parse "p" source)))
    (should (string= (docx-xml-serialize doc nil) source))))

(ert-deftest docx-xml-test-splice-applies-operations ()
  "Splices replace exactly the requested byte ranges."
  (should (string= (docx-xml-splice
                    (string-to-unibyte "abcdef")
                    (list (list 1 3 (string-to-unibyte "XY"))
                          (list 4 4 (string-to-unibyte "!"))))
                   "aXYd!ef")))

(ert-deftest docx-xml-test-splice-rejects-overlaps ()
  "Overlapping operations are refused."
  (should-error (docx-xml-splice
                 (string-to-unibyte "abcdef")
                 (list (list 1 4 (string-to-unibyte "X"))
                       (list 3 5 (string-to-unibyte "Y"))))
                :type 'docx-parse-error))

(provide 'docx-xml-test)
;;; docx-xml-test.el ends here
