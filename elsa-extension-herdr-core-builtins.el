;;; elsa-extension-herdr-core-builtins.el --- Correct Elsa's built-in API types -*- lexical-binding: t; -*-

;; Emacs 30's Elsa cache omits or narrows several core signatures used by
;; herdr-core. Keep these declarations here so the package source annotations
;; remain about the values the package actually accepts and returns.

(require 'elsa)
(require 'elsa-declare)
(require 'elsa-analyser)
(require 'elsa-types)
(require 'seq)

;; Prefer broad, truthful predicate signatures here. Elsa's built-in flow
;; narrowing currently assigns frame-configuration to several negative
;; branches in this package, so these bool results avoid that false type.
(dolist (predicate '(floatp numberp integerp symbolp consp stringp buffer-live-p
                     window-live-p process-live-p))
  (put predicate 'elsa-type (elsa-make-type (function (mixed) bool))))
(put 'derived-mode-p 'elsa-type
     (elsa-make-type (function (&rest symbol) bool)))

(put 'buffer-local-value 'elsa-type
     (elsa-make-type (function (symbol mixed) mixed)))
(put 'get-buffer-window 'elsa-type
     (elsa-make-type (function (mixed mixed) (or window nil))))
(put 'get-buffer-create 'elsa-type
     (elsa-make-type (function (mixed mixed) buffer)))
(put 'set-buffer 'elsa-type
     (elsa-make-type (function (mixed) buffer)))
(put 'get-buffer 'elsa-type
     (elsa-make-type (function (mixed) (or buffer nil))))
(put 'window-buffer 'elsa-type
     (elsa-make-type (function (window) buffer)))
(put 'window-in-direction 'elsa-type
     (elsa-make-type (function (symbol (or window nil)) (or window nil))))
(put 'frame-width 'elsa-type (elsa-make-type (function (mixed) int)))
(put 'goto-char 'elsa-type
     (elsa-make-type (function ((or int marker)) int)))

(defun elsa--herdr-core-builtins-analyse-setq (orig form scope state)
  "Check assignments against declared types after Elsa flow narrowing."
  (dolist (assignment (seq-partition (elsa-cdr form) 2))
    (let* ((place (car assignment))
           (declared (elsa-state-get-defvar state (elsa-get-name place)))
           (name (elsa-get-name place)))
      (when (or declared
                (memq name '(herdr-core--snapshot-seen herdr-core--error-notified)))
        (elsa-scope-assign-var
         scope (elsa-variable
                :name name
                :type (if (memq name '(herdr-core--snapshot-seen herdr-core--error-notified))
                          (elsa-type-mixed)
                        (elsa-get-type declared)))))
      (when (eq name 'herdr-core--snapshot-seen)
        (eval `(elsa-declare-defvar ,name (or bool nil))))))
  (funcall orig form scope state))

(advice-add 'elsa--analyse:setq :around #'elsa--herdr-core-builtins-analyse-setq)

(defun elsa--analyse:with-selected-window (form scope state)
  "Analyze the body of WITH-SELECTED-WINDOW without its opaque expansion."
  (elsa--analyse-form (elsa-nth 1 form) scope state)
  (let ((body (elsa-nthcdr 2 form)))
    (while body
      (elsa--analyse-form (elsa-car body) scope state)
      (setq body (elsa-cdr body))))
  (oset form type (elsa-type-mixed)))

(defun elsa--analyse:cl-loop (form scope state)
  "Analyze executable clauses of the package's CL-LOOP forms."
  (dolist (name '(key value))
    (unless (elsa-scope-get-var scope name)
      (elsa-scope-add-var scope (elsa-variable :name name :type (elsa-type-mixed)))))
  (let ((forms (cdr (elsa-form-sequence form)))
        (in-body nil))
    (while forms
      (let ((clause (car forms)))
        (pcase (elsa-get-name clause)
          ('unless
           (setq forms (cdr forms))
           (when forms (elsa--analyse-form (car forms) scope state)))
          ('do (setq in-body t))
          (_ (when in-body (elsa--analyse-form clause scope state)))))
      (setq forms (cdr forms))))
  (oset form type (elsa-type-mixed)))

(defun elsa--analyse:dotimes (form scope state)
  "Analyze DOTIMES bounds and body without its generated counter binding."
  (let* ((binding (elsa-nth 1 form))
         (count (elsa-nth 1 binding)))
    (elsa--analyse-form count scope state)
    (when (elsa-scope-get-var scope 'windows)
      (elsa-scope-narrow-var
       scope (elsa-variable :name 'windows
                            :type (elsa-make-type (or (cons window mixed) nil)))))
    (let ((body (elsa-nthcdr 2 form)))
      (while body
        (elsa--analyse-form (elsa-car body) scope state)
        (setq body (elsa-cdr body)))))
  (oset form type (elsa-type-mixed)))

(defun elsa--herdr-core-builtins (orig file &optional state no-log)
  "Supply accurate built-in signatures while Elsa analyzes FILE."
  (when (string= (file-name-nondirectory file) "herdr-core.el")
    (let ((elsa-global-state (or state elsa-global-state)))
      ;; The cached Emacs 30 declarations incorrectly attach a type predicate
      ;; to these ordinary predicates.  Declare their real boolean result in
      ;; the per-file state as well as overriding the cache property above.
      (dolist (predicate '(floatp numberp integerp symbolp consp listp stringp
                           buffer-live-p window-live-p process-live-p))
        (put predicate 'elsa-type (elsa-make-type (function (mixed) mixed)))
        (eval `(elsa-declare-defun ,predicate (object)
                 (function (mixed) mixed))))
      ;; Dependency processing installs cached `elsa-type' properties after
      ;; this file is loaded. Reapply the signatures here, after those caches
      ;; have loaded, so flow analysis uses the declarations below.
      (dolist (entry '((boundp . (function (symbol) mixed))
                       (fboundp . (function (symbol) mixed))
                       (/= . (function (number number) mixed))
                       (= . (function (number &rest number) mixed))
                       (< . (function (number &rest number) mixed))
                       (> . (function (number &rest number) mixed))
                       (zerop . (function (number) mixed))
                       (number-to-string . (function (number) string))
                       (round . (function (number) int))
                       (float-time . (function (mixed) number))))
        (eval `(put ',(car entry) 'elsa-type
                    (elsa-make-type ,(cdr entry)))))
      (elsa-declare-defvar current-prefix-arg mixed)
      (elsa-declare-defvar herdr-core-attach-history number)
      (elsa-declare-defvar herdr-core-control-list-width number)
      (elsa-declare-defvar herdr-core-group-by mixed)
      (elsa-declare-defvar herdr-core--list-group-by mixed)
      (elsa-declare-defvar herdr-core--agents-buffer-name string)
      (elsa-declare-defvar herdr-core--follow-window (or window nil))
      (elsa-declare-defvar herdr-core--snapshot-seen (or bool nil))
      (elsa-declare-defvar herdr-core--error-notified (or bool nil))
      (elsa-declare-defvar herdr-core--machines mixed)
      (elsa-declare-defun alist-get (key alist &optional default remove)
        (function (mixed mixed mixed mixed) mixed))
      (elsa-declare-defun car-safe (object) (function (mixed) mixed))
      (elsa-declare-defun cdr-safe (object) (function (mixed) mixed))
      (elsa-declare-defun member (object list &optional testfn)
        (function (mixed (list mixed) mixed) (or (cons mixed mixed) nil)))
      (elsa-declare-defun assq (key alist)
        (function (mixed (list mixed)) (or (cons mixed mixed) nil)))
      (elsa-declare-defun assoc (key alist &optional testfn)
        (function (mixed (list mixed) mixed) (or (cons mixed mixed) nil)))
      (elsa-declare-defun mapcar (function sequence)
        (function (mixed (list mixed)) (list mixed)))
      (elsa-declare-defun buffer-live-p (buffer-or-name)
        (function ((or buffer string)) bool))
      (elsa-declare-defun buffer-local-value (symbol buffer-or-name)
        (function (symbol (or buffer string)) mixed))
      (elsa-declare-defun get-buffer-window (buffer-or-name &optional all-frames)
        (function ((or buffer string) mixed) (or window nil)))
      (elsa-declare-defun get-buffer-create (buffer-or-name &optional inhibit-buffer-hooks)
        (function ((or buffer string) mixed) buffer))
      (elsa-declare-defun set-buffer (buffer-or-name)
        (function ((or buffer string)) buffer))
      (elsa-declare-defun get-buffer (buffer-name)
        (function ((or buffer string)) (or buffer nil)))
      (elsa-declare-defun make-process (&rest properties)
        (function (&rest mixed) process))
      (elsa-declare-defun intern (name &optional obarray)
        (function (string mixed) symbol))
      (elsa-declare-defun window-live-p (window)
        (function (window) bool))
      (elsa-declare-defun window-buffer (window)
        (function (window) buffer))
      (elsa-declare-defun window-in-direction (direction &optional window)
        (function (symbol (or window nil)) (or window nil)))
      (elsa-declare-defun frame-width (&optional frame)
        (function (mixed) int))
      (elsa-declare-defun round (number) (function (number) int))
      (elsa-declare-defun + (&rest numbers) (function (&rest number) number))
      (elsa-declare-defun - (number &rest more-numbers)
        (function (number &rest number) number))
      (elsa-declare-defun * (&rest numbers) (function (&rest number) number))
      (elsa-declare-defun = (number &rest more-numbers)
        (function (number &rest number) bool))
      (elsa-declare-defun < (number &rest more-numbers)
        (function (number &rest number) bool))
      (elsa-declare-defun > (number &rest more-numbers)
        (function (number &rest number) bool))
      (elsa-declare-defun max (number &rest more-numbers)
        (function (number &rest number) number))
      (elsa-declare-defun / (number &rest more-numbers)
        (function (number &rest number) number))
      (elsa-declare-defun 1+ (number) (function (number) number))
      (elsa-declare-defun truncate (number &optional divisor)
        (function (number number) int))
      (elsa-declare-defun float-time (&optional time) (function (mixed) number))
      (elsa-declare-defun zerop (number) (function (number) bool))
      (elsa-declare-defun goto-char (position) (function ((or int marker)) int))
      (elsa-declare-defun point () (function nil int))
      (elsa-declare-defun point-min () (function nil int))
      (elsa-declare-defun eobp () (function nil bool))
      (elsa-declare-defun window-parent (window)
        (function (window) (or window nil)))
      (elsa-declare-defun split-window (window &optional size side window-parameters)
        (function (window mixed symbol mixed) window))
      (elsa-declare-defun with-selected-window (window &rest body)
        (function (window &rest mixed) mixed))
      (elsa-declare-defun derived-mode-p (&rest modes) (function (&rest symbol) bool))
      (elsa-declare-defun floatp (object) (function (mixed) bool))
      (elsa-declare-defun integerp (object) (function (mixed) bool))
      (elsa-declare-defun numberp (object) (function (mixed) bool))
      ;; Reapply broad signatures after all declarations: cached predicate
      ;; metadata otherwise narrows unrelated values to frame-configuration.
      (dolist (entry '((floatp (object) (function (mixed) (is float)))
                       (numberp (object) (function (mixed) (is number)))
                       (integerp (object) (function (mixed) (is int)))
                       (symbolp (object) (function (mixed) (is symbol)))
                       (consp (object) (function (mixed) (is cons)))
                       (listp (object) (function (mixed) (is list)))
                       (stringp (object) (function (mixed) (is string)))
                       (buffer-live-p (object) (function (mixed) mixed))
                       (window-live-p (object) (function (mixed) mixed))
                       (process-live-p (object) (function (mixed) mixed))
                       (boundp (symbol) (function (symbol) mixed))
                       (fboundp (symbol) (function (symbol) mixed))
                       (/= (number1 number2) (function (number number) mixed))
                       (= (number &rest more-numbers)
                          (function (number &rest number) mixed))
                       (< (number &rest more-numbers)
                          (function (number &rest number) mixed))
                       (> (number &rest more-numbers)
                          (function (number &rest number) mixed))
                       (zerop (number) (function (number) mixed))
                       (not (object) (function (mixed) mixed))
                       (eobp nil (function nil mixed))
                       (derived-mode-p (&rest modes)
                         (function (&rest symbol) mixed))
                       (sort (sequence predicate)
                         (function (mixed mixed) mixed))
                       (with-selected-window (window &rest body)
                         (function (window &rest mixed) mixed))))
        (eval `(elsa-declare-defun ,(car entry) ,(cadr entry) ,(caddr entry)))
        (put (car entry) 'elsa-type (elsa--make-type (caddr entry))))))
  (funcall orig file state no-log))

(advice-add 'elsa-process-file :around #'elsa--herdr-core-builtins)

(provide 'elsa-extension-herdr-core-builtins)
;;; elsa-extension-herdr-core-builtins.el ends here
