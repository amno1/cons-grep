;;; api.cl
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

;;; Selects the lines of a descriptor that match any of some regexps, and
;;; writes them.  Lines are matched where they were read, as bytes.  GREP-STRING
;;; and GREP are the same from Lisp, over a string and over files.

;;; Code:

(in-package :grep.api)

(declaim (optimize (speed 3) (safety 1)))

;;; Reading

(defun %read-into (fd buffer fill)
  "Read into BUFFER from FILL on.  Return the count, or signal the error."
  (declare (type ub8-vector buffer)
           (type fixnum fd fill))
  (loop
    (let ((n (the fixnum
                  (sb-sys:with-pinned-objects (buffer)
                    (%read fd (sb-sys:sap+ (sb-sys:vector-sap buffer) fill)
                           (- (length buffer) fill))))))
      (cond ((>= n 0) (return n))
            ((/= (errno) sb-posix:eintr)
             (error "~a" (strerror (errno))))))))

(defun %check-nul (matcher sap start end)
  "Note a NUL byte in SAP[START..END), which makes the file binary.

In a binary file a NUL ends a line too, as in GNU grep."
  (declare (type sb-sys:system-area-pointer sap)
           (type fixnum start end))
  (when (not (eq (matcher-text matcher) :text))
    (let ((nul (simd-find-u8-sap-forward sap start end 0)))
      (declare (type fixnum nul))
      (when (>= nul 0)
        (setf (matcher-binary matcher) t)
        (if (eq (matcher-text matcher) :without-match)
            (setf (matcher-selected matcher) 0
                  (matcher-done matcher) t)
            (simd-replace-u8-sap sap nul end sap nul 0 +newline+))))))

(defun %consume (matcher out buffer start fill eofp)
  "Match the whole lines of BUFFER from START to FILL, all of them at EOFP.

The lines kept for context, and what is left of a line, are moved to the front.
Return where the next lines will start, and how much of BUFFER is in use."
  (declare (type ub8-vector buffer)
           (type fixnum start fill)
           ;; a SAP is boxed to be passed on, once for each buffer
           (sb-ext:muffle-conditions sb-ext:compiler-note))
  (sb-sys:with-pinned-objects (buffer)
    (let* ((sap (sb-sys:vector-sap buffer))
           (last (if eofp
                     (1- fill)
                     (simd-find-u8-sap-backward sap start fill +newline+)))
           (end (if (< last 0) start (1+ last))))
      (declare (type fixnum last end))
      (%scan-lines matcher out sap start end)
      (let ((keep (if (plusp (matcher-before matcher))
                      (%lines-back matcher sap end (matcher-before matcher))
                      end)))
        (declare (type fixnum keep))
        (replace buffer buffer :start2 keep :end2 fill)
        (incf (matcher-base matcher) keep)
        (values (the fixnum (- end keep)) (the fixnum (- fill keep)))))))

(defun %take-in (matcher buffer fill n)
  "Look for NUL bytes in the N bytes just read into BUFFER at FILL.

Done before lines are looked for, so that a binary file with no newlines is
not collected into one line."
  (declare (type ub8-vector buffer)
           (type fixnum fill n)
           ;; a SAP is boxed to be passed on, once for each read
           (sb-ext:muffle-conditions sb-ext:compiler-note))
  (sb-sys:with-pinned-objects (buffer)
    (%check-nul matcher (sb-sys:vector-sap buffer) fill (+ fill n))))

(defun %start-file (matcher name)
  "Make MATCHER ready for a new file, called NAME in what is written."
  (setf (matcher-name matcher) name
        (matcher-name-bytes matcher) (and name (string-bytes name))
        (matcher-line matcher) 1
        (matcher-selected matcher) 0
        (matcher-binary matcher) nil
        (matcher-base matcher) 0
        (matcher-printed matcher) -1
        (matcher-pending matcher) 0
        (matcher-done matcher) (zerop (matcher-max-count matcher))))

(declaim (inline %splittablep))
(defun %splittablep (matcher)
  "True if the blocks of a file can be searched apart."
  (and (not (matcher-context matcher))
       (= (matcher-max-count matcher) most-positive-fixnum)
       (not (eq (matcher-text matcher) :without-match))))

(defun large-file-p (matcher fd)
  "True if FD is a file that several threads should search."
  (and (%splittablep matcher) (%large-file-size fd) t))

(defun %grep-stream (matcher out fd)
  "Select the lines of FD as they are read."
  (let ((buffer (or (matcher-buffer matcher)
                    (make-array +buffer-size+
                                :element-type '(unsigned-byte 8))))
        (start 0)
        (fill 0))
    (declare (type ub8-vector buffer)
             (type fixnum start fill))
    (setf (matcher-buffer matcher) buffer)
    (loop until (and (matcher-done matcher)
                     (zerop (matcher-pending matcher)))
          do (when (= fill (length buffer))
               ;; a line longer than the buffer
               (setf buffer (replace (make-array
                                      (* 2 fill)
                                      :element-type '(unsigned-byte 8))
                                     buffer)
                     (matcher-buffer matcher) buffer))
             (let ((n (%read-into fd buffer fill)))
               (%take-in matcher buffer fill n)
               (incf fill n)
               (multiple-value-setq (start fill)
                 (%consume matcher out buffer start fill (zerop n)))
               (output-flush out)
               (when (zerop n)
                 (return))))))

(defun %number-width (matcher fd)
  "How wide -T makes the numbers of the file FD: as many digits as its size
has, or as the largest number has if it has no size."
  (let ((size (with-fd-status (status fd)
                (and (mode-type-p (st-mode status) +s-ifreg+)
                     (the (unsigned-byte 60) (st-size status))))))
    (declare (type (or null (unsigned-byte 60)) size))
    (length (princ-to-string (cond ((not size) (1- (expt 2 63)))
                                   ((matcher-line-numbers matcher) (1+ size))
                                   (t size))))))

(defun grep-fd (matcher out fd &optional name (threads 1))
  "Select the lines read from FD, writing them to OUT with NAME before each.

THREADS is how many may search a large regular file.  Return the number of
lines selected, and true if the data held a NUL byte."
  (declare (type fixnum threads))
  (%start-file matcher name)
  (when (matcher-initial-tab matcher)
    (setf (matcher-width matcher) (%number-width matcher fd)))
  (let ((size (and (> threads 1) (%splittablep matcher)
                   (%large-file-size fd))))
    (if size
        (%grep-parallel matcher out fd size threads)
        (%grep-stream matcher out fd)))
  (values (matcher-selected matcher) (matcher-binary matcher)))

;;; From Lisp

(defun %lines (string)
  "The lines of STRING.  A newline at its end does not begin another."
  ;; Public Lisp API: the string is of any kind.
  (declare (type string string)
           (sb-ext:muffle-conditions sb-ext:compiler-note))
  (loop with end of-type fixnum = (length string)
        for start of-type fixnum = 0 then (1+ newline)
        while (< start end)
        for newline of-type fixnum
          = (or (position #\Newline string :start start) end)
        collect (subseq string start newline)))

(defun %pattern-list (pattern)
  "The patterns of PATTERN, a string or a list of them.  Each line of a string
is one of them."
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (loop for string in (if (listp pattern) pattern (list pattern))
        append (or (%lines string) (list ""))))

(defun %api-matcher (pattern &key regexp-extended ignore-case invert word
                                  whole-line fixed line-numbers quiet)
  "A matcher for the keywords of GREP and GREP-STRING."
  (make-matcher (%pattern-list pattern)
                :dialect (if (and regexp-extended (not fixed)) :ere :bre)
                :fixed fixed
                :case-fold ignore-case
                :invert invert
                :word word
                :whole whole-line
                :line-numbers line-numbers
                :quiet quiet
                :text :binary
                :dfa :auto))

(defun %output-text (out)
  "What OUT has kept, as a string, and empty it."
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (prog1 (sb-ext:octets-to-string (output-buffer out)
                                  :end (output-fill out)
                                  :external-format '(:utf-8 :replacement #\?))
    (setf (output-fill out) 0)))

(defun grep-string (pattern string &key regexp-extended ignore-case invert
                                        word whole-line fixed)
  "Return the lines of STRING that match PATTERN, and a list of their numbers.

PATTERN is a regexp, or a list of them of which any may match.  A true
REGEXP-EXTENDED, IGNORE-CASE, INVERT, WORD, WHOLE-LINE or FIXED is as the
option -E, -i, -v, -w, -x or -F of the command."
  (declare (type string string)
           (sb-ext:muffle-conditions sb-ext:compiler-note))
  (let* ((matcher (%api-matcher pattern :regexp-extended regexp-extended
                                        :ignore-case ignore-case
                                        :invert invert :word word
                                        :whole-line whole-line :fixed fixed
                                        :line-numbers t))
         (out (make-output :fd -1))
         (octets (sb-ext:string-to-octets string :external-format :utf-8))
         (buffer (replace (make-array (length octets)
                                      :element-type '(unsigned-byte 8))
                          octets)))
    ;; a string is text, whatever is in it
    (setf (matcher-text matcher) :text)
    (%start-file matcher nil)
    (%consume matcher out buffer 0 (length buffer) t)
    (loop for line in (%lines (%output-text out))
          for colon = (position #\: line)
          collect (subseq line (1+ colon)) into lines
          collect (parse-integer line :end colon) into numbers
          finally (return (values lines numbers)))))

(defun %grep-path (matcher out path name count stream)
  "Search the file at PATH, called NAME in what is written to STREAM, or not
named if NAME is nil.  Return the number of lines selected."
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (with-open-file (in (sb-ext:parse-native-namestring path)
                      :element-type '(unsigned-byte 8))
    (multiple-value-bind (selected binary)
        (grep-fd matcher out (sb-sys:fd-stream-fd in) name)
      (write-string (%output-text out) stream)
      (cond (count (format stream "~@[~a:~]~d~%" name selected))
            ((and binary (plusp selected))
             (format *error-output* "grep: ~a: binary file matches~%" path)))
      selected)))

(defun grep (pattern files &key regexp-extended ignore-case invert word
                                whole-line fixed line-numbers count
                                (stream *standard-output*))
  "Write to STREAM the lines of FILES that match PATTERN, as the command does.
Return true if any line was selected.

FILES is a file name or a list of them; with several, each line begins with
its file's name.  LINE-NUMBERS is as the option -n, and COUNT, which writes
only the number of lines selected, as -c.  The rest is as for GREP-STRING.
A file that cannot be opened is a FILE-ERROR."
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (let ((matcher (%api-matcher pattern :regexp-extended regexp-extended
                                       :ignore-case ignore-case
                                       :invert invert :word word
                                       :whole-line whole-line :fixed fixed
                                       :line-numbers line-numbers
                                       :quiet count))
        (out (make-output :fd -1))
        (paths (if (listp files) files (list files)))
        (any nil))
    (dolist (path paths any)
      (when (plusp (%grep-path matcher out path
                               (and (rest paths) path) count stream))
        (setf any t)))))

;;; api.cl ends here
