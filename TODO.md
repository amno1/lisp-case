# lisp-case -- Todo List

State: all pre-release blockers and pre-Quicklisp items are closed. What remains is final verification, the release act, and post-release work.

## Final verification (before tagging)

- [x] **Confirm `.github/workflows/ci.yml` exists** -- the changelog says it was added, verified at `.github/workflows/ci.yml` (SBCL 2.4.11 / 2.5.11 / 2.6.9, `asdf:test-system :lisp-case`).
- [x] **Confirm `LICENSE` exists** -- LLGPL text verified in repo root, matching `:license "LLGPL"` in `lisp-case.asd`.
- [x] **Confirm `bench/` is wired into `make bench`** -- verified `Makefile` runs both `bench/reader-cost.lisp` and `bench/defstruct-bench.lisp` via `make bench`.
- [x] **Run `(asdf:test-system :lisp-case)` one final time on a clean SBCL 2.6.9** -- clean execution passed with zero warnings (`All dialect tests (A-V) passed successfully.`).
- [x] **Check git status for stray files** -- zero stray `.fasl`, backup, or temp files in tree.

## Release (0.3.0)

- [x] **Tag `0.3.0` / `v0.3.0`** -- annotated tags pointing to the final 0.3.0 release commit.
- [x] Applied P0/P1/P2 fixes (see CHANGELOG 0.3.0); tests A-V pass.
- [ ] **Push tags** -- `git push origin 0.3.0 v0.3.0`.
- [ ] **Create GitHub release** -- title `0.3.0`, body copied from `CHANGELOG.md` `## [0.3.0]` section, attach nothing (Quicklisp resolves from the tag).
- [ ] **Submit to Quicklisp** -- open a PR or issue on `quicklisp/quicklisp-projects` adding `lisp-case` with the repo URL, tag `0.3.0`, and notes: SBCL-only, Eclector floor `0.13.0`, LLGPL license.

## Post-release (ordered by value)

- [ ] **CCL port** -- `ccl::write-pname` / `ccl::write-symbol`, `ccl:package-local-nicknames`, `sb-thread` replacement in `with-table-update`, `:if-feature :ccl` dispatch in `lisp-case.asd` (sketched in "Porting notes"). Also audit `sb-kernel:find-defstruct-description` fallback and deleted-package detection (`ccl:package-name` on deleted packages) across `defstruct*`, `prune-dead-package-modes`, and `printer.lisp`.
- [ ] **Re-verify against `el-fmt`'s `notes.py`** -- external repository; run `el-fmt` under `(speed 3)` with `lisp-case` loaded and confirm zero compiler notes on `defstruct*` forms. This is the real-world validation of the Section S/T zero-note tests.
- [ ] **Evaluate `install-simple-mode` placement** -- decide whether the CL3 `:invert` trick stays in `lisp-case` or moves to `lisp-case/extras` / a standalone utility. The changelog records it as a deferred decision.
- [ ] **Optional ELS tool-paper writeup** -- lexically scoped case policy, escape-preserving resolution (`interpret-token` + `escape-ranges`), printer hook, CLHS macro-synthesis audit (only `defstruct` synthesizes), portable ANSI FASLs, benchmarks. Sections A-V are already the evidence base.

## Deferred / won't do (recorded in `CHANGELOG.md` "Tried and left out")

- ~~Table-first lookup (register CL externals and consult the table before `find-symbol`)~~ -- changes how `car` resolves in shadowing packages and packages that do not `:use :cl`; lets inherited legacy symbols beat registered overrides.
- ~~Stack-allocated upcase buffer for keyword lookup~~ -- no measurable change (~7.3 ns/char either way).

## Known non-blocking notes to keep an eye on

- **`#.` reader-eval** is not intercepted (documented in README). If a dialect file needs dialect-aware code generation at read time, use `eval*` / `compile-file*`.
- **Copy-on-write tables** are correct on x86 TSO; the README's porting note flags the acquire/release requirement for ARM/POWER ports.
- **`defstruct*` redefinition aliasing** is not thread-safe against concurrent callers (documented in the `defstruct*` docstring). This is a deliberate limitation, not a bug to fix before release.
