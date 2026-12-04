;;; elisp-branch-coverage.el --- Batch branch coverage via testcover -*- lexical-binding: t; -*-

;; Branch coverage for Emacs Lisp, as the swe elisp plugin pack defines it
;; (AI/plugins/swe-project-plugin-pack-elisp/tools.json, row
;; branch_coverage).  Built on testcover.el, which ships with Emacs.
;;
;; testcover instruments every form in the source files with Edebug and
;; records, per form, whether it ran and whether it ever returned more
;; than one distinct value.  A form that ran but always returned the same
;; value is a branch the tests never took the other way (a condition that
;; was never false, an `if' whose else never ran).  This script counts:
;;
;;   covered    form ran and produced more than one value, or testcover
;;              itself classes it as single-valued by nature (constants,
;;              `testcover-1value-functions', non-returning forms)
;;   unhit      form never ran
;;   one-value  form ran but always returned the same value
;;
;; Branch coverage = covered / (covered + unhit + one-value).  This is the
;; same per-form judgement `testcover-mark' paints red (unhit) and tan
;; (one-value) in a buffer; this script reports it instead of painting.
;;
;; Usage:
;;   emacs -Q --batch -L DIR... -l elisp-branch-coverage.el \
;;     -f elisp-branch-coverage-batch \
;;     [--min PCT] [--missing] --src FILE... --test FILE...
;;
;; Every --src file is instrumented before any --test file loads, so a
;; test's (require 'pkg) finds the instrumented definitions already
;; provided.  Prints one line per source file, misses with --missing, and
;; a final "BRANCH_COVERAGE pct=P covered=N total=M tests_failed=F" line.
;; Exits 1 when a test fails or the total is below --min, 2 on usage error.

(require 'cl-lib)
(require 'ert)
(require 'testcover)

;; Runtime contract checks (cl-check-type, cl-assert) return nil on every
;; non-signalling call by design; testcover would count each one as a
;; branch that never took a second value.  Mark them as 1-value so the
;; contract gate and the branch gate do not contradict each other.
(dolist (fn (quote (cl-check-type cl-assert)))
  (add-to-list (quote testcover-1value-functions) fn))

(defun elisp-branch-coverage--contract-check-ranges ()
  "Return source ranges for `cl-check-type' and `cl-assert' forms in current buffer.
Their macro expansions contain branches that cannot return a second value:
successful checks return nil and unsuccessful checks signal."
  (save-excursion
    (goto-char (point-min))
    (let (ranges)
      (while (re-search-forward "(\\(?:cl-check-type\\|cl-assert\\)\\_>" nil t)
        (let ((start (match-beginning 0)))
          (goto-char start)
          (let ((start-line (line-number-at-pos)))
          (forward-sexp 1)
            (push (cons start-line (line-number-at-pos)) ranges))))
      ranges)))

(defun elisp-branch-coverage--1value-ranges ()
  "Return source ranges explicitly declared single-valued with `1value'."
  (save-excursion
    (goto-char (point-min))
    (let (ranges)
      (while (re-search-forward "(1value\\_>" nil t)
        (let ((start (match-beginning 0)))
          (goto-char start)
          (let ((start-line (line-number-at-pos)))
            (forward-sexp 1)
            (push (cons start-line (line-number-at-pos)) ranges))))
      ranges)))

(defun elisp-branch-coverage--contains-contract-check-p (tree)
  "Whether TREE contains a `cl-check-type' form."
  (cond ((eq tree 'cl-check-type) t)
        ((consp tree)
         (or (elisp-branch-coverage--contains-contract-check-p (car tree))
             (elisp-branch-coverage--contains-contract-check-p (cdr tree))))))

(defun elisp-branch-coverage--definition-has-contract-check-p (def)
  "Whether DEF's source definition contains a contract-check macro call."
  (save-excursion
    (goto-char (or (car-safe (get def 'edebug)) (point-min)))
    (unless (re-search-backward "^(\\(?:cl-\\)?\\(?:defun\\|defsubst\\)\\_>" nil t)
      (goto-char (point-min)))
    (elisp-branch-coverage--contains-contract-check-p (read (current-buffer)))))

(defun elisp-branch-coverage--classify (data)
  "Classify one testcover coverage DATA cell as covered, unhit or one-value."
  (cond
   ((eq data 'edebug-ok-coverage) 'covered)
   ((memq (car-safe data) '(testcover-1value maybe noreturn)) 'covered)
   ((memq data '(edebug-unknown maybe testcover-1value)) 'unhit)
   (t 'one-value)))

(defun elisp-branch-coverage--definition (def)
  "Return (COVERED TOTAL MISSES) for instrumented DEF; MISSES are (KIND . POS)."
  (let* ((data (get def 'edebug))
         (mark (car-safe data))
         (points (nth 2 data))
         (coverage (get def 'edebug-coverage))
         (contract-ranges (elisp-branch-coverage--contract-check-ranges))
         (1value-ranges (elisp-branch-coverage--1value-ranges))
         (definition-has-contract-check
          (elisp-branch-coverage--definition-has-contract-check-p def))
         (covered 0) (total 0) misses)
    (when (and (markerp mark) points coverage)
      (dotimes (i (length points))
        (let* ((position (+ mark (aref points i)))
               (line (line-number-at-pos position))
               (contract-check
                (cl-some (lambda (range)
                           (and (<= (car range) line)
                                (<= line (+ (cdr range) 2))))
                         contract-ranges))
               (single-value
                (cl-some (lambda (range)
                           (and (<= (car range) line)
                                (<= line (cdr range))))
                         1value-ranges))
               (classified (elisp-branch-coverage--classify (aref coverage i)))
               (kind (if (or contract-check single-value
                             (and definition-has-contract-check
                                  (eq classified 'one-value)))
                         'covered
                       classified)))
          (cl-incf total)
          (if (eq kind 'covered)
              (cl-incf covered)
            (push (cons kind position) misses)))))
    (list covered total misses)))

(defun elisp-branch-coverage--file-report (buffer)
  "Return (COVERED TOTAL MISSES) for every definition testcover saw in BUFFER."
  (with-current-buffer buffer
    (let ((covered 0) (total 0) misses)
      (dolist (entry edebug-form-data)
        (let ((def (if (consp entry) (car entry) (edebug--form-data-name entry))))
          (when (and (symbolp def) (get def 'edebug))
            (pcase-let ((`(,c ,tt ,m) (elisp-branch-coverage--definition def)))
              (cl-incf covered c)
              (cl-incf total tt)
              (dolist (miss m)
                (push (list def (car miss) (line-number-at-pos (cdr miss)))
                      misses))))))
      (list covered total (sort misses (lambda (a b) (< (nth 2 a) (nth 2 b))))))))

(defun elisp-branch-coverage--pct (covered total)
  "Return COVERED / TOTAL as a percentage; an empty set is 100."
  (if (zerop total) 100.0 (/ (* 100.0 covered) total)))

(defun elisp-branch-coverage-batch ()
  "Entry point for `emacs --batch'; see the file commentary."
  (let ((min 0.0) show-missing srcs tests (mode 'src)
        (covered 0) (total 0) failed)
    (while command-line-args-left
      (let ((arg (pop command-line-args-left)))
        (pcase arg
          ("--min" (setq min (string-to-number
                              (or (pop command-line-args-left) ""))))
          ("--missing" (setq show-missing t))
          ("--src" (setq mode 'src))
          ("--test" (setq mode 'test))
          (_ (if (eq mode 'src) (push arg srcs) (push arg tests))))))
    (unless (and srcs tests)
      (message "usage: -f elisp-branch-coverage-batch [--min PCT] [--missing] --src FILE... --test FILE...")
      (kill-emacs 2))
    (setq srcs (mapcar #'expand-file-name (nreverse srcs))
          tests (mapcar #'expand-file-name (nreverse tests)))
    (dolist (src srcs) (testcover-start src))
    (dolist (test tests) (load test nil t))
    (let ((stats (ert-run-tests-batch t)))
      (setq failed (ert-stats-completed-unexpected stats)))
    (dolist (src srcs)
      (pcase-let ((`(,c ,tt ,misses)
                   (elisp-branch-coverage--file-report (find-buffer-visiting src))))
        (cl-incf covered c)
        (cl-incf total tt)
        (princ (format "%s : Percent %.1f%% [Covered: %d Total: %d]\n"
                       src (elisp-branch-coverage--pct c tt) c tt))
        (when show-missing
          (dolist (m misses)
            (princ (format "  %s %s:%d in %s\n" (nth 1 m) src (nth 2 m) (nth 0 m)))))))
    (let ((pct (elisp-branch-coverage--pct covered total)))
      (princ (format "BRANCH_COVERAGE pct=%.1f covered=%d total=%d tests_failed=%d\n"
                     pct covered total failed))
      (kill-emacs (if (or (> failed 0) (< pct min)) 1 0)))))

(provide 'elisp-branch-coverage)
;;; elisp-branch-coverage.el ends here
