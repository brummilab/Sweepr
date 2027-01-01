# Sweepr - tests for Resolve-SwSetupTarget in lib\setup\folder.ps1: which folder a run may use as the program folder.
#
# Seams used with Mock: Get-SwSetupKnownFolder (a table of folders), Get-SwUninstallSessionType and Resolve-SwSafePath
# (unchanged text unless a test needs another final spelling).
#
# The rules are pure text rules, so most folders lie below a short root that does not exist. The temporary folder of a
# Windows runner is too long for the limit of 100 characters. Tests that need real folders or links use TestDrive.
#
# Platform notes:
#   - Links are junctions on Windows and symbolic links elsewhere.
#   - Tests marked with -Skip ask the real Windows and run only there.

BeforeDiscovery {
    $script:OnWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT

    # Each folder is a list of names below the short root.
    $script:Above = @(
        @{ Label = 'the profile'; Names = @('Users', 'Example') }
        @{ Label = 'the parent of the profile'; Names = @('Users') }
        @{ Label = 'LocalAppData'; Names = @('Users', 'Example', 'AppData', 'Local') }
        @{ Label = 'the parent of LocalAppData'; Names = @('Users', 'Example', 'AppData') }
        @{ Label = 'the Programs folder of the user'; Names = @('Users', 'Example', 'AppData', 'Local', 'Programs') }
        @{ Label = 'RoamingAppData'; Names = @('Users', 'Example', 'AppData', 'Roaming') }
        @{ Label = 'the desktop'; Names = @('Users', 'Example', 'Desktop') }
        @{ Label = 'the documents'; Names = @('Users', 'Example', 'Documents') }
    )
    $script:Below = @(
        @{ Label = 'the Windows folder'; Names = @('Windows') }
        @{ Label = 'a folder in Windows'; Names = @('Windows', 'Temp', 's') }
        @{ Label = 'Program Files'; Names = @('Program Files') }
        @{ Label = 'a folder in Program Files'; Names = @('Program Files', 'Sweepr') }
        @{ Label = 'a folder in Program Files (x86)'; Names = @('Program Files (x86)', 'Sweepr') }
        @{ Label = 'a folder in ProgramData'; Names = @('ProgramData', 'Sweepr') }
        @{ Label = 'the data folder in LocalAppData'; Names = @('Users', 'Example', 'AppData', 'Local', 'Sweepr') }
        @{ Label = 'a folder in the data folder'; Names = @('Users', 'Example', 'AppData', 'Local', 'Sweepr', 'app') }
        @{ Label = 'the temporary folder'; Names = @('Users', 'Example', 'AppData', 'Local', 'Temp') }
        @{ Label = 'a folder in the temporary folder'; Names = @('Users', 'Example', 'AppData', 'Local', 'Temp', 's') }
        @{ Label = 'the settings folder'; Names = @('Users', 'Example', '.config', 'sweepr') }
        @{ Label = 'a folder in the settings folder'; Names = @('Users', 'Example', '.config', 'sweepr', 's') }
        @{ Label = 'the cache folder'; Names = @('Users', 'Example', '.cache', 'sweepr') }
        @{ Label = 'a folder in the cache folder'; Names = @('Users', 'Example', '.cache', 'sweepr', 's') }
    )
    $script:Allowed = @(
        @{ Label = 'a folder in the profile'; Names = @('Users', 'Example', 'Tools', 'sweepr') }
        @{ Label = 'the default folder'; Names = @('Users', 'Example', 'AppData', 'Local', 'Programs', 'sweepr-cli') }
        @{ Label = 'a folder in the documents'; Names = @('Users', 'Example', 'Documents', 'sweepr') }
        @{ Label = 'a folder on the desktop'; Names = @('Users', 'Example', 'Desktop', 'sweepr') }
        @{ Label = 'a folder in RoamingAppData'; Names = @('Users', 'Example', 'AppData', 'Roaming', 'sweepr') }
        @{ Label = 'a name that starts like Program Files'; Names = @('Program Files Extra', 's') }
        @{ Label = 'a name that starts like Windows'; Names = @('Windows2', 's') }
        @{ Label = 'a name that starts like the data folder'; Names = @('Users', 'Example', 'AppData', 'Local', 'SweeprTools') }
        @{ Label = 'a name that starts like the temporary folder'; Names = @('Users', 'Example', 'AppData', 'Local', 'Temporary') }
        @{ Label = 'a name that starts like the settings folder'; Names = @('Users', 'Example', '.config', 'sweepr2') }
        @{ Label = 'another folder beside the settings folder'; Names = @('Users', 'Example', '.config', 'other') }
        @{ Label = 'a folder outside all user folders'; Names = @('Tools', 'sweepr') }
        @{ Label = 'spaces and brackets of the round kind'; Names = @('My Tools (x86)', 's') }
        @{ Label = 'characters that a shell would read'; Names = @("a&b'c!d", 's') }
        @{ Label = 'a name with a leading dot'; Names = @('.tools', 's') }
    )
    $script:BadNames = @(
        @{ Label = 'a semicolon'; Name = 'a;b' }
        @{ Label = 'a percent sign'; Name = 'a%b' }
        @{ Label = 'a double quote'; Name = 'a"b' }
        @{ Label = 'an opening bracket'; Name = 'Tools [USB' }
        @{ Label = 'a closing bracket'; Name = 'Tools USB]' }
        @{ Label = 'an asterisk'; Name = 'a*b' }
        @{ Label = 'a question mark'; Name = 'a?b' }
        @{ Label = 'a less-than sign'; Name = 'a<b' }
        @{ Label = 'a greater-than sign'; Name = 'a>b' }
        @{ Label = 'a vertical bar'; Name = 'a|b' }
        @{ Label = 'a colon after the drive'; Name = 'a:b' }
        @{ Label = 'a tab'; Name = "a`tb" }
        @{ Label = 'a line feed'; Name = "a`nb" }
        @{ Label = 'a control character'; Name = ('a' + [char]1 + 'b') }
        @{ Label = 'a name that ends in a dot'; Name = 'tools.' }
        @{ Label = 'a name that ends in a space'; Name = 'tools ' }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Module = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'folder.ps1')
    if ([System.IO.File]::Exists($script:Module)) { . $script:Module }

    $script:OnWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
    $script:Sep = [string][System.IO.Path]::DirectorySeparatorChar
    $script:Short = '/swt'
    if ($script:OnWindows) { $script:Short = 'C:\swt' }
    # The long form of TestDrive, as a normalized path gives it.
    $script:Drive = [System.IO.Path]::GetFullPath([string]$TestDrive)

    function script:Join-Names([string]$Base, [string[]]$Names) {
        foreach ($name in $Names) { $Base = $Base.TrimEnd('\', '/') + $script:Sep + $name }
        return $Base
    }
    function script:Get-Below([string[]]$Names) { Join-Names $script:Short $Names }

    function script:New-KnownTable([string]$Base) {
        $profileFolder = Join-Names $Base @('Users', 'Example')
        return @{
            Profile           = $profileFolder
            LocalAppData      = (Join-Names $profileFolder @('AppData', 'Local'))
            RoamingAppData    = (Join-Names $profileFolder @('AppData', 'Roaming'))
            StartMenuPrograms = (Join-Names $profileFolder @('AppData', 'Roaming', 'Microsoft', 'Windows', 'Start Menu', 'Programs'))
            Desktop           = (Join-Names $profileFolder @('Desktop'))
            Documents         = (Join-Names $profileFolder @('Documents'))
            System            = (Join-Names $Base @('Windows', 'System32'))
            Windows           = (Join-Names $Base @('Windows'))
            ProgramFiles      = (Join-Names $Base @('Program Files'))
            ProgramFilesX86   = (Join-Names $Base @('Program Files (x86)'))
            ProgramData       = (Join-Names $Base @('ProgramData'))
        }
    }

    function script:Assert-Refused($Result) {
        [string]$Result.Problem | Should -Match '^Cannot use .+: .+\. Nothing was changed\.$'
    }
    function script:Assert-Linked($Result) {
        [string]$Result.Problem | Should -Match '^Cannot use .+: it is or lies below a linked folder\. Nothing was changed\.$'
    }
    function script:Assert-Allowed($Result, [string]$Path) {
        $Result.Problem | Should -BeNullOrEmpty
        $Result.Path | Should -Be $Path
    }

    function script:New-Folder([string]$Path) {
        $null = [System.IO.Directory]::CreateDirectory($Path)
        return $Path
    }
    function script:New-Work { New-Folder (Join-Names $script:Drive @('t' + [guid]::NewGuid().ToString('N').Substring(0, 6))) }
    function script:New-Link([string]$Path, [string]$Target) {
        $type = 'SymbolicLink'
        if ($script:OnWindows) { $type = 'Junction' }
        $null = New-Item -ItemType $type -Path $Path -Target $Target -ErrorAction Stop
        $script:Links.Add($Path)
    }
    function script:Remove-Links {
        # Remove the links first, so that the cleanup of TestDrive never walks through one.
        foreach ($link in $script:Links) {
            try { [System.IO.File]::Delete($link) }
            catch { [System.IO.Directory]::Delete($link) }
        }
        $script:Links.Clear()
    }
}

Describe 'Setup target' {
    BeforeAll {
        $script:Links = [System.Collections.Generic.List[string]]::new()
    }
    BeforeEach {
        $script:Known = New-KnownTable $script:Short
        Mock Get-SwSetupKnownFolder { $script:Known[[string]$Name] }
        Mock Get-SwUninstallSessionType { 'Normal' }
        Mock Resolve-SwSafePath { $Path }
        $script:SavedLocation = Get-Location
        $script:SavedDirectory = [System.Environment]::CurrentDirectory
    }
    AfterEach {
        Set-Location -LiteralPath $script:SavedLocation.Path
        [System.Environment]::CurrentDirectory = $script:SavedDirectory
        Remove-Links
    }

    Context 'resolving (LA-3)' {
        It 'LA-3 takes the default folder below LocalAppData for an empty path' {
            $default = Get-Below 'Users', 'Example', 'AppData', 'Local', 'Programs', 'sweepr-cli'
            Assert-Allowed (Resolve-SwSetupTarget -Path '') $default
            Assert-Allowed (Resolve-SwSetupTarget) $default
        }

        It 'S-3 does not take the default folder from the environment' {
            $saved = [System.Environment]::GetEnvironmentVariable('LOCALAPPDATA')
            try {
                [System.Environment]::SetEnvironmentVariable('LOCALAPPDATA', (Get-Below 'Falle'))
                Assert-Allowed (Resolve-SwSetupTarget) (Get-Below 'Users', 'Example', 'AppData', 'Local', 'Programs', 'sweepr-cli')
            }
            finally { [System.Environment]::SetEnvironmentVariable('LOCALAPPDATA', $saved) }
        }

        It 'LA-3 takes a relative path from the PowerShell location, not from the working directory of the process' {
            $work = New-Work
            $a = New-Folder (Join-Names $work @('A'))
            $b = New-Folder (Join-Names $work @('B'))
            Set-Location -LiteralPath $a
            [System.Environment]::CurrentDirectory = $b
            Assert-Allowed (Resolve-SwSetupTarget -Path 'x') (Join-Names $a @('x'))
            [System.IO.Directory]::Exists((Join-Names $a @('x'))) | Should -BeFalse
            [System.IO.Directory]::Exists((Join-Names $b @('x'))) | Should -BeFalse
        }

        It 'LA-3 normalizes dot segments of a relative path' {
            $work = New-Work
            $a = New-Folder (Join-Names $work @('A'))
            Set-Location -LiteralPath $a
            Assert-Allowed (Resolve-SwSetupTarget -Path (Join-Names '.' @('..', 'x'))) (Join-Names $work @('x'))
        }

        It 'LA-3 refuses a relative path while the PowerShell location is not a folder' {
            Set-Location -Path 'Env:'
            [System.Environment]::CurrentDirectory = New-Work
            Assert-Refused (Resolve-SwSetupTarget -Path 'x')
        }

        It 'LA-3 removes trailing separators' {
            $target = Get-Below 'Tools', 'sweepr'
            Assert-Allowed (Resolve-SwSetupTarget -Path ($target + $script:Sep + $script:Sep)) $target
        }

        It 'LA-3 refuses a <Case> and changes nothing' -ForEach @(
            @{ Case = 'link'; Names = @('link') }
            @{ Case = 'folder below a link that does not exist yet'; Names = @('link', 'sweepr') }
            @{ Case = 'folder two levels below a link'; Names = @('link', 'a', 'sweepr') }
        ) {
            $work = New-Work
            $real = New-Folder (Join-Names $work @('real'))
            New-Link (Join-Names $work @('link')) $real
            # The final spelling would hide the link.
            $script:Link = Join-Names $work @('link')
            $script:Real = $real
            Mock Resolve-SwSafePath { $Path.Replace($script:Link, $script:Real) }
            Assert-Linked (Resolve-SwSetupTarget -Path (Join-Names $work $Names))
            @([System.IO.Directory]::GetFileSystemEntries($real)).Count | Should -Be 0
        }

        It 'LA-3 refuses an existing folder below a link' {
            $work = New-Work
            $null = New-Folder (Join-Names $work @('real', 'sweepr'))
            New-Link (Join-Names $work @('link')) (Join-Names $work @('real'))
            Assert-Linked (Resolve-SwSetupTarget -Path (Join-Names $work @('link', 'sweepr')))
            Assert-Linked (Resolve-SwSetupTarget -Path (Join-Names $work @('link', 'sweepr')) -ForRemoval)
        }

        It 'LA-3 refuses a link that is written with a trailing separator' {
            $work = New-Work
            $real = New-Folder (Join-Names $work @('real'))
            New-Link (Join-Names $work @('link')) $real
            Assert-Linked (Resolve-SwSetupTarget -Path ((Join-Names $work @('link')) + $script:Sep))
        }

        It 'LA-3 gives the final spelling of the deepest folder that exists' {
            $work = New-Work
            $script:ShortName = New-Folder (Join-Names $work @('LONGFO~1'))
            $script:LongName = Join-Names $work @('long folder name')
            Mock Resolve-SwSafePath { $Path.Replace($script:ShortName, $script:LongName) }
            $result = Resolve-SwSetupTarget -Path (Join-Names $script:ShortName @('new', 'leaf')) -ForRemoval
            Assert-Allowed $result (Join-Names $script:LongName @('new', 'leaf'))
        }

        It 'LA-3 applies the rules to the final spelling' {
            $work = New-Work
            $script:ShortName = New-Folder (Join-Names $work @('PROGRA~1'))
            $script:LongName = $script:Known['ProgramFiles']
            Mock Resolve-SwSafePath { $Path.Replace($script:ShortName, $script:LongName) }
            Assert-Refused (Resolve-SwSetupTarget -Path (Join-Names $script:ShortName @('x')))
            Assert-Refused (Resolve-SwSetupTarget -Path (Join-Names $script:ShortName @('x')) -ForRemoval)
        }

        It 'LA-3 refuses a path whose final spelling cannot be determined' {
            Mock Resolve-SwSafePath { $null }
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below 'Tools', 'sweepr'))
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below 'Tools', 'sweepr') -ForRemoval)
        }

        It 'LA-3 refuses <Label> as the whole target, for a new installation and for removal' -ForEach @(
            @{ Label = 'one blank'; Codes = @(32) }
            @{ Label = 'three blanks'; Codes = @(32, 32, 32) }
            @{ Label = 'a tab'; Codes = @(9) }
            @{ Label = 'a line feed'; Codes = @(10) }
            @{ Label = 'a no-break space'; Codes = @(160) }
        ) {
            # Windows drops closing blanks, so such a text would name the current location itself.
            $work = New-Work
            Set-Location -LiteralPath $work
            [System.Environment]::CurrentDirectory = $work
            $typed = -join @($Codes | ForEach-Object { [char]$_ })
            Assert-Refused (Resolve-SwSetupTarget -Path $typed)
            Assert-Refused (Resolve-SwSetupTarget -Path $typed -ForRemoval)
        }

        It 'LA-3 refuses <Typed>, a path that names a drive without a folder from its root' -ForEach @(
            @{ Typed = 'D:x' }
            @{ Typed = 'C:sweepr' }
            @{ Typed = 'D:Tools\sweepr' }
        ) {
            Set-Location -LiteralPath (New-Work)
            Assert-Refused (Resolve-SwSetupTarget -Path $Typed)
            Assert-Refused (Resolve-SwSetupTarget -Path $Typed -ForRemoval)
        }

        It 'LA-4 refuses a drive that is mapped to a server, known only from its final spelling' {
            $work = New-Work
            $script:Mapped = New-Folder (Join-Names $work @('mapped'))
            Mock Resolve-SwSafePath { $Path.Replace($script:Mapped, '\\server\share') }
            $target = Join-Names $script:Mapped @('sweepr')
            Assert-Refused (Resolve-SwSetupTarget -Path $target)
            Assert-Refused (Resolve-SwSetupTarget -Path $target -ForRemoval)
        }

        It 'LA-4 applies the name rules to the final spelling: <Label>' -ForEach @(
            @{ Label = 'a semicolon'; Long = 'a;b' }
            @{ Label = 'a percent sign'; Long = '100%' }
            @{ Label = 'brackets'; Long = 'Tools [USB]' }
            @{ Label = 'a closing dot'; Long = 'name.' }
            @{ Label = 'more than 100 characters'; Long = 'llllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllllll' }
        ) {
            $work = New-Work
            $script:ShortName = New-Folder (Join-Names $work @('SHORT~1'))
            # Below the short root, so that only the name itself can be the reason.
            $script:LongName = Get-Below @($Long)
            Mock Resolve-SwSafePath { $Path.Replace($script:ShortName, $script:LongName) }
            $typed = Join-Names $script:ShortName @('s')
            Assert-Refused (Resolve-SwSetupTarget -Path $typed)
            # The name rules only concern a new installation.
            Assert-Allowed (Resolve-SwSetupTarget -Path $typed -ForRemoval) (Join-Names $script:LongName @('s'))
        }

        It 'LA-3 refuses a program folder that is a link itself, also for removal' {
            $work = New-Work
            $real = New-Folder (Join-Names $work @('real'))
            New-Link (Join-Names $work @('sweepr')) $real
            Assert-Linked (Resolve-SwSetupTarget -Path (Join-Names $work @('sweepr')))
            Assert-Linked (Resolve-SwSetupTarget -Path (Join-Names $work @('sweepr')) -ForRemoval)
        }

        It 'LA-4 refuses the folder that a linked <Name> leads to' -ForEach @(
            @{ Name = 'ProgramFiles' }
            @{ Name = 'ProgramData' }
            @{ Name = 'Windows' }
        ) {
            $work = New-Work
            $script:Real = New-Folder (Join-Names $work @('real'))
            $script:Link = Join-Names $work @('link')
            New-Link $script:Link $script:Real
            $script:Known[$Name] = $script:Link
            Mock Resolve-SwSafePath { $Path.Replace($script:Link, $script:Real) }
            Assert-Refused (Resolve-SwSetupTarget -Path (Join-Names $script:Real @('sweepr')))
            Assert-Refused (Resolve-SwSetupTarget -Path (Join-Names $script:Real @('sweepr')) -ForRemoval)
        }

        It 'LA-4 refuses the folder that a linked <Name> leads to as a target above it' -ForEach @(
            @{ Name = 'Desktop' }
            @{ Name = 'Documents' }
            @{ Name = 'RoamingAppData' }
        ) {
            $work = New-Work
            $script:Real = New-Folder (Join-Names $work @('real', 'folder'))
            $script:Link = Join-Names $work @('link')
            New-Link $script:Link $script:Real
            $script:Known[$Name] = $script:Link
            Mock Resolve-SwSafePath { $Path.Replace($script:Link, $script:Real) }
            Assert-Refused (Resolve-SwSetupTarget -Path $script:Real)
            Assert-Refused (Resolve-SwSetupTarget -Path (Join-Names $work @('real')) -ForRemoval)
        }

        It 'LA-9 takes a name of an invisible character and <Dots> for a name that ends with a dot, under <Culture>' -ForEach @(
            @{ Dots = 'a dot'; Text = '.'; Culture = 'en-US' }
            @{ Dots = 'two dots'; Text = '..'; Culture = 'en-US' }
            @{ Dots = 'a dot'; Text = '.'; Culture = 'tr-TR' }
        ) {
            # A soft hyphen is skipped by comparisons that follow a culture, so the name would pass for '.' or '..'.
            $typed = (Get-Below 'Users', 'Example', 'Tools') + $script:Sep + [char]0x00AD + $Text + $script:Sep + 'sweepr'
            $saved = [System.Threading.Thread]::CurrentThread.CurrentCulture
            try {
                [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::new($Culture)
                Assert-Refused (Resolve-SwSetupTarget -Path $typed)
            }
            finally { [System.Threading.Thread]::CurrentThread.CurrentCulture = $saved }
        }

        It 'LA-3 writes a refused path without its control characters' {
            $result = Resolve-SwSetupTarget -Path ((Get-Below 'Tools') + $script:Sep + "a`nb" + [char]27 + 'c')
            Assert-Refused $result
            [string]$result.Problem | Should -Not -Match '[\x00-\x1F\x7F]'
        }
    }

    Context 'folders that cannot be used (LA-4)' {
        It 'LA-4 refuses <Label>' -ForEach $script:Above {
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below $Names))
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below $Names) -ForRemoval)
        }

        It 'LA-4 refuses <Label>' -ForEach $script:Below {
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below $Names))
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below $Names) -ForRemoval)
        }

        It 'LA-4 compares without regard to case and trailing separators' {
            $profileFolder = (Get-Below 'Users', 'Example').ToUpperInvariant() + $script:Sep
            Assert-Refused (Resolve-SwSetupTarget -Path $profileFolder)
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below 'PROGRAM FILES', 'sweepr'))
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below 'users', 'example', 'appdata', 'local', 'SWEEPR'))
        }

        It 'LA-4 allows <Label>' -ForEach $script:Allowed {
            Assert-Allowed (Resolve-SwSetupTarget -Path (Get-Below $Names)) (Get-Below $Names)
        }

        It 'LA-4 allows a name with a letter outside ASCII' {
            $target = Get-Below ('Werkzeuge ' + [char]0x00FC), 's'
            Assert-Allowed (Resolve-SwSetupTarget -Path $target) $target
        }

        It 'LA-4 refuses <Label> in the last name' -ForEach $script:BadNames {
            $target = (Get-Below 'Users', 'Example', 'Tools') + $script:Sep + $Name
            Assert-Refused (Resolve-SwSetupTarget -Path $target)
        }

        It 'LA-4 refuses <Label> in a name in the middle' -ForEach $script:BadNames {
            $target = (Get-Below 'Users', 'Example') + $script:Sep + $Name + $script:Sep + 'sweepr'
            Assert-Refused (Resolve-SwSetupTarget -Path $target)
        }

        It 'LA-4 checks the typed text, so <Label> counts although normalizing removes the name' -ForEach $script:BadNames {
            $target = (Get-Below 'Users', 'Example', 'Tools') + $script:Sep + $Name + $script:Sep + '..' + $script:Sep + 'sweepr'
            Assert-Refused (Resolve-SwSetupTarget -Path $target)
        }

        It 'LA-4 allows the segments . and .. in the typed text' {
            $target = Join-Names (Get-Below 'Users', 'Example') @('.', 'Tools', 'old', '..', 'sweepr')
            Assert-Allowed (Resolve-SwSetupTarget -Path $target) (Get-Below 'Users', 'Example', 'Tools', 'sweepr')
        }

        It 'LA-4 refuses the folder <Name> of the profile itself' -ForEach @(@{ Name = '.config' }, @{ Name = '.cache' }) {
            $folder = Get-Below 'Users', 'Example', $Name
            Assert-Refused (Resolve-SwSetupTarget -Path $folder)
            Assert-Refused (Resolve-SwSetupTarget -Path $folder -ForRemoval)
            Assert-Refused (Resolve-SwSetupTarget -Path ($folder.ToUpperInvariant() + $script:Sep))
        }

        It 'LA-4 allows a path of 100 characters and refuses one of 101' {
            $start = (Get-Below 'len') + $script:Sep
            $fits = $start + ('a' * (100 - $start.Length))
            $fits.Length | Should -Be 100
            Assert-Allowed (Resolve-SwSetupTarget -Path $fits) $fits
            Assert-Allowed (Resolve-SwSetupTarget -Path ($fits + $script:Sep)) $fits
            Assert-Refused (Resolve-SwSetupTarget -Path ($fits + 'a'))
        }

        It 'LA-4 refuses the root of a drive' {
            $root = [System.IO.Path]::GetPathRoot($script:Short)
            Assert-Refused (Resolve-SwSetupTarget -Path $root)
            Assert-Refused (Resolve-SwSetupTarget -Path $root -ForRemoval)
        }

        It 'S-7 never gives the data folder in LocalAppData and leaves its content' {
            $work = New-Work
            $script:Known = New-KnownTable $work
            $data = New-Folder (Join-Names $script:Known['LocalAppData'] @('Sweepr'))
            [System.IO.File]::WriteAllText((Join-Names $data @('state.json')), '{}')
            Assert-Refused (Resolve-SwSetupTarget -Path $data)
            Assert-Refused (Resolve-SwSetupTarget -Path $data -ForRemoval)
            [System.IO.File]::ReadAllText((Join-Names $data @('state.json'))) | Should -BeExactly '{}'
        }

        It 'LA-4 refuses everything while <Name> cannot be determined' -ForEach @(
            @{ Name = 'Profile' }
            @{ Name = 'LocalAppData' }
            @{ Name = 'Windows' }
            @{ Name = 'ProgramFiles' }
            @{ Name = 'ProgramData' }
        ) {
            $script:Known[$Name] = $null
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below 'Tools', 'sweepr'))
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below 'Tools', 'sweepr') -ForRemoval)
            Assert-Refused (Resolve-SwSetupTarget)
        }

        It 'LA-4 skips only the comparison with <Name> while it cannot be determined' -ForEach @(
            @{ Name = 'RoamingAppData'; Own = @('Users', 'Example', 'AppData', 'Roaming') }
            @{ Name = 'Desktop'; Own = @('Users', 'Example', 'Desktop') }
            @{ Name = 'Documents'; Own = @('Users', 'Example', 'Documents') }
        ) {
            $script:Known[$Name] = $null
            $target = Get-Below 'Users', 'Example', 'Tools', 'sweepr'
            Assert-Allowed (Resolve-SwSetupTarget -Path $target) $target
            Assert-Allowed (Resolve-SwSetupTarget -Path $target -ForRemoval) $target
            # Without the comparison the former folder is an ordinary folder; every other one stays refused.
            Assert-Allowed (Resolve-SwSetupTarget -Path (Get-Below $Own)) (Get-Below $Own)
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below 'Users', 'Example'))
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below 'Users', 'Example', 'AppData', 'Local', 'Programs'))
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below 'Program Files', 'sweepr'))
        }

        It 'LA-4 works without a Program Files (x86) folder, as on 32 bit Windows' {
            $script:Known['ProgramFilesX86'] = $null
            Assert-Allowed (Resolve-SwSetupTarget -Path (Get-Below 'Tools', 'sweepr')) (Get-Below 'Tools', 'sweepr')
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below 'Program Files', 'sweepr'))
        }

        It 'LA-4 refuses everything while <Name> is a linked folder' -ForEach @(@{ Name = 'Profile' }, @{ Name = 'LocalAppData' }) {
            $work = New-Work
            $real = New-Folder (Join-Names $work @('real'))
            $link = Join-Names $work @('link')
            New-Link $link $real
            $script:Known[$Name] = $link
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below 'Tools', 'sweepr'))
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below 'Tools', 'sweepr') -ForRemoval)
        }

        It 'LA-4 keeps a session without a split token inside the profile' {
            Mock Get-SwUninstallSessionType { 'ElevatedNoSplit' }
            $inside = Get-Below 'Users', 'Example', 'Tools', 'sweepr'
            Assert-Allowed (Resolve-SwSetupTarget -Path $inside) $inside
            Assert-Allowed (Resolve-SwSetupTarget) (Get-Below 'Users', 'Example', 'AppData', 'Local', 'Programs', 'sweepr-cli')
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below 'Users', 'Example2', 'sweepr'))
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below 'Users', 'Other', 'sweepr'))
            Assert-Refused (Resolve-SwSetupTarget -Path (Get-Below 'Tools', 'sweepr'))
        }
    }

    Context 'for removal (LA-4)' {
        It 'LA-4 accepts <Label> for removal' -ForEach @(
            @{ Label = 'brackets'; Names = @('Tools [USB]', 's') }
            @{ Label = 'a semicolon'; Names = @('a;b', 's') }
            @{ Label = 'a percent sign'; Names = @('100%', 's') }
        ) {
            Assert-Allowed (Resolve-SwSetupTarget -Path (Get-Below $Names) -ForRemoval) (Get-Below $Names)
        }

        It 'LA-4 accepts a long path for removal' {
            $target = Get-Below 'len', ('a' * 120)
            Assert-Allowed (Resolve-SwSetupTarget -Path $target -ForRemoval) $target
        }

        It 'LA-4 accepts a folder outside the profile for removal in a session without a split token' {
            Mock Get-SwUninstallSessionType { 'ElevatedNoSplit' }
            $target = Get-Below 'Tools', 'sweepr'
            Assert-Allowed (Resolve-SwSetupTarget -Path $target -ForRemoval) $target
        }
    }
}

Describe 'Setup target: on Windows' {
    BeforeEach {
        # A session without a split token would refuse every folder outside the profile and hide the other rules.
        Mock Get-SwUninstallSessionType { 'Normal' }
    }

    It 'LA-4 refuses <Path>' -Skip:(-not $script:OnWindows) -ForEach @(
        @{ Path = 'C:\' }
        @{ Path = '\\server\share\sweepr' }
        @{ Path = '\\?\C:\Tools\sweepr' }
        @{ Path = '\\.\C:\Tools\sweepr' }
        @{ Path = 'C:\Users' }
        @{ Path = 'C:\PROGRA~1\sweepr-test' }
        @{ Path = 'C:\Program Files\sweepr-test' }
        @{ Path = 'C:\Tools\a:b' }
        @{ Path = 'C:\Tools\a<b' }
        @{ Path = 'C:\Tools\a>b' }
        @{ Path = 'C:\Tools\a|b' }
    ) {
        Assert-Refused (Resolve-SwSetupTarget -Path $Path)
    }
}
