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
  (action :run :type (member :run :help :version))
  (dialect :bre :type (member :bre :ere))
  (case-fold nil :type boolean)
  (invert nil :type boolean)
  (count-only nil :type boolean)
  (line-numbers nil :type boolean)
  ;; :always, :never, or :several for more than one file
  (names :several :type (member :always :never :several))
  (patterns nil :type list)
  (files nil :type list))

(defparameter *long-options*
  '(("basic-regexp" #\G)
    ("extended-regexp" #\E)
    ("regexp" :required #\e)
    ("ignore-case" #\i)
    ("invert-match" #\v)
    ("count" #\c)
    ("line-number" #\n)
    ("with-filename" #\H)
    ("no-filename" #\h)
    ("help" :help)
    ("version" :version)))

(defun print-help (stream)
  (write-string "Usage: grep [OPTION]... PATTERNS [FILE]...
Search for PATTERNS in each FILE.
With no FILE, or when FILE is -, read standard input.

  -E, --extended-regexp     PATTERNS are extended regular expressions
  -G, --basic-regexp        PATTERNS are basic regular expressions
  -e, --regexp=PATTERNS     use PATTERNS for matching
  -i, --ignore-case         ignore case distinctions
  -v, --invert-match        select non-matching lines
  -c, --count               print only a count of selected lines per FILE
  -n, --line-number         print line number with output lines
  -H, --with-filename       print file name with output lines
  -h, --no-filename         suppress the file name prefix on output
      --help                display this help and exit
      --version             output version information and exit

Exit status is 0 if any line is selected, 1 otherwise, 2 on error.
" stream))

(defun %split-lines (string)
  "The lines of STRING, each a pattern of its own."
  (loop for start = 0 then (1+ end)
        for end = (position #\Newline string :start start)
        collect (subseq string start end)
        while end))

(defun %apply-option (config key value)
  (case key
    (#\G (setf (config-dialect config) :bre))
    (#\E (setf (config-dialect config) :ere))
    (#\e (setf (config-patterns config)
               (append (config-patterns config) (%split-lines value))))
    ((#\i #\y) (setf (config-case-fold config) t))
    (#\v (setf (config-invert config) t))
    (#\c (setf (config-count-only config) t))
    (#\n (setf (config-line-numbers config) t))
    (#\H (setf (config-names config) :always))
    (#\h (setf (config-names config) :never))
    ((:help :version) (setf (config-action config) key))))

(defun parse-cli (argv)
  "Return the configuration that the arguments ARGV ask for."
  (let* ((config (make-config))
         (operands (with-cli-args (argv :long *long-options*
                                        :short "GEe:iyvcnHh"
                                        :fail #'usage-failure
                                        :key key
                                        :value value)
                     (t (%apply-option config key value)
                        (unless (eq (config-action config) :run)
                          (return-from parse-cli config))))))
    (unless (config-patterns config)
      (unless operands
        (usage-failure "no pattern given"))
      (setf (config-patterns config) (%split-lines (pop operands))))
    (setf (config-files config) (or operands (list "-")))
    config))

;;; cli-options.cl ends here
