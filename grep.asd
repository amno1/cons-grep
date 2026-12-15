;;;; grep.asd
;;;; Copyright (C) 2026  Arthur Miller

;;;; This program is free software; you can redistribute it and/or modify
;;;; it under the terms of the GNU General Public License as published by
;;;; the Free Software Foundation, either version 3 of the License, or
;;;; (at your option) any later version.
;;;;
;;;; This program is distributed in the hope that it will be useful,
;;;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;;;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;;;; GNU General Public License for more details.
;;;;
;;;; You should have received a copy of the GNU General Public License
;;;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (require :sb-posix)
  (require :sb-simd)
  (unless (find-package :grep.system)
    (defpackage :grep.system
      (:use :common-lisp :asdf)))
  (let ((this-file (or *load-truename* *compile-file-truename*)))
    (when this-file
      (let* ((dir (make-pathname :directory (pathname-directory this-file)
                                 :name nil :type nil))
             (common (merge-pathnames
                      (make-pathname :directory '(:relative :up "conslib"))
                      dir))
             (char-classes (probe-file
                            (merge-pathnames
                             (make-pathname
                              :directory '(:relative :up "character-classes"))
                             dir)))
             (cons-rg (probe-file
                       (merge-pathnames
                        (make-pathname :directory '(:relative :up "cons-rg"))
                        dir))))
        (when char-classes
          (pushnew char-classes asdf:*central-registry* :test #'equal))
        (when cons-rg
          (pushnew cons-rg asdf:*central-registry* :test #'equal))
        (pushnew common asdf:*central-registry* :test #'equal)))))

(in-package :grep.system)

(defclass src (cl-source-file)
  ((type :initform "cl")))

(defsystem :grep/api
  :description "grep program (API)"
  :author "Arthur Miller <arthur.miller@live.com>"
  :licence "GPLv3.0"
  :version "0.1.0"
  :depends-on ("sb-posix" "conslib-common" "conslib-io"
               "conslib-pool" "cons-rg")
  :components ((:module "src"
                :serial t
                :components ((src "packages-api")
                             (src "common")
                             (src "output")
                             (src "color")
                             (src "match")
                             (src "parallel")
                             (src "api")))))

(defsystem :grep/repl
  :description "grep program, as a function; no command line"
  :author "Arthur Miller <arthur.miller@live.com>"
  :licence "GPLv3.0"
  :version "0.1.0"
  :depends-on (:grep/api "conslib-common" "conslib-io" "cons-rg")
  :components ((:module "src"
                :serial t
                :components ((src "packages")
                             (src "options")
                             (src "walk")
                             (src "queue")
                             (src "driver")
                             (src "repl")))))

(defsystem :grep
  :description "grep program"
  :author "Arthur Miller <arthur.miller@live.com>"
  :licence "GPLv3.0"
  :version "0.1.0"
  :depends-on (:grep/repl "conslib-common" "conslib-cli" "cons-rg")
  :build-operation program-op
  :build-pathname "bin/grep"
  :entry-point "grep::main"
  :components ((:module "src"
                :serial t
                :components ((src "cli-options")
                             (src "main")))))
