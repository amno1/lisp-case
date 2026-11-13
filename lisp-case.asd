(defsystem "lisp-case"
  :version "0.3.0"
  :author "arthur"
  :license "LLGPL"
  :description "Case-sensitive dialect of Common Lisp operating at lexical and printer boundary"
  :depends-on ("eclector")
  :pathname "src"
  :serial t
  :components ((:file "lisp-case")
               (:file "printer"))
  :in-order-to ((test-op (test-op "lisp-case/tests"))))

(defsystem "lisp-case/tests"
  :version "0.3.0"
  :author "arthur"
  :license "LLGPL"
  :description "Tests for lisp-case"
  :depends-on ("lisp-case")
  :pathname "tests"
  :components ((:file "tests"))
  :perform (test-op (o c)
             (symbol-call :lisp-case-test :run-tests)))
