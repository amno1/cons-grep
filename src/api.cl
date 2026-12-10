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

(defun grep-fd (matcher out fd &optional name (threads 1))
  "Select the lines read from FD, writing them to OUT with NAME before each.

THREADS is how many may search a large regular file.  Return the number of
lines selected, and true if the data held a NUL byte."
  (setf (matcher-name matcher) name
        (matcher-line matcher) 1
        (matcher-selected matcher) 0
        (matcher-binary matcher) nil)
  (let ((size (and (> threads 1) (%large-file-size fd))))
    (when size
      (%grep-parallel matcher out fd size threads)
      (return-from grep-fd
        (values (matcher-selected matcher) (matcher-binary matcher)))))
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
