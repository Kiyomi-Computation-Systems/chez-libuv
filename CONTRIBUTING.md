# Contributing to chez-libuv

Thank you for wanting to improve this library. The process depends on the
size of the change:

- A **small fix** (a typo, a documentation fix, a small bug with a test)
  needs only the gates below.
- **Feature-sized work** should start as an issue or a design conversation
  before any code. This binding follows libuv's own vocabulary closely. An
  addition that invents vocabulary needs a design decision first.

## Setup

You need a threaded Chez Scheme 10.4.1 or later. The binary is named
`chez`. Threaded is Chez's default build: any Chez that was not configured
with `--nothreads` is threaded. A system libuv that `pkg-config` can find
is optional. Without one, the build uses a pinned libuv automatically:

```sh
git clone --recursive https://github.com/Kiyomi-Computation-Systems/chez-libuv.git
cd chez-libuv
make build
make test
```

`make help` lists every target. [docs/building.md](docs/building.md)
describes the build in full.

On a machine with [Guix](https://guix.gnu.org), run targets through the
pinned development container instead, for example
`scripts/guix-env make test`
([docs/building.md](docs/building.md#on-a-machine-with-guix)).

## The gates

A PR must pass these gates. They are exactly what CI runs:

- `make test`: every suite passes (`ALL SUITES PASSED`).
- `make check-history` and `make check-archive`, which `make test` runs
  first. No shipped file cites plans or history. A release archive leaves
  out the repository's own records and contains everything else.
- `make check-pins`: the submodule, the lock, the version and the libuv
  floor agree.
- `make check-purity`: the pure suites still import no native code.
- `make test-memory` runs in CI. Only the Linux Valgrind run can support a
  claim about leaks.
- `make check-memory-gate`: the memory gate still fails on planted
  defects. CI runs it before `test-memory`. Run it yourself after you
  change either `test-memory` recipe. On macOS, also run it after you
  change the copies in the C shim, because CI's Linux run cannot detect
  when ASan stops checking those copies.
- **Tests accompany code changes.** If a change in behavior has no test
  that fails against the old behavior, a reviewer will ask for one.
- Every new test suite ends with its own `(exit …)`. SRFI-64 does not set
  a process exit status, so a suite without that line always reports
  success.

## Conventions

- [Conventional Commits](https://www.conventionalcommits.org): `feat:`,
  `fix:`, `docs:`, `refactor:`, `test:`, `chore:`.
- Branch names: `feat/<slug>`, `fix/<slug>`, `docs/<slug>`, and so on.
- PRs are squash-merged.

## Writing documentation

Many readers of the README and of `docs/` are not native English speakers,
and many read a machine translation. Write for them:

1. **Use the standard verb.** A procedure *returns* a value and *raises* a
   condition. You *pass* an argument and *set* a variable. A page
   *describes* or *lists* something. A statement *is true*.
2. **One idea per sentence.** Every sentence has its subject and its verb.
   Aim for 25 words or fewer. A colon introduces a list or an example.
   Do not join sentences with semicolons.
3. **Repeat the noun.** Write "Debian 12's libuv", not "Debian 12's". Use
   "it" only when its noun is in the same sentence or in the sentence
   before, and do not open a paragraph with "It".
4. **No idioms and no metaphors.** Write "immediately", not "at once".
   Write "permanently", not "for good".
5. **One word for one thing.** Use the words in the table below.
6. **Stay concise.** A clearer page is not a longer page.

The first line of an entry in the API reference may omit its subject
("Returns the port the handle is bound to."). Every other sentence is
complete.

| Write | Not |
|---|---|
| procedure | verb, function |
| returns | answers, gives |
| raises (a condition) | refuses, is refused, rejects, throws |
| condition | exception |
| iteration (of the loop) | turn |
| machine (a computer) | host, box |
| host | (only for a name on the network) |
| immediately | at once |
| permanently | for good |

Signatures, code blocks, command lines and tables of values must match the
source. A heading may be reworded only when every link to its anchor
changes in the same commit.

## How this repo is developed

These practices are encouraged for feature work. They are not required for
small fixes:

- Designs are written and accepted before implementation
  (`.plans/*-design.md`).
- Architectural decisions get numbered records (`.plans/decisions/`).
- The testing discipline in [AGENTS.md](AGENTS.md) applies. *A test is not
  finished when it passes. It is finished when you have watched it fail.*
  The evidence is recorded in a mutation log.

The fastest way to understand what that means in practice is to read one
of the existing mutation logs in `.plans/`.

## Security

Please do not open public issues for suspected vulnerabilities. See
[SECURITY.md](SECURITY.md).
