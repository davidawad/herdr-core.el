;;; elisp-contract-coverage.el --- Report cl-lib runtime contract coverage -*- lexical-binding: t; -*-

;; Contract coverage for Emacs Lisp, as the swe elisp plugin pack defines
;; it (AI/plugins/swe-project-plugin-pack-elisp/tools.json, row
;; contract_coverage).  The runtime half of typing: Elsa proves types
;; statically, cl-lib's `cl-check-type' enforces them when the code runs.
;;
;;   covered / total, over every top-level defun, cl-defun and defsubst.
;;
;; A function is covered when every parameter it binds (required,
;; &optional, &rest, and cl-defun &key names) is the first argument of a
;; (cl-check-type PARAM TYPE) form somewhere in its body.  A function with
;; no parameters is covered.  Separately, every file that uses any cl-
;; form must (require 'cl-lib) at top level; a file that does not is
;; reported as MISSING-REQUIRE and fails the gate whatever its percentage.
;;
;; Usage:
;;   emacs -Q --batch -l elisp-contract-coverage.el \
;;     -f elisp-contract-coverage-batch [--min PCT] [--missing] FILE...
;;
;; Prints one line per file, unchecked parameters with --missing, and a
;; final "CONTRACT_COVERAGE pct=P covered=N total=M missing_require=K"
;; line.  Exits 1 below --min or when K > 0, 2 on a usage error.

(require 'cl-lib)

(defconst elisp-contract-coverage--heads '(defun cl-defun defsubst)
  "Definition forms whose parameters must be checked.")

(defun elisp-contract-coverage--param-name (spec)
  "Return the variable SPEC binds in a lambda list, or nil."
  (cond
   ((and (symbolp spec) (not (memq spec '(&optional &rest &key &body
                                          &aux &allow-other-keys))))
    spec)
   ;; cl-defun forms: (VAR DEFAULT SVAR) or ((KEYWORD VAR) DEFAULT).
   ((consp spec)
    (let ((head (car spec)))
      (if (consp head) (cadr head) head)))))

(defun elisp-contract-coverage--params (arglist)
  "Return every variable ARGLIST binds, skipping &aux bindings."
  (let (out aux)
    (dolist (spec (if (listp arglist) arglist nil))
      (cond
       ((eq spec '&aux) (setq aux t))
       (aux nil)
       (t (let ((name (elisp-contract-coverage--param-name spec)))
            (when (and name (not (string-prefix-p "_" (symbol-name name))))
              (push name out))))))
    (nreverse out)))

(defun elisp-contract-coverage--checked (body)
  "Return the symbols checked by `cl-check-type' anywhere in BODY."
  (let (out)
    (cl-labels ((walk (form)
                  (when (consp form)
                    (when (and (eq (car form) 'cl-check-type)
                               (symbolp (cadr form)))
                      (push (cadr form) out))
                    (while (consp form)
                      (walk (car form))
                      (setq form (cdr form))))))
      (walk body))
    out))

(defun elisp-contract-coverage--uses-cl-p (form)
  "Return non-nil when FORM calls any cl- prefixed operator."
  (let (found)
    (cl-labels ((walk (f)
                  (when (and (consp f) (not found))
                    (when (and (symbolp (car f))
                               (string-prefix-p "cl-" (symbol-name (car f))))
                      (setq found t))
                    (while (and (consp f) (not found))
                      (walk (car f))
                      (setq f (cdr f))))))
      (walk form))
    found))

(defun elisp-contract-coverage-file (file)
  "Return (COVERED TOTAL MISSING REQUIRE-OK) for FILE.
MISSING lists (FUNCTION LINE PARAMS...)."
  (let ((covered 0) (total 0) missing uses-cl requires-cl)
    (with-temp-buffer
      (insert-file-contents file)
      (with-syntax-table emacs-lisp-mode-syntax-table
        (goto-char (point-min))
        (condition-case nil
            (while t
              (let* ((form (read (current-buffer)))
                     (line (save-excursion (backward-sexp) (line-number-at-pos))))
                (when (equal form '(require 'cl-lib)) (setq requires-cl t))
                (when (elisp-contract-coverage--uses-cl-p form) (setq uses-cl t))
                (when (and (memq (car-safe form) elisp-contract-coverage--heads)
                           (symbolp (nth 1 form)))
                  (cl-incf total)
                  (let* ((params (elisp-contract-coverage--params (nth 2 form)))
                         (checked (elisp-contract-coverage--checked (nthcdr 3 form)))
                         (unchecked (cl-set-difference params checked)))
                    (if unchecked
                        (push (append (list (nth 1 form) line) unchecked) missing)
                      (cl-incf covered))))))
          (end-of-file nil))))
    (list covered total (nreverse missing) (or requires-cl (not uses-cl)))))

(defun elisp-contract-coverage--pct (covered total)
  "Return COVERED / TOTAL as a percentage; an empty set is 100."
  (if (zerop total) 100.0 (/ (* 100.0 covered) total)))

(defun elisp-contract-coverage-batch ()
  "Entry point for `emacs --batch'; see the file commentary."
  (let ((min 0.0) show-missing files (covered 0) (total 0) (no-require 0))
    (while command-line-args-left
      (let ((arg (pop command-line-args-left)))
        (pcase arg
          ("--min" (setq min (string-to-number
                              (or (pop command-line-args-left) ""))))
          ("--missing" (setq show-missing t))
          (_ (push arg files)))))
    (unless files
      (message "usage: -f elisp-contract-coverage-batch [--min PCT] [--missing] FILE...")
      (kill-emacs 2))
    (dolist (file (nreverse files))
      (pcase-let ((`(,c ,tt ,miss ,req-ok) (elisp-contract-coverage-file file)))
        (cl-incf covered c)
        (cl-incf total tt)
        (unless req-ok (cl-incf no-require))
        (princ (format "%s : Percent %.1f%% [Covered: %d Total: %d]%s\n"
                       file (elisp-contract-coverage--pct c tt) c tt
                       (if req-ok "" " MISSING-REQUIRE cl-lib")))
        (when show-missing
          (dolist (m miss)
            (princ (format "  unchecked %s:%d %s %S\n"
                           file (nth 1 m) (nth 0 m) (nthcdr 2 m)))))))
    (let ((pct (elisp-contract-coverage--pct covered total)))
      (princ (format "CONTRACT_COVERAGE pct=%.1f covered=%d total=%d missing_require=%d\n"
                     pct covered total no-require))
      (kill-emacs (if (or (< pct min) (> no-require 0)) 1 0)))))

(provide 'elisp-contract-coverage)
;;; elisp-contract-coverage.el ends here
