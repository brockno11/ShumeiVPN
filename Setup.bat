@echo off
setlocal
title ShumeiVPN Setup

:: Self-elevate to admin
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Requesting administrator privileges...
    powershell -Command "Start-Process '%~f0' -Verb RunAs -WindowStyle Normal"
    exit /b
)

cd /d "%~dp0"
echo.
echo ============================================
echo   ShumeiVPN - One-Click Setup
echo ============================================
echo.
echo This will set up ShumeiVPN and import your configuration.
echo.

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Setup-ShumeiVPN.ps1"

echo.
echo Setup complete. You can now double-click ShumeiVPN.exe to start.
echo.
pause
