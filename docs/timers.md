# Timers

A timer calls your procedure after a delay, either once or repeatedly. A
timer is a handle, like a TCP socket. You make the timer on a loop, start
it, and close it when you no longer need it.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define timer (make-uv-timer loop))

(uv-timer-start! timer
                 (lambda (t)
                   (display "fired once\n")
                   (uv-close! t))
                 50     ; fire after 50 ms
                 0)     ; 0 means never repeat

(uv-run loop 'default)
(uv-loop-teardown! loop)
```

The program prints:

```
fired once
```

## The four steps

1. **Make it** with [`make-uv-timer`](reference.md#make-uv-timer-procedure),
   on an open loop.
2. **Start it** with
   [`uv-timer-start!`](reference.md#uv-timer-start-procedure).
3. **Run the loop.** The callback runs inside
   [`uv-run`](reference.md#uv-run-procedure) and nowhere else. Even a timer
   with a delay of 0 does not fire until you run the loop.
4. **Close it** with [`uv-close!`](reference.md#uv-close-procedure) when
   you no longer need it. Stopping a timer does not close it.

## Starting a timer

```scheme
(uv-timer-start! timer on-timeout timeout-ms repeat-ms)
```

| Argument     | What to pass                                                       |
|:-------------|:-------------------------------------------------------------------|
| `timer`      | the timer                                                          |
| `on-timeout` | a procedure of one argument; it receives the timer itself          |
| `timeout-ms` | milliseconds until the first fire                                  |
| `repeat-ms`  | milliseconds between later fires, or `0` to fire once              |

Note the order: the callback comes **before** the two delays.

Both delays are exact integers from 0 up to, but not including, 2^64. If
you start a timer that is already running, the timer starts again with the
new callback and delays.

The callback receives the timer, so you can use one procedure for many
timers. The callback can also stop or close the timer that it was called
for.

## Repeating timers

Set `repeat-ms` to a value above 0, and the timer fires repeatedly until
you stop or close it.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define timer (make-uv-timer loop))
(define ticks 0)

(uv-timer-start! timer
                 (lambda (t)
                   (set! ticks (+ ticks 1))
                   (display "tick ") (display ticks) (newline)
                   (when (= ticks 3)
                     (uv-close! t)))
                 0      ; first fire on the next loop iteration
                 20)    ; then every 20 ms

(display (uv-timer-repeat timer)) (newline)
(uv-run loop 'default)
(display (uv-handle-state timer)) (newline)
(uv-loop-teardown! loop)
```

The program prints:

```
20
tick 1
tick 2
tick 3
closed
```

[`uv-timer-repeat`](reference.md#uv-timer-repeat-procedure) returns the
repeat interval, and
[`uv-timer-set-repeat!`](reference.md#uv-timer-set-repeat-procedure)
changes it.

In this program `uv-run` returned without a call to stop it. When the timer
closed, the loop had nothing left to wait for.

## Stop and again

[`uv-timer-stop!`](reference.md#uv-timer-stop-procedure) stops a timer, so
that it does not fire. The timer stays open, and it keeps its callback.

[`uv-timer-again!`](reference.md#uv-timer-again-procedure) restarts a
repeating timer with the callback that the timer already has. The timer
waits for the repeat interval, and then repeats at that interval. The wait
is counted from the loop's cached time
([The cached clock](#the-cached-clock)).

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define timer (make-uv-timer loop))
(define fired 0)

(uv-timer-start! timer (lambda (t) (set! fired (+ fired 1))) 10 0)
(uv-timer-stop! timer)               ; disarmed before it could fire
(uv-run loop 'default)               ; returns at once: nothing is armed
(display fired) (newline)

(uv-timer-set-repeat! timer 10)      ; give it a repeat interval,
(uv-timer-again! timer)              ; and restart it with the same callback
(uv-run loop 'once)
(uv-timer-stop! timer)
(display fired) (newline)
(uv-loop-teardown! loop)
```

The program prints:

```
0
1
```

In two cases `uv-timer-again!` does nothing useful:

- **The timer was never started.** The timer has no callback to restart.
  `uv-timer-again!` raises an `&uv-errno-error` whose errno is `EINVAL`.
- **The timer's repeat interval is 0.** `uv-timer-again!` does not change
  the timer. A one-shot timer that is still pending still fires once, at its
  first deadline.

### An idle timeout

`uv-timer-again!` is the natural way to make a timer fire only after
activity stops. Each sign of activity moves the deadline later.

```scheme
(import (rnrs) (libuv))

;; An idle timeout: the timer fires only when 100 ms pass with no activity.
;; Each bit of activity calls uv-timer-again!, which starts the wait over.
(define loop (make-uv-loop))
(define idle (make-uv-timer loop))
(define activity (make-uv-timer loop))
(define pokes 0)

(uv-timer-start! idle
                 (lambda (t)
                   (display "idle after ") (display pokes) (display " pokes\n")
                   (uv-close! t)
                   (uv-close! activity))
                 100 100)          ; repeat must be set for again to restart

(uv-timer-start! activity
                 (lambda (t)
                   (set! pokes (+ pokes 1))
                   (uv-timer-again! idle)       ; push the deadline back
                   (when (= pokes 5) (uv-timer-stop! t)))
                 30 30)

(uv-run loop 'default)
(uv-loop-teardown! loop)
```

The program prints:

```
idle after 5 pokes
```

## The cached clock

The loop does not read the clock every time you ask for the time. The loop
reads the clock once per iteration and keeps the result.
[`uv-now`](reference.md#uv-now-procedure) returns that cached time in
milliseconds. A timer's delay counts from the cached time, not from the
real time.

Usually the cached time and the real time are close. The difference grows
when a callback holds the loop: the callback does slow work, and only then
starts a timer. The cached time is still from before the slow work, so the
new timer is due early, or immediately.

One call corrects this. Call
[`uv-update-time!`](reference.md#uv-update-time-procedure) before you start
the timer, and the cached time is updated from the clock.

> ⚠️ After a callback has held the loop, call `uv-update-time!` before you
> start a timer. Otherwise the timer fires early, because its delay started
> before your callback did its work.

This program holds the loop for 200 ms in a callback, and then starts a
100 ms timer. The program checks whether at least 100 ms really passed:

```scheme
(import (rnrs) (libuv)
        (only (chezscheme) real-time))

;; Busy for about MS milliseconds, holding the loop.
(define (hold-loop ms)
  (let ((until (+ (real-time) ms)))
    (let spin () (when (< (real-time) until) (spin)))))

(define (arm-after-busy-callback refresh?)
  (let* ((loop (make-uv-loop))
         (kick (make-uv-timer loop))
         (deadline (make-uv-timer loop))
         (elapsed #f))
    (uv-timer-start! kick
                     (lambda (t)
                       (hold-loop 200)
                       (when refresh? (uv-update-time! loop))
                       (let ((armed-at (real-time)))
                         (uv-timer-start! deadline
                                          (lambda (d)
                                            (set! elapsed (- (real-time) armed-at))
                                            (uv-close! d))
                                          100 0))
                       (uv-close! t))
                     0 0)
    (uv-run loop 'default)
    (uv-loop-teardown! loop)
    elapsed))

(display (list 'without-update (>= (arm-after-busy-callback #f) 100))) (newline)
(display (list 'with-update (>= (arm-after-busy-callback #t) 100))) (newline)
```

The program prints:

```
(without-update #f)
(with-update #t)
```

`uv-update-time!` runs nothing and is safe to call while the loop runs.
Call `uv-update-time!` on the loop's own thread. From any other thread it
raises `&uv-wrong-thread` ([Threads](threads.md)).

## Closing a timer

[`uv-close!`](reference.md#uv-close-procedure) starts the close. The loop
finishes the close on its next run, and only then is the timer's memory
freed. Until then, the timer is `closing`, and it does not fire.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define timer (make-uv-timer loop))

(uv-timer-start! timer (lambda (t) (display "never\n")) 0 10)
(uv-close! timer (lambda () (display "closed\n")))
(display (uv-handle-state timer)) (newline)   ; the close has only started
(uv-run loop 'default)                        ; the loop finishes it
(display (uv-handle-state timer)) (newline)

(display
 (guard (e ((uv-handle-closed? e) 'handle-closed))
   (uv-timer-start! timer (lambda (t) #f) 10 0)
   'no-raise))
(newline)
(uv-loop-teardown! loop)
```

The program prints:

```
closing
closed
closed
handle-closed
```

- The optional second argument to `uv-close!` is a callback of no
  arguments. This callback runs when the close is finished.
- Closing a timer twice does nothing. The first close callback is the one
  that runs.
- You do not need to stop a timer before you close it.
- A timer procedure called on a closed timer raises `&uv-handle-closed`
  without touching freed memory.
- [`uv-loop-teardown!`](reference.md#uv-loop-teardown-procedure) closes any
  timer that you left open ([The event loop](loops.md)).

## Mistakes that raise a condition

Every timer procedure checks its arguments first, and raises
`&uv-invalid-argument` with a reason symbol:

| Reason                         | Cause                                             |
|:-------------------------------|:--------------------------------------------------|
| `timeout-out-of-range`         | `timeout-ms` is not an exact integer in 0 to 2^64 − 1 |
| `repeat-out-of-range`          | the same, for `repeat-ms`                         |
| `on-timeout-not-a-procedure`   | the callback is not a procedure, often because the delays came first |
| `not-a-uv-timer`               | a handle of another kind, such as a TCP handle    |
| `not-a-uv-handle`              | not a handle at all                               |

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define timer (make-uv-timer loop))
(define tcp (make-uv-tcp loop))

(define (reason thunk)
  (guard (e ((uv-invalid-argument? e) (uv-invalid-argument-reason e)))
    (thunk)
    'no-raise))

(display (reason (lambda () (uv-timer-start! timer (lambda (t) #f) -1 0)))) (newline)
(display (reason (lambda () (uv-timer-start! timer 100 0 0)))) (newline)
(display (reason (lambda () (uv-timer-stop! tcp)))) (newline)
(uv-loop-teardown! loop)
```

The program prints:

```
timeout-out-of-range
on-timeout-not-a-procedure
not-a-uv-timer
```

[Errors](errors.md) describes the condition types.

## Read next

- [The event loop](loops.md): running the loop, and tearing it down.
- [Callbacks](callbacks.md): what a callback such as `on-timeout` may do,
  and what happens when it raises.
- [Prepare handles](prepare.md): a callback on every iteration of the loop,
  not after a delay.
- [TCP and streams](tcp.md): the other handle that you will use most.
