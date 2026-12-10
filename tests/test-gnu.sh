#!/bin/sh
# Compare our grep with GNU grep.  Usage: test-gnu.sh [PROGRAM]

ours=$(realpath "${1:-$(dirname "$0")/../../bin/grep}")
gnu=${GNU_GREP:-/usr/bin/grep}
dir=$(mktemp -d) || exit 1
trap 'rm -rf "$dir"' EXIT
cd "$dir" || exit 1
passed=0 failed=0

printf 'abc\nABC\nxyz abc\n\nfoo.bar\naaa 123\n"q" [x]\nlast' > text
printf 'déf\nDÉF\nstraße ß\nλόγος\nplain\n' > uni
printf 'abc\0def\nabc\n' > bin
printf 'one\ntwo\n' > 'nämn'
mkdir sub
# longer than the read buffer, and a line longer than it
awk 'BEGIN { for (i = 1; i <= 40000; i++)
               print "line " i (i % 997 ? " filler text" : " needle here") }' > big
awk 'BEGIN { for (i = 1; i <= 30000; i++) printf "0123456789";
             print "needle"; print "tail" }' > long

# check ARGS...: output, exit status and whether anything went to stderr
check () {
    "$gnu" "$@" < text > want 2> want-err; ws=$?
    "$ours" "$@" < text > got 2> got-err; gs=$?
    we=$(test -s want-err && echo err); ge=$(test -s got-err && echo err)
    if cmp -s want got && [ "$ws $we" = "$gs $ge" ]; then
        passed=$((passed + 1))
    else
        failed=$((failed + 1))
        echo "FAIL ($LC_ALL): $* [status $ws $we, got $gs $ge]"
    fi
}

for LC_ALL in C C.UTF-8; do
    export LC_ALL
    for pattern in abc '' '^a' 'c$' '^$' 'a.c' 'foo\.bar' 'a\{2,\}' \
                   '[[:digit:]]\+' '[^a]b' '\(a\)\1' 'x\|q' nomatch '\<abc\>' \
                   'déf' 'ß' '[[:alpha:]]*ος' '\w\+ \w\+'; do
        for opts in '' -n -v -c -i '-v -n' '-v -c' '-i -n'; do
            check $opts "$pattern" text uni
            check $opts "$pattern" big
        done
    done
    for pattern in 'a+' 'a{2}' '(abc|xyz)' 'ab?c' '[[:space:]]+[0-9]'; do
        check -E "$pattern" text
        check -E -n -v "$pattern" text
        check -G "$pattern" text
    done
    check abc
    check abc -
    check -e abc -e 123 text
    check -e abc -n -e xyz text big
    check "$(printf 'xyz\n123')" text
    check -H abc text
    check -h abc text uni
    check -c abc text uni nämn
    check two nämn text
    check needle big
    check -n needle big
    check -c needle big long
    check needle long
    check -n 'tail\|needle' long
    check -n 'line 39999 ' big
    check abc bin
    check -c abc bin
    check nomatch bin
    check abc missing text
    check abc sub
    check -c abc sub
    check '[' text
    check -E '(' text
    check
done

echo "$passed checks passed, $failed failed"
[ "$failed" -eq 0 ]
