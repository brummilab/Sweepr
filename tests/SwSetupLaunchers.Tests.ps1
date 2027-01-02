# Sweepr - tests for the starters sw.cmd and sweepr.cmd: their content and, on Windows, what cmd does with them.
#
# The starters come from install.ps1 setting up a Git clone below TestDrive. Loading install.ps1 is guarded as in the
# other installer tests. On Windows the starters run the real Windows PowerShell of the system folder; the script
# they start is replaced by one that only writes down its words.

BeforeDiscovery {
    $script:OnWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Installer = [System.IO.Path]::Combine($script:RepoRoot, 'install.ps1')
    $script:LibFolder = [System.IO.Path]::Combine($script:RepoRoot, 'lib')
    $script:OnWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
    $script:Variables = @('SWEEPR_DRY_RUN', 'SWEEPR_COMPONENTS', 'SWEEPR_DATA_DIR', 'SWEEPR_NO_OPLOG')
    $script:NewInstaller = $false
    if ([System.IO.File]::Exists($script:Installer)) {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Installer, [ref]$tokens, [ref]$errors)
        $main = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-SwSetupMain' }, $true)
        $script:NewInstaller = @($errors).Count -eq 0 -and @($main).Count -eq 1
    }

    function script:Get-PathBelow([string]$Root, [string]$Relative) {
        return [System.IO.Path]::Combine([string[]](@($Root) + $Relative.Split('/')))
    }
    function script:Add-File([string]$Root, [string]$Relative, [string]$Text = 'content') {
        $path = Get-PathBelow $Root $Relative
        $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($path))
        [System.IO.File]::WriteAllText($path, $Text)
    }

    function script:New-Clone([string]$Root) {
        $null = [System.IO.Directory]::CreateDirectory((Join-Path $Root '.git'))
        [System.IO.File]::Copy($script:Installer, (Join-Path $Root 'install.ps1'), $true)
        foreach ($file in [System.IO.Directory]::GetFiles($script:LibFolder, '*.ps1', [System.IO.SearchOption]::AllDirectories)) {
            $to = Join-Path $Root ('lib' + $file.Substring($script:LibFolder.Length))
            $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($to))
            [System.IO.File]::Copy($file, $to, $true)
        }
        Add-File $Root 'VERSION' '0.2.0'
        Add-File $Root 'sweepr.ps1' '# router'
        Add-File $Root 'bin/analyze.exe' 'program'
        return $Root
    }

    # Sets up a clone in place and returns its folder.
    function script:Install-Starters([string]$Name = 'clone') {
        $work = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $root = [System.IO.Path]::GetFullPath((New-Clone (Join-Path $work $Name)))
        $work = Split-Path -Parent $root
        $script:System = Join-Path $work 'System32'
        if ($script:OnWindows) { $script:System = [System.Environment]::SystemDirectory }
        $script:Known = @{
            Profile = (Join-Path $work 'u'); LocalAppData = (Join-Path $work 'l'); RoamingAppData = (Join-Path $work 'r')
            Desktop = (Join-Path $work 'd'); Documents = (Join-Path $work 'doc'); StartMenuPrograms = (Join-Path $work 'menu')
            System = $script:System; Windows = (Join-Path $work 'windows'); ProgramFiles = (Join-Path $work 'pf')
            ProgramFilesX86 = (Join-Path $work 'pf86'); ProgramData = (Join-Path $work 'pd')
        }

        $saved = @{}
        foreach ($variable in $script:Variables) {
            $saved[$variable] = [System.Environment]::GetEnvironmentVariable($variable)
            [System.Environment]::SetEnvironmentVariable($variable, $null)
        }
        try {
            [System.Environment]::SetEnvironmentVariable('SWEEPR_NO_OPLOG', '1')
            # The shared modules load once per scope; every case needs their functions again.
            $script:SWEEPR_BASE_LOADED = $false
            $script:SWEEPR_LOG_LOADED = $false
            $script:SWEEPR_FILEOPS_LOADED = $false
            . (Join-Path $root 'install.ps1')
            foreach ($module in 'lib/setup/integration.ps1', 'lib/core/tui_binaries.ps1', 'lib/core/log.ps1') {
                if ($module -like '*integration*' -and (Get-Command Add-SwSetupPathEntry -ErrorAction SilentlyContinue)) { continue }
                if ($module -like '*tui*' -and (Get-Command Resolve-SwTuiBinary -ErrorAction SilentlyContinue)) { continue }
                if ($module -like '*log*' -and (Get-Command Write-SwOperation -ErrorAction SilentlyContinue)) { continue }
                . (Get-PathBelow $root $module)
            }
            Mock Get-SwSetupKnownFolder { $script:Known[[string]$Name] }
            Mock Get-SwUninstallSessionType { 'Normal' }
            Mock Resolve-SwSetupTarget { [pscustomobject]@{ Path = [System.IO.Path]::GetFullPath([string]$Path).TrimEnd('\', '/'); Problem = $null } }
            Mock Get-SwSetupUserPath { [pscustomobject]@{ Value = ''; Kind = 'ExpandString' } }
            Mock Set-SwSetupUserPath { }
            Mock Send-SwSetupEnvironmentChange { }
            Mock Get-SwSetupShortcut { }
            Mock Write-SwSetupShortcutFile { }
            Mock Resolve-SwTuiBinary { [string]$DestinationPath }
            Mock Test-SwInteractiveOutput { $false }
            Mock Write-SwOperation { }
            $code = Invoke-SwSetupMain -InstallDir $root -NoPrompt $true 6>$null 3>$null
            if ($code -ne 0) { throw "the setup of the clone ended with $code" }
        }
        finally {
            foreach ($variable in $script:Variables) { [System.Environment]::SetEnvironmentVariable($variable, $saved[$variable]) }
        }
        return $root
    }

    function script:Read-Starter([string]$Root, [string]$Name = 'sw.cmd') {
        return [System.IO.File]::ReadAllText((Join-Path $Root $Name))
    }

    # The replacement for sweepr.ps1: writes its words and ends with the code of mode.txt.
    function script:Add-Probe([string]$Root, [int]$Code = 0, [switch]$DeleteStarters) {
        $delete = ''
        if ($DeleteStarters) {
            $delete = "foreach (`$name in 'sw.cmd', 'sweepr.cmd') { [System.IO.File]::Delete([System.IO.Path]::Combine(`$PSScriptRoot, `$name)) }"
        }
        [System.IO.File]::WriteAllText((Join-Path $Root 'sweepr.ps1'), @"
`$lines = @(`$args | ForEach-Object { [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes([string]`$_)) })
[System.IO.File]::WriteAllLines([System.IO.Path]::Combine(`$PSScriptRoot, 'words.txt'), [string[]](@([string]`$args.Count) + `$lines))
$delete
exit $Code
"@)
    }
    function script:Read-Words([string]$Root) {
        $lines = [System.IO.File]::ReadAllLines((Join-Path $Root 'words.txt'))
        $words = @($lines | Select-Object -Skip 1 | ForEach-Object { [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($_)) })
        $words.Count | Should -Be ([int]$lines[0])
        return , [string[]]$words
    }

    # cmd /s /c "<line>": the outer quotes are removed, everything else reaches cmd as written.
    function script:Invoke-Cmd([string]$Line, [string]$WorkingDirectory) {
        $info = [System.Diagnostics.ProcessStartInfo]::new()
        $info.FileName = [System.IO.Path]::Combine([System.Environment]::SystemDirectory, 'cmd.exe')
        $info.Arguments = '/d /s /c "' + $Line + '"'
        $info.UseShellExecute = $false
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.WorkingDirectory = $WorkingDirectory
        # Windows PowerShell must not inherit the module path of another edition.
        $modulePath = $env:PSModulePath
        try {
            $env:PSModulePath = $null
            $process = [System.Diagnostics.Process]::Start($info)
        }
        finally { $env:PSModulePath = $modulePath }
        $process.StandardInput.Close()
        $errorTask = $process.StandardError.ReadToEndAsync()
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        if (-not $process.WaitForExit(90000)) {
            $process.Kill()
            throw 'the starter did not end'
        }
        if (-not [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($outputTask, $errorTask), 30000)) { throw 'the output of the child process did not end' }
        return [pscustomobject]@{ Code = $process.ExitCode; Output = $outputTask.Result; Errors = $errorTask.Result }
    }
}

Describe 'Setup starters: content' {
    BeforeEach {
        if (-not $script:NewInstaller) { throw 'install.ps1 is not the new installer: it is not loaded' }
        $script:Root = Install-Starters
        $script:Text = Read-Starter $script:Root
        $script:Lines = @($script:Text -split "`r?`n" | Where-Object { $_.Trim() -ne '' })
    }

    It 'LC-7 writes sw.cmd and sweepr.cmd with the same content' {
        Read-Starter $script:Root 'sweepr.cmd' | Should -BeExactly $script:Text
    }

    It 'LC-7 writes ASCII with CRLF and no byte order mark' {
        $bytes = [System.IO.File]::ReadAllBytes((Join-Path $script:Root 'sw.cmd'))
        @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
        $script:Text.Contains("`r`n") | Should -BeTrue
        $script:Text | Should -Not -Match '(?<!\r)\n'
    }

    It 'LC-7 starts the PowerShell of the system folder by its full path' {
        $powershell = [System.IO.Path]::Combine([string[]]@($script:System, 'WindowsPowerShell', 'v1.0', 'powershell.exe'))
        $script:Text.Replace('/', '\').Contains($powershell.Replace('/', '\')) | Should -BeTrue -Because $script:Text
        $script:Text | Should -Not -Match '(?i)%SystemRoot%|%windir%|%ComSpec%'
    }

    It 'LC-7 starts sweepr.ps1 beside the starter and passes all words, in its last line' {
        $last = $script:Lines[-1]
        $last | Should -Match 'powershell\.exe"?\s+-ExecutionPolicy Bypass -NoLogo -NoProfile -File "%~dp0(\.?\\)?sweepr\.ps1" %\*'
        @($script:Lines | Where-Object { $_ -match 'powershell\.exe' }).Count | Should -Be 1
    }

    It 'LC-7 ends the batch context on the start line, before PowerShell starts' {
        # cmd reads a batch file line by line; after this nothing of the file is needed any more.
        $script:Lines[-1] | Should -Match '(?i)\(goto\)[^&|]*(&|\|\|).*powershell\.exe'
    }

    It 'LC-7 does not name its own folder, so that any folder name works' {
        $script:Text.Contains($script:Root) | Should -BeFalse
        $script:Text.Replace('/', '\').Contains($script:Root.Replace('/', '\')) | Should -BeFalse
    }

    It 'LC-7 does not turn on delayed expansion' {
        $script:Text | Should -Not -Match '(?i)EnableDelayedExpansion|/v:on'
    }

    It 'LC-7 gives a clone the same starters as an installation' {
        if (-not (Get-Command New-SwSetupStage -ErrorAction SilentlyContinue)) {
            $swap = Get-PathBelow $script:Root 'lib/setup/swap.ps1'
            if ([System.IO.File]::Exists($swap)) { . $swap }
        }
        Mock Get-SwSetupKnownFolder { $script:Known[[string]$Name] }
        $source = Split-Path -Parent $script:Root
        $source = New-Clone (Join-Path $source 'stage-source')
        $target = Join-Path (Split-Path -Parent $script:Root) 'stage-target'
        $null = [System.IO.Directory]::CreateDirectory($target)
        New-SwSetupStage -Source $source -Root $target -Tools @()
        Read-Starter (Get-PathBelow $target '.sweepr-update/new') | Should -BeExactly $script:Text
    }
}

Describe 'Setup starters: run by cmd' {
    BeforeEach {
        if (-not $script:NewInstaller) { throw 'install.ps1 is not the new installer: it is not loaded' }
    }

    It '[W] LC-7 passes the words on unchanged through <Starter>' -Skip:(-not $script:OnWindows) -ForEach @(
        @{ Starter = 'sw.cmd' }
        @{ Starter = 'sweepr.cmd' }
    ) {
        $root = Install-Starters
        Add-Probe $root
        $words = 'uninstall a!b "a b" 100% "x&y" "a^b" !x! --dry-run'
        $result = Invoke-Cmd ('"' + (Join-Path $root $Starter) + '" ' + $words) $root
        $result.Errors.Trim() | Should -BeExactly ''
        $result.Code | Should -Be 0
        $received = Read-Words $root
        $received | Should -BeExactly @('uninstall', 'a!b', 'a b', '100%', 'x&y', 'a^b', '!x!', '--dry-run')
    }

    It '[W] LC-7 passes no word when none is given' -Skip:(-not $script:OnWindows) {
        $root = Install-Starters
        Add-Probe $root
        $result = Invoke-Cmd ('"' + (Join-Path $root 'sw.cmd') + '"') $root
        $result.Code | Should -Be 0
        (Read-Words $root).Count | Should -Be 0
    }

    It '[W] LC-7 ends with the exit code <Code> of the script' -Skip:(-not $script:OnWindows) -ForEach @(@{ Code = 1 }, @{ Code = 3 }) {
        $root = Install-Starters
        Add-Probe $root -Code $Code
        (Invoke-Cmd ('"' + (Join-Path $root 'sw.cmd') + '"') $root).Code | Should -Be $Code
    }

    It '[W] LC-7 gives the exit code to a batch file that calls it' -Skip:(-not $script:OnWindows) {
        $root = Install-Starters
        Add-Probe $root -Code 7
        $caller = Join-Path (Split-Path -Parent $root) 'caller.cmd'
        [System.IO.File]::WriteAllText($caller, "@echo off`r`ncall `"$(Join-Path $root 'sw.cmd')`"`r`necho %ERRORLEVEL%`r`n", [System.Text.Encoding]::Default)
        $result = Invoke-Cmd ('"' + $caller + '"') $root
        $result.Errors.Trim() | Should -BeExactly ''
        $result.Output.Trim() | Should -BeExactly '7'
    }

    It '[W] LC-7 keeps exit code 7 and stays quiet when the script deletes the starters (<How>)' -Skip:(-not $script:OnWindows) -ForEach @(
        @{ How = 'run directly' }
        @{ How = 'called from a batch file' }
    ) {
        $root = Install-Starters
        Add-Probe $root -Code 7 -DeleteStarters
        $starter = Join-Path $root 'sw.cmd'
        if ($How -eq 'run directly') {
            $result = Invoke-Cmd ('"' + $starter + '"') (Split-Path -Parent $root)
            $result.Code | Should -Be 7
            $result.Output.Trim() | Should -BeExactly ''
        }
        else {
            $caller = Join-Path (Split-Path -Parent $root) 'caller.cmd'
            [System.IO.File]::WriteAllText($caller, "@echo off`r`ncall `"$starter`"`r`necho %ERRORLEVEL%`r`n", [System.Text.Encoding]::Default)
            $result = Invoke-Cmd ('"' + $caller + '"') (Split-Path -Parent $root)
            $result.Output.Trim() | Should -BeExactly '7'
        }
        $result.Errors.Trim() | Should -BeExactly ''
        [System.IO.File]::Exists($starter) | Should -BeFalse
        [System.IO.File]::Exists((Join-Path $root 'sweepr.cmd')) | Should -BeFalse
    }

    It '[W] LC-7 starts from a folder named <Name>' -Skip:(-not $script:OnWindows) -ForEach @(
        @{ Name = 'with space' }
        @{ Name = 'a&b' }
        @{ Name = "it's" }
        @{ Name = 'now!' }
        @{ Name = "all of them & it's now! (x86)" }
    ) {
        $root = Install-Starters $Name
        Add-Probe $root -Code 5
        $result = Invoke-Cmd ('"' + (Join-Path $root 'sw.cmd') + '" a!b') $root
        $result.Errors.Trim() | Should -BeExactly ''
        $result.Code | Should -Be 5
        Read-Words $root | Should -BeExactly @('a!b')
    }
}
