# rustc `@argfile` + many `-L dependency=` failure on Windows

This directory contains a minimal reproduction for a bug we hit building
[nativelink](https://github.com/TraceMachina/nativelink) on Windows with
Bazel + rules_rust.

## Symptom

When the final `rustc` invocation for a `bin` crate has more than ~355
`-L dependency=<path>` entries, the compile fails **even though the
arguments are passed via an `@argfile` response file**.

Using `@argfile` is the documented workaround for hitting the Win32
`CreateProcessW` command-line length limit, and it is what rules_rust
uses on Windows for the link-step arguments. It works for small
dependency counts, and it stops working once the response file grows
past the point where the expanded argv — which rustc evidently forwards
to a subprocess — exceeds the Windows 32,767-character limit.

## Why we think it's a rustc bug (not a rules_rust bug)

Our side of the invocation looks like:

```
rustc.exe @C:\path\to\rustc.args
```

The argv we hand to rustc is two tokens long. Windows has no trouble
starting rustc. The failure surfaces *inside* rustc, and it only
surfaces for `--crate-type bin` (or any crate type that makes rustc
spawn the linker). For `--crate-type rlib` the same response file
compiles cleanly at any dependency count we've tried.

This is consistent with rustc expanding the `@argfile`, correctly
parsing all the `-L` entries, and then forwarding them on the
**command line** when it spawns the linker driver as a child process
— hitting the `CreateProcessW` limit in the child spawn rather than
in its own startup.

## How to reproduce

Prereqs: a Rust toolchain (any recent stable or nightly) and Python 3.
Run on Windows; the script is cross-platform but the failure is
Windows-specific.

```
python repro.py --count 400 --clean
```

By default this:

1. Builds 400 trivial rlib crates, each in its own directory.
2. Writes a rustc response file with 400 `-L dependency=<dir>` entries.
3. Invokes `rustc @rustc.args` to build a trivial `fn main() {}`.

Expected output on Windows: rustc exits non-zero with a command-line
length error from the linker subprocess spawn, with a non-trivial
number printed for `response file: ... (<bytes>, <args>)` but a tiny
`rustc argv length` (just `rustc @path` — the problem is not in how
*we* invoke rustc).

### Isolation matrix

Run each on Windows with `--count 400`:

| Command | Expected |
| --- | --- |
| `python repro.py --crate-type bin` | **FAIL** (response file works; linker subprocess spawn fails) |
| `python repro.py --crate-type rlib` | **PASS** (no linker involved) |
| `python repro.py --crate-type bin --no-argfile` | FAIL (our cmdline exceeds 32767) |
| `python repro.py --crate-type rlib --no-argfile` | FAIL (our cmdline exceeds 32767) |

The interesting cell is the first two: `bin` fails while `rlib`
succeeds **with the same response file contents, same rustc, same
arguments**. That is the behavior we'd like upstream to look at.

### Useful flags

```
--count N            Number of synthetic dependency crates (default 400)
--path-padding N     Extra characters added to each dep dir name so the
                     -L entries match real-world Bazel path lengths
                     (default 40)
--crate-type TYPE    bin (default) | rlib | lib | staticlib | cdylib
--no-argfile         Pass args on the command line instead of @argfile
--rustc PATH         rustc binary to test (default: `rustc`)
--workdir DIR        Output directory (default: ./target-repro)
--clean              Wipe the workdir before running
```

### Measuring where the threshold lands on your machine

The exact N that triggers the failure depends on the absolute path to
the workdir, because that path ends up in every `-L dependency=` entry.
Bisect with `--count`:

```
python repro.py --count 340 --clean ; echo ok=$?
python repro.py --count 360 --clean ; echo ok=$?
python repro.py --count 380 --clean ; echo ok=$?
```

In our Bazel build, the threshold is 355. With this script on a short
path like `C:\r\` and `--path-padding 40` the threshold is similar.

## Environment we originally hit this on

- OS: Windows 11 x64
- Toolchain: `rustc` via rustup (reproduced on both 1.8x stable and
  recent nightly)
- Host target: `x86_64-pc-windows-msvc`
- Linker: the MSVC `link.exe` from Visual Studio Build Tools
- Build system: Bazel with
  [`rules_rust`](https://github.com/bazelbuild/rules_rust)
- Project: [nativelink](https://github.com/TraceMachina/nativelink)

Please include your own `rustc --version --verbose` output when
reporting — the script prints this automatically at the top of every
run.

## What would be nice upstream

Either:

1. Have rustc pass the linker its own response file on Windows so the
   spawn doesn't inherit the 32,767-character limit, or
2. Stop forwarding `-L dependency=` entries to the linker spawn at
   all — they are only meaningful to rustc's own dep search — so the
   child command line stays short regardless of how many rlib
   dependencies there are.

Option (2) in particular would eliminate this class of failure even
for builds that don't use `@argfile`.
