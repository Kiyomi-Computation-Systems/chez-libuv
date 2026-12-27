# DNS

DNS turns a host name into addresses, and an address back into a name.
chez-libuv asks the machine's own resolver, without blocking the loop, and
passes the answer to your callback.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))

(uv-getaddrinfo! loop "localhost" "8080"
                 '((family . inet) (socktype . stream))
  (lambda (err results)
    (if err
        (begin (display (uv-errno-error-errno err)) (newline))
        (for-each
         (lambda (ai)
           (display (list (uv-addrinfo-family ai)
                          (uv-addrinfo-socktype ai)
                          (uv-addrinfo-protocol ai)
                          (uv-addrinfo-address ai)
                          (uv-addrinfo-port ai)
                          (uv-addrinfo-canonname ai)))
           (newline))
         results))))

(uv-run loop 'default)
(uv-loop-teardown! loop)
```

On a machine where `localhost` is `127.0.0.1`, the program prints:

```
(inet stream tcp 127.0.0.1 8080 #f)
```

chez-libuv does only this: it runs the machine's resolver asynchronously, and
the resolver decides the results. chez-libuv has no DNS client of its own, no
record types and no caching.

## Looking up a name

```scheme
(uv-getaddrinfo! loop node service on-complete)
(uv-getaddrinfo! loop node service hints on-complete)
```

| Argument      | What to pass                                                    |
|:--------------|:----------------------------------------------------------------|
| `loop`        | an open loop                                                    |
| `node`        | a host name or address string, or `#f`                          |
| `service`     | a port number or service name, as a string, or `#f`             |
| `hints`       | optional; an alist narrowing the answer ([Hints](#hints))       |
| `on-complete` | a procedure of two arguments, `err` and `results`               |

`node` and `service` cannot both be `#f`.

[`uv-getaddrinfo!`](reference.md#uv-getaddrinfo-procedure) returns a request
record immediately. Later, inside `uv-run`, `on-complete` is called:

- **On success**, `err` is `#f` and `results` is a new list of
  `uv-addrinfo` records, in the order in which the resolver returned them.
- **On failure**, `err` is a condition and `results` is `'()`.

`results` can also be `'()` on success. Only IPv4 and IPv6 entries become
records. Entries of any other family are skipped.

### Resolve then connect

`uv-tcp-connect!` takes an address, not a name. A client therefore resolves
the name first, and connects in the callback:

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))

;; Something to connect to.
(define server (make-uv-tcp loop))
(uv-tcp-bind! server "127.0.0.1" 0)
(uv-listen! server 16
  (lambda (err)
    (unless err
      (uv-close! (uv-accept! server))
      (uv-close! server))))
(define service (number->string (uv-tcp-getsockname-port server)))

;; Resolve "localhost", then connect to the first address it gave.
(uv-getaddrinfo! loop "localhost" service '((family . inet) (socktype . stream))
  (lambda (err results)
    (if (or err (null? results))
        (begin (display "lookup failed\n") (uv-close! server))
        (let ((ai (car results))
              (client (make-uv-tcp loop)))
          (uv-tcp-connect! client (uv-addrinfo-address ai) (uv-addrinfo-port ai)
            (lambda (err)
              (display (list 'connected-to (uv-addrinfo-address ai) (not err)))
              (newline)
              (uv-close! client)))))))

(uv-run loop 'default)
(uv-loop-teardown! loop)
```

The program prints:

```
(connected-to 127.0.0.1 #t)
```

The `(family . inet)` hint is important here. The server listens on IPv4
only, and on some machines the first result for `localhost` is `::1`.

## The addrinfo records

Each result is a `uv-addrinfo` record. The record is plain data, copied out
of the resolver's answer, so you can keep it as long as you like.

| Accessor                                                                    | Returns                                                         |
|:----------------------------------------------------------------------------|:----------------------------------------------------------------|
| [`uv-addrinfo-family`](reference.md#uv-addrinfo-family-accessor)            | `inet` or `inet6`                                               |
| [`uv-addrinfo-socktype`](reference.md#uv-addrinfo-socktype-accessor)        | `stream`, `dgram` or `raw`, or the raw integer for another type |
| [`uv-addrinfo-protocol`](reference.md#uv-addrinfo-protocol-accessor)        | `tcp` or `udp`, or the raw integer (0 means unspecified)        |
| [`uv-addrinfo-address`](reference.md#uv-addrinfo-address-accessor)          | the address as a string, such as `"127.0.0.1"`, or `#f`         |
| [`uv-addrinfo-port`](reference.md#uv-addrinfo-port-accessor)                | the port, an exact integer from 0 to 65535                      |
| [`uv-addrinfo-canonname`](reference.md#uv-addrinfo-canonname-accessor)      | `#f`, except on the first entry when you asked for `canonname`  |

`uv-addrinfo?` is the type predicate.

**IPv6 scope IDs are dropped.** The address of a link-local result is, for
example, `"fe80::1"`. The zone is missing, and nothing reports this, even when
the name you looked up included a zone. No procedure in this library can
recover the zone for you. If you need the zone, keep it from your own input.

The constructor,
[`make-uv-addrinfo`](reference.md#make-uv-addrinfo-record-constructor),
is public. Its arguments are the six fields in the order above. With this
constructor, a test can pass a result to your code without a real lookup:

```scheme
(define fake (make-uv-addrinfo 'inet 'stream 'tcp "10.0.0.1" 443 #f))
(display (list (uv-addrinfo? fake) (uv-addrinfo-address fake) (uv-addrinfo-port fake)))
(newline)
```

The program prints:

```
(#t 10.0.0.1 443)
```

## Hints

Hints narrow the answer. The hints are an alist, and every key and value
comes from a fixed set:

| Key        | Values                                                     |
|:-----------|:-----------------------------------------------------------|
| `family`   | `unspec`, `inet`, `inet6`                                  |
| `socktype` | `stream`, `dgram`                                          |
| `protocol` | `tcp`, `udp`                                               |
| `flags`    | a list of `passive`, `canonname`, `numeric-host`, `numeric-serv` |

For example, `'((family . inet6) (socktype . stream) (flags . (canonname)))`.

**Without hints, the answer has one entry per address and socket type.** If
you omit the hints, or pass `#f` or `'()`, the resolver receives no hints. The
resolver's default is typically one entry for each combination of address and
socket type. The socket types are `stream`, `dgram`, and on Linux also `raw`.
`'((socktype . stream))` is the short way to get one entry per address.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define (show label)
  (lambda (err results)
    (display label) (display ": ")
    (display (map (lambda (ai) (list (uv-addrinfo-address ai) (uv-addrinfo-socktype ai)))
                  results))
    (newline)))

;; No hints: one entry per address and socket type.
(uv-getaddrinfo! loop "127.0.0.1" #f (show "no hints"))
;; One socket type: one entry per address.
(uv-getaddrinfo! loop "127.0.0.1" #f '((socktype . stream)) (show "stream only"))
(uv-run loop 'default)
(uv-loop-teardown! loop)
```

On Linux the program printed:

```
stream only: ((127.0.0.1 stream))
no hints: ((127.0.0.1 stream) (127.0.0.1 dgram) (127.0.0.1 raw))
```

The two lookups run at the same time, so their answers can arrive in
either order. Other runs printed `no hints` first.

The `canonname` flag puts the host's canonical name on the first result:

```scheme
(uv-getaddrinfo! loop "localhost" "8080" '((socktype . stream) (flags . (canonname)))
  (lambda (err results)
    (display (map (lambda (ai) (list (uv-addrinfo-address ai)
                                     (uv-addrinfo-port ai)
                                     (uv-addrinfo-canonname ai)))
                  results))
    (newline)))
```

The program printed:

```
((127.0.0.1 8080 localhost))
```

## Errors

A failed lookup passes an ordinary `&uv-errno-error` to `on-complete`. The
errno of the condition is a resolver symbol such as `EAI_NONAME`, `EAI_AGAIN`
or `EAI_CANCELED`. There are no condition types that are specific to DNS.

If an argument is invalid from the start, the call itself raises
`&uv-invalid-argument` with a reason instead.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))

;; numeric-host forbids a name lookup, so a name is refused by the resolver.
(uv-getaddrinfo! loop "localhost" #f '((flags . (numeric-host)))
  (lambda (err results)
    (display (list (uv-errno-error? err) (uv-errno-error-errno err) results))
    (newline)))
(uv-run loop 'default)

(define (reason thunk)
  (guard (e ((uv-invalid-argument? e) (uv-invalid-argument-reason e)))
    (thunk)
    'no-raise))
(define (ignore . args) #f)
(display (reason (lambda () (uv-getaddrinfo! loop #f #f ignore)))) (newline)
(display (reason (lambda () (uv-getaddrinfo! loop "localhost" #f '((family . ipx)) ignore)))) (newline)
(display (reason (lambda () (uv-getaddrinfo! loop "localhost" #f '((colour . red)) ignore)))) (newline)
(display (reason (lambda () (uv-cancel! 'not-a-request)))) (newline)
(uv-loop-teardown! loop)
```

The program prints:

```
(#t EAI_NONAME ())
node-and-service-both-absent
unknown-hint-family
unknown-hint-key
not-a-cancellable-request
```

Other reasons that you may see are `duplicate-hint-key`,
`unknown-hint-socktype`, `unknown-hint-protocol`, `unknown-hint-flag`,
`hints-not-an-alist`, and `node-contains-nul` or `service-contains-nul` (C
would read a string only up to its first NUL). [Errors](errors.md) describes
the condition types.

## Reverse lookup

```scheme
(uv-getnameinfo! loop ip port on-complete)
(uv-getnameinfo! loop ip port flags on-complete)
```

[`uv-getnameinfo!`](reference.md#uv-getnameinfo-procedure) looks up the name
of an address and port. `on-complete` receives three arguments:
`err host service`. On success, both `host` and `service` are strings. On
failure, including a cancel, both are `#f`.

`flags` is a list of `numeric-host`, `numeric-serv`, `name-required` and
`dgram`.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))

(uv-getnameinfo! loop "127.0.0.1" 80 '(numeric-host numeric-serv)
  (lambda (err host service)
    (display (list err host service)) (newline)))

(uv-getnameinfo! loop "127.0.0.1" 22 '(numeric-serv)
  (lambda (err host service)
    (display (list err host service)) (newline)))

(uv-run loop 'default)
(uv-loop-teardown! loop)
```

On a machine where `127.0.0.1` is `localhost`, the program printed:

```
(#f 127.0.0.1 80)
(#f localhost 22)
```

`ip` is an address literal. `uv-getnameinfo!` reads `ip` once, at the start of
the call, exactly as `uv-tcp-bind!` reads its address
([TCP and streams](tcp.md#addresses-are-read-once)). The system resolver
decides the form of the `host` string that your callback receives. When the
`ip` that you pass contains a link-local zone, as in `"fe80::1%lo"`, macOS and
glibc keep that zone in the `host` string.

## Cancelling a lookup

```scheme
(uv-cancel! request)
```

[`uv-cancel!`](reference.md#uv-cancel-procedure) takes the request that
`uv-getaddrinfo!` or `uv-getnameinfo!` returned.
[`uv-dns-request?`](reference.md#uv-dns-request-predicate) tells you
whether a value is such a request.

A cancel is not guaranteed to succeed. `uv-cancel!` returns one of two values:

- **`#t`** means that the lookup was still waiting to start, and the cancel
  succeeded. The callback **still runs**, with errno `EAI_CANCELED` (and
  `'()` results, or `#f` host and service).
- **`#f`** means that the cancel was too late: the lookup was already running
  or finished. The real result is, or was, delivered as usual.

In both cases the callback runs at most once. There is one case in which the
callback does not run at all. If a condition is raised while a successful
answer is turned into records, the request is freed without calling your
callback. The loop then stores that condition and stops, as it does when a
callback raises a condition ([Callbacks](callbacks.md)).

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define (ignore err results) #f)

;; Queue more lookups than the thread pool has workers,
;; so the last one is likely still waiting its turn.
(let fill ((n 0))
  (when (< n 63)
    (uv-getaddrinfo! loop "localhost" #f ignore)
    (fill (+ n 1))))

(define last-one
  (uv-getaddrinfo! loop "localhost" #f
    (lambda (err results)
      (display (list 'callback (and err (uv-errno-error-errno err)) results))
      (newline))))

(display (list 'dns-request? (uv-dns-request? last-one))) (newline)
(display (list 'cancelled (uv-cancel! last-one))) (newline)
(uv-run loop 'default)
(display (list 'cancel-after-completion (uv-cancel! last-one))) (newline)
(uv-loop-teardown! loop)
```

The program printed:

```
(dns-request? #t)
(cancelled #t)
(callback EAI_CANCELED ())
(cancel-after-completion #f)
```

## Where the work runs

DNS is the only feature of this library that uses libuv's thread pool. The
resolver calls run on libuv's worker threads, in plain C. No Scheme code ever
runs on a thread other than the loop's thread. The answers return to the
loop's thread like every other callback.

- The `UV_THREADPOOL_SIZE` environment variable sets the size of the pool.
  libuv reads the variable once, the first time the pool is used.
- Call `uv-getaddrinfo!`, `uv-getnameinfo!` and `uv-cancel!` on the
  loop's own thread. From any other thread, these procedures raise
  `&uv-wrong-thread` ([Threads](threads.md)).

## Teardown cancels then waits

[`uv-loop-teardown!`](reference.md#uv-loop-teardown-procedure) tries to
cancel the loop's unfinished lookups, and then waits for the callback of every
one of them before it returns. Each callback receives `EAI_CANCELED` if the
cancel succeeded, or the real result if the lookup was already running.

```scheme
(import (rnrs) (libuv))

(define loop (make-uv-loop))
(define answer 'not-yet)

(uv-getaddrinfo! loop "localhost" #f
  (lambda (err results)
    (set! answer (if err (uv-errno-error-errno err) 'resolved))))

;; Tear down without ever running the loop.
(uv-loop-teardown! loop)
(display (list 'callback-ran (not (eq? answer 'not-yet)))) (newline)
```

The program prints:

```
(callback-ran #t)
```

> ⚠️ A lookup that is already running in a worker cannot be interrupted. The
> teardown waits until the lookup finishes. The wait lasts as long as the
> operating system's resolver takes, up to the resolver's own timeout. A slow
> or unreachable DNS server can delay your teardown for that long.

## Arguments are read once

`uv-getaddrinfo!` copies `node`, `service` and `hints` at the start of the
call. The procedure checks each argument as it copies it, and builds the
request from the copies. Nothing that you change afterwards reaches libuv.

However, the copies are not one snapshot. If an engine's timer handler, or
another thread, changes both `node` and `service` during the call, the request
can contain the change to one of them and not the change to the other. If
another thread is changing a string, the copy can even contain only part of
that change. If this matters to you, do not change the arguments while the
call runs.

`uv-getnameinfo!` reads its flag list once, as `uv-write*!` reads its
segment list ([TCP and streams](tcp.md#writing-several-pieces-in-one-call)). If
the list is changed once during the read, the call uses the list from before
the change or from after the change, or raises `&uv-invalid-argument`. If the
list is changed more than once, the call can read a mix of its versions.

## Engines

An engine can pause any of the four procedures before it finishes, as it can
pause a stream procedure
([TCP and streams](tcp.md#engines-and-stream-procedures)). A lookup that is resumed
after its loop was torn down raises `&uv-handle-closed`. A lookup that is
resumed after its loop moved to another thread raises `&uv-wrong-thread`. A
cancel that is resumed after its request completed returns `#f`. A lookup
whose engine is never resumed leaves nothing behind. Either the lookup had not
begun, or libuv holds its request. In the second case, the request completes
by the end of the loop's teardown.

## Read next

- [TCP and streams](tcp.md): connecting to the address you resolved.
- [The event loop](loops.md): running and tearing down the loop.
- [Errors](errors.md): `&uv-errno-error` and its errno symbols.
