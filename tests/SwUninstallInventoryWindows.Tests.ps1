# Sweepr - checks of lib\uninstall\inventory.ps1 that need real Windows: the registry, the store, the process table, the
# session and junctions. Everything is skipped on other hosts.
#
# The tests write only below their own key HKCU:\Software\SweeprTest_<random> and remove it again. The store, the machine
# registry and the processes are only read; the processes started here are PowerShell processes of the test itself.

BeforeDiscovery {
    $script:OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:InventoryScript = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'inventory.ps1')
    . $script:InventoryScript
    $script:DefaultRoots = $script:SwUninstallRegistryRoots
}

Describe 'Uninstall inventory on Windows: registry (W-1)' -Skip:(-not $script:OnWindows) {
    BeforeAll {
        $script:TestKey = 'Software\SweeprTest_' + [guid]::NewGuid().ToString('N')
        $script:Uninstall = $script:TestKey + '\Uninstall'
        $script:Root = 'HKEY_CURRENT_USER\' + $script:Uninstall
        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($script:Uninstall + '\Types')
        try {
            $key.SetValue('', 'default text', [Microsoft.Win32.RegistryValueKind]::String)
            $key.SetValue('DisplayName', 'Contoso Types', [Microsoft.Win32.RegistryValueKind]::String)
            $key.SetValue('UninstallString', '%SystemRoot%\Contoso\u.exe', [Microsoft.Win32.RegistryValueKind]::ExpandString)
            $key.SetValue('EstimatedSize', 5, [Microsoft.Win32.RegistryValueKind]::DWord)
            $key.SetValue('Big', [long]5000000000, [Microsoft.Win32.RegistryValueKind]::QWord)
            $key.SetValue('Raw', [byte[]](1, 2, 3), [Microsoft.Win32.RegistryValueKind]::Binary)
            $key.SetValue('List', [string[]]@('a', 'b'), [Microsoft.Win32.RegistryValueKind]::MultiString)
            $key.SetValue('Negative', -1, [Microsoft.Win32.RegistryValueKind]::DWord)
            $key.SetValue('Untyped', [byte[]](4, 5), [Microsoft.Win32.RegistryValueKind]::None)
        }
        finally { $key.Dispose() }
        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($script:Uninstall + '\With/Slash')
        try { $key.SetValue('DisplayName', 'Contoso Slash'); $key.SetValue('UninstallString', 'C:\u.exe') }
        finally { $key.Dispose() }
    }
    AfterAll {
        $script:SwUninstallRegistryRoots = $script:DefaultRoots
        [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($script:TestKey, $false)
    }
    BeforeEach { $script:SwUninstallRegistryRoots = @($script:Root) }

    It 'W-1 reads two subkeys, also one with a slash, with every value type unexpanded' {
        $result = Get-SwUninstallRegistryEntries
        $result.Complete | Should -BeTrue
        @($result.Entries | ForEach-Object { $_.KeyName } | Sort-Object) | Should -Be @('Types', 'With/Slash')
        $entry = @($result.Entries | Where-Object { $_.KeyName -eq 'Types' })[0]
        $entry.Values[''] | Should -Be 'default text'
        $entry.Values['UninstallString'] | Should -BeExactly '%SystemRoot%\Contoso\u.exe'
        $entry.Values['EstimatedSize'] | Should -Be 5
        $entry.Values['Big'] | Should -Be 5000000000
        @($entry.Values['Raw']) | Should -Be @(1, 2, 3)
        @($entry.Values['List']) | Should -Be @('a', 'b')
        $entry.Values['Negative'] | Should -Be -1
        @($entry.Values['Untyped']) | Should -Be @(4, 5)
    }

    It 'W-1 reports a key without read permission as incomplete and reads the others' {
        $path = $script:Uninstall + '\Locked'
        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($path)
        $key.Dispose()
        $user = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $rule = New-Object System.Security.AccessControl.RegistryAccessRule($user, 'QueryValues,EnumerateSubKeys', 'Deny')
        $rights = [System.Security.AccessControl.RegistryRights]'ReadPermissions,ChangePermissions'
        $check = [Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($path, $check, $rights)
        $security = $key.GetAccessControl()
        $security.AddAccessRule($rule)
        $key.SetAccessControl($security)
        try {
            $result = Get-SwUninstallRegistryEntries
            $result.Complete | Should -BeFalse
            @($result.Entries | ForEach-Object { $_.KeyName } | Sort-Object) | Should -Be @('Types', 'With/Slash')
            Get-SwUninstallEntryState -KeyPath ($script:Root + '\Locked') | Should -BeExactly 'Unknown'
        }
        finally {
            [void]$security.RemoveAccessRule($rule)
            $key.SetAccessControl($security)
            $key.Dispose()
            [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($path, $false)
        }
    }

    It 'W-1 gives the states Present and Gone of real keys' {
        Get-SwUninstallEntryState -KeyPath ($script:Root + '\Types') | Should -BeExactly 'Present'
        Get-SwUninstallEntryState -KeyPath ($script:Root + '\Missing') | Should -BeExactly 'Gone'
    }
}

Describe 'Uninstall inventory on Windows: the machine' -Skip:(-not $script:OnWindows) {
    BeforeAll {
        $script:SwUninstallRegistryRoots = $script:DefaultRoots
        $script:Config = @{ ConfigPath = (Join-Path $TestDrive 'config'); CachePath = (Join-Path $TestDrive 'cache'); WhitelistFile = '' }
    }

    It 'W-2 builds the inventory of the real registry and store without an exception and reports the time' {
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $inventory = Get-SwUninstallInventory -NoCacheWrite
        $watch.Stop()
        Write-Host ('inventory: {0:N1} s, {1} programs, {2} protected' -f $watch.Elapsed.TotalSeconds, @($inventory.Programs).Count, $inventory.ProtectedCount)
        $inventory.Available | Should -BeTrue
        @($inventory.Programs | ForEach-Object { $_.Id } | Group-Object | Where-Object { $_.Count -gt 1 }).Count | Should -Be 0
    }

    It 'W-3 reads the packages with their manifest fields and protects a system app' {
        $system = @(Get-AppxPackage | Where-Object { [string]$_.SignatureKind -eq 'System' -and -not $_.IsFramework })
        if ($system.Count -eq 0) { Set-ItResult -Skipped -Because 'no system package on this machine'; return }
        $system[0].PSObject.Properties.Name | Should -Contain 'NonRemovable'
        $manifest = Get-AppxPackageManifest -Package $system[0].PackageFullName
        $manifest.Package.Properties.DisplayName | Should -Not -BeNullOrEmpty
        $manifest.Package.Properties.PublisherDisplayName | Should -Not -BeNullOrEmpty
        $inventory = Get-SwUninstallInventory -NoCacheWrite
        $inventory.StoreComplete | Should -BeTrue
        $inventory.ProtectedCount | Should -BeGreaterThan 0
        @($inventory.Programs | Where-Object { $_.PackageFullName -eq $system[0].PackageFullName }).Count | Should -Be 0
        Test-SwUninstallStoreEligibility -PackageFullName $system[0].PackageFullName | Should -BeExactly 'Ineligible'
    }

    It 'UA-13 measures the folder of an installed package' {
        $packages = @(Get-AppxPackage | Where-Object { $_.InstallLocation -and $_.InstallLocation -like '*\WindowsApps\*' -and [System.IO.Directory]::Exists($_.InstallLocation) } |
                Select-Object -First 10)
        if ($packages.Count -eq 0) { Set-ItResult -Skipped -Because 'no package folder under WindowsApps on this machine'; return }
        $measured = @($packages | Where-Object { (Measure-SwUninstallFolder -Path $_.InstallLocation -TimeoutSeconds 60).Complete })
        $measured.Count | Should -BeGreaterThan 0
    }

    It 'UA-1 gives a 32-bit PowerShell the same HKLM entries' {
        $narrow = Join-Path $env:SystemRoot 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'
        if (-not [System.Environment]::Is64BitOperatingSystem -or -not [System.IO.File]::Exists($narrow)) { Set-ItResult -Skipped -Because 'no 32-bit PowerShell'; return }
        $expected = @((Get-SwUninstallRegistryEntries).Entries | ForEach-Object { $_.KeyPath } | Where-Object { $_ -like 'HKEY_LOCAL_MACHINE\*' } | Sort-Object)
        $literal = "'" + $script:InventoryScript.Replace("'", "''") + "'"
        $command = '. ' + $literal + '; [Console]::OutputEncoding = [System.Text.Encoding]::UTF8; (Get-SwUninstallRegistryEntries).Entries | ForEach-Object { $_.KeyPath }'
        $previous = [Console]::OutputEncoding
        try {
            [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
            $lines = @(& $narrow -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $command)
        }
        finally { [Console]::OutputEncoding = $previous }
        @($lines | Where-Object { $_ -like 'HKEY_LOCAL_MACHINE\*' } | Sort-Object) | Should -Be $expected
    }

    It 'UA-20 reads the token of this process' {
        $token = Get-SwUninstallTokenInfo
        @(1, 2, 3) | Should -Contain ([int]$token.ElevationType)
        $principal = New-Object System.Security.Principal.WindowsPrincipal([System.Security.Principal.WindowsIdentity]::GetCurrent())
        $token.IsAdministrator | Should -Be $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    }

    It 'W-10 gives the session type that matches the token' {
        $token = Get-SwUninstallTokenInfo
        $want = 'Normal'
        if ([int]$token.ElevationType -eq 2) { $want = 'ElevatedByUac' }
        elseif ([int]$token.ElevationType -eq 1 -and $token.IsAdministrator) { $want = 'ElevatedNoSplit' }
        $type = Get-SwUninstallSessionType
        Write-Host ('session type: ' + $type)
        $type | Should -BeExactly $want
    }

    It 'UB-2 counts the system drive as fixed and a network path as not fixed' {
        Test-SwUninstallFixedDrive -Path ([System.Environment]::SystemDirectory) | Should -BeTrue
        Test-SwUninstallFixedDrive -Path '\\localhost\nothing\a.exe' | Should -BeFalse
    }

    It 'UB-20 lists service images and the hives of other users without an exception' {
        $services = @(Get-SwUninstallServicePaths)
        $services.Count | Should -BeGreaterThan 0
        @($services | Where-Object { $_.ImagePath }).Count | Should -BeGreaterThan 0
        $others = Get-SwUninstallOtherUserEntries
        $own = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        @($others.Entries | Where-Object { $_.KeyPath -like ('HKEY_USERS\' + $own + '*') -or $_.KeyPath -like '*_Classes\*' }).Count | Should -Be 0
    }

    It 'UB-20 lists the Documents folder and Downloads of the user' {
        # In a process of its own: Windows can remember these folders per process, and other test files
        # point USERPROFILE elsewhere for a while.
        $code = '$ErrorActionPreference = ''Stop''; [Console]::OutputEncoding = [System.Text.Encoding]::UTF8; . ''' + $script:InventoryScript.Replace("'", "''") + '''; ' +
        '"documents=" + [System.Environment]::GetFolderPath(''MyDocuments''); Get-SwUninstallUserFolders | ForEach-Object { "folder=$_" }'
        $encoded = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($code))
        $previous = [Console]::OutputEncoding
        try {
            [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
            $lines = @(& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -OutputFormat Text -EncodedCommand $encoded)
        }
        finally { [Console]::OutputEncoding = $previous }
        $documents = [string]@($lines | Where-Object { $_ -like 'documents=*' })[0]
        $documents | Should -Match '^documents=.' -Because ('the user has a Documents folder; the process wrote: ' + ($lines -join ' | '))
        $lines | Should -Contain $documents.Replace('documents=', 'folder=')
        $lines | Should -Contain ('folder=' + (Join-Path $env:USERPROFILE 'Downloads'))
    }

    It 'W-7 treats a folder under Program Files as a candidate and Program Files itself as blocked' {
        Test-SwUninstallFolderName -Path (Join-Path $env:ProgramFiles 'Contoso Test') | Should -BeExactly 'Candidate'
        Test-SwUninstallFolderName -Path $env:ProgramFiles | Should -BeExactly 'Blocked'
    }
}

Describe 'Uninstall inventory on Windows: processes (W-10)' -Skip:(-not $script:OnWindows) {
    BeforeAll {
        $script:Shell = (Get-Process -Id $PID).Path
        function script:Start-Hidden([string]$Code) {
            $encoded = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($Code))
            $info = New-Object System.Diagnostics.ProcessStartInfo
            $info.FileName = $script:Shell
            $info.Arguments = '-NoProfile -NonInteractive -EncodedCommand ' + $encoded
            $info.UseShellExecute = $false
            $info.CreateNoWindow = $true
            [System.Diagnostics.Process]::Start($info)
        }
    }

    It 'W-10 lists a child and, after its parent ended, a grandchild with its parent and creation time' {
        $file = Join-Path $TestDrive 'grandchild.txt'
        $shell = "'" + $script:Shell.Replace("'", "''") + "'"
        $code = '$i = New-Object System.Diagnostics.ProcessStartInfo; $i.FileName = ' + $shell + '; $i.Arguments = ''-NoProfile -NonInteractive -Command Start-Sleep 60''; ' +
        '$i.UseShellExecute = $false; $i.CreateNoWindow = $true; $p = [System.Diagnostics.Process]::Start($i); ' +
        "[System.IO.File]::WriteAllText('" + $file.Replace("'", "''") + "', [string]`$p.Id)"
        $before = [datetime]::Now.AddSeconds(-2)
        $parent = Start-Hidden $code
        $grandchild = 0
        try {
            $parent.WaitForExit(60000) | Should -BeTrue
            $grandchild = [int][System.IO.File]::ReadAllText($file)
            $rows = @(Get-SwUninstallProcessTable)
            $own = @($rows | Where-Object { $_.ProcessId -eq $PID })[0]
            $own.CreationDate -is [datetime] | Should -BeTrue
            $own.Name | Should -Not -BeNullOrEmpty
            $own.ExecutablePath | Should -Be $script:Shell
            $row = @($rows | Where-Object { $_.ProcessId -eq $grandchild })
            $row.Count | Should -Be 1
            $row[0].ParentProcessId | Should -Be $parent.Id
            $row[0].CreationDate -gt $before | Should -BeTrue
        }
        finally {
            if ($grandchild -gt 0) { Stop-Process -Id $grandchild -Force -ErrorAction SilentlyContinue }
        }
    }
}

Describe 'Uninstall inventory on Windows: junctions (W-7)' -Skip:(-not $script:OnWindows) {
    BeforeAll {
        $script:Base = Join-Path $TestDrive 'junctions'
        $script:Folder = Join-Path $script:Base 'App'
        $script:Target = Join-Path $script:Base 'Target'
        [void][System.IO.Directory]::CreateDirectory($script:Folder)
        [void][System.IO.Directory]::CreateDirectory($script:Target)
        [System.IO.File]::WriteAllText((Join-Path $script:Target 'keep.txt'), 'keep')
        [System.IO.File]::WriteAllText((Join-Path $script:Folder 'log.txt'), 'x')
        $script:Junction = Join-Path $script:Folder 'junction'
        [void](New-Item -ItemType Junction -Path $script:Junction -Target $script:Target)
        $script:Config = @{ ConfigPath = (Join-Path $TestDrive 'config'); CachePath = (Join-Path $TestDrive 'cache'); WhitelistFile = '' }
    }
    AfterAll { [System.IO.Directory]::Delete($script:Junction, $false) }

    It 'UA-13 is incomplete for a folder with a junction' {
        $result = Measure-SwUninstallFolder -Path $script:Folder -TimeoutSeconds 15
        $result.Complete | Should -BeFalse
        $result.Bytes | Should -Be 0
    }

    It 'W-7 asks the user to check a folder with a junction' {
        $key = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Junction'
        Mock Get-SwUninstallEntryState { 'Gone' }
        Mock Get-SwUninstallOwnership { [pscustomobject]@{ Complete = $true; HasUnknownLocation = $false; Entries = @() } }
        # TestDrive lies under AppData, which would already make the folder unclear.
        Mock Test-SwUninstallFolderName { 'Candidate' }
        $program = [pscustomobject]@{ Id = 'registry:' + $key; Name = 'Junction'; Source = 'Registry'; InstallLocation = $script:Folder; RegistryKey = $key
            KeyName = 'Junction'; MergedKeys = @($key); Selectable = $true; OwnsFolder = $true; PackageFullName = $null }
        $outcome = [pscustomobject]@{ Program = $program; Result = [pscustomobject]@{ Result = 'Removed'; RestartNeeded = $false; StopReason = $null } }
        $rows = @(Get-SwUninstallFolderReport -Outcomes @($outcome))
        $rows.Count | Should -Be 1
        $rows[0].Status | Should -BeExactly 'CheckYourself'
        $rows[0].Reason | Should -BeExactly 'content not cleared'
    }
}

Describe 'Uninstall inventory on Windows: a folder under Program Files (W-7)' -Skip:(-not $script:OnWindows) {
    BeforeAll {
        $script:Folder = Join-Path $env:ProgramFiles ('Contoso Test ' + [guid]::NewGuid().ToString('N'))
        $script:File = Join-Path $script:Folder 'log.txt'
        $script:Created = $false
        try {
            [void][System.IO.Directory]::CreateDirectory($script:Folder)
            [System.IO.File]::WriteAllText($script:File, 'x')
            $script:Created = $true
        }
        catch [System.UnauthorizedAccessException] { $script:Created = $false }
        $script:Config = @{ ConfigPath = (Join-Path $TestDrive 'config'); CachePath = (Join-Path $TestDrive 'cache'); WhitelistFile = '' }
    }
    AfterAll {
        if ($script:Created) {
            [System.IO.File]::Delete($script:File)
            [System.IO.Directory]::Delete($script:Folder, $false)
        }
    }

    It 'W-7 names the path of a folder left behind under Program Files' {
        if (-not $script:Created) { Set-ItResult -Skipped -Because 'no right to create a folder under Program Files'; return }
        $key = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Contoso Test'
        # The entries of the machine differ from host to host, so no other entry claims anything here.
        Mock Get-SwUninstallOwnership { [pscustomobject]@{ Complete = $true; HasUnknownLocation = $false; Entries = @() } }
        Mock Get-SwUninstallEntryState { 'Gone' }
        $program = [pscustomobject]@{ Id = 'registry:' + $key; Name = 'Contoso Test'; Source = 'Registry'; InstallLocation = $script:Folder; RegistryKey = $key
            KeyName = 'Contoso Test'; MergedKeys = @($key); Selectable = $true; OwnsFolder = $true; PackageFullName = $null }
        $outcome = [pscustomobject]@{ Program = $program; Result = [pscustomobject]@{ Result = 'Removed'; RestartNeeded = $false; StopReason = $null } }
        $rows = @(Get-SwUninstallFolderReport -Outcomes @($outcome))
        $rows.Count | Should -Be 1
        $rows[0].Path | Should -Be $script:Folder
        $rows[0].Status | Should -BeExactly 'LeftBehind'
        $rows[0].Measurable | Should -BeTrue
    }
}

Describe 'Uninstall inventory on Windows: unreadable content' -Skip:(-not $script:OnWindows) {
    BeforeAll {
        $script:Folder = Join-Path $TestDrive 'unreadable'
        $script:Denied = Join-Path $script:Folder 'denied'
        [void][System.IO.Directory]::CreateDirectory($script:Denied)
        [System.IO.File]::WriteAllText((Join-Path $script:Folder 'log.txt'), 'x')
        [System.IO.File]::WriteAllText((Join-Path $script:Denied 'data.txt'), 'x')
        $script:User = '*' + [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        [void](& icacls.exe $script:Denied /deny ($script:User + ':(RD)'))
        $script:Config = @{ ConfigPath = (Join-Path $TestDrive 'config'); CachePath = (Join-Path $TestDrive 'cache'); WhitelistFile = '' }
    }
    AfterAll { [void](& icacls.exe $script:Denied /remove:d $script:User) }

    It 'UA-13 is incomplete and gives no partial value when a folder cannot be listed' {
        $result = Measure-SwUninstallFolder -Path $script:Folder -TimeoutSeconds 15
        $result.Complete | Should -BeFalse
        $result.Bytes | Should -Be 0
    }

    It 'UB-21 (9) asks the user to check a folder with content that cannot be read' {
        $key = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Denied'
        Mock Get-SwUninstallEntryState { 'Gone' }
        Mock Get-SwUninstallOwnership { [pscustomobject]@{ Complete = $true; HasUnknownLocation = $false; Entries = @() } }
        Mock Test-SwUninstallFolderName { 'Candidate' }
        $program = [pscustomobject]@{ Id = 'registry:' + $key; Name = 'Denied'; Source = 'Registry'; InstallLocation = $script:Folder; RegistryKey = $key
            KeyName = 'Denied'; MergedKeys = @($key); Selectable = $true; OwnsFolder = $true; PackageFullName = $null }
        $outcome = [pscustomobject]@{ Program = $program; Result = [pscustomobject]@{ Result = 'Removed'; RestartNeeded = $false; StopReason = $null } }
        $rows = @(Get-SwUninstallFolderReport -Outcomes @($outcome))
        $rows.Count | Should -Be 1
        $rows[0].Status | Should -BeExactly 'CheckYourself'
        $rows[0].Reason | Should -BeExactly 'content not cleared'
    }
}

Describe 'Uninstall inventory on Windows: a folder with a second spelling' -Skip:(-not $script:OnWindows) {
    BeforeAll {
        $script:Base = Join-Path $TestDrive 'spellings'
        $script:Folder = Join-Path $script:Base 'Vendor'
        $script:Second = Join-Path $script:Base 'Second'
        [void][System.IO.Directory]::CreateDirectory($script:Folder)
        [System.IO.File]::WriteAllText((Join-Path $script:Folder 'log.txt'), 'x')
        [System.IO.File]::WriteAllText((Join-Path $script:Folder 'pwsh.exe'), 'x')
        [void](New-Item -ItemType Junction -Path $script:Second -Target $script:Folder)
        $script:TestKey = 'Software\SweeprTest_' + [guid]::NewGuid().ToString('N')
        $script:Root = 'HKEY_CURRENT_USER\' + $script:TestKey + '\Uninstall'
        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($script:TestKey + '\Uninstall\Other')
        try {
            $key.SetValue('DisplayName', 'Contoso Other')
            $key.SetValue('UninstallString', 'C:\Contoso\unins.exe')
            $key.SetValue('InstallLocation', $script:Second)
        }
        finally { $key.Dispose() }
        $script:Config = @{ ConfigPath = (Join-Path $TestDrive 'config'); CachePath = (Join-Path $TestDrive 'cache'); WhitelistFile = '' }
    }
    AfterAll {
        $script:SwUninstallRegistryRoots = $script:DefaultRoots
        [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($script:TestKey, $false)
        [System.IO.Directory]::Delete($script:Second, $false)
    }
    BeforeEach {
        $script:SwUninstallRegistryRoots = @($script:Root)
        Mock Get-SwUninstallOtherUserEntries { [pscustomobject]@{ Entries = @(); Complete = $true; RootsRead = 0 } }
        Mock Get-SwUninstallServicePaths { }
        Mock Get-SwUninstallStorePackages { [pscustomobject]@{ Packages = @(); Complete = $true } }
        # TestDrive lies under AppData, which would already make the folder unclear.
        Mock Test-SwUninstallFolderName { 'Candidate' }
    }

    It 'UB-20 lists the typed and the final spelling of a junction' {
        $entry = @((Get-SwUninstallOwnership).Entries | Where-Object { $_.KeyPath -like '*\Other' })
        $entry.Count | Should -Be 1
        @($entry[0].Folders) | Should -Contain $script:Second
        @($entry[0].Folders) | Should -Contain (Resolve-SwSafePath -Path $script:Folder)
    }

    It 'UB-21 (7) asks to check a folder another entry is registered in through a junction' {
        $key = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Vendor'
        Mock Get-SwUninstallEntryState { 'Gone' }
        $program = [pscustomobject]@{ Id = 'registry:' + $key; Name = 'Vendor'; Source = 'Registry'; InstallLocation = $script:Folder; RegistryKey = $key
            KeyName = 'Vendor'; MergedKeys = @($key); Selectable = $true; OwnsFolder = $true; PackageFullName = $null }
        $outcome = [pscustomobject]@{ Program = $program; Result = [pscustomobject]@{ Result = 'Removed'; RestartNeeded = $false; StopReason = $null } }
        $rows = @(Get-SwUninstallFolderReport -Outcomes @($outcome))
        $rows.Count | Should -Be 1
        $rows[0].Status | Should -BeExactly 'CheckYourself'
        $rows[0].Reason | Should -BeExactly 'claimed by another entry'
    }

    It 'UA-21 does not offer a program registered through a junction to the folder of a host process' {
        Mock Get-SwUninstallHostPaths { Join-Path $script:Folder 'pwsh.exe' }
        $inventory = Get-SwUninstallInventory -NoCacheWrite
        @($inventory.Programs | Where-Object { $_.Name -eq 'Contoso Other' }).Count | Should -Be 0
        $inventory.ProtectedCount | Should -Be 1
    }
}

Describe 'Uninstall inventory on Windows: machine values (UB-1a)' -Skip:(-not $script:OnWindows) {
    It 'UB-1a takes the machine values from the system, whatever the process environment says' {
        $system = [System.Environment]::SystemDirectory
        $windows = Split-Path -Parent $system
        $folder = { param($Name) [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]$Name) }
        $expected = [ordered]@{
            'SystemRoot' = $windows; 'windir' = $windows; 'SystemDrive' = $system.Substring(0, 2)
            'ProgramFiles' = (& $folder 'ProgramFiles'); 'ProgramW6432' = (& $folder 'ProgramFiles'); 'ProgramFiles(x86)' = (& $folder 'ProgramFilesX86')
            'CommonProgramFiles' = (& $folder 'CommonProgramFiles'); 'CommonProgramFiles(x86)' = (& $folder 'CommonProgramFilesX86')
            'ProgramData' = (& $folder 'CommonApplicationData')
        }
        $saved = @{}
        try {
            foreach ($name in $expected.Keys) {
                $saved[$name] = [System.Environment]::GetEnvironmentVariable($name)
                [System.Environment]::SetEnvironmentVariable($name, 'C:\Contoso\foreign')
            }
            foreach ($name in $expected.Keys) {
                ([string](Get-SwUninstallMachineVariable -Name $name)).TrimEnd('\') | Should -Be $expected[$name].TrimEnd('\') -Because $name
            }
        }
        finally {
            foreach ($name in $saved.Keys) {
                $value = $saved[$name]
                if ($null -eq $value) { $value = [NullString]::Value }
                [System.Environment]::SetEnvironmentVariable($name, $value)
            }
        }
    }
}

Describe 'Uninstall inventory on Windows: machine values in a child process (UB-1a)' -Skip:(-not $script:OnWindows) {
    It 'UB-1a gives a PowerShell with redirected ProgramData, windir, ProgramFiles and SystemDrive the values of Windows' {
        $system = [System.Environment]::SystemDirectory
        $windows = Split-Path -Parent $system
        $folder = { param($Name) [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]$Name) }
        $expected = [ordered]@{
            'SystemRoot' = $windows; 'windir' = $windows; 'SystemDrive' = $system.Substring(0, 2)
            'ProgramFiles' = (& $folder 'ProgramFiles'); 'ProgramW6432' = (& $folder 'ProgramFiles'); 'ProgramFiles(x86)' = (& $folder 'ProgramFilesX86')
            'CommonProgramFiles' = (& $folder 'CommonProgramFiles'); 'CommonProgramFiles(x86)' = (& $folder 'CommonProgramFilesX86')
            'ProgramData' = (& $folder 'CommonApplicationData')
        }
        $names = "'" + (@($expected.Keys) -join "', '") + "'"
        $code = '. ''' + $script:InventoryScript.Replace("'", "''") + '''; ' +
        '[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; "seen=$env:windir|$env:ProgramData"; ' +
        'foreach ($name in ' + $names + ') { "$name=" + (Get-SwUninstallMachineVariable -Name $name) }'
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = (Get-Process -Id $PID).Path
        $info.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ' + [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($code))
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $true
        $info.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        # SystemRoot stays as it is; Windows PowerShell 5.1 does not start without it.
        foreach ($name in 'ProgramData', 'windir', 'ProgramFiles') { $info.EnvironmentVariables[$name] = 'C:\Contoso\foreign' }
        $info.EnvironmentVariables['SystemDrive'] = 'X:'
        $process = [System.Diagnostics.Process]::Start($info)
        try {
            $output = $process.StandardOutput.ReadToEndAsync()
            $process.WaitForExit(120000) | Should -BeTrue
            $lines = @($output.Result -split "`r?`n")
        }
        finally { $process.Dispose() }
        $lines | Should -Contain 'seen=C:\Contoso\foreign|C:\Contoso\foreign'
        foreach ($name in $expected.Keys) {
            $line = @($lines | Where-Object { $_.StartsWith($name + '=') })
            $line.Count | Should -Be 1 -Because $name
            $line[0].Substring($name.Length + 1).TrimEnd('\') | Should -Be $expected[$name].TrimEnd('\') -Because $name
        }
    }
}
