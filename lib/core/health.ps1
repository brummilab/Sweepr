# Sweepr - system state: drives, memory, uptime, updates, pending restart, start entries, power, image
#
# Reads the state of the PC and hands it to the commands as data. It changes nothing, writes nothing to
# the console, asks nothing and starts nothing but its own bounded jobs. Loaded by dot-sourcing, by
# sw optimize and by sw check. Loading writes nothing, creates no file or folder and only defines
# functions; it loads base.ps1 from its own folder. A second load in the same scope changes nothing.
# Setting $script:SWEEPR_HEALTH_LOADED to $false makes the next load define everything again.
#
# Every data function gives one object with Measured (bool) and Reason ($null or a short text). What
# could not be read is Measured $false with values of $null or empty arrays, never 0, never "healthy",
# never "no restart". Nothing here throws, except a PipelineStoppedException (Ctrl+C), which every
# catch clause lets pass.
#
# Every system query goes through one of a few seams (Invoke-SwCimQuery, Read-SwRegistryKey,
# Get-SwFolderFiles, Get-SwKnownFolder, Invoke-SwBoundedJob, Get-SwSystemDrive, Get-SwHealthNow,
# Get-SwSystemPowerStatus), so tests replace them one by one.
#
# Time limits (read at every call, not created at load): $script:SwHealthCimTimeoutSeconds for each
# CIM query (default 10) and $script:SwHealthTotalTimeoutSeconds for Get-SwHealth as a whole (default
# 60). A value that is not a positive number gives the default.

if ($(try { [bool]$script:SWEEPR_HEALTH_LOADED } catch [System.Management.Automation.PipelineStoppedException] { throw } catch { $false })) {
    # Callers rely on these for the rest of their run, also when the module was loaded already.
    $ErrorActionPreference = 'Stop'
    Set-StrictMode -Version Latest
    return
}

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# The dependency comes from the folder of this file, never from the working directory.
. ([System.IO.Path]::Combine($PSScriptRoot, 'base.ps1'))

$script:SWEEPR_HEALTH_LOADED = $true

# ============================================================================
# Small helpers
# ============================================================================

function Get-SwHealthValue {
    # A property of an object, or $null when the object is $null or has no such property. Objects from
    # tests and odd answers of a query do not carry every field, and strict mode refuses a missing one.
    param($Object, [string]$Name, [switch]$Keep)

    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    $value = $property.Value
    # With -Keep an array is not unrolled on the way out; a byte array would arrive as a list of objects.
    if ($Keep) { return ,$value }
    return $value
}

function ConvertTo-SwHealthInteger {
    # A whole number as [long], or $null for $null, text, fractions and every other kind of value.
    param($Value)

    if ($null -eq $Value) { return $null }
    if ($Value -is [bool]) { return $null }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [int16] -or $Value -is [uint16] -or $Value -is [uint32] -or
        $Value -is [byte] -or $Value -is [sbyte] -or $Value -is [uint64]) {
        try { return [long]$Value }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { return $null }
    }
    return $null
}

function ConvertTo-SwHealthText {
    # Text from data with control characters and direction marks replaced by a space, so it cannot move
    # the cursor or reorder a line on the console.
    param([AllowNull()]$Text)

    if ($null -eq $Text) { return '' }
    # Built from code points: the file stays ASCII, and Windows PowerShell 5.1 reads a script without BOM
    # through the legacy code page.
    $pattern = '[\x00-\x1F\x7F-\x9F' + [char]0x202A + '-' + [char]0x202E + [char]0x2066 + '-' + [char]0x2069 + ']'
    return [regex]::Replace([string]$Text, $pattern, ' ')
}

function New-SwHealthPart {
    # The result of a part that was not measured.
    param([string]$Reason)

    return [pscustomobject]@{ Measured = $false; Reason = $Reason }
}

function ConvertTo-SwHealthLimit {
    # A time limit in seconds: a positive number from a script variable, otherwise the default.
    param($Configured, [int]$Default)

    if ($null -eq $Configured) { return $Default }
    if ($Configured -is [int] -or $Configured -is [long] -or $Configured -is [double]) {
        if ($Configured -gt 0) {
            $whole = [int][Math]::Round([double]$Configured, 0, [System.MidpointRounding]::AwayFromZero)
            if ($whole -lt 1) { return 1 }
            return $whole
        }
    }
    return $Default
}

# ============================================================================
# Seams: the queries of the system
# ============================================================================

function Invoke-SwCimQuery {
    <#
    .SYNOPSIS
        One CIM query with a time limit. Throws when the query fails or the limit is reached.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ClassName,
        [string]$Namespace = 'root/cimv2',
        [string]$Filter,
        [int]$TimeoutSeconds = 0
    )

    $limit = $TimeoutSeconds
    if ($limit -lt 1) {
        $configured = $null
        try { $configured = $script:SwHealthCimTimeoutSeconds }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { $configured = $null }
        $limit = ConvertTo-SwHealthLimit -Configured $configured -Default 10
    }
    # The filter is passed only when there is one; a splat keeps this the one call of the cmdlet.
    $optional = @{}
    if (-not [string]::IsNullOrEmpty($Filter)) { $optional['Filter'] = $Filter }
    $result = Get-CimInstance -ClassName $ClassName -Namespace $Namespace -OperationTimeoutSec $limit -ErrorAction Stop @optional
    return $result
}

function Read-SwRegistryKey {
    <#
    .SYNOPSIS
        Reads one registry key, read only. $null when the key does not exist; throws when it exists
        and cannot be read.
    .DESCRIPTION
        LocalMachine is opened in the 64-bit view on 64-bit Windows, so a 32-bit PowerShell sees the
        same key as a 64-bit one. Values are given with their kind and data (environment variables in
        a string value are not expanded).
    #>
    param([string]$Hive, [string]$Path)

    $view = [Microsoft.Win32.RegistryView]::Default
    if ($Hive -ceq 'LocalMachine') {
        if ([System.Environment]::Is64BitOperatingSystem) { $view = [Microsoft.Win32.RegistryView]::Registry64 }
        $hiveName = [Microsoft.Win32.RegistryHive]::LocalMachine
    }
    elseif ($Hive -ceq 'CurrentUser') { $hiveName = [Microsoft.Win32.RegistryHive]::CurrentUser }
    else { throw ('unknown registry hive: ' + $Hive) }

    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hiveName, $view)
    $key = $null
    try {
        $key = $base.OpenSubKey($Path)
        if ($null -eq $key) { return $null }
        $known = @('String', 'ExpandString', 'Binary', 'DWord', 'QWord', 'MultiString')
        $values = @()
        foreach ($name in @($key.GetValueNames())) {
            $kind = [string]$key.GetValueKind($name)
            if ($known -cnotcontains $kind) { $kind = 'Unknown' }
            $data = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $values += [pscustomobject]@{ Name = [string]$name; Kind = $kind; Data = $data }
        }
        $subKeys = [string[]]@($key.GetSubKeyNames())
        return [pscustomobject]@{ Values = @($values); SubKeyNames = $subKeys }
    }
    finally {
        if ($null -ne $key) { $key.Dispose() }
        $base.Dispose()
    }
}

function Get-SwFolderFiles {
    <#
    .SYNOPSIS
        The direct files of a folder. Exists is $false for an empty path, a missing folder and a file;
        throws when the folder exists and cannot be read.
    #>
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) { return [pscustomobject]@{ Exists = $false; Files = @() } }
    # A cast keeps the path literal: a name with [ ] is not read as a pattern.
    $folder = [System.IO.DirectoryInfo]$Path
    if (-not $folder.Exists) { return [pscustomobject]@{ Exists = $false; Files = @() } }

    $files = @()
    foreach ($file in @($folder.GetFiles())) {
        $hidden = (([int]$file.Attributes -band [int][System.IO.FileAttributes]::Hidden) -ne 0)
        $system = (([int]$file.Attributes -band [int][System.IO.FileAttributes]::System) -ne 0)
        $files += [pscustomobject]@{ Name = [string]$file.Name; FullName = [string]$file.FullName; Hidden = [bool]$hidden; System = [bool]$system }
    }
    return [pscustomobject]@{ Exists = $true; Files = @($files) }
}

function Get-SwKnownFolder {
    <#
    .SYNOPSIS
        The full path of the Startup or the Common Startup folder, or an empty string. Never throws.
    #>
    param([string]$Name)

    try {
        $path = ''
        if ($Name -ceq 'Startup') { $path = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::Startup) }
        elseif ($Name -ceq 'CommonStartup') { $path = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::CommonStartup) }
        if ($null -eq $path) { return '' }
        return [string]$path
    }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { return '' }
}

function Invoke-SwBoundedJob {
    <#
    .SYNOPSIS
        Runs a script block in a background job with a time limit and gives Completed, TimedOut, Output
        and Error. The job is stopped and removed on every path. Never throws.
    #>
    param(
        [Parameter(Mandatory = $true)][scriptblock]$ScriptBlock,
        [Parameter(Mandatory = $true)][int]$TimeoutSeconds
    )

    $job = $null
    $completed = $false
    $timedOut = $false
    $output = @()
    $problem = $null
    try {
        try {
            # Keep the last non-null item: stray output ahead of the job object must not hide it.
            foreach ($started in @(Start-Job -ScriptBlock $ScriptBlock)) {
                if ($null -ne $started) { $job = $started }
            }
            $null = Wait-Job -Job $job -Timeout $TimeoutSeconds
            $state = [string]$job.State
            if ($state -ceq 'Completed') {
                $output = @(Receive-Job -Job $job -ErrorAction Stop)
                $completed = $true
            }
            elseif ($state -ceq 'Running' -or $state -ceq 'NotStarted') {
                $timedOut = $true
                $problem = 'time limit'
            }
            else {
                $problem = 'job state ' + $state
                $reason = $null
                try { $reason = $job.ChildJobs[0].JobStateInfo.Reason.Message }
                catch [System.Management.Automation.PipelineStoppedException] { throw }
                catch { $reason = $null }
                if (-not [string]::IsNullOrEmpty($reason)) { $problem = $problem + ': ' + $reason }
            }
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch {
            $completed = $false
            $output = @()
            $problem = [string]$_.Exception.Message
        }
    }
    finally {
        if ($null -ne $job) {
            try {
                $running = $false
                try { $running = ([string]$job.State -ceq 'Running' -or [string]$job.State -ceq 'NotStarted') }
                catch [System.Management.Automation.PipelineStoppedException] { throw }
                catch { $running = $true }
                if ($running) { Stop-Job -Job $job }
            }
            catch [System.Management.Automation.PipelineStoppedException] { throw }
            catch { $null = $_ }
            try { Remove-Job -Job $job -Force }
            catch [System.Management.Automation.PipelineStoppedException] { throw }
            catch { $null = $_ }
        }
    }
    return [pscustomobject]@{ Completed = $completed; TimedOut = $timedOut; Output = @($output); Error = $problem }
}

function Get-SwSystemDrive {
    <#
    .SYNOPSIS
        The drive of the Windows folder as a capital letter and a colon (C:), or $null. Never throws.
    #>
    try {
        $directory = [System.Environment]::SystemDirectory
        if ([string]::IsNullOrEmpty($directory)) { return $null }
        $root = [System.IO.Path]::GetPathRoot($directory)
        if ([string]::IsNullOrEmpty($root)) { return $null }
        if (-not [regex]::IsMatch($root, '\A[A-Za-z]:\\\z')) { return $null }
        return ($root.Substring(0, 1).ToUpperInvariant() + ':')
    }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { return $null }
}

function Get-SwHealthNow {
    # The current local time. A seam, so tests fix the clock.
    try { return [datetime](Get-Date) }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { return [datetime]::Now }
}

function Get-SwSystemPowerStatus {
    <#
    .SYNOPSIS
        The power line and the battery flag from the Windows forms library, for the power state.
    .DESCRIPTION
        PowerLineStatus is Online, Offline or Unknown; NoSystemBattery is $true, $false or $null when
        unknown. Any failure, for example a host without the library, gives Unknown and $null.
    #>
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $status = [System.Windows.Forms.SystemInformation]::PowerStatus
        $line = [string]$status.PowerLineStatus
        if ($line -cne 'Online' -and $line -cne 'Offline') { $line = 'Unknown' }
        $none = $status.BatteryChargeStatus.HasFlag([System.Windows.Forms.BatteryChargeStatus]::NoSystemBattery)
        return [pscustomobject]@{ PowerLineStatus = $line; NoSystemBattery = [bool]$none }
    }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { return [pscustomobject]@{ PowerLineStatus = 'Unknown'; NoSystemBattery = $null } }
}

# ============================================================================
# Drives, disk health, last optimization
# ============================================================================

function Get-SwDiskInfo {
    <#
    .SYNOPSIS
        The fixed drives with size, free space, the health of the disk below, and the date Windows
        reports for the last optimization; and the list of physical disks.
    .DESCRIPTION
        The health of a drive is Healthy, Warning or Unhealthy only when both storage queries
        (partition, disk) answered with exactly 0, 1 or 2; everything else is NotRead. After a failed
        query of a storage class, the other queries of the same class in this call are not made, so a
        hanging storage service costs one time limit and not one per drive. The date of the last
        optimization is only the value of the Windows optimization statistics; when it is missing the
        state is unknown, never "never".
    #>
    param([datetime]$Now)

    if (-not $PSBoundParameters.ContainsKey('Now')) { $Now = Get-SwHealthNow }
    $storage = 'root/Microsoft/Windows/Storage'
    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    $systemDrive = Get-SwSystemDrive

    $measured = $true
    $reason = $null
    $logical = @()
    try { $logical = @(Invoke-SwCimQuery -ClassName 'Win32_LogicalDisk' -Filter 'DriveType=3') }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch {
        $measured = $false
        $reason = [string]$_.Exception.Message
        $logical = @()
    }

    $rows = @()
    foreach ($disk in $logical) {
        $id = [string](Get-SwHealthValue $disk 'DeviceID')
        if (-not [regex]::IsMatch($id, '\A[A-Za-z]:\z')) { continue }
        $size = ConvertTo-SwHealthInteger (Get-SwHealthValue $disk 'Size')
        $free = ConvertTo-SwHealthInteger (Get-SwHealthValue $disk 'FreeSpace')
        if ($null -eq $size) { $size = [long]0 }
        if ($null -eq $free) { $free = [long]0 }
        $percent = $null
        if ($size -gt 0 -and $free -le $size) {
            $percent = [Math]::Round(([double]$free * 100 / [double]$size), 1, [System.MidpointRounding]::AwayFromZero)
        }
        $isSystem = $false
        if ($null -ne $systemDrive -and $id -ieq [string]$systemDrive) { $isSystem = $true }
        $rows += [pscustomobject]@{
            Letter = $id.Substring(0, 1).ToUpperInvariant()
            Drive = ($id.Substring(0, 1).ToUpperInvariant() + ':')
            Label = [string](Get-SwHealthValue $disk 'VolumeName')
            FileSystem = [string](Get-SwHealthValue $disk 'FileSystem')
            SizeBytes = [long]$size
            FreeBytes = [long]$free
            FreePercent = $percent
            IsSystem = [bool]$isSystem
        }
    }
    $rows = @($rows | Sort-Object -Property Letter)

    # The disk below each drive: partition of the letter, then the disk of that partition.
    $partitionBlocked = $false
    $diskBlocked = $false
    $below = @{}
    foreach ($row in $rows) {
        $health = 'NotRead'
        $number = $null
        $name = $null
        $external = $null
        if (-not $partitionBlocked) {
            $partition = $null
            $asked = $false
            try {
                $found = @(Invoke-SwCimQuery -ClassName 'MSFT_Partition' -Namespace $storage -Filter ("DriveLetter='" + $row.Letter + "'"))
                $asked = $true
                if ($found.Count -gt 0) { $partition = $found[0] }
            }
            catch [System.Management.Automation.PipelineStoppedException] { throw }
            catch { $partitionBlocked = $true }
            $partitionNumber = $null
            if ($asked) { $partitionNumber = ConvertTo-SwHealthInteger (Get-SwHealthValue $partition 'DiskNumber') }
            if ($null -ne $partitionNumber -and $partitionNumber -ge 0 -and -not $diskBlocked) {
                $diskRow = $null
                $diskAsked = $false
                try {
                    $foundDisks = @(Invoke-SwCimQuery -ClassName 'MSFT_Disk' -Namespace $storage -Filter ('Number=' + $partitionNumber.ToString($invariant)))
                    $diskAsked = $true
                    if ($foundDisks.Count -gt 0) { $diskRow = $foundDisks[0] }
                }
                catch [System.Management.Automation.PipelineStoppedException] { throw }
                catch { $diskBlocked = $true }
                if ($diskAsked -and $null -ne $diskRow) {
                    $number = [int]$partitionNumber
                    $nameValue = Get-SwHealthValue $diskRow 'FriendlyName'
                    if ($null -ne $nameValue) { $name = [string]$nameValue }
                    $bus = ConvertTo-SwHealthInteger (Get-SwHealthValue $diskRow 'BusType')
                    if ($null -ne $bus) { $external = (@(4, 7, 9, 12, 13) -contains [int]$bus) }
                    $status = ConvertTo-SwHealthInteger (Get-SwHealthValue $diskRow 'HealthStatus')
                    if ($null -ne $status) {
                        if ($status -eq 0) { $health = 'Healthy' }
                        elseif ($status -eq 1) { $health = 'Warning' }
                        elseif ($status -eq 2) { $health = 'Unhealthy' }
                    }
                }
            }
        }
        $below[$row.Letter] = @{ Health = $health; DiskNumber = $number; DiskName = $name; External = $external }
    }

    # The physical disks, asked separately: a failed list never changes the health of a drive.
    $items = @()
    $physicalMeasured = $true
    $physicalReason = $null
    try {
        foreach ($physical in @(Invoke-SwCimQuery -ClassName 'MSFT_PhysicalDisk' -Namespace $storage)) {
            if ($null -eq $physical) { continue }
            $rawId = Get-SwHealthValue $physical 'DeviceId'
            $deviceId = $null
            if ($null -ne $rawId) { $deviceId = [string]$rawId }
            $state = ConvertTo-SwHealthInteger (Get-SwHealthValue $physical 'HealthStatus')
            $itemHealth = 'Unknown'
            if ($null -ne $state) {
                if ($state -eq 0) { $itemHealth = 'Healthy' }
                elseif ($state -eq 1) { $itemHealth = 'Warning' }
                elseif ($state -eq 2) { $itemHealth = 'Unhealthy' }
            }
            $media = ConvertTo-SwHealthInteger (Get-SwHealthValue $physical 'MediaType')
            $itemMedia = 'Unspecified'
            if ($null -ne $media) {
                if ($media -eq 3) { $itemMedia = 'HDD' }
                elseif ($media -eq 4) { $itemMedia = 'SSD' }
                elseif ($media -eq 5) { $itemMedia = 'SCM' }
            }
            $items += [pscustomobject]@{ Name = [string](Get-SwHealthValue $physical 'FriendlyName'); DeviceId = $deviceId; Health = $itemHealth; MediaType = $itemMedia }
        }
    }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch {
        $physicalMeasured = $false
        $physicalReason = [string]$_.Exception.Message
        $items = @()
    }

    # The date of the last optimization, from the statistics Windows keeps for each volume.
    $volumes = $null
    $statistics = $null
    if ($rows.Count -gt 0) {
        try { $volumes = @(Invoke-SwCimQuery -ClassName 'Win32_Volume') }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { $volumes = $null }
        if ($null -ne $volumes) {
            try { $statistics = Read-SwRegistryKey -Hive 'LocalMachine' -Path 'SOFTWARE\Microsoft\Dfrg\Statistics' }
            catch [System.Management.Automation.PipelineStoppedException] { throw }
            catch { $statistics = $null }
        }
    }

    $drives = @()
    foreach ($row in $rows) {
        $info = $below[$row.Letter]

        $mediaType = $null
        if ($null -ne $info.DiskNumber -and $physicalMeasured) {
            $wanted = ([int]$info.DiskNumber).ToString($invariant)
            $matching = @($items | Where-Object { $null -ne $_.DeviceId -and $_.DeviceId -ceq $wanted })
            if ($matching.Count -eq 1) { $mediaType = [string]$matching[0].MediaType }
        }

        $lastOptimized = $null
        $optimizedState = 'unknown'
        if ($null -ne $volumes -and $null -ne $statistics) {
            $guid = $null
            foreach ($volume in $volumes) {
                $letter = [string](Get-SwHealthValue $volume 'DriveLetter')
                if ($letter -ieq $row.Drive) {
                    $match = [regex]::Match([string](Get-SwHealthValue $volume 'DeviceID'), '(?i)Volume\{([0-9a-f\-]+)\}')
                    if ($match.Success) { $guid = $match.Groups[1].Value }
                    break
                }
            }
            if ($null -ne $guid) {
                $listed = $null
                foreach ($subKey in @(Get-SwHealthValue $statistics 'SubKeyNames')) {
                    if ([string]$subKey -ieq ('Volume{' + $guid + '}')) { $listed = [string]$subKey; break }
                }
                if ($null -ne $listed) {
                    $volumeKey = $null
                    try { $volumeKey = Read-SwRegistryKey -Hive 'LocalMachine' -Path ('SOFTWARE\Microsoft\Dfrg\Statistics\' + $listed) }
                    catch [System.Management.Automation.PipelineStoppedException] { throw }
                    catch { $volumeKey = $null }
                    if ($null -ne $volumeKey) {
                        foreach ($value in @(Get-SwHealthValue $volumeKey 'Values')) {
                            if ([string](Get-SwHealthValue $value 'Name') -ine 'LastRunTime') { continue }
                            $kind = [string](Get-SwHealthValue $value 'Kind')
                            $data = Get-SwHealthValue $value 'Data' -Keep
                            $ticks = $null
                            if ($kind -ceq 'QWord') { $ticks = ConvertTo-SwHealthInteger $data }
                            elseif ($kind -ceq 'Binary' -and $data -is [byte[]] -and $data.Length -eq 8) { $ticks = [System.BitConverter]::ToInt64($data, 0) }
                            if ($null -ne $ticks -and $ticks -gt 0) {
                                try {
                                    $moment = [datetime]::FromFileTimeUtc([long]$ticks).ToLocalTime()
                                    if ($moment -le ($Now + [timespan]'1.00:00:00')) {
                                        $lastOptimized = $moment
                                        $optimizedState = 'known'
                                    }
                                }
                                catch [System.Management.Automation.PipelineStoppedException] { throw }
                                catch { $lastOptimized = $null }
                            }
                            break
                        }
                    }
                }
            }
        }

        $drives += [pscustomobject]@{
            Drive = $row.Drive
            Label = $row.Label
            FileSystem = $row.FileSystem
            SizeBytes = $row.SizeBytes
            FreeBytes = $row.FreeBytes
            FreePercent = $row.FreePercent
            IsSystem = $row.IsSystem
            Health = [string]$info.Health
            DiskNumber = $info.DiskNumber
            DiskName = $info.DiskName
            External = $info.External
            MediaType = $mediaType
            LastOptimized = $lastOptimized
            OptimizedState = $optimizedState
        }
    }

    $physicalDisks = [pscustomobject]@{ Measured = $physicalMeasured; Reason = $physicalReason; Items = @($items) }
    return [pscustomobject]@{ Measured = $measured; Reason = $reason; Drives = @($drives); PhysicalDisks = $physicalDisks }
}

function Get-SwVolumeHealth {
    <#
    .SYNOPSIS
        The state of one volume: Present when exactly one volume has the drive letter, and Health
        Healthy, ScanNeeded, SpotFixNeeded or FullRepairNeeded, otherwise NotRead.
    .DESCRIPTION
        One query answers both questions. A letter that is not a single A-Z (with an optional colon)
        is refused without a query.
    #>
    param([string]$DriveLetter)

    $none = [pscustomobject]@{ Measured = $true; Reason = $null; Present = $false; HealthStatus = $null; Health = 'NotRead' }
    if ($null -eq $DriveLetter -or -not [regex]::IsMatch($DriveLetter, '\A[A-Za-z]:?\z')) { return $none }
    $letter = $DriveLetter.Substring(0, 1).ToUpperInvariant()
    try {
        $found = @(Invoke-SwCimQuery -ClassName 'MSFT_Volume' -Namespace 'root/Microsoft/Windows/Storage' -Filter ("DriveLetter='" + $letter + "'"))
    }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch {
        return [pscustomobject]@{ Measured = $false; Reason = [string]$_.Exception.Message; Present = $false; HealthStatus = $null; Health = 'NotRead' }
    }
    if ($found.Count -ne 1) { return $none }
    $status = ConvertTo-SwHealthInteger (Get-SwHealthValue $found[0] 'HealthStatus')
    $health = 'NotRead'
    $stored = $null
    if ($null -ne $status) {
        $stored = [int]$status
        if ($status -eq 0) { $health = 'Healthy' }
        elseif ($status -eq 1) { $health = 'ScanNeeded' }
        elseif ($status -eq 2) { $health = 'SpotFixNeeded' }
        elseif ($status -eq 3) { $health = 'FullRepairNeeded' }
    }
    return [pscustomobject]@{ Measured = $true; Reason = $null; Present = $true; HealthStatus = $stored; Health = $health }
}

# ============================================================================
# Memory, uptime, updates, pending restart
# ============================================================================

function Get-SwOperatingSystemRow {
    # The one row of Win32_OperatingSystem, or a failure text. Gives @{ Row; Reason }.
    try {
        $rows = @(Invoke-SwCimQuery -ClassName 'Win32_OperatingSystem')
        if ($rows.Count -lt 1 -or $null -eq $rows[0]) { return @{ Row = $null; Reason = 'the operating system query gave no result' } }
        return @{ Row = $rows[0]; Reason = $null }
    }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { return @{ Row = $null; Reason = [string]$_.Exception.Message } }
}

function Get-SwMemoryInfo {
    <#
    .SYNOPSIS
        Total, free and used memory in bytes and the used share in percent.
    #>
    $answer = Get-SwOperatingSystemRow
    if ($null -eq $answer.Row) {
        return [pscustomobject]@{ Measured = $false; Reason = [string]$answer.Reason; TotalBytes = $null; FreeBytes = $null; UsedBytes = $null; UsedPercent = $null }
    }
    $total = ConvertTo-SwHealthInteger (Get-SwHealthValue $answer.Row 'TotalVisibleMemorySize')
    $free = ConvertTo-SwHealthInteger (Get-SwHealthValue $answer.Row 'FreePhysicalMemory')
    if ($null -eq $total -or $null -eq $free -or $total -le 0 -or $free -lt 0 -or $free -gt $total) {
        return [pscustomobject]@{ Measured = $false; Reason = 'the memory values are missing or not plausible'; TotalBytes = $null; FreeBytes = $null; UsedBytes = $null; UsedPercent = $null }
    }
    # The values are kilobytes.
    $totalBytes = [long]($total * 1024)
    $freeBytes = [long]($free * 1024)
    $usedBytes = [long]($totalBytes - $freeBytes)
    $percent = [Math]::Round(([double]$usedBytes * 100 / [double]$totalBytes), 1, [System.MidpointRounding]::AwayFromZero)
    return [pscustomobject]@{ Measured = $true; Reason = $null; TotalBytes = $totalBytes; FreeBytes = $freeBytes; UsedBytes = $usedBytes; UsedPercent = [double]$percent }
}

function Get-SwUptimeInfo {
    <#
    .SYNOPSIS
        The time of the last boot and the uptime in days.
    #>
    param([datetime]$Now)

    if (-not $PSBoundParameters.ContainsKey('Now')) { $Now = Get-SwHealthNow }
    $answer = Get-SwOperatingSystemRow
    if ($null -eq $answer.Row) {
        return [pscustomobject]@{ Measured = $false; Reason = [string]$answer.Reason; LastBoot = $null; UptimeDays = $null }
    }
    $boot = Get-SwHealthValue $answer.Row 'LastBootUpTime'
    if ($boot -isnot [datetime]) {
        return [pscustomobject]@{ Measured = $false; Reason = 'the boot time is missing or not a date'; LastBoot = $null; UptimeDays = $null }
    }
    if ($boot -gt $Now) {
        return [pscustomobject]@{ Measured = $false; Reason = 'the boot time lies after the time of the check'; LastBoot = $null; UptimeDays = $null }
    }
    $days = [Math]::Round(($Now - $boot).TotalDays, 1, [System.MidpointRounding]::AwayFromZero)
    return [pscustomobject]@{ Measured = $true; Reason = $null; LastBoot = [datetime]$boot; UptimeDays = [double]$days }
}

function Get-SwUpdateInfo {
    <#
    .SYNOPSIS
        The date of the last installed update and the newest entries, from the installed-update list.
    .DESCRIPTION
        The date is read as the raw value of InstalledOn, which is text whose format varies. A format
        that cannot be told from another (day first or month first) makes the whole part not measured:
        no age, no finding.
    #>
    param([int]$Count = 5, [datetime]$Now)

    if (-not $PSBoundParameters.ContainsKey('Now')) { $Now = Get-SwHealthNow }
    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    try { $rows = @(Invoke-SwCimQuery -ClassName 'Win32_QuickFixEngineering') }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { return (New-SwUpdateFailure -Reason ([string]$_.Exception.Message)) }

    $formats = [string[]]@('M/d/yyyy', 'MM/dd/yyyy', 'M/d/yyyy h:mm:ss tt')
    $limit = $Now + [timespan]'1.00:00:00'
    $dated = @()
    foreach ($row in $rows) {
        if ($null -eq $row) { continue }
        $raw = $null
        $properties = Get-SwHealthValue $row 'CimInstanceProperties'
        if ($null -ne $properties) {
            $property = $properties['InstalledOn']
            if ($null -ne $property) { $raw = Get-SwHealthValue $property 'Value' }
        }
        $moment = $null
        if ($raw -is [datetime]) {
            $moment = $raw
            if ($moment.Kind -eq [System.DateTimeKind]::Utc) { $moment = $moment.ToLocalTime() }
        }
        elseif ($null -eq $raw) { continue }
        else {
            $text = ([string]$raw).Trim()
            if ($text.Length -eq 0) { continue }
            if ([regex]::IsMatch($text, '\A(0[xX])?[0-9A-Fa-f]{16}\z')) {
                try {
                    $digits = [regex]::Replace($text, '\A0[xX]', '')
                    $moment = [datetime]::FromFileTimeUtc([Convert]::ToInt64($digits, 16)).ToLocalTime()
                }
                catch [System.Management.Automation.PipelineStoppedException] { throw }
                catch { $moment = $null }
            }
            else {
                $parsed = [datetime]::MinValue
                if ([datetime]::TryParseExact($text, $formats, $invariant, [System.Globalization.DateTimeStyles]::None, [ref]$parsed)) { $moment = $parsed }
            }
            if ($null -eq $moment) { return (New-SwUpdateFailure -Reason 'ambiguous date format') }
        }
        if ($moment -gt $limit) { continue }
        $dated += [pscustomobject]@{ Id = [string](Get-SwHealthValue $row 'HotFixID'); Description = [string](Get-SwHealthValue $row 'Description'); InstalledOn = [datetime]$moment }
    }

    if ($dated.Count -eq 0) {
        return [pscustomobject]@{ Measured = $true; Reason = $null; LastInstalledOn = $null; DaysSinceLastInstall = $null; Recent = @() }
    }
    $ordered = @($dated | Sort-Object -Property @{ Expression = { $_.InstalledOn }; Descending = $true }, @{ Expression = { $_.Id }; Descending = $false })
    $last = [datetime]$ordered[0].InstalledOn
    $days = ($Now.Date - $last.Date).Days
    if ($days -lt 0) { $days = 0 }
    $recent = @()
    if ($Count -gt 0) { $recent = @($ordered | Select-Object -First $Count) }
    return [pscustomobject]@{ Measured = $true; Reason = $null; LastInstalledOn = $last; DaysSinceLastInstall = [int]$days; Recent = @($recent) }
}

function New-SwUpdateFailure {
    # The result of Get-SwUpdateInfo when the dates cannot be used.
    param([string]$Reason)

    return [pscustomobject]@{ Measured = $false; Reason = $Reason; LastInstalledOn = $null; DaysSinceLastInstall = $null; Recent = @() }
}

function Get-SwPendingUpdates {
    <#
    .SYNOPSIS
        The number of pending updates and of important ones, from the local update catalog only.
    .DESCRIPTION
        The catalog is asked in a bounded job with the online search switched off, so nothing goes to
        the network and a hanging service cannot hold the caller. An answer that is not exactly one
        object with two consistent whole numbers counts as not measured, never as 0.
    #>
    param([int]$TimeoutSeconds = 10)

    $job = Invoke-SwBoundedJob -ScriptBlock {
        $session = New-Object -ComObject Microsoft.Update.Session
        $searcher = $session.CreateUpdateSearcher()
        $searcher.Online = $false
        $found = $searcher.Search('IsInstalled=0 and IsHidden=0')
        $total = 0
        $important = 0
        foreach ($update in $found.Updates) {
            $total++
            $severity = [string]$update.MsrcSeverity
            if ($severity -ceq 'Critical' -or $severity -ceq 'Important') { $important++ }
        }
        [pscustomobject]@{ Total = $total; Important = $important }
    } -TimeoutSeconds $TimeoutSeconds

    if ($job.Completed -ne $true) {
        $why = [string]$job.Error
        if ([string]::IsNullOrEmpty($why)) { $why = 'the update catalog could not be read' }
        return [pscustomobject]@{ Measured = $false; Reason = $why; Total = $null; Important = $null }
    }
    $output = @($job.Output)
    if ($output.Count -ne 1) { return [pscustomobject]@{ Measured = $false; Reason = 'the update catalog gave no usable answer'; Total = $null; Important = $null } }
    $total = ConvertTo-SwHealthInteger (Get-SwHealthValue $output[0] 'Total')
    $important = ConvertTo-SwHealthInteger (Get-SwHealthValue $output[0] 'Important')
    if ($null -eq $total -or $null -eq $important -or $total -lt 0 -or $important -lt 0 -or $important -gt $total) {
        return [pscustomobject]@{ Measured = $false; Reason = 'the update catalog gave an answer that does not add up'; Total = $null; Important = $null }
    }
    return [pscustomobject]@{ Measured = $true; Reason = $null; Total = [int]$total; Important = [int]$important }
}

function Get-SwRebootInfo {
    <#
    .SYNOPSIS
        Whether a restart is pending, from the two markers of Windows Update and component servicing.
    .DESCRIPTION
        Only the existence of the two keys counts. A marker that cannot be read, with the other one
        absent, leaves the answer unknown ($null), never "no restart".
    #>
    $sources = @(
        @{ Name = 'CBS'; Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending' }
        @{ Name = 'WindowsUpdate'; Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired' }
    )
    $markers = @()
    $unreadable = @()
    foreach ($source in $sources) {
        try {
            $key = Read-SwRegistryKey -Hive 'LocalMachine' -Path $source.Path
            if ($null -ne $key) { $markers += [string]$source.Name }
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { $unreadable += ([string]$source.Name + ': ' + [string]$_.Exception.Message) }
    }
    if ($markers.Count -gt 0) {
        return [pscustomobject]@{ Measured = $true; Reason = $null; Pending = $true; Markers = [string[]]@($markers) }
    }
    if ($unreadable.Count -gt 0) {
        return [pscustomobject]@{ Measured = $false; Reason = ($unreadable -join '; '); Pending = $null; Markers = [string[]]@() }
    }
    return [pscustomobject]@{ Measured = $true; Reason = $null; Pending = $false; Markers = [string[]]@() }
}

# ============================================================================
# Start entries
# ============================================================================

function Get-SwStartupInfo {
    <#
    .SYNOPSIS
        The programs that start with Windows from the Run keys and the two Startup folders, and which
        of them are switched on.
    .DESCRIPTION
        An entry is active unless the StartupApproved value of its source has bit 0 of its first byte
        set. A source that is missing counts as read and empty; one that exists and cannot be read is
        named in Missing. Not measured only when no source could be read.
    #>
    $approved = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
    $approvedMachine = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
    $sources = @(
        @{ Source = 'HKCU Run'; Kind = 'registry'; Hive = 'CurrentUser'; Path = 'Software\Microsoft\Windows\CurrentVersion\Run'
            Approvals = @(@{ Hive = 'CurrentUser'; Path = ($approved + '\Run') }, @{ Hive = 'CurrentUser'; Path = ($approved + '\Run32') }) }
        @{ Source = 'HKLM Run'; Kind = 'registry'; Hive = 'LocalMachine'; Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
            Approvals = @(@{ Hive = 'LocalMachine'; Path = ($approvedMachine + '\Run') }) }
    )
    if ([System.Environment]::Is64BitOperatingSystem) {
        $sources += @{ Source = 'HKLM Run (32-bit)'; Kind = 'registry'; Hive = 'LocalMachine'; Path = 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
            Approvals = @(@{ Hive = 'LocalMachine'; Path = ($approvedMachine + '\Run32') }) }
    }
    $sources += @{ Source = 'Startup folder'; Kind = 'folder'; Folder = 'Startup'
        Approvals = @(@{ Hive = 'CurrentUser'; Path = ($approved + '\StartupFolder') }) }
    $sources += @{ Source = 'Common Startup folder'; Kind = 'folder'; Folder = 'CommonStartup'
        Approvals = @(@{ Hive = 'LocalMachine'; Path = ($approvedMachine + '\StartupFolder') }) }

    $entries = @()
    $missing = @()
    $readable = 0
    foreach ($source in $sources) {
        $found = @()
        try {
            if ($source.Kind -ceq 'registry') {
                $key = Read-SwRegistryKey -Hive $source.Hive -Path $source.Path
                if ($null -ne $key) {
                    foreach ($value in @(Get-SwHealthValue $key 'Values')) {
                        $valueName = [string](Get-SwHealthValue $value 'Name')
                        $kind = [string](Get-SwHealthValue $value 'Kind')
                        $data = Get-SwHealthValue $value 'Data' -Keep
                        if ($valueName.Length -eq 0) { continue }
                        if ($kind -cne 'String' -and $kind -cne 'ExpandString') { continue }
                        if ($null -eq $data -or ([string]$data).Trim().Length -eq 0) { continue }
                        $found += [pscustomobject]@{ Name = $valueName; Command = [string]$data; Source = [string]$source.Source; Active = $true }
                    }
                }
            }
            else {
                $folderPath = Get-SwKnownFolder -Name $source.Folder
                if (-not [string]::IsNullOrEmpty($folderPath)) {
                    $listing = Get-SwFolderFiles -Path $folderPath
                    if ((Get-SwHealthValue $listing 'Exists') -eq $true) {
                        foreach ($file in @(Get-SwHealthValue $listing 'Files')) {
                            $fileName = [string](Get-SwHealthValue $file 'Name')
                            if ($fileName.Length -eq 0) { continue }
                            if ((Get-SwHealthValue $file 'Hidden') -eq $true -or (Get-SwHealthValue $file 'System') -eq $true) { continue }
                            if ($fileName -ieq 'desktop.ini') { continue }
                            $found += [pscustomobject]@{ Name = $fileName; Command = [string](Get-SwHealthValue $file 'FullName'); Source = [string]$source.Source; Active = $true }
                        }
                    }
                }
            }
            $readable++
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch {
            $missing += [string]$source.Source
            continue
        }

        if ($found.Count -gt 0) {
            # An entry is off when one of the approval keys of its source says so.
            $off = @{}
            $approvalMissing = $false
            foreach ($approval in $source.Approvals) {
                try { $approvalKey = Read-SwRegistryKey -Hive $approval.Hive -Path $approval.Path }
                catch [System.Management.Automation.PipelineStoppedException] { throw }
                catch { $approvalKey = $null; $approvalMissing = $true }
                if ($null -eq $approvalKey) { continue }
                foreach ($value in @(Get-SwHealthValue $approvalKey 'Values')) {
                    $data = Get-SwHealthValue $value 'Data' -Keep
                    if ([string](Get-SwHealthValue $value 'Kind') -cne 'Binary') { continue }
                    if ($data -isnot [byte[]] -or $data.Length -lt 1) { continue }
                    if (([int]$data[0] -band 1) -eq 1) { $off[([string](Get-SwHealthValue $value 'Name')).ToLowerInvariant()] = $true }
                }
            }
            if ($approvalMissing) { $missing += ([string]$source.Source + ' approval') }
            foreach ($entry in $found) {
                if ($off.ContainsKey($entry.Name.ToLowerInvariant())) { $entry.Active = $false }
                $entries += $entry
            }
        }
    }

    if ($readable -eq 0) {
        return [pscustomobject]@{ Measured = $false; Reason = 'no start source could be read'; Count = $null; Registered = $null; Entries = @(); Missing = [string[]]@($missing) }
    }
    $active = @($entries | Where-Object { $_.Active -eq $true })
    return [pscustomobject]@{
        Measured = $true
        Reason = $null
        Count = [int]$active.Count
        Registered = [int]@($entries).Count
        Entries = @($entries)
        Missing = [string[]]@($missing)
    }
}

# ============================================================================
# Power and image
# ============================================================================

function Get-SwPowerState {
    <#
    .SYNOPSIS
        external, battery or unknown. external only when every source agrees; unknown never allows
        work that needs mains power.
    #>
    $line = 'Unknown'
    $noBattery = $null
    try {
        $status = Get-SwSystemPowerStatus
        $lineValue = [string](Get-SwHealthValue $status 'PowerLineStatus')
        if ($lineValue -ceq 'Online' -or $lineValue -ceq 'Offline') { $line = $lineValue }
        $flag = Get-SwHealthValue $status 'NoSystemBattery'
        if ($flag -is [bool]) { $noBattery = $flag }
    }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { $line = 'Unknown' }

    try { $batteries = @(Invoke-SwCimQuery -ClassName 'Win32_Battery') }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { return [pscustomobject]@{ State = 'unknown' } }

    if ($batteries.Count -eq 0) {
        # A PC without a battery reports the line as Online; a line that says otherwise is not trusted.
        if ($line -ceq 'Online' -and $noBattery -ne $false) { return [pscustomobject]@{ State = 'external' } }
        if ($line -ceq 'Offline') { return [pscustomobject]@{ State = 'battery' } }
        return [pscustomobject]@{ State = 'unknown' }
    }

    try { $statuses = @(Invoke-SwCimQuery -ClassName 'BatteryStatus' -Namespace 'root/wmi') }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { return [pscustomobject]@{ State = 'unknown' } }
    $active = @($statuses | Where-Object { (Get-SwHealthValue $_ 'Active') -eq $true -and (Get-SwHealthValue $_ 'Active') -is [bool] })
    if ($active.Count -lt $batteries.Count) { return [pscustomobject]@{ State = 'unknown' } }

    $discharging = $false
    $invalid = $false
    foreach ($item in $active) {
        $online = Get-SwHealthValue $item 'PowerOnline'
        $drain = Get-SwHealthValue $item 'Discharging'
        if ($online -isnot [bool] -or $drain -isnot [bool]) { $invalid = $true; continue }
        if ($online -eq $false -or $drain -eq $true) { $discharging = $true }
    }
    if ($discharging) { return [pscustomobject]@{ State = 'battery' } }
    if ($invalid) { return [pscustomobject]@{ State = 'unknown' } }
    if ($line -ceq 'Online') { return [pscustomobject]@{ State = 'external' } }
    if ($line -ceq 'Offline') { return [pscustomobject]@{ State = 'battery' } }
    return [pscustomobject]@{ State = 'unknown' }
}

function Get-SwImageHealth {
    <#
    .SYNOPSIS
        The state of the Windows image from DISM CheckHealth: Healthy, Repairable or NonRepairable.
    .DESCRIPTION
        Needs administrator rights; Get-SwHealth does not call it. Runs in a bounded job. Any other
        answer, a failure or the time limit gives State $null; TimedOut tells the last case apart.
    #>
    param([int]$TimeoutSeconds = 120)

    $job = Invoke-SwBoundedJob -ScriptBlock {
        [string](Repair-WindowsImage -Online -CheckHealth).ImageHealthState
    } -TimeoutSeconds $TimeoutSeconds

    $timedOut = ($job.TimedOut -eq $true)
    if ($job.Completed -ne $true) {
        $why = [string]$job.Error
        if ([string]::IsNullOrEmpty($why)) { $why = 'the image check did not complete' }
        return [pscustomobject]@{ Measured = $false; Reason = $why; State = $null; TimedOut = $timedOut }
    }
    $output = @($job.Output)
    if ($output.Count -eq 1 -and $output[0] -is [string] -and (@('Healthy', 'Repairable', 'NonRepairable') -ccontains $output[0])) {
        return [pscustomobject]@{ Measured = $true; Reason = $null; State = [string]$output[0]; TimedOut = $false }
    }
    return [pscustomobject]@{ Measured = $false; Reason = 'the image check gave an answer that is not a known state'; State = $null; TimedOut = $timedOut }
}

# ============================================================================
# The whole state and its findings
# ============================================================================

function Get-SwHealthFindings {
    <#
    .SYNOPSIS
        The problems that the state shows: unhealthy disks, important updates pending, an old last
        update, a pending restart. Never throws; a part that is missing or not measured gives nothing.
    #>
    param($Health)

    $findings = @()
    try {
        # Disks: one finding for each disk name, the worst state wins.
        $names = @()
        $worst = @{}
        $shown = @{}
        $disks = Get-SwHealthValue $Health 'Disks'
        $physical = Get-SwHealthValue $disks 'PhysicalDisks'
        $candidates = @()
        if ((Get-SwHealthValue $physical 'Measured') -eq $true) {
            foreach ($item in @(Get-SwHealthValue $physical 'Items')) {
                $candidates += [pscustomobject]@{ Name = [string](Get-SwHealthValue $item 'Name'); State = [string](Get-SwHealthValue $item 'Health') }
            }
        }
        foreach ($drive in @(Get-SwHealthValue $disks 'Drives')) {
            $diskName = Get-SwHealthValue $drive 'DiskName'
            if ($null -eq $diskName -or ([string]$diskName).Length -eq 0) { $diskName = 'drive ' + [string](Get-SwHealthValue $drive 'Drive') }
            $candidates += [pscustomobject]@{ Name = [string]$diskName; State = [string](Get-SwHealthValue $drive 'Health') }
        }
        foreach ($candidate in $candidates) {
            $rank = 0
            if ($candidate.State -ceq 'Warning') { $rank = 1 }
            elseif ($candidate.State -ceq 'Unhealthy') { $rank = 2 }
            if ($rank -eq 0) { continue }
            $key = $candidate.Name.ToLowerInvariant()
            if (-not $worst.ContainsKey($key)) {
                $worst[$key] = $rank
                $shown[$key] = $candidate.Name
                $names += $key
            }
            elseif ($rank -gt $worst[$key]) { $worst[$key] = $rank }
        }
        foreach ($key in $names) {
            $label = ConvertTo-SwHealthText $shown[$key]
            if ($worst[$key] -eq 2) {
                $findings += [pscustomobject]@{ Id = 'DiskUnhealthy'; Text = ('Disk ' + $label + ' reports Unhealthy'); Hint = 'Back up your data now' }
            }
            else {
                $findings += [pscustomobject]@{ Id = 'DiskWarning'; Text = ('Disk ' + $label + ' reports Warning'); Hint = 'Back up your data; the disk may fail' }
            }
        }

        $pending = Get-SwHealthValue $Health 'PendingUpdates'
        if ((Get-SwHealthValue $pending 'Measured') -eq $true) {
            $important = ConvertTo-SwHealthInteger (Get-SwHealthValue $pending 'Important')
            if ($null -ne $important -and $important -gt 0) {
                $text = [string]$important + ' important updates pending'
                if ($important -eq 1) { $text = '1 important update pending' }
                $findings += [pscustomobject]@{ Id = 'ImportantUpdates'; Text = $text; Hint = 'Open Windows Update' }
            }
        }

        $updates = Get-SwHealthValue $Health 'Updates'
        if ((Get-SwHealthValue $updates 'Measured') -eq $true) {
            $days = ConvertTo-SwHealthInteger (Get-SwHealthValue $updates 'DaysSinceLastInstall')
            if ($null -ne $days -and $days -gt 45) {
                $findings += [pscustomobject]@{ Id = 'UpdatesOld'; Text = ('Last update installed ' + [string]$days + ' days ago'); Hint = 'Open Windows Update' }
            }
        }

        $reboot = Get-SwHealthValue $Health 'Reboot'
        if ((Get-SwHealthValue $reboot 'Measured') -eq $true) {
            $flag = Get-SwHealthValue $reboot 'Pending'
            if ($flag -is [bool] -and $flag) {
                $findings += [pscustomobject]@{ Id = 'RestartPending'; Text = 'Restart pending'; Hint = 'Restart Windows' }
            }
        }
    }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { $null = $_ }
    return @($findings)
}

function Get-SwHealth {
    <#
    .SYNOPSIS
        The state of the PC as one object: IsAdmin, the seven parts, NotMeasured and Findings.
    .DESCRIPTION
        Every part runs in its own try, so one failure never hides the others. The run has a total time
        limit: before each part from the second on, a run that is over the limit skips the rest, which
        are then not measured. A part that is running is not cut off.
    #>
    param([datetime]$Now)

    if (-not $PSBoundParameters.ContainsKey('Now')) { $Now = Get-SwHealthNow }
    $configured = $null
    try { $configured = $script:SwHealthTotalTimeoutSeconds }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { $configured = $null }
    $limit = ConvertTo-SwHealthLimit -Configured $configured -Default 60
    $watch = [System.Diagnostics.Stopwatch]::StartNew()

    $isAdmin = $false
    try {
        $answer = Test-SwAdmin
        if ($answer -is [bool] -and $answer -eq $true) { $isAdmin = $true }
    }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { $isAdmin = $false }

    $late = 'health check time limit reached'
    $over = $false

    try { $disks = Get-SwDiskInfo -Now $Now }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { $disks = New-SwHealthPart -Reason ([string]$_.Exception.Message) }

    if ($over -or $watch.Elapsed.TotalSeconds -ge $limit) { $over = $true; $memory = New-SwHealthPart -Reason $late }
    else {
        try { $memory = Get-SwMemoryInfo }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { $memory = New-SwHealthPart -Reason ([string]$_.Exception.Message) }
    }

    if ($over -or $watch.Elapsed.TotalSeconds -ge $limit) { $over = $true; $uptime = New-SwHealthPart -Reason $late }
    else {
        try { $uptime = Get-SwUptimeInfo -Now $Now }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { $uptime = New-SwHealthPart -Reason ([string]$_.Exception.Message) }
    }

    if ($over -or $watch.Elapsed.TotalSeconds -ge $limit) { $over = $true; $updates = New-SwHealthPart -Reason $late }
    else {
        try { $updates = Get-SwUpdateInfo -Now $Now }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { $updates = New-SwHealthPart -Reason ([string]$_.Exception.Message) }
    }

    if ($over -or $watch.Elapsed.TotalSeconds -ge $limit) { $over = $true; $pendingUpdates = New-SwHealthPart -Reason $late }
    else {
        try { $pendingUpdates = Get-SwPendingUpdates }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { $pendingUpdates = New-SwHealthPart -Reason ([string]$_.Exception.Message) }
    }

    if ($over -or $watch.Elapsed.TotalSeconds -ge $limit) { $over = $true; $startup = New-SwHealthPart -Reason $late }
    else {
        try { $startup = Get-SwStartupInfo }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { $startup = New-SwHealthPart -Reason ([string]$_.Exception.Message) }
    }

    if ($over -or $watch.Elapsed.TotalSeconds -ge $limit) { $over = $true; $reboot = New-SwHealthPart -Reason $late }
    else {
        try { $reboot = Get-SwRebootInfo }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { $reboot = New-SwHealthPart -Reason ([string]$_.Exception.Message) }
    }
    $watch.Stop()

    $parts = [ordered]@{ Disks = $disks; Memory = $memory; Uptime = $uptime; Updates = $updates; PendingUpdates = $pendingUpdates; Startup = $startup; Reboot = $reboot }
    $notMeasured = @()
    foreach ($name in $parts.Keys) {
        $part = $parts[$name]
        if ((Get-SwHealthValue $part 'Measured') -ne $true) {
            $notMeasured += [pscustomobject]@{ Name = [string]$name; Reason = [string](Get-SwHealthValue $part 'Reason') }
        }
    }

    $view = [pscustomobject]@{
        IsAdmin = $isAdmin
        Disks = $disks
        Memory = $memory
        Uptime = $uptime
        Updates = $updates
        PendingUpdates = $pendingUpdates
        Startup = $startup
        Reboot = $reboot
        NotMeasured = @($notMeasured)
    }
    $findings = @()
    try { $findings = @(Get-SwHealthFindings -Health $view) }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { $findings = @() }

    return [pscustomobject]@{
        IsAdmin = $isAdmin
        Disks = $disks
        Memory = $memory
        Uptime = $uptime
        Updates = $updates
        PendingUpdates = $pendingUpdates
        Startup = $startup
        Reboot = $reboot
        NotMeasured = @($notMeasured)
        Findings = @($findings)
    }
}

function Get-SweeprHealth {
    # Old name of Get-SwHealth for callers that were not changed yet; forwards what it was given.
    param([datetime]$Now)

    $arguments = @{}
    if ($PSBoundParameters.ContainsKey('Now')) { $arguments['Now'] = $Now }
    return (Get-SwHealth @arguments)
}
