;;;; cons-grep/tests/bench/3x3-hypergrep.lisp -- 3x3 CLI benchmark: cons-grep vs hypergrep.
;;;;
;;;; Compares GNU grep, hypergrep (1t and auto), and cons-grep (1t and auto)
;;;; using cold CLI subprocess invocations:
;;;;   - 3 sets of 3 runs; per set, keep the best (highest MB/s) of the 3 runs;
;;;;     report the median of the 3 set bests.
;;;;   - Rotates contender order by (mod (+ set run) N) per run.
;;;;   - Verifies exact match count parity across all contenders before timing
;;;;     (normalizing empty -c output on 0 matches to "0").
;;;;
;;;; Environment:
;;;;   GREP_BIN   path to cons-grep bin/grep (default: ../../bin/grep)
;;;;   GNU_GREP   path to GNU grep (default: /usr/bin/grep)
;;;;   HGREP_BIN  path to hypergrep hgrep
;;;;              (default: ~/repos/hypergrep/build/hgrep)
;;;;   BENCH_DIR  data directory with rand.txt/src.txt/rnd
;;;;              (default: ~/.cache/consutils-bench/)
;;;;   ROUNDS     timed invocations per case per worker pass (default: 1)
;;;;   ONLY       optional substring filter on case names
;;;;   CPU        optional core pin for taskset -c $CPU
;;;;
;;;; Usage:
;;;;   sbcl --script tests/bench/3x3-hypergrep.lisp [OUTPUT-FILE]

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
(defparameter *hgrep-bin*
  (or (sb-ext:posix-getenv "HGREP_BIN")
      (namestring (merge-pathnames "repos/hypergrep/build/hgrep"
                                   (user-homedir-pathname)))))
(defparameter *data-dir*
  (or (sb-ext:posix-getenv "BENCH_DIR")
      (namestring (merge-pathnames ".cache/consutils-bench/" (user-homedir-pathname)))))

(defparameter *impls*
  '((:gnu     "gnu")
    (:hg-1t   "hg-1t")
    (:hg      "hg")
    (:cons-1t "cons-1t")
    (:cons    "cons")))

(defun split-tabs (line)
  (loop with start = 0
        for pos = (position #\Tab line :start start)
        collect (subseq line start pos)
        while pos do (setf start (1+ pos))))

(defun clean-env (overrides)
  (let* ((prefixes (mapcar (lambda (kv)
                             (concatenate 'string (car kv) "="))
                           overrides))
         (kept (remove-if (lambda (entry)
                            (some (lambda (pfx)
                                    (let ((n (length pfx)))
                                      (and (>= (length entry) n)
                                           (string= entry pfx :end1 n))))
                                  prefixes))
                          (sb-ext:posix-environ))))
    (append (mapcar (lambda (kv) (format nil "~a=~a" (car kv) (cdr kv))) overrides)
            kept)))

(defun run-worker (impl &key verify)
  (let* ((cpu (sb-ext:posix-getenv "CPU"))
         (program (if cpu "taskset" *lisp*))
         (args (append (when cpu (list "-c" cpu *lisp*))
                       (list "--noinform" "--non-interactive" "--no-userinit"
                             "--load" (concatenate 'string *here* "3x3-hypergrep-worker.lisp"))))
         (overrides (append (list (cons "IMPL" (format nil "~(~a~)" impl))
                                  (cons "GREP_BIN" *grep-bin*)
                                  (cons "GNU_GREP" *gnu-grep*)
                                  (cons "HGREP_BIN" *hgrep-bin*)
                                  (cons "BENCH_DIR" *data-dir*)
                                  (cons "ROUNDS" (princ-to-string *rounds*)))
                            (when verify (list (cons "VERIFY" "1")))))
         (env (clean-env overrides))
         (errors (make-string-output-stream))
         (output (with-output-to-string (out)
                   (let ((proc (sb-ext:run-program program args
                                                   :output out :error errors
                                                   :search t :environment env)))
                     (unless (zerop (sb-ext:process-exit-code proc))
                       (error "worker ~a failed (exit ~d); stderr:~%~a"
                              impl (sb-ext:process-exit-code proc)
                              (get-output-stream-string errors))))))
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
             impl (get-output-stream-string errors)))
    (values table (nreverse names))))

(defun verify-parity ()
  (format *error-output* "  verifying match count parity...~%")
  (let ((ref nil))
    (dolist (impl *impls*)
      (multiple-value-bind (table names) (run-worker (first impl) :verify t)
        (if (null ref)
            (setf ref table)
            (dolist (name names)
              (let ((got (gethash name table))
                    (want (gethash name ref)))
                (unless (string= got want)
                  (error "count mismatch on ~a: ~a=~a vs ~a=~a"
                         name (second impl) got (second (first *impls*)) want)))))))))

(defun median (numbers)
  (nth (floor (length numbers) 2) (sort (copy-list numbers) #'<)))

(defun run-set (set)
  (let ((runs (mapcar (lambda (i) (cons (first i) '())) *impls*))
        (names '())
        (n (length *impls*)))
    (dotimes (r *runs*)
      (format *error-output* "  set ~D/~D run ~D/~D~%"
              (1+ set) *sets* (1+ r) *runs*)
      (let ((k (mod (+ set r) n)))
        (dolist (impl (append (nthcdr k *impls*) (subseq *impls* 0 k)))
          (multiple-value-bind (table order) (run-worker (first impl))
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
  (verify-parity)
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
    (multiple-value-bind (hg1 hg1-sp) (median-and-spread set-bests :hg-1t name)
      (multiple-value-bind (hg hg-sp) (median-and-spread set-bests :hg name)
        (multiple-value-bind (c1 c1-sp) (median-and-spread set-bests :cons-1t name)
          (multiple-value-bind (co co-sp) (median-and-spread set-bests :cons name)
            (format nil "~28a ~8,1f ~8,1f ~8,1f ~8,1f ~8,1f ~7,2fx ~7,2fx ~7,2fx ~6,1f"
                    name gnu hg1 hg c1 co
                    (/ co (max 1d-9 hg))
                    (/ c1 (max 1d-9 hg1))
                    (/ co (max 1d-9 gnu))
                    (max gnu-sp hg1-sp hg-sp c1-sp co-sp))))))))

(defun geomean-line (label set-bests names)
  (let ((r-hg '()) (r-1t '()) (r-gnu '()))
    (dolist (name names)
      (let ((gnu (median-and-spread set-bests :gnu name))
            (hg1 (median-and-spread set-bests :hg-1t name))
            (hg  (median-and-spread set-bests :hg name))
            (c1  (median-and-spread set-bests :cons-1t name))
            (co  (median-and-spread set-bests :cons name)))
        (push (/ co (max 1d-9 hg)) r-hg)
        (push (/ c1 (max 1d-9 hg1)) r-1t)
        (push (/ co (max 1d-9 gnu)) r-gnu)))
    (format nil "~28a ~8a ~8a ~8a ~8a ~8a ~7,2fx ~7,2fx ~7,2fx"
            label "" "" "" "" ""
            (geomean r-hg) (geomean r-1t) (geomean r-gnu))))

(defun version-line (bin)
  (let ((out (with-output-to-string (s)
               (ignore-errors
                (sb-ext:run-program bin '("--version")
                                    :search nil :output s)))))
    (or (with-input-from-string (in out) (read-line in nil))
        bin)))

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
   "grep vs hypergrep CLI, 3 sets x 3 runs: median of per-set best (MB/s)"
   "(MB/s = 10^6 bytes/s of input; LC_ALL=C.UTF-8; output written to file)"
   (format nil "gnu:     ~a (~a)" *gnu-grep* (version-line *gnu-grep*))
   (format nil "hg-1t:   ~a -j 1 (~a)" *hgrep-bin* (version-line *hgrep-bin*))
   (format nil "hg:      ~a (~a)" *hgrep-bin* (version-line *hgrep-bin*))
   (format nil "cons-1t: ~a (GREP_THREADS=1)" *grep-bin*)
   (format nil "cons:    ~a" *grep-bin*)
   (format nil "data:    ~a" *data-dir*)
   ""
   (format nil "~28a ~8a ~8a ~8a ~8a ~8a ~8a ~8a ~8a ~7a"
           "case" "gnu" "hg-1t" "hg" "cons-1t" "cons"
           "cons/hg" "1t/hg1t" "cons/gnu" "spread%")
   (append
    (mapcar (lambda (name) (case-line set-bests name)) names)
    (list "")
    (when names
      (list (geomean-line (format nil "geomean (all ~d)" (length names))
                          set-bests names)))
    (list
     ""
     "cons/hg = cons / hg; 1t/hg1t = cons-1t / hg-1t; cons/gnu = cons / gnu."
     "spread% = largest difference between 3 set bests relative to median (noisiest column)."
     ""
     "----------------------------------------------------------------------------------------------------"
     "BENCHMARK LIMITS (read before citing any ratio):"
     (format nil "  * CPU: ~a (governor: ~a, pin: ~a)"
             (machine-cpu-line) (cpu-governor-line)
             (or (sb-ext:posix-getenv "CPU") "none"))
     (format nil "  * Rounds/pass: ~d" *rounds*)
     "  * Measurement: full cold CLI subprocess wall time (includes SBCL image startup"
     "    vs ~1-3 ms for GNU grep / hypergrep, which compresses cons-grep ratios)."
     "  * Output: written to a temp file (GNU grep short-circuits on /dev/null)."
     "  * Cache: warm OS page cache; exact match count parity verified before timing."
     "  * Patterns ^$, x$, and $ are omitted: hypergrep compiles without"
     "    HS_FLAG_ALLOWEMPTY or HS_FLAG_MULTILINE."
     "----------------------------------------------------------------------------------------------------"))))

(defun main (out-file)
  (unless (probe-file *hgrep-bin*)
    (error "hypergrep binary not found at ~a (set HGREP_BIN or build $HOME/repos/hypergrep)"
           *hgrep-bin*))
  (multiple-value-bind (set-bests names) (measure)
    (let ((text (format nil "~{~a~%~}" (report-lines set-bests names))))
      (write-string text)
      (when out-file
        (with-open-file (s out-file :direction :output
                                    :if-exists :supersede)
          (write-string text s))))))

(let ((args (cdr sb-ext:*posix-argv*)))
  (main (first args)))
