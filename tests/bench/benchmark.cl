;;; benchmark.cl
;;; Copyright (C) 2026  Arthur Miller
;;;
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
;;;
;;; In-process REPL benchmarks for cons-grep using trivial-benchmark (no SBCL
;;; startup overhead).  Compares runtime cons-re SIMD tiers (:scalar, :swar,
;;; :avx2, :avx512) without recompiling.
;;;
;;; Usage from REPL:
;;;   (asdf:load-system "cons-grep")
;;;   (asdf:load-system "trivial-benchmark")
;;;   (load "tests/bench/benchmark.cl")
;;;   (grep-benchmark:grep-suite :iterations 10)
;;;   (grep-benchmark:grep-suite :only "defun" :tiers '(:scalar :swar :avx512) :report t)
;;;   (grep-benchmark:grep-simple "~/.cache/consutils-bench/rand.txt"
;;;                               "[0-9]+" :extended-regexp t :iterations 20)

;;; Code:

(defpackage #:grep-benchmark
  (:use #:cl)
  (:export #:*data-dir*
           #:*cases*
           #:grep-simple
           #:grep-suite))

(in-package #:grep-benchmark)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (org.shirakumo.trivial-benchmark:add-nickname))

(defvar *data-dir*
  (or (let ((d (sb-ext:posix-getenv "BENCH_DIR")))
        (when (and d (plusp (length d)))
          (if (char= (char d (1- (length d))) #\/)
              (pathname d)
              (pathname (concatenate 'string d "/")))))
      (merge-pathnames ".cache/consutils-bench/" (user-homedir-pathname))))

;; (label file pattern &key dialect case-fold fixed quiet dfa)
(defparameter *cases*
  '(("rand  defun          -c" "rand.txt" "defun"             :dialect :ere :quiet t)
    ("rand  zzzqqq         -c" "rand.txt" "zzzqqq"            :dialect :ere :quiet t)
    ("rand  alt-4          -c" "rand.txt" "(foo|bar|baz|qux)" :dialect :ere :quiet t)
    ("rand  -i DEFUN       -c" "rand.txt" "DEFUN"             :dialect :ere :case-fold t :quiet t)
    ("rand  [a-z]{20}x     -c" "rand.txt" "[a-z]{20}x"        :dialect :ere :quiet t)
    ("rand  ^$             -c" "rand.txt" "^$"                :dialect :ere :quiet t)
    ("rand  x$             -c" "rand.txt" "x$"                :dialect :ere :quiet t)
    ("rand  [0-9]+         -c" "rand.txt" "[0-9]+"            :dialect :ere :quiet t)
    ("rand  [[:digit:]]{4} -c" "rand.txt" "[[:digit:]]{4}"    :dialect :ere :quiet t)
    ("rand  \\b[a-z]+ing\\b -c" "rand.txt" "\\b[a-z]+ing\\b"  :dialect :ere :quiet t)
    ("rand  $              -c" "rand.txt" "$"                 :dialect :ere :quiet t)
    ("src   defun          -c" "src.txt"  "defun"             :dialect :ere :quiet t)
    ("src   alt-4          -c" "src.txt"  "(foo|bar|baz|qux)" :dialect :ere :quiet t)
    ("src   -i DEFUN       -c" "src.txt"  "DEFUN"             :dialect :ere :case-fold t :quiet t)
    ("src   [0-9]+         -c" "src.txt"  "[0-9]+"            :dialect :ere :quiet t)
    ("rnd   a.{0,30}x      -c" "rnd"      "a.{0,30}x"         :dialect :ere :quiet t)))

(defun %file-byte-size (path)
  (with-open-file (s path :element-type '(unsigned-byte 8))
    (file-length s)))

(defun %median (numbers)
  (let* ((sorted (sort (copy-list numbers) #'<))
         (n (length sorted))
         (mid (floor n 2)))
    (if (oddp n)
        (nth mid sorted)
        (* 0.5d0 (+ (nth (1- mid) sorted) (nth mid sorted))))))

(defun %geomean (ratios)
  (exp (/ (reduce #'+ (mapcar (lambda (x) (log (max 1d-9 (float x 1d0)))) ratios))
          (max 1 (length ratios)))))

(defun %default-tiers ()
  (let ((compiled (cons-re:compiled-tiers)))
    (loop for tier in '(:scalar :swar :avx2 :avx512)
          when (member tier compiled)
            collect tier)))

(defun %grep-file-once (matcher out path threads)
  (let ((fd (sb-posix:open path sb-posix:o-rdonly)))
    (unwind-protect
         (grep.api:grep-fd matcher out fd nil threads)
      (sb-posix:close fd))))

(defun %sample-matcher (matcher path devnull-fd tier
                        &key (iterations 10) (warmup 2) (threads 1))
  "Benchmark MATCHER on PATH writing to DEVNULL-FD with CONS-RE:*SIMD-TIER* = TIER.
Returns (VALUES TIMER MEDIAN-SEC BEST-SEC CONSED-PER-ITER COUNT)."
  (declare (optimize (speed 1) (safety 1) (debug 2)))
  (let ((cons-re:*simd-tier* tier)
        (out (grep.api::make-output :fd devnull-fd))
        (timer (make-instance 'tb:timer))
        (times '())
        (consed 0)
        (count 0)
        (inv-tps (/ 1d0 (float internal-time-units-per-second 1d0))))
    (loop repeat warmup do (setf count (%grep-file-once matcher out path threads)))
    (loop repeat iterations do
      (tb:with-sampling (timer)
        (let ((c0 (sb-ext:get-bytes-consed))
              (t0 (get-internal-real-time)))
          (setf count (%grep-file-once matcher out path threads))
          (let ((dt (max 1 (- (get-internal-real-time) t0)))
                (dc (- (sb-ext:get-bytes-consed) c0)))
            (incf consed dc)
            (push (* dt inv-tps) times)))))
    (values timer
            (%median times)
            (reduce #'min times)
            (round consed iterations)
            count)))

(defun grep-simple (file-path pattern &key extended-regexp ignore-case fixed-strings
                                           (quiet t) (dfa :auto)
                                           (iterations 10) (warmup 2)
                                           (tier (cons-re:detect-simd-tier))
                                           (threads 1) (report t))
  "Benchmark grep PATTERN on FILE-PATH in-process using runtime TIER."
  (declare (optimize (speed 1) (safety 1) (debug 2)))
  (let* ((path (namestring (truename file-path)))
         (bytes (%file-byte-size path))
         (cons-re:*simd-tier* tier)
         (matcher (grep.api::make-matcher (list pattern)
                                          :dialect (if (and extended-regexp (not fixed-strings))
                                                       :ere :bre)
                                          :fixed fixed-strings
                                          :case-fold ignore-case
                                          :quiet quiet
                                          :text :binary
                                          :dfa dfa))
         (devnull (sb-posix:open "/dev/null" sb-posix:o-wronly)))
    (unwind-protect
         (multiple-value-bind (timer med best consed count)
             (%sample-matcher matcher path devnull tier
                              :iterations iterations :warmup warmup
                              :threads threads)
           (format t "~%=== grep ~s on '~a' (~,2f MB, tier=~a, threads=~d, count=~d, ~d iters) ===~%"
                   pattern path (/ bytes 1d6) tier threads count iterations)
           (format t "median: ~,2f ms (~,1f MB/s) | best: ~,2f ms (~,1f MB/s) | consed/iter: ~:d B~%"
                   (* med 1d3) (/ bytes 1d6 med)
                   (* best 1d3) (/ bytes 1d6 best)
                   consed)
           (when report
             (tb:report timer))
           (values timer med best consed count))
      (sb-posix:close devnull))))

(defun grep-suite (&key (iterations 10) (warmup 2) (only "")
                        (tiers (%default-tiers)) (threads 1)
                        (report nil) (data-dir *data-dir*))
  "Benchmark all cases in *CASES* (filtered by substring ONLY) in-process.
Compares every tier in TIERS (default: all compiled tiers) using median MB/s
and checks that every tier reports the exact same match count."
  (declare (optimize (speed 1) (safety 1) (debug 2)))
  (let ((devnull (sb-posix:open "/dev/null" sb-posix:o-wronly))
        (rows '())
        (tier-list (remove-if-not (lambda (tr) (member tr (cons-re:compiled-tiers)))
                                  tiers)))
    (when (null tier-list)
      (error "No compiled tiers in ~s" tiers))
    (unwind-protect
         (loop for (name file pattern . keys) in *cases*
               when (search only name)
                 do (let* ((path (namestring (truename (merge-pathnames file data-dir))))
                           (bytes (%file-byte-size path))
                           (results '())
                           (ref-count nil))
                      (dolist (tier tier-list)
                        (let* ((cons-re:*simd-tier* tier)
                               (matcher (grep.api::make-matcher
                                         (list pattern)
                                         :dialect (or (getf keys :dialect) :ere)
                                         :fixed (getf keys :fixed)
                                         :case-fold (getf keys :case-fold)
                                         :quiet (getf keys :quiet t)
                                         :text :binary
                                         :dfa (or (getf keys :dfa) :auto))))
                          (multiple-value-bind (timer med best consed count)
                              (%sample-matcher matcher path devnull tier
                                               :iterations iterations :warmup warmup
                                               :threads threads)
                            (if ref-count
                                (unless (= count ref-count)
                                  (error "Match count mismatch on ~a (~a): ~d vs ~d"
                                         name tier count ref-count))
                                (setf ref-count count))
                            (when report
                              (format t "~%--- ~a (tier=~a, count=~d) ---~%" name tier count)
                              (tb:report timer))
                            (push (list tier (/ bytes 1d6 med) (/ bytes 1d6 best) consed)
                                  results))))
                      (push (cons name (nreverse results)) rows)))
      (sb-posix:close devnull))
    (setf rows (nreverse rows))
    (format t "~%grep REPL benchmark (trivial-benchmark, threads=~d, ~d iters, ~d warmup; MB/s = 10^6 B/s)~%"
            threads iterations warmup)
    (format t "~28a" "case")
    (dolist (tier tier-list)
      (format t " ~9a" (string-downcase (symbol-name tier))))
    (when (and (member :scalar tier-list) (member :swar tier-list))
      (format t " ~9a" "swar/sc"))
    (let ((top (first (last tier-list))))
      (when (and (member :swar tier-list) (not (eq top :swar)))
        (format t " ~9a" (format nil "~a/swar" (string-downcase (symbol-name top))))))
    (terpri)
    (let ((r-swar-sc '())
          (r-top-swar '())
          (top (first (last tier-list))))
      (dolist (row rows)
        (destructuring-bind (name . results) row
          (format t "~28a" name)
          (dolist (entry results)
            (format t " ~9,1f" (second entry)))
          (let ((sc (second (assoc :scalar results)))
                (sw (second (assoc :swar results)))
                (tp (second (assoc top results))))
            (when (and sc sw)
              (let ((ratio (/ sw (max 1d-9 sc))))
                (push ratio r-swar-sc)
                (format t " ~8,2fx" ratio)))
            (when (and sw tp (not (eq top :swar)))
              (let ((ratio (/ tp (max 1d-9 sw))))
                (push ratio r-top-swar)
                (format t " ~8,2fx" ratio))))
          (terpri)))
      (when (and rows (or r-swar-sc r-top-swar))
        (format t "~%~28a" (format nil "geomean (~d cases)" (length rows)))
        (dolist (tier tier-list)
          (declare (ignore tier))
          (format t " ~9a" ""))
        (when r-swar-sc
          (format t " ~8,2fx" (%geomean r-swar-sc)))
        (when r-top-swar
          (format t " ~8,2fx" (%geomean r-top-swar)))
        (terpri)))
    (values)))

;;; benchmark.cl ends here
