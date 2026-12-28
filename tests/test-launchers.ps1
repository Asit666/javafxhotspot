$ErrorActionPreference = 'Stop'

$repositoryRoot = Split-Path -Parent $PSScriptRoot
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('javafxhotspot launcher test-' + [guid]::NewGuid().ToString('N'))
$fakeTools = Join-Path $tempRoot 'tools'
$launcherRoot = Join-Path $tempRoot 'launchers'
$launchLog = Join-Path $tempRoot 'launcher-arguments.txt'
$previousPath = $env:PATH
$previousSystemRoot = $env:SystemRoot
$previousLaunchLog = $env:JAVAFX_LAUNCHER_TEST_LOG
$previousLaunchExit = $env:JAVAFX_LAUNCHER_TEST_EXIT

try {
    New-Item -ItemType Directory -Path $fakeTools, $launcherRoot -Force | Out-Null
    @'
@echo off
>>"%JAVAFX_LAUNCHER_TEST_LOG%" echo %*
exit /b %JAVAFX_LAUNCHER_TEST_EXIT%
'@ | Set-Content -LiteralPath (Join-Path $fakeTools 'pwsh.cmd') -Encoding ASCII
    $env:JAVAFX_LAUNCHER_TEST_LOG = $launchLog
    $env:JAVAFX_LAUNCHER_TEST_EXIT = '0'
    $env:SystemRoot = Join-Path $tempRoot 'no-windows-powershell'
    $env:PATH = $fakeTools + ';' + (Join-Path $env:WINDIR 'System32')

    foreach ($launcher in @('javafx.cmd', 'javafxc.cmd', 'javafxsetup.cmd', 'javafxupdate.cmd')) {
        Copy-Item -LiteralPath (Join-Path $repositoryRoot "bin\$launcher") -Destination $launcherRoot
        $implementation = [System.IO.Path]::GetFileNameWithoutExtension($launcher) + '-impl.ps1'
        if ($launcher -eq 'javafx.cmd') {
            $implementation = 'javafx-impl.ps1'
        }
        Set-Content -LiteralPath (Join-Path $launcherRoot $implementation) -Value '# launcher test'
    }

    foreach ($launcher in @('javafx.cmd', 'javafxc.cmd', 'javafxsetup.cmd', 'javafxupdate.cmd')) {
        $startIndex = if (Test-Path -LiteralPath $launchLog) {
            (Get-Content -LiteralPath $launchLog).Count
        } else {
            0
        }
        & (Join-Path $launcherRoot $launcher) launcher-argument
        if ($LASTEXITCODE -ne 0) {
            throw "$launcher failed to fall back to the pwsh command on PATH."
        }
        $loggedLines = @(Get-Content -LiteralPath $launchLog)
        if ($loggedLines.Count -ne ($startIndex + 1) -or
            $loggedLines[-1] -notmatch '-NoProfile -ExecutionPolicy Bypass -File ' -or
            $loggedLines[-1] -notmatch 'launcher-argument') {
            throw "$launcher did not pass PowerShell execution arguments through to pwsh."
        }
    }

    $env:JAVAFX_LAUNCHER_TEST_EXIT = '23'
    & (Join-Path $launcherRoot 'javafx.cmd') launcher-argument
    if ($LASTEXITCODE -ne 23) {
        throw "The command launcher did not preserve pwsh's exit code; expected 23, got $LASTEXITCODE."
    }

    $updateLog = @(Get-Content -LiteralPath $launchLog)[3]
    if ($updateLog -notmatch '-File ".*javafxhotspot-update-.*\.ps1" launcher-argument$') {
        throw "The updater launcher did not execute its temporary self-copy through pwsh. Arguments: '$updateLog'."
    }

    Write-Host 'PowerShell 7 fallback launcher tests passed.'
    $global:LASTEXITCODE = 0
} finally {
    $env:PATH = $previousPath
    $env:SystemRoot = $previousSystemRoot
    $env:JAVAFX_LAUNCHER_TEST_LOG = $previousLaunchLog
    $env:JAVAFX_LAUNCHER_TEST_EXIT = $previousLaunchExit
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force
    }
}
