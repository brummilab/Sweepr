# Sweepr - tests for the journal of an update in lib\setup\recovery.ps1: its format and its reading, and
# the first entry that stands in the way of a new run (LB-1, LB-3, S-2).
#
# The rule numbers in the test names (LB- and S-) number the rules and the safety invariants of the
# setup; the other files of recovery.ps1 are SwSetupRecoveryRunLock, SwSetupRecoveryRunUndo and
# SwSetupRecoveryRunRepair.
#
# Interface pinned here:
#   Read-SwSetupJournal -Root   State (None, Swap, Undo, Cleanup, Invalid), From, To, NewRoot ($true for
#                               "root new"), Units (each with Verb and Name, in the order of the file)
#   Get-SwSetupRest -Root       the first path that is in the way of a new run, or $null
#
# Format: <root>\.sweepr-update\swap.txt, undo.txt or cleanup.txt, ASCII with LF:
#   sweepr-swap 1 / from <version|unknown|-> / to <version> / root new|existing / <verb> <name> ...

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Ascii = [System.Text.Encoding]::ASCII

    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'recovery.ps1'))

    function script:New-TestFolder {
        $path = [System.IO.Path]::Combine([string]$TestDrive, [guid]::NewGuid().ToString('N').Substring(0, 10))
        [void][System.IO.Directory]::CreateDirectory($path)
        return $path
    }
    function script:Join-Parts { return [System.IO.Path]::Combine([string[]]$args) }
    function script:Write-Raw([string]$Path, [string]$Text) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Text, $script:Ascii)
    }
    function script:Write-Journal([string]$Root, [string[]]$Lines, [string]$Name = 'swap.txt') {
        Write-Raw (Join-Parts $Root '.sweepr-update' $Name) (($Lines -join "`n") + "`n")
    }
    function script:Get-Units($Journal) { return @($Journal.Units | ForEach-Object { '{0} {1}' -f $_.Verb, $_.Name }) }

    $script:Head = @('sweepr-swap 1', 'from 0.1.0', 'to 0.2.0', 'root existing')
    $script:Example = $script:Head + @('replace lib', 'replace bin', 'replace VERSION', 'add NOTICE.md', 'replace sweepr-files.txt', 'over sw.cmd', 'commit sweepr.ps1')
}

Describe 'Reading the journal (LB-1)' {
    BeforeEach { $script:Root = New-TestFolder }

    It 'Reports None without a work folder and creates nothing (LB-9)' {
        (Read-SwSetupJournal -Root $script:Root).State | Should -BeExactly 'None'
        @([System.IO.Directory]::GetFileSystemEntries($script:Root)).Count | Should -Be 0
        $missing = Join-Parts $script:Root 'no-such-folder'
        (Read-SwSetupJournal -Root $missing).State | Should -BeExactly 'None'
        [System.IO.Directory]::Exists($missing) | Should -BeFalse
    }

    It 'Reports None when the work folder holds only what may be discarded (LB-1)' {
        foreach ($file in 'new/sweepr.ps1', 'copy/sweepr.ps1', 'swap.tmp', 'recover.ps1', 'lock') {
            Write-Raw (Join-Parts $script:Root '.sweepr-update' $file) (($script:Example -join "`n") + "`n")
        }
        (Read-SwSetupJournal -Root $script:Root).State | Should -BeExactly 'None'
    }

    It 'Takes the direction from the name <File> (LB-1)' -ForEach @(
        @{ File = 'swap.txt'; State = 'Swap' }
        @{ File = 'undo.txt'; State = 'Undo' }
        @{ File = 'cleanup.txt'; State = 'Cleanup' }
    ) {
        Write-Journal $script:Root $script:Example $File
        (Read-SwSetupJournal -Root $script:Root).State | Should -BeExactly $State
    }

    It 'Reads versions, the kind of the program folder and the units in their order (LB-4)' {
        Write-Journal $script:Root $script:Example
        $journal = Read-SwSetupJournal -Root $script:Root
        $journal.From | Should -BeExactly '0.1.0'
        $journal.To | Should -BeExactly '0.2.0'
        $journal.NewRoot | Should -BeFalse
        Get-Units $journal | Should -Be @('replace lib', 'replace bin', 'replace VERSION', 'add NOTICE.md', 'replace sweepr-files.txt', 'over sw.cmd', 'commit sweepr.ps1')
    }

    It 'Reads a new installation: from <From>, root new, first sweepr.ps1 (LB-4)' -ForEach @(
        @{ From = '-' }
        @{ From = 'unknown' }
    ) {
        Write-Journal $script:Root @('sweepr-swap 1', "from $From", 'to 1.2.3-beta.1', 'root new', 'add lib', 'add bin', 'add sweepr-files.txt', 'add sw.cmd', 'first sweepr.ps1')
        $journal = Read-SwSetupJournal -Root $script:Root
        $journal.State | Should -BeExactly 'Swap'
        $journal.From | Should -BeExactly $From
        $journal.To | Should -BeExactly '1.2.3-beta.1'
        $journal.NewRoot | Should -BeTrue
        @($journal.Units).Count | Should -Be 5
    }

    It 'Accepts drop of a file that the new version no longer has (LB-4)' {
        Write-Journal $script:Root ($script:Head + @('replace lib', 'drop NOTICE.md', 'drop README.de.md', 'over sweepr.cmd', 'commit sweepr.ps1'))
        (Read-SwSetupJournal -Root $script:Root).State | Should -BeExactly 'Swap'
    }

    It 'Is invalid: <Case> (S-2)' -ForEach @(
        @{ Case = 'a name that leaves the folder'; Units = @('replace ../x', 'commit sweepr.ps1') }
        @{ Case = 'the name ..'; Units = @('replace ..', 'commit sweepr.ps1') }
        @{ Case = 'an absolute path'; Units = @('replace C:\x', 'commit sweepr.ps1') }
        @{ Case = 'a rooted path'; Units = @('drop /x', 'commit sweepr.ps1') }
        @{ Case = 'a path below bin'; Units = @('replace bin/x.ps1', 'commit sweepr.ps1') }
        @{ Case = 'a path below bin that climbs out'; Units = @('replace bin/../../x', 'commit sweepr.ps1') }
        @{ Case = 'a folder that is not part of the program'; Units = @('replace data', 'commit sweepr.ps1') }
        @{ Case = 'a file that is not part of the program'; Units = @('drop notizen.txt', 'commit sweepr.ps1') }
        @{ Case = 'the work folder'; Units = @('drop .sweepr-update', 'commit sweepr.ps1') }
        @{ Case = 'an unknown verb'; Units = @('remove lib', 'commit sweepr.ps1') }
        @{ Case = 'a unit without a name'; Units = @('replace', 'commit sweepr.ps1') }
        @{ Case = 'an empty line'; Units = @('replace lib', '', 'commit sweepr.ps1') }
        @{ Case = 'a name twice'; Units = @('replace lib', 'drop lib', 'commit sweepr.ps1') }
        @{ Case = 'no commit or first at the end'; Units = @('replace lib', 'replace bin') }
        @{ Case = 'commit before the end'; Units = @('commit sweepr.ps1', 'replace lib') }
        @{ Case = 'commit of another name'; Units = @('replace lib', 'commit install.ps1') }
        @{ Case = 'first of another name'; Units = @('first install.ps1') }
        @{ Case = 'first and commit'; Units = @('first install.ps1', 'commit sweepr.ps1') }
    ) {
        Write-Journal $script:Root ($script:Head + $Units)
        (Read-SwSetupJournal -Root $script:Root).State | Should -BeExactly 'Invalid'
    }

    It 'Is invalid with a wrong head: <Case> (LB-1)' -ForEach @(
        @{ Case = 'another format number'; Head = @('sweepr-swap 2', 'from 0.1.0', 'to 0.2.0', 'root existing') }
        @{ Case = 'no format line'; Head = @('from 0.1.0', 'to 0.2.0', 'root existing') }
        @{ Case = 'no from line'; Head = @('sweepr-swap 1', 'to 0.2.0', 'root existing') }
        @{ Case = 'no to line'; Head = @('sweepr-swap 1', 'from 0.1.0', 'root existing') }
        @{ Case = 'no root line'; Head = @('sweepr-swap 1', 'from 0.1.0', 'to 0.2.0') }
        @{ Case = 'another root word'; Head = @('sweepr-swap 1', 'from 0.1.0', 'to 0.2.0', 'root other') }
        @{ Case = 'lines in another order'; Head = @('sweepr-swap 1', 'to 0.2.0', 'from 0.1.0', 'root existing') }
        @{ Case = 'a target that is no version'; Head = @('sweepr-swap 1', 'from 0.1.0', 'to -', 'root existing') }
        @{ Case = 'a source that is no version'; Head = @('sweepr-swap 1', 'from ../x', 'to 0.2.0', 'root existing') }
    ) {
        Write-Journal $script:Root ($Head + @('replace lib', 'commit sweepr.ps1'))
        (Read-SwSetupJournal -Root $script:Root).State | Should -BeExactly 'Invalid'
    }

    It 'Is invalid when it is empty (LB-1)' {
        Write-Raw (Join-Parts $script:Root '.sweepr-update' 'swap.txt') ''
        (Read-SwSetupJournal -Root $script:Root).State | Should -BeExactly 'Invalid'
    }

    It 'Is invalid with CRLF line ends (LB-1)' {
        Write-Raw (Join-Parts $script:Root '.sweepr-update' 'swap.txt') (($script:Example -join "`r`n") + "`r`n")
        (Read-SwSetupJournal -Root $script:Root).State | Should -BeExactly 'Invalid'
    }

    It 'Is invalid when <First> and <Second> stand side by side (LB-1)' -ForEach @(
        @{ First = 'swap.txt'; Second = 'undo.txt' }
        @{ First = 'swap.txt'; Second = 'cleanup.txt' }
        @{ First = 'undo.txt'; Second = 'cleanup.txt' }
    ) {
        Write-Journal $script:Root $script:Example $First
        Write-Journal $script:Root $script:Example $Second
        (Read-SwSetupJournal -Root $script:Root).State | Should -BeExactly 'Invalid'
    }
}

Describe 'The first entry in the way of a new run (LB-3)' {
    BeforeEach {
        $script:Root = New-TestFolder
        $script:Work = Join-Parts $script:Root '.sweepr-update'
    }

    It 'Is $null for a folder without a work folder (LB-3)' {
        $null -eq (Get-SwSetupRest -Root $script:Root) | Should -BeTrue
        @([System.IO.Directory]::GetFileSystemEntries($script:Root)).Count | Should -Be 0
    }

    It 'Is $null for what may be discarded and for empty old and back folders (LB-1)' {
        foreach ($file in 'new/sweepr.ps1', 'copy/sweepr.ps1', 'swap.tmp', 'recover.ps1') { Write-Raw (Join-Parts $script:Work $file) 'x' }
        foreach ($folder in 'old', 'back') { [void][System.IO.Directory]::CreateDirectory((Join-Parts $script:Work $folder)) }
        $null -eq (Get-SwSetupRest -Root $script:Root) | Should -BeTrue
    }

    It 'Names the journal <File> (LB-3)' -ForEach @(
        @{ File = 'swap.txt' }
        @{ File = 'undo.txt' }
        @{ File = 'cleanup.txt' }
    ) {
        Write-Journal $script:Root $script:Example $File
        Get-SwSetupRest -Root $script:Root | Should -BeExactly (Join-Parts $script:Work $File)
    }

    It 'Names an entry that is left in <Folder> (LB-3)' -ForEach @(
        @{ Folder = 'old' }
        @{ Folder = 'back' }
    ) {
        Write-Raw (Join-Parts $script:Work $Folder 'bin' 'mein.ps1') 'x'
        $path = [string](Get-SwSetupRest -Root $script:Root)
        $path.StartsWith((Join-Parts $script:Work $Folder 'bin')) | Should -BeTrue -Because $path
    }
}
