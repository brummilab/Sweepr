# Sweepr - uninstall removal: the command for a program, its start, the wait for it and for the processes
# it leaves running, the proof that the program is gone, store packages and the operations log
#
# Sweepr starts the uninstaller of a program or removes a store package. It deletes and moves nothing
# itself and ends no process. A program counts as removed only when its registration (or its package) is
# gone after the uninstaller has verifiably ended.
#
# Loaded by dot-sourcing, by bin\uninstall.ps1. Loading writes nothing, reads nothing and creates nothing.
#
# Script variables that callers read or replace (every function reads them at each call):
# SwUninstallSettleSeconds and SwUninstallTimeoutMilliseconds.

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. ([System.IO.Path]::Combine($PSScriptRoot, 'inventory.ps1'))
. ([System.IO.Path]::Combine($PSScriptRoot, '..', 'core', 'file_ops.ps1'))

$script:SwUninstallSettleSeconds = 10
$script:SwUninstallTimeoutMilliseconds = 1800000
# The Store removals started since loading; one that does not return keeps the process alive.
$script:SwUninstallStoreRemovals = @()

# ============================================================================
# Ctrl+C
# ============================================================================

function Set-SwUninstallCtrlCInput {
    # Ctrl+C as a key press instead of an abort of the script, so that the result of a running removal is
    # still reported. Without a console this does nothing. Never throws.
    param([bool]$Enabled)

    try { [System.Console]::TreatControlCAsInput = $Enabled }
    catch { $null = $_ }
}

function Test-SwUninstallCtrlCPressed {
    # True when Ctrl+C waits in the input; every waiting key is read and dropped. Never throws.
    try {
        $pressed = $false
        $count = 0
        while ($count -lt 1000 -and [System.Console]::KeyAvailable) {
            $key = [System.Console]::ReadKey($true)
            $count++
            if ($key.Key -eq [System.ConsoleKey]::C -and (($key.Modifiers -band [System.ConsoleModifiers]::Control) -ne 0)) { $pressed = $true }
        }
        return [bool]$pressed
    }
    catch { return $false }
}

# ============================================================================
# The command
# ============================================================================

function Test-SwUninstallSwitch {
    # Whether the arguments hold a switch that matches Pattern as a whole word, without regard to case.
    param([string]$Arguments, [string]$Pattern)

    return ($Arguments -match ('(^|\s)(' + $Pattern + ')(?=\s|$)'))
}

function Test-SwUninstallNsisFile {
    # NSIS uninstallers carry this word in their first MiB. A file that cannot be read is not one.
    param([string]$Path)

    try {
        $buffer = New-Object byte[] 1048576
        $length = 0
        $stream = [System.IO.File]::OpenRead($Path)
        try {
            while ($length -lt $buffer.Length) {
                $read = $stream.Read($buffer, $length, $buffer.Length - $length)
                if ($read -le 0) { break }
                $length += $read
            }
        }
        finally { $stream.Dispose() }
        return ([System.Text.Encoding]::ASCII.GetString($buffer, 0, $length).IndexOf('Nullsoft', [System.StringComparison]::Ordinal) -ge 0)
    }
    catch {
        Write-SwDebug ('the uninstaller cannot be read: ' + $_.Exception.Message)
        return $false
    }
}

function New-SwUninstallLaunch {
    param([string]$FilePath, [string]$Arguments, [string]$Kind)

    return [pscustomobject]@{
        FilePath  = $FilePath
        Arguments = $Arguments
        Kind      = $Kind
        # An address in the arguments hands the removal to a program that is not a child of this one.
        HandsOff  = [bool]($Arguments -match '[A-Za-z][A-Za-z0-9+.-]+://')
    }
}

function Get-SwUninstallMsiCode {
    # The product code when the entry is a plain Windows Installer removal, otherwise $null.
    param($Program)

    $guid = '\{[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\}'
    if (-not $Program.UninstallString) {
        if ($Program.WindowsInstaller -and $Program.KeyName -match ('^' + $guid + '$')) { return $Program.KeyName.ToUpperInvariant() }
        return $null
    }
    # A machine entry is read as written: a variable of the process must not pick the product to remove.
    $command = $Program.UninstallString
    if ([string]$Program.RegistryKey -notlike 'HKEY_LOCAL_MACHINE\*') { $command = [System.Environment]::ExpandEnvironmentVariables($command) }
    $command = $command.Trim()
    if ($command -notmatch '^(?:"(?:[^"]*[\\/])?msiexec(?:\.exe)?"|(?:[^\s"]*[\\/])?msiexec(?:\.exe)?)(?=\s|/|$)(.*)$') { return $null }
    # Anything beyond these switches (REMOVE=, a patch, a log) means something else than removing the product.
    $switch = '[/-](?:quiet|passive|q|qn|qb!?|qr|qf|norestart|promptrestart|forcerestart)|REBOOT=(?:ReallySuppress|Suppress)'
    if ($Matches[1] -notmatch ('^\s*[/-][IX]\s*(' + $guid + ')(?:\s+(?:' + $switch + '))*\s*$')) { return $null }
    return $Matches[1].ToUpperInvariant()
}

function Get-SwUninstallLaunch {
    <#
    .SYNOPSIS
        The one command that removes a registry program, or $null when there is none that can be started.
    #>
    param($Program)

    if ($Program.Source -ne 'Registry') { return $null }

    $code = Get-SwUninstallMsiCode -Program $Program
    if ($code) {
        $msiexec = [System.IO.Path]::Combine((Get-SwUninstallSystemFolder), 'msiexec.exe')
        if (-not [System.IO.File]::Exists($msiexec)) { return $null }
        return (New-SwUninstallLaunch -FilePath $msiexec -Arguments ('/x ' + $code + ' /passive /norestart REBOOT=ReallySuppress') -Kind 'msi')
    }

    $machine = [string]$Program.RegistryKey -like 'HKEY_LOCAL_MACHINE\*'
    $quiet = Split-SwUninstallCommand -Command $Program.QuietUninstallString -Machine:$machine
    $registered = Split-SwUninstallCommand -Command $Program.UninstallString -Machine:$machine
    # The quiet command of this one version is known to remove nothing.
    if ($quiet -and $registered -and $Program.Name -ceq 'Proton Pass' -and $Program.Publisher -ceq 'Proton AG' -and $Program.Version -ceq '1.37.0' -and
        [System.IO.Path]::GetFileName($quiet.FilePath) -eq 'Update.exe' -and $quiet.Arguments -ceq '--uninstall -s' -and
        $registered.FilePath -eq $quiet.FilePath -and $registered.Arguments -ceq '--uninstall') {
        return (New-SwUninstallLaunch -FilePath $registered.FilePath -Arguments $registered.Arguments -Kind 'registered')
    }

    $command = $registered
    $kind = 'registered'
    if ($quiet) {
        $command = $quiet
        $kind = 'quiet'
    }
    if (-not $command) { return $null }
    $file = $command.FilePath
    $arguments = $command.Arguments
    $leaf = [System.IO.Path]::GetFileName($file)

    if ($leaf -match '^unins\d{3}\.exe$' -and [System.IO.File]::Exists($file.Substring(0, $file.Length - 4) + '.dat')) {
        $wanted = @('/NORESTART')
        if ($kind -eq 'registered') {
            $kind = 'inno'
            if (-not (Test-SwUninstallSwitch -Arguments $arguments -Pattern '/SILENT|/VERYSILENT')) {
                $wanted = @('/SILENT', '/SUPPRESSMSGBOXES', '/NORESTART')
            }
        }
        foreach ($item in $wanted) {
            if (-not (Test-SwUninstallSwitch -Arguments $arguments -Pattern $item)) { $arguments = ($arguments + ' ' + $item).Trim() }
        }
    }
    elseif ($leaf -eq 'msiexec.exe') {
        if ($kind -eq 'registered' -and (Test-SwUninstallSwitch -Arguments $arguments -Pattern '[/-](quiet|passive|qn|qb)')) { $kind = 'msi' }
        if (-not (Test-SwUninstallSwitch -Arguments $arguments -Pattern '[/-]norestart')) { $arguments = ($arguments + ' /norestart').Trim() }
    }
    elseif ($kind -eq 'registered' -and $leaf -like '*.exe' -and (Test-SwUninstallNsisFile -Path $file)) {
        # The silent Steam uninstaller would skip the warning about the game library.
        $steam = $Program.Name -ceq 'Steam' -and [System.IO.File]::Exists([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($file), 'steam.exe'))
        if ($arguments -cmatch '(^|\s)/S(?=\s|$)') { $kind = 'nsis' }
        elseif (-not $steam -and -not (Test-SwUninstallSwitch -Arguments $arguments -Pattern '[/-](quiet|passive|silent|q|s)')) {
            $kind = 'nsis'
            # _?= takes the rest of the line, so it has to stay last.
            $last = $arguments.IndexOf('_?=', [System.StringComparison]::Ordinal)
            if ($last -lt 0) { $arguments = ($arguments + ' /S').Trim() }
            else { $arguments = ($arguments.Substring(0, $last).TrimEnd() + ' /S ' + $arguments.Substring($last)).Trim() }
        }
    }
    return (New-SwUninstallLaunch -FilePath $file -Arguments $arguments -Kind $kind)
}

# ============================================================================
# Start and wait
# ============================================================================

function Start-SwUninstallNativeProcess {
    <#
    .SYNOPSIS
        Starts one program the way the shell does, so that Windows asks for elevation when it needs it.
    #>
    param([string]$FilePath, [string]$Arguments, [string]$WorkingDirectory)

    if (Test-SwDryRunMode) { throw 'dry run: no program is started' }
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $FilePath
    $info.Arguments = $Arguments
    $info.UseShellExecute = $true
    $info.WorkingDirectory = $WorkingDirectory
    return [System.Diagnostics.Process]::Start($info)
}

function Invoke-SwUninstallOnWait {
    # Hands the waiting time and the names to the caller. What the caller does there never ends the wait.
    param([scriptblock]$OnWait, [timespan]$Elapsed, [string[]]$Names)

    if ($null -eq $OnWait) { return }
    try { $null = & $OnWait $Elapsed $Names }
    catch { Write-SwDebug ('the waiting display failed: ' + $_.Exception.Message) }
}

function New-SwUninstallOutcome {
    param([string]$Outcome, $ExitCode = $null, $ErrorCode = $null, $Message = $null)

    return [pscustomobject]@{ Outcome = $Outcome; ExitCode = $ExitCode; ErrorCode = $ErrorCode; Message = $Message }
}

function Update-SwUninstallDescendants {
    # Adds the new descendants in a process table to Tracked and notes which ones have ended. Tracked maps
    # "id|creation time" to Id, Name, Running and Ended. $false when a possible child cannot be judged.
    param([object[]]$Rows, [hashtable]$Tracked, [int]$RootId, $RootEnded, [datetime]$Started)

    $seen = [datetime]::Now
    $present = @{}
    foreach ($row in $Rows) {
        if ($null -ne $row.CreationDate) { $present[[string]$row.ProcessId + '|' + $row.CreationDate.Ticks] = $true }
    }
    foreach ($key in @($Tracked.Keys)) {
        $item = $Tracked[$key]
        $item.Running = $present.ContainsKey($key)
        if (-not $item.Running -and $null -eq $item.Ended) { $item.Ended = $seen }
    }

    do {
        $added = $false
        # Process id to the times at which its bearers were seen to have ended; $null while one runs.
        $parents = @{ $RootId = @(, $RootEnded) }
        foreach ($item in $Tracked.Values) {
            if ($parents.ContainsKey($item.Id)) { $parents[$item.Id] += , $item.Ended }
            else { $parents[$item.Id] = @(, $item.Ended) }
        }
        foreach ($row in $Rows) {
            if (-not $parents.ContainsKey([int]$row.ParentProcessId)) { continue }
            if ($null -eq $row.CreationDate) { return $false }
            $key = [string]$row.ProcessId + '|' + $row.CreationDate.Ticks
            if ($Tracked.ContainsKey($key) -or $row.CreationDate -lt $Started.AddSeconds(-1)) { continue }
            # A process made after its parent ended belongs to another one that got the same number.
            foreach ($ended in $parents[[int]$row.ParentProcessId]) {
                if ($null -eq $ended -or $row.CreationDate -le $ended) {
                    $Tracked[$key] = [pscustomobject]@{ Id = [int]$row.ProcessId; Name = [string]$row.Name; Running = $true; Ended = $null }
                    $added = $true
                    break
                }
            }
        }
    } while ($added)
    return $true
}

function Invoke-SwUninstallProcess {
    <#
    .SYNOPSIS
        Starts one program and waits until it and every process it started have ended, at most until the
        time limit or Ctrl+C. Nothing is ever stopped.
    #>
    param(
        [string]$FilePath,
        [string]$Arguments,
        [switch]$NoWait,
        [ValidateRange(1, 1800000)][int]$TimeoutMilliseconds = 1800000,
        [scriptblock]$OnWait
    )

    if (Test-SwDryRunMode) { throw 'dry run: no program is started' }
    $folder = Get-SwUninstallSystemFolder
    $started = [datetime]::Now
    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    try { $process = Start-SwUninstallNativeProcess -FilePath $FilePath -Arguments $Arguments -WorkingDirectory $folder }
    catch {
        $failure = $_.Exception
        while ($null -ne $failure -and $failure -isnot [System.ComponentModel.Win32Exception]) { $failure = $failure.InnerException }
        # Only these errors say for certain that nothing was started.
        if ($null -ne $failure -and $failure.NativeErrorCode -in 2, 3, 5, 193, 216, 225, 1223, 1260) {
            return (New-SwUninstallOutcome -Outcome 'NotStarted' -ErrorCode $failure.NativeErrorCode -Message $failure.Message)
        }
        return (New-SwUninstallOutcome -Outcome 'Unproven' -Message $_.Exception.Message)
    }
    if ($null -eq $process -or $NoWait) { return (New-SwUninstallOutcome -Outcome 'Unproven') }

    try {
        $rootId = [int]$process.Id
        $rootEnded = $null
        $tracked = @{}
        $scanned = $null
        $called = [double]0
        while ($true) {
            $scan = $null -eq $scanned -or $timer.Elapsed.TotalSeconds - $scanned -ge 1
            if ($null -eq $rootEnded -and $process.HasExited) {
                $rootEnded = [datetime]::Now
                $scan = $true
            }
            if ($scan) {
                $table = Get-SwUninstallProcessTable
                if ($null -eq $table) { return (New-SwUninstallOutcome -Outcome 'Unproven') }
                if (-not (Update-SwUninstallDescendants -Rows @($table) -Tracked $tracked -RootId $rootId -RootEnded $rootEnded -Started $started)) {
                    return (New-SwUninstallOutcome -Outcome 'Unproven')
                }
                $scanned = $timer.Elapsed.TotalSeconds
            }
            $running = @($tracked.Values | Where-Object { $_.Running })
            if ($null -ne $rootEnded -and $running.Count -eq 0) { break }
            if (Test-SwUninstallCtrlCPressed) { return (New-SwUninstallOutcome -Outcome 'Cancelled') }
            if ($timer.Elapsed.TotalMilliseconds -ge $TimeoutMilliseconds) { return (New-SwUninstallOutcome -Outcome 'TimedOut') }
            if ($timer.Elapsed.TotalSeconds - $called -ge 1) {
                $called = $timer.Elapsed.TotalSeconds
                $names = @()
                if ($null -ne $rootEnded) { $names = @($running | ForEach-Object { $_.Name }) }
                Invoke-SwUninstallOnWait -OnWait $OnWait -Elapsed $timer.Elapsed -Names $names
            }
            Start-Sleep -Milliseconds 200
        }
        $exitCode = $null
        try { if ($null -ne $process.ExitCode) { $exitCode = [int]$process.ExitCode } }
        catch { Write-SwDebug ('the exit code cannot be read: ' + $_.Exception.Message) }
        return (New-SwUninstallOutcome -Outcome 'Completed' -ExitCode $exitCode)
    }
    catch {
        Write-SwDebug ('the wait failed: ' + $_.Exception.Message)
        return (New-SwUninstallOutcome -Outcome 'Unproven' -Message $_.Exception.Message)
    }
}

# ============================================================================
# Store packages
# ============================================================================

function Start-SwUninstallStoreRemoval {
    <#
    .SYNOPSIS
        Starts the removal of a package in its own runspace, so that the caller can stop waiting for it.
    .DESCRIPTION
        IsCompleted tells whether it has ended, Error holds the message of a failed removal. The runspace
        is closed only after it has ended: closing a busy one can block for minutes.
    #>
    param([string]$PackageFullName)

    if (Test-SwDryRunMode) { throw 'dry run: no package is removed' }
    $shell = [powershell]::Create()
    $null = $shell.AddCommand('Remove-AppxPackage').AddParameter('Package', $PackageFullName).AddParameter('ErrorAction', 'Stop')
    $removal = [pscustomobject]@{ Shell = $shell; Handle = $shell.BeginInvoke(); Ended = $false; Message = $null }
    $removal | Add-Member -MemberType ScriptProperty -Name IsCompleted -Value { [bool]$this.Handle.IsCompleted }
    $removal | Add-Member -MemberType ScriptProperty -Name Error -Value {
        if (-not $this.Ended -and $this.Handle.IsCompleted) {
            $this.Ended = $true
            try {
                $null = $this.Shell.EndInvoke($this.Handle)
                if ($this.Shell.Streams.Error.Count -gt 0) { $this.Message = [string]$this.Shell.Streams.Error[0] }
            }
            catch {
                $failure = $_.Exception
                while ($null -ne $failure.InnerException) { $failure = $failure.InnerException }
                $this.Message = [string]$failure.Message
            }
            $this.Shell.Dispose()
        }
        $this.Message
    }
    return $removal
}

function Test-SwUninstallStoreRemovalPending {
    # True while a Store removal that was started here has not ended.
    return (@($script:SwUninstallStoreRemovals | Where-Object { -not $_.IsCompleted }).Count -gt 0)
}

function Remove-SwUninstallStorePackage {
    <#
    .SYNOPSIS
        Removes one package of the current user and reads the packages again to see what came of it.
    #>
    param([string]$PackageFullName, [string]$Name, [scriptblock]$OnWait)

    $eligibility = Test-SwUninstallStoreEligibility -PackageFullName $PackageFullName
    if ($eligibility -eq 'Gone') { return [pscustomobject]@{ Status = 'AlreadyRemoved'; Message = $null } }
    if ($eligibility -ne 'Eligible') { return [pscustomobject]@{ Status = 'Ineligible'; Message = $null } }
    if (Test-SwDryRunMode) { return [pscustomobject]@{ Status = 'Preview'; Message = $null } }

    Write-SwOperation -Action 'STARTED' -Path (ConvertTo-SwUninstallText -Text $Name) -Detail (ConvertTo-SwUninstallText -Text ('uninstall started; package ' + $PackageFullName))
    try {
        $removal = Start-SwUninstallStoreRemoval -PackageFullName $PackageFullName
        $script:SwUninstallStoreRemovals += $removal
    }
    catch { return [pscustomobject]@{ Status = 'Failed'; Message = $_.Exception.Message } }

    try {
        $timer = [System.Diagnostics.Stopwatch]::StartNew()
        $called = [double]0
        while (-not $removal.IsCompleted) {
            if (Test-SwUninstallCtrlCPressed) { return [pscustomobject]@{ Status = 'Cancelled'; Message = $null } }
            if ($timer.Elapsed.TotalMilliseconds -ge $script:SwUninstallTimeoutMilliseconds) { return [pscustomobject]@{ Status = 'TimedOut'; Message = $null } }
            if ($timer.Elapsed.TotalSeconds - $called -ge 1) {
                $called = $timer.Elapsed.TotalSeconds
                Invoke-SwUninstallOnWait -OnWait $OnWait -Elapsed $timer.Elapsed -Names @()
            }
            Start-Sleep -Milliseconds 200
        }
        $failure = $removal.Error
        $store = Get-SwUninstallStorePackages
        if (-not $store.Complete) { return [pscustomobject]@{ Status = 'Unknown'; Message = $failure } }
        $left = @($store.Packages | Where-Object { $_.PackageFullName -eq $PackageFullName })
        if ($left.Count -eq 0) { return [pscustomobject]@{ Status = 'Removed'; Message = $null } }
        if ($failure) { return [pscustomobject]@{ Status = 'Failed'; Message = $failure } }
        return [pscustomobject]@{ Status = 'StillInstalled'; Message = $null }
    }
    catch {
        Write-SwDebug ('the removal of the package cannot be followed: ' + $_.Exception.Message)
        return [pscustomobject]@{ Status = 'Unknown'; Message = $_.Exception.Message }
    }
}

# ============================================================================
# One program
# ============================================================================

function New-SwUninstallResult {
    param([string]$Result, $Detail = $null, $ExitCode = $null, [string]$StopReason, $Launch = $null)

    $reason = $null
    if ($StopReason) { $reason = $StopReason }
    # A run does not go on after an end that is not known.
    if ($Result -in 'TimedOut', 'Cancelled', 'Unproven') { $reason = $Result }
    return [pscustomobject]@{
        Result        = $Result
        Detail        = $Detail
        ExitCode      = $ExitCode
        RestartNeeded = [bool]($ExitCode -eq 3010 -or $ExitCode -eq 1641)
        StopReason    = $reason
        Launch        = $Launch
    }
}

function Get-SwUninstallEndText {
    # The result text of an end that could not be awaited.
    param([string]$Result)

    if ($Result -eq 'TimedOut') { return 'timed out after 30 minutes, uninstaller still running' }
    if ($Result -eq 'Cancelled') { return 'stopped by Ctrl+C, uninstaller still running' }
    return 'end of removal not confirmed'
}

function Write-SwUninstallResultLine {
    # The one result line of a program. Command is the started command, otherwise the registered one is named.
    param($Program, $Result, $Command)

    $action = 'FAILED'
    if ($Result.Result -eq 'Removed') { $action = 'UNINSTALLED' }
    elseif ($Result.Result -in 'AlreadyRemoved', 'Skipped') { $action = 'SKIPPED' }
    $parts = @([string]$Result.Detail)
    if ($Program.InstallLocation) { $parts += 'location ' + $Program.InstallLocation }
    if ($Program.RegistryKey) { $parts += 'key ' + $Program.RegistryKey }
    if ($Program.PackageFullName) { $parts += 'package ' + $Program.PackageFullName }
    if ($Command) { $parts += ('command ' + $Command.FilePath + ' ' + $Command.Arguments).TrimEnd() }
    elseif ($Program.UninstallString) { $parts += 'registered ' + $Program.UninstallString }
    Write-SwOperation -Action $action -Path (ConvertTo-SwUninstallText -Text $Program.Name) -Detail (ConvertTo-SwUninstallText -Text ($parts -join '; '))
}

function Get-SwUninstallKeyStates {
    # Key path to Gone, Present or Unknown.
    param([string[]]$Keys)

    $states = @{}
    foreach ($key in $Keys) { $states[$key] = Get-SwUninstallEntryState -KeyPath $key }
    return $states
}

function Get-SwUninstallProof {
    # Judges a completed uninstaller by the registration alone; the exit code never decides on its own.
    param($Program, $ExitCode, $Launch)

    $keys = [string[]]@($Program.MergedKeys)
    $states = Get-SwUninstallKeyStates -Keys $keys
    $stop = $null
    # 1602: the user cancelled, so there is nothing to wait for.
    if ($ExitCode -ne 1602) {
        $timer = [System.Diagnostics.Stopwatch]::StartNew()
        while (-not $stop -and @($states.Values) -contains 'Present' -and $timer.Elapsed.TotalSeconds -lt $script:SwUninstallSettleSeconds) {
            for ($i = 0; $i -lt 5 -and -not $stop; $i++) {
                Start-Sleep -Milliseconds 200
                if (Test-SwUninstallCtrlCPressed) { $stop = 'Cancelled' }
            }
            $states = Get-SwUninstallKeyStates -Keys $keys
        }
    }

    $code = 'exit code unknown'
    if ($null -ne $ExitCode) { $code = 'exit code ' + $ExitCode }
    $main = $states[$Program.RegistryKey]
    if (@($states.Values | Where-Object { $_ -ne 'Gone' }).Count -eq 0) { $result = 'Removed'; $detail = $code }
    elseif ($main -eq 'Present') { $result = 'StillInstalled'; $detail = 'still installed, ' + $code }
    elseif ($main -eq 'Gone' -and @($states.Values) -contains 'Present') { $result = 'StillInstalled'; $detail = 'another registration remains' }
    else { $result = 'Failed'; $detail = 'removal could not be verified' }

    if ($ExitCode -eq 1641 -and -not $stop) { $stop = 'Reboot' }
    if ($ExitCode -eq 1618) {
        if (-not $stop) { $stop = 'Busy' }
        if ($result -ne 'Removed') { $detail += ', another installation is running' }
    }
    return (New-SwUninstallResult -Result $result -Detail $detail -ExitCode $ExitCode -StopReason $stop -Launch $Launch)
}

function Invoke-SwUninstallProgram {
    <#
    .SYNOPSIS
        Removes one program with the command that was confirmed, after checking it again. Never throws.
    #>
    param($Program, $ExpectedLaunch, [scriptblock]$OnWait)

    if (Test-SwDryRunMode) { return (New-SwUninstallResult -Result 'Preview') }
    $command = $null
    try {
        $result = $null
        $isUser = [string]$Program.RegistryKey -like 'HKEY_CURRENT_USER\*'
        if ($isUser -or -not $Program.Selectable) {
            $session = Get-SwUninstallSessionType
            if (-not $Program.Selectable -or $session -in 'ElevatedByUac', 'Unknown') {
                $text = 'needs a session without administrator rights'
                if ($session -eq 'Unknown') { $text = 'session type unknown' }
                $result = New-SwUninstallResult -Result 'Skipped' -Detail $text
            }
        }

        if (-not $result -and $Program.Source -eq 'WindowsStore') {
            $removal = Remove-SwUninstallStorePackage -PackageFullName $Program.PackageFullName -Name $Program.Name -OnWait $OnWait
            switch ($removal.Status) {
                'Removed' { $result = New-SwUninstallResult -Result 'Removed' -Detail 'Store package removed' }
                'AlreadyRemoved' { $result = New-SwUninstallResult -Result 'AlreadyRemoved' -Detail 'already removed' }
                'Ineligible' { $result = New-SwUninstallResult -Result 'Skipped' -Detail 'Store package no longer eligible' }
                'StillInstalled' { $result = New-SwUninstallResult -Result 'StillInstalled' -Detail 'still installed' }
                'Failed' { $result = New-SwUninstallResult -Result 'Failed' -Detail ([string]$removal.Message) }
                'Preview' { return (New-SwUninstallResult -Result 'Preview') }
                default {
                    $end = 'Unproven'
                    if ($removal.Status -in 'TimedOut', 'Cancelled') { $end = $removal.Status }
                    $result = New-SwUninstallResult -Result $end -Detail (Get-SwUninstallEndText -Result $end)
                }
            }
        }

        if (-not $result) {
            $states = Get-SwUninstallKeyStates -Keys ([string[]]@($Program.MergedKeys))
            if (@($states.Values | Where-Object { $_ -ne 'Gone' }).Count -eq 0) {
                $result = New-SwUninstallResult -Result 'AlreadyRemoved' -Detail 'already removed'
            }
            elseif (@($states.Values) -contains 'Unknown') {
                $result = New-SwUninstallResult -Result 'Failed' -Detail 'removal could not be verified'
            }
            elseif (-not (Test-SwUninstallRegistration -Program $Program)) {
                $result = New-SwUninstallResult -Result 'Failed' -Detail 'registration changed'
            }
        }

        if (-not $result) {
            $launch = Get-SwUninstallLaunch -Program $Program
            if ($null -eq $launch) {
                $result = New-SwUninstallResult -Result 'Failed' -Detail 'no runnable uninstaller'
            }
            elseif ($null -eq $ExpectedLaunch -or $launch.Kind -cne $ExpectedLaunch.Kind -or
                -not [string]::Equals($launch.FilePath, $ExpectedLaunch.FilePath, [System.StringComparison]::OrdinalIgnoreCase) -or
                -not [string]::Equals($launch.Arguments, $ExpectedLaunch.Arguments, [System.StringComparison]::Ordinal)) {
                $result = New-SwUninstallResult -Result 'Failed' -Detail 'registration changed'
            }
        }

        if (-not $result) {
            $command = $launch
            Write-SwOperation -Action 'STARTED' -Path (ConvertTo-SwUninstallText -Text $Program.Name) -Detail (ConvertTo-SwUninstallText -Text (
                    'uninstall started' + $(if ($Program.InstallLocation) { '; location ' + $Program.InstallLocation }) +
                    '; key ' + $Program.RegistryKey + '; command ' + ($launch.FilePath + ' ' + $launch.Arguments).TrimEnd()))
            $outcome = Invoke-SwUninstallProcess -FilePath $launch.FilePath -Arguments $launch.Arguments -NoWait:$launch.HandsOff `
                -TimeoutMilliseconds $script:SwUninstallTimeoutMilliseconds -OnWait $OnWait
            switch ($outcome.Outcome) {
                'Completed' { $result = Get-SwUninstallProof -Program $Program -ExitCode $outcome.ExitCode -Launch $launch }
                'NotStarted' {
                    $text = 'could not start: ' + $outcome.Message
                    if ($outcome.ErrorCode -eq 1223) { $text = 'administrator prompt declined' }
                    $result = New-SwUninstallResult -Result 'Failed' -Detail $text -Launch $launch
                }
                default {
                    $end = 'Unproven'
                    if ($outcome.Outcome -in 'TimedOut', 'Cancelled') { $end = $outcome.Outcome }
                    $result = New-SwUninstallResult -Result $end -Detail (Get-SwUninstallEndText -Result $end) -Launch $launch
                }
            }
        }
    }
    catch {
        Write-SwDebug ('the removal failed unexpectedly: ' + $_.Exception.Message)
        $result = New-SwUninstallResult -Result 'Unproven' -Detail (Get-SwUninstallEndText -Result 'Unproven') -Launch $command
    }

    try { Write-SwUninstallResultLine -Program $Program -Result $result -Command $command }
    catch { Write-SwDebug ('the log line cannot be written: ' + $_.Exception.Message) }
    return $result
}
