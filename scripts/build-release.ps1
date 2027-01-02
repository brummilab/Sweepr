# Sweepr - builds all files of a release: both ZIP files, both programs and SHA256SUMS.txt.
# OutputFolder (default: release in the repository) must be missing or empty. Runs no tests and asks nothing.

param([string]$OutputFolder)

$ErrorActionPreference = 'Stop'
if ($args.Count -gt 0) {
    Write-Host "Unknown parameter: $($args[0]). build-release.ps1 takes only -OutputFolder." -ForegroundColor Red
    exit 1
}

try {
    . ([System.IO.Path]::Combine($PSScriptRoot, 'release-functions.ps1'))
    $root = Split-Path -Parent $PSScriptRoot
    if (-not $OutputFolder) { $OutputFolder = [System.IO.Path]::Combine($root, 'release') }
    New-SwBuildPackage -Root $root -OutputFolder $OutputFolder
    Write-Host "The release files are in $(Get-SwBuildPath $OutputFolder)"
    exit 0
}
catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
