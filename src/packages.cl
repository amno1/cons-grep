;;; packages.cl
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

(in-package #:cl-user)

(defpackage #:grep.cli
  (:nicknames #:grep)
  (:use #:cl #:grep.api)
  (:import-from #:cons-rg
   #:compile-regexp
   #:invalid-regexp)
  (:import-from #:conslib.io
   #:call-with-output-fd)
  (:import-from #:conslib.pool
   #:ncpus
   #:run-parallel)
  (:import-from #:conslib.common
   #:%getenv
   #:define-main
   #:*program-name*
   #:diag
   #:with-cli-args
   #:usage-failure
   #:*signal-usage-errors*
   #:utf8-locale-p
   #:%open
   #:%fnmatch
   #:%isatty
   #:%fdopendir
   #:%readdir
   #:%closedir
   #:with-file-status
   #:st-mode
   #:st-dev
   #:st-ino
   #:+s-ifmt+
   #:+s-ifdir+
   #:+s-ifreg+
   #:+s-iflnk+
   #:split-string
   #:%close
   #:errno
   #:strerror
   #:with-help-and-version
   #:*package-help-header*
   #:*invocation-name*
   #:print-version-info)
  (:export
   ;; Re-exported from grep.api
   #:grep
   #:grep-string
   #:parse-cli-args
   #:print-help
   #:print-version
   #:run
   #:main))

;;; packages.cl ends here
