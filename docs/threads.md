# Threads

Each loop belongs to one thread at a time. Only that thread may use the
loop and its handles. Other threads can reach the loop in only one way: they
wake it with an async handle, and the loop's own thread does the work.

```scheme
(import (chezscheme) (libuv))

;; 1. Build the loop on this thread.
(define loop (make-uv-loop))
(define timer (make-uv-timer loop))
(uv-timer-start! timer
                 (lambda (t)
                   (display "the timer fired on the loop thread\n")
                   (uv-close! t))
                 10 0)

;; 2. Hand it over: the thread that runs it owns it from then on.
(define loop-thread (fork-thread (lambda () (uv-run loop 'default))))
(thread-join loop-thread)

;; 3. This thread no longer owns the loop.
(guard (e ((uv-wrong-thread? e)
           (display (list 'wrong-thread (uv-wrong-thread-who e)
                          'owner-is-not-me (not (= (uv-wrong-thread-expected e)
                                                    (uv-wrong-thread-actual e)))))
           (newline)))
  (make-uv-timer loop))

;; 4. Running it again takes it back.
(uv-run loop 'nowait)
(display (list 'made-a-timer (uv-timer? (make-uv-timer loop))))
(newline)
(uv-loop-teardown! loop)
```

The program prints:

```
the timer fired on the loop thread
(wrong-thread make-uv-timer owner-is-not-me #t)
(made-a-timer #t)
```

The library needs a threaded Chez, which is Chez's default build
([installing.md](installing.md)).

## Which thread owns a loop

A loop's owner is:

1. the thread that made the loop, until
2. another thread runs the loop with `uv-run`, or tears it down with
   `uv-loop-teardown!`. That thread is the owner from then on, even after
   `uv-run` returns.

A close with `uv-loop-close!` does not change the owner. A call that raises
without starting its work on the loop does not change the owner either.

A loop belongs to one thread because libuv's loop is not thread-safe. libuv
changes the loop's structures without locks, so two threads that use one loop
at the same time would corrupt it.

While the owner waits inside `uv-run`, other Scheme threads keep running.
They allocate and collect garbage freely, because a waiting loop does not
delay the collector.

## Move a loop to another thread

You can build a loop on one thread and run it on another, as the example
above does:

1. Make the loop and its handles on the first thread.
2. Stop using the loop on that thread.
3. Start the other thread, and make it call `uv-run`. From that call on,
   the other thread owns the loop.

> ⚠️ **Move a loop to another thread only after the first thread has stopped
> using it.** The thread check cannot detect a call made on the old thread
> while the new thread is entering `uv-run`. Such a call can corrupt the
> loop.

## The wrong thread

Most procedures check the thread before they touch anything. When you call
them from a thread that does not own the loop, they raise
[`&uv-wrong-thread`](reference.md#uv-wrong-thread-condition-type) and
change nothing. These procedures are checked:

- every procedure that acts on an open handle (writes, reads, timer starts
  and so on), except `uv-close!` and `uv-async-send!`
- every procedure that makes something on a loop: the handle constructors,
  `uv-accept!`, `uv-spawn!`, `uv-getaddrinfo!` and `uv-getnameinfo!`
- `uv-cancel!` and `uv-update-time!`

The condition has three fields:

| Field      | Accessor                   | What it holds                      |
|:-----------|:---------------------------|:-----------------------------------|
| `who`      | `uv-wrong-thread-who`      | the procedure that raised          |
| `expected` | `uv-wrong-thread-expected` | the id of the thread that owned the loop |
| `actual`   | `uv-wrong-thread-actual`   | the id of the calling thread       |

`expected` and `actual` always differ.

The check covers every procedure that acts on an open handle except
`uv-close!` and `uv-async-send!`, every procedure that makes something on a loop (the handle
constructors, `uv-accept!`, `uv-spawn!`, `uv-getaddrinfo!` and
`uv-getnameinfo!`), `uv-cancel!` and `uv-update-time!`. The other procedures are not checked:

- `uv-close!`
- the loop procedures `uv-stop!`, `uv-loop-close!`, `uv-now`,
  `uv-loop-alive?`, `uv-loop-open?`, `uv-loop-live-handles` and
  `uv-loop-deferred-errors`

These unchecked procedures still belong to the loop's thread. (`uv-run` and
`uv-loop-teardown!` are not checked either. When another thread calls one of
them, that thread becomes the loop's owner.)

> ⚠️ **Call these unchecked procedures only from the loop's thread.** Nothing
> stops `uv-close!` or `uv-stop!` from running on another thread. There, they race
> with the loop's own thread on structures that have no lock. To stop or
> close something from another thread, wake the loop instead
> ([below](#wake-a-loop-from-another-thread)).

The same rule applies inside an engine. An engine can be suspended inside a
checked procedure while the loop moves to another thread. When the engine is
resumed, the checked procedure raises `&uv-wrong-thread`. An unchecked
procedure does not raise it. The unchecked procedure continues, on the wrong
thread.

> ⚠️ **Do not move a loop to another thread while an engine is suspended
> inside `uv-close!`** on one of the loop's handles. When that engine is
> resumed, `uv-close!` closes the handle from a thread that does not own the
> loop.

## One call inside a loop at a time

`uv-run`, `uv-loop-close!` and `uv-loop-teardown!` each claim the loop
before they call libuv, and release the claim when they are done. While
one call holds the claim, the others raise
[`&uv-invalid-argument`](reference.md#uv-invalid-argument-condition-type)
with reason `'loop-running`, from any thread. A call that raises this
condition changes nothing, not even the owner.

A callback is inside a run, so these calls raise the same condition there:

```scheme
(define (reason thunk)
  (guard (e ((uv-invalid-argument? e) (uv-invalid-argument-reason e)))
    (thunk)
    'no-refusal))

(uv-timer-start! timer
                 (lambda (t)
                   (display (list 'run (reason (lambda () (uv-run loop 'nowait)))
                                  'close (reason (lambda () (uv-loop-close! loop)))
                                  'teardown (reason (lambda () (uv-loop-teardown! loop)))))
                   (newline)
                   (uv-close! t))
                 0 0)
(uv-run loop 'default)
```

The program prints:

```
(run loop-running close loop-running teardown loop-running)
```

The loop's callbacks therefore never run on two threads at the same time.
Running one loop from two threads is still a bug in the caller, but the
second call raises a named condition instead of corrupting anything.

A teardown claims the loop separately for each of its steps: starting the
closes, each run that drains the loop, and closing the loop. Another call can
claim the loop between two steps. In that case:

- A teardown that finds the loop already closed returns and does nothing
  more.
- A teardown that finds the loop claimed raises `&uv-invalid-argument` with
  reason `'loop-running`. The loop's handles are already closing. Call the
  teardown again later to finish.

## Wake a loop from another thread

With an async handle, another thread asks the loop's thread to do something.

- [`make-uv-async`](reference.md#make-uv-async-procedure) `(loop on-wake)`
  makes an async handle. Call it on the loop's thread.
- [`uv-async-send!`](reference.md#uv-async-send-procedure) `(async)` wakes
  the loop. You may call it from **any** thread. No other procedure that
  acts on a handle allows this.
- When the loop wakes, it calls `on-wake` on the loop's thread, with the
  async handle.

**Sends coalesce.** Several sends can produce one call of `on-wake`, so do
not use the sends themselves to pass work. Keep your own queue, and make
`on-wake` empty the queue. `on-wake` may also find the queue empty.

**A send made after a close has begun raises a condition.** A send either
finishes before a close begins, or raises
[`&uv-handle-closed`](reference.md#uv-handle-closed-condition-type)
without touching the handle. This is true from any thread, and inside
engines.

> ⚠️ **A close drops wakes that are still pending.** After `uv-close!` has
> started on an async handle, `on-wake` never runs again, even for a send
> made before the close. Items that you queued for `on-wake` are lost unless
> you empty the queue once more yourself after closing.

> ⚠️ **An open async handle keeps `uv-run 'default` from returning.**
> You cannot exempt an async handle from this rule. Close the handle when you
> are done with it, or the run never ends.

When a send raises `&uv-handle-closed`, the sender knows only that its wake
was not sent. To know exactly which items will be handled, follow these
steps:

1. Keep your own mutex, a queue, and an "open" flag.
2. A sender takes the mutex and checks the flag. Only if the flag is set, the
   sender queues its item and sends. A sender that finds the flag clear knows
   that its item was not queued.
3. `on-wake` takes the mutex to empty the queue, then handles the items.
4. To shut down, the loop's thread clears the flag under the mutex, then
   closes the async handle, then empties the queue one last time.

Every item that was queued is then handled. In this example a worker thread
sends five items:

```scheme
(import (chezscheme) (libuv))

(define loop (make-uv-loop))

;; Your own queue, guarded by your own mutex, with an open flag.
(define lock (make-mutex))
(define queue '())
(define open #t)
(define handled '())

(define (take-all!)
  (with-mutex lock
    (let ((items (reverse queue)))
      (set! queue '())
      items)))

(define (handle! items)
  (set! handled (append handled items)))

(define async
  (make-uv-async loop
                 (lambda (a)                    ; runs on the loop thread
                   (handle! (take-all!))        ; may find the queue empty
                   (when (>= (length handled) 5)
                     (with-mutex lock (set! open #f))
                     (uv-close! a)
                     (handle! (take-all!))))))  ; the final drain

;; Any thread: queue an item and wake the loop, or answer #f.
(define (submit! item)
  (with-mutex lock
    (and open
         (begin
           (set! queue (cons item queue))
           (uv-async-send! async)
           #t))))

(define worker
  (fork-thread
   (lambda ()
     (do ((i 1 (+ i 1))) ((> i 5))
       (submit! i)))))

(uv-run loop 'default)            ; returns once the async is closed
(thread-join worker)
(display (list 'handled handled 'late-submit (submit! 6)))
(newline)
(uv-loop-teardown! loop)
```

The program prints:

```
(handled (1 2 3 4 5) late-submit #f)
```

The run ended because `on-wake` closed the async handle. You can use the same
pattern to stop a loop from another thread. Send a wake, and make `on-wake`
close what keeps the loop running, or call `uv-stop!`.

`uv-async-send!` holds its handle's lock only during one native call,
with interrupts disabled. You may therefore call `uv-async-send!` with
interrupts disabled, or from a collect-request handler. When several threads
send to one handle, they take that lock one at a time.

## Several loops on several threads

Each thread can run its own loop, at the same time as the others. For
example, a program can run one loop per core.

```scheme
(import (chezscheme) (libuv))

(define (count-ticks name ticks)
  (call-with-uv-loop
   (lambda (loop)
     (let ((timer (make-uv-timer loop))
           (count 0))
       (uv-timer-start! timer
                        (lambda (t)
                          (set! count (+ count 1))
                          (when (= count ticks) (uv-close! t)))
                        0 5)
       (uv-run loop 'default)
       (list name count)))))

(define results (make-vector 2 #f))
(define a (fork-thread (lambda () (vector-set! results 0 (count-ticks 'a 3)))))
(define b (fork-thread (lambda () (vector-set! results 1 (count-ticks 'b 4)))))
(thread-join a)
(thread-join b)
(display results)
(newline)
```

The program prints:

```
#((a 3) (b 4))
```

The loops share one thing: the library's table that maps libuv's pointers to
your handles and requests. The table has one lock. Every constructor,
callback and close holds the lock briefly, for one or two table operations.
These are the measured costs:

- On one thread, this costs about 30 ns each time, and allocates nothing.
- Threads that only make, fire and close handles contend for the lock. At
  four threads, timers made and closed that way took 1.6 to 2.2 times as long
  as with a table for each loop.
- A loopback round trip took as long as with a table for each loop, up to
  four threads, because each loop thread spends most of its time waiting on
  the kernel. At eight threads the round trip took 7% longer, which is within
  the variation between runs.

Two procedures copy the whole table, with every loop's entries, while they
hold the lock: `uv-loop-teardown!` and `uv-loop-live-handles`. Every exit
from `call-with-uv-loop` therefore copies the table too. One such call took
about 0.7 ms at 100,000 entries, and 13 ms at 1,000,000, on macOS arm64. Every
other loop's thread waits for the copy to finish at its next constructor,
callback or close.

## Read next

- [loops.md](loops.md): running, stopping and tearing down a loop.
- [callbacks.md](callbacks.md): raises, escapes and engines inside
  callbacks.
- [dns.md](dns.md): the one feature that uses libuv's worker threads.
- [errors.md](errors.md): every condition type.
