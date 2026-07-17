@echo off
setlocal
cd /d "%~dp0.."
powershell -NoProfile -ExecutionPolicy Bypass -File "server\run-dashboard.ps1" %*
exit /b %ERRORLEVEL%
