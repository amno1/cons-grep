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

;;; Commentary:

;;; -r and -R: the files under a directory, in the order they are read in.

;;; Code:

(in-package :grep.driver)

(declaim (optimize (speed 3) (safety 1)))

;; struct dirent of Linux: d_ino, d_off, d_reclen, d_type, d_name
(defconstant +dirent-type+ 18)
(defconstant +dirent-name+ 19)
(defconstant +type-unknown+ 0)
(defconstant +type-directory+ 4)
(defconstant +type-file+ 8)
(defconstant +type-link+ 10)

(declaim (inline %entry-name))
(defun %entry-name (entry)
  "The name in the directory entry ENTRY, one character for each byte."
  (declare (type sb-sys:system-area-pointer entry))
  (let ((length (loop for i of-type fixnum from 0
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
  ;; The device and inode numbers are boxed into the cons.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (with-file-status (status path follow)
    (values (case (logand (st-mode status) +s-ifmt+)
              (#.+s-ifdir+ :directory)
              (#.+s-ifreg+ :file)
              (#.+s-iflnk+ :link)
              (t :other))
            (cons (st-dev status) (st-ino status)))))

(defun %child (directory name)
  "The path of NAME in DIRECTORY, or NAME alone if DIRECTORY is NIL."
  ;; The strings are of any kind.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (cond ((null directory) name)
        ((char= (char directory (1- (length directory))) #\/)
         (concatenate 'string directory name))
        (t (concatenate 'string directory "/" name))))

(defun %entry-kind (path type follow)
  "As %KIND for an entry of a directory, whose type there is TYPE."
  (declare (type (unsigned-byte 8) type))
  (cond ((= type +type-file+) :file)
        ((and (= type +type-directory+) (not follow)) :directory)
        ((and (= type +type-link+) (not follow)) :link)
        (t (%kind path follow))))

(declaim (inline %c-bytes))
(defun %c-bytes (string)
  "STRING, which has one character for each byte, as a C string."
  (sb-ext:string-to-octets string :external-format :latin-1
                                  :null-terminate t))

(defun %plain-glob-p (glob start end)
  "True if GLOB[START..END) stands for itself."
  (declare (type simple-string glob)
           (type fixnum start end))
  (loop for i fixnum from start below end
        never (find (char glob i) "*?[\\")))

(defun %compile-glob (glob)
  "GLOB as (HOW . TEXT): the whole name, its start or its end can be compared
as it is; the rest is for fnmatch."
  ;; GLOB is a string of any kind.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (let* ((glob (coerce glob 'simple-string))
         (end (length glob)))
    (cond ((%plain-glob-p glob 0 end) (cons :whole glob))
          ((and (char= (char glob 0) #\*) (%plain-glob-p glob 1 end))
           (cons :end (subseq glob 1)))
          ((and (char= (char glob (1- end)) #\*)
                (%plain-glob-p glob 0 (1- end)))
           (cons :start (subseq glob 0 (1- end))))
          (t (cons :fnmatch (%c-bytes glob))))))

(defun %fnmatchp (pattern name)
  "True if fnmatch finds NAME to match PATTERN, which is a C string."
  (declare (type (simple-array (unsigned-byte 8) (*)) pattern))
  (let ((bytes (%c-bytes name)))
    (declare (type (simple-array (unsigned-byte 8) (*)) bytes))
    (sb-sys:with-pinned-objects (pattern bytes)
      (zerop (%fnmatch (sb-sys:vector-sap pattern)
                       (sb-sys:vector-sap bytes) 0)))))

(defun %glob-matches-p (glob name)
  "True if the compiled GLOB matches the file name NAME."
  (declare (type string name)
           ;; NAME and the text of GLOB are strings of any kind.
           (sb-ext:muffle-conditions sb-ext:compiler-note))
  (destructuring-bind (how . text) glob
    (if (eq how :fnmatch)
        (%fnmatchp text name)
        (let ((spare (- (length name) (length (the simple-string text)))))
          (and (>= spare 0)
               (case how
                 (:whole (string= text name))
                 (:end (string= text name :start2 spare))
                 (t (string= text name :end2 (length text)))))))))

(defun %suffixes (path)
  "PATH, and each part of it that starts after a slash."
  ;; PATH is a string of any kind.
  (declare (sb-ext:muffle-conditions sb-ext:compiler-note))
  (cons path
        (loop for i from 0 below (1- (length path))
              when (and (char= (char path i) #\/)
                        (char/= (char path (1+ i)) #\/))
                collect (subseq path (1+ i)))))

(defun %skippedp (config names)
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
  (declare (type function visit))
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
                               (%skippedp config (list name)))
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
