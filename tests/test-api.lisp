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
  (asdf:load-system "grep/api"))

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
(check "invert" (found "o" *text* :invert t) '(("" "a.c abc") (4 5)))
(check "nothing" (found "zzz" *text*) '(nil nil))
(check "no text" (found "a" "") '(nil nil))
(check "every line" (found "$" (lines "x" "")) '(("x" "") (1 2)))
(check "empty lines" (found "^$" *text*) '(("") (4)))
(check "last line open" (found "b" "a
b") '(("b") (2)))
(check "extended" (found "(one|abc)$" *text* :regexp-extended t)
       '(("one" "a.c abc") (1 5)))
(check "fixed" (found "a.c" (lines "abc" "a.c") :fixed t) '(("a.c") (2)))
(check "word" (found "thre" *text* :word t) '(nil nil))
(check "whole line" (found "two" *text* :whole-line t :ignore-case t)
       '(("Two") (2)))
(check "several" (found '("one" "abc") *text*) '(("one" "a.c abc") (1 5)))
(check "lines of one string" (found (lines "one" "abc") *text*)
       '(("one" "a.c abc") (1 5)))
(check "no patterns" (found '() *text*) '(nil nil))
(check "not ascii" (found "é+" (lines "café" "cafe") :regexp-extended t)
       '(("café") (1)))
(check "NUL" (found "b" (format nil "a~cb" (code-char 0)))
       (list (list (format nil "a~cb" (code-char 0))) '(1)))
(check "bad regexp"
       (handler-case (grep-string "(" "x" :regexp-extended t)
         (invalid-regexp () :refused))
       :refused)

(defvar *one* (namestring (merge-pathnames "api-one.tmp" *load-truename*)))
(defvar *two* (namestring (merge-pathnames "api-two.tmp" *load-truename*)))

(defun written (&rest arguments)
  "What GREP returns and writes."
  (let (any)
    (let ((text (with-output-to-string (s)
                  (setf any (apply #'grep (append arguments
                                                  (list :stream s)))))))
      (list any text))))

(unwind-protect
     (progn
       (with-open-file (s *one* :direction :output :external-format :utf-8)
         (write-string (lines "one" "two") s))
       (with-open-file (s *two* :direction :output :external-format :utf-8)
         (write-string (lines "three") s))
       (check "one file" (written "t" *one*) (list t (lines "two")))
       (check "numbers" (written "t" *one* :line-numbers t)
              (list t (lines "2:two")))
       (check "count" (written "o" *one* :count t) (list t (lines "2")))
       (check "no match" (written "zzz" *one*) '(nil ""))
       (check "two files" (written "t" (list *one* *two*))
              (list t (lines (format nil "~a:two" *one*)
                             (format nil "~a:three" *two*))))
       (check "count of two" (written "three" (list *one* *two*) :count t)
              (list t (lines (format nil "~a:0" *one*)
                             (format nil "~a:1" *two*))))
       (check "no file"
              (handler-case (grep "x" "/nonexistent")
                (file-error () :refused))
              :refused))
  (when (probe-file *one*) (delete-file *one*))
  (when (probe-file *two*) (delete-file *two*)))

(format t "~d checks, ~d failed~%" *checks* *failed*)
(sb-ext:exit :code (if (zerop *failed*) 0 1))

;;; test-api.lisp ends here
