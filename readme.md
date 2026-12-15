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

The system `grep/repl` has no command line and does not load what only the
command needs. `grep:grep` is the command as a function, like the functions of
`shellutils`. It takes the pattern and the files, the keywords are the long
options of the command, and the lines are written to `:stream`, which is
`*standard-output*` unless you say. It returns the exit status.
`grep:grep-string` works on a string and returns the lines.

```lisp
(asdf:load-system "grep/repl")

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
(grep:grep "o" "a.txt" :count t)
;; prints: 1
;; => 0

;; Several files, and what is written goes where you want it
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

## Differences from GNU

- `-P` (Perl regexps) and `-z` (NUL-terminated lines) are not supported.
- `.` matches a byte that is not valid UTF-8, also in a UTF-8 locale.
- A malformed interval such as `a{x` is an error, not literal text.
- With a NUL byte in the middle of a file, GNU may print a few more lines
  before saying that the file is binary.
- `--line-buffered` and `-U` are accepted and change nothing: output is written
  as input is read, and there are no carriage returns to keep.

## From Lisp

`grep` takes all the long options of the command as keywords, without the
dashes: `:ignore-case`, `:invert-match`, `:extended-regexp`, `:line-number`,
`:count`, `:recursive`, `:include`, `:max-count`, `:after-context`, and so on.
A flag takes true, and an option that has an argument takes it: a string or
a number, or for `:include`, `:exclude`, `:exclude-dir`, `:regexp` and `:file`
a list of them. The pattern may be `nil` when `:regexp` or `:file` gives it.
A bad option signals `conslib.common:usage-error`, and does not exit.

The system `grep/api` has no command line and no directory walk. Its
`grep.api:grep-string` takes `:extended-regexp`, `:ignore-case`,
`:invert-match`, `:word-regexp`, `:line-regexp` and `:fixed-strings`, as the
options `-E -i -v -w -x -F`.

## Building

This repository expects `conslib`, `cons-rg` and `character-classes` next to
it, in the same parent directory. `make` builds `bin/grep`.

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
