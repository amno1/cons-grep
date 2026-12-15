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

(defun %resolve-name (name)
  "The file NAME as the operating system should open it.  A relative name
is taken from *DEFAULT-PATHNAME-DEFAULTS*, as Lisp does, since a REPL may
run in another directory than the process.  \"-\" and other things than
strings stay as they are."
  (if (and (stringp name) (plusp (length name)) (string/= name "-"))
      (sb-ext:native-namestring
       (merge-pathnames (sb-ext:parse-native-namestring name)))
      name))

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
               (declare (ignore config)
                        (type function apply))
               (macrolet ((flag (var key)
                            `(when ,var (funcall apply ,key nil)))
                          (option (var key)
                            `(when ,var (funcall apply ,key (%text ,var))))
                          (options (var key)
                            `(dolist (item (%items ,var))
                               (funcall apply ,key (%text item)))))
                 (flag basic-regexp #\G)
                 (flag extended-regexp #\E)
                 (flag fixed-strings #\F)
                 (options regexp #\e)
                 (options file #\f)
                 (flag ignore-case #\i)
                 (flag no-ignore-case :no-ignore-case)
                 (flag invert-match #\v)
                 (flag word-regexp #\w)
                 (flag line-regexp #\x)
                 (flag count #\c)
                 (when color
                   (funcall apply :color (if (eq color t) nil (%text color))))
                 (option max-count #\m)
                 (flag only-matching #\o)
                 (flag quiet #\q)
                 (flag no-messages #\s)
                 (flag files-with-matches #\l)
                 (flag files-without-match #\L)
                 (flag line-number #\n)
                 (flag byte-offset #\b)
                 (flag with-filename #\H)
                 (flag no-filename #\h)
                 (option label :label)
                 (flag null #\Z)
                 (flag null-data #\z)
                 (flag line-buffered :line-buffered)
                 (flag initial-tab #\T)
                 (option before-context #\B)
                 (option after-context #\A)
                 (option context #\C)
                 (flag text #\a)
                 (option binary-files :binary-files)
                 (option directories #\d)
                 (option devices #\D)
                 (flag recursive #\r)
                 (flag dereference-recursive #\R)
                 (options include :include)
                 (options exclude :exclude)
                 (options exclude-dir :exclude-dir)
                 (option exclude-from :exclude-from)
                 (option group-separator :group-separator)
                 (flag no-group-separator :no-group-separator)))))))
    (call-with-output-fd stream
                         (lambda (fd)
                           (let ((*program-name* "grep"))
                             (run config :out-fd fd)))
                         (remove-if-not #'stringp (config-files config)))))

;;; repl.cl ends here
