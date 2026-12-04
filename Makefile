EMACS ?= emacs
BATCH = $(EMACS) -Q --batch -L .
ELS = $(wildcard docx*.el)
CHECK_FILES = $(ELS) $(wildcard test/*.el)

.PHONY: all test compile lint checkdoc clean fixtures bench

all: compile test

test:
	$(BATCH) -l test/docx-test.el -f ert-run-tests-batch-and-exit

compile:
	$(BATCH) --eval '(setq byte-compile-error-on-warn t)' \
		-f batch-byte-compile $(ELS)

# checkdoc reports documentation problems; it is informational and never
# fails the build, because checkdoc has no reliable batch exit status.
checkdoc:
	$(BATCH) --eval '(progn (require (quote checkdoc)) (dolist (f (cdr command-line-args-left)) (checkdoc-file f)))' -- $(ELS)

# package-lint is the only dev-time dependency.  Skip cleanly when absent.
lint:
	$(BATCH) --eval '(if (require (quote package-lint) nil t) \
		(dolist (f (cdr command-line-args-left)) (package-lint-file f)) \
		(message "package-lint not installed; skipping"))' -- $(ELS)

bench:
	$(BATCH) -l test/docx-test-helper.el -l test/docx-bench.el -f docx-bench-run

fixtures:
	$(BATCH) -l test/docx-test-helper.el -l test/fixtures/generate.el \
		--eval '(docx-test-generate-fixtures "test/fixtures/generated")'

clean:
	rm -f *.elc test/*.elc
	rm -rf test/fixtures/generated
