# Sweepr - tests for the start menu shortcut in lib\setup\integration.ps1.
#
# The start menu is a folder below TestDrive in every test. Seams used with Mock: Get-SwSetupKnownFolder,
# Get-SwSetupShortcut and Write-SwSetupShortcutFile.
#
# Platform notes:
#   - Tests with -Skip write and read a real shortcut file, which needs Windows.

BeforeDiscovery {
    $script:OnWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT

    # Argument texts of shortcuts that do not start the program in <root>.
    $script:Foreign = @(
        @{ Label = 'another folder'; Pattern = '-NoExit -ExecutionPolicy Bypass -File "D:\other\sweepr.ps1"' }
        @{ Label = 'a folder whose name starts the same'; Pattern = '-File "<root>2<sep>sweepr.ps1"' }
        @{ Label = 'a file whose name starts the same'; Pattern = '-File "<root><sep>sweepr.ps1.bak"' }
        @{ Label = 'the path without quotes'; Pattern = '-File <root><sep>sweepr.ps1' }
        @{ Label = 'a folder that the brackets of the name would match'; Pattern = '-File "<match><sep>sweepr.ps1"' }
        @{ Label = 'no arguments'; Pattern = '' }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Module = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'integration.ps1')
    if ([System.IO.File]::Exists($script:Module)) { . $script:Module }

    $script:OnWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
    $script:Sep = [string][System.IO.Path]::DirectorySeparatorChar

    function script:New-Folder([string]$Path) {
        $null = [System.IO.Directory]::CreateDirectory($Path)
        return $Path
    }
    function script:ConvertTo-Plain([string]$Text) { return $Text.Replace('\', '/') }

    function script:Set-Existing([string]$Arguments) {
        [System.IO.File]::WriteAllText($script:Link, 'shortcut')
        $script:Existing = [pscustomobject]@{ Path = $script:Link; Target = 'C:\x\powershell.exe'; Arguments = $Arguments }
    }
    function script:Get-OwnArguments([string]$Root) {
        return '-NoExit -ExecutionPolicy Bypass -File "' + [System.IO.Path]::Combine($Root, 'sweepr.ps1') + '"'
    }
}

Describe 'Setup integration: shortcut' {
    BeforeEach {
        $script:Work = New-Folder (Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8)))
        $script:Programs = New-Folder (Join-Path $script:Work 'programs')
        $script:Link = [System.IO.Path]::Combine($script:Programs, 'Sweepr CLI.lnk')
        $script:Root = New-Folder ([System.IO.Path]::Combine($script:Work, 'Sweepr [a]'))
        $script:Known = @{
            StartMenuPrograms = $script:Programs
            Profile           = (Join-Path $script:Work 'profile')
            System            = (Join-Path $script:Work 'system')
        }
        $script:Existing = $null
        $script:Written = [System.Collections.Generic.List[object]]::new()
        Mock Get-SwSetupKnownFolder { $script:Known[[string]$Name] }
        Mock Write-SwSetupShortcutFile {
            $script:Written.Add([pscustomobject]@{ Path = $Path; Target = $Target; Arguments = $Arguments; WorkingDirectory = $WorkingDirectory })
            [System.IO.File]::WriteAllText($Path, 'shortcut')
        }
    }

    Context 'with a stand-in for reading' {
        BeforeEach {
            Mock Get-SwSetupShortcut { if ([System.IO.File]::Exists($script:Link)) { $script:Existing } }
        }

        It 'LC-6 creates the shortcut with its target, arguments and working directory' {
            $result = @(New-SwSetupShortcut -Folder $script:Root)
            $result | Should -BeExactly @('Created')
            $script:Written.Count | Should -Be 1
            $entry = $script:Written[0]
            ConvertTo-Plain $entry.Path | Should -Be (ConvertTo-Plain $script:Link)
            ConvertTo-Plain $entry.Target | Should -Be (ConvertTo-Plain ([System.IO.Path]::Combine([string[]]@($script:Known.System, 'WindowsPowerShell', 'v1.0', 'powershell.exe'))))
            ConvertTo-Plain $entry.Arguments | Should -BeExactly (ConvertTo-Plain (Get-OwnArguments $script:Root))
            ConvertTo-Plain $entry.WorkingDirectory | Should -Be (ConvertTo-Plain $script:Known.Profile)
        }

        It 'LC-6 does not fail for its own shortcut' {
            Set-Existing (Get-OwnArguments $script:Root)
            $result = New-SwSetupShortcut -Folder $script:Root
            $result | Should -BeIn @('Created', 'Unchanged')
        }

        It 'LC-6 knows its own shortcut whatever the case of the folder' {
            Set-Existing (Get-OwnArguments $script:Root).ToUpperInvariant()
            New-SwSetupShortcut -Folder $script:Root | Should -BeIn @('Created', 'Unchanged')
            Remove-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Removed'
        }

        It 'LC-6 neither overwrites nor removes a shortcut of <Label>' -ForEach $script:Foreign {
            $match = [System.IO.Path]::Combine($script:Work, 'Sweepr a')
            Set-Existing $Pattern.Replace('<root>', $script:Root).Replace('<match>', $match).Replace('<sep>', $script:Sep)
            New-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Failed'
            Remove-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Unchanged'
            $script:Written.Count | Should -Be 0
            [System.IO.File]::ReadAllText($script:Link) | Should -BeExactly 'shortcut'
        }

        It 'LC-6 removes its own shortcut and nothing else' {
            [System.IO.File]::WriteAllText((Join-Path $script:Programs 'Other.lnk'), 'other')
            Set-Existing (Get-OwnArguments $script:Root)
            $result = @(Remove-SwSetupShortcut -Folder $script:Root)
            $result | Should -BeExactly @('Removed')
            [System.IO.File]::Exists($script:Link) | Should -BeFalse
            [System.IO.File]::Exists((Join-Path $script:Programs 'Other.lnk')) | Should -BeTrue
            [System.IO.Directory]::Exists($script:Programs) | Should -BeTrue
        }

        It 'LC-6 has nothing to remove without a shortcut' {
            Remove-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Unchanged'
        }

        It 'LC-6 gives Failed when the shortcut cannot be written' {
            Mock Write-SwSetupShortcutFile { throw 'access denied' }
            New-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Failed'
        }

        It 'LC-6 gives Failed when the shortcut cannot be removed' {
            Set-Existing (Get-OwnArguments $script:Root)
            Mock Remove-SwSetupEntry { throw 'in use' }
            Remove-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Failed'
            [System.IO.File]::Exists($script:Link) | Should -BeTrue
        }

        It 'LC-6 fails to add and has nothing to remove while Windows does not name the start menu' {
            $script:Known['StartMenuPrograms'] = $null
            New-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Failed'
            Remove-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Unchanged'
            $script:Written.Count | Should -Be 0
        }

        It 'LC-6 writes nothing while Windows does not name the folder <Name>' -ForEach @(
            @{ Name = 'Profile' }
            @{ Name = 'System' }
        ) {
            $script:Known[$Name] = $null
            New-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Failed'
            $script:Written.Count | Should -Be 0
        }

        It 'S-4 neither writes nor removes through a linked start menu folder' {
            $real = New-Folder (Join-Path $script:Work 'real')
            $link = Join-Path $script:Work 'linked'
            $type = 'SymbolicLink'
            if ($script:OnWindows) { $type = 'Junction' }
            $null = New-Item -ItemType $type -Path $link -Target $real -ErrorAction Stop
            try {
                $script:Known['StartMenuPrograms'] = $link
                New-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Failed'
                $script:Written.Count | Should -Be 0
                $script:Link = [System.IO.Path]::Combine($link, 'Sweepr CLI.lnk')
                Set-Existing (Get-OwnArguments $script:Root)
                Remove-SwSetupShortcut -Folder $script:Root | Should -BeIn @('Failed', 'Unchanged')
                [System.IO.File]::Exists([System.IO.Path]::Combine($real, 'Sweepr CLI.lnk')) | Should -BeTrue
            }
            finally {
                try { [System.IO.File]::Delete($link) }
                catch { [System.IO.Directory]::Delete($link) }
            }
        }
    }

    Context 'reading' {
        It 'LC-6 gives nothing without a shortcut file' {
            $result = Get-SwSetupShortcut
            $null -eq $result | Should -BeTrue
        }

        It 'LC-6 gives nothing while Windows does not name the start menu' {
            $script:Known['StartMenuPrograms'] = $null
            $result = Get-SwSetupShortcut
            $null -eq $result | Should -BeTrue
        }

        It 'LC-6 does not overwrite or remove a file that cannot be read as a shortcut' {
            [System.IO.File]::WriteAllText($script:Link, 'not a shortcut')
            New-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Failed'
            Remove-SwSetupShortcut -Folder $script:Root | Should -BeIn @('Failed', 'Unchanged')
            $script:Written.Count | Should -Be 0
            [System.IO.File]::ReadAllText($script:Link) | Should -BeExactly 'not a shortcut'
        }

        It 'LC-6 gives Failed when reading throws' {
            [System.IO.File]::WriteAllText($script:Link, 'shortcut')
            Mock Get-SwSetupShortcut { throw 'access denied' }
            New-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Failed'
            Remove-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Failed'
            $script:Written.Count | Should -Be 0
            [System.IO.File]::Exists($script:Link) | Should -BeTrue
        }
    }
}

Describe 'Setup integration: shortcut on Windows' {
    BeforeEach {
        $script:Work = New-Folder (Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8)))
        $script:Programs = New-Folder (Join-Path $script:Work 'programs')
        $script:Link = [System.IO.Path]::Combine($script:Programs, 'Sweepr CLI.lnk')
        $script:Root = New-Folder ([System.IO.Path]::Combine($script:Work, 'Sweepr [a] & b'))
        $script:ProfileFolder = New-Folder (Join-Path $script:Work 'profile')
        $script:SystemFolder = [System.Environment]::SystemDirectory
        $script:Known = @{ StartMenuPrograms = $script:Programs; Profile = $script:ProfileFolder; System = $script:SystemFolder }
        Mock Get-SwSetupKnownFolder { $script:Known[[string]$Name] }
    }

    It 'LC-6 writes a shortcut that reads back with target, arguments and working directory' -Skip:(-not $script:OnWindows) {
        New-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Created'
        $shell = New-Object -ComObject WScript.Shell
        $read = $shell.CreateShortcut($script:Link)
        $powershell = [System.IO.Path]::Combine($script:SystemFolder, 'WindowsPowerShell\v1.0\powershell.exe')
        $read.TargetPath | Should -Be $powershell
        $read.Arguments | Should -BeExactly (Get-OwnArguments $script:Root)
        $read.WorkingDirectory | Should -Be $script:ProfileFolder

        $own = Get-SwSetupShortcut
        $own.Path | Should -Be $script:Link
        $own.Target | Should -Be $powershell
        $own.Arguments | Should -BeExactly (Get-OwnArguments $script:Root)

        New-SwSetupShortcut -Folder (Join-Path $script:Work 'other') | Should -BeExactly 'Failed'
        Remove-SwSetupShortcut -Folder (Join-Path $script:Work 'other') | Should -BeExactly 'Unchanged'
        Remove-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Removed'
        [System.IO.File]::Exists($script:Link) | Should -BeFalse
    }
}
