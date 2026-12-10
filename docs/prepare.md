# Prepare handles

A prepare handle calls your function once on every turn of the loop, just
before the loop looks for I/O, or once every so many turns. Use it for
work that belongs to each turn, such as flushing what the turn's
callbacks queued, or for a watchdog that looks in now and then.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define prepare (make-uv-prepare loop))
(define turns 0)

(uv-prepare-start! prepare (lambda (p) (set! turns (+ turns 1))))

(uv-run loop 'nowait)
(uv-run loop 'nowait)
(uv-run loop 'nowait)
(display turns) (newline)

(uv-prepare-stop! prepare)
(uv-run loop 'nowait)
(display turns) (newline)
(display (uv-loop-alive? loop)) (newline)

(uv-loop-teardown! loop)
```

It prints:

```
3
3
#f
```

Each [`uv-run`](reference.md#uv-run-procedure) with `'nowait` is one turn.
The callback ran on each of the three turns while the handle was started,
and not on the fourth.

## The four steps

1. **Make it** with
   [`make-uv-prepare`](reference.md#make-uv-prepare-procedure), on an open
   loop.
2. **Start it** with
   [`uv-prepare-start!`](reference.md#uv-prepare-start-procedure), giving
   a procedure of one argument. It receives the handle.
3. **Run the loop.** The callback runs inside `uv-run` and nowhere else.
4. **Close it** with [`uv-close!`](reference.md#uv-close-procedure) when
   you no longer need it. Stopping a prepare handle does not close it.

## When the callback runs

A turn of the loop runs the timers that are due, then the prepare
callbacks, then waits for I/O and runs what arrived.

- The callback runs once a turn, whatever the turn finds to do.
- It does not run while the loop sleeps. A loop with nothing to do until
  a timer in 60 ms calls it once, sleeps, and calls it again on the next
  turn. A started prepare handle costs an idle loop nothing.
- A start made from an I/O callback comes after that turn's prepare
  callbacks have run, so the callback first runs on the next turn.

## Every Nth turn

Give [`uv-prepare-start!`](reference.md#uv-prepare-start-procedure) a
third argument, and the callback runs on every Nth turn instead of every
turn:

```scheme
(uv-prepare-start! prepare on-prepare every)
```

| Argument     | What to pass                                                  |
|:-------------|:--------------------------------------------------------------|
| `prepare`    | the handle                                                    |
| `on-prepare` | a procedure of one argument; it receives the handle           |
| `every`      | how many turns make one call: an exact integer from 1 up to, but not including, 2^32. Leave it out for 1 |

The library counts the turns in C, and your procedure is entered only on
the turns that call it. The turns between allocate nothing and take a
few nanoseconds at most. Use it for a callback
that has something to do only once in a while, on a loop that turns often.

The count starts at the start. With `every` at 3, the callback runs on
the third turn after the start, the sixth, and so on. A stop and a new
start count from zero again.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define prepare (make-uv-prepare loop))
(define turn 0)

(uv-prepare-start! prepare
                   (lambda (p) (display "called on turn ") (display turn) (newline))
                   3)

(let next ()
  (when (< turn 7)
    (set! turn (+ turn 1))
    (uv-run loop 'nowait)
    (next)))

(uv-loop-teardown! loop)
```

It prints:

```
called on turn 3
called on turn 6
```

## Start and stop

Both follow libuv:

- **A start on a started handle changes nothing.** The callback and the
  `every` the handle was started with stay, its count of turns goes on,
  and the new arguments are dropped. To change either, stop the handle
  and start it again.
- **A stop of a handle that is not started does nothing.** That holds for
  one never started too.
- A start after a stop takes the new callback.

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

It prints:

```
first
third
```

## A started handle keeps the loop alive

A loop is alive while it has work, and a started prepare handle counts as
work. [`uv-run`](reference.md#uv-run-procedure) with `'default` does not
return while one is started, and
[`uv-loop-alive?`](reference.md#uv-loop-alive-procedure) answers `#t`.

The library has no verb that takes a handle out of that count. Stop the
handle, or close it, when the loop should be free to end. A stopped
handle does not keep the loop alive.

## What a call costs

The callback is delivered as every callback is
([callbacks.md](callbacks.md)): the library finds the handle, guards the
call, and calls your procedure with the handle. On Chez 10.4.1 that
allocates about 400 bytes a call, nearly all of it the guard that
contains a raise, and takes a few hundred nanoseconds.

A callback started for every turn pays that on every turn of a busy
loop. Started with an `every` above 1, it pays it only on the turns that
call it ([Every Nth turn](#every-nth-turn)).

## A raise in the callback

A raise does what it does in any callback: the loop stops, and `uv-run`
raises `&uv-callback-error` carrying what was raised
([callbacks.md](callbacks.md)). The handle stays started, so the callback
runs again on the next turn you run.

## Closing

- [`uv-close!`](reference.md#uv-close-procedure) stops the handle and
  closes it. The callback may close its own handle.
- A verb on a closing or closed handle raises `&uv-handle-closed`.
- [`uv-loop-teardown!`](reference.md#uv-loop-teardown-procedure) and
  [`call-with-uv-loop`](reference.md#call-with-uv-loop-procedure) close
  any prepare handle you left open ([loops.md](loops.md)).

## Mistakes the prepare verbs refuse

Each verb checks its arguments first, and raises `&uv-invalid-argument`
with a reason symbol:

| Reason                       | Cause                                          |
|:-----------------------------|:-----------------------------------------------|
| `on-prepare-not-a-procedure` | the callback is not a procedure                |
| `every-out-of-range`         | `every` is not an exact integer in 1 to 2^32 − 1 |
| `not-a-uv-prepare`           | a handle of another kind, such as a timer      |
| `not-a-uv-handle`            | not a handle at all                            |

A verb called from a thread that does not own the loop raises
`&uv-wrong-thread` ([threads.md](threads.md)).

## Read next

- [loops.md](loops.md): what a turn of the loop is, and tearing it down.
- [callbacks.md](callbacks.md): what a callback may do, and what happens
  when it raises.
- [timers.md](timers.md): a callback after a delay rather than on every
  turn.
