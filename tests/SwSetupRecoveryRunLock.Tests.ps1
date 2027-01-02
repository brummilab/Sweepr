# Sweepr - tests for lib\setup\recovery.ps1: the shape of the file, the lock of a running setup (LB-2),
# renaming an entry, replacing a file in one step (LB-6) and where the file may rename and write.
#
# The rule numbers in the test names (LB- and S-) number the rules and the safety invariants of the
# setup; the other files of recovery.ps1 are SwSetupRecoveryRunJournal, SwSetupRecoveryRunUndo and
# SwSetupRecoveryRunRepair. What the file may delete, start or read from the environment is in
# SwSetupFolderAst.
#
# Interface pinned here:
#   Open-SwSetupLock -Root                              open FileStream on <root>\.sweepr-update\lock,
#                                                       $null while another run holds it
#   Move-SwSetupEntry -Source -Destination -Seconds     rename, no output
#   Move-SwSetupFileOver -Source -Destination -Seconds  replace a file in one step, no output
#
# Platform notes:
#   - Everything happens in $TestDrive. Tests marked [W] need Windows and are skipped elsewhere: Linux
#     renames and replaces files that are open, Windows does not.

BeforeDiscovery {
    $script:IsWindowsHost = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
}

BeforeAll {
    $script:IsWindowsHost = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:RecoveryFile = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'recovery.ps1')
    $script:Utf8 = New-Object System.Text.UTF8Encoding($false)
    $script:Pwsh = (Get-Process -Id $PID).Path

    . $script:RecoveryFile

    function script:New-TestFolder {
        $path = [System.IO.Path]::Combine([string]$TestDrive, [guid]::NewGuid().ToString('N').Substring(0, 10))
        [void][System.IO.Directory]::CreateDirectory($path)
        return $path
    }
    function script:Write-Text([string]$Path, [string]$Text) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Text, $script:Utf8)
    }
    function script:Read-Text([string]$Path) { return [System.IO.File]::ReadAllText($Path) }
    function script:Join-Parts { return [System.IO.Path]::Combine([string[]]$args) }
    # A folder link that needs no administrator rights: a junction on Windows, a symbolic link elsewhere.
    function script:New-FolderLink([string]$Link, [string]$Target) {
        $kind = 'SymbolicLink'
        if ($script:IsWindowsHost) { $kind = 'Junction' }
        [void](New-Item -ItemType $kind -Path $Link -Target $Target)
    }
    # Runs a script block in a second runspace after a delay.
    function script:Start-Later([int]$Milliseconds, [scriptblock]$Action, [object[]]$Arguments) {
        $shell = [powershell]::Create()
        [void]$shell.AddScript('param($Delay, $Text, $List) Start-Sleep -Milliseconds $Delay; & ([scriptblock]::Create($Text)) @List')
        [void]$shell.AddArgument($Milliseconds).AddArgument($Action.ToString()).AddArgument($Arguments)
        return [pscustomobject]@{ Shell = $shell; Handle = $shell.BeginInvoke() }
    }
    function script:Complete-Later($Later) {
        if (-not $Later.Handle.AsyncWaitHandle.WaitOne(60000)) { throw 'the second runspace did not end' }
        [void]$Later.Shell.EndInvoke($Later.Handle)
        $Later.Shell.Dispose()
    }

    # Source rules.
    function script:Get-Ast([string]$Path) {
        if (-not [System.IO.File]::Exists($Path)) { throw "missing file: $Path" }
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        if (@($errors).Count -gt 0) { throw "parse errors in $Path" }
        return $ast
    }
    function script:Get-EnclosingFunction($Node) {
        $parent = $Node.Parent
        while ($null -ne $parent) {
            if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) { return $parent.Name }
            $parent = $parent.Parent
        }
        return ''
    }
    # Every command and .NET method call of a file: Name (command or member name), Type (static calls), Function.
    function script:Get-Calls([string]$Path) {
        $ast = Get-Ast $Path
        foreach ($node in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)) {
            [pscustomobject]@{ Kind = 'Command'; Name = [string]$node.GetCommandName(); Type = ''; Function = (Get-EnclosingFunction $node); Text = $node.Extent.Text }
        }
        foreach ($node in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)) {
            $type = ''
            if ($node.Expression -is [System.Management.Automation.Language.TypeExpressionAst]) { $type = $node.Expression.TypeName.FullName -replace '^System\.', '' }
            [pscustomobject]@{ Kind = 'Method'; Name = [string]$node.Member.Extent.Text; Type = $type; Function = (Get-EnclosingFunction $node); Text = $node.Extent.Text }
        }
    }
    $script:DeleteCommands = @('Remove-Item', 'ri', 'rm', 'del', 'erase', 'rd', 'rmdir', 'Clear-Content', 'clc', 'Clear-Item', 'cli')
    $script:DeleteMethods = @('Delete', 'DeleteFile', 'DeleteDirectory')
    $script:MoveCommands = @('Move-Item', 'mi', 'move', 'mv', 'Rename-Item', 'rni', 'ren')
    $script:MoveMethods = @('Move', 'MoveTo', 'MoveFile', 'MoveDirectory', 'MoveFileEx', 'MoveFileExW')
    $script:WriteCommands = @('Set-Content', 'sc', 'Add-Content', 'ac', 'Out-File', 'Copy-Item', 'copy', 'cp', 'cpi', 'Tee-Object', 'Export-Clixml', 'Export-Csv')
    $script:WriteMethods = @('WriteAllText', 'WriteAllBytes', 'WriteAllLines', 'AppendAllText', 'AppendAllLines', 'AppendText', 'CreateText', 'Copy', 'CopyTo', 'CopyFile', 'OpenWrite')
}

Describe 'lib\setup\recovery.ps1 stands on its own (LB-1)' {
    It 'Defines <Name> with the parameters <Parameters>' -ForEach @(
        @{ Name = 'Open-SwSetupLock'; Parameters = @('Root') }
        @{ Name = 'Move-SwSetupEntry'; Parameters = @('Source', 'Destination', 'Seconds') }
        @{ Name = 'Move-SwSetupFileOver'; Parameters = @('Source', 'Destination', 'Seconds') }
        @{ Name = 'Read-SwSetupJournal'; Parameters = @('Root') }
        @{ Name = 'Get-SwSetupRest'; Parameters = @('Root') }
        @{ Name = 'Undo-SwSetupSwap'; Parameters = @('Root') }
        @{ Name = 'Complete-SwSetupSwap'; Parameters = @('Root') }
        @{ Name = 'Repair-SwSetup'; Parameters = @('Root') }
        @{ Name = 'Invoke-SwSetupRecovery'; Parameters = @('Root') }
    ) {
        $command = Get-Command -Name $Name -CommandType Function -ErrorAction Stop
        foreach ($parameter in $Parameters) { $command.Parameters.ContainsKey($parameter) | Should -BeTrue -Because "$Name has -$parameter" }
    }

    It 'Loads no other file (LB-1)' {
        $ast = Get-Ast $script:RecoveryFile
        $loads = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot }, $true))
        $loads.Count | Should -Be 0
        @(Get-Calls $script:RecoveryFile | Where-Object { $_.Name -eq 'Import-Module' }).Count | Should -Be 0
    }

    It 'Names its script parameter SetupRoot, so loading it resets no variable of the caller (LB-13)' {
        $ast = Get-Ast $script:RecoveryFile
        @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath }) | Should -Be @('SetupRoot')
        $Root = 'untouched'
        $Seconds = 99
        . $script:RecoveryFile
        $Root | Should -BeExactly 'untouched'
        $Seconds | Should -Be 99
    }

    It 'Writes nothing and creates nothing while it is loaded (LB-1)' {
        $folder = New-TestFolder
        Push-Location -LiteralPath $folder
        try { $output = @(. $script:RecoveryFile *>&1) } finally { Pop-Location }
        $output.Count | Should -Be 0
        @([System.IO.Directory]::GetFileSystemEntries($folder)).Count | Should -Be 0
    }
}

Describe 'The lock of a running setup (LB-2)' {
    BeforeEach {
        $script:Root = New-TestFolder
        $script:Work = Join-Parts $script:Root '.sweepr-update'
        $script:LockFile = Join-Parts $script:Work 'lock'
        $script:Held = $null
    }
    AfterEach {
        if ($script:Held) { $script:Held.Dispose() }
    }

    It 'Creates the work folder and returns an open stream on the lock file (LB-2)' {
        $script:Held = Open-SwSetupLock -Root $script:Root
        $script:Held | Should -BeOfType ([System.IO.FileStream])
        [System.IO.File]::Exists($script:LockFile) | Should -BeTrue
    }

    It 'Creates the program folder too when it does not exist yet (LB-2)' {
        $missing = Join-Parts $script:Root 'new' 'program'
        $script:Held = Open-SwSetupLock -Root $missing
        [System.IO.File]::Exists((Join-Parts $missing '.sweepr-update' 'lock')) | Should -BeTrue
    }

    It 'Opens the lock without sharing (LB-2)' {
        $script:Held = Open-SwSetupLock -Root $script:Root
        { [System.IO.File]::Open($script:LockFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite) } | Should -Throw
    }

    It 'Removes the lock file when the stream is closed (LB-2)' {
        $lock = Open-SwSetupLock -Root $script:Root
        $lock.Dispose()
        [System.IO.File]::Exists($script:LockFile) | Should -BeFalse
    }

    It 'Takes a lock file that was left behind without an owner (LB-2)' {
        Write-Text $script:LockFile ''
        $script:Held = Open-SwSetupLock -Root $script:Root
        $script:Held | Should -Not -BeNullOrEmpty
    }

    It 'Returns $null at once while another run holds the lock, and leaves the file (LB-2)' {
        $script:Held = Open-SwSetupLock -Root $script:Root
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $second = Open-SwSetupLock -Root $script:Root
        $watch.Stop()
        $null -eq $second | Should -BeTrue
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 0.9
        [System.IO.File]::Exists($script:LockFile) | Should -BeTrue
    }

    It 'Tries for about a second when access is refused, then throws (LB-2)' {
        # A folder in the place of the lock file is refused with "access denied" on every system.
        [void][System.IO.Directory]::CreateDirectory($script:LockFile)
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        { $script:Held = Open-SwSetupLock -Root $script:Root } | Should -Throw
        $watch.Stop()
        $watch.Elapsed.TotalSeconds | Should -BeGreaterThan 0.7
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 8
    }

    It 'Gets the lock when the refusal ends within that second (LB-2)' {
        [void][System.IO.Directory]::CreateDirectory($script:LockFile)
        $later = Start-Later 300 { param($Path) [System.IO.Directory]::Delete($Path) } @($script:LockFile)
        try { $script:Held = Open-SwSetupLock -Root $script:Root } finally { Complete-Later $later }
        $script:Held | Should -BeOfType ([System.IO.FileStream])
    }

    It 'Opens nothing when <Case> stands where the lock file belongs (LB-2)' -ForEach @(
        @{ Case = 'a link to a file'; Target = 'file' }
        @{ Case = 'a link to a folder'; Target = 'folder' }
        @{ Case = 'a link that leads nowhere'; Target = 'nothing' }
        @{ Case = 'a folder'; Target = $null }
    ) {
        $elsewhere = New-TestFolder
        $pointed = Join-Parts $elsewhere 'target'
        if ($Target -eq 'file') { Write-Text $pointed 'important' }
        elseif ($Target) { [void][System.IO.Directory]::CreateDirectory($pointed) }
        [void][System.IO.Directory]::CreateDirectory($script:Work)
        if ($Target) {
            # Windows creates junctions without the right that a symbolic link needs.
            $kind = 'SymbolicLink'
            if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT -and $Target -ne 'file') { $kind = 'Junction' }
            [void](New-Item -ItemType $kind -Path $script:LockFile -Target $pointed)
            if ($Target -eq 'nothing') { [System.IO.Directory]::Delete($pointed) }
            $expected = [System.IO.FileAttributes]::ReparsePoint
        }
        else {
            [void][System.IO.Directory]::CreateDirectory($script:LockFile)
            $expected = [System.IO.FileAttributes]::Directory
        }
        # A missing function would satisfy Should -Throw.
        Get-Command -Name Open-SwSetupLock -CommandType Function -ErrorAction Stop | Out-Null
        { $script:Held = Open-SwSetupLock -Root $script:Root } | Should -Throw
        ([System.IO.File]::GetAttributes($script:LockFile) -band $expected) | Should -Not -Be 0
        if ($Target -eq 'file') { Read-Text $pointed | Should -BeExactly 'important' }
        if ($Target -eq 'folder') { @([System.IO.Directory]::GetFileSystemEntries($pointed)) | Should -BeNullOrEmpty }
        if ($Target -eq 'nothing') { @([System.IO.Directory]::GetFileSystemEntries($elsewhere)) | Should -BeNullOrEmpty }
    }

    It 'Throws any other error at once (LB-2)' {
        # A missing function would satisfy Should -Throw.
        Get-Command -Name Open-SwSetupLock -CommandType Function -ErrorAction Stop | Out-Null
        $long = Join-Parts $script:Root ('x' * 300)
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        { $script:Held = Open-SwSetupLock -Root $long } | Should -Throw
        $watch.Stop()
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 0.9
    }

    It 'Throws when a file stands where the work folder belongs (LB-2)' {
        # A missing function would satisfy Should -Throw.
        Get-Command -Name Open-SwSetupLock -CommandType Function -ErrorAction Stop | Out-Null
        Write-Text $script:Work 'mine'
        { $script:Held = Open-SwSetupLock -Root $script:Root } | Should -Throw
        Read-Text $script:Work | Should -BeExactly 'mine'
    }
}

Describe 'Renaming an entry (LB-5)' {
    BeforeEach { $script:Root = New-TestFolder }

    It 'Renames a file and writes no output (LB-5)' {
        Write-Text (Join-Parts $script:Root 'a.txt') 'a'
        $output = @(Move-SwSetupEntry -Source (Join-Parts $script:Root 'a.txt') -Destination (Join-Parts $script:Root 'b.txt') -Seconds 5)
        $output.Count | Should -Be 0
        [System.IO.File]::Exists((Join-Parts $script:Root 'a.txt')) | Should -BeFalse
        Read-Text (Join-Parts $script:Root 'b.txt') | Should -BeExactly 'a'
    }

    It 'Renames a folder with everything in it (LB-5)' {
        Write-Text (Join-Parts $script:Root 'lib' 'core' 'x.ps1') 'x'
        Move-SwSetupEntry -Source (Join-Parts $script:Root 'lib') -Destination (Join-Parts $script:Root 'old') -Seconds 5
        [System.IO.Directory]::Exists((Join-Parts $script:Root 'lib')) | Should -BeFalse
        Read-Text (Join-Parts $script:Root 'old' 'core' 'x.ps1') | Should -BeExactly 'x'
    }

    It 'Creates the missing parent folders of the destination (LB-5)' {
        Write-Text (Join-Parts $script:Root 'a.txt') 'a'
        Move-SwSetupEntry -Source (Join-Parts $script:Root 'a.txt') -Destination (Join-Parts $script:Root 'k' 'lib' 'core' 'a.txt') -Seconds 5
        Read-Text (Join-Parts $script:Root 'k' 'lib' 'core' 'a.txt') | Should -BeExactly 'a'
    }

    It 'Fails at once when the destination is a file and changes neither (LB-5)' {
        # A missing function would satisfy Should -Throw.
        Get-Command -Name Move-SwSetupEntry -CommandType Function -ErrorAction Stop | Out-Null
        Write-Text (Join-Parts $script:Root 'a.txt') 'a'
        Write-Text (Join-Parts $script:Root 'b.txt') 'b'
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        { Move-SwSetupEntry -Source (Join-Parts $script:Root 'a.txt') -Destination (Join-Parts $script:Root 'b.txt') -Seconds 20 } | Should -Throw
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 5
        Read-Text (Join-Parts $script:Root 'a.txt') | Should -BeExactly 'a'
        Read-Text (Join-Parts $script:Root 'b.txt') | Should -BeExactly 'b'
    }

    It 'Fails at once when the destination is a folder and moves nothing into it (LB-5)' {
        # A missing function would satisfy Should -Throw.
        Get-Command -Name Move-SwSetupEntry -CommandType Function -ErrorAction Stop | Out-Null
        Write-Text (Join-Parts $script:Root 'one' 'a.txt') 'a'
        [void][System.IO.Directory]::CreateDirectory((Join-Parts $script:Root 'two'))
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        { Move-SwSetupEntry -Source (Join-Parts $script:Root 'one') -Destination (Join-Parts $script:Root 'two') -Seconds 20 } | Should -Throw
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 5
        Read-Text (Join-Parts $script:Root 'one' 'a.txt') | Should -BeExactly 'a'
        @([System.IO.Directory]::GetFileSystemEntries((Join-Parts $script:Root 'two'))).Count | Should -Be 0
    }

    It 'Keeps trying until the rename works (LB-5)' {
        $source = Join-Parts $script:Root 'late.txt'
        $later = Start-Later 700 { param($Path) [System.IO.File]::WriteAllText($Path, 'late') } @($source)
        try { Move-SwSetupEntry -Source $source -Destination (Join-Parts $script:Root 'b.txt') -Seconds 10 } finally { Complete-Later $later }
        Read-Text (Join-Parts $script:Root 'b.txt') | Should -BeExactly 'late'
    }

    It 'Gives up with an error after the given seconds (LB-5)' {
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        { Move-SwSetupEntry -Source (Join-Parts $script:Root 'no.txt') -Destination (Join-Parts $script:Root 'b.txt') -Seconds 1 } | Should -Throw
        $watch.Elapsed.TotalSeconds | Should -BeGreaterThan 0.7
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 10
    }

    It 'Moves a folder link as a link and leaves its target (S-4)' {
        $target = New-TestFolder
        Write-Text (Join-Parts $target 'keep.txt') 'keep'
        New-FolderLink (Join-Parts $script:Root 'extern') $target
        Move-SwSetupEntry -Source (Join-Parts $script:Root 'extern') -Destination (Join-Parts $script:Root 'moved') -Seconds 5
        ([System.IO.File]::GetAttributes((Join-Parts $script:Root 'moved')) -band [System.IO.FileAttributes]::ReparsePoint) | Should -Not -Be 0
        Read-Text (Join-Parts $target 'keep.txt') | Should -BeExactly 'keep'
        @([System.IO.Directory]::GetFileSystemEntries($target)).Count | Should -Be 1
    }

    It '[W] Waits for a file in the folder to be closed (LB-1)' -Skip:(-not $script:IsWindowsHost) {
        $file = Join-Parts $script:Root 'lib' 'core' 'x.ps1'
        Write-Text $file 'x'
        $stream = [System.IO.File]::Open($file, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        $later = Start-Later 700 { param($Open) $Open.Dispose() } @($stream)
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        try { Move-SwSetupEntry -Source (Join-Parts $script:Root 'lib') -Destination (Join-Parts $script:Root 'old') -Seconds 10 } finally { Complete-Later $later }
        $watch.Elapsed.TotalSeconds | Should -BeGreaterThan 0.5
        Read-Text (Join-Parts $script:Root 'old' 'core' 'x.ps1') | Should -BeExactly 'x'
    }
}

Describe 'Replacing a file in one step (LB-6)' {
    BeforeEach {
        $script:Root = New-TestFolder
        $script:New = Join-Parts $script:Root 'new.ps1'
        $script:Target = Join-Parts $script:Root 'sweepr.ps1'
        Write-Text $script:New 'new'
        Write-Text $script:Target 'old'
    }
    AfterEach {
        foreach ($file in [System.IO.Directory]::GetFiles($script:Root)) { [System.IO.File]::SetAttributes($file, [System.IO.FileAttributes]::Normal) }
    }

    It 'Puts the source in the place of the destination and writes no output (LB-6)' {
        $output = @(Move-SwSetupFileOver -Source $script:New -Destination $script:Target -Seconds 5)
        $output.Count | Should -Be 0
        Read-Text $script:Target | Should -BeExactly 'new'
        [System.IO.File]::Exists($script:New) | Should -BeFalse
    }

    It 'Also restores the file when the destination is missing (LB-7)' {
        [System.IO.File]::Delete($script:Target)
        Move-SwSetupFileOver -Source $script:New -Destination $script:Target -Seconds 5
        Read-Text $script:Target | Should -BeExactly 'new'
    }

    It 'Removes the write protection of the destination before it replaces it (LB-6)' {
        # A second name of the old file shows its attributes after the replacement.
        $second = Join-Parts $script:Root 'second-name'
        [void](New-Item -ItemType HardLink -Path $second -Target $script:Target)
        [System.IO.File]::SetAttributes($script:Target, [System.IO.FileAttributes]::ReadOnly)
        Move-SwSetupFileOver -Source $script:New -Destination $script:Target -Seconds 5
        Read-Text $script:Target | Should -BeExactly 'new'
        ([System.IO.File]::GetAttributes($second) -band [System.IO.FileAttributes]::ReadOnly) | Should -Be 0
    }

    It 'Keeps the destination when the source is missing (LB-6)' {
        # A missing function would satisfy Should -Throw.
        Get-Command -Name Move-SwSetupFileOver -CommandType Function -ErrorAction Stop | Out-Null
        [System.IO.File]::Delete($script:New)
        { Move-SwSetupFileOver -Source $script:New -Destination $script:Target -Seconds 1 } | Should -Throw
        Read-Text $script:Target | Should -BeExactly 'old'
    }

    It '[W] Keeps the destination and fails after the given seconds while it is open (LB-6)' -Skip:(-not $script:IsWindowsHost) {
        $stream = [System.IO.File]::Open($script:Target, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        try { { Move-SwSetupFileOver -Source $script:New -Destination $script:Target -Seconds 1 } | Should -Throw } finally { $stream.Dispose() }
        Read-Text $script:Target | Should -BeExactly 'old'
        Read-Text $script:New | Should -BeExactly 'new'
    }

    It '[W] Never lets the destination be missing during 200 replacements (S-16)' -Skip:(-not $script:IsWindowsHost) {
        $stop = Join-Parts $script:Root 'stop'
        $ready = Join-Parts $script:Root 'ready'
        $quote = { param($Text) "'" + $Text.Replace("'", "''") + "'" }
        $watcher = '$missing = 0; [System.IO.File]::WriteAllText(' + (& $quote $ready) + ', ''''); while (-not [System.IO.File]::Exists(' + (& $quote $stop) +
            ')) { if (-not [System.IO.File]::Exists(' + (& $quote $script:Target) + ')) { $missing++ } }; exit [Math]::Min($missing, 250)'
        $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($watcher))
        $process = Start-Process -FilePath $script:Pwsh -ArgumentList "-NoProfile -NonInteractive -EncodedCommand $encoded" -PassThru -WindowStyle Hidden
        $null = $process.Handle
        try {
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            while (-not [System.IO.File]::Exists($ready) -and $watch.Elapsed.TotalSeconds -lt 60) { Start-Sleep -Milliseconds 50 }
            [System.IO.File]::Exists($ready) | Should -BeTrue
            foreach ($i in 1..200) {
                Write-Text $script:New "new $i"
                Move-SwSetupFileOver -Source $script:New -Destination $script:Target -Seconds 5
            }
        }
        finally {
            Write-Text $stop ''
            [void]$process.WaitForExit(60000)
        }
        $process.ExitCode | Should -Be 0
        Read-Text $script:Target | Should -BeExactly 'new 200'
    }

    It 'Has no delete call and writes no file itself (LB-6)' {
        $calls = @(Get-Calls $script:RecoveryFile | Where-Object { $_.Function -eq 'Move-SwSetupFileOver' })
        $calls.Count | Should -BeGreaterThan 0
        @($calls | Where-Object { $_.Kind -eq 'Command' -and ($script:DeleteCommands -contains $_.Name -or $script:WriteCommands -contains $_.Name -or $_.Name -eq 'Remove-SwSetupEntry') }) | Should -BeNullOrEmpty
        @($calls | Where-Object { $_.Kind -eq 'Method' -and ($script:DeleteMethods -contains $_.Name -or $script:WriteMethods -contains $_.Name) }) | Should -BeNullOrEmpty
    }

    It 'Never uses File.Replace (LB-6)' {
        @(Get-Calls $script:RecoveryFile | Where-Object { $_.Kind -eq 'Method' -and $_.Name -eq 'Replace' -and $_.Type -eq 'IO.File' }) | Should -BeNullOrEmpty
        (Read-Text $script:RecoveryFile) | Should -Not -Match 'ReplaceFile'
    }

    It 'Names the Windows call for the replacement (LB-6)' {
        (Read-Text $script:RecoveryFile) | Should -Match 'MoveFileExW'
    }
}

Describe 'Where recovery.ps1 may rename and write' {
    It 'Renames only inside Move-SwSetupEntry and Move-SwSetupFileOver (LB-11)' {
        $calls = @(Get-Calls $script:RecoveryFile)
        $moves = @($calls | Where-Object { ($_.Kind -eq 'Command' -and $script:MoveCommands -contains $_.Name) -or ($_.Kind -eq 'Method' -and $script:MoveMethods -contains $_.Name) })
        $moves.Count | Should -BeGreaterThan 0
        @($moves | Where-Object { @('Move-SwSetupEntry', 'Move-SwSetupFileOver') -notcontains $_.Function } | ForEach-Object { $_.Text }) | Should -BeNullOrEmpty
    }

    It 'Writes no file content, so the way back needs no free space (LB-7)' {
        $calls = @(Get-Calls $script:RecoveryFile)
        $calls.Count | Should -BeGreaterThan 0
        @($calls | Where-Object { ($_.Kind -eq 'Command' -and $script:WriteCommands -contains $_.Name) -or ($_.Kind -eq 'Method' -and $script:WriteMethods -contains $_.Name) } | ForEach-Object { $_.Text }) | Should -BeNullOrEmpty
    }
}
