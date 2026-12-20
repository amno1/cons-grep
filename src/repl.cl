;;; repl.cl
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

;;; GREP, the command as a function: the keywords are the long options of the
;;; command, and the output goes to a Lisp stream.

;;; Code:

(in-package :grep.driver)

(declaim (optimize (speed 3) (safety 1)))

(defun %items (x)
  "X as a list."
  (if (listp x) x (list x)))

(defun %text (x)
  "The string for the value X of an option."
  ;; X is of any type.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (if (symbolp x)
      (string-downcase (symbol-name x))
      (princ-to-string x)))

(defun %repl-config (pattern files options)
  "The configuration for GREP.  OPTIONS is a function of two arguments, the
configuration and a function that applies the option KEY with the value."
  (declare (type function options))
  (let ((config (make-config)))
    (funcall options config (lambda (key value)
                              (%apply-option config key value)))
    (when pattern
      (%add-patterns config
                     (loop for item in (%items pattern)
                           append (split-string item #\Newline t))))
    (unless (config-patterns-given config)
      (usage-failure "no pattern given"))
    (let ((digits (config-digits config)))
      (when digits
        (unless (config-before config)
          (setf (config-before config) digits))
        (unless (config-after config)
          (setf (config-after config) digits))))
    (setf (config-files config)
          (or (mapcar #'%resolve-name (%items files))
              (list (if (config-recurse config) nil "-"))))
    config))

(defmacro %flag (apply var key)
  "Apply the option KEY without an argument if the keyword VAR is true."
  `(when ,var (funcall ,apply ,key nil)))

(defmacro %option (apply var key)
  "Apply the option KEY with the text of the keyword VAR, if it is given."
  `(when ,var (funcall ,apply ,key (%text ,var))))

(defmacro %options (apply var key)
  "Apply the option KEY once for each item of the keyword VAR."
  `(dolist (item (%items ,var))
     (funcall ,apply ,key (%text item))))

(defun %apply-pattern-options (apply basic-regexp extended-regexp
                               fixed-strings regexp file ignore-case
                               no-ignore-case invert-match word-regexp
                               line-regexp)
  "Apply the keywords of GREP that tell what is searched for.  APPLY is the
function that applies an option, given its key and its value."
  (declare (type function apply))
  (%flag apply basic-regexp #\G)
  (%flag apply extended-regexp #\E)
  (%flag apply fixed-strings #\F)
  (%options apply regexp #\e)
  (%options apply file #\f)
  (%flag apply ignore-case #\i)
  (%flag apply no-ignore-case :no-ignore-case)
  (%flag apply invert-match #\v)
  (%flag apply word-regexp #\w)
  (%flag apply line-regexp #\x))

(defun %apply-output-options (apply count color max-count only-matching quiet
                              no-messages files-with-matches
                              files-without-match line-number byte-offset
                              with-filename no-filename label null null-data
                              line-buffered initial-tab)
  "Apply the keywords of GREP that tell what is written."
  (declare (type function apply))
  (%flag apply count #\c)
  (when color
    (funcall apply :color (if (eq color t) nil (%text color))))
  (%option apply max-count #\m)
  (%flag apply only-matching #\o)
  (%flag apply quiet #\q)
  (%flag apply no-messages #\s)
  (%flag apply files-with-matches #\l)
  (%flag apply files-without-match #\L)
  (%flag apply line-number #\n)
  (%flag apply byte-offset #\b)
  (%flag apply with-filename #\H)
  (%flag apply no-filename #\h)
  (%option apply label :label)
  (%flag apply null #\Z)
  (%flag apply null-data #\z)
  (%flag apply line-buffered :line-buffered)
  (%flag apply initial-tab #\T))

(defun %apply-input-options (apply before-context after-context context text
                             binary-files directories devices)
  "Apply the keywords of GREP that tell how the lines are read."
  (declare (type function apply))
  (%option apply before-context #\B)
  (%option apply after-context #\A)
  (%option apply context #\C)
  (%flag apply text #\a)
  (%option apply binary-files :binary-files)
  (%option apply directories #\d)
  (%option apply devices #\D))

(defun %apply-file-options (apply recursive dereference-recursive include
                            exclude exclude-dir exclude-from group-separator
                            no-group-separator)
  "Apply the keywords of GREP that tell which files are read."
  (declare (type function apply))
  (%flag apply recursive #\r)
  (%flag apply dereference-recursive #\R)
  (%options apply include :include)
  (%options apply exclude :exclude)
  (%options apply exclude-dir :exclude-dir)
  (%option apply exclude-from :exclude-from)
  (%option apply group-separator :group-separator)
  (%flag apply no-group-separator :no-group-separator))

(defun grep:grep (pattern files &key basic-regexp extended-regexp fixed-strings
                                regexp file ignore-case no-ignore-case
                                invert-match word-regexp line-regexp count
                                color max-count only-matching quiet
                                no-messages files-with-matches
                                files-without-match line-number byte-offset
                                with-filename no-filename label null null-data
                                line-buffered
                                initial-tab before-context after-context
                                context text binary-files directories devices
                                recursive dereference-recursive include
                                exclude exclude-dir exclude-from
                                group-separator no-group-separator
                                (stream *standard-output*))
  "Search FILES for lines that match PATTERN, as the command grep does, and
write them to STREAM.  Return the exit status: 0 if a line was selected, 1 if
none was, and 2 on an error, which is reported on the error output.

PATTERN is a regexp or a list of them, and may be NIL when REGEXP or FILE
gives them.  Each line of a pattern is a pattern of its own.  FILES is a file
name or a list of them, and NIL stands for standard input, or for the current
directory with RECURSIVE.  The keywords are the long options of the command
without the dashes: a flag takes true, an option that has an argument takes
it, and INCLUDE, EXCLUDE, EXCLUDE-DIR, REGEXP and FILE take a list as well.
COLOR is true, or a string that says when.  A usage error is a USAGE-ERROR."
  (let ((config
          (let ((*signal-usage-errors* t))
            (%repl-config
             pattern files
             (lambda (config apply)
               (declare (ignore config))
               (%apply-pattern-options apply basic-regexp extended-regexp
                                       fixed-strings regexp file ignore-case
                                       no-ignore-case invert-match
                                       word-regexp line-regexp)
               (%apply-output-options apply count color max-count
                                      only-matching quiet no-messages
                                      files-with-matches files-without-match
                                      line-number byte-offset with-filename
                                      no-filename label null null-data
                                      line-buffered initial-tab)
               (%apply-input-options apply before-context after-context
                                     context text binary-files directories
                                     devices)
               (%apply-file-options apply recursive dereference-recursive
                                    include exclude exclude-dir exclude-from
                                    group-separator no-group-separator))))))
    (call-with-output-fd stream
                         (lambda (fd)
                           (let ((*program-name* "grep"))
                             (run config :out-fd fd)))
                         (remove-if-not #'stringp (config-files config)))))

;;; repl.cl ends here
