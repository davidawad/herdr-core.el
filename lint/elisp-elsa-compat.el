;;; elisp-elsa-compat.el --- Elsa fixes: lexical-binding, when-let*, gensyms, workers -*- lexical-binding: t -*-

;; Part of swe-project-plugin-pack-elisp (dot-j74ah, dot-dkb1c; the gensym through
;; and/or fixes below were ported from financial-chart-el, dot-aso2l, dot-75yga).
;;
;; Elsa 20250717 reads every analysed file (including dependencies such as
;; cl-generic.el) into a temp buffer and calls `emacs-lisp-mode', which leaves
;; `lexical-binding' nil even when the file's cookie says t (seen on Emacs
;; 30.1 and 31.1).  Macros that require lexical binding (`oclosure-lambda') then signal
;; (cl-assertion-failed (lexical-binding nil)) and Elsa reports a spurious
;; error.  This shim sets `lexical-binding' from the file's own cookie.
;;
;; Elsa analyses `when-let*' as `let*', so a (VALUEFORM) binding, which
;; binds no variable, crashed it (cl-no-applicable-method
;; elsa-scope-add-var ... nil).  In a worker, Elsa's debugger then printed
;; every backtrace frame in full, Elsa's whole EIEIO state included, until
;; the worker ran out of memory: the "peculiar error" of dot-dkb1c.  This
;; shim analyses such a binding as a form and bounds the backtrace.
;;
;; A function annotation Elsa cannot read (`&optional' in a function type)
;; aborted the whole file; it is now an Elsa error on that definition.
;; A call matching none of a function's overloads on its second or later
;; argument crashed Elsa (it lost track of overload indices); fixed too.
;;
;; Elsa prints each macro expansion with %S and reads it back, so the
;; uninterned symbols a macro makes (`cl-loop's several `--cl-var--')
;; came back as one interned symbol: one loop's list variable shadowed
;; another's counter or limit, and Elsa reported assignments to them
;; ("Variable --cl-var-- expects ...") that the code never makes.  Each
;; uninterned symbol of an expansion is now interned under a name of its
;; own (NAME-elsa-gensym-N) before printing.
;;
;; A function called through a variable inside a macro (`(funcall f x)'
;; in a `cl-loop' clause) has the position marker `(elsa--form POS f)' as
;; its head, and Elsa checked the call's arguments against `elsa--form''s
;; own arity ("Function `elsa--form' expects at least 2 arguments").
;; The head is now the marked form.
;;
;; `declare-function' has no edebug spec, so Elsa analysed it as a call
;; and reported its function name and arglist as free variables.  It is
;; now a declaration returning nil.
;;
;; `setq' checked the new value against the variable's latest type: the
;; type of its last assignment or narrowing, not of its binding.  Pushing
;; twice onto a list bound to nil, or stepping a list variable after
;; `(consp x)' narrowed it, was reported ("Variable verts expects `(cons
;; ...)'").  The value is now checked against the binding's type (a
;; constant widened to its type, nil to mixed, as Elsa does, a number
;; to number, t to bool, (list A B) to a list, and a sum of every kind
;; of value, as a `cl-check-type' of (or null number ... function)
;; declares, to mixed), and a
;; macro's own gensym variables, which no one can annotate, are not
;; checked.  A value Elsa's own check accepts (against the variable's
;; latest type) is still accepted: herdr-core's (push (split-window (car
;; windows) ...) windows), with WINDOWS annotated (list mixed), was
;; Elsa-clean before and is again (dot-37dcq).
;;
;; Elsa analyses a pcase `(let PAT EXP)' pattern (debug.el has one) as a
;; `let' whose bindings name no variable, and `elsa-scope-add-var' had no
;; method for nil: the worker died with cl-no-applicable-method
;; (herdr-core's tests, dot-37dcq).  Such a binding now adds nothing.
;; Likewise a `cl-typecase' clause (null), in ert.el, analysed as a call
;; of `null' without argument, crashed it; it is now a bool.
;;
;; A repository's Elsa extension may declare types for its own files
;; with (elsa-in-file "FILE.el").  Elsa clears a file's declarations
;; before analysing it, matching the name as given: dependencies come
;; with absolute names and kept them, but the file named on the command
;; line lost them.  It is now analysed under its absolute name too.  And
;; each worker starts a fresh global state, dropping what the extensions
;; declared when the worker loaded them; it now inherits those
;; declarations (thoth.el, dot-37dcq).
;;
;; With several overloads possible for an argument, Elsa kept only the
;; narrowest, even when the argument's type (mixed, or a sum) did not
;; show that the narrowest applies (Elsa's own comment says it should
;; only for a concrete type): with x mixed, (1+ x) was typed int though
;; x may be a float.  Overloads are now narrowed only for an argument of
;; a single concrete type.
;;
;; Elsa counted a `cl-defun''s &key and &aux names as positional
;; arguments, so (f x :vol v :days d) of (f x &key vol days) was "at
;; most 3 arguments" and (f x) "at least 3".  Arity now stops at &key
;; (any number of arguments after it) and &aux.
;;
;; In (funcall f x), a variable F was arity-checked as the function F:
;; a local `point' or `mark' holding a lambda was "at most 0 arguments",
;; and (funcall (nth 2 fns) a b) was checked as a call of `nth'.  A
;; computed head is now not checked by name.
;;
;; The type of (list A B) is a tuple, which Elsa's `sequence' and
;; (cons CAR CDR) types did not accept ("Argument 1 accepts type
;; `sequence' but received `(mixed mixed)'"); they now do, a cons when
;; its car accepts the first element and its cdr the rest.  `sequence'
;; accepts a (cons A B) type and nil (the empty list) too, and (list T)
;; a (cons A B) whose A is a T and B a (list T).
;;
;; `and' and `or' dropped every assignment made inside them: after
;; (and (consp l) (progn (setq a (car l)) t)), A had its bound type
;; again.  `cl-loop for (a b) on l' expands to just that, so A was nil
;; in the loop body ("Argument 1 accepts type `number' but received
;; `nil'").  Such an assignment now merges into the scope as maybe
;; assigned, as one in a branch of `if' does.
;;
;; Elsa 20250717 makes its bool type a singleton and stores each
;; predicate's `(is TYPE)' refinement on it, so the last predicate loaded
;; (`frame-configuration-p') decided what every predicate narrows to:
;; after (consp l), L was a frame-configuration ("Argument 1 accepts type
;; `(or (cons mixed mixed) nil)' but received `frame-configuration'").
;; That shared refinement is now cleared after each `require' (from
;; financial-chart-el's Elsa extension, dot-aso2l).
;;
;; Fixes above apply in the main process and in every Elsa worker (each
;; worker loads this file).
;;
;; It also caps Elsa's worker Emacs processes (default: one per CPU) at
;; ELSA_WORKERS (default 2).
;;
;; A worker that fails is reported instead of dying silently.  async.el
;; re-signals a worker's error in the parent after turning its propertized
;; message into a list, so Emacs printed only "error in process sentinel:
;; peculiar error"; a worker killed by a signal went unnoticed and the
;; run waited forever.  Now the parent prints
;;   ELSA_WORKER_DIED dep=FEATURE file=DEP cause=CAUSE
;; (DEP being the dependency that worker was analysing) and exits with
;; status 3.  A worker with no answer after ELSA_DEP_TIMEOUT seconds
;; (default 300) counts as stalled and is reported the same way.  The
;; per-file runner `elsa-files' uses the line to set DEP aside and measure
;; the owned file without it.
;;
;; Use it through the `elsa30' wrapper (or `elsa-files'), or load it after
;; elsa, before `elsa-run':
;;   emacs -Q --batch ... -l elsa -l elisp-elsa-compat.el -f elsa-run -with-exit FILE...

;;; Code:

(require 'cl-lib)
(require 'elsa)

(defconst elisp-elsa-compat--file (or load-file-name buffer-file-name)
  "This file, loaded again inside every Elsa worker.")

(defun elisp-elsa-compat--lexical-cookie (&rest _)
  "Set `lexical-binding' from the analysed buffer's own cookie."
  (setq-local lexical-binding
              (save-excursion
                (goto-char (point-min))
                (and (re-search-forward
                      "-\\*-.*lexical-binding: *t" (line-end-position 2) t)
                     t))))

(defun elisp-elsa-compat--analyse-when-let* (form scope state)
  "Analyse the `when-let*' FORM in SCOPE and STATE.
A (VALUEFORM) binding is analysed as a form and binds nothing; the
other bindings bind as in `let*'."
  (let* ((bindings-maybe (elsa-cadr form))
         (bindings (when (elsa-form-sequence-p bindings-maybe)
                     (elsa-form-sequence bindings-maybe)))
         (body (cddr (oref form sequence)))
         (new-vars nil))
    (dolist (binding bindings)
      (if (and (elsa-form-list-p binding)
               (= (length (elsa-form-sequence binding)) 1))
          (elsa--analyse-form (car (elsa-form-sequence binding)) scope state)
        (when-let* ((variable (elsa--analyse-variable-from-binding binding scope state)))
          (push variable new-vars)
          (elsa-scope-add-var scope variable))))
    (if (not body)
        (oset form type (elsa-type-nil))
      (elsa--analyse-body body scope state)
      (oset form type (oref (-last-item body) type)))
    (dolist (v new-vars) (elsa-scope-remove-var scope v))))

(defun elisp-elsa-compat--check-annotation (orig name args body form scope state)
  "Call ORIG with NAME ARGS BODY FORM SCOPE STATE after checking FORM's annotation.
An annotation Elsa cannot read (such as `&optional' in a function type)
made Elsa abort the whole file.  It is reported as an error on FORM
instead, and FORM is analysed as if it had none."
  (condition-case err
      (elsa--make-function-type-from-annotation (oref form annotation))
    (error
     (let ((text (error-message-string err)))
       (when (string-prefix-p "Unknown Elsa type" text)
         (elsa-state-add-message state
           (elsa-make-error form "Invalid Elsa type annotation for `%s': %s" name text))
         (oset form annotation nil)))))
  (funcall orig name args body form scope state))

(defun elisp-elsa-compat--overload-pairs (result)
  "Return RESULT of `elsa--check-argument-for-index' with (OVERLOAD . INDEX) pairs.
Elsa drops the `mapcar' that turns its (OVERLOAD INDEX ARG-INDEX)
entries back into pairs, so from the second argument on an overload's
index was a list and a call matching no overload crashed sorting them
\(wrong-type-argument number-or-marker-p (1 0))."
  (plist-put result :overloads
             (mapcar (lambda (o) (if (consp (cdr o)) (cons (car o) (cadr o)) o))
                     (plist-get result :overloads))))

;;;; Macro expansions, funcall heads, declare-function

(defvar elisp-elsa-compat--expanding nil
  "Non-nil while Elsa macroexpands a form (`elsa--macroexpand-form').")

(defun elisp-elsa-compat--intern-gensyms (tree)
  "TREE with each uninterned symbol interned under a name of its own.
Every occurrence of one uninterned symbol becomes the same interned
symbol NAME-elsa-gensym-N, so printed and read back, distinct gensyms
stay distinct."
  (let ((names (make-hash-table :test #'eq))
        (n 0))
    (cl-labels
        ((sym (s)
           (or (gethash s names)
               (puthash s (intern (format "%s-elsa-gensym-%d" (symbol-name s)
                                          (cl-incf n)))
                        names)))
         (walk (x)
           (cond
            ((and (symbolp x) x (not (eq (intern-soft (symbol-name x)) x))) (sym x))
            ((consp x)
             (let ((head (list nil)))
               (let ((tail head))
                 (while (consp x)
                   (setcdr tail (list (walk (car x))))
                   (setq tail (cdr tail) x (cdr x)))
                 (setcdr tail (walk x)))
               (cdr head)))
            ((and (vectorp x) (not (stringp x)))
             (vconcat (mapcar #'walk x)))
            (t x))))
      (walk tree))))

(defun elisp-elsa-compat--macroexpand-form (orig &rest args)
  "Call ORIG, `elsa--macroexpand-form', with ARGS, gensyms interned."
  (let ((elisp-elsa-compat--expanding t))
    (apply orig args)))

(defun elisp-elsa-compat--expanded (orig &rest args)
  "Call ORIG, `macroexpand-all', with ARGS; intern gensyms while Elsa expands.
Only the outermost call's result is changed: a macro that expands
forms itself still sees its own uninterned symbols."
  (if elisp-elsa-compat--expanding
      (let ((elisp-elsa-compat--expanding nil))
        (elisp-elsa-compat--intern-gensyms (apply orig args)))
    (apply orig args)))

(defun elisp-elsa-compat--unmarked-head (orig form spec head args scope state)
  "Call ORIG with FORM SPEC, HEAD without `elsa--form' markers, ARGS SCOPE STATE.
A computed HEAD, (funcall F ...) or (funcall (nth 2 fns) ...), is not
arity-checked as the function F or `nth'."
  (while (and (cl-typep head 'elsa-form-list)
              (eq (elsa-get-name head) 'elsa--form)
              (elsa-nth 2 head))
    (setq head (elsa-nth 2 head)))
  (if (elisp-elsa-compat--computed-head-p form head)
      (let ((name (elsa-get-name head))
            (arity (symbol-function 'elsa-fn-arity)))
        (cl-letf (((symbol-function 'elsa-fn-arity)
                   (lambda (st def) (if (eq def name) (cons 0 'many) (funcall arity st def)))))
          (funcall orig form spec head args scope state)))
    (funcall orig form spec head args scope state)))

(defun elisp-elsa-compat--analyse-declare-function (form _scope _state)
  "Analyse the `declare-function' FORM: a declaration, evaluating to nil."
  (oset form type (elsa-type-nil)))

;;;; Overloads narrowed only for concrete arguments

(defun elisp-elsa-compat--check-argument (orig index min max argument-form &rest args)
  "Call ORIG with INDEX MIN MAX ARGUMENT-FORM and ARGS.
When ARGUMENT-FORM's type is mixed or composite, every overload that
may accept it stays: `elsa--simplify-overloads' keeps them all."
  (if (cl-typep (oref argument-form type) '(or elsa-type-mixed elsa-composite-type))
      (cl-letf (((symbol-function 'elsa--simplify-overloads) #'identity))
        (apply orig index min max argument-form args))
    (apply orig index min max argument-form args)))

;;;; Arity: &key, &aux and variable heads

(defun elisp-elsa-compat--arglist-arity (orig arglist)
  "Call ORIG, `elsa--arglist-to-arity', on ARGLIST without &key and &aux.
With &key, any number of arguments may follow the positional ones."
  (if (and (listp arglist) (or (memq '&key arglist) (memq '&aux arglist)))
      (let* ((keys (memq '&key arglist))
             (arity (funcall orig (seq-take-while
                                   (lambda (a) (not (memq a '(&key &aux &allow-other-keys))))
                                   arglist))))
        (if keys (cons (car arity) 'many) arity))
    (funcall orig arglist)))

(defun elisp-elsa-compat--computed-head-p (form head)
  "Non-nil when HEAD, called by FORM, is computed: (funcall HEAD ...).
HEAD is then a variable or a form, such as (nth 2 fns), not a quoted
function name."
  (and (not (eq head (elsa-car form)))
       (or (elsa-form-symbol-p head)
           (and (elsa-form-list-p head)
                (not (memq (elsa-get-name head) '(quote function)))))))

;;;; Tuples are lists

(cl-defmethod elsa-type-accept ((this elsa-type) (other elsa-type-tuple) &optional explainer)
  "THIS accepts the tuple OTHER: a `sequence', or a cons matching it.
EXPLAINER is passed on."
  (let ((types (oref other types)))
    (cond
     ((eq (eieio-object-class this) 'elsa-type-sequence) t)
     ((and types (eq (eieio-object-class this) 'elsa-type-cons))
      (and (elsa-type-accept (oref this car-type) (car types) explainer)
           (elsa-type-accept (oref this cdr-type)
                             (if (cdr types)
                                 (elsa-type-tuple :types (cdr types))
                               (elsa-type-nil))
                             explainer)))
     (t (cl-call-next-method)))))

;;;; Assignments inside and/or

(defvar elisp-elsa-compat--capture nil
  "While `and' or `or' is analysed: (DEPTH . ASSIGNED-VARS).
DEPTH counts the scope barriers set inside it; ASSIGNED-VARS are the
variables assigned when its own barrier is removed.")

(defun elisp-elsa-compat--protect (&rest _)
  "Count a scope barrier set while `and' or `or' is analysed."
  (when elisp-elsa-compat--capture
    (cl-incf (car elisp-elsa-compat--capture))))

(defun elisp-elsa-compat--unassign (scope &rest _)
  "Record SCOPE's assigned variables when the `and'/`or' barrier is removed."
  (when elisp-elsa-compat--capture
    (when (= 0 (cl-decf (car elisp-elsa-compat--capture)))
      (setcdr elisp-elsa-compat--capture (elisp-elsa-compat--assigned-vars scope)))))

(defun elisp-elsa-compat--assigned-vars (scope)
  "Variables assigned in SCOPE since its last barrier, with their types.
Unlike `elsa-scope-get-assigned-vars', an assignment counts even when
a narrowing (by the value of a later form) sits above it."
  (let ((assigned nil))
    (maphash (lambda (_name stack)
               (let ((entry (car stack)))
                 (while (and (consp entry) (not (eq (car entry) 'assign)))
                   (setq stack (cdr stack) entry (car stack)))
                 (when (eq (car-safe entry) 'assign)
                   (push (clone (cdr entry)) assigned))))
             (oref scope vars))
    assigned))

(defun elisp-elsa-compat--keep-assignments (orig form scope state)
  "Call ORIG, Elsa's `and' or `or' analyser, on FORM SCOPE STATE.
Variables assigned inside FORM are then merged into SCOPE as maybe
assigned: their type joins the one they had before."
  (let ((capture (list 0)))
    (let ((elisp-elsa-compat--capture capture))
      (funcall orig form scope state))
    (when (cdr capture)
      (elsa-variables-merge-to-scope
       (mapcar (lambda (var)
                 (elsa-variable
                  :name (elsa-get-name var)
                  :type (if-let* ((scope-var (elsa-scope-get-var scope var)))
                            (elsa-type-sum var scope-var)
                          (clone (elsa-get-type var)))
                  :assigned (trinary-add-maybe (oref var assigned))
                  :read (trinary-add-maybe (oref var read))))
               (cdr capture))
       scope))))

(cl-defmethod elsa-type-accept ((this elsa-type) (other elsa-type-cons) &optional _explainer)
  "THIS accepts the cons OTHER when THIS is `sequence'."
  (if (eq (eieio-object-class this) 'elsa-type-sequence)
      t
    (cl-call-next-method)))

(cl-defmethod elsa-type-accept ((this elsa-type-list) (other elsa-type-cons) &optional explainer)
  "The list THIS accepts the cons OTHER when it accepts its car and cdr.
EXPLAINER is passed on."
  (if (eq (eieio-object-class other) 'elsa-type-cons)
      (and (elsa-type-accept (oref this item-type) (oref other car-type) explainer)
           (elsa-type-accept this (oref other cdr-type) explainer))
    (cl-call-next-method)))

(cl-defmethod elsa-type-accept ((this elsa-type) (other elsa-type-nil) &optional _explainer)
  "THIS accepts nil, OTHER, when THIS is `sequence': nil is the empty list."
  (if (eq (eieio-object-class this) 'elsa-type-sequence)
      t
    (cl-call-next-method)))

;;;; setq checks the binding's type

(defun elisp-elsa-compat--gensym-p (name)
  "Non-nil when NAME is a macro's gensym interned by this shim."
  (string-match-p "-elsa-gensym-[0-9]+\\'" (symbol-name name)))

(defun elisp-elsa-compat--bound-var (scope name)
  "The variable NAME as SCOPE bound it, before assignments and narrowing.
Falls back to its current binding when SCOPE has no lexical entry."
  (or (cdr (seq-find (lambda (entry) (and (consp entry) (eq (car entry) 'lexical)))
                     (gethash name (oref scope vars))))
      (elsa-scope-get-var scope name)))

(defconst elisp-elsa-compat--kinds
  '(number symbol string (cons mixed mixed) (vector mixed) hash-table marker
    buffer process frame window overlay char-table record)
  "One Elsa type of each kind of Lisp value but nil and functions.")

(defun elisp-elsa-compat--universal-p (type)
  "Non-nil when TYPE accepts a value of every kind: mixed spelt as a sum.
A `cl-check-type' of (or null number symbol string list ... function)
declares such a type."
  (and (elsa-sum-type-p type)
       (cl-some #'elsa-function-type-p (oref type types))
       (cl-every (lambda (kind) (elsa-type-accept type (elsa--make-type kind)))
                 elisp-elsa-compat--kinds)))

(defun elisp-elsa-compat--widen (type)
  "The type a variable bound with a value of TYPE may be assigned.
A constant widens to its type, a number to number (an unannotated
counter bound to 0 may be stepped by a float), t to bool (a flag), a
tuple, (list A B), to a list, and nil or a sum of every kind of value
to mixed; another sum widens each of its types."
  (let ((type (if (elsa-const-type-p type) (oref type type) type)))
    (cond
     ((or (elsa-type-nil-p type) (elisp-elsa-compat--universal-p type)) (elsa-type-mixed))
     ((cl-typep type 'elsa-type-float) (elsa-type-number))
     ((elsa-type-t-p type) (elsa-type-bool))
     ((elsa-type-tuple-p type) (elsa-make-type (list mixed)))
     ((elsa-sum-type-p type)
      (elsa-type-sum-all (mapcar #'elisp-elsa-compat--widen (oref type types))))
     (t type))))

(defun elisp-elsa-compat--elsa-accepts-p (var val)
  "Non-nil when Elsa's own `setq' check accepts VAL for the variable VAR.
That check uses VAR's latest type: a constant widened to its type, nil
to mixed."
  (when-let* ((type (and var (elsa-get-type var))))
    (elsa-type-accept (cond
                       ((elsa-const-type-p type) (oref type type))
                       ((elsa-type-nil-p type) (elsa-type-mixed))
                       (t type))
                      val)))

(defun elisp-elsa-compat--analyse-setq (form scope state)
  "Analyse the `setq' FORM in SCOPE and STATE.
As Elsa's own, except that each value is also checked against the type
its variable was bound with (either check accepting it suffices), and
gensym variables are not checked."
  (let* ((args (elsa-cdr form))
         (assignments (-partition 2 args)))
    (-each assignments
      (lambda (assignment)
        (let* ((place (car assignment))
               (val (cadr assignment))
               (name (elsa-get-name place))
               (var (elsa-scope-get-var scope place))
               (bound (and var (elisp-elsa-compat--bound-var scope name)))
               (special-var (elsa-state-get-defvar state name))
               (special-var-type (and special-var (elsa-get-type special-var))))
          (elsa--analyse-form val scope state)
          (elsa-scope-assign-var scope
            (elsa-variable :name name :type (oref val type)))
          (unless (or var special-var)
            (elsa-state-add-message state
              (elsa-make-warning place
                "Assigning to free variable %s"
                (symbol-name name))))
          (-when-let (type (and (not (elisp-elsa-compat--gensym-p name))
                                (or (and bound (elsa-get-type bound))
                                    special-var-type)))
            (if (elsa-readonly-type-p type)
                (elsa-state-add-message state
                  (elsa-make-error place
                    "Assignment to read-only variable %s"
                    (symbol-name name)))
              (let ((var-type (elisp-elsa-compat--widen type)))
                (unless (or (elsa-type-accept var-type val)
                            (elisp-elsa-compat--elsa-accepts-p var val))
                  (elsa-state-add-message state
                    (elsa-make-error place
                      (elsa-with-temp-explainer explainer
                        (elsa-explain-and-indent explainer
                          ("Variable %s expects `%s', got `%s'"
                           (symbol-name name)
                           (elsa-type-describe var-type)
                           (elsa-type-describe (elsa-get-type val)))
                          (elsa-type-accept var-type val explainer))
                        explainer)
                      :code "invalid-assignment")))))))))
    (oset form type (oref (-last-item args) type))
    (oset form narrow-types
          (list (elsa-variable :name (elsa-get-name (car (-last-item assignments)))
                               :type (elsa-type-make-non-nullable
                                      (elsa-get-type (cadr (-last-item assignments)))))))))

;;;; Bindings that name no variable

(cl-defmethod elsa-scope-add-var ((_this elsa-scope) (_variable null))
  "Add nothing: the binding Elsa analysed named no variable.
Elsa analyses a pcase pattern (let `(,a . ,b) EXP) as a `let'."
  nil)

(defun elisp-elsa-compat--argless-not (orig form scope state)
  "Call ORIG, Elsa's `not' or `null' analyser, on FORM SCOPE STATE.
A `cl-typecase' clause (null) is analysed as a call without argument,
which crashed Elsa (wrong-type-argument eieio-object nil, ert.el); it
is checked as a call and typed bool."
  (if (cdr (oref form sequence))
      (funcall orig form scope state)
    (elsa--analyse-function-call form scope state)
    (oset form type (elsa-make-type bool))))

;;;; Extension declarations survive the analysis of their own file

(defun elisp-elsa-compat--absolute-file (args)
  "ARGS of `elsa-process-file' with its FILE made absolute.
Elsa clears the declarations made in FILE, compared by name, before
analysing it; dependencies already come with absolute names."
  (cons (expand-file-name (car args)) (cdr args)))

(defvar elisp-elsa-compat--extension-state nil
  "In a worker, the global state its Elsa extensions declared into.
The worker replaces it with a fresh one before its first analysis.")

(defun elisp-elsa-compat--inherit-declarations (global-state &rest _)
  "Copy into GLOBAL-STATE what the extensions declared, once per worker.
Runs before `elsa--autoload-types', which a worker calls first for each
dependency it analyses."
  (let ((from elisp-elsa-compat--extension-state))
    (when (and from (not (eq from global-state)))
      (setq elisp-elsa-compat--extension-state nil)
      (dolist (slot '(defuns defvars defstructs defclasses))
        (let ((to (eieio-oref global-state slot)))
          (maphash (lambda (name def) (unless (gethash name to) (puthash name def to)))
                   (eieio-oref from slot)))))))

(defun elisp-elsa-compat--clear-predicates (&rest _)
  "Clear the `(is TYPE)' refinement Elsa stores on its one bool type.
Every predicate shares it, so it holds only the last one loaded."
  (let ((bool (elsa-type-bool)))
    (when (slot-boundp bool 'predicates)
      (slot-makeunbound bool 'predicates))))

(defconst elisp-elsa-compat-backtrace-max 4000
  "Characters of a worker's backtrace kept in its error report.")

(defun elisp-elsa-compat--bounded-debugger (orig &rest args)
  "Call ORIG, Elsa's worker debugger, with ARGS, printing bounded.
Its report is cut to `elisp-elsa-compat-backtrace-max' characters."
  (let ((report (catch 'elsa-debugger-continue
                  (let ((print-length 8) (print-level 3) (print-circle t))
                    (apply orig args)))))
    (throw 'elsa-debugger-continue
           (if (and (eq (car-safe report) 'failed) (stringp (nth 1 report))
                    (> (length (nth 1 report)) elisp-elsa-compat-backtrace-max))
               (list 'failed (substring (nth 1 report) 0 elisp-elsa-compat-backtrace-max))
             report))))

(defun elisp-elsa-compat--install ()
  "Install the analysis fixes in this process."
  (advice-add 'elsa--setup-buffer :before #'elisp-elsa-compat--lexical-cookie)
  (defalias 'elsa--analyse:when-let* #'elisp-elsa-compat--analyse-when-let*)
  (advice-add 'elsa--analyse-defun-like-form :around #'elisp-elsa-compat--check-annotation)
  (advice-add 'elsa--check-argument-for-index :filter-return #'elisp-elsa-compat--overload-pairs)
  (advice-add 'elsa--check-argument-for-index :around #'elisp-elsa-compat--check-argument)
  (advice-add 'elsa--macroexpand-form :around #'elisp-elsa-compat--macroexpand-form)
  (advice-add 'macroexpand-all :around #'elisp-elsa-compat--expanded)
  (advice-add 'elsa-scope-protect :after #'elisp-elsa-compat--protect)
  (advice-add 'elsa-scope-unassign :before #'elisp-elsa-compat--unassign)
  (advice-add 'elsa--analyse:and :around #'elisp-elsa-compat--keep-assignments)
  (advice-add 'elsa--analyse:or :around #'elisp-elsa-compat--keep-assignments)
  (advice-add 'elsa--arglist-to-arity :around #'elisp-elsa-compat--arglist-arity)
  (advice-add 'elsa--analyse-function-like-invocation :around #'elisp-elsa-compat--unmarked-head)
  (defalias 'elsa--analyse:setq #'elisp-elsa-compat--analyse-setq)
  (defalias 'elsa--analyse:declare-function #'elisp-elsa-compat--analyse-declare-function)
  (advice-add 'elsa--analyse:require :after #'elisp-elsa-compat--clear-predicates)
  (advice-add 'elsa--analyse:not :around #'elisp-elsa-compat--argless-not)
  (advice-add 'elsa--analyse:null :around #'elisp-elsa-compat--argless-not)
  (advice-add 'elsa-process-file :filter-args #'elisp-elsa-compat--absolute-file)
  (advice-add 'elsa--autoload-types :before #'elisp-elsa-compat--inherit-declarations)
  (advice-add 'elsa--worker-debugger :around #'elisp-elsa-compat--bounded-debugger))

(defun elisp-elsa-compat--wrap-worker (worker)
  "Return WORKER wrapped so the child loads this file first.
The child also requires the Elsa extensions the parent has loaded (a
repository's Elsafile may register some that dependency analysis needs)."
  (let ((file elisp-elsa-compat--file)
        (path load-path)
        (extensions (seq-filter
                     (lambda (f) (string-prefix-p "elsa-extension-" (symbol-name f)))
                     features)))
    `(lambda ()
       (setq load-path ',path)
       (require 'elsa)
       (load ,file nil t)
       (dolist (f ',extensions) (require f nil t))
       (setq elisp-elsa-compat--extension-state elsa-global-state)
       (funcall ,worker))))

(defvar elisp-elsa-compat-workers
  (let ((env (getenv "ELSA_WORKERS")))
    (if (and env (string-match-p "\\`[0-9]+\\'" env)) (string-to-number env) 2))
  "Elsa worker processes per run (Elsa defaults to one per CPU).
Each worker is a full Emacs; many concurrent Elsa runs at one per CPU
exhaust memory.  Override with the ELSA_WORKERS environment variable.")

(defvar elisp-elsa-compat--jobs nil
  "Alist of worker process to (OP DEP FILE START-TIME), its latest request.")

(defvar elisp-elsa-compat--workers nil
  "Worker processes of the current analysis, newest first.")

(defun elisp-elsa-compat--fewer-workers (orig &rest args)
  "Call ORIG with ARGS while `num-processors' reports fewer CPUs."
  (setq elisp-elsa-compat--workers nil
        elisp-elsa-compat--jobs nil)
  (cl-letf (((symbol-function 'num-processors)
             (lambda (&rest _) elisp-elsa-compat-workers)))
    (apply orig args)))

;;;; Worker failure reporting (dot-dkb1c)

(defvar elisp-elsa-compat-dep-timeout
  (let ((env (getenv "ELSA_DEP_TIMEOUT")))
    (if (and env (string-match-p "\\`[0-9]+\\'" env)) (string-to-number env) 300))
  "Seconds a worker may spend on one dependency before it counts as stalled.")

(defconst elisp-elsa-compat--signal-names
  '((1 . "SIGHUP") (2 . "SIGINT") (6 . "SIGABRT") (7 . "SIGBUS")
    (9 . "SIGKILL, likely an out-of-memory kill") (11 . "SIGSEGV")
    (13 . "SIGPIPE") (15 . "SIGTERM"))
  "Names of the signals a dying worker usually reports.")

(defun elisp-elsa-compat--note-send (process-or-key &rest args)
  "Record the request ARGS the parent sends to worker PROCESS-OR-KEY."
  (when (processp process-or-key)
    (setf (alist-get process-or-key elisp-elsa-compat--jobs)
          (list (plist-get args :op) (plist-get args :dep) (plist-get args :file)
                (float-time)))))

(defun elisp-elsa-compat--error-text (err)
  "Describe ERR, an (ERROR-SYMBOL . DATA) sent back by a worker.
async.el turns a propertized string #(\"msg\" ...) into the list
\(\"msg\" ...), so such a list stands for its string."
  (let ((data (mapcar (lambda (x) (if (and (consp x) (stringp (car x))) (car x) x))
                      (cdr-safe err))))
    (condition-case nil
        (error-message-string (cons (car-safe err) data))
      (error (format "%S" err)))))

(defun elisp-elsa-compat-cause (status code &optional err)
  "Describe how a worker ended: process STATUS, exit or signal CODE, ERR.
ERR is the (ERROR-SYMBOL . DATA) the worker sent back, if any."
  (cond
   (err (let ((text (elisp-elsa-compat--error-text err)))
          (if (string-match-p "\\`Memory exhausted" text)
              "worker memory exhausted (ulimit -v cap reached)"
            (concat "worker error: " text))))
   ((eq status 'signal)
    (format "worker killed by signal %d (%s)" code
            (or (alist-get code elisp-elsa-compat--signal-names) "unknown")))
   ((eq status 'stalled) (format "worker gave no result after %ds" code))
   (t (format "worker exited with status %d" code))))

(defun elisp-elsa-compat--say (format-string &rest args)
  "Print FORMAT-STRING with ARGS and a newline straight to stderr.
`message' printed nothing from inside Elsa's process filter."
  (princ (concat (apply #'format format-string args) "\n") #'external-debugging-output))

(defun elisp-elsa-compat--die (proc cause)
  "Report that worker PROC failed with CAUSE and exit with status 3."
  (let* ((job (alist-get proc elisp-elsa-compat--jobs))
         (analyze (equal (car job) "analyze")))
    (elisp-elsa-compat--say "ELSA_WORKER_DIED dep=%s file=%s cause=%s"
             (if analyze (nth 1 job) "?") (if analyze (nth 2 job) "?") cause)
    (kill-emacs 3)))

(defun elisp-elsa-compat--check-done (proc &rest _)
  "Report worker PROC when it ended badly (sentinel advice)."
  (let ((status (process-status proc)))
    (when (and (memq status '(exit signal))
               (assq proc elisp-elsa-compat--jobs))
      (let ((code (process-exit-status proc))
            (result nil))
        (when (and (eq status 'exit) (= code 0) (buffer-live-p (process-buffer proc)))
          (with-current-buffer (process-buffer proc)
            (save-excursion
              (goto-char (point-max))
              (when (re-search-backward "^(async-signal " nil t)
                (setq result (condition-case nil
                                 (read (replace-regexp-in-string
                                        "#(" "(" (buffer-substring (point) (point-max))))
                               (error '(async-signal (error "unreadable worker error")))))))))
        (cond
         (result (elisp-elsa-compat--die
                  proc (elisp-elsa-compat-cause status code (nth 1 result))))
         ((or (eq status 'signal) (/= code 0))
          (elisp-elsa-compat--die proc (elisp-elsa-compat-cause status code))))))))

(defun elisp-elsa-compat--watchdog ()
  "Report a worker stuck on one dependency longer than the timeout."
  (pcase-dolist (`(,proc ,op ,_dep ,_file ,start) elisp-elsa-compat--jobs)
    (when (and op (process-live-p proc)
               (> (- (float-time) start) elisp-elsa-compat-dep-timeout))
      (elisp-elsa-compat--die
       proc (elisp-elsa-compat-cause 'stalled elisp-elsa-compat-dep-timeout)))))

(defun elisp-elsa-compat--note-worker (proc)
  "Remember worker PROC, returned by `async-start'."
  (push proc elisp-elsa-compat--workers)
  proc)

(defun elisp-elsa-compat--note-ack (orig worker-id workers-state &rest args)
  "Wrap ORIG's parent handler for WORKER-ID: clear answered requests.
A worker's error answer is reported as `ELSA_WORKER_DIED'.
WORKERS-STATE and ARGS pass through."
  (let ((handler (apply orig worker-id workers-state args)))
    (lambda (result)
      (let ((proc (nth worker-id (reverse elisp-elsa-compat--workers))))
        (when (and proc (async-message-p result))
          (if (equal (plist-get result :ack) "error")
              (let ((trace (format "%s" (plist-get result :error))))
                (elisp-elsa-compat--say "Elsa worker backtrace:\n%s" trace)
                (elisp-elsa-compat--die
                 proc (concat "worker error: "
                              (string-trim (replace-regexp-in-string "\n.*" "" trace)))))
            (setf (alist-get proc elisp-elsa-compat--jobs)
                  (list nil nil nil (float-time))))))
      (funcall handler result))))

(elisp-elsa-compat--install)
(unless (bound-and-true-p async-in-child-emacs)
  (advice-add 'elsa-analyse-file-parallel :around
              #'elisp-elsa-compat--fewer-workers)
  (advice-add 'elsa--worker-function-factory :filter-return
              #'elisp-elsa-compat--wrap-worker)
  (advice-add 'async-start :filter-return #'elisp-elsa-compat--note-worker)
  (advice-add 'async-send :before #'elisp-elsa-compat--note-send)
  (advice-add 'async-when-done :before #'elisp-elsa-compat--check-done)
  (advice-add 'elsa--parent-function-factory :around #'elisp-elsa-compat--note-ack)
  (run-with-timer 5 5 #'elisp-elsa-compat--watchdog))

(provide 'elisp-elsa-compat)
;;; elisp-elsa-compat.el ends here
