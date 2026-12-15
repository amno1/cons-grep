;;; driver.cl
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

;;; Runs what the command line asks for: the matcher of the options, each
;;; operand searched one after another or many at once, the exit status.

;;; Code:

(in-package :grep.driver)

(declaim (optimize (speed 3) (safety 1)))

(defun %decode (string)
  "The characters of STRING, which has one character for each byte of UTF-8."
  (declare (type string string)
           ;; STRING is of any kind.
           (sb-ext:muffle-conditions sb-ext:compiler-note))
  (if (every (lambda (c) (< (char-code c) 128)) string)
      string
      (sb-ext:octets-to-string
       (map '(simple-array (unsigned-byte 8) (*)) #'char-code string)
       :external-format '(:utf-8 :replacement #\?))))

(defun %joinablep (pattern)
  "True if PATTERN means the same as one choice among several."
  (declare (type string pattern)
           ;; PATTERN is of any kind.
           (sb-ext:muffle-conditions sb-ext:compiler-note))
  (and (plusp (length pattern))
       (not (loop for i from 0 below (1- (length pattern))
                  thereis (and (char= (char pattern i) #\\)
                               (digit-char-p (char pattern (1+ i))))))))

(declaim (inline %dialect))
(defun %dialect (config)
  (if (config-fixed config) :bre (config-dialect config)))

(defun %join (patterns config utf8)
  "PATTERNS as one regexp where that can be done, which is faster."
  (if (and (rest patterns) (every #'%joinablep patterns))
      (progn
        ;; each has to be a regexp on its own
        (dolist (pattern patterns)
          (compile-regexp pattern :dialect (%dialect config) :utf8 utf8))
        (list (if (eq (%dialect config) :ere)
                  (format nil "~{~a~^|~}" patterns)
                  (format nil "~{~a~^\\|~}" patterns))))
      patterns))

(defun %patterns (config utf8)
  "The patterns of CONFIG, as the matcher is to be made from."
  (let ((patterns (if utf8
                      (mapcar #'%decode (config-patterns config))
                      (config-patterns config))))
    (if (config-fixed config)
        patterns
        (%join patterns config utf8))))

(declaim (inline %silentp))
(defun %silentp (config)
  "True if no lines are written."
  (or (config-quiet config) (config-count-only config)
      (not (null (config-list config)))))

(defun %colors (config)
  "The colors to write in, or nil."
  ;; TERM is a string of any kind.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (when (case (config-color config)
          (:always t)
          (:auto (let ((term (%getenv "TERM")))
                   (and (= (%isatty (config-out-fd config)) 1) term (string/= term "dumb")))))
    (parse-colors (%getenv "GREP_COLORS"))))

(defun %dfa-wanted ()
  "What GREP_DFA asks for: 0 for no DFA, scan to scan whenever one can."
  ;; The value is a string of any kind.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (let ((value (%getenv "GREP_DFA")))
    (cond ((equal value "0") nil)
          ((equal value "scan") :scan)
          (t :auto))))

(defun %matcher (config)
  "The matcher that CONFIG asks for."
  (let ((matcher (%search-matcher config)))
    (setf (matcher-group-separator matcher) (config-group-separator config)
          (matcher-null-names matcher) (config-null-names config)
          (matcher-null-data matcher) (config-null-data config)
          (matcher-initial-tab matcher) (config-initial-tab config))
    matcher))

(declaim (inline %nothingp))
(defun %nothingp (config)
  "True if no line can be selected, whatever is in the files."
  (and (config-invert config)
       (not (config-word config))
       (not (config-whole-line config))
       (member "" (config-patterns config) :test #'string=)))

(defun %unopened-p (config)
  "True if the files of CONFIG need not be opened, as for GNU grep."
  (and (not (eq (config-list config) :without))
       (or (eql (config-max-count config) 0)
           (and (%nothingp config)
                (every (lambda (pattern) (string= pattern ""))
                       (config-patterns config))))))

(defun %search-matcher (config)
  "The matcher of CONFIG, before what only concerns writing is set."
  (let ((utf8 (utf8-locale-p))
        (nothing (%nothingp config)))
    (make-matcher (if (and nothing (config-fixed config))
                      nil
                      (%patterns config utf8))
                  :dialect (%dialect config)
                  :fixed (config-fixed config)
                  :case-fold (config-case-fold config)
                  :utf8 utf8
                  :invert (config-invert config)
                  :line-numbers (config-line-numbers config)
                  :byte-offsets (config-byte-offsets config)
                  :quiet (%silentp config)
                  ;; one selected line settles it for -q, -l and -L
                  :max-count (cond (nothing 0)
                                   ((or (config-quiet config)
                                        (config-list config))
                                    (min 1 (or (config-max-count config) 1)))
                                   (t (config-max-count config)))
                  :before (unless (%silentp config)
                            (config-before config))
                  :after (unless (%silentp config)
                           (config-after config))
                  :text (config-text config)
                  :word (config-word config)
                  :whole (config-whole-line config)
                  :only (and (config-only-matching config)
                             (not (%silentp config)))
                  :colors (%colors config)
                  :dfa (%dfa-wanted))))

(defun %end-report (out)
  (output-string out (string #\Newline))
  (output-flush out))

(defun %write-count (out colors name count nul)
  "Write COUNT, after the file NAME unless that is nil.  A NUL byte follows
NAME if NUL, else a colon."
  (when name
    (output-name out colors name)
    (if nul
        (output-byte out 0)
        (output-separator out colors (char-code #\:))))
  (output-string out (format nil "~d" count))
  (%end-report out))

(defvar *walking* nil
  "True while the file searched was found in a directory.")

(declaim (inline %namesp))
(defun %namesp (config)
  (case (config-names config)
    (:always t)
    (:never nil)
    (t (or *walking*
           (not (null (rest (config-files config))))))))

(defun %report (config matcher out name count binary)
  "Write what is said after the file NAME, in which COUNT lines were selected."
  (declare (type fixnum count))
  (let ((colors (matcher-colors matcher)))
    (cond ((config-quiet config))
          ((config-list config)
           (when (eq (config-list config)
                     (if (plusp count) :with :without))
             (output-name out colors name)
             (if (config-null-names config)
                 (progn (output-byte out 0)
                        (output-flush out))
                 (%end-report out))))
          ((config-count-only config)
           (%write-count out colors (and (%namesp config) name) count
                         (config-null-names config)))
          ((and binary (plusp (matcher-selected matcher)))
           (%say (format nil "~a: binary file matches" name))))))

(defvar *job* nil
  "The job that what is said belongs to, when files are searched at once.")

(defvar *say* nil
  "Takes what is to be said, if it cannot be written at once.")
(declaim (type (or null function) *say*))

(defun %say (text)
  (let ((say *say*))
    (cond (*job* (push text (job-messages *job*)))
          (say (funcall say text))
          (t (diag "~a" text)))))

(defconstant +file-threads+ 8
  "How many files are searched at once, unless GREP_THREADS says.  More gain
nothing, and cost memory and time in the kernel.")

(defun %asked-threads ()
  "The number GREP_THREADS gives, or nil."
  (let* ((raw (%getenv "GREP_THREADS"))
         (n (and raw (parse-integer raw :junk-allowed t))))
    (and (typep n 'fixnum) (plusp n) n)))

(defun %threads ()
  "How many threads may search one large file."
  (or (%asked-threads) (ncpus)))

(defun %file-threads ()
  "How many files to search at once."
  (or (%asked-threads) (min +file-threads+ (ncpus))))

(defun %complain (config name what)
  "Report WHAT went wrong with NAME, unless told not to."
  (unless (config-no-messages config)
    (%say (format nil "~a: ~a" name what))))

;; FILE and OPERAND below are strings of any kind.
(declaim (inline %dash-p))
(defun %dash-p (name)
  "True if NAME is -, which stands for standard input."
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (string= name "-"))

(defun %grep-open (config matcher out file fd)
  "Search FD, which is FILE.  Return the lines selected, or nil on error."
  (let* ((stdin (%dash-p file))
         (name (if stdin
                   (or (config-label config) "(standard input)")
                   file)))
    (handler-case
        (multiple-value-bind (count binary)
            (grep-fd matcher out fd (and (%namesp config) name)
                     (if (or stdin *job*) 1 (config-threads config)))
          (%report config matcher out name count binary)
          count)
      (simple-error (e)
        (%complain config name e)
        (when (config-count-only config)
          (%report config matcher out name 0 nil))
        nil))))

(defun %search-open (config matcher out file fd)
  "As %GREP-OPEN, but a worker leaves a large file for the writer."
  (if (and *job* (large-file-p matcher fd))
      (progn (setf (job-large *job*) t)
             nil)
      (%grep-open config matcher out file fd)))

(defun %grep-file (config matcher out file)
  "Search FILE.  Return the number of lines selected, or nil on error."
  (if (%dash-p file)
      (%grep-open config matcher out file 0)
      (let ((fd (%open file sb-posix:o-rdonly 0)))
        (if (< fd 0)
            (progn (%complain config file (strerror (errno)))
                   nil)
            (unwind-protect (%search-open config matcher out file fd)
              (%close fd))))))

(defun %skipped-operand-p (config operand)
  "True if the filters leave out OPERAND, named on the command line."
  (and (or (config-filters config) (config-dir-filters config))
       operand
       (not (%dash-p operand))
       (case (%kind operand t)
         (:directory (%skipped-dir-p config (%suffixes operand)))
         ((:file :other) (%skippedp config (%suffixes operand))))))

(defun %left-alone-p (config operand)
  "True if -d or -D says to pass over OPERAND, named on the command line."
  (and (or (config-skip-directories config)
           (eq (config-devices config) :skip))
       operand
       (not (%dash-p operand))
       (case (%kind operand t)
         (:directory (config-skip-directories config))
         (:other (eq (config-devices config) :skip)))))

(defun %grep-operand (config operand search fail)
  "Call SEARCH on OPERAND, or on the files under it, and FAIL if some of
those could not be found.

OPERAND is NIL for the current directory, whose name is not written."
  (declare (type function search fail))
  (cond ((%skipped-operand-p config operand))
        ((%left-alone-p config operand))
        ((and (config-recurse config)
              (or (null operand)
                  (and (not (%dash-p operand))
                       (eq (%kind operand t) :directory))))
         (let ((*walking* t))
           (unless (%walk config operand
                          (list (nth-value 1 (%kind (or operand ".") t)))
                          search)
             (funcall fail))))
        (t (funcall search operand))))

(defun %search-operands (config search fail)
  (dolist (operand (config-files config))
    (%grep-operand config operand search fail)))

(defun %perform (config job matcher)
  "Search the file of JOB, if it has one."
  (when (eq (job-kind job) :file)
    (let ((*job* job)
          (*walking* (job-walking job)))
      (setf (output-eol (job-out job)) (if (config-null-data config) 0 10))
      (handler-case
          (setf (job-count job)
                (%grep-file config matcher (job-out job) (job-path job)))
        (serious-condition (e)
          (%say (format nil "~a: ~a" (job-path job) e)))))))

(defun %emit (config job matcher out record)
  "Write what JOB found, and give RECORD its result."
  (declare (type function record))
  (output-send (job-out job) (config-out-fd config))
  (dolist (text (reverse (job-messages job)))
    (diag "~a" text))
  (cond ((job-large job)
         (let ((*walking* (job-walking job)))
           (funcall record
                    (%grep-file config matcher out (job-path job)))))
        ((eq (job-kind job) :file)
         (funcall record (job-count job)))
        ((eq (job-kind job) :failure)
         (funcall record nil))))

(defun %own-matcher (state matcher)
  "The clone of MATCHER that STATE, a list of one, holds for its thread."
  (or (first state)
      (setf (first state) (clone-matcher matcher))))

(defun %search-first (config matcher out record path)
  "Search the file at PATH here and now, and write what is found."
  (declare (type function record))
  (let ((*say* nil))
    (handler-case
        (funcall record (%grep-file config matcher out path))
      (serious-condition (e)
        (%say (format nil "~a: ~a" path e))))
    (output-flush out)))

(defun %search-at-once (config matcher out record)
  "Search the files of CONFIG in several threads."
  ;; large files are split between as many, which was faster than more
  (setf (config-threads config) (%file-threads))
  (%run-queue
   (config-threads config)
   (lambda (ring)
     (let ((*say* (lambda (text) (%put ring :message :message text))))
       (%search-operands
        config
        (lambda (path)
          ;; Files are searched in turn until the choice between engine
          ;; and DFA is made, for the threads to start from it and from the
          ;; states made so far.  Timed against each other, they cannot tell.
          (if (and (zerop (ring-put ring)) (trial-pending-p matcher))
              (%search-first config matcher out record path)
              (%put ring :file :path path :walking *walking*))
          t)
        (lambda () (%put ring :failure)))))
   ;; each thread's matcher is cloned when it first has use for one
   (lambda () (list nil))
   (lambda (job state)
     (when (eq (job-kind job) :file)
       (%perform config job (%own-matcher state matcher))))
   (lambda (job state)
     (%emit config job (and (job-large job) (%own-matcher state matcher))
            out record))))

(defun %search-in-turn (config matcher out record)
  "Search the files of CONFIG one after another."
  (declare (type function record))
  (%search-operands
   config
   (lambda (path) (funcall record (%grep-file config matcher out path)))
   (lambda () (funcall record nil))))

(defun %at-once-p (config)
  "True if the files of CONFIG can be searched apart from each other."
  (let ((files (config-files config)))
    (and (> (config-threads config) 1)
         (not (config-quiet config))
         ;; context is separated from what an earlier file had
         (not (or (config-before config) (config-after config)))
         (or (config-recurse config) (rest files))
         ;; standard input has only one reader
         (not (member "-" files :test #'equal)))))

(defun %search (config)
  "Search the files of CONFIG; return the exit status."
  ;; RETURN-FROM leaves through the closure that RECORD is.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (when (%unopened-p config)
    (return-from %search 1))
  (setf (config-threads config) (%threads))
  (let* ((matcher (%matcher config))
         (out (make-output :fd (config-out-fd config)
                           :eol (if (config-null-data config) 0 10)
                           :line-buffered (config-line-buffered config)))
         (selected nil)
         (failed nil)
         (record (lambda (count)
                   (declare (type (or null fixnum) count))
                   (cond ((null count) (setf failed t))
                         ((plusp count)
                          (setf selected t)
                          (when (config-quiet config)
                            (return-from %search 0))))
                   ;; whether the file could be searched
                   (and count t))))
    (if (%at-once-p config)
        (%search-at-once config matcher out record)
        (%search-in-turn config matcher out record))
    (cond (failed 2)
          (selected 0)
          (t 1))))

(defun run (config &key (out-fd 1))
  "Do what CONFIG asks, writing to the descriptor OUT-FD; return the exit
status."
  (setf (config-out-fd config) out-fd)
  (if (eq (config-action config) :refused)
      1
      (handler-case (%search config)
        (invalid-regexp (e)
          (diag "~a" e)
          2))))

;;; driver.cl ends here
