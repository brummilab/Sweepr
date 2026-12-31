# Sweepr - tests for the rows and the selection menu of bin\uninstall.ps1 (Format-SwUninstallRow and
# Select-SwUninstallPrograms): pages, ticking, search and keys.
#
# Rule numbers in the test names (UC-, S-) number the rules and safety invariants of the uninstall command.
# Keys and typed search terms are given by the tests; what was written since the last key is the screen.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'bin', 'uninstall.ps1'))

    function script:New-TestProgram([string]$Name, [hashtable]$Set = @{}) {
        $program = [pscustomobject]@{
            Id = 'registry:HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\' + $Name; Name = $Name; Version = '1.0'
            Publisher = 'Contoso'; PublisherDisplay = $null; Source = 'Registry'; InstallLocation = $null; SizeBytes = [long]1048576
            RegistryKey = $null; KeyName = $Name; UninstallString = 'x.exe'; QuietUninstallString = $null; WindowsInstaller = $false
            PackageFullName = $null; MergedKeys = @(); Selectable = $true; OwnsFolder = $false
        }
        foreach ($field in $Set.Keys) { $program.$field = $Set[$field] }
        $program
    }
    function script:New-TestNumbered([int]$Count) {
        for ($i = 1; $i -le $Count; $i++) { New-TestProgram ('App-{0:00}' -f $i) }
    }
    function script:New-TestKey([int]$Code, [char]$Character = [char]0) { [pscustomobject]@{ VirtualKeyCode = $Code; Character = $Character } }
    function script:Remove-TestAnsi([string]$Text) { [regex]::Replace($Text, "$([char]27)\[[0-9;]*[A-Za-z]", '') }

    $script:Up = New-TestKey 38
    $script:Down = New-TestKey 40
    $script:PageUp = New-TestKey 33
    $script:PageDown = New-TestKey 34
    $script:Space = New-TestKey 32 ' '
    $script:Enter = New-TestKey 13 ([char]13)
    $script:Escape = New-TestKey 27 ([char]27)
    $script:Backspace = New-TestKey 8 ([char]8)
    $script:Slash = New-TestKey 191 '/'

    function script:Invoke-TestMenu {
        param([object[]]$Programs, [object[]]$Keys, [string[]]$Searches = @(), [int]$ProtectedCount = 0, [string[]]$Notices = @(), [string]$SessionType = 'Normal')
        foreach ($key in $Keys) { $script:Keys.Enqueue($key) }
        foreach ($term in $Searches) { $script:Searches.Enqueue($term) }
        @(Select-SwUninstallPrograms -Programs $Programs -ProtectedCount $ProtectedCount -Notices $Notices -SessionType $SessionType)
    }
    function script:Get-TestNames($Result) { (@($Result) | ForEach-Object { $_.Name }) -join ',' }
    # The screen that was shown when key number Index (from 1) was asked for.
    function script:Get-TestScreen([int]$Index) { Remove-TestAnsi ($script:Screens[$Index - 1] -join "`n") }
    function script:Get-TestRowLine([int]$Index, [string]$Name) { @((Get-TestScreen $Index) -split "`n" | Where-Object { $_.Contains($Name) }) | Select-Object -First 1 }
}

Describe 'Format-SwUninstallRow' {
    BeforeEach {
        $script:Long = New-TestProgram ('Contoso ' + ('Long Name ' * 10)) @{ Version = '10.20.30.40000.500000' }
        $script:Short = New-TestProgram 'Contoso Editor' @{ Version = '2.5'; SizeBytes = [long]3145728 }
    }

    It 'UC-5 has the length Width - 7 at width <Width>' -TestCases @(
        @{ Width = 80; Length = 73 }, @{ Width = 70; Length = 63 }, @{ Width = 69; Length = 61 }, @{ Width = 60; Length = 53 },
        @{ Width = 27; Length = 20 }, @{ Width = 120; Length = 76 }
    ) {
        $short = [string](Format-SwUninstallRow -Program $script:Short -Width $Width)
        $long = [string](Format-SwUninstallRow -Program $script:Long -Width $Width)
        (Measure-SwDisplayWidth -Text $short) | Should -Be $Length
        (Measure-SwDisplayWidth -Text $long) | Should -Be $Length
    }

    It 'UC-5 writes name, version, size and Store column at width 80' {
        $row = [string](Format-SwUninstallRow -Program $script:Short -Width 80)
        $row.Substring(0, 39).TrimEnd() | Should -BeExactly 'Contoso Editor'
        $row.Substring(40, 14).Trim() | Should -BeExactly '2.5'
        $row.Substring(55, 12) | Should -BeExactly (([string](Format-SwByteSize -Bytes 3145728)).PadLeft(12))
        $row.Substring(68, 5) | Should -BeExactly '     '
    }

    It 'UC-5 marks a Store app and writes "not measured" for an unknown size' {
        $app = New-TestProgram 'Contoso Notes' @{ Source = 'WindowsStore'; SizeBytes = $null }
        $row = [string](Format-SwUninstallRow -Program $app -Width 80)
        $row | Should -Match 'not measured Store$'
    }

    It 'UC-5 shows no version below width 70' {
        [string](Format-SwUninstallRow -Program $script:Short -Width 60) | Should -Not -Match '2\.5 '
        [string](Format-SwUninstallRow -Program $script:Short -Width 70) | Should -Match '2\.5 '
    }

    It 'UC-5 cuts a long name and a long version at the end' {
        $row = [string](Format-SwUninstallRow -Program $script:Long -Width 80)
        $row.Substring(0, 39) | Should -Match '^Contoso Long Name .*\.\.\.$'
        $row.Substring(40, 14) | Should -Match '^10\.20\.30\..*\.\.\.$'
    }

    It 'UC-5 counts cells, not characters, for wide characters' {
        $wide = -join (1..30 | ForEach-Object { [char]0x6F22 })
        $row = [string](Format-SwUninstallRow -Program (New-TestProgram $wide) -Width 80)
        (Measure-SwDisplayWidth -Text $row) | Should -Be 73
    }

    It 'S-14 UC-5 writes no control or format character' {
        $program = New-TestProgram ('Contoso' + [char]27 + '[31m' + [char]0x202E + 'x' + [char]9) @{ Version = '1' + [char]0x200B + '0' }
        $row = [string](Format-SwUninstallRow -Program $program -Width 80)
        $row | Should -Not -Match ('[\x00-\x1F\x7F-\x9F' + [char]0x200B + [char]0x202E + ']')
    }
}

Describe 'Select-SwUninstallPrograms' {
    BeforeEach {
        $script:Keys = New-Object System.Collections.Queue
        $script:Searches = New-Object System.Collections.Queue
        $script:Lines = New-Object System.Collections.Generic.List[string]
        $script:Screens = New-Object System.Collections.Generic.List[object]
        $script:Order = New-Object System.Collections.Generic.List[string]

        Mock Read-SwUninstallKey {
            $script:Order.Add('key')
            $script:Screens.Add($script:Lines.ToArray())
            $script:Lines.Clear()
            if ($script:Keys.Count -eq 0) { throw 'no more keys' }
            $script:Keys.Dequeue()
        }
        Mock Read-Host { if ($script:Searches.Count -eq 0) { return '' }; $script:Searches.Dequeue() }
        Mock Clear-SwUninstallInputBuffer { $script:Order.Add('clear') }
        Mock Clear-Host { }
        Mock Write-Host { $script:Lines.Add([string]$Object) }
        Mock Write-SwInfo { $script:Lines.Add([string]$Message) }
        Mock Write-SwSuccess { $script:Lines.Add([string]$Message) }
        Mock Write-SwWarning { $script:Lines.Add([string]$Message) }
        Mock Write-SwError { $script:Lines.Add([string]$Message) }
        Mock Get-SwConsoleSize { @{ Width = 80; Height = 30 } }
    }

    Context 'the screen' {
        It 'UC-6 shows 12 rows, the page and the notices' {
            $null = Invoke-TestMenu -Programs (New-TestNumbered 30) -Keys @($script:Escape) -Notices 'Store apps could not be listed.' -ProtectedCount 4
            $screen = Get-TestScreen 1
            @($screen -split "`n" | Where-Object { $_ -match 'App-\d\d' }).Count | Should -Be 12
            $screen | Should -Match 'Page 1 of 3'
            $screen | Should -Match 'Store apps could not be listed\.'
            $screen | Should -Match 'Not listed: 4 protected \('
            $screen | Should -Not -Match 'Selected:'
            Get-TestRowLine 1 'App-01' | Should -Match '\[ \]'
        }

        It 'UC-6 shows no protected line without protected programs' {
            $null = Invoke-TestMenu -Programs (New-TestNumbered 2) -Keys @($script:Escape)
            Get-TestScreen 1 | Should -Not -Match 'Not listed'
        }

        It 'UC-6 keeps the notices on every screen' {
            $null = Invoke-TestMenu -Programs (New-TestNumbered 2) -Keys @($script:Down, $script:Escape) -Notices 'Store apps could not be listed.'
            Get-TestScreen 2 | Should -Match 'Store apps could not be listed\.'
        }

        It 'UC-6 marks a program that cannot be selected and says why in a session of type <Session>' -TestCases @(
            @{ Session = 'ElevatedByUac'; Text = 'run sw without administrator rights to remove this' }
            @{ Session = 'Unknown'; Text = 'Sweepr could not determine the session type' }
        ) {
            $locked = New-TestProgram 'Northwind Sync' @{ Selectable = $false }
            $null = Invoke-TestMenu -Programs @($locked) -Keys @($script:Escape) -SessionType $Session
            Get-TestRowLine 1 'Northwind Sync' | Should -Match '\[-\]'
            Get-TestScreen 1 | Should -Match ('(?m)^\s*\[-\] .*' + [regex]::Escape($Text))
        }

        It 'UC-6 shows the hint only on a page with such a row' {
            $programs = @(New-TestNumbered 12) + @(New-TestProgram 'Northwind Sync' @{ Selectable = $false })
            $null = Invoke-TestMenu -Programs $programs -Keys @($script:PageDown, $script:Escape) -SessionType 'ElevatedByUac'
            Get-TestScreen 1 | Should -Not -Match 'without administrator rights'
            Get-TestScreen 2 | Should -Match 'without administrator rights'
        }

        It 'UC-6 shows the folder or the id below the marked row of two programs with the same name' {
            $first = New-TestProgram 'Contoso Editor' @{ InstallLocation = 'C:\Tools\EditorA' }
            $second = New-TestProgram 'Contoso Editor' @{ Id = 'registry:second-entry' }
            $null = Invoke-TestMenu -Programs @($first, $second) -Keys @($script:Down, $script:Escape)
            Get-TestScreen 1 | Should -Match 'C:\\Tools\\EditorA'
            Get-TestScreen 1 | Should -Not -Match 'registry:second-entry'
            Get-TestScreen 2 | Should -Match 'registry:second-entry'
        }

        It 'UC-6 sums the selection, with "at least" when a size is unknown' {
            $programs = @((New-TestProgram 'Contoso A'), (New-TestProgram 'Contoso B'), (New-TestProgram 'Contoso C' @{ SizeBytes = $null }))
            $null = Invoke-TestMenu -Programs $programs -Keys @($script:Space, $script:Down, $script:Space, $script:Down, $script:Space, $script:Escape)
            Get-TestScreen 3 | Should -Match ('Selected: 1 programs \(' + [regex]::Escape((Format-SwByteSize -Bytes 1048576)) + '\)')
            Get-TestScreen 5 | Should -Match ('Selected: 2 programs \(' + [regex]::Escape((Format-SwByteSize -Bytes 2097152)) + '\)')
            Get-TestScreen 6 | Should -Match ('Selected: 3 programs \(at least ' + [regex]::Escape((Format-SwByteSize -Bytes 2097152)) + '\)')
        }

        It 'UC-9 clears the input buffer before the first screen' {
            $null = Invoke-TestMenu -Programs (New-TestNumbered 2) -Keys @($script:Escape)
            $script:Order[0] | Should -BeExactly 'clear'
        }
    }

    Context 'keys' {
        It 'UC-9 gives the ticked program on Enter' {
            $result = Invoke-TestMenu -Programs (New-TestNumbered 3) -Keys @($script:Down, $script:Space, $script:Enter)
            Get-TestNames $result | Should -BeExactly 'App-02'
        }

        It 'UC-9 does nothing on Enter without a selection' {
            $result = Invoke-TestMenu -Programs (New-TestNumbered 3) -Keys @($script:Enter, $script:Space, $script:Enter)
            Get-TestNames $result | Should -BeExactly 'App-01'
        }

        It 'UC-9 takes a tick back with Space' {
            $result = Invoke-TestMenu -Programs (New-TestNumbered 3) -Keys @($script:Space, $script:Space, $script:Down, $script:Space, $script:Enter)
            Get-TestNames $result | Should -BeExactly 'App-02'
        }

        It 'UC-9 does not wrap at the first and the last row' {
            $result = Invoke-TestMenu -Programs (New-TestNumbered 3) -Keys @($script:Up, $script:Space, $script:Down, $script:Down, $script:Down, $script:Down, $script:Space, $script:Enter)
            Get-TestNames $result | Should -BeExactly 'App-01,App-03'
        }

        It 'UC-9 goes to the first row of the next page on Page Down' {
            $keys = @($script:Down, $script:Down, $script:Down, $script:Down, $script:Down, $script:PageDown, $script:Space, $script:Enter)
            Get-TestNames (Invoke-TestMenu -Programs (New-TestNumbered 30) -Keys $keys) | Should -BeExactly 'App-13'
        }

        It 'UC-9 goes to the first row of the previous page on Page Up' {
            $keys = @($script:PageDown, $script:PageDown, $script:Down, $script:PageUp, $script:Space, $script:Enter)
            Get-TestNames (Invoke-TestMenu -Programs (New-TestNumbered 30) -Keys $keys) | Should -BeExactly 'App-13'
        }

        It 'UC-9 goes to the last row on Page Down on the last page and to the first on Page Up on the first' {
            $keys = @($script:PageDown, $script:PageDown, $script:PageDown, $script:Space, $script:PageUp, $script:PageUp, $script:Down, $script:PageUp, $script:Space, $script:Enter)
            Get-TestNames (Invoke-TestMenu -Programs (New-TestNumbered 30) -Keys $keys) | Should -BeExactly 'App-01,App-30'
        }

        It 'UC-9 turns the page with the mark' {
            $keys = @(1..12 | ForEach-Object { $script:Down }) + @($script:Escape)
            $null = Invoke-TestMenu -Programs (New-TestNumbered 30) -Keys $keys
            Get-TestScreen 13 | Should -Match 'Page 2 of 3'
            Get-TestScreen 13 | Should -Match 'App-13'
        }

        It 'UC-9 gives nothing on <Label>' -TestCases @(
            @{ Label = 'Escape'; Code = 27; Character = [char]27 }
            @{ Label = 'q'; Code = 81; Character = [char]'q' }
            @{ Label = 'Q'; Code = 81; Character = [char]'Q' }
        ) {
            $result = Invoke-TestMenu -Programs (New-TestNumbered 3) -Keys @($script:Space, (New-TestKey $Code $Character), $script:Enter)
            @($result).Count | Should -Be 0
            $script:Screens.Count | Should -Be 2
        }

        It 'UC-9 gives nothing when a key cannot be read' {
            $result = Invoke-TestMenu -Programs (New-TestNumbered 3) -Keys @($script:Space)
            @($result).Count | Should -Be 0
        }
    }

    Context 'selection' {
        It 'S-4 UC-7 ticks programs with the same name one by one' {
            $first = New-TestProgram 'Contoso Editor' @{ Id = 'registry:first' }
            $second = New-TestProgram 'Contoso Editor' @{ Id = 'registry:second' }
            $result = Invoke-TestMenu -Programs @($first, $second) -Keys @($script:Down, $script:Space, $script:Enter)
            @($result).Count | Should -Be 1
            $result[0].Id | Should -BeExactly 'registry:second'
        }

        It 'UC-7 gives the programs in list order, each once' {
            $keys = @($script:Down, $script:Down, $script:Space, $script:Up, $script:Up, $script:Space, $script:Enter)
            $result = Invoke-TestMenu -Programs (New-TestNumbered 3) -Keys $keys
            Get-TestNames $result | Should -BeExactly 'App-01,App-03'
            @($result).Count | Should -Be 2
        }

        It 'UC-7 keeps the selection across pages' {
            $keys = @($script:Space, $script:PageDown, $script:Space, $script:PageUp, $script:Enter)
            Get-TestNames (Invoke-TestMenu -Programs (New-TestNumbered 30) -Keys $keys) | Should -BeExactly 'App-01,App-13'
        }

        It 'S-4 UC-7 never ticks a program that cannot be selected' {
            $programs = @((New-TestProgram 'Northwind Sync' @{ Selectable = $false }), (New-TestProgram 'Contoso Editor'))
            $keys = @($script:Space, $script:Enter, $script:Down, $script:Space, $script:Enter)
            $result = Invoke-TestMenu -Programs $programs -Keys $keys -SessionType 'ElevatedByUac'
            Get-TestNames $result | Should -BeExactly 'Contoso Editor'
        }

        It 'UC-7 also gives a ticked program that the search hides' {
            $programs = @((New-TestProgram 'Contoso Editor'), (New-TestProgram 'Fabrikam Viewer'))
            $keys = @($script:Space, $script:Slash, $script:Space, $script:Enter)
            $result = Invoke-TestMenu -Programs $programs -Keys $keys -Searches 'fabrikam'
            Get-TestNames $result | Should -BeExactly 'Contoso Editor,Fabrikam Viewer'
        }
    }

    Context 'search' {
        BeforeEach {
            $script:List = @((New-TestProgram 'Alpha Tool'), (New-TestProgram 'Tool [x64]'), (New-TestProgram 'Beta App'), (New-TestProgram 'Tool [x86]'), (New-TestProgram 'What? *Pro* `1'))
        }

        It 'UC-8 S-12 finds <Term> literally and without case' -TestCases @(
            @{ Term = '['; Expected = 'Tool [x64]' }
            @{ Term = '[X86]'; Expected = 'Tool [x86]' }
            @{ Term = '*'; Expected = 'What? *Pro* `1' }
            @{ Term = '?'; Expected = 'What? *Pro* `1' }
            @{ Term = '`'; Expected = 'What? *Pro* `1' }
            @{ Term = 'beta'; Expected = 'Beta App' }
        ) {
            $result = Invoke-TestMenu -Programs $script:List -Keys @($script:Slash, $script:Space, $script:Enter) -Searches $Term
            Get-TestNames $result | Should -BeExactly $Expected
        }

        It 'UC-8 shows only the hits' {
            $null = Invoke-TestMenu -Programs $script:List -Keys @($script:Slash, $script:Escape) -Searches 'tool'
            $screen = Get-TestScreen 2
            $screen | Should -Match 'Alpha Tool'
            $screen | Should -Match 'Tool \[x64\]'
            $screen | Should -Not -Match 'Beta App'
            $screen | Should -Match 'tool'
        }

        It 'UC-8 shows the only hit of a search, ticks it and gives it back as one program' {
            # Windows PowerShell 5.1 gives a single object no Count. This property stands in for that on every
            # host: a list of one that was unrolled has no number of hits.
            foreach ($program in $script:List) { $program | Add-Member -NotePropertyName Count -NotePropertyValue $null }
            $result = Invoke-TestMenu -Programs $script:List -Keys @($script:Slash, $script:Space, $script:Enter) -Searches 'beta'
            $script:Screens.Count | Should -Be 3
            $found = Get-TestScreen 2
            $found | Should -Match '\[ \].*Beta App'
            $found | Should -Match 'Page 1 of 1'
            $found | Should -Not -Match 'Alpha Tool'
            $found | Should -Not -Match 'No matches\.'
            Get-TestRowLine 3 'Beta App' | Should -Match '\[x\]'
            @($result).Count | Should -Be 1
            @($result)[0].Name | Should -BeExactly 'Beta App'
        }

        It 'UC-8 says "No matches." and ignores Space and arrows without a hit' {
            $keys = @($script:Slash, $script:Space, $script:Down, $script:Up, $script:PageDown, $script:PageUp, $script:Space, $script:Enter, $script:Escape)
            $result = Invoke-TestMenu -Programs $script:List -Keys $keys -Searches 'zzz'
            @($result).Count | Should -Be 0
            $script:Screens.Count | Should -Be 9
            Get-TestScreen 2 | Should -Match 'No matches\.'
            Get-TestScreen 2 | Should -Match 'Page 1 of 1'
        }

        It 'UC-8 clears the search with an empty term' {
            $null = Invoke-TestMenu -Programs $script:List -Keys @($script:Slash, $script:Slash, $script:Escape) -Searches @('beta', '')
            Get-TestScreen 3 | Should -Match 'Alpha Tool'
        }

        It 'UC-9 clears the search with Backspace' {
            $null = Invoke-TestMenu -Programs $script:List -Keys @($script:Slash, $script:Backspace, $script:Escape) -Searches 'beta'
            Get-TestScreen 3 | Should -Match 'Alpha Tool'
        }

        It 'UC-9 starts the search by the character, not by the key code' {
            $slash = New-TestKey 111 '/'
            $result = Invoke-TestMenu -Programs $script:List -Keys @($slash, $script:Space, $script:Enter) -Searches 'beta'
            Get-TestNames $result | Should -BeExactly 'Beta App'
        }

        It 'UC-9 does not start the search for another character on the same key' {
            $minus = New-TestKey 191 '-'
            $result = Invoke-TestMenu -Programs $script:List -Keys @($minus, $script:Space, $script:Enter) -Searches 'beta'
            Get-TestNames $result | Should -BeExactly 'Alpha Tool'
            Should -Invoke Read-Host -Times 0 -Exactly
        }
    }
}
