# Sweepr - system state as data (lib/core/health.ps1), the data that sw check and sw optimize share
#
# Every function of the module:
#   - is read-only and never needs administrator rights for what it can read
#   - never throws for missing data, never writes to the console, never starts a spinner
#   - returns one object with Measured [bool] and Reason [string]. What could not be read is marked
#     (Measured = $false, values $null), never reported as zero or as healthy.
# The module reads the system only through its seams: Invoke-SwCimQuery (CIM), Read-SwRegistryKey (registry),
# Get-SwKnownFolder and Get-SwFolderFiles (Startup folders), Invoke-SwBoundedJob (the update catalog, built on the
# job cmdlets), Get-SwSystemDrive and Test-SwAdmin. These tests mock the seams; nothing real is read.
#
#   Get-SwDiskInfo        Drives: Drive ('C:'), Label, FileSystem, SizeBytes, FreeBytes [long],
#                         FreePercent [double, 1 decimal], IsSystem [bool], Health (Healthy|Warning|Unhealthy|NotRead)
#                         fixed disks only; Health NotRead when the storage queries fail, sizes stay
#   Get-SwMemoryInfo      TotalBytes, FreeBytes, UsedBytes [long], UsedPercent [double, 1 decimal]
#   Get-SwUptimeInfo      [-Now <datetime>]  LastBoot [datetime], UptimeDays [double, 1 decimal]
#   Get-SwUpdateInfo      [-Count <int> = 5] [-Now <datetime>]  LastInstalledOn [datetime], Recent: Id, Description,
#                         InstalledOn (newest first, entries without a date are ignored)
#   Get-SwPendingUpdates  [-TimeoutSeconds <int> = 10]  Total, Important [int]; local catalog only,
#                         in a bounded job that is always stopped and removed; unknown is never 0
#   Get-SwStartupInfo     Entries: Name, Command, Source, Active; Count [int] (active entries); Registered [int];
#                         Missing [string[]] = sources that could not be read (Measured stays $true while at least
#                         one source was read)
#   Get-SwRebootInfo      Pending [bool or $null]
#   Get-SwHealth          one object: IsAdmin, Disks, Memory, Uptime, Updates, PendingUpdates, Startup, Reboot (the results
#                         of the functions above), NotMeasured (Name, Reason for every part with Measured = $false) and
#                         Findings. Calls every part, also without administrator rights; one failing part never hides
#                         the others.

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    $script:LibDir = Join-Path $script:Root 'lib'
    foreach ($module in @('core\base', 'core\log', 'core\ui', 'core\file_ops')) {
        . (Join-Path $script:LibDir "$module.ps1")
    }
    $healthScript = Join-Path $script:LibDir 'core\health.ps1'
    if (Test-Path -LiteralPath $healthScript) { . $healthScript }

    $script:Is64 = [System.Environment]::Is64BitOperatingSystem

    # Plain functions stand in for cmdlets that change the system, so that Pester can count them on every platform.
    function script:Optimize-Volume { [CmdletBinding()] param($DriveLetter) }
    function script:Repair-Volume { [CmdletBinding()] param($DriveLetter) }
    function script:Repair-WindowsImage { [CmdletBinding()] param([switch]$Online, [switch]$CheckHealth, [switch]$RestoreHealth, [switch]$NoRestart) }
    function script:Clear-DnsClientCache { [CmdletBinding()] param() }
    foreach ($name in @('Stop-Service', 'Set-Service', 'Restart-Service', 'Restart-Computer')) {
        if (-not (Get-Command $name -ErrorAction SilentlyContinue)) { Set-Item -Path "function:script:$name" -Value { param() } }
    }
    $script:ChangingCommands = @(
        'New-Item', 'Set-Content', 'Add-Content', 'Out-File', 'Move-Item', 'Copy-Item', 'Rename-Item', 'Clear-Content',
        'Remove-Item', 'Set-ItemProperty', 'New-ItemProperty', 'Remove-ItemProperty', 'Start-Process', 'Stop-Service',
        'Set-Service', 'Restart-Service', 'Restart-Computer', 'Optimize-Volume', 'Repair-Volume', 'Repair-WindowsImage',
        'Clear-DnsClientCache', 'Clear-Host', 'Read-Host'
    )
    # Job cmdlets coerce their typed Job[] argument before Pester's mock runs; untyped seams avoid a real worker.
    function script:Start-Job { param($ScriptBlock) throw 'Start-Job must be mocked' }
    function script:Wait-Job { param($Job, $Timeout) throw 'Wait-Job must be mocked' }
    function script:Receive-Job { param($Job, $ErrorAction) throw 'Receive-Job must be mocked' }
    function script:Stop-Job { param($Job, $ErrorAction) throw 'Stop-Job must be mocked' }
    function script:Remove-Job { param($Job, [switch]$Force, $ErrorAction) throw 'Remove-Job must be mocked' }

    # A row of the installed-update list as CIM gives it: the raw InstalledOn sits in CimInstanceProperties.
    function script:New-HotFix([string]$Id, [string]$Description, $InstalledOn) {
        return [pscustomobject]@{
            HotFixID = $Id; Description = $Description
            CimInstanceProperties = @{ InstalledOn = [pscustomobject]@{ Value = $InstalledOn } }
        }
    }

    # One CIM answer for every class a health function may ask for; honours the filters it sends.
    function script:Get-FakeCim {
        param([string]$ClassName, [string]$Namespace, [string]$Filter)
        if ($script:CimFails -contains $ClassName) { throw ('Access is denied: ' + $ClassName) }
        switch ($ClassName) {
            'Win32_OperatingSystem' { return $script:FakeOs }
            'Win32_LogicalDisk' {
                $disks = @($script:FakeDisks)
                if ($Filter -match 'DriveType\s*=\s*3') { $disks = @($disks | Where-Object { $_.DriveType -eq 3 }) }
                return $disks
            }
            'MSFT_Partition' {
                if ($Filter -match "DriveLetter='([A-Za-z])'") { return [pscustomobject]@{ DriveLetter = $Matches[1]; DiskNumber = 0 } }
                return @()
            }
            'MSFT_Disk' { return [pscustomobject]@{ Number = 0; FriendlyName = 'Example Disk'; BusType = 17; HealthStatus = $script:DiskHealthCode } }
            'MSFT_PhysicalDisk' { return [pscustomobject]@{ FriendlyName = 'Example Disk'; DeviceId = '0'; HealthStatus = $script:DiskHealthCode; MediaType = 4 } }
            'Win32_Volume' { return @() }
            'Win32_QuickFixEngineering' { return @($script:HotFixes) }
        }
        return @()
    }

    # The Run keys, the Startup folders and the restart markers as the seams give them.
    function script:Set-StartSources {
        $script:RegistryFails = @()
        $script:FolderFails = $false
        Mock Read-SwRegistryKey {
            $where = "$Hive\$Path"
            foreach ($pattern in $script:RegistryFails) { if ($where -like $pattern) { throw 'Requested registry access is not allowed' } }
            if ($script:NoKeys) { return $null }
            if ($Path -like '*StartupApproved*' -or $Path -like '*RebootPending' -or $Path -like '*RebootRequired') { return $null }
            if ($Path -like '*WOW6432Node*\Run') {
                return [pscustomobject]@{ SubKeyNames = [string[]]@(); Values = @([pscustomobject]@{ Name = 'ExampleUpdater'; Kind = 'String'; Data = '"C:\Example\updater.exe" /silent' }) }
            }
            if ($Hive -ceq 'LocalMachine' -and $Path -like '*\Run') {
                return [pscustomobject]@{ SubKeyNames = [string[]]@(); Values = @([pscustomobject]@{ Name = 'SecurityTray'; Kind = 'ExpandString'; Data = 'C:\Example\tray.exe' }) }
            }
            if ($Hive -ceq 'CurrentUser' -and $Path -like '*\Run') {
                return [pscustomobject]@{ SubKeyNames = [string[]]@(); Values = @(
                        [pscustomobject]@{ Name = 'NotesSync'; Kind = 'String'; Data = '"C:\Example\sync.exe" --background' }
                        [pscustomobject]@{ Name = 'ChatApp'; Kind = 'String'; Data = 'C:\Example\chat.exe' }
                        [pscustomobject]@{ Name = 'Flags'; Kind = 'DWord'; Data = 1 }
                        [pscustomobject]@{ Name = 'Empty'; Kind = 'String'; Data = '   ' }
                        [pscustomobject]@{ Name = ''; Kind = 'String'; Data = 'C:\Example\default.exe' }
                    )
                }
            }
            return $null
        }
        Mock Get-SwKnownFolder { if ($Name -ceq 'Startup') { return 'C:\Example\Startup' } return 'C:\Example\CommonStartup' }
        Mock Get-SwFolderFiles {
            if ($script:FolderFails) { throw 'Access is denied' }
            if ($script:NoKeys) { return [pscustomobject]@{ Exists = $false; Files = @() } }
            if ($Path -ceq 'C:\Example\Startup') {
                return [pscustomobject]@{ Exists = $true; Files = @(
                        [pscustomobject]@{ Name = 'Example Tool.lnk'; FullName = 'C:\Example\Startup\Example Tool.lnk'; Hidden = $false; System = $false }
                        [pscustomobject]@{ Name = 'desktop.ini'; FullName = 'C:\Example\Startup\desktop.ini'; Hidden = $true; System = $true }
                    )
                }
            }
            return [pscustomobject]@{ Exists = $false; Files = @() }
        }
    }

    # The bounded job of the update catalog, at the level of the job cmdlets.
    function script:Set-UpdateJob {
        param($Result)
        $script:UpdateJob = [pscustomobject]@{ State = 'Completed'; ChildJobs = @() }
        $script:UpdateResult = $Result
        Mock Start-Job { $script:UpdateJob }
        Mock Wait-Job { $script:UpdateJob }
        Mock Receive-Job { $script:UpdateResult }
        Mock Stop-Job {}
        Mock Remove-Job {}
        # An in-process COM query could stall or go online; it has to run in the bounded job.
        Mock New-Object { throw 'COM must run in the isolated job' } -ParameterFilter { $ComObject -eq 'Microsoft.Update.Session' }
    }

    # Loads one lib file in a brand-new PowerShell process, with nothing loaded before it.
    function script:Invoke-FreshLoad {
        param([string]$File, [string[]]$Functions)
        $dataDir = Join-Path $TestDrive 'fresh-data'
        [void][IO.Directory]::CreateDirectory($dataDir)
        $checks = ($Functions | ForEach-Object { "if (Get-Command $_ -CommandType Function -ErrorAction SilentlyContinue) { 'FOUND $_' } else { 'MISSING $_' }" }) -join '; '
        # Windows PowerShell 5.1 writes progress records (e.g. "Preparing modules for first use.")
        # to a redirected stderr as CLIXML. Progress is not an error, so silence it; real errors
        # still reach stderr and fail the check.
        $command = "`$ProgressPreference = 'SilentlyContinue'; `$ErrorActionPreference = 'Stop'; . '" + $File.Replace("'", "''") + "'; $checks"
        $start = New-Object System.Diagnostics.ProcessStartInfo
        $start.FileName = (Get-Process -Id $PID).Path
        $start.Arguments = '-NoProfile -NonInteractive -EncodedCommand ' + [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        $start.EnvironmentVariables['SWEEPR_DATA_DIR'] = $dataDir
        $start.EnvironmentVariables['SWEEPR_NO_OPLOG'] = '1'
        $process = [System.Diagnostics.Process]::Start($start)
        try {
            $stdout = $process.StandardOutput.ReadToEndAsync()
            $stderr = $process.StandardError.ReadToEndAsync()
            if (-not $process.WaitForExit(120000)) { $process.Kill(); throw 'fresh process timed out' }
            [void]$stdout.Wait(5000); [void]$stderr.Wait(5000)
            return [pscustomobject]@{ ExitCode = $process.ExitCode; Out = $stdout.Result; Err = $stderr.Result }
        }
        finally { $process.Dispose() }
    }
}

Describe 'System state data' {
    BeforeEach {
        $script:Now = [datetime]'2026-10-25T12:00:00'
        $script:Boot = [datetime]'2026-10-20T08:00:00'
        $script:FakeOs = [pscustomobject]@{ Caption = 'Example OS'; TotalVisibleMemorySize = 8388608; FreePhysicalMemory = 2097152; LastBootUpTime = $script:Boot }
        $script:FakeDisks = @(
            [pscustomobject]@{ DeviceID = 'C:'; DriveType = 3; Size = 107374182400; FreeSpace = 26843545600; VolumeName = 'System'; FileSystem = 'NTFS' }
            [pscustomobject]@{ DeviceID = 'D:'; DriveType = 3; Size = 214748364800; FreeSpace = 161061273600; VolumeName = 'Data'; FileSystem = 'NTFS' }
            [pscustomobject]@{ DeviceID = 'E:'; DriveType = 5; Size = 0; FreeSpace = 0; VolumeName = ''; FileSystem = '' }
        )
        $script:HotFixes = @()
        $script:CimFails = @()
        $script:DiskHealthCode = 0
        $script:NoKeys = $false
        Mock Invoke-SwCimQuery { Get-FakeCim -ClassName $ClassName -Namespace $Namespace -Filter $Filter }
        Mock Get-SwSystemDrive { 'C:' }
        Mock Test-SwAdmin { $false }
        Mock Start-SwSpinner {}
        Mock Stop-SwSpinner {}
        Mock Get-SwImageHealth { throw 'the image check is not part of the system state' }
        Mock Get-SwPowerState { throw 'the power state is not part of the system state' }
        Set-StartSources
        foreach ($name in $script:ChangingCommands) { Mock $name ([scriptblock]::Create("throw '$name must not run'")) }
    }

    Context 'Interface' {
        It 'Defines the data functions in lib/core/health.ps1' {
            foreach ($name in @('Get-SwDiskInfo', 'Get-SwMemoryInfo', 'Get-SwUptimeInfo', 'Get-SwUpdateInfo', 'Get-SwPendingUpdates', 'Get-SwStartupInfo', 'Get-SwRebootInfo', 'Get-SwHealth')) {
                Get-Command $name -CommandType Function -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty -Because "$name belongs to lib/core/health.ps1"
            }
        }
    }

    Context 'Get-SwDiskInfo' {
        It 'Returns the fixed disks with size, free space, label, file system and system flag' {
            $info = Get-SwDiskInfo -Now $script:Now
            $info.Measured | Should -BeTrue
            $drives = @($info.Drives)
            @($drives | ForEach-Object Drive) | Should -Be @('C:', 'D:')
            $c = $drives[0]
            $c.Label | Should -Be 'System'
            $c.FileSystem | Should -Be 'NTFS'
            $c.SizeBytes | Should -BeOfType [long]
            $c.SizeBytes | Should -Be 107374182400
            $c.FreeBytes | Should -Be 26843545600
            $c.FreePercent | Should -Be 25
            $c.IsSystem | Should -BeTrue
            $drives[1].FreePercent | Should -Be 75
            $drives[1].IsSystem | Should -BeFalse
        }

        It 'Reports the disk health <Status> of the drive' -TestCases @(
            @{ Code = 0; Status = 'Healthy' }, @{ Code = 1; Status = 'Warning' }, @{ Code = 2; Status = 'Unhealthy' }
        ) {
            param($Code, $Status)
            $script:DiskHealthCode = $Code
            $info = Get-SwDiskInfo -Now $script:Now
            foreach ($drive in @($info.Drives)) { $drive.Health | Should -BeExactly $Status }
        }

        It 'Keeps sizes and marks the health NotRead when the storage queries are not allowed' {
            $script:CimFails = @('MSFT_Partition', 'MSFT_Disk', 'MSFT_PhysicalDisk')
            $info = Get-SwDiskInfo -Now $script:Now
            $info.Measured | Should -BeTrue
            @($info.Drives).Count | Should -Be 2
            foreach ($drive in @($info.Drives)) {
                $drive.Health | Should -BeExactly 'NotRead'
                $drive.SizeBytes | Should -BeGreaterThan 0
            }
        }

        It 'Reports an empty or unrecognised health status as NotRead, not as Healthy' -TestCases @(
            @{ Code = $null }, @{ Code = 5 }, @{ Code = 'Healthy' }
        ) {
            param($Code)
            $script:DiskHealthCode = $Code
            foreach ($drive in @((Get-SwDiskInfo -Now $script:Now).Drives)) { $drive.Health | Should -BeExactly 'NotRead' }
        }

        It 'Marks the disks as not measured when CIM fails' {
            Mock Invoke-SwCimQuery { throw 'CIM is not available' }
            $info = Get-SwDiskInfo -Now $script:Now
            $info.Measured | Should -BeFalse
            $info.Reason | Should -Not -BeNullOrEmpty
            @($info.Drives).Count | Should -Be 0
        }
    }

    Context 'Get-SwMemoryInfo' {
        It 'Converts the kilobyte counters of the operating system to bytes' {
            $info = Get-SwMemoryInfo
            $info.Measured | Should -BeTrue
            $info.TotalBytes | Should -BeOfType [long]
            $info.TotalBytes | Should -Be 8589934592
            $info.FreeBytes | Should -Be 2147483648
            $info.UsedBytes | Should -Be 6442450944
            $info.UsedPercent | Should -Be 75
        }

        It 'Marks memory as not measured when CIM fails, with no zero values' {
            Mock Invoke-SwCimQuery { throw 'CIM is not available' }
            $info = Get-SwMemoryInfo
            $info.Measured | Should -BeFalse
            $info.Reason | Should -Not -BeNullOrEmpty
            $info.TotalBytes | Should -BeNullOrEmpty
            $info.UsedPercent | Should -BeNullOrEmpty
        }
    }

    Context 'Get-SwUptimeInfo' {
        It 'Returns the last boot and the uptime in days relative to -Now' {
            $info = Get-SwUptimeInfo -Now ($script:Boot.AddDays(2.5))
            $info.Measured | Should -BeTrue
            $info.LastBoot | Should -Be $script:Boot
            $info.UptimeDays | Should -Be 2.5
        }

        It 'Uses the current time when -Now is not given' {
            $script:FakeOs.LastBootUpTime = (Get-Date).AddDays(-1)
            $info = Get-SwUptimeInfo
            $info.UptimeDays | Should -BeGreaterOrEqual 1
            $info.UptimeDays | Should -BeLessThan 1.1
        }

        It 'Marks the uptime as not measured when CIM fails' {
            Mock Invoke-SwCimQuery { throw 'CIM is not available' }
            $info = Get-SwUptimeInfo -Now $script:Now
            $info.Measured | Should -BeFalse
            $info.Reason | Should -Not -BeNullOrEmpty
            $info.LastBoot | Should -BeNullOrEmpty
            $info.UptimeDays | Should -BeNullOrEmpty
        }
    }

    Context 'Get-SwUpdateInfo' {
        BeforeEach {
            $script:HotFixes = @(
                (New-HotFix 'KB5000001' 'Update' ([datetime]'2026-08-12'))
                (New-HotFix 'KB5000003' 'Security Update' ([datetime]'2026-10-08'))
                (New-HotFix 'KB5000000' 'Update' $null)
                (New-HotFix 'KB5000002' 'Update' ([datetime]'2026-09-10'))
            )
        }

        It 'Returns the newest installation date and the recent updates, newest first' {
            $info = Get-SwUpdateInfo -Now $script:Now
            $info.Measured | Should -BeTrue
            $info.LastInstalledOn.Date | Should -Be ([datetime]'2026-10-08')
            @($info.Recent | ForEach-Object Id) | Should -Be @('KB5000003', 'KB5000002', 'KB5000001')
            $info.Recent[0].Description | Should -Be 'Security Update'
            $info.Recent[0].InstalledOn.Date | Should -Be ([datetime]'2026-10-08')
            $info.DaysSinceLastInstall | Should -Be 17
        }

        It 'Limits the list with -Count' {
            $info = Get-SwUpdateInfo -Count 2 -Now $script:Now
            @($info.Recent).Count | Should -Be 2
            $info.LastInstalledOn.Date | Should -Be ([datetime]'2026-10-08')
        }

        It 'Asks the installed-update list through CIM' {
            $null = Get-SwUpdateInfo -Now $script:Now
            Should -Invoke Invoke-SwCimQuery -Times 1 -Exactly -ParameterFilter { $ClassName -eq 'Win32_QuickFixEngineering' }
        }

        It 'Marks the updates as not measured when the query fails' {
            $script:CimFails = @('Win32_QuickFixEngineering')
            $info = Get-SwUpdateInfo -Now $script:Now
            $info.Measured | Should -BeFalse
            $info.Reason | Should -Not -BeNullOrEmpty
            $info.LastInstalledOn | Should -BeNullOrEmpty
        }
    }

    Context 'Get-SwPendingUpdates' {
        BeforeEach { Set-UpdateJob -Result ([pscustomobject]@{ Total = 3; Important = 1 }) }

        It 'Returns the counts of a complete local-catalog query and removes the job' {
            $info = Get-SwPendingUpdates
            $info.Measured | Should -BeTrue
            $info.Total | Should -Be 3
            $info.Important | Should -Be 1
            Should -Invoke Wait-Job -Exactly -Times 1 -ParameterFilter { $Timeout -eq 10 }
            Should -Invoke Receive-Job -Exactly -Times 1
            Should -Invoke Remove-Job -Exactly -Times 1
            Should -Invoke Start-SwSpinner -Exactly -Times 0
        }

        It 'Searches the local catalog only, for updates that are neither installed nor hidden' {
            $null = Get-SwPendingUpdates
            Should -Invoke Start-Job -Exactly -Times 1 -ParameterFilter {
                $text = [string]$ScriptBlock
                $text.Contains('IsInstalled=0 and IsHidden=0') -and $text -match '\.Online\s*=\s*\$false'
            }
        }

        It 'Reports a complete empty catalog as zero' {
            $script:UpdateResult = [pscustomobject]@{ Total = 0; Important = 0 }
            $info = Get-SwPendingUpdates
            $info.Measured | Should -BeTrue
            $info.Total | Should -Be 0
            $info.Important | Should -Be 0
        }

        It 'Honours -TimeoutSeconds' {
            $null = Get-SwPendingUpdates -TimeoutSeconds 2
            Should -Invoke Wait-Job -Exactly -Times 1 -ParameterFilter { $Timeout -eq 2 }
        }

        It 'Keeps a timed-out query unknown (not zero) and reclaims its worker' {
            $script:UpdateJob.State = 'Running'
            Mock Wait-Job { $null }
            $info = Get-SwPendingUpdates
            $info.Measured | Should -BeFalse
            $info.Reason | Should -Not -BeNullOrEmpty
            $info.Total | Should -BeNullOrEmpty
            $info.Important | Should -BeNullOrEmpty
            Should -Invoke Receive-Job -Exactly -Times 0
            Should -Invoke Stop-Job -Exactly -Times 1
            Should -Invoke Remove-Job -Exactly -Times 1
        }

        It 'Does not turn a job that <Case> into a verdict' -TestCases @(
            @{ Case = 'failed' }, @{ Case = 'returned nothing' }, @{ Case = 'returned inconsistent counts' }
        ) {
            param($Case)
            switch ($Case) {
                'failed' { $script:UpdateJob.State = 'Failed' }
                'returned nothing' { Mock Receive-Job { } }
                'returned inconsistent counts' { $script:UpdateResult = [pscustomobject]@{ Total = 1; Important = 2 } }
            }
            $info = Get-SwPendingUpdates
            $info.Measured | Should -BeFalse
            $info.Total | Should -BeNullOrEmpty
            Should -Invoke Remove-Job -Exactly -Times 1
        }

        It 'Does not throw when the worker cannot be started' {
            Mock Start-Job { throw 'Cannot start' }
            $info = Get-SwPendingUpdates
            $info.Measured | Should -BeFalse
            $info.Reason | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Get-SwStartupInfo' {
        It 'Collects Run key and Startup folder entries with name, command and source' {
            $info = Get-SwStartupInfo
            $expected = 4
            if ($script:Is64) { $expected = 5 }
            $info.Measured | Should -BeTrue
            $info.Count | Should -Be $expected
            $info.Registered | Should -Be $expected
            @($info.Entries).Count | Should -Be $expected
            @($info.Missing).Count | Should -Be 0
            $bySource = $info.Entries | Group-Object Source -AsHashTable -AsString
            @($bySource['HKCU Run']).Count | Should -Be 2
            @($bySource['HKLM Run']).Count | Should -Be 1
            if ($script:Is64) { @($bySource['HKLM Run (32-bit)']).Count | Should -Be 1 }
            @($bySource['Startup folder']).Count | Should -Be 1
            $sync = $info.Entries | Where-Object Name -eq 'NotesSync'
            $sync.Command | Should -Be '"C:\Example\sync.exe" --background'
            $sync.Source | Should -Be 'HKCU Run'
            $sync.Active | Should -BeTrue
        }

        It 'Does not count values that are no start entries' {
            $info = Get-SwStartupInfo
            $names = @($info.Entries | ForEach-Object Name)
            $names | Should -Not -Contain 'Flags'
            $names | Should -Not -Contain 'Empty'
            $names | Should -Not -Contain ''
            $names | Should -Not -Contain 'desktop.ini'
        }

        It 'Returns what it can read and names the sources it could not' {
            $script:RegistryFails = @('LocalMachine\*\Run')
            $info = Get-SwStartupInfo
            $info.Measured | Should -BeTrue
            @($info.Entries | Where-Object Source -eq 'HKCU Run').Count | Should -Be 2
            @($info.Entries | Where-Object Source -eq 'Startup folder').Count | Should -Be 1
            @($info.Missing) | Should -Contain 'HKLM Run'
            if ($script:Is64) { @($info.Missing) | Should -Contain 'HKLM Run (32-bit)' }
            $info.Count | Should -Be 3
        }

        It 'Is not measured when no source can be read, and not an empty list' {
            $script:RegistryFails = @('*')
            $script:FolderFails = $true
            $info = Get-SwStartupInfo
            $expected = 4
            if ($script:Is64) { $expected = 5 }
            $info.Measured | Should -BeFalse
            $info.Reason | Should -Not -BeNullOrEmpty
            $info.Count | Should -BeNullOrEmpty
            @($info.Missing).Count | Should -Be $expected
        }

        It 'Counts a missing key as empty, not as unreadable' {
            $script:NoKeys = $true
            $info = Get-SwStartupInfo
            $info.Measured | Should -BeTrue
            $info.Count | Should -Be 0
            @($info.Missing).Count | Should -Be 0
        }
    }

    Context 'Get-SwHealth' {
        BeforeEach {
            Mock Get-SwDiskInfo { [pscustomobject]@{ Measured = $true; Reason = $null; Drives = @() } }
            Mock Get-SwMemoryInfo { [pscustomobject]@{ Measured = $true; Reason = $null; TotalBytes = 123L } }
            Mock Get-SwUptimeInfo { [pscustomobject]@{ Measured = $true; Reason = $null; UptimeDays = 2.5 } }
            Mock Get-SwUpdateInfo { [pscustomobject]@{ Measured = $true; Reason = $null; Recent = @() } }
            Mock Get-SwPendingUpdates { [pscustomobject]@{ Measured = $true; Reason = $null; Total = 0; Important = 0 } }
            Mock Get-SwStartupInfo { [pscustomobject]@{ Measured = $true; Reason = $null; Entries = @(); Count = 0; Registered = 0; Missing = @() } }
            Mock Get-SwRebootInfo { [pscustomobject]@{ Measured = $true; Reason = $null; Pending = $false; Markers = @() } }
        }

        It 'Combines the parts and lists nothing as not measured when all parts are' {
            $health = Get-SwHealth -Now $script:Now
            foreach ($property in @('IsAdmin', 'Disks', 'Memory', 'Uptime', 'Updates', 'PendingUpdates', 'Startup', 'Reboot', 'NotMeasured', 'Findings')) {
                $health.PSObject.Properties.Name | Should -Contain $property
            }
            $health.Memory.TotalBytes | Should -Be 123
            $health.Uptime.UptimeDays | Should -Be 2.5
            @($health.NotMeasured).Count | Should -Be 0
        }

        It 'Lists every part that is not measured, with its reason, and still returns the others' {
            Mock Get-SwMemoryInfo { [pscustomobject]@{ Measured = $false; Reason = 'CIM is not available'; TotalBytes = $null } }
            Mock Get-SwUptimeInfo { [pscustomobject]@{ Measured = $false; Reason = 'CIM is not available'; UptimeDays = $null } }
            Mock Get-SwPendingUpdates { [pscustomobject]@{ Measured = $false; Reason = 'timed out'; Total = $null; Important = $null } }
            $health = Get-SwHealth -Now $script:Now
            $names = @($health.NotMeasured | ForEach-Object Name | Sort-Object)
            $names | Should -Be @('Memory', 'PendingUpdates', 'Uptime')
            ($health.NotMeasured | Where-Object Name -eq 'PendingUpdates').Reason | Should -Be 'timed out'
            ($health.NotMeasured | Where-Object Name -eq 'Memory').Reason | Should -Be 'CIM is not available'
            $health.Disks.Measured | Should -BeTrue
        }

        It 'Survives a part that throws and reports it as not measured' {
            Mock Get-SwDiskInfo { throw 'unexpected failure' }
            Mock Get-SwMemoryInfo { [pscustomobject]@{ Measured = $true; Reason = $null; TotalBytes = 1L } }
            { Get-SwHealth -Now $script:Now } | Should -Not -Throw
            $health = Get-SwHealth -Now $script:Now
            @($health.NotMeasured | ForEach-Object Name) | Should -Be @('Disks')
            ($health.NotMeasured | Where-Object Name -eq 'Disks').Reason | Should -Match 'unexpected failure'
            $health.Memory.TotalBytes | Should -Be 1
        }

        It 'Never asks the image check or the power state' {
            $null = Get-SwHealth -Now $script:Now
            Should -Invoke Get-SwImageHealth -Times 0 -Exactly
            Should -Invoke Get-SwPowerState -Times 0 -Exactly
        }
    }

    Context 'Whole collection against mocked CIM and registry' {
        BeforeEach {
            $script:HotFixes = @(New-HotFix 'KB5000003' 'Security Update' ([datetime]'2026-10-08'))
            Set-UpdateJob -Result ([pscustomobject]@{ Total = 2; Important = 0 })
        }

        It 'Measures every part as a standard user and changes nothing' {
            $expected = 4
            if ($script:Is64) { $expected = 5 }
            $health = Get-SwHealth -Now $script:Now
            $health.IsAdmin | Should -BeFalse
            @($health.NotMeasured).Count | Should -Be 0
            @($health.Disks.Drives).Count | Should -Be 2
            $health.Memory.UsedPercent | Should -Be 75
            $health.Updates.LastInstalledOn.Date | Should -Be ([datetime]'2026-10-08')
            $health.PendingUpdates.Total | Should -Be 2
            $health.Startup.Count | Should -Be $expected
            $health.Reboot.Pending | Should -BeFalse
            foreach ($name in $script:ChangingCommands) {
                Should -Invoke -CommandName $name -Times 0 -Exactly
            }
            Should -Invoke Get-SwImageHealth -Times 0 -Exactly
            Should -Invoke Get-SwPowerState -Times 0 -Exactly
        }

        It 'Writes nothing to the console' {
            $all = @(Get-SwHealth -Now $script:Now *>&1)
            @($all | Where-Object { $_ -is [System.Management.Automation.InformationRecord] }).Count | Should -Be 0
            @($all | Where-Object { $_ -isnot [System.Management.Automation.InformationRecord] }).Count | Should -Be 1
            Should -Invoke Start-SwSpinner -Times 0 -Exactly
        }

        It 'Returns what it can without administrator rights and marks the rest' {
            $script:CimFails = @('MSFT_Partition', 'MSFT_Disk', 'MSFT_PhysicalDisk', 'Win32_QuickFixEngineering')
            $script:RegistryFails = @('LocalMachine\*\Run')
            $health = Get-SwHealth -Now $script:Now
            $health.IsAdmin | Should -BeFalse
            @($health.NotMeasured | ForEach-Object Name) | Should -Be @('Updates')
            foreach ($drive in @($health.Disks.Drives)) {
                $drive.Health | Should -BeExactly 'NotRead'
                $drive.SizeBytes | Should -BeGreaterThan 0
            }
            $health.Memory.Measured | Should -BeTrue
            $health.Startup.Measured | Should -BeTrue
            @($health.Startup.Missing) | Should -Contain 'HKLM Run'
            Should -Invoke Start-Process -Times 0 -Exactly
        }
    }
}

Describe 'lib/core/health.ps1 on its own' {
    It 'Loads on its own in a new process and defines its functions' {
        $result = Invoke-FreshLoad -File (Join-Path $script:LibDir 'core\health.ps1') -Functions @('Get-SwHealth', 'Get-SwDiskInfo', 'Get-SwStartupInfo')
        $result.Err | Should -BeNullOrEmpty
        $result.ExitCode | Should -Be 0
        foreach ($name in @('Get-SwHealth', 'Get-SwDiskInfo', 'Get-SwStartupInfo')) {
            $result.Out | Should -Match "FOUND $name"
        }
    }
}
