;;;; lisp-case.lisp
;;;; A case-sensitive dialect on top of ANSI SBCL, via Eclector.
;;;;
;;;; Strategy: all case sensitivity lives at the read/print boundary.
;;;; The compiler, FASL format, CLOS, and package system are untouched.

(defpackage :lisp-case
  (:use :cl)
  (:export #:defpackage* #:in-package*
           #:package-case-mode #:*package-case-modes*
           #:read-from-string* #:eval* #:compile-file* #:load*
           #:defstruct* #:print-dialect-symbol
           #:register-resolution #:register-compatibility-package
           #:unregister-compatibility-package
           #:dialect-client #:make-dialect-client
           #:with-dialect-reader
           #:*resolution-table*
           #:*original-output-symbol*
           #:install-printer-patch
           #:uninstall-printer-patch
           #:print-dialect-symbol-full
           #:lisp-case-output-symbol
           #:repl
           #:install-repl-patch
           #:uninstall-repl-patch
           #:*repl-read-function*
           #:install-simple-mode))

(defpackage :lisp-case.loop-keywords
  (:use))

(setf (documentation (find-package :lisp-case.loop-keywords) t)
      "Dedicated home package for standard LOOP keywords to avoid COMMON-LISP pollution.")

(in-package :lisp-case)

;;; =============================================================
;;; 1. Per-package case mode
;;; =============================================================

;;; Both global tables are copy-on-write: readers do an unsynchronized GETHASH on
;;; whatever table the variable holds; writers copy under *TABLE-LOCK* and swap.
;;; (A :SYNCHRONIZED table takes a mutex on every read.)
(defvar *table-lock* (sb-thread:make-mutex :name "lisp-case tables"))

(defvar *package-case-modes* (make-hash-table :test 'eq))

(defun copy-table (table)
  (let ((new (make-hash-table :test (hash-table-test table)
                              :size (max 16 (hash-table-count table)))))
    (maphash (lambda (k v) (setf (gethash k new) v)) table)
    new))

(defmacro with-table-update ((var place) &body body)
  "Run BODY with VAR bound to a private copy of the table in PLACE, then publish it."
  `(sb-thread:with-recursive-lock (*table-lock*)
     (let ((,var (copy-table ,place)))
       (multiple-value-prog1 (progn ,@body)
         (setf ,place ,var)))))

(defun find-package-case-insensitive (package-indicator)
  "Find a package by PACKAGE-INDICATOR trying exact match, string-upcase,
   and case-insensitive match against package names and nicknames."
  (cond
    ((packagep package-indicator) package-indicator)
    ((null package-indicator) nil)
    ((or (symbolp package-indicator) (stringp package-indicator) (characterp package-indicator))
     (let* ((name (string package-indicator)))
       (or (find-package package-indicator)
           (find-package (string-upcase name))
           (find name (list-all-packages)
                 :key #'package-name
                 :test #'string-equal)
           (find name (list-all-packages)
                 :test (lambda (target pkg)
                         (member target (package-nicknames pkg) :test #'string-equal))))))
    (t nil)))

(defun package-case-mode (package)
  (gethash (if (packagep package) package (find-package-case-insensitive package))
           *package-case-modes* :legacy))

(defun (setf package-case-mode) (mode package)
  (check-type mode (member :legacy :dialect))
  (let ((pkg (find-package-case-insensitive package)))
    (with-table-update (table *package-case-modes*)
      (setf (gethash pkg table) mode))))

(defmacro defpackage* (name &body options)
  "Like CL:DEFPACKAGE but accepts (:case-mode :legacy | :dialect).
   :legacy is the default, so existing packages need no change.
   Note: Designed for SBCL where CL:DEFPACKAGE creates the package
   at compile time."
  (let* ((mode-clause (assoc :case-mode options))
         (mode (cond ((null mode-clause) :legacy)
                     ((or (null (cdr mode-clause)) (cddr mode-clause))
                      (error "DEFPACKAGE*: (:case-mode) requires a single value (:legacy or :dialect), got ~S"
                             mode-clause))
                     ((not (member (second mode-clause) '(:legacy :dialect)))
                      (error "DEFPACKAGE*: :case-mode must be :legacy or :dialect, got ~S"
                             (second mode-clause)))
                     (t (second mode-clause))))
         (cl-options (remove :case-mode options :key #'car)))
    `(progn
       (cl:defpackage ,name ,@cl-options)
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (setf (package-case-mode ',name) ,mode)))))

(defmacro in-package* (name)
  (let ((pkg (find-package-case-insensitive name)))
    `(cl:in-package ,(if pkg (package-name pkg) name))))

;;; =============================================================
;;; 2. Resolution table: lowercase token -> symbol
;;; =============================================================

(defvar *resolution-table* (make-hash-table :test 'equal))

(defun register-resolution (lower-name symbol)
  (with-table-update (table *resolution-table*)
    (setf (gethash lower-name table) symbol)))

(defun register-compatibility-package (package-designator)
  "Make PACKAGE's external symbols reachable by lowercase spelling."
  (let ((pkg (find-package package-designator)))
    (with-table-update (table *resolution-table*)
      (do-external-symbols (s pkg)
        (let* ((key (string-downcase (symbol-name s)))
               (existing (gethash key table)))
          (cond
            ((or (null existing) (eq existing s))
             (setf (gethash key table) s))
            (t
             (warn "Symbol conflict registering ~A: key '~A' already resolves to ~S, ignoring ~S"
                   package-designator key existing s))))))))

(defun unregister-compatibility-package (package-designator)
  "Remove entries from *RESOLUTION-TABLE* that resolve to external symbols of PACKAGE-DESIGNATOR."
  (let ((pkg (find-package package-designator)))
    (when pkg
      (with-table-update (table *resolution-table*)
        (do-external-symbols (s pkg)
          (let* ((key (string-downcase (symbol-name s))))
            (multiple-value-bind (existing present-p)
                (gethash key table)
              (when (and present-p (eq existing s))
                (remhash key table)))))))))

;; Seed with lambda-list keywords (&key, &optional, &rest, &body, etc.),
;; publishing the new table once.
(with-table-update (table *resolution-table*)
  (dolist (s cl:lambda-list-keywords)
    (setf (gethash (string-downcase (symbol-name s)) table) s)))

;; Seed with standard LOOP macro keywords in dedicated package to avoid COMMON-LISP pollution.
(with-table-update (table *resolution-table*)
 (dolist (name '("for" "in" "on" "do" "doing" "collect" "collecting" "append" "appending"
                "nconc" "nconcing" "count" "counting" "sum" "summing" "maximize" "maximizing"
                "minimize" "minimizing" "into" "when" "unless" "if" "then" "else" "end" "it"
                "and" "or" "return" "finally" "initially" "while" "until" "always" "never"
                "thereis" "repeat" "across" "being" "each" "the" "as" "with" "by" "from"
                "upfrom" "downfrom" "to" "upto" "downto" "below" "above" "named" "of-type"
                "hash-key" "hash-keys" "hash-value" "hash-values" "of" "using"
                "symbol" "symbols" "present-symbol" "present-symbols"
                "external-symbol" "external-symbols"))
  (let ((sym (or (find-symbol (string-upcase name) :common-lisp)
                 (intern (string-upcase name) :lisp-case.loop-keywords))))
    (setf (gethash name table) sym))))

;;; =============================================================
;;; 3. Eclector client and escape capture
;;; =============================================================

(defclass dialect-client () ())

(defvar *dialect-client* (make-instance 'dialect-client))

(defvar *current-escape-ranges* nil
  "Bound during INTERPRET-TOKEN to carry ESCAPE-RANGES into INTERPRET-SYMBOL.
   NIL means the token was unescaped; a non-NIL list of (start . end)
   ranges means at least part of the token was escaped.")

(defmethod eclector.reader:interpret-token :around
    ((client dialect-client) input-stream token escape-ranges)
  (let ((*current-escape-ranges* escape-ranges))
    (call-next-method)))

;;; =============================================================
;;; 4. Helpers
;;; =============================================================

(defun char-escaped-p (index ranges)
  (some (lambda (range)
          (and (<= (car range) index) (< index (cdr range))))
        ranges))

(defun apply-case-to-unescaped (string ranges case-fn)
  "Apply CASE-FN only to characters not covered by RANGES.
   ESCAPE-RANGES indices are character indices into STRING."
  (let ((result (copy-seq string)))
    (loop for i from 0 below (length result)
          do (unless (char-escaped-p i ranges)
               (setf (char result i) (funcall case-fn (char result i)))))
    result))

(defun canonical-package-indicator (indicator)
  "Resolve INDICATOR to an actual package name string for legacy dispatch.
   :current, :keyword, and nil are passed through because Eclector's
   underlying methods handle those special indicators directly."
  (cond
    ((member indicator '(nil :current :keyword)) indicator)
    (t
     (let ((pkg (find-package-case-insensitive indicator)))
       (if pkg (package-name pkg) indicator)))))

(defun package-mode-for-indicator (package-indicator)
  (cond
    ((eq package-indicator :current) (package-case-mode *package*))
    ((eq package-indicator :keyword) :legacy)
    ((null package-indicator) (package-case-mode *package*))
    (t (let ((pkg (find-package-case-insensitive package-indicator)))
         (if pkg (package-case-mode pkg) :legacy)))))

;;; =============================================================
;;; 5. Dialect resolver
;;; =============================================================

(defun indicator-package (package-indicator)
  "The package PACKAGE-INDICATOR designates, or NIL if there is none."
  (cond ((eq package-indicator :current) *package*)
        ((eq package-indicator :keyword) (find-package :keyword))
        ((null package-indicator) nil)
        (t (find-package-case-insensitive package-indicator))))

(defun resolve-dialect-symbol (package-indicator symbol-name internp &optional resolved-package)
  "RESOLVED-PACKAGE, if given, is the package PACKAGE-INDICATOR designates."
  (let* ((explicit-p (not (or (null package-indicator)
                              (eq package-indicator :current))))
         (package (or resolved-package
                      (indicator-package package-indicator)
                      (error "No package named ~A" package-indicator))))
    (cond
      ;; All-lowercase / no uppercase:
      ((notany #'upper-case-p symbol-name)
       (cond
         ;; Explicit package: standard ANSI colon semantics (single-colon requires :external;
         ;; double-colon accesses internals or interns as :internal without exporting).
         (explicit-p
          (multiple-value-bind (s status) (find-symbol symbol-name package)
            (cond
              ((eq status :external) s)
              (status
               (if internp
                   s
                   (error "Symbol ~S is not external in ~A" s package)))
              (t
               (multiple-value-bind (up-s up-status) (find-symbol (string-upcase symbol-name) package)
                 (cond
                   ((and up-status
                         (eq (package-case-mode (symbol-package up-s)) :legacy))
                    (if (or internp (eq up-status :external))
                        up-s
                        (error "Symbol ~S is not external in ~A" up-s package)))
                   (internp
                    (intern symbol-name package))
                   (t
                    (error "Symbol ~A not found in ~A" symbol-name package))))))))
         ;; Current package: find-symbol first, then table, then legacy uppercase fallback, then intern.
         (t
          (multiple-value-bind (s status) (find-symbol symbol-name package)
            (if status
                s
                (multiple-value-bind (reg-sym reg-present-p)
                    (gethash symbol-name *resolution-table*)
                  (if reg-present-p
                      reg-sym
                      (multiple-value-bind (up-s up-status) (find-symbol (string-upcase symbol-name) package)
                        (if (and up-status (member up-status '(:inherited :internal :external))
                                 (eq (package-case-mode (symbol-package up-s)) :legacy))
                            up-s
                            (if internp
                                (intern symbol-name package)
                                (error "Symbol ~A not found in ~A" symbol-name package)))))))))))
      ;; Mixed or uppercase: intern exactly if internp; otherwise require :external.
      (t (if internp
             (intern symbol-name package)
             (multiple-value-bind (s status) (find-symbol symbol-name package)
               (cond
                 ((eq status :external) s)
                 (status (error "Symbol ~S is not external in ~A" s package))
                 (t (error "Symbol ~A not found in ~A" symbol-name package)))))))))

;;; =============================================================
;;; 6. INTERPRET-SYMBOL: the resolver method
;;; =============================================================

(defmethod eclector.reader:interpret-symbol
    ((client dialect-client) input-stream package-indicator symbol-name internp)
  (let ((escape-p (not (null *current-escape-ranges*))))
    (cond
      ;; Uninterned symbols (#:foo). Fall back to current package mode.
      ((null package-indicator)
       (make-symbol (if (or escape-p (eq (package-case-mode *package*) :dialect))
                        symbol-name
                        (string-upcase symbol-name))))
      ;; Keywords: legacy packages always upcase; dialect packages check exact match first,
      ;; then legacy uppercase fallback, then intern exact.
      ((eq package-indicator :keyword)
       (if escape-p
           (intern symbol-name :keyword)
           (if (eq (package-case-mode *package*) :dialect)
               (if (notany #'upper-case-p symbol-name)
                   (or (find-symbol (string-upcase symbol-name) :keyword)
                       (find-symbol symbol-name :keyword)
                       (intern symbol-name :keyword))
                   (intern symbol-name :keyword))
               (intern (string-upcase symbol-name) :keyword))))
      ;; Escaped tokens are taken verbatim in either mode; no mode lookup needed.
      (escape-p
       (call-next-method client input-stream
                         (canonical-package-indicator package-indicator)
                         symbol-name internp))
      (t
       (let* ((pkg (indicator-package package-indicator))
              (mode (if pkg (package-case-mode pkg) :legacy)))
         (cond
           ;; Legacy packages: stock upcasing.
           ((eq mode :legacy)
            (if (and (eq package-indicator :current)
                     ;; both bootstrap names contain a star: cheap pre-check
                     (find #\* symbol-name)
                     (member symbol-name '("defpackage*" "in-package*") :test #'string-equal))
                (multiple-value-bind (sym present-p)
                    (gethash (string-downcase symbol-name) *resolution-table*)
                  (if present-p
                      sym
                      (call-next-method client input-stream :current
                                        (string-upcase symbol-name)
                                        internp)))
                (call-next-method client input-stream
                                  (if (and pkg (not (eq package-indicator :current)))
                                      (package-name pkg)
                                      package-indicator)
                                  (string-upcase symbol-name)
                                  internp)))
           ;; Dialect packages: run the resolver.
           (t (resolve-dialect-symbol package-indicator symbol-name internp pkg))))))))

;;; =============================================================
;;; 7. Readtable and reader macro
;;; =============================================================

(defun make-dialect-readtable ()
  "Return an Eclector readtable with :preserve case. The resolver performs all
   case conversion itself, so Eclector must not upcase tokens."
  (let ((rt (eclector.readtable:copy-readtable eclector.reader:*readtable*)))
    (setf (eclector.readtable:readtable-case rt) :preserve)
    rt))

(defvar *dialect-readtable* (make-dialect-readtable))

(defvar *preserve-readtable*
  (let ((rt (copy-readtable nil)))
    (setf (readtable-case rt) :preserve)
    rt))

(defmacro with-dialect-reader (&body body)
  "Evaluate BODY with Eclector reading under the dialect client and
   a :preserve readtable."
  `(let ((*readtable* *preserve-readtable*)
         (eclector.reader:*readtable* *dialect-readtable*)
         (eclector.reader:*client* *dialect-client*))
     ,@body))

;;; =============================================================
;;; 8. Entry points
;;; =============================================================

(defun read-from-string* (string &key (package *package*) (start 0) end (allow-trailing t)
                                      (eof-error-p nil) (eof-value nil))
  "Read a form from STRING using Eclector with dialect semantics.
   If ALLOW-TRAILING is NIL, signals an error if non-whitespace content
   remains after the first form.
   If EOF-ERROR-P is true, signals END-OF-FILE on empty input; otherwise
   returns EOF-VALUE (defaults to NIL, diverging from CL:READ-FROM-STRING which
   defaults eof-error-p to T).
   Note: Does not support a :PRESERVE-WHITESPACE argument; callers needing
   whitespace preservation should invoke ECLECTOR.READER:READ-FROM-STRING directly.
   Returns (values form position)."
  (with-dialect-reader
    (let ((*package* (find-package package)))
      (let (pos)
        (let ((form (with-input-from-string (s string :start start :end end :index pos)
                      (let ((res (eclector.reader:read s eof-error-p eof-value)))
                        (unless allow-trailing
                          (let ((eof (list :eof)))
                            (let ((extra (eclector.reader:read s nil eof)))
                              (unless (eq extra eof)
                                (error "Trailing content after form in read-from-string*: ~S" extra)))))
                        res))))
          (values form pos))))))

(defun eval* (form-or-string &key (package *package*))
  (let ((*package* (find-package package)))
    (eval (if (stringp form-or-string)
              (read-from-string* form-or-string)
              form-or-string))))

(defun read-dialect-file-forms (stream)
  "Read forms from STREAM under dialect reader, keeping *package* synchronized
   when top-level DEFPACKAGE / DEFPACKAGE* / IN-PACKAGE forms are read (including
   when wrapped in EVAL-WHEN (:COMPILE-TOPLEVEL ...)).
   Bodies of (EVAL-WHEN (:COMPILE-TOPLEVEL ...) ...) are evaluated here, at read
   time, so later forms read correctly; COMPILE-FILE* then compiles the same
   forms, so such bodies run at least twice (at read time and compile time, plus
   load/execution time if :LOAD-TOPLEVEL or :EXECUTE are specified).
   For example, (eval-when (:compile-toplevel) (defvar *x* (expensive-init)))
   runs expensive-init at read time and compile time. Keep them idempotent.
   :EXECUTE / EVAL situations are not evaluated here."
  (let ((eof (list :eof))
        (forms nil))
    (labels ((handle-toplevel-form (f)
               (when (consp f)
                 (let ((op (first f)))
                   (when (symbolp op)
                     (cond
                       ((member (symbol-name op) '("DEFPACKAGE" "DEFPACKAGE*") :test #'string-equal)
                        (eval f))
                       ((member (symbol-name op) '("IN-PACKAGE" "IN-PACKAGE*") :test #'string-equal)
                        (unless (and (consp (cdr f)) (null (cddr f)))
                          (error "Invalid ~A form ~S: expected exactly one package designator argument"
                                 (symbol-name op) f))
                        (let* ((pkg-desig (second f))
                               (pkg (and (or (symbolp pkg-desig) (stringp pkg-desig) (characterp pkg-desig))
                                         (find-package-case-insensitive pkg-desig))))
                          (if pkg
                              (setf *package* pkg)
                              (error "Package ~S not found during reading" pkg-desig))))
                       ((member (symbol-name op) '("EVAL-WHEN") :test #'string-equal)
                        (let ((situations (second f)))
                          ;; Only compile-time situations affect later reads;
                          ;; :execute/eval bodies run when the file is loaded.
                          (when (or (member :compile-toplevel situations)
                                    (member 'compile situations))
                            (dolist (body-form (cddr f))
                              (eval body-form)
                              (when (consp body-form)
                                (let ((b-op (first body-form)))
                                  (when (and (symbolp b-op)
                                             (member (symbol-name b-op) '("IN-PACKAGE" "IN-PACKAGE*")
                                                     :test #'string-equal))
                                    (handle-toplevel-form body-form))))))))))))))
      (with-dialect-reader
        (loop for form = (eclector.reader:read stream nil eof)
              until (eq form eof)
              do (push form forms)
                 (handle-toplevel-form form))))
    (nreverse forms)))

(defun compile-file* (pathname &rest args)
  "Read PATHNAME with Eclector, write the resolved forms to a temporary
   ANSI-readable file, and compile that with CL:COMPILE-FILE. The FASL
   is a normal ANSI FASL."
  (let* ((output-file (getf args :output-file (compile-file-pathname pathname)))
         (rest-args (let ((r (copy-list args)))
                      (remf r :output-file)
                      r))
         (forms (let ((*package* *package*))
                  (with-open-file (s pathname :direction :input)
                    (read-dialect-file-forms s)))))
    (uiop:with-temporary-file (:pathname tmp :direction :output
                               :keep t :type "lisp")
      (unwind-protect
           (progn
             (let ((empty-pkg (make-package (gensym "DIALECT-EMIT-") :use nil)))
               (unwind-protect
                    (with-open-file (out tmp :direction :output :if-exists :supersede)
                      (let ((*print-readably* t)
                            (*print-escape* t)
                            (*print-pretty* nil)
                            (*package* empty-pkg))
                        (dolist (form forms)
                          (cl:prin1 form out)
                          (terpri out))))
                 (delete-package empty-pkg)))
             (let ((*readtable* (copy-readtable nil)))
               (apply #'cl:compile-file tmp :output-file output-file rest-args)))
        (uiop:delete-file-if-exists tmp)))))

(defun load* (pathname &rest args)
  "Load a FASL normally, or read and evaluate a dialect source file.
   Like ANSI CL:LOAD, binds *package* and *readtable* dynamically so package
   changes inside the file do not leak into the caller's environment."
  (let* ((fasl-type (pathname-type (compile-file-pathname "dummy.lisp")))
         (is-fasl (and (pathname-type pathname)
                       (string-equal (pathname-type pathname) fasl-type))))
    (if is-fasl
        (apply #'cl:load pathname args)
        (let* ((*package* *package*)
               (*readtable* *readtable*)
               (forms (with-open-file (s pathname :direction :input)
                        (read-dialect-file-forms s))))
          (dolist (form forms)
            (eval form))))))

;;; =============================================================
;;; 9. Macro synthesis: DEFSTRUCT*
;;; =============================================================

(defparameter *supported-defstruct-options*
  '(:conc-name :constructor :predicate :copier :include
    :default-initargs :type :named :initial-offset
    :print-object :print-function)
  "Options supported by DEFSTRUCT*.")

(defun parse-defstruct-name-and-options (name-or-options)
  "Parse NAME-OR-OPTIONS into (values struct-name normalized-options).
   Signals a descriptive error listing *SUPPORTED-DEFSTRUCT-OPTIONS* if
   NAME-OR-OPTIONS or any option clause is malformed or unsupported."
  (cond
    ((and (symbolp name-or-options) (not (null name-or-options)))
     (values name-or-options nil))
    ((and (consp name-or-options)
          (symbolp (first name-or-options))
          (not (null (first name-or-options))))
     (let ((struct-name (first name-or-options))
           (raw-options (rest name-or-options))
           (normalized nil))
       (dolist (opt raw-options)
         (let* ((opt-head (if (consp opt) (first opt) opt))
                (matched (and (symbolp opt-head)
                              (find (symbol-name opt-head) *supported-defstruct-options*
                                    :key #'symbol-name :test #'string-equal))))
           (unless matched
             (error "Unsupported or malformed defstruct* option ~S in ~S. Supported options are: ~{~S~^, ~}."
                    opt name-or-options *supported-defstruct-options*))
           (when (and (eq matched :constructor)
                      (or (atom opt) (null (cdr opt))))
             (error "DEFSTRUCT*: (:constructor) needs a value; use (:constructor nil) for no constructor"))
           (push (if (consp opt)
                     (cons matched (rest opt))
                     (list matched))
                 normalized)))
       (values struct-name (nreverse normalized))))
    (t
     (error "Invalid defstruct* name-or-options ~S. Expected a symbol or (name &rest options) where supported options are: ~{~S~^, ~}."
            name-or-options *supported-defstruct-options*))))

(defun %forward-compiler-macro (dialect-fn generated-fn)
  "Return a compiler-macro function that rewrites calls to DIALECT-FN
   (both direct calls and FUNCALL #'DIALECT-FN) into calls to GENERATED-FN."
  (lambda (form env)
    (declare (ignore env))
    (if (and (consp form) (eq (first form) 'funcall))
        (if (and (consp (second form))
                 (eq (first (second form)) 'function)
                 (equal (second (second form)) dialect-fn))
            `(funcall #',generated-fn ,@(cddr form))
            form)
        (cons generated-fn (rest form)))))

(defun alias-generated (package dialect-name generated-name &optional (setf-p t))
  "If GENERATED-NAME exists in PACKAGE, forward compiler-macros for
   DIALECT-NAME (and `(setf ,DIALECT-NAME)` when SETF-P is true) to
   GENERATED-NAME at compile time, and bind fdefinitions once
   GENERATED-NAME is fbound.
   Does not intern DIALECT-NAME unless GENERATED-NAME exists.
   Returns (d fn sfn) when DIALECT-NAME is a distinct alias symbol, or NIL."
  (let ((g (find-symbol generated-name package)))
    (when g
      (let ((d (intern dialect-name package)))
        (unless (or (eq d g) (compiler-macro-function d))
          (setf (compiler-macro-function d) (%forward-compiler-macro d g)))
        (when setf-p
          (let ((sd `(setf ,d))
                (sg `(setf ,g)))
            (unless (or (eq d g) (compiler-macro-function sd))
              (setf (compiler-macro-function sd)
                    (%forward-compiler-macro sd sg)))))
        (when (fboundp g)
          (unless (fboundp d)
            (setf (fdefinition d) (fdefinition g)))
          (when (and setf-p
                     (fboundp `(setf ,g))
                     (not (fboundp `(setf ,d))))
            (setf (fdefinition `(setf ,d)) (fdefinition `(setf ,g)))))
        (unless (eq d g)
          (list d
                (and (fboundp d) (fdefinition d))
                (and setf-p (fboundp `(setf ,d)) (fdefinition `(setf ,d)))))))))

(defun struct-all-slot-names (struct-name fallback-slots)
  "Return a list of all slot name symbols (inherited and direct) for STRUCT-NAME,
   consulting SBCL's defstruct-description or typed-structure info when available."
  (let ((dd (or (sb-kernel:find-defstruct-description struct-name nil)
                (sb-int:info :typed-structure :info struct-name))))
    (if dd
        (mapcar #'sb-kernel:dsd-name (sb-kernel:dd-slots dd))
        (mapcar (lambda (s) (if (consp s) (first s) s)) fallback-slots))))

(defun %constructor-compiler-macro (raw-ctor slot-keywords)
  "Return a compiler-macro function that remaps constant keyword arguments
   at compile time to match SLOT-KEYWORDS and rewrites calls to RAW-CTOR."
  (lambda (form env)
    (declare (ignore env))
    (if (and (consp form) (eq (first form) 'funcall))
        form
        (let ((args (rest form)))
          (if (oddp (length args))
              form
              (let ((remapped nil)
                    (all-const t))
                (loop for (k v) on args by #'cddr
                      do (if (keywordp k)
                             (let ((matched (or (find (symbol-name k) slot-keywords
                                                      :key #'symbol-name
                                                      :test #'string-equal)
                                                k)))
                               (push matched remapped)
                               (push v remapped))
                             (progn
                               (setf all-const nil)
                               (return))))
                (if all-const
                    (cons raw-ctor (nreverse remapped))
                    form)))))))

(defun alias-constructor (package dialect-name generated-name slot-names &optional struct-name)
  "Create DIALECT-NAME constructor alias to GENERATED-NAME, remapping keyword
   arguments to match slot keywords case-insensitively. Installs a compiler macro
   when GENERATED-NAME exists so constant keyword calls bypass &rest remapping.
   Does not intern DIALECT-NAME unless GENERATED-NAME exists.
   Note: Captures GENERATED-NAME's fdefinition at alias time; re-evaluating
   DEFSTRUCT* re-links the wrapper, whereas manually redefining the raw
   GENERATED-NAME symbol alone does not."
  (let ((g (if (symbolp generated-name)
               generated-name
               (find-symbol generated-name package))))
    (when g
      (let* ((d (if (symbolp dialect-name)
                    dialect-name
                    (intern dialect-name package)))
             (all-slots (if struct-name
                            (struct-all-slot-names struct-name slot-names)
                            (mapcar (lambda (s) (if (consp s) (first s) s)) slot-names)))
             (slot-keywords (mapcar (lambda (s)
                                      (intern (symbol-name s) :keyword))
                                    all-slots)))
        (unless (or (eq d g) (compiler-macro-function d))
          (setf (compiler-macro-function d)
                (%constructor-compiler-macro g slot-keywords)))
        (when (fboundp g)
          (let ((fn (fdefinition g)))
            (setf (fdefinition d)
                  (lambda (&rest args)
                    (let ((remapped
                            (loop for (k v) on args by #'cddr
                                  for matched = (or (and (symbolp k)
                                                         (find (symbol-name k) slot-keywords
                                                               :key #'symbol-name
                                                               :test #'string-equal))
                                                    k)
                                  collect matched collect v)))
                      (apply fn remapped))))))
        (unless (eq d g)
          (list d (and (fboundp d) (fdefinition d)) nil))))))

(defun apply-default-initargs-to-slots (slots default-initargs)
  "Apply DEFAULT-INITARGS plist (:slot-key initform ...) to SLOTS that do not
   specify an explicit initform."
  (if (null default-initargs)
      slots
      (mapcar (lambda (slot)
                (let* ((slot-name (if (consp slot) (first slot) slot))
                       (has-initform (and (consp slot) (cdr slot)))
                       (default-entry
                         (loop for (k v) on default-initargs by #'cddr
                               when (and (symbolp k)
                                         (string-equal (symbol-name k) (symbol-name slot-name)))
                                 return (list t v))))
                  (cond
                    ((or has-initform (null default-entry)) slot)
                    ((consp slot) (list (first slot) (second default-entry)))
                    (t (list slot (second default-entry))))))
              slots)))

(defvar *struct-aliases* (make-hash-table :test 'equal)
  "Maps (package . struct-name) to the list of (dialect-sym fn setf-fn) tuples
   installed by %ALIAS-STRUCT, used to detect and remove stale aliases on redefinition.
   Entries for deleted packages are pruned on table updates.")

(defun prune-dead-package-struct-aliases (table)
  "Remove entries from struct aliases TABLE where the package has been deleted.
   Note: Relies on SBCL's behavior where (PACKAGE-NAME package) returns NIL
   for deleted packages. Implementations porting this function should check
   their respective deleted-package predicate or naming behavior."
  (let (dead-keys)
    (maphash (lambda (k v)
               (declare (ignore v))
               (when (and (consp k)
                          (packagep (car k))
                          (null (package-name (car k))))
                 (push k dead-keys)))
             table)
    (dolist (k dead-keys)
      (remhash k table))))

(defun %remove-stale-struct-alias (struct-name package entry)
  "Warn and remove stale alias ENTRY if its symbol still holds the recorded function."
  (destructuring-bind (sym fn sfn) entry
    (warn "Redefining DEFSTRUCT* ~S in ~A: removing stale alias ~S"
          struct-name (package-name package) sym)
    (when (and fn (fboundp sym) (eq (fdefinition sym) fn))
      (fmakunbound sym))
    (setf (compiler-macro-function sym) nil)
    (let ((setter `(setf ,sym)))
      (when (and sfn (fboundp setter) (eq (fdefinition setter) sfn))
        (fmakunbound setter))
      (setf (compiler-macro-function setter) nil))))

(defun %alias-struct (package struct-name conc-prefix effective-slots
                      default-ctor-p default-pred-p default-copier-p
                      &optional custom-kw-ctors)
  "Create dialect aliases for STRUCT-NAME's slot accessors and default
   constructor, predicate, and copier in PACKAGE. Removes stale aliases from a
   previous definition of STRUCT-NAME (with a warning) when slots or prefixes
   change."
  (let ((sn (symbol-name struct-name))
        (all-slots (struct-all-slot-names struct-name effective-slots))
        (entries nil))
    (flet ((record (entry)
             (when entry (push entry entries))))
      (dolist (slot all-slots)
        (let ((ss (string-downcase (string slot))))
          (record (alias-generated package
                                   (format nil "~a~a" conc-prefix ss)
                                   (format nil "~a~a" conc-prefix (string slot))))))
      (when default-ctor-p
        (record (alias-constructor package
                                   (format nil "make-~a" sn)
                                   (format nil "MAKE-~a" sn)
                                   all-slots)))
      (dolist (pair custom-kw-ctors)
        (record (alias-constructor package (car pair) (cdr pair) all-slots)))
      (when default-pred-p
        (record (alias-generated package
                                 (format nil "~a-p" sn)
                                 (format nil "~a-P" sn)
                                 nil)))
      (when default-copier-p
        (record (alias-generated package
                                 (format nil "copy-~a" sn)
                                 (format nil "COPY-~a" sn)
                                 nil))))
    (let* ((key (cons package struct-name))
           (new-syms (mapcar #'first entries))
           (old-entries (gethash key *struct-aliases*)))
      (dolist (old old-entries)
        (unless (member (first old) new-syms :test #'eq)
          (%remove-stale-struct-alias struct-name package old)))
      (with-table-update (table *struct-aliases*)
        (prune-dead-package-struct-aliases table)
        (setf (gethash key table) entries)))))

(defmacro defstruct* (name-or-options &rest slots)
  "Call CL:DEFSTRUCT, then alias its generated helpers under dialect names.
   Supports standard defstruct options including (:conc-name ...), (:constructor ...),
   (:predicate ...), (:copier ...), (:include ...), (:default-initargs ...),
   (:type ...), (:named), (:initial-offset ...), (:print-object ...), and (:print-function ...).
   Rejects bare (:constructor) or :constructor without arguments (use (:constructor nil)
   to suppress constructor generation or omit :constructor for the default make-<name>).
   Note on (:include ...): aliases for inherited slots are created from SBCL's
   defstruct-description via STRUCT-ALL-SLOT-NAMES. In cross-file compilation where
   the parent struct has not yet been loaded into the compile-time image, the
   :load-toplevel pass completes inherited-slot aliasing when the FASL loads.
   On redefinition of the same struct, stale distinct aliases from removed slots or
   changed prefixes are unbound with a warning (when they still point to the
   generated helper), while kept aliases and user-redefined functions are preserved.
   Redefinition aliasing is not thread-safe against concurrent callers."
  (multiple-value-bind (struct-name options)
      (parse-defstruct-name-and-options name-or-options)
    (let* ((pkg *package*)
           (sn (symbol-name struct-name))
           (conc-opt (assoc :conc-name options))
           (conc-prefix (cond
                          ((null conc-opt) (format nil "~a-" sn))
                          ((or (null (cdr conc-opt)) (null (second conc-opt))) "")
                          (t (string (second conc-opt)))))
           (default-initargs-opt (assoc :default-initargs options))
           (effective-slots (apply-default-initargs-to-slots slots (cdr default-initargs-opt)))
           (cl-options (remove :default-initargs options :key #'first))
           (ctor-opts (remove-if-not (lambda (o) (eq (first o) :constructor)) cl-options))
           (default-ctor-p (null ctor-opts))
           (pred-opt (assoc :predicate cl-options))
           (type-opt (assoc :type cl-options))
           (named-opt (assoc :named cl-options))
           (default-pred-p (and (or (null type-opt) named-opt)
                                (or (null pred-opt) (null (cdr pred-opt)))))
           (copier-opt (assoc :copier cl-options))
           (default-copier-p (or (null copier-opt) (null (cdr copier-opt))))
           (custom-kw-ctors nil)
           (rewritten-options
             (mapcar (lambda (o)
                       (cond
                         ((and (eq (first o) :named) (null (cdr o)))
                          :named)
                         ((and (eq (first o) :constructor)
                               (= (length o) 2)
                               (second o)
                               (symbolp (second o)))
                          (let ((raw-sym (gensym (format nil "RAW-~A-" (symbol-name (second o))))))
                            (push (cons (second o) raw-sym) custom-kw-ctors)
                            (list :constructor raw-sym)))
                         (t o)))
                     cl-options))
           (cl-name-or-options (if rewritten-options
                                   (cons struct-name rewritten-options)
                                   struct-name)))
      (setf custom-kw-ctors (nreverse custom-kw-ctors))
      `(progn
         (cl:defstruct ,cl-name-or-options ,@effective-slots)
         (eval-when (:compile-toplevel :load-toplevel :execute)
           (%alias-struct ',pkg ',struct-name ,conc-prefix ',effective-slots
                          ,default-ctor-p ,default-pred-p ,default-copier-p
                          ',custom-kw-ctors))))))

;; Route lowercase "defstruct", "defstruct*", "defpackage*", and "in-package*" through the resolution table.
(register-resolution "defstruct" 'lisp-case:defstruct*)
(register-resolution "defstruct*" 'lisp-case:defstruct*)
(register-resolution "defpackage*" 'lisp-case:defpackage*)
(register-resolution "in-package*" 'lisp-case:in-package*)

;;; =============================================================
;;; 10. Printer
;;; =============================================================

(defun print-dialect-symbol (symbol stream)
  "Print SYMBOL so that reading it back under the dialect reader
   yields the same symbol."
  (print-dialect-symbol-full symbol (symbol-package symbol) stream))

;;; =============================================================
;;; 11. REPL Integration
;;; =============================================================

(defun repl (&key (in *standard-input*) (out *standard-output*) (install-printer t))
  "Run an interactive read-eval-print loop using the lisp-case dialect reader.
   Restores prior *package*, *readtable*, and printer patch state on exit."
  (let ((was-patched (and (fboundp 'sb-impl::output-symbol)
                          (fboundp 'lisp-case-output-symbol)
                          (eq (fdefinition 'sb-impl::output-symbol)
                              #'lisp-case-output-symbol)))
        (*package* *package*)
        (*readtable* *readtable*)
        (eof (list :eof)))
    (unwind-protect
         (progn
           (when (and install-printer (not was-patched))
             (install-printer-patch))
           (format out "~&;;; lisp-case REPL (package: ~A, case-mode: ~S)~%"
                   (package-name *package*)
                   (package-case-mode *package*))
           (force-output out)
           (with-dialect-reader
             (loop
               (format out "~&~A[~(~A~)]> "
                       (package-name *package*)
                       (package-case-mode *package*))
               (force-output out)
               (multiple-value-bind (form read-ok)
                   (handler-case
                       (values (eclector.reader:read in nil eof) t)
                     (error (e)
                       (format out "~&Reader error: ~A~%" e)
                       (force-output out)
                       (when (listen in)
                         (clear-input in))
                       (values nil nil)))
                 (when read-ok
                   (when (eq form eof)
                     (terpri out)
                     (force-output out)
                     (return nil))
                   (handler-case
                       (let ((results (multiple-value-list (eval form))))
                         (let ((*print-length* nil)
                               (*print-level* nil))
                           (dolist (val results)
                             (prin1 val out)
                             (terpri out)))
                         (force-output out))
                     (error (e)
                       (format out "~&Evaluation error: ~A~%" e)
                       (force-output out))))))))
      (when (and install-printer (not was-patched))
        (uninstall-printer-patch)))))

(defun install-simple-mode (&optional (readtable *readtable*))
  "The 'CL3 trick': set READTABLE-CASE of READTABLE (default *READTABLE*) to :INVERT.
   Provides one-line case sensitivity without per-package policy, compatibility
   package resolution, or DEFSTRUCT* helper aliasing."
  (setf (readtable-case readtable) :invert)
  readtable)

(defvar *repl-patch-installed* nil
  "T when INSTALL-REPL-PATCH has installed the dialect reader hook.")

(defvar *original-repl-read-form-fun*
  (if (boundp '*original-repl-read-form-fun*)
      *original-repl-read-form-fun*
      (if (boundp 'sb-int:*repl-read-form-fun*)
          sb-int:*repl-read-form-fun*
          nil)))

(defvar *repl-read-function* nil
  "NIL, or a function of one argument, the input stream, that reads one form
   for the REPL patch in place of the plain dialect reader.  A dialect on
   top of this one, such as Emacs Lisp with its own reader macros, sets it.")

(defun repl-read (in)
  "Read one form from IN for the REPL: with *REPL-READ-FUNCTION* if set,
   otherwise with the dialect reader."
  (if *repl-read-function*
      (funcall *repl-read-function* in)
      (with-dialect-reader
        (eclector.reader:read in t nil))))

(defun install-repl-patch ()
  "Optional, unofficial SBCL-only hook that configures SB-INT:*REPL-READ-FORM-FUN*
   to read forms using WITH-DIALECT-READER. Signals END-OF-FILE on EOF.
   Preserves SB-ACLREPL / SB-REPL command dispatch (e.g. :q, :cd, :ls) if active.
   May change across SBCL versions."
  (unless (boundp 'sb-int:*repl-read-form-fun*)
    (error "SBCL REPL internal sb-int:*repl-read-form-fun* is not bound in this image"))
  (unless *repl-patch-installed*
    (unless sb-int:*repl-read-form-fun*
      (error "Cannot install REPL patch: sb-int:*repl-read-form-fun* is NIL and cannot be restored later"))
    (setf *original-repl-read-form-fun* sb-int:*repl-read-form-fun*)
    (setf *repl-patch-installed* t))
  (setf sb-int:*repl-read-form-fun*
        (lambda (in out)
          (let ((aclrepl-pkg (find-package :sb-aclrepl)))
            (if aclrepl-pkg
                (let ((peek-sym (find-symbol "PEEK-CHAR-NON-WHITESPACE" aclrepl-pkg))
                      (cmd-char-sym (find-symbol "*COMMAND-CHAR*" aclrepl-pkg))
                      (dispatch-sym (find-symbol "DISPATCH-COMMAND-LINE" aclrepl-pkg))
                      (process-sym (find-symbol "PROCESS-CMD" aclrepl-pkg)))
                  (loop
                    (let ((next-char (and peek-sym (funcall peek-sym in))))
                      (cond
                        ((and cmd-char-sym (boundp cmd-char-sym) (eql next-char (symbol-value cmd-char-sym)))
                         (let ((user-cmd (funcall dispatch-sym in)))
                           (funcall process-sym user-cmd)
                           (when (boundp 'sb-int:*repl-prompt-fun*)
                             (funcall sb-int:*repl-prompt-fun* out)
                             (force-output out))))
                        ((eql next-char #\newline)
                         (read-char in)
                         (when (boundp 'sb-int:*repl-prompt-fun*)
                           (funcall sb-int:*repl-prompt-fun* out)
                           (force-output out)))
                        (t
                         (return (repl-read in)))))))
                (repl-read in)))))
  t)

(defun uninstall-repl-patch ()
  "Restore SBCL's original SB-INT:*REPL-READ-FORM-FUN* if previously installed."
  (when *repl-patch-installed*
    (when (boundp 'sb-int:*repl-read-form-fun*)
      (setf sb-int:*repl-read-form-fun* *original-repl-read-form-fun*))
    (setf *repl-patch-installed* nil))
  t)
