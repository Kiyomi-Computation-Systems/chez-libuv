# Flow control

Flow control means limiting memory use when data arrives faster than you
can handle it, or when you write faster than the peer reads. chez-libuv
has no policy for flow control. It provides the procedures that control
the flow and the procedures that measure it. This page shows how to use
them.

The main control is on the read side: stop reading when you are busy, and
start again when you are ready. The kernel holds the data that arrives in
between, and the peer slows down.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define server (make-uv-tcp loop))
(uv-tcp-bind! server "127.0.0.1" 0)
(define port (uv-tcp-getsockname-port server))
(define received 0)
(define pauses 0)

(define (serve conn)
  (define resume (make-uv-timer loop))
  (define (on-data bv start end)
    (set! received (+ received (- end start)))
    ;; Pretend each delivery takes a while to process: stop reading,
    ;; and start again 5 ms later. The kernel holds what arrives meanwhile.
    (when (uv-handle-open? conn)
      (uv-read-stop! conn)
      (set! pauses (+ pauses 1))
      (uv-timer-start! resume
                       (lambda (t)
                         (when (uv-handle-open? conn)
                           (uv-read-start! conn on-data on-eof on-error)))
                       5 0)))
  (define (on-eof)
    (uv-close! resume) (uv-close! conn) (uv-close! server))
  (define (on-error err)
    (uv-close! resume) (uv-close! conn) (uv-close! server))
  (uv-read-start! conn on-data on-eof on-error 16384))

(uv-listen! server 16
  (lambda (err) (unless err (serve (uv-accept! server)))))

(define client (make-uv-tcp loop))
(uv-tcp-connect! client "127.0.0.1" port
  (lambda (err)
    (unless err
      (uv-write! client (make-bytevector (* 1024 1024) 1) (lambda (err) #f))
      (uv-shutdown! client (lambda (err) (uv-close! client))))))

(uv-run loop 'default)
(uv-loop-teardown! loop)
(display (list 'received received 'paused-at-least-64-times (>= pauses 64)))
(newline)
```

The program prints:

```
(received 1048576 paused-at-least-64-times #t)
```

All 1 MiB arrived, in pieces of at most 16 KiB, with a pause after each
piece.

## Three buffers with confusable names

Each connection has three buffers. The buffers are independent: setting
one does not change the others. In particular, setting the kernel's receive
buffer (`SO_RCVBUF`) does not resize chez-libuv's read buffer. Setting
chez-libuv's read buffer does not resize the kernel's receive buffer.

| Buffer                 | Set by                                 | Freed by                    | Typical size                              |
|:-----------------------|:---------------------------------------|:----------------------------|:------------------------------------------|
| chez-libuv read buffer | the first `uv-read-start!`, permanently | the stream's close         | 64 KiB by default                         |
| kernel send buffer     | `uv-send-buffer-size!`                 | the kernel, at socket close | tens of KB, tunable                       |
| kernel receive buffer  | `uv-recv-buffer-size!`                 | the kernel, at socket close | a ceiling, autotuned; see below           |

## The read buffer

Every stream that reads has one buffer that libuv reads into. Each
delivery is then copied out of the buffer into a new bytevector for your
`on-data`.

1. **The first `uv-read-start!` makes the buffer.** The optional fifth
   argument is the size in bytes. If you omit it, the size is 65536, which
   is the size that libuv itself suggests.
2. **The size is fixed after that.** A later `uv-read-start!` with a
   different size raises `&uv-invalid-argument` with reason
   `buffer-size-fixed`. A later `uv-read-start!` with the same size, or
   with no size, is always accepted. For this reason, calling
   `uv-read-stop!` and then `uv-read-start!` is cheap.
3. **The close frees the buffer.** Stopping does not free it, and EOF does
   not free it. Only the close does.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define server (make-uv-tcp loop))
(uv-tcp-bind! server "127.0.0.1" 0)
(define port (uv-tcp-getsockname-port server))
(define (ignore . args) #f)

(define (reason thunk)
  (guard (e ((uv-invalid-argument? e) (uv-invalid-argument-reason e)))
    (thunk)
    'accepted))

(uv-listen! server 16
  (lambda (err)
    (let ((conn (uv-accept! server)))
      ;; The first start fixes the buffer at 4096 bytes until close.
      (uv-read-start! conn ignore ignore ignore 4096)
      (uv-read-stop! conn)
      (uv-read-stop! conn)                      ; stopping twice is fine
      (display (reason (lambda () (uv-read-start! conn ignore ignore ignore)))) (newline)
      (uv-read-stop! conn)
      (display (reason (lambda () (uv-read-start! conn ignore ignore ignore 4096)))) (newline)
      (uv-read-stop! conn)
      (display (reason (lambda () (uv-read-start! conn ignore ignore ignore 65536)))) (newline)
      (uv-close! conn)
      (uv-close! server))))

(define client (make-uv-tcp loop))
(uv-tcp-connect! client "127.0.0.1" port (lambda (err) (uv-close! client)))
(uv-run loop 'default)
(uv-loop-teardown! loop)
```

The program prints:

```
accepted
accepted
buffer-size-fixed
```

> ⚠️ The read buffer is committed as soon as `uv-read-start!` runs, whether
> or not a byte ever arrives. The buffer stays until the stream closes. A
> stream that never closes keeps its buffer permanently.

### Choosing its size

The size is a trade-off, not a recommendation. These numbers were measured
on Debian bookworm (aarch64). The exact numbers belong to that machine, but
the pattern is the same on other machines.

**Memory grows linearly with the size.** Memory is the cost that clearly
differs:

| Buffer size | 200 connections | Extrapolated to 10,000 |
|------------:|----------------:|-----------------------:|
| 4096        | ~1.2 MiB        | ~40 MiB                |
| 16384       | ~3.1 MiB        | ~160 MiB               |
| 65536       | ~12.4 MiB       | ~625 MiB               |

**The costs of a small buffer are small.** These results are for moving
16 MiB through one socket:

- A 4 KiB buffer caused 16 times as many `on-data` calls as a 64 KiB
  buffer, as you would expect.
- Garbage collection stayed at two or three collections at every size. Each
  collection took less than a millisecond.
- The 16 MiB drained in a median of 13.6 ms at 4096, 10.0 ms at 16384 and
  8.6 ms at 65536. A 4 KiB buffer therefore took about 1.6 times as long as
  a 64 KiB buffer, which is about 1.3 µs per extra delivery.

The total number of bytes allocated does not change with the size, because
each delivery allocates exactly as many bytes as arrived. Only the number
of bytevectors changes.

**These numbers have two limits.**

- The measurement discarded every delivery. The cost of a copying
  collector depends on the data that *survives*. A program that **keeps**
  deliveries across reads was not measured. Any protocol reassembler that
  holds fragments is such a program. If the number of objects has a cost,
  that cost would first appear in such a program.
- The buffer sets the delivery size only for reads that fill the buffer.
  With small messages, the data that arrives sets the delivery size, and
  the buffer does not change the object count at all.

**In practice:**

- For many connections that carry small messages, a smaller buffer costs
  almost nothing, and the memory saving is linear. 4096 or 16384 are
  reasonable sizes there.
- For bulk transfer, keep 64 KiB. The memory is spread over far fewer
  connections, and the time per delivery is noticeable.
- If you keep deliveries across reads, these numbers do not tell you which
  size is best.

The default stays 65536 for all traffic. Choose a smaller size for each
stream, at its first `uv-read-start!`.

## Pausing reads

[`uv-read-stop!`](reference.md#uv-read-stop-procedure) is how you apply
backpressure. `uv-read-stop!` keeps the stream's callbacks and buffer, so
the next [`uv-read-start!`](reference.md#uv-read-start-procedure) can omit
the size. Stopping a stream that is already stopped does nothing.

There is one problem to avoid. A delivery that is already on its way can
still reach `on-data` after the stream began to close. `uv-read-stop!`,
like every stream procedure, raises a condition when the stream is not
open. A call to `uv-read-stop!` from that late `on-data` therefore raises.
Check the stream before the call:

```scheme
(when (uv-handle-open? stream)
  (uv-read-stop! stream))
```

The example at the top of the page does this. It also makes the same check
before it starts reading again.

> ⚠️ While you are not reading, the kernel continues to accept the peer's
> bytes into its receive buffer. When data was sent and never read, the
> kernel charged about 530 KiB per connection on the measured machine. In
> principle the charge has no limit. Pause reading temporarily, not
> permanently. If you will not read from a peer again, you should close the
> connection.

## Bounding write memory

Every `uv-write!` takes a block of foreign memory, which contains its
request and a copy of its payload. The block is held until the write
completes. Nothing limits how many writes you queue, so memory use grows
when the writer is fast and the peer is slow.

> ⚠️ Queued writes have no limit. If a program writes to a slow peer and
> does not count the writes in flight, its memory can grow without limit.

A limit on bytes alone does not work well, for two reasons:

- **A zero-length write still takes a full request block**, but adds no
  payload bytes.
- **A `uv-write*!` is one request**, with one completion. Its payload is
  the sum of its segments.

To limit write memory, count both of these:

1. **Payload bytes in flight**, and
2. **Writes in flight.**

Add to each count only **after** `uv-write!` returns. A write that fails at
the call raises a condition, gets no completion callback, and has queued
nothing. Subtract from both counts in the matching `on-complete`.

This writer never has more than 256 KiB or 8 writes in flight:

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define server (make-uv-tcp loop))
(uv-tcp-bind! server "127.0.0.1" 0)
(define port (uv-tcp-getsockname-port server))
(define received 0)

(uv-listen! server 16
  (lambda (err)
    (unless err
      (let ((conn (uv-accept! server)))
        (uv-read-start! conn
          (lambda (bv start end) (set! received (+ received (- end start))))
          (lambda () (uv-close! conn) (uv-close! server))
          (lambda (err) (uv-close! conn) (uv-close! server)))))))

;; A writer that never has more than 256 KiB or 8 writes in flight.
(define max-bytes (* 256 1024))
(define max-writes 8)
(define chunk (make-bytevector (* 64 1024) 7))
(define to-send 100)               ; chunks left to write
(define bytes-out 0)               ; payload bytes in flight
(define writes-out 0)              ; requests in flight
(define peak-bytes 0)

(define client (make-uv-tcp loop))

(define (pump!)
  (when (and (> to-send 0)
             (< writes-out max-writes)
             (<= (+ bytes-out (bytevector-length chunk)) max-bytes))
    (uv-write! client chunk on-written)
    ;; Count only after uv-write! returned: a write that raised queued nothing.
    (set! bytes-out (+ bytes-out (bytevector-length chunk)))
    (set! writes-out (+ writes-out 1))
    (set! peak-bytes (max peak-bytes bytes-out))
    (set! to-send (- to-send 1))
    (pump!))
  (when (and (= to-send 0) (= writes-out 0))
    (uv-shutdown! client (lambda (err) (uv-close! client)))))

(define (on-written err)
  (set! bytes-out (- bytes-out (bytevector-length chunk)))
  (set! writes-out (- writes-out 1))
  (if err
      (uv-close! client)
      (pump!)))

(uv-tcp-connect! client "127.0.0.1" port
  (lambda (err) (unless err (pump!))))

(uv-run loop 'default)
(uv-loop-teardown! loop)
(display (list 'received received 'peak-in-flight peak-bytes)) (newline)
```

The program prints:

```
(received 6553600 peak-in-flight 262144)
```

## The write queue gauge

[`uv-stream-write-queue-size`](reference.md#uv-stream-write-queue-size-procedure)
returns how many bytes of queued writes libuv is holding for a stream. The
procedure allocates nothing, so you can call it as often as you like.

The value is libuv's own counter, not a chez-libuv counter, and its meaning
depends on the platform. On Linux and macOS it counts the bytes that libuv
has not yet passed to the kernel. After a write *fails*, the counter
deliberately stays above 0. This tells you to stop writing, instead of
retrying without knowing about the failure.

This program writes 16 MiB to a peer that never reads:

```scheme
(display (list 'before (uv-stream-write-queue-size client))) (newline)
(uv-write! client (make-bytevector (* 16 1024 1024) 0)
           (lambda (err)
             (display (list 'write-finished (and err (uv-errno-error-errno err))))
             (newline)))
(display (list 'queued-after-write (positive? (uv-stream-write-queue-size client))))
(newline)
```

Before it closes the stream, the program prints:

```
(before 0)
(queued-after-write #t)
```

Treat the value as **a congestion signal**:

- The value does not measure memory. The two counts above are what limits
  memory.
- The value is not a portable measure of what the kernel holds. You need to
  tune any threshold for your platform and your traffic.
- The value is not a health check. To learn whether a stream is healthy,
  use the status that a write's `on-complete` receives.

## Kernel buffers

The kernel keeps its own send and receive buffers for each socket. Four
procedures read and set the sizes of these buffers, in bytes:

- [`uv-send-buffer-size`](reference.md#uv-send-buffer-size-procedure)
  and `uv-send-buffer-size!` for `SO_SNDBUF`
- [`uv-recv-buffer-size`](reference.md#uv-recv-buffer-size-procedure)
  and `uv-recv-buffer-size!` for `SO_RCVBUF`

These procedures take a TCP handle or a pipe. For any other handle they
raise `&uv-invalid-argument` with reason `not-a-socket-handle`. The handle
needs a socket, so bind or connect the handle first. On a new TCP handle
the procedures raise an `&uv-errno-error` whose errno is `EBADF`. A size
must be a positive exact integer below 2^31. For any other size, the call
raises `&uv-invalid-argument` with reason `buffer-size-out-of-range`.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define tcp (make-uv-tcp loop))
(uv-tcp-bind! tcp "127.0.0.1" 0)     ; the socket exists once it is bound

(display (list 'send (uv-send-buffer-size tcp) 'recv (uv-recv-buffer-size tcp)))
(newline)
(uv-send-buffer-size! tcp 262144)
(display (list 'asked 262144 'got (uv-send-buffer-size tcp)))
(newline)
(display
 (guard (e ((uv-invalid-argument? e) (uv-invalid-argument-reason e)))
   (uv-send-buffer-size! tcp 0)
   'no-raise))
(newline)
(display
 (guard (e ((uv-invalid-argument? e) (uv-invalid-argument-reason e)))
   (uv-send-buffer-size (make-uv-timer loop))
   'no-raise))
(newline)
(uv-loop-teardown! loop)
```

On one Linux machine the program printed:

```
(send 16384 recv 131072)
(asked 262144 got 524288)
buffer-size-out-of-range
not-a-socket-handle
```

### A setter only asks

The argument of a setter is a request, not an assignment. The kernel is
free to change the size. Linux first limits the size that you ask for to
the `net.core.wmem_max` or `net.core.rmem_max` sysctl. Linux then doubles
the size, and increases the result to a minimum if the result is too small.
The size that the getter returns can therefore be twice the sysctl limit.
The doubling is why the program above asked for 262144 and read back
524288.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define tcp (make-uv-tcp loop))
(uv-tcp-bind! tcp "127.0.0.1" 0)
(for-each (lambda (n)
            (uv-send-buffer-size! tcp n)
            (display (list 'asked n 'got (uv-send-buffer-size tcp)))
            (newline))
          '(1 262144 4194304 16777216))
(uv-loop-teardown! loop)
```

On one Linux machine, with `net.core.wmem_max` at 4194304, the program
printed:

```
(asked 1 got 4608)
(asked 262144 got 524288)
(asked 4194304 got 8388608)
(asked 16777216 got 8388608)
```

This is not a fault in the binding. The value that the getter returns is
the kernel's decision.

### The receive buffer is a ceiling

`SO_RCVBUF` is the most memory that the kernel will hold for a socket. It
is not memory that the kernel has already charged. The difference matters.
These values were measured on Debian bookworm (aarch64, libuv 1.52.1), per
connection:

| What                                            | Bytes          | Against a 64 KiB read buffer   |
|:------------------------------------------------|:---------------|:-------------------------------|
| `SO_RCVBUF` as reported                         | 131072         | 2×: the ceiling                |
| kernel memory charged, connection idle          | ~11–15 KiB     | ~0.2×: five times smaller      |
| kernel memory charged, data pushed, never read  | ~530 KiB       | ~8×, and unbounded in principle |

The receive buffer therefore costs almost nothing while the connection is
idle. It becomes the largest cost exactly when you stop reading. The way
you handle backpressure decides which case applies to you. The number of
connections does not decide it.

The chez-libuv read buffer behaves in the opposite way. On an idle
connection, the read buffer is the larger of the two, by about five times.
Its 65536 bytes are committed at the first `uv-read-start!` and kept until
close.

The kernel's default receive size (`tcp_rmem[1]`) was 131072 on the
measured machine. A commonly quoted value of 87 KB is an older default.
Both are sysctl settings, so measure on the kernel that you deploy to.

## Read next

- [TCP and streams](tcp.md): the stream procedures themselves.
- [Callbacks](callbacks.md): what happens when a callback raises.
- [Errors](errors.md): the conditions that these procedures raise.
