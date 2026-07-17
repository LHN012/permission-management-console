@echo off
setlocal
cd /d "%~dp0"
call "server\run-dashboard.cmd" %*
exit /b %ERRORLEVEL%
