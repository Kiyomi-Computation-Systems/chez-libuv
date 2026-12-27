# Signals

A signal handle watches for one signal sent to your process, such as
`SIGTERM` or `SIGHUP`, and calls your procedure when the signal arrives.
libuv catches the signal. Your procedure runs later, inside `uv-run`, on the
loop's thread, like any other callback.

To *send* a signal, use `uv-kill!` or `uv-process-kill!`
([processes](processes.md)).

## A first watcher

This program watches `SIGUSR1`, sends `SIGUSR1` to itself three times, and
closes the watcher after the third signal.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define watcher (make-uv-signal loop))
(define seen 0)

(uv-signal-start! watcher 'sigusr1
                  (lambda (sig)
                    (set! seen (+ seen 1))
                    (display (list 'got sig seen)) (newline)
                    (if (< seen 3)
                        (uv-kill! (uv-os-getpid) 'sigusr1)   ; once more
                        (uv-close! watcher))))

(uv-kill! (uv-os-getpid) 'sigusr1)
(uv-run loop 'default)
(uv-loop-teardown! loop)
```

The program prints:

```
(got sigusr1 1)
(got sigusr1 2)
(got sigusr1 3)
```

The first signal was sent before `uv-run` started. The signal waited, and was
delivered when the loop ran.

## The procedures

| Procedure | What it does |
|:--|:--|
| [`make-uv-signal`](reference.md#make-uv-signal-procedure) | `(make-uv-signal loop)`: a new watcher, not yet watching |
| [`uv-signal-start!`](reference.md#uv-signal-start-procedure) | `(uv-signal-start! watcher signal on-signal)`: call `on-signal` on every delivery |
| [`uv-signal-start-oneshot!`](reference.md#uv-signal-start-oneshot-procedure) | the same arguments: call it on the next delivery only, then stop |
| [`uv-signal-stop!`](reference.md#uv-signal-stop-procedure) | `(uv-signal-stop! watcher)`: stop watching |
| [`uv-signal?`](reference.md#uv-signal-predicate) | whether a value is a signal handle |

`on-signal` receives the signal as a symbol, such as `'sigusr1`.

You can watch `sigterm`, `sigint`, `sighup`, `sigquit`, `sigusr1`,
`sigusr2` and `sigcont`.

- `sigkill` and `sigstop` raise `&uv-invalid-argument`, reason
  `'signal-unwatchable`. The kernel does not let any process catch them.
- You can send `0`, but you cannot watch it. Watching `0` raises the same
  condition, reason `'signal-unknown`.
- Any other symbol also raises it, reason `'signal-unknown`.

## Stop is not close

A delivery does not close the handle, and `uv-signal-stop!` does not close it
either. A one-shot watcher that has fired is stopped, but still open. Close
every watcher with `uv-close!` when you have finished with it.

After you have called `uv-close!`, a signal that is still waiting to be
delivered is dropped. The binding never calls the handler of a closing
watcher.

## One shot

A one-shot watcher fires once and then stops itself. The first start
procedure that succeeds sets a watcher's mode **for its whole life**. After a
one-shot start, `uv-signal-start!` raises `&uv-invalid-argument`. After an
`uv-signal-start!`, `uv-signal-start-oneshot!` raises it. To change the mode,
close the watcher and make a new one.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define watcher (make-uv-signal loop))

(uv-signal-start-oneshot! watcher 'sigusr2
                          (lambda (sig) (display (list 'once sig)) (newline)))
(uv-kill! (uv-os-getpid) 'sigusr2)
(uv-run loop 'default)
(display (uv-handle-state watcher)) (newline)    ; delivered, not closed

(define (reason thunk)
  (guard (e ((uv-invalid-argument? e) (uv-invalid-argument-reason e)))
    (thunk)
    'accepted))

;; The first start fixed the mode.
(display (reason (lambda () (uv-signal-start! watcher 'sigusr2 (lambda (s) #f)))))
(newline)
(display (reason (lambda () (uv-signal-start-oneshot! watcher 'sigusr2 (lambda (s) #f)))))
(newline)
(uv-close! watcher)

;; Some signals cannot be watched.
(define other (make-uv-signal loop))
(display (reason (lambda () (uv-signal-start! other 'sigkill (lambda (s) #f)))))
(newline)
(display (reason (lambda () (uv-signal-start! other 0 (lambda (s) #f)))))
(newline)
(display (reason (lambda () (uv-signal-start! other 'sigwinch (lambda (s) #f)))))
(newline)
(uv-close! other)
(uv-loop-teardown! loop)
```

The program prints:

```
(once sigusr2)
open
signal-mode-fixed
accepted
signal-unwatchable
signal-unknown
signal-unknown
```

> ⚠️ Starting a one-shot watcher again from inside its own callback has no
> effect. libuv stops the watcher after the callback returns, and this cancels
> the new start. The watcher therefore does not catch the next signal. Start
> the watcher again later, from another callback or after `uv-run` returns, as
> the example above does.

## Graceful shutdown

The usual reason to watch a signal is to shut down cleanly. Watch `SIGTERM`
once. When `SIGTERM` arrives, stop accepting new work, let the current work
finish, and close your handles. A second `SIGTERM` then kills the process,
because the signal's handling returns to the system default after a one-shot
watcher fires.

```scheme
(import (rnrs) (libuv))

;; Graceful shutdown: the first SIGTERM stops the work and closes up.
(define loop (make-uv-loop))
(define work (make-uv-timer loop))
(define watcher (make-uv-signal loop))
(define ticks 0)

(uv-timer-start! work (lambda (t) (set! ticks (+ ticks 1))) 0 10)

(uv-signal-start-oneshot! watcher 'sigterm
  (lambda (sig)
    (display "draining\n")
    (uv-close! work)
    (uv-close! watcher)))

;; Stand-in for another process sending SIGTERM after a while.
(define sender (make-uv-timer loop))
(uv-timer-start! sender
                 (lambda (t)
                   (uv-close! t)
                   (uv-kill! (uv-os-getpid) 'sigterm))
                 50 0)

(uv-run loop 'default)
(uv-loop-teardown! loop)
(display (list 'worked (> ticks 0))) (newline)
```

The program prints:

```
draining
(worked #t)
```

In a server, the handler would close the listening socket and start a timer
that limits how long the current work may take to finish.

## What a handler may do

A handler is an ordinary callback. The handler does not run inside the
operating system's signal handler, so the usual limits of signal handlers do
not apply. A handler may do anything that any callback may do:

- call any procedure on its loop, as the first example does when it sends
  another signal;
- close handles, including its own watcher;
- stop the run with `uv-stop!`;
- raise a condition. The run stops, and `uv-run` raises the condition again,
  wrapped in `&uv-callback-error` ([errors](errors.md)).

The [callbacks](callbacks.md) page describes the rules that every callback
follows.

## SIGINT and Chez

> ⚠️ Watching `sigint` takes `SIGINT` away from Chez. While the watcher is
> started, Ctrl-C calls your handler, and Chez's own keyboard interrupt never
> fires. This also applies to handlers installed with Chez's
> `register-signal-handler`.

> ⚠️ When the watcher stops, or a one-shot watcher fires, `SIGINT` is **not**
> returned to Chez. The handling of `SIGINT` becomes the system default, so
> the next `SIGINT` ends the process. The same is true for every signal:
> stopping the last watcher of a signal leaves the system default.

This is libuv's behaviour, and the binding does not hide it. One program
watched `SIGINT`, stopped watching, and sent itself `SIGINT` again. The signal
killed the program, and its shell reported exit status 130.

## Threads

Make, start, stop and close a watcher on its loop's thread. From any other
thread, `make-uv-signal` and the start and stop procedures raise
`&uv-wrong-thread`. `uv-close!` does not check the thread, but you must still
call it on the loop's thread ([threads](threads.md)).

## Read next

- [Processes and pipes](processes.md): sending signals with `uv-kill!`.
- [Callbacks](callbacks.md): what any callback may do.
- [Errors](errors.md): the conditions that these procedures raise.
