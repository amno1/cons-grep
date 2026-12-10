;;; main.cl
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

;;; Code:

(in-package :grep)

(declaim (optimize (speed 3) (safety 1)))

(defun %decode (string)
  "The characters of STRING, which has one character for each byte of UTF-8."
  (sb-ext:octets-to-string
   (map '(simple-array (unsigned-byte 8) (*)) #'char-code string)
   :external-format '(:utf-8 :replacement #\?)))

(defun %matcher (config)
  (let ((utf8 (utf8-locale-p)))
    (make-matcher (if utf8
                      (mapcar #'%decode (config-patterns config))
                      (config-patterns config))
                  :dialect (config-dialect config)
                  :case-fold (config-case-fold config)
                  :utf8 utf8
                  :invert (config-invert config)
                  :count-only (config-count-only config)
                  :line-numbers (config-line-numbers config))))

(defun %report (config matcher out name count binary)
  "Write what is said after the file NAME, in which COUNT lines were selected."
  (cond ((config-count-only config)
         (let ((line (format nil "~@[~a:~]~d~%"
                             (and (%names-p config) name) count)))
           (output-string out line)
           (output-flush out)))
        ((and binary (plusp (matcher-selected matcher)))
         (diag "~a: binary file matches" name))))

(defun %names-p (config)
  (case (config-names config)
    (:always t)
    (:never nil)
    (t (not (null (rest (config-files config)))))))

(defun %threads ()
  "How many threads to search with: GREP_THREADS, or one for each processor."
  (let* ((raw (%getenv "GREP_THREADS"))
         (n (and raw (parse-integer raw :junk-allowed t))))
    (if (and n (plusp n)) n (ncpus))))

(defun %grep-file (config matcher out file)
  "Search FILE.  Return the number of lines selected, or nil on error."
  (let* ((stdin (string= file "-"))
         (name (if stdin "(standard input)" file))
         (fd (if stdin 0 (%open file sb-posix:o-rdonly 0))))
    (if (< fd 0)
        (progn (diag "~a: ~a" file (strerror (errno)))
               nil)
        (unwind-protect
             (handler-case
                 (multiple-value-bind (count binary)
                     (grep-fd matcher out fd (and (%names-p config) name)
                              (if stdin 1 (%threads)))
                   (%report config matcher out name count binary)
                   count)
               (simple-error (e)
                 (diag "~a: ~a" name e)
                 (when (config-count-only config)
                   (%report config matcher out name 0 nil))
                 nil))
          (unless stdin
            (%close fd))))))

(defun %run (config)
  "Search the files of CONFIG; return the exit status."
  (when (and (config-invert config)
             (member "" (config-patterns config) :test #'string=))
    ;; no line can be selected
    (return-from %run 1))
  (let ((matcher (%matcher config))
        (out (make-output))
        (selected nil)
        (failed nil))
    (dolist (file (config-files config))
      (let ((count (%grep-file config matcher out file)))
        (cond ((null count) (setf failed t))
              ((plusp count) (setf selected t)))))
    (cond (failed 2)
          (selected 0)
          (t 1))))

(define-main ("grep" :error-code 2 :usage-exit-code 2)
  (let ((config (parse-cli (rest sb-ext:*posix-argv*))))
    (case (config-action config)
      (:help (print-help *standard-output*) 0)
      (:version (format t "grep (CL consutils) 0.1.0~%") 0)
      (t (handler-case (%run config)
           (invalid-regexp (e)
             (diag "~a" e)
             2))))))

;;; main.cl ends here
