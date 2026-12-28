;;;; printer.lisp
;;;; SBCL internal printer hook for lisp-case.
;;;;
;;;; Overrides SBCL's internal printer without forking the compiler by
;;;; intercepting sb-impl::output-symbol. Reconstructs ANSI prefix rules,
;;;; respects *print-escape*, *print-readably*, *print-gensym*, and
;;;; package-local nicknames, and preserves case for dialect packages.

(in-package :lisp-case)

(defvar *printer-patch-saved* nil
  "The function that INSTALL-PRINTER-PATCH replaced as SB-IMPL::OUTPUT-SYMBOL,
   or NIL if the patch is not installed.")

;; DEFVAR keeps the first value when this file is loaded again, so the patched
;; function is never saved here.
(defvar *original-output-symbol*
  (and (fboundp 'sb-impl::output-symbol)
       (fdefinition 'sb-impl::output-symbol))
  "SBCL's own symbol printer, kept so that it can be called and restored, or NIL
   if SB-IMPL::OUTPUT-SYMBOL was not found.")

(declaim (inline needs-backslash-p))
(defun needs-backslash-p (char)
  "True if CHAR needs a backslash when written between vertical bars."
  (or (char= char #\\) (char= char #\Vertical_Line)))

(defun output-escaped-token (name stream)
  "Write the symbol name NAME to STREAM between vertical bars, with a backslash
   before every vertical bar and backslash in it."
  (declare (type string name))
  (write-char #\Vertical_Line stream)
  (if (notany #'needs-backslash-p name)
      (write-string name stream)
      (loop for char across name
            do (when (needs-backslash-p char)
                 (write-char #\\ stream))
               (write-char char stream)))
  (write-char #\Vertical_Line stream))

(defparameter *ascii-identifier-char-table*
  (loop with table = (make-array 128 :element-type 'bit :initial-element 0)
        for code below 128
        for char = (code-char code)
        when (and (graphic-char-p char)
                  (not (member char '(#\: #\Space #\Vertical_Line #\\ #\Tab
                                      #\Newline #\" #\; #\( #\) #\' #\` #\,
                                      #\#))))
          do (setf (sbit table code) 1)
        finally (return table))
  "One bit for each ASCII code, set if that character can be part of a symbol
   name that is written without vertical bars.")

(declaim (inline graphic-identifier-char-p))
(defun graphic-identifier-char-p (char)
  "True if CHAR can be part of a symbol name written without vertical bars."
  (let ((code (char-code char)))
    (if (< code 128)
        (= 1 (sbit (the (simple-bit-vector 128) *ascii-identifier-char-table*)
                   code))
        (graphic-char-p char))))

(defun potential-number-p (name &optional (base *read-base*))
  "Conservative CLHS 2.3.1.1 potential-number check for NAME."
  (declare (type string name))
  (let ((len (length name)))
    (when (zerop len)
      (return-from potential-number-p nil))
    (let ((first (char name 0))
          (last (char name (1- len)))
          (has-digit nil))
      (unless (or (digit-char-p first base)
                  (member first '(#\+ #\- #\. #\^ #\_)))
        (return-from potential-number-p nil))
      (when (or (char= last #\+) (char= last #\-))
        (return-from potential-number-p nil))
      (dotimes (i len has-digit)
        (let ((c (char name i)))
          (cond
            ((digit-char-p c base)
             (setf has-digit t))
            ((member c '(#\+ #\- #\/ #\. #\^ #\_
                         #\d #\D #\e #\E #\f #\F #\l #\L #\s #\S)))
            (t
             (return-from potential-number-p nil))))))))

(defun plain-dialect-token-p (name)
  "True if NAME can be printed without vertical-bar escapes (ignoring case)."
  (declare (type string name))
  (let ((len (length name))
        (all-dots t))
    (and (plusp len)
         (dotimes (i len t)
           (let ((c (char name i)))
             (unless (graphic-identifier-char-p c)
               (return nil))
             (unless (char= c #\.)
               (setf all-dots nil))))
         (not all-dots)
         (not (potential-number-p name)))))

(defun output-package-prefix-name (prefix stream)
  "Output PREFIX string, preserving exact case, escaping if needed.
   When printing readably, a prefix with lowercase letters is escaped so a
   standard reader finds the package."
  (declare (type string prefix))
  (if (and (plusp (length prefix))
           (every #'graphic-identifier-char-p prefix)
           (not (and *print-readably* (some #'lower-case-p prefix))))
      (write-string prefix stream)
      (output-escaped-token prefix stream)))

(defun print-dialect-symbol-full (symbol sym-pkg stream)
  "Prints a dialect symbol, reconstructing ANSI package prefix and escape rules."
  (let* ((name (symbol-name symbol))
         (readably *print-readably*)
         (escape (or *print-escape* readably)))
    ;; ANSI 22.1.3.3.2: without escaping write only the characters of the name.
    (unless escape
      (write-string name stream)
      (return-from print-dialect-symbol-full nil))
    (let* ((current *package*)
           (current-mode (gethash current *package-case-modes* :legacy)))
      (multiple-value-bind (has-upper has-lower) (scan-symbol-case name)
        ;; Uninterned symbols (or symbols whose home package was deleted)
        (when (or (null sym-pkg) (null (package-name sym-pkg)))
          (when (or *print-gensym* readably)
            (write-string "#:" stream))
          ;; The dialect reader keeps unescaped names verbatim, so an uppercase
          ;; plain name prints verbatim there.
          (if (and (eq current-mode :dialect)
                   (not has-lower)
                   (plain-dialect-token-p name))
              (write-string name stream)
              (output-escaped-token name stream))
          (return-from print-dialect-symbol-full nil))
        ;; Keywords
        (when (eq sym-pkg *keyword-package*)
          (write-char #\: stream)
          (if (and (not has-lower)
                   (plain-dialect-token-p name))
              (write-string name stream)
              (output-escaped-token name stream))
          (return-from print-dialect-symbol-full nil))
        ;; Interned, non-keyword symbols
        (let* ((sym-mode (if (eq sym-pkg current)
                             current-mode
                             (gethash sym-pkg *package-case-modes* :legacy)))
               (check-reg-p (or (eq sym-mode :legacy) (eq current-mode :dialect)))
               (down (when check-reg-p
                       (if has-upper (string-downcase name) name))))
          (multiple-value-bind (reg-sym reg-present-p)
              (if check-reg-p
                  (gethash down *resolution-table*)
                  (values nil nil))
            (let* ((legacy-upper-p
                     (and (eq sym-mode :legacy)
                          (not has-lower)
                          (plain-dialect-token-p name)))
                   (unqualified-reg-p
                     (and (eq current-mode :dialect)
                          reg-present-p
                          (eq reg-sym symbol)
                          (plain-dialect-token-p name)
                          (multiple-value-bind (low low-status)
                              (find-symbol down current)
                            (or (null low-status) (eq low symbol)))))
                   (print-as-lowercase (or legacy-upper-p unqualified-reg-p))
                   (need-prefix
                     (and (not unqualified-reg-p)
                          (not (eq sym-pkg current))
                          (multiple-value-bind (found status) (find-symbol name current)
                            (or (not (and status (eq found symbol)))
                                ;; In a :dialect package, printing lowercase `down` must not
                                ;; read back as a local lowercase symbol (my-app::|car|) or as
                                ;; a different registered override (defstruct*).
                                (and (eq current-mode :dialect)
                                     print-as-lowercase
                                     (or (multiple-value-bind (low low-status)
                                             (find-symbol down current)
                                           (and low-status (not (eq low symbol))))
                                         (and reg-present-p (not (eq reg-sym symbol))))))))))
              (when need-prefix
                (let* ((nicknames (sb-ext:package-local-nicknames current))
                       (pair (find sym-pkg nicknames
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
                        (write-string "::" stream)))))
              (if print-as-lowercase
                  (write-string down stream)
                  (output-escaped-token name stream)))))))))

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
  (flet ((original ()
           (unless *original-output-symbol*
             (error "Original SBCL printer function is unavailable on ~A ~A"
                    (lisp-implementation-type)
                    (lisp-implementation-version)))
           (funcall *original-output-symbol* symbol package stream)))
    (declare (inline original))
    (if *bypass-printer-patch*
        (original)
        (let* ((sym-pkg (or package (symbol-package symbol)))
               (current-pkg *package*)
               (current-mode (gethash current-pkg *package-case-modes* :legacy))
               (sym-mode (cond ((null sym-pkg) :legacy)
                               ((eq sym-pkg current-pkg) current-mode)
                               (t (gethash sym-pkg *package-case-modes* :legacy)))))
          (if (and (eq current-mode :legacy) (eq sym-mode :legacy))
              ;; Fast path: standard SBCL printer
              (original)
              ;; Dialect path: either *package* is :dialect or symbol belongs to a :dialect package
              (print-dialect-symbol-full symbol sym-pkg stream))))))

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
