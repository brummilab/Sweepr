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
        # What the stand-in for writing stores differently: arguments as a code page that lacks a character would, and
        # the target as Windows may name it.
        $script:LoseFrom = $null
        $script:LoseTo = ''
        $script:StoredTarget = $null
        $script:Written = [System.Collections.Generic.List[object]]::new()
        Mock Get-SwSetupKnownFolder { $script:Known[[string]$Name] }
        Mock Write-SwSetupShortcutFile {
            $script:Written.Add([pscustomobject]@{ Path = $Path; Target = $Target; Arguments = $Arguments; WorkingDirectory = $WorkingDirectory })
            [System.IO.File]::WriteAllText($Path, 'shortcut')
            $stored = [pscustomobject]@{ Path = $Path; Target = $Target; Arguments = $Arguments }
            if ($null -ne $script:StoredTarget) { $stored.Target = $script:StoredTarget }
            if ($null -ne $script:LoseFrom) {
                $stored.Arguments = $stored.Arguments.Replace($script:LoseFrom, $script:LoseTo)
            }
            $script:Existing = $stored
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

        It 'LC-6 deletes the shortcut and gives Failed when its arguments read back with <Label>, under <Culture>' -ForEach @(
            foreach ($culture in 'en-US', 'tr-TR') {
                @{ Label = 'a switch lost'; Name = 'Sweepr'; From = '-NoExit '; To = ''; Culture = $culture }
                @{ Label = 'a question mark for a letter'; Name = 'Sweepr <0142>'; From = '<0142>'; To = '?'; Culture = $culture }
                @{ Label = 'a plain letter for a letter'; Name = 'Sweepr <0142>'; From = '<0142>'; To = 'l'; Culture = $culture }
                @{ Label = 'a soft hyphen lost'; Name = 'Swee<00AD>pr'; From = '<00AD>'; To = ''; Culture = $culture }
                @{ Label = 'a plain I for a dotted capital I'; Name = 'Sweepr <0130>'; From = '<0130>'; To = 'I'; Culture = $culture }
                @{ Label = 'a plain K for the Kelvin sign'; Name = 'Sweepr <212A>'; From = '<212A>'; To = 'K'; Culture = $culture }
            }
        ) {
            $texts = @{ Name = $Name; From = $From; To = $To }
            foreach ($key in 'Name', 'From', 'To') {
                foreach ($code in 0x00AD, 0x0130, 0x0142, 0x212A) { $texts[$key] = $texts[$key].Replace(('<{0:X4}>' -f $code), [string][char]$code) }
            }
            $script:LoseFrom = $texts.From
            $script:LoseTo = $texts.To
            $root = New-Folder ([System.IO.Path]::Combine($script:Work, $texts.Name))
            $saved = [System.Threading.Thread]::CurrentThread.CurrentCulture
            try {
                [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::new($Culture)
                $result = @(New-SwSetupShortcut -Folder $root)
            }
            finally { [System.Threading.Thread]::CurrentThread.CurrentCulture = $saved }
            $result | Should -BeExactly @('Failed')
            $script:Written.Count | Should -Be 1
            [System.IO.File]::Exists($script:Link) | Should -BeFalse
        }

        It 'LC-6 keeps the file and gives Created when the target reads back as <Label>' -ForEach @(
            @{ Label = 'the folder of 32 bit programs'; Stored = 'C:\Windows\SysWOW64\WindowsPowerShell\v1.0\powershell.exe' }
            @{ Label = 'another program'; Stored = 'D:\other\other.exe' }
        ) {
            $script:StoredTarget = $Stored
            $result = @(New-SwSetupShortcut -Folder $script:Root)
            $result | Should -BeExactly @('Created')
            $script:Written.Count | Should -Be 1
            [System.IO.File]::ReadAllText($script:Link) | Should -BeExactly 'shortcut'
        }

        It 'LC-6 leaves the file and gives Failed when it cannot be read right after writing' {
            Mock Get-SwSetupShortcut { if ([System.IO.File]::Exists($script:Link)) { throw 'damaged' } }
            $result = @(New-SwSetupShortcut -Folder $script:Root)
            $result | Should -BeExactly @('Failed')
            $script:Written.Count | Should -Be 1
            [System.IO.File]::ReadAllText($script:Link) | Should -BeExactly 'shortcut'
        }

        It 'LC-6 neither overwrites nor removes a shortcut whose folder only looks like this one: <Label>, under <Culture>' -ForEach @(
            foreach ($culture in 'en-US', 'tr-TR') {
                @{ Label = 'a dotted capital I'; Name = 'init'; Other = '<0130>nit'; Culture = $culture }
                @{ Label = 'a soft hyphen'; Name = 'init'; Other = 'in<00AD>it'; Culture = $culture }
                @{ Label = 'the Kelvin sign'; Name = 'kit'; Other = '<212A>it'; Culture = $culture }
            }
        ) {
            $made = $Other
            foreach ($code in 0x00AD, 0x0130, 0x212A) { $made = $made.Replace(('<{0:X4}>' -f $code), [string][char]$code) }
            Set-Existing (Get-OwnArguments ([System.IO.Path]::Combine($script:Work, $made)))
            $root = [System.IO.Path]::Combine($script:Work, $Name)
            $saved = [System.Threading.Thread]::CurrentThread.CurrentCulture
            try {
                [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::new($Culture)
                New-SwSetupShortcut -Folder $root | Should -BeExactly 'Failed'
                Remove-SwSetupShortcut -Folder $root | Should -BeExactly 'Unchanged'
            }
            finally { [System.Threading.Thread]::CurrentThread.CurrentCulture = $saved }
            $script:Written.Count | Should -Be 0
            [System.IO.File]::Exists($script:Link) | Should -BeTrue
        }

        It 'LC-6 neither removes nor touches its own shortcut while Windows does not name the folder <Name>' -ForEach @(
            @{ Name = 'Profile' }
            @{ Name = 'System' }
        ) {
            Set-Existing (Get-OwnArguments $script:Root)
            $script:Known[$Name] = $null
            New-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Failed'
            $result = @(Remove-SwSetupShortcut -Folder $script:Root)
            $result | Should -BeExactly @('Failed')
            $script:Written.Count | Should -Be 0
            [System.IO.File]::ReadAllText($script:Link) | Should -BeExactly 'shortcut'
        }

        It 'LC-6 writes nothing for its own shortcut with exactly these arguments, whatever its target' {
            Set-Existing (Get-OwnArguments $script:Root)
            $result = @(New-SwSetupShortcut -Folder $script:Root)
            $result | Should -BeExactly @('Unchanged')
            $script:Written.Count | Should -Be 0
            [System.IO.File]::ReadAllText($script:Link) | Should -BeExactly 'shortcut'
        }

        It 'LC-6 writes its own shortcut again when its arguments have <Label>' -ForEach @(
            @{ Label = 'fewer switches'; Before = '-File '; Code = 0 }
            @{ Label = 'one switch more'; Before = '-NoExit -NoProfile -ExecutionPolicy Bypass -File '; Code = 0 }
            @{ Label = 'an invisible character in a switch'; Before = '-NoExit<X> -ExecutionPolicy Bypass -File '; Code = 0x00AD }
        ) {
            $own = Get-OwnArguments $script:Root
            Set-Existing ($Before.Replace('<X>', [string][char]$Code) + $own.Substring($own.IndexOf('"')))
            $result = @(New-SwSetupShortcut -Folder $script:Root)
            $result | Should -BeExactly @('Created')
            $script:Written.Count | Should -Be 1
            [string]::Equals($script:Written[0].Arguments, $own, [System.StringComparison]::Ordinal) | Should -BeTrue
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
                New-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Failed'
                Remove-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Failed'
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
            Remove-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Failed'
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

Describe 'Setup integration: a shortcut file that names no target' {
    BeforeAll {
        # A stand-in for the shell object: a damaged file can load as an empty shortcut instead of failing.
        function New-Object {
            param([string]$ComObject)
            $shell = [pscustomobject]@{ Name = $ComObject }
            $shell | Add-Member -MemberType ScriptMethod -Name CreateShortcut -Value {
                param($Path)
                [pscustomobject]@{ FullName = $Path; TargetPath = ''; Arguments = $script:LoadedArguments; WorkingDirectory = '' }
            }
            $shell
        }
    }
    BeforeEach {
        $script:Work = New-Folder (Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8)))
        $script:Programs = New-Folder (Join-Path $script:Work 'programs')
        $script:Link = [System.IO.Path]::Combine($script:Programs, 'Sweepr CLI.lnk')
        $script:Root = New-Folder (Join-Path $script:Work 'Sweepr')
        $script:Known = @{ StartMenuPrograms = $script:Programs; Profile = (Join-Path $script:Work 'profile'); System = (Join-Path $script:Work 'system') }
        [System.IO.File]::WriteAllText($script:Link, 'shortcut')
        Mock Get-SwSetupKnownFolder { $script:Known[[string]$Name] }
        Mock Write-SwSetupShortcutFile { }
    }

    It 'LC-6 takes a shortcut without a target for one that cannot be read, with <Label> arguments' -ForEach @(
        @{ Label = 'its own'; Own = $true }
        @{ Label = 'no'; Own = $false }
    ) {
        $script:LoadedArguments = ''
        if ($Own) { $script:LoadedArguments = Get-OwnArguments $script:Root }
        { Get-SwSetupShortcut } | Should -Throw
        New-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Failed'
        Remove-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Failed'
        Should -Invoke Write-SwSetupShortcutFile -Times 0 -Exactly
        [System.IO.File]::ReadAllText($script:Link) | Should -BeExactly 'shortcut'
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

    It 'LC-6 stores a folder with a letter outside the Windows code page exactly, or leaves no shortcut' -Skip:(-not $script:OnWindows) {
        $root = New-Folder ([System.IO.Path]::Combine($script:Work, 'Sweepr ' + [char]0x0142))
        $result = New-SwSetupShortcut -Folder $root
        $result | Should -BeIn @('Created', 'Failed')
        if ($result -eq 'Failed') {
            [System.IO.File]::Exists($script:Link) | Should -BeFalse
        }
        else {
            $shell = New-Object -ComObject WScript.Shell
            [string]::Equals($shell.CreateShortcut($script:Link).Arguments, (Get-OwnArguments $root), [System.StringComparison]::Ordinal) | Should -BeTrue
        }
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

    It 'LC-6 leaves an existing shortcut with exactly these arguments untouched' -Skip:(-not $script:OnWindows) {
        $other = [System.IO.Path]::Combine($env:SystemRoot, 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe')
        $shell = New-Object -ComObject WScript.Shell
        $link = $shell.CreateShortcut($script:Link)
        $link.TargetPath = $other
        $link.Arguments = Get-OwnArguments $script:Root
        $link.Save()
        $then = [datetime]::new(2000, 1, 1, 0, 0, 0, [System.DateTimeKind]::Utc)
        [System.IO.File]::SetLastWriteTimeUtc($script:Link, $then)

        New-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Unchanged'
        [System.IO.File]::GetLastWriteTimeUtc($script:Link) | Should -Be $then
        $shell.CreateShortcut($script:Link).TargetPath | Should -Be $other
    }

    It 'LC-6 does not write the shortcut of a first run again' -Skip:(-not $script:OnWindows) {
        New-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Created'
        $then = [datetime]::new(2000, 1, 1, 0, 0, 0, [System.DateTimeKind]::Utc)
        [System.IO.File]::SetLastWriteTimeUtc($script:Link, $then)
        New-SwSetupShortcut -Folder $script:Root | Should -BeExactly 'Unchanged'
        [System.IO.File]::GetLastWriteTimeUtc($script:Link) | Should -Be $then
    }

    It 'LC-6 gives Created and keeps the file in a 32 bit PowerShell' -Skip:(-not ($script:OnWindows -and [System.Environment]::Is64BitOperatingSystem)) {
        $exe = [System.IO.Path]::Combine($env:SystemRoot, 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe')
        # The stand-in for the known folders keeps the real start menu out of reach.
        $code = @"
`$ProgressPreference = 'SilentlyContinue'
. '$($script:Module.Replace("'", "''"))'
function Get-SwSetupKnownFolder {
    param([string]`$Name)
    @{ StartMenuPrograms = '$($script:Programs.Replace("'", "''"))'; Profile = '$($script:ProfileFolder.Replace("'", "''"))'; System = '$($script:SystemFolder.Replace("'", "''"))' }[`$Name]
}
New-SwSetupShortcut -Folder '$($script:Root.Replace("'", "''"))'
"@
        $encoded = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($code))
        $saved = $env:PSModulePath
        try {
            # The 32 bit host must not load the modules of the host that runs the tests.
            $env:PSModulePath = $null
            $output = @(& $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded)
        }
        finally { $env:PSModulePath = $saved }
        $output | Should -Be @('Created')
        [System.IO.File]::Exists($script:Link) | Should -BeTrue
    }
}
