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

;;; Commentary:

;;; The command line: the options, --help and --version.  The options are
;;; those of GNU grep, without -P:
;;;   -E / --extended-regexp
;;;   -G / --basic-regexp
;;;   -F / --fixed-strings
;;;   -e / --regexp=PATTERNS
;;;   -f / --file=FILE
;;;   -i / -y / --ignore-case
;;;       --no-ignore-case
;;;   -v / --invert-match
;;;   -w / --word-regexp
;;;   -x / --line-regexp
;;;   -c / --count
;;;       --color[=WHEN] / --colour[=WHEN]
;;;   -L / --files-without-match
;;;   -l / --files-with-matches
;;;   -m / --max-count=NUM
;;;   -o / --only-matching
;;;   -q / --quiet / --silent
;;;   -s / --no-messages
;;;   -b / --byte-offset
;;;   -H / --with-filename
;;;   -h / --no-filename
;;;       --label=LABEL
;;;   -n / --line-number
;;;       --line-buffered
;;;   -T / --initial-tab
;;;   -Z / --null
;;;   -z / --null-data
;;;   -A / --after-context=NUM
;;;   -B / --before-context=NUM
;;;   -C / -NUM / --context=NUM
;;;       --group-separator=SEP / --no-group-separator
;;;   -a / --text
;;;       --binary-files=TYPE
;;;   -I (as --binary-files=without-match)
;;;   -U / --binary
;;;   -d / --directories=ACTION
;;;   -D / --devices=ACTION
;;;   -r / --recursive
;;;   -R / --dereference-recursive
;;;       --include=GLOB / --exclude=GLOB / --exclude-dir=GLOB
;;;       --exclude-from=FILE
;;;       --help / -V / --version

;;; Code:

(in-package :grep.driver)

(declaim (optimize (speed 3) (safety 1)))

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
    ("null-data" #\z)
    ("initial-tab" #\T)
    ("directories" :required #\d)
    ("devices" :required #\D)
    ("help" :help)
    ("version" :version)))

(defparameter *short-options*
  "GEFe:f:d:D:iyvcnwxorRbqslLm:B:A:C:aIHhVUZzT0123456789")

(defun print-help (&optional (stream *standard-output*))
  "Write the --help text to STREAM."
  (format stream "Usage: ~a [OPTION]... PATTERNS [FILE]...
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
      --line-buffered       write each selected line at once
  -Z, --null                write a NUL byte after a file name
  -z, --null-data           a data line ends in a NUL byte, not a newline
  -T, --initial-tab         line up the text of lines with a tab
  -U, --binary              keep carriage returns, as is done anyway
      --help                display this help and exit
  -V, --version             output version information and exit

Exit status is 0 if any line is selected, 1 otherwise, 2 on error.
~%~?" *invocation-name* *package-help-header* '("grep")))

(defun print-version (&optional (stream *standard-output*))
  "Write the --version text to STREAM."
  (print-version-info "grep" "Mike Haertel and others" stream "cons-grep"
                      "GNU grep"))

(defun parse-cli-args (argv)
  "Return the configuration that the arguments ARGV ask for."
  (let* ((config (make-config))
         (operands (with-cli-args (argv :long *long-options*
                                        :short *short-options*
                                        :fail #'usage-failure
                                        :key key
                                        :value value)
                     (t (%apply-option config key value)
                        (unless (eq (config-action config) :run)
                          (return-from parse-cli-args config))))))
    (unless (config-patterns-given config)
      (unless operands
        (usage-failure "no pattern given"))
      (%add-patterns config (split-string (pop operands) #\Newline t)))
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
