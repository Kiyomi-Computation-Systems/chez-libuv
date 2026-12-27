# Installing

chez-libuv is a set of R6RS libraries plus a small C library, the *shim*. The
shim is the layer between Chez Scheme and libuv. You build the shim once on
each machine with `make build`. Then you put the checkout's `src` directory on
Chez's library path and import `(libuv)`.

chez-libuv runs on macOS and Linux. Windows is not supported yet.

## What you need

- **Chez Scheme 10.4.1 or newer, threaded.** Threaded is Chez's default
  build: any Chez that was not configured with `--nothreads` is threaded. On a
  non-threaded Chez the import fails, with a message that states the reason.
- **libuv 1.48.0 or newer, in the 1.x series**, installed where
  `pkg-config` can find it: `brew install libuv` on macOS, `libuv1-dev` on
  Ubuntu 24.04. If you have no libuv, or your libuv is older, the build uses a
  copy of libuv that is pinned in the repository. Building that copy needs
  `cmake`.
- **A C compiler and `make`.**

The examples on this page run Chez as `chez`. On your machine the program may
be called `scheme`. Use the name that your installation uses.

## Build it

1. Clone the repository with its submodules:

   ```sh
   git clone --recursive https://github.com/Kiyomi-Computation-Systems/chez-libuv.git
   cd chez-libuv
   ```

2. Build the shim:

   ```sh
   make build
   ```

3. Check that the library works. Save this program as `hello.sps`:

   ```scheme
   (import (rnrs) (libuv))

   (define loop (make-uv-loop))
   (define timer (make-uv-timer loop))
   (uv-timer-start! timer
                    (lambda (t)
                      (display (string-append "libuv " (uv-version) " says hello\n"))
                      (uv-close! t))
                    0 0)
   (uv-run loop 'default)
   (uv-loop-teardown! loop)
   ```

   Run the program with `src` on the library path:

   ```sh
   CHEZSCHEMELIBDIRS=src chez --program hello.sps
   ```

   The program prints the version of the libuv that it loaded, such as:

   ```
   libuv 1.52.1 says hello
   ```

`make help` lists every other target. `make dev` builds the shim and starts a
REPL with everything on the library path.

## What make build leaves behind

`make build` does two things:

1. It compiles the shim into `build/`.
2. It writes `src/libuv/private/config.sls`. For **this machine**, that file
   records:
   - the shim's absolute path;
   - the absolute paths of the libuv libraries to load before the shim;
   - the range of libuv versions that the binding accepts.

`config.sls` is generated and is not in the repository. For this reason, a new
clone cannot `(import (libuv))` until you have run `make build` in it.

Run `make build` again:

- **after every upgrade.** The shim changes between releases. A shim built
  from older sources makes the import fail with `&uv-shim-unavailable`.
- **after moving the checkout**, because `config.sls` contains absolute paths.

## Use it from your own project

Set `CHEZSCHEMELIBDIRS` to the absolute path of the checkout's `src`
directory, and import `(libuv)`. Your program can be in any directory.
`config.sls` contains the absolute path of the shim, so the directory that you
run the program in does not matter.

```sh
CHEZSCHEMELIBDIRS=/path/to/chez-libuv/src chez --program app.sps
```

`(libuv)` exports everything. Smaller libraries, such as `(libuv process)` or
`(libuv tcp)`, exist for smaller imports. The [API reference](reference.md)
lists them. The library imports nothing except `(rnrs)` and Chez itself, so
there is no other Scheme dependency to put on the library path.

## Choosing the shim

`CHEZ_LIBUV_SHIM` overrides the path that the shim is loaded from. The binding
reads this variable once, when the library loads. The shim's path is
configuration, so it belongs in the environment, not in your code.

The path is **checked, never searched**:

- **Not set:** the binding uses the path that `make build` recorded in
  `config.sls`. That file must exist.
- **Set:** the value must be an **absolute** path to a file that exists. The
  binding loads that exact file.
- **Any other value** (a relative path, a path that does not exist, a
  directory) immediately raises `&uv-shim-unavailable`. The binding does not
  use the default path instead, does not search any path, and never uses the
  current directory.

```sh
CHEZ_LIBUV_SHIM=build/lib/libchezlibuv.so CHEZSCHEMELIBDIRS=src chez --program hello.sps
```

This command fails because the path is relative:

```
Exception occurred with condition components:
  0. &uv-shim-unavailable: "build/lib/libchezlibuv.so"
```

## The version check

libuv keeps its binary interface stable across 1.x, so the binding accepts a
**range** of versions, not one exact version. The range starts at 1.48.0.

The first call that needs libuv, such as `make-uv-loop` or `uv-version`,
checks two versions: the libuv that the shim was compiled against, and the
libuv that is actually loaded. If either version is outside the range, that
call raises
[`&uv-version-incompatible`](reference.md#uv-version-incompatible-condition-type).
The binding does not run against a libuv that it was not built for.

- [`uv-version`](reference.md#uv-version-procedure) returns the loaded
  libuv's version as a string, such as `"1.52.1"`.
- [`uv-version-compatible?`](reference.md#uv-version-compatible-procedure)
  returns `#t` when both versions are in range. It runs the same check first.
  If either version is not in range, `uv-version-compatible?` raises
  `&uv-version-incompatible` and does not return `#f`.

## When the import fails

These failures happen while the library loads, before the first line of your
program runs. A `guard` in your program therefore cannot catch them. Each
failure prints a message and stops the program.

| You see | It means | Do this |
|:--|:--|:--|
| `&uv-shim-unavailable` | the shim is missing, unreadable, or built from older sources, or `CHEZ_LIBUV_SHIM` is not an absolute path to a file | run `make build`; check `CHEZ_LIBUV_SHIM` |
| `&uv-libuv-unavailable` | the libuv library recorded in `config.sls` could not be loaded | reinstall libuv, or run `make build` again |
| `chez-libuv needs a threaded Chez Scheme` | your Chez was built with `--nothreads` | use a threaded Chez |
| `library (libuv private config) not found` | the shim was never built: no `make build`, or [Akku's install hook](#akku) did not run or failed before it read the Makefile (its log, `.akku/ffi/chez-libuv-install.log`, says why) | run `make build`, or `akku install` and answer `y` |
| `Exception in chez-libuv: … The install hook's log is …` | [Akku's install hook](#akku) could not build the shim, for the reason it names | fix that, then run `akku install` again |

`&uv-shim-unavailable` has one more cause, which does not appear at import.
The first call that needs libuv also checks the shim's buffer layout. If the
layout does not match the binding, that call raises `&uv-shim-unavailable`,
and a `guard` can catch it.

On a non-threaded Chez, the full message is:

```
Exception in chez-libuv: chez-libuv needs a threaded Chez Scheme, and (threaded?) is #f in this one. Chez builds threaded unless configured with --nothreads (require-threaded-chez) at line …, char … of …/libuv/private/require-threaded.sls
```

The [Errors](errors.md#loading-and-versions) page has the full list of
loading conditions.

## Akku

A project can depend on chez-libuv through [Akku](https://akkuscm.org/). The
libraries alone cannot load, because the shim and `config.sls` are built for
each machine. For this reason chez-libuv has an **install hook**: a script
that `akku install` runs before it installs the libraries. The hook does in
your project what `make build` does in a checkout:

- It builds a release shim into `.akku/ffi/` (`libchezlibuv.dylib` on macOS,
  `libchezlibuv.so` on Linux).
- It writes a `config.sls` that contains the path of that shim. Akku installs
  this file with the other libraries.
- It logs every step to `.akku/ffi/chez-libuv-install.log`.

### What the hook needs

- **A C compiler.** The hook uses `CC` if you set it. Otherwise it uses the
  first of `cc`, `gcc` and `clang` on your `PATH`. Set `CC` to a command on
  your `PATH` or to an absolute path. A relative path starts from the
  directory that Akku runs the hook in. On the route described below, that is
  your project's directory. On the Akku index's route, it is the package's own
  directory (`.akku/src/chez-libuv`).
- **pkg-config, and libuv 1.48.0 or newer** where pkg-config can find it:
  `brew install libuv pkg-config` on macOS, `libuv1-dev` and `pkg-config` on
  Ubuntu. The hook does not build the copy of libuv that the repository pins,
  because an Akku install does not contain that copy.
- **`make`,** and macOS or Linux. On other systems the hook does not run.
- **A project path that make can use:** no spaces, and none of
  `$ : % ' " \`. The hook builds the shim into the project's `.akku/ffi`, and
  make cannot use a file path that contains those characters. In such a
  project, the hook stops and prints the reason.

### Running the hook

Akku copies a package's install scripts into your `Akku.lock` only when the
package comes from the Akku index. A project uses a direct dependency for a
package that is not in the index, and Akku copies no scripts for a direct
dependency. Therefore your own `Akku.manifest` specifies chez-libuv's git
repository and runs the hook. Add chez-libuv to the `depends` of your
`akku-package` form, and add the hook beside it:

```scheme
(depends ("chez-libuv"
          (version "X.Y.Z")
          (location (git "https://github.com/Kiyomi-Computation-Systems/chez-libuv.git"))
          (tag "vX.Y.Z")
          (revision "COMMIT")))
(scripts
  (cond-expand
    ((and pre-install (or darwin linux))
     (run "sh .akku/src/chez-libuv/scripts/akku-install"))))
```

`X.Y.Z` is the release that you want. `COMMIT` is the commit that the
release's tag points to. This command prints that commit before the tag's
name:

```sh
git ls-remote https://github.com/Kiyomi-Computation-Systems/chez-libuv.git 'refs/tags/vX.Y.Z^{}'
```

Akku requires a direct dependency to specify its commit. If the tag no longer
points to that commit, Akku does not install, and prints "Tag does not match
revision". After you add these lines, run `akku lock` and `akku install`.

For a `(location (directory D))` dependency, use D's path in place of
`.akku/src/chez-libuv`. `chez-libuv`'s own `Akku.manifest` contains the same
hook, and the index would copy the hook from there. If your `Akku.lock` ever
gets chez-libuv from the index, remove these lines. The lock's copy runs the
same hook, so with both copies the hook runs twice.

`akku install` asks before it runs a script that nobody has vetted:

```
Run these commands (y/N)?
```

Answer `y`. Akku may ask twice, before and after it installs. If you answer
no, or if there is no answer at all (a pipe that ends), Akku skips the hook,
and chez-libuv cannot load. Akku 1.1.1 and later also accept
`akku install --yes`.

Run `akku install` again after you upgrade libuv, and after you move the
project, because `config.sls` contains absolute paths. For example, the libuv that
the hook found can disappear in these ways:

- Homebrew's libuv path contains the libuv version
  (`/opt/homebrew/Cellar/libuv/1.52.1/lib`).
- Guix's `gc` can remove a libuv that no profile uses.

A `.akku` directory works only on the machine that built it.

### When the hook fails

Akku 1.1.1 and later stop `akku install` and show the hook's output.

Akku 1.1.0 continues the install, and shows the hook's output only with
`AKKU_LOG_LEVEL=debug`. In this case the hook leaves a `config.sls` that
raises an error with the reason. Your program's first call into chez-libuv
then stops with that error:

```
Exception in chez-libuv: pkg-config finds no libuv 1.48.0 or newer: install libuv (brew install libuv, or apt install libuv1-dev) and run akku install again. The install hook's log is /…/.akku/ffi/chez-libuv-install.log
```

Fix the problem that the message describes, and run `akku install` again.
Setting `CHEZ_LIBUV_SHIM` does not avoid this error, because the error is
raised before the binding looks for the shim.

The hook replaces an installed shim only after a new shim is built. Therefore,
under Akku 1.1.1, if the hook fails during a reinstall, the previous install
still works.

If the hook fails before it has read chez-libuv's Makefile (for example,
because there is no `make`), it cannot write that `config.sls`. Instead, the
hook removes the `config.sls` that an earlier run left. The import then fails
with `library (libuv private config) not found`, and the hook's log gives the
reason.

If the hook never ran on a first install, there is no `config.sls`, and the
import fails with `library (libuv private config) not found`.

If the hook does not run on a reinstall, Akku installs the `config.sls` that
the hook last wrote into Akku's copy of the package. That file is one of
these:

- The `config.sls` of the previous build, which uses that build's shim. If the
  sources of the new release need an entry that the old shim does not have,
  the import raises `&uv-shim-unavailable`.
- A `config.sls` that raises the reason of the hook's last failure, even if
  that reason is no longer true.

Whenever the hook did not run, run `akku install` again and answer `y`.

### Directory dependencies and your own checkout

The hook writes `config.sls` into the package's own `src/`. For a
`(location (directory D))` dependency, that is the `src/` of D.

- **The hook does not change a D that `make build` has built.** Such a D has a
  shim in `build/lib`, or a `config.sls` that make wrote. The hook prints a
  message that says this and writes nothing in D, so a checkout that you work
  in keeps its own build. What happens next depends on the version of Akku:
  - Akku 1.1.1 stops the install.
  - Akku 1.1.0 continues and installs D's own `config.sls`. Your project then
    runs D's development shim, with its debug counters, from D's `build/lib`.
    Your project stops working when D is cleaned.

  To correct this, change the lock to use a clean copy, or run `make clean` in
  D.
- **If two projects install from one D at the same moment**, each project can
  install the other project's `config.sls`.
- **In chez-libuv's own checkout,** `akku install` fetches the docs site's
  tools and also runs the hook. The hook does nothing there, because the
  checkout builds with `make build`.

The repository's `Akku.manifest` lists two development dependencies. The test
suites use `chez-srfi`, and `chez-cmark-gfm` renders the docs site. A project
that depends on chez-libuv installs neither, and `(libuv)` itself needs
neither.

## Read next

- [Quickstart](quickstart.md): a complete echo server.
- [The event loop](loops.md): what `make-uv-loop` and `uv-run` do.
- [Building and testing](building.md): where libuv comes from, release
  builds and the test gates.
