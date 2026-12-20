;;; match.cl
;;; Copyright (C) 2026  Arthur Miller

;;; This program is free software; you can redistribute it and/or modify
;;; it under the terms of the GNU General Public License as published by
;;; the Free Software Foundation, either version 3 of the License, or
;;; (at your option) any later version.
;;;
;;; This program is distributed in the hope that it will be useful,
;;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;;; GNU General Public License for more details.
;;;
;;; You should have received a copy of the GNU General Public License
;;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;;; Which lines are selected, and what is written for one.

;;; Code:

(in-package :grep.api)

(declaim (optimize (speed 3) (safety 1)))

;;; Matching

(defstruct (matcher (:constructor %make-matcher))
  "The regexps and options of a search, and its state in the current file."
  (regexps nil :type list)
  (registers nil :type list)
  (invert nil :type boolean)
  ;; the one regexp is a string, so finding it is the match
  (plain nil :type boolean)
  ;; what is known of the lines that match without searching them with a
  ;; regexp: that every line does, or the empty ones alone
  (shortcut nil :type (member nil :every :empty))
  ;; with -o, a regexp that is a run of characters of a set is found by scanning
  (run nil :type (or null charset-run))
  ;; with -c, a function that counts the lines of a chunk that match the regexp
  (counter nil :type (or null function))
  (line-numbers nil :type boolean)
  (byte-offsets nil :type boolean)
  ;; no lines are written, only counted
  (quiet nil :type boolean)
  (max-count most-positive-fixnum :type fixnum)
  ;; lines written before and after a selected one, if CONTEXT
  (context nil :type boolean)
  (before 0 :type fixnum)
  (after 0 :type fixnum)
  ;; a match has to be a word, or the whole line; matches alone are written
  (word nil :type boolean)
  (whole nil :type boolean)
  ;; the patterns are strings, which changes what -w looks back at
  (fixed nil :type boolean)
  (only nil :type boolean)
  ;; tells which lines may match, or nil.  It scans for them if SCAN, and
  ;; otherwise is shown the long lines before they are matched.
  (dfa nil :type (or null line-dfa))
  (scan nil :type boolean)
  ;; if that is to be found out by timing: bytes and time of the engine, then
  ;; of the DFA, and the bytes left before they are timed again
  (trial nil :type (or null (simple-array fixnum (4))))
  (settled 0 :type fixnum)
  ;; finds the lines by reading back from their ends, or nil
  (ending nil :type (or null line-dfa))
  ;; the strings the one regexp is a choice among, if there are many
  (set nil :type (or null string-set))
  ;; reads back from the string every match ends with, or nil
  (suffix nil :type (or null suffix-check))
  ;; nil unless --color
  (colors nil :type (or null colors))
  ;; the line between groups of context, or nil for none
  (group-separator "--" :type (or null string))
  ;; a tab begins each line's text, and numbers are WIDTH bytes wide
  (initial-tab nil :type boolean)
  (width 0 :type (integer 0 32))
  ;; a file name is followed by a NUL byte
  (null-names nil :type boolean)
  ;; the lines end in NUL.  The text is searched with NUL and newline
  ;; swapped, so that a line is what ends in a newline, as everywhere else
  (null-data nil :type boolean)
  ;; the regexps that tell where the longest match is, for those four
  (exact nil :type list)
  (exact-registers nil :type list)
  (utf8 t :type boolean)
  ;; what a NUL byte means
  (text :binary :type (member :binary :text :without-match))
  ;; written before each line, or nil
  (name nil :type (or null string))
  ;; the same, a byte for each character, for a line that is not colored
  (name-bytes nil :type (or null ub8-vector))
  (line 1 :type fixnum)
  (selected 0 :type fixnum)
  (binary nil :type boolean)
  ;; a line, or match, that is not UTF-8 was left out of what was written
  (unwritten nil :type boolean)
  ;; offsets in the file: of the buffer, and past the last line written
  (base 0 :type fixnum)
  (printed -1 :type fixnum)
  ;; lines of trailing context still to write
  (pending 0 :type fixnum)
  ;; no more lines are to be selected
  (done nil :type boolean)
  ;; some file has had a group of context written
  (grouped nil :type boolean)
  ;; what files are read into, kept from one to the next
  (buffer nil :type (or null ub8-vector)))

(defconstant +long-line+ 512
  "A line longer than this is shown to the DFA before it is matched, as
backtracking can take the square of its length.")

(defun %dfa-use (regexps use)
  "Return a DFA for REGEXPS, or nil, whether it is to scan, and whether that is
to be found out by trying.  USE is nil for no DFA, :SCAN to scan with it
whenever one can, else :AUTO."
  (when (and use regexps (null (rest regexps))
             (not (plain-string-p (first regexps)))
             ;; the engine tries every line of one that has no string to
             ;; look for, which a DFA may do faster
             (or (eq use :scan)
                 (regexp-repeats-p (first regexps))
                 (not (required-string-p (first regexps)))))
    (values (make-line-dfa (first regexps))
            (eq use :scan)
            (eq use :auto))))

(defun %suffix-use (regexp)
  "Return a check that reads back from the end of a match of REGEXP, if it
repeats something and so may be costly to try at every position."
  (and (regexp-repeats-p regexp)
       (make-suffix-check regexp)))

(defun %make-trial ()
  "A trial that has not begun.  A side of -1 bytes is yet to warm up."
  (make-array 4 :element-type 'fixnum :initial-contents '(-1 0 -1 0)))

(defun %shortcut (regexps word whole)
  "How the lines that REGEXPS select may be found without searching, or nil.
WORD and WHOLE are as for MAKE-MATCHER."
  (cond ((or word whole) nil)
        ((some #'regexp-every-line-p regexps) :every)
        ((and regexps
              (null (rest regexps))
              (regexp-empty-line-p (first regexps)))
         :empty)))

(defun %compile (patterns dialect case-fold utf8 longest)
  (mapcar (lambda (pattern)
            (compile-regexp pattern :dialect dialect :case-fold case-fold
                                    :utf8 utf8 :longest longest))
          patterns))

(defun escape-pattern (string)
  "A basic regexp that matches STRING and nothing else."
  ;; STRING is of any kind.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (with-output-to-string (s)
    (loop for c across string
          do (when (find c ".[*^$\\")
               (write-char #\\ s))
             (write-char c s))))

(defun %fixed-patterns (strings)
  "The basic regexps that match STRINGS, as one where that can be done."
  ;; The strings are of any kind.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (let ((patterns (mapcar #'escape-pattern strings)))
    (if (and (rest patterns)
             (notany (lambda (pattern) (zerop (length pattern))) patterns))
        (list (format nil "~{~a~^\\|~}" patterns))
        patterns)))

(declaim (inline %counting-only-p))
(defun %counting-only-p (matcher)
  "True if lines are only counted, however many of them are selected."
  (and (matcher-quiet matcher)
       (not (matcher-context matcher))
       (= (matcher-max-count matcher) most-positive-fixnum)))

(defun %fixed-strings (strings word whole spans)
  "The ones of STRINGS that need looking for.  WORD and WHOLE are as for
MAKE-MATCHER, and SPANS is true if the matches are written."
  (if (or word whole (notany (lambda (s) (zerop (length (the string s)))) strings))
      strings
      ;; every line has the empty one, and a match of it is never written
      (let ((others (and spans (remove "" strings :test #'string=))))
        (or others (list "")))))

(defun %first-matcher (patterns dialect fixed case-fold utf8 invert
                       line-numbers byte-offsets quiet max-count
                       before after text word whole only colors)
  "The matcher of MAKE-MATCHER before its shortcuts and engines are chosen,
and its regexps.  The arguments are those of MAKE-MATCHER."
  ;; many strings need no regexp
  (let* ((patterns (if fixed
                       (%fixed-strings patterns word whole
                                       (or only (and colors (not quiet))))
                       patterns))
         (set (and fixed (make-string-set patterns :case-fold case-fold
                                                   :utf8 utf8))))
    (multiple-value-bind (matcher regexps)
        (%matcher-without-dfa (cond (set nil)
                                    (fixed (%fixed-patterns patterns))
                                    (t patterns))
                              dialect case-fold utf8 invert
                              line-numbers byte-offsets quiet max-count
                              before after text word whole only colors)
      (setf (matcher-set matcher) set)
      (values matcher regexps))))

(defun %choose-shortcut (matcher regexps patterns fixed word whole)
  "Set the shortcut of MATCHER, which has REGEXPS made from PATTERNS, as they
were given to MAKE-MATCHER."
  ;; the empty string may have been left out of the ones looked for
  (setf (matcher-shortcut matcher)
        (if (and fixed (not (or word whole))
                 (member "" patterns :test #'string=))
            :every
            (%shortcut regexps word whole))))

(defun %choose-counter (matcher regexps fixed word whole)
  "Give MATCHER a line counter, if it only counts and has one regexp."
  (when (and regexps (null (rest regexps)) (not (matcher-shortcut matcher))
             (not word) (not whole) (not fixed)
             (%counting-only-p matcher))
    (setf (matcher-counter matcher)
          (make-line-counter (first regexps) +newline+))))

(defun %choose-run (matcher fixed word whole only invert)
  "Give MATCHER a run of characters to scan for, if -o and one regexp is
exactly such a run."
  (when (and only (matcher-exact matcher) (null (rest (matcher-exact matcher)))
             (not (or word whole fixed invert)))
    (setf (matcher-run matcher)
          (%scanned-run (first (matcher-exact matcher))))))

(defun %choose-regexp-set (matcher regexps)
  "Give MATCHER the strings that its one regexp is a choice among."
  (when (and regexps (null (rest regexps)) (not (matcher-shortcut matcher))
             (not (matcher-counter matcher)))
    (setf (matcher-set matcher) (make-regexp-string-set (first regexps)))))

(defun %choose-dfa (matcher regexps dfa)
  "Give MATCHER a DFA for REGEXPS, as DFA tells, if nothing else is used to
find the lines."
  (multiple-value-bind (machine scan try)
      (%dfa-use (and (not (matcher-shortcut matcher))
                     (not (matcher-counter matcher))
                     (not (matcher-set matcher))
                     regexps)
                dfa)
    (when machine
      (setf (matcher-dfa matcher) machine
            (matcher-scan matcher) (and scan t)
            (matcher-trial matcher) (and try (%make-trial))
            (matcher-suffix matcher) (%suffix-use (first regexps))
            (matcher-ending matcher) (%ending-use (first regexps)))
      ;; reading back is not on trial against the engine
      (when (matcher-ending matcher)
        (setf (matcher-scan matcher) t
              (matcher-trial matcher) nil)))))

(defun make-matcher (patterns &key (dialect :bre) fixed case-fold (utf8 t) invert
                                   line-numbers byte-offsets quiet max-count
                                   before after (text :binary)
                                   word whole only colors dfa)
  "Return a matcher that selects lines matching any of PATTERNS, which are
regexps of DIALECT, or strings to be taken as they are if FIXED."
  (multiple-value-bind (matcher regexps)
      (%first-matcher patterns dialect fixed case-fold utf8 invert
                      line-numbers byte-offsets quiet max-count
                      before after text word whole only colors)
    (%choose-shortcut matcher regexps patterns fixed word whole)
    (%choose-counter matcher regexps fixed word whole)
    (%choose-run matcher fixed word whole only invert)
    (%choose-regexp-set matcher regexps)
    (%choose-dfa matcher regexps dfa)
    (setf (matcher-fixed matcher) (and fixed t))
    matcher))

(defun %ending-use (regexp)
  "A DFA that reads back from the ends of lines for REGEXP, or nil."
  ;; a string every match has is faster to look for
  (and (not (required-string-p regexp))
       (make-ending-dfa regexp)))

(defun %matcher-without-dfa 
(patterns dialect case-fold utf8 invert
                             line-numbers byte-offsets quiet max-count
                             before after text word whole only colors)
  "The matcher of MAKE-MATCHER, and its regexps."
  (let* ((regexps (%compile patterns dialect case-fold utf8 nil))
         (exact (and (or word whole only (and colors (not quiet)))
                     (%compile patterns dialect case-fold utf8 t))))
    (values
     (%make-matcher :regexps regexps
                   :registers (mapcar #'make-regexp-registers regexps)
                   :word (and word (not whole))
                   :whole (and whole t)
                   :only (and only t)
                   :colors colors
                   :exact exact
                   :exact-registers (mapcar #'make-regexp-registers exact)
                   :utf8 (and utf8 t)
                   :invert (and invert t)
                   :plain (and regexps (null (rest regexps))
                               (not word) (not whole)
                               (plain-string-p (first regexps)))
                   :quiet (and quiet t)
                   :line-numbers (and line-numbers t)
                   :byte-offsets (and byte-offsets t)
                   :max-count (or max-count most-positive-fixnum)
                   :context (and (or before after) t)
                   :before (or before 0)
                   :after (or after 0)
                   :text text)
     regexps)))

;;; Where a match is

(defun %character-before (matcher sap beg at)
  "The character that ends at AT, which is more than BEG, or -1 if what ends
there is not a UTF-8 character."
  (declare (type fixnum beg at))
  (let ((byte (sb-sys:sap-ref-8 sap (1- at))))
    (if (or (< byte 128) (not (matcher-utf8 matcher)))
        byte
        (let ((from (1- at)))
          (declare (type fixnum from))
          (loop while (and (> from (max beg (- at 4)))
                           (utf8-cont-p (sb-sys:sap-ref-8 sap from)))
                do (decf from))
          (multiple-value-bind (code next) (utf8-decode-sap sap from at)
            (if (and (= next at) (> next (1+ from)))
                code
                -1))))))

(declaim (inline %word-before-p))
(defun %word-before-p (matcher sap beg at)
  (declare (type fixnum beg at))
  (and (> at beg)
       (word-code-p (%character-before matcher sap beg at)
                    (matcher-utf8 matcher))))

(defun %character-at (matcher sap at end)
  "Return the character at AT, or -1 if there is not a UTF-8 character, and
where the next one begins."
  (declare (type fixnum at end))
  (let ((byte (sb-sys:sap-ref-8 sap at)))
    (if (or (< byte 128) (not (matcher-utf8 matcher)))
        (values byte (1+ at))
        (multiple-value-bind (code next) (utf8-decode-sap sap at end)
          (declare (type fixnum next))
          (values (if (= next (1+ at)) -1 code) next)))))

(declaim (inline %word-after-p))
(defun %word-after-p (matcher sap at end)
  (declare (type fixnum at end))
  (and (< at end)
       (word-code-p (%character-at matcher sap at end) (matcher-utf8 matcher))))

(defun %shorter (matcher sap from to)
  "The end of the character before the one that ends at TO."
  (declare (type fixnum from to))
  (decf to)
  (when (matcher-utf8 matcher)
    (loop while (and (> to from)
                     (= (logand (sb-sys:sap-ref-8 sap to) #xC0) #x80))
          do (decf to)))
  to)

(declaim (inline %match-by))
(defun %match-by (matcher regexp registers sap beg from end limit)
  "Where the longest match at FROM that ends by LIMIT ends, or -1."
  (declare (type fixnum beg from end limit))
  (if (matcher-set matcher)
      (string-set-match (matcher-set matcher) sap from limit)
      (%match-sap regexp sap from beg end limit registers)))

(declaim (ftype (function * (values (or null fixnum) (or null fixnum)
                                    &optional))
                %search-by %next-of %next-match))
(defun %search-by (matcher regexp registers sap beg from end)
  "Where the first match at or after FROM begins and ends, or nil."
  (declare (type fixnum beg from end))
  (if (matcher-set matcher)
      (if (matcher-whole matcher)
          ;; a whole line can only be matched from its beginning
          (let ((to (string-set-match (matcher-set matcher) sap from end)))
            (declare (type fixnum to))
            (and (>= to 0) (values from to)))
          (string-set-next (matcher-set matcher) sap from end))
      (let ((at (search-sap regexp sap from end beg end end registers)))
        (and at (values at (aref (the fixnum-vector registers) 1))))))

(defun %word-end (matcher regexp registers sap beg from to end)
  "Return where the longest match of REGEXP at FROM that ends a word ends, TO
being where the longest ends, or NIL."
  (declare (type fixnum beg from to end))
  (loop while (%word-after-p matcher sap to end)
        do (when (= to from)
             (return-from %word-end nil))
           (setf to (%match-by matcher regexp registers sap beg from end
                               (%shorter matcher sap from to)))
           (when (< to 0)
             (return-from %word-end nil)))
  to)

(defun %next-of (matcher regexp registers sap beg from end)
  "Return where the first match of REGEXP at or after FROM begins and ends,
in the line SAP[BEG..END), or NIL."
  (declare (type fixnum beg from end))
  (loop
    ;; GNU looks for the word before a string no further back than where
    ;; the search began, and before a regexp's match to the line's start
    with resume of-type fixnum = (if (matcher-fixed matcher) from beg)
    do
    (multiple-value-bind (at to)
        (%search-by matcher regexp registers sap beg from end)
      (declare (type (or null fixnum) at to))
      (unless at
        (return nil))
      (setf to (the fixnum to))
      (cond ((matcher-whole matcher)
             (return (and (= at beg) (= to end) (values at to))))
            ((not (matcher-word matcher))
             (return (values at to))))
      (let ((word-end (and (not (%word-before-p matcher sap resume at))
                           (%word-end matcher regexp registers
                                      sap beg at to end))))
        (when word-end
          (return (values at word-end))))
      (when (>= at end)
        (return nil))
      (setf from (nth-value 1 (%character-at matcher sap at end))))))

(defun %next-match (matcher sap beg from end)
  "As %NEXT-OF for all the regexps: the first match, and the longest there."
  (if (matcher-set matcher)
      (%next-of matcher nil nil sap beg from end)
      (loop with start of-type (or null fixnum) = nil
            with stop of-type (or null fixnum) = nil
            for regexp in (matcher-exact matcher)
            for registers in (matcher-exact-registers matcher)
            do (multiple-value-bind (at to)
                   (%next-of matcher regexp registers sap beg from end)
                 (when (and at (or (not start) (< at start)
                                   (and (= at start)
                                        (> (the fixnum to)
                                           (the fixnum stop)))))
                   (setf start at
                         stop to)))
            finally (return (values start stop)))))

(defun %dfa-verdict (matcher sap start end)
  "Show the DFA, if it does not scan, the long line SAP[START..END).  Return
:NO if it cannot match, :YES if it does, or nil if that is not known."
  (declare (type fixnum start end))
  (let ((dfa (matcher-dfa matcher)))
    (when (and dfa
               (not (matcher-scan matcher))
               (> (- end start) +long-line+))
      (let ((found (dfa-search dfa sap start end)))
        (cond ((not found)
               ;; it gave up, and would again
               (setf (matcher-dfa matcher) nil))
              ((= (the fixnum found) end) :no)
              ((dfa-certain-p dfa sap start end) :yes))))))

(declaim (inline %found-by-engine-p))
(defun %found-by-engine-p (matcher sap start end)
  (loop for regexp in (matcher-regexps matcher)
        for registers in (matcher-registers matcher)
          thereis (search-sap regexp sap start end start end end registers)))

(defun %line-matches-p (matcher sap start end found)
  "True if the line SAP[START..END) matches.  FOUND is true if the DFA has
already made certain that some regexp matches in it."
  (and (or found
           (matcher-set matcher)
           (let* ((suffix (matcher-suffix matcher))
                  (verdict (and suffix (suffix-may-match-p suffix sap start end))))
             (cond ((eq verdict :yes) t)
                   ((and suffix (not verdict)) nil)
                   (t (case (%dfa-verdict matcher sap start end)
                        (:yes t)
                        (:no nil)
                        (t (%found-by-engine-p matcher sap start end)))))))
       (or (not (or (matcher-word matcher) (matcher-whole matcher)))
           (and (%next-match matcher sap start start end) t))))

;;; What is written

(declaim (inline %mutedp))
(defun %mutedp (matcher)
  "True if no line of the file is to be written."
  (or (matcher-quiet matcher)
      (and (matcher-binary matcher) (eq (matcher-text matcher) :binary))))

(defun %write-head (matcher out offset number separator textp)
  "Write the fields before the line, or match, at OFFSET in the buffer.  TEXTP
is true if there is text to write after them."
  (declare (type fixnum offset number)
           (type (unsigned-byte 8) separator))
  (let ((colors (matcher-colors matcher))
        (name (matcher-name matcher)))
    (when name
      (if colors
          (output-name out colors name)
          (output-vector out (the ub8-vector (matcher-name-bytes matcher))))
      (if (matcher-null-names matcher)
          (output-byte out 0)
          (output-separator out colors separator)))
    (when (matcher-line-numbers matcher)
      (painted (out colors colors-ln)
        (output-number out number (matcher-width matcher)))
      (output-separator out colors separator))
    (when (matcher-byte-offsets matcher)
      (painted (out colors colors-bn)
        (output-number out (the fixnum (+ (matcher-base matcher) offset))
                       (matcher-width matcher)))
      (output-separator out colors separator))
    (when (and textp
               (matcher-initial-tab matcher)
               (or name
                   (matcher-line-numbers matcher)
                   (matcher-byte-offsets matcher)))
      (output-byte out 9))))

(declaim (inline %matchingp))
(defun %matchingp (matcher selected)
  "True if a line that is SELECTED, or not, has a match in it."
  (if (matcher-invert matcher) (not selected) selected))

(defun %scanned-run (regexp)
  "The scan for REGEXP if it matches a run of characters of a set, and nothing
else, or NIL."
  (let ((run (build-charset-run regexp +newline+)))
    (and run
         (or (cr-utf8-syntax run)
             (member (cr-kind run) '(:range :range2 :pos-lut)))
         run)))

(declaim (inline %run-start %run-end))
(defun %run-start (run sap from end)
  "Where the first character from FROM that is in the set of RUN is, or -1."
  (declare (type fixnum from end))
  (if (cr-utf8-syntax run)
      (simd-find-utf8-run-start-sap sap from end run)
      (simd-find-charset-run-start-sap sap from end run)))

(defun %run-end (run sap from end)
  "Where the run of RUN that goes on from FROM ends."
  (declare (type fixnum from end))
  (if (cr-utf8-syntax run)
      (simd-find-utf8-run-end-sap sap from end run)
      (simd-find-charset-run-end-sap sap from end run)))

(defun %write-run-matches (matcher out sap start end number separator)
  "As %WRITE-MATCHES, for a matcher that finds its matches by scanning."
  (declare (type fixnum start end number)
           (type (unsigned-byte 8) separator))
  (let* ((run (matcher-run matcher))
         (colors (matcher-colors matcher))
         (params (cond ((not colors) "")
                       ((= separator (char-code #\:)) (colors-ms colors))
                       (t (colors-mc colors)))))
    (declare (type charset-run run))
    (loop for at of-type fixnum = (%run-start run sap start end)
            then (%run-start run sap to end)
          for to of-type fixnum = (if (minusp at)
                                      (return)
                                      (%run-end run sap at end))
          do (%write-head matcher out at number separator t)
             (%sgr-start out colors params)
             (output-bytes out sap at to)
             (%sgr-stop out colors params)
             (output-byte out (output-eol out)))))

(declaim (inline %encoding-error-p))
(defun %encoding-error-p (matcher sap start end)
  "True if SAP[START..END), about to be written, is not UTF-8, in which case
it is left out, as in GNU grep, which says in the end that the file is binary."
  (declare (type fixnum start end))
  (when (and (not (eq (matcher-text matcher) :text))
             (matcher-utf8 matcher)
             (not (utf8-valid-sap-p sap start end)))
    (when (eq (matcher-text matcher) :binary)
      (setf (matcher-unwritten matcher) t))
    t))

(defun %write-matches (matcher out sap start end number separator)
  "Write each match in the line SAP[START..END) on a line of its own."
  (declare (type fixnum start end number)
           (type (unsigned-byte 8) separator))
  (when (and (matcher-run matcher) (not (matcher-null-data matcher)))
    (return-from %write-matches
      (%write-run-matches matcher out sap start end number separator)))
  (let* ((from start)
         (colors (matcher-colors matcher))
         (params (cond ((not colors) "")
                       ((= separator (char-code #\:)) (colors-ms colors))
                       (t (colors-mc colors)))))
    (declare (type fixnum from))
    (loop while (< from end)
          do (multiple-value-bind (at to)
                 (%next-match matcher sap start from end)
               (unless at
                 (return))
               (setf to (the fixnum to))
               (cond ((and (> to at) (%encoding-error-p matcher sap at to))
                      (setf from to))
                     ((> to at)
                      (%write-head matcher out at number separator t)
                      (%sgr-start out colors params)
                      (output-bytes out sap at to)
                      (%sgr-stop out colors params)
                      (output-byte out (output-eol out))
                      (setf from to))
                     ((< at end)
                      (setf from (nth-value 1 (%character-at matcher sap
                                                             at end))))
                     (t (return)))))))

(defun %paint-matches (matcher out sap start end line match)
  "Write the line SAP[START..END) up to the end of its last match, in the
colors LINE and MATCH.  Return where that is."
  (declare (type fixnum start end)
           (type simple-string line match))
  (let ((colors (matcher-colors matcher))
        (done start)
        (from start))
    (declare (type fixnum done from))
    (loop while (< from end)
          do (multiple-value-bind (at to)
                 (%next-match matcher sap start from end)
               (unless (and at (< at end))
                 (return))
               (setf to (the fixnum to))
               (cond ((> to at)
                      (%sgr-start out colors line)
                      (output-bytes out sap done at)
                      (%sgr-start out colors match)
                      (output-bytes out sap at to)
                      (%sgr-stop out colors match)
                      (setf done to
                            from to))
                     (t (setf from (nth-value 1 (%character-at matcher sap
                                                               at end)))))))
    done))

(defun %write-colored (matcher out sap start end selected)
  "Write the text of the line SAP[START..END) in color."
  (declare (type fixnum start end))
  (let* ((colors (matcher-colors matcher))
         (swapped (and (matcher-invert matcher) (colors-rv colors)))
         (line (if (if swapped (not selected) selected)
                   (colors-sl colors)
                   (colors-cx colors)))
         (match (if selected (colors-ms colors) (colors-mc colors)))
         ;; a carriage return before the newline is not colored
         (limit (if (and (> end start)
                         (= (sb-sys:sap-ref-8 sap (1- end)) 13))
                    (1- end)
                    end))
         (done (if (and (plusp (length match))
                        (%matchingp matcher selected))
                   (%paint-matches matcher out sap start end line match)
                   start)))
    (declare (type colors colors)
             (type fixnum limit done))
    (when (and (plusp (length line)) (< done limit))
      (%sgr-start out colors line)
      (output-bytes out sap done limit)
      (%sgr-stop out colors line)
      (setf done limit))
    (output-bytes out sap done end)))

(declaim (inline %plain-line-p))
(defun %plain-line-p (matcher)
  "True if the fields before a line are only its name and number, and the
line is written as it is."
  (and (not (matcher-colors matcher))
       (not (matcher-byte-offsets matcher))
       (not (matcher-initial-tab matcher))
       (not (matcher-null-names matcher))
       (zerop (matcher-width matcher))))

(defun %write-line (matcher out sap start end number separator)
  "Write the line SAP[START..END), numbered NUMBER, or its matches with -o.
SEPARATOR is a colon for a selected line.  Return false if the line was left
out, being binary."
  (declare (type fixnum start end number)
           (type (unsigned-byte 8) separator))
  (when (and (not (matcher-only matcher))
             (%encoding-error-p matcher sap start end))
    ;; GNU spends the context that is to follow on this line, and does not
    ;; see a gap before the next selected line of the same run
    (setf (matcher-pending matcher) 0)
    (when (= separator (char-code #\:))
      (setf (matcher-printed matcher)
            (the fixnum (+ (matcher-base matcher) end 1))))
    (return-from %write-line nil))
  (let ((selected (= separator (char-code #\:))))
    (cond ((and (not (matcher-only matcher)) (%plain-line-p matcher))
           (output-plain-line out (matcher-name-bytes matcher) separator
                              (and (matcher-line-numbers matcher) number)
                              sap start end))
          ((not (matcher-only matcher))
           (%write-head matcher out start number separator (< start end))
           (if (matcher-colors matcher)
               (%write-colored matcher out sap start end selected)
               (output-bytes out sap start end))
           (output-byte out (output-eol out)))
          ((%matchingp matcher selected)
           (%write-matches matcher out sap start end number separator))))
  (when (output-line-buffered out)
    (output-flush out))
  (setf (matcher-printed matcher)
        (the fixnum (+ (matcher-base matcher) end 1)))
  t)

(defun %lines-back (matcher sap start count)
  "Return where the line begins that is up to COUNT unwritten lines before
the one at START, and how many lines that is."
  (declare (type fixnum start count))
  (let ((found 0))
    (declare (type fixnum found))
    (loop while (and (< found count)
                     (> start 0)
                     (> (+ (matcher-base matcher) start)
                        (matcher-printed matcher)))
          do (setf start
                   (1+ (simd-find-u8-sap-backward sap 0 (1- start) +newline+)))
             (incf found))
    (values start found)))

(defun %write-before (matcher out sap start)
  "Separate a new group, and write the context before the line at START."
  (declare (type fixnum start))
  (multiple-value-bind (from count)
      (%lines-back matcher sap start (matcher-before matcher))
    (declare (type fixnum from count))
    (when (and (matcher-grouped matcher)
               (matcher-group-separator matcher)
               (/= (+ (matcher-base matcher) from) (matcher-printed matcher)))
      (painted (out (matcher-colors matcher) colors-se)
        (output-string out (matcher-group-separator matcher)))
      (output-byte out +newline+))
    (setf (matcher-grouped matcher) t)
    (loop for number of-type fixnum downfrom (1- (matcher-line matcher))
            to (- (matcher-line matcher) count)
          for end = (simd-find-u8-sap-forward sap from start +newline+)
          do (let* ((line (matcher-line matcher))
                    (behind (the fixnum (- number (1- line))))
                    (shown (the fixnum (- line count))))
               (declare (type fixnum line behind shown))
               (%write-line matcher out sap from end
                            (the fixnum (- shown behind))
                            (char-code #\-)))
             (setf from (1+ end)))))

(declaim (inline trial-pending-p))
(defun trial-pending-p (matcher)
  "True if MATCHER has yet to choose between the engine and the DFA."
  (and (matcher-trial matcher)
       (matcher-dfa matcher)
       (zerop (matcher-settled matcher))
       t))

(declaim (inline %answeredp))
(defun %answeredp (matcher)
  "True if nothing more can be learnt from the file: it is binary, a line of it
has been selected, and neither lines nor their number are to be written."
  (and (matcher-binary matcher)
       (eq (matcher-text matcher) :binary)
       (not (matcher-quiet matcher))
       (plusp (matcher-selected matcher))))

(defun %select (matcher out sap start end)
  "Count the line SAP[START..END) as selected, and write it if asked to."
  (declare (type fixnum start end))
  (when (>= (incf (matcher-selected matcher)) (matcher-max-count matcher))
    (setf (matcher-done matcher) t))
  (when (%answeredp matcher)
    (setf (matcher-done matcher) t))
  ;; GNU separates what follows from a binary file's group too
  (when (and (matcher-context matcher) (matcher-binary matcher)
             (%mutedp matcher))
    (setf (matcher-grouped matcher) t))
  (unless (%mutedp matcher)
    (when (matcher-context matcher)
      (%write-before matcher out sap start))
    ;; a line that was left out is not followed by context
    (when (%write-line matcher out sap start end (matcher-line matcher)
                       (char-code #\:))
      (setf (matcher-pending matcher) (matcher-after matcher)))))

(defun %trailing (matcher out sap start end)
  "Write the line SAP[START..END) if it is context after a selected one."
  (declare (type fixnum start end))
  (when (plusp (matcher-pending matcher))
    (decf (matcher-pending matcher))
    (if (%mutedp matcher)
        (setf (matcher-printed matcher)
              (the fixnum (+ (matcher-base matcher) end 1)))
        (%write-line matcher out sap start end (matcher-line matcher)
                     (char-code #\-)))))

(defun %skip-to (matcher sap pos hit)
  "Return the start of the line of HIT, passing the lines from POS to it."
  (declare (type fixnum pos hit))
  (let ((newline (simd-find-u8-sap-backward sap pos hit +newline+)))
    (declare (type fixnum newline))
    (if (< newline 0)
        pos
        (let ((start (1+ newline)))
          (when (matcher-line-numbers matcher)
            (incf (matcher-line matcher)
                  (simd-count-u8-sap sap pos start +newline+)))
          start))))

(defun %empty-line (sap pos end)
  "Return where the first empty line of SAP[POS..END) is, or END.  POS begins a
line."
  (declare (type sb-sys:system-area-pointer sap)
           (type fixnum pos end))
  (cond ((= (sb-sys:sap-ref-8 sap pos) +newline+) pos)
        ((< pos (1- end))
         ;; the second of two newlines is the empty line
         (let ((found (simd-find-literal-sap-forward
                       sap pos (1- end)
                       (load-time-value
                        (make-array 2 :element-type '(unsigned-byte 8)
                                      :initial-element +newline+)
                        t)
                       0 1 nil)))
           (declare (type fixnum found))
           (if (< found 0) end (1+ found))))
        (t end)))

(defun %next-candidate (matcher only sap pos end)
  "Return where in SAP[POS..END) a line that may match ONLY, the one regexp,
comes next, END if none does, or -1 if that cannot be told."
  (declare (type sb-sys:system-area-pointer sap)
           (type fixnum pos end))
  (let ((dfa (matcher-dfa matcher)))
    (cond ((eq (matcher-shortcut matcher) :empty)
           (%empty-line sap pos end))
          ((matcher-set matcher)
           (string-set-search (matcher-set matcher) sap pos end))
          ((and dfa (matcher-ending matcher))
           (line-end-search (matcher-ending matcher) sap pos end))
          ((and dfa (matcher-scan matcher))
           (or (dfa-search dfa sap pos end)
               (progn (setf (matcher-dfa matcher) nil) -1)))
          (t (or (required-string-position only sap pos end) -1)))))

(defun %selectsp (matcher sap pos stop end only hit)
  "True if the line SAP[POS..STOP) is to be selected.  ONLY is the regexp
that may match next at HIT, or nil; HIT is END if it matches nowhere."
  (declare (type fixnum pos stop hit end))
  (let ((found
          (cond ((eq (matcher-shortcut matcher) :every) t)
                ((and only (or (> hit stop) (= hit end))) nil)
                ((and only
                      (or (matcher-plain matcher)
                          (eq (matcher-shortcut matcher) :empty)))
                 t)
                (t (%line-matches-p
                    matcher sap pos stop
                    ;; HIT is where the DFA, which scans, found a match
                    (and only
                         (matcher-scan matcher)
                         ;; nil once it has given up
                         (matcher-dfa matcher)
                         (dfa-certain-p (matcher-dfa matcher)
                                        sap pos stop)))))))
    (if (matcher-invert matcher) (not found) found)))

(declaim (inline %count-lines))
(defun %count-lines (matcher sap start end)
  "Pass over the lines in SAP[START..END), if they are numbered."
  (when (matcher-line-numbers matcher)
    (incf (matcher-line matcher)
          (simd-count-u8-sap sap start end +newline+))))

(defconstant +sample+ (* 256 1024)
  "The bytes the engine and the DFA are each timed on before one is chosen.")

(defconstant +retry+ (* 16 1024 1024)
  "The bytes a choice holds for, as what is searched may change.")

(defconstant +slice+ (* 16 1024)
  "The bytes of one timed piece, and the least a side is judged on.")

(defun %settle (matcher)
  "Keep the faster of the engine and the DFA, if enough has been timed."
  (let ((trial (matcher-trial matcher)))
    (when (and trial
               (>= (aref trial 0) +slice+)
               (>= (aref trial 2) +slice+))
      ;; times per byte, without dividing
      (let ((engine (the fixnum (* (aref trial 1) (aref trial 2))))
            (dfa (the fixnum (* (aref trial 3) (aref trial 0)))))
        (declare (type fixnum engine dfa))
        ;; an engine far behind is too costly to time any further
        (when (or (> engine (the fixnum (* 4 dfa)))
                  (and (>= (aref trial 0) +sample+)
                       (>= (aref trial 2) +sample+)))
          ;; the DFA unless the engine is a quarter faster: a tie on a
          ;; sample says little, and the engine is the one that can go wrong
          (setf (matcher-scan matcher) (< (the fixnum (* 4 dfa))
                                          (the fixnum (* 5 engine)))
                (matcher-settled matcher) +retry+)
          (fill trial 0))))))

(declaim (inline %nanoseconds))
(defun %nanoseconds ()
  "The monotonic clock, finer than GET-INTERNAL-REAL-TIME, which may step by a
millisecond."
  (multiple-value-bind (seconds nanoseconds)
      (sb-unix::clock-gettime sb-unix::clock-monotonic)
    (declare (type (unsigned-byte 32) seconds nanoseconds))
    (+ (* seconds 1000000000) nanoseconds)))

(defun %scan-on-trial (matcher out sap start end)
  "Match the lines of SAP[START..END) with whichever of the engine and the DFA
has been given fewer bytes, and time it."
  (declare (type fixnum start end))
  (let* ((trial (matcher-trial matcher))
         (side (if (< (aref trial 2) (aref trial 0)) 2 0))
         (before (%nanoseconds)))
    (setf (matcher-scan matcher) (= side 2))
    (%scan-range matcher out sap start end)
    (if (minusp (aref trial side))
        ;; making the first states is not what is to be compared
        (setf (aref trial side) 0)
        (progn (incf (aref trial side) (- end start))
               (incf (aref trial (1+ side))
                     (the fixnum (- (%nanoseconds) before)))))
    ;; unless the DFA gave up
    (when (matcher-dfa matcher)
      (%settle matcher))))

(defun %slice-end (sap start end)
  "Where the line ends that is +SLICE+ bytes or more past START, or END."
  (declare (type sb-sys:system-area-pointer sap)
           (type fixnum start end))
  (if (<= (- end start) +slice+)
      end
      (let ((newline (simd-find-u8-sap-forward sap (the fixnum (+ start +slice+)) end
                                               +newline+)))
        (declare (type fixnum newline))
        (if (< newline 0) end (1+ newline)))))

(defun %scan-lines (matcher out sap start end)
  "Match the lines of SAP[START..END), the last of which may lack its newline."
  (declare (type fixnum start end))
  (loop
    (cond ((not (and (matcher-trial matcher) (matcher-dfa matcher)))
           (return (%scan-range matcher out sap start end)))
          ((plusp (matcher-settled matcher))
           (decf (matcher-settled matcher) (- end start))
           (return (%scan-range matcher out sap start end))))
    (let ((stop (%slice-end sap start end)))
      (declare (type fixnum stop))
      (%scan-on-trial matcher out sap start stop)
      (when (= stop end)
        (return))
      (setf start stop))))

(defun %empty-run (sap pos end)
  "How many newlines follow one another in SAP from POS, before END."
  (declare (type sb-sys:system-area-pointer sap)
           (type fixnum pos end))
  (let ((at pos))
    (declare (type fixnum at))
    (loop while (and (<= (+ at 8) end)
                     (= (sb-sys:sap-ref-64 sap at) #x0a0a0a0a0a0a0a0a))
          do (incf at 8))
    (loop while (and (< at end)
                     (= (sb-sys:sap-ref-8 sap at) +newline+))
          do (incf at))
    (the fixnum (- at pos))))

(defun %count-empty (matcher sap pos end selected)
  "Count the empty lines from POS on at once, as all are alike.  SELECTED is
true if the first of them is to be.  Return where the next line begins."
  (declare (type fixnum pos end))
  (let ((count (%empty-run sap pos end)))
    (declare (type fixnum count))
    (when selected
      (incf (matcher-selected matcher) count))
    (incf (matcher-line matcher) count)
    (the fixnum (+ pos count))))

(defun %count-range (matcher sap start end)
  "Count the lines of SAP[START..END), which begins a line, all at once if
every line or none is selected, or only the empty ones, or the matcher has a
counter.  True if that is done."
  (declare (type sb-sys:system-area-pointer sap)
           (type fixnum start end))
  (when (and (< start end)
             (or (matcher-shortcut matcher) (matcher-counter matcher))
             (not (matcher-done matcher))
             (%counting-only-p matcher))
    (let ((tail (if (= (sb-sys:sap-ref-8 sap (1- end)) +newline+) 0 1))
          (invert (matcher-invert matcher)))
      (declare (type bit tail))
      (cond
        ((matcher-counter matcher)
         (multiple-value-bind (matched all)
             (funcall (the function (matcher-counter matcher)) sap start end)
           (declare (type fixnum matched all))
           (incf (matcher-selected matcher)
                 (if invert (- all matched) matched))
           (incf (matcher-line matcher) all)))
        ((eq (matcher-shortcut matcher) :every)
         (when (or (not invert) (matcher-line-numbers matcher))
           (let ((lines (+ tail (simd-count-u8-sap sap start end +newline+))))
             (declare (type fixnum lines))
             (unless invert
               (incf (matcher-selected matcher) lines))
             (incf (matcher-line matcher) lines))))
        (t
         (multiple-value-bind (empty all)
             (simd-count-empty-lines-sap sap start end +newline+)
           (declare (type fixnum empty all))
           (let ((lines (+ tail all)))
             (declare (type fixnum lines))
             (incf (matcher-selected matcher)
                   (if invert (- lines empty) empty))
             (incf (matcher-line matcher) lines))))))
    t))

(declaim (inline %scan-line))
(defun %scan-line (matcher out sap pos end only hit)
  "Handle the line that begins at POS, as selected or as context.  ONLY and HIT
tell where the next candidate is, as for %SCAN-RANGE.  Return where the next
line begins."
  (declare (type sb-sys:system-area-pointer sap)
           (type fixnum pos end hit))
  (let* ((newline (simd-find-u8-sap-forward sap pos end +newline+))
         (stop (if (< newline 0) end newline))
         (selected (and (not (matcher-done matcher))
                        (%selectsp matcher sap pos stop end only hit))))
    (declare (type fixnum newline stop))
    (cond ((and (= stop pos) (%counting-only-p matcher))
           (%count-empty matcher sap pos end selected))
          (t (if selected
                 (%select matcher out sap pos stop)
                 (%trailing matcher out sap pos stop))
             (incf (matcher-line matcher))
             (1+ stop)))))

(defun %scan-range (matcher out sap start end)
  "Do the work of %SCAN-LINES."
  (declare (type sb-sys:system-area-pointer sap)
           (type fixnum start end))
  (when (%count-range matcher sap start end)
    (return-from %scan-range))
  (loop with regexps = (matcher-regexps matcher)
        ;; With one regexp, lines without its string need no matching.
        with only = (and (not (eq (matcher-shortcut matcher) :every))
                         (or (matcher-set matcher)
                             (and (null (rest regexps)) (first regexps))))
        with pos of-type fixnum = start
        with hit of-type fixnum = -1
        while (< pos end)
        do (when (and (matcher-done matcher)
                      (zerop (matcher-pending matcher)))
             (return))
           (when (and only (< hit pos))
             (setf hit (%next-candidate matcher only sap pos end))
             (when (< hit 0)
               (setf only nil)))
           (when (and only (not (matcher-invert matcher)) (> hit pos)
                      (zerop (matcher-pending matcher)))
             (setf pos (%skip-to matcher sap pos hit))
             (when (= hit end)
               ;; the rest of the lines hold no match
               (%count-lines matcher sap pos end)
               (return)))
           (setf pos (%scan-line matcher out sap pos end only hit))))

;;; match.cl ends here
