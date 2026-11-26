# Changelog

All notable changes to `lisp-case` are documented in this file.

## [0.3.0] - 2026-11-26

### Changed
- `*resolution-table*` and `*package-case-modes*` are copy-on-write: plain hash tables, writers copy under a lock and swap, readers take no mutex. `register-compatibility-package` copies once per package; the load-time keyword seeds publish one table each.
- The reader skips the package-mode lookup for escaped, keyword, and uninterned tokens, where the mode was unused.
- New `indicator-package` resolves a package indicator once per token; `resolve-dialect-symbol` takes the resolved package as an optional argument (was up to three `find-package` calls).
- Package indicator resolution (`indicator-package`, `package-case-mode`, `in-package*`, `read-dialect-file-forms`, `read-from-string*`, `eval*`, and `register-compatibility-package`) now uses `find-package-case-insensitive` to resolve case-mismatched and mixed-case package names and nicknames.
- `compile-file*` prints intermediate forms under a fresh, empty package (`:use nil`), producing fully package-qualified, self-contained output independent of ambient `*package*` state during compilation.
- `*struct-aliases*` and `*package-case-modes*` automatically prune entries for deleted packages on table updates.
- The legacy-path check for `defpackage*`/`in-package*` first tests for `*`, which both names contain.
- `package-case-mode` skips `find-package` when given a package; the printer downcases a name once; the explicit-package branch of `resolve-dialect-symbol` computes the package mode once.
- Measured effect on `bench/reader-cost.lisp` (el-fmt): extra cost over plain Eclector for CL symbols 27 -> 17 ns/char, escaped symbols 5 -> 1.6, package-qualified 12.6 -> 7.8; strings and numbers unchanged.
- `defstruct*` aliasing moved into `%alias-struct` (compiled under `lisp-case`'s policy, calling `struct-all-slot-names` once per struct) so user files compiled with `(optimize (speed 3) (safety 0))` emit zero compiler notes from macro-generated aliasing code.
- `alias-generated` now installs compiler macros for dialect accessors and `(setf ...)` at compile time (even before `fboundp`), allowing SBCL to inline slot access, propagate slot types, and avoid undefined-function style warnings for uppercase structs and CL-named slots in the same file.
- `alias-constructor` and custom 1-arg `(:constructor name)` forms now install `%constructor-compiler-macro` to remap constant keyword arguments at compile time, bypassing the `&rest` / `apply` wrapper.
- Changed license from `GPL-3.0-or-later` to `LLGPL` and added `LICENSE`.
- Enforced ANSI single-colon external-only semantics in `resolve-dialect-symbol` (`pkg:sym` requires `:external` and never auto-interns/auto-exports; `pkg::sym` interns as `:internal`), consistent with the escaped path.
- Fixed keyword reading in `:legacy` packages so unescaped keywords always upcase (matching the README semantics table) instead of returning pre-existing lowercase dialect keywords.
- Dropped the `:dialect` package nickname on `:lisp-case` to avoid user package-name collisions.
- `defstruct*` redefinition now warns and unbinds stale distinct dialect aliases when slots or prefixes change.
- Added `bench/` directory with `reader-cost.lisp` (measuring reader overhead vs plain Eclector) and `defstruct-bench.lisp` (measuring slot access, writes, and constructors against stock `cl:defstruct` under `speed 3`), executable standalone and via `make bench`.
- Pinned Eclector floor version (`:version "eclector" "0.13.0"`) and added `:homepage` and `:bug-tracker` system metadata in `lisp-case.asd`.
- Added `:eof-error-p` and `:eof-value` keywords to `read-from-string*` and documented nil-on-empty default behavior.
- Extended `read-dialect-file-forms` to recognize and process `defpackage*` and `in-package*` within compile-time `eval-when` forms.
- Replaced non-standard `(:documentation ...)` clause in `defpackage` with standard `(setf (documentation ...))` for `lisp-case.loop-keywords`.
- Hardened `repl` reader error handling with `clear-input` recovery.
- Added `check-printer-internals` guard on `sb-impl::output-symbol`, GitHub Actions CI workflow (`.github/workflows/ci.yml`), `TODO.md`, and expanded tests in Sections D, F, G, J, R, S, T, U, and V.
- Fixed 1-arg `(:constructor %name)` without a lambda list across compiled FASLs by generating deterministic interned raw constructors in `:lisp-case.raw-constructors` (`raw-constructor-symbol`) and refreshing `%constructor-compiler-macro` in `alias-constructor`.
- `compile-file*` bypasses the printer patch while emitting the intermediate file (`*bypass-printer-patch*`), and readable output escapes lowercase package prefixes (`|MixedCasePkg|::|bar|`).
- `load*` reads and evaluates one form at a time (no double evaluation of `defpackage*` / `eval-when`, no `*package*` leakage), normalizes `cl:in-package` at top level and inside `eval-when`, honors `:if-does-not-exist`, and binds `*load-pathname*` / `*load-truename*`.
- `with-dialect-reader` no longer binds `cl:*readtable*` to `:preserve`, and `repl`, `load*`, and `read-dialect-file-forms` scope `with-dialect-reader` strictly around reading rather than evaluation or printing.
- Partial escapes (`f\oo`, `:f\oo`, `#:f\oo` in `:legacy` packages), zero-length escapes (`c||ar`), and escaped package prefixes (`|CL|:car`) are handled accurately; removed dead `package-mode-for-indicator` and `canonical-package-indicator`.
- Printer: a `:dialect` package that shadows a lowercase name (`|car|`, `defstruct*`) now prints `COMMON-LISP:car` / `COMMON-LISP:defstruct`; empty, all-dot, numeric-looking and `#`-containing names are escaped; fewer lookups and a bit-table for identifier characters.
- `defstruct*`: slots differing only in case (`x`, `X`) no longer alias onto each other, redefinition refreshes aliases the struct owns (user-replaced functions are preserved across repeated redefinitions), leading docstrings are supported, constructor keywords prefer an exact slot match, and odd-length keyword lists signal an error.
- `(setf package-case-mode)` rejects unknown packages; `make-dialect-client` is defined; `require-package` is used by `read-from-string*`, `eval*` and `register-compatibility-package`.
- `read-dialect-file-forms` matches `defpackage` / `in-package` / `eval-when` by symbol identity and normalizes `cl:in-package` designators to the canonical package name.
- Single-pass ASCII-fast `scan-symbol-case` and early `find-symbol` fast path in `resolve-dialect-symbol`; single scan in `find-package-case-insensitive`.
- Benchmarks: resolver-only column (binding `with-dialect-reader` outside the loop), constructor warmup, custom `(:constructor ...)` case.

### Tried and left out
- Table-first lookup (register `COMMON-LISP` externals and consult the table before `find-symbol`): changes how `car` resolves in shadowing packages and in packages that do not `:use :cl`, and a plain reorder of the lookups lets an inherited legacy symbol beat a registered override (`defstruct` -> `defstruct*`).
- A stack-allocated upcase buffer for keyword lookup: no measurable change (about 7.3 ns/char either way).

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
- Comprehensive verification test suite (Sections A-R) covering standard CL macros (`defclass`, `define-condition`, `defgeneric`/`defmethod`, `deftype`, `defsetf`, `define-setf-expander`, `define-compiler-macro`, `define-symbol-macro`, `define-modify-macro`, `defmacro`), package macros (`defpackage`/`defpackage*`), `format` directives (`~A`, `~S`, `~W`, `~:A`, `~:S`), and `*print-pretty*`.
- Thread-safety synchronization around `*resolution-table*` and `*package-case-modes*`.

### Fixed
- Resolved `nil` lookup in `resolve-dialect-symbol` and `print-dialect-symbol-full` by checking `gethash`'s `present-p` return value.
- Added validation for malformed `(:case-mode)` clauses in `defpackage*` and `in-package` arity in `read-dialect-file-forms`.
- Tracked `install-repl-patch` state explicitly via `*repl-patch-installed*` and signaled `end-of-file` on EOF instead of terminating the image.

## [0.1.0] - 2026-11-09

### Added
- Initial prototype of `lisp-case` with Eclector-based reader, per-package `:legacy` and `:dialect` case modes, SBCL `sb-impl::output-symbol` printer patch, basic `defstruct*`, and `compile-file*`/`load*`.

