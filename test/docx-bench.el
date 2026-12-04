;;; docx-bench.el --- Benchmark for docx -*- lexical-binding: t; -*-

;;; Commentary:
;;
;; Non-gating performance measurement for SC-011.  It reports the open
;; time for a 50-page document and asserts only a generous regression
;; ceiling, so shared CI runners cannot make it flaky.

;;; Code:

(require 'ert)
(require 'docx)
(require 'docx-test-helper)

(defun docx-bench--document (paragraphs)
  "Return a document.xml with PARAGRAPHS simple paragraphs."
  (let ((body (mapconcat (lambda (index)
                           (format "<w:p><w:r><w:t>Paragraph %d</w:t></w:r></w:p>"
                                   index))
                         (number-sequence 1 paragraphs)
                         "")))
    (docx-test-document body)))

(defun docx-bench-run ()
  "Measure opening a 50-page document and report the result."
  (let ((docx-max-paragraphs 100000)
        (paragraphs 2000))
    (docx-test-with-temp-dir dir
      (let* ((file (expand-file-name "bench.docx" dir))
             (bytes (docx-test-build-docx
                     (list (cons "word/document.xml"
                                 (docx-bench--document paragraphs))))))
        (docx-test-write bytes file)
        (let* ((start (float-time))
               (buffer (docx-open file))
               (elapsed (- (float-time) start)))
          (with-current-buffer buffer
            (princ (format "docx-bench: %d paragraphs, %.3fs (SC-011 target 2s)\n"
                           paragraphs elapsed))
            (should (< elapsed 10.0))
            (kill-buffer buffer)))))))

(provide 'docx-bench)
;;; docx-bench.el ends here
