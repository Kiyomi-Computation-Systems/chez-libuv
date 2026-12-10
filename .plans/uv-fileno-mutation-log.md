# `uv-fileno`: evidence and mutation log

2026-12-10. `uv-fileno` binds libuv's `uv_fileno` for chez-http-server's
issue #263, which needs a listener's descriptor to probe the socket itself
when libuv's `uv__server_io` stops reporting accept errors. The verb is in
`src/libuv/handle.sls`; its rows are `tests/test-fileno.sps`, three rows of
`tests/test-native.sps`, and the sweeps of `tests/test-handle-steps.sps` and
`tests/test-owner-refusal.sps`, which list it.

## Decisions

- **Any handle, no kind gate.** libuv answers `UV_EINVAL` for a kind with no
  descriptor, and that reaches the caller as `&uv-errno-error`. The
  library's kinds with a descriptor are tcp and pipe today; a gate here
  would need changing with every new kind.
- **The width comes from the C compiler.** The shim's constant table gains
  `SIZEOF_UV_OS_FD_T`, and `c-descriptor-ref` reads the cell as an `int`
  when the width is an int's (Unix), and as a `uptr` when it is a
  pointer's (64-bit Windows, where `uv_os_fd_t` is a `HANDLE`). Nothing in
  Scheme asks which system it is on. On a 32-bit Windows the two widths
  are equal and the `int` read wins; the project supports amd64 and arm64
  only.
- **The constant is in the eager snapshot**, as every other size is. A shim
  built from older sources is refused at load with
  `&uv-constant-unavailable` naming it.
- **One step**, as the scratch verbs are: owner and open checks, the cell,
  the native call, the read and the free.

## Red first

Before the export existed, `tests/test-fileno.sps` died with `attempt to
reference unbound identifier uv-fileno`. `tests/test-seed-gates.sps`'s rule
4 then failed by name ("rule 4 reads exactly the suites that call an
address or DNS verb") until the new suite was listed.

`tests/test-tcp.sps` had a raw binding of its own named `uv-fileno` for its
`recv(MSG_PEEK)` look; it is now `raw-fileno`, since the suite imports
`(libuv handle)` whole.

## Mutants

Each was made on the host in a copy outside the repository, marked, the
marker counted, and run in the copy's own Guix container (Chez 10.4.1,
libuv 1.52.1, x86-64 Linux). The copy's unmutated baseline matched the
repository's counts: test-fileno 13, test-native 339, test-handle-steps 29,
test-owner-refusal 6, test-source-rules 84.

| Mutant | Fails by name |
|---|---|
| the step answers libuv's status, not the cell | test-fileno: both "descriptor is the socket bound to its port" rows (`descriptor 0 is-bound-to (getsockname -1)`), and "the two listeners' differ" |
| `uv-fileno-native` bound to another entry (`uv_recv_buffer_size`) | test-fileno: the same three (`descriptor 131072`), and the timer row (`ENOTSUP`) |
| int width read as `unsigned-8` | test-native: "c-descriptor-ref reads an int's width signed…" (`255`) |
| int width read unsigned | the same row (`4294967295`) |
| pointer width read as `int` | the same row (`-1 7 -1 7`) |
| pointer width read signed (`iptr`) | the same row (`-1` for all ones) |
| an unknown width read as an int | test-native: "c-descriptor-ref answers, without raising or reading…" |
| the address check narrowed to `(eqv? addr 0)` | the same row (`invalid address cell` raised) |
| the shim's constant is `sizeof(char)` | test-native: "uv_os_fd_t is as wide as an int or as a pointer"; test-fileno: four rows (`descriptor-width-unsupported`) |
| no entry check | test-fileno: "anything but a handle is refused by name"; test-source-rules rule 13 |
| the step takes `open-handle-ptr` (no owner check) | test-handle-steps: "a handle verb whose loop changes hands is refused"; test-source-rules rule 8 |
| the step takes `handle-ptr` (no check) | test-handle-steps: the reuse, handoff and close rows; test-source-rules rule 8 |
| no state check at entry or in the step | test-fileno: "a closing handle…" (`EBADF`, libuv's own answer) and "a closed handle…" (invalid memory reference); test-owner-refusal; rules 8 and 9 |
| the cell never freed | test-fileno: "every counter is zero after teardown" (`block . 9`); test-handle-steps: reuse, handoff and drop rows |
| the cell freed only on success | test-fileno: the counter row (`block . 3`); test-handle-steps: "the descriptor query of a client with no socket is refused by libuv, its cell freed" |
| a socket-kind gate added (`require-socket-handle`) | test-fileno: "a timer has no descriptor: libuv's EINVAL" (`not-a-socket-handle`) |
| the refusal names another verb | test-fileno: the three errno rows; test-owner-refusal: the hand-back row |
| the step's body run with interrupts enabled | test-handle-steps: reuse, handoff, drop and close rows (a drop at fuel 16–23 left a block) |

The shim was rebuilt for every mutant: the first run of the wrong-entry
mutant came after the constant mutant, the copy's reset had put the shim's
source back with its old mtime, and make kept the mutated shim. The reset
now touches the source.

## Uncovered

- **The entry check's state test is equivalent to the step's.** With
  `require-open-handle` replaced by `require-handle`, every suite passed:
  the step's `owned-handle-ptr` answers the same `'not-open` and the same
  owner mismatch, and `step-refusal` raises the same conditions. The entry
  check stays, as every verb has it (rule 13 reads it), and the step's
  check is the one the rows hold.
- **Windows.** No row runs there: the suites and the shim's includes are
  Unix-only today. What holds the Windows read is the `c-descriptor-ref`
  row at pointer width, on a cell written by hand.
- **`'no-memory`**, the cell's allocation refused, has no row here, as for
  the scratch verbs.
