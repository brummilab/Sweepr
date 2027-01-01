# Sweepr - tests for Split-SwUninstallCommand in lib\uninstall\inventory.ps1: the variables of machine entries
# (-Machine and Get-SwUninstallMachineVariable) and an unquoted command with two possible programs. The product code of a
# machine entry in lib\uninstall\removal.ps1 follows the same rule and is tested here too.
#
# Seams used with Mock: Get-SwUninstallMachineVariable, Get-SwUninstallSystemFolder, Test-SwUninstallFixedDrive and
# Read-SwRegistryKey.
#
# Platform notes:
#   - No test needs real Windows. Paths are built below TestDrive with the separator of the host.
#   - The environment variables a test sets are put back after it.

BeforeDiscovery {
    $script:MachineNames = @('SystemRoot', 'windir', 'SystemDrive', 'ProgramFiles', 'ProgramFiles(x86)', 'ProgramW6432', 'CommonProgramFiles',
        'CommonProgramFiles(x86)', 'ProgramData')
    $script:UserNames = @('LOCALAPPDATA', 'USERPROFILE', 'APPDATA', 'TEMP')
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'inventory.ps1'))
    $script:Separator = [string][System.IO.Path]::DirectorySeparatorChar
    $script:Counter = 0
    $script:Saved = @{}

    function script:New-TestFile([string]$Path) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, 'MZ')
        $Path
    }
    function script:Set-TestVariable([string]$Name, $Value) {
        if (-not $script:Saved.ContainsKey($Name)) { $script:Saved[$Name] = [System.Environment]::GetEnvironmentVariable($Name) }
        if ($null -eq $Value) { $Value = [NullString]::Value }
        [System.Environment]::SetEnvironmentVariable($Name, $Value)
    }
    function script:Restore-TestVariables {
        foreach ($name in @($script:Saved.Keys)) {
            $value = $script:Saved[$name]
            if ($null -eq $value) { $value = [NullString]::Value }
            [System.Environment]::SetEnvironmentVariable($name, $value)
        }
        $script:Saved = @{}
    }
    # The command with the program un.exe below a variable.
    function script:Get-VariableCommand([string]$Name) { '"%' + $Name + '%' + $script:Separator + 'un.exe" /S' }
}

Describe 'Uninstall inventory: command split' {
    BeforeEach {
        $script:Counter++
        $script:Work = Join-Path $TestDrive ('c' + $script:Counter)
        $script:MachineFolder = Join-Path $script:Work 'machine'
        $script:ForeignFolder = Join-Path $script:Work 'foreign'
        $script:Program = New-TestFile (Join-Path $script:MachineFolder 'un.exe')
        $script:Foreign = New-TestFile (Join-Path $script:ForeignFolder 'un.exe')
        $script:Machine = @{}
        Mock Get-SwUninstallMachineVariable { $script:Machine[$Name] }
        Mock Get-SwUninstallSystemFolder { Join-Path (Join-Path $script:Work 'win') 'System32' }
        Mock Test-SwUninstallFixedDrive { $true }
    }
    AfterEach { Restore-TestVariables }

    Context 'variables of machine entries (UB-1a)' {
        It 'UB-1a takes %<_>% from the machine value, not from the process environment' -ForEach $script:MachineNames {
            $script:Machine[$_] = $script:MachineFolder
            Set-TestVariable $_ $script:ForeignFolder
            $result = Split-SwUninstallCommand -Command (Get-VariableCommand $_) -Machine
            $result.FilePath | Should -BeExactly $script:Program
            $result.Arguments | Should -BeExactly '/S'
        }

        It 'UB-1a reads the variable name <_> without case' -ForEach @('WINDIR', 'programdata', 'PROGRAMFILES(X86)') {
            $script:Machine[$_] = $script:MachineFolder
            (Split-SwUninstallCommand -Command (Get-VariableCommand $_) -Machine).FilePath | Should -BeExactly $script:Program
        }

        It 'UB-1a takes an unquoted command with a machine variable and a space' {
            $tool = New-TestFile (Join-Path (Join-Path $script:MachineFolder 'My App') 'un.exe')
            $script:Machine['ProgramFiles'] = $script:MachineFolder
            $command = '%ProgramFiles%' + $script:Separator + 'My App' + $script:Separator + 'un.exe /x'
            $result = Split-SwUninstallCommand -Command $command -Machine
            $result.FilePath | Should -BeExactly $tool
            $result.Arguments | Should -BeExactly '/x'
        }

        It 'UB-1a gives nothing when only the folder of the process environment holds the file' {
            $script:Machine['windir'] = Join-Path $script:Work 'empty'
            Set-TestVariable 'windir' $script:ForeignFolder
            Split-SwUninstallCommand -Command (Get-VariableCommand 'windir') -Machine | Should -BeNullOrEmpty
        }

        It 'UB-1a gives nothing when the machine value is missing' {
            Set-TestVariable 'windir' $script:ForeignFolder
            Split-SwUninstallCommand -Command (Get-VariableCommand 'windir') -Machine | Should -BeNullOrEmpty
        }

        It 'UB-1a gives nothing for the user variable %<_>% in the program' -ForEach $script:UserNames {
            Set-TestVariable $_ $script:ForeignFolder
            Split-SwUninstallCommand -Command (Get-VariableCommand $_) -Machine | Should -BeNullOrEmpty
        }

        It 'UB-1a expands the user variable %<_>% without -Machine' -ForEach $script:UserNames {
            Set-TestVariable $_ $script:ForeignFolder
            (Split-SwUninstallCommand -Command (Get-VariableCommand $_)).FilePath | Should -BeExactly $script:Foreign
        }

        It 'UB-1a takes windir from the process environment without -Machine' {
            $script:Machine['windir'] = $script:MachineFolder
            Set-TestVariable 'windir' $script:ForeignFolder
            (Split-SwUninstallCommand -Command (Get-VariableCommand 'windir')).FilePath | Should -BeExactly $script:Foreign
        }

        It 'UB-1a gives nothing for a name without a value in the program, even when a folder has that name' {
            Set-TestVariable 'SWTEST_UNSET' $null
            $literal = New-TestFile (Join-Path (Join-Path $script:Work '%SWTEST_UNSET%') 'un.exe')
            Split-SwUninstallCommand -Command ('"' + $literal + '" /S') -Machine | Should -BeNullOrEmpty
        }

        It 'UB-1a expands a machine variable in the arguments from the machine value' {
            $script:Machine['ProgramData'] = $script:MachineFolder
            Set-TestVariable 'ProgramData' $script:ForeignFolder
            $result = Split-SwUninstallCommand -Command ('"' + $script:Program + '" /log "%ProgramData%"') -Machine
            $result.Arguments | Should -BeExactly ('/log "' + $script:MachineFolder + '"')
        }

        It 'UB-1a gives nothing when the arguments hold %<_>%, which the process environment would expand' -ForEach @('LOCALAPPDATA', 'SWTEST_DIR') {
            Set-TestVariable $_ $script:ForeignFolder
            Split-SwUninstallCommand -Command ('"' + $script:Program + '" /log "%' + $_ + '%"') -Machine | Should -BeNullOrEmpty
        }

        It 'UB-1a keeps a name in the arguments that nothing would expand' {
            Set-TestVariable 'SWTEST_UNSET' $null
            $result = Split-SwUninstallCommand -Command ('"' + $script:Program + '" /name %SWTEST_UNSET%') -Machine
            $result.FilePath | Should -BeExactly $script:Program
            $result.Arguments | Should -BeExactly '/name %SWTEST_UNSET%'
        }
    }
}

Describe 'Uninstall inventory: command split without quotes (UB-1)' {
    BeforeEach {
        Mock Test-SwUninstallFixedDrive { $true }
        $script:Work = Join-Path $TestDrive 'two-programs'
    }

    It 'UB-1 gives nothing when a program and a longer path behind a space in its name are both files' {
        # The shorter reading has an accepted extension, so only the rule of exactly one file stops it.
        $short = New-TestFile (Join-Path $script:Work 'My.exe')
        $long = New-TestFile (Join-Path (Join-Path $script:Work 'My.exe App') 'un.exe')
        [System.IO.File]::Exists($short) | Should -BeTrue
        Split-SwUninstallCommand -Command ($long + ' /x') | Should -BeNullOrEmpty
    }
}

# The real seam, so this block mocks nothing.
Describe 'Uninstall inventory: machine values (UB-1a)' {
    BeforeEach { $script:Foreign = Join-Path $TestDrive 'foreign-value' }
    AfterEach { Restore-TestVariables }

    It 'UB-1a never gives the value of %<_>% from the process environment' -ForEach $script:MachineNames {
        Set-TestVariable $_ $script:Foreign
        Get-SwUninstallMachineVariable -Name $_ | Should -Not -Be $script:Foreign
    }

    It 'UB-1a has no machine value for <_>' -ForEach @('LOCALAPPDATA', 'USERPROFILE', 'APPDATA', 'TEMP', 'SWTEST_DIR') {
        Set-TestVariable $_ $script:Foreign
        Get-SwUninstallMachineVariable -Name $_ | Should -BeNullOrEmpty
    }
}

# The registered value stands in for the registry of the host.
Describe 'Uninstall inventory: the ProgramData folder of the machine' {
    BeforeEach {
        $script:Data = '%SystemDrive%\ProgramData'
        $script:Kind = 'ExpandString'
        Mock Get-SwUninstallSystemFolder { 'E:\Windows\System32' }
        Mock Read-SwRegistryKey { [pscustomobject]@{ Values = @([pscustomobject]@{ Name = 'ProgramData'; Kind = $script:Kind; Data = $script:Data }); SubKeyNames = @() } }
        Set-TestVariable 'SystemDrive' 'X:'
        Set-TestVariable 'ProgramData' 'X:\foreign'
    }
    AfterEach { Restore-TestVariables }

    It 'writes the drive of Windows for a leading %SystemDrive% in <Data>' -ForEach @(
        @{ Data = '%SystemDrive%\ProgramData' }
        @{ Data = '%systemdrive%\ProgramData' }
    ) {
        $script:Data = $Data
        Get-SwUninstallMachineVariable -Name 'ProgramData' | Should -BeExactly 'E:\ProgramData'
    }

    It 'takes a fixed path as it is registered, as <Kind>' -ForEach @(@{ Kind = 'String' }, @{ Kind = 'ExpandString' }) {
        $script:Kind = $Kind
        $script:Data = 'D:\ProgramData'
        Get-SwUninstallMachineVariable -Name 'ProgramData' | Should -BeExactly 'D:\ProgramData'
    }

    It 'reads the profile list of the machine' {
        [void](Get-SwUninstallMachineVariable -Name 'ProgramData')
        Should -Invoke Read-SwRegistryKey -Times 1 -Exactly -ParameterFilter {
            $Hive -ceq 'LocalMachine' -and $Path -eq 'SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList'
        }
    }

    It 'has no value when the key does not exist' {
        Mock Read-SwRegistryKey { $null }
        Get-SwUninstallMachineVariable -Name 'ProgramData' | Should -BeNullOrEmpty
    }

    It 'has no value when the key has no such value' {
        Mock Read-SwRegistryKey { [pscustomobject]@{ Values = @(); SubKeyNames = @() } }
        Get-SwUninstallMachineVariable -Name 'ProgramData' | Should -BeNullOrEmpty
    }

    It 'has no value when the key cannot be read' {
        Mock Read-SwRegistryKey { throw 'access denied' }
        Get-SwUninstallMachineVariable -Name 'ProgramData' | Should -BeNullOrEmpty
    }

    It 'has no value for <Data>' -ForEach @(
        @{ Data = '%SWTEST_DIR%\ProgramData' }
        @{ Data = '%ProgramData%' }
        @{ Data = '%SystemDrive%\%SWTEST_DIR%' }
        @{ Data = 'D:\%SystemDrive%\ProgramData' }
        @{ Data = '%SystemDrive%ProgramData' }
        @{ Data = 'ProgramData' }
        @{ Data = '\\server\share\ProgramData' }
        @{ Data = '' }
    ) {
        Set-TestVariable 'SWTEST_DIR' 'D:\foreign'
        $script:Data = $Data
        Get-SwUninstallMachineVariable -Name 'ProgramData' | Should -BeNullOrEmpty
    }

    It 'has no value when the registered value is no text but <Kind>' -ForEach @(
        @{ Kind = 'MultiString'; Data = @('D:\ProgramData') }
        @{ Kind = 'Binary'; Data = [byte[]](68, 58, 92) }
        @{ Kind = 'DWord'; Data = 1 }
    ) {
        $script:Kind = $Kind
        $script:Data = $Data
        Get-SwUninstallMachineVariable -Name 'ProgramData' | Should -BeNullOrEmpty
    }
}

Describe 'Uninstall removal: product code of a machine entry (UB-3, UB-1a)' {
    BeforeAll { . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'removal.ps1')) }
    BeforeEach {
        $script:System = Join-Path $TestDrive 'msi-system'
        [void](New-TestFile (Join-Path $script:System 'msiexec.exe'))
        $script:Code = '{11111111-2222-3333-4444-555555555ABC}'
        Mock Get-SwUninstallMachineVariable { }
        Mock Get-SwUninstallSystemFolder { $script:System }
        Mock Test-SwUninstallFixedDrive { $true }
        function script:New-MsiProgram([string]$Hive, [string]$Command) {
            [pscustomobject]@{ Name = 'Contoso Msi'; Version = '1.0'; Publisher = 'Contoso'; Source = 'Registry'; KeyName = 'Contoso Msi'
                RegistryKey = $Hive + '\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Contoso Msi'
                UninstallString = $Command; QuietUninstallString = $null; WindowsInstaller = $true }
        }
    }
    AfterEach { Restore-TestVariables }

    It 'UB-3 UB-1a never takes the product code of a machine entry from the process environment: <Command>' -ForEach @(
        @{ Command = 'MsiExec.exe /X%SWTEST_CODE%'; Variable = 'SWTEST_CODE'; Format = '{0}' }
        @{ Command = 'MsiExec.exe %SWTEST_ARGS%'; Variable = 'SWTEST_ARGS'; Format = '/X{0}' }
        @{ Command = 'MsiExec.exe /X%windir%'; Variable = 'windir'; Format = '{0}' }
    ) {
        Set-TestVariable $Variable ($Format -f $script:Code)
        $program = New-MsiProgram 'HKEY_LOCAL_MACHINE' $Command
        Get-SwUninstallMsiCode -Program $program | Should -BeNullOrEmpty
        $launch = Get-SwUninstallLaunch -Program $program
        # No launch at all is fine; one that removes the product the variable names is not.
        if ($null -ne $launch) {
            $launch.Kind | Should -Not -Be 'msi'
            $launch.Arguments | Should -Not -BeLike ('*' + $script:Code + '*')
        }
    }

    It 'UB-3 takes the product code of a user entry from the process environment as before' {
        Set-TestVariable 'SWTEST_CODE' $script:Code
        $program = New-MsiProgram 'HKEY_CURRENT_USER' 'MsiExec.exe /X%SWTEST_CODE%'
        Get-SwUninstallMsiCode -Program $program | Should -BeExactly $script:Code
        (Get-SwUninstallLaunch -Program $program).Kind | Should -BeExactly 'msi'
    }
}
