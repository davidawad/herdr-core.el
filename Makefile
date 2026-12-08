EMACS ?= emacs

# Extra -L flags for the tests.
EXTRA_LOAD_PATH ?=
LOAD_PATH = -L . $(EXTRA_LOAD_PATH)

.PHONY: test compile clean coverage branch-coverage types contracts check-all lint-deps

test:
	$(EMACS) -Q --batch $(LOAD_PATH) -L test -l test/test-herdr-core-features.el -f ert-run-tests-batch-and-exit

coverage: lint-deps
	$(EMACS) -Q --batch $(LOAD_PATH) -L test --eval '(progn (setq package-user-dir "$(abspath .deps/elpa)") (require '\''package) (package-initialize) (require '\''undercover) (setq undercover-force-coverage t) (undercover "herdr-core.el" (:report-format '\''text) (:report-file "coverage.txt") (:send-report nil)) (add-hook '\''kill-emacs-hook (lambda () (let ((undercover--report-file-path "coverage/lcov.info") (undercover--merge-report nil)) (undercover-report '\''lcov))) t))' -l test/test-herdr-core-features.el -f ert-run-tests-batch-and-exit
	@grep -Eq 'Percent 100% \[Relevant: [0-9]+ Covered: [0-9]+ Missed: 0\]' coverage.txt || { cat coverage.txt; exit 1; }

branch-coverage:
	$(EMACS) -Q --batch $(LOAD_PATH) -L test -l lint/elisp-branch-coverage.el --eval '(dolist (fn '\''(cancel-timer delete-process force-mode-line-update error signal user-error function make-mode-line-mouse-map maphash herdr-core--stop-poll)) (add-to-list '\''testcover-1value-functions fn))' -f elisp-branch-coverage-batch --min 100 --src herdr-core.el --test test/test-herdr-core-features.el

types: lint-deps
	lint/elsa30 -L . -L lint/elsa-stubs herdr-core.el
	$(EMACS) -Q --batch -l lint/elisp-type-coverage.el -f elisp-type-coverage-batch --min 100 herdr-core.el

contracts:
	$(EMACS) -Q --batch -l lint/elisp-contract-coverage.el -f elisp-contract-coverage-batch --min 100 herdr-core.el

check-all: coverage branch-coverage types contracts

lint-deps:
	$(EMACS) -Q --batch --eval '(progn (setq package-user-dir "$(abspath .deps/elpa)" package-quickstart nil) (require '\''package) (add-to-list '\''package-archives '\''("melpa" . "https://melpa.org/packages/")) (package-initialize) (unless (package-installed-p '\''undercover) (package-refresh-contents) (package-install '\''undercover)))'

compile:
	$(EMACS) -Q --batch $(LOAD_PATH) --eval '(setq byte-compile-error-on-warn t byte-compile-docstring-max-column 100)' -f batch-byte-compile herdr-core.el

clean:
	rm -f *.elc test/*.elc
