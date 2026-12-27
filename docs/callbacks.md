# Callbacks

A callback is a procedure that you pass to the library, for the library to
call later: when a timer is due, when bytes arrive, or when a close
finishes. A callback runs inside `uv-run`, on the loop's thread, and nowhere
else.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define timer (make-uv-timer loop))
(uv-timer-start! timer
                 (lambda (t)
                   (display "2. the callback runs\n")
                   (uv-close! t))
                 0 0)                        ; due at once...
(display "1. the timer is started\n")        ; ...but nothing has run yet
(uv-run loop 'default)
(display "3. uv-run has returned\n")
(uv-loop-teardown! loop)
```

The program prints:

```
1. the timer is started
2. the callback runs
3. uv-run has returned
```

## When a callback runs

A callback runs only inside [`uv-run`](reference.md#uv-run-procedure), or
inside a teardown, which runs the loop to finish its closes. A callback never
runs in the middle of your own code. Even a timer with no delay waits for the
loop to run.

A callback can therefore rely on one fact: nothing else on its loop runs at
the same time. Callbacks on one loop run one after another, on one thread
([threads.md](threads.md)).

The arguments that a callback receives depend on what called it. These pages
describe them: [timers.md](timers.md), [prepare.md](prepare.md),
[tcp.md](tcp.md), [processes.md](processes.md), [signals.md](signals.md),
[dns.md](dns.md), and
[threads.md](threads.md#wake-a-loop-from-another-thread) for async
handles.

Inside a callback you may use the loop and its handles freely: you may start
and stop timers, write, and close handles. You may not run, close or tear
down the loop itself. The loop is already running, so each of those calls
raises a condition
([threads.md](threads.md#one-call-inside-a-loop-at-a-time)).

## A callback ends by returning

Let every callback return. To end the run early, do one of two things:

- **Call [`uv-stop!`](reference.md#uv-stop-procedure).** The run ends after
  the current iteration, and `uv-run` returns.
- **Raise.** The run ends, and `uv-run` raises
  ([below](#when-a-callback-raises)).

Do not leave a callback in any other way. A continuation that jumps out of a
callback leaves the loop broken ([below](#escapes)).

## When a callback raises

libuv's C code calls your callback. A Scheme raise must not unwind through C,
so the library catches every raise before it leaves the callback. Then:

1. The library stores the first raise of the run.
2. The library stops the loop. Other callbacks that are already due in this
   iteration still run.
3. `uv-run` ends by raising what the library stored.

`uv-run` raises your condition combined with
[`&uv-callback-error`](reference.md#uv-callback-error-condition-type). A
`guard` for your own condition type therefore matches it, and so does a
`guard` for `uv-callback-error?`.

If you raised something that is not a condition, `uv-run` raises a plain
`&uv-callback-error`. `uv-callback-error-cause` returns what you raised:

```scheme
(define loop (make-uv-loop))
(define timer (make-uv-timer loop))
(uv-timer-start! timer (lambda (t) (raise 'out-of-patience)) 0 10)

(guard (e ((uv-callback-error? e)
           (display (list 'cause (uv-callback-error-cause e)))
           (newline)))
  (uv-run loop 'default))

;; The run ended early. The repeating timer is still armed.
(display (list 'alive (uv-loop-alive? loop) 'timer (uv-handle-state timer)))
(newline)
(uv-loop-teardown! loop)
```

The program prints:

```
(cause out-of-patience)
(alive #t timer open)
```

A raise closes nothing. The timer is still open and still repeating. You
decide what to do: run the loop again, or tear it down.

**Raises after the first.** If more callbacks raise in the same run, `uv-run`
still raises the first one. The library keeps the others, and
[`uv-loop-deferred-errors`](reference.md#uv-loop-deferred-errors-procedure)
returns them, oldest first. Read them before you run or close the loop again
([loops.md](loops.md#deferred-errors) has an example).

**Raises during a teardown.** A teardown also runs callbacks: close
callbacks, and the last completions of requests. If one of them raises, the
teardown still finishes, and then raises the first such raise.

## Raises from the body of call-with-uv-loop

[`call-with-uv-loop`](reference.md#call-with-uv-loop-procedure) tears its
loop down when control leaves its body. A raise from the body passes through
unchanged, unless the teardown raises too
([below](#when-the-teardown-raises)). A guard outside receives your own
condition, not a wrapped condition:

```scheme
(define kept #f)

(guard (e ((error? e)
           (display (list 'caught (condition-message e)
                          'callback-error? (uv-callback-error? e)))
           (newline)))
  (call-with-uv-loop
   (lambda (loop)
     (set! kept loop)
     (make-uv-timer loop)
     (error 'body "the body gave up"))))

(display (list 'loop-open (uv-loop-open? kept)))
(newline)
```

The program prints:

```
(caught the body gave up callback-error? #f)
(loop-open #f)
```

The body runs once. That has a few effects that you may notice:

- A `guard` whose clauses do not match the body's condition tests its clauses
  twice. A handler between that guard and the body receives the condition
  twice.
- If a handler responds to the raise by re-entering the body, to retry it,
  the handler gets the same raise once more. After that, it gets
  [`&uv-handle-closed`](reference.md#uv-handle-closed-condition-type).
  To retry, call `call-with-uv-loop` again.
- A handler that returns from a `raise` (not `raise-continuable`) is
  called once more, with the `&non-continuable` condition that R6RS raises
  for such a return.

### When the teardown raises

The teardown at the end of `call-with-uv-loop` also runs callbacks: close
callbacks, and the last completions of requests. If one of them raises, the
teardown raises it, as `uv-loop-teardown!` does. `call-with-uv-loop` then
raises that raise. It replaces the body's return value, or the body's own
raise:

```scheme
(define (describe e)
  (if (uv-callback-error? e)
      (list 'callback-error (uv-callback-error-cause e))
      (list 'other e)))

;; The body returns a value, but a close callback raises in the teardown.
(display
 (guard (e (#t (list 'raised (describe e))))
   (call-with-uv-loop
    (lambda (loop)
      (let ((timer (make-uv-timer loop)))
        (uv-close! timer (lambda () (raise 'close-failed)))
        'body-value)))))
(newline)

;; The body raises, and so does a close callback in the teardown.
(display
 (guard (e (#t (list 'raised (describe e))))
   (call-with-uv-loop
    (lambda (loop)
      (let ((timer (make-uv-timer loop)))
        (uv-close! timer (lambda () (raise 'close-failed)))
        (raise 'body-failed))))))
(newline)
```

The program prints:

```
(raised (callback-error close-failed))
(raised (callback-error close-failed))
```

In both cases the body's result is lost: `'body-value` and `'body-failed`
never reach the guard. If you always need the body's result, make sure that
close callbacks do not raise.

One exit is different. An escape or an engine's suspension can leave the body
from inside one of the loop's callbacks. The teardown still runs in that
case, but if the teardown raises, `call-with-uv-loop` does not pass that
raise on.

## Escapes

An *escape* is a continuation that leaves a callback without returning
from it. An example is a call to a continuation that was captured outside the
callback.

libuv was in the middle of an iteration when it called your callback. libuv
can finish that iteration only when the callback returns. After an escape,
nothing can finish the iteration. The library therefore keeps the loop marked
as running, so that no call can run, close or tear down the loop.

```scheme
(define loop (make-uv-loop))
(define timer (make-uv-timer loop))
(define leave #f)
(uv-timer-start! timer (lambda (t) (leave 'escaped)) 0 0)

(display (call/cc (lambda (k) (set! leave k) (uv-run loop 'default))))
(newline)

(define (reason thunk)
  (guard (e ((uv-invalid-argument? e) (uv-invalid-argument-reason e)))
    (thunk)
    'no-refusal))
(display (list 'run (reason (lambda () (uv-run loop 'default)))
               'teardown (reason (lambda () (uv-loop-teardown! loop)))))
(newline)
```

The program prints:

```
escaped
(run loop-running teardown loop-running)
```

> ⚠️ **An escape from a callback breaks its loop permanently.** From then on,
> `uv-run`, `uv-loop-close!` and `uv-loop-teardown!` raise
> `&uv-invalid-argument` with reason `'loop-running` for that loop. The
> loop's handles are never closed, and the loop's memory is never freed.

**The exception is `call-with-uv-loop`.** `call-with-uv-loop` still tears its
own loop down when an escape leaves its body:

```scheme
(define kept #f)

(define result
  (call/cc
   (lambda (k)
     (call-with-uv-loop
      (lambda (loop)
        (set! kept loop)
        (let ((timer (make-uv-timer loop)))
          (uv-timer-start! timer (lambda (t) (k 'left-from-a-callback)) 0 0)
          (uv-run loop 'default)))))))

(display (list result 'loop-open (uv-loop-open? kept)))
(newline)
```

The program prints:

```
(left-from-a-callback loop-open #f)
```

> ⚠️ **Do not escape from a close callback**, even inside
> `call-with-uv-loop`. libuv closes handles in batches, and an escape
> from one close callback leaves the rest of its batch unfinished. The
> teardown cannot finish. The loop stays marked as running, and its memory
> is never freed.

## What an escape costs

Even when the loop is torn down, an escape costs its thread resources that
the thread does not get back.

**Stack.** The C frames of the run that you left stay on the thread's stack
for as long as the thread lives. The amount of stack depends on the kind of
callback that you left:

| Callback left                     | Stack left behind, per escape            |
|:----------------------------------|:-----------------------------------------|
| A timer                           | about 400 bytes (400 to 500 on arm64)    |
| One libuv calls while polling for I/O: a read, connect, accept, async wake, signal, child's exit, or a request's completion | 34,352 bytes on macOS arm64; 22,272 on Linux arm64 |

Polling callbacks cost more because libuv's poll keeps an array of events
in its frame, and that frame stays on the stack too. The completion callback
of a write is a polling callback when the poll finished the write.

These results were measured before the library checked how much stack was
left:

- On Linux, 16,000 to 24,000 timer escapes filled an 8 MB stack, and the
  process died with `SIGSEGV`. A thread made with `fork-thread` held
  16,000 timer escapes.
- On macOS arm64 the main thread held 20,000 timer escapes. A thread made
  with `fork-thread` gets only 512 KiB of stack, and its 1,430th timer escape
  crashed it.
- Far fewer escapes from polling callbacks fill a stack. An 8 MB stack held
  242 of them on macOS and 375 on Linux. A macOS `fork-thread` thread held
  14.

The library therefore checks the stack before each run. When the thread has
too little stack left, `uv-run` raises
[`&uv-stack-exhausted`](reference.md#uv-stack-exhausted-condition-type)
instead of crashing ([loops.md](loops.md#stack-headroom)). With that check, a
macOS `fork-thread` thread holds 12 escapes from polling callbacks, or 1,152
escapes from timers, before `uv-run` raises this condition.

**Heap.** Each call from C into Scheme gets a small block of memory, which
is freed when the call returns. After an escape the call never returns, so
its block stays allocated until the process exits. Each escape keeps 312
bytes on Linux arm64, and 200 bytes on x86-64. Ending the thread does not
free the block.

A raise has none of these costs. The library catches the raise inside the
callback, and the callback then returns.

> ⚠️ **The check covers only the runs that this library makes.** Other C
> frames use the same stack, and the check does not see them. Such frames
> come from C code that a callback calls directly, or from another library's
> callback that a continuation escapes. A thread that still runs out of stack
> gets a Scheme error, "invalid memory reference", while its stack is still
> full. Do not catch that error and continue. The handler can fault again, or
> can hang the whole process at the next garbage collection, with no message.
> This is Chez's behaviour, with or without libuv.

If your program regularly leaves callbacks by continuation, do it on a thread
that you can end. End that thread when it gets `&uv-stack-exhausted`.

## Engines inside callbacks

A Chez engine runs a computation for a slice of time, then suspends it.
If the slice ends while a callback is running, the callback is suspended
before it finishes. The libuv iteration that called the callback is also
unfinished.

That suspension is not an escape. The engine can be resumed, and then the
callback returns as usual. While the engine is suspended, the loop stays
marked as running, so nothing can run, close or free the loop during that
time.

```scheme
(import (chezscheme) (libuv))

(define loop (make-uv-loop))
(define timer (make-uv-timer loop))
(define (spin n) (if (> n 0) (spin (- n 1)) 'done))
(uv-timer-start! timer
                 (lambda (t)
                   (spin 1000000)               ; long enough to run out of fuel
                   (uv-close! t))
                 0 0)

(define refused-while-suspended #f)

(let resume ((engine (make-engine (lambda () (uv-run loop 'default)))))
  (engine 1000
          (lambda (fuel-left value)
            (display (list 'run-finished value
                           'refused-while-suspended refused-while-suspended))
            (newline))
          (lambda (next)
            ;; Suspended. Nothing else may run the loop meanwhile.
            (guard (e ((uv-invalid-argument? e)
                       (set! refused-while-suspended
                             (uv-invalid-argument-reason e))))
              (uv-run loop 'nowait))
            (resume next))))

(uv-loop-teardown! loop)
```

The program prints:

```
(run-finished #f refused-while-suspended loop-running)
```

### The safe resume order

Callbacks on one thread nest. C code enters each callback, and the callback
returns by jumping back to the C frame that entered it. That jump abandons
every callback that was entered after it on the same thread and has not
returned yet. An abandoned callback can never return.

You may therefore resume an engine that is suspended inside a callback only
when all of these statements are true:

1. You resume the engine on the same thread that it ran on.
2. Every callback entered on that thread since the engine was suspended
   has returned.
3. No callback that was already running when you started the engine has
   returned yet.

The example above is safe: the engine was started outside any callback,
and resumed outside any callback. It is also safe to start and resume an
engine within one call of the same callback.

Three cases break the order:

- **Two engines suspended inside callbacks.** Resume the engine that was
  suspended later first. If you resume the earlier engine first, the earlier
  engine finishes its run, but the later engine's callback is abandoned.
  Resuming the later engine then raises the error below.
- **An engine started inside a callback that has since returned.** For
  example, a scheduler starts an engine from its own timer callback, and that
  callback returns while the engine is suspended. Resuming the engine raises
  the error, wherever you resume it.
- **An engine resumed from inside a callback entered after the engine was
  suspended.** The engine finishes its run, but the callback that you resumed
  it from is abandoned. The `uv-run` that called that callback raises the
  error.

If you resume an engine on another thread, the engine runs the rest of its
callback on that thread. The callback's return then raises the same error. If
the callback calls a thread-checked procedure there, that procedure raises
[`&uv-wrong-thread`](reference.md#uv-wrong-thread-condition-type). An
unchecked procedure, such as `uv-close!`, runs on the wrong thread
([threads.md](threads.md#the-wrong-thread)).

> ⚠️ **Resuming in the wrong order breaks a loop permanently.** The run
> raises Chez's "attempt to return to stale foreign context". The run's loop
> stays marked as running, as it does after an escape. Each abandoned
> callback also keeps its heap block until the process exits.

### What engines cost

- Resuming an engine while its callback still nests costs nothing.
- An engine that is dropped while it is suspended inside a callback, and
  never resumed, costs the same as an escape: stack and heap
  ([above](#what-an-escape-costs)). Its loop stays marked as running.
- An abandoned callback costs its heap block, whether its engine is
  resumed or not.

> ⚠️ **An engine dropped inside a run leaves its loop claimed permanently.**
> The run can be a `uv-run`, or a run that a teardown makes to drain the
> loop. From then on, calls that run, close or tear down the loop raise
> `&uv-invalid-argument` with reason `'loop-running`, and the loop's memory
> is never freed. An engine dropped inside `uv-loop-close!` never leaves the
> loop claimed. An engine dropped anywhere else in a teardown leaves the
> teardown unfinished. Call `uv-loop-teardown!` again to finish it.

### Engines inside call-with-uv-loop

Inside `call-with-uv-loop`, the suspension of an engine leaves the body, as
any other exit does. The loop is torn down when the engine is suspended.
Resuming the engine then raises
[`&uv-handle-closed`](reference.md#uv-handle-closed-condition-type).

> ⚠️ **Do not drop an engine that is suspended inside the teardown of
> `call-with-uv-loop`,** which runs when control leaves its body. Nothing
> else can tear that loop down, so the loop's memory is never freed.

## Read next

- [loops.md](loops.md): running, stopping and tearing down a loop.
- [threads.md](threads.md): which thread owns a loop, and waking a loop from
  another thread.
- [errors.md](errors.md): every condition type.
