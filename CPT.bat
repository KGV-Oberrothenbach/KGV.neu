@echo off
setlocal EnableExtensions DisableDelayedExpansion

pwsh.exe -NoLogo -NoProfile -File "%~dp0tools\Git\Invoke-KgvGitWorkflow.ps1" -Mode Cpt

set "CPT_RESULT=%ERRORLEVEL%"
pause
exit /b %CPT_RESULT%
