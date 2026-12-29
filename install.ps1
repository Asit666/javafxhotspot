[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'scripts\common.ps1')

if ($env:OS -ne 'Windows_NT') {
    throw 'The installer currently supports Windows only.'
}

$jdk = Get-CurrentJdk
$release = Get-CompatibleJavaFxRelease -JdkMajor $jdk.Major
if ([string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
    throw 'Windows did not provide LOCALAPPDATA. Sign in with a Windows user account and run the installer again.'
}
$installRoot = Join-Path $env:LOCALAPPDATA 'JavaFXHotspot'
$sdkRoot = Join-Path $installRoot ("sdk\javafx-" + $release.version + "-windows-x64")
$sdkLib = Join-Path $sdkRoot 'lib'
$requiredSdkJars = @('javafx.base.jar', 'javafx.graphics.jar', 'javafx.controls.jar', 'javafx.fxml.jar')
$requiredSdkNativeLibraries = @('glass.dll', 'javafx_font.dll', 'javafx_iio.dll', 'prism_d3d.dll', 'prism_sw.dll')
$bin = Join-Path $installRoot 'bin'
$backupSdkRoot = $null
$sdkWasReplaced = $false
$verifiedArchiveSha256 = $null

foreach ($directoryToCheck in @(
    $installRoot,
    $bin,
    (Join-Path $installRoot 'scripts'),
    (Join-Path $installRoot 'sdk'),
    $sdkRoot,
    $sdkLib,
    (Join-Path $sdkRoot 'bin')
)) {
    if (Test-Path -LiteralPath $directoryToCheck) {
        $directoryItem = Get-Item -LiteralPath $directoryToCheck -Force
        if ($directoryItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "Refusing to install through linked directory '$directoryToCheck'. Remove or inspect the link before retrying."
        }
    }
}
foreach ($libraryName in $requiredSdkNativeLibraries) {
    $libraryPath = Join-Path $sdkRoot ("bin\" + $libraryName)
    if (Test-Path -LiteralPath $libraryPath) {
        $libraryItem = Get-Item -LiteralPath $libraryPath -Force
        if ($libraryItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "Refusing to use linked JavaFX native library '$libraryPath'."
        }
    }
}

Write-Host "Detected JDK $($jdk.Major) ($($jdk.Architecture))."
Write-Host "Selected JavaFX $($release.version) (minimum JDK $($release.minimumJdk))."

$invalidInstalledJars = @()
$invalidInstalledLibraries = @()
$baseJarVersion = $null
$unverifiableInstalledJars = @()
foreach ($jarName in $requiredSdkJars) {
    $jarPath = Join-Path $sdkLib $jarName
    $jar = Get-Item -LiteralPath $jarPath -Force -ErrorAction SilentlyContinue
    if (-not $jar -or $jar.Length -le 0) {
        $invalidInstalledJars += $jarName
        continue
    }
    if ($jar.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        $invalidInstalledJars += "$jarName (linked file)"
        continue
    }
    try {
        $jarVersion = Get-JavaFxJarVersion -JarPath $jarPath
        if ($jarVersion) {
            if ($jarVersion -ne $release.version) {
                $invalidInstalledJars += "$jarName (expected JavaFX $($release.version), found $jarVersion)"
            }
            if ($jarName -eq 'javafx.base.jar') {
                $baseJarVersion = $jarVersion
            }
        } else {
            $unverifiableInstalledJars += $jarName
        }
    } catch {
        $invalidInstalledJars += "$jarName (unreadable archive or version metadata)"
    }
}
foreach ($libraryName in $requiredSdkNativeLibraries) {
    $libraryPath = Join-Path $sdkRoot ("bin\" + $libraryName)
    $library = Get-Item -LiteralPath $libraryPath -ErrorAction SilentlyContinue
    if (-not $library -or $library.Length -le 0) {
        $invalidInstalledLibraries += $libraryName
    }
}
$versionMetadata = Test-JavaFxSdkVersionMetadata -SdkPath $sdkLib -ExpectedVersion $release.version
$integrityMetadata = Test-JavaFxSdkJarIntegrityMetadata -SdkPath $sdkLib `
    -ExpectedVersion $release.version -RequiredJars $requiredSdkJars `
    -RequiredNativeLibraries $requiredSdkNativeLibraries
if (-not $integrityMetadata.Exists) {
    $invalidInstalledJars += 'javafx-sdk-integrity.json (missing integrity metadata)'
}
if ($integrityMetadata.Exists -and -not $integrityMetadata.Matches) {
    $invalidInstalledJars += "javafx-sdk-integrity.json ($($integrityMetadata.Failures -join ', '))"
}
if ($unverifiableInstalledJars.Count -gt 0 -and -not $integrityMetadata.Matches) {
    $invalidInstalledJars += "$($unverifiableInstalledJars -join ', ') (embedded versions unavailable and SDK integrity could not be verified)"
}
if ($versionMetadata.Found -and -not $versionMetadata.Matches) {
    $invalidInstalledJars += "javafx-version.txt (expected $($release.version), found $($versionMetadata.Found))"
} elseif (-not $versionMetadata.Found -and $baseJarVersion -ne $release.version) {
    $invalidInstalledJars += "javafx-version.txt (missing and JavaFX base JAR version could not be verified)"
}
if ($invalidInstalledJars.Count -gt 0 -or $invalidInstalledLibraries.Count -gt 0) {
    $downloadBase = "https://download2.gluonhq.com/openjfx/$($release.version)"
    $archiveName = "openjfx-$($release.version)_windows-x64_bin-sdk.zip"
    $archiveUri = "$downloadBase/$archiveName"
    $checksumUri = "$archiveUri.sha256"
    $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("javafxhotspot-" + [guid]::NewGuid().ToString('N'))
    $archivePath = Join-Path $tempRoot $archiveName
    $extractPath = Join-Path $tempRoot 'extract'

    try {
        New-Item -ItemType Directory -Path $tempRoot, $extractPath -Force | Out-Null
        Write-Host "Downloading JavaFX SDK from Gluon..."
        Invoke-WebRequest -Uri $archiveUri -OutFile $archivePath -UseBasicParsing
        $checksumResponse = Invoke-WebRequest -Uri $checksumUri -UseBasicParsing
        $checksumText = if ($checksumResponse.Content -is [byte[]]) {
            [System.Text.Encoding]::UTF8.GetString($checksumResponse.Content)
        } else {
            [string] $checksumResponse.Content
        }
        $checksumMatch = [regex]::Match($checksumText, '(?i)\b([0-9a-f]{64})\b')
        if (-not $checksumMatch.Success) {
            throw "Gluon did not return a valid SHA-256 checksum for $archiveName."
        }

        $actualHash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash
        if ($actualHash -ne $checksumMatch.Groups[1].Value.ToUpperInvariant()) {
            throw "The JavaFX SDK checksum did not match. The downloaded archive was not installed."
        }
        $verifiedArchiveSha256 = $actualHash.ToUpperInvariant()

        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [System.IO.Compression.ZipFile]::OpenRead($archivePath)
        try {
            foreach ($entry in $zip.Entries) {
                $entryPath = $entry.FullName.Replace('\', '/')
                if ($entryPath.StartsWith('/') -or
                    $entryPath -match '(^|/)\.\.(/|$)' -or
                    $entryPath -match '(^|/)[A-Za-z]:($|/)' -or
                    $entryPath.Contains([char] 0)) {
                    throw "Unsafe path in JavaFX SDK archive: $($entry.FullName)"
                }
            }
        } finally {
            $zip.Dispose()
        }

        Expand-Archive -LiteralPath $archivePath -DestinationPath $extractPath -Force
        $extractedLib = Join-Path $extractPath ("javafx-sdk-$($release.version)\lib")
        $extractedBin = Join-Path $extractPath ("javafx-sdk-$($release.version)\bin")
        $missingJars = @()
        $invalidJars = @()
        $missingLibraries = @()
        foreach ($jarName in $requiredSdkJars) {
            $jarPath = Join-Path $extractedLib $jarName
            $jar = Get-Item -LiteralPath $jarPath -ErrorAction SilentlyContinue
            if (-not $jar -or $jar.Length -le 0) {
                $missingJars += $jarName
                continue
            }
            try {
                Test-JavaFxJarArchive -JarPath $jarPath
            } catch {
                $invalidJars += "$jarName (unreadable archive)"
            }
        }
        if ($missingJars.Count -eq 0 -and $invalidJars.Count -eq 0) {
            $downloadedVersionCheck = Test-JavaFxSdkJarVersions -SdkPath $extractedLib `
                -ExpectedVersion $release.version -RequiredJars $requiredSdkJars
            $invalidJars += $downloadedVersionCheck.Mismatches
        }
        foreach ($libraryName in $requiredSdkNativeLibraries) {
            $libraryPath = Join-Path $extractedBin $libraryName
            $library = Get-Item -LiteralPath $libraryPath -ErrorAction SilentlyContinue
            if (-not $library -or $library.Length -le 0) {
                $missingLibraries += $libraryName
            }
        }
        if ($missingJars.Count -gt 0 -or $invalidJars.Count -gt 0 -or $missingLibraries.Count -gt 0) {
            $missingDetails = @()
            if ($missingJars.Count -gt 0) {
                $missingDetails += "missing or empty JAR(s): $($missingJars -join ', ')"
            }
            if ($invalidJars.Count -gt 0) {
                $missingDetails += "invalid JAR(s): $($invalidJars -join ', ')"
            }
            if ($missingLibraries.Count -gt 0) {
                $missingDetails += "missing or empty DLL(s): $($missingLibraries -join ', ')"
            }
            throw "The downloaded archive did not contain valid required JavaFX files. $($missingDetails -join '; ')."
        }

        New-Item -ItemType Directory -Path (Split-Path -Parent $sdkRoot) -Force | Out-Null
        $backupSdkRoot = $null
        if (Test-Path -LiteralPath $sdkRoot) {
            $backupSdkRoot = $sdkRoot + '.backup-' + [guid]::NewGuid().ToString('N')
            try {
                Move-Item -LiteralPath $sdkRoot -Destination $backupSdkRoot
            } catch {
                throw "Could not move the existing JavaFX SDK '$sdkRoot' aside before repair. Close programs using it and retry. $($_.Exception.Message)"
            }
        }
        try {
            Move-Item -LiteralPath (Split-Path -Parent $extractedLib) -Destination $sdkRoot
            $sdkWasReplaced = $true
        } catch {
            $installError = $_.Exception.Message
            if ($backupSdkRoot -and (Test-Path -LiteralPath $backupSdkRoot)) {
                try {
                    if (Test-Path -LiteralPath $sdkRoot) {
                        Remove-Item -LiteralPath $sdkRoot -Recurse -Force
                    }
                    Move-Item -LiteralPath $backupSdkRoot -Destination $sdkRoot
                } catch {
                    throw "Could not install the verified JavaFX SDK: $installError. Automatic restoration also failed; the previous SDK remains at '$backupSdkRoot'."
                }
            }
            throw "Could not install the verified JavaFX SDK at '$sdkRoot'. The previous SDK was restored when available. $installError"
        }
    } finally {
        if (Test-Path -LiteralPath $tempRoot) {
            try {
                Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction Stop
            } catch {
                Write-Warning "JavaFX Hotspot could not remove its temporary download folder '$tempRoot': $($_.Exception.Message)"
            }
        }
    }
}

$previousUserFxPath = [Environment]::GetEnvironmentVariable('PATH_TO_FX', 'User')
$previousUserPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$previousProcessFxPath = $env:PATH_TO_FX
$previousProcessPath = $env:PATH
$publicationJournal = [System.Collections.Generic.List[object]]::new()
$transactionRoot = $null

try {
$previousPathToFxFile = Join-Path $installRoot 'previous-path-to-fx.txt'
$managedPathToFxFile = Join-Path $installRoot 'managed-path-to-fx.txt'
$currentUserFxPath = [Environment]::GetEnvironmentVariable('PATH_TO_FX', 'User')
if (Test-Path -LiteralPath $managedPathToFxFile -PathType Leaf) {
    $previousManagedFxPath = if (Test-Path -LiteralPath $managedPathToFxFile -PathType Leaf) {
        $managedFxValue = Get-Content -LiteralPath $managedPathToFxFile -Raw
        if ([string]::IsNullOrWhiteSpace($managedFxValue)) { $null } else { $managedFxValue.Trim() }
    } else { $null }
    if ($currentUserFxPath -and $previousManagedFxPath -and
        (Test-PathEntryEquals -PathEntry $currentUserFxPath -Directory $previousManagedFxPath)) {
        $previousPathToFx = if (Test-Path -LiteralPath $previousPathToFxFile -PathType Leaf) {
            $previousFxValue = Get-Content -LiteralPath $previousPathToFxFile -Raw
            if ([string]::IsNullOrWhiteSpace($previousFxValue)) { $null } else { $previousFxValue.Trim() }
        } else { $null }
    } else {
        $previousPathToFx = $currentUserFxPath
    }
} else {
    $previousPathToFx = $currentUserFxPath
}
if ($previousPathToFx) {
    $previousIsManaged = (Test-PathEntryEquals -PathEntry $previousPathToFx -Directory $sdkLib) -or
        (Test-PathWithinDirectory -Path $previousPathToFx -Directory $sdkRoot)
} else {
    $previousIsManaged = $false
}
if ($previousIsManaged) {
    $previousPathToFx = $null
}

$transactionRoot = Join-Path $installRoot ('.transaction-' + [guid]::NewGuid().ToString('N'))
$payloadRoot = Join-Path $transactionRoot 'payload'
$stagedBin = Join-Path $payloadRoot 'bin'
$stagedScripts = Join-Path $payloadRoot 'scripts'
$stagedMetadata = Join-Path $payloadRoot 'metadata'
$backupFiles = Join-Path $transactionRoot 'backup'
New-Item -ItemType Directory -Path $stagedBin, $stagedScripts, $stagedMetadata -Force | Out-Null

$commandFiles = @(
    'javafxc.cmd',
    'javafx.cmd',
    'javafxsetup.cmd',
    'javafxupdate.cmd',
    'javafxc-impl.ps1',
    'javafx-impl.ps1',
    'javafxsetup-impl.ps1',
    'javafxupdate-impl.ps1'
)
foreach ($fileName in $commandFiles) {
    $sourcePath = Join-Path $PSScriptRoot ("bin\" + $fileName)
    if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
        throw "Required command file is missing from the source: '$sourcePath'."
    }
    Copy-Item -LiteralPath $sourcePath -Destination $stagedBin -Force
}
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'scripts\common.ps1') -Destination $stagedScripts -Force
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'javafx-versions.json') -Destination $payloadRoot -Force
[void] (Get-Content -LiteralPath (Join-Path $payloadRoot 'javafx-versions.json') -Raw | ConvertFrom-Json)
foreach ($scriptFile in Get-ChildItem -LiteralPath $stagedBin -Filter '*.ps1' -File) {
    $tokens = $null
    $parseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile(
        $scriptFile.FullName, [ref] $tokens, [ref] $parseErrors) | Out-Null
    if ($parseErrors.Count -gt 0) {
        throw "Staged PowerShell command '$($scriptFile.Name)' contains syntax errors: $($parseErrors[0].Message)"
    }
}
$stagedCommon = Join-Path $stagedScripts 'common.ps1'
$tokens = $null
$parseErrors = $null
[System.Management.Automation.Language.Parser]::ParseFile(
    $stagedCommon, [ref] $tokens, [ref] $parseErrors) | Out-Null
if ($parseErrors.Count -gt 0) {
    throw "Staged shared script contains syntax errors: $($parseErrors[0].Message)"
}

$stagedSdkVersion = Join-Path $stagedMetadata 'javafx-version.txt'
$stagedSdkIntegrity = Join-Path $stagedMetadata 'javafx-sdk-integrity.json'
$stagedPreviousFx = Join-Path $stagedMetadata 'previous-path-to-fx.txt'
$stagedManagedFx = Join-Path $stagedMetadata 'managed-path-to-fx.txt'
$utf8WithoutBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($stagedSdkVersion, $release.version, $utf8WithoutBom)
$integrityJars = [ordered]@{}
foreach ($jarName in $requiredSdkJars) {
    $integrityJars[$jarName] = (Get-FileHash -LiteralPath (Join-Path $sdkLib $jarName) -Algorithm SHA256).Hash
}
$sdkIntegrity = [ordered]@{
    Version = $release.version
    Jars = $integrityJars
    NativeLibraries = [ordered]@{}
}
foreach ($libraryName in $requiredSdkNativeLibraries) {
    $sdkIntegrity.NativeLibraries[$libraryName] = (
        Get-FileHash -LiteralPath (Join-Path $sdkRoot ("bin\" + $libraryName)) -Algorithm SHA256
    ).Hash
}
$archiveSha256 = if ($verifiedArchiveSha256) {
    $verifiedArchiveSha256
} else {
    $integrityMetadata.ArchiveSha256
}
if ($archiveSha256) {
    $sdkIntegrity.ArchiveSha256 = $archiveSha256
}
[System.IO.File]::WriteAllText(
    $stagedSdkIntegrity,
    ($sdkIntegrity | ConvertTo-Json -Depth 4),
    $utf8WithoutBom)
[System.IO.File]::WriteAllText($stagedPreviousFx, [string] $previousPathToFx, $utf8WithoutBom)
[System.IO.File]::WriteAllText($stagedManagedFx, $sdkLib, $utf8WithoutBom)

$publicationItems = [System.Collections.Generic.List[object]]::new()
foreach ($fileName in $commandFiles) {
    $publicationItems.Add([pscustomobject]@{
        Source = Join-Path $stagedBin $fileName
        Destination = Join-Path $bin $fileName
    })
}
foreach ($obsoleteCommandScript in @('javafxc.ps1', 'javafx.ps1', 'javafxsetup.ps1', 'javafxupdate.ps1')) {
    $publicationItems.Add([pscustomobject]@{
        Source = $null
        Destination = Join-Path $bin $obsoleteCommandScript
    })
}
$publicationItems.Add([pscustomobject]@{
    Source = Join-Path $stagedScripts 'common.ps1'
    Destination = Join-Path $installRoot 'scripts\common.ps1'
})
$publicationItems.Add([pscustomobject]@{
    Source = Join-Path $payloadRoot 'javafx-versions.json'
    Destination = Join-Path $installRoot 'javafx-versions.json'
})
$publicationItems.Add([pscustomobject]@{
    Source = $stagedSdkVersion
    Destination = Join-Path $sdkRoot 'javafx-version.txt'
})
$publicationItems.Add([pscustomobject]@{
    Source = $stagedSdkIntegrity
    Destination = Join-Path $sdkRoot 'javafx-sdk-integrity.json'
})
$publicationItems.Add([pscustomobject]@{
    Source = $stagedPreviousFx
    Destination = $previousPathToFxFile
})
$publicationItems.Add([pscustomobject]@{
    Source = $stagedManagedFx
    Destination = $managedPathToFxFile
})
Publish-InstallationFileSet -Items $publicationItems.ToArray() `
    -BackupDirectory $backupFiles -Journal $publicationJournal | Out-Null

[Environment]::SetEnvironmentVariable('PATH_TO_FX', $sdkLib, 'User')
$env:PATH_TO_FX = $sdkLib
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$pathEntries = @($userPath -split ';' | Where-Object { $_ })
if (-not ($pathEntries | Where-Object { Test-PathEntryEquals -PathEntry $_ -Directory $bin })) {
    $newUserPath = if ([string]::IsNullOrWhiteSpace($userPath)) { $bin } else { $bin + ';' + $userPath.Trim(';') }
    [Environment]::SetEnvironmentVariable('Path', $newUserPath, 'User')
}
$persistedUserPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if (-not (@($persistedUserPath -split ';' | Where-Object {
    Test-PathEntryEquals -PathEntry $_ -Directory $bin
}).Count -gt 0)) {
    throw "JavaFX Hotspot was installed, but '$bin' could not be added to your user PATH."
}
if (-not (Test-PathEntryEquals -PathEntry ([Environment]::GetEnvironmentVariable('PATH_TO_FX', 'User')) -Directory $sdkLib)) {
    throw "JavaFX Hotspot was installed, but '$sdkLib' could not be set as your user PATH_TO_FX."
}
$processEntries = @($env:PATH -split ';' | Where-Object {
    $_ -and -not (Test-PathEntryEquals -PathEntry $_ -Directory $bin)
})
$env:PATH = $bin + ';' + ($processEntries -join ';')
if (-not (Publish-EnvironmentChange)) {
    Write-Warning 'Windows did not notify open applications about the PATH update. Open a new terminal or refresh PATH manually.'
}
if ($transactionRoot -and (Test-Path -LiteralPath $transactionRoot)) {
    try {
        Remove-Item -LiteralPath $transactionRoot -Recurse -Force -ErrorAction Stop
        $transactionRoot = $null
    } catch {
        Write-Warning "JavaFX installed successfully, but temporary transaction backups remain at '$transactionRoot'. Remove that folder after confirming the installation. $($_.Exception.Message)"
    }
}
if ($backupSdkRoot -and (Test-Path -LiteralPath $backupSdkRoot)) {
    try {
        Remove-Item -LiteralPath $backupSdkRoot -Recurse -Force -ErrorAction Stop
    } catch {
        Write-Warning "JavaFX installed successfully, but the previous SDK backup could not be removed at '$backupSdkRoot'. You can delete that backup after closing programs using it. $($_.Exception.Message)"
    }
}
} catch {
    $installFailure = $_.Exception.Message
    [Environment]::SetEnvironmentVariable('PATH_TO_FX', $previousUserFxPath, 'User')
    [Environment]::SetEnvironmentVariable('Path', $previousUserPath, 'User')
    $env:PATH_TO_FX = $previousProcessFxPath
    $env:PATH = $previousProcessPath
    $rollbackFailures = [System.Collections.Generic.List[string]]::new()
    if ([Environment]::GetEnvironmentVariable('PATH_TO_FX', 'User') -cne $previousUserFxPath) {
        $rollbackFailures.Add('Could not restore the previous user PATH_TO_FX value.')
    }
    if ([Environment]::GetEnvironmentVariable('Path', 'User') -cne $previousUserPath) {
        $rollbackFailures.Add('Could not restore the previous user PATH value.')
    }
    if ($publicationJournal.Count -gt 0) {
        try {
            Restore-InstallationFileSet -Journal $publicationJournal
        } catch {
            $rollbackFailures.Add($_.Exception.Message)
        }
    }
    if ($backupSdkRoot -and (Test-Path -LiteralPath $backupSdkRoot)) {
        try {
            if (Test-Path -LiteralPath $sdkRoot) {
                Remove-Item -LiteralPath $sdkRoot -Recurse -Force
            }
            Move-Item -LiteralPath $backupSdkRoot -Destination $sdkRoot
        } catch {
            $rollbackFailures.Add("Previous SDK remains at '$backupSdkRoot': $($_.Exception.Message)")
        }
    } elseif ($sdkWasReplaced -and (Test-Path -LiteralPath $sdkRoot)) {
        try {
            Remove-Item -LiteralPath $sdkRoot -Recurse -Force -ErrorAction Stop
        } catch {
            $rollbackFailures.Add("Could not remove the newly installed SDK '$sdkRoot': $($_.Exception.Message)")
        }
    }
    if ($rollbackFailures.Count -gt 0) {
        throw "JavaFX Hotspot installation failed: $installFailure. Rollback was incomplete: $($rollbackFailures -join '; '). Transaction recovery files remain at '$transactionRoot'."
    }
    if ($transactionRoot -and (Test-Path -LiteralPath $transactionRoot)) {
        Remove-Item -LiteralPath $transactionRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
    throw "JavaFX Hotspot installation failed and previous command files and environment settings were restored. $installFailure"
}

Write-Host ''
Write-Host "JavaFX $($release.version) installed at $sdkLib"
Write-Host 'Open a new terminal, then use:'
Write-Host '  javafxsetup'
Write-Host '  javafxc MyApp.java'
Write-Host '  javafx MyApp'
Write-Host '  javafxupdate'
Write-Host 'If a command is not recognized in this same PowerShell window, refresh its PATH:'
Write-Host '  $env:Path = @([Environment]::GetEnvironmentVariable("Path", "Machine"), [Environment]::GetEnvironmentVariable("Path", "User")) -join ";"'
