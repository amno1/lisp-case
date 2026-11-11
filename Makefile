LISP ?= sbcl
SBCL_OPTS = --noinform --non-interactive

all: build

build:
	$(LISP) $(SBCL_OPTS) \
		--eval '(push (truename ".") asdf:*central-registry*)' \
		--eval '(ql:quickload :lisp-case)' \
		--eval '(format t "~&lisp-case built successfully.~%")'

test:
	$(LISP) $(SBCL_OPTS) \
		--eval '(push (truename ".") asdf:*central-registry*)' \
		--eval '(ql:quickload :lisp-case)' \
		--eval '(asdf:test-system :lisp-case)'

bench:
	$(LISP) $(SBCL_OPTS) \
		--eval '(push (truename ".") asdf:*central-registry*)' \
		--eval '(ql:quickload :lisp-case)' \
		--eval '(lisp-case:defpackage* :bench-pkg (:use :cl :lisp-case) (:case-mode :dialect))' \
		--eval '(let ((sample "(defun sample-fn (x y) (loop for i in x collect (cons i y)))") (iters 10000) (sink nil)) (format t "~&--- Stock CL:READ-FROM-STRING (~D iterations) ---~%" iters) (time (dotimes (i iters) (setf sink (read-from-string sample)))) (format t "~&--- Dialect LISP-CASE:READ-FROM-STRING* (~D iterations) ---~%" iters) (time (dotimes (i iters) (setf sink (lisp-case:read-from-string* sample :package :bench-pkg)))) sink)' \
		--eval '(let ((sym (quote cl:car)) (dsym (intern "my-symbol" :bench-pkg)) (iters 50000) (sink nil)) (format t "~&--- Stock PRIN1-TO-STRING (~D iterations) ---~%" iters) (time (dotimes (i iters) (setf sink (prin1-to-string sym)) (setf sink (prin1-to-string dsym)))) (lisp-case:install-printer-patch) (unwind-protect (let ((*package* (find-package :bench-pkg))) (format t "~&--- Patched Dialect PRIN1-TO-STRING (~D iterations) ---~%" iters) (time (dotimes (i iters) (setf sink (prin1-to-string sym)) (setf sink (prin1-to-string dsym))))) (lisp-case:uninstall-printer-patch)) sink)'

clean:
	rm -rf *.fasl src/*.fasl tests/*.fasl
	find . -type f -name "*.fasl" -delete

.PHONY: all build test bench clean

