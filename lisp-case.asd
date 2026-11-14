(defsystem "lisp-case"
  :if-feature :sbcl
  :version "0.3.0"
  :author "arthur"
  :license "LLGPL"
  :homepage "https://github.com/amno1/lisp-case"
  :bug-tracker "https://github.com/amno1/lisp-case/issues"
  :description "Case-sensitive dialect of Common Lisp operating at lexical and printer boundary"
  :depends-on ((:version "eclector" "0.13.0"))
  :pathname "src"
  :serial t
  :components ((:file "lisp-case")
               (:file "printer"))
  :in-order-to ((test-op (test-op "lisp-case/tests"))))

(defsystem "lisp-case/tests"
  :if-feature :sbcl
  :version "0.3.0"
  :author "arthur"
  :license "LLGPL"
  :homepage "https://github.com/amno1/lisp-case"
  :bug-tracker "https://github.com/amno1/lisp-case/issues"
  :description "Tests for lisp-case"
  :depends-on ("lisp-case")
  :pathname "tests"
  :components ((:file "tests"))
  :perform (test-op (o c)
             (symbol-call :lisp-case-test :run-tests)))
