;;; packages-private.cl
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
  (:import-from #:cons-re
   #:ub8-vector
   #:compile-regexp
   #:invalid-regexp
   #:make-regexp-registers
   #:search-sap
   #:%match-sap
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
   #:make-ending-dfa
                #:string-set
                #:make-regexp-string-set
                #:make-string-set
                #:string-set-search
                #:string-set-match
                #:string-set-next
   #:line-end-search
   #:dfa-certain-p
   #:suffix-check
   #:make-suffix-check
   #:fork-suffix-check
   #:suffix-may-match-p
   #:regexp-repeats-p
   #:simd-count-u8-sap
   #:simd-replace-u8-sap
   #:simd-find-u8-sap-forward
   #:simd-find-bytes2-u8-sap-forward
   #:simd-count-empty-lines-sap
   #:make-line-counter
   #:build-charset-run
   #:utf8-valid-sap-p
   #:utf8-cont-p
   #:charset-run
   #:cr-kind
   #:cr-utf8-syntax
   #:simd-find-charset-run-start-sap
   #:simd-find-charset-run-end-sap
   #:simd-find-utf8-run-start-sap
   #:simd-find-utf8-run-end-sap
   #:simd-find-u8-sap-backward)
  (:import-from #:conslib.common
   #:%read
   #:%pread
   #:with-fd-status
   #:st-mode
   #:st-size
   #:mode-type-p
   #:+s-ifreg+
   #:errno
   #:strerror)
  (:import-from #:conslib.io
   #:full-write)
  (:import-from #:conslib.pool
   #:run-parallel)
  (:export
   ;; Configuration
   #:config
   #:make-config
   #:config-action
   #:config-dialect
   #:config-case-fold
   #:config-invert
   #:config-count-only
   #:config-line-numbers
   #:config-byte-offsets
   #:config-fixed
   #:config-recurse
   #:config-filters
   #:config-dir-filters
   #:config-threads
   #:config-word
   #:config-whole-line
   #:config-only-matching
   #:config-color
   #:config-quiet
   #:config-no-messages
   #:config-list
   #:config-max-count
   #:config-before
   #:config-after
   #:config-digits
   #:config-text
   #:config-patterns-given
   #:config-names
   #:config-patterns
   #:config-label
   #:config-group-separator
   #:config-null-names
   #:config-null-data
   #:config-line-buffered
   #:output-line-buffered
   #:config-initial-tab
   #:config-skip-directories
   #:config-devices
   #:config-files
   #:config-out-fd

   ;; From Lisp
   #:grep-string
   #:escape-pattern
   #:invalid-regexp

   ;; Searching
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
   #:matcher-null-data
   #:output-eol
   #:matcher-group-separator
   #:grep-fd
   #:clone-matcher
   #:trial-pending-p
   #:large-file-p
   #:output-send
   #:output-size))

;;;

;;; The package GREP.DRIVER is private: the code behind the command
;;; and the REPL entry point.  Nothing is exported from it.

(defpackage #:grep.driver
  (:use #:cl #:grep.api)
  (:import-from #:cons-re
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
   #:print-version-info))

;;; packages-private.cl ends here
