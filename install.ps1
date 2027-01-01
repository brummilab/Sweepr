# Sweepr - installer: installs Sweepr for the current user from the folder of this script, updates or repairs
# an installation, sets up a Git clone or an installation in place, and removes Sweepr with -Uninstall
#
# The release ZIP, quick-install.ps1 and sw update all run this file. sw update passes exactly
# -InstallDir <folder> -NoPrompt to the copy of the next version, so both parameters must keep their names.
#
# Dot-sourcing defines the functions, loads the modules and returns. Otherwise the file ends with the code
# of Invoke-SwSetupMain: 0 done, help, dry run or a question answered with no; 1 refused or failed;
# 2 unknown component; 3 menu cancelled.

#Requires -Version 5.1
# PositionalBinding off: a stray word must never become the folder to install into.
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$InstallDir,
    [string[]]$Components,
    [switch]$NoPrompt,
    [switch]$Uninstall,
    [switch]$ShowHelp
)

$ErrorActionPreference = 'Stop'
$swSetupDotSourced = [string]::Equals($MyInvocation.InvocationName, '.', [System.StringComparison]::Ordinal)

# An update moves lib as a whole, so for a moment the folder of an installation has none.
if (-not [System.IO.File]::Exists([System.IO.Path]::Combine($PSScriptRoot, 'lib', 'setup', 'recovery.ps1'))) {
    $swSetupMessage = "Cannot use ${PSScriptRoot}: the folder lib is missing. Nothing was changed."
    if ([System.IO.Directory]::Exists([System.IO.Path]::Combine($PSScriptRoot, '.sweepr-update'))) {
        $swSetupMessage = 'An interrupted update must be finished first. Run sw once, then try again. Nothing was changed.'
    }
    Write-Host ($swSetupMessage -replace '\p{Cc}', ' ')
    if ($swSetupDotSourced) { return }
    exit 1
}

# Everything is loaded here, because -Uninstall may delete the folder that the modules come from.
try {
    . ([System.IO.Path]::Combine($PSScriptRoot, 'lib', 'setup', 'removal.ps1'))
    . ([System.IO.Path]::Combine($PSScriptRoot, 'lib', 'core', 'tui_binaries.ps1'))
}
catch {
    Write-Host (("Cannot use ${PSScriptRoot}: " + $_.Exception.Message.TrimEnd('.') + '. Nothing was changed.') -replace '\p{Cc}', ' ')
    if ($swSetupDotSourced) { return }
    exit 1
}

$script:SwSetupComponents = [string[]]@('path', 'shortcut', 'analyze', 'status')
$script:SwSetupTools = [string[]]@('analyze', 'status')

function Write-SwSetupLine {
    # One message. Folder names may hold control characters, which must not reach the terminal.
    param([string]$Text)

    Write-Host ($Text -replace '\p{Cc}', ' ')
}

function Write-SwSetupHelp {
    foreach ($line in @(
            'Usage: install.ps1 [-InstallDir <folder>] [-Components <list>] [-NoPrompt] [-Uninstall] [-ShowHelp]'
            ''
            'Installs Sweepr for the current user, updates or repairs an installation, or removes it.'
            'Run in a Git clone, it sets up that clone where it is.'
            ''
            'Options:'
            '  -InstallDir <folder>  Program folder. Without it: the folder of install.ps1 when that is a'
            '                        Git clone or an installation, otherwise LocalAppData\Programs\sweepr-cli'
            '  -Components <list>    Any of path, shortcut, analyze, status, separated by commas'
            '  -NoPrompt             Do not show the menu'
            '  -Uninstall            Remove Sweepr, the same as sw remove. Without -InstallDir it only'
            '                        removes the folder of install.ps1'
            '  -ShowHelp             Show this help')) {
        Write-Host $line
    }
}

function Split-SwSetupComponentList {
    # The names in the values: -File passes 'path,status' as one text, PowerShell passes an array.
    param([string[]]$Value)

    return , [string[]]@(foreach ($item in $Value) { [regex]::Split([string]$item, '[,\s]+') | Where-Object { $_ } })
}

function Get-SwSetupUnknownComponent {
    # The first name that is no component, or $null.
    param([string[]]$Name)

    foreach ($item in $Name) {
        if ([System.Array]::IndexOf($script:SwSetupComponents, $item.ToLowerInvariant()) -lt 0) { return $item }
    }
    return $null
}

function Read-SwSetupKey {
    return [System.Console]::ReadKey($true)
}

function Select-SwSetupComponents {
    # The menu of a new installation: the chosen components (maybe none), or $null when it is cancelled.
    param([string[]]$Default)

    $about = @{
        path     = 'Add Sweepr to your PATH, so that sw works in every terminal'
        shortcut = 'Start menu shortcut'
        analyze  = 'Program of sw analyze'
        status   = 'Program of sw status'
    }
    $names = $script:SwSetupComponents
    $chosen = @{}
    foreach ($name in $names) { $chosen[$name] = [System.Array]::IndexOf([string[]]@($Default), $name) -ge 0 }
    $at = 0
    $drawn = 0
    Write-Host 'Choose what to set up. Up/Down: move, Space: switch, Enter: confirm, Esc or Q: cancel'
    while ($true) {
        if ($drawn -gt 0) {
            # Draw over the previous list; a host that cannot move the cursor just gets it again below.
            try { [System.Console]::SetCursorPosition(0, [System.Console]::CursorTop - $drawn) }
            catch { $null = $_ }
        }
        for ($index = 0; $index -lt $names.Count; $index++) {
            $name = $names[$index]
            $cursor = ' '
            if ($index -eq $at) { $cursor = '>' }
            $box = ' '
            if ($chosen[$name]) { $box = 'x' }
            Write-Host ('{0} [{1}] {2} {3}' -f $cursor, $box, $name.PadRight(9), $about[$name])
        }
        $drawn = $names.Count

        $key = (Read-SwSetupKey).Key
        if ($key -eq [System.ConsoleKey]::Escape -or $key -eq [System.ConsoleKey]::Q) { return $null }
        if ($key -eq [System.ConsoleKey]::Enter) { return , [string[]]@($names | Where-Object { $chosen[$_] }) }
        if ($key -eq [System.ConsoleKey]::UpArrow -and $at -gt 0) { $at-- }
        elseif ($key -eq [System.ConsoleKey]::DownArrow -and $at -lt $names.Count - 1) { $at++ }
        elseif ($key -eq [System.ConsoleKey]::Spacebar) { $chosen[$names[$at]] = -not $chosen[$names[$at]] }
    }
}

function Get-SwSetupTypedPath {
    # The typed folder as a full path, relative to where the user is, before links are looked at; $null when
    # it does not name one folder without guessing.
    param([string]$Path)

    # Windows drops closing blanks, so a blank name would stand for the current folder.
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    $rooted = '\A/'
    if ([System.IO.Path]::DirectorySeparatorChar -eq '\') { $rooted = '\A([A-Za-z]:[\\/]|[\\/]{2})' }
    try {
        $text = $Path
        if ($text -cnotmatch $rooted) {
            # C:name depends on a hidden folder per drive.
            if ($text -cmatch '\A[A-Za-z]:') { return $null }
            $location = Get-Location
            if ($location.Provider.Name -cne 'FileSystem') { return $null }
            $base = $location.ProviderPath
            if ($text -cmatch '\A[\\/]') { $base = [System.IO.Path]::GetPathRoot($base) }
            $text = [System.IO.Path]::Combine($base, $text.TrimStart([char[]]@('\', '/')))
        }
        $text = [System.IO.Path]::GetFullPath($text)
        if ($text.Length -gt [System.IO.Path]::GetPathRoot($text).Length) { $text = $text.TrimEnd([char[]]@('\', '/')) }
        return $text
    }
    catch { return $null }
}

function Test-SwSetupSameFolder {
    # True when the folder of this script is the target. The target has its final spelling, the script folder
    # may be written with short names or reached over a link.
    param([string]$Target, [string]$Source)

    $separators = [char[]]@('\', '/')
    $wanted = $Target.TrimEnd($separators)
    if ([string]::Equals($wanted, $Source.TrimEnd($separators), [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    $final = Resolve-SwSafePath -Path $Source
    return [bool]($final -and [string]::Equals($wanted, $final.TrimEnd($separators), [System.StringComparison]::OrdinalIgnoreCase))
}

function Get-SwSetupKindRefusal {
    # Why install.ps1 does not write into a copy of this kind, or $null.
    param([string]$Kind)

    if ($Kind -eq 'Portable') {
        return 'This is a portable copy of Sweepr. Download sweepr-<version>-x64-portable.zip from https://github.com/brummilab/sweepr/releases, replace the program files and keep the folder data.'
    }
    if ($Kind -eq 'winget') { return 'This copy of Sweepr is managed by a package manager. Run: winget upgrade brummilab.Sweepr' }
    if ($Kind -eq 'Scoop') { return 'This copy of Sweepr is managed by a package manager. Run: scoop update sweepr' }
    return $null
}

function Set-SwSetupStarters {
    # Writes sw.cmd and sweepr.cmd into a Git clone, with the content an installation has. A starter that
    # has it is not touched.
    param([string]$Root)

    $bytes = Get-SwSetupStarterBytes
    $wanted = [System.Convert]::ToBase64String($bytes)

    foreach ($name in 'sw.cmd', 'sweepr.cmd') {
        $file = [System.IO.Path]::Combine($Root, $name)
        if ([System.IO.File]::Exists($file) -and
            [string]::Equals([System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($file)), $wanted, [System.StringComparison]::Ordinal)) { continue }
        # Written beside it and renamed over it, so that cmd never reads half a starter. The random name
        # cannot meet a file of the user.
        $draft = $file + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
        try {
            Write-SwSetupNewFile -Path $draft -Bytes $bytes
            Move-SwSetupFileOver -Source $draft -Destination $file -Seconds $script:SwSetupRetrySeconds
        }
        finally { Remove-SwSetupEntry -Path $draft }
    }
}

function Test-SwSetupOnPath {
    # True when the user PATH names the folder. An unreadable PATH counts as naming it: nothing is known then.
    param([string]$Folder)

    try { $value = [string](Get-SwSetupUserPath).Value }
    catch { return $true }
    foreach ($entry in (Split-SwSetupPath -Value $value)) {
        # The comparison drops a closing backslash; the second spelling covers the separator of other systems.
        foreach ($name in $Folder, ($Folder + [System.IO.Path]::DirectorySeparatorChar)) {
            if (Test-SwSetupPathEntry -Entry $entry -Folder $name) { return $true }
        }
    }
    return $false
}

function Write-SwSetupKeptLines {
    # One line for each file that the swap put aside in a kept folder.
    param([string]$Root, [string[]]$Kept)

    $start = $Root.TrimEnd([char[]]@('\', '/')).Length + 1
    foreach ($path in $Kept) {
        # The kept folder is the first one below the program folder.
        $cut = $path.IndexOf([System.IO.Path]::DirectorySeparatorChar, $start)
        Write-SwSetupLine ('Kept in ' + $path.Substring(0, $cut) + ': ' + $path.Substring($cut + 1))
    }
}

function Invoke-SwSetupInstallRecovery {
    # Ends an interrupted update before an installation, says what happened and returns the state. The
    # installer goes on also when the router was replaced, because this script is not that router.
    param([string]$Root)

    $repair = Repair-SwSetup -Root $Root -Continues
    if ($repair.Message) { Write-SwSetupLine $repair.Message }
    Write-SwSetupKeptLines -Root $Root -Kept $repair.Kept
    return $repair.State
}

function Invoke-SwSetupUninstall {
    # install.ps1 -Uninstall: the way out when sw no longer starts. It removes the folder of -InstallDir,
    # otherwise the folder of this script, and never any other one.
    param([string]$InstallDir)

    $problem = Get-SwSetupSessionProblem
    if ($problem) {
        Write-SwSetupLine $problem
        return 1
    }
    $dry = Test-SwSetupDryRunVariable

    if ($InstallDir) {
        $folder = Get-SwSetupTypedPath -Path $InstallDir
        if (-not $folder) {
            $target = Resolve-SwSetupTarget -Path $InstallDir -ForRemoval
            if ($target.Problem) {
                Write-SwSetupLine $target.Problem
                return 1
            }
            $folder = $target.Path
        }
        return Invoke-SwSetupRemoveMain -Root $folder -DryRun $dry
    }

    # The folder of this script has to be an installation or a copy that the removal knows how to name. An
    # unpacked ZIP must not lead to the installation in the default folder.
    $folder = $PSScriptRoot
    $kind = Get-SwSetupFolderKind -Path $folder
    if ($kind -ne 'Portable' -and $kind -ne 'winget' -and $kind -ne 'Scoop' -and $kind -ne 'Clone') {
        $target = Resolve-SwSetupTarget -Path $folder -ForRemoval
        if ($target.Problem) {
            Write-SwSetupLine $target.Problem
            return 1
        }
        $folder = $target.Path
        # Half an update can look like no installation, so it is brought to an end before the folder is judged.
        if ((Read-SwSetupJournal -Root $folder).State -ne 'None') {
            if ($dry) {
                Write-SwSetupLine 'An interrupted update must be finished first. Run sw once, then try again. Nothing was changed.'
                return 1
            }
            $code = Invoke-SwSetupRecovery -Root $folder
            if ((Read-SwSetupJournal -Root $folder).State -ne 'None') {
                if ($code -eq 0) {
                    Write-SwSetupLine ('A previous update could not be finished: ' + (Get-SwSetupRest -Root $folder) +
                        ' cannot be moved or deleted. Close programs that use it, or move it elsewhere yourself, then try again. Nothing was changed.')
                }
                return 1
            }
            if ($code -ne 0) { return 1 }
        }
        $kind = Get-SwSetupFolderKind -Path $folder
        if ($kind -eq 'Damaged' -or $kind -eq 'Empty' -or $kind -eq 'Foreign') {
            $default = '<LocalAppData>\Programs\sweepr-cli'
            $local = Get-SwSetupKnownFolder -Name LocalAppData
            if ($local) { $default = [System.IO.Path]::Combine($local, 'Programs', 'sweepr-cli') }
            Write-SwSetupLine "There is no installation in $folder. Name the folder: install.ps1 -Uninstall -InstallDir $default"
            return 1
        }
    }
    return Invoke-SwSetupRemoveMain -Root $folder -DryRun $dry
}

function Invoke-SwSetupInstall {
    # Everything but help and -Uninstall. The order of the checks is the order of what may be said: nothing
    # is decided for an elevated session, and nothing changes before the folder is known.
    param([string]$InstallDir, [string[]]$Components, [bool]$NoPrompt)

    if (Test-SwSetupDryRunVariable) {
        Write-SwSetupLine 'SWEEPR_DRY_RUN is set: nothing was downloaded, installed or changed.'
        return 0
    }
    $named = Split-SwSetupComponentList -Value $Components
    $unknown = Get-SwSetupUnknownComponent -Name $named
    if ($unknown) {
        Write-SwSetupLine "Unknown component '$unknown'. Allowed components: analyze, path, shortcut, status"
        return 2
    }
    $problem = Get-SwSetupSessionProblem
    if ($problem) {
        Write-SwSetupLine $problem
        return 1
    }

    # Without -InstallDir the folder of this script is meant when it is a clone or an installation, also
    # one that an interrupted update has left looking like neither: the command that a user was told to run
    # there must not make a second installation. For the same reason the folder of a package manager counts,
    # which is then refused below. An unpacked ZIP goes to the default folder.
    if (-not $InstallDir) {
        $own = Get-SwSetupFolderKind -Path $PSScriptRoot
        if (@('Clone', 'Installed', 'winget', 'Scoop') -contains $own -or (Read-SwSetupJournal -Root $PSScriptRoot).State -ne 'None') {
            $InstallDir = $PSScriptRoot
        }
    }

    # As typed first: Scoop reaches its copy through a link, which the folder rules would refuse.
    $typed = $InstallDir
    if (-not $typed) {
        $local = Get-SwSetupKnownFolder -Name LocalAppData
        if ($local) { $typed = [System.IO.Path]::Combine($local, 'Programs', 'sweepr-cli') }
    }
    $typed = Get-SwSetupTypedPath -Path $typed
    if ($typed) {
        $problem = Get-SwSetupKindRefusal -Kind (Get-SwSetupFolderKind -Path $typed)
        if ($problem) {
            Write-SwSetupLine $problem
            return 1
        }
    }

    $target = Resolve-SwSetupTarget -Path $InstallDir
    if ($target.Problem) {
        Write-SwSetupLine $target.Problem
        return 1
    }
    $root = $target.Path

    if ((Read-SwSetupJournal -Root $root).State -ne 'None') {
        $state = Invoke-SwSetupInstallRecovery -Root $root
        if ((Read-SwSetupJournal -Root $root).State -ne 'None') {
            # Only an unfinished cleanup is left without a message of the recovery.
            if ($state -eq 'Pending') {
                Write-SwSetupLine ('A previous update could not be finished: ' + (Get-SwSetupRest -Root $root) +
                    ' cannot be moved or deleted. Close programs that use it, or move it elsewhere yourself, then try again. Nothing was changed.')
            }
            return 1
        }
    }

    $source = $PSScriptRoot
    $same = Test-SwSetupSameFolder -Target $root -Source $source
    $kind = Get-SwSetupFolderKind -Path $root
    $version = Get-SwSetupVersion -Root $source
    $installed = Get-SwSetupVersion -Root $root
    $problem = Get-SwSetupKindRefusal -Kind $kind
    if (-not $problem) {
        if ($same -and ($kind -eq 'Missing' -or $kind -eq 'Empty')) {
            # The script runs from the folder it is to set up, so only a recovery that has just taken back a
            # first installation leaves nothing there. No program is left to install from.
            $problem = "An interrupted installation in $root was undone. Install Sweepr again with the one-line installer."
        }
        elseif ($kind -eq 'Damaged') {
            $problem = "$root contains Sweepr files without a valid file list (sweepr-files.txt). If you unpacked the ZIP there, run install.ps1 with another -InstallDir. Otherwise rename the folder, install again and copy your own files back. Nothing was changed."
        }
        elseif ($kind -eq 'Foreign' -or $kind -eq 'Unknown') {
            $problem = "$root is not empty and is not a Sweepr installation. Rename this folder or choose another one. Nothing was changed."
        }
        elseif ($kind -eq 'Clone' -and -not $same) {
            $problem = "$root is a Git clone. Update it with git pull, then run install.ps1 there. To use releases instead, rename the folder and install again. Nothing was changed."
        }
        elseif ($kind -eq 'Installed' -and -not $same -and (Compare-SwSetupVersion -Left $installed -Right $version) -eq 1) {
            $problem = "Sweepr $installed is newer than $version. To go back, run sw remove first. Nothing was changed."
        }
    }
    if ($problem) {
        Write-SwSetupLine $problem
        return 1
    }

    $new = $kind -eq 'Missing' -or $kind -eq 'Empty'
    $present = @($script:SwSetupTools | Where-Object { [System.IO.File]::Exists([System.IO.Path]::Combine($root, 'bin', "$_.exe")) })
    # Only a first setup asks. A later run keeps what is there and adds only what -Components names, so that
    # a component that was left out does not come back by itself.
    $first = $new -or ($kind -eq 'Clone' -and $present.Count -eq 0)
    if ($first -and $named.Count -eq 0) {
        $named = Split-SwSetupComponentList -Value $env:SWEEPR_COMPONENTS
        $unknown = Get-SwSetupUnknownComponent -Name $named
        if ($unknown) {
            Write-SwSetupLine "Unknown component '$unknown'. Allowed components: analyze, path, shortcut, status"
            return 2
        }
        if ($named.Count -eq 0) {
            $default = [string[]]@('path', 'analyze', 'status')
            if (-not $NoPrompt -and (Test-SwInteractiveOutput)) {
                $named = Select-SwSetupComponents -Default $default
                if ($null -eq $named) {
                    Write-SwSetupLine 'Installation cancelled. Nothing was installed.'
                    return 3
                }
            }
            else { $named = $default }
        }
    }
    $named = [string[]]@(foreach ($name in $named) { $name.ToLowerInvariant() })
    $tools = @($script:SwSetupTools | Where-Object { [System.Array]::IndexOf($named, $_) -ge 0 })
    if (-not $first -and ($same -or $named.Count -eq 0)) {
        $tools = @($script:SwSetupTools | Where-Object { [System.Array]::IndexOf($present, $_) -ge 0 -or [System.Array]::IndexOf($named, $_) -ge 0 })
    }

    $done = "Sweepr $version is installed in $root."
    $kept = [string[]]@()
    $pending = $false
    $later = @()
    if ($same) {
        if ($kind -eq 'Clone') {
            Set-SwSetupStarters -Root $root
            foreach ($name in $tools) {
                $program = Resolve-SwTuiBinary -Name $name -WindowsDir $root -DestinationPath ([System.IO.Path]::Combine($root, 'bin', "$name.exe")) -SourcePath "./cmd/$name/" -Refresh
                if (-not $program) { Write-SwSetupLine "Warning: the $name program could not be provided. sw $name tries again when it starts." }
            }
        }
        else { $later = @($tools | Where-Object { [System.Array]::IndexOf($present, $_) -lt 0 }) }
    }
    else {
        $shipped = @($tools | Where-Object { [System.IO.File]::Exists([System.IO.Path]::Combine($source, 'bin', "$_.exe")) })
        $later = @($tools | Where-Object { [System.Array]::IndexOf($shipped, $_) -lt 0 })
        $swap = Invoke-SwSetupSwap -Source $source -Root $root -Tools $shipped -Kind $kind -Version $installed
        if (-not $swap.Success) {
            Write-SwSetupLine $swap.Message
            Write-SwSetupKeptLines -Root $root -Kept $swap.Kept
            return 1
        }
        $kept = $swap.Kept
        $pending = $swap.Pending
        if (-not $new) {
            $done = "Updated Sweepr from $installed to $version."
            if ([string]::Equals($installed, $version, [System.StringComparison]::Ordinal)) { $done = "Repaired Sweepr $version." }
        }
    }

    Write-SwSetupLine $done
    Write-SwSetupKeptLines -Root $root -Kept $kept
    if ($pending) { Write-SwSetupLine 'Some files of the previous version are still in use. Sweepr removes them at the next start.' }

    # The program is installed at this point: a PATH entry or shortcut that fails does not take it back.
    $code = 0
    $added = $false
    if ([System.Array]::IndexOf($named, 'path') -ge 0) {
        $result = Add-SwSetupPathEntry -Folder $root
        $added = $result -eq 'Added'
        if ($result -eq 'Failed') {
            Write-SwSetupLine 'Warning: the PATH entry could not be added: the user PATH cannot be read or written.'
            $code = 1
        }
    }
    if ([System.Array]::IndexOf($named, 'shortcut') -ge 0) {
        if ((New-SwSetupShortcut -Folder $root) -eq 'Failed') {
            Write-SwSetupLine 'Warning: the start menu shortcut could not be created. The start menu cannot be written, or the shortcut there belongs to another folder.'
            $code = 1
        }
    }
    foreach ($name in $later) { Write-SwSetupLine "sw $name fetches its program at the first start." }

    if ($added) { Write-SwSetupLine 'Open a new terminal window, then run: sw' }
    elseif (-not (Test-SwSetupOnPath -Folder $root)) {
        $start = "& '" + [System.IO.Path]::Combine($root, 'sw.cmd').Replace("'", "''") + "'"
        $setup = [System.IO.Path]::Combine($root, 'install.ps1')
        Write-SwSetupLine "The command sw is not on your PATH. Start Sweepr with: $start. To add it: powershell -ExecutionPolicy Bypass -File `"$setup`" -Components path"
    }
    return $code
}

function Invoke-SwSetupMain {
    # The installer with the parameters of the script. Returns the exit code.
    param(
        [string]$InstallDir,
        [string[]]$Components,
        [bool]$NoPrompt,
        [bool]$Uninstall,
        [bool]$ShowHelp
    )

    try {
        # Started from a PowerShell 7 terminal, Windows PowerShell would load modules of the other edition.
        Repair-SwModuleSearchPath
        if ($ShowHelp) {
            Write-SwSetupHelp
            return 0
        }
        if ($Uninstall) { return Invoke-SwSetupUninstall -InstallDir $InstallDir }
        return Invoke-SwSetupInstall -InstallDir $InstallDir -Components $Components -NoPrompt $NoPrompt
    }
    catch {
        $what = 'installed'
        if ($Uninstall) { $what = 'removed' }
        Write-SwSetupLine ("Sweepr was not ${what}: " + (Get-SwSetupReason -Problem $_) + '.')
        return 1
    }
}

if ($swSetupDotSourced) { return }
exit (Invoke-SwSetupMain -InstallDir $InstallDir -Components $Components -NoPrompt ([bool]$NoPrompt) -Uninstall ([bool]$Uninstall) -ShowHelp ([bool]$ShowHelp))
