# cons-grep

## About

A GNU `grep` clone for SBCL, built on top of the `cons-re` regexp library. The
project is called `cons-grep` but the binary produced is `lg`. 

For general information about the `grep` command see the [Wikipedia
article](https://en.wikipedia.org/wiki/Grep). For usage see [the manual
page](https://man7.org/linux/man-pages/man1/grep.1.html) installed on your
system or the [GNU manual](https://www.gnu.org/software/grep/manual/grep.html).

## Differences from GNU

- `-P` (Perl regexps) is not supported.
- Malformed intervals such as `a{x` in ERE mode (`-E`) or `a\{x` in BRE mode
  are errors (`Invalid content of \{\}`); GNU grep treats them as literal text
  unless `POSIXLY_CORRECT` is set (unbraced `a{x` in BRE is literal in both).
- In a UTF-8 locale (without `-a`), invalid UTF-8 bytes are treated as binary
  file data—even with `-z`—whereas GNU grep only treats NUL bytes as binary.
  (With `-a`, `.` still refuses to match an invalid UTF-8 byte, matching GNU.)
- With a NUL byte in the middle of a file, GNU may print a few more lines
  before saying that the file is binary.
- `-U` is accepted as a no-op (matching GNU grep on Unix; CR stripping is
  only done on DOS/Windows in GNU).
- Without `--line-buffered`, output is written after each read of the input,
  not once a buffer is full as GNU grep does. With it, each selected line is
  its own write.

(In a UTF-8 locale, `-z` still checks UTF-8 validity and treats invalid UTF-8
as binary, and `.` does not match an invalid UTF-8 byte, matching GNU grep.)

Everything else is meant to work as in GNU `grep` so anything else not
explicitly mentioned that differs is a bug.

## Examples

```console
# Lines that contain a string
$ printf 'apple\nbanana\ncherry\n' | lg an
banana

# Lines that do not
$ printf 'apple\nbanana\ncherry\n' | lg -v an
apple
cherry

# Count them, with line numbers, ignoring case
$ printf 'Apple\nbanana\napple pie\n' | lg -c -i apple; printf 'Apple\nbanana\napple pie\n' | lg -n -i apple
2
1:Apple
3:apple pie

# Only the matching part
$ echo 'x=12, y=345' | lg -o '[0-9]*'
12
345

# Extended regexps and whole words
$ printf 'cat\ncatalog\ndog\n' | lg -E -w 'cat|dog'
cat
dog

# Search a directory tree
$ mkdir -p src; echo 'TODO: fix' > src/a.c; echo done > src/b.c; lg -r TODO src
src/a.c:TODO: fix

# Context around a match
$ seq 10 | lg -B1 -A1 5
4
5
6
```

## Use from the REPL

Load `cons-grep` system if you want to use it as a library from Lisp programs,
or from the repl. The package `grep` exports `grep`, the command as a Lisp
function, `grep-string`, and the conditions `invalid-regexp` and `usage-error`:

```lisp
(asdf:load-system "cons-grep")

;; The lines of a string that contain a pattern, and their numbers
(grep:grep-string "an" (format nil "apple~%banana~%cherry~%"))
;; => ("banana"), (2)

;; Ignore case, invert
(grep:grep-string "AN" (format nil "apple~%banana~%cherry~%")
                  :ignore-case t :invert-match t)
;; => ("apple" "cherry"), (1 3)

;; Extended regexps and whole words
(grep:grep-string "cat|dog" (format nil "cat~%catalog~%dog~%")
                  :extended-regexp t :word-regexp t)
;; => ("cat" "dog"), (1 3)

;; Search files, as the command does
(grep:grep "TODO" "a.txt" :line-number t)
;; prints: 1:TODO: fix
;; => 0

;; Only count
(grep:grep "O" "a.txt" :count t)
;; prints: 1
;; => 0

;; Several files, write to a custom stream
(with-output-to-string (s)
  (grep:grep "todo" '("a.txt" "b.txt") :ignore-case t :stream s))
;; => "a.txt:TODO: fix\nb.txt:todo later\n"

;; The exit status: 0 if a line was selected, 1 if none, 2 on an error
(grep:grep "zzz" "a.txt")
;; => 1
(grep:grep "x" "nope.txt")
;; prints: grep: nope.txt: No such file or directory
;; => 2
```

## From Lisp

As seen, it takes the pattern and the files. The long options of the command are
passed in as keyword options, without the dashes: `:ignore-case`,
`:invert-match`, `:extended-regexp`, `:line-number`, `:count`, `:recursive`,
`:include`, `:max-count`, `:after-context`, and so on.

Pass true to flags (options that don't take arguments) to make them have
effect. Naturally to an option that takes an argument you pass that argument: a
string or a number, or for `:include`, `:exclude`, `:exclude-dir`, `:regexp` and
`:file` pass them in a list. The pattern may be `nil` when `:regexp` or `:file`
allows it.  An invalid option signals `conslib.common:usage-error`, rather than
exiting the Lisp process.

The output is written to `:stream`, (defaulting to `*standard-output*`) and the
function returns what normally would be the exit status.

`grep:grep-string` works on a string and returns the result as a string. It
takes `:extended-regexp`, `:ignore-case`, `:invert-match`, `:word-regexp`,
`:line-regexp` and `:fixed-strings`, as the options `-E -i -v -w -x -F`.

## Control over features

Several environment variables are used to turn off/on some of the features:

`GREP_THREADS` - how many threads are used to search large files and
                 directories

`GREP_DFA=0` - turns the lazy DFA off or always scans with it; for DFA-exploding
               bounded repeats such as `a.{0,30}x`, `cons-re` routes
               automatically to its 64-bit bit-parallel Glushkov NFA.

CONS_RE_NO_SIMD=1` - selects the portable 64-bit SWAR tier,
                     `CONS_RE_SIMD=avx512|avx2|swar|scalar` forces a specific
                     tier
`CONS_RE_NO_JIT=1` - disable the native JIT.

## Requirements

Linux on x86-64 and SBCL. All compiled SIMD and SWAR tiers are selected at run
time : AVX-512 is used with the `sbcl-512` fork, stock SBCL on x86-64 uses AVX2,
and builds without SIMD fall back to portable 64-bit SWAR on little-endian hosts
(or scalar code otherwise).

You will need `conslib`, `cons-re` and
`[character-classes](https://github.com/amno1/character-classes)` to build
`cons-grep`.

## Building

`make` builds `bin/lg`. The file is about 70 MB and is self-contained executable
with the SBCL runtime and needs nothing else installed. It can use
`~/repos/sbcl-512/run-sbcl.sh` when present, and stock `sbcl` otherwise; `make
LISP=/path/to/sbcl` picks another sbcl build.  `make clean` removes built
artefacts.

## Testing

`tests/test-gnu.sh` compares output and exit status with GNU grep (both default
and `GREP_DFA=scan`). `tests/test-api.lisp` tests the Lisp API. Under
`tests/bench/`, `3x3.lisp` benchmarks cold CLI SIMD tiers against GNU grep,
`3x3-rg.lisp` and `3x3-hypergrep.lisp` compare against ripgrep and hypergrep,
and `benchmark.cl` / `benchmark-rg.cl` run in-process REPL benchmarks via
`trivial-benchmark` (saved results live in `tests/bench/*-result.txt`).

```
make
make test
sh tests/bench/bench.sh
```
