;;; docx-zip.el --- ZIP container access for docx -*- lexical-binding: t; -*-

;;; Commentary:
;;
;; Reads and writes the ZIP container of a DOCX file without external
;; programs.  Reading parses the central directory, decompresses `stored'
;; and `deflate' members, and enforces the safety limits.  Writing copies
;; every untouched member's compressed payload verbatim and stores only
;; the members that were modified.
;;
;; Nothing here writes to the source file: `docx-zip-write' always takes
;; an explicit destination chosen by the caller.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'docx)

(cl-defstruct (docx-entry (:constructor docx-entry-create))
  "One member of a DOCX archive."
  name
  method
  crc
  compressed-size
  uncompressed-size
  local-offset
  flags
  time
  date
  external-attrs
  compressed-bytes
  content)

(cl-defstruct (docx-archive (:constructor docx-archive-create))
  "A parsed DOCX archive."
  path
  entries
  order
  size)

(defconst docx-zip--eocd-signature "PK\5\6"
  "End-of-central-directory signature.")

(defconst docx-zip--central-signature #x02014b50
  "Central-directory file header signature.")

(defconst docx-zip--local-signature #x04034b50
  "Local file header signature.")

(defconst docx-zip--zip64-signature #x06064b50
  "ZIP64 end-of-central-directory signature.")

(defvar docx-zip--inflate-capable-p 'unknown
  "Whether the built-in inflate path works in this Emacs.
`unknown' means it has not been tried yet; t and nil are definitive.")

(defvar docx-zip--inflate-tested-p nil
  "Non-nil once the inflate capability has been decided.")

;;; Little-endian readers

(defun docx-zip--u16 (string pos)
  "Read an unsigned 16-bit little-endian integer from STRING at POS."
  (unless (<= (+ pos 2) (length string))
    (signal 'docx-unsafe-archive (list "truncated archive header")))
  (logior (aref string pos) (ash (aref string (1+ pos)) 8)))

(defun docx-zip--u32 (string pos)
  "Read an unsigned 32-bit little-endian integer from STRING at POS."
  (unless (<= (+ pos 4) (length string))
    (signal 'docx-unsafe-archive (list "truncated archive header")))
  (logior (aref string pos)
          (ash (aref string (+ pos 1)) 8)
          (ash (aref string (+ pos 2)) 16)
          (ash (aref string (+ pos 3)) 24)))

;;; CRC-32

(defconst docx-zip--crc-table
  (let ((table (make-vector 256 0)))
    (dotimes (i 256)
      (let ((value i))
        (dotimes (_ 8)
          (setq value (if (= 1 (logand value 1))
                          (logxor (ash value -1) #xedb88320)
                        (ash value -1))))
        (aset table i (logand value #xffffffff))))
    table)
  "CRC-32 lookup table.")

(defun docx-zip--crc32 (string)
  "Return the CRC-32 of STRING."
  (let ((crc #xffffffff)
        (table docx-zip--crc-table))
    (dotimes (i (length string))
      (setq crc (logxor (aref table (logand (logxor crc (aref string i)) #xff))
                        (ash crc -8)))
      (setq crc (logand crc #xffffffff)))
    (logand (logxor crc #xffffffff) #xffffffff)))

;;; Reading

(defun docx-zip--read-file (path)
  "Return the raw bytes of PATH as a unibyte string."
  (unless (file-readable-p path)
    (signal 'docx-save-error (list (format "cannot read %s" path))))
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally path)
    (buffer-string)))

(defun docx-zip--find-eocd (string)
  "Return the offset of the end-of-central-directory record in STRING."
  (let* ((length (length string))
         (start (max 0 (- length 65557)))
         (position (string-search docx-zip--eocd-signature string start))
         (found nil))
    (while position
      (when (and (<= (+ position 22) length)
                 (= (+ position 22
                       (docx-zip--u16 string (+ position 20)))
                    length))
        (setq found position))
      (setq position (string-search docx-zip--eocd-signature string
                                    (1+ position))))
    (or found
        (signal 'docx-unsafe-archive
                (list "end of central directory not found")))))

(defun docx-zip--archive-comment (string eocd)
  "Return the archive comment recorded at EOCD in STRING."
  (let ((length (docx-zip--u16 string (+ eocd 20))))
    (if (> length 0)
        (substring string (+ eocd 22) (+ eocd 22 length))
      "")))

(defun docx-zip--validate-name (name)
  "Signal `docx-unsafe-archive' unless NAME is a safe relative path."
  (when (or (string-empty-p name)
            (string-prefix-p "/" name)
            (string-prefix-p "\\" name)
            (string-match-p "\\`[A-Za-z]:" name)
            (string-match-p "\\\\" name))
    (signal 'docx-unsafe-archive (list (format "unsafe entry name: %s" name))))
  (dolist (segment (split-string name "/"))
    (when (or (string= segment "..") (string= segment ""))
      (signal 'docx-unsafe-archive
              (list (format "unsafe entry name: %s" name)))))
  name)

(defun docx-zip--symlink-entry-p (entry)
  "Return non-nil when ENTRY records a symbolic link."
  (let* ((attrs (docx-entry-external-attrs entry))
         (mode (logand (ash attrs -16) #xffff)))
    (= (logand mode #o170000) #o120000)))

(defun docx-zip--check-entry (entry)
  "Validate ENTRY against the safety rules; return it."
  (docx-zip--validate-name (docx-entry-name entry))
  (when (/= 0 (logand (docx-entry-flags entry) #x01))
    (signal 'docx-unsupported-document
            (list (format "encrypted entry: %s" (docx-entry-name entry)))))
  (when (docx-zip--symlink-entry-p entry)
    (signal 'docx-unsafe-archive
            (list (format "symbolic link entry: %s" (docx-entry-name entry)))))
  (unless (memq (docx-entry-method entry) '(0 8))
    (signal 'docx-unsupported-document
            (list (format "unsupported compression method %d in %s"
                          (docx-entry-method entry)
                          (docx-entry-name entry)))))
  (when (> (docx-entry-uncompressed-size entry) docx-max-entry-size)
    (signal 'docx-unsafe-archive
            (list (format "entry too large: %s" (docx-entry-name entry)))))
  (let ((compressed (docx-entry-compressed-size entry))
        (uncompressed (docx-entry-uncompressed-size entry)))
    (when (and (> uncompressed 0) (= compressed 0))
      (signal 'docx-unsafe-archive
              (list (format "invalid entry sizes: %s" (docx-entry-name entry)))))
    (when (and (> compressed 0)
               (> (/ uncompressed (max 1 compressed)) docx-max-compression-ratio))
      (signal 'docx-unsafe-archive
              (list (format "compression ratio too high: %s"
                            (docx-entry-name entry))))))
  entry)

(defun docx-zip--parse-central-entry (string pos)
  "Parse one central-directory entry at POS in STRING."
  (unless (= (docx-zip--u32 string pos) docx-zip--central-signature)
    (signal 'docx-unsafe-archive
            (list "invalid central directory entry")))
  (let* ((flags (docx-zip--u16 string (+ pos 8)))
         (method (docx-zip--u16 string (+ pos 10)))
         (time (docx-zip--u16 string (+ pos 12)))
         (date (docx-zip--u16 string (+ pos 14)))
         (crc (docx-zip--u32 string (+ pos 16)))
         (compressed-size (docx-zip--u32 string (+ pos 20)))
         (uncompressed-size (docx-zip--u32 string (+ pos 24)))
         (name-length (docx-zip--u16 string (+ pos 28)))
         (external-attrs (docx-zip--u32 string (+ pos 38)))
         (local-offset (docx-zip--u32 string (+ pos 42)))
         (name (decode-coding-string
                (substring string (+ pos 46) (+ pos 46 name-length))
                (if (/= 0 (logand flags #x0800)) 'utf-8 'iso-8859-1))))
    (when (or (= compressed-size #xffffffff)
              (= uncompressed-size #xffffffff)
              (= local-offset #xffffffff))
      (signal 'docx-unsupported-document
              (list "ZIP64 archives are not supported")))
    (docx-entry-create
     :name name
     :method method
     :crc crc
     :compressed-size compressed-size
     :uncompressed-size uncompressed-size
     :local-offset local-offset
     :flags flags
     :time time
     :date date
     :external-attrs external-attrs)))

(defun docx-zip--central-length (entry)
  "Return the total central-directory record length for ENTRY."
  (+ 46 (string-bytes (docx-entry-name entry))))

(defun docx-zip--read-central (string offset count)
  "Read COUNT central-directory records starting at OFFSET in STRING."
  (let ((position offset)
        (entries nil))
    (dotimes (_ count)
      (let ((entry (docx-zip--parse-central-entry string position)))
        (push entry entries)
        (setq position (+ position
                          (docx-zip--central-length entry)
                          (docx-zip--u16 string (+ position 30))
                          (docx-zip--u16 string (+ position 32))))))
    (nreverse entries)))

(defun docx-zip--local-payload (string entry)
  "Return the raw compressed payload of ENTRY from STRING."
  (let* ((offset (docx-entry-local-offset entry))
         (name-length (docx-zip--u16 string (+ offset 26)))
         (extra-length (docx-zip--u16 string (+ offset 28)))
         (data-start (+ offset 30 name-length extra-length))
         (data-end (+ data-start (docx-entry-compressed-size entry))))
    (unless (<= data-end (length string))
      (signal 'docx-unsafe-archive
              (list (format "truncated entry: %s" (docx-entry-name entry)))))
    (substring string data-start data-end)))

(defun docx-zip--inflate-raw (data expected-size)
  "Decompress raw deflate DATA, expecting EXPECTED-SIZE bytes.
Return nil when this Emacs cannot inflate it; the caller decides
whether that means corruption or a missing capability."
  (ignore-errors
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (insert (unibyte-string #x78 #x9c))
      (insert data)
      (insert (unibyte-string 0 0 0 0))
      (zlib-decompress-region (point-min) (point-max) t)
      (let ((result (buffer-string)))
        (when (= (length result) expected-size)
          result)))))

(defun docx-zip--inflate-external (archive entry)
  "Try to decompress ENTRY of ARCHIVE with an optional `unzip' program."
  (when (executable-find "unzip")
    (ignore-errors
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (let ((status (call-process "unzip" nil t nil "-p"
                                    (docx-archive-path archive)
                                    (docx-entry-name entry))))
          (when (and (integerp status) (= 0 status)
                     (= (buffer-size) (docx-entry-uncompressed-size entry)))
            (buffer-string)))))))

(defun docx-zip--inflate (archive entry data)
  "Inflate DATA for ENTRY of ARCHIVE, using the optional fallback if needed."
  (let ((expected (docx-entry-uncompressed-size entry)))
    (cond
     ((or (eq docx-zip--inflate-capable-p t)
          (eq docx-zip--inflate-capable-p 'unknown))
      (or (let ((result (docx-zip--inflate-raw data expected)))
            (when result
              (setq docx-zip--inflate-capable-p t))
            result)
          (when (eq docx-zip--inflate-capable-p 'unknown)
            (let ((external (docx-zip--inflate-external archive entry)))
              (when external
                (setq docx-zip--inflate-capable-p nil))
              external))
          (signal 'docx-unsafe-archive
                  (list (format "corrupt deflate stream: %s"
                                (docx-entry-name entry))))))
     (t
      (or (docx-zip--inflate-external archive entry)
          (signal 'docx-unsupported-document
                  (list (format "cannot decompress entry: %s"
                                (docx-entry-name entry)))))))))

(defun docx-zip-entry-content (archive entry)
  "Return the decompressed bytes of ENTRY in ARCHIVE."
  (or (docx-entry-content entry)
      (let* ((raw (docx-entry-compressed-bytes entry))
             (data (cond
                    ((= 0 (docx-entry-method entry)) raw)
                    ((= 8 (docx-entry-method entry))
                     (docx-zip--inflate archive entry raw))
                    (t
                     (signal 'docx-unsupported-document
                             (list "unsupported compression method")))))
             (crc (docx-zip--crc32 data)))
        (unless (= crc (docx-entry-crc entry))
          (signal 'docx-unsafe-archive
                  (list (format "CRC mismatch in %s" (docx-entry-name entry)))))
        (setf (docx-entry-content entry) data)
        data)))

;;; Opening

(defun docx-zip-open (path)
  "Open PATH as a DOCX archive and return a `docx-archive'."
  (let* ((size (or (file-attribute-size (file-attributes path))
                   0))
         (string (docx-zip--read-file path)))
    (when (> size docx-max-archive-size)
      (signal 'docx-unsafe-archive
              (list (format "archive is %d bytes, above the %d byte limit"
                            size docx-max-archive-size))))
    (when (> (length string) docx-max-archive-size)
      (signal 'docx-unsafe-archive
              (list "archive exceeds the configured size limit")))
    (let* ((eocd (docx-zip--find-eocd string))
           (disk (docx-zip--u16 string (+ eocd 4)))
           (cd-disk (docx-zip--u16 string (+ eocd 6)))
           (count (docx-zip--u16 string (+ eocd 10)))
           (cd-size (docx-zip--u32 string (+ eocd 12)))
           (cd-offset (docx-zip--u32 string (+ eocd 16))))
      (when (or (/= disk 0) (/= cd-disk 0))
        (signal 'docx-unsupported-document (list "multi-disk archives are not supported")))
      (when (or (= count #xffff) (= cd-offset #xffffffff) (= cd-size #xffffffff))
        (signal 'docx-unsupported-document (list "ZIP64 archives are not supported")))
      (when (> count docx-max-entry-count)
        (signal 'docx-unsafe-archive
                (list (format "%d entries exceeds the configured limit" count))))
      (let* ((entries (docx-zip--read-central string cd-offset count))
             (table (make-hash-table :test #'equal))
             (total 0))
        (dolist (entry entries)
          (docx-zip--check-entry entry)
          (when (gethash (docx-entry-name entry) table)
            (signal 'docx-unsafe-archive
                    (list (format "duplicate entry name: %s"
                                  (docx-entry-name entry)))))
          (setf (docx-entry-compressed-bytes entry)
                (docx-zip--local-payload string entry))
          (puthash (docx-entry-name entry) entry table)
          (setq total (+ total (docx-entry-uncompressed-size entry))))
        (when (> total docx-max-total-uncompressed-size)
          (signal 'docx-unsafe-archive
                  (list "total uncompressed size exceeds the configured limit")))
        (docx-archive-create
         :path path
         :entries table
         :order (mapcar #'docx-entry-name entries)
         :size size)))))

(defun docx-zip-entries (archive)
  "Return ARCHIVE's entries in central-directory order."
  (mapcar (lambda (name) (gethash name (docx-archive-entries archive)))
          (docx-archive-order archive)))

(defun docx-zip-entry (archive name)
  "Return the entry named NAME in ARCHIVE, or nil."
  (gethash name (docx-archive-entries archive)))

;;; Writing

(defun docx-zip--u16-string (n)
  "Return N as a two-byte little-endian string."
  (unibyte-string (logand n #xff) (logand (ash n -8) #xff)))

(defun docx-zip--u32-string (n)
  "Return N as a four-byte little-endian string."
  (unibyte-string (logand n #xff)
                  (logand (ash n -8) #xff)
                  (logand (ash n -16) #xff)
                  (logand (ash n -24) #xff)))

(defun docx-zip--put-local (name method time date crc compressed-size
                                 uncompressed-size payload)
  "Insert a local header for NAME into the current buffer.
METHOD, TIME, DATE, CRC, COMPRESSED-SIZE, and UNCOMPRESSED-SIZE are
written before PAYLOAD."
  (insert (docx-zip--u32-string docx-zip--local-signature)
          (docx-zip--u16-string 20)
          (docx-zip--u16-string 0)
          (docx-zip--u16-string method)
          (docx-zip--u16-string time)
          (docx-zip--u16-string date)
          (docx-zip--u32-string crc)
          (docx-zip--u32-string compressed-size)
          (docx-zip--u32-string uncompressed-size)
          (docx-zip--u16-string (string-bytes name))
          (docx-zip--u16-string 0)
          name
          payload))

(defun docx-zip--put-central (name method time date crc compressed-size
                                   uncompressed-size external-attrs offset)
  "Insert a central-directory record for NAME into the current buffer.
METHOD, TIME, DATE, CRC, COMPRESSED-SIZE, UNCOMPRESSED-SIZE,
EXTERNAL-ATTRS, and OFFSET are written."
  (insert (docx-zip--u32-string docx-zip--central-signature)
          (docx-zip--u16-string 20)
          (docx-zip--u16-string 20)
          (docx-zip--u16-string 0)
          (docx-zip--u16-string method)
          (docx-zip--u16-string time)
          (docx-zip--u16-string date)
          (docx-zip--u32-string crc)
          (docx-zip--u32-string compressed-size)
          (docx-zip--u32-string uncompressed-size)
          (docx-zip--u16-string (string-bytes name))
          (docx-zip--u16-string 0)
          (docx-zip--u16-string 0)
          (docx-zip--u16-string 0)
          (docx-zip--u16-string 0)
          (docx-zip--u32-string external-attrs)
          (docx-zip--u32-string offset)
          name))

(defun docx-zip-write (archive destination replacements)
  "Write ARCHIVE to DESTINATION, substituting REPLACEMENTS.
REPLACEMENTS is an alist of entry name to new uncompressed bytes.
Untouched entries keep their original compressed payload and metadata."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (let ((records nil))
      (dolist (entry (docx-zip-entries archive))
        (let* ((name (docx-entry-name entry))
               (replacement (cdr (assoc name replacements)))
               (method (if replacement 0 (docx-entry-method entry)))
               (payload (if replacement
                            replacement
                          (docx-entry-compressed-bytes entry)))
               (crc (if replacement
                        (docx-zip--crc32 replacement)
                      (docx-entry-crc entry)))
               (compressed-size (if replacement
                                    (length replacement)
                                  (docx-entry-compressed-size entry)))
               (uncompressed-size (if replacement
                                      (length replacement)
                                    (docx-entry-uncompressed-size entry)))
               (offset (1- (point))))
          (push (list name method (docx-entry-time entry) (docx-entry-date entry)
                      crc compressed-size uncompressed-size
                      (docx-entry-external-attrs entry) offset)
                records)
          (docx-zip--put-local name method (docx-entry-time entry)
                               (docx-entry-date entry) crc
                               compressed-size uncompressed-size payload)))
      (let ((cd-start (1- (point))))
        (setq records (nreverse records))
        (dolist (record records)
          (cl-destructuring-bind (name method time date crc csize usize
                                       attrs offset)
              record
            (docx-zip--put-central name method time date crc csize usize
                                   attrs offset)))
        (insert (docx-zip--u32-string #x06054b50)
                (docx-zip--u16-string 0)
                (docx-zip--u16-string 0)
                (docx-zip--u16-string (length records))
                (docx-zip--u16-string (length records))
                (docx-zip--u32-string (- (point) (1+ cd-start)))
                (docx-zip--u32-string cd-start)
                (docx-zip--u16-string 0)))
      (let ((coding-system-for-write 'binary))
        (write-region (point-min) (point-max) destination nil 'silent))))
  destination)

(provide 'docx-zip)
;;; docx-zip.el ends here
