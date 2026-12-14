# Sweepr - Optimize Command
# Checks the state of the PC and runs a few bounded maintenance steps with the tools Windows ships:
# a status line, the health of the disks, the optimization of the system drive (only with
# administrator rights, a healthy disk and volume and mains power), the last optimization of the
# other drives, pending updates, a pending restart, the active startup apps, the system image and
# (on request) its repair and the System File Checker. --dry-run reads everything and changes nothing.
# The state of the system comes from lib\core\health.ps1; this script holds the options, the help,
# the run (head, status line, sections, questions, the three actions, operations log, summary) and
# the exit code.
#
# Dot-sourcing the file (. .\optimize.ps1) defines the functions and loads the modules and returns:
# no run, no exit, no output. Otherwise it runs. Exit codes: 0 the help was shown or the run reached
# its summary (problems that Windows reports, skipped steps and unknown values do not change that);
# 1 the run could not start or a step broke off.

#Requires -Version 5.1
[CmdletBinding(PositionalBinding = $false)]
param(
    [Alias('dry-run')]
    [switch]$DryRun,

    [Alias('d')]
    [switch]$DebugMode,

    [Alias('h')]
    [switch]$ShowHelp
)

# ============================================================================
# Loading check
# ============================================================================

function Get-SwOptimizePathCollision {
    <#
    .SYNOPSIS
        A message when Windows PowerShell 5.1 would take another folder than Path, otherwise $null.
    .DESCRIPTION
        Windows PowerShell 5.1 reads [ ] * ? in a path that is loaded as a pattern, so a folder called
        Tools [USB] also matches a folder called Tools U, and the files of the wrong folder could be
        used. PowerShell 7 takes an existing path literally. Only the edition Desktop (the running
        edition when none is given) and only a path with one of these characters can collide: the path
        is resolved as a pattern, and a match other than the literal folder is a collision. A path
        that cannot be resolved is used as it is, so it is no collision. Never throws.
    #>
    param([string]$Path, [string]$Edition)

    try {
        if ([string]::IsNullOrEmpty($Edition)) { $Edition = [string]$PSVersionTable.PSEdition }
        if ($Edition -cne 'Desktop') { return $null }
        if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
        if ($Path.IndexOfAny([char[]]'[]*?') -lt 0) { return $null }

        $found = @()
        try {
            $provider = $null
            $found = @($ExecutionContext.SessionState.Path.GetResolvedProviderPathFromPSPath($Path, [ref]$provider))
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { return $null }

        $literal = [System.IO.Path]::GetFullPath($Path)
        foreach ($item in $found) {
            if (-not [string]::Equals([System.IO.Path]::GetFullPath([string]$item), $literal, [System.StringComparison]::OrdinalIgnoreCase)) {
                $text = 'Sweepr cannot use the folder ' + $Path + ': a folder name with [ ] * or ? is read as a pattern by Windows PowerShell 5.1, and here it also matches ' +
                    [string]$item + '. Rename or move the installation to a folder without these characters.'
                return [regex]::Replace($text, '[\x00-\x1F\x7F-\x9F]', ' ')
            }
        }
        return $null
    }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { return $null }
}

# ============================================================================
# Small helpers
# ============================================================================

function ConvertTo-SwOptimizeText {
    <#
    .SYNOPSIS
        Text from data without control and bidirectional characters, each replaced by one space.
    .DESCRIPTION
        The writers of the log module keep tab, line feed and carriage return, and the result frame
        keeps everything, so text from the system goes through here before it is shown or logged.
    #>
    param([string]$Text)

    if ($null -eq $Text) { return '' }
    # The ranges are built from code points so that this file stays ASCII.
    $pattern = '[\x00-\x1F\x7F-\x9F' + [string][char]0x202A + '-' + [string][char]0x202E + [string][char]0x2066 + '-' + [string][char]0x2069 + ']'
    return [regex]::Replace($Text, $pattern, ' ')
}

function Get-SwOptimizeValue {
    # One property of an object, or $null when the object or the property is missing. Data of the
    # system module can be incomplete (a part that was not measured has fewer fields), and strict
    # mode throws on a missing property.
    param($Object, [string]$Name)

    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Get-SwOptimizeList {
    # The items of a field as an array without $null entries. The result is an array even when it is
    # empty: callers assign it with $x = ..., never with @(...), because the comma keeps the array
    # from being unrolled into nothing.
    param($Object, [string]$Name)

    $value = Get-SwOptimizeValue $Object $Name
    $items = @()
    foreach ($item in @($value)) {
        if ($null -ne $item) { $items += $item }
    }
    return , $items
}

function Test-SwOptimizeTrue {
    # True only for a real [bool] $true; 1, 'True' and a missing value are no.
    param($Value)

    return (($Value -is [bool]) -and $Value)
}

function Get-SwOptimizeCbsPath {
    # The log of the component store, below the Windows folder, which is the parent of the system folder.
    $platform = Get-SwPlatformInfo
    $directory = [string](Get-SwOptimizeValue $platform 'SystemDirectory')
    if ([string]::IsNullOrWhiteSpace($directory)) { return '%windir%\Logs\CBS\CBS.log' }
    $parent = [regex]::Replace($directory.TrimEnd([char[]]'\'), '\\[^\\]*\z', '')
    return $parent + '\Logs\CBS\CBS.log'
}

function Get-SwOptimizeReasonText {
    # The text of a reason for not optimizing the system drive.
    param([string]$Reason, [string]$VolumeHealth)

    if ($Reason -ceq 'system-drive') { return 'system drive unknown' }
    if ($Reason -ceq 'disk-warning') { return 'disk reports Warning' }
    if ($Reason -ceq 'disk-unhealthy') { return 'disk reports Unhealthy' }
    if ($Reason -ceq 'disk-not-read') { return 'disk health could not be read' }
    if ($Reason -ceq 'needs-console') { return 'needs an interactive console' }
    if ($Reason -ceq 'power') { return 'no external power confirmed' }
    if ($Reason -ceq 'volume') { return 'volume could not be read' }
    if ($Reason -ceq 'volume-health') { return 'volume needs repair (' + (ConvertTo-SwOptimizeText $VolumeHealth) + ')' }
    return 'not allowed'
}

# ============================================================================
# Help
# ============================================================================

function Show-SwOptimizeHelp {
    <#
    .SYNOPSIS
        Writes the help of sw optimize to the host. Touches no state and needs no data folder.
    #>
    $yellow = [string](Get-SwColor -Name 'Yellow')
    $purple = [string](Get-SwColor -Name 'PurpleBold')
    $gray = [string](Get-SwColor -Name 'Gray')
    $reset = [string](Get-SwColor -Name 'NC')

    Write-Host ''
    Write-Host ($purple + 'sw optimize' + $reset + ' - Check the system and run a few maintenance steps')
    Write-Host ''
    Write-Host ($yellow + 'Usage:' + $reset + ' sw optimize [options]')
    Write-Host ''
    Write-Host ($yellow + 'Options:' + $reset)
    Write-Host '  --dry-run           Read everything and say what a real run would do; nothing is changed or asked'
    Write-Host '  -d, --debug         Show diagnostic lines'
    Write-Host '  -h, --help          Show this help'
    Write-Host ''
    Write-Host ($yellow + 'Steps:' + $reset)
    Write-Host '  Disk health         Health of the physical disks as Windows reports it'
    Write-Host '  Drive optimization  Only the system drive: trim on an SSD, defragmentation on a hard disk,'
    Write-Host '                      only with administrator rights, a healthy disk and volume and mains power.'
    Write-Host '                      Other drives only show the date of their last optimization.'
    Write-Host '  Windows Update      Pending updates from the local catalog (no online search) and the age of'
    Write-Host '                      the last installed update; more than 45 days is reported as a problem'
    Write-Host '  Restart             Whether Windows reports a pending restart'
    Write-Host '  Startup apps        The active startup apps; the list is shown and never changed'
    Write-Host '  System image        Checks the system image (administrator rights); a repair is offered when'
    Write-Host '                      Windows reports that it can be repaired'
    Write-Host '  System files        Offers System File Checker (administrator rights) after the image check'
    Write-Host ''
    Write-Host ($yellow + 'Examples:' + $reset)
    Write-Host '  sw optimize                 Check and optimize'
    Write-Host '  sw optimize --dry-run       Preview, change nothing'
    Write-Host ''
    Write-Host ($gray + 'Sweepr never asks for administrator rights. Without them only the checks run; the drive optimization,' + $reset)
    Write-Host ($gray + 'the system image and System File Checker are skipped and the summary says so.' + $reset)
    Write-Host ($gray + 'Without an interactive console (redirected output, a scheduled task) nothing is asked: the repair and' + $reset)
    Write-Host ($gray + 'System File Checker are skipped, and the system drive is optimized only when it is an SSD.' + $reset)
    Write-Host ($gray + 'Sweepr never restarts the computer and never changes the startup apps.' + $reset)
    Write-Host ''
}

# ============================================================================
# Decision and platform
# ============================================================================

function Get-SwOptimizeDecision {
    <#
    .SYNOPSIS
        Whether the system drive may be optimized, and the first reason when it may not.
    .DESCRIPTION
        Pure function. The reasons are checked in a fixed order with an ordinal, case-sensitive
        comparison, and only the named values count: an unknown or missing value is never taken as
        fine. Allowed is true only when no reason applies.
    #>
    param(
        [bool]$IsAdmin,
        [string]$SystemDrive,
        [string]$DiskHealth,
        [bool]$Interactive,
        [string]$MediaType,
        [string]$Power,
        [string]$VolumeHealth
    )

    $reason = $null
    if (-not $IsAdmin) { $reason = 'admin' }
    elseif ([string]::IsNullOrEmpty($SystemDrive)) { $reason = 'system-drive' }
    elseif ($DiskHealth -ceq 'Warning') { $reason = 'disk-warning' }
    elseif ($DiskHealth -ceq 'Unhealthy') { $reason = 'disk-unhealthy' }
    elseif ($DiskHealth -cne 'Healthy') { $reason = 'disk-not-read' }
    elseif ((-not $Interactive) -and ($MediaType -cne 'SSD')) { $reason = 'needs-console' }
    elseif ($Power -cne 'external') { $reason = 'power' }
    elseif (($VolumeHealth -cne 'Healthy') -and ($VolumeHealth -cne 'ScanNeeded') -and ($VolumeHealth -cne 'SpotFixNeeded') -and ($VolumeHealth -cne 'FullRepairNeeded')) { $reason = 'volume' }
    elseif ($VolumeHealth -cne 'Healthy') { $reason = 'volume-health' }

    return [pscustomobject]@{ Allowed = ($null -eq $reason); Reason = $reason }
}

function Get-SwPlatformInfo {
    # The system folder and the bitness of the process and of Windows. This is a seam: tests replace it.
    # An unknown value is '' or $false.
    $directory = ''
    $process = $false
    $system = $false
    try { $directory = [string][System.Environment]::SystemDirectory }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { $directory = '' }
    try { $process = [bool][System.Environment]::Is64BitProcess }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { $process = $false }
    try { $system = [bool][System.Environment]::Is64BitOperatingSystem }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { $system = $false }
    return [pscustomobject]@{ SystemDirectory = $directory; Is64BitProcess = $process; Is64BitOs = $system }
}

function Get-SwSfcPath {
    <#
    .SYNOPSIS
        The full path of sfc.exe for a system folder, or $null when the folder is not usable.
    .DESCRIPTION
        Pure function: it never touches the file system. A 32-bit process on 64-bit Windows would be
        redirected to the 32-bit folder, so it uses the Sysnative alias, which reaches the 64-bit
        folder. The folder must be a drive path without the characters [ ] * ?.
    #>
    param([string]$SystemDirectory, [bool]$Is64BitProcess, [bool]$Is64BitOs)

    try {
        if ([string]::IsNullOrEmpty($SystemDirectory)) { return $null }
        $directory = $SystemDirectory.TrimEnd([char[]]'\')
        if (-not [regex]::IsMatch($directory, '\A[A-Za-z]:\\.+\z')) { return $null }
        if ($directory.IndexOfAny([char[]]'[]*?') -ge 0) { return $null }
        if ($Is64BitProcess -or (-not $Is64BitOs)) { return $directory + '\sfc.exe' }
        $parent = [regex]::Replace($directory, '\\[^\\]*\z', '')
        return $parent + '\Sysnative\sfc.exe'
    }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { return $null }
}

# ============================================================================
# The three actions
# ============================================================================

function Invoke-SwVolumeOptimize {
    <#
    .SYNOPSIS
        Optimizes one drive with the default action of Windows for its medium.
    .DESCRIPTION
        Refuses unless the dry-run state is exactly false: the caller switches it off right before
        this call and on again right after it. The output of the cmdlet is dropped.
    #>
    param([string]$DriveLetter)

    try { $mode = Test-SwDryRunMode }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { $mode = $null }
    if ($mode -isnot [bool] -or $mode) { throw 'dry run: not started' }

    # The progress bar of the cmdlet would mix with the spinner of the caller.
    $ProgressPreference = 'SilentlyContinue'
    $null = Optimize-Volume -DriveLetter $DriveLetter -ErrorAction Stop
}

function Invoke-SwImageRepair {
    <#
    .SYNOPSIS
        Repairs the running system image and says whether Windows asks for a restart.
    .DESCRIPTION
        Refuses unless the dry-run state is exactly false. Gives only RestartNeeded: $true or $false
        when the result carries a real [bool], otherwise $null. The result object itself is dropped.
    #>
    try { $mode = Test-SwDryRunMode }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { $mode = $null }
    if ($mode -isnot [bool] -or $mode) { throw 'dry run: not started' }

    $ProgressPreference = 'SilentlyContinue'
    $repair = Repair-WindowsImage -Online -RestoreHealth -NoRestart -ErrorAction Stop

    $restart = $null
    if ($null -ne $repair) {
        $property = $repair.PSObject.Properties['RestartNeeded']
        if ($null -ne $property -and $property.Value -is [bool]) { $restart = [bool]$property.Value }
    }
    return [pscustomobject]@{ RestartNeeded = $restart }
}

function ConvertFrom-SwSfcBytes {
    <#
    .SYNOPSIS
        The text of the output of sfc.exe from its bytes.
    .DESCRIPTION
        sfc.exe writes UTF-16 when its output is redirected. A byte order mark, or a zero byte at an
        odd position, means UTF-16LE; everything else is read as UTF-8. Zero characters are removed.
        Never throws.
    #>
    param([byte[]]$Bytes)

    try {
        if ($null -eq $Bytes) { return '' }
        $count = $Bytes.Length
        if ($count -eq 0) { return '' }

        if ($count -ge 2 -and $Bytes[0] -eq 255 -and $Bytes[1] -eq 254) {
            $text = [System.Text.Encoding]::Unicode.GetString($Bytes, 2, $count - 2)
        }
        else {
            $wide = $false
            for ($i = 1; $i -lt $count; $i += 2) {
                if ($Bytes[$i] -eq 0) { $wide = $true; break }
            }
            if ($wide) { $text = [System.Text.Encoding]::Unicode.GetString($Bytes, 0, $count) }
            else { $text = [System.Text.Encoding]::UTF8.GetString($Bytes, 0, $count) }
        }
        return $text.Replace([string][char]0, '')
    }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { return '' }
}

function Invoke-SwSystemFileCheck {
    <#
    .SYNOPSIS
        Runs sfc /scannow and gives its exit code and its text.
    .DESCRIPTION
        Refuses unless the dry-run state is exactly false. The output goes to a new temporary file
        that this function creates and removes. The cleanup uses only .NET calls, so that it still
        works when the run is stopped with Ctrl+C, and it never follows a link.
    #>
    try { $mode = Test-SwDryRunMode }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { $mode = $null }
    if ($mode -isnot [bool] -or $mode) { throw 'dry run: not started' }

    $platform = Get-SwPlatformInfo
    $sfc = Get-SwSfcPath -SystemDirectory ([string](Get-SwOptimizeValue $platform 'SystemDirectory')) -Is64BitProcess (Test-SwOptimizeTrue (Get-SwOptimizeValue $platform 'Is64BitProcess')) -Is64BitOs (Test-SwOptimizeTrue (Get-SwOptimizeValue $platform 'Is64BitOs'))
    if ($null -eq $sfc) { throw 'sfc.exe path unknown' }

    $file = [System.IO.Path]::GetTempFileName()
    try {
        # Start-Process has no literal form of -RedirectStandardOutput, and Windows PowerShell 5.1 may read
        # these characters as a pattern, so a path with one of them is not used.
        if ($file.IndexOfAny([char[]]'[]*?') -ge 0) {
            return [pscustomobject]@{ Started = $false; ExitCode = $null; Text = ''; Reason = 'the path of the temporary file contains one of the characters [ ] * ?' }
        }

        $process = Start-Process -FilePath $sfc -ArgumentList '/scannow' -Wait -PassThru -NoNewWindow -RedirectStandardOutput $file -ErrorAction Stop

        $code = -1
        $raw = Get-SwOptimizeValue $process 'ExitCode'
        if ($raw -is [int]) { $code = [int]$raw }
        elseif ($raw -is [long] -and $raw -ge [int]::MinValue -and $raw -le [int]::MaxValue) { $code = [int]$raw }

        $text = ConvertFrom-SwSfcBytes -Bytes ([System.IO.File]::ReadAllBytes($file))
        return [pscustomobject]@{ Started = $true; ExitCode = [int]$code; Text = [string]$text; Reason = $null }
    }
    finally {
        # Only .NET calls here: a command could itself be stopped by Ctrl+C. A link is not followed.
        try {
            $attributes = [System.IO.File]::GetAttributes($file)
            if (-not $attributes.HasFlag([System.IO.FileAttributes]::ReparsePoint)) { [System.IO.File]::Delete($file) }
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { $null = $_ }
    }
}

function Get-SwSfcVerdict {
    <#
    .SYNOPSIS
        The result of sfc /scannow from its exit code and its text.
    .DESCRIPTION
        Pure function. A code other than 0 is a failure whatever the text says. With code 0 the English
        result sentences are searched for in a fixed order; a text that holds none of them (a localized
        Windows) is unknown, never a failure and never a success.
    #>
    param([int]$ExitCode, [string]$Text)

    if ($ExitCode -ne 0) { return 'failedcode' }
    if ($null -eq $Text) { return 'unknown' }
    $ignoreCase = [System.StringComparison]::OrdinalIgnoreCase
    if ($Text.IndexOf('could not perform the requested operation', $ignoreCase) -ge 0) { return 'notperformed' }
    if ($Text.IndexOf('did not find any integrity violations', $ignoreCase) -ge 0) { return 'clean' }
    if ($Text.IndexOf('found corrupt files and successfully repaired', $ignoreCase) -ge 0) { return 'repaired' }
    if ($Text.IndexOf('found corrupt files but was unable to fix', $ignoreCase) -ge 0) { return 'unrepaired' }
    return 'unknown'
}

# ============================================================================
# Questions
# ============================================================================

function Clear-SwOptimizeInputBuffer {
    # Drops keys that wait in the input buffer, at most 1000, so that a key pressed during a long step
    # does not answer the next question. Does nothing without a console, never blocks, never throws.
    try {
        if ([System.Console]::IsInputRedirected) { return }
        $dropped = 0
        while ($dropped -lt 1000 -and [System.Console]::KeyAvailable) {
            $null = [System.Console]::ReadKey($true)
            $dropped++
        }
    }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { $null = $_ }
}

function Read-SwOptimizeAnswer {
    <#
    .SYNOPSIS
        Asks a yes or no question; only y or Y is yes.
    .DESCRIPTION
        The spinner is stopped first, because it would overwrite the question and the typed answer;
        nothing is written between that and the question. A failing Read-Host is a no.
    #>
    param([string]$Prompt)

    $null = Stop-SwSpinner
    $null = Clear-SwOptimizeInputBuffer
    try { $answer = Read-Host $Prompt }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch { return $false }

    if ($null -eq $answer) { return $false }
    $text = ([string]$answer).Trim()
    return (($text -ceq 'y') -or ($text -ceq 'Y'))
}

# ============================================================================
# The run
# ============================================================================

function Start-SwOptimizeRun {
    <#
    .SYNOPSIS
        Runs the head, the status line, the seven sections and the summary; gives 0 or 1.
    .DESCRIPTION
        The dry-run state is switched on first, also in a real run. It is switched off only right before
        one of the three actions and on again in the finally block of that call. A stop (Ctrl+C) is never
        caught as an error: it runs through, after the state is on again and the running action is logged.
    #>
    param([Parameter(Mandatory)][bool]$IsDryRun)

    $null = Set-SwDryRunMode -Enabled $true
    $result = 0
    $failed = @()
    $running = $null

    try {
        # ---- the facts of the run, read once ----------------------------------------------------
        $isAdmin = $false
        try {
            $answer = @(Test-SwAdmin)
            $isAdmin = (($answer.Count -eq 1) -and ($answer[0] -is [bool]) -and $answer[0])
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { $isAdmin = $false }

        $interactive = $false
        try {
            $answer = @(Test-SwInteractiveOutput)
            $interactive = (($answer.Count -eq 1) -and ($answer[0] -is [bool]) -and $answer[0])
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { $interactive = $false }

        $sysDrive = $null
        try {
            $value = Get-SwSystemDrive
            if ($value -is [string] -and $value.Length -gt 0) { $sysDrive = $value }
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { $sysDrive = $null }

        # ---- head ----------------------------------------------------------------------------
        $yellow = [string](Get-SwColor -Name 'Yellow')
        $purple = [string](Get-SwColor -Name 'PurpleBold')
        $gray = [string](Get-SwColor -Name 'Gray')
        $reset = [string](Get-SwColor -Name 'NC')

        try {
            if (-not (Test-SwOutputRedirected)) { $null = Clear-Host }
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { $null = $_ }

        Write-Host ''
        Write-Host ($purple + 'Optimize Windows' + $reset)
        Write-Host ''
        if ($IsDryRun) { Write-Host ($yellow + 'Dry Run Mode' + $reset + ' - nothing is changed') }
        if (-not $isAdmin) { Write-Host ($gray + 'Without administrator rights this run checks only; open an administrator PowerShell to optimize and repair.' + $reset) }
        if ((-not $interactive) -and (-not $IsDryRun)) { Write-Host ($gray + 'No interactive console: no question is asked, and the repair and System File Checker are skipped.' + $reset) }

        # ---- system data ---------------------------------------------------------------------
        $health = $null
        try {
            $null = Start-SwSpinner -Message 'Checking the system'
            $health = Get-SwHealth -Now (Get-SwHealthNow)
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch {
            Write-SwError ('The system check failed: ' + (ConvertTo-SwOptimizeText $_.Exception.Message))
            $failed += 'system check'
            $result = 1
            $health = $null
        }
        finally {
            $null = Stop-SwSpinner
        }
        if ($null -eq $health) {
            $unread = [pscustomobject]@{ Measured = $false; Reason = 'system check failed' }
            $health = [pscustomobject]@{
                IsAdmin = $false; Disks = $unread; Memory = $unread; Uptime = $unread; Updates = $unread
                PendingUpdates = $unread; Startup = $unread; Reboot = $unread; NotMeasured = @(); Findings = @()
            }
        }

        $disks = Get-SwOptimizeValue $health 'Disks'
        $drives = Get-SwOptimizeList $disks 'Drives'
        $drivesMeasured = ((Get-SwOptimizeValue $disks 'Measured') -eq $true)

        # The entry of the system drive: found by the drive letter from Get-SwSystemDrive only.
        $sysEntry = $null
        if ($null -ne $sysDrive) {
            foreach ($drive in $drives) {
                if ([string]::Equals([string](Get-SwOptimizeValue $drive 'Drive'), $sysDrive, [System.StringComparison]::OrdinalIgnoreCase)) { $sysEntry = $drive; break }
            }
        }

        # ---- status line ---------------------------------------------------------------------
        try {
            $parts = @()
            $memory = Get-SwOptimizeValue $health 'Memory'
            if ((Get-SwOptimizeValue $memory 'Measured') -eq $true) {
                $parts += ((Format-SwByteSize ([long](Get-SwOptimizeValue $memory 'UsedBytes'))) + ' / ' + (Format-SwByteSize ([long](Get-SwOptimizeValue $memory 'TotalBytes'))) + ' RAM')
            }
            else { $parts += 'RAM not measured' }

            if ($null -eq $sysDrive) { $parts += 'System drive not measured' }
            elseif ($drivesMeasured -and $null -ne $sysEntry) {
                $parts += ((Format-SwByteSize ([long](Get-SwOptimizeValue $sysEntry 'FreeBytes'))) + ' free on ' + $sysDrive + ' (of ' + (Format-SwByteSize ([long](Get-SwOptimizeValue $sysEntry 'SizeBytes'))) + ')')
            }
            else { $parts += ($sysDrive + ' not measured') }

            $uptime = Get-SwOptimizeValue $health 'Uptime'
            if ((Get-SwOptimizeValue $uptime 'Measured') -eq $true) {
                $parts += ('Uptime ' + ([double](Get-SwOptimizeValue $uptime 'UptimeDays')).ToString('0.0', [System.Globalization.CultureInfo]::InvariantCulture) + ' days')
            }
            else { $parts += 'Uptime not measured' }

            Write-Host ($gray + ($parts -join '  |  ') + $reset)
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch {
            Write-SwError ('The status line failed: ' + (ConvertTo-SwOptimizeText $_.Exception.Message))
            $result = 1
        }

        # The summary and the findings are built from what the sections found out.
        $driveLabel = 'system drive'
        if ($null -ne $sysDrive) { $driveLabel = $sysDrive }
        $driveLine = 'Not optimized: ' + $driveLabel + ' (failed)'
        $imageLine = 'System image: not checked'
        $filesLine = 'System files: not checked'
        $imageFinal = $null
        $imageTimedOut = $false
        $restartNeeded = $false
        $addRestart = $false
        $addFilesUnrepaired = $false

        # ---- Disk health ---------------------------------------------------------------------
        $title = 'Disk health'
        try {
            $null = Start-SwSection -Title $title
            $null = Set-SwSectionActivity

            $physical = Get-SwOptimizeValue $disks 'PhysicalDisks'
            if ((Get-SwOptimizeValue $physical 'Measured') -eq $true) {
                $items = Get-SwOptimizeList $physical 'Items'
                foreach ($item in $items) {
                    $name = ConvertTo-SwOptimizeText ([string](Get-SwOptimizeValue $item 'Name'))
                    $state = [string](Get-SwOptimizeValue $item 'Health')
                    if ($state -ceq 'Healthy') { Write-SwSuccess ($name + ': Healthy') }
                    elseif ($state -ceq 'Warning') { Write-SwWarning ($name + ': Warning - Back up your data; the disk may fail') }
                    elseif ($state -ceq 'Unhealthy') { Write-SwWarning ($name + ': Unhealthy - Back up your data now') }
                    else { Write-SwInfo ($name + ': health unknown') }
                }
            }
            else {
                Write-SwInfo 'The list of disks could not be read'
                foreach ($drive in $drives) {
                    $letter = ConvertTo-SwOptimizeText ([string](Get-SwOptimizeValue $drive 'Drive'))
                    $state = [string](Get-SwOptimizeValue $drive 'Health')
                    if ($state -ceq 'Warning') { Write-SwWarning ($letter + ' Warning - Back up your data; the disk may fail') }
                    elseif ($state -ceq 'Unhealthy') { Write-SwWarning ($letter + ' Unhealthy - Back up your data now') }
                }
            }

            if ($null -eq $sysDrive) { Write-SwInfo 'System drive unknown' }
            else {
                $state = [string](Get-SwOptimizeValue $sysEntry 'Health')
                if ($state -ceq 'Healthy') { Write-SwSuccess ($sysDrive + ' Healthy') }
                elseif ($state -ceq 'Warning') { Write-SwWarning ($sysDrive + ' Warning') }
                elseif ($state -ceq 'Unhealthy') { Write-SwWarning ($sysDrive + ' Unhealthy') }
                else { Write-SwInfo ($sysDrive + ' disk health could not be read') }
            }
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch {
            Write-SwError (ConvertTo-SwOptimizeText $_.Exception.Message)
            $failed += $title
            $result = 1
        }
        finally {
            $null = Stop-SwSection
        }

        # ---- Drive optimization --------------------------------------------------------------
        $title = 'Drive optimization'
        try {
            $null = Start-SwSection -Title $title
            $null = Set-SwSectionActivity

            if (-not $isAdmin) {
                Write-SwInfo 'The optimization of the system drive needs administrator rights'
            }
            else {
                $diskState = $null
                $media = $null
                if ($null -ne $sysEntry) {
                    $diskState = [string](Get-SwOptimizeValue $sysEntry 'Health')
                    $media = [string](Get-SwOptimizeValue $sysEntry 'MediaType')
                }
                # The queries come one by one: the power state only when no earlier reason applies, and
                # the volume only when the power does not stop it either.
                $powerState = $null
                $volumeState = $null
                $decision = Get-SwOptimizeDecision -IsAdmin $true -SystemDrive $sysDrive -DiskHealth $diskState -Interactive $interactive -MediaType $media -Power $null -VolumeHealth $null
                if ($decision.Reason -ceq 'power') {
                    $powerAnswer = Get-SwPowerState
                    $powerState = [string](Get-SwOptimizeValue $powerAnswer 'State')
                    $decision = Get-SwOptimizeDecision -IsAdmin $true -SystemDrive $sysDrive -DiskHealth $diskState -Interactive $interactive -MediaType $media -Power $powerState -VolumeHealth $null
                    if ($decision.Reason -ceq 'volume') {
                        $volumeAnswer = Get-SwVolumeHealth -DriveLetter $sysDrive.Substring(0, 1)
                        $volumeState = [string](Get-SwOptimizeValue $volumeAnswer 'Health')
                        $decision = Get-SwOptimizeDecision -IsAdmin $true -SystemDrive $sysDrive -DiskHealth $diskState -Interactive $interactive -MediaType $media -Power $powerState -VolumeHealth $volumeState
                    }
                }

                if (-not $decision.Allowed) {
                    $reasonText = Get-SwOptimizeReasonText -Reason ([string]$decision.Reason) -VolumeHealth $volumeState
                    if ($decision.Reason -ceq 'system-drive') {
                        Write-SwInfo ('The system drive is not optimized - ' + $reasonText)
                        $driveLine = 'Not optimized: system drive (' + $reasonText + ')'
                    }
                    else {
                        Write-SwInfo ($sysDrive + ' is not optimized - ' + $reasonText)
                        $driveLine = 'Not optimized: ' + $sysDrive + ' (' + $reasonText + ')'
                    }
                }
                elseif ($IsDryRun) {
                    Write-SwInfo ('Would optimize ' + $sysDrive)
                    $driveLine = 'Would optimize: ' + $sysDrive
                }
                else {
                    Write-SwInfo ('Optimizing ' + $sysDrive + ' - Windows picks trim on an SSD and defragmentation on a hard disk, which can take a long time')
                    $running = @{ Path = $sysDrive; Name = 'Optimize-Volume' }
                    $null = Start-SwSpinner -Message ('Optimizing ' + $sysDrive)
                    $optimizeError = $null
                    try {
                        $null = Set-SwDryRunMode -Enabled $false
                        $null = Invoke-SwVolumeOptimize -DriveLetter $sysDrive.Substring(0, 1)
                    }
                    catch [System.Management.Automation.PipelineStoppedException] { throw }
                    catch { $optimizeError = ConvertTo-SwOptimizeText $_.Exception.Message }
                    finally {
                        $null = Set-SwDryRunMode -Enabled $true
                    }
                    $null = Stop-SwSpinner
                    if ($null -ne $optimizeError) {
                        $null = Write-SwOperation -Action 'FAILED' -Path $sysDrive -Detail ('Optimize-Volume: ' + $optimizeError)
                        $running = $null
                        Write-SwError ('Optimizing ' + $sysDrive + ' failed: ' + $optimizeError)
                        $failed += 'drive optimization'
                        $result = 1
                        $driveLine = 'Not optimized: ' + $sysDrive + ' (failed)'
                    }
                    else {
                        $null = Write-SwOperation -Action 'OPTIMIZED' -Path $sysDrive -Detail 'Optimize-Volume default action'
                        $running = $null
                        Write-SwSuccess ('Optimized ' + $sysDrive)
                        $driveLine = 'Optimized: ' + $sysDrive
                    }
                }
            }

            # The other drives: only the date that Windows reports, never analyzed or optimized.
            if ($drivesMeasured) {
                foreach ($drive in $drives) {
                    $letter = [string](Get-SwOptimizeValue $drive 'Drive')
                    if ($null -ne $sysDrive -and [string]::Equals($letter, $sysDrive, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
                    if ((Get-SwOptimizeValue $drive 'External') -eq $true) { continue }
                    $letter = ConvertTo-SwOptimizeText $letter
                    $last = Get-SwOptimizeValue $drive 'LastOptimized'
                    if (([string](Get-SwOptimizeValue $drive 'OptimizedState') -ceq 'known') -and ($last -is [datetime])) {
                        Write-SwInfo ($letter + ' last optimized ' + $last.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture))
                    }
                    else { Write-SwInfo ($letter + ' last optimization unknown') }
                }
            }
            else { Write-SwInfo 'Other drives could not be read' }
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch {
            $message = ConvertTo-SwOptimizeText $_.Exception.Message
            if ($null -ne $running) {
                if (-not $IsDryRun) { $null = Write-SwOperation -Action 'FAILED' -Path ([string]$running.Path) -Detail ([string]$running.Name + ': ' + $message) }
                $running = $null
            }
            Write-SwError $message
            $failed += 'drive optimization'
            $result = 1
        }
        finally {
            $null = Stop-SwSection
        }

        # ---- Windows Update ------------------------------------------------------------------
        $title = 'Windows Update'
        try {
            $null = Start-SwSection -Title $title
            $null = Set-SwSectionActivity

            $pending = Get-SwOptimizeValue $health 'PendingUpdates'
            if ((Get-SwOptimizeValue $pending 'Measured') -eq $true) {
                $important = [int](Get-SwOptimizeValue $pending 'Important')
                $total = [int](Get-SwOptimizeValue $pending 'Total')
                if ($important -gt 0) {
                    $noun = 'updates'
                    if ($important -eq 1) { $noun = 'update' }
                    Write-SwWarning ([string]$important + ' important ' + $noun + ' pending - Open Windows Update')
                }
                elseif ($total -gt 0) {
                    $noun = 'updates'
                    if ($total -eq 1) { $noun = 'update' }
                    Write-SwInfo ([string]$total + ' optional ' + $noun + ' pending')
                }
                else { Write-SwSuccess 'No pending updates in the local catalog' }
            }
            else { Write-SwInfo 'Pending updates could not be read' }

            $updates = Get-SwOptimizeValue $health 'Updates'
            if ((Get-SwOptimizeValue $updates 'Measured') -eq $true) {
                $installed = Get-SwOptimizeValue $updates 'LastInstalledOn'
                if ($installed -is [datetime]) {
                    $days = [int](Get-SwOptimizeValue $updates 'DaysSinceLastInstall')
                    $noun = 'days'
                    if ($days -eq 1) { $noun = 'day' }
                    Write-SwInfo ('Last update installed ' + $installed.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture) + ' (' + [string]$days + ' ' + $noun + ' ago)')
                }
                else { Write-SwInfo 'The date of the last update unknown' }
            }
            else { Write-SwInfo 'The last installed update could not be read' }
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch {
            Write-SwError (ConvertTo-SwOptimizeText $_.Exception.Message)
            $failed += $title
            $result = 1
        }
        finally {
            $null = Stop-SwSection
        }

        # ---- Restart -------------------------------------------------------------------------
        $title = 'Restart'
        try {
            $null = Start-SwSection -Title $title
            $null = Set-SwSectionActivity

            $reboot = Get-SwOptimizeValue $health 'Reboot'
            $pendingRestart = Get-SwOptimizeValue $reboot 'Pending'
            if ((Get-SwOptimizeValue $reboot 'Measured') -eq $true -and $pendingRestart -is [bool]) {
                if ($pendingRestart) { Write-SwWarning 'Restart pending - restart Windows' }
                else { Write-SwSuccess 'Windows reports no pending restart for updates' }
            }
            else { Write-SwInfo 'Restart state could not be read' }
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch {
            Write-SwError (ConvertTo-SwOptimizeText $_.Exception.Message)
            $failed += $title
            $result = 1
        }
        finally {
            $null = Stop-SwSection
        }

        # ---- Startup apps --------------------------------------------------------------------
        $title = 'Startup apps'
        try {
            $null = Start-SwSection -Title $title
            $null = Set-SwSectionActivity

            $startup = Get-SwOptimizeValue $health 'Startup'
            if ((Get-SwOptimizeValue $startup 'Measured') -eq $true) {
                $count = [int](Get-SwOptimizeValue $startup 'Count')
                $noun = 'apps'
                if ($count -eq 1) { $noun = 'app' }
                Write-SwInfo ([string]$count + ' active startup ' + $noun)

                # Sorted by the order of the sources, then by name in an ordinal order that ignores case:
                # the key is the source rank and the upper-case code units of the name as hex digits.
                $order = @('HKCU Run', 'HKLM Run', 'HKLM Run (32-bit)', 'Startup folder', 'Common Startup folder')
                $keyed = @()
                foreach ($entry in (Get-SwOptimizeList $startup 'Entries')) {
                    if ((Get-SwOptimizeValue $entry 'Active') -ne $true) { continue }
                    $rank = 9
                    $source = [string](Get-SwOptimizeValue $entry 'Source')
                    for ($i = 0; $i -lt $order.Count; $i++) {
                        if ($order[$i] -ceq $source) { $rank = $i; break }
                    }
                    $entryName = [string](Get-SwOptimizeValue $entry 'Name')
                    $key = [string]$rank
                    foreach ($unit in [char[]]$entryName.ToUpperInvariant()) { $key += ([int]$unit).ToString('x4') }
                    $keyed += [pscustomobject]@{ Key = $key; Name = $entryName }
                }
                $sorted = @($keyed | Sort-Object -Property Key)
                $shown = 0
                foreach ($entry in $sorted) {
                    if ($shown -ge 10) { break }
                    Write-SwInfo ('  ' + (ConvertTo-SwOptimizeText ([string]$entry.Name)))
                    $shown++
                }
                if ($sorted.Count -gt 10) { Write-SwInfo ('  and ' + [string]($sorted.Count - 10) + ' more') }
                if ($count -gt 0) { Write-SwInfo 'To turn entries off, open Task Manager > Startup' }

                $missing = Get-SwOptimizeList $startup 'Missing'
                if ($missing.Count -gt 0) {
                    $names = @()
                    foreach ($source in $missing) { $names += (ConvertTo-SwOptimizeText ([string]$source)) }
                    Write-SwInfo ('Not read: ' + ($names -join ', '))
                }
            }
            else { Write-SwInfo 'Startup apps could not be read' }
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch {
            Write-SwError (ConvertTo-SwOptimizeText $_.Exception.Message)
            $failed += $title
            $result = 1
        }
        finally {
            $null = Stop-SwSection
        }

        # ---- System image --------------------------------------------------------------------
        $title = 'System image'
        try {
            $null = Start-SwSection -Title $title
            $null = Set-SwSectionActivity

            if (-not $isAdmin) {
                Write-SwInfo 'The system image check needs administrator rights'
            }
            else {
                $check = Get-SwImageHealth
                $state = [string](Get-SwOptimizeValue $check 'State')
                $measured = (($state -ceq 'Healthy') -or ($state -ceq 'Repairable') -or ($state -ceq 'NonRepairable'))

                if ($measured) {
                    $imageFinal = $state
                    if ($state -ceq 'Healthy') {
                        Write-SwSuccess 'No corruption recorded in the system image'
                        $imageLine = 'System image: no corruption recorded'
                    }
                    elseif ($state -ceq 'Repairable') {
                        Write-SwWarning 'System image can be repaired'
                        $imageLine = 'System image: can be repaired'
                    }
                    else {
                        Write-SwWarning 'System image cannot be repaired by Windows'
                        $imageLine = 'System image: cannot be repaired by Windows'
                    }
                }
                elseif ((Get-SwOptimizeValue $check 'TimedOut') -eq $true) {
                    $imageTimedOut = $true
                    Write-SwWarning 'The system image check did not finish; run sw optimize again later'
                    $imageLine = 'System image: check did not finish'
                }
                else {
                    $platform = Get-SwPlatformInfo
                    $text = 'Could not check the system image'
                    if ((Get-SwOptimizeValue $platform 'Is64BitOs') -eq $true -and (Get-SwOptimizeValue $platform 'Is64BitProcess') -eq $false) {
                        $text += ' - this is a 32-bit process on 64-bit Windows, start a 64-bit PowerShell'
                    }
                    Write-SwInfo $text
                    $imageLine = 'System image: could not be checked'
                }

                if ($state -ceq 'Repairable') {
                    if (-not $interactive) {
                        Write-SwInfo 'System image repair not offered: no interactive console'
                    }
                    elseif ($IsDryRun) {
                        Write-SwInfo 'Would ask whether to repair the system image'
                    }
                    else {
                        $repairAnswer = Read-SwOptimizeAnswer -Prompt 'Repair the system image? Windows loads files from Windows Update, and this can take up to 30 minutes. [y/N]'
                        if (-not (Test-SwOptimizeTrue $repairAnswer)) {
                            Write-SwInfo 'System image not repaired'
                        }
                        else {
                            $running = @{ Path = 'System image'; Name = 'RestoreHealth' }
                            $null = Start-SwSpinner -Message 'Repairing the system image'
                            $repairError = $null
                            $repairResult = $null
                            try {
                                $null = Set-SwDryRunMode -Enabled $false
                                $repairResult = Invoke-SwImageRepair
                            }
                            catch [System.Management.Automation.PipelineStoppedException] { throw }
                            catch { $repairError = ConvertTo-SwOptimizeText $_.Exception.Message }
                            finally {
                                $null = Set-SwDryRunMode -Enabled $true
                            }
                            $null = Stop-SwSpinner

                            if ($null -ne $repairError) {
                                $null = Write-SwOperation -Action 'FAILED' -Path 'System image' -Detail ('RestoreHealth: ' + $repairError)
                                $running = $null
                                Write-SwError ('The system image repair failed: ' + $repairError)
                                $failed += 'system image repair'
                                $result = 1
                                $imageLine = 'System image: repair failed'
                            }
                            elseif (Test-SwOptimizeTrue (Get-SwOptimizeValue $repairResult 'RestartNeeded')) {
                                $null = Write-SwOperation -Action 'UNVERIFIED' -Path 'System image' -Detail 'RestoreHealth; restart Windows to finish'
                                $running = $null
                                Write-SwWarning 'Repair finished - restart Windows to finish the repair'
                                $restartNeeded = $true
                                $addRestart = $true
                                $imageLine = 'System image: restart Windows to finish the repair'
                            }
                            else {
                                $second = Get-SwImageHealth
                                $secondState = [string](Get-SwOptimizeValue $second 'State')
                                if ($secondState -ceq 'Healthy') {
                                    $null = Write-SwOperation -Action 'OPTIMIZED' -Path 'System image' -Detail 'RestoreHealth; state Healthy'
                                    $running = $null
                                    Write-SwSuccess 'System image repaired; Windows now reports it as healthy'
                                    $imageFinal = 'Healthy'
                                    $imageLine = 'System image: repaired'
                                }
                                elseif (($secondState -ceq 'Repairable') -or ($secondState -ceq 'NonRepairable')) {
                                    $null = Write-SwOperation -Action 'FAILED' -Path 'System image' -Detail ('RestoreHealth; state ' + $secondState)
                                    $running = $null
                                    Write-SwError ('The repair finished, but Windows still reports the system image as ' + $secondState)
                                    $imageFinal = $secondState
                                    $failed += 'system image repair'
                                    $result = 1
                                    $imageLine = 'System image: repair did not fix it'
                                }
                                else {
                                    $null = Write-SwOperation -Action 'UNVERIFIED' -Path 'System image' -Detail 'RestoreHealth; state could not be checked'
                                    $running = $null
                                    Write-SwWarning 'Repair finished; state could not be checked'
                                    $imageLine = 'System image: repair finished, state could not be checked'
                                }
                            }
                        }
                    }
                }
            }
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch {
            $message = ConvertTo-SwOptimizeText $_.Exception.Message
            if ($null -ne $running) {
                if (-not $IsDryRun) { $null = Write-SwOperation -Action 'FAILED' -Path ([string]$running.Path) -Detail ([string]$running.Name + ': ' + $message) }
                $running = $null
            }
            Write-SwError $message
            $failed += $title
            $result = 1
        }
        finally {
            $null = Stop-SwSection
        }

        # ---- System files --------------------------------------------------------------------
        $title = 'System files'
        try {
            $null = Start-SwSection -Title $title
            $null = Set-SwSectionActivity

            if (-not $isAdmin) {
                Write-SwInfo 'System File Checker needs administrator rights'
            }
            else {
                $imageDamaged = (($imageFinal -ceq 'Repairable') -or ($imageFinal -ceq 'NonRepairable'))
                $skipReason = $null
                if ($imageTimedOut) { $skipReason = 'the system image check did not finish' }
                elseif ($restartNeeded) { $skipReason = 'restart Windows to finish the repair of the system image first' }

                if ($null -ne $skipReason) {
                    Write-SwInfo ('System File Checker not offered: ' + $skipReason)
                    $filesLine = 'System files: not offered'
                }
                elseif (-not $interactive) {
                    Write-SwInfo 'System File Checker not offered: no interactive console'
                    $filesLine = 'System files: not offered'
                }
                elseif ($IsDryRun) {
                    Write-SwInfo 'Would offer System File Checker'
                    $filesLine = 'System files: would be offered'
                }
                else {
                    if ($imageDamaged) {
                        Write-SwInfo 'The system image is damaged, so System File Checker usually cannot repair files until the image is repaired'
                    }
                    $sfcAnswer = Read-SwOptimizeAnswer -Prompt 'Run System File Checker? It checks the protected system files and takes a few minutes. [y/N]'
                    if (-not (Test-SwOptimizeTrue $sfcAnswer)) {
                        Write-SwInfo 'System File Checker not run'
                        $filesLine = 'System files: not run'
                    }
                    else {
                        $running = @{ Path = 'System files'; Name = 'sfc /scannow' }
                        $null = Start-SwSpinner -Message 'Running System File Checker'
                        $sfcError = $null
                        $sfcResult = $null
                        try {
                            $null = Set-SwDryRunMode -Enabled $false
                            $sfcResult = Invoke-SwSystemFileCheck
                        }
                        catch [System.Management.Automation.PipelineStoppedException] { throw }
                        catch { $sfcError = ConvertTo-SwOptimizeText $_.Exception.Message }
                        finally {
                            $null = Set-SwDryRunMode -Enabled $true
                        }
                        $null = Stop-SwSpinner

                        if ($null -ne $sfcError) {
                            $null = Write-SwOperation -Action 'FAILED' -Path 'System files' -Detail ('sfc /scannow: ' + $sfcError)
                            $running = $null
                            Write-SwError ('System File Checker could not be run: ' + $sfcError)
                            $failed += 'system files'
                            $result = 1
                            $filesLine = 'System files: could not be run'
                        }
                        elseif ((Get-SwOptimizeValue $sfcResult 'Started') -ne $true) {
                            $running = $null
                            $reason = ConvertTo-SwOptimizeText ([string](Get-SwOptimizeValue $sfcResult 'Reason'))
                            Write-SwWarning ('System File Checker was not started: ' + $reason + '. You can run sfc /scannow yourself.')
                            $filesLine = 'System files: not started'
                        }
                        else {
                            $codeValue = Get-SwOptimizeValue $sfcResult 'ExitCode'
                            $code = -1
                            if ($codeValue -is [int]) { $code = [int]$codeValue }
                            $verdict = Get-SwSfcVerdict -ExitCode $code -Text ([string](Get-SwOptimizeValue $sfcResult 'Text'))

                            if ($verdict -ceq 'failedcode') {
                                $null = Write-SwOperation -Action 'FAILED' -Path 'System files' -Detail ('sfc /scannow exit code ' + [string]$code)
                                $running = $null
                                Write-SwError ('System File Checker ended with exit code ' + [string]$code + '; see ' + (Get-SwOptimizeCbsPath) + ' for details')
                                $failed += 'system files'
                                $result = 1
                                $filesLine = 'System files: failed with exit code ' + [string]$code
                            }
                            elseif ($verdict -ceq 'notperformed') {
                                $null = Write-SwOperation -Action 'FAILED' -Path 'System files' -Detail 'sfc /scannow exit code 0: could not perform the requested operation'
                                $running = $null
                                Write-SwError 'System File Checker could not perform the requested operation'
                                $failed += 'system files'
                                $result = 1
                                $filesLine = 'System files: could not perform the requested operation'
                            }
                            elseif ($verdict -ceq 'clean') {
                                $null = Write-SwOperation -Action 'OPTIMIZED' -Path 'System files' -Detail 'sfc /scannow exit code 0: no integrity violations'
                                $running = $null
                                Write-SwSuccess 'System File Checker found no integrity violations'
                                $filesLine = 'System files: no integrity violations'
                            }
                            elseif ($verdict -ceq 'repaired') {
                                $null = Write-SwOperation -Action 'OPTIMIZED' -Path 'System files' -Detail 'sfc /scannow exit code 0: repaired corrupt files'
                                $running = $null
                                Write-SwSuccess 'System File Checker found corrupt files and repaired them'
                                $filesLine = 'System files: corrupt files repaired'
                            }
                            elseif ($verdict -ceq 'unrepaired') {
                                $null = Write-SwOperation -Action 'FAILED' -Path 'System files' -Detail 'sfc /scannow exit code 0: found corrupt files it could not repair'
                                $running = $null
                                Write-SwWarning 'System File Checker found corrupt files it could not repair'
                                $addFilesUnrepaired = $true
                                $filesLine = 'System files: corrupt files not repaired'
                            }
                            else {
                                $null = Write-SwOperation -Action 'UNVERIFIED' -Path 'System files' -Detail 'sfc /scannow exit code 0: result not recognized, see CBS.log'
                                $running = $null
                                Write-SwWarning ('The result of System File Checker was not recognized; see ' + (Get-SwOptimizeCbsPath) + ' for details')
                                $filesLine = 'System files: result not recognized, see CBS.log'
                            }
                        }
                    }
                }
            }
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch {
            $message = ConvertTo-SwOptimizeText $_.Exception.Message
            if ($null -ne $running) {
                if (-not $IsDryRun) { $null = Write-SwOperation -Action 'FAILED' -Path ([string]$running.Path) -Detail ([string]$running.Name + ': ' + $message) }
                $running = $null
            }
            Write-SwError $message
            $failed += $title
            $result = 1
        }
        finally {
            $null = Stop-SwSection
        }

        # ---- summary -------------------------------------------------------------------------
        $problems = @()
        $known = @()
        foreach ($finding in (Get-SwOptimizeList $health 'Findings')) {
            $problems += [pscustomobject]@{ Id = [string](Get-SwOptimizeValue $finding 'Id'); Text = [string](Get-SwOptimizeValue $finding 'Text'); Hint = [string](Get-SwOptimizeValue $finding 'Hint') }
            $known += [string](Get-SwOptimizeValue $finding 'Id')
        }
        $added = @()
        if ($imageFinal -ceq 'Repairable') { $added += [pscustomobject]@{ Id = 'ImageRepairable'; Text = 'System image can be repaired'; Hint = 'Run sw optimize in an interactive console and answer y' } }
        if ($imageFinal -ceq 'NonRepairable') { $added += [pscustomobject]@{ Id = 'ImageNonRepairable'; Text = 'System image cannot be repaired by Windows'; Hint = 'Reset or reinstall Windows' } }
        if ($addFilesUnrepaired) { $added += [pscustomobject]@{ Id = 'FilesUnrepaired'; Text = 'System File Checker found corrupt files it could not repair'; Hint = 'Repair the system image, then run System File Checker again' } }
        if ($addRestart) { $added += [pscustomobject]@{ Id = 'RestartPending'; Text = 'Restart pending'; Hint = 'Restart Windows' } }
        foreach ($finding in $added) {
            if ($known -cnotcontains $finding.Id) {
                $problems += $finding
                $known += $finding.Id
            }
        }

        $details = @()
        if ($isAdmin) {
            $details += $driveLine
            $details += $imageLine
            $details += $filesLine
        }
        else { $details += 'Skipped (admin): drive optimization, system image, system files' }
        $details += ('Problems found: ' + [string]$problems.Count)
        foreach ($finding in $problems) { $details += (ConvertTo-SwOptimizeText ($finding.Text + ' - ' + $finding.Hint)) }
        if ($failed.Count -gt 0) { $details += ('Failed: ' + ($failed -join ', ')) }

        $heading = 'Optimization complete'
        if ($IsDryRun) { $heading = 'Dry run complete - no changes made' }
        try {
            $null = Show-SwResultFrame -Heading $heading -Details ([string[]]$details)
        }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch {
            Write-SwError ('The summary failed: ' + (ConvertTo-SwOptimizeText $_.Exception.Message))
            $result = 1
        }
    }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch {
        Write-SwError ('The run failed: ' + (ConvertTo-SwOptimizeText $_.Exception.Message))
        $result = 1
    }
    finally {
        # A stop while an action ran: the state goes back to on, the action is logged as interrupted
        # (only in a real run), and the spinner stops. Each step is guarded on its own, and a stop
        # during the cleanup still runs through.
        if ($null -ne $running) {
            try { $null = Set-SwDryRunMode -Enabled $true }
            catch [System.Management.Automation.PipelineStoppedException] { throw }
            catch { $null = $_ }
            if (-not $IsDryRun) {
                try { $null = Write-SwOperation -Action 'FAILED' -Path ([string]$running.Path) -Detail ([string]$running.Name + ': interrupted') }
                catch [System.Management.Automation.PipelineStoppedException] { throw }
                catch { $null = $_ }
            }
            try { $null = Stop-SwSpinner }
            catch [System.Management.Automation.PipelineStoppedException] { throw }
            catch { $null = $_ }
        }
    }
    return [int]$result
}

# ============================================================================
# Options
# ============================================================================

function Invoke-SwOptimizeMain {
    <#
    .SYNOPSIS
        Works through the options in a fixed order and gives the exit code as one [int].
    .DESCRIPTION
        Debug mode first, then the help (nothing else happens), otherwise the run. SWEEPR_DRY_RUN decides
        the mode too: every value but empty and 0 means a preview. An unexpected error is reported and
        gives 1; a stop (Ctrl+C) is not caught.
    #>
    param(
        [bool]$DryRun = $false,
        [bool]$DebugMode = $false,
        [bool]$ShowHelp = $false
    )

    $ErrorActionPreference = 'Stop'
    try {
        if ($DebugMode) { $null = Enable-SwDebugMode }
        if ($ShowHelp) {
            $null = Show-SwOptimizeHelp
            return 0
        }

        $preview = $DryRun
        if (-not $preview) {
            $setting = $env:SWEEPR_DRY_RUN
            if ($null -ne $setting) {
                $setting = $setting.Trim()
                if ($setting.Length -gt 0 -and $setting -ne '0') { $preview = $true }
            }
        }
        $value = '0'
        if ($preview) { $value = '1' }
        $env:SWEEPR_DRY_RUN = $value

        $answer = @(Start-SwOptimizeRun -IsDryRun $preview)
        if ($answer.Count -eq 0) { return 0 }
        return [int]$answer[$answer.Count - 1]
    }
    catch [System.Management.Automation.PipelineStoppedException] { throw }
    catch {
        Write-SwError ('sw optimize failed: ' + (ConvertTo-SwOptimizeText $_.Exception.Message))
        return 1
    }
}

# ============================================================================
# Start
# ============================================================================

$script:SwOptimizeDotSourced = ($MyInvocation.InvocationName -eq '.')

if (-not $script:SwOptimizeDotSourced) {
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
}

# The installation folder is checked before the first module is loaded: under Windows PowerShell 5.1 a
# folder name with [ ] * ? could make the load take the files of another folder.
try {
    $script:SwOptimizeRoot = [regex]::Replace($PSScriptRoot, '[\\/][^\\/]*\z', '')
    $script:SwOptimizeProblem = Get-SwOptimizePathCollision -Path $script:SwOptimizeRoot
    if ($null -ne $script:SwOptimizeProblem) { throw $script:SwOptimizeProblem }
    . ([System.IO.Path]::Combine($script:SwOptimizeRoot, 'lib', 'core', 'base.ps1'))
    . ([System.IO.Path]::Combine($script:SwOptimizeRoot, 'lib', 'core', 'log.ps1'))
    . ([System.IO.Path]::Combine($script:SwOptimizeRoot, 'lib', 'core', 'ui.ps1'))
    . ([System.IO.Path]::Combine($script:SwOptimizeRoot, 'lib', 'core', 'file_ops.ps1'))
    . ([System.IO.Path]::Combine($script:SwOptimizeRoot, 'lib', 'core', 'health.ps1'))
}
catch [System.Management.Automation.PipelineStoppedException] { throw }
catch {
    if ($script:SwOptimizeDotSourced) { throw }
    # The writers of the log module may not be loaded, so the message goes straight to the error output,
    # as one line: every control character, line breaks and tabs included, becomes a space.
    [Console]::Error.WriteLine([regex]::Replace('Sweepr cannot start: ' + $_.Exception.Message, '[\x00-\x1F\x7F-\x9F]', ' '))
    exit 1
}

if (-not $script:SwOptimizeDotSourced) {
    try {
        $script:SwOptimizeExit = Invoke-SwOptimizeMain -DryRun $DryRun.IsPresent -DebugMode $DebugMode.IsPresent -ShowHelp $ShowHelp.IsPresent
    }
    finally {
        try { $null = Stop-SwSpinner }
        catch [System.Management.Automation.PipelineStoppedException] { throw }
        catch { $null = $_ }
    }
    if ($script:SwOptimizeExit -ne 0) { exit $script:SwOptimizeExit }
}
