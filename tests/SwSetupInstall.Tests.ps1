# Sweepr - tests for install.ps1 in the process of the test: the order of the checks, the kind of the target folder,
# the choice of components, setup in place, the closing messages, the menu and -Uninstall.
#
# Every test builds its own source folder below TestDrive with a copy of install.ps1 and lib\, loads that copy and
# replaces everything that would reach the computer. The other test files of the installer are SwSetupInstallScript
# (the script in a process of its own), SwSetupInstallAst, SwSetupLaunchers and SwRemoveCommand.
#
# The installer is loaded only when its syntax tree shows Invoke-SwSetupMain and loading it in a process of its own,
# with SWEEPR_DRY_RUN set, does nothing.
#
# Seams used with Mock: Get-SwSetupKnownFolder, Get-SwUninstallSessionType, Resolve-SwSetupTarget (the target rules
# have their own tests, and a real check would depend on the length of the TestDrive path), Repair-SwSetup,
# Read-SwSetupJournal, Get-SwSetupRest, Invoke-SwSetupSwap, Invoke-SwSetupRemoveMain, Get-/Set-SwSetupUserPath,
# Send-SwSetupEnvironmentChange, Get-SwSetupShortcut, Write-SwSetupShortcutFile, Resolve-SwTuiBinary,
# Test-SwInteractiveOutput, Select-SwSetupComponents, Read-SwSetupKey, Read-Host, Write-SwOperation and
# Repair-SwModuleSearchPath.

BeforeDiscovery {
    $script:DryRunOn = @(@{ Value = '1' }, @{ Value = ' 1 ' }, @{ Value = 'true' }, @{ Value = 'vielleicht' })
    $script:Components = @(
        @{ Label = 'one text with a comma and a space'; Value = @('path, STATUS') }
        @{ Label = 'one text with a comma'; Value = @('path,status') }
        @{ Label = 'two elements'; Value = @('path', 'status') }
        @{ Label = 'one text with a space'; Value = @('path status') }
        @{ Label = 'one text with a tab'; Value = @("path`tstatus") }
        @{ Label = 'empty parts and other case'; Value = @(' Path ,, Status, ') }
        @{ Label = 'a name twice'; Value = @('status', 'path', 'STATUS') }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Installer = [System.IO.Path]::Combine($script:RepoRoot, 'install.ps1')
    $script:LibFolder = [System.IO.Path]::Combine($script:RepoRoot, 'lib')
    $script:Sep = [string][System.IO.Path]::DirectorySeparatorChar
    $script:Variables = @('SWEEPR_DRY_RUN', 'SWEEPR_COMPONENTS', 'SWEEPR_DATA_DIR', 'SWEEPR_NO_OPLOG')

    # True only for the installer that has a main function; an older script would act on the real computer.
    function script:Test-NewInstaller([string]$Path) {
        if (-not [System.IO.File]::Exists($Path)) { return $false }
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        if (@($errors).Count -gt 0) { return $false }
        $main = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-SwSetupMain' }, $true)
        return @($main).Count -eq 1
    }

    function script:New-Folder([string]$Path) {
        $null = [System.IO.Directory]::CreateDirectory($Path)
        return $Path
    }
    # Root plus a path with forward slashes.
    function script:Get-PathBelow([string]$Root, [string]$Relative) {
        return [System.IO.Path]::Combine([string[]](@($Root) + $Relative.Split('/')))
    }
    function script:Add-File([string]$Root, [string]$Relative, [string]$Text = 'content') {
        $path = Get-PathBelow $Root $Relative
        $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($path))
        [System.IO.File]::WriteAllText($path, $Text)
    }
    function script:Copy-Program([string]$Root) {
        $null = New-Folder $Root
        [System.IO.File]::Copy($script:Installer, (Join-Path $Root 'install.ps1'), $true)
        foreach ($file in [System.IO.Directory]::GetFiles($script:LibFolder, '*.ps1', [System.IO.SearchOption]::AllDirectories)) {
            $relative = 'lib' + $file.Substring($script:LibFolder.Length)
            $to = Join-Path $Root $relative
            $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($to))
            [System.IO.File]::Copy($file, $to, $true)
        }
    }
    # An unpacked release, or with -Clone a Git clone.
    function script:New-Source {
        param([string]$Root, [string]$Version = '0.2.0', [string[]]$Tools = @('analyze', 'status'), [switch]$Clone)

        Copy-Program $Root
        Add-File $Root 'VERSION' $Version
        Add-File $Root 'sweepr.ps1' '# router'
        Add-File $Root 'bin/check.ps1' '# command'
        Add-File $Root 'bin/remove.ps1' '# command'
        Add-File $Root 'LICENSE' 'license'
        foreach ($tool in $Tools) { Add-File $Root ('bin/' + $tool + '.exe') ('program ' + $tool) }
        if ($Clone) {
            $null = New-Folder (Join-Path $Root '.git')
            Add-File $Root 'cmd/analyze/main.go' 'package main'
        }
        return $Root
    }
    # A file list for some of the files that are already there.
    function script:Add-FileList([string]$Root) {
        $names = @('VERSION', 'lib/core/base.ps1', 'sweepr.ps1', 'bin/analyze.exe', 'bin/status.exe') |
            Where-Object { [System.IO.File]::Exists((Get-PathBelow $Root $_)) }
        $lines = foreach ($name in $names) {
            $sha = [System.Security.Cryptography.SHA256]::Create()
            try { $hash = ([System.BitConverter]::ToString($sha.ComputeHash([System.IO.File]::ReadAllBytes((Get-PathBelow $Root $name))))).Replace('-', '').ToLowerInvariant() }
            finally { $sha.Dispose() }
            $hash + '  ' + $name + "`n"
        }
        [System.IO.File]::WriteAllText((Join-Path $Root 'sweepr-files.txt'), ($lines -join ''), [System.Text.UTF8Encoding]::new($false))
    }
    function script:New-Installed {
        param([string]$Root, [string]$Version = '0.1.0', [string[]]$Tools = @('analyze', 'status'))

        Add-File $Root 'sweepr.ps1' '# installed router'
        Add-File $Root 'lib/core/base.ps1' '# installed module'
        if ($Version) { Add-File $Root 'VERSION' $Version }
        foreach ($tool in $Tools) { Add-File $Root ('bin/' + $tool + '.exe') 'installed program' }
        Add-FileList $Root
        return $Root
    }
    function script:Get-Snapshot([string]$Root) {
        if (-not [System.IO.Directory]::Exists($Root)) { return 'no folder' }
        @([System.IO.Directory]::GetFileSystemEntries($Root, '*', [System.IO.SearchOption]::AllDirectories) | Sort-Object | ForEach-Object {
                $text = ''
                if ([System.IO.File]::Exists($_)) { $text = [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($_)) }
                $_.Substring($Root.Length) + '|' + $text
            })
    }

    # Loading must not run anything. A process of its own shows that, with a dry run set as a second protection.
    function script:Test-LoadsQuietly {
        $work = New-Folder (Join-Path $TestDrive 'probe')
        $source = New-Source -Root (Join-Path $work 's')
        $code = @"
`$ProgressPreference = 'SilentlyContinue'
. '$((Join-Path $source 'install.ps1').Replace("'", "''"))'
'loaded'
"@
        $encoded = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($code))
        $saved = @{}
        foreach ($name in $script:Variables) { $saved[$name] = [System.Environment]::GetEnvironmentVariable($name) }
        try {
            [System.Environment]::SetEnvironmentVariable('SWEEPR_DRY_RUN', '1')
            [System.Environment]::SetEnvironmentVariable('SWEEPR_NO_OPLOG', '1')
            [System.Environment]::SetEnvironmentVariable('SWEEPR_DATA_DIR', (Join-Path $work 'data'))
            $output = @(& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded)
        }
        finally {
            foreach ($name in $script:Variables) { [System.Environment]::SetEnvironmentVariable($name, $saved[$name]) }
        }
        return (($output -join '|') -ceq 'loaded')
    }
    $script:CanLoad = (Test-NewInstaller $script:Installer) -and (Test-LoadsQuietly)

    function script:Resolve-Typed([string]$Typed) {
        if ($Typed -eq '') { $Typed = $script:Case.Default }
        if (-not [System.IO.Path]::IsPathRooted($Typed)) { $Typed = Join-Path (Get-Location).ProviderPath $Typed }
        return [System.IO.Path]::GetFullPath($Typed).TrimEnd('\', '/')
    }

    # Dot-sourced by every test: the folders of a fake user, the loaded installer and the stand-ins.
    function script:Initialize-Case {
        if (-not $script:CanLoad) { throw 'install.ps1 is not the new installer, or loading it runs something: it is not loaded' }

        # The long spelling, so that a short name in the temp path does not make equal folders differ.
        $work = [System.IO.Path]::GetFullPath((New-Folder (Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8)))))
        $script:Case = @{
            Work = $work; Session = 'Normal'; Interactive = $false; Menu = $null; RemoveCode = 0; ResolveFails = $false
            Refused = @(); Rest = $null; Journal = 'None'; JournalFolder = $null; OnRepair = $null; Keys = $null
            Repair = [pscustomobject]@{ State = 'Idle'; Message = $null; RouterReplaced = $false; Kept = [string[]]@() }
            SwapResult = [pscustomobject]@{ Success = $true; Message = $null; Kept = [string[]]@(); Pending = $false }
            Swaps = [System.Collections.Generic.List[object]]::new()
            Removals = [System.Collections.Generic.List[object]]::new()
            Menus = [System.Collections.Generic.List[object]]::new()
            Repairs = [System.Collections.Generic.List[string]]::new()
            Continued = [System.Collections.Generic.List[bool]]::new()
            Tools = [System.Collections.Generic.List[object]]::new()
            PathWrites = [System.Collections.Generic.List[string]]::new()
            PathValue = 'C:\other'; PathKind = 'ExpandString'; PathFails = $false
            ShortcutWrites = [System.Collections.Generic.List[object]]::new()
            Shortcut = $null; ShortcutFails = $false; ModuleRepairs = 0; Text = ''; Code = $null
        }
        $script:Case.Known = @{
            Profile           = (Join-Path $work 'u')
            LocalAppData      = (Get-PathBelow $work 'u/l')
            RoamingAppData    = (Get-PathBelow $work 'u/r')
            Desktop           = (Get-PathBelow $work 'u/d')
            Documents         = (Get-PathBelow $work 'u/doc')
            StartMenuPrograms = (New-Folder (Join-Path $work 'menu'))
            System            = (Join-Path $work 'system')
            Windows           = (Join-Path $work 'windows')
            ProgramFiles      = (Join-Path $work 'pf')
            ProgramFilesX86   = (Join-Path $work 'pf86')
            ProgramData       = (Join-Path $work 'pd')
        }
        $script:Case.Default = Get-PathBelow $work 'u/l/Programs/sweepr-cli'
        $script:Case.Link = Join-Path $script:Case.Known.StartMenuPrograms 'Sweepr CLI.lnk'
        $script:Case.Source = New-Source -Root (Join-Path $work 'src')
        $script:Case.Target = Join-Path $work 't'

        $script:Saved = @{ Location = (Get-Location).Path }
        foreach ($variable in $script:Variables) {
            $script:Saved[$variable] = [System.Environment]::GetEnvironmentVariable($variable)
            [System.Environment]::SetEnvironmentVariable($variable, $null)
        }
        [System.Environment]::SetEnvironmentVariable('SWEEPR_NO_OPLOG', '1')
        [System.Environment]::SetEnvironmentVariable('SWEEPR_DATA_DIR', $null)

        # The shared modules load once per scope; every case needs their functions again.
        $script:SWEEPR_BASE_LOADED = $false
        $script:SWEEPR_LOG_LOADED = $false
        $script:SWEEPR_FILEOPS_LOADED = $false
        . (Join-Path $script:Case.Source 'install.ps1')
        # A module that the installer loads only later has to be known before it can be replaced.
        foreach ($pair in @(
                @('Invoke-SwSetupSwap', 'lib/setup/swap.ps1'), @('Invoke-SwSetupRemoveMain', 'lib/setup/removal.ps1'),
                @('Add-SwSetupPathEntry', 'lib/setup/integration.ps1'), @('Resolve-SwTuiBinary', 'lib/core/tui_binaries.ps1'),
                @('Write-SwOperation', 'lib/core/log.ps1'))) {
            if (-not (Get-Command $pair[0] -ErrorAction SilentlyContinue)) {
                $module = Get-PathBelow $script:Case.Source $pair[1]
                if ([System.IO.File]::Exists($module)) { . $module }
            }
        }

        $menu = Get-Command Select-SwSetupComponents -CommandType Function -ErrorAction SilentlyContinue
        $script:RealMenu = $null
        if ($null -ne $menu) { $script:RealMenu = $menu.ScriptBlock }

        Mock Get-SwSetupKnownFolder { $script:Case.Known[[string]$Name] }
        Mock Get-SwUninstallSessionType { $script:Case.Session }
        Mock Resolve-SwSetupTarget {
            $full = Resolve-Typed ([string]$Path)
            if ($script:Case.Refused -contains $full) {
                return [pscustomobject]@{ Path = $null; Problem = "Cannot use ${full}: it is refused by the test. Nothing was changed." }
            }
            [pscustomobject]@{ Path = $full; Problem = $null }
        }
        Mock Repair-SwSetup {
            $script:Case.Repairs.Add([string]$Root)
            $script:Case.Continued.Add([bool]$PesterBoundParameters['Continues'])
            if ($null -ne $script:Case.OnRepair) { & $script:Case.OnRepair }
            $script:Case.Repair
        }
        # The journal belongs to one folder when a case names it, otherwise to whatever folder is asked about.
        Mock Read-SwSetupJournal {
            $state = $script:Case.Journal
            if ($script:Case.JournalFolder -and ([string]$Root).TrimEnd('\', '/') -ne $script:Case.JournalFolder) { $state = 'None' }
            [pscustomobject]@{ State = $state; From = $null; To = $null; NewRoot = $false; Units = @() }
        }
        Mock Get-SwSetupRest { $script:Case.Rest }
        Mock Invoke-SwSetupSwap {
            $script:Case.Swaps.Add([pscustomobject]@{
                    Source = [string]$Source; Root = [string]$Root; Tools = @($Tools | Where-Object { $_ } | Sort-Object)
                    Kind = [string]$Kind; Version = [string]$Version
                })
            if ($script:Case.SwapResult.Success) {
                $null = [System.IO.Directory]::CreateDirectory([string]$Root)
                [System.IO.File]::Copy((Join-Path $Source 'VERSION'), (Join-Path $Root 'VERSION'), $true)
                [System.IO.File]::WriteAllText((Join-Path $Root 'sweepr.ps1'), '# router')
            }
            $script:Case.SwapResult
        }
        Mock Invoke-SwSetupRemoveMain {
            $script:Case.Removals.Add([pscustomobject]@{ Root = [string]$Root; DryRun = [bool]$DryRun; Variable = [string]$env:SWEEPR_DRY_RUN })
            [int]$script:Case.RemoveCode
        }
        Mock Get-SwSetupUserPath { [pscustomobject]@{ Value = $script:Case.PathValue; Kind = $script:Case.PathKind } }
        Mock Set-SwSetupUserPath {
            if ($script:Case.PathFails) { throw 'the registry refuses the value' }
            $script:Case.PathValue = [string]$Value
            $script:Case.PathWrites.Add([string]$Value)
        }
        Mock Send-SwSetupEnvironmentChange { }
        Mock Get-SwSetupShortcut { if ([System.IO.File]::Exists($script:Case.Link)) { $script:Case.Shortcut } }
        Mock Write-SwSetupShortcutFile {
            if ($script:Case.ShortcutFails) { throw 'the start menu refuses the file' }
            [System.IO.File]::WriteAllText($Path, 'shortcut')
            $script:Case.Shortcut = [pscustomobject]@{ Path = [string]$Path; Target = [string]$Target; Arguments = [string]$Arguments }
            $script:Case.ShortcutWrites.Add($script:Case.Shortcut)
        }
        Mock Resolve-SwTuiBinary {
            $script:Case.Tools.Add([pscustomobject]@{ Name = [string]$Name; Refresh = [bool]$Refresh; Destination = [string]$DestinationPath })
            if (-not $script:Case.ResolveFails) { [string]$DestinationPath }
        }
        Mock Test-SwInteractiveOutput { $script:Case.Interactive }
        Mock Select-SwSetupComponents {
            $script:Case.Menus.Add((@($Default | Sort-Object) -join ','))
            if ($null -eq $script:Case.Menu) { return $null }
            return , [string[]]$script:Case.Menu
        }
        Mock Read-Host { throw 'the installer must not ask' }
        Mock Write-SwOperation { }
        Mock Repair-SwModuleSearchPath { $script:Case.ModuleRepairs++ }
    }

    function script:Restore-Case {
        if ($null -eq $script:Saved) { return }
        Set-Location -LiteralPath $script:Saved.Location
        foreach ($name in $script:Variables) { [System.Environment]::SetEnvironmentVariable($name, $script:Saved[$name]) }
        $script:Saved = $null
    }

    # Runs the installer and keeps its exit code and every line it writes.
    function script:Invoke-Setup([hashtable]$Arguments = @{}) {
        $writer = [System.IO.StringWriter]::new()
        $out = [System.Console]::Out
        $err = [System.Console]::Error
        try {
            [System.Console]::SetOut($writer)
            [System.Console]::SetError($writer)
            $stream = @(& { $script:Case.Code = Invoke-SwSetupMain @Arguments } *>&1)
        }
        finally {
            [System.Console]::SetOut($out)
            [System.Console]::SetError($err)
        }
        $lines = @($stream | ForEach-Object { [string]$_ }) + $writer.ToString()
        $script:Case.Text = ($lines -join "`n") -replace '\x1B\[[0-9;]*[A-Za-z]', ''
        return $script:Case.Code
    }
    function script:Assert-Says([string]$Message) {
        $script:Case.Text.Contains($Message) | Should -BeTrue -Because ("'$Message' is expected in:`n" + $script:Case.Text)
    }
    function script:Assert-Silent([string]$Message) {
        $script:Case.Text.Contains($Message) | Should -BeFalse -Because ("'$Message' is not expected in:`n" + $script:Case.Text)
    }
    # Nothing was installed, set up or removed.
    function script:Assert-NoAction {
        $script:Case.Swaps.Count | Should -Be 0
        $script:Case.Removals.Count | Should -Be 0
        $script:Case.PathWrites.Count | Should -Be 0
        $script:Case.ShortcutWrites.Count | Should -Be 0
        $script:Case.Tools.Count | Should -Be 0
    }
    function script:Test-PathNames([string]$Folder) {
        $wanted = $Folder.TrimEnd('\', '/')
        return @($script:Case.PathValue.Split(';') | Where-Object { $_.Trim('"').TrimEnd('\', '/') -eq $wanted }).Count -eq 1
    }
    function script:Set-OwnShortcut([string]$Root) {
        [System.IO.File]::WriteAllText($script:Case.Link, 'shortcut')
        $script:Case.Shortcut = [pscustomobject]@{
            Path = $script:Case.Link; Target = 'C:\x\powershell.exe'
            Arguments = '-NoExit -ExecutionPolicy Bypass -File "' + [System.IO.Path]::Combine($Root, 'sweepr.ps1') + '"'
        }
    }
    function script:Get-Tools { @($script:Case.Swaps[0].Tools | Select-Object -Unique) -join ',' }
}

Describe 'Setup installer: order of the checks' {
    BeforeEach { . Initialize-Case }
    AfterEach { Restore-Case }

    It 'LC-8 gives its exit code as one number' {
        $code = Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true }
        $code -is [int] | Should -BeTrue
        $code | Should -Be 0
    }

    It 'LC-1 repairs the module search path before anything else' {
        $null = Invoke-Setup @{ ShowHelp = $false; InstallDir = $script:Case.Target; NoPrompt = $true }
        $script:Case.ModuleRepairs | Should -BeGreaterThan 0
    }

    It 'LC-1 shows help first, whatever else is given or set' {
        $script:Case.Session = 'ElevatedByUac'
        $env:SWEEPR_DRY_RUN = '1'
        Invoke-Setup @{ ShowHelp = $true; Components = [string[]]@('foo'); InstallDir = $script:Case.Target } | Should -Be 0
        Assert-Says '-InstallDir'
        Assert-Says '-Components'
        Assert-Silent 'SWEEPR_DRY_RUN is set'
        Assert-Silent 'Unknown component'
        Assert-NoAction
    }

    It 'S-17 does nothing while SWEEPR_DRY_RUN is <Value>' -ForEach $script:DryRunOn {
        $env:SWEEPR_DRY_RUN = $Value
        $before = Get-Snapshot $script:Case.Work
        Invoke-Setup @{ InstallDir = $script:Case.Target } | Should -Be 0
        Assert-Says 'SWEEPR_DRY_RUN is set: nothing was downloaded, installed or changed.'
        $script:Case.Repairs.Count | Should -Be 0
        $script:Case.Menus.Count | Should -Be 0
        Assert-NoAction
        Get-Snapshot $script:Case.Work | Should -Be $before
    }

    It 'S-17 runs normally while SWEEPR_DRY_RUN is <Label>' -ForEach @(@{ Label = '0'; Value = '0' }, @{ Label = 'empty'; Value = '' }) {
        $env:SWEEPR_DRY_RUN = $Value
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 0
        $script:Case.Swaps.Count | Should -Be 1
        Assert-Silent 'SWEEPR_DRY_RUN is set'
    }

    It 'S-17 asks for no changes before it looks at the components or the session' {
        $env:SWEEPR_DRY_RUN = '1'
        $script:Case.Session = 'ElevatedByUac'
        Invoke-Setup @{ Components = [string[]]@('foo') } | Should -Be 0
        Assert-Says 'SWEEPR_DRY_RUN is set'
        Assert-NoAction
    }

    It 'LC-2 refuses the unknown component in <Label> with exit code 2 and creates nothing' -ForEach @(
        @{ Label = 'a single word'; Value = @('foo'); Name = 'foo' }
        @{ Label = 'a list beside a known one'; Value = @('path,foo'); Name = 'foo' }
        @{ Label = 'a word split by a space'; Value = @('pa th'); Name = 'pa' }
    ) {
        Invoke-Setup @{ InstallDir = $script:Case.Target; Components = [string[]]$Value; NoPrompt = $true } | Should -Be 2
        Assert-Says "Unknown component '$Name'. Allowed components: analyze, path, shortcut, status"
        [System.IO.Directory]::Exists($script:Case.Target) | Should -BeFalse
        $script:Case.Repairs.Count | Should -Be 0
        Assert-NoAction
    }

    It 'LC-2 checks the names of -Components before the session' {
        $script:Case.Session = 'ElevatedByUac'
        Invoke-Setup @{ Components = [string[]]@('foo') } | Should -Be 2
        Assert-Says "Unknown component 'foo'"
        Assert-Silent 'does not need administrator rights'
    }

    It 'S-14 refuses the session <Session> and changes nothing' -ForEach @(
        @{ Session = 'ElevatedByUac'; Message = 'Sweepr is installed per user and does not need administrator rights. Open a normal PowerShell window and run this again. Nothing was changed.' }
        @{ Session = 'Unknown'; Message = 'Sweepr could not determine whether this session is elevated. Nothing was changed.' }
    ) {
        $script:Case.Session = $Session
        $before = Get-Snapshot $script:Case.Work
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 1
        Assert-Says $Message
        $script:Case.Repairs.Count | Should -Be 0
        Assert-NoAction
        Get-Snapshot $script:Case.Work | Should -Be $before
    }

    It 'S-14 installs in a session of an account without a split token' {
        $script:Case.Session = 'ElevatedNoSplit'
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 0
        $script:Case.Swaps.Count | Should -Be 1
    }

    It 'S-14 checks the session before the kind of the folder' {
        $script:Case.Session = 'ElevatedByUac'
        Add-File $script:Case.Target 'sweepr.portable' ''
        Invoke-Setup @{ InstallDir = $script:Case.Target } | Should -Be 1
        Assert-Says 'does not need administrator rights'
        Assert-Silent 'This is a portable copy'
    }

    It 'LC-1 names a portable copy before it applies the target rules' {
        Add-File $script:Case.Target 'sweepr.portable' ''
        $script:Case.Refused = @(Resolve-Typed $script:Case.Target)
        Invoke-Setup @{ InstallDir = $script:Case.Target } | Should -Be 1
        Assert-Says 'This is a portable copy of Sweepr.'
        Assert-Silent 'Cannot use'
    }

    It 'LC-1 names the package manager of a linked Scoop folder, not the link' {
        $real = New-Folder (Join-Path $script:Case.Work 'real')
        $apps = New-Folder (Get-PathBelow $script:Case.Work 'scoop/apps/sweepr')
        $link = Join-Path $apps 'current'
        $type = 'SymbolicLink'
        if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) { $type = 'Junction' }
        $null = New-Item -ItemType $type -Path $link -Target $real -ErrorAction Stop
        try {
            $script:Case.Refused = @(Resolve-Typed $link)
            Invoke-Setup @{ InstallDir = $link } | Should -Be 1
            Assert-Says 'This copy of Sweepr is managed by a package manager. Run: scoop update sweepr'
            Assert-Silent 'Cannot use'
        }
        finally {
            try { [System.IO.File]::Delete($link) }
            catch { [System.IO.Directory]::Delete($link) }
        }
    }

    It 'LC-1 passes on why a folder cannot be used and stops there' {
        $script:Case.Refused = @(Resolve-Typed $script:Case.Target)
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 1
        Assert-Says ('Cannot use ' + (Resolve-Typed $script:Case.Target) + ': it is refused by the test. Nothing was changed.')
        $script:Case.Repairs.Count | Should -Be 0
        Assert-NoAction
    }

    It 'LC-1 recovers the target folder before it installs' {
        $script:Case.Journal = 'Swap'
        $script:Case.OnRepair = { $script:Case.Journal = 'None' }
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 0
        $script:Case.Repairs.Count | Should -Be 1
        $script:Case.Repairs[0] | Should -Be (Resolve-Typed $script:Case.Target)
    }

    It 'LC-1 stops with the message of the recovery while its state is <State>' -ForEach @(
        @{ State = 'Busy'; Journal = 'Swap'; Message = 'Sweepr is being changed in another window. Try again in a moment.' }
        @{ State = 'Stuck'; Journal = 'Undo'; Message = 'The update failed and could not be undone yet: a file is held. Close other programs that use D:\x and run sw again.' }
        @{ State = 'Blocked'; Journal = 'Invalid'; Message = 'Sweepr cannot repair an interrupted update in D:\x: the journal is damaged. Rename this folder, install again, then copy your own files back. Look for them in .sweepr-update\old and kept-* too.' }
    ) {
        $null = New-Installed -Root $script:Case.Target
        $script:Case.Journal = $Journal
        $script:Case.Repair = [pscustomobject]@{ State = $State; Message = $Message; RouterReplaced = $false; Kept = [string[]]@() }
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 1
        Assert-Says $Message
        Assert-NoAction
    }

    It 'LC-1 names the file that keeps a finished update from being cleaned up' {
        $null = New-Installed -Root $script:Case.Target
        $script:Case.Journal = 'Cleanup'
        $script:Case.Repair = [pscustomobject]@{ State = 'Pending'; Message = $null; RouterReplaced = $false; Kept = [string[]]@() }
        $script:Case.Rest = Get-PathBelow $script:Case.Target '.sweepr-update/old/bin/mine.ps1'
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 1
        Assert-Says ('A previous update could not be finished: ' + $script:Case.Rest + ' cannot be moved or deleted. Close programs that use it, or move it elsewhere yourself, then try again. Nothing was changed.')
        Assert-NoAction
    }

    It 'LC-1 continues after an undone update and says where own files were kept' {
        $null = New-Installed -Root $script:Case.Target
        $message = 'An interrupted update was undone. Sweepr 0.1.0 is active.'
        $kept = Get-PathBelow $script:Case.Target 'kept-20270101-120000/lib/neu.txt'
        $script:Case.Journal = 'Swap'
        # For a replaced router the repair asks to run the command again, unless it is told that the
        # caller goes on.
        $script:Case.OnRepair = {
            $script:Case.Journal = 'None'
            if ($script:Case.Continued[0]) { $script:Case.Repair.Message = 'An interrupted update was undone. Sweepr 0.1.0 is active.' }
        }
        $script:Case.Repair = [pscustomobject]@{ State = 'Undone'; Message = 'An interrupted update was undone. Run the command again.'; RouterReplaced = $true; Kept = [string[]]@($kept) }
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 0
        $script:Case.Continued | Should -Be @($true)
        Assert-Says $message
        Assert-Silent 'Run the command again'
        $script:Case.Text | Should -Match 'Kept in .*kept-20270101-120000'
        $script:Case.Text | Should -Match 'neu\.txt'
        $script:Case.Swaps.Count | Should -Be 1
    }

    It 'LC-1 recovers before it looks at the kind of the folder' {
        # Half a swap looks damaged; after the recovery it is the installation again.
        Add-File $script:Case.Target 'sweepr.ps1'
        Add-File $script:Case.Target 'lib/core/base.ps1'
        $script:Case.Journal = 'Swap'
        $script:Case.OnRepair = { Add-FileList $script:Case.Target; $script:Case.Journal = 'None' }
        $script:Case.Repair = [pscustomobject]@{ State = 'Finished'; Message = $null; RouterReplaced = $false; Kept = [string[]]@() }
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 0
        Assert-Silent 'without a valid file list'
        $script:Case.Swaps[0].Kind | Should -BeExactly 'Installed'
    }
}

Describe 'Setup installer: kind of the target folder' {
    BeforeEach { . Initialize-Case }
    AfterEach { Restore-Case }

    It 'LC-1 installs from its own folder into the default folder below LocalAppData' {
        Invoke-Setup @{ NoPrompt = $true } | Should -Be 0
        $script:Case.Swaps.Count | Should -Be 1
        $script:Case.Swaps[0].Source.TrimEnd('\', '/') | Should -Be $script:Case.Source
        $script:Case.Swaps[0].Root | Should -Be $script:Case.Default
        $script:Case.Swaps[0].Kind | Should -BeExactly 'Missing'
        Assert-Says "Sweepr 0.2.0 is installed in $($script:Case.Default)."
    }

    It 'LC-1 takes a relative -InstallDir from the current location' {
        $null = New-Folder (Join-Path $script:Case.Work 'here')
        Set-Location -LiteralPath (Join-Path $script:Case.Work 'here')
        Invoke-Setup @{ InstallDir = 'x'; NoPrompt = $true } | Should -Be 0
        $script:Case.Swaps[0].Root | Should -Be (Get-PathBelow $script:Case.Work 'here/x')
    }

    It 'LC-1 installs into an empty folder' {
        $null = New-Folder $script:Case.Target
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 0
        $script:Case.Swaps[0].Kind | Should -BeExactly 'Empty'
    }

    It 'LC-1 installs into a default folder that holds only a kept folder and leaves it' {
        Add-File $script:Case.Default 'kept-20270101-120000/bin/mine.ps1' 'my script'
        Invoke-Setup @{ NoPrompt = $true } | Should -Be 0
        $script:Case.Swaps[0].Kind | Should -BeExactly 'Empty'
        [System.IO.File]::ReadAllText((Get-PathBelow $script:Case.Default 'kept-20270101-120000/bin/mine.ps1')) | Should -BeExactly 'my script'
    }

    It 'LC-1 <Label>' -ForEach @(
        @{ Label = 'updates an older installation'; Installed = '0.1.0'; Source = '0.2.0'; Message = 'Updated Sweepr from 0.1.0 to 0.2.0.' }
        @{ Label = 'repairs an installation of the same version'; Installed = '0.2.0'; Source = '0.2.0'; Message = 'Repaired Sweepr 0.2.0.' }
        @{ Label = 'updates an installation without VERSION'; Installed = ''; Source = '0.2.0'; Message = 'Updated Sweepr from unknown to 0.2.0.' }
        @{ Label = 'updates a prerelease to its release'; Installed = '0.2.0-beta.1'; Source = '0.2.0'; Message = 'Updated Sweepr from 0.2.0-beta.1 to 0.2.0.' }
        @{ Label = 'swaps between versions that have no order'; Installed = '0.2.0-alpha'; Source = '0.2.0-beta'; Message = 'Updated Sweepr from 0.2.0-alpha to 0.2.0-beta.' }
        @{ Label = 'compares numbers, not texts'; Installed = '0.9.0'; Source = '0.10.0'; Message = 'Updated Sweepr from 0.9.0 to 0.10.0.' }
    ) {
        $null = New-Installed -Root $script:Case.Target -Version $Installed
        Add-File $script:Case.Source 'VERSION' $Source
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 0
        Assert-Says $Message
        $script:Case.Swaps.Count | Should -Be 1
        $script:Case.Swaps[0].Kind | Should -BeExactly 'Installed'
        $want = $Installed
        if ($want -eq '') { $want = 'unknown' }
        $script:Case.Swaps[0].Version | Should -BeExactly $want
    }

    It 'S-9 does not go back from <Installed> to <Source>' -ForEach @(
        @{ Installed = '0.3.0'; Source = '0.2.0' }
        @{ Installed = '0.10.0'; Source = '0.9.0' }
        @{ Installed = '1.0.0'; Source = '1.0.0-beta.1' }
    ) {
        $null = New-Installed -Root $script:Case.Target -Version $Installed
        Add-File $script:Case.Source 'VERSION' $Source
        $before = Get-Snapshot $script:Case.Target
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 1
        Assert-Says "Sweepr $Installed is newer than $Source. To go back, run sw remove first. Nothing was changed."
        Assert-NoAction
        Get-Snapshot $script:Case.Target | Should -Be $before
    }

    It 'LC-1 refuses a clone as the target of another folder' {
        $null = New-Source -Root $script:Case.Target -Clone
        $before = Get-Snapshot $script:Case.Target
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 1
        Assert-Says ((Resolve-Typed $script:Case.Target) + ' is a Git clone. Update it with git pull, then run install.ps1 there. To use releases instead, rename the folder and install again. Nothing was changed.')
        Assert-NoAction
        Get-Snapshot $script:Case.Target | Should -Be $before
    }

    It 'LC-1 refuses a damaged copy as the target' {
        Add-File $script:Case.Target 'sweepr.ps1'
        Add-File $script:Case.Target 'lib/core/base.ps1'
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 1
        Assert-Says 'contains Sweepr files without a valid file list (sweepr-files.txt). If you unpacked the ZIP there, run install.ps1 with another -InstallDir.'
        Assert-NoAction
    }

    It 'LC-1 refuses to install an unpacked release into its own folder' {
        $before = Get-Snapshot $script:Case.Source
        Invoke-Setup @{ InstallDir = $script:Case.Source; NoPrompt = $true } | Should -Be 1
        Assert-Says 'contains Sweepr files without a valid file list'
        Assert-NoAction
        Get-Snapshot $script:Case.Source | Should -Be $before
    }

    It 'LC-1 refuses <Label>' -ForEach @(
        @{ Label = 'a folder with files of someone else'; Relative = 'notes.txt' }
        @{ Label = 'a folder that holds only an own script after a removal'; Relative = 'bin/mine.ps1' }
    ) {
        Add-File $script:Case.Target $Relative 'mine'
        $before = Get-Snapshot $script:Case.Target
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 1
        Assert-Says ((Resolve-Typed $script:Case.Target) + ' is not empty and is not a Sweepr installation. Rename this folder or choose another one. Nothing was changed.')
        Assert-NoAction
        Get-Snapshot $script:Case.Target | Should -Be $before
    }

    It 'LC-1 refuses a file at the place of the folder' {
        [System.IO.File]::WriteAllText($script:Case.Target, 'a file')
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 1
        Assert-Says 'is not empty and is not a Sweepr installation'
        Assert-NoAction
        [System.IO.File]::ReadAllText($script:Case.Target) | Should -BeExactly 'a file'
    }

    It 'LC-1 refuses a portable copy, also as its own folder' {
        Add-File $script:Case.Source 'sweepr.portable' ''
        Invoke-Setup @{ InstallDir = $script:Case.Source } | Should -Be 1
        Assert-Says 'This is a portable copy of Sweepr. Download sweepr-<version>-x64-portable.zip from https://github.com/brummilab/sweepr/releases, replace the program files and keep the folder data.'
        Assert-NoAction
    }

    It 'LC-1 names the command of the package manager for <Relative>' -ForEach @(
        @{ Relative = 'Microsoft/WinGet/Packages/brummilab.Sweepr_Fixture'; Command = 'winget upgrade brummilab.Sweepr' }
        @{ Relative = 'scoop/apps/sweepr/current'; Command = 'scoop update sweepr' }
    ) {
        $folder = New-Folder (Get-PathBelow $script:Case.Work $Relative)
        Invoke-Setup @{ InstallDir = $folder; NoPrompt = $true } | Should -Be 1
        Assert-Says "This copy of Sweepr is managed by a package manager. Run: $Command"
        Assert-NoAction
    }
}

Describe 'Setup installer: choice for a new installation' {
    BeforeEach { . Initialize-Case }
    AfterEach { Restore-Case }

    It 'LC-2 takes path, analyze and status with -NoPrompt' {
        $script:Case.Interactive = $true
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 0
        $script:Case.Menus.Count | Should -Be 0
        Get-Tools | Should -BeExactly 'analyze,status'
        Test-PathNames $script:Case.Target | Should -BeTrue
        $script:Case.ShortcutWrites.Count | Should -Be 0
    }

    It 'LC-2 takes the same without an interactive console' {
        Invoke-Setup @{ InstallDir = $script:Case.Target } | Should -Be 0
        $script:Case.Menus.Count | Should -Be 0
        Get-Tools | Should -BeExactly 'analyze,status'
        Test-PathNames $script:Case.Target | Should -BeTrue
    }

    It 'LC-2 shows the menu with that choice and takes what it returns' {
        $script:Case.Interactive = $true
        $script:Case.Menu = @('shortcut')
        Invoke-Setup @{ InstallDir = $script:Case.Target } | Should -Be 0
        $script:Case.Menus.Count | Should -Be 1
        $script:Case.Menus[0] | Should -BeExactly 'analyze,path,status'
        Get-Tools | Should -BeExactly ''
        $script:Case.ShortcutWrites.Count | Should -Be 1
        $script:Case.PathWrites.Count | Should -Be 0
    }

    It 'LC-2 installs only the program when nothing is chosen in the menu' {
        $script:Case.Interactive = $true
        $script:Case.Menu = @()
        Invoke-Setup @{ InstallDir = $script:Case.Target } | Should -Be 0
        $script:Case.Swaps.Count | Should -Be 1
        Get-Tools | Should -BeExactly ''
        $script:Case.PathWrites.Count | Should -Be 0
        $script:Case.ShortcutWrites.Count | Should -Be 0
    }

    It 'LC-2 installs nothing and gives 3 when the menu is cancelled' {
        $script:Case.Interactive = $true
        $script:Case.Menu = $null
        $before = Get-Snapshot $script:Case.Work
        Invoke-Setup @{ InstallDir = $script:Case.Target } | Should -Be 3
        Assert-Says 'Installation cancelled. Nothing was installed.'
        Assert-NoAction
        Get-Snapshot $script:Case.Work | Should -Be $before
    }

    It 'LC-2 splits -Components given as <Label>' -ForEach $script:Components {
        $script:Case.Interactive = $true
        $env:SWEEPR_COMPONENTS = 'foo'
        Invoke-Setup @{ InstallDir = $script:Case.Target; Components = [string[]]$Value } | Should -Be 0
        $script:Case.Menus.Count | Should -Be 0
        Get-Tools | Should -BeExactly 'status'
        Test-PathNames $script:Case.Target | Should -BeTrue
        $script:Case.ShortcutWrites.Count | Should -Be 0
    }

    It 'LC-2 sets up all four components' {
        Invoke-Setup @{ InstallDir = $script:Case.Target; Components = [string[]]@('path,shortcut,analyze,status') } | Should -Be 0
        Get-Tools | Should -BeExactly 'analyze,status'
        $script:Case.PathWrites.Count | Should -Be 1
        $script:Case.ShortcutWrites.Count | Should -Be 1
        $script:Case.ShortcutWrites[0].Arguments.Contains([System.IO.Path]::Combine((Resolve-Typed $script:Case.Target), 'sweepr.ps1')) | Should -BeTrue
    }

    It 'LC-2 takes SWEEPR_COMPONENTS instead of the menu' {
        $script:Case.Interactive = $true
        $env:SWEEPR_COMPONENTS = 'status,shortcut'
        Invoke-Setup @{ InstallDir = $script:Case.Target } | Should -Be 0
        $script:Case.Menus.Count | Should -Be 0
        Get-Tools | Should -BeExactly 'status'
        $script:Case.ShortcutWrites.Count | Should -Be 1
        $script:Case.PathWrites.Count | Should -Be 0
    }

    It 'LC-2 takes an empty or blank SWEEPR_COMPONENTS for not given' -ForEach @(@{ Value = '' }, @{ Value = '   ' }) {
        $script:Case.Interactive = $true
        $script:Case.Menu = @('status')
        $env:SWEEPR_COMPONENTS = $Value
        Invoke-Setup @{ InstallDir = $script:Case.Target } | Should -Be 0
        $script:Case.Menus.Count | Should -Be 1
        Get-Tools | Should -BeExactly 'status'
    }

    It 'LC-2 takes an empty -Components for not given' {
        $env:SWEEPR_COMPONENTS = 'status'
        Invoke-Setup @{ InstallDir = $script:Case.Target; Components = [string[]]@(''); NoPrompt = $true } | Should -Be 0
        Get-Tools | Should -BeExactly 'status'
        $script:Case.PathWrites.Count | Should -Be 0
    }

    It 'LC-2 refuses an unknown name in SWEEPR_COMPONENTS before any change' {
        $env:SWEEPR_COMPONENTS = 'path,foo'
        $before = Get-Snapshot $script:Case.Work
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 2
        Assert-Says "Unknown component 'foo'. Allowed components: analyze, path, shortcut, status"
        Assert-NoAction
        Get-Snapshot $script:Case.Work | Should -Be $before
    }

    It 'LC-2 has no parameter AddToPath, -Components path does that' {
        $parameters = (Get-Command Invoke-SwSetupMain).Parameters
        $parameters.ContainsKey('Components') | Should -BeTrue
        $parameters.ContainsKey('AddToPath') | Should -BeFalse
    }

    It 'LC-2 never removes a PATH entry or a shortcut that is already there' {
        $root = Resolve-Typed $script:Case.Target
        $script:Case.PathValue = 'C:\other;' + $root
        Set-OwnShortcut $root
        Invoke-Setup @{ InstallDir = $script:Case.Target; Components = [string[]]@('status') } | Should -Be 0
        $script:Case.PathValue | Should -BeExactly ('C:\other;' + $root)
        [System.IO.File]::Exists($script:Case.Link) | Should -BeTrue
    }

    It 'LC-3 installs without a chosen program that the source lacks and says when it comes' {
        [System.IO.File]::Delete((Get-PathBelow $script:Case.Source 'bin/status.exe'))
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 0
        Get-Tools | Should -BeExactly 'analyze'
        Assert-Says 'sw status fetches its program at the first start.'
        Assert-Silent 'sw analyze fetches'
        $script:Case.Tools.Count | Should -Be 0
    }

    It 'LC-1 sets up a clone in place when <Label>' -ForEach @(
        @{ Label = 'no -InstallDir is given'; Empty = $false }
        @{ Label = '-InstallDir is empty'; Empty = $true }
    ) {
        $null = New-Installed -Root $script:Case.Default
        $null = New-Folder (Join-Path $script:Case.Source '.git')
        $arguments = @{ NoPrompt = $true }
        if ($Empty) { $arguments.InstallDir = '' }
        $before = Get-Snapshot $script:Case.Default
        Invoke-Setup $arguments | Should -Be 0
        Assert-Says "is installed in $($script:Case.Source)."
        $script:Case.Swaps.Count | Should -Be 0
        [System.IO.File]::Exists((Join-Path $script:Case.Source 'sw.cmd')) | Should -BeTrue
        Get-Snapshot $script:Case.Default | Should -Be $before
    }

    It 'LC-1 takes its own folder when it is an installation and makes no default folder' {
        Add-FileList $script:Case.Source
        Invoke-Setup @{ NoPrompt = $true } | Should -Be 0
        Assert-Says "Sweepr 0.2.0 is installed in $($script:Case.Source)."
        $script:Case.Swaps.Count | Should -Be 0
        [System.IO.Directory]::Exists($script:Case.Default) | Should -BeFalse
    }

    It 'LC-1 takes its own folder when an update there is unfinished, not the default folder' {
        # Half an update can look like no installation; it is still the folder that is meant.
        Add-File $script:Case.Source '.sweepr-update/swap.txt' 'unfinished'
        $script:Case.Journal = 'Swap'
        $script:Case.JournalFolder = $script:Case.Source
        $script:Case.OnRepair = {
            Add-FileList $script:Case.Source
            [System.IO.File]::Delete((Get-PathBelow $script:Case.Source '.sweepr-update/swap.txt'))
            $script:Case.Journal = 'None'
        }
        Invoke-Setup @{ NoPrompt = $true } | Should -Be 0
        $script:Case.Repairs.Count | Should -Be 1
        $script:Case.Repairs[0].TrimEnd('\', '/') | Should -Be $script:Case.Source
        $script:Case.Swaps.Count | Should -Be 0
        [System.IO.Directory]::Exists($script:Case.Default) | Should -BeFalse
    }

    It 'LC-1 stops at its own folder while the update there cannot be ended' {
        Add-File $script:Case.Source '.sweepr-update/swap.txt' 'unfinished'
        $script:Case.Journal = 'Swap'
        $script:Case.JournalFolder = $script:Case.Source
        $message = 'Sweepr is being changed in another window. Try again in a moment.'
        $script:Case.Repair = [pscustomobject]@{ State = 'Busy'; Message = $message; RouterReplaced = $false; Kept = [string[]]@() }
        Invoke-Setup @{ NoPrompt = $true } | Should -Be 1
        Assert-Says $message
        $script:Case.Swaps.Count | Should -Be 0
        [System.IO.Directory]::Exists($script:Case.Default) | Should -BeFalse
    }

    It 'LC-1 recovers the default folder when only it has an unfinished update' {
        $null = New-Installed -Root $script:Case.Default
        $script:Case.Journal = 'Swap'
        $script:Case.JournalFolder = $script:Case.Default
        $script:Case.OnRepair = { $script:Case.Journal = 'None' }
        Invoke-Setup @{ NoPrompt = $true } | Should -Be 0
        $script:Case.Repairs.Count | Should -Be 1
        $script:Case.Repairs[0].TrimEnd('\', '/') | Should -Be $script:Case.Default
        $script:Case.Swaps[0].Root | Should -Be $script:Case.Default
    }

    It 'LC-1 knows its own <Kind> when the script is reached by another spelling of that folder' -ForEach @(
        @{ Kind = 'installation' }
        @{ Kind = 'clone' }
    ) {
        if ($Kind -eq 'installation') { Add-FileList $script:Case.Source }
        else { $null = New-Folder (Join-Path $script:Case.Source '.git') }
        # A link stands for a short name or a link: the script folder is spelled differently than the target.
        $script:Case.Other = Join-Path $script:Case.Work 'other'
        $type = 'SymbolicLink'
        if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) { $type = 'Junction' }
        $null = New-Item -ItemType $type -Path $script:Case.Other -Target $script:Case.Source -ErrorAction Stop
        try {
            $script:SWEEPR_BASE_LOADED = $false
            $script:SWEEPR_LOG_LOADED = $false
            $script:SWEEPR_FILEOPS_LOADED = $false
            . (Join-Path $script:Case.Other 'install.ps1')
            Mock Resolve-SwSafePath {
                $full = [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
                if ($full -eq $script:Case.Other) { return $script:Case.Source }
                return $full
            }
            Invoke-Setup @{ InstallDir = $script:Case.Source; NoPrompt = $true } | Should -Be 0
            Assert-Says "Sweepr 0.2.0 is installed in $($script:Case.Source)."
            Assert-Silent 'is a Git clone'
            $script:Case.Swaps.Count | Should -Be 0
        }
        finally {
            try { [System.IO.File]::Delete($script:Case.Other) }
            catch { [System.IO.Directory]::Delete($script:Case.Other) }
        }
    }
}

Describe 'Setup installer: choice for an update from another folder' {
    BeforeEach { . Initialize-Case }
    AfterEach { Restore-Case }

    It 'LC-2 keeps the programs that are there: <Label>' -ForEach @(
        @{ Label = 'analyze'; Present = @('analyze'); Want = 'analyze' }
        @{ Label = 'status'; Present = @('status'); Want = 'status' }
        @{ Label = 'both'; Present = @('analyze', 'status'); Want = 'analyze,status' }
        @{ Label = 'none'; Present = @(); Want = '' }
    ) {
        $null = New-Installed -Root $script:Case.Target -Tools $Present
        $script:Case.Interactive = $true
        Invoke-Setup @{ InstallDir = $script:Case.Target } | Should -Be 0
        $script:Case.Menus.Count | Should -Be 0
        Get-Tools | Should -BeExactly $Want
        $script:Case.PathWrites.Count | Should -Be 0
        $script:Case.ShortcutWrites.Count | Should -Be 0
    }

    It 'LC-2 does not read SWEEPR_COMPONENTS (<Value>) for an installation that exists' -ForEach @(
        @{ Value = 'foo' }
        @{ Value = 'path,shortcut,status' }
    ) {
        $null = New-Installed -Root $script:Case.Target -Tools @('analyze')
        $env:SWEEPR_COMPONENTS = $Value
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 0
        Get-Tools | Should -BeExactly 'analyze'
        $script:Case.PathWrites.Count | Should -Be 0
        $script:Case.ShortcutWrites.Count | Should -Be 0
        Assert-Silent 'Unknown component'
    }

    It 'LC-2 takes exactly the list of -Components: <Label>' -ForEach @(
        @{ Label = 'status'; Value = 'status'; Tools = 'status'; Path = 0; Shortcut = 0 }
        @{ Label = 'path'; Value = 'path'; Tools = ''; Path = 1; Shortcut = 0 }
        @{ Label = 'shortcut'; Value = 'shortcut'; Tools = ''; Path = 0; Shortcut = 1 }
    ) {
        $null = New-Installed -Root $script:Case.Target
        Invoke-Setup @{ InstallDir = $script:Case.Target; Components = [string[]]@($Value) } | Should -Be 0
        Get-Tools | Should -BeExactly $Tools
        $script:Case.PathWrites.Count | Should -Be $Path
        $script:Case.ShortcutWrites.Count | Should -Be $Shortcut
    }

    It 'LC-3 leaves out a program that the source lacks and says when it comes' {
        $null = New-Installed -Root $script:Case.Target
        [System.IO.File]::Delete((Get-PathBelow $script:Case.Source 'bin/analyze.exe'))
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 0
        Get-Tools | Should -BeExactly 'status'
        Assert-Says 'sw analyze fetches its program at the first start.'
        $script:Case.Tools.Count | Should -Be 0
    }
}

Describe 'Setup installer: setup of an installation in place' {
    BeforeEach {
        . Initialize-Case
        Add-File $script:Case.Source 'sw.cmd' 'a starter of its own'
        Add-FileList $script:Case.Source
    }
    AfterEach { Restore-Case }

    It 'LC-4 swaps, writes and asks nothing' {
        $script:Case.Interactive = $true
        $before = Get-Snapshot $script:Case.Source
        Invoke-Setup @{ InstallDir = $script:Case.Source } | Should -Be 0
        $script:Case.Swaps.Count | Should -Be 0
        $script:Case.Menus.Count | Should -Be 0
        $script:Case.PathWrites.Count | Should -Be 0
        $script:Case.ShortcutWrites.Count | Should -Be 0
        $script:Case.Tools.Count | Should -Be 0
        Get-Snapshot $script:Case.Source | Should -Be $before
        Assert-Says "Sweepr 0.2.0 is installed in $($script:Case.Source)."
    }

    It 'LC-2 does not read SWEEPR_COMPONENTS in place' {
        $env:SWEEPR_COMPONENTS = 'path,shortcut'
        Invoke-Setup @{ InstallDir = $script:Case.Source } | Should -Be 0
        $script:Case.PathWrites.Count | Should -Be 0
        $script:Case.ShortcutWrites.Count | Should -Be 0
    }

    It 'LC-4 knows its own folder with a closing separator' {
        Invoke-Setup @{ InstallDir = ($script:Case.Source + $script:Sep) } | Should -Be 0
        $script:Case.Swaps.Count | Should -Be 0
    }

    It 'LC-4 sets up in place when it runs from the default folder' {
        $null = New-Source -Root $script:Case.Default
        Add-FileList $script:Case.Default
        $script:SWEEPR_BASE_LOADED = $false
        $script:SWEEPR_LOG_LOADED = $false
        $script:SWEEPR_FILEOPS_LOADED = $false
        . (Join-Path $script:Case.Default 'install.ps1')
        Invoke-Setup @{ NoPrompt = $true } | Should -Be 0
        $script:Case.Swaps.Count | Should -Be 0
        Assert-Says "Sweepr 0.2.0 is installed in $($script:Case.Default)."
    }

    It 'LC-2 adds <Value> in place only when -Components asks for it' -ForEach @(
        @{ Value = 'path'; Path = 1; Shortcut = 0 }
        @{ Value = 'shortcut'; Path = 0; Shortcut = 1 }
    ) {
        Invoke-Setup @{ InstallDir = $script:Case.Source; Components = [string[]]@($Value) } | Should -Be 0
        $script:Case.PathWrites.Count | Should -Be $Path
        $script:Case.ShortcutWrites.Count | Should -Be $Shortcut
        $script:Case.Swaps.Count | Should -Be 0
    }

    It 'LC-3 says when a chosen program that is not there comes, and fetches nothing' {
        [System.IO.File]::Delete((Get-PathBelow $script:Case.Source 'bin/status.exe'))
        Invoke-Setup @{ InstallDir = $script:Case.Source; Components = [string[]]@('status') } | Should -Be 0
        Assert-Says 'sw status fetches its program at the first start.'
        $script:Case.Tools.Count | Should -Be 0
        [System.IO.File]::Exists((Get-PathBelow $script:Case.Source 'bin/status.exe')) | Should -BeFalse
    }
}

Describe 'Setup installer: setup of a Git clone' {
    BeforeEach {
        . Initialize-Case
        $null = New-Folder (Join-Path $script:Case.Source '.git')
        Add-File $script:Case.Source 'bin/mine.ps1' 'my script'
        foreach ($name in 'bin/analyze.exe', 'bin/status.exe') { [System.IO.File]::Delete((Get-PathBelow $script:Case.Source $name)) }
    }
    AfterEach { Restore-Case }

    It 'LC-2 shows the menu for a clone without programs and fetches the chosen ones' {
        $script:Case.Interactive = $true
        $script:Case.Menu = @('path', 'status')
        Invoke-Setup @{ InstallDir = $script:Case.Source } | Should -Be 0
        $script:Case.Menus.Count | Should -Be 1
        @($script:Case.Tools | ForEach-Object { $_.Name }) | Should -BeExactly @('status')
        $script:Case.Tools[0].Refresh | Should -BeTrue
        $script:Case.Tools[0].Destination | Should -Be (Get-PathBelow $script:Case.Source 'bin/status.exe')
        Test-PathNames $script:Case.Source | Should -BeTrue
        $script:Case.Swaps.Count | Should -Be 0
    }

    It 'LC-2 takes the default for a clone without programs and -NoPrompt' {
        Invoke-Setup @{ InstallDir = $script:Case.Source; NoPrompt = $true } | Should -Be 0
        @($script:Case.Tools | ForEach-Object { $_.Name } | Sort-Object) | Should -BeExactly @('analyze', 'status')
        Test-PathNames $script:Case.Source | Should -BeTrue
        Assert-Says "Sweepr 0.2.0 is installed in $($script:Case.Source)."
    }

    It 'LC-3 fetches again the programs that a clone has, without a menu or a PATH entry' {
        Add-File $script:Case.Source 'bin/analyze.exe' 'built here'
        $script:Case.Interactive = $true
        Invoke-Setup @{ InstallDir = $script:Case.Source } | Should -Be 0
        $script:Case.Menus.Count | Should -Be 0
        @($script:Case.Tools | ForEach-Object { $_.Name }) | Should -BeExactly @('analyze')
        $script:Case.Tools[0].Refresh | Should -BeTrue
        $script:Case.PathWrites.Count | Should -Be 0
    }

    It 'LC-2 does not read SWEEPR_COMPONENTS for a clone that has a program' {
        Add-File $script:Case.Source 'bin/analyze.exe' 'built here'
        $env:SWEEPR_COMPONENTS = 'status,path'
        Invoke-Setup @{ InstallDir = $script:Case.Source; NoPrompt = $true } | Should -Be 0
        @($script:Case.Tools | ForEach-Object { $_.Name }) | Should -BeExactly @('analyze')
        $script:Case.PathWrites.Count | Should -Be 0
    }

    It 'LC-2 adds a program to a clone for -Components' {
        Add-File $script:Case.Source 'bin/analyze.exe' 'built here'
        Invoke-Setup @{ InstallDir = $script:Case.Source; Components = [string[]]@('status') } | Should -Be 0
        @($script:Case.Tools | ForEach-Object { $_.Name } | Sort-Object) | Should -BeExactly @('analyze', 'status')
        $script:Case.PathWrites.Count | Should -Be 0
    }

    It 'LC-3 only warns when a program cannot be provided' {
        $script:Case.ResolveFails = $true
        Invoke-Setup @{ InstallDir = $script:Case.Source; NoPrompt = $true } | Should -Be 0
        $script:Case.Tools.Count | Should -Be 2
        Assert-Says 'Sweepr 0.2.0 is installed in'
    }

    It 'LC-4 writes the missing starters and leaves everything else' {
        $before = Get-Snapshot $script:Case.Source
        Invoke-Setup @{ InstallDir = $script:Case.Source; NoPrompt = $true } | Should -Be 0
        $first = [System.IO.File]::ReadAllText((Join-Path $script:Case.Source 'sw.cmd'))
        $first | Should -Match 'sweepr\.ps1'
        [System.IO.File]::ReadAllText((Join-Path $script:Case.Source 'sweepr.cmd')) | Should -BeExactly $first
        [System.IO.File]::Exists((Join-Path $script:Case.Source 'sweepr-files.txt')) | Should -BeFalse
        @(Get-Snapshot $script:Case.Source | Where-Object { $_ -notmatch '^.(sw|sweepr)\.cmd\|' }) | Should -Be $before
    }

    It 'LC-4 replaces a starter with other content' {
        Add-File $script:Case.Source 'sw.cmd' 'an old starter'
        Add-File $script:Case.Source 'sweepr.cmd' 'an old starter'
        Invoke-Setup @{ InstallDir = $script:Case.Source; NoPrompt = $true } | Should -Be 0
        foreach ($name in 'sw.cmd', 'sweepr.cmd') {
            [System.IO.File]::ReadAllText((Join-Path $script:Case.Source $name)) | Should -Match 'sweepr\.ps1'
        }
    }

    It 'S-4 replaces a starter that is a link and leaves the file it leads to' -Skip:([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) {
        # Windows lets only administrators create a link to a file.
        $elsewhere = Join-Path $script:Case.Work 'elsewhere.cmd'
        [System.IO.File]::WriteAllText($elsewhere, 'not a starter')
        $starters = @('sw.cmd', 'sweepr.cmd' | ForEach-Object { Join-Path $script:Case.Source $_ })
        foreach ($starter in $starters) { $null = New-Item -ItemType SymbolicLink -Path $starter -Target $elsewhere -ErrorAction Stop }
        Invoke-Setup @{ InstallDir = $script:Case.Source; NoPrompt = $true } | Should -Be 0
        [System.IO.File]::ReadAllText($elsewhere) | Should -BeExactly 'not a starter'
        foreach ($starter in $starters) {
            ([int]([System.IO.File]::GetAttributes($starter) -band [System.IO.FileAttributes]::ReparsePoint)) | Should -Be 0
            [System.IO.File]::ReadAllText($starter) | Should -Match 'sweepr\.ps1'
        }
    }

    It 'LC-4 does not write a starter that already has its content' {
        Invoke-Setup @{ InstallDir = $script:Case.Source; NoPrompt = $true } | Should -Be 0
        $then = [datetime]::new(2000, 1, 1, 0, 0, 0, [System.DateTimeKind]::Utc)
        foreach ($name in 'sw.cmd', 'sweepr.cmd') { [System.IO.File]::SetLastWriteTimeUtc((Join-Path $script:Case.Source $name), $then) }
        Invoke-Setup @{ InstallDir = $script:Case.Source; NoPrompt = $true } | Should -Be 0
        foreach ($name in 'sw.cmd', 'sweepr.cmd') {
            [System.IO.File]::GetLastWriteTimeUtc((Join-Path $script:Case.Source $name)) | Should -Be $then
        }
    }
}

Describe 'Setup installer: closing messages' {
    BeforeEach { . Initialize-Case }
    AfterEach { Restore-Case }

    It 'LC-8 says where Sweepr was installed and then how to start it' {
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 0
        $installed = "Sweepr 0.2.0 is installed in $(Resolve-Typed $script:Case.Target)."
        Assert-Says $installed
        Assert-Says 'Open a new terminal window, then run: sw'
        $script:Case.Text.IndexOf($installed) | Should -BeLessThan $script:Case.Text.IndexOf('Open a new terminal window')
        Assert-Silent 'is not on your PATH'
    }

    It 'LC-8 says only what was updated when the PATH entry is there as <Label>' -ForEach @(
        @{ Label = 'the folder itself'; Pattern = '<root>' }
        @{ Label = 'a quoted entry with a separator at its end'; Pattern = '"<root><sep>"' }
    ) {
        $null = New-Installed -Root $script:Case.Target
        $script:Case.PathValue = 'C:\other;' + $Pattern.Replace('<root>', (Resolve-Typed $script:Case.Target)).Replace('<sep>', $script:Sep)
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 0
        Assert-Says 'Updated Sweepr from 0.1.0 to 0.2.0.'
        Assert-Silent 'Open a new terminal window'
        Assert-Silent 'is not on your PATH'
    }

    It 'LC-8 names kept files also after a failed swap' {
        $null = New-Installed -Root $script:Case.Target
        $kept = @(
            (Get-PathBelow $script:Case.Target 'kept-20270101-120000/bin/mine.ps1')
            (Get-PathBelow $script:Case.Target 'kept-20270101-120000/lib/core/ui.ps1')
        )
        $message = 'The update failed: the disk is full. Sweepr 0.1.0 is still installed.'
        $script:Case.SwapResult = [pscustomobject]@{ Success = $false; Message = $message; Kept = [string[]]$kept; Pending = $false }
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 1
        Assert-Says $message
        $lines = @($script:Case.Text.Split("`n") | Where-Object { $_ -match 'Kept in .*kept-20270101-120000.*: ' })
        $lines.Count | Should -Be 2
        @($lines | Where-Object { $_ -match 'mine\.ps1' }).Count | Should -Be 1
        @($lines | Where-Object { $_ -match 'ui\.ps1' }).Count | Should -Be 1
        Assert-Silent 'Updated Sweepr'
    }

    It 'S-18 ends with 1 and claims no success when <Label>' -ForEach @(
        @{ Label = 'looking at the target fails unexpectedly'; Fails = 'kind' }
        @{ Label = 'the swap throws'; Fails = 'swap' }
        @{ Label = 'adding the PATH entry throws'; Fails = 'path' }
        @{ Label = 'the removal throws'; Fails = 'removal' }
    ) {
        $arguments = @{ InstallDir = $script:Case.Target; NoPrompt = $true }
        if ($Fails -eq 'kind') { Mock Get-SwSetupFolderKind { throw 'unexpected failure' } }
        if ($Fails -eq 'swap') { Mock Invoke-SwSetupSwap { throw 'unexpected failure' } }
        if ($Fails -eq 'path') { Mock Add-SwSetupPathEntry { throw 'unexpected failure' } }
        if ($Fails -eq 'removal') {
            $null = New-Installed -Root $script:Case.Target
            $arguments = @{ InstallDir = $script:Case.Target; Uninstall = $true }
            Mock Invoke-SwSetupRemoveMain { throw 'unexpected failure' }
        }
        $code = Invoke-Setup $arguments
        $code | Should -Be 1
        Assert-Silent 'Open a new terminal window'
        Assert-Silent 'Sweepr was removed'
        if ($Fails -ne 'path') { Assert-Silent 'is installed in' }
    }

    It 'LC-8 says how to start Sweepr and how to add it while there is no PATH entry' {
        $null = New-Installed -Root $script:Case.Target
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 0
        Assert-Says 'Updated Sweepr from 0.1.0 to 0.2.0.'
        Assert-Says 'The command sw is not on your PATH. Start Sweepr with: '
        $plain = $script:Case.Text.Replace('\', '/')
        $installer = (Resolve-Typed $script:Case.Target).Replace('\', '/') + '/install.ps1'
        $plain.Contains('To add it: powershell -ExecutionPolicy Bypass -File "' + $installer + '" -Components path') | Should -BeTrue -Because $script:Case.Text
        Assert-Silent 'Open a new terminal window'
    }

    It 'LC-8 names every file that was kept' {
        $kept = @(
            (Get-PathBelow $script:Case.Target 'kept-20270101-120000/bin/mine.ps1')
            (Get-PathBelow $script:Case.Target 'kept-20270101-120000/lib/core/ui.ps1')
        )
        $script:Case.SwapResult = [pscustomobject]@{ Success = $true; Message = $null; Kept = [string[]]$kept; Pending = $false }
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 0
        $lines = @($script:Case.Text.Split("`n") | Where-Object { $_ -match 'Kept in .+: .+' })
        $lines.Count | Should -Be 2
        @($lines | Where-Object { $_ -match 'kept-20270101-120000' }).Count | Should -Be 2
        @($lines | Where-Object { $_ -match 'mine\.ps1' }).Count | Should -Be 1
        @($lines | Where-Object { $_ -match 'ui\.ps1' }).Count | Should -Be 1
    }

    It 'LC-8 says that old files are removed later and still succeeds' {
        $script:Case.SwapResult = [pscustomobject]@{ Success = $true; Message = $null; Kept = [string[]]@(); Pending = $true }
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 0
        Assert-Says 'Some files of the previous version are still in use. Sweepr removes them at the next start.'
    }

    It 'S-18 reports a failed swap and changes nothing else' {
        $message = 'The installation failed: the disk is full. Nothing was installed.'
        $script:Case.SwapResult = [pscustomobject]@{ Success = $false; Message = $message; Kept = [string[]]@(); Pending = $false }
        Invoke-Setup @{ InstallDir = $script:Case.Target; Components = [string[]]@('path,shortcut') } | Should -Be 1
        Assert-Says $message
        Assert-Silent 'is installed in'
        Assert-Silent 'Open a new terminal window'
        $script:Case.PathWrites.Count | Should -Be 0
        $script:Case.ShortcutWrites.Count | Should -Be 0
    }

    It 'LC-5 keeps the installation and gives 1 when the PATH cannot be written' {
        $script:Case.PathFails = $true
        Invoke-Setup @{ InstallDir = $script:Case.Target; NoPrompt = $true } | Should -Be 1
        Assert-Says "Sweepr 0.2.0 is installed in $(Resolve-Typed $script:Case.Target)."
        Assert-Silent 'Open a new terminal window'
        [System.IO.File]::Exists((Join-Path $script:Case.Target 'sweepr.ps1')) | Should -BeTrue
    }

    It 'LC-6 keeps the installation and gives 1 when <Label>' -ForEach @(
        @{ Label = 'the shortcut cannot be written'; Situation = 'fails' }
        @{ Label = 'the shortcut belongs to another folder'; Situation = 'foreign' }
        @{ Label = 'Windows does not name the start menu'; Situation = 'no menu' }
    ) {
        if ($Situation -eq 'fails') { $script:Case.ShortcutFails = $true }
        if ($Situation -eq 'foreign') { Set-OwnShortcut (Join-Path $script:Case.Work 'another') }
        if ($Situation -eq 'no menu') { $script:Case.Known.StartMenuPrograms = $null }
        Invoke-Setup @{ InstallDir = $script:Case.Target; Components = [string[]]@('path,shortcut') } | Should -Be 1
        Assert-Says "Sweepr 0.2.0 is installed in $(Resolve-Typed $script:Case.Target)."
        $script:Case.ShortcutWrites.Count | Should -Be 0
        $script:Case.Swaps.Count | Should -Be 1
    }
}

Describe 'Setup installer: menu' {
    BeforeEach {
        . Initialize-Case

        function script:New-Key([string]$Name) {
            $keys = @{
                Up = @(0, 'UpArrow'); Down = @(0, 'DownArrow'); Space = @(32, 'Spacebar'); Enter = @(13, 'Enter')
                Escape = @(27, 'Escape'); SmallQ = @(113, 'Q'); Tab = @(9, 'Tab'); LetterX = @(120, 'X')
            }
            $shift = $Name -ceq 'CapitalQ'
            if ($shift) { return [System.ConsoleKeyInfo]::new([char]81, [System.ConsoleKey]::Q, $true, $false, $false) }
            return [System.ConsoleKeyInfo]::new([char][int]$keys[$Name][0], [System.ConsoleKey]$keys[$Name][1], $false, $false, $false)
        }
        # The choice of the menu after the given keys.
        function script:Select-With([string[]]$Default, [string[]]$Keys) {
            $script:Case.Keys = [System.Collections.Generic.Queue[object]]::new()
            foreach ($name in $Keys) { $script:Case.Keys.Enqueue((New-Key $name)) }
            $script:Case.Reads = 0
            $result = & $script:RealMenu -Default $Default 6>$null
            $script:Case.Keys.Count | Should -Be 0 -Because 'every key is read'
            return , $result
        }
        Mock Read-SwSetupKey {
            $script:Case.Reads++
            if ($script:Case.Reads -gt 100) { throw 'the menu does not end' }
            if ($script:Case.Keys.Count -eq 0) { return (New-Key 'Escape') }
            $script:Case.Keys.Dequeue()
        }
        $script:All = @('path', 'shortcut', 'analyze', 'status')
        # Every entry once: the space bar, then down to the next one.
        $script:Everyone = @('Space', 'Down', 'Space', 'Down', 'Space', 'Down', 'Space', 'Enter')
    }
    AfterEach { Restore-Case }

    It 'LC-2 returns the preselection on Enter' {
        $result = Select-With @('path', 'analyze', 'status') @('Enter')
        @($result | Sort-Object) | Should -BeExactly @('analyze', 'path', 'status')
    }

    It 'LC-2 returns an empty list, not nothing, when nothing is chosen' {
        $result = Select-With $script:All $script:Everyone
        $null -eq $result | Should -BeFalse
        @($result).Count | Should -Be 0
    }

    It 'LC-2 returns one chosen component as a list' {
        $result = Select-With @('path') @('Enter')
        $result -is [array] | Should -BeTrue
        @($result) | Should -BeExactly @('path')
    }

    It 'LC-2 cancels with <Key>, also after a change' -ForEach @(@{ Key = 'Escape' }, @{ Key = 'SmallQ' }, @{ Key = 'CapitalQ' }) {
        $result = Select-With @('path') @('Space', $Key)
        $null -eq $result | Should -BeTrue
    }

    It 'LC-2 switches one component with the space bar and back again' {
        $three = Select-With $script:All @('Space', 'Enter')
        @($three).Count | Should -Be 3
        $four = Select-With $script:All @('Space', 'Space', 'Enter')
        @($four).Count | Should -Be 4
    }

    It 'LC-2 offers exactly the four components, reached with the arrow keys' {
        $others = Select-With @('path') $script:Everyone
        @($others | Sort-Object) | Should -BeExactly @('analyze', 'shortcut', 'status')
    }

    It 'LC-2 moves back with the arrow up' {
        $first = Select-With $script:All @('Space', 'Enter')
        $again = Select-With $script:All @('Down', 'Up', 'Space', 'Enter')
        @($again | Sort-Object) | Should -BeExactly @($first | Sort-Object)
    }

    It 'LC-2 ignores other keys' {
        $result = Select-With @('status') @('LetterX', 'Tab', 'Enter')
        @($result) | Should -BeExactly @('status')
    }

    It 'LC-2 names the four components on the screen' {
        $script:Case.Keys = [System.Collections.Generic.Queue[object]]::new()
        $script:Case.Keys.Enqueue((New-Key 'Enter'))
        $script:Case.Reads = 0
        $text = (@(& $script:RealMenu -Default @('path') 6>&1) | Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { [string]$_ }) -join "`n"
        foreach ($name in 'path', 'shortcut', 'analyze', 'status') { $text | Should -Match $name }
    }
}

Describe 'Setup installer: -Uninstall' {
    BeforeEach {
        . Initialize-Case
        $null = New-Installed -Root $script:Case.Default
    }
    AfterEach { Restore-Case }

    It 'LD-1 removes the folder of -InstallDir and hands on the exit code <Code>' -ForEach @(@{ Code = 0 }, @{ Code = 1 }) {
        $null = New-Installed -Root $script:Case.Target
        $script:Case.RemoveCode = $Code
        Invoke-Setup @{ Uninstall = $true; InstallDir = $script:Case.Target } | Should -Be $Code
        $script:Case.Removals.Count | Should -Be 1
        $script:Case.Removals[0].Root.TrimEnd('\', '/') | Should -Be $script:Case.Target
        $script:Case.Removals[0].DryRun | Should -BeFalse
        $script:Case.Swaps.Count | Should -Be 0
        $script:Case.PathWrites.Count | Should -Be 0
    }

    It 'LD-1 removes the folder of the script when <Label>' -ForEach @(
        @{ Label = 'it is an installation'; Situation = 'installed' }
        @{ Label = 'it is a Git clone'; Situation = 'clone' }
        @{ Label = 'it is a portable copy'; Situation = 'portable' }
    ) {
        if ($Situation -eq 'installed') { Add-FileList $script:Case.Source }
        if ($Situation -eq 'clone') { $null = New-Folder (Join-Path $script:Case.Source '.git') }
        if ($Situation -eq 'portable') { Add-File $script:Case.Source 'sweepr.portable' '' }
        $null = Invoke-Setup @{ Uninstall = $true }
        $script:Case.Removals.Count | Should -Be 1
        $script:Case.Removals[0].Root.TrimEnd('\', '/') | Should -Be $script:Case.Source
    }

    It 'LD-1 never falls back to another folder when the folder of the script is <Label>' -ForEach @(
        @{ Label = 'an unpacked release'; Delete = $null }
        @{ Label = 'foreign'; Delete = 'sweepr.ps1' }
    ) {
        if ($Delete) { [System.IO.File]::Delete((Join-Path $script:Case.Source $Delete)) }
        $default = Get-Snapshot $script:Case.Default
        $source = Get-Snapshot $script:Case.Source
        Invoke-Setup @{ Uninstall = $true } | Should -Be 1
        $plain = $script:Case.Text.Replace('\', '/')
        $want = 'There is no installation in ' + $script:Case.Source.Replace('\', '/') + '. Name the folder: install.ps1 -Uninstall -InstallDir ' + $script:Case.Default.Replace('\', '/')
        $plain.Contains($want) | Should -BeTrue -Because $script:Case.Text
        $script:Case.Removals.Count | Should -Be 0
        Get-Snapshot $script:Case.Default | Should -Be $default
        Get-Snapshot $script:Case.Source | Should -Be $source
    }

    It 'LD-2 leaves it to the removal to name a damaged folder given with -InstallDir' {
        $null = Invoke-Setup @{ Uninstall = $true; InstallDir = $script:Case.Source }
        $script:Case.Removals.Count | Should -Be 1
        $script:Case.Removals[0].Root.TrimEnd('\', '/') | Should -Be $script:Case.Source
    }

    It 'S-14 checks the session <Session> before it says that there is no installation' -ForEach @(
        @{ Session = 'ElevatedByUac'; Message = 'does not need administrator rights' }
        @{ Session = 'Unknown'; Message = 'could not determine whether this session is elevated' }
    ) {
        $script:Case.Session = $Session
        $script:Case.Journal = 'Swap'
        Invoke-Setup @{ Uninstall = $true } | Should -Be 1
        Assert-Says $Message
        Assert-Silent 'There is no installation'
        $script:Case.Repairs.Count | Should -Be 0
        $script:Case.Removals.Count | Should -Be 0
    }

    It 'LD-1 recovers a half swapped folder of the script before it judges it: <Label>' -ForEach @(
        @{ Label = 'an installation again'; Restored = $true }
        @{ Label = 'still no installation'; Restored = $false }
    ) {
        # The file list is set aside, so the folder looks damaged until the update is undone.
        Add-File $script:Case.Source '.sweepr-update/swap.txt' 'unfinished'
        $script:Case.Journal = 'Swap'
        $script:Case.JournalFolder = $script:Case.Source
        $script:Case.Restored = $Restored
        $script:Case.OnRepair = {
            if ($script:Case.Restored) { Add-FileList $script:Case.Source }
            [System.IO.File]::Delete((Get-PathBelow $script:Case.Source '.sweepr-update/swap.txt'))
            $script:Case.Journal = 'None'
        }
        $message = 'An interrupted update was undone. Sweepr 0.2.0 is active.'
        $script:Case.Repair = [pscustomobject]@{ State = 'Undone'; Message = $message; RouterReplaced = $false; Kept = [string[]]@() }
        $default = Get-Snapshot $script:Case.Default
        $code = Invoke-Setup @{ Uninstall = $true }
        $script:Case.Repairs.Count | Should -Be 1
        $script:Case.Repairs[0].TrimEnd('\', '/') | Should -Be $script:Case.Source
        Assert-Says $message
        Get-Snapshot $script:Case.Default | Should -Be $default
        if ($Restored) {
            $code | Should -Be 0
            Assert-Silent 'There is no installation'
            $script:Case.Removals.Count | Should -Be 1
            $script:Case.Removals[0].Root.TrimEnd('\', '/') | Should -Be $script:Case.Source
        }
        else {
            $code | Should -Be 1
            Assert-Says 'There is no installation in '
            $script:Case.Removals.Count | Should -Be 0
        }
    }

    It 'LB-9 ends after an undone update that replaced the router and asks to run the command again' {
        Add-FileList $script:Case.Source
        Add-File $script:Case.Source '.sweepr-update/swap.txt' 'unfinished'
        $script:Case.Journal = 'Swap'
        $script:Case.OnRepair = {
            [System.IO.File]::Delete((Get-PathBelow $script:Case.Source '.sweepr-update/swap.txt'))
            $script:Case.Journal = 'None'
        }
        $message = 'An interrupted update was undone. Run the command again.'
        $script:Case.Repair = [pscustomobject]@{ State = 'Undone'; Message = $message; RouterReplaced = $true; Kept = [string[]]@() }
        Invoke-Setup @{ Uninstall = $true } | Should -Be 1
        $script:Case.Continued | Should -Be @($false)
        Assert-Says $message
        $script:Case.Removals.Count | Should -Be 0
    }

    It 'LD-1 says why a half swapped folder cannot be recovered, not that it is no installation' {
        $script:Case.Journal = 'Swap'
        $script:Case.JournalFolder = $script:Case.Source
        $message = 'Sweepr is being changed in another window. Try again in a moment.'
        $script:Case.Repair = [pscustomobject]@{ State = 'Busy'; Message = $message; RouterReplaced = $false; Kept = [string[]]@() }
        Invoke-Setup @{ Uninstall = $true } | Should -Be 1
        Assert-Says $message
        Assert-Silent 'There is no installation'
        $script:Case.Removals.Count | Should -Be 0
    }

    It 'S-17 does not recover the folder of the script for a preview' {
        Add-File $script:Case.Source '.sweepr-update/swap.txt' 'unfinished'
        $script:Case.Journal = 'Swap'
        $script:Case.JournalFolder = $script:Case.Source
        $env:SWEEPR_DRY_RUN = '1'
        $before = Get-Snapshot $script:Case.Source
        $code = Invoke-Setup @{ Uninstall = $true }
        $script:Case.Repairs.Count | Should -Be 0
        Assert-Silent 'There is no installation'
        Get-Snapshot $script:Case.Source | Should -Be $before
        # The installer may say it itself or leave it to the removal, which then gets a preview.
        if ($script:Case.Removals.Count -eq 0) {
            $code | Should -Be 1
            Assert-Says 'An interrupted update must be finished first. Run sw once, then try again. Nothing was changed.'
        }
        else {
            ($script:Case.Removals[0].DryRun -or $script:Case.Removals[0].Variable -ceq '1') | Should -BeTrue
        }
    }

    It 'S-17 hands a preview to the removal while SWEEPR_DRY_RUN is <Value>' -ForEach $script:DryRunOn {
        $env:SWEEPR_DRY_RUN = $Value
        $null = Invoke-Setup @{ Uninstall = $true; InstallDir = $script:Case.Default }
        $script:Case.Removals.Count | Should -Be 1
        # The removal previews for -DryRun and for the variable; one of the two must reach it.
        $call = $script:Case.Removals[0]
        ($call.DryRun -or $call.Variable -ceq $Value) | Should -BeTrue
        Assert-Silent 'nothing was downloaded'
    }

    It 'LD-1 removes for real while SWEEPR_DRY_RUN is 0' {
        $env:SWEEPR_DRY_RUN = '0'
        $null = Invoke-Setup @{ Uninstall = $true; InstallDir = $script:Case.Default }
        $script:Case.Removals[0].DryRun | Should -BeFalse
    }

    It 'LD-1 ignores components with -Uninstall' {
        $env:SWEEPR_COMPONENTS = 'foo'
        Invoke-Setup @{ Uninstall = $true; InstallDir = $script:Case.Default; Components = [string[]]@('foo') } | Should -Be 0
        $script:Case.Removals.Count | Should -Be 1
        $script:Case.PathWrites.Count | Should -Be 0
        Assert-Silent 'Unknown component'
    }

    It 'LC-1 shows help for -Uninstall -ShowHelp and removes nothing' {
        Invoke-Setup @{ Uninstall = $true; ShowHelp = $true } | Should -Be 0
        Assert-Says '-Uninstall'
        Assert-NoAction
    }
}
