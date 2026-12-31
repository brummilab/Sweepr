# Sweepr - tests for what the files of the uninstall command may call (read as syntax trees), and for the
# functions of lib\uninstall\removal.ps1 and its loading.
#
# Rule numbers in the test names (S-) number the safety invariants of the uninstall command.
# bin\uninstall.ps1 and lib\uninstall\removal.ps1 are checked against a list of allowed commands and members:
# a new call has to be added to the list here. The rules against deleting, moving, stopping processes and
# restarting cover all three files.

BeforeDiscovery {
    $script:AllFiles = @(
        @{ File = 'bin/uninstall.ps1' }
        @{ File = 'lib/uninstall/inventory.ps1' }
        @{ File = 'lib/uninstall/removal.ps1' }
    )
    $script:ListedFiles = @(
        @{ File = 'bin/uninstall.ps1' }
        @{ File = 'lib/uninstall/removal.ps1' }
    )
    $script:Signatures = @(
        @{ Function = 'Get-SwUninstallLaunch'; Parameters = @('Program') }
        @{ Function = 'Start-SwUninstallNativeProcess'; Parameters = @('FilePath', 'Arguments', 'WorkingDirectory') }
        @{ Function = 'Invoke-SwUninstallProcess'; Parameters = @('FilePath', 'Arguments', 'NoWait', 'TimeoutMilliseconds', 'OnWait') }
        @{ Function = 'Invoke-SwUninstallProgram'; Parameters = @('Program', 'ExpectedLaunch', 'OnWait') }
        @{ Function = 'Start-SwUninstallStoreRemoval'; Parameters = @('PackageFullName') }
        @{ Function = 'Remove-SwUninstallStorePackage'; Parameters = @('PackageFullName', 'Name', 'OnWait') }
        @{ Function = 'Set-SwUninstallCtrlCInput'; Parameters = @('Enabled') }
        @{ Function = 'Test-SwUninstallCtrlCPressed'; Parameters = @() }
        @{ Function = 'Test-SwUninstallStoreRemovalPending'; Parameters = @() }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:RemovalFile = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'removal.ps1')
    . $script:RemovalFile

    function script:Get-TestAst([string]$File) {
        $path = $script:RepoRoot
        foreach ($part in $File.Split('/')) { $path = [System.IO.Path]::Combine($path, $part) }
        if (-not [System.IO.File]::Exists($path)) { throw "$File does not exist" }
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        if (@($errors).Count -gt 0) { throw "$File does not parse" }
        $ast
    }
    function script:Get-TestEnclosing($Node) {
        $parent = $Node.Parent
        while ($null -ne $parent) {
            if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) { return [string]$parent.Name }
            $parent = $parent.Parent
        }
        ''
    }
    function script:Find-TestNodes($Ast, [type]$Type) { @($Ast.FindAll({ param($n) $Type.IsInstanceOfType($n) }.GetNewClosure(), $true)) }
    function script:Get-TestCommands($Ast) { Find-TestNodes $Ast ([System.Management.Automation.Language.CommandAst]) }
    function script:Get-TestMembers($Ast) { Find-TestNodes $Ast ([System.Management.Automation.Language.InvokeMemberExpressionAst]) }

    $script:InterfaceFunctions = @(
        'Get-SwUninstallRegistryEntries', 'Get-SwUninstallOtherUserEntries', 'Get-SwUninstallServicePaths', 'Get-SwUninstallStorePackages',
        'Get-SwUninstallTokenInfo', 'Get-SwUninstallSessionType', 'Get-SwUninstallProcessTable', 'Get-SwUninstallHostPaths',
        'Get-SwUninstallSystemFolder', 'Test-SwUninstallFixedDrive', 'Get-SwUninstallInventory', 'Measure-SwUninstallFolder',
        'Split-SwUninstallCommand', 'Get-SwUninstallEntryState', 'Test-SwUninstallStoreEligibility', 'ConvertTo-SwUninstallListJson',
        'ConvertTo-SwUninstallText', 'Test-SwUninstallFolderName', 'Get-SwUninstallOwnership', 'Get-SwUninstallUserFolders',
        'Get-SwUninstallFolderReport', 'Get-SwUninstallLaunch', 'Start-SwUninstallNativeProcess', 'Invoke-SwUninstallProcess',
        'Invoke-SwUninstallProgram', 'Start-SwUninstallStoreRemoval', 'Remove-SwUninstallStorePackage', 'Set-SwUninstallCtrlCInput',
        'Test-SwUninstallCtrlCPressed', 'Test-SwUninstallStoreRemovalPending', 'Stop-SwUninstallHost')
    $script:PlainCommands = @(
        'Where-Object', 'ForEach-Object', 'Sort-Object', 'Select-Object', 'Measure-Object', 'Group-Object', 'Set-StrictMode', 'Get-Date',
        'Start-Sleep', 'New-Object', 'Out-Null', 'Test-Path', 'Get-Variable', 'Add-Member', 'New-TimeSpan', 'Split-Path', 'Join-Path',
        'Get-Command', 'Get-Item', 'Get-ChildItem', 'Compare-Object', 'Write-Verbose',
        'Test-SwDryRunMode', 'Read-SwRegistryKey', 'Format-SwByteSize', 'Resolve-SwSafePath', 'Write-SwDebug')
    $script:CommandsOfFile = @{
        'bin/uninstall.ps1' = @(
            'Set-SwDryRunMode', 'Enable-SwDebugMode', 'Write-Host', 'Write-Output', 'Read-Host', 'Clear-Host', 'Write-SwInfo', 'Write-SwSuccess',
            'Write-SwWarning', 'Write-SwError', 'Write-SwDryRun', 'Write-SwDiagnosticLine', 'Start-SwSpinner', 'Update-SwSpinner',
            'Stop-SwSpinner', 'Test-SwInteractiveOutput', 'Test-SwOutputRedirected', 'Show-SwResultFrame', 'Get-SwConsoleSize',
            'Measure-SwDisplayWidth', 'Split-SwTextElements', 'Format-SwSizeRow', 'Get-SwColor', 'Get-SwIcon')
        'lib/uninstall/removal.ps1' = @('Write-SwOperation', 'Test-SwUninstallRegistration')
    }
    $script:PlainMembers = @(
        'ToString', 'Trim', 'TrimStart', 'TrimEnd', 'ToUpper', 'ToLower', 'ToUpperInvariant', 'ToLowerInvariant', 'Equals', 'Compare',
        'CompareOrdinal', 'StartsWith', 'EndsWith', 'Contains', 'ContainsKey', 'IndexOf', 'LastIndexOf', 'IndexOfAny', 'Substring', 'Replace',
        'Split', 'Join', 'Format', 'PadLeft', 'PadRight', 'IsNullOrEmpty', 'IsNullOrWhiteSpace', 'IsMatch', 'Match', 'Matches', 'Escape',
        'Add', 'AddRange', 'ToArray', 'ToCharArray', 'Sort', 'Insert', 'Remove', 'Clear', 'Clone', 'Copy', 'GetType', 'IsInstanceOfType',
        'Round', 'Floor', 'Ceiling', 'Max', 'Min', 'TryParse', 'Parse', 'Combine', 'GetFileName', 'GetFileNameWithoutExtension',
        'GetDirectoryName', 'GetExtension', 'GetFullPath', 'GetPathRoot', 'ExpandEnvironmentVariables', 'GetEnvironmentVariable', 'Exists',
        'StartNew', 'FromSeconds', 'FromMilliseconds', 'AddSeconds', 'AddMilliseconds', 'AddMinutes', 'Subtract', 'CompareTo',
        'TryGetValue', 'Concat', 'Reverse', 'Where', 'ForEach', 'GetEnumerator', 'GetNewClosure', 'ToInt32', 'ReadByte', 'Seek', 'new',
        'OpenRead', 'Open', 'ReadAllBytes', 'Read', 'Close', 'Dispose', 'GetBytes', 'GetString')
    # Members that are allowed only in the named functions.
    $script:MembersOfFile = @{
        'bin/uninstall.ps1' = @{
            'SetEnvironmentVariable' = @('*')
            'GetResolvedProviderPathFromPSPath' = @('Get-SwUninstallPathCollision')
            'ReadKey' = @('Read-SwUninstallKey', 'Clear-SwUninstallInputBuffer')
            'Exit' = @('Stop-SwUninstallHost')
        }
        'lib/uninstall/removal.ps1' = @{
            'Start' = @('Start-SwUninstallNativeProcess')
            'ReadKey' = @('Test-SwUninstallCtrlCPressed')
            'Create' = @('Start-SwUninstallStoreRemoval')
            'CreateRunspace' = @('Start-SwUninstallStoreRemoval')
            'CreateDefault' = @('Start-SwUninstallStoreRemoval')
            'CreateDefault2' = @('Start-SwUninstallStoreRemoval')
            'AddCommand' = @('Start-SwUninstallStoreRemoval')
            'AddParameter' = @('Start-SwUninstallStoreRemoval')
            'BeginInvoke' = @('Start-SwUninstallStoreRemoval')
            'EndInvoke' = @('Start-SwUninstallStoreRemoval')
        }
    }
    $script:ObjectTypes = '^(System\.)?(Text\.StringBuilder|Text\.ASCIIEncoding|Text\.UTF8Encoding|Collections\.[A-Za-z.]+(\[.*\])?|Diagnostics\.Stopwatch|IO\.FileStream|byte\[\]|object(\[\])?|string\[\]|Management\.Automation\.PSObject|PSObject)'
}

Describe 'What the uninstall files may call' {
    It 'S-1 calls only listed commands and .NET members in <File>' -TestCases $script:ListedFiles {
        $ast = Get-TestAst $File
        $defined = @(Find-TestNodes $ast ([System.Management.Automation.Language.FunctionDefinitionAst]) | ForEach-Object { $_.Name })
        $commands = @($script:PlainCommands) + @($script:InterfaceFunctions) + @($script:CommandsOfFile[$File]) + $defined
        $violations = New-Object System.Collections.Generic.List[string]

        foreach ($command in (Get-TestCommands $ast)) {
            $line = $command.Extent.StartLineNumber
            $name = $command.GetCommandName()
            if ($null -eq $name) {
                $first = $command.CommandElements[0]
                $isLoad = $command.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot -and (Get-TestEnclosing $command) -eq ''
                $isOnWait = $first -is [System.Management.Automation.Language.VariableExpressionAst] -and $first.VariablePath.UserPath -match '(?i)^(script:)?OnWait$'
                if (-not ($isLoad -or $isOnWait)) { $violations.Add("line ${line}: a call by a name that is not written out: " + $command.Extent.Text) }
                continue
            }
            if (@($commands | Where-Object { $_ -ieq $name }).Count -eq 0) { $violations.Add("line ${line}: command $name") }
            if ($name -ieq 'New-Object') {
                $type = ''
                if ($command.CommandElements.Count -gt 1) { $type = $command.CommandElements[1].Extent.Text.Trim("'", '"') }
                $isStartInfo = $type -match '^(System\.)?Diagnostics\.ProcessStartInfo$' -and (Get-TestEnclosing $command) -eq 'Start-SwUninstallNativeProcess'
                if (-not $isStartInfo -and $type -notmatch $script:ObjectTypes) { $violations.Add("line ${line}: New-Object $type") }
            }
        }

        $restricted = $script:MembersOfFile[$File]
        foreach ($call in (Get-TestMembers $ast)) {
            $line = $call.Extent.StartLineNumber
            $where = Get-TestEnclosing $call
            if ($call.Member -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) {
                $violations.Add("line ${line}: a member by a name that is not written out")
                continue
            }
            $member = $call.Member.Value
            $receiver = $call.Expression.Extent.Text
            if ($receiver -match '(?i)IO\.File\]$') {
                # A file may be read; it is never copied or opened for writing.
                $arguments = (@($call.Arguments) | ForEach-Object { $_.Extent.Text }) -join ', '
                if ($member -ieq 'Copy' -or ($member -ieq 'Open' -and $arguments -match '(?i)Create|Append|Truncate|Write\b')) {
                    $violations.Add("line ${line}: $receiver $member"); continue
                }
            }
            if ($member -ieq 'Stop' -and $receiver -match '(?i)watch|timer|clock') { continue }
            if ($member -ieq 'WriteLine' -and $receiver -match '(?i)Console\]::Error$') { continue }
            if ($member -match '^(Invoke|InvokeReturnAsIs)$' -and $receiver -match '(?i)^\$(script:)?OnWait$') { continue }
            if ($restricted.ContainsKey($member)) {
                $places = @($restricted[$member])
                if ($places -notcontains '*' -and $places -notcontains $where) { $violations.Add("line ${line}: $member in '$where'") }
                if ($member -ieq 'Start' -and $receiver -notmatch '(?i)Diagnostics\.Process\]$') { $violations.Add("line ${line}: Start on $receiver") }
                if ($member -ieq 'Create' -and $receiver -notmatch '(?i)powershell|runspace') { $violations.Add("line ${line}: Create on $receiver") }
                if ($member -ieq 'Exit' -and $receiver -notmatch '(?i)^\[(System\.)?Environment\]$') { $violations.Add("line ${line}: Exit on $receiver") }
                continue
            }
            if (@($script:PlainMembers | Where-Object { $_ -ieq $member }).Count -eq 0) { $violations.Add("line ${line}: member $member of $receiver") }
        }
        $violations -join "`n" | Should -BeNullOrEmpty
    }

    It 'S-1 adds Remove-AppxPackage to the runspace only as a fixed command and only in Start-SwUninstallStoreRemoval' {
        $ast = Get-TestAst 'lib/uninstall/removal.ps1'
        $added = @(Get-TestMembers $ast | Where-Object { $_.Member.Value -ieq 'AddCommand' })
        $added.Count | Should -Be 1
        $added[0].Arguments[0] | Should -BeOfType ([System.Management.Automation.Language.StringConstantExpressionAst])
        $added[0].Arguments[0].Value | Should -BeExactly 'Remove-AppxPackage'
        Get-TestEnclosing $added[0] | Should -BeExactly 'Start-SwUninstallStoreRemoval'
        @(Get-TestCommands $ast | Where-Object { $_.GetCommandName() -ieq 'Remove-AppxPackage' }).Count | Should -Be 0
    }

    It 'S-1 starts a process only in Start-SwUninstallNativeProcess' {
        $starts = @(Get-TestMembers (Get-TestAst 'lib/uninstall/removal.ps1') | Where-Object { $_.Member.Value -ieq 'Start' -and $_.Expression.Extent.Text -match 'Diagnostics\.Process' })
        $starts.Count | Should -Be 1
        Get-TestEnclosing $starts[0] | Should -BeExactly 'Start-SwUninstallNativeProcess'
    }

    It 'S-1 writes to the operations log only from removal.ps1' {
        @(Get-TestCommands (Get-TestAst 'lib/uninstall/removal.ps1') | Where-Object { $_.GetCommandName() -ieq 'Write-SwOperation' }).Count | Should -BeGreaterThan 0
        foreach ($file in 'bin/uninstall.ps1', 'lib/uninstall/inventory.ps1') {
            @(Get-TestCommands (Get-TestAst $file) | Where-Object { $_.GetCommandName() -ieq 'Write-SwOperation' }).Count | Should -Be 0
        }
    }

    It 'S-1 sets the dry-run state and SWEEPR_DRY_RUN only in bin/uninstall.ps1' {
        foreach ($file in 'lib/uninstall/removal.ps1', 'lib/uninstall/inventory.ps1') {
            $ast = Get-TestAst $file
            @(Get-TestCommands $ast | Where-Object { $_.GetCommandName() -ieq 'Set-SwDryRunMode' }).Count | Should -Be 0
            @(Get-TestMembers $ast | Where-Object { $_.Member.Value -ieq 'SetEnvironmentVariable' }).Count | Should -Be 0
            $ast.Extent.Text | Should -Not -Match '(?i)\$env:SWEEPR_DRY_RUN\s*='
            $ast.Extent.Text | Should -Not -Match '(?i)SweeprDryRunMode\s*='
        }
    }

    It 'S-9 calls nothing in <File> that deletes, moves, renames or writes the registry' -TestCases $script:AllFiles {
        $ast = Get-TestAst $File
        $violations = New-Object System.Collections.Generic.List[string]
        $forbidden = '^(Remove-SwItem|Remove-SwItems|Clear-SwDirectoryContents|Remove-SafeItem|Remove-SafeItems|Remove-SafeDirectoryTree|Remove-OldFiles|Clear-DirectoryContents|Remove-Item|Move-Item|Rename-Item|Set-Item|New-Item|Clear-Item|Copy-Item|Remove-ItemProperty|Set-ItemProperty|New-ItemProperty|Rename-ItemProperty|Invoke-Item|Invoke-Expression|Start-Process|Invoke-CimMethod|Invoke-WmiMethod|rm|del|ri|rmdir|rd|erase|mv|move|ren|rni|iex|saps|start)$'
        foreach ($command in (Get-TestCommands $ast)) {
            $name = [string]$command.GetCommandName()
            if ($name -match $forbidden) { $violations.Add("line $($command.Extent.StartLineNumber): $name") }
            if ($name -ieq 'New-Object' -and $command.Extent.Text -match '(?i)\s-Com') { $violations.Add("line $($command.Extent.StartLineNumber): a COM object") }
        }
        foreach ($call in (Get-TestMembers $ast)) {
            $member = [string]$call.Member.Value
            $receiver = $call.Expression.Extent.Text
            if ($member -match '^(Delete|MoveTo|DeleteSubKey|DeleteSubKeyTree|DeleteValue|SetValue|CreateSubKey|AddScript|InvokeVerb)$') { $violations.Add("line $($call.Extent.StartLineNumber): $member") }
            if ($receiver -match '(?i)IO\.(File|Directory)\]' -and $member -match '^(Move|Replace)$') { $violations.Add("line $($call.Extent.StartLineNumber): $receiver $member") }
        }
        $violations -join "`n" | Should -BeNullOrEmpty
    }

    It 'S-13 stops no process, restarts nothing and asks for no other rights in <File>' -TestCases $script:AllFiles {
        $ast = Get-TestAst $File
        $violations = New-Object System.Collections.Generic.List[string]
        foreach ($command in (Get-TestCommands $ast)) {
            $name = [string]$command.GetCommandName()
            if ($name -match '^(Stop-Process|Restart-Computer|Stop-Computer|taskkill(\.exe)?|shutdown(\.exe)?|cmd(\.exe)?|winget(\.exe)?|Invoke-WebRequest|Invoke-RestMethod|kill|spps)$') {
                $violations.Add("line $($command.Extent.StartLineNumber): $name")
            }
        }
        foreach ($call in (Get-TestMembers $ast)) {
            if ([string]$call.Member.Value -match '^(Kill|CloseMainWindow)$') { $violations.Add("line $($call.Extent.StartLineNumber): $($call.Member.Value)") }
        }
        foreach ($text in (Find-TestNodes $ast ([System.Management.Automation.Language.StringConstantExpressionAst]))) {
            if ($text.Value -match '^(runas|taskkill(\.exe)?|shutdown(\.exe)?|cmd(\.exe)?|winget(\.exe)?)$') { $violations.Add("line $($text.Extent.StartLineNumber): '$($text.Value)'") }
        }
        foreach ($assignment in (Find-TestNodes $ast ([System.Management.Automation.Language.AssignmentStatementAst]))) {
            if ($assignment.Left.Extent.Text -match '(?i)\.Verb$') { $violations.Add("line $($assignment.Extent.StartLineNumber): a verb") }
        }
        $violations -join "`n" | Should -BeNullOrEmpty
    }

    It 'S-13 ends the own process in one place only, Stop-SwUninstallHost' {
        $found = @()
        foreach ($file in 'bin/uninstall.ps1', 'lib/uninstall/inventory.ps1', 'lib/uninstall/removal.ps1') {
            foreach ($call in (Get-TestMembers (Get-TestAst $file))) {
                if ([string]$call.Member.Value -match '^(Exit|FailFast|SetShouldExit)$') {
                    $found += $file + ' ' + (Get-TestEnclosing $call) + ' ' + $call.Expression.Extent.Text + '::' + $call.Member.Value
                }
            }
        }
        $found.Count | Should -Be 1 -Because ($found -join '; ')
        $found[0] | Should -Match '^bin/uninstall\.ps1 Stop-SwUninstallHost \[(System\.)?Environment\]::Exit$'
    }

    It 'S-13 UB-15 calls Stop-SwUninstallHost only in the head of the script and only for a pending removal' {
        $calls = @()
        foreach ($file in 'bin/uninstall.ps1', 'lib/uninstall/inventory.ps1', 'lib/uninstall/removal.ps1') {
            foreach ($command in (Get-TestCommands (Get-TestAst $file))) {
                if ($command.GetCommandName() -ieq 'Stop-SwUninstallHost') { $calls += @{ File = $file; Node = $command } }
            }
        }
        $calls.Count | Should -Be 1
        $calls[0].File | Should -BeExactly 'bin/uninstall.ps1'
        $call = $calls[0].Node
        Get-TestEnclosing $call | Should -BeExactly ''

        $ast = Get-TestAst 'bin/uninstall.ps1'
        # The question itself, or a variable that holds its answer.
        $answers = @(Find-TestNodes $ast ([System.Management.Automation.Language.AssignmentStatementAst]) |
                Where-Object { $_.Right.Extent.Text -match 'Test-SwUninstallStoreRemovalPending' } | ForEach-Object { $_.Left.Extent.Text })
        $guards = 0
        $node = $call.Parent
        while ($null -ne $node) {
            if ($node -is [System.Management.Automation.Language.IfStatementAst]) {
                foreach ($clause in $node.Clauses) {
                    $body = $clause.Item2.Extent
                    if ($call.Extent.StartOffset -lt $body.StartOffset -or $call.Extent.EndOffset -gt $body.EndOffset) { continue }
                    $condition = $clause.Item1.Extent.Text
                    $asks = $condition -match 'Test-SwUninstallStoreRemovalPending' -or @($answers | Where-Object { $condition.Contains($_) }).Count -gt 0
                    if ($asks -and $condition -notmatch '(?i)(^|\s|\()(-not|!|-or)(\s|\(|\$)') { $guards++ }
                }
            }
            $node = $node.Parent
        }
        $guards | Should -BeGreaterThan 0
    }

    It 'redirects no output of <File> into a file' -TestCases $script:AllFiles {
        $redirections = @(Find-TestNodes (Get-TestAst $File) ([System.Management.Automation.Language.FileRedirectionAst]) | Where-Object { $_.Location.Extent.Text -ne '$null' })
        $redirections.Count | Should -Be 0
    }

    It 'is ASCII text: <File>' -TestCases $script:AllFiles {
        $null = Get-TestAst $File
        $path = $script:RepoRoot
        foreach ($part in $File.Split('/')) { $path = [System.IO.Path]::Combine($path, $part) }
        @([System.IO.File]::ReadAllBytes($path) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
}

Describe 'lib/uninstall/removal.ps1 as a module' {
    It 'loads the reading module, the dry-run state and the log itself' {
        foreach ($name in 'Split-SwUninstallCommand', 'Get-SwUninstallEntryState', 'Test-SwDryRunMode', 'Write-SwOperation', 'Read-SwRegistryKey') {
            Get-Command -Name $name -CommandType Function -ErrorAction SilentlyContinue | Should -Not -BeNullOrEmpty -Because "$name must be loaded"
        }
    }

    It 'defines <Function> with the parameters <Parameters>' -TestCases $script:Signatures {
        $command = Get-Command -Name $Function -CommandType Function -ErrorAction Stop
        foreach ($parameter in $Parameters) { $command.Parameters.ContainsKey($parameter) | Should -BeTrue -Because "$Function needs -$parameter" }
    }

    It 'types -NoWait as a switch, -TimeoutMilliseconds as a number and -OnWait as a script block' {
        $command = Get-Command -Name Invoke-SwUninstallProcess -CommandType Function -ErrorAction Stop
        $command.Parameters['NoWait'].ParameterType.FullName | Should -BeExactly 'System.Management.Automation.SwitchParameter'
        $command.Parameters['TimeoutMilliseconds'].ParameterType.FullName | Should -BeExactly 'System.Int32'
        $command.Parameters['OnWait'].ParameterType.FullName | Should -BeExactly 'System.Management.Automation.ScriptBlock'
    }

    It 'UB-12 refuses a time limit of <Value> milliseconds' -TestCases @(@{ Value = 0 }, @{ Value = 1800001 }) {
        $script:SweeprDryRunMode = $false
        try {
            Mock Start-SwUninstallNativeProcess { throw 'must not be reached' }
            { Invoke-SwUninstallProcess -FilePath 'x.exe' -Arguments '' -TimeoutMilliseconds $Value } | Should -Throw
            Should -Invoke Start-SwUninstallNativeProcess -Times 0 -Exactly
        }
        finally { $script:SweeprDryRunMode = $true }
    }

    It 'starts with the waiting times of 10 seconds and 30 minutes' {
        $script:SwUninstallSettleSeconds | Should -Be 10
        $script:SwUninstallTimeoutMilliseconds | Should -Be 1800000
    }

    It 'gives no Ctrl+C and throws nothing without a console' {
        { Set-SwUninstallCtrlCInput -Enabled $true; Set-SwUninstallCtrlCInput -Enabled $false } | Should -Not -Throw
        { $null = Test-SwUninstallCtrlCPressed } | Should -Not -Throw
    }

    It 'writes nothing and makes no folder when it is loaded' {
        $data = [System.IO.Path]::Combine([string]$TestDrive, 'loaddata')
        $text = '. ''' + $script:RemovalFile.Replace("'", "''") + ''''
        $saved = $env:SWEEPR_DATA_DIR
        try {
            $env:SWEEPR_DATA_DIR = $data
            $pwsh = (Get-Process -Id $PID).Path
            $output = & $pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $text 2>&1
            $code = $LASTEXITCODE
        }
        finally { $env:SWEEPR_DATA_DIR = $saved }
        $code | Should -Be 0
        @($output).Count | Should -Be 0
        [System.IO.Directory]::Exists($data) | Should -BeFalse
    }
}
