# Sweepr - tests for the part of lib\setup\release.ps1 that looks at this computer: the platform, the
# token, the registry, the kind of the session (read without compiling anything) and the local
# application data folder of the user.
#
# Rule numbers in the test names (LE-, S-) number the rules and the safety invariants of the release
# download.
#
# Platform notes:
#   - Token and registry are replaced by mocks, except in the tests marked [W], which read both and
#     change nothing. Those run on Windows only.
#   - -Hive is named as in Read-SwRegistryKey (LocalMachine, CurrentUser); the mocks also accept the
#     short and the long spelling of the registry.

BeforeDiscovery {
    $script:HostIsWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'

    $admin500 = 'S-1-5-21-1111111111-2222222222-3333333333-500'
    $admin1001 = 'S-1-5-21-1111111111-2222222222-3333333333-1001'
    # EnableLUA and FilterAdministratorToken: $null means that the value does not exist.
    $script:AdminCases = @(
        @{ Lua = 0; Filter = $null; Sid = $admin1001; Expected = 'ElevatedNoSplit' }
        @{ Lua = 0; Filter = 0; Sid = $admin1001; Expected = 'ElevatedNoSplit' }
        @{ Lua = 0; Filter = 1; Sid = $admin1001; Expected = 'ElevatedNoSplit' }
        @{ Lua = 0; Filter = $null; Sid = $admin500; Expected = 'ElevatedNoSplit' }
        @{ Lua = 0; Filter = 0; Sid = $admin500; Expected = 'ElevatedNoSplit' }
        @{ Lua = 0; Filter = 1; Sid = $admin500; Expected = 'ElevatedNoSplit' }
        @{ Lua = 1; Filter = $null; Sid = $admin1001; Expected = 'ElevatedByUac' }
        @{ Lua = 1; Filter = 0; Sid = $admin1001; Expected = 'ElevatedByUac' }
        @{ Lua = 1; Filter = 1; Sid = $admin1001; Expected = 'ElevatedByUac' }
        @{ Lua = 1; Filter = $null; Sid = $admin500; Expected = 'ElevatedNoSplit' }
        @{ Lua = 1; Filter = 0; Sid = $admin500; Expected = 'ElevatedNoSplit' }
        @{ Lua = 1; Filter = 1; Sid = $admin500; Expected = 'ElevatedByUac' }
        @{ Lua = $null; Filter = $null; Sid = $admin1001; Expected = 'ElevatedByUac' }
        @{ Lua = $null; Filter = 0; Sid = $admin1001; Expected = 'ElevatedByUac' }
        @{ Lua = $null; Filter = 1; Sid = $admin1001; Expected = 'ElevatedByUac' }
        @{ Lua = $null; Filter = $null; Sid = $admin500; Expected = 'ElevatedNoSplit' }
        @{ Lua = $null; Filter = 0; Sid = $admin500; Expected = 'ElevatedNoSplit' }
        @{ Lua = $null; Filter = 1; Sid = $admin500; Expected = 'ElevatedByUac' }
        # Ends in the digits 500, but is not the built-in administrator.
        @{ Lua = 1; Filter = 0; Sid = 'S-1-5-21-1111111111-2222222222-3333333333-1500'; Expected = 'ElevatedByUac' }
        @{ Lua = 1; Filter = 0; Sid = 'S-1-5-21-500-2222222222-3333333333-1001'; Expected = 'ElevatedByUac' }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'release.ps1'))

    $script:Sid = 'S-1-5-21-1111111111-2222222222-3333333333-1001'
    $script:PolicyPath = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
    $script:ProfileListPath = 'SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList'
    $script:ShellFoldersPath = 'Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'

    function script:Get-HiveName([string]$Hive) {
        if ($Hive -match '^(LocalMachine|HKLM:?|HKEY_LOCAL_MACHINE)$') { return 'LocalMachine' }
        if ($Hive -match '^(CurrentUser|HKCU:?|HKEY_CURRENT_USER)$') { return 'CurrentUser' }
        'other:' + $Hive
    }
    function script:Get-RegistryId([string]$Hive, [string]$Path, [string]$Name) {
        ((Get-HiveName $Hive) + '|' + $Path.Trim('\') + '|' + $Name).ToLowerInvariant()
    }
}

Describe 'the seams of the session' {
    It 'LE-1 Test-SwReleaseWindows tells whether this is Windows' {
        $result = Test-SwReleaseWindows
        $result | Should -BeOfType [bool]
        $result | Should -Be ([System.IO.Path]::DirectorySeparatorChar -eq '\')
    }

    It 'LE-1 [W] Get-SwReleaseToken gives the SID and the administrator role of this process' -Skip:(-not $script:HostIsWindows) {
        $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
        $token = Get-SwReleaseToken
        $token.Sid | Should -BeOfType [string]
        $token.Sid | Should -BeExactly $identity.User.Value
        $token.IsAdministrator | Should -BeOfType [bool]
        $token.IsAdministrator | Should -Be $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    }

    It 'LE-1 [W] Read-SwReleaseRegistry reads a value without expanding variables' -Skip:(-not $script:HostIsWindows) {
        $value = Read-SwReleaseRegistry -Hive 'LocalMachine' -Path 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment' -Name 'TEMP'
        $value | Should -Match '%'
    }

    It 'LE-1 [W] Read-SwReleaseRegistry gives nothing for a missing value and a missing key' -Skip:(-not $script:HostIsWindows) {
        Read-SwReleaseRegistry -Hive 'LocalMachine' -Path 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment' -Name 'SweeprNoSuchValue' | Should -BeNullOrEmpty
        Read-SwReleaseRegistry -Hive 'CurrentUser' -Path 'Software\SweeprTest-NoSuchKey' -Name 'x' | Should -BeNullOrEmpty
    }

    It 'LE-1 [W] Read-SwReleaseRegistry reads HKLM in the 64-bit view' -Skip:(-not $script:HostIsWindows) {
        $path = 'SOFTWARE\Microsoft\Windows\CurrentVersion'
        $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
        try { $expected = [string]$base.OpenSubKey($path).GetValue('ProgramFilesDir') }
        finally { $base.Dispose() }
        Read-SwReleaseRegistry -Hive 'LocalMachine' -Path $path -Name 'ProgramFilesDir' | Should -BeExactly $expected
    }

    It 'LE-1 Read-SwReleaseRegistry asks for the 64-bit view' {
        (Get-Command Read-SwReleaseRegistry -CommandType Function).Definition | Should -Match 'Registry64'
    }

    It 'LE-1 Read-SwReleaseRegistry and Get-SwReleaseToken throw where there is no registry and no token' -Skip:($script:HostIsWindows) {
        $null = Get-Command Read-SwReleaseRegistry, Get-SwReleaseToken -CommandType Function -ErrorAction Stop
        { Read-SwReleaseRegistry -Hive 'LocalMachine' -Path $script:PolicyPath -Name 'EnableLUA' } | Should -Throw
        { Get-SwReleaseToken } | Should -Throw
    }
}

Describe 'Get-SwReleaseSession' {
    BeforeEach {
        $script:Reg = @{}
        $script:Token = [pscustomobject]@{ IsAdministrator = $true; Sid = $script:Sid }
        $script:Broken = @()
        Mock Get-SwReleaseToken { $script:Token }
        Mock Read-SwReleaseRegistry {
            if ($script:Broken -contains $Name) { throw 'Requested registry access is not allowed.' }
            $id = Get-RegistryId ([string]$Hive) $Path $Name
            if ($script:Reg.ContainsKey($id)) { return $script:Reg[$id] }
        }
        function script:Set-Policy([string]$Name, $Value) {
            if ($null -ne $Value) { $script:Reg[(Get-RegistryId 'LocalMachine' $script:PolicyPath $Name)] = $Value }
        }
    }

    It 'LE-2 gives <Expected> for an administrator with EnableLUA <Lua>, FilterAdministratorToken <Filter> and <Sid>' -ForEach $script:AdminCases {
        $script:Token = [pscustomobject]@{ IsAdministrator = $true; Sid = $Sid }
        Set-Policy 'EnableLUA' $Lua
        Set-Policy 'FilterAdministratorToken' $Filter
        Get-SwReleaseSession | Should -BeExactly $Expected
    }

    It 'LE-2 gives Normal without the administrator role, whatever the policy says (<Lua>, <Sid>)' -ForEach @(
        @{ Lua = 0; Sid = 'S-1-5-21-1-2-3-1001' }
        @{ Lua = 1; Sid = 'S-1-5-21-1-2-3-1001' }
        @{ Lua = 1; Sid = 'S-1-5-21-1-2-3-500' }
    ) {
        $script:Token = [pscustomobject]@{ IsAdministrator = $false; Sid = $Sid }
        Set-Policy 'EnableLUA' $Lua
        Get-SwReleaseSession | Should -BeExactly 'Normal'
    }

    It 'LE-2 gives Normal without the administrator role even when the policy cannot be read' {
        $script:Token = [pscustomobject]@{ IsAdministrator = $false; Sid = $script:Sid }
        $script:Broken = @('EnableLUA', 'FilterAdministratorToken')
        Get-SwReleaseSession | Should -BeExactly 'Normal'
    }

    It 'LE-2 gives Unknown when the token cannot be read' {
        Mock Get-SwReleaseToken { throw 'Access is denied.' }
        Get-SwReleaseSession | Should -BeExactly 'Unknown'
    }

    It 'LE-2 gives Unknown when EnableLUA cannot be read' {
        $script:Broken = @('EnableLUA')
        Get-SwReleaseSession | Should -BeExactly 'Unknown'
    }

    It 'LE-2 gives Unknown when FilterAdministratorToken of the built-in administrator cannot be read' {
        $script:Token = [pscustomobject]@{ IsAdministrator = $true; Sid = 'S-1-5-21-1-2-3-500' }
        Set-Policy 'EnableLUA' 1
        $script:Broken = @('FilterAdministratorToken')
        Get-SwReleaseSession | Should -BeExactly 'Unknown'
    }

    It 'LE-2 reads the policy of the machine' {
        Set-Policy 'EnableLUA' 0
        $null = Get-SwReleaseSession
        Should -Invoke Read-SwReleaseRegistry -Times 1 -ParameterFilter {
            (Get-HiveName ([string]$Hive)) -eq 'LocalMachine' -and $Path.Trim('\') -eq $script:PolicyPath -and $Name -eq 'EnableLUA'
        }
    }

    It 'LE-2 [W] gives a known session type on this computer' -Skip:(-not $script:HostIsWindows) {
        $inner = [System.Management.Automation.PowerShell]::Create()
        try {
            $file = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'release.ps1')
            $null = $inner.AddScript('param($File) . $File; Get-SwReleaseSession').AddArgument($file)
            $result = @($inner.Invoke())
        }
        finally { $inner.Dispose() }
        $result.Count | Should -Be 1
        $result[0] | Should -BeIn @('Normal', 'ElevatedByUac', 'ElevatedNoSplit')
    }

    It 'LE-2 [W] is at least as strict as the session check of the commands' -Skip:(-not $script:HostIsWindows) {
        $inner = [System.Management.Automation.PowerShell]::Create()
        try {
            $release = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'release.ps1')
            $inventory = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'inventory.ps1')
            $null = $inner.AddScript('param($A, $B) . $A; . $B; Get-SwReleaseSession; Get-SwUninstallSessionType').AddArgument($release).AddArgument($inventory)
            $result = @($inner.Invoke())
        }
        finally { $inner.Dispose() }
        $result.Count | Should -Be 2
        $allowed = switch ($result[1]) {
            'Normal' { @('Normal', 'ElevatedNoSplit', 'ElevatedByUac', 'Unknown') }
            'ElevatedNoSplit' { @('ElevatedNoSplit', 'ElevatedByUac', 'Unknown') }
            default { @('ElevatedByUac', 'Unknown') }
        }
        $result[0] | Should -BeIn $allowed
    }
}

Describe 'Get-SwReleaseLocalFolder' {
    BeforeEach {
        $script:Reg = @{}
        $script:RegistryBroken = $false
        $script:UserHome = [System.IO.Path]::Combine($TestDrive, 'Users', 'Example')
        Mock Get-SwReleaseToken { [pscustomobject]@{ IsAdministrator = $false; Sid = $script:Sid } }
        Mock Read-SwReleaseRegistry {
            if ($script:RegistryBroken) { throw 'Requested registry access is not allowed.' }
            $id = Get-RegistryId ([string]$Hive) $Path $Name
            if ($script:Reg.ContainsKey($id)) { return $script:Reg[$id] }
        }
        function script:Set-ProfilePath([string]$Value) {
            $script:Reg[(Get-RegistryId 'LocalMachine' ($script:ProfileListPath + '\' + $script:Sid) 'ProfileImagePath')] = $Value
        }
        function script:Set-LocalAppData([string]$Value) {
            $script:Reg[(Get-RegistryId 'CurrentUser' $script:ShellFoldersPath 'Local AppData')] = $Value
        }
    }

    It 'LE-1 puts the profile of the user for a leading %USERPROFILE%' {
        Set-ProfilePath $script:UserHome
        Set-LocalAppData '%USERPROFILE%\AppData\Local'
        Get-SwReleaseLocalFolder | Should -BeExactly ($script:UserHome + '\AppData\Local')
    }

    It 'LE-1 takes a folder without a variable as it is' {
        Set-ProfilePath $script:UserHome
        $folder = [System.IO.Path]::Combine($TestDrive, 'elsewhere', 'Local')
        Set-LocalAppData $folder
        Get-SwReleaseLocalFolder | Should -BeExactly $folder
    }

    It 'LE-1 gives nothing for <Label>' -ForEach @(
        @{ Label = 'another variable'; Value = '%FOO%\x' }
        @{ Label = 'a variable that does not lead the value'; Value = 'x\%USERPROFILE%\Local' }
        @{ Label = 'a second variable behind the profile'; Value = '%USERPROFILE%\%APPDATA%' }
        @{ Label = 'an empty value'; Value = '' }
    ) {
        Set-ProfilePath $script:UserHome
        Set-LocalAppData $Value
        Get-SwReleaseLocalFolder | Should -BeNullOrEmpty
    }

    It 'LE-1 gives nothing when the value does not exist' {
        Set-ProfilePath $script:UserHome
        Get-SwReleaseLocalFolder | Should -BeNullOrEmpty
    }

    It 'LE-1 gives nothing when the profile is needed and not registered' {
        Set-LocalAppData '%USERPROFILE%\AppData\Local'
        Get-SwReleaseLocalFolder | Should -BeNullOrEmpty
    }

    It 'LE-1 gives nothing when the registry cannot be read' {
        $script:RegistryBroken = $true
        Get-SwReleaseLocalFolder | Should -BeNullOrEmpty
    }

    It 'LE-1 gives nothing when the token cannot be read and the profile is needed' {
        Set-ProfilePath $script:UserHome
        Set-LocalAppData '%USERPROFILE%\AppData\Local'
        Mock Get-SwReleaseToken { throw 'Access is denied.' }
        Get-SwReleaseLocalFolder | Should -BeNullOrEmpty
    }

    It 'S-3 does not follow USERPROFILE or LOCALAPPDATA of the process' {
        Set-ProfilePath $script:UserHome
        Set-LocalAppData '%USERPROFILE%\AppData\Local'
        $saved = @{ USERPROFILE = $env:USERPROFILE; LOCALAPPDATA = $env:LOCALAPPDATA }
        try {
            $env:USERPROFILE = [System.IO.Path]::Combine($TestDrive, 'trap')
            $env:LOCALAPPDATA = [System.IO.Path]::Combine($TestDrive, 'trap', 'Local')
            $result = Get-SwReleaseLocalFolder
        }
        finally {
            $env:USERPROFILE = $saved.USERPROFILE
            $env:LOCALAPPDATA = $saved.LOCALAPPDATA
        }
        $result | Should -BeExactly ($script:UserHome + '\AppData\Local')
    }

    It 'LE-1 [W] puts the drive of Windows for a leading %SystemDrive% of the profile' -Skip:(-not $script:HostIsWindows) {
        Set-ProfilePath '%SystemDrive%\Users\Example'
        Set-LocalAppData '%USERPROFILE%\AppData\Local'
        $drive = [System.IO.Path]::GetPathRoot([System.Environment]::SystemDirectory).TrimEnd('\')
        Get-SwReleaseLocalFolder | Should -BeExactly ($drive + '\Users\Example\AppData\Local')
    }
}

Describe 'Get-SwReleaseLocalFolder and Get-SwSetupKnownFolder' {
    BeforeAll {
        . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'folder.ps1'))
    }
    BeforeEach {
        $script:UserHome = [System.IO.Path]::Combine($TestDrive, 'Users', 'Example')
        $script:ProfileValue = $script:UserHome
        $script:LocalValue = $null
        Mock Get-SwReleaseToken { [pscustomobject]@{ IsAdministrator = $false; Sid = $script:Sid } }
        Mock Get-SwSetupUserSid { $script:Sid }
        Mock Read-SwReleaseRegistry {
            if ($Name -eq 'ProfileImagePath') { return $script:ProfileValue }
            if ($Name -eq 'Local AppData') { return $script:LocalValue }
        }
        Mock Read-SwRegistryKey {
            $values = @()
            if ($Path.Trim('\') -eq ($script:ProfileListPath + '\' + $script:Sid)) {
                $values = @([pscustomobject]@{ Name = 'ProfileImagePath'; Kind = 'ExpandString'; Data = $script:ProfileValue })
            }
            elseif ($Path.Trim('\') -eq $script:ShellFoldersPath -and $null -ne $script:LocalValue) {
                $values = @([pscustomobject]@{ Name = 'Local AppData'; Kind = 'ExpandString'; Data = $script:LocalValue })
            }
            else { return $null }
            [pscustomobject]@{ Values = $values; SubKeyNames = [string[]]@() }
        }
    }

    It 'LE-1 give the same for the registry value "<Value>"' -ForEach @(
        @{ Value = '%USERPROFILE%\AppData\Local' }
        @{ Value = '%FOO%\x' }
        @{ Value = 'x\%USERPROFILE%' }
        @{ Value = $null }
    ) {
        $script:LocalValue = $Value
        $release = Get-SwReleaseLocalFolder
        $setup = Get-SwSetupKnownFolder -Name LocalAppData
        [string]$release | Should -BeExactly ([string]$setup)
    }
}
