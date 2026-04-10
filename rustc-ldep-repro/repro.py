#!/usr/bin/env python3
"""
Minimal reproduction for a rustc failure on Windows when a large number of
`-L dependency=<path>` arguments are passed via a response file (`@argfile`).

Background
----------
nativelink (https://github.com/TraceMachina/nativelink) is built on
Windows with Bazel + rules_rust. rules_rust collects Rust dependencies
into per-crate output directories and passes each one to the final
`rustc` compile as a separate `-L dependency=<dir>` entry.

Because the resulting command line easily exceeds the 32,767-character
Win32 `CreateProcessW` limit, rules_rust on Windows writes the full
argument list into a response file and invokes rustc as:

    rustc @path\\to\\rustc.args

This is exactly what rustc's docs recommend for the "too many args"
case, and it's expected to work. In practice however, our build fails
once the response file contains more than ~355 `-L dependency=` entries.
At that point rustc either fails to start or exits with a command-line
length error from a subprocess it spawns internally (most likely the
linker driver), even though *our* invocation of rustc was just
`rustc @rustc.args`.

This script generates the failing configuration deterministically so
the issue can be reported upstream at https://github.com/rust-lang/rust.

What it does
------------
1. Builds N trivial rlib crates, each in its own directory.
2. Writes a response file containing rustc flags and one
   `-L dependency=<dir>` entry per crate.
3. Invokes `rustc @response.args`.

It prints the response file size, rustc's own command-line length
(just `rustc @file`, which is tiny), and rustc's exit status and
stderr. On Windows you will see the compile succeed for small N and
fail somewhere around N = 355 with:

    * `--crate-type bin`  -> fails (rustc spawns the linker)
    * `--crate-type rlib` -> succeeds (no linker subprocess)

The bin-vs-rlib split is the most useful signal: it points at the
linker subprocess spawn as the code path that is not honoring the
response file / not splitting its own command line.

Usage
-----
Any recent rustc works; nightly preferred so upstream can confirm the
issue against master:

    python repro.py --count 400

Useful flags:

    --count N            Number of synthetic dependency crates (default 400)
    --path-padding N     Extra characters added to each dep path to inflate
                         the response file (default 40, roughly matching
                         the average Bazel output directory depth)
    --crate-type TYPE    bin (default, fails) or rlib (succeeds) to
                         isolate whether the linker subprocess is at fault
    --no-argfile         Pass args on the command line instead of via
                         @argfile; fails earlier on Windows due to the
                         CreateProcessW limit. Used for A/B comparison
                         with the @argfile case.
    --rustc PATH         Override rustc binary (default: `rustc`)
    --clean              Delete the workdir before running
    --workdir DIR        Where to place generated crates and outputs

Interesting test matrix (run each on Windows with the same --count 400):

    python repro.py --crate-type bin                 # expected FAIL
    python repro.py --crate-type rlib                # expected PASS
    python repro.py --crate-type bin --no-argfile    # expected FAIL (OS)
    python repro.py --crate-type rlib --no-argfile   # expected FAIL (OS)

If `bin` fails but `rlib` succeeds at the same N with @argfile, that is
the signal that rustc is expanding the argfile correctly but then
forwarding the expanded `-L` entries on the command line when it spawns
the linker, which hits the Windows limit in the child process.
"""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
from pathlib import Path


def write(path: Path, contents: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(contents, encoding="utf-8")


def build_dep_crate(
    rustc: str,
    index: int,
    workdir: Path,
    path_padding: int,
) -> Path:
    """
    Build one trivial rlib dependency and return the directory that
    contains it (the directory that will later be passed to the final
    compile as `-L dependency=<dir>`).
    """
    # Pad the directory name so each -L entry is a realistic length; this
    # lets us reproduce the command-line length seen in Bazel builds even
    # when the repro is run from a short path like C:\r\.
    padded = f"pad_{'x' * max(path_padding, 0)}"
    out_dir = workdir / "deps" / padded / f"crate_{index:05d}"
    out_dir.mkdir(parents=True, exist_ok=True)

    src = out_dir / "lib.rs"
    write(src, f"pub fn item_{index}() {{}}\n")

    crate_name = f"dep_{index:05d}"
    cmd = [
        rustc,
        "--crate-name", crate_name,
        "--crate-type", "rlib",
        "--edition", "2021",
        "-o", str(out_dir / f"lib{crate_name}.rlib"),
        str(src),
    ]
    subprocess.run(cmd, check=True)
    return out_dir


def write_main(workdir: Path) -> Path:
    """
    The final crate does not actually reference any dependency; we only
    care about rustc being *invoked* with a huge number of
    `-L dependency=` entries. A trivial `fn main()` (or empty lib)
    is enough to exercise the failing code path.
    """
    main = workdir / "main.rs"
    write(main, "fn main() {}\n")
    return main


def _quote_for_argfile(arg: str) -> str:
    # rustc's argfile parser uses shell-ish splitting: whitespace-separated
    # tokens, with double quotes to protect whitespace and backslash to
    # escape. Wrap anything with whitespace in double quotes.
    if any(c in arg for c in (" ", "\t")):
        escaped = arg.replace("\\", "\\\\").replace('"', '\\"')
        return f'"{escaped}"'
    return arg


def run_final_compile(
    rustc: str,
    main: Path,
    dep_dirs: list[Path],
    workdir: Path,
    use_argfile: bool,
    crate_type: str,
) -> int:
    if crate_type == "bin":
        out_name = "main.exe" if os.name == "nt" else "main"
    else:
        out_name = f"libmain.{crate_type}"
    out_path = workdir / out_name

    rustc_args: list[str] = [
        "--crate-name", "main",
        "--crate-type", crate_type,
        "--edition", "2021",
        "-o", str(out_path),
        str(main),
    ]
    for d in dep_dirs:
        rustc_args.append("-L")
        rustc_args.append(f"dependency={d}")

    if use_argfile:
        argfile = workdir / "rustc.args"
        argfile.write_text(
            "\n".join(_quote_for_argfile(a) for a in rustc_args) + "\n",
            encoding="utf-8",
        )
        cmd = [rustc, f"@{argfile}"]
        argfile_bytes = argfile.stat().st_size
        print(
            f"[repro] response file: {argfile} "
            f"({argfile_bytes} bytes, {len(rustc_args)} args)"
        )
    else:
        cmd = [rustc, *rustc_args]

    joined = " ".join(cmd)
    print(f"[repro] rustc argv length (joined): {len(joined)} bytes")
    print(f"[repro] rustc argv count:            {len(cmd)}")

    try:
        result = subprocess.run(cmd, capture_output=True, text=True)
    except OSError as exc:
        # On Windows with an oversized command line this is where you
        # see WinError 206 ("The filename or extension is too long.").
        print(f"[repro] subprocess raised OSError: {exc!r}")
        return 1

    if result.stdout:
        sys.stdout.write(result.stdout)
    if result.stderr:
        sys.stderr.write(result.stderr)
    print(f"[repro] rustc exit status: {result.returncode}")
    return result.returncode


def main() -> int:
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("--count", type=int, default=400)
    parser.add_argument("--path-padding", type=int, default=40)
    parser.add_argument(
        "--crate-type",
        choices=("bin", "rlib", "lib", "staticlib", "cdylib"),
        default="bin",
        help="Final crate type. `bin` triggers linker; `rlib` does not.",
    )
    parser.add_argument(
        "--no-argfile",
        dest="use_argfile",
        action="store_false",
        default=True,
        help="Pass rustc args on the command line instead of via @argfile.",
    )
    parser.add_argument("--rustc", default="rustc")
    parser.add_argument(
        "--workdir",
        default=str(Path(__file__).resolve().parent / "target-repro"),
        help="Directory to place generated crates and outputs.",
    )
    parser.add_argument(
        "--clean",
        action="store_true",
        help="Delete the workdir before running.",
    )
    args = parser.parse_args()

    workdir = Path(args.workdir).resolve()
    if args.clean and workdir.exists():
        shutil.rmtree(workdir)
    workdir.mkdir(parents=True, exist_ok=True)

    print(f"[repro] rustc:       {args.rustc}")
    print(f"[repro] workdir:     {workdir}")
    print(f"[repro] dep count:   {args.count}")
    print(f"[repro] path padding:{args.path_padding}")
    print(f"[repro] crate-type:  {args.crate_type}")
    print(f"[repro] use argfile: {args.use_argfile}")

    # Sanity check: make sure rustc exists and print its version.
    ver = subprocess.run(
        [args.rustc, "--version", "--verbose"],
        capture_output=True,
        text=True,
    )
    if ver.returncode != 0:
        print(f"[repro] could not invoke rustc: {ver.stderr}", file=sys.stderr)
        return 2
    print("[repro] rustc --version --verbose:")
    for line in ver.stdout.strip().splitlines():
        print(f"  {line}")

    dep_dirs: list[Path] = []
    for i in range(args.count):
        if i % 50 == 0:
            print(f"[repro] building dep crate {i}/{args.count}")
        dep_dirs.append(
            build_dep_crate(args.rustc, i, workdir, args.path_padding)
        )

    main_src = write_main(workdir)
    return run_final_compile(
        rustc=args.rustc,
        main=main_src,
        dep_dirs=dep_dirs,
        workdir=workdir,
        use_argfile=args.use_argfile,
        crate_type=args.crate_type,
    )


if __name__ == "__main__":
    raise SystemExit(main())
