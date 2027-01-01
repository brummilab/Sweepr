# Sweepr - tests for the store apps in lib\uninstall\inventory.ps1: which packages are offered, hidden or counted as
# protected, the names from the manifest and the fresh eligibility check before a removal.
#
# Seams used with Mock: Get-AppxPackage, Get-AppxPackageManifest, Remove-AppxPackage (stand-ins with the parameters of the
# cmdlets, defined in this file only), Read-SwRegistryKey and the queries of the session. No package is read or removed.

BeforeDiscovery {
    $script:ProtectedPackages = @(
        @{ Label = 'SignatureKind System'; Name = 'Contoso.Sys'; Extra = @{ SignatureKind = 'System' } }
        @{ Label = 'the property NonRemovable'; Name = 'Contoso.Fixed'; Extra = @{ NonRemovable = $true } }
        @{ Label = 'the name Microsoft.Windows.'; Name = 'Microsoft.Windows.Photos'; Extra = @{} }
        @{ Label = 'the name Microsoft.MicrosoftEdge'; Name = 'Microsoft.MicrosoftEdge.Stable'; Extra = @{} }
        @{ Label = 'the Store'; Name = 'Microsoft.WindowsStore'; Extra = @{} }
        @{ Label = 'the Store purchase app'; Name = 'Microsoft.StorePurchaseApp'; Extra = @{} }
        @{ Label = 'App Installer'; Name = 'Microsoft.DesktopAppInstaller'; Extra = @{} }
        @{ Label = 'Windows Security'; Name = 'Microsoft.SecHealthUI'; Extra = @{} }
        @{ Label = 'Get Help'; Name = 'Microsoft.GetHelp'; Extra = @{} }
        @{ Label = 'the Game Bar'; Name = 'Microsoft.XboxGamingOverlay'; Extra = @{} }
        @{ Label = 'a language pack'; Name = 'Microsoft.LanguageExperiencePackde-DE'; Extra = @{} }
        @{ Label = 'the app runtime pattern'; Name = 'Microsoft.WinAppRuntime.1.5'; Extra = @{} }
        @{ Label = 'a protected name pattern of the registry list'; Name = 'IntelDriverAssistant'; Extra = @{} }
    )
    $script:HiddenPackages = @(
        @{ Label = 'IsFramework'; Extra = @{ IsFramework = $true } }
        @{ Label = 'IsResourcePackage'; Extra = @{ IsResourcePackage = $true } }
        @{ Label = 'IsBundle'; Extra = @{ IsBundle = $true } }
        @{ Label = 'no Name'; Extra = @{ Name = '' } }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'inventory.ps1'))

    function script:Get-AppxPackage {
        [CmdletBinding()] param([Parameter(Position = 0)][string]$Name, [string]$Publisher, [switch]$AllUsers, [string]$User, $PackageTypeFilter, $Volume)
    }
    function script:Get-AppxPackageManifest {
        [CmdletBinding()] param([Parameter(Mandatory = $true, Position = 0)][string]$Package, [string]$User)
    }
    function script:Remove-AppxPackage {
        [CmdletBinding()] param([Parameter(Mandatory = $true, Position = 0)][string]$Package, [switch]$AllUsers, [string]$User)
    }

    function script:New-Package {
        param([string]$Name = 'Contoso.App', [string]$Version = '1.2.3.0', [hashtable]$Extra = @{}, [switch]$Bare)
        $fields = [ordered]@{ Name = $Name; PackageFullName = ($Name + '_' + $Version + '_x64__abc123'); Version = $Version
            Publisher = 'CN=Contoso'; InstallLocation = (Join-Path (Join-Path $TestDrive 'WindowsApps') $Name) }
        if (-not $Bare) {
            $fields['IsFramework'] = $false
            $fields['IsResourcePackage'] = $false
            $fields['IsBundle'] = $false
            $fields['SignatureKind'] = 'Store'
            $fields['NonRemovable'] = $false
        }
        foreach ($key in $Extra.Keys) { $fields[$key] = $Extra[$key] }
        [pscustomobject]$fields
    }
    function script:New-Manifest {
        param([string]$DisplayName = 'Contoso App', [string]$PublisherName = 'Contoso Ltd', [string]$External, [switch]$Prefixed)
        $props = '<DisplayName>' + $DisplayName + '</DisplayName><PublisherDisplayName>' + $PublisherName + '</PublisherDisplayName>'
        if ($External) {
            if ($Prefixed) { $props += '<uap10:AllowExternalContent>' + $External + '</uap10:AllowExternalContent>' }
            else { $props += '<AllowExternalContent>' + $External + '</AllowExternalContent>' }
        }
        [xml]('<?xml version="1.0" encoding="utf-8"?><Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10" ' +
            'xmlns:uap10="http://schemas.microsoft.com/appx/manifest/uap/windows10/10"><Properties>' + $props + '</Properties></Package>')
    }
    function script:Add-Package($Package, $Manifest) {
        $script:Packages += $Package
        if ($null -ne $Manifest) { $script:Manifests[$Package.PackageFullName] = $Manifest }
    }
    function script:Get-Inventory { Get-SwUninstallInventory -NoCacheWrite }
}

Describe 'Uninstall inventory: store apps' {
    BeforeEach {
        $script:Packages = @()
        $script:Manifests = @{}
        $script:HostPaths = @()
        $script:SystemFolder = Join-Path (Join-Path $TestDrive 'Windows') 'System32'
        $script:Config = @{ ConfigPath = (Join-Path $TestDrive 'config'); CachePath = (Join-Path $TestDrive 'cache'); WhitelistFile = '' }
        Mock Read-SwRegistryKey { $null }
        Mock Get-AppxPackage { if ($Name) { $script:Packages | Where-Object { $_.Name -like $Name } } else { $script:Packages } }
        Mock Get-AppxPackageManifest { if ($script:Manifests.ContainsKey($Package)) { $script:Manifests[$Package] } else { throw 'manifest not readable' } }
        Mock Remove-AppxPackage { throw 'nothing may be removed' }
        Mock Get-SwUninstallHostPaths { $script:HostPaths }
        Mock Get-SwUninstallTokenInfo { [pscustomobject]@{ ElevationType = 3; IsAdministrator = $false } }
        Mock Get-SwUninstallSystemFolder { $script:SystemFolder }
        Mock Test-SwUninstallFolderName { 'Candidate' }
        Mock Measure-SwUninstallFolder { [pscustomobject]@{ Complete = $false; Bytes = [long]0 } }
        $env:SWEEPR_TEST_WT = $env:WT_SESSION
        $env:WT_SESSION = $null
    }
    AfterEach {
        $env:WT_SESSION = $env:SWEEPR_TEST_WT
        $env:SWEEPR_TEST_WT = $null
    }

    Context 'source and fields (UA-6)' {
        It 'UA-6 lists the packages of the current user only' {
            Add-Package (New-Package) (New-Manifest)
            [void](Get-Inventory)
            Should -Invoke Get-AppxPackage -ParameterFilter { $AllUsers -or $User } -Times 0 -Exactly
            Should -Invoke Get-AppxPackage -Times 1
        }

        It 'UA-6 fills the program from the package and its manifest' {
            $package = New-Package
            Add-Package $package (New-Manifest -DisplayName 'Contoso Photo Viewer' -PublisherName 'Contoso Ltd')
            $program = @((Get-Inventory).Programs)[0]
            $program.Id | Should -BeExactly ('package:' + $package.PackageFullName)
            $program.Name | Should -BeExactly 'Contoso Photo Viewer'
            $program.PublisherDisplay | Should -BeExactly 'Contoso Ltd'
            $program.Publisher | Should -BeExactly 'CN=Contoso'
            $program.Source | Should -BeExactly 'WindowsStore'
            $program.Version | Should -BeExactly '1.2.3.0'
            $program.PackageFullName | Should -BeExactly $package.PackageFullName
            $program.Selectable | Should -BeTrue
            $null -eq $program.RegistryKey | Should -BeTrue
            $null -eq $program.UninstallString | Should -BeTrue
        }

        It 'UA-6 gives the package version as text also when the object carries a version type' {
            Add-Package (New-Package -Extra @{ Version = [version]'4.5.6.7' }) (New-Manifest)
            $program = @((Get-Inventory).Programs)[0]
            $program.Version -is [string] | Should -BeTrue
            $program.Version | Should -BeExactly '4.5.6.7'
        }

        It 'UA-6 reads the manifest by the full package name' {
            $listed = New-Package
            Add-Package $listed (New-Manifest)
            [void](Get-Inventory)
            Should -Invoke Get-AppxPackageManifest -ParameterFilter { $Package -ceq $listed.PackageFullName } -Times 1
        }

        It 'UA-6 uses the package name when the display name is <Label>' -ForEach @(
            @{ Label = 'a resource reference'; Value = 'ms-resource:AppName' }
            @{ Label = 'empty'; Value = '' }
        ) {
            Add-Package (New-Package -Name 'Contoso.Raw') (New-Manifest -DisplayName $Value -PublisherName $Value)
            $program = @((Get-Inventory).Programs)[0]
            $program.Name | Should -BeExactly 'Contoso.Raw'
            $null -eq $program.PublisherDisplay | Should -BeTrue
        }

        It 'UA-6 keeps a package whose manifest cannot be read and shows its package name' {
            Add-Package (New-Package -Name 'Contoso.NoManifest') $null
            $programs = @((Get-Inventory).Programs)
            $programs.Count | Should -Be 1
            $programs[0].Name | Should -BeExactly 'Contoso.NoManifest'
            $null -eq $programs[0].PublisherDisplay | Should -BeTrue
        }

        It 'UA-6 offers a package without the flag properties' {
            Add-Package (New-Package -Bare) (New-Manifest)
            $inventory = Get-Inventory
            @($inventory.Programs).Count | Should -Be 1
            $inventory.ProtectedCount | Should -Be 0
        }

        It 'UA-6 reports the store as incomplete when the query throws and keeps the registry programs' {
            Mock Get-AppxPackage { throw [System.Management.Automation.CommandNotFoundException]::new('Get-AppxPackage is not available') }
            Mock Read-SwRegistryKey {
                if ($Hive -eq 'LocalMachine' -and $Path -eq 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall') {
                    [pscustomobject]@{ Values = @(); SubKeyNames = @('App') }
                }
                elseif ($Hive -eq 'LocalMachine' -and $Path -eq 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\App') {
                    [pscustomobject]@{ Values = @([pscustomobject]@{ Name = 'DisplayName'; Kind = 'String'; Data = 'Contoso Editor' },
                            [pscustomobject]@{ Name = 'UninstallString'; Kind = 'String'; Data = 'C:\u.exe' },
                            [pscustomobject]@{ Name = 'EstimatedSize'; Kind = 'DWord'; Data = 5 }); SubKeyNames = @() }
                }
            }
            $inventory = Get-Inventory
            $inventory.StoreComplete | Should -BeFalse
            $inventory.RegistryComplete | Should -BeTrue
            @($inventory.Programs | ForEach-Object { $_.Name }) | Should -Be @('Contoso Editor')
        }

        It 'UA-6 reports the packages and completeness from the package query' {
            Add-Package (New-Package -Name 'Contoso.One') (New-Manifest)
            Add-Package (New-Package -Name 'Contoso.Two') (New-Manifest)
            $result = Get-SwUninstallStorePackages
            $result.Complete | Should -BeTrue
            @($result.Packages).Count | Should -BeGreaterOrEqual 2
            Mock Get-AppxPackage { throw 'store failed' }
            $failed = Get-SwUninstallStorePackages
            $failed.Complete | Should -BeFalse
            @($failed.Packages).Count | Should -Be 0
        }
    }

    Context 'hidden and protected packages (UA-6, UA-10)' {
        It 'UA-6 hides and does not count a package with <Label>' -ForEach $script:HiddenPackages {
            Add-Package (New-Package -Extra $Extra) (New-Manifest)
            $inventory = Get-Inventory
            @($inventory.Programs).Count | Should -Be 0
            $inventory.ProtectedCount | Should -Be 0
        }

        It 'UA-6 hides and does not count a package with external content <Label>' -ForEach @(
            @{ Label = 'true'; Value = 'true'; Prefixed = $true }
            @{ Label = '1'; Value = '1'; Prefixed = $true }
            @{ Label = 'true without a prefix'; Value = 'true'; Prefixed = $false }
        ) {
            Add-Package (New-Package) (New-Manifest -External $Value -Prefixed:$Prefixed)
            $inventory = Get-Inventory
            @($inventory.Programs).Count | Should -Be 0
            $inventory.ProtectedCount | Should -Be 0
        }

        It 'UA-6 offers a package whose external content is false' {
            Add-Package (New-Package) (New-Manifest -External 'false' -Prefixed)
            @((Get-Inventory).Programs).Count | Should -Be 1
        }

        It 'UA-6 protects and counts a package with <Label>' -ForEach $script:ProtectedPackages {
            Add-Package (New-Package -Name $Name -Extra $Extra) (New-Manifest)
            $inventory = Get-Inventory
            @($inventory.Programs).Count | Should -Be 0
            $inventory.ProtectedCount | Should -Be 1
        }

        It 'UA-6 protects a package installed in or under the Windows folder' {
            $windows = Join-Path $TestDrive 'Windows'
            Add-Package (New-Package -Name 'Contoso.InWindows' -Extra @{ InstallLocation = (Join-Path (Join-Path $windows 'SystemApps') 'Contoso') }) (New-Manifest)
            Add-Package (New-Package -Name 'Contoso.IsWindows' -Extra @{ InstallLocation = $windows }) (New-Manifest)
            $inventory = Get-Inventory
            @($inventory.Programs).Count | Should -Be 0
            $inventory.ProtectedCount | Should -Be 2
        }

        It 'UA-6 offers a package in a folder that only starts like the Windows folder' {
            Add-Package (New-Package -Extra @{ InstallLocation = (Join-Path (Join-Path $TestDrive 'WindowsElse') 'App') }) (New-Manifest)
            @((Get-Inventory).Programs).Count | Should -Be 1
        }

        It 'UA-10 adds protected packages to the protected programs of the registry' {
            Mock Read-SwRegistryKey {
                if ($Hive -eq 'LocalMachine' -and $Path -eq 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall') { [pscustomobject]@{ Values = @(); SubKeyNames = @('Edge') } }
                elseif ($Hive -eq 'LocalMachine' -and $Path -eq 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Edge') {
                    [pscustomobject]@{ Values = @([pscustomobject]@{ Name = 'DisplayName'; Kind = 'String'; Data = 'Microsoft Edge' }); SubKeyNames = @() }
                }
            }
            Add-Package (New-Package -Name 'Microsoft.WindowsStore') (New-Manifest)
            (Get-Inventory).ProtectedCount | Should -Be 2
        }
    }

    Context 'own environment (UA-21)' {
        It 'UA-21 does not offer and counts a package that hosts Sweepr' {
            $package = New-Package
            $script:HostPaths = @((Join-Path $package.InstallLocation 'pwsh.exe'))
            Add-Package $package (New-Manifest)
            $inventory = Get-Inventory
            @($inventory.Programs).Count | Should -Be 0
            $inventory.ProtectedCount | Should -Be 1
        }

        It 'UA-21 does not offer a package whose install folder is a second spelling of the host folder' {
            $real = Join-Path $TestDrive 'host-real'
            $alias = Join-Path $TestDrive 'HOST-R~1'
            foreach ($folder in $real, $alias) { [void][System.IO.Directory]::CreateDirectory($folder) }
            $script:HostPaths = @((Join-Path $real 'pwsh.exe'))
            $script:Alias = $alias
            $script:Real = $real
            Mock Resolve-SwSafePath { if ($Path -eq $script:Alias) { $script:Real } else { $Path } }
            $package = New-Package -Extra @{ InstallLocation = $alias }
            Add-Package $package (New-Manifest)
            $inventory = Get-Inventory
            @($inventory.Programs).Count | Should -Be 0
            $inventory.ProtectedCount | Should -Be 1
            Test-SwUninstallStoreEligibility -PackageFullName $package.PackageFullName | Should -BeExactly 'Ineligible'
        }

        It 'UA-21 does not offer Windows Terminal inside a Windows Terminal session' {
            $env:WT_SESSION = 'abc'
            Add-Package (New-Package -Name 'Microsoft.WindowsTerminal') (New-Manifest)
            Add-Package (New-Package -Name 'Microsoft.WindowsTerminalPreview') (New-Manifest)
            Add-Package (New-Package -Name 'Contoso.Other') (New-Manifest -DisplayName 'Other')
            $inventory = Get-Inventory
            @($inventory.Programs | ForEach-Object { $_.Name }) | Should -Be @('Other')
            $inventory.ProtectedCount | Should -Be 2
        }

        It 'UA-21 offers Windows Terminal outside a Windows Terminal session' {
            Add-Package (New-Package -Name 'Microsoft.WindowsTerminal') (New-Manifest -DisplayName 'Windows Terminal')
            @((Get-Inventory).Programs).Count | Should -Be 1
        }
    }

    Context 'eligibility before a removal (UA-22)' {
        BeforeEach {
            $script:Package = New-Package
            $script:Full = $script:Package.PackageFullName
        }

        It 'UA-22 is Eligible for exactly one package with the same full name that is offered' {
            Add-Package $script:Package (New-Manifest)
            Test-SwUninstallStoreEligibility -PackageFullName $script:Full | Should -BeExactly 'Eligible'
        }

        It 'UA-22 asks for the name before the first underscore' {
            Add-Package $script:Package (New-Manifest)
            [void](Test-SwUninstallStoreEligibility -PackageFullName $script:Full)
            Should -Invoke Get-AppxPackage -ParameterFilter { $Name -ceq 'Contoso.App' } -Times 1
        }

        It 'UA-22 escapes wildcard characters in the name' {
            [void](Test-SwUninstallStoreEligibility -PackageFullName 'Contoso[x]*?App_1.0_x64__abc')
            Should -Invoke Get-AppxPackage -ParameterFilter { $Name -ceq [System.Management.Automation.WildcardPattern]::Escape('Contoso[x]*?App') } -Times 1
        }

        It 'UA-22 is Gone when no package of the name exists' {
            Test-SwUninstallStoreEligibility -PackageFullName $script:Full | Should -BeExactly 'Gone'
        }

        It 'UA-22 is Ineligible for a name without an underscore' {
            Add-Package $script:Package (New-Manifest)
            Test-SwUninstallStoreEligibility -PackageFullName 'Contoso.App' | Should -BeExactly 'Ineligible'
        }

        It 'UA-22 is Ineligible when another version of the package is installed' {
            Add-Package (New-Package -Version '2.0.0.0') (New-Manifest)
            Test-SwUninstallStoreEligibility -PackageFullName $script:Full | Should -BeExactly 'Ineligible'
        }

        It 'UA-22 is Ineligible for several packages of the name' {
            Add-Package $script:Package (New-Manifest)
            Add-Package (New-Package -Version '2.0.0.0') (New-Manifest)
            Test-SwUninstallStoreEligibility -PackageFullName $script:Full | Should -BeExactly 'Ineligible'
        }

        It 'UA-22 is Ineligible when the package query fails' {
            Mock Get-AppxPackage { throw 'store failed' }
            Test-SwUninstallStoreEligibility -PackageFullName $script:Full | Should -BeExactly 'Ineligible'
        }

        It 'UA-22 is Ineligible for a package that is now <Label>' -ForEach @(
            @{ Label = 'a framework'; Extra = @{ IsFramework = $true } }
            @{ Label = 'signed as a system package'; Extra = @{ SignatureKind = 'System' } }
            @{ Label = 'not removable'; Extra = @{ NonRemovable = $true } }
        ) {
            Add-Package (New-Package -Extra $Extra) (New-Manifest)
            Test-SwUninstallStoreEligibility -PackageFullName $script:Full | Should -BeExactly 'Ineligible'
        }

        It 'UA-22 reads the manifest again and is Ineligible when it now names external content' {
            Add-Package $script:Package (New-Manifest)
            @((Get-Inventory).Programs).Count | Should -Be 1
            $script:Manifests[$script:Full] = New-Manifest -External 'true' -Prefixed
            Test-SwUninstallStoreEligibility -PackageFullName $script:Full | Should -BeExactly 'Ineligible'
        }

        It 'UA-6 UA-22 lists a package whose manifest cannot be read and is Ineligible for it' {
            Add-Package $script:Package $null
            $programs = @((Get-Inventory).Programs)
            $programs.Count | Should -Be 1
            $programs[0].PackageFullName | Should -BeExactly $script:Full
            Test-SwUninstallStoreEligibility -PackageFullName $script:Full | Should -BeExactly 'Ineligible'
        }

        It 'UA-22 is Ineligible when the manifest of a listed package can no longer be read' {
            Add-Package $script:Package (New-Manifest)
            @((Get-Inventory).Programs).Count | Should -Be 1
            $script:Manifests.Remove($script:Full)
            Test-SwUninstallStoreEligibility -PackageFullName $script:Full | Should -BeExactly 'Ineligible'
        }

        It 'UA-22 is Ineligible for a package that hosts Sweepr' {
            $script:HostPaths = @((Join-Path $script:Package.InstallLocation 'pwsh.exe'))
            Add-Package $script:Package (New-Manifest)
            Test-SwUninstallStoreEligibility -PackageFullName $script:Full | Should -BeExactly 'Ineligible'
        }

        It 'UA-22 only reads' {
            Add-Package $script:Package (New-Manifest)
            [void](Test-SwUninstallStoreEligibility -PackageFullName $script:Full)
            Should -Invoke Remove-AppxPackage -Times 0 -Exactly
        }
    }
}
