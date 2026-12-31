# Sweepr - syntax tree tests for lib\uninstall\inventory.ps1: the module only reads. The positive list of commands and
# methods, no function or method that deletes, moves or writes, no dynamic calls, no process is ended and the
# machine is never restarted.
#
# The checker applies the positive lists to every command and method call of the file, in functions and script blocks. A
# command or method that is not on the list fails the test; extend a list only with a call that changes nothing. The
# mutant tests hold the checker to account: a copy of the file with one extra line must be found. The copies are only
# parsed, never run.
#
# Platform notes:
#   - No test needs real Windows; the file is only parsed.

BeforeDiscovery {
    $script:Mutants = @(
        @{ Label = 'Remove-Item'; Extra = "Remove-Item -LiteralPath C:\Example\a.txt" }
        @{ Label = 'Remove-SwItem'; Extra = "Remove-SwItem -Path C:\Example" }
        @{ Label = 'Move-Item'; Extra = "Move-Item C:\Example\a C:\Example\b" }
        @{ Label = 'Rename-Item'; Extra = "Rename-Item C:\Example\a b" }
        @{ Label = 'Set-ItemProperty'; Extra = "Set-ItemProperty -Path HKCU:\Software\Example -Name x -Value 1" }
        @{ Label = 'New-Item'; Extra = "New-Item -ItemType Directory -Path C:\Example" }
        @{ Label = 'Set-Content'; Extra = "Set-Content -Path C:\Example\a -Value x" }
        @{ Label = 'a redirection into a file'; Extra = "'x' > C:\Example\a.txt" }
        @{ Label = 'File Delete'; Extra = "[System.IO.File]::Delete('C:\Example\a')" }
        @{ Label = 'File Move'; Extra = "[System.IO.File]::Move('C:\Example\a', 'C:\Example\b')" }
        @{ Label = 'File Replace'; Extra = "[System.IO.File]::Replace('a', 'b', 'c')" }
        @{ Label = 'File Replace with the short type name'; Extra = "[IO.File]::Replace('a', 'b', 'c')" }
        @{ Label = 'File Copy'; Extra = "[System.IO.File]::Copy('a', 'b')" }
        @{ Label = 'Directory Delete'; Extra = "[System.IO.Directory]::Delete('C:\Example')" }
        @{ Label = 'MoveTo'; Extra = "`$item.MoveTo('C:\Example\b')" }
        @{ Label = 'DeleteSubKeyTree'; Extra = "`$key.DeleteSubKeyTree('x')" }
        @{ Label = 'SetValue'; Extra = "`$key.SetValue('x', 1)" }
        @{ Label = 'CreateSubKey'; Extra = "`$key.CreateSubKey('x')" }
        @{ Label = 'OpenSubKey for writing'; Extra = "`$key.OpenSubKey('x', `$true)" }
        @{ Label = 'a second WriteAllText'; Extra = "[System.IO.File]::WriteAllText('C:\Example\a', 'x')" }
        @{ Label = 'Get-SwCachePath outside the size file'; Extra = "Get-SwCachePath" }
        @{ Label = 'Write-SwOperation'; Extra = "Write-SwOperation -Action X -Path Y" }
        @{ Label = 'Set-SwDryRunMode'; Extra = "Set-SwDryRunMode `$false" }
        @{ Label = 'an assignment to SWEEPR_DRY_RUN'; Extra = "`$env:SWEEPR_DRY_RUN = '0'" }
        @{ Label = 'Remove-AppxPackage'; Extra = "Remove-AppxPackage -Package x" }
        @{ Label = 'Start-Process'; Extra = "Start-Process C:\Example\a.exe" }
        @{ Label = 'Process Start'; Extra = "[System.Diagnostics.Process]::Start('C:\Example\a.exe')" }
        @{ Label = 'Stop-Process'; Extra = "Stop-Process -Id 1" }
        @{ Label = 'Kill'; Extra = "`$process.Kill()" }
        @{ Label = 'taskkill'; Extra = "taskkill /pid 1" }
        @{ Label = 'Restart-Computer'; Extra = "Restart-Computer" }
        @{ Label = 'cmd /c'; Extra = "cmd /c del C:\Example\a" }
        @{ Label = 'winget'; Extra = "winget list" }
        @{ Label = 'Invoke-WebRequest'; Extra = "Invoke-WebRequest -Uri https://example.invalid" }
        @{ Label = 'Invoke-Expression'; Extra = "Invoke-Expression 'Get-Date'" }
        @{ Label = 'Invoke-CimMethod'; Extra = "Invoke-CimMethod -ClassName Win32_Process -MethodName Create" }
        @{ Label = 'Invoke-WmiMethod'; Extra = "Invoke-WmiMethod -Class Win32_Process -Name Create" }
        @{ Label = 'AddScript'; Extra = "`$shell.AddScript('1')" }
        @{ Label = 'a COM object'; Extra = "New-Object -ComObject Shell.Application" }
        @{ Label = 'an object of an unlisted type'; Extra = "New-Object System.Net.WebClient" }
        @{ Label = 'a call with a name from a variable'; Extra = "& `$name" }
        @{ Label = 'dot-sourcing a variable inside a function'; Extra = "function X { . `$block }" }
        @{ Label = 'Add-Type outside the token query'; Extra = "Add-Type -TypeDefinition 'x'" }
        @{ Label = 'a method with a name from a variable'; Extra = "`$object.`$method()" }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:InventoryScript = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'inventory.ps1')

    # Commands that only read, besides the functions the file defines itself.
    $script:Commands = @(
        'Where-Object', 'ForEach-Object', 'Sort-Object', 'Select-Object', 'Measure-Object', 'Group-Object', 'Set-StrictMode', 'Out-Null', 'Write-Output',
        'Get-Date', 'Get-Item', 'Get-ChildItem', 'Test-Path', 'Join-Path', 'Split-Path', 'Get-Process', 'Get-Member', 'Get-Variable',
        'ConvertFrom-Json', 'ConvertTo-Json', 'Get-CimInstance', 'Get-AppxPackage', 'Get-AppxPackageManifest', 'New-Object', 'Add-Type',
        'Read-SwRegistryKey', 'Invoke-SwCimQuery', 'Get-SwCachePath', 'Get-SwBaseProfileRoot', 'Resolve-SwSafePath', 'Format-SwByteSize',
        'Write-SwDebug'
    )
    # Method names that change nothing. WriteAllText, Start and the registry openers are restricted below.
    $script:Members = @(
        'ToString', 'Trim', 'TrimStart', 'TrimEnd', 'ToUpper', 'ToLower', 'ToUpperInvariant', 'ToLowerInvariant', 'Equals', 'StartsWith', 'EndsWith',
        'Contains', 'ContainsKey', 'IndexOf', 'IndexOfAny', 'LastIndexOf', 'Substring', 'Replace', 'Split', 'Join', 'Format', 'Concat', 'Insert', 'PadLeft',
        'PadRight', 'ToCharArray', 'IsNullOrEmpty', 'IsNullOrWhiteSpace', 'Compare', 'CompareOrdinal', 'CompareTo', 'IsMatch', 'Match', 'Matches', 'Escape',
        'Unescape', 'Add', 'AddRange', 'Remove', 'RemoveAt', 'Clear', 'SelectSingleNode', 'SelectNodes', 'ToArray', 'Sort', 'Reverse', 'Push', 'Pop', 'Enqueue', 'Dequeue', 'TryGetValue',
        'GetEnumerator', 'Append', 'AppendFormat', 'GetType', 'GetHashCode', 'HasFlag', 'Round', 'Floor', 'Ceiling', 'Pow', 'Min', 'Max', 'Abs', 'Parse', 'TryParse',
        'TryParseExact', 'ToInt32', 'ToInt64', 'ToUInt32', 'ToDouble', 'ToBoolean', 'GetBytes', 'GetString', 'ConvertFromUtf32',
        'Combine', 'GetFullPath', 'GetDirectoryName', 'GetFileName', 'GetFileNameWithoutExtension', 'GetExtension', 'GetPathRoot',
        'Exists', 'GetAttributes', 'GetFiles', 'GetDirectories', 'GetFileSystemEntries', 'GetFileSystemInfos', 'EnumerateFiles', 'EnumerateDirectories',
        'EnumerateFileSystemEntries', 'EnumerateFileSystemInfos', 'ReadAllText', 'ReadAllBytes', 'OpenRead', 'Read', 'Refresh', 'Close', 'Dispose',
        'GetDrives', 'ExpandEnvironmentVariables', 'GetEnvironmentVariable', 'GetFolderPath', 'GetCurrent', 'IsInRole', 'GetCurrentProcess',
        'StartNew', 'Stop', 'Where', 'ForEach', 'GetElementsByTagName', 'GetAttribute', 'AddNamespace', 'OpenBaseKey', 'OpenSubKey', 'GetValue', 'GetValueNames', 'GetValueKind', 'GetSubKeyNames', 'FromSeconds', 'FromMilliseconds'
    )
    $script:ObjectTypes = @('System.IO.DirectoryInfo', 'System.IO.FileInfo', 'System.IO.DriveInfo', 'System.Text.StringBuilder', 'System.Text.UTF8Encoding', 'System.Xml.XmlNamespaceManager',
        'System.Collections.Generic.List', 'System.Collections.Generic.Dictionary', 'System.Collections.Generic.HashSet', 'System.Collections.Generic.Queue',
        'System.Collections.Generic.Stack', 'System.Collections.ArrayList', 'System.Collections.Hashtable', 'System.Security.Principal.WindowsPrincipal', 'byte[]', 'char[]')

    function script:Test-ObjectType([string]$Name) {
        $plain = [regex]::Replace($Name.Trim("'", '"'), '\[[^\]]+[,\]].*$|\[\w+\]$', '')
        if ($Name -match '^(byte|char)\[\]') { return $true }
        foreach ($type in $script:ObjectTypes) {
            if ($plain -ieq $type -or ('System.' + $plain) -ieq $type) { return $true }
        }
        $false
    }
    function script:Get-EnclosingFunction($Node) {
        $parent = $Node.Parent
        while ($null -ne $parent) {
            if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) { return [string]$parent.Name }
            $parent = $parent.Parent
        }
        ''
    }
    function script:Get-FileAst([string]$Path) {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        if (@($errors).Count -gt 0) { throw ('parse error: ' + $errors[0].Message) }
        $ast
    }

    # The list of violations, one line of text each.
    function script:Get-Violations([string]$Path) {
        $ast = Get-FileAst $Path
        $found = [System.Collections.Generic.List[string]]::new()
        $defined = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { [string]$_.Name })

        foreach ($command in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
            $line = $command.Extent.StartLineNumber
            $where = Get-EnclosingFunction $command
            $name = $command.GetCommandName()
            $isDot = ($command.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot)
            if ($isDot) {
                if ($where -ne '') { $found.Add("line ${line}: dot-sourcing inside a function") }
                continue
            }
            if ($null -eq $name) { $found.Add("line ${line}: a call with a name that is not a literal"); continue }
            $listed = (@($script:Commands | Where-Object { $_ -ieq $name }).Count -gt 0) -or (@($defined | Where-Object { $_ -ieq $name }).Count -gt 0)
            if (-not $listed) { $found.Add("line ${line}: the command $name is not on the list"); continue }
            $parameters = @($command.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] } | ForEach-Object { [string]$_.ParameterName })
            foreach ($parameter in $parameters) {
                if (@('ComputerName', 'CimSession', 'Credential', 'Verb', 'AllUsers') -contains $parameter) { $found.Add("line ${line}: the parameter -$parameter") }
            }
            if ($name -ieq 'Add-Type' -and $where -ne 'Get-SwUninstallTokenInfo') { $found.Add("line ${line}: Add-Type outside Get-SwUninstallTokenInfo") }
            if ($name -ieq 'ForEach-Object' -and $parameters -contains 'MemberName') { $found.Add("line ${line}: ForEach-Object -MemberName") }
            if ($name -ieq 'New-Object') {
                if (@($parameters | Where-Object { 'ComObject' -like ($_ + '*') }).Count -gt 0) { $found.Add("line ${line}: New-Object -ComObject"); continue }
                $elements = @($command.CommandElements | Select-Object -Skip 1 | Where-Object { $_ -isnot [System.Management.Automation.Language.CommandParameterAst] })
                if ($elements.Count -eq 0 -or -not (Test-ObjectType $elements[0].Extent.Text)) { $found.Add("line ${line}: New-Object of an unlisted type") }
            }
        }

        foreach ($member in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)) {
            $line = $member.Extent.StartLineNumber
            $where = Get-EnclosingFunction $member
            if ($member.Member -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) { $found.Add("line ${line}: a method name that is not a literal"); continue }
            $name = [string]$member.Member.Value
            $type = ''
            if ($member.Expression -is [System.Management.Automation.Language.TypeExpressionAst]) { $type = [string]$member.Expression.TypeName.FullName }
            # The token query calls its own native type.
            if ($where -eq 'Get-SwUninstallTokenInfo' -and $type -ne '' -and $type -notmatch '^(System|Microsoft|IO|Diagnostics)\.') { continue }
            if ($name -ieq 'new') {
                if (-not (Test-ObjectType $type)) { $found.Add("line ${line}: a constructor of the unlisted type $type") }
                continue
            }
            # Replace is a text method, but on a file or folder type it changes the disk.
            if ($type -match '^(System\.)?IO\.(File|Directory)$' -and $name -match '^(Delete|Move|Replace|Copy|Create.*|Set.*|Append.*|OpenWrite|WriteAllBytes|WriteAllLines)$') {
                $found.Add("line ${line}: $name changes the disk")
                continue
            }
            if ($name -ieq 'WriteAllText') {
                # Only the function that writes the size file: it is the one that asks for the cache folder.
                if ($where -ne $script:CacheWriter) { $found.Add("line ${line}: WriteAllText outside the function that writes the size file") }
                continue
            }
            if (@($script:Members | Where-Object { $_ -ieq $name }).Count -eq 0) { $found.Add("line ${line}: the method $name is not on the list"); continue }
            if ($name -ieq 'OpenSubKey' -and @($member.Arguments).Count -ne 1) { $found.Add("line ${line}: OpenSubKey with more than the name") }
        }

        foreach ($command in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
            if ($command.GetCommandName() -ieq 'Get-SwCachePath' -and (Get-EnclosingFunction $command) -ne $script:CacheWriter -and
                (Get-EnclosingFunction $command) -ne $script:CacheReader) {
                $found.Add("line $($command.Extent.StartLineNumber): Get-SwCachePath outside the size file functions")
            }
        }
        foreach ($redirect in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FileRedirectionAst] }, $true)) {
            if ($redirect.Location.Extent.Text -ne '$null') { $found.Add("line $($redirect.Extent.StartLineNumber): a redirection into a file") }
        }
        foreach ($assignment in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true)) {
            if ($assignment.Left.Extent.Text -match '^\$\{?env:') { $found.Add("line $($assignment.Extent.StartLineNumber): an assignment to an environment variable") }
        }
        @($found)
    }

    # The one function with WriteAllText, and the one that reads the size file (both work on the file uninstall_sizes.json).
    $script:CacheWriter = ''
    $script:CacheReader = ''
    if ([System.IO.File]::Exists($script:InventoryScript)) {
        $ast = Get-FileAst $script:InventoryScript
        $writes = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and [string]$n.Member.Extent.Text -eq 'WriteAllText' }, $true))
        if ($writes.Count -gt 0) { $script:CacheWriter = Get-EnclosingFunction $writes[0] }
        $reads = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Get-SwCachePath' }, $true) |
                ForEach-Object { Get-EnclosingFunction $_ } | Where-Object { $_ -ne $script:CacheWriter } | Select-Object -Unique)
        if ($reads.Count -eq 1) { $script:CacheReader = $reads[0] }
    }
}

Describe 'Uninstall inventory: syntax tree' {
    It 'S-1 uses only commands and methods of the positive lists' {
        [System.IO.File]::Exists($script:InventoryScript) | Should -BeTrue
        $violations = @(Get-Violations $script:InventoryScript)
        $violations.Count | Should -Be 0 -Because ($violations -join "`n")
    }

    It 'S-1 finds <Label> added to a copy of the file' -ForEach $script:Mutants {
        [System.IO.File]::Exists($script:InventoryScript) | Should -BeTrue
        $copy = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.ps1')
        [System.IO.File]::WriteAllText($copy, [System.IO.File]::ReadAllText($script:InventoryScript) + "`r`n" + $Extra + "`r`n")
        @(Get-Violations $copy).Count | Should -BeGreaterThan @(Get-Violations $script:InventoryScript).Count
    }

    It 'S-9 calls no function that deletes, moves or renames' {
        $ast = Get-FileAst $script:InventoryScript
        $forbidden = @('Remove-SwItem', 'Remove-SwItems', 'Clear-SwDirectoryContents', 'Remove-SwOldFiles', 'Remove-SwDirectoryTree', 'Move-SwItemToRecycleBin',
            'Remove-SafeItem', 'Remove-SafeItems', 'Remove-SafeDirectoryTree', 'Remove-OldFiles', 'Clear-DirectoryContents', 'Remove-Item', 'Move-Item', 'Rename-Item')
        $calls = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $forbidden -contains $_ })
        $calls.Count | Should -Be 0 -Because ($calls -join ', ')
        $members = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true) |
                ForEach-Object { [string]$_.Member.Extent.Text } | Where-Object { $_ -match '^(Delete|MoveTo|Move|DeleteSubKey.*|DeleteValue|SetValue|CreateSubKey)$' })
        $members.Count | Should -Be 0 -Because ($members -join ', ')
    }

    It 'S-1 calls no helper of file_ops for paths or removal' {
        $ast = Get-FileAst $script:InventoryScript
        $functionCalls = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { [string]$_.GetCommandName() })
        @($functionCalls | Where-Object { $_ -match '^(Test|Get|Add)-Sw(SafePath|Path|TreeItems|FileOps|Cleanup|DryRunList)' }).Count | Should -Be 0
    }

    It 'is ASCII so that Windows PowerShell 5.1 reads it' {
        $bytes = [System.IO.File]::ReadAllBytes($script:InventoryScript)
        @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
}
