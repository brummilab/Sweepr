# Sweepr - tests for the plan of a removal (LD-3) and the preview (LD-4) in lib\setup\removal.ps1.
#
# The rule numbers in the test names (LD-, LA- and S-) number the rules and the safety invariants of the
# setup; the other files of removal.ps1 are SwSetupRemovalRun (order of the checks, questions, messages),
# SwSetupRemovalDelete (deleting) and SwSetupRemovalStates (a run that ends after any change).
#
# Interface pinned here:
#   Get-SwSetupRemovalPlan -Root   Kind, Root, ListHash, ProgramFiles, KeptProgram, PathEntries, Shortcut,
#       Cache (Path, Files, Bytes, Problem), Settings, KeptSettings, DataFolder. Entries of KeptProgram and
#       KeptSettings have Path and Reason. Only reads.
#
# Platform notes:
#   - Windows folders, the user PATH, the shortcut, the session and the console are replaced; everything
#     happens in $TestDrive.
#   - Tests marked [W] need Windows and are skipped elsewhere.

BeforeDiscovery {
    $script:IsWindowsHost = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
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

Describe 'The plan of a removal (LD-3)' {
    It 'Holds the own files and the list, and keeps the changed, foreign and kept entries (LD-3)' {
        New-Case
        Write-Program $script:Root ([ordered]@{ 'sweepr.ps1' = 'router'; 'bin/clean.ps1' = 'clean command'; 'lib/core/ui.ps1' = 'ui module' })
        Write-Text (Join-Parts $script:Root 'lib' 'core' 'ui.ps1') 'my ui'
        Write-Text (Join-Parts $script:Root 'notizen.txt') 'my notes'
        Write-Text (Join-Parts $script:Root 'kept-20270101-120000' 'alt.ps1') 'kept earlier'
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        @(Get-Ordered ($plan.ProgramFiles | ForEach-Object { ConvertTo-Name $_ })) | Should -Be @('bin/clean.ps1', 'sweepr-files.txt', 'sweepr.ps1')
        @($plan.KeptProgram).Count | Should -Be 3
        Get-Reason $plan.KeptProgram 'lib/core/ui.ps1' | Should -BeExactly 'changed after installation'
        Get-Reason $plan.KeptProgram 'notizen.txt' | Should -BeExactly 'not from Sweepr'
        Get-Reason $plan.KeptProgram 'kept-20270101-120000' | Should -BeExactly 'kept from an update'
    }

    It 'Names the kind, the folder and the hash of the file list (LD-3)' {
        New-Install
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        $plan.Kind | Should -BeExactly 'Installed'
        $plan.Root | Should -Be $script:Root
        $plan.ListHash | Should -Be (Get-TextHash ([System.IO.File]::ReadAllText((Join-Parts $script:Root 'sweepr-files.txt'))))
        $plan.DataFolder | Should -BeNullOrEmpty
    }

    It 'Counts the tools and unfinished downloads as own by their names (LA-9)' {
        New-Install -Bare
        Write-Text (Join-Parts $script:Root 'bin' 'analyze.exe') 'built here'
        Write-Text (Join-Parts $script:Root 'bin' 'status.exe') 'not in the list'
        Write-Text (Join-Parts $script:Root 'bin' '.sweepr-status-0123456789abcdef0123456789abcdef.download') 'half'
        $names = @((Get-SwSetupRemovalPlan -Root $script:Root).ProgramFiles | ForEach-Object { ConvertTo-Name $_ })
        foreach ($name in 'bin/analyze.exe', 'bin/status.exe', 'bin/.sweepr-status-0123456789abcdef0123456789abcdef.download') { $names | Should -Contain $name }
    }

    It 'Keeps a folder without program files as one entry (LA-9)' {
        New-Install -Bare
        foreach ($name in 'a.txt', 'b.txt', 'tief/c.txt') { Write-Text (Join-Relative (Join-Parts $script:Root 'lib' 'meins') $name) $name }
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        @($plan.KeptProgram).Count | Should -Be 1
        Get-Reason $plan.KeptProgram 'lib/meins' | Should -BeExactly 'not from Sweepr'
    }

    It 'Never plans a listed file that cannot be read for deletion (LA-9)' {
        New-Install -Bare
        $file = Join-Parts $script:Root 'bin' 'clean.ps1'
        $script:Unreadable = @($file)
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        @($plan.ProgramFiles | ForEach-Object { ConvertTo-Name $_ }) | Should -Not -Contain 'bin/clean.ps1'
        # Either the plan keeps it, or the plan already refuses and names it.
        $named = @($plan.KeptProgram | ForEach-Object { ConvertTo-Name $_.Path }) -contains 'bin/clean.ps1'
        if (-not $named) { $plan.Problem | Should -BeExactly "$file is in use. Close other Sweepr windows and try again. Nothing was changed." }
    }

    It 'Keeps a link in the program folder and never looks behind it (S-4)' {
        New-Install -Bare
        $outside = Join-Parts $script:Case 'outside'
        Write-Text (Join-Parts $outside 'x.ps1') 'outside'
        New-Link (Join-Parts $script:Root 'lib' 'extern') $outside
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        @($plan.ProgramFiles | ForEach-Object { ConvertTo-Name $_ } | Where-Object { $_ -like 'lib/extern*' }) | Should -BeNullOrEmpty
        Get-Reason $plan.KeptProgram 'lib/extern' | Should -Match '^(not from Sweepr|linked folder)$'
    }

    It 'Names the PATH entry of this folder and no other (LD-3)' {
        New-Install
        $script:PathValue = 'C:\other;"' + $script:Root + '\";' + $script:Root + '2;D:\sweepr'
        $entries = @((Get-SwSetupRemovalPlan -Root $script:Root).PathEntries)
        $entries.Count | Should -Be 1
        $script:PathValue = 'C:\other'
        @((Get-SwSetupRemovalPlan -Root $script:Root).PathEntries) | Should -BeNullOrEmpty
    }

    It 'Names the shortcut of this folder, and none of another folder (LD-3)' {
        New-Install
        (Get-SwSetupRemovalPlan -Root $script:Root).Shortcut | Should -Not -BeNullOrEmpty
        Write-Text $script:Shortcut (Get-ShortcutArguments ($script:Root + '2'))
        (Get-SwSetupRemovalPlan -Root $script:Root).Shortcut | Should -BeNullOrEmpty
    }

    It 'Describes the cache with its folder, files and size (LD-3)' {
        New-Install
        $cache = (Get-SwSetupRemovalPlan -Root $script:Root).Cache
        $cache.Path | Should -Be $script:Cache
        if ($cache.Files -is [int] -or $cache.Files -is [long]) { $cache.Files | Should -Be 2 } else { @($cache.Files).Count | Should -Be 2 }
        $cache.Bytes | Should -Be ('cached sizes'.Length + 'cached icon'.Length)
        $cache.Problem | Should -BeNullOrEmpty
    }

    It 'Lists the settings it may delete, and those that stay with their reason (LD-6)' {
        New-Install
        Write-Text (Join-Parts $script:Settings 'own' 'x.txt') 'mine'
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        @(Get-Ordered ($plan.Settings | ForEach-Object { ConvertTo-Name $_ $script:Settings })) | Should -Be @(Get-Ordered $script:Deletable)
        foreach ($name in $script:Staying.Keys) { Get-Reason $plan.KeptSettings $name $script:Settings | Should -BeExactly $script:Staying[$name] }
        Get-Reason $plan.KeptSettings 'own' $script:Settings | Should -BeExactly 'not from Sweepr'
    }

    It 'Leaves a linked settings file out of what it may delete (LD-6)' {
        New-Install
        $file = Join-Parts $script:Settings 'whitelist.txt'
        [System.IO.File]::Delete($file)
        Write-Text (Join-Parts $script:Case 'outside.txt') 'outside'
        New-Link $file (Join-Parts $script:Case 'outside.txt')
        @((Get-SwSetupRemovalPlan -Root $script:Root).Settings | ForEach-Object { ConvertTo-Name $_ $script:Settings }) | Should -Not -Contain 'whitelist.txt'
    }

    It 'Names SWEEPR_DATA_DIR and takes neither cache nor settings (LD-6)' {
        New-Install
        $data = Join-Parts $script:Case 'daten'
        Write-Text (Join-Parts $data 'config' 'whitelist.txt') 'mine'
        $env:SWEEPR_DATA_DIR = $data
        $script:Config = @{ ConfigPath = (Join-Parts $data 'config'); CachePath = (Join-Parts $data 'cache'); WhitelistFile = (Join-Parts $data 'config' 'whitelist.txt') }
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        $plan.DataFolder | Should -Be $data
        @($plan.Settings) | Should -BeNullOrEmpty
        if ($null -ne $plan.Cache -and $plan.Cache.Path) { @($plan.Cache.Files | Where-Object { $_ }) | Should -BeNullOrEmpty }
    }

    It 'Takes no cache behind a linked folder and says so (LD-6)' {
        New-Install
        $target = Join-Parts $script:Case 'elsewhere'
        Write-Text (Join-Parts $target 'sweepr' 'important.txt') 'important'
        [System.IO.Directory]::Delete((Join-Parts $script:Known.Profile '.cache'), $true)
        New-Link (Join-Parts $script:Known.Profile '.cache') $target
        [string](Get-SwSetupRemovalPlan -Root $script:Root).Cache.Problem | Should -Match 'linked folder'
    }

    It 'Takes no settings behind a linked folder and says so (LD-6)' {
        New-Install
        $target = Join-Parts $script:Case 'elsewhere'
        Write-Text (Join-Parts $target 'sweepr' 'whitelist.txt') 'important'
        [System.IO.Directory]::Delete((Join-Parts $script:Known.Profile '.config'), $true)
        New-Link (Join-Parts $script:Known.Profile '.config') $target
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        @($plan.Settings) | Should -BeNullOrEmpty
        @($plan.KeptSettings | ForEach-Object { $_.Reason }) | Should -Contain 'linked folder'
    }

    It 'Takes neither cache nor settings of another profile than Windows names (LD-6)' {
        New-Install
        $other = Join-Parts $script:Case 'Users' 'Other'
        Write-Text (Join-Parts $other '.config' 'sweepr' 'whitelist.txt') 'theirs'
        $script:Config = @{ ConfigPath = (Join-Parts $other '.config' 'sweepr'); CachePath = (Join-Parts $other '.cache' 'sweepr'); WhitelistFile = (Join-Parts $other '.config' 'sweepr' 'whitelist.txt') }
        $plan = Get-SwSetupRemovalPlan -Root $script:Root
        [string]$plan.Cache.Problem | Should -Match 'not the folder Windows names for this user'
        @($plan.Settings) | Should -BeNullOrEmpty
        @($plan.KeptSettings | ForEach-Object { $_.Reason }) | Should -Contain 'not the folder Windows names for this user'
    }

    It 'Only reads: nothing changes, nothing is created, nothing is asked or logged (LD-3)' {
        New-Install
        Add-Own
        [System.IO.File]::SetAttributes((Join-Parts $script:Root 'bin' 'clean.ps1'), [System.IO.FileAttributes]::ReadOnly)
        [System.IO.File]::Delete((Join-Parts $script:Settings 'operations.log'))
        $before = Get-Snapshot
        $output = @(Get-SwSetupRemovalPlan -Root $script:Root)
        $output.Count | Should -Be 1
        Get-Snapshot | Should -Be $before
        $script:Order.Count | Should -Be 0
        $script:Asked.Count | Should -Be 0
        $script:Log.Count | Should -Be 0
    }
}

Describe 'The preview of a removal (LD-4)' {
    BeforeEach {
        New-Install
        Add-Own
        Write-Text (Join-Parts $script:Root 'lib' 'core' 'ui.ps1') 'my ui'
    }

    It 'Ends with 0, says that nothing changed and asks nothing, also without a console (LD-4)' {
        $script:Interactive = $false
        Invoke-Remove -DryRun | Should -Be 0
        Get-Output | Should -Match 'Dry run: nothing was changed\.'
        $script:Asked.Count | Should -Be 0
    }

    It 'Changes neither a folder, the PATH, the shortcut nor a log (S-17)' {
        [System.IO.File]::SetAttributes((Join-Parts $script:Root 'bin' 'clean.ps1'), [System.IO.FileAttributes]::ReadOnly)
        [System.IO.File]::Delete((Join-Parts $script:Settings 'operations.log'))
        $before = Get-Snapshot
        Invoke-Remove -DryRun | Should -Be 0
        Get-Snapshot | Should -Be $before
        $script:Order.Count | Should -Be 0
        $script:Log.Count | Should -Be 0
    }

    It 'Says would remove, would ask first and would keep for every entry (LD-4)' {
        Invoke-Remove -DryRun | Should -Be 0
        $remove = @(Get-Lines 'Would remove: ' | ForEach-Object { ($_ -replace '^.*?Would remove: ', '').Replace('\', '/') })
        foreach ($name in @($script:Program.Keys | Where-Object { $_ -ne 'lib/core/ui.ps1' }) + 'sweepr-files.txt') {
            @($remove | Where-Object { $_ -eq $name -or $_.EndsWith('/' + $name) }).Count | Should -Be 1 -Because "$name would be removed"
        }
        @($remove | Where-Object { $_ -match 'Sweepr CLI\.lnk' }).Count | Should -Be 1
        $cache = @($remove | Where-Object { $_.Contains($script:Cache.Replace('\', '/')) })
        $cache.Count | Should -Be 1
        $cache[0].Replace($script:Cache.Replace('\', '/'), '') | Should -Match '\b2\b'
        $ask = @(Get-Lines 'Would ask first: ' | ForEach-Object { $_.Replace('\', '/') })
        $ask.Count | Should -Be $script:Deletable.Count
        foreach ($name in $script:Deletable) { @($ask | Where-Object { $_.EndsWith('/' + $name) }).Count | Should -Be 1 }
        $keep = (@(Get-Lines 'Would keep: ') -join "`n").Replace('\', '/')
        $keep | Should -Match 'bin/mein\.ps1 \(not from Sweepr\)'
        $keep | Should -Match 'lib/core/ui\.ps1 \(changed after installation\)'
        $keep | Should -Match 'kept-20270101-120000/? \(kept from an update\)'
        $keep | Should -Match 'operations\.log \(operation log\)'
        $keep | Should -Match 'features-removed\.json \(restore list of sw features\)'
    }

    It 'Lists the operation log as kept before it exists (LD-4)' {
        [System.IO.File]::Delete((Join-Parts $script:Settings 'operations.log'))
        Invoke-Remove -DryRun | Should -Be 0
        (@(Get-Lines 'Would keep: ') -join "`n") | Should -Match 'operations\.log \(operation log\)'
    }

    It 'Names exactly what a removal then deletes (LD-4)' {
        Invoke-Remove -DryRun | Should -Be 0
        $remove = @(Get-Lines 'Would remove: ' | ForEach-Object { ($_ -replace '^.*?Would remove: ', '').Replace('\', '/') })
        $ask = @(Get-Lines 'Would ask first: ' | ForEach-Object { ($_ -replace '^.*?Would ask first: ', '').Replace('\', '/') })
        $program = @(Get-Files $script:Root)
        $settings = @(Get-Files $script:Settings)
        Invoke-Remove -Answer 'y', 'y' | Should -Be 0
        $goneProgram = @($program | Where-Object { @(Get-Files $script:Root) -notcontains $_ })
        $goneSettings = @($settings | Where-Object { @(Get-Files $script:Settings) -notcontains $_ })
        [System.IO.File]::Exists($script:Shortcut) | Should -BeFalse
        [System.IO.Directory]::Exists($script:Cache) | Should -BeFalse
        $script:PathValue | Should -BeExactly 'C:\other;%JAVA%\bin'
        foreach ($name in $goneProgram) { @($remove | Where-Object { $_ -eq $name -or $_.EndsWith('/' + $name) }).Count | Should -Be 1 -Because "$name was removed" }
        # Besides the program files: the PATH entry, the shortcut and one line for the cache.
        $remove.Count | Should -Be ($goneProgram.Count + 3)
        $ask.Count | Should -Be $goneSettings.Count
        foreach ($name in $goneSettings) { @($ask | Where-Object { $_.EndsWith('/' + $name) }).Count | Should -Be 1 -Because "$name was removed" }
    }

    It 'Names no file of a Git clone (LD-2)' {
        New-Clone
        $before = Get-Snapshot
        Invoke-Remove -DryRun | Should -Be 0
        $remove = @(Get-Lines 'Would remove: ')
        $remove.Count | Should -Be 3
        foreach ($line in $remove) { $line.Replace('\', '/') | Should -Not -Match 'sweepr-cli/(bin|lib|sweepr\.ps1|\.git)' }
        Get-Snapshot | Should -Be $before
    }
}
