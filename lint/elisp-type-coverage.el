;;; elisp-type-coverage.el --- Report Elsa type-annotation coverage -*- lexical-binding: t; -*-

;; Type coverage for Emacs Lisp, as the swe elisp plugin pack defines it
;; (AI/plugins/swe-project-plugin-pack-elisp/tools.json, row type_coverage):
;;
;;   typed / total, over every top-level definition the pack requires a
;;   type for: defun, cl-defun, defsubst, defmacro, cl-defmacro, defvar
;;   (with a value), defvar-local, defcustom, defconst.
;;
;; A definition counts as typed when either
;;   - an Elsa annotation comment for its name sits directly above it:
;;       ;; (NAME :: TYPE)
;;     (https://github.com/emacs-elsa/Elsa/blob/master/docs/type-annotations.org), or
;;   - it is a function carrying Emacs 30's (declare (ftype TYPE)).
;;
;; An annotation is only half the gate: Elsa must also report zero
;; errors on the same files, which proves the annotations are true.
;;
;; Usage:
;;   emacs -Q --batch -l elisp-type-coverage.el \
;;     -f elisp-type-coverage-batch [--min PCT] [--missing] FILE...
;;
;; Prints one line per file, the untyped definitions with --missing, and a
;; final "TYPE_COVERAGE pct=P typed=N total=M" line.  Exits 1 when the
;; total is below --min (default 0), 2 on a usage error.

(require 'cl-lib)

(defconst elisp-type-coverage--function-heads
  '(defun cl-defun defsubst defmacro cl-defmacro)
  "Definition forms that define a function or macro.")

(defconst elisp-type-coverage--variable-heads
  '(defvar defvar-local defcustom defconst)
  "Definition forms that define a variable.")

(defun elisp-type-coverage--counted-p (form)
  "Return non-nil when FORM is a definition that needs a type."
  (let ((head (car-safe form)))
    (and (symbolp (nth 1 form))
         (or (memq head elisp-type-coverage--function-heads)
             (memq head '(defvar-local defcustom defconst))
             ;; A bare (defvar NAME) only declares a special variable.
             (and (eq head 'defvar) (> (length form) 2))))))

(defun elisp-type-coverage--ftype-p (form)
  "Return non-nil when function FORM carries (declare (ftype ...))."
  (and (memq (car form) elisp-type-coverage--function-heads)
       (cl-some (lambda (sub)
                  (and (eq (car-safe sub) 'declare)
                       (assq 'ftype (cdr sub))))
                (nthcdr 3 form))))

(defun elisp-type-coverage--annotated-p (name start)
  "Return non-nil when an Elsa annotation for NAME sits right above START."
  (save-excursion
    (goto-char start)
    (forward-line -1)
    (let ((re (format "^[ \t]*;+[ \t]*(%s[ \t\n]+::[ \t\n]"
                      (regexp-quote (symbol-name name))))
          found)
      ;; Walk up the contiguous comment block directly above the form.
      (while (and (not found)
                  (looking-at "^[ \t]*;")
                  (progn (when (looking-at re) (setq found t)) t)
                  (zerop (forward-line -1))))
      (or found (looking-at re)))))

(defun elisp-type-coverage-file (file)
  "Return (TYPED TOTAL MISSING) for FILE; MISSING lists (NAME . LINE)."
  (let ((typed 0) (total 0) missing)
    (with-temp-buffer
      (insert-file-contents file)
      (with-syntax-table emacs-lisp-mode-syntax-table
        (goto-char (point-min))
        (condition-case nil
            (while t
              (let* ((form (read (current-buffer)))
                     (end (point))
                     (start (progn (backward-sexp) (point))))
                (goto-char end)
                (when (elisp-type-coverage--counted-p form)
                  (cl-incf total)
                  (if (or (elisp-type-coverage--ftype-p form)
                          (elisp-type-coverage--annotated-p (nth 1 form) start))
                      (cl-incf typed)
                    (push (cons (nth 1 form) (line-number-at-pos start))
                          missing)))))
          (end-of-file nil))))
    (list typed total (nreverse missing))))

(defun elisp-type-coverage--pct (typed total)
  "Return TYPED / TOTAL as a percentage; an empty set is 100."
  (if (zerop total) 100.0 (/ (* 100.0 typed) total)))

(defun elisp-type-coverage-batch ()
  "Entry point for `emacs --batch'; see the file commentary."
  (let ((min 0.0) show-missing files (typed 0) (total 0))
    (while command-line-args-left
      (let ((arg (pop command-line-args-left)))
        (pcase arg
          ("--min" (setq min (string-to-number
                              (or (pop command-line-args-left) ""))))
          ("--missing" (setq show-missing t))
          (_ (push arg files)))))
    (unless files
      (message "usage: -f elisp-type-coverage-batch [--min PCT] [--missing] FILE...")
      (kill-emacs 2))
    (dolist (file (nreverse files))
      (pcase-let ((`(,ty ,to ,miss) (elisp-type-coverage-file file)))
        (cl-incf typed ty)
        (cl-incf total to)
        (princ (format "%s : Percent %.1f%% [Typed: %d Total: %d]\n"
                       file (elisp-type-coverage--pct ty to) ty to))
        (when show-missing
          (dolist (m miss)
            (princ (format "  untyped %s:%d %s\n" file (cdr m) (car m)))))))
    (let ((pct (elisp-type-coverage--pct typed total)))
      (princ (format "TYPE_COVERAGE pct=%.1f typed=%d total=%d\n" pct typed total))
      (kill-emacs (if (< pct min) 1 0)))))

(provide 'elisp-type-coverage)
;;; elisp-type-coverage.el ends here
