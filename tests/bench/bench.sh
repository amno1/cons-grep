#!/bin/sh
# Compare GNU grep, our grep and ripgrep: median and slowest wall time, ms.
# Build ../bin/grep first.  The files searched are made on the first run.
#
#   sh grep/tests/bench/bench.sh            the whole benchmark
#   sh grep/tests/bench/bench.sh --data     only make the files
#
# BENCH_DIR  where the files go, default ~/.cache/consutils-bench
# BENCH_TREE the tree to search, default ~/repos/sbcl/src
# BENCH_RUNS runs of each command, default 15
# SBCL       the Lisp that makes the random file, default sbcl
export LC_ALL=C.UTF-8
here=$(cd "$(dirname "$0")" && pwd)
G=/usr/bin/grep
C=$here/../../../bin/grep
T=${BENCH_TREE:-$HOME/repos/sbcl/src}
runs=${BENCH_RUNS:-15}
data=${BENCH_DIR:-$HOME/.cache/consutils-bench}
mkdir -p "$data" && cd "$data" || exit 2

# lines of random a, b, x and spaces, which make many DFA states
[ -f rnd ] || awk 'BEGIN { srand(1)
    for (i = 0; i < 200000; i++) {
        s = ""
        for (j = 0; j < 80; j++)
            s = s substr("aaabbbx ", 1 + int(rand() * 8), 1)
        print s } }' > rnd

# SBCL's compiler and core sources, six times over
[ -f src.txt ] || for i in 1 2 3 4 5 6; do
    cat "$T"/code/*.lisp "$T"/compiler/*.lisp
done > src.txt

# 100 MiB of random words, digits and punctuation
[ -f rand.txt ] || {
    cat > gen.lisp <<'LISP'
(with-open-file (s "rand.txt" :direction :output :if-exists :supersede)
  (let ((*random-state* (sb-ext:seed-random-state 1))
        (al "abcdefghijklmnopqrstuvwxyz     0123456789.,"))
    (loop with n = 0 while (< n (* 100 1024 1024))
          for line = (map-into (make-string (+ 20 (random 100)))
                               (lambda () (char al (random (length al)))))
          do (write-line line s) (incf n (1+ (length line))))))
LISP
    "${SBCL:-sbcl}" --script gen.lisp
}

[ "$1" = --data ] && exit 0

run () { # prints "median slowest"
    for i in $(seq "$runs"); do
        a=$(date +%s%N); timeout 60 "$@" >out 2>err; z=$(date +%s%N)
        echo $(( (z - a) / 1000000 ))
    done | sort -n | awk '{a[NR]=$1} END{print a[int((NR+1)/2)], a[NR]}'
}
row () { printf '%-22s | %5s %5s | %5s %5s | %5s %5s | %s\n' "$@"; }

# GNU grep stops at the first match when it writes to /dev/null, so all
# three write to a file.
for f in rnd src.txt rand.txt; do
    echo "== $f ($(du -h $f | cut -f1), -c)  median slowest: gnu | cons | rg"
    for spec in 'defun' 'zzzqqq' '(foo|bar|baz|qux)' '-i DEFUN' '[a-z]{20}x' \
                '^[ ]*[(]' '^$' 'x$' '[0-9]+' '.{100}x' 'a.{0,30}x' \
                '([a-z]+)+$' '([a-z]+ )+x' '\b[a-z]+ing\b' '$' \
                '[[:digit:]]{4}'; do
        case $spec in -i\ *) o=-i; p=${spec#-i } ;; *) o=; p=$spec ;; esac
        gn=$(run $G -c $o -E -e "$p" $f); w=$(cat out)
        co=$(run "$C" -c $o -E -e "$p" $f); g=$(cat out)
        r=$(run rg -c $o -e "$p" $f); n=$(cat out); n=${n:-0}
        s=ok; [ "$g" = "$w" ] || s=CONS-DIFF; [ "$n" = "$w" ] || s="$s rg=$n/$w"
        row "$spec" $gn $co $r "$s"
    done
done

# rg -uuu searches the same files; its notes on binary files are dropped
echo "== tree $T (-rn)"
for p in 'defun' 'zzzqqq' '(foo|bar|baz|qux)' 'x' '[0-9]+' '^$' '[a-z]{20}x' \
         'a.{0,30}x' '([a-z]+)+$' '([a-z]+ )+x' '\b[a-z]+ing\b' '$' \
         '[[:digit:]]{4}'; do
    gn=$(run $G -rn -E -e "$p" "$T"); sort out >want
    co=$(run "$C" -rn -E -e "$p" "$T"); sort out >got
    r=$(run rg -uuu -n --no-heading -e "$p" "$T")
    grep -v ': binary file matches (found' out | sort >rgot
    s=ok; cmp -s got want || s=CONS-DIFF
    cmp -s rgot want || s="$s rg=$(wc -l <rgot)/$(wc -l <want)"
    row "$p" $gn $co $r "$s"
done
