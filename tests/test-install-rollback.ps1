$ErrorActionPreference = 'Stop'
$repositoryRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $repositoryRoot 'scripts\common.ps1')
. (Join-Path $PSScriptRoot 'test-helpers.ps1')

$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('javafxhotspot installer rollback-' + [guid]::NewGuid().ToString('N'))
$sourceSdk = Join-Path $testRoot 'javafx-sdk-27.0.1.1'
$sourceLib = Join-Path $sourceSdk 'lib'
$sourceBin = Join-Path $sourceSdk 'bin'
$archivePath = Join-Path $testRoot 'mock-sdk.zip'
$fakeJdkBin = Join-Path $testRoot 'jdk\bin'
$previousPath = $env:PATH
$previousJavaHome = $env:JAVA_HOME
$previousPathToFx = $env:PATH_TO_FX
$previousLocalAppData = $env:LOCALAPPDATA
$previousOs = $env:OS
$previousUserPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$previousUserPathToFx = [Environment]::GetEnvironmentVariable('PATH_TO_FX', 'User')

try {
    New-Item -ItemType Directory -Path $sourceLib, $sourceBin, $fakeJdkBin -Force | Out-Null
    foreach ($jarName in @('javafx.base.jar', 'javafx.graphics.jar', 'javafx.controls.jar', 'javafx.fxml.jar')) {
        New-TestJavaFxJar -Path (Join-Path $sourceLib $jarName) -Version '27.0.1.1'
    }
    foreach ($libraryName in @('glass.dll', 'javafx_font.dll', 'javafx_iio.dll', 'prism_d3d.dll', 'prism_sw.dll')) {
        Set-Content -LiteralPath (Join-Path $sourceBin $libraryName) -Value 'test'
    }

    @'
@echo off
if "%1"=="-version" (
  echo openjdk version "25.0.1" 1>&2
) else if "%1"=="-XshowSettings:properties" (
  echo os.arch = amd64 1>&2
)
exit /b 0
'@ | Set-Content -LiteralPath (Join-Path $fakeJdkBin 'java.cmd') -Encoding ASCII
    @'
@echo off
echo javac 25.0.1 1>&2
exit /b 0
'@ | Set-Content -LiteralPath (Join-Path $fakeJdkBin 'javac.cmd') -Encoding ASCII

    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory(
        $sourceSdk,
        $archivePath,
        [System.IO.Compression.CompressionLevel]::Optimal,
        $true)
    $global:mockSdkArchive = $archivePath
    $global:mockSdkHash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash
    $global:mockMoveMode = $null
    $global:mockInstallRoot = $null

    function global:Invoke-WebRequest {
        [CmdletBinding()]
        param(
            [string] $Uri,
            [string] $OutFile,
            [switch] $UseBasicParsing
        )
        if ($OutFile) {
            Copy-Item -LiteralPath $global:mockSdkArchive -Destination $OutFile -Force
            return
        }
        [pscustomobject]@{ Content = $global:mockSdkHash }
    }

    function global:Move-Item {
        [CmdletBinding()]
        param(
            [string] $LiteralPath,
            [string] $Destination,
            [switch] $Force
        )
        if ($global:mockMoveMode -eq 'fail-first-publication' -and
            $LiteralPath -match '\\payload\\bin\\javafxc\.cmd$' -and
            $Destination -eq (Join-Path $global:mockInstallRoot 'bin\javafxc.cmd')) {
            throw 'Simulated command publication failure after SDK replacement.'
        }
        if ($global:mockMoveMode -eq 'fail-restoration' -and
            $LiteralPath -match '\\payload\\bin\\javafx\.cmd$' -and
            $Destination -eq (Join-Path $global:mockInstallRoot 'bin\javafx.cmd')) {
            throw 'Simulated command publication failure after replacing an old file.'
        }
        if ($global:mockMoveMode -eq 'fail-restoration' -and
            (Split-Path -Leaf $LiteralPath) -eq 'file-000' -and
            (Split-Path -Leaf (Split-Path -Parent $LiteralPath)) -eq 'backup' -and
            $Destination -eq (Join-Path $global:mockInstallRoot 'bin\javafxc.cmd')) {
            throw 'Simulated failure restoring the original command file.'
        }
        Microsoft.PowerShell.Management\Move-Item -LiteralPath $LiteralPath `
            -Destination $Destination -Force:$Force -ErrorAction Stop
    }

    $env:OS = 'Windows_NT'
    $env:PATH = $fakeJdkBin + ';' + $previousPath
    $env:JAVA_HOME = Split-Path -Parent $fakeJdkBin
    [Environment]::SetEnvironmentVariable('PATH_TO_FX', $null, 'User')

    # A first-time install must remove a newly installed SDK if later publication fails.
    $firstLocalAppData = Join-Path $testRoot 'first-install'
    New-Item -ItemType Directory -Path $firstLocalAppData -Force | Out-Null
    $env:LOCALAPPDATA = $firstLocalAppData
    $global:mockInstallRoot = Join-Path $firstLocalAppData 'JavaFXHotspot'
    $global:mockMoveMode = 'fail-first-publication'
    $firstInstallFailure = $null
    try {
        & (Join-Path $repositoryRoot 'install.ps1')
    } catch {
        $firstInstallFailure = $_.Exception.Message
    }
    $firstSdkRoot = Join-Path $global:mockInstallRoot 'sdk\javafx-27.0.1.1-windows-x64'
    if (-not $firstInstallFailure -or (Test-Path -LiteralPath $firstSdkRoot)) {
        throw 'A failed first-time publication must roll back and remove the newly installed SDK.'
    }

    # If old-file restoration fails, the install transaction must retain its recovery backup.
    $repairLocalAppData = Join-Path $testRoot 'existing-install'
    $env:LOCALAPPDATA = $repairLocalAppData
    $global:mockInstallRoot = Join-Path $repairLocalAppData 'JavaFXHotspot'
    $sdkRoot = Join-Path $global:mockInstallRoot 'sdk\javafx-27.0.1.1-windows-x64'
    $sdkLib = Join-Path $sdkRoot 'lib'
    $sdkBin = Join-Path $sdkRoot 'bin'
    $commandBin = Join-Path $global:mockInstallRoot 'bin'
    New-Item -ItemType Directory -Path $sdkLib, $sdkBin, $commandBin -Force | Out-Null
    foreach ($jarName in @('javafx.base.jar', 'javafx.graphics.jar', 'javafx.controls.jar', 'javafx.fxml.jar')) {
        New-TestJavaFxJar -Path (Join-Path $sdkLib $jarName) -Version '27.0.1.1'
    }
    foreach ($libraryName in @('glass.dll', 'javafx_font.dll', 'javafx_iio.dll', 'prism_d3d.dll', 'prism_sw.dll')) {
        Set-Content -LiteralPath (Join-Path $sdkBin $libraryName) -Value 'test'
    }
    Set-Content -LiteralPath (Join-Path $sdkRoot 'javafx-version.txt') -Value '27.0.1.1' -NoNewline
    $existingSdkJars = [ordered]@{}
    foreach ($jarName in @('javafx.base.jar', 'javafx.graphics.jar', 'javafx.controls.jar', 'javafx.fxml.jar')) {
        $existingSdkJars[$jarName] = (Get-FileHash -LiteralPath (Join-Path $sdkLib $jarName) -Algorithm SHA256).Hash
    }
    $existingSdkNativeLibraries = [ordered]@{}
    foreach ($libraryName in @('glass.dll', 'javafx_font.dll', 'javafx_iio.dll', 'prism_d3d.dll', 'prism_sw.dll')) {
        $existingSdkNativeLibraries[$libraryName] = (
            Get-FileHash -LiteralPath (Join-Path $sdkBin $libraryName) -Algorithm SHA256
        ).Hash
    }
    [pscustomobject]@{
        Version = '27.0.1.1'
        Jars = $existingSdkJars
        NativeLibraries = $existingSdkNativeLibraries
    } | ConvertTo-Json -Depth 4 |
        Set-Content -LiteralPath (Join-Path $sdkRoot 'javafx-sdk-integrity.json')
    $oldCommand = Join-Path $commandBin 'javafxc.cmd'
    Set-Content -LiteralPath $oldCommand -Value 'old launcher'
    $global:mockMoveMode = 'fail-restoration'
    $global:mockSdkArchive = $null
    $global:mockSdkHash = $null
    $repairInstallFailure = $null
    try {
        & (Join-Path $repositoryRoot 'install.ps1')
    } catch {
        $repairInstallFailure = $_.Exception.Message
    }
    $recoveryMatch = if ($repairInstallFailure) {
        [regex]::Match($repairInstallFailure, "recovery files remain at '([^']+)'")
    } else {
        $null
    }
    if (-not $repairInstallFailure -or -not $recoveryMatch.Success) {
        throw 'A failed file rollback must report the retained transaction recovery directory.'
    }
    $transactionRoot = $recoveryMatch.Groups[1].Value
    $recoveryFile = Join-Path $transactionRoot 'backup\file-000'
    if (-not (Test-Path -LiteralPath $recoveryFile -PathType Leaf) -or
        (Get-Content -LiteralPath $recoveryFile -Raw) -notmatch 'old launcher') {
        throw 'The installer deleted or lost the only recoverable copy of the previous command file.'
    }

    Write-Host 'Installer SDK rollback and retained recovery backup tests passed.'
} finally {
    function global:Remove-JavaFxInstallerTestMocks {
        Remove-Item Function:\Invoke-WebRequest -Force -ErrorAction SilentlyContinue
        Remove-Item Function:\Move-Item -Force -ErrorAction SilentlyContinue
        Remove-Item Function:\Remove-JavaFxInstallerTestMocks -Force -ErrorAction SilentlyContinue
    }
    Remove-JavaFxInstallerTestMocks
    Remove-Variable mockSdkArchive, mockSdkHash, mockMoveMode, mockInstallRoot -Scope Global -ErrorAction SilentlyContinue
    $env:PATH = $previousPath
    $env:JAVA_HOME = $previousJavaHome
    $env:PATH_TO_FX = $previousPathToFx
    $env:LOCALAPPDATA = $previousLocalAppData
    $env:OS = $previousOs
    [Environment]::SetEnvironmentVariable('Path', $previousUserPath, 'User')
    [Environment]::SetEnvironmentVariable('PATH_TO_FX', $previousUserPathToFx, 'User')
    if (Test-Path -LiteralPath $testRoot) {
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}
