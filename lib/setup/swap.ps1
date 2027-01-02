# Sweepr - setup: writes a new version beside an installation and exchanges the two
#
# The program folder stays where it is: Windows does not rename a folder that a terminal works in. lib, bin
# and the files of the root are renamed one by one, and sweepr.ps1 changes last and in one step, so that the
# command always starts. Loading defines functions and loads folder.ps1, nothing else.

. ([System.IO.Path]::Combine($PSScriptRoot, 'folder.ps1'))

function Write-SwSetupNewFile {
    # Writes a file that does not exist yet and has it on the disk when it returns.
    param([string]$Path, [byte[]]$Bytes)

    $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
    $stream = [System.IO.FileStream]::new($Path, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    try {
        $stream.Write($Bytes, 0, $Bytes.Length)
        $stream.Flush($true)
    }
    finally { $stream.Dispose() }
}

function Copy-SwSetupFile {
    # A checked copy. Returns the hash of the content.
    param([string]$Source, [string]$Destination)

    Write-SwSetupNewFile -Path $Destination -Bytes ([System.IO.File]::ReadAllBytes($Source))
    $hash = Get-SwSetupHash -Path $Source
    if ((Get-SwSetupHash -Path $Destination) -cne $hash) { throw "$Destination differs from $Source after copying" }
    return $hash
}

function Get-SwSetupScript {
    # The scripts in a folder of the source, as paths below it. A link ends the update: nothing is read
    # through it.
    param([string]$Folder, [string]$Name, [bool]$Deep)

    if (([System.IO.File]::GetAttributes($Folder) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { throw "$Name in the new copy is a link" }
    foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($Folder)) {
        $below = $Name + '/' + [System.IO.Path]::GetFileName($entry)
        $attributes = [System.IO.File]::GetAttributes($entry)
        if (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { throw "$below in the new copy is a link" }
        if (($attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
            if ($Deep) { Get-SwSetupScript -Folder $entry -Name $below -Deep $true }
        }
        # Compared here, because a search for *.ps1 also finds .ps1xml under .NET Framework.
        elseif ([string]::Equals([System.IO.Path]::GetExtension($entry), '.ps1', [System.StringComparison]::OrdinalIgnoreCase)) { $below }
    }
}

function Get-SwSetupStarterBytes {
    # What sw.cmd and sweepr.cmd hold. The launchers name PowerShell by its full path, so that no search path
    # decides what runs. cmd reads a batch file line by line: (goto) leaves it before PowerShell starts,
    # because an update or a removal replaces the file while the command runs.
    $system = Get-SwSetupKnownFolder -Name System
    if (-not $system) { throw 'Windows does not name its system folder' }
    $shell = [System.IO.Path]::Combine($system, 'WindowsPowerShell', 'v1.0', 'powershell.exe')
    $launcher = '@echo off', 'setlocal DisableDelayedExpansion',
    ('(goto) 2>nul & "' + $shell + '" -ExecutionPolicy Bypass -NoLogo -NoProfile -File "%~dp0sweepr.ps1" %*')
    # The comma keeps the byte array in one piece.
    return , [System.Text.Encoding]::ASCII.GetBytes(($launcher -join "`r`n") + "`r`n")
}

function New-SwSetupStage {
    # Fills new\ with the program of the folder Source, the chosen tools, the launchers and the file list.
    param([string]$Source, [string]$Root, [string[]]$Tools)

    $ErrorActionPreference = 'Stop'
    $new = [System.IO.Path]::Combine($Root, '.sweepr-update', 'new')
    $names = @('sweepr.ps1', 'install.ps1', 'VERSION')
    foreach ($name in 'LICENSE', 'NOTICE.md', 'README.md', 'README.de.md') {
        if (Test-SwSetupEntry -Path ([System.IO.Path]::Combine($Source, $name))) { $names += $name }
    }
    foreach ($tool in $Tools) { $names += "bin/$tool.exe" }
    $names += Get-SwSetupScript -Folder ([System.IO.Path]::Combine($Source, 'bin')) -Name 'bin' -Deep $false
    $names += Get-SwSetupScript -Folder ([System.IO.Path]::Combine($Source, 'lib')) -Name 'lib' -Deep $true

    $list = @{}
    foreach ($name in $names) {
        $file = [System.IO.Path]::Combine($Source, $name)
        if (-not (Test-SwSetupEntry -Path $file)) { throw "$name is missing in the new copy" }
        $other = [System.IO.FileAttributes]::Directory -bor [System.IO.FileAttributes]::ReparsePoint
        if (([System.IO.File]::GetAttributes($file) -band $other) -ne 0) { throw "$name in the new copy is not a regular file" }
        if (-not (Test-SwSetupListPath -Path $name)) { throw "$name is not a file name that Sweepr accepts" }
        $list[$name] = Copy-SwSetupFile -Source $file -Destination ([System.IO.Path]::Combine($new, $name))
    }

    $bytes = Get-SwSetupStarterBytes
    foreach ($name in 'sw.cmd', 'sweepr.cmd') {
        $file = [System.IO.Path]::Combine($new, $name)
        Write-SwSetupNewFile -Path $file -Bytes $bytes
        $list[$name] = Get-SwSetupHash -Path $file
    }

    $sorted = [string[]]@($list.Keys)
    [System.Array]::Sort($sorted, [System.StringComparer]::Ordinal)
    $text = (@(foreach ($name in $sorted) { $list[$name] + '  ' + $name }) -join "`n") + "`n"
    Write-SwSetupNewFile -Path ([System.IO.Path]::Combine($new, 'sweepr-files.txt')) -Bytes ([System.Text.Encoding]::ASCII.GetBytes($text))
}

function Test-SwSetupFileFree {
    # True when no other program has the file open or runs it. A scanner lets go after a moment.
    param([string]$Path)

    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try {
            [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None).Dispose()
            return $true
        }
        catch {
            # Sorted out here, not by typed clauses: once Windows PowerShell 5.1 has compiled a try with two
            # typed clauses and a further one, it runs the second for errors that belong to the further one.
            $problem = Get-SwSetupException -Problem $_
            if ($problem -is [System.IO.FileNotFoundException] -or $problem -is [System.IO.DirectoryNotFoundException]) { return $true }
            if ($watch.Elapsed.TotalSeconds -ge $script:SwSetupRetrySeconds) { return $false }
        }
        Start-Sleep -Milliseconds 250
    }
}

function Get-SwSetupSwapProblem {
    # Why the installation cannot be exchanged now, or $null.
    param([string]$Root)

    $ErrorActionPreference = 'Stop'
    # Loaded now, so that the way back cannot fail on it.
    Initialize-SwSetupNative
    # The router and the launchers are replaced in place, which works for files only.
    foreach ($name in 'sweepr.ps1', 'sw.cmd', 'sweepr.cmd') {
        $file = [System.IO.Path]::Combine($Root, $name)
        if ((Test-SwSetupEntry -Path $file) -and
            ([System.IO.File]::GetAttributes($file) -band ([System.IO.FileAttributes]::Directory -bor [System.IO.FileAttributes]::ReparsePoint)) -ne 0) {
            return (Get-SwSetupRefusal -Path $file -Reason 'it is a link or a folder where Sweepr needs a file').Problem
        }
    }

    # The longest path an entry can get while it is set aside is the one in a kept folder.
    $room = 247 - 'kept-yyyyMMdd-HHmmss-99\'.Length
    $tools = [System.IO.Path]::Combine($Root, 'bin')
    $base = [System.IO.Path]::Combine($Root, 'lib', 'core', 'base.ps1')
    $programs = @()
    $folders = [System.Collections.Generic.Stack[string]]::new()
    foreach ($folder in $tools, [System.IO.Path]::Combine($Root, 'lib')) {
        if (Test-SwSetupRealFolder -Path $folder) { $folders.Push($folder) }
    }
    while ($folders.Count -gt 0) {
        $folder = $folders.Pop()
        try { $entries = [System.IO.Directory]::GetFileSystemEntries($folder) }
        catch { return (Get-SwSetupRefusal -Path $folder -Reason 'its content cannot be listed').Problem }
        foreach ($entry in $entries) {
            if ($entry.Length -gt $room) { return (Get-SwSetupRefusal -Path $entry -Reason 'its path is too long for an update').Problem }
            $attributes = [System.IO.File]::GetAttributes($entry)
            if (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            if (($attributes -band [System.IO.FileAttributes]::Directory) -ne 0) { $folders.Push($entry) }
            elseif ([string]::Equals($entry, $base, [System.StringComparison]::OrdinalIgnoreCase) -or
                ([string]::Equals($folder, $tools, [System.StringComparison]::Ordinal) -and
                [string]::Equals([System.IO.Path]::GetExtension($entry), '.exe', [System.StringComparison]::OrdinalIgnoreCase))) { $programs += $entry }
        }
    }

    # A running tool or command holds one of these. Sweepr ends no process.
    foreach ($file in $programs) {
        $attributes = [System.IO.File]::GetAttributes($file)
        if (($attributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
            # Only the write protection of Sweepr's own files is removed; another file with it cannot be
            # tried, and renaming the folder will tell.
            if (-not (Test-SwSetupName -Name ([System.IO.Path]::GetFileName($file)) -Pattern '\A(analyze\.exe|status\.exe|base\.ps1)\z')) { continue }
            [System.IO.File]::SetAttributes($file, ($attributes -bxor [System.IO.FileAttributes]::ReadOnly) -bor [System.IO.FileAttributes]::Normal)
        }
        if (-not (Test-SwSetupFileFree -Path $file)) {
            return ($file -replace '\p{Cc}', ' ') + ' is in use. Close other Sweepr windows and try again. Nothing was changed.'
        }
    }
    return $null
}

function Get-SwSetupUnits {
    # What a swap exchanges, in its order: lib, bin, the other files, the file list, the launchers and
    # sweepr.ps1. lib leads, because a command that is just starting holds a file in it: then the first step
    # fails and no command sees a new bin beside an old lib. Entries that neither version lists stay.
    param([string]$Root)

    $previous = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $shipped = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $list = Read-SwSetupFileList -Path ([System.IO.Path]::Combine($Root, 'sweepr-files.txt'))
    if ($null -ne $list) { foreach ($name in $list.Keys) { $null = $previous.Add($name.Split('/')[0]) } }
    $list = Read-SwSetupFileList -Path ([System.IO.Path]::Combine($Root, '.sweepr-update', 'new', 'sweepr-files.txt'))
    if ($null -eq $list) { throw 'the file list of the new copy is not valid' }
    foreach ($name in $list.Keys) { $null = $shipped.Add($name.Split('/')[0]) }
    $null = $shipped.Add('sweepr-files.txt')

    $first = [string[]]@('lib', 'bin', 'sweepr.ps1', 'sweepr-files.txt')
    $all = [System.Collections.Generic.HashSet[string]]::new($shipped, [System.StringComparer]::OrdinalIgnoreCase)
    $all.UnionWith($previous)
    $others = @($all | Where-Object { [System.Array]::IndexOf($first, $_) -lt 0 })
    $launchers = @()
    foreach ($name in @('lib', 'bin') + $others + 'sweepr-files.txt') {
        $present = Test-SwSetupEntry -Path ([System.IO.Path]::Combine($Root, $name))
        if (-not $shipped.Contains($name)) {
            if ($present -and $previous.Contains($name)) { [pscustomobject]@{ Verb = 'drop'; Name = $name } }
        }
        elseif ($present -and [System.Array]::IndexOf([string[]]@('sw.cmd', 'sweepr.cmd'), $name) -ge 0) {
            $staged = [System.IO.Path]::Combine($Root, '.sweepr-update', 'new', $name)
            if ((Get-SwSetupHash -Path ([System.IO.Path]::Combine($Root, $name))) -cne (Get-SwSetupHash -Path $staged)) {
                $launchers += [pscustomobject]@{ Verb = 'over'; Name = $name }
            }
        }
        else {
            $verb = 'add'
            if ($present) { $verb = 'replace' }
            [pscustomobject]@{ Verb = $verb; Name = $name }
        }
    }
    $launchers
    $verb = 'first'
    if (Test-SwSetupEntry -Path ([System.IO.Path]::Combine($Root, 'sweepr.ps1'))) { $verb = 'commit' }
    [pscustomobject]@{ Verb = $verb; Name = 'sweepr.ps1' }
}

function Invoke-SwSetupWayBack {
    # Takes back whatever a swap that did not end has done. Without a journal it has done nothing.
    param([string]$Root)

    $state = 'Invalid'
    try { $state = (Read-SwSetupJournal -Root $Root).State }
    catch { $null = $_ }
    if ($state -eq 'None' -or $state -eq 'Cleanup') { return [pscustomobject]@{ Success = $true; Message = $null; Kept = [string[]]@() } }
    return Undo-SwSetupSwap -Root $Root
}

function Invoke-SwSetupSwap {
    # Installs the program of the folder Source into Root. Kind and Version are what the caller found
    # there; another run may have changed it since. Never throws. Pending means that the new version is in
    # place and some files of the previous one are left for a later start.
    param([string]$Source, [string]$Root, [string[]]$Tools, [string]$Kind, [string]$Version)

    $ErrorActionPreference = 'Stop'
    $result = [pscustomobject]@{ Success = $false; Message = $null; Kept = [string[]]@(); Pending = $false }
    $blocked = '{0} cannot be moved or deleted. Close programs that use it, or move it elsewhere yourself, then try again. Nothing was changed.'
    $work = [System.IO.Path]::Combine($Root, '.sweepr-update')
    $new = [System.IO.Path]::Combine($work, 'new')
    $lock = $null
    $created = $false
    # True while a journal may exist and the swap has not reached its last step.
    $swapping = $false
    $reason = $null
    $undone = $null
    try {
        try {
            $linked = -not (Test-SwSetupUnlinked -Path $work)
            if (-not $linked) {
                $created = -not (Test-SwSetupEntry -Path $Root)
                try { $lock = Open-SwSetupLock -Root $Root }
                catch {
                    $result.Message = (Get-SwSetupRefusal -Path $Root -Reason (Get-SwSetupReason -Problem $_)).Problem
                    return $result
                }
                if ($null -eq $lock) {
                    $result.Message = $script:SwSetupBusyMessage
                    return $result
                }
                # Everything that was read before the lock is read again.
                $linked = -not (Test-SwSetupUnlinked -Path $work)
            }
            if ($linked) {
                $result.Message = (Get-SwSetupRefusal -Path $Root -Reason 'it is reached through a link').Problem
                return $result
            }
            $rest = Get-SwSetupRest -Root $Root
            if (-not $rest) {
                $current = Get-SwSetupVersion -Root $Root
                # The lock creates a missing folder.
                if (((Get-SwSetupFolderKind -Path $Root) -replace '\AMissing\z', 'Empty') -ne ($Kind -replace '\AMissing\z', 'Empty') -or
                    -not [string]::Equals($current, $Version, [System.StringComparison]::Ordinal)) {
                    $result.Message = $script:SwSetupBusyMessage
                    return $result
                }
                Clear-SwSetupWork -Root $Root
                foreach ($folder in $new, [System.IO.Path]::Combine($work, 'copy')) {
                    if (Test-SwSetupEntry -Path $folder) { $rest = $folder }
                }
            }
            if ($rest) {
                $result.Message = 'A previous update could not be finished: ' + ($blocked -f ($rest -replace '\p{Cc}', ' '))
                return $result
            }

            New-SwSetupStage -Source $Source -Root $Root -Tools $Tools
            $target = Get-SwSetupVersion -Root $new
            if ($target -eq 'unknown') { throw 'the VERSION file of the new copy holds no version number' }
            $result.Message = Get-SwSetupSwapProblem -Root $Root
            if ($result.Message) { return $result }

            $units = @(Get-SwSetupUnits -Root $Root)
            foreach ($unit in $units) {
                if ($unit.Verb -eq 'over' -or $unit.Verb -eq 'commit') {
                    $null = Copy-SwSetupFile -Source ([System.IO.Path]::Combine($Root, $unit.Name)) -Destination ([System.IO.Path]::Combine($work, 'copy', $unit.Name))
                }
            }
            # The recovery of the new version stays outside lib, which is not complete during the swap.
            $null = Copy-SwSetupFile -Source ([System.IO.Path]::Combine($new, 'lib', 'setup', 'recovery.ps1')) -Destination ([System.IO.Path]::Combine($work, 'recover.ps1'))
            $from = $current
            if ($Kind -eq 'Missing' -or $Kind -eq 'Empty') { $from = '-' }
            $folderWas = 'existing'
            if ($created) { $folderWas = 'new' }
            $lines = @('sweepr-swap 1', "from $from", "to $target", "root $folderWas") + @(foreach ($unit in $units) { $unit.Verb + ' ' + $unit.Name })
            $draft = [System.IO.Path]::Combine($work, 'swap.tmp')
            Write-SwSetupNewFile -Path $draft -Bytes ([System.Text.Encoding]::ASCII.GetBytes(($lines -join "`n") + "`n"))

            $swapping = $true
            $seconds = $script:SwSetupRetrySeconds
            $journal = [System.IO.Path]::Combine($work, 'swap.txt')
            Move-SwSetupEntry -Source $draft -Destination $journal -Seconds $seconds
            foreach ($unit in $units) {
                $place = [System.IO.Path]::Combine($Root, $unit.Name)
                $staged = [System.IO.Path]::Combine($new, $unit.Name)
                if ($unit.Verb -eq 'over' -or $unit.Verb -eq 'commit') { Move-SwSetupFileOver -Source $staged -Destination $place -Seconds $seconds }
                else {
                    if ($unit.Verb -eq 'replace' -or $unit.Verb -eq 'drop') {
                        Move-SwSetupEntry -Source $place -Destination ([System.IO.Path]::Combine($work, 'old', $unit.Name)) -Seconds $seconds
                    }
                    if ($unit.Verb -ne 'drop') { Move-SwSetupEntry -Source $staged -Destination $place -Seconds $seconds }
                }
            }
            if (-not (Test-SwSetupInstalled -Root $Root)) { throw 'a file of the new version is missing or damaged' }
            Move-SwSetupEntry -Source $journal -Destination ([System.IO.Path]::Combine($work, 'cleanup.txt')) -Seconds $seconds
            $swapping = $false

            $result.Success = $true
            $result.Pending = $true
            $done = Complete-SwSetupSwap -Root $Root
            $result.Kept = $done.Kept
            $result.Pending = -not $done.Finished
        }
        catch { $reason = Get-SwSetupReason -Problem $_ }
    }
    finally {
        # Here and not in catch: a script that is stopped with Ctrl+C runs only its finally blocks.
        try {
            if ($swapping) {
                try { $undone = Invoke-SwSetupWayBack -Root $Root }
                # A second stop ends the way back halfway; every step of it can be repeated.
                finally { if (-not $undone) { $undone = Invoke-SwSetupWayBack -Root $Root } }
            }
        }
        finally {
            # Without a journal nothing that this run has written is needed; a half copy would only keep the
            # space taken and the new folder from being removed.
            if ($lock -and -not $linked) {
                try { if ((Read-SwSetupJournal -Root $Root).State -eq 'None') { Clear-SwSetupWork -Root $Root } }
                catch { $null = $_ }
            }
            if ($lock -or $created) { Close-SwSetupLock -Lock $lock -Root $Root -RemoveRoot $created }
        }
    }

    if (-not $result.Success) {
        if ($undone) { $result.Kept = $undone.Kept }
        # A way back that did not succeed says itself what stands in its way.
        if ($undone -and -not $undone.Success) { $result.Message = $undone.Message }
        elseif ($Kind -eq 'Missing' -or $Kind -eq 'Empty') { $result.Message = "The installation failed: $reason. Nothing was installed." }
        else { $result.Message = "The update failed: $reason. Sweepr $Version is still installed." }
    }
    return $result
}
