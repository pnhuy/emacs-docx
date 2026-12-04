;;; docx-zip-test.el --- Tests for docx-zip -*- lexical-binding: t; -*-

;;; Commentary:

;;; Code:

(require 'ert)
(require 'docx)
(require 'docx-zip)
(require 'docx-test-helper)

(defun docx-zip-test--file (bytes)
  "Write BYTES to a temporary file and return its path."
  (let ((path (make-temp-file "docx-zip-" nil ".docx")))
    (docx-test-write bytes path)
    path))

(defun docx-zip-test--eocd (string)
  "Return the offset of the last EOCD signature in STRING."
  (let ((position 0) (last nil))
    (while (setq position (string-search "PK\5\6" string position))
      (setq last position)
      (setq position (1+ position)))
    last))

(ert-deftest docx-zip-test-crc32-matches-independent-implementation ()
  "Production CRC-32 equals the bitwise reference implementation."
  (dolist (string '("" "a" "hello" "The quick brown fox"))
    (should (= (docx-zip--crc32 (string-to-unibyte string))
               (docx-test-crc32 (string-to-unibyte string))))))

(ert-deftest docx-zip-test-opens-stored-entries ()
  "Stored entries are listed and decompressed."
  (let ((path (docx-zip-test--file (docx-test-build-docx))))
    (unwind-protect
        (let ((archive (docx-zip-open path)))
          (should (equal (docx-archive-order archive)
                         '("[Content_Types].xml" "_rels/.rels" "word/document.xml")))
          (should (string-match-p "w:document"
                                  (docx-zip-entry-content
                                   archive
                                   (docx-zip-entry archive "word/document.xml")))))
      (delete-file path))))

(ert-deftest docx-zip-test-deflate-member ()
  "A raw-deflate member decompresses to the expected bytes."
  (let* ((pair (nth 1 (docx-test-deflate-pairs)))
         (plain (car pair))
         (raw (cdr pair))
         (path (docx-zip-test--file
                (docx-test-zip (list (list :name "a.txt" :data plain
                                           :method 8 :compressed raw
                                           :usize (length plain)))))))
    (unwind-protect
        (let* ((archive (docx-zip-open path))
               (entry (docx-zip-entry archive "a.txt")))
          (should (equal (docx-zip-entry-content archive entry) plain)))
      (delete-file path))))

(ert-deftest docx-zip-test-deflate-large-member ()
  "A large repetitive member decompresses correctly."
  (let* ((pair (nth 2 (docx-test-deflate-pairs)))
         (plain (car pair))
         (raw (cdr pair))
         (path (docx-zip-test--file
                (docx-test-zip (list (list :name "a.txt" :data plain
                                           :method 8 :compressed raw
                                           :usize (length plain)))))))
    (unwind-protect
        (let ((docx-max-compression-ratio 1000))
          (let* ((archive (docx-zip-open path))
                 (entry (docx-zip-entry archive "a.txt")))
            (should (= (length (docx-zip-entry-content archive entry))
                       (length plain)))))
      (delete-file path))))

(ert-deftest docx-zip-test-crc-mismatch ()
  "A wrong CRC is rejected."
  (let ((path (docx-zip-test--file
               (docx-test-zip (list (list :name "a.txt" :data "hello" :crc 0))))))
    (unwind-protect
        (let ((archive (docx-zip-open path)))
          (should-error (docx-zip-entry-content archive
                                                (docx-zip-entry archive "a.txt"))
                        :type 'docx-unsafe-archive))
      (delete-file path))))

(ert-deftest docx-zip-test-unsafe-paths ()
  "Traversal and absolute entry names are refused."
  (dolist (name '("../evil" "/etc/passwd" "C:/windows" "a\\b" "a//b"))
    (let ((path (docx-zip-test--file
                 (docx-test-zip (list (list :name name :data "x"))))))
      (unwind-protect
          (should-error (docx-zip-open path) :type 'docx-unsafe-archive)
        (delete-file path)))))

(ert-deftest docx-zip-test-symlink-entry ()
  "A symbolic-link entry is refused."
  (let ((path (docx-zip-test--file
               (docx-test-zip (list (list :name "link"
                                          :data "/etc/passwd"
                                          :external-attrs (ash #o120777 16)))))))
    (unwind-protect
        (should-error (docx-zip-open path) :type 'docx-unsafe-archive)
      (delete-file path))))

(ert-deftest docx-zip-test-duplicate-names ()
  "Duplicate entry names are refused."
  (let ((path (docx-zip-test--file
               (docx-test-zip (list (list :name "a" :data "1")
                                    (list :name "a" :data "2"))))))
    (unwind-protect
        (should-error (docx-zip-open path) :type 'docx-unsafe-archive)
      (delete-file path))))

(ert-deftest docx-zip-test-encrypted-entry ()
  "The encryption flag is refused."
  (let* ((bytes (docx-test-zip (list (list :name "a" :data "x"))))
         (path (docx-zip-test--file bytes)))
    (unwind-protect
        (let ((copy (copy-sequence bytes))
              (central (string-search "PK\1\2" bytes)))
          (aset copy (+ central 8) 1)
          (docx-test-write copy path)
          (should-error (docx-zip-open path)
                        :type 'docx-unsupported-document))
      (delete-file path))))

(ert-deftest docx-zip-test-truncated-archive ()
  "A truncated archive is refused."
  (let* ((bytes (docx-test-build-docx))
         (path (docx-zip-test--file (substring bytes 0 (/ (length bytes) 2)))))
    (unwind-protect
        (should-error (docx-zip-open path) :type 'docx-unsafe-archive)
      (delete-file path))))

(ert-deftest docx-zip-test-zip64-sentinel ()
  "A ZIP64 entry-count sentinel is refused."
  (let* ((bytes (docx-test-build-docx))
         (copy (copy-sequence bytes))
         (eocd (docx-zip-test--eocd bytes))
         (path (docx-zip-test--file bytes)))
    (unwind-protect
        (progn
          (aset copy (+ eocd 8) #xff)
          (aset copy (+ eocd 9) #xff)
          (aset copy (+ eocd 10) #xff)
          (aset copy (+ eocd 11) #xff)
          (docx-test-write copy path)
          (should-error (docx-zip-open path)
                        :type 'docx-unsupported-document))
      (delete-file path))))

(ert-deftest docx-zip-test-entry-count-limit ()
  "The configured entry-count limit is enforced."
  (let ((path (docx-zip-test--file
               (docx-test-zip (list (list :name "a" :data "1")
                                    (list :name "b" :data "2"))))))
    (unwind-protect
        (let ((docx-max-entry-count 1))
          (should-error (docx-zip-open path) :type 'docx-unsafe-archive))
      (delete-file path))))

(ert-deftest docx-zip-test-write-roundtrip ()
  "Writing preserves untouched payloads and applies replacements."
  (let* ((source (docx-test-build-docx))
         (in (docx-zip-test--file source))
         (out (make-temp-file "docx-zip-out-" nil ".docx"))
         (new "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body/></w:document>"))
    (unwind-protect
        (let* ((archive (docx-zip-open in))
               (before (docx-test-read in)))
          (docx-zip-write archive out
                          (list (cons "word/document.xml" new)))
          (let ((written (docx-zip-open out)))
            (should (string= (docx-zip-entry-content
                              written (docx-zip-entry written "word/document.xml"))
                             new))
            (should (string= (docx-zip-entry-content
                              written (docx-zip-entry written "_rels/.rels"))
                             (docx-zip-entry-content
                              archive (docx-zip-entry archive "_rels/.rels"))))
            (should (equal (docx-archive-order written)
                           (docx-archive-order archive)))))
      (ignore-errors (delete-file in))
      (ignore-errors (delete-file out)))))

(provide 'docx-zip-test)
;;; docx-zip-test.el ends here
