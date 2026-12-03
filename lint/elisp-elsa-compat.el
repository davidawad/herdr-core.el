;;; elisp-elsa-compat.el --- Elsa fixes: file lexical-binding, worker cap -*- lexical-binding: t -*-

;; Part of swe-project-plugin-pack-elisp (dot-j74ah).
;;
;; Elsa 20250717 reads every analysed file (including dependencies such as
;; cl-generic.el) into a temp buffer and calls `emacs-lisp-mode', which leaves
;; `lexical-binding' nil even when the file's cookie says t (seen on Emacs
;; 30.1 and 31.1).  Macros that require lexical binding (`oclosure-lambda') then signal
;; (cl-assertion-failed (lexical-binding nil)) and Elsa reports a spurious
;; error.  This shim sets `lexical-binding' from the file's own cookie in
;; the main process and in every Elsa worker.
;;
;; It also caps Elsa's worker Emacs processes (default: one per CPU) at
;; ELSA_WORKERS (default 2).  Use it through the `elsa30' wrapper, or load
;; it after elsa, before `elsa-run':
;;   emacs -Q --batch ... -l elsa -l elisp-elsa-compat.el -f elsa-run -with-exit FILE...

;;; Code:

(require 'cl-lib)
(require 'elsa)

(defconst elisp-elsa-compat--advice-form
  '(lambda (&rest _)
     (setq-local lexical-binding
                 (save-excursion
                   (goto-char (point-min))
                   (and (re-search-forward
                         "-\\*-.*lexical-binding: *t" (line-end-position 2) t)
                        t))))
  "Advice body run before `elsa--setup-buffer' in each analysed buffer.")

(defun elisp-elsa-compat--install ()
  "Install the cookie advice in this process."
  (advice-add 'elsa--setup-buffer :before
              (eval elisp-elsa-compat--advice-form t)
              '((name . elisp-elsa-compat))))

(defun elisp-elsa-compat--wrap-worker (worker)
  "Return WORKER wrapped so the advice is installed inside the child."
  (let ((form elisp-elsa-compat--advice-form)
        (path load-path))
    `(lambda ()
       (setq load-path ',path)
       (require 'elsa)
       (advice-add 'elsa--setup-buffer :before (eval ',form t)
                   '((name . elisp-elsa-compat)))
       (funcall ,worker))))

(defvar elisp-elsa-compat-workers
  (let ((env (getenv "ELSA_WORKERS")))
    (if (and env (string-match-p "\\`[0-9]+\\'" env)) (string-to-number env) 2))
  "Elsa worker processes per run (Elsa defaults to one per CPU).
Each worker is a full Emacs; many concurrent Elsa runs at one per CPU
exhaust memory.  Override with the ELSA_WORKERS environment variable.")

(defun elisp-elsa-compat--fewer-workers (orig &rest args)
  "Call ORIG with ARGS while `num-processors' reports fewer CPUs."
  (cl-letf (((symbol-function 'num-processors)
             (lambda (&rest _) elisp-elsa-compat-workers)))
    (apply orig args)))

(elisp-elsa-compat--install)
(advice-add 'elsa-analyse-file-parallel :around
            #'elisp-elsa-compat--fewer-workers)
(advice-add 'elsa--worker-function-factory :filter-return
            #'elisp-elsa-compat--wrap-worker)

(provide 'elisp-elsa-compat)
;;; elisp-elsa-compat.el ends here
