# Sweepr - tests for bin\remove.ps1, the command behind sw remove: its parameters, the folder it removes and what it
# passes to Invoke-SwSetupRemoveMain. The removal itself has its own tests.
#
# The command runs in a process of its own from a copy below TestDrive whose lib\setup\removal.ps1 only records the
# call. It is used only when its syntax tree shows a call of Invoke-SwSetupRemoveMain.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Command = [System.IO.Path]::Combine($script:RepoRoot, 'bin', 'remove.ps1')
    $script:LibFolder = [System.IO.Path]::Combine($script:RepoRoot, 'lib')
    $script:Shell = (Get-Process -Id $PID).Path
    $script:Variables = @('SWEEPR_DRY_RUN', 'SWEEPR_COMPONENTS', 'SWEEPR_DATA_DIR', 'SWEEPR_NO_OPLOG')
    $script:NewCommand = $false
    $script:Ast = $null
    $script:Tokens = $null
    if ([System.IO.File]::Exists($script:Command)) {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Command, [ref]$tokens, [ref]$errors)
        $calls = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Invoke-SwSetupRemoveMain' }, $true)
        if (@($errors).Count -eq 0 -and @($calls).Count -gt 0) {
            $script:NewCommand = $true
            $script:Ast = $ast
            $script:Tokens = $tokens
        }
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

    # A program folder whose removal only writes down what it was asked to do.
    function script:New-Program([int]$Code = 0, [string]$Session = 'Normal') {
        $root = Join-Path $script:Case.Work 'p'
        $null = [System.IO.Directory]::CreateDirectory((Join-Path $root 'bin'))
        [System.IO.File]::Copy($script:Command, (Get-PathBelow $root 'bin/remove.ps1'), $true)
        foreach ($file in [System.IO.Directory]::GetFiles($script:LibFolder, '*.ps1', [System.IO.SearchOption]::AllDirectories)) {
            $to = Join-Path $root ('lib' + $file.Substring($script:LibFolder.Length))
            $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($to))
            [System.IO.File]::Copy($file, $to, $true)
        }
        Add-File $root 'VERSION' '0.2.0'
        Add-File $root 'sweepr.ps1' '# router'

        $work = $script:Case.Work
        $known = @('Profile', 'LocalAppData', 'RoamingAppData', 'Desktop', 'Documents', 'StartMenuPrograms', 'System', 'Windows', 'ProgramFiles', 'ProgramFilesX86', 'ProgramData')
        $table = ($known | ForEach-Object { "$_ = " + (ConvertTo-Literal (Join-Path $work $_)) }) -join '; '
        [System.IO.File]::AppendAllText((Get-PathBelow $root 'lib/setup/folder.ps1'), "`r`nfunction Get-SwSetupKnownFolder { param([string]`$Name) (@{ $table })[`$Name] }`r`n")
        [System.IO.File]::AppendAllText((Get-PathBelow $root 'lib/uninstall/inventory.ps1'), "`r`nfunction Get-SwUninstallSessionType { '$Session' }`r`n")
        $log = ConvertTo-Literal (Join-Path $work 'calls.log')
        Add-File $root 'lib/setup/removal.ps1' @"
. (Join-Path `$PSScriptRoot 'folder.ps1')
. (Join-Path `$PSScriptRoot 'integration.ps1')
function Invoke-SwSetupRemoveMain {
    param([string]`$Root, [bool]`$DryRun)
    [System.IO.File]::AppendAllText($log, "`$Root|`$DryRun|`$env:SWEEPR_DRY_RUN``n")
    return $Code
}
"@
        return $root
    }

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
            throw 'the command did not end'
        }
        $text = ($outputTask.Result + "`n" + $errorTask.Result) -replace '\x1B\[[0-9;]*[A-Za-z]', ''
        return [pscustomobject]@{ Code = $process.ExitCode; Output = $outputTask.Result; Errors = $errorTask.Result; Text = $text }
    }
    function script:Invoke-Remove([string]$Root, [string]$Words = '', [hashtable]$Environment = @{}) {
        return Start-Shell ('-File "' + (Get-PathBelow $Root 'bin/remove.ps1') + '" ' + $Words) $Environment
    }
    function script:Read-Calls {
        $path = Join-Path $script:Case.Work 'calls.log'
        if (-not [System.IO.File]::Exists($path)) { return }
        return [System.IO.File]::ReadAllText($path).TrimEnd("`n").Split("`n")
    }

    function script:Initialize-Case {
        if (-not $script:NewCommand) { throw 'bin\remove.ps1 does not call Invoke-SwSetupRemoveMain: it is not started' }
        $work = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $null = [System.IO.Directory]::CreateDirectory($work)
        $work = [System.IO.Path]::GetFullPath($work)
        $script:Case = @{ Work = $work }
    }
}

Describe 'Remove command' {
    BeforeEach { Initialize-Case }

    It 'LD-1 removes the folder above bin, once and for real' {
        $root = New-Program
        $result = Invoke-Remove $root
        $result.Code | Should -Be 0 -Because $result.Text
        $result.Errors.Trim() | Should -BeExactly ''
        @(Read-Calls) | Should -BeExactly @($root + '|False|')
    }

    It 'LD-1 ends with the exit code <Code> of the removal' -ForEach @(@{ Code = 1 }, @{ Code = 0 }) {
        $root = New-Program -Code $Code
        (Invoke-Remove $root).Code | Should -Be $Code
        @(Read-Calls).Count | Should -Be 1
    }

    It 'S-17 asks the removal for a preview with <Word>' -ForEach @(@{ Word = '-DryRun' }, @{ Word = '-dry-run' }) {
        $root = New-Program
        $result = Invoke-Remove $root $Word
        $result.Code | Should -Be 0 -Because $result.Text
        @(Read-Calls) | Should -BeExactly @($root + '|True|')
    }

    It 'S-17 hands a preview to the removal while SWEEPR_DRY_RUN is <Value>' -ForEach @(@{ Value = '1' }, @{ Value = 'vielleicht' }) {
        $root = New-Program
        $result = Invoke-Remove $root '' @{ SWEEPR_DRY_RUN = $Value }
        $result.Code | Should -Be 0 -Because $result.Text
        # The removal previews for -DryRun and for the variable; one of the two must reach it.
        $call = @(Read-Calls)
        $call.Count | Should -Be 1
        $call[0] | Should -Match ('\|(True\|.*|False\|' + $Value + ')$')
    }

    It 'LD-1 does not preview while SWEEPR_DRY_RUN is 0' {
        $root = New-Program
        $null = Invoke-Remove $root '' @{ SWEEPR_DRY_RUN = '0' }
        @(Read-Calls) | Should -BeExactly @($root + '|False|0')
    }

    It 'LC-1 shows help for <Word> and removes nothing' -ForEach @(@{ Word = '-ShowHelp' }, @{ Word = '-h' }) {
        $root = New-Program
        $result = Invoke-Remove $root $Word
        $result.Code | Should -Be 0 -Because $result.Text
        $result.Text | Should -Match 'sw remove'
        $result.Text | Should -Match '--dry-run'
        @(Read-Calls).Count | Should -Be 0
    }

    It 'LC-1 shows help before the session and SWEEPR_DRY_RUN matter' {
        $root = New-Program -Session 'ElevatedByUac'
        $result = Invoke-Remove $root '-ShowHelp -DryRun' @{ SWEEPR_DRY_RUN = '1' }
        $result.Code | Should -Be 0 -Because $result.Text
        $result.Text | Should -Match 'sw remove'
        $result.Text | Should -Not -Match 'administrator rights'
        @(Read-Calls).Count | Should -Be 0
    }

    It 'LD-1 refuses <Label> and removes nothing' -ForEach @(
        @{ Label = 'a folder'; Words = 'C:\Users\Example\sweepr' }
        @{ Label = 'a parameter for the folder'; Words = '-InstallDir C:\Users\Example\sweepr' }
        @{ Label = 'an unknown switch'; Words = '-Force' }
    ) {
        $root = New-Program
        (Invoke-Remove $root $Words).Code | Should -Not -Be 0
        @(Read-Calls).Count | Should -Be 0
    }

    It 'LC-1 runs nothing when dot-sourced' {
        $root = New-Program
        $code = "`$ProgressPreference = 'SilentlyContinue'`n. $(ConvertTo-Literal (Get-PathBelow $root 'bin/remove.ps1'))`n'loaded'"
        $result = Start-Shell ('-EncodedCommand ' + [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($code)))
        $result.Output.Trim() | Should -BeExactly 'loaded'
        @(Read-Calls).Count | Should -Be 0
    }
}

Describe 'Remove command: the file' {
    BeforeEach { Initialize-Case }

    It 'LC-1 declares the switches DryRun and ShowHelp with their short names and nothing else' {
        $common = @([System.Management.Automation.PSCmdlet]::CommonParameters)
        $parameters = @((Get-Command -Name $script:Command).Parameters.Values | Where-Object { $common -notcontains $_.Name })
        @($parameters.Name | Sort-Object) | Should -Be @('DryRun', 'ShowHelp')
        foreach ($parameter in $parameters) { $parameter.ParameterType | Should -Be ([switch]) }
        @($parameters | Where-Object Name -EQ 'DryRun').Aliases | Should -Contain 'dry-run'
        @($parameters | Where-Object Name -EQ 'ShowHelp').Aliases | Should -Contain 'h'
        $binding = @($script:Ast.ParamBlock.Attributes | Where-Object { $_.TypeName.Name -eq 'CmdletBinding' })
        $binding.Count | Should -Be 1
        $binding[0].NamedArguments.Extent.Text | Should -Match 'PositionalBinding\s*=\s*\$false'
    }

    It 'S-5 deletes nothing and writes nothing itself' {
        $commands = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() })
        @($commands | Where-Object { $_ -match '^(Remove-Item|ri|rm|rmdir|rd|del|erase|Move-Item|Set-Content|Set-ItemProperty|Remove-ItemProperty|Start-Process|Stop-Process)$' }) | Should -BeNullOrEmpty
        $members = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true) | ForEach-Object { [string]$_.Member.Value })
        @($members | Where-Object { $_ -match '^(Delete|Move|Kill|SetValue|DeleteValue|Write\w+)$' }) | Should -BeNullOrEmpty
    }

    It 'S-3 reads no environment variable but the ones of Sweepr' {
        $variables = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] }, $true) | ForEach-Object { $_.VariablePath.UserPath })
        @($variables | Where-Object { $_ -eq 'HOME' -or ($_ -like 'env:*' -and $_ -notmatch '^env:(SWEEPR_DRY_RUN|SWEEPR_NO_OPLOG|SWEEPR_DATA_DIR)$') }) | Should -BeNullOrEmpty
    }

    It 'LC-1 is ASCII or UTF-8 with a byte order mark' {
        $bytes = [System.IO.File]::ReadAllBytes($script:Command)
        $marked = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
        ($marked -or @($bytes | Where-Object { $_ -gt 127 }).Count -eq 0) | Should -BeTrue
    }
}
