# Sweepr - tests for Invoke-SwSetupRemoveMain in lib\setup\removal.ps1: the order of the checks, the
# kinds of folders, the questions, the Git clone, the messages and the operations log (LD-2, LD-5, LD-8).
#
# The rule numbers in the test names (LD-, LA- and S-) number the rules and the safety invariants of the
# setup; the other files of removal.ps1 are SwSetupRemovalPlan, SwSetupRemovalDelete and
# SwSetupRemovalStates.
#
# Interface pinned here:
#   Invoke-SwSetupRemoveMain -Root -DryRun <bool>   [int] exit code, never throws. Questions are written
#       with Write-Host and answered through Read-Host; the log is written through Write-SwOperation.
#
# Platform notes:
#   - Windows folders, the user PATH, the shortcut, the session and the console are replaced; everything
#     happens in $TestDrive.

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
    $script:MsgCancelled = 'Cancelled. Nothing was changed.'
    $script:MsgRemoved = 'Sweepr was removed.'
    $script:MsgCloneRemoved = 'The PATH entry, shortcut and cache of Sweepr were removed.'

    # Runs and expects a refusal before anything is asked or changed.
    function Assert-Refused([string]$Message, [string]$Folder = $script:Root) {
        foreach ($dry in $false, $true) {
            $before = Get-Snapshot
            Invoke-Remove -DryRun:$dry -Answer 'y', 'y' -Folder $Folder | Should -Be 1
            Get-Output | Should -Match $Message
            Get-Output | Should -Not -Match 'Sweepr was removed|Would remove'
            $script:Asked.Count | Should -Be 0
            $script:Log.Count | Should -Be 0
            Get-Snapshot | Should -Be $before
        }
    }
    # A journal of an update that stopped before its first rename.
    function Add-Journal([string]$Text = '') {
        $work = Join-Parts $script:Root '.sweepr-update'
        if (-not $Text) {
            $Text = "sweepr-swap 1`nfrom 1.0.0`nto 2.0.0`nroot existing`nreplace lib`ncommit sweepr.ps1`n"
            Write-Text (Join-Parts $work 'new' 'lib' 'core' 'base.ps1') 'new base'
            Write-Text (Join-Parts $work 'new' 'sweepr.ps1') 'new router'
            Write-Text (Join-Parts $work 'copy' 'sweepr.ps1') 'router'
        }
        Write-Text (Join-Parts $work 'swap.txt') $Text
    }
}

Describe 'The order of the checks before a removal' {
    It 'Refuses in a session that is <Type> and changes nothing (S-14)' -ForEach @(
        @{ Type = 'ElevatedByUac'; Message = 'Sweepr is installed per user and does not need administrator rights\.' }
        @{ Type = 'Unknown'; Message = 'Sweepr could not determine whether this session is elevated\.' }
    ) {
        New-Install
        $script:Session = $Type
        Assert-Refused $Message
    }

    It 'Removes in an elevated session of an account without a split token (LA-2)' {
        New-Install
        $script:Session = 'ElevatedNoSplit'
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
    }

    It 'Says how to remove a portable copy and asks nothing (LD-2)' {
        New-Install
        Write-Text (Join-Parts $script:Root 'sweepr.portable') ''
        Assert-Refused ([regex]::Escape("Sweepr portable leaves nothing outside its folder. To remove it, delete $($script:Root)."))
    }

    It 'Names the command of <Manager> for its copy (LD-2)' -ForEach @(
        @{ Manager = 'winget'; Path = 'Microsoft/WinGet/Packages/brummilab.Sweepr_x/sweepr'; Command = 'winget uninstall brummilab.Sweepr' }
        @{ Manager = 'Scoop'; Path = 'scoop/apps/sweepr/0.1.0'; Command = 'scoop uninstall sweepr' }
    ) {
        New-Case
        $script:Root = Join-Relative $script:Known.LocalAppData $Path
        Write-Program $script:Root
        Assert-Refused ([regex]::Escape("This copy of Sweepr is managed by a package manager. Run: $Command"))
    }

    It 'Names the package manager before the linked folder (LD-2)' {
        New-Case
        $versions = Join-Parts $script:Known.Profile 'scoop' 'apps' 'sweepr' '0.1.0'
        Write-Program $versions
        $script:Root = Join-Parts $script:Known.Profile 'scoop' 'apps' 'sweepr' 'current'
        New-Link $script:Root $versions
        Assert-Refused ([regex]::Escape('Run: scoop uninstall sweepr'))
    }

    It 'Refuses <Case> as a program folder (LA-4)' -ForEach @(
        @{ Case = 'the profile folder' }
        @{ Case = 'a folder below Program Files' }
        @{ Case = 'a folder below a linked folder' }
        @{ Case = 'any folder while Windows does not name the profile' }
    ) {
        New-Case
        switch ($Case) {
            'the profile folder' { $script:Root = $script:Known.Profile; Write-Program $script:Root }
            'a folder below Program Files' { $script:Root = Join-Parts $script:Known.ProgramFiles 'sweepr'; Write-Program $script:Root }
            'a folder below a linked folder' {
                Write-Program (Join-Parts $script:Case 'real' 'sweepr-cli')
                New-Link (Join-Parts $script:Case 'link') (Join-Parts $script:Case 'real')
                $script:Root = Join-Parts $script:Case 'link' 'sweepr-cli'
            }
            default { Write-Program $script:Root; $script:Known.Profile = $null }
        }
        Assert-Refused 'Cannot use [\s\S]+Nothing was changed\.'
    }

    It 'Removes from a folder with characters that only an installation refuses (LA-4)' {
        New-Case
        $script:Root = Join-Parts $script:Known.Profile 'Tools [x]' 'sweepr'
        Write-Program $script:Root
        Invoke-Remove -Answer 'y' | Should -Be 0
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
    }

    It 'Previews nothing while an update is not finished (LB-9)' {
        New-Install
        Add-Journal
        $before = Get-Snapshot
        Invoke-Remove -DryRun | Should -Be 1
        Get-Output | Should -Match 'An interrupted update must be finished first\. Run sw once, then try again\. Nothing was changed\.'
        Get-Output | Should -Not -Match 'Would remove'
        Get-Snapshot | Should -Be $before
    }

    It 'Finishes the update first and then removes (LB-9)' {
        New-Install
        Add-Journal
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
    }

    It 'Removes nothing after an update was undone that had replaced the router (LB-13)' {
        New-Install
        # The new version is in place, the old files are aside and the update is on its way back.
        $new = [ordered]@{}
        foreach ($name in $script:Program.Keys) { $new[$name] = [string]$script:Program[$name] }
        foreach ($name in @($new.Keys | Where-Object { $_ -like 'lib/*' -or $_ -eq 'sweepr.ps1' })) { $new[$name] = 'new ' + $new[$name] }
        Write-Program $script:Root $new
        $work = Join-Parts $script:Root '.sweepr-update'
        foreach ($name in @($script:Program.Keys | Where-Object { $_ -like 'lib/*' })) { Write-Text (Join-Relative (Join-Parts $work 'old') $name) ([string]$script:Program[$name]) }
        Write-List (Join-Parts $work 'old') $script:Program
        Write-Text (Join-Parts $work 'copy' 'sweepr.ps1') ([string]$script:Program['sweepr.ps1'])
        Write-Text (Join-Parts $work 'undo.txt') "sweepr-swap 1`nfrom 1.0.0`nto 2.0.0`nroot existing`nreplace lib`nreplace sweepr-files.txt`ncommit sweepr.ps1`n"
        $pathBefore = $script:PathValue
        $outside = @(Get-Entries $script:Cache) + @(Get-Entries $script:Settings) + [System.IO.File]::ReadAllText($script:Shortcut)

        # The recovery writes to standard error when the output is redirected.
        $errors = New-Object System.IO.StringWriter
        $previous = [System.Console]::Error
        [System.Console]::SetError($errors)
        try { Invoke-Remove -Answer 'y', 'y' | Should -Be 1 }
        finally { [System.Console]::SetError($previous) }
        (Get-Output) + $errors.ToString() | Should -Match 'An interrupted update was undone\. Run the command again\.'
        Get-Output | Should -Not -Match 'Sweepr was removed'
        $script:Asked.Count | Should -Be 0
        foreach ($name in $script:Program.Keys) { [System.IO.File]::ReadAllText((Join-Relative $script:Root $name)) | Should -BeExactly ([string]$script:Program[$name]) }
        $script:PathValue | Should -BeExactly $pathBefore
        @(Get-Entries $script:Cache) + @(Get-Entries $script:Settings) + [System.IO.File]::ReadAllText($script:Shortcut) | Should -Be $outside

        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
    }

    It 'Removes nothing when the update cannot be repaired (LB-9)' {
        New-Install
        Add-Journal "not a journal`n"
        $before = Get-Snapshot
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        $script:Asked.Count | Should -Be 0
        Get-Snapshot | Should -Be $before
    }

    It 'Removes nothing while another run works on an unfinished update (LB-9)' {
        New-Install
        Add-Journal
        $lock = Open-SwSetupLock -Root $script:Root
        try {
            $before = Get-Snapshot
            Invoke-Remove -Answer 'y', 'y' | Should -Be 1
            $script:Asked.Count | Should -Be 0
            Get-Snapshot | Should -Be $before
        }
        finally { $lock.Dispose() }
    }

    It 'Refuses a damaged installation: <Case> (LD-2)' -ForEach @(
        @{ Case = 'no file list'; List = $null }
        @{ Case = 'an invalid file list'; List = "x`n" }
    ) {
        New-Install
        $file = Join-Parts $script:Root 'sweepr-files.txt'
        if ($null -eq $List) { [System.IO.File]::Delete($file) } else { Write-Text $file $List }
        Assert-Refused 'contains Sweepr files without a valid file list \(sweepr-files\.txt\)\.'
    }

    It 'Says that <Case> holds no installation (LD-2)' -ForEach @(
        @{ Case = 'a missing folder' }
        @{ Case = 'a file' }
        @{ Case = 'an empty folder' }
        @{ Case = 'a folder of other files' }
    ) {
        New-Case
        Add-Integration
        switch ($Case) {
            'a file' { Write-Text $script:Root 'mine' }
            'an empty folder' { [void][System.IO.Directory]::CreateDirectory($script:Root) }
            'a folder of other files' { Write-Text (Join-Parts $script:Root 'notizen.txt') 'my notes' }
        }
        Assert-Refused ([regex]::Escape("$($script:Root) contains no Sweepr installation. Nothing was changed."))
    }

    It 'Only previews while SWEEPR_DRY_RUN is "<Value>" (S-17)' -ForEach @(
        @{ Value = '1' }
        @{ Value = ' yes ' }
        @{ Value = 'maybe' }
        @{ Value = 'false' }
    ) {
        New-Install
        $env:SWEEPR_DRY_RUN = $Value
        $before = Get-Snapshot
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        Get-Output | Should -Match 'Dry run: nothing was changed\.'
        $script:Asked.Count | Should -Be 0
        $script:Log.Count | Should -Be 0
        Get-Snapshot | Should -Be $before
    }

    It 'Removes while SWEEPR_DRY_RUN is "<Value>" (S-17)' -ForEach @(
        @{ Value = '0' }
        @{ Value = ' 0 ' }
        @{ Value = ' ' }
    ) {
        New-Install
        $env:SWEEPR_DRY_RUN = $Value
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
    }

    It 'Finishes no update while SWEEPR_DRY_RUN asks for no changes (LB-9)' {
        New-Install
        Add-Journal
        $env:SWEEPR_DRY_RUN = '1'
        $before = Get-Snapshot
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        Get-Output | Should -Match 'An interrupted update must be finished first\.'
        Get-Snapshot | Should -Be $before
    }

    It 'Returns 1 and does not claim success when something fails unexpectedly (S-18)' {
        New-Install
        Mock Get-SwSetupRemovalPlan { throw 'unexpected' }
        $before = Get-Snapshot
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        Get-Output | Should -Not -Match 'Sweepr was removed'
        Get-Snapshot | Should -Be $before
    }
}

Describe 'The questions before a removal (LD-5)' {
    BeforeEach {
        New-Install
        Add-Own
    }

    It 'Removes nothing while another window holds the lock (LB-2)' {
        $lock = Open-SwSetupLock -Root $script:Root
        try {
            $before = Get-Snapshot
            Invoke-Remove -Answer 'y', 'y' | Should -Be 1
            Get-Output | Should -Match 'Sweepr is being changed in another window\. Try again in a moment\.'
            Get-Output | Should -Not -Match 'Sweepr was removed'
            Get-Snapshot | Should -Be $before
        }
        finally { $lock.Dispose() }
    }

    It 'Refuses without an interactive console and changes nothing (LD-5)' {
        $script:Interactive = $false
        $before = Get-Snapshot
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        Get-Output | Should -Match 'sw remove needs an interactive console\. Preview with: sw remove --dry-run'
        $script:Asked.Count | Should -Be 0
        Get-Snapshot | Should -Be $before
    }

    It 'Takes "<Answer>" as no (LD-5)' -ForEach @(
        @{ Answer = 'n' }
        @{ Answer = 'yes' }
        @{ Answer = '' }
        @{ Answer = 'j' }
        @{ Answer = 'yy' }
    ) {
        $before = Get-Snapshot
        Invoke-Remove -Answer $Answer, 'y' | Should -Be 0
        Get-Output | Should -Match ([regex]::Escape($script:MsgCancelled))
        $script:Asked.Count | Should -Be 1
        $script:Log.Count | Should -Be 0
        Get-Snapshot | Should -Be $before
    }

    It 'Takes y with <Character> as no (LD-5)' -ForEach @(
        @{ Character = 'a soft hyphen'; Code = 0x00AD }
        @{ Character = 'a zero width space'; Code = 0x200B }
        @{ Character = 'a zero width joiner'; Code = 0x200D }
        @{ Character = 'a byte order mark'; Code = 0xFEFF }
    ) {
        $before = Get-Snapshot
        Invoke-Remove -Answer ('y' + [char]$Code), 'y' | Should -Be 0
        Get-Output | Should -Match ([regex]::Escape($script:MsgCancelled))
        $script:Asked.Count | Should -Be 1
        Get-Snapshot | Should -Be $before
    }

    It 'Keeps the settings when the second answer is y with a soft hyphen (LD-5)' {
        $before = Get-Entries $script:Settings
        Invoke-Remove -Answer 'y', ('y' + [char]0x00AD) | Should -Be 0
        $script:Asked.Count | Should -Be 2
        Get-Entries $script:Settings | Should -Be $before
    }

    It 'Takes no answer at all as no (LD-5)' {
        Mock Read-Host { return $null }
        $before = Get-Snapshot
        Invoke-Remove | Should -Be 0
        Get-Output | Should -Match ([regex]::Escape($script:MsgCancelled))
        Get-Snapshot | Should -Be $before
    }

    It 'Takes "<Answer>" as yes (LD-5)' -ForEach @(
        @{ Answer = 'y' }
        @{ Answer = 'Y' }
        @{ Answer = ' y ' }
    ) {
        Invoke-Remove -Answer $Answer, 'n' | Should -Be 0
        Get-Output | Should -Match ([regex]::Escape($script:MsgRemoved))
        [System.IO.File]::Exists((Join-Parts $script:Root 'sweepr.ps1')) | Should -BeFalse
    }

    It 'Asks about the folder and then about the settings, both before the first change (LD-5)' {
        $before = Get-Snapshot
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        $script:Asked.Count | Should -Be 2
        $script:Asked[0].Output | Should -Match ([regex]::Escape("Remove Sweepr from $($script:Root)? (y/N)"))
        $script:Asked[0].Output | Should -Not -Match 'settings in'
        $script:Asked[1].Output | Should -Match ([regex]::Escape("Remove your Sweepr settings in $($script:Settings) too? (y/N)"))
        foreach ($question in $script:Asked) {
            $question.Snapshot | Should -Be $before
            $question.Prompt | Should -BeNullOrEmpty
        }
    }

    It 'Keeps the settings when the second answer is "<Answer>" (LD-5)' -ForEach @(
        @{ Answer = '' }
        @{ Answer = 'n' }
        @{ Answer = 'yes' }
    ) {
        $settings = Get-Entries $script:Settings
        Invoke-Remove -Answer 'y', $Answer | Should -Be 0
        [System.IO.File]::Exists((Join-Parts $script:Root 'sweepr.ps1')) | Should -BeFalse
        Get-Entries $script:Settings | Should -Be $settings
    }

    It 'Asks only once when there is no setting it may delete (LD-5)' {
        foreach ($name in $script:Deletable) { [System.IO.File]::Delete((Join-Parts $script:Settings $name)) }
        Invoke-Remove -Answer 'y' | Should -Be 0
        $script:Asked.Count | Should -Be 1
        Get-Output | Should -Match ([regex]::Escape($script:MsgRemoved))
    }
}

Describe 'What stays and what is said after a removal (LD-7, LD-8)' {
    BeforeEach { New-Install }

    It 'Removes the whole installation, its PATH entry, shortcut and cache (LD-7)' {
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        Get-Output | Should -Match ([regex]::Escape($script:MsgRemoved))
        Get-Output | Should -Not -Match 'Git clone'
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
        [System.IO.Directory]::Exists($script:Cache) | Should -BeFalse
        [System.IO.File]::Exists($script:Shortcut) | Should -BeFalse
        $script:PathValue | Should -BeExactly 'C:\other;%JAVA%\bin'
        $script:PathKind | Should -BeExactly 'ExpandString'
        @(Get-Files $script:Settings) | Should -Be @(Get-Ordered $script:Staying.Keys)
    }

    It 'Keeps your files, a changed file and a kept folder, and names them with their reason (S-1)' {
        Add-Own
        Write-Text (Join-Parts $script:Root 'lib' 'core' 'ui.ps1') 'my ui'
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        foreach ($name in $script:Own.Keys) { [System.IO.File]::ReadAllText((Join-Relative $script:Root $name)) | Should -BeExactly $script:Own[$name] }
        [System.IO.File]::ReadAllText((Join-Parts $script:Root 'lib' 'core' 'ui.ps1')) | Should -BeExactly 'my ui'
        @(Get-Files $script:Root) | Should -Be @(Get-Ordered (@($script:Own.Keys) + 'lib/core/ui.ps1'))
        $kept = (@(Get-Lines '^\W*Kept: ') -join "`n").Replace('\', '/')
        $kept | Should -Match 'bin/mein\.ps1 \(not from Sweepr\)'
        $kept | Should -Match 'lib/core/ui\.ps1 \(changed after installation\)'
        $kept | Should -Match 'kept-20270101-120000/? \(kept from an update\)'
        $kept | Should -Match 'operations\.log \(operation log\)'
        $kept | Should -Match 'features-removed\.json \(restore list of sw features\)'
        $kept | Should -Match 'notiz\.txt \(not from Sweepr\)'
        Get-Output | Should -Match ([regex]::Escape($script:MsgRemoved))
    }

    It 'Leaves the PATH entry and the shortcut of another installation (LD-7)' {
        $other = Join-Parts $script:Known.Profile 'Tools' 'sweepr'
        Write-Program $other
        $script:PathValue = 'C:\other;' + $other + ';' + $script:Root
        Write-Text $script:Shortcut (Get-ShortcutArguments $other)
        $before = Get-Entries $other
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        $script:PathValue | Should -BeExactly ('C:\other;' + $other)
        [System.IO.File]::ReadAllText($script:Shortcut) | Should -BeExactly (Get-ShortcutArguments $other)
        Get-Entries $other | Should -Be $before
    }

    It 'Leaves the reserved data folder, a data folder and the logs as they are (S-6, S-7)' {
        Write-Text (Join-Parts $script:Known.LocalAppData 'Sweepr' 'app.db') 'app data'
        Write-Text (Join-Parts $script:Root 'data' 'einstellungen.json') 'my data'
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        [System.IO.File]::ReadAllText((Join-Parts $script:Known.LocalAppData 'Sweepr' 'app.db')) | Should -BeExactly 'app data'
        [System.IO.File]::ReadAllText((Join-Parts $script:Root 'data' 'einstellungen.json')) | Should -BeExactly 'my data'
        foreach ($name in 'operations.log', 'operations.log.old', 'features-removed.json') {
            [System.IO.File]::ReadAllText((Join-Parts $script:Settings $name)) | Should -BeExactly "setting $name"
        }
    }

    It 'Logs the program folder, the cache and the settings as removed (LD-8)' {
        $count = @(Get-Files $script:Root).Count
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        $removed = @($script:Log | Where-Object { $_.Action -ceq 'REMOVED' })
        $removed.Count | Should -Be 3
        $script:Log.Count | Should -Be 3
        $program = @($removed | Where-Object { $_.Path.TrimEnd('\', '/') -eq $script:Root })
        $program.Count | Should -Be 1
        # With or without the file list itself.
        $program[0].Detail | Should -Match "^program files: ($count|$($count - 1))$"
        @($removed | Where-Object { $_.Path.TrimEnd('\', '/') -eq $script:Cache }).Count | Should -Be 1
        @($removed | Where-Object { $_.Path.TrimEnd('\', '/') -eq $script:Settings }).Count | Should -Be 1
    }

    It 'Logs no settings that were kept (LD-8)' {
        Invoke-Remove -Answer 'y', 'n' | Should -Be 0
        @($script:Log | Where-Object { $_.Action -ceq 'REMOVED' }).Count | Should -Be 2
    }

    It 'Logs a failure with its reason (LD-8)' {
        $script:Refused = @(Join-Parts $script:Cache 'sizes.json')
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        $failed = @($script:Log | Where-Object { $_.Action -ceq 'FAILED' })
        $failed.Count | Should -BeGreaterThan 0
        $failed[0].Detail | Should -Not -BeNullOrEmpty
    }

    It 'Succeeds with a hint when only the empty program folder cannot be removed (LD-7)' {
        $script:Refused = @($script:Root)
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        Get-Output | Should -Match ([regex]::Escape("The empty folder $($script:Root) is still open in another window. Delete it yourself."))
        [System.IO.Directory]::Exists($script:Root) | Should -BeTrue
        @([System.IO.Directory]::GetFileSystemEntries($script:Root)) | Should -BeNullOrEmpty
    }
}

Describe 'A shortcut or a user PATH that cannot be read (LD-3)' {
    BeforeEach {
        New-Install
        function script:Set-Unreadable([string]$Case) {
            if ($Case -like '*shortcut*') { $script:ShortcutUnreadable = $true }
            if ($Case -like '*PATH cannot be read*') { $script:PathProblem = 'access to the registry key is denied' }
            if ($Case -like '*another type*') { $script:PathProblem = 'the user PATH has the type DWord' }
        }
    }

    It 'Removes the rest and keeps what cannot be read: <Case> (LD-3)' -ForEach @(
        @{ Case = 'the shortcut'; Shortcut = $true; Path = $false }
        @{ Case = 'the PATH cannot be read'; Shortcut = $false; Path = $true }
        @{ Case = 'the PATH has another type'; Shortcut = $false; Path = $true }
        @{ Case = 'the shortcut, and the PATH cannot be read'; Shortcut = $true; Path = $true }
    ) {
        $pathBefore = $script:PathValue
        $link = [System.IO.File]::ReadAllText($script:Shortcut)
        Set-Unreadable $Case
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        Get-Output | Should -Match ([regex]::Escape($script:MsgRemoved))
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
        [System.IO.Directory]::Exists($script:Cache) | Should -BeFalse
        $kept = @(Get-Lines '^\W*Kept: .*\(cannot be read\)')
        $kept.Count | Should -Be ([int]$Shortcut + [int]$Path)
        @($kept | Where-Object { $_ -match 'Sweepr CLI\.lnk' }).Count | Should -Be ([int]$Shortcut)
        @($kept | Where-Object { $_ -notmatch 'Sweepr CLI\.lnk' -and $_ -match '\bPATH\b' }).Count | Should -Be ([int]$Path)
        if ($Shortcut) { [System.IO.File]::ReadAllText($script:Shortcut) | Should -BeExactly $link }
        else { [System.IO.File]::Exists($script:Shortcut) | Should -BeFalse }
        if ($Path) { $script:PathValue | Should -BeExactly $pathBefore }
        else { $script:PathValue | Should -BeExactly 'C:\other;%JAVA%\bin' }
    }

    It 'Says in the preview that it keeps what cannot be read: <Case> (LD-3)' -ForEach @(
        @{ Case = 'the shortcut'; Shortcut = $true; Path = $false }
        @{ Case = 'the PATH cannot be read'; Shortcut = $false; Path = $true }
        @{ Case = 'the PATH has another type'; Shortcut = $false; Path = $true }
    ) {
        Set-Unreadable $Case
        $before = Get-Snapshot
        Invoke-Remove -DryRun | Should -Be 0
        Get-Output | Should -Match 'Dry run: nothing was changed\.'
        $kept = @(Get-Lines '^\W*Would keep: .*\(cannot be read\)')
        $kept.Count | Should -Be 1
        if ($Shortcut) { $kept[0] | Should -Match 'Sweepr CLI\.lnk' }
        else { $kept[0] | Should -Match '\bPATH\b' }
        $remove = @(Get-Lines '^\W*Would remove: ')
        if ($Shortcut) { @($remove | Where-Object { $_ -match 'Sweepr CLI\.lnk' }) | Should -BeNullOrEmpty }
        if ($Path) { @($remove | Where-Object { $_ -match '\bPATH\b' }) | Should -BeNullOrEmpty }
        Get-Snapshot | Should -Be $before
    }

    It 'Does the same for a Git clone (LD-3)' {
        New-Clone
        $pathBefore = $script:PathValue
        Set-Unreadable 'the shortcut, and the PATH cannot be read'
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        @(Get-Lines '^\W*Kept: .*\(cannot be read\)').Count | Should -Be 2
        [System.IO.Directory]::Exists($script:Cache) | Should -BeFalse
        [System.IO.File]::Exists($script:Shortcut) | Should -BeTrue
        $script:PathValue | Should -BeExactly $pathBefore
    }
}

Describe 'A shortcut behind a linked folder (LD-3)' {
    It 'Keeps it, says so and removes the rest when <Case> is a link (S-4)' -ForEach @(
        @{ Case = 'the start menu folder'; Below = '' }
        @{ Case = 'a folder above the start menu folder'; Below = 'Programs' }
    ) {
        New-Install
        $linked = Join-Parts $script:Case 'menu'
        $script:Known.StartMenuPrograms = $linked
        if ($Below) { $script:Known.StartMenuPrograms = Join-Parts $linked $Below }
        $target = Join-Parts $script:Case 'elsewhere'
        $inside = Join-Parts $target $Below 'Sweepr CLI.lnk'
        Write-Text $inside (Get-ShortcutArguments $script:Root)
        New-Link $linked $target
        $shortcut = Join-Parts $script:Known.StartMenuPrograms 'Sweepr CLI.lnk'
        $before = Get-Entries $target

        $snapshot = Get-Snapshot
        Invoke-Remove -DryRun | Should -Be 0
        $kept = @(Get-Lines '^\W*Would keep: .*\(linked folder\)')
        $kept.Count | Should -Be 1
        $kept[0] | Should -Match ([regex]::Escape($shortcut))
        @(Get-Lines '^\W*Would remove: .*Sweepr CLI\.lnk') | Should -BeNullOrEmpty
        Get-Snapshot | Should -Be $snapshot

        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        Get-Output | Should -Match ([regex]::Escape($script:MsgRemoved))
        $kept = @(Get-Lines '^\W*Kept: .*\(linked folder\)')
        $kept.Count | Should -Be 1
        $kept[0] | Should -Match ([regex]::Escape($shortcut))
        Get-Entries $target | Should -Be $before
        Test-IsLink $linked | Should -BeTrue
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
        $script:PathValue | Should -BeExactly 'C:\other;%JAVA%\bin'
    }
}

Describe 'The current folder of the window (LD-7)' {
    BeforeEach { New-Install }

    It 'Refuses before the questions while the window is in <Folder> below the program folder, <Mode> (LD-7)' -ForEach @(
        @{ Folder = 'bin'; Mode = 'in a run'; Dry = $false }
        @{ Folder = 'bin'; Mode = 'in the preview'; Dry = $true }
        @{ Folder = 'lib/core'; Mode = 'in a run'; Dry = $false }
        @{ Folder = 'lib/core'; Mode = 'in the preview'; Dry = $true }
        @{ Folder = 'data'; Mode = 'in a run'; Dry = $false }
        @{ Folder = 'data'; Mode = 'in the preview'; Dry = $true }
    ) {
        $current = Join-Relative $script:Root $Folder
        [void][System.IO.Directory]::CreateDirectory($current)
        $before = Get-Snapshot
        Push-Location -LiteralPath $current
        try { $code = Invoke-Remove -DryRun:$Dry -Answer 'y', 'y' } finally { Pop-Location }
        $code | Should -Be 1
        Get-Output | Should -Match ([regex]::Escape("This window is in $current. Change to another folder and run the command again. Nothing was changed."))
        $script:Asked.Count | Should -Be 0
        $script:Order.Count | Should -Be 0
        $script:Log.Count | Should -Be 0
        Get-Output | Should -Not -Match 'Would remove|Dry run: nothing was changed'
        Get-Snapshot | Should -Be $before
    }

    It 'Only says that the folder is left when the window is in the program folder itself (LD-7)' {
        # Windows does not remove the folder a window is in.
        $script:Refused = @($script:Root)
        Push-Location -LiteralPath $script:Root
        try {
            $preview = Invoke-Remove -DryRun
            $previewText = Get-Output
            $code = Invoke-Remove -Answer 'y', 'y'
        }
        finally { Pop-Location }
        $preview | Should -Be 0
        $previewText | Should -Not -Match 'This window is in'
        $code | Should -Be 0
        Get-Output | Should -Not -Match 'This window is in'
        Get-Output | Should -Match ([regex]::Escape("The empty folder $($script:Root) is still open in another window. Delete it yourself."))
        @([System.IO.Directory]::GetFileSystemEntries($script:Root)) | Should -BeNullOrEmpty
    }

    It 'Removes while the window is in a folder whose name only starts like the program folder (LD-7)' {
        $current = Join-Parts ($script:Root + '-notes') 'bin'
        [void][System.IO.Directory]::CreateDirectory($current)
        Push-Location -LiteralPath $current
        try { $code = Invoke-Remove -Answer 'y', 'y' } finally { Pop-Location }
        $code | Should -Be 0
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
    }

    It 'Does not mind the current folder in a Git clone, which stays (LD-7)' {
        New-Clone
        Push-Location -LiteralPath (Join-Parts $script:Root 'bin')
        try { $code = Invoke-Remove -Answer 'y', 'y' } finally { Pop-Location }
        $code | Should -Be 0
        Get-Output | Should -Match ([regex]::Escape($script:MsgCloneRemoved))
    }
}

Describe 'The preview ends like the run (LD-3)' {
    BeforeEach { New-Install }

    It 'Ends with the same message and code when <Case> (LD-3)' -ForEach @(
        @{ Case = 'a program file cannot be read'; Name = 'bin/clean.ps1'; Rest = '' }
        @{ Case = 'a program file is held against reading'; Name = 'lib/core/ui.ps1'; Rest = '' }
        @{ Case = 'a changed listed file cannot be read'; Name = 'lib/core/base.ps1'; Rest = '' }
        @{ Case = 'old holds a file'; Name = ''; Rest = 'old' }
        @{ Case = 'back holds a file'; Name = ''; Rest = 'back' }
    ) {
        if ($Rest) {
            Write-Text (Join-Parts $script:Root '.sweepr-update' $Rest 'x.txt') 'left'
            $expected = 'A previous update could not be finished: ' + [regex]::Escape((Join-Parts $script:Root '.sweepr-update' $Rest)) +
            '[^\n]* cannot be moved or deleted\. Close programs that use it, or move it elsewhere yourself, then try again\. Nothing was changed\.'
        }
        else {
            $path = Join-Relative $script:Root $Name
            if ($Case -like 'a changed*') { Write-Text $path 'my module' }
            if ($Case -like '*is held against reading') { $script:Held[[System.IO.File]::ReadAllText($path)] = $true }
            else { $script:Unreadable = @($path) }
            $expected = [regex]::Escape("$path is in use. Close other Sweepr windows and try again. Nothing was changed.")
        }
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        $line = @(Get-Lines $expected)
        $line.Count | Should -Be 1
        Invoke-Remove -DryRun | Should -Be 1
        @(Get-Lines $expected) | Should -Be $line
        Get-Output | Should -Not -Match 'Would remove|Would ask'
        $script:Asked.Count | Should -Be 0
        $script:Order.Count | Should -Be 0
    }
}

Describe 'A Git clone while Windows does not name every folder (LD-3)' {
    It 'Keeps the shortcut and removes the PATH entry without <Name>: <Kind> (LD-3)' -ForEach @(
        @{ Kind = 'a Git clone'; Name = 'Profile' }
        @{ Kind = 'a Git clone'; Name = 'System' }
        @{ Kind = 'an installation'; Name = 'System' }
    ) {
        if ($Kind -eq 'a Git clone') { New-Clone } else { New-Install }
        $script:Known[$Name] = $null
        $link = [System.IO.File]::ReadAllText($script:Shortcut)
        $before = Get-Snapshot
        Invoke-Remove -DryRun | Should -Be 0
        @(Get-Lines '^\W*Would keep: .*Sweepr CLI\.lnk \(cannot be read\)').Count | Should -Be 1
        @(Get-Lines '^\W*Would remove: .*Sweepr CLI\.lnk') | Should -BeNullOrEmpty
        Get-Snapshot | Should -Be $before

        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        @(Get-Lines '^\W*Kept: .*Sweepr CLI\.lnk \(cannot be read\)').Count | Should -Be 1
        [System.IO.File]::ReadAllText($script:Shortcut) | Should -BeExactly $link
        $script:PathValue | Should -BeExactly 'C:\other;%JAVA%\bin'
        if ($Kind -eq 'an installation') { [System.IO.Directory]::Exists($script:Root) | Should -BeFalse }
    }
}

Describe 'Removing the integration of a Git clone (LD-2)' {
    It 'Removes PATH entry, shortcut, cache and settings and leaves the clone as it is (S-6)' {
        New-Clone
        Add-Own
        $before = Get-Entries $script:Root
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        Get-Entries $script:Root | Should -Be $before
        $script:PathValue | Should -BeExactly 'C:\other;%JAVA%\bin'
        [System.IO.File]::Exists($script:Shortcut) | Should -BeFalse
        [System.IO.Directory]::Exists($script:Cache) | Should -BeFalse
        foreach ($name in $script:Deletable) { [System.IO.File]::Exists((Join-Parts $script:Settings $name)) | Should -BeFalse }
        $script:Asked[0].Output | Should -Match ([regex]::Escape('Remove the PATH entry, shortcut and cache of Sweepr? The Git clone stays. (y/N)'))
        Get-Output | Should -Match ([regex]::Escape($script:MsgCloneRemoved))
        Get-Output | Should -Match ([regex]::Escape("The Git clone was not touched: $($script:Root)"))
        Get-Output | Should -Not -Match ([regex]::Escape($script:MsgRemoved))
    }

    It 'Does not say that the cache was removed when it stays: <Case> (LD-8)' -ForEach @(
        @{ Case = 'it is linked' }
        @{ Case = 'it holds a Git clone' }
        @{ Case = 'a Git clone turns up while it is emptied' }
        @{ Case = 'it cannot be deleted whole because a folder in it cannot be listed' }
        @{ Case = 'Windows names another profile' }
    ) {
        New-Clone
        $closed = $null
        if ($Case -eq 'it is linked') {
            $target = Join-Parts $script:Case 'elsewhere'
            [System.IO.Directory]::Move($script:Cache, $target)
            New-Link $script:Cache $target
        }
        elseif ($Case -eq 'it holds a Git clone') { Write-Text (Join-Parts $script:Cache 'dotfiles' '.git' 'HEAD') 'ref: refs/heads/main' }
        elseif ($Case -eq 'a Git clone turns up while it is emptied') {
            foreach ($name in 'one', 'two') { Write-Text (Join-Parts $script:Cache $name 'a.bin') "cached $name" }
            $script:Added = $false
            $script:After = {
                param($Path)
                if ($script:Added) { return }
                foreach ($name in 'one', 'two') {
                    if ($Path -ne (Join-Parts $script:Cache $name 'a.bin')) { continue }
                    $other = 'one'
                    if ($name -eq 'one') { $other = 'two' }
                    Write-Text (Join-Parts $script:Cache $other '.git' 'HEAD') 'ref: refs/heads/main'
                    $script:Added = $true
                }
            }
        }
        elseif ($Case -eq 'Windows names another profile') { $script:Config.CachePath = Join-Parts $script:Case 'Users' 'Other' '.cache' 'sweepr' }
        else {
            $closed = Join-Parts $script:Cache 'closed'
            Write-Text (Join-Parts $closed 'a.bin') 'cached'
        }
        try {
            if ($closed) {
                if ($script:IsWindowsHost) {
                    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
                    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($identity, 'ListDirectory', 'Deny')
                    $acl = Get-Acl -LiteralPath $closed
                    $acl.AddAccessRule($rule)
                    Set-Acl -LiteralPath $closed -AclObject $acl
                }
                else { & chmod 000 $closed }
                $denied = $false
                try { $null = [System.IO.Directory]::GetFileSystemEntries($closed) } catch { $denied = $true }
                if (-not $denied) { Set-ItResult -Skipped -Because 'this account can list every folder'; return }
            }
            Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        }
        finally {
            if ($closed) {
                if ($script:IsWindowsHost) {
                    $acl = Get-Acl -LiteralPath $closed
                    $null = $acl.RemoveAccessRule($rule)
                    Set-Acl -LiteralPath $closed -AclObject $acl
                }
                else { & chmod 755 $closed }
            }
        }
        @(Get-Lines '^\W*Kept: .*sweepr.*\.cache|^\W*Kept: .*\.cache.*sweepr').Count | Should -BeGreaterThan 0
        $said = @(Get-Lines '(was|were) removed')
        $said.Count | Should -Be 1
        $said[0] | Should -Match 'PATH entry'
        $said[0] | Should -Match 'shortcut'
        $said[0] | Should -Not -Match 'cache'
        Get-Output | Should -Match ([regex]::Escape("The Git clone was not touched: $($script:Root)"))
    }

    It 'Does not say that the cache was removed while SWEEPR_DATA_DIR leaves it out (LD-6)' {
        New-Clone
        $data = Join-Parts $script:Case 'daten'
        Write-Text (Join-Parts $data 'cache' 'sizes.json') 'mine'
        $env:SWEEPR_DATA_DIR = $data
        $script:Config = @{ ConfigPath = (Join-Parts $data 'config'); CachePath = (Join-Parts $data 'cache'); WhitelistFile = (Join-Parts $data 'config' 'whitelist.txt') }
        Invoke-Remove -Answer 'y' | Should -Be 0
        $said = @(Get-Lines '(was|were) removed')
        $said.Count | Should -Be 1
        $said[0] | Should -Not -Match 'cache'
    }

    It 'Leaves a clone that also has a valid file list (LD-2)' {
        New-Clone
        Write-List $script:Root $script:Program
        $before = Get-Entries $script:Root
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        Get-Entries $script:Root | Should -Be $before
    }

    It 'Works for a clone below Program Files, the folder rules do not apply (LA-4)' {
        New-Clone
        $folder = Join-Parts $script:Known.ProgramFiles 'sweepr'
        [System.IO.Directory]::Move($script:Root, $folder)
        $script:Root = $folder
        Add-Integration
        $before = Get-Entries $script:Root
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        Get-Entries $script:Root | Should -Be $before
        $script:PathValue | Should -BeExactly 'C:\other;%JAVA%\bin'
    }

    It 'Takes no lock and creates no work folder in the clone (LB-2)' {
        New-Clone
        Mock Open-SwSetupLock { throw 'a clone is not locked' }
        $script:WorkSeen = $false
        $script:Hook = { if ([System.IO.Directory]::Exists((Join-Parts $script:Root '.sweepr-update'))) { $script:WorkSeen = $true } }
        $before = Get-Entries $script:Root
        Invoke-Remove -DryRun | Should -Be 0
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        Should -Invoke Open-SwSetupLock -Times 0 -Exactly
        $script:WorkSeen | Should -BeFalse
        [System.IO.Directory]::Exists((Join-Parts $script:Root '.sweepr-update')) | Should -BeFalse
        Get-Entries $script:Root | Should -Be $before
    }

    It 'Changes nothing on "n" (LD-5)' {
        New-Clone
        $before = Get-Snapshot
        Invoke-Remove -Answer 'n' | Should -Be 0
        Get-Snapshot | Should -Be $before
    }

    It 'Changes nothing without a console (LD-5)' {
        New-Clone
        $script:Interactive = $false
        $before = Get-Snapshot
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        Get-Snapshot | Should -Be $before
    }

    It 'Logs the cache and the settings only (LD-8)' {
        New-Clone
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        @($script:Log | Where-Object { $_.Action -ceq 'REMOVED' }).Count | Should -Be 2
        @($script:Log | Where-Object { $_.Path.TrimEnd('\', '/') -eq $script:Root }) | Should -BeNullOrEmpty
    }
}
