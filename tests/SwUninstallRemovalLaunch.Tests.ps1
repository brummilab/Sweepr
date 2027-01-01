# Sweepr - tests for the command that lib\uninstall\removal.ps1 derives from a program's registration
# (Get-SwUninstallLaunch): MSI, the vendor's quiet command, Inno Setup, NSIS, the registered command and the
# hand-over to another program.
#
# Rule numbers in the test names (UB-) number the rules of the uninstall command's behavior.
# All programs are small files below $TestDrive; nothing is started.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'removal.ps1'))
    $script:Counter = 0
    $script:Guid = '{1A2B3C4D-1111-2222-3333-ABCDEF012345}'
    $script:MsiArguments = '/x ' + $script:Guid + ' /passive /norestart REBOOT=ReallySuppress'

    function script:P {
        param([string]$Base, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Parts)
        $result = $Base
        foreach ($part in $Parts) { $result = [System.IO.Path]::Combine($result, $part) }
        $result
    }
    function script:New-TestDir([string]$Path) { [void][System.IO.Directory]::CreateDirectory($Path); $Path }
    function script:New-TestFile([string]$Path, [string]$Content = 'MZ') {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllBytes($Path, [System.Text.Encoding]::ASCII.GetBytes($Content))
        $Path
    }
    # A file that holds "Nullsoft" at the given offset.
    function script:New-TestNsisFile([string]$Path, [int]$Offset = 512, [string]$Marker = 'Nullsoft') {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        $mark = [System.Text.Encoding]::ASCII.GetBytes($Marker)
        $bytes = New-Object byte[] ($Offset + $mark.Length + 16)
        [System.Array]::Copy($mark, 0, $bytes, $Offset, $mark.Length)
        [System.IO.File]::WriteAllBytes($Path, $bytes)
        $Path
    }
    function script:Q([string]$Path) { '"' + $Path + '"' }
    function script:New-TestProgram([hashtable]$Set = @{}, [string]$KeyName = 'Contoso') {
        $key = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\' + $KeyName
        $program = [pscustomobject]@{
            Id = 'registry:' + $key; Name = 'Contoso Editor'; Version = '1.0'; Publisher = 'Contoso'; PublisherDisplay = $null
            Source = 'Registry'; InstallLocation = $null; SizeBytes = $null; RegistryKey = $key; KeyName = $KeyName
            UninstallString = $null; QuietUninstallString = $null; WindowsInstaller = $false; PackageFullName = $null
            MergedKeys = @($key); Selectable = $true; OwnsFolder = $false
        }
        foreach ($name in $Set.Keys) { $program.$name = $Set[$name] }
        $program
    }
    function script:Get-TestLaunch([hashtable]$Set = @{}, [string]$KeyName = 'Contoso') {
        Get-SwUninstallLaunch -Program (New-TestProgram -Set $Set -KeyName $KeyName)
    }
}

Describe 'Get-SwUninstallLaunch' {
    BeforeEach {
        $script:Counter++
        $script:Work = New-TestDir (P $TestDrive ('l' + $script:Counter))
        $script:Sys = New-TestDir (P $script:Work 'win' 'System32')
        $script:App = New-TestDir (P $script:Work 'App')
        # Both spellings, because the host of the test may have a case-sensitive file system.
        $script:Msi = New-TestFile (P $script:Sys 'msiexec.exe')
        $null = New-TestFile (P $script:Sys 'MsiExec.exe')
        Mock Get-SwUninstallSystemFolder { $script:Sys }
        Mock Test-SwUninstallFixedDrive { $true }
    }

    Context 'MSI' {
        It 'UB-3 rewrites <Command> to the fixed removal command' -TestCases @(
            @{ Command = 'MsiExec.exe /I{1a2b3c4d-1111-2222-3333-abcdef012345}' }
            @{ Command = 'MsiExec.exe /X{1A2B3C4D-1111-2222-3333-ABCDEF012345}' }
            @{ Command = 'msiexec /x {1A2B3C4D-1111-2222-3333-ABCDEF012345}' }
            @{ Command = 'msiexec.exe -x{1A2B3C4D-1111-2222-3333-ABCDEF012345}' }
            @{ Command = 'msiexec.exe -I {1A2B3C4D-1111-2222-3333-ABCDEF012345}' }
        ) {
            $launch = Get-TestLaunch @{ UninstallString = $Command }
            $launch.FilePath | Should -Be $script:Msi
            $launch.Arguments | Should -BeExactly $script:MsiArguments
            $launch.Kind | Should -BeExactly 'msi'
            $launch.HandsOff | Should -BeFalse
        }

        It 'UB-3 rewrites a command that also holds the switch <Switch>' -TestCases @(
            @{ Switch = '/quiet' }, @{ Switch = '/passive' }, @{ Switch = '/q' }, @{ Switch = '/qn' }, @{ Switch = '/qb' },
            @{ Switch = '/qb!' }, @{ Switch = '/qr' }, @{ Switch = '/qf' }, @{ Switch = '/norestart' }, @{ Switch = '/promptrestart' },
            @{ Switch = '/forcerestart' }, @{ Switch = '-quiet' }, @{ Switch = '-forcerestart' }, @{ Switch = 'REBOOT=ReallySuppress' },
            @{ Switch = 'REBOOT=Suppress' }
        ) {
            $launch = Get-TestLaunch @{ UninstallString = 'msiexec.exe /X' + $script:Guid + ' ' + $Switch }
            $launch.Arguments | Should -BeExactly $script:MsiArguments
            $launch.Kind | Should -BeExactly 'msi'
        }

        It 'UB-3 takes the MSI command before a quiet command of the vendor' {
            $quiet = New-TestFile (P $script:App 'quiet.exe')
            $launch = Get-TestLaunch @{ UninstallString = 'msiexec.exe /I' + $script:Guid; QuietUninstallString = (Q $quiet) + ' /s' }
            $launch.Kind | Should -BeExactly 'msi'
            $launch.FilePath | Should -Be $script:Msi
        }

        It 'UB-3 builds the command from the key name of an MSI product without an uninstall string' {
            $launch = Get-TestLaunch -Set @{ WindowsInstaller = $true } -KeyName '{1a2b3c4d-1111-2222-3333-abcdef012345}'
            $launch.FilePath | Should -Be $script:Msi
            $launch.Arguments | Should -BeExactly $script:MsiArguments
            $launch.Kind | Should -BeExactly 'msi'
        }

        It 'UB-3 gives nothing without an uninstall string when <Label>' -TestCases @(
            @{ Label = 'the entry is no Windows Installer product'; Installer = $false; Key = '{1A2B3C4D-1111-2222-3333-ABCDEF012345}' }
            @{ Label = 'the key name is more than a GUID'; Installer = $true; Key = '{1A2B3C4D-1111-2222-3333-ABCDEF012345}_is1' }
            @{ Label = 'the key name is no GUID'; Installer = $true; Key = 'Contoso' }
        ) {
            Get-TestLaunch -Set @{ WindowsInstaller = $Installer } -KeyName $Key | Should -BeNullOrEmpty
        }

        It 'UB-3 gives nothing when msiexec.exe is missing in the system folder' {
            Remove-Item -LiteralPath $script:Msi -Force
            Remove-Item -LiteralPath (P $script:Sys 'MsiExec.exe') -Force -ErrorAction SilentlyContinue
            Get-TestLaunch @{ UninstallString = 'msiexec.exe /I' + $script:Guid } | Should -BeNullOrEmpty
            Get-TestLaunch -Set @{ WindowsInstaller = $true } -KeyName $script:Guid | Should -BeNullOrEmpty
        }

        It 'UB-3 keeps a patch removal as it is and only UB-5 adds /norestart' {
            $text = '/i ' + $script:Guid + ' MSIPATCHREMOVE=C:\p\fix.msp'
            $launch = Get-TestLaunch @{ UninstallString = 'msiexec ' + $text }
            $launch.Arguments | Should -BeExactly ($text + ' /norestart')
            $launch.Kind | Should -BeExactly 'registered'
        }

        It 'UB-3 does not rewrite a command with <Extra>' -TestCases @(
            @{ Extra = 'REMOVE=ALL' }, @{ Extra = '/L*v log.txt' }, @{ Extra = '/x {99999999-1111-2222-3333-ABCDEF012345}' }
        ) {
            $text = '/x ' + $script:Guid + ' ' + $Extra
            $launch = Get-TestLaunch @{ UninstallString = 'msiexec.exe ' + $text }
            $launch.Arguments | Should -BeExactly ($text + ' /norestart')
            $launch.Kind | Should -BeExactly 'registered'
        }

        It 'UB-3 does not take another program with a GUID for MSI' {
            $setup = New-TestFile (P $script:App 'setup.exe')
            $launch = Get-TestLaunch -Set @{ UninstallString = (Q $setup) + ' /x' + $script:Guid; WindowsInstaller = $true } -KeyName $script:Guid
            $launch.FilePath | Should -BeExactly $setup
            $launch.Arguments | Should -BeExactly ('/x' + $script:Guid)
            $launch.Kind | Should -BeExactly 'registered'
        }

        It 'UB-5 marks a registered msiexec command with <Switch> as msi' -TestCases @(
            @{ Switch = '/quiet' }, @{ Switch = '/passive' }, @{ Switch = '/qn' }, @{ Switch = '/qb' }, @{ Switch = '/QN' }
        ) {
            $text = '/x ' + $script:Guid + ' REMOVE=ALL ' + $Switch
            $launch = Get-TestLaunch @{ UninstallString = 'msiexec.exe ' + $text }
            $launch.Kind | Should -BeExactly 'msi'
            $launch.Arguments | Should -BeExactly ($text + ' /norestart')
        }

        It 'UB-5 keeps a quiet msiexec command as quiet and adds /norestart' {
            $text = '/x ' + $script:Guid + ' REMOVE=ALL /qn'
            $launch = Get-TestLaunch @{ UninstallString = 'msiexec.exe /x ' + $script:Guid + ' REMOVE=ALL'; QuietUninstallString = 'msiexec.exe ' + $text }
            $launch.Kind | Should -BeExactly 'quiet'
            $launch.Arguments | Should -BeExactly ($text + ' /norestart')
        }

        It 'UB-5 adds no second /norestart, whatever the case of the one there' {
            $text = '/x ' + $script:Guid + ' REMOVE=ALL /NORESTART'
            (Get-TestLaunch @{ UninstallString = 'msiexec.exe ' + $text }).Arguments | Should -BeExactly $text
        }
    }

    Context 'the quiet command of the vendor' {
        It 'UB-4 uses a quiet command that can be started' {
            $exe = New-TestFile (P $script:App 'uninstall.exe')
            $launch = Get-TestLaunch @{ UninstallString = (Q $exe) + ' /ui'; QuietUninstallString = (Q $exe) + ' --silent' }
            $launch.FilePath | Should -BeExactly $exe
            $launch.Arguments | Should -BeExactly '--silent'
            $launch.Kind | Should -BeExactly 'quiet'
        }

        It 'UB-4 falls back to the registered command when the quiet command cannot be started' {
            $exe = New-TestFile (P $script:App 'uninstall.exe')
            $launch = Get-TestLaunch @{ UninstallString = (Q $exe) + ' /ui'; QuietUninstallString = (Q (P $script:App 'gone.exe')) + ' /s' }
            $launch.FilePath | Should -BeExactly $exe
            $launch.Arguments | Should -BeExactly '/ui'
            $launch.Kind | Should -BeExactly 'registered'
        }

        It 'UB-4 and UB-6 give nothing when neither command can be started' {
            Get-TestLaunch @{ UninstallString = (Q (P $script:App 'gone.exe')); QuietUninstallString = 'gone2.exe /s' } | Should -BeNullOrEmpty
        }

        It 'UB-4 uses the registered command for Proton Pass 1.37.0 and adds nothing' {
            $update = New-TestNsisFile (P $script:App 'Update.exe')
            $launch = Get-TestLaunch @{ Name = 'Proton Pass'; Publisher = 'Proton AG'; Version = '1.37.0'
                UninstallString = (Q $update) + ' --uninstall'; QuietUninstallString = (Q $update) + ' --uninstall -s' }
            $launch.FilePath | Should -BeExactly $update
            $launch.Arguments | Should -BeExactly '--uninstall'
            $launch.Kind | Should -BeExactly 'registered'
        }

        It 'UB-4 keeps the quiet command when <Label>' -TestCases @(
            @{ Label = 'the name differs in case'; Change = @{ Name = 'proton pass' }; Registered = '--uninstall'; Quiet = '--uninstall -s'; OtherFile = $false }
            @{ Label = 'the publisher differs'; Change = @{ Publisher = 'Proton' }; Registered = '--uninstall'; Quiet = '--uninstall -s'; OtherFile = $false }
            @{ Label = 'the version differs'; Change = @{ Version = '1.37.1' }; Registered = '--uninstall'; Quiet = '--uninstall -s'; OtherFile = $false }
            @{ Label = 'the quiet arguments differ'; Change = @{}; Registered = '--uninstall'; Quiet = '--uninstall -s --x'; OtherFile = $false }
            @{ Label = 'the registered arguments differ'; Change = @{}; Registered = '--uninstall --x'; Quiet = '--uninstall -s'; OtherFile = $false }
            @{ Label = 'the registered command names another file'; Change = @{}; Registered = '--uninstall'; Quiet = '--uninstall -s'; OtherFile = $true }
        ) {
            $update = New-TestFile (P $script:App 'Update.exe')
            $other = New-TestFile (P $script:Work 'Other' 'Update.exe')
            $registeredFile = $update
            if ($OtherFile) { $registeredFile = $other }
            $set = @{ Name = 'Proton Pass'; Publisher = 'Proton AG'; Version = '1.37.0'
                UninstallString = (Q $registeredFile) + ' ' + $Registered; QuietUninstallString = (Q $update) + ' ' + $Quiet }
            foreach ($name in $Change.Keys) { $set[$name] = $Change[$name] }
            $launch = Get-TestLaunch $set
            $launch.Kind | Should -BeExactly 'quiet'
            $launch.Arguments | Should -BeExactly $Quiet
        }
    }

    Context 'Inno Setup' {
        BeforeEach {
            $script:Inno = New-TestFile (P $script:App 'unins000.exe')
            $null = New-TestFile (P $script:App 'unins000.dat')
        }

        It 'UB-5 makes a registered command "<Given>" silent' -TestCases @(
            @{ Given = ''; Expected = '/SILENT /SUPPRESSMSGBOXES /NORESTART' }
            @{ Given = '/LOG'; Expected = '/LOG /SILENT /SUPPRESSMSGBOXES /NORESTART' }
            @{ Given = '/SUPPRESSMSGBOXES'; Expected = '/SUPPRESSMSGBOXES /SILENT /NORESTART' }
            @{ Given = '/norestart'; Expected = '/norestart /SILENT /SUPPRESSMSGBOXES' }
            @{ Given = '/SILENTLY'; Expected = '/SILENTLY /SILENT /SUPPRESSMSGBOXES /NORESTART' }
        ) {
            $launch = Get-TestLaunch @{ UninstallString = ((Q $script:Inno) + ' ' + $Given).Trim() }
            $launch.FilePath | Should -BeExactly $script:Inno
            $launch.Arguments | Should -BeExactly $Expected
            $launch.Kind | Should -BeExactly 'inno'
        }

        It 'UB-5 only adds /NORESTART to a registered command "<Given>" that is silent already' -TestCases @(
            @{ Given = '/SILENT'; Expected = '/SILENT /NORESTART' }
            @{ Given = '/VERYSILENT'; Expected = '/VERYSILENT /NORESTART' }
            @{ Given = '/verysilent /NoRestart'; Expected = '/verysilent /NoRestart' }
        ) {
            $launch = Get-TestLaunch @{ UninstallString = (Q $script:Inno) + ' ' + $Given }
            $launch.Arguments | Should -BeExactly $Expected
            $launch.Kind | Should -BeExactly 'inno'
        }

        It 'UB-5 only adds /NORESTART to a quiet command "<Given>"' -TestCases @(
            @{ Given = '/VERYSILENT'; Expected = '/VERYSILENT /NORESTART' }
            @{ Given = '/LOG'; Expected = '/LOG /NORESTART' }
            @{ Given = '/SILENT /NORESTART'; Expected = '/SILENT /NORESTART' }
        ) {
            $launch = Get-TestLaunch @{ UninstallString = (Q $script:Inno); QuietUninstallString = (Q $script:Inno) + ' ' + $Given }
            $launch.Arguments | Should -BeExactly $Expected
            $launch.Kind | Should -BeExactly 'quiet'
        }

        It 'UB-5 adds nothing to <File> <Label>' -TestCases @(
            @{ File = 'unins00.exe'; Data = 'unins00.dat'; Label = 'with two digits' }
            @{ File = 'unins001.exe'; Data = ''; Label = 'without its .dat file' }
            @{ File = 'uninstall.exe'; Data = 'uninstall.dat'; Label = 'with another name' }
        ) {
            $folder = New-TestDir (P $script:Work 'Other')
            $exe = New-TestFile (P $folder $File)
            if ($Data) { $null = New-TestFile (P $folder $Data) }
            $launch = Get-TestLaunch @{ UninstallString = (Q $exe) + ' /x' }
            $launch.Arguments | Should -BeExactly '/x'
            $launch.Kind | Should -BeExactly 'registered'
        }
    }

    Context 'the registered command and NSIS' {
        It 'UB-6 keeps other commands word for word' {
            $exe = New-TestFile (P $script:App 'remove.exe')
            $launch = Get-TestLaunch @{ UninstallString = (Q $exe) + ' /a="x y"  /b=[1]' }
            $launch.FilePath | Should -BeExactly $exe
            $launch.Arguments | Should -BeExactly '/a="x y"  /b=[1]'
            $launch.Kind | Should -BeExactly 'registered'
            $launch.HandsOff | Should -BeFalse
        }

        It 'UB-6 gives nothing when the registered command cannot be started' {
            Get-TestLaunch @{ UninstallString = (Q (P $script:App 'gone.exe')) } | Should -BeNullOrEmpty
        }

        It 'UB-7 adds /S to an NSIS uninstaller: "<Given>"' -TestCases @(
            @{ Given = ''; Expected = '/S' }
            @{ Given = '/x'; Expected = '/x /S' }
        ) {
            $exe = New-TestNsisFile (P $script:App 'uninstall.exe')
            $launch = Get-TestLaunch @{ UninstallString = ((Q $exe) + ' ' + $Given).Trim() }
            $launch.Arguments | Should -BeExactly $Expected
            $launch.Kind | Should -BeExactly 'nsis'
        }

        It 'UB-7 inserts /S directly before _?= : <Given>' -TestCases @(
            @{ Given = '_?=C:\App'; Expected = '/S _?=C:\App' }
            @{ Given = '/x _?=C:\My App'; Expected = '/x /S _?=C:\My App' }
        ) {
            $exe = New-TestNsisFile (P $script:App 'un.exe')
            $launch = Get-TestLaunch @{ UninstallString = (Q $exe) + ' ' + $Given }
            $launch.Arguments | Should -BeExactly $Expected
            $launch.Kind | Should -BeExactly 'nsis'
        }

        It 'UB-7 leaves a command that holds /S already' {
            $exe = New-TestNsisFile (P $script:App 'un.exe')
            $launch = Get-TestLaunch @{ UninstallString = (Q $exe) + ' /S' }
            $launch.Arguments | Should -BeExactly '/S'
            $launch.Kind | Should -BeExactly 'nsis'
        }

        It 'UB-7 adds no /S next to the switch <Switch>' -TestCases @(
            @{ Switch = '/quiet' }, @{ Switch = '/passive' }, @{ Switch = '/silent' }, @{ Switch = '/q' }, @{ Switch = '/s' },
            @{ Switch = '-s' }, @{ Switch = '-Silent' }
        ) {
            $exe = New-TestNsisFile (P $script:App 'un.exe')
            $launch = Get-TestLaunch @{ UninstallString = (Q $exe) + ' ' + $Switch }
            $launch.Arguments | Should -BeExactly $Switch
            $launch.Kind | Should -BeExactly 'registered'
        }

        It 'UB-7 finds the marker up to the end of the first MiB' {
            $exe = New-TestNsisFile (P $script:App 'un.exe') -Offset (1048576 - 8)
            (Get-TestLaunch @{ UninstallString = (Q $exe) }).Kind | Should -BeExactly 'nsis'
        }

        It 'UB-7 does not take a file for NSIS when <Label>' -TestCases @(
            @{ Label = 'the marker lies behind the first MiB'; Offset = 1048576; Marker = 'Nullsoft' }
            @{ Label = 'the marker is spelled differently'; Offset = 512; Marker = 'nullsoft' }
        ) {
            $exe = New-TestNsisFile (P $script:App 'un.exe') -Offset $Offset -Marker $Marker
            $launch = Get-TestLaunch @{ UninstallString = (Q $exe) }
            $launch.Arguments | Should -BeExactly ''
            $launch.Kind | Should -BeExactly 'registered'
        }

        It 'UB-7 takes a file that cannot be read for no NSIS file' {
            $exe = New-TestNsisFile (P $script:App 'un.exe')
            $lock = [System.IO.File]::Open($exe, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
            try { $launch = Get-TestLaunch @{ UninstallString = (Q $exe) } }
            finally { $lock.Dispose() }
            $launch.Arguments | Should -BeExactly ''
            $launch.Kind | Should -BeExactly 'registered'
        }

        It 'UB-7 adds nothing to a quiet command of an NSIS file' {
            $exe = New-TestNsisFile (P $script:App 'un.exe')
            $launch = Get-TestLaunch @{ UninstallString = (Q $exe); QuietUninstallString = (Q $exe) + ' /x' }
            $launch.Arguments | Should -BeExactly '/x'
            $launch.Kind | Should -BeExactly 'quiet'
        }

        It 'UB-7 adds no /S to the Steam client' {
            $exe = New-TestNsisFile (P $script:App 'uninstall.exe')
            $null = New-TestFile (P $script:App 'steam.exe')
            $launch = Get-TestLaunch @{ Name = 'Steam'; UninstallString = (Q $exe) }
            $launch.Arguments | Should -BeExactly ''
            $launch.Kind | Should -BeExactly 'registered'
        }

        It 'UB-7 adds /S for <Name> when <Label>' -TestCases @(
            @{ Name = 'Steam'; Label = 'no steam.exe lies beside the uninstaller'; WithSteam = $false }
            @{ Name = 'Steam Tools'; Label = 'only the name starts like Steam'; WithSteam = $true }
        ) {
            $exe = New-TestNsisFile (P $script:App 'uninstall.exe')
            if ($WithSteam) { $null = New-TestFile (P $script:App 'steam.exe') }
            (Get-TestLaunch @{ Name = $Name; UninstallString = (Q $exe) }).Arguments | Should -BeExactly '/S'
        }
    }

    Context 'hand-over to another program' {
        It 'UB-12 sets HandsOff for the arguments "<Arguments>"' -TestCases @(
            @{ Arguments = 'steam://uninstall/1' }
            @{ Arguments = '/open https://example.com/remove' }
            @{ Arguments = 'com.example.app://remove' }
        ) {
            $exe = New-TestFile (P $script:App 'steam.exe')
            $launch = Get-TestLaunch @{ UninstallString = (Q $exe) + ' ' + $Arguments }
            $launch.HandsOff | Should -BeTrue
            $launch.Arguments | Should -BeExactly $Arguments
        }

        It 'UB-12 sets no HandsOff for the arguments "<Arguments>"' -TestCases @(
            @{ Arguments = '/dir=C://App' }
            @{ Arguments = '/x C:\App' }
            @{ Arguments = '/a:b //c' }
        ) {
            $exe = New-TestFile (P $script:App 'remove.exe')
            (Get-TestLaunch @{ UninstallString = (Q $exe) + ' ' + $Arguments }).HandsOff | Should -BeFalse
        }
    }

    Context 'variables in commands of the machine' {
        BeforeEach {
            $script:Own = New-TestDir (P $script:Work 'own')
            $script:Foreign = New-TestDir (P $script:Work 'foreign')
            foreach ($folder in $script:Own, $script:Foreign) { $null = New-TestFile (P $folder 'un.exe') }
            $script:Sep = [string][System.IO.Path]::DirectorySeparatorChar
            $script:SavedWindir = $env:windir
            $script:SavedUserFolder = $env:SWTEST_USERDIR
        }
        AfterEach {
            $env:windir = $script:SavedWindir
            $env:SWTEST_USERDIR = $script:SavedUserFolder
        }

        It 'UB-1a splits the commands of a program below <Hive> <How>' -TestCases @(
            @{ Hive = 'HKEY_LOCAL_MACHINE'; Expected = $true; How = 'with -Machine' }
            @{ Hive = 'HKEY_CURRENT_USER'; Expected = $false; How = 'without -Machine' }
        ) {
            $script:Program = P $script:Own 'un.exe'
            $script:Switches = New-Object System.Collections.ArrayList
            Mock Split-SwUninstallCommand {
                $null = $script:Switches.Add([bool](Get-Variable -Name Machine -ValueOnly -ErrorAction SilentlyContinue))
                [pscustomobject]@{ FilePath = $script:Program; Arguments = '/x' }
            }
            $key = $Hive + '\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Contoso'
            $launch = Get-TestLaunch @{ RegistryKey = $key; MergedKeys = @($key); UninstallString = (Q $script:Program) + ' /x'
                QuietUninstallString = (Q $script:Program) + ' /quiet' }
            $launch | Should -Not -BeNullOrEmpty
            $script:Switches.Count | Should -BeGreaterThan 0
            @($script:Switches | Where-Object { $_ -ne $Expected }).Count | Should -Be 0
        }

        It 'UB-1a a changed windir does not choose the program of a machine entry, in the <Value>' -TestCases @(
            @{ Value = 'registered command'; Quiet = $false }
            @{ Value = 'quiet command'; Quiet = $true }
        ) {
            Mock Get-SwUninstallMachineVariable { if ($Name -ieq 'windir') { $script:Own } }
            $env:windir = $script:Foreign
            $command = '"%windir%' + $script:Sep + 'un.exe" /S'
            $set = @{ UninstallString = $command }
            if ($Quiet) { $set.QuietUninstallString = $command }
            $launch = Get-TestLaunch $set
            $launch.FilePath | Should -Be (P $script:Own 'un.exe')
            if ($Quiet) { $launch.Kind | Should -BeExactly 'quiet' }
        }

        It 'UB-1a a changed windir does not get into the arguments of a machine entry' {
            Mock Get-SwUninstallMachineVariable { if ($Name -ieq 'windir') { $script:Own } }
            $env:windir = $script:Foreign
            $launch = Get-TestLaunch @{ UninstallString = (Q (P $script:Own 'un.exe')) + ' /log=%windir%' }
            $launch.Arguments | Should -BeExactly ('/log=' + $script:Own)
        }

        It 'UB-1a gives nothing for a machine entry whose program needs another variable' {
            Mock Get-SwUninstallMachineVariable { }
            $env:SWTEST_USERDIR = $script:Foreign
            Get-TestLaunch @{ UninstallString = '"%SWTEST_USERDIR%' + $script:Sep + 'un.exe" /S' } | Should -BeNullOrEmpty
        }

        It 'UB-1a takes the variables of the process for an entry of the current user' {
            $env:windir = $script:Foreign
            $key = 'HKEY_CURRENT_USER\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Contoso'
            $launch = Get-TestLaunch @{ RegistryKey = $key; MergedKeys = @($key); UninstallString = '"%windir%' + $script:Sep + 'un.exe" /S' }
            $launch.FilePath | Should -Be (P $script:Foreign 'un.exe')
        }
    }
}
