# Sweepr - tests for the basic release build functions: starting go, git and gh, reading the version and building
# a Go program. Only git is started for real.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Functions = [System.IO.Path]::Combine($script:RepoRoot, 'scripts', 'release-functions.ps1')
    . $script:Functions
    $script:Shell = (Get-Process -Id $PID).Path

    function script:New-Folder([string]$Name = '') {
        if (-not $Name) { $Name = [guid]::NewGuid().ToString('N').Substring(0, 8) }
        $path = [System.IO.Path]::GetFullPath((Join-Path $TestDrive $Name))
        $null = [System.IO.Directory]::CreateDirectory($path)
        return $path
    }
    function script:Get-Problem([scriptblock]$Call) {
        try { $null = & $Call }
        catch { return [string]$_.Exception.Message }
        return $null
    }
}

Describe 'Invoke-SwBuildTool' {
    It 'returns the exit code and the standard output of the program' {
        $result = Invoke-SwBuildTool -FilePath 'git' -ArgumentList @('--version') -WorkingDirectory (New-Folder)
        $result.ExitCode | Should -Be 0
        $result.Output | Should -BeOfType [string]
        $result.Output | Should -Match '\Agit version '
    }

    It 'hands over each argument as one, also with spaces' {
        $folder = New-Folder 'a folder with spaces'
        $written = Invoke-SwBuildTool -FilePath 'git' -ArgumentList @('config', '--file', (Join-Path $folder 'a file'), 'demo.key', 'two words') -WorkingDirectory $folder
        $written.ExitCode | Should -Be 0
        $read = Invoke-SwBuildTool -FilePath 'git' -ArgumentList @('config', '--file', (Join-Path $folder 'a file'), '--get', 'demo.key') -WorkingDirectory $folder
        $read.Output.TrimEnd() | Should -BeExactly 'two words'
    }

    It 'runs the program in the working directory' {
        $folder = New-Folder
        $null = Invoke-SwBuildTool -FilePath 'git' -ArgumentList @('config', '--file', 'here.cfg', 'demo.key', 'value') -WorkingDirectory $folder
        [System.IO.File]::Exists((Join-Path $folder 'here.cfg')) | Should -BeTrue
    }

    It 'gives the additional environment to the program only' {
        $before = @($env:GIT_AUTHOR_NAME, $env:GIT_AUTHOR_EMAIL)
        $result = Invoke-SwBuildTool -FilePath 'git' -ArgumentList @('var', 'GIT_AUTHOR_IDENT') -WorkingDirectory (New-Folder) -Environment @{
            GIT_AUTHOR_NAME = 'Example Child'; GIT_AUTHOR_EMAIL = 'child@example.invalid'
        }
        $result.Output | Should -Match ([regex]::Escape('Example Child <child@example.invalid>'))
        $env:GIT_AUTHOR_NAME | Should -Be $before[0]
        $env:GIT_AUTHOR_EMAIL | Should -Be $before[1]
    }

    It 'returns a failure as exit code and leaves the error output out of Output' {
        $result = Invoke-SwBuildTool -FilePath 'git' -ArgumentList @('-C', 'no-such-folder', 'status') -WorkingDirectory (New-Folder)
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Not -Match 'no-such-folder'
    }

    It 'does not wait without an end for a program with a lot of output' {
        $folder = New-Folder
        $content = ('x' * 100 + "`n") * 3000
        [System.IO.File]::WriteAllText((Join-Path $folder 'large.txt'), $content)
        $null = & git init -q $folder
        $hash = [string](& git -C $folder -c core.autocrlf=false hash-object -w large.txt)
        # In a process of its own, so that a wait without an end can be cut off.
        $probe = Join-Path $folder 'probe.ps1'
        [System.IO.File]::WriteAllText($probe, @"
. '$($script:Functions.Replace("'", "''"))'
`$result = Invoke-SwBuildTool -FilePath git -ArgumentList @('cat-file', 'blob', '$($hash.Trim())') -WorkingDirectory '$($folder.Replace("'", "''"))'
"`$(`$result.ExitCode) `$(`$result.Output.TrimEnd().Length)"
"@)
        $info = [System.Diagnostics.ProcessStartInfo]::new()
        $info.FileName = $script:Shell
        $info.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $probe + '"'
        $info.UseShellExecute = $false
        $info.RedirectStandardOutput = $true
        $process = [System.Diagnostics.Process]::Start($info)
        $output = $process.StandardOutput.ReadToEndAsync()
        if (-not $process.WaitForExit(60000)) {
            $process.Kill()
            throw 'Invoke-SwBuildTool did not return'
        }
        $output.Result.Trim() | Should -BeExactly ('0 ' + $content.TrimEnd().Length)
    }

    It 'names a program that is not there' {
        $problem = Get-Problem { Invoke-SwBuildTool -FilePath 'sweepr-no-such-program' -ArgumentList @('x') -WorkingDirectory (New-Folder) }
        $problem | Should -Match 'sweepr-no-such-program'
    }
}

Describe 'Get-SwBuildVersion' {
    It 'RA-1 reads the version "<Version>" without surrounding blanks and line ends' -ForEach @(
        @{ Version = '0.2.0'; Text = "0.2.0`n" }
        @{ Version = '0.0.0'; Text = '0.0.0' }
        @{ Version = '10.0.99999'; Text = "  10.0.99999 `r`n`r`n" }
    ) {
        $root = New-Folder
        [System.IO.File]::WriteAllText((Join-Path $root 'VERSION'), $Text)
        Get-SwBuildVersion -Root $root | Should -BeExactly $Version
    }

    It 'RA-1 refuses <Label> and says what it read' -ForEach @(
        @{ Label = 'two numbers'; Text = '0.2' }
        @{ Label = 'four numbers'; Text = '0.2.0.1' }
        @{ Label = 'a leading zero'; Text = '01.2.3' }
        @{ Label = 'a leading zero in the last number'; Text = '0.2.00' }
        @{ Label = 'a prerelease'; Text = '0.2.0-beta.1' }
        @{ Label = 'a tag name'; Text = 'v0.2.0' }
        @{ Label = 'a number that is too large'; Text = '0.2.100000' }
        @{ Label = 'a second line'; Text = "0.2.0`n0.3.0" }
    ) {
        $root = New-Folder
        [System.IO.File]::WriteAllText((Join-Path $root 'VERSION'), "$Text`n")
        $problem = Get-Problem { Get-SwBuildVersion -Root $root }
        $problem | Should -Not -BeNullOrEmpty
        $problem.Contains($Text.Split("`n")[0]) | Should -BeTrue -Because $problem
    }

    It 'RA-1 refuses digits outside ASCII' {
        $root = New-Folder
        [System.IO.File]::WriteAllText((Join-Path $root 'VERSION'), ('0.2.1' + [char]0x0663), [System.Text.UTF8Encoding]::new($false))
        Get-Problem { Get-SwBuildVersion -Root $root } | Should -Not -BeNullOrEmpty
    }

    It 'RA-1 refuses <Label>' -ForEach @(
        @{ Label = 'an empty file'; Text = '' }
        @{ Label = 'a missing file'; Text = $null }
    ) {
        $root = New-Folder
        if ($null -ne $Text) { [System.IO.File]::WriteAllText((Join-Path $root 'VERSION'), $Text) }
        Get-Problem { Get-SwBuildVersion -Root $root } | Should -Not -BeNullOrEmpty
    }
}

Describe 'Invoke-SwBuildProgram' {
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        $script:Answer = [pscustomobject]@{ ExitCode = 0; Output = '' }
        $script:SavedVariables = @{}
        foreach ($variable in 'CGO_ENABLED', 'GOOS', 'GOARCH') { $script:SavedVariables[$variable] = [System.Environment]::GetEnvironmentVariable($variable) }
        [System.Environment]::SetEnvironmentVariable('CGO_ENABLED', $null)
        [System.Environment]::SetEnvironmentVariable('GOOS', 'plan9')
        [System.Environment]::SetEnvironmentVariable('GOARCH', 'arm')
        Mock Invoke-SwBuildTool {
            # What the program would see: the additional environment over that of this process.
            $seen = @{}
            foreach ($variable in 'CGO_ENABLED', 'GOOS', 'GOARCH') {
                $seen[$variable] = [System.Environment]::GetEnvironmentVariable($variable)
                if ($Environment -and $Environment.ContainsKey($variable)) { $seen[$variable] = [string]$Environment[$variable] }
            }
            $script:Calls.Add([pscustomobject]@{ FilePath = $FilePath; Words = [string[]]$ArgumentList; Folder = $WorkingDirectory; Seen = $seen })
            return $script:Answer
        }
    }
    AfterEach {
        foreach ($variable in $script:SavedVariables.Keys) { [System.Environment]::SetEnvironmentVariable($variable, $script:SavedVariables[$variable]) }
    }

    It 'RB-1 builds <Name> for 64-bit Windows without cgo, symbols and paths of this computer' -ForEach @(
        @{ Name = 'analyze' }
        @{ Name = 'status' }
        @{ Name = 'sw' }
    ) {
        $root = New-Folder
        $out = Join-Path (New-Folder) 'program.exe'
        Invoke-SwBuildProgram -Root $root -Name $Name -OutFile $out
        $script:Calls.Count | Should -Be 1
        $call = $script:Calls[0]
        [System.IO.Path]::GetFileNameWithoutExtension($call.FilePath) | Should -BeExactly 'go'
        $call.Words[0] | Should -BeExactly 'build'
        $call.Words[-1] | Should -BeExactly "./cmd/$Name"
        $line = $call.Words -join ' '
        $call.Words | Should -Contain '-trimpath'
        $line | Should -Match '-ldflags'
        $line | Should -Match '(^|[ ="])-s($|[ "])'
        $line | Should -Match '(^|[ ="])-w($|[ "])'
        $line | Should -Not -MatchExactly '(^|[ ="])-X($|[ "=])'
        $target = $call.Words[[array]::IndexOf($call.Words, '-o') + 1]
        if ($line -cmatch '(^| )-o=') { $target = (@($call.Words -cmatch '\A-o=')[0]).Substring(3) }
        [System.IO.Path]::GetFullPath($target) | Should -BeExactly ([System.IO.Path]::GetFullPath($out))
        [System.IO.Path]::GetFullPath($call.Folder).TrimEnd('\', '/') | Should -BeExactly $root
        $call.Seen.CGO_ENABLED | Should -BeExactly '0'
        $call.Seen.GOOS | Should -BeExactly 'windows'
        $call.Seen.GOARCH | Should -BeExactly 'amd64'
        $env:GOOS | Should -BeExactly 'plan9'
        $env:GOARCH | Should -BeExactly 'arm'
        $env:CGO_ENABLED | Should -BeNullOrEmpty
    }

    It 'RB-1 names the program and what go said when the build fails, and leaves the environment' {
        $script:Answer = [pscustomobject]@{ ExitCode = 2; Output = 'main.go:3: undefined: Example' }
        $root = New-Folder
        $problem = Get-Problem { Invoke-SwBuildProgram -Root $root -Name status -OutFile (Join-Path $root 'status.exe') }
        $problem | Should -Match 'status'
        $problem.Contains('undefined: Example') | Should -BeTrue -Because $problem
        $env:GOOS | Should -BeExactly 'plan9'
        $env:GOARCH | Should -BeExactly 'arm'
        $env:CGO_ENABLED | Should -BeNullOrEmpty
    }
}
