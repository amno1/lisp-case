;;;; bench/defstruct-bench.lisp
;;;; Benchmark measuring lisp-case:defstruct* accessor and constructor speed
;;;; compared to stock CL:DEFSTRUCT under (optimize (speed 3) (safety 0)).
;;;;
;;;; Standalone executable benchmark script, also loadable by build tools and 'make bench'.

(defpackage :lisp-case.benchmark.defstruct
  (:use :cl :lisp-case)
  (:export #:run-struct-benchmarks
           #:*run-benchmarks-on-load*))

(in-package :lisp-case.benchmark.defstruct)

(defvar *run-benchmarks-on-load* t
  "When non-nil, automatically runs benchmarks when this file is loaded.")

;; 1. Standard CL Struct & Benchmark Functions
(declaim (optimize (speed 3) (safety 0)))

(cl:defstruct (cl-point (:constructor make-cl-point))
  (x 0 :type (signed-byte 32))
  (y 0 :type (signed-byte 32)))

(defun bench-cl-reads (p iters)
  (declare (type cl-point p) (type fixnum iters))
  (let ((sum 0))
    (declare (type (signed-byte 64) sum))
    (dotimes (i iters sum)
      (incf sum (cl-point-x p))
      (incf sum (cl-point-y p)))))

(defun bench-cl-writes (p iters)
  (declare (type cl-point p) (type fixnum iters))
  (dotimes (i iters)
    (setf (cl-point-x p) (the (signed-byte 32) (logand i #xFFFFFF)))
    (setf (cl-point-y p) (the (signed-byte 32) (logand i #xFFFFFF)))))

(defun bench-cl-ctors (iters)
  (declare (type fixnum iters))
  (let ((sink nil))
    (dotimes (i iters sink)
      (setf sink (make-cl-point :x 10 :y 20)))))

;; 2. Dialect Package, Struct, and Functions
;; Defined inside :struct-bench-dialect under dialect reader mode with *package* bound.
;; Uppercase struct name DIA-POINT with uppercase slots X, Y produces generated accessors
;; DIA-POINT-X and lowercase dialect aliases DIA-POINT-x / (setf DIA-POINT-x), with
;; %forward-compiler-macro and %constructor-compiler-macro installed and verified.
(defpackage* :struct-bench-dialect
  (:use :cl :lisp-case)
  (:case-mode :dialect))

(let ((*package* (find-package :struct-bench-dialect)))
  (with-input-from-string (s "
(in-package* :struct-bench-dialect)
(declaim (optimize (speed 3) (safety 0)))

(defstruct* DIA-POINT
  (X 0 :type (signed-byte 32))
  (Y 0 :type (signed-byte 32)))

(defstruct* (DIA-CUSTOM (:constructor make-dia-custom))
  (X 0 :type (signed-byte 32))
  (Y 0 :type (signed-byte 32)))

(defun bench-dia-reads (p iters)
  (declare (type DIA-POINT p) (type fixnum iters))
  (let ((sum 0))
    (declare (type (signed-byte 64) sum))
    (dotimes (i iters sum)
      (incf sum (DIA-POINT-x p))
      (incf sum (DIA-POINT-y p)))))

(defun bench-dia-writes (p iters)
  (declare (type DIA-POINT p) (type fixnum iters))
  (dotimes (i iters)
    (setf (DIA-POINT-x p) (the (signed-byte 32) (logand i #xFFFFFF)))
    (setf (DIA-POINT-y p) (the (signed-byte 32) (logand i #xFFFFFF)))))

(defun bench-dia-ctors (iters)
  (declare (type fixnum iters))
  (let ((sink nil))
    (dotimes (i iters sink)
      (setf sink (make-DIA-POINT :x 10 :y 20)))))

(defun bench-dia-custom-ctors (iters)
  (declare (type fixnum iters))
  (let ((sink nil))
    (dotimes (i iters sink)
      (setf sink (make-dia-custom :x 10 :y 20)))))
")
    (dolist (form (lisp-case::read-dialect-file-forms s))
      (eval form))))

(defmacro time-it (form)
  `(let ((start-real (get-internal-real-time))
         (start-bytes (sb-ext:get-bytes-consed)))
     (let ((res ,form))
       (declare (ignore res))
       (let ((elapsed (/ (- (get-internal-real-time) start-real)
                         (float internal-time-units-per-second 1.0d0)))
             (bytes (- (sb-ext:get-bytes-consed) start-bytes)))
         (values elapsed bytes)))))

(defun run-struct-benchmarks (&key (iters 20000000))
  (let* ((dia-pkg (find-package :struct-bench-dialect))
         (acc-sym (find-symbol "DIA-POINT-x" dia-pkg))
         (ctor-sym (find-symbol "make-DIA-POINT" dia-pkg))
         (custom-ctor-sym (find-symbol "make-dia-custom" dia-pkg))
         (make-dia-fn (fdefinition ctor-sym))
         (bench-dia-reads-fn (fdefinition (find-symbol "bench-dia-reads" dia-pkg)))
         (bench-dia-writes-fn (fdefinition (find-symbol "bench-dia-writes" dia-pkg)))
         (bench-dia-ctors-fn (fdefinition (find-symbol "bench-dia-ctors" dia-pkg)))
         (bench-dia-custom-ctors-fn
           (fdefinition (find-symbol "bench-dia-custom-ctors" dia-pkg))))

    ;; Verify compiler macros are installed on dialect aliases
    (assert (compiler-macro-function acc-sym) ()
            "Expected compiler macro on dialect accessor ~S" acc-sym)
    (assert (compiler-macro-function `(setf ,acc-sym)) ()
            "Expected compiler macro on dialect setter (setf ~S)" acc-sym)
    (assert (compiler-macro-function ctor-sym) ()
            "Expected compiler macro on dialect constructor ~S" ctor-sym)
    (assert (compiler-macro-function custom-ctor-sym) ()
            "Expected compiler macro on dialect custom constructor ~S" custom-ctor-sym)

    (format t "~%========================================================================~%")
    (format t "  LISP-CASE defstruct* vs CL:DEFSTRUCT Benchmark (speed 3, safety 0)~%")
    (format t "  Iterations: ~:D~%" iters)
    (format t "  Exercising case-sensitive aliases & compiler macros: ~S, ~S, ~S~%"
            acc-sym ctor-sym custom-ctor-sym)
    (format t "========================================================================~%")
    (format t "~32A ~16A ~16A ~12A~%" "Operation" "Stock CL" "Dialect defstruct*" "Ratio (Dia/CL)")
    (format t "------------------------------------------------------------------------~%")

    (let ((cl-p (make-cl-point :x 42 :y 84))
          (dia-p (funcall make-dia-fn :x 42 :y 84)))

      ;; Warmup
      (bench-cl-reads cl-p 10000)
      (funcall bench-dia-reads-fn dia-p 10000)
      (bench-cl-writes cl-p 10000)
      (funcall bench-dia-writes-fn dia-p 10000)
      (bench-cl-ctors 10000)
      (funcall bench-dia-ctors-fn 10000)
      (funcall bench-dia-custom-ctors-fn 10000)

      ;; 1. Accessor Reads
      (sb-ext:gc :full t)
      (multiple-value-bind (t-cl b-cl) (time-it (bench-cl-reads cl-p iters))
        (sb-ext:gc :full t)
        (multiple-value-bind (t-dia b-dia) (time-it (funcall bench-dia-reads-fn dia-p iters))
          (format t "~32A ~12,4F s (~D B) ~12,4F s (~D B) ~8,2F~%"
                  "Accessor reads (2x/iter)" t-cl b-cl t-dia b-dia (/ t-dia (max 1.0d-6 t-cl))))))

    (let ((cl-p (make-cl-point :x 0 :y 0))
          (dia-p (funcall make-dia-fn :x 0 :y 0)))
      ;; 2. Accessor Writes (setf)
      (sb-ext:gc :full t)
      (multiple-value-bind (t-cl b-cl) (time-it (bench-cl-writes cl-p iters))
        (sb-ext:gc :full t)
        (multiple-value-bind (t-dia b-dia) (time-it (funcall bench-dia-writes-fn dia-p iters))
          (format t "~32A ~12,4F s (~D B) ~12,4F s (~D B) ~8,2F~%"
                  "Accessor writes (setf)" t-cl b-cl t-dia b-dia (/ t-dia (max 1.0d-6 t-cl))))))

    ;; 3. Constructor
    (let ((ctor-iters (floor iters 10)))
      (sb-ext:gc :full t)
      (multiple-value-bind (t-cl b-cl) (time-it (bench-cl-ctors ctor-iters))
        (sb-ext:gc :full t)
        (multiple-value-bind (t-dia b-dia) (time-it (funcall bench-dia-ctors-fn ctor-iters))
          (format t "~32A ~12,4F s (~D B) ~12,4F s (~D B) ~8,2F~%"
                  "Constructor (make-...)" t-cl b-cl t-dia b-dia (/ t-dia (max 1.0d-6 t-cl))))
        ;; 4. Custom keyword constructor
        (sb-ext:gc :full t)
        (multiple-value-bind (t-cust b-cust)
            (time-it (funcall bench-dia-custom-ctors-fn ctor-iters))
          (format t "~32A ~12,4F s (~D B) ~12,4F s (~D B) ~8,2F~%"
                  "Custom kw ctor (:constructor)" t-cl b-cl t-cust b-cust
                  (/ t-cust (max 1.0d-6 t-cl))))))

    (format t "========================================================================~%~%")
    (values)))

(when *run-benchmarks-on-load*
  (run-struct-benchmarks :iters 20000000))
