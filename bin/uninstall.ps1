# Sweepr - Uninstall Command
# Lists the installed programs (desktop programs from the registry and the Store apps of the current
# user), removes the selected ones with their own uninstaller or with Remove-AppxPackage, and then names
# the installation folders that are left behind. It deletes and moves no folder. The list is made by
# lib\uninstall\inventory.ps1, which only reads; starting, waiting and the proof of a removal are in
# lib\uninstall\removal.ps1. This script holds the options, the help, the list, the selection menu, the
# confirmation, the pass over the selected programs, the summary and the exit code.
#
# Nothing is started or removed without an interactive console, a selection made with the keys and the
# answer y. There is no option that names a program or skips the question.
#
# Dot-sourcing the file (. .\uninstall.ps1) defines the functions and loads the modules and returns: no
# run, no exit, no output, no file. Otherwise it runs. Exit codes: 0 the help or the list was written, a
# preview, nothing found, an empty selection, the answer no, or every selected program is removed; 1 there
# is no interactive console for a removal, a selected program is not removed, a source could not be read
# and nothing was found, or the run could not start or could not end. The router returns 2 for an option
# it does not know.

#Requires -Version 5.1
[CmdletBinding(PositionalBinding = $false)]
param(
    [Alias('dry-run')]
    [switch]$DryRun,

    [switch]$List,

    [Alias('r')]
    [switch]$Rescan,

    [Alias('d')]
    [switch]$DebugMode,

    [Alias('h')]
    [switch]$ShowHelp
)

# Seconds of waiting after which the user is told that the uninstaller may wait in its own window.
$script:SwUninstallHintSeconds = 120
# The JSON text of --list, written by the script head.
$script:SwUninstallListJson = $null
# What the waiting display has already said about the program that is being removed.
$script:SwUninstallWait = @{ Hinted = $false; Names = '' }

# ============================================================================
# Loading check
# ============================================================================

function Get-SwUninstallPathCollision {
    <#
    .SYNOPSIS
        A message when Windows PowerShell 5.1 would take another folder than Path, otherwise $null.
    .DESCRIPTION
        Windows PowerShell 5.1 reads [ ] * ? in a path that is loaded as a pattern, so a folder called
        Tools [USB] also matches a folder called Tools U, and the files of the wrong folder could be
        used. Only the edition Desktop (the running edition when none is given) can collide. Never
        throws.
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
    catch { return $null }
}

# ============================================================================
# Console seams
# ============================================================================

function Test-SwUninstallListAsJson {
    # True when --list writes JSON: the standard output goes to a file or a pipe.
    return [bool](Test-SwOutputRedirected)
}

function Read-SwUninstallKey {
    # One key press without echo: VirtualKeyCode and Character. Throws without a console (input redirected).
    $key = [System.Console]::ReadKey($true)
    return [pscustomobject]@{ VirtualKeyCode = [int]$key.Key; Character = [char]$key.KeyChar }
}

function Clear-SwUninstallInputBuffer {
    # Drops the keys that wait in the console input (at most 1000), so that what was typed during the
    # search selects nothing and answers nothing. Never blocks, never throws.
    try {
        $count = 0
        while ($count -lt 1000 -and [System.Console]::KeyAvailable) {
            [void][System.Console]::ReadKey($true)
            $count++
        }
    }
    catch { $null = $_ }
}

# ============================================================================
# Texts
# ============================================================================

function Write-SwUninstallLine {
    # One line on the host. Text from data is cleaned first.
    param([string]$Text = '')

    Write-Host (ConvertTo-SwUninstallText -Text $Text)
}

function Get-SwUninstallSourceNotices {
    # The sources that could not be read completely, as lines.
    param($Inventory)

    if (-not $Inventory.RegistryComplete) { 'Some registry entries could not be read; the list may be incomplete.' }
    if (-not $Inventory.StoreComplete) { 'Store apps could not be listed.' }
}

function Get-SwUninstallProtectedLine {
    param([int]$Count)

    if ($Count -gt 0) { "Not listed: $Count protected (Windows components, Edge and WebView2, runtimes, drivers, programs Sweepr runs from)" }
}

function Get-SwUninstallSelectionHint {
    # Why a program cannot be selected. With an unknown session the advice to drop the administrator
    # rights may not help, so it is not given.
    param([string]$SessionType)

    if ($SessionType -eq 'Unknown') { return 'Sweepr could not determine the session type' }
    return 'run sw without administrator rights to remove this'
}

function Get-SwUninstallTwins {
    # The ids of the programs that share name and version, which only their folder or id tells apart.
    param([object[]]$Programs)

    $first = @{}
    $twins = @{}
    foreach ($program in $Programs) {
        $key = [string]$program.Name + "`n" + [string]$program.Version
        if ($first.ContainsKey($key)) {
            $twins[$first[$key]] = $true
            $twins[$program.Id] = $true
        }
        else { $first[$key] = $program.Id }
    }
    return $twins
}

function Get-SwUninstallWhere {
    param($Program)

    if ($Program.InstallLocation) { return $Program.InstallLocation }
    return $Program.Id
}

function Format-SwUninstallCell {
    # Text cut or padded to exactly Width terminal cells.
    param([string]$Text, [int]$Width)

    $clean = ConvertTo-SwUninstallText -Text $Text
    $elements = Split-SwTextElements -Text $clean
    $total = 0
    foreach ($cell in $elements.Cells) { $total += $cell }
    if ($total -le $Width) { return $clean + (' ' * ($Width - $total)) }

    $dots = [Math]::Min(3, $Width)
    $used = 0
    $result = ''
    for ($i = 0; $i -lt $elements.Parts.Count -and $used + $elements.Cells[$i] -le $Width - $dots; $i++) {
        $result += $elements.Parts[$i]
        $used += $elements.Cells[$i]
    }
    # A wide character that did not fit leaves one cell to fill.
    return $result + ('.' * $dots) + (' ' * ($Width - $dots - $used))
}

function Format-SwUninstallRow {
    <#
    .SYNOPSIS
        One program as a row: name, version (from width 70 on), size and the Store mark.
    #>
    param($Program, [int]$Width)

    $withVersion = $Width -ge 70
    $reserved = 26
    if ($withVersion) { $reserved = 41 }
    $cells = @(Format-SwUninstallCell -Text $Program.Name -Width ([Math]::Max(1, [Math]::Min(42, $Width - $reserved))))
    if ($withVersion) { $cells += Format-SwUninstallCell -Text $Program.Version -Width 14 }
    $size = 'not measured'
    if ($null -ne $Program.SizeBytes) { $size = [string](Format-SwByteSize -Bytes $Program.SizeBytes) }
    $cells += $size.PadLeft(12)
    if ($Program.Source -eq 'WindowsStore') { $cells += 'Store' }
    else { $cells += '     ' }
    return ($cells -join ' ')
}

function Get-SwUninstallWaitText {
    param([timespan]$Elapsed)

    $seconds = [int][Math]::Floor($Elapsed.TotalSeconds)
    return ('Waiting ({0}:{1:00})' -f [int][Math]::Floor($seconds / 60), ($seconds % 60))
}

# ============================================================================
# Help and list
# ============================================================================

function Show-SwUninstallHelp {
    foreach ($line in @(
            ''
            'sw uninstall - Remove installed programs with their own uninstallers'
            ''
            'Usage: sw uninstall [options]'
            ''
            'Options:'
            '  --list          Only list the programs; JSON when the output is redirected'
            '  --dry-run       Select programs and show what would be started; nothing is asked or changed'
            '  -r, --rescan    Measure all sizes again'
            '  -d, --debug     Show diagnostic lines'
            '  -h, --help      Show this help'
            ''
            'Sweepr runs the uninstaller of each selected program (Remove-AppxPackage for Store apps), checks'
            'that the program is gone and then names installation folders that are left behind. It does not'
            'delete or move folders. Without an interactive console nothing is uninstalled.'
            ''
            'Not offered: Windows components, Edge and WebView2, runtimes, drivers and programs Sweepr runs from.'
            ''
        )) { Write-SwUninstallLine $line }
}

function Show-SwUninstallList {
    <#
    .SYNOPSIS
        Writes the programs of an inventory as text on the host.
    #>
    param($Inventory)

    $programs = @($Inventory.Programs)
    $twins = Get-SwUninstallTwins -Programs $programs
    $width = [int](Get-SwConsoleSize).Width
    $locked = $false
    foreach ($program in $programs) {
        $prefix = '    '
        if (-not $program.Selectable) {
            $prefix = '[-] '
            $locked = $true
        }
        Write-SwUninstallLine ($prefix + (Format-SwUninstallRow -Program $program -Width $width))
        if ($twins.ContainsKey($program.Id)) { Write-SwUninstallLine ('        ' + (Get-SwUninstallWhere -Program $program)) }
    }
    if ($programs.Count -eq 0) { Write-SwUninstallLine 'No programs found.' }
    else { Write-SwUninstallLine ([string]$programs.Count + ' programs') }
    if ($locked) { Write-SwUninstallLine ('[-] ' + (Get-SwUninstallSelectionHint -SessionType $Inventory.SessionType)) }
    foreach ($line in @(Get-SwUninstallProtectedLine -Count $Inventory.ProtectedCount)) { Write-SwUninstallLine $line }
    foreach ($line in @(Get-SwUninstallSourceNotices -Inventory $Inventory)) { Write-SwUninstallLine $line }
}

# ============================================================================
# Selection menu
# ============================================================================

function Select-SwUninstallPrograms {
    <#
    .SYNOPSIS
        A menu of the programs. Gives the ticked program objects in the order of the list, or nothing.
    #>
    param(
        [object[]]$Programs,
        [int]$ProtectedCount = 0,
        [string[]]$Notices = @(),
        [string]$SessionType
    )

    $ErrorActionPreference = 'Stop'
    $list = @($Programs | Where-Object { $null -ne $_ })
    if ($list.Count -eq 0) { return }
    $pageSize = 12
    Clear-SwUninstallInputBuffer

    $twins = Get-SwUninstallTwins -Programs $list
    # Ordinal, so that ids that differ only in a zero-width character are never ticked together.
    $ticked = New-Object System.Collections.Hashtable ([System.StringComparer]::OrdinalIgnoreCase)
    $term = ''
    $mark = 0
    $done = $false
    $hidden = $false
    try {
        try { [System.Console]::CursorVisible = $false; $hidden = $true }
        catch { $null = $_ }
        while (-not $done) {
            $shown = @($list | Where-Object { $term.Length -eq 0 -or ([string]$_.Name).IndexOf($term, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 })
            $mark = [Math]::Max(0, [Math]::Min($mark, $shown.Count - 1))
            $pages = [Math]::Max(1, [int][Math]::Ceiling($shown.Count / [double]$pageSize))
            $page = [int][Math]::Floor($mark / $pageSize)

            Clear-Host
            Write-SwUninstallLine 'Select programs to uninstall'
            Write-SwUninstallLine 'Up/Down move  PgUp/PgDn page  Space tick  / search  Backspace clear  Enter continue  Esc quit'
            foreach ($line in $Notices) { Write-SwUninstallLine $line }
            if ($term.Length -gt 0) { Write-SwUninstallLine ('Search: ' + $term + ' (' + $shown.Count + ' found)') }
            Write-SwUninstallLine ''
            $width = [int](Get-SwConsoleSize).Width
            $locked = $false
            for ($i = $page * $pageSize; $i -lt [Math]::Min($shown.Count, ($page + 1) * $pageSize); $i++) {
                $program = $shown[$i]
                $pointer = ' '
                if ($i -eq $mark) { $pointer = '>' }
                $box = '[ ]'
                if (-not $program.Selectable) {
                    $box = '[-]'
                    $locked = $true
                }
                elseif ($ticked.ContainsKey($program.Id)) { $box = '[x]' }
                Write-SwUninstallLine ($pointer + ' ' + $box + ' ' + (Format-SwUninstallRow -Program $program -Width $width))
                if ($i -eq $mark -and $twins.ContainsKey($program.Id)) { Write-SwUninstallLine ('      ' + (Get-SwUninstallWhere -Program $program)) }
            }
            if ($shown.Count -eq 0) { Write-SwUninstallLine 'No matches.' }
            if ($locked) { Write-SwUninstallLine ('[-] ' + (Get-SwUninstallSelectionHint -SessionType $SessionType)) }
            Write-SwUninstallLine ''
            if ($ticked.Count -gt 0) {
                $bytes = [long]0
                $atLeast = ''
                foreach ($program in $list) {
                    if (-not $ticked.ContainsKey($program.Id)) { continue }
                    if ($null -eq $program.SizeBytes) { $atLeast = 'at least ' }
                    else { $bytes += $program.SizeBytes }
                }
                Write-SwUninstallLine ('Selected: ' + $ticked.Count + ' programs (' + $atLeast + (Format-SwByteSize -Bytes $bytes) + ')')
            }
            Write-SwUninstallLine ('Page ' + ($page + 1) + ' of ' + $pages)
            foreach ($line in @(Get-SwUninstallProtectedLine -Count $ProtectedCount)) { Write-SwUninstallLine $line }

            try { $key = Read-SwUninstallKey }
            catch { return }
            $code = [int]$key.VirtualKeyCode
            $character = [string]$key.Character

            if ($character -eq '/') {
                $term = [string](Read-Host 'Search')
                $mark = 0
            }
            elseif ($code -eq 27 -or $character -eq 'q') { return }
            elseif ($code -eq 8) {
                $term = ''
                $mark = 0
            }
            elseif ($code -eq 38) { $mark-- }
            elseif ($code -eq 40) { $mark++ }
            elseif ($code -eq 33) { $mark = [Math]::Max(0, $page - 1) * $pageSize }
            elseif ($code -eq 34) {
                if ($page -ge $pages - 1) { $mark = $shown.Count - 1 }
                else { $mark = ($page + 1) * $pageSize }
            }
            elseif ($code -eq 32 -and $shown.Count -gt 0) {
                $program = $shown[$mark]
                if ($ticked.ContainsKey($program.Id)) { $ticked.Remove($program.Id) }
                elseif ($program.Selectable) { $ticked[$program.Id] = $true }
            }
            elseif ($code -eq 13 -and $ticked.Count -gt 0) { $done = $true }
        }
    }
    finally {
        if ($hidden) {
            try { [System.Console]::CursorVisible = $true }
            catch { $null = $_ }
        }
    }
    foreach ($program in $list) { if ($ticked.ContainsKey($program.Id)) { $program } }
}

# ============================================================================
# Confirmation and preview
# ============================================================================

function Get-SwUninstallPlan {
    # The selected programs with the command each would start; a Store app has none.
    param([object[]]$Programs)

    foreach ($program in $Programs) {
        [pscustomobject]@{ Program = $program; Launch = (Get-SwUninstallLaunch -Program $program); Result = $null }
    }
}

function Write-SwUninstallEntry {
    # One selected program before anything happens: what it is, how it is removed and what to know. The
    # preview also names the command and the folder of every program.
    param($Entry, [string]$SessionType, [bool]$Twin, [bool]$Preview)

    $program = $Entry.Program
    $launch = $Entry.Launch
    $publisher = $program.PublisherDisplay
    if (-not $publisher -and $program.Source -ne 'WindowsStore') { $publisher = $program.Publisher }
    $store = $null
    $kind = 'silent'
    if ($program.Source -eq 'WindowsStore') { $store = 'Store' }
    elseif ($null -eq $launch) { $kind = 'no runnable uninstaller' }
    elseif ($launch.Kind -eq 'registered') { $kind = 'opens a window' }
    Write-SwUninstallLine ('  ' + (@($program.Name, $program.Version, $publisher, $store, $kind | Where-Object { $_ }) -join '  '))
    if ($Twin -and -not $Preview) { Write-SwUninstallLine ('      ' + (Get-SwUninstallWhere -Program $program)) }

    $command = $null
    if ($launch) { $command = ($launch.FilePath + ' ' + $launch.Arguments).TrimEnd() }
    $elevated = $command -and $SessionType -eq 'ElevatedNoSplit' -and [string]$program.RegistryKey -like 'HKEY_CURRENT_USER\*'
    if ($elevated) { Write-SwUninstallLine '    Registered for the current user; this command runs with administrator rights:' }
    if ($Preview) {
        if ($program.Source -eq 'WindowsStore') { $command = 'Remove-AppxPackage -Package ' + $program.PackageFullName }
        elseif (-not $command) { $command = @($program.UninstallString, $program.QuietUninstallString | Where-Object { $_ })[0] }
        Write-SwUninstallLine ('    ' + $command)
        if ($program.InstallLocation) { Write-SwUninstallLine ('    Folder: ' + $program.InstallLocation) }
        if (-not $program.Selectable) { Write-SwUninstallLine ('    [-] ' + (Get-SwUninstallSelectionHint -SessionType $SessionType)) }
    }
    elseif ($elevated) { Write-SwUninstallLine ('      ' + $command) }
    if ($launch -and $launch.HandsOff) { Write-SwUninstallLine ('    ' + $program.Name + ' hands the removal to another program; Sweepr stops after it.') }
}

function Write-SwUninstallStoreDataLine {
    param([object[]]$Programs)

    if (@($Programs | Where-Object { $_.Source -eq 'WindowsStore' }).Count -gt 0) { Write-SwUninstallLine 'Store apps are removed together with their data.' }
}

function Show-SwUninstallPreview {
    <#
    .SYNOPSIS
        What a run would do with these programs. Asks nothing, starts nothing, writes no log.
    #>
    param($Inventory, [object[]]$Programs)

    Write-SwUninstallLine ''
    $count = 0
    foreach ($entry in @(Get-SwUninstallPlan -Programs $Programs)) {
        Write-SwUninstallEntry -Entry $entry -SessionType $Inventory.SessionType -Twin $false -Preview $true
        if (-not $entry.Program.Selectable) { continue }
        if ($entry.Program.Source -eq 'WindowsStore') {
            if ((Test-SwUninstallStoreEligibility -PackageFullName $entry.Program.PackageFullName) -eq 'Eligible') { $count++ }
        }
        elseif ($entry.Launch) { $count++ }
    }
    Write-SwUninstallLine ''
    Write-SwUninstallStoreDataLine -Programs $Programs
    foreach ($line in @(Get-SwUninstallProtectedLine -Count $Inventory.ProtectedCount)) { Write-SwUninstallLine $line }
    foreach ($line in @(Get-SwUninstallSourceNotices -Inventory $Inventory)) { Write-SwUninstallLine $line }
    Show-SwResultFrame -Heading 'Dry run complete - no changes made' -Details ([string[]]@("Would uninstall: $count"))
}

function Show-SwUninstallConfirmation {
    # What will be removed, and the question. Gives $true only for the answer y or Y.
    param($Inventory, [object[]]$Plan)

    $programs = @($Plan | ForEach-Object { $_.Program })
    $twins = Get-SwUninstallTwins -Programs $programs
    Write-SwUninstallLine ''
    Write-SwUninstallLine 'These programs will be uninstalled:'
    foreach ($entry in $Plan) {
        Write-SwUninstallEntry -Entry $entry -SessionType $Inventory.SessionType -Twin $twins.ContainsKey($entry.Program.Id) -Preview $false
    }
    Write-SwUninstallLine ''
    Write-SwUninstallStoreDataLine -Programs $programs
    if (@($programs | Where-Object { $_.Source -eq 'Registry' }).Count -gt 0 -and $null -eq (Get-SwUninstallProcessTable)) {
        Write-SwUninstallLine 'Sweepr cannot watch child processes here and will stop after the first desktop program.'
    }

    Clear-SwUninstallInputBuffer
    $answer = ([string](Read-Host 'Continue? (y/N)')).Trim()
    return ($answer -eq 'y')
}

# ============================================================================
# The pass
# ============================================================================

function Show-SwUninstallWait {
    # What the removal reports about once a second while it waits.
    param([timespan]$Elapsed, [string[]]$Names)

    $lines = @()
    if (-not $script:SwUninstallWait.Hinted -and $Elapsed.TotalSeconds -ge $script:SwUninstallHintSeconds) {
        $script:SwUninstallWait.Hinted = $true
        $lines += 'The uninstaller may be waiting in its own window. Press Ctrl+C to stop; the uninstaller keeps running.'
    }
    $waiting = @($Names | Sort-Object -Unique) -join ', '
    if ($waiting -and $waiting -ne $script:SwUninstallWait.Names) {
        $script:SwUninstallWait.Names = $waiting
        $lines += 'Still waiting for: ' + $waiting
    }
    if ($lines.Count -gt 0) {
        Stop-SwSpinner
        foreach ($line in $lines) { Write-SwUninstallLine $line }
    }
    Start-SwSpinner -Message (Get-SwUninstallWaitText -Elapsed $Elapsed)
}

function Write-SwUninstallResult {
    param([string]$Name, $Result)

    $words = @{
        Removed = 'removed'; AlreadyRemoved = 'already removed'; StillInstalled = 'still installed'; Failed = 'failed'
        Unproven = 'not confirmed'; TimedOut = 'timed out'; Cancelled = 'stopped'; Skipped = 'skipped'
    }
    $text = $Name + ': ' + $words[[string]$Result.Result]
    if ($Result.Result -in 'Removed', 'AlreadyRemoved') { Write-SwSuccess (ConvertTo-SwUninstallText -Text $text) }
    else {
        if ($Result.Detail) { $text += ' (' + $Result.Detail + ')' }
        Write-SwWarning (ConvertTo-SwUninstallText -Text $text)
    }
}

function Invoke-SwUninstallPass {
    # Removes one program after the other and fills Result of the entries it gets to. Gives the reason
    # that ended the pass early, or $null.
    param([object[]]$Entries)

    $stop = $null
    $onWait = { param($Elapsed, $Names) Show-SwUninstallWait -Elapsed $Elapsed -Names $Names }
    # A program that hands its removal to another one ends the pass, so those come last.
    $ordered = @($Entries | Where-Object { -not ($_.Launch -and $_.Launch.HandsOff) }) + @($Entries | Where-Object { $_.Launch -and $_.Launch.HandsOff })
    foreach ($entry in $ordered) {
        if (-not $stop -and (Test-SwUninstallCtrlCPressed)) { $stop = 'Cancelled' }
        if ($stop) { continue }
        $name = [string]$entry.Program.Name
        Write-SwUninstallLine ('Uninstalling ' + $name)
        $script:SwUninstallWait = @{ Hinted = $false; Names = '' }
        try { $entry.Result = Invoke-SwUninstallProgram -Program $entry.Program -ExpectedLaunch $entry.Launch -OnWait $onWait }
        catch {
            $entry.Result = [pscustomobject]@{ Result = 'Unproven'; Detail = $_.Exception.Message; RestartNeeded = $false; StopReason = 'Unproven' }
        }
        finally { Stop-SwSpinner }
        Write-SwUninstallResult -Name $name -Result $entry.Result
        if ($entry.Result.StopReason) { $stop = $entry.Result.StopReason }
        elseif ($entry.Result.Result -in 'TimedOut', 'Cancelled', 'Unproven') { $stop = $entry.Result.Result }
    }
    return $stop
}

function Show-SwUninstallFolders {
    # Names the folders that are left behind, each with its size, and counts the lines it wrote.
    param([object[]]$Outcomes)

    $shown = @{ LeftBehind = 0; CheckYourself = 0 }
    foreach ($folder in @(Get-SwUninstallFolderReport -Outcomes $Outcomes)) {
        if (Test-SwUninstallCtrlCPressed) { break }
        $names = @($folder.Names) -join ', '
        if ($folder.HasHiddenCharacters) {
            # The cleaned path could name another folder, so none is shown.
            Write-SwUninstallLine ($names + ': shared or unclear, check yourself: folder name contains hidden characters')
        }
        else {
            $size = $null
            if ($folder.Measurable) {
                $measured = Measure-SwUninstallFolder -Path $folder.Path -TimeoutSeconds $script:SwUninstallMeasureSeconds
                if ($measured.Complete) { $size = [string](Format-SwByteSize -Bytes $measured.Bytes) }
            }
            if ($folder.Status -eq 'LeftBehind') {
                if (-not $size) { $size = 'not measured' }
                Write-SwUninstallLine ($names + ': left behind: ' + $folder.Path + ' (' + $size + ')')
            }
            else {
                if ($size) { $size += ' in total' }
                else { $size = 'not measured' }
                Write-SwUninstallLine ($names + ': shared or unclear, check yourself: ' + $folder.Path + ' (' + $size + ')')
            }
        }
        $shown[[string]$folder.Status]++
    }
    if ($shown.LeftBehind + $shown.CheckYourself -gt 0) {
        Write-SwUninstallLine 'Sweepr did not delete or move any folder. Check them for your own files before you delete them.'
    }
    return $shown
}

function Invoke-SwUninstallRun {
    # Everything after the answer y: the pass, the folders that are left and the summary. Gives the exit
    # code. The dry-run state is off for the pass only.
    param([object[]]$Plan)

    $folders = @{ LeftBehind = 0; CheckYourself = 0 }
    try {
        Set-SwUninstallCtrlCInput -Enabled $true
        try {
            Set-SwDryRunMode -Enabled $false
            $stop = Invoke-SwUninstallPass -Entries $Plan
        }
        finally { Set-SwDryRunMode -Enabled $true }

        # After an end that is not known, an uninstaller may still be at work in one of these folders.
        $report = $stop -notin 'TimedOut', 'Cancelled', 'Unproven'
        if ($report -and (Test-SwUninstallCtrlCPressed)) {
            $report = $false
            if (-not $stop) { $stop = 'Cancelled' }
        }
        if ($report) { $folders = Show-SwUninstallFolders -Outcomes $Plan }
    }
    finally { Set-SwUninstallCtrlCInput -Enabled $false }

    $reasons = @{
        TimedOut = 'time limit reached'; Cancelled = 'Ctrl+C pressed'; Unproven = 'end not confirmed'
        Busy = 'another installation is running'; Reboot = 'Windows is restarting'
    }
    $counts = @{}
    foreach ($entry in $Plan) {
        $name = 'NotStarted'
        if ($entry.Result) { $name = [string]$entry.Result.Result }
        $counts[$name] = 1 + $counts[$name]
    }
    $removed = [int]$counts['Removed'] + [int]$counts['AlreadyRemoved']
    $code = 1
    if ($removed -eq $Plan.Count) { $code = 0 }

    $left = @($Plan | Where-Object { -not $_.Result } | ForEach-Object { $_.Program.Name })
    if ($left.Count -gt 0) { Write-SwUninstallLine ('Not started (' + $reasons[$stop] + '): ' + ($left -join ', ')) }
    if (@($Plan | Where-Object { $_.Result -and $_.Result.RestartNeeded }).Count -gt 0) {
        Write-SwUninstallLine 'Windows needs a restart to finish. Sweepr does not restart it.'
    }

    $details = @("Removed: $removed")
    foreach ($row in @(
            @('Still installed', [int]$counts['StillInstalled']),
            @('Failed', ([int]$counts['Failed'] + [int]$counts['Skipped'])),
            @('Not confirmed', ([int]$counts['Unproven'] + [int]$counts['TimedOut'] + [int]$counts['Cancelled'])),
            @('Not started', $left.Count),
            @('Folders left behind', $folders.LeftBehind),
            @('Folders to check yourself', $folders.CheckYourself)
        )) {
        if ($row[1] -gt 0) { $details += $row[0] + ': ' + $row[1] }
    }
    if ($code -ne 0 -and $stop) { $details += 'Reason: ' + $reasons[$stop] }
    $heading = 'Uninstall incomplete'
    if ($code -eq 0) { $heading = 'Uninstall complete' }
    Show-SwResultFrame -Heading $heading -Details ([string[]]$details)
    return $code
}

# ============================================================================
# The run
# ============================================================================

function Invoke-SwUninstallMain {
    <#
    .SYNOPSIS
        Works through the options in a fixed order and gives the exit code as one [int].
    .DESCRIPTION
        Order: debug mode, help (nothing else happens), --list, then the run. From before the programs
        are read the dry-run state is on; only Invoke-SwUninstallRun switches it off, for the pass after
        the answer y. In JSON mode (--list with the output redirected) the JSON text is left in
        $script:SwUninstallListJson for the script head to write, and nothing else goes to standard
        output. Never throws.
    #>
    param(
        [bool]$DryRun = $false,
        [bool]$List = $false,
        [bool]$Rescan = $false,
        [bool]$DebugMode = $false,
        [bool]$ShowHelp = $false
    )

    $ErrorActionPreference = 'Stop'
    $script:SwUninstallListJson = $null
    $asJson = $false
    try {
        if ($DebugMode) { $null = Enable-SwDebugMode }
        if ($ShowHelp) {
            Show-SwUninstallHelp
            return 0
        }

        $preview = $DryRun
        $setting = [string][System.Environment]::GetEnvironmentVariable('SWEEPR_DRY_RUN')
        if ($setting.Trim() -notin '', '0') { $preview = $true }
        Set-SwDryRunMode -Enabled $true
        $interactive = $false
        if ($List) {
            $asJson = [bool](Test-SwUninstallListAsJson)
            $noCacheWrite = $preview
        }
        else {
            $interactive = [bool](Test-SwInteractiveOutput)
            $noCacheWrite = $preview -or -not $interactive
            $value = '0'
            if ($noCacheWrite) { $value = '1' }
            [System.Environment]::SetEnvironmentVariable('SWEEPR_DRY_RUN', $value)
        }

        if (-not $asJson) { Start-SwSpinner -Message 'Reading installed programs' }
        try { $inventory = Get-SwUninstallInventory -Rescan:$Rescan -NoCacheWrite:$noCacheWrite }
        finally { if (-not $asJson) { Stop-SwSpinner } }
        $programs = @($inventory.Programs)
        $notices = [string[]]@(Get-SwUninstallSourceNotices -Inventory $inventory)

        if (-not $inventory.Available -or $asJson) {
            foreach ($line in $notices) {
                if ($asJson) { Write-SwDiagnosticLine -Message $line }
                else { Write-SwUninstallLine $line }
            }
            if (-not $inventory.Available) { return 1 }
            $script:SwUninstallListJson = ConvertTo-SwUninstallListJson -Programs $programs
            return 0
        }
        if ($List) {
            Show-SwUninstallList -Inventory $inventory
            return 0
        }
        if (-not $preview -and -not $interactive) {
            Show-SwUninstallList -Inventory $inventory
            $hint = 'sw uninstall needs an interactive console to uninstall. Nothing was uninstalled. Use --list or --dry-run to look without a console.'
            if (Test-SwOutputRedirected) { Write-SwDiagnosticLine -Message $hint }
            else { Write-SwWarning $hint }
            return 1
        }
        if ($programs.Count -eq 0) {
            Show-SwUninstallList -Inventory $inventory
            if ($inventory.RegistryComplete -and $inventory.StoreComplete) { return 0 }
            return 1
        }

        if ($interactive) {
            $selection = @(Select-SwUninstallPrograms -Programs $programs -ProtectedCount $inventory.ProtectedCount -Notices $notices -SessionType $inventory.SessionType)
            if ($selection.Count -eq 0) {
                Write-SwInfo 'Nothing selected.'
                return 0
            }
        }
        else { $selection = $programs }
        if ($preview) {
            Show-SwUninstallPreview -Inventory $inventory -Programs $selection
            return 0
        }

        $plan = @(Get-SwUninstallPlan -Programs $selection)
        if (-not (Show-SwUninstallConfirmation -Inventory $inventory -Plan $plan)) {
            Write-SwInfo 'Cancelled.'
            return 0
        }
        return (Invoke-SwUninstallRun -Plan $plan)
    }
    catch {
        # After an exception nothing may reach standard output, not even a list that was already built.
        $script:SwUninstallListJson = $null
        $message = 'sw uninstall failed: ' + [regex]::Replace([string]$_.Exception.Message, '[\x00-\x1F\x7F-\x9F]', ' ')
        if ($asJson) { Write-SwDiagnosticLine -Message $message }
        else { Write-SwError $message }
        return 1
    }
}

function Stop-SwUninstallHost {
    # Ends the process at once, for a Store removal that does not return: its thread would keep the
    # process alive after the summary, and closing its runspace can block for minutes. exit would wait.
    param([int]$ExitCode)

    [System.Environment]::Exit($ExitCode)
}

# ============================================================================
# Start
# ============================================================================

# True when the file was dot-sourced: then it only defines functions and loads modules.
$script:SwUninstallDotSourced = ($MyInvocation.InvocationName -eq '.')
# The exit code of the run; 1 until the run has ended.
$script:SwUninstallExit = 1

if (-not $script:SwUninstallDotSourced) {
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
}

# The installation folder is checked before the first module is loaded: under Windows PowerShell 5.1 a
# folder name with [ ] * ? could make the load take the files of another folder.
try {
    $script:SwUninstallProblem = Get-SwUninstallPathCollision -Path ([System.IO.Path]::GetDirectoryName($PSScriptRoot))
    if ($null -ne $script:SwUninstallProblem) { throw $script:SwUninstallProblem }
    . ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'lib', 'core', 'base.ps1'))
    . ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'lib', 'core', 'log.ps1'))
    . ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'lib', 'core', 'ui.ps1'))
    . ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'lib', 'core', 'file_ops.ps1'))
    . ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'lib', 'core', 'health.ps1'))
    . ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'lib', 'uninstall', 'inventory.ps1'))
    . ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'lib', 'uninstall', 'removal.ps1'))
}
catch {
    if ($script:SwUninstallDotSourced) { throw }
    # The writers of the log module may not be loaded, so the message goes straight to the error output,
    # without control characters.
    [Console]::Error.WriteLine([regex]::Replace('Sweepr cannot start: ' + $_.Exception.Message, '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F-\x9F]', ' '))
    exit 1
}

if (-not $script:SwUninstallDotSourced) {
    try {
        $script:SwUninstallExit = Invoke-SwUninstallMain -DryRun $DryRun.IsPresent -List $List.IsPresent -Rescan $Rescan.IsPresent `
            -DebugMode $DebugMode.IsPresent -ShowHelp $ShowHelp.IsPresent
        # In JSON mode the text is the whole standard output, written here as one text.
        if ($null -ne $script:SwUninstallListJson) { Write-Output ([string]$script:SwUninstallListJson) }
    }
    finally { Stop-SwSpinner }
    # Last, because nothing runs after it: everything has been written.
    if (Test-SwUninstallStoreRemovalPending) { Stop-SwUninstallHost -ExitCode $script:SwUninstallExit }
    if ($script:SwUninstallExit -ne 0) { exit $script:SwUninstallExit }
}
