;;;; Time reading whole source files with SBCL, Eclector and lisp-case.

(defpackage :lisp-case.benchmark.file
  (:use :cl)
  (:export #:run-file-benchmark))

(in-package :lisp-case.benchmark.file)

;; The files are read in a dialect package, so lisp-case resolves every
;; lowercase symbol the way it does for dialect code.
(lisp-case:defpackage* :file-bench-dialect
  (:use :cl)
  (:case-mode :dialect))

(defparameter *files*
  '("src/lisp-case.lisp" "src/printer.lisp" "bench/defstruct-bench.lisp"))

(defun now ()
  "Return the monotonic clock in nanoseconds."
  (multiple-value-bind (seconds nanoseconds)
      (sb-unix::clock-gettime sb-unix::clock-monotonic)
    (+ (* seconds 1000000000) nanoseconds)))

(defun read-all (reader text)
  "Call READER on a stream over TEXT until it returns the end marker."
  (with-input-from-string (in text)
    (loop with eof = (list :eof)
          until (eq (funcall reader in eof) eof))))

(defun measure (reader text rounds)
  "Return the nanoseconds it takes READER to read TEXT ROUNDS times."
  (read-all reader text)
  (sb-ext:gc :full t)
  (loop with start = (now)
        repeat rounds
        do (read-all reader text)
        finally (return (- (now) start))))

(defun sbcl-read (in eof)
  (read in nil eof))

(defun eclector-read (in eof)
  (eclector.reader:read in nil eof))

(defun dialect-read (in eof)
  (lisp-case:with-dialect-reader
    (eclector.reader:read in nil eof)))

(defun run-file-benchmark (&key (rounds 40))
  "Print how long each reader takes to read each file ROUNDS times."
  (format t "~&~28A ~9@A ~15@A ~15@A~%" "File" "SBCL ms"
          "Eclector" "lisp-case")
  (loop with *package* = (find-package :file-bench-dialect)
        for file in *files*
        for text = (uiop:read-file-string
                    (asdf:system-relative-pathname "lisp-case" file))
        for base = (measure #'sbcl-read text rounds)
        for plain = (measure #'eclector-read text rounds)
        for ours = (measure #'dialect-read text rounds)
        do (format t "~28A ~9,1F ~14,2Fx ~14,2Fx~%"
                   file (/ base 1d6) (/ plain base) (/ ours base))))

(run-file-benchmark)
