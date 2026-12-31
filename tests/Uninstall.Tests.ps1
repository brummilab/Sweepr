# Sweepr - tests of sw uninstall as one piece: from the registry and the Store through the menu and the question to
# the start of the uninstallers, the result, the folder lines and the log.
#
# Everything between the registry and the process start is the real code. Replaced are the machine around it: the
# registry (a table in this file), the Store commands (stand-ins that read a list in this file), the keys and the
# answer, the process start (it only records the command and does what the test says), the process table and the
# system folder. No uninstaller is started and nothing is written outside $TestDrive.
#
# $TestDrive lies below AppData on Windows, where no folder counts as the folder of one program. The folder rules
# therefore see the folders of a test as C:\Apps\...; the rules themselves are the real ones.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'bin', 'uninstall.ps1'))
    $script:Counter = 0
    $script:MachineRoot = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    $script:UserRoot = 'HKEY_CURRENT_USER\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    Set-Item -Path 'function:script:Test-RealFolderName' -Value (Get-Item -Path 'function:Test-SwUninstallFolderName').ScriptBlock

    # Stand-ins for the Store commands, on every host. The removal itself is replaced further below.
    function script:Get-AppxPackage {
        [CmdletBinding()]
        param([string]$Name)
        if ($script:StoreFails) { throw 'the Store cannot be read' }
        if ($Name) { return @($script:Packages | Where-Object { $_.Name -like $Name }) }
        $script:Packages
    }
    function script:Get-AppxPackageManifest {
        [CmdletBinding()]
        param([string]$Package)
        if (-not $script:Manifests.ContainsKey($Package)) { throw 'the manifest cannot be read' }
        [xml]$script:Manifests[$Package]
    }

    function script:P {
        param([string]$Base, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Parts)
        $result = $Base
        foreach ($part in $Parts) { $result = [System.IO.Path]::Combine($result, $part) }
        $result
    }
    function script:New-TestDir([string]$Path) { [void][System.IO.Directory]::CreateDirectory($Path); $Path }
    function script:New-TestFile([string]$Path, [string]$Content = 'MZ') {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Content)
        $Path
    }
    function script:Add-TestLine($Text) { $script:Lines.Add([string]$Text) }
    function script:Get-TestText { [regex]::Replace(($script:Lines -join "`n"), "$([char]27)\[[0-9;]*[A-Za-z]", '') }

    # A program with its own folder, an uninstaller in it and an entry in the registry table. The uninstaller
    # removes the entry unless the test sets another behavior. Gives folder, uninstaller and key.
    function script:Add-TestApp {
        param([string]$Name, [hashtable]$Values = @{}, [string]$Folder, [string]$File = 'uninstall.exe', [string]$Content = 'MZ', [string]$Root = $script:MachineRoot, [string]$KeyName = $Name)
        if (-not $Folder) { $Folder = P $script:Work $Name }
        $exe = New-TestFile (P $Folder $File) $Content
        $entry = @{ DisplayName = $Name; DisplayVersion = '1.0'; Publisher = 'Contoso'; EstimatedSize = 1024; UninstallString = '"' + $exe + '"'; InstallLocation = $Folder }
        foreach ($field in $Values.Keys) {
            if ($null -eq $Values[$field]) { $entry.Remove($field) }
            else { $entry[$field] = $Values[$field] }
        }
        $key = $Root + '\' + $KeyName
        $script:Registry[$key] = $entry
        $script:Behavior[$exe] = @{ Removes = @($key); ExitCode = 0; Hangs = $false; Then = $null }
        [pscustomobject]@{ Name = $Name; Folder = $Folder; Exe = $exe; Key = $key }
    }
    function script:Add-TestPackage([string]$Name, [hashtable]$Set = @{}) {
        $package = [pscustomobject]@{
            Name = $Name; PackageFullName = $Name + '_1.0.0.0_x64__abc'; Publisher = 'CN=Test'; Version = '1.0.0.0'; SignatureKind = 'Store'
            IsFramework = $false; IsResourcePackage = $false; IsBundle = $false; NonRemovable = $false; InstallLocation = $null
        }
        foreach ($field in $Set.Keys) { $package.$field = $Set[$field] }
        $script:Packages += $package
        $script:Manifests[$package.PackageFullName] = '<Package><Properties><DisplayName>' + $Name + '</DisplayName></Properties></Package>'
        $package
    }
    # The keys that tick these rows of the first page (counted from 0) and continue.
    function script:Set-TestChoice([int[]]$Rows) {
        $script:Keys.Clear()
        for ($row = 0; $row -le ($Rows | Measure-Object -Maximum).Maximum; $row++) {
            if ($row -gt 0) { $script:Keys.Enqueue(40) }
            if ($Rows -contains $row) { $script:Keys.Enqueue(32) }
        }
        $script:Keys.Enqueue(13)
    }
    function script:Get-TestStarted { @($script:Started | ForEach-Object { $_.FilePath }) }
    function script:Get-TestActions { @($script:Ops | ForEach-Object { $_.Action }) -join ',' }
}

Describe 'sw uninstall from the registry to the result' {
    BeforeEach {
        $script:Counter++
        $script:Work = New-TestDir (P $TestDrive ('m' + $script:Counter))
        $script:Sys = New-TestDir (P $script:Work 'win' 'System32')
        $script:Registry = @{}
        $script:Unreadable = @()
        $script:Packages = @()
        $script:Manifests = @{}
        $script:StoreFails = $false
        $script:Behavior = @{}
        $script:Keys = New-Object System.Collections.Generic.Queue[int]
        $script:Started = New-Object System.Collections.Generic.List[object]
        $script:StoreStarted = New-Object System.Collections.Generic.List[string]
        $script:Ops = New-Object System.Collections.Generic.List[object]
        $script:Lines = New-Object System.Collections.Generic.List[string]
        $script:Frames = New-Object System.Collections.Generic.List[object]
        $script:Measured = New-Object System.Collections.Generic.List[string]
        $script:Answer = 'y'
        $script:Saved = @{ Settle = $script:SwUninstallSettleSeconds; Timeout = $script:SwUninstallTimeoutMilliseconds; Config = $script:Config
            State = $script:SweeprDryRunMode; Env = $env:SWEEPR_DRY_RUN; Terminal = $env:WT_SESSION }
        $script:SwUninstallSettleSeconds = 0
        $script:Config = @{ ConfigPath = (P $script:Work 'sw' 'config'); CachePath = (New-TestDir (P $script:Work 'sw' 'cache')); WhitelistFile = (P $script:Work 'sw' 'whitelist') }
        $env:SWEEPR_DRY_RUN = $null
        $env:WT_SESSION = $null

        Mock Read-SwRegistryKey {
            $full = 'HKEY_CURRENT_USER\' + $Path
            if ($Hive -ceq 'LocalMachine') { $full = 'HKEY_LOCAL_MACHINE\' + $Path }
            if ($script:Unreadable -contains $full) { throw 'access denied' }
            if ($script:Registry.ContainsKey($full)) {
                $values = @($script:Registry[$full].Keys | ForEach-Object { [pscustomobject]@{ Name = $_; Kind = 'String'; Data = $script:Registry[$full][$_] } })
                return [pscustomobject]@{ Values = $values; SubKeyNames = [string[]]@() }
            }
            if ($full -notin $script:SwUninstallRegistryRoots) { return $null }
            $names = @($script:Registry.Keys | Where-Object { $_.StartsWith($full + '\') } | ForEach-Object { $_.Substring($full.Length + 1) })
            [pscustomobject]@{ Values = @(); SubKeyNames = [string[]]$names }
        }
        Mock Get-SwUninstallOtherUserEntries { [pscustomobject]@{ Entries = @(); Complete = $true; RootsRead = 0 } }
        Mock Get-SwUninstallTokenInfo { [pscustomobject]@{ ElevationType = 3; IsAdministrator = $false } }
        Mock Get-SwUninstallSystemFolder { $script:Sys }
        Mock Get-SwUninstallHostPaths { P $script:Work 'sweepr' 'pwsh.exe' }
        Mock Get-SwUninstallProcessTable {
            [pscustomobject]@{ ProcessId = 4; ParentProcessId = 0; CreationDate = [datetime]'2020-01-01'; Name = 'System'; ExecutablePath = $null }
            [pscustomobject]@{ ProcessId = 8; ParentProcessId = 4; CreationDate = [datetime]'2020-01-01'; Name = 'services.exe'; ExecutablePath = $null }
        }
        Mock Test-SwUninstallFixedDrive { $true }
        Mock Resolve-SwSafePath { $Path }
        Mock Test-SwUninstallFolderName {
            $folder = $Path
            if ($folder.StartsWith($script:Work)) { $folder = 'C:\Apps' + $folder.Substring($script:Work.Length).Replace('/', '\') }
            Test-RealFolderName -Path $folder
        }
        Mock Measure-SwUninstallFolder { $script:Measured.Add($Path); [pscustomobject]@{ Complete = $true; Bytes = [long]2048 } }
        Mock Start-SwUninstallNativeProcess {
            $script:Started.Add([pscustomobject]@{ FilePath = $FilePath; Arguments = $Arguments })
            $behavior = @{ Removes = @(); ExitCode = 0; Hangs = $false; Then = $null }
            if ($script:Behavior.ContainsKey($FilePath)) { $behavior = $script:Behavior[$FilePath] }
            foreach ($key in $behavior.Removes) { $script:Registry.Remove($key) }
            if ($behavior.Then) { $null = & $behavior.Then }
            [pscustomobject]@{ Id = 1000; HasExited = (-not $behavior.Hangs); ExitCode = $behavior.ExitCode }
        }
        Mock Start-SwUninstallStoreRemoval {
            $script:StoreStarted.Add($PackageFullName)
            $script:Packages = @($script:Packages | Where-Object { $_.PackageFullName -ne $PackageFullName })
            [pscustomobject]@{ IsCompleted = $true; Error = $null }
        }
        Mock Write-SwOperation { $script:Ops.Add([pscustomobject]@{ Action = $Action; Path = $Path; Detail = $Detail }) }
        Mock Test-SwInteractiveOutput { $true }
        Mock Test-SwOutputRedirected { $false }
        Mock Read-SwUninstallKey {
            if ($script:Keys.Count -eq 0) { throw 'no key is left in this test' }
            [pscustomobject]@{ VirtualKeyCode = $script:Keys.Dequeue(); Character = [char]0 }
        }
        Mock Clear-SwUninstallInputBuffer { }
        Mock Set-SwUninstallCtrlCInput { }
        Mock Test-SwUninstallCtrlCPressed { $false }
        Mock Read-Host { $script:Answer }
        Mock Clear-Host { }
        Mock Start-SwSpinner { }
        Mock Stop-SwSpinner { }
        Mock Write-Host { Add-TestLine $Object }
        Mock Write-SwInfo { Add-TestLine $Message }
        Mock Write-SwSuccess { Add-TestLine $Message }
        Mock Write-SwWarning { Add-TestLine $Message }
        Mock Write-SwError { Add-TestLine $Message }
        Mock Show-SwResultFrame { $script:Frames.Add([pscustomobject]@{ Heading = [string]$Heading; Details = @($Details) }) }
        Mock Get-SwConsoleSize { @{ Width = 100; Height = 40 } }
    }
    AfterEach {
        $script:SwUninstallSettleSeconds = $script:Saved.Settle
        $script:SwUninstallTimeoutMilliseconds = $script:Saved.Timeout
        $script:Config = $script:Saved.Config
        $script:SweeprDryRunMode = $script:Saved.State
        $env:SWEEPR_DRY_RUN = $script:Saved.Env
        $env:WT_SESSION = $script:Saved.Terminal
    }

    Context 'choosing and confirming' {
        It 'uninstalls the one program that was found, chosen and confirmed' {
            $app = Add-TestApp 'Contoso Editor'
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestStarted | Should -Be @($app.Exe)
            $script:Frames[0].Details | Should -Contain 'Removed: 1'
            Should -Invoke Read-Host -Times 1 -Exactly
        }

        It 'uninstalls the one chosen program out of several' {
            $null = Add-TestApp 'Alpha'
            $chosen = Add-TestApp 'Beta'
            $null = Add-TestApp 'Gamma'
            Set-TestChoice 1
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestStarted | Should -Be @($chosen.Exe)
            $script:Registry.Count | Should -Be 2
        }

        It 'uninstalls every chosen program once' {
            $first = Add-TestApp 'Alpha'
            $null = Add-TestApp 'Beta'
            $third = Add-TestApp 'Gamma'
            Set-TestChoice 0, 2
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestStarted | Should -Be @($first.Exe, $third.Exe)
        }

        It 'asks nothing and starts nothing after Esc' {
            $null = Add-TestApp 'Contoso Editor'
            $script:Keys.Enqueue(27)
            (Invoke-SwUninstallMain) | Should -Be 0
            Should -Invoke Read-Host -Times 0 -Exactly
            $script:Started.Count | Should -Be 0
            $script:Ops.Count | Should -Be 0
        }

        It 'starts nothing when the question is answered with no' {
            $null = Add-TestApp 'Contoso Editor'
            Set-TestChoice 0
            $script:Answer = 'n'
            (Invoke-SwUninstallMain) | Should -Be 0
            $script:Started.Count | Should -Be 0
            $script:Ops.Count | Should -Be 0
        }

        It 'shows no menu when there is no program' {
            (Invoke-SwUninstallMain) | Should -Be 0
            Should -Invoke Read-SwUninstallKey -Times 0 -Exactly
            Get-TestText | Should -Match 'No programs found\.'
        }

        It 'removes the chosen one of two programs with the same name and version' {
            $null = Add-TestApp 'Tool' -KeyName 'tool32' -Folder (P $script:Work 'Tool x86')
            $second = Add-TestApp 'Tool' -KeyName 'tool64' -Folder (P $script:Work 'Tool x64')
            Set-TestChoice 1
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestStarted | Should -Be @($second.Exe)
        }
    }

    Context 'the command that is started' {
        It 'starts an unknown uninstaller once, with the registered arguments' {
            $app = Add-TestApp 'Contoso Editor'
            $script:Registry[$app.Key].UninstallString += ' --mode remove'
            $script:Behavior[$app.Exe].Removes = @()
            $script:Behavior[$app.Exe].ExitCode = 5
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 1
            $script:Started.Count | Should -Be 1
            $script:Started[0].Arguments | Should -BeExactly '--mode remove'
        }

        It 'removes a Windows Installer product with a progress window and without a restart' {
            $code = '{11111111-2222-3333-4444-555555555555}'
            $msiexec = New-TestFile (P $script:Sys 'msiexec.exe')
            $app = Add-TestApp 'Msi App' -KeyName $code -Values @{ UninstallString = 'MsiExec.exe /I' + $code; WindowsInstaller = 1 }
            $script:Behavior[$msiexec] = @{ Removes = @($app.Key); ExitCode = 0; Hangs = $false; Then = $null }
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestStarted | Should -Be @($msiexec)
            $script:Started[0].Arguments | Should -BeExactly ('/x ' + $code + ' /passive /norestart REBOOT=ReallySuppress')
        }

        It 'prefers the quiet command of the vendor' {
            $app = Add-TestApp 'Quiet App'
            $script:Registry[$app.Key].QuietUninstallString = '"' + $app.Exe + '" --quiet'
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            $script:Started.Count | Should -Be 1
            $script:Started[0].Arguments | Should -BeExactly '--quiet'
        }

        It 'adds the Inno Setup switches only with the data file beside the uninstaller: <WithData>' -TestCases @(
            @{ WithData = $true; Arguments = '/SILENT /SUPPRESSMSGBOXES /NORESTART' }
            @{ WithData = $false; Arguments = '' }
        ) {
            $app = Add-TestApp 'Inno App' -File 'unins000.exe'
            if ($WithData) { $null = New-TestFile (P $app.Folder 'unins000.dat') }
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            $script:Started[0].Arguments | Should -BeExactly $Arguments
        }

        It 'adds /S only to a file with the NSIS marker: <Content>' -TestCases @(
            @{ Content = 'MZ NullsoftInst'; Arguments = '/S' }
            @{ Content = 'MZ something else'; Arguments = '' }
        ) {
            $null = Add-TestApp 'Nsis App' -Content $Content
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            $script:Started[0].Arguments | Should -BeExactly $Arguments
        }

        It 'keeps the quiet command of Proton Pass 1.37.0 when it names another program than Update.exe' {
            $app = Add-TestApp 'Proton Pass' -File 'Update.exe' -Values @{ DisplayVersion = '1.37.0'; Publisher = 'Proton AG' }
            $other = New-TestFile (P $app.Folder 'Other.exe')
            $script:Registry[$app.Key].UninstallString += ' --uninstall'
            $script:Registry[$app.Key].QuietUninstallString = '"' + $other + '" --uninstall -s'
            Set-TestChoice 0
            $null = Invoke-SwUninstallMain
            Get-TestStarted | Should -Be @($other)
            $script:Started[0].Arguments | Should -BeExactly '--uninstall -s'
        }

        It 'starts nothing when the registered uninstaller does not exist' {
            $app = Add-TestApp 'Contoso Editor'
            [System.IO.File]::Delete($app.Exe)
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 1
            $script:Started.Count | Should -Be 0
            Get-TestText | Should -Match 'no runnable uninstaller'
            Get-TestActions | Should -BeExactly 'FAILED'
            $script:Ops[0].Detail | Should -Match ([regex]::Escape('registered "' + $app.Exe + '"'))
        }
    }

    Context 'the result' {
        It 'ends the run at the time limit, also when the entry is gone by then' {
            $slow = Add-TestApp 'Alpha'
            $next = Add-TestApp 'Beta'
            $script:Behavior[$slow.Exe].Hangs = $true
            $script:SwUninstallTimeoutMilliseconds = 700
            Set-TestChoice 0, 1
            (Invoke-SwUninstallMain) | Should -Be 1
            $script:Registry.ContainsKey($slow.Key) | Should -BeFalse
            $script:Registry.ContainsKey($next.Key) | Should -BeTrue
            Get-TestStarted | Should -Be @($slow.Exe)
            $script:Frames[0].Details | Should -Contain 'Removed: 0'
            $script:Frames[0].Details | Should -Contain 'Not started: 1'
            Get-TestText | Should -Match 'Not started \(time limit reached\): Beta'
            Get-TestText | Should -Not -Match 'left behind|shared or unclear'
        }

        It 'does not believe exit code 0 while the entry is still there, and names no folder' {
            $app = Add-TestApp 'Contoso Editor'
            $script:Behavior[$app.Exe].Removes = @()
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 1
            $script:Frames[0].Details | Should -Contain 'Still installed: 1'
            Get-TestText | Should -Not -Match 'left behind|shared or unclear'
            [System.IO.File]::Exists($app.Exe) | Should -BeTrue
        }

        It 'logs folder, key and command with the start and with the result <Action>' -TestCases @(
            @{ Action = 'UNINSTALLED'; Gone = $true }
            @{ Action = 'FAILED'; Gone = $false }
        ) {
            $app = Add-TestApp 'Contoso Editor'
            if (-not $Gone) { $script:Behavior[$app.Exe].Removes = @() }
            Set-TestChoice 0
            $null = Invoke-SwUninstallMain
            Get-TestActions | Should -BeExactly ('STARTED,' + $Action)
            foreach ($line in $script:Ops) {
                $line.Path | Should -BeExactly 'Contoso Editor'
                $line.Detail | Should -Match ([regex]::Escape('location ' + $app.Folder + '; key ' + $app.Key + '; command ' + $app.Exe))
            }
        }

        It 'names a program as still installed while a second entry of it remains' {
            $app = Add-TestApp 'Twin'
            $null = Add-TestApp 'Twin' -KeyName 'Twin copy'
            $script:Behavior[$app.Exe].Removes = @($app.Key)
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 1
            Get-TestText | Should -Match 'another registration remains'
            Get-TestText | Should -Not -Match 'left behind|shared or unclear'
        }

        It 'never takes an entry without a key path for removed: "<KeyPath>"' -TestCases @(
            @{ KeyPath = '' }, @{ KeyPath = 'HKLM:\SOFTWARE\Contoso' }
        ) {
            Get-SwUninstallEntryState -KeyPath $KeyPath | Should -BeExactly 'Unknown'
        }
    }

    Context 'the folder that stays' {
        It 'names the own folder of a removed program as left behind and leaves it alone' {
            $app = Add-TestApp 'Contoso Editor'
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestText | Should -Match ([regex]::Escape('Contoso Editor: left behind: ' + $app.Folder + ' ('))
            [System.IO.File]::Exists($app.Exe) | Should -BeTrue
        }

        It 'never calls the shared folder "<Name>" left behind and does not measure it' -TestCases @(
            @{ Name = 'Program Files' }, @{ Name = 'Program Files (x86)' }, @{ Name = 'Common Files' }, @{ Name = 'AppData' }
            @{ Name = 'Downloads' }, @{ Name = 'Microsoft' }, @{ Name = 'Package Cache' }
        ) {
            $folder = P $script:Work $Name
            $null = Add-TestApp 'Contoso Editor' -Folder $folder
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestText | Should -Match ([regex]::Escape('Contoso Editor: shared or unclear, check yourself: ' + $folder + ' (not measured)'))
            $script:Measured | Should -Not -Contain $folder
        }

        It 'never calls <Label> of a Steam library left behind' -TestCases @(
            @{ Label = 'the root with its games'; Relative = @('SteamLibrary') }
            @{ Label = 'steamapps'; Relative = @('SteamLibrary', 'steamapps') }
            @{ Label = 'the folder of all games'; Relative = @('SteamLibrary', 'steamapps', 'common') }
            @{ Label = 'the workshop'; Relative = @('SteamLibrary', 'steamapps', 'workshop', 'content') }
        ) {
            $null = New-TestDir (P $script:Work 'SteamLibrary' 'steamapps' 'common' 'Some Game')
            $folder = P $script:Work @Relative
            $null = Add-TestApp 'Contoso Launcher' -Folder $folder
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestText | Should -Match ([regex]::Escape('shared or unclear, check yourself: ' + $folder))
            Get-TestText | Should -Not -Match 'left behind:'
        }

        It 'names the folder of one game in a Steam library as left behind' {
            $folder = P $script:Work 'SteamLibrary' 'steamapps' 'common' 'Some Game'
            $null = Add-TestApp 'Some Game' -Folder $folder
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestText | Should -Match ([regex]::Escape('Some Game: left behind: ' + $folder))
        }

        It 'does not call a folder with <Marker> left behind' -TestCases @(
            @{ Marker = 'saves' }, @{ Marker = 'Library\steamapps' }, @{ Marker = 'Library\libraryfolder.vdf' }, @{ Marker = 'OneGame\goggame-42.info' }
        ) {
            $app = Add-TestApp 'Emulator'
            $parts = $Marker.Split('\')
            if ($Marker -like '*.*') { $null = New-TestFile (P $app.Folder @parts) }
            else { $null = New-TestDir (P $app.Folder @parts) }
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestText | Should -Match ([regex]::Escape('shared or unclear, check yourself: ' + $app.Folder))
        }

        It 'is not misled by names that only resemble game files' {
            $app = Add-TestApp 'Ordinary'
            foreach ($name in 'goggame-not-info.txt', 'galaxy-2.0.db.backup', 'libraryfolder.vdf.txt') { $null = New-TestFile (P $app.Folder $name) }
            $null = New-TestDir (P $app.Folder 'bioshelpers')
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestText | Should -Match ([regex]::Escape('left behind: ' + $app.Folder))
        }

        It 'judges the content after the uninstaller has run' {
            $app = Add-TestApp 'Emulator'
            $script:LateFolder = P $app.Folder 'saves'
            $script:Behavior[$app.Exe].Then = { [void][System.IO.Directory]::CreateDirectory($script:LateFolder) }
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestText | Should -Match ([regex]::Escape('shared or unclear, check yourself: ' + $app.Folder))
        }

        It 'does not call a folder left behind when another program has <Relation>' -TestCases @(
            @{ Relation = 'the same folder' }, @{ Relation = 'a folder inside it' }, @{ Relation = 'the folder above it' }
        ) {
            $app = Add-TestApp 'Alpha' -Folder (P $script:Work 'Suite' 'Alpha')
            $folder = $app.Folder
            if ($Relation -eq 'a folder inside it') { $folder = P $app.Folder 'Plugin' }
            if ($Relation -eq 'the folder above it') { $folder = P $script:Work 'Suite' }
            $null = Add-TestApp 'Beta' -Folder $folder -File 'remove-beta.exe'
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestText | Should -Match ([regex]::Escape('Alpha: shared or unclear, check yourself: ' + $app.Folder))
        }

        It 'counts a component that the list hides as an owner' {
            $app = Add-TestApp 'Alpha'
            $null = Add-TestApp 'Hidden part' -Folder (P $app.Folder 'Part') -Values @{ SystemComponent = 1 }
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestText | Should -Match ([regex]::Escape('Alpha: shared or unclear, check yourself: ' + $app.Folder))
        }

        It 'is not held back by a program whose folder only starts with the same name' {
            $app = Add-TestApp 'Tool'
            $null = Add-TestApp 'Tool2'
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestText | Should -Match ([regex]::Escape('Tool: left behind: ' + $app.Folder + ' ('))
        }

        It 'calls no folder left behind when <Label>' -TestCases @(
            @{ Label = 'an entry cannot be read'; Break = 'entry' }
            @{ Label = 'the Store cannot be read'; Break = 'store' }
            @{ Label = 'the install folder of a program cannot be understood'; Break = 'location' }
            @{ Label = 'the install folder of a package cannot be understood'; Break = 'package' }
        ) {
            $app = Add-TestApp 'Alpha'
            $other = Add-TestApp 'Beta'
            if ($Break -eq 'entry') { $script:Unreadable = @($other.Key) }
            if ($Break -eq 'store') { $script:StoreFails = $true }
            if ($Break -eq 'location') { $script:Registry[$other.Key].InstallLocation = 'relative\folder' }
            if ($Break -eq 'package') { $null = Add-TestPackage 'Contoso.Notes' @{ InstallLocation = 'relative\folder' } }
            # The rows are sorted by size; the package has none and comes last.
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestStarted | Should -Be @($app.Exe)
            Get-TestText | Should -Match ([regex]::Escape('Alpha: shared or unclear, check yourself: ' + $app.Folder))
        }
    }

    Context 'the programs that are found' {
        It 'neither reads nor removes a program list stored by an earlier version' {
            $stored = '[{"Name":"Stale App","Source":"Registry","RegistryKey":"HKLM-test\\stale","SizeKB":1}]'
            $files = @(foreach ($version in 5, 6) { New-TestFile (P $script:Config.CachePath ('app_scan_cache_v' + $version + '.json')) $stored })
            $null = Add-TestApp 'Contoso Editor'
            (Invoke-SwUninstallMain -List $true) | Should -Be 0
            Get-TestText | Should -Match 'Contoso Editor'
            Get-TestText | Should -Not -Match 'Stale App'
            foreach ($file in $files) { [System.IO.File]::ReadAllText($file) | Should -BeExactly $stored }
        }

        It 'keeps two programs apart that differ only in the folder, when <Count> of them hold saved games' -TestCases @(@{ Count = 1 }, @{ Count = 2 }) {
            $apps = @(foreach ($name in 'A', 'B') { Add-TestApp 'Same emulator' -KeyName $name -Folder (P $script:Work ('Emulator ' + $name)) })
            foreach ($app in @($apps | Select-Object -First $Count)) { $null = New-TestDir (P $app.Folder 'saves') }
            $found = @((Get-SwUninstallInventory).Programs)
            @($found | ForEach-Object { $_.InstallLocation } | Sort-Object) | Should -Be @($apps | ForEach-Object { $_.Folder } | Sort-Object)
        }

        It 'keeps the registered size of a program in a shared folder and does not measure it' {
            $folder = P $script:Work 'Program Files'
            $null = Add-TestApp 'Container app' -Folder $folder -Values @{ EstimatedSize = 70987979 }
            $found = @((Get-SwUninstallInventory).Programs)
            $found[0].InstallLocation | Should -BeExactly $folder
            $found[0].SizeBytes | Should -Be ([long]70987979 * 1024)
            $script:Measured.Count | Should -Be 0
        }

        It 'measures a size that cannot be right, also in a folder with saved games' {
            $app = Add-TestApp 'Emulator' -Values @{ EstimatedSize = 70987979 }
            $null = New-TestDir (P $app.Folder 'saves')
            @((Get-SwUninstallInventory).Programs)[0].SizeBytes | Should -Be 2048
        }

        It 'lists a program once that is registered by its installer and by itself, with the measured size' {
            $code = '{3BF1D48C-7A7B-4E4F-9D1F-0123456789AB}'
            $app = Add-TestApp 'RustDesk' -KeyName $code -Values @{ UninstallString = 'MsiExec.exe /X' + $code; WindowsInstaller = 1; EstimatedSize = 70987979 }
            $null = Add-TestApp 'RustDesk' -Values @{ EstimatedSize = $null }
            $found = @((Get-SwUninstallInventory).Programs)
            $found.Count | Should -Be 1
            $found[0].InstallLocation | Should -BeExactly $app.Folder
            $found[0].SizeBytes | Should -Be 2048
            $found[0].MergedKeys.Count | Should -Be 2
        }
    }

    Context 'Store apps' {
        It 'removes exactly the chosen package' {
            $package = Add-TestPackage 'Contoso.Notes'
            $null = Add-TestPackage 'Contoso.Paint'
            Set-TestChoice 0
            (Invoke-SwUninstallMain) | Should -Be 0
            @($script:StoreStarted) | Should -Be @($package.PackageFullName)
            Get-TestActions | Should -BeExactly 'STARTED,UNINSTALLED'
        }

        It 'removes nothing when the package is <State> by the time of the answer' -TestCases @(
            @{ State = 'a system package'; Code = 1; Action = 'SKIPPED' }
            @{ State = 'another version'; Code = 1; Action = 'SKIPPED' }
            @{ State = 'the menu entry of a desktop program'; Code = 1; Action = 'SKIPPED' }
            @{ State = 'not readable'; Code = 1; Action = 'SKIPPED' }
            @{ State = 'without a readable manifest'; Code = 1; Action = 'SKIPPED' }
            @{ State = 'already gone'; Code = 0; Action = 'SKIPPED' }
        ) {
            $script:Current = Add-TestPackage 'Contoso.Notes'
            $script:Change = $State
            Set-TestChoice 0
            Mock Read-Host {
                switch ($script:Change) {
                    'a system package' { $script:Current.SignatureKind = 'System' }
                    'another version' { $script:Current.PackageFullName = 'Contoso.Notes_2.0.0.0_x64__abc' }
                    'the menu entry of a desktop program' {
                        $script:Manifests[$script:Current.PackageFullName] = '<Package><Properties><AllowExternalContent>true</AllowExternalContent></Properties></Package>'
                    }
                    'not readable' { $script:StoreFails = $true }
                    'without a readable manifest' { $script:Manifests = @{} }
                    'already gone' { $script:Packages = @() }
                }
                'y'
            }
            (Invoke-SwUninstallMain) | Should -Be $Code
            $script:StoreStarted.Count | Should -Be 0
            Get-TestActions | Should -BeExactly $Action
        }

        It 'counts a package in the preview only when it may be removed now: <Eligible>' -TestCases @(
            @{ Eligible = $true; Count = 1 }, @{ Eligible = $false; Count = 0 }
        ) {
            $package = Add-TestPackage 'Contoso.Notes'
            if (-not $Eligible) { $script:Manifests = @{} }
            Set-TestChoice 0
            (Invoke-SwUninstallMain -DryRun $true) | Should -Be 0
            $script:Frames[0].Details | Should -Contain ('Would uninstall: ' + $Count)
            Get-TestText | Should -Match ([regex]::Escape($package.PackageFullName))
            $script:StoreStarted.Count | Should -Be 0
            $script:Ops.Count | Should -Be 0
        }

        It 'does not offer the Game Bar under a friendly name' {
            $package = Add-TestPackage 'Microsoft.XboxGamingOverlay'
            $script:Manifests[$package.PackageFullName] = '<Package><Properties><DisplayName>Nice Game Tool</DisplayName></Properties></Package>'
            (Invoke-SwUninstallMain -List $true) | Should -Be 0
            Get-TestText | Should -Not -Match 'Nice Game Tool'
            Get-TestText | Should -Match 'Not listed: 1 protected'
        }
    }
}
