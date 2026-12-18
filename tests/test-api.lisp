;;; test-api.lisp
;;; Copyright (C) 2026  Arthur Miller

;;; Checks GREP-STRING and GREP, which are grep from Lisp.
;;;
;;;   sbcl --script tests/test-api.lisp     from the directory grep/

(require :asdf)
(push (make-pathname :directory (butlast (pathname-directory *load-truename*))
                     :name nil :type nil)
      asdf:*central-registry*)
(let ((*compile-verbose* nil)
      (*load-verbose* nil)
      (*error-output* (make-broadcast-stream)))
  (asdf:load-system "cons-grep"))

(in-package :grep.api)

(defvar *checks* 0)
(defvar *failed* 0)

(defun check (what got wanted)
  (incf *checks*)
  (unless (equal got wanted)
    (incf *failed*)
    (format t "FAIL ~a: ~s, wanted ~s~%" what got wanted)))

(defun lines (&rest lines)
  (format nil "~{~a~%~}" lines))

(defun found (&rest arguments)
  (multiple-value-list (apply #'grep-string arguments)))

(defparameter *text* (lines "one" "Two" "three two" "" "a.c abc"))

(check "plain" (found "two" *text*) '(("three two") (3)))
(check "ignore-case" (found "two" *text* :ignore-case t)
       '(("Two" "three two") (2 3)))
(check "invert" (found "o" *text* :invert-match t) '(("" "a.c abc") (4 5)))
(check "nothing" (found "zzz" *text*) '(nil nil))
(check "no text" (found "a" "") '(nil nil))
(check "every line" (found "$" (lines "x" "")) '(("x" "") (1 2)))
(check "empty lines" (found "^$" *text*) '(("") (4)))
(check "last line open" (found "b" "a
b") '(("b") (2)))
(check "extended" (found "(one|abc)$" *text* :extended-regexp t)
       '(("one" "a.c abc") (1 5)))
(check "fixed" (found "a.c" (lines "abc" "a.c") :fixed-strings t) '(("a.c") (2)))
(check "word" (found "thre" *text* :word-regexp t) '(nil nil))
(check "whole line" (found "two" *text* :line-regexp t :ignore-case t)
       '(("Two") (2)))
(check "several" (found '("one" "abc") *text*) '(("one" "a.c abc") (1 5)))
(check "lines of one string" (found (lines "one" "abc") *text*)
       '(("one" "a.c abc") (1 5)))
(check "no patterns" (found '() *text*) '(nil nil))
(check "not ascii" (found "é+" (lines "café" "cafe") :extended-regexp t)
       '(("café") (1)))
(check "NUL" (found "b" (format nil "a~cb" (code-char 0)))
       (list (list (format nil "a~cb" (code-char 0))) '(1)))
(check "bad regexp"
       (handler-case (grep-string "(" "x" :extended-regexp t)
         (invalid-regexp () :refused))
       :refused)

(defvar *one* (namestring (merge-pathnames "api-one.tmp" *load-truename*)))
(defvar *two* (namestring (merge-pathnames "api-two.tmp" *load-truename*)))

(defun written (&rest arguments)
  "What GREP returns and writes."
  (let (status)
    (let ((text (with-output-to-string (s)
                  (setf status (apply #'grep:grep
                                      (append arguments (list :stream s)))))))
      (list status text))))

(unwind-protect
     (progn
       (with-open-file (s *one* :direction :output :external-format :utf-8)
         (write-string (lines "one" "two") s))
       (with-open-file (s *two* :direction :output :external-format :utf-8)
         (write-string (lines "three") s))
       (check "one file" (written "t" *one*) (list 0 (lines "two")))
       (check "numbers" (written "t" *one* :line-number t)
              (list 0 (lines "2:two")))
       (check "count" (written "o" *one* :count t) (list 0 (lines "2")))
       (check "no match" (written "zzz" *one*) '(1 ""))
       (check "two files" (written "t" (list *one* *two*))
              (list 0 (lines (format nil "~a:two" *one*)
                             (format nil "~a:three" *two*))))
       (check "count of two" (written "three" (list *one* *two*) :count t)
              (list 0 (lines (format nil "~a:0" *one*)
                             (format nil "~a:1" *two*))))
       (check "extended, ignore case"
              (written "ONE|THREE" (list *one* *two*)
                       :extended-regexp t :ignore-case t :no-filename t)
              (list 0 (lines "one" "three")))
       (check "only matching" (written "w." *one* :only-matching t)
              (list 0 (lines "wo")))
       (check "context" (written "one" *one* :after-context 1)
              (list 0 (lines "one" "two")))
       (check "files with matches"
              (written "t" (list *one* *two*) :files-with-matches t)
              (list 0 (lines *one* *two*)))
       (check "several patterns" (written '("one" "three") (list *one* *two*)
                                          :no-filename t)
              (list 0 (lines "one" "three")))
       (check "regexp keyword" (written nil *one* :regexp "two")
              (list 0 (lines "two")))
       (check "no file"
              (let ((*error-output* (make-broadcast-stream)))
                (written "x" "/nonexistent"))
              '(2 ""))
       (check "bad regexp"
              (let ((*error-output* (make-broadcast-stream)))
                (written "(" *one* :extended-regexp t))
              '(2 ""))
       (check "bad option"
              (handler-case (written "x" *one* :max-count "many")
                (conslib.common:usage-error () :usage))
              :usage)
       (check "no pattern"
              (handler-case (written nil *one*)
                (conslib.common:usage-error () :usage))
              :usage))
  (when (probe-file *one*) (delete-file *one*))
  (when (probe-file *two*) (delete-file *two*)))

(let* ((tmp (or (sb-ext:posix-getenv "TMPDIR") "/tmp"))
       (dir (sb-ext:parse-native-namestring
             (format nil "~a/grep-test-~d/" tmp (random 1000000))))
       (pats (merge-pathnames (sb-ext:parse-native-namestring "p[1].txt") dir))
       (in (merge-pathnames "in.txt" dir))
       (*default-pathname-defaults* dir))
  (ensure-directories-exist dir)
  (with-open-file (out pats :direction :output :if-exists :supersede)
    (write-line "two" out))
  (with-open-file (out in :direction :output :if-exists :supersede)
    (write-line "one" out)
    (write-line "two" out))
  (check "pattern file from the Lisp default directory"
         (with-output-to-string (s)
           (grep:grep nil "in.txt" :file "p[1].txt" :stream s))
         (lines "two"))
  (delete-file pats)
  (delete-file in)
  (sb-ext:delete-directory dir))

(format t "~d checks, ~d failed~%" *checks* *failed*)
(sb-ext:exit :code (if (zerop *failed*) 0 1))

;;; test-api.lisp ends here
