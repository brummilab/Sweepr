#Requires -Modules Pester
# quick-install.ps1: its text, what the one-liner fetches and starts, and that it leaves the session
# of the user as it found it. Every run uses a copy in TestDrive whose network, registry and start
# functions are replaced, in a process of its own; no request leaves the computer.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:QuickFile = [System.IO.Path]::Combine($script:RepoRoot, 'quick-install.ps1')
    $script:ReleaseFile = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'release.ps1')
    $script:HostExe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName

    function script:Test-Inside($Node, [string]$Function) {
        for ($parent = $Node.Parent; $parent; $parent = $parent.Parent) {
            if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $parent.Name -eq $Function) { return $true }
        }
        $false
    }

    # Why this file must not be run by a test, or ''. A file that fetches outside the one function the
    # tests replace would reach the network and change the computer that runs the tests.
    function script:Get-SwQuickProblem([string]$File) {
        if (-not [System.IO.File]::Exists($File)) { return 'is missing' }
        $text = [System.IO.File]::ReadAllText($File)
        if ($text -notmatch '(?m)^# <release-functions>\r?$' -or $text -notmatch '(?m)^# </release-functions>\r?$') { return 'does not hold the release functions between their marks' }
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($File, [ref]$null, [ref]$errors)
        if (@($errors).Count) { return 'does not parse' }
        foreach ($name in 'Invoke-SwReleaseRequest', 'Start-SwReleaseProcess', 'Get-SwReleasePackage') {
            if (-not $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)) { return "has no function $name" }
        }
        $foreign = $ast.Find({
                param($n)
                $n -is [System.Management.Automation.Language.CommandAst] -and
                $n.GetCommandName() -in 'Invoke-WebRequest', 'Invoke-RestMethod', 'iwr', 'irm', 'curl', 'wget', 'git', 'git.exe', 'Start-BitsTransfer', 'Start-Process', 'Invoke-Expression', 'iex'
            }, $true)
        if ($foreign) { return 'reaches the network or starts programs on its own' }
        $types = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.TypeExpressionAst] -or $n -is [System.Management.Automation.Language.TypeConstraintAst] }, $true)
        foreach ($type in $types) {
            if ($type.TypeName.FullName -match 'WebClient|HttpClient|TcpClient|Sockets') { return 'reaches the network on its own' }
            if ($type.TypeName.FullName -match 'WebRequest' -and -not (Test-Inside $type 'Invoke-SwReleaseRequest')) { return 'reaches the network on its own' }
        }
        ''
    }
    $problem = Get-SwQuickProblem $script:QuickFile
    if ($problem) { throw "quick-install.ps1 $problem, so no test runs it" }

    $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:QuickFile, [ref]$null, [ref]$null)
    Add-Type -AssemblyName System.IO.Compression

    $script:Api = 'https://api.github.com/repos/brummilab/sweepr/releases?per_page=100'
    $script:M3 = 'SWEEPR_DRY_RUN is set: nothing was downloaded, installed or changed.'
    $script:M4 = 'There is no Sweepr release yet. Nothing was installed. See https://github.com/brummilab/sweepr/releases'

    function script:P([string]$Base, [string]$Relative) {
        [System.IO.Path]::Combine($Base, $Relative.Replace('/', [System.IO.Path]::DirectorySeparatorChar))
    }
    function script:New-Dir([string]$Path) { $null = [System.IO.Directory]::CreateDirectory($Path); $Path }
    function script:Quote([string]$Text) { "'" + $Text.Replace("'", "''") + "'" }
    function script:Get-Sha([byte[]]$Bytes) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { ([System.BitConverter]::ToString($sha.ComputeHash($Bytes)) -replace '-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
    }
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
    function script:Get-Address([string]$Name) { "https://github.com/brummilab/sweepr/releases/download/v2.0.0/$Name" }

    # A copy of quick-install.ps1 with replaced functions in front of the end mark, and the answers
    # it will get. Installer is what the started installer does.
    function script:New-Case {
        param(
            [string]$Installer = '0', [string]$Name = 'quick-install.ps1', [switch]$OtherSystem,
            [switch]$Administrator, [int]$Lua = 1, [switch]$NoRegistry, [string]$Release = 'good', [string]$Extra = ''
        )

        $base = New-Dir ([System.IO.Path]::Combine($TestDrive, 'q' + [guid]::NewGuid().ToString('N').Substring(0, 8)))
        $temp = New-Dir (P $base 'l/Temp')
        $log = P $base 'log.txt'
        [System.IO.File]::WriteAllText($log, '')

        $entries = [ordered]@{
            'install.ps1' = 'new installer'; 'sweepr.ps1' = 'new router'; 'VERSION' = "2.0.0`n"
            'bin/analyze.exe' = 'MZ analyze'; 'bin/status.exe' = 'MZ status'
            'lib/setup/recovery.ps1' = 'recovery'; 'lib/setup/swap.ps1' = 'swap'
        }
        if ($Release -eq 'badentry') { $entries['../x'] = 'x' }
        [byte[]]$zip = New-ZipBytes $entries
        $sum = Get-Sha $zip
        if ($Release -eq 'checksum') { $sum = '0' * 64 }
        $json = '[{"tag_name":"v2.0.0","draft":false,"prerelease":false,"assets":[{"name":"SHA256SUMS.txt","state":"uploaded"},{"name":"sweepr-2.0.0-x64.zip","state":"uploaded"}]}]'
        if ($Release -eq 'oldname') { $json = $json.Replace('"v2.0.0"', '"V2.0.0-windows"') }
        if ($Release -eq 'none') { $json = '[]' }
        if ($Release -eq 'notalist') { $json = '{"message":"x"}' }
        if ($Release -eq 'incomplete') { $json = '[{"tag_name":"v2.0.0","draft":false,"prerelease":false,"assets":[]}]' }
        $jsonFile = P $base 'releases.json'
        $sumsFile = P $base 'sums.txt'
        $zipFile = P $base 'release.zip'
        [System.IO.File]::WriteAllText($jsonFile, $json)
        [System.IO.File]::WriteAllText($sumsFile, "$sum  sweepr-2.0.0-x64.zip`n")
        [System.IO.File]::WriteAllBytes($zipFile, $zip)

        $api = "$($script:Api)|200||$jsonFile"
        if ($Release -eq 'network') { $api = "$($script:Api)|error||" }
        if ($Release -eq 'ratelimit') { $api = "$($script:Api)|429||" }
        if ($Release -eq 'status') { $api = "$($script:Api)|500||" }
        $zipLine = "$(Get-Address 'sweepr-2.0.0-x64.zip')|200||$zipFile"
        if ($Release -eq 'redirect') { $zipLine = "$(Get-Address 'sweepr-2.0.0-x64.zip')|302|https://evil.test/x?sig=geheim|" }
        $table = P $base 'answers.txt'
        [System.IO.File]::WriteAllLines($table, [string[]]@($api, "$(Get-Address 'SHA256SUMS.txt')|200||$sumsFile", $zipLine))

        $stubs = @'

function Test-SwReleaseWindows { __WINDOWS__ }
function Get-SwReleaseToken { New-Object PSObject -Property @{ IsAdministrator = __ADMIN__; Sid = 'S-1-5-21-1000-1000-1000-1001' } }
function Read-SwReleaseRegistry {
    param([string]$Hive, [string]$Path, [string]$Name)
    if (__BROKEN__) { throw 'the registry cannot be read' }
    if ($Name -eq 'EnableLUA') { return __LUA__ }
    if ($Name -eq 'Local AppData') { return __LOCAL__ }
    $null
}
function Get-SwReleaseSystemFolder { __SYSTEM__ }
function Invoke-SwReleaseRequest {
    param([string]$Address, [long]$MaximumBytes, [string]$OutFile)
    [System.IO.File]::AppendAllText(__LOG__, "ask $MaximumBytes $Address`n")
    foreach ($line in [System.IO.File]::ReadAllLines(__TABLE__)) {
        $part = $line.Split('|')
        if (-not [string]::Equals($part[0], $Address, [System.StringComparison]::Ordinal)) { continue }
        if ($part[1] -eq 'error') { throw 'The connection was closed' }
        $bytes = $null
        if ($part[1] -eq '200') {
            $bytes = [System.IO.File]::ReadAllBytes($part[3])
            if ($OutFile) { [System.IO.File]::WriteAllBytes($OutFile, $bytes); $bytes = $null }
        }
        $location = $null
        if ($part[2]) { $location = $part[2] }
        return New-Object PSObject -Property @{ Status = [int]$part[1]; Location = $location; RateRemaining = $null; Bytes = $bytes }
    }
    throw "no answer is prepared for $Address"
}
function Start-SwReleaseProcess {
    param([string]$FilePath, [string]$CommandLine)
    $installer = [regex]::Match($CommandLine, '-File "([^"]*)"').Groups[1].Value
    [System.IO.File]::AppendAllText(__LOG__, "file $FilePath`nline $CommandLine`ninstaller $([System.IO.File]::ReadAllText($installer))`n")
    Write-Host 'INSTALLER-RAN'
    __INSTALLER__
}

'@
        $values = @{
            '__WINDOWS__' = @('$true', '$false')[[int][bool]$OtherSystem]
            '__ADMIN__'   = @('$false', '$true')[[int][bool]$Administrator]
            '__BROKEN__'  = @('$false', '$true')[[int][bool]$NoRegistry]
            '__LUA__'     = [string]$Lua
            '__LOCAL__'   = Quote (P $base 'l')
            '__SYSTEM__'  = Quote (P $base 'sys')
            '__LOG__'     = Quote $log
            '__TABLE__'   = Quote $table
        }
        $stubs += $Extra + "`n"
        foreach ($key in $values.Keys) { $stubs = $stubs.Replace($key, $values[$key]) }
        $stubs = $stubs.Replace('__INSTALLER__', $Installer.Replace('__FLAG__', (Quote (P $base 'flag'))))

        $text = [System.IO.File]::ReadAllText($script:QuickFile)
        $mark = [regex]::Match($text, '(?m)^# </release-functions>\r?$')
        $copy = P $base $Name
        [System.IO.File]::WriteAllText($copy, $text.Insert($mark.Index, $stubs))
        @{ Base = $base; Temp = $temp; Log = $log; Copy = $copy; System = (P $base 'sys') }
    }

    function script:Get-Log($Case) { [System.IO.File]::ReadAllText($Case.Log) }
    function script:Get-Asked($Case) { @([regex]::Matches((Get-Log $Case), '(?m)^ask \d+ (\S+)$') | ForEach-Object { $_.Groups[1].Value }) }
    function script:Get-Lines($Case) { @([regex]::Matches((Get-Log $Case), '(?m)^line (.+)$') | ForEach-Object { $_.Groups[1].Value }) }
    function script:Get-Left($Case) { @(Get-ChildItem -LiteralPath $Case.Temp -Recurse -Force) }
    # The end of the installer's command line; backslashes before the closing quote are doubled.
    function script:Get-Tail([string]$Folder) { 'install.ps1" "-InstallDir" "' + ($Folder -replace '(\\+)\z', '$1$1') + '"' }
    function script:Said([string]$Message) { '(?m)(^|[^\w''])' + [regex]::Escape($Message) + '[ \t]*$' }

    function script:Invoke-Host([string]$Arguments, [hashtable]$Environment = @{}, [string]$Folder) {
        $start = New-Object System.Diagnostics.ProcessStartInfo
        $start.FileName = $script:HostExe
        $start.Arguments = '-NoLogo -NoProfile -OutputFormat Text -ExecutionPolicy Bypass ' + $Arguments
        $start.UseShellExecute = $false
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        $start.WorkingDirectory = $Folder
        foreach ($name in 'SWEEPR_DRY_RUN', 'SWEEPR_COMPONENTS', 'SWEEPR_DATA_DIR', 'SWEEPR_DEBUG', 'SWEEPR_NO_OPLOG') { $start.EnvironmentVariables.Remove($name) }
        # Removed first: where names differ in case, both spellings would stand side by side.
        foreach ($name in 'http_proxy', 'https_proxy', 'all_proxy') { $start.EnvironmentVariables.Remove($name) }
        # Nothing asks the network; should anything try, it meets a closed port.
        foreach ($name in 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY') { $start.EnvironmentVariables[$name] = 'http://127.0.0.1:9' }
        foreach ($name in $Environment.Keys) { $start.EnvironmentVariables[$name] = $Environment[$name] }
        $process = [System.Diagnostics.Process]::Start($start)
        $out = $process.StandardOutput.ReadToEndAsync()
        $err = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(120000)) { $process.Kill(); throw 'the run did not end' }
        [pscustomobject]@{ Exit = $process.ExitCode; Text = (($out.Result + "`n" + $err.Result) -replace '\x1B\[[0-9;]*[A-Za-z]', '' -replace "`r", '') }
    }

    # Runs the copy from a session that notes its own state before and after. How says in which way:
    # as text through iex, as a script block, inside a function of the user, or as a file.
    function script:Invoke-Quick {
        param($Case, [string]$How = 'iex', [string]$Prepare = '', [string]$Arguments = '', [hashtable]$Environment = @{})

        $invocation = switch ($How) {
            'iex' { 'Invoke-Expression $wrapText' }
            'try' { 'try { Invoke-Expression $wrapText } catch { Write-Host "WRAP-THREW $($_.Exception.Message)" }' }
            'block' { "& ([scriptblock]::Create(`$wrapText)) $Arguments" }
            'file' { "& $(Quote $Case.Copy) $Arguments" }
            'function' { 'Invoke-WrapCaller' }
        }
        $wrapper = @'
[System.Net.WebRequest]::DefaultWebProxy = New-Object System.Net.WebProxy('http://127.0.0.1:9')
Import-Module Microsoft.PowerShell.Management, Microsoft.PowerShell.Utility, Microsoft.PowerShell.Security
Set-Location -LiteralPath __LOCATION__
[System.Environment]::CurrentDirectory = __PROCESS__
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls11
__PREPARE__
$wrapText = [System.IO.File]::ReadAllText(__COPY__)
$wrapSkip = '?', '^', '$', '_', 'args', 'Error', 'input', 'LASTEXITCODE', 'MyInvocation', 'PSItem', 'PSBoundParameters', 'PSCommandPath', 'PSScriptRoot', 'StackTrace', 'PSCmdlet', 'PWD'

function Get-WrapState {
    # Names are kept apart by case, as the environment does outside Windows.
    $state = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::Ordinal)
    foreach ($item in Get-ChildItem function:) { if (-not $item.ModuleName) { $state['function ' + $item.Name] = $item.Definition } }
    foreach ($item in Get-Alias) { if (-not $item.ModuleName) { $state['alias ' + $item.Name] = $item.Definition } }
    foreach ($item in Get-ChildItem env:) { $state['environment ' + $item.Name] = $item.Value }
    foreach ($item in Get-Variable -Scope Global) {
        if ($wrapSkip -contains $item.Name -or $item.Name -like 'wrap*') { continue }
        $state['variable ' + $item.Name] = [string]$item.Value
    }
    $state['location'] = (Get-Location).Path
    $state['location stack'] = [string]@(Get-Location -Stack).Count
    $state['TLS'] = [string][System.Net.ServicePointManager]::SecurityProtocol
    $state['strict mode'] = & {
        $a = 'off'; try { $null = $wrapNeverSet } catch { $a = 'on' }
        $b = 'off'; try { $null = 'x'.NoSuchProperty } catch { $b = 'on' }
        $c = 'off'; try { $null = @(1)[5] } catch { $c = 'on' }
        "$a $b $c"
    }
    $state
}

function Invoke-WrapCaller {
    $InstallDir = 'folder of the caller'
    $wrapBeforeLocal = @(Get-Variable -Scope 0 | ForEach-Object { $_.Name })
    Invoke-Expression $wrapText
    foreach ($item in Get-Variable -Scope 0) {
        if ($wrapBeforeLocal -contains $item.Name -or $wrapSkip -contains $item.Name -or $item.Name -like 'wrap*') { continue }
        Write-Host "WRAP-DIFF local variable $($item.Name)"
    }
    if ($InstallDir -cne 'folder of the caller') { Write-Host "WRAP-DIFF local InstallDir: $InstallDir" }
}

$global:LASTEXITCODE = 99
$wrapBefore = Get-WrapState
__INVOCATION__
$wrapAfter = Get-WrapState
foreach ($wrapKey in @(@($wrapBefore.Keys) + @($wrapAfter.Keys) | Sort-Object -Unique -CaseSensitive)) {
    if ($wrapBefore.ContainsKey($wrapKey) -and $wrapAfter.ContainsKey($wrapKey) -and $wrapBefore[$wrapKey] -ceq $wrapAfter[$wrapKey]) { continue }
    Write-Host ('WRAP-DIFF {0}: [{1}] -> [{2}]' -f $wrapKey, $wrapBefore[$wrapKey], $wrapAfter[$wrapKey])
}
Write-Host "WRAP-EXIT $global:LASTEXITCODE"
Write-Host 'WRAP-ALIVE'
'@
        $location = New-Dir (P $Case.Base 'here')
        $wrapper = $wrapper.Replace('__INVOCATION__', $invocation).Replace('__PREPARE__', $Prepare).Replace('__COPY__', (Quote $Case.Copy)).
            Replace('__LOCATION__', (Quote $location)).Replace('__PROCESS__', (Quote (New-Dir (P $Case.Base 'process'))))
        $wrapperFile = P $Case.Base 'wrapper.ps1'
        [System.IO.File]::WriteAllText($wrapperFile, $wrapper)
        # Dot-sourced as a script block, the session runs in the global scope, as at the prompt.
        $command = ". ([scriptblock]::Create([System.IO.File]::ReadAllText($(Quote $wrapperFile))))"
        # Not with -EncodedCommand: then Windows PowerShell writes its records as CLIXML to a redirected
        # error stream, whatever -OutputFormat says.
        $run = Invoke-Host "-Command `"$command`"" $Environment $Case.Base

        $code = $null
        if ($run.Text -match '(?m)^WRAP-EXIT (-?\d+)$') { $code = [int]$Matches[1] }
        [pscustomobject]@{
            Code    = $code
            Alive   = $run.Text -match '(?m)^WRAP-ALIVE$'
            Changed = @($run.Text -split "`n" | Where-Object { $_ -like 'WRAP-DIFF *' }) -join "`n"
            Text    = $run.Text
        }
    }

    # What a user may already have in the session under the names the one-liner uses.
    $script:Taken = @'
$SwReleaseSeconds = 'seconds of the user'
$InstallDir = 'folder of the user'
$Created = 'list of the user'
$release = 'release of the user'
$files = 'files of the user'
$code = 'code of the user'
function Invoke-SwReleaseRequest { 'request of the user' }
function Get-SwReleaseSession { 'session of the user' }
function Start-SwReleaseProcess { 'start of the user' }
function Remove-SwReleaseWork { 'removal of the user' }
'@
}

Describe 'quick-install.ps1 as text' {
    It 'LF-5 F-9 is pure ASCII without a byte order mark' {
        $bytes = [System.IO.File]::ReadAllBytes($script:QuickFile)
        @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }

    It 'LF-7 holds the release functions of lib/setup/release.ps1 character for character' {
        $blocks = foreach ($file in $script:QuickFile, $script:ReleaseFile) {
            $text = [System.IO.File]::ReadAllText($file).Replace("`r`n", "`n")
            @([regex]::Matches($text, '(?m)^# <release-functions>$')).Count | Should -Be 1
            @([regex]::Matches($text, '(?m)^# </release-functions>$')).Count | Should -Be 1
            $found = [regex]::Match($text, '(?ms)^# <release-functions>\n(.*?)^# </release-functions>$')
            $found.Success | Should -BeTrue
            $found.Groups[1].Value
        }
        $blocks[0] | Should -BeExactly $blocks[1]
    }

    It 'LF-5 loads no file and no module' {
        $commands = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))
        @($commands | Where-Object { $_.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot -or $_.GetCommandName() -eq 'Import-Module' }).Count | Should -Be 0
    }

    It 'LF-6 has one exit statement, reached only when run as quick-install.ps1' {
        $exits = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.ExitStatementAst] }, $true))
        $exits.Count | Should -Be 1
        $conditions = for ($parent = $exits[0].Parent; $parent; $parent = $parent.Parent) {
            if ($parent -is [System.Management.Automation.Language.IfStatementAst]) { $parent.Clauses | ForEach-Object { $_.Item1.Extent.Text } }
        }
        $conditions = @($conditions) -join ' '
        $conditions | Should -Match 'PSCommandPath'
        $conditions | Should -Match 'quick-install\.ps1'
    }

    It 'LE-2 compiles no code' {
        $calls = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Add-Type' }, $true))
        @($calls | Where-Object { $_.Extent.Text -notmatch '\AAdd-Type\s+-AssemblyName\s' } | ForEach-Object { $_.Extent.Text }) -join ' ' | Should -BeExactly ''
    }

    It 'S-10 starts programs only in Start-SwReleaseProcess' {
        $types = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.TypeExpressionAst] -or $n -is [System.Management.Automation.Language.TypeConstraintAst] }, $true) |
                Where-Object { $_.TypeName.FullName -match 'Diagnostics\.Process' -and -not (Test-Inside $_ 'Start-SwReleaseProcess') })
        $types.Count | Should -Be 0
        $commands = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))
        @($commands | Where-Object { $_.GetCommandName() -match '\.(exe|cmd|bat)\z|\A(cmd|powershell|pwsh|Invoke-Item|Start-Job)\z' }).Count | Should -Be 0
        @($commands | Where-Object {
                $_.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Ampersand -and
                $_.CommandElements[0] -is [System.Management.Automation.Language.StringConstantExpressionAst]
            }).Count | Should -Be 0
    }

    It 'S-5 deletes only in Remove-SwReleaseWork' {
        $commands = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))
        @($commands | Where-Object { $_.GetCommandName() -in 'Remove-Item', 'ri', 'rm', 'del', 'rmdir', 'rd', 'erase', 'Clear-Content' }).Count | Should -Be 0
        $calls = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true) |
                Where-Object { $_.Member.Extent.Text -match '\A(Delete|DeleteDirectory|DeleteFile)\z' -and -not (Test-Inside $_ 'Remove-SwReleaseWork') })
        $calls.Count | Should -Be 0
    }

    It 'S-3 takes nothing from another environment variable' {
        $env = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] -and $n.VariablePath.DriveName -eq 'env' }, $true) |
                ForEach-Object { $_.VariablePath.UserPath -replace '\Aenv:', '' } |
                Where-Object { $_ -notin 'SWEEPR_DRY_RUN', 'SWEEPR_COMPONENTS', 'SWEEPR_DATA_DIR', 'SWEEPR_NO_OPLOG' })
        $env -join ' ' | Should -BeExactly ''
        $members = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true) |
                Where-Object { $_.Member.Extent.Text -in 'GetEnvironmentVariables', 'ExpandEnvironmentVariables', 'GetTempPath', 'GetTempFileName', 'GetFolderPath' })
        $members.Count | Should -Be 0
    }
}

Describe 'the one-liner' {
    Context 'installing' {
        It 'LF-5 installs the latest release and starts its installer without arguments' {
            $case = New-Case
            $run = Invoke-Quick $case
            $run.Code | Should -Be 0 -Because $run.Text
            Get-Asked $case | Should -Be @($script:Api, (Get-Address 'SHA256SUMS.txt'), (Get-Address 'sweepr-2.0.0-x64.zip'))
            Get-Log $case | Should -Match ('(?m)^ask 5242880 ' + [regex]::Escape($script:Api) + '$')
            $lines = @(Get-Lines $case)
            $lines.Count | Should -Be 1
            $lines[0] | Should -MatchExactly ('\A-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + [regex]::Escape($case.Temp) + '[\\/]sweepr-[0-9a-f]{32}[\\/]files[\\/]install\.ps1"\z')
            Get-Log $case | Should -Match ('(?m)^file ' + [regex]::Escape([System.IO.Path]::Combine($case.System, 'WindowsPowerShell', 'v1.0', 'powershell.exe')) + '$')
            Get-Log $case | Should -Match '(?m)^installer new installer$'
            @(Get-Left $case).Count | Should -Be 0
        }

        # Text is what the user types after -InstallDir. The installer refuses names that end with a
        # dot or a space, which Windows drops when a path is normalized.
        It 'LF-5 passes -InstallDir <Label> to the installer character for character' -ForEach @(
            @{ Label = 'given in full'; Text = '{0}/tools/sw' }
            @{ Label = 'with a closing separator'; Text = '{0}/tools/sw/' }
            @{ Label = 'with dots in it'; Text = '{0}/tools/x/../sw' }
            @{ Label = 'given in full and ending with a dot'; Text = '{0}/tools/x.' }
            @{ Label = 'given in full and ending with a space'; Text = '{0}/tools/x ' }
            @{ Label = 'with space, ampersand and apostrophe'; Text = "{0}/My & Tom's" }
        ) {
            $case = New-Case
            $typed = $Text.Replace('{0}', $case.Base).Replace('/', [string][System.IO.Path]::DirectorySeparatorChar)
            $run = Invoke-Quick $case -How 'block' -Arguments ('-InstallDir ' + (Quote $typed))
            $run.Code | Should -Be 0 -Because $run.Text
            @(Get-Lines $case)[0].EndsWith((Get-Tail $typed), [System.StringComparison]::Ordinal) |
                Should -BeTrue -Because (Get-Log $case)
        }

        # The PowerShell location is the folder "here" of the case; the process is somewhere else.
        It 'LF-5 LA-3 puts the PowerShell location before a relative -InstallDir <Label> and changes nothing else' -ForEach @(
            @{ Label = 'of one name'; Text = 'sw' }
            @{ Label = 'ending with a dot'; Text = 'x.' }
            @{ Label = 'ending with a space'; Text = 'x ' }
            @{ Label = 'that leads out of the location'; Text = '../x' }
        ) {
            $case = New-Case
            $separator = [string][System.IO.Path]::DirectorySeparatorChar
            $typed = $Text.Replace('/', $separator)
            $run = Invoke-Quick $case -How 'block' -Arguments ('-InstallDir ' + (Quote $typed))
            $run.Code | Should -Be 0 -Because $run.Text
            $line = @(Get-Lines $case)[0]
            # As given to Set-Location, or written out where TEMP holds a short name.
            $here = P $case.Base 'here'
            $found = @($here, [System.IO.Path]::GetFullPath($here) | Where-Object {
                    $line.EndsWith((Get-Tail ($_ + $separator + $typed)), [System.StringComparison]::Ordinal)
                })
            $found.Count | Should -BeGreaterThan 0 -Because (Get-Log $case)
        }

        It 'takes -InstallDir when run as a file' {
            $case = New-Case
            $folder = P $case.Base 'tools'
            $run = Invoke-Quick $case -How 'file' -Arguments ('-InstallDir ' + (Quote $folder))
            $run.Code | Should -Be 0 -Because $run.Text
            @(Get-Lines $case)[0] | Should -Match ('"-InstallDir" "' + [regex]::Escape($folder) + '"$')
        }

        It 'LF-5 installs again over an installation of the same version' {
            $case = New-Case
            $folder = New-Dir (P $case.Base 'tools')
            [System.IO.File]::WriteAllText((P $folder 'VERSION'), "2.0.0`n")
            $run = Invoke-Quick $case -How 'block' -Arguments ('-InstallDir ' + (Quote $folder))
            $run.Code | Should -Be 0 -Because $run.Text
            @(Get-Lines $case).Count | Should -Be 1
        }

        It 'LE-2 installs in an elevated session without a split token' {
            $case = New-Case -Administrator -Lua 0
            $run = Invoke-Quick $case
            $run.Code | Should -Be 0 -Because $run.Text
            @(Get-Lines $case).Count | Should -Be 1
        }

        It 'ends with 1 when the installer ends with <Code>' -ForEach @(
            @{ Code = 1 }, @{ Code = 2 }, @{ Code = -1 }
        ) {
            $case = New-Case -Installer ([string]$Code)
            $run = Invoke-Quick $case
            $run.Code | Should -Be 1 -Because $run.Text
            @(Get-Left $case).Count | Should -Be 0
        }

        It 'LF-5 adds no message to an installer that ends with 3' {
            $case = New-Case -Installer '3'
            $run = Invoke-Quick $case
            $run.Code | Should -Be 1 -Because $run.Text
            $after = @($run.Text -split "`n")
            $from = [array]::IndexOf($after, 'INSTALLER-RAN')
            $from | Should -BeGreaterOrEqual 0 -Because $run.Text
            @($after[($from + 1)..($after.Count - 1)] | Where-Object { $_.Trim() -and $_ -notlike 'WRAP-*' }) -join "`n" | Should -BeExactly ''
            @(Get-Left $case).Count | Should -Be 0
        }

        It 'LE-8 creates nothing in the TEMP folder of the environment' {
            $case = New-Case
            $trap = New-Dir (P $case.Base 'trap')
            $run = Invoke-Quick $case -Environment @{ TEMP = $trap; TMP = $trap }
            $run.Code | Should -Be 0 -Because $run.Text
            @(Get-ChildItem -LiteralPath $trap -Force -Filter 'sweepr*').Count | Should -Be 0
            @(Get-Lines $case)[0] | Should -Match ([regex]::Escape($case.Temp))
        }

        It 'LE-10 removes the download also when the run is stopped' {
            $case = New-Case -Installer '[System.IO.File]::WriteAllText(__FLAG__, ''x''); Start-Sleep -Seconds 60; 0'
            $runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
            $runspace.Open()
            $shell = [System.Management.Automation.PowerShell]::Create()
            try {
                $shell.Runspace = $runspace
                $null = $shell.AddScript("Invoke-Expression ([System.IO.File]::ReadAllText($(Quote $case.Copy)))")
                $pending = $shell.BeginInvoke()
                $flag = P $case.Base 'flag'
                $clock = [System.Diagnostics.Stopwatch]::StartNew()
                while (-not [System.IO.File]::Exists($flag) -and -not $pending.IsCompleted -and $clock.Elapsed.TotalSeconds -lt 60) { Start-Sleep -Milliseconds 100 }
                # ReadAll does not wait for the run to end; listing the stream would.
                [System.IO.File]::Exists($flag) | Should -BeTrue -Because (@($shell.Streams.Error.ReadAll()) -join '; ')
                @(Get-Left $case).Count | Should -BeGreaterThan 0
                $shell.Stop()
            }
            finally {
                $shell.Dispose()
                $runspace.Dispose()
            }
            @(Get-Left $case).Count | Should -Be 0
        }
    }

    Context 'ending before the download' {
        It 'LF-5 refuses another system than Windows, also in a dry run' -ForEach @(
            @{ Environment = @{} }, @{ Environment = @{ SWEEPR_DRY_RUN = '1' } }
        ) {
            $case = New-Case -OtherSystem
            $run = Invoke-Quick $case -Environment $Environment
            $run.Code | Should -Be 1 -Because $run.Text
            $run.Text | Should -Match 'Windows'
            $run.Text | Should -Not -Match 'SWEEPR_DRY_RUN is set'
            @(Get-Asked $case).Count | Should -Be 0
        }

        It 'S-17 answers SWEEPR_DRY_RUN = <Value> with M-3, <Label>' -ForEach @(
            @{ Value = '1'; Label = 'in a normal session'; Administrator = $false }
            @{ Value = 'vielleicht'; Label = 'in a normal session'; Administrator = $false }
            @{ Value = '1'; Label = 'in an elevated session'; Administrator = $true }
        ) {
            $case = New-Case -Administrator:$Administrator
            $run = Invoke-Quick $case -Environment @{ SWEEPR_DRY_RUN = $Value }
            $run.Code | Should -Be 0 -Because $run.Text
            $run.Text | Should -Match (Said $script:M3)
            $run.Text | Should -Not -Match 'administrator rights'
            @(Get-Asked $case).Count | Should -Be 0
            @(Get-Left $case).Count | Should -Be 0
        }

        It 'takes SWEEPR_DRY_RUN = 0 as not set' {
            $case = New-Case
            $run = Invoke-Quick $case -Environment @{ SWEEPR_DRY_RUN = '0' }
            $run.Code | Should -Be 0 -Because $run.Text
            @(Get-Lines $case).Count | Should -Be 1
        }

        It 'S-14 LE-2 refuses <Label>' -ForEach @(
            @{ Label = 'a session elevated through UAC'; Options = @{ Administrator = $true }; Message = 'Sweepr is installed per user and does not need administrator rights. Open a normal PowerShell window and run this again. Nothing was changed.' }
            @{ Label = 'a session that cannot be judged'; Options = @{ Administrator = $true; NoRegistry = $true }; Message = 'Sweepr could not determine whether this session is elevated. Nothing was changed.' }
        ) {
            $case = New-Case @Options
            $run = Invoke-Quick $case
            $run.Code | Should -Be 1 -Because $run.Text
            $run.Text | Should -Match (Said $Message)
            @(Get-Asked $case).Count | Should -Be 0
            @(Get-Left $case).Count | Should -Be 0
        }
    }

    Context 'ending without an installation' {
        It 'LF-5 says M-4 without a release and creates no folder' {
            $case = New-Case -Release 'none'
            $run = Invoke-Quick $case
            $run.Code | Should -Be 1 -Because $run.Text
            $run.Text | Should -Match (Said $script:M4)
            $run.Text | Should -Not -Match 'Sweepr was not installed'
            @(Get-Asked $case).Count | Should -Be 1
            @(Get-Left $case).Count | Should -Be 0
        }

        It 'LF-5 reports <Label> with its own message' -ForEach @(
            @{ Label = 'a network error'; Release = 'network'; Pattern = '(?m)Cannot reach GitHub: The connection was closed\. Nothing was changed\.' }
            @{ Label = 'the rate limit'; Release = 'ratelimit'; Pattern = '(?m)GitHub refuses requests from this address for now \(rate limit\)\.' }
            @{ Label = 'status 500'; Release = 'status'; Pattern = '(?m)GitHub answered with status 500 for ' }
            @{ Label = 'an answer that is not a list'; Release = 'notalist'; Pattern = '(?m)Cannot reach GitHub: unexpected answer\.' }
            @{ Label = 'an incomplete release'; Release = 'incomplete'; Pattern = '(?m)Release v2\.0\.0 is incomplete: .+ is missing\.' }
            @{ Label = 'a wrong checksum'; Release = 'checksum'; Pattern = '(?m)The download does not match the published checksum and was deleted\.' }
            @{ Label = 'a bad archive'; Release = 'badentry'; Pattern = '(?m)The release archive was refused: .+\. Nothing was changed\.' }
            @{ Label = 'a redirect to another host'; Release = 'redirect'; Pattern = '(?m)Download refused: https://evil\.test is not an allowed address\. Nothing was changed\.' }
        ) {
            $case = New-Case -Release $Release
            $run = Invoke-Quick $case
            $run.Code | Should -Be 1 -Because $run.Text
            $run.Text | Should -Match $Pattern
            $run.Text | Should -Not -Match 'Sweepr was not installed|If this happens again|geheim'
            @(Get-Lines $case).Count | Should -Be 0
            @(Get-Left $case).Count | Should -Be 0
        }

        It 'RA-3 finds no release when the only one carries the old name' {
            $case = New-Case -Release 'oldname'
            $run = Invoke-Quick $case
            $run.Code | Should -Be 1 -Because $run.Text
            $run.Text | Should -Match '(?m)There is no Sweepr release yet\. Nothing was installed\.'
            @(Get-Asked $case) | Should -Be @($script:Api)
            @(Get-Lines $case).Count | Should -Be 0
            @(Get-Left $case).Count | Should -Be 0
        }

        It 'LF-5 reports a program that does not start' {
            $case = New-Case -Installer "throw 'Cannot use C:\Example\powershell.exe: it is not there. Nothing was changed.'"
            $run = Invoke-Quick $case
            $run.Code | Should -Be 1 -Because $run.Text
            $run.Text | Should -Match (Said 'Cannot use C:\Example\powershell.exe: it is not there. Nothing was changed.')
            @(Get-Left $case).Count | Should -Be 0
        }

        It 'LF-6 says M-50 for an unexpected error' {
            $case = New-Case -Extra "function Get-SwReleaseChecksum { throw 'boom' }"
            $run = Invoke-Quick $case
            $run.Code | Should -Be 1 -Because $run.Text
            $run.Text | Should -Match (Said 'Sweepr was not installed: boom')
            @(Get-Lines $case).Count | Should -Be 0
            @(Get-Left $case).Count | Should -Be 0
        }

        It 'S-12 starts nothing for a user who lets errors pass' {
            $case = New-Case -Release 'checksum'
            $run = Invoke-Quick $case -Prepare '$ErrorActionPreference = ''SilentlyContinue'''
            $run.Code | Should -Be 1 -Because $run.Text
            @(Get-Lines $case).Count | Should -Be 0
            @(Get-Left $case).Count | Should -Be 0
        }
    }
}

Describe 'the session after the one-liner' {
    It 'LF-6 is as before after <Label>, with names <Names>' -ForEach @(
        foreach ($names in 'free', 'taken') {
            @{ Label = 'an installation'; Names = $names; Options = @{}; Environment = @{}; Code = 0 }
            @{ Label = 'M-4'; Names = $names; Options = @{ Release = 'none' }; Environment = @{}; Code = 1 }
            @{ Label = 'M-9'; Names = $names; Options = @{ Release = 'checksum' }; Environment = @{}; Code = 1 }
            @{ Label = 'an unexpected error'; Names = $names; Options = @{ Extra = "function Get-SwReleaseChecksum { throw 'boom' }" }; Environment = @{}; Code = 1 }
            @{ Label = 'an installer that ends with 3'; Names = $names; Options = @{ Installer = '3' }; Environment = @{}; Code = 1 }
            @{ Label = 'a dry run'; Names = $names; Options = @{}; Environment = @{ SWEEPR_DRY_RUN = '1' }; Code = 0 }
            @{ Label = 'a refused session'; Names = $names; Options = @{ Administrator = $true }; Environment = @{}; Code = 1 }
        }
    ) {
        $case = New-Case @Options
        $prepare = ''
        if ($Names -eq 'taken') { $prepare = $script:Taken }
        $run = Invoke-Quick $case -Prepare $prepare -Environment $Environment
        $run.Alive | Should -BeTrue -Because $run.Text
        $run.Changed | Should -BeExactly ''
        $run.Code | Should -Be $Code -Because $run.Text
    }

    It 'LF-6 is as before for a user with <Label>' -ForEach @(
        @{ Label = 'strict mode and errors that stop'; Prepare = 'Set-StrictMode -Version Latest; $ErrorActionPreference = ''Stop'''; Release = 'good'; Code = 0 }
        @{ Label = 'strict mode, at M-9'; Prepare = 'Set-StrictMode -Version Latest; $ErrorActionPreference = ''Stop'''; Release = 'checksum'; Code = 1 }
        @{ Label = 'errors that pass and no progress bars'; Prepare = '$ErrorActionPreference = ''SilentlyContinue''; $ProgressPreference = ''SilentlyContinue'''; Release = 'good'; Code = 0 }
    ) {
        $case = New-Case -Release $Release
        $run = Invoke-Quick $case -Prepare $Prepare
        $run.Alive | Should -BeTrue -Because $run.Text
        $run.Changed | Should -BeExactly ''
        $run.Code | Should -Be $Code -Because $run.Text
    }

    It 'LF-6 throws nothing to the caller at <Release>' -ForEach @(
        @{ Release = 'network' }, @{ Release = 'badentry' }
    ) {
        $case = New-Case -Release $Release
        $run = Invoke-Quick $case -How 'try'
        $run.Text | Should -Not -Match 'WRAP-THREW'
        $run.Code | Should -Be 1 -Because $run.Text
    }

    It 'LF-6 is as before after a script block with -InstallDir, with names taken' {
        $case = New-Case
        $run = Invoke-Quick $case -How 'block' -Prepare $script:Taken -Arguments ('-InstallDir ' + (Quote (P $case.Base 'tools')))
        $run.Code | Should -Be 0 -Because $run.Text
        $run.Changed | Should -BeExactly ''
        @(Get-Asked $case).Count | Should -Be 3
    }

    It 'LF-6 leaves the variables of a function that calls it' {
        $case = New-Case
        $run = Invoke-Quick $case -How 'function'
        $run.Code | Should -Be 0 -Because $run.Text
        $run.Changed | Should -BeExactly ''
        $run.Alive | Should -BeTrue
    }

    It 'LF-6 does not end the session when a file of the name <Name> is run in it' -ForEach @(
        @{ Name = 'quick-install.ps1' }, @{ Name = 'setup.ps1' }
    ) {
        $case = New-Case -Name $Name -Release 'none'
        $run = Invoke-Quick $case -How 'file'
        $run.Alive | Should -BeTrue -Because $run.Text
        $run.Code | Should -Be 1
    }

    It 'LF-6 ends a process with exit code <Expected> when quick-install.ps1 is its file (<Release>)' -ForEach @(
        @{ Release = 'good'; Expected = 0 }, @{ Release = 'none'; Expected = 1 }
    ) {
        $case = New-Case -Release $Release
        $run = Invoke-Host ('-File "' + $case.Copy + '"') @{} $case.Base
        $run.Exit | Should -Be $Expected -Because $run.Text
    }

    It 'LF-6 does not end a script of the user that runs the one-liner' {
        $case = New-Case -Release 'none'
        $script = P $case.Base 'my-setup.ps1'
        [System.IO.File]::WriteAllText($script, "Invoke-Expression ([System.IO.File]::ReadAllText($(Quote $case.Copy)))`nWrite-Host `"after `$global:LASTEXITCODE`"`n")
        $run = Invoke-Host ('-File "' + $script + '"') @{} $case.Base
        $run.Text | Should -Match '(?m)^after 1$'
    }
}
