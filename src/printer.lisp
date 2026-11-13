;;;; printer.lisp
;;;; SBCL internal printer hook for lisp-case.
;;;;
;;;; Overrides SBCL's internal printer without forking the compiler by
;;;; intercepting sb-impl::output-symbol. Reconstructs ANSI prefix rules,
;;;; respects *print-escape*, *print-readably*, *print-gensym*, and
;;;; package-local nicknames, and preserves case for dialect packages.

(in-package :lisp-case)

;; Save a pointer to the original SBCL printer function once.
(defvar *printer-patch-saved* nil
  "The SB-IMPL::OUTPUT-SYMBOL definition in place when INSTALL-PRINTER-PATCH ran.")

(defvar *original-output-symbol*
  (if (boundp '*original-output-symbol*)
      *original-output-symbol*
      (if (fboundp 'sb-impl::output-symbol)
          (fdefinition 'sb-impl::output-symbol)
          nil)))

(defun output-escaped-token (name stream)
  "Output NAME surrounded with |'s and with embedded |'s or \\'s escaped."
  (declare (type string name))
  (write-char #\| stream)
  (loop for i from 0 below (length name)
        for char = (char name i)
        do (when (or (char= char #\\) (char= char #\|))
             (write-char #\\ stream))
           (write-char char stream))
  (write-char #\| stream))

(defun graphic-identifier-char-p (char)
  (and (graphic-char-p char)
       (not (member char '(#\: #\Space #\| #\\ #\Tab #\Newline #\" #\; #\( #\) #\' #\` #\,)))))

(defun output-package-prefix-name (prefix stream)
  "Output PREFIX string, preserving exact case, escaping if needed."
  (declare (type string prefix))
  (if (every #'graphic-identifier-char-p prefix)
      (write-string prefix stream)
      (output-escaped-token prefix stream)))

(defun print-dialect-symbol-full (symbol sym-pkg stream)
  "Prints a dialect symbol, reconstructing ANSI package prefix and escape rules."
  (let* ((name (symbol-name symbol))
         (down (string-downcase name))
         (current *package*)
         (readably *print-readably*)
         (escape (or *print-escape* readably)))
    (multiple-value-bind (reg-sym reg-present-p)
        (gethash down *resolution-table*)

      ;; 1. Prefix Generation (only if escaping is enabled)
      (when escape
        (cond
          ;; Uninterned symbols
          ((null sym-pkg)
           (when (or *print-gensym* readably)
             (write-string "#:" stream)))

          ;; Keywords
          ((eq sym-pkg (find-package :keyword))
           (write-char #\: stream))

          ;; Current package -> no prefix
          ((eq sym-pkg current)
           nil)

          ;; Check if symbol is accessible in current package
          (t
           (multiple-value-bind (found status) (find-symbol name current)
             (unless (and status (eq found symbol))
               ;; Symbol is not accessible in current package -> print prefix
               (let* ((nicknames (sb-ext:package-local-nicknames current))
                      (pair (find (find-package sym-pkg)
                                  nicknames
                                  :key (lambda (p)
                                         (let ((target (cdr p)))
                                           (if (packagep target) target
                                               (find-package target))))
                                  :test #'eq))
                      (prefix (if pair (car pair) (package-name sym-pkg))))
                 (output-package-prefix-name prefix stream)
                 (multiple-value-bind (home-found home-status) (find-symbol name sym-pkg)
                   (declare (ignore home-found))
                   (if (eq home-status :external)
                       (write-char #\: stream)
                       (write-string "::" stream)))))))))

      ;; 2. Name Generation
      (cond
        ;; If escaping is disabled (*print-escape* is nil, like in princ):
        ;; ANSI 22.1.3.3.2: write only the characters of the name, no prefix, no escapes.
        ((not escape)
         (write-string name stream))

        ;; Keyword
        ((eq sym-pkg (find-package :keyword))
         (cond
           ;; Standard uppercase keyword without special characters -> print as :NAME
           ((and (notany #'lower-case-p name)
                 (every #'graphic-identifier-char-p name))
            (write-string name stream))
           ;; Dialect keyword or special characters -> print escaped :|foo|
           (t
            (output-escaped-token name stream))))

        ;; Uninterned symbol read in a dialect *package*: the reader keeps
        ;; unescaped names verbatim, so print an uppercase name verbatim.
        ((and (null sym-pkg)
              (eq (package-case-mode current) :dialect)
              (notany #'lower-case-p name)
              (every #'graphic-identifier-char-p name))
         (write-string name stream))

        ;; Registered CL or legacy symbol: print in lowercase (e.g., 'car', 'nil')
        ((or (and reg-present-p (eq reg-sym symbol))
             (and (eq (package-case-mode sym-pkg) :legacy)
                  (notany #'lower-case-p name)
                  (every #'graphic-identifier-char-p name)))
         (write-string down stream))

        ;; Otherwise it's a dialect user symbol: print escaped to preserve case
        (t
         (output-escaped-token name stream))))))

(defun check-printer-internals (&optional (symbol 'sb-impl::output-symbol))
  "Verify that SBCL's internal symbol printer hook SYMBOL is bound; signal a clear error otherwise."
  (unless (fboundp symbol)
    (error "SBCL internals not found on ~A ~A: ~S is missing or unbound"
           (lisp-implementation-type)
           (lisp-implementation-version)
           symbol))
  t)

(defun lisp-case-output-symbol (symbol package stream)
  "Intercept SBCL's core symbol printer to apply lisp-case semantics."
  (let* ((sym-pkg (or package (symbol-package symbol)))
         (current-pkg *package*)
         (current-mode (package-case-mode current-pkg))
         (sym-mode (if sym-pkg (package-case-mode sym-pkg) :legacy)))
    (if (and (eq current-mode :legacy) (eq sym-mode :legacy))
        ;; Fast path: standard SBCL printer
        (progn
          (unless *original-output-symbol*
            (error "Original SBCL printer function is unavailable on ~A ~A"
                   (lisp-implementation-type)
                   (lisp-implementation-version)))
          (funcall *original-output-symbol* symbol package stream))
        ;; Dialect path: either *package* is :dialect or symbol belongs to a :dialect package
        (print-dialect-symbol-full symbol sym-pkg stream))))

(defun install-printer-patch ()
  "Hijack sb-impl::output-symbol with lisp-case printer semantics."
  (check-printer-internals 'sb-impl::output-symbol)
  (let ((current (fdefinition 'sb-impl::output-symbol)))
    (unless (eq current #'lisp-case-output-symbol)
      (setf *printer-patch-saved* current)
      (unless *original-output-symbol*
        (setf *original-output-symbol* current))))
  (sb-ext:without-package-locks
    (setf (fdefinition 'sb-impl::output-symbol) #'lisp-case-output-symbol)))

(defun uninstall-printer-patch ()
  "Restore SBCL's original sb-impl::output-symbol."
  (check-printer-internals 'sb-impl::output-symbol)
  (let ((target (or *printer-patch-saved* *original-output-symbol*)))
    (unless target
      (error "Cannot uninstall printer patch on ~A ~A: original sb-impl::output-symbol was not captured"
             (lisp-implementation-type)
             (lisp-implementation-version)))
    (sb-ext:without-package-locks
      (setf (fdefinition 'sb-impl::output-symbol) target))
    (setf *printer-patch-saved* nil)))
