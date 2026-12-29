$ErrorActionPreference = 'Stop'

$repositoryRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'test-helpers.ps1')
$setupScript = Join-Path $repositoryRoot 'bin\javafxsetup-impl.ps1'
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("javafxhotspot ide test-" + [guid]::NewGuid().ToString('N'))
$sdkPath = Join-Path $tempRoot 'fake-sdk\lib'
$projectPath = Join-Path $tempRoot 'project'
$testBin = Join-Path $tempRoot 'bin'
$testScripts = Join-Path $tempRoot 'scripts'
$previousPathToFx = $env:PATH_TO_FX
$previousPath = $env:PATH

try {
    New-Item -ItemType Directory -Path $sdkPath, (Join-Path $projectPath '.vscode'), $testBin, $testScripts -Force | Out-Null
    foreach ($jarName in @('javafx.base.jar', 'javafx.controls.jar', 'javafx.fxml.jar', 'javafx.graphics.jar')) {
        New-TestJavaFxJar -Path (Join-Path $sdkPath $jarName)
    }
    $fakeSdkBin = Join-Path (Split-Path -Parent $sdkPath) 'bin'
    New-Item -ItemType Directory -Path $fakeSdkBin -Force | Out-Null
    foreach ($dllName in @('glass.dll', 'javafx_font.dll', 'javafx_iio.dll', 'prism_d3d.dll', 'prism_sw.dll')) {
        Set-Content -LiteralPath (Join-Path $fakeSdkBin $dllName) -Value 'test'
    }
    $env:PATH_TO_FX = $sdkPath

    Copy-Item -LiteralPath (Join-Path $repositoryRoot 'bin\javafxsetup.cmd') -Destination $testBin
    Copy-Item -LiteralPath $setupScript -Destination $testBin
    Copy-Item -LiteralPath (Join-Path $repositoryRoot 'scripts\common.ps1') -Destination $testScripts
    $env:PATH = $testBin + ';' + $previousPath
    $setupCommand = Get-Command javafxsetup -CommandType Application -ErrorAction Stop |
        Select-Object -First 1
    if ([System.IO.Path]::GetExtension($setupCommand.Source) -ne '.cmd') {
        throw 'PowerShell should resolve javafxsetup to its policy-bypassing CMD launcher.'
    }

    $settingsPath = Join-Path $projectPath '.vscode\settings.json'
    @'
{
  "java.project.sourcePaths": ["src/main/java"],
  "java.project.referencedLibraries": [
    "C:/old/javafx-sdk-21.0.1/lib/*.jar",
    "libs/example.jar",
  ],
  "example.url": "https://example.com/path/*literal*/",
  "example.escaped": "quote: \" slash: \\ // /*",
  "files.encoding": "utf8", // preserve this unrelated setting
}
'@ | Set-Content -LiteralPath $settingsPath
    New-Item -ItemType Directory -Path @(
        (Join-Path $projectPath 'src\main\java'),
        (Join-Path $projectPath 'src\main\resources'),
        (Join-Path $projectPath 'nbproject')
    ) -Force | Out-Null
    @'
javac.classpath=${file.reference.libs-example.jar}
run.classpath=${javac.classpath}
run.jvmargs=-Xmx512m --module-path "C:/old/javafx-sdk-21.0.1/lib" --add-modules javafx.controls
'@ | Set-Content -LiteralPath (Join-Path $projectPath 'nbproject\project.properties')
    @'
<?xml version="1.0" encoding="UTF-8"?>
<classpath>
  <classpathentry kind="src" path="src/test/java"/>
  <classpathentry kind="lib" path="libs/example.jar"/>
  <classpathentry kind="output" path="bin"/>
</classpath>
'@ | Set-Content -LiteralPath (Join-Path $projectPath '.classpath')
  @'
<?xml version="1.0" encoding="UTF-8"?>
<module type="JAVA_MODULE" version="4">
  <component name="NewModuleRootManager">
  <content url="file://$MODULE_DIR$">
    <sourceFolder url="file://$MODULE_DIR$/src/test/java" isTestSource="true"/>
  </content>
  <orderEntry type="inheritedJdk"/>
  </component>
</module>
'@ | Set-Content -LiteralPath (Join-Path $projectPath 'project.iml')

  & $setupCommand.Source $projectPath -IDE all
    if ($LASTEXITCODE -ne 0) {
        throw 'The javafxsetup command wrapper failed on the first run.'
    }
    & $setupCommand.Source $projectPath -IDE all
    if ($LASTEXITCODE -ne 0) {
        throw 'The javafxsetup command wrapper failed on the second run.'
    }

    $normalizedSettingsText = Get-Content -LiteralPath $settingsPath -Raw
    $settingsJson = $normalizedSettingsText -replace '(?m)^// preserve this unrelated setting\r?$', ''
    $settings = $settingsJson | ConvertFrom-Json
    $libraries = @($settings.'java.project.referencedLibraries')
    $expectedFxPath = $sdkPath.Replace('\', '/') + '/*.jar'
    [xml] $eclipseClasspath = Get-Content -LiteralPath (Join-Path $projectPath '.classpath') -Raw
    [xml] $eclipseProject = Get-Content -LiteralPath (Join-Path $projectPath '.project') -Raw
    [xml] $intellijLibrary = Get-Content -LiteralPath (Join-Path $projectPath '.idea\libraries\JavaFX_Hotspot.xml') -Raw
    [xml] $intellijModule = Get-Content -LiteralPath (Join-Path $projectPath 'project.iml') -Raw
    [xml] $intellijModules = Get-Content -LiteralPath (Join-Path $projectPath '.idea\modules.xml') -Raw
    $netBeansProperties = Get-Content -LiteralPath (Join-Path $projectPath 'nbproject\project.properties') -Raw
    $eclipseJavaFxEntries = @($eclipseClasspath.classpath.classpathentry | Where-Object { $_.path -match 'javafx.*\.jar' })
    $netBeansRuntimeArgs = @($netBeansProperties -split "`r?`n" | Where-Object { $_ -match '^run\.jvmargs=' })
    $netBeansJavaFxReferenceCount = [regex]::Matches(
        (($netBeansProperties -split "`r?`n" | Where-Object { $_ -match '^javac\.classpath=' }) -join ''),
        'file\.reference\.javafx\.controls\.jar').Count
    if ($settings.'java.project.sourcePaths'[0] -ne 'src/main/java' -or
        $settings.'files.encoding' -ne 'utf8' -or
        $settings.'example.url' -ne 'https://example.com/path/*literal*/' -or
        $settings.'example.escaped' -ne 'quote: " slash: \ // /*' -or
        $normalizedSettingsText -notmatch '// preserve this unrelated setting' -or
        $libraries -notcontains 'libs/example.jar' -or
        $libraries -notcontains $expectedFxPath -or
        @($libraries | Where-Object { $_ -match 'old/javafx-sdk' }).Count -gt 0 -or
        @($libraries | Where-Object { $_ -eq $expectedFxPath }).Count -ne 1 -or
        $eclipseJavaFxEntries.Count -ne 4 -or
        @($eclipseClasspath.classpath.classpathentry | Where-Object { $_.path -eq 'libs/example.jar' }).Count -ne 1 -or
        @($eclipseClasspath.classpath.classpathentry | Where-Object { $_.path -eq 'src/main/java' }).Count -ne 1 -or
        @($eclipseClasspath.classpath.classpathentry | Where-Object { $_.path -eq 'src/main/resources' }).Count -ne 1 -or
        @($eclipseClasspath.classpath.classpathentry | Where-Object { $_.path -eq 'src/test/java' }).Count -ne 1 -or
        @($eclipseClasspath.classpath.classpathentry | Where-Object {
            $_.kind -eq 'con' -and $_.path -eq 'org.eclipse.jdt.launching.JRE_CONTAINER'
        }).Count -ne 1 -or
        -not $eclipseProject.projectDescription.SelectSingleNode('comment') -or
        -not $eclipseProject.projectDescription.SelectSingleNode('projects') -or
        @($eclipseProject.projectDescription.natures.nature | Where-Object { $_ -eq 'org.eclipse.jdt.core.javanature' }).Count -ne 1 -or
        @($intellijLibrary.component.library.CLASSES.root | Where-Object { $_.url -like 'jar://*/javafx.controls.jar!/' }).Count -ne 1 -or
        @($intellijModule.module.component.content.sourceFolder | Where-Object {
            $_.url -eq 'file://$MODULE_DIR$/src/main/java' -and $_.isTestSource -eq 'false'
        }).Count -ne 1 -or
        @($intellijModule.module.component.content.sourceFolder | Where-Object {
            $_.url -eq 'file://$MODULE_DIR$/src/main/resources' -and $_.type -eq 'java-resource'
        }).Count -ne 1 -or
        @($intellijModule.module.component.content.sourceFolder | Where-Object {
            $_.url -eq 'file://$MODULE_DIR$/src/test/java' -and $_.isTestSource -eq 'true'
        }).Count -ne 1 -or
        @($intellijModule.module.component.orderEntry | Where-Object {
            $_.type -eq 'module-library' -and $_.library.name -eq 'JavaFX Hotspot'
        }).Count -ne 1 -or
        @($intellijModule.module.component.orderEntry.library.CLASSES.root | Where-Object {
            $_.url -like 'jar://*/javafx.controls.jar!/'
        }).Count -ne 1 -or
        @($intellijModules.project.component.modules.module | Where-Object { $_.filepath -eq '$PROJECT_DIR$/project.iml' }).Count -ne 1 -or
        $netBeansProperties -notmatch 'javac\.classpath=.*file\.reference\.javafx\.controls\.jar' -or
        $netBeansProperties -notmatch 'javac\.classpath=.*file\.reference\.libs-example\.jar' -or
        $netBeansJavaFxReferenceCount -ne 1 -or
        $netBeansRuntimeArgs.Count -ne 1 -or
        $netBeansRuntimeArgs[0] -notmatch [regex]::Escape($sdkPath.Replace('\', '/')) -or
        $netBeansRuntimeArgs[0] -notmatch 'javafx\.controls,javafx\.fxml' -or
        $netBeansRuntimeArgs[0] -match 'old/javafx-sdk') {
        throw 'javafxsetup did not configure the expected IDE projects while preserving existing settings and JSONC comments.'
    }

    $netBeansEdgeProject = Join-Path $tempRoot 'netbeans-edge-project'
    $netBeansEdgeDirectory = Join-Path $netBeansEdgeProject 'nbproject'
    New-Item -ItemType Directory -Path $netBeansEdgeDirectory -Force | Out-Null
    @'
javac.classpath=\
    ${file.reference.libs-example.jar}
run.classpath=${javac.classpath}
run.jvmargs=-Xmx512m --module-path="C:/old/javafx-sdk/lib" --enable-native-access=javafx.swing,javafx.user-custom
'@ | Set-Content -LiteralPath (Join-Path $netBeansEdgeDirectory 'project.properties')
    & $setupScript $netBeansEdgeProject -IDE netbeans
    if ($LASTEXITCODE -ne 0) {
        throw 'javafxsetup failed on a NetBeans project with continued classpath properties and equals-form JavaFX VM options.'
    }
    $netBeansEdgeProperties = Get-Content -LiteralPath (Join-Path $netBeansEdgeDirectory 'project.properties') -Raw
    if ($netBeansEdgeProperties -match '(?m)^javac\.classpath=\\\s*$' -or
        $netBeansEdgeProperties -notmatch '(?m)^javac\.classpath=.*\$\{file\.reference\.libs-example\.jar\}' -or
        $netBeansEdgeProperties -notmatch '(?m)^javac\.classpath=.*\$\{file\.reference\.javafx\.controls\.jar\}' -or
        $netBeansEdgeProperties -notmatch '(?m)^run\.jvmargs=-Xmx512m --module-path "[^"]+" --add-modules javafx\.controls,javafx\.fxml' -or
        $netBeansEdgeProperties -notmatch 'javafx\.swing,javafx\.user-custom' -or
        $netBeansEdgeProperties -match 'old/javafx-sdk') {
        throw "NetBeans setup did not preserve continued classpath values and replace both JavaFX runtime options. Result: $netBeansEdgeProperties"
    }

    $netBeansEdgeProperties = $netBeansEdgeProperties -replace '(?m)^run\.jvmargs=.*\r?$', 'run.jvmargs=-Xmx512m --module-path="C:/old/javafx-sdk/lib" --add-modules=javafx.controls'
    [System.IO.File]::WriteAllText(
        (Join-Path $netBeansEdgeDirectory 'project.properties'),
        $netBeansEdgeProperties,
        (New-Object System.Text.UTF8Encoding($false)))
    & $setupScript $netBeansEdgeProject -IDE netbeans
    if ($LASTEXITCODE -ne 0) {
        throw 'javafxsetup failed to replace equals-form NetBeans JavaFX VM options.'
    }
    $netBeansEdgeProperties = Get-Content -LiteralPath (Join-Path $netBeansEdgeDirectory 'project.properties') -Raw
    if ($netBeansEdgeProperties -notmatch '(?m)^run\.jvmargs=-Xmx512m --module-path "[^"]+" --add-modules javafx\.controls,javafx\.fxml' -or
        $netBeansEdgeProperties -match 'old/javafx-sdk') {
        throw "NetBeans setup did not replace equals-form JavaFX VM options. Result: $netBeansEdgeProperties"
    }

    $simpleSourceProject = Join-Path $tempRoot 'simple-source-eclipse-project'
    New-Item -ItemType Directory -Path (Join-Path $simpleSourceProject 'src') -Force | Out-Null
    & $setupCommand.Source $simpleSourceProject -IDE eclipse
    if ($LASTEXITCODE -ne 0) {
        throw 'javafxsetup failed for an Eclipse project with a plain src source folder.'
    }
    [xml] $simpleSourceClasspath = Get-Content -LiteralPath (Join-Path $simpleSourceProject '.classpath') -Raw
    if (@($simpleSourceClasspath.classpath.classpathentry | Where-Object {
        $_.kind -eq 'src' -and $_.path -eq 'src'
    }).Count -ne 1 -or
        @($simpleSourceClasspath.classpath.classpathentry | Where-Object {
            $_.kind -eq 'con' -and $_.path -eq 'org.eclipse.jdt.launching.JRE_CONTAINER'
        }).Count -ne 1) {
        throw 'Eclipse setup did not add both the plain src source folder and JDK container.'
    }

    $invalidProjectPath = Join-Path $tempRoot 'invalid-jsonc-project'
    $invalidSettingsPath = Join-Path $invalidProjectPath '.vscode\settings.json'
    New-Item -ItemType Directory -Path (Split-Path -Parent $invalidSettingsPath) -Force | Out-Null
    '{"files.encoding":"utf8"} /* unfinished comment' | Set-Content -LiteralPath $invalidSettingsPath
    $invalidSetupFailure = $null
    try {
        & $setupScript $invalidProjectPath -IDE all
    } catch {
        $invalidSetupFailure = $_.Exception.Message
    }
    if ($invalidSetupFailure -notmatch 'JavaFX IDE setup FAILED' -or
        $invalidSetupFailure -notmatch 'VS Code: Could not read .* as JSONC' -or
        (Get-Content -LiteralPath $invalidSettingsPath -Raw) -notmatch 'unfinished comment' -or
        -not (Test-Path -LiteralPath (Join-Path $invalidProjectPath '.classpath') -PathType Leaf) -or
        -not (Test-Path -LiteralPath (Join-Path $invalidProjectPath '.idea\libraries\JavaFX_Hotspot.xml') -PathType Leaf)) {
        throw 'javafxsetup should report the JSONC failure with its cause, preserve the invalid file, and continue configuring other requested IDEs.'
    }
    $previousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $wrapperFailureOutput = @(& $setupCommand.Source $invalidProjectPath -IDE vscode 2>&1 |
            ForEach-Object { "$_" })
        $wrapperFailureExitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    if ($wrapperFailureExitCode -eq 0 -or
        ($wrapperFailureOutput -join "`n") -notmatch '\[FAIL\] VS Code: Could not read .* as JSONC' -or
        ($wrapperFailureOutput -join "`n") -notmatch 'Unterminated JSONC block comment') {
        throw 'javafxsetup.cmd should preserve the IDE-specific failure reason and return a non-zero exit code.'
    }

    $emptySettingsProject = Join-Path $tempRoot 'empty-vscode-settings-project'
    $emptySettingsDirectory = Join-Path $emptySettingsProject '.vscode'
    New-Item -ItemType Directory -Path $emptySettingsDirectory,(Join-Path $emptySettingsProject 'src\main\java') -Force | Out-Null
    $emptySettingsPath = Join-Path $emptySettingsDirectory 'settings.json'
    New-Item -ItemType File -Path $emptySettingsPath -Force | Out-Null
    & $setupScript $emptySettingsProject -IDE vscode
    if ($LASTEXITCODE -ne 0) {
        throw 'javafxsetup should treat an empty VS Code settings.json as an empty object.'
    }
    $emptySettingsResult = Get-Content -LiteralPath $emptySettingsPath -Raw | ConvertFrom-Json
    if ($emptySettingsResult.'java.project.sourcePaths' -notcontains 'src/main/java') {
        throw 'javafxsetup did not populate settings after accepting an empty VS Code settings.json.'
    }

    $incompleteSdkPath = Join-Path $tempRoot 'incomplete-sdk\lib'
    New-Item -ItemType Directory -Path $incompleteSdkPath -Force | Out-Null
    New-Item -ItemType File -Path (Join-Path $incompleteSdkPath 'javafx.controls.jar') | Out-Null
    $previousUserSdk = [Environment]::GetEnvironmentVariable('PATH_TO_FX', 'User')
    $env:PATH_TO_FX = $incompleteSdkPath
    [Environment]::SetEnvironmentVariable('PATH_TO_FX', $incompleteSdkPath, 'User')
    $incompleteSdkFailure = $null
    try {
        & $setupScript $projectPath -IDE intellij
    } catch {
        $incompleteSdkFailure = $_.Exception.Message
    } finally {
        $env:PATH_TO_FX = $sdkPath
        [Environment]::SetEnvironmentVariable('PATH_TO_FX', $previousUserSdk, 'User')
    }
    if ($incompleteSdkFailure -notmatch 'SDK folder .* is incomplete' -or
        $incompleteSdkFailure -notmatch 'javafx\.base\.jar' -or
        $incompleteSdkFailure -notmatch 'javafx\.graphics\.jar' -or
        $incompleteSdkFailure -notmatch 'javafx\.fxml\.jar') {
        throw "javafxsetup should report the exact missing required JARs when the SDK is incomplete. Actual: $incompleteSdkFailure"
    }

    $unicodeFolderName = 'fa' + [char] 0x00e7 + 'ade'
    $quotedSdkPath = Join-Path $tempRoot ("quote's #100% " + $unicodeFolderName + '-sdk\lib')
    New-Item -ItemType Directory -Path $quotedSdkPath -Force | Out-Null
    foreach ($jarName in @('javafx.base.jar', 'javafx.controls.jar', 'javafx.fxml.jar', 'javafx.graphics.jar')) {
        New-TestJavaFxJar -Path (Join-Path $quotedSdkPath $jarName)
    }
    $quotedSdkBin = Join-Path (Split-Path -Parent $quotedSdkPath) 'bin'
    New-Item -ItemType Directory -Path $quotedSdkBin -Force | Out-Null
    foreach ($dllName in @('glass.dll', 'javafx_font.dll', 'javafx_iio.dll', 'prism_d3d.dll', 'prism_sw.dll')) {
        Set-Content -LiteralPath (Join-Path $quotedSdkBin $dllName) -Value 'test'
    }
    $env:PATH_TO_FX = $quotedSdkPath
    $quotedPathProject = Join-Path $tempRoot 'quoted-sdk-path-project'
    New-Item -ItemType Directory -Path (Join-Path $quotedPathProject '.idea') -Force | Out-Null
    try {
        $quotedPathFailure = $null
        try {
            & $setupScript $quotedPathProject -IDE intellij
        } catch {
            $quotedPathFailure = $_.Exception.Message
        }
        $quotedPathModule = Join-Path $quotedPathProject 'quoted-sdk-path-project.iml'
        $quotedControlsJar = Join-Path $quotedSdkPath 'javafx.controls.jar'
        $expectedIntelliJUrl = 'jar://' +
            ([System.Uri]::new([System.IO.Path]::GetFullPath($quotedControlsJar))).AbsoluteUri.Substring(8) +
            '!/'
        $quotedLibraryPath = Join-Path $quotedPathProject '.idea\libraries\JavaFX_Hotspot.xml'
        if ($quotedPathFailure -or
            -not (Test-Path -LiteralPath $quotedPathModule -PathType Leaf) -or
            (Get-Content -LiteralPath $quotedPathModule -Raw) -notmatch [regex]::Escape(
                $expectedIntelliJUrl) -or
            -not (Test-Path -LiteralPath $quotedLibraryPath -PathType Leaf) -or
            (Get-Content -LiteralPath $quotedLibraryPath -Raw) -notmatch [regex]::Escape(
                $expectedIntelliJUrl)) {
            throw "IntelliJ setup did not encode and verify a path containing reserved and Unicode characters: $quotedPathFailure"
        }
    } finally {
        $env:PATH_TO_FX = $sdkPath
    }

    $invalidIntelliJPath = Join-Path $tempRoot 'invalid-intellij-project'
    $invalidIntelliJIdeaPath = Join-Path $invalidIntelliJPath '.idea'
    New-Item -ItemType Directory -Path $invalidIntelliJIdeaPath -Force | Out-Null
    '<not-a-project />' | Set-Content -LiteralPath (Join-Path $invalidIntelliJIdeaPath 'modules.xml')
    $invalidIntelliJFailure = $null
    try {
        & $setupScript $invalidIntelliJPath -IDE intellij
    } catch {
        $invalidIntelliJFailure = $_.Exception.Message
    }
    if ($invalidIntelliJFailure -notmatch 'IntelliJ IDEA: Unexpected XML root' -or
        $invalidIntelliJFailure -notmatch [regex]::Escape((Join-Path $invalidIntelliJIdeaPath 'modules.xml'))) {
        throw 'javafxsetup should identify the exact malformed IntelliJ metadata file and expected XML root.'
    }

    $staleIntelliJPath = Join-Path $tempRoot 'stale-intellij-project'
    $staleIdeaPath = Join-Path $staleIntelliJPath '.idea'
    New-Item -ItemType Directory -Path (Join-Path $staleIntelliJPath 'src\main\java'), $staleIdeaPath -Force | Out-Null
    @'
<?xml version="1.0" encoding="UTF-8"?>
<project version="4">
  <component name="ProjectModuleManager">
    <modules>
      <module fileurl="file://$PROJECT_DIR$/Downloads.iml" filepath="$PROJECT_DIR$/Downloads.iml" />
    </modules>
  </component>
</project>
'@ | Set-Content -LiteralPath (Join-Path $staleIdeaPath 'modules.xml')
    & $setupCommand.Source $staleIntelliJPath -IDE intellij
    if ($LASTEXITCODE -ne 0) {
        throw 'javafxsetup failed to recover IntelliJ configuration with a stale module reference.'
    }
    [xml] $repairedModules = Get-Content -LiteralPath (Join-Path $staleIdeaPath 'modules.xml') -Raw
    [xml] $repairedModule = Get-Content -LiteralPath (Join-Path $staleIntelliJPath 'stale-intellij-project.iml') -Raw
    if (@($repairedModules.project.component.modules.module | Where-Object {
        $_.filepath -eq '$PROJECT_DIR$/stale-intellij-project.iml'
    }).Count -ne 1 -or
        @($repairedModules.project.component.modules.module | Where-Object {
            $_.filepath -eq '$PROJECT_DIR$/Downloads.iml'
        }).Count -ne 0 -or
        @($repairedModule.module.component.orderEntry | Where-Object {
            $_.type -eq 'module-library' -and $_.library.name -eq 'JavaFX Hotspot'
        }).Count -ne 1 -or
        @($repairedModule.module.component.content.sourceFolder | Where-Object {
            $_.url -eq 'file://$MODULE_DIR$/src/main/java'
        }).Count -ne 1) {
        throw 'javafxsetup did not replace the stale IntelliJ module reference with a configured module.'
    }

    $explicitProjectPath = Join-Path $tempRoot 'explicit-project'
    New-Item -ItemType Directory -Path $explicitProjectPath -Force | Out-Null
    $explicitOutput = @(& $setupCommand.Source -ProjectDirectory $explicitProjectPath -IDE vscode 2>&1 |
        ForEach-Object { "$_" })
    if ($LASTEXITCODE -ne 0 -or
        ($explicitOutput -join "`n") -notmatch [regex]::Escape($explicitProjectPath) -or
        ($explicitOutput -join "`n") -notmatch 'No Java source folder or project file was found' -or
        -not (Test-Path -LiteralPath (Join-Path $explicitProjectPath '.vscode\settings.json') -PathType Leaf)) {
        throw 'javafxsetup did not clearly report and configure the explicitly supplied project directory.'
    }

    & $setupCommand.Source $projectPath -IDE auto
    if ($LASTEXITCODE -ne 0) {
        throw 'javafxsetup auto-detection failed.'
    }

    foreach ($ide in @('vscode', 'eclipse', 'intellij', 'netbeans', 'zed', 'antigravity')) {
        $ideProjectPath = Join-Path $tempRoot ('only-' + $ide)
        New-Item -ItemType Directory -Path (Join-Path $ideProjectPath 'src\main\java') -Force | Out-Null
        if ($ide -eq 'netbeans') {
            New-Item -ItemType Directory -Path (Join-Path $ideProjectPath 'nbproject') -Force | Out-Null
            'javac.classpath=' | Set-Content -LiteralPath (Join-Path $ideProjectPath 'nbproject\project.properties')
        }

        & $setupCommand.Source $ideProjectPath -IDE $ide
        if ($LASTEXITCODE -ne 0) {
            throw "javafxsetup failed for IDE '$ide'."
        }

        $expectedDirectory = switch ($ide) {
            'vscode' { '.vscode' }
            'eclipse' { $null }
            'intellij' { '.idea' }
            'netbeans' { 'nbproject' }
        }
        if ($expectedDirectory -and -not (Test-Path -LiteralPath (Join-Path $ideProjectPath $expectedDirectory) -PathType Container)) {
            throw "javafxsetup did not create the expected $ide configuration."
        }
        if ($ide -eq 'vscode') {
            $vscodeSettings = Get-Content -LiteralPath (Join-Path $ideProjectPath '.vscode\settings.json') -Raw | ConvertFrom-Json
            if (@($vscodeSettings.'java.project.sourcePaths') -notcontains 'src/main/java') {
                throw 'javafxsetup did not register src/main/java as a VS Code Java source path.'
            }
        }
        if ($ide -eq 'eclipse' -and
            (-not (Test-Path -LiteralPath (Join-Path $ideProjectPath '.project') -PathType Leaf) -or
                -not (Test-Path -LiteralPath (Join-Path $ideProjectPath '.classpath') -PathType Leaf))) {
            throw 'javafxsetup did not create Eclipse project metadata.'
        }
        if ($ide -eq 'zed' -and
            (-not (Test-Path -LiteralPath (Join-Path $ideProjectPath '.project') -PathType Leaf) -or
                -not (Test-Path -LiteralPath (Join-Path $ideProjectPath '.classpath') -PathType Leaf))) {
            throw 'javafxsetup did not create JDTLS project metadata for Zed.'
        }
        if ($ide -eq 'antigravity' -and
            -not (Test-Path -LiteralPath (Join-Path $ideProjectPath '.vscode\settings.json') -PathType Leaf)) {
            throw 'javafxsetup did not create VS Code-compatible settings for Antigravity.'
        }
        if ($ide -ne 'vscode' -and (Test-Path -LiteralPath (Join-Path $ideProjectPath '.vscode') -PathType Container)) {
            if ($ide -ne 'antigravity') {
                throw "javafxsetup configured VS Code when only '$ide' was selected."
            }
        }
    }

    $zedAutoProject = Join-Path $tempRoot 'zed-auto-project'
    New-Item -ItemType Directory -Path (Join-Path $zedAutoProject '.zed') -Force | Out-Null
    & $setupCommand.Source $zedAutoProject -IDE auto
    if ($LASTEXITCODE -ne 0 -or
        -not (Test-Path -LiteralPath (Join-Path $zedAutoProject '.project') -PathType Leaf) -or
        -not (Test-Path -LiteralPath (Join-Path $zedAutoProject '.classpath') -PathType Leaf)) {
        throw 'javafxsetup auto-detection did not configure a Zed project.'
    }

    $bracketedAutoProject = Join-Path $tempRoot 'idea[auto]-project'
    New-Item -ItemType Directory -Path (Join-Path $bracketedAutoProject '.idea') -Force | Out-Null
    & $setupCommand.Source $bracketedAutoProject -IDE auto
    if ($LASTEXITCODE -ne 0 -or
        -not (Test-Path -LiteralPath (Join-Path $bracketedAutoProject '.idea\modules.xml') -PathType Leaf) -or
        -not (Test-Path -LiteralPath (Join-Path $bracketedAutoProject 'idea[auto]-project.iml') -PathType Leaf)) {
        throw 'javafxsetup auto-detection did not handle a project path containing wildcard characters.'
    }
} finally {
    $env:PATH_TO_FX = $previousPathToFx
    $env:PATH = $previousPath
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force
    }
}

Write-Host 'Multi-IDE JavaFX setup test passed.'
