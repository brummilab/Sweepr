# Sweepr - tests for deleting in lib\setup\removal.ps1: Invoke-SwSetupRemoval, the order, held and
# unreadable files, failures, cache and settings, and the rules for the source (LD-6, LD-7).
#
# The rule numbers in the test names (LB-, LD- and S-) number the rules and the safety invariants of the
# setup; the other files of removal.ps1 are SwSetupRemovalPlan, SwSetupRemovalRun and
# SwSetupRemovalStates.
#
# Interface pinned here:
#   Invoke-SwSetupRemoval -Plan -RemoveSettings <bool>   Success, Changed, Message, Kept (Path, Reason),
#       OnlyRootLeft; takes and releases the lock itself.
#
# Platform notes:
#   - Windows folders, the user PATH, the shortcut, the session and the console are replaced.
#   - Linux deletes files that are open and ignores write protection; Windows does neither. A held file is
#     therefore emulated: a file is recognized by its content, and removing, reading or opening it fails.
#     The lock file can never be removed by a call.
#   - Tests marked [W] need Windows and are skipped elsewhere.

BeforeDiscovery {
    $script:IsWindowsHost = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
    $script:CoreFiles = @('bin/remove.ps1', 'lib/core/base.ps1', 'lib/core/ui.ps1', 'lib/setup/recovery.ps1', 'lib/setup/removal.ps1', 'sw.cmd', 'sweepr.cmd', 'install.ps1', 'sweepr.ps1')
}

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
    $script:CoreFiles = @('bin/remove.ps1', 'lib/core/base.ps1', 'lib/core/ui.ps1', 'lib/setup/recovery.ps1', 'lib/setup/removal.ps1', 'sw.cmd', 'sweepr.cmd', 'install.ps1', 'sweepr.ps1')
    $script:RealOpen = (Get-Command -Name Open-SwSetupLock -CommandType Function -ErrorAction Stop).ScriptBlock
    # The modules as they were loaded above, for a run that loads them again later.
    $script:CodeCopy = [System.IO.Path]::Combine([string]$TestDrive, 'code')
    [void][System.IO.Directory]::CreateDirectory($script:CodeCopy)
    Copy-Item -LiteralPath ([System.IO.Path]::Combine($script:RepoRoot, 'lib')) -Destination $script:CodeCopy -Recurse

    function Invoke-Removal([bool]$RemoveSettings = $true) {
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        $result = @(Invoke-SwSetupRemoval -Plan $plan -RemoveSettings $RemoveSettings)
        $result.Count | Should -Be 1
        return $result[0]
    }
    # What the one-liner does for an installation that lost files: install again.
    function Invoke-Reinstall {
        $source = Join-Parts $script:Case 'source'
        foreach ($name in $script:Program.Keys) { Write-Text (Join-Relative $source $name) ([string]$script:Program[$name]) }
        $kind = Get-SwSetupFolderKind -Path $script:Root
        $result = Invoke-SwSetupSwap -Source $source -Root $script:Root -Tools @('analyze') -Kind $kind -Version (Get-SwSetupVersion -Root $script:Root)
        $result.Success | Should -BeTrue -Because $result.Message
    }
    function Set-Listing([string]$Folder, [bool]$Allowed) {
        if (-not $script:IsWindowsHost) {
            if ($Allowed) { & chmod 755 $Folder } else { & chmod 000 $Folder }
            return
        }
        $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($identity, 'ListDirectory', 'Deny')
        $acl = Get-Acl -LiteralPath $Folder
        if ($Allowed) { $null = $acl.RemoveAccessRule($rule) } else { $acl.AddAccessRule($rule) }
        Set-Acl -LiteralPath $Folder -AclObject $acl
    }
    function Get-IncompleteMessage([string]$Path, [string]$Then) {
        return 'Sweepr was not removed completely: ' + [regex]::Escape($Path) + ': [^\n]+\. ' + $Then
    }
    # A Git entry as a clone has it, or as a submodule and a linked worktree have it.
    function Add-GitEntry([string]$Folder, [string]$Entry = 'a .git folder') {
        if ($Entry -eq 'a .git file') { Write-Text (Join-Parts $Folder '.git') 'gitdir: C:\Users\Example\repo\.git' }
        else { Write-Text (Join-Parts $Folder '.git' 'HEAD') 'ref: refs/heads/main' }
    }
    function Get-KeptLines([string]$Path, [string]$Reason, [string]$Start = 'Kept') {
        return @(Get-Lines ('^\W*' + $Start + ': ' + [regex]::Escape($Path) + ' \(' + [regex]::Escape($Reason) + '\)\s*$'))
    }
    $script:GitReason = 'contains a Git clone or the program folder'
}

Describe 'Invoke-SwSetupRemoval (LD-7)' {
    BeforeEach { New-Install }

    It 'Removes program, cache, settings, shortcut and PATH entry and reports it (LD-7)' {
        $result = Invoke-Removal
        $result.Success | Should -BeTrue
        $result.Changed | Should -BeTrue
        $result.OnlyRootLeft | Should -BeFalse
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
        [System.IO.Directory]::Exists($script:Cache) | Should -BeFalse
        [System.IO.File]::Exists($script:Shortcut) | Should -BeFalse
        $script:PathValue | Should -BeExactly 'C:\other;%JAVA%\bin'
        foreach ($name in $script:Deletable) { [System.IO.File]::Exists((Join-Parts $script:Settings $name)) | Should -BeFalse }
    }

    It 'Keeps the settings when they are not to be removed (LD-6)' {
        $before = Get-Entries $script:Settings
        (Invoke-Removal -RemoveSettings $false).Success | Should -BeTrue
        Get-Entries $script:Settings | Should -Be $before
    }

    It 'Lists what it keeps with full paths and reasons (LD-8)' {
        Add-Own
        Write-Text (Join-Parts $script:Root 'lib' 'core' 'ui.ps1') 'my ui'
        $result = Invoke-Removal
        $result.Success | Should -BeTrue
        foreach ($item in @($result.Kept)) { [System.IO.Path]::IsPathRooted([string]$item.Path) | Should -BeTrue -Because "$($item.Path) is a full path" }
        Get-Reason $result.Kept 'bin/mein.ps1' | Should -BeExactly 'not from Sweepr'
        Get-Reason $result.Kept 'lib/core/ui.ps1' | Should -BeExactly 'changed after installation'
        Get-Reason $result.Kept 'kept-20270101-120000' | Should -BeExactly 'kept from an update'
        Get-Reason $result.Kept 'operations.log' $script:Settings | Should -BeExactly 'operation log'
    }

    It 'Leaves a file of your own with the folders above it (S-1)' {
        Write-Text (Join-Parts $script:Root 'bin' 'mein.ps1') 'my script'
        (Invoke-Removal).Success | Should -BeTrue
        @(Get-Files $script:Root) | Should -Be @('bin/mein.ps1')
        [System.IO.Directory]::Exists((Join-Parts $script:Root 'lib')) | Should -BeFalse
        [System.IO.Directory]::Exists((Join-Parts $script:Root '.sweepr-update')) | Should -BeFalse
    }

    It 'Leaves an entry that appears after the plan (S-5)' {
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        Write-Text (Join-Parts $script:Root 'lib' 'core' 'late.ps1') 'late'
        (Invoke-SwSetupRemoval -Plan $plan -RemoveSettings $true).Success | Should -BeTrue
        @(Get-Files $script:Root) | Should -Be @('lib/core/late.ps1')
    }

    It 'Keeps a program file that was changed after the plan and names it (LD-7)' {
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        Write-Text (Join-Parts $script:Root 'bin' 'clean.ps1') 'changed in between'
        $result = Invoke-SwSetupRemoval -Plan $plan -RemoveSettings $true
        [System.IO.File]::ReadAllText((Join-Parts $script:Root 'bin' 'clean.ps1')) | Should -BeExactly 'changed in between'
        Get-Reason $result.Kept 'bin/clean.ps1' | Should -BeExactly 'changed after installation'
    }

    It 'Removes write-protected files of its own (LD-7)' {
        foreach ($name in 'bin/clean.ps1', 'lib/core/ui.ps1', 'sweepr.ps1', 'sweepr-files.txt') { [System.IO.File]::SetAttributes((Join-Relative $script:Root $name), [System.IO.FileAttributes]::ReadOnly) }
        (Invoke-Removal).Success | Should -BeTrue
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
    }

    It 'Clears what an update left in the work folder besides old files (LD-7)' {
        Write-Text (Join-Parts $script:Root '.sweepr-update' 'new' 'lib' 'x.ps1') 'staged'
        Write-Text (Join-Parts $script:Root '.sweepr-update' 'recover.ps1') 'recover'
        (Invoke-Removal).Success | Should -BeTrue
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
    }

    It 'Deletes the program files first, then cache and settings, then shortcut and PATH, then the core (LD-7)' {
        $files = @(Get-Files $script:Root)
        (Invoke-Removal).Success | Should -BeTrue
        $sequence = New-Object System.Collections.Generic.List[int]
        $core = New-Object System.Collections.Generic.List[string]
        foreach ($step in $script:Order) {
            if ($step -eq 'PATH' -or $step -eq $script:Shortcut) { $sequence.Add(3); continue }
            if ($step.StartsWith($script:Cache, [System.StringComparison]::OrdinalIgnoreCase) -or $step.StartsWith($script:Settings, [System.StringComparison]::OrdinalIgnoreCase)) { $sequence.Add(2); continue }
            $name = ConvertTo-Name $step
            if ($files -notcontains $name) { continue }
            if ($script:CoreFiles -contains $name -or $name -eq 'sweepr-files.txt') { $sequence.Add(4); $core.Add($name) } else { $sequence.Add(1) }
        }
        @($sequence) | Should -Be @($sequence | Sort-Object)
        @($sequence | Sort-Object -Unique) | Should -Be @(1, 2, 3, 4)
        $core.Count | Should -Be ($script:CoreFiles.Count + 1)
        $groups = @($core | ForEach-Object { if ($_ -like 'lib/*') { 'lib' } else { $_ } } | Get-Unique)
        $groups | Should -Be @('bin/remove.ps1', 'lib', 'sw.cmd', 'sweepr.cmd', 'install.ps1', 'sweepr.ps1', 'sweepr-files.txt')
    }

    It 'Removes the emptied folders before sweepr.ps1 and the list (LD-7)' {
        (Invoke-Removal).Success | Should -BeTrue
        $router = $script:Order.IndexOf((Join-Parts $script:Root 'sweepr.ps1'))
        $list = $script:Order.IndexOf((Join-Parts $script:Root 'sweepr-files.txt'))
        $router | Should -BeGreaterThan -1
        $list | Should -BeGreaterThan $router
        foreach ($name in 'bin', 'lib', 'lib/core', 'lib/setup') {
            $at = $script:Order.IndexOf((Join-Relative $script:Root $name))
            $at | Should -BeGreaterThan -1 -Because "$name is removed"
            $at | Should -BeLessThan $router -Because "$name goes before sweepr.ps1"
        }
    }

    It 'Refuses when an own file appears that the plan does not name: <Name> (LD-7)' -ForEach @(
        @{ Name = 'bin/status.exe'; Content = 'built after the plan'; Missing = $false }
        @{ Name = 'bin/.sweepr-status-0123456789abcdef0123456789abcdef.download'; Content = 'half'; Missing = $false }
        @{ Name = 'bin/clean.ps1'; Content = 'clean command'; Missing = $true }
    ) {
        $path = Join-Relative $script:Root $Name
        if ($Missing) { [System.IO.File]::Delete($path) }
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        Write-Text $path $Content
        $before = Get-Snapshot
        $result = Invoke-SwSetupRemoval -Plan $plan -RemoveSettings $true
        $result.Success | Should -BeFalse
        $result.Changed | Should -BeFalse
        $result.Message | Should -BeExactly 'Sweepr is being changed in another window. Try again in a moment.'
        Get-Snapshot | Should -Be $before
    }

    It 'Refuses when an own file appears while the lock is taken (LD-7)' {
        $script:Late = Join-Parts $script:Root 'bin' 'status.exe'
        Mock Open-SwSetupLock {
            $lock = & $script:RealOpen -Root $Root
            Write-Text $script:Late 'from the other run'
            return $lock
        }
        $result = Invoke-Removal
        $result.Success | Should -BeFalse
        $result.Message | Should -BeExactly 'Sweepr is being changed in another window. Try again in a moment.'
        [System.IO.File]::Exists((Join-Parts $script:Root 'sweepr.ps1')) | Should -BeTrue
        [System.IO.File]::Exists($script:Late) | Should -BeTrue
    }

    It 'Goes on while a changed listed file can be read but not written (LD-7)' {
        $path = Join-Parts $script:Root 'lib' 'core' 'ui.ps1'
        Write-Text $path 'my ui'
        $script:NotFree = @($path)
        $result = Invoke-Removal
        $result.Success | Should -BeTrue -Because $result.Message
        [System.IO.File]::ReadAllText($path) | Should -BeExactly 'my ui'
        Get-Reason $result.Kept 'lib/core/ui.ps1' | Should -BeExactly 'changed after installation'
        @(Get-Files $script:Root) | Should -Be @('lib/core/ui.ps1')
    }

    It 'Goes on when <Case> becomes unreadable after the plan (LD-3)' -ForEach @(
        @{ Case = 'the shortcut' }
        @{ Case = 'the user PATH' }
    ) {
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        $pathBefore = $script:PathValue
        if ($Case -eq 'the shortcut') { $script:ShortcutUnreadable = $true } else { $script:PathProblem = 'access is denied' }
        $result = Invoke-SwSetupRemoval -Plan $plan -RemoveSettings $true
        $result.Success | Should -BeTrue -Because $result.Message
        @($result.Kept | Where-Object { $_.Reason -ceq 'cannot be read' }).Count | Should -Be 1
        if ($Case -eq 'the shortcut') { [System.IO.File]::Exists($script:Shortcut) | Should -BeTrue }
        else { $script:PathValue | Should -BeExactly $pathBefore }
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
    }

    It 'Refuses while another run holds the lock (LB-2)' {
        $lock = Open-SwSetupLock -Root $script:Root
        try {
            $before = Get-Snapshot
            $result = Invoke-Removal
            $result.Success | Should -BeFalse
            $result.Changed | Should -BeFalse
            $result.Message | Should -BeExactly 'Sweepr is being changed in another window. Try again in a moment.'
            Get-Snapshot | Should -Be $before
        }
        finally { $lock.Dispose() }
    }

    It 'Releases the lock after a run that <Case> (LB-2)' -ForEach @(
        @{ Case = 'succeeded' }
        @{ Case = 'was refused' }
        @{ Case = 'failed' }
    ) {
        $file = Join-Parts $script:Root 'bin' 'clean.ps1'
        if ($Case -eq 'was refused') { $script:NotFree = @($file) }
        if ($Case -eq 'failed') { $script:Refused = @($file) }
        (Invoke-Removal).Success | Should -Be ($Case -eq 'succeeded')
        $lock = Open-SwSetupLock -Root $script:Root
        try { $lock | Should -Not -BeNullOrEmpty }
        finally { if ($null -ne $lock) { $lock.Dispose() } }
    }

    It 'Refuses when <Case> differs from the plan (LD-7)' -ForEach @(
        @{ Case = 'the file list' }
        @{ Case = 'the kind of the folder' }
    ) {
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        if ($Case -eq 'the file list') { Write-List $script:Root ([ordered]@{ 'sweepr.ps1' = 'router' }) }
        else { Write-Text (Join-Parts $script:Root 'sweepr.portable') '' }
        $before = Get-Snapshot
        $result = Invoke-SwSetupRemoval -Plan $plan -RemoveSettings $true
        $result.Success | Should -BeFalse
        $result.Message | Should -BeExactly 'Sweepr is being changed in another window. Try again in a moment.'
        Get-Snapshot | Should -Be $before
    }

    It 'Refuses while <Entry> is left of an update (LD-7)' -ForEach @(
        @{ Entry = 'old/bin/mein.ps1' }
        @{ Entry = 'back/lib/x.ps1' }
    ) {
        Write-Text (Join-Relative (Join-Parts $script:Root '.sweepr-update') $Entry) 'left'
        $before = Get-Snapshot
        $result = Invoke-Removal
        $result.Success | Should -BeFalse
        $result.Message | Should -Match '^A previous update could not be finished: [\s\S]+ cannot be moved or deleted\.'
        Get-Snapshot | Should -Be $before
    }

    It 'Reads the folder again under the lock (LB-2)' {
        Mock Open-SwSetupLock {
            $lock = & $script:RealOpen -Root $Root
            Write-Text (Join-Parts $script:Root '.sweepr-update' 'old' 'x.txt') 'from the other run'
            return $lock
        }
        $result = Invoke-Removal
        $result.Success | Should -BeFalse
        $result.Message | Should -Match '^A previous update could not be finished: '
        [System.IO.File]::Exists((Join-Parts $script:Root 'sweepr.ps1')) | Should -BeTrue
    }
}

Describe 'Held and unreadable files (LD-7)' {
    BeforeEach { New-Install }

    It 'Refuses with the path and deletes nothing while <Name> is held from the start (LD-7)' -ForEach @(
        @{ Name = 'lib/core/ui.ps1' }
        @{ Name = 'sweepr.ps1' }
        @{ Name = 'bin/analyze.exe' }
        @{ Name = 'bin/clean.ps1' }
    ) {
        $path = Join-Relative $script:Root $Name
        $script:Held[[System.IO.File]::ReadAllText($path)] = $true
        $before = Get-Snapshot
        $result = Invoke-Removal
        $result.Success | Should -BeFalse
        $result.Changed | Should -BeFalse
        $result.Message | Should -BeExactly "$path is in use. Close other Sweepr windows and try again. Nothing was changed."
        $script:Held.Clear()
        Get-Snapshot | Should -Be $before
    }

    It 'Refuses while <Name> can be read but not written (LD-7)' -ForEach @(
        @{ Name = 'sweepr-files.txt' }
        @{ Name = 'lib/core/ui.ps1' }
    ) {
        $path = Join-Relative $script:Root $Name
        $script:NotFree = @($path)
        $before = Get-Snapshot
        $result = Invoke-Removal
        $result.Success | Should -BeFalse
        $result.Changed | Should -BeFalse
        $result.Message | Should -BeExactly "$path is in use. Close other Sweepr windows and try again. Nothing was changed."
        Get-Snapshot | Should -Be $before
    }

    It 'Refuses when the file list <Case> at the start of the removal (LD-7)' -ForEach @(
        @{ Case = 'is held' }
        @{ Case = 'cannot be read' }
    ) {
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        $path = Join-Parts $script:Root 'sweepr-files.txt'
        if ($Case -eq 'is held') { $script:Held[[System.IO.File]::ReadAllText($path)] = $true }
        else { $script:Unreadable = @($path) }
        $before = Get-Snapshot
        $result = Invoke-SwSetupRemoval -Plan $plan -RemoveSettings $true
        $result.Success | Should -BeFalse
        $result.Changed | Should -BeFalse
        $result.Message | Should -BeExactly "$path is in use. Close other Sweepr windows and try again. Nothing was changed."
        $script:Held.Clear()
        Get-Snapshot | Should -Be $before
    }

    # Read before the plan, such a folder counts as damaged; either message is accepted here.
    It 'Removes nothing when the file list <Case> from the first moment (LD-7)' -ForEach @(
        @{ Case = 'is held' }
        @{ Case = 'cannot be read' }
    ) {
        $path = Join-Parts $script:Root 'sweepr-files.txt'
        $before = Get-Snapshot
        if ($Case -eq 'is held') { $script:Held[[System.IO.File]::ReadAllText($path)] = $true }
        else { $script:Unreadable = @($path) }
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        Get-Output | Should -Match 'is in use\.|without a valid file list'
        Get-Output | Should -Not -Match 'Sweepr was removed'
        $script:Held.Clear()
        Get-Snapshot | Should -Be $before
    }

    It 'Refuses while a listed file that was changed is held (LD-7)' {
        $path = Join-Parts $script:Root 'lib' 'core' 'ui.ps1'
        Write-Text $path 'my ui'
        $script:Held['my ui'] = $true
        $before = Get-Snapshot
        $result = Invoke-Removal
        $result.Success | Should -BeFalse
        $result.Message | Should -Match ([regex]::Escape("$path is in use."))
        $script:Held.Clear()
        Get-Snapshot | Should -Be $before
    }

    It 'Keeps the list when <Name> cannot be <Failure> at deletion, and a new installation can be removed (LD-7)' -ForEach @(
        $CoreFiles | ForEach-Object { @{ Name = $_; Failure = 'deleted' }; @{ Name = $_; Failure = 'read' } }
    ) {
        $path = Join-Relative $script:Root $Name
        $script:Target = $path
        $script:Failure = $Failure
        # It starts with the first deletion, after the check that every file is free.
        $script:Hook = {
            if ($script:Changes -ne 0) { return }
            if ($script:Failure -eq 'deleted') { $script:Refused = @($script:Target) } else { $script:Unreadable = @($script:Target) }
        }
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        Get-Output | Should -Match (Get-IncompleteMessage $path 'Install Sweepr again, then run sw remove\.')
        Get-Output | Should -Not -Match 'Run the command again|Sweepr was removed'
        [System.IO.File]::Exists($path) | Should -BeTrue
        # Emptied folders are gone too: only the folders above the file that stayed are left.
        $parts = $Name.Split('/')
        $expected = @($Name, 'sweepr-files.txt')
        for ($i = 1; $i -lt $parts.Count; $i++) { $expected += ($parts[0..($i - 1)] -join '/') + '/' }
        @(Get-Ordered (Get-Entries $script:Root | ForEach-Object { $_.Split('=')[0] })) | Should -Be @(Get-Ordered $expected)
        Get-SwSetupFolderKind -Path $script:Root | Should -BeExactly 'Installed'

        $script:Hook = $null
        $script:Refused = @()
        $script:Unreadable = @()
        Invoke-Reinstall
        Invoke-Remove -Answer 'y' | Should -Be 0
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
    }

    It 'Leaves an empty installation folder when only the list is held at deletion (LD-7)' {
        $script:Target = Join-Parts $script:Root 'sweepr-files.txt'
        $script:Hook = { if ($script:Changes -eq 0) { $script:Refused = @($script:Target) } }
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        Get-Output | Should -Match (Get-IncompleteMessage $script:Target 'Install Sweepr again, then run sw remove\.')
        @(Get-Entries $script:Root | ForEach-Object { $_.Split('=')[0] }) | Should -Be @('sweepr-files.txt')
        Get-SwSetupFolderKind -Path $script:Root | Should -BeExactly 'Empty'
    }

    It 'Stops before the core when <Case> cannot be deleted, and can be repeated (LD-7)' -ForEach @(
        @{ Case = 'a program file' }
        @{ Case = 'a program file that cannot be read' }
        @{ Case = 'a cache file' }
        @{ Case = 'a settings file' }
        @{ Case = 'the shortcut' }
        @{ Case = 'the PATH entry' }
    ) {
        $path = switch ($Case) {
            'a program file' { Join-Parts $script:Root 'bin' 'clean.ps1' }
            'a program file that cannot be read' { Join-Parts $script:Root 'bin' 'clean.ps1' }
            'a cache file' { Join-Parts $script:Cache 'sizes.json' }
            'a settings file' { Join-Parts $script:Settings 'whitelist.txt' }
            'the shortcut' { $script:Shortcut }
            default { '' }
        }
        $script:Target = $path
        if ($Case -eq 'a program file that cannot be read') { $script:Hook = { if ($script:Changes -eq 0) { $script:Unreadable = @($script:Target) } } }
        elseif ($path) { $script:Refused = @($path) }
        else { $script:PathFails = $true }
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        Get-Output | Should -Match 'Sweepr was not removed completely: [^\n]+\. Run the command again\.'
        if ($path) { Get-Output | Should -Match ([regex]::Escape($path)) }
        Get-Output | Should -Not -Match 'Install Sweepr again|Sweepr was removed'
        foreach ($name in $script:CoreFiles + 'sweepr-files.txt') { [System.IO.File]::Exists((Join-Relative $script:Root $name)) | Should -BeTrue -Because "$name is still there" }

        $script:Hook = $null
        $script:Refused = @()
        $script:Unreadable = @()
        $script:PathFails = $false
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
        [System.IO.File]::Exists($script:Shortcut) | Should -BeFalse
        $script:PathValue | Should -BeExactly 'C:\other;%JAVA%\bin'
    }

    It 'Refuses with the path while <Name> cannot be read from the start, though it is free (LD-7)' -ForEach @(
        @{ Name = 'bin/clean.ps1' }
        @{ Name = 'lib/core/ui.ps1' }
        @{ Name = 'sweepr.ps1' }
    ) {
        $path = Join-Relative $script:Root $Name
        $script:Unreadable = @($path)
        $before = Get-Snapshot
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        Get-Output | Should -Match ([regex]::Escape("$path is in use. Close other Sweepr windows and try again. Nothing was changed."))
        Get-Output | Should -Not -Match 'Sweepr was removed|not removed completely'
        Get-Snapshot | Should -Be $before
    }

    It 'Keeps sweepr.ps1 and the list while the emptied folder <Name> cannot be removed (LD-7)' -ForEach @(
        @{ Name = 'lib' }
        @{ Name = 'lib/core' }
        @{ Name = 'bin' }
    ) {
        $folder = Join-Relative $script:Root $Name
        $script:Refused = @($folder)
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        Get-Output | Should -Match (Get-IncompleteMessage $folder 'Install Sweepr again, then run sw remove\.')
        Get-Output | Should -Not -Match 'Sweepr was removed'
        [System.IO.Directory]::Exists($folder) | Should -BeTrue
        @(Get-Files $script:Root) | Should -Be @('sweepr-files.txt', 'sweepr.ps1')
        Get-SwSetupFolderKind -Path $script:Root | Should -BeExactly 'Installed'

        $script:Refused = @()
        Invoke-Remove -Answer 'y' | Should -Be 0
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
    }

    It 'Reports that only the program folder is left (LD-7)' {
        $script:Refused = @($script:Root)
        $result = Invoke-Removal
        $result.OnlyRootLeft | Should -BeTrue
        [System.IO.Directory]::Exists($script:Root) | Should -BeTrue
    }

    It 'Tries again while <Name> is held for a moment (LD-7)' -ForEach @(
        @{ Name = 'bin/remove.ps1' }
        @{ Name = 'lib/core/ui.ps1' }
        @{ Name = 'sweepr.ps1' }
        @{ Name = 'sweepr-files.txt' }
        @{ Name = 'lib/core' }
        @{ Name = 'lib' }
        @{ Name = 'bin' }
        @{ Name = 'the program folder' }
    ) {
        $path = $script:Root
        if ($Name -ne 'the program folder') { $path = Join-Relative $script:Root $Name }
        $script:Brief[$path] = $null
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        $script:Brief[$path] | Should -Not -BeNullOrEmpty -Because 'it was held once'
        Get-Output | Should -Match 'Sweepr was removed\.'
        Get-Output | Should -Not -Match 'not removed completely|still open in another window'
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
    }

    It 'Waits no longer than SwSetupRetrySeconds for all held core files together (LD-7)' {
        # What an ordinary removal takes on this machine.
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        (Invoke-Removal).Success | Should -BeTrue
        $ordinary = $watch.Elapsed.TotalSeconds

        New-Install
        $held = @(foreach ($name in 'bin/remove.ps1', 'lib/core/base.ps1', 'lib/core/ui.ps1', 'sw.cmd', 'sweepr.cmd', 'install.ps1') { Join-Relative $script:Root $name })
        $script:Refused = $held
        $script:SwSetupRetrySeconds = 2
        try {
            $watch.Restart()
            Invoke-Remove -Answer 'y', 'y' | Should -Be 1
            $taken = $watch.Elapsed.TotalSeconds
        }
        finally { $script:SwSetupRetrySeconds = 1 }
        # Waiting for each file on its own takes twelve seconds.
        $taken | Should -BeLessThan ($ordinary + 6)
        foreach ($path in $held) {
            $script:Order | Should -Contain $path -Because 'every held file is still tried'
            Get-Output | Should -Match (Get-IncompleteMessage $path 'Install Sweepr again, then run sw remove\.')
        }
    }

    It 'Names what it finds while deleting also when <Case> cannot be deleted later (LD-8)' -ForEach @(
        @{ Case = 'a cache file' }
        @{ Case = 'a settings file' }
        @{ Case = 'the PATH entry' }
        @{ Case = 'a core file' }
    ) {
        if ($Case -eq 'a cache file') { $script:Refused = @(Join-Parts $script:Cache 'sizes.json') }
        elseif ($Case -eq 'a settings file') { $script:Refused = @(Join-Parts $script:Settings 'whitelist.txt') }
        elseif ($Case -eq 'the PATH entry') { $script:PathFails = $true }
        else { $script:Refused = @(Join-Relative $script:Root 'lib/core/ui.ps1') }
        # Changed after the plan: only the deletion finds out.
        $script:Changed = Join-Parts $script:Root 'bin' 'clean.ps1'
        $script:OnAsk = { Write-Text $script:Changed 'edited meanwhile' }
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        Get-Output | Should -Match 'Sweepr was not removed completely: '
        Get-KeptLines $script:Changed 'changed after installation' | Should -HaveCount 1
    }

    It 'Names what it keeps also when <Case> cannot be deleted (LD-8)' -ForEach @(
        @{ Case = 'a program file'; Name = 'bin/clean.ps1' }
        @{ Case = 'a cache file'; Name = '' }
        @{ Case = 'a core file'; Name = 'lib/core/ui.ps1' }
    ) {
        Add-Own
        if ($Name) { $script:Refused = @(Join-Relative $script:Root $Name) }
        else { $script:Refused = @(Join-Parts $script:Cache 'sizes.json') }
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        Get-Output | Should -Match 'Sweepr was not removed completely: '
        Get-KeptLines (Join-Parts $script:Root 'notizen.txt') 'not from Sweepr' | Should -HaveCount 1
        Get-KeptLines (Join-Relative $script:Root 'bin/mein.ps1') 'not from Sweepr' | Should -HaveCount 1
    }

    It '[W] Refuses while a program file is open (LD-7)' -Skip:(-not $script:IsWindowsHost) {
        $stream = [System.IO.File]::Open((Join-Parts $script:Root 'lib' 'core' 'ui.ps1'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        try {
            $result = Invoke-Removal
            $result.Success | Should -BeFalse
            $result.Changed | Should -BeFalse
            $result.Message | Should -Match 'ui\.ps1 is in use\.'
        }
        finally { $stream.Dispose() }
    }

    It '[W] Succeeds with a hint while another process works in the program folder (LD-7)' -Skip:(-not $script:IsWindowsHost) {
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = (Get-Process -Id $PID).Path
        $info.Arguments = '-NoProfile -NonInteractive -Command Start-Sleep -Seconds 60'
        $info.WorkingDirectory = $script:Root
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $process = [System.Diagnostics.Process]::Start($info)
        try {
            Invoke-Remove -Answer 'y', 'y' | Should -Be 0
            Get-Output | Should -Match 'is still open in another window\. Delete it yourself\.'
        }
        finally { $process.Kill(); [void]$process.WaitForExit(30000) }
    }

    It 'Refuses when <Name>, which cannot be listed, appears after the plan (LD-3)' -ForEach @(
        @{ Name = 'meins' }
        @{ Name = 'lib/meins' }
    ) {
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        $folder = Join-Relative $script:Root $Name
        Write-Text (Join-Parts $folder 'a.txt') 'mine'
        $before = Get-Snapshot
        Set-Listing $folder $false
        try {
            $denied = $false
            try { $null = [System.IO.Directory]::GetFileSystemEntries($folder) } catch { $denied = $true }
            if (-not $denied) { Set-ItResult -Skipped -Because 'this account can list every folder'; return }
            $result = Invoke-SwSetupRemoval -Plan $plan -RemoveSettings $true
            $result.Success | Should -BeFalse
            $result.Changed | Should -BeFalse
            $result.Message | Should -Match ('\ACannot use ' + [regex]::Escape($folder) + ': [^\n]+\. Nothing was changed\.\z')
        }
        finally { Set-Listing $folder $true }
        Get-Snapshot | Should -Be $before
    }

    It 'Refuses with the path while <Name> cannot be listed, <Mode> (LD-3)' -ForEach @(
        @{ Name = 'lib'; Mode = 'in the preview'; Dry = $true }
        @{ Name = 'lib'; Mode = 'in a run'; Dry = $false }
        @{ Name = 'lib/core'; Mode = 'in the preview'; Dry = $true }
        @{ Name = 'lib/core'; Mode = 'in a run'; Dry = $false }
        @{ Name = 'meins'; Mode = 'in the preview'; Dry = $true }
        @{ Name = 'meins'; Mode = 'in a run'; Dry = $false }
    ) {
        Write-Text (Join-Parts $script:Root 'meins' 'a.txt') 'mine'
        $folder = Join-Relative $script:Root $Name
        $before = Get-Snapshot
        Set-Listing $folder $false
        try {
            $denied = $false
            try { $null = [System.IO.Directory]::GetFileSystemEntries($folder) } catch { $denied = $true }
            if (-not $denied) { Set-ItResult -Skipped -Because 'this account can list every folder'; return }
            Invoke-Remove -DryRun:$Dry -Answer 'y', 'y' | Should -Be 1
            Get-Output | Should -Match ('Cannot use ' + [regex]::Escape($folder) + ': [^\n]+\. Nothing was changed\.')
            Get-Output | Should -Not -Match 'Would remove|Sweepr was removed'
            $script:Order.Count | Should -Be 0
        }
        finally { Set-Listing $folder $true }
        Get-Snapshot | Should -Be $before
    }
}

Describe 'What changes between the plan and the removal (LD-7)' {
    It 'Looks at the kind again after the questions: <Case> (LD-7)' -ForEach @(
        @{ Case = 'a clone loses .git' }
        @{ Case = 'an installation gains .git' }
    ) {
        if ($Case -eq 'a clone loses .git') {
            New-Clone
            $script:OnAsk = {
                $git = Join-Parts $script:Root '.git'
                if ([System.IO.Directory]::Exists($git)) { [System.IO.Directory]::Delete($git, $true) }
            }
        }
        else {
            New-Install
            $script:OnAsk = { Add-GitEntry $script:Root }
        }
        $pathBefore = $script:PathValue
        $files = @(Get-Files $script:Root | Where-Object { $_ -notlike '.git/*' })
        $data = @(Get-Entries $script:Cache) + @(Get-Entries $script:Settings)
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        Get-Output | Should -Not -Match 'were removed|Sweepr was removed'
        if ($Case -eq 'an installation gains .git') { Get-Output | Should -Match 'Sweepr is being changed in another window\. Try again in a moment\.' }
        @(Get-Files $script:Root | Where-Object { $_ -notlike '.git/*' }) | Should -Be $files
        @(Get-Entries $script:Cache) + @(Get-Entries $script:Settings) | Should -Be $data
        $script:PathValue | Should -BeExactly $pathBefore
        [System.IO.File]::Exists($script:Shortcut) | Should -BeTrue
    }

    It 'Creates nothing when the program folder is gone after <When> (LB-2)' -ForEach @(
        @{ When = 'the plan' }
        @{ When = 'the questions' }
    ) {
        New-Install
        $script:Moved = Join-Parts $script:Case 'moved'
        $before = Get-Entries $script:Root
        if ($When -eq 'the plan') {
            $plan = Get-SwSetupRemovalPlan -Root $script:Root
            [System.IO.Directory]::Move($script:Root, $script:Moved)
            $result = Invoke-SwSetupRemoval -Plan $plan -RemoveSettings $true
            $result.Success | Should -BeFalse
            $result.Changed | Should -BeFalse
        }
        else {
            $script:OnAsk = { if ([System.IO.Directory]::Exists($script:Root)) { [System.IO.Directory]::Move($script:Root, $script:Moved) } }
            Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        }
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
        Get-Entries $script:Moved | Should -Be $before
        [System.IO.Directory]::Exists($script:Cache) | Should -BeTrue
    }

    It 'Deletes no program file behind <Folder> that became a link <When> (S-4)' -ForEach @(
        @{ Folder = 'bin'; When = 'after the plan' }
        @{ Folder = 'bin'; When = 'during the removal' }
        @{ Folder = 'lib'; When = 'after the plan' }
        @{ Folder = 'lib'; When = 'during the removal' }
    ) {
        New-Install
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        $script:Linked = Join-Parts $script:Root $Folder
        $script:Backup = Join-Parts $script:Case 'backup'
        $script:BackupEntries = $null
        $swap = {
            [System.IO.Directory]::Move($script:Linked, $script:Backup)
            New-Link $script:Linked $script:Backup
            $script:BackupEntries = @(Get-Entries $script:Backup)
        }
        if ($When -eq 'after the plan') { & $swap }
        else {
            $script:Swap = $swap
            $script:After = {
                param($Path)
                if ($null -eq $script:BackupEntries -and -not $Path.StartsWith($script:Linked, [System.StringComparison]::OrdinalIgnoreCase)) { . $script:Swap }
            }
        }
        $null = Invoke-SwSetupRemoval -Plan $plan -RemoveSettings $true
        $script:BackupEntries | Should -Not -BeNullOrEmpty
        Get-Entries $script:Backup | Should -Be $script:BackupEntries
        Test-IsLink $script:Linked | Should -BeTrue
    }

    It 'Takes no lock through a work folder that is a link (S-4)' {
        New-Install
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        $target = Join-Parts $script:Case 'elsewhere'
        Write-Text (Join-Parts $target 'new' 'important.txt') 'important'
        New-Link (Join-Parts $script:Root '.sweepr-update') $target
        Mock Open-SwSetupLock { return & $script:RealOpen -Root $Root }
        $before = Get-Snapshot
        $result = Invoke-SwSetupRemoval -Plan $plan -RemoveSettings $true
        $result.Success | Should -BeFalse
        $result.Changed | Should -BeFalse
        $result.Message | Should -Match 'linked|through a link'
        Should -Invoke Open-SwSetupLock -Times 0 -Exactly
        Get-Snapshot | Should -Be $before
    }

    It 'Refuses when the work folder is a link once the lock is taken (S-4)' {
        New-Install
        $script:Elsewhere = Join-Parts $script:Case 'elsewhere'
        Write-Text (Join-Parts $script:Elsewhere 'new' 'important.txt') 'important'
        $files = @(Get-Files $script:Root)
        $before = Get-Entries $script:Elsewhere
        Mock Open-SwSetupLock {
            New-Link (Join-Parts $script:Root '.sweepr-update') $script:Elsewhere
            return & $script:RealOpen -Root $Root
        }
        $result = Invoke-Removal
        $result.Success | Should -BeFalse
        $result.Changed | Should -BeFalse
        $result.Message | Should -Match 'linked|through a link'
        Get-Entries $script:Elsewhere | Should -Be $before
        @(Get-Files $script:Root | Where-Object { $_ -ne '.sweepr-update' }) | Should -Be $files
    }
}

Describe 'Rests in the work folder (LD-8)' {
    BeforeEach {
        New-Install
        $script:Work = Join-Parts $script:Root '.sweepr-update'
    }

    It 'Stops before the first program file while <Entry> cannot be deleted, and the next run clears all (LD-7)' -ForEach @(
        @{ Entry = 'new/lib/x.ps1' }
        @{ Entry = 'copy/sweepr.ps1' }
        @{ Entry = 'swap.tmp' }
        @{ Entry = 'recover.ps1' }
    ) {
        $path = Join-Relative $script:Work $Entry
        Write-Text $path "left $Entry"
        Add-Own
        $script:Held["left $Entry"] = $true
        # Program files, cache, settings, shortcut and PATH entry are all still as they are.
        $before = Get-Snapshot
        Invoke-Remove -Answer 'y', 'y' | Should -Be 1
        $top = Join-Parts $script:Work $Entry.Split('/')[0]
        Get-Output | Should -Match ('Sweepr was not removed completely: ' + [regex]::Escape($top) + '[^\n]*: [^\n]+\. Run the command again\.')
        Get-Output | Should -Not -Match 'Install Sweepr again|Sweepr was removed'
        Get-KeptLines (Join-Parts $script:Root 'notizen.txt') 'not from Sweepr' | Should -HaveCount 1
        @($script:Log | Where-Object { $_.Action -ceq 'FAILED' }).Count | Should -BeGreaterThan 0
        @($script:Log | Where-Object { $_.Action -ceq 'REMOVED' }) | Should -BeNullOrEmpty
        $script:Held.Clear()
        Get-Snapshot | Should -Be $before

        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        Get-Output | Should -Match 'Sweepr was removed\.'
        [System.IO.File]::Exists($path) | Should -BeFalse
        [System.IO.File]::Exists((Join-Parts $script:Root 'sweepr.ps1')) | Should -BeFalse
        [System.IO.File]::Exists($script:Shortcut) | Should -BeFalse
    }

    It 'Clears what an update staged before it deletes the first program file (LD-7)' {
        $staged = @((Join-Relative $script:Work 'new/lib/x.ps1'), (Join-Relative $script:Work 'copy/sweepr.ps1'))
        foreach ($path in $staged) { Write-Text $path 'staged' }
        $files = @(Get-Files $script:Root | Where-Object { $_ -notlike '.sweepr-update/*' } | ForEach-Object { Join-Relative $script:Root $_ })
        (Invoke-Removal).Success | Should -BeTrue
        $first = @($files | ForEach-Object { $script:Order.IndexOf($_) } | Where-Object { $_ -ge 0 } | Sort-Object)[0]
        foreach ($path in $staged) {
            $at = $script:Order.IndexOf($path)
            $at | Should -BeGreaterThan -1 -Because "$path is removed"
            $at | Should -BeLessThan $first -Because "$path goes before the program"
        }
    }

    It 'Keeps <Entry>, which is not from Sweepr, and names it (LD-8)' -ForEach @(
        @{ Entry = 'mine.txt' }
        @{ Entry = 'notes/a.txt' }
    ) {
        $path = Join-Relative $script:Work $Entry
        Write-Text $path 'mine'
        Write-Text (Join-Parts $script:Work 'lock') ''
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        [System.IO.File]::ReadAllText($path) | Should -BeExactly 'mine'
        $top = Join-Parts $script:Work $Entry.Split('/')[0]
        @(Get-Lines ('^\W*Kept: ' + [regex]::Escape($top) + '[^\n]* \(not from Sweepr\)')).Count | Should -Be 1
        @(Get-Lines '^\W*Kept: .*[\\/]lock \(') | Should -BeNullOrEmpty
        Get-Output | Should -Match 'Sweepr was removed\.'
    }

    It 'Previews what goes and what stays of the work folder (LD-3)' {
        Write-Text (Join-Parts $script:Work 'new' 'lib' 'x.ps1') 'staged'
        Write-Text (Join-Parts $script:Work 'recover.ps1') 'recover'
        Write-Text (Join-Parts $script:Work 'mine.txt') 'mine'
        Write-Text (Join-Parts $script:Work 'lock') ''
        $before = Get-Snapshot
        Invoke-Remove -DryRun | Should -Be 0
        foreach ($name in 'new', 'recover.ps1') {
            @(Get-Lines ('^\W*Would remove: ' + [regex]::Escape((Join-Parts $script:Work $name)))).Count | Should -BeGreaterThan 0 -Because "$name goes"
        }
        Get-KeptLines (Join-Parts $script:Work 'mine.txt') 'not from Sweepr' 'Would keep' | Should -HaveCount 1
        @(Get-Lines '^\W*Would remove: .*mine\.txt') | Should -BeNullOrEmpty
        @(Get-Lines '^\W*Would keep: .*[\\/]lock \(') | Should -BeNullOrEmpty
        Get-Snapshot | Should -Be $before
    }
}

Describe 'The preview only reads (LD-3)' {
    BeforeEach { New-Install }

    # A real open file: another reader is let in, whoever wants the file for itself or for writing on Windows
    # is not.
    It 'Previews while another process has <Name> open, which only the run refuses (LD-3)' -ForEach @(
        @{ Name = 'lib/core/ui.ps1' }
        @{ Name = 'sweepr.ps1' }
        @{ Name = 'sweepr-files.txt' }
        @{ Name = 'bin/analyze.exe' }
    ) {
        $path = Join-Relative $script:Root $Name
        [System.IO.File]::SetAttributes($path, [System.IO.FileAttributes]::ReadOnly)
        Mock Test-SwSetupFileFree { return & $script:RealFree -Path $Path }
        Mock Open-SwSetupLock { return & $script:RealOpen -Root $Root }
        $before = Get-Snapshot
        $stream = [System.IO.File]::Open($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        try {
            Invoke-Remove -DryRun | Should -Be 0
            Get-Output | Should -Match 'Dry run: nothing was changed\.'
            Get-Output | Should -Not -Match 'is in use'
            @(Get-Lines ('^\W*Would remove: ' + [regex]::Escape($path) + '\s*$')).Count | Should -Be 1
            Should -Invoke Test-SwSetupFileFree -Times 0 -Exactly
            Should -Invoke Open-SwSetupLock -Times 0 -Exactly
            Get-Snapshot | Should -Be $before
        }
        finally { $stream.Dispose() }

        # The run asks for the file, without its write protection, and gets it only when it is free.
        [System.IO.File]::SetAttributes($path, [System.IO.FileAttributes]::Normal)
        $before = Get-Snapshot
        $stream = [System.IO.File]::Open($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        try {
            Invoke-Remove -Answer 'y', 'y' | Should -Be 1
            Get-Output | Should -Match ([regex]::Escape("$path is in use. Close other Sweepr windows and try again. Nothing was changed."))
            Get-Snapshot | Should -Be $before
        }
        finally { $stream.Dispose() }
    }
}

Describe 'A removal stopped with Ctrl+C (LD-8)' {
    It 'Logs what was deleted and names what stays when it is stopped during the <When> (LD-8)' -ForEach @(
        @{ When = 'cache' }
        @{ When = 'settings' }
    ) {
        New-Install
        Write-Text (Join-Parts $script:Root 'notizen.txt') 'my notes'
        Write-Text (Join-Parts $script:Root 'bin' 'clean.ps1') 'edited'
        $signal = Join-Parts $script:Case 'paused'
        $pause = $script:Cache
        if ($When -eq 'settings') { $pause = $script:Settings }
        $log = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
        # The run waits after one deletion, where it is then stopped. The seams of this test do not reach
        # another runspace, so they are replaced inside it.
        $run = {
            param($Removal, $Root, $Known, $Log, $Signal, $Pause)
            # The modules take the data folders from the profile while they are loaded.
            $before = $env:USERPROFILE
            $env:USERPROFILE = $Known['Profile']
            try { . $Removal } finally { $env:USERPROFILE = $before }
            $script:SwSetupRetrySeconds = 1
            $script:Known = $Known
            $script:Log = $Log
            $script:Signal = $Signal
            $script:Pause = $Pause + [System.IO.Path]::DirectorySeparatorChar
            $script:Matched = 0
            $script:InnerRemove = (Get-Command -Name Remove-SwSetupEntry -CommandType Function).ScriptBlock
            function Get-SwSetupKnownFolder { param([string]$Name) return $script:Known[$Name] }
            function Get-SwSetupUserPath { return [pscustomobject]@{ Value = 'C:\other'; Kind = 'ExpandString' } }
            function Set-SwSetupUserPath { param($Value, $Kind) }
            function Send-SwSetupEnvironmentChange { }
            function Get-SwSetupShortcut { return $null }
            function Get-SwUninstallSessionType { return 'Normal' }
            function Test-SwInteractiveOutput { return $true }
            function Read-Host { return 'y' }
            function Write-Host { param($Object) [void]$script:Log.Add("output: $Object") }
            function Write-SwOperation { param($Action, $Path, $Detail) [void]$script:Log.Add("$Action|$Path|$Detail") }
            function Remove-SwSetupEntry {
                param($Path)
                & $script:InnerRemove -Path $Path
                # After the second one there, so that the first is certainly noted as deleted.
                if (([string]$Path).StartsWith($script:Pause, [System.StringComparison]::OrdinalIgnoreCase) -and ++$script:Matched -eq 2) {
                    [System.IO.File]::WriteAllText($script:Signal, '')
                    Start-Sleep -Seconds 600
                }
            }
            [void](Invoke-SwSetupRemoveMain -Root $Root -DryRun $false)
        }
        $shell = [powershell]::Create()
        try {
            [void]$shell.AddScript($run.ToString())
            $code = [System.IO.Path]::Combine($script:CodeCopy, 'lib', 'setup', 'removal.ps1')
            foreach ($argument in $code, $script:Root, $script:Known, $log, $signal, $pause) { [void]$shell.AddArgument($argument) }
            $handle = $shell.BeginInvoke()
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            # A run that ends early leaves the loop at once; the limit only has to suit a slow, busy machine.
            while (-not [System.IO.File]::Exists($signal) -and -not $handle.IsCompleted -and $watch.Elapsed.TotalSeconds -lt 300) { Start-Sleep -Milliseconds 50 }
            if (-not [System.IO.File]::Exists($signal)) {
                # Enumerating the error stream would wait for the end of the run, so read it by index.
                $errors = for ($i = 0; $i -lt $shell.Streams.Error.Count; $i++) { [string]$shell.Streams.Error[$i] }
                $said = @($log.ToArray()) -join '; '
                throw "the run did not reach the stop point: ended=$($handle.IsCompleted) after $([int]$watch.Elapsed.TotalSeconds) s; errors: $(@($errors) -join '; '); log and output: $said"
            }
            $shell.Stop()
        }
        finally { $shell.Dispose() }

        $gone = @($script:Program.Keys | Where-Object { -not [System.IO.File]::Exists((Join-Relative $script:Root $_)) })
        $gone.Count | Should -BeGreaterThan 0
        $lines = @($log.ToArray())
        @($lines | Where-Object { $_ -eq "REMOVED|$($script:Root)|program files: $($gone.Count)" }).Count | Should -Be 1 -Because ($lines -join '; ')
        if ($When -eq 'settings') {
            foreach ($folder in $script:Cache, $script:Settings) {
                @($lines | Where-Object { $_.StartsWith("REMOVED|$folder|", [System.StringComparison]::OrdinalIgnoreCase) }).Count | Should -Be 1 -Because ($lines -join '; ')
            }
        }
        foreach ($kept in "$(Join-Parts $script:Root 'notizen.txt') (not from Sweepr)", "$(Join-Parts $script:Root 'bin' 'clean.ps1') (changed after installation)") {
            @($lines | Where-Object { $_ -eq "output: Kept: $kept" }).Count | Should -Be 1 -Because ($lines -join '; ')
        }
        $lock = Open-SwSetupLock -Root $script:Root
        try { $lock | Should -Not -BeNullOrEmpty }
        finally { if ($null -ne $lock) { $lock.Dispose() } }
    }
}

Describe 'A data folder with a Git clone or the program folder (LD-6)' {
    It 'Keeps <Folder>/sweepr as it is while it is <Where> (S-6)' -ForEach @(
        @{ Folder = '.cache'; Place = '.cache/sweepr'; Where = 'the clone itself' }
        @{ Folder = '.cache'; Place = '.cache/sweepr/src'; Where = 'holding the clone' }
        @{ Folder = '.cache'; Place = '.cache'; Where = 'inside the clone' }
        @{ Folder = '.config'; Place = '.config/sweepr'; Where = 'the clone itself' }
        @{ Folder = '.config'; Place = '.config/sweepr/src'; Where = 'holding the clone' }
        @{ Folder = '.config'; Place = '.config'; Where = 'inside the clone' }
    ) {
        New-Case
        $script:Root = Join-Relative $script:Known.Profile $Place
        foreach ($name in $script:Program.Keys) { Write-Text (Join-Relative $script:Root $name) ([string]$script:Program[$name]) }
        Add-GitEntry $script:Root
        Add-Integration
        Add-Cache
        Add-Settings
        $data = Join-Parts $script:Known.Profile $Folder 'sweepr'
        $clone = Get-Entries $script:Root
        $before = Get-Entries $data
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        Get-Entries $data | Should -Be $before
        Get-Entries $script:Root | Should -Be $clone
        Get-KeptLines $data $script:GitReason | Should -HaveCount 1
        # Settings that stay are not asked about.
        $script:Asked.Count | Should -Be $(if ($Folder -eq '.config') { 1 } else { 2 })
        $script:PathValue | Should -BeExactly 'C:\other;%JAVA%\bin'
        [System.IO.File]::Exists($script:Shortcut) | Should -BeFalse
    }

    It 'Keeps <Folder>/sweepr of an installation while it holds <Entry> (S-6)' -ForEach @(
        @{ Folder = '.cache'; Entry = 'a .git folder' }
        @{ Folder = '.cache'; Entry = 'a .git file' }
        @{ Folder = '.config'; Entry = 'a .git folder' }
        @{ Folder = '.config'; Entry = 'a .git file' }
    ) {
        New-Install
        $data = Join-Parts $script:Known.Profile $Folder 'sweepr'
        Add-GitEntry (Join-Parts $data 'tools' 'dotfiles') $Entry
        $before = Get-Entries $data
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        Get-Entries $data | Should -Be $before
        Get-KeptLines $data $script:GitReason | Should -HaveCount 1
        Get-Output | Should -Match 'Sweepr was removed\.'
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
    }

    It 'Says in the preview that <Folder>/sweepr with a Git clone stays (LD-6)' -ForEach @(
        @{ Folder = '.cache' }
        @{ Folder = '.config' }
    ) {
        New-Install
        $data = Join-Parts $script:Known.Profile $Folder 'sweepr'
        Add-GitEntry (Join-Parts $data 'dotfiles')
        $before = Get-Snapshot
        Invoke-Remove -DryRun | Should -Be 0
        Get-KeptLines $data $script:GitReason 'Would keep' | Should -HaveCount 1
        @(Get-Lines ('^\W*Would (remove|ask first): ' + [regex]::Escape($data))) | Should -BeNullOrEmpty
        Get-Snapshot | Should -Be $before
    }

    It 'Looks again for a Git clone in <Folder>/sweepr when it appears <When> (LD-6)' -ForEach @(
        @{ Folder = '.cache'; When = 'after the plan' }
        @{ Folder = '.cache'; When = 'while the program files go' }
        @{ Folder = '.config'; When = 'after the plan' }
        @{ Folder = '.config'; When = 'while the program files go' }
    ) {
        New-Install
        $data = Join-Parts $script:Known.Profile $Folder 'sweepr'
        $before = Get-Entries $data
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        $script:Target = Join-Parts $data 'dotfiles'
        if ($When -eq 'after the plan') { Add-GitEntry $script:Target }
        else { $script:Hook = { if ($script:Changes -eq 0) { Add-GitEntry $script:Target } } }
        $result = Invoke-SwSetupRemoval -Plan $plan -RemoveSettings $true
        $result.Success | Should -BeTrue -Because $result.Message
        @(Get-Entries $data | Where-Object { $_ -notlike 'dotfiles/*' }) | Should -Be $before
        @($result.Kept | Where-Object { $_.Reason -ceq $script:GitReason }).Count | Should -Be 1
    }
}

Describe 'A data folder that cannot be read whole (LD-6)' {
    BeforeEach {
        New-Install
        # A clone in a folder that the listing can be refused for. Bare: not a clone yet.
        function script:Add-Closed([string]$Data, [switch]$Bare) {
            $folder = Join-Parts $Data 'dotfiles'
            if (-not $Bare) { Add-GitEntry $folder }
            Write-Text (Join-Parts $folder 'work.txt') 'my work'
            return $folder
        }
        # A run that deletes what it had to keep leaves no folder to give the right back for.
        function script:Restore-Listing([string]$Folder) {
            if ([System.IO.Directory]::Exists($Folder)) { Set-Listing $Folder $true }
        }
        function script:Test-Denied([string]$Folder) {
            try { $null = [System.IO.Directory]::GetFileSystemEntries($Folder) } catch { return $true }
            return $false
        }
    }

    It 'Keeps <Folder>/sweepr whole while a folder in it cannot be listed <When> (LD-6)' -ForEach @(
        foreach ($folderName in '.cache', '.config') {
            foreach ($time in 'all along', 'only when the plan is made', 'up to the look before deleting', 'only after the plan') {
                @{ Folder = $folderName; When = $time }
            }
        }
    ) {
        $data = Join-Parts $script:Known.Profile $Folder 'sweepr'
        # For the plan to see no clone in the last case, it turns up with the refusal.
        $script:Closed = Add-Closed $data -Bare:($When -eq 'only after the plan')
        $script:Data = $data + [System.IO.Path]::DirectorySeparatorChar
        $script:Before = Get-Entries $data
        try {
            Set-Listing $script:Closed $false
            if (-not (Test-Denied $script:Closed)) { Set-ItResult -Skipped -Because 'this account can list every folder'; return }
            if ($When -eq 'only after the plan') { Set-Listing $script:Closed $true }
            # The questions come between the plan and the removal.
            if ($When -eq 'only when the plan is made') { $script:OnAsk = { Restore-Listing $script:Closed } }
            if ($When -eq 'only after the plan') {
                $script:OnAsk = {
                    if (Test-Denied $script:Closed) { return }
                    Add-GitEntry $script:Closed
                    $script:Before = Get-Entries ([System.IO.Path]::GetDirectoryName($script:Closed))
                    Set-Listing $script:Closed $false
                }
            }
            # Listable again as soon as something of the folder is deleted.
            $script:After = { param($Path) if ($Path.StartsWith($script:Data, [System.StringComparison]::OrdinalIgnoreCase)) { Restore-Listing $script:Closed } }
            $code = Invoke-Remove -Answer 'y', 'y'
        }
        finally { Restore-Listing $script:Closed }
        $code | Should -Be 0
        Get-Entries $data | Should -Be $script:Before
        Get-KeptLines $data 'cannot be read' | Should -HaveCount 1
        Get-Output | Should -Match 'Sweepr was removed\.'
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
    }

    It 'Says in the preview that <Folder>/sweepr stays while a folder in it cannot be listed (LD-6)' -ForEach @(
        @{ Folder = '.cache' }
        @{ Folder = '.config' }
    ) {
        $data = Join-Parts $script:Known.Profile $Folder 'sweepr'
        $closed = Add-Closed $data
        $before = Get-Snapshot
        Set-Listing $closed $false
        try {
            if (-not (Test-Denied $closed)) { Set-ItResult -Skipped -Because 'this account can list every folder'; return }
            Invoke-Remove -DryRun | Should -Be 0
        }
        finally { Set-Listing $closed $true }
        Get-KeptLines $data 'cannot be read' 'Would keep' | Should -HaveCount 1
        @(Get-Lines ('^\W*Would (remove|ask first): ' + [regex]::Escape($data))) | Should -BeNullOrEmpty
        Get-Snapshot | Should -Be $before
    }

    It 'Leaves a clone when <Entry> turns up <Where> a cache folder that was not listed yet (LD-6)' -ForEach @(
        @{ Entry = 'a .git folder'; Where = 'at the top of'; Below = '' }
        @{ Entry = 'a .git file'; Where = 'at the top of'; Below = '' }
        @{ Entry = 'a .git folder'; Where = 'deeper inside'; Below = 'src' }
    ) {
        # Two folders alike: whichever is emptied first, the other one has not been listed then.
        foreach ($name in 'one', 'two') {
            foreach ($file in 'a.bin', 'b.bin') { Write-Text (Join-Parts $script:Cache $name $Below $file) "cached $name $file" }
        }
        $script:Entry = $Entry
        $script:Below = $Below
        $script:Clone = $null
        $script:CloneEntries = $null
        $script:After = {
            param($Path)
            if ($null -ne $script:Clone) { return }
            foreach ($name in 'one', 'two') {
                if (-not $Path.StartsWith((Join-Parts $script:Cache $name) + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
                $other = 'one'
                if ($name -eq 'one') { $other = 'two' }
                $script:Clone = Join-Parts $script:Cache $other $script:Below
                Add-GitEntry $script:Clone $script:Entry
                Write-Text (Join-Parts $script:Clone 'work.txt') 'my work'
                $script:CloneEntries = @(Get-Entries $script:Clone)
            }
        }
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        $script:Clone | Should -Not -BeNullOrEmpty
        Get-Entries $script:Clone | Should -Be $script:CloneEntries
        @(Get-Lines ('^\W*Kept: ' + [regex]::Escape($script:Cache) + '[^\n]* \(' + [regex]::Escape($script:GitReason) + '\)\s*$')).Count | Should -Be 1
        # The rest of the removal goes on.
        Get-Output | Should -Match 'Sweepr was removed\.'
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
        [System.IO.File]::Exists((Join-Parts $script:Settings 'whitelist.txt')) | Should -BeFalse
    }
}

Describe 'Cache and settings (LD-6)' {
    BeforeEach { New-Install }

    It 'Deletes the cache with its content, a link in it only as a link (S-4)' {
        $target = Join-Parts $script:Case 'elsewhere'
        Write-Text (Join-Parts $target 'important.txt') 'important'
        New-Link (Join-Parts $script:Cache 'icons' 'link') $target
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        [System.IO.Directory]::Exists($script:Cache) | Should -BeFalse
        Get-Entries $target | Should -Be @('important.txt=important')
    }

    It 'Deletes only the named settings files and names the two others (LD-6)' {
        Get-ChildItem -LiteralPath $script:Settings -File | Where-Object { $_.Name -notin 'whitelist.txt', 'operations.log', 'notiz.txt' } | ForEach-Object { [System.IO.File]::Delete($_.FullName) }
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        @(Get-Files $script:Settings) | Should -Be @('notiz.txt', 'operations.log')
        @(Get-Lines '^\W*Kept: ').Count | Should -Be 2
    }

    It 'Keeps a linked settings file and its target (S-4)' {
        $file = Join-Parts $script:Settings 'whitelist.txt'
        [System.IO.File]::Delete($file)
        Write-Text (Join-Parts $script:Case 'outside.txt') 'outside'
        New-Link $file (Join-Parts $script:Case 'outside.txt')
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        Test-IsLink $file | Should -BeTrue
        [System.IO.File]::ReadAllText((Join-Parts $script:Case 'outside.txt')) | Should -BeExactly 'outside'
    }

    It 'Handles the emptied settings folder with SWEEPR_NO_OPLOG <Value>: <Result> (LD-6)' -ForEach @(
        @{ Value = $null; Result = 'kept'; Extra = '' }
        @{ Value = '1'; Result = 'removed'; Extra = '' }
        @{ Value = '1'; Result = 'kept because of another file'; Extra = 'notiz.txt' }
    ) {
        foreach ($name in $script:Staying.Keys) { [System.IO.File]::Delete((Join-Parts $script:Settings $name)) }
        if ($Extra) { Write-Text (Join-Parts $script:Settings $Extra) 'mine' }
        $env:SWEEPR_NO_OPLOG = $Value
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        [System.IO.Directory]::Exists($script:Settings) | Should -Be ($Result -ne 'removed')
    }

    It 'Deletes nothing through a linked <Folder> (S-4)' -ForEach @(
        @{ Folder = '.cache' }
        @{ Folder = '.cache/sweepr' }
        @{ Folder = '.config' }
        @{ Folder = '.config/sweepr' }
    ) {
        $path = Join-Relative $script:Known.Profile $Folder
        $target = Join-Parts $script:Case 'elsewhere'
        [System.IO.Directory]::Move($path, $target)
        New-Link $path $target
        $before = Get-Entries $target
        $null = Invoke-Remove -Answer 'y', 'y'
        Get-Entries $target | Should -Be $before
        Test-IsLink $path | Should -BeTrue
        (@(Get-Lines '^\W*Kept: ') -join "`n") | Should -Match 'linked folder'
    }

    It 'Deletes nothing through <Folder> that became a link after the plan (S-4)' -ForEach @(
        @{ Folder = '.cache' }
        @{ Folder = '.config' }
    ) {
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        $path = Join-Parts $script:Known.Profile $Folder
        $target = Join-Parts $script:Case 'elsewhere'
        [System.IO.Directory]::Move($path, $target)
        New-Link $path $target
        $before = Get-Entries $target
        $result = Invoke-SwSetupRemoval -Plan $plan -RemoveSettings $true
        Get-Entries $target | Should -Be $before
        Test-IsLink $path | Should -BeTrue
        @($result.Kept | ForEach-Object { $_.Reason }) | Should -Contain 'linked folder'
    }

    It 'Deletes nothing behind <Folder> that becomes a link while it is emptied (S-4)' -ForEach @(
        @{ Folder = '.cache'; Within = '.cache/sweepr' }
        @{ Folder = '.cache/sweepr'; Within = '.cache/sweepr' }
        @{ Folder = '.cache/sweepr/icons'; Within = '.cache/sweepr/icons' }
        @{ Folder = '.config'; Within = '.config/sweepr' }
        @{ Folder = '.config/sweepr'; Within = '.config/sweepr' }
    ) {
        # The folder being emptied holds files only: whichever goes first, another one is left beside it.
        Write-Text (Join-Parts $script:Cache 'totals.json') 'cached totals'
        if ($Folder -eq '.cache/sweepr/icons') { Write-Text (Join-Parts $script:Cache 'icons' 'b.bin') 'second icon' }
        else { [System.IO.Directory]::Delete((Join-Parts $script:Cache 'icons'), $true) }
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        $script:Linked = Join-Relative $script:Known.Profile $Folder
        $script:Within = (Join-Relative $script:Known.Profile $Within) + [System.IO.Path]::DirectorySeparatorChar
        $script:Backup = Join-Parts $script:Case 'backup'
        $script:BackupEntries = $null
        $script:After = {
            param($Path)
            if ($null -ne $script:BackupEntries -or -not $Path.StartsWith($script:Within, [System.StringComparison]::OrdinalIgnoreCase)) { return }
            [System.IO.Directory]::Move($script:Linked, $script:Backup)
            New-Link $script:Linked $script:Backup
            $script:BackupEntries = @(Get-Entries $script:Backup)
        }
        $null = Invoke-SwSetupRemoval -Plan $plan -RemoveSettings $true
        $script:BackupEntries | Should -Not -BeNullOrEmpty
        Get-Entries $script:Backup | Should -Be $script:BackupEntries
    }

    It 'Leaves cache and settings when the profile of the session is not the one Windows names (S-3)' {
        $other = Join-Parts $script:Case 'Users' 'Other'
        Write-Text (Join-Parts $other '.config' 'sweepr' 'whitelist.txt') 'theirs'
        Write-Text (Join-Parts $other '.cache' 'sweepr' 'sizes.json') 'theirs'
        $env:USERPROFILE = $other
        $script:Config = @{ ConfigPath = (Join-Parts $other '.config' 'sweepr'); CachePath = (Join-Parts $other '.cache' 'sweepr'); WhitelistFile = (Join-Parts $other '.config' 'sweepr' 'whitelist.txt') }
        $theirs = Get-Entries $other
        $cache = Get-Entries $script:Cache
        $settings = Get-Entries $script:Settings
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        Get-Entries $other | Should -Be $theirs
        Get-Entries $script:Cache | Should -Be $cache
        Get-Entries $script:Settings | Should -Be $settings
        (@(Get-Lines '^\W*Kept: ') -join "`n") | Should -Match 'not the folder Windows names for this user'
    }

    It 'Leaves everything of SWEEPR_DATA_DIR and of the profile, names the folder and asks once (LD-6)' {
        $data = Join-Parts $script:Case 'daten'
        Write-Text (Join-Parts $data 'config' 'whitelist.txt') 'mine'
        Write-Text (Join-Parts $data 'cache' 'sizes.json') 'mine'
        $env:SWEEPR_DATA_DIR = $data
        $script:Config = @{ ConfigPath = (Join-Parts $data 'config'); CachePath = (Join-Parts $data 'cache'); WhitelistFile = (Join-Parts $data 'config' 'whitelist.txt') }
        $before = @(Get-Entries $data) + @(Get-Entries $script:Cache) + @(Get-Entries $script:Settings)
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        $script:Asked.Count | Should -Be 1
        @(Get-Entries $data) + @(Get-Entries $script:Cache) + @(Get-Entries $script:Settings) | Should -Be $before
        Get-Output | Should -Match ([regex]::Escape("Your Sweepr data stays in $data."))
    }
}

Describe 'Removing the installation the code runs from (LD-7)' {
    It 'Has loaded every module before it deletes the first file (LD-7)' {
        New-Case
        Copy-Item -LiteralPath (Join-Parts $script:RepoRoot 'lib') -Destination (Join-Parts $script:Root 'lib') -Recurse -Force
        $files = [ordered]@{}
        foreach ($name in 'sweepr.ps1', 'install.ps1', 'VERSION', 'sw.cmd', 'sweepr.cmd', 'bin/remove.ps1') {
            Write-Text (Join-Relative $script:Root $name) "own $name"
        }
        foreach ($name in @(Get-Files $script:Root)) { $files[$name] = [System.IO.File]::ReadAllText((Join-Relative $script:Root $name)) }
        $names = [string[]]@($files.Keys)
        [System.Array]::Sort($names, [System.StringComparer]::Ordinal)
        $list = foreach ($name in $names) { (& $script:RealHash -Path (Join-Relative $script:Root $name)) + '  ' + $name }
        Write-Text (Join-Parts $script:Root 'sweepr-files.txt') (($list -join "`n") + "`n")

        $quote = { param($Text) "'" + $Text.Replace("'", "''") + "'" }
        $known = @($script:Known.Keys | ForEach-Object { "'$_' = " + (& $quote $script:Known[$_]) }) -join '; '
        $child = Join-Parts $script:Case 'child.ps1'
        Write-Text $child @"
. $(& $quote (Join-Parts $script:Root 'lib' 'setup' 'removal.ps1'))
`$swTestFolders = @{ $known }
function Get-SwSetupKnownFolder { param([string]`$Name) return `$swTestFolders[`$Name] }
function Get-SwSetupUserPath { return [pscustomobject]@{ Value = 'C:\other'; Kind = 'ExpandString' } }
function Set-SwSetupUserPath { param(`$Value, `$Kind) }
function Send-SwSetupEnvironmentChange { }
function Get-SwSetupShortcut { return `$null }
function Get-SwUninstallSessionType { return 'Normal' }
function Test-SwInteractiveOutput { return `$true }
function Read-Host { return 'y' }
function Write-SwOperation { param(`$Action, `$Path, `$Detail) }
`$script:Config = @{ ConfigPath = $(& $quote $script:Settings); CachePath = $(& $quote $script:Cache); WhitelistFile = '' }
'CODE=' + (Invoke-SwSetupRemoveMain -Root $(& $quote $script:Root) -DryRun `$false)
"@
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = (Get-Process -Id $PID).Path
        $info.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $child + '"'
        $info.UseShellExecute = $false
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.EnvironmentVariables['USERPROFILE'] = $script:Known.Profile
        $info.EnvironmentVariables['HOME'] = $script:Known.Profile
        $process = [System.Diagnostics.Process]::Start($info)
        $out = $process.StandardOutput.ReadToEndAsync()
        $err = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(120000)) { $process.Kill(); throw 'child PowerShell timed out' }
        if (-not [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($out, $err), 30000)) { throw 'the output of the child process did not end' }
        $out.Result | Should -Match 'CODE=0' -Because ($out.Result + $err.Result)
        [System.IO.Directory]::Exists($script:Root) | Should -BeFalse
    }
}

Describe 'Rules for the source of removal.ps1' {
    BeforeAll {
        function Get-Ast {
            if (-not [System.IO.File]::Exists($script:RemovalFile)) { throw "missing file: $($script:RemovalFile)" }
            $tokens = $null
            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:RemovalFile, [ref]$tokens, [ref]$errors)
            if (@($errors).Count -gt 0) { throw 'parse errors' }
            return $ast
        }
        function Get-Calls {
            $ast = Get-Ast
            foreach ($node in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
                [pscustomobject]@{ Kind = 'Command'; Name = [string]$node.GetCommandName(); Type = ''; Text = $node.Extent.Text }
            }
            foreach ($node in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)) {
                $type = ''
                if ($node.Expression -is [System.Management.Automation.Language.TypeExpressionAst]) { $type = $node.Expression.TypeName.FullName -replace '^System\.', '' }
                [pscustomobject]@{ Kind = 'Method'; Name = [string]$node.Member.Extent.Text; Type = $type; Text = $node.Extent.Text }
            }
        }
    }

    It 'Loads the swap and the integration, writes nothing and creates nothing (LB-1)' {
        $folder = Join-Parts ([string]$TestDrive) ([guid]::NewGuid().ToString('N').Substring(0, 8))
        [void][System.IO.Directory]::CreateDirectory($folder)
        Push-Location -LiteralPath $folder
        try { $output = @(. $script:RemovalFile *>&1) } finally { Pop-Location }
        $output.Count | Should -Be 0
        @([System.IO.Directory]::GetFileSystemEntries($folder)).Count | Should -Be 0
        foreach ($name in 'Invoke-SwSetupSwap', 'Remove-SwSetupShortcut', 'Get-SwSetupRemovalPlan', 'Invoke-SwSetupRemoval', 'Invoke-SwSetupRemoveMain') { Get-Command -Name $name -CommandType Function -ErrorAction Stop | Should -Not -BeNullOrEmpty }
    }

    It 'Loads no file inside a function (LD-7)' {
        $ast = Get-Ast
        $inside = foreach ($function in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
            $function.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and ($n.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot -or $n.GetCommandName() -eq 'Import-Module') }, $true)
        }
        @($inside | ForEach-Object { $_.Extent.Text }) | Should -BeNullOrEmpty
    }

    It 'Has no delete call: it removes only through Remove-SwSetupEntry (S-5)' {
        $calls = @(Get-Calls)
        $calls.Count | Should -BeGreaterThan 0
        @($calls | Where-Object {
                ($_.Kind -eq 'Command' -and @('Remove-Item', 'ri', 'rm', 'del', 'erase', 'rd', 'rmdir', 'Clear-Content', 'clc', 'Clear-Item') -contains $_.Name) -or
                ($_.Kind -eq 'Method' -and @('Delete', 'DeleteFile', 'DeleteDirectory') -contains $_.Name)
            } | ForEach-Object { $_.Text }) | Should -BeNullOrEmpty
    }

    It 'Moves nothing and writes neither files nor the registry itself (LD-7)' {
        @(Get-Calls | Where-Object {
                ($_.Kind -eq 'Command' -and @('Move-Item', 'mi', 'move', 'mv', 'Rename-Item', 'rni', 'ren', 'Set-Content', 'sc', 'Add-Content', 'ac', 'Out-File', 'New-Item', 'ni', 'Set-ItemProperty', 'New-ItemProperty', 'Remove-ItemProperty') -contains $_.Name) -or
                ($_.Kind -eq 'Method' -and @('Move', 'MoveTo', 'WriteAllText', 'WriteAllBytes', 'WriteAllLines', 'AppendAllText', 'SetValue', 'DeleteValue', 'CreateSubKey', 'DeleteSubKey', 'DeleteSubKeyTree') -contains $_.Name)
            } | ForEach-Object { $_.Text }) | Should -BeNullOrEmpty
    }

    It 'Starts no program and ends no process (S-10, S-15)' {
        $calls = @(Get-Calls)
        $calls.Count | Should -BeGreaterThan 0
        @($calls | Where-Object {
                $_.Name -match '(?i)^(Start-Process|start|saps|Invoke-Item|ii|Invoke-Expression|iex|cmd|powershell|pwsh|Stop-Process|kill|spps|taskkill|Restart-Computer|Stop-Computer|Stop-Service|Restart-Service|Register-ScheduledTask|schtasks|shutdown)$' -or
                ($_.Kind -eq 'Command' -and $_.Name -match '(?i)\.exe$') -or ($_.Kind -eq 'Method' -and ($_.Name -eq 'Kill' -or ($_.Name -eq 'Start' -and $_.Type -match '(?i)Process')))
            } | ForEach-Object { $_.Text }) | Should -BeNullOrEmpty
        (Get-Ast).Extent.Text | Should -Not -Match '(?i)DELAY_UNTIL_REBOOT'
    }

    It 'Reads no variable from the environment but the three of the setup and of the log (S-3)' {
        $ast = Get-Ast
        $allowed = @('SWEEPR_DRY_RUN', 'SWEEPR_COMPONENTS', 'SWEEPR_DATA_DIR', 'SWEEPR_NO_OPLOG')
        $variables = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] }, $true))
        @($variables | Where-Object { ($_.VariablePath.DriveName -eq 'env' -and $allowed -notcontains ($_.VariablePath.UserPath -replace '^env:', '')) -or $_.VariablePath.UserPath -eq 'HOME' } | ForEach-Object { $_.Extent.Text }) | Should -BeNullOrEmpty
        @(Get-Calls | Where-Object { @('ExpandEnvironmentVariables', 'GetEnvironmentVariables', 'GetTempPath', 'GetTempFileName', 'GetFolderPath') -contains $_.Name }) | Should -BeNullOrEmpty
        @(Get-Calls | Where-Object { ($_.Name -eq 'GetEnvironmentVariable' -or $_.Name -eq 'Get-SwBaseEnv') -and $_.Text -notmatch "'(SWEEPR_DRY_RUN|SWEEPR_COMPONENTS|SWEEPR_DATA_DIR|SWEEPR_NO_OPLOG)'" } | ForEach-Object { $_.Text }) | Should -BeNullOrEmpty
    }

    It 'Opens no network connection (S-8)' {
        (Get-Ast).Extent.Text | Should -Not -Match '(?i)Invoke-WebRequest|Invoke-RestMethod|\biwr\b|\birm\b|WebClient|HttpClient|WebRequest|Start-BitsTransfer|Net\.Sockets'
    }
}
