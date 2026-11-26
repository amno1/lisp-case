;;;; bench/reader-cost.lisp
;;;; Benchmark measuring the lexical reader overhead of lisp-case:read-from-string*
;;;; compared to plain Eclector eclector.reader:read-from-string.
;;;;
;;;; Standalone executable benchmark script, also loadable by build tools and 'make bench'.

(defpackage :lisp-case.benchmark.reader
  (:use :cl :lisp-case)
  (:export #:run-reader-benchmarks
           #:*run-benchmarks-on-load*))

(in-package :lisp-case.benchmark.reader)

(defvar *run-benchmarks-on-load* t
  "When non-nil, automatically runs benchmarks when this file is loaded.")

(defpackage* :reader-bench-dialect
  (:use :cl :lisp-case)
  (:case-mode :dialect))

(defparameter *test-cases*
  '(("CL symbols"
     "car"
     "defun")
    ("Dialect user symbols"
     "my-identifier"
     "calculate-total-revenue")
    ("Escaped symbols"
     "|foo-bar|"
     "|escaped-identifier|")
    ("Package-qualified symbols"
     "cl:car"
     "cl-user::my-internal-sym")
    ("Strings"
     "\"short string\""
     "\"a somewhat longer test string for benchmarking reader overhead\"")
    ("Numbers"
     "123456"
     "9876543210")))

(defun get-time-ns ()
  "Return current time in nanoseconds using internal real time."
  (let ((units-per-sec internal-time-units-per-second)
        (time (get-internal-real-time)))
    (floor (* time 1000000000) units-per-sec)))

(defun bench-reader-fn (read-fn sample iters)
  "Run ITERS reads of SAMPLE string with READ-FN, returning (values total-ns ns-per-char)."
  ;; Warmup
  (dotimes (i 1000)
    (funcall read-fn sample))
  (sb-ext:gc :full t)
  (let ((t0 (get-time-ns)))
    (dotimes (i iters)
      (funcall read-fn sample))
    (let* ((t1 (get-time-ns))
           (elapsed (max 1 (- t1 t0)))
           (total-chars (* (length sample) iters))
           (ns-per-char (/ (float elapsed 1.0d0) (float total-chars 1.0d0))))
      (values elapsed ns-per-char))))

(defun run-reader-benchmarks (&key (iters 50000))
  (format t "~%========================================================================~%")
  (format t "  LISP-CASE Reader Cost Benchmark (Eclector vs Dialect Reader)~%")
  (format t "  Iterations per sample: ~D~%" iters)
  (format t "========================================================================~%")
  (format t "~28A ~5A ~10A ~10A ~8A ~10A ~8A~%"
          "Category / Sample" "Chars" "Eclector" "Resolver" "Delta" "read-str*" "Delta")
  (format t "------------------------------------------------------------------------~%")

  (let ((*package* (find-package :reader-bench-dialect)))
    (dolist (category-group *test-cases*)
      (let ((cat-name (first category-group))
            (samples (rest category-group)))
        (format t "[~A]~%" cat-name)
        (dolist (sample samples)
          (multiple-value-bind (raw-time raw-ns-char)
              (bench-reader-fn (lambda (s) (eclector.reader:read-from-string s))
                               sample iters)
            (declare (ignore raw-time))
            (multiple-value-bind (res-time res-ns-char)
                (bench-reader-fn (lambda (s)
                                   (lisp-case:with-dialect-reader
                                     (eclector.reader:read-from-string s)))
                                 sample iters)
              (declare (ignore res-time))
              (multiple-value-bind (dia-time dia-ns-char)
                  (bench-reader-fn (lambda (s) (lisp-case:read-from-string* s))
                                   sample iters)
                (declare (ignore dia-time))
                (format t "  ~26S ~5D ~10,2F ~10,2F ~8,2@F ~10,2F ~8,2@F~%"
                        sample (length sample) raw-ns-char
                        res-ns-char (- res-ns-char raw-ns-char)
                        dia-ns-char (- dia-ns-char raw-ns-char)))))))))
  (format t "========================================================================~%~%")
  (values))

(when *run-benchmarks-on-load*
  (run-reader-benchmarks :iters 20000))
