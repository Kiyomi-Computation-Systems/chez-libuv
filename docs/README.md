# chez-libuv

R6RS bindings to [libuv](https://libuv.org) for Chez Scheme: an event loop,
timers, TCP, DNS, child processes, pipes, signals, and wakeups from other
threads.

libuv is the C library that Node.js is built on. libuv waits for many things
at the same time, such as sockets, timers, child processes and signals, and
calls you back when one of them is ready. chez-libuv lets a Scheme program do
the same. The names follow libuv's own names (`accept`, `read-start`,
`write`, `timer`, `spawn`, `close`), so you will recognise them if you know
libuv.

⚠️ **This is not a web server.** You can use this library to *build* a
server, or any program that needs asynchronous I/O through libuv.
[chez-http-server](https://github.com/Kiyomi-Computation-Systems/chez-http-server)
is built on this library.

chez-libuv moves bytes and does nothing more. It parses no protocol. It has
no policy for connections or for backpressure. Those policies belong to the
code that you build on chez-libuv.

💡 These pages are Markdown in the repository's [docs](../docs) directory,
rendered by [chez-cmark-gfm](https://github.com/Kiyomi-Computation-Systems/chez-cmark-gfm).

## A short example

This timer fires three times, 100 ms apart, and then closes itself:

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define timer (make-uv-timer loop))
(define fires 0)

(uv-timer-start! timer
                 (lambda (t)                 ; called with the timer
                   (set! fires (+ fires 1))
                   (display "tick ") (display fires) (newline)
                   (when (= fires 3)
                     (uv-close! t)))
                 0 100)                      ; first fire now, then every 100 ms

(uv-run loop 'default)                       ; callbacks run here, and only here
(display "the loop has nothing left to do\n")
(uv-loop-teardown! loop)
```

The program prints:

```text
tick 1
tick 2
tick 3
the loop has nothing left to do
```

`uv-run` returns when nothing is left to wait for. The timer was the last
thing to wait for, so the run ends when the timer closes.

## Four ideas to keep in mind

- **Callbacks run only inside `uv-run`.** No callback runs on another thread
  or at an unexpected moment.
- **You close what you open.** A handle stays open until you close it. No
  finalizer closes or frees anything for you, so your code shows the whole lifetime of
  each handle.
- **Bytes are copied at the boundary.** A read delivers a new bytevector, and
  a write copies your bytes before libuv receives them. C never keeps a
  Scheme object.
- **Errors have names.** A libuv error arrives as a symbol such as
  `'ECONNREFUSED`, inside an R6RS condition you can catch.

## Read next

- [Installing](installing.md): what you need, building the native shim, and
  importing `(libuv)` from your own project.
- [Quickstart](quickstart.md): a complete echo server, and the three rules
  that every program follows.
- [The event loop](loops.md): making, running, stopping and tearing down a
  loop.
- [Callbacks](callbacks.md): what a callback may do, what a raise does, and
  what it costs to leave a callback early.
- [Threads](threads.md): one thread per loop, moving a loop to another
  thread, and waking a loop from another thread.
- [Timers](timers.md): one-shot and repeating timers.
- [Prepare handles](prepare.md): a callback on every iteration of the loop.
- [TCP and streams](tcp.md): listening, connecting, reading and writing.
- [Flow control](flow-control.md): buffers, the write queue, and pausing
  reads.
- [Processes and pipes](processes.md): running a child and talking to it.
- [Signals](signals.md): catching signals on the loop.
- [DNS](dns.md): turning names into addresses, and addresses into names.
- [Errors](errors.md): every condition that the library raises, and how to
  catch each one.
- [API reference](reference.md): every exported binding, one entry each.
- [Building and testing](building.md): working on the library itself.
