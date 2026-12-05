@echo off
rem Re-enables the discrete graphics card that was disabled for the flash (asks for administrator approval).
net session >nul 2>&1
if errorlevel 1 (
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0enable-gpu.ps1"
pause
