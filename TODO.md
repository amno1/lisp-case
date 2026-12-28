# lisp-case -- Todo List

This used to be a todo-list, but I have since moved over to a different solution for this problem, so I don't plan to work on this. I am still open to dialogue if someone thinks this is useful, but I doubt the subtle problems it causes are worth it. Perhaps if we upgraded it to full Clisp idea? IDK. Currently I don't have plans to work on this, but I have left todo list as a list of ideas if anyone ever looks at this.

## Final verification (before tagging)

- [x] **Confirm `.github/workflows/ci.yml` exists** -- verified at `.github/workflows/ci.yml` (SBCL 2.4.11 / 2.5.11 / 2.6.9, `asdf:test-system :lisp-case`).
- [x] **Confirm `LICENSE` exists** -- LLGPL text verified in repo root, matching `:license "LLGPL"` in `lisp-case.asd`.
- [x] **Confirm `bench/` is wired into `make bench`** -- verified `Makefile` runs both `bench/reader-cost.lisp` and `bench/defstruct-bench.lisp` via `make bench`.
- [x] **Run `(asdf:test-system :lisp-case)` one final time on a clean SBCL 2.6.9** -- clean execution passed with zero warnings (`All dialect tests (A-V) passed successfully.`).
- [x] **Check git status for stray files** -- zero stray `.fasl`, backup, or temp files in tree.

## Release (0.3.1)

- [x] **Tag `0.3.1` / `v0.3.1`** -- annotated tags pointing to the 0.3.1 release commit.
- [x] Applied P0/P1/P2 fixes; tests A-V pass.
- [ ] **Push tags** -- `git push origin 0.3.1 v0.3.1`.
- [ ] **Create GitHub release** -- title `0.3.1`, body written from `git log v0.3.0..v0.3.1`, attach nothing.

## Post-release (ordered by value)

- [ ] **CCL port** -- `ccl::write-pname` / `ccl::write-symbol`, `ccl:package-local-nicknames`, `sb-thread` replacement in `with-table-update`, `:if-feature :ccl` dispatch in `lisp-case.asd` (sketched in "Porting notes"). Also audit `sb-kernel:find-defstruct-description` fallback and deleted-package detection (`ccl:package-name` on deleted packages) across `defstruct*`, `prune-dead-package-modes`, and `printer.lisp`.
- [ ] **Evaluate `install-simple-mode` placement** -- decide whether the CL3 `:invert` trick stays in `lisp-case` or moves to `lisp-case/extras` / a standalone utility.

## Deferred / won't do

- ~~Table-first lookup (register CL externals and consult the table before `find-symbol`)~~ -- changes how `car` resolves in shadowing packages and packages that do not `:use :cl`; lets inherited legacy symbols beat registered overrides.
- ~~Stack-allocated upcase buffer for keyword lookup~~ -- no measurable change (~7.3 ns/char either way).

## Known non-blocking notes to keep an eye on

- **`#.` reader-eval** is not intercepted (documented in README). If a dialect file needs dialect-aware code generation at read time, use `eval*` / `compile-file*`.
- **Copy-on-write tables** are correct on x86 TSO; the README's porting note flags the acquire/release requirement for ARM/POWER ports.
- **`defstruct*` redefinition aliasing** is not thread-safe against concurrent callers (documented in the `defstruct*` docstring). This is a deliberate limitation, not a bug to fix before release.
