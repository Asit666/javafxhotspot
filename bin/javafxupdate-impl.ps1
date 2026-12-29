[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

if ($env:OS -ne 'Windows_NT') {
    throw 'The updater currently supports Windows only.'
}

if (-not $env:JAVAFX_HOTSPOT_UPDATE_HELPER -and
    -not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
    $managedUpdaterBin = Join-Path $env:LOCALAPPDATA 'JavaFXHotspot\bin'
    $currentUpdaterBin = [System.IO.Path]::GetFullPath($PSScriptRoot)
    $shouldUseHelper = $currentUpdaterBin.Equals(
        [System.IO.Path]::GetFullPath($managedUpdaterBin),
        [System.StringComparison]::OrdinalIgnoreCase)
} else {
    $shouldUseHelper = $false
}
if ($shouldUseHelper) {
    $helperRoot = Join-Path ([System.IO.Path]::GetTempPath()) (
        'javafxhotspot-update-helper-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $helperRoot -Force | Out-Null
    $helperScript = Join-Path $helperRoot 'javafxupdate-impl.ps1'
    Copy-Item -LiteralPath $PSCommandPath -Destination $helperScript -Force
    try {
        $env:JAVAFX_HOTSPOT_UPDATE_HELPER = '1'
        $powerShellExecutable = if ($PSVersionTable.PSEdition -eq 'Core') {
            Join-Path $PSHOME 'pwsh.exe'
        } else {
            Join-Path $PSHOME 'powershell.exe'
        }
        if (-not (Test-Path -LiteralPath $powerShellExecutable -PathType Leaf)) {
            throw "Could not find the current PowerShell executable at '$powerShellExecutable'."
        }
        & $powerShellExecutable -NoProfile -ExecutionPolicy Bypass -File $helperScript
        exit $LASTEXITCODE
    } finally {
        $env:JAVAFX_HOTSPOT_UPDATE_HELPER = $null
        Remove-Item -LiteralPath $helperRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$latestReleaseApi = 'https://api.github.com/repos/Asit666/javafxhotspot/releases/latest'
$releaseSigningPublicKeyXml = '<RSAKeyValue><Modulus>pVVl11/1sfLPGzCl5y0wKb+7/p8YkHpt1RyvJ1ydKPkF/4PQmUHK+qExzn4/JW1wCUfLTP53deEy15e6snr5ex48AZC1CQZ15YT/6f/1BQd7MgoKgInaSXJg8P2n7MjUTYM0NaKku6AF0QmzW7v9IT73Wt9FbJunwq3l4d5gtL40A2Tfs/pxpAFypO7kKlTEi02gCVR8eX8Gn2m/Nfs/MRR4kDOD6WVhsGKWNIm4mWZMpJUoK2bDTOcy4YVIfegsEKSPkWQWx+CHFKWKgeXW4zqQjK+7qpYpxAR0gB5jykAlUiA1zFfupS29f4+q+sXzq+6i/eH+igixBXAJzvi9xxSSRLaar3YthAAWzkjTWu/GIU0ilASRjsIuDWB9d4zTCBBUXimmzrF2Ofdb1nIV2Fvh0HSsC7zAn32aHEcFToLRuUjIjjMPH1QFYrxSMtZtkL6hFrJkATBmkKcP3qrPxQ/s3KbDvItkMEeL65xLBpuxiyhDaY7+9ddMO8CEkret</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>'
$temporaryRoot = Join-Path ([System.IO.Path]::GetTempPath()) (
    'javafxhotspot-update-' + [guid]::NewGuid().ToString('N'))
$archivePath = Join-Path $temporaryRoot 'javafxhotspot-release.zip'
$signaturePath = Join-Path $temporaryRoot 'javafxhotspot-release.zip.sig'
$extractPath = Join-Path $temporaryRoot 'extract'
$requiredFiles = @(
    'install.ps1',
    'scripts\common.ps1',
    'javafx-versions.json',
    'bin\javafx.cmd',
    'bin\javafx-impl.ps1',
    'bin\javafxc.cmd',
    'bin\javafxc-impl.ps1',
    'bin\javafxsetup.cmd',
    'bin\javafxsetup-impl.ps1',
    'bin\javafxupdate.cmd',
    'bin\javafxupdate-impl.ps1'
)

try {
    New-Item -ItemType Directory -Path $extractPath -Force | Out-Null
    Write-Host 'Checking for a signed JavaFX Hotspot release on GitHub...'
    $release = Invoke-RestMethod -Uri $latestReleaseApi -Headers @{ 'User-Agent' = 'JavaFXHotspot-Updater' } -TimeoutSec 60
    if (-not $release.tag_name -or @($release.assets).Count -eq 0) {
        throw 'GitHub did not return a published release with downloadable assets.'
    }
    $version = ($release.tag_name -replace '^v', '') -replace '[^A-Za-z0-9._-]', '-'
    $archiveAssetName = "javafxhotspot-$version.zip"
    $signatureAssetName = "$archiveAssetName.sig"
    $archiveAsset = @($release.assets | Where-Object { $_.name -eq $archiveAssetName })
    $signatureAsset = @($release.assets | Where-Object { $_.name -eq $signatureAssetName })
    if ($archiveAsset.Count -ne 1 -or $signatureAsset.Count -ne 1) {
        throw "Release '$($release.tag_name)' is missing its unique archive or detached signature asset."
    }

    Invoke-WebRequest -Uri $archiveAsset[0].browser_download_url -OutFile $archivePath `
        -UseBasicParsing -TimeoutSec 60
    Invoke-WebRequest -Uri $signatureAsset[0].browser_download_url -OutFile $signaturePath `
        -UseBasicParsing -TimeoutSec 60

    $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider
    try {
        $rsa.FromXmlString($releaseSigningPublicKeyXml)
        $signature = [System.IO.File]::ReadAllBytes($signaturePath)
        $sha256 = [System.Security.Cryptography.SHA256]::Create()
        try {
            if (-not $rsa.VerifyData([System.IO.File]::ReadAllBytes($archivePath), $sha256, $signature)) {
                throw 'The downloaded release archive signature is invalid; the installer was not started.'
            }
        } finally {
            $sha256.Dispose()
        }
    } finally {
        $rsa.Dispose()
    }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead($archivePath)
    try {
        foreach ($entry in $archive.Entries) {
            $entryPath = $entry.FullName.Replace('\', '/')
            if ($entryPath.StartsWith('/') -or
                $entryPath -match '(^|/)\.\.(/|$)' -or
                $entryPath -match '(^|/)[A-Za-z]:($|/)' -or
                $entryPath.Contains([char] 0)) {
                throw "Unsafe path in the downloaded JavaFX Hotspot archive: '$($entry.FullName)'."
            }
        }
    } finally {
        $archive.Dispose()
    }

    Expand-Archive -LiteralPath $archivePath -DestinationPath $extractPath -Force
    $repositoryRoot = Join-Path $extractPath "javafxhotspot-$version"
    if (-not (Test-Path -LiteralPath $repositoryRoot -PathType Container)) {
        throw "The signed release archive did not contain the expected 'javafxhotspot-$version' folder."
    }

    $missingFiles = @($requiredFiles | Where-Object {
        -not (Test-Path -LiteralPath (Join-Path $repositoryRoot $_) -PathType Leaf)
    })
    if ($missingFiles.Count -gt 0) {
        throw "The downloaded archive is incomplete. Missing required file(s): $($missingFiles -join ', ')."
    }

    Write-Host 'Updating JavaFX Hotspot commands and the compatible JavaFX SDK...'
    & (Join-Path $repositoryRoot 'install.ps1')
    Write-Host 'JavaFX Hotspot update completed. Open a new terminal to use the updated commands.'
} catch {
    throw "JavaFX Hotspot update failed: $($_.Exception.Message)"
} finally {
    if (Test-Path -LiteralPath $temporaryRoot -PathType Container) {
        try {
            Remove-Item -LiteralPath $temporaryRoot -Recurse -Force -ErrorAction Stop
        } catch {
            Write-Warning "Could not remove the temporary JavaFX Hotspot update folder '$temporaryRoot': $($_.Exception.Message)"
        }
    }
}
