# Sweepr - the whole life of an installation with the real scripts and modules, each in a process of its own:
# install, add to the PATH with the command that the installer prints, repair, update and remove. The release is
# built from this working tree. On Windows every sw command goes through sw.cmd.
#
# Replaced, by definitions appended to the modules of the release so that the later one wins: the known folders, the
# session, the user PATH, the start menu shortcut, the requests and the LocalAppData of the release functions, the
# program download, the update hint, the console check and the answers to questions. Every stand-in works below
# TestDrive only and throws without SWEEPR_TEST_WORLD. Nothing is started unless a process shows the stand-ins.

BeforeDiscovery {
    $script:OnWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:OnWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
    $script:Shell = (Get-Process -Id $PID).Path
    $script:Variables = @('SWEEPR_TEST_WORLD', 'SWEEPR_TEST_ANSWER', 'SWEEPR_DRY_RUN', 'SWEEPR_COMPONENTS', 'SWEEPR_DATA_DIR',
        'SWEEPR_NO_OPLOG', 'USERPROFILE', 'LOCALAPPDATA', 'APPDATA', 'HOME', 'TEMP', 'TMP', 'PSModulePath')

    # Old scripts would act on the computer that runs the tests.
    function script:Assert-NewScript([string]$Relative, [string]$Marker) {
        $file = [System.IO.Path]::Combine($script:RepoRoot, $Relative)
        $errors = $null
        $tokens = $null
        if (-not [System.IO.File]::Exists($file)) { throw "$Relative is missing" }
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$tokens, [ref]$errors)
        $found = $ast.Find({
                param($n)
                ($n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Marker) -or
                ($n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq $Marker)
            }, $true)
        if (@($errors).Count -or -not $found) { throw "$Relative does not show ${Marker}: nothing is started" }
    }
    Assert-NewScript 'install.ps1' 'Invoke-SwSetupMain'
    Assert-NewScript 'bin/remove.ps1' 'Invoke-SwSetupRemoveMain'
    Assert-NewScript 'bin/update.ps1' 'Invoke-SwUpdateMain'

    $script:StandIns = @{
        'lib/setup/folder.ps1' = @'
function Get-SwSetupKnownFolder {
    param([string]$Name)
    if (-not $env:SWEEPR_TEST_WORLD) { throw 'no test folder' }
    if ($Name -eq 'System' -and [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) { return [System.Environment]::SystemDirectory }
    $folders = @{ Profile = 'u'; LocalAppData = 'l'; RoamingAppData = 'r'; StartMenuPrograms = 'menu'; Desktop = 'dt'; Documents = 'doc'
        System = 'system'; Windows = 'windows'; ProgramFiles = 'pf'; ProgramFilesX86 = 'pf86'; ProgramData = 'pd' }
    return [System.IO.Path]::Combine($env:SWEEPR_TEST_WORLD, $folders[$Name])
}
'@
        'lib/uninstall/inventory.ps1' = @'
function Get-SwUninstallSessionType { 'Normal' }
'@
        'lib/setup/integration.ps1' = @'
$script:SwSetupEnvironmentKey = 'Software\SweeprTest-unused'
function Get-SwSetupUserPath {
    $file = [System.IO.Path]::Combine($env:SWEEPR_TEST_WORLD, 'userpath.txt')
    $value = ''
    if ([System.IO.File]::Exists($file)) { $value = [System.IO.File]::ReadAllText($file) }
    [pscustomobject]@{ Value = $value; Kind = 'ExpandString' }
}
function Set-SwSetupUserPath { param($Value, $Kind) [System.IO.File]::WriteAllText([System.IO.Path]::Combine($env:SWEEPR_TEST_WORLD, 'userpath.txt'), [string]$Value) }
function Send-SwSetupEnvironmentChange { }
function Get-SwSetupShortcut {
    $path = Get-SwSetupShortcutPath
    if (-not $path -or -not [System.IO.File]::Exists($path)) { return $null }
    $lines = [System.IO.File]::ReadAllLines($path, [System.Text.Encoding]::UTF8)
    [pscustomobject]@{ Path = $path; Target = $lines[0]; Arguments = $lines[1] }
}
function Write-SwSetupShortcutFile {
    param([string]$Path, [string]$Target, [string]$Arguments, [string]$WorkingDirectory)
    [System.IO.File]::WriteAllLines($Path, [string[]]@($Target, $Arguments, $WorkingDirectory))
}
'@
        'lib/setup/release.ps1' = @'
function Test-SwReleaseWindows { $true }
function Get-SwReleaseToken { [pscustomobject]@{ IsAdministrator = $false; Sid = 'S-1-5-21-0-0-0-1000' } }
function Read-SwReleaseRegistry { param($Hive, $Path, $Name) }
function Get-SwReleaseLocalFolder { [System.IO.Path]::Combine($env:SWEEPR_TEST_WORLD, 'l') }
function Invoke-SwReleaseRequest {
    param([string]$Address, [long]$MaximumBytes, [string]$OutFile)
    $world = $env:SWEEPR_TEST_WORLD
    [System.IO.File]::AppendAllText([System.IO.Path]::Combine($world, 'requests.log'), $Address + "`n")
    $name = $null
    if ($Address -ceq 'https://api.github.com/repos/brummilab/sweepr/releases?per_page=100') { $name = 'releases.json' }
    elseif ($Address.StartsWith('https://github.com/brummilab/sweepr/releases/download/v0.2.0/', [System.StringComparison]::Ordinal)) { $name = $Address.Substring($Address.LastIndexOf('/') + 1) }
    $status = 200
    $file = $null
    if ([System.IO.File]::Exists([System.IO.Path]::Combine($world, 'web', 'broken'))) { $status = 500 }
    elseif ($name) { $file = [System.IO.Path]::Combine($world, 'web', $name) }
    if ($status -eq 200 -and (-not $file -or -not [System.IO.File]::Exists($file))) { $status = 404 }
    $bytes = $null
    if ($status -eq 200) {
        if ($OutFile) { [System.IO.File]::Copy($file, $OutFile, $true) }
        else { $bytes = [System.IO.File]::ReadAllBytes($file) }
    }
    [pscustomobject]@{ Status = $status; Location = $null; RateRemaining = $null; Bytes = $bytes }
}
$script:SwTestStart = ${function:Start-SwReleaseProcess}
if ([System.Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) {
    function Get-SwReleaseSystemFolder { [System.IO.Path]::Combine($env:SWEEPR_TEST_WORLD, 'system') }
}
function Start-SwReleaseProcess {
    param([string]$FilePath, [string]$CommandLine)
    [System.IO.File]::AppendAllText([System.IO.Path]::Combine($env:SWEEPR_TEST_WORLD, 'installer.log'), $FilePath + '|' + $CommandLine + "`n")
    if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) { return & $script:SwTestStart -FilePath $FilePath -CommandLine $CommandLine }
    # There is no Windows PowerShell here: the shell of this process runs the same command line.
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = (Get-Process -Id $PID).Path
    $info.Arguments = $CommandLine
    $info.UseShellExecute = $false
    $process = [System.Diagnostics.Process]::Start($info)
    if (-not $process.WaitForExit(100000)) { $process.Kill(); throw 'the installer did not end' }
    return $process.ExitCode
}
'@
        'lib/setup/removal.ps1' = @'
function Read-Host {
    if ($env:SWEEPR_TEST_ANSWER) { return $env:SWEEPR_TEST_ANSWER }
    throw 'there is no answer for this question'
}
'@
        'lib/core/log.ps1' = @'
function Test-SwInteractiveOutput { [bool]$env:SWEEPR_TEST_ANSWER }
'@
        'lib/core/update_check.ps1' = @'
function Test-SwUpdateHintAllowed { param($CommandName, $Arguments) $false }
'@
        'lib/core/tui_binaries.ps1' = @'
function Resolve-SwTuiBinary { param($Name, $WindowsDir, $DestinationPath, $SourcePath, $Version, [switch]$Refresh) [string]$DestinationPath }
'@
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

    # The files of a release: what the installer takes from its folder, with the stand-ins.
    function script:New-ReleaseTree([string]$Folder, [string]$Version) {
        $null = [System.IO.Directory]::CreateDirectory((Join-Path $Folder 'bin'))
        foreach ($name in 'sweepr.ps1', 'install.ps1', 'LICENSE', 'NOTICE.md', 'README.md', 'README.de.md') {
            [System.IO.File]::Copy((Join-Path $script:RepoRoot $name), (Join-Path $Folder $name))
        }
        foreach ($file in [System.IO.Directory]::GetFiles((Join-Path $script:RepoRoot 'bin'), '*.ps1')) {
            [System.IO.File]::Copy($file, (Get-PathBelow $Folder ('bin/' + [System.IO.Path]::GetFileName($file))))
        }
        $lib = Join-Path $script:RepoRoot 'lib'
        foreach ($file in [System.IO.Directory]::GetFiles($lib, '*.ps1', [System.IO.SearchOption]::AllDirectories)) {
            $to = Join-Path $Folder ('lib' + $file.Substring($lib.Length))
            $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($to))
            [System.IO.File]::Copy($file, $to)
        }
        Add-File $Folder 'VERSION' "$Version`n"
        Add-File $Folder 'bin/analyze.exe' "analyze $Version"
        Add-File $Folder 'bin/status.exe' "status $Version"
        foreach ($name in $script:StandIns.Keys) {
            [System.IO.File]::AppendAllText((Get-PathBelow $Folder $name), "`r`n" + $script:StandIns[$name] + "`r`n")
        }
    }

    # Starts a program with the folders of the test user and returns exit code and both outputs.
    function script:Start-Program([string]$File, [string]$Arguments, [string]$Answer = '') {
        $world = $script:World
        $values = @{
            SWEEPR_TEST_WORLD = $world; SWEEPR_NO_OPLOG = '1'; USERPROFILE = (Join-Path $world 'u'); HOME = (Join-Path $world 'u')
            LOCALAPPDATA = (Join-Path $world 'l'); APPDATA = (Join-Path $world 'r'); TEMP = (Join-Path $world 'tmp'); TMP = (Join-Path $world 'tmp')
        }
        if ($Answer) { $values.SWEEPR_TEST_ANSWER = $Answer }
        $saved = @{}
        foreach ($name in $script:Variables) { $saved[$name] = [System.Environment]::GetEnvironmentVariable($name) }
        try {
            # PSModulePath stays unset, so that the other edition of PowerShell does not get these folders.
            foreach ($name in $script:Variables) { [System.Environment]::SetEnvironmentVariable($name, $values[$name]) }
            $info = [System.Diagnostics.ProcessStartInfo]::new()
            $info.FileName = $File
            $info.Arguments = $Arguments
            $info.UseShellExecute = $false
            $info.RedirectStandardInput = $true
            $info.RedirectStandardOutput = $true
            $info.RedirectStandardError = $true
            $info.WorkingDirectory = $world
            $process = [System.Diagnostics.Process]::Start($info)
        }
        finally {
            foreach ($name in $script:Variables) { [System.Environment]::SetEnvironmentVariable($name, $saved[$name]) }
        }
        $process.StandardInput.Close()
        $errorTask = $process.StandardError.ReadToEndAsync()
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        if (-not $process.WaitForExit(120000)) {
            $process.Kill()
            throw 'the program did not end'
        }
        if (-not [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($outputTask, $errorTask), 30000)) { throw 'the output of the program did not end' }
        $output = $outputTask.Result -replace '\x1B\[[0-9;]*[A-Za-z]', ''
        return [pscustomobject]@{ Code = $process.ExitCode; Output = $output; Errors = $errorTask.Result; Text = ($output + "`n" + $errorTask.Result) }
    }
    $script:ShellOptions = '-NoProfile -NonInteractive -ExecutionPolicy Bypass '
    function script:Start-Code([string]$Code) {
        $encoded = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes("`$ProgressPreference = 'SilentlyContinue'`n" + $Code))
        return Start-Program $script:Shell ($script:ShellOptions + '-EncodedCommand ' + $encoded)
    }
    function script:Start-Installer([string]$Words) {
        return Start-Program $script:Shell ($script:ShellOptions + '-File "' + (Join-Path $script:Release 'install.ps1') + '" ' + $Words)
    }
    # sw as a user starts it: sw.cmd on Windows, elsewhere the router that sw.cmd starts.
    function script:Start-Sw([string]$Words, [string]$Answer = '') {
        if ($script:OnWindows) {
            $cmd = [System.IO.Path]::Combine([System.Environment]::SystemDirectory, 'cmd.exe')
            return Start-Program $cmd ('/d /s /c ""' + (Join-Path $script:Root 'sw.cmd') + '" ' + $Words + '"') $Answer
        }
        return Start-Program $script:Shell ($script:ShellOptions + '-File "' + (Join-Path $script:Root 'sweepr.ps1') + '" ' + $Words) $Answer
    }

    function script:Read-Text([string]$Path) {
        if (-not [System.IO.File]::Exists($Path)) { return '' }
        return [System.IO.File]::ReadAllText($Path)
    }
    # What is there after a step.
    function script:Get-State([object]$Result) {
        $temp = Get-PathBelow $script:World 'l/Temp'
        $work = @()
        if ([System.IO.Directory]::Exists($temp)) { $work = @([System.IO.Directory]::GetDirectories($temp, 'sweepr-*')) }
        $files = @()
        if ([System.IO.Directory]::Exists($script:Root)) {
            $files = @([System.IO.Directory]::GetFiles($script:Root, '*', [System.IO.SearchOption]::AllDirectories) |
                    ForEach-Object { $_.Substring($script:Root.Length + 1).Replace('\', '/') } | Sort-Object)
        }
        return [pscustomobject]@{
            Result = $Result; Files = $files; Work = $work
            Version = (Read-Text (Join-Path $script:Root 'VERSION')).Trim()
            UserPath = Read-Text (Join-Path $script:World 'userpath.txt')
            Shortcut = Read-Text (Get-PathBelow $script:World 'menu/Sweepr CLI.lnk')
            List = Read-Text (Join-Path $script:Root 'sweepr-files.txt')
            Default = [System.IO.Directory]::Exists((Get-PathBelow $script:World 'l/Programs'))
            Requests = @((Read-Text (Join-Path $script:World 'requests.log')).Split("`n") | Where-Object { $_ })
            Installer = @((Read-Text (Join-Path $script:World 'installer.log')).Split("`n") | Where-Object { $_ })
            Journal = [System.IO.Directory]::Exists((Join-Path $script:Root '.sweepr-update'))
        }
    }

    # The folders. The program folder has a short name with a space, &, ', ! and an umlaut: the longest
    # program folder that the installer takes is 100 characters.
    $base = [System.IO.Path]::GetFullPath((Resolve-Path -LiteralPath $TestDrive).ProviderPath)
    $script:World = Join-Path $base 'w'
    $script:Root = Join-Path $base ("A &'! " + [char]0x00E4)
    foreach ($name in 'u', 'l', 'r', 'menu', 'tmp', 'web') { $null = [System.IO.Directory]::CreateDirectory((Join-Path $script:World $name)) }

    # The release that is installed, and the newer one that sw update finds.
    $script:Release = Join-Path $script:World 'release'
    New-ReleaseTree $script:Release '0.1.0'
    $next = Join-Path $script:World 'next'
    New-ReleaseTree $next '0.2.0'
    Add-File $next 'lib/added.ps1' '# a module that only the newer version has'
    $zip = Get-PathBelow $script:World 'web/sweepr-0.2.0-x64.zip'
    . (Get-PathBelow $script:RepoRoot 'scripts/release-functions.ps1')
    New-SwBuildArchive -SourceDir $next -Destination $zip
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $hash = [System.BitConverter]::ToString($sha.ComputeHash([System.IO.File]::ReadAllBytes($zip))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
    Add-File $script:World 'web/SHA256SUMS.txt' "$hash  sweepr-0.2.0-x64.zip`n"
    Add-File $script:World 'web/releases.json' ('[{"tag_name":"v0.2.0","draft":false,"prerelease":false,"assets":[' +
        '{"name":"SHA256SUMS.txt","state":"uploaded"},{"name":"sweepr-0.2.0-x64.zip","state":"uploaded"}]}]')

    # Nothing is started unless a process shows the stand-ins.
    $check = Start-Code @"
. $(ConvertTo-Literal (Join-Path $script:Release 'install.ps1'))
. $(ConvertTo-Literal (Get-PathBelow $script:Release 'bin/update.ps1'))
Get-SwSetupKnownFolder -Name LocalAppData
Get-SwUninstallSessionType
(Get-Command Set-SwSetupUserPath).Definition.Contains('SWEEPR_TEST_WORLD')
(Get-Command Invoke-SwReleaseRequest).Definition.Contains('SWEEPR_TEST_WORLD')
(Get-Command Write-SwSetupShortcutFile).Definition.Contains('WriteAllLines')
"@
    $seen = @($check.Output -split "`r?`n" | Where-Object { $_ }) -join '|'
    if ($seen -cne ((Join-Path $script:World 'l') + '|Normal|True|True|True')) { throw "the stand-ins are not in effect, nothing is installed: $($check.Text)" }

    $quoted = '"' + $script:Root + '"'

    # 1. Install without the PATH entry.
    $script:Installed = Get-State (Start-Installer "-InstallDir $quoted -Components analyze,shortcut -NoPrompt")

    # 2. Add the PATH entry with the command that the installer printed, and on Windows start sw as it says.
    $script:StartCommand = $null
    $script:AddCommand = $null
    $printed = [regex]::Match($script:Installed.Result.Output,
        '(?m)Start Sweepr with: (?<start>.+?)\. To add it: (?<add>powershell -ExecutionPolicy Bypass -File "[^"]+" -Components path)\s*$')
    $script:Added = $null
    $script:Started = $null
    if ($printed.Success) {
        $script:StartCommand = $printed.Groups['start'].Value
        $script:AddCommand = $printed.Groups['add'].Value
        $stand = ''
        # Without powershell.exe the name stands for the shell of this process.
        if (-not $script:OnWindows) { $stand = "function powershell { & $(ConvertTo-Literal $script:Shell) -NoProfile -NonInteractive @args }`n" }
        $script:Added = Get-State (Start-Code ($stand + $script:AddCommand + "`nexit `$LASTEXITCODE"))
        if ($script:OnWindows) { $script:Started = Start-Code ($script:StartCommand + " --version`nexit `$LASTEXITCODE") }
    }

    # 3. Repair: a program file is gone, and there is an own script beside the program.
    [System.IO.File]::Delete((Get-PathBelow $script:Root 'bin/check.ps1'))
    Add-File $script:Root 'bin/mine.ps1' 'my script'
    $script:Repaired = Get-State (Start-Installer "-InstallDir $quoted -NoPrompt")

    # 4. An update that fails, 5. the update, 6. once more, 7. the version.
    Add-File $script:World 'web/broken' ''
    $script:Failed = Get-State (Start-Sw 'update')
    [System.IO.File]::Delete((Get-PathBelow $script:World 'web/broken'))
    $script:Updated = Get-State (Start-Sw 'update')
    $script:Current = Get-State (Start-Sw 'update')
    $script:Version = Start-Sw '--version'

    # 8. Remove, with yes to both questions.
    Add-File $script:World 'u/.config/sweepr/whitelist.txt' 'C:\Example'
    $script:Removed = Get-State (Start-Sw 'remove' 'y')
}

Describe 'Setup lifecycle' {
    It 'LC-1 installs the release into the named folder' {
        $step = $script:Installed
        $step.Result.Code | Should -Be 0 -Because $step.Result.Text
        $step.Result.Errors.Trim() | Should -BeExactly ''
        $step.Result.Output | Should -Match 'Sweepr 0\.1\.0 is installed in '
        $step.Version | Should -BeExactly '0.1.0'
        foreach ($name in 'sweepr.ps1', 'sw.cmd', 'sweepr.cmd', 'sweepr-files.txt', 'bin/analyze.exe', 'lib/setup/recovery.ps1') {
            $step.Files | Should -Contain $name
        }
        $step.Files | Should -Not -Contain 'bin/status.exe'
        $step.Shortcut.Contains((Join-Path $script:Root 'sweepr.ps1')) | Should -BeTrue -Because $step.Shortcut
        $step.UserPath | Should -BeExactly ''
        $step.Default | Should -BeFalse
    }

    It 'LC-8 prints how to start Sweepr and how to add it to the PATH' {
        $script:AddCommand | Should -Not -BeNullOrEmpty -Because $script:Installed.Result.Text
        $file = [regex]::Match($script:AddCommand, '-File "([^"]+)"').Groups[1].Value
        $file.Replace('\', '/') | Should -Be (Join-Path $script:Root 'install.ps1').Replace('\', '/')
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($script:StartCommand, [ref]$tokens, [ref]$errors)
        @($errors).Count | Should -Be 0
        $command = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)
        @($command.CommandElements).Count | Should -Be 1
        $command.CommandElements[0].Value.Replace('\', '/') | Should -Be (Join-Path $script:Root 'sw.cmd').Replace('\', '/')
    }

    It 'LC-8 sets up the same installation with the printed command and makes no second one' {
        $step = $script:Added
        $step | Should -Not -BeNullOrEmpty -Because 'the command was printed'
        $step.Result.Code | Should -Be 0 -Because $step.Result.Text
        $step.Result.Errors.Trim() | Should -BeExactly ''
        $step.UserPath | Should -Be $script:Root
        $step.Default | Should -BeFalse
        $step.Result.Output | Should -Match 'Sweepr 0\.1\.0 is installed in '
        $step.List | Should -BeExactly $script:Installed.List
        $step.Files | Should -Be $script:Installed.Files
    }

    It '[W] LC-8 starts Sweepr with the printed command' -Skip:(-not $script:OnWindows) {
        $script:Started | Should -Not -BeNullOrEmpty
        $script:Started.Code | Should -Be 0 -Because $script:Started.Text
        $script:Started.Output | Should -Match '0\.1\.0'
    }

    It 'LC-1 repairs the installation and keeps an own script' {
        $step = $script:Repaired
        $step.Result.Code | Should -Be 0 -Because $step.Result.Text
        $step.Result.Errors.Trim() | Should -BeExactly ''
        $step.Result.Output | Should -Match 'Repaired Sweepr 0\.1\.0\.'
        $step.Files | Should -Contain 'bin/check.ps1'
        $step.Files | Should -Contain 'bin/mine.ps1'
        $step.Files | Should -Not -Contain 'bin/status.exe'
        $step.Journal | Should -BeFalse
    }

    It 'LF-1 ends a failed update with code 1 and changes nothing' {
        $step = $script:Failed
        $step.Result.Code | Should -Be 1 -Because $step.Result.Text
        $step.Result.Errors.Trim() | Should -BeExactly ''
        $step.Result.Output | Should -Match 'Nothing was changed\.'
        $step.Version | Should -BeExactly '0.1.0'
        $step.List | Should -BeExactly $script:Repaired.List
        @($step.Work).Count | Should -Be 0
    }

    It 'LF-1 updates with the installer of the new release' {
        $step = $script:Updated
        $step.Result.Code | Should -Be 0 -Because $step.Result.Text
        $step.Result.Errors.Trim() | Should -BeExactly ''
        $step.Result.Output | Should -Match 'Updated Sweepr from 0\.1\.0 to 0\.2\.0\.'
        $step.Version | Should -BeExactly '0.2.0'
        $step.Files | Should -Contain 'lib/added.ps1'
        $step.Files | Should -Contain 'bin/mine.ps1'
        $step.Files | Should -Not -Contain 'bin/status.exe'
        $step.UserPath | Should -Be $script:Root
        $step.Journal | Should -BeFalse
        @($step.Work).Count | Should -Be 0 -Because 'the download folder is removed'
    }

    It 'LF-3 starts the new installer with the folder and -NoPrompt only' {
        $calls = @($script:Updated.Installer)
        $calls.Count | Should -Be 1
        $match = [regex]::Match($calls[0].TrimEnd("`r"), '-File "[^"]+install\.ps1" "-InstallDir" "(?<folder>[^"]+)" "-NoPrompt"\z')
        $match.Success | Should -BeTrue -Because $calls[0]
        # The log is written as UTF-8, the comparison does not depend on the console.
        $match.Groups['folder'].Value | Should -Be $script:Root
    }

    It 'LF-2 says that it is up to date and downloads nothing' {
        $step = $script:Current
        $step.Result.Code | Should -Be 0 -Because $step.Result.Text
        $step.Result.Errors.Trim() | Should -BeExactly ''
        $step.Result.Output | Should -Match 'Sweepr 0\.2\.0 is up to date\.'
        ($step.Requests.Count - $script:Updated.Requests.Count) | Should -Be 1
        @($step.Installer).Count | Should -Be 1
    }

    It 'LF-1 reports the new version' {
        $script:Version.Code | Should -Be 0 -Because $script:Version.Text
        $script:Version.Errors.Trim() | Should -BeExactly ''
        $script:Version.Output | Should -Match '0\.2\.0'
    }

    It 'LD-7 removes the program, the PATH entry, the shortcut and the settings and keeps the own script' {
        $step = $script:Removed
        $step.Result.Code | Should -Be 0 -Because $step.Result.Text
        $step.Result.Errors.Trim() | Should -BeExactly ''
        $step.Result.Output | Should -Match 'Sweepr was removed\.'
        @($step.Files) | Should -Be @('bin/mine.ps1')
        Read-Text (Get-PathBelow $script:Root 'bin/mine.ps1') | Should -BeExactly 'my script'
        $step.UserPath | Should -BeExactly ''
        $step.Shortcut | Should -BeExactly ''
        [System.IO.File]::Exists((Get-PathBelow $script:World 'u/.config/sweepr/whitelist.txt')) | Should -BeFalse
    }
}
