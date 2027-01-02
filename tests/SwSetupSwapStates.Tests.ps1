# Sweepr - the state test of the swap (LB-11): the real sequence is ended after every change, then the
# recovery is ended after every change of its own, then it runs to the end. Also: rests of an earlier
# run, a file that becomes held at any point, two runs at the same time and a command that starts in the
# middle of a swap (LB-4, LB-12).
#
# The rule numbers in the test names (LB- and S-) number the rules and the safety invariants of the
# setup.
#
# What has to hold at the end of every run:
#   - exactly one complete version of the program, the old or the new one
#   - every file of your own at its place; every changed file at its place or in a kept folder
#   - no journal, nothing left in old or back
#
# Method: the calls that change the disk (Move-SwSetupEntry, Move-SwSetupFileOver, Remove-SwSetupEntry
# and the staging of the new version) are wrapped by functions of the same name that count. "The process
# ends after n changes" means: from then on every such call fails without doing anything, and the way back
# (Undo-SwSetupSwap) does nothing. The runs follow what install.ps1 does: recover, refuse while a journal
# is left, read kind and version, swap.
# The recovery of a stopped state runs once, and the folder is recorded before each of its changes: after
# a run has ended nothing changes any more, so these are the states an ended recovery leaves behind.
#
# Platform notes:
#   - Linux renames, replaces and deletes files that are open; Windows does not. A held file is therefore
#     emulated: a file is recognized by its content, which moves with it, and every call on it or on a
#     folder above it fails. The lock file can never be removed by a call.
#   - Everything happens in $TestDrive.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Utf8 = New-Object System.Text.UTF8Encoding($false)

    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'swap.ps1'))
    $script:SwSetupRetrySeconds = 1
    $script:SwSetupUndoSeconds = 5

    $script:Base = [System.IO.Path]::Combine([string]$TestDrive, 'states')
    $script:Root = [System.IO.Path]::Combine($script:Base, 'app')
    $script:Work = [System.IO.Path]::Combine($script:Root, '.sweepr-update')
    $script:FakeWindows = [System.IO.Path]::Combine($script:Base, 'machine')
    [void][System.IO.Directory]::CreateDirectory($script:Base)
    $script:Sim = $null

    $script:Real = @{}
    foreach ($name in 'Move-SwSetupEntry', 'Move-SwSetupFileOver', 'Remove-SwSetupEntry', 'Open-SwSetupLock', 'New-SwSetupStage', 'Undo-SwSetupSwap', 'Test-SwSetupFileFree') {
        $script:Real[$name] = (Get-Command -Name $name -CommandType Function -ErrorAction Stop).ScriptBlock
    }

    # ---------------------------------------------------------------- the simulated process

    function New-Sim([int]$DieAt = [int]::MaxValue) {
        return @{ Changes = 0; DieAt = $DieAt; Dead = $false; Busy = @{}; Hook = $null; BeforeLock = $null; Damage = $false; Damaged = $false
            MustExist = @(); Problems = (New-Object System.Collections.Generic.List[string]); FirstHit = -1
        }
    }
    function Stop-SimProcess { throw (New-Object System.IO.IOException('the process has ended')) }
    # FirstHit: the change at which a run first met a held file, or -1.
    function Test-Held($Sim, [string]$Path) {
        if ($null -eq $Sim -or $Sim.Busy.Count -eq 0) { return $false }
        $held = Test-HeldContent $Sim $Path
        if ($held -and $Sim.FirstHit -lt 0) { $Sim.FirstHit = $Sim.Changes - 1 }
        return $held
    }
    function Test-HeldContent($Sim, [string]$Path) {
        if ([System.IO.File]::Exists($Path)) { return $Sim.Busy.ContainsKey([System.IO.File]::ReadAllText($Path)) }
        if ([System.IO.Directory]::Exists($Path)) {
            foreach ($file in [System.IO.Directory]::GetFiles($Path, '*', [System.IO.SearchOption]::AllDirectories)) {
                if ([System.IO.Path]::GetFileName($file) -ne 'lock' -and $Sim.Busy.ContainsKey([System.IO.File]::ReadAllText($file))) { return $true }
            }
        }
        return $false
    }
    function Test-LockHeld {
        $file = [System.IO.Path]::Combine($script:Work, 'lock')
        if (-not [System.IO.File]::Exists($file)) { return $false }
        try { $stream = [System.IO.File]::Open($file, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None) }
        catch { return $true }
        $stream.Dispose()
        return $false
    }
    # Called before every change: the place where a run can end, or where something else can happen.
    function Step-Sim {
        $sim = $script:Sim
        if ($null -eq $sim) { return }
        if ($sim.Dead) { Stop-SimProcess }
        if ($null -ne $sim.Hook) { & $sim.Hook $sim }
        if ($sim.Changes -ge $sim.DieAt) { $sim.Dead = $true; Stop-SimProcess }
        $sim.Changes++
    }
    function Test-AfterChange([string]$Source, [string]$Destination) {
        $sim = $script:Sim
        if ($null -eq $sim) { return }
        if ($sim.Damage -and -not $sim.Damaged -and $Destination -eq [System.IO.Path]::Combine($script:Root, 'lib') -and $Source -eq [System.IO.Path]::Combine($script:Work, 'new', 'lib')) {
            [System.IO.File]::WriteAllText([System.IO.Path]::Combine($Destination, 'core', 'ui.ps1'), 'DAMAGED ui')
            $sim.Damaged = $true
        }
        foreach ($name in $sim.MustExist) {
            if (-not [System.IO.File]::Exists([System.IO.Path]::Combine($script:Root, $name))) { $sim.Problems.Add("$name was missing after $Source > $Destination (S-16)") }
        }
        if ($Destination -and $Destination.StartsWith([System.IO.Path]::Combine($script:Work, 'new') + [System.IO.Path]::DirectorySeparatorChar)) {
            foreach ($journal in 'swap.txt', 'undo.txt') {
                if ([System.IO.File]::Exists([System.IO.Path]::Combine($script:Work, $journal))) { $sim.Problems.Add("$Source was put into new while $journal was there (LB-1)") }
            }
        }
    }

    function Move-SwSetupEntry {
        param($Source, $Destination, $Seconds)
        Step-Sim
        if (Test-Held $script:Sim $Source) { throw (New-Object System.IO.IOException("in use: $Source")) }
        & $script:Real['Move-SwSetupEntry'] -Source $Source -Destination $Destination -Seconds $Seconds
        Test-AfterChange $Source $Destination
    }
    function Move-SwSetupFileOver {
        param($Source, $Destination, $Seconds)
        Step-Sim
        if ((Test-Held $script:Sim $Source) -or (Test-Held $script:Sim $Destination)) { throw (New-Object System.IO.IOException("in use: $Destination")) }
        & $script:Real['Move-SwSetupFileOver'] -Source $Source -Destination $Destination -Seconds $Seconds
        Test-AfterChange $Source $Destination
    }
    function Remove-SwSetupEntry {
        param($Path)
        if ([System.IO.Path]::GetFileName($Path) -eq 'lock') { throw (New-Object System.IO.IOException('in use: lock')) }
        Step-Sim
        if ([System.IO.File]::Exists($Path) -and (Test-Held $script:Sim $Path)) { throw (New-Object System.IO.IOException("in use: $Path")) }
        & $script:Real['Remove-SwSetupEntry'] -Path $Path
        Test-AfterChange $Path ''
    }
    function Test-SwSetupFileFree {
        param($Path)
        if (Test-Held $script:Sim $Path) { return $false }
        return (& $script:Real['Test-SwSetupFileFree'] -Path $Path)
    }
    function Open-SwSetupLock {
        param($Root)
        if ($null -ne $script:Sim -and $null -ne $script:Sim.BeforeLock) {
            $action = $script:Sim.BeforeLock
            $script:Sim.BeforeLock = $null
            & $action
        }
        return (& $script:Real['Open-SwSetupLock'] -Root $Root)
    }
    function Undo-SwSetupSwap {
        param($Root)
        if ($null -ne $script:Sim -and $script:Sim.Dead) { return [pscustomobject]@{ Success = $false; Message = ''; RouterReplaced = $false; Kept = [string[]]@() } }
        return (& $script:Real['Undo-SwSetupSwap'] -Root $Root)
    }
    # Staging counts as three changes: nothing written yet, half of it written, everything but the list.
    function New-SwSetupStage {
        param($Source, $Root, [string[]]$Tools)
        if ($null -ne $script:Sim -and $script:Sim.Dead) { Stop-SimProcess }
        & $script:Real['New-SwSetupStage'] -Source $Source -Root $Root -Tools $Tools
        $sim = $script:Sim
        if ($null -eq $sim) { return }
        $staged = [System.IO.Path]::Combine($Root, '.sweepr-update', 'new')
        $files = @([System.IO.Directory]::GetFiles($staged, '*', [System.IO.SearchOption]::AllDirectories) | Sort-Object { $_ -like '*sweepr-files.txt' }, { $_ })
        foreach ($point in 0, 1, 2) {
            if ($sim.Changes -eq $sim.DieAt) {
                $keep = @(0, [int]($files.Count / 2), ($files.Count - 1))[$point]
                for ($i = $keep; $i -lt $files.Count; $i++) { [System.IO.File]::Delete($files[$i]) }
                if ($point -eq 1) { [System.IO.File]::WriteAllText($files[$keep - 1], 'ha') }
                $sim.Dead = $true
                Stop-SimProcess
            }
            Step-Sim
        }
    }
    function Get-SwSetupKnownFolder { param([string]$Name) return [System.IO.Path]::Combine($script:FakeWindows, $Name) }

    # ---------------------------------------------------------------- program versions and trees

    function Join-Relative([string]$Base, [string]$Relative) {
        $parts = @($Base) + $Relative.Split('/')
        return [System.IO.Path]::Combine([string[]]$parts)
    }
    function Write-Text([string]$Path, [string]$Text) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Text, $script:Utf8)
    }
    function Get-TextHash([string]$Text) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { return ([System.BitConverter]::ToString($sha.ComputeHash($script:Utf8.GetBytes($Text))) -replace '-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
    }
    # The program files of one version. One file exists only in this version, so units add and drop it.
    function Get-Version([string]$Tag, [string]$Number) {
        $files = [ordered]@{
            'sweepr.ps1' = "$Tag router"; 'install.ps1' = "$Tag install"; 'VERSION' = $Number; 'bin/clean.ps1' = "$Tag clean"
            'bin/analyze.exe' = "$Tag analyze"; 'lib/core/base.ps1' = "$Tag base"; 'lib/core/ui.ps1' = "$Tag ui"; 'lib/setup/recovery.ps1' = "$Tag recovery"
        }
        if ($Tag -eq 'v1') { $files['NOTICE.md'] = 'v1 notice' }
        if ($Tag -eq 'v2') { $files['LICENSE'] = 'v2 license' }
        return $files
    }
    function New-Source([string]$Tag, [string]$Number) {
        $folder = [System.IO.Path]::Combine($script:Base, "source-$Tag")
        $files = Get-Version $Tag $Number
        foreach ($name in $files.Keys) { Write-Text (Join-Relative $folder $name) $files[$name] }
        return [pscustomobject]@{ Folder = $folder; Files = $files }
    }

    $script:Own = [ordered]@{
        'bin/mein.ps1' = 'FOREIGN mein'; 'notizen.txt' = 'FOREIGN notes'; 'data/settings.json' = 'FOREIGN data'
        'lib/meins/a.txt' = 'FOREIGN lib'; 'lib/core/eigen.ps1' = 'FOREIGN core'; 'operations.log' = 'FOREIGN log'
    }
    # Changed files are listed with their original content.
    $script:Changed = [ordered]@{ 'lib/core/ui.ps1' = 'CHANGED ui'; 'sweepr.ps1' = 'CHANGED router' }

    function Reset-Root {
        if ([System.IO.Directory]::Exists($script:Root)) { [System.IO.Directory]::Delete($script:Root, $true) }
    }
    # Builds an installation and returns its state. Without: program files that are missing.
    function New-Start {
        param([switch]$Empty, [string[]]$Without = @(), [switch]$Unchanged)
        Reset-Root
        if ($Empty) { return (Save-State) }
        $files = Get-Version 'v1' '1.0.0'
        $files['sw.cmd'] = 'old launcher'
        $files['sweepr.cmd'] = 'old launcher'
        foreach ($name in $files.Keys) { Write-Text (Join-Relative $script:Root $name) $files[$name] }
        $names = [string[]]@($files.Keys)
        [System.Array]::Sort($names, [System.StringComparer]::Ordinal)
        Write-Text (Join-Relative $script:Root 'sweepr-files.txt') ((@($names | ForEach-Object { (Get-TextHash $files[$_]) + '  ' + $_ }) -join "`n") + "`n")
        foreach ($name in $script:Own.Keys) { Write-Text (Join-Relative $script:Root $name) $script:Own[$name] }
        if (-not $Unchanged) { foreach ($name in $script:Changed.Keys) { if ($Without -notcontains $name) { Write-Text (Join-Relative $script:Root $name) $script:Changed[$name] } } }
        foreach ($name in $Without) { [System.IO.File]::Delete((Join-Relative $script:Root $name)) }
        return (Save-State)
    }

    # ---------------------------------------------------------------- state of the program folder

    function Get-Relative([string]$Path) { return $Path.Substring($script:Root.Length + 1).Replace('\', '/') }
    function Save-State {
        if (-not [System.IO.Directory]::Exists($script:Root)) { return $null }
        $folders = New-Object System.Collections.Generic.List[string]
        $files = @{}
        foreach ($folder in [System.IO.Directory]::GetDirectories($script:Root, '*', [System.IO.SearchOption]::AllDirectories)) { $folders.Add((Get-Relative $folder)) }
        foreach ($file in [System.IO.Directory]::GetFiles($script:Root, '*', [System.IO.SearchOption]::AllDirectories)) {
            $relative = Get-Relative $file
            if ($relative -ne '.sweepr-update/lock') { $files[$relative] = [System.IO.File]::ReadAllText($file) }
        }
        return [pscustomobject]@{ Folders = $folders.ToArray(); Files = $files }
    }
    # Writes only what differs from what is there: creating files is what takes the time on Windows.
    function Restore-State($State) {
        if ($null -eq $State) { Reset-Root; return }
        [void][System.IO.Directory]::CreateDirectory($script:Root)
        $there = @{}
        foreach ($file in [System.IO.Directory]::GetFiles($script:Root, '*', [System.IO.SearchOption]::AllDirectories)) {
            $relative = Get-Relative $file
            if (-not $State.Files.ContainsKey($relative)) { [System.IO.File]::Delete($file) }
            elseif ([System.IO.File]::ReadAllText($file) -ceq $State.Files[$relative]) { $there[$relative] = $true }
        }
        $folders = @{}
        foreach ($folder in $State.Folders) { $folders[$folder] = $true }
        $extra = @([System.IO.Directory]::GetDirectories($script:Root, '*', [System.IO.SearchOption]::AllDirectories) | Where-Object { -not $folders.ContainsKey((Get-Relative $_)) })
        # A folder is empty once the deeper ones are gone.
        foreach ($folder in @($extra | Sort-Object -Property Length -Descending)) { [System.IO.Directory]::Delete($folder, $false) }
        foreach ($folder in $State.Folders) { [void][System.IO.Directory]::CreateDirectory((Join-Relative $script:Root $folder)) }
        foreach ($name in $State.Files.Keys) {
            if (-not $there.ContainsKey($name)) { [System.IO.File]::WriteAllText((Join-Relative $script:Root $name), $State.Files[$name], $script:Utf8) }
        }
    }
    # Text of a state, without the timestamps of kept folders.
    function Get-Signature($State, [switch]$FilesOnly) {
        if ($null -eq $State) { return '<no folder>' }
        $items = New-Object System.Collections.Generic.List[string]
        if (-not $FilesOnly) { foreach ($folder in $State.Folders) { $items.Add(($folder -replace '^kept-[\d-]+', 'kept') + '/') } }
        foreach ($name in $State.Files.Keys) { $items.Add(($name -replace '^kept-[\d-]+', 'kept') + '=' + $State.Files[$name]) }
        return (@($items.ToArray() | Sort-Object) -join '|')
    }
    # The program: every file outside the work folder and the kept folders that is not one of your own.
    function Get-ProgramSignature($State) {
        if ($null -eq $State) { return '' }
        return (@($State.Files.Keys | Where-Object { $_ -notmatch '^(\.sweepr-update|kept-[^/]+)/' -and -not $script:Own.Contains($_) } | Sort-Object |
                    ForEach-Object { $_ + '=' + $State.Files[$_] }) -join '|')
    }
    # The problems of an end state. Programs: the program signatures that are allowed. Keep: changed content by path.
    function Get-Problems {
        param($Start, [string[]]$Programs, [object[]]$Keep)
        $state = Save-State
        $problems = New-Object System.Collections.Generic.List[string]
        $program = Get-ProgramSignature $state
        if ($Programs -cnotcontains $program) { $problems.Add("not one complete version: $program") }
        if ($null -ne $Start) {
            foreach ($name in $script:Own.Keys) {
                if ($Start.Files.ContainsKey($name) -and ($null -eq $state -or [string]$state.Files[$name] -cne $script:Own[$name])) { $problems.Add("your file $name is gone or changed") }
            }
        }
        foreach ($item in $Keep) {
            $found = $false
            if ($null -ne $state) {
                foreach ($name in $state.Files.Keys) {
                    if (($name -ceq $item.Path -or $name -cmatch ('^kept-[\d-]+/' + [regex]::Escape($item.Path) + '$')) -and $state.Files[$name] -ceq $item.Content) { $found = $true; break }
                }
            }
            if (-not $found) { $problems.Add("the changed file $($item.Path) ($($item.Content)) is gone") }
        }
        if ($null -ne $state) {
            foreach ($name in $state.Files.Keys) { if ($name -match '^\.sweepr-update/((swap|undo|cleanup)\.txt$|old/|back/)') { $problems.Add("left over: $name") } }
        }
        return $problems.ToArray()
    }
    function Get-Keep($Start) {
        if ($null -eq $Start) { return }
        foreach ($name in $script:Changed.Keys) {
            if ($Start.Files.ContainsKey($name) -and $Start.Files[$name] -ceq $script:Changed[$name]) { [pscustomobject]@{ Path = $name; Content = $script:Changed[$name] } }
        }
    }

    # ---------------------------------------------------------------- runs

    # What install.ps1 does with an existing program folder.
    function Invoke-Install($Source) {
        $repair = Repair-SwSetup -Root $script:Root
        if ((Read-SwSetupJournal -Root $script:Root).State -ne 'None') {
            return [pscustomobject]@{ Success = $false; Message = [string]$repair.Message; Pending = $false; Refused = 'journal' }
        }
        $kind = Get-SwSetupFolderKind -Path $script:Root
        $version = Get-SwSetupVersion -Root $script:Root
        $result = Invoke-SwSetupSwap -Source $Source.Folder -Root $script:Root -Tools @('analyze') -Kind $kind -Version $version
        return [pscustomobject]@{ Success = [bool]$result.Success; Message = [string]$result.Message; Pending = [bool]$result.Pending; Refused = '' }
    }
    function Invoke-In($Sim, [scriptblock]$Action) {
        $before = $script:Sim
        $script:Sim = $Sim
        try { return (& $Action) }
        finally { $script:Sim = $before }
    }
    # The program after an install that is not interrupted.
    function Get-Reference($Start, $Source) {
        Restore-State $Start
        $result = Invoke-Install $Source
        if (-not $result.Success) { throw "the reference install failed: $($result.Message)" }
        return (Get-ProgramSignature (Save-State))
    }
    # Runs the recovery to the end and returns what is wrong with it.
    function Complete-Recovery {
        $found = @()
        $last = Invoke-In $null { Repair-SwSetup -Root $script:Root }
        if (@('Idle', 'Undone', 'Finished') -notcontains [string]$last.State) { $found += "the recovery ends with $($last.State): $($last.Message)" }
        $again = Invoke-In $null { Repair-SwSetup -Root $script:Root }
        if ([string]$again.State -ne 'Idle') { $found += "a further recovery is $($again.State)" }
        return $found
    }

    # Records the state of the program folder, once per distinct state.
    function Add-Snapshot {
        $state = Save-State
        $key = Get-Signature $state
        if (-not $script:Snapshots.Contains($key)) { $script:Snapshots[$key] = $state }
    }
    # What another installation can stumble over: the files outside the kept folders, which no run reads,
    # and what lies directly in the work area. Without a journal all of it is disposable and removed as a
    # whole, so how far an entry was emptied before does not matter.
    function Get-EndKey($State) {
        if ($null -eq $State) { return '<no folder>' }
        $files = @($State.Files.Keys | Where-Object { $_ -notmatch '^(\.sweepr-update|kept-[^/]+)/' } | Sort-Object | ForEach-Object { $_ + '=' + $State.Files[$_] })
        $work = @(@($State.Folders) + @($State.Files.Keys) | Where-Object { $_ -match '^\.sweepr-update(/[^/]+)?$' } | Sort-Object -Unique)
        return ($files -join '|') + '#' + ($work -join '|')
    }

    # Ends the install after every change n. The recovery of that state then runs once, and the folder is
    # recorded before each of its changes: once a run has ended nothing changes any more, so these are
    # the states a recovery leaves that ends after m changes. From each of them the recovery runs to the end.
    function Invoke-StateSearch {
        param($Start, $Source, [switch]$Damage, [string[]]$MustExist = @())
        $old = Get-ProgramSignature $Start
        $new = Get-Reference $Start $Source
        $keep = @(Get-Keep $Start)
        $failures = New-Object System.Collections.Generic.List[string]
        $seenInstall = @{}
        $seenRecovery = @{}
        $seenEnd = @{}
        $outcomes = @{}
        $recoveryChanges = 0
        $n = 0
        while ($true) {
            Restore-State $Start
            $sim = New-Sim -DieAt $n
            $sim.Damage = [bool]$Damage
            $sim.MustExist = $MustExist
            $result = Invoke-In $sim { Invoke-Install $Source }
            foreach ($problem in $sim.Problems) { $failures.Add("n=${n}: $problem") }
            if (-not $sim.Dead) {
                if ($result.Success -eq [bool]$Damage) { $failures.Add("the whole run reports Success $($result.Success): $($result.Message)") }
            }
            $stopped = Save-State
            $expected = $keep
            if ($sim.Damaged) { $expected = @($keep) + @([pscustomobject]@{ Path = 'lib/core/ui.ps1'; Content = 'DAMAGED ui' }) }
            $key = "$($sim.Damaged)#" + (Get-Signature $stopped)
            if (-not $seenInstall.ContainsKey($key)) {
                $seenInstall[$key] = $true
                Restore-State $stopped
                $script:Snapshots = [ordered]@{}
                $second = New-Sim -DieAt 200
                $second.MustExist = $MustExist
                $second.Hook = { param($Sim) Add-Snapshot }
                [void](Invoke-In $second { Repair-SwSetup -Root $script:Root })
                Add-Snapshot
                $recoveryChanges += $second.Changes
                if ($second.Dead) { $failures.Add("n=${n}: the recovery does not come to an end") }
                foreach ($problem in $second.Problems) { $failures.Add("n=${n}, in the recovery: $problem") }
                $m = -1
                foreach ($halfway in @($script:Snapshots.Values)) {
                    $m++
                    $halfwayKey = "$($sim.Damaged)#" + (Get-Signature $halfway)
                    if ($seenRecovery.ContainsKey($halfwayKey)) { continue }
                    $seenRecovery[$halfwayKey] = $true
                    Restore-State $halfway
                    $found = @(Complete-Recovery) + @(Get-Problems -Start $Start -Programs @($old, $new) -Keep $expected)
                    foreach ($problem in $found) { $failures.Add("n=$n, recovery ended at its state ${m}: $problem") }
                    $end = Save-State
                    $program = Get-ProgramSignature $end
                    if ($program -ceq $old) { $outcomes['old'] = $true }
                    if ($program -ceq $new) { $outcomes['new'] = $true }
                    # The next installation works from every end state.
                    $endKey = "$($sim.Damaged)#" + (Get-EndKey $end)
                    if (-not $seenEnd.ContainsKey($endKey)) {
                        $seenEnd[$endKey] = $true
                        $next = Invoke-In $null { Invoke-Install $Source }
                        if (-not $next.Success) { $failures.Add("n=$n, state ${m}: the next install fails: $($next.Message)") }
                        foreach ($problem in (Get-Problems -Start $Start -Programs @($new) -Keep $expected)) { $failures.Add("n=$n, state $m, next install: $problem") }
                    }
                }
            }
            if (-not $sim.Dead) { break }
            $n++
            if ($n -gt 200) { $failures.Add('the install does not come to an end'); break }
            if ($failures.Count -gt 20) { break }
        }
        return [pscustomobject]@{ Failures = $failures.ToArray(); Changes = $n; RecoveryChanges = $recoveryChanges; Outcomes = @($outcomes.Keys | Sort-Object) }
    }
    function Format-Failures($Failures) { return (@($Failures | Select-Object -First 8) -join "`n") }

    $script:V2 = New-Source 'v2' '2.0.0'
    $script:V3 = New-Source 'v3' '3.0.0'
    $script:V1b = New-Source 'v1b' '1.0.0'
}

Describe 'The reference runs of the state test (LB-11)' {
    It 'Brings the new version with its launchers and list, and keeps what was changed' {
        $start = New-Start
        $program = Get-Reference $start $script:V2
        $state = Save-State
        $names = @($program.Split('|') | ForEach-Object { $_.Substring(0, $_.IndexOf('=')) })
        $names | Should -Be @(@($script:V2.Files.Keys) + @('sw.cmd', 'sweepr.cmd', 'sweepr-files.txt') | Sort-Object)
        foreach ($name in $script:V2.Files.Keys) { $state.Files[$name] | Should -BeExactly $script:V2.Files[$name] }
        foreach ($line in $state.Files['sweepr-files.txt'].TrimEnd("`n").Split("`n")) { $line.Substring(0, 64) | Should -BeExactly (Get-TextHash $state.Files[$line.Substring(66)]) }
        $state.Files['sw.cmd'] | Should -Not -Be 'old launcher'
        @(Get-Problems -Start $start -Programs @($program) -Keep @(Get-Keep $start)) | Should -BeNullOrEmpty
    }
}

Describe 'Every interruption of the swap and of its recovery (LB-10, LB-11, S-1, S-16)' {
    It 'Update from an older version' {
        $found = Invoke-StateSearch -Start (New-Start) -Source $script:V2 -MustExist @('sweepr.ps1', 'sw.cmd')
        $found.Failures.Count | Should -Be 0 -Because (Format-Failures $found.Failures)
        $found.Changes | Should -BeGreaterThan 25
        $found.RecoveryChanges | Should -BeGreaterThan 100
        $found.Outcomes | Should -Be @('new', 'old')
    }

    It 'Update with a new file that arrives damaged' {
        $found = Invoke-StateSearch -Start (New-Start) -Source $script:V2 -Damage -MustExist @('sweepr.ps1', 'sw.cmd')
        $found.Failures.Count | Should -Be 0 -Because (Format-Failures $found.Failures)
        $found.Changes | Should -BeGreaterThan 20
        $found.Outcomes | Should -Be @('old')
    }

    It 'Repair with the same version' {
        $found = Invoke-StateSearch -Start (New-Start) -Source $script:V1b -MustExist @('sweepr.ps1', 'sw.cmd')
        $found.Failures.Count | Should -Be 0 -Because (Format-Failures $found.Failures)
        $found.Changes | Should -BeGreaterThan 25
        $found.Outcomes | Should -Be @('new', 'old')
    }

    It 'New installation' {
        $found = Invoke-StateSearch -Start (New-Start -Empty) -Source $script:V2
        $found.Failures.Count | Should -Be 0 -Because (Format-Failures $found.Failures)
        $found.Changes | Should -BeGreaterThan 10
        $found.Outcomes | Should -Be @('new', 'old')
    }

    It 'Installation whose sweepr.ps1 is missing' {
        $found = Invoke-StateSearch -Start (New-Start -Without 'sweepr.ps1') -Source $script:V2 -MustExist @('sw.cmd')
        $found.Failures.Count | Should -Be 0 -Because (Format-Failures $found.Failures)
        $found.Changes | Should -BeGreaterThan 25
        $found.Outcomes | Should -Be @('new', 'old')
    }
}

Describe 'Something that appears where a unit is missing after a stop (LB-7, LB-8, LB-10, S-1, S-4)' {
    # Ends the update after every change n and the recovery after every change of its own. Where one of
    # the units is not at its place then, a file or a link appears there before the next run, and a
    # folder that is waiting in back\ gets a file of your own. States that differ only in the content of
    # files count once.
    BeforeAll {
        $script:Outside = [System.IO.Path]::Combine($script:Base, 'outside')
        $script:Units = @('lib', 'bin', 'VERSION', 'install.ps1', 'sweepr-files.txt', 'LICENSE', 'NOTICE.md')

        # "path" to content of everything below a folder; links are reported and not entered.
        function script:Get-Tree([string]$Folder) {
            $found = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::Ordinal)
            $pending = New-Object System.Collections.Generic.Stack[string]
            if ([System.IO.Directory]::Exists($Folder)) { $pending.Push($Folder) }
            while ($pending.Count -gt 0) {
                foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($pending.Pop())) {
                    $relative = $entry.Substring($Folder.Length + 1).Replace('\', '/')
                    if ($relative -eq '.sweepr-update/lock') { continue }
                    if (([System.IO.File]::GetAttributes($entry) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { $found[$relative] = '<link>' }
                    elseif ([System.IO.Directory]::Exists($entry)) { $pending.Push($entry) }
                    else { $found[$relative] = [System.IO.File]::ReadAllText($entry) }
                }
            }
            return , $found
        }
        # A recursive delete is never asked to deal with a link.
        function script:Remove-Links {
            $tree = Get-Tree $script:Root
            foreach ($name in @($tree.Keys | Where-Object { $tree[$_] -ceq '<link>' })) { & $script:Real['Remove-SwSetupEntry'] -Path (Join-Relative $script:Root $name) }
        }
        function script:Add-Appeared([string]$Path, [string]$Kind) {
            if ($Kind -eq 'a file') { Write-Text $Path 'APPEARED'; return }
            $target = $script:Outside
            if ($Kind -eq 'a link without a target') { $target = [System.IO.Path]::Combine($script:Base, 'gone') }
            [void][System.IO.Directory]::CreateDirectory($target)
            $type = 'SymbolicLink'
            if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) { $type = 'Junction' }
            [void](New-Item -ItemType $type -Path $Path -Target $target)
            if ($Kind -eq 'a link without a target') { [System.IO.Directory]::Delete($target) }
        }
        # Which units are missing, and where else each of them is.
        function script:Get-Shape($State) {
            $here = @{}
            foreach ($name in @($State.Files.Keys) + @($State.Folders)) { $here[$name] = $true }
            $journal = @('swap.txt', 'undo.txt', 'cleanup.txt' | Where-Object { $here.ContainsKey(".sweepr-update/$_") })
            $missing = @()
            $places = foreach ($unit in $script:Units) {
                $bits = foreach ($place in '', '.sweepr-update/new/', '.sweepr-update/old/', '.sweepr-update/back/') { [int]$here.ContainsKey($place + $unit) }
                if ($journal.Count -gt 0 -and $bits[0] -eq 0 -and ($bits[1] + $bits[2] + $bits[3]) -gt 0) { $missing += $unit }
                $bits -join ''
            }
            $router = foreach ($name in 'new/sweepr.ps1', 'copy/sweepr.ps1', 'new/sw.cmd', 'copy/sw.cmd') { [int]$here.ContainsKey(".sweepr-update/$name") }
            return [pscustomobject]@{ Missing = $missing; Journal = ($journal -join ','); Key = ($journal -join ',') + ' ' + ($places -join ' ') + ' ' + ($router -join '') }
        }
        function script:Get-AppearedProblems($Start, [string[]]$Programs, [object[]]$Keep, [string]$Unit, [string]$Kind, [bool]$Mine) {
            $problems = New-Object System.Collections.Generic.List[string]
            $tree = Get-Tree $script:Root
            $content = '<link>'
            if ($Kind -eq 'a file') { $content = 'APPEARED' }
            $at = @($tree.Keys | Where-Object { ($_ -ceq $Unit -or $_ -cmatch ('^kept-[\d-]+/' + [regex]::Escape($Unit) + '$')) -and $tree[$_] -ceq $content })
            if ($at.Count -ne 1) { $problems.Add("what appeared is gone") }
            $outside = Get-Tree $script:Outside
            if ($outside.Count -ne 1 -or [string]$outside['there.txt'] -cne 'outside') { $problems.Add("the link target changed: $($outside.Keys -join ' ')") }
            $program = @($tree.Keys | Where-Object { $_ -cnotmatch '^(\.sweepr-update|kept-[^/]+)/' -and -not $script:Own.Contains($_) -and -not ($_ -ceq $Unit -and $tree[$_] -ceq $content) } |
                    Sort-Object | ForEach-Object { $_ + '=' + $tree[$_] }) -join '|'
            if ($Programs -cnotcontains $program) { $problems.Add("not one complete version: $program") }
            foreach ($name in $script:Own.Keys) { if ([string]$tree[$name] -cne $script:Own[$name]) { $problems.Add("your file $name is gone or changed") } }
            foreach ($item in $Keep) {
                if (@($tree.Keys | Where-Object { ($_ -ceq $item.Path -or $_ -cmatch ('^kept-[\d-]+/' + [regex]::Escape($item.Path) + '$')) -and $tree[$_] -ceq $item.Content }).Count -eq 0) {
                    $problems.Add("the changed file $($item.Path) is gone")
                }
            }
            if ($Mine -and @($tree.Keys | Where-Object { $_ -cmatch ('^kept-[\d-]+/' + [regex]::Escape($Unit) + '/mein\.txt$') -and $tree[$_] -ceq 'FOREIGN later' }).Count -ne 1) {
                $problems.Add("your file in the folder that was set aside is not kept")
            }
            foreach ($name in $tree.Keys) { if ($name -match '^\.sweepr-update/((swap|undo|cleanup)\.txt$|old/|back/)') { $problems.Add("left over: $name") } }
            return $problems.ToArray()
        }
    }

    It 'Keeps it, completes one version and leaves every link target alone' {
        $start = New-Start
        $old = Get-ProgramSignature $start
        $new = Get-Reference $start $script:V2
        $keep = @(Get-Keep $start)

        # Collect first: one state of every shape that has a unit missing.
        $states = [ordered]@{}
        $looked = @{}
        $n = 0
        while ($n -le 200) {
            Restore-State $start
            $sim = New-Sim -DieAt $n
            [void](Invoke-In $sim { Invoke-Install $script:V2 })
            $stopped = Save-State
            # The same stopped state has the same recovery.
            $key = Get-Signature $stopped
            if (-not $looked.ContainsKey($key)) {
                $looked[$key] = $true
                $script:Snapshots = [ordered]@{}
                $second = New-Sim -DieAt 200
                $second.Hook = { param($Sim) Add-Snapshot }
                [void](Invoke-In $second { Repair-SwSetup -Root $script:Root })
                foreach ($state in @($stopped) + @($script:Snapshots.Values)) {
                    $shape = Get-Shape $state
                    if ($shape.Missing.Count -gt 0 -and -not $states.Contains($shape.Key)) { $states[$shape.Key] = [pscustomobject]@{ State = $state; Missing = $shape.Missing; Journal = $shape.Journal; N = $n } }
                }
            }
            if (-not $sim.Dead) { break }
            $n++
        }

        $failures = New-Object System.Collections.Generic.List[string]
        $tried = @{}
        foreach ($found in @($states.Values)) {
            foreach ($unit in $found.Missing) {
                foreach ($kind in 'a file', 'a link without a target', 'a link to a folder') {
                    # A plain file of this name counts as the list of Sweepr.
                    if ($unit -eq 'sweepr-files.txt' -and $kind -eq 'a file') { continue }
                    Restore-State $found.State
                    if ([System.IO.Directory]::Exists($script:Outside)) { [System.IO.Directory]::Delete($script:Outside, $true) }
                    Write-Text ([System.IO.Path]::Combine($script:Outside, 'there.txt')) 'outside'
                    Add-Appeared (Join-Relative $script:Root $unit) $kind
                    $aside = Join-Relative $script:Root ".sweepr-update/back/$unit"
                    $mine = [System.IO.Directory]::Exists($aside)
                    if ($mine) { Write-Text ([System.IO.Path]::Combine($aside, 'mein.txt')) 'FOREIGN later' }

                    $last = Invoke-In $null { Repair-SwSetup -Root $script:Root }
                    if (@('Idle', 'Undone', 'Finished') -notcontains [string]$last.State) { $last = Invoke-In $null { Repair-SwSetup -Root $script:Root } }
                    $problems = @()
                    if (@('Idle', 'Undone', 'Finished') -notcontains [string]$last.State) { $problems += "the recovery ends with $($last.State): $($last.Message)" }
                    $problems += @(Get-AppearedProblems -Start $start -Programs @($old, $new) -Keep $keep -Unit $unit -Kind $kind -Mine $mine)
                    foreach ($problem in $problems) { $failures.Add("n=$($found.N), $($found.Journal), $kind at ${unit}: $problem") }
                    Remove-Links
                    $tried["$unit, $kind, mine=$mine"] = $true
                }
            }
            if ($failures.Count -gt 40) { break }
        }
        $failures.Count | Should -Be 0 -Because (Format-Failures $failures)
        foreach ($expected in 'lib, a link to a folder, mine=True', 'bin, a link without a target, mine=True', 'lib, a file, mine=False', 'VERSION, a file, mine=False',
            'LICENSE, a link to a folder, mine=False', 'NOTICE.md, a file, mine=False') {
            $tried.ContainsKey($expected) | Should -BeTrue -Because "$expected is among the cases"
        }
    }
}

Describe 'A file changed by hand after a stop (LB-7, S-1)' {
    # Ends the update after every change n, changes one file of the program by hand, then ends the
    # recovery after every change of its own and runs it to the end.
    It 'Keeps the change of <Name> wherever the update and the recovery stopped' -ForEach @(
        @{ Name = 'sweepr.ps1' }
        @{ Name = 'sw.cmd' }
        @{ Name = 'lib/core/ui.ps1' }
    ) {
        $start = New-Start -Unchanged
        $old = Get-ProgramSignature $start
        $new = Get-Reference $start $script:V2
        $mine = "$Name=EDITED by hand"
        $failures = New-Object System.Collections.Generic.List[string]
        $seen = @{}
        $recovered = @{}
        $edits = 0
        $n = 0
        while ($n -le 200) {
            Restore-State $start
            $sim = New-Sim -DieAt $n
            [void](Invoke-In $sim { Invoke-Install $script:V2 })
            $stopped = Save-State
            if ($null -ne $stopped -and $stopped.Files.ContainsKey($Name)) {
                $stopped.Files[$Name] = 'EDITED by hand'
                if (-not $seen.ContainsKey((Get-Signature $stopped))) {
                    $seen[(Get-Signature $stopped)] = $true
                    $edits++
                    Restore-State $stopped
                    $script:Snapshots = [ordered]@{}
                    $second = New-Sim -DieAt 200
                    $second.Hook = { param($Sim) Add-Snapshot }
                    [void](Invoke-In $second { Repair-SwSetup -Root $script:Root })
                    Add-Snapshot
                    $m = -1
                    foreach ($halfway in @($script:Snapshots.Values)) {
                        $m++
                        # The recoveries of two stopped states pass through the same states.
                        $halfwayKey = Get-Signature $halfway
                        if ($recovered.ContainsKey($halfwayKey)) { continue }
                        $recovered[$halfwayKey] = $true
                        Restore-State $halfway
                        $found = @(Complete-Recovery)
                        $end = Save-State
                        $entries = @((Get-ProgramSignature $end).Split('|'))
                        $allowed = @($old, $new)
                        # Where the change stayed in place, the rest has to be one version.
                        if ($entries -ccontains $mine) {
                            $entries = @($entries | Where-Object { -not $_.StartsWith("$Name=") })
                            $allowed = @($allowed | ForEach-Object { @($_.Split('|') | Where-Object { -not $_.StartsWith("$Name=") }) -join '|' })
                        }
                        if ($allowed -cnotcontains ($entries -join '|')) { $found += "not one complete version: $($entries -join '|')" }
                        $there = @($end.Files.Keys | Where-Object { ($_ -ceq $Name -or $_ -cmatch ('^kept-[\d-]+/' + [regex]::Escape($Name) + '$')) -and $end.Files[$_] -ceq 'EDITED by hand' })
                        if ($there.Count -eq 0) { $found += 'the change is gone' }
                        foreach ($problem in $found) { $failures.Add("n=$n, recovery ended at its state ${m}: $problem") }
                    }
                }
            }
            if (-not $sim.Dead -or $failures.Count -gt 20) { break }
            $n++
        }
        $failures.Count | Should -Be 0 -Because (Format-Failures $failures)
        $edits | Should -BeGreaterThan 5
    }
}

Describe 'A rest of an earlier update (LB-3)' {
    BeforeAll {
        $script:First = New-Start
        $script:Second = Get-Reference $script:First $script:V2
        $result = Invoke-Install $script:V3
        if (-not $result.Success) { throw "the reference install failed: $($result.Message)" }
        $script:Third = Get-ProgramSignature (Save-State)

        # An update after which bin\mein.ps1 cannot be moved back: it becomes held once the tidying starts.
        Restore-State $script:First
        $sim = New-Sim
        $sim.Hook = { param($Sim) if ([System.IO.File]::Exists([System.IO.Path]::Combine($script:Work, 'cleanup.txt'))) { $Sim.Busy['FOREIGN mein'] = $true } }
        $script:FirstResult = Invoke-In $sim { Invoke-Install $script:V2 }
        $script:Rest = Save-State
    }

    It 'The first update succeeds with its rest left behind' {
        $script:FirstResult.Success | Should -BeTrue
        $script:FirstResult.Pending | Should -BeTrue
        $script:Rest.Files['.sweepr-update/old/bin/mein.ps1'] | Should -BeExactly 'FOREIGN mein'
        $script:Rest.Files.ContainsKey('.sweepr-update/cleanup.txt') | Should -BeTrue
        $script:Rest.Files['sweepr.ps1'] | Should -BeExactly 'v2 router'
    }

    It 'A second update is refused while the file is held and leaves bin as it is' {
        Restore-State $script:Rest
        $sim = New-Sim
        $sim.Busy['FOREIGN mein'] = $true
        $result = Invoke-In $sim { Invoke-Install $script:V3 }
        $result.Success | Should -BeFalse
        $state = Save-State
        foreach ($name in 'bin/clean.ps1', 'bin/analyze.exe') { $state.Files[$name] | Should -BeExactly $script:Rest.Files[$name] }
        $state.Files['sweepr.ps1'] | Should -BeExactly 'v2 router'
        $state.Files['.sweepr-update/old/bin/mein.ps1'] | Should -BeExactly 'FOREIGN mein'
    }

    It 'Succeeds with the second update once the file is free' {
        Restore-State $script:Rest
        $result = Invoke-In (New-Sim) { Invoke-Install $script:V3 }
        $result.Success | Should -BeTrue
        @(Get-Problems -Start $script:First -Programs @($script:Third) -Keep @(Get-Keep $script:First)) | Should -BeNullOrEmpty
    }

    It 'Loses nothing when the second update ends after any change, with the file <State>' -ForEach @(
        @{ State = 'held'; Held = $true }
        @{ State = 'free'; Held = $false }
    ) {
        $failures = New-Object System.Collections.Generic.List[string]
        $keep = @(Get-Keep $script:First)
        $n = 0
        while ($n -le 200) {
            Restore-State $script:Rest
            $sim = New-Sim -DieAt $n
            if ($Held) { $sim.Busy['FOREIGN mein'] = $true }
            [void](Invoke-In $sim { Invoke-Install $script:V3 })
            foreach ($problem in (@(Complete-Recovery) + @(Get-Problems -Start $script:First -Programs @($script:Second, $script:Third) -Keep $keep))) { $failures.Add("n=${n}: $problem") }
            if (-not $sim.Dead -or $failures.Count -gt 20) { break }
            $n++
        }
        $failures.Count | Should -Be 0 -Because (Format-Failures $failures)
        $n | Should -BeGreaterThan 0
    }
}

Describe 'A file that becomes held after any change (LB-1, S-18)' {
    It 'Ends in one complete version after <Label>' -ForEach @(
        @{ Label = 'an update'; Damage = $false; Contents = @('FOREIGN mein', 'CHANGED ui', 'CHANGED router', 'v1 clean', 'v1 base', 'v2 base', 'v2 router', 'old launcher') }
        @{ Label = 'an update that has to go back'; Damage = $true; Contents = @('DAMAGED ui', 'FOREIGN core', 'v1 base', 'v2 clean') }
    ) {
        $start = New-Start
        $old = Get-ProgramSignature $start
        $new = Get-Reference $start $script:V2
        $failures = New-Object System.Collections.Generic.List[string]
        foreach ($content in $Contents) {
            $n = 0
            while ($n -le 200) {
                Restore-State $start
                $sim = New-Sim
                $sim.Damage = $Damage
                $sim.HeldFrom = $n
                $sim.Content = $content
                $sim.Fired = $false
                $sim.Hook = { param($Sim) if ($Sim.Changes -ge $Sim.HeldFrom) { $Sim.Busy[$Sim.Content] = $true; $Sim.Fired = $true } }
                $result = Invoke-In $sim { Invoke-Install $script:V2 }
                if ($result.Success -and (Get-ProgramSignature (Save-State)) -cne $new) { $failures.Add("$content n=${n}: success without the new version") }
                $hit = $sim.FirstHit
                $changes = $sim.Changes
                # The next command starts while the file is still held.
                $sim.Hook = $null
                [void](Invoke-In $sim { Repair-SwSetup -Root $script:Root })
                $keep = @(Get-Keep $start)
                if ($sim.Damaged) { $keep += [pscustomobject]@{ Path = 'lib/core/ui.ps1'; Content = 'DAMAGED ui' } }
                foreach ($problem in (@(Complete-Recovery) + @(Get-Problems -Start $start -Programs @($old, $new) -Keep $keep))) { $failures.Add("$content n=${n}: $problem") }
                if (-not $sim.Fired -or $failures.Count -gt 20) { break }
                # A file that is held from change n on and first matters at a later change gives the same
                # run for every n up to that change. One that never matters gives the same run until it is
                # no longer held at all.
                if ($hit -ge 0) { $n = [Math]::Max($n, $hit) + 1 } else { $n = [Math]::Max($n + 1, $changes) }
            }
        }
        $failures.Count | Should -Be 0 -Because (Format-Failures $failures)
    }
}

Describe 'Two runs at the same time (LB-2)' {
    It 'Refuses a second run and a recovery at every change of the first, and they change nothing' {
        $start = New-Start
        $new = Get-Reference $start $script:V2
        $failures = New-Object System.Collections.Generic.List[string]
        $refusals = 0
        $n = 0
        while ($n -le 200) {
            Restore-State $start
            $sim = New-Sim
            $sim.At = $n
            $sim.Fired = $false
            $sim.Refusals = 0
            $sim.Hook = {
                param($Sim)
                if ($Sim.Fired -or $Sim.Changes -ne $Sim.At) { return }
                $Sim.Fired = $true
                # Without the lock nothing but removing the empty work folder may be left to do.
                if (-not (Test-LockHeld)) {
                    $state = Save-State
                    $files = @()
                    if ($null -ne $state) { $files = @($state.Files.Keys | Where-Object { $_ -match '^\.sweepr-update/' }) }
                    if ($files.Count -gt 0) { $Sim.Problems.Add("changes without the lock while there is $($files[0])") }
                    return
                }
                $Sim.Refusals++
                $before = Get-Signature (Save-State) -FilesOnly
                $other = Invoke-In (New-Sim) { Invoke-Install $script:V3 }
                if ($other.Success) { $Sim.Problems.Add('the second run succeeds') }
                if ($other.Refused -ne 'journal' -and $other.Message -notmatch '^Sweepr is being changed in another window\.|is in use\. Close other Sweepr windows|^A previous update could not be finished') {
                    $Sim.Problems.Add("the second run says: $($other.Message)")
                }
                $recovery = Invoke-In (New-Sim) { Repair-SwSetup -Root $script:Root }
                if (@('Idle', 'Busy', 'Pending') -notcontains [string]$recovery.State) { $Sim.Problems.Add("a recovery beside the run is $($recovery.State)") }
                if ((Get-Signature (Save-State) -FilesOnly) -cne $before) { $Sim.Problems.Add('the second run changed files') }
            }
            $result = Invoke-In $sim { Invoke-Install $script:V2 }
            if (-not $result.Success) { $failures.Add("n=${n}: the first run fails: $($result.Message)") }
            foreach ($problem in @($sim.Problems) + @(Get-Problems -Start $start -Programs @($new) -Keep @(Get-Keep $start))) { $failures.Add("n=${n}: $problem") }
            $refusals += $sim.Refusals
            if (-not $sim.Fired -or $failures.Count -gt 20) { break }
            $n++
        }
        $failures.Count | Should -Be 0 -Because (Format-Failures $failures)
        $refusals | Should -BeGreaterThan 25
    }

    It 'Reads everything again when another run came first: <Label>' -ForEach @(
        @{ Label = 'two updates'; New = $false }
        @{ Label = 'two new installations'; New = $true }
    ) {
        if ($New) { $start = New-Start -Empty } else { $start = New-Start }
        $old = Get-ProgramSignature $start
        $mine = Get-Reference $start $script:V2
        $theirs = Get-Reference $start $script:V3
        $failures = New-Object System.Collections.Generic.List[string]
        $refused = 0
        $m = 0
        while ($m -le 200) {
            Restore-State $start
            $other = New-Sim -DieAt $m
            $script:Between = $null
            $sim = New-Sim
            $sim.BeforeLock = {
                [void](Invoke-In $other { Invoke-Install $script:V3 })
                $script:Between = Save-State
            }
            $result = Invoke-In $sim { Invoke-Install $script:V2 }
            if ($null -ne $sim.BeforeLock) { $failures.Add('the first run never asked for the lock'); break }
            if ($null -eq $script:Between) { $script:Between = [pscustomobject]@{ Folders = @(); Files = @{} } }
            $journal = @($script:Between.Files.Keys | Where-Object { $_ -match '^\.sweepr-update/(swap|undo|cleanup)\.txt$' }).Count -gt 0
            $changed = [string]$script:Between.Files['VERSION'] -ceq '3.0.0'
            if ($result.Success) {
                if ($journal -or ($changed -and -not $other.Dead)) { $failures.Add("m=${m}: the first run goes on over what the other run did") }
            }
            else {
                $refused++
                if ($result.Message -notmatch '^Sweepr is being changed in another window\.|^A previous update could not be finished') { $failures.Add("m=${m}: the first run says: $($result.Message)") }
                if ((Get-ProgramSignature (Save-State)) -cne (Get-ProgramSignature $script:Between)) { $failures.Add("m=${m}: the refused run changed the program") }
                foreach ($name in @($script:Between.Files.Keys | Where-Object { $_ -match '^\.sweepr-update/(old|back|swap\.txt|undo\.txt|cleanup\.txt)' })) {
                    $after = Save-State
                    if ($null -eq $after -or -not $after.Files.ContainsKey($name)) { $failures.Add("m=${m}: the refused run removed $name") }
                }
            }
            foreach ($problem in (@(Complete-Recovery) + @(Get-Problems -Start $start -Programs @($old, $mine, $theirs) -Keep @(Get-Keep $start)))) { $failures.Add("m=${m}: $problem") }
            if (-not $other.Dead -or $failures.Count -gt 20) { break }
            $m++
        }
        $failures.Count | Should -Be 0 -Because (Format-Failures $failures)
        $refused | Should -BeGreaterThan 0
    }
}

Describe 'A command that starts in the middle of a swap (LB-4, LB-12, LB-13)' {
    BeforeAll {
        # What the command loads: base.ps1 and one file of bin, as they are at that moment.
        function Get-Loaded {
            $parts = foreach ($name in 'lib/core/base.ps1', 'bin/clean.ps1') {
                $file = Join-Relative $script:Root $name
                if ([System.IO.File]::Exists($file)) { [System.IO.File]::ReadAllText($file) } else { 'missing' }
            }
            return ($parts -join ' + ')
        }
    }

    # The command starts before change k: it holds lib\core\base.ps1, looks for a journal and, unless that
    # stops it, loads the program before any later change or after the swap. The hold lasts until the swap
    # ends, so one run per k shows everything it can load.
    It 'Never loads files of two versions: <Label>' -ForEach @(
        @{ Label = 'an update'; Damage = $false }
        @{ Label = 'an update that has to go back'; Damage = $true }
    ) {
        $start = New-Start
        $old = Get-ProgramSignature $start
        $new = Get-Reference $start $script:V2
        $failures = New-Object System.Collections.Generic.List[string]
        $loaded = 0
        $k = 0
        while ($k -le 200) {
            Restore-State $start
            $sim = New-Sim
            $sim.Damage = $Damage
            $sim.StartAt = $k
            $sim.Started = $false
            $sim.Refused = $false
            $sim.Loaded = @{}
            $sim.Hook = {
                param($Sim)
                if (-not $Sim.Started -and $Sim.Changes -ge $Sim.StartAt) {
                    $Sim.Started = $true
                    $base = Join-Relative $script:Root 'lib/core/base.ps1'
                    $held = $null
                    if ([System.IO.File]::Exists($base)) { $held = [System.IO.File]::ReadAllText($base) }
                    $journal = (Read-SwSetupJournal -Root $script:Root).State
                    if ($journal -eq 'Swap' -or $journal -eq 'Undo') { $Sim.Refused = $true }
                    elseif ($null -ne $held) { $Sim.Busy[$held] = $true }
                }
                if ($Sim.Started -and -not $Sim.Refused) { $Sim.Loaded[(Get-Loaded)] = $Sim.Changes }
            }
            $result = Invoke-In $sim { Invoke-Install $script:V2 }
            if (-not $sim.Started) { break }
            if (-not $sim.Refused) { $sim.Loaded[(Get-Loaded)] = 'the end' }
            foreach ($combination in $sim.Loaded.Keys) {
                $loaded++
                if ($combination -cne 'v1 base + v1 clean' -and $combination -cne 'v2 base + v2 clean') { $failures.Add("k=$k, change $($sim.Loaded[$combination]): the command loads $combination") }
            }
            if (-not $result.Success -and $result.Message -notmatch '^The update failed: |is in use\. Close other Sweepr windows') { $failures.Add("k=${k}: $($result.Message)") }
            $keep = @(Get-Keep $start)
            if ($sim.Damaged) { $keep += [pscustomobject]@{ Path = 'lib/core/ui.ps1'; Content = 'DAMAGED ui' } }
            foreach ($problem in (@(Complete-Recovery) + @(Get-Problems -Start $start -Programs @($old, $new) -Keep $keep))) { $failures.Add("k=${k}: $problem") }
            if ($failures.Count -gt 20) { break }
            $k++
        }
        $failures.Count | Should -Be 0 -Because (Format-Failures $failures)
        $loaded | Should -BeGreaterThan 0
    }
}
