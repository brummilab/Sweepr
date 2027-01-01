# Sweepr - tests for the registry side of lib\uninstall\inventory.ps1: the four uninstall roots, unreadable keys, which
# entries are offered, protected programs, install folders, merging of duplicate entries and the state of one entry.
#
# The other test files of the module are SwUninstallInventory{Store,Size,Session,Split,Text,List,Folders,Report,Ast,Windows}.
#
# Seams used with Mock: Read-SwRegistryKey (a table of keys), Get-AppxPackage, Get-AppxPackageManifest and the queries of the
# session (host paths, token, system folder). Nothing real is read and nothing is written outside TestDrive.

BeforeDiscovery {
    $script:ProtectedNames = @(
        'Microsoft Windows', 'Windows Feature Experience Pack', 'Windows Security', 'Microsoft Update Health Tools',
        'Microsoft Edge', 'Microsoft Edge WebView2 Runtime', 'Microsoft Edge Update', 'microsoft edge',
        'Microsoft Visual C++ 2015-2022 Redistributable (x64) - 14.40.33810', 'Microsoft .NET Runtime - 8.0.6 (x64)',
        '.NET Desktop Runtime 8.0.6 (x64)', 'Microsoft Windows Desktop Runtime - 8.0.6 (x64)',
        'Microsoft ASP.NET Core 8.0.6 - Shared Framework (x64)', 'Microsoft Windows App Runtime 1.5', 'WinAppRuntime.Singleton',
        'NVIDIA Graphics Driver 560.94', 'NVIDIA Grafiktreiber 560.94', 'AMD Software', 'AMD Chipset Treiber',
        'Intel(R) Network Connections Drivers', 'Intel Grafiktreiber', 'Intel(R) Chipset Device Software', 'Intel Chipset Support'
    )
    $script:OfferedNames = @(
        'Contoso Edge Tool', 'Microsoft Edge Extension Helper', 'Contoso Microsoft Visual C++ Helper', 'Microsoft Visual Studio Code',
        'My Microsoft Windows', 'Contoso Driver Studio', 'AMD Ryzen Master', 'Intel Extreme Tuning Utility'
    )
    $script:InvalidLocations = @(
        @{ Raw = 'App' }, @{ Raw = '\\server\share\App' }, @{ Raw = 'C:\' }, @{ Raw = 'C:\a\..\b' }, @{ Raw = 'C:\a\.\b' },
        @{ Raw = 'C:\a \b' }, @{ Raw = 'C:\a.\b' }, @{ Raw = 'C:\a\\b' }, @{ Raw = 'C:App' }, @{ Raw = '/' }, @{ Raw = '""' }, @{ Raw = '   ' }
    )
    $script:ValidLocations = @(
        @{ Raw = '"C:\Tools\App\"'; Want = 'C:\Tools\App' }
        @{ Raw = 'C:/Tools/App/'; Want = 'C:\Tools\App' }
        @{ Raw = '  C:\Tools\App  '; Want = 'C:\Tools\App' }
        @{ Raw = 'C:\Tools\App\\'; Want = 'C:\Tools\App' }
        @{ Raw = 'D:\Program Files\App [x]'; Want = 'D:\Program Files\App [x]' }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'inventory.ps1'))

    # Stand-ins with the parameters of the Appx cmdlets; they exist in this file only.
    function script:Get-AppxPackage {
        [CmdletBinding()] param([Parameter(Position = 0)][string]$Name, [string]$Publisher, [switch]$AllUsers, [string]$User, $PackageTypeFilter, $Volume)
    }
    function script:Get-AppxPackageManifest {
        [CmdletBinding()] param([Parameter(Mandatory = $true, Position = 0)][string]$Package, [string]$User)
    }

    $script:Roots = @{
        HKLM    = 'LocalMachine|SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
        WOW     = 'LocalMachine|SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
        HKCU    = 'CurrentUser|SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
        HKCUWOW = 'CurrentUser|SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
    }
    $script:DefaultRoots = $script:SwUninstallRegistryRoots

    function script:Get-Path([string]$Root) {
        $parts = $script:Roots[$Root].Split('|')
        $hive = 'HKEY_LOCAL_MACHINE'
        if ($parts[0] -eq 'CurrentUser') { $hive = 'HKEY_CURRENT_USER' }
        $hive + '\' + $parts[1]
    }
    function script:New-Value([string]$Name, $Data) {
        $kind = 'String'
        if ($Data -is [int]) { $kind = 'DWord' }
        elseif ($Data -is [long]) { $kind = 'QWord' }
        [pscustomobject]@{ Name = $Name; Kind = $kind; Data = $Data }
    }
    function script:Add-Root([string]$Root) {
        $key = $script:Roots[$Root]
        if (-not $script:Reg.ContainsKey($key)) { $script:Reg[$key] = @{ Values = @(); SubKeys = @(); Throws = $false } }
    }
    function script:Add-Entry([string]$Root, [string]$KeyName, [hashtable]$Values) {
        Add-Root $Root
        $key = $script:Roots[$Root]
        $script:Reg[$key].SubKeys += $KeyName
        $list = @()
        foreach ($name in $Values.Keys) { $list += New-Value $name $Values[$name] }
        $script:Reg[$key + '\' + $KeyName] = @{ Values = $list; SubKeys = @(); Throws = $false }
    }
    function script:Set-Unreadable([string]$Root, [string]$KeyName) {
        Add-Root $Root
        $key = $script:Roots[$Root]
        if ($KeyName) { $key = $key + '\' + $KeyName }
        if (-not $script:Reg.ContainsKey($key)) { $script:Reg[$key] = @{ Values = @(); SubKeys = @(); Throws = $false } }
        $script:Reg[$key].Throws = $true
    }
    function script:Read-Fake([string]$Hive, [string]$Path) {
        $item = $script:Reg[$Hive + '|' + $Path]
        if ($null -eq $item) { return $null }
        if ($item.Throws) { throw [System.UnauthorizedAccessException]::new('access denied') }
        [pscustomobject]@{ Values = @($item.Values); SubKeyNames = [string[]]@($item.SubKeys) }
    }
    # A plain entry that is offered, with extra or replaced values.
    function script:Get-Values([hashtable]$Extra = @{}) {
        $values = @{ DisplayName = 'Contoso Editor'; UninstallString = 'C:\Tools\Contoso\unins000.exe'; EstimatedSize = 100 }
        foreach ($name in $Extra.Keys) {
            if ($null -eq $Extra[$name]) { $values.Remove($name) } else { $values[$name] = $Extra[$name] }
        }
        $values
    }
    function script:Get-Inventory { Get-SwUninstallInventory -NoCacheWrite }
    function script:Get-ProgramNames($Inventory) { @($Inventory.Programs | ForEach-Object { $_.Name }) }
}

Describe 'Uninstall inventory: registry' {
    BeforeEach {
        $script:Reg = @{}
        $script:SwUninstallRegistryRoots = $script:DefaultRoots
        $script:Config = @{ ConfigPath = (Join-Path $TestDrive 'config'); CachePath = (Join-Path $TestDrive 'cache'); WhitelistFile = '' }
        $script:SystemFolder = Join-Path (Join-Path $TestDrive 'Windows') 'System32'
        Mock Read-SwRegistryKey { Read-Fake -Hive $Hive -Path $Path }
        Mock Get-AppxPackage { }
        Mock Get-AppxPackageManifest { throw 'no manifest' }
        Mock Get-SwUninstallHostPaths { }
        Mock Get-SwUninstallTokenInfo { [pscustomobject]@{ ElevationType = 3; IsAdministrator = $false } }
        Mock Get-SwUninstallSystemFolder { $script:SystemFolder }
        Mock Test-SwUninstallFolderName { 'Candidate' }
        Mock Measure-SwUninstallFolder { [pscustomobject]@{ Complete = $false; Bytes = [long]0 } }
    }
    AfterAll { $script:SwUninstallRegistryRoots = $script:DefaultRoots }

    Context 'roots (UA-1)' {
        It 'UA-1 has the four uninstall roots as the default, in order' {
            @($script:DefaultRoots) | Should -Be @((Get-Path HKLM), (Get-Path WOW), (Get-Path HKCU), (Get-Path HKCUWOW))
        }

        It 'UA-1 reads the entries of all four roots in root order' {
            foreach ($root in 'HKCUWOW', 'HKCU', 'WOW', 'HKLM') { Add-Entry $root ('K' + $root) (Get-Values) }
            $result = Get-SwUninstallRegistryEntries
            @($result.Entries | ForEach-Object { $_.KeyName }) | Should -Be @('KHKLM', 'KWOW', 'KHKCU', 'KHKCUWOW')
            @($result.Entries | ForEach-Object { $_.KeyPath })[0] | Should -Be ((Get-Path HKLM) + '\KHKLM')
            @($result.Entries | ForEach-Object { $_.KeyPath })[2] | Should -Be ((Get-Path HKCU) + '\KHKCU')
            $result.Complete | Should -BeTrue
            $result.RootsRead | Should -Be 4
        }

        It 'UA-1 keeps values unexpanded and puts the default value under the empty name' {
            Add-Entry HKLM 'App' @{ '' = 'default text'; InstallLocation = '%ProgramFiles%\App'; EstimatedSize = 5 }
            $entry = @((Get-SwUninstallRegistryEntries).Entries)[0]
            $entry.Values[''] | Should -Be 'default text'
            $entry.Values['InstallLocation'] | Should -BeExactly '%ProgramFiles%\App'
            $entry.Values['EstimatedSize'] | Should -Be 5
        }

        It 'UA-1 reads a subkey whose name contains a slash' {
            Add-Entry HKLM 'Contoso/Editor' (Get-Values)
            $entry = @((Get-SwUninstallRegistryEntries).Entries)[0]
            $entry.KeyName | Should -BeExactly 'Contoso/Editor'
            $entry.KeyPath | Should -Be ((Get-Path HKLM) + '\Contoso/Editor')
        }

        It 'UA-1 reads the roots named by the script variable at every call' {
            Add-Entry HKLM 'A' (Get-Values)
            Add-Entry HKCU 'B' (Get-Values)
            $script:SwUninstallRegistryRoots = @(Get-Path HKCU)
            @((Get-SwUninstallRegistryEntries).Entries | ForEach-Object { $_.KeyName }) | Should -Be @('B')
        }

        It 'UA-1 lists each key path once' {
            Add-Entry HKLM 'A' (Get-Values)
            $script:SwUninstallRegistryRoots = @((Get-Path HKLM), (Get-Path HKLM))
            @((Get-SwUninstallRegistryEntries).Entries).Count | Should -Be 1
        }
    }

    Context 'unreadable keys (UA-2)' {
        It 'UA-2 treats a missing root as empty and complete' {
            Add-Entry HKLM 'A' (Get-Values)
            $result = Get-SwUninstallRegistryEntries
            $result.Complete | Should -BeTrue
            $result.RootsRead | Should -Be 1
            @($result.Entries).Count | Should -Be 1
        }

        It 'UA-2 skips an unreadable subkey, reads the others and reports the result as incomplete' {
            Add-Entry HKLM 'A' (Get-Values)
            Add-Entry HKLM 'B' (Get-Values)
            Add-Entry HKLM 'C' (Get-Values)
            Set-Unreadable HKLM 'B'
            $result = Get-SwUninstallRegistryEntries
            @($result.Entries | ForEach-Object { $_.KeyName }) | Should -Be @('A', 'C')
            $result.Complete | Should -BeFalse
            $result.RootsRead | Should -Be 1
        }

        It 'UA-2 reads the other roots when one root throws and counts only the roots that were read' {
            Add-Entry HKLM 'A' (Get-Values)
            Set-Unreadable WOW
            Add-Entry HKCU 'B' (Get-Values)
            $result = Get-SwUninstallRegistryEntries
            @($result.Entries | ForEach-Object { $_.KeyName }) | Should -Be @('A', 'B')
            $result.Complete | Should -BeFalse
            $result.RootsRead | Should -Be 2
        }

        It 'UA-2 lets no exception out when every root throws' {
            foreach ($root in $script:Roots.Keys) { Set-Unreadable $root }
            $result = Get-SwUninstallRegistryEntries
            @($result.Entries).Count | Should -Be 0
            $result.Complete | Should -BeFalse
            $result.RootsRead | Should -Be 0
        }

        It 'UA-2 carries an incomplete registry into the inventory and keeps the readable programs' {
            Add-Entry HKLM 'A' (Get-Values)
            Add-Entry HKLM 'B' (Get-Values @{ DisplayName = 'Other' })
            Set-Unreadable HKLM 'B'
            $inventory = Get-Inventory
            Get-ProgramNames $inventory | Should -Be @('Contoso Editor')
            $inventory.RegistryComplete | Should -BeFalse
        }
    }

    Context 'availability (UA-3)' {
        It 'UA-3 is not available when no root was read, the registry is incomplete and the store fails' {
            Set-Unreadable HKLM
            Set-Unreadable WOW
            Set-Unreadable HKCU
            Mock Get-AppxPackage { throw 'store failed' }
            $inventory = Get-Inventory
            $inventory.Available | Should -BeFalse
            $inventory.RegistryComplete | Should -BeFalse
            $inventory.StoreComplete | Should -BeFalse
        }

        It 'UA-3 stays available when the store can be read' {
            foreach ($root in $script:Roots.Keys) { Set-Unreadable $root }
            (Get-Inventory).Available | Should -BeTrue
        }

        It 'UA-3 stays available when every root is missing but complete' {
            Mock Get-AppxPackage { throw 'store failed' }
            $inventory = Get-Inventory
            $inventory.Available | Should -BeTrue
            $inventory.RegistryComplete | Should -BeTrue
        }

        It 'UA-3 stays available when one root was read' {
            Add-Root HKLM
            Set-Unreadable WOW
            Set-Unreadable HKCU
            Mock Get-AppxPackage { throw 'store failed' }
            (Get-Inventory).Available | Should -BeTrue
        }
    }

    Context 'offered entries (UA-4)' {
        BeforeEach { Add-Entry HKLM 'Control' (Get-Values @{ DisplayName = 'Control'; UninstallString = 'C:\Tools\Control\unins000.exe' }) }

        It 'UA-4 offers a plain entry with a name and an uninstall command' {
            Add-Entry HKLM 'App' (Get-Values)
            Get-ProgramNames (Get-Inventory) | Should -Contain 'Contoso Editor'
        }

        It 'UA-4 offers an entry that has only a quiet uninstall command' {
            Add-Entry HKLM 'App' (Get-Values @{ UninstallString = $null; QuietUninstallString = 'C:\Tools\q.exe /S' })
            Get-ProgramNames (Get-Inventory) | Should -Contain 'Contoso Editor'
        }

        It 'UA-4 does not offer an entry with <Label>' -ForEach @(
            @{ Label = 'no DisplayName'; Extra = @{ DisplayName = $null } }
            @{ Label = 'a DisplayName of spaces'; Extra = @{ DisplayName = '   ' } }
            @{ Label = 'no uninstall command'; Extra = @{ UninstallString = $null } }
            @{ Label = 'two empty uninstall commands'; Extra = @{ UninstallString = ''; QuietUninstallString = '   ' } }
            @{ Label = 'SystemComponent 1'; Extra = @{ SystemComponent = 1 } }
            @{ Label = 'SystemComponent "1" as text'; Extra = @{ SystemComponent = '1' } }
            @{ Label = 'NoRemove 1'; Extra = @{ NoRemove = 1 } }
            @{ Label = 'NoRemove "1" as text'; Extra = @{ NoRemove = '1' } }
            @{ Label = 'a ParentKeyName'; Extra = @{ ParentKeyName = 'Parent' } }
            @{ Label = 'ReleaseType Update'; Extra = @{ ReleaseType = 'Security Update' } }
            @{ Label = 'ReleaseType Hotfix'; Extra = @{ ReleaseType = 'Hotfix' } }
            @{ Label = 'a default value KB123456'; Extra = @{ '' = 'KB123456' } }
        ) {
            Add-Entry HKLM 'App' (Get-Values $Extra)
            $inventory = Get-Inventory
            Get-ProgramNames $inventory | Should -Be @('Control')
            $inventory.ProtectedCount | Should -Be 0
        }

        It 'UA-4 offers an entry with <Label>' -ForEach @(
            @{ Label = 'SystemComponent 0'; Extra = @{ SystemComponent = 0 } }
            @{ Label = 'SystemComponent that is not a number'; Extra = @{ SystemComponent = 'abc' } }
            @{ Label = 'NoRemove 0 as text'; Extra = @{ NoRemove = '0' } }
            @{ Label = 'another ReleaseType'; Extra = @{ ReleaseType = 'Product' } }
            @{ Label = 'a default value with only five digits'; Extra = @{ '' = 'KB12345' } }
        ) {
            Add-Entry HKLM 'App' (Get-Values $Extra)
            Get-ProgramNames (Get-Inventory) | Should -Contain 'Contoso Editor'
        }

        It 'UA-4 counts a protected entry that also lacks an uninstall command, because protection is checked first' {
            Add-Entry HKLM 'Edge' (Get-Values @{ DisplayName = 'Microsoft Edge'; UninstallString = $null; SystemComponent = 1 })
            $inventory = Get-Inventory
            Get-ProgramNames $inventory | Should -Be @('Control')
            $inventory.ProtectedCount | Should -Be 1
        }
    }

    Context 'program object' {
        It 'fills every field of a program from its entry and trims empty texts to null' {
            Add-Entry HKLM 'App' @{ DisplayName = '  Contoso Editor  '; DisplayVersion = '2.0'; Publisher = 'Contoso'; UninstallString = 'C:\Tools\Contoso\unins000.exe'
                QuietUninstallString = '   '; InstallLocation = 'C:\Tools\Contoso'; EstimatedSize = 100; WindowsInstaller = 1 }
            $program = @((Get-Inventory).Programs)[0]
            $key = (Get-Path HKLM) + '\App'
            foreach ($field in 'Id', 'Name', 'Version', 'Publisher', 'PublisherDisplay', 'Source', 'InstallLocation', 'SizeBytes', 'RegistryKey', 'KeyName',
                'UninstallString', 'QuietUninstallString', 'WindowsInstaller', 'PackageFullName', 'MergedKeys', 'Selectable', 'OwnsFolder') {
                $program.PSObject.Properties.Name | Should -Contain $field
            }
            $program.Id | Should -Be ('registry:' + $key)
            $program.Name | Should -BeExactly 'Contoso Editor'
            $program.Version | Should -Be '2.0'
            $program.Publisher | Should -Be 'Contoso'
            $program.Source | Should -BeExactly 'Registry'
            $program.InstallLocation | Should -Be 'C:\Tools\Contoso'
            $program.SizeBytes | Should -Be 102400
            $program.RegistryKey | Should -Be $key
            $program.KeyName | Should -Be 'App'
            $program.UninstallString | Should -Be 'C:\Tools\Contoso\unins000.exe'
            $program.QuietUninstallString | Should -BeNullOrEmpty
            $program.QuietUninstallString -is [string] | Should -BeFalse
            $program.WindowsInstaller | Should -BeTrue
            $program.PackageFullName | Should -BeNullOrEmpty
            @($program.MergedKeys) | Should -Be @($key)
            $program.Selectable | Should -BeTrue
        }

        It 'leaves optional fields null when the entry does not name them' {
            Add-Entry HKLM 'App' (Get-Values)
            $program = @((Get-Inventory).Programs)[0]
            foreach ($field in 'Version', 'Publisher', 'InstallLocation', 'PackageFullName', 'QuietUninstallString') {
                $null -eq $program.$field | Should -BeTrue -Because $field
            }
            $program.WindowsInstaller | Should -BeFalse
            $program.OwnsFolder | Should -BeFalse
        }
    }

    Context 'protected programs (UA-5)' {
        It 'UA-5 counts and hides <_>' -ForEach $script:ProtectedNames {
            Add-Entry HKLM 'P' (Get-Values @{ DisplayName = $_ })
            $inventory = Get-Inventory
            @($inventory.Programs).Count | Should -Be 0
            $inventory.ProtectedCount | Should -Be 1
        }

        It 'UA-5 offers <_>' -ForEach $script:OfferedNames {
            Add-Entry HKLM 'P' (Get-Values @{ DisplayName = $_ })
            $inventory = Get-Inventory
            Get-ProgramNames $inventory | Should -Be @($_)
            $inventory.ProtectedCount | Should -Be 0
        }

        It 'UA-5 matches the trimmed display name' {
            Add-Entry HKLM 'P' (Get-Values @{ DisplayName = '  Microsoft Edge  ' })
            (Get-Inventory).ProtectedCount | Should -Be 1
        }

        It 'UA-5 protects the WebView2 runtime that also has NoRemove' {
            Add-Entry HKLM 'P' (Get-Values @{ DisplayName = 'Microsoft Edge WebView2 Runtime'; NoRemove = 1 })
            (Get-Inventory).ProtectedCount | Should -Be 1
        }

        It 'UA-10 counts the same protected display name with the same version once' {
            Add-Entry HKLM 'P' (Get-Values @{ DisplayName = 'Microsoft Edge'; DisplayVersion = '1.0' })
            Add-Entry WOW 'P' (Get-Values @{ DisplayName = 'Microsoft Edge'; DisplayVersion = '1.0' })
            (Get-Inventory).ProtectedCount | Should -Be 1
        }

        It 'UA-10 counts protected entries with different versions separately' {
            Add-Entry HKLM 'P1' (Get-Values @{ DisplayName = 'Microsoft Edge'; DisplayVersion = '1.0' })
            Add-Entry HKLM 'P2' (Get-Values @{ DisplayName = 'Microsoft Edge'; DisplayVersion = '2.0' })
            (Get-Inventory).ProtectedCount | Should -Be 2
        }
    }

    Context 'install folder (UA-7)' {
        It 'UA-7 cleans <Raw> to <Want>' -ForEach $script:ValidLocations {
            Add-Entry HKLM 'App' (Get-Values @{ InstallLocation = $Raw })
            @((Get-Inventory).Programs)[0].InstallLocation | Should -BeExactly $Want
        }

        It 'UA-7 offers the program without a folder for [<Raw>]' -ForEach $script:InvalidLocations {
            Add-Entry HKLM 'App' (Get-Values @{ InstallLocation = $Raw })
            $inventory = Get-Inventory
            @($inventory.Programs).Count | Should -Be 1
            $null -eq @($inventory.Programs)[0].InstallLocation | Should -BeTrue
        }

        It 'UA-7 expands environment variables' {
            $old = $env:SWEEPR_TEST_ROOT
            try {
                $env:SWEEPR_TEST_ROOT = 'D:\Apps'
                # A user entry: entries of the machine take only their fixed values.
                Add-Entry HKCU 'App' (Get-Values @{ InstallLocation = '"%SWEEPR_TEST_ROOT%/Contoso/"' })
                @((Get-Inventory).Programs)[0].InstallLocation | Should -BeExactly 'D:\Apps\Contoso'
            }
            finally { $env:SWEEPR_TEST_ROOT = $old }
        }

        It 'UA-7 removes only trailing separators from a path of this host' {
            $folder = Join-Path $TestDrive 'host-app'
            Add-Entry HKLM 'App' (Get-Values @{ InstallLocation = $folder + [System.IO.Path]::DirectorySeparatorChar })
            @((Get-Inventory).Programs)[0].InstallLocation | Should -BeExactly $folder
        }
    }

    Context 'merging (UA-8, UA-9)' {
        It 'UA-8 merges two entries with the same folder and the same name' {
            Add-Entry HKLM 'A' (Get-Values @{ InstallLocation = 'C:\Tools\App'; UninstallString = 'C:\u1.exe' })
            Add-Entry WOW 'B' (Get-Values @{ InstallLocation = 'c:\tools\app\'; UninstallString = 'C:\u2.exe' })
            $programs = @((Get-Inventory).Programs)
            $programs.Count | Should -Be 1
            @($programs[0].MergedKeys | Sort-Object) | Should -Be @(((Get-Path HKLM) + '\A'), ((Get-Path WOW) + '\B') | Sort-Object)
        }

        It 'UA-8 merges two entries with the same uninstall command' {
            Add-Entry HKLM 'A' (Get-Values @{ DisplayName = 'One'; UninstallString = 'C:\u.exe' })
            Add-Entry HKLM 'B' (Get-Values @{ DisplayName = 'Two'; UninstallString = 'C:\u.exe' })
            @((Get-Inventory).Programs).Count | Should -Be 1
        }

        It 'UA-8 merges two entries with the same name, version and publisher' {
            Add-Entry HKLM 'A' (Get-Values @{ DisplayVersion = '1'; Publisher = 'Contoso'; UninstallString = 'C:\u1.exe' })
            Add-Entry HKLM 'B' (Get-Values @{ DisplayVersion = '1'; Publisher = 'Contoso'; UninstallString = 'C:\u2.exe' })
            @((Get-Inventory).Programs).Count | Should -Be 1
        }

        It 'UA-8 does not merge by name when <Label>' -ForEach @(
            @{ Label = 'version and publisher are both missing'; A = @{}; B = @{} }
            @{ Label = 'the version is missing'; A = @{ Publisher = 'Contoso' }; B = @{ Publisher = 'Contoso' } }
            @{ Label = 'the publisher is missing'; A = @{ DisplayVersion = '1' }; B = @{ DisplayVersion = '1' } }
            @{ Label = 'the versions differ'; A = @{ DisplayVersion = '1'; Publisher = 'Contoso' }; B = @{ DisplayVersion = '2'; Publisher = 'Contoso' } }
        ) {
            $first = Get-Values $A
            $first['UninstallString'] = 'C:\u1.exe'
            $second = Get-Values $B
            $second['UninstallString'] = 'C:\u2.exe'
            Add-Entry HKLM 'A' $first
            Add-Entry HKLM 'B' $second
            @((Get-Inventory).Programs).Count | Should -Be 2
        }

        It 'UA-8 never merges an HKCU entry with an HKLM entry' {
            $values = Get-Values @{ InstallLocation = 'C:\Tools\App'; DisplayVersion = '1'; Publisher = 'Contoso' }
            Add-Entry HKLM 'A' $values
            Add-Entry HKCU 'A' $values
            $programs = @((Get-Inventory).Programs)
            $programs.Count | Should -Be 2
            @($programs[0].MergedKeys).Count | Should -Be 1
        }

        It 'UA-8 never merges across two different install folders' {
            Add-Entry HKLM 'A' (Get-Values @{ InstallLocation = 'C:\Tools\App'; DisplayVersion = '1'; Publisher = 'Contoso' })
            Add-Entry HKLM 'B' (Get-Values @{ InstallLocation = 'D:\Tools\App'; DisplayVersion = '1'; Publisher = 'Contoso' })
            @((Get-Inventory).Programs).Count | Should -Be 2
        }

        It 'UA-8 puts an entry into the group of any member it matches and leaves the unmatched entry alone' {
            Add-Entry HKLM 'a' (Get-Values @{ DisplayVersion = '1'; Publisher = 'P'; UninstallString = 'C:\u1.exe' })
            Add-Entry HKLM 'b' (Get-Values @{ DisplayVersion = '2'; Publisher = 'P'; UninstallString = 'C:\u2.exe' })
            Add-Entry HKLM 'c' (Get-Values @{ DisplayVersion = '1'; Publisher = 'P'; UninstallString = 'C:\u2.exe' })
            $programs = @((Get-Inventory).Programs)
            $programs.Count | Should -Be 2
            $groups = @($programs | ForEach-Object { @($_.MergedKeys | ForEach-Object { $_.Substring($_.LastIndexOf('\') + 1) } | Sort-Object) -join '+' } | Sort-Object)
            $groups | Should -Be @('a+c', 'b')
        }

        It 'UA-8 keeps an entry out of a group with which any member has a folder conflict' {
            Add-Entry HKLM 'a' (Get-Values @{ InstallLocation = 'C:\Tools\X'; UninstallString = 'C:\u.exe' })
            Add-Entry HKLM 'b' (Get-Values @{ UninstallString = 'C:\u.exe' })
            Add-Entry HKLM 'c' (Get-Values @{ InstallLocation = 'C:\Tools\Y'; UninstallString = 'C:\u.exe' })
            $programs = @((Get-Inventory).Programs)
            $programs.Count | Should -Be 2
            $groups = @($programs | ForEach-Object { @($_.MergedKeys | ForEach-Object { $_.Substring($_.LastIndexOf('\') + 1) } | Sort-Object) -join '+' } | Sort-Object)
            $groups | Should -Be @('a+b', 'c')
        }

        It 'UA-8 takes the entry with a folder over the entry with only a size' {
            Add-Entry HKLM 'a' (Get-Values @{ UninstallString = 'C:\u.exe'; EstimatedSize = 100 })
            Add-Entry HKLM 'b' (Get-Values @{ UninstallString = 'C:\u.exe'; EstimatedSize = 0; InstallLocation = 'C:\Tools\App' })
            $program = @((Get-Inventory).Programs)[0]
            $program.KeyName | Should -Be 'b'
            $program.Id | Should -Be ('registry:' + (Get-Path HKLM) + '\b')
            $program.InstallLocation | Should -Be 'C:\Tools\App'
        }

        It 'UA-8 takes the entry with folder and size over the entry with only a folder' {
            Add-Entry HKLM 'a' (Get-Values @{ UninstallString = 'C:\u.exe'; EstimatedSize = 0; InstallLocation = 'C:\Tools\App' })
            Add-Entry HKLM 'b' (Get-Values @{ UninstallString = 'C:\u.exe'; EstimatedSize = 100; InstallLocation = 'C:\Tools\App' })
            @((Get-Inventory).Programs)[0].KeyName | Should -Be 'b'
        }

        It 'UA-8 does not score a size above the threshold' {
            Add-Entry HKLM 'a' (Get-Values @{ UninstallString = 'C:\u.exe'; EstimatedSize = 20971520 })
            Add-Entry HKLM 'b' (Get-Values @{ UninstallString = 'C:\u.exe'; EstimatedSize = 100 })
            @((Get-Inventory).Programs)[0].KeyName | Should -Be 'b'
        }

        It 'UA-8 takes the entry read first on a tie, with key names in ordinal order' {
            Add-Entry HKLM 'a' (Get-Values @{ UninstallString = 'C:\u.exe' })
            Add-Entry HKLM 'B' (Get-Values @{ UninstallString = 'C:\u.exe' })
            @((Get-Inventory).Programs)[0].KeyName | Should -BeExactly 'B'
        }

        It 'UA-8 takes the entry of the earlier root on a tie' {
            Add-Entry WOW 'a' (Get-Values @{ UninstallString = 'C:\u.exe' })
            Add-Entry HKLM 'z' (Get-Values @{ UninstallString = 'C:\u.exe' })
            @((Get-Inventory).Programs)[0].KeyName | Should -Be 'z'
        }

        It 'UA-8 keeps two entries without version, publisher and folder with different commands apart' {
            Add-Entry HKLM 'a' (Get-Values @{ DisplayName = 'App'; UninstallString = 'C:\u1.exe' })
            Add-Entry HKLM 'b' (Get-Values @{ DisplayName = 'App'; UninstallString = 'C:\u2.exe' })
            $programs = @((Get-Inventory).Programs)
            $programs.Count | Should -Be 2
            $programs[0].Id | Should -Not -Be $programs[1].Id
        }
    }

    Context 'state of one entry' {
        BeforeEach { $script:Key = (Get-Path HKLM) + '\App' }

        It 'UB-13 reports Present for a registered entry' {
            Add-Entry HKLM 'App' (Get-Values)
            Get-SwUninstallEntryState -KeyPath $script:Key | Should -BeExactly 'Present'
        }

        It 'UB-13 reports Gone when the key is missing and the Uninstall key can be read' {
            Add-Root HKLM
            Get-SwUninstallEntryState -KeyPath $script:Key | Should -BeExactly 'Gone'
        }

        It 'UB-13 reports Gone when <Label>' -ForEach @(
            @{ Label = 'DisplayName is empty'; Extra = @{ DisplayName = '' } }
            @{ Label = 'both uninstall commands are empty'; Extra = @{ UninstallString = '' } }
        ) {
            Add-Entry HKLM 'App' (Get-Values $Extra)
            Get-SwUninstallEntryState -KeyPath $script:Key | Should -BeExactly 'Gone'
        }

        It 'UB-13 reports Present for an entry with only a quiet command' {
            Add-Entry HKLM 'App' (Get-Values @{ UninstallString = $null; QuietUninstallString = 'C:\q.exe' })
            Get-SwUninstallEntryState -KeyPath $script:Key | Should -BeExactly 'Present'
        }

        It 'UB-13 reports Unknown when reading the key fails' {
            Add-Entry HKLM 'App' (Get-Values)
            Set-Unreadable HKLM 'App'
            Get-SwUninstallEntryState -KeyPath $script:Key | Should -BeExactly 'Unknown'
        }

        It 'UB-13 reports Unknown, not Gone, when the key and the Uninstall key above it are both missing' {
            # Nothing is added, so neither key exists and reading them fails with no error.
            Get-SwUninstallEntryState -KeyPath $script:Key | Should -BeExactly 'Unknown'
        }

        It 'UB-13 reports Unknown when the key is missing and the Uninstall key cannot be read' {
            Set-Unreadable HKLM
            Get-SwUninstallEntryState -KeyPath $script:Key | Should -BeExactly 'Unknown'
        }
    }
}
