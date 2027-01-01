# Sweepr - tests for the start of the installer of a fetched release in lib\setup\release.ps1:
# ConvertTo-SwReleaseArgument, Get-SwReleaseSystemFolder, Start-SwReleaseProcess and
# Start-SwReleaseInstaller.
#
# Rule numbers in the test names (LE-, S-) number the rules and the safety invariants of the release
# download.
#
# Platform notes:
#   - Get-SwReleaseSystemFolder is a mock that names a folder below $TestDrive, except where a test
#     says otherwise.
#   - Start-SwReleaseInstaller is tested with a mock for Start-SwReleaseProcess. The tests of
#     Start-SwReleaseProcess start the PowerShell that runs the tests, with scripts below $TestDrive.
#   - Tests marked [W] describe Windows, run on Windows only and start Windows PowerShell with a fake
#     install.ps1 below $TestDrive.

BeforeDiscovery {
    $script:HostIsWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:ReleaseFile = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'release.ps1')
    . $script:ReleaseFile
    $script:Host1 = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    $script:Fixed = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File '
    $script:Plain = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File '

    function script:New-Script([string]$Name, [string]$Content) {
        $folder = [System.IO.Path]::Combine($TestDrive, 's-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($folder)
        $path = [System.IO.Path]::Combine($folder, $Name)
        [System.IO.File]::WriteAllText($path, $Content, (New-Object System.Text.UTF8Encoding($true)))
        $path
    }
    function script:New-SystemFolder {
        $folder = [System.IO.Path]::Combine($TestDrive, 'sys-' + [guid]::NewGuid().ToString('N'), 'System32')
        [void][System.IO.Directory]::CreateDirectory($folder)
        $folder
    }
    function script:Get-ProcessAst {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ReleaseFile, [ref]$tokens, [ref]$errors)
        $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Start-SwReleaseProcess' }, $true)
    }
}

Describe 'ConvertTo-SwReleaseArgument' {
    It 'LE-9 puts <Value> between quotes as <Expected>' -ForEach @(
        @{ Value = 'abc'; Expected = '"abc"' }
        @{ Value = '-NoPrompt'; Expected = '"-NoPrompt"' }
        @{ Value = 'D:\Meine Tools\s'; Expected = '"D:\Meine Tools\s"' }
        @{ Value = 'D:\'; Expected = '"D:\\"' }
        @{ Value = 'D:\a\\'; Expected = '"D:\a\\\\"' }
        @{ Value = 'D:\a\\\'; Expected = '"D:\a\\\\\\"' }
        @{ Value = 'a\\b\c'; Expected = '"a\\b\c"' }
        @{ Value = "a&b'c"; Expected = "`"a&b'c`"" }
        @{ Value = 'a|b<c>d^e%PATH%!x;$(y)'; Expected = '"a|b<c>d^e%PATH%!x;$(y)"' }
        @{ Value = ''; Expected = '""' }
    ) {
        ConvertTo-SwReleaseArgument -Value $Value | Should -BeExactly $Expected
    }

    It 'LE-9 refuses a quote in the value <Value>' -ForEach @(
        @{ Value = '"' }
        @{ Value = 'a"b' }
        @{ Value = 'D:\x\"' }
        @{ Value = 'D:\x" -Uninstall "' }
    ) {
        ConvertTo-SwReleaseArgument -Value 'a' | Should -BeExactly '"a"'
        { ConvertTo-SwReleaseArgument -Value $Value } | Should -Throw
    }

    It 'LE-9 brings each value to a process as it was' {
        $script:SystemFolder = New-SystemFolder
        Mock Get-SwReleaseSystemFolder { $script:SystemFolder }
        $script = New-Script 'echo.ps1' '[System.IO.File]::WriteAllLines($args[0], [string[]]@($args | Select-Object -Skip 1), (New-Object System.Text.UTF8Encoding($false)))'
        $out = [System.IO.Path]::Combine($TestDrive, 'args-' + [guid]::NewGuid().ToString('N'))
        $values = @('D:\Meine Tools\s', 'D:\', 'D:\a\\', "a&b'c", 'a;b (c)', '$(whoami)', '%TEMP%!', ("x" + [char]0x00FC))
        $line = $script:Plain + ((@($script, $out) + $values | ForEach-Object { ConvertTo-SwReleaseArgument -Value $_ }) -join ' ')
        $code = Start-SwReleaseProcess -FilePath $script:Host1 -CommandLine $line
        $code | Should -Be 0
        $received = @([System.IO.File]::ReadAllLines($out, [System.Text.Encoding]::UTF8))
        $received.Count | Should -Be $values.Count
        for ($i = 0; $i -lt $values.Count; $i++) { $received[$i] | Should -BeExactly $values[$i] }
    }
}

Describe 'Get-SwReleaseSystemFolder' {
    It 'LE-1 gives the system folder that Windows names' {
        [string](Get-SwReleaseSystemFolder) | Should -BeExactly ([System.Environment]::SystemDirectory)
    }

    It 'S-3 does not follow SystemRoot, windir or ComSpec' {
        $trap = [System.IO.Path]::Combine($TestDrive, 'trap')
        $names = @('SystemRoot', 'windir', 'ComSpec', 'SystemDrive')
        $saved = @{}
        foreach ($name in $names) { $saved[$name] = [System.Environment]::GetEnvironmentVariable($name) }
        # Taken before the change: this is what Windows answers, not what the variables say.
        $expected = [System.Environment]::SystemDirectory
        try {
            foreach ($name in $names) { [System.Environment]::SetEnvironmentVariable($name, $trap) }
            $result = [string](Get-SwReleaseSystemFolder)
        }
        finally {
            foreach ($name in $names) { [System.Environment]::SetEnvironmentVariable($name, $saved[$name]) }
        }
        $result | Should -BeExactly $expected
    }
}

Describe 'Start-SwReleaseProcess' {
    BeforeEach {
        $script:SystemFolder = New-SystemFolder
        Mock Get-SwReleaseSystemFolder { $script:SystemFolder }
    }

    It 'LE-9 returns the exit code <Code> of the program' -ForEach @(
        @{ Code = 0 }, @{ Code = 1 }, @{ Code = 3 }
    ) {
        $script = New-Script 'exit.ps1' "exit $Code"
        $result = Start-SwReleaseProcess -FilePath $script:Host1 -CommandLine ($script:Plain + '"' + $script + '"')
        $result | Should -BeOfType [int]
        $result | Should -Be $Code
    }

    It 'LE-9 returns only after the program has ended' {
        $script = New-Script 'slow.ps1' 'Start-Sleep -Seconds 2; [System.IO.File]::WriteAllText($args[0], ''done'')'
        $out = [System.IO.Path]::Combine($TestDrive, 'slow-' + [guid]::NewGuid().ToString('N'))
        $null = Start-SwReleaseProcess -FilePath $script:Host1 -CommandLine ($script:Plain + '"' + $script + '" "' + $out + '"')
        [System.IO.File]::Exists($out) | Should -BeTrue
    }

    It 'LE-9 leaves the output of the program where the output of the caller goes' {
        $child = New-Script 'child.ps1' "[Console]::Out.WriteLine('from the installer')"
        $parent = New-Script 'parent.ps1' ("param(`$File, `$Exe)`n. `$File`nfunction Get-SwReleaseSystemFolder {{ `$PSScriptRoot }}`n`$null = Start-SwReleaseProcess -FilePath `$Exe -CommandLine ('{0}`"{1}`"')" -f $script:Plain, $child.Replace("'", "''"))
        $output = @(& $script:Host1 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $parent $script:ReleaseFile $script:Host1)
        $output -join "`n" | Should -Match 'from the installer'
    }

    It 'LE-9 throws when the program does not exist' {
        $missing = [System.IO.Path]::Combine($TestDrive, 'no', 'powershell.exe')
        $null = Get-Command Start-SwReleaseProcess -CommandType Function -ErrorAction Stop
        { Start-SwReleaseProcess -FilePath $missing -CommandLine '-NoLogo' } | Should -Throw
    }

    It 'LE-9 waits for the program in a finally block' {
        $function = Get-ProcessAst
        $function | Should -Not -BeNullOrEmpty
        $blocks = @($function.FindAll({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] }, $true) | Where-Object { $null -ne $_.Finally })
        @($blocks | Where-Object { $_.Finally.Extent.Text -match 'WaitForExit' }).Count | Should -BeGreaterThan 0
    }

    It 'LE-9 starts without the shell and without redirection' {
        $text = (Get-ProcessAst).Extent.Text
        $text | Should -Match 'UseShellExecute\s*=\s*\$false'
        $text | Should -Not -Match 'RedirectStandard|\.Verb\b|runas|CreateNoWindow\s*=\s*\$true'
    }

    It 'LE-9 starts in the system folder' {
        $script = New-Script 'where.ps1' '[System.IO.File]::WriteAllText($args[0], [System.Environment]::CurrentDirectory)'
        $out = [System.IO.Path]::Combine($TestDrive, 'cwd-' + [guid]::NewGuid().ToString('N'))
        $null = Start-SwReleaseProcess -FilePath $script:Host1 -CommandLine ($script:Plain + '"' + $script + '" "' + $out + '"')
        $received = [System.IO.File]::ReadAllText($out)
        [System.IO.Path]::GetFileName($received.TrimEnd('\', '/')) | Should -BeExactly 'System32'
        $received | Should -BeLike ('*' + [System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName($script:SystemFolder)) + '*')
        Should -Invoke Get-SwReleaseSystemFolder
    }

    It 'LE-9 [W] starts in the system folder of Windows' -Skip:(-not $script:HostIsWindows) {
        $script:SystemFolder = [System.Environment]::SystemDirectory
        $script = New-Script 'where.ps1' '[System.IO.File]::WriteAllText($args[0], [System.Environment]::CurrentDirectory)'
        $out = [System.IO.Path]::Combine($TestDrive, 'cwd-' + [guid]::NewGuid().ToString('N'))
        $null = Start-SwReleaseProcess -FilePath $script:Host1 -CommandLine ($script:Plain + '"' + $script + '" "' + $out + '"')
        [System.IO.File]::ReadAllText($out).TrimEnd('\') | Should -Be ([System.Environment]::SystemDirectory)
    }
}

Describe 'Start-SwReleaseInstaller' {
    BeforeEach {
        $script:Folder = [System.IO.Path]::Combine($TestDrive, 'work', 'files')
        $script:Installer = [System.IO.Path]::Combine($script:Folder, 'install.ps1')
        $script:Calls = New-Object System.Collections.Generic.List[object]
        $script:ExitCode = 0
        $script:SystemFolder = New-SystemFolder
        $script:PowerShellExe = [System.IO.Path]::Combine($script:SystemFolder, 'WindowsPowerShell', 'v1.0', 'powershell.exe')
        Mock Get-SwReleaseSystemFolder { $script:SystemFolder }
        Mock Start-SwReleaseProcess {
            $script:Calls.Add([pscustomobject]@{ FilePath = [string]$FilePath; CommandLine = [string]$CommandLine })
            $script:ExitCode
        }
    }

    It 'LE-9 starts install.ps1 of the folder with exactly this command line' {
        $null = Start-SwReleaseInstaller -Folder $script:Folder -Arguments @('-InstallDir', 'D:\Meine Tools\s', '-NoPrompt')
        $script:Calls.Count | Should -Be 1
        $script:Calls[0].CommandLine | Should -BeExactly ($script:Fixed + '"' + $script:Installer + '" "-InstallDir" "D:\Meine Tools\s" "-NoPrompt"')
    }

    It 'LE-9 passes the folder <Value> as <Expected>' -ForEach @(
        @{ Value = 'D:\'; Expected = '"D:\\"' }
        @{ Value = 'D:\x\'; Expected = '"D:\x\\"' }
        @{ Value = "D:\a&b'c"; Expected = "`"D:\a&b'c`"" }
    ) {
        $null = Start-SwReleaseInstaller -Folder $script:Folder -Arguments @('-InstallDir', $Value)
        $script:Calls[0].CommandLine | Should -BeExactly ($script:Fixed + '"' + $script:Installer + '" "-InstallDir" ' + $Expected)
    }

    It 'LE-9 adds nothing when there are no arguments' {
        $null = Start-SwReleaseInstaller -Folder $script:Folder -Arguments @()
        $script:Calls[0].CommandLine | Should -BeExactly ($script:Fixed + '"' + $script:Installer + '"')
    }

    It 'LE-9 returns the exit code <Code>' -ForEach @(
        @{ Code = 0 }, @{ Code = 1 }, @{ Code = 2 }, @{ Code = 3 }
    ) {
        $script:ExitCode = $Code
        $result = @(Start-SwReleaseInstaller -Folder $script:Folder -Arguments @())
        $result.Count | Should -Be 1
        $result[0] | Should -Be $Code
    }

    It 'LE-9 starts nothing for an argument with a quote' {
        { Start-SwReleaseInstaller -Folder $script:Folder -Arguments @('-InstallDir', 'D:\x" -Uninstall "') } | Should -Throw
        $script:Calls.Count | Should -Be 0
    }

    It 'S-13 starts powershell.exe below the system folder with its full path' {
        $null = Start-SwReleaseInstaller -Folder $script:Folder -Arguments @()
        $script:Calls[0].FilePath | Should -BeExactly $script:PowerShellExe
    }

    It 'S-3 S-13 does not take the program from SystemRoot, windir, ComSpec or PATH' {
        $trap = [System.IO.Path]::Combine($TestDrive, 'trap')
        $names = @('SystemRoot', 'windir', 'ComSpec', 'PATH', 'PSHOME')
        $saved = @{}
        foreach ($name in $names) { $saved[$name] = [System.Environment]::GetEnvironmentVariable($name) }
        try {
            foreach ($name in $names) { [System.Environment]::SetEnvironmentVariable($name, $trap) }
            $null = Start-SwReleaseInstaller -Folder $script:Folder -Arguments @()
        }
        finally {
            foreach ($name in $names) { [System.Environment]::SetEnvironmentVariable($name, $saved[$name]) }
        }
        $script:Calls[0].FilePath | Should -BeExactly $script:PowerShellExe
    }
}

Describe 'Start-SwReleaseInstaller with the system folder of Windows' {
    It 'S-13 [W] names powershell.exe of Windows' -Skip:(-not $script:HostIsWindows) {
        $script:Started = $null
        Mock Start-SwReleaseProcess { $script:Started = [string]$FilePath; 0 }
        $null = Start-SwReleaseInstaller -Folder ([System.IO.Path]::Combine($TestDrive, 'files')) -Arguments @()
        $expected = [System.IO.Path]::Combine([System.Environment]::SystemDirectory, 'WindowsPowerShell', 'v1.0', 'powershell.exe')
        $script:Started | Should -Be $expected
    }
}

Describe 'Start-SwReleaseInstaller with Windows PowerShell' {
    BeforeEach {
        $script:Folder = [System.IO.Path]::Combine($TestDrive, "w " + [guid]::NewGuid().ToString('N') + " & it's! " + [char]0x00FC)
        [void][System.IO.Directory]::CreateDirectory($script:Folder)
        $script:Out = [System.IO.Path]::Combine($script:Folder, 'received.txt')
        $installer = @'
param([string]$InstallDir, [switch]$NoPrompt)
[System.IO.File]::WriteAllText([System.IO.Path]::Combine($PSScriptRoot, 'received.txt'), "$InstallDir|$NoPrompt", (New-Object System.Text.UTF8Encoding($false)))
exit 3
'@
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($script:Folder, 'install.ps1'), $installer)
    }

    It 'LE-9 [W] brings <Value> to install.ps1 and returns its exit code' -Skip:(-not $script:HostIsWindows) -ForEach @(
        @{ Value = 'D:\' }
        @{ Value = "D:\Meine Tools\a & b's" }
    ) {
        $code = Start-SwReleaseInstaller -Folder $script:Folder -Arguments @('-InstallDir', $Value, '-NoPrompt')
        $code | Should -Be 3
        [System.IO.File]::ReadAllText($script:Out, [System.Text.Encoding]::UTF8) | Should -BeExactly "$Value|True"
    }

    It 'S-13 [W] does not start a powershell.exe of the current folder or of PATH' -Skip:(-not $script:HostIsWindows) {
        $trap = [System.IO.Path]::Combine($TestDrive, 'decoy-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($trap)
        [System.IO.File]::Copy([System.IO.Path]::Combine([System.Environment]::SystemDirectory, 'where.exe'), [System.IO.Path]::Combine($trap, 'powershell.exe'))
        $path = $env:PATH
        $current = [System.Environment]::CurrentDirectory
        Push-Location -LiteralPath $trap
        try {
            [System.Environment]::CurrentDirectory = $trap
            $env:PATH = $trap + ';' + $path
            $code = Start-SwReleaseInstaller -Folder $script:Folder -Arguments @('-InstallDir', 'D:\x')
        }
        finally {
            $env:PATH = $path
            [System.Environment]::CurrentDirectory = $current
            Pop-Location
        }
        $code | Should -Be 3
        [System.IO.File]::Exists($script:Out) | Should -BeTrue
    }
}
