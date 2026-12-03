;;; elsa-extension-herdr-core.el --- Elsa rules for herdr-core's contracts -*- lexical-binding: t; -*-

;; `herdr-core' defines its broad runtime contract type `mixed' as the
;; Common Lisp type `t'.  Elsa's reader treats `mixed' as its universal type,
;; but Emacs's `cl-check-type' macro expansion cannot see that file-local
;; deftype.  Analyze these checks as the no-op narrowing they are.

(require 'elsa)
(require 'elsa-analyser)
(require 'elsa-declare)
(require 'cl-lib)


(defun elsa--herdr-core-apply-types (orig file &optional state no-log)
  "Patch missing cached API types while analyzing herdr-core FILE."
  (when (string= (file-name-nondirectory file) "herdr-core.el")
    (let ((elsa-global-state (or state elsa-global-state)))
      ;; Correct builtin predicate declarations after dependency caches load.
      (elsa-declare-defun boundp (symbol) (function (symbol) (or t nil)))
      (elsa-declare-defun fboundp (symbol) (function (symbol) (or t nil)))
      (elsa-declare-defun symbolp (object) (function (mixed) (is symbol)))
      (elsa-declare-defun consp (object) (function (mixed) (is cons)))
      (elsa-declare-defun listp (object) (function (mixed) (is list)))
      (elsa-declare-defun stringp (object) (function (mixed) (is string)))
      (elsa-declare-defun numberp (object) (function (mixed) (is number)))
      (elsa-declare-defun integerp (object) (function (mixed) (is int)))
      (elsa-declare-defun bufferp (object) (function (mixed) (is buffer)))
      ;; Emacs's cache signatures omit sequence members, even though these
      ;; functions accept ordinary lists and strings in every source call.
      (elsa-declare-defun append (sequence &rest sequences)
        (function ((or (list mixed) string vector bool-vector nil)
                   &rest (or (list mixed) string vector bool-vector nil))
                 (or (list mixed) string vector bool-vector nil)))
      (elsa-declare-defun cl-plusp (number) (function (number) bool))
      (elsa-declare-defun cl-minusp (number) (function (number) bool))
      (elsa-declare-defun herdr-core--agents-view (summary table)
        (function ((or string nil) mixed) mixed))
      (dolist (variable '(server-name ghostel--process
                          herdr-core-status-blocked herdr-core-status-error
                          herdr-core-status-done herdr-core-status-working
                          herdr-core-status-idle herdr-core-status-unknown
                          herdr-core-group-header herdr-core-mode-line
                          herdr-core-header-current herdr-core-link
                          herdr-core-read-mode-map herdr-core-agents-narrow-map
                          herdr-core-agents-mode-map herdr-core-mode-map
                          herdr-core-follow-mode-map herdr-core-menu))
        (eval `(elsa-declare-defvar ,variable mixed)))
      (elsa-declare-defvar server-name (or string nil))
      (elsa-declare-defvar ghostel-keymap-exceptions (or (list mixed) nil))))
  (funcall orig file state no-log))

(advice-add 'elsa-process-file :around #'elsa--herdr-core-apply-types)

;; Make the source's runtime contract alias available before Elsa macroexpands
;; `cl-check-type' forms.
(cl-deftype mixed () 't)

(defun elsa--analyse:cl-check-type (form scope state)
  "Analyze herdr-core's `cl-check-type' FORM without narrowing its variable."
  (when-let ((variable (elsa-nth 1 form)))
    (elsa--analyse-form variable scope state))
  (oset form type (elsa-type-nil)))

(defun elsa--analyse:vui-defcomponent (form _scope _state)
  "Use the declared component signature for VUI component FORM."
  (oset form type (elsa-type-nil)))

(defun elsa--analyse:declare-function (form _scope _state)
  "Ignore declaration-only FORM after its types were checked at call sites."
  (oset form type (elsa-type-nil)))

(provide 'elsa-extension-herdr-core)
;;; elsa-extension-herdr-core.el ends here
