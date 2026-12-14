# grep

Everything not listed here is meant to work as in GNU `grep`; anything else
that differs is a bug. As in all programs here, `--help` ends with this
project's bug address, `--version` names this port, and messages are in English
and quote with `'…'` in every locale.

For general information about the `grep` command see the [Wikipedia
article](https://en.wikipedia.org/wiki/Grep). For usage see [the manual
page](https://man7.org/linux/man-pages/man1/grep.1.html) installed on your
system or the [GNU manual](https://www.gnu.org/software/grep/manual/grep.html).

## Examples

```console
# Lines that contain a string
$ printf 'apple\nbanana\ncherry\n' | grep an
banana

# Lines that do not
$ printf 'apple\nbanana\ncherry\n' | grep -v an
apple
cherry

# Count them, with line numbers, ignoring case
$ printf 'Apple\nbanana\napple pie\n' | grep -c -i apple; printf 'Apple\nbanana\napple pie\n' | grep -n -i apple
2
1:Apple
3:apple pie

# Only the matching part
$ echo 'x=12, y=345' | grep -o '[0-9]*'
12
345

# Extended regexps and whole words
$ printf 'cat\ncatalog\ndog\n' | grep -E -w 'cat|dog'
cat
dog

# Search a directory tree
$ mkdir -p src; echo 'TODO: fix' > src/a.c; echo done > src/b.c; grep -r TODO src
src/a.c:TODO: fix

# Context around a match
$ seq 10 | grep -B1 -A1 5
4
5
6
```

## Use from the REPL

The `grep` system has a function that works on strings and files, so that no
process is started:

```lisp
(asdf:load-system :grep)

;; The lines that contain a pattern
(grep:grep-string "an" (format nil "apple~%banana~%cherry~%"))
;; => ("banana"), (2)

;; Ignore case, invert, fixed strings
(grep:grep-string "AN" (format nil "apple~%banana~%cherry~%") :ignore-case t :invert t)
;; => ("apple" "cherry"), (1 3)

;; Extended regexps and whole words
(grep:grep-string "cat|dog" (format nil "cat~%catalog~%dog~%") :regexp-extended t :word t)
;; => ("cat" "dog"), (1 3)

;; Search files, as the command does
(sh:tee '("a.txt") :input (format nil "TODO: fix~%done~%") :stream nil)
;; => T
(grep:grep "TODO" "a.txt" :line-numbers t)
;; prints: 1:TODO: fix
;; => T

;; Only count
(grep:grep "o" "a.txt" :count t)
;; prints: 1
;; => T
```

## Differences from GNU

- `-P` (Perl regexps) and `-z` (NUL-terminated lines) are not supported.
- `.` matches a byte that is not valid UTF-8, also in a UTF-8 locale.
- A malformed interval such as `a{x` is an error, not literal text.
- With a NUL byte in the middle of a file, GNU may print a few more lines
  before saying that the file is binary.
- `--line-buffered` and `-U` are accepted and change nothing: output is written
  as input is read, and there are no carriage returns to keep.

## From Lisp

The system `grep/api` searches without starting a program.

```lisp
(grep.api:grep-string "two" text)      ; the matching lines, and their numbers
(grep.api:grep "defun" '("a.cl" "b.cl") :line-numbers t)
```

Both take `:regexp-extended`, `:ignore-case`, `:invert`, `:word`,
`:whole-line` and `:fixed`, as the options `-E -i -v -w -x -F`. `grep` also
takes `:line-numbers`, `:count` and `:stream`, writes what the command would,
and returns true if any line was selected. It does not walk directories.

## Building

This repository expects `consutils` (for `consutils/common`), `cons-rg` and
`character-classes` next to it, in the same parent directory. `make` builds
`bin/grep`.

## About

A GNU `grep` clone for SBCL, on the cons-rg regexp library. Large files and
directory trees are searched with several threads. `GREP_THREADS` sets how
many; `GREP_DFA=0` or `scan` turns the lazy DFA off or always scans with it.

`tests/test-gnu.sh` compares output and exit status with GNU grep, and
`tests/bench/bench.sh` times it against GNU grep and ripgrep.

```
make
make test
sh tests/bench/bench.sh
```
