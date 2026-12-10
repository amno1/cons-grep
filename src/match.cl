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

(defstruct (matcher (:copier nil)
                    (:constructor %make-matcher))
  "The regexps and options of a search, and its state in the current file."
  (regexps nil :type list)
  (registers nil :type list)
  (invert nil :type boolean)
  ;; the one regexp is a string, so finding it is the match
  (plain nil :type boolean)
  (line-numbers nil :type boolean)
  (byte-offsets nil :type boolean)
  ;; no lines are written, only counted
  (quiet nil :type boolean)
  (max-count most-positive-fixnum :type fixnum)
  ;; lines written before and after a selected one, if CONTEXT
  (context nil :type boolean)
  (before 0 :type fixnum)
  (after 0 :type fixnum)
  ;; what a NUL byte means
  (text :binary :type (member :binary :text :without-match))
  ;; written before each line, or nil
  (name nil :type (or null string))
  (line 1 :type fixnum)
  (selected 0 :type fixnum)
  (binary nil :type boolean)
  ;; offsets in the file: of the buffer, and past the last line written
  (base 0 :type fixnum)
  (printed -1 :type fixnum)
  ;; lines of trailing context still to write
  (pending 0 :type fixnum)
  ;; no more lines are to be selected
  (done nil :type boolean)
  ;; some file has had a group of context written
  (grouped nil :type boolean))

(defun make-matcher (patterns &key (dialect :bre) case-fold (utf8 t) invert
                                   line-numbers byte-offsets quiet max-count
                                   before after (text :binary))
  "Return a matcher that selects lines matching any of the strings PATTERNS."
  (let ((regexps (mapcar (lambda (pattern)
                           (compile-regexp pattern :dialect dialect
                                                   :case-fold case-fold
                                                   :utf8 utf8))
                         patterns)))
    (%make-matcher :regexps regexps
                   :registers (mapcar #'make-regexp-registers regexps)
                   :invert (and invert t)
                   :plain (and regexps (null (rest regexps))
                               (plain-string-p (first regexps)))
                   :quiet (and quiet t)
                   :line-numbers (and line-numbers t)
                   :byte-offsets (and byte-offsets t)
                   :max-count (or max-count most-positive-fixnum)
                   :context (and (or before after) t)
                   :before (or before 0)
                   :after (or after 0)
                   :text text)))

(defun %line-matches-p (matcher sap start end)
  (loop for regexp in (matcher-regexps matcher)
        for registers in (matcher-registers matcher)
          thereis (search-sap regexp sap start end start end end registers)))

(defun %muted-p (matcher)
  "True if no line of the file is to be written."
  (or (matcher-quiet matcher)
      (and (matcher-binary matcher) (eq (matcher-text matcher) :binary))))

(defun %write-line (matcher out sap start end number separator)
  "Write the line SAP[START..END), numbered NUMBER, with SEPARATOR after the
fields before it."
  (declare (type fixnum start end number)
           (type (unsigned-byte 8) separator))
  (let ((name (matcher-name matcher)))
    (when name
      (output-string out name)
      (output-byte out separator)))
  (when (matcher-line-numbers matcher)
    (output-decimal out number)
    (output-byte out separator))
  (when (matcher-byte-offsets matcher)
    (output-decimal out (+ (matcher-base matcher) start))
    (output-byte out separator))
  (output-bytes out sap start end)
  (output-byte out +newline+)
  (setf (matcher-printed matcher) (+ (matcher-base matcher) end 1)))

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
               (/= (+ (matcher-base matcher) from) (matcher-printed matcher)))
      (output-string out "--")
      (output-byte out +newline+))
    (setf (matcher-grouped matcher) t)
    (loop for number of-type fixnum downfrom (1- (matcher-line matcher))
            to (- (matcher-line matcher) count)
          for end = (simd-find-u8-sap-forward sap from start +newline+)
          do (%write-line matcher out sap from end
                          (- (matcher-line matcher) count
                             (- number (1- (matcher-line matcher))))
                          (char-code #\-))
             (setf from (1+ end)))))

(defun %select (matcher out sap start end)
  "Count the line SAP[START..END) as selected, and write it if asked to."
  (declare (type fixnum start end))
  (when (>= (incf (matcher-selected matcher)) (matcher-max-count matcher))
    (setf (matcher-done matcher) t))
  (unless (%muted-p matcher)
    (when (matcher-context matcher)
      (%write-before matcher out sap start))
    (%write-line matcher out sap start end (matcher-line matcher)
                 (char-code #\:))
    (setf (matcher-pending matcher) (matcher-after matcher))))

(defun %trailing (matcher out sap start end)
  "Write the line SAP[START..END) if it is context after a selected one."
  (declare (type fixnum start end))
  (when (plusp (matcher-pending matcher))
    (decf (matcher-pending matcher))
    (unless (%muted-p matcher)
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

(defun %selects-p (matcher sap pos stop only hit)
  "True if the line SAP[POS..STOP) is to be selected.  ONLY is the regexp
whose string is next at HIT, or nil."
  (declare (type fixnum pos stop hit))
  (let ((found (cond ((and only (>= hit stop)) nil)
                     ((and only (matcher-plain matcher)) t)
                     (t (%line-matches-p matcher sap pos stop)))))
    (if (matcher-invert matcher) (not found) found)))

(defun %count-lines (matcher sap start end)
  "Pass over the lines in SAP[START..END), if they are numbered."
  (when (matcher-line-numbers matcher)
    (incf (matcher-line matcher)
          (simd-count-u8-sap sap start end +newline+))))

(defun %scan-lines (matcher out sap start end)
  "Match the lines of SAP[START..END), the last of which may lack its newline."
  (declare (type sb-sys:system-area-pointer sap)
           (type fixnum start end))
  (let* ((regexps (matcher-regexps matcher))
         ;; With one regexp, lines without its string need no matching.
         (only (and regexps (null (rest regexps)) (first regexps)))
         (pos start)
         (hit -1))
    (declare (type fixnum pos hit))
    (loop while (< pos end)
          do (when (and (matcher-done matcher)
                        (zerop (matcher-pending matcher)))
               (return))
             (when (and only (< hit pos))
               (setf hit (or (required-string-position only sap pos end) -1))
               (when (< hit 0)
                 (setf only nil)))
             (when (and only (not (matcher-invert matcher)) (> hit pos)
                        (zerop (matcher-pending matcher)))
               (setf pos (%skip-to matcher sap pos hit))
               (when (= hit end)
                 ;; the rest of the lines hold no match
                 (%count-lines matcher sap pos end)
                 (return)))
             (let* ((newline (simd-find-u8-sap-forward sap pos end +newline+))
                    (stop (if (< newline 0) end newline)))
               (declare (type fixnum newline stop))
               (if (and (not (matcher-done matcher))
                        (%selects-p matcher sap pos stop only hit))
                   (%select matcher out sap pos stop)
                   (%trailing matcher out sap pos stop))
               (incf (matcher-line matcher))
               (setf pos (1+ stop))))))

;;; match.cl ends here
