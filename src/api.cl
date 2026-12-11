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
           (type fixnum start fill))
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
        (values (- end keep) (- fill keep))))))

(defun %take-in (matcher buffer fill n)
  "Look for NUL bytes in the N bytes just read into BUFFER at FILL.

Done before lines are looked for, so that a binary file with no newlines is
not collected into one line."
  (declare (type ub8-vector buffer)
           (type fixnum fill n))
  (sb-sys:with-pinned-objects (buffer)
    (%check-nul matcher (sb-sys:vector-sap buffer) fill (+ fill n))))

(defun %start-file (matcher name)
  "Make MATCHER ready for a new file, called NAME in what is written."
  (setf (matcher-name matcher) name
        (matcher-line matcher) 1
        (matcher-selected matcher) 0
        (matcher-binary matcher) nil
        (matcher-base matcher) 0
        (matcher-printed matcher) -1
        (matcher-pending matcher) 0
        (matcher-done matcher) (zerop (matcher-max-count matcher))))

(defun %splittable-p (matcher)
  "True if the blocks of a file can be searched apart."
  (and (not (matcher-context matcher))
       (= (matcher-max-count matcher) most-positive-fixnum)
       (not (eq (matcher-text matcher) :without-match))))

(defun large-file-p (matcher fd)
  "True if FD is a file that several threads should search."
  (and (%splittable-p matcher) (%large-file-size fd) t))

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
  (let ((most (with-fd-status (status fd)
                (and (= (logand (st-mode status) #o170000) #o100000)
                     (st-size status)))))
    (cond ((not most) (setf most most-positive-fixnum)
                      (length (princ-to-string (1- (expt 2 63)))))
          (t (when (matcher-line-numbers matcher)
               (incf most))
             (length (princ-to-string most))))))

(defun grep-fd (matcher out fd &optional name (threads 1))
  "Select the lines read from FD, writing them to OUT with NAME before each.

THREADS is how many may search a large regular file.  Return the number of
lines selected, and true if the data held a NUL byte."
  (%start-file matcher name)
  (when (matcher-initial-tab matcher)
    (setf (matcher-width matcher) (%number-width matcher fd)))
  (let ((size (and (> threads 1) (%splittable-p matcher)
                   (%large-file-size fd))))
    (if size
        (%grep-parallel matcher out fd size threads)
        (%grep-stream matcher out fd)))
  (values (matcher-selected matcher) (matcher-binary matcher)))

;;; api.cl ends here
