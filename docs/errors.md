# Errors

Every failure that chez-libuv reports is an R6RS condition of type
`&uv-error`. A failure reaches you in one of two ways: a call **raises** the
condition, or a callback **receives** the condition as an ordinary value.

## A first catch

Catch a condition with R6RS `guard` and the predicate for the condition's
type. Each type has accessors for the values that it carries.

```scheme
(import (rnrs) (libuv))

;; Failures raised by a call.
(define loop (make-uv-loop))
(define timer (make-uv-timer loop))

;; libuv said no: an &uv-errno-error.
(guard (e ((uv-errno-error? e)
           (display (list (uv-errno-error-errno e) (condition-who e)))
           (newline)))
  (uv-loop-close! loop))

;; You passed something wrong: an &uv-invalid-argument.
(guard (e ((uv-invalid-argument? e)
           (display (list (uv-invalid-argument-who e)
                          (uv-invalid-argument-reason e)))
           (newline)))
  (uv-timer-start! timer 'not-a-procedure 10 0))

;; The handle is closed: an &uv-handle-closed.
(uv-close! timer)
(guard (e ((uv-handle-closed? e)
           (display (list 'closed (uv-handle-closed-kind e)))
           (newline)))
  (uv-timer-start! timer (lambda (t) #f) 10 0))

;; All of them are &uv-error, and &error too.
(guard (e ((uv-error? e) (display (list 'uv-error (error? e))) (newline)))
  (uv-timer-again! timer))

(uv-loop-teardown! loop)
```

The program prints:

```
(EBUSY uv-loop-close!)
(uv-timer-start! on-timeout-not-a-procedure)
(closed timer)
(uv-error #t)
```

The loop could not close because the timer was still open, so libuv
returned `EBUSY`.

## Raised or handed to you

**A call raises a condition.** When a procedure such as `uv-spawn!` or
`uv-loop-close!` cannot do what you asked, it raises a condition. You catch
the condition with `guard`.

**A callback receives a condition.** Some work that you start finishes
later, such as a connect, a write or a read. The callback for that work
receives the outcome as an argument: `#f` for success, or a condition for a
failure. That condition is **not raised**. It is a plain value, and you test
it with the same predicates.

```scheme
(import (rnrs) (libuv))

;; A failure delivered to a callback: a condition value, not a raise.
(define loop (make-uv-loop))

;; Find a port nobody listens on: bind one, note it, close it.
(define probe (make-uv-tcp loop))
(uv-tcp-bind! probe "127.0.0.1" 0)
(define port (uv-tcp-getsockname-port probe))
(uv-close! probe)
(uv-run loop 'default)

(define client (make-uv-tcp loop))
(uv-tcp-connect! client "127.0.0.1" port
                 (lambda (err)
                   (when (uv-errno-error? err)
                     (display (uv-errno-error-errno err)) (newline)
                     (display (condition-who err)) (newline)
                     (display (uv-errno-error-message err)) (newline))
                   (uv-close! client)))
(uv-run loop 'default)
(uv-loop-teardown! loop)
```

The program prints:

```
ECONNREFUSED
uv-tcp-connect!
connection refused
```

Two outcomes are not failures, and never arrive as conditions:

- **End of file** has its own callback, `on-eof`, which takes no arguments
  ([TCP and streams](tcp.md)).
- **A child's exit** goes to `on-exit` as a status and a signal, even when
  the child failed ([Processes and pipes](processes.md)).

## The tree

```
&error                         (R6RS)
└── &uv-error
    ├── &uv-errno-error         errno, code, message
    ├── &uv-handle-closed       kind
    ├── &uv-invalid-argument    who, reason
    ├── &uv-callback-error      cause
    ├── &uv-wrong-thread        who, expected, actual
    ├── &uv-stack-exhausted     who, headroom, floor
    ├── &uv-shim-unavailable    path
    │   └── &uv-libuv-unavailable   (path, inherited)
    ├── &uv-version-incompatible    compiled, runtime
    └── &uv-constant-unavailable    name
```

Catch a narrow type with its own predicate, such as `uv-handle-closed?`.
Catch the whole family with [`uv-error?`](reference.md#uv-error-predicate).
Every one of these conditions is also an R6RS `&error`, so `error?` matches
it too.

In everyday use you meet four of these types. When a process, pipe, stream,
signal, handle or async procedure fails, it raises an `&uv-errno-error`, an
`&uv-handle-closed` or an `&uv-invalid-argument`. If you call the procedure
on a thread other than its loop's thread, it raises `&uv-wrong-thread`. The
other types come from running a loop, from callbacks, and from loading and
checking the library.

## What each one means

### libuv said no

[`&uv-errno-error`](reference.md#uv-errno-error-condition-type): libuv
returned an error code. The condition carries three fields:

| Accessor | Returns |
|:--|:--|
| [`uv-errno-error-errno`](reference.md#uv-errno-error-errno-accessor) | the error's name as a symbol, such as `'ECONNRESET`. **Branch on this.** |
| [`uv-errno-error-code`](reference.md#uv-errno-error-code-accessor) | the raw number. It differs between platforms, so log it, don't match it. |
| [`uv-errno-error-message`](reference.md#uv-errno-error-message-accessor) | libuv's text, such as `"connection refused"`. Log it. |

The condition also carries R6RS `&who` and `&message`, so `condition-who`
returns the name of the procedure that failed.

### The handle is closed

[`&uv-handle-closed`](reference.md#uv-handle-closed-condition-type): you
used a handle or a loop that is already closed, or closing. The accessor
[`uv-handle-closed-kind`](reference.md#uv-handle-closed-kind-accessor)
returns the condition's `kind`, which names what you used: `'timer`,
`'process`, `'loop` and so on. The binding checks before it touches native
memory, so the result is a condition, not a crash.

### A wrong argument

[`&uv-invalid-argument`](reference.md#uv-invalid-argument-condition-type):
you passed something that the procedure cannot take. The call that raises
this condition leaves nothing allocated, except in one rare case in
`uv-spawn!` ([Processes and pipes](processes.md)).

| Accessor | Returns |
|:--|:--|
| [`uv-invalid-argument-who`](reference.md#uv-invalid-argument-who-accessor) | the procedure, such as `'uv-spawn!` |
| [`uv-invalid-argument-reason`](reference.md#uv-invalid-argument-reason-accessor) | why, as a symbol, such as `'pipe-already-used` |

The reasons are a fixed set of symbols. These are a few that you may meet:
`'stdio-spec-unknown`, `'pipe-already-used`, `'signal-unknown`,
`'signal-unwatchable`, `'signal-mode-fixed`, `'buffer-size-fixed`,
`'buffer-size-out-of-range`, `'not-a-socket-handle` and
`'sockaddr-too-small-for-a-port`. The page for each procedure lists the
reasons that the procedure raises.

### A callback raised

[`&uv-callback-error`](reference.md#uv-callback-error-condition-type): a
callback raised while the loop ran. A raise never crosses into C. The
binding stores the first raise and stops the loop. `uv-run` then raises it
again, wrapped in `&uv-callback-error`.

The wrapper is **combined** with the original condition, so a `guard`
written for the original condition still matches. In this program the
callback raises a plain R6RS error, and both predicates are true for the
caught condition:

```scheme
(import (rnrs) (libuv))

;; A callback that raises: uv-run raises it again, wrapped.
(define loop (make-uv-loop))
(define timer (make-uv-timer loop))
(uv-timer-start! timer
                 (lambda (t) (error 'my-callback "the sky fell"))
                 0 0)

(guard (e ((uv-callback-error? e)
           (display (list (uv-callback-error? e)
                          (error? e)
                          (condition-who e)
                          (condition-message e)))
           (newline)))
  (uv-run loop 'default))

(uv-loop-teardown! loop)
```

The program prints:

```
(#t #t my-callback the sky fell)
```

[`uv-callback-error-cause`](reference.md#uv-callback-error-cause-accessor)
returns what the callback raised. Use this accessor when the callback raised
something that is not a condition. For example, a callback that raised the
symbol `'handler-failed` was caught as an `&uv-callback-error` whose cause
was `handler-failed`.

`uv-run` raises only the first raise of a run. Later raises in the same run
are kept in
[`uv-loop-deferred-errors`](reference.md#uv-loop-deferred-errors-procedure).
`uv-loop-teardown!` can raise an `&uv-callback-error` too, for a callback
that raised while the teardown drained the loop. `uv-loop-close!` raises an
`&uv-callback-error` that is still waiting to be delivered.
[Callbacks](callbacks.md) describes all of this in full.

### The wrong thread

[`&uv-wrong-thread`](reference.md#uv-wrong-thread-condition-type): a
procedure ran on a thread that does not own the procedure's loop. A loop
belongs to one thread at a time ([Threads](threads.md)).

| Accessor | Returns |
|:--|:--|
| [`uv-wrong-thread-who`](reference.md#uv-wrong-thread-who-accessor) | the procedure |
| [`uv-wrong-thread-expected`](reference.md#uv-wrong-thread-expected-accessor) | the id of the thread that owned the loop when the procedure checked |
| [`uv-wrong-thread-actual`](reference.md#uv-wrong-thread-actual-accessor) | the id of the calling thread |

The two ids always differ.

```scheme
(import (chezscheme) (libuv))

;; A loop belongs to the thread that made it.
(define loop (make-uv-loop))
(define answer #f)
(define m (make-mutex))
(define c (make-condition))

(fork-thread
 (lambda ()
   (let ((r (guard (e ((uv-wrong-thread? e)
                       (list (uv-wrong-thread-who e)
                             (not (= (uv-wrong-thread-expected e)
                                     (uv-wrong-thread-actual e))))))
              (make-uv-timer loop)
              'made)))
     (with-mutex m (set! answer r) (condition-signal c)))))

(with-mutex m (let wait () (unless answer (condition-wait c m) (wait))))
(display answer) (newline)
(uv-loop-teardown! loop)
```

The program prints:

```
(make-uv-timer #t)
```

### Out of stack

[`&uv-stack-exhausted`](reference.md#uv-stack-exhausted-condition-type): a
run did not start because its thread had too little C stack left. Only a run
raises this condition. `uv-run` needs 131,072 bytes (128 KiB), and the drain
inside a teardown needs 65,536. `headroom` is the number of bytes that the
thread had, and `floor` is the number of bytes that the run needed.

The stack is used up when callbacks are left without returning. This happens
when a continuation escapes a callback, or when an engine is dropped inside
a callback. The thread gets that stack back in only two ways: when the
thread ends, or when an engine that was resumed inside a callback returns
from that callback.

> ⚠️ Retrying does not help. Unless one of those two things happens, a
> thread that gets `&uv-stack-exhausted` will continue to get it. End the
> thread, and do the work on a new thread. [Callbacks](callbacks.md)
> explains what escapes cost.

### Loading and versions

The binding raises these conditions when the library loads, or at the first
call that needs libuv. That call checks the versions, the constants and the
shim's buffer layout.
[Installing](installing.md#when-the-import-fails) describes what to do about
each condition.

| Condition | Raised when |
|:--|:--|
| [`&uv-shim-unavailable`](reference.md#uv-shim-unavailable-condition-type) | the C shim could not be found or loaded, lacks an entry that the binding needs, or has a buffer layout that does not match. `path` says where it looked. |
| [`&uv-libuv-unavailable`](reference.md#uv-libuv-unavailable-condition-type) | libuv's own shared library could not be found or loaded. It is a kind of `&uv-shim-unavailable`, so a `guard` for that catches it too. |
| [`&uv-version-incompatible`](reference.md#uv-version-incompatible-condition-type) | the libuv the shim was compiled against, or the one running, is outside the supported range. `compiled` and `runtime` are the two versions as packed numbers, such as `#x013401` for 1.52.1. |
| [`&uv-constant-unavailable`](reference.md#uv-constant-unavailable-condition-type) | the shim has no constant under a name the binding asked for. `name` says which. |

## Error symbols

Symbols name failures in two places. Neither kind of symbol is raised
alone:

- **Error names**, such as `'EBUSY`, `'ECONNREFUSED` or `'ECANCELED`, are
  the `errno` field of an `&uv-errno-error`. They are libuv's names, and
  they are the same on every platform. A DNS failure uses libuv's `EAI_`
  names, such as `'EAI_NONAME` or `'EAI_CANCELED` ([DNS](dns.md)).
- **Reasons**, such as `'pipe-already-used`, are the `reason` field of an
  `&uv-invalid-argument`.

To react to one error, catch the condition and compare its symbol with
`eq?`. Match the symbol, not the message. The message is text for people.

`'ECANCELED` is useful to know. It does not mean that something went wrong.
It reports the end of work that you abandoned. For example, a write can
still be queued when its stream is closed. That write calls its callback
with an `&uv-errno-error` whose errno is `'ECANCELED`.

## Catching them

Use plain R6RS `guard`, with one clause for each type that you handle:

```scheme
(guard (e ((uv-errno-error? e)
           (display (list (uv-errno-error-errno e) (condition-who e)))
           (newline)))
  (uv-loop-close! loop))
```

These habits help:

1. **Put narrow types before wide types.** `guard` tries its clauses in
   order, and `uv-error?` matches every condition on this page.
2. **Leave out what you cannot handle.** A `guard` with no matching clause
   raises the condition again, so the condition reaches code that can handle
   it.
3. **In a callback, test the argument.** The argument is `#f` or a
   condition, and is never raised for you.

> ⚠️ Do not put a run inside a `guard` that catches everything, such as
> `(guard (e (#t ...)) ...)`, and then continue in a loop. A thread can still
> run out of C stack. Chez then reports an "invalid memory reference" error,
> on a stack that is still full. A handler that catches this error can fault
> again, or can hang the process permanently, with no message, at the next
> garbage collection. Catch the conditions that you expect by their
> predicates, and let the "invalid memory reference" error end the program.

## Making your own

Every condition type exports its constructor, such as
[`make-uv-errno-error`](reference.md#make-uv-errno-error-record-constructor).
The constructors are public so that your own code, such as an `on-error`
callback, can make a condition or raise a condition again.

## Read next

- [Callbacks](callbacks.md): raises from callbacks, and escapes.
- [Threads](threads.md): which thread owns a loop.
- [Installing](installing.md): what the loading conditions mean for your
  setup.
- [API reference](reference.md): every accessor and predicate.
