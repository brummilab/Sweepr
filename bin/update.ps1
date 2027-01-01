# Sweepr - Update Command
# Brings an installed copy to the latest release: chooses it, downloads and checks it and lets the
# installer of the new version exchange the files. Everything is loaded before that installer starts,
# because the files below the program folder change while it runs.

#Requires -Version 5.1
[CmdletBinding(PositionalBinding = $false)]
param(
    [Alias('d')]
    [switch]$DebugMode,

    [Alias('h')]
    [switch]$ShowHelp
)

$swUpdateDotSourced = $MyInvocation.InvocationName -eq '.'
$swUpdateRoot = Split-Path -Parent $PSScriptRoot

# An update moves lib as a whole, so for a moment the folder of an installation has none.
if (-not [System.IO.File]::Exists([System.IO.Path]::Combine($swUpdateRoot, 'lib', 'setup', 'recovery.ps1'))) {
    $swUpdateMessage = "Cannot use ${swUpdateRoot}: the folder lib is missing. Nothing was changed."
    if ([System.IO.Directory]::Exists([System.IO.Path]::Combine($swUpdateRoot, '.sweepr-update'))) {
        $swUpdateMessage = 'An interrupted update must be finished first. Run sw once, then try again. Nothing was changed.'
    }
    Write-Host ($swUpdateMessage -replace '\p{Cc}', ' ')
    if ($swUpdateDotSourced) { return }
    exit 1
}

try {
    . ([System.IO.Path]::Combine($swUpdateRoot, 'lib', 'setup', 'folder.ps1'))
    . ([System.IO.Path]::Combine($swUpdateRoot, 'lib', 'setup', 'release.ps1'))
}
catch {
    Write-Host (("Cannot use ${swUpdateRoot}: " + $_.Exception.Message.TrimEnd('.') + '. Nothing was changed.') -replace '\p{Cc}', ' ')
    if ($swUpdateDotSourced) { return }
    exit 1
}

function Write-SwUpdateHelp {
    Write-Host 'Usage: sw update [OPTIONS]'
    Write-Host ''
    Write-Host 'Download the latest release from GitHub, check it and install it over this one.'
    Write-Host ''
    Write-Host 'Options:'
    Write-Host '  -d, --debug    Show addresses, sizes and checksums'
    Write-Host '  -h, --help     Show this help'
}

function Get-SwUpdateRefusal {
    # Why a folder of this kind is not updated from here, or $null for an installation.
    param([string]$Kind, [string]$Root)

    $shown = $Root -replace '\p{Cc}', ' '
    $managed = 'This copy of Sweepr is managed by a package manager. Run: '
    switch ($Kind) {
        'Installed' { return $null }
        'Portable' { return 'This is a portable copy of Sweepr. Download sweepr-<version>-x64-portable.zip from https://github.com/brummilab/sweepr/releases, replace the program files and keep the folder data.' }
        'winget' { return $managed + 'winget upgrade brummilab.Sweepr' }
        'Scoop' { return $managed + 'scoop update sweepr' }
        'Clone' { return "$shown is a Git clone. Update it with git pull, then run install.ps1 there. To use releases instead, rename the folder and install again. Nothing was changed." }
        'Damaged' { return "$shown contains Sweepr files without a valid file list (sweepr-files.txt). If you unpacked the ZIP there, run install.ps1 with another -InstallDir. Otherwise rename the folder, install again and copy your own files back. Nothing was changed." }
        default { return "$shown contains no Sweepr installation. Nothing was changed." }
    }
}

function Invoke-SwUpdateRecovery {
    # Ends an update that was interrupted and says what happened. True when no journal is left.
    param([string]$Root)

    if ((Read-SwSetupJournal -Root $Root).State -eq 'None') { return $true }
    # The update goes on also when the router was replaced.
    $repair = Repair-SwSetup -Root $Root -Continues
    if ($repair.Message) { Write-SwWarning ($repair.Message -replace '\p{Cc}', ' ') }
    foreach ($path in $repair.Kept) {
        # The kept folder is the first one below the program folder.
        $cut = $path.IndexOf([System.IO.Path]::DirectorySeparatorChar, $Root.TrimEnd([char[]]@('\', '/')).Length + 1)
        Write-SwInfo (('Kept in ' + $path.Substring(0, $cut) + ': ' + $path.Substring($cut + 1)) -replace '\p{Cc}', ' ')
    }
    if ((Read-SwSetupJournal -Root $Root).State -eq 'None') { return $true }
    if ($repair.State -eq 'Pending') {
        $rest = [string](Get-SwSetupRest -Root $Root) -replace '\p{Cc}', ' '
        Write-SwError "A previous update could not be finished: $rest cannot be moved or deleted. Close programs that use it, or move it elsewhere yourself, then try again. Nothing was changed."
    }
    return $false
}

function Invoke-SwUpdateMain {
    # Returns the exit code; everything that is said goes to the console.
    param([string]$Root, [switch]$DebugMode, [switch]$ShowHelp)

    $ErrorActionPreference = 'Stop'
    $created = New-Object System.Collections.Generic.List[string]
    try {
        if ($ShowHelp) {
            Write-SwUpdateHelp
            return 0
        }
        if ($DebugMode) { Enable-SwDebugMode }
        if (Test-SwSetupDryRunVariable) {
            Write-SwInfo 'SWEEPR_DRY_RUN is set: nothing was downloaded, installed or changed.'
            return 0
        }
        $problem = Get-SwSetupSessionProblem
        if ($problem) {
            Write-SwError $problem
            return 1
        }

        # Judged by the path as it is: Scoop reaches its folder through a link, which the check of the
        # folder would refuse with a message that does not help.
        $kind = Get-SwSetupFolderKind -Path $Root
        if (@('Portable', 'winget', 'Scoop', 'Clone') -contains $kind) {
            Write-SwWarning (Get-SwUpdateRefusal -Kind $kind -Root $Root)
            return 1
        }
        # The installer would refuse the same folder, but only after the download.
        $target = Resolve-SwSetupTarget -Path $Root
        if ($target.Problem) {
            Write-SwError $target.Problem
            return 1
        }
        $folder = $target.Path
        if (-not (Invoke-SwUpdateRecovery -Root $folder)) { return 1 }
        # Only after the repair: a half exchanged installation does not look like one.
        $refusal = Get-SwUpdateRefusal -Kind (Get-SwSetupFolderKind -Path $folder) -Root $folder
        if ($refusal) {
            Write-SwWarning $refusal
            return 1
        }

        $list = Get-SwReleaseContent -Address 'https://api.github.com/repos/brummilab/sweepr/releases?per_page=100' -MaximumBytes 5MB
        $release = Select-SwRelease -Json ([System.Text.Encoding]::UTF8.GetString($list))
        if ($null -eq $release) {
            Write-SwWarning 'There is no Sweepr release yet. Nothing was installed. See https://github.com/brummilab/sweepr/releases'
            return 1
        }
        $installed = Get-SwSetupVersion -Root $folder
        $order = Compare-SwSetupVersion -Left $installed -Right $release.Version
        if ($order -eq 0) {
            Write-SwSuccess "Sweepr $installed is up to date."
            return 0
        }
        if ($order -eq 1) {
            Write-SwInfo "Sweepr $installed is newer than the latest release ($($release.Version)). Nothing was changed."
            return 0
        }

        Write-SwInfo "Updating Sweepr from $installed to $($release.Version)..."
        $files = Get-SwReleasePackage -Release $release -Created $created
        $code = Start-SwReleaseInstaller -Folder $files -Arguments '-InstallDir', $folder, '-NoPrompt'
        # The installer has said what happened.
        if ($code -eq 0) { return 0 }
        return 1
    }
    catch {
        $reason = $_.Exception.GetBaseException().Message -replace '\p{Cc}', ' '
        # The messages of the release functions say themselves that nothing was changed.
        if ($reason.EndsWith('Nothing was changed.', [System.StringComparison]::Ordinal)) {
            Write-SwError $reason
            # Should GitHub move its downloads to another host, this version cannot follow.
            if ($reason.StartsWith('Download refused: ', [System.StringComparison]::Ordinal)) {
                Write-SwInfo 'If this happens again, install the new version with: irm https://raw.githubusercontent.com/brummilab/Sweepr/main/quick-install.ps1 | iex'
            }
        }
        else { Write-SwError "Sweepr was not updated: $reason" }
        return 1
    }
    finally { Remove-SwReleaseWork -Created $created }
}

if (-not $swUpdateDotSourced) {
    exit (Invoke-SwUpdateMain -Root $swUpdateRoot -DebugMode:$DebugMode -ShowHelp:$ShowHelp)
}
