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
  (fill 0 :type fixnum)
  ;; the byte that ends a line.  If it is NUL, the lines are given with NUL
  ;; and newline swapped, and are swapped back as they are added.
  (eol 10 :type (unsigned-byte 8))
  ;; each line is written as soon as it is added
  (line-buffered nil :type boolean))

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
(defun %copy-small (to from n)
  "Copy N bytes from FROM to TO, where N is at most 256."
  (declare (type sb-sys:system-area-pointer to from)
           (type (integer 0 256) n)
           (optimize (safety 0)))
  (let ((i 0))
    (declare (type (integer 0 256) i))
    (loop while (<= (+ i 8) n)
          do (setf (sb-sys:sap-ref-64 to i) (sb-sys:sap-ref-64 from i))
             (incf i 8))
    (when (<= (+ i 4) n)
      (setf (sb-sys:sap-ref-32 to i) (sb-sys:sap-ref-32 from i))
      (incf i 4))
    (loop while (< i n)
          do (setf (sb-sys:sap-ref-8 to i) (sb-sys:sap-ref-8 from i))
             (incf i))))

(declaim (inline %copy-large))
(defun %copy-large (to from n)
  "Copy N bytes from FROM to TO."
  (declare (type sb-sys:system-area-pointer to from)
           (type fixnum n))
  (sb-alien:alien-funcall
   (sb-alien:extern-alien "memcpy"
                          (function sb-alien:void
                                    sb-sys:system-area-pointer
                                    sb-sys:system-area-pointer
                                    sb-alien:unsigned-long))
   to from n))

(defun swap-nul-newline (buffer start end)
  "Swap the NUL bytes and the newlines of BUFFER[START..END)."
  (declare (type ub8-vector buffer)
           (type fixnum start end)
           ;; The SAP is boxed at the full call to the tiered SIMD dispatcher.
           (sb-ext:muffle-conditions sb-ext:compiler-note))
  (when (< start end)
    (sb-sys:with-pinned-objects (buffer)
      (simd-swap-u8-sap (sb-sys:vector-sap buffer) start end 0 10))))

(declaim (ftype function %output-bytes))

(defun output-bytes (out sap start end)
  "Add SAP[START..END) to OUT, with NUL and newline swapped back if OUT ends
its lines with NUL."
  (declare (type sb-sys:system-area-pointer sap)
           (type fixnum start end)
           (sb-ext:muffle-conditions sb-ext:compiler-note))
  (if (zerop (output-eol out))
      (let ((room (length (output-buffer out))))
        (loop for from of-type fixnum from start below end by room
              for to of-type fixnum = (min end (+ from room))
              ;; a piece is at most the buffer, so it ends up at its end
              do (%output-bytes out sap from to)
                 (swap-nul-newline (output-buffer out)
                                   (- (output-fill out) (- to from))
                                   (output-fill out))))
      (%output-bytes out sap start end)))

(defun %output-bytes (out sap start end)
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
        (let ((buffer (output-buffer out))
              (fill (output-fill out)))
          (sb-sys:with-pinned-objects (buffer)
            (let ((to (sb-sys:sap+ (sb-sys:vector-sap buffer) fill))
                  (from (sb-sys:sap+ sap start)))
              (if (<= n 256)
                  (%copy-small to from n)
                  (%copy-large to from n))))
          (setf (output-fill out) (the fixnum (+ fill n)))))))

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
           ;; a SAP is boxed to write what the buffer cannot hold
           (sb-ext:muffle-conditions sb-ext:compiler-note))
  (let ((n (length vector)))
    (when (> n (- (length (output-buffer out)) (output-fill out)))
      (%make-room out n))
    (if (> n (length (output-buffer out)))
        (sb-sys:with-pinned-objects (vector)
          (%write-all (output-fd out) (sb-sys:vector-sap vector) n))
        (let ((buffer (output-buffer out))
              (fill (output-fill out)))
          (if (<= n 256)
              (sb-sys:with-pinned-objects (buffer vector)
                (%copy-small (sb-sys:sap+ (sb-sys:vector-sap buffer) fill)
                             (sb-sys:vector-sap vector)
                             n))
              (replace buffer vector :start1 fill :end1 (+ fill n)))
          (setf (output-fill out) (the fixnum (+ fill n)))))))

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

(declaim (inline %decimal-length))
(defun %decimal-length (n)
  "The number of decimal digits in N."
  (declare (type (and fixnum unsigned-byte) n))
  (cond ((< n 10) 1)
        ((< n 100) 2)
        ((< n 1000) 3)
        ((< n 10000) 4)
        ((< n 100000) 5)
        ((< n 1000000) 6)
        (t (loop for rest fixnum = (floor n 1000000) then (floor rest 10)
                 for count of-type (integer 7 20) from 7
                 until (< rest 10)
                 finally (return count)))))

(declaim (inline %put-decimal))
(defun %put-decimal (buffer end n)
  "Write the digits of N into BUFFER, so that the last is before END."
  (declare (type ub8-vector buffer)
           (type fixnum end)
           (type (and fixnum unsigned-byte) n)
           (optimize (safety 0)))
  (let ((at end)
        (rest n))
    (declare (type fixnum at)
             (type (and fixnum unsigned-byte) rest))
    (loop (multiple-value-bind (q r) (truncate rest 10)
            (decf at)
            (setf (aref buffer at) (+ (char-code #\0) r))
            (when (zerop q)
              (return))
            (setf rest q)))))

(defun output-decimal (out n)
  "Add the digits of the positive number N to OUT."
  (declare (type (and fixnum unsigned-byte) n))
  (let ((digits (%decimal-length n)))
    (declare (type (integer 1 20) digits))
    (when (> digits (- (length (output-buffer out)) (output-fill out)))
      (%make-room out digits))
    (let* ((buffer (output-buffer out))
           (at (the fixnum (+ (output-fill out) digits))))
      (declare (type fixnum at))
      (%put-decimal buffer at n)
      (setf (output-fill out) at))))

(defun output-number (out n width)
  "Add the digits of N to OUT, after the spaces that make them WIDTH bytes."
  (declare (type (and fixnum unsigned-byte) n width))
  (let* ((digits (%decimal-length n))
         (pad (if (> width digits) (- width digits) 0))
         (total (the fixnum (+ pad digits))))
    (declare (type (integer 1 20) digits)
             (type fixnum pad total))
    (when (> total (- (length (output-buffer out)) (output-fill out)))
      (%make-room out total))
    (let* ((buffer (output-buffer out))
           (fill (output-fill out))
           (end (the fixnum (+ fill total))))
      (declare (type fixnum fill end))
      (dotimes (i pad)
        (setf (aref buffer (the fixnum (+ fill i))) 32))
      (%put-decimal buffer end n)
      (setf (output-fill out) end))))

(declaim (inline %output-split-line))
(defun %output-split-line (out name separator number sap start end)
  "Add the line SAP[START..END) to OUT piece by piece, as it is too long for
the buffer to hold at once.  The arguments are those of OUTPUT-PLAIN-LINE."
  (declare (type output out)
           (type (or null ub8-vector) name)
           (type (unsigned-byte 8) separator)
           (type (or null (and fixnum unsigned-byte)) number)
           (type sb-sys:system-area-pointer sap)
           (type fixnum start end)
           ;; a SAP is boxed to write what the buffer cannot hold
           (sb-ext:muffle-conditions sb-ext:compiler-note))
  (when name
    (output-vector out name)
    (output-byte out separator))
  (when number
    (output-decimal out number)
    (output-byte out separator))
  (output-bytes out sap start end)
  (output-byte out (output-eol out)))

(declaim (inline %put-name))
(defun %put-name (buffer at name name-size separator)
  "Write the bytes of NAME into BUFFER at AT, then the byte SEPARATOR.
NAME-SIZE is the length of NAME.  The result is the position after them."
  (declare (type ub8-vector buffer name)
           (type fixnum at name-size)
           (type (unsigned-byte 8) separator))
  (sb-sys:with-pinned-objects (buffer name)
    (if (<= name-size 256)
        (%copy-small (sb-sys:sap+ (sb-sys:vector-sap buffer) at)
                     (sb-sys:vector-sap name)
                     name-size)
        (replace buffer name :start1 at :end1 (+ at name-size))))
  (incf at name-size)
  (setf (aref buffer at) separator)
  (1+ at))

(declaim (inline %put-number))
(defun %put-number (buffer at number digits separator)
  "Write the DIGITS digits of NUMBER into BUFFER at AT, then the byte
SEPARATOR.  The result is the position after them."
  (declare (type ub8-vector buffer)
           (type fixnum at)
           (type (and fixnum unsigned-byte) number)
           (type (integer 0 20) digits)
           (type (unsigned-byte 8) separator))
  (incf at digits)
  (%put-decimal buffer at number)
  (setf (aref buffer at) separator)
  (1+ at))

(defun output-plain-line (out name separator number sap start end)
  "Add the line SAP[START..END) to OUT, with a newline after it.  NAME, a
vector of bytes, or nil, and NUMBER, or nil, come before it, each followed by
the byte SEPARATOR."
  (declare (type output out)
           (type (or null ub8-vector) name)
           (type (unsigned-byte 8) separator)
           (type (or null (and fixnum unsigned-byte)) number)
           (type sb-sys:system-area-pointer sap)
           (type fixnum start end)
           ;; a SAP is boxed to write what the buffer cannot hold
           (sb-ext:muffle-conditions sb-ext:compiler-note))
  (let* ((size (the fixnum (- end start)))
         (name-size (if name (length (the ub8-vector name)) 0))
         (digits (if number (%decimal-length number) 0))
         (total (the fixnum (+ size 1
                               (if name (1+ name-size) 0)
                               (if number (1+ digits) 0)))))
    (declare (type fixnum size name-size total)
             (type (integer 0 20) digits))
    (when (> total (- (length (output-buffer out)) (output-fill out)))
      (%make-room out total))
    (if (> total (length (output-buffer out)))
        (%output-split-line out name separator number sap start end)
        (let ((buffer (output-buffer out))
              (at (output-fill out)))
          (declare (type fixnum at))
          (when name
            (setf at (%put-name buffer at name name-size separator)))
          (when number
            (setf at (%put-number buffer at number digits separator)))
          (sb-sys:with-pinned-objects (buffer)
            (let ((to (sb-sys:vector-sap buffer))
                  (from (sb-sys:sap+ sap start)))
              (if (<= size 256)
                  (%copy-small (sb-sys:sap+ to at) from size)
                  (%copy-large (sb-sys:sap+ to at) from size))))
          (incf at size)
          (when (zerop (output-eol out))
            (swap-nul-newline buffer (- at size) at))
          (setf (aref buffer at) (output-eol out))
          (setf (output-fill out) (the fixnum (1+ at)))))))

;;; output.cl ends here
