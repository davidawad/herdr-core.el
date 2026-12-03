;;; vui.el --- Elsa interface for the external VUI package -*- lexical-binding: t; -*-

;; The runtime and ERT suite use the real VUI package.  This API surface is
;; for Elsa only; keep its signatures in sync with the checked-out VUI source.

;; (vui-component :: (function (symbol &rest mixed) mixed))
(defun vui-component (type &rest props-and-children)
  (ignore type props-and-children))

;; (vui-defcomponent :: (function (symbol list &rest mixed) mixed))
(defmacro vui-defcomponent (name args &rest body)
  (declare (indent 2))
  (ignore body)
  `(defun ,name ,args nil))

;; (vui-fragment :: (function (&rest mixed) mixed))
(defun vui-fragment (&rest children)
  (ignore children))

;; (vui-newline :: (function ((or mixed nil)) mixed))
(defun vui-newline (&optional key)
  (ignore key))

;; (vui-text :: (function (mixed &rest mixed) mixed))
(defun vui-text (content &rest props)
  (ignore content props))

;; (vui-update :: (function (mixed mixed) mixed))
(defun vui-update (instance new-props)
  (ignore instance new-props))

;; (vui-mount :: (function (mixed (or string nil) (or bool nil)) mixed))
(defun vui-mount (component-vnode &optional buffer-name no-display)
  (ignore component-vnode buffer-name no-display))

(defvar vui-mode-map (make-sparse-keymap))
(define-derived-mode vui-mode fundamental-mode "VUI")

(provide 'vui)
;;; vui.el ends here
