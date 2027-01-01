# Sweepr - tests for the judgement of folders in lib\uninstall\inventory.ps1: Test-SwUninstallFolderName (the class of a
# folder from its text) and Get-SwUninstallOwnership (which entries of the system claim which folders).
#
# Seams used with Mock: Get-SwUninstallSystemFolder, Get-SwUninstallUserFolders, Read-SwRegistryKey (a table of keys),
# Get-SwUninstallOtherUserEntries, Get-SwUninstallServicePaths, Get-AppxPackage, Get-AppxPackageManifest. The environment
# variables of the folder rules are set for each test and put back.
#
# Platform notes:
#   - No test needs real Windows. The Windows paths of the folder class tests are passed as text; the rules for them do not
#     read the file system.

BeforeDiscovery {
    $script:BlockedNames = @('Program Files', 'Program Files (x86)', 'ProgramData', 'AppData', 'Local', 'LocalLow', 'Roaming', 'Programs', 'Windows',
        'Package Cache', 'Installer', 'Common Files', 'Temp', 'WindowsApps', 'InstallShield Installation Information', 'Uninstall Information',
        'Downloaded Installations', 'Microsoft', 'Microsoft Games', 'Common', 'Clients', 'Downloads', 'Desktop', 'Documents', 'Pictures', 'Music',
        'Videos', 'Internet Explorer', 'Windows NT', 'Windows Defender', 'Windows Mail', 'Windows Media Player', 'Windows Photo Viewer',
        'Reference Assemblies', 'winsxs', 'DirectX', 'DirectXRedist')
    $script:FolderVariables = @('USERPROFILE', 'PUBLIC', 'APPDATA', 'LOCALAPPDATA', 'ProgramData', 'ProgramFiles', 'ProgramFiles(x86)', 'ProgramW6432',
        'CommonProgramFiles', 'CommonProgramFiles(x86)', 'windir', 'OneDrive', 'OneDriveConsumer', 'OneDriveCommercial')
    $script:Blocked = @(
        @{ Path = 'C:\'; Why = 'a drive root' }
        @{ Path = 'D:\'; Why = 'another drive root' }
        @{ Path = 'relative\App'; Why = 'a relative path' }
        @{ Path = '\\server\share\App'; Why = 'a network path' }
        @{ Path = 'C:\Apps\..\App'; Why = 'a path with two dots' }
        @{ Path = 'C:\Apps \App'; Why = 'a segment ending in a space' }
        @{ Path = 'D:\apps\PROGRAM FILES'; Why = 'a blocked name in another case' }
        @{ Path = 'C:\Windows'; Why = 'the Windows folder' }
        @{ Path = 'D:\Windows'; Why = 'a Windows folder on another drive' }
        @{ Path = 'c:\windows\Contoso\App'; Why = 'a folder under the Windows folder' }
        @{ Path = 'D:\Windows\System32\X'; Why = 'a folder under a Windows folder on another drive' }
        @{ Path = 'e:\WINDOWS\Contoso'; Why = 'the same in another case' }
        @{ Path = 'C:\Users'; Why = 'the folder of the profiles' }
        @{ Path = 'C:\Users\Max'; Why = 'the own profile' }
        @{ Path = 'D:\Users\Someone'; Why = 'two segments under Users' }
        @{ Path = 'C:\Users\Other\AppData\Local\Programs\Contoso'; Why = 'a folder in another profile' }
        @{ Path = 'C:\Users\MaxX\Tools\Contoso'; Why = 'a profile that only starts like the own one' }
        @{ Path = 'C:\Users\Public\Games\Contoso'; Why = 'a folder in the public profile' }
        @{ Path = 'C:\Users\Max\Favorites'; Why = 'Favorites directly in the profile' }
        @{ Path = 'C:\Users\Max\Saved Games'; Why = 'Saved Games directly in the profile' }
        @{ Path = 'C:\Users\Max\Contacts'; Why = 'Contacts directly in the profile' }
        @{ Path = 'C:\Users\Max\Links'; Why = 'Links directly in the profile' }
        @{ Path = 'C:\Users\Max\Searches'; Why = 'Searches directly in the profile' }
        @{ Path = 'C:\Users\Max\3D Objects'; Why = '3D Objects directly in the profile' }
        @{ Path = 'D:\Redirected\Docs'; Why = 'a redirected user folder' }
        @{ Path = 'C:\Users\Max\OneDrive'; Why = 'the OneDrive folder' }
        @{ Path = 'C:\Users\Max\AppData\Roaming'; Why = 'Roaming, checked before the class Unclear' }
        @{ Path = 'C:\ProgramData\Microsoft'; Why = 'a blocked name under ProgramData' }
        @{ Path = 'D:\SteamLibrary\steamapps\common'; Why = 'the common folder of a Steam library' }
    )
    $script:Unclear = @(
        'C:\Users\Max\Documents\Contoso', 'D:\Redirected\Docs\Contoso', 'C:\Users\Max\OneDrive\Contoso', 'C:\Users\Max\AppData\Roaming\Contoso',
        'C:\Users\Max\AppData\Local\Contoso', 'C:\Users\Max\AppData\LocalLow\Contoso', 'c:\users\max\appdata\roaming\Contoso', 'C:\ProgramData\Contoso',
        'D:\SteamLibrary\steamapps', 'D:\SteamLibrary\steamapps\workshop\content'
    )
    $script:Candidates = @(
        'C:\Program Files\Contoso', 'C:\Program Files (x86)\Contoso', 'D:\Games\Contoso', 'C:\Users\Max\AppData\Local\Programs\Contoso',
        'C:\Users\Max\AppData\Local\Programs\Contoso\bin', 'C:\Users\Max\Tools\Contoso', 'C:\Users\Max\Tools\Favorites', 'D:\SteamLibrary\steamapps\common\Spiel',
        'D:\SteamLibrary\steamapps\common\Spiel\bin', 'C:\WindowsTools\Contoso', 'C:\Apps\Contoso',
        'D:\WindowsTools\X', 'D:\Tools\Windows\X'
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

    $script:VariableNames = @('USERPROFILE', 'PUBLIC', 'APPDATA', 'LOCALAPPDATA', 'ProgramData', 'ProgramFiles', 'ProgramFiles(x86)', 'ProgramW6432',
        'CommonProgramFiles', 'CommonProgramFiles(x86)', 'windir', 'OneDrive', 'OneDriveConsumer', 'OneDriveCommercial')
    $script:Saved = @{}
    foreach ($name in $script:VariableNames) { $script:Saved[$name] = [System.Environment]::GetEnvironmentVariable($name) }
    function script:Set-TestVariable([string]$Name, $Value) {
        if ($null -eq $Value) { $Value = [NullString]::Value }
        [System.Environment]::SetEnvironmentVariable($Name, $Value)
    }
    function script:Set-FolderEnvironment {
        $values = @{
            'USERPROFILE' = 'C:\Users\Max'; 'PUBLIC' = 'C:\Users\Public'; 'APPDATA' = 'C:\Users\Max\AppData\Roaming'
            'LOCALAPPDATA' = 'C:\Users\Max\AppData\Local'; 'ProgramData' = 'C:\ProgramData'; 'ProgramFiles' = 'C:\Program Files'
            'ProgramFiles(x86)' = 'C:\Program Files (x86)'; 'ProgramW6432' = 'C:\Program Files'; 'CommonProgramFiles' = 'C:\Program Files\Common Files'
            'CommonProgramFiles(x86)' = 'C:\Program Files (x86)\Common Files'; 'windir' = 'C:\Windows'; 'OneDrive' = 'C:\Users\Max\OneDrive'
            'OneDriveConsumer' = 'C:\Users\Max\OneDrive'; 'OneDriveCommercial' = $null
        }
        foreach ($name in $values.Keys) { Set-TestVariable $name $values[$name] }
    }
    function script:Restore-FolderEnvironment {
        foreach ($name in $script:VariableNames) { Set-TestVariable $name $script:Saved[$name] }
    }

    # ---- fake registry ----
    $script:RootPaths = @{
        HKLM = 'LocalMachine|SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
        WOW  = 'LocalMachine|SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
        HKCU = 'CurrentUser|SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    }
    $script:KeyRoot = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    function script:Add-Entry([string]$KeyName, [hashtable]$Values, [string]$Root = 'HKLM') {
        $script:Entries[$script:RootPaths[$Root] + '\' + $KeyName] = $Values
    }
    function script:Read-Fake([string]$Hive, [string]$Path) {
        $id = $Hive + '|' + $Path
        if (@($script:RootPaths.Values) -contains $id) {
            $names = @($script:Entries.Keys | Where-Object { $_.StartsWith($id + '\', [System.StringComparison]::OrdinalIgnoreCase) } |
                    ForEach-Object { $_.Substring($id.Length + 1) })
            return [pscustomobject]@{ Values = @(); SubKeyNames = [string[]]$names }
        }
        $values = $script:Entries[$id]
        if ($null -eq $values) { return $null }
        $list = @()
        foreach ($name in $values.Keys) {
            $kind = 'String'
            if ($values[$name] -is [int]) { $kind = 'DWord' }
            $list += [pscustomobject]@{ Name = $name; Kind = $kind; Data = $values[$name] }
        }
        [pscustomobject]@{ Values = $list; SubKeyNames = [string[]]@() }
    }
    function script:New-EntriesResult($Entries, [bool]$Complete = $true) {
        [pscustomobject]@{ Entries = @($Entries); Complete = $Complete; RootsRead = 1 }
    }
    function script:Get-Entry($Ownership, [string]$KeyPath) { @($Ownership.Entries | Where-Object { $_.KeyPath -eq $KeyPath }) }
    function script:Get-Folders($Ownership, [string]$KeyName) {
        @((Get-Entry $Ownership ($script:KeyRoot + '\' + $KeyName)) | ForEach-Object { $_.Folders } | Sort-Object)
    }
    function script:New-File([string]$Path) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, 'x')
        $Path
    }
}

Describe 'Uninstall inventory: folder class (UB-19)' {
    BeforeEach {
        Set-FolderEnvironment
        Mock Get-SwUninstallSystemFolder { 'C:\Windows\System32' }
        Mock Get-SwUninstallUserFolders {
            'C:\Users\Max\Documents'; 'C:\Users\Max\Desktop'; 'C:\Users\Max\Downloads'; 'C:\Users\Max\Pictures'; 'C:\Users\Max\Music'
            'C:\Users\Max\Videos'; 'C:\Users\Max\OneDrive'; 'D:\Redirected\Docs'
        }
    }
    AfterEach { Restore-FolderEnvironment }

    It 'UB-19 blocks <Why>: <Path>' -ForEach $script:Blocked {
        Test-SwUninstallFolderName -Path $Path | Should -BeExactly 'Blocked'
    }

    It 'UB-19 blocks a folder with the last name <_>' -ForEach $script:BlockedNames {
        Test-SwUninstallFolderName -Path ('D:\Apps\' + $_) | Should -BeExactly 'Blocked'
    }

    It 'UB-19 takes the Windows folder from the system folder' {
        Mock Get-SwUninstallSystemFolder { 'E:\Win\System32' }
        Test-SwUninstallFolderName -Path 'E:\Win\Contoso' | Should -BeExactly 'Blocked'
        Test-SwUninstallFolderName -Path 'E:\Win' | Should -BeExactly 'Blocked'
    }

    It 'UB-19 blocks the folder named by <_>' -ForEach $script:FolderVariables {
        Set-TestVariable $_ 'D:\Env\Named'
        Test-SwUninstallFolderName -Path 'D:\Env\Named' | Should -BeExactly 'Blocked'
        Test-SwUninstallFolderName -Path 'd:\env\named' | Should -BeExactly 'Blocked'
    }

    It 'UB-19 gives Unclear for <_>' -ForEach $script:Unclear {
        Test-SwUninstallFolderName -Path $_ | Should -BeExactly 'Unclear'
    }

    It 'UB-19 gives Candidate for <_>' -ForEach $script:Candidates {
        Test-SwUninstallFolderName -Path $_ | Should -BeExactly 'Candidate'
    }
}

Describe 'Uninstall inventory: claims on folders (UB-20)' {
    BeforeEach {
        $script:Entries = [ordered]@{}
        $script:Packages = @()
        $script:OtherEntries = @()
        $script:OtherComplete = $true
        $script:Services = @()
        Mock Read-SwRegistryKey { Read-Fake -Hive $Hive -Path $Path }
        Mock Get-SwUninstallOtherUserEntries { New-EntriesResult $script:OtherEntries $script:OtherComplete }
        Mock Get-SwUninstallServicePaths { $script:Services }
        Mock Get-AppxPackage { $script:Packages }
        Mock Get-AppxPackageManifest { throw 'no manifest' }
        Mock Get-SwUninstallSystemFolder { 'C:\Windows\System32' }
        Mock Get-SwUninstallUserFolders { }
    }

    Context 'entries' {
        It 'UB-20 lists hidden, updating and protected registry entries too' {
            Add-Entry 'Hidden' @{ DisplayName = 'Hidden'; SystemComponent = 1 }
            Add-Entry 'Update' @{ DisplayName = 'Update'; ReleaseType = 'Update' }
            Add-Entry 'Edge' @{ DisplayName = 'Microsoft Edge' }
            Add-Entry 'User' @{ DisplayName = 'User' } 'HKCU'
            $ownership = Get-SwUninstallOwnership
            foreach ($name in 'Hidden', 'Update', 'Edge') { @(Get-Entry $ownership ($script:KeyRoot + '\' + $name)).Count | Should -Be 1 -Because $name }
            @(Get-Entry $ownership 'HKEY_CURRENT_USER\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\User').Count | Should -Be 1
        }

        It 'UB-20 lists the entries of other loaded users with their folders' {
            $key = 'HKEY_USERS\S-1-5-21-1-2-3-1001\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Other'
            $script:OtherEntries = @([pscustomobject]@{ KeyPath = $key; KeyName = 'Other'; Values = @{ DisplayName = 'Other'; InstallLocation = 'D:\Shared\Other' } })
            $entry = @(Get-Entry (Get-SwUninstallOwnership) $key)
            $entry.Count | Should -Be 1
            @($entry[0].Folders) | Should -Be @('D:\Shared\Other')
        }

        It 'UB-20 lists a package with the key package: and its install folder' {
            $script:Packages = @([pscustomobject]@{ Name = 'Contoso.App'; PackageFullName = 'Contoso.App_1_x64__a'; Version = '1'; Publisher = 'CN=C'
                    InstallLocation = 'D:\Apps\Pkg'; IsFramework = $true; SignatureKind = 'System' })
            $entry = @(Get-Entry (Get-SwUninstallOwnership) 'package:Contoso.App_1_x64__a')
            $entry.Count | Should -Be 1
            @($entry[0].Folders) | Should -Be @('D:\Apps\Pkg')
        }

        It 'UB-20 lists a service with the key service: and the folder of its image' {
            $script:Services = @([pscustomobject]@{ Name = 'ContosoSvc'; ImagePath = '"D:\Tools\Svc\service.exe" -k run' })
            $entry = @(Get-Entry (Get-SwUninstallOwnership) 'service:ContosoSvc')
            $entry.Count | Should -Be 1
            @($entry[0].Folders) | Should -Contain 'D:\Tools\Svc'
        }

        It 'UB-20 gives the three command texts with expanded environment variables' {
            $old = $env:SWEEPR_TEST_ROOT
            try {
                $env:SWEEPR_TEST_ROOT = 'D:\Tools'
                Add-Entry 'App' @{ DisplayName = 'App'; UninstallString = '%SWEEPR_TEST_ROOT%\A\u.exe'; QuietUninstallString = '%SWEEPR_TEST_ROOT%\B\q.exe /S'
                    DisplayIcon = '%SWEEPR_TEST_ROOT%\C\i.ico,0' }
                $texts = @(@(Get-Entry (Get-SwUninstallOwnership) ($script:KeyRoot + '\App'))[0].Texts)
                $texts | Should -Contain 'D:\Tools\A\u.exe'
                $texts | Should -Contain 'D:\Tools\B\q.exe /S'
                $texts | Should -Contain 'D:\Tools\C\i.ico,0'
            }
            finally { $env:SWEEPR_TEST_ROOT = $old }
        }

        It 'UB-20 reads again at every call' {
            Add-Entry 'App' @{ DisplayName = 'App' }
            @((Get-SwUninstallOwnership).Entries).Count | Should -Be 1
            Add-Entry 'Later' @{ DisplayName = 'Later' }
            @((Get-SwUninstallOwnership).Entries).Count | Should -Be 2
        }
    }

    Context 'folders' {
        It 'UB-20 takes the cleaned install folder' {
            Add-Entry 'App' @{ DisplayName = 'App'; InstallLocation = '"D:/Tools/App/"' }
            Get-Folders (Get-SwUninstallOwnership) 'App' | Should -Be @('D:\Tools\App')
        }

        It 'UB-20 takes the folder of a program file named in a command, also when the file does not exist' {
            Add-Entry 'App' @{ DisplayName = 'App'; UninstallString = 'rundll32 D:\Tools\X\un.dll,Del' }
            Get-Folders (Get-SwUninstallOwnership) 'App' | Should -Contain 'D:\Tools\X'
        }

        It 'UB-20 takes the folder of an unquoted path with a space that ends in <_>' -ForEach @('.exe', '.com', '.bat', '.cmd', '.dll', '.sys') {
            Add-Entry 'App' @{ DisplayName = 'App'; UninstallString = ('D:\Contoso Tools\App Dir\a' + $_ + ' /x') }
            Get-Folders (Get-SwUninstallOwnership) 'App' | Should -Contain 'D:\Contoso Tools\App Dir'
        }

        It 'UB-20 reads a quoted path up to the quote' {
            Add-Entry 'App' @{ DisplayName = 'App'; DisplayIcon = '"D:\A B\x.exe",0' }
            Get-Folders (Get-SwUninstallOwnership) 'App' | Should -Contain 'D:\A B'
        }

        It 'UB-20 takes every path of a command' {
            Add-Entry 'App' @{ DisplayName = 'App'; UninstallString = '"D:\Host\run.exe" /remove D:\Data\Plugin\p.dll' }
            $folders = @(Get-Folders (Get-SwUninstallOwnership) 'App')
            $folders | Should -Contain 'D:\Host'
            $folders | Should -Contain 'D:\Data\Plugin'
        }

        It 'UB-20 takes the folder of an existing file without a known ending' {
            # TestDrive lies in the user profile on Windows; its class is not what this test is about.
            Mock Test-SwUninstallFolderName { 'Candidate' }
            $file = New-File (Join-Path (Join-Path $TestDrive 'plain') 'run')
            Add-Entry 'App' @{ DisplayName = 'App'; UninstallString = $file + ' --remove' }
            Get-Folders (Get-SwUninstallOwnership) 'App' | Should -Contain (Split-Path -Parent $file)
        }

        It 'UB-20 takes an existing folder named in a command' {
            Mock Test-SwUninstallFolderName { 'Candidate' }
            $folder = Join-Path $TestDrive 'named-folder'
            [void][System.IO.Directory]::CreateDirectory($folder)
            Add-Entry 'App' @{ DisplayName = 'App'; UninstallString = 'C:\Windows\System32\cmd.exe /d ' + $folder }
            Get-Folders (Get-SwUninstallOwnership) 'App' | Should -Contain $folder
        }

        It 'UB-20 reads the paths of this host in a command and in a service image, also without the file' {
            # On Linux these paths start with a slash, on Windows with a drive.
            Mock Test-SwUninstallFolderName { 'Candidate' }
            $base = Join-Path $TestDrive 'host-paths'
            $tool = Join-Path (Join-Path $base 'Missing') 'tool.exe'
            $service = Join-Path (Join-Path $base 'Service') 'service.exe'
            Add-Entry 'App' @{ DisplayName = 'App'; UninstallString = '"' + $tool + '" /x' }
            $script:Services = @([pscustomobject]@{ Name = 'ContosoSvc'; ImagePath = '"' + $service + '" -k run' })
            $ownership = Get-SwUninstallOwnership
            Get-Folders $ownership 'App' | Should -Contain (Split-Path -Parent $tool)
            @(@(Get-Entry $ownership 'service:ContosoSvc')[0].Folders) | Should -Contain (Split-Path -Parent $service)
        }

        It 'UB-20 does not list a folder that is Blocked' {
            Add-Entry 'Msi' @{ DisplayName = 'Msi'; InstallLocation = 'C:\Program Files'; UninstallString = 'C:\Windows\System32\msiexec.exe /x{11111111-2222-3333-4444-555555555555}' }
            @(Get-Folders (Get-SwUninstallOwnership) 'Msi').Count | Should -Be 0
        }
    }

    Context 'variables of machine entries (UB-1a)' {
        BeforeEach {
            $script:SavedWindir = $env:windir
            $env:windir = 'D:\FromProcess'
            Mock Get-SwUninstallMachineVariable { if ($Name -eq 'windir') { 'D:\FromMachine' } }
        }
        AfterEach {
            if ($null -eq $script:SavedWindir) { [System.Environment]::SetEnvironmentVariable('windir', [NullString]::Value) }
            else { $env:windir = $script:SavedWindir }
        }

        It 'UB-20 UB-1a claims the process and the machine reading of <_> of a machine entry' -ForEach @('UninstallString', 'QuietUninstallString', 'DisplayIcon') {
            Add-Entry 'App' @{ DisplayName = 'App'; $_ = '%windir%\Tool\u.exe' }
            $entry = @(Get-Entry (Get-SwUninstallOwnership) ($script:KeyRoot + '\App'))[0]
            @($entry.Folders) | Should -Contain 'D:\FromProcess\Tool'
            @($entry.Folders) | Should -Contain 'D:\FromMachine\Tool'
            @($entry.Texts) | Should -Contain 'D:\FromProcess\Tool\u.exe'
            @($entry.Texts) | Should -Contain 'D:\FromMachine\Tool\u.exe'
        }

        It 'UB-20 UB-1a claims the process and the machine reading of a service image' {
            $script:Services = @([pscustomobject]@{ Name = 'ContosoSvc'; ImagePath = '%windir%\Tool\svc.exe -k run' })
            $entry = @(Get-Entry (Get-SwUninstallOwnership) 'service:ContosoSvc')[0]
            @($entry.Folders) | Should -Contain 'D:\FromProcess\Tool'
            @($entry.Folders) | Should -Contain 'D:\FromMachine\Tool'
        }
    }

    Context 'typed and final spelling' {
        BeforeEach {
            # Blocked is judged elsewhere; the folders lie in TestDrive, which is in the user profile on Windows.
            Mock Test-SwUninstallFolderName { 'Candidate' }
            $script:Final = @{}
            Mock Resolve-SwSafePath { if ($script:Final.ContainsKey($Path)) { $script:Final[$Path] } else { $Path } }
            $base = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $script:Alias = Join-Path $base 'VENDOR~1'
            $script:Real = Join-Path $base 'Vendor'
            [void](New-File (Join-Path $script:Alias 'unins.exe'))
            [void](New-File (Join-Path $script:Real 'unins.exe'))
            $script:Final[$script:Alias] = $script:Real
            function script:Add-Source([string]$Source, [string]$Folder) {
                $file = Join-Path $Folder 'unins.exe'
                switch ($Source) {
                    'an install location' { Add-Entry 'App' @{ DisplayName = 'App'; InstallLocation = $Folder }; $script:KeyRoot + '\App' }
                    'a command' { Add-Entry 'App' @{ DisplayName = 'App'; UninstallString = '"' + $file + '" /x' }; $script:KeyRoot + '\App' }
                    'a service image' { $script:Services = @([pscustomobject]@{ Name = 'Svc'; ImagePath = '"' + $file + '"' }); 'service:Svc' }
                    'a package' {
                        $script:Packages = @([pscustomobject]@{ Name = 'Contoso.App'; PackageFullName = 'Contoso.App_1_x64__a'; Version = '1'; Publisher = 'CN=C'
                                InstallLocation = $Folder })
                        'package:Contoso.App_1_x64__a'
                    }
                }
            }
        }

        It 'UB-20 lists the folder of <_> in the typed and in the final spelling' -ForEach @('an install location', 'a command', 'a service image', 'a package') {
            $key = Add-Source $_ $script:Alias
            $ownership = Get-SwUninstallOwnership
            $folders = @(@(Get-Entry $ownership $key)[0].Folders)
            $folders | Should -Contain $script:Alias
            $folders | Should -Contain $script:Real
            $ownership.Complete | Should -BeTrue
        }

        It 'UB-20 is incomplete when the existing folder of <_> cannot be resolved' -ForEach @('an install location', 'a command', 'a service image') {
            [void](Add-Source $_ $script:Alias)
            $script:Final[$script:Alias] = $null
            (Get-SwUninstallOwnership).Complete | Should -BeFalse
        }

        It 'UB-20 keeps the typed folder of a package that cannot be resolved and stays complete' {
            $key = Add-Source 'a package' $script:Alias
            $script:Final[$script:Alias] = $null
            $ownership = Get-SwUninstallOwnership
            $ownership.Complete | Should -BeTrue
            @(@(Get-Entry $ownership $key)[0].Folders) | Should -Be @($script:Alias)
        }

        It 'UB-20 stays incomplete when a registry entry names the unresolvable folder of a package too' {
            [void](Add-Source 'a package' $script:Alias)
            [void](Add-Source 'an install location' $script:Alias)
            $script:Final[$script:Alias] = $null
            (Get-SwUninstallOwnership).Complete | Should -BeFalse
        }

        It 'UB-19 UB-20 stays complete when <_> names a blocked folder of another profile that cannot be resolved' -ForEach @('an install location', 'a command', 'a service image') {
            $foreign = Join-Path (Join-Path (Join-Path (Split-Path -Parent $script:Alias) 'Users') 'Someone') 'App'
            [void](New-File (Join-Path $foreign 'unins.exe'))
            $script:Foreign = $foreign
            Mock Test-SwUninstallFolderName { if ($Path -eq $script:Foreign) { 'Blocked' } else { 'Candidate' } }
            $script:Final[$foreign] = $null
            $key = Add-Source $_ $foreign
            $ownership = Get-SwUninstallOwnership
            $ownership.Complete | Should -BeTrue
            @(@(Get-Entry $ownership $key)[0].Folders) | Should -Not -Contain $foreign
        }

        It 'UB-20 stays complete for a folder that does not exist' {
            # The resolver gives a missing path back as it is; $null means that an existing one cannot be resolved.
            $gone = Join-Path $TestDrive 'not-there'
            Add-Entry 'App' @{ DisplayName = 'App'; InstallLocation = $gone }
            $ownership = Get-SwUninstallOwnership
            $ownership.Complete | Should -BeTrue
            Get-Folders $ownership 'App' | Should -Contain $gone
        }

        It 'UB-20 resolves a folder named by several entries only once' {
            Add-Entry 'One' @{ DisplayName = 'One'; InstallLocation = $script:Real }
            Add-Entry 'Two' @{ DisplayName = 'Two'; InstallLocation = $script:Real }
            Add-Entry 'Three' @{ DisplayName = 'Three'; UninstallString = '"' + (Join-Path $script:Real 'unins.exe') + '"' }
            [void](Get-SwUninstallOwnership)
            Should -Invoke Resolve-SwSafePath -ParameterFilter { $Path -eq $script:Real } -Times 1 -Exactly
        }
    }

    Context 'unknown locations' {
        It 'UB-20 has no unknown location when every entry names a folder' {
            Add-Entry 'A' @{ DisplayName = 'A'; InstallLocation = 'D:\Tools\A' }
            Add-Entry 'B' @{ DisplayName = 'B'; UninstallString = 'D:\Tools\B\un.exe' }
            (Get-SwUninstallOwnership).HasUnknownLocation | Should -BeFalse
        }

        It 'UB-20 has an unknown location for an MSI entry without an install folder' {
            Add-Entry 'Msi' @{ DisplayName = 'Msi'; UninstallString = 'MsiExec.exe /X{11111111-2222-3333-4444-555555555555}' }
            (Get-SwUninstallOwnership).HasUnknownLocation | Should -BeTrue
        }

        It 'UB-20 has an unknown location when the only folder is Blocked' {
            Add-Entry 'A' @{ DisplayName = 'A'; InstallLocation = 'C:\Program Files' }
            (Get-SwUninstallOwnership).HasUnknownLocation | Should -BeTrue
        }

        It 'UB-20 counts the entries of other users' {
            $script:OtherEntries = @([pscustomobject]@{ KeyPath = 'HKEY_USERS\S-1-5-21-1\X'; KeyName = 'X'; Values = @{ DisplayName = 'X' } })
            (Get-SwUninstallOwnership).HasUnknownLocation | Should -BeTrue
        }

        It 'UB-20 does not count <Label>' -ForEach @(
            @{ Label = 'a protected entry'; Values = @{ DisplayName = 'Microsoft Edge' } }
            @{ Label = 'an entry with a parent'; Values = @{ DisplayName = 'Patch'; ParentKeyName = 'Parent' } }
            @{ Label = 'an update'; Values = @{ DisplayName = 'Patch'; ReleaseType = 'Security Update' } }
            @{ Label = 'a hotfix'; Values = @{ DisplayName = 'Patch'; ReleaseType = 'Hotfix' } }
            @{ Label = 'an entry without DisplayName'; Values = @{ Publisher = 'Contoso' } }
        ) {
            Add-Entry 'E' $Values
            (Get-SwUninstallOwnership).HasUnknownLocation | Should -BeFalse
        }

        It 'UB-20 does not count packages and services' {
            $script:Packages = @([pscustomobject]@{ Name = 'Contoso.App'; PackageFullName = 'Contoso.App_1_x64__a'; Version = '1'; Publisher = 'CN=C'; InstallLocation = $null })
            $script:Services = @([pscustomobject]@{ Name = 'Svc'; ImagePath = 'C:\Windows\System32\svchost.exe -k netsvcs' })
            (Get-SwUninstallOwnership).HasUnknownLocation | Should -BeFalse
        }
    }

    Context 'completeness' {
        It 'UB-20 is complete when everything was read' {
            Add-Entry 'A' @{ DisplayName = 'A'; InstallLocation = 'D:\Tools\A' }
            (Get-SwUninstallOwnership).Complete | Should -BeTrue
        }

        It 'UB-20 is incomplete when the registry cannot be read' {
            Mock Read-SwRegistryKey { if ($Hive -eq 'CurrentUser') { throw 'denied' } else { Read-Fake -Hive $Hive -Path $Path } }
            (Get-SwUninstallOwnership).Complete | Should -BeFalse
        }

        It 'UB-20 is incomplete when the hive of another user cannot be read' {
            $script:OtherComplete = $false
            (Get-SwUninstallOwnership).Complete | Should -BeFalse
        }

        It 'UB-20 is incomplete when the store cannot be read' {
            Mock Get-AppxPackage { throw 'store failed' }
            (Get-SwUninstallOwnership).Complete | Should -BeFalse
        }

        It 'UB-20 is incomplete for an install folder that cannot be understood' {
            Add-Entry 'A' @{ DisplayName = 'A'; InstallLocation = 'App' }
            (Get-SwUninstallOwnership).Complete | Should -BeFalse
        }

        It 'UB-20 stays complete for <Label>' -ForEach @(
            @{ Label = 'a network folder'; Value = '\\server\share\App' }
            @{ Label = 'a drive root'; Value = 'D:\' }
            @{ Label = 'an empty install folder'; Value = '' }
        ) {
            Add-Entry 'A' @{ DisplayName = 'A'; InstallLocation = $Value }
            (Get-SwUninstallOwnership).Complete | Should -BeTrue
        }

        It 'UB-20 is incomplete for a package with an install folder that cannot be understood' {
            $script:Packages = @([pscustomobject]@{ Name = 'Contoso.App'; PackageFullName = 'Contoso.App_1_x64__a'; Version = '1'; Publisher = 'CN=C'
                    InstallLocation = 'relative\folder' })
            (Get-SwUninstallOwnership).Complete | Should -BeFalse
        }

        It 'UB-20 stays complete for a package with <Label>' -ForEach @(
            @{ Label = 'a valid install folder'; Value = 'D:\Apps\Pkg' }
            @{ Label = 'a network folder'; Value = '\\server\share\Pkg' }
            @{ Label = 'a drive root'; Value = 'D:\' }
            @{ Label = 'an empty install folder'; Value = '' }
            @{ Label = 'no install folder'; Value = $null }
        ) {
            $script:Packages = @([pscustomobject]@{ Name = 'Contoso.App'; PackageFullName = 'Contoso.App_1_x64__a'; Version = '1'; Publisher = 'CN=C'
                    InstallLocation = $Value })
            (Get-SwUninstallOwnership).Complete | Should -BeTrue
        }
    }
}

Describe 'Uninstall inventory: another installation of the run whose folder cannot be resolved' {
    BeforeEach {
        $script:Config = @{ ConfigPath = (Join-Path $TestDrive 'config'); CachePath = (Join-Path $TestDrive 'cache'); WhitelistFile = '' }
        $script:Folder = Join-Path $TestDrive 'left'
        $script:Other = Join-Path $TestDrive 'other'
        foreach ($file in (Join-Path $script:Folder 'uninstall.exe'), (Join-Path $script:Other 'log.txt'), (Join-Path (Join-Path $script:Folder 'plugin') 'log.txt')) {
            [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($file))
            [System.IO.File]::WriteAllText($file, 'x')
        }
        Mock Get-SwUninstallEntryState { 'Gone' }
        Mock Get-SwUninstallOwnership { [pscustomobject]@{ Complete = $true; HasUnknownLocation = $false; Entries = @() } }
        Mock Get-SwUninstallProcessTable { [pscustomobject]@{ ProcessId = 1; ParentProcessId = 0; CreationDate = [datetime]::Now; Name = 'idle.exe'; ExecutablePath = 'C:\Windows\idle.exe' } }
        # TestDrive lies under AppData on Windows and would not be a candidate.
        Mock Test-SwUninstallFolderName { 'Candidate' }
        Mock Test-SwUninstallFixedDrive { $true }
        Mock Resolve-SwSafePath { if ($Path -ne $script:Unresolvable) { $Path } }

        # The row for a removed program, next to a program of the same run that stays installed.
        function script:Get-RowBeside([string]$Source, [string]$Location) {
            $script:Unresolvable = $Location
            $removed = [pscustomobject]@{ Name = 'App'; Source = 'Registry'; InstallLocation = $script:Folder; MergedKeys = @('HKEY_LOCAL_MACHINE\App'); OwnsFolder = $true }
            $other = [pscustomobject]@{ Name = 'Other'; Source = $Source; InstallLocation = $Location; MergedKeys = @(); OwnsFolder = $false }
            Get-SwUninstallFolderReport -Outcomes @(
                [pscustomobject]@{ Program = $removed; Result = [pscustomobject]@{ Result = 'Removed'; RestartNeeded = $false } }
                [pscustomobject]@{ Program = $other; Result = [pscustomobject]@{ Result = 'StillInstalled'; RestartNeeded = $false } })
        }
    }

    It 'still names the folder as left behind when a store package lies elsewhere' {
        $row = Get-RowBeside 'WindowsStore' $script:Other
        $row.Status | Should -BeExactly 'LeftBehind'
        $row.Reason | Should -BeExactly ''
    }

    It 'compares the folder of a store package as typed' {
        $row = Get-RowBeside 'WindowsStore' (Join-Path $script:Folder 'plugin')
        $row.Reason | Should -BeExactly 'another installation inside or above'
    }

    It 'holds the folder back when the other program is a registry program' {
        $row = Get-RowBeside 'Registry' $script:Other
        $row.Status | Should -BeExactly 'CheckYourself'
        $row.Reason | Should -BeExactly 'another installation inside or above'
    }
}
