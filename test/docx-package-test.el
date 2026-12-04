;;; docx-package-test.el --- Tests for docx-package -*- lexical-binding: t; -*-

;;; Commentary:

;;; Code:

(require 'ert)
(require 'docx)
(require 'docx-zip)
(require 'docx-package)
(require 'docx-test-helper)

(defun docx-package-test--archive (bytes)
  "Write BYTES to a temp file and return an opened archive."
  (let ((path (make-temp-file "docx-package-" nil ".docx")))
    (docx-test-write bytes path)
    (docx-zip-open path)))

(defun docx-package-test--package (&optional parts)
  "Load a package built from PARTS."
  (docx-package-load (docx-package-test--archive (docx-test-build-docx parts))))

(ert-deftest docx-package-test-loads-main-part ()
  "The main document part is discovered through the package rels."
  (let ((package (docx-package-test--package)))
    (should (equal (docx-package-main-part package) "word/document.xml"))
    (should (eq (docx-package-main-kind package) 'document))
    (should (docx-package-content-type-for package "word/document.xml"))))

(ert-deftest docx-package-test-content-type-coverage ()
  "Every ordinary part resolves a content type, and unknown parts are flagged."
  (let ((package (docx-package-test--package)))
    (should (string-match-p "xml" (docx-package-content-type-for package "[Content_Types].xml")))
    (should (string-match-p "relationships"
                            (docx-package-content-type-for package "_rels/.rels")))
    (should (null (docx-package-content-type-for package "unknown.bin")))))

(ert-deftest docx-package-test-validate-reports-missing-type ()
  "A part without a declaration is reported."
  (let* ((bytes (docx-test-build-docx
                 (list (cons "word/extra.bin" "x"))))
         (package (docx-package-load (docx-package-test--archive bytes))))
    (should (seq-find (lambda (problem)
                        (string-match-p "extra.bin" problem))
                      (docx-package-validate package)))))

(ert-deftest docx-package-test-validate-reports-dangling-rel ()
  "A relationship to a missing part is reported."
  (let* ((rels (concat "<?xml version=\"1.0\"?>\n"
                       "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
                       "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/>"
                       "<Relationship Id=\"rId2\" Type=\"urn:x\" Target=\"word/missing.xml\"/>"
                       "</Relationships>"))
         (package (docx-package-test--package
                   (list (cons "_rels/.rels" rels)))))
    (should (seq-find (lambda (problem)
                        (string-match-p "dangling" problem))
                      (docx-package-validate package)))))

(ert-deftest docx-package-test-external-rels-are-not-fetched ()
  "External relationships are recorded but never resolved or fetched."
  (let* ((rels (concat "<?xml version=\"1.0\"?>\n"
                       "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
                       "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/>"
                       "<Relationship Id=\"rId2\" Type=\"urn:external\" Target=\"https://example.com/x\" TargetMode=\"External\"/>"
                       "</Relationships>"))
         (bytes (docx-test-build-docx (list (cons "_rels/.rels" rels))))
         (archive (docx-package-test--archive bytes)))
    (cl-letf (((symbol-function 'url-retrieve)
               (lambda (&rest _) (error "network access")))
              ((symbol-function 'call-process)
               (lambda (&rest _) (error "process spawned")))
              ((symbol-function 'start-process)
               (lambda (&rest _) (error "process spawned"))))
      (let* ((package (docx-package-load archive))
             (rels-list (gethash "" (docx-package-rels package)))
             (external (seq-find (lambda (rel)
                                   (equal (docx-rel-target-mode rel) 'external))
                                 rels-list)))
        (should external)
        (should (null (docx-package-relationship-target external)))))))

(ert-deftest docx-package-test-strict-main-relationship ()
  "The strict officeDocument relationship locates the main part."
  (let* ((rels (concat "<?xml version=\"1.0\"?>\n"
                       "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
                       "<Relationship Id=\"rId1\" Type=\"http://purl.oclc.org/ooxml/officeDocument/relationships/officeDocument\" Target=\"word/document.xml\"/>"
                       "</Relationships>"))
         (package (docx-package-test--package
                   (list (cons "_rels/.rels" rels)))))
    (should (equal (docx-package-main-part package) "word/document.xml"))))

(ert-deftest docx-package-test-relative-target-resolution ()
  "Targets resolve relative to their source part."
  (should (equal (docx-package--resolve-target "word/document.xml" "media/image1.png")
                 "word/media/image1.png"))
  (should (equal (docx-package--resolve-target "word/document.xml" "../custom.xml")
                 "custom.xml"))
  (should (equal (docx-package--resolve-target "" "word/document.xml")
                 "word/document.xml"))
  (should (equal (docx-package--resolve-target "word/document.xml" "/word/x.xml")
                 "word/x.xml")))

(provide 'docx-package-test)
;;; docx-package-test.el ends here
