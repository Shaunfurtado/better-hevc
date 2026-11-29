@echo off
setlocal
call "%~1" -no_logo -arch=%~4 -host_arch=%~5 >nul
if errorlevel 1 exit /b 1
pushd "%~2" || exit /b 1
cl /nologo /std:c++17 /utf-8 /EHsc /W4 /O2 /MT /guard:cf /DUNICODE /D_UNICODE /LD "%~dp0Server.cpp" "%~3\BetterHevcDecoder.lib" "%~3\de265.lib" /link /OUT:BetterHevcDesktop.dll /DEF:"%~dp0Server.def" /DELAYLOAD:libde265.dll /DELAY:UNLOAD /DYNAMICBASE /NXCOMPAT delayimp.lib mfplat.lib mfuuid.lib ole32.lib
if errorlevel 1 exit /b 1
cl /nologo /std:c++17 /utf-8 /EHsc /W4 /O2 /MT /guard:cf /DUNICODE /D_UNICODE "%~dp0Probe.cpp" /link /OUT:DesktopProbe.exe /DYNAMICBASE /NXCOMPAT mfplat.lib mfreadwrite.lib mfuuid.lib ole32.lib shell32.lib advapi32.lib
exit /b %errorlevel%
