# NativeLink Windows worker with the Enterprise WDK (EWDK) as the C++ toolchain.
#
# Base: Windows Server 2025 ServerCore (build 26100) so VCRUNTIME140.dll and
# the Universal CRT are present for the tools themselves.
#
# The EWDK is Microsoft's self-contained, installer-free build environment
# (Visual Studio Build Tools + Windows SDK + WDK on one ISO). The build
# workflow mounts the ISO and stage-ewdk.ps1 copies the x64 subset into the
# build context under ewdk/, which this Dockerfile places at C:\ewdk. No
# Visual Studio installer runs in the image; every step below is a plain
# file copy plus one compile smoke test.
#
# Build context layout (assembled by .github/workflows/windows-container.yaml):
#   ewdk/            staged EWDK subset (see stage-ewdk.ps1 for the layout)
#   ewdk-env.cmd     PATH/INCLUDE/LIB for that layout
#   smoke/           hello.cpp + smoke.cmd, compiled during the build
#   start.cmd        container entrypoint
#   nativelink.exe   prebuilt worker binary

FROM mcr.microsoft.com/windows/servercore:ltsc2025

SHELL ["powershell", "-Command", "$ErrorActionPreference='Stop'; $ProgressPreference='SilentlyContinue';"]

# Git for Windows provides bash.exe and coreutils for Bazel genrules and
# test-setup scripts. PortableGit (not MinGit) is needed for usr/bin/bash.exe.
# bash.exe is also placed in system32 because Windows Bazel clients hardcode
# C:\WINDOWS\system32\bash.exe in the actions they send to remote workers.
RUN Invoke-WebRequest -Uri 'https://github.com/git-for-windows/git/releases/download/v2.49.0.windows.1/PortableGit-2.49.0-64-bit.7z.exe' \
      -OutFile C:\portablegit.exe ; \
    Start-Process -Wait -FilePath C:\portablegit.exe -ArgumentList '-o', 'C:\git', '-y' ; \
    Remove-Item -Force C:\portablegit.exe ; \
    Copy-Item C:\git\usr\bin\bash.exe C:\WINDOWS\system32\bash.exe ; \
    Copy-Item C:\git\usr\bin\msys-2.0.dll C:\WINDOWS\system32\msys-2.0.dll ; \
    Copy-Item C:\git\usr\bin\msys-intl-8.dll C:\WINDOWS\system32\msys-intl-8.dll ; \
    Copy-Item C:\git\usr\bin\msys-iconv-2.dll C:\WINDOWS\system32\msys-iconv-2.dll ; \
    Copy-Item C:\git\usr\bin\msys-gcc_s-seh-1.dll C:\WINDOWS\system32\msys-gcc_s-seh-1.dll

# The EWDK subset. Fixed, version-free paths so Bazel toolchains can refer to
# C:\ewdk\msvc\bin\Hostx64\x64\cl.exe etc. without knowing the release.
COPY ewdk/ C:/ewdk/
COPY ewdk-env.cmd C:/ewdk/env.cmd

# Install the VC++ runtime DLLs system-wide (what vc_redist.x64.exe would
# do) so binaries built with /MD, and Bazel's Windows test wrapper, run here.
RUN Copy-Item C:\ewdk\redist\x64\*.dll C:\Windows\System32\ ; \
    Get-ChildItem C:\Windows\System32\msvcp140.dll, C:\Windows\System32\vcruntime140.dll | Format-Table Name, Length

# Let long-path-aware tools use paths beyond MAX_PATH (260). Bazel action
# paths on a worker run ~70 chars of work directory plus bazel-out/<cfg>/bin/
# external/<repo>/..., and rules_rust doubles the crate name for build-script
# runfiles (<repo>/_bs.cargo_runfiles/<repo>/...); a measured case reached
# 277 chars. Rust std bypasses the limit on its own and rustc.exe is
# manifested longPathAware; this policy covers the rest (LLVM inside rustc,
# process spawning). The EWDK's cl.exe/link.exe carry no manifest and stay
# at 260 regardless -- keep their inputs exec-root relative. Details, the
# sources for each claim, and what this does NOT fix: LONG-PATHS.md.
RUN Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' \
      -Name LongPathsEnabled -Value 1 -Type DWord ; \
    Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -Name LongPathsEnabled

# Prove the staged toolchain actually compiles, links and runs a Win32
# program inside this image before we ship it.
COPY smoke/ C:/smoke/
RUN ["cmd", "/C", "C:\\smoke\\smoke.cmd"]
RUN Remove-Item -Recurse -Force C:\smoke

COPY start.cmd C:/nativelink/start.cmd
COPY nativelink.exe C:/nativelink/nativelink.exe

# Worker health/metrics listener (see the worker.json ConfigMap).
EXPOSE 50061/tcp

ENTRYPOINT ["cmd", "/C", "C:\\nativelink\\start.cmd"]
