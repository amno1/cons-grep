;;; options.cl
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

;;; Taking in the options: what each one asks for.  The command line itself
;;; is in cli-options.cl, which only the command needs.

;;; Code:

(in-package :grep.driver)

(declaim (optimize (speed 3) (safety 1)))

(defun %resolve-name (name)
  "The file NAME as the operating system should open it.  A relative name
is taken from *DEFAULT-PATHNAME-DEFAULTS*, as Lisp does, since a REPL may
run in another directory than the process.  \"-\" and other things than
strings stay as they are."
  ;; NAME may be any kind of string, so the comparison is a plain call.
  (declare (notinline string/=))
  (if (and (stringp name) (plusp (length name)) (string/= name "-"))
      (sb-ext:native-namestring
       (merge-pathnames (sb-ext:parse-native-namestring name)))
      name))

(defun %pathname (name)
  "The pathname of the file NAME, whatever characters it has, in the Lisp
default directory when it is relative."
  (merge-pathnames (sb-ext:parse-native-namestring name)))

(defun %file-string (file)
  "What FILE holds, one character for each byte; - is standard input."
  ;; The argument is a string of any kind.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (handler-case
      (with-open-stream
          (in (if (string= file "-")
                  (sb-sys:make-fd-stream 0 :external-format :latin-1)
                  (open (%pathname file) :external-format :latin-1)))
        (let ((buffer (make-string 65536)))
          (with-output-to-string (s)
            (loop for n = (read-sequence buffer in)
                  while (plusp n)
                  do (write-string buffer s :end n)))))
    (error ()
      (usage-failure "~a: cannot read patterns" file))))

(defun %number (value what)
  "The number that the string VALUE writes, or an error about WHAT."
  (let ((n (ignore-errors (parse-integer value))))
    (unless (typep n 'fixnum)
      (usage-failure "~a: invalid ~a" value what))
    (the fixnum n)))

(defun %context (value)
  (let ((n (%number value "context length argument")))
    (when (minusp n)
      (usage-failure "~a: invalid context length argument" value))
    n))

(defun %file-patterns (file)
  "The patterns in FILE, one to a line."
  (let* ((bytes (the (simple-array character (*)) (%file-string file)))
         (end (length bytes)))
    (cond ((zerop end) nil)
          (t (when (char= (char bytes (1- end)) #\Newline)
               (decf end))
             (split-string (subseq bytes 0 end) #\Newline t)))))

(defun %add-patterns (config patterns)
  (setf (config-patterns config) (append (config-patterns config) patterns)
        (config-patterns-given config) t))

(defun %add-filter (config include glob)
  (setf (config-filters config)
        (append (config-filters config)
                (list (cons include (%compile-glob glob))))))

(defun %add-dir-filter (config glob)
  ;; The argument is a string of any kind.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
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
  ;; The argument is a string of any kind.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (cond ((string= value "binary") :binary)
        ((string= value "text") :text)
        ((string= value "without-match") :without-match)
        (t (usage-failure "unknown binary-files type"))))

(defun %exclude-from (config file)
  "Add an --exclude for each line of FILE."
  ;; The argument is a string of any kind.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (unless (or (string= file "-") (probe-file (%pathname file)))
    (usage-failure "~a: No such file or directory" file))
  (dolist (line (split-string (%file-string file) #\Newline t))
    (let ((glob (string-right-trim '(#\Space #\Tab #\Return) line)))
      (when (plusp (length glob))
        (%add-filter config nil glob)))))

(defun %directories (config value)
  "Take in --directories=VALUE."
  ;; The argument is a string of any kind.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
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
  ;; The argument is a string of any kind.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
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
    (#\z (setf (config-null-data config) t))
    (#\T (setf (config-initial-tab config) t))
    (#\d (%directories config value))
    (#\D (setf (config-devices config) (%devices value)))
    (:no-ignore-case (setf (config-case-fold config) nil))
    (:binary-files (setf (config-text config) (%binary-files value)))
    (:line-buffered (setf (config-line-buffered config) t))
    ;; Linux has no carriage returns to keep
    (#\U nil)))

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
     (let ((old (or (config-digits config) 0)))
       (declare (type (integer 0 #.most-positive-fixnum) old))
       (setf (config-digits config)
             (if (> old (floor most-positive-fixnum 10))
                 most-positive-fixnum
                 (min most-positive-fixnum
                      (+ (* 10 old) (the (integer 0 9) (digit-char-p key))))))))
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
    (#\e (%add-patterns config (split-string value #\Newline t)))
    (#\f (%add-patterns config (%file-patterns value)))
    ((#\i #\y) (setf (config-case-fold config) t))
    (#\v (setf (config-invert config) t))
    (#\c (setf (config-count-only config) t))
    (#\n (setf (config-line-numbers config) t))
    (#\H (setf (config-names config) :always))
    (#\h (setf (config-names config) :never))
    ((:help :version) (setf (config-action config) key))
    (t (%apply-output-option config key value))))

;;; options.cl ends here
