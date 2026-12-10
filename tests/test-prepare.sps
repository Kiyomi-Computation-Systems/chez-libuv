#!r6rs
;;; SRFI-64 suite for (libuv prepare): a prepare handle's callback runs once
;;; on every turn of its loop, just before the loop polls for I/O.
;;; - It runs once a turn while started, and not before a start or after a
;;;   stop.
;;; - A start on a started handle changes nothing, and a stop of a stopped
;;;   one does nothing, as libuv's own do.
;;; - Started with a stride, it runs on every Nth turn, counted from the
;;;   start, and the turns between call nothing.
;;; - A started handle keeps its loop alive, and does not keep it from
;;;   blocking: a loop waiting on a timer still sleeps until the timer.
;;; - A raise in the callback comes out of uv-run as a timer callback's
;;;   does, and leaves the handle started.
;;; - A closing or closed handle, another kind of handle, and anything but
;;;   a handle are each refused by name.
;;;
;;; The engine sweeps of its verbs are tests/test-handle-steps.sps's, and
;;; what a delivery allocates is tests/test-callback-alloc.sps's.
;;;
;;; NOT pure: it drives a real loop. Never add this to the Makefile's
;;; PURE_TESTS.
(import (rnrs)
        (srfi :64)
        (libuv)
        (only (libuv private handles) loop-has-pending-error? handle-ptr
              prepare-stride prepare-block-size)
        (only (libuv private native) live-counts dispatcher-ref uv-handle-size)
        (only (libuv private constants) uv-prepare-type sizeof-prepare-stride)
        (only (uv-evidence) describe live-count))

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

(test-begin "prepare")

;; attempt : (-> object) -> object
;; 'returned when THUNK returns, or what it raised:
;;   (closed kind)          an &uv-handle-closed;
;;   (invalid who reason)   an &uv-invalid-argument;
;;   (raised description)   anything else.
(define (attempt thunk)
  (guard (e ((uv-handle-closed? e) (list 'closed (uv-handle-closed-kind e)))
            ((uv-invalid-argument? e)
             (list 'invalid (uv-invalid-argument-who e) (uv-invalid-argument-reason e)))
            (#t (list 'raised (describe e))))
    (thunk)
    'returned))

;; attempt-teardown : uv-loop -> object
(define (attempt-teardown l)
  (guard (e (#t (list 'raised (describe e))))
    (uv-loop-teardown! l)
    (uv-loop-close! l)
    'closed))

;; turns! : uv-loop exact-nonnegative-integer -> object
;; Runs LOOP for N turns that do not wait, and answers 'returned or what a
;; run raised.
(define (turns! loop n)
  (attempt (lambda ()
             (let step ((i 0))
               (when (< i n)
                 (uv-run loop 'nowait)
                 (step (+ i 1)))))))

;; A counter a callback bumps, and the handle it was last called with.
(define-record-type tally (fields (mutable count) (mutable seen))
  (protocol (lambda (new) (lambda () (new 0 'never-called)))))

(define (counting tally)
  (lambda (handle)
    (tally-count-set! tally (+ (tally-count tally) 1))
    (tally-seen-set! tally handle)))

(define prepare-base (live-count 'prepare))

;; --- once a turn, while started -----------------------------------------------
;; An hour's timer keeps the loop alive whether or not the prepare handle is
;; started, so every 'nowait run is one whole turn.
(define loop (make-uv-loop))
(define keeper (make-uv-timer loop))
(define p (make-uv-prepare loop))
(define first-tally (make-tally))
(define second-tally (make-tally))

(test-equal "the keeper timer starts, and the loop is alive without the prepare handle"
  '(returned alive)
  (list (attempt (lambda () (uv-timer-start! keeper (lambda (t) #f) 3600000 0)))
        (if (uv-loop-alive? loop) 'alive 'not-alive)))

(test-equal "a prepare handle is an open handle of its own kind"
  '(handle prepare open not-a-timer its-loop)
  (list (if (uv-handle? p) 'handle 'not-a-handle)
        (if (uv-prepare? p) 'prepare 'not-a-prepare)
        (uv-handle-state p)
        (if (uv-timer? p) 'a-timer 'not-a-timer)
        (if (eq? (uv-handle-loop p) loop) 'its-loop 'another-loop)))

;; The shim writes its stride into the handle's block, after libuv's
;; handle. A block without room for it is a heap overrun at the first
;; start, so the layout is held here, before any start.
(test-equal "a prepare handle's block holds libuv's handle, then the whole of the shim's stride"
  'room-for-both
  (guard (e (#t (list 'raised (describe e))))
    (let* ((handle-size (uv-handle-size (uv-prepare-type)))
           (stride-size (sizeof-prepare-stride))
           (stride-at (- (prepare-stride p) (handle-ptr p)))
           (block-size (prepare-block-size handle-size)))
      (if (and (positive? stride-size)
               (>= stride-at handle-size)
               (>= block-size (+ stride-at stride-size)))
          'room-for-both
          (list 'handle handle-size 'stride-at stride-at 'stride stride-size
                'block block-size)))))

(test-equal "uv-prepare? answers for other handles and for anything else, without raising"
  '(no no no)
  (map (lambda (x) (if (uv-prepare? x) 'yes 'no)) (list keeper loop 7)))

(test-equal "the debug counter counts the handle"
  (+ prepare-base 1) (live-count 'prepare))

(test-equal "before its start, five turns call nothing"
  '(returned 0)
  (list (turns! loop 5) (tally-count first-tally)))

(test-equal "a stop before any start does nothing and returns"
  'returned
  (attempt (lambda () (uv-prepare-stop! p))))

(test-equal "a start returns"
  'returned
  (attempt (lambda () (uv-prepare-start! p (counting first-tally)))))

(test-equal "started, seven turns call the callback seven times, with the handle"
  '(returned 7 the-handle)
  (list (turns! loop 7)
        (tally-count first-tally)
        (if (eq? (tally-seen first-tally) p) 'the-handle (tally-seen first-tally))))

;; libuv's uv_prepare_start answers 0 for a started handle and changes
;; nothing, so the first callback stays.
(test-equal "a start on a started handle returns and keeps the first callback"
  '(returned returned 10 0)
  (list (attempt (lambda () (uv-prepare-start! p (counting second-tally))))
        (turns! loop 3)
        (tally-count first-tally)
        (tally-count second-tally)))

(test-equal "after a stop, five turns call nothing more"
  '(returned returned 10 0)
  (list (attempt (lambda () (uv-prepare-stop! p)))
        (turns! loop 5)
        (tally-count first-tally)
        (tally-count second-tally)))

(test-equal "a stop of a stopped handle does nothing and returns"
  '(returned returned 10)
  (list (attempt (lambda () (uv-prepare-stop! p)))
        (turns! loop 2)
        (tally-count first-tally)))

(test-equal "a start after a stop takes the new callback"
  '(returned returned 10 4)
  (list (attempt (lambda () (uv-prepare-start! p (counting second-tally))))
        (turns! loop 4)
        (tally-count first-tally)
        (tally-count second-tally)))

;; --- every Nth turn ---------------------------------------------------------------
;; calls-by-turn : uv-loop tally exact-nonnegative-integer -> list
;; Runs LOOP for N turns, and answers TALLY's count after each, or what a
;; run raised.
(define (calls-by-turn loop tally n)
  (guard (e (#t (list 'raised (describe e))))
    (let step ((i 0) (seen '()))
      (if (= i n)
          (reverse seen)
          (begin (uv-run loop 'nowait)
                 (step (+ i 1) (cons (tally-count tally) seen)))))))

(define stride-tally (make-tally))
(define q (make-uv-prepare loop))

(test-equal "the first handle stops, so that only the stride handle is started"
  'returned
  (attempt (lambda () (uv-prepare-stop! p))))

(test-equal "started with a stride of 3, six turns call the callback on the third and the sixth"
  '(returned (0 0 1 1 1 2) the-handle)
  (list (attempt (lambda () (uv-prepare-start! q (counting stride-tally) 3)))
        (calls-by-turn loop stride-tally 6)
        (if (eq? (tally-seen stride-tally) q) 'the-handle (tally-seen stride-tally))))

;; One turn into the next three, a start changes nothing: neither the
;; stride nor the count so far.
(test-equal "a start on a started handle keeps its stride and its count"
  '((2) returned (2 3 3 3 4))
  (list (calls-by-turn loop stride-tally 1)
        (attempt (lambda () (uv-prepare-start! q (counting stride-tally) 1)))
        (calls-by-turn loop stride-tally 5)))

;; Two turns into the next three, a stop and a start: the count starts
;; again, so the next call is three turns on, not one.
(test-equal "a start after a stop counts its turns from that start"
  '((4 4) returned returned (4 4 5 5 5 6))
  (list (calls-by-turn loop stride-tally 2)
        (attempt (lambda () (uv-prepare-stop! q)))
        (attempt (lambda () (uv-prepare-start! q (counting stride-tally) 3)))
        (calls-by-turn loop stride-tally 6)))

(test-equal "a stride of 1 calls on every turn, as a start with no stride does"
  '(returned returned (7 8 9 10))
  (list (attempt (lambda () (uv-prepare-stop! q)))
        (attempt (lambda () (uv-prepare-start! q (counting stride-tally) 1)))
        (calls-by-turn loop stride-tally 4)))

;; The stride is a C unsigned int in the shim. Each refused value would
;; reach it as another number: 0 as never, 2^32 as 0, -1 as 2^32 - 1.
(test-equal "a stride that is not a positive C unsigned int is refused by name, and the running stride stays"
  '((invalid uv-prepare-start! every-out-of-range)
    (invalid uv-prepare-start! every-out-of-range)
    (invalid uv-prepare-start! every-out-of-range)
    (invalid uv-prepare-start! every-out-of-range)
    (invalid uv-prepare-start! every-out-of-range)
    (11 12))
  (list (attempt (lambda () (uv-prepare-start! q (counting stride-tally) 0)))
        (attempt (lambda () (uv-prepare-start! q (counting stride-tally) -1)))
        (attempt (lambda () (uv-prepare-start! q (counting stride-tally) (expt 2 32))))
        (attempt (lambda () (uv-prepare-start! q (counting stride-tally) 3/2)))
        (attempt (lambda () (uv-prepare-start! q (counting stride-tally) 'three)))
        (calls-by-turn loop stride-tally 2)))

;; The largest strides start, and call nothing in the turns run here.
(test-equal "strides of 2^31 and 2^32 - 1 start, and four turns call nothing"
  '(returned returned (12 12 12 12) returned returned (12 12 12 12))
  (list (attempt (lambda () (uv-prepare-stop! q)))
        (attempt (lambda () (uv-prepare-start! q (counting stride-tally) (expt 2 31))))
        (calls-by-turn loop stride-tally 4)
        (attempt (lambda () (uv-prepare-stop! q)))
        (attempt (lambda () (uv-prepare-start! q (counting stride-tally) (- (expt 2 32) 1))))
        (calls-by-turn loop stride-tally 4)))

(test-equal "the stride handle closes, and the first starts again with its second callback"
  '(closed returned)
  (begin (uv-close! q)
         (let ((turned (turns! loop 2)))
           (list (uv-handle-state q)
                 (attempt (lambda () (uv-prepare-start! p (counting second-tally))))))))

;; --- the arguments ---------------------------------------------------------------

(test-equal "a callback that is not a procedure is refused by name, and the running callback stays"
  '((invalid uv-prepare-start! on-prepare-not-a-procedure) returned 5)
  (list (attempt (lambda () (uv-prepare-start! p 'not-a-procedure)))
        (turns! loop 1)
        (tally-count second-tally)))

(test-equal "another kind of handle is refused by name"
  '((invalid uv-prepare-start! not-a-uv-prepare) (invalid uv-prepare-stop! not-a-uv-prepare))
  (list (attempt (lambda () (uv-prepare-start! keeper (lambda (h) #f))))
        (attempt (lambda () (uv-prepare-stop! keeper)))))

(test-equal "anything but a handle is refused by name"
  '((invalid uv-prepare-start! not-a-uv-handle) (invalid uv-prepare-stop! not-a-uv-handle)
    (invalid make-uv-prepare not-a-uv-loop))
  (list (attempt (lambda () (uv-prepare-start! 7 (lambda (h) #f))))
        (attempt (lambda () (uv-prepare-stop! loop)))
        (attempt (lambda () (make-uv-prepare p)))))

;; --- a raise in the callback ------------------------------------------------------
;; As a timer callback's: the raise stops the loop, comes out of uv-run as
;; an &uv-callback-error that is also the condition raised, and the handle
;; stays started.
(define-condition-type &prepare-probe &condition
  make-prepare-probe prepare-probe?
  (mark prepare-probe-mark))

(define raising-calls 0)
(define r (make-uv-prepare loop))

(test-equal "the raising handle starts, with the first one stopped"
  '(returned returned)
  (list (attempt (lambda () (uv-prepare-stop! p)))
        (attempt (lambda ()
                   (uv-prepare-start!
                    r
                    (lambda (handle)
                      (set! raising-calls (+ raising-calls 1))
                      (when (= raising-calls 2)
                        (raise (make-prepare-probe 'call-2)))))))))

(define first-turn (turns! loop 1))
(define raised-by-run
  (guard (e (#t e)) (uv-run loop 'nowait) 'no-raise))

(test-equal "the turn before the raise runs, and the raise comes back out of uv-run"
  '(returned callback-error prepare-probe call-2 call-2)
  (list first-turn
        (if (uv-callback-error? raised-by-run) 'callback-error raised-by-run)
        (if (prepare-probe? raised-by-run) 'prepare-probe 'not-the-probe)
        (if (prepare-probe? raised-by-run) (prepare-probe-mark raised-by-run) 'no-mark)
        (let ((cause (and (uv-callback-error? raised-by-run)
                          (uv-callback-error-cause raised-by-run))))
          (if (prepare-probe? cause) (prepare-probe-mark cause) 'not-the-cause))))

(test-equal "the callback ran twice, and the loop holds no pending error"
  '(2 no-pending)
  (list raising-calls
        (if (loop-has-pending-error? loop) 'still-pending 'no-pending)))

(test-equal "the handle is still started after its raise: three more turns call it three times"
  '(returned 5 open)
  (list (turns! loop 3) raising-calls (uv-handle-state r)))

;; --- closing ----------------------------------------------------------------------

;; libuv stops a handle it closes. The slot is called here as libuv's
;; trampoline calls it, so that the dispatcher's own test of the state is
;; what keeps the callback from a closing handle.
(test-equal "a closing handle is refused, and a delivery to it calls nothing"
  '(closing (closed prepare) (closed prepare) returned returned 5)
  (begin
    (uv-close! r)
    (list (uv-handle-state r)
          (attempt (lambda () (uv-prepare-start! r (lambda (h) #f))))
          (attempt (lambda () (uv-prepare-stop! r)))
          (attempt (lambda () ((dispatcher-ref 'prepare) (handle-ptr r))))
          (turns! loop 3)
          raising-calls)))

(test-equal "a closed handle is refused"
  '(closed (closed prepare) (closed prepare))
  (list (uv-handle-state r)
        (attempt (lambda () (uv-prepare-start! r (lambda (h) #f))))
        (attempt (lambda () (uv-prepare-stop! r)))))

;; The callback may close its own handle: the third call does.
(define closer-calls 0)
(define closer (make-uv-prepare loop))

(test-equal "a callback that closes its handle on its third call is called three times"
  '(returned returned 3 closed)
  (list (attempt (lambda ()
                   (uv-prepare-start!
                    closer
                    (lambda (handle)
                      (set! closer-calls (+ closer-calls 1))
                      (when (= closer-calls 3) (uv-close! handle))))))
        (turns! loop 6)
        closer-calls
        (uv-handle-state closer)))

(test-equal "the first loop tears down and closes"
  'closed
  (attempt-teardown loop))

;; --- alive, and still able to block -----------------------------------------------

(define alone-loop (make-uv-loop))
(define alone (make-uv-prepare alone-loop))

(test-equal "a started prepare handle keeps its loop alive, and a stopped one does not"
  '(not-alive returned alive returned not-alive)
  (let* ((before (if (uv-loop-alive? alone-loop) 'alive 'not-alive))
         (started (attempt (lambda () (uv-prepare-start! alone (lambda (h) #f)))))
         (during (if (uv-loop-alive? alone-loop) 'alive 'not-alive))
         (stopped (attempt (lambda () (uv-prepare-stop! alone))))
         (after (if (uv-loop-alive? alone-loop) 'alive 'not-alive)))
    (list before started during stopped after)))

(test-equal "the second loop tears down and closes"
  'closed
  (attempt-teardown alone-loop))

;; A loop with a started prepare handle and a timer due in 60 ms sleeps
;; until the timer: each 'once run is one turn, and the callback runs once
;; in each. A handle that kept the loop from blocking, as libuv's idle
;; handle does, would take thousands of turns to reach the timer.
(define idle-loop (make-uv-loop))
(define idle-tally (make-tally))
(define idle-fired #f)

(test-equal "a loop waiting 60 ms on a timer blocks: a few turns, and one call in each"
  '(fired once-a-turn a-few-turns slept)
  (guard (e (#t (list 'raised (describe e))))
    (let ((sleeper (make-uv-prepare idle-loop))
          (timer (make-uv-timer idle-loop)))
      (uv-prepare-start! sleeper (counting idle-tally))
      (uv-update-time! idle-loop)
      (let ((began (uv-now idle-loop)))
        (uv-timer-start! timer (lambda (t) (set! idle-fired #t)) 60 0)
        (let step ((turns 0))
          (if (and (not idle-fired) (< turns 4096))
              (begin (uv-run idle-loop 'once) (step (+ turns 1)))
              (begin
                (uv-update-time! idle-loop)
                (let ((slept (- (uv-now idle-loop) began))
                      (calls (tally-count idle-tally)))
                  (list (if idle-fired 'fired 'never-fired)
                        (if (= calls turns) 'once-a-turn (list 'calls calls 'turns turns))
                        (if (<= turns 8) 'a-few-turns (list 'turns turns))
                        (if (>= slept 50) 'slept (list 'ms slept)))))))))))

;; --- before the turn's I/O ----------------------------------------------------------
;; A turn runs its prepare callbacks, then polls and runs what arrived. An
;; async handle sent before the run is delivered by that poll. So when the
;; wake arrives on turn k, the prepare callback has run k times: once more
;; than a callback run after the poll, as libuv's check handle's is.
(define order-loop (make-uv-loop))
(define order-events '())

(test-equal "the callback runs before its turn's I/O callbacks"
  'before-the-poll
  (guard (e (#t (list 'raised (describe e))))
    (let ((first (make-uv-prepare order-loop))
          (wake (make-uv-async order-loop
                               (lambda (a) (set! order-events (cons 'wake order-events))))))
      (uv-prepare-start! first (lambda (h) (set! order-events (cons 'prepare order-events))))
      (uv-async-send! wake)
      (let step ((turns 0))
        (if (and (not (memq 'wake order-events)) (< turns 16))
            (begin (uv-run order-loop 'nowait) (step (+ turns 1)))
            (let* ((events (reverse order-events))
                   (before-wake (let count ((es events) (n 0))
                                  (if (or (null? es) (eq? (car es) 'wake))
                                      n
                                      (count (cdr es) (+ n 1))))))
              (if (and (memq 'wake events) (= before-wake turns))
                  'before-the-poll
                  (list 'turns turns 'events events))))))))

(test-equal "the order loop tears down and closes"
  'closed
  (attempt-teardown order-loop))

;; --- teardown by call-with-uv-loop ---------------------------------------------------

(define left-started 'not-made)

(test-equal "call-with-uv-loop closes a prepare handle left started"
  '(7 closed)
  (guard (e (#t (list 'raised (describe e))))
    (let ((answer (call-with-uv-loop
                   (lambda (l)
                     (set! left-started (make-uv-prepare l))
                     (uv-prepare-start! left-started (lambda (h) #f))
                     (uv-run l 'nowait)
                     7))))
      (list answer (uv-handle-state left-started)))))

(test-equal "the third loop tears down and closes"
  'closed
  (attempt-teardown idle-loop))

(test-equal "every counter is zero after teardown"
  '()
  (filter (lambda (kv) (not (zero? (cdr kv)))) (live-counts)))

(test-end "prepare")
(exit (if (zero? (test-runner-fail-count runner)) 0 1))
