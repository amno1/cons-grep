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

;;; The bytes that are to be written.

;;; Code:

(in-package :grep.api)

(declaim (optimize (speed 3) (safety 1)))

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
  ;; a SAP is boxed for the call, once for each write
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (let ((buffer (output-buffer out)))
    (sb-sys:with-pinned-objects (buffer)
      (%write-all fd (sb-sys:vector-sap buffer) (output-fill out))))
  (setf (output-fill out) 0))

(declaim (inline output-flush))
(defun output-flush (out)
  "Write what OUT holds, unless it is one that keeps it."
  (when (>= (output-fd out) 0)
    (output-send out (output-fd out))))

(declaim (inline output-size))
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

(declaim (inline %copy-small))
(defun %copy-small (buffer at sap n)
  "Copy the N bytes at SAP to BUFFER from AT, where N is at most 64."
  (declare (type ub8-vector buffer)
           (type sb-sys:system-area-pointer sap)
           (type fixnum at)
           (type (integer 0 64) n)
           (optimize (safety 0)))
  (sb-sys:with-pinned-objects (buffer)
    (let ((to (sb-sys:sap+ (sb-sys:vector-sap buffer) at))
          (i 0))
      (declare (type (integer 0 64) i))
      (loop while (<= (+ i 8) n)
            do (setf (sb-sys:sap-ref-64 to i) (sb-sys:sap-ref-64 sap i))
               (incf i 8))
      (loop while (< i n)
            do (setf (sb-sys:sap-ref-8 to i) (sb-sys:sap-ref-8 sap i))
               (incf i)))))

(defun output-bytes (out sap start end)
  "Add SAP[START..END) to OUT."
  (declare (type sb-sys:system-area-pointer sap)
           (type fixnum start end)
           ;; a SAP is boxed to write what the buffer cannot hold
           (sb-ext:muffle-conditions sb-ext:compiler-note))
  (let ((n (the fixnum (- end start))))
    (when (> n (- (length (output-buffer out)) (output-fill out)))
      (%make-room out n))
    (if (> n (length (output-buffer out)))
        (%write-all (output-fd out) (sb-sys:sap+ sap start) n)
        (let ((buffer (output-buffer out)))
          (if (<= n 64)
              (%copy-small buffer (output-fill out) (sb-sys:sap+ sap start) n)
              (sb-sys:with-pinned-objects (buffer)
                (sb-alien:alien-funcall
                 (sb-alien:extern-alien "memcpy"
                                        (function sb-alien:void
                                                  sb-sys:system-area-pointer
                                                  sb-sys:system-area-pointer
                                                  sb-alien:unsigned-long))
                 (sb-sys:sap+ (sb-sys:vector-sap buffer) (output-fill out))
                 (sb-sys:sap+ sap start)
                 n)))
          (incf (output-fill out) n)))))

(defun string-bytes (string)
  "The codes of the characters of STRING, as bytes."
  (declare (type string string))
  (let* ((chars (coerce string 'simple-string))
         (bytes (make-array (length chars) :element-type '(unsigned-byte 8))))
    (declare (type simple-string chars))
    (dotimes (i (length chars) bytes)
      (setf (aref bytes i) (logand (char-code (char chars i)) 255)))))

(defun output-vector (out vector)
  "Add the bytes of VECTOR to OUT."
  (declare (type ub8-vector vector)
           ;; a SAP is boxed for the call
           (sb-ext:muffle-conditions sb-ext:compiler-note))
  (sb-sys:with-pinned-objects (vector)
    (output-bytes out (sb-sys:vector-sap vector) 0 (length vector))))

(declaim (inline output-byte))
(defun output-byte (out byte)
  "Add BYTE to OUT."
  (when (= (output-fill out) (length (output-buffer out)))
    (%make-room out 1))
  (setf (aref (output-buffer out) (output-fill out)) byte)
  (incf (output-fill out)))

(defmacro %put-chars (out chars type)
  "Add to OUT a byte for each character of CHARS, which is of TYPE."
  `(let* ((to ,out)
          (from ,chars)
          (buffer (output-buffer to))
          (fill (output-fill to)))
     (declare (type ,type from))
     (cond ((<= (length from) (- (length buffer) fill))
            (loop for i fixnum below (length from)
                  for at fixnum from fill
                  do (setf (aref buffer at)
                           (logand (char-code (char from i)) 255)))
            (setf (output-fill to) (+ fill (length from))))
           ;; longer than the whole buffer
           (t (loop for i fixnum below (length from)
                    do (output-byte to (logand (char-code (char from i))
                                               255)))))))

(defun output-string (out string)
  "Add STRING, one byte for each character, to OUT."
  (declare (type string string))
  (let ((chars (if (typep string 'simple-string)
                   string
                   (coerce string 'simple-string))))
    (declare (type simple-string chars))
    (when (> (length chars)
             (- (length (output-buffer out)) (output-fill out)))
      (%make-room out (length chars)))
    (typecase chars
      ((simple-array character (*))
       (%put-chars out chars (simple-array character (*))))
      (simple-base-string
       (%put-chars out chars simple-base-string)))))

(defun output-decimal (out n)
  "Add the digits of the positive number N to OUT."
  (declare (type (and fixnum unsigned-byte) n))
  (let ((digits (loop for rest fixnum = (floor n 10) then (floor rest 10)
                      count t
                      until (zerop rest))))
    (declare (type (integer 1 20) digits))
    (when (> digits (- (length (output-buffer out)) (output-fill out)))
      (%make-room out digits))
    (let ((buffer (output-buffer out))
          (at (+ (output-fill out) digits)))
      (declare (type fixnum at))
      (setf (output-fill out) at)
      (loop for rest fixnum = n then (floor rest 10)
            do (decf at)
               (setf (aref buffer at) (+ (char-code #\0) (mod rest 10)))
            until (< rest 10)))))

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
