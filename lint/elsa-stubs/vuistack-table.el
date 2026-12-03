;;; vuistack-table.el --- Elsa interface for the external table package -*- lexical-binding: t; -*-

;; The runtime and ERT suite use the real vuistack-table package.  These
;; declarations describe the API used by herdr-core without analyzing its
;; multi-file renderer and model implementation.

;; (vuistack-table-state :: (function ((or mixed nil)) mixed))
(defun vuistack-table-state (&optional id)
  (ignore id))

;; (vuistack-table--put :: (function (mixed mixed mixed) mixed))
(defun vuistack-table--put (id key value)
  (ignore id key value))

;; (vuistack-table--sort-list :: (function (mixed) mixed))
(defun vuistack-table--sort-list (sort)
  (ignore sort))

;; (vuistack-table-activate :: (function () mixed))
(defun vuistack-table-activate ())

;; (vuistack-table-filter :: (function (string) mixed))
(defun vuistack-table-filter (text)
  (ignore text))

;; (vuistack-table-reset-state :: (function () mixed))
(defun vuistack-table-reset-state ())

(defvar-local vuistack-table--table-states nil)
(defvar vuistack-table-max-auto-width 40)
(defvar vuistack-table-mode-map (make-sparse-keymap))

(provide 'vuistack-table)
;;; vuistack-table.el ends here
