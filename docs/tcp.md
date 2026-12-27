# TCP and streams

A TCP handle is one end of a TCP connection, or a server that waits for
connections. The procedures that read, write and shut down are *stream*
procedures. They work the same way on a TCP handle and on a pipe (see
[Processes and pipes](processes.md)).

This example runs a server and a client on one loop. The client sends five
bytes and then signals that it has finished sending. The server prints the
bytes that arrived.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))

;; The server: accept one connection, print what arrives, close on EOF.
(define server (make-uv-tcp loop))
(uv-tcp-bind! server "127.0.0.1" 0)            ; port 0: the kernel picks one
(define port (uv-tcp-getsockname-port server))

(uv-listen! server 16
  (lambda (err)
    (unless err
      (let ((conn (uv-accept! server)))
        (uv-read-start! conn
          (lambda (bv start end)                    ; on-data
            (display (list 'got (utf8->string bv) start end)) (newline))
          (lambda ()                                ; on-eof
            (display "peer finished\n")
            (uv-close! conn)
            (uv-close! server))
          (lambda (err)                             ; on-error
            (uv-close! conn)))))))

;; The client: connect, write, then shut down the write side.
(define client (make-uv-tcp loop))
(uv-tcp-connect! client "127.0.0.1" port
  (lambda (err)
    (unless err
      (uv-write! client (string->utf8 "hello") (lambda (err) #f))
      (uv-shutdown! client (lambda (err) (uv-close! client))))))

(uv-run loop 'default)
(uv-loop-teardown! loop)
```

The program prints:

```
(got hello 0 5)
peer finished
```

The [Quickstart](quickstart.md) builds the same pieces into an echo
server.

## What to import

`(libuv)` exports everything. If you want to import less, `(libuv tcp)`
exports the TCP procedures. It also re-exports the six stream procedures
(`uv-write!`, `uv-write*!`, `uv-shutdown!`, `uv-read-start!`,
`uv-read-stop!` and `uv-stream-write-queue-size`), so a TCP program needs
only that one library. `(libuv stream)` exports only the stream
procedures.

## The two sides

A server:

1. **Makes a handle** with [`make-uv-tcp`](reference.md#make-uv-tcp-procedure).
2. **Binds the handle** to an address and port with
   [`uv-tcp-bind!`](reference.md#uv-tcp-bind-procedure).
3. **Listens** with [`uv-listen!`](reference.md#uv-listen-procedure).
4. **Accepts** each connection with
   [`uv-accept!`](reference.md#uv-accept-procedure), inside the listen
   callback. `uv-accept!` returns a new handle for the connection.
5. **Reads and writes** on the new handle, and closes it when done.

A client:

1. **Makes a handle** with `make-uv-tcp`.
2. **Connects** with
   [`uv-tcp-connect!`](reference.md#uv-tcp-connect-procedure).
3. **Reads and writes** after the connect callback reports success.

## Bind

```scheme
(uv-tcp-bind! tcp ip port)
(uv-tcp-bind! tcp ip port flags)
```

- `ip` is an IPv4 or IPv6 literal, such as `"127.0.0.1"` or `"::1"`. A
  host name is not an address: passing `"localhost"` raises
  `&uv-invalid-argument` with reason `bad-address`. [DNS](dns.md)
  describes how to turn a name into an address.
- `port` is 0 to 65535. Port 0 asks the kernel to choose a free port. Read
  the port that the kernel chose with
  [`uv-tcp-getsockname-port`](reference.md#uv-tcp-getsockname-port-procedure).
- `flags` is a list. The only flag is `reuseport`, which binds with
  `SO_REUSEPORT`. With this flag, several sockets share one port, and the
  kernel spreads connections across the sockets. The flag needs libuv 1.49
  or later. On an older libuv, the call raises `&uv-constant-unavailable`.
  On some platforms, such as macOS, libuv has no TCP reuseport. There,
  libuv returns an errno.

### Addresses are read once

`uv-tcp-bind!`, `uv-tcp-connect!` and
[`uv-getnameinfo!`](reference.md#uv-getnameinfo-procedure) copy the
address string at the start of the call, and pass only the copy to libuv.
Changing the string afterwards therefore has no effect.

Passing an address that contains a NUL character raises
`&uv-invalid-argument` with reason `address-contains-nul`. C reads a
string only up to its first NUL. Without this check,
`"127.0.0.1\x0;anything"` would silently mean `127.0.0.1`.

If another thread changes the string *while* the call is copying it, the
copy can contain some of the changes and not others. The copy that libuv
receives is still checked for a NUL. An engine's timer handler can also
change the string on the calling thread. The copy then contains either all
of that change or none of it.

## Listen and accept

```scheme
(uv-listen! server backlog on-connection)
```

- `backlog` is how many connections the kernel may queue before you
  accept them. The backlog is a C `int`, so passing 2^31 or more raises
  `&uv-invalid-argument` with reason `backlog-out-of-range`.
- `on-connection` is called with one argument. The argument is `#f` when a
  connection is waiting, or a condition when listening failed.

Inside `on-connection`, call `uv-accept!`. `uv-accept!` returns a new, open
TCP handle for that connection. The new handle belongs to you: read from
it, write to it, and close it when you are done.

## Connect

```scheme
(uv-tcp-connect! client ip port on-connect)
```

`on-connect` is called with `#f` when the connection is made, or with a
condition when the connection failed. `uv-tcp-connect!` itself returns the
request record, which you can ignore.

When nothing listens on the port, the connection fails in the callback,
not at the call:

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))

;; Find a port nobody listens on: bind, read the port, close.
(define probe (make-uv-tcp loop))
(uv-tcp-bind! probe "127.0.0.1" 0)
(define dead-port (uv-tcp-getsockname-port probe))
(uv-close! probe)
(uv-run loop 'default)

(define client (make-uv-tcp loop))
(uv-tcp-connect! client "127.0.0.1" dead-port
  (lambda (err)
    (display (if err (uv-errno-error-errno err) 'connected)) (newline)
    (uv-close! client)))
(uv-run loop 'default)
(uv-loop-teardown! loop)
```

The program prints:

```
ECONNREFUSED
```

The condition is an `&uv-errno-error`. Choose what to do from its errno,
which is a symbol such as `ECONNREFUSED` (see [Errors](errors.md)).

## Reading

```scheme
(uv-read-start! stream on-data on-eof on-error)
(uv-read-start! stream on-data on-eof on-error buffer-size)
```

All three callbacks are required. The loop calls one of them each time
something happens on the stream:

| Callback   | Arguments        | When                                         |
|:-----------|:-----------------|:---------------------------------------------|
| `on-data`  | `bv start end`   | bytes arrived                                |
| `on-eof`   | none             | the peer finished sending                    |
| `on-error` | `err`            | the read failed; `err` is a condition object |

**`on-data` receives a new bytevector every time.** The bytes are copied
out of the read buffer before your callback runs, so you can keep `bv` as
long as you like. The data is the span from `start` up to, but not
including, `end`, like every R6RS range.

**End of file is not an error.** End of file has its own callback, which
takes no arguments. End of file is never wrapped in a condition.

**A read error does not close the stream.** The error is passed to
`on-error` as a condition object. It is not raised. You decide what to do
next. Most programs close the stream.

**Nothing closes the stream for you.** Neither EOF nor an error closes the
stream. Call [`uv-close!`](reference.md#uv-close-procedure) when you are
done.

[`uv-read-stop!`](reference.md#uv-read-stop-procedure) stops reading. The
stream keeps its callbacks and its read buffer, so a later
`uv-read-start!` continues from the point where reading stopped. Stopping
a stream that is not reading does nothing. Stop and start reading to slow
down a peer that sends faster than you can process.
[Flow control](flow-control.md) describes how.

The optional `buffer-size` sets the size of the stream's read buffer, in
bytes. The default is 65536. The first start fixes the size.
[Flow control](flow-control.md) explains how to choose the size.

## Writing

```scheme
(uv-write! stream bv on-complete)
(uv-write! stream bv start end on-complete)
```

The first form writes the whole bytevector. The second form writes the
span from `start` up to, but not including, `end`.

`on-complete` is called once. Its argument is `#f` when the write
finished, or a condition when the write failed. `uv-write!` returns the
request record.

**`uv-write!` copies your bytes during the call.** After `uv-write!`
returns, you can change the bytevector, reuse it, or discard it.

```scheme
(let ((buf (string->utf8 "original")))
  (uv-write! client buf (lambda (err) #f))
  ;; uv-write! has already copied buf, so reusing it is safe.
  (bytevector-fill! buf (char->integer #\x)))
```

The server on the other end printed:

```
original
```

The copy runs at `memcpy` speed. This library runs only on a threaded
Chez. On a threaded Chez, the whole call delays the garbage collections of
other threads. The call includes the copy and libuv's own write. On an
idle socket, libuv's write passes to the kernel as many bytes as the
kernel accepts, and only then returns. The delay matters only for single
writes of a MiB or more. On macOS loopback the delay was 0.2 to 0.9 ms for
1 MiB, and 2.4 to 4.4 ms for 4 MiB.

A finished write means that the bytes reached your own socket. It does not
mean that the peer has read the bytes.

### Writing several pieces in one call

`uv-write*!` sends a list of *segments* as one write. Each segment is a
bytevector or a `(bv start end)` span.

```scheme
(let ((msg (string->utf8 "--hello--")))
  ;; a span: bytes 2 up to (not including) 7
  (uv-write! client msg 2 7 (lambda (err) #f))
  ;; three segments, one request, one completion
  (uv-write*! client
              (list (string->utf8 ", ")
                    (list msg 2 7)
                    (string->utf8 "!"))
              (lambda (err) (display (list 'write*-done err)) (newline))))
```

This fragment comes from [a complete program](#a-program-with-every-procedure).
In that program the fragment prints the first line below, and the server
receives the text in the second line:

```
(write*-done #f)
(received hello, hello!)
```

- All the segments are copied into one block during the call, and sent as
  one libuv write. You get **one** completion for the whole list.
- The list must not be empty: passing `'()` raises `&uv-invalid-argument`
  with reason `empty-segment-list`.
- The list is read once. Another thread or an engine's timer handler might
  change the list once during the call. The call then writes the list as
  it was before the change, or writes the list as it was after the change,
  or raises a condition.
- If the bytevector of a span became shorter before the copy, the call
  raises `&uv-invalid-argument` with reason `segment-span-out-of-range`.

> ⚠️ If a list changes **more than once** during the call, `uv-write*!` can
> write a mix of the list's versions. The peer then receives bytes that
> match no single version of your list. Do not change a segment list while
> another thread may be writing it.

## Shutdown

```scheme
(uv-shutdown! stream on-shutdown)
```

[`uv-shutdown!`](reference.md#uv-shutdown-procedure) closes the write side
of the stream. The peer sees EOF. Your read side stays open, so you can
still receive the peer's reply. `on-shutdown` receives `#f` or a
condition.

In the first example, the client shut down immediately after its write.
The server still received the bytes first, and then EOF.

Shutdown does not close the handle. Close the handle too, usually from
`on-shutdown`.

## Socket options

[`uv-tcp-nodelay!`](reference.md#uv-tcp-nodelay-procedure) turns
`TCP_NODELAY` on or off. The argument is a boolean, not a number, because
Scheme's `0` is true. Passing `1` or `0` raises `&uv-invalid-argument`
with reason `enable-not-a-boolean`.

```scheme
(uv-tcp-nodelay! client #t)
```

[`uv-tcp-keepalive!`](reference.md#uv-tcp-keepalive-procedure) turns
`SO_KEEPALIVE` on or off. To turn it on, you must pass the idle delay. The
delay is in whole seconds, above 0 and below 2^32.

```scheme
(uv-tcp-keepalive! client #t 60)   ; on, after 60 idle seconds
(uv-tcp-keepalive! client #f)      ; off
```

## Socket and peer addresses

Both of these procedures return two values: the address as a string (or
`#f`), and the port.

- [`uv-tcp-sockname-address`](reference.md#uv-tcp-sockname-address-procedure)
  returns the address of this end. A handle has this address as soon as it
  is bound, whether or not it is connected.
- [`uv-tcp-peer-address`](reference.md#uv-tcp-peer-address-procedure)
  returns the address of the other end. This procedure needs a connection.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define tcp (make-uv-tcp loop))

(define (errno-of thunk)
  (guard (e ((uv-errno-error? e) (uv-errno-error-errno e)))
    (thunk)
    'no-raise))

(display (errno-of (lambda () (uv-tcp-peer-address tcp)))) (newline)
(uv-tcp-bind! tcp "::1" 0)
(let-values (((host port) (uv-tcp-sockname-address tcp)))
  (display (list host (= port (uv-tcp-getsockname-port tcp)))) (newline))
(display (errno-of (lambda () (uv-tcp-peer-address tcp)))) (newline)
(uv-loop-teardown! loop)
```

The program prints:

```
EBADF
(::1 #t)
ENOTCONN
```

A handle that has no socket yet has no peer (`EBADF`). A bound handle that
has no connection has no peer either (`ENOTCONN`).

## The OS descriptor

[`uv-fileno`](reference.md#uv-fileno-procedure) returns the descriptor that
the operating system uses to identify a handle. On Unix the descriptor is a
file descriptor. On Windows it is the socket's `SOCKET` as an integer. Use
the descriptor in your own foreign call, to ask the kernel for something
that libuv has no procedure for, such as a socket option.

- A TCP handle has a descriptor once it is bound or connected. Before
  that, libuv has made no socket, and the call raises `&uv-errno-error`
  with errno `'EBADF`.
- For a handle that is closing or closed, the call raises
  `&uv-handle-closed`.
- `uv-fileno` accepts any handle. For a kind of handle that has no
  descriptor, such as a timer, the call raises `&uv-errno-error` with errno
  `'EINVAL`.

The descriptor still belongs to libuv. Read what you need from the
descriptor, and do nothing else with it:

- Do not close the descriptor. Closing the handle closes it.
- Do not keep the descriptor after the handle closes. The system gives the
  same number to the next file or socket that it opens.
- Do not read, write or accept on the descriptor yourself while libuv is
  watching it.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define server (make-uv-tcp loop))
(define timer (make-uv-timer loop))

(define (errno-of thunk)
  (guard (e ((uv-errno-error? e) (uv-errno-error-errno e)))
    (thunk)
    'no-raise))

(display (errno-of (lambda () (uv-fileno server)))) (newline)
(uv-tcp-bind! server "127.0.0.1" 0)
(uv-listen! server 16 (lambda (err) #f))
(let ((fd (uv-fileno server)))
  (display (and (integer? fd) (exact? fd) (>= fd 0))) (newline))
(display (errno-of (lambda () (uv-fileno timer)))) (newline)
(uv-close! server)
(display (guard (e ((uv-handle-closed? e) 'closed)) (uv-fileno server)))
(newline)
(uv-loop-teardown! loop)
```

The program prints:

```
EBADF
#t
EINVAL
closed
```

## Closing

[`uv-close!`](reference.md#uv-close-procedure) starts the close. The loop
finishes the close on its next run. Only then does the loop free the
handle's memory and its read buffer. Closing twice does nothing.

If a request is still pending when you close its stream, the request's
callback still runs. The argument of the callback depends on how far the
request had progressed:

- **A write that is still queued** has bytes that libuv has not yet passed
  to the kernel. This write completes with `ECANCELED`. A pending shutdown
  and a pending connect also complete with `ECANCELED`.
- **A small write that the kernel already took** completes with `#f`, even
  when you close before its callback ran. The kernel already had the
  write's bytes.

This program writes 16 MiB to a peer that never reads, and then closes:

```scheme
(display (list 'before (uv-stream-write-queue-size client))) (newline)
(uv-write! client (make-bytevector (* 16 1024 1024) 0)
           (lambda (err)
             (display (list 'write-finished (and err (uv-errno-error-errno err))))
             (newline)))
(display (list 'queued-after-write (positive? (uv-stream-write-queue-size client))))
(newline)

;; Close with the write still queued: its callback still runs, with an error.
(uv-close! client)
(uv-close! conn)
(uv-close! server)
(uv-run loop 'default)
```

The program prints:

```
(before 0)
(queued-after-write #t)
(write-finished ECANCELED)
```

> ⚠️ Closing a stream cancels the writes that are still queued on it. Each
> of these writes completes with `ECANCELED`, and the peer may never
> receive the bytes that had not left. To be sure that everything was sent,
> close only after the last write's `on-complete` has reported `#f`.

A stream or TCP procedure called on a closed stream raises
`&uv-handle-closed`. It never touches the freed memory.

## A program with every procedure

The `uv-write*!` fragment under [Writing](#writing) comes from this
program. The program also sets the socket options and shows the addresses
of both ends.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define server (make-uv-tcp loop))
(uv-tcp-bind! server "127.0.0.1" 0)
(define port (uv-tcp-getsockname-port server))
(define received '())

(uv-listen! server 16
  (lambda (err)
    (unless err
      (let ((conn (uv-accept! server)))
        (let-values (((host p) (uv-tcp-peer-address conn)))
          (display (list 'server-sees host)) (newline))
        (uv-read-start! conn
          (lambda (bv start end) (set! received (cons (utf8->string bv) received)))
          (lambda ()
            (display (list 'received (apply string-append (reverse received))))
            (newline)
            (uv-close! conn)
            (uv-close! server))
          (lambda (err) (uv-close! conn)))))))

(define client (make-uv-tcp loop))
(uv-tcp-connect! client "127.0.0.1" port
  (lambda (err)
    (unless err
      (uv-tcp-nodelay! client #t)
      (uv-tcp-keepalive! client #t 60)
      (let-values (((host p) (uv-tcp-sockname-address client)))
        (display (list 'client-is host (integer? p))) (newline))
      (let-values (((host p) (uv-tcp-peer-address client)))
        (display (list 'client-peer host (= p port))) (newline))
      (let ((msg (string->utf8 "--hello--")))
        ;; a span: bytes 2 up to (not including) 7
        (uv-write! client msg 2 7 (lambda (err) #f))
        ;; three segments, one request, one completion
        (uv-write*! client
                    (list (string->utf8 ", ")
                          (list msg 2 7)
                          (string->utf8 "!"))
                    (lambda (err) (display (list 'write*-done err)) (newline))))
      (uv-shutdown! client (lambda (err) (uv-close! client))))))

(uv-run loop 'default)
(uv-loop-teardown! loop)
```

The program prints:

```
(server-sees 127.0.0.1)
(client-is 127.0.0.1 #t)
(client-peer 127.0.0.1 #t)
(write*-done #f)
(received hello, hello!)
```

## Engines and stream procedures

You can skip this section unless you run code inside Chez engines. An
engine can pause a computation before it finishes, and resume it later or
never.

An engine can run out of fuel in the middle of a stream procedure. While
the engine is paused, your scheduler might close the stream, move the loop
to another thread, or drop the engine permanently. The stream procedures
are designed for these cases:

- Each procedure makes its checks, its allocation and its call into libuv
  in one step that an engine cannot split.
- A procedure that is resumed after its stream was closed raises
  `&uv-handle-closed`, and does not touch the stream.
- A procedure that is resumed after its loop moved to another thread raises
  `&uv-wrong-thread`.
- A procedure whose engine is never resumed leaves nothing behind. Either
  the procedure had not begun, or libuv holds its request. In the second
  case, the completion of the request frees the request.

These procedures make the same guarantees: `uv-tcp-connect!`,
`uv-tcp-bind!`, `uv-listen!`, the address queries, `uv-tcp-nodelay!`,
`uv-tcp-keepalive!`, the buffer-size procedures and `uv-fileno`.

`make-uv-tcp` and `uv-accept!` make the same guarantees when they are
resumed, but not when they are dropped. Each of them makes its handle in
one step. If an engine is dropped after that step, the handle exists and is
registered on the loop, but your program never receives it. You cannot
close a handle that you never received, so the handle stays open until the
loop's teardown closes it.

> ⚠️ An engine that is dropped inside `uv-accept!` after its step leaves
> an accepted connection that your program never sees. The connection stays
> open until the loop's teardown closes it.

> ⚠️ An engine that is dropped inside a callback leaves that callback in
> the same way as an escaping continuation, and has the same cost. The
> cost is stack space on its thread and a little heap memory, permanently.
> [Callbacks](callbacks.md) lists the numbers, and describes the rules for
> resuming engines safely.

> ⚠️ `uv-close!` does not check the thread. Do not move a loop to another
> thread while an engine is paused inside `uv-close!` on one of the loop's
> handles. When resumed, `uv-close!` would close the handle from a thread
> that does not own the loop.

## Mistakes that raise a condition

Each procedure checks its arguments before it does anything else. For a
bad argument, the procedure raises `&uv-invalid-argument` with a reason
symbol, and allocates nothing.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define tcp (make-uv-tcp loop))
(define timer (make-uv-timer loop))

(define (reason thunk)
  (guard (e ((uv-invalid-argument? e) (uv-invalid-argument-reason e)))
    (thunk)
    'no-raise))

(display (reason (lambda () (uv-tcp-bind! tcp "localhost" 0)))) (newline)
(display (reason (lambda () (uv-tcp-bind! tcp "127.0.0.1\x0;junk" 0)))) (newline)
(display (reason (lambda () (uv-tcp-bind! tcp "127.0.0.1" 70000)))) (newline)
(display (reason (lambda () (uv-tcp-nodelay! tcp 1)))) (newline)
(display (reason (lambda () (uv-tcp-keepalive! tcp #t)))) (newline)
(display (reason (lambda () (uv-write*! tcp '() (lambda (err) #f))))) (newline)
(display (reason (lambda () (uv-write! timer (make-bytevector 1) (lambda (err) #f))))) (newline)
(uv-loop-teardown! loop)
```

The program prints:

```
bad-address
address-contains-nul
port-out-of-range
enable-not-a-boolean
delay-required-when-enabling
empty-segment-list
not-a-uv-stream
```

You may also see these reasons:

- `span-out-of-range`: a `uv-write!` span goes past the end of the
  bytevector.
- `delay-out-of-range`: a keepalive delay is 0, or is 2^32 or above.
- `unknown-bind-flag`.
- `backlog-out-of-range`.
- `not-a-uv-tcp`: a TCP procedure was called with a pipe or another handle.

[Errors](errors.md) lists the condition types.

## Read next

- [Flow control](flow-control.md): buffers, the write queue, and pausing
  reads.
- [DNS](dns.md): turning a host name into an address to connect to.
- [Callbacks](callbacks.md): what your callbacks may do.
- [Threads](threads.md): which thread may call these procedures.
