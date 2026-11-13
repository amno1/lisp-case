# lisp-case -- TODO

## Blockers (Publish)

- [x] Switch license from `GPL-3.0-or-later` to `LLGPL` in `lisp-case.asd`, `readme.md`, and add `LICENSE`.
- [x] Enforce ANSI single-colon external-only semantics in `resolve-dialect-symbol` (`pkg:sym` errors on internal/unexported/missing without interning/exporting; `pkg::sym` interns as `:internal`), document in `readme.md`, and add tests in `tests/tests.lisp`.

## Pre-Quicklisp

- [x] Add GitHub Actions CI workflow (`.github/workflows/ci.yml`) running `make test` (`asdf:test-system :lisp-case`) across SBCL `2.4.11`, `2.5.11`, and `2.6.9`.
- [x] State tested SBCL version (`2.6.9`) in `readme.md` and guard `sb-impl::output-symbol` cleanly via `check-printer-internals` (signaling a clear error naming `(lisp-implementation-version)`).
- [x] Document keyword load-order dependency in `readme.md` table footnote.
- [x] Link `TODO.md` from `readme.md` `## Status` section.
- [x] Add `defpackage*` string-name vs keyword-name tests in both `:dialect` and `:legacy` modes.
- [x] Document `compile-file*`'s `eval-when` `:compile-toplevel` evaluation ("at least twice") with concrete examples in `readme.md` and `read-dialect-file-forms` docstring.
- [x] Drop `:dialect` package nickname from `:lisp-case` to avoid shadowing/name conflicts.
- [x] Case-insensitive package resolution (`find-package-case-insensitive`) for `canonical-package-indicator`, `package-mode-for-indicator`, `indicator-package`, `package-case-mode`, `(setf package-case-mode)`, `in-package*`, and `read-dialect-file-forms`.
- [x] Self-contained `compile-file*` intermediate file emission under a fresh empty package (`:use nil`).
- [x] Automatic pruning of dead package entries in `*struct-aliases*` on table updates.
- [x] Add tests for `(in-package "CL-USER")` vs `(in-package :cl-user)` vs `(in-package 'cl-user)` with execution order independence and mixed-case package indicator resolution.
- [x] Accurate resolution table documentation in `readme.md` distinguishing static table seeds (lambda-list, loop keywords, `def*`) from inherited-legacy resolution for CL symbols.
- [x] Add `:homepage` and `:bug-tracker` system metadata to `lisp-case.asd`.
- [x] Pin Eclector floor version (`:version "eclector" "0.13.0"`) in `lisp-case.asd`.
- [x] Replace non-standard `(:documentation ...)` in `defpackage` with standard `(setf (documentation ...))` for `:lisp-case.loop-keywords`.
- [x] Document `read-from-string*` nil-on-empty behavior, add `:eof-error-p` / `:eof-value` keyword support, and document `:preserve-whitespace` omission.
- [x] Extend `read-dialect-file-forms` to recognize `defpackage*` and `in-package*` inside `(eval-when (:compile-toplevel) ...)`.
- [x] Audit and test `repl` stream error and reader error recovery (`clear-input`).
- [x] Add non-x86 memory-model note for RCU table publishing to "Porting notes" in `readme.md`.
- [x] Verified full test suite A-T on clean SBCL 2.6.9.

## `defstruct*` for speed-critical code

Goal: callers (such as `el-fmt` and `gage4`) can compile `defstruct*` forms under `(declaim (optimize (speed 3) (safety 0)))` with zero compiler notes and accessors matching `cl:defstruct` performance.

- [x] Move `defstruct*` aliasing into compiled helper `%alias-struct` so user files emit zero compiler notes under `(speed 3) (safety 0)`.
- [x] Install `%forward-compiler-macro` at compile time in `alias-generated` so uppercase struct accessors and setters inline and propagate slot types (verified against `cl:defstruct` over `1e8` iterations: ~0.028s / 0 bytes consed, matching `cl:defstruct`).
- [x] Remap constant constructor keywords at compile time via `%constructor-compiler-macro`, keeping runtime `&rest` fallback only for dynamic/indirect calls.
- [x] Call `struct-all-slot-names` (`find-defstruct-description`) once per struct in `%alias-struct`.
- [x] Document concurrent-redefinition limitations and warn + remove stale distinct dialect aliases on `defstruct*` redefinition when slots or prefixes change.
- [x] Verify CL-named slots (`(defstruct* (c) char case)`) compile with zero compiler notes and zero warnings under `speed 3`.
- [x] Add `speed 3` `compile-file*` tests for `:type vector`, `:named`, `:copier nil`, `:conc-name nil`, `:print-object`, and `:print-function` (Sections S & T).
- [ ] Re-verify against `el-fmt`'s `notes.py` (external repository).

## Post-release / nice-to-have

- [x] Add a `bench/` directory with `reader-cost.lisp` and `defstruct-bench.lisp` (wired into `make bench`).
- [ ] CCL port (`ccl::write-pname` / `ccl::write-symbol`, `ccl:package-local-nicknames`) with `:if-feature` dispatch in `lisp-case.asd`.
- [ ] Quicklisp submission once CI is green on a tagged release.
- [ ] Evaluate whether `install-simple-mode` (`:invert`) should stay in `lisp-case` or move to a separate utility.
- [ ] Optional ELS tool-paper writeup (lexically scoped case policy, escape-preserving resolution, printer hook, CLHS macro synthesis audit, portable ANSI FASLs, benchmarks).
