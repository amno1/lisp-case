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
      "Home of the standard LOOP keywords that COMMON-LISP does not have.")

(defpackage :lisp-case.raw-constructors
  (:use))

(setf (documentation (find-package :lisp-case.raw-constructors) t)
      "Home of the raw keyword constructors that DEFSTRUCT* generates.")

(in-package :lisp-case)

;;; =============================================================
;;; 1. Per-package case mode
;;; =============================================================

;;; All three global tables (*package-case-modes*, *resolution-table*,
;;; *struct-aliases*) are copy-on-write: readers do an unsynchronized GETHASH
;;; on whatever table the variable holds; writers copy under *TABLE-LOCK* and
;;; swap. (A :SYNCHRONIZED table takes a mutex on every read.)
(defvar *table-lock* (sb-thread:make-mutex :name "lisp-case tables")
  "Held while one of the copy-on-write tables is replaced.")

(defvar *bypass-printer-patch* nil
  "When true, LISP-CASE-OUTPUT-SYMBOL delegates directly to SBCL's stock
   printer. Used by COMPILE-FILE* when emitting ANSI-readable temporary files.")

(defparameter *keyword-package* (find-package :keyword)
  "The KEYWORD package, looked up once.")

(defvar *package-case-modes* (make-hash-table :test 'eq)
  "Maps a package to its case mode, :LEGACY or :DIALECT. A package that is not
   in the table is :LEGACY.")

(declaim (inline case-mode))
(defun case-mode (package)
  "Return the case mode of PACKAGE. It is :LEGACY if no mode was set, and also
   if PACKAGE is NIL."
  (gethash package *package-case-modes* :legacy))

(defun copy-table (table)
  "Return a copy of the hash table TABLE."
  (let ((new (make-hash-table :test (hash-table-test table)
                              :size (max 16 (hash-table-count table)))))
    (maphash (lambda (k v) (setf (gethash k new) v)) table)
    new))

(defmacro with-table-update ((var place) &body body)
  "Run BODY with VAR bound to a private copy of the table in PLACE, then store
   the copy in PLACE. Return the values of BODY."
  `(sb-thread:with-recursive-lock (*table-lock*)
     (let ((,var (copy-table ,place)))
       (multiple-value-prog1 (progn ,@body)
         (setf ,place ,var)))))

(declaim (inline scan-symbol-case))
(defun scan-symbol-case (string)
  "Return (values has-upper has-lower) in a single pass over STRING."
  (declare (type string string))
  (let ((has-upper nil)
        (has-lower nil))
    (macrolet ((scan-body (accessor)
                 `(dotimes (i (length string))
                    (let* ((c (,accessor string i))
                           (code (char-code c)))
                      (cond
                        ((< code 128)
                         (cond ((<= 65 code 90) (setf has-upper t))
                               ((<= 97 code 122) (setf has-lower t))))
                        ((upper-case-p c) (setf has-upper t))
                        ((lower-case-p c) (setf has-lower t))))
                    (when (and has-upper has-lower)
                      (return)))))
      (if (simple-string-p string)
          (let ((string string))
            (declare (type simple-string string))
            (scan-body schar))
          (scan-body char)))
    (values has-upper has-lower)))

(defun find-package-case-insensitive (package-indicator)
  "Find a package by PACKAGE-INDICATOR trying exact match, string-upcase,
   and case-insensitive match against package names and nicknames."
  (cond
    ((packagep package-indicator) package-indicator)
    ((null package-indicator) nil)
    ((or (symbolp package-indicator)
         (stringp package-indicator)
         (characterp package-indicator))
     (let ((name (string package-indicator)))
       (or (find-package name)
           (multiple-value-bind (has-upper has-lower) (scan-symbol-case name)
             (declare (ignore has-upper))
             (when has-lower
               (find-package (string-upcase name))))
           (dolist (pkg (list-all-packages))
             (when (or (string-equal name (package-name pkg))
                       (member name (package-nicknames pkg)
                               :test #'string-equal))
               (return pkg))))))
    (t nil)))

(defun require-package (package-indicator)
  "Resolve PACKAGE-INDICATOR case-insensitively or signal an error."
  (or (find-package-case-insensitive package-indicator)
      (error "No package named ~S" package-indicator)))

(defun package-case-mode (package)
  "Return the case mode, :LEGACY or :DIALECT, of the package that the designator
   PACKAGE names. It is :LEGACY if there is no such package."
  (case-mode (find-package-case-insensitive package)))

(defun prune-dead-package-modes (table)
  "Remove entries from TABLE whose key is a deleted package."
  (maphash (lambda (pkg mode)
             (declare (ignore mode))
             (when (and (packagep pkg) (null (package-name pkg)))
               ;; The standard allows removing the current entry.
               (remhash pkg table)))
           table))

(defun (setf package-case-mode) (mode package)
  "Set the case mode of the package that the designator PACKAGE names to MODE,
   which is :LEGACY or :DIALECT."
  (check-type mode (member :legacy :dialect))
  (let ((pkg (require-package package)))
    (with-table-update (table *package-case-modes*)
      (prune-dead-package-modes table)
      (setf (gethash pkg table) mode))))

(defun defpackage-case-mode (clause)
  "Return the case mode that CLAUSE asks for. CLAUSE is the (:CASE-MODE mode)
   option of DEFPACKAGE*, or NIL, which means :LEGACY."
  (cond ((null clause) :legacy)
        ((or (null (cdr clause)) (cddr clause))
         (error "DEFPACKAGE*: (:case-mode) requires a single value (:legacy or ~
                 :dialect), got ~S"
                clause))
        ((not (member (second clause) '(:legacy :dialect)))
         (error "DEFPACKAGE*: :case-mode must be :legacy or :dialect, got ~S"
                (second clause)))
        (t (second clause))))

(defmacro defpackage* (name &body options)
  "Like CL:DEFPACKAGE for the package NAME, but OPTIONS may also hold
   (:case-mode :legacy | :dialect). :LEGACY is the default."
  ;; Designed for SBCL, where CL:DEFPACKAGE creates the package at compile time.
  (let ((mode (defpackage-case-mode (assoc :case-mode options)))
        (cl-options (remove :case-mode options :key #'car)))
    `(progn
       (cl:defpackage ,name ,@cl-options)
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (setf (package-case-mode ',name) ,mode)))))

(defmacro in-package* (name)
  "Like CL:IN-PACKAGE, but NAME may differ in case from the package's name."
  (let ((pkg (find-package-case-insensitive name)))
    `(cl:in-package ,(if pkg (package-name pkg) name))))

;;; =============================================================
;;; 2. Resolution table: lowercase token -> symbol
;;; =============================================================

(defvar *resolution-table* (make-hash-table :test 'equal)
  "Maps a lowercase name to the symbol that a :DIALECT package reads for it.")

(defun register-resolution (lower-name symbol)
  "Make the lowercase name LOWER-NAME read as SYMBOL in :DIALECT packages."
  (with-table-update (table *resolution-table*)
    (setf (gethash lower-name table) symbol)))

(defun register-compatibility-package (package-designator)
  "Make PACKAGE's external symbols reachable by lowercase spelling."
  (let ((pkg (require-package package-designator)))
    (with-table-update (table *resolution-table*)
      (do-external-symbols (s pkg)
        (let* ((key (string-downcase (symbol-name s)))
               (existing (gethash key table)))
          (cond
            ((or (null existing) (eq existing s))
             (setf (gethash key table) s))
            (t
             (warn "Symbol conflict registering ~A: key '~A' already resolves ~
                    to ~S, ignoring ~S"
                   package-designator key existing s))))))))

(defun unregister-compatibility-package (package-designator)
  "Remove the entries of *RESOLUTION-TABLE* that resolve to external symbols of
   the package PACKAGE-DESIGNATOR."
  (let ((pkg (find-package-case-insensitive package-designator)))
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

;; Seed the standard LOOP keywords. Those that COMMON-LISP does not have go in
;; a package of their own, so that COMMON-LISP is left alone.
(with-table-update (table *resolution-table*)
  (dolist (name '("for" "in" "on" "do" "doing" "collect" "collecting" "append"
                  "appending" "nconc" "nconcing" "count" "counting" "sum"
                  "summing" "maximize" "maximizing" "minimize" "minimizing"
                  "into" "when" "unless" "if" "then" "else" "end" "it" "and"
                  "or" "return" "finally" "initially" "while" "until" "always"
                  "never" "thereis" "repeat" "across" "being" "each" "the" "as"
                  "with" "by" "from" "upfrom" "downfrom" "to" "upto" "downto"
                  "below" "above" "named" "of-type"
                  "hash-key" "hash-keys" "hash-value" "hash-values" "of" "using"
                  "symbol" "symbols" "present-symbol" "present-symbols"
                  "external-symbol" "external-symbols"))
    (let ((sym (or (find-symbol (string-upcase name) :common-lisp)
                   (intern (string-upcase name) :lisp-case.loop-keywords))))
      (setf (gethash name table) sym))))

;;; =============================================================
;;; 3. Eclector client and escape capture
;;; =============================================================

(defclass dialect-client () ()
  (:documentation "The Eclector client of the dialect reader."))

(defun make-dialect-client ()
  "Return a fresh DIALECT-CLIENT instance."
  (make-instance 'dialect-client))

(defvar *dialect-client* (make-dialect-client)
  "The client that the dialect reader reads with.")

(defvar *current-token* nil
  "Bound during INTERPRET-TOKEN to the raw token string, used to compute the
   offset of the symbol name within package-qualified tokens.")

(defvar *current-escape-ranges* nil
  "Bound during INTERPRET-TOKEN to carry ESCAPE-RANGES into INTERPRET-SYMBOL.
   NIL means the token was unescaped; a non-NIL list of (start . end)
   ranges means at least part of the token was escaped.")

(defmethod eclector.reader:interpret-token :around
    ((client dialect-client) input-stream token escape-ranges)
  (let ((*current-token* token)
        (*current-escape-ranges* escape-ranges))
    (call-next-method)))

;; Backquote and comma are read into SBCL's own forms. Eclector's default
;; forms name symbols in ECLECTOR.READER, so a fasl compiled from them needed
;; Eclector to be loaded before it could load.
(defmethod eclector.reader:wrap-in-quasiquote ((client dialect-client) form)
  (list 'sb-int:quasiquote form))

(defmethod eclector.reader:wrap-in-unquote ((client dialect-client) form)
  (sb-int:unquote form))

(defmethod eclector.reader:wrap-in-unquote-splicing
    ((client dialect-client) form)
  ;; 2 is SBCL's comma kind for ,@. ,. is read the same way, which is allowed
  ;; because ,. only permits destructive splicing and does not require it.
  (sb-int:unquote form 2))

;;; =============================================================
;;; 4. Helpers
;;; =============================================================

(defun char-escaped-p (index ranges)
  "True if the character at INDEX is in one of RANGES, a list of (start . end)
   pairs."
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

;; Escape ranges are indices into the whole token. INTERPRET-SYMBOL receives
;; only the symbol-name part, so the ranges are shifted by the prefix length.
(declaim (inline symbol-name-offset))
(defun symbol-name-offset (package-indicator symbol-name)
  "Return the index in *CURRENT-TOKEN* at which SYMBOL-NAME starts.
   PACKAGE-INDICATOR is the package part of the token."
  (cond ((or (null package-indicator) (eq package-indicator :current)) 0)
        ((eq package-indicator :keyword) 1)
        ((stringp *current-token*)
         (max 0 (- (length *current-token*) (length symbol-name))))
        (t 0)))

(declaim (inline shift-escape-range))
(defun shift-escape-range (range offset length)
  "Return RANGE, a (start . end) pair of token indices, as indices into a symbol
   name of LENGTH characters that starts at OFFSET, or NIL if it is outside."
  (declare (type sb-int:index offset)
           (type sb-int:index length))
  (let ((start (- (the sb-int:index (car range)) offset))
        (end (- (the sb-int:index (cdr range)) offset)))
    (if (= start end)
        ;; A zero-length range, as in c||ar, is kept if it is inside the name.
        (and (<= 0 start length)
             (cons start start))
        (let ((low (max 0 start))
              (high (min length end)))
          (and (< low high)
               (cons low high))))))

(defun symbol-escape-ranges (package-indicator symbol-name)
  "Return the parts of *CURRENT-ESCAPE-RANGES* that fall inside SYMBOL-NAME, as
   (start . end) pairs relative to SYMBOL-NAME. PACKAGE-INDICATOR is the package
   part of the token."
  (when *current-escape-ranges*
    (loop with offset = (symbol-name-offset package-indicator symbol-name)
          with length = (length symbol-name)
          with inside = '()
          for range in *current-escape-ranges*
          for shifted = (shift-escape-range range offset length)
          when shifted
            do (push shifted inside)
          finally (return (nreverse inside)))))

;;; =============================================================
;;; 5. Dialect resolver
;;; =============================================================

(defun indicator-package (package-indicator)
  "The package PACKAGE-INDICATOR designates, or NIL if there is none."
  (cond ((eq package-indicator :current) *package*)
        ((eq package-indicator :keyword) *keyword-package*)
        ((null package-indicator) nil)
        (t (find-package-case-insensitive package-indicator))))

(declaim (inline legacy-upcase-symbol))
(defun legacy-upcase-symbol (symbol-name has-lower package)
  "Return the symbol and status that the upcased SYMBOL-NAME finds in PACKAGE,
   if that symbol's package is :LEGACY, and NIL and NIL otherwise. HAS-LOWER is
   true if SYMBOL-NAME has lowercase letters."
  (multiple-value-bind (symbol status)
      (if has-lower
          (find-symbol (string-upcase symbol-name) package)
          (values nil nil))
    (if (and status (eq (case-mode (symbol-package symbol)) :legacy))
        (values symbol status)
        (values nil nil))))

(defun not-external-error (symbol package)
  "Signal that SYMBOL is not external in PACKAGE."
  (error "Symbol ~S is not external in ~A" symbol package))

(defun not-found-error (symbol-name package)
  "Signal that PACKAGE has no symbol named SYMBOL-NAME."
  (error "Symbol ~A not found in ~A" symbol-name package))

(declaim (inline resolve-qualified))
(defun resolve-qualified (symbol-name package internp has-lower)
  "Resolve SYMBOL-NAME, which has no uppercase letters and was written with a
   prefix for PACKAGE. INTERNP is false for a single colon, which only reaches
   external symbols. HAS-LOWER is true if SYMBOL-NAME has lowercase letters."
  (multiple-value-bind (symbol status) (find-symbol symbol-name package)
    (cond ((eq status :external) symbol)
          (status (if internp symbol (not-external-error symbol package)))
          (t (multiple-value-bind (upcased upcased-status)
                 (legacy-upcase-symbol symbol-name has-lower package)
               (cond (upcased-status
                      (if (or internp (eq upcased-status :external))
                          upcased
                          (not-external-error upcased package)))
                     (internp (intern symbol-name package))
                     (t (not-found-error symbol-name package))))))))

(declaim (inline resolve-unqualified))
(defun resolve-unqualified (symbol-name package internp has-lower)
  "Resolve SYMBOL-NAME, which has no uppercase letters and no package prefix,
   in the current package PACKAGE. If INTERNP is true the symbol may be
   interned. HAS-LOWER is true if SYMBOL-NAME has lowercase letters."
  ;; With INTERNP true, FIND-SYMBOL has already missed in the caller.
  (multiple-value-bind (symbol status)
      (if internp
          (values nil nil)
          (find-symbol symbol-name package))
    (unless status
      (multiple-value-setq (symbol status)
        (gethash symbol-name *resolution-table*)))
    (unless status
      (multiple-value-setq (symbol status)
        (legacy-upcase-symbol symbol-name has-lower package)))
    (cond (status symbol)
          (internp (intern symbol-name package))
          (t (not-found-error symbol-name package)))))

(declaim (inline resolve-external))
(defun resolve-external (symbol-name package)
  "Return the external symbol of PACKAGE named SYMBOL-NAME."
  (multiple-value-bind (symbol status) (find-symbol symbol-name package)
    (cond ((eq status :external) symbol)
          (status (not-external-error symbol package))
          (t (not-found-error symbol-name package)))))

(defun resolve-dialect-symbol (package-indicator symbol-name internp
                               &optional resolved-package)
  "Return the symbol that a token stands for when it is read in a :DIALECT
   package. PACKAGE-INDICATOR is the package part of the token, SYMBOL-NAME is
   the name as written, and INTERNP is true if the symbol may be interned.
   RESOLVED-PACKAGE, if given, is the package PACKAGE-INDICATOR designates."
  (let ((explicitp (not (or (null package-indicator)
                            (eq package-indicator :current))))
        (package (or resolved-package
                     (indicator-package package-indicator)
                     (error "No package named ~A" package-indicator))))
    ;; Fast path: an unqualified token that already names a symbol in PACKAGE
    ;; needs neither a case scan nor a table lookup.
    (when (and (not explicitp) internp)
      (multiple-value-bind (symbol status) (find-symbol symbol-name package)
        (when status
          (return-from resolve-dialect-symbol symbol))))
    (multiple-value-bind (has-upper has-lower) (scan-symbol-case symbol-name)
      (cond
        ;; A name with uppercase letters is taken exactly as written.
        ((and has-upper internp) (intern symbol-name package))
        (has-upper (resolve-external symbol-name package))
        (explicitp
         (resolve-qualified symbol-name package internp has-lower))
        (t (resolve-unqualified symbol-name package internp has-lower))))))

;;; =============================================================
;;; 6. INTERPRET-SYMBOL: the resolver method
;;; =============================================================

(defun upcase-unescaped (symbol-name sym-ranges)
  "Upcase SYMBOL-NAME except for characters covered by SYM-RANGES."
  (if sym-ranges
      (apply-case-to-unescaped symbol-name sym-ranges #'char-upcase)
      (multiple-value-bind (has-upper has-lower) (scan-symbol-case symbol-name)
        (declare (ignore has-upper))
        (if has-lower (string-upcase symbol-name) symbol-name))))

(declaim (inline name-escape-ranges))
(defun name-escape-ranges (package-indicator symbol-name)
  "Return the escaped ranges of SYMBOL-NAME, or NIL if it has none.
   PACKAGE-INDICATOR is the package part of the token."
  ;; Most tokens have no escapes, so this is tested before doing any work.
  (and *current-escape-ranges*
       (symbol-escape-ranges package-indicator symbol-name)))

(declaim (inline dialect-keyword))
(defun dialect-keyword (name)
  "Return the keyword for NAME, an unescaped name read in a dialect package."
  ;; A lowercase name such as test also matches an existing :TEST, so keyword
  ;; arguments of standard and legacy code keep working.
  (multiple-value-bind (has-upper has-lower) (scan-symbol-case name)
    (or (and (not has-upper)
             (or (find-symbol name *keyword-package*)
                 (and has-lower
                      (find-symbol (string-upcase name) *keyword-package*))))
        (intern name *keyword-package*))))

(declaim (inline read-keyword))
(defun read-keyword (name ranges)
  "Return the keyword for NAME. RANGES are the escaped parts of NAME."
  ;; The case mode of the current package decides how a keyword is read.
  (cond ((not (eq (case-mode *package*) :dialect))
         (intern (upcase-unescaped name ranges) *keyword-package*))
        (ranges
         (intern name *keyword-package*))
        (t
         (dialect-keyword name))))

(declaim (inline bootstrap-symbol))
(defun bootstrap-symbol (package-indicator symbol-name ranges)
  "Look up DEFPACKAGE* or IN-PACKAGE*, written unqualified and unescaped.
   PACKAGE-INDICATOR, SYMBOL-NAME and RANGES describe the token. Return the
   symbol and true, or NIL and NIL for any other token."
  ;; These two have to work in a legacy package such as CL-USER. Both names
  ;; contain a star, so looking for it first keeps other tokens cheap.
  (if (and (null ranges)
           (eq package-indicator :current)
           (find #\* symbol-name)
           (member symbol-name '("defpackage*" "in-package*")
                   :test #'string-equal))
      (gethash (string-downcase symbol-name) *resolution-table*)
      (values nil nil)))

(declaim (inline canonical-indicator))
(defun canonical-indicator (package package-indicator)
  "Return the package to hand to Eclector for a token. That is the real name of
   PACKAGE if the token has a package prefix, else PACKAGE-INDICATOR."
  (if (and package (not (eq package-indicator :current)))
      (package-name package)
      package-indicator))

(defmethod eclector.reader:interpret-symbol
    ((client dialect-client) input-stream package-indicator symbol-name internp)
  "Return the symbol that a token stands for. PACKAGE-INDICATOR is its package
   part, SYMBOL-NAME its name part, and INTERNP allows interning."
  (flet ((eclector-symbol (indicator name)
           ;; Eclector's own method finds or interns NAME exactly as given.
           (call-next-method client input-stream indicator name internp)))
    (cond
      ;; An uninterned symbol such as #:foo. The #: reader macro set up by
      ;; MAKE-DIALECT-READTABLE has already converted its case.
      ((null package-indicator)
       (make-symbol symbol-name))
      ((eq package-indicator :keyword)
       (read-keyword symbol-name
                     (name-escape-ranges package-indicator symbol-name)))
      (t
       (let* ((ranges (name-escape-ranges package-indicator symbol-name))
              (package (indicator-package package-indicator))
              (target (canonical-indicator package package-indicator)))
         (cond
           ;; Legacy package: upcase what was not escaped, as CL does.
           ((eq (case-mode package) :legacy)
            (multiple-value-bind (symbol presentp)
                (bootstrap-symbol package-indicator symbol-name ranges)
              (if presentp
                  symbol
                  (eclector-symbol target
                                   (upcase-unescaped symbol-name ranges)))))
           ;; Dialect package: an escaped name is taken as it is written.
           (ranges
            (eclector-symbol target symbol-name))
           (t
            (resolve-dialect-symbol
             package-indicator symbol-name internp package))))))))

;;; =============================================================
;;; 7. Readtable and reader macro
;;; =============================================================

(defun make-dialect-readtable ()
  "Return an Eclector readtable with :preserve case. The resolver performs all
   case conversion itself, so Eclector must not upcase tokens."
  (let* ((rt (eclector.readtable:copy-readtable eclector.reader:*readtable*))
         (upcasing-rt (eclector.readtable:copy-readtable rt))
         (orig-sharpsign-colon
           (eclector.readtable:get-dispatch-macro-character rt #\# #\:)))
    (setf (eclector.readtable:readtable-case upcasing-rt) :upcase)
    (setf (eclector.readtable:readtable-case rt) :preserve)
    ;; #: in :legacy packages: let Eclector upcase the token (escape-aware).
    (when orig-sharpsign-colon
      (eclector.readtable:set-dispatch-macro-character
       rt #\# #\:
       (lambda (stream sub-char arg)
         (let ((eclector.reader:*readtable*
                 (if (eq (case-mode *package*) :legacy)
                     upcasing-rt
                     eclector.reader:*readtable*)))
           (funcall orig-sharpsign-colon stream sub-char arg)))))
    rt))

(defvar *dialect-readtable* (make-dialect-readtable)
  "The Eclector readtable that the dialect reader reads with.")

(defmacro with-dialect-reader (&body body)
  "Evaluate BODY with Eclector reading under the dialect client and a :preserve
   Eclector readtable. CL:*READTABLE* is left untouched, so wrap only the
   reading call, not evaluation or printing."
  `(let ((eclector.reader:*readtable* *dialect-readtable*)
         (eclector.reader:*client* *dialect-client*))
     ,@body))

;;; =============================================================
;;; 8. Entry points
;;; =============================================================

(defun read-from-string* (string &key (package *package*) (start 0) end
                                   (allow-trailing t)
                                   (eof-error-p nil) (eof-value nil))
  "Read a form from STRING using Eclector with dialect semantics.
   If ALLOW-TRAILING is NIL, signals an error if non-whitespace content
   remains after the first form.
   If EOF-ERROR-P is true, signals END-OF-FILE on empty input; otherwise
   returns EOF-VALUE (defaults to NIL, diverging from CL:READ-FROM-STRING which
   defaults eof-error-p to T).
   Note: Does not support a :PRESERVE-WHITESPACE argument; callers needing
   whitespace preservation should invoke ECLECTOR.READER:READ-FROM-STRING
   directly.
   Returns (values form position)."
  (with-dialect-reader
    (let ((*package* (require-package package))
          (pos nil))
      (values
       ;; WITH-INPUT-FROM-STRING sets POS when it exits, and the arguments of
       ;; VALUES are evaluated left to right, so POS is set when it is read.
       (with-input-from-string
           (s string :start start :end end :index pos)
         (let ((res (eclector.reader:read s eof-error-p eof-value)))
           (unless allow-trailing
             (let* ((eof (list :eof))
                    (extra (eclector.reader:read s nil eof)))
               (unless (eq extra eof)
                 (error "Trailing content after form in read-from-string*: ~S"
                        extra))))
           res))
       pos))))

(defun eval* (form-or-string &key (package *package*))
  "Evaluate FORM-OR-STRING with PACKAGE as *PACKAGE*. A string is first read as
   one dialect form."
  (let ((*package* (require-package package)))
    (eval (if (stringp form-or-string)
              (read-from-string* form-or-string)
              form-or-string))))

(defun normalize-in-package-form (form)
  "Validate FORM, a top-level IN-PACKAGE or IN-PACKAGE* form. Return the form to
   use and the package it names. In a CL:IN-PACKAGE form, a designator that
   CL:FIND-PACKAGE would not resolve is replaced by the package's name."
  (unless (and (consp (cdr form)) (null (cddr form)))
    (error "Invalid ~A form ~S: expected exactly one package designator ~
            argument"
           (symbol-name (first form)) form))
  (let* ((op (first form))
         (pkg-desig (second form))
         (pkg (and (or (symbolp pkg-desig)
                       (stringp pkg-desig)
                       (characterp pkg-desig))
                   (find-package-case-insensitive pkg-desig))))
    (unless pkg
      (error "Package ~S not found during reading" pkg-desig))
    (values (if (and (eq op 'cl:in-package) (not (find-package pkg-desig)))
                (list 'cl:in-package (package-name pkg))
                form)
            pkg)))

(defun in-package-form-p (form)
  "True if FORM is an IN-PACKAGE or IN-PACKAGE* form."
  (and (consp form)
       (member (first form) '(cl:in-package lisp-case:in-package*))
       t))

(defun read-time-in-package (form)
  "Make the package named by the IN-PACKAGE form FORM current, so that later
   forms are read in it. Return the form to compile in place of FORM."
  (multiple-value-bind (normalized package) (normalize-in-package-form form)
    (setf *package* package)
    normalized))

(defun read-time-body-form (form)
  "Apply FORM, from the body of a compile-time EVAL-WHEN, while reading.
   Return the form to compile in place of FORM."
  (cond ((in-package-form-p form) (read-time-in-package form))
        (t (eval form) form)))

(defun read-time-eval-when (form)
  "Apply the EVAL-WHEN form FORM while reading, if its situations include
   compile time. Return the form to compile in place of FORM."
  (let ((situations (second form)))
    ;; :EXECUTE and EVAL bodies only run when the file is loaded.
    (if (or (member :compile-toplevel situations)
            (member 'compile situations))
        (let ((body (mapcar #'read-time-body-form (cddr form))))
          ;; Keep FORM itself unless an IN-PACKAGE in it was rewritten.
          (if (every #'eq body (cddr form))
              form
              (list* (first form) situations body)))
        form)))

(defun read-time-toplevel (form)
  "Apply what the top-level FORM has to do while reading. Return the form to
   compile in place of FORM."
  (case (and (consp form) (first form))
    ((cl:defpackage lisp-case:defpackage*) (eval form) form)
    ((cl:in-package lisp-case:in-package*) (read-time-in-package form))
    ((cl:eval-when) (read-time-eval-when form))
    (t form)))

(defun read-dialect-file-forms (stream)
  "Read forms from STREAM under dialect reader, keeping *package* synchronized
   when top-level DEFPACKAGE / DEFPACKAGE* / IN-PACKAGE forms are read,
   including when wrapped in EVAL-WHEN (:COMPILE-TOPLEVEL ...).
   Bodies of (EVAL-WHEN (:COMPILE-TOPLEVEL ...) ...) are evaluated here, at read
   time, so later forms read correctly; COMPILE-FILE* then compiles the same
   forms, so such bodies run at least twice (at read time and compile time, plus
   load/execution time if :LOAD-TOPLEVEL or :EXECUTE are specified).
   For example, (eval-when (:compile-toplevel) (defvar *x* (expensive-init)))
   runs expensive-init at read time and compile time. Keep them idempotent.
   :EXECUTE / EVAL situations are not evaluated here."
  (loop with eof = (list :eof)
        for form = (with-dialect-reader (eclector.reader:read stream nil eof))
        until (eq form eof)
        collect (read-time-toplevel form)))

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
                    (with-open-file (out tmp :direction :output
                                             :if-exists :supersede)
                      ;; The temporary file is written and read back
                      ;; with standard settings, not the caller's.
                      (let ((*bypass-printer-patch* t)
                            (*print-base* 10)
                            (*print-radix* nil)
                            (*readtable* (copy-readtable nil))
                            (*print-readably* t)
                            (*print-escape* t)
                            (*print-pretty* nil)
                            (*print-circle* t)
                            (*package* empty-pkg))
                        (dolist (form forms)
                          (cl:prin1 form out)
                          (terpri out))))
                 (delete-package empty-pkg)))
             (let ((*readtable* (copy-readtable nil))
                   (*read-base* 10))
               (apply #'cl:compile-file tmp
                      :output-file output-file
                      rest-args)))
        (uiop:delete-file-if-exists tmp)))))

(defun fasl-pathname-p (path)
  "True if the pathname PATH has the type of a compiled file."
  (let ((type (pathname-type (compile-file-pathname "dummy.lisp"))))
    (and (pathname-type path)
         (string-equal (pathname-type path) type))))

(defun load-toplevel-form (form)
  "Evaluate FORM, a top-level form of a dialect source file, as LOAD would."
  (case (and (consp form) (first form))
    ((cl:eval-when)
     (when (or (member :execute (second form))
               (member 'eval (second form)))
       (dolist (body-form (cddr form))
         (load-toplevel-form body-form))))
    (t (eval (form-to-evaluate form)))))

(defun load-source-file (path if-does-not-exist)
  "Read and evaluate the forms of the dialect source file PATH one at a time.
   IF-DOES-NOT-EXIST is as for OPEN. Return T, or NIL if there is no file."
  (with-open-file (stream path :direction :input
                               :if-does-not-exist if-does-not-exist)
    (when stream
      (let ((*package* *package*)
            (*readtable* *readtable*)
            (*load-pathname* path)
            (*load-truename* (truename stream)))
        (loop with eof = (list :eof)
              for form = (with-dialect-reader
                           (eclector.reader:read stream nil eof))
              until (eq form eof)
              do (load-toplevel-form form)))
      t)))

(defun load* (pathname &rest args)
  "Load the file PATHNAME. A compiled file is given to CL:LOAD with ARGS. A
   dialect source file is read and evaluated one form at a time, without its
   package changes leaking to the caller. Of ARGS only :IF-DOES-NOT-EXIST
   applies to a source file."
  (let ((path (pathname pathname)))
    (if (fasl-pathname-p path)
        (apply #'cl:load path args)
        (load-source-file
         path (if (getf args :if-does-not-exist t) :error nil)))))

;;; =============================================================
;;; 9. Macro synthesis: DEFSTRUCT*
;;; =============================================================

(defparameter *supported-defstruct-options*
  '(:conc-name :constructor :predicate :copier :include
    :default-initargs :type :named :initial-offset
    :print-object :print-function)
  "Options supported by DEFSTRUCT*.")

(defun supported-defstruct-option (head)
  "Return the member of *SUPPORTED-DEFSTRUCT-OPTIONS* that HEAD names, or NIL."
  (and (symbolp head)
       (find (symbol-name head) *supported-defstruct-options*
             :key #'symbol-name
             :test #'string-equal)))

(defun normalize-defstruct-option (option name-or-options)
  "Return the DEFSTRUCT* option OPTION as a list headed by its keyword. An error
   for an unsupported or incomplete OPTION shows NAME-OR-OPTIONS, the whole
   first argument of DEFSTRUCT*."
  (let ((keyword (supported-defstruct-option
                  (if (consp option) (first option) option))))
    (unless keyword
      (error "Unsupported or malformed defstruct* option ~S in ~S. Supported ~
              options are: ~{~S~^, ~}."
             option name-or-options *supported-defstruct-options*))
    (when (and (eq keyword :constructor)
               (or (atom option) (null (cdr option))))
      (error "DEFSTRUCT*: (:constructor) needs a value; use (:constructor nil) ~
              for no constructor"))
    (if (consp option)
        (cons keyword (rest option))
        (list keyword))))

(defun parse-defstruct-name-and-options (name-or-options)
  "Return the structure name in NAME-OR-OPTIONS, the first argument of
   DEFSTRUCT*, and its normalized options. A malformed NAME-OR-OPTIONS or an
   unsupported option signals an error."
  (cond
    ((and name-or-options (symbolp name-or-options))
     (values name-or-options nil))
    ((and (consp name-or-options)
          (first name-or-options)
          (symbolp (first name-or-options)))
     (values (first name-or-options)
             (mapcar (lambda (option)
                       (normalize-defstruct-option option name-or-options))
                     (rest name-or-options))))
    (t
     (error "Invalid defstruct* name-or-options ~S. Expected a symbol or ~
             (name &rest options) where supported options are: ~{~S~^, ~}."
            name-or-options *supported-defstruct-options*))))

(defun %forward-compiler-macro (dialect-fn generated-fn)
  "Return a compiler-macro function that rewrites calls to DIALECT-FN
   (both direct calls and FUNCALL #'DIALECT-FN) into calls to GENERATED-FN."
  (lambda (form env)
    (declare (ignore env))
    (if (and (consp form)
             (eq (first form) 'funcall))
        (if (and (consp (second form))
                 (eq (first (second form)) 'function)
                 (equal (second (second form)) dialect-fn))
            `(funcall #',generated-fn ,@(cddr form))
            form)
        (cons generated-fn (rest form)))))

(defun name-available-p (name recorded-function)
  "True if an alias may take or drop the function name NAME, because it is
   unbound or still holds RECORDED-FUNCTION, which an earlier alias put there."
  (or (not (fboundp name))
      (and recorded-function (eq (fdefinition name) recorded-function))))

(defun forward-function (alias target)
  "Forward calls of the function name ALIAS to TARGET. Return the function that
   ALIAS has afterwards, or NIL if it has none yet."
  (setf (compiler-macro-function alias) (%forward-compiler-macro alias target))
  (when (fboundp target)
    (setf (fdefinition alias) (fdefinition target)))
  (and (fboundp alias) (fdefinition alias)))

(defun alias-functions (alias target setf-p old-entry)
  "Forward ALIAS, and (SETF ALIAS) if SETF-P is true, to TARGET where no other
   function is in the way. OLD-ENTRY is the list recorded for ALIAS by the
   previous definition, or NIL. Return the list (alias function setf-function)
   to record, or NIL if nothing was installed."
  (let* ((setter `(setf ,alias))
         (functionp (name-available-p alias (second old-entry)))
         (setterp (and setf-p (name-available-p setter (third old-entry)))))
    (when (or functionp setterp)
      (list alias
            (and functionp (forward-function alias target))
            (and setterp (forward-function setter `(setf ,target)))))))

(defun alias-generated (package dialect-name generated-name
                        &optional (setf-p t) old-entries)
  "Make DIALECT-NAME in PACKAGE an alias of the function that GENERATED-NAME
   names there, including its SETF function if SETF-P is true. Nothing happens,
   and DIALECT-NAME is not interned, unless GENERATED-NAME exists. OLD-ENTRIES
   are the aliases of the previous definition of the structure. Those are
   refreshed, and functions the user installed are left alone. Return the list
   (alias function setf-function) for a new alias, or NIL."
  ;; Calls are rewritten by compiler macros, and the alias gets the function
  ;; itself once the generated name is bound.
  (let ((generated (find-symbol generated-name package)))
    (when generated
      (let ((alias (intern dialect-name package)))
        (unless (eq alias generated)
          (alias-functions alias generated setf-p
                           (assoc alias old-entries :test #'eq)))))))

(defun struct-all-slot-names (struct-name fallback-slots)
  "Return the names of all slots of the structure STRUCT-NAME, inherited ones
   included. If SBCL has no description of it, the names are taken from the slot
   specifications FALLBACK-SLOTS."
  (let ((dd (or (sb-kernel:find-defstruct-description struct-name nil)
                (sb-int:info :typed-structure :info struct-name))))
    (if dd
        (mapcar #'sb-kernel:dsd-name (sb-kernel:dd-slots dd))
        (mapcar (lambda (s) (if (consp s) (first s) s))
                (if (stringp (first fallback-slots))
                    (rest fallback-slots)
                    fallback-slots)))))

(declaim (inline slot-keyword))
(defun slot-keyword (key slot-keywords)
  "Return the member of SLOT-KEYWORDS that the argument name KEY means. An exact
   match wins over one that differs only in case. Return KEY itself if nothing
   matches."
  ;; Knowing that this is a list lets SBCL open code both calls to FIND,
  ;; which makes the constructor wrapper about three times faster.
  (declare (type list slot-keywords))
  (or (find key slot-keywords)
      (find (symbol-name key) slot-keywords
            :key #'symbol-name
            :test #'string-equal)
      key))

(declaim (inline remap-keyword-args))
(defun remap-keyword-args (args slot-keywords)
  "Return a copy of the keyword argument list ARGS in which each name is
   replaced by the member of SLOT-KEYWORDS that it means."
  (loop for (key value) on args by #'cddr
        collect (if (symbolp key) (slot-keyword key slot-keywords) key)
        collect value))

(defun constant-keyword-args-p (args)
  "True if ARGS has an even length and every argument name in it is a literal
   keyword."
  (and (evenp (length args))
       (loop for key in args by #'cddr
             always (keywordp key))))

(defun %constructor-compiler-macro (raw-ctor slot-keywords)
  "Return a compiler-macro function that remaps constant keyword arguments
   at compile time to match SLOT-KEYWORDS and rewrites calls to RAW-CTOR."
  (lambda (form env)
    (declare (ignore env))
    ;; A FUNCALL form and arguments that are not constant are left to the
    ;; function, which remaps them when it is called.
    (if (or (and (consp form) (eq (first form) 'funcall))
            (not (constant-keyword-args-p (rest form))))
        form
        (cons raw-ctor (remap-keyword-args (rest form) slot-keywords)))))

(defun raw-constructor-symbol (package struct-name ctor-name)
  "Return a deterministic interned symbol in :LISP-CASE.RAW-CONSTRUCTORS
   for a custom keyword constructor CTOR-NAME of STRUCT-NAME in PACKAGE."
  (let ((ctor-pkg (symbol-package ctor-name)))
    (intern (format nil "~A::~A::~A::~A"
                    (package-name package)
                    (symbol-name struct-name)
                    (if ctor-pkg (package-name ctor-pkg) "")
                    (symbol-name ctor-name))
            :lisp-case.raw-constructors)))

(defun constructor-slot-keywords (slots struct-name)
  "Return the keywords that name the slots of a constructor. SLOTS are slot
   specifications. With STRUCT-NAME, inherited slots of that structure count
   too."
  (loop for slot in (if struct-name
                        (struct-all-slot-names struct-name slots)
                        slots)
        for name = (if (consp slot) (first slot) slot)
        collect (intern (symbol-name name) :keyword)))

(defun keyword-constructor (function slot-keywords)
  "Return a function that remaps its keyword arguments to SLOT-KEYWORDS and
   passes them on to FUNCTION."
  (lambda (&rest args)
    (cond
      ;; A call without arguments has nothing to remap.
      ((null args) (funcall function))
      ;; FUNCTION reports an odd number of arguments itself.
      ((oddp (length args)) (apply function args))
      (t (apply function (remap-keyword-args args slot-keywords))))))

(defun alias-constructor (package dialect-name generated-name slot-names
                          &optional struct-name)
  "Create DIALECT-NAME constructor alias to GENERATED-NAME, remapping keyword
   arguments to match slot keywords case-insensitively. Installs a compiler
   macro when GENERATED-NAME exists so constant keyword calls bypass &rest
   remapping.
   Does not intern DIALECT-NAME unless GENERATED-NAME exists.
   Note: Captures GENERATED-NAME's fdefinition at alias time; re-evaluating
   DEFSTRUCT* re-links the wrapper, whereas manually redefining the raw
   GENERATED-NAME symbol alone does not."
  (let ((g (if (symbolp generated-name)
               generated-name
               (find-symbol generated-name package))))
    (when g
      (let ((d (if (symbolp dialect-name)
                   dialect-name
                   (intern dialect-name package)))
            (keywords (constructor-slot-keywords slot-names struct-name)))
        (unless (eq d g)
          (setf (compiler-macro-function d)
                (%constructor-compiler-macro g keywords)))
        (when (fboundp g)
          (setf (fdefinition d)
                (keyword-constructor (fdefinition g) keywords)))
        (unless (eq d g)
          (list d (and (fboundp d) (fdefinition d)) nil))))))

(defun initarg-entry (slot-name initargs)
  "Return (T VALUE) for the entry in the plist INITARGS whose key names the slot
   SLOT-NAME, or NIL if no key does. A key with exactly the same name wins over
   one that differs only in case."
  (loop with other-case = nil
        for (key value) on initargs by #'cddr
        when (and (symbolp key) (string-equal key (symbol-name slot-name)))
          do (if (string= key slot-name)
                 (return (list t value))
                 (setf other-case (or other-case (list t value))))
        finally (return other-case)))

(defun apply-default-initargs-to-slots (slots default-initargs)
  "Apply DEFAULT-INITARGS plist (:slot-key initform ...) to SLOTS that do not
   specify an explicit initform. Prefers exact symbol-name match over
   case-insensitive match."
  (if (null default-initargs)
      slots
      (mapcar (lambda (slot)
                (let* ((slot-name (if (consp slot) (first slot) slot))
                       (has-initform (and (consp slot) (cdr slot)))
                       (default-entry
                         (initarg-entry slot-name default-initargs)))
                  (if (or has-initform (null default-entry))
                      slot
                      (list slot-name (second default-entry)))))
              slots)))

(defvar *struct-aliases* (make-hash-table :test 'equal)
  "Maps (package . struct-name) to the list of (dialect-sym fn setf-fn) tuples
   installed by %ALIAS-STRUCT, used to detect and remove stale aliases on
   redefinition. Entries for deleted packages are pruned on table updates.")

(defun prune-dead-package-struct-aliases (table)
  "Remove entries from struct aliases TABLE where the package has been deleted.
   Note: Relies on SBCL's behavior where (PACKAGE-NAME package) returns NIL
   for deleted packages. Implementations porting this function should check
   their respective deleted-package predicate or naming behavior."
  (maphash (lambda (k v)
             (declare (ignore v))
             (when (and (consp k)
                        (packagep (car k))
                        (null (package-name (car k))))
               ;; The standard allows removing the current entry.
               (remhash k table)))
           table))

(defun %remove-stale-struct-alias (struct-name package entry)
  "Remove the alias that ENTRY records, with a warning, where its symbol still
   holds the recorded function. STRUCT-NAME and PACKAGE name the structure."
  (destructuring-bind (symbol function setf-function) entry
    (let* ((setter `(setf ,symbol))
           (functionp (name-available-p symbol function))
           (setterp (name-available-p setter setf-function)))
      (when (or functionp setterp)
        (warn "Redefining DEFSTRUCT* ~S in ~A: removing stale alias ~S"
              struct-name (package-name package) symbol))
      (when functionp
        (when (and function (fboundp symbol))
          (fmakunbound symbol))
        (setf (compiler-macro-function symbol) nil))
      (when setterp
        (when (and setf-function (fboundp setter))
          (fmakunbound setter))
        (setf (compiler-macro-function setter) nil)))))

(defun alias-struct-accessors (package conc-prefix slots old-entries)
  "Alias the accessors of SLOTS, whose names start with CONC-PREFIX, in PACKAGE.
   OLD-ENTRIES are the previous aliases. Return one entry or NIL per alias."
  (loop with exact-names = (mapcar (lambda (slot)
                                     (format nil "~a~a" conc-prefix
                                             (string slot)))
                                   slots)
        for slot in slots
        for name in exact-names
        for alias = (format nil "~a~a" conc-prefix
                            (string-downcase (string slot)))
        ;; Do not alias onto another slot's accessor (slots X and x).
        unless (and (string/= alias name)
                    (member alias exact-names :test #'string=))
          collect (alias-generated package alias name t old-entries)))

(defun alias-struct-constructors (package name slots default-p constructors)
  "Alias the keyword constructors of the structure named by the string NAME in
   PACKAGE. SLOTS are its slot names, DEFAULT-P is true if it has the default
   constructor, and CONSTRUCTORS is a list of (name . raw-name) pairs for the
   others. Return one entry or NIL per constructor."
  (loop for (alias . generated) in (if default-p
                                       (acons (format nil "make-~a" name)
                                              (format nil "MAKE-~a" name)
                                              constructors)
                                       constructors)
        collect (alias-constructor package alias generated slots)))

(defun record-struct-aliases (key entries old-entries)
  "Record ENTRIES as the aliases of the structure KEY, a (package . name) pair,
   after removing those of OLD-ENTRIES that ENTRIES no longer has."
  (loop with aliases = (mapcar #'first entries)
        for old in old-entries
        unless (member (first old) aliases :test #'eq)
          do (%remove-stale-struct-alias (cdr key) (car key) old))
  (with-table-update (table *struct-aliases*)
    (prune-dead-package-struct-aliases table)
    (setf (gethash key table) entries)))

(defun %alias-struct (package struct-name conc-prefix effective-slots
                      default-ctor-p default-pred-p default-copier-p
                      &optional custom-kw-ctors)
  "Alias the accessors, constructors, predicate and copier of the structure
   STRUCT-NAME in PACKAGE under dialect names, and remove the stale aliases of
   its previous definition with a warning. CONC-PREFIX is the accessor prefix
   and EFFECTIVE-SLOTS are the slot specifications. The three -P arguments say
   which default helpers exist, and CUSTOM-KW-CTORS is a list of
   (name . raw-name) pairs."
  (let* ((package (require-package package))
         (name (symbol-name struct-name))
         (key (cons package struct-name))
         (old (gethash key *struct-aliases*))
         (slots (struct-all-slot-names struct-name effective-slots)))
    (record-struct-aliases
     key
     ;; The entries are recorded with the latest alias first.
     (nreverse
      (delete nil
              (nconc
               (alias-struct-accessors package conc-prefix slots old)
               (alias-struct-constructors package name slots default-ctor-p
                                          custom-kw-ctors)
               (list (and default-pred-p
                          (alias-generated package
                                           (format nil "~a-p" name)
                                           (format nil "~a-P" name)
                                           nil old))
                     (and default-copier-p
                          (alias-generated package
                                           (format nil "copy-~a" name)
                                           (format nil "COPY-~a" name)
                                           nil old))))))
     old)))

(defun defstruct-conc-prefix (struct-name options)
  "Return the accessor name prefix that OPTIONS give the structure STRUCT-NAME."
  (let ((option (assoc :conc-name options)))
    (cond ((null option) (format nil "~a-" (symbol-name struct-name)))
          ((null (second option)) "")
          (t (string (second option))))))

(defun default-name-p (option)
  "True if OPTION, a :PREDICATE or :COPIER option or NIL, keeps the default
   name."
  (null (rest option)))

(defun default-predicate-p (options)
  "True if a structure with the options OPTIONS has a predicate under its
   default name."
  (and (or (null (assoc :type options))
           (assoc :named options))
       (default-name-p (assoc :predicate options))))

(defun keyword-constructor-option-p (option)
  "True if OPTION is a :CONSTRUCTOR option that only gives a name, which makes a
   keyword constructor."
  (and (eq (first option) :constructor)
       (= (length option) 2)
       (second option)
       (symbolp (second option))))

(defun cl-defstruct-options (options package struct-name)
  "Return the options to give CL:DEFSTRUCT for OPTIONS, and a list of
   (name . raw-name) pairs for the keyword constructors. PACKAGE and STRUCT-NAME
   are those of the structure."
  ;; A keyword constructor is generated under a raw name, so that the name the
  ;; user gave can be a wrapper that remaps keywords.
  (loop for option in options
        for raw = (and (keyword-constructor-option-p option)
                       (raw-constructor-symbol package struct-name
                                               (second option)))
        when raw
          collect (cons (second option) raw) into constructors
        collect (cond (raw (list :constructor raw))
                      ((equal option '(:named)) :named)
                      (t option))
          into rewritten
        finally (return (values rewritten constructors))))

(defmacro defstruct* (name-or-options &rest slots)
  "Define a structure as CL:DEFSTRUCT does, and alias its accessors,
   constructors, predicate and copier under dialect names. NAME-OR-OPTIONS and
   SLOTS are as for CL:DEFSTRUCT. The options are :CONC-NAME, :CONSTRUCTOR,
   :PREDICATE, :COPIER, :INCLUDE, :TYPE, :NAMED, :INITIAL-OFFSET, :PRINT-OBJECT,
   :PRINT-FUNCTION and (:DEFAULT-INITARGS key value ...), which gives a default
   to the slots that have none. A :CONSTRUCTOR option needs a value, and
   (:CONSTRUCTOR NIL) suppresses the constructor. Return the structure's name."
  ;; Aliases for slots inherited through :INCLUDE come from SBCL's description
  ;; of the structure. When a file is compiled before the parent is loaded, the
  ;; :LOAD-TOPLEVEL pass of the fasl adds them.
  ;; Redefining a structure unbinds, with a warning, the aliases of slots or
  ;; prefixes that are gone, if they still hold the generated functions. Other
  ;; aliases and functions that the user redefined are kept. Redefinition is not
  ;; safe against concurrent callers.
  (multiple-value-bind (struct-name options)
      (parse-defstruct-name-and-options name-or-options)
    (let* ((conc-prefix (defstruct-conc-prefix struct-name options))
           (docstring (and (stringp (first slots)) (first slots)))
           (effective-slots (apply-default-initargs-to-slots
                             (if docstring (rest slots) slots)
                             (rest (assoc :default-initargs options))))
           (cl-options (remove :default-initargs options :key #'first)))
      (multiple-value-bind (rewritten constructors)
          (cl-defstruct-options cl-options *package* struct-name)
        `(progn
           (cl:defstruct ,(if rewritten
                              (cons struct-name rewritten)
                              struct-name)
             ,@(when docstring (list docstring))
             ,@effective-slots)
           (eval-when (:compile-toplevel :load-toplevel :execute)
             (%alias-struct ,(package-name *package*) ',struct-name ,conc-prefix
                            ',effective-slots
                            ,(null (assoc :constructor cl-options))
                            ,(default-predicate-p cl-options)
                            ,(default-name-p (assoc :copier cl-options))
                            ',constructors))
           ;; Return the name, as CL:DEFSTRUCT does.
           ',struct-name)))))

;; Route lowercase "defstruct", "defstruct*", "defpackage*" and "in-package*"
;; through the resolution table.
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

(defun printer-patched-p ()
  "True if SB-IMPL::OUTPUT-SYMBOL is the printer of lisp-case."
  (and (fboundp 'sb-impl::output-symbol)
       (fboundp 'lisp-case-output-symbol)
       (eq (fdefinition 'sb-impl::output-symbol)
           #'lisp-case-output-symbol)))

(defun form-to-evaluate (form)
  "Return the form to evaluate for FORM, which was read by the dialect reader.
   This is FORM itself unless it is a CL:IN-PACKAGE form."
  (if (and (consp form) (eq (first form) 'cl:in-package))
      (values (normalize-in-package-form form))
      form))

(defun repl-read-form (in out eof)
  "Read the next form for REPL from IN. Return the form, or EOF at the end of
   the input, and true. A reader error is reported on OUT, the pending input is
   dropped, and the two values are NIL."
  (handler-case
      (values (with-dialect-reader (eclector.reader:read in nil eof)) t)
    (error (e)
      (format out "~&Reader error: ~A~%" e)
      (force-output out)
      (when (listen in)
        (clear-input in))
      (values nil nil))))

(defun repl-eval-print (form out)
  "Evaluate FORM and print its values to OUT, one on each line. An error is
   reported on OUT and not passed on."
  (handler-case
      (let* ((results (multiple-value-list (eval (form-to-evaluate form))))
             (*print-length* nil)
             (*print-level* nil))
        (dolist (val results)
          (prin1 val out)
          (terpri out))
        (force-output out))
    (error (e)
      (format out "~&Evaluation error: ~A~%" e)
      (force-output out))))

(defun repl-loop (in out)
  "Read forms from IN, and evaluate and print each one to OUT, until the input
   ends."
  (loop with eof = (list :eof)
        do (format out "~&~A[~(~A~)]> "
                   (package-name *package*)
                   (package-case-mode *package*))
           (force-output out)
           (multiple-value-bind (form readp) (repl-read-form in out eof)
             (when readp
               (when (eq form eof)
                 (terpri out)
                 (force-output out)
                 (return nil))
               (repl-eval-print form out)))))

(defun repl (&key (in *standard-input*) (out *standard-output*)
               (install-printer t))
  "Run an interactive read-eval-print loop on the streams IN and OUT with the
   lisp-case dialect reader. INSTALL-PRINTER true installs the printer patch for
   the duration. *PACKAGE*, *READTABLE* and the patch are restored on exit."
  (let ((patchp (and install-printer (not (printer-patched-p))))
        (*package* *package*)
        (*readtable* *readtable*))
    (unwind-protect
         (progn
           (when patchp
             (install-printer-patch))
           (format out "~&;;; lisp-case REPL (package: ~A, case-mode: ~S)~%"
                   (package-name *package*)
                   (package-case-mode *package*))
           (force-output out)
           (repl-loop in out))
      (when patchp
        (uninstall-printer-patch)))))

(defun install-simple-mode (&optional (readtable *readtable*))
  "The 'CL3 trick': set READTABLE-CASE of READTABLE, by default *READTABLE*, to
   :INVERT and return READTABLE.
   Provides one-line case sensitivity without per-package policy, compatibility
   package resolution, or DEFSTRUCT* helper aliasing."
  (setf (readtable-case readtable) :invert)
  readtable)

(defvar *repl-patch-installed* nil
  "T when INSTALL-REPL-PATCH has installed the dialect reader hook.")

(defvar *original-repl-read-form-fun*
  (and (boundp 'sb-int:*repl-read-form-fun*)
       sb-int:*repl-read-form-fun*)
  "SBCL's own REPL form reader, which UNINSTALL-REPL-PATCH puts back, or NIL
   if SBCL has none.")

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

(defun print-sbcl-prompt (out)
  "Write the prompt of SBCL's REPL to OUT, if SBCL has a prompt function."
  (when (boundp 'sb-int:*repl-prompt-fun*)
    (funcall sb-int:*repl-prompt-fun* out)
    (force-output out)))

(defun aclrepl-read-form (in out aclrepl)
  "Read one form from IN for SBCL's REPL, running the SB-ACLREPL commands that
   come before it. OUT gets the prompts, and ACLREPL is the SB-ACLREPL package."
  (loop
    with peek = (find-symbol "PEEK-CHAR-NON-WHITESPACE" aclrepl)
    with command-char = (find-symbol "*COMMAND-CHAR*" aclrepl)
    with dispatch = (find-symbol "DISPATCH-COMMAND-LINE" aclrepl)
    with process = (find-symbol "PROCESS-CMD" aclrepl)
    for next = (and peek (funcall peek in))
    do (cond ((and command-char
                   (boundp command-char)
                   (eql next (symbol-value command-char)))
              (funcall process (funcall dispatch in))
              (print-sbcl-prompt out))
             ((eql next #\Newline)
              (read-char in)
              (print-sbcl-prompt out))
             (t
              (return (repl-read in))))))

(defun patched-repl-read (in out)
  "Read the next form for SBCL's REPL from the stream IN with the dialect
   reader. OUT is the output stream of the REPL."
  (let ((aclrepl (find-package :sb-aclrepl)))
    (if aclrepl
        (aclrepl-read-form in out aclrepl)
        (repl-read in))))

(defun install-repl-patch ()
  "Optional, unofficial SBCL-only hook that makes SB-INT:*REPL-READ-FORM-FUN*
   read forms with the dialect reader. Signals END-OF-FILE at the end of input.
   Keeps the SB-ACLREPL command dispatch (e.g. :q, :cd, :ls) if it is active.
   May change across SBCL versions."
  (unless (boundp 'sb-int:*repl-read-form-fun*)
    (error "SBCL REPL internal sb-int:*repl-read-form-fun* is not bound in ~
            this image"))
  (unless *repl-patch-installed*
    (unless sb-int:*repl-read-form-fun*
      (error "Cannot install REPL patch: sb-int:*repl-read-form-fun* is NIL ~
              and cannot be restored later"))
    (setf *original-repl-read-form-fun* sb-int:*repl-read-form-fun*)
    (setf *repl-patch-installed* t))
  (setf sb-int:*repl-read-form-fun* #'patched-repl-read)
  t)

(defun uninstall-repl-patch ()
  "Restore SBCL's original SB-INT:*REPL-READ-FORM-FUN* if previously installed."
  (when *repl-patch-installed*
    (when (boundp 'sb-int:*repl-read-form-fun*)
      (setf sb-int:*repl-read-form-fun* *original-repl-read-form-fun*))
    (setf *repl-patch-installed* nil))
  t)
