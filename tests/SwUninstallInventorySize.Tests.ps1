# Sweepr - tests for the sizes in lib\uninstall\inventory.ps1: the registry size and its threshold, the measurement of a
# folder, the size file and the order of the program list.
#
# Seams used with Mock: Read-SwRegistryKey (a table of keys), Get-AppxPackage, Get-AppxPackageManifest, the queries of the
# session, Test-SwUninstallFolderName and, where calls are counted, Measure-SwUninstallFolder. Folders and the size file
# lie in TestDrive.
#
# Platform notes:
#   - Links are junctions on Windows and symbolic links elsewhere. A test that cannot create a link is skipped.

BeforeDiscovery {
    $script:BadFiles = @(
        @{ Label = 'text that is not JSON'; Text = '{ not json' }
        @{ Label = 'an empty file'; Text = '' }
        @{ Label = 'another schema'; Text = '{"schema":2,"sizes":[ENTRY]}' }
        @{ Label = 'no schema'; Text = '{"sizes":[ENTRY]}' }
        @{ Label = 'sizes that is not an array'; Text = '{"schema":1,"sizes":ENTRY}' }
        @{ Label = 'a JSON array at the top'; Text = '[ENTRY]' }
    )
    $script:BadEntries = @(
        @{ Label = 'no bytes'; Json = '{"id":"ID","version":"1.0","path":"PATH"}' }
        @{ Label = 'no id'; Json = '{"version":"1.0","path":"PATH","bytes":7}' }
        @{ Label = 'no version'; Json = '{"id":"ID","path":"PATH","bytes":7}' }
        @{ Label = 'no path'; Json = '{"id":"ID","version":"1.0","bytes":7}' }
        @{ Label = 'bytes as text'; Json = '{"id":"ID","version":"1.0","path":"PATH","bytes":"7"}' }
        @{ Label = 'negative bytes'; Json = '{"id":"ID","version":"1.0","path":"PATH","bytes":-1}' }
        @{ Label = 'fractional bytes'; Json = '{"id":"ID","version":"1.0","path":"PATH","bytes":7.5}' }
        @{ Label = 'bytes above 2 to the 50'; Json = '{"id":"ID","version":"1.0","path":"PATH","bytes":1125899906842625}' }
        @{ Label = 'bytes null'; Json = '{"id":"ID","version":"1.0","path":"PATH","bytes":null}' }
        @{ Label = 'a number as version'; Json = '{"id":"ID","version":1.0,"path":"PATH","bytes":7}' }
        @{ Label = 'not an object'; Json = '5' }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'inventory.ps1'))
    $script:OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $script:Utf8 = New-Object System.Text.UTF8Encoding($false)
    $script:WorkCounter = 0
    $script:Links = [System.Collections.Generic.List[string]]::new()

    function script:Get-AppxPackage {
        [CmdletBinding()] param([Parameter(Position = 0)][string]$Name, [string]$Publisher, [switch]$AllUsers, [string]$User, $PackageTypeFilter, $Volume)
    }
    function script:Get-AppxPackageManifest {
        [CmdletBinding()] param([Parameter(Mandatory = $true, Position = 0)][string]$Package, [string]$User)
    }

    $script:RootPath = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    $script:KeyRoot = 'HKEY_LOCAL_MACHINE\' + $script:RootPath
    $script:SavedSeconds = @($script:SwUninstallMeasureSeconds, $script:SwUninstallMeasureTotalSeconds)

    function script:New-Work {
        $script:WorkCounter++
        $path = Join-Path $TestDrive ('w' + $script:WorkCounter)
        [void][System.IO.Directory]::CreateDirectory($path)
        $path
    }
    function script:New-File([string]$Path, [int]$Bytes) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllBytes($Path, (New-Object byte[] $Bytes))
        $Path
    }
    # A folder with one file of the given size.
    function script:New-App([int]$Bytes = 1000) {
        $folder = Join-Path (New-Work) 'App'
        [void](New-File (Join-Path $folder 'app.dat') $Bytes)
        $folder
    }
    function script:New-TestLink([string]$Link, [string]$Target) {
        try {
            if ($script:OnWindows -and [System.IO.Directory]::Exists($Target)) { [void](New-Item -ItemType Junction -Path $Link -Target $Target -ErrorAction Stop) }
            else { [void](New-Item -ItemType SymbolicLink -Path $Link -Target $Target -ErrorAction Stop) }
        }
        catch { return $false }
        $script:Links.Add($Link)
        $true
    }
    # Removes only the link itself, never anything it points to.
    function script:Clear-TestLinks {
        foreach ($link in @($script:Links)) {
            try {
                if ($script:OnWindows -and [System.IO.Directory]::Exists($link)) { [System.IO.Directory]::Delete($link, $false) }
                else { [System.IO.File]::Delete($link) }
            }
            catch { $null = $_ }
        }
        $script:Links.Clear()
    }
    function script:Add-App {
        param([string]$KeyName = 'App', [string]$Name, $Location, $EstimatedSize, [string]$Version = '1.0', [hashtable]$Extra = @{})
        if (-not $Name) { $Name = $KeyName }
        $values = [ordered]@{ DisplayName = $Name; UninstallString = ('C:\' + $KeyName + '\unins.exe') }
        if ($Version) { $values['DisplayVersion'] = $Version }
        if ($Location) { $values['InstallLocation'] = $Location }
        if ($null -ne $EstimatedSize) { $values['EstimatedSize'] = $EstimatedSize }
        foreach ($item in $Extra.Keys) { $values[$item] = $Extra[$item] }
        $script:Entries[$KeyName] = $values
    }
    function script:Read-Fake([string]$Hive, [string]$Path) {
        if ($Hive -ne 'LocalMachine') { return $null }
        if ($Path -eq $script:RootPath) { return [pscustomobject]@{ Values = @(); SubKeyNames = [string[]]@($script:Entries.Keys) } }
        if (-not $Path.StartsWith($script:RootPath + '\')) { return $null }
        $values = $script:Entries[$Path.Substring($script:RootPath.Length + 1)]
        if ($null -eq $values) { return $null }
        $list = @()
        foreach ($name in $values.Keys) {
            $kind = 'String'
            if ($values[$name] -is [int]) { $kind = 'DWord' }
            $list += [pscustomobject]@{ Name = $name; Kind = $kind; Data = $values[$name] }
        }
        [pscustomobject]@{ Values = $list; SubKeyNames = [string[]]@() }
    }
    function script:Add-StorePackage([string]$Name, $Location) {
        $script:Packages += [pscustomobject]@{ Name = $Name; PackageFullName = ($Name + '_1.0.0.0_x64__abc'); Version = '1.0.0.0'; Publisher = 'CN=Contoso'
            InstallLocation = $Location; IsFramework = $false; IsResourcePackage = $false; IsBundle = $false; SignatureKind = 'Store'; NonRemovable = $false }
    }
    function script:Get-Inventory { param([switch]$Rescan, [switch]$NoCacheWrite) Get-SwUninstallInventory @PSBoundParameters }
    function script:Get-Program([string]$Name, $Inventory) {
        if ($null -eq $Inventory) { $Inventory = Get-Inventory -NoCacheWrite }
        @($Inventory.Programs | Where-Object { $_.Name -ceq $Name })[0]
    }
    function script:Get-CacheFile { Join-Path $script:Config.CachePath 'uninstall_sizes.json' }
    function script:Read-CacheEntries {
        $data = [System.IO.File]::ReadAllText((Get-CacheFile), $script:Utf8) | ConvertFrom-Json
        @($data.sizes)
    }
    function script:Set-CacheText([string]$Text) {
        [void][System.IO.Directory]::CreateDirectory($script:Config.CachePath)
        [System.IO.File]::WriteAllText((Get-CacheFile), $Text, $script:Utf8)
    }
    function script:ConvertTo-Entry([string]$Id, [string]$Version, [string]$Path, [long]$Bytes) {
        ConvertTo-Json -Compress -InputObject ([ordered]@{ id = $Id; version = $Version; path = $Path; bytes = $Bytes })
    }
    function script:Set-Cache([string[]]$Entries) { Set-CacheText ('{"schema":1,"sizes":[' + ($Entries -join ',') + ']}') }
}

Describe 'Uninstall inventory: sizes' {
    BeforeEach {
        $script:Entries = [ordered]@{}
        $script:Packages = @()
        $script:Measured = @{}
        $script:SystemFolder = Join-Path (Join-Path $TestDrive 'Windows') 'System32'
        $script:Config = @{ ConfigPath = (Join-Path (New-Work) 'config'); CachePath = (Join-Path (New-Work) 'cache'); WhitelistFile = '' }
        $script:SwUninstallMeasureSeconds = $script:SavedSeconds[0]
        $script:SwUninstallMeasureTotalSeconds = $script:SavedSeconds[1]
        Mock Read-SwRegistryKey { Read-Fake -Hive $Hive -Path $Path }
        Mock Get-AppxPackage { $script:Packages }
        Mock Get-AppxPackageManifest { throw 'no manifest' }
        Mock Get-SwUninstallHostPaths { }
        Mock Get-SwUninstallTokenInfo { [pscustomobject]@{ ElevationType = 3; IsAdministrator = $false } }
        Mock Get-SwUninstallSystemFolder { $script:SystemFolder }
        Mock Test-SwUninstallFolderName { 'Candidate' }
    }
    AfterEach {
        Clear-TestLinks
        $script:SwUninstallMeasureSeconds = $script:SavedSeconds[0]
        $script:SwUninstallMeasureTotalSeconds = $script:SavedSeconds[1]
    }

    Context 'registry size (UA-11)' {
        BeforeEach {
            Mock Measure-SwUninstallFolder {
                if ($script:Measured.ContainsKey($Path)) { [pscustomobject]@{ Complete = $true; Bytes = [long]$script:Measured[$Path] } }
                else { [pscustomobject]@{ Complete = $false; Bytes = [long]0 } }
            }
        }

        It 'UA-11 has the limits of 15 seconds per folder and 60 seconds per inventory' {
            $script:SavedSeconds[0] | Should -Be 15
            $script:SavedSeconds[1] | Should -Be 60
        }

        It 'UA-11 takes a size up to the threshold from the registry without measuring' {
            $folder = New-App
            Add-App -KeyName 'Small' -Location $folder -EstimatedSize 2048
            (Get-Program 'Small').SizeBytes | Should -Be 2097152
            Should -Invoke Measure-SwUninstallFolder -Times 0 -Exactly
        }

        It 'UA-11 does not measure a size exactly at the threshold' {
            Add-App -Location (New-App) -EstimatedSize 10485760
            (Get-Program 'App').SizeBytes | Should -Be 10737418240
            Should -Invoke Measure-SwUninstallFolder -Times 0 -Exactly
        }

        It 'UA-11 takes the measured size when a registry size above the threshold is at least ten times larger' {
            $folder = New-App
            Add-App -Location $folder -EstimatedSize 20971520
            $script:Measured[$folder] = 30MB
            (Get-Program 'App').SizeBytes | Should -Be 30MB
            Should -Invoke Measure-SwUninstallFolder -ParameterFilter { $Path -ceq $folder } -Times 1 -Exactly
        }

        It 'UA-11 takes the measured size when it is exactly one tenth of the registry size' {
            $folder = New-App
            Add-App -Location $folder -EstimatedSize 20971520
            $script:Measured[$folder] = [long](2GB)
            (Get-Program 'App').SizeBytes | Should -Be 2GB
        }

        It 'UA-11 keeps a registry size above the threshold when the measured size is not ten times smaller' {
            $folder = New-App
            Add-App -Location $folder -EstimatedSize 20971520
            $script:Measured[$folder] = 5GB
            (Get-Program 'App').SizeBytes | Should -Be 20GB
        }

        It 'UA-11 keeps a registry size above the threshold when the measurement is incomplete' {
            Add-App -Location (New-App) -EstimatedSize 20971520
            (Get-Program 'App').SizeBytes | Should -Be 20GB
        }

        It 'UA-11 keeps a registry size above the threshold when there is no install folder' {
            Add-App -EstimatedSize 20971520
            (Get-Program 'App').SizeBytes | Should -Be 20GB
        }

        It 'UA-11 reads a negative DWORD as unsigned' {
            Add-App -EstimatedSize ([int]-2147483648)
            (Get-Program 'App').SizeBytes | Should -Be 2199023255552
        }

        It 'UA-11 reads the size from text' {
            Add-App -EstimatedSize '2048'
            (Get-Program 'App').SizeBytes | Should -Be 2097152
        }

        It 'UA-11 gives no size for a negative number as text without a folder' {
            Add-App -EstimatedSize '-2147483648'
            (Get-Program 'App').SizeBytes | Should -BeNullOrEmpty
        }

        It 'UA-11 measures the folder when the size is <Label>' -ForEach @(
            @{ Label = 'missing'; Value = $null }
            @{ Label = 'zero'; Value = 0 }
            @{ Label = 'text that is not a number'; Value = 'abc' }
            @{ Label = 'a negative number as text'; Value = '-2048' }
            @{ Label = 'the lowest DWORD value as text'; Value = '-2147483648' }
        ) {
            $folder = New-App
            Add-App -Location $folder -EstimatedSize $Value
            $script:Measured[$folder] = 1234
            (Get-Program 'App').SizeBytes | Should -Be 1234
        }

        It 'UA-11 accepts a complete measurement of zero bytes' {
            $folder = New-App
            Add-App -Location $folder -EstimatedSize 0
            $script:Measured[$folder] = 0
            $program = Get-Program 'App'
            $null -eq $program.SizeBytes | Should -BeFalse
            $program.SizeBytes | Should -Be 0
        }

        It 'UA-11 gives no size when the measurement is incomplete' {
            Add-App -Location (New-App) -EstimatedSize 0
            $null -eq (Get-Program 'App').SizeBytes | Should -BeTrue
        }

        It 'UA-11 gives no size when there is neither a size nor a folder' {
            Add-App -EstimatedSize 0
            $null -eq (Get-Program 'App').SizeBytes | Should -BeTrue
            Should -Invoke Measure-SwUninstallFolder -Times 0 -Exactly
        }

        It 'UA-11 does not measure a folder that is Blocked' {
            $folder = New-App
            Add-App -Location $folder -EstimatedSize 0
            $script:Measured[$folder] = 1234
            Mock Test-SwUninstallFolderName { 'Blocked' }
            $null -eq (Get-Program 'App').SizeBytes | Should -BeTrue
            Should -Invoke Measure-SwUninstallFolder -Times 0 -Exactly
        }

        It 'UA-11 measures a folder that is Unclear' {
            $folder = New-App
            Add-App -Location $folder -EstimatedSize 0
            $script:Measured[$folder] = 1234
            Mock Test-SwUninstallFolderName { 'Unclear' }
            (Get-Program 'App').SizeBytes | Should -Be 1234
        }

        It 'UA-11 measures only the winner of a merged group, and only once' {
            $folder = New-App
            Add-App -KeyName 'a' -Name 'Tool' -Location $folder -EstimatedSize 0 -Extra @{ Publisher = 'Contoso' }
            Add-App -KeyName 'b' -Name 'Tool' -Location $folder -EstimatedSize 0 -Extra @{ Publisher = 'Contoso' }
            $script:Measured[$folder] = 1234
            (Get-Program 'Tool').SizeBytes | Should -Be 1234
            Should -Invoke Measure-SwUninstallFolder -Times 1 -Exactly
        }

        It 'UA-13 measures no folder when the total limit of the inventory is zero' {
            $folder = New-App
            Add-App -Location $folder -EstimatedSize 0
            $script:Measured[$folder] = 1234
            $script:SwUninstallMeasureTotalSeconds = 0
            $null -eq (Get-Program 'App').SizeBytes | Should -BeTrue
            Should -Invoke Measure-SwUninstallFolder -Times 0 -Exactly
        }
    }

    Context 'store size (UA-12)' {
        It 'UA-12 measures the install folder of a package without the folder rules' {
            $folder = New-App 4321
            Add-StorePackage 'Contoso.App' $folder
            Mock Test-SwUninstallFolderName { 'Blocked' }
            (Get-Program 'Contoso.App').SizeBytes | Should -Be 4321
        }

        It 'UA-12 gives no size when the measurement of a package folder is incomplete' {
            Add-StorePackage 'Contoso.App' (Join-Path $TestDrive 'not-there')
            $null -eq (Get-Program 'Contoso.App').SizeBytes | Should -BeTrue
        }
    }

    Context 'folder measurement (UA-13)' {
        It 'UA-13 adds the lengths of all files, also in subfolders' {
            $folder = Join-Path (New-Work) 'App'
            [void](New-File (Join-Path $folder 'a.bin') 3000)
            [void](New-File (Join-Path (Join-Path $folder 'sub') 'b.bin') 5000)
            $result = Measure-SwUninstallFolder -Path $folder -TimeoutSeconds 15
            $result.Complete | Should -BeTrue
            $result.Bytes | Should -Be 8000
            $result.Bytes -is [long] | Should -BeTrue
        }

        It 'UA-13 is complete with zero bytes for an empty folder' {
            $result = Measure-SwUninstallFolder -Path (New-Work) -TimeoutSeconds 15
            $result.Complete | Should -BeTrue
            $result.Bytes | Should -Be 0
        }

        It 'UA-13 includes hidden files' {
            $folder = New-App 10
            $hidden = New-File (Join-Path $folder '.hidden') 20
            if ($script:OnWindows) { [System.IO.File]::SetAttributes($hidden, [System.IO.FileAttributes]::Hidden) }
            (Measure-SwUninstallFolder -Path $folder -TimeoutSeconds 15).Bytes | Should -Be 30
        }

        It 'S-12 reads a folder whose name has wildcard characters literally' {
            $base = New-Work
            [void](New-File (Join-Path (Join-Path $base 'App [x]') 'a.bin') 100)
            [void](New-File (Join-Path (Join-Path $base 'App x') 'b.bin') 5000)
            (Measure-SwUninstallFolder -Path (Join-Path $base 'App [x]') -TimeoutSeconds 15).Bytes | Should -Be 100
        }

        It 'UA-13 is incomplete with zero bytes for <Label>' -ForEach @(
            @{ Label = 'an empty path'; Kind = 'empty' }
            @{ Label = 'a missing folder'; Kind = 'missing' }
            @{ Label = 'a file'; Kind = 'file' }
        ) {
            $folder = New-App
            $path = ''
            if ($Kind -eq 'missing') { $path = Join-Path $folder 'nothing' }
            if ($Kind -eq 'file') { $path = Join-Path $folder 'app.dat' }
            $result = Measure-SwUninstallFolder -Path $path -TimeoutSeconds 15
            $result.Complete | Should -BeFalse
            $result.Bytes | Should -Be 0
        }

        It 'UA-13 is incomplete with a limit of zero seconds' {
            $result = Measure-SwUninstallFolder -Path (New-App) -TimeoutSeconds 0
            $result.Complete | Should -BeFalse
            $result.Bytes | Should -Be 0
        }

        It 'UA-13 is incomplete and gives no partial value when the folder holds a link' {
            $folder = New-App 100
            $target = New-App 5000
            if (-not (New-TestLink (Join-Path $folder 'link') $target)) { Set-ItResult -Skipped -Because 'no link can be created'; return }
            $result = Measure-SwUninstallFolder -Path $folder -TimeoutSeconds 15
            $result.Complete | Should -BeFalse
            $result.Bytes | Should -Be 0
        }

        It 'UA-13 is incomplete when the folder is itself a link' {
            $link = Join-Path (New-Work) 'link'
            if (-not (New-TestLink $link (New-App))) { Set-ItResult -Skipped -Because 'no link can be created'; return }
            (Measure-SwUninstallFolder -Path $link -TimeoutSeconds 15).Complete | Should -BeFalse
        }

        It 'UA-13 only reads' {
            $folder = New-App 100
            $file = Join-Path $folder 'app.dat'
            $written = [System.IO.File]::GetLastWriteTimeUtc($file)
            [void](Measure-SwUninstallFolder -Path $folder -TimeoutSeconds 15)
            [System.IO.File]::Exists($file) | Should -BeTrue
            [System.IO.File]::GetLastWriteTimeUtc($file) | Should -Be $written
        }

        It 'UA-13 gives no size in the inventory when the limit per folder is zero' {
            Add-App -Location (New-App) -EstimatedSize 0
            $script:SwUninstallMeasureSeconds = 0
            $null -eq (Get-Program 'App').SizeBytes | Should -BeTrue
        }
    }

    Context 'size file (UA-14 to UA-17)' {
        BeforeEach {
            $script:Value = 1000
            Mock Measure-SwUninstallFolder {
                if ($script:Value -lt 0) { [pscustomobject]@{ Complete = $false; Bytes = [long]0 } }
                else { [pscustomobject]@{ Complete = $true; Bytes = [long]$script:Value } }
            }
            $script:Folder = New-App
            $script:Id = 'registry:' + $script:KeyRoot + '\App'
            Add-App -Location $script:Folder -EstimatedSize 0
        }

        It 'UA-14 writes schema 1 with id, version, path and bytes' {
            [void](Get-Inventory)
            $data = [System.IO.File]::ReadAllText((Get-CacheFile), $script:Utf8) | ConvertFrom-Json
            $data.schema | Should -Be 1
            $entries = @($data.sizes)
            $entries.Count | Should -Be 1
            @($entries[0].PSObject.Properties.Name | Sort-Object) | Should -Be @('bytes', 'id', 'path', 'version')
            $entries[0].id | Should -BeExactly $script:Id
            $entries[0].version | Should -BeExactly '1.0'
            $entries[0].path | Should -BeExactly $script:Folder
            $entries[0].bytes | Should -Be 1000
        }

        It 'UA-14 writes UTF-8 without a byte order mark' {
            [void](Get-Inventory)
            $bytes = [System.IO.File]::ReadAllBytes((Get-CacheFile))
            $bytes[0] | Should -Be 0x7B
        }

        It 'UA-14 writes an empty version as an empty text' {
            $script:Entries = [ordered]@{}
            Add-App -Location $script:Folder -EstimatedSize 0 -Version ''
            [void](Get-Inventory)
            @(Read-CacheEntries)[0].version | Should -BeExactly ''
        }

        It 'UA-14 does not measure again for the same program' {
            [void](Get-Inventory)
            $script:Value = 2000
            (Get-Program 'App').SizeBytes | Should -Be 1000
            Should -Invoke Measure-SwUninstallFolder -Times 1 -Exactly
        }

        It 'UA-14 matches id and path without regard to case' {
            Set-Cache (ConvertTo-Entry $script:Id.ToUpperInvariant() '1.0' $script:Folder.ToUpperInvariant() 77)
            (Get-Program 'App').SizeBytes | Should -Be 77
            Should -Invoke Measure-SwUninstallFolder -Times 0 -Exactly
        }

        It 'UA-14 has no expiry' {
            Set-Cache (ConvertTo-Entry $script:Id '1.0' $script:Folder 77)
            [System.IO.File]::SetLastWriteTimeUtc((Get-CacheFile), [datetime]::UtcNow.AddYears(-3))
            (Get-Program 'App').SizeBytes | Should -Be 77
        }

        It 'UA-14 measures again when <Label> differs' -ForEach @(
            @{ Label = 'the version'; Part = 'version' }
            @{ Label = 'the folder'; Part = 'path' }
            @{ Label = 'the id'; Part = 'id' }
        ) {
            $id = $script:Id
            $version = '1.0'
            $path = $script:Folder
            if ($Part -eq 'version') { $version = '0.9' }
            if ($Part -eq 'path') { $path = $script:Folder + '-old' }
            if ($Part -eq 'id') { $id = $script:Id + '-old' }
            Set-Cache (ConvertTo-Entry $id $version $path 77)
            (Get-Program 'App').SizeBytes | Should -Be 1000
            Should -Invoke Measure-SwUninstallFolder -Times 1 -Exactly
        }

        It 'UA-14 does not read the file with Rescan and writes the new value' {
            Set-Cache (ConvertTo-Entry $script:Id '1.0' $script:Folder 77)
            (Get-Program 'App' (Get-Inventory -Rescan)).SizeBytes | Should -Be 1000
            Should -Invoke Measure-SwUninstallFolder -Times 1 -Exactly
            @(Read-CacheEntries)[0].bytes | Should -Be 1000
        }

        It 'UA-14 stores only complete measurements' {
            $script:Value = -1
            [void](Get-Inventory)
            @(Read-CacheEntries).Count | Should -Be 0
        }

        It 'UA-14 lets a stored value replace the measurement of a size above the threshold' {
            $script:Entries = [ordered]@{}
            Add-App -Location $script:Folder -EstimatedSize 20971520
            Set-Cache (ConvertTo-Entry $script:Id '1.0' $script:Folder 30000000)
            (Get-Program 'App').SizeBytes | Should -Be 30000000
            Should -Invoke Measure-SwUninstallFolder -Times 0 -Exactly
        }

        It 'UA-14 stores and reuses the size of a store package' {
            $script:Entries = [ordered]@{}
            $folder = New-App
            Add-StorePackage 'Contoso.Store' $folder
            [void](Get-Inventory)
            @(Read-CacheEntries)[0].id | Should -BeExactly 'package:Contoso.Store_1.0.0.0_x64__abc'
            $script:Value = 2000
            (Get-Program 'Contoso.Store').SizeBytes | Should -Be 1000
            Should -Invoke Measure-SwUninstallFolder -Times 1 -Exactly
        }

        It 'UA-15 ignores a file with <Label>' -ForEach $script:BadFiles {
            $entry = ConvertTo-Entry $script:Id '1.0' $script:Folder 77
            Set-CacheText ($Text.Replace('ENTRY', $entry))
            (Get-Program 'App' (Get-Inventory)).SizeBytes | Should -Be 1000
            @(Read-CacheEntries)[0].bytes | Should -Be 1000
        }

        It 'UA-15 ignores a file larger than 4 MB' {
            $entry = ConvertTo-Entry $script:Id '1.0' $script:Folder 77
            Set-CacheText ('{"schema":1,"sizes":[' + $entry + ']}' + (New-Object string ' ', (4MB + 1)))
            (Get-Program 'App').SizeBytes | Should -Be 1000
        }

        It 'UA-15 skips an entry with <Label> and keeps the valid one' -ForEach $script:BadEntries {
            $path = (ConvertTo-Json -InputObject $script:Folder).Trim('"')
            $id = (ConvertTo-Json -InputObject $script:Id).Trim('"')
            $bad = $Json.Replace('PATH', $path).Replace('ID', $id)
            Set-Cache $bad
            (Get-Program 'App').SizeBytes | Should -Be 1000
            $script:Entries = [ordered]@{}
            Add-App -Location $script:Folder -EstimatedSize 0
            $other = New-App
            Add-App -KeyName 'Other' -Location $other -EstimatedSize 0
            Set-Cache @($bad, (ConvertTo-Entry ('registry:' + $script:KeyRoot + '\Other') '1.0' $other 55))
            (Get-Program 'Other').SizeBytes | Should -Be 55
        }

        It 'UA-15 treats a file that cannot be read as empty and carries on' {
            Set-Cache (ConvertTo-Entry $script:Id '1.0' $script:Folder 77)
            $lock = [System.IO.File]::Open((Get-CacheFile), [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            try { (Get-Program 'App' (Get-Inventory)).SizeBytes | Should -Be 1000 }
            finally { $lock.Dispose() }
        }

        It 'UA-15 treats a folder at the place of the file as empty and leaves it' {
            [void][System.IO.Directory]::CreateDirectory((Get-CacheFile))
            (Get-Program 'App' (Get-Inventory)).SizeBytes | Should -Be 1000
            [System.IO.Directory]::Exists((Get-CacheFile)) | Should -BeTrue
        }

        It 'UA-15 treats a link at the place of the file as empty and does not write through it' {
            $target = Join-Path (New-Work) 'elsewhere.json'
            $text = '{"schema":1,"sizes":[' + (ConvertTo-Entry $script:Id '1.0' $script:Folder 77) + ']}'
            [System.IO.File]::WriteAllText($target, $text, $script:Utf8)
            [void][System.IO.Directory]::CreateDirectory($script:Config.CachePath)
            if (-not (New-TestLink (Get-CacheFile) $target)) { Set-ItResult -Skipped -Because 'no file link can be created'; return }
            (Get-Program 'App' (Get-Inventory)).SizeBytes | Should -Be 1000
            [System.IO.File]::ReadAllText($target) | Should -BeExactly $text
        }

        It 'UA-16 does not write into a cache folder that is a link' {
            $target = New-Work
            $link = Join-Path (New-Work) 'cachelink'
            if (-not (New-TestLink $link $target)) { Set-ItResult -Skipped -Because 'no link can be created'; return }
            $script:Config.CachePath = $link
            (Get-Program 'App' (Get-Inventory)).SizeBytes | Should -Be 1000
            [System.IO.File]::Exists((Join-Path $target 'uninstall_sizes.json')) | Should -BeFalse
        }

        It 'UA-16 writes the file after an inventory' {
            [void](Get-Inventory)
            [System.IO.File]::Exists((Get-CacheFile)) | Should -BeTrue
        }

        It 'UA-16 writes nothing with NoCacheWrite' {
            [void](Get-Inventory -NoCacheWrite)
            [System.IO.File]::Exists((Get-CacheFile)) | Should -BeFalse
        }

        It 'UA-16 leaves an existing file unchanged with NoCacheWrite and still reads it' {
            Set-Cache (ConvertTo-Entry $script:Id '1.0' $script:Folder 77)
            $before = [System.IO.File]::ReadAllText((Get-CacheFile))
            (Get-Program 'App' (Get-Inventory -NoCacheWrite -Rescan)).SizeBytes | Should -Be 1000
            [System.IO.File]::ReadAllText((Get-CacheFile)) | Should -BeExactly $before
            (Get-Program 'App' (Get-Inventory -NoCacheWrite)).SizeBytes | Should -Be 77
        }

        It 'UA-16 drops the entries of programs that are gone when both sources were read' {
            Set-Cache @((ConvertTo-Entry 'registry:HKEY_LOCAL_MACHINE\Gone' '1' 'C:\Gone' 5), (ConvertTo-Entry 'package:Gone_1_x64__a' '1' 'C:\Gone2' 6))
            [void](Get-Inventory)
            @(Read-CacheEntries | ForEach-Object { $_.id }) | Should -Be @($script:Id)
        }

        It 'UA-16 keeps the old registry entries when the registry is incomplete' {
            Set-Cache @((ConvertTo-Entry 'registry:HKEY_LOCAL_MACHINE\Old' '1' 'C:\Old' 5), (ConvertTo-Entry 'package:Gone_1_x64__a' '1' 'C:\Gone2' 6))
            Mock Read-SwRegistryKey { if ($Hive -eq 'CurrentUser') { throw 'denied' } else { Read-Fake -Hive $Hive -Path $Path } }
            [void](Get-Inventory)
            @(Read-CacheEntries | ForEach-Object { $_.id } | Sort-Object) | Should -Be @(@('registry:HKEY_LOCAL_MACHINE\Old', $script:Id) | Sort-Object)
        }

        It 'UA-16 keeps the old package entries when the store cannot be read' {
            Set-Cache @((ConvertTo-Entry 'registry:HKEY_LOCAL_MACHINE\Gone' '1' 'C:\Gone' 5), (ConvertTo-Entry 'package:Old_1_x64__a' '1' 'C:\Old' 6))
            Mock Get-AppxPackage { throw 'store failed' }
            [void](Get-Inventory)
            @(Read-CacheEntries | ForEach-Object { $_.id } | Sort-Object) | Should -Be @(@('package:Old_1_x64__a', $script:Id) | Sort-Object)
        }

        It 'UA-16 carries on when the file cannot be written' {
            $blocker = Join-Path (New-Work) 'file'
            [System.IO.File]::WriteAllText($blocker, 'x')
            $script:Config.CachePath = Join-Path $blocker 'cache'
            $inventory = Get-Inventory
            (Get-Program 'App' $inventory).SizeBytes | Should -Be 1000
            $inventory.Available | Should -BeTrue
        }

        It 'S-11 lets a stored size change nothing but the size and the order' {
            $plain = Get-Program 'App' (Get-Inventory -NoCacheWrite)
            Set-Cache (ConvertTo-Entry $script:Id '1.0' $script:Folder 999999999)
            $stored = Get-Program 'App' (Get-Inventory -NoCacheWrite)
            $stored.SizeBytes | Should -Be 999999999
            foreach ($field in 'Id', 'Name', 'InstallLocation', 'UninstallString', 'RegistryKey', 'Selectable', 'OwnsFolder', 'Source') {
                $stored.$field | Should -Be $plain.$field -Because $field
            }
        }

        It 'UA-17 measures the real size although the file holds another one' {
            Set-Cache (ConvertTo-Entry $script:Id '1.0' $script:Folder 999999999)
            $script:Value = 4000
            (Measure-SwUninstallFolder -Path $script:Folder -TimeoutSeconds 15).Bytes | Should -Be 4000
        }

        It 'UA-18 reads the registry again at every call' {
            [void](Get-Inventory)
            Add-App -KeyName 'Added' -EstimatedSize 5
            @((Get-Inventory).Programs | ForEach-Object { $_.Name }) | Should -Contain 'Added'
            $script:Entries.Remove('Added')
            @((Get-Inventory).Programs | ForEach-Object { $_.Name }) | Should -Not -Contain 'Added'
        }
    }

    Context 'order (UA-18)' {
        BeforeEach {
            Mock Measure-SwUninstallFolder { [pscustomobject]@{ Complete = $false; Bytes = [long]0 } }
        }

        It 'UA-18 sorts by size downwards with unknown sizes last' {
            Add-App -KeyName 'k1' -Name 'Unknown' -EstimatedSize 0
            Add-App -KeyName 'k2' -Name 'Small' -EstimatedSize 1
            Add-App -KeyName 'k3' -Name 'Big' -EstimatedSize 500
            Add-App -KeyName 'k4' -Name 'Middle' -EstimatedSize 100
            @((Get-Inventory -NoCacheWrite).Programs | ForEach-Object { $_.Name }) | Should -Be @('Big', 'Middle', 'Small', 'Unknown')
        }

        It 'UA-18 sorts equal sizes by name, ordinal and without regard to case' {
            Add-App -KeyName 'k1' -Name '_under' -EstimatedSize 10
            Add-App -KeyName 'k2' -Name 'Zeta' -EstimatedSize 10
            Add-App -KeyName 'k3' -Name 'beta' -EstimatedSize 10
            Add-App -KeyName 'k4' -Name 'Alpha' -EstimatedSize 10
            @((Get-Inventory -NoCacheWrite).Programs | ForEach-Object { $_.Name }) | Should -Be @('Alpha', 'beta', 'Zeta', '_under')
        }

        It 'UA-18 sorts equal sizes and names by id' {
            Add-App -KeyName 'k2' -Name 'Same' -EstimatedSize 10 -Version '2'
            Add-App -KeyName 'k1' -Name 'Same' -EstimatedSize 10 -Version '1'
            @((Get-Inventory -NoCacheWrite).Programs | ForEach-Object { $_.KeyName }) | Should -Be @('k1', 'k2')
        }

        It 'UA-18 orders store apps and registry programs together' {
            Add-App -KeyName 'k1' -Name 'Registry' -EstimatedSize 1
            $folder = New-App 5000
            Add-StorePackage 'Contoso.Store' $folder
            Mock Measure-SwUninstallFolder { [pscustomobject]@{ Complete = $true; Bytes = [long]5000 } }
            @((Get-Inventory -NoCacheWrite).Programs | ForEach-Object { $_.Name }) | Should -Be @('Contoso.Store', 'Registry')
        }
    }
}
