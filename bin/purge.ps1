# Sweepr - Purge Command
# Finds projects below a few search folders and removes their artifacts for good: folders that a build
# or package tool makes again (node_modules, target, ...). Which folders are offered is decided in
# lib\clean\projects.ps1, which only reads. This script holds the options, the help, the search folder
# list, the lists (text and JSON), the selection menu, the confirmation, the removal and the exit code.
#
# Nothing is removed without an interactive console, a selection made with the keys and the answer y.
# There is no option that skips the menu or the question. --list and --dry-run only show the list.
# Every removal is one call of Remove-SwItem for one artifact, with a guard that checks the artifact
# again right before it goes.
#
# Dot-sourcing the file (. .\purge.ps1) defines the functions and loads the modules and returns: no
# run, no exit, no output, no file. Otherwise it runs. Exit codes: 0 the help was shown, --paths ended,
# the list was written, or the run reached its end (also with artifacts that could not be removed, an
# empty selection or the answer no); 1 there is no interactive console (nothing is removed), or the run
# could not start or could not end (a module does not load, an unexpected error, Ctrl+C during the
# removal). The router returns 2 for an option it does not know.

#Requires -Version 5.1
[CmdletBinding(PositionalBinding = $false)]
param(
    [Alias('dry-run')]
    [switch]$DryRun,

    [switch]$List,

    [Alias('p')]
    [switch]$Paths,

    [Alias('d')]
    [switch]$DebugMode,

    [Alias('h')]
    [switch]$ShowHelp
)

# ============================================================================
# Loading check
# ============================================================================

function Get-SwPurgePathCollision {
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
# Small helpers
# ============================================================================

function ConvertTo-SwPurgeText {
    # Text that comes from data (a path, a name, an error message) for the console: every control
    # character, tab and line break included, and the range U+007F to U+009F becomes one space, so that a
    # folder name cannot send a terminal sequence or break a line. $null gives an empty string.
    param([string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return '' }
    return [regex]::Replace($Text, '[\x00-\x1F\x7F-\x9F]', ' ')
}

function Write-SwPurgeLine {
    # One line on the host. Text from data is cleaned first; colors are not used, because a line with
    # escape sequences would also carry them into logs and redirected output.
    param([string]$Text = '')

    Write-Host (ConvertTo-SwPurgeText -Text $Text)
}

function Write-SwPurgeMessage {
    # A message for the user. In JSON mode stdout is the JSON text and nothing else, so every message
    # goes to the diagnostic channel (standard error when the output is redirected).
    param(
        [ValidateSet('Info', 'Warning', 'Error')][string]$Level = 'Info',
        [string]$Message,
        [switch]$Diagnostic
    )

    $text = ConvertTo-SwPurgeText -Text $Message
    if ($Diagnostic) {
        Write-SwDiagnosticLine -Message $text
        return
    }
    switch ($Level) {
        'Warning' { Write-SwWarning $text }
        'Error' { Write-SwError $text }
        default { Write-SwInfo $text }
    }
}

function Get-SwPurgeConfigFolder {
    # The configuration folder from $script:Config, trimmed, or an empty string. Tests replace the table.
    try {
        $value = $script:Config.ConfigPath
        if ($null -ne $value) { return ([string]$value).Trim() }
    }
    catch { $null = $_ }
    return ''
}

function Get-SwPurgePathsFile {
    # The file with the search folders, or an empty string when the configuration folder is not usable.
    $folder = Get-SwPurgeConfigFolder
    if (-not (Test-SwPurgeFullPath -Path $folder)) { return '' }
    return (Get-SwPurgeChildPath -Folder $folder -Name 'purge_paths.txt')
}

function Format-SwPurgeSize {
    # A size as text: whole sizes as they are, a part with "at least", nothing counted as "not measured".
    # A size is never a silent 0 when it was not measured.
    param([long]$Bytes, [bool]$Complete = $true)

    if ($Complete) { return [string](Format-SwByteSize -Bytes $Bytes) }
    if ($Bytes -gt 0) { return ('at least ' + [string](Format-SwByteSize -Bytes $Bytes)) }
    return 'not measured'
}

function Get-SwPurgeArtifactsOf {
    # The artifacts of a project, whatever the object looks like.
    param($Project)

    return @(Get-SwPurgeField $Project 'Artifacts' @())
}

function Get-SwPurgeDriveLines {
    # One line "Free space: ..." for the drives of the given paths: a single drive gives the plain value,
    # several give one line each with the drive in brackets, in the order of the letters; no drive letter
    # at all gives the line for the system drive.
    param([string[]]$Paths)

    $letters = New-Object 'System.Collections.Generic.SortedSet[string]'
    foreach ($path in @($Paths)) {
        $match = [regex]::Match([string]$path, '\A([A-Za-z]):')
        if ($match.Success) { [void]$letters.Add($match.Groups[1].Value.ToUpperInvariant()) }
    }
    $lines = New-Object 'System.Collections.Generic.List[string]'
    if ($letters.Count -eq 0) { $lines.Add('Free space: ' + [string](Get-SwFreeSpace)) }
    elseif ($letters.Count -eq 1) { $lines.Add('Free space: ' + [string](Get-SwFreeSpace -Drive ($letters.Min + ':'))) }
    else {
        foreach ($letter in $letters) { $lines.Add('Free space: ' + [string](Get-SwFreeSpace -Drive ($letter + ':')) + ' (' + $letter + ':)') }
    }
    return [string[]]$lines.ToArray()
}

function Format-SwPurgeRow {
    # One row of a list: the cut and padded name, the size and a suffix. Prefix is what the caller puts in
    # front; Format-SwSizeRow reserves 6 cells for it, and a longer prefix takes the rest from the name.
    param([string]$Prefix, [string]$Name, [string]$Size, [string]$Suffix = '')

    $width = 80
    try { $width = [int](Get-SwConsoleSize).Width } catch { $width = 80 }
    $extra = [Math]::Max(0, (Measure-SwDisplayWidth -Text $Prefix) - 6)
    $room = $width - 18 - (Measure-SwDisplayWidth -Text $Suffix) - $extra
    $nameWidth = [Math]::Max(1, [Math]::Min(42, $room))
    $row = Format-SwSizeRow -Name (ConvertTo-SwPurgeText -Text $Name) -Size $Size -Suffix (ConvertTo-SwPurgeText -Text $Suffix) -NameWidth $nameWidth -KeepEnd
    return (ConvertTo-SwPurgeText -Text $Prefix) + $row
}

# ============================================================================
# Help
# ============================================================================

function Show-SwPurgeHelp {
    <#
    .SYNOPSIS
        Writes the help of sw purge to the host. Touches no state and needs no data folder.
    .DESCRIPTION
        Names the standard search folders and whether each exists, but only asks the file system for a
        folder on a fixed drive: a folder on a network drive could make the help wait.
    #>
    Write-SwPurgeLine ''
    Write-SwPurgeLine 'sw purge - Remove build and package folders of old projects'
    Write-SwPurgeLine ''
    Write-SwPurgeLine 'Usage: sw purge [options]'
    Write-SwPurgeLine ''
    Write-SwPurgeLine 'Options:'
    Write-SwPurgeLine '  --list              Only list what could be removed; JSON when the output is redirected'
    Write-SwPurgeLine '  --dry-run           Show the list and the sums; nothing is asked or changed'
    Write-SwPurgeLine '  -p, --paths         Open purge_paths.txt, the list of search folders, in Notepad'
    Write-SwPurgeLine '  -d, --debug         Show diagnostic lines'
    Write-SwPurgeLine '  -h, --help          Show this help'
    Write-SwPurgeLine ''
    Write-SwPurgeLine 'sw purge finds projects (a folder with package.json, Cargo.toml, a .csproj, ...) up to 4 levels below'
    Write-SwPurgeLine 'the search folders and offers their artifacts in a list. Open a project with the right arrow, tick with'
    Write-SwPurgeLine 'the space bar, press A to select all, Enter to continue. Then you are asked once more before anything goes.'
    Write-SwPurgeLine ''
    Write-SwPurgeLine 'What is offered: node_modules, .next, .nuxt, .turbo, .parcel-cache, __pycache__, .pytest_cache,'
    Write-SwPurgeLine '  .venv and venv (only with a pyvenv.cfg), target (Cargo or Maven), bin and obj (a .NET project file),'
    Write-SwPurgeLine '  .gradle (a Gradle file), and build and dist (only with a build script or setup.py).'
    Write-SwPurgeLine 'In a Git repository only what Git ignores and does not track is offered. A repository that cannot be'
    Write-SwPurgeLine 'checked (Git missing, another owner, another version control system) is left alone and counted.'
    Write-SwPurgeLine ''
    Write-SwPurgeLine 'Marks:'
    Write-SwPurgeLine '  recent    a file of the project changed in the last 7 days; select all leaves it out'
    Write-SwPurgeLine '  venv      a Python virtual environment; select all leaves it out'
    Write-SwPurgeLine '  no git    no Git repository, so nothing proves build, dist, bin, obj or target can be made again;'
    Write-SwPurgeLine '            select all leaves it out'
    Write-SwPurgeLine 'Marked artifacts can still be ticked one by one.'
    Write-SwPurgeLine ''
    Write-SwPurgeLine 'Removal is permanent: there is no Recycle Bin and no undo. Nothing is ever removed without an'
    Write-SwPurgeLine 'interactive console; without one sw purge lists and ends with exit code 1.'
    Write-SwPurgeLine ''
    Write-SwPurgeLine 'Standard search folders (used when purge_paths.txt has no entry):'
    foreach ($root in @(Get-SwPurgeDefaultRoots)) {
        $note = ''
        if ([string](Get-SwPurgeDriveType -Path $root) -ceq 'Fixed') {
            $note = '  (not found)'
            try { if ([System.IO.Directory]::Exists($root)) { $note = '  (found)' } }
            catch { $note = '  (not found)' }
        }
        else { $note = '  (not searched: not a fixed drive)' }
        Write-SwPurgeLine ('  ' + $root + $note)
    }
    Write-SwPurgeLine ''
    $file = Get-SwPurgePathsFile
    if ($file.Length -eq 0) { $file = '(the configuration folder is not set)' }
    Write-SwPurgeLine ('Search folder list: ' + $file)
    Write-SwPurgeLine '  One folder per line. As soon as it holds one valid entry, only these folders are searched and the'
    Write-SwPurgeLine '  standard folders are not. Only complete local paths count. Create it with: sw purge --paths'
    Write-SwPurgeLine ''
}

# ============================================================================
# Search folders
# ============================================================================

function Get-SwPurgeSearchPlan {
    # Where to search: the valid entries of purge_paths.txt, or the standard folders when the file is
    # missing, unreadable or has no valid entry. FromFile tells which. A file that cannot be read gives a
    # warning with the file and the reason; the standard folders are used then, which only widens a
    # search and never a removal. Entries are complete local paths without a leftover %.
    param([switch]$Diagnostic)

    $plan = @{ FromFile = $false; Roots = @(Get-SwPurgeDefaultRoots) }
    $folder = Get-SwPurgeConfigFolder
    $file = Get-SwPurgePathsFile
    if ($file.Length -eq 0) {
        Write-SwPurgeMessage -Level Warning -Message ('purge_paths.txt cannot be read: the configuration folder is not set or not a complete path (' + $folder + '). Using the standard folders.') -Diagnostic:$Diagnostic
        return $plan
    }
    $problem = $null
    $entries = New-Object 'System.Collections.Generic.List[string]'
    try {
        if ([System.IO.Directory]::Exists($file)) { throw 'it is a folder' }
        if (-not [System.IO.File]::Exists($file)) { return $plan }
        $bytes = Read-SwListBytes -Path $file
        $lines = @(ConvertFrom-SwListBytes -Bytes $bytes)
        foreach ($line in $lines) {
            if ([string]$line -and ([string]$line).IndexOf([char]0) -ge 0) { throw 'the text holds a NUL character' }
        }
        foreach ($line in $lines) {
            $entry = @(ConvertFrom-SwListEntry -Line ([string]$line))
            if ($entry.Count -eq 0 -or $null -eq $entry[0]) { continue }
            $text = [string]$entry[0]
            if ($text.IndexOf('%') -ge 0 -or -not (Test-SwPurgeFullPath -Path $text)) {
                Write-SwDebug ('purge_paths.txt: entry skipped, it is no complete local path: ' + $text)
                continue
            }
            $entries.Add($text)
        }
    }
    catch { $problem = $_.Exception.Message }
    if ($null -ne $problem) {
        Write-SwPurgeMessage -Level Warning -Message ('purge_paths.txt cannot be read (' + $file + '): ' + $problem + '. Using the standard folders.') -Diagnostic:$Diagnostic
        return $plan
    }
    if ($entries.Count -gt 0) {
        $plan.FromFile = $true
        $plan.Roots = @($entries.ToArray())
    }
    return $plan
}

function Get-SwPurgeSearchRoots {
    <#
    .SYNOPSIS
        The folders to search, one by one: the valid entries of purge_paths.txt, else the standard folders.
    .DESCRIPTION
        Never throws. -Diagnostic sends the warning about an unreadable file to the diagnostic channel.
    #>
    param([switch]$Diagnostic)

    try {
        $plan = Get-SwPurgeSearchPlan -Diagnostic:$Diagnostic
        foreach ($root in @($plan.Roots)) { [string]$root }
    }
    catch {
        Write-SwDebug ('the search folders cannot be determined: ' + $_.Exception.Message)
        foreach ($root in @(Get-SwPurgeDefaultRoots)) { [string]$root }
    }
}

function Get-SwPurgePathsTemplate {
    # The text of a new purge_paths.txt: every line is a comment or empty, so an unchanged file leaves
    # the standard folders in force.
    $lines = New-Object 'System.Collections.Generic.List[string]'
    foreach ($text in @(
            '# Sweepr Purge - Custom Search Paths'
            '#'
            '# sw purge searches the folders listed here for projects. As soon as this file holds one folder,'
            '# only the folders listed here are searched; the standard folders are then left out.'
            '# One folder per line. Lines that start with # are comments; empty lines are ignored.'
            '#'
            '# Forms that are understood:'
            '#   a full path                         C:\Users\Name\Code'
            '#   a path in quotes                    "D:\My Projects"'
            '#   / instead of \                      D:/Work'
            '#   an environment variable in %...%    %USERPROFILE%\Dev'
            '#   ~ for your profile folder           ~\Code'
            '# Only complete local paths on a fixed drive count. Relative paths and network paths are ignored.'
            '#'
            '# The lines below are examples. Remove the # at the start of a line to use it.'
            '#'
            '# C:\Users\Name\Code'
            '# D:\Work'
            '#'
            '# The standard folders (used while this file holds no folder):'
        )) { $lines.Add($text) }
    foreach ($root in @(Get-SwPurgeDefaultRoots)) { $lines.Add('# ' + $root) }
    $lines.Add('')
    return ($lines.ToArray() -join "`r`n")
}

function Edit-SwPurgePaths {
    <#
    .SYNOPSIS
        Creates purge_paths.txt from the template when it is missing and opens it in Notepad.
    .DESCRIPTION
        Throws, with the path and the reason, when the configuration folder is empty or not a complete
        path, when the folder or the file cannot be made, when purge_paths.txt is a folder and when
        Notepad cannot be started. A file that exists is never written to, not even when it is empty or
        a link; it is opened as it is. A new file is made with FileMode.CreateNew and can never replace
        anything. Every path access is literal. Notepad comes from the system folder, not from PATH, and
        gets exactly one argument, the quoted path.
    #>
    $ErrorActionPreference = 'Stop'
    $folder = Get-SwPurgeConfigFolder
    if ($folder.Length -eq 0) { throw 'The configuration folder is not set, so purge_paths.txt has no place.' }
    if (-not (Test-SwPurgeFullPath -Path $folder)) { throw "The configuration folder is not a complete path: $folder" }
    $file = Get-SwPurgePathsFile

    try { [void][System.IO.Directory]::CreateDirectory($folder) }
    catch { throw "Cannot make the folder of purge_paths.txt: $folder ($($_.Exception.Message))" }

    $answer = Get-SwPurgeAttributes -Path $file
    if ($answer.Status -eq 'unknown') { throw "Cannot look at purge_paths.txt: $file" }
    if ($answer.Status -eq 'present' -and (([int]$answer.Attributes -band [int][System.IO.FileAttributes]::Directory) -ne 0)) { throw "purge_paths.txt is a folder, not a file: $file" }
    if ($answer.Status -eq 'missing') {
        $utf8 = New-Object System.Text.UTF8Encoding($true)
        $bytes = [byte[]]($utf8.GetPreamble() + $utf8.GetBytes((Get-SwPurgePathsTemplate)))
        try {
            $stream = [System.IO.File]::Open($file, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            try { $stream.Write($bytes, 0, $bytes.Length) }
            finally { $stream.Dispose() }
        }
        catch [System.IO.IOException] {
            # Made by someone else in the meantime, or a link that points nowhere: whatever is there stays.
            $again = Get-SwPurgeAttributes -Path $file
            if ($again.Status -eq 'missing') { throw "Cannot make purge_paths.txt: $file ($($_.Exception.Message))" }
        }
        catch { throw "Cannot make purge_paths.txt: $file ($($_.Exception.Message))" }
    }

    $system = [string][System.Environment]::SystemDirectory
    if ([string]::IsNullOrEmpty($system)) { $editor = 'notepad.exe' }
    else { $editor = [System.IO.Path]::Combine($system, 'notepad.exe') }
    try { Start-Process -FilePath $editor -ArgumentList @('"' + $file + '"') -Wait }
    catch { throw "Cannot start the editor for purge_paths.txt: $file ($($_.Exception.Message))" }
    Write-SwInfo ('The editor was closed. The folders are read at the start of every run: ' + (ConvertTo-SwPurgeText -Text $file))
}

# ============================================================================
# Console seams
# ============================================================================

function Test-SwPurgeListAsJson {
    # True when --list writes JSON: the standard output goes to a file or a pipe.
    return [bool](Test-SwOutputRedirected)
}

function Read-SwPurgeKey {
    # One key press without echo: VirtualKeyCode and Character. Throws without a console (input redirected).
    $key = [System.Console]::ReadKey($true)
    return [pscustomobject]@{ VirtualKeyCode = [int]$key.Key; Character = [char]$key.KeyChar }
}

function Clear-SwPurgeInputBuffer {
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

function Set-SwPurgeCtrlCInput {
    # Ctrl+C as a key press instead of an abort of the whole script, so that a removal is never cut in the
    # middle. Without a console this does nothing. Never throws.
    param([bool]$Enabled)

    try { [System.Console]::TreatControlCAsInput = $Enabled }
    catch { $null = $_ }
}

function Test-SwPurgeCtrlCPressed {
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
# Lists
# ============================================================================

function Get-SwPurgeNotices {
    # The lines that tell what the preview could not do: unfinished search, candidates that could not be
    # checked, folders that were not searched, an unreadable whitelist. Empty when all is whole.
    param($Preview)

    $lines = New-Object 'System.Collections.Generic.List[string]'
    $skipped = [int](Get-SwPurgeField $Preview 'SkippedUnverified' 0)
    $unsearched = [int](Get-SwPurgeField $Preview 'UnsearchedFolders' 0)
    $timedOut = $false
    foreach ($root in @(Get-SwPurgeField $Preview 'Roots' @())) {
        if ([bool](Get-SwPurgeField $root 'TimedOut' $false)) { $timedOut = $true }
    }
    if ($timedOut -or -not [bool](Get-SwPurgeField $Preview 'SizeComplete' $true)) {
        $lines.Add('The result is incomplete: a time limit was reached or a size could not be measured fully.')
    }
    if ($skipped -gt 0) {
        $lines.Add("$skipped candidates were not offered because they could not be checked completely (Git not found or failed, for example a repository of another user; another version control system; an online-only file; a tree that is too large or not readable).")
    }
    if ($unsearched -gt 0) {
        $lines.Add("$unsearched folders were not searched (not readable, or a link such as a cloud placeholder).")
    }
    if ([bool](Get-SwPurgeField $Preview 'WhitelistUnreadable' $false)) {
        $lines.Add('The whitelist cannot be read, so nothing is offered.')
    }
    return [string[]]$lines.ToArray()
}

function Show-SwPurgeList {
    <#
    .SYNOPSIS
        Writes the list of a preview as text on the host: every project and every artifact, then the sums.
    .DESCRIPTION
        Nothing is folded or left out. Marks: recent (also for a project whose check was not finished),
        venv, no git. The sums are "select all" (what the menu's A key would tick) and everything. Search
        folders that were not searched or that purge_paths.txt names and that do not exist are listed;
        standard folders that do not exist are not. Asks nothing, removes nothing, writes no file.
    #>
    param([Parameter(Mandatory = $true)]$Preview)

    $projects = @(Get-SwPurgeField $Preview 'Projects' @())
    $roots = @(Get-SwPurgeField $Preview 'Roots' @())
    $defaults = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($item in @(Get-SwPurgeDefaultRoots)) {
        $folder = ConvertTo-SwPurgeFolder -Path ([string]$item)
        if ($null -ne $folder) { [void]$defaults.Add($folder) }
    }

    Write-SwPurgeLine ''
    Write-SwPurgeLine ('Purge - ' + $roots.Count + ' search folders')
    foreach ($root in $roots) {
        $path = [string](Get-SwPurgeField $root 'Path' '')
        $exists = [bool](Get-SwPurgeField $root 'Exists' $true)
        $searched = [bool](Get-SwPurgeField $root 'Searched' $true)
        if ($exists -and -not $searched) { Write-SwPurgeLine ('  Not searched: ' + $path + ' (a link, below a link, not on a fixed drive or not readable)') }
        elseif (-not $exists) {
            $folder = ConvertTo-SwPurgeFolder -Path $path
            if ($null -eq $folder -or -not $defaults.Contains($folder)) { Write-SwPurgeLine ('  Not found: ' + $path) }
        }
        if ([bool](Get-SwPurgeField $root 'TimedOut' $false)) { Write-SwPurgeLine ('  Time limit reached: ' + $path) }
    }
    Write-SwPurgeLine ''

    if ($projects.Count -eq 0) {
        Write-SwPurgeLine 'No removable artifacts found.'
    }
    $artifactCount = 0
    foreach ($project in $projects) {
        $artifacts = @(Get-SwPurgeArtifactsOf -Project $project)
        $artifactCount += $artifacts.Count
        $recent = [bool](Get-SwPurgeField $project 'Recent' $false)
        $suffix = '  ' + $artifacts.Count + ' artifacts'
        if ($recent) {
            $suffix += '  recent'
            if ([string](Get-SwPurgeField $project 'RecentReason' '') -ceq 'unverified') { $suffix += ' (not fully checked)' }
        }
        $size = Format-SwPurgeSize -Bytes ([long](Get-SwPurgeField $project 'TotalBytes' 0)) -Complete ([bool](Get-SwPurgeField $project 'SizeComplete' $true))
        Write-Host (Format-SwPurgeRow -Prefix '' -Name ([string](Get-SwPurgeField $project 'DisplayPath' (Get-SwPurgeField $project 'Path' ''))) -Size $size -Suffix $suffix)
        foreach ($artifact in $artifacts) {
            $mark = ''
            if ([bool](Get-SwPurgeField $artifact 'VirtualEnv' $false)) { $mark += '  venv' }
            if ([bool](Get-SwPurgeField $artifact 'NoGit' $false)) { $mark += '  no git' }
            $artifactSize = Format-SwPurgeSize -Bytes ([long](Get-SwPurgeField $artifact 'SizeBytes' 0)) -Complete ([bool](Get-SwPurgeField $artifact 'SizeComplete' $true))
            Write-Host (Format-SwPurgeRow -Prefix '    ' -Name ([string](Get-SwPurgeField $artifact 'RelativePath' (Get-SwPurgeField $artifact 'Name' ''))) -Size $artifactSize -Suffix $mark)
        }
    }

    if ($projects.Count -gt 0) {
        $selectCount = 0
        foreach ($project in $projects) {
            foreach ($artifact in @(Get-SwPurgeArtifactsOf -Project $project)) {
                if ([bool](Get-SwPurgeField $artifact 'SelectedByDefault' $false)) { $selectCount++ }
            }
        }
        $whole = [bool](Get-SwPurgeField $Preview 'SizeComplete' $true)
        Write-SwPurgeLine ''
        Write-SwPurgeLine ("Select all: $selectCount artifacts, " + (Format-SwPurgeSize -Bytes ([long](Get-SwPurgeField $Preview 'SelectAllBytes' 0)) -Complete $whole))
        Write-SwPurgeLine ("Total: $artifactCount artifacts in " + $projects.Count + ' projects, ' + (Format-SwPurgeSize -Bytes ([long](Get-SwPurgeField $Preview 'TotalBytes' 0)) -Complete $whole))
    }

    $notices = @(Get-SwPurgeNotices -Preview $Preview)
    if ($notices.Count -gt 0) {
        Write-SwPurgeLine ''
        foreach ($line in $notices) { Write-SwPurgeLine $line }
    }
    Write-SwPurgeLine ''
}

function ConvertTo-SwPurgeJsonString {
    # A JSON string literal: quotes and backslashes escaped, every control character and every character
    # outside ASCII as \uXXXX (so that no console code page changes a name), surrogate pairs one unit at a
    # time.
    param([AllowNull()][string]$Text)

    if ($null -eq $Text) { return 'null' }
    $builder = New-Object System.Text.StringBuilder
    [void]$builder.Append('"')
    foreach ($char in $Text.ToCharArray()) {
        $code = [int]$char
        if ($code -eq 34) { [void]$builder.Append('\"') }
        elseif ($code -eq 92) { [void]$builder.Append('\\') }
        elseif ($code -lt 32 -or $code -gt 126) { [void]$builder.Append('\u' + $code.ToString('x4', [System.Globalization.CultureInfo]::InvariantCulture)) }
        else { [void]$builder.Append($char) }
    }
    [void]$builder.Append('"')
    return $builder.ToString()
}

function ConvertTo-SwPurgeJsonBool {
    param([bool]$Value)

    if ($Value) { return 'true' }
    return 'false'
}

function ConvertTo-SwPurgeJsonNumber {
    param([long]$Value)

    return $Value.ToString([System.Globalization.CultureInfo]::InvariantCulture)
}

function ConvertTo-SwPurgeListJson {
    <#
    .SYNOPSIS
        The JSON text of a preview, as one string holding one object. Writes nothing.
    .DESCRIPTION
        Keys in a fixed order. Numbers are numbers, flags are true and false, sizes that were not measured
        have size_bytes null. Single projects, artifacts and roots stay arrays. The text is ASCII only.
    #>
    param([Parameter(Mandatory = $true)]$Preview)

    $roots = New-Object 'System.Collections.Generic.List[string]'
    foreach ($root in @(Get-SwPurgeField $Preview 'Roots' @())) {
        $roots.Add('{"path":' + (ConvertTo-SwPurgeJsonString ([string](Get-SwPurgeField $root 'Path' ''))) +
            ',"exists":' + (ConvertTo-SwPurgeJsonBool ([bool](Get-SwPurgeField $root 'Exists' $true))) +
            ',"searched":' + (ConvertTo-SwPurgeJsonBool ([bool](Get-SwPurgeField $root 'Searched' $true))) +
            ',"timed_out":' + (ConvertTo-SwPurgeJsonBool ([bool](Get-SwPurgeField $root 'TimedOut' $false))) + '}')
    }

    $projects = New-Object 'System.Collections.Generic.List[string]'
    foreach ($project in @(Get-SwPurgeField $Preview 'Projects' @())) {
        $artifacts = New-Object 'System.Collections.Generic.List[string]'
        foreach ($artifact in @(Get-SwPurgeArtifactsOf -Project $project)) {
            $bytes = [long](Get-SwPurgeField $artifact 'SizeBytes' 0)
            $whole = [bool](Get-SwPurgeField $artifact 'SizeComplete' $true)
            $number = 'null'
            if ($whole -or $bytes -gt 0) { $number = ConvertTo-SwPurgeJsonNumber $bytes }
            $artifacts.Add('{"name":' + (ConvertTo-SwPurgeJsonString ([string](Get-SwPurgeField $artifact 'Name' ''))) +
                ',"path":' + (ConvertTo-SwPurgeJsonString ([string](Get-SwPurgeField $artifact 'Path' ''))) +
                ',"relative_path":' + (ConvertTo-SwPurgeJsonString ([string](Get-SwPurgeField $artifact 'RelativePath' ''))) +
                ',"project_path":' + (ConvertTo-SwPurgeJsonString ([string](Get-SwPurgeField $artifact 'ProjectPath' ''))) +
                ',"virtual_env":' + (ConvertTo-SwPurgeJsonBool ([bool](Get-SwPurgeField $artifact 'VirtualEnv' $false))) +
                ',"no_git":' + (ConvertTo-SwPurgeJsonBool ([bool](Get-SwPurgeField $artifact 'NoGit' $false))) +
                ',"size":' + (ConvertTo-SwPurgeJsonString (Format-SwPurgeSize -Bytes $bytes -Complete $whole)) +
                ',"size_bytes":' + $number +
                ',"size_complete":' + (ConvertTo-SwPurgeJsonBool $whole) +
                ',"selected_by_default":' + (ConvertTo-SwPurgeJsonBool ([bool](Get-SwPurgeField $artifact 'SelectedByDefault' $false))) + '}')
        }
        $bytes = [long](Get-SwPurgeField $project 'TotalBytes' 0)
        $whole = [bool](Get-SwPurgeField $project 'SizeComplete' $true)
        $number = 'null'
        if ($whole -or $bytes -gt 0) { $number = ConvertTo-SwPurgeJsonNumber $bytes }
        $reason = Get-SwPurgeField $project 'RecentReason' $null
        $reasonText = 'null'
        if ($null -ne $reason -and ([string]$reason).Length -gt 0) { $reasonText = ConvertTo-SwPurgeJsonString ([string]$reason) }
        $projects.Add('{"name":' + (ConvertTo-SwPurgeJsonString ([string](Get-SwPurgeField $project 'Name' ''))) +
            ',"path":' + (ConvertTo-SwPurgeJsonString ([string](Get-SwPurgeField $project 'Path' ''))) +
            ',"display_path":' + (ConvertTo-SwPurgeJsonString ([string](Get-SwPurgeField $project 'DisplayPath' ''))) +
            ',"marker":' + (ConvertTo-SwPurgeJsonString ([string](Get-SwPurgeField $project 'Marker' ''))) +
            ',"recent":' + (ConvertTo-SwPurgeJsonBool ([bool](Get-SwPurgeField $project 'Recent' $false))) +
            ',"recent_reason":' + $reasonText +
            ',"size":' + (ConvertTo-SwPurgeJsonString (Format-SwPurgeSize -Bytes $bytes -Complete $whole)) +
            ',"size_bytes":' + $number +
            ',"size_complete":' + (ConvertTo-SwPurgeJsonBool $whole) +
            ',"artifacts":[' + ($artifacts.ToArray() -join ',') + ']}')
    }

    return ('{"complete":' + (ConvertTo-SwPurgeJsonBool ([bool](Get-SwPurgeField $Preview 'Complete' $true))) +
        ',"size_complete":' + (ConvertTo-SwPurgeJsonBool ([bool](Get-SwPurgeField $Preview 'SizeComplete' $true))) +
        ',"skipped_unverified":' + (ConvertTo-SwPurgeJsonNumber ([long](Get-SwPurgeField $Preview 'SkippedUnverified' 0))) +
        ',"unsearched_folders":' + (ConvertTo-SwPurgeJsonNumber ([long](Get-SwPurgeField $Preview 'UnsearchedFolders' 0))) +
        ',"total_bytes":' + (ConvertTo-SwPurgeJsonNumber ([long](Get-SwPurgeField $Preview 'TotalBytes' 0))) +
        ',"select_all_bytes":' + (ConvertTo-SwPurgeJsonNumber ([long](Get-SwPurgeField $Preview 'SelectAllBytes' 0))) +
        ',"roots":[' + ($roots.ToArray() -join ',') + ']' +
        ',"projects":[' + ($projects.ToArray() -join ',') + ']}')
}

# ============================================================================
# Selection menu
# ============================================================================

function Select-SwPurgeArtifacts {
    <#
    .SYNOPSIS
        A menu of the projects with folding artifacts. Gives the ticked artifact objects, or nothing.
    .DESCRIPTION
        Start: nothing ticked, every project folded, the mark on the first row. Keys: Up and Down move the
        mark (no wrap), Page Up and Page Down go a page of 12 rows, Right unfolds a project, Left folds it
        (on an artifact row: folds the project and puts the mark on it), Space ticks (a project row ticks
        or unticks its artifacts except venv and no git ones; an artifact row ticks that one), A ticks
        what "select all" means (not recent, not venv, not no git), Enter ends with the ticked artifacts
        when there are any, Escape and Q end with nothing. The input buffer is cleared before the first
        screen, so keys pressed during the search tick nothing. Every key redraws the whole screen. A key
        that cannot be read (input redirected) ends the menu with nothing.
        The result is in the order of the projects, then of the relative paths.
    #>
    param(
        [object[]]$Projects,
        [string[]]$Notices = @()
    )

    $ErrorActionPreference = 'Stop'
    $list = @($Projects | Where-Object { $null -ne $_ })
    if ($list.Count -eq 0) { return }
    $pageSize = 12
    Clear-SwPurgeInputBuffer

    $artifactsOf = @()
    $ticks = @()
    $open = @()
    foreach ($project in $list) {
        $items = @(Get-SwPurgeArtifactsOf -Project $project)
        $artifactsOf += , $items
        $ticks += , (New-Object 'bool[]' $items.Count)
        $open += $false
    }

    $mark = 0
    $result = @()
    $hidden = $false
    try {
        try { [System.Console]::CursorVisible = $false; $hidden = $true }
        catch { $null = $_ }
        while ($true) {
            # The rows that are visible now.
            $rows = New-Object 'System.Collections.Generic.List[object]'
            for ($p = 0; $p -lt $list.Count; $p++) {
                $rows.Add(@{ Project = $p; Artifact = -1 })
                if ($open[$p]) {
                    for ($a = 0; $a -lt $artifactsOf[$p].Count; $a++) { $rows.Add(@{ Project = $p; Artifact = $a }) }
                }
            }
            if ($mark -ge $rows.Count) { $mark = $rows.Count - 1 }
            if ($mark -lt 0) { $mark = 0 }
            $pages = [Math]::Max(1, [int][Math]::Ceiling($rows.Count / [double]$pageSize))
            $page = [int][Math]::Floor($mark / $pageSize)

            # The screen.
            Clear-Host
            foreach ($line in @($Notices)) { Write-SwPurgeLine $line }
            Write-SwPurgeLine 'Up/Down move  Right/Left open/close  Space tick  A select all  Enter delete ticked  Esc quit'
            Write-SwPurgeLine ''
            $first = $page * $pageSize
            $last = [Math]::Min($rows.Count, $first + $pageSize) - 1
            for ($r = $first; $r -le $last; $r++) {
                $row = $rows[$r]
                $p = [int]$row.Project
                $project = $list[$p]
                $pointer = ' '
                if ($r -eq $mark) { $pointer = '>' }
                $items = $artifactsOf[$p]
                if ($row.Artifact -lt 0) {
                    $count = 0
                    foreach ($flag in $ticks[$p]) { if ($flag) { $count++ } }
                    $box = '[ ]'
                    if ($count -gt 0 -and $count -lt $items.Count) { $box = '[~]' }
                    elseif ($count -gt 0) { $box = '[x]' }
                    $fold = '+'
                    if ($open[$p]) { $fold = '-' }
                    $suffix = '  (' + $count + ' of ' + $items.Count + ')'
                    if ([bool](Get-SwPurgeField $project 'Recent' $false)) {
                        $suffix += '  recent'
                        if ([string](Get-SwPurgeField $project 'RecentReason' '') -ceq 'unverified') { $suffix += ' (not fully checked)' }
                    }
                    $size = Format-SwPurgeSize -Bytes ([long](Get-SwPurgeField $project 'TotalBytes' 0)) -Complete ([bool](Get-SwPurgeField $project 'SizeComplete' $true))
                    $name = [string](Get-SwPurgeField $project 'DisplayPath' (Get-SwPurgeField $project 'Path' ''))
                    Write-Host (Format-SwPurgeRow -Prefix ($pointer + ' ' + $box + ' ' + $fold + ' ') -Name $name -Size $size -Suffix $suffix)
                }
                else {
                    $artifact = $items[[int]$row.Artifact]
                    $box = '[ ]'
                    if ($ticks[$p][[int]$row.Artifact]) { $box = '[x]' }
                    $suffix = ''
                    if ([bool](Get-SwPurgeField $artifact 'VirtualEnv' $false)) { $suffix += '  venv' }
                    if ([bool](Get-SwPurgeField $artifact 'NoGit' $false)) { $suffix += '  no git' }
                    $size = Format-SwPurgeSize -Bytes ([long](Get-SwPurgeField $artifact 'SizeBytes' 0)) -Complete ([bool](Get-SwPurgeField $artifact 'SizeComplete' $true))
                    $name = [string](Get-SwPurgeField $artifact 'RelativePath' (Get-SwPurgeField $artifact 'Name' ''))
                    Write-Host (Format-SwPurgeRow -Prefix ($pointer + '   ' + $box + ' ') -Name $name -Size $size -Suffix $suffix)
                }
            }
            Write-SwPurgeLine ''
            $chosen = 0
            $inProjects = 0
            $bytes = [long]0
            $whole = $true
            for ($p = 0; $p -lt $list.Count; $p++) {
                $any = $false
                for ($a = 0; $a -lt $artifactsOf[$p].Count; $a++) {
                    if (-not $ticks[$p][$a]) { continue }
                    $any = $true
                    $chosen++
                    $bytes += [long](Get-SwPurgeField $artifactsOf[$p][$a] 'SizeBytes' 0)
                    if (-not [bool](Get-SwPurgeField $artifactsOf[$p][$a] 'SizeComplete' $true)) { $whole = $false }
                }
                if ($any) { $inProjects++ }
            }
            if ($chosen -gt 0) { Write-SwPurgeLine ('Selected: ' + $chosen + ' artifacts in ' + $inProjects + ' projects (' + (Format-SwPurgeSize -Bytes $bytes -Complete $whole) + ')') }
            Write-SwPurgeLine ('Page ' + ($page + 1) + ' of ' + $pages + ' (' + $list.Count + ' projects)')

            # The next key.
            try { $key = Read-SwPurgeKey }
            catch { return }
            $code = [int](Get-SwPurgeField $key 'VirtualKeyCode' 0)
            $character = [char](Get-SwPurgeField $key 'Character' ([char]0))
            $current = $rows[$mark]
            $p = [int]$current.Project

            if ($code -eq 38) { if ($mark -gt 0) { $mark-- } }
            elseif ($code -eq 40) { if ($mark -lt $rows.Count - 1) { $mark++ } }
            elseif ($code -eq 33) { $mark = [Math]::Max(0, $page - 1) * $pageSize }
            elseif ($code -eq 34) { $mark = [Math]::Min($pages - 1, $page + 1) * $pageSize }
            elseif ($code -eq 39) { if ($current.Artifact -lt 0) { $open[$p] = $true } }
            elseif ($code -eq 37) {
                if ($current.Artifact -ge 0) {
                    $open[$p] = $false
                    for ($r = 0; $r -lt $rows.Count; $r++) { if ($rows[$r].Project -eq $p -and $rows[$r].Artifact -lt 0) { $mark = $r; break } }
                }
                elseif ($open[$p]) { $open[$p] = $false }
            }
            elseif ($code -eq 32) {
                if ($current.Artifact -ge 0) { $ticks[$p][[int]$current.Artifact] = -not $ticks[$p][[int]$current.Artifact] }
                else {
                    $any = $false
                    foreach ($flag in $ticks[$p]) { if ($flag) { $any = $true } }
                    if ($any) { for ($a = 0; $a -lt $ticks[$p].Count; $a++) { $ticks[$p][$a] = $false } }
                    else {
                        for ($a = 0; $a -lt $artifactsOf[$p].Count; $a++) {
                            $artifact = $artifactsOf[$p][$a]
                            if (-not [bool](Get-SwPurgeField $artifact 'VirtualEnv' $false) -and -not [bool](Get-SwPurgeField $artifact 'NoGit' $false)) { $ticks[$p][$a] = $true }
                        }
                    }
                }
            }
            elseif ($code -eq 13) {
                $any = $false
                foreach ($line in $ticks) { foreach ($flag in $line) { if ($flag) { $any = $true } } }
                if ($any) {
                    $picked = New-Object 'System.Collections.Generic.List[object]'
                    for ($q = 0; $q -lt $list.Count; $q++) {
                        $ordered = New-Object 'System.Collections.Generic.List[object]'
                        for ($a = 0; $a -lt $artifactsOf[$q].Count; $a++) { if ($ticks[$q][$a]) { $ordered.Add($artifactsOf[$q][$a]) } }
                        $ordered.Sort([System.Comparison[object]]{ param($x, $y) [string]::Compare([string](Get-SwPurgeField $x 'RelativePath' ''), [string](Get-SwPurgeField $y 'RelativePath' ''), [System.StringComparison]::OrdinalIgnoreCase) })
                        foreach ($item in $ordered) { $picked.Add($item) }
                    }
                    $result = $picked.ToArray()
                    break
                }
            }
            elseif ($code -eq 27 -or [char]::ToLowerInvariant($character) -ceq 'q') { break }
            elseif ([char]::ToLowerInvariant($character) -ceq 'a') {
                $target = @()
                $allTicked = $true
                for ($q = 0; $q -lt $list.Count; $q++) {
                    for ($a = 0; $a -lt $artifactsOf[$q].Count; $a++) {
                        if ([bool](Get-SwPurgeField $artifactsOf[$q][$a] 'SelectedByDefault' $false)) {
                            $target += , @($q, $a)
                            if (-not $ticks[$q][$a]) { $allTicked = $false }
                        }
                    }
                }
                if ($target.Count -gt 0) {
                    if ($allTicked) {
                        foreach ($line in $ticks) { for ($a = 0; $a -lt $line.Count; $a++) { $line[$a] = $false } }
                    }
                    else { foreach ($pair in $target) { $ticks[[int]$pair[0]][[int]$pair[1]] = $true } }
                }
            }
        }
    }
    finally {
        if ($hidden) {
            try { [System.Console]::CursorVisible = $true }
            catch { $null = $_ }
        }
    }
    foreach ($item in $result) { $item }
}

# ============================================================================
# Removal
# ============================================================================

function Test-SwPurgeGuard {
    <#
    .SYNOPSIS
        The last check of one artifact, right before it is removed. Gives one [bool], $true only when all hold.
    .DESCRIPTION
        The artifact is found by its path in $script:SwPurgeGuardArtifacts, which Remove-SwPurgeArtifacts
        fills; a path that is not there, an empty path and a missing table give $false. Everything is read
        fresh, nothing is taken from the search: the identity of the folder and its parents is still the
        one of the search; it is still a folder without a link, directly in its project folder, and the
        project file and the proof of its kind are still there; the repository state is the same as in the
        search (a repository that appeared or went away is a reason to refuse) and, inside a repository,
        Git still ignores the artifact and tracks nothing in it; a new walk finds no .git and no link
        other than a junction. Any doubt, error or timeout gives $false. Never throws.
    #>
    param([string]$Path)

    try {
        if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
        $table = $null
        try { $table = $script:SwPurgeGuardArtifacts }
        catch { return $false }
        if ($null -eq $table -or $table -isnot [System.Collections.IDictionary]) { return $false }
        $artifact = $null
        foreach ($key in @($table.Keys)) {
            if ([string]::Equals([string]$key, $Path, [System.StringComparison]::OrdinalIgnoreCase)) { $artifact = $table[$key]; break }
        }
        if ($null -eq $artifact) { return $false }

        $artifactPath = [string](Get-SwPurgeField $artifact 'Path' '')
        $projectPath = [string](Get-SwPurgeField $artifact 'ProjectPath' '')
        $name = [string](Get-SwPurgeField $artifact 'Name' '')
        if ($artifactPath.Length -eq 0 -or $projectPath.Length -eq 0 -or $name.Length -eq 0) { return $false }

        # Identity: the folder was not exchanged since the search.
        if (-not (Test-SwFileOpsExactTrue (Test-SwPathSnapshot -Snapshot (Get-SwPurgeField $artifact 'Snapshot')))) { return $false }

        # Kind: still a folder, no link, directly in the project folder, with the proof of its name.
        if (-not [System.IO.Directory]::Exists($artifactPath)) { return $false }
        if (Test-SwReparsePoint -Path $artifactPath) { return $false }
        if (-not (Test-SwPurgeSameFolder -Left ([System.IO.Path]::GetDirectoryName($artifactPath)) -Right $projectPath)) { return $false }
        if (-not [string]::Equals([System.IO.Path]::GetFileName($artifactPath), $name, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
        if (-not [regex]::IsMatch($name, '\A[\x20-\x7E]+\z')) { return $false }
        $row = (Get-SwPurgeArtifactTable)[$name.ToLowerInvariant()]
        if ($null -eq $row) { return $false }
        $facts = Get-SwPurgeProjectFacts -Path $projectPath
        if ($null -eq $facts) { return $false }
        if ($null -eq (Get-SwPurgeMarkerName -Facts $facts)) { return $false }
        if (-not (Test-SwPurgeArtifactProof -Facts $facts -Proof ([string]$row.Proof) -ArtifactPath $artifactPath)) { return $false }

        # Git: asked again, nothing is taken over from the search.
        $state = Get-SwPurgeRepositoryState -ProjectPath $projectPath
        if ($state -ceq 'blocked') { return $false }
        $inRepository = ($state -ceq 'git')
        if ($inRepository -ne [bool](Get-SwPurgeField $artifact 'InRepository' $false)) { return $false }
        if ($inRepository) {
            $verdict = Get-SwPurgeGitVerdict -ProjectPath $projectPath -Names @($name)
            if ([string]$verdict[$name] -cne 'offer') { return $false }
        }

        # Content: a fresh complete walk.
        $tree = Get-SwPurgeTreeInfo -Path $artifactPath
        if ([string]$tree.Status -cne 'clean') { return $false }
        return $true
    }
    catch {
        Write-SwDebug ('the guard refused: ' + $_.Exception.Message)
        return $false
    }
}

function Remove-SwPurgeArtifacts {
    <#
    .SYNOPSIS
        Removes the chosen artifacts for good, one Remove-SwItem call each, and writes the progress.
    .DESCRIPTION
        In the dry-run state it calls no helper at all and says that nothing was removed. This function
        never changes the dry-run state; only Invoke-SwPurgeMain does, after the answer y. In a real run it
        fills $script:SwPurgeGuardArtifacts, resets the counters, switches Ctrl+C to a key press for the
        time of the loop, and for each artifact in the order of the selection asks whether Ctrl+C was
        pressed (then the rest is not started) and calls Remove-SwItem with the full path, the relative
        path as description and a guard that asks Test-SwPurgeGuard for the path it is given. A refusal
        or an error counts as "not removed" and the loop goes on. The helper counts what it removed; the
        numbers for the summary are left in $script:SwPurgeRunResult. Nothing goes to the pipeline.
    #>
    param(
        [object[]]$Artifacts,
        [object[]]$Projects
    )

    $ErrorActionPreference = 'Stop'
    if (Test-SwDryRunMode) {
        Write-SwInfo 'Dry run: nothing was removed.'
        return
    }

    $chosen = @($Artifacts | Where-Object { $null -ne $_ })
    $table = New-Object System.Collections.Hashtable ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($artifact in $chosen) { $table[[string](Get-SwPurgeField $artifact 'Path' '')] = $artifact }

    $display = New-Object 'System.Collections.Generic.Dictionary[string,string]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($project in @($Projects)) {
        if ($null -eq $project) { continue }
        foreach ($artifact in @(Get-SwPurgeArtifactsOf -Project $project)) {
            $display[[string](Get-SwPurgeField $artifact 'Path' '')] = [string](Get-SwPurgeField $project 'DisplayPath' (Get-SwPurgeField $project 'Path' ''))
        }
    }

    $run = @{ Tried = (New-Object 'System.Collections.Generic.List[string]'); NotRemoved = 0; NotStarted = 0; Aborted = $false }
    $script:SwPurgeRunResult = $run
    $script:SwPurgeGuardArtifacts = $table
    try {
        Reset-SwCleanupStats
        Set-SwPurgeCtrlCInput -Enabled $true
        $currentProject = $null
        foreach ($artifact in $chosen) {
            if ($run.Aborted) { $run.NotStarted++; continue }
            if (Test-SwPurgeCtrlCPressed) {
                $run.Aborted = $true
                $run.NotStarted++
                continue
            }
            $path = [string](Get-SwPurgeField $artifact 'Path' '')
            $description = [string](Get-SwPurgeField $artifact 'RelativePath' $path)
            $head = $path
            if ($display.ContainsKey($path)) { $head = $display[$path] }
            if ($null -eq $currentProject -or $head -cne $currentProject) {
                $currentProject = $head
                Write-SwPurgeLine ''
                Write-SwPurgeLine $head
            }
            $run.Tried.Add($path)
            $removed = $false
            try {
                $answer = @(Remove-SwItem -Path $path -Description $description -Guard { param($p) Test-SwPurgeGuard -Path $p })
                $removed = ($answer.Count -eq 1 -and $answer[0] -is [bool] -and $answer[0])
            }
            catch { Write-SwDebug ('removal failed: ' + $_.Exception.Message) }
            if (-not $removed) {
                $run.NotRemoved++
                Write-SwPurgeMessage -Level Warning -Message ('Not removed: ' + $description + ' (refused or failed; the operations log has the reason)')
            }
        }
    }
    finally {
        $script:SwPurgeGuardArtifacts = $null
        Set-SwPurgeCtrlCInput -Enabled $false
    }
}

# ============================================================================
# The run
# ============================================================================

function Show-SwPurgeConfirmation {
    # What will be removed, by project, and the question. Gives $true only for the answer y or Y.
    param([object[]]$Selection, [object[]]$Projects)

    $owner = New-Object 'System.Collections.Generic.Dictionary[string,object]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($project in @($Projects)) {
        if ($null -eq $project) { continue }
        foreach ($artifact in @(Get-SwPurgeArtifactsOf -Project $project)) { $owner[[string](Get-SwPurgeField $artifact 'Path' '')] = $project }
    }

    Write-SwPurgeLine ''
    Write-SwPurgeLine 'These artifacts will be removed permanently (no Recycle Bin, cannot be undone):'
    $currentName = $null
    $bytes = [long]0
    $whole = $true
    $count = 0
    foreach ($artifact in @($Selection)) {
        $path = [string](Get-SwPurgeField $artifact 'Path' '')
        $project = $null
        $head = [string](Get-SwPurgeField $artifact 'ProjectPath' $path)
        $recent = $false
        if ($owner.ContainsKey($path)) {
            $project = $owner[$path]
            $head = [string](Get-SwPurgeField $project 'DisplayPath' (Get-SwPurgeField $project 'Path' $head))
            $recent = [bool](Get-SwPurgeField $project 'Recent' $false)
        }
        if ($null -eq $currentName -or $head -cne $currentName) {
            $currentName = $head
            $line = $head
            if ($recent) { $line += '  recent' }
            Write-SwPurgeLine $line
        }
        $mark = ''
        if ([bool](Get-SwPurgeField $artifact 'VirtualEnv' $false)) { $mark += '  venv' }
        if ([bool](Get-SwPurgeField $artifact 'NoGit' $false)) { $mark += '  no git' }
        if ($recent) { $mark += '  recent' }
        $size = [long](Get-SwPurgeField $artifact 'SizeBytes' 0)
        $complete = [bool](Get-SwPurgeField $artifact 'SizeComplete' $true)
        $bytes += $size
        if (-not $complete) { $whole = $false }
        $count++
        Write-Host (Format-SwPurgeRow -Prefix '    ' -Name ([string](Get-SwPurgeField $artifact 'RelativePath' (Get-SwPurgeField $artifact 'Name' ''))) -Size (Format-SwPurgeSize -Bytes $size -Complete $complete) -Suffix $mark)
    }
    Write-SwPurgeLine ''
    Write-SwPurgeLine ("Total: $count artifacts, " + (Format-SwPurgeSize -Bytes $bytes -Complete $whole))
    Write-SwPurgeLine ''

    Clear-SwPurgeInputBuffer
    $answer = Read-Host 'Remove these artifacts permanently? Type y to confirm, anything else cancels'
    if ($null -eq $answer) { return $false }
    $text = ([string]$answer).Trim()
    return ($text -ceq 'y' -or $text -ceq 'Y')
}

function Show-SwPurgeSummary {
    # The frame at the end of a real run, from the counters of the removal helper and the run record.
    param([object[]]$Tried, [int]$NotRemoved, [int]$NotStarted, [bool]$Aborted)

    $stats = Get-SwCleanupStats
    $details = New-Object 'System.Collections.Generic.List[string]'
    $files = [int](Get-SwPurgeField $stats 'FilesCleaned' 0)
    if ($files -gt 0) {
        $details.Add("Removed: $files artifacts (" + [string](Format-SwByteSize -Bytes (([long](Get-SwPurgeField $stats 'TotalSizeKB' 0)) * 1024)) + ')')
    }
    else { $details.Add('Nothing was removed.') }
    if ($NotRemoved -gt 0) { $details.Add("Not removed: $NotRemoved artifacts (refused or failed; see the operations log)") }
    if ($Aborted) { $details.Add("Stopped with Ctrl+C: $NotStarted artifacts were not started.") }
    foreach ($line in @(Get-SwPurgeDriveLines -Paths @($Tried | ForEach-Object { [string]$_ }))) { $details.Add($line) }
    Show-SwResultFrame -Heading 'Purge complete' -Details ([string[]]$details.ToArray())
}

function Invoke-SwPurgeMain {
    <#
    .SYNOPSIS
        Works through the options in a fixed order and gives the exit code as one [int].
    .DESCRIPTION
        Order: debug mode, help (nothing else happens), --paths (an editor, no search), --list, then the
        run. From the start of --list and of a run the dry-run state is on; only after the answer y does
        this function switch it off, directly around the removal, and it is on again afterwards in every
        case. A run needs an interactive console: without one it lists, says so and gives 1. In JSON
        mode (--list with the output redirected) the JSON text is left in $script:SwPurgeListJson for the
        script head to write, and nothing else goes to standard output. Never throws.
    #>
    param(
        [bool]$DryRun = $false,
        [bool]$List = $false,
        [bool]$Paths = $false,
        [bool]$DebugMode = $false,
        [bool]$ShowHelp = $false
    )

    $ErrorActionPreference = 'Stop'
    $script:SwPurgeListJson = $null
    $script:SwPurgeRunResult = $null
    $asJson = $false
    try {
        if ($DebugMode) { $null = Enable-SwDebugMode }
        if ($ShowHelp) {
            Show-SwPurgeHelp
            return 0
        }
        if ($Paths) {
            Edit-SwPurgePaths
            return 0
        }

        # What kind of run this is. The dry-run state is on before anything is searched.
        $mode = 'run'
        if ($List) {
            $mode = 'list'
            $asJson = [bool](Test-SwPurgeListAsJson)
            Set-SwDryRunMode -Enabled $true
        }
        else {
            $dryRequested = $DryRun
            if (-not $dryRequested) {
                $setting = [System.Environment]::GetEnvironmentVariable('SWEEPR_DRY_RUN')
                if ($null -ne $setting) {
                    $setting = $setting.Trim()
                    if ($setting.Length -gt 0 -and $setting -ne '0') { $dryRequested = $true }
                }
            }
            Set-SwDryRunMode -Enabled $true
            if ($dryRequested) { $mode = 'dry' }
            elseif (-not (Test-SwInteractiveOutput)) { $mode = 'console' }
            $value = '1'
            if ($mode -eq 'run') { $value = '0' }
            [System.Environment]::SetEnvironmentVariable('SWEEPR_DRY_RUN', $value)
        }

        # The search.
        $plan = Get-SwPurgeSearchPlan -Diagnostic:$asJson
        if (-not $asJson) { Start-SwSpinner -Message 'Searching for projects' }
        try {
            $preview = Get-SwPurgePreview -SearchPaths @($plan.Roots) -MaxDepth 4 -MaxSecondsPerRoot 15 -MaxTotalSeconds 300 -MaxSizeFiles 0
        }
        finally {
            if (-not $asJson) { Stop-SwSpinner }
        }
        $projects = @(Get-SwPurgeField $preview 'Projects' @())
        $roots = @(Get-SwPurgeField $preview 'Roots' @())
        $noneExists = $false
        if ($plan.FromFile -and $roots.Count -gt 0) {
            $noneExists = $true
            foreach ($root in $roots) { if ([bool](Get-SwPurgeField $root 'Exists' $true)) { $noneExists = $false } }
        }
        $missing = 'none of the folders in purge_paths.txt exists. Edit the list with: sw purge --paths'

        if ($asJson) {
            $script:SwPurgeListJson = ConvertTo-SwPurgeListJson -Preview $preview
            if ($noneExists) { Write-SwPurgeMessage -Level Warning -Message $missing -Diagnostic }
            return 0
        }

        if ($mode -ne 'run') {
            Show-SwPurgeList -Preview $preview
            if ($noneExists) { Write-SwPurgeMessage -Level Warning -Message $missing }
            if ($mode -eq 'list') { return 0 }
            if ($mode -eq 'dry') {
                $selectCount = 0
                $artifactCount = 0
                $artifactPaths = New-Object 'System.Collections.Generic.List[string]'
                foreach ($project in $projects) {
                    foreach ($artifact in @(Get-SwPurgeArtifactsOf -Project $project)) {
                        $artifactCount++
                        if ([bool](Get-SwPurgeField $artifact 'SelectedByDefault' $false)) { $selectCount++ }
                        $artifactPaths.Add([string](Get-SwPurgeField $artifact 'Path' ''))
                    }
                }
                $whole = [bool](Get-SwPurgeField $preview 'SizeComplete' $true)
                $details = New-Object 'System.Collections.Generic.List[string]'
                $details.Add("Select all: $selectCount artifacts, " + (Format-SwPurgeSize -Bytes ([long](Get-SwPurgeField $preview 'SelectAllBytes' 0)) -Complete $whole))
                $details.Add("Total: $artifactCount artifacts, " + (Format-SwPurgeSize -Bytes ([long](Get-SwPurgeField $preview 'TotalBytes' 0)) -Complete $whole))
                foreach ($line in @(Get-SwPurgeDriveLines -Paths $artifactPaths.ToArray())) { $details.Add($line) }
                Show-SwResultFrame -Heading 'Dry run complete - no changes made' -Details ([string[]]$details.ToArray())
                return 0
            }
            $hint = 'sw purge needs an interactive console to delete. Nothing was removed. Use --list or --dry-run to look without a console.'
            Write-SwPurgeMessage -Level Warning -Message $hint -Diagnostic:([bool](Test-SwOutputRedirected))
            return 1
        }

        # A real run with a console.
        if ($noneExists) {
            Write-SwPurgeMessage -Level Warning -Message $missing
            return 0
        }
        if ($projects.Count -eq 0) {
            Show-SwPurgeList -Preview $preview
            return 0
        }
        $selection = @(Select-SwPurgeArtifacts -Projects $projects -Notices @(Get-SwPurgeNotices -Preview $preview))
        if ($selection.Count -eq 0) {
            Write-SwInfo 'Nothing selected. Nothing was removed.'
            return 0
        }
        if (-not (Show-SwPurgeConfirmation -Selection $selection -Projects $projects)) {
            Write-SwInfo 'Cancelled. Nothing was removed.'
            return 0
        }

        try {
            Set-SwDryRunMode -Enabled $false
            Remove-SwPurgeArtifacts -Artifacts $selection -Projects $projects
        }
        finally { Set-SwDryRunMode -Enabled $true }

        $tried = @($selection | ForEach-Object { [string](Get-SwPurgeField $_ 'Path' '') })
        $notRemoved = 0
        $notStarted = 0
        $aborted = $false
        try {
            $record = $script:SwPurgeRunResult
            if ($null -ne $record) {
                $tried = @($record.Tried)
                $notRemoved = [int]$record.NotRemoved
                $notStarted = [int]$record.NotStarted
                $aborted = [bool]$record.Aborted
            }
        }
        catch { $null = $_ }
        Show-SwPurgeSummary -Tried $tried -NotRemoved $notRemoved -NotStarted $notStarted -Aborted $aborted
        if ($aborted) { return 1 }
        return 0
    }
    catch {
        # After an exception nothing may reach standard output, not even a list that was already built.
        $script:SwPurgeListJson = $null
        Write-SwPurgeMessage -Level Error -Message ('sw purge failed: ' + $_.Exception.Message) -Diagnostic:$asJson
        return 1
    }
}

# ============================================================================
# Start
# ============================================================================

# True when the file was dot-sourced: then it only defines functions and loads modules.
$script:SwPurgeDotSourced = ($MyInvocation.InvocationName -eq '.')
# The message of the installation folder check, or $null when the folder is fine.
$script:SwPurgeProblem = $null
# The exit code of the run; 1 until the run has ended.
$script:SwPurgeExit = 1

if (-not $script:SwPurgeDotSourced) {
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
}

# The installation folder is checked before the first module is loaded: under Windows PowerShell 5.1 a
# folder name with [ ] * ? could make the load take the files of another folder.
try {
    $script:SwPurgeProblem = Get-SwPurgePathCollision -Path ([System.IO.Path]::GetDirectoryName($PSScriptRoot))
    if ($null -ne $script:SwPurgeProblem) { throw $script:SwPurgeProblem }
    . ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'lib', 'core', 'base.ps1'))
    . ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'lib', 'core', 'log.ps1'))
    . ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'lib', 'core', 'ui.ps1'))
    . ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'lib', 'core', 'file_ops.ps1'))
    . ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'lib', 'core', 'common.ps1'))
    . ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'lib', 'core', 'tui_binaries.ps1'))
    . ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'lib', 'clean', 'projects.ps1'))
}
catch {
    if ($script:SwPurgeDotSourced) { throw }
    # The writers of the log module may not be loaded, so the message goes straight to the error output,
    # without control characters.
    [Console]::Error.WriteLine([regex]::Replace('Sweepr cannot start: ' + $_.Exception.Message, '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F-\x9F]', ' '))
    exit 1
}

if (-not $script:SwPurgeDotSourced) {
    try {
        $script:SwPurgeExit = Invoke-SwPurgeMain -DryRun $DryRun.IsPresent -List $List.IsPresent -Paths $Paths.IsPresent `
            -DebugMode $DebugMode.IsPresent -ShowHelp $ShowHelp.IsPresent
        # In JSON mode the text is the whole standard output, written here as one text.
        if ($null -ne $script:SwPurgeListJson) { Write-Output ([string]$script:SwPurgeListJson) }
    }
    finally { Stop-SwSpinner }
    if ($script:SwPurgeExit -ne 0) { exit $script:SwPurgeExit }
}
