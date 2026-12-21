;;;; cons-grep/tests/bench/3x3.lisp -- 3x3 CLI benchmark for cons-grep.
;;;;
;;;; Compares GNU grep, single-thread cons-grep (GREP_THREADS=1), scalar
;;;; (CONS_RE_SIMD=scalar), SWAR (CONS_RE_SIMD=swar), and AVX-512 cons-grep
;;;; (bin/grep) using cold CLI subprocess invocations:
;;;;   - 3 sets of 3 runs; per set, keep the best (highest MB/s) of the 3 runs;
;;;;     report the median of the 3 set bests.
;;;;   - Rotates contender order by (mod (+ set run) N) per run.
;;;;   - Verifies exact md5sum stdout parity across all contenders.
;;;;
;;;; Environment:
;;;;   GREP_BIN   path to cons-grep bin/grep (default: ../../bin/grep)
;;;;   GNU_GREP   path to GNU grep (default: /usr/bin/grep)
;;;;   BENCH_DIR  data directory with rand.txt/src.txt/rnd
;;;;              (default: ~/.cache/consutils-bench/)
;;;;   ROUNDS     timed invocations per case per worker pass (default: 1)
;;;;   ONLY       optional substring filter on case names
;;;;   CPU        optional core pin for taskset -c $CPU
;;;;
;;;; Usage:
;;;;   sbcl --script tests/bench/3x3.lisp [OUTPUT-FILE]

(require :sb-posix)

(defparameter *sets* 3)
(defparameter *runs* 3)
(defparameter *rounds*
  (max 1 (parse-integer (or (sb-ext:posix-getenv "ROUNDS") "1"))))
(defparameter *here* (directory-namestring *load-truename*))
(defparameter *lisp*
  (or (sb-ext:posix-getenv "LISP")
      (namestring
       (merge-pathnames "repos/sbcl-512/run-sbcl.sh" (user-homedir-pathname)))))
(defparameter *grep-bin*
  (or (sb-ext:posix-getenv "GREP_BIN")
      (namestring (truename (merge-pathnames "../../bin/grep" *here*)))))
(defparameter *gnu-grep* (or (sb-ext:posix-getenv "GNU_GREP") "/usr/bin/grep"))
(defparameter *data-dir*
  (or (sb-ext:posix-getenv "BENCH_DIR")
      (namestring (merge-pathnames ".cache/consutils-bench/" (user-homedir-pathname)))))

(defparameter *impls*
  '((:gnu    "gnu")
    (:single "1t")
    (:scalar "scalar")
    (:swar   "swar")
    (:avx512 "avx512")))

(defun split-tabs (line)
  (loop with start = 0
        for pos = (position #\Tab line :start start)
        collect (subseq line start pos)
        while pos do (setf start (1+ pos))))

(defun strip-env (prefixes env)
  (remove-if (lambda (entry)
               (some (lambda (prefix)
                       (let ((n (length prefix)))
                         (and (>= (length entry) n)
                              (string= entry prefix :end1 n))))
                     prefixes))
             env))

(defun run-worker (impl-key &key verify)
  "Run one worker: when VERIFY is true, return (VALUES TABLE NAMES) mapping
case -> md5; otherwise mapping case -> mb/s."
  (let* ((cpu (sb-ext:posix-getenv "CPU"))
         (program (if cpu "taskset" *lisp*))
         (args (append (when cpu (list "-c" cpu *lisp*))
                       (list "--noinform" "--non-interactive" "--no-userinit"
                             "--load"
                             (concatenate 'string *here* "3x3-worker.lisp"))))
         (base-env (strip-env '("IMPL=" "GREP_BIN=" "GNU_GREP=" "BENCH_DIR="
                                "VERIFY=" "ROUNDS=" "LC_ALL=")
                              (sb-ext:posix-environ)))
         (env (append (list (format nil "IMPL=~(~a~)" impl-key)
                            (format nil "GREP_BIN=~a" *grep-bin*)
                            (format nil "GNU_GREP=~a" *gnu-grep*)
                            (format nil "BENCH_DIR=~a" *data-dir*)
                            (format nil "ROUNDS=~d" *rounds*)
                            "LC_ALL=C.UTF-8")
                      (when verify (list "VERIFY=1"))
                      base-env))
         (errors (make-string-output-stream))
         (output (with-output-to-string (out)
                   (sb-ext:run-program program args :output out :error errors
                                                    :search t :environment env)))
         (table (make-hash-table :test 'equal))
         (names '()))
    (with-input-from-string (in output)
      (loop for line = (read-line in nil) while line
            do (let ((parts (split-tabs line)))
                 (when (= (length parts) 2)
                   (push (first parts) names)
                   (setf (gethash (first parts) table)
                         (if verify
                             (second parts)
                             (let ((*read-default-float-format* 'double-float))
                               (read-from-string (second parts)))))))))
    (when (zerop (hash-table-count table))
      (error "worker ~a printed no results; stderr:~%~a"
             impl-key (get-output-stream-string errors)))
    (values table (nreverse names))))

(defun median (numbers)
  (nth (floor (length numbers) 2) (sort (copy-list numbers) #'<)))

(defun verify-all ()
  "Verify exact md5sum stdout parity across all contenders once before timing."
  (let ((sums (make-hash-table :test 'equal)))
    (format *error-output* "  verifying md5sum parity...~%")
    (dolist (impl *impls*)
      (multiple-value-bind (table names)
          (run-worker (first impl) :verify t)
        (declare (ignore names))
        (maphash (lambda (name sum)
                   (let ((old (gethash name sums)))
                     (when (and old (string/= old sum))
                       (error "output md5 mismatch on ~a (~a): ~a vs ~a"
                              name (first impl) sum old))
                     (setf (gethash name sums) sum)))
                 table)))))

(defun run-set (set)
  (let ((runs (mapcar (lambda (i) (cons (first i) '())) *impls*))
        (names '())
        (n (length *impls*)))
    (dotimes (r *runs*)
      (format *error-output* "  set ~D/~D run ~D/~D~%"
              (1+ set) *sets* (1+ r) *runs*)
      (let ((k (mod (+ set r) n)))
        (dolist (impl (append (nthcdr k *impls*) (subseq *impls* 0 k)))
          (multiple-value-bind (table order)
              (run-worker (first impl))
            (setf names order)
            (push table (cdr (assoc (first impl) runs)))))))
    (values runs names)))

(defun best-of (tables names)
  (let ((best (make-hash-table :test 'equal)))
    (dolist (name names best)
      (setf (gethash name best)
            (reduce #'max (mapcar (lambda (table) (gethash name table))
                                  tables))))))

(defun measure ()
  (verify-all)
  (let ((set-bests (mapcar (lambda (i) (cons (first i) '())) *impls*))
        (names '()))
    (dotimes (set *sets*)
      (multiple-value-bind (runs order) (run-set set)
        (setf names order)
        (dolist (impl *impls*)
          (push (best-of (cdr (assoc (first impl) runs)) names)
                (cdr (assoc (first impl) set-bests))))))
    (values set-bests names)))

(defun median-and-spread (set-bests impl name)
  (let ((vals (mapcar (lambda (m) (gethash name m))
                      (cdr (assoc impl set-bests)))))
    (values (median vals)
            (* 100 (/ (- (reduce #'max vals) (reduce #'min vals))
                      (max 1d-9 (median vals)))))))

(defun geomean (ratios)
  (exp (/ (reduce #'+ (mapcar (lambda (x) (log (max 1d-9 (float x 1d0)))) ratios))
          (max 1 (length ratios)))))

(defun case-line (set-bests name)
  (multiple-value-bind (gnu gnu-sp) (median-and-spread set-bests :gnu name)
    (multiple-value-bind (t1 t1-sp) (median-and-spread set-bests :single name)
      (multiple-value-bind (sc sc-sp) (median-and-spread set-bests :scalar name)
        (multiple-value-bind (sw sw-sp) (median-and-spread set-bests :swar name)
          (multiple-value-bind (a512 a512-sp) (median-and-spread set-bests :avx512 name)
            (format nil "~28a ~8,1f ~8,1f ~8,1f ~8,1f ~8,1f ~7,2fx ~7,2fx ~7,2fx ~6,1f"
                    name gnu t1 sc sw a512
                    (/ a512 (max 1d-9 gnu))
                    (/ sw (max 1d-9 sc))
                    (/ a512 (max 1d-9 sw))
                    (max gnu-sp t1-sp sc-sp sw-sp a512-sp))))))))

(defun geomean-line (label set-bests names)
  (let ((r-gnu '()) (r-sw-sc '()) (r-a512-sw '()))
    (dolist (name names)
      (let ((gnu  (median-and-spread set-bests :gnu name))
            (sc   (median-and-spread set-bests :scalar name))
            (sw   (median-and-spread set-bests :swar name))
            (a512 (median-and-spread set-bests :avx512 name)))
        (push (/ a512 (max 1d-9 gnu)) r-gnu)
        (push (/ sw (max 1d-9 sc)) r-sw-sc)
        (push (/ a512 (max 1d-9 sw)) r-a512-sw)))
    (format nil "~28a ~8a ~8a ~8a ~8a ~8a ~7,2fx ~7,2fx ~7,2fx"
            label "" "" "" "" ""
            (geomean r-gnu) (geomean r-sw-sc) (geomean r-a512-sw))))

(defun gnu-version-line ()
  (let ((out (with-output-to-string (s)
               (ignore-errors
                (sb-ext:run-program *gnu-grep* '("--version")
                                    :search nil :output s)))))
    (or (with-input-from-string (in out) (read-line in nil))
        *gnu-grep*)))

(defun machine-cpu-line ()
  (or (ignore-errors
       (with-open-file (s "/proc/cpuinfo")
         (loop for line = (read-line s nil) while line
               when (eql 0 (search "model name" line))
                 return (string-trim '(#\Space #\Tab)
                                     (subseq line (1+ (position #\: line)))))))
      "unknown CPU"))

(defun cpu-governor-line ()
  (or (ignore-errors
       (with-open-file (s "/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor")
         (string-trim '(#\Space #\Tab #\Newline) (read-line s nil ""))))
      "unknown"))

(defun report-lines (set-bests names)
  (list*
   "grep CLI, 3 sets x 3 runs: median of per-set best (MB/s)"
   "(MB/s = 10^6 bytes/s of input; LC_ALL=C.UTF-8; output written to file)"
   (format nil "gnu:    ~a (~a)" *gnu-grep* (gnu-version-line))
   (format nil "1t:     ~a (GREP_THREADS=1)" *grep-bin*)
   (format nil "scalar: ~a (CONS_RE_SIMD=scalar)" *grep-bin*)
   (format nil "swar:   ~a (CONS_RE_SIMD=swar)" *grep-bin*)
   (format nil "avx512: ~a" *grep-bin*)
   (format nil "data:   ~a" *data-dir*)
   (format nil "lisp:   ~a" *lisp*)
   ""
   (format nil "~28a ~8a ~8a ~8a ~8a ~8a ~8a ~8a ~8a ~7a"
           "case" "gnu" "1t" "scalar" "swar" "avx512"
           "a512/gnu" "swar/sc" "a512/sw" "spread%")
   (append
    (mapcar (lambda (name) (case-line set-bests name)) names)
    (list "")
    (when names
      (list (geomean-line (format nil "geomean (all ~d)" (length names))
                          set-bests names)))
    (list
     ""
     "a512/gnu = avx512 / gnu; swar/sc = swar / scalar; a512/sw = avx512 / swar."
     "spread%  = largest difference between 3 set bests relative to median (noisiest column)."
     ""
     "----------------------------------------------------------------------------------------------------"
     "BENCHMARK LIMITS (read before citing any ratio):"
     (format nil "  * CPU: ~a (governor: ~a, pin: ~a)"
             (machine-cpu-line) (cpu-governor-line)
             (or (sb-ext:posix-getenv "CPU") "none"))
     (format nil "  * Rounds/pass: ~d" *rounds*)
     "  * Measurement: full cold CLI subprocess wall time (includes SBCL image startup"
     "    vs ~0.4 ms for GNU grep, which compresses ratios on fast runs)."
     "  * Output: written to a temp file (GNU grep short-circuits on /dev/null)."
     "  * Cache: warm OS page cache; exact md5sum stdout parity verified before timing."
     "----------------------------------------------------------------------------------------------------"))))

(defun main (out-file)
  (multiple-value-bind (set-bests names) (measure)
    (let ((text (format nil "~{~a~%~}" (report-lines set-bests names))))
      (write-string text)
      (when out-file
        (with-open-file (s out-file :direction :output
                                    :if-exists :supersede)
          (write-string text s))))))

(let ((args (cdr sb-ext:*posix-argv*)))
  (main (first args)))
