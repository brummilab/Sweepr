# Sweepr - tests for the part of sweepr.ps1 that belongs to updates: the hold on lib\core\base.ps1 while a
# command runs (LB-12) and the check for an interrupted update at every start (LB-13).
#
# The rule numbers in the test names (LB-) number the rules of the setup. The other router files are
# SwRouterLoad, SwRouterArgs, SwRouterCommand, SwRouterMain, SwRouterScreens and SwRouterProcess.
#
# Method: every run is a child PowerShell (the one that runs the tests) on a fake installation in
# $TestDrive: a copy of sweepr.ps1, VERSION and lib, stand-in command scripts in bin and, where needed, a
# stand-in <root>\.sweepr-update\recover.ps1. The stand-ins report whether lib\core\base.ps1 is held: it
# cannot be opened without sharing then. USERPROFILE and SWEEPR_DATA_DIR of the child point into
# $TestDrive, the output is redirected and there is no network. Only the last block swaps versions: a
# real swap between two folders in $TestDrive, in a child that kills itself.
#
# Platform notes:
#   - Linux lets a folder with an open file be renamed; the test for that is marked [W].

BeforeDiscovery {
    $script:IsWindowsHost = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
    $script:IsDesktop = ($PSVersionTable['PSEdition'] -ne 'Core')
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Utf8 = New-Object System.Text.UTF8Encoding($false)
    $script:Pwsh = (Get-Process -Id $PID).Path
    $script:MsgUndone = 'An interrupted update was undone. Sweepr 1.0.0 is active.'
    $script:MsgRunAgain = 'An interrupted update was undone. Run the command again.'

    function script:Join-Parts { return [System.IO.Path]::Combine([string[]]$args) }
    function script:Write-Text([string]$Path, [string]$Text) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Text, $script:Utf8)
    }
    function script:ConvertTo-TestLiteral([string]$Value) { "'" + $Value.Replace("'", "''") + "'" }

    # Appends one line to the log of the run; says whether base.ps1 is held at that moment.
    $script:ProbeText = @'
function Get-SwTestHold([string]$Root) {
    $base = [System.IO.Path]::Combine($Root, 'lib', 'core', 'base.ps1')
    if (-not [System.IO.File]::Exists($base)) { return 'MISSING' }
    try { $stream = [System.IO.File]::Open($base, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None) }
    catch { return 'HELD' }
    $stream.Dispose()
    return 'FREE'
}
'@

    function script:New-FakeInstall {
        param([string]$Name = ([guid]::NewGuid().ToString('N').Substring(0, 10)), [switch]$NoList)
        $root = Join-Parts ([string]$TestDrive) $Name
        [void][System.IO.Directory]::CreateDirectory($root)
        Copy-Item -LiteralPath (Join-Parts $script:RepoRoot 'sweepr.ps1') -Destination $root
        Copy-Item -LiteralPath (Join-Parts $script:RepoRoot 'lib') -Destination $root -Recurse
        Write-Text (Join-Parts $root 'VERSION') "1.0.0`r`n"
        if (-not $NoList) { Write-Text (Join-Parts $root 'sweepr-files.txt') (('0' * 64) + "  sweepr.ps1`n") }

        $command = $script:ProbeText + @'

$root = [System.IO.Path]::GetDirectoryName($PSScriptRoot)
'BASE=' + (Get-SwTestHold $root)
if ((Get-SwTestHold $root) -ne 'MISSING') {
    try { $stream = [System.IO.File]::Open([System.IO.Path]::Combine($root, 'lib', 'core', 'base.ps1'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read); $stream.Dispose(); 'READ=OK' }
    catch { 'READ=REFUSED' }
}
'RAN'
if ($env:SW_TEST_THROW) { throw 'boom' }
'@
        Write-Text (Join-Parts $root 'bin' 'clean.ps1') ("[CmdletBinding()]`nparam([Alias('h')][switch]`$ShowHelp)`n" + $command)
        foreach ($name in 'update', 'remove') {
            Write-Text (Join-Parts $root 'bin' "$name.ps1") ("[CmdletBinding()]`nparam([Alias('d')][switch]`$DebugMode, [Alias('h')][switch]`$ShowHelp)`n" + $command)
        }
        Write-Text (Join-Parts $root 'bin' 'status.ps1') "[CmdletBinding()]`nparam([switch]`$Json, [Alias('h')][switch]`$ShowHelp)`n'{`"status`":1}'`n"
        return $root
    }
    # version.ps1 is the first module the router loads: it reports the hold at that moment.
    function script:Add-ModuleProbe([string]$Root) {
        $file = Join-Parts $Root 'lib' 'core' 'version.ps1'
        $probe = $script:ProbeText + "`nif (`$env:SW_TEST_LOG) { [System.IO.File]::AppendAllText(`$env:SW_TEST_LOG, 'module base=' + (Get-SwTestHold " + (ConvertTo-TestLiteral $Root) + ") + `"``n`") }`n"
        Write-Text $file ($probe + [System.IO.File]::ReadAllText($file))
    }
    function script:Add-Journal([string]$Root, [string]$Name = 'swap.txt', [string[]]$Units = @('replace lib', 'commit sweepr.ps1')) {
        Write-Text (Join-Parts $Root '.sweepr-update' $Name) ((@('sweepr-swap 1', 'from 1.0.0', 'to 2.0.0', 'root existing') + $Units -join "`n") + "`n")
    }
    function script:Add-RecoverStandIn([string]$Root, [int]$Code = 0) {
        Write-Text (Join-Parts $Root '.sweepr-update' 'recover.ps1') ("param([string]`$SetupRoot)`n" + $script:ProbeText +
            "`n[System.IO.File]::AppendAllText(`$env:SW_TEST_LOG, 'recover root=' + `$SetupRoot + ' base=' + (Get-SwTestHold `$SetupRoot) + `"``n`")`nexit $Code`n")
    }

    function script:Invoke-Child {
        param([string]$Arguments, [hashtable]$Environment = @{})
        $homeFolder = Join-Parts ([string]$TestDrive) 'home'
        [void][System.IO.Directory]::CreateDirectory($homeFolder)
        $script:Log = Join-Parts ([string]$TestDrive) ('log-' + [guid]::NewGuid().ToString('N'))
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:Pwsh
        $psi.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass $Arguments"
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardInput = $true
        $psi.WorkingDirectory = [string]$TestDrive
        foreach ($name in 'SWEEPR_DRY_RUN', 'SWEEPR_DEBUG', '_SWEEPR_OPLOG_RUN_COMMAND', '_SWEEPR_OPLOG_RUN_ID', 'SW_TEST_THROW') {
            if ($psi.EnvironmentVariables.ContainsKey($name)) { $psi.EnvironmentVariables.Remove($name) }
        }
        $psi.EnvironmentVariables['USERPROFILE'] = $homeFolder
        $psi.EnvironmentVariables['HOME'] = $homeFolder
        $psi.EnvironmentVariables['SWEEPR_DATA_DIR'] = (Join-Parts $homeFolder 'data')
        $psi.EnvironmentVariables['SWEEPR_NO_OPLOG'] = '1'
        $psi.EnvironmentVariables['SW_TEST_LOG'] = $script:Log
        foreach ($name in $Environment.Keys) { $psi.EnvironmentVariables[$name] = [string]$Environment[$name] }
        $process = [System.Diagnostics.Process]::Start($psi)
        $process.StandardInput.Close()
        $out = $process.StandardOutput.ReadToEndAsync()
        $err = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(120000)) { $process.Kill(); throw 'child PowerShell timed out' }
        if (-not [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($out, $err), 30000)) { throw 'the output of the child process did not end' }
        $strip = { param($Text) [regex]::Replace([regex]::Replace($Text, '(?s)<Obj S="progress".*?</Obj>', ''), '\x1b\[[0-9;]*m', '') }
        $log = @()
        if ([System.IO.File]::Exists($script:Log)) { $log = @([System.IO.File]::ReadAllLines($script:Log)) }
        return [pscustomobject]@{ ExitCode = $process.ExitCode; Out = (& $strip $out.Result); Err = (& $strip $err.Result); Log = $log }
    }
    # The router the way sw.cmd starts it.
    function script:Invoke-Router {
        param([string]$Root, [string]$Words, [hashtable]$Environment = @{})
        return Invoke-Child -Arguments ('-File "' + (Join-Parts $Root 'sweepr.ps1') + '" ' + $Words) -Environment $Environment
    }
    function script:Invoke-Script([string]$Text) {
        return Invoke-Child -Arguments ('-EncodedCommand ' + [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($Text)))
    }
}

Describe 'The hold on lib\core\base.ps1 while a command runs (LB-12)' {
    It 'Holds it in an installation with a file list and still shares it for reading (LB-12)' {
        $run = Invoke-Router (New-FakeInstall) 'clean'
        $run.ExitCode | Should -Be 0
        $run.Out | Should -Match 'BASE=HELD'
        $run.Out | Should -Match 'READ=OK'
    }

    It 'Holds it before the first module is loaded (LB-12) for <Words>' -ForEach @(
        @{ Words = '--version' }
        @{ Words = 'clean' }
    ) {
        $root = New-FakeInstall
        Add-ModuleProbe $root
        $run = Invoke-Router $root $Words
        $run.ExitCode | Should -Be 0
        $run.Log | Should -Contain 'module base=HELD'
    }

    It 'Does not hold it for <Words> (LB-12)' -ForEach @(
        @{ Words = 'update' }
        @{ Words = 'remove' }
        @{ Words = '--debug update' }
        @{ Words = 'UPDATE' }
    ) {
        $run = Invoke-Router (New-FakeInstall) $Words
        $run.ExitCode | Should -Be 0
        $run.Out | Should -Match 'BASE=FREE'
    }

    It 'Does not hold it in a folder without a file list, so git pull works there (LB-12)' {
        $run = Invoke-Router (New-FakeInstall -NoList) 'clean'
        $run.ExitCode | Should -Be 0
        $run.Out | Should -Match 'BASE=FREE'
    }

    It 'Closes it at the end <Label> (LB-12)' -ForEach @(
        @{ Label = 'of a command'; Words = 'clean'; Fail = $false }
        @{ Label = 'after a command failed'; Words = 'clean'; Fail = $true }
        @{ Label = 'of --version'; Words = '--version'; Fail = $false }
    ) {
        $root = New-FakeInstall
        $throw = ''
        if ($Fail) { $throw = "`$env:SW_TEST_THROW = '1'`n" }
        $run = Invoke-Script ($script:ProbeText + "`n" + $throw + "& " + (ConvertTo-TestLiteral (Join-Parts $root 'sweepr.ps1')) + " $Words`n" +
            "'AFTER=' + (Get-SwTestHold " + (ConvertTo-TestLiteral $root) + ")")
        $run.Out | Should -Match 'AFTER=FREE'
        if ($Words -eq 'clean') { $run.Out | Should -Match 'BASE=HELD' }
    }

    It 'Tries again when the file is taken for a moment, then holds it (LB-12)' {
        $root = New-FakeInstall
        $router = ConvertTo-TestLiteral (Join-Parts $root 'sweepr.ps1')
        $base = ConvertTo-TestLiteral (Join-Parts $root 'lib' 'core' 'base.ps1')
        # The file is released at the second wait of 100 ms; a timer does the same for other ways to wait.
        $run = Invoke-Script @"
`$global:SwTestHeld = [System.IO.File]::Open($base, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
`$global:SwTestWaits = 0
function global:Start-Sleep {
    param([int]`$Milliseconds, [double]`$Seconds)
    if (`$Milliseconds -eq 100) { `$global:SwTestWaits++; if (`$global:SwTestWaits -eq 2) { `$global:SwTestHeld.Dispose() } }
    else { Microsoft.PowerShell.Utility\Start-Sleep @PSBoundParameters }
}
`$shell = [powershell]::Create()
[void]`$shell.AddScript('param(`$Open) Start-Sleep -Milliseconds 150; `$Open.Dispose()').AddArgument(`$global:SwTestHeld)
`$null = `$shell.BeginInvoke()
& $router clean
"@
        $run.Out | Should -Match 'BASE=HELD'
        $run.Out | Should -Match 'RAN'
    }

    It 'Does not wait for a missing base.ps1 (LB-12)' {
        $root = New-FakeInstall
        [System.IO.File]::Delete((Join-Parts $root 'lib' 'core' 'base.ps1'))
        $run = Invoke-Script @"
`$global:SwTestWaits = 0
function global:Start-Sleep { param([int]`$Milliseconds, [double]`$Seconds) if (`$Milliseconds -eq 100) { `$global:SwTestWaits++ } else { Microsoft.PowerShell.Utility\Start-Sleep @PSBoundParameters } }
& $(ConvertTo-TestLiteral (Join-Parts $root 'sweepr.ps1')) --version
'WAITS=' + `$global:SwTestWaits
"@
        $run.Out | Should -Match 'WAITS=0'
    }

    It '[W] Keeps lib from being renamed while a command runs, and only then (LB-12)' -Skip:(-not $script:IsWindowsHost) {
        $root = New-FakeInstall
        Write-Text (Join-Parts $root 'bin' 'clean.ps1') @'
[CmdletBinding()]
param([Alias('h')][switch]$ShowHelp)
$root = [System.IO.Path]::GetDirectoryName($PSScriptRoot)
try { [System.IO.Directory]::Move([System.IO.Path]::Combine($root, 'lib'), [System.IO.Path]::Combine($root, 'lib2')); 'DURING=renamed' }
catch { 'DURING=refused' }
'@
        $literal = ConvertTo-TestLiteral $root
        $run = Invoke-Script ("& " + (ConvertTo-TestLiteral (Join-Parts $root 'sweepr.ps1')) + " clean`n" +
            "[System.IO.Directory]::Move([System.IO.Path]::Combine($literal, 'lib'), [System.IO.Path]::Combine($literal, 'lib2'))`n'AFTER=renamed'")
        $run.Out | Should -Match 'DURING=refused'
        $run.Out | Should -Match 'AFTER=renamed'
    }
}

Describe 'The check for an interrupted update at every start (LB-13)' {
    It 'Runs recover.ps1 with -SetupRoot before any module for <Words>' -ForEach @(
        @{ Words = '--version' }
        @{ Words = '--help' }
        @{ Words = 'clean' }
        @{ Words = 'update' }
        @{ Words = 'remove' }
        @{ Words = 'frobnicate' }
    ) {
        $root = New-FakeInstall
        Add-ModuleProbe $root
        Add-Journal $root
        Add-RecoverStandIn $root 0
        $run = Invoke-Router $root $Words
        $run.Log.Count | Should -BeGreaterThan 1 -Because ($run.Out + $run.Err)
        $run.Log[0] | Should -BeLike "recover root=$root base=*"
        $run.Log[1] | Should -BeLike 'module *'
        @($run.Log | Where-Object { $_ -like 'recover *' }).Count | Should -Be 1
    }

    It 'Runs it for the journal <File>' -ForEach @(
        @{ File = 'swap.txt' }
        @{ File = 'undo.txt' }
        @{ File = 'cleanup.txt' }
    ) {
        $root = New-FakeInstall
        Add-Journal $root $File
        Add-RecoverStandIn $root 0
        $run = Invoke-Router $root 'clean'
        @($run.Log | Where-Object { $_ -like 'recover *' }).Count | Should -Be 1
        $run.ExitCode | Should -Be 0
        $run.Out | Should -Match 'RAN'
    }

    It 'Closes base.ps1 for the recovery and holds it again afterwards (LB-12)' {
        $root = New-FakeInstall
        Add-Journal $root
        Add-RecoverStandIn $root 0
        $run = Invoke-Router $root 'clean'
        $run.Log[0] | Should -BeLike '* base=FREE'
        $run.Out | Should -Match 'BASE=HELD'
    }

    It 'Ends with 1 and starts nothing when the recovery ends with <Code>' -ForEach @(
        @{ Code = 1 }
        @{ Code = 5 }
    ) {
        $root = New-FakeInstall
        Add-ModuleProbe $root
        Add-Journal $root
        Add-RecoverStandIn $root $Code
        $run = Invoke-Router $root 'clean'
        $run.ExitCode | Should -Be 1
        $run.Out | Should -Not -Match 'RAN'
        @($run.Log | Where-Object { $_ -like 'module *' }) | Should -BeNullOrEmpty
    }

    It 'Runs nothing and creates nothing without a journal' {
        $root = New-FakeInstall
        foreach ($name in 'swap.tmp', 'new/sweepr.ps1') { Write-Text (Join-Parts $root '.sweepr-update' $name) 'x' }
        Add-RecoverStandIn $root 1
        $before = @([System.IO.Directory]::GetFileSystemEntries($root, '*', [System.IO.SearchOption]::AllDirectories) | Sort-Object)
        $run = Invoke-Router $root 'clean'
        $run.ExitCode | Should -Be 0
        @($run.Log | Where-Object { $_ -like 'recover *' }) | Should -BeNullOrEmpty
        @([System.IO.Directory]::GetFileSystemEntries($root, '*', [System.IO.SearchOption]::AllDirectories) | Sort-Object) | Should -Be $before
        $plain = New-FakeInstall
        (Invoke-Router $plain 'clean').ExitCode | Should -Be 0
        [System.IO.Directory]::Exists((Join-Parts $plain '.sweepr-update')) | Should -BeFalse
    }

    It 'Goes on when recover.ps1 is missing and only tidying is left (LB-13)' {
        $root = New-FakeInstall
        Add-Journal $root 'cleanup.txt'
        $run = Invoke-Router $root 'clean'
        $run.ExitCode | Should -Be 0
        $run.Out | Should -Match 'RAN'
    }

    # The real recovery as the update leaves it, with one thing changed: a move of a file of your own
    # behaves as one of a held file does. It waits for the time it is given, reports it and fails.
    It 'Starts without waiting while rests of the last update are held (LB-8, LB-13)' {
        $root = New-FakeInstall
        Add-Journal $root 'cleanup.txt'
        $old = Join-Parts $root '.sweepr-update' 'old'
        Write-Text (Join-Parts $old 'mein.txt') 'mine'
        Write-Text (Join-Parts $old 'meins.txt') 'mine too'
        $held = @'
$script:SwTestMove = (Get-Command -Name Move-SwSetupEntry -CommandType Function).ScriptBlock
function Move-SwSetupEntry {
    param([string]$Source, [string]$Destination, [double]$Seconds)
    $name = [System.IO.Path]::GetFileName($Source)
    if ($name -like 'mein*') {
        [System.IO.File]::AppendAllText($env:SW_TEST_LOG, 'move ' + $name + ' seconds=' + $Seconds + "`n")
        Start-Sleep -Milliseconds ([int]($Seconds * 1000))
        throw (New-Object System.IO.IOException('the file is in use'))
    }
    & $script:SwTestMove -Source $Source -Destination $Destination -Seconds $Seconds
}

'@
        $recovery = [System.IO.File]::ReadAllText((Join-Parts $script:RepoRoot 'lib' 'setup' 'recovery.ps1'))
        $tokens = $null
        $errors = $null
        # Ahead of the last statement, the one that runs the recovery when the file is started.
        $at = [System.Management.Automation.Language.Parser]::ParseInput($recovery, [ref]$tokens, [ref]$errors).EndBlock.Statements[-1].Extent.StartOffset
        Write-Text (Join-Parts $root '.sweepr-update' 'recover.ps1') ($recovery.Substring(0, $at) + $held + $recovery.Substring($at))

        $run = Invoke-Router $root 'clean'
        $run.ExitCode | Should -Be 0 -Because ($run.Out + $run.Err)
        $run.Out | Should -Match 'RAN'
        @($run.Log | Where-Object { $_ -like 'move *' } | Sort-Object) | Should -Be @('move mein.txt seconds=0', 'move meins.txt seconds=0')
        [System.IO.File]::Exists((Join-Parts $root '.sweepr-update' 'cleanup.txt')) | Should -BeTrue
        [System.IO.File]::ReadAllText((Join-Parts $old 'mein.txt')) | Should -BeExactly 'mine'
        [System.IO.File]::ReadAllText((Join-Parts $old 'meins.txt')) | Should -BeExactly 'mine too'
        @([System.IO.Directory]::GetDirectories($root, 'kept-*')) | Should -BeNullOrEmpty
    }

    It 'Refuses when recover.ps1 is missing and <File> is there (LB-13)' -ForEach @(
        @{ File = 'swap.txt' }
        @{ File = 'undo.txt' }
    ) {
        $root = New-FakeInstall
        Add-Journal $root $File
        $run = Invoke-Router $root 'clean'
        $run.ExitCode | Should -Be 1
        $run.Out | Should -Not -Match 'RAN'
        ($run.Out + $run.Err) | Should -Match 'Sweepr cannot repair an interrupted update in '
    }

    It 'Does not check when the file is loaded by dot-sourcing (LB-13)' {
        $root = New-FakeInstall
        Add-Journal $root
        Add-RecoverStandIn $root 1
        $run = Invoke-Script (". " + (ConvertTo-TestLiteral (Join-Parts $root 'sweepr.ps1')) + "`n'LOADED'")
        $run.Out | Should -Match 'LOADED'
        @($run.Log | Where-Object { $_ -like 'recover *' }) | Should -BeNullOrEmpty
    }

    It '[W] Does not start a recover.ps1 that a folder pattern would find instead (LB-13)' -Skip:(-not $script:IsDesktop) {
        $root = New-FakeInstall -Name 'd[1]'
        Add-Journal $root
        Add-RecoverStandIn $root 0
        $other = Join-Parts ([string]$TestDrive) 'd1'
        Add-Journal $other
        Add-RecoverStandIn $other 0
        $run = Invoke-Router $root 'clean'
        $run.ExitCode | Should -Be 1
        $run.Out | Should -Not -Match 'RAN'
        @($run.Log | Where-Object { $_ -like 'recover *' }) | Should -BeNullOrEmpty
    }
}

Describe 'A start after a real interruption (LB-13)' {
    BeforeAll {
        $script:Recovery = Join-Parts $script:RepoRoot 'lib' 'setup' 'recovery.ps1'
        # Stopped between the two renames of lib: lib is missing, sweepr.ps1 is still the old one.
        function script:New-Interrupted {
            $root = New-FakeInstall
            $work = Join-Parts $root '.sweepr-update'
            [void][System.IO.Directory]::CreateDirectory((Join-Parts $work 'old'))
            Copy-Item -LiteralPath (Join-Parts $root 'lib') -Destination (Join-Parts $work 'new' 'lib') -Recurse
            [System.IO.Directory]::Move((Join-Parts $root 'lib'), (Join-Parts $work 'old' 'lib'))
            foreach ($folder in 'new', 'copy') { Write-Text (Join-Parts $work $folder 'sweepr.ps1') ([System.IO.File]::ReadAllText((Join-Parts $root 'sweepr.ps1'))) }
            Add-Journal $root
            if ([System.IO.File]::Exists($script:Recovery)) { Copy-Item -LiteralPath $script:Recovery -Destination (Join-Parts $work 'recover.ps1') }
            return $root
        }
    }

    It 'Reports the undone update, then runs the command and ends with 0' {
        $root = New-Interrupted
        $run = Invoke-Router $root '--version'
        $run.ExitCode | Should -Be 0 -Because ($run.Out + $run.Err)
        $run.Err | Should -Match ([regex]::Escape($script:MsgUndone))
        $run.Out | Should -Match 'Sweepr version 1\.0\.0'
        [System.IO.Directory]::Exists((Join-Parts $root 'lib' 'core')) | Should -BeTrue
        [System.IO.File]::Exists((Join-Parts $root '.sweepr-update' 'swap.txt')) | Should -BeFalse
    }

    It 'Keeps standard output clean for --json' {
        $run = Invoke-Router (New-Interrupted) 'status --json'
        $run.ExitCode | Should -Be 0 -Because ($run.Out + $run.Err)
        $run.Out.Trim() | Should -BeExactly '{"status":1}'
        $run.Err | Should -Match ([regex]::Escape($script:MsgUndone))
    }

    It 'Asks to run again and ends with 1 when the router itself was new, and runs normally the next time' {
        $root = New-FakeInstall
        $work = Join-Parts $root '.sweepr-update'
        $previous = [System.IO.File]::ReadAllText((Join-Parts $root 'sweepr.ps1')) + "`n# previous`n"
        Write-Text (Join-Parts $work 'copy' 'sweepr.ps1') $previous
        [void][System.IO.Directory]::CreateDirectory((Join-Parts $work 'old'))
        Copy-Item -LiteralPath (Join-Parts $root 'lib') -Destination (Join-Parts $work 'old' 'lib') -Recurse
        Add-Journal $root 'undo.txt'
        if ([System.IO.File]::Exists($script:Recovery)) { Copy-Item -LiteralPath $script:Recovery -Destination (Join-Parts $work 'recover.ps1') }
        $first = Invoke-Router $root 'clean'
        $first.ExitCode | Should -Be 1
        $first.Out | Should -Not -Match 'RAN'
        $first.Err | Should -Match ([regex]::Escape($script:MsgRunAgain))
        [System.IO.File]::ReadAllText((Join-Parts $root 'sweepr.ps1')) | Should -BeExactly $previous
        $second = Invoke-Router $root 'clean'
        $second.ExitCode | Should -Be 0 -Because ($second.Out + $second.Err)
        $second.Out | Should -Match 'RAN'
    }
}

Describe 'A process that is ended in the middle of a swap (LB-10, LB-13)' {
    BeforeAll {
        $script:SwapFile = Join-Parts $script:RepoRoot 'lib' 'setup' 'swap.ps1'

        function script:Get-FileHashText([string]$Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
        # The program files of a folder as "path=hash": everything but the work folder, the kept folders,
        # the file list and the file of your own.
        function script:Get-ProgramFiles([string]$Root) {
            return @([System.IO.Directory]::GetFiles($Root, '*', [System.IO.SearchOption]::AllDirectories) | ForEach-Object {
                    $name = $_.Substring($Root.Length + 1).Replace('\', '/')
                    if ($name -notmatch '^(\.sweepr-update|kept-[^/]+)/' -and $name -ne 'sweepr-files.txt' -and $name -ne 'bin/mein.ps1') { $name + '=' + (Get-FileHashText $_) }
                } | Sort-Object)
        }
        # One version as a folder: the real router and modules, stand-ins for the rest.
        function script:New-VersionFolder([string]$Tag, [string]$Number, [string]$Extra) {
            $folder = Join-Parts ([string]$TestDrive) ([guid]::NewGuid().ToString('N').Substring(0, 10))
            [void][System.IO.Directory]::CreateDirectory($folder)
            Copy-Item -LiteralPath (Join-Parts $script:RepoRoot 'lib') -Destination $folder -Recurse
            $router = [System.IO.File]::ReadAllText((Join-Parts $script:RepoRoot 'sweepr.ps1'))
            Write-Text (Join-Parts $folder 'sweepr.ps1') ($router + "`n# $Tag`n")
            [System.IO.File]::AppendAllText((Join-Parts $folder 'lib' 'core' 'version.ps1'), "`n# $Tag`n")
            Write-Text (Join-Parts $folder 'VERSION') "$Number`r`n"
            Write-Text (Join-Parts $folder 'install.ps1') "# $Tag"
            Write-Text (Join-Parts $folder 'bin' 'clean.ps1') "# $Tag"
            Write-Text (Join-Parts $folder $Extra) $Tag
            return $folder
        }
        # An installation of the old version with a file of your own, as it is before the update.
        function script:New-InstalledOld {
            $root = New-VersionFolder 'one' '1.0.0' 'NOTICE.md'
            Write-Text (Join-Parts $root 'sw.cmd') 'old launcher'
            Write-Text (Join-Parts $root 'sweepr.cmd') 'old launcher'
            $lines = @(Get-ProgramFiles $root | ForEach-Object { $_.Split('=')[1] + '  ' + $_.Split('=')[0] })
            Write-Text (Join-Parts $root 'sweepr-files.txt') (($lines -join "`n") + "`n")
            Write-Text (Join-Parts $root 'bin' 'mein.ps1') 'mine'
            return $root
        }
        # The swap in its own process, which kills itself after the given rename or replacement.
        function script:Invoke-KilledSwap([string]$Source, [string]$Root, [int]$After) {
            $text = @'
. SWAPFILE
$script:SwSetupRetrySeconds = 1
$script:Left = AFTER
function Get-SwSetupKnownFolder { param([string]$Name) return [System.IO.Path]::Combine(MACHINE, $Name) }
$script:InnerMove = (Get-Command -Name Move-SwSetupEntry -CommandType Function).ScriptBlock
$script:InnerOver = (Get-Command -Name Move-SwSetupFileOver -CommandType Function).ScriptBlock
function Step-Test {
    $script:Left--
    if ($script:Left -eq 0) { [System.Diagnostics.Process]::GetCurrentProcess().Kill(); Start-Sleep -Seconds 60 }
}
function Move-SwSetupEntry { param($Source, $Destination, $Seconds) & $script:InnerMove -Source $Source -Destination $Destination -Seconds $Seconds; Step-Test }
function Move-SwSetupFileOver { param($Source, $Destination, $Seconds) & $script:InnerOver -Source $Source -Destination $Destination -Seconds $Seconds; Step-Test }
$result = Invoke-SwSetupSwap -Source SOURCE -Root TARGET -Tools @() -Kind 'Installed' -Version '1.0.0'
[Console]::Out.Write('RESULT=' + $result.Success + ' ' + $result.Message)
'@
            $machine = Join-Parts ([string]$TestDrive) 'machine'
            $text = $text.Replace('SWAPFILE', (ConvertTo-TestLiteral $script:SwapFile)).Replace('AFTER', [string]$After).Replace('MACHINE', (ConvertTo-TestLiteral $machine))
            $text = $text.Replace('SOURCE', (ConvertTo-TestLiteral $Source)).Replace('TARGET', (ConvertTo-TestLiteral $Root))
            return Invoke-Script $text
        }
    }

    It 'Runs exactly one complete version after it was killed at any point (LB-10, LB-13)' {
        $source = New-VersionFolder 'two' '2.0.0' 'LICENSE'
        $versions = @{ '1.0.0' = @(Get-ProgramFiles (New-InstalledOld)) }
        $seen = @{}
        $failures = New-Object System.Collections.Generic.List[string]
        $finished = $null
        for ($after = 1; $after -le 60; $after++) {
            $root = New-InstalledOld
            $swap = Invoke-KilledSwap $source $root $after
            if ($swap.Out -match 'RESULT=') { $finished = $swap; break }

            $run = Invoke-Router $root '--version'
            # After the new router was in place, the first start only takes the update back.
            if ($run.ExitCode -eq 1 -and $run.Err -match [regex]::Escape($script:MsgRunAgain)) { $run = Invoke-Router $root '--version' }
            if ($run.ExitCode -ne 0 -or $run.Out -notmatch 'Sweepr version (\d\.\d\.\d)') {
                $failures.Add("killed after ${after}: sw --version ends with $($run.ExitCode): $($run.Err)")
                continue
            }
            $version = $Matches[1]
            $seen[$version] = $true
            $expected = $versions[$version]
            if ($version -eq '2.0.0') {
                # The launchers are written by the update; the list of the new version says what they hold.
                $expected = @(@(Get-ProgramFiles $source) + @([System.IO.File]::ReadAllLines((Join-Parts $root 'sweepr-files.txt')) |
                            Where-Object { $_ -match '  (sw|sweepr)\.cmd$' } | ForEach-Object { $_.Substring(66) + '=' + $_.Substring(0, 64) }) | Sort-Object)
            }
            $actual = @(Get-ProgramFiles $root)
            if (($actual -join '|') -cne ($expected -join '|')) { $failures.Add("killed after ${after}: version $version is not complete: $($actual -join ' ')") }
            $listed = @([System.IO.File]::ReadAllLines((Join-Parts $root 'sweepr-files.txt')) | ForEach-Object { $_.Substring(66) + '=' + $_.Substring(0, 64) } | Sort-Object)
            if (($listed -join '|') -cne ($actual -join '|')) { $failures.Add("killed after ${after}: the file list does not fit version $version") }
            if ([System.IO.File]::ReadAllText((Join-Parts $root 'bin' 'mein.ps1')) -cne 'mine') { $failures.Add("killed after ${after}: your file changed") }
            if ([System.IO.Directory]::Exists((Join-Parts $root '.sweepr-update'))) { $failures.Add("killed after ${after}: the work folder is still there") }
        }
        $failures.ToArray() -join "`n" | Should -BeNullOrEmpty
        # The run that nobody killed ends the series, and both outcomes were met on the way.
        $finished.Out | Should -Match 'RESULT=True'
        $after | Should -BeGreaterThan 8
        @($seen.Keys | Sort-Object) | Should -Be @('1.0.0', '2.0.0')
    }
}
