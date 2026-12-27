# The event loop

A loop waits for events. You give the loop things to watch, such as a timer
or a socket. When you run the loop, it waits until something happens to one of
them, then calls your procedure for that event. Nothing happens until you run
the loop.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))                 ; 1. make a loop
(define timer (make-uv-timer loop))          ; 2. give it something to do
(uv-timer-start! timer
                 (lambda (t)
                   (display "the timer fired\n")
                   (uv-close! t))
                 10 0)                       ; once, after 10 ms
(display (uv-run loop 'default))             ; 3. run it until it is done
(newline)
(uv-loop-teardown! loop)                     ; 4. free it
```

The program prints:

```
the timer fired
#f
```

## The life of a loop

1. **Make** the loop with
   [`make-uv-loop`](reference.md#make-uv-loop-procedure).
2. **Add handles** to the loop: timers, TCP sockets, processes and the rest.
   Each handle is made on one loop and stays on that loop.
3. **Run** the loop with [`uv-run`](reference.md#uv-run-procedure). Your
   callbacks run inside `uv-run`, and nowhere else.
4. **Tear the loop down** with
   [`uv-loop-teardown!`](reference.md#uv-loop-teardown-procedure). The
   teardown closes what is still open and frees the loop.

[`call-with-uv-loop`](reference.md#call-with-uv-loop-procedure) can do steps
1 and 4 for you ([below](#let-call-with-uv-loop-do-it)).

> ⚠️ **The garbage collector does not free loops or handles.** If you
> drop a loop without tearing it down, the loop and every handle still open on
> it stay allocated until the process exits. Tear down every loop that you
> make.

## Make a loop

```scheme
(define loop (make-uv-loop))
```

When you make the first loop, the library also loads and checks the native
library. A loop belongs to the thread that made it, until another thread runs
it ([threads.md](threads.md)).

`uv-loop?` tests whether a value is a loop, and
[`uv-loop-open?`](reference.md#uv-loop-open-procedure) tests whether a loop is
still open.

## Run it

`(uv-run loop mode)` runs the loop, and calls your callbacks when their
events arrive. `mode` sets how long the run continues:

| Mode       | What it does                                                        |
|:-----------|:--------------------------------------------------------------------|
| `'default` | Runs until nothing is left to do. This is the default.              |
| `'once`    | Runs one iteration. Waits for something to happen if nothing has.   |
| `'nowait`  | Runs one iteration without waiting. Handles only what is ready now. |

`uv-run` returns `#t` if work remains, and `#f` if no work remains. For any
other mode, `uv-run` raises
[`&uv-invalid-argument`](reference.md#uv-invalid-argument-condition-type)
with reason `'unknown-run-mode`.

```scheme
(define timer (make-uv-timer loop))
(define fired 0)
(uv-timer-start! timer
                 (lambda (t) (set! fired (+ fired 1)) (uv-close! t))
                 50 0)

;; 'nowait looks once and returns: the timer is not due yet.
(display (list 'nowait (uv-run loop 'nowait) 'fired fired))
(newline)

;; 'once can return before a timer is due, so run it in a capped loop.
(let step ((turns 0))
  (when (and (= fired 0) (< turns 100))
    (uv-run loop 'once)
    (step (+ turns 1))))
(display (list 'once 'fired fired))
(newline)

;; 'default runs until nothing is left: the timer closed, so that is now.
(display (list 'default (uv-run loop 'default)))
(newline)
```

The program prints:

```
(nowait #t fired 0)
(once fired 1)
(default #f)
```

A single run with `'once` is not guaranteed to fire a timer that will soon be
due, because libuv can end the iteration first. When you step a loop with
`'once`, step it until the event that you wait for has happened, and limit
the number of iterations. Never rely on a single call.

**What keeps `'default` running.** Anything active keeps the run going, such
as a started timer, a listening server, an open async handle, or a connect
that is still in progress. A handle that is open but idle, such as a timer
that was never started, does not keep the run going.

> ⚠️ **An open listening server or async handle keeps `'default` running
> forever.** Close the handle when you are done with it, or stop the run with
> `uv-stop!`. Otherwise `uv-run` never returns.

## Stop a run early

[`uv-stop!`](reference.md#uv-stop-procedure) asks the current run to end.
Call `uv-stop!` from inside a callback. `uv-run` then returns, even though
work remains.

```scheme
(define timer (make-uv-timer loop))
(define fires 0)
(uv-timer-start! timer
                 (lambda (t)
                   (set! fires (+ fires 1))
                   (when (= fires 3) (uv-stop! loop)))
                 0 10)                       ; now, then every 10 ms

(display (list 'run (uv-run loop 'default) 'fires fires
               'alive (uv-loop-alive? loop)))
(newline)

(uv-close! timer)
(display (list 'run (uv-run loop 'default) 'alive (uv-loop-alive? loop)))
(newline)
(uv-loop-close! loop)
(display (list 'open (uv-loop-open? loop)))
(newline)
```

The program prints:

```
(run #t fires 3 alive #t)
(run #f alive #f)
(open #f)
```

The first run stopped while the repeating timer was still active, so
`uv-run` returned `#t`.
[`uv-loop-alive?`](reference.md#uv-loop-alive-procedure) returns the same
information without running anything.

A raise from a callback also ends the run
([callbacks.md](callbacks.md#when-a-callback-raises)). `uv-stop!` and a raise
are the only two ways to end a run early. A continuation that escapes a
callback does not end the run. It breaks the loop
([callbacks.md](callbacks.md#escapes)).

## Close the loop

[`uv-loop-close!`](reference.md#uv-loop-close-procedure) closes a loop and
frees it. The close succeeds only when every handle on the loop has finished
closing, and no request, such as a DNS lookup, is still in progress.
Otherwise `uv-loop-close!` raises an
[`&uv-errno-error`](reference.md#uv-errno-error-condition-type) whose
errno is `'EBUSY`, and the loop stays open.

```scheme
(define timer (make-uv-timer loop))           ; open, never started

(guard (e ((uv-errno-error? e)
           (display (list 'refused (uv-errno-error-errno e)))
           (newline)))
  (uv-loop-close! loop))
```

The program prints:

```
(refused EBUSY)
```

Closing a closed loop does nothing.

A raise from a callback can still be waiting to be delivered when you close
the loop. A close that succeeds raises it, as `uv-run` would have done. The
loop is already closed at that point. A close that fails with `'EBUSY`
delivers nothing, and the raise continues to wait.

## Tear it down

Usually you want
[`uv-loop-teardown!`](reference.md#uv-loop-teardown-procedure) instead of
a close. The teardown finishes everything for you:

1. It cancels the loop's DNS lookups that have not started yet.
2. It starts closing every handle that is still open.
3. It runs the loop until those closes, and any requests still in
   progress, have finished. Their callbacks run during this step.
4. It closes the loop.

This code continues the example above:

```scheme
(uv-loop-teardown! loop)                      ; closes the timer, then the loop
(display (list 'open (uv-loop-open? loop) 'timer (uv-handle-state timer)))
(newline)
(uv-loop-teardown! loop)                      ; a second time does nothing
(uv-loop-close! loop)                         ; and so does a close
```

The program prints:

```
(open #f timer closed)
```

- If a callback raises during the teardown, the teardown finishes first,
  then raises the first such raise.
- A DNS lookup that is already running cannot be stopped. The teardown
  waits for the lookup, up to the system resolver's own timeout
  ([dns.md](dns.md)).
- The teardown runs the loop at most 1,024 times. If the loop still has
  work after that, the loop stays open, and the teardown raises an
  [`&uv-error`](reference.md#uv-error-condition-type) whose message states
  this.

## Let call-with-uv-loop do it

`(call-with-uv-loop proc)` makes a loop, calls `proc` with it, and tears
the loop down however `proc` ends: by returning, by raising, or by a
continuation that leaves it. `call-with-uv-loop` returns what `proc` returns,
unless the teardown itself raises. In that case `call-with-uv-loop` raises the
teardown's raise, in place of `proc`'s value or raise
([callbacks.md](callbacks.md#when-the-teardown-raises)).

In two cases the loop is never freed: an escape from a close callback
([callbacks.md](callbacks.md#escapes)), and an engine dropped inside the
teardown ([callbacks.md](callbacks.md#engines-inside-call-with-uv-loop)).

```scheme
(define kept #f)

(define fires
  (call-with-uv-loop
   (lambda (loop)
     (set! kept loop)
     (let ((timer (make-uv-timer loop))
           (count 0))
       (uv-timer-start! timer
                        (lambda (t)
                          (set! count (+ count 1))
                          (when (= count 3) (uv-stop! loop)))
                        0 10)
       (make-uv-tcp loop)                     ; left open on purpose
       (uv-run loop 'default)
       count))))

(display (list 'fires fires 'loop-open (uv-loop-open? kept)))
(newline)
```

The program prints:

```
(fires 3 loop-open #f)
```

The timer and the TCP handle were still open when the body returned. The
teardown closed them.

`proc` runs once. After control has left `proc`, a continuation that tries to
re-enter `proc` raises instead.
[callbacks.md](callbacks.md#raises-from-the-body-of-call-with-uv-loop)
describes what happens to a raise from the body.

## Cached time

[`uv-now`](reference.md#uv-now-procedure) returns the loop's current time, in
milliseconds. The time is a cached value. The loop reads the clock once per
iteration, and the value does not change between those reads.

[`uv-update-time!`](reference.md#uv-update-time-procedure) reads the clock
again immediately. It runs no callbacks, and you may call it while the loop
runs.

```scheme
(uv-timer-start! timer
                 (lambda (t)
                   (let ((a (uv-now loop)))
                     (sleep (make-time 'time-duration 0 1))   ; hold the loop 1 s
                     (let ((b (uv-now loop)))
                       (uv-update-time! loop)
                       (let ((c (uv-now loop)))
                         (display (list 'cached-time-moved (not (= a b))
                                        'after-update-moved-1s (>= (- c a) 1000)))
                         (newline))))
                   (uv-close! t))
                 0 0)
```

The program prints:

```
(cached-time-moved #f after-update-moved-1s #t)
```

(`sleep` and `make-time` come from `(chezscheme)`.)

**Why it matters: timers count from the cached time.** For example, a callback
works for a second, then starts a 100 ms timer. The timer counts from the time
that was cached before that second, so the timer is due immediately. If you
call `uv-update-time!` first, the timer counts from the real current time
([timers.md](timers.md)).

`uv-update-time!` checks that you call it on the loop's thread
([threads.md](threads.md)). `uv-now` does not check the thread, but you must
call it only on the loop's thread too.

## Live handles

[`uv-loop-live-handles`](reference.md#uv-loop-live-handles-procedure)
returns a new list of the handles on the loop. A handle leaves the list
when its close has finished, not when its close starts.

```scheme
(define a (make-uv-timer loop))
(define b (make-uv-tcp loop))
(display (list 'live (length (uv-loop-live-handles loop))))
(newline)
(uv-close! a)
(display (list 'after-close (length (uv-loop-live-handles loop))))
(newline)
(uv-run loop 'nowait)
(display (list 'after-run (length (uv-loop-live-handles loop))))
(newline)
```

The program prints:

```
(live 2)
(after-close 2)
(after-run 1)
```

`uv-loop-live-handles` is a debugging aid. It copies a table that every loop
in the process shares, so each call has a cost
([threads.md](threads.md#several-loops-on-several-threads)).

## Deferred errors

When a callback raises, `uv-run` raises it again
([callbacks.md](callbacks.md#when-a-callback-raises)). `uv-run` raises only
the first raise of a run. The library keeps every later raise in the same
run, in order, and
[`uv-loop-deferred-errors`](reference.md#uv-loop-deferred-errors-procedure)
returns a list of them.

```scheme
(define (failing-timer message)
  (let ((t (make-uv-timer loop)))
    (uv-timer-start! t (lambda (t) (error 'on-timeout message)) 0 0)
    t))
(failing-timer "first")
(failing-timer "second")

(guard (e ((uv-callback-error? e)
           (display (list 'raised (condition-message e)))
           (newline)))
  (uv-run loop 'default))

(display (list 'deferred (map condition-message (uv-loop-deferred-errors loop))))
(newline)
```

The program prints:

```
(raised first)
(deferred (second))
```

- The list starts empty at each run, so read it before you run the loop
  again.
- Read the list before you close the loop, too. On a closed loop,
  `uv-loop-deferred-errors` raises
  [`&uv-handle-closed`](reference.md#uv-handle-closed-condition-type).

## Stack headroom

Every run needs some free C stack. When a continuation leaves a callback, the
C frames of the run stay on the thread's stack for as long as the thread lives
([callbacks.md](callbacks.md#what-an-escape-costs)). If enough of these
frames stay, the stack overflows and the process crashes.

Before each run, the library therefore measures how much C stack the thread
has left. With less than 128 KiB left, `uv-run` does not start the run. It
raises
[`&uv-stack-exhausted`](reference.md#uv-stack-exhausted-condition-type).
The fields of the condition contain how much stack was left (`headroom`) and
how much the run needed (`floor`). A teardown needs only 64 KiB, so you can
still tear down a loop after `uv-run` has raised this condition for it.
`call-with-uv-loop` also still tears its loop down when a `uv-run` inside it
raised this condition.

```scheme
(guard (e ((uv-stack-exhausted? e)
           (display (list 'stack-exhausted
                          (uv-stack-exhausted-headroom e)
                          (uv-stack-exhausted-floor e)))
           (newline)))
  (call-with-uv-loop
   (lambda (loop)
     (let ((timer (make-uv-timer loop)))
       (uv-timer-start! timer (lambda (t) (uv-close! t)) 0 0)
       (uv-run loop 'default)
       (display "ran normally\n")))))
```

On the main thread, which has plenty of stack, the program prints:

```
ran normally
```

> ⚠️ **A thread that gets `&uv-stack-exhausted` cannot get its stack
> back.** Trying again does not help. Tear down the thread's loops and end the
> thread. If your program regularly leaves callbacks by continuation, do it on
> a thread that you can end.

## Read next

- [callbacks.md](callbacks.md): what a callback may do, raises, escapes
  and engines.
- [threads.md](threads.md): which thread owns a loop, and waking a loop from
  another thread.
- [timers.md](timers.md): one-shot and repeating timers.
- [errors.md](errors.md): every condition type.
