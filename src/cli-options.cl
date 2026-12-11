;;; cli-options.cl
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

;;; Code:

(in-package :grep)

(declaim (optimize (speed 3) (safety 1)))

(defstruct (config (:copier nil))
  (action :run :type (member :run :help :version :refused))
  (dialect :bre :type (member :bre :ere))
  (case-fold nil :type boolean)
  (invert nil :type boolean)
  (count-only nil :type boolean)
  (line-numbers nil :type boolean)
  (byte-offsets nil :type boolean)
  (fixed nil :type boolean)
  ;; -r, or -R which follows the links it finds
  (recurse nil :type (member nil :plain :follow))
  ;; --include and --exclude, as given: (include-p . compiled glob)
  (filters nil :type list)
  ;; --exclude-dir, as compiled globs
  (dir-filters nil :type list)
  ;; how many threads may search
  (threads 1 :type fixnum)
  (word nil :type boolean)
  (whole-line nil :type boolean)
  (only-matching nil :type boolean)
  ;; when --color colors, or nil for never
  (color nil :type (member nil :always :auto))
  (quiet nil :type boolean)
  (no-messages nil :type boolean)
  ;; nil, or :with or :without matches, for the names to list
  (list nil :type (member nil :with :without))
  (max-count nil :type (or null fixnum))
  (before nil :type (or null fixnum))
  (after nil :type (or null fixnum))
  ;; digits of -NUM
  (digits nil :type (or null fixnum))
  (text :binary :type (member :binary :text :without-match))
  ;; -e or -f has given the patterns, which may be none
  (patterns-given nil :type boolean)
  ;; :always, :never, or :several for more than one file
  (names :several :type (member :always :never :several))
  (patterns nil :type list)
  ;; what standard input is called, or nil for the usual
  (label nil :type (or null string))
  (group-separator "--" :type (or null string))
  (null-names nil :type boolean)
  (initial-tab nil :type boolean)
  ;; -d skip, and -D, which when nil reads the devices that are named only
  (skip-directories nil :type boolean)
  (devices nil :type (member nil :read :skip))
  (files nil :type list))

(defparameter *long-options*
  '(("basic-regexp" #\G)
    ("extended-regexp" #\E)
    ("regexp" :required #\e)
    ("ignore-case" #\i)
    ("invert-match" #\v)
    ("count" #\c)
    ("line-number" #\n)
    ("fixed-strings" #\F)
    ("file" :required #\f)
    ("byte-offset" #\b)
    ("recursive" #\r)
    ("dereference-recursive" #\R)
    ("word-regexp" #\w)
    ("line-regexp" #\x)
    ("only-matching" #\o)
    ("quiet" #\q)
    ("silent" #\q)
    ("no-messages" #\s)
    ("files-with-matches" #\l)
    ("files-without-match" #\L)
    ("include" :required :include)
    ("exclude" :required :exclude)
    ("exclude-dir" :required :exclude-dir)
    ("color" :optional :color)
    ("colour" :optional :color)
    ("max-count" :required #\m)
    ("before-context" :required #\B)
    ("after-context" :required #\A)
    ("context" :required #\C)
    ("text" #\a)
    ("with-filename" #\H)
    ("no-filename" #\h)
    ("no-ignore-case" :no-ignore-case)
    ("binary" #\U)
    ("binary-files" :required :binary-files)
    ("line-buffered" :line-buffered)
    ("exclude-from" :required :exclude-from)
    ("label" :required :label)
    ("group-separator" :required :group-separator)
    ("no-group-separator" :no-group-separator)
    ("null" #\Z)
    ("initial-tab" #\T)
    ("directories" :required #\d)
    ("devices" :required #\D)
    ("help" :help)
    ("version" :version)))

(defun print-help (stream)
  (write-string "Usage: grep [OPTION]... PATTERNS [FILE]...
Search for PATTERNS in each FILE.
With no FILE, or when FILE is -, read standard input.

  -E, --extended-regexp     PATTERNS are extended regular expressions
  -G, --basic-regexp        PATTERNS are basic regular expressions
  -F, --fixed-strings       PATTERNS are strings
  -e, --regexp=PATTERNS     use PATTERNS for matching
  -f, --file=FILE           take PATTERNS from FILE
  -i, --ignore-case         ignore case distinctions
      --no-ignore-case      do not ignore case distinctions
  -v, --invert-match        select non-matching lines
  -w, --word-regexp         match only whole words
  -x, --line-regexp         match only whole lines
  -o, --only-matching       show only the parts of lines that match
  -r, --recursive           read all files under each directory
  -R, --dereference-recursive  likewise, following all symbolic links
  -d, --directories=ACTION  read, recurse or skip directories
  -D, --devices=ACTION      read or skip devices, FIFOs and sockets
      --include=GLOB        search only files that match GLOB
      --exclude=GLOB        skip files that match GLOB
      --exclude-dir=GLOB    skip directories that match GLOB
      --exclude-from=FILE   skip files that match a line of FILE
      --label=LABEL         call standard input LABEL
      --color[=WHEN]        color matches, names and numbers; WHEN is
                            always, never or auto
  -c, --count               print only a count of selected lines per FILE
  -n, --line-number         print line number with output lines
  -b, --byte-offset         print the byte offset with output lines
  -m, --max-count=NUM       stop after NUM selected lines
  -q, --quiet, --silent     suppress all normal output
  -s, --no-messages         suppress error messages
  -l, --files-with-matches  print only names of FILEs with selected lines
  -L, --files-without-match print only names of FILEs with no selected lines
  -B, --before-context=NUM  print NUM lines of leading context
  -A, --after-context=NUM   print NUM lines of trailing context
  -C, --context=NUM         print NUM lines of output context
  -NUM                      same as --context=NUM
      --group-separator=SEP  write SEP between groups of context
      --no-group-separator   write nothing between them
  -a, --text                treat a binary file as text
  -I                        treat a binary file as not matching
  -H, --with-filename       print file name with output lines
  -h, --no-filename         suppress the file name prefix on output
      --binary-files=TYPE   binary files are binary, text or without-match
      --line-buffered       write output as lines are found
  -Z, --null                write a NUL byte after a file name
  -T, --initial-tab         line up the text of lines with a tab
  -U, --binary              keep carriage returns, as is done anyway
      --help                display this help and exit
  -V, --version             output version information and exit

Exit status is 0 if any line is selected, 1 otherwise, 2 on error.
" stream))

(defun %file-string (file)
  "What FILE holds, one character for each byte; - is standard input."
  (handler-case
      (with-open-stream
          (in (if (string= file "-")
                  (sb-sys:make-fd-stream 0 :external-format :latin-1)
                  (open file :external-format :latin-1)))
        (with-output-to-string (s)
          (loop for c = (read-char in nil)
                while c do (write-char c s))))
    (error ()
      (usage-failure "~a: cannot read patterns" file))))

(defun %split-lines (string)
  "The lines of STRING, each a pattern of its own."
  (loop for start = 0 then (1+ end)
        for end = (position #\Newline string :start start)
        collect (subseq string start end)
        while end))

(defun %number (value what)
  "The number that the string VALUE writes, or an error about WHAT."
  (let ((n (ignore-errors (parse-integer value))))
    (unless (and n (<= n most-positive-fixnum))
      (usage-failure "~a: invalid ~a" value what))
    n))

(defun %context (value)
  (let ((n (%number value "context length argument")))
    (when (minusp n)
      (usage-failure "~a: invalid context length argument" value))
    n))

(defun %file-patterns (file)
  "The patterns in FILE, one to a line."
  (let* ((bytes (%file-string file))
         (end (length bytes)))
    (cond ((zerop end) nil)
          (t (when (char= (char bytes (1- end)) #\Newline)
               (decf end))
             (%split-lines (subseq bytes 0 end))))))

(defun %add-patterns (config patterns)
  (setf (config-patterns config) (append (config-patterns config) patterns)
        (config-patterns-given config) t))

(defun %add-filter (config include glob)
  (setf (config-filters config)
        (append (config-filters config)
                (list (cons include (%compile-glob glob))))))

(defun %add-dir-filter (config glob)
  (push (%compile-glob (string-right-trim "/" glob))
        (config-dir-filters config)))

(defun %color-when (value)
  "What --color=VALUE asks for; VALUE is nil when there is none."
  (flet ((any (&rest words)
           (member value words :test #'string-equal)))
    (cond ((or (null value) (any "auto" "tty" "if-tty")) :auto)
          ((any "always" "yes" "force") :always)
          ((any "never" "no" "none") nil)
          (t (usage-failure "~a: invalid color argument" value)))))

(defun %binary-files (value)
  "What --binary-files=VALUE asks for."
  (cond ((string= value "binary") :binary)
        ((string= value "text") :text)
        ((string= value "without-match") :without-match)
        (t (usage-failure "unknown binary-files type"))))

(defun %exclude-from (config file)
  "Add an --exclude for each line of FILE."
  (unless (or (string= file "-") (probe-file (sb-ext:parse-native-namestring file)))
    (usage-failure "~a: No such file or directory" file))
  (dolist (line (%split-lines (%file-string file)))
    (let ((glob (string-right-trim '(#\Space #\Tab #\Return) line)))
      (when (plusp (length glob))
        (%add-filter config nil glob)))))

(defun %directories (config value)
  "Take in --directories=VALUE."
  (cond ((string= value "recurse")
         (unless (config-recurse config)
           (setf (config-recurse config) :plain)))
        ((or (string= value "read") (string= value "skip"))
         (setf (config-recurse config) nil))
        ;; GNU exits with 1 for this one, not 2
        (t (diag "invalid argument '~a' for '--directories'" value)
           (setf (config-action config) :refused)))
  (setf (config-skip-directories config) (string= value "skip")))

(defun %devices (value)
  "What --devices=VALUE asks for."
  (cond ((string= value "read") :read)
        ((string= value "skip") :skip)
        (t (usage-failure "unknown devices method"))))

(defun %apply-other-option (config key value)
  (case key
    (#\V (setf (config-action config) :version))
    (:exclude-from (%exclude-from config value))
    (:label (setf (config-label config) value))
    (:group-separator (setf (config-group-separator config) value))
    (:no-group-separator (setf (config-group-separator config) nil))
    (#\Z (setf (config-null-names config) t))
    (#\T (setf (config-initial-tab config) t))
    (#\d (%directories config value))
    (#\D (setf (config-devices config) (%devices value)))
    (:no-ignore-case (setf (config-case-fold config) nil))
    (:binary-files (setf (config-text config) (%binary-files value)))
    ;; Linux has no carriage returns to keep, and what is read from a pipe
    ;; is written as soon as it has been searched
    ((#\U :line-buffered) nil)))

(defun %apply-output-option (config key value)
  (case key
    (#\b (setf (config-byte-offsets config) t))
    (#\q (setf (config-quiet config) t))
    (#\s (setf (config-no-messages config) t))
    (#\l (setf (config-list config) :with))
    (#\L (setf (config-list config) :without))
    (#\m (let ((n (%number value "max count")))
           (setf (config-max-count config) (if (minusp n) nil n))))
    (#\B (setf (config-before config) (%context value)))
    (#\A (setf (config-after config) (%context value)))
    (#\C (setf (config-before config) (%context value)
               (config-after config) (config-before config)))
    (#\a (setf (config-text config) :text))
    (#\I (setf (config-text config) :without-match))
    ((#\0 #\1 #\2 #\3 #\4 #\5 #\6 #\7 #\8 #\9)
     (setf (config-digits config)
           (min most-positive-fixnum
                (+ (* 10 (or (config-digits config) 0))
                   (digit-char-p key)))))
    (t (%apply-other-option config key value))))

(defun %apply-option (config key value)
  (case key
    (#\G (setf (config-dialect config) :bre))
    (#\E (setf (config-dialect config) :ere))
    (#\F (setf (config-fixed config) t))
    (#\r (setf (config-recurse config) :plain))
    (#\R (setf (config-recurse config) :follow))
    (#\w (setf (config-word config) t))
    (#\x (setf (config-whole-line config) t))
    (:include (%add-filter config t value))
    (:exclude (%add-filter config nil value))
    (:exclude-dir (%add-dir-filter config value))
    (:color (setf (config-color config) (%color-when value)))
    (#\o (setf (config-only-matching config) t))
    (#\e (%add-patterns config (%split-lines value)))
    (#\f (%add-patterns config (%file-patterns value)))
    ((#\i #\y) (setf (config-case-fold config) t))
    (#\v (setf (config-invert config) t))
    (#\c (setf (config-count-only config) t))
    (#\n (setf (config-line-numbers config) t))
    (#\H (setf (config-names config) :always))
    (#\h (setf (config-names config) :never))
    ((:help :version) (setf (config-action config) key))
    (t (%apply-output-option config key value))))

(defun parse-cli (argv)
  "Return the configuration that the arguments ARGV ask for."
  (let* ((config (make-config))
         (operands (with-cli-args (argv :long *long-options*
                                        :short "GEFe:f:d:D:iyvcnwxorRbqslLm:B:A:C:aIHhVUZT0123456789"
                                        :fail #'usage-failure
                                        :key key
                                        :value value)
                     (t (%apply-option config key value)
                        (unless (eq (config-action config) :run)
                          (return-from parse-cli config))))))
    (unless (config-patterns-given config)
      (unless operands
        (usage-failure "no pattern given"))
      (%add-patterns config (%split-lines (pop operands))))
    (let ((digits (config-digits config)))
      (when digits
        (unless (config-before config)
          (setf (config-before config) digits))
        (unless (config-after config)
          (setf (config-after config) digits))))
    (setf (config-files config)
          (or operands (list (if (config-recurse config) nil "-"))))
    config))

;;; cli-options.cl ends here
