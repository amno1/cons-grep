# Measured results, fixed strings (2026-12-11)

Times are wall-clock ms from `perf stat`, 9 to 15 runs each.  Single timings
vary by several ms.  "63 MB" is one 1.4 million line file searched by one
thread; "tree" is `-r` over the SBCL `src` tree.  Output goes to a file: GNU
grep stops at the first match when it writes to /dev/null.

Pattern sets: `ptN` the first N words of the source tree, `pmN` N random ones,
`pnN` N names of 6 bytes or more, `pw128` 128 words, `p2b` words of 2 bytes.

## Current (`-F -f`, Teddy to 128 strings, 4 MiB of rows)

| set     | 63 MB ours | rg  | gnu | tree ours | rg | gnu |
|---------|-----------:|----:|----:|----------:|---:|----:|
| pt32    |         17 |  14 |  40 |        12 | 23 |  82 |
| pm64    |         57 |  46 | 195 |        15 | 28 | 150 |
| pn100   |         44 |  27 |  45 |        14 | 25 |  84 |
| pw128   |         54 |  27 |  47 |        15 | 26 |  89 |
| pn1000  |        116 | 110 | 101 |        35 | 50 | 102 |
| pn10000 |        139 | 169 | 152 |        35 | 28 |  88 |
| pn44145 |        209 | 266 | 305 |        78 | 62 | 164 |

With `-o` on the tree (before the Teddy limit was raised): pn100 32 (rg 29, gnu
85), pn1000 35 (50, 112), pn10000 38 (32, 109), pn44145 106 (83, 372).

## Tried: Teddy limit

| set   | 64 strings | 128 | 256 |
|-------|-----------:|----:|----:|
| pn100 |    116 / 34 | 40 / 15 | 44 / 16 |
| pw128 |    121 / 36 | 55 / 16 | 58 / 16 |
| 200 words | 121 / 33 | 124 / 31 | 137 / 21 |

(63 MB / tree.)  128 was taken.

## Tried: bytes before a skip (3-byte shift table, reversed trie) -- dropped

| set     | table, 63 MB / tree | skipping |
|---------|--------------------:|---------:|
| pn100   |            118 / 34 | 101 / 29 |
| pn1000  |            121 / 35 | 214 / 40 |
| pn10000 |            148 / 40 | 350 / 54 |
| pn44145 |            252 / 89 | 258 / 88 |

## Tried: rows of the table

| set     | 256 KiB: build, 1t, 8t, tree | 1 MiB | 4 MiB |
|---------|------------------------------|-------|-------|
| pn1000  | 6, 128, 39, 34   | 7, 125, 40, 34   | 8, 121, 41, 35   |
| pn10000 | 18, 164, 57, 36  | 16, 157, 55, 38  | 20, 143, 53, 38  |
| pn44145 | 50, 261, 117, 74 | 50, 238, 112, 72 | 49, 215, 105, 71 |

## Before the sets (`-F -f`, tree)

100 strings 150 ms and 1000 strings 2.3 s, when each set went to the regexp
engine.

## Tried: four lanes and skipping to first bytes

`prN`/`psN` are N names with `~q` appended, so that nothing matches; `pz1000`
is 1000 names with `Zz` in front, so that all begin alike.  Before -> after,
63 MB with one thread / tree.

| set      | 63 MB      | tree     | path                                |
|----------|------------|----------|-------------------------------------|
| ps1000   | 124 -> 56  | 74 -> 38 | four lanes                          |
| pr10000  | 141 -> 101 | 89 -> 62 | four lanes                          |
| pr44145  | 414 -> 383 | 143 -> 145 | one lane, too few states have rows |
| pn44145  | 232 -> 216 | 82 -> 78 | one lane                            |
| pz1000   | 116 -> 16  | 77 -> 19 | skip to `Z`                         |
| pn1000   | 154 -> 69  | 36 -> 17 | skip to `-` or `A`                  |

Four lanes at 44145 rare strings, without the rows limit: 328 -> 409, which is
why they need one state in eight to have a row.

## Building and root lookups

Strings encoded without lists, a table for the root's children, no table
beside Teddy, unrolled lists.  Before -> after (ms).

| set     | build    | 63 MB      | tree      |
|---------|----------|------------|-----------|
| pn10000 | 19 -> 14 | 167 -> 140 | 32 -> 28  |
| pn44145 | 53 -> 32 | 216 -> 203 | 75 -> 65  |
| pr10000 | 21 -> 16 | 100 -> 106 | 59 -> 56  |
| pr44145 | 57 -> 42 | 396 -> 364 | 142 -> 125 |

Tried and dropped: lanes whenever the first three depths have rows (pr44145
364 -> 494), and 1 MiB of rows (pr10000 101 -> 161, pn44145 216 -> 227).

## Tried: 3-gram BNDM (one lane, strings of 5 bytes or more; not committed)

HEAD / BNDM / rg, ms.  The review's figures are Salmela et al., "Multi-pattern
string matching with q-grams".

| set     | 63 MB           | tree          | build    |
|---------|-----------------|---------------|----------|
| pn1000  | 62 / 121 / 109  | 18 / 25 / 47  |          |
| pn10000 | 148 / 200 / 163 | 29 / 32 / 27  | 16 -> 13 |
| pn44145 | 204 / 229 / 263 | 66 / 47 / 63  | 40 -> 24 |
| pr10000 | 98 / 175 / 162  | 55 / 53 / 131 |          |

## Tried: faster NUL check (not committed)

`%check-nul` finds the first NUL with the one-vector find kernel.  A version
that tests four vectors at a time by their smallest bytes gave the same
output on three binary files, and no gain in time (ms, `-c zzzqqq`):

| file     | threads | before | four vectors | `-a` (no check) |
|----------|---------|--------|--------------|-----------------|
| src.txt  | all     | 13     | 12           | 12              |
| src.txt  | one     | 15     | 16           | 14              |
| rand.txt | all     | 14     | 14           | 14              |
| rand.txt | one     | 21     | 22           | 20              |

With `-a`, which skips the check, the best case is 1 ms, so the NUL pass costs
at most that much, and a combined NUL and newline pass has nothing to win.
rg is at 7 to 10 ms on the same files, so the gap is not in this pass.

## Counting every line, or the empty ones, a chunk at a time

`-c` and `-vc` with `$` (every line) or `^$` (empty lines) no longer look at
each line: a chunk is counted with the newline counter, or with one that also
counts the newlines that follow a newline.  Counts match GNU grep on files
with runs of blank lines, an unterminated last line, and a 5.6 MB file that
takes the parallel path.  ms, median of 9:

| file     | pattern | `-c` before -> after | `-vc` before -> after | rg `-c` |
|----------|---------|----------------------|-----------------------|---------|
| src.txt  | `$`     | 17 -> 12             | 18 -> 13              | 69      |
| src.txt  | `^$`    | 12 -> 12             | 18 -> 11              | 35      |
| rand.txt | `$`     | 18 -> 13             | 19 -> 14              | 67      |
| rand.txt | `^$`    | 13 -> 14             | 19 -> 13              | 32      |

12 ms is about what reading the file costs: `zzzqqq` takes the same.

## Counting the lines of a set run or an end byte, a chunk at a time

With `-c` or `-vc`, a regexp that is one run of bytes of a set (`[0-9]+`,
`[a-z]+`) or a byte at the end of the line (`x$`, `[a-z]*x$`) is counted
without looking at lines.  A carry runs from each byte of the set to the
newline that ends its line, so the newlines it reaches are the lines that
match.  No DFA or engine is built.  Counts equal the old build's on a
1.4 MB file, in the C and UTF-8 locales, with `-i`, `-v` and `-n`
(180 runs), and on both big files; in the C locale they equal GNU grep's.
ms, median of 9, `-Ec`:

| file     | pattern  | before | after | rg |
|----------|----------|--------|-------|----|
| src.txt  | `[0-9]+` | 27     | 13    | 26 |
| src.txt  | `[a-z]+` | 30     | 13    | 102 |
| src.txt  | `x$`     | 17     | 13    | 15 |
| rand.txt | `[0-9]+` | 26     | 14    | 91 |
| rand.txt | `[a-z]+` | 30     | 14    | 90 |
| rand.txt | `x$`     | 35     | 13    | 49 |

Left to the old path: sets that are negated in UTF-8 (a byte that is not
UTF-8 is in none), `-i` in UTF-8 (K and S have other spellings), `-w`, `-x`,
and `-F`.

## Counting `[cs]{k}` lines, and the digit class in UTF-8

Two changes.  `[[:digit:]]` is now ASCII only in UTF-8 as `[[:xdigit:]]` was,
so `[[:digit:]]+` is a set run there too.  And with `-c`, a regexp that is
one set repeated from 2 to 8 times or more (`[0-9]{4}`, `[a-z]{3,}`) is
counted a chunk at a time: a place ends a run of k bytes of the set if it
and the k-1 before it are in it, and the lines that have one are found by the
carry that counts `[0-9]+`.  Counts equal the old build's in 208 runs (`-c`,
`-vc`, `-ic`, `-cn`; C and UTF-8; 13 patterns, runs from 0 to 9 digits long at
every place in a 60000 line file), and GNU grep's in the C locale.  ms, `-Ec`:

| file     | pattern          | before | after | rg  |
|----------|------------------|--------|-------|-----|
| src.txt  | `[[:digit:]]{4}` | 32     | 14    | 21  |
| src.txt  | `[0-9]{4}`       | 30     | 12    | 21  |
| src.txt  | `[[:digit:]]+`   | 38     | 11    | 23  |
| rand.txt | `[[:digit:]]{4}` | 46     | 14    | 391 |
| rand.txt | `[0-9]{4}`       | 54     | 15    | 392 |
| rnd      | `[[:digit:]]{4}` | 14     | 9     | 4   |

Tried and dropped, from a review: starting a large file with all its blocks
when nothing is to be learnt (no change: 12 and 12, 14 and 13 ms), halving the
DFA window after a match instead of resetting it (`[0-9]{4}` 28 -> 25 on
src.txt, 45 -> 51 on rand.txt), and 8 threads for one file instead of 20
(`zzzqqq` 13 -> 11 ms, but `a.{0,30}x` 41 -> 54 ms).  `[[:digit:]]{4}` takes the
same time in the C locale, so the class was not what held it back there.

`-rn` over 1116 files made two `fstat` calls for each file (2273 in all), as
the file was looked at once to see if it is large and again in `grep-fd`.  With
the job's files given one thread there is one (1159); the time stays 15 ms.

## Suffix check: one-byte literal, read-back start, certain matches

`-Ec`, median ms, before -> after:

| pattern | src.txt | rand.txt |
|---|---|---|
| `.{100}x` | 28 -> 27 | 56 -> 32 |
| `a.{0,30}x` | 47 -> 34 | 48 -> 43 |
| `([a-z]+ )+x` | 19 -> 17 | 41 -> 30 |
| `\b[a-z]+ing\b` | 24 -> 15 | 13 -> 13 |

A one-byte literal is found with a single load; reading back starts at the
shortest match length; a backward DFA match on an exact ASCII line settles the
line without the engine. Tests pass; 560 count runs equal the old build.

## Fat Teddy: four bytes, bucket lists (tried)

Sets regenerated from the tree (the earlier files were gone), so these are
not the sets of the first table.  63 MB, one thread / tree, before -> after:

| set   | four bytes             | + buckets to check |
|-------|------------------------|--------------------|
| pm64  | 55 -> 56 / 14 -> 14    |                    |
| pn100 | 115 -> 76 / 20 -> 16   | 108 -> 84          |
| pw128 | 109 -> 114 / 18 -> 18  | 109 -> 145         |

Four bytes of each string are looked at when all have four or more and the
vectors are 64 bytes wide (16 table registers).  Sets with a shorter string
(pm64, pw128) keep the two or three byte path, so their 55 -> 56 and 109 -> 114
are noise.  Checking only the strings of
the buckets that passed was dropped: a bucket holds more strings than those
that begin with the byte, so short words got slower.

## Fat Teddy against four-lane Aho-Corasick (limit set to 0)

63 MB with one thread / tree, ms, same regenerated sets:

| set   | Fat Teddy | Aho-Corasick |
|-------|-----------|--------------|
| pm64  | 52 / 14   | 73 / 20      |
| pn100 | 76 / 17   | 62 / 20      |
| pw128 | 115 / 19  | 75 / 21      |

The automaton wins on one large file for 100 and more strings, Fat Teddy on
the tree (small files, where building the automaton shows).  The limit of 128
stays.  The shortest word of pw128 is three bytes, so it is not on the two
byte path.

## Fat Teddy: second byte checked once per candidate

`%fat-match-p` reads the second byte of the place once and skips the strings
of the first byte that differ in it, before comparing the rest.  63 MB with
one thread / tree, ms, before -> after (the machine was slower this run):

| set   | 63 MB     | tree      |
|-------|-----------|-----------|
| pt32  | 19 -> 18  | 15 -> 14  |
| pm64  | 71 -> 63  | 15 -> 14  |
| pn100 | 84 -> 66  | 17 -> 18  |
| pw128 | 124 -> 102 | 18 -> 17 |

## Fat Teddy against four-lane Aho-Corasick, again, with two-byte words

After the second byte check.  p2bN is N words of two bytes from the tree.
63 MB with one thread / tree, ms, Fat Teddy | Aho-Corasick:

| set   | 63 MB       | 63 MB -i    | tree      | tree -i   |
|-------|-------------|-------------|-----------|-----------|
| p2b24 | 68 \| 111   | 71 \| 114   | 21 \| 24  | 21 \| 25  |
| p2b32 | 76 \| 113   | 73 \| 122   | 25 \| 27  | 24 \| 28  |
| p2b48 | 82 \| 113   | 78 \| 107   | 24 \| 27  | 26 \| 28  |
| p2b64 | 88 \| 109   | 87 \| 110   | 27 \| 28  | 27 \| 29  |
| pm64  | 49 \| 69    | 70 \| 73    | 15 \| 22  | 15 \| 19  |
| pn100 | 65 \| 61    | 78 \| 67    | 17 \| 21  | 17 \| 21  |
| pw128 | 103 \| 79   | 140 \| 87   | 18 \| 21  | 20 \| 20  |

Fat Teddy wins every two byte set, with or without -i, so a lower limit for
short strings would be wrong.  The automaton wins only from about 100
strings of three bytes or more, on one big file, and loses the tree by 3 ms.

## Tried: faster Aho-Corasick loops, and a rule for 100 strings or more

Without bounds checks in `%run-rows` and `%dense-lanes`, and one test of the
accept and dead bits for the four lanes when every state has a row: no gain.
63 MB with one thread, ms, Aho-Corasick before | after: pm64 71 | 78,
pn100 59 | 68, pw128 78 | 83; tree 21 | 20, 21 | 22, 21 | 21.  The table
reads, not the checks, are what the loop waits for.

A rule that sends sets of 100 strings or more, all of three bytes or longer,
to the automaton would gain only on pw128 (104 -> 78..83 on 63 MB), is even on
pn100 (67 vs 59..68), and loses 3 to 6 ms on the tree for each.  Not added.

## Eight lanes in the automaton, and a rule for 100 strings or more

Eight lanes read a window at once instead of four, which helps the sets of
100 or so strings (the table stays in cache, so more reads at once is what
pays), and does nothing for 1000 or more.  63 MB with one thread / tree, ms,
Aho-Corasick with four lanes | with eight | Fat Teddy:

| set     | 4 lanes   | 8 lanes   | Fat Teddy |
|---------|-----------|-----------|-----------|
| pm64    | 69 / 20   | 57 / 18   | 55 / 14   |
| pn100   | 69 / 20   | 54 / 18   | 72 / 16   |
| pw128   | 73 / 20   | 67 / 19   | 102 / 18  |
| pn1000  | 96 / 25   | 96 / 22   |           |
| pn10000 | 167 / 35  | 172 / 31  |           |

Sets of 100 strings or more that are all three bytes or longer now go to the
automaton.  Before -> after, 63 MB, one thread / tree, ms:

| set   | plain          | -i             |
|-------|----------------|----------------|
| pm64  | 64 -> 62 / 15 -> 14 | 74 -> 65 / 15 -> 14 |
| pn100 | 63 -> 56 / 16 -> 18 | 73 -> 60 / 16 -> 17 |
| pw110 | 85 -> 64 / 16 -> 18 | 114 -> 79 / 19 -> 17 |
| pw128 | 104 -> 66 / 18 -> 17 | 146 -> 84 / 21 -> 16 |

pm64 is below the limit and only shows the noise.  `make test` and 140
comparisons against the build before pass; string-set tests: 600 sets, 0
wrong answers (the part with long texts takes over seven minutes).

## Six lanes instead of eight

The loop of eight lanes kept some states and the stride on the stack (the
disassembly reloads them inside the loop).  Six lanes, 63 MB with one thread
/ tree, ms, eight | six:

| set     | 63 MB     | tree      |
|---------|-----------|-----------|
| pm64    | 47 \| 48  | 14 \| 15  |
| pn100   | 58 \| 49  | 18 \| 18  |
| pw110   | 65 \| 64  | 20 \| 19  |
| pw128   | 70 \| 66  | 19 \| 18  |
| pn1000  | 99 \| 91  | 22 \| 21  |
| pn10000 | 190 \| 179 | 34 \| 34 |

Six is as good as eight or a little better everywhere.  196 comparisons with
the build before give the same output; `make test` passes.

## `unpin-nil` on the lane loop

`(declare (sb-ext:unpin-nil))` on `%dense-lanes` lets it use R12, which holds
NIL otherwise; the compiler took it (no "Unable to unpin NIL" note).  63 MB
with one thread, ms, six lanes | six lanes unpinned | eight lanes unpinned:

| set     | 6      | 6 unpinned | 8 unpinned |
|---------|--------|------------|------------|
| pm64    | 65     | 62 (49)    | 53         |
| pn100   | 52     | 50 (48)    | 48         |
| pw128   | 66     | 64 (61)    | 65         |
| pn1000  | 94     | 89         | 94         |
| pn10000 | 169    | 168 (180)  | 185        |

(Numbers in parentheses are from a second run of the same build, so the noise
is about 5 ms.)  A gain of a few percent at best; eight lanes stay no better
than six.  There was no unpin switch for the thread register in this SBCL.

## `unpin-thread` as well (build `sbcl-512-unpin`)

The fork has `(declare (sb-ext:unpin-thread))` too, on the branch
`sbcl-512-unpin`; it frees R13.  Both declarations are now read only when the
symbols exist, so plain `sbcl` still compiles the file.  With both, all six lane
states are in registers (R10 to R15) and the loop has no stack stores.  63 MB
with one thread, ms, same compiler, NIL only | NIL and thread:

| set     | NIL | NIL + thread |
|---------|-----|--------------|
| pm64    | 51  | 53           |
| pn100   | 55  | 48           |
| pw128   | 67  | 60           |
| pn1000  | 94  | 93           |
| pn10000 | 172 | 166          |

About 6 ms on the sets that use the lanes most, within the noise on the rest.
Eight lanes were not tried again with the thread register free.

## `%side-by-side` in place with `safety 0`, and unpinned (tried, dropped)

The four-piece DFA loop spilled: the four states and one position lived on
the stack and each step had bounds and overflow checks.  Stepping in place with
`(safety 0)`, `(unsigned-byte 48)` positions, `(unsigned-byte 32)` states and
`unpin-nil` / `unpin-thread` (build `sbcl-512-unpin`) moved the positions
into registers, but the states stay tagged and four still go through the
stack (42 lines with `RBP-` before, 45 after).  Times (ms,
`-Ec`, 63 MB, before | after, `GREP_DFA=scan` and the default):

| pattern        | file | scan 1 thread | scan 8 | auto 1 | auto 8 |
|----------------|------|---------------|--------|--------|--------|
| `[a-z]{20}x`   | src  | 64 \| 58      | 25 \| 20 | 31 \| 33 | 13 \| 14 |
| `a.{0,30}x`    | src  | 126 \| 127    | 47 \| 45 | 77 \| 77 | 33 \| 35 |
| `^[ ]*[(]`     | src  | 135 \| 137    | 47 \| 48 | 77 \| 81 | 30 \| 30 |
| `.{100}x`      | rand | 172 \| 170    | 59 \| 60 | 90 \| 89 | 37 \| 43 |
| `([a-z]+ )+x`  | rand | 194 \| 197    | 61 \| 63 | 129 \| 122 | 44 \| 42 |

Everything but a few cells is within the 5 ms noise: the loop waits on the
chain of table loads, not on the spills.  Dropped.

## One-byte bracket sets are literals

`[(]` was a set, so `^[ ]*[(]` found no string that every match has and
`rand.txt`, which has no `(`, was run through the matcher line by line.  The
parser now makes a non-negated set of one byte a plain character.  ms, 101 MB
`rand.txt`, 8 threads, before -> after: `[(]` 28 -> 12, `^[ ]*[(]` 29 -> 14,
`[ ]*[(]x` 29 -> 14; `rnd` 10-13 -> 7.  `src.txt`, where `(` is on 66% of the
lines, `^[ ]*[(]` 25 -> 28 (the check finds a `(` early in every window).
Output equals GNU grep for twelve patterns with one-byte sets and four options
over `src/code`; `make test-grep` 25, 3022, 3022 passed.

Output cost on the tree (`-r`, ms): `$` -rc 14, -rn 38 (593019 lines); `[0-9]+`
16 -> 29 (172487 lines); `x` 16 -> 20 (170043 lines), so writing a line costs
about 40-75 ns; rg -n takes 27, 14 and 12.  `(foo|bar|baz|qux)` on `rnd`
(a text of `a b x` and spaces) takes 24-33 ms on one thread against 7 for
`bar`: the file is all `ba` and `x`, which are the first bytes and the
last byte of the literals, so Teddy keeps finding candidates.

## Writing lines: inline copy and digits (`-rn` over the SBCL `src` tree)

Lines of up to 64 bytes are copied into the buffer inline instead of by a
`memcpy` call, and the line number is filled in from the back instead of by
recursion.  ms, before | after copy | after copy and digits:

| pattern  | lines  | before | copy | copy and digits |
|----------|--------|--------|------|-----------------|
| `$`      | 593019 | 41     | 38   | 34              |
| `[0-9]+` | 172487 | 25     | 24   | 22              |
| `x`      | 170043 | 21     | 21   | 20              |

Noise is 2-3 ms, so only `$` moves.  `-rc` takes 14, so writing a line still
costs about 30 ns.  Not tried: `filename:` pre-encoded once per file, and the
lock per buffer (not looked at).  Output equals the previous build for 20
combinations of `-rn -rnb -rnH -rnc -rnow` and four patterns; `make test-grep`
25, 3022, 3022 passed.

## The output lock and the file name

There is no output lock: each job and each block of a large file has its own
buffer (128 KiB), written whole when it is full, so a lock for each line does
not exist to be removed.  `$` on `src.txt` takes 43-50 ms plain, 47-58 with
`-n` and 71-83 with `-Hn`; most of what `-H` adds is the 43 bytes of name on
each of 1.4 million lines (60 MB more to write), not the copying of them.
The name is now made into bytes once for each file and copied with the inline
copy.  Tree `-rn`, ms, before -> after: `$` 34 -> 32, `[0-9]+` 23 -> 22;
`src.txt -Hn` is unchanged (71-83).  Output equals the build before for 8
option sets (`-rn -rnH -rc -rl -rL -rnZ -rnb`, colored) and three patterns.

## Copies up to 256 bytes inline, one pass for line numbers

`%copy-small` takes lines up to 256 bytes (it was 64), `output-vector` no
longer goes through `output-bytes`, and a line number is counted by
comparisons and written in one loop (`output-number` counted the digits twice
and `output-decimal` once more).  ms, before -> after, three runs each: tree
`-rn` `$` 34-36 -> 33-36, `[0-9]+` 23-25 -> 22-24, `x` 19-21 -> 19-23 (no
change); `src.txt -Hn '$'` 76-83 -> 69-77.  Making `output-bytes` inline so
that no SAP is boxed for each line changed nothing (tree `$` 34 -> 33).
Output equals the build before for 36 combinations of options and patterns and
5 on the large file; `make test-grep` 25, 3022, 3022 passed.

## One pass for a plain line

An uncolored line without `-b`, `-T`, `-Z` or `-o` is written by
`output-plain-line`: one room check, the name, the number and the text copied
in one go.  ms, before -> after, three runs each: tree `-rn` `$` 33-37 ->
32-34, `[0-9]+` 22-28 -> 21-25, `x` 18-21 -> 18-20; `src.txt -Hn '$'` 70-75
-> 64-69.  `$` is still about 5 ms behind `rg -n` (27).  Output equals the
build before for 13 option sets and four patterns over the tree, six on the
large file and stdin; `make test-grep` 25, 3022, 3022 passed.

## Where `-rn '$'` over the tree spends its time now

A profile of the one-pass writer (593019 lines out, 30 kHz, the first 540 ms
skipped so that loading is left out; code addresses named from a map of all
code objects).  Share of all samples, of which the runtime, GC of the profiling
run itself and the kernel are about 34%: `output-plain-line` 19.3, the scan for
the next newline 5.6, `%make-room` (the flush, so the `write` call) 3.5,
`%write-line` 3.4, `%select` 3.1, `%scan-range` 3.0, `%selectsp` 2.3.
Inside `output-plain-line` no instruction has more than 5% of its samples, so
there is no one copy or load to cut.  `output-separator` and `output-bytes`
have no samples on this path any more; `painted` is run only for colored
lines and with `-b`, `-T`, `-Z` and `-o`.

Wall clock for the passes over the tree `-rn '$'`, ms: 41 at the start, 38
with the inline copy, 34 with the digits, 32 with the name as bytes and the
one-pass line.  `rg -n` takes 27, so about 5 ms (8 ns a line) is left, and it
is in the per-line steps of searching, not in writing.

## Skipping `%select` and `%write-line` for plain lines (tried, dropped)

`%scan-range` called `output-plain-line` itself for a selected line when
nothing but the name and the number is written (no `-o`, `-v` context, `-m`,
binary or color), keeping the flag test out of the loop.  ms, before -> after,
three runs each: tree `-rn` `$` 32-38 -> 32-37, `[0-9]+` 21-25 -> 20-26, `x`
18-21 -> 18-21; `src.txt -Hn '$'` 68-77 -> 65-72.  The calls were not what
the lines cost, so a copy of the loop with the flags hoisted (`%scan-plain`)
and a local `fill` is not worth its length.  Not tried: a newline mask for
64 bytes at a time, and a counter that is stepped in place.

## `safety 0` in `%run-dfa` and `%match-ending-p` (tried, dropped)

A disassembly of every function of the three packages found bounds checks in
15, of which `%run-dfa` (1), `%match-ending-p` (2) and `%side-by-side` (4)
run for each byte; the others are in the parser, the emitters and the JIT, or
are checks of the arguments of a call.  `(safety 0)` in the first two, one
thread, ms, before -> after: `.{100}x` 36 -> 36 (src), 93 -> 94 (rand);
`a.{0,30}x` 82 -> 80, 164 -> 164; `([a-z]+ )+x` 30 -> 36, 128 -> 129;
`\b[a-z]+ing\b` 38 -> 36, 18 -> 17; `^[ ]*[(]` 111 -> 111, 17 -> 16.  With
`GREP_DFA=scan` every case is within 4 ms but `^[ ]*[(]` on `rand.txt`
(92 -> 88).  A first run of `%run-dfa` alone had shown 10 ms for
`^[ ]*[(]` in `scan` mode and a second run did not repeat it.  The step of
the DFA waits for the load before it, so a check that is predicted costs
nothing.  The checks are kept.
