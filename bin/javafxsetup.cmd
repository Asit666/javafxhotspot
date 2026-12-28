@echo off
setlocal
set "_javafx_powershell=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%_javafx_powershell%" set "_javafx_powershell="
if not defined _javafx_powershell (
  for %%P in (powershell pwsh) do (
    if not defined _javafx_powershell (
      "%WINDIR%\System32\where.exe" %%P >nul 2>&1
      if not errorlevel 1 set "_javafx_powershell=%%P"
    )
  )
)
if not defined _javafx_powershell (
  echo JavaFX Hotspot requires Windows PowerShell 5.1 or PowerShell 7 on PATH. 1>&2
  endlocal
  exit /b 9009
)
"%_javafx_powershell%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0javafxsetup-impl.ps1" %*
exit /b %ERRORLEVEL%
