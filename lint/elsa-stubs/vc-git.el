;;; vc-git.el --- Elsa interface for the built-in Git backend -*- lexical-binding: t; -*-

;; herdr-core only uses this backend query to add branch context to sent
;; region text.  Runtime and ERT use Emacs's real vc-git implementation.

;; (vc-git--symbolic-ref :: (function (string) (or string nil)))
(defun vc-git--symbolic-ref (directory)
  (ignore directory))

(provide 'vc-git)
;;; vc-git.el ends here
