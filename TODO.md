# lisp-case -- Publish Todo List

Ordered by priority. Items 1-6 are the actual publish blockers; 7-12 are pre-Quicklisp polish; 13-17 are post-release.

## Pre-release (blockers)

- [x] **Fix README resolution-table prose** -- `readme.md`, "How it works" section. Clarified that lambda-list keywords, `LOOP` keywords, and `def*` macros resolve via the static table, while standard CL names resolve via inherited-legacy fallback for packages that `:use :cl`. Packages omitting `:cl` get case-preserving user symbols.
- [x] **Add `:homepage` and `:bug-tracker` to `lisp-case.asd`** -- Added to both `lisp-case` and `lisp-case/tests` systems.
- [x] **Pin Eclector minimum version** -- `lisp-case.asd`: `:depends-on ((:version "eclector" "0.13.0"))`.
- [x] **Verify `:documentation` in `defpackage`** -- `src/lisp-case.lisp`: Replaced non-standard `(:documentation ...)` clause in `defpackage :lisp-case.loop-keywords` with standard ANSI `(setf (documentation (find-package ...) t) ...)`.
- [x] **Run full test suite on a clean SBCL 2.6.9** -- Verified `(asdf:test-system :lisp-case)` in a clean image with only Quicklisp + Eclector: `All dialect tests (A-T) passed successfully.` with 0 warnings.
- [x] **Fix "happends" typo** -- `readme.md`, "Features" section: fixed "happends" -> "happens".

## Pre-Quicklisp (should do)

- [x] **Document `read-from-string*` nil-on-empty behavior** -- Added `:eof-error-p` (default nil) and `:eof-value` (default nil) keywords to `read-from-string*`, documented nil-on-empty default and divergence from `cl:read-from-string` in docstring and `readme.md`, with tests in Section R.
- [x] **Strengthen the `compile-file*` double-evaluation warning** -- Added concrete `(eval-when (:compile-toplevel) (defvar *x* (expensive-init)))` example to docstring and `readme.md`.
- [x] **Document (or fix) `defpackage*` must be top-level for `compile-file*`** -- Extended `read-dialect-file-forms` to recognize and process `defpackage*` and `in-package*` inside `(eval-when (:compile-toplevel) ...)`, tested in Section R.
- [x] **Audit `repl` error handling for stream errors** -- Audited and hardened `repl` with `clear-input` stream recovery upon reader errors, tested in Section R.
- [x] **Document `:preserve-whitespace` omission** -- Documented in `read-from-string*` docstring and `readme.md` that callers needing whitespace preservation should invoke `eclector.reader:read-from-string` directly.
- [x] **Add non-x86 memory-model note to "Porting notes"** -- Added RCU acquire/release considerations for weakly ordered architectures (ARM, POWER) under "Porting notes" in `readme.md`.

## Post-release / nice-to-have

- [ ] **CCL port** -- `ccl::write-pname` / `ccl::write-symbol`, `ccl:package-local-nicknames`, and `:if-feature :ccl` dispatch in `lisp-case.asd` (already sketched in "Porting notes"). Also audit `sb-kernel:find-defstruct-description` fallback and deleted-package detection (`ccl:package-name` on deleted packages).
- [ ] **Re-verify against `el-fmt`'s `notes.py`** -- External repository; run `el-fmt` under `speed 3` with `lisp-case` loaded and confirm zero compiler notes on `defstruct*` forms.
- [ ] **Quicklisp submission** -- Submit `0.3.0` to Quicklisp (SBCL-only, Eclector floor `0.13.0`, LLGPL license).
- [ ] **Evaluate `install-simple-mode` placement** -- Consider moving the CL3 `:invert` trick to a separate `lisp-case/extras` system or standalone utility.
- [ ] **Optional ELS tool-paper writeup** -- Lexically scoped case policy, escape-preserving resolution, printer hook, CLHS macro-synthesis audit, portable ANSI FASLs, benchmarks.
