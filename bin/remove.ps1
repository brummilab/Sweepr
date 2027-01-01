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

# At script scope and before anything is deleted: the removal takes away the folder the modules come from.
. ([System.IO.Path]::Combine($PSScriptRoot, '..', 'lib', 'setup', 'removal.ps1'))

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

if ([string]::Equals($MyInvocation.InvocationName, '.', [System.StringComparison]::Ordinal)) { return }

if ($ShowHelp) {
    Write-SwRemoveHelp
    exit 0
}

# The program folder is the one above bin, never a folder named by the caller.
exit (Invoke-SwSetupRemoveMain -Root (Split-Path -Parent $PSScriptRoot) -DryRun ([bool]$DryRun))
