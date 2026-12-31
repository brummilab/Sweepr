# Sweepr - tests for how a registered uninstall command is split into program and arguments and which programs
# may be started at all (Split-SwUninstallCommand, loaded together with lib\uninstall\removal.ps1).
#
# Rule numbers in the test names (UB-) number the rules of the uninstall command's behavior.
# Paths are built below $TestDrive with the separator of the host; a leading "/" counts like a drive path.

BeforeDiscovery {
    $script:HostIsWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'removal.ps1'))
    $script:OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $script:Counter = 0

    function script:P {
        param([string]$Base, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Parts)
        $result = $Base
        foreach ($part in $Parts) { $result = [System.IO.Path]::Combine($result, $part) }
        $result
    }
    function script:New-TestDir([string]$Path) { [void][System.IO.Directory]::CreateDirectory($Path); $Path }
    function script:New-TestFile([string]$Path) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, 'MZ')
        $Path
    }
    function script:Split-TestCommand([AllowNull()][string]$Command) { Split-SwUninstallCommand -Command $Command }
}

Describe 'Split-SwUninstallCommand' {
    BeforeEach {
        $script:Counter++
        $script:Work = New-TestDir (P $TestDrive ('s' + $script:Counter))
        $script:Win = New-TestDir (P $script:Work 'win')
        $script:Sys = New-TestDir (P $script:Win 'System32')
        $script:SavedCwd = [System.Environment]::CurrentDirectory
        $script:SavedPath = $env:PATH
        Mock Get-SwUninstallSystemFolder { $script:Sys }
        Mock Test-SwUninstallFixedDrive { $true }
    }
    AfterEach {
        [System.Environment]::CurrentDirectory = $script:SavedCwd
        $env:PATH = $script:SavedPath
        [System.Environment]::SetEnvironmentVariable('SWTEST_DIR', [NullString]::Value)
    }

    It 'UB-1 gives nothing for <Label>' -TestCases @(
        @{ Label = 'an empty text'; Text = '' }
        @{ Label = 'null'; Text = $null }
        @{ Label = 'blanks only'; Text = '   ' }
    ) {
        Split-TestCommand $Text | Should -BeNullOrEmpty
    }

    It 'UB-1 takes the text up to the next quote as the program and trims the arguments' {
        $exe = New-TestFile (P $script:Work 'My App' 'un.exe')
        $result = Split-TestCommand ('  "' + $exe + '"   /x "a b"   ')
        $result.FilePath | Should -Be $exe
        $result.Arguments | Should -BeExactly '/x "a b"'
    }

    It 'UB-1 gives nothing for an opening quote without a closing one' {
        $exe = New-TestFile (P $script:Work 'un.exe')
        Split-TestCommand ('"' + $exe + ' /x') | Should -BeNullOrEmpty
    }

    It 'UB-1 takes an unquoted path with spaces when only one start of it is a file' {
        $exe = New-TestFile (P $script:Work 'My App' 'un.exe')
        $result = Split-TestCommand ($exe + ' /x')
        $result.FilePath | Should -Be $exe
        $result.Arguments | Should -BeExactly '/x'
    }

    It 'UB-1 gives nothing when two starts of an unquoted path are files' {
        $exe = New-TestFile (P $script:Work 'My App' 'un.exe')
        $null = New-TestFile (P $script:Work 'My')
        Split-TestCommand ($exe + ' /x') | Should -BeNullOrEmpty
    }

    It 'UB-1 gives nothing when no start of an unquoted path is a file' {
        Split-TestCommand ((P $script:Work 'My App' 'un.exe') + ' /x') | Should -BeNullOrEmpty
    }

    It 'UB-1 takes an unquoted program without arguments' {
        $exe = New-TestFile (P $script:Work 'un.exe')
        $result = Split-TestCommand $exe
        $result.FilePath | Should -Be $exe
        $result.Arguments | Should -BeExactly ''
    }

    It 'UB-1 ignores a start of an unquoted path that ends with a space' {
        $exe = New-TestFile (P $script:Work 'un.exe')
        $null = New-TestFile ($exe + ' ')
        $result = Split-TestCommand ($exe + '  /S')
        $result.FilePath | Should -BeExactly $exe
        $result.Arguments | Should -BeExactly '/S'
    }

    It 'UB-1 expands environment variables' {
        $exe = New-TestFile (P $script:Work 'un.exe')
        [System.Environment]::SetEnvironmentVariable('SWTEST_DIR', $script:Work)
        $result = Split-TestCommand ('"%SWTEST_DIR%' + [System.IO.Path]::DirectorySeparatorChar + 'un.exe" /x')
        $result.FilePath | Should -Be $exe
    }

    It 'UB-1 treats square brackets in a path literally (<Label>)' -TestCases @(
        @{ Label = 'quoted'; Quote = '"' }
        @{ Label = 'unquoted'; Quote = '' }
    ) {
        $exe = New-TestFile (P $script:Work 'App [x]' 'un.exe')
        $null = New-TestFile (P $script:Work 'App x' 'un.exe')
        $result = Split-TestCommand ($Quote + $exe + $Quote + ' /x')
        $result.FilePath | Should -BeExactly $exe
    }

    It 'UB-2 resolves a bare name in the system folder' {
        $msi = New-TestFile (P $script:Sys 'MsiExec.exe')
        $result = Split-TestCommand 'MsiExec.exe /I{11111111-2222-3333-4444-555555555555}'
        $result.FilePath | Should -BeExactly $msi
        $result.Arguments | Should -BeExactly '/I{11111111-2222-3333-4444-555555555555}'
    }

    It 'UB-2 adds .exe to a bare name without an extension' {
        $tool = New-TestFile (P $script:Sys 'helper.exe')
        (Split-TestCommand 'helper /x').FilePath | Should -Be $tool
    }

    It 'UB-2 resolves a bare name in the Windows folder, the parent of the system folder' {
        $tool = New-TestFile (P $script:Win 'wintool.exe')
        (Split-TestCommand 'wintool.exe /x').FilePath | Should -Be $tool
    }

    It 'UB-2 gives nothing for a bare name that is in neither folder' {
        Split-TestCommand 'uninstall.exe /S' | Should -BeNullOrEmpty
    }

    It 'UB-2 never resolves a bare name over PATH or the working folder' {
        $folder = New-TestDir (P $script:Work 'elsewhere')
        $null = New-TestFile (P $folder 'elsewhere-tool.exe')
        $env:PATH = $folder + [System.IO.Path]::PathSeparator + $env:PATH
        [System.Environment]::CurrentDirectory = $folder
        Push-Location -LiteralPath $folder
        try {
            Split-TestCommand 'elsewhere-tool.exe /x' | Should -BeNullOrEmpty
            Split-TestCommand 'elsewhere-tool /x' | Should -BeNullOrEmpty
        }
        finally { Pop-Location }
    }

    It 'UB-2 gives nothing for <Label>' -TestCases @(
        @{ Label = 'a relative path with a dot'; Text = '.\un.exe /x' }
        @{ Label = 'a relative path with a slash'; Text = './un.exe /x' }
        @{ Label = 'a relative path with a folder'; Text = 'sub\un.exe /x' }
        @{ Label = 'a UNC path'; Text = '\\server\share\un.exe /x' }
        @{ Label = 'a quoted UNC path'; Text = '"\\server\share\un.exe" /x' }
        @{ Label = 'a device path'; Text = '\\?\C:\Tools\un.exe' }
        @{ Label = 'a URL'; Text = 'https://example.com/un.exe' }
    ) {
        $folder = New-TestDir (P $script:Work 'cwd')
        $null = New-TestFile (P $folder 'un.exe')
        $null = New-TestFile (P $folder 'sub' 'un.exe')
        [System.Environment]::CurrentDirectory = $folder
        Split-TestCommand $Text | Should -BeNullOrEmpty
    }

    It 'UB-2 accepts a program with the extension <Extension>' -TestCases @(
        @{ Extension = '.exe' }, @{ Extension = '.com' }, @{ Extension = '.bat' }, @{ Extension = '.cmd' }, @{ Extension = '.EXE' }
    ) {
        $exe = New-TestFile (P $script:Work ('un' + $Extension))
        (Split-TestCommand ('"' + $exe + '"')).FilePath | Should -BeExactly $exe
    }

    It 'UB-2 gives nothing for a file with the extension "<Extension>"' -TestCases @(
        @{ Extension = '.txt' }, @{ Extension = '.msi' }, @{ Extension = '.ps1' }, @{ Extension = '.vbs' }, @{ Extension = '' }
    ) {
        $file = New-TestFile (P $script:Work ('un' + $Extension))
        Split-TestCommand ('"' + $file + '"') | Should -BeNullOrEmpty
    }

    It 'UB-2 gives nothing for a program that does not exist or is a folder' {
        $folder = New-TestDir (P $script:Work 'folder.exe')
        Split-TestCommand ('"' + $folder + '"') | Should -BeNullOrEmpty
        Split-TestCommand ('"' + (P $script:Work 'gone.exe') + '"') | Should -BeNullOrEmpty
    }

    It 'UB-2 gives nothing when the drive of the program is not fixed' {
        $exe = New-TestFile (P $script:Work 'un.exe')
        Mock Test-SwUninstallFixedDrive { $false }
        Split-TestCommand ('"' + $exe + '"') | Should -BeNullOrEmpty
    }
}

Describe 'Split-SwUninstallCommand on real Windows' {
    BeforeAll {
        if ($script:OnWindows) {
            $script:RealSystem = [System.Environment]::SystemDirectory
        }
    }

    It 'UB-1 [W] resolves %SystemRoot%, rundll32.exe and MsiExec.exe in the system folder' -Skip:(-not $script:HostIsWindows) {
        $expanded = Split-SwUninstallCommand -Command '%SystemRoot%\System32\msiexec.exe /X{11111111-2222-3333-4444-555555555555}'
        $expanded.FilePath | Should -Be (Join-Path $script:RealSystem 'msiexec.exe')
        $expanded.Arguments | Should -BeExactly '/X{11111111-2222-3333-4444-555555555555}'

        $rundll = Split-SwUninstallCommand -Command 'rundll32.exe some.dll,Remove'
        $rundll.FilePath | Should -Be (Join-Path $script:RealSystem 'rundll32.exe')
        $rundll.Arguments | Should -BeExactly 'some.dll,Remove'

        $msi = Split-SwUninstallCommand -Command 'MsiExec.exe /X{11111111-2222-3333-4444-555555555555}'
        $msi.FilePath | Should -Be (Join-Path $script:RealSystem 'msiexec.exe')
    }

    It 'UB-1 [W] splits an unquoted path followed by two spaces' -Skip:(-not $script:HostIsWindows) {
        $exe = New-TestFile (P $TestDrive 'twospaces' 'un.exe')
        $result = Split-SwUninstallCommand -Command ($exe + '  /S')
        $result.FilePath | Should -Be $exe
        $result.Arguments | Should -BeExactly '/S'
    }
}
