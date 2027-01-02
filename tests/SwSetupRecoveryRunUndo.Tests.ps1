# Sweepr - tests for the way back (LB-7) and the tidying up after an update (LB-8) in
# lib\setup\recovery.ps1, and for the invariants S-1, S-2 and S-4 on these paths.
#
# The rule numbers in the test names (LB- and S-) number the rules and the safety invariants of the
# setup; the other files of recovery.ps1 are SwSetupRecoveryRunLock, SwSetupRecoveryRunJournal and
# SwSetupRecoveryRunRepair. Interrupting the real sequence after every change is in SwSetupSwapStates.
#
# Interface pinned here (both expect the lock to be held):
#   Undo-SwSetupSwap -Root       Success, Message, RouterReplaced, Kept
#   Complete-SwSetupSwap -Root   Finished, Kept, Blocked
#
# The states in the middle of an update are built here file by file, in a program folder in $TestDrive:
# an old installation 1.0.0 with its file list, a staged version 2.0.0, the copies and the journal, and
# then the first N units are carried out.

BeforeDiscovery {
    $script:IsWindowsHost = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
}

BeforeAll {
    $script:IsWindowsHost = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Utf8 = New-Object System.Text.UTF8Encoding($false)

    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'recovery.ps1'))
    $script:SwSetupRetrySeconds = 1

    $script:OldFiles = [ordered]@{
        'sweepr.ps1' = 'old router'; 'install.ps1' = 'old install'; 'VERSION' = '1.0.0'; 'NOTICE.md' = 'old notice'
        'bin/clean.ps1' = 'old clean'; 'bin/analyze.exe' = 'old analyze'; 'lib/core/base.ps1' = 'old base'; 'lib/core/ui.ps1' = 'old ui'
        'sw.cmd' = 'old launcher'; 'sweepr.cmd' = 'old launcher'
    }
    $script:NewFiles = [ordered]@{
        'sweepr.ps1' = 'new router'; 'install.ps1' = 'new install'; 'VERSION' = '2.0.0'; 'LICENSE' = 'new license'
        'bin/clean.ps1' = 'new clean'; 'bin/analyze.exe' = 'new analyze'; 'lib/core/base.ps1' = 'new base'; 'lib/core/ui.ps1' = 'new ui'
        'sw.cmd' = 'new launcher'; 'sweepr.cmd' = 'new launcher'
    }
    $script:Units = @('replace lib', 'replace bin', 'replace VERSION', 'replace install.ps1', 'add LICENSE', 'drop NOTICE.md',
        'replace sweepr-files.txt', 'over sw.cmd', 'over sweepr.cmd', 'commit sweepr.ps1')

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
    function script:Get-TextHash([string]$Text) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { return ([System.BitConverter]::ToString($sha.ComputeHash($script:Utf8.GetBytes($Text))) -replace '-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
    }
    function script:Get-ListText($Files) {
        $names = [string[]]@($Files.Keys)
        [System.Array]::Sort($names, [System.StringComparer]::Ordinal)
        return (($names | ForEach-Object { (Get-TextHash ([string]$Files[$_])) + '  ' + $_ }) -join "`n") + "`n"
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
            'drop' { Move-Any $target $aside }
            default { [System.IO.File]::Copy($staged, $target, $true); [System.IO.File]::Delete($staged) }
        }
    }
    function script:Write-Journal([string]$Root, [string[]]$Units, [string]$Name = 'swap.txt', [string]$RootKind = 'existing') {
        $lines = @('sweepr-swap 1', 'from 1.0.0', 'to 2.0.0', "root $RootKind") + $Units
        Write-Text (Join-Parts $Root '.sweepr-update' $Name) (($lines -join "`n") + "`n")
    }
    # A program folder in the middle of the update, with the first Done units carried out.
    function script:New-MidSwap {
        param([int]$Done, [System.Collections.IDictionary]$Old = $script:OldFiles, [System.Collections.IDictionary]$New = $script:NewFiles, [string[]]$Units = $script:Units, [string]$JournalName = 'swap.txt')
        $root = New-TestFolder
        $work = Join-Parts $root '.sweepr-update'
        Write-Program $root $Old
        Write-Program (Join-Parts $work 'new') $New
        foreach ($name in 'sweepr.ps1', 'sw.cmd', 'sweepr.cmd') {
            if ($Units -contains "over $name" -or $Units -contains "commit $name") { Write-Text (Join-Parts $work 'copy' $name) (Read-Text (Join-Parts $root $name)) }
        }
        Write-Text (Join-Parts $work 'recover.ps1') 'recover'
        Write-Journal $root $Units $JournalName
        for ($i = 0; $i -lt $Done; $i++) { Invoke-Unit $root $Units[$i] }
        return $root
    }
    # A finished swap that waits for tidying up.
    function script:New-Swapped {
        param([scriptblock]$Before = {})
        $root = New-MidSwap -Done 0
        & $Before $root
        foreach ($unit in $script:Units) { Invoke-Unit $root $unit }
        [System.IO.File]::Move((Join-Parts $root '.sweepr-update' 'swap.txt'), (Join-Parts $root '.sweepr-update' 'cleanup.txt'))
        return $root
    }

    function script:Get-Files([string]$Folder) {
        if (-not [System.IO.Directory]::Exists($Folder)) { return @() }
        $found = New-Object System.Collections.Generic.List[string]
        $pending = New-Object System.Collections.Generic.Stack[string]
        $pending.Push($Folder)
        while ($pending.Count -gt 0) {
            foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($pending.Pop())) {
                $isFolder = [System.IO.Directory]::Exists($entry)
                $isLink = ([System.IO.File]::GetAttributes($entry) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0
                if ($isFolder -and -not $isLink) { $pending.Push($entry) } else { $found.Add($entry.Substring($Folder.Length + 1).Replace('\', '/')) }
            }
        }
        return @($found.ToArray() | Sort-Object)
    }
    function script:Get-Content2([string]$Path) {
        if (([System.IO.File]::GetAttributes($Path) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return '<link>' }
        return [System.IO.File]::ReadAllText($Path)
    }
    # "path=content" of everything outside the work folder and the kept folders.
    function script:Get-Program([string]$Root) {
        return @(Get-Files $Root | Where-Object { $_ -notmatch '^(\.sweepr-update|kept-[^/]+)/' } | ForEach-Object { $_ + '=' + (Get-Content2 (Join-Relative $Root $_)) })
    }
    function script:Get-Expected($Files) {
        $names = @($Files.Keys) + @('sweepr-files.txt')
        return @($names | Sort-Object | ForEach-Object { if ($_ -eq 'sweepr-files.txt') { $_ + '=' + (Get-ListText $Files) } else { $_ + '=' + $Files[$_] } })
    }
    # Everything under kept-*, as objects with the path below the kept folder and the content.
    function script:Get-Kept([string]$Root) {
        return @(Get-Files $Root | Where-Object { $_ -match '^kept-[^/]+/' } | ForEach-Object {
                [pscustomobject]@{ Folder = $_.Split('/')[0]; Path = $_.Substring($_.IndexOf('/') + 1); Content = (Get-Content2 (Join-Relative $Root $_)) }
            })
    }
    # Kept holds full paths: each one a file in a kept folder of the program folder. Returns the paths
    # below the kept folder, sorted.
    function script:Get-KeptNames([string]$Root, $Kept) {
        $names = foreach ($path in @($Kept)) {
            $path.StartsWith($Root + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase) | Should -BeTrue -Because "$path is a full path"
            [System.IO.File]::Exists($path) | Should -BeTrue -Because "$path is the kept file"
            $below = $path.Substring($Root.Length + 1).Replace('\', '/')
            $below | Should -Match '^kept-\d{8}-\d{6}(-\d+)?/'
            $below.Substring($below.IndexOf('/') + 1)
        }
        return @($names | Sort-Object)
    }
    function script:Get-Snapshot([string]$Root) {
        return @(Get-Files $Root | Where-Object { $_ -ne '.sweepr-update/lock' } | ForEach-Object { $_ + '=' + (Get-Content2 (Join-Relative $Root $_)) })
    }
    function script:Invoke-Locked([string]$Root, [string]$Function) {
        $lock = Open-SwSetupLock -Root $Root
        try { return (& $Function -Root $Root) }
        finally { $lock.Dispose() }
    }
    function script:Invoke-Undo([string]$Root) { return (Invoke-Locked $Root 'Undo-SwSetupSwap') }
    function script:Invoke-Complete([string]$Root) { return (Invoke-Locked $Root 'Complete-SwSetupSwap') }
    function script:Assert-NoRest([string]$Root) {
        $work = Join-Parts $Root '.sweepr-update'
        foreach ($name in 'swap.txt', 'undo.txt', 'cleanup.txt') { [System.IO.File]::Exists((Join-Parts $work $name)) | Should -BeFalse -Because "no $name is left" }
        @(Get-Files (Join-Parts $work 'old')) | Should -BeNullOrEmpty
        @(Get-Files (Join-Parts $work 'back')) | Should -BeNullOrEmpty
    }
    # A link at Path: to an existing folder, or to a folder that is gone again.
    function script:New-FolderLink([string]$Path, [string]$Target, [switch]$Dangling) {
        $kind = 'SymbolicLink'
        if ($script:IsWindowsHost) { $kind = 'Junction' }
        [void](New-Item -ItemType $kind -Path $Path -Target $Target)
        if ($Dangling) { [System.IO.Directory]::Delete($Target) }
    }
    $script:RealMove = $null
}

Describe 'The way back from every point of the swap (LB-7)' {
    It 'Restores the old version after <_> units' -ForEach @(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10) {
        $root = New-MidSwap -Done $_
        $result = Invoke-Undo $root
        $result.Success | Should -BeTrue
        $result.RouterReplaced | Should -Be ($_ -eq 10)
        @($result.Kept) | Should -BeNullOrEmpty
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
        @(Get-Kept $root) | Should -BeNullOrEmpty
        Assert-NoRest $root
        foreach ($name in 'new', 'copy', 'swap.tmp', 'recover.ps1') {
            $path = Join-Parts $root '.sweepr-update' $name
            ([System.IO.File]::Exists($path) -or @(Get-Files $path).Count -gt 0) | Should -BeFalse -Because "$name is discarded"
        }
    }

    It 'Restores both folders when bin is new and lib is missing (LB-7)' {
        $root = New-MidSwap -Done 0
        Invoke-Unit $root 'replace bin'
        Move-Any (Join-Parts $root 'lib') (Join-Parts $root '.sweepr-update' 'old' 'lib')
        (Invoke-Undo $root).Success | Should -BeTrue
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
        Assert-NoRest $root
    }

    It 'Completes a way back that had already restored the router (LB-7)' {
        $root = New-MidSwap -Done 10 -JournalName 'undo.txt'
        [System.IO.File]::Copy((Join-Parts $root '.sweepr-update' 'copy' 'sweepr.ps1'), (Join-Parts $root 'sweepr.ps1'), $true)
        [System.IO.File]::Delete((Join-Parts $root '.sweepr-update' 'copy' 'sweepr.ps1'))
        (Invoke-Undo $root).Success | Should -BeTrue
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
        Assert-NoRest $root
    }

    It 'Takes back a first sweepr.ps1 (LB-7)' {
        $old = [ordered]@{}
        foreach ($name in $script:OldFiles.Keys) { if ($name -ne 'sweepr.ps1') { $old[$name] = $script:OldFiles[$name] } }
        $units = @($script:Units | Where-Object { $_ -ne 'commit sweepr.ps1' }) + 'first sweepr.ps1'
        $root = New-MidSwap -Done 10 -Old $old -Units $units
        (Invoke-Undo $root).Success | Should -BeTrue
        Get-Program $root | Should -Be (Get-Expected $old)
        @(Get-Kept $root) | Should -BeNullOrEmpty
        Assert-NoRest $root
    }

    It 'Keeps files that were changed or added after the swap (S-1)' {
        $root = New-MidSwap -Done 10
        Write-Text (Join-Parts $root 'lib' 'core' 'ui.ps1') 'my change'
        Write-Text (Join-Parts $root 'lib' 'neu.txt') 'my file'
        $result = Invoke-Undo $root
        $result.Success | Should -BeTrue
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
        $kept = @(Get-Kept $root)
        @($kept | ForEach-Object { $_.Path + '=' + $_.Content } | Sort-Object) | Should -Be @('lib/core/ui.ps1=my change', 'lib/neu.txt=my file')
        foreach ($item in $kept) { $item.Folder | Should -Match '^kept-\d{8}-\d{6}(-\d+)?$' }
        Get-KeptNames $root $result.Kept | Should -Be @('lib/core/ui.ps1', 'lib/neu.txt')
        $stamp = [datetime]::ParseExact($kept[0].Folder.Substring(5, 15), 'yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture)
        [Math]::Abs(($stamp - [datetime]::UtcNow).TotalMinutes) | Should -BeLessThan 5
    }

    It 'Keeps a copy of <Name> that was changed by hand after <Done> units, with <Journal> (LB-7, S-1)' -ForEach @(
        @{ Name = 'sweepr.ps1'; Done = 10; Journal = 'swap.txt' }
        @{ Name = 'sweepr.ps1'; Done = 10; Journal = 'undo.txt' }
        @{ Name = 'sw.cmd'; Done = 8; Journal = 'swap.txt' }
        @{ Name = 'sw.cmd'; Done = 10; Journal = 'undo.txt' }
        @{ Name = 'sweepr.cmd'; Done = 9; Journal = 'swap.txt' }
    ) {
        $root = New-MidSwap -Done $Done -JournalName $Journal
        Write-Text (Join-Parts $root $Name) 'my change'
        $result = Invoke-Undo $root
        $result.Success | Should -BeTrue -Because $result.Message
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
        @(Get-Kept $root | ForEach-Object { $_.Path + '=' + $_.Content }) | Should -Be @("$Name=my change")
        Get-KeptNames $root $result.Kept | Should -Be @($Name)
        Assert-NoRest $root
    }

    It 'Has the copy of a changed <Name> before it replaces the file, and finishes after a stop there (LB-7)' -ForEach @(
        @{ Name = 'sweepr.ps1' }
        @{ Name = 'sw.cmd' }
        @{ Name = 'sweepr.cmd' }
    ) {
        $root = New-MidSwap -Done 10
        $script:Target = Join-Parts $root $Name
        Write-Text $script:Target 'my change'
        $script:RealOver = (Get-Command -Name Move-SwSetupFileOver -CommandType Function).ScriptBlock
        Mock Move-SwSetupFileOver {
            if ($Destination -eq $script:Target) { throw (New-Object System.IO.IOException('the process has ended')) }
            & $script:RealOver -Source $Source -Destination $Destination -Seconds $Seconds
        }
        (Invoke-Undo $root).Success | Should -BeFalse
        Read-Text $script:Target | Should -BeExactly 'my change'
        @(Get-Kept $root | Where-Object { $_.Path -eq $Name -and $_.Content -eq 'my change' }).Count | Should -Be 1

        $script:Target = ''
        $result = Invoke-Undo $root
        $result.Success | Should -BeTrue -Because $result.Message
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
        @(Get-Kept $root | Where-Object { $_.Path -eq $Name -and $_.Content -eq 'my change' }).Count | Should -BeGreaterThan 0
        Assert-NoRest $root
    }

    # The file is held without any sharing: it cannot be copied. Linux would still rename over it.
    It 'Stops and overwrites nothing while a changed <Name> cannot be copied (LB-7, S-18)' -ForEach @(
        @{ Name = 'sweepr.ps1'; Old = 'old router' }
        @{ Name = 'sw.cmd'; Old = 'old launcher' }
    ) {
        $root = New-MidSwap -Done 10
        $file = Join-Parts $root $Name
        Write-Text $file 'my change'
        $stream = [System.IO.File]::Open($file, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        try { $result = Repair-SwSetup -Root $root }
        finally { $stream.Dispose() }
        $result.State | Should -BeExactly 'Stuck'
        Read-Text $file | Should -BeExactly 'my change'
        Read-Text (Join-Parts $root '.sweepr-update' 'copy' $Name) | Should -BeExactly $Old
        [System.IO.File]::Exists((Join-Parts $root '.sweepr-update' 'undo.txt')) | Should -BeTrue

        (Repair-SwSetup -Root $root).State | Should -BeExactly 'Undone'
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
        @(Get-Kept $root | Where-Object { $_.Path -eq $Name -and $_.Content -eq 'my change' }).Count | Should -BeGreaterThan 0
    }

    It 'Puts back a <Name> that was deleted after it was replaced (LB-7)' -ForEach @(
        @{ Name = 'sweepr.ps1' }
        @{ Name = 'sw.cmd' }
    ) {
        $root = New-MidSwap -Done 10
        [System.IO.File]::Delete((Join-Parts $root $Name))
        $result = Invoke-Undo $root
        $result.Success | Should -BeTrue -Because $result.Message
        @($result.Kept) | Should -BeNullOrEmpty
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
        Assert-NoRest $root
    }

    It 'Never writes into a kept folder that already holds the name (S-1)' {
        $root = New-MidSwap -Done 10
        Write-Text (Join-Parts $root 'lib' 'neu.txt') 'my file'
        $now = [datetime]::UtcNow
        $planted = foreach ($second in -5..40) {
            $file = Join-Parts $root ('kept-' + $now.AddSeconds($second).ToString('yyyyMMdd-HHmmss')) 'lib' 'neu.txt'
            Write-Text $file 'from an earlier run'
            $file
        }
        (Invoke-Undo $root).Success | Should -BeTrue
        foreach ($file in $planted) { Read-Text $file | Should -BeExactly 'from an earlier run' }
        $mine = @(Get-Kept $root | Where-Object { $_.Content -eq 'my file' })
        $mine.Count | Should -Be 1
        $mine[0].Folder | Should -Match '^kept-\d{8}-\d{6}-\d+$'
    }

    It 'Keeps what stands where a folder has to go back to (LB-7)' {
        $root = New-MidSwap -Done 2
        Write-Text (Join-Parts $root '.sweepr-update' 'back' 'bin' 'earlier.txt') 'earlier'
        (Invoke-Undo $root).Success | Should -BeTrue
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
        @(Get-Kept $root | Where-Object { $_.Content -eq 'earlier' }).Count | Should -Be 1
        Assert-NoRest $root
    }

    It 'Takes the file list of the new version from new when it was not moved yet (LB-7)' {
        $root = New-MidSwap -Done 1
        (Invoke-Undo $root).Success | Should -BeTrue
        @(Get-Kept $root) | Should -BeNullOrEmpty
        Assert-NoRest $root
    }

    It 'Deletes nothing when the new file list is not valid (S-2)' {
        $root = New-MidSwap -Done 1
        $list = Join-Parts $root '.sweepr-update' 'new' 'sweepr-files.txt'
        [System.IO.File]::AppendAllText($list, (('0' * 64) + "  ../outside.txt`n"))
        (Invoke-Undo $root).Success | Should -BeTrue
        @(Get-Kept $root | Where-Object { $_.Path -match 'ui\.ps1$' -and $_.Content -eq 'new ui' }).Count | Should -Be 1
    }

    It 'Refuses and changes nothing when <Case> (LB-7)' -ForEach @(
        @{ Case = 'the router of the old version is gone'; Done = 10; Remove = @('copy/sweepr.ps1') }
        @{ Case = 'a launcher of the old version is gone'; Done = 10; Remove = @('copy/sw.cmd') }
        @{ Case = 'a replaced file is in neither place'; Done = 3; Remove = @('old/VERSION') }
    ) {
        $root = New-MidSwap -Done $Done
        foreach ($relative in $Remove) { [System.IO.File]::Delete((Join-Relative (Join-Parts $root '.sweepr-update') $relative)) }
        $before = Get-Snapshot $root
        $result = Invoke-Undo $root
        $result.Success | Should -BeFalse
        $result.Message | Should -Match '^Sweepr cannot repair an interrupted update in '
        $result.Message | Should -Match 'Rename this folder, install again'
        Get-Snapshot $root | Should -Be $before
    }

    It 'Renames swap.txt to undo.txt first and restores the router last (LB-7)' {
        $root = New-MidSwap -Done 10
        $real = (Get-Command -Name Move-SwSetupEntry -CommandType Function).ScriptBlock
        $realOver = (Get-Command -Name Move-SwSetupFileOver -CommandType Function).ScriptBlock
        $script:Moves = New-Object System.Collections.Generic.List[string]
        $script:RealMove = $real
        $script:RealOver = $realOver
        Mock Move-SwSetupEntry { $script:Moves.Add($Source.Substring($script:Base) + ' > ' + $Destination.Substring($script:Base)); & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds }
        Mock Move-SwSetupFileOver { $script:Moves.Add($Source.Substring($script:Base) + ' > ' + $Destination.Substring($script:Base)); & $script:RealOver -Source $Source -Destination $Destination -Seconds $Seconds }
        $script:Base = $root.Length + 1
        (Invoke-Undo $root).Success | Should -BeTrue
        $moves = @($script:Moves | ForEach-Object { $_.Replace('\', '/') })
        $moves[0] | Should -BeExactly '.sweepr-update/swap.txt > .sweepr-update/undo.txt'
        $restored = @($moves | Where-Object { $_ -match '^\.sweepr-update/(old|copy)/' -or $_ -match '^LICENSE > ' } | ForEach-Object { $_.Split('>')[1].Trim() })
        $expected = @('sweepr-files.txt', 'NOTICE.md', '.sweepr-update/back/LICENSE', 'install.ps1', 'VERSION', 'bin', 'lib', 'sw.cmd', 'sweepr.cmd', 'sweepr.ps1')
        # The two launchers may come in either order.
        $restored.Count | Should -Be $expected.Count
        $restored[0..6] | Should -Be $expected[0..6]
        @($restored[7..8] | Sort-Object) | Should -Be @('sw.cmd', 'sweepr.cmd')
        $restored[9] | Should -BeExactly 'sweepr.ps1'
    }

    It 'Waits no longer than SwSetupUndoSeconds for the whole way back (LB-7)' {
        $root = New-MidSwap -Done 10
        $script:SwSetupUndoSeconds = 2
        $script:SwSetupRetrySeconds = 30
        $script:Asked = New-Object System.Collections.Generic.List[double]
        # What the real call does with a held file: wait for the given time, then fail.
        Mock Move-SwSetupEntry { $script:Asked.Add([double]$Seconds); Start-Sleep -Milliseconds ([int]([double]$Seconds * 1000)); throw (New-Object System.IO.IOException('the file is in use')) }
        Mock Move-SwSetupFileOver { $script:Asked.Add([double]$Seconds); Start-Sleep -Milliseconds ([int]([double]$Seconds * 1000)); throw (New-Object System.IO.IOException('the file is in use')) }
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        try { $result = Invoke-Undo $root }
        finally { $script:SwSetupRetrySeconds = 1; $script:SwSetupUndoSeconds = 30 }
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 8
        $result.Success | Should -BeFalse
        $script:Asked.Count | Should -BeGreaterThan 0
        ($script:Asked | Measure-Object -Maximum).Maximum | Should -BeLessOrEqual 2
    }
}

Describe 'Tidying up after an update (LB-8)' {
    It 'Removes the old version and the copies and leaves no rest (LB-8)' {
        $root = New-Swapped
        $result = Invoke-Complete $root
        $result.Finished | Should -BeTrue
        @($result.Kept) | Should -BeNullOrEmpty
        $null -eq $result.Blocked | Should -BeTrue
        Get-Program $root | Should -Be (Get-Expected $script:NewFiles)
        @(Get-Kept $root) | Should -BeNullOrEmpty
        Assert-NoRest $root
        @([System.IO.Directory]::GetFileSystemEntries((Join-Parts $root '.sweepr-update')) | Where-Object { [System.IO.Path]::GetFileName($_) -ne 'lock' }) | Should -BeNullOrEmpty
    }

    It 'Keeps changed program files and a changed router (S-1)' {
        $root = New-Swapped -Before {
            param($Root)
            Write-Text (Join-Parts $Root 'lib' 'core' 'ui.ps1') 'my ui'
            Write-Text (Join-Parts $Root 'sweepr.ps1') 'my router'
            # The copy is taken from the router as it is when the update starts.
            Write-Text (Join-Parts $Root '.sweepr-update' 'copy' 'sweepr.ps1') 'my router'
        }
        $result = Invoke-Complete $root
        $result.Finished | Should -BeTrue
        Get-Program $root | Should -Be (Get-Expected $script:NewFiles)
        @(Get-Kept $root | ForEach-Object { $_.Path + '=' + $_.Content } | Sort-Object) | Should -Be @('lib/core/ui.ps1=my ui', 'sweepr.ps1=my router')
        Get-KeptNames $root $result.Kept | Should -Be @('lib/core/ui.ps1', 'sweepr.ps1')
    }

    It 'Puts a file of your own back where it was (LB-8)' {
        $root = New-Swapped -Before { param($Root) Write-Text (Join-Parts $Root 'bin' 'mein.ps1') 'mine' }
        (Invoke-Complete $root).Finished | Should -BeTrue
        Read-Text (Join-Parts $root 'bin' 'mein.ps1') | Should -BeExactly 'mine'
        Read-Text (Join-Parts $root 'bin' 'clean.ps1') | Should -BeExactly 'new clean'
        @(Get-Kept $root) | Should -BeNullOrEmpty
        Assert-NoRest $root
    }

    It 'Moves a file of your own to a kept folder when the new version brings that name (LB-8)' {
        $root = New-Swapped -Before { param($Root) Write-Text (Join-Parts $Root 'bin' 'mein.ps1') 'mine' }
        Write-Text (Join-Parts $root 'bin' 'mein.ps1') 'shipped'
        $result = Invoke-Complete $root
        $result.Finished | Should -BeTrue
        Read-Text (Join-Parts $root 'bin' 'mein.ps1') | Should -BeExactly 'shipped'
        @(Get-Kept $root | ForEach-Object { $_.Path + '=' + $_.Content }) | Should -Be @('bin/mein.ps1=mine')
        Get-KeptNames $root $result.Kept | Should -Be @('bin/mein.ps1')
    }

    It 'Moves a folder without program files back as a whole (LB-8)' {
        $root = New-Swapped -Before {
            param($Root)
            foreach ($name in 'a.txt', 'b.txt', 'tief/c.txt') { Write-Text (Join-Relative (Join-Parts $Root 'lib' 'meins') $name) $name }
        }
        $real = (Get-Command -Name Move-SwSetupEntry -CommandType Function).ScriptBlock
        $script:RealMove = $real
        $script:Sources = New-Object System.Collections.Generic.List[string]
        Mock Move-SwSetupEntry { $script:Sources.Add($Source.Replace('\', '/')); & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds }
        (Invoke-Complete $root).Finished | Should -BeTrue
        foreach ($name in 'a.txt', 'b.txt', 'tief/c.txt') { Read-Text (Join-Relative (Join-Parts $root 'lib' 'meins') $name) | Should -BeExactly $name }
        @($script:Sources | Where-Object { $_ -match '/old/lib/meins' }) | Should -Be @((Join-Parts $root '.sweepr-update' 'old' 'lib' 'meins').Replace('\', '/'))
    }

    It 'Moves a link back as a link and leaves its target (S-4)' {
        $target = New-TestFolder
        Write-Text (Join-Parts $target 'important.txt') 'important'
        $root = New-Swapped -Before {
            param($Root)
            $kind = 'SymbolicLink'
            if ($script:IsWindowsHost) { $kind = 'Junction' }
            [void](New-Item -ItemType $kind -Path (Join-Parts $Root 'lib' 'extern') -Target $target)
        }
        (Invoke-Complete $root).Finished | Should -BeTrue
        $link = Join-Parts $root 'lib' 'extern'
        ([System.IO.File]::GetAttributes($link) -band [System.IO.FileAttributes]::ReparsePoint) | Should -Not -Be 0
        Read-Text (Join-Parts $target 'important.txt') | Should -BeExactly 'important'
        @([System.IO.Directory]::GetFileSystemEntries($target)).Count | Should -Be 1
        Assert-NoRest $root
    }

    It 'Deletes the tools of the old version and unfinished downloads by their names (LB-8)' {
        $download = 'bin/.sweepr-analyze-0123456789abcdef0123456789abcdef.download'
        $root = New-Swapped -Before {
            param($Root)
            Write-Text (Join-Parts $Root 'bin' 'analyze.exe') 'built here'
            Write-Text (Join-Relative $Root $download) 'half'
        }
        (Invoke-Complete $root).Finished | Should -BeTrue
        Get-Program $root | Should -Be (Get-Expected $script:NewFiles)
        @(Get-Kept $root) | Should -BeNullOrEmpty
    }

    It 'Goes on tidying when half of the old version is gone and keeps a later change (LB-8)' {
        $root = New-Swapped
        [System.IO.File]::Delete((Join-Parts $root '.sweepr-update' 'old' 'lib' 'core' 'base.ps1'))
        Write-Text (Join-Parts $root 'lib' 'core' 'ui.ps1') 'changed after the update'
        (Invoke-Complete $root).Finished | Should -BeTrue
        Read-Text (Join-Parts $root 'lib' 'core' 'ui.ps1') | Should -BeExactly 'changed after the update'
        Read-Text (Join-Parts $root 'sweepr.ps1') | Should -BeExactly 'new router'
        Assert-NoRest $root
    }

    It 'Goes on past an entry that cannot be moved and keeps the list and the journal (LB-8)' {
        $root = New-Swapped -Before {
            param($Root)
            Write-Text (Join-Parts $Root 'bin' 'mein.ps1') 'mine'
            Write-Text (Join-Parts $Root 'lib' 'zweit.txt') 'second'
        }
        $real = (Get-Command -Name Move-SwSetupEntry -CommandType Function).ScriptBlock
        $script:RealMove = $real
        Mock Move-SwSetupEntry { if ($Source -like '*mein.ps1') { throw (New-Object System.IO.IOException('in use')) } & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds }
        $result = Invoke-Complete $root
        $result.Finished | Should -BeFalse
        [string]$result.Blocked | Should -Match 'mein\.ps1$'
        Read-Text (Join-Parts $root '.sweepr-update' 'old' 'bin' 'mein.ps1') | Should -BeExactly 'mine'
        Read-Text (Join-Parts $root 'lib' 'zweit.txt') | Should -BeExactly 'second'
        [System.IO.File]::Exists((Join-Parts $root '.sweepr-update' 'old' 'lib' 'core' 'ui.ps1')) | Should -BeFalse
        [System.IO.File]::Exists((Join-Parts $root '.sweepr-update' 'old' 'sweepr-files.txt')) | Should -BeTrue
        [System.IO.File]::Exists((Join-Parts $root '.sweepr-update' 'cleanup.txt')) | Should -BeTrue

        $script:RealMoveAgain = $real
        Mock Move-SwSetupEntry { & $script:RealMoveAgain -Source $Source -Destination $Destination -Seconds $Seconds }
        (Invoke-Complete $root).Finished | Should -BeTrue
        Read-Text (Join-Parts $root 'bin' 'mein.ps1') | Should -BeExactly 'mine'
        Assert-NoRest $root
    }

    It 'Deletes nothing and keeps everything when the old file list <Case> (S-2)' -ForEach @(
        @{ Case = 'is missing'; Line = $null }
        @{ Case = 'names a path outside the folder'; Line = '../outside.txt' }
    ) {
        $root = New-Swapped
        $list = Join-Parts $root '.sweepr-update' 'old' 'sweepr-files.txt'
        $outside = Join-Parts ([System.IO.Path]::GetDirectoryName($root)) 'outside.txt'
        Write-Text $outside 'outside'
        if ($null -eq $Line) { [System.IO.File]::Delete($list) } else { [System.IO.File]::AppendAllText($list, ((Get-TextHash 'outside') + "  $Line`n")) }
        (Invoke-Complete $root).Finished | Should -BeTrue
        $kept = @(Get-Kept $root | ForEach-Object { $_.Content })
        foreach ($content in 'old base', 'old ui', 'old clean', 'old analyze', 'old install', 'old router') { $kept | Should -Contain $content }
        Read-Text $outside | Should -BeExactly 'outside'
        Get-Program $root | Should -Be (Get-Expected $script:NewFiles)
    }

    It 'Tidies nothing while the journal is swap.txt (LB-8)' {
        $root = New-MidSwap -Done 2
        $before = Get-Snapshot $root
        # A missing function would change nothing either.
        Get-Command -Name Complete-SwSetupSwap -CommandType Function -ErrorAction Stop | Out-Null
        try { [void](Invoke-Complete $root) } catch { $null = $_ }
        Get-Snapshot $root | Should -Be $before
    }
}

Describe 'What stands in the way on the way back and while tidying up' {
    It 'Moves your own entry to a kept folder instead of moving it through a linked <Folder> (LB-8, S-4)' -ForEach @(
        @{ Folder = 'bin'; Name = 'bin/mein.ps1' }
        @{ Folder = 'lib'; Name = 'lib/meins/a.txt' }
        @{ Folder = 'lib/core'; Name = 'lib/core/eigen.ps1' }
    ) {
        $root = New-Swapped -Before { param($Root) Write-Text (Join-Relative $Root $Name) 'mine' }
        $target = Join-Parts (New-TestFolder) 'elsewhere'
        [System.IO.Directory]::Move((Join-Relative $root $Folder), $target)
        $kind = 'SymbolicLink'
        if ($script:IsWindowsHost) { $kind = 'Junction' }
        [void](New-Item -ItemType $kind -Path (Join-Relative $root $Folder) -Target $target)
        $before = @(Get-Files $target)
        $result = Invoke-Complete $root
        $result.Finished | Should -BeTrue
        @(Get-Files $target) | Should -Be $before
        @(Get-Kept $root | ForEach-Object { $_.Path + '=' + $_.Content }) | Should -Be @("$Name=mine")
        @($result.Kept).Count | Should -Be 1
    }

    It 'Waits no longer than SwSetupRetrySeconds for all stuck entries together and leaves no empty kept folder (LB-8)' {
        $root = New-Swapped -Before {
            param($Root)
            Write-Text (Join-Parts $Root 'bin' 'mein.ps1') 'mine'
            Write-Text (Join-Parts $Root 'bin' 'zwei.ps1') 'mine too'
            Write-Text (Join-Parts $Root 'lib' 'zweit.txt') 'second'
            Write-Text (Join-Parts $Root 'lib' 'core' 'ui.ps1') 'my ui'
            Write-Text (Join-Parts $Root 'sweepr.ps1') 'my router'
            Write-Text (Join-Parts $Root '.sweepr-update' 'copy' 'sweepr.ps1') 'my router'
        }
        # The new version brings this name: your file has to go to a kept folder.
        Write-Text (Join-Parts $root 'bin' 'mein.ps1') 'shipped'
        $script:RealMove = (Get-Command -Name Move-SwSetupEntry -CommandType Function).ScriptBlock
        # What the real call does with a held file: create the folders above the destination, wait for
        # the given time, then fail.
        Mock Move-SwSetupEntry {
            if ($Source -match '[\\/]\.sweepr-update[\\/](old|copy)[\\/]') {
                $script:Asked.Add([double]$Seconds)
                $script:Tried[$Source] = $true
                [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Destination))
                Start-Sleep -Milliseconds ([int]([double]$Seconds * 1000))
                throw (New-Object System.IO.IOException('the file is in use'))
            }
            & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds
        }
        $script:SwSetupRetrySeconds = 2
        try {
            foreach ($run in 1..3) {
                $script:Asked = New-Object System.Collections.Generic.List[double]
                $script:Tried = @{}
                (Invoke-Complete $root).Finished | Should -BeFalse -Because "run $run"
                $script:Tried.Count | Should -BeGreaterThan 4 -Because "run $run tries every entry"
                ($script:Asked | Measure-Object -Sum).Sum | Should -BeLessOrEqual 2.5 -Because "run $run waits for all of them together"
                @([System.IO.Directory]::GetDirectories($root, 'kept-*')) | Should -BeNullOrEmpty -Because "run $run moved nothing there"
            }
        }
        finally { $script:SwSetupRetrySeconds = 1 }
    }

    # Whichever entry the run comes to first is the held one, so the order of the listing does not matter.
    It 'Goes on with all other entries when the first one it tries to <Action> is held (LB-8)' -ForEach @(
        @{ Action = 'delete' }
        @{ Action = 'keep' }
        @{ Action = 'put back' }
    ) {
        $root = New-Swapped -Before {
            param($Root)
            Write-Text (Join-Parts $Root 'bin' 'mein.ps1') 'mine'
            Write-Text (Join-Parts $Root 'lib' 'zweit.txt') 'second'
            Write-Text (Join-Parts $Root 'lib' 'core' 'ui.ps1') 'my ui'
            Write-Text (Join-Parts $Root 'lib' 'core' 'base.ps1') 'my base'
        }
        $script:HeldEntry = $null
        $script:Action = $Action
        $script:Aside = Join-Parts $root '.sweepr-update'
        $script:KeptPrefix = Join-Parts $root 'kept-'
        $script:RealMove = (Get-Command -Name Move-SwSetupEntry -CommandType Function).ScriptBlock
        $script:RealRemove = (Get-Command -Name Remove-SwSetupEntry -CommandType Function).ScriptBlock
        function script:Test-Aside([string]$Path) {
            return ($Path -match '[\\/]\.sweepr-update[\\/](old|copy)[\\/]' -and [System.IO.File]::Exists($Path) -and [System.IO.Path]::GetFileName($Path) -ne 'sweepr-files.txt')
        }
        function script:Test-Held([string]$Path) {
            if ($null -eq $script:HeldEntry) { $script:HeldEntry = $Path }
            return ($script:HeldEntry -eq $Path)
        }
        Mock Remove-SwSetupEntry {
            if ($script:Action -eq 'delete' -and (Test-Aside $Path) -and (Test-Held $Path)) { throw (New-Object System.IO.IOException('in use')) }
            & $script:RealRemove -Path $Path
        }
        Mock Move-SwSetupEntry {
            $keeps = $Destination.StartsWith($script:KeptPrefix, [System.StringComparison]::Ordinal)
            if ((Test-Aside $Source) -and (($script:Action -eq 'keep' -and $keeps) -or ($script:Action -eq 'put back' -and -not $keeps)) -and (Test-Held $Source)) {
                throw (New-Object System.IO.IOException('in use'))
            }
            & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds
        }
        $result = Invoke-Complete $root
        $result.Finished | Should -BeFalse
        $null -ne $script:HeldEntry | Should -BeTrue
        $left = @(foreach ($folder in 'old', 'copy') { foreach ($name in (Get-Files (Join-Parts $script:Aside $folder))) { "$folder/$name" } })
        $held = $script:HeldEntry.Substring($script:Aside.Length + 1).Replace('\', '/')
        @($left | Sort-Object) | Should -Be @(@($held, 'old/sweepr-files.txt') | Sort-Object)
        [System.IO.File]::Exists((Join-Parts $script:Aside 'cleanup.txt')) | Should -BeTrue
    }

    It 'Does not report success while something is left in <Folder> that it believes gone (LB-8)' -ForEach @(
        @{ Folder = 'old'; Name = 'bin/clean.ps1' }
        @{ Folder = 'copy'; Name = 'sweepr.ps1' }
    ) {
        $root = New-Swapped
        $script:Left = [System.IO.Path]::GetFullPath((Join-Relative (Join-Parts $root '.sweepr-update' $Folder) $Name))
        $script:RealRemove = (Get-Command -Name Remove-SwSetupEntry -CommandType Function).ScriptBlock
        # Says nothing and removes nothing.
        Mock Remove-SwSetupEntry { if ([System.IO.Path]::GetFullPath($Path) -ne $script:Left) { & $script:RealRemove -Path $Path } }
        $result = Invoke-Complete $root
        $result.Finished | Should -BeFalse
        [System.IO.File]::Exists($script:Left) | Should -BeTrue
        [System.IO.File]::Exists((Join-Parts $root '.sweepr-update' 'cleanup.txt')) | Should -BeTrue
        [System.IO.File]::Exists((Join-Parts $root '.sweepr-update' 'old' 'sweepr-files.txt')) | Should -BeTrue
    }

    It 'Keeps both files when two of them would have the same name in a kept folder, while tidying up (LB-8, S-1)' {
        $root = New-Swapped
        Write-Text (Join-Parts $root '.sweepr-update' 'old' 'sweepr.ps1') 'first change'
        Write-Text (Join-Parts $root '.sweepr-update' 'copy' 'sweepr.ps1') 'second change'
        $result = Invoke-Complete $root
        $result.Finished | Should -BeTrue
        @(Get-Kept $root | ForEach-Object { $_.Path + '=' + $_.Content } | Sort-Object) | Should -Be @('sweepr.ps1=first change', 'sweepr.ps1=second change')
        Get-KeptNames $root $result.Kept | Should -Be @('sweepr.ps1', 'sweepr.ps1')
    }

    It 'Keeps both files when two of them would have the same name in a kept folder, on the way back (LB-7, S-1)' {
        $root = New-MidSwap -Done 10
        Write-Text (Join-Parts $root '.sweepr-update' 'back' 'VERSION') 'earlier change'
        Write-Text (Join-Parts $root 'VERSION') 'later change'
        $result = Invoke-Undo $root
        $result.Success | Should -BeTrue -Because $result.Message
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
        @(Get-Kept $root | ForEach-Object { $_.Path + '=' + $_.Content } | Sort-Object) | Should -Be @('VERSION=earlier change', 'VERSION=later change')
        Get-KeptNames $root $result.Kept | Should -Be @('VERSION', 'VERSION')
        Assert-NoRest $root
    }

    It 'Leaves a file of yours where <Name> had been, once the new one is already set aside (LB-7)' -ForEach @(
        @{ Name = 'LICENSE'; Verb = 'add' }
        @{ Name = 'sweepr.ps1'; Verb = 'first' }
    ) {
        $old = [ordered]@{}
        foreach ($item in $script:OldFiles.Keys) { if ($Verb -eq 'add' -or $item -ne 'sweepr.ps1') { $old[$item] = $script:OldFiles[$item] } }
        $units = $script:Units
        if ($Verb -eq 'first') { $units = @($script:Units | Where-Object { $_ -ne 'commit sweepr.ps1' }) + 'first sweepr.ps1' }
        $root = New-MidSwap -Done 10 -Old $old -Units $units -JournalName 'undo.txt'
        Move-Any (Join-Parts $root $Name) (Join-Parts $root '.sweepr-update' 'back' $Name)
        Write-Text (Join-Parts $root $Name) 'mine'
        $result = Invoke-Undo $root
        $result.Success | Should -BeTrue -Because $result.Message
        Read-Text (Join-Parts $root $Name) | Should -BeExactly 'mine'
        Assert-NoRest $root
    }

    It 'Does not report success while back keeps a file that <Case> (LB-7)' -ForEach @(
        @{ Case = 'cannot be removed'; Throws = $true }
        @{ Case = 'a removal silently leaves'; Throws = $false }
    ) {
        $root = New-MidSwap -Done 10
        $back = Join-Parts $root '.sweepr-update' 'back'
        $script:Left = [System.IO.Path]::GetFullPath((Join-Parts $back 'lib' 'core' 'ui.ps1'))
        $script:Throws = $Throws
        $script:RealRemove = (Get-Command -Name Remove-SwSetupEntry -CommandType Function).ScriptBlock
        Mock Remove-SwSetupEntry {
            # The same file may be named with either separator.
            if ([System.IO.Path]::GetFullPath($Path) -ne $script:Left) { & $script:RealRemove -Path $Path }
            elseif ($script:Throws) { throw (New-Object System.IO.IOException('in use')) }
        }
        $result = Invoke-Undo $root
        $result.Success | Should -BeFalse
        [System.IO.File]::Exists($script:Left) | Should -BeTrue
        [System.IO.File]::Exists((Join-Parts $root '.sweepr-update' 'undo.txt')) | Should -BeTrue
        if ($Throws) {
            [System.IO.File]::Exists((Join-Parts $back 'sweepr-files.txt')) | Should -BeTrue -Because 'the list judges what is still there'
        }
    }

    It 'Removes the file list in back last (LB-7)' {
        $root = New-MidSwap -Done 10
        $script:Back = Join-Parts $root '.sweepr-update' 'back'
        $script:Removed = New-Object System.Collections.Generic.List[string]
        $script:RealRemove = (Get-Command -Name Remove-SwSetupEntry -CommandType Function).ScriptBlock
        Mock Remove-SwSetupEntry {
            if ($Path.StartsWith($script:Back, [System.StringComparison]::Ordinal) -and [System.IO.File]::Exists($Path)) { $script:Removed.Add($Path.Substring($script:Back.Length + 1).Replace('\', '/')) }
            & $script:RealRemove -Path $Path
        }
        (Invoke-Undo $root).Success | Should -BeTrue
        $script:Removed.Count | Should -BeGreaterThan 1
        $script:Removed[$script:Removed.Count - 1] | Should -BeExactly 'sweepr-files.txt'
    }
}

Describe 'The tools of the new version on the way back (LB-7)' {
    BeforeAll {
        $script:WithTools = [ordered]@{}
        foreach ($name in $script:NewFiles.Keys) { $script:WithTools[$name] = $script:NewFiles[$name] }
        $script:WithTools['bin/status.exe'] = 'new status'
        $script:Listed = [ordered]@{}
        foreach ($name in $script:WithTools.Keys) { if ($name -notlike 'bin/*.exe') { $script:Listed[$name] = $script:WithTools[$name] } }

        # The new version holds both tools, its file list names neither of them.
        function script:Set-ToolsUnlisted([string]$Root) {
            Write-Text (Join-Parts $Root '.sweepr-update' 'new' 'sweepr-files.txt') (Get-ListText $script:Listed)
        }
        function script:New-FailedUpdate([int]$Done, [scriptblock]$Before = {}) {
            $root = New-MidSwap -Done 0 -New $script:WithTools
            Set-ToolsUnlisted $root
            & $Before $root
            for ($i = 0; $i -lt $Done; $i++) { Invoke-Unit $root $script:Units[$i] }
            return $root
        }
        function script:New-StoppedInstall([string]$RootKind) {
            $root = New-TestFolder
            Write-Program (Join-Parts $root '.sweepr-update' 'new') $script:WithTools
            Set-ToolsUnlisted $root
            $units = @('add lib', 'add bin', 'add VERSION', 'add sweepr-files.txt', 'add sw.cmd', 'first sweepr.ps1')
            Write-Journal $root $units 'swap.txt' $RootKind
            foreach ($unit in $units[0..4]) { Invoke-Unit $root $unit }
            return $root
        }
        function script:Get-KeptFolders([string]$Root) {
            if (-not [System.IO.Directory]::Exists($Root)) { return @() }
            return @([System.IO.Directory]::GetDirectories($Root, 'kept-*'))
        }
    }

    It 'Deletes both tools of a failed update after <Done> units and keeps nothing (LB-7)' -ForEach @(
        @{ Done = 2 }
        @{ Done = 10 }
    ) {
        $root = New-FailedUpdate $Done
        $result = Invoke-Undo $root
        $result.Success | Should -BeTrue -Because $result.Message
        @($result.Kept) | Should -BeNullOrEmpty
        @(Get-KeptFolders $root) | Should -BeNullOrEmpty
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
        Assert-NoRest $root
    }

    It 'Deletes both tools of a stopped first installation with root <RootKind> and keeps nothing (LB-7)' -ForEach @(
        @{ RootKind = 'new' }
        @{ RootKind = 'existing' }
    ) {
        $root = New-StoppedInstall $RootKind
        $result = Repair-SwSetup -Root $root
        $result.State | Should -BeExactly 'Undone'
        @($result.Kept) | Should -BeNullOrEmpty
        @(Get-KeptFolders $root) | Should -BeNullOrEmpty
        @(Get-Files $root) | Should -BeNullOrEmpty
        [System.IO.Directory]::Exists($root) | Should -Be ($RootKind -eq 'existing')
    }

    It 'Keeps <Tool> when it is a link, and leaves its target (LB-7, S-4)' -ForEach @(
        @{ Tool = 'analyze.exe' }
        @{ Tool = 'status.exe' }
    ) {
        $target = New-TestFolder
        Write-Text (Join-Parts $target 'important.txt') 'important'
        $root = New-FailedUpdate 10 {
            param($Root)
            $file = Join-Parts $Root '.sweepr-update' 'new' 'bin' $Tool
            [System.IO.File]::Delete($file)
            $kind = 'SymbolicLink'
            if ($script:IsWindowsHost) { $kind = 'Junction' }
            [void](New-Item -ItemType $kind -Path $file -Target $target)
        }
        $result = Invoke-Undo $root
        $result.Success | Should -BeTrue -Because $result.Message
        @($result.Kept).Count | Should -Be 1
        $kept = [string]$result.Kept[0]
        $kept.Replace('\', '/') | Should -Match "/kept-\d{8}-\d{6}(-\d+)?/bin/$([regex]::Escape($Tool))$"
        ([System.IO.File]::GetAttributes($kept) -band [System.IO.FileAttributes]::ReparsePoint) | Should -Not -Be 0
        Read-Text (Join-Parts $target 'important.txt') | Should -BeExactly 'important'
        @([System.IO.Directory]::GetFileSystemEntries($target)).Count | Should -Be 1
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
        Assert-NoRest $root
    }
}

Describe 'Something that appears where a folder belongs, after a stop on the way back (LB-7, LB-8)' {
    BeforeAll {
        # The way back has moved the new folder to back\ and ends before the old one is back. That folder
        # holds a file of your own by then, and something else appears where it belongs.
        function script:New-Between([string]$Folder, [string]$Kind) {
            $done = 1
            if ($Folder -eq 'bin') { $done = 2 }
            $root = New-MidSwap -Done $done -JournalName 'undo.txt'
            $place = Join-Parts $root $Folder
            Move-Any $place (Join-Parts $root '.sweepr-update' 'back' $Folder)
            Write-Text (Join-Parts $root '.sweepr-update' 'back' $Folder 'mein.txt') 'my own'
            $outside = New-TestFolder
            Write-Text (Join-Parts $outside 'there.txt') 'outside'
            $content = '<link>'
            switch ($Kind) {
                'a file' { Write-Text $place 'my file'; $content = 'my file' }
                'a link to a folder' { New-FolderLink $place $outside }
                'a link without a target' { New-FolderLink $place (New-TestFolder) -Dangling }
            }
            return [pscustomobject]@{ Root = $root; Outside = $outside; Entry = "$Folder=$content" }
        }
        function script:Assert-Outside([string]$Outside) {
            @(Get-Files $Outside) | Should -Be @('there.txt') -Because 'nothing goes through the link'
            Read-Text (Join-Parts $Outside 'there.txt') | Should -BeExactly 'outside'
        }
        function script:Assert-AllThere($Case, [string]$Folder, [string]$Kind) {
            $root = $Case.Root
            Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
            Assert-NoRest $root
            Assert-Outside $Case.Outside
            $kept = @(Get-Kept $root)
            @($kept | ForEach-Object { $_.Path + '=' + $_.Content } | Sort-Object) | Should -Be @(@($Case.Entry, "$Folder/mein.txt=my own") | Sort-Object)
            if ($Kind -eq 'a link to a folder') {
                $link = Join-Parts $root @($kept | Where-Object { $_.Path -eq $Folder })[0].Folder $Folder
                Read-Text (Join-Parts $link 'there.txt') | Should -BeExactly 'outside' -Because 'it is still that link'
            }
        }
    }

    It 'Loses nothing when <Kind> stands where <Folder> belongs (LB-7, LB-8, S-1, S-4)' -ForEach @(
        @{ Folder = 'lib'; Kind = 'a file' }
        @{ Folder = 'lib'; Kind = 'a link without a target' }
        @{ Folder = 'lib'; Kind = 'a link to a folder' }
        @{ Folder = 'bin'; Kind = 'a file' }
        @{ Folder = 'bin'; Kind = 'a link without a target' }
        @{ Folder = 'bin'; Kind = 'a link to a folder' }
    ) {
        $case = New-Between $Folder $Kind
        $result = Repair-SwSetup -Root $case.Root
        if ($result.State -ne 'Undone') { $result = Repair-SwSetup -Root $case.Root }
        $result.State | Should -BeExactly 'Undone' -Because $result.Message
        Assert-AllThere $case $Folder $Kind
    }

    It 'Leaves <Kind> in its kept folder when the move after it fails, and finishes later (LB-8, S-1, S-4)' -ForEach @(
        @{ Kind = 'a file' }
        @{ Kind = 'a link without a target' }
        @{ Kind = 'a link to a folder' }
    ) {
        $case = New-Between 'lib' $Kind
        $script:RealMove = (Get-Command -Name Move-SwSetupEntry -CommandType Function).ScriptBlock
        $script:Refuse = $true
        Mock Move-SwSetupEntry {
            if ($script:Refuse -and $Source -like '*mein.txt') { throw (New-Object System.IO.IOException('the file is in use')) }
            & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds
        }
        (Repair-SwSetup -Root $case.Root).State | Should -BeExactly 'Stuck'
        @(Get-Kept $case.Root | ForEach-Object { $_.Path + '=' + $_.Content }) | Should -Be @($case.Entry)
        Read-Text (Join-Parts $case.Root '.sweepr-update' 'back' 'lib' 'mein.txt') | Should -BeExactly 'my own'
        Assert-Outside $case.Outside

        $script:Refuse = $false
        $result = Repair-SwSetup -Root $case.Root
        $result.State | Should -BeExactly 'Undone' -Because $result.Message
        Assert-AllThere $case 'lib' $Kind
    }
}

Describe 'A file list that is a link (LB-7, LB-8)' {
    BeforeAll {
        # Replaces the list at Path by a link. What a link to a file points to is a correct list, and it is
        # held without any sharing while the repair runs: whoever opens it does not get past it.
        function script:Set-ListLink([string]$Path, [string]$Kind) {
            $outside = New-TestFolder
            $target = Join-Parts $outside 'list.txt'
            [System.IO.File]::Move($Path, $target)
            $case = [pscustomobject]@{ Outside = $outside; Target = $target; Text = (Read-Text $target); Made = $true }
            switch ($Kind) {
                'a link to a correct list' {
                    try { [void](New-Item -ItemType SymbolicLink -Path $Path -Target $target -ErrorAction Stop) }
                    catch { if (-not $script:IsWindowsHost) { throw }; $case.Made = $false }
                }
                'a link to a folder' { New-FolderLink $Path $outside }
                'a link without a target' { New-FolderLink $Path (New-TestFolder) -Dangling }
            }
            return $case
        }
        function script:Invoke-Held($Case, [string]$Root) {
            $stream = [System.IO.File]::Open($Case.Target, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
            try { return (Repair-SwSetup -Root $Root) }
            finally { $stream.Dispose() }
        }
    }

    It 'Deletes nothing and finishes the tidying when the old list is <Kind> (LB-8, S-2, S-4)' -ForEach @(
        @{ Kind = 'a link to a correct list' }
        @{ Kind = 'a link to a folder' }
        @{ Kind = 'a link without a target' }
    ) {
        $root = New-Swapped
        $case = Set-ListLink (Join-Parts $root '.sweepr-update' 'old' 'sweepr-files.txt') $Kind
        if (-not $case.Made) { Set-ItResult -Skipped -Because 'this account cannot create a link to a file'; return }
        $result = Invoke-Held $case $root
        $result.State | Should -BeExactly 'Finished' -Because $result.Message
        Get-Program $root | Should -Be (Get-Expected $script:NewFiles)
        Assert-NoRest $root
        $kept = @(Get-Kept $root | ForEach-Object { $_.Path + '=' + $_.Content })
        foreach ($name in $script:OldFiles.Keys) { $kept | Should -Contain ($name + '=' + $script:OldFiles[$name]) }
        $kept | Should -Contain 'sweepr-files.txt=<link>'
        Read-Text $case.Target | Should -BeExactly $case.Text
        @(Get-Files $case.Outside) | Should -Be @('list.txt')
    }

    It 'Takes the update back and deletes nothing on the word of a new list that is <Kind> (LB-7, S-2, S-4)' -ForEach @(
        @{ Kind = 'a link to a correct list' }
        @{ Kind = 'a link to a folder' }
        @{ Kind = 'a link without a target' }
    ) {
        $root = New-MidSwap -Done 10 -JournalName 'undo.txt'
        $case = Set-ListLink (Join-Parts $root 'sweepr-files.txt') $Kind
        if (-not $case.Made) { Set-ItResult -Skipped -Because 'this account cannot create a link to a file'; return }
        $result = Invoke-Held $case $root
        $result.State | Should -BeExactly 'Undone' -Because $result.Message
        Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
        Assert-NoRest $root
        $kept = @(Get-Kept $root | ForEach-Object { $_.Path + '=' + $_.Content })
        # Nothing is known about the new files, the router and the launchers included: any may be edited.
        foreach ($name in 'VERSION', 'install.ps1', 'LICENSE', 'bin/clean.ps1', 'lib/core/base.ps1', 'lib/core/ui.ps1', 'sweepr.ps1', 'sw.cmd', 'sweepr.cmd') {
            $kept | Should -Contain ($name + '=' + $script:NewFiles[$name])
        }
        $kept | Should -Contain 'sweepr-files.txt=<link>'
        Read-Text $case.Target | Should -BeExactly $case.Text
        @(Get-Files $case.Outside) | Should -Be @('list.txt')
    }
}

Describe 'A journal that cannot be read on the way back (LB-7, LB-9)' {
    BeforeAll {
        # A reason that names the journal, as part of the message of an update that could not be undone yet.
        function script:Get-StuckPattern([string]$Root) {
            return '^The update failed and could not be undone yet: .*(swap|undo)\.txt.*\. Close other programs that use ' + [regex]::Escape($Root) + ' and run sw again\.$'
        }
    }
    AfterEach {
        if ($script:Held) { $script:Held.Dispose(); $script:Held = $null }
    }

    It 'Says which file it could not read and changes nothing with <Journal> (LB-7)' -ForEach @(
        @{ Journal = 'swap.txt' }
        @{ Journal = 'undo.txt' }
    ) {
        $root = New-MidSwap -Done 10 -JournalName $Journal
        $before = Get-Snapshot $root
        $script:Held = [System.IO.File]::Open((Join-Parts $root '.sweepr-update' $Journal), [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        $result = Invoke-Undo $root
        $script:Held.Dispose()
        $script:Held = $null
        $result.Success | Should -BeFalse
        $result.Message | Should -Match (Get-StuckPattern $root)
        @($result.Kept) | Should -BeNullOrEmpty
        Get-Snapshot $root | Should -Be $before
    }

    It 'Is Stuck with a reason, or done, when the journal is held from its reading number <_> on (LB-9)' -ForEach @(1, 2, 3, 4, 5, 6) {
        $script:Held = $null
        # Everything but the router is swapped: the update can only go back.
        $root = New-MidSwap -Done 9
        $before = Get-Snapshot $root
        $script:RealRead = (Get-Command -Name Read-SwSetupJournal -CommandType Function).ScriptBlock
        $script:Reads = 0
        $script:From = $_
        Mock Read-SwSetupJournal {
            $script:Reads++
            $file = Join-Parts $Root '.sweepr-update' 'swap.txt'
            if ($script:Reads -ge $script:From -and -not $script:Held -and [System.IO.File]::Exists($file)) {
                $script:Held = [System.IO.File]::Open($file, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
            }
            & $script:RealRead -Root $Root
        }
        $result = Repair-SwSetup -Root $root
        if ($script:Held) { $script:Held.Dispose(); $script:Held = $null }
        if ($result.State -eq 'Undone') {
            Get-Program $root | Should -Be (Get-Expected $script:OldFiles)
            Assert-NoRest $root
        }
        else {
            $result.State | Should -BeExactly 'Stuck'
            $result.Message | Should -Match (Get-StuckPattern $root)
            Get-Snapshot $root | Should -Be $before
        }
    }
}
