# Sweepr - setup: what a removal would take away, the removal itself and the command sw remove
#
# Only files that are proven to be from Sweepr are deleted, one by one, and the file list goes last: as long
# as a program file is there, the folder stays an installation and the removal can be run again. Loading
# only loads the modules below and defines; it changes nothing.

. ([System.IO.Path]::Combine($PSScriptRoot, 'swap.ps1'))
. ([System.IO.Path]::Combine($PSScriptRoot, 'integration.ps1'))

# The reason for a cache or settings folder that is also something else.
$script:SwSetupClaimedReason = 'contains a Git clone or the program folder'
# Seconds the running removal has waited for held entries.
$script:SwSetupWaited = 0.0

function Join-SwSetupPath {
    # The full path of a name below the program folder, as the file list writes it.
    param([string]$Root, [string]$Name)

    return [System.IO.Path]::Combine($Root, $Name.TrimEnd([char]'/').Replace('/', [string][System.IO.Path]::DirectorySeparatorChar))
}

function New-SwSetupKept {
    param([string]$Path, [string]$Reason)

    return [pscustomobject]@{ Path = $Path; Reason = $Reason }
}

function Get-SwSetupRestMessage {
    # For what an unfinished update left behind and that stands in the way.
    param([string]$Rest)

    return 'A previous update could not be finished: ' + ($Rest -replace '\p{Cc}', ' ') +
    ' cannot be moved or deleted. Close programs that use it, or move it elsewhere yourself, then try again. Nothing was changed.'
}

function Get-SwSetupInUseMessage {
    param([string]$Path)

    return ($Path -replace '\p{Cc}', ' ') + ' is in use. Close other Sweepr windows and try again. Nothing was changed.'
}

function Get-SwSetupDataClaim {
    # Why a cache or settings folder is more than that and stays, or $null. It shares its place with the
    # program folder Root, or someone keeps a Git clone in it: git clone in ~\.cache gives exactly the cache
    # folder. What cannot be read may hold a clone, so then the whole folder stays too.
    param([string]$Folder, [string]$Root)

    try {
        if (-not (Test-SwSetupRealFolder -Path $Folder)) { return $null }
        foreach ($data in @(Get-SwSetupSpelling -Folder $Folder)) {
            foreach ($program in @(Get-SwSetupSpelling -Folder $Root)) {
                if ((Test-SwSetupWithin -Path $data -Folder $program) -or (Test-SwSetupWithin -Path $program -Folder $data)) {
                    return $script:SwSetupClaimedReason
                }
            }
        }
        $pending = [System.Collections.Generic.Stack[string]]::new()
        $pending.Push($Folder)
        while ($pending.Count -gt 0) {
            foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($pending.Pop())) {
                if (Test-SwSetupGitEntry -Path $entry) { return $script:SwSetupClaimedReason }
                if (Test-SwSetupRealFolder -Path $entry) { $pending.Push($entry) }
            }
        }
    }
    catch {
        Write-SwDebug ('a data folder cannot be searched: ' + $_.Exception.Message)
        return 'cannot be read'
    }
    return $null
}

function Test-SwSetupGitEntry {
    # True for the .git of a clone, whether a folder, a file or a link.
    param([string]$Path)

    return [string]::Equals([System.IO.Path]::GetFileName($Path), '.git', [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-SwSetupDataFolder {
    # The cache or settings folder in the user profile, and why nothing in it may be deleted, or $null.
    param([ValidateSet('Cache', 'Settings')][string]$Name, [string]$Root)

    $part = '.config'
    $configured = [string]$script:Config.ConfigPath
    if ($Name -eq 'Cache') {
        $part = '.cache'
        $configured = [string]$script:Config.CachePath
    }
    $separators = [char[]]@('\', '/')
    $userProfile = Get-SwSetupKnownFolder -Name Profile
    $expected = $null
    if ($userProfile) { $expected = [System.IO.Path]::Combine($userProfile, $part, 'sweepr') }
    # The session may name another profile than Windows does.
    if (-not $expected -or -not [string]::Equals($configured.TrimEnd($separators), $expected.TrimEnd($separators), [System.StringComparison]::OrdinalIgnoreCase)) {
        $shown = $configured
        if (-not $shown) { $shown = "$part\sweepr" }
        return [pscustomobject]@{ Path = $shown; Problem = 'not the folder Windows names for this user' }
    }
    $problem = 'linked folder'
    if (Test-SwSetupUnlinked -Path $expected) { $problem = Get-SwSetupDataClaim -Folder $expected -Root $Root }
    return [pscustomobject]@{ Path = $expected; Problem = $problem }
}

function Get-SwSetupClosedProblem {
    # The refusal for a folder below Root that cannot be listed, or nothing. Links are not entered.
    param([string]$Root)

    $pending = [System.Collections.Generic.Stack[string]]::new()
    $pending.Push($Root)
    while ($pending.Count -gt 0) {
        $folder = $pending.Pop()
        try {
            foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($folder)) {
                # The work area of an update is not part of the content.
                if ([string]::Equals($entry, [System.IO.Path]::Combine($Root, '.sweepr-update'), [System.StringComparison]::OrdinalIgnoreCase)) { continue }
                if (Test-SwSetupRealFolder -Path $entry) { $pending.Push($entry) }
            }
        }
        catch { return (Get-SwSetupRefusal -Path $folder -Reason 'its content cannot be listed').Problem }
    }
}

function Get-SwSetupShortcutState {
    # The start menu shortcut as a removal of Folder sees it. Own: its path when it goes. Kept: the entry
    # when it stays for a reason that the user should know. Skip: nothing is done with it at all.
    param([string]$Folder)

    $state = [pscustomobject]@{ Own = $null; Kept = $null; Skip = $false }
    $path = Get-SwSetupShortcutPath
    # Without these folders Windows is not answering as expected: the shortcut is not touched, and the rest
    # of the removal goes on.
    if ($null -eq (Get-SwSetupKnownFolder -Name Profile) -or $null -eq (Get-SwSetupKnownFolder -Name System)) {
        $state.Skip = $true
        if ($null -eq $path) { $state.Kept = New-SwSetupKept -Path 'the start menu shortcut' -Reason 'cannot be read' }
        elseif ([System.IO.File]::Exists($path)) { $state.Kept = New-SwSetupKept -Path $path -Reason 'cannot be read' }
        return $state
    }
    $state.Skip = [bool]($path -and -not (Test-SwSetupUnlinked -Path $path))
    try {
        $shortcut = Get-SwSetupShortcut
        if (Test-SwSetupOwnShortcut -Shortcut $shortcut -Folder $Folder) {
            # Nothing is deleted through a link.
            if (Test-SwSetupUnlinked -Path $shortcut.Path) { $state.Own = $shortcut.Path }
            else { $state.Kept = New-SwSetupKept -Path $shortcut.Path -Reason 'linked folder' }
        }
    }
    catch {
        Write-SwDebug ('the shortcut cannot be read: ' + $_.Exception.Message)
        $state.Kept = New-SwSetupKept -Path $path -Reason 'cannot be read'
    }
    return $state
}

function Get-SwSetupWorkContent {
    # What the work area of an update in Root holds once no update is unfinished. Disposable: the files that
    # a removal deletes. Foreign: the entries that are not from Sweepr.
    param([string]$Root)

    $content = [pscustomobject]@{ Disposable = @(); Foreign = @() }
    $work = [System.IO.Path]::Combine($Root, '.sweepr-update')
    if (-not (Test-SwSetupRealFolder -Path $work)) { return $content }
    foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($work)) {
        if (-not (Test-SwSetupName -Name ([System.IO.Path]::GetFileName($entry)) -Pattern '\A(lock|new|copy|old|back|swap\.tmp|recover\.ps1)\z')) {
            $content.Foreign += $entry
        }
        elseif (Test-SwSetupRealFolder -Path $entry) {
            try {
                $content.Disposable += @(Get-SwSetupLeaf -Path $entry -Prefix ($entry + '/') |
                        ForEach-Object { $_.Replace('/', [string][System.IO.Path]::DirectorySeparatorChar) })
            }
            # The folder is named as a whole; the run reports what it cannot remove in it.
            catch {
                Write-SwDebug ('a folder of the work area cannot be listed: ' + $_.Exception.Message)
                $content.Disposable += $entry
            }
        }
        else { $content.Disposable += $entry }
    }
    return $content
}

function Get-SwSetupFolderBelow {
    # The current folder of this window when it lies below Root, or nothing. Windows keeps such a folder,
    # so the removal would end halfway.
    param([string]$Root)

    $location = Get-Location
    if ($location.Provider.Name -cne 'FileSystem') { return }
    foreach ($current in @(Get-SwSetupSpelling -Folder $location.ProviderPath)) {
        foreach ($program in @(Get-SwSetupSpelling -Folder $Root)) {
            if ((Test-SwSetupWithin -Path $current -Folder $program) -and -not (Test-SwSetupWithin -Path $program -Folder $current)) {
                return $location.ProviderPath
            }
        }
    }
}

function Get-SwSetupRemovalPlan {
    # What a removal of the folder Root would delete and what it would keep. Only reads.
    param([string]$Root)

    $ErrorActionPreference = 'Stop'
    # Names below the folder are cut from full paths, which a closing separator would shift.
    $Root = $Root.TrimEnd([char[]]@('\', '/'))
    $plan = [pscustomobject]@{
        Kind            = Get-SwSetupFolderKind -Path $Root
        Root            = $Root
        Problem         = $null
        ListHash        = $null
        ProgramFiles    = @()
        KeptProgram     = @()
        PathEntries     = @()
        Shortcut        = $null
        KeptIntegration = @()
        WorkFiles       = @()
        Cache           = $null
        Settings        = @()
        KeptSettings    = @()
        DataFolder      = $null
    }
    # Nothing of a Git clone is ever deleted.
    if ($plan.Kind -ne 'Installed' -and $plan.Kind -ne 'Clone') { return $plan }

    if ($plan.Kind -eq 'Installed') {
        $listFile = [System.IO.Path]::Combine($Root, 'sweepr-files.txt')
        $list = Read-SwSetupFileList -Path $listFile
        try { $plan.ListHash = Get-SwSetupHash -Path $listFile }
        catch { Write-SwDebug ('the file list cannot be read: ' + $_.Exception.Message) }
        $content = Get-SwSetupContent -Folder $Root -FileList $list
        # What the run would refuse and reading alone can tell is said by the plan, so that the preview
        # never promises what cannot happen. What a folder holds that cannot be listed is unknown.
        if (-not $content.Complete) { $plan.Problem = Get-SwSetupClosedProblem -Root $Root }
        if ($plan.Problem) { return $plan }
        if (-not (Test-SwSetupUnlinked -Path ([System.IO.Path]::Combine($Root, '.sweepr-update')))) {
            $plan.Problem = (Get-SwSetupRefusal -Path $Root -Reason 'it is reached through a link').Problem
            return $plan
        }
        $rest = Get-SwSetupRest -Root $Root
        if ($rest) {
            $plan.Problem = Get-SwSetupRestMessage -Rest $rest
            return $plan
        }
        if ($null -ne $list) {
            foreach ($name in @($list.Keys) + @($content.Own | Where-Object { -not $list.Contains($_) })) {
                if (-not (Test-SwSetupRemovable -Root $Root -Name $name -List $list -Look)) {
                    $plan.Problem = Get-SwSetupInUseMessage -Path (Join-SwSetupPath -Root $Root -Name $name)
                    return $plan
                }
            }
        }
        $below = Get-SwSetupFolderBelow -Root $Root
        if ($below) {
            $plan.Problem = "This window is in $below. Change to another folder and run the command again. Nothing was changed." -replace '\p{Cc}', ' '
            return $plan
        }
        $work = Get-SwSetupWorkContent -Root $Root
        $plan.WorkFiles = $work.Disposable
        $plan.ProgramFiles = @(foreach ($name in $content.Own) { Join-SwSetupPath -Root $Root -Name $name })
        $plan.KeptProgram = @(
            foreach ($name in $content.Changed) { New-SwSetupKept -Path (Join-SwSetupPath -Root $Root -Name $name) -Reason 'changed after installation' }
            foreach ($name in $content.Foreign) {
                $reason = 'not from Sweepr'
                if (Test-SwSetupName -Name $name -Pattern '\Akept-[0-9]{8}-[0-9]{6}(-[0-9]+)?/\z') { $reason = 'kept from an update' }
                New-SwSetupKept -Path (Join-SwSetupPath -Root $Root -Name $name) -Reason $reason
            }
            foreach ($entry in $work.Foreign) { New-SwSetupKept -Path $entry -Reason 'not from Sweepr' })
    }

    try {
        $value = [string](Get-SwSetupUserPath).Value
        $plan.PathEntries = @(Split-SwSetupPath -Value $value | Where-Object { Test-SwSetupPathEntry -Entry $_ -Folder $Root })
    }
    catch {
        Write-SwDebug ('the user PATH cannot be read: ' + $_.Exception.Message)
        $plan.KeptIntegration += New-SwSetupKept -Path 'the user PATH' -Reason 'cannot be read'
    }
    $shortcut = Get-SwSetupShortcutState -Folder $Root
    $plan.Shortcut = $shortcut.Own
    if ($shortcut.Kept) { $plan.KeptIntegration += $shortcut.Kept }

    # A data folder that the user chose is left alone, and so is the one in the profile beside it.
    if (-not [string]::IsNullOrWhiteSpace($env:SWEEPR_DATA_DIR)) {
        $plan.DataFolder = $env:SWEEPR_DATA_DIR.Trim()
        return $plan
    }

    $cache = Get-SwSetupDataFolder -Name Cache -Root $Root
    if ($cache.Problem -or (Test-SwSetupRealFolder -Path $cache.Path)) {
        $plan.Cache = [pscustomobject]@{ Path = $cache.Path; Files = 0; Bytes = [long]0; Problem = $cache.Problem }
        $pending = [System.Collections.Generic.Stack[string]]::new()
        if (-not $cache.Problem) { $pending.Push($cache.Path) }
        while ($pending.Count -gt 0) {
            try {
                foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($pending.Pop())) {
                    if (Test-SwSetupRealFolder -Path $entry) { $pending.Push($entry); continue }
                    $plan.Cache.Files++
                    if (([System.IO.File]::GetAttributes($entry) -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
                        $plan.Cache.Bytes += ([System.IO.FileInfo]::new($entry)).Length
                    }
                }
            }
            # Only the figures of the preview are short then; deleting reports what it cannot reach.
            catch { Write-SwDebug ('the cache cannot be counted: ' + $_.Exception.Message) }
        }
    }

    $settings = Get-SwSetupDataFolder -Name Settings -Root $Root
    if ($settings.Problem) {
        $plan.KeptSettings = @(New-SwSetupKept -Path $settings.Path -Reason $settings.Problem)
        return $plan
    }
    $deletable = [System.Collections.Generic.List[string]]::new()
    $kept = [System.Collections.Generic.List[object]]::new()
    $logListed = $false
    if (Test-SwSetupRealFolder -Path $settings.Path) {
        try {
            foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($settings.Path)) {
                $name = [System.IO.Path]::GetFileName($entry)
                $other = [System.IO.FileAttributes]::Directory -bor [System.IO.FileAttributes]::ReparsePoint
                $regular = ([System.IO.File]::GetAttributes($entry) -band $other) -eq 0
                if ($regular -and (Test-SwSetupName -Name $name -Pattern '\A(whitelist\.txt|purge_paths\.txt|clean-list\.txt|status_prefs(\.tmp.*)?|sweepr_debug_session\.log|features-removed\.json\.tmp)\z')) {
                    $deletable.Add($entry)
                }
                elseif (Test-SwSetupName -Name $name -Pattern '\Aoperations\.log(\.old)?\z') {
                    $kept.Add((New-SwSetupKept -Path $entry -Reason 'operation log'))
                    if (Test-SwSetupName -Name $name -Pattern '\Aoperations\.log\z') { $logListed = $true }
                }
                elseif (Test-SwSetupName -Name $name -Pattern '\Afeatures-removed\.json\z') {
                    $kept.Add((New-SwSetupKept -Path $entry -Reason 'restore list of sw features'))
                }
                else { $kept.Add((New-SwSetupKept -Path $entry -Reason 'not from Sweepr')) }
            }
        }
        catch {
            Write-SwDebug ('the settings cannot be listed: ' + $_.Exception.Message)
            $kept.Add((New-SwSetupKept -Path $settings.Path -Reason 'not from Sweepr'))
        }
    }
    # The removal writes the log itself, so it will be there afterwards.
    if (-not $logListed -and $env:SWEEPR_NO_OPLOG -cne '1') {
        $kept.Add((New-SwSetupKept -Path ([System.IO.Path]::Combine($settings.Path, 'operations.log')) -Reason 'operation log'))
    }
    $plan.Settings = $deletable.ToArray()
    $plan.KeptSettings = $kept.ToArray()
    return $plan
}

function Get-SwSetupKeptEntry {
    # What a plan keeps of the program folder and the data folders: Path and Reason.
    param($Plan)

    foreach ($item in @($Plan.KeptProgram) + @($Plan.KeptSettings)) { $item }
    if ($Plan.Cache -and $Plan.Cache.Problem) { New-SwSetupKept -Path $Plan.Cache.Path -Reason $Plan.Cache.Problem }
}

function Test-SwSetupRemovable {
    # False when a file of the installation cannot be read or another program holds one of Sweepr's own. A
    # changed file stays, so it only has to be readable. Own files lose their write protection, which would
    # keep them from being tried. With Look every file is only read, shared, for the plan and the preview:
    # whether a readable file is held shows when the removal runs.
    param([string]$Root, [string]$Name, [System.Collections.IDictionary]$List, [switch]$Look)

    $file = Join-SwSetupPath -Root $Root -Name $Name
    try {
        if (-not (Test-SwSetupEntry -Path $file)) { return $true }
        $attributes = [System.IO.File]::GetAttributes($file)
        # A link, or a file behind one, is not part of the installation.
        $other = [System.IO.FileAttributes]::Directory -bor [System.IO.FileAttributes]::ReparsePoint
        if (($attributes -band $other) -ne 0 -or -not (Test-SwSetupUnlinked -Path $file)) { return $true }
        if ($Look) {
            $null = Get-SwSetupHash -Path $file
            return $true
        }
        $own = Test-SwSetupOwnName -Name $Name
        if ($null -ne $List -and $List.Contains($Name) -and (Get-SwSetupHash -Path $file) -ceq $List[$Name]) { $own = $true }
        if (-not $own) { return $true }
        if (($attributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
            [System.IO.File]::SetAttributes($file, ($attributes -bxor [System.IO.FileAttributes]::ReadOnly) -bor [System.IO.FileAttributes]::Normal)
        }
        return (Test-SwSetupFileFree -Path $file)
    }
    catch { return $false }
}

function Get-SwSetupRemovalProblem {
    # Why the installation cannot be removed now, or $null. Runs under the lock and reads everything again.
    param($Plan)

    $ErrorActionPreference = 'Stop'
    $root = $Plan.Root
    $listFile = [System.IO.Path]::Combine($root, 'sweepr-files.txt')

    if (-not (Test-SwSetupRemovable -Root $root -Name 'sweepr-files.txt' -List $null)) { return Get-SwSetupInUseMessage -Path $listFile }
    $hash = $null
    if (Test-SwSetupEntry -Path $listFile) {
        try { $hash = Get-SwSetupHash -Path $listFile }
        catch { return Get-SwSetupInUseMessage -Path $listFile }
    }
    $rest = Get-SwSetupRest -Root $root
    if ($rest) { return Get-SwSetupRestMessage -Rest $rest }
    if ((Get-SwSetupFolderKind -Path $root) -ne 'Installed' -or -not [string]::Equals($hash, $Plan.ListHash, [System.StringComparison]::Ordinal)) {
        return $script:SwSetupBusyMessage
    }

    $list = Read-SwSetupFileList -Path $listFile
    if ($null -eq $list) { return Get-SwSetupInUseMessage -Path $listFile }
    $content = Get-SwSetupContent -Folder $root -FileList $list
    if (-not $content.Complete) {
        $closed = Get-SwSetupClosedProblem -Root $root
        if ($closed) { return $closed }
    }
    # By the list, not by what is own: a held file cannot be read and would count as foreign.
    foreach ($name in @($list.Keys) + @($content.Own | Where-Object { -not $list.Contains($_) })) {
        if (-not (Test-SwSetupRemovable -Root $root -Name $name -List $list)) {
            return Get-SwSetupInUseMessage -Path (Join-SwSetupPath -Root $root -Name $name)
        }
    }
    # An own file that the plan does not name would be left behind without the file list.
    $planned = [System.Collections.Generic.HashSet[string]]::new([string[]]@($Plan.ProgramFiles), [System.StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $content.Own) {
        if (-not $planned.Contains((Join-SwSetupPath -Root $root -Name $name))) { return $script:SwSetupBusyMessage }
    }
    return $null
}

function Remove-SwSetupOwnFile {
    # Deletes one program file, checked again right before. Returns why it is kept, or nothing when it is
    # gone. Throws when it cannot be checked or deleted.
    param([string]$Path, [string]$Name, [System.Collections.IDictionary]$List)

    $ErrorActionPreference = 'Stop'
    if (-not (Test-SwSetupEntry -Path $Path)) { return }
    $other = [System.IO.FileAttributes]::Directory -bor [System.IO.FileAttributes]::ReparsePoint
    if (([System.IO.File]::GetAttributes($Path) -band $other) -ne 0 -or -not (Test-SwSetupUnlinked -Path $Path)) { return 'not from Sweepr' }
    if (-not (Test-SwSetupOwnName -Name $Name)) {
        if (-not $List.Contains($Name) -or (Get-SwSetupHash -Path $Path) -cne $List[$Name]) { return 'changed after installation' }
    }
    Remove-SwSetupEntry -Path $Path
}

function Wait-SwSetupRetry {
    # Whether a deletion that failed is worth another attempt, after a short wait: a virus scanner holds what
    # has just been used for a moment. The waits of a run share one limit, so that many held entries do not
    # add up; after it each gets one attempt.
    if ($script:SwSetupWaited -ge $script:SwSetupRetrySeconds) { return $false }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    Start-Sleep -Milliseconds 250
    $script:SwSetupWaited += $watch.Elapsed.TotalSeconds
    return $true
}

function Remove-SwSetupFolderIfEmpty {
    # Removes a folder that holds nothing, trying for a while. Throws when it stays.
    param([string]$Path)

    while ($true) {
        try {
            if ((Test-SwSetupRealFolder -Path $Path) -and (Test-SwSetupUnlinked -Path $Path) -and
                [System.IO.Directory]::GetFileSystemEntries($Path).Count -eq 0) { Remove-SwSetupEntry -Path $Path }
            return
        }
        catch { if (-not (Wait-SwSetupRetry)) { throw } }
    }
}

function Remove-SwSetupEmptiedFolder {
    # Removes the folders of program files that hold nothing any more, the deepest first. Returns Path and
    # Reason for each that cannot be removed.
    param([string]$Root, [string[]]$Name)

    $folders = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $Name) {
        $above = $item
        while (($cut = $above.LastIndexOf([char]'/')) -gt 0) {
            $above = $above.Substring(0, $cut)
            $null = $folders.Add((Join-SwSetupPath -Root $Root -Name $above))
        }
    }
    foreach ($folder in @($folders) | Sort-Object -Property Length -Descending) {
        try { Remove-SwSetupFolderIfEmpty -Path $folder }
        catch { [pscustomobject]@{ Path = $folder; Reason = Get-SwSetupReason -Problem $_ } }
    }
}

function Remove-SwSetupCache {
    # Deletes the cache folder with its content, a link only as a link. Before every deletion the folders
    # above are looked at again: another program can turn one into a link while this runs, and then the
    # deletion would reach somewhere else. A clone may appear as well, so every listing is searched for one.
    # Returns the entry to keep and stops, or nothing when all is gone. Current names the entry at work,
    # Done counts what is deleted.
    param([string]$Folder, [ref]$Current, [hashtable]$Done)

    $ErrorActionPreference = 'Stop'
    $Current.Value = $Folder
    if (-not (Test-SwSetupUnlinked -Path $Folder)) { return New-SwSetupKept -Path $Folder -Reason 'linked folder' }
    $entries = [System.IO.Directory]::GetFileSystemEntries($Folder)
    foreach ($entry in $entries) {
        if (Test-SwSetupGitEntry -Path $entry) { return New-SwSetupKept -Path $Folder -Reason $script:SwSetupClaimedReason }
    }
    foreach ($entry in $entries) {
        $Current.Value = $entry
        if (Test-SwSetupRealFolder -Path $entry) {
            $stopped = Remove-SwSetupCache -Folder $entry -Current $Current -Done $Done
            if ($stopped) { return $stopped }
        }
        else {
            if (-not (Test-SwSetupUnlinked -Path $Folder)) { return New-SwSetupKept -Path $Folder -Reason 'linked folder' }
            Remove-SwSetupEntry -Path $entry
            $Done.Cache++
        }
    }
    $Current.Value = $Folder
    if (-not (Test-SwSetupUnlinked -Path $Folder)) { return New-SwSetupKept -Path $Folder -Reason 'linked folder' }
    Remove-SwSetupEntry -Path $Folder
    $Done.Cache++
}

function Get-SwSetupWorkLeft {
    # Path and Reason for what is disposable in the work area and still there after it was cleared.
    param([string]$Root)

    foreach ($name in 'new', 'copy', 'swap.tmp', 'recover.ps1', 'old', 'back') {
        $entry = [System.IO.Path]::Combine($Root, '.sweepr-update', $name)
        if (-not (Test-SwSetupEntry -Path $entry)) { continue }
        $left = @()
        if (Test-SwSetupRealFolder -Path $entry) {
            try { $left = @(Get-SwSetupLeaf -Path $entry -Prefix ($entry + '/')) }
            catch { Write-SwDebug ('a folder of the work area cannot be listed: ' + $_.Exception.Message) }
        }
        if ($left.Count -eq 0) { $left = @($entry) }
        foreach ($path in $left) {
            [pscustomobject]@{ Path = $path.Replace('/', [string][System.IO.Path]::DirectorySeparatorChar); Reason = 'it cannot be removed' }
        }
    }
}

function Clear-SwSetupRemovalWork {
    # Deletes what is disposable in the work area. Returns Path and Reason for what stays.
    param([string]$Root)

    Clear-SwSetupWork -Root $Root
    foreach ($name in 'old', 'back') { Remove-SwSetupEmptyFolder -Path ([System.IO.Path]::Combine($Root, '.sweepr-update', $name)) }
    Get-SwSetupWorkLeft -Root $Root
}

function Write-SwSetupKeptEntry {
    param($Item)

    foreach ($entry in $Item) { Write-Host ("Kept: $($entry.Path) ($($entry.Reason))" -replace '\p{Cc}', ' ') }
}

function Invoke-SwSetupRemoval {
    # Carries out a plan. Never throws. Success is false when something could not be deleted or the folder
    # was refused; Message then says why. Changed tells whether anything was deleted or edited. The log gets
    # what was deleted also when the run fails or is stopped.
    param($Plan, [bool]$RemoveSettings)

    $ErrorActionPreference = 'Stop'
    $result = [pscustomobject]@{ Success = $false; Message = $null; Changed = $false; Kept = @(); OnlyRootLeft = $false; CacheRemoved = $false }
    $script:SwSetupWaited = 0.0
    $root = $Plan.Root
    $installed = $Plan.Kind -eq 'Installed'
    $kept = [System.Collections.Generic.List[object]]::new()
    $failed = [System.Collections.Generic.List[object]]::new()
    $done = @{ Program = 0; Cache = 0; Settings = 0 }
    $settingsFolder = $null
    # False when the run is stopped from outside (Ctrl+C), which passes by every catch.
    $over = $false
    # True from the first file of the core on: then sw may not start any more.
    $core = $false
    $path = $root
    $lock = $null
    try {
        try {
            try {
                if ($installed) {
                    # The lock would create a folder that is gone.
                    if (-not (Test-SwSetupRealFolder -Path $root)) {
                        $result.Message = $script:SwSetupBusyMessage
                        return $result
                    }
                    $work = [System.IO.Path]::Combine($root, '.sweepr-update')
                    $linked = -not (Test-SwSetupUnlinked -Path $work)
                    if (-not $linked) {
                        try { $lock = Open-SwSetupLock -Root $root }
                        catch {
                            $result.Message = (Get-SwSetupRefusal -Path $root -Reason (Get-SwSetupReason -Problem $_)).Problem
                            return $result
                        }
                        if ($null -eq $lock) {
                            $result.Message = $script:SwSetupBusyMessage
                            return $result
                        }
                        $linked = -not (Test-SwSetupUnlinked -Path $work)
                    }
                    if ($linked) {
                        $result.Message = (Get-SwSetupRefusal -Path $root -Reason 'it is reached through a link').Problem
                        return $result
                    }
                    $result.Message = Get-SwSetupRemovalProblem -Plan $Plan
                    if ($result.Message) { return $result }
                    $list = Read-SwSetupFileList -Path ([System.IO.Path]::Combine($root, 'sweepr-files.txt'))
                    if ($null -eq $list) { throw 'the file list cannot be read' }
                }
                elseif ($Plan.Kind -ne 'Clone' -or (Get-SwSetupFolderKind -Path $root) -ne 'Clone') {
                    $result.Message = $script:SwSetupBusyMessage
                    return $result
                }

                # Nothing is refused from here on, so what stays is reported whatever happens next.
                foreach ($item in Get-SwSetupKeptEntry -Plan $Plan) { $kept.Add($item) }

                # The core is what sw remove itself needs; it goes last and in this order.
                $order = [string[]]@('bin/remove.ps1', 'lib/', 'sw.cmd', 'sweepr.cmd', 'install.ps1', 'sweepr.ps1', 'sweepr-files.txt')
                if ($installed) {
                    # The work area goes first: what of it cannot be deleted has to be said while sw still
                    # starts. Left for later it would stand in a folder that is no installation any more.
                    $disposable = @((Get-SwSetupWorkContent -Root $root).Disposable).Count
                    $left = @(Clear-SwSetupRemovalWork -Root $root)
                    if (@((Get-SwSetupWorkContent -Root $root).Disposable).Count -lt $disposable) { $result.Changed = $true }
                    if ($left.Count -gt 0) {
                        $path = $left[0].Path
                        throw $left[0].Reason
                    }
                }

                $program = @(foreach ($file in $Plan.ProgramFiles) {
                        $name = $file.Substring($root.Length + 1).Replace('\', '/')
                        $key = $name.ToLowerInvariant()
                        if ($key.StartsWith('lib/', [System.StringComparison]::Ordinal)) { $key = 'lib/' }
                        [pscustomobject]@{ Path = $file; Name = $name; Rank = [System.Array]::IndexOf($order, $key) + 1 }
                    })

                foreach ($item in @($program | Where-Object { $_.Rank -eq 0 })) {
                    $path = $item.Path
                    $why = Remove-SwSetupOwnFile -Path $item.Path -Name $item.Name -List $list
                    if ($why) { $kept.Add((New-SwSetupKept -Path $item.Path -Reason $why)) }
                    else { $done.Program++ }
                }

                # The data folders are judged again: a link or a clone may have appeared since the plan.
                if ($Plan.Cache -and -not $Plan.Cache.Problem) {
                    $cache = Get-SwSetupDataFolder -Name Cache -Root $root
                    if ($cache.Problem) { $kept.Add((New-SwSetupKept -Path $cache.Path -Reason $cache.Problem)) }
                    elseif (Test-SwSetupRealFolder -Path $cache.Path) {
                        $stopped = Remove-SwSetupCache -Folder $cache.Path -Current ([ref]$path) -Done $done
                        if ($stopped) { $kept.Add($stopped) }
                        else { $result.CacheRemoved = $true }
                    }
                }
                if ($RemoveSettings -and @($Plan.Settings).Count -gt 0) {
                    $settings = Get-SwSetupDataFolder -Name Settings -Root $root
                    $settingsFolder = $settings.Path
                    if ($settings.Problem) { $kept.Add((New-SwSetupKept -Path $settings.Path -Reason $settings.Problem)) }
                    else {
                        foreach ($path in $Plan.Settings) {
                            if (-not (Test-SwSetupUnlinked -Path $settings.Path)) { break }
                            if (-not (Test-SwSetupEntry -Path $path)) { continue }
                            $other = [System.IO.FileAttributes]::Directory -bor [System.IO.FileAttributes]::ReparsePoint
                            if (([System.IO.File]::GetAttributes($path) -band $other) -ne 0 -or -not (Test-SwSetupUnlinked -Path $path)) {
                                $kept.Add((New-SwSetupKept -Path $path -Reason 'not from Sweepr'))
                                continue
                            }
                            Remove-SwSetupEntry -Path $path
                            $done.Settings++
                        }
                        $path = $settings.Path
                        if (-not (Test-SwSetupUnlinked -Path $path)) { $kept.Add((New-SwSetupKept -Path $path -Reason 'linked folder')) }
                        # With a log the folder is needed for the lines of this removal.
                        elseif ($env:SWEEPR_NO_OPLOG -ceq '1' -and (Test-SwSetupRealFolder -Path $path) -and
                            [System.IO.Directory]::GetFileSystemEntries($path).Count -eq 0) { Remove-SwSetupEntry -Path $path }
                    }
                }

                # What cannot be read or lies behind a link stays as it is; only a change that fails ends the run.
                $path = Get-SwSetupShortcutPath
                $shortcut = Get-SwSetupShortcutState -Folder $root
                if ($shortcut.Kept) { $kept.Add($shortcut.Kept) }
                elseif (-not $shortcut.Skip) {
                    $state = Remove-SwSetupShortcut -Folder $root
                    if ($state -eq 'Failed') { throw 'it cannot be removed' }
                    if ($state -eq 'Removed') { $result.Changed = $true }
                }
                $path = "the PATH entry of $root"
                $readable = $true
                try { $null = Get-SwSetupUserPath }
                catch { $readable = $false }
                if (-not $readable) { $kept.Add((New-SwSetupKept -Path 'the user PATH' -Reason 'cannot be read')) }
                else {
                    $state = Remove-SwSetupPathEntry -Folder $root
                    if ($state -eq 'Failed') { throw 'it cannot be removed' }
                    if ($state -eq 'Removed') { $result.Changed = $true }
                }

                if ($installed) {
                    $core = $true
                    $names = [string[]](@($list.Keys) + @($program | ForEach-Object { $_.Name }))
                    $swept = $false
                    $keepList = $false
                    foreach ($item in @($program | Where-Object { $_.Rank -gt 0 } | Sort-Object -Property Rank, Name)) {
                        # While sweepr.ps1 and the list are there the folder is an installation. The emptied
                        # folders go before that ends: a stop or a folder that stays must not leave a folder
                        # that no installation accepts.
                        if (-not $swept -and $item.Rank -ge 6) {
                            $swept = $true
                            $stuck = @(Remove-SwSetupEmptiedFolder -Root $root -Name $names)
                            if ($stuck.Count -gt 0) {
                                foreach ($problem in $stuck) { $failed.Add($problem) }
                                break
                            }
                        }
                        # Without the list a folder with a core file left would not count as an installation.
                        if ($keepList -and $item.Rank -eq $order.Count) { continue }
                        $path = $item.Path
                        try {
                            while ($true) {
                                try {
                                    $why = Remove-SwSetupOwnFile -Path $item.Path -Name $item.Name -List $list
                                    break
                                }
                                catch { if (-not (Wait-SwSetupRetry)) { throw } }
                            }
                            if ($why) { $kept.Add((New-SwSetupKept -Path $item.Path -Reason $why)) }
                            else { $done.Program++ }
                        }
                        catch {
                            $keepList = $true
                            $failed.Add([pscustomobject]@{ Path = $item.Path; Reason = Get-SwSetupReason -Problem $_ })
                        }
                    }
                    # Only what has appeared in the work area meanwhile can still be there.
                    $path = $root
                    foreach ($problem in @(Clear-SwSetupRemovalWork -Root $root)) { $failed.Add($problem) }
                }
            }
            finally { if ($lock) { Close-SwSetupLock -Lock $lock -Root $root -RemoveRoot $false } }

            if ($installed -and $failed.Count -eq 0) {
                try { Remove-SwSetupFolderIfEmpty -Path $root }
                catch {
                    # Windows keeps the folder while a terminal works in it; nothing of Sweepr is in it.
                    Write-SwDebug ('the program folder cannot be removed: ' + $_.Exception.Message)
                    $result.OnlyRootLeft = $true
                }
            }
        }
        catch { $failed.Add([pscustomobject]@{ Path = $path; Reason = Get-SwSetupReason -Problem $_ }) }
        $over = $true
    }
    finally {
        if ($done.Program -gt 0) { Write-SwOperation -Action 'REMOVED' -Path $root -Detail "program files: $($done.Program)" }
        if ($done.Cache -gt 0) { Write-SwOperation -Action 'REMOVED' -Path $Plan.Cache.Path -Detail 'cache' }
        if ($done.Settings -gt 0) { Write-SwOperation -Action 'REMOVED' -Path $settingsFolder -Detail "settings files: $($done.Settings)" }
        foreach ($item in $failed) { Write-SwOperation -Action 'FAILED' -Path $item.Path -Detail $item.Reason }
        # A stopped run returns nothing, so it says here what it has left.
        if (-not $over) { Write-SwSetupKeptEntry -Item $kept.ToArray() }
    }

    if ($done.Program -gt 0 -or $done.Cache -gt 0 -or $done.Settings -gt 0) { $result.Changed = $true }
    $result.Kept = $kept.ToArray()
    $result.Success = $failed.Count -eq 0
    if (-not $result.Success) {
        $next = 'Run the command again.'
        if ($core) { $next = 'Install Sweepr again, then run sw remove.' }
        $result.Message = @(foreach ($item in $failed) {
                'Sweepr was not removed completely: ' + ($item.Path -replace '\p{Cc}', ' ') + ': ' + $item.Reason + '. ' + $next
            }) -join "`n"
    }
    return $result
}

function Get-SwSetupRemovalRefusal {
    # Why sw remove does nothing with a folder of this kind, or $null.
    param([string]$Kind, [string]$Root)

    $shown = $Root -replace '\p{Cc}', ' '
    $data = [System.IO.Path]::Combine($shown, 'data')
    $managed = 'This copy of Sweepr is managed by a package manager. Run: '
    switch ($Kind) {
        'Installed' { return $null }
        'Clone' { return $null }
        'Portable' { return "Sweepr portable leaves nothing outside its folder. To remove it, delete $shown. Your settings and operation log are in $data." }
        'winget' { return $managed + 'winget uninstall brummilab.Sweepr' }
        'Scoop' { return $managed + 'scoop uninstall sweepr' }
        'Damaged' {
            return "$shown contains Sweepr files without a valid file list (sweepr-files.txt). If you unpacked the ZIP there, run install.ps1 " +
            'with another -InstallDir. Otherwise rename the folder, install again and copy your own files back. Nothing was changed.'
        }
        default { return "$shown contains no Sweepr installation. Nothing was changed." }
    }
}

function Write-SwSetupRemovalPreview {
    param($Plan)

    $lines = @(
        foreach ($file in @($Plan.ProgramFiles) + @($Plan.WorkFiles)) { "Would remove: $file" }
        foreach ($entry in $Plan.PathEntries) { "Would remove: the PATH entry $entry" }
        if ($Plan.Shortcut) { "Would remove: $($Plan.Shortcut)" }
        if ($Plan.Cache -and -not $Plan.Cache.Problem) {
            "Would remove: $($Plan.Cache.Path) (files: $($Plan.Cache.Files), $(Format-SwByteSize $Plan.Cache.Bytes))"
        }
        foreach ($file in $Plan.Settings) { "Would ask first: $file" }
        foreach ($item in @(Get-SwSetupKeptEntry -Plan $Plan) + @($Plan.KeptIntegration)) { "Would keep: $($item.Path) ($($item.Reason))" }
        if ($Plan.DataFolder) { "Your Sweepr data stays in $($Plan.DataFolder)." }
        'Dry run: nothing was changed.')
    foreach ($line in $lines) { Write-Host ($line -replace '\p{Cc}', ' ') }
}

function Read-SwSetupYes {
    # Asks a question on its own line. Only y means yes.
    param([string]$Question)

    Write-Host ($Question -replace '\p{Cc}', ' ')
    return [string]::Equals(([string](Read-Host)).Trim(), 'y', [System.StringComparison]::OrdinalIgnoreCase)
}

function Invoke-SwSetupRemoveMain {
    # sw remove for the program folder Root. Returns the exit code and never throws.
    param([string]$Root, [bool]$DryRun)

    $ErrorActionPreference = 'Stop'
    try {
        $dry = $DryRun -or (Test-SwSetupDryRunVariable)
        $message = Get-SwSetupSessionProblem
        if ($message) {
            Write-Host $message
            return 1
        }

        $folder = [System.IO.Path]::GetFullPath($Root)
        if ($folder.Length -gt [System.IO.Path]::GetPathRoot($folder).Length) { $folder = $folder.TrimEnd([char[]]@('\', '/')) }
        # As typed first: Scoop reaches its copy through a link, which the folder rules would refuse.
        $kind = Get-SwSetupFolderKind -Path $folder
        if ($kind -eq 'Portable' -or $kind -eq 'winget' -or $kind -eq 'Scoop') {
            Write-Host (Get-SwSetupRemovalRefusal -Kind $kind -Root $folder)
            return 1
        }
        # A Git clone is not touched, so the rules for a program folder do not concern it.
        if ($kind -ne 'Clone') {
            $target = Resolve-SwSetupTarget -Path $folder -ForRemoval
            if ($target.Problem) {
                Write-Host $target.Problem
                return 1
            }
            $folder = $target.Path
            if ((Read-SwSetupJournal -Root $folder).State -ne 'None') {
                if ($dry) {
                    Write-Host 'An interrupted update must be finished first. Run sw once, then try again. Nothing was changed.'
                    return 1
                }
                if ((Invoke-SwSetupRecovery -Root $folder) -ne 0) { return 1 }
                if ((Read-SwSetupJournal -Root $folder).State -ne 'None') {
                    Write-Host (Get-SwSetupRestMessage -Rest (Get-SwSetupRest -Root $folder))
                    return 1
                }
            }
            $kind = Get-SwSetupFolderKind -Path $folder
        }
        $message = Get-SwSetupRemovalRefusal -Kind $kind -Root $folder
        if ($message) {
            Write-Host $message
            return 1
        }

        $plan = Get-SwSetupRemovalPlan -Root $folder
        if ($plan.Problem) {
            Write-Host $plan.Problem
            return 1
        }
        if ($dry) {
            Write-SwSetupRemovalPreview -Plan $plan
            return 0
        }
        if (-not (Test-SwInteractiveOutput)) {
            Write-Host 'sw remove needs an interactive console. Preview with: sw remove --dry-run'
            return 1
        }
        $question = "Remove Sweepr from ${folder}? (y/N)"
        if ($plan.Kind -eq 'Clone') { $question = 'Remove the PATH entry, shortcut and cache of Sweepr? The Git clone stays. (y/N)' }
        if (-not (Read-SwSetupYes -Question $question)) {
            Write-Host 'Cancelled. Nothing was changed.'
            return 0
        }
        $removeSettings = $false
        if (@($plan.Settings).Count -gt 0) {
            $settings = [System.IO.Path]::GetDirectoryName($plan.Settings[0])
            $removeSettings = Read-SwSetupYes -Question "Remove your Sweepr settings in $settings too? (y/N)"
        }

        $result = Invoke-SwSetupRemoval -Plan $plan -RemoveSettings $removeSettings
        Write-SwSetupKeptEntry -Item $result.Kept
        if (-not $result.Success) {
            foreach ($line in $result.Message.Split("`n")) { Write-Host $line }
            return 1
        }
        $lines = @(
            if ($plan.DataFolder) { "Your Sweepr data stays in $($plan.DataFolder)." }
            if ($plan.Kind -eq 'Clone') {
                if ($result.CacheRemoved) { 'The PATH entry, shortcut and cache of Sweepr were removed.' }
                else { 'The PATH entry and shortcut of Sweepr were removed.' }
                "The Git clone was not touched: $folder"
            }
            else { 'Sweepr was removed.' }
            if ($result.OnlyRootLeft) { "The empty folder $folder is still open in another window. Delete it yourself." })
        foreach ($line in $lines) { Write-Host ($line -replace '\p{Cc}', ' ') }
        return 0
    }
    catch {
        Write-Host ('Sweepr was not removed: ' + (Get-SwSetupReason -Problem $_) + '.')
        return 1
    }
}
