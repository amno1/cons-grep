;;;; startup.cl -- trim the saved image's start-up work.

(in-package :cl-user)

;;; SBCL starts a finalizer thread on every launch.  grep registers no
;;; finalizers, so skip it: that saves about 0.2 ms per run.
(sb-ext:without-package-locks
  (sb-int:encapsulate 'sb-impl::finalizer-thread-start 'cons-grep-no-finalizer
                      (lambda (function)
                        (declare (ignore function))
                        nil)))
