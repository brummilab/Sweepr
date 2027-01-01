# Sweepr - tests for install.ps1 run as a script in a process of its own: parameter binding, exit codes, -Uninstall
# with the real removal, and a program folder without lib.
#
# The script runs from a copy below TestDrive. The modules of that copy get stand-ins appended to them, so that the
# later definition wins: the known folders, the session, the target rules, the user PATH, the shortcut, the program
# download, the swap and the console check. A process that does not show the stand-ins runs nothing.
#
# The installer is used only when its syntax tree shows Invoke-SwSetupMain.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Installer = [System.IO.Path]::Combine($script:RepoRoot, 'install.ps1')
    $script:LibFolder = [System.IO.Path]::Combine($script:RepoRoot, 'lib')
    $script:Shell = (Get-Process -Id $PID).Path
    $script:Variables = @('SWEEPR_DRY_RUN', 'SWEEPR_COMPONENTS', 'SWEEPR_DATA_DIR', 'SWEEPR_NO_OPLOG')
    $script:NewInstaller = $false
    if ([System.IO.File]::Exists($script:Installer)) {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Installer, [ref]$tokens, [ref]$errors)
        $main = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-SwSetupMain' }, $true)
        $script:NewInstaller = @($errors).Count -eq 0 -and @($main).Count -eq 1
    }

    function script:New-Folder([string]$Path) {
        $null = [System.IO.Directory]::CreateDirectory($Path)
        return $Path
    }
    function script:Get-PathBelow([string]$Root, [string]$Relative) {
        return [System.IO.Path]::Combine([string[]](@($Root) + $Relative.Split('/')))
    }
    function script:Add-File([string]$Root, [string]$Relative, [string]$Text = 'content') {
        $path = Get-PathBelow $Root $Relative
        $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($path))
        [System.IO.File]::WriteAllText($path, $Text)
    }
    function script:ConvertTo-Literal([string]$Text) { return "'" + $Text.Replace("'", "''") + "'" }

    function script:Add-StandIn([string]$Root, [string]$Relative, [string]$Text) {
        $path = Get-PathBelow $Root $Relative
        if ([System.IO.File]::Exists($path)) { [System.IO.File]::AppendAllText($path, "`r`n" + $Text + "`r`n") }
    }

    function script:Copy-Program([string]$Root) {
        $null = New-Folder $Root
        [System.IO.File]::Copy($script:Installer, (Join-Path $Root 'install.ps1'), $true)
        foreach ($file in [System.IO.Directory]::GetFiles($script:LibFolder, '*.ps1', [System.IO.SearchOption]::AllDirectories)) {
            $to = Join-Path $Root ('lib' + $file.Substring($script:LibFolder.Length))
            $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($to))
            [System.IO.File]::Copy($file, $to, $true)
        }
        Add-File $Root 'VERSION' '0.2.0'
        Add-File $Root 'sweepr.ps1' '# router'
        Add-File $Root 'bin/remove.ps1' '# command'
        Add-File $Root 'bin/analyze.exe' 'program'
        Add-File $Root 'bin/status.exe' 'program'
    }

    function script:Add-StandIns([string]$Root, [string]$Session) {
        $work = $script:Case.Work
        $known = @{
            Profile = 'u'; LocalAppData = 'u/l'; RoamingAppData = 'u/r'; Desktop = 'u/d'; Documents = 'u/doc'
            StartMenuPrograms = 'menu'; System = 'system'; Windows = 'windows'; ProgramFiles = 'pf'; ProgramFilesX86 = 'pf86'; ProgramData = 'pd'
        }
        $table = ($known.Keys | ForEach-Object { "$_ = " + (ConvertTo-Literal (Get-PathBelow $work $known[$_])) }) -join '; '
        Add-StandIn $Root 'lib/setup/folder.ps1' @"
function Get-SwSetupKnownFolder { param([string]`$Name) (@{ $table })[`$Name] }
function Resolve-SwSetupTarget {
    param([string]`$Path, [switch]`$ForRemoval)
    if (`$Path -eq '') { `$Path = $(ConvertTo-Literal $script:Case.Default) }
    [pscustomobject]@{ Path = [System.IO.Path]::GetFullPath(`$Path).TrimEnd('\', '/'); Problem = `$null }
}
"@
        Add-StandIn $Root 'lib/uninstall/inventory.ps1' "function Get-SwUninstallSessionType { '$Session' }"
        $pathFile = ConvertTo-Literal (Join-Path $work 'userpath.txt')
        $linkLog = ConvertTo-Literal (Join-Path $work 'shortcut.log')
        Add-StandIn $Root 'lib/setup/integration.ps1' @"
`$script:SwSetupEnvironmentKey = 'Software\SweeprTest-$([guid]::NewGuid().ToString('N'))'
function Get-SwSetupUserPath {
    `$value = ''
    if ([System.IO.File]::Exists($pathFile)) { `$value = [System.IO.File]::ReadAllText($pathFile) }
    [pscustomobject]@{ Value = `$value; Kind = 'ExpandString' }
}
function Set-SwSetupUserPath { param(`$Value, `$Kind) [System.IO.File]::WriteAllText($pathFile, [string]`$Value) }
function Send-SwSetupEnvironmentChange { }
function Get-SwSetupShortcut { param(`$Folder) }
function Write-SwSetupShortcutFile { param(`$Path, `$Target, `$Arguments, `$WorkingDirectory) [System.IO.File]::AppendAllText($linkLog, [string]`$Path) }
"@
        $swapLog = ConvertTo-Literal (Join-Path $work 'swap.log')
        Add-StandIn $Root 'lib/setup/swap.ps1' @"
function Invoke-SwSetupSwap {
    param(`$Source, `$Root, `$Tools, `$Kind, `$Version)
    `$names = @(`$Tools | Where-Object { `$_ } | Sort-Object) -join ','
    [System.IO.File]::AppendAllText($swapLog, "`$Kind|`$Root|`$names``n")
    `$null = [System.IO.Directory]::CreateDirectory([string]`$Root)
    [System.IO.File]::WriteAllText([System.IO.Path]::Combine([string]`$Root, 'sweepr.ps1'), '# router')
    [pscustomobject]@{ Success = `$true; Message = `$null; Kept = [string[]]@(); Pending = `$false }
}
"@
        Add-StandIn $Root 'lib/core/tui_binaries.ps1' 'function Resolve-SwTuiBinary { param($Name, $WindowsDir, $DestinationPath, $SourcePath, $Version, [switch]$Refresh) [string]$DestinationPath }'
        Add-StandIn $Root 'lib/core/log.ps1' 'function Test-SwInteractiveOutput { $false }'
    }

    # A program folder with stand-ins, by default the unpacked release.
    function script:New-Program([string]$Name = 'src', [string]$Session = 'Normal') {
        $root = Join-Path $script:Case.Work $Name
        Copy-Program $root
        Add-StandIns $root $Session
        return $root
    }
    function script:New-Installed([string]$Root) {
        Add-File $Root 'sweepr.ps1' '# installed router'
        Add-File $Root 'lib/core/base.ps1' '# installed module'
        Add-File $Root 'VERSION' '0.1.0'
        $lines = foreach ($name in 'VERSION', 'lib/core/base.ps1', 'sweepr.ps1') {
            $sha = [System.Security.Cryptography.SHA256]::Create()
            try { $hash = ([System.BitConverter]::ToString($sha.ComputeHash([System.IO.File]::ReadAllBytes((Get-PathBelow $Root $name))))).Replace('-', '').ToLowerInvariant() }
            finally { $sha.Dispose() }
            $hash + '  ' + $name + "`n"
        }
        [System.IO.File]::WriteAllText((Join-Path $Root 'sweepr-files.txt'), ($lines -join ''), [System.Text.UTF8Encoding]::new($false))
    }
    function script:Get-Snapshot([string]$Root) {
        if (-not [System.IO.Directory]::Exists($Root)) { return 'no folder' }
        @([System.IO.Directory]::GetFileSystemEntries($Root, '*', [System.IO.SearchOption]::AllDirectories) | Sort-Object | ForEach-Object {
                $text = ''
                if ([System.IO.File]::Exists($_)) { $text = [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($_)) }
                $_.Substring($Root.Length) + '|' + $text
            })
    }

    # Starts the shell with the test environment and returns exit code and both outputs.
    function script:Start-Shell([string]$Arguments, [hashtable]$Environment = @{}) {
        $saved = @{}
        foreach ($name in $script:Variables) { $saved[$name] = [System.Environment]::GetEnvironmentVariable($name) }
        try {
            foreach ($name in $script:Variables) { [System.Environment]::SetEnvironmentVariable($name, $Environment[$name]) }
            [System.Environment]::SetEnvironmentVariable('SWEEPR_NO_OPLOG', '1')
            [System.Environment]::SetEnvironmentVariable('SWEEPR_DATA_DIR', (Join-Path $script:Case.Work 'data'))
            $info = [System.Diagnostics.ProcessStartInfo]::new()
            $info.FileName = $script:Shell
            $info.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass ' + $Arguments
            $info.UseShellExecute = $false
            $info.RedirectStandardInput = $true
            $info.RedirectStandardOutput = $true
            $info.RedirectStandardError = $true
            $info.WorkingDirectory = $script:Case.Work
            $process = [System.Diagnostics.Process]::Start($info)
        }
        finally {
            foreach ($name in $script:Variables) { [System.Environment]::SetEnvironmentVariable($name, $saved[$name]) }
        }
        $process.StandardInput.Close()
        $errorTask = $process.StandardError.ReadToEndAsync()
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        if (-not $process.WaitForExit(90000)) {
            $process.Kill()
            throw 'the script did not end'
        }
        $text = ($outputTask.Result + "`n" + $errorTask.Result) -replace '\x1B\[[0-9;]*[A-Za-z]', ''
        return [pscustomobject]@{ Code = $process.ExitCode; Output = $outputTask.Result; Errors = $errorTask.Result; Text = $text }
    }
    function script:ConvertTo-Encoded([string]$Code) {
        return '-EncodedCommand ' + [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes("`$ProgressPreference = 'SilentlyContinue'`n" + $Code))
    }

    # Nothing runs unless a process that loads the copy sees the stand-ins.
    function script:Assert-StandIns([string]$Root, [string]$Session = 'Normal') {
        $code = ". $(ConvertTo-Literal (Join-Path $Root 'install.ps1'))`n(Get-SwSetupKnownFolder -Name LocalAppData); (Get-SwUninstallSessionType)"
        $result = Start-Shell (ConvertTo-Encoded $code) @{ SWEEPR_DRY_RUN = '1' }
        $seen = @($result.Output -split "`r?`n" | Where-Object { $_ })
        $want = @((Get-PathBelow $script:Case.Work 'u/l'), $Session)
        if (($seen -join '|') -cne ($want -join '|')) { throw "the stand-ins are not in effect, nothing is started: $($result.Text)" }
    }
    function script:Invoke-Script([string]$Root, [string[]]$Arguments = @(), [hashtable]$Environment = @{}, [string]$Session = 'Normal') {
        Assert-StandIns $Root $Session
        $words = @($Arguments | ForEach-Object { '"' + $_ + '"' }) -join ' '
        $words = $words -replace '"(-[A-Za-z]+)"', '$1'
        return Start-Shell ('-File "' + (Join-Path $Root 'install.ps1') + '" ' + $words) $Environment
    }
    function script:Read-Log([string]$Name) {
        $path = Join-Path $script:Case.Work $Name
        if (-not [System.IO.File]::Exists($path)) { return '' }
        return [System.IO.File]::ReadAllText($path).TrimEnd("`n")
    }

    function script:Initialize-Case {
        if (-not $script:NewInstaller) { throw 'install.ps1 is not the new installer: it is not started' }
        $work = [System.IO.Path]::GetFullPath((New-Folder (Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8)))))
        $null = New-Folder (Join-Path $work 'menu')
        $script:Case = @{ Work = $work; Default = (Get-PathBelow $work 'u/l/Programs/sweepr-cli'); Target = (Join-Path $work 't') }
    }
}

Describe 'Setup installer script: parameters and exit codes' {
    BeforeEach { Initialize-Case }

    It 'LC-1 only defines functions when dot-sourced' {
        $source = New-Program
        Assert-StandIns $source
        $before = Get-Snapshot $script:Case.Work
        $result = Start-Shell (ConvertTo-Encoded ". $(ConvertTo-Literal (Join-Path $source 'install.ps1'))`n'loaded'")
        $result.Output.Trim() | Should -BeExactly 'loaded'
        $result.Code | Should -Be 0
        Get-Snapshot $script:Case.Work | Should -Be $before
    }

    It 'LC-8 installs with exactly -InstallDir and -NoPrompt' {
        $source = New-Program
        $result = Invoke-Script $source @('-InstallDir', $script:Case.Target, '-NoPrompt')
        $result.Code | Should -Be 0 -Because $result.Text
        $result.Errors.Trim() | Should -BeExactly ''
        Read-Log 'swap.log' | Should -BeExactly ('Missing|' + $script:Case.Target + '|analyze,status')
        Read-Log 'userpath.txt' | Should -BeExactly $script:Case.Target
        $result.Text.Contains('Sweepr 0.2.0 is installed in ' + $script:Case.Target + '.') | Should -BeTrue -Because $result.Text
    }

    It 'LC-2 splits -Components that -File passes as one text' {
        $source = New-Program
        $result = Invoke-Script $source @('-InstallDir', $script:Case.Target, '-NoPrompt', '-Components', 'path,status')
        $result.Code | Should -Be 0 -Because $result.Text
        Read-Log 'swap.log' | Should -BeExactly ('Missing|' + $script:Case.Target + '|status')
        Read-Log 'userpath.txt' | Should -BeExactly $script:Case.Target
        Read-Log 'shortcut.log' | Should -BeExactly ''
    }

    It 'LC-2 takes -Components as an array' {
        $source = New-Program
        Assert-StandIns $source
        $code = "& $(ConvertTo-Literal (Join-Path $source 'install.ps1')) -InstallDir $(ConvertTo-Literal $script:Case.Target) -NoPrompt -Components path,status`nexit `$LASTEXITCODE"
        $result = Start-Shell (ConvertTo-Encoded $code)
        $result.Code | Should -Be 0 -Because $result.Text
        Read-Log 'swap.log' | Should -BeExactly ('Missing|' + $script:Case.Target + '|status')
        Read-Log 'userpath.txt' | Should -BeExactly $script:Case.Target
    }

    It 'LC-2 ends with exit code 2 for an unknown component' {
        $source = New-Program
        $result = Invoke-Script $source @('-InstallDir', $script:Case.Target, '-Components', 'foo')
        $result.Code | Should -Be 2 -Because $result.Text
        [System.IO.Directory]::Exists($script:Case.Target) | Should -BeFalse
    }

    It 'LC-8 refuses <Label> and changes nothing' -ForEach @(
        @{ Label = 'a folder without the name of its parameter'; Words = @('<target>') }
        @{ Label = 'a parameter it does not have'; Words = @('-InstallDir', '<target>', '-NoPrompt', '-Force') }
        @{ Label = 'the former parameter AddToPath'; Words = @('-InstallDir', '<target>', '-NoPrompt', '-AddToPath') }
    ) {
        $source = New-Program
        $result = Invoke-Script $source @($Words | ForEach-Object { $_.Replace('<target>', $script:Case.Target) })
        $result.Code | Should -Not -Be 0
        [System.IO.Directory]::Exists($script:Case.Target) | Should -BeFalse
        [System.IO.Directory]::Exists($script:Case.Default) | Should -BeFalse
        Read-Log 'swap.log' | Should -BeExactly ''
        Read-Log 'userpath.txt' | Should -BeExactly ''
    }

    It 'LC-1 shows every parameter for -ShowHelp, also in an elevated session' {
        $source = New-Program -Session 'ElevatedByUac'
        $result = Invoke-Script $source @('-ShowHelp') -Session 'ElevatedByUac'
        $result.Code | Should -Be 0 -Because $result.Text
        foreach ($name in '-InstallDir', '-Components', '-NoPrompt', '-Uninstall', '-ShowHelp') {
            $result.Text.Contains($name) | Should -BeTrue -Because "$name is a parameter"
        }
        foreach ($name in 'path', 'shortcut', 'analyze', 'status') { $result.Text | Should -Match $name }
        $result.Text | Should -Not -Match 'AddToPath'
    }

    It 'LC-4 sets up a Git clone for -InstallDir, -NoPrompt and -Components path' {
        $clone = New-Program -Name 'clone'
        $null = New-Folder (Join-Path $clone '.git')
        $result = Invoke-Script $clone @('-InstallDir', $clone, '-NoPrompt', '-Components', 'path')
        $result.Code | Should -Be 0 -Because $result.Text
        [System.IO.File]::Exists((Join-Path $clone 'sw.cmd')) | Should -BeTrue
        [System.IO.File]::Exists((Join-Path $clone 'sweepr.cmd')) | Should -BeTrue
        Read-Log 'userpath.txt' | Should -BeExactly $clone
        Read-Log 'swap.log' | Should -BeExactly ''
    }
}

Describe 'Setup installer script: -Uninstall with the real removal' {
    BeforeEach { Initialize-Case }

    It 'S-14 refuses -Uninstall in an elevated session for <Label>' -ForEach @(
        @{ Label = 'an installation'; Portable = $false; Variables = @{} }
        @{ Label = 'a portable folder'; Portable = $true; Variables = @{} }
        @{ Label = 'a preview'; Portable = $false; Variables = @{ SWEEPR_DRY_RUN = '1' } }
    ) {
        $source = New-Program -Session 'ElevatedByUac'
        New-Installed $script:Case.Target
        if ($Portable) { Add-File $script:Case.Target 'sweepr.portable' '' }
        $before = Get-Snapshot $script:Case.Target
        $result = Invoke-Script $source @('-Uninstall', '-InstallDir', $script:Case.Target) $Variables -Session 'ElevatedByUac'
        $result.Code | Should -Be 1 -Because $result.Text
        $result.Text.Contains('Sweepr is installed per user and does not need administrator rights.') | Should -BeTrue -Because $result.Text
        Get-Snapshot $script:Case.Target | Should -Be $before
    }

    It 'LD-1 undoes a half swapped folder of the script before it removes it' {
        $source = New-Program
        # An update that stopped between setting the old file list aside and moving the new one in.
        $old = Join-Path $script:Case.Work 'oldlist'
        Add-File $old 'VERSION' '0.2.0'
        Add-File $old 'sweepr.ps1' '# router'
        $lines = foreach ($name in 'VERSION', 'sweepr.ps1') {
            $sha = [System.Security.Cryptography.SHA256]::Create()
            try { $hash = ([System.BitConverter]::ToString($sha.ComputeHash([System.IO.File]::ReadAllBytes((Join-Path $old $name))))).Replace('-', '').ToLowerInvariant() }
            finally { $sha.Dispose() }
            $hash + '  ' + $name + "`n"
        }
        $list = $lines -join ''
        Add-File $source '.sweepr-update/old/sweepr-files.txt' $list
        Add-File $source '.sweepr-update/new/sweepr-files.txt' $list
        Add-File $source '.sweepr-update/new/sweepr.ps1' '# new router'
        Add-File $source '.sweepr-update/swap.txt' "sweepr-swap 1`nfrom 0.2.0`nto 0.3.0`nroot existing`nreplace sweepr-files.txt`ncommit sweepr.ps1`n"

        $result = Invoke-Script $source @('-Uninstall')
        $result.Code | Should -Be 1 -Because $result.Text
        $result.Text.Contains('An interrupted update was undone. Sweepr 0.2.0 is active.') | Should -BeTrue -Because $result.Text
        $result.Text.Contains('There is no installation') | Should -BeFalse -Because $result.Text
        # It gets as far as the removal, which has no console here.
        $result.Text.Contains('sw remove needs an interactive console.') | Should -BeTrue -Because $result.Text
        [System.IO.File]::ReadAllText((Join-Path $source 'sweepr-files.txt')) | Should -BeExactly $list
        [System.IO.File]::ReadAllText((Join-Path $source 'sweepr.ps1')) | Should -BeExactly '# router'
        [System.IO.File]::Exists((Get-PathBelow $source '.sweepr-update/swap.txt')) | Should -BeFalse
    }

    It 'LD-5 does not remove without a console' {
        $source = New-Program
        New-Installed $script:Case.Target
        $before = Get-Snapshot $script:Case.Target
        $result = Invoke-Script $source @('-Uninstall', '-InstallDir', $script:Case.Target)
        $result.Code | Should -Be 1 -Because $result.Text
        $result.Text.Contains('sw remove needs an interactive console. Preview with: sw remove --dry-run') | Should -BeTrue -Because $result.Text
        Get-Snapshot $script:Case.Target | Should -Be $before
    }

    It 'S-17 only previews -Uninstall while SWEEPR_DRY_RUN is set' {
        $source = New-Program
        New-Installed $script:Case.Target
        $before = Get-Snapshot $script:Case.Target
        $result = Invoke-Script $source @('-Uninstall', '-InstallDir', $script:Case.Target) @{ SWEEPR_DRY_RUN = '1' }
        $result.Code | Should -Be 0 -Because $result.Text
        Get-Snapshot $script:Case.Target | Should -Be $before
    }

    It 'S-17 does not preview -Uninstall while an update is unfinished' {
        $source = New-Program
        New-Installed $script:Case.Target
        Add-File $script:Case.Target '.sweepr-update/swap.txt' 'unfinished'
        $before = Get-Snapshot $script:Case.Target
        $result = Invoke-Script $source @('-Uninstall', '-InstallDir', $script:Case.Target) @{ SWEEPR_DRY_RUN = '1' }
        $result.Code | Should -Be 1 -Because $result.Text
        $result.Text.Contains('An interrupted update must be finished first. Run sw once, then try again. Nothing was changed.') | Should -BeTrue -Because $result.Text
        Get-Snapshot $script:Case.Target | Should -Be $before
    }
}

Describe 'Setup installer script: folders that take no new installation' {
    BeforeAll {
        # A first installation that stopped before its last step: only sweepr.ps1 still waits in new\.
        function script:Add-InterruptedInstallation([string]$Root) {
            foreach ($name in 'bin/analyze.exe', 'bin/status.exe') { [System.IO.File]::Delete((Get-PathBelow $Root $name)) }
            $lines = foreach ($file in [System.IO.Directory]::GetFiles($Root, '*', [System.IO.SearchOption]::AllDirectories)) {
                $name = $file.Substring($Root.Length + 1).Replace('\', '/')
                $sha = [System.Security.Cryptography.SHA256]::Create()
                try { $hash = ([System.BitConverter]::ToString($sha.ComputeHash([System.IO.File]::ReadAllBytes($file)))).Replace('-', '').ToLowerInvariant() }
                finally { $sha.Dispose() }
                $hash + '  ' + $name + "`n"
            }
            Add-File $Root 'sweepr-files.txt' ($lines -join '')
            $null = New-Folder (Get-PathBelow $Root '.sweepr-update/new')
            [System.IO.File]::Move((Get-PathBelow $Root 'sweepr.ps1'), (Get-PathBelow $Root '.sweepr-update/new/sweepr.ps1'))
            $units = 'add lib', 'add bin', 'add VERSION', 'add install.ps1', 'add sweepr-files.txt', 'first sweepr.ps1'
            Add-File $Root '.sweepr-update/swap.txt' ((@('sweepr-swap 1', 'from -', 'to 0.2.0', 'root new') + $units -join "`n") + "`n")
        }
    }
    BeforeEach { Initialize-Case }

    It 'LC-1 ends after undoing the first installation in its own folder, <Label>' -ForEach @(
        @{ Label = 'which removes the folder, without -InstallDir'; Named = $false; Edited = $false }
        @{ Label = 'which removes the folder, with -InstallDir'; Named = $true; Edited = $false }
        @{ Label = 'which leaves only kept files, without -InstallDir'; Named = $false; Edited = $true }
        @{ Label = 'which leaves only kept files, with -InstallDir'; Named = $true; Edited = $true }
    ) {
        $root = New-Program -Name 'first'
        Add-InterruptedInstallation $root
        # A file that was edited since is not deleted but kept, so the folder stays.
        if ($Edited) { Add-File $root 'VERSION' 'edited' }
        $arguments = @('-NoPrompt', '-Components', 'path,shortcut')
        if ($Named) { $arguments += '-InstallDir', $root }
        $result = Invoke-Script $root $arguments
        $result.Code | Should -Be 1 -Because $result.Text
        $result.Text.Contains("An interrupted installation in $root was undone. Install Sweepr again with the one-line installer.") | Should -BeTrue -Because $result.Text
        Read-Log 'swap.log' | Should -BeExactly ''
        Read-Log 'userpath.txt' | Should -BeExactly ''
        Read-Log 'shortcut.log' | Should -BeExactly ''
        [System.IO.Directory]::Exists($script:Case.Default) | Should -BeFalse
        if ($Edited) {
            $left = @([System.IO.Directory]::GetFileSystemEntries($root) | ForEach-Object { [System.IO.Path]::GetFileName($_) })
            $left.Count | Should -Be 1 -Because ($left -join ', ')
            $left[0] | Should -Match '\Akept-'
            [System.IO.File]::ReadAllText((Get-PathBelow (Join-Path $root $left[0]) 'VERSION')) | Should -BeExactly 'edited'
        }
        else { [System.IO.Directory]::Exists($root) | Should -BeFalse }
    }

    It 'LC-1 installs nothing when it is started from a <Manager> folder without -InstallDir' -ForEach @(
        @{ Manager = 'winget'; Relative = 'Microsoft/WinGet/Packages/brummilab.Sweepr_Fixture'; Command = 'winget upgrade brummilab.Sweepr' }
        @{ Manager = 'Scoop'; Relative = 'scoop/apps/sweepr/current'; Command = 'scoop update sweepr' }
    ) {
        $root = New-Program -Name $Relative
        $before = Get-Snapshot $root
        $result = Invoke-Script $root @('-NoPrompt', '-Components', 'path,shortcut')
        $result.Code | Should -Be 1 -Because $result.Text
        $result.Text.Contains("This copy of Sweepr is managed by a package manager. Run: $Command") | Should -BeTrue -Because $result.Text
        Read-Log 'swap.log' | Should -BeExactly ''
        Read-Log 'userpath.txt' | Should -BeExactly ''
        Read-Log 'shortcut.log' | Should -BeExactly ''
        [System.IO.Directory]::Exists($script:Case.Default) | Should -BeFalse
        Get-Snapshot $root | Should -Be $before
    }
}

Describe 'Setup installer script: a program folder without lib' {
    BeforeEach {
        Initialize-Case
        $script:Broken = Join-Path $script:Case.Work 'broken'
        Copy-Program $script:Broken
    }

    It 'LC-1 ends with its own message when <Label> is missing and an update is unfinished' -ForEach @(
        @{ Label = 'lib'; Folder = 'lib' }
        @{ Label = 'lib\setup'; Folder = 'lib/setup' }
    ) {
        [System.IO.Directory]::Delete((Get-PathBelow $script:Broken $Folder), $true)
        Add-File $script:Broken '.sweepr-update/swap.txt' 'unfinished'
        $before = Get-Snapshot $script:Broken
        $result = Start-Shell ('-File "' + (Join-Path $script:Broken 'install.ps1') + '" -InstallDir "' + $script:Case.Target + '" -NoPrompt')
        $result.Code | Should -Be 1 -Because $result.Text
        $result.Text.Contains('An interrupted update must be finished first. Run sw once, then try again. Nothing was changed.') | Should -BeTrue -Because $result.Text
        $result.Text | Should -Not -Match 'CategoryInfo|FullyQualifiedErrorId|is not recognized'
        Get-Snapshot $script:Broken | Should -Be $before
        [System.IO.Directory]::Exists($script:Case.Target) | Should -BeFalse
    }

    It 'LC-1 says that lib is missing for <Command> when <Label>' -ForEach @(
        @{ Command = 'remove'; Label = 'no update is unfinished'; Folder = 'lib'; Journal = $false }
        @{ Command = 'remove'; Label = 'only lib\setup is gone'; Folder = 'lib/setup'; Journal = $false }
        @{ Command = 'remove'; Label = 'an update is unfinished'; Folder = 'lib'; Journal = $true }
        @{ Command = 'update'; Label = 'no update is unfinished'; Folder = 'lib'; Journal = $false }
        @{ Command = 'update'; Label = 'only lib\setup is gone'; Folder = 'lib/setup'; Journal = $false }
        @{ Command = 'update'; Label = 'an update is unfinished'; Folder = 'lib'; Journal = $true }
    ) {
        # Without lib\setup neither command has anything left that could remove or download.
        [System.IO.Directory]::Delete((Get-PathBelow $script:Broken $Folder), $true)
        $name = 'bin/' + $Command + '.ps1'
        [System.IO.File]::Copy((Get-PathBelow $script:RepoRoot $name), (Get-PathBelow $script:Broken $name), $true)
        if ($Journal) { Add-File $script:Broken '.sweepr-update/swap.txt' 'unfinished' }
        $before = Get-Snapshot $script:Broken
        $result = Start-Shell ('-File "' + (Get-PathBelow $script:Broken $name) + '"')
        $result.Code | Should -Be 1 -Because $result.Text
        if ($Journal) {
            $result.Text.Contains('An interrupted update must be finished first. Run sw once, then try again. Nothing was changed.') | Should -BeTrue -Because $result.Text
        }
        else { $result.Text | Should -Match 'Cannot use .+: the folder lib is missing\. Nothing was changed\.' }
        $result.Text | Should -Not -Match 'CategoryInfo|FullyQualifiedErrorId|is not recognized'
        $result.Errors.Trim() | Should -BeExactly ''
        Get-Snapshot $script:Broken | Should -Be $before
    }

    It 'LC-1 ends with a message when <Module> is missing for bin/update.ps1' -ForEach @(
        @{ Module = 'lib/setup/folder.ps1' }
        @{ Module = 'lib/setup/release.ps1' }
        @{ Module = 'lib/uninstall/inventory.ps1' }
        @{ Module = 'lib/core/common.ps1' }
        @{ Module = 'lib/core/base.ps1' }
    ) {
        [System.IO.File]::Delete((Get-PathBelow $script:Broken $Module))
        [System.IO.File]::Copy((Get-PathBelow $script:RepoRoot 'bin/update.ps1'), (Get-PathBelow $script:Broken 'bin/update.ps1'), $true)
        $before = Get-Snapshot $script:Broken
        # The preview keeps a script that goes on from reaching the network.
        $result = Start-Shell ('-File "' + (Get-PathBelow $script:Broken 'bin/update.ps1') + '"') @{ SWEEPR_DRY_RUN = '1' }
        $result.Code | Should -Be 1 -Because $result.Text
        $result.Text | Should -Match 'Cannot use .+\. Nothing was changed\.'
        $result.Text | Should -Not -Match 'CategoryInfo|FullyQualifiedErrorId'
        $result.Errors.Trim() | Should -BeExactly ''
        Get-Snapshot $script:Broken | Should -Be $before
    }

    It '[W] LC-1 sets up its clone in place when the script is reached by <Way>' -Skip:([System.Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) -ForEach @(
        @{ Way = 'a short name' }
        @{ Way = 'a junction' }
    ) {
        $clone = New-Program -Name 'a clone with a long name'
        $null = New-Folder (Join-Path $clone '.git')
        $other = Join-Path $script:Case.Work 'junction'
        if ($Way -eq 'a short name') {
            $files = New-Object -ComObject Scripting.FileSystemObject
            $other = $files.GetFolder($clone).ShortPath
            if ($other -eq $clone) {
                Set-ItResult -Skipped -Because 'this drive makes no short names'
                return
            }
        }
        else { $null = New-Item -ItemType Junction -Path $other -Target $clone -ErrorAction Stop }
        try {
            Assert-StandIns $clone
            $result = Start-Shell ('-File "' + (Join-Path $other 'install.ps1') + '" -InstallDir "' + $clone + '" -NoPrompt')
            $result.Code | Should -Be 0 -Because $result.Text
            $result.Text.Contains('is a Git clone') | Should -BeFalse -Because $result.Text
            Read-Log 'swap.log' | Should -BeExactly ''
        }
        finally {
            if ($Way -eq 'a junction') { [System.IO.Directory]::Delete($other) }
        }
    }

    It 'LC-1 says that lib is missing when no update is unfinished' {
        [System.IO.Directory]::Delete((Join-Path $script:Broken 'lib'), $true)
        $result = Start-Shell ('-File "' + (Join-Path $script:Broken 'install.ps1') + '" -InstallDir "' + $script:Case.Target + '" -NoPrompt')
        $result.Code | Should -Be 1 -Because $result.Text
        $result.Text | Should -Match 'Cannot use .+: the folder lib is missing\. Nothing was changed\.'
        $result.Text | Should -Not -Match 'CategoryInfo|FullyQualifiedErrorId|is not recognized'
        [System.IO.Directory]::Exists($script:Case.Target) | Should -BeFalse
    }
}
