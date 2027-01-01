# Sweepr - tests for the session side of lib\uninstall\inventory.ps1: the session type and what can be selected, the
# programs Sweepr runs from, the proof that a program owns its folder and the small queries of the system.
#
# Seams used with Mock: Get-SwUninstallTokenInfo, Get-SwUninstallHostPaths, Get-SwUninstallProcessTable, Get-CimInstance,
# Read-SwRegistryKey, Get-AppxPackage, Get-SwUninstallSystemFolder. No token or process of the machine is asked for.
#
# Platform notes:
#   - Tests that expect the answer of a host without the Windows queries are skipped on Windows.

BeforeDiscovery {
    $script:OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $script:TokenRows = @(
        @{ Type = 2; Admin = $true; Want = 'ElevatedByUac' }
        @{ Type = 2; Admin = $false; Want = 'ElevatedByUac' }
        @{ Type = 3; Admin = $false; Want = 'Normal' }
        @{ Type = 3; Admin = $true; Want = 'Normal' }
        @{ Type = 1; Admin = $false; Want = 'Normal' }
        @{ Type = 1; Admin = $true; Want = 'ElevatedNoSplit' }
        @{ Type = 0; Admin = $false; Want = 'Unknown' }
        @{ Type = 4; Admin = $true; Want = 'Unknown' }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'inventory.ps1'))
    $script:OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $script:OwnExe = (Get-Process -Id $PID).Path
    $script:WorkCounter = 0

    function script:Get-AppxPackage {
        [CmdletBinding()] param([Parameter(Position = 0)][string]$Name, [string]$Publisher, [switch]$AllUsers, [string]$User, $PackageTypeFilter, $Volume)
    }
    function script:Get-AppxPackageManifest {
        [CmdletBinding()] param([Parameter(Mandatory = $true, Position = 0)][string]$Package, [string]$User)
    }
    function script:Get-CimInstance {
        [CmdletBinding()] param([Parameter(Position = 0)][string]$ClassName, [string]$Namespace, [string]$Filter, [string]$Query, [string[]]$Property, [int]$OperationTimeoutSec)
    }

    $script:RootPath = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    function script:New-Work {
        $script:WorkCounter++
        $path = Join-Path $TestDrive ('w' + $script:WorkCounter)
        [void][System.IO.Directory]::CreateDirectory($path)
        $path
    }
    function script:New-File([string]$Path) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, 'x')
        $Path
    }
    function script:Add-App([string]$KeyName, [hashtable]$Extra = @{}, [string]$Hive = 'LocalMachine') {
        $values = [ordered]@{ DisplayName = $KeyName; UninstallString = ('C:\' + $KeyName + '\unins.exe'); EstimatedSize = 100 }
        foreach ($name in $Extra.Keys) { $values[$name] = $Extra[$name] }
        $script:Entries[$Hive + '|' + $KeyName] = $values
    }
    function script:Read-Fake([string]$Hive, [string]$Path) {
        if ($Path -eq $script:RootPath) {
            $names = @($script:Entries.Keys | Where-Object { $_.StartsWith($Hive + '|') } | ForEach-Object { $_.Split('|')[1] })
            return [pscustomobject]@{ Values = @(); SubKeyNames = [string[]]$names }
        }
        if (-not $Path.StartsWith($script:RootPath + '\')) { return $null }
        $values = $script:Entries[$Hive + '|' + $Path.Substring($script:RootPath.Length + 1)]
        if ($null -eq $values) { return $null }
        $list = @()
        foreach ($name in $values.Keys) {
            $kind = 'String'
            if ($values[$name] -is [int]) { $kind = 'DWord' }
            $list += [pscustomobject]@{ Name = $name; Kind = $kind; Data = $values[$name] }
        }
        [pscustomobject]@{ Values = $list; SubKeyNames = [string[]]@() }
    }
    function script:Get-Inventory { Get-SwUninstallInventory -NoCacheWrite }
    function script:Get-Names($Inventory) { @($Inventory.Programs | ForEach-Object { $_.Name }) }
    function script:New-Row([int]$Id, [int]$Parent, [datetime]$Created, [string]$Name, [string]$Exe) {
        [pscustomobject]@{ ProcessId = $Id; ParentProcessId = $Parent; CreationDate = $Created; Name = $Name; ExecutablePath = $Exe }
    }
}

Describe 'Uninstall inventory: session' {
    BeforeEach {
        $script:Entries = [ordered]@{}
        $script:HostPaths = @()
        $script:SystemFolder = Join-Path (Join-Path $TestDrive 'Windows') 'System32'
        $script:Config = @{ ConfigPath = (Join-Path $TestDrive 'config'); CachePath = (Join-Path $TestDrive 'cache'); WhitelistFile = '' }
        Mock Read-SwRegistryKey { Read-Fake -Hive $Hive -Path $Path }
        Mock Get-AppxPackage { }
        Mock Get-AppxPackageManifest { throw 'no manifest' }
        Mock Get-SwUninstallSystemFolder { $script:SystemFolder }
        Mock Measure-SwUninstallFolder { [pscustomobject]@{ Complete = $false; Bytes = [long]0 } }
    }

    Context 'session type (UA-20)' {
        BeforeEach { Mock Get-SwUninstallHostPaths { } }

        It 'UA-20 gives <Want> for elevation type <Type> with administrator <Admin>' -ForEach $script:TokenRows {
            Mock Get-SwUninstallTokenInfo { [pscustomobject]@{ ElevationType = $Type; IsAdministrator = $Admin } }
            Get-SwUninstallSessionType | Should -BeExactly $Want
        }

        It 'UA-20 gives Unknown and does not throw when the token cannot be read' {
            Mock Get-SwUninstallTokenInfo { throw 'no token' }
            Get-SwUninstallSessionType | Should -BeExactly 'Unknown'
        }

        It 'UA-20 sets which programs can be selected for <Want> (type <Type>, administrator <Admin>)' -ForEach $script:TokenRows {
            Mock Get-SwUninstallTokenInfo { [pscustomobject]@{ ElevationType = $Type; IsAdministrator = $Admin } }
            Add-App 'Machine'
            Add-App 'User' -Hive 'CurrentUser'
            Mock Get-AppxPackage {
                [pscustomobject]@{ Name = 'Contoso.Store'; PackageFullName = 'Contoso.Store_1_x64__a'; Version = '1'; Publisher = 'CN=C'; InstallLocation = $null
                    IsFramework = $false; IsResourcePackage = $false; IsBundle = $false; SignatureKind = 'Store'; NonRemovable = $false }
            }
            $inventory = Get-Inventory
            $inventory.SessionType | Should -BeExactly $Want
            $byName = @{}
            foreach ($program in $inventory.Programs) { $byName[$program.Name] = $program.Selectable }
            $byName['Machine'] | Should -BeTrue
            $byName['Contoso.Store'] | Should -BeTrue
            $byName['User'] | Should -Be ($Want -eq 'Normal' -or $Want -eq 'ElevatedNoSplit')
        }

        It 'UA-20 does not select HKCU programs when the token cannot be read' {
            Mock Get-SwUninstallTokenInfo { throw 'no token' }
            Add-App 'User' -Hive 'CurrentUser'
            $inventory = Get-Inventory
            $inventory.SessionType | Should -BeExactly 'Unknown'
            @($inventory.Programs)[0].Selectable | Should -BeFalse
        }
    }

    Context 'own environment (UA-21)' {
        BeforeEach {
            Mock Get-SwUninstallTokenInfo { [pscustomobject]@{ ElevationType = 3; IsAdministrator = $false } }
            Mock Get-SwUninstallHostPaths { $script:HostPaths }
            # TestDrive lies in the user profile on Windows, so the folder class comes from the seam: Blocked in the
            # Windows folder of the test, Candidate elsewhere.
            Mock Test-SwUninstallFolderName {
                if ($Path.StartsWith((Join-Path $TestDrive 'Windows'), [System.StringComparison]::OrdinalIgnoreCase)) { 'Blocked' } else { 'Candidate' }
            }
            $script:Shell = Join-Path (New-Work) 'Shell'
        }

        It 'UA-21 does not offer and counts a program whose install folder holds a host path' {
            $script:HostPaths = @((Join-Path $script:Shell 'pwsh.exe'))
            Add-App 'Shell' @{ InstallLocation = $script:Shell }
            Add-App 'Other'
            $inventory = Get-Inventory
            Get-Names $inventory | Should -Be @('Other')
            $inventory.ProtectedCount | Should -Be 1
        }

        It 'UA-21 does not offer a program that has a host path in a folder below' {
            $script:HostPaths = @((Join-Path (Join-Path (Join-Path $script:Shell 'a') 'b') 'pwsh.exe'))
            Add-App 'Shell' @{ InstallLocation = $script:Shell }
            (Get-Inventory).ProtectedCount | Should -Be 1
        }

        It 'UA-21 does not offer a program whose icon folder holds a host path' {
            $script:HostPaths = @((Join-Path $script:Shell 'pwsh.exe'))
            Add-App 'Shell' @{ DisplayIcon = ((Join-Path $script:Shell 'shell.exe') + ',0') }
            $inventory = Get-Inventory
            @($inventory.Programs).Count | Should -Be 0
            $inventory.ProtectedCount | Should -Be 1
        }

        Context 'typed and final spelling' {
            BeforeEach {
                $script:Alias = Join-Path (New-Work) 'SHELL~1'
                foreach ($folder in $script:Shell, $script:Alias) {
                    [void](New-File (Join-Path $folder 'pwsh.exe'))
                    [void](New-File (Join-Path $folder 'shell.exe'))
                }
                $script:Final = @{ $script:Alias = $script:Shell }
                foreach ($name in 'pwsh.exe', 'shell.exe') { $script:Final[(Join-Path $script:Alias $name)] = Join-Path $script:Shell $name }
                Mock Resolve-SwSafePath { if ($script:Final.ContainsKey($Path)) { $script:Final[$Path] } else { $Path } }
            }

            It 'UA-21 does not offer a program whose install folder is a second spelling of the host folder' {
                $script:HostPaths = @((Join-Path $script:Shell 'pwsh.exe'))
                Add-App 'Shell' @{ InstallLocation = $script:Alias }
                $inventory = Get-Inventory
                @($inventory.Programs).Count | Should -Be 0
                $inventory.ProtectedCount | Should -Be 1
            }

            It 'UA-21 does not offer a program whose install folder holds a host path typed in a second spelling' {
                $script:HostPaths = @((Join-Path $script:Alias 'pwsh.exe'))
                Add-App 'Shell' @{ InstallLocation = $script:Shell }
                (Get-Inventory).ProtectedCount | Should -Be 1
            }

            It 'UA-21 does not offer a program whose icon folder is a second spelling of the host folder' {
                $script:HostPaths = @((Join-Path $script:Shell 'pwsh.exe'))
                Add-App 'Shell' @{ DisplayIcon = ((Join-Path $script:Alias 'shell.exe') + ',0') }
                (Get-Inventory).ProtectedCount | Should -Be 1
            }

            It 'UA-21 reads a quoted DisplayIcon' {
                $script:HostPaths = @((Join-Path $script:Shell 'pwsh.exe'))
                Add-App 'Shell' @{ DisplayIcon = ('"' + (Join-Path $script:Shell 'shell.exe') + '",0') }
                (Get-Inventory).ProtectedCount | Should -Be 1
            }

            It 'UA-21 still compares the typed spelling when nothing can be resolved' {
                Mock Resolve-SwSafePath { }
                $script:HostPaths = @((Join-Path $script:Shell 'pwsh.exe'))
                Add-App 'Shell' @{ InstallLocation = $script:Shell }
                Add-App 'Other' @{ InstallLocation = (New-Work) }
                $inventory = Get-Inventory
                Get-Names $inventory | Should -Be @('Other')
                $inventory.ProtectedCount | Should -Be 1
            }
        }

        Context 'variables in the icon of an entry (UB-1a)' {
            BeforeEach {
                $script:SavedWindir = $env:windir
                $script:SavedLocal = $env:LOCALAPPDATA
                $script:Machine = @{ windir = (Join-Path (New-Work) 'machine') }
                Mock Get-SwUninstallMachineVariable { $script:Machine[$Name] }
                $script:HostPaths = @((Join-Path $script:Shell 'pwsh.exe'))
                $script:IconTail = [System.IO.Path]::DirectorySeparatorChar + 'shell.exe,0'
            }
            AfterEach {
                $env:windir = $script:SavedWindir
                $env:LOCALAPPDATA = $script:SavedLocal
            }

            It 'UB-1a UA-21 offers a machine entry whose icon reaches the host folder only over %<_>%' -ForEach @('LOCALAPPDATA', 'windir') {
                [System.Environment]::SetEnvironmentVariable($_, $script:Shell)
                Add-App 'Shell' @{ DisplayIcon = '%' + $_ + '%' + $script:IconTail }
                $inventory = Get-Inventory
                Get-Names $inventory | Should -Be @('Shell')
                $inventory.ProtectedCount | Should -Be 0
            }

            It 'UB-1a UA-21 does not offer a machine entry whose icon reaches the host folder over a machine value' {
                $env:windir = Join-Path $TestDrive 'elsewhere'
                $script:Machine['windir'] = $script:Shell
                Add-App 'Shell' @{ DisplayIcon = '%windir%' + $script:IconTail }
                $inventory = Get-Inventory
                @($inventory.Programs).Count | Should -Be 0
                $inventory.ProtectedCount | Should -Be 1
            }

            It 'UB-1a UA-21 does not offer a user entry whose icon reaches the host folder over a user variable' {
                $env:LOCALAPPDATA = $script:Shell
                Add-App 'Shell' @{ DisplayIcon = '%LOCALAPPDATA%' + $script:IconTail } -Hive 'CurrentUser'
                $inventory = Get-Inventory
                @($inventory.Programs).Count | Should -Be 0
                $inventory.ProtectedCount | Should -Be 1
            }
        }

        It 'UA-21 compares whole path segments' {
            $script:HostPaths = @((Join-Path ($script:Shell + '2') 'pwsh.exe'))
            Add-App 'Shell' @{ InstallLocation = $script:Shell }
            Get-Names (Get-Inventory) | Should -Be @('Shell')
        }

        It 'UA-21 keeps a program whose icon lies in the system folder although PowerShell lies below it' {
            $script:HostPaths = @((Join-Path (Join-Path (Join-Path $script:SystemFolder 'WindowsPowerShell') 'v1.0') 'powershell.exe'))
            Add-App 'Icon' @{ DisplayIcon = ((Join-Path $script:SystemFolder 'shell32.dll') + ',5') }
            $inventory = Get-Inventory
            Get-Names $inventory | Should -Be @('Icon')
            $inventory.ProtectedCount | Should -Be 0
        }

        It 'UA-21 keeps a program whose install folder is the Windows folder although a host path lies below it' {
            $script:HostPaths = @((Join-Path $script:SystemFolder 'powershell.exe'))
            Add-App 'Odd' @{ InstallLocation = $script:SystemFolder }
            Get-Names (Get-Inventory) | Should -Be @('Odd')
        }
    }

    Context 'install folder of a machine entry (UB-1a)' {
        BeforeEach {
            $script:SavedValues = @{}
            foreach ($name in 'windir', 'ProgramFiles', 'LOCALAPPDATA', 'SWTEST_DIR') { $script:SavedValues[$name] = [System.Environment]::GetEnvironmentVariable($name) }
            $work = New-Work
            $script:MachineBase = Join-Path $work 'machine'
            $script:ForeignBase = Join-Path $work 'foreign'
            $script:MachineApp = Join-Path $script:MachineBase 'App'
            $script:ForeignApp = Join-Path $script:ForeignBase 'App'
            foreach ($folder in $script:MachineApp, $script:ForeignApp) {
                [void](New-File (Join-Path $folder 'unins.exe'))
                [void](New-File (Join-Path $folder 'log.txt'))
            }
            $script:Machine = @{}
            $script:Separator = [string][System.IO.Path]::DirectorySeparatorChar
            Mock Get-SwUninstallMachineVariable { $script:Machine[$Name] }
            Mock Get-SwUninstallTokenInfo { [pscustomobject]@{ ElevationType = 3; IsAdministrator = $false } }
            Mock Get-SwUninstallHostPaths { $script:HostPaths }
            Mock Test-SwUninstallFolderName { 'Candidate' }
            function script:Get-App { @((Get-Inventory).Programs)[0] }
        }
        AfterEach {
            foreach ($name in $script:SavedValues.Keys) {
                $value = $script:SavedValues[$name]
                if ($null -eq $value) { $value = [NullString]::Value }
                [System.Environment]::SetEnvironmentVariable($name, $value)
            }
        }

        It 'UB-1a takes the install folder of a machine entry with %<_>% from the machine value' -ForEach @('windir', 'ProgramFiles') {
            [System.Environment]::SetEnvironmentVariable($_, $script:ForeignBase)
            $script:Machine[$_] = $script:MachineBase
            Add-App 'App' @{ InstallLocation = '%' + $_ + '%' + $script:Separator + 'App' }
            (Get-App).InstallLocation | Should -BeExactly $script:MachineApp
        }

        It 'UB-1a gives a machine entry no install folder over %<_>%' -ForEach @('LOCALAPPDATA', 'SWTEST_DIR') {
            [System.Environment]::SetEnvironmentVariable($_, $script:ForeignBase)
            Add-App 'App' @{ InstallLocation = '%' + $_ + '%' + $script:Separator + 'App'; UninstallString = '"' + (Join-Path $script:ForeignApp 'unins.exe') + '"' }
            $program = Get-App
            $program.InstallLocation | Should -BeNullOrEmpty
            $program.OwnsFolder | Should -BeFalse
        }

        It 'UB-1a gives a machine entry no install folder when the machine value is missing' {
            $env:windir = $script:ForeignBase
            Add-App 'App' @{ InstallLocation = '%windir%' + $script:Separator + 'App' }
            (Get-App).InstallLocation | Should -BeNullOrEmpty
        }

        It 'UB-1a takes the install folder of a user entry from the process environment' {
            $env:LOCALAPPDATA = $script:ForeignBase
            Add-App 'App' @{ InstallLocation = '%LOCALAPPDATA%' + $script:Separator + 'App' } -Hive 'CurrentUser'
            (Get-App).InstallLocation | Should -BeExactly $script:ForeignApp
        }

        It 'UB-1a UA-23 proves the machine folder although the user redirects its variable' {
            $env:ProgramFiles = $script:ForeignBase
            $script:Machine['ProgramFiles'] = $script:MachineBase
            $folder = '%ProgramFiles%' + $script:Separator + 'App'
            Add-App 'App' @{ InstallLocation = $folder; UninstallString = '"' + $folder + $script:Separator + 'unins.exe"' }
            $program = Get-App
            $program.InstallLocation | Should -BeExactly $script:MachineApp
            $program.OwnsFolder | Should -BeTrue
        }

        It 'UB-1a UA-21 offers a machine entry whose install folder reaches the host folder only over the process environment' {
            $env:windir = $script:ForeignBase
            $script:Machine['windir'] = $script:MachineBase
            $script:HostPaths = @((Join-Path $script:ForeignApp 'pwsh.exe'))
            Add-App 'App' @{ InstallLocation = '%windir%' + $script:Separator + 'App' }
            $inventory = Get-Inventory
            Get-Names $inventory | Should -Be @('App')
            $inventory.ProtectedCount | Should -Be 0
        }

        It 'UB-1a UA-21 does not offer a machine entry whose install folder from the machine value holds a host path' {
            $env:windir = $script:ForeignBase
            $script:Machine['windir'] = $script:MachineBase
            $script:HostPaths = @((Join-Path $script:MachineApp 'pwsh.exe'))
            Add-App 'App' @{ InstallLocation = '%windir%' + $script:Separator + 'App' }
            $inventory = Get-Inventory
            @($inventory.Programs).Count | Should -Be 0
            $inventory.ProtectedCount | Should -Be 1
        }

        It 'UB-1a the folder report judges the machine folder of a machine entry, not the redirected one' {
            $env:ProgramFiles = $script:ForeignBase
            $script:Machine['ProgramFiles'] = $script:MachineBase
            Add-App 'App' @{ InstallLocation = '%ProgramFiles%' + $script:Separator + 'App' }
            $program = Get-App
            Mock Get-SwUninstallEntryState { 'Gone' }
            Mock Get-SwUninstallOwnership { [pscustomobject]@{ Complete = $true; HasUnknownLocation = $false; Entries = @() } }
            Mock Get-SwUninstallProcessTable { [pscustomobject]@{ ProcessId = 1; ParentProcessId = 0; CreationDate = [datetime]::Now; Name = 'idle.exe'; ExecutablePath = 'C:\Windows\idle.exe' } }
            Mock Test-SwUninstallFixedDrive { $true }
            $outcome = [pscustomobject]@{ Program = $program; Result = [pscustomobject]@{ Result = 'Removed'; RestartNeeded = $false; StopReason = $null } }
            $rows = @(Get-SwUninstallFolderReport -Outcomes @($outcome))
            $rows.Count | Should -Be 1
            $rows[0].Path | Should -BeExactly $script:MachineApp
        }
    }

    Context 'host paths (UA-21)' {
        It 'UA-21 contains the program folder of Sweepr and the program files of the own process and its parents' {
            $now = [datetime]::Now
            $script:Table = @(
                (New-Row $PID 900001 $now 'pwsh' $script:OwnExe)
                (New-Row 900001 900002 $now.AddMinutes(-1) 'shell.exe' 'C:\Tools\Shell\shell.exe')
                (New-Row 900002 0 $now.AddMinutes(-2) 'terminal.exe' 'C:\Tools\Terminal\terminal.exe')
                (New-Row 900003 0 $now.AddMinutes(-2) 'other.exe' 'C:\Tools\Other\other.exe')
            )
            Mock Get-SwUninstallProcessTable { $script:Table }
            $paths = @(Get-SwUninstallHostPaths | ForEach-Object { $_.TrimEnd('\', '/') })
            $paths | Should -Contain $script:RepoRoot
            $paths | Should -Contain $script:OwnExe
            $paths | Should -Contain 'C:\Tools\Shell\shell.exe'
            $paths | Should -Contain 'C:\Tools\Terminal\terminal.exe'
            $paths | Should -Not -Contain 'C:\Tools\Other\other.exe'
        }

        It 'UA-21 keeps the program folder of Sweepr and the own program file when the process table fails' {
            Mock Get-SwUninstallProcessTable { $null }
            $paths = @(Get-SwUninstallHostPaths | ForEach-Object { $_.TrimEnd('\', '/') })
            $paths | Should -Contain $script:RepoRoot
            $paths | Should -Contain $script:OwnExe
        }

        It 'UA-21 gives no process table when the query fails' {
            Mock Get-CimInstance { throw 'query failed' }
            Mock Invoke-SwCimQuery { throw 'query failed' }
            $null -eq (Get-SwUninstallProcessTable) | Should -BeTrue
        }
    }

    Context 'ownership of the folder (UA-23)' {
        BeforeEach {
            Mock Get-SwUninstallTokenInfo { [pscustomobject]@{ ElevationType = 3; IsAdministrator = $false } }
            Mock Get-SwUninstallHostPaths { }
            Mock Test-SwUninstallFolderName { 'Candidate' }
            $script:Base = New-Work
            $script:Folder = Join-Path $script:Base 'App'
            $script:Inside = New-File (Join-Path (Join-Path $script:Folder 'bin') 'unins.exe')
            $script:Outside = New-File (Join-Path (Join-Path $script:Base 'App2') 'unins.exe')
            function script:Get-Owns([hashtable]$Values) {
                $merged = @{ InstallLocation = $script:Folder; UninstallString = 'C:\Nothing\here.exe' }
                foreach ($name in $Values.Keys) { $merged[$name] = $Values[$name] }
                Add-App 'App' $merged
                @((Get-Inventory).Programs)[0].OwnsFolder
            }
        }

        It 'UA-23 is true when <Value> names an existing file in the folder' -ForEach @(
            @{ Value = 'UninstallString' }, @{ Value = 'QuietUninstallString' }
        ) {
            $values = @{}
            $values[$Value] = '"' + $script:Inside + '" /S'
            Get-Owns $values | Should -BeTrue
        }

        It 'UA-23 is true when DisplayIcon with an index names an existing file in the folder' {
            Get-Owns @{ DisplayIcon = $script:Inside + ',0' } | Should -BeTrue
        }

        It 'UA-23 is true when DisplayIcon is <Label>' -ForEach @(
            @{ Label = 'a quoted path'; Format = '"{0}"' }
            @{ Label = 'a quoted path with index 0'; Format = '"{0}",0' }
            @{ Label = 'a quoted path with index 12'; Format = '"{0}",12' }
        ) {
            Get-Owns @{ DisplayIcon = $Format -f $script:Inside } | Should -BeTrue
        }

        It 'UA-23 is false when a quoted DisplayIcon names a file outside the folder' {
            Get-Owns @{ DisplayIcon = '"{0}",0' -f $script:Outside } | Should -BeFalse
        }

        It 'UA-23 is true when a member of the merged group names a file in the folder' {
            Add-App 'Member' @{ DisplayName = 'App'; InstallLocation = $script:Folder; DisplayIcon = $script:Inside; EstimatedSize = 0 }
            Get-Owns @{ DisplayName = 'App' } | Should -BeTrue
        }

        It 'UA-23 is false when the named file does not exist' {
            Get-Owns @{ UninstallString = '"' + (Join-Path $script:Folder 'gone.exe') + '"' } | Should -BeFalse
        }

        It 'UA-23 is false when the named file lies outside the folder' {
            Get-Owns @{ UninstallString = '"' + $script:Outside + '"'; DisplayIcon = $script:Outside } | Should -BeFalse
        }

        It 'UA-23 never counts msiexec' {
            $msi = New-File (Join-Path $script:Folder 'msiexec.exe')
            Get-Owns @{ UninstallString = '"' + $msi + '" /x{11111111-2222-3333-4444-555555555555}' } | Should -BeFalse
        }

        Context 'variables in the commands of machine entries (UB-1a)' {
            BeforeEach {
                $script:SavedWindir = $env:windir
                $script:SavedLocal = $env:LOCALAPPDATA
                $script:Machine = @{}
                Mock Get-SwUninstallMachineVariable { $script:Machine[$Name] }
                $script:Tail = [System.IO.Path]::DirectorySeparatorChar + 'bin' + [System.IO.Path]::DirectorySeparatorChar + 'unins.exe'
            }
            AfterEach {
                $env:windir = $script:SavedWindir
                $env:LOCALAPPDATA = $script:SavedLocal
            }

            It 'UB-1a UA-23 does not use the process environment for the <_> of a machine entry' -ForEach @('UninstallString', 'QuietUninstallString') {
                $env:windir = $script:Folder
                $script:Machine['windir'] = Join-Path $script:Base 'machine'
                Get-Owns @{ $_ = '"%windir%' + $script:Tail + '" /S' } | Should -BeFalse
            }

            It 'UB-1a UA-23 expands the machine value in a command of a machine entry' {
                $env:windir = Join-Path $script:Base 'elsewhere'
                $script:Machine['windir'] = $script:Folder
                Get-Owns @{ UninstallString = '"%windir%' + $script:Tail + '" /S' } | Should -BeTrue
            }

            It 'UB-1a UA-23 does not expand a user variable in a command of a machine entry' {
                $env:LOCALAPPDATA = $script:Folder
                Get-Owns @{ UninstallString = '"%LOCALAPPDATA%' + $script:Tail + '"' } | Should -BeFalse
            }

            It 'UB-1a UA-23 takes no proof from a DisplayIcon of a machine entry with %<_>%' -ForEach @('LOCALAPPDATA', 'windir') {
                # The user can set both: the icon would then name any folder.
                [System.Environment]::SetEnvironmentVariable($_, $script:Folder)
                $script:Machine['windir'] = Join-Path $script:Base 'machine'
                Get-Owns @{ DisplayIcon = '%' + $_ + '%' + $script:Tail + ',0' } | Should -BeFalse
            }

            It 'UB-1a UA-23 takes the proof from a DisplayIcon of a machine entry with a machine value, <Label>' -ForEach @(
                @{ Label = 'bare with an index'; Format = '{0},0' }
                @{ Label = 'quoted with an index'; Format = '"{0}",0' }
            ) {
                $env:windir = Join-Path $script:Base 'elsewhere'
                $script:Machine['windir'] = $script:Folder
                Get-Owns @{ DisplayIcon = $Format -f ('%windir%' + $script:Tail) } | Should -BeTrue
            }

            It 'UB-1a UA-23 expands %ProgramFiles% in a DisplayIcon of a machine entry from the machine value' {
                $saved = $env:ProgramFiles
                try {
                    $env:ProgramFiles = Join-Path $script:Base 'elsewhere'
                    $script:Machine['ProgramFiles'] = $script:Folder
                    Get-Owns @{ DisplayIcon = '%ProgramFiles%' + $script:Tail } | Should -BeTrue
                }
                finally {
                    if ($null -eq $saved) { $saved = [NullString]::Value }
                    [System.Environment]::SetEnvironmentVariable('ProgramFiles', $saved)
                }
            }

            It 'UB-1a UA-23 expands a user variable in a DisplayIcon of a user entry' {
                $env:LOCALAPPDATA = $script:Folder
                Add-App 'App' @{ InstallLocation = $script:Folder; DisplayIcon = '%LOCALAPPDATA%' + $script:Tail + ',0' } -Hive 'CurrentUser'
                @((Get-Inventory).Programs)[0].OwnsFolder | Should -BeTrue
            }

            It 'UB-1a UA-23 expands a user variable in a command of a user entry' {
                $env:LOCALAPPDATA = $script:Folder
                Add-App 'App' @{ InstallLocation = $script:Folder; UninstallString = '"%LOCALAPPDATA%' + $script:Tail + '"' } -Hive 'CurrentUser'
                @((Get-Inventory).Programs)[0].OwnsFolder | Should -BeTrue
            }
        }

        It 'UA-23 is false without an install folder' {
            Add-App 'App' @{ UninstallString = '"' + $script:Inside + '"' }
            @((Get-Inventory).Programs)[0].OwnsFolder | Should -BeFalse
        }
    }

    Context 'small queries' {
        It 'UA-20 gives the system directory of the process as the system folder' {
            # The mock of this Describe is bypassed by calling the function as it is defined.
            $definition = (Get-Item -LiteralPath function:Get-SwUninstallSystemFolder).ScriptBlock
            [string](& $definition) | Should -BeExactly ([string][System.Environment]::SystemDirectory)
        }

        It 'UB-2 counts every path as on a fixed drive on a host without drive types' -Skip:$script:OnWindows {
            Test-SwUninstallFixedDrive -Path $TestDrive | Should -BeTrue
        }

        It 'UB-20 lists the user folders, also Downloads and the OneDrive folders' {
            $names = 'USERPROFILE', 'OneDrive', 'OneDriveConsumer', 'OneDriveCommercial'
            $saved = @{}
            foreach ($name in $names) { $saved[$name] = [System.Environment]::GetEnvironmentVariable($name) }
            try {
                $profileRoot = New-Work
                $env:USERPROFILE = $profileRoot
                $env:OneDrive = Join-Path $profileRoot 'OneDrive'
                $env:OneDriveConsumer = Join-Path $profileRoot 'OneDrive - Personal'
                $env:OneDriveCommercial = Join-Path $profileRoot 'OneDrive - Contoso'
                $folders = @(Get-SwUninstallUserFolders)
                $folders | Should -Contain (Join-Path $profileRoot 'Downloads')
                $folders | Should -Contain $env:OneDrive
                $folders | Should -Contain $env:OneDriveConsumer
                $folders | Should -Contain $env:OneDriveCommercial
                foreach ($special in 'MyDocuments', 'DesktopDirectory', 'MyPictures', 'MyMusic', 'MyVideos') {
                    $value = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]$special)
                    if ($value) { $folders | Should -Contain $value -Because $special }
                }
            }
            finally {
                foreach ($name in $names) {
                    $value = $saved[$name]
                    if ($null -eq $value) { $value = [NullString]::Value }
                    [System.Environment]::SetEnvironmentVariable($name, $value)
                }
            }
        }
    }
}
