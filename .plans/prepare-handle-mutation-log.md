# Prepare handles: evidence, cost and mutation log

2026-12-10. `(libuv prepare)` binds libuv's `uv_prepare_t` for
chez-http-server's issue #263: its shell keeps one prepare handle per
listening shell, counts loop turns in the callback, and polls the
listener's descriptor (`uv-fileno`) when turns run hot with nothing
accepted. Rows: `tests/test-prepare.sps`, and the lists of
`tests/test-handle-steps.sps`, `tests/test-owner-refusal.sps`,
`tests/test-constructors.sps`, `tests/test-constructor-owner.sps`,
`tests/test-lifecycle.sps`, `tests/test-callback-alloc.sps`,
`tests/test-native.sps`, `tests/test-loop.sps`, `tests/test-loop-threads.sps`,
`tests/test-source-rules.sps` and `tests/first-call-child.sps`.

## Decisions

- **Shaped like the signal handle**, the nearest kind: a record with one
  callback field, a constructor through `construct-handle`, a start that
  is one step and stores the callback once libuv has started, a stop
  through `handle-call!`, a dispatcher installed from the module's body,
  and a fourteenth locked trampoline and slot (`prepare`).
- **A start on a started handle keeps the first callback.** libuv's
  `uv_prepare_start` answers 0 for an active handle and changes nothing.
  The step asks `uv_is_active` and stores the callback only when it
  started the handle. A stop of a stopped handle is libuv's own no-op.
- **The callback receives the handle**, as a timer's does.
- **No `uv_ref`/`uv_unref`.** The library binds neither, for any handle.
  Not added here: the consumer stops the handle instead.
- **No check or idle handles.** The three share libuv's `loop-watcher.c`,
  but each would need its own trampoline type, slot, counter and rows.

## What one call costs

Chez 10.4.1, libuv 1.52.1, x86-64 Linux, the dev shim.

- **Bytes.** `tests/test-callback-alloc.sps` meters one delivery through
  the installed slot at 320 B, and a `uv-run` `'nowait` that delivers one
  at 400 B (the run itself is 16 B): what a timer's firing costs, to the
  byte. 256 B of it is the seam's `guard`, which every callback type
  pays; the dispatcher and the record add nothing.
- **Time and bytes over a million turns**
  (`.plans/prepare-cost-probe.sps`): a loop driven by an async handle
  that sends to itself from its own wake, with and without a started
  prepare handle whose callback bumps a counter. Three runs each:

  | | ns/turn | B/turn |
  |---|---|---|
  | async only | 737, 742, 729 | 498, 449, 449 |
  | with prepare | 964, 970, 961 | 898, 898, 898 |
  | one prepare call | 227, 228, 233 | 400, 449, 449 |

  The callback ran 1,000,000 times for 1,000,000 wakes in every run. The
  means carry the occasional 64 KiB stack segment the callback suite's
  header describes, which the fewest-bytes meter leaves out.

**The request asked for no allocation per call in the binding. That is
not met, and cannot be with this seam.** Of the 320 B at the slot, a
guard of the seam's shape is 256 B (the callback suite measures one);
the other 64 B at the slot, and the 64 B the crossing from libuv adds,
were not broken down further. Every callback type pays them, and
test-callback-alloc holds each. Containing a
raise needs an escape, and the seam's header records why a one-shot
continuation was rejected for it (about 4 KB a callback once the user's
callback captures a continuation of its own). What the prepare path adds
of its own is nothing. Routes to a turn count that allocates nothing a
turn would be a counter kept in C (libuv's `uv_metrics_info` has
`loop_count`), which is out of this change's scope and the owner's call.

## Red first

`tests/test-prepare.sps` was written before `src/libuv/prepare.sls`
existed and could not import. Once the handle existed, the suites named
what else it owed, each by a row failing by name:

- test-native: "live-counts reports all fourteen allocation classes",
  "dispatcher-names names the thirteen callback types…";
- test-callback-alloc: "seed: the arity table names every dispatcher
  slot";
- test-source-rules: rule 9 (`unswept (make-uv-prepare uv-prepare-start!
  uv-prepare-stop!)`), the shim's statics (`unlisted (live_prepare)`),
  rule 13 and rule 14 (`uv-handle-size 1 make-uv-prepare`);
- `make check-reference`: `missing-modules=((libuv prepare))`.

## Mutants

Made on the host in a copy outside the repository, marked and counted,
and run in the copy's Guix container. Baseline in the copy: test-prepare
31, test-native 345, test-handle-steps 29, test-owner-refusal 6,
test-source-rules 84, test-callback-alloc 36, test-lifecycle 73,
test-constructors 17.

| Mutant | Fails by name |
|---|---|
| the dispatcher calls a handle in any state | test-prepare: "a closing handle is refused, and a delivery to it calls nothing" (6 calls for 5) |
| the dispatcher passes the pointer, not the handle | "started, seven turns… with the handle"; "a callback that closes its handle…" |
| a start always stores its callback | "a start on a started handle returns and keeps the first callback" and four after it |
| a start never stores it | "started, seven turns…" (0 calls) and the rows after |
| a start stores but never calls libuv | the same rows |
| the active test inverted | the same rows |
| a stop that never calls libuv | "after a stop, five turns call nothing more"; "a started prepare handle keeps its loop alive, and a stopped one does not" |
| no callback check | "a callback that is not a procedure is refused by name…" |
| no kind check | "another kind of handle is refused by name" (the stop faulted on a timer) |
| no entry check on the start | "another kind…", "anything but a handle…"; rule 13; test-first-call |
| libuv's idle handle bound in its place | "a loop waiting 60 ms on a timer blocks…" (4,096 turns, timer never reached) |
| libuv's check handle bound in its place | "the callback runs before its turn's I/O callbacks" (`wake prepare`) |
| the trampoline calls the timer slot | "started, seven turns…" (0 calls) |
| `uv-prepare?` tests another kind | "a prepare handle is an open handle of its own kind"; "uv-prepare? answers for other handles…" |
| the start's body with interrupts enabled | test-handle-steps: reuse, handoff and close rows |
| the start's step takes `open-handle-ptr` | test-source-rules rule 8 |
| no free count | test-prepare's counter row (`prepare . 7`); four test-lifecycle rows |
| the constructor counts a timer | "the debug counter counts the handle"; five test-lifecycle rows |
| `UV_PREPARE` answers `UV_TIMER` | test-native: "UV_PREPARE is snapshotted and distinct…" |
| the shim's new-count bumps `live_async` | test-native: three "counter prepare" rows |

The check-handle mutant first survived all 29 rows: a check callback
also runs once a turn. The before-the-poll row was added for it, and
then failed on it.

## Uncovered

- **A start that stores its callback when libuv refuses the start.**
  `uv_prepare_start` fails only for a NULL callback, and the binding
  always passes its trampoline, so no row can make it fail.
- **The owner check inside the start's step, by a sweep.** The handoff
  sweep expires the engine at fuels 1–9, before the entry check, and at
  10 the verb runs whole: no trap check lies between the entry check and
  the step. Rule 8 holds the step to `owned-handle-ptr` from the source.
- **Windows**: no row runs there.
