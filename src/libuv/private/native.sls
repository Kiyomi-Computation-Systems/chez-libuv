#!r6rs
;;; Sole FFI layer. Shared objects must load before any foreign-procedure form
;;; is evaluated because Chez resolves symbols at definition time. Load libuv
;;; before the shim so uv_* symbols are globally available on Linux.
;;;
;;; tests/test-source-rules.sps holds the foreign calls below to its rules 3
;;; to 5. A string crosses as its C string's bytes (u8*), never as a string
;;; argument. No __collect_safe call takes an argument in Scheme memory, such
;;; as a u8*. And every call is a foreign-procedure or shim-procedure form,
;;; with its types spelt out where the rules can read them.
(library (libuv private native)
  (export ;; loading and the init gate
          ensure-native-loaded! native-init-count native-initialized? init-mutex
          resolve-shim-path load-shim shim-file
          version-supported? version-compatible? check-version-compatible!

          ;; version
          shim-compiled-version uv-version uv-version-string

          ;; errors
          errno->symbol errno->message uv-check uv-errno-condition

          ;; foreign memory and copying
          c-string->string
          alloc-zeroed zero-out! free! copy-in! try-copy-in! copy-out
          alloc-block free-block! copy-in-unchecked!
          c-int-size c-int-ref c-int-set! try-c-int-set! c-uptr-ref read-net-u16
          c-descriptor-ref
          c-uptr-size c-uptr-set! c-u32-set! try-c-u32-set!

          ;; uv_buf_t
          uv-buf-set! uv-buf-base uv-buf-len uv-buf-ftype-layout

          ;; runtime sizes and loop entry points
          uv-loop-size uv-handle-size uv-req-size
          stack-headroom

          uv-loop-init uv-loop-run uv-loop-stop
          uv-loop-alive uv-loop-now uv-loop-update-time uv-loop-close

          ;; timers and close
          uv-timer-init uv-timer-start-native uv-timer-stop uv-timer-again
          uv-timer-set-repeat uv-timer-get-repeat
          uv-close-native uv-is-closing
          uv-send-buffer-size-native uv-recv-buffer-size-native uv-fileno-native

          ;; TCP and streams
          uv-tcp-init uv-tcp-bind uv-tcp-getsockname uv-tcp-getpeername-native
          uv-tcp-nodelay uv-tcp-keepalive
          uv-listen-native uv-accept uv-tcp-connect-native
          uv-write-native uv-shutdown-native
          uv-read-start-native uv-read-stop uv-handle-set-data alloc-cb-entry
          uv-stream-get-write-queue-size-native

          ;; DNS
          uv-getaddrinfo-native uv-getnameinfo-native
          uv-cancel uv-freeaddrinfo
          sockaddr->address-string

          ;; shared validators and boundary helpers
          fill-sockaddr! try-fill-sockaddr! align-16
          validate-address require-port
          require-callback
          signal-symbol->int term-signal->value

          ;; thread identity (per-loop affinity)
          current-thread-id

          ;; callback dispatch
          dispatcher-names dispatcher-ref dispatchers-installed?
          install-callback-dispatchers!

          ;; processes and pipes
          uv-spawn-native
          uv-process-kill uv-kill uv-process-get-pid uv-pipe-init
          uv-walk-native

          ;; signals
          uv-signal-init uv-signal-start-native
          uv-signal-start-oneshot-native uv-signal-stop
          uv-os-getpid-native

          ;; async
          uv-async-init-native uv-async-send

          ;; prepare
          uv-prepare-init uv-prepare-start-native uv-prepare-stop
          uv-is-active-native

          ;; debug counters
          live-counts
          count-loop-new!        count-loop-free!
          count-tcp-new!         count-tcp-free!
          count-timer-new!       count-timer-free!
          count-write-req-new!   count-write-req-free!
          count-connect-req-new! count-connect-req-free!
          count-getaddrinfo-req-new! count-getaddrinfo-req-free!
          count-getnameinfo-req-new! count-getnameinfo-req-free!
          count-read-buffer-new! count-read-buffer-free!
          count-pipe-new!         count-pipe-free!
          count-process-new!      count-process-free!
          count-spawn-options-new! count-spawn-options-free!
          count-signal-new!      count-signal-free!
          count-async-new!       count-async-free!
          count-prepare-new!     count-prepare-free!)
  (import (rnrs)
          ;; Ahead of (chezscheme): make-mutex and with-mutex exist only in a
          ;; threaded Chez (tests/test-require-threaded.sps).
          (libuv private require-threaded)
          (only (chezscheme)
                load-shared-object foreign-procedure foreign-entry? foreign-entry
                foreign-ref foreign-set!
                foreign-alloc foreign-free foreign-sizeof
                with-interrupts-disabled
                foreign-callable foreign-callable-entry-point lock-object
                define-ftype ftype-sizeof ftype-set! ftype-ref ftype-&ref
                make-ftype-pointer ftype-pointer-address
                file-regular? make-mutex with-mutex getenv make-thread-parameter
                get-thread-id)
          (libuv private config)
          (libuv private conditions)
          (libuv private constants)
          (libuv private c-types)
          (only (libuv private c-string) c-string-bytes c-string?))

  (define (regular-file? path)
    (and (file-exists? path) (file-regular? path)))

  (define (absolute-path? path)
    (and (string? path)
         (> (string-length path) 0)
         (char=? (string-ref path 0) #\/)))

  ;; resolve-shim-path : string (or string #f) [procedure] -> string
  ;; Accept an absolute regular file only; never search the working directory.
  (define resolve-shim-path
    (case-lambda
      ((default-path override)
       (resolve-shim-path default-path override make-uv-shim-unavailable))
      ((default-path override make-unavailable)
       (let ((candidate (or override default-path)))
         (if (and (absolute-path? candidate) (regular-file? candidate))
             candidate
             (raise (make-unavailable candidate)))))))

  ;; load-shim : string [procedure] -> unspecified
  ;; Convert loader failures to the requested structured condition type.
  (define load-shim
    (case-lambda
      ((path) (load-shim path make-uv-shim-unavailable))
      ((path make-unavailable)
       (guard (e (#t (raise (make-unavailable path))))
         (load-shared-object path)))))

  (define resolved-shim-path
    (resolve-shim-path shim-path (getenv "CHEZ_LIBUV_SHIM")))

  (define (shim-file) resolved-shim-path)

  ;; Definitions preserve R6RS library ordering while forcing libuv to load
  ;; before the shim and every foreign binding below.
  (define uv-loaded
    (for-each (lambda (path)
                (load-shim (resolve-shim-path path #f make-uv-libuv-unavailable)
                           make-uv-libuv-unavailable))
              uv-library-paths))

  (define shim-loaded (load-shim resolved-shim-path))

  ;; shim-entry : string -> exact-integer
  ;; The address of an entry the shim exports, or &uv-shim-unavailable naming
  ;; the shim. A shim built from older sources loads cleanly but lacks newer
  ;; entries, and resolving one unchecked would fail the whole import with a
  ;; bare "no entry" assertion instead of the condition every other unusable
  ;; shim raises (test-shim-loading.sps). Every shim entry is resolved
  ;; through here (tests/test-source-rules.sps).
  (define (shim-entry entry)
    (if (foreign-entry? entry)
        (foreign-entry entry)
        (raise (make-uv-shim-unavailable resolved-shim-path))))

  ;; shim-procedure : like foreign-procedure, for an entry the shim exports,
  ;; resolved through shim-entry. foreign-procedure resolves an address
  ;; expression when the form is evaluated, as it does a name.
  (define-syntax shim-procedure
    (syntax-rules ()
      ((_ entry (arg ...) result)
       (foreign-procedure (shim-entry entry) (arg ...) result))))

  (define shim-compiled-version
    (shim-procedure "chez_uv_shim_compiled_version" () int))

  ;; chez_uv_constant writes a C long through an out-parameter. The name
  ;; crosses as its C string's bytes, as every string does here.
  (define raw-constant
    (shim-procedure "chez_uv_constant" (u8* uptr) int))

  (define raw-errno-count (shim-procedure "chez_uv_errno_count" () int))
  (define raw-errno-name  (shim-procedure "chez_uv_errno_name" (int) uptr))
  (define raw-errno-value (shim-procedure "chez_uv_errno_value" (int) int))

  ;; Bulk byte moves. Plain, not __collect_safe (test-source-rules.sps): a
  ;; u8* argument is the bytevector's own storage, and a plain call keeps
  ;; this thread active, so no collection can move that storage before the
  ;; call returns (test-threading-stress.sps pins this). The price is that
  ;; other threads' collections wait for the whole move: under 0.7 ms for
  ;; 4 MiB, 3-9 ms for 64 MiB (measured on macOS arm64). The moves stay
  ;; whole. A loop of plain calls notices a pending collection only about
  ;; once every 490 calls, so chunks would bound the wait only if near
  ;; 64 KiB, and the wait matters only for single moves of tens of MiB.
  (define raw-copy-in
    (shim-procedure "chez_uv_copy_in" (uptr u8* size_t size_t) void))
  (define raw-copy-out
    (shim-procedure "chez_uv_copy_out" (u8* uptr size_t) void))
  (define raw-zero (shim-procedure "chez_uv_zero" (uptr size_t) void))

  ;; libuv's alloc callback for reads is the shim's own C function, not a
  ;; trampoline: its answer, the stream's own read buffer, is fixed per
  ;; handle and needs no Scheme. A trampoline would cost a collect-safe
  ;; reactivation of the loop thread and a dispatch on every read, 416 B a
  ;; read (tests/test-callback-alloc.sps). uv-read-start-native hands libuv
  ;; this address.
  (define alloc-cb-entry (shim-entry "chez_uv_alloc_cb"))

  ;; stack-headroom : -> exact-integer
  ;; How many bytes of C stack this thread has left below the call.
  ;; run-step! refuses a uv_run below a floor, since each continuation that
  ;; escapes a callback leaves its uv_run's C frames on the stack for the
  ;; thread's life. Plain calls, and nothing here raises, so a step can make
  ;; it. Where the stack's bottom cannot be read, the answer is
  ;; headroom-unknown, more than any floor, so nothing is refused.
  (define raw-stack-pointer (shim-procedure "chez_uv_stack_pointer" () uptr))
  (define raw-stack-bottom (shim-procedure "chez_uv_stack_bottom" () uptr))

  (define headroom-unknown (expt 2 40))

  ;; This thread's stack bottom, as (thread-id . bottom), or #f until the
  ;; thread first asks. Reading it costs 22 us on Linux's main thread, so it
  ;; is read once per thread. A thread parameter: a new thread starts with
  ;; its creator's cell, whose id is not its own, and reads its own bottom.
  ;; A C thread-local in the shim would instead be a block glibc mallocs on
  ;; each thread's first use, which the memory gate would count.
  (define stack-bottom-cell (make-thread-parameter #f))

  (define (stack-headroom)
    (let* ((me (current-thread-id))
           (cell (stack-bottom-cell))
           (bottom (if (and cell (eqv? (car cell) me))
                       (cdr cell)
                       (let ((read (raw-stack-bottom)))
                         (stack-bottom-cell (cons me read))
                         read)))
           (here (raw-stack-pointer)))
      (if (and (positive? bottom) (> here bottom))
          (- here bottom)
          headroom-unknown)))

  ;; The binding's blocks come from the shim: zeroed, 0 when the allocator
  ;; refuses, and counted alive by the debug shim (live-counts' 'block).
  ;; foreign-alloc raises when malloc fails, so it cannot be used inside an
  ;; interrupt-free step; neither of these raises for arguments in range.
  (define raw-alloc (shim-procedure "chez_uv_alloc" (size_t) uptr))
  (define raw-free (shim-procedure "chez_uv_free" (uptr) void))
  (define live-block (shim-procedure "chez_uv_live_block" () long))

  ;; Counter symbols exist in every build; production implementations are no-ops.
  (define count-loop-new!  (shim-procedure "chez_uv_count_loop_new" () void))
  (define count-loop-free! (shim-procedure "chez_uv_count_loop_free" () void))
  (define live-loop        (shim-procedure "chez_uv_live_loop" () long))

  (define count-tcp-new!  (shim-procedure "chez_uv_count_tcp_new" () void))
  (define count-tcp-free! (shim-procedure "chez_uv_count_tcp_free" () void))
  (define live-tcp        (shim-procedure "chez_uv_live_tcp" () long))

  (define count-timer-new!  (shim-procedure "chez_uv_count_timer_new" () void))
  (define count-timer-free! (shim-procedure "chez_uv_count_timer_free" () void))
  (define live-timer        (shim-procedure "chez_uv_live_timer" () long))

  (define count-write-req-new!
    (shim-procedure "chez_uv_count_write_req_new" () void))
  (define count-write-req-free!
    (shim-procedure "chez_uv_count_write_req_free" () void))
  (define live-write-req (shim-procedure "chez_uv_live_write_req" () long))

  (define count-connect-req-new!
    (shim-procedure "chez_uv_count_connect_req_new" () void))
  (define count-connect-req-free!
    (shim-procedure "chez_uv_count_connect_req_free" () void))
  (define live-connect-req
    (shim-procedure "chez_uv_live_connect_req" () long))

  (define count-getaddrinfo-req-new!
    (shim-procedure "chez_uv_count_getaddrinfo_req_new" () void))
  (define count-getaddrinfo-req-free!
    (shim-procedure "chez_uv_count_getaddrinfo_req_free" () void))
  (define live-getaddrinfo-req
    (shim-procedure "chez_uv_live_getaddrinfo_req" () long))

  (define count-getnameinfo-req-new!
    (shim-procedure "chez_uv_count_getnameinfo_req_new" () void))
  (define count-getnameinfo-req-free!
    (shim-procedure "chez_uv_count_getnameinfo_req_free" () void))
  (define live-getnameinfo-req
    (shim-procedure "chez_uv_live_getnameinfo_req" () long))

  (define count-read-buffer-new!
    (shim-procedure "chez_uv_count_read_buffer_new" () void))
  (define count-read-buffer-free!
    (shim-procedure "chez_uv_count_read_buffer_free" () void))
  (define live-read-buffer
    (shim-procedure "chez_uv_live_read_buffer" () long))

  (define count-pipe-new!  (shim-procedure "chez_uv_count_pipe_new" () void))
  (define count-pipe-free! (shim-procedure "chez_uv_count_pipe_free" () void))
  (define live-pipe        (shim-procedure "chez_uv_live_pipe" () long))

  (define count-process-new!
    (shim-procedure "chez_uv_count_process_new" () void))
  (define count-process-free!
    (shim-procedure "chez_uv_count_process_free" () void))
  (define live-process (shim-procedure "chez_uv_live_process" () long))

  (define count-spawn-options-new!
    (shim-procedure "chez_uv_count_spawn_options_new" () void))
  (define count-spawn-options-free!
    (shim-procedure "chez_uv_count_spawn_options_free" () void))
  (define live-spawn-options
    (shim-procedure "chez_uv_live_spawn_options" () long))

  (define count-signal-new!
    (shim-procedure "chez_uv_count_signal_new" () void))
  (define count-signal-free!
    (shim-procedure "chez_uv_count_signal_free" () void))
  (define live-signal (shim-procedure "chez_uv_live_signal" () long))

  (define count-async-new!
    (shim-procedure "chez_uv_count_async_new" () void))
  (define count-async-free!
    (shim-procedure "chez_uv_count_async_free" () void))
  (define live-async (shim-procedure "chez_uv_live_async" () long))

  (define count-prepare-new!
    (shim-procedure "chez_uv_count_prepare_new" () void))
  (define count-prepare-free!
    (shim-procedure "chez_uv_count_prepare_free" () void))
  (define live-prepare (shim-procedure "chez_uv_live_prepare" () long))

  (define uv-version (foreign-procedure "uv_version" () int))

  ;; Borrowed strings cross as pointers and are copied immediately.
  (define raw-version-string
    (foreign-procedure "uv_version_string" () uptr))

  ;; Use caller-buffer _r forms; libuv's older static-buffer forms are unsafe
  ;; under concurrent or re-entrant calls.
  (define raw-strerror-r
    (foreign-procedure "uv_strerror_r" (int u8* size_t) uptr))
  (define raw-err-name-r
    (foreign-procedure "uv_err_name_r" (int u8* size_t) uptr))

  (define uv-loop-size   (foreign-procedure "uv_loop_size" () size_t))
  (define uv-handle-size (foreign-procedure "uv_handle_size" (int) size_t))
  (define uv-req-size    (foreign-procedure "uv_req_size" (int) size_t))

  ;; uv_run's integer is an activity result, not an errno. uv_loop_close's is.
  (define uv-loop-init  (foreign-procedure "uv_loop_init"  (uptr) int))
  ;; __collect_safe: a thread blocked here is deactivated, so it does not
  ;; hold Chez's collect interlock and other Scheme threads can GC. This forces
  ;; every callable uv_run can invoke to be __collect_safe too (CSUG §4.3/4.8) —
  ;; every trampoline below carries the attribute but `walk`, which fires only
  ;; from the plain, synchronous uv_walk, never from here. libuv's alloc
  ;; callback, the shim's, needs none: it never enters Scheme.
  (define uv-loop-run   (foreign-procedure __collect_safe "uv_run" (uptr int) int))
  (define uv-loop-stop  (foreign-procedure "uv_stop"       (uptr) void))
  (define uv-loop-alive (foreign-procedure "uv_loop_alive" (uptr) int))
  (define uv-loop-now   (foreign-procedure "uv_now"        (uptr) unsigned-64))
  ;; Plain, not __collect_safe: it reads the clock and returns, never blocks.
  (define uv-loop-update-time
    (foreign-procedure "uv_update_time" (uptr) void))
  (define uv-loop-close (foreign-procedure "uv_loop_close" (uptr) int))

  (define uv-timer-init
    (foreign-procedure "uv_timer_init" (uptr uptr) int))
  (define raw-timer-start
    (foreign-procedure "uv_timer_start" (uptr uptr unsigned-64 unsigned-64) int))
  (define uv-timer-stop
    (foreign-procedure "uv_timer_stop" (uptr) int))
  (define uv-timer-again
    (foreign-procedure "uv_timer_again" (uptr) int))
  (define uv-timer-set-repeat
    (foreign-procedure "uv_timer_set_repeat" (uptr unsigned-64) void))
  (define uv-timer-get-repeat
    (foreign-procedure "uv_timer_get_repeat" (uptr) unsigned-64))
  (define raw-close
    (foreign-procedure "uv_close" (uptr uptr) void))
  (define uv-is-closing
    (foreign-procedure "uv_is_closing" (uptr) int))

  ;; libuv chooses get or set based on whether the caller's int cell is zero.
  (define uv-send-buffer-size-native
    (foreign-procedure "uv_send_buffer_size" (uptr uptr) int))
  (define uv-recv-buffer-size-native
    (foreign-procedure "uv_recv_buffer_size" (uptr uptr) int))

  ;; uv_fileno writes a uv_os_fd_t through its out-parameter, which
  ;; c-descriptor-ref reads.
  (define uv-fileno-native
    (foreign-procedure "uv_fileno" (uptr uptr) int))

  (define uv-tcp-init
    (foreign-procedure "uv_tcp_init" (uptr uptr) int))
  (define uv-tcp-bind
    (foreign-procedure "uv_tcp_bind" (uptr uptr unsigned-int) int))
  (define uv-tcp-getsockname
    (foreign-procedure "uv_tcp_getsockname" (uptr uptr uptr) int))
  ;; The length argument is an in/out pointer for caller-owned sockaddr storage.
  (define uv-tcp-getpeername-native
    (foreign-procedure "uv_tcp_getpeername" (uptr uptr uptr) int))
  (define uv-tcp-nodelay
    (foreign-procedure "uv_tcp_nodelay" (uptr int) int))
  ;; idle delay is an unsigned seconds count; libuv ignores it when on is 0.
  (define uv-tcp-keepalive
    (foreign-procedure "uv_tcp_keepalive" (uptr int unsigned-int) int))
  (define uv-accept
    (foreign-procedure "uv_accept" (uptr uptr) int))
  ;; The address is u8*, not string, and the calls are plain
  ;; (test-source-rules.sps; tests/test-address.sps).
  (define raw-ip4-addr
    (foreign-procedure "uv_ip4_addr" (u8* int uptr) int))
  (define raw-ip6-addr
    (foreign-procedure "uv_ip6_addr" (u8* int uptr) int))

  (define raw-listen
    (foreign-procedure "uv_listen" (uptr int uptr) int))
  (define raw-tcp-connect
    (foreign-procedure "uv_tcp_connect" (uptr uptr uptr uptr) int))
  (define raw-write
    (foreign-procedure "uv_write" (uptr uptr uptr unsigned-int uptr) int))
  (define raw-shutdown
    (foreign-procedure "uv_shutdown" (uptr uptr uptr) int))

  ;; uv_read_start takes paired alloc and read callbacks.
  (define raw-read-start
    (foreign-procedure "uv_read_start" (uptr uptr uptr) int))
  (define uv-read-stop
    (foreign-procedure "uv_read_stop" (uptr) int))

  ;; libuv never reads or writes a handle's data. The read path owns it: it
  ;; points at the stream's descriptor in its handle block, which
  ;; alloc-cb-entry answers, and has one writer (tests/test-source-rules.sps).
  (define uv-handle-set-data
    (foreign-procedure "uv_handle_set_data" (uptr uptr) void))

  ;; size_t is required: this field cannot be negative and has no error channel.
  (define uv-stream-get-write-queue-size-native
    (foreign-procedure "uv_stream_get_write_queue_size" (uptr) size_t))

  ;; libuv copies node, service, and sockaddr inputs before these calls return.
  ;; Node and service are u8*, not string, and the call is plain
  ;; (test-source-rules.sps; tests/test-dns.sps).
  (define raw-getaddrinfo
    (foreign-procedure "uv_getaddrinfo"
                       (uptr uptr uptr u8* u8* uptr) int))

  (define raw-getnameinfo
    (foreign-procedure "uv_getnameinfo" (uptr uptr uptr uptr int) int))

  ;; Cancellation policy interprets EBUSY, so this raw errno is not uv-checked.
  (define uv-cancel (foreign-procedure "uv_cancel" (uptr) int))

  ;; Valid only for libuv-owned getaddrinfo chains; NULL is accepted.
  (define uv-freeaddrinfo
    (foreign-procedure "uv_freeaddrinfo" (uptr) void))

  ;; uv_ip_name dereferences its pointer, so only the zero-checking wrapper is
  ;; exported from this layer.
  (define raw-ip-name
    (foreign-procedure "uv_ip_name" (uptr u8* size_t) int))

  (define address-scratch-size 64)

  ;; sockaddr->address-string : uptr -> (or string #f)
  ;; Allocate scratch per call so nested callbacks cannot share mutable storage.
  (define (sockaddr->address-string addr)
    (if (zero? addr)
        #f
        (let ((bv (make-bytevector address-scratch-size 0)))
          (if (zero? (raw-ip-name addr bv address-scratch-size))
              (scratch->string bv address-scratch-size)
              #f))))

  ;; This is the POSIX uv_buf_t layout. Initialization compares its size,
  ;; offsets, and field widths with the C shim and fails closed on mismatch.
  (define-ftype uv-buf (struct (base uptr) (len size_t)))

  ;; uv-buf-set! : uptr exact-nonnegative-integer exact-nonnegative-integer
  ;;               -> unspecified
  ;; Checked like the other setters. Its callers write a write request's
  ;; buffers and a stream's read descriptor, inside steps that must not
  ;; raise, so each passes values it has already checked.
  (define (uv-buf-set! addr base len)
    (unless (and (integer? addr) (exact? addr) (positive? addr))
      (raise (make-uv-invalid-argument 'uv-buf-set! 'null-or-invalid-destination)))
    (unless (and (integer? base) (exact? base) (>= base 0)
                 (integer? len) (exact? len) (>= len 0))
      (raise (make-uv-invalid-argument 'uv-buf-set! 'value-out-of-range)))
    (let ((p (make-ftype-pointer uv-buf addr)))
      (ftype-set! uv-buf (base) p base)
      (ftype-set! uv-buf (len) p len)))

  (define (uv-buf-base addr)
    (ftype-ref uv-buf (base) (make-ftype-pointer uv-buf addr)))

  (define (uv-buf-len addr)
    (ftype-ref uv-buf (len) (make-ftype-pointer uv-buf addr)))

  ;; uv-buf-ftype-layout : -> (listof exact-nonnegative-integer)
  ;; The uv-buf ftype's size, base offset, base width, len offset and len
  ;; width, in that order. Measure field widths by observing writes, not by
  ;; repeating type assumptions.
  (define (uv-buf-ftype-layout)
    (let* ((size (ftype-sizeof uv-buf))
           (addr (foreign-alloc size))
           (p    (make-ftype-pointer uv-buf addr)))
      (define (offset-of getter) (- (ftype-pointer-address (getter p)) addr))
      (define (fill! v)
        (let loop ((i 0))
          (when (< i size) (foreign-set! 'unsigned-8 addr i v) (loop (+ i 1)))))
      (define (written-width setter!)
        (fill! #xff)
        (setter!)
        (let loop ((i 0) (n 0))
          (cond ((= i size) n)
                ((zero? (foreign-ref 'unsigned-8 addr i)) (loop (+ i 1) (+ n 1)))
                (else (loop (+ i 1) n)))))
      (let ((base-off (offset-of (lambda (q) (ftype-&ref uv-buf (base) q))))
            (len-off  (offset-of (lambda (q) (ftype-&ref uv-buf (len) q))))
            (base-width (written-width
                         (lambda () (ftype-set! uv-buf (base) p 0))))
            (len-width  (written-width
                         (lambda () (ftype-set! uv-buf (len) p 0)))))
        (foreign-free addr)
        (list size base-off base-width len-off len-width))))

  ;; c-string->string : uptr -> (or string #f)
  ;; Copy borrowed UTF-8 immediately; preserve NULL as #f rather than "".
  (define (c-string->string addr)
    (if (zero? addr)
        #f
        (let scan ((len 0))
          (if (zero? (foreign-ref 'unsigned-8 addr len))
              (let ((bv (make-bytevector len)))
                (let copy ((i 0))
                  (if (= i len)
                      (utf8->string bv)
                      (begin
                        (bytevector-u8-set! bv i (foreign-ref 'unsigned-8 addr i))
                        (copy (+ i 1))))))
              (scan (+ len 1))))))

  (define (uv-version-string) (c-string->string (raw-version-string)))

  ;; zero-out!, copy-in! and copy-out each move their span in one shim call,
  ;; never a Scheme loop, which takes about 29 ns a byte, some 120 ms for
  ;; each pass over 4 MiB (test-native.sps holds each within a small factor
  ;; of libc). The checks stay here, before the call: the shim trusts its
  ;; arguments. A foreign extent cannot be checked, so every caller passes a
  ;; live block of at least len bytes.

  ;; zero-out! : uptr exact-nonnegative-integer -> unspecified
  (define (zero-out! addr len)
    (unless (and (integer? addr) (exact? addr) (positive? addr))
      (raise (make-uv-invalid-argument 'uv-zero-out! 'null-or-invalid-destination)))
    (unless (c-size? len)
      (raise (make-uv-invalid-argument 'uv-zero-out! 'length-out-of-range)))
    (raw-zero addr len))

  ;; alloc-block, free-block! and copy-in-unchecked! are the forms a verb
  ;; uses inside an interrupt-free step, where nothing may raise (stream.sls).
  ;; alloc-block and free-block! are total: each answers or ignores what it
  ;; cannot use, so no argument can make it raise. copy-in-unchecked!
  ;; checks nothing: below --optimize-level 3 its foreign call raises for a
  ;; non-bytevector or an argument outside its C type, at level 3 it checks
  ;; nothing, and at no level does it check a span against the
  ;; bytevector's end. Its caller passes only what it has checked.
  ;; alloc-zeroed and free! check their arguments and raise;
  ;; everything else allocates and frees through them.

  ;; alloc-block : object -> uptr
  ;; A zeroed block of N bytes, or 0 when N is not a positive fixnum or the
  ;; allocator refuses. A fixnum is a size_t on every supported platform
  ;; (tests/test-c-types.sps), and c-size? says so here.
  (define (alloc-block n)
    (if (and (c-size? n) (fixnum? n) (fx>? n 0))
        (raw-alloc n)
        0))

  ;; free-block! : object -> unspecified
  ;; Frees a block alloc-block answered. Anything that cannot be an address
  ;; is ignored, 0 included.
  (define (free-block! addr)
    (when (and (c-uptr? addr) (positive? addr))
      (raw-free addr)))

  ;; copy-in-unchecked! : uptr bytevector exact-nonnegative-integer
  ;;                      exact-nonnegative-integer -> unspecified
  ;; copy-in!'s copy without its checks, for a step that has checked the span
  ;; against the bytevector itself: with interrupts disabled since, no
  ;; handler on this thread can truncate it in between.
  (define (copy-in-unchecked! dst bv start len)
    (raw-copy-in dst bv start len))

  ;; alloc-zeroed : exact-positive-integer -> uptr
  ;; A block the allocator refuses is &uv-errno-error ENOMEM, as libuv
  ;; reports its own.
  (define (alloc-zeroed n)
    (unless (and (integer? n) (exact? n) (positive? n))
      (raise (make-uv-invalid-argument 'uv-alloc-zeroed 'size-must-be-positive)))
    (let ((addr (alloc-block n)))
      (when (zero? addr)
        (raise (uv-errno-condition (errno-symbol->value 'ENOMEM) 'uv-alloc-zeroed)))
      addr))

  ;; free! : uptr -> unspecified
  ;; Reject zero because stored pointers are cleared immediately after free,
  ;; and anything past the address space, which free-block! would ignore.
  (define (free! addr)
    (unless (and (c-uptr? addr) (positive? addr))
      (raise (make-uv-invalid-argument 'uv-free! 'null-or-invalid-pointer)))
    (free-block! addr))

  ;; try-copy-in! : uptr bytevector exact-nonnegative-integer
  ;;                exact-nonnegative-integer -> (or 'copied 'span-out-of-range)
  ;; The span is checked against the bytevector's length in the same
  ;; interrupt-free step as the copy. Otherwise an interrupt handler run
  ;; between the two (an engine's timer, say) could truncate the bytevector
  ;; and memcpy would read the heap past its new end (test-native.sps's
  ;; truncation scan). Another thread truncating it mid-copy is that
  ;; program's own race; nothing here can order it.
  ;;
  ;; A span that does not fit at the copy is answered, not raised: no check
  ;; a caller makes beforehand can rule it out, since the bytevector can
  ;; shrink after it, and a caller holding a block it has not yet handed on
  ;; must free that block first (the write verbs, stream.sls). The other
  ;; refusals, a start or length no size_t holds among them, are the
  ;; caller's own mistakes and raise.
  (define (try-copy-in! dst bv start len)
    (unless (and (integer? dst) (exact? dst) (positive? dst))
      (raise (make-uv-invalid-argument 'uv-copy-in! 'null-or-invalid-destination)))
    (unless (bytevector? bv)
      (raise (make-uv-invalid-argument 'uv-copy-in! 'source-not-a-bytevector)))
    (unless (and (c-size? start) (c-size? len))
      (raise (make-uv-invalid-argument 'uv-copy-in! 'span-out-of-range)))
    (with-interrupts-disabled
      (if (<= (+ start len) (bytevector-length bv))
          (begin (raw-copy-in dst bv start len) 'copied)
          'span-out-of-range)))

  ;; copy-in! : uptr bytevector exact-nonnegative-integer
  ;;            exact-nonnegative-integer -> unspecified
  ;; try-copy-in!, raising when the span does not fit.
  (define (copy-in! dst bv start len)
    (unless (eq? (try-copy-in! dst bv start len) 'copied)
      (raise (make-uv-invalid-argument 'uv-copy-in! 'span-out-of-range))))

  (define (c-int-size) (foreign-sizeof 'int))

  (define (c-int-ref addr)
    (unless (and (integer? addr) (exact? addr) (positive? addr))
      (raise (make-uv-invalid-argument 'uv-c-int-ref 'null-or-invalid-source)))
    (foreign-ref 'int addr 0))

  (define (c-uptr-ref addr)
    (unless (and (integer? addr) (exact? addr) (positive? addr))
      (raise (make-uv-invalid-argument 'uv-c-uptr-ref 'null-or-invalid-source)))
    (foreign-ref 'uptr addr 0))

  ;; c-descriptor-ref : object object
  ;;                    -> (or exact-integer 'null-or-invalid-source
  ;;                           'descriptor-width-unsupported)
  ;; The uv_os_fd_t of SIZE bytes at ADDR, read as what C declares at that
  ;; width: an int on Unix, signed, and on 64-bit Windows a HANDLE, as wide
  ;; as a pointer and read unsigned. Total, for an interrupt-free step,
  ;; where nothing may raise: no address, or a width that is neither, is
  ;; answered.
  (define (c-descriptor-ref addr size)
    (cond ((not (and (c-uptr? addr) (positive? addr))) 'null-or-invalid-source)
          ((eqv? size (foreign-sizeof 'int)) (foreign-ref 'int addr 0))
          ((eqv? size (foreign-sizeof 'uptr)) (foreign-ref 'uptr addr 0))
          (else 'descriptor-width-unsupported)))

  (define (c-int-set! addr value)
    (unless (and (integer? addr) (exact? addr) (positive? addr))
      (raise (make-uv-invalid-argument 'uv-c-int-set! 'null-or-invalid-destination)))
    (unless (and (integer? value) (exact? value))
      (raise (make-uv-invalid-argument 'uv-c-int-set! 'value-not-an-exact-integer)))
    (unless (c-int? value)
      (raise (make-uv-invalid-argument 'uv-c-int-set! 'value-out-of-range)))
    (foreign-set! 'int addr 0 value))

  ;; try-c-int-set! : object object -> boolean
  ;; c-int-set! for an interrupt-free step, where nothing may raise: writes
  ;; VALUE at ADDR and answers #t, or answers #f, writing nothing, when ADDR
  ;; is no address or VALUE no C int.
  (define (try-c-int-set! addr value)
    (and (c-uptr? addr) (positive? addr) (c-int? value)
         (begin (foreign-set! 'int addr 0 value) #t)))

  (define (c-uptr-size) (foreign-sizeof 'uptr))

  (define (c-uptr-set! addr value)
    (unless (and (integer? addr) (exact? addr) (positive? addr))
      (raise (make-uv-invalid-argument 'uv-c-uptr-set! 'null-or-invalid-destination)))
    (unless (and (integer? value) (exact? value) (>= value 0))
      (raise (make-uv-invalid-argument 'uv-c-uptr-set! 'value-not-a-pointer)))
    (foreign-set! 'uptr addr 0 value))

  (define (c-u32-set! addr value)
    (unless (and (integer? addr) (exact? addr) (positive? addr))
      (raise (make-uv-invalid-argument 'uv-c-u32-set! 'null-or-invalid-destination)))
    (unless (c-unsigned-int? value)
      (raise (make-uv-invalid-argument 'uv-c-u32-set! 'value-out-of-range)))
    (foreign-set! 'unsigned-32 addr 0 value))

  ;; try-c-u32-set! : object object -> boolean
  ;; c-u32-set! for an interrupt-free step, as try-c-int-set! is c-int-set!'s.
  (define (try-c-u32-set! addr value)
    (and (c-uptr? addr) (positive? addr) (c-unsigned-int? value)
         (begin (foreign-set! 'unsigned-32 addr 0 value) #t)))

  ;; read-net-u16 : uptr exact-nonnegative-integer -> exact-nonnegative-integer
  ;; Read bytes explicitly so network order is independent of host endianness.
  (define (read-net-u16 addr offset)
    (unless (and (integer? addr) (exact? addr) (positive? addr))
      (raise (make-uv-invalid-argument 'uv-read-net-u16 'null-or-invalid-source)))
    (unless (and (integer? offset) (exact? offset) (>= offset 0))
      (raise (make-uv-invalid-argument 'uv-read-net-u16 'offset-out-of-range)))
    (+ (* 256 (foreign-ref 'unsigned-8 addr offset))
       (foreign-ref 'unsigned-8 addr (+ offset 1))))

  ;; copy-out : uptr exact-nonnegative-integer -> bytevector
  (define (copy-out src len)
    (unless (and (integer? src) (exact? src) (positive? src))
      (raise (make-uv-invalid-argument 'uv-copy-out 'null-or-invalid-source)))
    (unless (c-size? len)
      (raise (make-uv-invalid-argument 'uv-copy-out 'length-out-of-range)))
    (let ((bv (make-bytevector len)))
      (raw-copy-out bv src len)
      bv))

  ;; fill-sockaddr! : uptr bytevector exact-nonnegative-integer symbol
  ;;                  -> unspecified
  ;; Parse IP, the bytes validate-address answered, into ADDR: IPv4, then
  ;; IPv6, both from the same bytes. libuv reads them as a C string, so they
  ;; must be one: a bytevector whose only NUL is its last byte. Neither
  ;; parser retains them. try-fill-sockaddr!, raising its refusal.
  (define (fill-sockaddr! addr ip port who)
    (let ((filled (try-fill-sockaddr! addr ip port)))
      (case filled
        ((filled) (if #f #f))
        ((not-a-c-string)
         (raise (make-uv-invalid-argument 'uv-fill-sockaddr! 'not-a-c-string)))
        (else (raise (make-uv-invalid-argument who filled))))))

  ;; try-fill-sockaddr! : uptr object object
  ;;                      -> (or 'filled 'not-a-c-string 'port-out-of-range
  ;;                             'bad-address)
  ;; fill-sockaddr! for an interrupt-free step, where nothing may raise: it
  ;; answers what it refuses. ADDR is the step's own block. The verbs check
  ;; the port, and take IP from validate-address, before their steps, so the
  ;; first two refusals come only from a check that has drifted from these.
  (define (try-fill-sockaddr! addr ip port)
    (cond ((not (c-string? ip)) 'not-a-c-string)
          ((not (valid-port? port)) 'port-out-of-range)
          ((or (zero? (raw-ip4-addr ip port addr))
               (zero? (raw-ip6-addr ip port addr)))
           'filled)
          (else 'bad-address)))

  ;; align-16 : exact-nonnegative-integer -> exact-nonnegative-integer
  (define (align-16 n) (* 16 (div (+ n 15) 16)))

  ;; validate-address : object symbol -> bytevector
  ;; IP as the bytes libuv parses (c-string-bytes): a refusal unless it is a
  ;; string holding no NUL, which C would read as its end. The address verbs
  ;; hand libuv only these bytes, so the caller's string is read once, here,
  ;; and a change to it during the call reaches nothing. Parsing is
  ;; fill-sockaddr!'s job.
  (define (validate-address ip who)
    (unless (string? ip)
      (raise (make-uv-invalid-argument who 'address-not-a-string)))
    (c-string-bytes ip who 'address-contains-nul))

  ;; valid-port? : object -> boolean
  ;; The port check the verbs make on entry and try-fill-sockaddr! makes in
  ;; their steps.
  (define (valid-port? port)
    (and (c-int? port) (<= 0 port 65535)))

  (define (require-port port who)
    (unless (valid-port? port)
      (raise (make-uv-invalid-argument who 'port-out-of-range))))

  (define (require-callback proc who reason)
    (unless (procedure? proc)
      (raise (make-uv-invalid-argument who reason))))

  ;; current-thread-id : -> exact-integer
  ;; The identity per-loop affinity compares against: each loop's verbs run
  ;; only on the thread that owns the loop. The binding needs a threaded
  ;; Chez, which (libuv private require-threaded) enforces, so this is
  ;; always the real thread id.
  (define (current-thread-id)
    (get-thread-id))

  ;; signal-symbol->int : (or symbol 0) symbol -> exact-integer
  ;; Accept only the closed symbolic vocabulary plus kill(pid, 0).
  (define (signal-symbol->int sig who)
    (cond
      ((eqv? sig 0) 0)
      ((symbol? sig)
       (case sig
         ((sigterm) (sig-term)) ((sigkill) (sig-kill)) ((sigint) (sig-int))
         ((sighup) (sig-hup)) ((sigquit) (sig-quit))
         ((sigusr1) (sig-usr1)) ((sigusr2) (sig-usr2))
         ((sigcont) (sig-cont)) ((sigstop) (sig-stop))
         (else (raise (make-uv-invalid-argument who 'signal-unknown)))))
      (else (raise (make-uv-invalid-argument who 'signal-unknown)))))

  ;; term-signal->value : exact-integer -> (or symbol exact-integer #f)
  ;; Preserve an unknown signal as its raw integer.
  (define (term-signal->value n)
    (cond ((zero? n) #f)
          ((= n (sig-term)) 'sigterm)
          ((= n (sig-kill)) 'sigkill)
          ((= n (sig-int))  'sigint)
          ((= n (sig-hup))  'sighup)
          ((= n (sig-quit)) 'sigquit)
          ((= n (sig-usr1)) 'sigusr1)
          ((= n (sig-usr2)) 'sigusr2)
          ((= n (sig-cont)) 'sigcont)
          ((= n (sig-stop)) 'sigstop)
          (else n)))

  ;; Error conversion uses fresh per-call storage for callback re-entrancy.
  (define scratch-size 256)

  (define (scratch->string bv limit)
    (let scan ((i 0))
      (if (or (= i limit) (zero? (bytevector-u8-ref bv i)))
          (let ((out (make-bytevector i)))
            (bytevector-copy! bv 0 out 0 i)
            (utf8->string out))
          (scan (+ i 1)))))

  (define (r-call proc code)
    (let ((bv (make-bytevector scratch-size 0)))
      (proc code bv scratch-size)
      (scratch->string bv scratch-size)))

  (define (errno->symbol code) (string->symbol (r-call raw-err-name-r code)))

  (define (errno->message code) (r-call raw-strerror-r code))

  ;; uv-check : exact-integer symbol -> exact-integer
  ;; Only zero succeeds; testing truthiness would accept every integer in Scheme.
  (define (uv-check rc who)
    (if (zero? rc) rc (raise (uv-errno-condition rc who))))

  ;; uv-errno-condition : exact-integer symbol -> condition
  ;; A code no C int holds has no message: libuv would never answer one.
  (define (uv-errno-condition rc who)
    (let ((message (if (c-int? rc) (errno->message rc) "unknown error")))
      (condition
       (make-uv-errno-error (errno-value->symbol rc) rc message)
       (make-who-condition who)
       (make-message-condition message))))

  (define (live-counts)
    (list (cons 'loop        (live-loop))
          (cons 'tcp         (live-tcp))
          (cons 'timer       (live-timer))
          (cons 'write-req   (live-write-req))
          (cons 'connect-req (live-connect-req))
          (cons 'getaddrinfo-req (live-getaddrinfo-req))
          (cons 'getnameinfo-req (live-getnameinfo-req))
          (cons 'read-buffer (live-read-buffer))
          (cons 'pipe          (live-pipe))
          (cons 'process       (live-process))
          (cons 'spawn-options (live-spawn-options))
          (cons 'signal        (live-signal))
          (cons 'async         (live-async))
          (cons 'prepare       (live-prepare))
          (cons 'block         (live-block))))

  ;; One process-global slot and locked trampoline per callback type that
  ;; crosses into Scheme. libuv's alloc callback does not: the shim answers
  ;; it (alloc-cb-entry).
  (define dispatcher-names
    '(read connection write-done close timer shutdown connect
      getaddrinfo getnameinfo exit walk signal async prepare))

  (define dispatchers (make-eq-hashtable))
  (define dispatchers-installed #f)

  (define (dispatchers-installed?) dispatchers-installed)

  (define (uninstalled-dispatcher name)
    (lambda args
      (raise (condition
              (make-uv-error)
              (make-who-condition name)
              (make-message-condition
               "callback dispatchers have not been installed")))))

  ;; Definitions perform ordering-sensitive library initialization legally.
  (define dispatchers-seeded
    (for-each (lambda (name)
                (hashtable-set! dispatchers name (uninstalled-dispatcher name)))
              dispatcher-names))

  ;; dispatcher-ref : symbol -> procedure
  ;; Looked up at fire time: a trampoline that captured its dispatcher when
  ;; defined would keep the seeded stub forever.
  (define (dispatcher-ref name)
    (let ((proc (hashtable-ref dispatchers name #f)))
      (or proc
          (raise (make-uv-invalid-argument 'uv-dispatcher-ref
                                           'unknown-dispatcher)))))

  ;; install-callback-dispatchers! : (listof (pair symbol procedure))
  ;;                                -> unspecified
  ;; Validate the complete set before a once-only atomic installation.
  (define (install-callback-dispatchers! alist)
    (when dispatchers-installed
      (raise (make-uv-invalid-argument 'uv-install-callback-dispatchers!
                                       'dispatchers-already-installed)))
    (unless (and (list? alist)
                 (= (length alist) (length dispatcher-names))
                 (for-all (lambda (name)
                            (let ((entry (assq name alist)))
                              (and entry (procedure? (cdr entry)))))
                          dispatcher-names))
      (raise (make-uv-invalid-argument 'uv-install-callback-dispatchers!
                                       'incomplete-dispatcher-set)))
    (for-each (lambda (name)
                (hashtable-set! dispatchers name (cdr (assq name alist))))
              dispatcher-names)
    (set! dispatchers-installed #t))

  ;; Callback signatures mirror libuv exactly; notably nread is ssize_t.
  (define read-callable
    (foreign-callable __collect_safe (lambda (stream nread buf)
                        ((dispatcher-ref 'read) stream nread buf))
                      (uptr ssize_t uptr) void))

  (define connection-callable
    (foreign-callable __collect_safe (lambda (server status)
                        ((dispatcher-ref 'connection) server status))
                      (uptr int) void))

  (define write-done-callable
    (foreign-callable __collect_safe (lambda (req status)
                        ((dispatcher-ref 'write-done) req status))
                      (uptr int) void))

  (define close-callable
    (foreign-callable __collect_safe (lambda (handle) ((dispatcher-ref 'close) handle))
                      (uptr) void))

  (define timer-callable
    (foreign-callable __collect_safe (lambda (handle) ((dispatcher-ref 'timer) handle))
                      (uptr) void))

  (define shutdown-callable
    (foreign-callable __collect_safe (lambda (req status)
                        ((dispatcher-ref 'shutdown) req status))
                      (uptr int) void))

  (define connect-callable
    (foreign-callable __collect_safe (lambda (req status)
                        ((dispatcher-ref 'connect) req status))
                      (uptr int) void))

  ;; DNS string pointers are borrowed and may be NULL; policy copies them later.
  (define getaddrinfo-callable
    (foreign-callable __collect_safe (lambda (req status res)
                        ((dispatcher-ref 'getaddrinfo) req status res))
                      (uptr int uptr) void))

  (define getnameinfo-callable
    (foreign-callable __collect_safe (lambda (req status hostname service)
                        ((dispatcher-ref 'getnameinfo)
                         req status hostname service))
                      (uptr int uptr uptr) void))

  (define exit-callable
    (foreign-callable __collect_safe (lambda (handle exit-status term-signal)
                        ((dispatcher-ref 'exit) handle exit-status term-signal))
                      (uptr integer-64 int) void))

  ;; NOT __collect_safe, deliberately: walk fires only from uv_walk (raw-walk
  ;; below), a plain synchronous foreign call on an ACTIVE thread — never from
  ;; the collect-safe uv_run. CSUG §4.3/4.8 is "if and only if": a collect-safe
  ;; callable entered from an active thread is a mismatch, so walk stays plain
  ;; exactly as long as uv_walk does.
  (define walk-callable
    (foreign-callable (lambda (handle arg)
                        ((dispatcher-ref 'walk) handle arg))
                      (uptr uptr) void))

  (define signal-callable
    (foreign-callable __collect_safe (lambda (handle signum)
                        ((dispatcher-ref 'signal) handle signum))
                      (uptr int) void))

  ;; uv_async_cb (uv_async_t*) -> void. Same arity as close/timer, but a
  ;; distinct callback TYPE, and each type has its own locked slot: the
  ;; locked set grows with libuv's callback types, never with handles or
  ;; requests. It fires from uv_run, so it is __collect_safe like the rest.
  (define async-callable
    (foreign-callable __collect_safe (lambda (handle) ((dispatcher-ref 'async) handle))
                      (uptr) void))

  ;; uv_prepare_cb (uv_prepare_t*) -> void: its own callback type, so its
  ;; own slot. The shim's prepare callback calls it from uv_run, just
  ;; before the poll, on the turns its handle's stride does not skip.
  (define prepare-callable
    (foreign-callable __collect_safe (lambda (handle) ((dispatcher-ref 'prepare) handle))
                      (uptr) void))

  (define raw-walk
    (foreign-procedure "uv_walk" (uptr uptr uptr) void))

  (define (uv-walk-native loop-ptr arg)
    (raw-walk loop-ptr walk-cb-entry arg))

  ;; libuv retains these addresses, so lock the fixed set for process lifetime.
  (define trampolines-locked
    (for-each lock-object
              (list read-callable connection-callable
                    write-done-callable close-callable timer-callable
                    shutdown-callable connect-callable
                    getaddrinfo-callable getnameinfo-callable
                    exit-callable walk-callable signal-callable
                    async-callable prepare-callable)))

  ;; Entry-point addresses leave only through this library's wrappers,
  ;; except the shim's alloc-cb-entry, which tests/test-tcp.sps calls as
  ;; libuv does.
  (define close-cb-entry      (foreign-callable-entry-point close-callable))
  (define timer-cb-entry      (foreign-callable-entry-point timer-callable))
  (define connection-cb-entry (foreign-callable-entry-point connection-callable))
  (define write-cb-entry      (foreign-callable-entry-point write-done-callable))
  (define connect-cb-entry    (foreign-callable-entry-point connect-callable))
  (define shutdown-cb-entry   (foreign-callable-entry-point shutdown-callable))
  (define read-cb-entry       (foreign-callable-entry-point read-callable))
  (define getaddrinfo-cb-entry
    (foreign-callable-entry-point getaddrinfo-callable))
  (define getnameinfo-cb-entry
    (foreign-callable-entry-point getnameinfo-callable))
  (define exit-cb-entry (foreign-callable-entry-point exit-callable))
  (define walk-cb-entry (foreign-callable-entry-point walk-callable))
  (define signal-cb-entry (foreign-callable-entry-point signal-callable))
  (define async-cb-entry  (foreign-callable-entry-point async-callable))
  (define prepare-cb-entry (foreign-callable-entry-point prepare-callable))

  ;; uv-timer-start-native : uptr exact-nonnegative-integer
  ;;                         exact-nonnegative-integer -> exact-integer
  (define (uv-timer-start-native timer-ptr timeout repeat)
    (raw-timer-start timer-ptr timer-cb-entry timeout repeat))

  ;; uv-close-native : uptr -> unspecified
  ;; This only schedules close; the callback owns the eventual free.
  (define (uv-close-native handle-ptr)
    (raw-close handle-ptr close-cb-entry))

  ;; Each wrapper bakes the matching callback address into the raw call.
  (define (uv-listen-native server-ptr backlog)
    (raw-listen server-ptr backlog connection-cb-entry))

  (define (uv-tcp-connect-native req-ptr handle-ptr addr-ptr)
    (raw-tcp-connect req-ptr handle-ptr addr-ptr connect-cb-entry))

  (define (uv-write-native req-ptr stream-ptr bufs-ptr nbufs)
    (raw-write req-ptr stream-ptr bufs-ptr nbufs write-cb-entry))

  (define (uv-shutdown-native req-ptr stream-ptr)
    (raw-shutdown req-ptr stream-ptr shutdown-cb-entry))

  ;; uv-read-start-native : uptr -> exact-integer
  ;; libuv's alloc callback is the shim's and its read callback the
  ;; trampoline's, paired in this one wrapper.
  (define (uv-read-start-native stream-ptr)
    (raw-read-start stream-ptr alloc-cb-entry read-cb-entry))

  ;; uv-getaddrinfo-native : uptr uptr (or bytevector #f) (or bytevector #f)
  ;;                         uptr -> (or exact-integer 'not-a-c-string)
  ;; libuv reads node and service as C strings, so each must be one: a
  ;; bytevector whose only NUL is its last byte. #f crosses as NULL. Anything
  ;; else is answered, not raised, and libuv is not called: the call sits in
  ;; uv-getaddrinfo!'s interrupt-free step, where nothing may raise.
  (define (uv-getaddrinfo-native loop-ptr req-ptr node service hints-ptr)
    (if (and (c-string-or-false? node) (c-string-or-false? service))
        (raw-getaddrinfo loop-ptr req-ptr getaddrinfo-cb-entry
                         node service hints-ptr)
        'not-a-c-string))

  (define (c-string-or-false? x)
    (or (not x) (c-string? x)))

  ;; uv-getnameinfo-native : uptr uptr uptr exact-integer -> exact-integer
  (define (uv-getnameinfo-native loop-ptr req-ptr addr-ptr flags)
    (raw-getnameinfo loop-ptr req-ptr getnameinfo-cb-entry addr-ptr flags))

  (define raw-spawn
    (foreign-procedure "uv_spawn" (uptr uptr uptr) int))

  ;; uv-spawn-native : uptr uptr uptr -> exact-integer
  ;; The exit callback lives inside the options struct, never as a raw argument.
  (define (uv-spawn-native loop-ptr handle-ptr options-ptr)
    (foreign-set! 'uptr options-ptr
                  (offsetof-uv-process-options-t-exit-cb) exit-cb-entry)
    (raw-spawn loop-ptr handle-ptr options-ptr))

  (define uv-process-kill
    (foreign-procedure "uv_process_kill" (uptr int) int))
  (define uv-kill
    (foreign-procedure "uv_kill" (int int) int))
  (define uv-process-get-pid
    (foreign-procedure "uv_process_get_pid" (uptr) int))
  (define uv-pipe-init
    (foreign-procedure "uv_pipe_init" (uptr uptr int) int))

  (define uv-signal-init
    (foreign-procedure "uv_signal_init" (uptr uptr) int))
  (define raw-signal-start
    (foreign-procedure "uv_signal_start" (uptr uptr int) int))
  (define raw-signal-start-oneshot
    (foreign-procedure "uv_signal_start_oneshot" (uptr uptr int) int))
  (define uv-signal-stop
    (foreign-procedure "uv_signal_stop" (uptr) int))

  (define (uv-signal-start-native handle-ptr signum)
    (raw-signal-start handle-ptr signal-cb-entry signum))

  (define (uv-signal-start-oneshot-native handle-ptr signum)
    (raw-signal-start-oneshot handle-ptr signal-cb-entry signum))

  (define uv-os-getpid-native
    (foreign-procedure "uv_os_getpid" () int))

  ;; uv_async_init bakes the wake callback at init time (unlike timer/signal,
  ;; which take it at start). uv_async_send is libuv's ONE thread-safe call.
  (define raw-async-init
    (foreign-procedure "uv_async_init" (uptr uptr uptr) int))
  (define uv-async-send
    (foreign-procedure "uv_async_send" (uptr) int))

  (define uv-prepare-init
    (foreign-procedure "uv_prepare_init" (uptr uptr) int))
  (define raw-prepare-start
    (foreign-procedure "uv_prepare_start" (uptr uptr) int))
  ;; The shim's own prepare callback, which libuv calls on every turn, and
  ;; the call that fills the stride it reads.
  (define shim-prepare-cb-entry (shim-entry "chez_uv_prepare_cb"))
  (define raw-prepare-arm
    (shim-procedure "chez_uv_prepare_arm" (uptr uptr unsigned-int uptr) void))
  (define uv-prepare-stop
    (foreign-procedure "uv_prepare_stop" (uptr) int))

  ;; uv-prepare-start-native : uptr uptr exact-positive-integer
  ;;                           -> exact-integer
  ;; Fills the stride at STRIDE-PTR, in the handle's own block, so that the
  ;; Scheme trampoline is called on each EVERY-th turn, and starts the
  ;; handle on the shim's callback. EVERY is a positive C unsigned int.
  (define (uv-prepare-start-native handle-ptr stride-ptr every)
    (raw-prepare-arm handle-ptr stride-ptr every prepare-cb-entry)
    (raw-prepare-start handle-ptr shim-prepare-cb-entry))

  ;; uv_is_active: nonzero for a handle that is started. A start asks it,
  ;; since libuv's start of a started prepare handle changes nothing.
  (define uv-is-active-native
    (foreign-procedure "uv_is_active" (uptr) int))

  ;; uv-async-init-native : uptr uptr -> exact-integer
  (define (uv-async-init-native loop-ptr handle-ptr)
    (raw-async-init loop-ptr handle-ptr async-cb-entry))

  ;; version-supported? : exact-integer -> boolean
  (define (version-supported? v)
    (let ((lo (car uv-supported-version-range))
          (hi (cdr uv-supported-version-range)))
      (and (>= v lo) (<= v hi))))

  ;; version-compatible? : exact-integer exact-integer -> boolean
  ;; Both versions must be in range; patch-level equality is not required.
  (define (version-compatible? compiled runtime)
    (and (version-supported? compiled)
         (version-supported? runtime)))

  ;; check-version-compatible! : exact-integer exact-integer -> exact-integer
  (define (check-version-compatible! compiled runtime)
    (if (version-compatible? compiled runtime)
        runtime
        (raise (make-uv-version-incompatible compiled runtime))))

  ;; lookup-constant : string -> (or exact-integer #f)
  ;; Size the out-parameter as C long rather than assuming pointer width. A
  ;; name holding a NUL names no constant, where the shim would read only
  ;; up to the NUL (tests/test-native.sps).
  (define (lookup-constant name)
    (let ((bytes (string->utf8 (string-append name "\x0;"))))
      (and (c-string? bytes)
           (let* ((out (foreign-alloc (foreign-sizeof 'long)))
                  (found (guard (e (#t (foreign-free out) (raise e)))
                           (raw-constant bytes out)))
                  (value (if (zero? found) #f (foreign-ref 'long out 0))))
             (foreign-free out)
             value))))

  (define (errno-name-at i) (c-string->string (raw-errno-name i)))

  ;; Initialization is process-global and serialized in Scheme for portability.
  (define init-mutex (make-mutex))
  (define initialized? #f)
  (define init-count 0)

  (define (native-initialized?) initialized?)

  (define (native-init-count) init-count)

  ;; validate-uv-buf-layout! : -> unspecified
  ;; Compare the Scheme ftype with independently compiled size, offsets, and
  ;; field widths before any handle can exist, raising &uv-shim-unavailable
  ;; on a mismatch.
  (define (validate-uv-buf-layout!)
    (let* ((layout     (uv-buf-ftype-layout))
           (size       (list-ref layout 0))
           (base-off   (list-ref layout 1))
           (base-width (list-ref layout 2))
           (len-off    (list-ref layout 3))
           (len-width  (list-ref layout 4)))
      (unless (and (= size (sizeof-uv-buf-t))
                   (= base-off (offsetof-uv-buf-t-base))
                   (= len-off (offsetof-uv-buf-t-len))
                   (= (+ base-off base-width) len-off)
                   (= (+ len-off len-width) size))
        (raise (make-uv-shim-unavailable resolved-shim-path)))))

  ;; ensure-native-loaded! : -> unspecified
  ;; Idempotently validate versions, constants, and uv_buf_t layout.
  ;;
  ;; The lock is held only with interrupts disabled. with-mutex releases it
  ;; in a dynamic-wind exit, after the winder is gone, where an engine could
  ;; expire: every constructor starts here, and a constructor dropped in
  ;; that exit would leave the lock held for good, so another thread's next
  ;; constructor would wait on it forever (tests/test-constructors.sps).
  ;; Disabled, no engine expires and no collection stops the thread between
  ;; the take and the release, so a thread that waits on the lock, waiting
  ;; with interrupts disabled too, waits only for a holder that is running.
  ;; A raise inside, from a refused library, unwinds both forms.
  (define (ensure-native-loaded!)
    (with-interrupts-disabled
     (with-mutex init-mutex
       (unless initialized?
         (check-version-compatible! (shim-compiled-version) (uv-version))
         (constants-init! lookup-constant raw-errno-count
                          errno-name-at raw-errno-value)
         (validate-uv-buf-layout!)
         (set! init-count (+ init-count 1))
         (set! initialized? #t))))))
