#!/bin/sh
# Compare our grep with GNU grep.  Usage: test-gnu.sh [PROGRAM]

ours=$(realpath -s "${1:-$(dirname "$0")/../bin/grep}")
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

# NUL-terminated records, some holding newlines, and the last without its end
printf 'a\nb\0c\0\0xay\0tail' > zdata
printf 'one\ntwo\0three\0' > zdata2
awk 'BEGIN { for (i = 0; i < 30000; i++) printf "line %d\nfoo%d bar%c", i, i % 1000, 0 }' > zbig
# several blocks, so that threads split it
awk 'BEGIN { for (i = 0; i < 400000; i++) printf "line %d\nfoo%d bar baz%c", i, i % 9973, 0 }' > zhuge

# makes more DFA states than are kept, so the DFA gives up
awk 'BEGIN { srand(1); for (i = 0; i < 20000; i++) { s = ""
               for (j = 0; j < 80; j++)
                   s = s substr("aaabbbx ", 1 + int(rand() * 8), 1)
               print s } }' > states

# check ARGS...: output, exit status and whether anything went to stderr
check () {
    "$gnu" "$@" < "$dir/text" > "$dir/want" 2> "$dir/want-err"; ws=$?
    "$ours" "$@" < "$dir/text" > "$dir/got" 2> "$dir/got-err"; gs=$?
    we=$(test -s "$dir/want-err" && echo err); ge=$(test -s "$dir/got-err" && echo err)
    if cmp -s "$dir/want" "$dir/got" && [ "$ws $we" = "$gs $ge" ]; then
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
    for pattern in 'a+' 'a{2}' '^a{,2}b' 'ab{,}c' 'a{,0}b' 'a{}' '(abc|xyz)' \
                   'ab?c' '[[:space:]]+[0-9]'; do
        check -E "$pattern" text
        check -E -n -v "$pattern" text
        check -G "$pattern" text
    done
    check -E -c 'a.{20}x' states
    for p in '$' '^' 'x*' '(abc)?' '^x*' 'x*$' 'q|$' '^$' '^a*$' '\b' 'a*b*'; do
        for opts in -n -c -v -o -w -x '-m2 -n' '-A1 -n'; do
            check -E $opts "$p" text uni bin
        done
    done
    check -n -e zzz -e '$' text
    # more than sixteen strings are looked for with a table
    many='-e abc -e abcd -e bcd -e cd -e d -e he -e she -e his -e hers -e ushers
          -e aa -e aaa -e a.c -e [x] -e a|b -e é -e åäö -e q1 -e q2 -e q3'
    for opts in -n -c -vc -i -iw -w -x -o -on -ob -ow -oi '-n -A1' '-b -m3' -l -wv; do
        set -f
        for f in text uni bin; do check -F $opts $many "$f"; done
        set +f
    done

    # patterns that end a line are read back from the end of each line
    for p in '[a-z]$' '([a-z]+)+$' '[^a]$' '(abc|[0-9])$' '\b[a-z]+$' \
             '^[a-z]*$' ' +$' '[[:alpha:]]+$' '.{5}$' '\w+$'; do
        for opts in -n -c -vc -i -w -x '-n -A1' '-b -m3'; do
            check -E $opts "$p" text uni bin
        done
    done
    # the classes beyond ASCII are the ones of the C library
    printf 'a1 _\n٣٣٣٣\n４ ｘ\nété — “q” € ß\n\302\240\342\200\203\nΣσς ǅ ½ ²\n' > classes
    for class in alnum alpha blank cntrl digit graph lower print punct space \
                 upper xdigit; do
        check -E -o "[[:$class:]]+" classes
        check -E -n "[^[:$class:]]" classes
    done
    check -E -c '[[:digit:]]{4}' classes
    check -o '\w\+' classes
    check -o '\s\+' classes
    # runs of ASCII characters are found by scanning
    printf 'caf\303\251 abc123 xy z\nK\342\204\252 kk AB\n' > runs
    printf 'caf\303\251 abc123 x\377y z\n' > runs-bad
    for opts in -o -oi -on -ob -oH -ov '-o -x' '--color=always'; do
        check $opts -E '[a-z]+' runs
        check $opts -E '[0-9A-F]+' runs
    done
    for opts in -o -oi -on -ob; do
        check $opts -E '[a-z]+' runs-bad
    done
    check -o --color=always -E '[a-c]+' runs
    check -oz -E '[a-z]+' runs
    # a line that is not UTF-8 is left out, and the file is said to be binary
    printf 'ok line\nbad \377 here abc\nlater abc\n' > mid
    printf 'a\377b \351 c\n' > bytes
    for opts in '-E abc' '-n -E abc' '-m1 -E [a-z]+' '--color=always -E abc' \
                '-c -E abc' '-l -E abc' '-q -E abc' '-o -w -E [a-z]+' \
                '-v -E zzz' '-E ok|abc' '-w -E abc' '-x -E ok.line' \
                '-b -E abc' '-H -E abc' '-I -E abc' '-a -E abc' \
                '-nb -o -E abc' '-ov -E abc' '-o -E \w+'; do
        check $opts mid
        check $opts bytes
    done
    # a byte that is not UTF-8 is no character, but in a word for \b
    printf '\377b ab\377b \377 a\n\303\251\377x \303\251x\nb\377 b\377a b-\377\n' > edge
    for pattern in . '[^a]+' '\W+' '\w+' 'a.b' '^a.b' '.b' '\w{3,}' '^.*$' \
                   '^[^,]*b' '\bb' '\<b' 'b\b' 'b\>' '\Bb' '\Bx' '\>'; do
        for opts in -o -c -oi '-c -x'; do
            check $opts -E "$pattern" bytes edge
        done
    done
    # and so are runs of UTF-8 characters, whole, and not those that are not
    for pattern in '\w+' '\W+' '\s+' '\S+' '[[:alpha:]]+' '[[:upper:]]+'; do
        for opts in -o -on -ob -oi --color=always; do
            check $opts -E "$pattern" runs classes uni
        done
        for opts in -o -on -ob; do
            check $opts -E "$pattern" runs-bad
        done
    done
    # empty lines first, last, in runs, and across the ends of buffers
    [ -f blanks ] || {
        printf '\na\n\n\nb\n\n' > blanks
        printf 'a\n\nb' > blank-open
        printf '\n' > blank-one
        awk 'BEGIN { for (i = 0; i < 60000; i++)
                         print (i % 7 == 3 || i % 1001 < 5 ? "" : "line " i) }' \
            > blank-many
    }
    for opts in -n -c -v -b -o -l '-m3 -n' '-A1 -n' '-B2 -n' -vc; do
        check $opts '^$' blanks blank-open blank-one blank-many
    done
    [ -p pipes/p ] || { mkdir -p pipes && mkfifo pipes/p && cp text pipes/f; }
    for opts in '-d read' '-d skip' '-d recurse' --directories=bogus \
                '-r -d skip' '-d skip -r' '-D skip' --devices=bogus; do
        check $opts abc sub text
    done
    check -D skip abc pipes/p text
    check -r abc pipes
    check -r -D skip abc pipes
    for opts in -n -b -H '-n -b' '-H -n' '-o -n' '-A1 -n' '-C1 -b -H' \
                '--color=always -n' '-c -H' '-Z -H -n'; do
        check -T $opts abc text uni
        check -T $opts '' text
    done
    check -T -n abc
    check -T -n 'line 39999 ' big
    for opts in -n -c -l -L -o '-A1 -H' --color=always; do
        check -Z $opts abc text uni
    done
    for opts in --no-group-separator --group-separator= --group-separator=%%; do
        check $opts -A1 abc text uni
        check $opts -C1 -n needle big
    done
    mkdir -p ex
    cp text ex/text; cp text ex/uni
    printf 'te*  \n\n' > skip
    check --exclude-from=skip -r abc ex
    check --exclude-from=nosuch abc text
    check --label=in -H abc
    check --label=in -c -H abc -
    for opts in -U --binary --line-buffered '-i --no-ignore-case' \
                --binary-files=text --binary-files=without-match \
                --binary-files=binary --binary-files=bogus; do
        check $opts abc text bin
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

    for opts in -q '-c -q' -l -L -b '-b -n' '-m 1' '-m 2 -n' '-m 0' '-c -m 1' \
                -a -I '-l -v' '-L -v' '-m 1 -v'; do
        check $opts abc text uni nämn
        check $opts abc bin
        check $opts nomatch text
    done
    check -l two missing nämn
    check -s abc missing text
    check -q abc missing text
    for class in upper lower; do
        check -E -i -n "[[:$class:]]{2,}" text uni
        check -E -i -o "[^[:$class:][:space:]]+" text uni
    done
    check -F 'a.c' text
    check -F 'foo.bar' text
    check -F '[x]' text
    check -F -i 'ABC' text uni
    check -F -e 'a*' -e '$' -e '\' text
    check -E -e 'a{3}' -e 'x(y)z' -e 'abc$' text
    check -e '\(a\)\1' -e 'x\(y\)z' text
    printf 'abc\n123\n' > patterns
    check -f patterns text
    check -v -f patterns text
    check -F -f patterns -e xyz text
    check -f /dev/null text
    check -v -c -f /dev/null text
    check -f missing text
    for opts in -A1 -B1 -C1 -A0 -2 '-B3 -A1' '-n -C2' '-b -C1' '-v -C1' \
                '-m 1 -A2' '-m 2 -C1 -n' '-c -C1' '-l -C1'; do
        check $opts abc text
        check $opts 'xyz\|last' text uni nämn
        check $opts needle big
        check $opts 'line 1[0-9]*0 ' big
    done
    check -C x abc text
    mkdir -p tree/a/b tree/c
    printf 'abc\nzz\n' > tree/a/b/deep
    printf 'xyz\nabc\n' > tree/c/other
    printf 'abc\0\n' > tree/c/bin
    : > tree/empty
    ln -sf ../c tree/a/link
    ln -sf ../c/other tree/a/file-link
    ln -sf nowhere tree/a/dangling
    ln -sfn tree treelink
    for opts in -r -R '-r -n' '-r -c' '-r -l' '-r -L' '-r -h' '-R -s' \
                '-r -q' '-r -o -b' '-r -C1' '-r -m 1'; do
        check $opts abc tree
        check $opts abc tree/ text
        check $opts abc treelink
        check $opts nomatch tree
    done
    check -r abc text
    check -r abc missing
    cd tree
    check -r abc
    check -R -l abc
    check -r abc .
    cd ..
    ln -sfn .. tree/c/up
    check -R abc tree/c
    rm tree/c/up

    # --include and --exclude; the globs are not for the shell
    printf 'abc\n' > tree/a/x.c
    printf 'abc\n' > tree/c/y.h
    mkdir -p tree/dir.c
    printf 'abc\n' > tree/dir.c/inside
    set -f
    for opts in '--include=*.c' '--exclude=*.c' '--include=*.c --exclude=x*' \
                '--exclude=x* --include=*.c' '--include=c/*.h' \
                '--exclude=deep --exclude=oth?r' '--exclude=a' \
                '--include=*link' '--exclude=dangling' '--include=[xy].?'; do
        for flags in -r -R '-r -c' '-r -L'; do
            check $flags $opts abc tree
        done
        check $opts abc tree/a/x.c tree/c/y.h tree/a/b/deep
        check -c $opts abc tree/a/x.c missing
        check -r $opts abc tree/dir.c tree/a
    done
    check '--exclude=*' abc
    for glob in 'x.c' 'tree*' '*.c' '*' '' 'x*c' 'de?p' '[d]eep' '\x.c' 'a/x.c'; do
        check -r "--include=$glob" abc tree
        check -r "--exclude=$glob" abc tree
        check "--exclude=$glob" abc tree/a/x.c tree/c/y.h
    done

    # --exclude-dir; without an operand the current directory is searched
    mkdir -p tree/skip tree/c/skip tree/.hidden
    for sub in tree/skip tree/c/skip tree/.hidden; do
        printf 'abc\n' > $sub/f
    done
    for opts in '--exclude-dir=skip' '--exclude-dir=skip/' \
                '--exclude-dir=c/skip' '--exclude-dir=.*' \
                '--exclude-dir=tree' '--exclude-dir=a' \
                '--exclude-dir=s* --exclude-dir=c'; do
        for flags in -r -R '-r -c'; do
            check $flags $opts abc tree
        done
        check -r $opts abc tree/ tree/c/skip
        check $opts abc tree tree/skip
        cd tree
        check -r $opts abc
        check -r $opts abc .
        cd ..
    done
    set +f

    # names that are not ASCII, found by -r
    mkdir -p names/ö
    printf 'abc\n' > names/nämn
    printf 'abc\n' > names/ö/f
    check -r abc names
    check -r '--include=n*' abc names
    check -r '--exclude-dir=ö' abc names

    # long lines, which the DFA looks at before they are matched
    awk 'BEGIN { s = "a"; for (i = 0; i < 10; i++) s = s s
                 print s; print s "b"; print "b" s; print "é" s " x" }' > wide
    for pattern in 'a.*b' 'a+b' '(a+ )+x' 'é.*x$' '^a*$' '\<a+\>' 'b.*a'; do
        for opts in -n '-v -n' -c -o; do
            check -E $opts "$pattern" wide
        done
    done

    # no match begins within a character
    for pattern in '\W' '\W+x' '\W\b' '(\W|x)y'; do
        for opts in -c -o; do
            check -E $opts "$pattern" uni
        done
    done

    # more than the engine and the DFA are timed on before one is chosen
    awk 'BEGIN { for (i = 0; i < 40000; i++)
                     printf "line %d abc abc x%d %s\n", i, i % 7,
                         (i % 997 ? "y" : "zz") }' > tall
    for pattern in '(abc )+x3' '([a-z]+ )+zz' 'a.*b.*zz' '(b|c)+ x[0-9]+ z+$' \
            '[a-z]{3} x[0-9] zz$' '(abc ){2}x[3-5]' '.{12}zz' \
            '.{20}x[0-9]' '[a-c ]+x3 y$' '\\<a.{2,}zz\\>'; do
        for opts in -c -n '-n -m 5'; do
            check -E $opts "$pattern" tall
        done
    done

    # --color
    printf 'x abc y abcabc\r\nzz\nabc\n\nabc' > colored
    for opts in '' '-n -b -H' '-n -C1' '-v -n -C1' '-o -b' '-o -v -C1' \
                '-o -n -C1' '-v' '-w' '-x' '-c -H' '-l' '-L' '-m1 -A2' \
                '-i -n'; do
        for pattern in abc zz 'x*' '' 'a\|abc' 'c$' 'y.*' nomatch; do
            check --color=always $opts "$pattern" colored
        done
    done
    check --color=always -n line big
    check --color=always -r abc tree
    check --color abc colored
    check --colour=never abc colored
    for colors in 'ms=1:mc=2:sl=3:cx=4:fn=5:ln=6:bn=7:se=8' \
                  'ms=1:mc=2:sl=3:cx=4:rv' 'mt=9:ne' 'ms=1:bad=;x:fn=2' \
                  'sl=7' 'ms=:fn=:se=' 'cx=4:zz=1:ln=5' '=3:ms=4' 'ms'; do
        export GREP_COLORS="$colors"
        for opts in '-H -n -C1' '-v -H -n -C1' '-o -b' '-c -H'; do
            check --color=always $opts zz colored
            check --color=always $opts abc colored
        done
    done
    unset GREP_COLORS

    printf 'abc abcabc abc_ x-abc.abc\nfoobar foo bar\naaa aa a\n\n' > words
    for opts in -w -x -o '-o -b' '-o -n' '-w -o' '-x -o' '-w -c' '-x -v' \
                '-w -i' '-o -v' '-w -v -n' '-o -c' '-o -C1' '-w -m 1'; do
        for pattern in abc 'a*' 'fo*' 'a\|abc' 'x*' '' 'aa' '^a' 'c$' '.' \
                       'déf' 'ß' 'straße ß'; do
            check $opts "$pattern" words uni
        done
        check $opts 'abc\|xyz abc' text
        check $opts -e foo -e foobar -e bar words
        check $opts -E 'a|ab|abc|bc' words
        check $opts -F -e 'a.c' -e abc words text
        check $opts line big
    done

    # -z: the lines end in NUL, and may hold newlines
    for opts in -z -zc -zn -zv -zo -zb -zl -zL -zH '-zA1' '-zB1' '-zx' '-zw' \
                -zi '-zm1' '-zcv' '-zZl'; do
        check $opts 'a' zdata
        check $opts '^b' zdata
        check $opts 'a.b' zdata
        check $opts 'c$' zdata zdata2
        check -E $opts 'a|y' zdata
        check -F $opts a zdata
    done
    check -z -e one -e three zdata2
    for opts in --line-buffered '--line-buffered -n' '--line-buffered -c' '--line-buffered -o' '--line-buffered -A1' '--line-buffered -v'; do
        check $opts 'a' text uni bin
    done
    check -zc foo zbig
    check -zn 'foo77 ' zbig
    GREP_THREADS=4
    export GREP_THREADS
    for opts in -zc -zn -zb -zo -zcv -zx; do
        check $opts 'foo77[0-9] bar' zhuge
        check $opts 'line 77.*' zhuge
    done
    unset GREP_THREADS
done

echo "$passed checks passed, $failed failed"
[ "$failed" -eq 0 ]
