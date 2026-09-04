@echo off
rem Image build smoke test: compile, link and run a Win32 program with the
rem staged EWDK toolchain. Any failure fails the docker build.
call C:\ewdk\env.cmd || exit /b 1
cd /d C:\smoke || exit /b 1
type C:\ewdk\VERSION.txt
cl /nologo /EHsc /W4 /Fe:hello.exe hello.cpp || exit /b 1
hello.exe || exit /b 1
