;;; docx-project-test.el --- Tests for docx-project -*- lexical-binding: t; -*-

;;; Commentary:

;;; Code:

(require 'ert)
(require 'docx)
(require 'docx-zip)
(require 'docx-package)
(require 'docx-project)
(require 'docx-test-helper)

(defun docx-project-test--projection (body &optional parts)
  "Build a projection for a document whose body is BODY.
When BODY is nil, PARTS must contain the complete document part."
  (let* ((all (if body
                  (cons (cons "word/document.xml" (docx-test-document body)) parts)
                parts))
         (bytes (docx-test-build-docx all))
         (path (make-temp-file "docx-project-" nil ".docx")))
    (docx-test-write bytes path)
    (docx-project-build (docx-package-load (docx-zip-open path)))))

(defun docx-project-test--first (projection)
  (car (docx-projection-paragraphs projection)))

(ert-deftest docx-project-test-simple-paragraph ()
  "A simple paragraph is editable and maps to its text node."
  (let* ((projection (docx-project-test--projection
                      "<w:p><w:r><w:t>Hello</w:t></w:r></w:p>"))
         (paragraph (docx-project-test--first projection))
         (segment (car (docx-projection-segments projection))))
    (should (equal (docx-projection-text projection) "Hello"))
    (should (docx-paragraph-editable paragraph))
    (should (= (length (docx-projection-segments projection)) 1))
    (should (equal (docx-segment-text segment) "Hello"))
    (should (= (docx-segment-buffer-start segment) 0))
    (should (= (docx-segment-buffer-end segment) 5))
    (should (equal (docx-project-byte-offset segment 0)
                   (docx-segment-node-start segment)))
    (should (= (docx-project-byte-offset segment 2)
               (+ 2 (docx-segment-node-start segment))))))

(ert-deftest docx-project-test-multiple-paragraphs ()
  "Paragraphs are joined by newlines and mapped in order."
  (let* ((projection (docx-project-test--projection
                      (concat "<w:p><w:r><w:t>One</w:t></w:r></w:p>"
                              "<w:p><w:r><w:t>Two</w:t></w:r></w:p>")))
         (segments (docx-projection-segments projection)))
    (should (equal (docx-projection-text projection) "One\nTwo"))
    (should (= (length segments) 2))
    (should (= (docx-segment-buffer-start (nth 1 segments)) 4))))

(ert-deftest docx-project-test-tracked-changes-protected ()
  "Tracked changes make the paragraph read-only."
  (let* ((projection (docx-project-test--projection
                      "<w:p><w:ins><w:r><w:t>x</w:t></w:r></w:ins></w:p>"))
         (paragraph (docx-project-test--first projection)))
    (should-not (docx-paragraph-editable paragraph))
    (should (equal (docx-paragraph-protected-reason paragraph) "tracked change"))))

(ert-deftest docx-project-test-content-control-protected ()
  "Content controls make the paragraph read-only."
  (let* ((projection (docx-project-test--projection
                      "<w:p><w:sdt><w:sdtContent><w:r><w:t>x</w:t></w:r>\
</w:sdtContent></w:sdt></w:p>"))
         (paragraph (docx-project-test--first projection)))
    (should-not (docx-paragraph-editable paragraph))
    (should (equal (docx-paragraph-protected-reason paragraph) "content control"))))

(ert-deftest docx-project-test-hyperlink-protected ()
  "Hyperlinks make the paragraph read-only."
  (let* ((projection (docx-project-test--projection
                      "<w:p><w:hyperlink><w:r><w:t>x</w:t></w:r></w:hyperlink></w:p>"))
         (paragraph (docx-project-test--first projection)))
    (should-not (docx-paragraph-editable paragraph))
    (should (equal (docx-paragraph-protected-reason paragraph) "hyperlink"))))

(ert-deftest docx-project-test-table-protected ()
  "Paragraphs inside a table are read-only."
  (let* ((projection (docx-project-test--projection
                      (concat "<w:p><w:r><w:t>body</w:t></w:r></w:p>"
                              "<w:tbl><w:tr><w:tc>"
                              "<w:p><w:r><w:t>cell</w:t></w:r></w:p>"
                              "</w:tc></w:tr></w:tbl>")))
         (paragraphs (docx-projection-paragraphs projection)))
    (should (docx-paragraph-editable (nth 0 paragraphs)))
    (should-not (docx-paragraph-editable (nth 1 paragraphs)))
    (should (equal (docx-paragraph-protected-reason (nth 1 paragraphs)) "table"))))

(ert-deftest docx-project-test-entity-text-protected ()
  "Entity-encoded text is read-only to avoid span drift."
  (let* ((projection (docx-project-test--projection
                      "<w:p><w:r><w:t>a &amp; b</w:t></w:r></w:p>"))
         (paragraph (docx-project-test--first projection)))
    (should-not (docx-paragraph-editable paragraph))
    (should (equal (docx-paragraph-protected-reason paragraph)
                   "entity-encoded text"))
    (should (equal (docx-paragraph-text paragraph) "a & b"))))

(ert-deftest docx-project-test-paragraph-limit ()
  "A document above the paragraph limit is refused."
  (let ((docx-max-paragraphs 0))
    (should-error (docx-project-test--projection
                   "<w:p><w:r><w:t>x</w:t></w:r></w:p>")
                  :type 'docx-unsupported-document)))

(ert-deftest docx-project-test-strict-namespace ()
  "Paragraphs are found in strict OOXML documents."
  (let* ((strict "http://purl.oclc.org/ooxml/wordprocessingml/main")
         (body (concat "<w:document xmlns:w=\"" strict "\"><w:body>"
                       "<w:p><w:r><w:t>Strict</w:t></w:r></w:p>"
                       "</w:body></w:document>"))
         (projection (docx-project-test--projection
                      nil (list (cons "word/document.xml" body)))))
    (should (equal (docx-projection-text projection) "Strict"))
    (should (docx-paragraph-editable (docx-project-test--first projection)))))

(provide 'docx-project-test)
;;; docx-project-test.el ends here
