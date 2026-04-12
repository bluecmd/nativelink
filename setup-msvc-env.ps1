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
    "set PATH=$msvc\bin\Hostx64\x64;%PATH%"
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
$tools = @('cl.exe', 'link.exe', 'lib.exe', 'dumpbin.exe', 'c1.dll', 'c1xx.dll',
           'c2.dll', 'msobj140.dll', 'mspdb140.dll', 'mspdbcore.dll', 'mspdbsrv.exe',
           'mspft140.dll', 'msvcp140.dll', 'vcruntime140.dll', 'tbbmalloc.dll',
           'vcruntime140_1.dll')
foreach ($t in $tools) {
    $src = "$msvc\bin\Hostx64\x64\$t"
    if (Test-Path $src) {
        New-Item -ItemType HardLink -Path "$binDir\$t" -Target $src | Out-Null
    }
}

Write-Host "Generated start.cmd with MSVC $msvcVer, SDK $sdkVer"
Write-Host "Tools linked in $binDir`:"
Get-ChildItem $binDir | ForEach-Object { Write-Host "  $_" }
Get-Content C:\nativelink\start.cmd
