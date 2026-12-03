;;; elsa-extension-ansi-color.el --- Elsa support for bool-vector literals -*- lexical-binding: t; -*-

;; Emacs 30's `ansi-color.el' contains #& bool-vector literals.  Elsa
;; 20250717 reads them correctly but its form reader does not recognize the
;; resulting bool-vector object.  Preserve the literal's actual type.

(require 'elsa)

(defclass elsa-form-bool-vector (elsa-form-atom)
  ((value :type bool-vector :initarg :value)))

(cl-defmethod elsa-form-print ((this elsa-form-bool-vector))
  (format "%S" (oref this value)))

(cl-defmethod elsa-form-to-lisp ((this elsa-form-bool-vector))
  (oref this value))

(defun elsa-extension-ansi-color--read-form (original form state)
  "Read bool-vector FORM as a typed literal, otherwise call ORIGINAL."
  (if (bool-vector-p form)
      (progn
        (elsa--skip-whitespace-forward)
        (elsa--set-line-and-column
         (elsa-form-bool-vector
          :type (elsa-const-type :type (elsa-make-type bool-vector) :value form)
          :start (point)
          :value form
          :end (elsa--forward-sexp))))
    (funcall original form state)))

(advice-add 'elsa--read-form :around #'elsa-extension-ansi-color--read-form)

(provide 'elsa-extension-ansi-color)
;;; elsa-extension-ansi-color.el ends here
