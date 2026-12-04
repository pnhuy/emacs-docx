;;; docx-refusal-test.el --- Tests for fail-closed behavior -*- lexical-binding: t; -*-

;;; Commentary:

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'docx)
(require 'docx-test-helper)

(defconst docx-refusal-test--cases
  '(("field" "<w:p><w:fldSimple w:instr=\"PAGE\"><w:r><w:t>x</w:t></w:r></w:fldSimple></w:p>")
    ("content control" "<w:p><w:sdt><w:sdtContent><w:r><w:t>x</w:t></w:r></w:sdtContent></w:sdt></w:p>")
    ("hyperlink" "<w:p><w:hyperlink><w:r><w:t>x</w:t></w:r></w:hyperlink></w:p>")
    ("bookmark" "<w:p><w:bookmarkStart w:id=\"1\" w:name=\"b\"/><w:r><w:t>x</w:t></w:r></w:p>")
    ("comment" "<w:p><w:commentRangeStart w:id=\"1\"/><w:r><w:t>x</w:t></w:r><w:commentRangeEnd w:id=\"1\"/></w:p>")
    ("drawing" "<w:p><w:r><w:drawing/></w:r></w:p>")
    ("embedded object" "<w:p><w:r><w:object/></w:r></w:p>")
    ("table" "<w:tbl><w:tr><w:tc><w:p><w:r><w:t>x</w:t></w:r></w:p></w:tc></w:tr></w:tbl>")
    ("tab or line break" "<w:p><w:r><w:t>a</w:t><w:tab/><w:t>b</w:t></w:r></w:p>")
    ("entity-encoded text" "<w:p><w:r><w:t>a &amp; b</w:t></w:r></w:p>"))
  "Body fragments that must be read-only, with their expected reason.")

(defun docx-refusal-test--buffer (body)
  "Create and open a document whose body is BODY."
  (let* ((dir (make-temp-file "docx-refusal-" t))
         (file (expand-file-name "doc.docx" dir)))
    (docx-test-write (docx-test-build-docx
                      (list (cons "word/document.xml" (docx-test-document body))))
                     file)
    (docx-open file)))

(ert-deftest docx-refusal-test-protected-structures ()
  "Every protected structure refuses edits with a reason."
  (dolist (case docx-refusal-test--cases)
    (let ((reason (car case))
          (body (nth 1 case)))
      (let ((buffer (docx-refusal-test--buffer body)))
        (with-current-buffer buffer
          (let ((paragraph (car (docx-projection-paragraphs
                                 (docx-session-projection docx--session)))))
            (should-not (docx-paragraph-editable paragraph))
            (should (equal (docx-paragraph-protected-reason paragraph) reason)))
          (let ((inhibit-read-only t))
            (goto-char (point-min))
            (should-error (insert "!") :type 'docx-protected-region))
          (kill-buffer buffer))))))

(ert-deftest docx-refusal-test-malformed-document-opens-read-only ()
  "A malformed main part opens read-only with an inventory."
  (let* ((dir (make-temp-file "docx-refusal-" t))
         (file (expand-file-name "doc.docx" dir)))
    (docx-test-write
     (docx-test-build-docx
      (list (cons "word/document.xml" "<w:document><w:body><w:p>")))
     file)
    (let ((buffer (docx-open file)))
      (with-current-buffer buffer
        (should (docx-session-read-only docx--session))
        (should (docx-session-blocked-reason docx--session))
        (should (string-match-p "read-only" (buffer-string)))
        (should-error (docx-save) :type 'docx-unsupported-document)
        (kill-buffer buffer)))))

(ert-deftest docx-refusal-test-encrypted-document-refused ()
  "An encrypted package is refused at open."
  (let* ((dir (make-temp-file "docx-refusal-" t))
         (file (expand-file-name "doc.docx" dir))
         (bytes (docx-test-build-docx))
         (copy (copy-sequence bytes))
         (central (string-search "PK\1\2" bytes)))
    (aset copy (+ central 8) 1)
    (docx-test-write copy file)
    (should-error (docx-open file) :type 'docx-unsupported-document)))

(provide 'docx-refusal-test)
;;; docx-refusal-test.el ends here
