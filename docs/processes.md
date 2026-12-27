# Processes and pipes

`uv-spawn!` starts another program as a child process and returns a process
handle for it. A pipe connects one of the child's standard streams to your
loop, so you can read what the child prints or write what the child reads.

This page assumes that you can already run a loop. If you cannot, start with
the [quickstart](quickstart.md) and [the event loop](loops.md).

## A first child

This program runs `echo`, reads what `echo` prints through a pipe, and
reports how `echo` exited.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define out (make-uv-pipe loop))
(define chunks '())

(define child
  (uv-spawn! loop "echo" '("echo" "hello from a child")
             (list (cons 'stdio (list 'ignore (list 'pipe out 'from-child))))
             (lambda (status signal)
               (display (list 'exit status signal))
               (newline)
               (uv-close! child))))

(uv-read-start! out
                (lambda (bv start end)                 ; on-data
                  (set! chunks (cons (utf8->string
                                      (let ((b (make-bytevector (- end start))))
                                        (bytevector-copy! bv start b 0 (- end start))
                                        b))
                                     chunks)))
                (lambda () (uv-close! out))            ; on-eof
                (lambda (err) (uv-close! out)))        ; on-error

(uv-run loop 'default)
(uv-loop-teardown! loop)
(display (apply string-append (reverse chunks)))
```

The program prints:

```
(exit 0 #f)
hello from a child
```

The steps are always the same:

1. **Make a pipe** with [`make-uv-pipe`](reference.md#make-uv-pipe-procedure)
   for each of the child's streams that you want to read or write.
2. **Spawn the child** with [`uv-spawn!`](reference.md#uv-spawn-procedure),
   and list each pipe in the `stdio` option. The child is running when
   `uv-spawn!` returns.
3. **Read or write the pipes** with the stream procedures, as you would read
   or write a TCP connection ([TCP and streams](tcp.md)).
4. **Close the process handle** when the exit callback runs, and close each
   pipe when you have finished with it.
5. **Run the loop.** The exit callback and the reads happen inside
   `uv-run`, and nowhere else.

## Spawning a child

```scheme
(uv-spawn! loop file args on-exit)
(uv-spawn! loop file args options on-exit)
```

- **`file`** is the program to run. libuv searches for the program in the
  same way as `execvp`. A name without a directory, such as `"echo"`, is
  searched for on `PATH`, and a path such as `"/bin/echo"` is used
  unchanged. The binding does not check that the program exists: a missing
  program is a failed spawn ([When a spawn fails](#when-a-spawn-fails)).
- **`args`** is the child's whole argument list, including `argv[0]`. The
  list must not be empty. By convention `argv[0]` is the program's name.
  That is why the example passes `"echo"` twice.
- **`options`** is an association list, described in the next section. If
  you want no options, omit the argument, or pass `#f` or `'()`.
- **`on-exit`** is called once, when the child exits. Pass `#f` if you do not
  need to know when the child exits.

No string may contain a NUL character, because C would end the string at that
character. `uv-spawn!` raises `&uv-invalid-argument` for a string that
contains one.

`uv-spawn!` reads `file`, `args` and `options` once, early in the call, and
uses only what it read. If an engine's timer handler changes these arguments
during the call, the child receives them as they were before the change or as
they were after it, never a mix. The same is true of a list that another
thread changes once.

> ⚠️ Do not let another thread keep changing a string or list that you passed
> while `uv-spawn!` runs. If a string or list changes several times during
> the read, the child can receive pieces of more than one version. The call
> can also raise `&uv-invalid-argument` for a malformed list, even if the
> list was well formed in every version. No lock in the binding can order
> that thread's writes against the read.

## The options

| Key | Value | Default |
|:--|:--|:--|
| `env` | a list of `"NAME=value"` strings | the parent's environment |
| `cwd` | the directory to start the child in | the parent's |
| `stdio` | one entry per file descriptor, starting at 0 | all three ignored |
| `detached` | `#t` or `#f` | `#f` |
| `uid` | the user id to run the child as | not changed |
| `gid` | the group id to run the child as | not changed |

`uv-spawn!` raises `&uv-invalid-argument` for an unknown key and for a key
that appears twice (reasons `'option-unknown` and `'option-duplicate`).

The `env` list is the child's **whole** environment. The list is not added
to your environment. An empty list gives the child an empty environment. This
program sets two variables and a working directory, and lets the child write
directly to the parent's standard output:

```scheme
(import (rnrs) (libuv))

;; env, cwd, and inheriting our own stdout.
(define loop (make-uv-loop))

(define child
  (uv-spawn! loop "sh" '("sh" "-c" "echo \"$GREETING from $(pwd)\"")
             (list (cons 'env '("GREETING=hello" "PATH=/bin:/usr/bin"))
                   (cons 'cwd "/tmp")
                   (cons 'stdio (list 'ignore '(inherit-fd . 1))))
             (lambda (status signal) (uv-close! child))))

(uv-run loop 'default)
(uv-loop-teardown! loop)
```

The program prints:

```
hello from /tmp
```

## Wiring stdio

The `stdio` list has one entry for each file descriptor in the child. The
first entry is the child's standard input (0), the second is its standard
output (1), and the third is its standard error (2). If the list has fewer
than three entries, the missing entries are `ignore`. Each entry is one of
these:

| Entry | The child's descriptor is |
|:--|:--|
| `ignore` | `/dev/null`, for 0, 1 and 2 |
| `(inherit-fd . n)` | a copy of the parent's descriptor `n` |
| `(inherit-stream . h)` | a copy of the descriptor of `h`, an open TCP or pipe handle |
| `(pipe p direction)` | one end of a new pipe; the other end goes into `p` |

For a `pipe` entry, `p` is a new handle from `make-uv-pipe`, and
`direction` states which way the bytes flow, **seen from the parent**:

| Direction | Bytes flow | Use it for |
|:--|:--|:--|
| `to-child` | from you to the child | its standard input |
| `from-child` | from the child to you | its standard output or error |
| `duplex` | both ways | a descriptor the child reads and writes |

These names deliberately describe the parent's side. libuv's own flags are
named from the child's side, and those names are easy to confuse.

## Talking to a child

This program writes a line to `cat` and reads the line back. `cat` learns
that its input has ended when you close your end of the input pipe, here with
`uv-shutdown!`. Then `cat` exits, and its output pipe reaches end of file.

```scheme
(import (rnrs) (libuv))

;; Talk to cat: write to its stdin, read its stdout.
(define loop (make-uv-loop))
(define to-cat (make-uv-pipe loop))
(define from-cat (make-uv-pipe loop))
(define got '())

(define cat
  (uv-spawn! loop "cat" '("cat")
             (list (cons 'stdio (list (list 'pipe to-cat 'to-child)
                                      (list 'pipe from-cat 'from-child))))
             (lambda (status signal) (uv-close! cat))))

(uv-read-start! from-cat
                (lambda (bv start end)
                  (let ((b (make-bytevector (- end start))))
                    (bytevector-copy! bv start b 0 (- end start))
                    (set! got (cons (utf8->string b) got))))
                (lambda () (uv-close! from-cat))
                (lambda (err) (uv-close! from-cat)))

(uv-write! to-cat (string->utf8 "round trip\n") (lambda (err) #f))
;; Shutting down our end is what tells cat its input is over.
(uv-shutdown! to-cat (lambda (err) (uv-close! to-cat)))

(uv-run loop 'default)
(uv-loop-teardown! loop)
(display (apply string-append (reverse got)))
```

The program prints:

```
round trip
```

## Pipes

A pipe in this library has one purpose: to be one of a child's stdio streams.
A pipe has no `bind`, `connect` or `listen`, and it never carries file
descriptors between processes.

- A new pipe is **open but not connected**. Start to read or write the pipe
  only after `uv-spawn!` has returned, because the spawn connects the pipe.
- A connected pipe is a stream. `uv-read-start!`, `uv-write!`,
  `uv-shutdown!` and the other stream procedures work on a pipe as they do on
  a TCP connection ([TCP and streams](tcp.md),
  [flow control](flow-control.md)).
- **A pipe is used once.** A spawn that reaches libuv uses up every pipe in
  its `stdio` list, whether the child starts or not. This is true for a
  `(pipe p direction)` entry and for an `(inherit-stream . p)` entry.
  `uv-spawn!` raises `&uv-invalid-argument`, reason `'pipe-already-used`, if
  a `(pipe p direction)` entry contains a used pipe. It raises the same
  condition, with the same reason, if two such entries of one spawn contain
  the same pipe.
- The pipe and the process must be on the same loop.
- [`uv-pipe?`](reference.md#uv-pipe-predicate) tells you whether a value is
  a pipe handle.

## The exit callback

`on-exit` receives two values, `status` and `signal`. `on-exit` never
receives a condition, because a child that failed is still a child that
exited.

| How the child ended | `status` | `signal` |
|:--|:--|:--|
| It exited normally | its exit code | `#f` |
| A signal killed it | `0` | the signal, such as `'sigterm` |

A killed child reports a status of `0`, not `-1`. Look at `signal` to
distinguish a killed child from a child that exited normally. A signal
outside the named set (listed below) arrives as its number, so no information
is lost.

```scheme
(import (rnrs) (libuv))

;; Exit status and a signal death.
(define loop (make-uv-loop))

(define a
  (uv-spawn! loop "sh" '("sh" "-c" "exit 3")
             (lambda (status signal)
               (display (list 'sh-exited status signal)) (newline)
               (uv-close! a))))

(define b
  (uv-spawn! loop "sleep" '("sleep" "30")
             (lambda (status signal)
               (display (list 'sleep-exited status signal)) (newline)
               (uv-close! b))))

(display (list 'pid-is-integer (integer? (uv-process-pid b)))) (newline)
(uv-process-kill! b 'sigterm)

(uv-run loop 'default)
(uv-loop-teardown! loop)
```

The program prints:

```
(pid-is-integer #t)
(sh-exited 3 #f)
(sleep-exited 0 sigterm)
```

`SIGALRM` has no name in this library. A child killed with `SIGALRM` reported
`(0 14)` on Linux. The platform defines that number.

### Exit is not close

When `on-exit` runs, the process handle is stopped but still open. You close
the handle yourself, usually from inside `on-exit`, as every example on this
page does. The same rule applies to a TCP connection: only closing a handle
releases its memory.

> ⚠️ A process handle that you never close keeps its memory until the loop is
> torn down. `on-exit` does not close the handle for you.

> ⚠️ Close each handle from one place. A second `uv-close!` on a handle that
> is already closing does nothing, and the `on-close` callback that you
> passed to the second call **never runs**. Only the callback of the first
> close is kept. This is true for every kind of handle.

## Signals and pids

| Procedure | What it does |
|:--|:--|
| [`uv-process-kill!`](reference.md#uv-process-kill-procedure) | `(uv-process-kill! process signal)`: signal a child by its handle |
| [`uv-kill!`](reference.md#uv-kill-procedure) | `(uv-kill! pid signal)`: signal any process by its pid |
| [`uv-process-pid`](reference.md#uv-process-pid-procedure) | the child's pid |
| [`uv-os-getpid`](reference.md#uv-os-getpid-procedure) | this process's own pid |

A signal is one of these symbols: `sigterm`, `sigkill`, `sigint`, `sighup`,
`sigquit`, `sigusr1`, `sigusr2`, `sigcont` and `sigstop`. The number `0`
sends no signal. It only checks that the process exists, and the call raises
a condition if the process does not exist. Any other value raises
`&uv-invalid-argument`, reason `'signal-unknown`. A failed send raises
`&uv-errno-error`, for example with `'ESRCH` for a process that no longer
exists.

The pid has the same meaning as in `kill(2)`:

- a positive pid is that one process;
- `0` is every process in your own process group;
- `-1` is every process that you are allowed to signal;
- any other negative pid, such as `-1234`, is every process in process
  group 1234.

> ⚠️ `-1` is not a process group. `(uv-kill! -1 'sigkill)` kills every
> process that you are allowed to signal. If you negate a group id of 1, the
> result is exactly `-1`. Check a pid that you computed before you send a
> signal to it.

A pid must fit in a C `int`, from -2147483648 to 2147483647. Any other pid
raises `&uv-invalid-argument`, reason `'pid-out-of-range`, before any signal
is sent.

```scheme
(import (rnrs) (libuv))

;; pid, uv-kill!, and the pid after close.
(define loop (make-uv-loop))
(define exited #f)

(define child
  (uv-spawn! loop "sleep" '("sleep" "30")
             (lambda (status signal)
               (set! exited (list status signal)))))

(define pid (uv-process-pid child))
(uv-kill! pid 0)                       ; signal 0: is it there? (raises if not)
(display "alive\n")
(uv-kill! pid 'sigkill)
(let wait () (unless exited (uv-run loop 'once) (wait)))
(display exited) (newline)
(display (= pid (uv-process-pid child))) (newline)  ; still readable after exit
(uv-close! child)
(display (guard (e ((uv-handle-closed? e) (uv-handle-closed-kind e)))
           (uv-process-pid child)))
(newline)
(display (integer? (uv-os-getpid))) (newline)
(uv-loop-teardown! loop)
```

The program prints:

```
alive
(0 sigkill)
#t
process
#t
```

`uv-process-pid` works from the spawn until you call `uv-close!`, even after
the child has exited. When the handle is closing, `uv-process-pid` raises
`&uv-handle-closed`.

> ⚠️ A pid stops belonging to your child when the child exits. Before
> `on-exit` runs, the system has already reaped the child and may give its
> pid to a new process. A signal sent after that, or a check with signal `0`,
> usually raises `'ESRCH`, but it can reach that unrelated process instead.
> Signal a child only before its exit callback has run.

## When a spawn fails

`uv-spawn!` raises a condition when it cannot start the child. There are four
kinds of failure:

- **`&uv-invalid-argument`** means that an argument was wrong: an empty
  `args`, an unknown option, a stdio entry with an unknown form, or a used
  pipe. The condition is raised before libuv runs, so nothing is made and the
  pipes stay unused. (One rare reason is an exception to this rule. See the
  last warning below.)
- **`&uv-handle-closed`** means that the loop, or a pipe or stream listed in
  `stdio`, is already closed or closing. The condition's `kind` identifies
  which one. This condition is also raised before libuv runs.
- **`&uv-wrong-thread`** means that you called `uv-spawn!` from a thread
  other than the loop's thread ([Threads](#threads)).
- **`&uv-errno-error`** means that libuv tried to start the child and failed.
  Examples are `'ENOENT` for a program that does not exist, and `'ENOMEM`
  when there was not enough memory. The binding cleans up the process handle
  for you.

All four conditions are `&uv-error`s, so `uv-error?` catches every one.
(`uv-error?` also catches a plain `&uv-error`. The binding raises a plain
`&uv-error` only if its own options block is wrong. That is a bug in the
binding, not in your call.)

```scheme
(import (chezscheme) (libuv))

;; Every kind of failure uv-spawn! raises.
(define loop (make-uv-loop))

(define (spawn-failure thunk)
  (guard (e ((uv-invalid-argument? e) (list 'invalid (uv-invalid-argument-reason e)))
            ((uv-handle-closed? e) (list 'closed (uv-handle-closed-kind e)))
            ((uv-wrong-thread? e) (list 'wrong-thread (uv-wrong-thread-who e)))
            ((uv-errno-error? e) (list 'errno (uv-errno-error-errno e))))
    (thunk)
    'spawned))

;; A closed pipe.
(define closed-pipe (make-uv-pipe loop))
(uv-close! closed-pipe)
(display (spawn-failure
          (lambda ()
            (uv-spawn! loop "true" '("true")
                       (list (cons 'stdio (list 'ignore (list 'pipe closed-pipe 'from-child))))
                       #f))))
(newline)

;; A closed loop.
(define closed-loop (make-uv-loop))
(uv-loop-close! closed-loop)
(display (spawn-failure (lambda () (uv-spawn! closed-loop "true" '("true") #f))))
(newline)

;; Another thread.
(define answer #f)
(define m (make-mutex))
(define c (make-condition))
(fork-thread
 (lambda ()
   (let ((r (spawn-failure (lambda () (uv-spawn! loop "true" '("true") #f)))))
     (with-mutex m (set! answer r) (condition-signal c)))))
(with-mutex m (let wait () (unless answer (condition-wait c m) (wait))))
(display answer) (newline)

;; A program that is not there.
(display (spawn-failure (lambda () (uv-spawn! loop "no-such-program" '("no-such-program") #f))))
(newline)

(uv-loop-teardown! loop)
```

The program prints:

```
(closed pipe)
(closed loop)
(wrong-thread uv-spawn!)
(errno ENOENT)
```

After a failed spawn that listed pipes, you must also handle the pipes:

```scheme
(import (rnrs) (libuv))

;; A spawn that fails, and the pipe it leaves behind.
(define loop (make-uv-loop))
(define out (make-uv-pipe loop))

(define (try-spawn)
  (guard (e ((uv-errno-error? e) (uv-errno-error-errno e))
            ((uv-invalid-argument? e) (uv-invalid-argument-reason e)))
    (uv-spawn! loop "no-such-program" '("no-such-program")
               (list (cons 'stdio (list 'ignore (list 'pipe out 'from-child))))
               #f)
    'spawned))

(display (try-spawn)) (newline)     ; the program is not there
(display (try-spawn)) (newline)     ; the pipe is used up
(display (uv-handle-state out)) (newline)
(uv-close! out)
(uv-loop-teardown! loop)
```

The program prints:

```
ENOENT
pipe-already-used
open
```

> ⚠️ A spawn that reached libuv uses up its pipes **even when it fails**.
> libuv opens the parent's end of each pipe before it can know whether the
> program will start. After such a failed spawn, each pipe that you listed is
> still open, cannot be used again, and needs its own `uv-close!`. A spawn
> that raises `&uv-invalid-argument` before it reaches libuv leaves its pipes
> unused.

> ⚠️ There is one failure that the binding cannot clean up. If `uv-spawn!`
> raises `&uv-invalid-argument` with the reason
> `'spawn-failure-state-unclassifiable`, libuv failed after the child had
> started. The binding does not touch that native handle, and no teardown
> closes the handle. Its memory is never reclaimed, and the child may still be
> running.

The [errors](errors.md) page describes errors in general.

## Detached children

With `(detached . #t)`, the child can continue to run after your process
ends. The usual pattern is to spawn the child and close its handle
immediately:

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define d (uv-spawn! loop "sleep" '("sleep" "1") '((detached . #t)) #f))
(uv-close! d)
(uv-run loop 'default)
(display (uv-handle-state d)) (newline)
(uv-loop-teardown! loop)
```

The program prints `closed`. The handle is closed, and the child continues to
run.

> ⚠️ After you close the handle of a detached child, this process never reaps
> that child. You get no exit callback and no exit status for the child.

## Running as another user

`uid` and `gid` set the user and the group that the child runs as. Your own
uid and gid need no privilege: a non-root process that passed its own uid
spawned its child normally. Any other id needs root. Without root, `uv-spawn!`
raises `&uv-errno-error`, and the errno depends on the system. For example,
in a rootless container, uid 0 failed with `'EINVAL`. Each id must be a whole
number from 0 to 4294967295. Any other value raises `&uv-invalid-argument`.

The test suite for `uid` and `gid` must run as root, so `make test` does not
include it. [Building and testing](building.md#running-as-root) describes how
to run that suite.

## Living alongside Chez's own processes

Chez has its own ways to run programs, such as `system` and
`open-process-ports`. You can use them in the same program as `uv-spawn!`.
This combination was measured on Linux. On Linux, if other code waits for
libuv's child and takes its exit status, an exit callback could be lost
without any message. In the measurement, every libuv exit callback arrived,
and every Chez call returned its own correct result.

```scheme
(import (chezscheme) (libuv))

;; libuv's spawn and Chez's own subprocess calls, side by side.
(define loop (make-uv-loop))
(define exits '())

(define child
  (uv-spawn! loop "sh" '("sh" "-c" "exit 7")
             (lambda (status signal)
               (set! exits (cons status exits))
               (uv-close! child))))

(display (list 'system (system "exit 5"))) (newline)

(let-values (((to-stdin from-stdout from-stderr pid)
              (open-process-ports "echo from chez" (buffer-mode block)
                                  (native-transcoder))))
  (display (list 'chez-read (get-line from-stdout))) (newline)
  (close-port to-stdin) (close-port from-stdout) (close-port from-stderr))

(uv-run loop 'default)
(display (list 'libuv-exit exits)) (newline)
(uv-loop-teardown! loop)
```

The program prints:

```
(system 5)
(chez-read from chez)
(libuv-exit (7))
```

## Threads

You must call `uv-spawn!` on the loop's own thread, like every procedure that
makes something on a loop. From any other thread, `uv-spawn!` raises
`&uv-wrong-thread` before it reads its arguments. The same rule applies to
`uv-process-kill!` and `uv-process-pid`. `uv-kill!` and `uv-os-getpid` take
no loop. See [threads](threads.md).

## Read next

- [Signals](signals.md): catching signals, instead of sending them.
- [TCP and streams](tcp.md): the stream procedures that work on a connected
  pipe.
- [Errors](errors.md): the conditions that `uv-spawn!` raises.
- [API reference](reference.md#uv-spawn-procedure): an exact description of
  every argument.
