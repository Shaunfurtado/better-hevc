@echo off
setlocal
call "%~1" -no_logo -arch=%~6 -host_arch=%~7 >nul
if errorlevel 1 exit /b 1
pushd "%~2" || exit /b 1
cl /nologo /std:c++17 /utf-8 /EHsc /W4 /O2 /MT /guard:cf /DUNICODE /D_UNICODE /LD "%~dp0CodecService.cpp" "%~3\BetterHevcDecoder.lib" "%~3\de265.lib" /link /DEF:"%~dp0Service.def" /OUT:"%~4\BetterHevcCodecService.dll" /IMPLIB:"%~2\service.lib" /APPCONTAINER /DYNAMICBASE /NXCOMPAT windowsapp.lib runtimeobject.lib mfplat.lib mfuuid.lib ole32.lib CompPkgSup.lib
if errorlevel 1 exit /b 1
cl /nologo /std:c++17 /utf-8 /EHsc /W4 /O2 /MT /guard:cf /DUNICODE /D_UNICODE "%~dp0ProbeService.cpp" /link /OUT:"%~2\ProbeService.exe" windowsapp.lib runtimeobject.lib mfplat.lib mfuuid.lib ole32.lib
if errorlevel 1 exit /b 1
cl /nologo /std:c++17 /utf-8 /EHsc /W4 /O2 /MT /DUNICODE /D_UNICODE "%~dp0..\decoder\DecoderCheck.cpp" "%~dp0NamedDecoder.cpp" /link /OUT:"%~2\CheckServiceFrames.exe" mfplat.lib mfreadwrite.lib mfuuid.lib ole32.lib bcrypt.lib
if errorlevel 1 exit /b 1
cl /nologo /std:c++17 /utf-8 /EHsc /W4 /O2 /MT /DUNICODE /D_UNICODE "%~dp0CheckDefaultPlayer.cpp" /link /OUT:"%~2\CheckDefaultPlayer.exe" windowsapp.lib runtimeobject.lib d3d11.lib dxgi.lib ole32.lib
if errorlevel 1 exit /b 1
"%WindowsSdkVerBinPath%%~7\makeappx.exe" pack /o /d "%~4" /p "%~5"
exit /b %errorlevel%
