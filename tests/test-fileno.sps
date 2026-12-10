#!r6rs
;;; SRFI-64 suite for uv-fileno, the OS descriptor behind a handle:
;;; - a listening TCP handle's descriptor is the socket bound to its port,
;;;   which getsockname(2) on the descriptor itself answers;
;;; - a handle with no descriptor yet (a TCP handle before its bind, a pipe
;;;   never opened) is libuv's EBADF, and a kind that has none (a timer) is
;;;   its EINVAL;
;;; - a closing or closed handle is &uv-handle-closed, and anything but a
;;;   handle is &uv-invalid-argument;
;;; - the scratch cell is freed on every path.
;;;
;;; The engine sweeps of its step are tests/test-handle-steps.sps's, and its
;;; refusal on another thread's loop is tests/test-owner-refusal.sps's.
;;;
;;; NOT pure: it drives a real loop. Never add this to the Makefile's
;;; PURE_TESTS.
(import (rnrs)
        (srfi :64)
        (libuv)
        (only (libuv private native) live-counts alloc-block free-block!
              try-c-int-set! read-net-u16)
        (only (libuv private constants) sizeof-sockaddr-storage)
        (only (uv-evidence) describe)
        (only (chezscheme) foreign-entry? foreign-procedure))

(define runner (test-runner-simple))
(test-runner-current runner)

;; The simple runner prints only a failing row's title. A row that catches a
;; raise answers what it caught as its actual value, so print that too.
(let ((simple-end (test-runner-on-test-end runner)))
  (test-runner-on-test-end! runner
    (lambda (r)
      (simple-end r)
      (when (eq? (test-result-kind r) 'fail)
        (display "  actual: ")
        (write (test-result-ref r 'actual-value))
        (newline)))))

(test-begin "fileno")

(define loop (make-uv-loop))

;; --- the descriptor is the handle's socket ---------------------------------------

;; getsockname(2), asked of a descriptor directly. The port of an IPv4 or
;; IPv6 socket address is its bytes 2 and 3, in network order, on Linux,
;; Darwin and the BSDs.
(define c-getsockname
  (and (foreign-entry? "getsockname")
       (foreign-procedure "getsockname" (int uptr uptr) int)))

;; fd-port : object -> (or exact-nonnegative-integer list)
;; The port the socket behind descriptor FD is bound to, or what refused
;; the look. Never raises.
(define (fd-port fd)
  (cond ((not c-getsockname) '(getsockname unavailable))
        ((not (and (fixnum? fd) (fx>=? fd 0))) (list 'not-a-descriptor fd))
        (else
         (let* ((size (sizeof-sockaddr-storage))
                (addr (alloc-block size))
                (len (alloc-block 8)))
           (try-c-int-set! len size)
           (let* ((rc (c-getsockname fd addr len))
                  (port (if (zero? rc) (read-net-u16 addr 2) (list 'getsockname rc))))
             (free-block! addr)
             (free-block! len)
             port)))))

;; listener : -> (or (list uv-tcp port) list)
;; A new TCP handle of the loop, bound to a loopback port and listening,
;; with the port libuv says it has, or what raised.
(define (listener)
  (guard (e (#t (list 'listener-raised (describe e))))
    (let ((tcp (make-uv-tcp loop)))
      (uv-tcp-bind! tcp "127.0.0.1" 0)
      (uv-listen! tcp 16 (lambda (err) #f))
      (list tcp (uv-tcp-getsockname-port tcp)))))

(define first-listener (listener))
(define second-listener (listener))

(define (listener-ok? l) (and (pair? l) (uv-tcp? (car l))))

(test-equal "two listeners are bound and listening, on two nonzero ports"
  'two-listeners
  (if (and (listener-ok? first-listener) (listener-ok? second-listener)
           (positive? (cadr first-listener)) (positive? (cadr second-listener))
           (not (= (cadr first-listener) (cadr second-listener))))
      'two-listeners
      (list first-listener second-listener)))

;; fileno-of : object -> object
;; uv-fileno's answer for X, or what it raised:
;;   (errno who symbol)       an &uv-errno-error;
;;   (closed kind)            an &uv-handle-closed;
;;   (invalid who reason)     an &uv-invalid-argument;
;;   (raised description)     anything else.
(define (fileno-of x)
  (guard (e ((uv-errno-error? e)
             (list 'errno (and (who-condition? e) (condition-who e)) (uv-errno-error-errno e)))
            ((uv-handle-closed? e) (list 'closed (uv-handle-closed-kind e)))
            ((uv-invalid-argument? e)
             (list 'invalid (uv-invalid-argument-who e) (uv-invalid-argument-reason e)))
            (#t (list 'raised (describe e))))
    (uv-fileno x)))

;; names-its-socket : object -> (or 'the-bound-port list)
;; Whether the descriptor uv-fileno answers for listener L is the socket
;; bound to L's port.
(define (names-its-socket l)
  (if (listener-ok? l)
      (let* ((fd (fileno-of (car l)))
             (port (fd-port fd)))
        (if (equal? port (cadr l))
            'the-bound-port
            (list 'descriptor fd 'is-bound-to port 'not (cadr l))))
      (list 'no-listener l)))

(test-equal "a listening tcp's descriptor is the socket bound to its port"
  'the-bound-port
  (names-its-socket first-listener))

(test-equal "a second listener's descriptor is the socket bound to its own port"
  'the-bound-port
  (names-its-socket second-listener))

(test-equal "the descriptor is an exact nonnegative integer"
  'exact-nonnegative-integer
  (let ((fd (and (listener-ok? first-listener) (fileno-of (car first-listener)))))
    (if (and (integer? fd) (exact? fd) (>= fd 0))
        'exact-nonnegative-integer
        (list 'answered fd))))

(test-equal "asked twice, a handle answers the same descriptor, and the two listeners' differ"
  '(same differ)
  (if (and (listener-ok? first-listener) (listener-ok? second-listener))
      (let ((a (fileno-of (car first-listener)))
            (b (fileno-of (car first-listener)))
            (c (fileno-of (car second-listener))))
        (list (if (and (integer? a) (eqv? a b)) 'same (list 'first a 'then b))
              (if (and (integer? a) (integer? c) (not (= a c))) 'differ (list a c))))
      (list first-listener second-listener)))

;; --- libuv's own refusals --------------------------------------------------------

(test-equal "a tcp that was never bound has no descriptor yet: libuv's EBADF"
  '(errno uv-fileno EBADF)
  (fileno-of (make-uv-tcp loop)))

(test-equal "a pipe that was never opened has no descriptor yet: libuv's EBADF"
  '(errno uv-fileno EBADF)
  (fileno-of (make-uv-pipe loop)))

(test-equal "a timer has no descriptor: libuv's EINVAL"
  '(errno uv-fileno EINVAL)
  (fileno-of (make-uv-timer loop)))

;; --- the library's refusals ------------------------------------------------------

(test-equal "anything but a handle is refused by name"
  '((invalid uv-fileno not-a-uv-handle) (invalid uv-fileno not-a-uv-handle))
  (list (fileno-of 3) (fileno-of loop)))

;; 'closing, not 'closed: the close has begun and the loop has not run, so
;; the handle's block is still allocated.
(define doomed (listener))

(test-equal "a closing handle is refused with &uv-handle-closed"
  '(closing (closed tcp))
  (if (listener-ok? doomed)
      (begin (uv-close! (car doomed))
             (list (uv-handle-state (car doomed)) (fileno-of (car doomed))))
      (list 'no-listener doomed)))

(test-equal "a closed handle is refused with &uv-handle-closed"
  '(closed (closed tcp))
  (if (listener-ok? doomed)
      (begin (let step ((i 0))
               (when (and (< i 16) (not (eq? (uv-handle-state (car doomed)) 'closed)))
                 (uv-run loop 'nowait)
                 (step (+ i 1))))
             (list (uv-handle-state (car doomed)) (fileno-of (car doomed))))
      (list 'no-listener doomed)))

;; --- nothing is left behind ------------------------------------------------------

(test-equal "the loop tears down and closes"
  'closed
  (guard (e (#t (list 'raised (describe e))))
    (uv-loop-teardown! loop)
    (uv-loop-close! loop)
    'closed))

;; Every call above borrowed a cell, the refused ones included.
(test-equal "every counter is zero after teardown"
  '()
  (filter (lambda (kv) (not (zero? (cdr kv)))) (live-counts)))

(test-end "fileno")
(exit (if (zero? (test-runner-fail-count runner)) 0 1))
