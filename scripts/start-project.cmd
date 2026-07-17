@echo off
setlocal

set "SCRIPT_DIR=%~dp0"
set "PS_SCRIPT=%SCRIPT_DIR%start-project.ps1"

if not exist "%PS_SCRIPT%" (
  echo Script not found: %PS_SCRIPT%
  exit /b 1
)

if "%~1"=="" (
  echo Usage: %~nx0 ^<projectKey^>
  echo Example: %~nx0 authm-center
  echo.
  powershell -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -ListProjects
  exit /b 1
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -ProjectKey "%~1"
exit /b %ERRORLEVEL%
