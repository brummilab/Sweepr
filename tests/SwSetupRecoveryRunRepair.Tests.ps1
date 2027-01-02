# Sweepr - tests for the recovery of an interrupted update in lib\setup\recovery.ps1: Repair-SwSetup
# (LB-9), Invoke-SwSetupRecovery and the direct start of the file (LB-13), and the invariants S-2, S-4
# and S-14 on these paths.
#
# The rule numbers in the test names (LB- and S-) number the rules and the safety invariants of the
# setup; the other files of recovery.ps1 are SwSetupRecoveryRunLock, SwSetupRecoveryRunJournal and
# SwSetupRecoveryRunUndo. Interrupting the real sequence after every change is in SwSetupSwapStates.
#
# Interface pinned here:
#   Repair-SwSetup -Root           State (Idle, Busy, Undone, Finished, Pending, Stuck, Blocked), Message,
#                                  RouterReplaced, Kept; takes the lock itself, never throws, writes nothing
#   Invoke-SwSetupRecovery -Root   [int] 0 or 1; writes the message of Repair-SwSetup, to standard error
#                                  when the output is redirected
#   <recovery.ps1> -SetupRoot      runs Invoke-SwSetupRecovery and ends with its code
#
# The tests of the direct start run a child PowerShell (the one that runs the tests) on a copy of the file.

BeforeDiscovery {
    $script:IsWindowsHost = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
}

BeforeAll {
    $script:IsWindowsHost = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:RecoveryFile = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'recovery.ps1')
    $script:Utf8 = New-Object System.Text.UTF8Encoding($false)
    $script:Pwsh = (Get-Process -Id $PID).Path

    . $script:RecoveryFile
    $script:SwSetupRetrySeconds = 1
    $script:SwSetupUndoSeconds = 2

    $script:MsgStuck = '^The update failed and could not be undone yet: .+\. Close other programs that use .+ and run sw again\.$'
    $script:MsgBusy = 'Sweepr is being changed in another window. Try again in a moment.'
    $script:MsgUndone = 'An interrupted update was undone. Sweepr 1.0.0 is active.'
    $script:MsgRunAgain = 'An interrupted update was undone. Run the command again.'
    $script:MsgBlocked = '^Sweepr cannot repair an interrupted update in .+: .+\. Rename this folder, install again, then copy your own files back\. Look for them in \.sweepr-update\\old and kept-\* too\.$'

    $script:OldFiles = [ordered]@{
        'sweepr.ps1' = 'old router'; 'VERSION' = '1.0.0'; 'bin/clean.ps1' = 'old clean'; 'lib/core/ui.ps1' = 'old ui'; 'sw.cmd' = 'old launcher'
    }
    $script:NewFiles = [ordered]@{
        'sweepr.ps1' = 'new router'; 'VERSION' = '2.0.0'; 'bin/clean.ps1' = 'new clean'; 'lib/core/ui.ps1' = 'new ui'; 'sw.cmd' = 'new launcher'
    }
    $script:Units = @('replace lib', 'replace bin', 'replace VERSION', 'replace sweepr-files.txt', 'over sw.cmd', 'commit sweepr.ps1')

    function script:New-TestFolder {
        $path = [System.IO.Path]::Combine([string]$TestDrive, [guid]::NewGuid().ToString('N').Substring(0, 10))
        [void][System.IO.Directory]::CreateDirectory($path)
        return $path
    }
    function script:Join-Parts { return [System.IO.Path]::Combine([string[]]$args) }
    function script:Join-Relative([string]$Base, [string]$Relative) {
        $parts = @($Base) + $Relative.Split('/')
        return [System.IO.Path]::Combine([string[]]$parts)
    }
    function script:Write-Text([string]$Path, [string]$Text) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Text, $script:Utf8)
    }
    function script:Read-Text([string]$Path) { return [System.IO.File]::ReadAllText($Path) }
    function script:Get-ListText($Files) {
        $names = [string[]]@($Files.Keys)
        [System.Array]::Sort($names, [System.StringComparer]::Ordinal)
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $lines = foreach ($name in $names) { (([System.BitConverter]::ToString($sha.ComputeHash($script:Utf8.GetBytes([string]$Files[$name]))) -replace '-', '').ToLowerInvariant()) + '  ' + $name }
        }
        finally { $sha.Dispose() }
        return (@($lines) -join "`n") + "`n"
    }
    function script:Write-Program([string]$Folder, $Files) {
        foreach ($name in $Files.Keys) { Write-Text (Join-Relative $Folder $name) ([string]$Files[$name]) }
        Write-Text (Join-Parts $Folder 'sweepr-files.txt') (Get-ListText $Files)
    }
    function script:Move-Any([string]$From, [string]$To) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($To))
        if ([System.IO.Directory]::Exists($From)) { [System.IO.Directory]::Move($From, $To) } else { [System.IO.File]::Move($From, $To) }
    }
    function script:Invoke-Unit([string]$Root, [string]$Unit) {
        $verb, $name = $Unit.Split(' ')
        $target = Join-Parts $Root $name
        $staged = Join-Parts $Root '.sweepr-update' 'new' $name
        $aside = Join-Parts $Root '.sweepr-update' 'old' $name
        switch ($verb) {
            'replace' { Move-Any $target $aside; Move-Any $staged $target }
            'add' { Move-Any $staged $target }
            'first' { Move-Any $staged $target }
            default { [System.IO.File]::Copy($staged, $target, $true); [System.IO.File]::Delete($staged) }
        }
    }
    function script:Write-Journal([string]$Root, [string[]]$Units, [string]$Name = 'swap.txt', [string]$RootKind = 'existing', [string]$From = '1.0.0') {
        $lines = @('sweepr-swap 1', "from $From", 'to 2.0.0', "root $RootKind") + $Units
        Write-Text (Join-Parts $Root '.sweepr-update' $Name) (($lines -join "`n") + "`n")
    }
    function script:New-MidSwap {
        param([int]$Done, [string]$JournalName = 'swap.txt')
        $root = New-TestFolder
        $work = Join-Parts $root '.sweepr-update'
        Write-Program $root $script:OldFiles
        Write-Program (Join-Parts $work 'new') $script:NewFiles
        foreach ($name in 'sweepr.ps1', 'sw.cmd') { Write-Text (Join-Parts $work 'copy' $name) (Read-Text (Join-Parts $root $name)) }
        Write-Journal $root $script:Units $JournalName
        for ($i = 0; $i -lt $Done; $i++) { Invoke-Unit $root $script:Units[$i] }
        return $root
    }
    function script:New-Swapped([string]$JournalName = 'cleanup.txt') {
        $root = New-MidSwap -Done $script:Units.Count
        if ($JournalName -ne 'swap.txt') { [System.IO.File]::Move((Join-Parts $root '.sweepr-update' 'swap.txt'), (Join-Parts $root '.sweepr-update' $JournalName)) }
        return $root
    }
    # A new installation that stopped before sweepr.ps1.
    function script:New-HalfFirstInstall {
        param([string]$RootKind = 'new')
        $root = New-TestFolder
        $work = Join-Parts $root '.sweepr-update'
        Write-Program (Join-Parts $work 'new') $script:NewFiles
        $units = @('add lib', 'add bin', 'add VERSION', 'add sweepr-files.txt', 'add sw.cmd', 'first sweepr.ps1')
        Write-Journal $root $units 'swap.txt' $RootKind '-'
        foreach ($unit in $units[0..4]) { Invoke-Unit $root $unit }
        return $root
    }

    function script:Get-Entries([string]$Folder) {
        if (-not [System.IO.Directory]::Exists($Folder)) { return @() }
        $found = New-Object System.Collections.Generic.List[string]
        $pending = New-Object System.Collections.Generic.Stack[string]
        $pending.Push($Folder)
        while ($pending.Count -gt 0) {
            foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($pending.Pop())) {
                $relative = $entry.Substring($Folder.Length + 1).Replace('\', '/')
                if ($relative -eq '.sweepr-update/lock') { continue }
                $isLink = ([System.IO.File]::GetAttributes($entry) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0
                if ([System.IO.Directory]::Exists($entry)) {
                    $found.Add($relative + '/')
                    if (-not $isLink) { $pending.Push($entry) }
                }
                else { $found.Add($relative + '=' + [System.IO.File]::ReadAllText($entry)) }
            }
        }
        return @($found.ToArray() | Sort-Object)
    }
    function script:Get-Program([string]$Root) {
        return @(Get-Entries $Root | Where-Object { $_ -notmatch '^(\.sweepr-update|kept-[^/]+)/' -and $_ -notmatch '/$' })
    }
    function script:Get-Expected($Files) {
        $names = @($Files.Keys) + @('sweepr-files.txt')
        return @($names | Sort-Object | ForEach-Object { if ($_ -eq 'sweepr-files.txt') { $_ + '=' + (Get-ListText $Files) } else { $_ + '=' + $Files[$_] } })
    }
    function script:Assert-NoJournal([string]$Root) {
        foreach ($name in 'swap.txt', 'undo.txt', 'cleanup.txt') { [System.IO.File]::Exists((Join-Parts $Root '.sweepr-update' $name)) | Should -BeFalse -Because "no $name is left" }
    }
    function script:Assert-Unlocked([string]$Root) {
        $lock = Open-SwSetupLock -Root $Root
        $lock | Should -Not -BeNullOrEmpty
        $lock.Dispose()
    }

    function script:ConvertTo-TestLiteral([string]$Value) { "'" + $Value.Replace("'", "''") + "'" }
    function script:Invoke-Child([string]$Arguments) {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:Pwsh
        $psi.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass $Arguments"
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardInput = $true
        $psi.WorkingDirectory = [string]$TestDrive
        $process = [System.Diagnostics.Process]::Start($psi)
        $process.StandardInput.Close()
        $out = $process.StandardOutput.ReadToEndAsync()
        $err = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(120000)) { $process.Kill(); throw 'child PowerShell timed out' }
        if (-not [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($out, $err), 30000)) { throw 'the output of the child process did not end' }
        $clean = [regex]::Replace($err.Result, '(?s)<Obj S="progress".*?</Obj>', '')
        return [pscustomobject]@{ ExitCode = $process.ExitCode; Out = $out.Result; Err = [regex]::Replace($clean, '\x1b\[[0-9;]*m', '') }
    }
    function script:Invoke-ChildScript([string]$Text) {
        return Invoke-Child ('-EncodedCommand ' + [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($Text)))
    }
    function script:Invoke-DirectStart([string]$Root) {
        $copy = Join-Parts $Root '.sweepr-update' 'recover.ps1'
        [void][System.IO.Directory]::CreateDirectory((Join-Parts $Root '.sweepr-update'))
        [System.IO.File]::Copy($script:RecoveryFile, $copy, $true)
        return Invoke-Child ('-File "' + $copy + '" -SetupRoot "' + $Root + '"')
    }
}

Describe 'What Repair-SwSetup does (LB-9)' {
    BeforeEach { $script:Held = $null }
    AfterEach { if ($script:Held) { $script:Held.Dispose() } }

    It 'Is Idle without a journal and creates nothing (LB-9)' {
        $root = New-TestFolder
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly 'Idle'
        [string]$result.Message | Should -BeNullOrEmpty
        @([System.IO.Directory]::GetFileSystemEntries($root)).Count | Should -Be 0
        $missing = Join-Parts $root 'none'
        (Repair-SwSetup -Root $missing).State | Should -BeExactly 'Idle'
        [System.IO.Directory]::Exists($missing) | Should -BeFalse
    }

    It 'Is Pending and silent while another run tidies up (LB-9)' {
        $root = New-Swapped
        $script:Held = Open-SwSetupLock -Root $root
        $before = Get-Entries $root
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly 'Pending'
        [string]$result.Message | Should -BeNullOrEmpty
        Get-Entries $root | Should -Be $before
    }

    It 'Is Busy while another run holds the lock and <File> is there (LB-9)' -ForEach @(
        @{ File = 'swap.txt' }
        @{ File = 'undo.txt' }
    ) {
        $root = New-MidSwap -Done 2 -JournalName $File
        $script:Held = Open-SwSetupLock -Root $root
        $before = Get-Entries $root
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly 'Busy'
        $result.Message | Should -BeExactly $script:MsgBusy
        Get-Entries $root | Should -Be $before
    }

    It 'Is <State> when the lock cannot be opened with <File> there (LB-9)' -ForEach @(
        @{ File = 'cleanup.txt'; State = 'Pending' }
        @{ File = 'swap.txt'; State = 'Stuck' }
        @{ File = 'undo.txt'; State = 'Stuck' }
    ) {
        $root = New-Swapped $File
        $before = Get-Entries $root
        Mock Open-SwSetupLock { throw (New-Object System.UnauthorizedAccessException('access denied')) }
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly $State
        if ($State -eq 'Stuck') { $result.Message | Should -Match $script:MsgStuck } else { [string]$result.Message | Should -BeNullOrEmpty }
        Get-Entries $root | Should -Be $before
    }

    It 'Is Idle when the journal is gone by the time it has the lock (LB-2)' {
        $root = New-MidSwap -Done 2
        $script:RealOpen = (Get-Command -Name Open-SwSetupLock -CommandType Function).ScriptBlock
        Mock Open-SwSetupLock { [System.IO.File]::Delete((Join-Parts $Root '.sweepr-update' 'swap.txt')); return (& $script:RealOpen -Root $Root) }
        (Repair-SwSetup -Root $root).State | Should -BeExactly 'Idle'
    }

    It 'Reads the journal again under the lock and follows what it finds there (LB-2)' {
        $root = New-Swapped 'swap.txt'
        $script:RealOpen = (Get-Command -Name Open-SwSetupLock -CommandType Function).ScriptBlock
        Mock Open-SwSetupLock {
            [System.IO.File]::Move((Join-Parts $Root '.sweepr-update' 'swap.txt'), (Join-Parts $Root '.sweepr-update' 'undo.txt'))
            return (& $script:RealOpen -Root $Root)
        }
        (Repair-SwSetup -Root $root).State | Should -BeExactly 'Undone'
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
    }

    It 'Is Blocked and changes nothing with <Case> (S-2)' -ForEach @(
        @{ Case = 'a unit that leaves the folder'; Units = @('replace ../x', 'commit sweepr.ps1'); Second = $false }
        @{ Case = 'an unknown verb'; Units = @('remove lib', 'commit sweepr.ps1'); Second = $false }
        @{ Case = 'swap.txt next to cleanup.txt'; Units = @('replace lib', 'commit sweepr.ps1'); Second = $true }
    ) {
        $root = New-MidSwap -Done 2
        Write-Journal $root $Units
        if ($Second) { Write-Journal $root $Units 'cleanup.txt' }
        $outside = Join-Parts ([System.IO.Path]::GetDirectoryName($root)) 'x'
        Write-Text $outside 'outside'
        $before = Get-Entries $root
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly 'Blocked'
        $result.Message | Should -Match $script:MsgBlocked
        Get-Entries $root | Should -Be $before
        Read-Text $outside | Should -BeExactly 'outside'
    }

    It 'Is Blocked and changes nothing when <Case> is a link (S-4)' -ForEach @(
        @{ Case = 'the program folder' }
        @{ Case = 'a folder above it' }
        @{ Case = 'the work folder' }
    ) {
        $kind = 'SymbolicLink'
        if ($script:IsWindowsHost) { $kind = 'Junction' }
        $root = New-MidSwap -Done 2
        $used = $root
        $target = $root
        if ($Case -eq 'the program folder') {
            $used = Join-Parts (New-TestFolder) 'linked'
            [void](New-Item -ItemType $kind -Path $used -Target $root)
        }
        elseif ($Case -eq 'a folder above it') {
            # The link must not lead to a folder that holds the link: the cleanup of TestDrive would
            # follow such a circle without end.
            $holder = New-TestFolder
            $target = Join-Parts $holder 'app'
            [System.IO.Directory]::Move($root, $target)
            $above = Join-Parts (New-TestFolder) 'linked'
            [void](New-Item -ItemType $kind -Path $above -Target $holder)
            $used = Join-Parts $above 'app'
        }
        else {
            $elsewhere = Join-Parts (New-TestFolder) 'work'
            [System.IO.Directory]::Move((Join-Parts $root '.sweepr-update'), $elsewhere)
            [void](New-Item -ItemType $kind -Path (Join-Parts $root '.sweepr-update') -Target $elsewhere)
            $target = $elsewhere
        }
        $before = Get-Entries $target
        $result = Repair-SwSetup -Root $used
        $result.State | Should -BeExactly 'Blocked'
        $result.Message | Should -Match $script:MsgBlocked
        Get-Entries $target | Should -Be $before
    }

    It 'Is Blocked and changes nothing when <Name> is a <Shape> and <Journal> is there (LB-9, S-4)' -ForEach @(
        foreach ($folder in 'new', 'old', 'back', 'copy') {
            foreach ($journalName in 'swap.txt', 'undo.txt', 'cleanup.txt') {
                foreach ($shape in 'link', 'file') { @{ Name = $folder; Shape = $shape; Journal = $journalName } }
            }
        }
    ) {
        $root = New-Swapped $Journal
        $folder = Join-Parts $root '.sweepr-update' $Name
        $target = Join-Parts (New-TestFolder) 'elsewhere'
        if ([System.IO.Directory]::Exists($folder)) { [System.IO.Directory]::Move($folder, $target) }
        Write-Text (Join-Parts $target 'important.txt') 'important'
        if ($Shape -eq 'file') { Write-Text $folder 'mine' }
        else {
            $kind = 'SymbolicLink'
            if ($script:IsWindowsHost) { $kind = 'Junction' }
            [void](New-Item -ItemType $kind -Path $folder -Target $target)
        }
        $before = Get-Entries $root
        $behind = Get-Entries $target
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly 'Blocked'
        $result.Message | Should -Match $script:MsgBlocked
        Get-Entries $root | Should -Be $before
        Get-Entries $target | Should -Be $behind
    }

    It 'Looks for links again once it has the lock: <Case> becomes one while it is taken (LB-2, S-4)' -ForEach @(
        @{ Case = 'the work folder' }
        @{ Case = 'the program folder' }
    ) {
        $root = New-MidSwap -Done 2
        $script:Place = $root
        if ($Case -eq 'the work folder') { $script:Place = Join-Parts $root '.sweepr-update' }
        $script:Elsewhere = Join-Parts (New-TestFolder) 'elsewhere'
        $script:Kind = 'SymbolicLink'
        if ($script:IsWindowsHost) { $script:Kind = 'Junction' }
        $before = Get-Entries $script:Place
        $script:RealOpen = (Get-Command -Name Open-SwSetupLock -CommandType Function).ScriptBlock
        Mock Open-SwSetupLock {
            [System.IO.Directory]::Move($script:Place, $script:Elsewhere)
            [void](New-Item -ItemType $script:Kind -Path $script:Place -Target $script:Elsewhere)
            return (& $script:RealOpen -Root $Root)
        }
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly 'Blocked'
        $result.Message | Should -Match $script:MsgBlocked
        Get-Entries $script:Elsewhere | Should -Be $before
    }

    # A file that is held without sharing cannot be read, on Windows and elsewhere.
    It 'Is <State> and changes nothing while <File> cannot be read (LB-9)' -ForEach @(
        @{ File = 'swap.txt'; State = 'Stuck' }
        @{ File = 'undo.txt'; State = 'Stuck' }
        @{ File = 'cleanup.txt'; State = 'Pending' }
    ) {
        $root = New-Swapped $File
        $before = Get-Entries $root
        $stream = [System.IO.File]::Open((Join-Parts $root '.sweepr-update' $File), [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        try { $result = Repair-SwSetup -Root $root }
        finally { $stream.Dispose() }
        $result.State | Should -BeExactly $State
        if ($State -eq 'Stuck') { $result.Message | Should -Match $script:MsgStuck } else { [string]$result.Message | Should -BeNullOrEmpty }
        Get-Entries $root | Should -Be $before
    }

    It 'Is Pending and changes nothing while the old file list cannot be read (LB-8)' {
        $root = New-Swapped
        Write-Text (Join-Parts $root '.sweepr-update' 'old' 'bin' 'mein.ps1') 'mine'
        $before = Get-Entries $root
        $stream = [System.IO.File]::Open((Join-Parts $root '.sweepr-update' 'old' 'sweepr-files.txt'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        try { $result = Repair-SwSetup -Root $root }
        finally { $stream.Dispose() }
        $result.State | Should -BeExactly 'Pending'
        @($result.Kept) | Should -BeNullOrEmpty
        Get-Entries $root | Should -Be $before
    }

    It 'Leaves <Folder>/<Name> where it is while it cannot be read when tidying up, and does not keep it as your own (LB-8)' -ForEach @(
        @{ Folder = 'old'; Name = 'lib/core/ui.ps1' }
        @{ Folder = 'old'; Name = 'VERSION' }
        @{ Folder = 'copy'; Name = 'sweepr.ps1' }
    ) {
        $root = New-Swapped
        $file = Join-Relative (Join-Parts $root '.sweepr-update' $Folder) $Name
        $text = Read-Text $file
        $stream = [System.IO.File]::Open($file, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        try { $result = Repair-SwSetup -Root $root }
        finally { $stream.Dispose() }
        $result.State | Should -BeExactly 'Pending'
        @($result.Kept) | Should -BeNullOrEmpty
        Read-Text $file | Should -BeExactly $text
        @([System.IO.Directory]::GetDirectories($root, 'kept-*')) | Should -BeNullOrEmpty
        [System.IO.File]::Exists((Join-Parts $root '.sweepr-update' 'cleanup.txt')) | Should -BeTrue

        (Repair-SwSetup -Root $root).State | Should -BeExactly 'Finished'
        Assert-NoJournal $root
    }

    It 'Is Stuck while <Name> cannot be read on the way back, and does not keep it as your own (LB-7)' -ForEach @(
        @{ Name = 'lib/core/ui.ps1'; Done = 6 }
        @{ Name = '.sweepr-update/new/sweepr-files.txt'; Done = 1 }
    ) {
        $root = New-MidSwap -Done $Done -JournalName 'undo.txt'
        $stream = [System.IO.File]::Open((Join-Relative $root $Name), [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        try { $result = Repair-SwSetup -Root $root }
        finally { $stream.Dispose() }
        $result.State | Should -BeExactly 'Stuck'
        $result.Message | Should -Match $script:MsgStuck
        @($result.Kept) | Should -BeNullOrEmpty
        @([System.IO.Directory]::GetDirectories($root, 'kept-*')) | Should -BeNullOrEmpty
        [System.IO.File]::Exists((Join-Parts $root '.sweepr-update' 'undo.txt')) | Should -BeTrue

        (Repair-SwSetup -Root $root).State | Should -BeExactly 'Undone'
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
    }

    It 'Is Undone while the new file list cannot be read and nothing is swapped yet, with <Journal> (LB-7)' -ForEach @(
        @{ Journal = 'swap.txt' }
        @{ Journal = 'undo.txt' }
    ) {
        $root = New-MidSwap -Done 0 -JournalName $Journal
        $list = Join-Parts $root '.sweepr-update' 'new' 'sweepr-files.txt'
        $stream = [System.IO.File]::Open($list, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        try { $result = Repair-SwSetup -Root $root }
        finally { $stream.Dispose() }
        $result.State | Should -BeExactly 'Undone' -Because $result.Message
        @($result.Kept) | Should -BeNullOrEmpty
        Assert-NoJournal $root
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
    }

    It 'Names the active version after a way back that replaced the router only for a caller that goes on: <Case> (LB-9)' -ForEach @(
        @{ Case = 'with Continues'; Continues = $true }
        @{ Case = 'without it'; Continues = $false }
    ) {
        $root = New-Swapped 'undo.txt'
        $result = Repair-SwSetup -Root $root -Continues:$Continues
        $result.State | Should -BeExactly 'Undone'
        $result.RouterReplaced | Should -BeTrue
        $expected = $script:MsgRunAgain
        if ($Continues) { $expected = $script:MsgUndone }
        $result.Message | Should -BeExactly $expected
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
    }

    It 'Is <State> with a link or a folder in the place of the lock file and <Journal> there (LB-2)' -ForEach @(
        @{ Journal = 'swap.txt'; State = 'Stuck' }
        @{ Journal = 'undo.txt'; State = 'Stuck' }
        @{ Journal = 'cleanup.txt'; State = 'Pending' }
    ) {
        $root = New-Swapped $Journal
        $target = New-TestFolder
        Write-Text (Join-Parts $target 'important.txt') 'important'
        $kind = 'SymbolicLink'
        if ($script:IsWindowsHost) { $kind = 'Junction' }
        [void](New-Item -ItemType $kind -Path (Join-Parts $root '.sweepr-update' 'lock') -Target $target)
        $lock = Join-Parts $root '.sweepr-update' 'lock'
        $before = Get-Entries $root
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly $State
        Get-Entries $root | Should -Be $before
        ([System.IO.File]::GetAttributes($lock) -band [System.IO.FileAttributes]::ReparsePoint) | Should -Not -Be 0
        Read-Text (Join-Parts $target 'important.txt') | Should -BeExactly 'important'
        @([System.IO.Directory]::GetFileSystemEntries($target)).Count | Should -Be 1
    }

    It 'Is Finished after tidying up (LB-9)' {
        $root = New-Swapped
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly 'Finished'
        Get-Program $root | Should -Be (Get-Expected $script:NewFiles)
        Assert-NoJournal $root
        Assert-Unlocked $root
    }

    It 'Lists kept files with their full paths and has no message of its own (LB-8)' {
        $root = New-Swapped
        Write-Text (Join-Parts $root '.sweepr-update' 'old' 'lib' 'core' 'ui.ps1') 'my change'
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly 'Finished'
        $result.Message | Should -BeNullOrEmpty
        @($result.Kept).Count | Should -Be 1
        $path = [string]$result.Kept[0]
        $path.StartsWith($root + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase) | Should -BeTrue
        $path.Substring($root.Length + 1).Replace('\', '/') | Should -Match '^kept-\d{8}-\d{6}(-\d+)?/lib/core/ui\.ps1$'
        Read-Text $path | Should -BeExactly 'my change'
    }

    It 'Is Pending when an entry cannot be moved while tidying up (LB-8)' {
        $root = New-Swapped
        Write-Text (Join-Parts $root '.sweepr-update' 'old' 'bin' 'mein.ps1') 'mine'
        $script:RealMove = (Get-Command -Name Move-SwSetupEntry -CommandType Function).ScriptBlock
        Mock Move-SwSetupEntry { if ($Source -like '*mein.ps1') { throw (New-Object System.IO.IOException('in use')) } & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds }
        (Repair-SwSetup -Root $root).State | Should -BeExactly 'Pending'
        [System.IO.File]::Exists((Join-Parts $root '.sweepr-update' 'cleanup.txt')) | Should -BeTrue
        Assert-Unlocked $root
    }

    It 'Waits for held rests, but no longer than SwSetupRetrySeconds in all, when <Function> is called (LB-8)' -ForEach @(
        @{ Function = 'Repair-SwSetup' }
        @{ Function = 'Invoke-SwSetupRecovery' }
    ) {
        $root = New-Swapped
        foreach ($name in 'bin/mein.ps1', 'lib/mein.txt', 'mein.txt') { Write-Text (Join-Relative (Join-Parts $root '.sweepr-update' 'old') $name) 'mine' }
        $script:Asked = New-Object System.Collections.Generic.List[double]
        $script:RealMove = (Get-Command -Name Move-SwSetupEntry -CommandType Function).ScriptBlock
        # What the real call does with a held entry: wait for the given time, then fail.
        Mock Move-SwSetupEntry {
            if ($Source -like '*mein*') {
                $script:Asked.Add([double]$Seconds)
                Start-Sleep -Milliseconds ([int]([double]$Seconds * 1000))
                throw (New-Object System.IO.IOException('the file is in use'))
            }
            & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds
        }
        $script:SwSetupRetrySeconds = 2
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        try { $null = & $Function -Root $root }
        finally { $script:SwSetupRetrySeconds = 1 }
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 5
        $script:Asked.Count | Should -BeGreaterOrEqual 3
        $script:Asked[0] | Should -BeGreaterThan 0
        ($script:Asked | Measure-Object -Sum).Sum | Should -BeLessOrEqual 2.5
    }

    It 'Is Undone, naming the active version, from <File> before the router was replaced (LB-9)' -ForEach @(
        @{ File = 'swap.txt' }
        @{ File = 'undo.txt' }
    ) {
        $root = New-MidSwap -Done 2 -JournalName $File
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly 'Undone'
        $result.RouterReplaced | Should -BeFalse
        $result.Message | Should -BeExactly $script:MsgUndone
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
        Assert-NoJournal $root
        Assert-Unlocked $root
    }

    It 'Is Undone with the router replaced when undo.txt finds the new one (LB-13)' {
        $root = New-Swapped 'undo.txt'
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly 'Undone'
        $result.RouterReplaced | Should -BeTrue
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
    }

    It 'Is Stuck when a file stays held (LB-9)' {
        $root = New-MidSwap -Done 2 -JournalName 'undo.txt'
        Mock Move-SwSetupEntry { throw (New-Object System.IO.IOException('in use')) }
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly 'Stuck'
        $result.Message | Should -Match $script:MsgStuck
        [System.IO.File]::Exists((Join-Parts $root '.sweepr-update' 'undo.txt')) | Should -BeTrue
        Assert-Unlocked $root
    }

    It 'Is Blocked when swap.txt cannot be taken back (LB-7)' {
        $root = New-MidSwap -Done 3
        [System.IO.Directory]::Delete((Join-Parts $root '.sweepr-update' 'old' 'lib'), $true)
        $before = Get-Entries $root
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly 'Blocked'
        $result.Message | Should -Match $script:MsgBlocked
        Get-Entries $root | Should -Be $before
    }

    It 'Finishes a swap that was complete: new is gone and every file fits the list (LB-9)' {
        $root = New-Swapped 'swap.txt'
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly 'Finished'
        Get-Program $root | Should -Be (Get-Expected $script:NewFiles)
        Assert-NoJournal $root
    }

    It 'Takes a complete swap back when a new file is damaged, and keeps that file (LB-9)' {
        $root = New-Swapped 'swap.txt'
        Write-Text (Join-Parts $root 'lib' 'core' 'ui.ps1') 'damaged'
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly 'Undone'
        $result.RouterReplaced | Should -BeTrue
        $result.Message | Should -BeExactly $script:MsgRunAgain
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
        @(Get-Entries $root | Where-Object { $_ -match '^kept-[^/]+/lib/core/ui\.ps1=damaged$' }).Count | Should -Be 1
    }

    It 'Takes a complete swap back when a new file is missing (LB-9)' {
        $root = New-Swapped 'swap.txt'
        [System.IO.File]::Delete((Join-Parts $root 'bin' 'clean.ps1'))
        (Repair-SwSetup -Root $root).State | Should -BeExactly 'Undone'
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
    }

    It 'Removes a program folder that the stopped installation had created (LB-7)' {
        $root = New-HalfFirstInstall
        (Repair-SwSetup -Root $root).State | Should -BeExactly 'Undone'
        [System.IO.Directory]::Exists($root) | Should -BeFalse
    }

    It 'Keeps the emptied program folder that was there before the installation (LB-7)' {
        $root = New-HalfFirstInstall -RootKind 'existing'
        (Repair-SwSetup -Root $root).State | Should -BeExactly 'Undone'
        [System.IO.Directory]::Exists($root) | Should -BeTrue
        @(Get-Entries $root | Where-Object { $_ -notmatch '^\.sweepr-update/' }) | Should -BeNullOrEmpty
    }

    It 'Keeps that program folder when something else is in it (S-1)' {
        $root = New-HalfFirstInstall
        Write-Text (Join-Parts $root 'notizen.txt') 'mine'
        (Repair-SwSetup -Root $root).State | Should -BeExactly 'Undone'
        Read-Text (Join-Parts $root 'notizen.txt') | Should -BeExactly 'mine'
        [System.IO.File]::Exists((Join-Parts $root 'VERSION')) | Should -BeFalse
    }

    It 'Is Idle on the second call and changes nothing then (LB-9) after <File>' -ForEach @(
        @{ File = 'swap.txt' }
        @{ File = 'undo.txt' }
        @{ File = 'cleanup.txt' }
    ) {
        $root = New-Swapped $File
        [void](Repair-SwSetup -Root $root)
        $after = Get-Entries $root
        (Repair-SwSetup -Root $root).State | Should -BeExactly 'Idle'
        Get-Entries $root | Should -Be $after
    }

    It 'Never throws and writes nothing (LB-9): <Case>' -ForEach @(
        @{ Case = 'success' }
        @{ Case = 'a move that fails' }
        @{ Case = 'a removal that fails' }
        @{ Case = 'a reader that fails' }
    ) {
        $root = New-MidSwap -Done 2
        if ($Case -eq 'a move that fails') { Mock Move-SwSetupEntry { throw 'broken' } }
        if ($Case -eq 'a removal that fails') { Mock Remove-SwSetupEntry { throw 'broken' } }
        if ($Case -eq 'a reader that fails') { Mock Read-SwSetupJournal { throw 'broken' } }
        $all = @(& { Repair-SwSetup -Root $root } *>&1)
        $all.Count | Should -Be 1
        @('Idle', 'Busy', 'Undone', 'Finished', 'Pending', 'Stuck', 'Blocked') | Should -Contain ([string]$all[0].State)
    }

    It 'Recovers in a session elevated through UAC: it does not ask for the session (S-14)' {
        function Get-SwSetupSessionProblem { 'Sweepr is installed per user and does not need administrator rights.' }
        function Get-SwUninstallSessionType { 'ElevatedByUac' }
        $root = New-MidSwap -Done 2
        (Repair-SwSetup -Root $root).State | Should -BeExactly 'Undone'
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
    }
}

Describe 'The exit code of Invoke-SwSetupRecovery (LB-13)' {
    It 'Is <Code> for <State> with RouterReplaced <Replaced>' -ForEach @(
        @{ State = 'Idle'; Replaced = $false; Code = 0 }
        @{ State = 'Finished'; Replaced = $false; Code = 0 }
        @{ State = 'Pending'; Replaced = $false; Code = 0 }
        @{ State = 'Undone'; Replaced = $false; Code = 0 }
        @{ State = 'Undone'; Replaced = $true; Code = 1 }
        @{ State = 'Busy'; Replaced = $false; Code = 1 }
        @{ State = 'Stuck'; Replaced = $false; Code = 1 }
        @{ State = 'Blocked'; Replaced = $false; Code = 1 }
    ) {
        $script:Canned = [pscustomobject]@{ State = $State; Message = $null; RouterReplaced = $Replaced; Kept = [string[]]@() }
        Mock Repair-SwSetup { $script:Canned }
        $result = @(Invoke-SwSetupRecovery -Root 'unused')
        $result.Count | Should -Be 1
        $result[0] | Should -BeOfType ([int])
        $result[0] | Should -Be $Code
        Should -Invoke Repair-SwSetup -Times 1 -Exactly
    }

    It 'Writes the message to standard error when the output is redirected (LB-13)' {
        $run = Invoke-ChildScript (". " + (ConvertTo-TestLiteral $script:RecoveryFile) + "`n" +
            "function Repair-SwSetup { param([string]`$Root) [pscustomobject]@{ State = 'Busy'; Message = 'TEST MESSAGE'; RouterReplaced = `$false; Kept = [string[]]@() } }`n" +
            "`$code = Invoke-SwSetupRecovery -Root 'unused'`n[Console]::Out.Write('RESULT=' + `$code)")
        $run.Out.Trim() | Should -BeExactly 'RESULT=1'
        $run.Err | Should -Match 'TEST MESSAGE'
    }

    It 'Names the kept files after tidying up (LB-8)' {
        $root = New-Swapped
        Write-Text (Join-Parts $root '.sweepr-update' 'old' 'lib' 'core' 'ui.ps1') 'my ui'
        $run = Invoke-ChildScript (". " + (ConvertTo-TestLiteral $script:RecoveryFile) + "`n" +
            "exit (Invoke-SwSetupRecovery -Root " + (ConvertTo-TestLiteral $root) + ")")
        $run.ExitCode | Should -Be 0
        ($run.Out + $run.Err) | Should -Match 'Kept in .*kept-\d{8}-\d{6}.*ui\.ps1'
    }
}

Describe 'recovery.ps1 started directly (LB-13)' {
    It 'Undoes, reports on standard error and ends with 0' {
        $root = New-MidSwap -Done 2
        $run = Invoke-DirectStart $root
        $run.ExitCode | Should -Be 0
        $run.Err | Should -Match ([regex]::Escape($script:MsgUndone))
        $run.Out.Trim() | Should -BeNullOrEmpty
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
    }

    It 'Ends with 1 and asks to run again after it replaced the router back' {
        $root = New-Swapped 'undo.txt'
        $run = Invoke-DirectStart $root
        $run.ExitCode | Should -Be 1
        $run.Err | Should -Match ([regex]::Escape($script:MsgRunAgain))
    }

    It 'Ends with 1 and the busy message while another run holds the lock' {
        $root = New-MidSwap -Done 2
        $held = Open-SwSetupLock -Root $root
        try { $run = Invoke-DirectStart $root } finally { $held.Dispose() }
        $run.ExitCode | Should -Be 1
        $run.Err | Should -Match ([regex]::Escape($script:MsgBusy))
    }

    It 'Ends with 0 and does nothing without a journal' {
        $root = New-TestFolder
        Write-Program $root $script:OldFiles
        $before = Get-Program $root
        $run = Invoke-DirectStart $root
        $run.ExitCode | Should -Be 0
        ($run.Out + $run.Err).Trim() | Should -BeNullOrEmpty
        Get-Program $root | Should -Be $before
    }
}
