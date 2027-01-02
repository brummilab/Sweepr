# Sweepr - builds bin\analyze.exe and bin\status.exe for development. Takes no parameters.

param()

$ErrorActionPreference = 'Stop'
if ($args.Count -gt 0) {
    Write-Host "build.ps1 takes no parameters: $($args[0])" -ForegroundColor Red
    exit 1
}

try {
    . ([System.IO.Path]::Combine($PSScriptRoot, 'release-functions.ps1'))
    $root = Split-Path -Parent $PSScriptRoot
    foreach ($name in 'analyze', 'status') {
        $target = [System.IO.Path]::Combine($root, 'bin', "$name.exe")
        # Built beside the old program, which stays until the build has succeeded.
        $temporary = [System.IO.Path]::Combine($root, 'bin', ".sweepr-$name-$([guid]::NewGuid().ToString('N')).exe")
        try {
            Write-Host "Building $name..."
            Invoke-SwBuildProgram -Root $root -Name $name -OutFile $temporary
            Install-SwTuiFile -SourcePath $temporary -DestinationPath $target
        }
        finally { Remove-SwTuiTemporary -Path $temporary }
    }
    exit 0
}
catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
