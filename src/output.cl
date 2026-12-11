;;; output.cl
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

;;; The bytes that are to be written, and the constants all files use.

;;; Code:

(in-package :grep.api)

(declaim (optimize (speed 3) (safety 1)))

(defconstant +newline+ 10)
(defconstant +buffer-size+ (* 128 1024))

;;; Output

(defstruct (output (:copier nil))
  "Bytes waiting to be written to the descriptor FD, or kept if FD is -1."
  (fd 1 :type fixnum)
  (buffer (make-array +buffer-size+ :element-type '(unsigned-byte 8))
   :type ub8-vector)
  (fill 0 :type fixnum))

(defun %write-all (fd sap n)
  (let ((err (full-write fd sap n)))
    (when err
      (error "write error: ~a" (strerror err)))))

(defun output-send (out fd)
  "Write what OUT holds to FD."
  (let ((buffer (output-buffer out)))
    (sb-sys:with-pinned-objects (buffer)
      (%write-all fd (sb-sys:vector-sap buffer) (output-fill out))))
  (setf (output-fill out) 0))

(defun output-flush (out)
  "Write what OUT holds, unless it is one that keeps it."
  (when (>= (output-fd out) 0)
    (output-send out (output-fd out))))

(defun output-size (out)
  "How many bytes OUT has room for."
  (length (output-buffer out)))

(defun %make-room (out n)
  "Make room in OUT for N more bytes, by writing it out or by growing it."
  (declare (type fixnum n))
  (cond ((>= (output-fd out) 0)
         (output-flush out))
        (t
         (let ((buffer (output-buffer out)))
           (setf (output-buffer out)
                 (replace (make-array (max (* 2 (length buffer))
                                           (+ (output-fill out) n))
                                      :element-type '(unsigned-byte 8))
                          buffer :end2 (output-fill out)))))))

(defun output-bytes (out sap start end)
  "Add SAP[START..END) to OUT."
  (declare (type sb-sys:system-area-pointer sap)
           (type fixnum start end))
  (let ((n (- end start)))
    (when (> n (- (length (output-buffer out)) (output-fill out)))
      (%make-room out n))
    (if (> n (length (output-buffer out)))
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
  (when (= (output-fill out) (length (output-buffer out)))
    (%make-room out 1))
  (setf (aref (output-buffer out) (output-fill out)) byte)
  (incf (output-fill out)))

(defmacro %put-chars (buffer fill string type)
  "Store a byte for each character of STRING, which is of TYPE, in BUFFER
from FILL on."
  `(let ((chars ,string))
     (declare (type ,type chars))
     (loop for i fixnum below (length chars)
           for at fixnum from ,fill
           do (setf (aref ,buffer at)
                    (logand (char-code (char chars i)) 255)))))

(defun output-string (out string)
  "Add STRING, one byte for each character, to OUT."
  (declare (type string string))
  (let ((n (length string)))
    (when (> n (- (length (output-buffer out)) (output-fill out)))
      (%make-room out n))
    (let ((buffer (output-buffer out))
          (fill (output-fill out)))
      (cond ((> n (- (length buffer) fill))
             ;; longer than the whole buffer
             (loop for c across string
                   do (output-byte out (logand (char-code c) 255))))
            (t
             (typecase string
               ((simple-array character (*))
                (%put-chars buffer fill string (simple-array character (*))))
               (simple-base-string
                (%put-chars buffer fill string simple-base-string))
               (t (%put-chars buffer fill string string)))
             (setf (output-fill out) (+ fill n)))))))

(defun output-decimal (out n)
  "Add the digits of the positive number N to OUT."
  (declare (type (and fixnum unsigned-byte) n))
  (when (>= n 10)
    (output-decimal out (floor n 10)))
  (output-byte out (+ (char-code #\0) (mod n 10))))

(defun output-number (out n width)
  "Add the digits of N to OUT, after the spaces that make them WIDTH bytes."
  (declare (type (and fixnum unsigned-byte) n width))
  (loop repeat (- width (loop for rest fixnum = (floor n 10)
                                then (floor rest 10)
                              count t
                              until (zerop rest)))
        do (output-byte out 32))
  (output-decimal out n))

;;; output.cl ends here
