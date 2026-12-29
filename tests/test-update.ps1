$ErrorActionPreference = 'Stop'

$repositoryRoot = Split-Path -Parent $PSScriptRoot
$updaterPath = Join-Path $repositoryRoot 'bin\javafxupdate-impl.ps1'
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) (
    'javafxhotspot updater test-' + [guid]::NewGuid().ToString('N'))
$updaterSource = Get-Content -LiteralPath $updaterPath -Raw
$sourceRoot = Join-Path $tempRoot 'source\javafxhotspot-1.0.0'
$archivePath = Join-Path $tempRoot 'mock-repository.zip'
$markerPath = Join-Path $tempRoot 'installer-ran.txt'
$testUpdaterPath = Join-Path $tempRoot 'javafxupdate-impl.ps1'
$testRsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider 2048
$previousOS = $env:OS
$previousMarker = $env:JAVAFX_HOTSPOT_UPDATE_TEST_MARKER
$global:javafxHotspotMockArchivePath = $archivePath
$global:javafxHotspotMockSignature = $null
$updaterCommandText = Get-Content -LiteralPath (Join-Path $repositoryRoot 'bin\javafxupdate.cmd') -Raw
if ($updaterCommandText -notmatch 'javafxhotspot-update-' -or
    $updaterCommandText -notmatch 'copy /y "%~dp0javafxupdate-impl\.ps1"') {
    throw 'The updater launcher must copy its PowerShell implementation to a temporary file before execution.'
}
if (-not $updaterSource.Contains("Join-Path `$PSHOME 'pwsh.exe'") -or
    -not $updaterSource.Contains("Join-Path `$PSHOME 'powershell.exe'")) {
    throw 'The updater must relaunch using the executable for the current PowerShell edition.'
}
$publicKeyAssignment = @($updaterSource -split "`r?`n" | Where-Object {
    $_.StartsWith('$releaseSigningPublicKeyXml = ')
}) | Select-Object -First 1
if (-not $publicKeyAssignment) {
    throw 'The updater must pin a release-signing public key.'
}
$testPublicKeyXml = $testRsa.ToXmlString($false)
$testKeyAssignment = "`$releaseSigningPublicKeyXml = '$testPublicKeyXml'"
$updaterSource = $updaterSource.Replace($publicKeyAssignment, $testKeyAssignment)
New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
[System.IO.File]::WriteAllText($testUpdaterPath, $updaterSource)

function Set-MockReleaseSignature {
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $global:javafxHotspotMockSignature = $global:javafxHotspotTestRsa.SignData(
            [System.IO.File]::ReadAllBytes($global:javafxHotspotMockArchivePath), $sha256)
    } finally {
        $sha256.Dispose()
    }
}

try {
    New-Item -ItemType Directory -Path (Join-Path $sourceRoot 'scripts'), (Join-Path $sourceRoot 'bin') -Force | Out-Null
    @'
[System.IO.File]::WriteAllText($env:JAVAFX_HOTSPOT_UPDATE_TEST_MARKER, 'installer-ran')
'@ | Set-Content -LiteralPath (Join-Path $sourceRoot 'install.ps1')
    Set-Content -LiteralPath (Join-Path $sourceRoot 'scripts\common.ps1') -Value '# test'
    Set-Content -LiteralPath (Join-Path $sourceRoot 'javafx-versions.json') -Value '{}'
    Set-Content -LiteralPath (Join-Path $sourceRoot 'bin\javafx.cmd') -Value '@echo off'
    Set-Content -LiteralPath (Join-Path $sourceRoot 'bin\javafx-impl.ps1') -Value '# test'
    Set-Content -LiteralPath (Join-Path $sourceRoot 'bin\javafxc.cmd') -Value '@echo off'
    Set-Content -LiteralPath (Join-Path $sourceRoot 'bin\javafxc-impl.ps1') -Value '# test'
    Set-Content -LiteralPath (Join-Path $sourceRoot 'bin\javafxsetup.cmd') -Value '@echo off'
    Set-Content -LiteralPath (Join-Path $sourceRoot 'bin\javafxsetup-impl.ps1') -Value '# test'
    Set-Content -LiteralPath (Join-Path $sourceRoot 'bin\javafxupdate.cmd') -Value '@echo off'
    Set-Content -LiteralPath (Join-Path $sourceRoot 'bin\javafxupdate-impl.ps1') -Value '# test'

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::CreateFromDirectory(
        $sourceRoot,
        $archivePath,
        [System.IO.Compression.CompressionLevel]::Optimal,
        $true)

    $global:javafxHotspotTestRsa = $testRsa
    Set-MockReleaseSignature

    function Invoke-RestMethod {
        param([string] $Uri, [hashtable] $Headers, [int] $TimeoutSec)

        if ($Uri -ne 'https://api.github.com/repos/Asit666/javafxhotspot/releases/latest' -or
            $TimeoutSec -ne 60) {
            throw "Updater requested unexpected release metadata: $Uri"
        }
        [pscustomobject]@{
            tag_name = 'v1.0.0'
            assets = @(
                [pscustomobject]@{
                    name = 'javafxhotspot-1.0.0.zip'
                    browser_download_url = 'https://example.test/javafxhotspot-1.0.0.zip'
                },
                [pscustomobject]@{
                    name = 'javafxhotspot-1.0.0.zip.sig'
                    browser_download_url = 'https://example.test/javafxhotspot-1.0.0.zip.sig'
                }
            )
        }
    }

    function Invoke-WebRequest {
        param(
            [string] $Uri,
            [string] $OutFile,
            [switch] $UseBasicParsing,
            [int] $TimeoutSec
        )

        if ($TimeoutSec -ne 60) {
            throw "Updater used an unexpected download timeout for '$Uri'."
        }
        if ($Uri -eq 'https://example.test/javafxhotspot-1.0.0.zip') {
            Copy-Item -LiteralPath $global:javafxHotspotMockArchivePath -Destination $OutFile -Force
        } elseif ($Uri -eq 'https://example.test/javafxhotspot-1.0.0.zip.sig') {
            [System.IO.File]::WriteAllBytes($OutFile, $global:javafxHotspotMockSignature)
        } else {
            throw "Updater requested an unexpected release asset URL: $Uri"
        }
    }

    $env:OS = 'Windows_NT'
    $env:JAVAFX_HOTSPOT_UPDATE_TEST_MARKER = $markerPath
    & $testUpdaterPath
    if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf) -or
        (Get-Content -LiteralPath $markerPath -Raw) -ne 'installer-ran') {
        throw 'Updater did not invoke the installer from a complete signed release archive.'
    }

    Remove-Item -LiteralPath $markerPath -Force
    $validArchive = [System.IO.File]::ReadAllBytes($archivePath)
    [System.IO.File]::WriteAllBytes($archivePath, $validArchive + [byte] 0x41)
    $invalidSignatureFailure = $null
    try {
        & $testUpdaterPath
    } catch {
        $invalidSignatureFailure = $_.Exception.Message
    }
    if ($invalidSignatureFailure -notmatch 'signature is invalid' -or
        (Test-Path -LiteralPath $markerPath)) {
        throw 'Updater did not reject a tampered release archive before running its installer.'
    }

    [System.IO.File]::WriteAllBytes($archivePath, $validArchive)
    Remove-Item -LiteralPath $archivePath -Force
    $maliciousArchive = [System.IO.Compression.ZipFile]::Open(
        $archivePath,
        [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        $null = $maliciousArchive.CreateEntry('javafxhotspot-main/../escape.txt')
    } finally {
        $maliciousArchive.Dispose()
    }
    Set-MockReleaseSignature

    $unsafeArchiveFailure = $null
    try {
        & $testUpdaterPath
    } catch {
        $unsafeArchiveFailure = $_.Exception.Message
    }
    if ($unsafeArchiveFailure -notmatch 'Unsafe path' -or
        (Test-Path -LiteralPath $markerPath)) {
        throw 'Updater did not reject an archive containing a path traversal entry before running its installer.'
    }
} finally {
    $env:OS = $previousOS
    $env:JAVAFX_HOTSPOT_UPDATE_TEST_MARKER = $previousMarker
    Remove-Item Function:\Invoke-WebRequest -ErrorAction SilentlyContinue
    Remove-Item Function:\Invoke-RestMethod -ErrorAction SilentlyContinue
    Remove-Variable -Name javafxHotspotMockArchivePath -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable -Name javafxHotspotMockSignature -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable -Name javafxHotspotTestRsa -Scope Global -ErrorAction SilentlyContinue
    $testRsa.Dispose()
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force
    }
}

Write-Host 'Signed JavaFX Hotspot update tests passed.'
