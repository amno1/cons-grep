;;; benchmark-rg.cl -- REPL benchmark: in-process cons-grep vs ripgrep (rg).
;;;
;;; Commentary:
;;;
;;; Uses trivial-benchmark to time in-process cons-grep (zero startup overhead)
;;; alongside ripgrep (rg) invoked as a subprocess (~1-2 ms Rust CLI startup).
;;; Because rg is not a Lisp library, use 3x3-rg.lisp for apples-to-apples cold
;;; CLI comparisons.
;;;
;;; Usage from REPL:
;;;   (asdf:load-system "cons-grep")
;;;   (asdf:load-system "trivial-benchmark")
;;;   (load "tests/bench/benchmark-rg.cl")
;;;   (grep-rg-benchmark:rg-suite :iterations 10)
;;;   (grep-rg-benchmark:rg-suite :only "defun" :threads 1 :report t)

(defpackage #:grep-rg-benchmark
  (:use #:cl)
  (:export #:*data-dir*
           #:*rg-bin*
           #:*cases*
           #:rg-suite))

(in-package #:grep-rg-benchmark)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (org.shirakumo.trivial-benchmark:add-nickname))

(defvar *rg-bin* (or (sb-ext:posix-getenv "RG_BIN") "/usr/bin/rg"))
(defvar *data-dir*
  (or (let ((d (sb-ext:posix-getenv "BENCH_DIR")))
        (when (and d (plusp (length d)))
          (if (char= (char d (1- (length d))) #\/)
              (pathname d)
              (pathname (concatenate 'string d "/")))))
      (merge-pathnames ".cache/consutils-bench/" (user-homedir-pathname))))

;; (label file pattern &key case-fold)
(defparameter *cases*
  '(("rand  defun          -c" "rand.txt" "defun")
    ("rand  zzzqqq         -c" "rand.txt" "zzzqqq")
    ("rand  alt-4          -c" "rand.txt" "(foo|bar|baz|qux)")
    ("rand  -i DEFUN       -c" "rand.txt" "DEFUN" :case-fold t)
    ("rand  [a-z]{20}x     -c" "rand.txt" "[a-z]{20}x")
    ("rand  ^$             -c" "rand.txt" "^$")
    ("rand  x$             -c" "rand.txt" "x$")
    ("rand  [0-9]+         -c" "rand.txt" "[0-9]+")
    ("rand  [[:digit:]]{4} -c" "rand.txt" "[[:digit:]]{4}")
    ("rand  \\b[a-z]+ing\\b -c" "rand.txt" "\\b[a-z]+ing\\b")
    ("rand  $              -c" "rand.txt" "$")
    ("src   defun          -c" "src.txt"  "defun")
    ("src   alt-4          -c" "src.txt"  "(foo|bar|baz|qux)")
    ("src   -i DEFUN       -c" "src.txt"  "DEFUN" :case-fold t)
    ("src   [0-9]+         -c" "src.txt"  "[0-9]+")
    ("rnd   a.{0,30}x      -c" "rnd"      "a.{0,30}x")))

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

(defun %run-cons (matcher path devnull-fd threads)
  (let ((out (grep.api::make-output :fd devnull-fd))
        (fd (sb-posix:open path sb-posix:o-rdonly))
        (nthreads (or threads (grep.driver::%threads))))
    (unwind-protect
         (grep.api:grep-fd matcher out fd nil nthreads)
      (sb-posix:close fd))))

(defun %run-rg (path pattern case-fold single-thread tmp-path)
  (let* ((args (append '("-c" "--no-heading" "--color=never")
                       (when single-thread '("-j" "1"))
                       (when case-fold '("-i"))
                       (list "-e" pattern path)))
         (proc (sb-ext:run-program *rg-bin* args
                                   :search nil
                                   :output tmp-path
                                   :if-output-exists :supersede
                                   :error *error-output*)))
    (when (> (sb-ext:process-exit-code proc) 1)
      (error "rg failed with exit code ~d" (sb-ext:process-exit-code proc)))))

(defun %sample (fn &key (iterations 10) (warmup 2))
  (let ((timer (make-instance 'tb:timer))
        (times '())
        (inv-tps (/ 1d0 (float internal-time-units-per-second 1d0))))
    (loop repeat warmup do (funcall fn))
    (loop repeat iterations do
      (tb:with-sampling (timer)
        (let ((t0 (get-internal-real-time)))
          (funcall fn)
          (push (* (max 1 (- (get-internal-real-time) t0)) inv-tps) times))))
    (values timer (%median times) (reduce #'min times))))

(defun %rg-version ()
  (let ((out (with-output-to-string (s)
               (ignore-errors
                (sb-ext:run-program *rg-bin* '("--version") :search nil :output s)))))
    (or (with-input-from-string (in out) (read-line in nil)) *rg-bin*)))

(defun rg-suite (&key (iterations 10) (warmup 2) (only "")
                      (tier (cons-re:detect-simd-tier))
                      (report nil) (data-dir *data-dir*)
                      out-file)
  "Benchmark in-process cons-grep (1t & auto) against ripgrep subprocess (1t & auto).
Prints results to stdout and optionally writes them to OUT-FILE."
  (declare (optimize (speed 1) (safety 1) (debug 2)))
  (let ((devnull (sb-posix:open "/dev/null" sb-posix:o-wronly))
        (tmp (format nil "/tmp/grep-repl-rg-~d.out" (sb-posix:getpid)))
        (rows '())
        (cons-re:*simd-tier* tier))
    (unwind-protect
         (loop for (name file pattern . keys) in *cases*
               when (search only name)
                 do (let* ((path (namestring (truename (merge-pathnames file data-dir))))
                           (bytes (%file-byte-size path))
                           (cf (getf keys :case-fold))
                           (matcher (grep.api::make-matcher (list pattern)
                                                            :dialect :ere
                                                            :case-fold cf
                                                            :quiet t
                                                            :text :binary
                                                            :dfa :auto)))
                      (multiple-value-bind (t-rg1 m-rg1)
                          (%sample (lambda () (%run-rg path pattern cf t tmp))
                                   :iterations iterations :warmup warmup)
                        (multiple-value-bind (t-rg m-rg)
                            (%sample (lambda () (%run-rg path pattern cf nil tmp))
                                     :iterations iterations :warmup warmup)
                          (multiple-value-bind (t-c1 m-c1)
                              (%sample (lambda () (%run-cons matcher path devnull 1))
                                       :iterations iterations :warmup warmup)
                            (multiple-value-bind (t-c m-c)
                                (%sample (lambda () (%run-cons matcher path devnull nil))
                                         :iterations iterations :warmup warmup)
                              (when report
                                (format t "~%--- ~a (cons-1t) ---~%" name) (tb:report t-c1)
                                (format t "~%--- ~a (cons-mt) ---~%" name) (tb:report t-c)
                                (format t "~%--- ~a (rg-1t) ---~%" name) (tb:report t-rg1)
                                (format t "~%--- ~a (rg-mt) ---~%" name) (tb:report t-rg))
                              (push (list name
                                          (/ bytes 1d6 m-rg1)
                                          (/ bytes 1d6 m-rg)
                                          (/ bytes 1d6 m-c1)
                                          (/ bytes 1d6 m-c))
                                    rows)))))))
      (ignore-errors (delete-file tmp))
      (sb-posix:close devnull))
    (setf rows (nreverse rows))
    (let ((text
            (with-output-to-string (s)
              (format s "grep REPL benchmark: in-process cons-grep (~a) vs ripgrep subprocess (~a)~%"
                      tier (%rg-version))
              (format s "(trivial-benchmark, ~d iters, ~d warmup; MB/s = 10^6 B/s; warm OS cache)~%"
                      iterations warmup)
              (format s "NOTE: cons-grep runs in-process (zero startup); rg runs as a subprocess to temp file.~%")
              (format s "      For apples-to-apples cold CLI comparison, use tests/bench/3x3-rg.lisp.~%~%")
              (format s "~28a ~9a ~9a ~9a ~9a ~9a ~9a~%"
                      "case" "rg-1t" "rg" "cons-1t" "cons" "1t/rg1t" "cons/rg")
              (let ((r-1t '()) (r-mt '()))
                (dolist (row rows)
                  (destructuring-bind (name rg1 rg c1 co) row
                    (push (/ c1 (max 1d-9 rg1)) r-1t)
                    (push (/ co (max 1d-9 rg)) r-mt)
                    (format s "~28a ~9,1f ~9,1f ~9,1f ~9,1f ~8,2fx ~8,2fx~%"
                            name rg1 rg c1 co
                            (/ c1 (max 1d-9 rg1))
                            (/ co (max 1d-9 rg)))))
                (when rows
                  (format s "~%~28a ~9a ~9a ~9a ~9a ~8,2fx ~8,2fx~%"
                          (format nil "geomean (~d cases)" (length rows))
                          "" "" "" ""
                          (%geomean r-1t) (%geomean r-mt)))))))
      (write-string text)
      (when out-file
        (with-open-file (s out-file :direction :output :if-exists :supersede)
          (write-string text s))))
    (values)))
