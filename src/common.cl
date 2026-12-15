;;; common.cl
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

;;; The configuration and the constants that all files use.

;;; Code:

(in-package :grep.api)

(declaim (optimize (speed 3) (safety 1)))

(declaim (ftype (function () (values fixnum &optional)) conslib.pool:ncpus))

(defconstant +newline+ 10)
(defconstant +buffer-size+ (* 128 1024))

(defstruct (config (:copier nil))
  "What a grep invocation asks for."
  (action :run :type (member :run :help :version :refused))
  (dialect :bre :type (member :bre :ere))
  (case-fold nil :type boolean)
  (invert nil :type boolean)
  (count-only nil :type boolean)
  (line-numbers nil :type boolean)
  (byte-offsets nil :type boolean)
  (fixed nil :type boolean)
  ;; -r, or -R which follows the links it finds
  (recurse nil :type (member nil :plain :follow))
  ;; --include and --exclude, as given: (include-p . compiled glob)
  (filters nil :type list)
  ;; --exclude-dir, as compiled globs
  (dir-filters nil :type list)
  ;; how many threads may search
  (threads 1 :type fixnum)
  (word nil :type boolean)
  (whole-line nil :type boolean)
  (only-matching nil :type boolean)
  ;; when --color colors, or nil for never
  (color nil :type (member nil :always :auto))
  (quiet nil :type boolean)
  (no-messages nil :type boolean)
  ;; nil, or :with or :without matches, for the names to list
  (list nil :type (member nil :with :without))
  (max-count nil :type (or null fixnum))
  (before nil :type (or null fixnum))
  (after nil :type (or null fixnum))
  ;; digits of -NUM
  (digits nil :type (or null fixnum))
  (text :binary :type (member :binary :text :without-match))
  ;; -e or -f has given the patterns, which may be none
  (patterns-given nil :type boolean)
  ;; :always, :never, or :several for more than one file
  (names :several :type (member :always :never :several))
  (patterns nil :type list)
  ;; what standard input is called, or nil for the usual
  (label nil :type (or null string))
  (group-separator "--" :type (or null string))
  (null-names nil :type boolean)
  ;; -z: the lines end in a NUL byte, not a newline
  (null-data nil :type boolean)
  ;; --line-buffered: each selected line is written at once
  (line-buffered nil :type boolean)
  (initial-tab nil :type boolean)
  ;; -d skip, and -D, which when nil reads the devices that are named only
  (skip-directories nil :type boolean)
  (devices nil :type (member nil :read :skip))
  (files nil :type list)
  ;; the descriptor that the lines are written to
  (out-fd 1 :type fixnum))

;;; common.cl ends here
