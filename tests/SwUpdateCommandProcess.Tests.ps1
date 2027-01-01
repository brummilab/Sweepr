#Requires -Modules Pester
# bin/update.ps1 as a file: loading it, running it, its parameters, what it may call, stopping it and
# replacing its folder while the installer runs. The runs use a copy of the program whose network,
# start and folder functions are replaced; no request leaves the computer.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:UpdateFile = [System.IO.Path]::Combine($script:RepoRoot, 'bin', 'update.ps1')
    $script:HostExe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName

    # Why this file must not be run by a test, or ''. A file that fetches on its own would reach the
    # network and change the computer that runs the tests.
    function script:Get-SwUpdateProblem([string]$File) {
        if (-not [System.IO.File]::Exists($File)) { return 'is missing' }
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($File, [ref]$null, [ref]$errors)
        if (@($errors).Count) { return 'does not parse' }
        $main = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-SwUpdateMain' }, $true)
        if (-not $main) { return 'has no function Invoke-SwUpdateMain' }
        $foreign = $ast.Find({
                param($n)
                $n -is [System.Management.Automation.Language.CommandAst] -and
                $n.GetCommandName() -in 'Invoke-WebRequest', 'Invoke-RestMethod', 'iwr', 'irm', 'curl', 'wget', 'git', 'git.exe', 'Start-BitsTransfer', 'Start-Process', 'Invoke-Expression', 'iex'
            }, $true)
        if ($foreign) { return 'reaches the network or starts programs on its own' }
        ''
    }
    $problem = Get-SwUpdateProblem $script:UpdateFile
    if ($problem) { throw "bin/update.ps1 $problem, so no test runs it" }

    $script:Names = 'SWEEPR_DRY_RUN', 'SWEEPR_DEBUG', 'SWEEPR_DATA_DIR', 'SWEEPR_NO_OPLOG'
    $script:Saved = @{}
    foreach ($name in $script:Names) { $script:Saved[$name] = [System.Environment]::GetEnvironmentVariable($name) }
    [System.Environment]::SetEnvironmentVariable('SWEEPR_DRY_RUN', $null)
    [System.Environment]::SetEnvironmentVariable('SWEEPR_DEBUG', $null)
    [System.Environment]::SetEnvironmentVariable('SWEEPR_NO_OPLOG', '1')
    [System.Environment]::SetEnvironmentVariable('SWEEPR_DATA_DIR', [System.IO.Path]::Combine($TestDrive, 'data'))
    Add-Type -AssemblyName System.IO.Compression

    function script:P([string]$Base, [string]$Relative) {
        [System.IO.Path]::Combine($Base, $Relative.Replace('/', [System.IO.Path]::DirectorySeparatorChar))
    }
    function script:New-Dir([string]$Path) { $null = [System.IO.Directory]::CreateDirectory($Path); $Path }
    function script:Set-File([string]$Path, [string]$Text) {
        $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Text)
    }
    function script:Get-Sha([byte[]]$Bytes) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { ([System.BitConverter]::ToString($sha.ComputeHash($Bytes)) -replace '-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
    }
    function script:Quote([string]$Text) { "'" + $Text.Replace("'", "''") + "'" }

    function script:New-ZipBytes([System.Collections.IDictionary]$Entries) {
        $memory = New-Object System.IO.MemoryStream
        $archive = New-Object System.IO.Compression.ZipArchive($memory, [System.IO.Compression.ZipArchiveMode]::Create, $true)
        try {
            foreach ($name in $Entries.Keys) {
                $data = [System.Text.Encoding]::ASCII.GetBytes([string]$Entries[$name])
                $stream = $archive.CreateEntry($name).Open()
                try { $stream.Write($data, 0, $data.Length) }
                finally { $stream.Dispose() }
            }
        }
        finally { $archive.Dispose() }
        , $memory.ToArray()
    }

    # Writes an installation made of the files of this repository, with replaced functions, and the
    # release that it will be told about. Installer is what the started installer does.
    function script:New-Copy {
        param([string]$Installed = '1.0.0', [string]$Latest = '2.0.0', [string]$Installer = '0', [string]$Extra = '')

        $base = New-Dir ([System.IO.Path]::Combine($TestDrive, 'c' + [guid]::NewGuid().ToString('N').Substring(0, 8)))
        $root = New-Dir (P $base 'i')
        $temp = New-Dir (P $base 'l/Temp')
        $log = P $base 'log.txt'
        Set-File $log ''

        $names = New-Object System.Collections.Generic.List[string]
        foreach ($file in Get-ChildItem -LiteralPath (P $script:RepoRoot 'lib') -Recurse -Force -File -Filter '*.ps1') {
            $names.Add('lib/' + $file.FullName.Substring((P $script:RepoRoot 'lib').Length + 1).Replace('\', '/'))
        }
        $names.Add('bin/update.ps1')
        $names.Add('sweepr.ps1')
        foreach ($name in $names) {
            $target = P $root $name
            $null = New-Dir ([System.IO.Path]::GetDirectoryName($target))
            [System.IO.File]::Copy((P $script:RepoRoot $name), $target)
        }
        Set-File (P $root 'VERSION') "$Installed`n"

        $entries = [ordered]@{
            'install.ps1' = 'new installer'; 'sweepr.ps1' = 'new router'; 'VERSION' = "$Latest`n"
            'bin/analyze.exe' = 'MZ analyze'; 'bin/status.exe' = 'MZ status'
            'lib/setup/recovery.ps1' = 'recovery'; 'lib/setup/swap.ps1' = 'swap'
        }
        [byte[]]$zip = New-ZipBytes $entries
        $zipFile = P $base 'release.zip'
        [System.IO.File]::WriteAllBytes($zipFile, $zip)
        $sumsFile = P $base 'sums.txt'
        Set-File $sumsFile ((Get-Sha $zip) + "  sweepr-$Latest-x64.zip`n")
        $jsonFile = P $base 'releases.json'
        Set-File $jsonFile ('[{"tag_name":"V' + $Latest + '-windows","draft":false,"prerelease":false,"assets":[{"name":"SHA256SUMS.txt","state":"uploaded"},{"name":"sweepr-' + $Latest + '-x64.zip","state":"uploaded"}]}]')

        $release = @'

function Get-SwReleaseLocalFolder { __LOCAL__ }
function Get-SwReleaseSystemFolder { __SYSTEM__ }
function Invoke-SwReleaseRequest {
    param([string]$Address, [long]$MaximumBytes, [string]$OutFile)
    [System.IO.File]::AppendAllText(__LOG__, "ask $Address`n")
    if ($Address.EndsWith('per_page=100')) { $from = __JSON__ }
    elseif ($Address.EndsWith('/SHA256SUMS.txt')) { $from = __SUMS__ }
    else { $from = __ZIP__ }
    $bytes = [System.IO.File]::ReadAllBytes($from)
    if ($OutFile) { [System.IO.File]::WriteAllBytes($OutFile, $bytes); $bytes = $null }
    New-Object PSObject -Property @{ Status = 200; Location = $null; RateRemaining = $null; Bytes = $bytes }
}
function Start-SwReleaseProcess {
    param([string]$FilePath, [string]$CommandLine)
    [System.IO.File]::AppendAllText(__LOG__, "start $CommandLine`n")
    __INSTALLER__
}

'@
        $folder = @'

function Get-SwUninstallSessionType { 'Normal' }
function Get-SwSetupKnownFolder {
    param([string]$Name)
    if ($Name -eq 'LocalAppData') { return __LOCAL__ }
    [System.IO.Path]::Combine(__BASE__, 'k-' + $Name)
}

'@
        $values = @{
            '__LOCAL__' = (Quote (P $base 'l')); '__SYSTEM__' = (Quote (P $base 'sys')); '__LOG__' = (Quote $log); '__BASE__' = (Quote $base)
            '__JSON__' = (Quote $jsonFile); '__SUMS__' = (Quote $sumsFile); '__ZIP__' = (Quote $zipFile)
        }
        $release += $Extra + "`n"
        foreach ($key in $values.Keys) {
            $release = $release.Replace($key, $values[$key])
            $folder = $folder.Replace($key, $values[$key])
        }
        $release = $release.Replace('__INSTALLER__', $Installer.Replace('__ROOT__', (Quote $root)).Replace('__FLAG__', (Quote (P $base 'flag'))))

        $releaseFile = P $root 'lib/setup/release.ps1'
        $text = [System.IO.File]::ReadAllText($releaseFile)
        $mark = $text.IndexOf('# </release-functions>')
        if ($mark -lt 0) { throw 'lib/setup/release.ps1 has no end mark' }
        [System.IO.File]::WriteAllText($releaseFile, $text.Insert($mark, $release))
        [System.IO.File]::AppendAllText((P $root 'lib/setup/folder.ps1'), $folder)

        $list = [string[]]@(@($names) + 'VERSION')
        [System.Array]::Sort($list, [System.StringComparer]::Ordinal)
        $lines = foreach ($name in $list) { (Get-Sha ([System.IO.File]::ReadAllBytes((P $root $name)))) + '  ' + $name + "`n" }
        [System.IO.File]::WriteAllText((P $root 'sweepr-files.txt'), ($lines -join ''))

        @{ Base = $base; Root = $root; Temp = $temp; Log = $log; Update = (P $root 'bin/update.ps1') }
    }

    function script:Invoke-Host([string[]]$Arguments) {
        $start = New-Object System.Diagnostics.ProcessStartInfo
        $start.FileName = $script:HostExe
        $start.Arguments = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass ' + (@($Arguments | ForEach-Object { '"' + $_ + '"' }) -join ' ')
        $start.UseShellExecute = $false
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        $process = [System.Diagnostics.Process]::Start($start)
        $out = $process.StandardOutput.ReadToEndAsync()
        $err = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(120000)) { $process.Kill(); throw 'the run did not end' }
        [pscustomobject]@{ Code = $process.ExitCode; Text = (($out.Result + $err.Result) -replace '\x1B\[[0-9;]*[A-Za-z]', '') }
    }
    function script:Get-Left($Copy) { @(Get-ChildItem -LiteralPath $Copy.Temp -Recurse -Force) }
    function script:Get-Log($Copy) { [System.IO.File]::ReadAllText($Copy.Log) }
}

AfterAll {
    if ($script:Saved) {
        foreach ($name in $script:Names) { [System.Environment]::SetEnvironmentVariable($name, $script:Saved[$name]) }
    }
}

Describe 'bin/update.ps1 as a file' {
    AfterEach {
        [System.Environment]::SetEnvironmentVariable('SWEEPR_DRY_RUN', $null)
    }

    Context 'loading and running' {
        It '2.6 only defines functions when it is loaded' {
            $copy = New-Copy
            $driver = P $copy.Base 'load.ps1'
            Set-File $driver (". " + (Quote $copy.Update) + "`n'loaded ' + [bool](Get-Command Invoke-SwUpdateMain -CommandType Function)`n")
            $run = Invoke-Host '-File', $driver
            $run.Code | Should -Be 0
            $run.Text.Trim() | Should -BeExactly 'loaded True'
            Get-Log $copy | Should -BeExactly ''
            @(Get-Left $copy).Count | Should -Be 0
        }

        It 'LF-1 updates the folder above bin when it is run' {
            $copy = New-Copy
            $run = Invoke-Host '-File', $copy.Update
            $run.Code | Should -Be 0 -Because $run.Text
            $folder = [regex]::Match((Get-Log $copy), '(?m)^start .+ "-InstallDir" "([^"]+)" "-NoPrompt"$').Groups[1].Value
            # The end of the path only: a short name in TEMP is written out by the command.
            $end = [System.IO.Path]::Combine([System.IO.Path]::GetFileName($copy.Base), 'i')
            $folder.EndsWith($end, [System.StringComparison]::Ordinal) | Should -BeTrue -Because (Get-Log $copy)
            @(Get-Left $copy).Count | Should -Be 0
        }

        It '2.4 ends with exit code 0 when <Label>' -ForEach @(
            @{ Label = 'help is asked for'; Switch = '-ShowHelp'; DryRun = ''; Latest = '2.0.0' }
            @{ Label = 'help is asked for with -h'; Switch = '-h'; DryRun = ''; Latest = '2.0.0' }
            @{ Label = 'SWEEPR_DRY_RUN is set'; Switch = ''; DryRun = '1'; Latest = '2.0.0' }
            @{ Label = 'the version is current'; Switch = ''; DryRun = ''; Latest = '1.0.0' }
        ) {
            $copy = New-Copy -Latest $Latest
            if ($DryRun) { $env:SWEEPR_DRY_RUN = $DryRun }
            $arguments = @('-File', $copy.Update)
            if ($Switch) { $arguments += $Switch }
            $run = Invoke-Host $arguments
            $run.Code | Should -Be 0 -Because $run.Text
            Get-Log $copy | Should -Not -Match '(?m)^start '
            if ($Switch -or $DryRun) { Get-Log $copy | Should -BeExactly '' }
        }

        It '2.4 ends with exit code 1 when the installer ends with 3' {
            $copy = New-Copy -Installer '3'
            $run = Invoke-Host '-File', $copy.Update
            $run.Code | Should -Be 1 -Because $run.Text
            Get-Log $copy | Should -Match '(?m)^start '
        }

        It '2.4 ends with exit code 1 on an unexpected error and leaves no download' {
            $copy = New-Copy -Extra "function Start-SwReleaseInstaller { param(`$Folder, `$Arguments) throw 'boom' }"
            $run = Invoke-Host '-File', $copy.Update
            $run.Code | Should -Be 1 -Because $run.Text
            $run.Text | Should -Match 'Sweepr was not updated: boom'
            Get-Log $copy | Should -Not -Match '(?m)^start '
            @(Get-Left $copy).Count | Should -Be 0
        }

        It 'LF-4 accepts -d as the debug switch' {
            $copy = New-Copy -Latest '1.0.0'
            $run = Invoke-Host '-File', $copy.Update, '-d'
            $run.Code | Should -Be 0 -Because $run.Text
            $run.Text | Should -Match '\[DEBUG\]'
        }

        It '2.1 takes no stray word' {
            $copy = New-Copy
            $run = Invoke-Host '-File', $copy.Update, 'now'
            $run.Code | Should -Not -Be 0
            Get-Log $copy | Should -BeExactly ''
        }
    }

    Context 'while the installer runs' {
        It 'LB-12 loads nothing from the program folder once the installer runs' {
            # As a swap would: lib and bin are gone when the installer returns.
            $installer = '[System.IO.Directory]::Move([System.IO.Path]::Combine(__ROOT__, ''lib''), [System.IO.Path]::Combine(__ROOT__, ''lib-gone''));' +
            ' [System.IO.Directory]::Move([System.IO.Path]::Combine(__ROOT__, ''bin''), [System.IO.Path]::Combine(__ROOT__, ''bin-gone'')); 0'
            $copy = New-Copy -Installer $installer
            $run = Invoke-Host '-File', $copy.Update
            $run.Code | Should -Be 0 -Because $run.Text
            [System.IO.Directory]::Exists((P $copy.Root 'lib-gone')) | Should -BeTrue
            @(Get-Left $copy).Count | Should -Be 0
        }

        It 'LE-10 removes the download also when the run is stopped' {
            $copy = New-Copy -Installer '[System.IO.File]::WriteAllText(__FLAG__, ''x''); Start-Sleep -Seconds 60; 0'
            $runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
            $runspace.Open()
            $shell = [System.Management.Automation.PowerShell]::Create()
            try {
                $shell.Runspace = $runspace
                $null = $shell.AddScript(". $(Quote $copy.Update)`nInvoke-SwUpdateMain -Root $(Quote $copy.Root) -DebugMode:`$false -ShowHelp:`$false")
                $pending = $shell.BeginInvoke()
                $flag = P $copy.Base 'flag'
                $clock = [System.Diagnostics.Stopwatch]::StartNew()
                while (-not [System.IO.File]::Exists($flag) -and -not $pending.IsCompleted -and $clock.Elapsed.TotalSeconds -lt 60) { Start-Sleep -Milliseconds 100 }
                # ReadAll does not wait for the run to end; listing the stream would.
                [System.IO.File]::Exists($flag) | Should -BeTrue -Because (@($shell.Streams.Error.ReadAll()) -join '; ')
                @(Get-Left $copy).Count | Should -BeGreaterThan 0
                $shell.Stop()
            }
            finally {
                $shell.Dispose()
                $runspace.Dispose()
            }
            @(Get-Left $copy).Count | Should -Be 0
        }
    }

    Context 'the text of the file' {
        BeforeAll {
            $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:UpdateFile, [ref]$null, [ref]$null)
            $script:Commands = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))
            $script:Own = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { $_.Name })
        }

        It '2.1 takes DebugMode (d) and ShowHelp (h) as switches, and no other parameter' {
            $block = $script:Ast.ParamBlock
            $binding = @($block.Attributes | Where-Object { $_.TypeName.Name -eq 'CmdletBinding' })
            $binding.Count | Should -Be 1
            @($binding[0].NamedArguments | Where-Object { $_.ArgumentName -eq 'PositionalBinding' -and $_.Argument.Extent.Text -eq '$false' }).Count | Should -Be 1
            $found = foreach ($parameter in $block.Parameters) {
                $alias = @($parameter.Attributes | Where-Object { $_.TypeName.Name -eq 'Alias' } | ForEach-Object { $_.PositionalArguments.Value }) -join ','
                '{0}:{1}:{2}' -f $parameter.Name.VariablePath.UserPath, $parameter.StaticType.Name, $alias
            }
            @($found | Sort-Object) -join ' ' | Should -BeExactly 'DebugMode:SwitchParameter:d ShowHelp:SwitchParameter:h'
        }

        It '2.6 defines Invoke-SwUpdateMain with Root, DebugMode and ShowHelp' {
            $main = $script:Ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-SwUpdateMain' }, $true)
            $parameters = $main.Parameters
            if (-not $parameters) { $parameters = $main.Body.ParamBlock.Parameters }
            @($parameters | ForEach-Object { $_.Name.VariablePath.UserPath } | Sort-Object) -join ' ' | Should -BeExactly 'DebugMode Root ShowHelp'
        }

        It 'S-8 S-10 calls only functions of Sweepr and cmdlets that start nothing' {
            $allowed = @(
                'Join-Path', 'Split-Path', 'Test-Path', 'Get-Location', 'Set-StrictMode', 'Write-Host', 'Write-Output', 'Write-Warning',
                'Write-Error', 'Out-Null', 'Out-String', 'New-Object', 'Where-Object', 'ForEach-Object', 'Select-Object', 'Sort-Object',
                'Measure-Object', 'Get-Command', 'Get-Variable', 'Add-Type'
            )
            $refused = foreach ($command in $script:Commands) {
                $name = $command.GetCommandName()
                if ($command.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot) {
                    # Loading a module of Sweepr.
                    if ($command.Extent.Text -match '\.ps1\b') { continue }
                }
                elseif ($command.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Ampersand) {
                    if ($command.CommandElements[0] -is [System.Management.Automation.Language.ScriptBlockExpressionAst]) { continue }
                }
                elseif ($script:Own -contains $name -or $name -match '\A[A-Za-z]+-Sw[A-Za-z]+\z' -or $allowed -contains $name) { continue }
                $command.Extent.Text
            }
            @($refused) -join "`n" | Should -BeExactly ''
        }

        It 'S-8 S-10 uses no .NET type for the network or for processes' {
            $types = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.TypeExpressionAst] -or $n -is [System.Management.Automation.Language.TypeConstraintAst] }, $true) |
                    ForEach-Object { $_.TypeName.FullName })
            @($types | Where-Object { $_ -match 'Net\.|WebRequest|WebClient|HttpClient|Socket|Diagnostics\.Process' }) -join ' ' | Should -BeExactly ''
            @($script:Commands | Where-Object { $_.Extent.Text -match 'New-Object\s+.*(System\.)?Net\.|Diagnostics\.Process' }).Count | Should -Be 0
        }

        It 'S-5 deletes nothing itself' {
            @($script:Commands | Where-Object { $_.GetCommandName() -in 'Remove-Item', 'ri', 'rm', 'del', 'rmdir', 'rd', 'erase', 'Clear-Content' }).Count | Should -Be 0
            $calls = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true) |
                    Where-Object { $_.Member.Extent.Text -match '\A(Delete|DeleteDirectory|DeleteFile)\z' })
            $calls.Count | Should -Be 0
        }

        It 'S-3 takes nothing from another environment variable' {
            $variables = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] }, $true))
            $env = @($variables | Where-Object { $_.VariablePath.DriveName -eq 'env' } | ForEach-Object { $_.VariablePath.UserPath -replace '\Aenv:', '' } |
                    Where-Object { $_ -notin 'SWEEPR_DRY_RUN', 'SWEEPR_COMPONENTS', 'SWEEPR_DATA_DIR', 'SWEEPR_NO_OPLOG' })
            $env -join ' ' | Should -BeExactly ''
            @($variables | Where-Object { $_.VariablePath.UserPath -eq 'HOME' }).Count | Should -Be 0
            $members = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true) |
                    Where-Object { $_.Member.Extent.Text -in 'GetEnvironmentVariable', 'GetEnvironmentVariables', 'ExpandEnvironmentVariables', 'GetTempPath', 'GetTempFileName', 'GetFolderPath' })
            $members.Count | Should -Be 0
            $script:Ast.Extent.Text | Should -Not -Match '(?i)\benv:(?![A-Za-z_])|Get-SwBaseEnv'
        }

        It '2.6 is ASCII, or UTF-8 with a byte order mark' {
            $bytes = [System.IO.File]::ReadAllBytes($script:UpdateFile)
            $marked = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
            if (-not $marked) { @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0 }
        }
    }
}
