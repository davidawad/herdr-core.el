;;; transient.el --- Elsa interface for the built-in Transient package -*- lexical-binding: t; -*-

;; Keep Elsa's dependency analysis focused on herdr-core.el while preserving
;; the Transient API shapes used here.  The real Emacs package is used by the
;; runtime and ERT suite.

;; (transient-define-prefix :: (function (symbol list &rest mixed) mixed))
(defmacro transient-define-prefix (name arglist &rest body)
  (declare (indent 2))
  (let ((doc (car body)))
    (setq body (cdr body))
    (when (vectorp (car body))
      (setq body (cdr body)))
    `(defun ,name ,arglist ,@(when (stringp doc) (list doc)) ,@body)))

;; (transient-parse-suffixes :: (function (symbol list) mixed))
(defun transient-parse-suffixes (prefix suffixes)
  (ignore prefix suffixes))

;; (transient-setup :: (function ((or mixed nil) (or mixed nil) (or mixed nil) &rest mixed) mixed))
(defun transient-setup (&optional name layout edit &rest params)
  (ignore name layout edit params))

(provide 'transient)
;;; transient.el ends here
