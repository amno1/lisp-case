# Changelog

All notable changes to `lisp-case` are documented in this file.

## [0.2.2] - 2026-11-12

### Fixed
- `read-dialect-file-forms` no longer evaluates `:execute`/`eval` `eval-when` bodies at read time; only compile-time situations are evaluated (and documented as running at read and compile time).
- Uninterned symbols with uppercase names (e.g. `(make-symbol "FOO")`) now print as `#:FOO` in dialect packages and round-trip.
- `install-printer-patch` records the pre-existing `sb-impl::output-symbol` definition (never its own patch) and `uninstall-printer-patch` restores it.

### Changed
- Removed redundant `apply-case-to-unescaped` calls on the unescaped path.

### Added
- Tests for repeated printer-patch install and for a package created entirely through `eval*`.

## [0.2.1] - 2026-11-11

### Added
- `(unregister-compatibility-package)` to cleanly remove a compatibility package's symbols from `*resolution-table*`.
- Expanded test coverage for `:inherited` resolution fallback, `register-compatibility-package`/`unregister-compatibility-package`, cross-file `defstruct*` `(:include ...)`, `(:type vector)` + `(:include ...)`, `(:print-function ...)`, `read-from-string*` `:start`/`:end`, and `format` on `nil`/`t` and special-character symbols.
- Documented `defstruct*` additive redefinition semantics, `#.` reader-eval behavior, `with-standard-io-syntax` behavior, and README Quickstart.

## [0.2.0] - 2026-11-10

### Added
- Full option set support in `defstruct*`: `(:conc-name ...)`, `(:constructor ...)`, BOA `(:constructor name (arglist))`, `(:predicate ...)`, `(:copier ...)`, `(:include ...)` (including multi-level inheritance and typed structures), `(:default-initargs ...)`, `(:type ...)`, `:named`, `(:initial-offset ...)`, `(:print-object ...)`, and `(:print-function ...)`.
- Interactive `(lisp-case:repl)` loop with package/mode banner, `*package*` synchronization, error recovery, and cleanup on EOF exit.
- Optional SBCL REPL reader patch via `(install-repl-patch)` and `(uninstall-repl-patch)`.
- `(install-simple-mode)` helper for setting `:invert` readtable case.
- `:allow-trailing` keyword option on `read-from-string*`.
- Comprehensive verification test suite (Sections A–R) covering standard CL macros (`defclass`, `define-condition`, `defgeneric`/`defmethod`, `deftype`, `defsetf`, `define-setf-expander`, `define-compiler-macro`, `define-symbol-macro`, `define-modify-macro`, `defmacro`), package macros (`defpackage`/`defpackage*`), `format` directives (`~A`, `~S`, `~W`, `~:A`, `~:S`), and `*print-pretty*`.
- Thread-safety synchronization around `*resolution-table*` and `*package-case-modes*`.

### Fixed
- Resolved `nil` lookup in `resolve-dialect-symbol` and `print-dialect-symbol-full` by checking `gethash`'s `present-p` return value.
- Added validation for malformed `(:case-mode)` clauses in `defpackage*` and `in-package` arity in `read-dialect-file-forms`.
- Tracked `install-repl-patch` state explicitly via `*repl-patch-installed*` and signaled `end-of-file` on EOF instead of terminating the image.

## [0.1.0] - 2026-11-09

### Added
- Initial prototype of `lisp-case` with Eclector-based reader, per-package `:legacy` and `:dialect` case modes, SBCL `sb-impl::output-symbol` printer patch, basic `defstruct*`, and `compile-file*`/`load*`.

