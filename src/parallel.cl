;;; parallel.cl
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

;;; A large file is searched in blocks, each by a thread of its own.

;;; Code:

(in-package :grep.api)

(declaim (optimize (speed 3) (safety 1)))

;;; Searching a large file in blocks of whole lines, each a thread's own

(defconstant +parallel-min-size+ (* 4 1024 1024))
(defconstant +block-size+ (* 1024 1024))

(defstruct (part (:copier nil))
  "A block of whole lines of a file, and what is needed to search it."
  (matcher nil :type matcher)
  (out (make-output :fd -1) :type output)
  (buffer (make-array (+ +block-size+ 4096) :element-type '(unsigned-byte 8))
   :type ub8-vector)
  (offset 0 :type fixnum)
  (length 0 :type fixnum)
  (lines 0 :type fixnum))

(defun clone-matcher (matcher)
  "A matcher like MATCHER, for another thread to search with."
  (let ((clone (copy-matcher matcher)))
    (setf (matcher-registers clone)
          (mapcar #'make-regexp-registers (matcher-regexps matcher))
          (matcher-exact-registers clone)
          (mapcar #'make-regexp-registers (matcher-exact matcher))
          (matcher-buffer clone) nil
          (matcher-trial clone) (and (matcher-trial matcher) (%make-trial))
          (matcher-suffix clone) (and (matcher-suffix matcher)
                                      (fork-suffix-check
                                       (matcher-suffix matcher)))
          (matcher-ending clone) (and (matcher-ending matcher)
                                      (fork-line-dfa
                                       (matcher-ending matcher)))
          (matcher-dfa clone) (and (matcher-dfa matcher)
                                   (fork-line-dfa (matcher-dfa matcher))))
    clone))

(defun %large-file-size (fd)
  "The size of FD if it is a regular file worth splitting, else NIL."
  (with-fd-status (status fd)
    (let ((size (the fixnum (st-size status))))
      (and (mode-type-p (st-mode status) +s-ifreg+)
           (>= size +parallel-min-size+)
           size))))

(defun %pread-into (fd buffer offset count)
  "Read COUNT bytes at OFFSET of FD into BUFFER.  Return how many there were."
  (declare (type ub8-vector buffer)
           (type fixnum fd offset count))
  (let ((done 0))
    (declare (type fixnum done))
    (sb-sys:with-pinned-objects (buffer)
      (loop while (< done count)
            do (let ((n (%pread fd (sb-sys:sap+ (sb-sys:vector-sap buffer) done)
                                (- count done) (+ offset done))))
                 (cond ((plusp n) (incf done n))
                       ((zerop n) (return))
                       ((/= (errno) sb-posix:eintr)
                        (error "~a" (strerror (errno))))))))
    done))

(defun %line-end (fd position size scratch nul zdata)
  "Return where the line holding the byte at POSITION ends, past its newline,
or past a NUL byte if NUL says that one ends a line too.  If ZDATA, lines end
in NUL alone."
  (declare (type fixnum fd position size)
           (type ub8-vector scratch)
           ;; The SAP is boxed at the full call to the tiered SIMD dispatchers.
           (sb-ext:muffle-conditions sb-ext:compiler-note))
  (sb-sys:with-pinned-objects (scratch)
    (let ((sap (sb-sys:vector-sap scratch)))
      (loop
        (let ((n (%pread-into fd scratch position
                              (min (length scratch)
                                   (the fixnum (- size position))))))
          (declare (type fixnum n))
          (when (zerop n)
            (return size))
          (let ((end (cond (zdata
                            (simd-find-u8-sap-forward sap 0 n 0))
                           (nul
                            (simd-find-bytes2-u8-sap-forward sap 0 n +newline+ 0))
                           (t
                            (simd-find-u8-sap-forward sap 0 n +newline+)))))
            (declare (type fixnum end))
            (when (>= end 0)
              (return (the fixnum (+ position end 1)))))
          (incf position n))))))

(defun %split (parts fd position size scratch nul zdata)
  "Give PARTS the blocks from POSITION on.  Return how many were given one,
and where the next block begins."
  (declare (type simple-vector parts)
           (type fixnum position size))
  (loop with used = 0
        while (and (< used (length parts)) (< position size))
        do (let ((part (svref parts used))
                 (end (if (>= (the fixnum (+ position +block-size+)) size)
                          size
                          (%line-end fd
                                     (the fixnum (+ position +block-size+ -1))
                                     size scratch nul zdata))))
             (setf (part-offset part) position
                   (part-length part) (- end position)
                   position end)
             (incf used))
        finally (return (values used position))))

(defun %each-part (count threads function)
  "Call FUNCTION on each index below COUNT, in up to THREADS threads."
  (declare (type fixnum count)
           (type (integer 1 65536) threads)
           (type function function))
  (multiple-value-bind (actual failure)
      (run-parallel (min count threads)
                    (lambda (tid actual sap)
                      (declare (ignore sap)
                               (type fixnum tid actual))
                      (loop for i of-type fixnum from tid below count
                              by actual
                            do (funcall function i))))
    (declare (ignore actual))
    (when failure
      (error "~a" failure))))

(defun %read-part (part fd)
  "Read the block of PART, and count its lines if they are numbered."
  ;; The SAP is boxed at the full call to the SIMD counter.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (let ((length (part-length part)))
    (when (> length (length (part-buffer part)))
      (setf (part-buffer part)
            (make-array length :element-type '(unsigned-byte 8))))
    (let ((buffer (part-buffer part)))
      (setf (part-length part)
            (%pread-into fd buffer (part-offset part) length))
      (when (matcher-null-data (part-matcher part))
        ;; search the lines that end in NUL as if they ended in newline
        (swap-nul-newline buffer 0 (part-length part)))
      (when (matcher-line-numbers (part-matcher part))
        (sb-sys:with-pinned-objects (buffer)
          (setf (part-lines part)
                (simd-count-u8-sap (sb-sys:vector-sap buffer)
                                   0 (part-length part) +newline+)))))))

(defun %step-end (sap start end)
  "Return the end of the whole lines from START that make one step of a block."
  (declare (type sb-sys:system-area-pointer sap)
           (type fixnum start end))
  (let ((limit (+ start +buffer-size+)))
    (if (>= limit end)
        end
        (let ((last (simd-find-u8-sap-backward sap start limit +newline+)))
          (when (< last 0)
            ;; a line longer than a step
            (setf last (simd-find-u8-sap-forward sap limit end +newline+)))
          (if (< last 0) end (1+ last))))))

(defun %search-part (part)
  "Select the lines of the block of PART into its output.

A step at a time, so that what comes before a NUL byte is written, as when
the file is read."
  ;; The SAP is boxed at the full call to %SCAN-LINES.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (let ((matcher (part-matcher part))
        (buffer (part-buffer part))
        (end (part-length part)))
    (sb-sys:with-pinned-objects (buffer)
      (loop with sap = (sb-sys:vector-sap buffer)
            with start of-type fixnum = 0
            while (< start end)
            do (let ((stop (%step-end sap start end)))
                 (%check-nul matcher sap start stop)
                 (setf (matcher-base matcher) (+ (part-offset part) start))
                 (%scan-lines matcher (part-out part)
                              (sb-sys:sap+ sap start) 0 (- stop start))
                 (setf start stop))))))

(defun %write-part (matcher out part)
  "Write what PART selected, unless the file is binary by now."
  ;; The SAP is boxed at the full call to %WRITE-ALL.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (let ((found (part-matcher part))
        (written (part-out part)))
    (incf (matcher-selected matcher) (matcher-selected found))
    (unless (matcher-binary matcher)
      (let ((buffer (output-buffer written)))
        (sb-sys:with-pinned-objects (buffer)
          (%write-all (output-fd out) (sb-sys:vector-sap buffer)
                      (output-fill written)))))
    (when (matcher-binary found)
      (setf (matcher-binary matcher) t))
    (when (matcher-unwritten found)
      (setf (matcher-unwritten matcher) t))
    (setf (output-fill written) 0
          (matcher-selected found) 0
          (matcher-binary found) nil
          (matcher-unwritten found) nil)))

(defun %search-batch (parts used fd line threads)
  "Read and search the first USED of PARTS, whose lines are numbered from LINE
if they are.  Return the number of the line after them."
  (declare (type simple-vector parts)
           (type fixnum used line))
  (let ((numbered (matcher-line-numbers (part-matcher (svref parts 0)))))
    (%each-part used threads
                (lambda (i)
                  (let ((part (svref parts i)))
                    (%read-part part fd)
                    (unless numbered
                      (%search-part part)))))
    (when numbered
      ;; each block's numbers follow on from the ones before
      (dotimes (i used)
        (let ((part (svref parts i)))
          (setf (matcher-line (part-matcher part)) line)
          (incf line (part-lines part))))
      (%each-part used threads
                  (lambda (i) (%search-part (svref parts i)))))
    line))

(defun %follow (parts)
  "Give the matchers of all PARTS what the first has found out: the choice
between the engine and the DFA, and the states of its DFAs."
  (declare (type simple-vector parts))
  (loop with first = (part-matcher (svref parts 0))
        for i of-type fixnum from 1 below (length parts)
        for matcher = (part-matcher (svref parts i))
        do (setf (matcher-scan matcher) (matcher-scan first)
                 (matcher-settled matcher) (matcher-settled first))
           (setf (matcher-dfa matcher)
                 (and (matcher-dfa first)
                      (fork-line-dfa (matcher-dfa first)))
                 (matcher-suffix matcher)
                 (and (matcher-suffix first)
                      (fork-suffix-check (matcher-suffix first))))))

(defun %grep-parallel (matcher out fd size threads)
  "As the loop of GREP-FD, for the SIZE bytes of the regular file FD."
  (declare (type fixnum size threads))
  (let* ((parts (coerce (loop repeat threads
                              collect (make-part :matcher
                                                 (clone-matcher matcher)))
                        'simple-vector))
         (scratch (make-array 4096 :element-type '(unsigned-byte 8)))
         ;; One block alone first, for the others to learn from, then twice as
         ;; many each time: a file may be settled by an early match.  With no
         ;; DFA to learn there is nothing to wait for, so all start at once.
         (count (if (matcher-dfa matcher) 1 threads))
         (taught (not (matcher-dfa matcher)))
         (position 0)
         (line 1))
    (declare (type fixnum position line))
    (loop for part across parts
          do (setf (output-eol (part-out part)) (output-eol out))
             (setf (matcher-name (part-matcher part)) (matcher-name matcher)
                   (matcher-name-bytes (part-matcher part))
                   (matcher-name-bytes matcher)))
    (output-flush out)
    (loop while (and (< position size) (not (%answeredp matcher)))
          do (multiple-value-bind (used next)
                 (%split (subseq parts 0 count) fd position size scratch
                         (not (eq (matcher-text matcher) :text))
                         (matcher-null-data matcher))
               (setf position next
                     line (%search-batch parts used fd line threads))
               (dotimes (i used)
                 (%write-part matcher out (svref parts i)))
               (unless taught
                 (%follow parts)
                 (setf taught t))
               (setf count (min threads (* 2 count)))))))

;;; parallel.cl ends here
