@echo off
setlocal
call "%~1" >nul
if errorlevel 1 exit /b 1
cl /nologo /std:c++17 /EHsc /W4 /WX /O2 /MT /DUNICODE /D_UNICODE "%~dp0check.cpp" /Fo:"%~2\check.obj" /Fe:"%~3" /link mfreadwrite.lib mfplat.lib mfuuid.lib shell32.lib gdi32.lib user32.lib ole32.lib uuid.lib
exit /b %errorlevel%
