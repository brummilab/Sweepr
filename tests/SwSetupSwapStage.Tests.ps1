# Sweepr - tests for the parts of lib\setup\swap.ps1 that prepare a swap: the staged new version (LB-3,
# LA-7, LC-7), the units (LB-4), the check for a held file and the check before the swap (LB-3).
#
# The rule numbers in the test names (LB-, LA-, LC- and S-) number the rules and the safety invariants of
# the setup. Invoke-SwSetupSwap is in SwSetupSwapRun and SwSetupSwapStates.
#
# Interface pinned here:
#   New-SwSetupStage -Source -Root -Tools <string[]>   fills <root>\.sweepr-update\new, no output
#   Get-SwSetupUnits -Root                             Verb and Name of each unit, in swap order
#   Test-SwSetupFileFree -Path                         bool
#   Get-SwSetupSwapProblem -Root                       $null or the message
#
# The Windows system folder comes from Get-SwSetupKnownFolder, which is replaced by a folder in
# $TestDrive.

BeforeDiscovery {
    $script:IsWindowsHost = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
}

BeforeAll {
    $script:IsWindowsHost = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Utf8 = New-Object System.Text.UTF8Encoding($false)

    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'swap.ps1'))
    $script:SwSetupRetrySeconds = 1

    $script:FakeWindows = [System.IO.Path]::Combine([string]$TestDrive, 'machine')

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
    function script:Get-FileSha([string]$Path) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { return ([System.BitConverter]::ToString($sha.ComputeHash([System.IO.File]::ReadAllBytes($Path))) -replace '-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
    }
    function script:Write-List([string]$Folder, [string[]]$Names) {
        $sorted = [string[]]@($Names)
        [System.Array]::Sort($sorted, [System.StringComparer]::Ordinal)
        $text = (@($sorted | ForEach-Object { (Get-FileSha (Join-Relative $Folder $_)) + '  ' + $_ }) -join "`n") + "`n"
        Write-Text (Join-Parts $Folder 'sweepr-files.txt') $text
    }
    function script:Write-Program([string]$Folder, $Files) {
        foreach ($name in $Files.Keys) { Write-Text (Join-Relative $Folder $name) ([string]$Files[$name]) }
        Write-List $Folder @($Files.Keys)
    }
    function script:Get-Files([string]$Folder) {
        if (-not [System.IO.Directory]::Exists($Folder)) { return @() }
        return @([System.IO.Directory]::GetFiles($Folder, '*', [System.IO.SearchOption]::AllDirectories) |
                ForEach-Object { $_.Substring($Folder.Length + 1).Replace('\', '/') } | Sort-Object)
    }
    function script:Get-Snapshot([string]$Folder) {
        return @(Get-Files $Folder | ForEach-Object { $_ + '=' + (Get-FileSha (Join-Relative $Folder $_)) })
    }

    $script:ProgramNames = @('sweepr.ps1', 'install.ps1', 'VERSION', 'LICENSE', 'NOTICE.md', 'README.md', 'README.de.md',
        'bin/clean.ps1', 'lib/core/base.ps1', 'lib/core/ui.ps1', 'lib/setup/recovery.ps1')
    $script:OtherNames = @('sw.exe', 'cmd/sw/main.go', 'go.mod', 'go.sum', 'tests/a.Tests.ps1', 'docs/a.md', 'scripts/a.ps1', 'site/index.html',
        'bin/x.exe', 'bin/sub/y.ps1', 'lib/x.txt', 'lib/x.ps1xml', 'other.ps1', 'notes.txt', 'sweepr.portable.example')

    # A release folder or clone as a source.
    function script:New-Source {
        $source = New-TestFolder
        foreach ($name in $script:ProgramNames + $script:OtherNames) { Write-Text (Join-Relative $source $name) "source $name" }
        Write-Text (Join-Parts $source 'VERSION') "2.0.0`n"
        # Bytes that no text encoding may change.
        [System.IO.File]::WriteAllBytes((Join-Relative $source 'bin/analyze.exe'), [byte[]](77, 90, 0, 255, 13, 10, 128))
        [System.IO.File]::WriteAllBytes((Join-Relative $source 'bin/status.exe'), [byte[]](77, 90, 1, 254, 10))
        return $source
    }
    function script:Get-Staged([string]$Root) { return (Join-Parts $Root '.sweepr-update' 'new') }
}

Describe 'Staging the new version (LB-3)' {
    BeforeEach {
        Mock Get-SwSetupKnownFolder { Join-Parts $script:FakeWindows $Name }
        $script:Source = New-Source
        $script:Root = New-TestFolder
    }

    It 'Puts the program set, the launchers and the file list into new and writes no output (LA-7)' {
        $output = @(New-SwSetupStage -Source $script:Source -Root $script:Root -Tools @('analyze', 'status'))
        $output.Count | Should -Be 0
        $expected = @($script:ProgramNames + @('bin/analyze.exe', 'bin/status.exe', 'sw.cmd', 'sweepr.cmd', 'sweepr-files.txt') | Sort-Object)
        Get-Files (Get-Staged $script:Root) | Should -Be $expected
    }

    It 'Does not install <Name> (LA-7)' -ForEach @(
        @{ Name = 'lib/x.txt' }
        @{ Name = 'lib/x.ps1xml' }
        @{ Name = 'bin/x.exe' }
        @{ Name = 'bin/sub/y.ps1' }
        @{ Name = 'sw.exe' }
        @{ Name = 'cmd/sw/main.go' }
        @{ Name = 'go.mod' }
        @{ Name = 'go.sum' }
        @{ Name = 'tests/a.Tests.ps1' }
        @{ Name = 'docs/a.md' }
        @{ Name = 'scripts/a.ps1' }
        @{ Name = 'site/index.html' }
        @{ Name = 'other.ps1' }
    ) {
        New-SwSetupStage -Source $script:Source -Root $script:Root -Tools @('analyze', 'status')
        Get-Files (Get-Staged $script:Root) | Should -Contain 'sweepr.ps1'
        Get-Files (Get-Staged $script:Root) | Should -Not -Contain $Name
        (Read-Text (Join-Parts (Get-Staged $script:Root) 'sweepr-files.txt')) | Should -Not -Match ('  ' + [regex]::Escape($Name) + '\n')
    }

    It 'Takes only the selected tools: <Label> (LC-3)' -ForEach @(
        @{ Label = 'none'; Tools = @(); Expected = @() }
        @{ Label = 'analyze'; Tools = @('analyze'); Expected = @('bin/analyze.exe') }
        @{ Label = 'status'; Tools = @('status'); Expected = @('bin/status.exe') }
    ) {
        New-SwSetupStage -Source $script:Source -Root $script:Root -Tools ([string[]]$Tools)
        @(Get-Files (Get-Staged $script:Root) | Where-Object { $_ -like '*.exe' }) | Should -Be $Expected
        $listed = @((Read-Text (Join-Parts (Get-Staged $script:Root) 'sweepr-files.txt')).Split("`n") | Where-Object { $_ -like '*.exe' })
        $listed.Count | Should -Be $Expected.Count
    }

    It 'Fails and names a selected tool that the source does not have (LC-3)' {
        [System.IO.File]::Delete((Join-Relative $script:Source 'bin/status.exe'))
        { New-SwSetupStage -Source $script:Source -Root $script:Root -Tools @('analyze', 'status') } | Should -Throw -ExpectedMessage '*status*'
    }

    It 'Works without the optional files (LA-7)' {
        foreach ($name in 'LICENSE', 'NOTICE.md', 'README.md', 'README.de.md') { [System.IO.File]::Delete((Join-Parts $script:Source $name)) }
        New-SwSetupStage -Source $script:Source -Root $script:Root -Tools @()
        Get-Files (Get-Staged $script:Root) | Should -Contain 'sweepr.ps1'
        Get-Files (Get-Staged $script:Root) | Should -Not -Contain 'LICENSE'
    }

    It 'Takes a new module below lib without a list that names it (LA-7)' {
        Write-Text (Join-Relative $script:Source 'lib/neu/x.ps1') 'new module'
        New-SwSetupStage -Source $script:Source -Root $script:Root -Tools @()
        Read-Text (Join-Relative (Get-Staged $script:Root) 'lib/neu/x.ps1') | Should -BeExactly 'new module'
        (Read-Text (Join-Parts (Get-Staged $script:Root) 'sweepr-files.txt')) | Should -Match '  lib/neu/x\.ps1\n'
    }

    It 'Copies every file byte for byte and changes neither the source nor the program (LB-3)' {
        Write-Text (Join-Parts $script:Root 'sweepr.ps1') 'installed'
        $before = Get-Snapshot $script:Source
        New-SwSetupStage -Source $script:Source -Root $script:Root -Tools @('analyze', 'status')
        Get-Snapshot $script:Source | Should -Be $before
        foreach ($name in $script:ProgramNames + @('bin/analyze.exe', 'bin/status.exe')) {
            Get-FileSha (Join-Relative (Get-Staged $script:Root) $name) | Should -BeExactly (Get-FileSha (Join-Relative $script:Source $name))
        }
        @(Get-Files $script:Root | Where-Object { $_ -notlike '.sweepr-update/*' }) | Should -Be @('sweepr.ps1')
        Read-Text (Join-Parts $script:Root 'sweepr.ps1') | Should -BeExactly 'installed'
    }

    It 'Writes the file list: hash, two spaces, path, ordinal order, LF, no BOM (LA-6)' {
        New-SwSetupStage -Source $script:Source -Root $script:Root -Tools @('analyze')
        $staged = Get-Staged $script:Root
        $bytes = [System.IO.File]::ReadAllBytes((Join-Parts $staged 'sweepr-files.txt'))
        $bytes[0] | Should -Not -Be 0xEF
        $text = [System.Text.Encoding]::UTF8.GetString($bytes)
        $text.Contains("`r") | Should -BeFalse
        $text.EndsWith("`n") | Should -BeTrue
        $lines = @($text.TrimEnd("`n").Split("`n"))
        foreach ($line in $lines) { $line | Should -MatchExactly '^[0-9a-f]{64}  [^\\]+$' }
        $paths = [string[]]@($lines | ForEach-Object { $_.Substring(66) })
        $sorted = [string[]]$paths.Clone()
        [System.Array]::Sort($sorted, [System.StringComparer]::Ordinal)
        $paths | Should -Be $sorted
        @($paths | Sort-Object) | Should -Be @(Get-Files $staged | Where-Object { $_ -ne 'sweepr-files.txt' })
        foreach ($line in $lines) { $line.Substring(0, 64) | Should -BeExactly (Get-FileSha (Join-Relative $staged $line.Substring(66))) }
    }

    It 'Writes two equal launchers in ASCII with CRLF that start the PowerShell of the system folder (LC-7)' {
        New-SwSetupStage -Source $script:Source -Root $script:Root -Tools @()
        $staged = Get-Staged $script:Root
        $bytes = [System.IO.File]::ReadAllBytes((Join-Parts $staged 'sw.cmd'))
        @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
        $text = [System.Text.Encoding]::ASCII.GetString($bytes)
        $text | Should -Not -Match '(?<!\r)\n'
        $text | Should -Match 'WindowsPowerShell[\\/]v1\.0[\\/]powershell\.exe'
        $text.Replace('/', '\') | Should -Match ([regex]::Escape((Join-Parts $script:FakeWindows 'System').Replace('/', '\')))
        $text | Should -Not -Match '(?i)%SystemRoot%|%windir%'
        $text | Should -Match 'sweepr\.ps1'
        Read-Text (Join-Parts $staged 'sweepr.cmd') | Should -BeExactly $text
    }

    It 'Fails when <Name> is missing in the source (LA-7)' -ForEach @(
        @{ Name = 'sweepr.ps1' }
        @{ Name = 'install.ps1' }
        @{ Name = 'VERSION' }
    ) {
        [System.IO.File]::Delete((Join-Parts $script:Source $Name))
        { New-SwSetupStage -Source $script:Source -Root $script:Root -Tools @() } | Should -Throw -ExpectedMessage "*$Name*"
    }

    It 'Fails and names a source file whose name is not allowed: <Name> (LA-8)' -ForEach @(
        @{ Name = 'lib/a b.ps1' }
        @{ Name = 'lib/core/-x.ps1' }
    ) {
        Write-Text (Join-Relative $script:Source $Name) 'x'
        { New-SwSetupStage -Source $script:Source -Root $script:Root -Tools @() } | Should -Throw -ExpectedMessage ('*' + [System.IO.Path]::GetFileName($Name) + '*')
    }

    It 'Fails on a link in the source (LA-7)' {
        # A missing function would satisfy Should -Throw.
        Get-Command -Name New-SwSetupStage -CommandType Function -ErrorAction Stop | Out-Null
        $outside = New-TestFolder
        Write-Text (Join-Parts $outside 'x.ps1') 'outside'
        $kind = 'SymbolicLink'
        if ($script:IsWindowsHost) { $kind = 'Junction' }
        [void](New-Item -ItemType $kind -Path (Join-Parts $script:Source 'lib' 'extern') -Target $outside)
        { New-SwSetupStage -Source $script:Source -Root $script:Root -Tools @() } | Should -Throw
        @(Get-Files (Get-Staged $script:Root) | Where-Object { $_ -like 'lib/extern/*' }) | Should -BeNullOrEmpty
    }
}

Describe 'The units of a swap (LB-4)' {
    BeforeAll {
        function script:New-Staged {
            param($Old, $New)
            $root = New-TestFolder
            if ($Old.Count -gt 0) { Write-Program $root $Old }
            Write-Program (Get-Staged $root) $New
            return $root
        }
        function script:Get-UnitText([string]$Root) { return @(Get-SwSetupUnits -Root $Root | ForEach-Object { '{0} {1}' -f $_.Verb, $_.Name }) }
    }
    BeforeEach {
        $script:Old = [ordered]@{ 'sweepr.ps1' = 'o'; 'VERSION' = '1.0.0'; 'NOTICE.md' = 'o'; 'bin/clean.ps1' = 'o'; 'lib/core/base.ps1' = 'o'; 'sw.cmd' = 'old'; 'sweepr.cmd' = 'old' }
        $script:New = [ordered]@{ 'sweepr.ps1' = 'n'; 'VERSION' = '2.0.0'; 'LICENSE' = 'n'; 'bin/clean.ps1' = 'n'; 'lib/core/base.ps1' = 'n'; 'sw.cmd' = 'new'; 'sweepr.cmd' = 'new' }
    }

    It 'Names replace, add, drop, over and commit (LB-4)' {
        $units = Get-UnitText (New-Staged $script:Old $script:New)
        @($units | Sort-Object) | Should -Be @(@('add LICENSE', 'commit sweepr.ps1', 'drop NOTICE.md', 'over sw.cmd', 'over sweepr.cmd', 'replace VERSION',
                    'replace bin', 'replace lib', 'replace sweepr-files.txt') | Sort-Object)
    }

    It 'Orders lib, bin, the other files, the file list, the launchers and then sweepr.ps1 (LB-4)' {
        $units = Get-UnitText (New-Staged $script:Old $script:New)
        $units.Count | Should -Be 9
        $units[0] | Should -BeExactly 'replace lib'
        $units[1] | Should -BeExactly 'replace bin'
        @($units[2..4] | Sort-Object) | Should -Be @('add LICENSE', 'drop NOTICE.md', 'replace VERSION')
        $units[5] | Should -BeExactly 'replace sweepr-files.txt'
        @($units[6..7] | Sort-Object) | Should -Be @('over sw.cmd', 'over sweepr.cmd')
        $units[8] | Should -BeExactly 'commit sweepr.ps1'
    }

    It 'Has no unit for a launcher with the same content (LB-4)' {
        $script:New['sw.cmd'] = 'old'
        $units = Get-UnitText (New-Staged $script:Old $script:New)
        @($units | Where-Object { $_ -like '*.cmd' }) | Should -Be @('over sweepr.cmd')
    }

    It 'Adds a launcher that is missing (LB-4)' {
        $root = New-Staged $script:Old $script:New
        [System.IO.File]::Delete((Join-Parts $root 'sw.cmd'))
        Get-UnitText $root | Should -Contain 'add sw.cmd'
    }

    It 'Uses first for a missing sweepr.ps1 (LB-4)' {
        $root = New-Staged $script:Old $script:New
        [System.IO.File]::Delete((Join-Parts $root 'sweepr.ps1'))
        $units = Get-UnitText $root
        $units[-1] | Should -BeExactly 'first sweepr.ps1'
        @($units | Where-Object { $_ -like 'commit *' }) | Should -BeNullOrEmpty
    }

    It 'Only adds for a new installation (LB-4)' {
        $units = Get-UnitText (New-Staged @{} $script:New)
        $units[0] | Should -BeExactly 'add lib'
        $units[1] | Should -BeExactly 'add bin'
        $units[-1] | Should -BeExactly 'first sweepr.ps1'
        @($units | Where-Object { $_ -notlike 'add *' -and $_ -notlike 'first *' }) | Should -BeNullOrEmpty
    }

    It 'Has no drop for an old file that is already gone (LB-4)' {
        $root = New-Staged $script:Old $script:New
        [System.IO.File]::Delete((Join-Parts $root 'NOTICE.md'))
        @(Get-UnitText $root | Where-Object { $_ -like '*NOTICE.md' }) | Should -BeNullOrEmpty
    }

    It 'Has no unit for entries of your own (S-6)' {
        $root = New-Staged $script:Old $script:New
        Write-Text (Join-Parts $root 'notizen.txt') 'mine'
        Write-Text (Join-Parts $root 'data' 'a.txt') 'mine'
        Write-Text (Join-Parts $root 'kept-20270101-120000' 'a.txt') 'mine'
        @(Get-UnitText $root | Where-Object { $_ -match 'notizen|data|kept' }) | Should -BeNullOrEmpty
    }
}

Describe 'Whether a file is free (LB-3)' {
    BeforeEach {
        $script:File = Join-Parts (New-TestFolder) 'base.ps1'
        Write-Text $script:File 'content'
    }

    It 'Is $true for a free file and leaves it as it is (LB-3)' {
        $time = [System.IO.File]::GetLastWriteTimeUtc($script:File)
        Test-SwSetupFileFree -Path $script:File | Should -BeTrue
        Read-Text $script:File | Should -BeExactly 'content'
        [System.IO.File]::GetLastWriteTimeUtc($script:File) | Should -Be $time
    }

    It 'Is $false while the file is open with sharing <Share> (LB-3)' -ForEach @(
        @{ Share = 'Read' }
        @{ Share = 'None' }
    ) {
        $stream = [System.IO.File]::Open($script:File, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]$Share)
        try { Test-SwSetupFileFree -Path $script:File | Should -BeFalse } finally { $stream.Dispose() }
    }

    It 'Tries again and is $true once the file is closed (LB-3)' {
        $script:SwSetupRetrySeconds = 10
        $stream = [System.IO.File]::Open($script:File, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        $shell = [powershell]::Create()
        [void]$shell.AddScript('param($Open) Start-Sleep -Milliseconds 600; $Open.Dispose()').AddArgument($stream)
        $handle = $shell.BeginInvoke()
        try { Test-SwSetupFileFree -Path $script:File | Should -BeTrue }
        finally {
            if (-not $handle.AsyncWaitHandle.WaitOne(30000)) { throw 'the second runspace did not end' }
            [void]$shell.EndInvoke($handle); $shell.Dispose(); $script:SwSetupRetrySeconds = 1
        }
    }
}

Describe 'The check before the swap (LB-3)' {
    BeforeAll {
        # Installed program with a staged new version; Length gives <root>\<folder>\<name> that many characters.
        function script:New-Checked {
            param([string]$LongFolder, [int]$Length)
            $root = New-TestFolder
            Write-Program $root ([ordered]@{ 'sweepr.ps1' = 'o'; 'bin/analyze.exe' = 'o'; 'bin/clean.ps1' = 'o'; 'lib/core/base.ps1' = 'o' })
            Write-Program (Get-Staged $root) ([ordered]@{ 'sweepr.ps1' = 'n'; 'bin/analyze.exe' = 'n'; 'bin/clean.ps1' = 'n'; 'lib/core/base.ps1' = 'n' })
            $long = ''
            if ($LongFolder) {
                $name = 'x' * ($Length - $root.Length - $LongFolder.Length - 2)
                $long = Join-Parts $root $LongFolder $name
                Write-Text $long 'mine'
            }
            return [pscustomobject]@{ Root = $root; Long = $long }
        }
    }
    BeforeEach { Mock Get-SwSetupKnownFolder { Join-Parts $script:FakeWindows $Name } }

    It 'Finds nothing in an ordinary installation (LB-3)' {
        $checked = New-Checked
        $null -eq (Get-SwSetupSwapProblem -Root $checked.Root) | Should -BeTrue
    }

    It 'Refuses when an entry of <Folder> would be too long in the work folder (LB-3)' -ForEach @(
        @{ Folder = 'bin' }
        @{ Folder = 'lib' }
    ) {
        $checked = New-Checked -LongFolder $Folder -Length 240
        $problem = Get-SwSetupSwapProblem -Root $checked.Root
        $problem | Should -Match '^Cannot use .+xxxxxxxxxx.*: .+\. Nothing was changed\.$'
    }

    It 'Accepts a long entry that stays below the limit (LB-3)' {
        $checked = New-Checked -LongFolder 'bin' -Length 200
        $null -eq (Get-SwSetupSwapProblem -Root $checked.Root) | Should -BeTrue
    }

    It 'Refuses while <Name> is held (LB-3)' -ForEach @(
        @{ Name = 'bin/analyze.exe' }
        @{ Name = 'lib/core/base.ps1' }
    ) {
        $checked = New-Checked
        $file = Join-Relative $checked.Root $Name
        $stream = [System.IO.File]::Open($file, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        try { $problem = Get-SwSetupSwapProblem -Root $checked.Root } finally { $stream.Dispose() }
        $problem | Should -BeExactly ("$file is in use. Close other Sweepr windows and try again. Nothing was changed.")
    }

    It 'Removes the write protection of its own program and base.ps1 (LB-3)' {
        $checked = New-Checked
        $files = @((Join-Relative $checked.Root 'bin/analyze.exe'), (Join-Relative $checked.Root 'lib/core/base.ps1'))
        foreach ($file in $files) { [System.IO.File]::SetAttributes($file, [System.IO.FileAttributes]::ReadOnly) }
        try {
            $null -eq (Get-SwSetupSwapProblem -Root $checked.Root) | Should -BeTrue
            foreach ($file in $files) { ([System.IO.File]::GetAttributes($file) -band [System.IO.FileAttributes]::ReadOnly) | Should -Be 0 }
        }
        finally { foreach ($file in $files) { [System.IO.File]::SetAttributes($file, [System.IO.FileAttributes]::Normal) } }
    }

    It 'Leaves the write protection of a program in bin that is not its own (LB-3)' {
        $checked = New-Checked
        $file = Join-Parts $checked.Root 'bin' 'mein.exe'
        Write-Text $file 'mine'
        [System.IO.File]::SetAttributes($file, [System.IO.FileAttributes]::ReadOnly)
        try {
            $null -eq (Get-SwSetupSwapProblem -Root $checked.Root) | Should -BeTrue
            ([System.IO.File]::GetAttributes($file) -band [System.IO.FileAttributes]::ReadOnly) | Should -Not -Be 0
        }
        finally { [System.IO.File]::SetAttributes($file, [System.IO.FileAttributes]::Normal) }
    }

    It '[W] Refuses when a folder below lib cannot be listed (LB-3)' -Skip:(-not $script:IsWindowsHost) {
        $checked = New-Checked
        $folder = Join-Parts $checked.Root 'lib' 'core'
        $user = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($user, 'ListDirectory', 'Deny')
        $acl = Get-Acl -LiteralPath $folder
        $acl.AddAccessRule($rule)
        Set-Acl -LiteralPath $folder -AclObject $acl
        try { Get-SwSetupSwapProblem -Root $checked.Root | Should -Match '^Cannot use .+: .+\. Nothing was changed\.$' }
        finally {
            $acl = Get-Acl -LiteralPath $folder
            [void]$acl.RemoveAccessRule($rule)
            Set-Acl -LiteralPath $folder -AclObject $acl
        }
    }
}
