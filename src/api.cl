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
;;; writes them.  Lines are matched where they were read, as bytes.

;;; Code:

(in-package :grep.api)

(declaim (optimize (speed 3) (safety 1)))

(defconstant +newline+ 10)
(defconstant +buffer-size+ (* 128 1024))

;;; Output

(defstruct (output (:copier nil))
  "Bytes waiting to be written to the descriptor FD."
  (fd 1 :type fixnum)
  (buffer (make-array +buffer-size+ :element-type '(unsigned-byte 8))
   :type ub8-vector)
  (fill 0 :type fixnum))

(defun %write-all (fd sap n)
  (let ((err (full-write fd sap n)))
    (when err
      (error "write error: ~a" (strerror err)))))

(defun output-flush (out)
  "Write what OUT holds."
  (let ((buffer (output-buffer out)))
    (sb-sys:with-pinned-objects (buffer)
      (%write-all (output-fd out) (sb-sys:vector-sap buffer)
                  (output-fill out))))
  (setf (output-fill out) 0))

(defun output-bytes (out sap start end)
  "Add SAP[START..END) to OUT."
  (declare (type sb-sys:system-area-pointer sap)
           (type fixnum start end))
  (let ((n (- end start)))
    (when (> n (- +buffer-size+ (output-fill out)))
      (output-flush out))
    (if (> n +buffer-size+)
        (%write-all (output-fd out) (sb-sys:sap+ sap start) n)
        (let ((buffer (output-buffer out)))
          (sb-sys:with-pinned-objects (buffer)
            (sb-alien:alien-funcall
             (sb-alien:extern-alien "memcpy"
                                    (function sb-alien:void
                                              sb-sys:system-area-pointer
                                              sb-sys:system-area-pointer
                                              sb-alien:unsigned-long))
             (sb-sys:sap+ (sb-sys:vector-sap buffer) (output-fill out))
             (sb-sys:sap+ sap start)
             n))
          (incf (output-fill out) n)))))

(declaim (inline output-byte))
(defun output-byte (out byte)
  "Add BYTE to OUT."
  (when (= (output-fill out) +buffer-size+)
    (output-flush out))
  (setf (aref (output-buffer out) (output-fill out)) byte)
  (incf (output-fill out)))

(defun output-string (out string)
  "Add STRING, one byte for each character, to OUT."
  (loop for c across string
        do (output-byte out (logand (char-code c) 255))))

(defun output-decimal (out n)
  "Add the digits of the positive number N to OUT."
  (declare (type (and fixnum unsigned-byte) n))
  (when (>= n 10)
    (output-decimal out (floor n 10)))
  (output-byte out (+ (char-code #\0) (mod n 10))))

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

;;; Reading

(defun %read-into (fd buffer fill)
  "Read into BUFFER from FILL on.  Return the count, or signal the error."
  (declare (type ub8-vector buffer)
           (type fixnum fd fill))
  (loop
    (let ((n (sb-sys:with-pinned-objects (buffer)
               (%read fd (sb-sys:sap+ (sb-sys:vector-sap buffer) fill)
                      (- (length buffer) fill)))))
      (cond ((>= n 0) (return n))
            ((/= (errno) sb-posix:eintr)
             (error "~a" (strerror (errno))))))))

(defun %consume (matcher out buffer fill eofp)
  "Match the whole lines in the first FILL bytes of BUFFER, all of them at EOFP.
Return the number of bytes left, moved to the front."
  (declare (type ub8-vector buffer)
           (type fixnum fill))
  (sb-sys:with-pinned-objects (buffer)
    (let* ((sap (sb-sys:vector-sap buffer))
           (last (if eofp
                     (1- fill)
                     (simd-find-u8-sap-backward sap 0 fill +newline+)))
           (end (1+ last)))
      (declare (type fixnum last end))
      (when (>= (simd-find-u8-sap-forward sap 0 end 0) 0)
        (setf (matcher-binary matcher) t))
      (%scan-lines matcher out sap end)
      (replace buffer buffer :start2 end :end2 fill)
      (- fill end))))

(defun grep-fd (matcher out fd &optional name)
  "Select the lines read from FD, writing them to OUT with NAME before each.

Return the number selected, and true if the data held a NUL byte."
  (setf (matcher-name matcher) name
        (matcher-line matcher) 1
        (matcher-selected matcher) 0
        (matcher-binary matcher) nil)
  (let ((buffer (make-array +buffer-size+ :element-type '(unsigned-byte 8)))
        (fill 0))
    (declare (type ub8-vector buffer)
             (type fixnum fill))
    (loop
      (when (= fill (length buffer))
        ;; a line longer than the buffer
        (setf buffer (replace (make-array (* 2 fill)
                                          :element-type '(unsigned-byte 8))
                              buffer)))
      (let ((n (%read-into fd buffer fill)))
        (incf fill n)
        (setf fill (%consume matcher out buffer fill (zerop n)))
        (output-flush out)
        (when (zerop n)
          (return))))
    (values (matcher-selected matcher) (matcher-binary matcher))))

;;; api.cl ends here
