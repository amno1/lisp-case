# Changelog

All notable changes to `lisp-case` are documented in this file.

## [0.3.1] - 2026-12-28

### Added
- `bench/file-cost.lisp`, run by `make bench`, which times reading whole source files with SBCL's reader, Eclector and `lisp-case`.
- A "Limitations" section and Eclector fork benchmark results in the README.

### Fixed
- A FASL made by `compile-file*` from a file with backquote no longer needs Eclector to load. Backquote and comma are now read into SBCL's own forms.
- `defstruct*` returns the structure name, as `cl:defstruct` does.
- `compile-file*` no longer miscompiles when the caller's `*print-base*`, `*read-base*` or readtable case differs from the standard one.
- The CI test step runs `sbcl` instead of the implementation name that the setup action puts in `LISP`.
- README: the FASL loading claim, the `#.` description, the order of the example, and the installation steps.

## [0.3.0] - 2026-11-26

### Added
- `bench/` directory with `reader-cost.lisp` (plain Eclector vs resolver vs `read-from-string*`) and `defstruct-bench.lisp` (reads, writes, default and custom keyword constructors vs `cl:defstruct` under `speed 3`), runnable standalone and via `make bench`.
- `make-dialect-client` constructor and `*repl-read-function*` hook for downstream dialects using `install-repl-patch`.
- `:eof-error-p` and `:eof-value` keywords on `read-from-string*` (documenting the nil-on-empty default).
- `check-printer-internals` guard on `sb-impl::output-symbol`, GitHub Actions CI workflow (`.github/workflows/ci.yml`), `LICENSE` (LLGPL), `TODO.md`, and expanded test suite covering Sections A-V.

### Changed
- Changed license from `GPL-3.0-or-later` to `LLGPL`, pinned Eclector floor version (`0.13.0`), and added `:homepage` and `:bug-tracker` metadata in `lisp-case.asd`.
- Dropped the `:dialect` package nickname on `:lisp-case` to avoid user package-name collisions.
- `*resolution-table*`, `*package-case-modes*`, and `*struct-aliases*` are copy-on-write: plain hash tables, writers copy under a lock and swap, readers take no mutex. `register-compatibility-package` copies once per package; the load-time keyword seeds publish one table each.
- `*struct-aliases*` and `*package-case-modes*` automatically prune entries for deleted packages on table updates.
- Reader fast paths: `indicator-package` resolves package indicators once per token, `resolve-dialect-symbol` checks `find-symbol` early without repeating the lookup on miss, ASCII-fast `scan-symbol-case` replaces `notany`, `find-package-case-insensitive` scans `list-all-packages` in one pass, and the legacy bootstrap check pre-tests for `*`.
- Printer fast paths: short-circuits same-package mode lookups, reuses `name` without allocating `string-downcase` or probing `*resolution-table*` when unnecessary (e.g. `:dialect` symbols in `:legacy` packages), emits unescaped `output-escaped-token` bodies in a single `write-string`, checks `plain-dialect-token-p` lazily, and uses a 128-bit ASCII table for identifier characters.
- Package indicator resolution (`indicator-package`, `package-case-mode`, `in-package*`, `read-dialect-file-forms`, `read-from-string*`, `eval*`, `register-compatibility-package`, and `unregister-compatibility-package`) resolves package names and nicknames case-insensitively; `(setf package-case-mode)` and `require-package` reject unknown packages.
- `compile-file*` emits intermediate forms under a fresh empty package (`:use nil`) with `*bypass-printer-patch*` and `*print-circle*` enabled, keeping output self-contained and preserving shared uninterned symbols.
- `load*` evaluates dialect source files one form at a time (eliminating double evaluation of `defpackage*`/`eval-when` and `*package*` leakage), normalizes `cl:in-package` at top level and inside `eval-when`, honors `:if-does-not-exist` (`t`/`nil`), and binds `*load-pathname*` and `*load-truename*`.
- `with-dialect-reader` no longer binds `cl:*readtable*`, and `repl`, `load*`, and `read-dialect-file-forms` scope it strictly around reading.
- `defstruct*` aliasing moved into `%alias-struct` (compiled under `lisp-case`'s policy, calling `struct-all-slot-names` once per struct) so user files compiled with `(optimize (speed 3) (safety 0))` emit zero compiler notes from macro-generated aliasing code.
- `alias-generated` and `alias-constructor` install compiler macros at compile time (`%forward-compiler-macro` and `%constructor-compiler-macro`), allowing SBCL to inline slot access, propagate slot types, and bypass `&rest`/`apply` remapping for constant keyword calls.
- Replaced non-standard `(:documentation ...)` clause in `defpackage` with standard `(setf (documentation ...))`.
- Removed dead `package-mode-for-indicator` and `canonical-package-indicator`.

### Fixed
- Enforced ANSI single-colon external-only semantics in `resolve-dialect-symbol` (`pkg:sym` requires `:external` and never auto-interns/auto-exports; `pkg::sym` interns as `:internal`), consistent with the escaped path.
- Fixed keyword reading in `:legacy` packages so unescaped keywords always upcase (matching the README semantics table) instead of returning pre-existing lowercase dialect keywords.
- Fixed partial escapes (`f\oo`, `:f\oo`, `#:f\oo` in `:legacy` packages), zero-length escapes (`c||ar`), and escaped package prefixes (`|CL|:car`).
- Fixed `read-dialect-file-forms` to process `defpackage*`/`in-package*` inside compile-time `eval-when`, match operators by symbol identity, and normalize `cl:in-package` designators to canonical package names.
- Fixed 1-arg `(:constructor %name)` without a lambda list across compiled FASLs by generating deterministic interned raw constructors in `:lisp-case.raw-constructors` (`raw-constructor-symbol`) and refreshing `%constructor-compiler-macro` in `alias-constructor`.
- Fixed `defstruct*` edge cases: case-colliding slots (`x`, `X`) no longer alias onto each other, redefinition warns/unbinds stale owned aliases while refreshing kept aliases and preserving user-replaced functions, leading docstrings are supported, constructor keywords and `:default-initargs` prefer exact slot matches, odd-length keyword lists signal an error, and macroexpansions emit package name strings rather than `#<PACKAGE>` objects.
- Fixed printer round-tripping: readable output escapes lowercase package prefixes (`|MixedCasePkg|::|bar|`), shadowed lowercase names print with prefixes (`COMMON-LISP:car`, `COMMON-LISP:defstruct`), registered uppercase `:dialect` and mixed-case `:legacy` symbols print readably across package modes, and empty/all-dot/numeric-looking/`#`-containing names are escaped.
- Hardened `repl` with `clear-input` reader-error recovery and `cl:in-package` normalization via `normalize-in-package-form`.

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

