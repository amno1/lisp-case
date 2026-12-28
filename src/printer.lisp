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
  "True if NAME looks like a potential number in the input radix BASE, in the
   sense of CLHS 2.3.1.1. Of the number markers only D, E, F, L and S are
   counted."
  (declare (type string name))
  (and (plusp (length name))
       (or (digit-char-p (char name 0) base)
           (member (char name 0) '(#\+ #\- #\. #\^ #\_)))
       (not (member (char name (1- (length name))) '(#\+ #\-)))
       (loop with has-digit = nil
             for char across name
             do (cond ((digit-char-p char base)
                       (setf has-digit t))
                      ((not (member char '(#\+ #\- #\/ #\. #\^ #\_
                                           #\d #\D #\e #\E #\f #\F
                                           #\l #\L #\s #\S)))
                       (return nil)))
             finally (return has-digit))))

(defun plain-dialect-token-p (name)
  "True if the characters of the symbol name NAME allow it to be written without
   vertical bars. The case of its letters is not checked."
  (declare (type string name))
  (and (plusp (length name))
       (every #'graphic-identifier-char-p name)
       (notevery (lambda (char) (char= char #\.)) name)
       (not (potential-number-p name))))

(defun output-package-prefix-name (prefix stream)
  "Write PREFIX, the name of a package or of a local nickname, to STREAM with
   its case kept, between vertical bars if it needs them. When printing
   readably, a name with lowercase letters gets bars too, so that a standard
   reader finds the package."
  (declare (type string prefix))
  (if (and (plusp (length prefix))
           (every #'graphic-identifier-char-p prefix)
           (not (and *print-readably* (some #'lower-case-p prefix))))
      (write-string prefix stream)
      (output-escaped-token prefix stream)))

(declaim (inline names-other-symbol-p))
(defun names-other-symbol-p (name symbol package)
  "True if NAME finds a symbol in PACKAGE and that symbol is not SYMBOL."
  (multiple-value-bind (found status) (find-symbol name package)
    (and status (not (eq found symbol)))))

(declaim (inline accessible-by-name-p))
(defun accessible-by-name-p (name symbol package)
  "True if NAME finds SYMBOL in PACKAGE."
  (multiple-value-bind (found status) (find-symbol name package)
    (and status (eq found symbol))))

(declaim (inline output-token))
(defun output-token (name plainp stream)
  "Write the symbol name NAME to STREAM. It is written as it is if PLAINP is
   true and its characters need no vertical bars, and between bars otherwise."
  (if (and plainp (plain-dialect-token-p name))
      (write-string name stream)
      (output-escaped-token name stream)))

(declaim (inline reads-unqualified-p))
(defun reads-unqualified-p (symbol down current)
  "True if the lowercase name DOWN, written without a package prefix in the
   :DIALECT package CURRENT, reads as the registered symbol SYMBOL."
  (multiple-value-bind (registered presentp) (gethash down *resolution-table*)
    (and presentp
         (eq registered symbol)
         (plain-dialect-token-p (symbol-name symbol))
         (not (names-other-symbol-p down symbol current)))))

(declaim (inline lowercase-misreads-p))
(defun lowercase-misreads-p (symbol down current)
  "True if the lowercase name DOWN would read as another symbol than SYMBOL in
   the package CURRENT."
  (or (names-other-symbol-p down symbol current)
      (multiple-value-bind (registered presentp)
          (gethash down *resolution-table*)
        (and presentp (not (eq registered symbol))))))

(declaim (inline symbol-spelling))
(defun symbol-spelling (symbol package current)
  "Decide how to write SYMBOL, interned in PACKAGE, while CURRENT is *PACKAGE*.
   The first value is the lowercase name to write, or NIL if the name itself is
   written between vertical bars. The second value is true if a package prefix
   is needed."
  (multiple-value-bind (has-upper has-lower)
      (scan-symbol-case (symbol-name symbol))
    (let* ((name (symbol-name symbol))
           (mode (case-mode current))
           (dialectp (eq mode :dialect))
           (legacyp (eq (if (eq package current) mode (case-mode package))
                        :legacy))
           (down (and (or dialectp legacyp)
                      (if has-upper (string-downcase name) name)))
           (unqualifiedp (and dialectp
                              (reads-unqualified-p symbol down current)))
           (lowercasep (or unqualifiedp
                           (and legacyp
                                (not has-lower)
                                (plain-dialect-token-p name)))))
      (values (and lowercasep down)
              (and (not unqualifiedp)
                   (not (eq package current))
                   (or (not (accessible-by-name-p name symbol current))
                       (and dialectp
                            lowercasep
                            (lowercase-misreads-p symbol down current))))))))

(declaim (inline output-package-prefix))
(defun output-package-prefix (symbol package current stream)
  "Write the package prefix of SYMBOL to STREAM. PACKAGE is the package of
   SYMBOL, and CURRENT is *PACKAGE*, whose local nicknames are used."
  (output-package-prefix-name
   (or (car (rassoc package (sb-ext:package-local-nicknames current)))
       (package-name package))
   stream)
  (if (eq (nth-value 1 (find-symbol (symbol-name symbol) package)) :external)
      (write-char #\: stream)
      (write-string "::" stream)))

(declaim (inline output-interned-symbol))
(defun output-interned-symbol (symbol package stream)
  "Write SYMBOL, interned in PACKAGE and not a keyword, to STREAM."
  (let ((current *package*))
    (multiple-value-bind (down prefixp) (symbol-spelling symbol package current)
      (when prefixp
        (output-package-prefix symbol package current stream))
      (if down
          (write-string down stream)
          (output-escaped-token (symbol-name symbol) stream)))))

(declaim (inline output-uninterned-symbol))
(defun output-uninterned-symbol (name stream)
  "Write NAME, the name of a symbol that has no package, to STREAM."
  (when (or *print-gensym* *print-readably*)
    (write-string "#:" stream))
  ;; The dialect reader keeps unescaped names as they are, so an uppercase
  ;; name can be written without bars there.
  (output-token name
                (and (eq (case-mode *package*) :dialect)
                     (not (nth-value 1 (scan-symbol-case name))))
                stream))

(defun print-dialect-symbol-full (symbol sym-pkg stream)
  "Write SYMBOL to STREAM with the package prefix and vertical bars that reading
   it back needs. SYM-PKG is the package of SYMBOL, or NIL if it has none."
  (let ((name (symbol-name symbol)))
    (cond
      ;; ANSI 22.1.3.3.2: without escaping only the name is written.
      ((not (or *print-escape* *print-readably*))
       (write-string name stream))
      ;; An uninterned symbol, or one whose package was deleted.
      ((or (null sym-pkg) (null (package-name sym-pkg)))
       (output-uninterned-symbol name stream))
      ((eq sym-pkg *keyword-package*)
       (write-char #\: stream)
       (output-token name (not (nth-value 1 (scan-symbol-case name))) stream))
      (t
       (output-interned-symbol symbol sym-pkg stream))))
  nil)

(defun check-printer-internals (&optional (symbol 'sb-impl::output-symbol))
  "Return true if the SBCL internal function named SYMBOL is bound, and signal
   an error that names the Lisp and SYMBOL otherwise."
  (unless (fboundp symbol)
    (error "SBCL internals not found on ~A ~A: ~S is missing or unbound"
           (lisp-implementation-type)
           (lisp-implementation-version)
           symbol))
  t)

(declaim (inline call-original-output-symbol))
(defun call-original-output-symbol (symbol package stream)
  "Write SYMBOL to STREAM with SBCL's own printer. The arguments are those of
   SB-IMPL::OUTPUT-SYMBOL."
  (unless *original-output-symbol*
    (error "Original SBCL printer function is unavailable on ~A ~A"
           (lisp-implementation-type)
           (lisp-implementation-version)))
  (funcall *original-output-symbol* symbol package stream))

(declaim (inline legacy-printing-p))
(defun legacy-printing-p (package)
  "True if neither *PACKAGE* nor PACKAGE is a :DIALECT package. PACKAGE is the
   package of the symbol to print, or NIL."
  (let ((current *package*))
    (and (eq (case-mode current) :legacy)
         (or (eq package current)
             (eq (case-mode package) :legacy)))))

(defun lisp-case-output-symbol (symbol package stream)
  "Replacement for SB-IMPL::OUTPUT-SYMBOL. Write SYMBOL to STREAM as lisp-case
   prints it. PACKAGE is the package of SYMBOL, or NIL to use its home package."
  (if *bypass-printer-patch*
      (call-original-output-symbol symbol package stream)
      (let ((sym-pkg (or package (symbol-package symbol))))
        (if (legacy-printing-p sym-pkg)
            (call-original-output-symbol symbol package stream)
            (print-dialect-symbol-full symbol sym-pkg stream)))))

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
      (error "Cannot uninstall printer patch on ~A ~A: original ~
              sb-impl::output-symbol was not captured"
             (lisp-implementation-type)
             (lisp-implementation-version)))
    (sb-ext:without-package-locks
      (setf (fdefinition 'sb-impl::output-symbol) target))
    (setf *printer-patch-saved* nil)))
