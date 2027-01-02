# Sweepr - syntax tree tests for the setup modules lib\setup\recovery.ps1, folder.ps1, integration.ps1 and
# removal.ps1: where they may delete, write, change the registry or read the environment, that they start no program,
# use no network and end no process, and that no file name is compared by culture.
#
# The checker works with positive lists. Every command of these files must be a function of the setup modules or be
# on the command list; aliases are therefore refused too. Each kind of call that changes something is allowed only in the
# functions named for it. The mutant tests hold the checker to account: a copy of a file with extra lines must be
# found. The copies are only parsed, never run.
#
# Platform notes:
#   - No test needs real Windows; the files are only parsed.

BeforeDiscovery {
    $script:Files = @(@{ File = 'recovery.ps1' }, @{ File = 'folder.ps1' }, @{ File = 'integration.ps1' }, @{ File = 'removal.ps1' })

    $script:Mutants = @(
        @{ Label = 'Remove-Item'; Extra = 'Remove-Item -LiteralPath C:\Example\a' }
        @{ Label = 'an alias of Remove-Item'; Extra = 'rm C:\Example\a' }
        @{ Label = 'a recursive listing that deletes'; Extra = 'Get-ChildItem C:\Example | Remove-Item -Rec' }
        @{ Label = 'File Delete'; Extra = "function X { [System.IO.File]::Delete('C:\Example\a') }" }
        @{ Label = 'Directory Delete with recursion'; Extra = "function Remove-SwSetupEntry { [System.IO.Directory]::Delete('C:\Example', `$true) }" }
        @{ Label = 'a Delete method of an object'; Extra = 'function X { $item.Delete() }' }
        @{ Label = 'a member name passed to ForEach-Object'; Extra = '$items | ForEach-Object Delete' }
        @{ Label = 'a member name passed to ForEach'; Extra = "`$items.ForEach('Delete')" }
        @{ Label = 'a method with a name from a variable'; Extra = '$item.$method()' }
        @{ Label = 'a call with a name from a variable'; Extra = '& $name' }
        @{ Label = 'Invoke-Expression'; Extra = "Invoke-Expression 'x'" }
        @{ Label = 'Start-Process'; Extra = 'Start-Process C:\Example\a.exe' }
        @{ Label = 'Process Start'; Extra = "[System.Diagnostics.Process]::Start('C:\Example\a.exe')" }
        @{ Label = 'a native program'; Extra = 'cmd.exe /c rmdir C:\Example' }
        @{ Label = 'Stop-Process'; Extra = 'Stop-Process -Id 1' }
        @{ Label = 'Kill'; Extra = '$process.Kill()' }
        @{ Label = 'Restart-Computer'; Extra = 'Restart-Computer' }
        @{ Label = 'a scheduled task'; Extra = 'Register-ScheduledTask -TaskName x' }
        @{ Label = 'a service'; Extra = 'Restart-Service -Name x' }
        @{ Label = 'Invoke-WebRequest'; Extra = 'Invoke-WebRequest https://example.invalid' }
        @{ Label = 'a web client'; Extra = '$client = [System.Net.WebClient]::new()' }
        @{ Label = 'a web client from New-Object'; Extra = '$client = New-Object Net.WebClient' }
        @{ Label = 'an environment variable'; Extra = '$x = $env:LOCALAPPDATA' }
        @{ Label = 'GetEnvironmentVariable'; Extra = "[System.Environment]::GetEnvironmentVariable('TEMP')" }
        @{ Label = 'GetFolderPath'; Extra = "[System.Environment]::GetFolderPath('UserProfile')" }
        @{ Label = 'GetTempPath'; Extra = '[System.IO.Path]::GetTempPath()' }
        @{ Label = 'the home variable'; Extra = '$x = $HOME' }
        @{ Label = 'the environment drive'; Extra = 'Get-Item -LiteralPath Env:TEMP' }
        @{ Label = 'a setting of an environment variable'; Extra = "[System.Environment]::SetEnvironmentVariable('Path', 'x', 'User')" }
        @{ Label = 'a registry write outside the PATH function'; Extra = "function X { `$key.SetValue('x', 1) }" }
        @{ Label = 'a registry deletion'; Extra = "function Set-SwSetupUserPath { `$key.DeleteValue('Path') }" }
        @{ Label = 'a folder creation in a reading function'; Extra = "function Get-SwSetupContent { `$folder.Create() }" }
        @{ Label = 'StartsWith without an ordinal comparison'; Extra = 'function X { $name.StartsWith(''"'') }' }
        @{ Label = 'EndsWith without an ordinal comparison'; Extra = 'function X { $value.EndsWith('';'') }' }
        @{ Label = 'IndexOf of a text without an ordinal comparison'; Extra = "function X { `$text.IndexOf('\app\') }" }
        @{ Label = 'EndsWith with a comparison that follows the culture'; Extra = "function X { `$name.EndsWith('.exe', [System.StringComparison]::CurrentCultureIgnoreCase) }" }
        @{ Label = 'a file name compared with -eq'; Extra = "function X { `$name -eq 'sweepr-files.txt' }" }
        @{ Label = 'a file name looked up with -contains'; Extra = "function X { `$names -contains '.git' }" }
        @{ Label = 'a file name compared with -cne'; Extra = "function X { `$name -cne '.sweepr-update' }" }
        @{ Label = 'another Windows function'; Extra = "Add-Type -MemberDefinition '[DllImport(`"kernel32.dll`")] public static extern bool DeleteFileW(string name);' -Name X -Namespace Y" }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:SetupFolder = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup')

    # Commands that change nothing, besides the functions of the three files and the module functions they use.
    $script:Commands = @(
        'Set-StrictMode', 'Where-Object', 'ForEach-Object', 'Sort-Object', 'Select-Object', 'Measure-Object', 'Group-Object',
        'Out-Null', 'Write-Output', 'Write-Host', 'Write-Warning', 'Write-Verbose', 'Write-Information', 'Get-Variable', 'Get-Command',
        'Get-Item', 'Get-ChildItem', 'Get-Content', 'Get-Location', 'Get-Date', 'Test-Path', 'Join-Path', 'Split-Path',
        'Start-Sleep', 'New-Object', 'Add-Type',
        'Read-SwRegistryKey', 'Resolve-SwSafePath', 'Get-SwInstalledVersion', 'Test-SwPortable', 'Write-SwDebug',
        'Get-SwUninstallSessionType', 'Get-SwUninstallMachineVariable', 'Get-SwUninstallSystemFolder'
    )
    # What removal.ps1 needs besides: the log, the console and the size of the cache for the preview.
    $script:RemovalCommands = @('Write-SwOperation', 'Read-Host', 'Test-SwInteractiveOutput', 'Format-SwByteSize')
    # Method names that change nothing; folder.ps1 and integration.ps1 call no other ones outside the named functions.
    $script:Reading = @(
        'ToString', 'Trim', 'TrimStart', 'TrimEnd', 'ToUpper', 'ToLower', 'ToUpperInvariant', 'ToLowerInvariant', 'Equals', 'StartsWith', 'EndsWith',
        'Contains', 'ContainsKey', 'IndexOf', 'IndexOfAny', 'LastIndexOf', 'Substring', 'Replace', 'Split', 'Join', 'Format', 'Concat', 'Insert', 'PadLeft',
        'PadRight', 'ToCharArray', 'IsNullOrEmpty', 'IsNullOrWhiteSpace', 'Compare', 'CompareOrdinal', 'CompareTo', 'IsMatch', 'Match', 'Matches', 'Escape',
        'Add', 'AddRange', 'Remove', 'RemoveAt', 'Clear', 'ToArray', 'Sort', 'Reverse', 'Push', 'Pop', 'Enqueue', 'Dequeue', 'TryGetValue', 'GetEnumerator',
        'Append', 'AppendLine', 'AppendFormat', 'GetType', 'GetHashCode', 'HasFlag', 'Parse', 'TryParse', 'TryParseExact', 'ToInt32', 'ToInt64', 'ToByte',
        'GetBytes', 'GetString', 'ComputeHash', 'Max', 'Min', 'Abs', 'Combine', 'GetFullPath', 'GetDirectoryName', 'GetFileName',
        'GetFileNameWithoutExtension', 'GetExtension', 'GetPathRoot', 'IsPathRooted', 'Exists', 'GetAttributes', 'GetFiles', 'GetDirectories',
        'GetFileSystemEntries', 'GetFileSystemInfos', 'EnumerateFiles', 'EnumerateDirectories', 'EnumerateFileSystemEntries',
        'EnumerateFileSystemInfos', 'ReadAllText', 'ReadAllBytes', 'ReadAllLines', 'ReadLines', 'OpenRead', 'Read', 'ReadByte', 'ReadToEnd',
        'Seek', 'Refresh', 'Close', 'Dispose', 'GetCurrent', 'Where', 'ForEach', 'Create', 'GetBaseException'
    )
    # The functions of recovery.ps1 that only read.
    $script:ReadingFunctions = @('Test-SwSetupUnlinked', 'Get-SwSetupHash', 'Test-SwSetupListPath', 'Read-SwSetupFileList', 'Get-SwSetupContent')

    function script:Get-FileAst([string]$Path) {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        if (@($errors).Count -gt 0) { throw ('parse error: ' + $errors[0].Message) }
        $ast
    }
    function script:Get-EnclosingFunction($Node) {
        $parent = $Node.Parent
        while ($null -ne $parent) {
            if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) { return [string]$parent.Name }
            $parent = $parent.Parent
        }
        ''
    }
    # True for & $Variable where the variable is a [scriptblock] parameter of the function around the call.
    function script:Test-ScriptBlockCall($Command) {
        $first = $Command.CommandElements[0]
        if ($first -isnot [System.Management.Automation.Language.VariableExpressionAst]) { return $false }
        $parent = $Command.Parent
        while ($null -ne $parent -and $parent -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { $parent = $parent.Parent }
        if ($null -eq $parent -or $null -eq $parent.Body.ParamBlock) { return $false }
        @($parent.Body.ParamBlock.Parameters | Where-Object {
                $_.Name.VariablePath.UserPath -ieq $first.VariablePath.UserPath -and $_.StaticType -eq [scriptblock] }).Count -eq 1
    }
    function script:Find-Nodes($Ast, [type]$Type) {
        @($Ast.FindAll({ param($n) $n -is $Type }.GetNewClosure(), $true))
    }

    # The functions that a setup module defines, read once: parsing is what takes the time.
    $script:Defined = @{}
    function script:Get-DefinedNames([string]$File) {
        if (-not $script:Defined.ContainsKey($File)) {
            $module = [System.IO.Path]::Combine($script:SetupFolder, $File)
            $names = @()
            if ([System.IO.File]::Exists($module)) {
                $names = @(Find-Nodes (Get-FileAst $module) ([System.Management.Automation.Language.FunctionDefinitionAst]) | ForEach-Object { [string]$_.Name })
            }
            $script:Defined[$File] = $names
        }
        $script:Defined[$File]
    }

    # The list of violations, one line of text each. Name is the file name whose rules apply.
    function script:Get-Violations([string]$Path, [string]$Name) {
        $ast = Get-FileAst $Path
        $found = [System.Collections.Generic.List[string]]::new()
        $modules = @('recovery.ps1', 'folder.ps1', 'integration.ps1')
        $commands = $script:Commands
        # removal.ps1 stands on the swap too.
        if ($Name -eq 'removal.ps1') {
            $modules += 'swap.ps1', 'removal.ps1'
            $commands += $script:RemovalCommands
        }
        $defined = @(foreach ($file in $modules) { Get-DefinedNames $file })

        foreach ($command in (Find-Nodes $ast ([System.Management.Automation.Language.CommandAst]))) {
            $line = $command.Extent.StartLineNumber
            $where = Get-EnclosingFunction $command
            $called = $command.GetCommandName()
            if ($command.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot) {
                if ($where -ne '' -or $Name -eq 'recovery.ps1') { $found.Add("line ${line}: dot-sourcing") }
                continue
            }
            if ($null -eq $called) {
                # removal.ps1 repeats a deletion: & may run a script block that the function takes as such.
                if ($Name -eq 'removal.ps1' -and (Test-ScriptBlockCall $command)) { continue }
                $found.Add("line ${line}: a call with a name that is not a literal"); continue
            }
            if (($commands -notcontains $called) -and ($defined -notcontains $called)) { $found.Add("line ${line}: the command $called is not on the list"); continue }
            $elements = @($command.CommandElements | Select-Object -Skip 1)
            $parameters = @($elements | Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] } | ForEach-Object { [string]$_.ParameterName })
            if ($called -ieq 'ForEach-Object') {
                $byName = @($elements | Where-Object { $_ -is [System.Management.Automation.Language.StringConstantExpressionAst] }).Count -gt 0
                if ($byName -or @($parameters | Where-Object { 'MemberName' -like ($_ + '*') }).Count -gt 0) { $found.Add("line ${line}: ForEach-Object with a member name") }
            }
            if ($called -ieq 'Add-Type' -and $Name -eq 'folder.ps1') { $found.Add("line ${line}: Add-Type in a module that only reads") }
            if ($called -ieq 'New-Object') {
                $text = $command.Extent.Text
                if (@($parameters | Where-Object { 'ComObject' -like ($_ + '*') }).Count -gt 0) {
                    if ($Name -ne 'integration.ps1' -or $where -notin 'Get-SwSetupShortcut', 'Write-SwSetupShortcutFile' -or $text -notmatch 'WScript\.Shell') {
                        $found.Add("line ${line}: a COM object")
                    }
                }
            }
        }

        foreach ($member in (Find-Nodes $ast ([System.Management.Automation.Language.InvokeMemberExpressionAst]))) {
            $line = $member.Extent.StartLineNumber
            $where = Get-EnclosingFunction $member
            if ($member.Member -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) { $found.Add("line ${line}: a method name that is not a literal"); continue }
            $method = [string]$member.Member.Value
            $type = ''
            if ($member.Expression -is [System.Management.Automation.Language.TypeExpressionAst]) { $type = [string]$member.Expression.TypeName.FullName }
            $arguments = @($member.Arguments | Where-Object { $null -ne $_ } | ForEach-Object { $_.Extent.Text })

            # These follow the culture unless the call says otherwise; a single character is compared ordinally.
            if ($method -match '^(StartsWith|EndsWith|IndexOf|LastIndexOf|CompareTo)$' -and ($type -eq '' -or $type -match '^(System\.)?String$')) {
                $ordinal = @($arguments | Where-Object { $_ -match 'StringComparison\]::Ordinal' }).Count -gt 0
                $character = $method -match 'IndexOf$' -and $arguments.Count -gt 0 -and $arguments[0] -match '^\[char\]'
                if (-not $ordinal -and -not $character) { $found.Add("line ${line}: $method follows the culture without an ordinal comparison") }
            }

            if ($method -match '^Delete') {
                if ($method -ne 'Delete' -or $where -ne 'Remove-SwSetupEntry' -or $arguments -contains '$true') { $found.Add("line ${line}: $method outside the function that removes one entry, or recursive") }
                continue
            }
            if ($method -match '^(Start|Kill|CloseMainWindow|ShellExecute|Run|Exec)$') { $found.Add("line ${line}: $method starts or ends something"); continue }
            if ($method -match '^(SetEnvironmentVariable|GetFolderPath|GetTempPath|GetEnvironmentVariables)$') { $found.Add("line ${line}: $method"); continue }
            if ($method -match '^(DownloadFile|DownloadString|DownloadData|GetResponse)$') { $found.Add("line ${line}: $method uses the network"); continue }
            if ($method -match '^(ForEach|Where)$' -and @($member.Arguments | Where-Object { $_ -is [System.Management.Automation.Language.StringConstantExpressionAst] }).Count -gt 0) {
                $found.Add("line ${line}: $method with a member name")
                continue
            }
            if ($method -ieq 'GetEnvironmentVariable' -or $method -ieq 'ExpandEnvironmentVariables') {
                if ($method -ieq 'ExpandEnvironmentVariables' -and $Name -ne 'integration.ps1') { $found.Add("line ${line}: $method outside the comparison of PATH entries") }
                if ($method -ieq 'GetEnvironmentVariable' -and @($arguments | Where-Object { $_ -match '^.SWEEPR_(DRY_RUN|COMPONENTS|DATA_DIR|NO_OPLOG).$' }).Count -ne 1) { $found.Add("line ${line}: $method of another variable") }
                continue
            }
            if ($method -match '^(SetValue|CreateSubKey)$') {
                if ($Name -ne 'integration.ps1' -or $where -ne 'Set-SwSetupUserPath') { $found.Add("line ${line}: $method outside the function that writes the PATH") }
                continue
            }

            # recovery.ps1 also moves and writes files; only its reading functions are held to the reading list.
            if ($Name -eq 'recovery.ps1' -and $script:ReadingFunctions -notcontains $where) { continue }
            # Native calls and the shortcut object of the functions that need them.
            if ($Name -eq 'integration.ps1') {
                if ($where -eq 'Send-SwSetupEnvironmentChange' -and $method -match '^(SendMessageTimeout|SendNotifyMessage|PostMessage)W?$') { continue }
                if ($where -in 'Get-SwSetupShortcut', 'Write-SwSetupShortcutFile' -and $method -match '^(CreateShortcut|ReleaseComObject|FinalReleaseComObject)$') { continue }
                if ($where -eq 'Write-SwSetupShortcutFile' -and $method -eq 'Save') { continue }
                if ($where -in 'New-SwSetupShortcut', 'Write-SwSetupShortcutFile' -and $method -eq 'CreateDirectory') { continue }
                if ($where -eq 'Set-SwSetupUserPath' -and $method -in 'OpenSubKey', 'OpenBaseKey') { continue }
            }
            # removal.ps1 takes the write protection from a file of its own before it tries to open it.
            if ($Name -eq 'removal.ps1' -and $where -eq 'Test-SwSetupRemovable' -and $method -eq 'SetAttributes') { continue }
            # The time a repeated deletion may take.
            if ($Name -eq 'removal.ps1' -and $method -eq 'StartNew' -and $type -match 'Diagnostics\.Stopwatch\z') { continue }
            if ($method -ieq 'new') { continue }
            if ($method -ieq 'Open') {
                if (@($arguments | Where-Object { $_ -match 'Write|Create|Append|Truncate' }).Count -gt 0) { $found.Add("line ${line}: Open for writing in a reading function") }
                continue
            }
            # Create is on the reading list for the hash algorithm only.
            if ($method -match '^Create' -and $type -notmatch 'SHA256|Cryptography') { $found.Add("line ${line}: $method creates something"); continue }
            if ($script:Reading -notcontains $method) { $found.Add("line ${line}: the method $method is not on the list") }
        }

        foreach ($typed in @(Find-Nodes $ast ([System.Management.Automation.Language.TypeExpressionAst])) + @(Find-Nodes $ast ([System.Management.Automation.Language.TypeConstraintAst]))) {
            if ([string]$typed.TypeName.FullName -match '^(System\.)?Net\.|WebClient|HttpClient|WebRequest|Socket|TcpClient|UdpClient|Diagnostics\.Process') {
                $found.Add("line $($typed.Extent.StartLineNumber): the type $($typed.TypeName.FullName)")
            }
        }
        foreach ($command in (Find-Nodes $ast ([System.Management.Automation.Language.CommandAst]))) {
            if ($command.GetCommandName() -ieq 'New-Object' -and $command.Extent.Text -match 'Net\.|WebClient|HttpClient|Socket|TcpClient|Diagnostics\.Process') {
                $found.Add("line $($command.Extent.StartLineNumber): a network or process object")
            }
        }

        foreach ($variable in (Find-Nodes $ast ([System.Management.Automation.Language.VariableExpressionAst]))) {
            $used = [string]$variable.VariablePath.UserPath
            if ($variable.VariablePath.IsDriveQualified -and $variable.VariablePath.DriveName -ieq 'env') {
                if ($used -notmatch '^env:SWEEPR_(DRY_RUN|COMPONENTS|DATA_DIR|NO_OPLOG)$') { $found.Add("line $($variable.Extent.StartLineNumber): the environment variable $used") }
            }
            elseif ($used -ieq 'HOME') { $found.Add("line $($variable.Extent.StartLineNumber): the home variable") }
        }
        foreach ($text in (Find-Nodes $ast ([System.Management.Automation.Language.StringConstantExpressionAst]))) {
            if ([string]$text.Value -match '^(Env:|~([\\/]|$))') { $found.Add("line $($text.Extent.StartLineNumber): the text $($text.Value)") }
        }
        # The comparison operators skip invisible characters, so they must not decide about a file name.
        foreach ($binary in (Find-Nodes $ast ([System.Management.Automation.Language.BinaryExpressionAst]))) {
            if ([string]$binary.Operator -notmatch '^[IC](eq|ne|contains|notcontains|in|notin)$') { continue }
            # Only a literal that is an operand itself, alone or in a list; a type name in an inner expression is none.
            $literals = @(foreach ($side in $binary.Left, $binary.Right) {
                    if ($side -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $side }
                    elseif ($side -is [System.Management.Automation.Language.ArrayLiteralAst] -or $side -is [System.Management.Automation.Language.ArrayExpressionAst]) {
                        Find-Nodes $side ([System.Management.Automation.Language.StringConstantExpressionAst])
                    }
                })
            if (@($literals | Where-Object { ([string]$_.Value).Contains('.') }).Count -gt 0) {
                $found.Add("line $($binary.Extent.StartLineNumber): a file name compared by culture")
            }
        }

        foreach ($assignment in (Find-Nodes $ast ([System.Management.Automation.Language.AssignmentStatementAst]))) {
            if ($assignment.Left.Extent.Text -match '^\$\{?env:') { $found.Add("line $($assignment.Extent.StartLineNumber): an assignment to an environment variable") }
        }
        foreach ($redirect in (Find-Nodes $ast ([System.Management.Automation.Language.FileRedirectionAst]))) {
            if ($redirect.Location.Extent.Text -ne '$null') { $found.Add("line $($redirect.Extent.StartLineNumber): a redirection into a file") }
        }

        # Windows functions declared in source text.
        $source = [System.IO.File]::ReadAllText($Path)
        $allowedImports = @('MoveFileExW', 'MoveFileEx', 'SendMessageTimeoutW', 'SendMessageTimeout', 'SendNotifyMessageW', 'SendNotifyMessage', 'PostMessageW', 'PostMessage')
        foreach ($import in [regex]::Matches($source, '\bextern\s+[\w\[\]]+\s+(\w+)\s*\(')) {
            if ($allowedImports -cnotcontains $import.Groups[1].Value) { $found.Add("the Windows function $($import.Groups[1].Value)") }
        }
        foreach ($entry in [regex]::Matches($source, 'EntryPoint\s*=\s*"+(\w+)')) {
            if ($allowedImports -cnotcontains $entry.Groups[1].Value) { $found.Add("the entry point $($entry.Groups[1].Value)") }
        }
        @($found)
    }
}

Describe 'Setup modules: syntax tree' {
    It 'S-5 S-8 S-15 <File> calls only what is allowed where it is allowed' -ForEach $script:Files {
        $path = [System.IO.Path]::Combine($script:SetupFolder, $File)
        [System.IO.File]::Exists($path) | Should -BeTrue
        $violations = @(Get-Violations $path $File)
        $violations.Count | Should -Be 0 -Because ($violations -join "`n")
    }

    # Every rule judges one node or one piece of text, so the extra lines are checked alone, under the rules
    # of each module; the modules themselves have no violation (the test above).
    It 'S-5 finds <Label> under the rules of each module' -ForEach $script:Mutants {
        $copy = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.ps1')
        [System.IO.File]::WriteAllText($copy, $Extra + "`r`n")
        foreach ($file in 'recovery.ps1', 'folder.ps1', 'integration.ps1', 'removal.ps1') {
            @(Get-Violations $copy $file).Count | Should -BeGreaterThan 0 -Because "in $file"
        }
    }

    It 'S-5 finds a line added at the end of a whole module: <File>' -ForEach $script:Files {
        $path = [System.IO.Path]::Combine($script:SetupFolder, $File)
        $copy = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.ps1')
        [System.IO.File]::WriteAllText($copy, [System.IO.File]::ReadAllText($path) + "`r`nRemove-Item -LiteralPath C:\Example\a`r`n")
        @(Get-Violations $copy $File).Count | Should -Be 1
    }

    It 'LA-9 accepts ordinal comparisons added to a copy of each module' {
        $extra = @'
function Get-SwSetupContent {
    $name.StartsWith('a', [System.StringComparison]::Ordinal)
    $name.EndsWith('.exe', [System.StringComparison]::OrdinalIgnoreCase)
    $name.IndexOf([char]';')
    [System.Array]::IndexOf($names, $name)
    [string]::Equals($name, '.git', [System.StringComparison]::OrdinalIgnoreCase)
    $kind -eq 'Missing'
    $null -eq ('Example.Type' -as [type])
}
'@
        foreach ($file in 'recovery.ps1', 'folder.ps1', 'integration.ps1', 'removal.ps1') {
            $path = [System.IO.Path]::Combine($script:SetupFolder, $file)
            [System.IO.File]::Exists($path) | Should -BeTrue
            $copy = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.ps1')
            [System.IO.File]::WriteAllText($copy, [System.IO.File]::ReadAllText($path) + "`r`n" + $extra + "`r`n")
            @(Get-Violations $copy $file).Count | Should -Be @(Get-Violations $path $file).Count -Because "in $file"
        }
    }

    It 'is ASCII so that Windows PowerShell 5.1 reads <File>' -ForEach $script:Files {
        $path = [System.IO.Path]::Combine($script:SetupFolder, $File)
        [System.IO.File]::Exists($path) | Should -BeTrue
        @([System.IO.File]::ReadAllBytes($path) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
}
