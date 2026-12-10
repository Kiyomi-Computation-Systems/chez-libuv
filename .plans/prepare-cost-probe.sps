#!r6rs
;;; What one prepare callback costs: a loop driven for TURNS turns by an
;;; async handle that sends to itself from its own wake: with no prepare
;;; handle, and with one whose callback bumps a counter, started to call on
;;; every turn, on none, and on every 1024th. Each difference from the first
;;; run, a turn, is what the prepare handle adds: on a calling turn libuv's
;;; call, the shim's count, the trampoline, the seam and its guard, the
;;; dispatcher and the callback; on a skipped turn libuv's call and the
;;; shim's count alone.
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

;; run : (or #f exact-positive-integer) -> (list wakes prepare-calls ns bytes)
;; EVERY is the prepare handle's stride, or #f for no prepare handle.
(define (run every)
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
    (when every
      (uv-prepare-start! prepare (lambda (p) (set! calls (+ calls 1))) every))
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

(define (difference name with without)
  (display name)
  (display (per-turn (- (caddr with) (caddr without)))) (display " ns, ")
  (display (per-turn (- (cadddr with) (cadddr without)))) (display " B")
  (newline))

;; A stride no run reaches: the shim counts every turn and calls nothing.
(define never (- (expt 2 32) 1))

(run #f) (run 1) (run never) (run 1024) ; warm every path
(let loop ((i 0))
  (when (< i 3)
    (let ((without (run #f)) (with (run 1)) (skipped (run never))
          (strided (run 1024)))
      (report "async only      " without)
      (report "every turn      " with)
      (report "never           " skipped)
      (report "every 1024th    " strided)
      (difference "one call, each turn:       " with without)
      (difference "one skipped turn:          " skipped without)
      (difference "a turn at a stride of 1024: " strided without))
    (loop (+ i 1))))
