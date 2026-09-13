# Long paths on the Windows workers

The worker image enables Windows' long-path support:

```dockerfile
RUN Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' \
      -Name LongPathsEnabled -Value 1 -Type DWord
```

This document records why, what it does and does not do, and where the
facts come from, because the failure that prompted it turned out to have a
different cause and the setting is easy to over-credit.

## The 260-character ceiling

Win32 path-based APIs historically refuse paths longer than `MAX_PATH`
(260 characters). Since Windows 10 1607 that limit can be lifted, but only
when **both** halves are in place:

1. the system policy
   `HKLM\SYSTEM\CurrentControlSet\Control\FileSystem\LongPathsEnabled = 1`, and
2. the calling process declares `longPathAware` in its application manifest.

A process without the manifest keeps the 260 limit no matter what the
registry says, and vice versa. The `\\?\` "verbatim" prefix bypasses the
limit independently of both, for code that constructs its paths that way.

Sources:

- Microsoft, *Maximum Path Length Limitation* — the policy, the manifest
  requirement, and the `\\?\` prefix:
  <https://learn.microsoft.com/en-us/windows/win32/fileio/maximum-file-path-limitation>
- Microsoft, *Application manifests*, `longPathAware` element:
  <https://learn.microsoft.com/en-us/windows/win32/sbscs/application-manifests#longpathaware>

A Windows container has its own registry hive, so a `RUN` that writes the
policy during `docker build` is captured in the image layer; every pod
started from the image has it set with no runtime step and nothing on the
node. Verify on a running worker:

```
reg query HKLM\SYSTEM\CurrentControlSet\Control\FileSystem /v LongPathsEnabled
    LongPathsEnabled    REG_DWORD    0x1
```

## Which tools on the worker are affected

| tool | long-path status | source |
| --- | --- | --- |
| `rustc.exe` (rules_rust toolchain) | manifested `longPathAware=true`; also uses Rust std | [`compiler/rustc/Windows Manifest.xml`](https://github.com/rust-lang/rust/blob/main/compiler/rustc/Windows%20Manifest.xml) — and confirmed by `grep -a longPathAware rustc.exe` on the 1.98.0 toolchain |
| Rust std file I/O — in `rustc`, `nativelink.exe`, rules_rust's `process_wrapper.exe`, build scripts | bypasses `MAX_PATH` on its own: std converts long paths to `\\?\` form before calling Win32 | [`maybe_verbatim` in `library/std/src/sys/path/windows.rs`](https://github.com/rust-lang/rust/blob/main/library/std/src/sys/path/windows.rs): "Returns a UTF-16 encoded path capable of bypassing the legacy `MAX_PATH` limits" |
| LLVM inside `rustc` (codegen, object writing, `-C link-arg` handling) | C++ code, not Rust std; relies on the manifest + policy | — |
| EWDK `cl.exe`, `link.exe`, `lib.exe` | **no** `longPathAware` manifest (`grep -a` finds none in `link.exe`); limited to 260 regardless of the policy | inspect with `grep -a longPathAware` |
| MSYS `bash.exe` (Git for Windows, used by Bazel genrules) | MSYS runtime, its own path handling | — |

The practical reading: Rust programs are fine either way for their own file
access; the policy matters for the C++ half of `rustc`, for anything that
spawns a process with a long working directory, and as the only lever we
have for tools we do not build (the MSVC tools would additionally need a
manifest, which they do not ship with — keep their inputs exec-root
relative, as the toolchain config in `code/wgpu-test` and
`code/ewdk-bazel-example` does).

## Why paths on a worker get this long

An action's inputs are materialized under NativeLink's work directory,
`C:\nativelink-data\work\<operation id>\work\` (about 66 characters before
any Bazel path begins). On top of that:

- Bazel places per-configuration outputs, including toolchains that rules
  re-export per configuration, under `bazel-out/<cfg>/bin/external/<repo>/`
  — `windows_x86_64-opt-exec` alone is 23 characters, and bzlmod repository
  names such as `rules_rust++crate+crates__khronos_api-3.1.0` are long.
- rules_rust materializes a build script's runfiles in a directory named
  after the target — `<name>.cargo_runfiles`, so `_bs.cargo_runfiles` for
  the `_bs` build-script target — and the crate's files live under it at
  `<repo>/_bs.cargo_runfiles/<repo>/...`: the repository name appears
  twice. Source: rules_rust 0.74.0,
  [`cargo/private/cargo_build_script.bzl` line 374](https://github.com/bazelbuild/rules_rust/blob/0.74.0/cargo/private/cargo_build_script.bzl#L374)
  (`ctx.actions.declare_directory("{}.cargo_runfiles".format(ctx.label.name))`).

The measured case (2026-09-12, `code/wgpu-test` Windows build):

```
C:\nativelink-data\work\71df1758-8014-4a05-8530-730cb94fd922\work\bazel-out\windows_x86_64-opt-exec\bin\external\rules_rust++crate+crates__khronos_api-3.1.0\_bs.cargo_runfiles\rules_rust++crate+crates__khronos_api-3.1.0\api_webgl\extensions\ANGLE_instanced_arrays\extension.xml
```

277 characters. A C++ build against the EWDK never gets near this: its
toolchain sits at top-level `external/` and its own sources are shallow.

## What this setting did not fix

The failure that surfaced the path above — `rustc` reporting `couldn't
read <path>: The system cannot find the path specified (os error 3)` —
was **not** caused by its length, and enabling long paths did not change
it. The path was generated by khronos_api's build script, which writes
`include_bytes!("<absolute path>")` entries into `OUT_DIR/webgl_exts.rs`
using its own current directory (see
[`build.rs`](https://github.com/brendanzab/gl-rs/blob/master/khronos_api/build.rs)).
Under Bazel the build script and the library compile are separate actions
in separate sandboxes — with remote execution, separate machines and
separate work directories — so the absolute path is another action's
directory, and the generated file is served from the remote cache to every
compile after it (the same operation id appeared in job after job). That is
fixed on the consumer side, in `code/wgpu-test`, by patching the crate
through a `crate.annotation` so the generated include is evaluated at
compile time (`concat!(env!("CARGO_MANIFEST_DIR"), ...)`) with the XML files
passed as `compile_data`.

## Is it needed at all?

Measured after the first green Windows build (2026-09-13), over every
file the workers had materialized (117,126 files across the directory
cache, each counted at the length it has inside an action directory,
`C:\nativelink-data\work\<uuid>\work\` + relative path):

| | |
| --- | --- |
| longest real action path | **243** characters |
| mean | 115 |
| paths over 260 | **0** |

The longest is a build-script runfiles entry,
`bazel-out\k8-opt\bin\external\rules_rust++crate+crates__windows_x86_64_msvc-0.52.6\_bs.cargo_runfiles\rules_rust++crate+crates__windows_x86_64_msvc-0.52.6\lib\windows.0.52.0.lib`.
The 277-character path quoted above only ever existed inside the broken
generated file; once that was fixed, the corresponding real path is about
170 characters.

So, as of that measurement, this setting has fixed no observed failure and
prevented no observed one. It is a hedge with 17 characters of headroom on
the deepest real path: a crate with a longer name or deeper data files in
its runfiles would cross 260, and if a non-std tool then touched that path
this policy is the only thing standing between it and `os error 3`. That
is a prediction, not a fault. It is kept because it costs nothing at
runtime and is honestly labelled; if it is ever suspected of causing a
problem, remove the `RUN` line and rebuild — nothing currently depends on
it. Re-measure with the PowerShell in the commit that added this section
before assuming otherwise.

## Alternatives considered

- Shortening NativeLink's `work_directory`: saves a few characters against
  a ~70-character prefix; the rest of the path is Bazel's.
- Bazel `--experimental_output_paths=strip` (drops `<cfg>` from output
  paths): only for rules that opt in; rules_rust actions do not.
- Making the MSVC tools long-path-aware: not possible without their own
  manifests; keep their inputs exec-root relative instead.
