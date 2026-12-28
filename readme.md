# lisp-case

> Own the case.

Welcome to `lisp-case` - a cold case worth reopening! 

Puns aside, lisp-case provides a case-sensitive and case-preserving dialect of Common Lisp that operates at the lexical boundary, and is backwards-compatible with the existing Common Lisp code. 

It means `foo`, `Foo`, and `FOO` are three different symbols in this dialect. Case sensitivity is controlled per package: `:dialect` packages are case-sensitive, while `:legacy` packages (the default) keep standard behaviour. There are exceptions, listed under [Limitations](#limitations).

The architecture is split in two: an implementation independent reader built on top of Eclector, and an implementation-specific printer patch. Unfortunately, it is impossible to achieve true WYSIWYG case-sensitivity without poking into printer internals, but at least we can do it entirely from an external package, so we don't need to fork the Lisp implementation. This package provides an implementation for SBCL, but I would be happy if someone would like to try it in other implementations.

## Quickstart

`lisp-case` is not in Quicklisp, so clone it into your local projects first:

```bash
git clone https://github.com/amno1/lisp-case ~/quicklisp/local-projects/lisp-case
```

Then, in SBCL:

```lisp
(ql:quickload :lisp-case)
(lisp-case:install-printer-patch)
(lisp-case:repl)
```

## Features

The case-sensitivity is controllable per package.

The reader emits **ANSI-compatible output**, which means standard Common Lisp symbols work as expected after the reader phase. The reader maps `car` to `CL:CAR` before the compiler sees it. Thus the compiler, CLOS, the package system, and the FASL loader remain unaffected.

This is also relatively efficient since all the translation happens at read and print time, so compiled code runs at native ANSI speed, modulo printing. The one exception is a `defstruct*` keyword constructor called through `funcall` or `apply`, which goes through a small wrapper that remaps the keywords. Reading is slightly more expensive, so if you call Lisp reader at runtime it is also slightly more expensive and printing is a bit more expensive.

To be as least intrusive as possible, the legacy is the default mode, i.e. every existing package stays in `:upcase` mode unless it explicitly opts in.

The WYSIWYG printing guarantee is provided by `prin1` (and `print`, `format ~S`), which outputs lowercase for standard CL symbols in dialect mode (`car` rather than `CAR`) and escaped exact case for dialect symbols (`|foo|`, `|Foo|`). In accordance with ANSI CL 22.1.3.3.2, `princ` (and `format ~A`) outputs the characters of the symbol's `symbol-name` without package prefixes or vertical-bar delimiters (`CAR` for `cl:car`, `foo` for `|foo|`).

Everything happens at read or print time, which means the compiler is unaware and independent of case sensitivity. 
Since we don't touch the compiler, FASL files remain standard ANSI FASLs with no special loader or load-time translation. A FASL from a file without `defpackage*` or `defstruct*` forms loads into an SBCL without `:lisp-case`. The other two need `:lisp-case` at load time: `defpackage*` records the case mode of the package, and `defstruct*` creates its aliases. Since a dialect package is normally declared with `defpackage*`, expect to load `:lisp-case` before your FASLs. Legacy packages are untouched, so Quicklisp and external libraries keep working after `:lisp-case` is loaded.

## REPL Scope and Usage

The dialect reader applies to `read-from-string*`, `compile-file*`, `load*`, and the interactive `(lisp-case:repl)` loop.

To start an interactive dialect session:

```lisp
(lisp-case:repl)
```

`lisp-case:repl` runs a read-eval-print loop under `with-dialect-reader`, displays a banner with the active package and its case mode, synchronizes `*package*` across `(in-package* ...)` at the prompt, recovers cleanly from reader and evaluation errors, and restores the caller's `*package*`, `*readtable*`, and printer patch state upon EOF exit.

For users who prefer to patch SBCL's top-level REPL directly rather than running a sub-REPL, `(lisp-case:install-repl-patch)` and `(lisp-case:uninstall-repl-patch)` are provided as an **optional, unofficial SBCL-only** hook over `sb-int:*repl-read-form-fun*`. Downstream dialects built on `lisp-case` can also set `*repl-read-function*` to a one-argument stream reader used by the REPL patch. Because SBCL's internal REPL hooks are not part of any standard and may change across SBCL releases, neither hook is installed automatically at load time.

Like standard ANSI `CL:LOAD`, `load*` evaluates dialect source files one form at a time and dynamically binds `*package*`, `*readtable*`, `*load-pathname*`, and `*load-truename*` around file evaluation, so `in-package` forms within a loaded file take effect while evaluating that file without leaking into the caller's ambient session.

Note on `compile-file*` and `eval-when`: because `compile-file*` first reads the source file with `read-dialect-file-forms` (evaluating top-level `defpackage`/`defpackage*` and `in-package`/`in-package*` forms, including those inside `(eval-when (:compile-toplevel ...) ...)`, at read time so subsequent tokens read in the right package), and then passes the expanded forms to `cl:compile-file`, `:compile-toplevel` `eval-when` bodies run **at least twice** (once at read time, once at compile time, plus load/execution time if `:load-toplevel` or `:execute` are specified). For example, `(eval-when (:compile-toplevel) (defvar *x* (expensive-init)))` runs `expensive-init` at read time and compile time. Keep compile-time `eval-when` bodies idempotent. `:execute` / `eval` situations are not run at read time.

## How it works

The trick is in the reader. The Lisp compiler processes the form after reader has finished with it. It is really an AST processor that resolves symbols by symbol identity. It doesn't care how a symbol was spelled in the source text which is what we are trying to exploit here.

If we do all the case translation in the reader, the compiler only ever sees ordinary symbols. That is what "own the case" is here: the package owns the policy, the reader owns the mechanism, and the runtime doesn't even know we're here. It means, we can resolve each symbol token based strictly on the **case mode of its target package**:

| Token                | :legacy package      | :dialect package                   |
|----------------------|----------------------|------------------------------------|
| `car`                | `CL:CAR`             | `CL:CAR`                           |
| `foo`                | `FOO`                | `\|foo\|`                          |
| `Foo`                | `FOO`                | `\|Foo\|`                          |
| `FOO`                | `FOO`                | `FOO`                              |
| `\|car\|`            | `\|car\|`            | `\|car\|`                          |
| `&key`               | `CL:&KEY`            | `CL:&KEY`                          |
| `&optional`          | `CL:&OPTIONAL`       | `CL:&OPTIONAL`                     |
| `for`                | `FOR`                | `LISP-CASE.LOOP-KEYWORDS::FOR`     |
| `in`                 | `IN`                 | `LISP-CASE.LOOP-KEYWORDS::IN`      |
| `collect`            | `COLLECT`            | `LISP-CASE.LOOP-KEYWORDS::COLLECT` |
| `:test`              | `:TEST`              | `:TEST`                            |
| `:foo`               | `:FOO`               | `:\|foo\|`*                        |
| `alexandria:flatten` | `ALEXANDRIA:FLATTEN` | `ALEXANDRIA:FLATTEN`               |
| `my-app:ext-fn`      | `my-app:\|ext-fn\|`  | `my-app:\|ext-fn\|`**              |
| `my-app::int-fn`     | `my-app::\|int-fn\|` | `my-app::\|int-fn\|`**             |

*\*Keywords in dialect mode: if `:|foo|` already exists it is returned; else if `:FOO` already exists it is returned; else `:|foo|` is interned. The exact-case preference keeps keyword identity stable once a dialect keyword is introduced, while the uppercase fallback preserves interoperability with pre-existing standard and Quicklisp keywords. **Load-order note:** the `:FOO` fallback applies only if `:FOO` already exists in `KEYWORD` when `:foo` is first read (in practice, when the legacy library defining the macro or API has already been loaded); if dialect code reads `:foo` before that library loads, `:|foo|` is interned and cached for subsequent reads.*

*\*\*Explicit package prefixes (`pkg:sym` and `pkg::sym`) enforce standard ANSI colon semantics in both `:legacy` and `:dialect` modes: single-colon `pkg:sym` requires an `:external` symbol (signaling an error on internal, unexported inherited, or missing symbols without interning or exporting anything), while double-colon `pkg::sym` accesses internal/inherited symbols and interns new symbols as `:internal`. Package designators in package qualifiers, `in-package*`, and `package-case-mode` are resolved case-insensitively (trying exact match, uppercase, and case-insensitive matching across package names and nicknames), so lowercase indicators like `cl-user:sym` or `mixedcasepkg:sym` resolve correctly to `COMMON-LISP-USER` or `MixedCasePkg` regardless of whether the keyword `:cl-user` was interned in lowercase or uppercase.*

Lambda-list keywords (`&key`, `&optional`, `&rest`, etc.), standard `LOOP` macro keywords, and the `def*` macros resolve through the static lookup table; ordinary Common Lisp names (like `car` and `defun`) resolve through the inherited-legacy fallback for packages that `:use :cl`. Packages that do not `:use :cl` (e.g. `(:use)`) get ordinary case-preserving user symbols unless explicitly qualified (`cl:car`). Loop keywords are interned in a dedicated `LISP-CASE.LOOP-KEYWORDS` package (or resolved from `COMMON-LISP` if already standard CL symbols like `do`, `when`, `unless`, `if`) to avoid polluting the `COMMON-LISP` package. User names intern exactly as we write them. In `:dialect` packages, an explicitly escaped token (`|...|` or `\`) bypasses the resolver and interns verbatim; in `:legacy` packages, partial escapes follow ANSI rules (preserving escaped characters while upcasing unescaped ones, e.g. `f\oo` -> `|FoO|`). Dialect macros like `defpackage*` and `in-package*` resolve seamlessly through the resolver's inherited-symbol fallback when `(:use :lisp-case)` is present.

In a legacy package, the tokens `defpackage*` and `in-package*` (unqualified, unescaped) resolve through the registry to `LISP-CASE:DEFPACKAGE*` and `LISP-CASE:IN-PACKAGE*`. This makes the initial bootstrap in `CL-USER` work: `(in-package* :my-app)` enters the dialect world from a legacy default package. Every other lowercase token in a legacy package follows stock upcasing. Similarly, inside `with-standard-io-syntax`, `read-from-string*` still activates the Eclector dialect client, and because `with-standard-io-syntax` binds `*package*` to `CL-USER` (`:legacy`), unqualified tokens resolve in legacy mode unless an explicit `:package` argument is passed.

Note on `read-from-string*`: Like `cl:read-from-string`, `read-from-string*` accepts `:start` and `:end` bounding index designators. By default, empty input returns `NIL` (diverging from `cl:read-from-string`, which defaults `eof-error-p` to true); pass `:eof-error-p t` to signal `end-of-file` on empty input or `:eof-value <val>` for a custom return value. Callers requiring whitespace preservation should invoke `eclector.reader:read-from-string` directly.

The form after `#.` is read by the dialect reader and then evaluated with `*package*` bound to the current package. Only code inside it that calls `cl:read` or `cl:read-from-string` itself gets the standard `:upcase` reader.

### Macro symbol synthesis: why only `defstruct*` is shadowed

An audit of the Common Lisp HyperSpec (CLHS) confirms that `defstruct` is the **only** standard Common Lisp macro that synthesizes new user-visible symbol names via string concatenation (`make-<name>`, `<name>-p`, `copy-<name>`, and `<name>-<slot>`). Under standard ANSI `cl:defstruct`, those fixed prefixes and suffixes are concatenated in uppercase (`MAKE-user-data`, `user-data-P`, `COPY-user-data`).

All other standard defining macros -- `defclass`, `define-condition`, `defgeneric`, `defmethod`, `deftype`, `define-compiler-macro`, `define-symbol-macro`, `define-modify-macro`, `defsetf`, `define-setf-expander`, and `defmacro` -- take every user-visible class, condition, generic function, reader, writer, accessor, or expander symbol directly from the forms supplied by the programmer, without synthesizing new names behind the scenes. Consequently, `lisp-case` does not need a broader shadow macro bundle: routing `defstruct` to `defstruct*` in the resolution table is sufficient for the entire standard macro surface.

Package modes default to `:legacy` so are backward compatible by default. To use this dialect in a package, opt in:

```lisp
(lisp-case:defpackage* :my-app
  (:use :cl :lisp-case)
  (:case-mode :dialect))
```

## Printer Hook

Loading `lisp-case` does not modify SBCL's internal printer until you explicitly activate it:

```lisp
(lisp-case:install-printer-patch)
```

To revert to the stock SBCL printer at any time:

```lisp
(lisp-case:uninstall-printer-patch)
```

When active, dialect symbols print case-sensitively, preserving mixed-case package prefixes and local nicknames, while standard CL symbols print lowercase in dialect packages. In `:legacy` packages, the printer uses a zero-overhead fast-path fallback to stock SBCL printing. The test suite verifies this hook and cleans up afterwards, leaving the host image in its original unpatched state. Note: `uninstall-printer-patch` also validates printer internals via `check-printer-internals` before restoring, ensuring consistent safety checks across both operations.

## Example

```lisp
(lisp-case:defpackage* :my-app
  (:use :cl :lisp-case)
  (:case-mode :dialect))

(in-package* :my-app)

(defstruct* user-data
  name
  age)

(make-user-data :name "Alice" :age 30)
;; => #S(|user-data| :|name| "Alice" :|age| 30)

(user-data-name (make-user-data :name "Bob"))
;; => "Bob"

(eq 'foo 'Foo)
;; => NIL

(defun add-keys (&key ((:a a) 1) ((:b b) 2))
  (+ a b))

(add-keys :a 10 :b 20)
;; => 30

(loop for x in '(1 2 3) collect (* x 10))
;; => (10 20 30)
```

Because `defstruct` is the only standard macro that synthesizes new symbols via string concatenation, `defstruct*` intercepts that generation so the accessors, predicates, copiers, and constructors get the right case and accept both case styles for keyword arguments across the full option set (`:conc-name`, `:constructor`, `:predicate`, `:copier`, `:include`, `:default-initargs`, `:type`, `:named`, `:initial-offset`, `:print-object`, `:print-function`). Bare `(:constructor)` with no value is rejected (omit `:constructor` for the default `make-<name>` constructor, or pass `(:constructor nil)` to suppress constructor generation). For `(:include ...)` structures, aliases for inherited slots are discovered from SBCL's `defstruct-description`; when compiling a child struct in a separate file whose parent FASL has not yet been loaded into the compile-time image, the `:load-toplevel` pass completes the inherited-slot aliases when the FASL loads.

## Limitations

**Names that lose their case or are shared**

* In a `:dialect` package these `LOOP` words read as one symbol each, with an uppercase name, shared by all dialect packages: `above across always appending as being below by collect collecting counting doing downfrom downto each else end external-symbol external-symbols finally for from hash-key hash-keys hash-value hash-values in initially into it maximize maximizing minimize minimizing named nconcing never of of-type on present-symbol present-symbols repeat sum summing symbols then thereis to until upfrom upto using while with`. `(symbol-name 'end)` is `"END"`, and two packages that both `(defun to ...)` redefine the same function. Local variables with these names work, but don't use them for your own functions or global variables. Writing `|to|` gives a package its own symbol, but then `LOOP` in that package no longer understands `to`.
* For a name inherited from `COMMON-LISP` or from a used legacy package, the all-lowercase and all-uppercase spellings mean the same symbol: `car` and `CAR` are both `CL:CAR`, while `Car` is your own symbol.
* A designator such as `#:run` in `defpackage*` is read with the case mode of the package you are in when you write the form, usually `CL-USER`, so it names `"RUN"` while `(defun run ...)` in the new package defines `run`. Write `(:export "run")`.
* Only `defstruct` is shadowed. A library macro that builds names from your symbols can give mixed results, such as `ready-P`.

**Where the dialect reader is not used**

* Only `read-from-string*`, `compile-file*`, `load*`, `repl` and the optional REPL patch use it. `cl:load`, `cl:compile-file`, ASDF, and evaluation from SLIME or Sly use the standard reader. There is no ASDF component type for dialect files.
* Reader macros set in `cl:*readtable*`, including those from `named-readtables`, have no effect on dialect source.

**`compile-file*`**

* It reads the whole file before compiling it. During reading only top-level `defpackage`, `defpackage*`, `in-package`, `in-package*` and compile-time `eval-when` take effect. So `uiop:define-package` followed by `in-package` fails, and `#.` of a constant defined earlier in the same file needs `eval-when`.
* It compiles a temporary copy of the file. `*compile-file-truename*` names that copy (and is `NIL` inside `#.`), and compiler notes and editor source locations point to it, although it is deleted afterwards.
* Call it with `*print-base*` at its default of 10. With another base, numbers in your code are compiled wrongly.

**Printer and REPL**

* The printer patch changes printing for the whole image, and it relies on an SBCL internal.
* `*print-case*` is ignored for symbols printed by the dialect printer.
* `lisp-case:repl` is minimal: errors are reported without a debugger, and the history variables such as `*` and `+` are not set.

**Threads**

* Redefining a `defstruct*` from several threads at once is not synchronized.

## Status

This is version 0.3.0 plus the fixes listed under "Unreleased" in the [CHANGELOG](CHANGELOG.md). My own projects have since moved to a different approach (a modified SBCL), so `lisp-case` is not actively developed. See [TODO.md](TODO.md) for open items.

* [x] Per-package case modes
* [x] Eclector-based reader with escape preservation
* [x] Static resolution table for `CL`, lambda-list keywords, loop keywords, and compatibility packages
* [x] `defstruct*` macro-synthesis fix
* [x] Dialect-aware printer with SBCL core hook
* [x] `read-from-string*`, `compile-file*`, `load*`, `repl`
* [x] Full `defstruct*` option set
* [x] Printer integration into SBCL's symbol printer via `(install-printer-patch)`
* [x] Round-trip print/read consistency

## Prior art

Before I started, I of course did some research and found [modern-mode in Allegro Lisp](https://franz.com/support/documentation/case.html "Allegro CL Case Modes") and CLisp's case-sensitive-packages. Allegro addresses the same problem, but does so with a massive intrusion into the Lisp runtime. I have not used Allegro, I don't have it, but as I understand what I read, one can have either "modern" or "legacy" binary, and the two are not mixable. By the way, I do warmly suggest reading that page as a good summary of the problems which we have to address and reasons for doing this. Personally, I wish to implement a case-sensitive Lisp dialect (Emacs Lisp) on top of Common Lisp.

The question of case sensitivity in Common Lisp has surfaced repeatedly over the decades, with two notable prior designs occupying different points in the tradeoff space:

* **Allegro CL Modern Mode:** Replaces the runtime image's symbol case convention globally so `COMMON-LISP` symbols live in lowercase (`car`, `defun`). This gives true lowercase symbols everywhere, but requires a separate non-ANSI runtime image, breaks standard FASL compatibility, and causes friction with portable libraries that assume uppercase `SYMBOL-NAME`s.
* **CLISP Case-Sensitive Packages (`CS-COMMON-LISP`):** Introduces per-package `:case-sensitive` / `:case-inverted` modes alongside a parallel `CS-COMMON-LISP` (`CS-CL`) package hierarchy. While per-package isolation is clean, code must import from the implementation-specific `CS-CL` package rather than standard `CL`.
* **CL3 and `:invert` Readtable Case (`install-simple-mode`):** Setting `(setf (readtable-case *readtable*) :invert)` flips all-lowercase tokens to uppercase (so `car` reads as `CL:CAR`) and all-uppercase tokens to lowercase, while preserving mixed-case (`Foo`). It is a one-line standard mechanism -- exposed in this library as `(lisp-case:install-simple-mode)` for users who want only the `:invert` trick -- but it provides no per-package policy, inverts `SYMBOL-NAME`s of lowercase user symbols (`(symbol-name 'foo)` becomes `"FOO"`), and does not address `defstruct` helper synthesis.

`lisp-case` keeps the standard uppercase `COMMON-LISP` runtime and standard FASL files intact, preserves exact `SYMBOL-NAME` case for dialect user symbols (`(symbol-name 'foo)` is `"foo"`), enforces policy per package, and bridges `defstruct` synthesis via `defstruct*`.

## Requirements

* **SBCL** (tested locally on 2.6.11; CI is configured for 2.4.11 / 2.5.11 / 2.6.9). `lisp-case` is currently **SBCL-only**. If `sb-impl::output-symbol` is missing in an incompatible SBCL build, `install-printer-patch` and `uninstall-printer-patch` signal an error naming the running SBCL version rather than failing silently. Other implementations are welcome as ports -- see **Porting notes** below.
* **[Eclector](https://github.com/s-expressionists/Eclector) 0.13.0 or newer** (via Quicklisp) -- required for custom reader token interpretation. If your Quicklisp dist is too old to have it, run `(ql:update-dist "quicklisp")`.

## Porting notes

The architecture is deliberately split into a portable core and an implementation-specific printer hook so that porting to another Common Lisp implementation only requires adapting a small surface area:

* **Already portable (`src/lisp-case.lisp`):**
  * The Eclector-based reader (`dialect-client`, `interpret-token`, `interpret-symbol`, `with-dialect-reader`).
  * Per-package case modes (`defpackage*`, `in-package*`, `package-case-mode`).
  * The static resolution table for `COMMON-LISP`, lambda-list keywords, and `LOOP` keywords.
  * File compilation, loading, and the portable dialect REPL (`read-from-string*`, `eval*`, `compile-file*`, `load*`, `repl`).

* **SBCL-specific (`src/printer.lisp`, backquote forms, `sb-thread` mutex, `defstruct*` slot introspection, and `install-repl-patch`):**
  * **Backquote (`sb-int:quasiquote`, `sb-int:unquote`):** The reader methods in `src/lisp-case.lisp` build SBCL's own forms, so that FASLs don't depend on Eclector.
  * **Printer hook (`sb-impl::output-symbol`):** Intercepts symbol printing so dialect symbols print case-sensitively and standard CL symbols print in lowercase when in a `:dialect` package.
  * **Package-local nicknames (`sb-ext:package-local-nicknames`):** Used by the printer prefix generator to respect local package nicknames.
  * **Table update mutex (`sb-thread:make-mutex`, `sb-thread:with-recursive-lock`):** Used by `with-table-update` in `src/lisp-case.lisp` for copy-on-write updates (easily replaced with Bordeaux Threads on other implementations).
  * **Structure slot introspection (`sb-kernel:find-defstruct-description`, `sb-int:info`):** Used by `defstruct*` to discover inherited slots for `(:include ...)` structures; a fallback to direct slot specifications is already built in.
  * **Top-level REPL hook (`sb-int:*repl-read-form-fun*`):** Used by the optional `(install-repl-patch)` / `(uninstall-repl-patch)` helpers. This internal hook is version-fragile and is not required when using the portable `(lisp-case:repl)`.
  * **Deleted package detection (`(null (package-name pkg))`):** `prune-dead-package-struct-aliases`, `prune-dead-package-modes`, and `print-dialect-symbol-full` rely on SBCL's behavior where `(package-name pkg)` returns `NIL` once a package is deleted with `cl:delete-package`. Ports to other Common Lisp implementations should check their implementation's deleted-package predicate or naming convention.
  * **Copy-on-write hash tables:** `*resolution-table*`, `*package-case-modes*`, and `*struct-aliases*` are plain (unsynchronized) hash tables. Readers do an ordinary `gethash` on whatever table the variable currently holds, with no lock. Writers (`register-resolution`, `register-compatibility-package`, `unregister-compatibility-package`, `(setf package-case-mode)`, `%alias-struct`) copy the table under `*table-lock*`, modify the copy, and swap it in with a single store, so a reader sees either the old or the new table, never a partial one (though concurrent `defstruct*` redefinition aliasing itself is not synchronized). `register-compatibility-package` copies once per package, not once per symbol, and is safe to call at any time. Code that mutates these tables directly with `(setf (gethash ...))` bypasses this and is not thread-safe; use the registration functions.
    * **Non-x86 memory-model note:** This RCU-like pattern relies on atomic pointer stores and loads. On x86 TSO this is inherently ordered; on weakly ordered architectures (ARM, POWER) under implementations like CCL-on-ARM or ECL-on-ARM, readers require acquire semantics and writers require a memory barrier / release store when publishing tables (or alternatively using mutex-synchronized tables on those targets).

* **Target hooks on other implementations (contributions welcome):**
  * **CCL (Clozure CL):** `ccl::write-pname` / `ccl::write-symbol` and `ccl:package-local-nicknames`.
  * **ECL / ABCL / CLISP:** TBD -- contributions welcome.

* **ASDF system layout for ports:**
  * `lisp-case.asd` can select implementation backends via `:if-feature`:
    ```lisp
    :components ((:file "lisp-case")
                 (:file "printer-sbcl" :if-feature :sbcl)
                 (:file "printer-ccl"  :if-feature :ccl))
    ```

## Performance

Due to use of Eclector, the provided lisp-reader is around 4x slower than the built-in SBCL reader, and most of that is Eclector itself. The resolver's own overhead varies by token kind: it is lowest on escaped and user symbols and literals, and highest on inherited CL symbols, which need an uppercase fallback lookup.

[My own fork](https://github.com/amno1/Eclector) of Eclector is somewhat faster than the [original](https://github.com/s-expressionists/Eclector). To use it, clone it into `~/quicklisp/local-projects/`; the test suite passes with both.

Time to read a whole source file in a `:dialect` package, as a multiple of the time SBCL's reader takes for the same file (lower is better):

| File                         | Original: Eclector alone | Original: lisp-case | Fork: Eclector alone | Fork: lisp-case |
|------------------------------|--------------------------|---------------------|----------------------|-----------------|
| `src/lisp-case.lisp`         | 3.8x                     | 4.1x                | 3.1x                 | 3.7x            |
| `src/printer.lisp`           | 4.1x                     | 4.4x                | 3.3x                 | 3.8x            |
| `bench/defstruct-bench.lisp` | 4.3x                     | 4.6x                | 3.4x                 | 4.0x            |

So with the fork, reading takes about 20% less time with Eclector alone and about 10-13% less with `lisp-case`. Measured in December 2026 on one x86-64 laptop with SBCL 2.6.11, median of three runs pinned to one core, with original Eclector 0.13.0 (August 2026 snapshot) and the fork at commit `a2a050b`. Newer Eclector releases were not measured. `make bench` runs this comparison for the Eclector you have loaded, along with per-token and `defstruct*` benchmarks.

## License

LLGPL (Lisp Lesser General Public License). See [LICENSE](LICENSE).
