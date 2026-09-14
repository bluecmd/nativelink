# Long paths on the Windows workers: not enabled, and why

The worker image does **not** set `LongPathsEnabled`. It briefly did
(image `windows-ltsc2025-ewdk-2ed0fc9e`, 2026-09-12), on a misdiagnosis;
it was removed once measured (image `windows-ltsc2025-ewdk-1beb98c8`),
and the build was verified green without it: `code/wgpu-test` pipeline
174, Windows job 467, run with `--noremote_accept_cached` so that every
action executed rather than coming from the action cache — `609
processes: 278 internal, 331 remote`, `teapot-forest.exe` produced. (A
run reporting "N remote cache hit" executed nothing on the workers and
verifies nothing about them; two such runs were mistaken for evidence
before this one.) This file records the investigation so the same mistake
is not made again, and states what it would take to justify the setting.

## What was seen, and what it actually was

A rules_rust compile on a worker failed with:

```
error: couldn't read `C:\nativelink-data\work\71df1758-…\work\bazel-out\windows_x86_64-opt-exec\bin\external\rules_rust++crate+crates__khronos_api-3.1.0\_bs.cargo_runfiles\rules_rust++crate+crates__khronos_api-3.1.0\api_webgl/extensions\ANGLE_instanced_arrays\extension.xml`: The system cannot find the path specified. (os error 3)
```

That path is 277 characters, so it looked like Windows' 260-character
`MAX_PATH` ceiling, and `os error 3` (`ERROR_PATH_NOT_FOUND`) is what a
too-long path produces through a non-long-path-aware call. Enabling the
policy did not change the error. The real cause was that the path was the
**wrong directory**: khronos_api's build script writes
`include_bytes!("<absolute path>")` into generated source using the
directory it ran in
([`build.rs`](https://github.com/brendanzab/gl-rs/blob/master/khronos_api/build.rs)),
and under remote execution the build script and the library compile run on
different machines in different work directories. The identical operation
id appearing in job after job was the tell: the generated file was served
from the remote cache. That is fixed in `code/wgpu-test` by patching the
crate through a `crate.annotation` so the include is evaluated at compile
time, at which point the real path is about 170 characters.

## Measured

After the first green Windows build (2026-09-13), over every file the
workers had materialized — 117,126 files in the directory cache, each
counted at the length it has inside an action directory
(`C:\nativelink-data\work\<uuid>\work\` + relative path):

| | |
| --- | --- |
| longest real action path | **243** characters |
| mean | 115 |
| paths over 260 | **0** |

The longest is a build-script runfiles entry,
`bazel-out\k8-opt\bin\external\rules_rust++crate+crates__windows_x86_64_msvc-0.52.6\_bs.cargo_runfiles\rules_rust++crate+crates__windows_x86_64_msvc-0.52.6\lib\windows.0.52.0.lib`.
Re-run before assuming anything has changed (via `kubectl exec` on a
worker):

```powershell
$prefixLen = ("C:\nativelink-data\work\00000000-0000-0000-0000-000000000000\work\").Length
$all  = Get-ChildItem C:\nativelink-data\directory_cache -Recurse -File -Force
$rel  = $all | ForEach-Object { $_.FullName -replace "^C:\\nativelink-data\\directory_cache\\[0-9a-f]{64}-\d+\\", "" }
$lens = $rel | ForEach-Object { $prefixLen + $_.Length }
$lens | Measure-Object -Maximum -Average
($lens | Where-Object { $_ -gt 260 }).Count
```

## Why paths get long at all

An action's inputs sit under NativeLink's work directory
(`C:\nativelink-data\work\<operation id>\work\`, ~66 characters), then
Bazel's `bazel-out/<cfg>/bin/external/<repo>/`, and rules_rust materializes
a build script's runfiles as `<repo>/_bs.cargo_runfiles/<repo>/…` — the
repository name twice (rules_rust 0.74.0,
[`cargo/private/cargo_build_script.bzl` line 374](https://github.com/bazelbuild/rules_rust/blob/0.74.0/cargo/private/cargo_build_script.bzl#L374)).
A C++ build against the EWDK never gets near the limit: its toolchain is at
top-level `external/` and its sources are shallow.

## How Windows long paths actually work

Win32 path-based APIs refuse paths over `MAX_PATH` unless **both** halves
are present: the policy
`HKLM\SYSTEM\CurrentControlSet\Control\FileSystem\LongPathsEnabled = 1`
*and* a `longPathAware` element in the calling process's application
manifest. Either alone does nothing. The `\\?\` prefix bypasses the limit
independently of both.

- Microsoft, *Maximum Path Length Limitation*:
  <https://learn.microsoft.com/en-us/windows/win32/fileio/maximum-file-path-limitation>
- Microsoft, *Application manifests*, `longPathAware`:
  <https://learn.microsoft.com/en-us/windows/win32/sbscs/application-manifests#longpathaware>

On this worker:

| tool | status | source |
| --- | --- | --- |
| Rust std file I/O (`rustc`, `nativelink.exe`, `process_wrapper.exe`, build scripts) | bypasses `MAX_PATH` by itself, converting long paths to `\\?\` form | [`maybe_verbatim`, `library/std/src/sys/path/windows.rs`](https://github.com/rust-lang/rust/blob/main/library/std/src/sys/path/windows.rs) |
| `rustc.exe` | additionally manifested `longPathAware=true` | [`compiler/rustc/Windows Manifest.xml`](https://github.com/rust-lang/rust/blob/main/compiler/rustc/Windows%20Manifest.xml); confirmed with `grep -a longPathAware` on the 1.98.0 toolchain binary |
| EWDK `cl.exe` / `link.exe` / `lib.exe` | no manifest; limited to 260 regardless of the policy | `grep -a longPathAware` finds none |
| LLVM inside `rustc`, MSYS `bash.exe` | not Rust std; would depend on policy + manifest | — |

So the policy would only ever matter for a >260 path reached through
non-std code — LLVM's own file handling inside `rustc`, or an MSVC tool
handed a long path, which its missing manifest would make fail anyway.

## The bar for enabling it

Add the `RUN` back only with all three of:

1. a measured real action path over 260 characters (the script above);
2. a failing action whose error is shown to come from that path's length —
   e.g. the same action passing with the path shortened, or a tool
   confirmed not to use `\\?\`-capable I/O;
3. that tool being manifested `longPathAware`, or the policy cannot help it.

Document the case here with the same rigour, and cite the job.
