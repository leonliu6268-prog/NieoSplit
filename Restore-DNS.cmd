@echo off
setlocal
set "NIEO_TOOL=%~dp0Dns.ps1"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -Command "Start-Process -Verb RunAs -FilePath ($env:SystemRoot+'\System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList ('-NoProfile -ExecutionPolicy RemoteSigned -File '+[char]34+$env:NIEO_TOOL+[char]34+' -Mode Remove')"
if errorlevel 1 pause
