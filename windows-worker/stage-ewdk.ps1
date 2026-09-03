# Stages the parts of a mounted Enterprise WDK (EWDK) ISO that a NativeLink
# worker needs to run Bazel C++ compile/link actions, into a flat,
# version-free layout that the Bazel toolchain can reference by fixed paths:
#
#   <Dest>\msvc\bin\Hostx64\x64\   cl.exe, link.exe, lib.exe + companion DLLs
#   <Dest>\msvc\include\           MSVC C++ standard library headers
#   <Dest>\msvc\lib\x64\           MSVC runtime import libraries
#   <Dest>\sdk\Include\{ucrt,um,shared,winrt,cppwinrt,km,wdf}\
#   <Dest>\sdk\Lib\{ucrt,um,km}\x64\  and  <Dest>\sdk\Lib\wdf\{kmdf,umdf}\x64\
#   <Dest>\sdk\bin\x64\            rc.exe, mt.exe, signtool.exe, ...
#   <Dest>\redist\x64\             VC++ runtime DLLs (msvcp140.dll, vcruntime140.dll, ...)
#   <Dest>\VERSION.txt             EWDK / MSVC / SDK versions
#
# Only the x64-hosted, x64-targeting toolset is kept; the full EWDK ISO is
# ~20 GB, this subset is ~1.3 GB. The km/wdf directories are included so the
# same image can build kernel-mode drivers later.
#
# Usage: stage-ewdk.ps1 -Source E:\ -Dest C:\build-context\ewdk

param(
    [Parameter(Mandatory = $true)] [string]$Source,
    [Parameter(Mandatory = $true)] [string]$Dest
)

$ErrorActionPreference = 'Stop'

function Copy-Tree([string]$From, [string]$To) {
    if (-not (Test-Path -LiteralPath $From)) {
        throw "EWDK layout mismatch: missing $From"
    }
    New-Item -ItemType Directory -Force -Path $To | Out-Null
    # robocopy exit codes 0-7 are success variants, >= 8 are failures.
    & robocopy $From $To /E /MT:32 /R:3 /W:5 /NFL /NDL /NJH /NJS /NP | Out-Null
    $rc = $LASTEXITCODE
    if ($rc -ge 8) { throw "robocopy failed with exit code ${rc}: $From -> $To" }
    $global:LASTEXITCODE = 0
    Write-Host ("  {0,-70} -> {1}" -f $From, $To)
}

$versionFile = Join-Path $Source 'Version.txt'
if (-not (Test-Path -LiteralPath $versionFile)) {
    throw "$Source does not look like an EWDK: no Version.txt"
}
$ewdkVersion = (Get-Content -LiteralPath $versionFile | Select-Object -First 1).Trim()

# The Visual Studio major version directory changes between EWDK releases
# (2022 -> "2022", 2026 -> "18"), so discover it instead of hardcoding it.
$msvcRoots = @(Get-ChildItem -Path (Join-Path $Source 'Program Files\Microsoft Visual Studio\*\BuildTools\VC\Tools\MSVC\*') -Directory)
if ($msvcRoots.Count -ne 1) {
    throw "Expected exactly one MSVC toolset, found $($msvcRoots.Count): $($msvcRoots.FullName -join ', ')"
}
$msvc = $msvcRoots[0]

$kits = Join-Path $Source 'Program Files\Windows Kits\10'
$sdkVersions = @(Get-ChildItem -Path (Join-Path $kits 'Include') -Directory | Where-Object { $_.Name -like '10.*' })
if ($sdkVersions.Count -ne 1) {
    throw "Expected exactly one Windows SDK version under $kits\Include, found: $($sdkVersions.Name -join ', ')"
}
$sdkVer = $sdkVersions[0].Name

Write-Host "EWDK:  $ewdkVersion"
Write-Host "MSVC:  $($msvc.Name)  ($($msvc.FullName))"
Write-Host "SDK:   $sdkVer"
Write-Host "Staging into $Dest"

Copy-Tree "$($msvc.FullName)\bin\Hostx64\x64" "$Dest\msvc\bin\Hostx64\x64"
Copy-Tree "$($msvc.FullName)\include"         "$Dest\msvc\include"
Copy-Tree "$($msvc.FullName)\lib\x64"         "$Dest\msvc\lib\x64"

foreach ($d in 'ucrt', 'um', 'shared', 'winrt', 'cppwinrt', 'km') {
    Copy-Tree "$kits\Include\$sdkVer\$d" "$Dest\sdk\Include\$d"
}
Copy-Tree "$kits\Include\wdf" "$Dest\sdk\Include\wdf"

foreach ($d in 'ucrt', 'um', 'km') {
    Copy-Tree "$kits\Lib\$sdkVer\$d\x64" "$Dest\sdk\Lib\$d\x64"
}
foreach ($d in 'kmdf', 'umdf') {
    Copy-Tree "$kits\Lib\wdf\$d\x64" "$Dest\sdk\Lib\wdf\$d\x64"
}

Copy-Tree "$kits\bin\$sdkVer\x64" "$Dest\sdk\bin\x64"

# The release VC++ runtime (the "Visual C++ Redistributable"), so that
# binaries linked against the dynamic CRT (/MD), including Bazel's own
# Windows test wrapper tw.exe/xml.exe, can run on the worker. The Dockerfile
# places these in C:\Windows\System32. The version directory under Redist
# differs from the toolset version (e.g. 14.50.35710 vs 14.50.35717).
$crtDirs = @(Get-ChildItem -Path (Join-Path $msvc.FullName '..\..\..\Redist\MSVC\*\x64\Microsoft.VC*.CRT') -Directory)
if ($crtDirs.Count -ne 1) {
    throw "Expected exactly one x64 VC redist CRT directory, found $($crtDirs.Count): $($crtDirs.FullName -join ', ')"
}
Copy-Tree $crtDirs[0].FullName "$Dest\redist\x64"

Copy-Item -LiteralPath (Join-Path $Source 'LICENSE.rtf') -Destination "$Dest\LICENSE.rtf"
@(
    "EWDK: $ewdkVersion",
    "MSVC: $($msvc.Name)",
    "SDK:  $sdkVer",
    "Source layout: Program Files\Microsoft Visual Studio\$($msvc.FullName.Split('\')[-6])\BuildTools, Program Files\Windows Kits\10"
) | Set-Content -Path "$Dest\VERSION.txt" -Encoding ASCII

foreach ($must in 'msvc\bin\Hostx64\x64\cl.exe', 'msvc\bin\Hostx64\x64\link.exe',
                  'msvc\bin\Hostx64\x64\lib.exe', 'msvc\include\vector',
                  'sdk\Include\um\windows.h', 'sdk\Lib\um\x64\kernel32.lib',
                  'sdk\Lib\ucrt\x64\ucrt.lib', 'sdk\bin\x64\rc.exe',
                  'redist\x64\msvcp140.dll', 'redist\x64\vcruntime140.dll') {
    if (-not (Test-Path -LiteralPath (Join-Path $Dest $must))) { throw "Staging incomplete: $must missing" }
}

$bytes = (Get-ChildItem -Path $Dest -Recurse -File | Measure-Object -Property Length -Sum).Sum
Write-Host ("Staged {0:N0} MiB" -f ($bytes / 1MB))
Get-Content "$Dest\VERSION.txt"
