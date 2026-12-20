;;; queue.cl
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

;;; Many files searched at once.  The caller puts jobs into a ring, workers
;;; do them in any order, and what they found is written in the order the
;;; jobs were put.

;;; Code:

(in-package :grep.driver)

(declaim (optimize (speed 3) (safety 1)))

(defconstant +job-buffer+ (* 16 1024))
(defconstant +job-buffer-kept+ (* 128 1024))
(defconstant +jobs-per-thread+ 16
  "How many jobs the ring holds for each thread, so that they seldom wait for
the one that writes.")

(defstruct (job (:copier nil))
  "A file to search, or something to say between two files."
  ;; :file, :failure, or :message when there are only messages
  (kind :message :type (member :file :failure :message))
  (path nil :type (or null string))
  ;; the file was found in a directory
  (walking nil :type boolean)
  (out (%job-output))
  (messages nil :type list)
  ;; lines selected, or nil on error
  (count nil)
  ;; too large for one thread, so left for whoever writes it
  (large nil :type boolean)
  (done nil :type boolean))

(defstruct (ring (:copier nil))
  "Jobs between the thread that finds them and the ones that do them."
  (jobs #() :type simple-vector)
  (lock (sb-thread:make-mutex) :type sb-thread:mutex)
  (room (sb-thread:make-semaphore) :type sb-thread:semaphore)
  (work (sb-thread:make-semaphore) :type sb-thread:semaphore)
  ;; how many jobs have been put, taken and written
  (put 0 :type fixnum)
  (taken 0 :type fixnum)
  (written 0 :type fixnum)
  ;; some thread is writing
  (writing nil :type boolean)
  ;; the error that stopped the writing
  (failure nil)
  ;; does one job, when there are no workers to
  (alone nil :type (or null function)))

(defun %job-output ()
  (make-output :fd -1 :buffer (make-array +job-buffer+
                                          :element-type '(unsigned-byte 8))))

(defun %make-jobs (count)
  (declare (type fixnum count))
  (coerce (loop repeat count collect (make-job)) 'simple-vector))

(declaim (inline %job))
(defun %job (ring number)
  (declare (type fixnum number))
  (let ((jobs (ring-jobs ring)))
    (svref jobs (mod number (length jobs)))))

(defun %put (ring kind &key path walking message)
  "Add a job of KIND to RING, waiting until there is room."
  (sb-thread:wait-on-semaphore (ring-room ring))
  (let ((job (%job ring (ring-put ring))))
    (setf (job-kind job) kind
          (job-path job) path
          (job-walking job) walking
          (job-messages job) (and message (list message))
          (job-count job) nil
          (job-large job) nil
          (job-done job) nil))
  (sb-thread:with-mutex ((ring-lock ring))
    (incf (ring-put ring)))
  (sb-thread:signal-semaphore (ring-work ring))
  (let ((alone (ring-alone ring)))
    (when alone
      (funcall alone))))

(defun %take (ring)
  "Return the next job to do, or nil when there are no more."
  (sb-thread:wait-on-semaphore (ring-work ring))
  (sb-thread:with-mutex ((ring-lock ring))
    (when (< (ring-taken ring) (ring-put ring))
      (prog1 (%job ring (ring-taken ring))
        (incf (ring-taken ring))))))

(defun %next-to-write (ring)
  "The job to write next, if it is done.  If not, nobody is writing."
  (sb-thread:with-mutex ((ring-lock ring))
    (let ((job (and (< (ring-written ring) (ring-put ring))
                    (%job ring (ring-written ring)))))
      (if (and job (job-done job))
          job
          (setf (ring-writing ring) nil)))))

(defun %write-job (ring job emit)
  "Call EMIT on JOB, and make its place in RING free."
  (declare (type ring ring)
           (type job job)
           (type function emit))
  (unless (ring-failure ring)
    (handler-case (funcall emit job)
      (serious-condition (e)
        (setf (ring-failure ring) e))))
  (let ((out (job-out job)))
    (when (> (output-size out) +job-buffer-kept+)
      (setf (job-out job) (%job-output))))
  (sb-thread:with-mutex ((ring-lock ring))
    (setf (job-done job) nil)
    (incf (ring-written ring)))
  (sb-thread:signal-semaphore (ring-room ring)))

(defun %finish (ring job emit)
  "Mark JOB done, and write whatever is next unless another thread is."
  (unless (sb-thread:with-mutex ((ring-lock ring))
            (setf (job-done job) t)
            (shiftf (ring-writing ring) t))
    (loop for next = (%next-to-write ring)
          while next
          do (%write-job ring next emit))))

(defun %new-ring (threads)
  "A ring with room for the jobs of THREADS threads."
  (let ((slots (* +jobs-per-thread+ threads)))
    (make-ring :jobs (%make-jobs slots)
               :room (sb-thread:make-semaphore :count slots))))

(declaim (inline %step-once))
(defun %step-once (ring perform emit state)
  "Take one job from RING, perform it with STATE, and let the finished jobs be
emitted.  Return the job, or nil if there are no more."
  (declare (type function perform emit))
  (let ((job (%take ring)))
    (when job
      (funcall perform job state)
      (%finish ring job (lambda (next) (funcall emit next state))))
    job))

(defun %produce-jobs (ring threads actual produce make-state perform emit)
  "Run PRODUCE on RING in the producing thread.  With one thread in all, the
producer also does the jobs when the ring is full.  Then tell the other
threads, THREADS of them, that there is no more work."
  (declare (type function produce make-state perform emit)
           (type fixnum actual))
  (when (= actual 1)
    (let ((state (funcall make-state)))
      (setf (ring-alone ring)
            (lambda () (%step-once ring perform emit state)))))
  (unwind-protect (funcall produce ring)
    (sb-thread:signal-semaphore (ring-work ring) threads)))

(defun %run-queue (threads produce make-state perform emit)
  "Do the jobs that PRODUCE puts into a ring, in THREADS threads.

PRODUCE is called with the ring.  Each thread has a state from MAKE-STATE, and
calls PERFORM on a job and that state.  EMIT is called on each job and a
state, one job at a time, in the order they were put."
  (declare (type (integer 1 65536) threads)
           (type function produce make-state perform emit))
  (let ((ring (%new-ring threads)))
    (multiple-value-bind (actual failure)
        (run-parallel
         (1+ threads)
         (lambda (tid actual sap)
           (declare (ignore sap)
                    (type fixnum tid actual))
           (if (plusp tid)
               (loop with state = (funcall make-state)
                     while (%step-once ring perform emit state))
               (%produce-jobs ring threads actual produce make-state
                              perform emit))))
      (declare (ignore actual))
      (let ((failed (or (ring-failure ring) failure)))
        (when failed
          (error "~a" failed))))))

;;; queue.cl ends here
