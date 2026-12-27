# Quickstart

On this page you build an echo server: a program that sends back every
byte it receives. You also build a client that talks to the server. The
server and the client are in one program, on one event loop.

The page has five small steps. After the steps, the page describes the
three rules that every program using this library depends on.

## Before you start

Build the native part once, from the repository's root.
[Installing](installing.md) describes the details.

```sh
make build
```

Then run each program on this page with `src` on Chez's library path:

```sh
CHEZSCHEMELIBDIRS=src chez --program echo.sps
```

The Chez command on your machine may be called `scheme` instead of `chez`.

## Make a loop

A loop waits for events, and calls your procedures when the events occur.
Everything that you do with this library starts with a loop.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(display (uv-run loop 'default))   ; nothing to do, so it returns at once
(newline)
(uv-loop-teardown! loop)
```

The program prints:

```
#f
```

1. [`make-uv-loop`](reference.md#make-uv-loop-procedure) makes the loop.
2. [`uv-run`](reference.md#uv-run-procedure) runs the loop until the loop
   has nothing left to do. `uv-run` returns `#f` when no work remains.
3. [`uv-loop-teardown!`](reference.md#uv-loop-teardown-procedure) frees the
   loop. Nothing frees a loop for you, so you always end with this call.

[The event loop](loops.md) describes loops in full.

## Listen for connections

A server is a TCP handle that is bound to an address and is listening.

```scheme
(define server (make-uv-tcp loop))
(uv-tcp-bind! server "127.0.0.1" 0)          ; port 0: let the kernel choose
(define port (uv-tcp-getsockname-port server))

(uv-listen! server 128
            (lambda (err)
              (display "a client connected\n")))
```

- Port 0 asks the kernel for any free port.
  `uv-tcp-getsockname-port` returns the port that the kernel chose.
- The procedure you pass to `uv-listen!` is a *callback*. The loop calls it
  each time a client connects. `err` is `#f`, or a condition that describes
  what went wrong.

No client has connected yet. No client can connect until the loop runs.

## Echo what arrives

Now pass `uv-listen!` a callback that does the work. When a client
connects, accept the connection and start reading. Write back every piece
of data that you read.

```scheme
(uv-listen! server 128
            (lambda (err)
              (unless err
                (let ((peer (uv-accept! server)))
                  (uv-read-start!
                   peer
                   (lambda (bv start end)              ; on-data
                     (uv-write! peer bv start end (lambda (err) #f)))
                   (lambda ()                          ; on-eof
                     (uv-shutdown! peer (lambda (err) (uv-close! peer))))
                   (lambda (err)                       ; on-error
                     (uv-close! peer)))))))
```

`uv-read-start!` takes three callbacks:

| Callback   | Called when        | What this one does                      |
|:-----------|:-------------------|:----------------------------------------|
| `on-data`  | bytes arrive       | writes the same bytes back              |
| `on-eof`   | the client is done | shuts down our side, then closes the peer |
| `on-error` | reading failed     | closes the peer                         |

`on-data` receives a bytevector and a span of it, from `start` up to (not
including) `end`. `uv-write!` sends that span. `uv-write!` copies the bytes
before it returns, so the bytevector remains yours.

[TCP and streams](tcp.md) describes reading and writing in full.

## Connect a client

The client is another TCP handle, on the same loop.

```scheme
(define client (make-uv-tcp loop))

(uv-tcp-connect!
 client "127.0.0.1" port
 (lambda (err)
   (unless err
     (uv-read-start!
      client
      (lambda (bv start end)
        (set! echoed (utf8->string (span->bytevector bv start end)))
        (uv-shutdown! client (lambda (err) (uv-close! client)))
        (uv-close! server))
      (lambda () #f)
      (lambda (err) (uv-close! client)))
     (uv-write! client (string->utf8 "hello, libuv\n") (lambda (err) #f)))))
```

When the client is connected, it starts reading and sends one line. When
the echo arrives, the client saves the text, then shuts down and closes
everything. (`span->bytevector` copies a span into a new bytevector. Its
definition is in the whole program below.)

It is important to close the server. A listening server never stops waiting
for clients, so the loop always has work while the server is open.

## Run the loop and clean up

```scheme
(uv-run loop 'default)      ; every callback above runs in here
(uv-loop-teardown! loop)

(display echoed)
```

Every callback runs inside `uv-run`, and nowhere else. `uv-run` returns
when nothing is left to do. In this program, that is when every handle has
closed.

## The whole program

```scheme
(import (rnrs) (libuv))

;; Copy the bytes from start up to end into a new bytevector.
(define (span->bytevector bv start end)
  (let ((out (make-bytevector (- end start))))
    (bytevector-copy! bv start out 0 (- end start))
    out))

(define loop (make-uv-loop))
(define echoed #f)

;; The server: send back whatever arrives, and close when the client is done.
(define server (make-uv-tcp loop))
(uv-tcp-bind! server "127.0.0.1" 0)
(define port (uv-tcp-getsockname-port server))

(uv-listen! server 128
            (lambda (err)
              (unless err
                (let ((peer (uv-accept! server)))
                  (uv-read-start!
                   peer
                   (lambda (bv start end)              ; on-data
                     (uv-write! peer bv start end (lambda (err) #f)))
                   (lambda ()                          ; on-eof
                     (uv-shutdown! peer (lambda (err) (uv-close! peer))))
                   (lambda (err)                       ; on-error
                     (uv-close! peer)))))))

;; The client, on the same loop.
(define client (make-uv-tcp loop))

(uv-tcp-connect!
 client "127.0.0.1" port
 (lambda (err)
   (unless err
     (uv-read-start!
      client
      (lambda (bv start end)
        (set! echoed (utf8->string (span->bytevector bv start end)))
        (uv-shutdown! client (lambda (err) (uv-close! client)))
        (uv-close! server))
      (lambda () #f)
      (lambda (err) (uv-close! client)))
     (uv-write! client (string->utf8 "hello, libuv\n") (lambda (err) #f)))))

(uv-run loop 'default)      ; every callback above runs in here
(uv-loop-teardown! loop)

(display echoed)
```

The program prints:

```
hello, libuv
```

## The three rules

The program above depends on three rules.

### A close is asynchronous

[`uv-close!`](reference.md#uv-close-procedure) only *starts* a close. The
handle stays `closing` until the loop runs again and finishes the close.
Only then is the handle's memory freed.

```scheme
(define timer (make-uv-timer loop))

(uv-close! timer)
(display (uv-handle-state timer)) (newline)   ; the close has only started
(uv-run loop 'default)
(display (uv-handle-state timer)) (newline)   ; the loop finished it
```

The program prints:

```
closing
closed
```

The garbage collector frees nothing here. A handle that you never close
stays allocated until its loop is torn down.

### EOF is not an error

The end of the stream has its own callback, `on-eof`, which takes no
arguments. The end of the stream is never wrapped in a condition.

A read *error* goes to `on-error`, as a condition object. The condition is
passed to your callback, not raised. A read error does not close the handle
either. You decide what to do about the error. The echo server closes the
peer.

### A callback that raises does not cross into C

libuv's C code calls your callbacks, and a Scheme raise must not pass
through C. For this reason the library catches the raise. The library
stores the first raise, stops the loop, and raises it again from `uv-run`.

What `uv-run` raises is your own condition, combined with
[`&uv-callback-error`](reference.md#uv-callback-error-condition-type). A
`guard` written for your own condition type still matches:

```scheme
(define timer (make-uv-timer loop))
(uv-timer-start! timer
                 (lambda (t) (assertion-violation 'on-timeout "bad state"))
                 0 0)

(guard (e ((assertion-violation? e)
           (display (list 'caught (condition-message e)
                          'callback-error? (uv-callback-error? e)))
           (newline)))
  (uv-run loop 'default))
```

The program prints:

```
(caught bad state callback-error? #t)
```

Later raises in the same run are kept for you to read
([Callbacks](callbacks.md#when-a-callback-raises)). A raise is one of the
two ways in which a callback can end a run early. The other way is
[`uv-stop!`](reference.md#uv-stop-procedure).

> ⚠️ **A callback ends only by returning.** Never leave a callback with a
> continuation, such as an escape from `call/cc`. If you do, the loop stays
> marked as running permanently. You can no longer run the loop, close it or
> tear it down, and its memory is never freed.
> [Callbacks](callbacks.md#escapes) explains the reason, and the one
> exception.

## Read next

- [The event loop](loops.md): running, stopping and tearing down a loop.
- [Callbacks](callbacks.md): what a callback may do, and what happens when
  it raises.
- [TCP and streams](tcp.md): servers, clients, reading and writing.
- [Threads](threads.md): loops and threads.
