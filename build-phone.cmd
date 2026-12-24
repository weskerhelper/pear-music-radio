@echo off
setlocal
where cl >nul 2>nul
if errorlevel 1 (
  echo Open an x64 Native Tools Command Prompt for Visual Studio, then run this file.
  exit /b 1
)
if not exist build mkdir build
cl /nologo /std:c++17 /EHsc /O2 /LD /MD /Fo:build\phone_bridge.obj /Fe:build\pear_phone_bridge.asi phone\phone_bridge.cpp /link /OUT:build\pear_phone_bridge.asi
if errorlevel 1 exit /b 1
echo Built build\pear_phone_bridge.asi
