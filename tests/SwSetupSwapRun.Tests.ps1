# Sweepr - tests for Invoke-SwSetupSwap in lib\setup\swap.ps1: the sequence of a swap (LB-2 to LB-6),
# its failures and messages, the stop with Ctrl+C, and the rules for the source of swap.ps1.
#
# The rule numbers in the test names (LB-, LA- and S-) number the rules and the safety invariants of the
# setup. Staging, units and the check before the swap are in SwSetupSwapStage; interrupting the sequence
# after every change is in SwSetupSwapStates.
#
# Interface pinned here:
#   Invoke-SwSetupSwap -Source -Root -Tools -Kind -Version   Success, Message, Kept, Pending; takes and
#       releases the lock itself, never throws. Kind and Version are what the caller read before.
#
# Platform notes:
#   - The Windows system folder comes from Get-SwSetupKnownFolder, which is replaced.
#   - Linux renames and deletes files that are open, Windows does not. Where a test depends on that, the
#     rename or removal call is replaced by one that fails for the held file, as Windows would. The lock
#     file can never be removed by a call while it is open; the replaced removal call always refuses it.
#   - Tests marked [W] need Windows and are skipped elsewhere.

BeforeDiscovery {
    $script:IsWindowsHost = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
}

BeforeAll {
    $script:IsWindowsHost = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:SwapFile = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'swap.ps1')
    $script:Utf8 = New-Object System.Text.UTF8Encoding($false)
    $script:Pwsh = (Get-Process -Id $PID).Path

    . $script:SwapFile
    $script:SwSetupRetrySeconds = 1
    $script:SwSetupUndoSeconds = 10

    $script:FakeWindows = [System.IO.Path]::Combine([string]$TestDrive, 'machine')
    $script:MsgBusy = 'Sweepr is being changed in another window. Try again in a moment.'
    $script:MsgFailed = '^The update failed: [\s\S]+ Sweepr 1\.0\.0 is still installed\.$'
    $script:MsgFailedNew = '^The installation failed: [\s\S]+ Nothing was installed\.$'
    $script:MsgStuck = '^The update failed and could not be undone yet: [\s\S]+ Close other programs that use [\s\S]+ and run sw again\.$'
    $script:MsgCannotUse = '^Cannot use [\s\S]+: [\s\S]+\. Nothing was changed\.$'
    $script:MsgUnfinished = '^A previous update could not be finished: [\s\S]+ cannot be moved or deleted\. Close programs that use it, or move it elsewhere yourself, then try again\. Nothing was changed\.$'

    $script:OldFiles = [ordered]@{
        'sweepr.ps1' = 'old router'; 'install.ps1' = 'old install'; 'VERSION' = '1.0.0'; 'NOTICE.md' = 'old notice'
        'bin/clean.ps1' = 'old clean'; 'bin/analyze.exe' = 'old analyze'; 'lib/core/base.ps1' = 'old base'; 'lib/core/ui.ps1' = 'old ui'
        'sw.cmd' = 'old launcher'; 'sweepr.cmd' = 'old launcher'
    }
    $script:SourceFiles = [ordered]@{
        'sweepr.ps1' = 'new router'; 'install.ps1' = 'new install'; 'VERSION' = '2.0.0'; 'LICENSE' = 'new license'
        'bin/clean.ps1' = 'new clean'; 'bin/analyze.exe' = 'new analyze'; 'lib/core/base.ps1' = 'new base'; 'lib/core/ui.ps1' = 'new ui'
        'lib/setup/recovery.ps1' = 'new recovery'
    }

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
    function script:Write-Program([string]$Folder, $Files) {
        foreach ($name in $Files.Keys) { Write-Text (Join-Relative $Folder $name) ([string]$Files[$name]) }
        $names = [string[]]@($Files.Keys)
        [System.Array]::Sort($names, [System.StringComparer]::Ordinal)
        Write-Text (Join-Parts $Folder 'sweepr-files.txt') ((@($names | ForEach-Object { (Get-TextHash ([string]$Files[$_])) + '  ' + $_ }) -join "`n") + "`n")
    }
    function script:New-Installed {
        $root = New-TestFolder
        Write-Program $root $script:OldFiles
        return $root
    }
    function script:New-Source {
        $source = New-TestFolder
        foreach ($name in $script:SourceFiles.Keys) { Write-Text (Join-Relative $source $name) ([string]$script:SourceFiles[$name]) }
        return $source
    }
    function script:Add-Own([string]$Root) {
        Write-Text (Join-Parts $Root 'bin' 'mein.ps1') 'my script'
        Write-Text (Join-Parts $Root 'notizen.txt') 'my notes'
        Write-Text (Join-Parts $Root 'data' 'einstellungen.json') 'my data'
        Write-Text (Join-Parts $Root 'operations.log') 'my log'
    }

    # Every file below a folder as "path=content"; links are not entered.
    function script:Get-Tree([string]$Folder) {
        if (-not [System.IO.Directory]::Exists($Folder)) { return @() }
        $found = New-Object System.Collections.Generic.List[string]
        $pending = New-Object System.Collections.Generic.Stack[string]
        $pending.Push($Folder)
        while ($pending.Count -gt 0) {
            foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($pending.Pop())) {
                $relative = $entry.Substring($Folder.Length + 1).Replace('\', '/')
                if ($relative -eq '.sweepr-update/lock' -or $relative -eq 'lock') { continue }
                $isLink = ([System.IO.File]::GetAttributes($entry) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0
                if ([System.IO.Directory]::Exists($entry)) { if ($isLink) { $found.Add($relative + '=<link>') } else { $pending.Push($entry) } }
                else { $found.Add($relative + '=' + [System.IO.File]::ReadAllText($entry)) }
            }
        }
        return @($found.ToArray() | Sort-Object)
    }
    # The tree without the work folder and the kept folders.
    function script:Get-Program([string]$Root) { return @(Get-Tree $Root | Where-Object { $_ -notmatch '^(\.sweepr-update|kept-[^/]+)/' }) }
    function script:Get-Kept([string]$Root) {
        return @(Get-Tree $Root | Where-Object { $_ -match '^kept-\d{8}-\d{6}(-\d+)?/' } | ForEach-Object { $_.Substring($_.IndexOf('/') + 1) })
    }

    # The new version is complete: exactly the program set, the source content and a list that fits.
    function script:Assert-NewVersion([string]$Root, [string[]]$Own = @()) {
        $program = @(Get-Program $Root | Where-Object { $Own -notcontains $_.Substring(0, $_.IndexOf('=')) })
        $names = @($program | ForEach-Object { $_.Substring(0, $_.IndexOf('=')) })
        $expected = @(@($script:SourceFiles.Keys) + @('sw.cmd', 'sweepr.cmd', 'sweepr-files.txt') | Sort-Object)
        $names | Should -Be $expected
        foreach ($name in $script:SourceFiles.Keys) { Read-Text (Join-Relative $Root $name) | Should -BeExactly $script:SourceFiles[$name] }
        $lines = @((Read-Text (Join-Parts $Root 'sweepr-files.txt')).TrimEnd("`n").Split("`n"))
        $lines.Count | Should -Be ($expected.Count - 1)
        foreach ($line in $lines) { $line.Substring(0, 64) | Should -BeExactly (Get-TextHash (Read-Text (Join-Relative $Root $line.Substring(66)))) }
        Read-Text (Join-Parts $Root 'sw.cmd') | Should -Match 'sweepr\.ps1'
    }
    function script:Assert-NoJournal([string]$Root) {
        foreach ($name in 'swap.txt', 'undo.txt', 'cleanup.txt') { [System.IO.File]::Exists((Join-Parts $Root '.sweepr-update' $name)) | Should -BeFalse -Because "no $name is left" }
    }
    function script:Assert-Unlocked([string]$Root) {
        $lock = Open-SwSetupLock -Root $Root
        $lock | Should -Not -BeNullOrEmpty
        $lock.Dispose()
    }
    function script:Invoke-Swap {
        param([string]$Root, [string]$Source = $script:Source, [string]$Kind = 'Installed', [string]$Version = '1.0.0', [string[]]$Tools = @('analyze'))
        $result = @(Invoke-SwSetupSwap -Source $Source -Root $Root -Tools $Tools -Kind $Kind -Version $Version)
        $result.Count | Should -Be 1
        return $result[0]
    }

    $script:RealMove = (Get-Command -Name Move-SwSetupEntry -CommandType Function -ErrorAction SilentlyContinue).ScriptBlock
    $script:RealOver = (Get-Command -Name Move-SwSetupFileOver -CommandType Function -ErrorAction SilentlyContinue).ScriptBlock
    $script:RealRemove = (Get-Command -Name Remove-SwSetupEntry -CommandType Function -ErrorAction SilentlyContinue).ScriptBlock
    $script:RealOpen = (Get-Command -Name Open-SwSetupLock -CommandType Function -ErrorAction SilentlyContinue).ScriptBlock
    $script:RealWrite = (Get-Command -Name Write-SwSetupNewFile -CommandType Function -ErrorAction SilentlyContinue).ScriptBlock

    # Source rules for swap.ps1.
    function script:Get-Ast([string]$Path) {
        if (-not [System.IO.File]::Exists($Path)) { throw "missing file: $Path" }
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        if (@($errors).Count -gt 0) { throw "parse errors in $Path" }
        return $ast
    }
    function script:Get-Calls([string]$Path) {
        $ast = Get-Ast $Path
        foreach ($node in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
            [pscustomobject]@{ Kind = 'Command'; Name = [string]$node.GetCommandName(); Type = ''; Text = $node.Extent.Text }
        }
        foreach ($node in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)) {
            $type = ''
            if ($node.Expression -is [System.Management.Automation.Language.TypeExpressionAst]) { $type = $node.Expression.TypeName.FullName -replace '^System\.', '' }
            [pscustomobject]@{ Kind = 'Method'; Name = [string]$node.Member.Extent.Text; Type = $type; Text = $node.Extent.Text }
        }
    }
}

Describe 'A swap that works (LB-3)' {
    BeforeEach {
        Mock Get-SwSetupKnownFolder { Join-Parts $script:FakeWindows $Name }
        # Windows refuses to remove the open lock file.
        Mock Remove-SwSetupEntry { if ([System.IO.Path]::GetFileName($Path) -eq 'lock') { throw (New-Object System.IO.IOException('in use')) } & $script:RealRemove -Path $Path }
        $script:Source = New-Source
    }

    It 'Updates an installation and leaves no work folder (LB-3)' {
        $root = New-Installed
        $result = Invoke-Swap $root
        $result.Success | Should -BeTrue
        $result.Pending | Should -BeFalse
        @($result.Kept) | Should -BeNullOrEmpty
        Assert-NewVersion $root
        [System.IO.Directory]::Exists((Join-Parts $root '.sweepr-update')) | Should -BeFalse
        @(Get-Kept $root) | Should -BeNullOrEmpty
        Assert-Unlocked $root
    }

    It 'Drops a file that the new version no longer has (LB-4)' {
        $root = New-Installed
        (Invoke-Swap $root).Success | Should -BeTrue
        [System.IO.File]::Exists((Join-Parts $root 'NOTICE.md')) | Should -BeFalse
    }

    It 'Succeeds when the lock file cannot be removed by a call (LB-2)' {
        $root = New-Installed
        (Invoke-Swap $root).Success | Should -BeTrue
        Should -Invoke Remove-SwSetupEntry -Times 1
        Assert-NewVersion $root
        Assert-NoJournal $root
    }

    It 'Installs into a folder that does not exist yet (LB-3)' {
        $root = Join-Parts (New-TestFolder) 'programs' 'sweepr'
        $result = Invoke-Swap $root -Kind 'Missing' -Version 'unknown'
        $result.Success | Should -BeTrue
        Assert-NewVersion $root
        Assert-NoJournal $root
    }

    It 'Treats <Before> before and <Kind> at the lock as the same (LB-3)' -ForEach @(
        @{ Before = 'Missing'; Kind = 'an empty folder'; Exists = $true }
        @{ Before = 'Empty'; Kind = 'no folder'; Exists = $false }
    ) {
        $root = Join-Parts (New-TestFolder) 'sweepr'
        if ($Exists) { [void][System.IO.Directory]::CreateDirectory($root) }
        (Invoke-Swap $root -Kind $Before -Version 'unknown').Success | Should -BeTrue
        Assert-NewVersion $root
    }

    It 'Leaves a kept folder of an earlier run as it is (S-1)' {
        $root = Join-Parts (New-TestFolder) 'sweepr'
        Write-Text (Join-Parts $root 'kept-20270101-120000' 'bin' 'mein.ps1') 'earlier'
        (Invoke-Swap $root -Kind 'Empty' -Version 'unknown').Success | Should -BeTrue
        Read-Text (Join-Parts $root 'kept-20270101-120000' 'bin' 'mein.ps1') | Should -BeExactly 'earlier'
    }

    It 'Leaves your own files, the data folder and the logs in place (S-6)' {
        $root = New-Installed
        Add-Own $root
        (Invoke-Swap $root).Success | Should -BeTrue
        Assert-NewVersion $root -Own @('bin/mein.ps1', 'notizen.txt', 'data/einstellungen.json', 'operations.log')
        Read-Text (Join-Parts $root 'bin' 'mein.ps1') | Should -BeExactly 'my script'
        Read-Text (Join-Parts $root 'notizen.txt') | Should -BeExactly 'my notes'
        Read-Text (Join-Parts $root 'data' 'einstellungen.json') | Should -BeExactly 'my data'
        Read-Text (Join-Parts $root 'operations.log') | Should -BeExactly 'my log'
        @(Get-Kept $root) | Should -BeNullOrEmpty
    }

    It 'Keeps a changed program file and names it (S-1)' {
        $root = New-Installed
        Write-Text (Join-Parts $root 'lib' 'core' 'ui.ps1') 'my change'
        $result = Invoke-Swap $root
        $result.Success | Should -BeTrue
        # Kept holds full paths.
        @($result.Kept).Count | Should -Be 1
        $path = [string]$result.Kept[0]
        $path.StartsWith($root + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase) | Should -BeTrue
        $path.Substring($root.Length + 1).Replace('\', '/') | Should -Match '^kept-\d{8}-\d{6}(-\d+)?/lib/core/ui\.ps1$'
        Read-Text $path | Should -BeExactly 'my change'
        Get-Kept $root | Should -Be @('lib/core/ui.ps1=my change')
        Assert-NewVersion $root
    }

    It 'Succeeds with Pending when an entry cannot be moved while tidying up (LB-8)' {
        $root = New-Installed
        Add-Own $root
        Mock Move-SwSetupEntry { if ($Source -like '*mein.ps1') { throw (New-Object System.IO.IOException('in use')) } & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds }
        $result = Invoke-Swap $root
        $result.Success | Should -BeTrue
        $result.Pending | Should -BeTrue
        Read-Text (Join-Parts $root 'sweepr.ps1') | Should -BeExactly 'new router'
        [System.IO.File]::Exists((Join-Parts $root '.sweepr-update' 'cleanup.txt')) | Should -BeTrue
        Read-Text (Join-Parts $root '.sweepr-update' 'old' 'bin' 'mein.ps1') | Should -BeExactly 'my script'
        Assert-Unlocked $root
    }

    It 'Swaps in the order lib, bin, files, file list, launchers, sweepr.ps1 (LB-5)' {
        $root = New-Installed
        $script:Calls = New-Object System.Collections.Generic.List[string]
        $script:Base = $root.Length + 1
        Mock Move-SwSetupEntry {
            $script:Calls.Add(('move {0} > {1}' -f $Source.Substring($script:Base), $Destination.Substring($script:Base)).Replace('\', '/'))
            & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds
        }
        Mock Move-SwSetupFileOver {
            $script:Calls.Add(('over {0} > {1}' -f $Source.Substring($script:Base), $Destination.Substring($script:Base)).Replace('\', '/'))
            & $script:RealOver -Source $Source -Destination $Destination -Seconds $Seconds
        }
        (Invoke-Swap $root).Success | Should -BeTrue
        $calls = @($script:Calls)
        $start = [array]::IndexOf($calls, 'move .sweepr-update/swap.tmp > .sweepr-update/swap.txt')
        $end = [array]::IndexOf($calls, 'move .sweepr-update/swap.txt > .sweepr-update/cleanup.txt')
        $start | Should -BeGreaterThan -1
        $end | Should -BeGreaterThan $start
        @($calls[0..$start] | Where-Object { $_ -notmatch '> \.sweepr-update/' }) | Should -BeNullOrEmpty
        $units = @($calls[($start + 1)..($end - 1)])
        $units.Count | Should -Be 15
        $units[0..3] | Should -Be @('move lib > .sweepr-update/old/lib', 'move .sweepr-update/new/lib > lib', 'move bin > .sweepr-update/old/bin', 'move .sweepr-update/new/bin > bin')
        @($units[4..9] | Sort-Object) | Should -Be @(@(
                'move VERSION > .sweepr-update/old/VERSION', 'move .sweepr-update/new/VERSION > VERSION',
                'move install.ps1 > .sweepr-update/old/install.ps1', 'move .sweepr-update/new/install.ps1 > install.ps1',
                'move .sweepr-update/new/LICENSE > LICENSE', 'move NOTICE.md > .sweepr-update/old/NOTICE.md') | Sort-Object)
        $units[10..11] | Should -Be @('move sweepr-files.txt > .sweepr-update/old/sweepr-files.txt', 'move .sweepr-update/new/sweepr-files.txt > sweepr-files.txt')
        @($units[12..13] | Sort-Object) | Should -Be @('over .sweepr-update/new/sw.cmd > sw.cmd', 'over .sweepr-update/new/sweepr.cmd > sweepr.cmd')
        $units[14] | Should -BeExactly 'over .sweepr-update/new/sweepr.ps1 > sweepr.ps1'
    }

    It 'Writes the copies, recover.ps1 and the journal before the first unit moves (LB-3)' {
        $root = New-Installed
        $files = @((Join-Relative $root 'lib/core/base.ps1'), (Join-Relative $root 'bin/analyze.exe'))
        foreach ($file in $files) { [System.IO.File]::SetAttributes($file, [System.IO.FileAttributes]::ReadOnly) }
        $script:Seen = $null
        $script:ReadOnly = @()
        Mock Move-SwSetupEntry {
            if ($null -eq $script:Seen -and $Destination -match '[\\/]old[\\/]') {
                $top = [System.IO.Path]::GetDirectoryName($Source)
                $script:Seen = @(Get-Tree (Join-Parts $top '.sweepr-update'))
                $script:ReadOnly = @(foreach ($file in (Join-Relative $top 'lib/core/base.ps1'), (Join-Relative $top 'bin/analyze.exe')) {
                        [System.IO.File]::GetAttributes($file) -band [System.IO.FileAttributes]::ReadOnly
                    })
            }
            & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds
        }
        try { (Invoke-Swap $root).Success | Should -BeTrue }
        finally {
            foreach ($file in [System.IO.Directory]::GetFiles($root, '*', [System.IO.SearchOption]::AllDirectories)) { [System.IO.File]::SetAttributes($file, [System.IO.FileAttributes]::Normal) }
        }
        $seen = @{}
        foreach ($item in $script:Seen) { $at = $item.IndexOf('='); $seen[$item.Substring(0, $at)] = $item.Substring($at + 1) }
        $seen['copy/sweepr.ps1'] | Should -BeExactly 'old router'
        $seen['copy/sw.cmd'] | Should -BeExactly 'old launcher'
        $seen['copy/sweepr.cmd'] | Should -BeExactly 'old launcher'
        $seen['recover.ps1'] | Should -BeExactly 'new recovery'
        $seen.ContainsKey('swap.tmp') | Should -BeFalse
        $seen['new/sweepr.ps1'] | Should -BeExactly 'new router'
        $journal = [string]$seen['swap.txt']
        $journal.Contains("`r") | Should -BeFalse
        $journal | Should -Match '^sweepr-swap 1\nfrom 1\.0\.0\nto 2\.0\.0\nroot existing\nreplace lib\nreplace bin\n'
        $journal | Should -Match '\nreplace sweepr-files\.txt\nover sw(eepr)?\.cmd\nover sw(eepr)?\.cmd\ncommit sweepr\.ps1\n$'
        $journal | Should -Match '\nadd LICENSE\n'
        $journal | Should -Match '\ndrop NOTICE\.md\n'
        $script:ReadOnly | Should -Be @(0, 0)
    }

    It 'Writes a journal for a new installation with root new and first (LB-3)' {
        $root = Join-Parts (New-TestFolder) 'sweepr'
        $script:Seen = $null
        $script:Root2 = $root
        Mock Move-SwSetupEntry {
            if ($null -eq $script:Seen -and $Source -match '[\\/]new[\\/]lib$') { $script:Seen = Read-Text (Join-Parts $script:Root2 '.sweepr-update' 'swap.txt') }
            & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds
        }
        (Invoke-Swap $root -Kind 'Missing' -Version 'unknown').Success | Should -BeTrue
        $script:Seen | Should -Match '^sweepr-swap 1\nfrom -\nto 2\.0\.0\nroot new\nadd lib\nadd bin\n'
        $script:Seen | Should -Match '\nfirst sweepr\.ps1\n$'
    }
}

Describe 'A swap that is refused before it changes anything (LB-2, LB-3)' {
    BeforeEach {
        Mock Get-SwSetupKnownFolder { Join-Parts $script:FakeWindows $Name }
        $script:Source = New-Source
        $script:Root = New-Installed
        Add-Own $script:Root
        $script:Before = Get-Tree $script:Root
        $script:Held = $null
    }
    AfterEach { if ($script:Held) { $script:Held.Dispose() } }

    It 'Says Sweepr is being changed while another run holds the lock (LB-2)' {
        $script:Held = Open-SwSetupLock -Root $script:Root
        $result = Invoke-Swap $script:Root
        $result.Success | Should -BeFalse
        $result.Message | Should -BeExactly $script:MsgBusy
        Get-Tree $script:Root | Should -Be $script:Before
    }

    It 'Says it cannot use the folder without the right to write there (LB-3)' {
        Mock Open-SwSetupLock { throw (New-Object System.UnauthorizedAccessException('access denied')) }
        $result = Invoke-Swap $script:Root
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgCannotUse
        Get-Tree $script:Root | Should -Be $script:Before
    }

    It 'Reads the journal again under the lock (LB-2)' {
        Mock Open-SwSetupLock {
            Write-Text (Join-Parts $Root '.sweepr-update' 'cleanup.txt') "sweepr-swap 1`nfrom 0.9.0`nto 1.0.0`nroot existing`nreplace lib`ncommit sweepr.ps1`n"
            Write-Text (Join-Parts $Root '.sweepr-update' 'old' 'bin' 'mein.ps1') 'from the other run'
            return (& $script:RealOpen -Root $Root)
        }
        $result = Invoke-Swap $script:Root
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgUnfinished
        Get-Program $script:Root | Should -Be @($script:Before)
        Read-Text (Join-Parts $script:Root '.sweepr-update' 'old' 'bin' 'mein.ps1') | Should -BeExactly 'from the other run'
        [System.IO.File]::Exists((Join-Parts $script:Root '.sweepr-update' 'cleanup.txt')) | Should -BeTrue
    }

    It 'Says a previous update is unfinished, with the path, while <Entry> is there (LB-3)' -ForEach @(
        @{ Entry = 'old/bin/mein.ps1' }
        @{ Entry = 'back/lib/x.ps1' }
        @{ Entry = 'swap.txt' }
        @{ Entry = 'undo.txt' }
        @{ Entry = 'cleanup.txt' }
    ) {
        $path = Join-Relative (Join-Parts $script:Root '.sweepr-update') $Entry
        Write-Text $path "sweepr-swap 1`nfrom 0.9.0`nto 1.0.0`nroot existing`nreplace lib`ncommit sweepr.ps1`n"
        $before = Get-Tree $script:Root
        $result = Invoke-Swap $script:Root
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgUnfinished
        $top = $Entry.Split('/')[0]
        $result.Message.Replace('\', '/') | Should -Match ([regex]::Escape('.sweepr-update/' + $top))
        Get-Tree $script:Root | Should -Be $before
    }

    It 'Says Sweepr is being changed when <Case> differs from what was read before the lock (LB-3)' -ForEach @(
        @{ Case = 'the version'; Kind = 'Installed'; Version = '0.9.0' }
        @{ Case = 'the kind'; Kind = 'Missing'; Version = 'unknown' }
    ) {
        $result = Invoke-Swap $script:Root -Kind $Kind -Version $Version
        $result.Success | Should -BeFalse
        $result.Message | Should -BeExactly $script:MsgBusy
        Get-Tree $script:Root | Should -Be $script:Before
    }

    It 'Says the file is in use, with its path, while <Name> is held (LB-3)' -ForEach @(
        @{ Name = 'bin/analyze.exe' }
        @{ Name = 'lib/core/base.ps1' }
    ) {
        $file = Join-Relative $script:Root $Name
        $stream = [System.IO.File]::Open($file, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        try { $result = Invoke-Swap $script:Root } finally { $stream.Dispose() }
        $result.Success | Should -BeFalse
        $result.Message | Should -BeExactly "$file is in use. Close other Sweepr windows and try again. Nothing was changed."
        Get-Program $script:Root | Should -Be $script:Before
    }

    It 'Says it cannot use the folder when a folder stands where <Name> belongs (LB-4)' -ForEach @(
        @{ Name = 'sw.cmd' }
        @{ Name = 'sweepr.cmd' }
    ) {
        [System.IO.File]::Delete((Join-Parts $script:Root $Name))
        Write-Text (Join-Parts $script:Root $Name 'x.txt') 'mine'
        $result = Invoke-Swap $script:Root
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgCannotUse
        Read-Text (Join-Parts $script:Root $Name 'x.txt') | Should -BeExactly 'mine'
        Read-Text (Join-Parts $script:Root 'sweepr.ps1') | Should -BeExactly 'old router'
        Read-Text (Join-Parts $script:Root 'VERSION') | Should -BeExactly '1.0.0'
    }

    It 'Says it cannot use the folder when sweepr.ps1 is a link and leaves the target (S-4)' {
        $elsewhere = New-TestFolder
        Write-Text (Join-Parts $elsewhere 'target.ps1') 'outside'
        $router = Join-Parts $script:Root 'sweepr.ps1'
        [System.IO.File]::Delete($router)
        if ($script:IsWindowsHost) { [void](New-Item -ItemType Junction -Path $router -Target $elsewhere) }
        else { [void](New-Item -ItemType SymbolicLink -Path $router -Target (Join-Parts $elsewhere 'target.ps1')) }
        $result = Invoke-Swap $script:Root
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgCannotUse
        Read-Text (Join-Parts $elsewhere 'target.ps1') | Should -BeExactly 'outside'
        Read-Text (Join-Parts $script:Root 'VERSION') | Should -BeExactly '1.0.0'
    }

    It 'Writes nothing through a link: <Case> (S-4)' -ForEach @(
        @{ Case = 'the program folder' }
        @{ Case = 'the work folder' }
    ) {
        $kind = 'SymbolicLink'
        if ($script:IsWindowsHost) { $kind = 'Junction' }
        if ($Case -eq 'the program folder') {
            $used = Join-Parts (New-TestFolder) 'linked'
            [void](New-Item -ItemType $kind -Path $used -Target $script:Root)
            $target = $script:Root
        }
        else {
            $used = $script:Root
            $target = New-TestFolder
            Write-Text (Join-Parts $target 'keep.txt') 'keep'
            [void](New-Item -ItemType $kind -Path (Join-Parts $script:Root '.sweepr-update') -Target $target)
        }
        $before = Get-Tree $target
        (Invoke-Swap $used).Success | Should -BeFalse
        Get-Tree $target | Should -Be $before
        Read-Text (Join-Parts $script:Root 'sweepr.ps1') | Should -BeExactly 'old router'
    }

    It 'Never changes the target of a linked folder inside the program folder: <Name> (S-4)' -ForEach @(
        @{ Name = 'bin' }
        @{ Name = 'lib' }
    ) {
        $kind = 'SymbolicLink'
        if ($script:IsWindowsHost) { $kind = 'Junction' }
        $target = Join-Parts (New-TestFolder) $Name
        [System.IO.Directory]::Move((Join-Parts $script:Root $Name), $target)
        [void](New-Item -ItemType $kind -Path (Join-Parts $script:Root $Name) -Target $target)
        $before = Get-Tree $target
        [void](Invoke-Swap $script:Root)
        Get-Tree $target | Should -Be $before
    }

    It 'Clears what an earlier run left before it wrote a journal (LB-1)' {
        foreach ($name in 'new/stale.txt', 'copy/stale.txt', 'swap.tmp', 'recover.ps1') { Write-Text (Join-Relative (Join-Parts $script:Root '.sweepr-update') $name) 'stale' }
        (Invoke-Swap $script:Root).Success | Should -BeTrue
        @(Get-Tree $script:Root | Where-Object { $_ -match '=stale$' }) | Should -BeNullOrEmpty
    }

    It 'Says a previous update is unfinished when such a leftover cannot be removed (LB-3)' {
        Write-Text (Join-Parts $script:Root '.sweepr-update' 'new' 'stale.txt') 'stale'
        Mock Remove-SwSetupEntry { if ($Path -like '*stale.txt') { throw (New-Object System.IO.IOException('in use')) } & $script:RealRemove -Path $Path }
        $result = Invoke-Swap $script:Root
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgUnfinished
        Get-Program $script:Root | Should -Be $script:Before
        Assert-Unlocked $script:Root
    }
}

Describe 'A swap that fails (LB-3)' {
    BeforeEach {
        Mock Get-SwSetupKnownFolder { Join-Parts $script:FakeWindows $Name }
        $script:Source = New-Source
        $script:Root = New-Installed
        Add-Own $script:Root
        $script:Before = Get-Tree $script:Root
    }

    It 'Says the update failed and changes nothing when writing the new version fails (LB-3)' {
        Mock New-SwSetupStage {
            $partial = [System.IO.Path]::Combine($Root, '.sweepr-update', 'new')
            [void][System.IO.Directory]::CreateDirectory($partial)
            [System.IO.File]::WriteAllText([System.IO.Path]::Combine($partial, 'sweepr.ps1'), 'half')
            throw (New-Object System.IO.IOException('There is not enough space on the disk.'))
        }
        $result = Invoke-Swap $script:Root
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgFailed
        $result.Message | Should -Match 'not enough space'
        @(Get-Tree $script:Root | Where-Object { $_ -notmatch '^\.sweepr-update/' }) | Should -Be $script:Before
        Assert-NoJournal $script:Root
        Assert-Unlocked $script:Root
    }

    It 'Says the installation failed and removes the folder it had created (LB-3)' {
        Mock New-SwSetupStage { throw (New-Object System.IO.IOException('There is not enough space on the disk.')) }
        $root = Join-Parts (New-TestFolder) 'sweepr'
        $result = Invoke-Swap $root -Kind 'Missing' -Version 'unknown'
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgFailedNew
        [System.IO.Directory]::Exists($root) | Should -BeFalse
    }

    It 'Leaves an empty folder that was there before (LB-3)' {
        Mock New-SwSetupStage { throw 'broken' }
        $root = New-TestFolder
        (Invoke-Swap $root -Kind 'Empty' -Version 'unknown').Success | Should -BeFalse
        [System.IO.Directory]::Exists($root) | Should -BeTrue
    }

    It 'Leaves no half new version behind when <Case> fails (LB-3)' -ForEach @(
        @{ Case = 'writing the new version'; Pattern = '[\\/]new[\\/]lib[\\/]core[\\/]ui\.ps1$' }
        @{ Case = 'writing the copies'; Pattern = '[\\/]copy[\\/]sweepr\.ps1$' }
        @{ Case = 'writing the journal'; Pattern = '[\\/]swap\.tmp$' }
    ) {
        $script:Pattern = $Pattern
        $script:Hit = $false
        Mock Write-SwSetupNewFile {
            if ($Path -match $script:Pattern) {
                $script:Hit = $true
                throw (New-Object System.IO.IOException('There is not enough space on the disk.'))
            }
            & $script:RealWrite -Path $Path -Bytes $Bytes
        }
        $result = Invoke-Swap $script:Root
        $script:Hit | Should -BeTrue
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgFailed
        Get-Tree $script:Root | Should -Be $script:Before
        [System.IO.Directory]::Exists((Join-Parts $script:Root '.sweepr-update')) | Should -BeFalse
    }

    It 'Checks <Case> against its source and moves nothing when they differ (LB-3)' -ForEach @(
        @{ Case = 'a file of the new version'; Pattern = '[\\/]new[\\/]lib[\\/]core[\\/]ui\.ps1$' }
        @{ Case = 'the copy of the router'; Pattern = '[\\/]copy[\\/]sweepr\.ps1$' }
    ) {
        $script:Pattern = $Pattern
        # The disk keeps something else than what was written.
        Mock Write-SwSetupNewFile {
            if ($Path -match $script:Pattern) { $Bytes = [System.Text.Encoding]::ASCII.GetBytes('damaged') }
            & $script:RealWrite -Path $Path -Bytes $Bytes
        }
        $script:Moves = 0
        Mock Move-SwSetupEntry { $script:Moves++; & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds }
        Mock Move-SwSetupFileOver { $script:Moves++; & $script:RealOver -Source $Source -Destination $Destination -Seconds $Seconds }
        $result = Invoke-Swap $script:Root
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgFailed
        $script:Moves | Should -Be 0
        Get-Tree $script:Root | Should -Be $script:Before
    }

    It 'Says the update failed and names the source file whose name is not allowed (LA-7)' {
        Write-Text (Join-Parts $script:Source 'lib' 'a b.ps1') 'x'
        $result = Invoke-Swap $script:Root
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgFailed
        $result.Message | Should -Match 'a b\.ps1'
        Get-Program $script:Root | Should -Be $script:Before
    }

    It 'Says the update failed when VERSION is missing in the source (LA-7)' {
        [System.IO.File]::Delete((Join-Parts $script:Source 'VERSION'))
        $result = Invoke-Swap $script:Root
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgFailed
        $result.Message | Should -Match 'VERSION'
        Get-Program $script:Root | Should -Be $script:Before
    }

    It 'Says the update failed when a selected tool is missing in the source (LC-3)' {
        $result = Invoke-Swap $script:Root -Tools @('analyze', 'status')
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgFailed
        $result.Message | Should -Match 'status'
        Get-Program $script:Root | Should -Be $script:Before
    }

    It 'Stops at lib when base.ps1 is taken after the check, and never moves bin (LB-4)' {
        $script:Top = $script:Root
        $script:Sources = New-Object System.Collections.Generic.List[string]
        Mock Move-SwSetupEntry {
            $script:Sources.Add($Source)
            $script:Sources.Add($Destination)
            if ($Source -eq (Join-Parts $script:Top 'lib')) { throw (New-Object System.IO.IOException('a file in the folder is in use')) }
            & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds
        }
        $result = Invoke-Swap $script:Root
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgFailed
        $script:Sources | Should -Contain (Join-Parts $script:Root 'lib')
        $script:Sources | Should -Not -Contain (Join-Parts $script:Root 'bin')
        Get-Program $script:Root | Should -Be $script:Before
        Assert-NoJournal $script:Root
    }

    It 'Takes the swap back when a new file is damaged, and keeps that file (LB-3)' {
        Mock Move-SwSetupEntry {
            & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds
            if ($Source -match '[\\/]new[\\/]lib$') { [System.IO.File]::WriteAllText([System.IO.Path]::Combine($Destination, 'core', 'ui.ps1'), 'damaged') }
        }
        $result = Invoke-Swap $script:Root
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgFailed
        Get-Program $script:Root | Should -Be $script:Before
        Get-Kept $script:Root | Should -Be @('lib/core/ui.ps1=damaged')
        Assert-NoJournal $script:Root
    }

    It 'Says the update could not be undone yet when the way back fails too (LB-3)' {
        $script:Broken = $false
        Mock Move-SwSetupEntry {
            if ($script:Broken -and $Source -match '[\\/]old[\\/]') { throw (New-Object System.IO.IOException('in use')) }
            if ($Source -match '[\\/]new[\\/]bin$') { $script:Broken = $true; throw (New-Object System.IO.IOException('in use')) }
            & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds
        }
        $result = Invoke-Swap $script:Root
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgStuck
        [System.IO.File]::Exists((Join-Parts $script:Root '.sweepr-update' 'undo.txt')) | Should -BeTrue
        Assert-Unlocked $script:Root
    }

    It 'Brings back the old version when any single rename or replacement fails (LB-3)' {
        $script:Fail = 0
        $script:Count = 0
        $script:FailedAfterCommit = $false
        $script:Top = ''
        Mock Move-SwSetupEntry {
            $script:Count++
            if ($script:Count -eq $script:Fail) {
                $script:FailedAfterCommit = [System.IO.File]::Exists((Join-Parts $script:Top '.sweepr-update' 'cleanup.txt'))
                throw (New-Object System.IO.IOException('injected'))
            }
            & $script:RealMove -Source $Source -Destination $Destination -Seconds $Seconds
        }
        Mock Move-SwSetupFileOver {
            $script:Count++
            if ($script:Count -eq $script:Fail) { throw (New-Object System.IO.IOException('injected')) }
            & $script:RealOver -Source $Source -Destination $Destination -Seconds $Seconds
        }
        $n = 0
        $committed = 0
        while ($true) {
            $n++
            $n | Should -BeLessThan 100
            $root = New-Installed
            Add-Own $root
            $before = Get-Tree $root
            $script:Top = $root
            $script:Fail = $n
            $script:Count = 0
            $script:FailedAfterCommit = $false
            $result = Invoke-Swap $root
            $reached = $script:Count -ge $n
            $script:Fail = 0
            if (-not $reached) { break }
            if ($script:FailedAfterCommit) {
                # Only tidying up was left: the new version is in place.
                $committed++
                $result.Success | Should -BeTrue -Because "failure at call $n came after the swap"
                [void](Repair-SwSetup -Root $root)
                Read-Text (Join-Parts $root 'sweepr.ps1') | Should -BeExactly 'new router'
                Read-Text (Join-Parts $root 'bin' 'mein.ps1') | Should -BeExactly 'my script' -Because "call $n"
            }
            else {
                $result.Success | Should -BeFalse -Because "call $n failed before the swap was complete"
                Get-Program $root | Should -Be $before -Because "call $n"
                @(Get-Kept $root) | Should -BeNullOrEmpty -Because "call $n"
            }
            Assert-NoJournal $root
        }
        $n | Should -BeGreaterThan 15
        $committed | Should -BeGreaterThan 0
    }

    It '[W] Updates over read-only program files and leaves old empty (LB-3)' -Skip:(-not $script:IsWindowsHost) {
        foreach ($name in 'bin/clean.ps1', 'sweepr.ps1', 'bin/analyze.exe') { [System.IO.File]::SetAttributes((Join-Relative $script:Root $name), [System.IO.FileAttributes]::ReadOnly) }
        try {
            (Invoke-Swap $script:Root).Success | Should -BeTrue
            @(Get-Tree (Join-Parts $script:Root '.sweepr-update')) | Should -BeNullOrEmpty
        }
        finally {
            foreach ($file in [System.IO.Directory]::GetFiles($script:Root, '*', [System.IO.SearchOption]::AllDirectories)) { [System.IO.File]::SetAttributes($file, [System.IO.FileAttributes]::Normal) }
        }
    }

    It '[W] Says the file is in use while analyze.exe runs and changes no file (LB-3)' -Skip:(-not $script:IsWindowsHost) {
        $tool = Join-Parts $script:Root 'bin' 'analyze.exe'
        [System.IO.File]::Copy((Join-Parts ([System.Environment]::SystemDirectory) 'PING.EXE'), $tool, $true)
        $hash = [System.IO.File]::ReadAllBytes($tool).Length
        $process = Start-Process -FilePath $tool -ArgumentList '-n 60 127.0.0.1' -PassThru -WindowStyle Hidden
        try { $result = Invoke-Swap $script:Root }
        finally { $process.Kill(); [void]$process.WaitForExit(30000) }
        $result.Success | Should -BeFalse
        $result.Message | Should -BeExactly "$tool is in use. Close other Sweepr windows and try again. Nothing was changed."
        [System.IO.File]::ReadAllBytes($tool).Length | Should -Be $hash
        Read-Text (Join-Parts $script:Root 'sweepr.ps1') | Should -BeExactly 'old router'
        Read-Text (Join-Parts $script:Root 'lib' 'core' 'ui.ps1') | Should -BeExactly 'old ui'
    }

    It '[W] Says the update failed after waiting while a module is open (LB-3)' -Skip:(-not $script:IsWindowsHost) {
        $script:SwSetupRetrySeconds = 2
        $stream = [System.IO.File]::Open((Join-Parts $script:Root 'lib' 'core' 'ui.ps1'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        try { $result = Invoke-Swap $script:Root }
        finally { $stream.Dispose(); $script:SwSetupRetrySeconds = 1 }
        $watch.Elapsed.TotalSeconds | Should -BeGreaterThan 1.5
        $result.Success | Should -BeFalse
        $result.Message | Should -Match $script:MsgFailed
        Get-Program $script:Root | Should -Be $script:Before
    }

    It '[W] <Outcome> when another process has <Folder> as its current folder (LB-1)' -Skip:(-not $script:IsWindowsHost) -ForEach @(
        @{ Folder = 'the program folder'; Relative = ''; Outcome = 'Updates'; Success = $true }
        @{ Folder = 'bin'; Relative = 'bin'; Outcome = 'Keeps the old version'; Success = $false }
    ) {
        $ready = Join-Parts (New-TestFolder) 'ready'
        $command = "[System.IO.File]::WriteAllText('" + $ready.Replace("'", "''") + "', ''); Start-Sleep -Seconds 120"
        $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($command))
        $working = $script:Root
        if ($Relative) { $working = Join-Parts $script:Root $Relative }
        $process = Start-Process -FilePath $script:Pwsh -ArgumentList "-NoProfile -NonInteractive -EncodedCommand $encoded" -WorkingDirectory $working -PassThru -WindowStyle Hidden
        try {
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            while (-not [System.IO.File]::Exists($ready) -and $watch.Elapsed.TotalSeconds -lt 60) { Start-Sleep -Milliseconds 50 }
            [System.IO.File]::Exists($ready) | Should -BeTrue
            $result = Invoke-Swap $script:Root
        }
        finally { $process.Kill(); [void]$process.WaitForExit(30000) }
        $result.Success | Should -Be $Success
        if ($Success) { Read-Text (Join-Parts $script:Root 'sweepr.ps1') | Should -BeExactly 'new router' }
        else { $result.Message | Should -Match $script:MsgFailed; Get-Program $script:Root | Should -Be $script:Before }
    }
}

Describe 'A swap stopped with Ctrl+C (LB-3)' {
    It 'Restores the old version when it is stopped <When>' -ForEach @(
        @{ When = 'during the swap'; Mode = 'swap' }
        @{ When = 'during the way back'; Mode = 'undo' }
    ) {
        $source = New-Source
        $root = New-Installed
        Add-Own $root
        $before = Get-Tree $root
        $signal = Join-Parts (New-TestFolder) 'paused'
        # The run waits at one rename, where it is then stopped. Mocks do not reach another runspace,
        # so the calls are replaced inside it.
        $run = {
            param($Swap, $Source, $Root, $Machine, $Signal, $Mode)
            . $Swap
            $script:SwSetupRetrySeconds = 1
            $script:Machine = $Machine
            $script:Signal = $Signal
            $script:Mode = $Mode
            $script:Paused = $false
            $script:InnerMove = (Get-Command -Name Move-SwSetupEntry -CommandType Function).ScriptBlock
            $script:InnerOver = (Get-Command -Name Move-SwSetupFileOver -CommandType Function).ScriptBlock
            function Get-SwSetupKnownFolder { param([string]$Name) return [System.IO.Path]::Combine($script:Machine, $Name) }
            function Move-SwSetupEntry {
                param($Source, $Destination, $Seconds)
                & $script:InnerMove -Source $Source -Destination $Destination -Seconds $Seconds
                $here = $false
                if ($script:Mode -eq 'swap') { $here = $Source -match '[\\/]new[\\/]bin$' }
                else { $here = $Source -match '[\\/]old[\\/]' }
                if ($here -and -not $script:Paused) {
                    $script:Paused = $true
                    [System.IO.File]::WriteAllText($script:Signal, '')
                    Start-Sleep -Seconds 60
                }
            }
            function Move-SwSetupFileOver {
                param($Source, $Destination, $Seconds)
                if ($script:Mode -eq 'undo' -and $Source -match '[\\/]new[\\/]sweepr\.ps1$') { throw (New-Object System.IO.IOException('injected')) }
                & $script:InnerOver -Source $Source -Destination $Destination -Seconds $Seconds
            }
            [void](Invoke-SwSetupSwap -Source $Source -Root $Root -Tools @('analyze') -Kind 'Installed' -Version '1.0.0')
        }
        $shell = [powershell]::Create()
        try {
            [void]$shell.AddScript($run.ToString())
            foreach ($argument in $script:SwapFile, $source, $root, $script:FakeWindows, $signal, $Mode) { [void]$shell.AddArgument($argument) }
            $handle = $shell.BeginInvoke()
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            while (-not [System.IO.File]::Exists($signal) -and -not $handle.IsCompleted -and $watch.Elapsed.TotalSeconds -lt 60) { Start-Sleep -Milliseconds 50 }
            # Enumerating the error stream would wait for the end of the run, so read it by index.
            $errors = for ($i = 0; $i -lt $shell.Streams.Error.Count; $i++) { [string]$shell.Streams.Error[$i] }
            [System.IO.File]::Exists($signal) | Should -BeTrue -Because (@($errors) -join '; ')
            if ($Mode -eq 'undo') { [System.IO.File]::Exists((Join-Parts $root '.sweepr-update' 'undo.txt')) | Should -BeTrue }
            else { [System.IO.File]::Exists((Join-Parts $root '.sweepr-update' 'swap.txt')) | Should -BeTrue }
            $shell.Stop()
        }
        finally { $shell.Dispose() }
        Get-Program $root | Should -Be $before
        @(Get-Kept $root) | Should -BeNullOrEmpty
        Assert-NoJournal $root
        Assert-Unlocked $root
    }
}

Describe 'Rules for the source of swap.ps1' {
    It 'Loads folder.ps1 from its own folder, writes nothing and creates nothing (LB-1)' {
        $folder = New-TestFolder
        Push-Location -LiteralPath $folder
        try { $output = @(. $script:SwapFile *>&1) } finally { Pop-Location }
        $output.Count | Should -Be 0
        @([System.IO.Directory]::GetFileSystemEntries($folder)).Count | Should -Be 0
        foreach ($name in 'Get-SwSetupFolderKind', 'Repair-SwSetup', 'Invoke-SwSetupSwap') { Get-Command -Name $name -CommandType Function -ErrorAction Stop | Should -Not -BeNullOrEmpty }
    }

    It 'Has no delete call: it removes only through Remove-SwSetupEntry (S-5)' {
        $calls = @(Get-Calls $script:SwapFile)
        $calls.Count | Should -BeGreaterThan 0
        @($calls | Where-Object {
                ($_.Kind -eq 'Command' -and @('Remove-Item', 'ri', 'rm', 'del', 'erase', 'rd', 'rmdir', 'Clear-Content', 'clc', 'Clear-Item') -contains $_.Name) -or
                ($_.Kind -eq 'Method' -and @('Delete', 'DeleteFile', 'DeleteDirectory') -contains $_.Name)
            } | ForEach-Object { $_.Text }) | Should -BeNullOrEmpty
    }

    It 'Renames and replaces only through Move-SwSetupEntry and Move-SwSetupFileOver (LB-11)' {
        $calls = @(Get-Calls $script:SwapFile)
        $calls.Count | Should -BeGreaterThan 0
        @($calls | Where-Object {
                ($_.Kind -eq 'Command' -and @('Move-Item', 'mi', 'move', 'mv', 'Rename-Item', 'rni', 'ren') -contains $_.Name) -or
                ($_.Kind -eq 'Method' -and @('Move', 'MoveTo', 'MoveFile', 'MoveDirectory', 'MoveFileEx', 'MoveFileExW') -contains $_.Name) -or
                ($_.Kind -eq 'Method' -and $_.Type -eq 'IO.File' -and $_.Name -eq 'Replace')
            } | ForEach-Object { $_.Text }) | Should -BeNullOrEmpty
    }

    It 'Writes new files with CreateNew and Flush($true), never by copy commands (LB-3)' {
        $calls = @(Get-Calls $script:SwapFile)
        @($calls | Where-Object {
                ($_.Kind -eq 'Command' -and @('Set-Content', 'sc', 'Add-Content', 'ac', 'Out-File', 'Copy-Item', 'copy', 'cp', 'cpi') -contains $_.Name) -or
                ($_.Kind -eq 'Method' -and @('WriteAllText', 'WriteAllBytes', 'WriteAllLines', 'AppendAllText', 'Copy', 'CopyFile') -contains $_.Name -and $_.Type -match '^IO\.File')
            } | ForEach-Object { $_.Text }) | Should -BeNullOrEmpty
        $text = Read-Text $script:SwapFile
        $text | Should -Match 'CreateNew'
        $text | Should -Match 'Flush\(\$true\)'
    }

    It 'Reads nothing from the environment (S-3)' {
        $ast = Get-Ast $script:SwapFile
        $variables = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] }, $true))
        @($variables | Where-Object { $_.VariablePath.DriveName -eq 'env' -or $_.VariablePath.UserPath -eq 'HOME' } | ForEach-Object { $_.Extent.Text }) | Should -BeNullOrEmpty
        $methods = @('GetEnvironmentVariable', 'GetEnvironmentVariables', 'ExpandEnvironmentVariables', 'GetTempPath', 'GetTempFileName', 'GetFolderPath')
        @(Get-Calls $script:SwapFile | Where-Object { $methods -contains $_.Name -or $_.Name -eq 'Get-SwBaseEnv' }) | Should -BeNullOrEmpty
        $strings = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true))
        @($strings | Where-Object { $_.Value -match '(?i)^env:|^~([\\/]|$)' } | ForEach-Object { $_.Value }) | Should -BeNullOrEmpty
    }

    It 'Opens no network connection (S-8)' {
        (Read-Text $script:SwapFile) | Should -Not -Match '(?i)Invoke-WebRequest|Invoke-RestMethod|\biwr\b|\birm\b|WebClient|HttpClient|WebRequest|Start-BitsTransfer|Net\.Sockets'
    }

    It 'Starts no program (S-10, S-13)' {
        $calls = @(Get-Calls $script:SwapFile)
        $calls.Count | Should -BeGreaterThan 0
        @($calls | Where-Object { $_.Kind -eq 'Command' -and ($_.Name -match '(?i)^(Start-Process|start|saps|Invoke-Item|ii|Invoke-Expression|iex|cmd|powershell|pwsh)$' -or $_.Name -match '(?i)\.exe$') }) | Should -BeNullOrEmpty
        @($calls | Where-Object { $_.Kind -eq 'Method' -and $_.Name -eq 'Start' -and $_.Type -match '(?i)Process' }) | Should -BeNullOrEmpty
    }

    It 'Ends no process, restarts nothing and schedules nothing (S-15)' {
        $calls = @(Get-Calls $script:SwapFile)
        $calls.Count | Should -BeGreaterThan 0
        @($calls | Where-Object { $_.Name -match '(?i)^(Stop-Process|kill|spps|taskkill|Restart-Computer|Stop-Computer|Stop-Service|Restart-Service|Register-ScheduledTask|schtasks|shutdown)$' }) | Should -BeNullOrEmpty
        (Read-Text $script:SwapFile) | Should -Not -Match '(?i)DELAY_UNTIL_REBOOT'
    }
}
