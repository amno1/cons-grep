;;; packages-api.cl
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

(defpackage #:grep.api
  (:use #:cl)
  (:import-from #:cons-rg
   #:ub8-vector
   #:compile-regexp
   #:make-regexp-registers
   #:search-sap
   #:match-in-sap
   #:sap-prev-codepoint
   #:word-code-p
   #:utf8-decode-sap
   #:fixnum-vector
   #:required-string-position
   #:required-string-p
   #:regexp-every-line-p
   #:regexp-empty-line-p
   #:simd-find-literal-sap-forward
   #:plain-string-p
   #:line-dfa
   #:make-line-dfa
   #:fork-line-dfa
   #:dfa-search
   #:dfa-certain-p
   #:suffix-check
   #:make-suffix-check
   #:fork-suffix-check
   #:suffix-may-match-p
   #:regexp-repeats-p
   #:simd-count-u8-sap
   #:simd-replace-u8-sap
   #:simd-find-u8-sap-forward
   #:simd-find-u8-sap-backward)
  (:import-from #:consutils.common
   #:%read
   #:%pread
   #:with-fd-status
   #:st-mode
   #:st-size
   #:errno
   #:strerror)
  (:import-from #:consutils.io
   #:full-write)
  (:import-from #:consutils.pool
   #:run-parallel)
  (:export
   #:matcher
   #:make-matcher
   #:matcher-selected
   #:output
   #:make-output
   #:output-flush
   #:output-byte
   #:output-string
   #:parse-colors
   #:output-name
   #:output-separator
   #:matcher-colors
   #:matcher-initial-tab
   #:matcher-null-names
   #:matcher-group-separator
   #:grep-fd
   #:clone-matcher
   #:trial-pending-p
   #:large-file-p
   #:output-send
   #:output-size))

;;; packages-api.cl ends here
