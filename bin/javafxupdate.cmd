@echo off
set "_javafxupdate_helper=%TEMP%\javafxhotspot-update-%RANDOM%-%RANDOM%.ps1"
copy /y "%~dp0javafxupdate-impl.ps1" "%_javafxupdate_helper%" >nul
if errorlevel 1 (
  echo JavaFX Hotspot updater could not prepare its temporary script.
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%_javafxupdate_helper%" %*
set "_javafxupdate_exit=%ERRORLEVEL%"
del /q "%_javafxupdate_helper%" >nul 2>&1
exit /b %_javafxupdate_exit%
