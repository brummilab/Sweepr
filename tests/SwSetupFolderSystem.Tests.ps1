# Sweepr - tests for the system side of lib\setup\folder.ps1: the folders that Windows names for the user, the session,
# the dry-run variable and versions. The other test files of the module are SwSetupFolder{Target,Kind,Ast}.
#
# Seams used with Mock: Read-SwRegistryKey (a table of keys), Get-SwSetupUserSid, Get-SwUninstallSystemFolder,
# Get-SwSetupKnownFolder (for the system folder only), Get-SwUninstallMachineVariable, Get-SwUninstallSessionType and
# Get-SwInstalledVersion.
#
# Platform notes:
#   - Tests marked with -Skip ask the real Windows and run only there.
#   - Folder texts are compared with one kind of separator, because Join-Path on other hosts writes another one.

BeforeDiscovery {
    $script:OnWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT

    $script:Functions = @(
        @{ Name = 'Get-SwSetupUserSid'; Parameters = @() }
        @{ Name = 'Get-SwSetupKnownFolder'; Parameters = @('Name') }
        @{ Name = 'Resolve-SwSetupTarget'; Parameters = @('Path', 'ForRemoval') }
        @{ Name = 'Get-SwSetupFolderKind'; Parameters = @('Path') }
        @{ Name = 'Get-SwSetupVersion'; Parameters = @('Root') }
        @{ Name = 'Compare-SwSetupVersion'; Parameters = @('Left', 'Right') }
        @{ Name = 'Get-SwSetupSessionProblem'; Parameters = @() }
        @{ Name = 'Test-SwSetupDryRunVariable'; Parameters = @() }
    )
    $script:ShellValues = @(
        @{ Name = 'LocalAppData'; Value = 'Local AppData'; Tail = 'AppData\Local' }
        @{ Name = 'RoamingAppData'; Value = 'AppData'; Tail = 'AppData\Roaming' }
        @{ Name = 'StartMenuPrograms'; Value = 'Programs'; Tail = 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs' }
        @{ Name = 'Desktop'; Value = 'Desktop'; Tail = 'Desktop' }
        @{ Name = 'Documents'; Value = 'Personal'; Tail = 'Documents' }
    )
    $script:Unusable = @(
        @{ Label = 'another variable'; Data = '%FOO%\x'; Kind = 'ExpandString' }
        @{ Label = 'a second variable behind %USERPROFILE%'; Data = '%USERPROFILE%\%FOO%'; Kind = 'ExpandString' }
        @{ Label = '%USERPROFILE% that does not lead the value'; Data = 'D:\x\%USERPROFILE%'; Kind = 'ExpandString' }
        @{ Label = 'an empty text'; Data = ''; Kind = 'String' }
        @{ Label = 'a relative path'; Data = 'relative\folder'; Kind = 'String' }
        @{ Label = 'a number'; Data = 5; Kind = 'DWord' }
    )
    $script:DryRunValues = @(
        @{ Label = 'not set'; Value = $null; Want = $false }
        @{ Label = 'empty'; Value = ''; Want = $false }
        @{ Label = 'blanks'; Value = '   '; Want = $false }
        @{ Label = '0'; Value = '0'; Want = $false }
        @{ Label = '0 with blanks around it'; Value = ' 0 '; Want = $false }
        @{ Label = '1'; Value = '1'; Want = $true }
        @{ Label = '1 with blanks around it'; Value = ' 1 '; Want = $true }
        @{ Label = 'true'; Value = 'true'; Want = $true }
        @{ Label = 'false'; Value = 'false'; Want = $true }
        @{ Label = 'no'; Value = 'no'; Want = $true }
        @{ Label = '00'; Value = '00'; Want = $true }
        @{ Label = 'any other word'; Value = 'vielleicht'; Want = $true }
    )
    $script:GoodVersions = @(
        @{ Label = 'a plain version'; Text = '0.2.0'; Want = '0.2.0' }
        @{ Label = 'a line end'; Text = "0.2.0`r`n"; Want = '0.2.0' }
        @{ Label = 'a suffix'; Text = "0.2.0-beta.1`n"; Want = '0.2.0-beta.1' }
        @{ Label = 'five digits in each number'; Text = '12345.12345.12345'; Want = '12345.12345.12345' }
    )
    $script:BadVersions = @(
        @{ Label = 'empty'; Text = '' }
        @{ Label = 'blank'; Text = "  `r`n" }
        @{ Label = 'a word'; Text = 'latest' }
        @{ Label = 'two numbers'; Text = '1.2' }
        @{ Label = 'four numbers'; Text = '1.2.3.4' }
        @{ Label = 'six digits'; Text = '123456.0.0' }
        @{ Label = 'a leading letter'; Text = 'V0.2.0' }
        @{ Label = 'an empty suffix'; Text = '0.2.0-' }
        @{ Label = 'two lines'; Text = "0.2.0`n0.3.0" }
    )
    $script:Comparisons = @(
        @{ Left = '0.10.0'; Right = '0.9.9'; Want = 1 }
        @{ Left = '0.9.9'; Right = '0.10.0'; Want = -1 }
        @{ Left = '1.0.0'; Right = '1.0.0'; Want = 0 }
        @{ Left = '01.0.0'; Right = '1.0.0'; Want = 0 }
        @{ Left = '2.0.0'; Right = '10.0.0'; Want = -1 }
        @{ Left = '1.2.10'; Right = '1.2.9'; Want = 1 }
        @{ Left = '99999.0.0'; Right = '9.0.0'; Want = 1 }
        @{ Left = '0.2.0-beta.1'; Right = '0.2.0'; Want = -1 }
        @{ Left = '0.2.0'; Right = '0.2.0-beta.1'; Want = 1 }
        @{ Left = '0.2.0-beta.1'; Right = '0.2.0-beta.1'; Want = 0 }
        @{ Left = '0.3.0-beta'; Right = '0.2.0'; Want = 1 }
        @{ Left = '0.2.0-z'; Right = '0.3.0-a'; Want = -1 }
    )
    $script:Incomparable = @(
        @{ Left = '0.2.0-alpha'; Right = '0.2.0-beta' }
        @{ Left = 'unknown'; Right = '0.2.0' }
        @{ Left = '0.2.0'; Right = 'unknown' }
        @{ Left = 'unknown'; Right = 'unknown' }
        @{ Left = ''; Right = '1.0.0' }
        @{ Left = '1.0.0'; Right = 'latest' }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Module = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'folder.ps1')
    if ([System.IO.File]::Exists($script:Module)) { . $script:Module }

    $script:Sid = 'S-1-5-21-1111111111-2222222222-3333333333-1001'
    $script:ProfileKey = 'LocalMachine|SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\' + $script:Sid
    $script:ShellKey = 'CurrentUser|Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
    $script:WindowsKey = 'LocalMachine|SOFTWARE\Microsoft\Windows\CurrentVersion'

    function script:ConvertTo-Plain($Path) {
        if ($null -eq $Path) { return $null }
        return ([string]$Path).Replace('\', '/')
    }

    # The stand-in for Read-SwRegistryKey: a key is a table of values, a text stands for a key that cannot be read.
    function script:Read-Fake([string]$Hive, [string]$Path) {
        if (@('LocalMachine', 'CurrentUser') -cnotcontains $Hive) { throw ('unknown registry hive: ' + $Hive) }
        $key = $script:Reg[$Hive + '|' + $Path]
        if ($null -eq $key) { return $null }
        if ($key -is [string]) { throw [System.UnauthorizedAccessException]::new($key) }
        $values = @(foreach ($name in @($key.Keys)) {
                $entry = $key[$name]
                if ($entry -is [hashtable]) { [pscustomobject]@{ Name = $name; Kind = $entry.Kind; Data = $entry.Data } }
                else { [pscustomobject]@{ Name = $name; Kind = 'ExpandString'; Data = $entry } }
            })
        return [pscustomobject]@{ Values = $values; SubKeyNames = [string[]]@() }
    }

    function script:New-VersionRoot([string]$Text) {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = [System.IO.Directory]::CreateDirectory($root)
        [System.IO.File]::WriteAllText((Join-Path $root 'VERSION'), $Text)
        return $root
    }
}

Describe 'Setup folder: loading' {
    It 'prints nothing and creates nothing when it is dot-sourced, and brings what it needs' {
        [System.IO.File]::Exists($script:Module) | Should -BeTrue
        $empty = Join-Path $TestDrive 'load'
        $null = [System.IO.Directory]::CreateDirectory($empty)
        $code = @"
`$ProgressPreference = 'SilentlyContinue'
Set-Location -LiteralPath '$($empty.Replace("'", "''"))'
. '$($script:Module.Replace("'", "''"))'
'loaded'
foreach (`$name in 'Resolve-SwSetupTarget', 'Test-SwSetupUnlinked', 'Resolve-SwSafePath', 'Get-SwInstalledVersion', 'Get-SwUninstallSessionType', 'Get-SwUninstallMachineVariable', 'Read-SwRegistryKey') {
    if (-not (Get-Command `$name -ErrorAction SilentlyContinue)) { 'missing ' + `$name }
}
"@
        $encoded = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($code))
        $output = @(& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded)
        $output | Should -Be @('loaded')
        @([System.IO.Directory]::GetFileSystemEntries($empty)).Count | Should -Be 0
    }

    It 'declares <Name> with its parameters' -ForEach $script:Functions {
        $command = Get-Command $Name -CommandType Function -ErrorAction Stop
        foreach ($parameter in $Parameters) { $command.Parameters.Keys | Should -Contain $parameter }
    }
}

Describe 'Setup folder: known folders' {
    BeforeEach {
        $script:Reg = @{}
        $script:Reg[$script:ProfileKey] = @{ ProfileImagePath = '%SystemDrive%\Users\Anna' }
        $script:Reg[$script:ShellKey] = @{
            'Local AppData' = '%USERPROFILE%\AppData\Local'
            'AppData'       = '%USERPROFILE%\AppData\Roaming'
            'Programs'      = '%USERPROFILE%\AppData\Roaming\Microsoft\Windows\Start Menu\Programs'
            'Desktop'       = '%USERPROFILE%\Desktop'
            'Personal'      = '%USERPROFILE%\Documents'
        }
        $script:Reg[$script:WindowsKey] = @{
            ProgramFilesDir         = @{ Kind = 'String'; Data = 'C:\Program Files' }
            'ProgramFilesDir (x86)' = @{ Kind = 'String'; Data = 'C:\Program Files (x86)' }
        }
        Mock Read-SwRegistryKey { Read-Fake -Hive $Hive -Path $Path }
        Mock Get-SwSetupUserSid { $script:Sid }
        Mock Get-SwUninstallSystemFolder { 'C:\Windows\System32' }
        # The system folder is a .NET property; both ways of asking for it are replaced.
        $script:RealKnownFolder = (Get-Command Get-SwSetupKnownFolder -CommandType Function).ScriptBlock
        Mock Get-SwSetupKnownFolder {
            if ($Name -eq 'System') { return 'C:\Windows\System32' }
            & $script:RealKnownFolder -Name $Name
        }
    }

    It 'LA-1 reads the profile from ProfileImagePath of the user and replaces a leading %SystemDrive%' {
        ConvertTo-Plain (Get-SwSetupKnownFolder -Name Profile) | Should -BeExactly 'C:/Users/Anna'
    }

    It 'LA-1 takes a ProfileImagePath without a variable as it is' {
        $script:Reg[$script:ProfileKey] = @{ ProfileImagePath = 'E:\Profiles\Anna' }
        ConvertTo-Plain (Get-SwSetupKnownFolder -Name Profile) | Should -BeExactly 'E:/Profiles/Anna'
        ConvertTo-Plain (Get-SwSetupKnownFolder -Name LocalAppData) | Should -BeExactly 'E:/Profiles/Anna/AppData/Local'
    }

    It 'LA-1 reads <Name> from the value <Value> and replaces a leading %USERPROFILE%' -ForEach $script:ShellValues {
        ConvertTo-Plain (Get-SwSetupKnownFolder -Name $Name) | Should -BeExactly (ConvertTo-Plain ('C:\Users\Anna\' + $Tail))
    }

    It 'LA-1 keeps a folder that was moved to another place' {
        $script:Reg[$script:ShellKey]['Personal'] = '\\server\share\Anna'
        ConvertTo-Plain (Get-SwSetupKnownFolder -Name Documents) | Should -BeExactly '//server/share/Anna'
    }

    It 'LA-1 gives nothing for <Label>' -ForEach $script:Unusable {
        $script:Reg[$script:ShellKey]['Local AppData'] = @{ Kind = $Kind; Data = $Data }
        Get-SwSetupKnownFolder -Name LocalAppData | Should -BeNullOrEmpty
    }

    It 'LA-1 gives nothing for a missing value' {
        $script:Reg[$script:ShellKey].Remove('Desktop')
        Get-SwSetupKnownFolder -Name Desktop | Should -BeNullOrEmpty
    }

    It 'LA-1 gives nothing for a missing key' {
        $script:Reg.Remove($script:ShellKey)
        Get-SwSetupKnownFolder -Name Documents | Should -BeNullOrEmpty
    }

    It 'LA-1 gives nothing when the key cannot be read' {
        $script:Reg[$script:ShellKey] = 'access denied'
        Get-SwSetupKnownFolder -Name RoamingAppData | Should -BeNullOrEmpty
    }

    It 'LA-1 gives nothing for the profile and what depends on it when the profile list has no entry' {
        $script:Reg.Remove($script:ProfileKey)
        Get-SwSetupKnownFolder -Name Profile | Should -BeNullOrEmpty
        Get-SwSetupKnownFolder -Name LocalAppData | Should -BeNullOrEmpty
    }

    It 'LA-1 gives nothing when the user cannot be determined' {
        Mock Get-SwSetupUserSid { throw 'no token' }
        Get-SwSetupKnownFolder -Name Profile | Should -BeNullOrEmpty
        Get-SwSetupKnownFolder -Name Desktop | Should -BeNullOrEmpty
    }

    It 'LA-1 gives nothing for a profile path with an unknown variable' {
        $script:Reg[$script:ProfileKey] = @{ ProfileImagePath = '%FOO%\Anna' }
        Get-SwSetupKnownFolder -Name Profile | Should -BeNullOrEmpty
        Get-SwSetupKnownFolder -Name LocalAppData | Should -BeNullOrEmpty
    }

    It 'S-3 ignores the environment variables of the user folders' {
        $saved = @{}
        foreach ($name in 'USERPROFILE', 'LOCALAPPDATA', 'APPDATA', 'SystemDrive') { $saved[$name] = [System.Environment]::GetEnvironmentVariable($name) }
        try {
            foreach ($name in @($saved.Keys)) { [System.Environment]::SetEnvironmentVariable($name, 'D:\Falle') }
            ConvertTo-Plain (Get-SwSetupKnownFolder -Name Profile) | Should -BeExactly 'C:/Users/Anna'
            ConvertTo-Plain (Get-SwSetupKnownFolder -Name LocalAppData) | Should -BeExactly 'C:/Users/Anna/AppData/Local'
            ConvertTo-Plain (Get-SwSetupKnownFolder -Name RoamingAppData) | Should -BeExactly 'C:/Users/Anna/AppData/Roaming'
        }
        finally {
            foreach ($name in @($saved.Keys)) { [System.Environment]::SetEnvironmentVariable($name, $saved[$name]) }
        }
    }

    It 'LA-1 takes the Windows folder as the parent of the system folder' {
        ConvertTo-Plain (Get-SwSetupKnownFolder -Name Windows) | Should -BeExactly 'C:/Windows'
    }

    It 'LA-1 takes <Name> from the value <Value> of the registry, not from the variables of a 32 bit process' -ForEach @(
        @{ Name = 'ProgramFiles'; Value = 'ProgramFilesDir'; Want = 'C:/Program Files' }
        @{ Name = 'ProgramFilesX86'; Value = 'ProgramFilesDir (x86)'; Want = 'C:/Program Files (x86)' }
    ) {
        # A 32 bit process sees the x86 folder in both variables.
        Mock Get-SwUninstallMachineVariable { 'C:\Program Files (x86)' }
        ConvertTo-Plain (Get-SwSetupKnownFolder -Name $Name) | Should -BeExactly $Want
        $script:Reg[$script:WindowsKey][$Value] = @{ Kind = 'String'; Data = 'E:\Moved' }
        ConvertTo-Plain (Get-SwSetupKnownFolder -Name $Name) | Should -BeExactly 'E:/Moved'
    }

    It 'LA-1 gives nothing for <Name> while the registry has no value <Value>' -ForEach @(
        @{ Name = 'ProgramFiles'; Value = 'ProgramFilesDir' }
        @{ Name = 'ProgramFilesX86'; Value = 'ProgramFilesDir (x86)' }
    ) {
        Mock Get-SwUninstallMachineVariable { 'C:\Machine' }
        $script:Reg[$script:WindowsKey].Remove($Value)
        Get-SwSetupKnownFolder -Name $Name | Should -BeNullOrEmpty
    }

    It 'LA-1 gives nothing for a program folder while its registry key cannot be read' {
        Mock Get-SwUninstallMachineVariable { 'C:\Machine' }
        $script:Reg[$script:WindowsKey] = 'access denied'
        Get-SwSetupKnownFolder -Name ProgramFiles | Should -BeNullOrEmpty
        Get-SwSetupKnownFolder -Name ProgramFilesX86 | Should -BeNullOrEmpty
    }

    It 'LA-1 gives nothing for a program folder that is <Label>' -ForEach $script:Unusable {
        Mock Get-SwUninstallMachineVariable { 'C:\Machine' }
        $script:Reg[$script:WindowsKey]['ProgramFilesDir'] = @{ Kind = $Kind; Data = $Data }
        Get-SwSetupKnownFolder -Name ProgramFiles | Should -BeNullOrEmpty
    }

    It 'LA-1 takes ProgramData from the machine variable' {
        Mock Get-SwUninstallMachineVariable { 'C:\Machine\' + $Name }
        ConvertTo-Plain (Get-SwSetupKnownFolder -Name ProgramData) | Should -BeExactly 'C:/Machine/ProgramData'
    }

    It 'LA-1 gives nothing for ProgramData while Windows does not name it' {
        Mock Get-SwUninstallMachineVariable { $null }
        Get-SwSetupKnownFolder -Name ProgramData | Should -BeNullOrEmpty
    }

    It 'LA-9 does not take a registry value whose name only looks like <Value> under <Culture>' -ForEach @(
        @{ Value = 'Desktop'; Name = 'Desktop'; Culture = 'en-US' }
        @{ Value = 'Desktop'; Name = 'Desktop'; Culture = 'tr-TR' }
    ) {
        # A soft hyphen is invisible and is skipped by comparisons that follow a culture.
        $data = $script:Reg[$script:ShellKey][$Value]
        $script:Reg[$script:ShellKey].Remove($Value)
        $script:Reg[$script:ShellKey][$Value.Insert(2, [string][char]0x00AD)] = $data
        $saved = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::new($Culture)
            Get-SwSetupKnownFolder -Name $Name | Should -BeNullOrEmpty
        }
        finally { [System.Threading.Thread]::CurrentThread.CurrentCulture = $saved }
    }

    It 'LA-1 does not ask for the final spelling of a folder on a server' {
        Mock Get-SwUninstallMachineVariable { @{ SystemDrive = 'C:'; SystemRoot = 'C:\Windows'; ProgramFiles = 'C:\Program Files'; ProgramData = 'C:\ProgramData' }[[string]$Name] }
        # The folders of the fake user exist nowhere; whether they are links is not the question here.
        Mock Test-SwSetupUnlinked { $true }
        $script:Resolved = [System.Collections.Generic.List[string]]::new()
        Mock Resolve-SwSafePath { $script:Resolved.Add([string]$Path); $Path }
        $script:Reg[$script:ShellKey]['Personal'] = '\\server\share\Anna'
        $work = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = [System.IO.Directory]::CreateDirectory($work)
        $result = Resolve-SwSetupTarget -Path (Join-Path $work 'sweepr') -ForRemoval
        $result.Problem | Should -BeNullOrEmpty
        @($script:Resolved | Where-Object { $_.StartsWith('\\') }).Count | Should -Be 0
    }
}

Describe 'Setup folder: on Windows' {
    It 'LA-1 names the system and Windows folders of Windows' -Skip:(-not $script:OnWindows) {
        Get-SwSetupKnownFolder -Name System | Should -Be ([System.Environment]::SystemDirectory)
        Get-SwSetupKnownFolder -Name Windows | Should -Be (Split-Path -Parent ([System.Environment]::SystemDirectory))
    }

    It 'LA-1 gives the user identifier of the process token' -Skip:(-not $script:OnWindows) {
        Get-SwSetupUserSid | Should -BeExactly ([System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
    }

    It 'LA-1 names the 64 bit program folders also from a 32 bit PowerShell' -Skip:(-not ($script:OnWindows -and [System.Environment]::Is64BitOperatingSystem)) {
        $exe = [System.IO.Path]::Combine($env:SystemRoot, 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe')
        $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
        try {
            $key = $base.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion')
            $expected = @(('ProgramFiles=' + $key.GetValue('ProgramFilesDir')), ('ProgramFilesX86=' + $key.GetValue('ProgramFilesDir (x86)')))
            $key.Dispose()
        }
        finally { $base.Dispose() }
        $code = @"
`$ProgressPreference = 'SilentlyContinue'
. '$($script:Module.Replace("'", "''"))'
foreach (`$name in 'ProgramFiles', 'ProgramFilesX86') { `$name + '=' + (Get-SwSetupKnownFolder -Name `$name) }
"@
        $encoded = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($code))
        $saved = $env:PSModulePath
        try {
            # The 32 bit host must not load the modules of the host that runs the tests.
            $env:PSModulePath = $null
            $output = @(& $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded)
        }
        finally { $env:PSModulePath = $saved }
        $output | Should -Be $expected
    }

    It 'LA-1 names the same folders in a process whose folder variables were changed' -Skip:(-not $script:OnWindows) {
        $names = [ordered]@{
            Profile = 'UserProfile'; LocalAppData = 'LocalApplicationData'; RoamingAppData = 'ApplicationData'; StartMenuPrograms = 'Programs'
            Desktop = 'DesktopDirectory'; Documents = 'MyDocuments'; System = 'System'; Windows = 'Windows'
            ProgramFiles = 'ProgramFiles'; ProgramFilesX86 = 'ProgramFilesX86'; ProgramData = 'CommonApplicationData'
        }
        # Asked in a new process too: Windows remembers the folders per process, and tests before this one may
        # have asked while the variables were changed.
        $question = @"
`$ProgressPreference = 'SilentlyContinue'
$(@(foreach ($name in $names.Keys) { "'$name=' + [System.Environment]::GetFolderPath('$($names[$name])')" }) -join "`n")
"@
        $question = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($question))
        $expected = @(& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $question)
        $expected.Count | Should -Be $names.Count
        $code = @"
`$ProgressPreference = 'SilentlyContinue'
. '$($script:Module.Replace("'", "''"))'
foreach (`$name in '$($names.Keys -join "','")') { `$name + '=' + (Get-SwSetupKnownFolder -Name `$name) }
"@
        $encoded = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($code))
        $saved = @{}
        foreach ($name in 'USERPROFILE', 'LOCALAPPDATA', 'APPDATA') { $saved[$name] = [System.Environment]::GetEnvironmentVariable($name) }
        try {
            foreach ($name in @($saved.Keys)) { [System.Environment]::SetEnvironmentVariable($name, (Join-Path $TestDrive 'elsewhere')) }
            $output = @(& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded)
        }
        finally {
            foreach ($name in @($saved.Keys)) { [System.Environment]::SetEnvironmentVariable($name, $saved[$name]) }
        }
        $output | Should -Be $expected
    }
}

Describe 'Setup folder: session' {
    It 'LA-2 accepts a <Type> session' -ForEach @(@{ Type = 'Normal' }, @{ Type = 'ElevatedNoSplit' }) {
        Mock Get-SwUninstallSessionType { $Type }
        $problem = Get-SwSetupSessionProblem
        $problem | Should -BeNullOrEmpty
    }

    It 'LA-2 refuses a session elevated through UAC' {
        Mock Get-SwUninstallSessionType { 'ElevatedByUac' }
        Get-SwSetupSessionProblem | Should -BeExactly 'Sweepr is installed per user and does not need administrator rights. Open a normal PowerShell window and run this again. Nothing was changed.'
    }

    It 'LA-2 refuses a session of the type <Type>' -ForEach @(@{ Type = 'Unknown' }, @{ Type = 'SomethingNew' }) {
        Mock Get-SwUninstallSessionType { $Type }
        Get-SwSetupSessionProblem | Should -BeExactly 'Sweepr could not determine whether this session is elevated. Nothing was changed.'
    }
}

Describe 'Setup folder: dry-run variable' {
    BeforeAll {
        $script:SavedDryRun = [System.Environment]::GetEnvironmentVariable('SWEEPR_DRY_RUN')
    }
    AfterAll {
        [System.Environment]::SetEnvironmentVariable('SWEEPR_DRY_RUN', $script:SavedDryRun)
    }

    It 'S-17 reads SWEEPR_DRY_RUN <Label> as <Want>' -ForEach $script:DryRunValues {
        [System.Environment]::SetEnvironmentVariable('SWEEPR_DRY_RUN', $Value)
        $result = Test-SwSetupDryRunVariable
        $result | Should -BeOfType [bool]
        $result | Should -Be $Want
    }
}

Describe 'Setup folder: versions' {
    It 'LA-10 reads <Label>' -ForEach $script:GoodVersions {
        Get-SwSetupVersion -Root (New-VersionRoot $Text) | Should -BeExactly $Want
    }

    It 'LA-10 reads a VERSION file with a byte order mark' {
        $root = New-VersionRoot 'x'
        [System.IO.File]::WriteAllText((Join-Path $root 'VERSION'), "0.4.0`r`n", [System.Text.UTF8Encoding]::new($true))
        Get-SwSetupVersion -Root $root | Should -BeExactly '0.4.0'
    }

    It 'LA-10 gives unknown for <Label>' -ForEach $script:BadVersions {
        Get-SwSetupVersion -Root (New-VersionRoot $Text) | Should -BeExactly 'unknown'
    }

    It 'LA-10 gives unknown for digits outside ASCII' {
        $text = [string][char]0x0661 + '.0.0'
        $root = New-VersionRoot 'x'
        [System.IO.File]::WriteAllText((Join-Path $root 'VERSION'), $text, [System.Text.UTF8Encoding]::new($false))
        Get-SwSetupVersion -Root $root | Should -BeExactly 'unknown'
    }

    It 'LA-10 gives unknown, not the version of the running copy, when VERSION is missing' {
        $root = Join-Path $TestDrive 'no-version'
        $null = [System.IO.Directory]::CreateDirectory($root)
        Get-SwSetupVersion -Root $root | Should -BeExactly 'unknown'
        Get-SwSetupVersion -Root (Join-Path $TestDrive 'not-there') | Should -BeExactly 'unknown'
    }

    It 'LA-10 gives unknown when VERSION cannot be read' {
        $root = Join-Path $TestDrive 'version-folder'
        $null = [System.IO.Directory]::CreateDirectory((Join-Path $root 'VERSION'))
        Get-SwSetupVersion -Root $root | Should -BeExactly 'unknown'
    }

    It 'LA-10 reads the version of a folder with brackets in its name' {
        $root = Join-Path $TestDrive 'v[1]'
        $null = [System.IO.Directory]::CreateDirectory($root)
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($root, 'VERSION'), '3.0.0')
        Get-SwSetupVersion -Root $root | Should -BeExactly '3.0.0'
    }

    It 'LA-10 compares <Left> with <Right> as <Want>' -ForEach $script:Comparisons {
        $result = Compare-SwSetupVersion -Left $Left -Right $Right
        $null -eq $result | Should -BeFalse
        $result | Should -Be $Want
    }

    It 'LA-10 cannot compare "<Left>" with "<Right>"' -ForEach $script:Incomparable {
        $result = Compare-SwSetupVersion -Left $Left -Right $Right
        $null -eq $result | Should -BeTrue
    }
}
