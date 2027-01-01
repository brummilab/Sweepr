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
    $script:IsCore = $PSVersionTable.PSEdition -eq 'Core'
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
    $script:HostIsWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    # A harmless program that ends with 7 when it has a PSModulePath and with 0 when it has none.
    function script:Get-EnvironmentProbe {
        if ($script:HostIsWindows) {
            return @{
                FilePath    = [System.IO.Path]::Combine([System.Environment]::SystemDirectory, 'cmd.exe')
                CommandLine = '/d /c "if defined PSModulePath (exit 7) else (exit 0)"'
            }
        }
        @{ FilePath = '/bin/sh'; CommandLine = '-c "test -z ${PSModulePath+x} && exit 0; exit 7"' }
    }
    # The text of the error of a call, or '' when it went through.
    function script:Get-CallError([scriptblock]$Call) {
        try { $null = & $Call }
        catch [System.Management.Automation.CommandNotFoundException] { throw }
        catch { return [string]$_.Exception.Message }
        ''
    }
    function script:Get-UnusablePattern([string]$Path) {
        '^Cannot use ' + [regex]::Escape($Path) + ': .+\. Nothing was changed\.$'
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
        # Backslashes in front of a line break are not in front of the closing quote.
        @{ Value = "a\`n"; Expected = "`"a\`n`"" }
    ) {
        ConvertTo-SwReleaseArgument -Value $Value | Should -BeExactly $Expected
    }

    It 'LE-9 refuses a quote in the value <Value>' -ForEach @(
        @{ Value = '"' }
        @{ Value = 'a"b' }
        @{ Value = 'D:\x\"' }
        @{ Value = 'D:\x" -Uninstall "' }
        # Windows ends a command line at a null character.
        @{ Value = "a`0b" }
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

    It 'LE-9 names the program that does not exist' {
        $missing = [System.IO.Path]::Combine($TestDrive, 'no', 'powershell.exe')
        Get-CallError { Start-SwReleaseProcess -FilePath $missing -CommandLine '-NoLogo' } |
            Should -Match (Get-UnusablePattern $missing)
    }

    It 'LE-9 names a file that cannot be started' {
        $file = New-Script 'powershell.exe' 'this is not a program'
        Get-CallError { Start-SwReleaseProcess -FilePath $file -CommandLine '-NoLogo' } |
            Should -Match (Get-UnusablePattern $file)
    }

    It 'S-13 starts nothing for a program without an absolute path' {
        $script = New-Script 'mark.ps1' '[System.IO.File]::WriteAllText($args[0], ''started'')'
        $out = [System.IO.Path]::Combine($TestDrive, 'mark-' + [guid]::NewGuid().ToString('N'))
        # The name alone: Windows and .NET would look for it, also beside the running PowerShell.
        $name = [System.IO.Path]::GetFileName($script:Host1)
        $line = $script:Plain + '"' + $script + '" "' + $out + '"'
        Get-CallError { Start-SwReleaseProcess -FilePath $name -CommandLine $line } | Should -Match (Get-UnusablePattern $name)
        [System.IO.File]::Exists($out) | Should -BeFalse
    }

    # Only a script without any try shows whether the function stops by itself.
    It 'S-13 starts nothing for such a program, also for a caller that goes on after errors' {
        $child = @'
param($ReleaseFile, $Out)
$ErrorActionPreference = 'SilentlyContinue'
. $ReleaseFile
function Get-SwReleaseSystemFolder { $PSScriptRoot }
$name = [System.IO.Path]::GetFileName([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName)
$mark = [System.IO.Path]::Combine($PSScriptRoot, 'mark.ps1')
$line = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" "{1}"' -f $mark, $Out
$code = Start-SwReleaseProcess -FilePath $name -CommandLine $line
"returned:$code"
'@
        $caller = New-Script 'careless.ps1' $child
        $null = [System.IO.File]::WriteAllText([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($caller), 'mark.ps1'),
            '[System.IO.File]::WriteAllText($args[0], ''started'')')
        $out = [System.IO.Path]::Combine($TestDrive, 'careless-' + [guid]::NewGuid().ToString('N'))
        $output = @(& $script:Host1 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $caller $script:ReleaseFile $out)
        $output -join ' ' | Should -BeExactly 'returned:'
        [System.IO.File]::Exists($out) | Should -BeFalse
    }

    It 'LE-9 takes PSModulePath from the program in PowerShell 7 and keeps its own' -Skip:(-not $script:IsCore) {
        $saved = $env:PSModulePath
        $marker = $saved + [System.IO.Path]::PathSeparator + [System.IO.Path]::Combine($TestDrive, 'modules')
        $probe = Get-EnvironmentProbe
        try {
            $env:PSModulePath = $marker
            $code = Start-SwReleaseProcess @probe
            $after = $env:PSModulePath
        }
        finally { $env:PSModulePath = $saved }
        $code | Should -Be 0
        $after | Should -BeExactly $marker
    }

    It 'LE-9 keeps its own PSModulePath when the program does not start' {
        $saved = $env:PSModulePath
        $missing = [System.IO.Path]::Combine($TestDrive, 'no', 'powershell.exe')
        try {
            $text = Get-CallError { Start-SwReleaseProcess -FilePath $missing -CommandLine '-NoLogo' }
            $after = $env:PSModulePath
        }
        finally { $env:PSModulePath = $saved }
        $text | Should -Not -BeNullOrEmpty
        $after | Should -BeExactly $saved
    }

    It 'LE-9 passes the rest of the environment on' {
        $probe = Get-EnvironmentProbe
        $probe.CommandLine = $probe.CommandLine.Replace('PSModulePath', 'SWEEPR_TEST_MARK')
        try {
            $env:SWEEPR_TEST_MARK = '1'
            $code = Start-SwReleaseProcess @probe
        }
        finally { Remove-Item -LiteralPath 'env:SWEEPR_TEST_MARK' -ErrorAction SilentlyContinue }
        $code | Should -Be 7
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

    It 'LE-9 takes no arguments at all as an empty list' {
        $null = Start-SwReleaseInstaller -Folder $script:Folder -Arguments $null
        $script:Calls.Count | Should -Be 1
        $script:Calls[0].CommandLine | Should -BeExactly ($script:Fixed + '"' + $script:Installer + '"')
    }

    It 'S-13 starts nothing for a folder without an absolute path' {
        $text = Get-CallError { Start-SwReleaseInstaller -Folder 'files' -Arguments @() }
        $text | Should -Match '^Cannot use files: .+\. Nothing was changed\.$'
        $script:Calls.Count | Should -Be 0
    }

    It 'LE-9 starts nothing for an argument with a null character' {
        Get-CallError { Start-SwReleaseInstaller -Folder $script:Folder -Arguments @('-InstallDir', "D:\x`0y") } |
            Should -Not -BeNullOrEmpty
        $script:Calls.Count | Should -Be 0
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

Describe 'Start-SwReleaseInstaller when Windows PowerShell does not start' {
    It 'LE-9 names the program in the system folder' {
        $script:SystemFolder = New-SystemFolder
        Mock Get-SwReleaseSystemFolder { $script:SystemFolder }
        $program = [System.IO.Path]::Combine($script:SystemFolder, 'WindowsPowerShell', 'v1.0', 'powershell.exe')
        $folder = [System.IO.Path]::Combine($TestDrive, 'files')
        Get-CallError { Start-SwReleaseInstaller -Folder $folder -Arguments @() } | Should -Match (Get-UnusablePattern $program)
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

    It 'LE-9 [W] lets install.ps1 use Get-FileHash, also when PowerShell 7 starts it' -Skip:(-not $script:HostIsWindows) {
        $installer = @'
try {
    if ((Get-FileHash -LiteralPath $PSCommandPath -ErrorAction Stop).Hash.Length -eq 64) { exit 0 }
}
catch { $null = $_ }
exit 9
'@
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($script:Folder, 'install.ps1'), $installer)
        $before = $env:PSModulePath
        Start-SwReleaseInstaller -Folder $script:Folder -Arguments @() | Should -Be 0
        $env:PSModulePath | Should -BeExactly $before
    }

    # A parent process can hand over Path and PATH; PowerShell and cmd cannot make such an environment,
    # so the test calls CreateProcess with a block of its own.
    It 'LE-9 [W] starts the installer from Windows PowerShell with Path and PATH in the environment' -Skip:(-not $script:HostIsWindows) {
        if (-not ('SweeprTest.RawProcess' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace SweeprTest {
    public static class RawProcess {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct StartupInfo {
            public int cb; public string reserved; public string desktop; public string title;
            public int x; public int y; public int xSize; public int ySize; public int xChars; public int yChars;
            public int fill; public int flags; public short show; public short reserved2; public IntPtr reserved3;
            public IntPtr input; public IntPtr output; public IntPtr error;
        }
        [StructLayout(LayoutKind.Sequential)]
        private struct ProcessInformation { public IntPtr process; public IntPtr thread; public int processId; public int threadId; }
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool CreateProcessW(string application, System.Text.StringBuilder commandLine, IntPtr processAttributes,
            IntPtr threadAttributes, bool inheritHandles, int flags, IntPtr environment, string currentDirectory,
            ref StartupInfo startupInfo, out ProcessInformation information);
        [DllImport("kernel32.dll")] private static extern int WaitForSingleObject(IntPtr handle, int milliseconds);
        [DllImport("kernel32.dll")] private static extern bool GetExitCodeProcess(IntPtr process, out int code);
        [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
        public static int Run(string application, string commandLine, string environmentBlock) {
            StartupInfo startup = new StartupInfo();
            startup.cb = Marshal.SizeOf(typeof(StartupInfo));
            ProcessInformation information;
            IntPtr block = Marshal.StringToHGlobalUni(environmentBlock);
            try {
                // CREATE_UNICODE_ENVIRONMENT and CREATE_NO_WINDOW
                if (!CreateProcessW(application, new System.Text.StringBuilder(commandLine), IntPtr.Zero, IntPtr.Zero, false,
                        0x400 | 0x08000000, block, null, ref startup, out information)) {
                    throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
                }
                WaitForSingleObject(information.process, 60000);
                int code;
                GetExitCodeProcess(information.process, out code);
                CloseHandle(information.thread);
                CloseHandle(information.process);
                return code;
            }
            finally { Marshal.FreeHGlobal(block); }
        }
    }
}
'@
        }
        $child = @'
param($ReleaseFile, $Out)
try {
    . $ReleaseFile
    # Without both spellings in the environment .NET can list it, and the test would show nothing.
    $twice = $false
    # PowerShell hides an exception of a property, not one of the method behind it.
    try { $null = (New-Object System.Diagnostics.ProcessStartInfo).get_EnvironmentVariables() }
    catch { $twice = $true }
    $cmd = [System.IO.Path]::Combine([System.Environment]::SystemDirectory, 'cmd.exe')
    $text = '{0}|{1}' -f $twice, (Start-SwReleaseProcess -FilePath $cmd -CommandLine '/d /c exit 5')
}
catch { $text = '{0}|{1}' -f $twice, $_.Exception.Message }
[System.IO.File]::WriteAllText($Out, $text)
'@
        $script = [System.IO.Path]::Combine($script:Folder, 'twice.ps1')
        $out = [System.IO.Path]::Combine($script:Folder, 'twice.txt')
        [System.IO.File]::WriteAllText($script, $child)
        $block = New-Object System.Text.StringBuilder
        foreach ($entry in [System.Environment]::GetEnvironmentVariables().GetEnumerator()) {
            if ($entry.Key -eq 'Path' -or $entry.Key -eq 'PSModulePath') { continue }
            $null = $block.Append($entry.Key + '=' + $entry.Value + [char]0)
        }
        $null = $block.Append('Path=' + $env:PATH + [char]0)
        $null = $block.Append('PATH=' + $env:PATH + [char]0)
        $null = $block.Append([char]0)
        $program = [System.IO.Path]::Combine([System.Environment]::SystemDirectory, 'WindowsPowerShell', 'v1.0', 'powershell.exe')
        $line = '"{0}" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{1}" "{2}" "{3}"' -f $program, $script, $script:ReleaseFile, $out
        $null = [SweeprTest.RawProcess]::Run($program, $line, $block.ToString())
        [System.IO.File]::ReadAllText($out) | Should -BeExactly 'True|5'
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
