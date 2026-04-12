# Generates C:\nativelink\start.cmd with MSVC environment variables.
# Called during Docker image build after VS Build Tools are installed.

$ErrorActionPreference = 'Stop'

New-Item -ItemType Directory -Force -Path C:\nativelink | Out-Null

$msvcVer = (Get-ChildItem 'C:\BuildTools\VC\Tools\MSVC' -Directory |
            Select-Object -First 1).Name
$sdkVer  = '10.0.26100.0'
$msvc    = "C:\BuildTools\VC\Tools\MSVC\$msvcVer"
$sdkInc  = "C:\Program Files (x86)\Windows Kits\10\Include\$sdkVer"
$sdkLib  = "C:\Program Files (x86)\Windows Kits\10\Lib\$sdkVer"

$lines = @(
    '@echo off'
    "set PATH=$msvc\bin\Hostx64\x64;C:\git\cmd;C:\git\usr\bin;C:\git\mingw64\bin;%PATH%"
    "set INCLUDE=$msvc\include;$sdkInc\ucrt;$sdkInc\um;$sdkInc\shared"
    "set LIB=$msvc\lib\x64;$sdkLib\ucrt\x64;$sdkLib\um\x64"
    'C:\nativelink\nativelink.exe %*'
)

$lines | Set-Content -Path C:\nativelink\start.cmd -Encoding ASCII

# Create C:\msvc\bin with hardlinks to the MSVC tools.
# The Bazel toolchain config references these absolute paths so the remote
# executor can find the tools without relying on PATH or relative paths.
$binDir = 'C:\msvc\bin'
New-Item -ItemType Directory -Force -Path $binDir | Out-Null
# Link ALL files from the MSVC bin directory (cl.exe needs many companion
# DLLs like clui.dll, c1.dll, c1xx.dll, c2.dll, mspdb*.dll, etc.)
# Also recurse into subdirectories like 1033/ (locale resources).
Get-ChildItem "$msvc\bin\Hostx64\x64" -Recurse -File | ForEach-Object {
    $rel = $_.FullName.Substring("$msvc\bin\Hostx64\x64\".Length)
    $dest = Join-Path $binDir $rel
    $destDir = Split-Path $dest -Parent
    if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Force -Path $destDir | Out-Null }
    New-Item -ItemType HardLink -Path $dest -Target $_.FullName -ErrorAction SilentlyContinue | Out-Null
}

Write-Host "Generated start.cmd with MSVC $msvcVer, SDK $sdkVer"
Write-Host "Tools linked in $binDir`:"
Get-ChildItem $binDir | ForEach-Object { Write-Host "  $_" }
Get-Content C:\nativelink\start.cmd
