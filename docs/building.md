# Building and testing

This page is for people who work on chez-libuv itself. It describes how to
build the library from source, run its test gates, and build this
documentation. To *use* the library, you need only
[Installing](installing.md).

`make help` lists every target.

## What make build does

`make build` compiles the C shim and writes
`src/libuv/private/config.sls`. That file contains:

- the shim's absolute path;
- the absolute paths of the libuv libraries to load before the shim;
- the range of libuv versions that the binding accepts.

Keep these facts in mind:

- `config.sls` is **generated and gitignored**. In a new clone, you must run
  `make build` before `(import (libuv))` can work.
- **Run `make build` again after every upgrade.** The shim's exports change
  between releases. A shim built from older sources makes the import fail
  with `&uv-shim-unavailable`.
- `config.sls` is built for each machine. Therefore no source-only
  distribution can work without this step, and this includes an Akku package.

## Where libuv comes from

The version floor is **libuv 1.48.0**. That is the version of libuv in Ubuntu
24.04 LTS, which CI tests against. `make build` derives from the floor the
version range that it writes into `config.sls`. libuv keeps its binary
interface stable across 1.x, so the check is a range check, not an equality
test. If the runtime libuv is outside the range, the first call that needs libuv
raises `&uv-version-incompatible`, and the binding does not run.

The libuv that you get depends on whether
`pkg-config --atleast-version=1.48.0 libuv` succeeds:

- **The command succeeds** (for example after `brew install libuv` on macOS,
  or with `libuv1-dev` on Ubuntu 24.04 or 26.04). The shim is compiled against
  that installed libuv. Nothing under `vendor/` is changed.
- **The command fails**, because no system libuv is installed, or because the
  installed libuv is older than the floor (Debian 12's libuv is 1.44.2). In
  this case the same `make build`:
  1. runs `git submodule update --init --recursive`;
  2. builds the pinned `vendor/libuv` submodule with CMake, as a shared
     library only;
  3. links the shim against that library.

You can also choose the vendored path when a system libuv is present. CI's
vendored job does this:

```sh
make HAVE_PKG=no build
```

To see which path is active, and what it produced:

```sh
make deps-info
```

## Running from the checkout

Chez finds the library through `CHEZSCHEMELIBDIRS`, which must include
`src`:

```sh
CHEZSCHEMELIBDIRS=src chez --program your-script.sps
```

The Chez must be threaded. Threaded is Chez's default build. The binding uses
Chez's thread system, and a Chez configured with `--nothreads` has no thread
system. On such a Chez the import stops before it loads anything, and prints
the message shown in [Installing](installing.md#when-the-import-fails).

For a REPL:

```sh
make dev
```

This command runs `build` and `deps` first. Then it starts a REPL with
`CHEZSCHEMELIBDIRS=src:tests:build/scheme-libs`. `deps` puts `chez-srfi`
into `build/scheme-libs` for the test suites. `(libuv)` itself does not need
`chez-srfi`.

## The shim override

`CHEZ_LIBUV_SHIM` overrides the shim's path. The binding reads this variable
once, when the library loads. The binding checks the path and never searches
for the shim:

- If the variable is set, it must be an absolute path to an existing regular
  file. Otherwise the binding immediately raises `&uv-shim-unavailable`.
- If the variable is not set, the binding uses the path in `config.sls`. That
  file must exist.

The binding does not search `PATH`, does not use the default path when the
variable is wrong, and never uses the working directory.
[Installing](installing.md#choosing-the-shim) shows an example of the failure.

## Release builds

`make build` links a **dev** shim. A dev shim:

- is compiled with `-O0 -g`;
- is compiled with `-DCHEZ_LIBUV_DEBUG_COUNTERS` defined. With this
  definition, the allocation counters that the test suites check report real
  numbers;
- contains a test hook, the *pool hold*. The pool hold is a threadpool item
  that `tests/test-dns.sps` queues to keep the pool's worker busy until the
  suite releases it.

A release build turns all of these off:

```sh
make prod
```

This command cleans, and links the shim again at `-O2`, without the counters
and without the pool hold. Then it runs `make check-prod`, which checks by
behaviour that the shim really is the release shim. `tests/check-prod.sps`
makes a loop and a bound TCP handle. The check passes only if both of these
statements are true:

- every counter reads zero while the loop and the handle are alive;
- the shim exports none of the pool hold's entry points.

The Makefile's `relink-guard` compares the shim with the flavour that you ask
for and with the libuv path. If either one no longer matches what the shim was
linked as, `relink-guard` deletes the shim. As a result, `make test` after
`make prod` builds a dev shim again, and does not run the counter suites
against an `-O2` shim. The guard deletes the shim because it cannot trust the
times of the stamp files: Apple's make 3.81 compares times only to the whole
second. The comments in the Makefile give the full reasoning.

## The test gates

### The test suites

```sh
make test
```

This command runs every `tests/test-*.sps` suite, and fails if any suite
fails. The command continues after a failure, so one broken suite cannot hide
the others. The root-only and threading-stress suites have their own targets
(see `make help`).

### Purity

```sh
make check-purity
```

This command runs the suites that must have **no** native dependency. It sets
`CHEZ_LIBUV_SHIM` to a path that does not exist. If anything that such a suite
imports reaches the shim, the suite fails at import time, before a single
assertion runs.

### Pins

```sh
make check-pins
```

This command fails if:

- the `chez-srfi` submodule and `Akku.lock` specify different commits;
- the vendored libuv is outside the supported range;
- `README.org` no longer states the version floor;
- `Akku.manifest` and `CHANGELOG.md` disagree about the current version.

### The memory gate

```sh
make test-memory
```

This command runs the suites again. On Linux it runs them under Valgrind. On
macOS it runs them with AddressSanitizer (ASan) preloaded.

> ⚠️ **Only the Linux run can support a claim about leaks.** LeakSanitizer
> does not exist on macOS/ARM64, so the macOS run gives no information at all
> about leaks.

The macOS run also detects fewer other defects than you might expect. Chez's
generated code is not instrumented, so ASan checks only what passes through
libc and the allocator:

- an overrun inside `memcpy` or `memset`, which includes the C shim's bulk
  copies;
- a double `free` or an invalid `free`.

ASan does not detect a Scheme `foreign-set!` one byte past a block, or a
`foreign-ref` of freed memory. Valgrind detects both.

The Linux run sets `UV_USE_IO_URING=0`. Some CI kernels reject `io_uring`
setup calls that Valgrind's syscall emulation does not model. This causes
failures that have nothing to do with this binding. That setting is for the
Valgrind run only. `io_uring` stays on for `make test`.

> ⚠️ If you develop on macOS, the leak gate that you need most is the one that
> you cannot run. A leak passes every macOS run unless a suite's own
> assertions happen to detect it. There is therefore no local signal for that
> kind of defect, and CI is the first place that detects it.

### Proving the memory gate can fail

```sh
make check-memory-gate
```

This command proves that the memory gate can still fail. It plants real
defects (`tests/memory-gate-sabotage.sps`) and runs `make test-memory` on each
defect. It passes only if the gate fails **and** the log contains the tool's
own report of that defect.

- **On Linux** there are four defects:
  - a one-byte overrun by a Scheme store;
  - the same overrun by `memset`;
  - the same overrun by the binding's own bulk copy (`copy-in!`, which is one
    `memcpy` in the C shim);
  - a definite leak.
- **On macOS** only the `memset` and `copy-in!` overruns apply, because ASan
  cannot detect the others.
- The `copy-in!` report must also contain the name of the shim function that
  made the overrun.
- On Linux the command also plants a block that only a pointer into the
  block's middle reaches. Valgrind counts such a block as "possibly lost". The
  gate may pass on that block, but it must never fail on that block without
  printing the block's loss record.

CI and `make test-memory-docker` run this command before the memory gate. Run
it yourself after you change either `test-memory` recipe. On macOS, also run
it after you change the shim's copies. Only the macOS run can stop detecting
overruns in those copies, and this happens if the copies no longer go through
libc.

> ⚠️ Either run can pass and check nothing. If the command that Valgrind
> receives is `timeout(1)`, Valgrind checks `timeout`, not Chez. If an ASan
> preload is passed through `sh -c`, the preload is lost before it reaches
> Chez. This target detects these problems.

### The memory gate in Docker

```sh
make test-memory-docker
```

This command does the Linux Valgrind run in a container that reproduces
CI's toolchain: Debian, Valgrind, and Chez built from the same release
tarball that CI pins. The first run builds Chez and takes several minutes.
After that the image is cached by version, and only the suites run.

The command handles two details for you. Both details cause problems if you
build such a container by hand:

- **The repository is mounted read-only and copied inside**, so a Linux
  `make build` cannot overwrite your macOS `build/` or the generated
  `config.sls`.
- **The container runs Chez as `scheme`**, not through a `chez` symlink. Chez
  finds its boot files by `argv[0]`, so a symlink with another name aborts in
  `find_boot` before it runs a line. Under Valgrind, the aborted boot appears
  as a "definitely lost" of about 12 KB. That leak report has nothing to do
  with your code.

Set `DOCKER=` to use another CLI (`podman` works). The command reads the Chez
version from `.github/workflows/ci.yml`, so the version cannot differ from
CI's version.

The command runs the **vendored** libuv as an **unprivileged** user, because
CI's Valgrind step does the same. Both choices change the result:

- Through `pkg-config` you would test Debian's libuv, not the pinned libuv.
  Two `test-lifecycle` rows check the order in which libuv runs a close and a
  timer. With Debian's libuv, those rows fail on a clean tree.
- As root, the `test-process.sps` row whose name starts "uid as non-root is
  refused at spawn" has the opposite result. The cleanup of the
  spawn-options block runs only on the failure path, so the block is reported
  as a 131-byte definite leak. The environment causes that report, but the
  report looks exactly like a defect in the binding.

### Reading leak summaries

**Expect more leak summaries than suites, and expect some of them to be
non-zero.**

- Each suite's own process prints one leak summary.
- Every forked child that exits under Valgrind without reaching `exec` also
  prints one. `test-process.sps` creates such children on purpose, in the rows
  that test spawn failures.
- Each such child reports that row's spawn-options block as lost. The parent
  holds the block while `uv_spawn` forks, and frees the block as soon as
  `uv_spawn` returns. The child, however, exits inside `uv_spawn`. On arm64
  the block is shown as definitely lost. CI's x86_64 runner has shown it at
  zero.

None of these reports is a leak in this binding. If you plant a block that the
parent holds for the whole suite, every such child reports that block as well.
The parent still reports zero. None of these reports makes the run fail
either. libuv discards the exit status of a child whose `exec` failed, and
only the status of the suite's own process counts.

> ⚠️ **Read the exit status, not the printed output.**

### Hung suites

`make test` and `make test-memory` limit the time of each suite separately. If
a suite hangs, instead of failing an assertion, the target prints:

```
HUNG: tests/test-tcp.sps exceeded 300s and was killed (not a failing assertion)
```

- Under `make test`, the run **continues** to the remaining suites.
- `make test-memory` stops at its first failing suite, whether that suite hung
  or not. There the time limit applies to Valgrind itself, so a hung suite is
  killed together with the Valgrind process that runs it.
- Change the time limits with `SUITE_TIMEOUT=` (default 300 s) and
  `MEMORY_SUITE_TIMEOUT=` (default 900 s, because Valgrind is far slower).

The time limit needs `timeout(1)` from GNU coreutils, which **macOS does not
include**. Homebrew installs it as `timeout`, or as `gtimeout` when coreutils
is installed with prefixed names. If neither command exists, the target prints
a note and runs the suites without a time limit. The results are the same, but
there is no HUNG message.

### Non-threaded Chez

```sh
make check-nothreads-docker
```

This command builds Chez with `--nothreads` in a container, and imports each
public library there. chez-libuv's own check for a threaded Chez must stop
every import. The first error printed must be the message of that check. It
must not be the bare `missing import for make-mutex`, which a non-threaded
Chez raises at the first thread primitive that it reaches.

- The message appears first only when `(libuv private require-threaded)` is
  imported before every `(chezscheme)` import. `make test` checks that order
  (`tests/test-require-threaded.sps`).
- The same suite expands the source of the threaded check with `(threaded?)`
  returning `#f`. If the check no longer stops the import, the default gate
  fails too.
- This target is the only one that runs a real non-threaded Chez, so run it
  after you change either the order or the check.

Like `make test-memory-docker`, this target is not part of the default gate.
The first run builds Chez and takes a few minutes. After that the image is
cached by version. The target mounts only `src/`, so it needs no build and
runs from any checkout. Root copies the mounted files inside the container,
and an unprivileged user checks the copy. The checkout's owner and permissions
therefore do not matter.

### Running as root

```sh
sudo make test-root
```

This command runs only the root-only suite. That suite checks the `uid` and
`gid` spawn options ([Processes](processes.md#running-as-another-user)). The
suite is not part of `make test` or `make test-memory`. If the suite does not
run as root, it stops with a clear message. CI runs the suite as a separate
step. Run `make build deps` as an unprivileged user first, because this target
never builds anything as root.

### How the tests are held

Every assertion in these suites has been seen to fail. When a mutation breaks
the decision that an assertion guards, that assertion fails *by name*. Where
nothing could detect a mutation, the gap is written down and not left
unmentioned. [CONTRIBUTING.md](../CONTRIBUTING.md) describes the
discipline.

## On a machine with Guix

A machine managed by [Guix](https://guix.gnu.org) can build and test without
installing anything on the machine itself.

1. Fetch the submodules once, outside the container, because this step clones
   from the network:

   ```sh
   git submodule update --init --recursive
   ```

2. Run any target through the pinned container:

   ```sh
   scripts/guix-env make test
   scripts/guix-env make test-memory
   scripts/guix-env            # an interactive shell
   ```

`scripts/guix-env` runs `guix time-machine` at the Guix commit in
`channels.scm`, with the toolchain in `manifest.scm`. The container has:

- **Chez Scheme 10.4.1**, this project's floor. The pinned Guix packages
  10.4.0, so the first run builds Chez from source, in about two minutes.
  Later runs start in about 3 s.
- **libuv 1.52.1** through `pkg-config`. `make HAVE_PKG=no …` builds the
  vendored libuv with the container's `cmake`.
- gcc, Valgrind, git, make and the usual shell tools.

The container shares the checkout and nothing else from your home directory.
The container has no network except loopback. Its git can read the repository
but has no identity or credentials, so commit, fetch and push outside the
container. The container exports `CHEZ` and `CC`, so you do not need `CHEZ=`.

On such a machine, outside the container, `make build` and every target that
builds check for missing tools first. If a tool is missing, the target stops
before it builds anything, and tells you to use the container:

```
make build: cmake not found.
On this Guix host, run it in the project's container: scripts/guix-env make build
```

```sh
make check-guix
```

This command tests the launcher outside the container. Then it checks these
things from inside the container:

- the pinned tools;
- Chez and libuv at their floors;
- the isolation;
- the loopback-only network;
- finally, `make test`.

`sudo make test-root` and the Docker targets cannot run in the container. On a
machine with Guix, neither needs to. There,
`scripts/guix-env make HAVE_PKG=no test-memory` is CI's Valgrind run itself.

## The docs site

The pages in `docs/` are also published as a website. chez-cmark-gfm renders
the website.

1. **Get chez-cmark-gfm:**

   ```sh
   make site-deps
   ```

   chez-cmark-gfm is a development dependency, pinned in `Akku.lock`. If an
   `akku install` tree is present, `make site-deps` uses that tree. Otherwise
   `make site-deps` downloads the archive that the lock specifies, and checks
   the archive's sha256 before using it.

2. **Build the site:**

   ```sh
   make site
   ```

   This command writes the site to `build/site/`.

3. **Check the site:**

   ```sh
   make check-site
   make check-reference
   ```

chez-cmark-gfm loads the system's `cmark-gfm` C library, so that library
must be installed.

Two more checks run outside the container:

- `make check-site-deps` tests the archive download offline. It tests that the
  sha256 is checked, that a second run needs no network, and that a failed
  unpack does not change the old tree.
- `make check-akku` installs this package into temporary Akku projects. It
  uses both of the [routes](installing.md#running-the-hook) that run the
  package's install hook:
  - a lock entry that contains the scripts of `Akku.manifest`, in the form
    that the Akku index writes;
  - a project whose own manifest runs `scripts/akku-install`.

  Each install must produce exactly the libraries in `src/` plus `config.sls`.
  A program that uses only those libraries must load a release shim from that
  project's `.akku/ffi`, fire a timer and report libuv's version.

  The other rows of `make check-akku` check what the hook does in these other
  cases:
  - a reinstall;
  - a reinstall whose compiler fails. Under Akku 1.1.1, the previous install
    must still work;
  - a first install where no libuv can be found. Its `config.sls` raises an
    error that contains the reason and the path of the hook's log;
  - a second project, and a reinstall, from the same directory as that first
    install. Both replace the hook's own `config.sls`;
  - a reinstall from that directory with no `make`, which must leave no
    earlier `config.sls` there;
  - chez-libuv's own checkout, where the hook does nothing;
  - a built checkout used as a directory dependency, which the hook does not
    change;
  - a compiler that prints warnings and is specified by a relative `CC`. The
    warnings must not make the build fail;
  - a project path that make cannot use;
  - no compiler;
  - a source directory that the hook cannot write to (this row is skipped as
    root);
  - the hook interrupted while it builds, which must leave no build
    directory.

  On macOS, the install name of the shim must be the shim's own path. The
  check does not start if the hook would not accept the path in `TMPDIR`, or
  if Akku prints no version.

  Akku 1.1.0 and 1.1.1 differ in some cases: a failing hook stops the install
  under Akku 1.1.1. In those cases, each row expects the behaviour of the Akku
  that runs it. `.akkuignore` keeps the site generator, `build/` and `vendor/`
  out of the installed libraries.

  The check needs `akku`, a Chez, a C compiler, and a libuv at the floor that
  pkg-config can find. On a machine with Guix, use the repository's pinned
  toolchain, because Guix's own `libuv` is below the floor. Add Akku, and add
  `gzip`, which the check uses to make archives:

  ```sh
  guix time-machine -C channels.scm -- shell --pure -m manifest.scm akku gzip -- make check-akku CHEZ=scheme
  ```
- `make akku-facts` prints what the install hook reads from the Makefile:
  - whether pkg-config finds a suitable libuv;
  - the libuv floor;
  - the shared-library suffix;
  - the exports of `config.sls`;
  - the libuv paths that `config.sls` will contain.

## Read next

- [Installing](installing.md): using the library from your own project.
- [Processes and pipes](processes.md): the spawn options that the root suite
  tests.
- [CONTRIBUTING.md](../CONTRIBUTING.md): the test discipline.
