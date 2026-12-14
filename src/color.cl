;;; color.cl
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

;;; The colors of --color, as GREP_COLORS gives them, and writing in them.

;;; Code:

(in-package :grep.api)

(declaim (optimize (speed 3) (safety 1)))

(defstruct (colors (:copier nil))
  "The parameters of an SGR sequence for each part of a line, or empty."
  ;; matches in selected and in context lines
  (ms "01;31" :type simple-string)
  (mc "01;31" :type simple-string)
  ;; selected and context lines
  (sl "" :type simple-string)
  (cx "" :type simple-string)
  ;; file name, line number, byte offset and separators
  (fn "35" :type simple-string)
  (ln "32" :type simple-string)
  (bn "32" :type simple-string)
  (se "36" :type simple-string)
  ;; sl and cx change places with -v
  (rv nil :type boolean)
  ;; the rest of the line is not erased
  (ne nil :type boolean))

(defun %set-color (colors name value)
  "Take in the entry NAME of GREP_COLORS, whose VALUE may be nil."
  (declare (type (simple-array character (*)) name)
           (type (or null (simple-array character (*))) value))
  (cond ((string= name "rv") (setf (colors-rv colors) t))
        ((string= name "ne") (setf (colors-ne colors) t))
        ((null value))
        ((string= name "mt")
         (setf (colors-ms colors) value
               (colors-mc colors) value))
        ((string= name "ms") (setf (colors-ms colors) value))
        ((string= name "mc") (setf (colors-mc colors) value))
        ((string= name "sl") (setf (colors-sl colors) value))
        ((string= name "cx") (setf (colors-cx colors) value))
        ((string= name "fn") (setf (colors-fn colors) value))
        ((string= name "ln") (setf (colors-ln colors) value))
        ((string= name "bn") (setf (colors-bn colors) value))
        ((string= name "se") (setf (colors-se colors) value))))

(defun %sgr-value-p (value)
  (declare (type simple-string value))
  (every (lambda (c) (or (digit-char-p c) (char= c #\;))) value))

(defun parse-colors (spec)
  "The colors that SPEC, the value of GREP_COLORS or nil, asks for.

An entry that is not well formed ends the reading, as in GNU grep."
  ;; SPEC is a string of any kind.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (let ((colors (make-colors))
        (spec (coerce (the (or null string) (or spec ""))
                      '(simple-array character (*)))))
    (loop for start = 0 then (1+ end)
          for end = (position #\: spec :start start)
          for entry = (subseq spec start end)
          for equals = (position #\= entry)
          for value = (and equals (subseq entry (1+ equals)))
          do (when (and equals (or (eql equals 0) (not (%sgr-value-p value))))
               (return))
             (%set-color colors (subseq entry 0 equals) value)
          while end)
    colors))

(defun %sgr (out colors params)
  "Write the SGR sequence with PARAMS, which may be empty."
  (declare (type colors colors)
           (type simple-string params))
  (output-byte out 27)
  (output-byte out (char-code #\[))
  (output-string out params)
  (output-byte out (char-code #\m))
  (unless (colors-ne colors)
    (output-byte out 27)
    (output-byte out (char-code #\[))
    (output-byte out (char-code #\K))))

(declaim (inline %sgr-start))
(defun %sgr-start (out colors params)
  "Begin the color PARAMS.  COLORS is nil when nothing is colored."
  (declare (type simple-string params))
  (when (and colors (plusp (length params)))
    (%sgr out colors params)))

(declaim (inline %sgr-stop))
(defun %sgr-stop (out colors params)
  "End the color PARAMS."
  (declare (type simple-string params))
  (when (and colors (plusp (length params)))
    (%sgr out colors "")))

(defmacro painted ((out colors part) &body body)
  "Run BODY, which writes to OUT, in the color that PART of COLORS gives."
  (let ((o (gensym "OUT"))
        (c (gensym "COLORS"))
        (params (gensym "PARAMS")))
    `(let* ((,o ,out)
            (,c ,colors)
            (,params (if ,c (,part ,c) "")))
       (%sgr-start ,o ,c ,params)
       ,@body
       (%sgr-stop ,o ,c ,params))))

(defun output-name (out colors name)
  "Write the file name NAME."
  (painted (out colors colors-fn)
    (output-string out name)))

(defun output-separator (out colors byte)
  "Write BYTE, which separates the fields of a line."
  (painted (out colors colors-se)
    (output-byte out byte)))

;;; color.cl ends here
