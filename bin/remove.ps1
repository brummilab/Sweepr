# Sweepr - Remove Command
# sw remove: removes the Sweepr that this script belongs to. The work is done by lib\setup\removal.ps1,
# which install.ps1 -Uninstall uses as well.

#Requires -Version 5.1
# PositionalBinding off: a stray word must never be taken for a folder or a switch.
[CmdletBinding(PositionalBinding = $false)]
param(
    [Alias('dry-run')]
    [switch]$DryRun,

    [Alias('h')]
    [switch]$ShowHelp
)

$ErrorActionPreference = 'Stop'

$swRemoveDotSourced = [string]::Equals($MyInvocation.InvocationName, '.', [System.StringComparison]::Ordinal)
$swRemoveRoot = Split-Path -Parent $PSScriptRoot

# An update moves lib as a whole, so for a moment the folder of an installation has none.
if (-not [System.IO.File]::Exists([System.IO.Path]::Combine($swRemoveRoot, 'lib', 'setup', 'recovery.ps1'))) {
    $swRemoveMessage = "Cannot use ${swRemoveRoot}: the folder lib is missing. Nothing was changed."
    if ([System.IO.Directory]::Exists([System.IO.Path]::Combine($swRemoveRoot, '.sweepr-update'))) {
        $swRemoveMessage = 'An interrupted update must be finished first. Run sw once, then try again. Nothing was changed.'
    }
    Write-Host ($swRemoveMessage -replace '\p{Cc}', ' ')
    if ($swRemoveDotSourced) { return }
    exit 1
}

# At script scope and before anything is deleted: the removal takes away the folder the modules come from.
try { . ([System.IO.Path]::Combine($swRemoveRoot, 'lib', 'setup', 'removal.ps1')) }
catch {
    Write-Host (("Cannot use ${swRemoveRoot}: " + $_.Exception.Message.TrimEnd('.') + '. Nothing was changed.') -replace '\p{Cc}', ' ')
    if ($swRemoveDotSourced) { return }
    exit 1
}

function Write-SwRemoveHelp {
    Write-Host 'Usage: sw remove [OPTIONS]'
    Write-Host ''
    Write-Host 'Remove Sweepr: its program files, PATH entry, start menu shortcut and cache. It asks'
    Write-Host 'first, and again before it removes your settings. Files that are not from Sweepr stay.'
    Write-Host 'In a Git clone the clone itself is not touched.'
    Write-Host ''
    Write-Host 'Options:'
    Write-Host '  --dry-run      Preview what would be removed, change nothing'
    Write-Host '  -h, --help     Show this help'
}

if ($swRemoveDotSourced) { return }

if ($ShowHelp) {
    Write-SwRemoveHelp
    exit 0
}

# The program folder is the one above bin, never a folder named by the caller.
exit (Invoke-SwSetupRemoveMain -Root $swRemoveRoot -DryRun ([bool]$DryRun))
