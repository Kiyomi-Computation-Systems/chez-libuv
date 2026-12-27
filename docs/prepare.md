# Prepare handles

A prepare handle calls your procedure once on every iteration of the loop,
or once every N iterations. The call comes just before the loop looks for
I/O. Use a prepare handle for work that belongs to each iteration, such as
flushing what the callbacks of that iteration queued. You can also use it
for a watchdog that checks something from time to time.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define prepare (make-uv-prepare loop))
(define iterations 0)

(uv-prepare-start! prepare (lambda (p) (set! iterations (+ iterations 1))))

(uv-run loop 'nowait)
(uv-run loop 'nowait)
(uv-run loop 'nowait)
(display iterations) (newline)

(uv-prepare-stop! prepare)
(uv-run loop 'nowait)
(display iterations) (newline)
(display (uv-loop-alive? loop)) (newline)

(uv-loop-teardown! loop)
```

The program prints:

```
3
3
#f
```

Each [`uv-run`](reference.md#uv-run-procedure) with `'nowait` is one
iteration. The callback ran on each of the three iterations while the handle
was started. The callback did not run on the fourth iteration.

## The four steps

1. **Make it** with
   [`make-uv-prepare`](reference.md#make-uv-prepare-procedure), on an open
   loop.
2. **Start it** with
   [`uv-prepare-start!`](reference.md#uv-prepare-start-procedure). Pass a
   procedure of one argument. The procedure receives the handle.
3. **Run the loop.** The callback runs inside `uv-run` and nowhere else.
4. **Close it** with [`uv-close!`](reference.md#uv-close-procedure) when
   you no longer need it. Stopping a prepare handle does not close it.

## When the callback runs

On each iteration, the loop runs the timers that are due, and then runs the
prepare callbacks. After that, the loop waits for I/O and runs the callbacks
for what arrived.

- The callback runs once per iteration, whatever work the iteration has.
- The callback does not run while the loop sleeps. For example,
  suppose that a loop has nothing to do until a timer that is due in 60 ms.
  The loop calls the callback once, sleeps, and calls the callback again on
  the next iteration.
  A started prepare handle costs an idle loop nothing.
- If an I/O callback starts a prepare handle, the prepare callbacks of that
  iteration have already run. The new callback therefore first runs on the
  next iteration.

## Every Nth iteration

Pass [`uv-prepare-start!`](reference.md#uv-prepare-start-procedure) a
third argument, and the callback runs on every Nth iteration instead of
every iteration:

```scheme
(uv-prepare-start! prepare on-prepare every)
```

| Argument     | What to pass                                                  |
|:-------------|:--------------------------------------------------------------|
| `prepare`    | the handle                                                    |
| `on-prepare` | a procedure of one argument; it receives the handle           |
| `every`      | how many iterations make one call: an exact integer from 1 up to, but not including, 2^32. Leave it out for 1 |

The library counts the iterations in C, and calls your procedure only on
every Nth iteration. The iterations between those calls allocate nothing and
take a few nanoseconds at most. Use `every` for a callback that has something
to do only occasionally, on a loop that iterates often.

The count begins when you start the handle. With `every` at 3, the callback
runs on the third iteration after the start, on the sixth, and so on. If you
stop the handle and start it again, the count begins again from zero.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define prepare (make-uv-prepare loop))
(define iteration 0)

(uv-prepare-start! prepare
                   (lambda (p)
                     (display "called on iteration ")
                     (display iteration)
                     (newline))
                   3)

(let next ()
  (when (< iteration 7)
    (set! iteration (+ iteration 1))
    (uv-run loop 'nowait)
    (next)))

(uv-loop-teardown! loop)
```

The program prints:

```
called on iteration 3
called on iteration 6
```

## Start and stop

Starting and stopping both follow libuv:

- **Starting a started handle changes nothing.** The handle keeps the
  callback and the `every` that it was started with, and its count of
  iterations continues. The new arguments are ignored. To change the
  callback or `every`, stop the handle and start it again.
- **Stopping a handle that is not started does nothing.** This is also true
  for a handle that was never started.
- Starting a handle after a stop uses the new callback.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define prepare (make-uv-prepare loop))

(uv-prepare-start! prepare (lambda (p) (display "first\n")))
(uv-prepare-start! prepare (lambda (p) (display "second\n")))
(uv-run loop 'nowait)

(uv-prepare-stop! prepare)
(uv-prepare-stop! prepare)
(uv-prepare-start! prepare (lambda (p) (display "third\n")))
(uv-run loop 'nowait)

(uv-loop-teardown! loop)
```

The program prints:

```
first
third
```

## A started handle keeps the loop alive

A loop is alive while it has work, and a started prepare handle counts as
work. While a prepare handle is started,
[`uv-run`](reference.md#uv-run-procedure) with `'default` does not return,
and [`uv-loop-alive?`](reference.md#uv-loop-alive-procedure) returns `#t`.

The library has no procedure that makes the loop ignore a started handle.
Stop the handle, or close it, when you want to let the loop end. A stopped
handle does not keep the loop alive.

## What a call costs

The library calls this callback in the same way as every other callback
([Callbacks](callbacks.md)). The library finds the handle, guards the call,
and calls your procedure with the handle. On Chez 10.4.1 each call allocates
about 400 bytes and takes a few hundred nanoseconds. Nearly all
of those bytes are for the guard that catches a raise.

A callback that is started for every iteration has that cost on every
iteration of a busy loop. A callback that is started with an `every` above 1
has that cost only on the iterations that call it
([Every Nth iteration](#every-nth-iteration)).

## A raise in the callback

A raise has the same effect as in any callback. The loop stops, and `uv-run`
raises `&uv-callback-error`, which carries what the callback raised
([Callbacks](callbacks.md)). The handle stays started, so the callback runs
again on the next iteration that you run.

## Closing

- [`uv-close!`](reference.md#uv-close-procedure) stops the handle and
  closes it. The callback may close its own handle.
- A prepare procedure called on a closing or closed handle raises
  `&uv-handle-closed`.
- [`uv-loop-teardown!`](reference.md#uv-loop-teardown-procedure) and
  [`call-with-uv-loop`](reference.md#call-with-uv-loop-procedure) close
  any prepare handle that you left open ([The event loop](loops.md)).

## Mistakes that raise a condition

Each prepare procedure checks its arguments first, and raises
`&uv-invalid-argument` with a reason symbol:

| Reason                       | Cause                                          |
|:-----------------------------|:-----------------------------------------------|
| `on-prepare-not-a-procedure` | the callback is not a procedure                |
| `every-out-of-range`         | `every` is not an exact integer in 1 to 2^32 − 1 |
| `not-a-uv-prepare`           | a handle of another kind, such as a timer      |
| `not-a-uv-handle`            | not a handle at all                            |

A prepare procedure called from a thread that does not own the loop raises
`&uv-wrong-thread` ([Threads](threads.md)).

## Read next

- [The event loop](loops.md): what an iteration of the loop is, and tearing
  down the loop.
- [Callbacks](callbacks.md): what a callback may do, and what happens when
  it raises.
- [Timers](timers.md): a callback after a delay, not on every iteration.
