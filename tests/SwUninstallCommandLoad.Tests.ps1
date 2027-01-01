# Sweepr - tests for bin\uninstall.ps1 as a file: parameter block, dot-sourcing, the functions and their
# parameters, the check of the installation folder and the head of the script.
#
# Rule numbers in the test names (UC-) number the rules of the uninstall command's behavior.
# The whole script runs in child PowerShell processes. Most of them use a copy of the installation below $TestDrive
# whose two uninstall modules are replaced by small substitutes, so nothing is read from the machine.

BeforeDiscovery {
    $script:HostIsWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $script:Switches = @(
        @{ Name = 'DryRun'; Alias = 'dry-run' }
        @{ Name = 'List'; Alias = '' }
        @{ Name = 'Rescan'; Alias = 'r' }
        @{ Name = 'DebugMode'; Alias = 'd' }
        @{ Name = 'ShowHelp'; Alias = 'h' }
    )
    $script:Functions = @(
        'Invoke-SwUninstallMain', 'Show-SwUninstallHelp', 'Show-SwUninstallList', 'Show-SwUninstallPreview', 'Select-SwUninstallPrograms',
        'Format-SwUninstallRow', 'Get-SwUninstallWaitText', 'Get-SwUninstallPathCollision', 'Test-SwUninstallListAsJson',
        'Read-SwUninstallKey', 'Clear-SwUninstallInputBuffer'
    ) | ForEach-Object { @{ Name = $_ } }
    $script:Signatures = @(
        @{ Function = 'Invoke-SwUninstallMain'; Parameters = @('DryRun', 'List', 'Rescan', 'DebugMode', 'ShowHelp') }
        @{ Function = 'Show-SwUninstallList'; Parameters = @('Inventory') }
        @{ Function = 'Show-SwUninstallPreview'; Parameters = @('Inventory', 'Programs') }
        @{ Function = 'Select-SwUninstallPrograms'; Parameters = @('Programs', 'ProtectedCount', 'Notices', 'SessionType') }
        @{ Function = 'Format-SwUninstallRow'; Parameters = @('Program', 'Width') }
        @{ Function = 'Get-SwUninstallWaitText'; Parameters = @('Elapsed') }
        @{ Function = 'Get-SwUninstallPathCollision'; Parameters = @('Path', 'Edition') }
        @{ Function = 'Stop-SwUninstallHost'; Parameters = @('ExitCode') }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:UninstallScript = [System.IO.Path]::Combine($script:RepoRoot, 'bin', 'uninstall.ps1')
    $script:CoreDir = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'core')
    $script:OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $script:Pwsh = (Get-Process -Id $PID).Path
    $script:InstallCounter = 0
    . $script:UninstallScript

    function script:P {
        param([string]$Base, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Parts)
        $result = $Base
        foreach ($part in $Parts) { $result = [System.IO.Path]::Combine($result, $part) }
        $result
    }
    function script:New-TestDir([string]$Path) { [void][System.IO.Directory]::CreateDirectory($Path); $Path }

    # Runs a program with its own profile and data folder below the test drive.
    function script:Invoke-TestChild {
        param([string]$Arguments, [hashtable]$Environment = @{})
        $profileDir = New-TestDir (P $TestDrive 'childprofile')
        $childEnv = @{
            USERPROFILE = $profileDir; HOME = $profileDir; LOCALAPPDATA = (P $profileDir 'AppData' 'Local'); APPDATA = (P $profileDir 'AppData' 'Roaming')
            SWEEPR_DATA_DIR = (P $TestDrive 'childdata'); SWEEPR_NO_OPLOG = '1'; SWEEPR_DRY_RUN = ''
        }
        foreach ($key in $Environment.Keys) { $childEnv[$key] = $Environment[$key] }
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:Pwsh
        $psi.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass ' + $Arguments
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardInput = $true
        $psi.StandardOutputEncoding = New-Object System.Text.UTF8Encoding($false)
        $psi.StandardErrorEncoding = New-Object System.Text.UTF8Encoding($false)
        $psi.WorkingDirectory = [string]$TestDrive
        foreach ($key in $childEnv.Keys) {
            if ($childEnv[$key]) { $psi.EnvironmentVariables[$key] = [string]$childEnv[$key] }
            elseif ($psi.EnvironmentVariables.ContainsKey($key)) { $psi.EnvironmentVariables.Remove($key) }
        }
        $process = [System.Diagnostics.Process]::Start($psi)
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(180000)) { $process.Kill(); throw 'child process timed out' }
        [pscustomobject]@{ ExitCode = $process.ExitCode; Out = [string]$stdout.Result; Err = [string]$stderr.Result }
    }

    # A copy of the installation: the script, the core modules and two substitute uninstall modules. The
    # substitute inventory behaves as SWTEST_CASE says.
    function script:New-TestInstall([switch]$NoLib, [switch]$FailingSearch) {
        $script:InstallCounter++
        $root = New-TestDir (P $TestDrive ('install' + $script:InstallCounter))
        $null = New-TestDir (P $root 'bin')
        Copy-Item -LiteralPath $script:UninstallScript -Destination (P $root 'bin' 'uninstall.ps1')
        if ($NoLib) { return $root }
        $null = New-TestDir (P $root 'lib' 'core')
        $null = New-TestDir (P $root 'lib' 'uninstall')
        foreach ($file in Get-ChildItem -LiteralPath $script:CoreDir -Filter '*.ps1' -File) { Copy-Item -LiteralPath $file.FullName -Destination (P $root 'lib' 'core' $file.Name) }
        $version = P $script:RepoRoot 'VERSION'
        if ([System.IO.File]::Exists($version)) { Copy-Item -LiteralPath $version -Destination (P $root 'VERSION') }
        $inventory = @'
function ConvertTo-SwUninstallText { param([string]$Text) [regex]::Replace([string]$Text, '[\x00-\x1F\x7F-\x9F]', ' ') }
function Get-SwUninstallInventory {
    param([switch]$Rescan, [switch]$NoCacheWrite)
    if ($env:SWTEST_CASE -eq 'throw') { throw 'substitute failure' }
    [pscustomobject]@{ Programs = @(); ProtectedCount = 0; RegistryComplete = ($env:SWTEST_CASE -ne 'incomplete'); StoreComplete = $true
        Available = $true; SessionType = 'Normal' }
}
function ConvertTo-SwUninstallListJson { param([object[]]$Programs) '[{"name":"Substitute"}]' }
'@
        [System.IO.File]::WriteAllText((P $root 'lib' 'uninstall' 'inventory.ps1'), $inventory)
        $removal = @'
. ([System.IO.Path]::Combine($PSScriptRoot, 'inventory.ps1'))
function Test-SwUninstallStoreRemovalPending { $false }
'@
        [System.IO.File]::WriteAllText((P $root 'lib' 'uninstall' 'removal.ps1'), $removal)
        if ($FailingSearch) {
            # The real reading module, with a search whose exception carries marks that change what is shown.
            $real = [System.IO.File]::ReadAllText((P $script:RepoRoot 'lib' 'uninstall' 'inventory.ps1'))
            [System.IO.File]::WriteAllText((P $root 'lib' 'uninstall' 'inventory.ps1'), $real + @'

function Get-SwUninstallInventory {
    param([switch]$Rescan, [switch]$NoCacheWrite)
    try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { $null = $_ }
    throw ('substitute ' + [char]0x202E + 'failure ' + [char]0x200B + 'with ' + [char]27 + '[2J marks')
}
'@)
        }
        $root
    }
    function script:Invoke-TestFake([string]$Install, [string]$Arguments = '', [hashtable]$Environment = @{}) {
        Invoke-TestChild -Arguments ('-File "' + (P $Install 'bin' 'uninstall.ps1') + '" ' + $Arguments) -Environment $Environment
    }
}

Describe 'bin/uninstall.ps1' {
    Context 'parameter block' {
        BeforeAll {
            $tokens = $null
            $errors = $null
            $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:UninstallScript, [ref]$tokens, [ref]$errors)
        }

        It 'takes no positional arguments' {
            $binding = @($script:Ast.ParamBlock.Attributes | Where-Object { $_.TypeName.Name -eq 'CmdletBinding' })
            $binding.Count | Should -Be 1
            $binding[0].Extent.Text | Should -Match 'PositionalBinding\s*=\s*\$false'
        }

        It 'has exactly the five switches' {
            $names = @($script:Ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
            ($names | Sort-Object) -join ',' | Should -BeExactly 'DebugMode,DryRun,List,Rescan,ShowHelp'
        }

        It 'declares the switch <Name> with the alias "<Alias>"' -TestCases $script:Switches {
            $parameter = @($script:Ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq $Name })[0]
            $parameter.StaticType.FullName | Should -BeExactly 'System.Management.Automation.SwitchParameter'
            $aliases = @($parameter.Attributes | Where-Object { $_.TypeName.Name -eq 'Alias' } | ForEach-Object { $_.PositionalArguments } | ForEach-Object { $_.Value })
            ($aliases -join ',') | Should -BeExactly $Alias
        }
    }

    Context 'dot-sourcing' {
        It 'UC-1 defines <Name>' -TestCases $script:Functions {
            Get-Command -Name $Name -CommandType Function -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty
        }

        It 'UC-1 loads the modules of the command' {
            foreach ($name in 'Invoke-SwUninstallProgram', 'Get-SwUninstallInventory', 'Read-SwRegistryKey', 'Set-SwDryRunMode', 'Write-SwOperation', 'Show-SwResultFrame') {
                Get-Command -Name $name -CommandType Function -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty -Because "$name must be loaded"
            }
        }

        It 'declares <Function> with the parameters <Parameters>' -TestCases $script:Signatures {
            $command = Get-Command -Name $Function -CommandType Function -ErrorAction Stop
            foreach ($parameter in $Parameters) { $command.Parameters.ContainsKey($parameter) | Should -BeTrue -Because "$Function needs -$parameter" }
        }

        It 'types the parameters of Invoke-SwUninstallMain as bool' {
            $command = Get-Command -Name Invoke-SwUninstallMain -CommandType Function -ErrorAction Stop
            foreach ($name in 'DryRun', 'List', 'Rescan', 'DebugMode', 'ShowHelp') { $command.Parameters[$name].ParameterType.FullName | Should -BeExactly 'System.Boolean' }
        }

        It 'starts with the documented limits and without a list text' {
            $script:SwUninstallMeasureSeconds | Should -Be 15
            $script:SwUninstallMeasureTotalSeconds | Should -Be 60
            $script:SwUninstallContentSeconds | Should -Be 2
            $script:SwUninstallSettleSeconds | Should -Be 10
            $script:SwUninstallHintSeconds | Should -Be 120
            $script:SwUninstallTimeoutMilliseconds | Should -Be 1800000
            $script:SwUninstallListJson | Should -BeNullOrEmpty
        }

        It 'UC-1 writes nothing, runs nothing and makes no folder when dot-sourced' {
            $text = '. ''' + $script:UninstallScript.Replace("'", "''") + '''; ''after'''
            $data = P $TestDrive 'dotdata'
            $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($text))
            $result = Invoke-TestChild -Arguments ('-EncodedCommand ' + $encoded) -Environment @{ SWEEPR_DATA_DIR = $data }
            $result.ExitCode | Should -Be 0
            $result.Out.Trim() | Should -BeExactly 'after'
            [System.IO.Directory]::Exists($data) | Should -BeFalse
        }
    }

    Context 'small functions' {
        It 'UC-12 writes a waiting time of <Seconds> seconds as <Text>' -TestCases @(
            @{ Seconds = 5; Text = '0:05' }
            @{ Seconds = 65; Text = '1:05' }
            @{ Seconds = 1800; Text = '30:00' }
        ) {
            Get-SwUninstallWaitText -Elapsed ([timespan]::FromSeconds($Seconds)) | Should -Match ('(?<![\d:])' + $Text + '(?![\d:])')
        }

        It 'S-12 UC-1 reports a folder that Windows PowerShell 5.1 would read as a pattern' {
            $parent = New-TestDir (P $TestDrive 'collide')
            $literal = New-TestDir (P $parent 'Tools [USB]')
            $null = New-TestDir (P $parent 'Tools U')
            Get-SwUninstallPathCollision -Path $literal -Edition 'Desktop' | Should -Not -BeNullOrEmpty
            Get-SwUninstallPathCollision -Path $literal -Edition 'Core' | Should -BeNullOrEmpty
        }

        It 'UC-1 reports nothing for <Label>' -TestCases @(
            @{ Label = 'a folder without pattern characters'; Name = 'Tools' }
            @{ Label = 'a folder with brackets that matches no other'; Name = 'Tools [1]' }
        ) {
            $folder = New-TestDir (P $TestDrive 'free' $Name)
            Get-SwUninstallPathCollision -Path $folder -Edition 'Desktop' | Should -BeNullOrEmpty
        }

        It 'asks the redirected output whether --list writes JSON' {
            Mock Test-SwOutputRedirected { $true }
            Test-SwUninstallListAsJson | Should -BeTrue
            Mock Test-SwOutputRedirected { $false }
            Test-SwUninstallListAsJson | Should -BeFalse
        }

        It 'UC-9 clears the input buffer without a console' {
            { Clear-SwUninstallInputBuffer } | Should -Not -Throw
        }
    }

    Context 'the script as a file' {
        It 'UC-1 exits 0 and writes the help' {
            $result = Invoke-TestChild -Arguments ('-File "' + $script:UninstallScript + '" -ShowHelp')
            $result.ExitCode | Should -Be 0
            $result.Out | Should -Match 'sw uninstall'
            $result.Out | Should -Match '--rescan'
        }

        It 'UC-1 writes the JSON text and nothing else to standard output' {
            $result = Invoke-TestFake (New-TestInstall) '-List'
            $result.ExitCode | Should -Be 0
            $result.Out.Trim() | Should -BeExactly '[{"name":"Substitute"}]'
        }

        It 'UC-1 writes the notice about an incomplete list to standard error' {
            $result = Invoke-TestFake (New-TestInstall) '-List' -Environment @{ SWTEST_CASE = 'incomplete' }
            $result.Out.Trim() | Should -BeExactly '[{"name":"Substitute"}]'
            $result.Err | Should -Match 'Some registry entries could not be read; the list may be incomplete\.'
        }

        It 'UC-3 exits 1 without a console and names what is missing on standard error' {
            $result = Invoke-TestFake (New-TestInstall)
            $result.ExitCode | Should -Be 1
            $result.Err | Should -Match 'needs an interactive console to uninstall'
            $result.Out | Should -Match 'No programs found\.'
        }

        It 'UC-3 exits 0 for a preview without a console' {
            $result = Invoke-TestFake (New-TestInstall) '-DryRun'
            $result.ExitCode | Should -Be 0
        }

        It 'UC-15 exits 1 with nothing on standard output when the list cannot be made' {
            $result = Invoke-TestFake (New-TestInstall) '-List' -Environment @{ SWTEST_CASE = 'throw' }
            $result.ExitCode | Should -Be 1
            $result.Out.Trim() | Should -BeExactly ''
            $result.Err | Should -Match 'substitute failure'
        }

        It 'UC-1 exits 1 when a module cannot be loaded' {
            $result = Invoke-TestFake (New-TestInstall -NoLib) '-ShowHelp'
            $result.ExitCode | Should -Be 1
            $result.Err | Should -Not -BeNullOrEmpty
        }

        It 'UC-16 S-14 shows the text of an exception of the search without marks, <Label>' -TestCases @(
            @{ Label = 'in a run'; Arguments = '' }
            @{ Label = 'in a run with --debug'; Arguments = '-DebugMode' }
            @{ Label = 'for --list, on standard error'; Arguments = '-List' }
            @{ Label = 'for --list with --debug'; Arguments = '-List -DebugMode' }
        ) {
            $run = Invoke-TestFake (New-TestInstall -FailingSearch) $Arguments
            $run.ExitCode | Should -Be 1
            $shown = $run.Out + "`n" + $run.Err
            # The words arrive, with a space where a mark was.
            $shown | Should -Match 'substitute +failure +with +\[2J marks'
            $shown.IndexOf([char]0x202E) | Should -Be -1
            $shown.IndexOf([char]0x200B) | Should -Be -1
            $shown.Contains([string][char]27 + '[2J') | Should -BeFalse
            if ($Arguments -like '-List*') {
                $run.Out.Trim() | Should -BeNullOrEmpty -Because 'no JSON and no message reaches standard output'
                $run.Err | Should -Match 'sw uninstall failed'
            }
        }

        It 'UC-1 [W] exits 0 for --list with a JSON array in ASCII' -Skip:(-not $script:HostIsWindows) {
            $result = Invoke-TestChild -Arguments ('-File "' + $script:UninstallScript + '" -List')
            $result.ExitCode | Should -Be 0
            $text = $result.Out.Trim()
            $text | Should -Match '^\['
            $text | Should -Match '\]$'
            $text | Should -Not -Match '[^\x09\x0A\x0D\x20-\x7E]'
            { $null = ConvertFrom-Json -InputObject $text } | Should -Not -Throw
        }
    }
}
