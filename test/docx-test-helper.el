;;; docx-test-helper.el --- Test helpers for docx -*- lexical-binding: t; -*-

;;; Commentary:
;;
;; Independent test fixtures.  The ZIP writer here is deliberately
;; stored-only and uses a bitwise CRC-32 with no lookup table, so the
;; production reader cannot validate itself against its own writer.
;;
;; Deflate fixtures use precomputed raw-deflate blobs (see
;; `docx-test-deflate-blobs').  They were produced offline with:
;;
;;   python3 -c 'import zlib,sys
;;   c=zlib.compressobj(9,zlib.DEFLATED,-15); d=sys.stdin.buffer.read();
;;   sys.stdout.buffer.write(c.compress(d)+c.flush())'
;;
;; Emacs has no compression primitive, and using the production writer
;; would make the inflate tests circular.

;;; Code:

(require 'cl-lib)

(defun docx-test-u16 (n)
  "Encode N as a two-byte little-endian unibyte string."
  (unibyte-string (logand n #xff) (logand (ash n -8) #xff)))

(defun docx-test-u32 (n)
  "Encode N as a four-byte little-endian unibyte string."
  (unibyte-string (logand n #xff)
                  (logand (ash n -8) #xff)
                  (logand (ash n -16) #xff)
                  (logand (ash n -24) #xff)))

(defun docx-test-hex (hex)
  "Decode HEX into a unibyte string."
  (let ((bytes nil) (i 0) (len (length hex)))
    (while (< i len)
      (push (string-to-number (substring hex i (+ i 2)) 16) bytes)
      (setq i (+ i 2)))
    (apply #'unibyte-string (nreverse bytes))))

(defun docx-test-crc32 (string)
  "Return the CRC-32 of STRING using a bitwise algorithm."
  (let ((crc #xffffffff) (i 0) (len (length string)))
    (while (< i len)
      (setq crc (logxor crc (aref string i)))
      (dotimes (_ 8)
        (setq crc (if (= 1 (logand crc 1))
                      (logxor (ash crc -1) #xedb88320)
                    (ash crc -1))))
      (setq i (1+ i)))
    (logand (logxor crc #xffffffff) #xffffffff)))

(defun docx-test-deflate-pairs ()
  "Return a list of (PLAINTEXT DEFLATED-BYTES) pairs for tests."
  (list (cons "" (docx-test-hex "0300"))
        (cons "hello" (docx-test-hex "cb48cdc9c90700"))
        (cons (make-string 5000 ?A)
              (docx-test-hex "edc13101000000c2a06ceb5fca147e4001000000006f03"))))

(defun docx-test-zip (entries)
  "Build a ZIP from ENTRIES and return it as a unibyte string.
Each entry is a plist with :name, :data, optional :method, :compressed,
:crc, and :usize.  The writer is stored-only unless :method 8 and
:compressed are supplied explicitly."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (let ((records nil))
      (dolist (entry entries)
        (let* ((name (plist-get entry :name))
               (data (plist-get entry :data))
               (method (or (plist-get entry :method) 0))
               (compressed (or (plist-get entry :compressed) data))
               (usize (or (plist-get entry :usize) (length data)))
               (crc (or (plist-get entry :crc) (docx-test-crc32 data)))
               (attrs (or (plist-get entry :external-attrs) 0))
               (offset (1- (point))))
          (push (list name method compressed usize crc attrs offset) records)
          (insert (docx-test-u32 #x04034b50)
                  (docx-test-u16 20)      ; version needed
                  (docx-test-u16 0)       ; flags
                  (docx-test-u16 method)
                  (docx-test-u16 0)       ; time
                  (docx-test-u16 #x21)    ; date: 1980-01-01
                  (docx-test-u32 crc)
                  (docx-test-u32 (length compressed))
                  (docx-test-u32 usize)
                  (docx-test-u16 (length name))
                  (docx-test-u16 0)
                  name
                  compressed)))
      (let ((cd-start (1- (point))))
        (dolist (record (reverse records))
          (cl-destructuring-bind (name method compressed usize crc attrs offset) record
            (insert (docx-test-u32 #x02014b50)
                    (docx-test-u16 20)    ; version made by
                    (docx-test-u16 20)    ; version needed
                    (docx-test-u16 0)     ; flags
                    (docx-test-u16 method)
                    (docx-test-u16 0)
                    (docx-test-u16 #x21)
                    (docx-test-u32 crc)
                    (docx-test-u32 (length compressed))
                    (docx-test-u32 usize)
                    (docx-test-u16 (length name))
                    (docx-test-u16 0)     ; extra
                    (docx-test-u16 0)     ; comment
                    (docx-test-u16 0)     ; disk
                    (docx-test-u16 0)     ; internal attrs
                    (docx-test-u32 attrs) ; external attrs
                    (docx-test-u32 offset)
                    name)))
        (let ((cd-size (- (point) (1+ cd-start)))
              (count (length records)))
          (insert (docx-test-u32 #x06054b50)
                  (docx-test-u16 0) (docx-test-u16 0)
                  (docx-test-u16 count) (docx-test-u16 count)
                  (docx-test-u32 cd-size)
                  (docx-test-u32 cd-start)
                  (docx-test-u16 0)))))
    (buffer-string)))

(defconst docx-test-content-types
  (concat "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
          "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
          "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
          "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
          "<Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/>"
          "</Types>")
  "Minimal [Content_Types].xml.")

(defconst docx-test-rels
  (concat "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
          "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
          "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/>"
          "</Relationships>")
  "Minimal package relationship part.")

(defconst docx-test-namespace
  "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
  "Transitional WordprocessingML namespace.")

(defun docx-test-document (&optional body)
  "Return a minimal word/document.xml with BODY."
  (concat "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
          "<w:document xmlns:w=\"" docx-test-namespace "\">"
          "<w:body>"
          (or body "<w:p><w:r><w:t>Hello</w:t></w:r></w:p>")
          "<w:sectPr/></w:body></w:document>"))

(defun docx-test-build-docx (&optional parts)
  "Build a DOCX from PARTS, an alist of part name to string.
Default parts cover the content types, package rels, and document."
  (let ((all (copy-sequence parts)))
    (unless (assoc "[Content_Types].xml" all)
      (setq all (append all (list (cons "[Content_Types].xml" docx-test-content-types)))))
    (unless (assoc "_rels/.rels" all)
      (setq all (append all (list (cons "_rels/.rels" docx-test-rels)))))
    (unless (assoc "word/document.xml" all)
      (setq all (append all (list (cons "word/document.xml" (docx-test-document))))))
    (docx-test-zip (mapcar (lambda (cell)
                             (list :name (car cell) :data (cdr cell)))
                           all))))

(defun docx-test-write (string file)
  "Write STRING to FILE as binary bytes."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert string)
    (let ((coding-system-for-write 'binary))
      (write-region (point-min) (point-max) file nil 'silent))))

(defun docx-test-read (file)
  "Read FILE as binary bytes."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file)
    (buffer-string)))

(defmacro docx-test-with-temp-dir (var &rest body)
  "Bind VAR to a fresh temporary directory and run BODY."
  (declare (indent 1) (debug t))
  `(let ((,var (file-name-as-directory (make-temp-file "docx-test-" t))))
     (unwind-protect
         (progn ,@body)
       (ignore-errors (delete-directory ,var t)))))

(defmacro docx-test-with-docx (file &rest body)
  "Create a temporary DOCX file and run BODY with FILE bound.
The document contains one paragraph whose text is \"Hello\"."
  (declare (indent 1) (debug t))
  `(docx-test-with-temp-dir docx-test--dir
     (let ((,file (expand-file-name "test.docx" docx-test--dir)))
       (docx-test-write (docx-test-build-docx) ,file)
       ,@body)))

(provide 'docx-test-helper)
;;; docx-test-helper.el ends here
