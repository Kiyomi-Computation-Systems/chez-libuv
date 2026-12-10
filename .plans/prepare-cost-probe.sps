#!r6rs
;;; What one prepare callback costs: a loop driven for TURNS turns by an
;;; async handle that sends to itself from its own wake, with and without a
;;; started prepare handle whose callback bumps a counter. The difference
;;; between the two runs, a turn, is the prepare delivery: libuv's call, the
;;; trampoline, the seam and its guard, the dispatcher and the callback.
;;;
;;;   CHEZSCHEMELIBDIRS=src:tests:build/scheme-libs \
;;;     scheme --program .plans/prepare-cost-probe.sps [turns]
(import (rnrs)
        (libuv)
        (only (chezscheme) bytes-allocated bytes-deallocated current-time
              time-second time-nanosecond collect))

(define turns
  (let ((args (cdr (command-line))))
    (if (null? args) 1000000 (string->number (car args)))))

(define (meter) (+ (bytes-allocated) (bytes-deallocated)))
(define (now-ns)
  (let ((t (current-time 'time-monotonic)))
    (+ (* 1000000000 (time-second t)) (time-nanosecond t))))

;; run : boolean -> (list wakes prepare-calls ns bytes)
(define (run with-prepare?)
  (let* ((loop (make-uv-loop))
         (wakes 0)
         (calls 0)
         (prepare (make-uv-prepare loop))
         (async #f))
    (set! async
          (make-uv-async loop
                         (lambda (a)
                           (set! wakes (+ wakes 1))
                           (if (< wakes turns)
                               (uv-async-send! a)
                               (begin (uv-close! a) (uv-close! prepare))))))
    (when with-prepare?
      (uv-prepare-start! prepare (lambda (p) (set! calls (+ calls 1)))))
    (uv-async-send! async)
    (collect)
    (let* ((b0 (meter)) (t0 (now-ns)))
      (uv-run loop 'default)
      (let* ((t1 (now-ns)) (b1 (meter)))
        (uv-loop-teardown! loop)
        (uv-loop-close! loop)
        (list wakes calls (- t1 t0) (- b1 b0))))))

(define (per-turn x) (/ (round (* 10.0 (/ x turns))) 10.0))

(define (report name r)
  (display name) (display ": wakes ") (display (car r))
  (display ", prepare calls ") (display (cadr r))
  (display ", ") (display (per-turn (caddr r))) (display " ns/turn, ")
  (display (per-turn (cadddr r))) (display " B/turn") (newline))

(run #f) (run #t)                       ; warm both paths
(let loop ((i 0))
  (when (< i 3)
    (let ((without (run #f)) (with (run #t)))
      (report "async only  " without)
      (report "with prepare" with)
      (display "one prepare call: ")
      (display (per-turn (- (caddr with) (caddr without)))) (display " ns, ")
      (display (per-turn (- (cadddr with) (cadddr without)))) (display " B")
      (newline))
    (loop (+ i 1))))
