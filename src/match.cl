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
  (count-only nil :type boolean)
  (line-numbers nil :type boolean)
  ;; written before each line, or nil
  (name nil :type (or null string))
  (line 1 :type fixnum)
  (selected 0 :type fixnum)
  (binary nil :type boolean))

(defun make-matcher (patterns &key (dialect :bre) case-fold (utf8 t) invert
                                   count-only line-numbers)
  "Return a matcher that selects lines matching any of the strings PATTERNS."
  (let ((regexps (mapcar (lambda (pattern)
                           (compile-regexp pattern :dialect dialect
                                                   :case-fold case-fold
                                                   :utf8 utf8))
                         patterns)))
    (%make-matcher :regexps regexps
                   :registers (mapcar #'make-regexp-registers regexps)
                   :invert (and invert t)
                   :plain (and (null (rest regexps))
                               (plain-string-p (first regexps)))
                   :count-only (and count-only t)
                   :line-numbers (and line-numbers t))))

(defun %line-matches-p (matcher sap start end)
  (loop for regexp in (matcher-regexps matcher)
        for registers in (matcher-registers matcher)
          thereis (search-sap regexp sap start end start end end registers)))

(defun %select (matcher out sap start end)
  "Count the line SAP[START..END) as selected, and write it if asked to."
  (declare (type fixnum start end))
  (incf (matcher-selected matcher))
  (unless (or (matcher-count-only matcher) (matcher-binary matcher))
    (let ((name (matcher-name matcher)))
      (when name
        (output-string out name)
        (output-byte out (char-code #\:))))
    (when (matcher-line-numbers matcher)
      (output-decimal out (matcher-line matcher))
      (output-byte out (char-code #\:)))
    (output-bytes out sap start end)
    (output-byte out +newline+)))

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

(defun %scan-lines (matcher out sap end)
  "Match the lines of SAP[0..END), the last of which may lack its newline."
  (declare (type sb-sys:system-area-pointer sap)
           (type fixnum end))
  (let* ((regexps (matcher-regexps matcher))
         ;; With one regexp, lines without its string need no matching.
         (only (and (null (rest regexps)) (first regexps)))
         (pos 0)
         (hit -1))
    (declare (type fixnum pos hit))
    (loop while (< pos end)
          do (when (and only (< hit pos))
               (setf hit (or (required-string-position only sap pos end) -1))
               (when (< hit 0)
                 (setf only nil)))
             (when (and only (not (matcher-invert matcher)) (> hit pos))
               (setf pos (%skip-to matcher sap pos hit))
               (when (= hit end)
                 ;; the rest of the lines hold no match
                 (when (matcher-line-numbers matcher)
                   (incf (matcher-line matcher)
                         (simd-count-u8-sap sap pos end +newline+)))
                 (return)))
             (let* ((newline (simd-find-u8-sap-forward sap pos end +newline+))
                    (stop (if (< newline 0) end newline))
                    (found (cond ((and only (>= hit stop)) nil)
                                 ((and only (matcher-plain matcher)) t)
                                 (t (%line-matches-p matcher sap pos stop)))))
               (declare (type fixnum newline stop))
               (when (if (matcher-invert matcher) (not found) found)
                 (%select matcher out sap pos stop))
               (incf (matcher-line matcher))
               (setf pos (1+ stop))))))

;;; match.cl ends here
