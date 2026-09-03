@echo off
call C:\ewdk\env.cmd
type C:\ewdk\VERSION.txt
C:\nativelink\nativelink.exe %*
