[CmdletBinding()]
param(
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)]
    [string[]] $CommandArguments
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\common.ps1')

if (-not $CommandArguments -or $CommandArguments.Count -eq 0) {
    throw 'Usage: javafx [JVM options] ClassName [application arguments]'
}

$sdk = Get-RequiredJavaFxPath

$vmOptions = [System.Collections.Generic.List[string]]::new()
$programArguments = [System.Collections.Generic.List[string]]::new()
$optionsRequiringValue = @(
    '--add-opens',
    '--add-exports',
    '--add-reads',
    '--limit-modules',
    '--add-modules',
    '--module-path',
    '--upgrade-module-path',
    '--class-path',
    '--source-path',
    '--patch-module',
    '--enable-native-access',
    '-cp',
    '-classpath',
    '-p'
)
$managedOptions = @('--module-path', '--upgrade-module-path', '--class-path', '-cp', '-classpath', '-p')
$className = $null
for ($argumentIndex = 0; $argumentIndex -lt $CommandArguments.Count; $argumentIndex++) {
    $argument = $CommandArguments[$argumentIndex]
    if ($className) {
        $programArguments.Add($argument)
        continue
    }

    if ($argument -eq '--') {
        $argumentIndex++
        if ($argumentIndex -ge $CommandArguments.Count) {
            throw 'Missing main class after --.'
        }
        $className = $CommandArguments[$argumentIndex]
        continue
    }

    if ($argument -match '^-Xm([sx])(.+)$') {
        if ($argument -notmatch '^-Xm[sx][1-9]\d*[kKmMgG]?$') {
            throw "Invalid JVM memory option '$argument'. Use a positive size such as -Xmx512m."
        }
        if (($argument.StartsWith('-Xmx') -and @($vmOptions | Where-Object { $_ -like '-Xmx*' }).Count -gt 0) -or
            ($argument.StartsWith('-Xms') -and @($vmOptions | Where-Object { $_ -like '-Xms*' }).Count -gt 0)) {
            throw "Specify each JVM memory option only once: '$argument'."
        }
        $vmOptions.Add($argument)
        continue
    }

    if ($argument.StartsWith('-')) {
        if ($managedOptions -contains $argument -or
            $argument -match '^(--module-path|--upgrade-module-path|--class-path)=') {
            throw "JVM option '$argument' conflicts with JavaFX Hotspot's managed JavaFX module path or application class path."
        }
        $vmOptions.Add($argument)
        if ($optionsRequiringValue -contains $argument) {
            $argumentIndex++
            if ($argumentIndex -ge $CommandArguments.Count) {
                throw "JVM option '$argument' requires a value."
            }
            $vmOptions.Add($CommandArguments[$argumentIndex])
        }
        continue
    }

    $className = $argument
}

if (-not $className) {
    throw 'Missing main class. Usage: javafx [JVM options] ClassName [application arguments]'
}

$mainClass = $className
if ($className.EndsWith('.java', [System.StringComparison]::OrdinalIgnoreCase)) {
    $source = Resolve-JavaSource -Source $className
    $simpleName = [System.IO.Path]::GetFileNameWithoutExtension($source)
    $packageName = Get-JavaPackageName -SourcePath $source
    $mainClass = if ($packageName) { "$packageName.$simpleName" } else { $simpleName }
} elseif ($className -notmatch '\.') {
    try {
        $source = Resolve-JavaSource -Source "$className.java"
        $simpleName = [System.IO.Path]::GetFileNameWithoutExtension($source)
        $packageName = Get-JavaPackageName -SourcePath $source
        $mainClass = if ($packageName) { "$packageName.$simpleName" } else { $simpleName }
    } catch {
        if ($_.Exception.Message -like 'Found multiple files named*') {
            throw
        }
        if ($_.Exception.Message -notlike "Could not find '*.java' in the current folder or its project subfolders.") {
            throw
        }
    }
}

$classDirectory = Join-Path (Get-Location).Path 'build\classes'
if (-not (Test-Path -LiteralPath $classDirectory -PathType Container)) {
    throw 'No build\classes folder found. Run javafxc MyApp.java first.'
}

$jdk = Get-CurrentJdk
Assert-JavaFxMatchesJdk -JdkMajor $jdk.Major -SdkPath $sdk

$modules = Get-JavaFxModules -SdkPath $sdk
$nativeAccessOptions = if ($jdk.Major -ge 24) {
    $nativeAccessModules = [System.Collections.Generic.List[string]]::new()
    $nativeAccessModules.Add('javafx.graphics')
    foreach ($moduleName in @('javafx.graphics', 'javafx.media', 'javafx.web')) {
        if ($modules -split ',' -contains $moduleName -and
            $nativeAccessModules -notcontains $moduleName) {
            $nativeAccessModules.Add($moduleName)
        }
    }
    if ($nativeAccessModules.Count -gt 0) {
        $nativeAccessValue = $nativeAccessModules -join ','
        ,("--enable-native-access=$nativeAccessValue")
    } else {
        @()
    }
} else {
    @()
}
$arguments = @('--module-path', $sdk, '--add-modules', $modules) +
    $nativeAccessOptions +
    $vmOptions.ToArray() +
    @('-cp', $classDirectory, $mainClass) +
    $programArguments.ToArray()
& $jdk.Java.Path @arguments
exit $LASTEXITCODE
