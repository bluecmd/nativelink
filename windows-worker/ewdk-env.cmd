@rem Build environment for the EWDK subset at C:\ewdk (layout: stage-ewdk.ps1).
@rem Equivalent to what LaunchBuildEnv.cmd on the full EWDK ISO sets up for
@rem an x64 host / x64 target, minus MSBuild and .NET.
@rem
@rem Note: NativeLink clears the environment before running an action, so
@rem Bazel toolchains must set INCLUDE/LIB/PATH themselves. This file is for
@rem the worker process and for humans poking at the container.
set EWDK=C:\ewdk
set PATH=%EWDK%\msvc\bin\Hostx64\x64;%EWDK%\sdk\bin\x64;C:\git\cmd;C:\git\usr\bin;C:\git\mingw64\bin;%PATH%
set INCLUDE=%EWDK%\msvc\include;%EWDK%\sdk\Include\ucrt;%EWDK%\sdk\Include\um;%EWDK%\sdk\Include\shared;%EWDK%\sdk\Include\winrt;%EWDK%\sdk\Include\cppwinrt
set LIB=%EWDK%\msvc\lib\x64;%EWDK%\sdk\Lib\ucrt\x64;%EWDK%\sdk\Lib\um\x64
