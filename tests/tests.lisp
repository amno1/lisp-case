;;;; tests.lisp
;;;; Test suite for lisp-case reader and printer semantics.

(lisp-case:defpackage* :lisp-case-test
  (:use :cl :lisp-case)
  (:case-mode :dialect)
  (:export #:run-tests))

(in-package :lisp-case-test)

;; Ensure test packages exist at compile/load/read time
(eval-when (:compile-toplevel :load-toplevel :execute)
  (unless (find-package :legacy-pkg)
    (defpackage* :legacy-pkg (:use :cl) (:case-mode :legacy)))
  (unless (find-package :other-legacy)
    (defpackage* :other-legacy (:use :cl) (:export #:foo) (:case-mode :legacy)))
  (export (intern "FOO" :other-legacy) :other-legacy)
  (unless (find-package :my-app)
    (defpackage* :my-app (:use :cl :lisp-case) (:case-mode :dialect)))
  (export (intern "foo" :my-app) :my-app)
  (unless (find-package "MixedCasePkg")
    (defpackage* "MixedCasePkg" (:use :cl :lisp-case) (:case-mode :dialect))))

(defun count-package-symbols (package-designator)
  "Count symbols present in PACKAGE-DESIGNATOR."
  (let ((pkg (find-package package-designator))
        (count 0))
    (do-symbols (s pkg count)
      (when (eq (symbol-package s) pkg)
        (incf count)))))

(defun fresh-sbcl-command (&rest arguments)
  "Return the command that starts the running SBCL again without init files,
followed by ARGUMENTS."
  ;; A plain "sbcl" may be missing from PATH, or be another version that cannot
  ;; load the FASLs compiled here.
  (list* (uiop:native-namestring sb-ext:*runtime-pathname*)
         "--core" (uiop:native-namestring sb-ext:*core-pathname*)
         "--noinform" "--no-sysinit" "--no-userinit" "--non-interactive"
         arguments))

(defun registry-arguments (system)
  "Return the arguments that let a fresh SBCL with ASDF loaded find SYSTEM and
the systems it depends on."
  ;; Loading Quicklisp's setup.lisp there is not an option: Roswell's copy only
  ;; loads in an SBCL that ros started.
  (loop for needed in (asdf:required-components system
                                                :other-systems t
                                                :component-type 'asdf:system)
        for directory = (asdf:system-source-directory needed)
        when directory
          nconc (list "--eval" (format nil "(push ~S asdf:*central-registry*)"
                                       (namestring directory)))))

(defun run-in-fresh-sbcl (fasl form)
  "Load FASL into a new SBCL without init files, evaluate the string FORM there,
and return what it printed."
  (uiop:run-program (fresh-sbcl-command
                     "--load" (uiop:native-namestring fasl)
                     "--eval" form)
                    :output :string
                    :error-output :output))

(defun run-tests-suite ()
  (let ((*package* (find-package :lisp-case-test)))
    ;; =========================================================
    ;; A. Loop keywords (Blocker 1)
    ;; =========================================================
    ;; Non-colliding keywords (seeding to dedicated package):
    (assert (eq (read-from-string* "for") (find-symbol "FOR" :lisp-case.loop-keywords)))
    (assert (eq (read-from-string* "in") (find-symbol "IN" :lisp-case.loop-keywords)))
    (assert (eq (read-from-string* "collect") (find-symbol "COLLECT" :lisp-case.loop-keywords)))
    ;; Diagnostic check: CL package is not polluted with non-standard symbols
    (assert (null (find-symbol "FOR" :common-lisp)) () "CL:FOR unexpectedly exists in this image")

    ;; Colliding keywords (resolved through COMMON-LISP):
    (assert (eq (read-from-string* "do") 'cl:do))
    (assert (eq (read-from-string* "append") 'cl:append))
    (assert (eq (read-from-string* "when") 'cl:when))
    (assert (eq (read-from-string* "unless") 'cl:unless))

    ;; Loop actually accepts both non-colliding and colliding keywords in lowercase:
    (assert (equal (eval* "(loop for x in '(1 2 3) append (list x x))" :package :my-app)
                   '(1 1 2 2 3 3)))
    (assert (equal (eval* "(loop for x in '(1 2 3) when (oddp x) collect x)" :package :my-app)
                   '(1 3)))
    (assert (equal (eval* "(loop for x in '(1 2 3) unless (oddp x) collect x)" :package :my-app)
                   '(2)))
    (assert (equal (eval* "(loop for x in '(1 2 3) do (print x) collect x)" :package :my-app)
                   '(1 2 3)))
    (assert (equal (eval* "(loop for x in '(1 2) collect (if (oddp x) :odd :even))" :package :my-app)
                   '(:odd :even)))

    ;; =========================================================
    ;; B. The dialect client is actually active
    ;; =========================================================
    (assert (eq (read-from-string* "car") 'cl:car))
    (assert (not (string= (symbol-name (read-from-string* "car")) "car")))
    (assert (eq (read-from-string* "nil" :package :my-app) 'cl:nil))
    (assert (eq (read-from-string* "t" :package :my-app) 'cl:t))
    ;; Defstruct* is in the resolution table but not in COMMON-LISP:
    (assert (eq (read-from-string* "defstruct") 'lisp-case:defstruct*))
    ;; eval* with a form (not string)
    (assert (= (eval* '(+ 1 2)) 3))

    ;; =========================================================
    ;; C. Per-package mode isolation
    ;; =========================================================
    (assert (eq (read-from-string* "foo" :package :my-app) 'my-app::|foo|))
    (assert (eq (read-from-string* "foo" :package :legacy-pkg) 'legacy-pkg::foo))
    (assert (not (eq (read-from-string* "foo" :package :my-app)
                     (read-from-string* "foo" :package :legacy-pkg))))
    (assert (eq (read-from-string* "Foo" :package :my-app) 'my-app::|Foo|))
    (assert (eq (read-from-string* "FOO" :package :my-app) 'my-app::|FOO|))
    ;; defpackage* and in-package* resolve in a legacy package via the resolver's bootstrap path
    (let ((*package* (find-package :legacy-pkg)))
      (assert (eq (read-from-string* "defpackage*" :package :legacy-pkg)
                  'lisp-case:defpackage*))
      (assert (eq (read-from-string* "in-package*" :package :legacy-pkg)
                  'lisp-case:in-package*)))
    ;; defpackage* with empty or invalid (:case-mode ...) signals an error at macroexpansion time
    (dolist (bad-form '("(defpackage* :bad-case-mode-pkg (:case-mode))"
                        "(defpackage* :bad-case-mode-pkg (:case-mode nil))"
                        "(defpackage* :bad-case-mode-pkg (:case-mode \"dialect\"))"))
      (assert (eq (handler-case
                      (eval* bad-form :package :my-app)
                    (error () :errored)
                    (:no-error (&rest r) (declare (ignore r)) :ok))
                  :errored)))

    ;; =========================================================
    ;; D. defstruct* compound forms and (:conc-name ...)
    ;; =========================================================
    ;; Unsupported option signals an error listing supported options
    (let ((err-msg nil))
      (assert (eq (handler-case
                      (eval* "(defstruct* (bad-user (:bogus-option bu-)) name)" :package :my-app)
                    (error (e)
                      (setf err-msg (princ-to-string e))
                      :errored)
                    (:no-error (&rest args) (declare (ignore args)) :silently-broke))
                  :errored))
      (assert (search "CONC-NAME" err-msg :test #'char-equal))
      (assert (search "CONSTRUCTOR" err-msg :test #'char-equal)))

    ;; (:conc-name prefix) generates prefixed accessors
    (eval* "(defstruct* (conc-user (:conc-name cu-)) name age)" :package :my-app)
    (assert (fboundp 'my-app::|make-conc-user|))
    (assert (fboundp 'my-app::|cu-name|))
    (assert (fboundp 'my-app::|cu-age|))
    (assert (string= (eval* "(cu-name (make-conc-user :name \"Carol\" :age 28))" :package :my-app) "Carol"))
    (eval* "(let ((u (make-conc-user :name \"Carol\" :age 28))) (setf (cu-age u) 29) (assert (= (cu-age u) 29)))" :package :my-app)

    ;; (:conc-name nil) generates bare slot name accessors
    (eval* "(defstruct* (bare-conc (:conc-name nil)) bare-slot-1)" :package :my-app)
    (assert (fboundp 'my-app::|bare-slot-1|))
    (assert (= (eval* "(bare-slot-1 (make-bare-conc :bare-slot-1 77))" :package :my-app) 77))

    ;; (:constructor name) and (:constructor name (arg-list)) and (:constructor nil)
    (eval* "(defstruct* (custom-ctor-struct (:constructor create-custom-ctor) (:constructor boa-custom-ctor (a &optional (b 10)))) a b)" :package :my-app)
    (assert (fboundp 'my-app::|create-custom-ctor|))
    (assert (fboundp 'my-app::|boa-custom-ctor|))
    (assert (null (find-symbol "make-custom-ctor-struct" :my-app)))
    (assert (= (eval* "(custom-ctor-struct-a (create-custom-ctor :a 5 :b 6))" :package :my-app) 5))
    (assert (= (eval* "(custom-ctor-struct-b (boa-custom-ctor 5))" :package :my-app) 10))
    (assert (= (eval* "(custom-ctor-struct-b (boa-custom-ctor 5 99))" :package :my-app) 99))

    (eval* "(defstruct* (no-ctor-struct (:constructor nil)) x)" :package :my-app)
    (assert (null (find-symbol "make-no-ctor-struct" :my-app)))

    ;; Bare (:constructor) or :constructor without a value signals an error
    (dolist (bad-ctor-form '("(defstruct* (bad-ctor-s (:constructor)) x)"
                             "(defstruct* (bad-ctor-s :constructor) x)"))
      (assert (eq (handler-case
                      (eval* bad-ctor-form :package :my-app)
                    (error () :errored)
                    (:no-error (&rest r) (declare (ignore r)) :ok))
                  :errored)))

    ;; (:predicate pred), (:predicate nil), (:copier copier), (:copier nil)
    (eval* "(defstruct* (custom-pred-copier (:predicate is-cpc?) (:copier dup-cpc)) val)" :package :my-app)
    (assert (fboundp 'my-app::|is-cpc?|))
    (assert (fboundp 'my-app::|dup-cpc|))
    (assert (null (find-symbol "custom-pred-copier-p" :my-app)))
    (assert (null (find-symbol "copy-custom-pred-copier" :my-app)))
    (assert (eval* "(let* ((orig (make-custom-pred-copier :val 42)) (c (dup-cpc orig))) (and (is-cpc? orig) (is-cpc? c) (= (custom-pred-copier-val c) 42)))" :package :my-app))

    (eval* "(defstruct* (no-pred-copier (:predicate nil) (:copier nil)) val)" :package :my-app)
    (assert (null (find-symbol "no-pred-copier-p" :my-app)))
    (assert (null (find-symbol "copy-no-pred-copier" :my-app)))

    ;; (:include parent) inherits and aliases parent accessors and constructor keywords
    (eval* "(defstruct* base-entity id (created-at 0))" :package :my-app)
    (eval* "(defstruct* (derived-entity (:include base-entity) (:conc-name de-)) label)" :package :my-app)
    (assert (fboundp 'my-app::|make-derived-entity|))
    (assert (fboundp 'my-app::|de-id|))
    (assert (fboundp 'my-app::|de-created-at|))
    (assert (fboundp 'my-app::|de-label|))
    (assert (equal (eval* "(let ((d (make-derived-entity :id 101 :created-at 500 :label \"item\")))
                             (setf (de-id d) 102)
                             (list (de-id d) (de-created-at d) (de-label d) (base-entity-id d)))"
                          :package :my-app)
                   '(102 500 "item" 102)))

    ;; Grandparent chain with (:include ...) and distinct (:conc-name ...)
    (eval* "(defstruct* (grandchild-entity (:include derived-entity) (:conc-name gc-)) extra)" :package :my-app)
    (assert (fboundp 'my-app::|make-grandchild-entity|))
    (assert (fboundp 'my-app::|gc-id|))
    (assert (fboundp 'my-app::|gc-created-at|))
    (assert (fboundp 'my-app::|gc-label|))
    (assert (fboundp 'my-app::|gc-extra|))
    (assert (equal (eval* "(let ((g (make-grandchild-entity :id 7 :created-at 8 :label \"gc\" :extra :ok)))
                             (setf (gc-id g) 77)
                             (list (gc-id g) (gc-created-at g) (gc-label g) (gc-extra g) (de-id g) (base-entity-id g)))"
                          :package :my-app)
                   '(77 8 "gc" :|ok| 77 77)))

    ;; Mixed-case inherited slot through multi-level (:include ...) requires struct-all-slot-names
    ;; to discover |MixedSlot| from the parent/grandparent description and alias md-mixedslot / mg-mixedslot
    (eval* "(defstruct* (mixed-base (:conc-name mb-)) |MixedSlot|)" :package :my-app)
    (eval* "(defstruct* (mixed-derived (:include mixed-base) (:conc-name md-)) plain)" :package :my-app)
    (eval* "(defstruct* (mixed-grand (:include mixed-derived) (:conc-name mg-)) leaf)" :package :my-app)
    (assert (fboundp 'my-app::|mb-mixedslot|))
    (assert (fboundp 'my-app::|md-mixedslot|))
    (assert (fboundp 'my-app::|mg-mixedslot|))
    (assert (fboundp '(setf my-app::|mg-mixedslot|)))
    (assert (equal (eval* "(let ((obj (make-mixed-grand :mixedslot 10 :plain 20 :leaf 30)))
                             (setf (mg-mixedslot obj) 99)
                             (list (mb-mixedslot obj) (md-mixedslot obj) (mg-mixedslot obj) (mg-plain obj) (mg-leaf obj)))"
                          :package :my-app)
                   '(99 99 99 20 30)))

    ;; (:conc-name nil) combined with (:include ...) generates bare slot accessors without prefix pollution
    (eval* "(defstruct* (bare-parent (:conc-name nil)) field-a)" :package :my-app)
    (eval* "(defstruct* (bare-child (:conc-name nil) (:include bare-parent)) field-b)" :package :my-app)
    (assert (fboundp 'my-app::|field-a|))
    (assert (fboundp 'my-app::|field-b|))
    (assert (null (find-symbol "bare-parent-field-a" :my-app)))
    (assert (null (find-symbol "bare-child-field-a" :my-app)))
    (assert (null (find-symbol "bare-child-field-b" :my-app)))
    (assert (equal (eval* "(let ((bc (make-bare-child :field-a 11 :field-b 22)))
                             (list (field-a bc) (field-b bc)))"
                          :package :my-app)
                   '(11 22)))

    ;; (:default-initargs ...), (:type ...), (:named), (:initial-offset ...), (:print-object ...)
    (eval* "(defstruct* (cfg-struct (:default-initargs :host \"localhost\" :port 8080)) host (port 9000))" :package :my-app)
    (assert (equal (eval* "(let ((c (make-cfg-struct))) (list (cfg-struct-host c) (cfg-struct-port c)))" :package :my-app)
                   '("localhost" 9000)))
    (assert (equal (eval* "(let ((c (make-cfg-struct :host \"example.com\" :port 443))) (list (cfg-struct-host c) (cfg-struct-port c)))" :package :my-app)
                   '("example.com" 443)))

    ;; (:type list) and (:named) and (:initial-offset 1)
    (eval* "(defstruct* (list-rec (:type list) :named (:initial-offset 1)) x y)" :package :my-app)
    (assert (fboundp 'my-app::|make-list-rec|))
    (assert (fboundp 'my-app::|list-rec-p|))
    (assert (equal (eval* "(let ((r (make-list-rec :x 10 :y 20))) (list (listp r) (list-rec-p r) (list-rec-x r) (list-rec-y r)))" :package :my-app)
                   '(t t 10 20)))

    ;; (:type list) combined with (:include ...)
    (eval* "(defstruct* (list-sub-rec (:type list) :named (:include list-rec)) z)" :package :my-app)
    (assert (fboundp 'my-app::|make-list-sub-rec|))
    (assert (fboundp 'my-app::|list-sub-rec-x|))
    (assert (fboundp 'my-app::|list-sub-rec-y|))
    (assert (fboundp 'my-app::|list-sub-rec-z|))
    (assert (equal (eval* "(let ((sr (make-list-sub-rec :x 1 :y 2 :z 3)))
                             (list (listp sr) (list-sub-rec-p sr) (list-sub-rec-x sr) (list-sub-rec-y sr) (list-sub-rec-z sr)))"
                          :package :my-app)
                   '(t t 1 2 3)))

    ;; (:type vector) without :named (no predicate generated)
    (eval* "(defstruct* (vec-rec (:type vector)) u v)" :package :my-app)
    (assert (fboundp 'my-app::|make-vec-rec|))
    (assert (null (find-symbol "vec-rec-p" :my-app)))
    (assert (equal (eval* "(let ((r (make-vec-rec :u 3 :v 4))) (list (vectorp r) (vec-rec-u r) (vec-rec-v r)))" :package :my-app)
                   '(t 3 4)))

    ;; (:type vector) combined with (:include ...)
    (eval* "(defstruct* (vec-sub-rec (:type vector) (:include vec-rec)) w)" :package :my-app)
    (assert (fboundp 'my-app::|make-vec-sub-rec|))
    (assert (fboundp 'my-app::|vec-sub-rec-u|))
    (assert (fboundp 'my-app::|vec-sub-rec-v|))
    (assert (fboundp 'my-app::|vec-sub-rec-w|))
    (assert (equal (eval* "(let ((r (make-vec-sub-rec :u 10 :v 20 :w 30)))
                             (list (vectorp r) (vec-sub-rec-u r) (vec-sub-rec-v r) (vec-sub-rec-w r)))"
                          :package :my-app)
                   '(t 10 20 30)))

    ;; (:print-object ...) and (:print-function ...)
    (eval* "(defstruct* (printable-rec (:print-object (lambda (obj stream) (format stream \"#<PR ~A>\" (printable-rec-tag obj))))) tag)" :package :my-app)
    (assert (string= (eval* "(princ-to-string (make-printable-rec :tag \"ok\"))" :package :my-app)
                     "#<PR ok>"))
    (eval* "(defstruct* (pf-rec (:print-function (lambda (obj stream depth)
                                                   (declare (ignore depth))
                                                   (format stream \"#<PF ~A>\" (pf-rec-tag obj)))))
              tag)" :package :my-app)
    (assert (string= (eval* "(princ-to-string (make-pf-rec :tag \"ok\"))" :package :my-app)
                     "#<PF ok>"))

    ;; Redefining defstruct* with removed slots/aliases warns and removes stale aliases
    (when (find-package :redef-test-pkg) (delete-package :redef-test-pkg))
    (eval* "(defpackage* :redef-test-pkg (:use :cl :lisp-case) (:case-mode :dialect))" :package :legacy-pkg)
    (unwind-protect
         (progn
           (eval* "(defstruct* (rv-s (:type vector) (:conc-name rv1-)) |Alpha| |Beta|)" :package :redef-test-pkg)
           (assert (fboundp (find-symbol "rv1-alpha" :redef-test-pkg)))
           (assert (fboundp (find-symbol "rv1-beta" :redef-test-pkg)))
           (let ((stale-warns nil))
             (handler-bind ((warning (lambda (w)
                                       (push (princ-to-string w) stale-warns)
                                       (muffle-warning w))))
               (eval* "(defstruct* (rv-s (:type vector) (:conc-name rv2-)) |Alpha|)" :package :redef-test-pkg))
             (assert stale-warns)
             (assert (some (lambda (msg) (search "stale alias" msg :test #'char-equal)) stale-warns))
             (assert (fboundp (find-symbol "rv2-alpha" :redef-test-pkg)))
             (assert (not (fboundp (find-symbol "rv1-beta" :redef-test-pkg))))
             (assert (null (compiler-macro-function (find-symbol "rv1-beta" :redef-test-pkg))))))
      (when (find-package :redef-test-pkg) (delete-package :redef-test-pkg)))

    ;; =========================================================
    ;; E. alias-generated pollution (Blocker 3)
    ;; =========================================================
    (eval* "(defstruct* user-data-2 name age)" :package :my-app)
    (assert (fboundp 'my-app::|make-user-data-2|))
    (assert (fboundp 'my-app::|user-data-2-p|))
    (assert (fboundp 'my-app::|copy-user-data-2|))
    (assert (fboundp 'my-app::|user-data-2-name|))

    ;; Verify defstruct* constructor works as expected with remapped keywords
    (let ((u2 (eval* "(make-user-data-2 :name \"Bob\" :age 42)" :package :my-app)))
      (assert (string= (funcall (symbol-function 'my-app::|user-data-2-name|) u2) "Bob")))

    ;; Rejecting unsupported compound defstruct* must not create or intern generated helpers
    ;; We use a dedicated package :defstruct-test-pkg so counts are uncontaminated
    (when (find-package :defstruct-test-pkg)
      (delete-package :defstruct-test-pkg))
    (defpackage* :defstruct-test-pkg (:use :cl :lisp-case) (:case-mode :dialect))
    (let ((before (count-package-symbols :defstruct-test-pkg)))
      (handler-case
          (eval* "(defstruct* (compound-x (:unsupported-opt cx-)) cx-slot)" :package :defstruct-test-pkg)
        (error (e) (declare (ignore e)) nil))
      ;; The reader interned the 3 tokens present in the source form: compound-x, cx-, cx-slot.
      ;; The macro itself must not have generated/interned any helper functions.
      (assert (= (count-package-symbols :defstruct-test-pkg) (+ before 3))))
    (assert (null (find-symbol "compound-x-name" :defstruct-test-pkg)))
    (assert (null (find-symbol "make-compound-x" :defstruct-test-pkg)))
    (assert (null (find-symbol "compound-x-p" :defstruct-test-pkg)))
    (assert (null (find-symbol "copy-compound-x" :defstruct-test-pkg)))

    ;; An unbound generated name must never intern a dialect alias
    (let ((before (count-package-symbols :my-app)))
      (lisp-case::alias-generated :my-app "should-not-exist" "NON-EXISTENT-GENERATED-FUNCTION")
      (assert (null (find-symbol "should-not-exist" :my-app)))
      (assert (= before (count-package-symbols :my-app))))

    ;; =========================================================
    ;; F. Cross-package and mixed-mode forms
    ;; =========================================================
    ;; Qualified token in dialect package -> target package's mode
    (assert (eq (read-from-string* "other-legacy:foo" :package :my-app)
                'other-legacy::foo))

    ;; Dialect package qualified -> its mode (external symbol succeeds)
    (assert (eq (read-from-string* "my-app:foo" :package :legacy-pkg)
                'my-app::|foo|))

    ;; Explicit-package ANSI colon semantics on dialect packages:
    ;; single-colon requires :external and never auto-interns or auto-exports;
    ;; double-colon accesses internals and interns without exporting.
    (when (find-package "colon-test-pkg") (delete-package "colon-test-pkg"))
    (eval* "(defpackage* :colon-test-pkg
              (:use :cl)
              (:case-mode :dialect)
              (:export #:ext-low #:ExtMixed))"
           :package :my-app)
    (export 'cl:car "colon-test-pkg")
    (intern "int-low" "colon-test-pkg")
    (intern "IntMixed" "colon-test-pkg")
    ;; External lowercase & mixed-case succeed via single colon
    (assert (eq (read-from-string* "colon-test-pkg:ext-low" :package :my-app)
                (find-symbol "ext-low" "colon-test-pkg")))
    (assert (eq (read-from-string* "colon-test-pkg:ExtMixed" :package :my-app)
                (find-symbol "ExtMixed" "colon-test-pkg")))
    ;; Re-exported legacy symbol succeeds via lowercase single colon
    (assert (eq (read-from-string* "colon-test-pkg:car" :package :my-app) 'cl:car))
    ;; Inherited-but-unexported legacy symbol signals on single colon, succeeds on double colon
    (assert (eq (handler-case (read-from-string* "colon-test-pkg:cdr" :package :my-app)
                  (error () :errored)
                  (:no-error (&rest r) (declare (ignore r)) :ok))
                :errored))
    (assert (eq (read-from-string* "colon-test-pkg::cdr" :package :my-app) 'cl:cdr))
    ;; Internal symbols (lowercase and mixed-case) signal on single colon
    (dolist (tok '("colon-test-pkg:int-low" "colon-test-pkg:IntMixed"))
      (assert (eq (handler-case (read-from-string* tok :package :my-app)
                    (error () :errored)
                    (:no-error (&rest r) (declare (ignore r)) :ok))
                  :errored)))
    ;; Missing symbols (lowercase and mixed-case) signal on single colon without interning
    (dolist (pair '(("colon-test-pkg:typo-low" "typo-low")
                    ("colon-test-pkg:TypoMixed" "TypoMixed")))
      (assert (eq (handler-case (read-from-string* (first pair) :package :my-app)
                    (error () :errored)
                    (:no-error (&rest r) (declare (ignore r)) :ok))
                  :errored))
      (assert (null (find-symbol (second pair) "colon-test-pkg"))))
    ;; Double colon interns new symbols as :internal without exporting them
    (let ((new-low (read-from-string* "colon-test-pkg::new-int-low" :package :my-app))
          (new-mix (read-from-string* "colon-test-pkg::NewIntMixed" :package :my-app)))
      (assert (eq (nth-value 1 (find-symbol "new-int-low" "colon-test-pkg")) :internal))
      (assert (eq (nth-value 1 (find-symbol "NewIntMixed" "colon-test-pkg")) :internal))
      (assert (eq new-low (find-symbol "new-int-low" "colon-test-pkg")))
      (assert (eq new-mix (find-symbol "NewIntMixed" "colon-test-pkg"))))
    (delete-package "colon-test-pkg")

    ;; Mixed-mode form: legacy symbol, dialect symbol in the same form
    (let ((form (read-from-string* "(list cl:car foo)" :package :my-app)))
      (assert (eq (first form) 'cl:list))
      (assert (eq (second form) 'cl:car))
      (assert (eq (third form) 'my-app::|foo|)))

    ;; Canonical package indicator resolution: "cl:car"
    (assert (eq (read-from-string* "cl:car" :package :my-app) 'cl:car))

    ;; Inherited fallback: unqualified lowercase token resolves to an uppercase
    ;; symbol inherited from a legacy package via (:use ...)
    (when (find-package :consumer-pkg) (delete-package :consumer-pkg))
    (when (find-package :legacy-exported) (delete-package :legacy-exported))
    (eval* "(defpackage :legacy-exported (:use :cl) (:export #:external-fn))" :package :legacy-pkg)
    (intern "EXTERNAL-FN" :legacy-exported)
    (eval* "(defpackage* :consumer-pkg (:use :cl :legacy-exported) (:case-mode :dialect))" :package :my-app)
    (assert (eq (read-from-string* "external-fn" :package :consumer-pkg)
                (find-symbol "EXTERNAL-FN" :legacy-exported)))
    (assert (eq (symbol-package (read-from-string* "external-fn" :package :consumer-pkg))
                (find-package :legacy-exported)))
    (delete-package :consumer-pkg)
    (delete-package :legacy-exported)

    ;; register-compatibility-package / unregister-compatibility-package: exported symbols
    ;; of a user-registered legacy package resolve in lowercase in dialect mode without (:use ...)
    (when (find-package :compat-test) (delete-package :compat-test))
    (eval* "(defpackage :compat-test (:use :cl) (:export #:compat-symbol))" :package :legacy-pkg)
    (intern "COMPAT-SYMBOL" :compat-test)
    (register-compatibility-package :compat-test)
    (assert (eq (read-from-string* "compat-symbol" :package :my-app)
                (find-symbol "COMPAT-SYMBOL" :compat-test)))
    (unregister-compatibility-package :compat-test)
    (assert (null (nth-value 1 (gethash "compat-symbol" lisp-case:*resolution-table*))))
    (delete-package :compat-test)

    ;; =========================================================
    ;; G. Escape behavior beyond the basics
    ;; =========================================================
    (assert (eq (read-from-string* "f\\oo" :package :my-app) 'my-app::|foo|))
    (let ((sym (read-from-string* "|escaped|" :package :my-app)))
      (assert (eq sym 'my-app::|escaped|))
      (assert (not (eq sym 'cl:car))))

    ;; Escaped qualified
    (assert (eq (read-from-string* "my-app:|foo|" :package :legacy-pkg) 'my-app::|foo|))
    (assert (eq (read-from-string* "my-app:\\f\\o\\o" :package :legacy-pkg) 'my-app::|foo|))

    ;; Escaped keyword
    (assert (eq (read-from-string* ":|foo|") :|foo|))
    (assert (not (eq (read-from-string* ":|foo|") :foo)))
    ;; Keywords in a :legacy package always upcase unless escaped (matching README table)
    (let ((lkw (read-from-string* ":fresh-legacy-kw-xyz" :package :legacy-pkg)))
      (assert (keywordp lkw))
      (assert (string= (symbol-name lkw) "FRESH-LEGACY-KW-XYZ")))

    ;; Keyword resolution identity stability: exact match first
    (assert (eq (read-from-string* ":foo") :|foo|))
    ;; Simulate a legacy library creating :FOO afterwards
    (intern "FOO" :keyword)
    ;; :foo must still resolve to :|foo| (exact match takes priority over uppercase fallback)
    (assert (eq (read-from-string* ":foo") :|foo|))
    (assert (not (eq (read-from-string* ":foo") :foo)))

    ;; =========================================================
    ;; H. FASL portability (the README's strongest claim)
    ;; =========================================================
    (uiop:with-temporary-file (:pathname src :type "lisp")
      (with-open-file (out src :direction :output :if-exists :supersede)
        (write-line "(in-package :my-app)" out)
        (write-line "(defun port-fn (x) (list x 'foo 'Foo 'FOO))" out))
      (let ((fasl (compile-file* src :verbose nil)))
        (assert (probe-file fasl))
        ;; 1. In-image load test
        (load* fasl)
        (let ((result (eval* "(port-fn :bar)" :package :my-app)))
          (assert (eq (first result) :|bar|))
          (assert (eq (second result) 'my-app::|foo|))
          (assert (eq (third result) 'my-app::|Foo|))
          (assert (eq (fourth result) 'my-app::|FOO|))
          (assert (not (eq (second result) (third result)))))
        ;; 2. Cross-process test: verify FASL loads in a fresh pristine SBCL without lisp-case
        (let ((cmd (fresh-sbcl-command
                    "--eval" "(defpackage :my-app (:use :cl))"
                    "--eval" (format nil "(load ~S)" (namestring fasl))
                    "--eval" "(let ((res (funcall (find-symbol \"port-fn\" :my-app) :test))) (assert (= (length res) 4)) (assert (string= (symbol-name (second res)) \"foo\")) (assert (string= (symbol-name (third res)) \"Foo\")) (assert (string= (symbol-name (fourth res)) \"FOO\")))")))
          (multiple-value-bind (out err exit-code)
              (uiop:run-program cmd :output :string :error-output :string :ignore-error-status t)
            (assert (zerop exit-code) () "Fresh SBCL process failed to load portable FASL: ~A~%Output: ~A" err out)))
        (uiop:delete-file-if-exists fasl))

      ;; 3. Source file loading: dialect source is evaluated; *package* is dynamically isolated (matching ANSI CL:LOAD)
      (uiop:with-temporary-file (:pathname src :type "lisp")
        (with-open-file (out src :direction :output :if-exists :supersede)
          (write-line "(in-package :my-app)" out)
          (write-line "(defvar *load-test-var* 99)" out))
        (let ((*package* (find-package :legacy-pkg)))
          (load* src)
          (assert (eq *package* (find-package :legacy-pkg)))
          (assert (= (eval* "my-app::*load-test-var*") 99))))

      ;; 4. File starting with (defpackage* :fresh-file-pkg ...) followed by (in-package :fresh-file-pkg)
      (when (find-package :fresh-file-pkg)
        (delete-package :fresh-file-pkg))
      (uiop:with-temporary-file (:pathname src :type "lisp")
        (with-open-file (out src :direction :output :if-exists :supersede)
          (write-line "(defpackage* :fresh-file-pkg (:use :cl :lisp-case) (:case-mode :dialect))" out)
          (write-line "(in-package :fresh-file-pkg)" out)
          (write-line "(defun fresh-fn (v) (list v 'localSym 'LOCALSym))" out))
        (let ((fasl (let ((*package* (find-package :legacy-pkg)))
                      (compile-file* src :verbose nil))))
          (unwind-protect
               (progn
                 (assert (probe-file fasl))
                 (load* fasl)
                 (assert (eq (package-case-mode :fresh-file-pkg) :dialect))
                 (let ((res (eval* "(fresh-fn 10)" :package :fresh-file-pkg)))
                   (assert (= (first res) 10))
                   (assert (string= (symbol-name (second res)) "localSym"))
                   (assert (string= (symbol-name (third res)) "LOCALSym"))
                   (assert (not (eq (second res) (third res))))))
            (uiop:delete-file-if-exists fasl)
            (when (find-package :fresh-file-pkg)
              (delete-package :fresh-file-pkg)))))

      ;; 5. Cross-file defstruct* (:include ...): compile file A, compile file B, load A and B.
      ;; Note: compiling file-a-base populates SBCL's compile-time defstruct-description; if an
      ;; SBCL version warns when compiling file-b-child before fasl-a is loaded, muffle that
      ;; expected compile-time warning while verifying that loading fasl-a + fasl-b completes
      ;; all inherited-slot aliases via the :load-toplevel pass.
      (uiop:with-temporary-file (:pathname src-a :type "lisp")
        (uiop:with-temporary-file (:pathname src-b :type "lisp")
          (with-open-file (out src-a :direction :output :if-exists :supersede)
            (write-line "(in-package :my-app)" out)
            (write-line "(defstruct* (file-a-base (:conc-name fab-)) alpha |MixedParent|)" out))
          (with-open-file (out src-b :direction :output :if-exists :supersede)
            (write-line "(in-package :my-app)" out)
            (write-line "(defstruct* (file-b-child (:include file-a-base) (:conc-name fbc-)) beta)" out))
          (let ((fasl-a (compile-file* src-a :verbose nil))
                (fasl-b (handler-bind ((warning (lambda (w)
                                                  (when (search "include" (princ-to-string w) :test #'char-equal)
                                                    (muffle-warning w)))))
                          (compile-file* src-b :verbose nil))))
            (unwind-protect
                 (progn
                   (assert (probe-file fasl-a))
                   (assert (probe-file fasl-b))
                   (load* fasl-a)
                   (load* fasl-b)
                   (assert (fboundp 'my-app::|fbc-alpha|))
                   (assert (fboundp 'my-app::|fbc-mixedparent|))
                   (assert (fboundp 'my-app::|fbc-beta|))
                   (assert (equal (eval* "(let ((c (make-file-b-child :alpha 1 :mixedparent 2 :beta 3)))
                                            (list (fbc-alpha c) (fbc-mixedparent c) (fbc-beta c)))"
                                         :package :my-app)
                                  '(1 2 3))))
              (uiop:delete-file-if-exists fasl-a)
              (uiop:delete-file-if-exists fasl-b))))))

    ;; =========================================================
    ;; I. compile-file* keyword argument forwarding
    ;; =========================================================
    (uiop:with-temporary-file (:pathname src :type "lisp")
      (with-open-file (out src :direction :output :if-exists :supersede)
        (write-line "(in-package :my-app)" out)
        (write-line "(defvar *x* 1)" out))
      (let ((custom-out (merge-pathnames "custom.fasl" (uiop:temporary-directory))))
        (unwind-protect
             (progn
               (compile-file* src :verbose nil :output-file custom-out)
               (assert (probe-file custom-out)))
          (uiop:delete-file-if-exists custom-out))))

    ;; =========================================================
    ;; J. Printer fast path and full coverage
    ;; =========================================================
    (unwind-protect
         (progn
           (install-printer-patch)
           (install-printer-patch) ; idempotent; no corruption of *original-output-symbol*
           ;; A second install must not record the patch as the "original".
           (assert (not (eq lisp-case:*original-output-symbol* #'lisp-case:lisp-case-output-symbol)))
           (assert (not (eq lisp-case::*printer-patch-saved* #'lisp-case:lisp-case-output-symbol)))
           (assert (eq (fdefinition 'sb-impl::output-symbol) #'lisp-case:lisp-case-output-symbol))

           ;; Legacy package: fast path must produce identical output to stock
           (let ((*package* (find-package :legacy-pkg)))
             (assert (string= (prin1-to-string 'legacy-pkg::foo) "FOO"))
             (assert (string= (prin1-to-string 'cl:car) "CAR")))

           ;; Dialect package: CL symbols lowercase, user symbols escaped exact
           (let ((*package* (find-package :my-app)))
             (assert (string= (prin1-to-string 'cl:car) "car"))
             (assert (string= (prin1-to-string 'my-app::|foo|) "|foo|"))
             (assert (string= (prin1-to-string 'my-app::|FOO|) "|FOO|")))

           ;; Round-trip every shape
           (dolist (form '("car" "foo" "Foo" "FOO" "|escaped|" ":test" ":|foo|" "#:|x|"))
             (let ((sym (read-from-string* form :package :my-app)))
               (let ((round-trip (read-from-string* (prin1-to-string sym) :package :my-app)))
                 (if (null (symbol-package sym))
                     (progn
                       (assert (null (symbol-package round-trip)))
                       (assert (string= (symbol-name round-trip) (symbol-name sym))))
                     (assert (eq round-trip sym))))))

           ;; Mixed-case package prefix
           (let ((sym (intern "bar" "MixedCasePkg")))
             (let ((*package* (find-package :legacy-pkg)))
               (assert (string= (prin1-to-string sym) "MixedCasePkg::|bar|"))))

           ;; princ outputs characters of symbol-name without escapes (ANSI 22.1.3.3.2)
           (let ((*package* (find-package :my-app)))
             (assert (string= (princ-to-string 'cl:car) "CAR"))
             (assert (string= (princ-to-string 'my-app::|foo|) "foo"))
             (assert (string= (princ-to-string 'my-app::|Foo|) "Foo"))
             (assert (string= (princ-to-string nil) "NIL"))
             (assert (string= (princ-to-string t) "T"))
             (assert (string= (format nil "~A" (make-symbol "x")) "x"))
             (assert (string= (princ-to-string (make-symbol "x")) "x")))

           ;; Special characters in symbol names (embedded space and embedded pipe)
           (let ((*package* (find-package :my-app))
                 (space-sym (intern "foo bar" :my-app))
                 (pipe-sym (intern "a|b" :my-app)))
             (assert (string= (prin1-to-string space-sym) "|foo bar|"))
             (assert (string= (prin1-to-string pipe-sym) "|a\\|b|"))
             (assert (string= (format nil "~A" space-sym) "foo bar"))
             (assert (string= (format nil "~S" space-sym) "|foo bar|"))
             (assert (string= (format nil "~A" pipe-sym) "a|b"))
             (assert (string= (format nil "~S" pipe-sym) "|a\\|b|"))
             (assert (eq (read-from-string* (prin1-to-string space-sym) :package :my-app) space-sym))
             (assert (eq (read-from-string* (prin1-to-string pipe-sym) :package :my-app) pipe-sym)))

           ;; format ~A, ~S, ~W, ~:A, ~:S and *print-pretty* T in dialect and legacy packages
           (let ((*package* (find-package :my-app))
                 (g-sym (make-symbol "x")))
             (assert (string= (format nil "~A" 'cl:car) "CAR"))
             (assert (string= (format nil "~S" 'cl:car) "car"))
             (assert (string= (format nil "~W" 'cl:car) "car"))
             (assert (string= (format nil "~A" 'my-app::|foo|) "foo"))
             (assert (string= (format nil "~S" 'my-app::|foo|) "|foo|"))
             (assert (string= (format nil "~W" 'my-app::|foo|) "|foo|"))
             (assert (string= (format nil "~A" 'my-app::|Foo|) "Foo"))
             (assert (string= (format nil "~S" 'my-app::|Foo|) "|Foo|"))
             (assert (string= (format nil "~W" 'my-app::|Foo|) "|Foo|"))
             (assert (string= (format nil "~S" :test) ":TEST"))
             (assert (string= (format nil "~S" :|foo|) ":|foo|"))
             (assert (string= (format nil "~S" g-sym) "#:|x|"))
             (assert (string= (prin1-to-string (make-symbol "FOO")) "#:FOO"))
             (assert (string= (symbol-name (read-from-string* (prin1-to-string (make-symbol "FOO")))) "FOO"))
             (assert (string= (format nil "~A" nil) "NIL"))
             (assert (string= (format nil "~A" t) "T"))
             (assert (string= (format nil "~S" nil) "nil"))
             (assert (string= (format nil "~S" t) "t"))
             (assert (string= (format nil "~:A" nil) "()"))
             (assert (string= (format nil "~:S" nil) "()"))
             (assert (string= (format nil "~:A" t) "T"))
             (assert (string= (format nil "~:S" t) "t"))
             (assert (string= (format nil "~:A" '(1 2 3)) "(1 2 3)"))
             (assert (string= (format nil "~:S" '(1 2 3)) "(1 2 3)"))
             (assert (string= (format nil "~:S" 'cl:car) "car"))
             ;; *print-pretty* T must also respect the dialect printer patch
             (let ((*print-pretty* t))
               (assert (string= (prin1-to-string 'cl:car) "car"))
               (assert (string= (prin1-to-string 'my-app::|foo|) "|foo|"))
               (assert (string= (prin1-to-string 'my-app::|Foo|) "|Foo|"))
               (assert (string= (format nil "~W" 'cl:car) "car"))))

           (let ((*package* (find-package :legacy-pkg))
                 (g-sym (make-symbol "x")))
             (assert (string= (format nil "~A" 'cl:car) "CAR"))
             (assert (string= (format nil "~S" 'cl:car) "CAR"))
             (assert (string= (format nil "~W" 'cl:car) "CAR"))
             (assert (string= (format nil "~S" 'my-app::|foo|) "MY-APP:|foo|"))
             (assert (string= (format nil "~S" :test) ":TEST"))
             (assert (string= (format nil "~S" :|foo|) ":|foo|"))
             (assert (string= (format nil "~S" g-sym) "#:|x|"))
             (assert (string= (format nil "~A" nil) "NIL"))
             (assert (string= (format nil "~A" t) "T"))
             (assert (string= (format nil "~S" nil) "NIL"))
             (assert (string= (format nil "~S" t) "T"))
             (assert (string= (format nil "~:A" nil) "()"))
             (assert (string= (format nil "~:S" nil) "()"))
             (assert (string= (format nil "~:A" t) "T"))
             (assert (string= (format nil "~:S" t) "T")))

           ;; Package-local nicknames in printer (clean up in unwind-protect)
           (let* ((pkg (find-package :legacy-pkg))
                  (had-app-nickname (assoc "app" (sb-ext:package-local-nicknames pkg) :test #'string=)))
             (unless had-app-nickname
               (sb-ext:add-package-local-nickname "app" :my-app :legacy-pkg))
             (unwind-protect
                  (let ((*package* pkg))
                    ;; foo is external in my-app, so it gets single colon
                    (assert (string= (prin1-to-string 'my-app::|foo|) "app:|foo|"))
                    ;; an internal symbol in my-app gets double colon
                    (let ((internal-sym (intern "internal-sym" :my-app)))
                      (assert (string= (prin1-to-string internal-sym) "app::|internal-sym|"))))
               (unless had-app-nickname
                 (sb-ext:remove-package-local-nickname "app" :legacy-pkg)))))

      (uninstall-printer-patch))

    ;; Printer internals guard signals clear error with SBCL version if target symbol is missing
    (let ((err-msg nil))
      (assert (eq (handler-case
                      (lisp-case::check-printer-internals 'lisp-case::%missing-sbcl-internal%)
                    (error (e)
                      (setf err-msg (princ-to-string e))
                      :errored)
                    (:no-error (&rest r) (declare (ignore r)) :ok))
                  :errored))
      (assert (search (lisp-implementation-version) err-msg)))

    ;; =========================================================
    ;; L. Standard Macros Verification: DEFCLASS
    ;; =========================================================
    (eval* "(defclass widget ()
              ((title :initarg :title :initform \"untitled\" :accessor widget-title :type string)
               (count-val :initarg :count :initform 0 :reader widget-count :writer (setf widget-count))
               (shared-tag :allocation :class :initform :default-tag :accessor widget-shared-tag))
              (:metaclass standard-class)
              (:default-initargs :count 5))"
           :package :my-app)
    (assert (find-class 'my-app::|widget| nil))
    (assert (fboundp 'my-app::|widget-title|))
    (assert (fboundp '(setf my-app::|widget-title|)))
    (assert (fboundp 'my-app::|widget-count|))
    (assert (fboundp '(setf my-app::|widget-count|)))
    (assert (equal (eval* "(let ((w (make-instance 'widget :title \"button\")))
                             (list (widget-title w) (widget-count w) (widget-shared-tag w)))"
                          :package :my-app)
                   '("button" 5 :|default-tag|)))
    (assert (equal (eval* "(let ((w (make-instance 'widget)))
                             (setf (widget-title w) \"slider\")
                             (setf (widget-count w) 42)
                             (list (widget-title w) (widget-count w)))"
                          :package :my-app)
                   '("slider" 42)))

    ;; =========================================================
    ;; M. Standard Macros Verification: DEFINE-CONDITION
    ;; =========================================================
    (eval* "(define-condition my-app-error (error)
              ((message :initarg :message :reader my-err-message))
              (:report (lambda (c stream)
                         (format stream \"AppError: ~A\" (my-err-message c)))))"
           :package :my-app)
    (eval* "(define-condition my-app-warning (warning)
              ((detail :initarg :detail :initform \"warn-default\" :reader my-warn-detail))
              (:report \"Static warning report\"))"
           :package :my-app)
    (eval* "(define-condition my-base-cond (condition)
              ((code :initarg :code :reader my-cond-code)))"
           :package :my-app)
    (assert (equal (eval* "(let ((c (make-condition 'my-app-error :message \"failed\")))
                             (list (my-err-message c) (princ-to-string c)))"
                          :package :my-app)
                   '("failed" "AppError: failed")))
    (assert (string= (eval* "(handler-case (error 'my-app-error :message \"boom\")
                               (my-app-error (e) (my-err-message e)))"
                            :package :my-app)
                     "boom"))
    (assert (= (eval* "(handler-case (progn (signal 'my-base-cond :code 404) 0)
                         (my-base-cond (c) (my-cond-code c)))"
                      :package :my-app)
               404))
    (assert (string= (eval* "(handler-bind ((my-app-warning (lambda (w) (declare (ignore w)) (muffle-warning))))
                               (warn 'my-app-warning :detail \"careful\")
                               (princ-to-string (make-condition 'my-app-warning)))"
                            :package :my-app)
                     "Static warning report"))

    ;; =========================================================
    ;; N. Standard Macros Verification: DEFGENERIC / DEFMETHOD
    ;; =========================================================
    (eval* "(defgeneric describe-item (item)
              (:generic-function-class standard-generic-function))"
           :package :my-app)
    (eval* "(defmethod describe-item ((item number))
              (list :number item (not (null (next-method-p)))))"
           :package :my-app)
    (eval* "(defmethod describe-item :around ((item integer))
              (cons :integer-around (call-next-method)))"
           :package :my-app)
    (assert (equal (eval* "(describe-item 42)" :package :my-app)
                   '(:|integer-around| :|number| 42 nil)))

    ;; (defmethod (setf accessor) ...)
    (eval* "(defgeneric (setf custom-prop) (new-val obj))" :package :my-app)
    (eval* "(defmethod (setf custom-prop) (new-val (obj cons))
              (setf (car obj) new-val))"
           :package :my-app)
    (assert (= (eval* "(let ((cell (cons 1 2)))
                         (setf (custom-prop cell) 99)
                         (car cell))"
                      :package :my-app)
               99))

    ;; :method-combination +
    (eval* "(defgeneric total-score (x) (:method-combination +))" :package :my-app)
    (eval* "(defmethod total-score + ((x number)) x)" :package :my-app)
    (eval* "(defmethod total-score + ((x integer)) (* x 10))" :package :my-app)
    (assert (= (eval* "(total-score 5)" :package :my-app) 55))

    ;; =========================================================
    ;; O. Standard Macros Verification: DEFTYPE, DEFSETF,
    ;;    DEFINE-SETF-EXPANDER, DEFINE-COMPILER-MACRO,
    ;;    DEFINE-SYMBOL-MACRO, DEFINE-MODIFY-MACRO, DEFMACRO
    ;; =========================================================
    ;; deftype
    (eval* "(deftype small-int () '(integer 0 100))" :package :my-app)
    (assert (eval* "(typep 50 'small-int)" :package :my-app))
    (assert (not (eval* "(typep 200 'small-int)" :package :my-app)))

    ;; defsetf (short form)
    (eval* "(defun box-val (b) (car b))" :package :my-app)
    (eval* "(defun set-box-val (b v) (setf (car b) v))" :package :my-app)
    (eval* "(defsetf box-val set-box-val)" :package :my-app)
    (assert (= (eval* "(let ((b (list 10))) (setf (box-val b) 25) (box-val b))" :package :my-app) 25))

    ;; define-setf-expander
    (eval* "(defun first-elem (lst) (car lst))" :package :my-app)
    (eval* "(define-setf-expander first-elem (place &environment env)
              (multiple-value-bind (dummies vals newval setter getter)
                  (get-setf-expansion place env)
                (declare (ignore newval setter))
                (let ((store (gensym \"STORE\")))
                  (values dummies
                          vals
                          (list store)
                          `(progn (rplaca ,getter ,store) ,store)
                          `(car ,getter)))))"
           :package :my-app)
    (assert (= (eval* "(let ((x (list 1 2))) (setf (first-elem x) 77) (first-elem x))" :package :my-app) 77))

    ;; define-compiler-macro
    (eval* "(defun cube-num (x) (* x x x))" :package :my-app)
    (eval* "(define-compiler-macro cube-num (&whole form x)
              (if (numberp x) (* x x x) form))"
           :package :my-app)
    (assert (= (eval* "(cube-num 3)" :package :my-app) 27))

    ;; define-symbol-macro
    (eval* "(defvar *backing-var* 123)" :package :my-app)
    (eval* "(define-symbol-macro sym-alias *backing-var*)" :package :my-app)
    (assert (= (eval* "sym-alias" :package :my-app) 123))
    (assert (= (eval* "(let ((*backing-var* 456)) sym-alias)" :package :my-app) 456))

    ;; define-modify-macro
    (eval* "(define-modify-macro multf (factor) *)" :package :my-app)
    (assert (= (eval* "(let ((n 6)) (multf n 7) n)" :package :my-app) 42))

    ;; defmacro with &body and &environment
    (eval* "(defmacro with-doubled-var ((var init) &body body &environment env)
              (declare (ignore env))
              `(let ((,var (* 2 ,init)))
                 ,@body))"
           :package :my-app)
    (assert (= (eval* "(with-doubled-var (v 21) (+ v 1))" :package :my-app) 43))

    ;; =========================================================
    ;; P. Package Macros Verification: DEFPACKAGE / DEFPACKAGE*
    ;;    and DO-SYMBOLS / DO-EXTERNAL-SYMBOLS hygiene
    ;; =========================================================
    (when (find-package :pkg-test-dest) (delete-package :pkg-test-dest))
    (when (find-package :pkg-test-src-1) (delete-package :pkg-test-src-1))
    (when (find-package :pkg-test-src-2) (delete-package :pkg-test-src-2))
    (eval* "(defpackage :pkg-test-src-1
              (:use :cl)
              (:export #:shared-sym #:only-in-1))"
           :package :my-app)
    (eval* "(defpackage* :pkg-test-src-2
              (:use :cl)
              (:case-mode :dialect)
              (:export #:shared-sym #:only-in-2))"
           :package :my-app)
    (eval* "(defpackage* :pkg-test-dest
              (:use :cl :lisp-case :pkg-test-src-1)
              (:case-mode :dialect)
              (:shadow #:local-shadow)
              (:shadowing-import-from :pkg-test-src-2 #:shared-sym)
              (:import-from :pkg-test-src-2 #:only-in-2)
              (:export #:exported-fn #:shared-sym))"
           :package :my-app)
    (assert (eq (package-case-mode :pkg-test-dest) :dialect))
    (assert (eq (find-symbol "shared-sym" :pkg-test-dest)
                (find-symbol "shared-sym" :pkg-test-src-2)))
    (assert (eq (find-symbol "only-in-2" :pkg-test-dest)
                (find-symbol "only-in-2" :pkg-test-src-2)))
    ;; Verify external symbols via do-external-symbols
    (let ((ext nil))
      (do-external-symbols (s :pkg-test-dest)
        (push (symbol-name s) ext))
      (assert (= (length ext) 2))
      (assert (member "exported-fn" ext :test #'string=))
      (assert (member "shared-sym" ext :test #'string=)))
    ;; Verify defstruct* with suppressed predicate/copier and custom constructor
    ;; does not leak unrequested helper symbols into do-symbols
    (eval* "(defstruct* (clean-rec (:constructor make-clean) (:predicate nil) (:copier nil)) field-a)"
           :package :pkg-test-dest)
    (let ((owned nil))
      (do-symbols (s :pkg-test-dest)
        (when (eq (symbol-package s) (find-package :pkg-test-dest))
          (push (symbol-name s) owned)))
      (assert (member "clean-rec" owned :test #'string=))
      (assert (member "make-clean" owned :test #'string=))
      (assert (member "clean-rec-field-a" owned :test #'string=))
      (assert (not (member "make-clean-rec" owned :test #'string-equal)))
      (assert (not (member "clean-rec-p" owned :test #'string-equal)))
      (assert (not (member "copy-clean-rec" owned :test #'string-equal))))
    (delete-package :pkg-test-dest)
    (delete-package :pkg-test-src-1)
    (delete-package :pkg-test-src-2)

    ;; =========================================================
    ;; Q. REPL Integration: (lisp-case:repl)
    ;; =========================================================
    (let ((prior-pkg *package*)
          (prior-rt *readtable*)
          (was-patched (eq (fdefinition 'sb-impl::output-symbol)
                           #'lisp-case:lisp-case-output-symbol)))
      (let* ((input-str (format nil "~%~%(in-package* :my-app)~%(defun repl-foo (x) (car x))~%(repl-foo '(99 100))~%)~%(+ 10 20)~%"))
             (out-str (with-output-to-string (out)
                        (with-input-from-string (in input-str)
                          (let ((*package* (find-package :legacy-pkg)))
                            (lisp-case:repl :in in :out out :install-printer t))))))
        ;; Banner printed active package and mode
        (assert (search "lisp-case REPL" out-str))
        ;; (in-package* :my-app) switched package so repl-foo was interned as |repl-foo| in :my-app
        (assert (fboundp 'my-app::|repl-foo|))
        (assert (= (funcall (symbol-function 'my-app::|repl-foo|) '(7 8)) 7))
        ;; Read error on unmatched ')' recovered and evaluated (+ 10 20) -> 30
        (assert (search "Reader error:" out-str))
        (assert (search "30" out-str))
        ;; Restored *package*, *readtable*, and printer patch state on exit
        (assert (eq *package* prior-pkg))
        (assert (eq *readtable* prior-rt))
        (assert (eq (eq (fdefinition 'sb-impl::output-symbol)
                        #'lisp-case:lisp-case-output-symbol)
                    was-patched))))

    ;; install-repl-patch / uninstall-repl-patch idempotency and EOF signaling
    (let ((orig sb-int:*repl-read-form-fun*))
      (unwind-protect
           (progn
             (install-repl-patch)
             (install-repl-patch) ; idempotent
             (let ((*package* (find-package :my-app)))
               (with-input-from-string (in "(defun patched-repl-fn (x) (car x))")
                 (let ((form (funcall sb-int:*repl-read-form-fun* in *standard-output*)))
                   (assert (equal form '(cl:defun my-app::|patched-repl-fn| (my-app::|x|) (cl:car my-app::|x|))))))
               (with-input-from-string (in "")
                 (assert (eq (handler-case
                                 (funcall sb-int:*repl-read-form-fun* in *standard-output*)
                               (end-of-file () :eof-signaled))
                             :eof-signaled))))
             (uninstall-repl-patch)
             (uninstall-repl-patch)
             (assert (eq sb-int:*repl-read-form-fun* orig)))
        (uninstall-repl-patch)))

    ;; =========================================================
    ;; R. Polish: read-from-string* :allow-trailing, :start/:end,
    ;;    and in-package arity check in read-dialect-file-forms
    ;; =========================================================
    (assert (eq (read-from-string* "  foo  " :package :my-app :start 2 :end 5) 'my-app::|foo|))
    (assert (eq (read-from-string* "  foo  " :package :my-app :start 2) 'my-app::|foo|))
    (assert (eq (read-from-string* "  foo  " :package :my-app :end 5) 'my-app::|foo|))
    (assert (eq (read-from-string* "foo bar" :package :my-app :allow-trailing t)
                'my-app::|foo|))
    (assert (eq (read-from-string* "  foo   " :package :my-app :allow-trailing nil)
                'my-app::|foo|))
    (assert (eq (handler-case
                    (read-from-string* "foo bar" :package :my-app :allow-trailing nil)
                  (error () :errored)
                  (:no-error (&rest r) (declare (ignore r)) :ok))
                :errored))
    (assert (eq (handler-case
                    (with-input-from-string (s "(in-package)")
                      (lisp-case::read-dialect-file-forms s))
                  (error () :errored)
                  (:no-error (&rest r) (declare (ignore r)) :ok))
                :errored))
    ;; Missing package in read-dialect-file-forms signals error naming the missing package designator
    (let ((missing-err nil))
      (assert (eq (handler-case
                      (with-input-from-string (s "(in-package :non-existent-pkg-xyz-999)")
                        (lisp-case::read-dialect-file-forms s))
                    (error (e)
                      (setf missing-err (princ-to-string e))
                      :errored)
                    (:no-error (&rest r) (declare (ignore r)) :ok))
                  :errored))
      (assert (search "NON-EXISTENT-PKG-XYZ-999" missing-err :test #'char-equal)))
    ;; read-from-string* nil-on-empty, :eof-value, and :eof-error-p
    (assert (null (read-from-string* "")))
    (assert (null (read-from-string* "   ")))
    (assert (eq (read-from-string* "" :eof-value :my-eof) :my-eof))
    (assert (eq (handler-case (read-from-string* "" :eof-error-p t)
                  (end-of-file () :eof)
                  (error () :other))
                :eof))

    ;; Package that does not :use :cl gets user symbol for car, not cl:car
    (when (find-package :no-cl-use-pkg) (delete-package :no-cl-use-pkg))
    (unwind-protect
         (progn
           (eval* "(defpackage* :no-cl-use-pkg (:use :lisp-case) (:case-mode :dialect))" :package :my-app)
           (let ((sym (read-from-string* "car" :package :no-cl-use-pkg)))
             (assert (eq (symbol-package sym) (find-package :no-cl-use-pkg)))
             (assert (string= (symbol-name sym) "car"))
             (assert (not (eq sym 'cl:car)))))
      (when (find-package :no-cl-use-pkg) (delete-package :no-cl-use-pkg)))

    ;; eval-when (:compile-toplevel) containing defpackage* and in-package*
    (when (find-package :eval-when-pkg-test) (delete-package :eval-when-pkg-test))
    (unwind-protect
         (let ((*package* *package*))
           (with-input-from-string (s "
(eval-when (:compile-toplevel)
  (defpackage* :eval-when-pkg-test (:use :cl :lisp-case) (:case-mode :dialect))
  (in-package* :eval-when-pkg-test))
(defun my-fn (x) x)
")
             (let ((forms (lisp-case::read-dialect-file-forms s)))
               (assert (find-package :eval-when-pkg-test))
               (assert (eq (package-case-mode :eval-when-pkg-test) :dialect))
               (let ((fn-form (car (last forms))))
                 (assert (eq (second fn-form) (find-symbol "my-fn" :eval-when-pkg-test)))))))
      (when (find-package :eval-when-pkg-test) (delete-package :eval-when-pkg-test)))

    ;; repl stream/reader error recovery
    (with-input-from-string (in "(+ 1 2) invalid) (+ 3 4)")
      (let ((out (make-string-output-stream)))
        (lisp-case:repl :in in :out out :install-printer nil)
        (let ((output (get-output-stream-string out)))
          (assert (search "Reader error" output))
          (assert (search "3" output))
          (assert (search "7" output)))))

    ;; with-standard-io-syntax binds *package* to CL-USER (:legacy), while explicit :package uses dialect mode
    (with-standard-io-syntax
      (assert (eq (read-from-string* "foo") 'cl-user::foo))
      (assert (eq (read-from-string* "foo" :package :my-app) 'my-app::|foo|)))
    ;; Package and symbol created entirely from EVAL* strings: the keyword
    ;; :evalonly-pkg exists nowhere else, so the dialect reader must intern it
    ;; as :|evalonly-pkg| (no uppercase keyword to fall back to) and the
    ;; package gets that exact lowercase name.
    (assert (null (find-symbol "EVALONLY-PKG" :keyword)))
    (let ((made (eval* "(progn (defpackage* :evalonly-pkg (:use) (:case-mode :dialect))
                               (intern \"zed\" :evalonly-pkg))"
                       :package :my-app)))
      (unwind-protect
           (progn
             (assert (find-package "evalonly-pkg"))
             (assert (null (find-package "EVALONLY-PKG")))
             (assert (eq (package-case-mode "evalonly-pkg") :dialect))
             (assert (eq (read-from-string* "evalonly-pkg::zed" :package :my-app) made)))
        (delete-package "evalonly-pkg")))
    ;; defpackage* string-name vs keyword-name semantics in dialect and legacy modes
    (dolist (name '("str-pkg-lower" "STR-PKG-UPPER" "str-pkg-kw" "STR-PKG-KW" "STR-PKG-LEG" "str-pkg-leg-str"))
      (when (find-package name) (delete-package name)))
    (unwind-protect
         (progn
           ;; From :dialect mode: keyword follows dialect case, strings stay verbatim
           (eval* "(defpackage* \"str-pkg-lower\" (:use) (:case-mode :dialect))" :package :my-app)
           (eval* "(defpackage* \"STR-PKG-UPPER\" (:use) (:case-mode :dialect))" :package :my-app)
           (eval* "(defpackage* :str-pkg-kw (:use) (:case-mode :dialect))" :package :my-app)
           (assert (find-package "str-pkg-lower"))
           (assert (find-package "STR-PKG-UPPER"))
           (assert (find-package "str-pkg-kw"))
           (assert (null (find-package "STR-PKG-KW")))
           (assert (eq (package-case-mode "str-pkg-lower") :dialect))
           (assert (eq (package-case-mode "STR-PKG-UPPER") :dialect))
           (assert (eq (package-case-mode "str-pkg-kw") :dialect))
           ;; From :legacy mode: keyword upcases, lowercase string stays lowercase
           (eval* "(defpackage* :str-pkg-leg (:use) (:case-mode :dialect))" :package :legacy-pkg)
           (eval* "(defpackage* \"str-pkg-leg-str\" (:use) (:case-mode :dialect))" :package :legacy-pkg)
           (assert (find-package "STR-PKG-LEG"))
           (assert (find-package "str-pkg-leg-str"))
           (assert (eq (package-case-mode "STR-PKG-LEG") :dialect))
           (assert (eq (package-case-mode "str-pkg-leg-str") :dialect)))
      (dolist (name '("str-pkg-lower" "STR-PKG-UPPER" "str-pkg-kw" "STR-PKG-KW" "STR-PKG-LEG" "str-pkg-leg-str"))
        (when (find-package name) (delete-package name))))

    ;; (in-package "CL-USER") vs (in-package :cl-user) vs (in-package 'cl-user)
    ;; in both :dialect and :legacy modes, independent of execution order
    (dolist (mode-pkg (list :my-app :legacy-pkg))
      (let ((*package* (find-package mode-pkg)))
        (with-input-from-string (s "(in-package \"CL-USER\")")
          (let ((forms (lisp-case::read-dialect-file-forms s)))
            (assert (equal forms '((cl:in-package "CL-USER"))))
            (assert (eq *package* (find-package :cl-user)))))
        (setf *package* (find-package mode-pkg))
        (with-input-from-string (s "(in-package :cl-user)")
          (let ((forms (lisp-case::read-dialect-file-forms s)))
            (assert (equal (length forms) 1))
            (assert (eq *package* (find-package :cl-user)))))
        (setf *package* (find-package mode-pkg))
        (assert (eq (handler-case
                        (with-input-from-string (s "(in-package 'cl-user)")
                          (lisp-case::read-dialect-file-forms s))
                      (error () :errored)
                      (:no-error (&rest r) (declare (ignore r)) :ok))
                    :errored))))

    ;; in-package / in-package* order independence with fresh uninterned keyword
    (let ((pkg-name (gensym "FRESH-IN-PKG-")))
      (make-package pkg-name :use nil)
      (unwind-protect
           (let ((kw-str (string-downcase (string pkg-name))))
             ;; In :my-app (dialect mode), reading :kw-str creates lowercase keyword
             (let ((*package* (find-package :my-app)))
               (with-input-from-string (s (format nil "(in-package :~A)" kw-str))
                 (let ((forms (lisp-case::read-dialect-file-forms s)))
                   (assert (equal (length forms) 1))
                   (assert (eq *package* (find-package pkg-name)))))))
        (delete-package pkg-name)))

    ;; in-package* macro expansion with case-insensitive package finding
    (let ((pkg-name (gensym "FRESH-IN-PKG-MACRO-")))
      (make-package pkg-name :use nil)
      (unwind-protect
           (let* ((kw (intern (string-downcase (string pkg-name)) :keyword))
                  (form (macroexpand-1 `(in-package* ,kw))))
             (assert (equal form `(cl:in-package ,(string pkg-name)))))
        (delete-package pkg-name)))

    ;; Mixed-case package-name resolution with case-mismatched package designators
    (when (find-package "MixedCaseIndicatorPkg")
      (delete-package "MixedCaseIndicatorPkg"))
    (unwind-protect
         (progn
           (eval* "(defpackage* \"MixedCaseIndicatorPkg\" (:use :cl) (:case-mode :dialect) (:export #:exported-fn))" :package :my-app)
           (eval* "(in-package* \"MixedCaseIndicatorPkg\")" :package :my-app)
           (let ((p (find-package "MixedCaseIndicatorPkg")))
             (intern "internal-fn" p))
           (assert (eq (package-case-mode "MixedCaseIndicatorPkg") :dialect))
           (assert (eq (package-case-mode "mixedcaseindicatorpkg") :dialect))
           (assert (eq (package-case-mode :|mixedcaseindicatorpkg|) :dialect))
           ;; Resolving from :my-app (dialect mode) with lowercase qualifier
           (let ((sym (read-from-string* "mixedcaseindicatorpkg:exported-fn" :package :my-app)))
             (assert (eq (symbol-package sym) (find-package "MixedCaseIndicatorPkg")))
             (assert (string= (symbol-name sym) "exported-fn")))
           ;; Internal symbol access with double-colon
           (let ((sym (read-from-string* "mixedcaseindicatorpkg::internal-fn" :package :my-app)))
             (assert (eq (symbol-package sym) (find-package "MixedCaseIndicatorPkg")))
             (assert (string= (symbol-name sym) "internal-fn")))
           ;; Resolving from :legacy-pkg (legacy mode) with lowercase qualifier
           (let ((sym (read-from-string* "mixedcaseindicatorpkg::|internal-fn|" :package :legacy-pkg)))
             (assert (eq (symbol-package sym) (find-package "MixedCaseIndicatorPkg")))
             (assert (string= (symbol-name sym) "internal-fn"))))
      (when (find-package "MixedCaseIndicatorPkg")
        (delete-package "MixedCaseIndicatorPkg")))

    ;; Package nickname resolution in find-package-case-insensitive
    (when (find-package "NicknameTestPkg")
      (delete-package "NicknameTestPkg"))
    (unwind-protect
         (progn
           (eval* "(defpackage* \"NicknameTestPkg\" (:nicknames \"NickPkg\" \"np\") (:use :cl) (:case-mode :dialect) (:export #:exported-fn))" :package :my-app)
           (assert (eq (symbol-package (read-from-string* "nickpkg:exported-fn" :package :my-app))
                       (find-package "NicknameTestPkg")))
           (assert (eq (symbol-package (read-from-string* "NICKPKG:exported-fn" :package :my-app))
                       (find-package "NicknameTestPkg")))
           (assert (eq (symbol-package (read-from-string* "np:exported-fn" :package :my-app))
                       (find-package "NicknameTestPkg")))
           (assert (eq (symbol-package (read-from-string* "NP:exported-fn" :package :my-app))
                       (find-package "NicknameTestPkg"))))
      (when (find-package "NicknameTestPkg")
        (delete-package "NicknameTestPkg")))

    ;; *struct-aliases* dead package pruning on deleted packages
    (let ((temp-pkg (make-package (gensym "TEMP-STRUCT-PKG-") :use '(:cl :lisp-case))))
      (unwind-protect
           (progn
             (eval* "(defstruct* (temp-prune-st (:conc-name tp-)) (slot-a 1))" :package temp-pkg)
             (let ((st-sym (find-symbol "TEMP-PRUNE-ST" temp-pkg)))
               (assert (gethash (cons temp-pkg st-sym) lisp-case::*struct-aliases*)))
             ;; Delete package
             (delete-package temp-pkg)
             (assert (null (package-name temp-pkg)))
             ;; Defining another struct triggers pruning of deleted package entries
             (eval* "(defstruct* prune-trigger (x 0))" :package :my-app)
             (let ((dead-count 0))
               (maphash (lambda (k v)
                          (declare (ignore v))
                          (when (and (consp k)
                                     (packagep (car k))
                                     (null (package-name (car k))))
                            (incf dead-count)))
                        lisp-case::*struct-aliases*)
               (assert (zerop dead-count))))
        (when (and (packagep temp-pkg) (package-name temp-pkg))
          (delete-package temp-pkg))))

    ;; No :dialect nickname collision hazard on :lisp-case
    (assert (null (find-package :dialect)))

    ;; install-simple-mode (the CL3 :invert trick on a temporary readtable)
    (let ((rt (copy-readtable nil)))
      (assert (eq (install-simple-mode rt) rt))
      (assert (eq (readtable-case rt) :invert)))

    ;; S. Speed-3 defstruct* compilation: zero compiler notes and zero warnings
    ;; Covers standard struct, (:type vector) :named (:copier nil), (:conc-name nil),
    ;; custom keyword constructor, (:print-object ...), and (:print-function ...)
    ;; under (declaim (optimize (speed 3) (safety 0))).
    (when (find-package :speed3-struct-test)
      (delete-package :speed3-struct-test))
    (let ((notes nil)
          (warnings nil))
      (uiop:with-temporary-file (:pathname src :type "lisp")
        (with-open-file (out src :direction :output :if-exists :supersede)
          (write-line "(defpackage* :speed3-struct-test (:use :cl :lisp-case) (:case-mode :dialect))" out)
          (write-line "(in-package* :speed3-struct-test)" out)
          (write-line "(declaim (optimize (speed 3) (safety 0)))" out)
          (write-line "(defstruct* s3-point (x 0 :type (signed-byte 32)) (y 0 :type (signed-byte 32)))" out)
          (write-line "(defstruct* (s3-vec (:type vector) :named (:copier nil) (:constructor make-s3v)) (u 0 :type (signed-byte 32)) (v 0 :type (signed-byte 32)))" out)
          (write-line "(defstruct* (s3-bare (:conc-name nil)) (bare-val 0 :type (signed-byte 32)))" out)
          (write-line "(defstruct* (s3-po (:print-object (lambda (o s) (format s \"#<PO ~D>\" (s3-po-v o))))) (v 0 :type (signed-byte 32)))" out)
          (write-line "(defstruct* (s3-pf (:print-function (lambda (o s d) (declare (ignore d)) (format s \"#<PF ~D>\" (s3-pf-v o))))) (v 0 :type (signed-byte 32)))" out)
          (write-line "(defun sum-s3 (p v b po pf)" out)
          (write-line "  (declare (type s3-point p) (type s3-bare b) (type s3-po po) (type s3-pf pf))" out)
          (write-line "  (+ (s3-point-x p) (s3-point-y p) (the (signed-byte 32) (s3-vec-u v)) (bare-val b) (s3-po-v po) (s3-pf-v pf)))" out))
        (let ((fasl nil))
          (unwind-protect
               (progn
                 (handler-bind ((sb-ext:compiler-note
                                  (lambda (c) (push c notes) (muffle-warning c)))
                                (warning
                                  (lambda (w) (push w warnings))))
                   (setf fasl (compile-file* src :verbose nil)))
                 (assert (null notes) () "Unexpected compiler notes: ~S" (nreverse notes))
                 (assert (null warnings) () "Unexpected warnings: ~S" (nreverse warnings))
                 (load* fasl)
                 (assert (= (eval* "(sum-s3 (make-s3-point :x 10 :y 20) (make-s3v :u 3 :v 4) (make-s3-bare :bare-val 5) (make-s3-po :v 6) (make-s3-pf :v 7))"
                                   :package :speed3-struct-test)
                            51))
                 (assert (string= (eval* "(princ-to-string (make-s3-po :v 9))" :package :speed3-struct-test) "#<PO 9>"))
                 (assert (string= (eval* "(princ-to-string (make-s3-pf :v 11))" :package :speed3-struct-test) "#<PF 11>")))
            (uiop:delete-file-if-exists fasl)
            (when (find-package :speed3-struct-test)
              (delete-package :speed3-struct-test)))))

    ;; T. Uppercase defstruct* slot-type propagation & CL-named slots under speed 3
    (when (find-package :speed3-upper-test)
      (delete-package :speed3-upper-test))
    (let ((notes nil)
          (warnings nil))
      (uiop:with-temporary-file (:pathname src :type "lisp")
        (with-open-file (out src :direction :output :if-exists :supersede)
          (write-line "(defpackage* :speed3-upper-test (:use :cl :lisp-case) (:case-mode :dialect))" out)
          (write-line "(in-package* :speed3-upper-test)" out)
          (write-line "(declaim (optimize (speed 3) (safety 0)))" out)
          (write-line "(defstruct* POINT (X 0 :type (signed-byte 32)))" out)
          (write-line "(defstruct* (c) char case)" out)
          (write-line "(defun bump-point (p delta)" out)
          (write-line "  (declare (type POINT p) (type (signed-byte 32) delta))" out)
          (write-line "  (setf (POINT-x p) (+ (POINT-x p) delta)))" out)
          (write-line "(defun read-c (obj) (list (c-char obj) (c-case obj)))" out))
        (let ((fasl nil))
          (unwind-protect
               (progn
                 (handler-bind ((sb-ext:compiler-note
                                  (lambda (c) (push c notes) (muffle-warning c)))
                                (warning
                                  (lambda (w) (push w warnings))))
                   (setf fasl (compile-file* src :verbose nil)))
                 (assert (null notes) () "Unexpected compiler notes: ~S" (nreverse notes))
                 (assert (null warnings) () "Unexpected warnings: ~S" (nreverse warnings))
                 (load* fasl)
                 (assert (= (eval* "(let ((p (make-POINT :x 10))) (bump-point p 5) (POINT-x p))"
                                   :package :speed3-upper-test)
                            15))
                 (assert (compiler-macro-function (find-symbol "POINT-x" :speed3-upper-test)))
                 (assert (compiler-macro-function `(setf ,(find-symbol "POINT-x" :speed3-upper-test))))
                 (assert (sb-int:info :function :source-transform (find-symbol "POINT-X" :speed3-upper-test)))
                 (assert (equal (eval* "(read-c (make-c :char #\\a :case :upper))"
                                       :package :speed3-upper-test)
                                '(#\a :|upper|))))
            (uiop:delete-file-if-exists fasl)
            (when (find-package :speed3-upper-test)
              (delete-package :speed3-upper-test))))))

    ;; U. Custom keyword constructor (:constructor %name) without lambda list:
    ;;    cross-file FASL identity, compiler-macro/funcall/dynamic calls,
    ;;    fresh-subprocess FASL loading, and compiler-macro slot-keyword refresh.
    (when (find-package :ctor-fasl-test)
      (delete-package :ctor-fasl-test))
    (uiop:with-temporary-file (:pathname src-a :type "lisp")
      (uiop:with-temporary-file (:pathname src-b :type "lisp")
        (with-open-file (out src-a :direction :output :if-exists :supersede)
          (write-line "(defpackage* :ctor-fasl-test (:use :cl :lisp-case) (:case-mode :dialect))" out)
          (write-line "(in-package* :ctor-fasl-test)" out)
          (write-line "(defstruct* (cf-node (:constructor %make-cf-node)) key val)" out)
          (write-line "(defun make-cf-in-a (k v) (%make-cf-node :key k :val v))" out))
        (with-open-file (out src-b :direction :output :if-exists :supersede)
          (write-line "(in-package* :ctor-fasl-test)" out)
          (write-line "(defun make-cf-in-b (k v) (%make-cf-node :key k :val v))" out)
          (write-line "(defun make-cf-via-funcall (k v) (funcall #'%make-cf-node :KEY k :val v))" out)
          (write-line "(defun make-cf-dynamic (k1 v1 k2 v2) (%make-cf-node k1 v1 k2 v2))" out))
        (let ((fasl-a nil)
              (fasl-b nil))
          (unwind-protect
               (progn
                 (setf fasl-a (compile-file* src-a :verbose nil))
                 (load* fasl-a)
                 (setf fasl-b (compile-file* src-b :verbose nil))
                 (load* fasl-b)
                 (assert (equal (eval* "(let ((n1 (make-cf-in-a 1 2))
                                              (n2 (make-cf-in-b 3 4))
                                              (n3 (make-cf-via-funcall 5 6))
                                              (n4 (make-cf-dynamic :KEY 7 :|val| 8)))
                                          (list (cf-node-key n1) (cf-node-val n1)
                                                (cf-node-key n2) (cf-node-val n2)
                                                (cf-node-key n3) (cf-node-val n3)
                                                (cf-node-key n4) (cf-node-val n4)))"
                                       :package :ctor-fasl-test)
                                '(1 2 3 4 5 6 7 8)))
                 ;; Cross-process verification: load both FASLs in a fresh SBCL
                 (let* ((cmd (append (fresh-sbcl-command "--eval" "(require :asdf)")
                                     (registry-arguments "lisp-case")
                                     (list "--eval" "(asdf:load-system :lisp-case :verbose nil)"
                                           "--eval" (format nil "(load ~S)" (namestring fasl-a))
                                           "--eval" (format nil "(load ~S)" (namestring fasl-b))
                                           "--eval" "(let ((n1 (funcall (find-symbol \"make-cf-in-a\" :ctor-fasl-test) 1 2))
                                                           (n2 (funcall (find-symbol \"make-cf-in-b\" :ctor-fasl-test) 3 4))
                                                           (n3 (funcall (find-symbol \"make-cf-via-funcall\" :ctor-fasl-test) 5 6))
                                                           (n4 (funcall (find-symbol \"make-cf-dynamic\" :ctor-fasl-test) :KEY 7 :|val| 8))
                                                           (k (find-symbol \"cf-node-key\" :ctor-fasl-test))
                                                           (v (find-symbol \"cf-node-val\" :ctor-fasl-test)))
                                                       (assert (equal (list (funcall k n1) (funcall v n1)) '(1 2)))
                                                       (assert (equal (list (funcall k n2) (funcall v n2)) '(3 4)))
                                                       (assert (equal (list (funcall k n3) (funcall v n3)) '(5 6)))
                                                       (assert (equal (list (funcall k n4) (funcall v n4)) '(7 8))))"))))
                   (multiple-value-bind (out err exit-code)
                       (uiop:run-program cmd :output :string :error-output :string :ignore-error-status t)
                     (assert (zerop exit-code) ()
                             "Fresh SBCL failed on cross-file (:constructor %name) FASLs: ~A~%Output: ~A"
                             err out)))
                 ;; Refresh: re-aliasing with an added slot must replace the
                 ;; compiler macro's slot-keywords (no stale COMPILER-MACRO-FUNCTION guard).
                 (let* ((pkg (find-package :ctor-fasl-test))
                        (d (find-symbol "%make-cf-node" pkg))
                        (raw (lisp-case::raw-constructor-symbol
                              pkg (find-symbol "cf-node" pkg) d))
                        (expand (lambda ()
                                  (funcall (compiler-macro-function d)
                                           (list d :|EXTRA| 1) nil))))
                   (assert (eq raw (first (funcall expand))))
                   (assert (eq (second (funcall expand)) :|EXTRA|))
                   (lisp-case::alias-constructor pkg d raw '(|key| |val| |extra|))
                   (assert (eq (second (funcall expand)) :|extra|)
                           () "alias-constructor did not refresh the compiler macro")))
            (uiop:delete-file-if-exists fasl-a)
            (uiop:delete-file-if-exists fasl-b)
            (when (find-package :ctor-fasl-test)
              (delete-package :ctor-fasl-test))))))

    ;; =========================================================
    ;; V. Regression suite: compile-file* with the printer patch active,
    ;;    single-pass load*, partial escapes, printer shadowing and edge
    ;;    tokens, defstruct* clashes/redefinition/docstrings, API guards.
    ;; =========================================================

    ;; V1. compile-file* in MixedCasePkg while the printer patch is installed
    (unwind-protect
         (progn
           (install-printer-patch)
           (uiop:with-temporary-file (:pathname src :type "lisp")
             (with-open-file (out src :direction :output :if-exists :supersede)
               (write-line "(in-package :mixedcasepkg)" out)
               (write-line "(defun mc-add (a b) (+ a b))" out))
             (let ((fasl (compile-file* src :verbose nil)))
               (unwind-protect
                    (progn
                      (assert (probe-file fasl))
                      (load* fasl)
                      (assert (= (eval* "(mc-add 20 22)" :package "MixedCasePkg") 42)))
                 (uiop:delete-file-if-exists fasl))))
           ;; *print-readably* escapes lowercase package prefixes
           (let ((*package* (find-package :legacy-pkg))
                 (*print-readably* t))
             (assert (string= (prin1-to-string (intern "bar" "MixedCasePkg"))
                              "|MixedCasePkg|::|bar|"))))
      (uninstall-printer-patch))
    ;; compile-file* preserves shared uninterned symbols (*print-circle* t)
    (uiop:with-temporary-file (:pathname src :type "lisp")
      (with-open-file (out src :direction :output :if-exists :supersede)
        (write-line "(in-package :my-app)" out)
        (write-line "(defun shared-uninterned-pair () '(#1=#:g . #1#))" out))
      (let ((fasl (compile-file* src :verbose nil)))
        (unwind-protect
             (progn
               (load* fasl)
               (let ((pair (eval* "(shared-uninterned-pair)" :package :my-app)))
                 (assert (eq (car pair) (cdr pair)))
                 (assert (null (symbol-package (car pair))))))
          (uiop:delete-file-if-exists fasl))))

    ;; V2. load* evaluates form by form, binds *load-pathname*/*load-truename*
    (when (find-package :load-order-test) (delete-package :load-order-test))
    (defpackage* :load-order-test (:use :cl :lisp-case) (:case-mode :dialect))
    (unwind-protect
         (uiop:with-temporary-file (:pathname src :type "lisp")
           (with-open-file (out src :direction :output :if-exists :supersede)
             (write-line "(defparameter *pre-pkg* (package-name *package*))" out)
             (write-line "(in-package :load-order-test)" out)
             (write-line "(defvar *ew-hits* 0)" out)
             (write-line "(eval-when (:compile-toplevel :load-toplevel :execute) (incf *ew-hits*))" out)
             (write-line "(defparameter *seen-load-path* *load-pathname*)" out)
             (write-line "(defparameter *seen-load-true* *load-truename*)" out))
           (let ((*package* (find-package :legacy-pkg)))
             (load* src)
             (assert (eq *package* (find-package :legacy-pkg)))
             (assert (string= (symbol-value (find-symbol "*PRE-PKG*" :legacy-pkg)) "LEGACY-PKG"))
             (assert (= (symbol-value (find-symbol "*ew-hits*" :load-order-test)) 1))
             (assert (equal (symbol-value (find-symbol "*seen-load-path*" :load-order-test))
                            (pathname src)))
             (assert (equal (symbol-value (find-symbol "*seen-load-true*" :load-order-test))
                            (truename src)))))
      (when (find-package :load-order-test) (delete-package :load-order-test)))

    ;; V3. Partial escapes and escaped package prefixes
    (assert (string= (symbol-name (read-from-string* "f\\oo" :package :legacy-pkg)) "FoO"))
    (assert (eq (read-from-string* ":f\\oo" :package :legacy-pkg) :|FoO|))
    (assert (string= (symbol-name (read-from-string* "#:f\\oo" :package :legacy-pkg)) "FoO"))
    (assert (string= (symbol-name (read-from-string* "#:|x|" :package :legacy-pkg)) "x"))
    (assert (eq (read-from-string* "|CL|:car" :package :my-app) 'cl:car))
    (when (find-package :c-escape-test) (delete-package :c-escape-test))
    (defpackage* :c-escape-test (:use :cl :lisp-case) (:case-mode :dialect))
    (unwind-protect
         (let ((s (read-from-string* "c||ar" :package :c-escape-test)))
           (assert (eq (symbol-package s) (find-package :c-escape-test)))
           (assert (string= (symbol-name s) "car")))
      (when (find-package :c-escape-test) (delete-package :c-escape-test)))
    (assert (eq (read-from-string* "c||ar" :package :legacy-pkg) 'cl:car))

    ;; V4. Printer round trips: shadowed lowercase CL symbol, CL:DEFSTRUCT, edge tokens
    (when (find-package :shadow-print-test) (delete-package :shadow-print-test))
    (defpackage* :shadow-print-test (:use :cl :lisp-case) (:case-mode :dialect))
    (unwind-protect
         (progn
           (install-printer-patch)
           (let* ((pkg (find-package :shadow-print-test))
                  (*package* pkg))
             (intern "car" pkg)
             (assert (eq (read-from-string* (prin1-to-string 'cl:car) :package pkg) 'cl:car))
             (assert (eq (read-from-string* (prin1-to-string 'cl:defstruct) :package pkg)
                         'cl:defstruct))
             (dolist (sym (list :|123| :|.| :|#a|
                                (intern "123" pkg) (intern "." pkg) (intern "#a" pkg)
                                (make-symbol "123") (make-symbol ".")))
               (let ((rt (read-from-string* (prin1-to-string sym) :package pkg)))
                 (if (null (symbol-package sym))
                     (progn
                       (assert (null (symbol-package rt)))
                       (assert (string= (symbol-name rt) (symbol-name sym))))
                     (assert (eq rt sym)))))))
      (uninstall-printer-patch)
      (when (find-package :shadow-print-test) (delete-package :shadow-print-test)))
    ;; Registered uppercase :dialect symbol round-trips from :legacy and :dialect packages
    (when (find-package :reg-print-test) (delete-package :reg-print-test))
    (defpackage* :reg-print-test (:use :cl :lisp-case) (:case-mode :dialect))
    (let* ((pkg (find-package :reg-print-test))
           (reg-up (intern "REGUP" pkg)))
      (unwind-protect
           (progn
             (register-resolution "regup" reg-up)
             (install-printer-patch)
             (let ((*package* (find-package :legacy-pkg)))
               (assert (eq (read-from-string* (prin1-to-string reg-up) :package :legacy-pkg) reg-up)))
             (let ((*package* pkg))
               (assert (string= (prin1-to-string reg-up) "regup"))
               (assert (eq (read-from-string* (prin1-to-string reg-up) :package pkg) reg-up))
               (intern "regup" pkg)
               (assert (eq (read-from-string* (prin1-to-string reg-up) :package pkg) reg-up))))
        (uninstall-printer-patch)
        (lisp-case::with-table-update (table lisp-case:*resolution-table*)
          (remhash "regup" table))
        (when (find-package :reg-print-test) (delete-package :reg-print-test))))
    ;; Registered mixed-case :legacy symbol round-trips across :legacy and :dialect packages
    (when (find-package :reg-legacy-print-test) (delete-package :reg-legacy-print-test))
    (defpackage* :reg-legacy-print-test (:use :cl :lisp-case) (:case-mode :dialect))
    (let* ((dia-pkg (find-package :reg-legacy-print-test))
           (leg-pkg (find-package :legacy-pkg))
           (reg-mixed (intern "RegMixed" leg-pkg)))
      (unwind-protect
           (progn
             (register-resolution "regmixed" reg-mixed)
             (install-printer-patch)
             (let ((*package* leg-pkg))
               (assert (string= (prin1-to-string reg-mixed) "|RegMixed|"))
               (assert (eq (read-from-string* (prin1-to-string reg-mixed) :package leg-pkg) reg-mixed)))
             (let ((*package* dia-pkg))
               (assert (string= (prin1-to-string reg-mixed) "regmixed"))
               (assert (eq (read-from-string* (prin1-to-string reg-mixed) :package dia-pkg) reg-mixed))
               (intern "regmixed" dia-pkg)
               (assert (string= (prin1-to-string reg-mixed) "LEGACY-PKG::|RegMixed|"))
               (assert (eq (read-from-string* (prin1-to-string reg-mixed) :package dia-pkg) reg-mixed))))
        (uninstall-printer-patch)
        (lisp-case::with-table-update (table lisp-case:*resolution-table*)
          (remhash "regmixed" table))
        (unintern reg-mixed leg-pkg)
        (when (find-package :reg-legacy-print-test) (delete-package :reg-legacy-print-test))))

    ;; V5. defstruct*: case-colliding slots, redefinition refresh, docstrings, odd args
    (when (find-package :struct-edge-test) (delete-package :struct-edge-test))
    (defpackage* :struct-edge-test (:use :cl :lisp-case) (:case-mode :dialect))
    (unwind-protect
         (let ((pkg (find-package :struct-edge-test)))
           (eval* "(defstruct* case-clash x X)" :package pkg)
           (eval* "(defun read-both-clash (o) (list (case-clash-x o) (case-clash-X o)))"
                  :package pkg)
           (assert (equal (eval* "(let ((o (make-case-clash :|x| 1 :|X| 2)))
                                    (list (case-clash-x o) (case-clash-X o) (read-both-clash o)))"
                                 :package pkg)
                          '(1 2 (1 2))))
           ;; Compiled direct calls exercise %constructor-compiler-macro and accessors
           (let ((ctor (find-symbol "make-case-clash" pkg))
                 (acc-low (find-symbol "case-clash-x" pkg))
                 (acc-up (find-symbol "case-clash-X" pkg)))
             (assert (equal (funcall (compile nil `(lambda ()
                                                     (let ((o (,ctor :|x| 3 :|X| 4)))
                                                       (list (,acc-low o) (,acc-up o))))))
                            '(3 4))))
           ;; Redefining a (:type vector) struct with swapped slots refreshes aliases
           (eval* "(defstruct* (swap-vec (:type vector)) |First| |Second|)" :package pkg)
           (assert (equal (eval* "(let ((v (make-swap-vec :first 10 :second 20)))
                                    (list (swap-vec-first v) (swap-vec-second v)))"
                                 :package pkg)
                          '(10 20)))
           (handler-bind ((warning #'muffle-warning))
             (eval* "(defstruct* (swap-vec (:type vector)) |Second| |First|)" :package pkg))
           (assert (equal (eval* "(let ((v (make-swap-vec :first 10 :second 20)))
                                    (list (funcall #'swap-vec-first v) (funcall #'swap-vec-second v)))"
                                 :package pkg)
                          '(10 20)))
           ;; User-replaced alias functions are preserved across repeated redefinitions
           (eval* "(defstruct* (user-fn-rec (:type vector)) |Val|)" :package pkg)
           (handler-bind ((warning #'muffle-warning))
             (eval* "(defun user-fn-rec-val (o) (declare (ignore o)) :user-fn)" :package pkg))
           (handler-bind ((warning #'muffle-warning))
             (eval* "(defstruct* (user-fn-rec (:type vector)) |Val|)" :package pkg))
           (assert (eq (eval* "(funcall #'user-fn-rec-val (make-user-fn-rec :val 1))" :package pkg)
                       :|user-fn|))
           (handler-bind ((warning #'muffle-warning))
             (eval* "(defstruct* (user-fn-rec (:type vector)) |Other|)" :package pkg))
           (assert (fboundp (find-symbol "user-fn-rec-val" pkg)))
           (assert (eq (eval* "(funcall #'user-fn-rec-val nil)" :package pkg)
                       :|user-fn|))
           ;; Docstring with :default-initargs
           (eval* "(defstruct* (doc-s (:default-initargs :x 1)) \"A doc.\" x)" :package pkg)
           (assert (= (eval* "(doc-s-x (make-doc-s))" :package pkg) 1))
           ;; :default-initargs prefers exact match on case-colliding slots
           (eval* "(defstruct* (clash-init (:default-initargs :|x| 1 :|X| 2)) x X)" :package pkg)
           (assert (equal (eval* "(let ((o (make-clash-init))) (list (clash-init-x o) (clash-init-X o)))"
                                 :package pkg)
                          '(1 2)))
           ;; defstruct* expansion contains no unreadable #<PACKAGE> literal
           (let ((*package* pkg)
                 (*print-readably* t))
             (assert (stringp (prin1-to-string (macroexpand-1 '(defstruct* readable-exp-s a))))))
           ;; Odd keyword list signals an error rather than fabricating NIL
           (assert (eq (handler-case (eval* "(funcall #'make-doc-s :x)" :package pkg)
                         (error () :errored))
                       :errored)))
      (when (find-package :struct-edge-test) (delete-package :struct-edge-test)))

    ;; V6. (setf package-case-mode) rejects unknown packages
    (assert (eq (handler-case (setf (package-case-mode :non-existent-mode-pkg-xyz) :dialect)
                  (error () :errored))
                :errored))
    (assert (eq (package-case-mode :non-existent-mode-pkg-xyz) :legacy))
    (assert (eq (package-case-mode nil) :legacy))

    ;; V7. make-dialect-client
    (assert (typep (make-dialect-client) 'dialect-client))

    ;; V8. read-dialect-file-forms matches operators by identity
    (when (find-package :bare-form-test) (delete-package :bare-form-test))
    (defpackage* :bare-form-test (:use) (:case-mode :dialect))
    (unwind-protect
         (let ((*package* (find-package :bare-form-test)))
           (with-input-from-string (s "(in-package :not-a-package-at-all 1 2 3)")
             (let ((forms (lisp-case::read-dialect-file-forms s)))
               (assert (= (length forms) 1))
               (assert (eq (first (first forms)) (find-symbol "in-package" :bare-form-test)))
               (assert (eq *package* (find-package :bare-form-test))))))
      (when (find-package :bare-form-test) (delete-package :bare-form-test)))

    ;; V9. with-dialect-reader leaves CL:*READTABLE* untouched during eval in load* and repl;
    ;;     load* honors :if-does-not-exist nil and eval-when in-package normalization.
    (assert (null (load* (merge-pathnames "definitely-missing-lisp-case-file.lisp"
                                          (uiop:temporary-directory))
                         :if-does-not-exist nil)))
    (assert (eq (handler-case
                    (load* (merge-pathnames "definitely-missing-lisp-case-file.lisp"
                                            (uiop:temporary-directory))
                           :if-does-not-exist t)
                  (file-error () :file-error))
                :file-error))
    (uiop:with-temporary-file (:pathname src :type "lisp")
      (with-open-file (out src :direction :output :if-exists :supersede)
        (write-line "(eval-when (:compile-toplevel :load-toplevel :execute) (in-package :mixedcasepkg))" out)
        (write-line "(defparameter *rt-case-seen* (readtable-case *readtable*))" out)
        (write-line "(defparameter *cl-read-car* (cl:read-from-string \"car\"))" out))
      (let ((*package* (find-package :legacy-pkg)))
        (assert (load* src :if-does-not-exist t))
        (assert (eq (symbol-value (find-symbol "*rt-case-seen*" "MixedCasePkg")) :upcase))
        (assert (eq (symbol-value (find-symbol "*cl-read-car*" "MixedCasePkg")) 'cl:car))))
    (with-input-from-string (in "(list (readtable-case *readtable*) (eq (cl:read-from-string \"car\") 'cl:car))")
      (let ((out (make-string-output-stream)))
        (let ((*package* (find-package :my-app)))
          (lisp-case:repl :in in :out out :install-printer nil))
        (assert (search "(:UPCASE T)" (get-output-stream-string out)))))
    (with-input-from-string (in "(in-package :mixedcasepkg) (package-name *package*)")
      (let ((out (make-string-output-stream)))
        (let ((*package* (find-package :legacy-pkg)))
          (lisp-case:repl :in in :out out :install-printer nil)
          (assert (eq *package* (find-package :legacy-pkg))))
        (let ((s (get-output-stream-string out)))
          (assert (search "MixedCasePkg[" s))
          (assert (search "\"MixedCasePkg\"" s)))))

    ;; V10. *package-case-modes* prunes deleted packages on updates
    (let ((temp-pkg (make-package (gensym "TEMP-MODE-PKG-") :use nil)))
      (unwind-protect
           (progn
             (setf (package-case-mode temp-pkg) :dialect)
             (assert (eq (gethash temp-pkg lisp-case:*package-case-modes*) :dialect))
             (delete-package temp-pkg)
             (setf (package-case-mode :my-app) :dialect)
             (let ((dead-count 0))
               (maphash (lambda (pkg mode)
                          (declare (ignore mode))
                          (when (and (packagep pkg) (null (package-name pkg)))
                            (incf dead-count)))
                        lisp-case:*package-case-modes*)
               (assert (zerop dead-count))))
        (when (and (packagep temp-pkg) (package-name temp-pkg))
          (delete-package temp-pkg)))

    ;; DEFSTRUCT* returns the structure name, as CL:DEFSTRUCT does.
    (assert (eq (eval* "(defstruct* returned-name slot)" :package :my-app)
                (read-from-string* "returned-name" :package :my-app)))

    ;; =========================================================
    ;; W. Backquote reads as SBCL's own forms
    ;; =========================================================
    (assert (equalp (read-from-string* "`(a ,b ,@c)" :package :legacy-pkg)
                    (let ((*package* (find-package :legacy-pkg)))
                      (cl:read-from-string "`(a ,b ,@c)"))))
    ;; A fasl with backquote must load into an SBCL without Eclector.
    (uiop:with-temporary-file (:pathname src :type "lisp")
      (with-open-file (out src :direction :output :if-exists :supersede)
        (write-line "(in-package :cl-user)" out)
        (write-line "(defmacro bq-twice (x) `(list ,x ,@(list x)))" out)
        (write-line "(defun bq-run (y) `(a ,(bq-twice y) #(,y)))" out))
      (let ((fasl (compile-file* src :verbose nil)))
        (unwind-protect
             (assert (search "(A (1 1) #(1))" (run-in-fresh-sbcl fasl
                                               "(print (bq-run 1))")))
          (delete-file fasl))))

    ;; =========================================================
    ;; X. compile-file* under the caller's reader and printer settings
    ;; =========================================================
    ;; The source is read in *READ-BASE*, so 10 means VALUE. The two bases
    ;; differ, and the :INVERT readtable would change the case of |zed|.
    (loop for (print-base read-base value) in '((10 16 16) (16 10 10))
          do (uiop:with-temporary-file (:pathname src :type "lisp")
               (with-open-file (out src :direction :output
                                        :if-exists :supersede)
                 (write-line "(in-package :cl-user)" out)
                 (write-line "(defparameter *x-value* '(10 |zed|))" out))
               (let ((fasl (let ((*print-base* print-base)
                                 (*read-base* read-base)
                                 (*readtable* (copy-readtable nil)))
                             (setf (readtable-case *readtable*) :invert)
                             (compile-file* src :verbose nil))))
                 (unwind-protect
                      (progn
                        (load* fasl)
                        (assert (equal (symbol-value
                                        (find-symbol "*X-VALUE*" :cl-user))
                                       (list value (find-symbol "zed"
                                                                :cl-user)))))
                   (delete-file fasl)))))))))

(defun run-tests ()
  "Run the entire dialect test suite with isolation and idempotence checks."
  (let ((saved-output-symbol (fdefinition 'sb-impl::output-symbol)))
    (unwind-protect
         (progn
           (format t "Running lisp-case test suite (Sections A-X)...~%")
           ;; First run: un-muffled so any unexpected warnings/conflicts surface
           (run-tests-suite)
           ;; Verify K: printer is unpatched after run
           (assert (eq (fdefinition 'sb-impl::output-symbol)
                       lisp-case::*original-output-symbol*)
                   () "sb-impl::output-symbol was not restored after run-tests-suite")
           ;; Verify K: package-local nicknames are cleaned up
           (assert (null (sb-ext:package-local-nicknames (find-package :legacy-pkg)))
                   () "Package-local nicknames for LEGACY-PKG were not cleaned up")

           ;; Verify K: idempotence (running twice must succeed)
           ;; On repeat run, muffle redefinition warnings from re-evaluating defstruct/defun
           (format t "Verifying idempotence: running test suite a second time...~%")
           (handler-bind ((warning (lambda (w)
                                     (when (search "redefining" (princ-to-string w) :test #'char-equal)
                                       (muffle-warning w)))))
             (run-tests-suite))
           (assert (eq (fdefinition 'sb-impl::output-symbol)
                       lisp-case::*original-output-symbol*)
                   () "sb-impl::output-symbol was not restored on second run")
           (assert (null (sb-ext:package-local-nicknames (find-package :legacy-pkg)))
                   () "Package-local nicknames for LEGACY-PKG were not cleaned up on second run")

           (format t "All dialect tests (A-X) passed successfully.~%")
           t)
      ;; Restore caller's exact prior sb-impl::output-symbol fdefinition
      (sb-ext:without-package-locks
        (setf (fdefinition 'sb-impl::output-symbol) saved-output-symbol)))))
