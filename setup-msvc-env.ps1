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

Write-Host "Generated start.cmd with MSVC $msvcVer, SDK $sdkVer"
Get-Content C:\nativelink\start.cmd
