function New-TestJavaFxJar {
    param(
        [Parameter(Mandatory = $true)]
        [string] $Path,

        [string] $Version = '21.0.13.1',

        [switch] $WithoutVersion
    )

    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    if (Test-Path -LiteralPath $Path) {
        Remove-Item -LiteralPath $Path -Force
    }
    $archive = [System.IO.Compression.ZipFile]::Open(
        $Path,
        [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        $manifestEntry = $archive.CreateEntry('META-INF/MANIFEST.MF')
        $writer = New-Object System.IO.StreamWriter($manifestEntry.Open())
        try {
            if ($WithoutVersion) {
                $writer.Write("Manifest-Version: 1.0`r`n`r`n")
            } else {
                $writer.Write("Manifest-Version: 1.0`r`nImplementation-Version: $Version`r`n`r`n")
            }
        } finally {
            $writer.Dispose()
        }
        $archive.CreateEntry('test-entry.txt') | Out-Null
    } finally {
        $archive.Dispose()
    }
}
