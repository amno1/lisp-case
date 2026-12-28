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
		--load 'bench/reader-cost.lisp' \
		--load 'bench/defstruct-bench.lisp' \
		--load 'bench/file-cost.lisp'

clean:
	rm -rf *.fasl src/*.fasl tests/*.fasl
	find . -type f -name "*.fasl" -delete

.PHONY: all build test bench clean

