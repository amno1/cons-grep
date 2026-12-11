;;; walk.cl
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

(defun %escape (string)
  "A basic regexp that matches STRING and nothing else."
  (with-output-to-string (s)
    (loop for c across string
          do (when (find c ".[*^$\\")
               (write-char #\\ s))
             (write-char c s))))

(defun %joinable-p (pattern)
  "True if PATTERN means the same as one choice among several."
  (and (plusp (length pattern))
       (not (loop for i from 0 below (1- (length pattern))
                  thereis (and (char= (char pattern i) #\\)
                               (digit-char-p (char pattern (1+ i))))))))

(defun %join (patterns config utf8)
  "PATTERNS as one regexp where that can be done, which is faster."
  (if (and (rest patterns) (every #'%joinable-p patterns))
      (progn
        ;; each has to be a regexp on its own
        (dolist (pattern patterns)
          (compile-regexp pattern :dialect (%dialect config) :utf8 utf8))
        (list (format nil (if (eq (%dialect config) :ere)
                              "~{~a~^|~}"
                              "~{~a~^\\|~}")
                      patterns)))
      patterns))

(defun %dialect (config)
  (if (config-fixed config) :bre (config-dialect config)))

(defun %patterns (config utf8)
  "The patterns of CONFIG, as the regexps are to be compiled from."
  (let ((patterns (if utf8
                      (mapcar #'%decode (config-patterns config))
                      (config-patterns config))))
    (%join (if (config-fixed config)
               (mapcar #'%escape patterns)
               patterns)
           config utf8)))

(defun %silent-p (config)
  "True if no lines are written."
  (or (config-quiet config) (config-count-only config)
      (not (null (config-list config)))))

(defun %matcher (config)
  (let ((utf8 (utf8-locale-p)))
    (make-matcher (%patterns config utf8)
                  :dialect (%dialect config)
                  :case-fold (config-case-fold config)
                  :utf8 utf8
                  :invert (config-invert config)
                  :line-numbers (config-line-numbers config)
                  :byte-offsets (config-byte-offsets config)
                  :quiet (%silent-p config)
                  ;; one selected line settles it for -q, -l and -L
                  :max-count (if (or (config-quiet config)
                                     (config-list config))
                                 (min 1 (or (config-max-count config) 1))
                                 (config-max-count config))
                  :before (unless (%silent-p config)
                            (config-before config))
                  :after (unless (%silent-p config)
                           (config-after config))
                  :text (config-text config)
                  :word (config-word config)
                  :whole (config-whole-line config)
                  :only (and (config-only-matching config)
                             (not (%silent-p config))))))

(defun %write-name (out text)
  "Write TEXT, which has a name in it, and a newline."
  (output-string out text)
  (output-string out (string #\Newline))
  (output-flush out))

(defun %report (config matcher out name count binary)
  "Write what is said after the file NAME, in which COUNT lines were selected."
  (cond ((config-quiet config))
        ((config-list config)
         (when (eq (config-list config) (if (plusp count) :with :without))
           (%write-name out name)))
        ((config-count-only config)
         (%write-name out (format nil "~@[~a:~]~d"
                                  (and (%names-p config) name) count)))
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

(defun %complain (config name what)
  "Report WHAT went wrong with NAME, unless told not to."
  (unless (config-no-messages config)
    (diag "~a: ~a" name what)))

(defun %grep-open (config matcher out file fd)
  "Search FD, which is FILE.  Return the lines selected, or nil on error."
  (let* ((stdin (string= file "-"))
         (name (if stdin "(standard input)" file)))
    (handler-case
        (multiple-value-bind (count binary)
            (grep-fd matcher out fd (and (%names-p config) name)
                     (if stdin 1 (%threads)))
          (%report config matcher out name count binary)
          count)
      (simple-error (e)
        (%complain config name e)
        (when (config-count-only config)
          (%report config matcher out name 0 nil))
        nil))))

(defun %grep-file (config matcher out file)
  "Search FILE.  Return the number of lines selected, or nil on error."
  (if (string= file "-")
      (%grep-open config matcher out file 0)
      (let ((fd (%open file sb-posix:o-rdonly 0)))
        (if (< fd 0)
            (progn (%complain config file (strerror (errno)))
                   nil)
            (unwind-protect (%grep-open config matcher out file fd)
              (%close fd))))))

(defun %nothing-p (config)
  "True if no line can be selected, whatever is in the files."
  (and (config-invert config)
       (not (config-word config))
       (not (config-whole-line config))
       (member "" (config-patterns config) :test #'string=)))

(defun %run (config)
  "Search the files of CONFIG; return the exit status."
  (when (or (%nothing-p config) (eql (config-max-count config) 0))
    (return-from %run 1))
  (let ((matcher (%matcher config))
        (out (make-output))
        (selected nil)
        (failed nil))
    (dolist (file (config-files config))
      (let ((count (%grep-file config matcher out file)))
        (cond ((null count) (setf failed t))
              ((plusp count)
               (setf selected t)
               (when (config-quiet config)
                 (return-from %run 0))))))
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
;;; Commentary:

;;; -r and -R: the files under a directory, in the order they are read in.

;;; Code:

(in-package :grep)

(declaim (optimize (speed 3) (safety 1)))

;; struct dirent of Linux: d_ino, d_off, d_reclen, d_type, d_name
(defconstant +dirent-type+ 18)
(defconstant +dirent-name+ 19)
(defconstant +type-unknown+ 0)
(defconstant +type-directory+ 4)
(defconstant +type-file+ 8)
(defconstant +type-link+ 10)

(defun %entry-name (entry)
  "The name in the directory entry ENTRY, one character for each byte."
  (let ((length (loop for i from 0
                      until (zerop (sb-sys:sap-ref-8 entry (+ +dirent-name+ i)))
                      finally (return i))))
    (let ((name (make-string length)))
      (dotimes (i length name)
        (setf (char name i)
              (code-char (sb-sys:sap-ref-8 entry (+ +dirent-name+ i))))))))

(defun %entries (path)
  "The names and types in the directory PATH, or NIL and the errno."
  (let ((fd (%open path sb-posix:o-rdonly 0)))
    (when (< fd 0)
      (return-from %entries (values nil (errno))))
    (let ((dir (%fdopendir fd)))
      (when (zerop (sb-sys:sap-int dir))
        (let ((failure (errno)))
          (%close fd)
          (return-from %entries (values nil failure))))
      (unwind-protect
           (loop for entry = (%readdir dir)
                 until (zerop (sb-sys:sap-int entry))
                 for name = (%entry-name entry)
                 unless (or (string= name ".") (string= name ".."))
                   collect (cons name
                                 (sb-sys:sap-ref-8 entry +dirent-type+)))
        (%closedir dir)))))

(defun %kind (path follow)
  "Whether PATH is a :directory, a :file, a :link or :other; and what tells it
apart from other files.  NIL if there is no status."
  (with-file-status (status path follow)
    (values (case (logand (st-mode status) #o170000)
              (#o040000 :directory)
              (#o100000 :file)
              (#o120000 :link)
              (t :other))
            (cons (st-dev status) (st-ino status)))))

(defun %child (directory name)
  "The path of NAME in DIRECTORY, or NAME alone if DIRECTORY is NIL."
  (cond ((null directory) name)
        ((char= (char directory (1- (length directory))) #\/)
         (concatenate 'string directory name))
        (t (concatenate 'string directory "/" name))))

(defun %entry-kind (path type follow)
  "As %KIND for an entry of a directory, whose type there is TYPE."
  (cond ((= type +type-file+) :file)
        ((and (= type +type-directory+) (not follow)) :directory)
        ((and (= type +type-link+) (not follow)) :link)
        (t (%kind path follow))))

(defun %c-bytes (string)
  "STRING, which has one character for each byte, as a C string."
  (sb-ext:string-to-octets string :external-format :latin-1
                                  :null-terminate t))

(defun %plain-glob-p (glob start end)
  "True if GLOB[START..END) stands for itself."
  (declare (type string glob)
           (type fixnum start end))
  (loop for i fixnum from start below end
        never (find (char glob i) "*?[\\")))

(defun %compile-glob (glob)
  "GLOB as (HOW . TEXT): the whole name, its start or its end can be compared
as it is; the rest is for fnmatch."
  (let* ((glob (coerce glob 'simple-string))
         (end (length glob)))
    (cond ((%plain-glob-p glob 0 end) (cons :whole glob))
          ((and (char= (char glob 0) #\*) (%plain-glob-p glob 1 end))
           (cons :end (subseq glob 1)))
          ((and (char= (char glob (1- end)) #\*)
                (%plain-glob-p glob 0 (1- end)))
           (cons :start (subseq glob 0 (1- end))))
          (t (cons :fnmatch (%c-bytes glob))))))

(defun %fnmatch-p (pattern name)
  "True if fnmatch finds NAME to match PATTERN, which is a C string."
  (declare (type (simple-array (unsigned-byte 8) (*)) pattern))
  (let ((bytes (%c-bytes name)))
    (declare (type (simple-array (unsigned-byte 8) (*)) bytes))
    (sb-sys:with-pinned-objects (pattern bytes)
      (zerop (%fnmatch (sb-sys:vector-sap pattern)
                       (sb-sys:vector-sap bytes) 0)))))

(defun %glob-matches-p (glob name)
  "True if the compiled GLOB matches the file name NAME."
  (declare (type string name))
  (destructuring-bind (how . text) glob
    (if (eq how :fnmatch)
        (%fnmatch-p text name)
        (let ((spare (- (length name) (length (the simple-string text)))))
          (and (>= spare 0)
               (case how
                 (:whole (string= text name))
                 (:end (string= text name :start2 spare))
                 (t (string= text name :end2 (length text)))))))))

(defun %suffixes (path)
  "PATH, and each part of it that starts after a slash."
  (cons path
        (loop for i from 0 below (1- (length path))
              when (and (char= (char path i) #\/)
                        (char/= (char path (1+ i)) #\/))
                collect (subseq path (1+ i)))))

(defun %skipped-p (config names)
  "True if the filters of CONFIG leave out the file known by NAMES.

The last filter to match decides.  If none does, the file is left out only
when the first filter is an --include."
  (let* ((filters (config-filters config))
         (skipped (car (first filters))))
    (when filters
      (loop for (include . glob) in filters
            when (loop for name in names
                       thereis (%glob-matches-p glob name))
              do (setf skipped (not include))))
    skipped))

(defun %skipped-dir-p (config names)
  "True if the directory known by NAMES is one to leave out."
  (let ((globs (config-dir-filters config)))
    (when globs
      (loop for name in names
              thereis (loop for glob in globs
                              thereis (%glob-matches-p glob name))))))

(defun %walk (config directory seen visit)
  "Call VISIT on each file under DIRECTORY, NIL being the current one.

SEEN tells the directories above apart, to find loops of links.  Return false
if something could not be read."
  (let ((follow (eq (config-recurse config) :follow))
        (ok t))
    (multiple-value-bind (entries failure) (%entries (or directory "."))
      (when failure
        (%complain config (or directory ".") (strerror failure))
        (return-from %walk nil))
      (loop for (name . type) in entries
            for path = (%child directory name)
            do (multiple-value-bind (kind identity)
                   (%entry-kind path type follow)
                 (case (if (if (eq kind :directory)
                               (%skipped-dir-p config (list name))
                               (%skipped-p config (list name)))
                           :skipped
                           kind)
                   (:file (unless (funcall visit path)
                            (setf ok nil)))
                   (:directory
                    (cond ((and identity (member identity seen :test #'equal))
                           (%complain config path
                                      "warning: recursive directory loop"))
                          ((not (%walk config path (cons identity seen) visit))
                           (setf ok nil))))
                   (:other (when (eq (config-devices config) :read)
                             (unless (funcall visit path)
                               (setf ok nil))))
                   ((nil)
                    (%complain config path (strerror (errno)))
                    (setf ok nil))))))
    ok))

;;; walk.cl ends here
