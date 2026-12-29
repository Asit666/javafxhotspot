Set-StrictMode -Version Latest

function Get-Sha256FileHash {
    param(
        [Parameter(Mandatory = $true)]
        [string] $Path
    )

    $stream = [System.IO.File]::OpenRead($Path)
    try {
        $algorithm = [System.Security.Cryptography.SHA256]::Create()
        try {
            [BitConverter]::ToString($algorithm.ComputeHash($stream)).Replace('-', '')
        } finally {
            $algorithm.Dispose()
        }
    } finally {
        $stream.Dispose()
    }
}

function Publish-EnvironmentChange {
    if (-not ('JavaFxHotspotEnvironment' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class JavaFxHotspotEnvironment
{
    [DllImport("user32.dll", CharSet = CharSet.Auto, SetLastError = true)]
    public static extern IntPtr SendMessageTimeout(
        IntPtr hWnd, uint message, UIntPtr wParam, string lParam,
        uint flags, uint timeout, out UIntPtr result);
}
'@ -ErrorAction Stop
    }

    $result = [UIntPtr]::Zero
    $status = [JavaFxHotspotEnvironment]::SendMessageTimeout(
        [IntPtr] 65535,
        0x001A,
        [UIntPtr]::Zero,
        'Environment',
        0x0002,
        5000,
        [ref] $result)
    $status -ne [IntPtr]::Zero
}

function ConvertTo-NormalizedEnvironmentPath {
    param(
        [AllowEmptyString()]
        [string] $Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return ''
    }

    $expandedPath = [Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"')).Replace('/', '\')
    try {
        [System.IO.Path]::GetFullPath($expandedPath).TrimEnd('\', '/')
    } catch {
        $expandedPath.TrimEnd('\', '/')
    }
}

function Test-PathEntryEquals {
    param(
        [AllowEmptyString()]
        [string] $PathEntry,

        [Parameter(Mandatory = $true)]
        [string] $Directory
    )

    $normalizedEntry = ConvertTo-NormalizedEnvironmentPath -Path $PathEntry
    $normalizedDirectory = ConvertTo-NormalizedEnvironmentPath -Path $Directory
    $normalizedEntry -and $normalizedEntry.Equals(
        $normalizedDirectory,
        [System.StringComparison]::OrdinalIgnoreCase)
}

function Test-PathWithinDirectory {
    param(
        [AllowEmptyString()]
        [string] $Path,

        [Parameter(Mandatory = $true)]
        [string] $Directory
    )

    $normalizedPath = ConvertTo-NormalizedEnvironmentPath -Path $Path
    $normalizedDirectory = ConvertTo-NormalizedEnvironmentPath -Path $Directory
    if (-not $normalizedPath -or -not $normalizedDirectory) {
        return $false
    }

    $normalizedPath.Equals($normalizedDirectory, [System.StringComparison]::OrdinalIgnoreCase) -or
        $normalizedPath.StartsWith(
            $normalizedDirectory + [System.IO.Path]::DirectorySeparatorChar,
            [System.StringComparison]::OrdinalIgnoreCase)
}

function Remove-PathEntriesForDirectory {
    param(
        [AllowEmptyString()]
        [string] $PathValue,

        [Parameter(Mandatory = $true)]
        [string] $Directory
    )

    @($PathValue -split ';' | Where-Object {
        $_ -and -not (Test-PathEntryEquals -PathEntry $_ -Directory $Directory)
    }) -join ';'
}

function Get-JavaToolInfo {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('java', 'javac')]
        [string] $Name
    )

    $command = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if (-not $command) {
        if (-not [string]::IsNullOrWhiteSpace($env:JAVA_HOME)) {
            throw "Could not find '$Name' on PATH. JAVA_HOME is set to '$env:JAVA_HOME'; verify it points to the actual JDK root (not an example path or its bin folder), confirm '$env:JAVA_HOME\bin\$Name.exe' exists, and add '$env:JAVA_HOME\bin' to PATH."
        }
        throw "Could not find '$Name' on PATH. Install a JDK and ensure its bin folder is on PATH. If JAVA_HOME is set, verify that it points to the actual JDK installation directory."
    }

    $previousErrorAction = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = @(& $command.Source -version 2>&1 | ForEach-Object { "$_" })
        $exitCode = $LASTEXITCODE
    } catch {
        throw "Could not query '$Name' at '$($command.Source)': $($_.Exception.Message)"
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
    if ($exitCode -ne 0) {
        throw "Could not query '$Name' at '$($command.Source)'."
    }

    $versionOutput = $output -join "`n"
    $match = [regex]::Match(
        $versionOutput,
        '(?m)^\s*(?:java|openjdk)\s+version\s+"(?<version>[^"]+)"|^\s*javac\s+(?<version>[\w.+-]+)')
    if (-not $match.Success) {
        throw "Could not determine the version of '$Name' at '$($command.Source)'. Output: $versionOutput"
    }
    $versionText = $match.Groups['version'].Value
    $majorMatch = [regex]::Match($versionText, '^(?:1\.)?(?<major>\d+)')
    if (-not $majorMatch.Success) {
        throw "Could not determine the version of '$Name' at '$($command.Source)'. Output: $versionOutput"
    }

    [pscustomobject]@{
        Name        = $Name
        Path        = $command.Source
        Major       = [int] $majorMatch.Groups['major'].Value
        VersionText = $versionText
    }
}

function Test-JdkInstallation {
    param(
        [Parameter(Mandatory = $true)]
        [string] $Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        return $false
    }

    foreach ($tool in @('java', 'javac')) {
        if (-not (Test-Path -LiteralPath (Join-Path $Path "bin\$tool.exe") -PathType Leaf) -and
            -not (Test-Path -LiteralPath (Join-Path $Path "bin\$tool.cmd") -PathType Leaf)) {
            return $false
        }
    }
    $true
}

function Initialize-JdkCommandPath {
    $jdkHome = $null
    if (-not [string]::IsNullOrWhiteSpace($env:JAVA_HOME)) {
        if (-not (Test-JdkInstallation -Path $env:JAVA_HOME)) {
            throw "JAVA_HOME is set to '$env:JAVA_HOME', but that folder does not contain both bin\java.exe and bin\javac.exe. Set JAVA_HOME to the JDK root or clear it to use PATH discovery."
        }
        $jdkHome = $env:JAVA_HOME
    } else {
        $java = Get-Command java -CommandType Application -ErrorAction SilentlyContinue |
            Select-Object -First 1
        $javac = Get-Command javac -CommandType Application -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($java -and $javac) {
            return
        }

        $searchRoots = @()
        if (-not [string]::IsNullOrWhiteSpace($env:ProgramFiles)) {
            $searchRoots += @(
                (Join-Path $env:ProgramFiles 'Eclipse Adoptium'),
                (Join-Path $env:ProgramFiles 'Java'),
                (Join-Path $env:ProgramFiles 'Microsoft')
            )
        }

        $jdkHomes = @(
            foreach ($searchRoot in $searchRoots) {
                if (Test-Path -LiteralPath $searchRoot -PathType Container) {
                    Get-ChildItem -LiteralPath $searchRoot -Directory -ErrorAction Stop |
                        Where-Object { Test-JdkInstallation -Path $_.FullName } |
                        ForEach-Object { $_.FullName }
                }
            }
        )
        $jdkHomes = @($jdkHomes | Select-Object -Unique)

        if ($jdkHomes.Count -gt 1) {
            throw "Multiple JDKs were found under standard installation folders, so a complete JDK could not be selected safely: $($jdkHomes -join '; '). Set JAVA_HOME to the JDK you want to use, then retry."
        }
        if ($jdkHomes.Count -eq 1) {
            $jdkHome = $jdkHomes[0]
        } elseif (-not $java -and -not $javac) {
            return
        } else {
            return
        }
    }

    $jdkBin = Join-Path $jdkHome 'bin'
    $env:JAVA_HOME = $jdkHome
    $env:PATH = $jdkBin + ';' + $env:PATH
    Write-Host "Using JDK found at '$jdkHome' for this process."
}

function Get-CompatibleJavaFxRelease {
    param(
        [Parameter(Mandatory = $true)]
        [int] $JdkMajor,

        [string] $VersionFile = (Join-Path $PSScriptRoot '..\javafx-versions.json')
    )

    if (-not (Test-Path -LiteralPath $VersionFile -PathType Leaf)) {
        throw "JavaFX compatibility table not found: $VersionFile"
    }

    $table = Get-Content -LiteralPath $VersionFile -Raw | ConvertFrom-Json
    if ($null -eq $table -or $table.releases -isnot [array]) {
        throw "Invalid JavaFX compatibility table: $VersionFile"
    }
    foreach ($releaseEntry in $table.releases) {
        $minimumJdk = 0
        $minimumJdkValid = [int]::TryParse([string] $releaseEntry.minimumJdk, [ref] $minimumJdk)
        if (-not ($releaseEntry.version -match '^\d+(?:\.\d+)+$') -or
            -not $minimumJdkValid -or $minimumJdk -lt 1) {
            throw "Invalid JavaFX compatibility table entry in: $VersionFile"
        }
    }
    $release = $table.releases |
        Where-Object { [int] $_.minimumJdk -le $JdkMajor } |
        Sort-Object -Property @{ Expression = { [version] $_.version }; Descending = $true } |
        Select-Object -First 1

    if (-not $release) {
        throw "JDK $JdkMajor is not supported. Install JDK 11 or newer, then run the installer again."
    }

    $release
}

function Get-CurrentJdk {
    Initialize-JdkCommandPath
    $java = Get-JavaToolInfo -Name java
    $javac = Get-JavaToolInfo -Name javac
    $javaBin = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($java.Path))
    $javacBin = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($javac.Path))
    if (-not $javaBin.Equals($javacBin, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "The active java command is '$($java.Path)', but javac is '$($javac.Path)'. These tools are not from the same JDK bin folder; set JAVA_HOME or fix PATH so both commands use one JDK."
    }
    if ($java.Major -ne $javac.Major) {
        throw "The active java command is JDK $($java.Major), but javac is JDK $($javac.Major). Fix PATH so both commands come from the same JDK, then retry."
    }
    if (-not [string]::IsNullOrWhiteSpace($env:JAVA_HOME)) {
        $configuredJdkBin = [System.IO.Path]::GetFullPath((Join-Path $env:JAVA_HOME 'bin')).TrimEnd('\', '/')
        if (-not $javaBin.Equals($configuredJdkBin, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "JAVA_HOME is '$env:JAVA_HOME', but the selected tools are in '$javaBin'. Set JAVA_HOME to their JDK or remove the conflicting PATH entries."
        }
    }

    $previousErrorAction = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $properties = @(& $java.Path -XshowSettings:properties -version 2>&1 | ForEach-Object { "$_" })
        $settingsExitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
    if ($settingsExitCode -ne 0) {
        throw "Could not read architecture information from '$($java.Path)'."
    }

    $archMatch = [regex]::Match(($properties -join "`n"), '(?m)^\s*os\.arch\s*=\s*(\S+)\s*$')
    if (-not $archMatch.Success) {
        throw "Could not determine the JDK architecture from '$($java.Path)'."
    }

    $architecture = $archMatch.Groups[1].Value.ToLowerInvariant()
    if ($architecture -notin @('amd64', 'x86_64')) {
        throw "This release supports Windows x64 only. The active JDK reports architecture '$architecture'."
    }

    [pscustomobject]@{
        Major        = $javac.Major
        Java         = $java
        Javac        = $javac
        Architecture = 'x64'
    }
}

function Get-InstalledJavaFxPath {
    $processCandidate = $env:PATH_TO_FX
    $candidates = @(
        $processCandidate,
        [Environment]::GetEnvironmentVariable('PATH_TO_FX', 'User')
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Container) {
            try {
                Get-JavaFxSdkJars -SdkPath $candidate -ValidateNativeLibraries | Out-Null
                return $candidate
            } catch {
                continue
            }
        }
    }

    $null
}

function Get-RequiredJavaFxPath {
    $sdkPath = Get-InstalledJavaFxPath
    if ($sdkPath) {
        return $sdkPath
    }

    $candidates = @(
        $env:PATH_TO_FX,
        [Environment]::GetEnvironmentVariable('PATH_TO_FX', 'User')
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Container) {
            try {
                Get-JavaFxSdkJars -SdkPath $candidate -ValidateNativeLibraries
            } catch {
                throw
            }
        }
    }
    $checkedPaths = if ($candidates.Count -gt 0) { $candidates -join '; ' } else { '(PATH_TO_FX is not set)' }
    throw "JavaFX SDK was not found. Checked PATH_TO_FX location(s): $checkedPaths. Each SDK folder must contain javafx.controls.jar. Run install.ps1, then open a new terminal."
}

function Test-JavaFxSdkVersionMetadata {
    param(
        [Parameter(Mandatory = $true)]
        [string] $SdkPath,

        [Parameter(Mandatory = $true)]
        [string] $ExpectedVersion
    )

    $sdkRoot = Split-Path -Parent $SdkPath
    $versionFile = Join-Path $sdkRoot 'javafx-version.txt'
    if (-not (Test-Path -LiteralPath $versionFile -PathType Leaf)) {
        return [pscustomobject]@{
            Matches = $false
            Found = $null
        }
    }
    $existingVersion = (Get-Content -LiteralPath $versionFile -Raw).Trim()
    [pscustomobject]@{
        Matches = ($existingVersion -eq $ExpectedVersion)
        Found = $existingVersion
    }
}

function Test-JavaFxSdkJarVersions {
    param(
        [Parameter(Mandatory = $true)]
        [string] $SdkPath,

        [Parameter(Mandatory = $true)]
        [string] $ExpectedVersion,

        [Parameter(Mandatory = $true)]
        [string[]] $RequiredJars
    )

    $mismatches = [System.Collections.Generic.List[string]]::new()
    $unverifiable = [System.Collections.Generic.List[string]]::new()
    foreach ($jarName in $RequiredJars) {
        $jarPath = Join-Path $SdkPath $jarName
        try {
            $jarVersion = Get-JavaFxJarVersion -JarPath $jarPath
            if ($null -eq $jarVersion) {
                $unverifiable.Add($jarName)
            } elseif ($jarVersion -ne $ExpectedVersion) {
                $mismatches.Add("$jarName (expected JavaFX $ExpectedVersion, found $jarVersion)")
            }
        } catch {
            $mismatches.Add("$jarName (unreadable archive or version metadata)")
        }
    }

    [pscustomobject]@{
        Mismatches = $mismatches.ToArray()
        Unverifiable = $unverifiable.ToArray()
    }
}

function Test-JavaFxSdkJarIntegrityMetadata {
    param(
        [Parameter(Mandatory = $true)]
        [string] $SdkPath,

        [Parameter(Mandatory = $true)]
        [string] $ExpectedVersion,

        [Parameter(Mandatory = $true)]
        [string[]] $RequiredJars,

        [string[]] $RequiredNativeLibraries = @()
    )

    $integrityPath = Join-Path (Split-Path -Parent $SdkPath) 'javafx-sdk-integrity.json'
    if (-not (Test-Path -LiteralPath $integrityPath -PathType Leaf)) {
        return [pscustomobject]@{
            Exists = $false
            Matches = $false
            Failures = @('integrity metadata is missing')
            ArchiveSha256 = $null
        }
    }

    $failures = [System.Collections.Generic.List[string]]::new()
    $archiveSha256 = $null
    try {
        $metadataItem = Get-Item -LiteralPath $integrityPath -Force -ErrorAction Stop
        if ($metadataItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw 'integrity metadata is a linked file'
        }
        $metadata = Get-Content -LiteralPath $integrityPath -Raw -ErrorAction Stop | ConvertFrom-Json
        if ($metadata.Version -cne $ExpectedVersion) {
            $failures.Add("expected version $ExpectedVersion, found '$($metadata.Version)'")
        }
        $archiveHashProperty = $metadata.PSObject.Properties['ArchiveSha256']
        if ($archiveHashProperty -and $archiveHashProperty.Value -match '^(?i)[0-9a-f]{64}$') {
            $archiveSha256 = $archiveHashProperty.Value.ToUpperInvariant()
        }
        foreach ($jarName in $RequiredJars) {
            $expectedHashProperty = $metadata.Jars.PSObject.Properties[$jarName]
            if (-not $expectedHashProperty -or
                $expectedHashProperty.Value -notmatch '^(?i)[0-9a-f]{64}$') {
                $failures.Add("$jarName hash is missing or invalid")
                continue
            }
            $jarPath = Join-Path $SdkPath $jarName
            if (-not (Test-Path -LiteralPath $jarPath -PathType Leaf)) {
                $failures.Add("$jarName is missing")
                continue
            }
            $actualHash = Get-Sha256FileHash -Path $jarPath
            if ($actualHash -cne $expectedHashProperty.Value.ToUpperInvariant()) {
                $failures.Add("$jarName hash does not match")
            }
        }
        foreach ($libraryName in $RequiredNativeLibraries) {
            $expectedHashProperty = $metadata.NativeLibraries.PSObject.Properties[$libraryName]
            if (-not $expectedHashProperty -or
                $expectedHashProperty.Value -notmatch '^(?i)[0-9a-f]{64}$') {
                $failures.Add("$libraryName hash is missing or invalid")
                continue
            }
            $libraryPath = Join-Path (Join-Path (Split-Path -Parent $SdkPath) 'bin') $libraryName
            if (-not (Test-Path -LiteralPath $libraryPath -PathType Leaf)) {
                $failures.Add("$libraryName is missing")
                continue
            }
            $actualHash = Get-Sha256FileHash -Path $libraryPath
            if ($actualHash -cne $expectedHashProperty.Value.ToUpperInvariant()) {
                $failures.Add("$libraryName hash does not match")
            }
        }
    } catch {
        $failures.Add($_.Exception.Message)
    }

    [pscustomobject]@{
        Exists = $true
        Matches = ($failures.Count -eq 0)
        Failures = $failures.ToArray()
        ArchiveSha256 = $archiveSha256
    }
}

function Test-JavaFxJarArchive {
    param(
        [Parameter(Mandatory = $true)]
        [string] $JarPath
    )

    $jar = Get-Item -LiteralPath $JarPath -ErrorAction SilentlyContinue
    if (-not $jar -or $jar.Length -le 0) {
        throw "JavaFX JAR '$JarPath' is missing or empty."
    }

    $archive = $null
    try {
        Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
        $archive = [System.IO.Compression.ZipFile]::OpenRead($JarPath)
        if ($archive.Entries.Count -eq 0) {
            throw 'The archive contains no entries.'
        }

        $buffer = New-Object byte[] 81920
        foreach ($entry in $archive.Entries) {
            if ($entry.FullName.EndsWith('/')) {
                continue
            }
            $stream = $entry.Open()
            try {
                while ($stream.Read($buffer, 0, $buffer.Length) -gt 0) {
                }
            } finally {
                $stream.Dispose()
            }
        }
    } catch {
        throw "JavaFX JAR '$JarPath' is not a readable archive: $($_.Exception.Message)"
    } finally {
        if ($archive) {
            $archive.Dispose()
        }
    }
}

function Get-JavaFxJarVersion {
    param(
        [Parameter(Mandatory = $true)]
        [string] $JarPath
    )

    Test-JavaFxJarArchive -JarPath $JarPath
    $archive = $null
    try {
        $archive = [System.IO.Compression.ZipFile]::OpenRead($JarPath)
        $manifest = $archive.Entries | Where-Object {
            $_.FullName -ieq 'META-INF/MANIFEST.MF'
        } | Select-Object -First 1
        if (-not $manifest) {
            return $null
        }
        $reader = New-Object System.IO.StreamReader($manifest.Open())
        try {
            $text = $reader.ReadToEnd()
        } finally {
            $reader.Dispose()
        }
        $match = [regex]::Match(
            $text,
            '(?im)^(?:Implementation-Version|Bundle-Version):\s*(?<version>\d+(?:\.\d+)+)')
        if (-not $match.Success) {
            return $null
        }
        return $match.Groups['version'].Value
    } catch {
        throw "Could not determine JavaFX version from '$JarPath': $($_.Exception.Message)"
    } finally {
        if ($archive) {
            $archive.Dispose()
        }
    }
}

function Publish-InstallationFileSet {
    param(
        [Parameter(Mandatory = $true)]
        [object[]] $Items,

        [Parameter(Mandatory = $true)]
        [string] $BackupDirectory,

        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[object]] $Journal
    )

    New-Item -ItemType Directory -Path $BackupDirectory -Force | Out-Null
    try {
        for ($index = 0; $index -lt $Items.Count; $index++) {
            $item = $Items[$index]
            $destination = [System.IO.Path]::GetFullPath($item.Destination)
            $parentDirectory = Split-Path -Parent $destination
            New-Item -ItemType Directory -Path $parentDirectory -Force | Out-Null

            if ($null -ne $item.Source -and -not (Test-Path -LiteralPath $item.Source -PathType Leaf)) {
                throw "Staged installation file is missing: '$($item.Source)'."
            }

            $existingItem = Get-Item -LiteralPath $destination -Force -ErrorAction SilentlyContinue
            if ($existingItem -and $existingItem.PSIsContainer) {
                throw "Cannot publish an installation file over directory '$destination'."
            }
            if ($existingItem -and
                ($existingItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
                throw "Refusing to replace linked installation file '$destination'."
            }

            $backupPath = Join-Path $BackupDirectory ("file-{0:D3}" -f $index)
            $entry = [pscustomobject]@{
                Destination = $destination
                Backup = $backupPath
                HadOriginal = [bool] $existingItem
                Published = $false
            }
            $entry | Add-Member -NotePropertyName Restored -NotePropertyValue $false
            $Journal.Add($entry)

            if ($existingItem) {
                Move-Item -LiteralPath $destination -Destination $backupPath -ErrorAction Stop
            }
            if ($null -ne $item.Source) {
                Move-Item -LiteralPath $item.Source -Destination $destination -ErrorAction Stop
                $entry.Published = $true
            }
        }
    } catch {
        $publishError = $_.Exception.Message
        try {
            Restore-InstallationFileSet -Journal $Journal.ToArray()
        } catch {
            throw "Installation files could not be published: $publishError. Automatic file restoration failed; recovery files remain in '$BackupDirectory'. $($_.Exception.Message)"
        }
        throw "Installation files could not be published. Previous files were restored. $publishError"
    }

}

function Restore-InstallationFileSet {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [object[]] $Journal
    )

    $failures = [System.Collections.Generic.List[string]]::new()
    for ($index = $Journal.Count - 1; $index -ge 0; $index--) {
        $entry = $Journal[$index]
        if ($entry.Restored) {
            continue
        }
        try {
            if ($entry.Published -and (Test-Path -LiteralPath $entry.Destination -PathType Leaf)) {
                Remove-Item -LiteralPath $entry.Destination -Force -ErrorAction Stop
            }
            if (Test-Path -LiteralPath $entry.Backup -PathType Leaf) {
                Move-Item -LiteralPath $entry.Backup -Destination $entry.Destination -ErrorAction Stop
            } elseif ($entry.HadOriginal -and
                -not (Test-Path -LiteralPath $entry.Destination -PathType Leaf)) {
                throw "Original file backup is missing: '$($entry.Backup)'."
            }
            $entry.Restored = $true
        } catch {
            $failures.Add("$($entry.Destination): $($_.Exception.Message)")
        }
    }

    if ($failures.Count -gt 0) {
        throw "Could not restore installation file(s): $($failures -join '; ')"
    }
}

function Get-JavaFxSdkJars {
    param(
        [Parameter(Mandatory = $true)]
        [string] $SdkPath,

        [switch] $ValidateNativeLibraries
    )

    if (-not (Test-Path -LiteralPath $SdkPath -PathType Container)) {
        throw "JavaFX SDK folder does not exist: '$SdkPath'. Run the JavaFX Hotspot installer again."
    }

    $requiredJars = @('javafx.base.jar', 'javafx.graphics.jar', 'javafx.controls.jar', 'javafx.fxml.jar')
    $invalidJars = @()
    foreach ($jarName in $requiredJars) {
        $jarPath = Join-Path $SdkPath $jarName
        try {
            Test-JavaFxJarArchive -JarPath $jarPath
        } catch {
            $invalidJars += $jarName
        }
    }
    if ($invalidJars.Count -gt 0) {
        throw "JavaFX SDK folder '$SdkPath' is incomplete or damaged. Missing, empty, or unreadable required JAR(s): $($invalidJars -join ', '). Reinstall JavaFX Hotspot to repair it."
    }
    if ($ValidateNativeLibraries) {
        $requiredNativeLibraries = @(
            'glass.dll',
            'javafx_font.dll',
            'javafx_iio.dll',
            'prism_d3d.dll',
            'prism_sw.dll'
        )
        $invalidNativeLibraries = @()
        $nativeDirectory = Join-Path (Split-Path -Parent $SdkPath) 'bin'
        foreach ($libraryName in $requiredNativeLibraries) {
            $library = Get-Item -LiteralPath (Join-Path $nativeDirectory $libraryName) -ErrorAction SilentlyContinue
            if (-not $library -or $library.Length -le 0) {
                $invalidNativeLibraries += $libraryName
            }
        }
        if ($invalidNativeLibraries.Count -gt 0) {
            throw "JavaFX SDK folder '$SdkPath' is incomplete or damaged. Missing or empty required Windows native library/libraries: $($invalidNativeLibraries -join ', '). Reinstall JavaFX Hotspot to repair it."
        }

        $sdkRoot = Split-Path -Parent $SdkPath
        $integrityPath = Join-Path $sdkRoot 'javafx-sdk-integrity.json'
        if (Test-Path -LiteralPath $integrityPath -PathType Leaf) {
            try {
                $integrityVersion = (Get-Content -LiteralPath $integrityPath -Raw -ErrorAction Stop |
                    ConvertFrom-Json -ErrorAction Stop).Version
                if ([string]::IsNullOrWhiteSpace([string] $integrityVersion)) {
                    throw 'integrity metadata does not contain a version'
                }
                $integrityCheck = Test-JavaFxSdkJarIntegrityMetadata -SdkPath $SdkPath `
                    -ExpectedVersion $integrityVersion -RequiredJars $requiredJars `
                    -RequiredNativeLibraries $requiredNativeLibraries
                if (-not $integrityCheck.Matches) {
                    throw "integrity metadata verification failed: $($integrityCheck.Failures -join ', ')"
                }
            } catch {
                throw "JavaFX SDK folder '$SdkPath' is incomplete or damaged. $($_.Exception.Message) Reinstall JavaFX Hotspot to repair it."
            }
        } elseif ($env:LOCALAPPDATA -and (Test-PathWithinDirectory -Path $SdkPath -Directory (Join-Path $env:LOCALAPPDATA 'JavaFXHotspot\sdk'))) {
            throw "JavaFX SDK folder '$SdkPath' has no integrity metadata. Reinstall JavaFX Hotspot to repair the managed SDK."
        }
    }

    @(Get-ChildItem -LiteralPath $SdkPath -Filter 'javafx*.jar' -File | Sort-Object Name)
}

function Get-JavaFxModules {
    param(
        [string] $SdkPath
    )

    $moduleSetting = if ([string]::IsNullOrWhiteSpace($env:JAVAFX_MODULES)) { 'javafx.controls,javafx.fxml' } else { $env:JAVAFX_MODULES }

    $requestedModules = @($moduleSetting -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($requestedModules.Count -eq 0 -or @($requestedModules | Where-Object {
        $_ -cnotmatch '^javafx\.[a-z][a-z0-9]*(?:\.[a-z][a-z0-9]*)*$'
    }).Count -gt 0) {
        throw "Invalid JAVAFX_MODULES value '$moduleSetting'. Use comma-separated module names such as javafx.controls,javafx.fxml,javafx.media."
    }

    $modules = [System.Collections.Generic.List[string]]::new()
    foreach ($module in $requestedModules) {
        if ($modules -contains $module) {
            continue
        }
        if ($SdkPath) {
            $moduleJar = Get-Item -LiteralPath (Join-Path $SdkPath ($module + '.jar')) -ErrorAction SilentlyContinue
            if (-not $moduleJar -or $moduleJar.Length -le 0) {
                throw "JavaFX module '$module' was requested in JAVAFX_MODULES, but '$module.jar' is missing or empty in SDK folder '$SdkPath'. Check the module name or reinstall the SDK."
            }
        }
        $modules.Add($module)
    }

    $modules -join ','
}

function Assert-JavaFxMatchesJdk {
    param(
        [Parameter(Mandatory = $true)]
        [int] $JdkMajor,

        [Parameter(Mandatory = $true)]
        [string] $SdkPath
    )

    $sdkRoot = Split-Path -Parent $SdkPath
    $versionFile = Join-Path $sdkRoot 'javafx-version.txt'
    $version = $null
    if (Test-Path -LiteralPath $versionFile -PathType Leaf) {
        $metadataVersion = (Get-Content -LiteralPath $versionFile -Raw).Trim()
        if ($metadataVersion -match '^\d+(?:\.\d+)+$') {
            $version = $metadataVersion
        } else {
            throw "Invalid JavaFX SDK version metadata '$versionFile': '$metadataVersion'."
        }
    } else {
        $versionMatch = [regex]::Match($SdkPath, '(?i)javafx-(?:sdk-)?(\d+(?:\.\d+)+)')
        if ($versionMatch.Success) {
            $version = $versionMatch.Groups[1].Value
        }
    }
    if (-not $version) {
        Write-Warning "Could not determine the JavaFX SDK version from '$SdkPath'. Compatibility with JDK $JdkMajor was not verified; run the JavaFX Hotspot installer for a managed SDK."
        return
    }

    $versionsFile = Join-Path $PSScriptRoot '..\javafx-versions.json'
    if (-not (Test-Path -LiteralPath $versionsFile -PathType Leaf)) {
        return
    }

    $table = Get-Content -LiteralPath $versionsFile -Raw | ConvertFrom-Json
    $release = $table.releases | Where-Object { $_.version -eq $version } | Select-Object -First 1
    if (-not $release) {
        throw "Unknown JavaFX SDK version '$version'. Update javafx-versions.json or reinstall a supported JavaFX SDK."
    }
    if ($release -and $JdkMajor -lt [int] $release.minimumJdk) {
        throw "JavaFX $version requires JDK $($release.minimumJdk) or newer, but the active JDK is $JdkMajor. Run the JavaFX Hotspot installer again after selecting a compatible JDK."
    }
}

function Resolve-JavaSource {
    param(
        [Parameter(Mandatory = $true)]
        [string] $Source
    )

    $candidate = if ([System.IO.Path]::IsPathRooted($Source)) {
        [System.IO.Path]::GetFullPath($Source)
    } else {
        [System.IO.Path]::GetFullPath((Join-Path (Get-Location).Path $Source))
    }
    if (Test-Path -LiteralPath $candidate -PathType Leaf) {
        return (Get-Item -LiteralPath $candidate).FullName
    }
    if ([System.IO.Path]::IsPathRooted($Source) -or
        $Source.Contains('\') -or $Source.Contains('/')) {
        throw "Could not find explicit Java source path '$Source'."
    }

    $fileName = [System.IO.Path]::GetFileName($Source)
    if (-not $fileName.EndsWith('.java', [System.StringComparison]::OrdinalIgnoreCase)) {
        $fileName += '.java'
    }

    $projectRoot = (Get-Location).Path
    $excludedDirectoryNames = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::OrdinalIgnoreCase)
    foreach ($directoryName in @('.git', '.gradle', '.idea', '.vscode', 'build', 'target', 'node_modules', 'out', 'dist')) {
        $excludedDirectoryNames.Add($directoryName) | Out-Null
    }
    $directories = [System.Collections.Generic.Queue[string]]::new()
    $directories.Enqueue($projectRoot)
    $matches = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
    while ($directories.Count -gt 0) {
        $directory = $directories.Dequeue()
        foreach ($file in Get-ChildItem -LiteralPath $directory -File -ErrorAction SilentlyContinue) {
            if ($file.Name.Equals($fileName, [System.StringComparison]::OrdinalIgnoreCase)) {
                $matches.Add($file)
            }
        }
        foreach ($childDirectory in Get-ChildItem -LiteralPath $directory -Directory -Force -ErrorAction SilentlyContinue) {
            if ($excludedDirectoryNames.Contains($childDirectory.Name)) {
                continue
            }
            if ($childDirectory.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                continue
            }
            $directories.Enqueue($childDirectory.FullName)
        }
    }

    if ($matches.Count -eq 0) {
        throw "Could not find '$fileName' in the current folder or its project subfolders."
    }

    if ($matches.Count -gt 1) {
        $preferred = @($matches | Where-Object { $_.FullName -match '[\\/]src[\\/]main[\\/]java[\\/]' })
        if ($preferred.Count -eq 1) {
            return $preferred[0].FullName
        }
        throw "Found multiple files named '$fileName'. Pass a relative or full source path."
    }

    $matches[0].FullName
}

function Get-JavaPackageName {
    param(
        [Parameter(Mandatory = $true)]
        [string] $SourcePath
    )

    $text = Get-Content -LiteralPath $SourcePath -Raw
    $cleanText = New-Object System.Text.StringBuilder
    $inString = $false
    $inChar = $false
    $inLineComment = $false
    $inBlockComment = $false
    $escaped = $false
    for ($index = 0; $index -lt $text.Length; $index++) {
        $character = $text[$index]
        $nextCharacter = if ($index + 1 -lt $text.Length) { $text[$index + 1] } else { [char] 0 }
        if ($inLineComment) {
            if ($character -eq "`r" -or $character -eq "`n") {
                [void] $cleanText.Append($character)
                $inLineComment = $false
            }
            continue
        }
        if ($inBlockComment) {
            if ($character -eq '*' -and $nextCharacter -eq '/') {
                $inBlockComment = $false
                $index++
            } elseif ($character -eq "`r" -or $character -eq "`n") {
                [void] $cleanText.Append($character)
            }
            continue
        }
        if ($inString -or $inChar) {
            if ($escaped) {
                $escaped = $false
            } elseif ($character -eq '\') {
                $escaped = $true
            } elseif (($inString -and $character -eq '"') -or ($inChar -and $character -eq "'")) {
                $inString = $false
                $inChar = $false
            }
            [void] $cleanText.Append(' ')
            continue
        }
        if ($character -eq '/' -and $nextCharacter -eq '/') {
            $inLineComment = $true
            $index++
        } elseif ($character -eq '/' -and $nextCharacter -eq '*') {
            $inBlockComment = $true
            $index++
        } elseif ($character -eq '"') {
            $inString = $true
            [void] $cleanText.Append(' ')
        } elseif ($character -eq "'") {
            $inChar = $true
            [void] $cleanText.Append(' ')
        } else {
            [void] $cleanText.Append($character)
        }
    }
    $text = $cleanText.ToString()
    $match = [regex]::Match($text, '(?m)^\s*package\s+([\w.]+)\s*;')
    if ($match.Success) {
        return $match.Groups[1].Value
    }
    ''
}

function Copy-JavaResources {
    param(
        [Parameter(Mandatory = $true)]
        [string] $ProjectDirectory,

        [Parameter(Mandatory = $true)]
        [string] $OutputDirectory
    )

    $resourceDirectories = @(
        (Join-Path $ProjectDirectory 'src\main\resources'),
        (Join-Path $ProjectDirectory 'resources')
    ) | Where-Object { Test-Path -LiteralPath $_ -PathType Container }

    $filesByRelativePath = [System.Collections.Generic.Dictionary[string, string]]::new(
        [System.StringComparer]::OrdinalIgnoreCase)
    foreach ($resourceDirectory in $resourceDirectories) {
        $root = (Get-Item -LiteralPath $resourceDirectory).FullName
        $rootItem = Get-Item -LiteralPath $resourceDirectory -Force
        if ($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            continue
        }
        $rootPrefix = $root.TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
        foreach ($file in Get-ChildItem -LiteralPath $root -File -Recurse) {
            $parent = $file.Directory
            $hasLinkedParent = $false
            while ($parent -and $parent.FullName.StartsWith($rootPrefix.TrimEnd('\', '/'), [System.StringComparison]::OrdinalIgnoreCase)) {
                if ($parent.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                    $hasLinkedParent = $true
                    break
                }
                if ($parent.FullName.Equals($root, [System.StringComparison]::OrdinalIgnoreCase)) {
                    break
                }
                $parent = $parent.Parent
            }
            if ($hasLinkedParent -or ($file.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
                continue
            }
            $relativePath = $file.FullName.Substring($rootPrefix.Length)
            if ($filesByRelativePath.ContainsKey($relativePath)) {
                throw "Resource '$relativePath' exists in more than one resource folder. Keep one copy under src\main\resources or resources."
            }
            $filesByRelativePath.Add($relativePath, $file.FullName)
        }
    }

    foreach ($relativePath in $filesByRelativePath.Keys) {
        $destination = Join-Path $OutputDirectory $relativePath
        $destinationDirectory = Split-Path -Parent $destination
        New-Item -ItemType Directory -Path $destinationDirectory -Force | Out-Null
        Copy-Item -LiteralPath $filesByRelativePath[$relativePath] -Destination $destination -Force
    }
}
