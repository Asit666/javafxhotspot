$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\scripts\common.ps1')
. (Join-Path $PSScriptRoot 'test-helpers.ps1')

$fakeJdkBin = Join-Path ([System.IO.Path]::GetTempPath()) ("javafxhotspot fake jdk-" + [guid]::NewGuid().ToString('N'))
$fakeJdkLog = Join-Path $fakeJdkBin 'version-arguments.txt'
$missingJdkBin = Join-Path ([System.IO.Path]::GetTempPath()) ("javafxhotspot missing jdk-" + [guid]::NewGuid().ToString('N'))
$fakeProgramFiles = Join-Path ([System.IO.Path]::GetTempPath()) ("javafxhotspot jdk discovery-" + [guid]::NewGuid().ToString('N'))
$partialJdkBin = $null
$previousPath = $env:PATH
$previousJavaHome = $env:JAVA_HOME
$previousProgramFiles = $env:ProgramFiles
$previousFakeVersion = $env:JAVA_FAKE_VERSION
try {
    New-Item -ItemType Directory -Path $fakeJdkBin, $missingJdkBin, $fakeProgramFiles -Force | Out-Null
    $hashProbe = Join-Path $fakeJdkBin 'sha256-probe.txt'
    [System.IO.File]::WriteAllText($hashProbe, 'abc', (New-Object System.Text.UTF8Encoding($false)))
    if ((Get-Sha256FileHash -Path $hashProbe) -ne
        'BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD') {
        throw 'SHA-256 file hashing returned an unexpected digest.'
    }
    @"
@echo off
echo %1>>"$fakeJdkLog"
if "%JAVA_FAKE_VERSION%"=="8" (
  echo java version "1.8.0_402" 1>&2
) else (
  echo openjdk version "21.0.2" 1>&2
)
exit /b 0
"@ | Set-Content -LiteralPath (Join-Path $fakeJdkBin 'java.cmd') -Encoding ASCII
    @"
@echo off
echo %1>>"$fakeJdkLog"
if "%JAVA_FAKE_VERSION%"=="8" (
  echo javac 1.8.0_402 1>&2
) else (
  echo javac 21.0.2 1>&2
)
exit /b 0
"@ | Set-Content -LiteralPath (Join-Path $fakeJdkBin 'javac.cmd') -Encoding ASCII
    $env:PATH = $fakeJdkBin + ';' + $previousPath
    foreach ($fakeVersion in @(
        @{ Label = '8'; ExpectedMajor = 8 },
        @{ Label = '21'; ExpectedMajor = 21 }
    )) {
        $env:JAVA_FAKE_VERSION = $fakeVersion.Label
        $javaInfo = Get-JavaToolInfo -Name java
        $javacInfo = Get-JavaToolInfo -Name javac
        if ($javaInfo.Major -ne $fakeVersion.ExpectedMajor -or
            $javacInfo.Major -ne $fakeVersion.ExpectedMajor) {
            throw "Java version detection returned java=$($javaInfo.Major), javac=$($javacInfo.Major) for fake JDK $($fakeVersion.Label)."
        }
    }
    $queriedArguments = @(Get-Content -LiteralPath $fakeJdkLog)
    if ($queriedArguments.Count -ne 4 -or @($queriedArguments | Where-Object { $_ -ne '-version' }).Count -gt 0) {
        throw "JDK detection must use the backward-compatible -version option. Observed: $($queriedArguments -join ', ')"
    }

    $env:PATH = $missingJdkBin
    $env:JAVA_HOME = 'C:\Path\To\Your\JDK'
    $missingJavaError = $null
    try {
        Get-JavaToolInfo -Name java | Out-Null
    } catch {
        $missingJavaError = $_.Exception.Message
    }
    if ($missingJavaError -notlike "*JAVA_HOME is set to '$env:JAVA_HOME'*actual JDK root*" -or
        $missingJavaError -notlike '*add*to PATH*') {
        throw "Missing-JDK error did not explain how to fix JAVA_HOME and PATH: $missingJavaError"
    }

    $detectedJdkHome = Join-Path $fakeProgramFiles 'Eclipse Adoptium\jdk-21-test'
    $detectedJdkBin = Join-Path $detectedJdkHome 'bin'
    New-Item -ItemType Directory -Path $detectedJdkBin -Force | Out-Null
    @'
@echo off
if "%1"=="-XshowSettings:properties" (
  echo     os.arch = amd64 1>&2
)
echo openjdk version "21.0.2" 1>&2
exit /b 0
'@ | Set-Content -LiteralPath (Join-Path $detectedJdkBin 'java.cmd') -Encoding ASCII
    @'
@echo off
echo javac 21.0.2 1>&2
exit /b 0
'@ | Set-Content -LiteralPath (Join-Path $detectedJdkBin 'javac.cmd') -Encoding ASCII

    $env:ProgramFiles = $fakeProgramFiles
    $env:PATH = $missingJdkBin
    $env:JAVA_HOME = $null
    $detectedJdk = Get-CurrentJdk
    if ($detectedJdk.Major -ne 21 -or
        $detectedJdk.Java.Path -notlike "$detectedJdkBin*" -or
        $env:JAVA_HOME -ne $detectedJdkHome -or
        ($env:PATH -split ';')[0] -ne $detectedJdkBin) {
        throw "Unique Temurin JDK discovery did not initialize this process correctly: $($detectedJdk | Out-String)"
    }

    $partialJdkBin = Join-Path ([System.IO.Path]::GetTempPath()) ("javafxhotspot partial jdk path-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $partialJdkBin -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $detectedJdkBin 'java.cmd') -Destination $partialJdkBin
    $env:PATH = $partialJdkBin
    $env:JAVA_HOME = $null
    $detectedPartialJdk = Get-CurrentJdk
    if ($detectedPartialJdk.Java.Path -notlike "$detectedJdkBin*" -or
        $detectedPartialJdk.Javac.Path -notlike "$detectedJdkBin*") {
        throw 'A partial PATH JDK was not replaced by the unique complete JDK installation.'
    }

    $env:PATH = $fakeJdkBin + ';' + $previousPath
    $env:JAVA_HOME = $detectedJdkHome
    $explicitJdk = Get-CurrentJdk
    if ($explicitJdk.Java.Path -notlike "$detectedJdkBin*" -or
        $explicitJdk.Javac.Path -notlike "$detectedJdkBin*") {
        throw 'A valid JAVA_HOME did not take precedence over a different complete JDK earlier on PATH.'
    }

    $secondJdkBin = Join-Path $fakeProgramFiles 'Java\jdk-17-test\bin'
    New-Item -ItemType Directory -Path $secondJdkBin -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $secondJdkBin 'java.cmd') -Value '@echo off' -Encoding ASCII
    Set-Content -LiteralPath (Join-Path $secondJdkBin 'javac.cmd') -Value '@echo off' -Encoding ASCII
    $env:PATH = $partialJdkBin
    $env:JAVA_HOME = $null
    $multipleJdkError = $null
    try {
        Get-CurrentJdk | Out-Null
    } catch {
        $multipleJdkError = $_.Exception.Message
    }
    if ($multipleJdkError -notlike '*multiple JDKs were found*complete JDK could not be selected safely*Set JAVA_HOME*' -or
        $env:PATH -ne $partialJdkBin -or $env:JAVA_HOME) {
        throw "Ambiguous JDK discovery did not fail safely: $multipleJdkError"
    }

    $mixedJavaBin = Join-Path $fakeProgramFiles 'Java\java-only\bin'
    New-Item -ItemType Directory -Path $mixedJavaBin -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $fakeJdkBin 'java.cmd') -Destination $mixedJavaBin
    $env:ProgramFiles = $missingJdkBin
    $env:PATH = $mixedJavaBin + ';' + $fakeJdkBin
    $env:JAVA_HOME = $null
    $mixedJdkError = $null
    try {
        Get-CurrentJdk | Out-Null
    } catch {
        $mixedJdkError = $_.Exception.Message
    }
    if ($mixedJdkError -notlike '*not from the same JDK bin folder*') {
        throw "Different same-major JDK installations were not rejected: $mixedJdkError"
    }
} finally {
    $env:PATH = $previousPath
    $env:JAVA_HOME = $previousJavaHome
    $env:ProgramFiles = $previousProgramFiles
    $env:JAVA_FAKE_VERSION = $previousFakeVersion
    if (Test-Path -LiteralPath $fakeJdkBin) {
        Remove-Item -LiteralPath $fakeJdkBin -Recurse -Force
    }
    if (Test-Path -LiteralPath $missingJdkBin) {
        Remove-Item -LiteralPath $missingJdkBin -Recurse -Force
    }
    if (Test-Path -LiteralPath $fakeProgramFiles) {
        Remove-Item -LiteralPath $fakeProgramFiles -Recurse -Force
    }
    if ($partialJdkBin -and (Test-Path -LiteralPath $partialJdkBin)) {
        Remove-Item -LiteralPath $partialJdkBin -Recurse -Force
    }
}

$cases = @(
    @{ Jdk = 26; Expected = '27.0.1.1' },
    @{ Jdk = 25; Expected = '27.0.1.1' },
    @{ Jdk = 24; Expected = '26.0.2' },
    @{ Jdk = 23; Expected = '25.0.5.1' },
    @{ Jdk = 22; Expected = '24.0.2' },
    @{ Jdk = 21; Expected = '23.0.2' },
    @{ Jdk = 17; Expected = '21.0.13.1' },
    @{ Jdk = 11; Expected = '17.0.21' }
)

foreach ($case in $cases) {
    $actual = Get-CompatibleJavaFxRelease -JdkMajor $case.Jdk
    if ($actual.version -ne $case.Expected) {
        throw "JDK $($case.Jdk): expected JavaFX $($case.Expected), got $($actual.version)."
    }
}

if ((Get-JavaFxModules) -ne 'javafx.controls,javafx.fxml') {
    throw 'The default JavaFX modules should include controls and FXML only.'
}
$previousPathToFx = $env:PATH_TO_FX
$previousUserPathToFx = [Environment]::GetEnvironmentVariable('PATH_TO_FX', 'User')
$sdkFallbackRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('javafxhotspot fallback-' + [guid]::NewGuid().ToString('N'))
$incompleteLib = Join-Path $sdkFallbackRoot 'incomplete\lib'
$completeLib = Join-Path $sdkFallbackRoot 'complete\javafx-25.0.5.1-windows-x64\lib'
try {
    New-Item -ItemType Directory -Path $incompleteLib, $completeLib -Force | Out-Null
    New-TestJavaFxJar -Path (Join-Path $incompleteLib 'javafx.controls.jar')
    foreach ($jarName in @('javafx.base.jar', 'javafx.graphics.jar', 'javafx.controls.jar', 'javafx.fxml.jar')) {
        New-TestJavaFxJar -Path (Join-Path $completeLib $jarName) -Version '25.0.5.1'
    }
    $completeBin = Join-Path (Split-Path -Parent $completeLib) 'bin'
    New-Item -ItemType Directory -Path $completeBin -Force | Out-Null
    foreach ($dllName in @('glass.dll', 'javafx_font.dll', 'javafx_iio.dll', 'prism_d3d.dll', 'prism_sw.dll')) {
        Set-Content -LiteralPath (Join-Path $completeBin $dllName) -Value 'test'
    }
    $env:PATH_TO_FX = $incompleteLib
    [Environment]::SetEnvironmentVariable('PATH_TO_FX', $completeLib, 'User')
    if ((Get-InstalledJavaFxPath) -ne $completeLib) {
        throw 'An incomplete process SDK must not hide a complete persisted SDK.'
    }
    [Environment]::SetEnvironmentVariable('PATH_TO_FX', $incompleteLib, 'User')
    if ($null -ne (Get-InstalledJavaFxPath)) {
        throw 'An incomplete SDK must not be returned as a usable JavaFX SDK.'
    }
} finally {
    $env:PATH_TO_FX = $previousPathToFx
    [Environment]::SetEnvironmentVariable('PATH_TO_FX', $previousUserPathToFx, 'User')
    if (Test-Path -LiteralPath $sdkFallbackRoot) {
        Remove-Item -LiteralPath $sdkFallbackRoot -Recurse -Force
    }
}
$previousModules = $env:JAVAFX_MODULES
$previousPathToFx = $env:PATH_TO_FX
$previousUserPathToFx = [Environment]::GetEnvironmentVariable('PATH_TO_FX', 'User')
$sdkTestRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('javafxhotspot sdk validation-' + [guid]::NewGuid().ToString('N'))
$sdkTestLib = Join-Path $sdkTestRoot 'lib'
try {
    New-Item -ItemType Directory -Path $sdkTestLib -Force | Out-Null
    foreach ($jarName in @('javafx.base.jar', 'javafx.graphics.jar', 'javafx.controls.jar', 'javafx.fxml.jar')) {
        New-TestJavaFxJar -Path (Join-Path $sdkTestLib $jarName)
    }
    $sdkTestBin = Join-Path $sdkTestRoot 'bin'
    New-Item -ItemType Directory -Path $sdkTestBin -Force | Out-Null
    foreach ($dllName in @('glass.dll', 'javafx_font.dll', 'javafx_iio.dll', 'prism_d3d.dll', 'prism_sw.dll')) {
        Set-Content -LiteralPath (Join-Path $sdkTestBin $dllName) -Value 'test'
    }
    if (@(Get-JavaFxSdkJars -SdkPath $sdkTestLib).Count -ne 4) {
        throw 'JavaFX SDK validation did not return all installed JARs.'
    }
    if (@(Get-JavaFxSdkJars -SdkPath $sdkTestLib -ValidateNativeLibraries).Count -ne 4) {
        throw 'JavaFX SDK native-library validation did not preserve JAR enumeration.'
    }
    $corruptJarPath = Join-Path $sdkTestLib 'javafx.base.jar'
    [System.IO.File]::WriteAllText($corruptJarPath, 'not a valid JAR')
    try {
        Test-JavaFxJarArchive -JarPath $corruptJarPath
        throw 'A nonempty corrupt JavaFX JAR should be rejected.'
    } catch {
        if ($_.Exception.Message -notlike "*'$corruptJarPath'*not a readable archive*") {
            throw
        }
    }
    $env:PATH_TO_FX = $sdkTestLib
    [Environment]::SetEnvironmentVariable('PATH_TO_FX', $null, 'User')
    if ($null -ne (Get-InstalledJavaFxPath)) {
        throw 'SDK selection must reject a nonempty but unreadable JavaFX JAR.'
    }
    try {
        Get-RequiredJavaFxPath | Out-Null
        throw 'The command SDK-selection path must reject a nonempty but unreadable JavaFX JAR.'
    } catch {
        if ($_.Exception.Message -notlike '*incomplete or damaged*javafx.base.jar*') {
            throw
        }
    }
    try {
        Get-JavaFxJarVersion -JarPath $corruptJarPath | Out-Null
        throw 'A corrupt JavaFX base JAR must not be reported as merely version-unknown.'
    } catch {
        if ($_.Exception.Message -notlike "*'$corruptJarPath'*not a readable archive*") {
            throw
        }
    }
    New-TestJavaFxJar -Path $corruptJarPath -WithoutVersion
    if ($null -ne (Get-JavaFxJarVersion -JarPath $corruptJarPath)) {
        throw 'A valid JavaFX JAR without version metadata should be reported as version-unknown.'
    }
    New-TestJavaFxJar -Path $corruptJarPath
    [System.IO.File]::WriteAllText((Join-Path $sdkTestBin 'glass.dll'), '')
    try {
        Get-JavaFxSdkJars -SdkPath $sdkTestLib -ValidateNativeLibraries | Out-Null
        throw 'An empty required JavaFX native DLL should be rejected.'
    } catch {
        if ($_.Exception.Message -notlike '*incomplete or damaged*glass.dll*') {
            throw
        }
    }
    Set-Content -LiteralPath (Join-Path $sdkTestBin 'glass.dll') -Value 'test'
    Remove-Item -LiteralPath (Join-Path $sdkTestBin 'prism_sw.dll') -Force
    try {
        Get-JavaFxSdkJars -SdkPath $sdkTestLib -ValidateNativeLibraries | Out-Null
        throw 'A missing required JavaFX native DLL should be rejected.'
    } catch {
        if ($_.Exception.Message -notlike '*incomplete or damaged*prism_sw.dll*') {
            throw
        }
    }

    $env:JAVAFX_MODULES = 'javafx.controls, javafx.media'
    if ((Get-JavaFxModules) -ne 'javafx.controls,javafx.media') {
        throw 'Custom JavaFX module selection was not preserved.'
    }
    $env:JAVAFX_MODULES = 'javafx.controls, javafx.controls'
    if ((Get-JavaFxModules -SdkPath $sdkTestLib) -ne 'javafx.controls') {
        throw 'Duplicate JavaFX modules should be removed and requested modules validated against the SDK.'
    }
    $env:JAVAFX_MODULES = 'javafx.controls,javafx.web'
    try {
        Get-JavaFxModules -SdkPath $sdkTestLib | Out-Null
        throw 'A JavaFX module missing from the installed SDK should be rejected.'
    } catch {
        if ($_.Exception.Message -notlike "JavaFX module 'javafx.web' was requested*") {
            throw
        }
    }
    $env:JAVAFX_MODULES = 'javafx.Controls'
    try {
        Get-JavaFxModules | Out-Null
        throw 'Non-canonical JavaFX module names should be rejected.'
    } catch {
        if ($_.Exception.Message -notlike 'Invalid JAVAFX_MODULES value*') {
            throw
        }
    }

    [System.IO.File]::WriteAllText((Join-Path $sdkTestLib 'javafx.fxml.jar'), '')
    try {
        Get-JavaFxSdkJars -SdkPath $sdkTestLib | Out-Null
        throw 'An empty required JavaFX JAR should be rejected.'
    } catch {
        if ($_.Exception.Message -notlike '*incomplete or damaged*javafx.fxml.jar*') {
            throw
        }
    }

    $env:JAVAFX_MODULES = 'javafx.controls,javafx.web;Remove-Item'
    try {
        Get-JavaFxModules | Out-Null
        throw 'Invalid JavaFX module input should be rejected.'
    } catch {
        if ($_.Exception.Message -notlike 'Invalid JAVAFX_MODULES value*') {
            throw
        }
    }
} finally {
    $env:JAVAFX_MODULES = $previousModules
    $env:PATH_TO_FX = $previousPathToFx
    [Environment]::SetEnvironmentVariable('PATH_TO_FX', $previousUserPathToFx, 'User')
    if (Test-Path -LiteralPath $sdkTestRoot) {
        Remove-Item -LiteralPath $sdkTestRoot -Recurse -Force
    }
}

$mismatchRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('javafxhotspot mismatch-' + [guid]::NewGuid().ToString('N'))
$mismatchLib = Join-Path $mismatchRoot 'javafx-27.0.1.1-windows-x64\lib'
try {
    New-Item -ItemType Directory -Path $mismatchLib -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $mismatchRoot 'javafx-27.0.1.1-windows-x64\javafx-version.txt') -Value '21.0.13.1'
    $metadataCheck = Test-JavaFxSdkVersionMetadata -SdkPath $mismatchLib -ExpectedVersion '27.0.1.1'
    if ($metadataCheck.Matches -or $metadataCheck.Found -ne '21.0.13.1') {
        throw 'Existing SDK metadata mismatch was not detected.'
    }
    Remove-Item -LiteralPath (Join-Path $mismatchRoot 'javafx-27.0.1.1-windows-x64\javafx-version.txt')
    $missingMetadata = Test-JavaFxSdkVersionMetadata -SdkPath $mismatchLib -ExpectedVersion '27.0.1.1'
    if ($missingMetadata.Matches -or $null -ne $missingMetadata.Found) {
        throw 'Missing SDK version metadata must be reported as unverified, not as a match.'
    }
    $baseJar = Join-Path $mismatchLib 'javafx.base.jar'
    New-TestJavaFxJar -Path $baseJar -Version '21.0.13.1'
    if ((Get-JavaFxJarVersion -JarPath $baseJar) -ne '21.0.13.1') {
        throw 'JavaFX JAR manifest version was not detected.'
    }
    $requiredSdkJars = @('javafx.base.jar', 'javafx.graphics.jar', 'javafx.controls.jar', 'javafx.fxml.jar')
    foreach ($jarName in $requiredSdkJars) {
        New-TestJavaFxJar -Path (Join-Path $mismatchLib $jarName) -Version '27.0.1.1'
    }
    New-TestJavaFxJar -Path (Join-Path $mismatchLib 'javafx.controls.jar') -Version '21.0.13.1'
    New-TestJavaFxJar -Path (Join-Path $mismatchLib 'javafx.fxml.jar') -WithoutVersion
    $jarVersions = Test-JavaFxSdkJarVersions -SdkPath $mismatchLib `
        -ExpectedVersion '27.0.1.1' -RequiredJars $requiredSdkJars
    if (@($jarVersions.Mismatches | Where-Object { $_ -like 'javafx.controls.jar*' }).Count -ne 1 -or
        @($jarVersions.Unverifiable | Where-Object { $_ -eq 'javafx.fxml.jar' }).Count -ne 1) {
        throw 'All available embedded JAR versions must be checked, with unverifiable JARs reported explicitly.'
    }
    New-TestJavaFxJar -Path (Join-Path $mismatchLib 'javafx.controls.jar') -Version '27.0.1.1'
    $integrityJars = [ordered]@{}
    foreach ($jarName in $requiredSdkJars) {
        $integrityJars[$jarName] = (Get-FileHash -LiteralPath (Join-Path $mismatchLib $jarName) -Algorithm SHA256).Hash
    }
    $integrityPath = Join-Path $mismatchRoot 'javafx-27.0.1.1-windows-x64\javafx-sdk-integrity.json'
    $integrityBin = Join-Path (Split-Path -Parent $mismatchLib) 'bin'
    New-Item -ItemType Directory -Path $integrityBin -Force | Out-Null
    $integrityNativeLibraries = [ordered]@{}
    foreach ($libraryName in @('glass.dll', 'javafx_font.dll', 'javafx_iio.dll', 'prism_d3d.dll', 'prism_sw.dll')) {
        $libraryPath = Join-Path $integrityBin $libraryName
        Set-Content -LiteralPath $libraryPath -Value "verified $libraryName"
        $integrityNativeLibraries[$libraryName] = (Get-FileHash -LiteralPath $libraryPath -Algorithm SHA256).Hash
    }
    [pscustomobject]@{
        Version = '27.0.1.1'
        Jars = $integrityJars
        NativeLibraries = $integrityNativeLibraries
    } |
        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $integrityPath
    $integrityCheck = Test-JavaFxSdkJarIntegrityMetadata -SdkPath $mismatchLib `
        -ExpectedVersion '27.0.1.1' -RequiredJars $requiredSdkJars `
        -RequiredNativeLibraries @('glass.dll', 'javafx_font.dll', 'javafx_iio.dll', 'prism_d3d.dll', 'prism_sw.dll')
    if (-not $integrityCheck.Matches) {
        throw 'Matching integrity metadata should verify JARs and DLLs whose embedded versions are unavailable.'
    }
    Set-Content -LiteralPath (Join-Path $integrityBin 'glass.dll') -Value 'modified'
    $integrityCheck = Test-JavaFxSdkJarIntegrityMetadata -SdkPath $mismatchLib `
        -ExpectedVersion '27.0.1.1' -RequiredJars $requiredSdkJars `
        -RequiredNativeLibraries @('glass.dll', 'javafx_font.dll', 'javafx_iio.dll', 'prism_d3d.dll', 'prism_sw.dll')
    if ($integrityCheck.Matches -or
        @($integrityCheck.Failures | Where-Object { $_ -like 'glass.dll hash does not match' }).Count -ne 1) {
        throw 'Changed native DLL contents must invalidate SDK integrity metadata.'
    }
    try {
        Get-JavaFxSdkJars -SdkPath $mismatchLib -ValidateNativeLibraries | Out-Null
        throw 'Normal SDK selection must reject a native DLL that no longer matches recorded integrity.'
    } catch {
        if ($_.Exception.Message -notlike '*integrity metadata verification failed*glass.dll hash does not match*') {
            throw
        }
    }
    Set-Content -LiteralPath (Join-Path $integrityBin 'glass.dll') -Value 'verified glass.dll'
    New-TestJavaFxJar -Path (Join-Path $mismatchLib 'javafx.fxml.jar') -Version '25.0.5.1'
    $integrityCheck = Test-JavaFxSdkJarIntegrityMetadata -SdkPath $mismatchLib `
        -ExpectedVersion '27.0.1.1' -RequiredJars $requiredSdkJars
    if ($integrityCheck.Matches) {
        throw 'Changed JAR contents must invalidate the SDK integrity metadata.'
    }
} finally {
    if (Test-Path -LiteralPath $mismatchRoot) {
        Remove-Item -LiteralPath $mismatchRoot -Recurse -Force
    }
}

$metadataRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('javafxhotspot metadata-' + [guid]::NewGuid().ToString('N'))
$metadataLib = Join-Path $metadataRoot 'MyCustomSDK\lib'
try {
    New-Item -ItemType Directory -Path $metadataLib -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $metadataRoot 'MyCustomSDK\javafx-version.txt') -Value '25.0.5.1'
    Assert-JavaFxMatchesJdk -JdkMajor 25 -SdkPath $metadataLib
    try {
        Assert-JavaFxMatchesJdk -JdkMajor 21 -SdkPath $metadataLib
        throw 'Custom SDK metadata should enforce its minimum JDK.'
    } catch {
        if ($_.Exception.Message -notlike 'JavaFX 25.0.5.1 requires JDK 23*') {
            throw
        }
    }
    Set-Content -LiteralPath (Join-Path $metadataRoot 'MyCustomSDK\javafx-version.txt') -Value '99.0.0'
    try {
        Assert-JavaFxMatchesJdk -JdkMajor 25 -SdkPath $metadataLib
        throw 'Unknown JavaFX SDK versions should be rejected.'
    } catch {
        if ($_.Exception.Message -notlike "Unknown JavaFX SDK version '99.0.0'*") {
            throw
        }
    }
} finally {
    if (Test-Path -LiteralPath $metadataRoot) {
        Remove-Item -LiteralPath $metadataRoot -Recurse -Force
    }
}

$publicationRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('javafxhotspot publication-' + [guid]::NewGuid().ToString('N'))
$publicationStage = Join-Path $publicationRoot 'stage'
$publicationBackup = Join-Path $publicationRoot 'backup'
$publicationTarget = Join-Path $publicationRoot 'managed'
$blockedParent = Join-Path $publicationRoot 'blocked-parent'
$publicationJournal = [System.Collections.Generic.List[object]]::new()
try {
    New-Item -ItemType Directory -Path $publicationStage, $publicationTarget -Force | Out-Null
    $oldManagedFile = Join-Path $publicationTarget 'javafx.cmd'
    $newManagedFile = Join-Path $publicationStage 'javafx.cmd'
    Set-Content -LiteralPath $oldManagedFile -Value 'old-launcher'
    Set-Content -LiteralPath $newManagedFile -Value 'new-launcher'
    Set-Content -LiteralPath $blockedParent -Value 'block'
    $secondStagedFile = Join-Path $publicationStage 'javafxsetup.cmd'
    Set-Content -LiteralPath $secondStagedFile -Value 'new-setup'
    $publicationFailure = $null
    try {
        Publish-InstallationFileSet -Items @(
            [pscustomobject]@{ Source = $newManagedFile; Destination = $oldManagedFile },
            [pscustomobject]@{ Source = $secondStagedFile; Destination = (Join-Path $blockedParent 'javafxsetup.cmd') }
        ) -BackupDirectory $publicationBackup -Journal $publicationJournal
    } catch {
        $publicationFailure = $_.Exception.Message
    }
    if (-not $publicationFailure -or
        (Get-Content -LiteralPath $oldManagedFile -Raw) -notmatch 'old-launcher' -or
        (Get-Content -LiteralPath $blockedParent -Raw) -notmatch 'block') {
        throw 'A failed staged file publication did not restore previously installed files.'
    }

    $retentionRoot = Join-Path $publicationRoot 'retention'
    $retentionStage = Join-Path $retentionRoot 'stage'
    $retentionTarget = Join-Path $retentionRoot 'managed'
    $retentionBackup = Join-Path $retentionRoot 'backup'
    New-Item -ItemType Directory -Path $retentionStage, $retentionTarget -Force | Out-Null
    $retainedOldFile = Join-Path $retentionTarget 'javafxc.cmd'
    $retainedNewFile = Join-Path $retentionStage 'javafxc.cmd'
    Set-Content -LiteralPath $retainedOldFile -Value 'recoverable-old-launcher'
    Set-Content -LiteralPath $retainedNewFile -Value 'new-launcher'
    $missingStagedFile = Join-Path $retentionStage 'missing.cmd'
    $retentionJournal = [System.Collections.Generic.List[object]]::new()
    $global:blockedRestoreSource = Join-Path $retentionBackup 'file-000'
    $global:blockedRestoreDestination = $retainedOldFile
    function global:Move-Item {
        [CmdletBinding()]
        param(
            [string] $LiteralPath,
            [string] $Destination,
            [switch] $Force
        )
        if ($LiteralPath -eq $global:blockedRestoreSource -and
            $Destination -eq $global:blockedRestoreDestination) {
            throw 'Simulated failure restoring the original installation file.'
        }
        Microsoft.PowerShell.Management\Move-Item -LiteralPath $LiteralPath `
            -Destination $Destination -Force:$Force -ErrorAction Stop
    }
    try {
        try {
            Publish-InstallationFileSet -Items @(
                [pscustomobject]@{ Source = $retainedNewFile; Destination = $retainedOldFile },
                [pscustomobject]@{ Source = $missingStagedFile; Destination = (Join-Path $retentionTarget 'javafxsetup.cmd') }
            ) -BackupDirectory $retentionBackup -Journal $retentionJournal
        } catch {
            $publicationFailure = $_.Exception.Message
        }
        $retryFailure = $null
        try {
            Restore-InstallationFileSet -Journal $retentionJournal.ToArray()
        } catch {
            $retryFailure = $_.Exception.Message
        }
        if (-not $publicationFailure -or -not $retryFailure -or
            -not (Test-Path -LiteralPath $global:blockedRestoreSource -PathType Leaf) -or
            (Get-Content -LiteralPath $global:blockedRestoreSource -Raw) -notmatch 'recoverable-old-launcher') {
            $backupExists = Test-Path -LiteralPath $global:blockedRestoreSource -PathType Leaf
            $backupContents = if ($backupExists) { Get-Content -LiteralPath $global:blockedRestoreSource -Raw } else { '(missing)' }
            throw "A failed automatic and retried rollback must leave the original file backup available. Publish='$publicationFailure'; retry='$retryFailure'; backupExists=$backupExists; backupContents='$backupContents'."
        }
    } finally {
        function global:Remove-JavaFxMoveItemTestMock {
            Remove-Item Function:\Move-Item -Force -ErrorAction SilentlyContinue
            Remove-Item Function:\Remove-JavaFxMoveItemTestMock -Force -ErrorAction SilentlyContinue
        }
        Remove-JavaFxMoveItemTestMock
        Remove-Variable blockedRestoreSource, blockedRestoreDestination -Scope Global -ErrorAction SilentlyContinue
    }
} finally {
    if (Test-Path -LiteralPath $publicationRoot) {
        Remove-Item -LiteralPath $publicationRoot -Recurse -Force
    }
}

Assert-JavaFxMatchesJdk -JdkMajor 25 -SdkPath 'C:\JavaFX\javafx-sdk-25.0.5.1\lib'
try {
    Assert-JavaFxMatchesJdk -JdkMajor 21 -SdkPath 'C:\JavaFX\javafx-25.0.5.1-windows-x64\lib'
    throw 'JavaFX 25 should not run on JDK 21.'
} catch {
    if ($_.Exception.Message -notlike 'JavaFX 25.0.5.1 requires JDK 23*') {
        throw
    }
}

try {
    Get-CompatibleJavaFxRelease -JdkMajor 10 | Out-Null
    throw 'JDK 10 should not have a supported JavaFX release.'
} catch {
    if ($_.Exception.Message -notlike 'JDK 10 is not supported*') {
        throw
    }
}

Write-Host "Passed $($cases.Count) JavaFX/JDK compatibility cases and the unsupported-JDK check."
