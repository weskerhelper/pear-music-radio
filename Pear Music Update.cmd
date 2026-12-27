@echo off
setlocal
title Pear Music Update
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0pear-music-updater.ps1"
if errorlevel 1 (
  echo.
  echo Update did not complete. Your existing files were kept or restored.
)
echo.
pause
