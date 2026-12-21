;;;; cons-grep/tests/bench/3x3-rg-worker.lisp -- one worker pass of 3x3-rg.lisp.
;;;;
;;;; Runs every benchmark case with one contender binary and prints:
;;;;   case<TAB>MB/s    (or case<TAB>count when VERIFY=1)
;;;;
;;;; Environment:
;;;;   IMPL       gnu | rg-1t | rg | cons-1t | cons
;;;;   GREP_BIN   path to cons-grep bin/grep
;;;;   GNU_GREP   path to GNU grep (default: /usr/bin/grep)
;;;;   RG_BIN     path to ripgrep rg (default: /usr/bin/rg)
;;;;   BENCH_DIR  data directory with rand.txt/src.txt/rnd
;;;;   ROUNDS     timed invocations per case per worker pass (default: 1)
;;;;   ONLY       optional substring filter on case names

(require :sb-posix)

(defun %ensure-dir (path)
  (if (and (plusp (length path))
           (char= (char path (1- (length path))) #\/))
      (pathname path)
      (pathname (concatenate 'string path "/"))))

(defvar *here* (directory-namestring *load-truename*))
(defvar *data-dir*
  (let ((d (sb-ext:posix-getenv "BENCH_DIR")))
    (if (and d (plusp (length d)))
        (%ensure-dir d)
        (merge-pathnames ".cache/consutils-bench/" (user-homedir-pathname)))))
(defvar *impl* (or (sb-ext:posix-getenv "IMPL") "cons"))
(defvar *grep-bin*
  (or (sb-ext:posix-getenv "GREP_BIN")
      (namestring (truename (merge-pathnames "../../bin/grep" *here*)))))
(defvar *gnu-grep* (or (sb-ext:posix-getenv "GNU_GREP") "/usr/bin/grep"))
(defvar *rg-bin* (or (sb-ext:posix-getenv "RG_BIN") "/usr/bin/rg"))
(defvar *rounds* (parse-integer (or (sb-ext:posix-getenv "ROUNDS") "1")))
(defvar *verify*
  (let ((v (sb-ext:posix-getenv "VERIFY")))
    (and v (plusp (length v)))))

;; (label file &key case-fold pattern)
(defparameter *cases*
  '(("rand  defun          -c" "rand.txt" :pattern "defun")
    ("rand  zzzqqq         -c" "rand.txt" :pattern "zzzqqq")
    ("rand  alt-4          -c" "rand.txt" :pattern "(foo|bar|baz|qux)")
    ("rand  -i DEFUN       -c" "rand.txt" :pattern "DEFUN" :case-fold t)
    ("rand  [a-z]{20}x     -c" "rand.txt" :pattern "[a-z]{20}x")
    ("rand  ^$             -c" "rand.txt" :pattern "^$")
    ("rand  x$             -c" "rand.txt" :pattern "x$")
    ("rand  [0-9]+         -c" "rand.txt" :pattern "[0-9]+")
    ("rand  [[:digit:]]{4} -c" "rand.txt" :pattern "[[:digit:]]{4}")
    ("rand  \\b[a-z]+ing\\b -c" "rand.txt" :pattern "\\b[a-z]+ing\\b")
    ("rand  $              -c" "rand.txt" :pattern "$")
    ("src   defun          -c" "src.txt"  :pattern "defun")
    ("src   alt-4          -c" "src.txt"  :pattern "(foo|bar|baz|qux)")
    ("src   -i DEFUN       -c" "src.txt"  :pattern "DEFUN" :case-fold t)
    ("src   [0-9]+         -c" "src.txt"  :pattern "[0-9]+")
    ("rnd   a.{0,30}x      -c" "rnd"      :pattern "a.{0,30}x")))

(defun now ()
  (/ (float (get-internal-real-time) 1d0)
     #.(float internal-time-units-per-second 1d0)))

(defun file-byte-size (path)
  (with-open-file (s path :element-type '(unsigned-byte 8))
    (file-length s)))

(defun strip-env (prefixes env)
  (remove-if (lambda (entry)
               (some (lambda (prefix)
                       (let ((n (length prefix)))
                         (and (>= (length entry) n)
                              (string= entry prefix :end1 n))))
                     prefixes))
             env))

(defun impl-binary-and-env ()
  (let ((base (strip-env '("LC_ALL=" "LC_CTYPE=" "LANG="
                           "CONS_RE_NO_SIMD=" "CONS_RE_SIMD=" "GREP_THREADS=")
                         (sb-ext:posix-environ))))
    (cond
      ((string= *impl* "gnu")
       (values *gnu-grep* (cons "LC_ALL=C.UTF-8" base)))
      ((string= *impl* "rg-1t")
       (values *rg-bin* (cons "LC_ALL=C.UTF-8" base)))
      ((string= *impl* "rg")
       (values *rg-bin* (cons "LC_ALL=C.UTF-8" base)))
      ((string= *impl* "cons-1t")
       (values *grep-bin* (list* "GREP_THREADS=1" "LC_ALL=C.UTF-8" base)))
      ((string= *impl* "cons")
       (values *grep-bin* (cons "LC_ALL=C.UTF-8" base)))
      (t (error "Unknown IMPL: ~a" *impl*)))))

(defun build-args (path &key pattern case-fold)
  (cond
    ((string= *impl* "rg-1t")
     (append '("-c" "-j" "1" "--no-heading" "--color=never")
             (when case-fold '("-i"))
             (list "-e" pattern path)))
    ((string= *impl* "rg")
     (append '("-c" "--no-heading" "--color=never")
             (when case-fold '("-i"))
             (list "-e" pattern path)))
    (t
     (append '("-c" "-E")
             (when case-fold '("-i"))
             (list "-e" pattern path)))))

(defun run-once (bin args env output)
  (let ((proc (sb-ext:run-program bin args :search nil
                                           :output output
                                           :if-output-exists :supersede
                                           :error *error-output*
                                           :environment env)))
    ;; grep and rg exit 0 on match, 1 on no match, 2 on error.
    (let ((code (sb-ext:process-exit-code proc)))
      (when (> code 1)
        (error "~a ~{~a ~}failed with exit code ~d" bin args code)))))

(defun read-normalized-count (path)
  (let ((text (string-trim '(#\Space #\Tab #\Newline #\Return)
                           (with-open-file (s path)
                             (let ((buf (make-string (file-length s))))
                               (subseq buf 0 (read-sequence buf s)))))))
    (if (zerop (length text)) "0" text)))

(multiple-value-bind (bin env) (impl-binary-and-env)
  (let ((only (or (sb-ext:posix-getenv "ONLY") ""))
        (tmp (format nil "/tmp/grep-3x3-rg-~d.out" (sb-posix:getpid))))
    (unwind-protect
         (loop for (name file . keys) in *cases*
               for path = (namestring (merge-pathnames file *data-dir*))
               for bytes = (file-byte-size path)
               when (search only name)
                 do (let ((args (apply #'build-args path keys)))
                      (cond
                        (*verify*
                         (run-once bin args env tmp)
                         (let ((count (prog1 (read-normalized-count tmp)
                                        (delete-file tmp))))
                           (format t "~a~c~a~%" name #\Tab count)))
                        (t
                         (let ((best-elapsed most-positive-double-float))
                           (dotimes (k *rounds*)
                             (let ((t0 (now)))
                               ;; Write to a file so GNU grep does not short-circuit on /dev/null.
                               (run-once bin args env tmp)
                               (let ((dt (- (now) t0)))
                                 (when (< dt best-elapsed)
                                   (setf best-elapsed dt)))))
                           (format t "~a~c~,2f~%"
                                   name #\Tab (/ bytes 1d6 best-elapsed)))))
                      (finish-output)))
      (ignore-errors (delete-file tmp)))))
