;;;; bench/defstruct-bench.lisp
;;;; Benchmark measuring lisp-case:defstruct* accessor and constructor speed
;;;; compared to stock CL:DEFSTRUCT under (optimize (speed 3) (safety 0)).

(defpackage :lisp-case.benchmark.defstruct
  (:use :cl :lisp-case)
  (:export #:run-struct-benchmarks))

(in-package :lisp-case.benchmark.defstruct)

(defpackage* :struct-bench-dialect
  (:use :cl :lisp-case)
  (:case-mode :dialect))

(declaim (optimize (speed 3) (safety 0)))

;; Standard CL Struct
(cl:defstruct (cl-point (:constructor make-cl-point))
  (x 0 :type (signed-byte 32))
  (y 0 :type (signed-byte 32)))

;; Dialect Struct
(defstruct* (dia-point (:constructor make-dia-point))
  (x 0 :type (signed-byte 32))
  (y 0 :type (signed-byte 32)))

(defun bench-cl-reads (p iters)
  (declare (type cl-point p) (type fixnum iters))
  (let ((sum 0))
    (declare (type (signed-byte 64) sum))
    (dotimes (i iters sum)
      (incf sum (cl-point-x p))
      (incf sum (cl-point-y p)))))

(defun bench-dia-reads (p iters)
  (declare (type dia-point p) (type fixnum iters))
  (let ((sum 0))
    (declare (type (signed-byte 64) sum))
    (dotimes (i iters sum)
      (incf sum (dia-point-x p))
      (incf sum (dia-point-y p)))))

(defun bench-cl-writes (p iters)
  (declare (type cl-point p) (type fixnum iters))
  (dotimes (i iters)
    (setf (cl-point-x p) (the (signed-byte 32) (logand i #xFFFFFF)))
    (setf (cl-point-y p) (the (signed-byte 32) (logand i #xFFFFFF)))))

(defun bench-dia-writes (p iters)
  (declare (type dia-point p) (type fixnum iters))
  (dotimes (i iters)
    (setf (dia-point-x p) (the (signed-byte 32) (logand i #xFFFFFF)))
    (setf (dia-point-y p) (the (signed-byte 32) (logand i #xFFFFFF)))))

(defun bench-cl-ctors (iters)
  (declare (type fixnum iters))
  (let ((sink nil))
    (dotimes (i iters sink)
      (setf sink (make-cl-point :x 10 :y 20)))))

(defun bench-dia-ctors (iters)
  (declare (type fixnum iters))
  (let ((sink nil))
    (dotimes (i iters sink)
      (setf sink (make-dia-point :x 10 :y 20)))))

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
  (format t "~%========================================================================~%")
  (format t "  LISP-CASE defstruct* vs CL:DEFSTRUCT Benchmark (speed 3, safety 0)~%")
  (format t "  Iterations: ~:D~%" iters)
  (format t "========================================================================~%")
  (format t "~32A ~16A ~16A ~12A~%" "Operation" "Stock CL" "Dialect defstruct*" "Ratio (Dia/CL)")
  (format t "------------------------------------------------------------------------~%")

  (let ((cl-p (make-cl-point :x 42 :y 84))
        (dia-p (make-dia-point :x 42 :y 84)))

    ;; Warmup
    (bench-cl-reads cl-p 10000)
    (bench-dia-reads dia-p 10000)
    (bench-cl-writes cl-p 10000)
    (bench-dia-writes dia-p 10000)

    ;; 1. Accessor Reads
    (sb-ext:gc :full t)
    (multiple-value-bind (t-cl b-cl) (time-it (bench-cl-reads cl-p iters))
      (sb-ext:gc :full t)
      (multiple-value-bind (t-dia b-dia) (time-it (bench-dia-reads dia-p iters))
        (format t "~32A ~12,4F s (~D B) ~12,4F s (~D B) ~8,2F~%"
                "Accessor reads (2x/iter)" t-cl b-cl t-dia b-dia (/ t-dia (max 1.0d-6 t-cl))))))

  (let ((cl-p (make-cl-point :x 0 :y 0))
        (dia-p (make-dia-point :x 0 :y 0)))
    ;; 2. Accessor Writes (setf)
    (sb-ext:gc :full t)
    (multiple-value-bind (t-cl b-cl) (time-it (bench-cl-writes cl-p iters))
      (sb-ext:gc :full t)
      (multiple-value-bind (t-dia b-dia) (time-it (bench-dia-writes dia-p iters))
        (format t "~32A ~12,4F s (~D B) ~12,4F s (~D B) ~8,2F~%"
                "Accessor writes (setf)" t-cl b-cl t-dia b-dia (/ t-dia (max 1.0d-6 t-cl))))))

  ;; 3. Constructor
  (let ((ctor-iters (floor iters 10)))
    (sb-ext:gc :full t)
    (multiple-value-bind (t-cl b-cl) (time-it (bench-cl-ctors ctor-iters))
      (sb-ext:gc :full t)
      (multiple-value-bind (t-dia b-dia) (time-it (bench-dia-ctors ctor-iters))
        (format t "~32A ~12,4F s (~D B) ~12,4F s (~D B) ~8,2F~%"
                "Constructor (make-...)" t-cl b-cl t-dia b-dia (/ t-dia (max 1.0d-6 t-cl))))))

  (format t "========================================================================~%~%")
  (values))

(run-struct-benchmarks :iters 20000000)
