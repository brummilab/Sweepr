# Sweepr - the state test of a removal (LD-7): the real removal is ended after every change, then it is
# called again, directly or after a new installation. Also: files that become held or unreadable after
# any change.
#
# The rule numbers in the test names (LD- and S-) number the rules and the safety invariants of the
# setup.
#
# What has to hold:
#   - at every point: every file of your own, every changed file and what always stays is there
#   - after the second run of an installation, or after a new installation and a run: nothing of Sweepr
#     is left
#
# Method: the calls that change something (Remove-SwSetupEntry and the write of the user PATH) are
# wrapped by functions of the same name that count. "The process ends after n changes" means: from then
# on every such call fails without doing anything.
#
# Platform notes:
#   - Windows folders, the user PATH, the shortcut, the session and the console are replaced.
#   - A held file is emulated: it is recognized by its content, and removing, reading or opening it fails.
#     The lock file can never be removed by a call.

BeforeAll {
    $script:IsWindowsHost = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Utf8 = New-Object System.Text.UTF8Encoding($false)
    $script:Saved = @{}
    foreach ($name in 'SWEEPR_DATA_DIR', 'SWEEPR_DRY_RUN', 'SWEEPR_NO_OPLOG', 'USERPROFILE') { $script:Saved[$name] = [System.Environment]::GetEnvironmentVariable($name) }
    # The modules read the data folders while they are loaded: they must not find real ones.
    $env:USERPROFILE = [System.IO.Path]::Combine([string]$TestDrive, 'nobody')
    $env:SWEEPR_DATA_DIR = $null
    $env:SWEEPR_DRY_RUN = $null

    $script:RemovalFile = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'removal.ps1')
    . $script:RemovalFile
    $script:SwSetupRetrySeconds = 1

    $script:RealRemove = (Get-Command -Name Remove-SwSetupEntry -CommandType Function -ErrorAction Stop).ScriptBlock
    $script:RealHash = (Get-Command -Name Get-SwSetupHash -CommandType Function -ErrorAction Stop).ScriptBlock
    $script:RealFree = (Get-Command -Name Test-SwSetupFileFree -CommandType Function -ErrorAction Stop).ScriptBlock
    $script:RealList = (Get-Command -Name Read-SwSetupFileList -CommandType Function -ErrorAction Stop).ScriptBlock

    # ---------------------------------------------------------------- the seams: Windows of this test

    function Get-SwSetupKnownFolder { param([string]$Name) return $script:Known[$Name] }
    function Get-SwSetupUserPath {
        # The real function throws when the value cannot be read or has another registry type.
        if ($script:PathProblem) { throw $script:PathProblem }
        return [pscustomobject]@{ Value = [string]$script:PathValue; Kind = [string]$script:PathKind }
    }
    function Set-SwSetupUserPath {
        param([string]$Value, [string]$Kind)
        Step-Change 'PATH'
        if ($script:PathFails) { throw (New-Object System.UnauthorizedAccessException('access denied')) }
        $script:PathValue = $Value
        $script:PathKind = $Kind
    }
    function Send-SwSetupEnvironmentChange { }
    function Get-SwSetupShortcut {
        $path = [System.IO.Path]::Combine([string]$script:Known.StartMenuPrograms, 'Sweepr CLI.lnk')
        if (-not [System.IO.File]::Exists($path)) { return $null }
        if ($script:ShortcutUnreadable) { throw "the shortcut cannot be read: $path" }
        return [pscustomobject]@{ Path = $path; Target = 'powershell.exe'; Arguments = [System.IO.File]::ReadAllText($path) }
    }
    function Get-SwUninstallSessionType { return $script:Session }
    function Test-SwInteractiveOutput { return $script:Interactive }
    function Write-Host {
        param([Parameter(Position = 0, ValueFromRemainingArguments = $true)]$Object, [switch]$NoNewline, $ForegroundColor, $BackgroundColor, $Separator)
        $script:Out.Add((@($Object) -join ' '))
    }
    function Read-Host {
        param($Prompt)
        # A test can take the right to list a folder: there is no snapshot then.
        $snapshot = $null
        try { $snapshot = Get-Snapshot } catch { $null = $_ }
        $script:Asked.Add([pscustomobject]@{ Prompt = [string]$Prompt; Output = (Get-Output); Snapshot = $snapshot })
        # What another program does while the question is open.
        if ($null -ne $script:OnAsk) { & $script:OnAsk }
        if ($script:Answers.Count -eq 0) { return '' }
        return $script:Answers.Dequeue()
    }
    function Write-SwOperation {
        param([string]$Action, [string]$Path, [string]$Detail = '')
        $script:Log.Add([pscustomobject]@{ Action = $Action; Path = $Path; Detail = $Detail })
    }

    # ---------------------------------------------------------------- the disk the way Windows treats it

    # $script:Held names files, by their content, that another process holds: they cannot be opened, read,
    # removed, and no folder above them can be removed. The open lock file can never be removed by a call.
    function Test-HeldPath([string]$Path) {
        if ($script:Held.Count -eq 0 -or -not [System.IO.File]::Exists($Path)) { return $false }
        if ([System.IO.Path]::GetFileName($Path) -eq 'lock') { return $false }
        return $script:Held.ContainsKey([System.IO.File]::ReadAllText($Path))
    }
    function Step-Change([string]$What) {
        if ($null -ne $script:Hook) { & $script:Hook }
        if ($script:Changes -ge $script:DieAt) {
            $script:Dead = $true
            throw (New-Object System.IO.IOException('the process has ended'))
        }
        $script:Changes++
        $script:Order.Add($What)
    }
    function Remove-SwSetupEntry {
        param($Path)
        if ([System.IO.Path]::GetFileName($Path) -eq 'lock') { throw (New-Object System.IO.IOException('in use: lock')) }
        if (-not [System.IO.File]::Exists($Path) -and -not [System.IO.Directory]::Exists($Path)) { & $script:RealRemove -Path $Path; return }
        Step-Change ([string]$Path)
        if ((Test-HeldPath $Path) -or $script:Refused -contains $Path) { throw (New-Object System.IO.IOException("in use: $Path")) }
        # A virus scanner: $script:Brief names entries that are held for half a second from the first attempt.
        if ($script:Brief.ContainsKey([string]$Path)) {
            if ($null -eq $script:Brief[[string]$Path]) { $script:Brief[[string]$Path] = [System.Diagnostics.Stopwatch]::StartNew() }
            if ($script:Brief[[string]$Path].Elapsed.TotalSeconds -lt 0.5) { throw (New-Object System.IO.IOException("in use: $Path")) }
        }
        & $script:RealRemove -Path $Path
        if ($null -ne $script:After) { & $script:After ([string]$Path) }
    }
    function Get-SwSetupHash {
        param($Path)
        if ((Test-HeldPath $Path) -or $script:Unreadable -contains $Path) { throw (New-Object System.IO.IOException("cannot be read: $Path")) }
        return (& $script:RealHash -Path $Path)
    }
    function Read-SwSetupFileList {
        param($Path)
        # A list that cannot be read is no list, as for the real function.
        if ((Test-HeldPath $Path) -or $script:Unreadable -contains $Path) { return $null }
        return (& $script:RealList -Path $Path)
    }
    function Test-SwSetupFileFree {
        param($Path)
        if ((Test-HeldPath $Path) -or $script:NotFree -contains $Path) { return $false }
        # Windows does not open a write-protected file for writing.
        if ([System.IO.File]::Exists($Path) -and ([System.IO.File]::GetAttributes($Path) -band [System.IO.FileAttributes]::ReadOnly) -ne 0) { return $false }
        return (& $script:RealFree -Path $Path)
    }

    # ---------------------------------------------------------------- folders and files

    function Join-Parts { return [System.IO.Path]::Combine([string[]]$args) }
    function Join-Relative([string]$Base, [string]$Relative) {
        $parts = @($Base) + $Relative.Split('/')
        return [System.IO.Path]::Combine([string[]]$parts)
    }
    function Write-Text([string]$Path, [string]$Text) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Text, $script:Utf8)
    }
    function Get-TextHash([string]$Text) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { return ([System.BitConverter]::ToString($sha.ComputeHash($script:Utf8.GetBytes($Text))) -replace '-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
    }
    function Test-IsLink([string]$Path) { return (([System.IO.File]::GetAttributes($Path) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) }
    function New-Link([string]$Path, [string]$Target) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        $kind = 'SymbolicLink'
        if ($script:IsWindowsHost -and [System.IO.Directory]::Exists($Target)) { $kind = 'Junction' }
        [void](New-Item -ItemType $kind -Path ([System.Management.Automation.WildcardPattern]::Escape($Path)) -Target $Target)
    }

    # Sorted without regard to the culture: Windows PowerShell 5.1 passes over hyphens, PowerShell 7 does not.
    function Get-Ordered($Items) {
        # An empty result that is passed on arrives as $null, which is no item.
        $list = [string[]]@($Items | Where-Object { $null -ne $_ })
        [System.Array]::Sort($list, [System.StringComparer]::OrdinalIgnoreCase)
        return $list
    }

    # Every entry below a folder: "name/" for folders, "name=content" for files, "name=<link>" for links,
    # which are not entered. Write protection is marked.
    function Get-Entries([string]$Folder) {
        if (-not [System.IO.Directory]::Exists($Folder)) { return @() }
        $found = New-Object System.Collections.Generic.List[string]
        $pending = New-Object System.Collections.Generic.Stack[string]
        $pending.Push($Folder)
        while ($pending.Count -gt 0) {
            foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($pending.Pop())) {
                $relative = $entry.Substring($Folder.Length + 1).Replace('\', '/')
                if ($relative -like '*.sweepr-update/lock') { continue }
                if (Test-IsLink $entry) { $found.Add($relative + '=<link>') }
                elseif ([System.IO.Directory]::Exists($entry)) { $found.Add($relative + '/'); $pending.Push($entry) }
                else {
                    $mark = ''
                    if (([System.IO.File]::GetAttributes($entry) -band [System.IO.FileAttributes]::ReadOnly) -ne 0) { $mark = '|read-only' }
                    $found.Add($relative + '=' + [System.IO.File]::ReadAllText($entry) + $mark)
                }
            }
        }
        return @(Get-Ordered $found.ToArray())
    }
    # Everything a removal could change: all folders of the case and the user PATH.
    function Get-Snapshot { return @(Get-Entries $script:Case) + @("PATH[$($script:PathKind)]=$($script:PathValue)") }
    function Get-Files([string]$Folder) { return @(Get-Ordered (Get-Entries $Folder | Where-Object { -not $_.EndsWith('/') } | ForEach-Object { $_.Substring(0, $_.IndexOf('=')) })) }

    # ---------------------------------------------------------------- the case

    function New-Case {
        $script:Case = Join-Parts ([string]$TestDrive) ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $user = Join-Parts $script:Case 'Users' 'Example'
        $script:Known = @{
            Profile = $user; LocalAppData = (Join-Parts $user 'AppData' 'Local'); RoamingAppData = (Join-Parts $user 'AppData' 'Roaming')
            StartMenuPrograms = (Join-Parts $script:Case 'startmenu'); Desktop = (Join-Parts $user 'Desktop'); Documents = (Join-Parts $user 'Documents')
            Windows = (Join-Parts $script:Case 'Windows'); System = (Join-Parts $script:Case 'Windows' 'System32')
            ProgramFiles = (Join-Parts $script:Case 'Program Files'); ProgramFilesX86 = (Join-Parts $script:Case 'Program Files (x86)')
            ProgramData = (Join-Parts $script:Case 'ProgramData')
        }
        foreach ($folder in $script:Known.Values) { [void][System.IO.Directory]::CreateDirectory($folder) }
        # The temporary folder of Windows is often given with short names; the code answers with long ones.
        $long = Resolve-SwSafePath -Path $script:Case
        if ($long -and $long -ne $script:Case) {
            foreach ($name in @($script:Known.Keys)) { $script:Known[$name] = $long + $script:Known[$name].Substring($script:Case.Length) }
            $user = $script:Known.Profile
            $script:Case = $long
        }
        $script:Root = Join-Parts $script:Known.LocalAppData 'Programs' 'sweepr-cli'
        $script:Cache = Join-Parts $user '.cache' 'sweepr'
        $script:Settings = Join-Parts $user '.config' 'sweepr'
        $script:Shortcut = Join-Parts $script:Known.StartMenuPrograms 'Sweepr CLI.lnk'
        $script:Config = @{ ConfigPath = $script:Settings; CachePath = $script:Cache; WhitelistFile = (Join-Parts $script:Settings 'whitelist.txt') }
        $script:SweeprOperationsLogFile = Join-Parts $script:Case 'unused.log'
        $script:PathValue = 'C:\other;%JAVA%\bin'
        $script:PathKind = 'ExpandString'
        $script:Session = 'Normal'
        $script:Interactive = $true
        $script:Answers = New-Object System.Collections.Generic.Queue[string]
        $script:Out = New-Object System.Collections.Generic.List[string]
        $script:Asked = New-Object System.Collections.Generic.List[object]
        $script:Log = New-Object System.Collections.Generic.List[object]
        $script:Order = New-Object System.Collections.Generic.List[string]
        $script:Held = @{}
        $script:Refused = @()
        $script:Unreadable = @()
        $script:NotFree = @()
        $script:Changes = 0
        $script:DieAt = [int]::MaxValue
        $script:Dead = $false
        $script:Hook = $null
        $script:After = $null
        $script:OnAsk = $null
        $script:Brief = @{}
        $script:PathFails = $false
        $script:PathProblem = $null
        $script:ShortcutUnreadable = $false
        $env:SWEEPR_DATA_DIR = $null
        $env:SWEEPR_DRY_RUN = $null
        $env:SWEEPR_NO_OPLOG = $null
    }

    # The program files of an installation; every file has its own content.
    $script:Program = [ordered]@{
        'sweepr.ps1' = 'router'; 'install.ps1' = 'installer'; 'VERSION' = '1.0.0'; 'LICENSE' = 'license'
        'sw.cmd' = 'launcher sw'; 'sweepr.cmd' = 'launcher sweepr'
        'bin/remove.ps1' = 'remove command'; 'bin/clean.ps1' = 'clean command'; 'bin/analyze.exe' = 'analyze tool'
        'lib/core/base.ps1' = 'base module'; 'lib/core/ui.ps1' = 'ui module'
        'lib/setup/recovery.ps1' = 'recovery module'; 'lib/setup/removal.ps1' = 'removal module'
    }
    function Write-List([string]$Folder, $Files) {
        $names = [string[]]@($Files.Keys)
        [System.Array]::Sort($names, [System.StringComparer]::Ordinal)
        Write-Text (Join-Parts $Folder 'sweepr-files.txt') ((@($names | ForEach-Object { (Get-TextHash ([string]$Files[$_])) + '  ' + $_ }) -join "`n") + "`n")
    }
    function Write-Program([string]$Folder, $Files = $script:Program) {
        foreach ($name in $Files.Keys) { Write-Text (Join-Relative $Folder $name) ([string]$Files[$name]) }
        Write-List $Folder $Files
    }
    function Get-ShortcutArguments([string]$Folder) { return '-NoExit -ExecutionPolicy Bypass -File "' + (Join-Parts $Folder 'sweepr.ps1') + '"' }
    function Add-Integration([string]$Folder = $script:Root) {
        $script:PathValue = 'C:\other;' + $Folder + ';%JAVA%\bin'
        Write-Text $script:Shortcut (Get-ShortcutArguments $Folder)
    }
    function Add-Cache {
        Write-Text (Join-Parts $script:Cache 'sizes.json') 'cached sizes'
        Write-Text (Join-Parts $script:Cache 'icons' 'a.bin') 'cached icon'
    }
    $script:Deletable = @('whitelist.txt', 'purge_paths.txt', 'clean-list.txt', 'status_prefs', 'status_prefs.tmp4711', 'sweepr_debug_session.log', 'features-removed.json.tmp')
    $script:Staying = [ordered]@{ 'operations.log' = 'operation log'; 'operations.log.old' = 'operation log'; 'features-removed.json' = 'restore list of sw features'; 'notiz.txt' = 'not from Sweepr' }
    function Add-Settings {
        foreach ($name in $script:Deletable + @($script:Staying.Keys)) { Write-Text (Join-Parts $script:Settings $name) "setting $name" }
    }
    # Files of your own inside the program folder, by name and content.
    $script:Own = [ordered]@{
        'bin/mein.ps1' = 'my script'; 'notizen.txt' = 'my notes'; 'data/einstellungen.json' = 'my data'
        'lib/meins/a.txt' = 'my module'; 'kept-20270101-120000/alt.ps1' = 'kept earlier'
    }
    function Add-Own([string]$Folder = $script:Root) {
        foreach ($name in $script:Own.Keys) { Write-Text (Join-Relative $Folder $name) $script:Own[$name] }
    }
    # An installation with PATH entry, shortcut, cache and settings.
    function New-Install {
        param([switch]$Bare)
        New-Case
        Write-Program $script:Root
        if (-not $Bare) { Add-Integration; Add-Cache; Add-Settings }
    }
    function New-Clone([string]$Folder = '') {
        New-Case
        if ($Folder) { $script:Root = $Folder }
        foreach ($name in $script:Program.Keys) { Write-Text (Join-Relative $script:Root $name) ([string]$script:Program[$name]) }
        Write-Text (Join-Parts $script:Root '.git' 'HEAD') 'ref: refs/heads/main'
        Add-Integration
        Add-Cache
        Add-Settings
    }

    # ---------------------------------------------------------------- runs and output

    function Get-Output { return (($script:Out.ToArray() -join "`n") -replace '\x1b\[[0-9;]*m', '') }
    function Get-Lines([string]$Pattern) { return @((Get-Output).Split("`n") | Where-Object { $_ -match $Pattern }) }
    function Invoke-Remove {
        param([switch]$DryRun, [string[]]$Answer = @(), [string]$Folder = $script:Root)
        $script:Out.Clear()
        $script:Asked.Clear()
        $script:Log.Clear()
        $script:Answers.Clear()
        foreach ($item in $Answer) { $script:Answers.Enqueue($item) }
        $result = @(Invoke-SwSetupRemoveMain -Root $Folder -DryRun ([bool]$DryRun))
        $result.Count | Should -Be 1
        $result[0] | Should -BeOfType [int]
        return $result[0]
    }
    # A path of a plan or a result, as the name below the folder it belongs to, with / as separator.
    function ConvertTo-Name([string]$Path, [string]$Base = $script:Root) {
        $text = $Path.TrimEnd('\', '/')
        if ($text.StartsWith($Base, [System.StringComparison]::OrdinalIgnoreCase)) { $text = $text.Substring($Base.Length).TrimStart('\', '/') }
        return $text.Replace('\', '/')
    }
    function Get-Reason($Entries, [string]$Name, [string]$Base = $script:Root) {
        $found = @($Entries | Where-Object { (ConvertTo-Name ([string]$_.Path) $Base) -eq $Name })
        if ($found.Count -ne 1) { return "<$($found.Count) entries>" }
        return [string]$found[0].Reason
    }
}

AfterAll {
    foreach ($name in $script:Saved.Keys) { [System.Environment]::SetEnvironmentVariable($name, $script:Saved[$name]) }
}

BeforeAll {
    $script:Changed = [ordered]@{ 'lib/core/ui.ps1' = 'my ui'; 'install.ps1' = 'my installer' }
    # Nothing here comes free by waiting: a held file stays held and an ended process stays ended. The
    # waiting itself is tested with the other runs.
    $script:SwSetupRetrySeconds = 0
    $script:Foreign = @{}
    foreach ($name in $script:Own.Keys) { $script:Foreign[$name] = $script:Own[$name] }

    # ---------------------------------------------------------------- states

    function Save-State {
        return [pscustomobject]@{ Entries = @(Get-Entries $script:Case); Path = $script:PathValue }
    }
    function Restore-State($State) {
        if ([System.IO.Directory]::Exists($script:Case)) { [System.IO.Directory]::Delete($script:Case, $true) }
        [void][System.IO.Directory]::CreateDirectory($script:Case)
        foreach ($entry in $State.Entries) {
            if ($entry.EndsWith('/')) { [void][System.IO.Directory]::CreateDirectory((Join-Relative $script:Case $entry.TrimEnd('/'))); continue }
            $at = $entry.IndexOf('=')
            Write-Text (Join-Relative $script:Case $entry.Substring(0, $at)) $entry.Substring($at + 1)
        }
        $script:PathValue = $State.Path
        $script:Changes = 0
        $script:DieAt = [int]::MaxValue
        $script:Dead = $false
        $script:Hook = $null
        $script:Held = @{}
        $script:Unreadable = @()
    }

    function New-Start([switch]$Clone) {
        if ($Clone) { New-Clone } else { New-Install }
        Add-Own
        if (-not $Clone) { foreach ($name in $script:Changed.Keys) { Write-Text (Join-Relative $script:Root $name) $script:Changed[$name] } }
        Write-Text (Join-Parts $script:Known.LocalAppData 'Sweepr' 'app.db') 'app data'
        return (Save-State)
    }

    # What may never get lost, whatever happens.
    function Get-Lost {
        $problems = New-Object System.Collections.Generic.List[string]
        foreach ($name in $script:Foreign.Keys) {
            $path = Join-Relative $script:Root $name
            if (-not [System.IO.File]::Exists($path) -or [System.IO.File]::ReadAllText($path) -cne $script:Foreign[$name]) { $problems.Add("your file $name is gone or changed") }
        }
        foreach ($name in $script:Changed.Keys) {
            $found = @(Get-Entries $script:Root | Where-Object { $_ -ceq ($name + '=' + $script:Changed[$name]) -or $_ -cmatch ('^kept-[\d-]+/' + [regex]::Escape($name + '=' + $script:Changed[$name]) + '$') })
            if ($found.Count -eq 0) { $problems.Add("the changed file $name is gone") }
        }
        foreach ($name in $script:Staying.Keys) {
            if (-not [System.IO.File]::Exists((Join-Parts $script:Settings $name))) { $problems.Add("$name is gone") }
        }
        if (-not [System.IO.File]::Exists((Join-Parts $script:Known.LocalAppData 'Sweepr' 'app.db'))) { $problems.Add('the reserved data folder lost its file') }
        if (-not $script:PathValue.StartsWith('C:\other;', [System.StringComparison]::Ordinal) -or -not $script:PathValue.EndsWith('%JAVA%\bin', [System.StringComparison]::Ordinal)) { $problems.Add("another PATH entry is gone: $($script:PathValue)") }
        return $problems.ToArray()
    }
    # What is still there of Sweepr itself. The list alone does not count where Allow says so.
    function Get-Leftovers([switch]$AllowList) {
        $problems = New-Object System.Collections.Generic.List[string]
        $keep = @($script:Foreign.Keys) + @($script:Changed.Keys)
        foreach ($name in 'bin', 'lib', 'lib/core', 'lib/setup') {
            $folder = Join-Relative $script:Root $name
            if ([System.IO.Directory]::Exists($folder) -and @([System.IO.Directory]::GetFileSystemEntries($folder)).Count -eq 0) { $problems.Add("an emptied program folder is left: $name") }
        }
        foreach ($name in @(Get-Files $script:Root)) {
            if ($keep -contains $name -or $name -like 'kept-*' -or $name -like '.sweepr-update/*') { continue }
            if ($AllowList -and $name -eq 'sweepr-files.txt') { continue }
            $problems.Add("left in the program folder: $name")
        }
        if (@(Get-Files $script:Cache).Count -gt 0) { $problems.Add('the cache is left') }
        foreach ($name in $script:Deletable) { if ([System.IO.File]::Exists((Join-Parts $script:Settings $name))) { $problems.Add("left: $name") } }
        if ([System.IO.File]::Exists($script:Shortcut)) { $problems.Add('the shortcut is left') }
        if ($script:PathValue -cne 'C:\other;%JAVA%\bin') { $problems.Add("the PATH entry is left: $($script:PathValue)") }
        return $problems.ToArray()
    }

    # ---------------------------------------------------------------- continuations

    # Calls the removal again. Where the folder is still an installation, nothing of Sweepr may remain.
    function Get-SecondRunProblems {
        $problems = New-Object System.Collections.Generic.List[string]
        $kind = Get-SwSetupFolderKind -Path $script:Root
        $code = Invoke-Remove -Answer 'y', 'y'
        if ($kind -eq 'Installed') {
            if ($code -ne 0) { $problems.Add("the second run ends with ${code}: $(Get-Output)") }
            foreach ($left in (Get-Leftovers)) { $problems.Add("second run, $left") }
        }
        else {
            # The removal had come so far that at most the list is left; a second call has nothing to do.
            foreach ($left in (Get-Leftovers -AllowList)) { $problems.Add("a run that ended left the folder ${kind} and $left") }
        }
        foreach ($lost in (Get-Lost)) { $problems.Add("second run, $lost") }
        return $problems.ToArray()
    }
    # Installs again where the installer accepts the folder, then removes.
    function Get-ReinstallProblems {
        $problems = New-Object System.Collections.Generic.List[string]
        [void](Repair-SwSetup -Root $script:Root)
        $kind = Get-SwSetupFolderKind -Path $script:Root
        if (@('Missing', 'Empty', 'Installed', 'Damaged') -notcontains $kind) { return $problems.ToArray() }
        $source = Join-Parts $script:Case 'source'
        foreach ($name in $script:Program.Keys) { Write-Text (Join-Relative $source $name) ([string]$script:Program[$name]) }
        $result = Invoke-SwSetupSwap -Source $source -Root $script:Root -Tools @('analyze') -Kind $kind -Version (Get-SwSetupVersion -Root $script:Root)
        if (-not $result.Success) { $problems.Add("the new installation fails: $($result.Message)"); return $problems.ToArray() }
        $code = Invoke-Remove -Answer 'y', 'y'
        if ($code -ne 0) { $problems.Add("after a new installation the removal ends with ${code}: $(Get-Output)") }
        foreach ($left in (@(Get-Leftovers) + @(Get-Lost))) { $problems.Add("after a new installation, $left") }
        return $problems.ToArray()
    }
    function Format-Failures($Failures) { return (@($Failures | Select-Object -First 8) -join "`n") }
}

Describe 'A removal that ends after any change (LD-7, S-1)' {
    It 'Is complete without an interruption' {
        $null = New-Start
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        @(Get-Lost) | Should -BeNullOrEmpty
        @(Get-Leftovers) | Should -BeNullOrEmpty
    }

    It 'Loses nothing of yours, and <Then> leaves nothing of Sweepr (LD-7)' -ForEach @(
        @{ Then = 'a second run'; Reinstall = $false }
        @{ Then = 'a new installation with a second run'; Reinstall = $true }
    ) {
        $start = New-Start
        $failures = New-Object System.Collections.Generic.List[string]
        $n = 0
        while ($n -le 200) {
            Restore-State $start
            $script:DieAt = $n
            $code = Invoke-Remove -Answer 'y', 'y'
            if (-not $script:Dead) { break }
            if ($code -eq 0 -and (Get-Output) -match 'Sweepr was removed\.' -and @(Get-Leftovers).Count -gt 0) { $failures.Add("n=${n}: success although something is left") }
            foreach ($lost in (Get-Lost)) { $failures.Add("n=${n}: $lost") }
            $stopped = Save-State
            Restore-State $stopped
            if ($Reinstall) { $problems = Get-ReinstallProblems } else { $problems = Get-SecondRunProblems }
            foreach ($problem in $problems) { $failures.Add("n=${n}: $problem") }
            if ($failures.Count -gt 20) { break }
            $n++
        }
        $failures.Count | Should -Be 0 -Because (Format-Failures $failures)
        $n | Should -BeGreaterThan 20
    }

    It 'Leaves after any stop a folder that is an installation or empty (LD-7)' {
        New-Install
        $start = Save-State
        $failures = New-Object System.Collections.Generic.List[string]
        $n = 0
        while ($n -le 200) {
            Restore-State $start
            $script:DieAt = $n
            $null = Invoke-Remove -Answer 'y', 'y'
            if (-not $script:Dead) { break }
            $stopped = Save-State
            Restore-State $stopped
            $kind = Get-SwSetupFolderKind -Path $script:Root
            if (@('Installed', 'Empty', 'Missing') -notcontains $kind) { $failures.Add("n=${n}: the folder is $kind") }
            $n++
        }
        $failures.Count | Should -Be 0 -Because (Format-Failures $failures)
        $n | Should -BeGreaterThan 20
    }

    It 'Leaves a Git clone as it is, and a second run finishes (S-6)' {
        $start = New-Start -Clone
        $clone = Get-Entries $script:Root
        $failures = New-Object System.Collections.Generic.List[string]
        $n = 0
        while ($n -le 200) {
            Restore-State $start
            $script:DieAt = $n
            $null = Invoke-Remove -Answer 'y', 'y'
            if (-not $script:Dead) { break }
            $stopped = Save-State
            Restore-State $stopped
            $code = Invoke-Remove -Answer 'y', 'y'
            if ($code -ne 0) { $failures.Add("n=${n}: the second run ends with $code") }
            if ((@(Get-Entries $script:Root) -join '|') -cne ($clone -join '|')) { $failures.Add("n=${n}: the clone changed") }
            if ([System.IO.File]::Exists($script:Shortcut) -or $script:PathValue -cne 'C:\other;%JAVA%\bin' -or @(Get-Files $script:Cache).Count -gt 0) { $failures.Add("n=${n}: something of the integration is left") }
            foreach ($name in $script:Staying.Keys) { if (-not [System.IO.File]::Exists((Join-Parts $script:Settings $name))) { $failures.Add("n=${n}: $name is gone") } }
            if ($failures.Count -gt 20) { break }
            $n++
        }
        $failures.Count | Should -Be 0 -Because (Format-Failures $failures)
        $n | Should -BeGreaterThan 5
    }
}

Describe 'A file that becomes held or unreadable after any change (LD-7, S-1, S-18)' {
    It 'Loses nothing when <Name> becomes <Failure>, and finishes once it is free' -ForEach @(
        @{ Name = 'bin/clean.ps1'; Failure = 'held' }
        @{ Name = 'lib/core/base.ps1'; Failure = 'held' }
        @{ Name = 'sweepr.ps1'; Failure = 'held' }
        @{ Name = 'sweepr-files.txt'; Failure = 'held' }
        @{ Name = 'bin/clean.ps1'; Failure = 'unreadable' }
        @{ Name = 'lib/core/base.ps1'; Failure = 'unreadable' }
    ) {
        $start = New-Start
        $script:Target = Join-Relative $script:Root $Name
        $content = [System.IO.File]::ReadAllText($script:Target)
        $script:Content = $content
        $script:Failure = $Failure
        $failures = New-Object System.Collections.Generic.List[string]
        # The continuations run once for each state that a run stopped in.
        $continued = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
        $n = 0
        while ($n -le 200) {
            Restore-State $start
            $script:From = $n
            $script:Fired = $false
            $script:Hook = {
                if ($script:Changes -lt $script:From) { return }
                $script:Fired = $true
                if ($script:Failure -eq 'held') { $script:Held[$script:Content] = $true } else { $script:Unreadable = @($script:Target) }
            }
            $code = Invoke-Remove -Answer 'y', 'y'
            if (-not $script:Fired) { break }
            $there = [System.IO.File]::Exists($script:Target)
            # Success means that the file is gone; a file that stays is never reported as removed.
            if ($code -eq 0 -and $there) { $failures.Add("n=${n}: success although $Name is still there") }
            foreach ($lost in (Get-Lost)) { $failures.Add("n=${n}: $lost") }
            $script:Hook = $null
            $script:Held = @{}
            $script:Unreadable = @()
            $stopped = $null
            if ($code -ne 0) { $stopped = Save-State }
            if ($null -ne $stopped -and $continued.Add(($stopped.Entries -join "`n") + "`n" + $stopped.Path)) {
                foreach ($reinstall in $false, $true) {
                    Restore-State $stopped
                    # Without a new installation the second run can only work while the folder is one.
                    if ($reinstall) { $problems = Get-ReinstallProblems } else { $problems = Get-SecondRunProblems }
                    foreach ($problem in $problems) { $failures.Add("n=${n}: $problem") }
                }
            }
            if ($failures.Count -gt 20) { break }
            $n++
        }
        $failures.Count | Should -Be 0 -Because (Format-Failures $failures)
        $n | Should -BeGreaterThan 0
    }
}
