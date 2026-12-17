@echo off
powershell.exe -NoProfile -NonInteractive -File "%~dp0Get-FoundryCredential.ps1" %*
exit /b %errorlevel%
