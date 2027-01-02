# Sweepr - tests of scripts/gate.sh and of its shares: gate.sh --part <i>/<n>.
#
# Every run is a copy of the scripts in a small folder of its own below TestDrive, with made-up test files and
# stand-ins for go and gofmt. The gate, its PowerShell part and Pester are the real ones. The child process is
# told the Pester of this run, so that nothing is downloaded. The runs are started together, as each one is a
# process of its own.
#
# The gate is a bash script; these tests run where its PowerShell part uses the list of known failures.

BeforeDiscovery {
    # The gate knows these two versions of Pester and would try to install any other.
    $script:CanRun = [System.Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT -and
    [string]@(Get-Module -Name Pester)[0].Version -in '6.2.0', '5.7.1'
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot

    function script:Join-Parts([string]$Base, [string]$Relative) {
        return [System.IO.Path]::Combine([string[]](@($Base) + $Relative.Split('/')))
    }
    function script:Write-Text([string]$Path, [string]$Text) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Text)
    }
    function script:Get-Ordinal([string[]]$Names) {
        $sorted = [string[]]@($Names)
        [System.Array]::Sort($sorted, [System.StringComparer]::Ordinal)
        return $sorted
    }

    # ---------------------------------------------------------------- made-up test files

    # A test file that notes in the log that it ran.
    function script:Get-TestText([string]$Name, [string]$Kind = 'pass') {
        $mark = "[System.IO.File]::AppendAllText(`$env:SWEEPR_GATE_LOG, `"file $Name``n`")"
        switch -CaseSensitive ($Kind) {
            'pass' { return "Describe '$Name' { It 'runs' { $mark } }" }
            'fail' { return "Describe '$Name' { It 'runs' { $mark }; It 'fails' { throw 'made to fail' } }" }
            'skip' { return "Describe '$Name' { It 'waits' -Skip { } }" }
            'cleanup' { return "Describe '$Name' { AfterAll { throw 'the cleanup failed' }; It 'runs' { $mark } }" }
            'broken' { return "throw 'this file cannot be loaded'" }
            'twice' { return "Describe '$Name' { BeforeAll { }; BeforeAll { }; It 'runs' { $mark } }" }
        }
        throw "no such kind of test file: $Kind"
    }
    # Names of test files and their texts. Changed: name to kind.
    function script:Get-Files([string[]]$Names, [System.Collections.IDictionary]$Changed = @{}) {
        $files = @{}
        foreach ($name in $Names) {
            $kind = 'pass'
            if ($Changed.Contains($name)) { $kind = $Changed[$name] }
            $files[$name] = Get-TestText $name $kind
        }
        return $files
    }

    # ---------------------------------------------------------------- runs

    # Starts gate.sh of a new folder. Spec: Files (name to text), Words, Known, Other (path to text), Uname.
    function script:Start-Gate([System.Collections.IDictionary]$Spec) {
        $world = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $scripts = Join-Parts $world 'scripts'
        [void][System.IO.Directory]::CreateDirectory($scripts)
        foreach ($file in [System.IO.Directory]::GetFiles((Join-Parts $script:RepoRoot 'scripts'))) {
            if ($file -match '\.(ps1|sh)\z') { [System.IO.File]::Copy($file, [System.IO.Path]::Combine($scripts, [System.IO.Path]::GetFileName($file))) }
        }
        [void][System.IO.Directory]::CreateDirectory((Join-Parts $world 'cmd'))
        foreach ($name in $Spec.Files.Keys) { Write-Text (Join-Parts $world "tests/$name.Tests.ps1") $Spec.Files[$name] }
        # Not a test file.
        Write-Text (Join-Parts $world 'tests/helper.ps1') (Get-TestText 'helper')
        if ($Spec.Contains('Other')) { foreach ($name in $Spec.Other.Keys) { Write-Text (Join-Parts $world $name) $Spec.Other[$name] } }
        $known = @('# known failures')
        if ($Spec.Contains('Known')) { $known += $Spec.Known }
        Write-Text (Join-Parts $world 'tests/linux-known-failures.txt') (($known -join "`n") + "`n")

        $tools = Join-Parts $world 'tools'
        $standins = @{ 'go' = 'echo "go $*" >> "$SWEEPR_GATE_LOG"'; 'gofmt' = 'echo "gofmt $*" >> "$SWEEPR_GATE_LOG"' }
        if ($Spec.Contains('Uname')) { $standins['uname'] = "echo $($Spec.Uname)" }
        foreach ($name in $standins.Keys) {
            $file = Join-Parts $tools $name
            Write-Text $file ("#!/bin/sh`n" + $standins[$name] + "`n")
            & /bin/chmod +x $file
        }

        $pester = @(Get-Module -Name Pester)[0]
        $modules = Split-Path -Parent $pester.ModuleBase
        if ((Split-Path -Leaf $modules) -eq 'Pester') { $modules = Split-Path -Parent $modules }
        $elsewhere = Join-Parts $world 'elsewhere'
        [void][System.IO.Directory]::CreateDirectory($elsewhere)
        $log = Join-Parts $world 'run.log'

        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = 'bash'
        $words = ''
        if ($Spec.Contains('Words')) { $words = ' ' + $Spec.Words }
        $info.Arguments = '"' + (Join-Parts $scripts 'gate.sh') + '"' + $words
        $info.WorkingDirectory = $elsewhere
        $info.UseShellExecute = $false
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.EnvironmentVariables['PATH'] = $tools + [System.IO.Path]::PathSeparator + $env:PATH
        $info.EnvironmentVariables['PSModulePath'] = $modules + [System.IO.Path]::PathSeparator + $env:PSModulePath
        $info.EnvironmentVariables['PWSH'] = (Get-Process -Id $PID).Path
        $info.EnvironmentVariables['SWEEPR_GATE_PESTER'] = [string]$pester.Version
        $info.EnvironmentVariables['SWEEPR_GATE_LOG'] = $log
        $process = [System.Diagnostics.Process]::Start($info)
        $process.StandardInput.Close()
        return [pscustomobject]@{
            Process = $process; Log = $log
            Out = $process.StandardOutput.ReadToEndAsync(); Err = $process.StandardError.ReadToEndAsync()
        }
    }
    # Waits for a run and returns its exit code, its output, the test files that ran and the calls of go and gofmt.
    function script:Complete-Gate($Started) {
        $process = $Started.Process
        try {
            if (-not $process.WaitForExit(300000)) {
                $process.Kill()
                return [pscustomobject]@{ Code = -1; Text = 'the gate did not end'; Files = @(); Tools = @() }
            }
            if (-not [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($Started.Out, $Started.Err), 30000)) {
                throw 'the output of the child process did not end'
            }
            $lines = @()
            if ([System.IO.File]::Exists($Started.Log)) { $lines = @([System.IO.File]::ReadAllLines($Started.Log)) }
            return [pscustomobject]@{
                Code = $process.ExitCode
                Text = [regex]::Replace($Started.Out.Result + $Started.Err.Result, '\x1b\[[0-9;]*m', '')
                Files = @(Get-Ordinal @($lines | Where-Object { $_ -clike 'file *' } | ForEach-Object { $_.Substring(5) }))
                Tools = @($lines | Where-Object { $_ -clike 'go *' -or $_ -clike 'gofmt *' })
            }
        }
        finally { $process.Dispose() }
    }
    function script:Get-Run([string]$Name) {
        if (-not $script:Results.ContainsKey($Name)) { throw "there is no run named $Name" }
        return $script:Results[$Name]
    }

    # ---------------------------------------------------------------- what is run

    # Ordinal order: Z, a-b, aa, b, sub/0, x, y. A culture or a sort that ignores case gives other shares.
    $script:Names = @('Z', 'a-b', 'aa', 'b', 'sub/0', 'x', 'y')
    $script:Shares = @{ 1 = 'Z sub/0'; 2 = 'a-b x'; 3 = 'aa y'; 4 = 'b' }
    # The names of the test files of this repository, for files that stand in for them.
    $tests = [System.IO.Path]::Combine($script:RepoRoot, 'tests')
    $script:RealNames = @(Get-Ordinal @([System.IO.Directory]::GetFiles($tests, '*.Tests.ps1', [System.IO.SearchOption]::AllDirectories) |
                ForEach-Object { $_.Substring($tests.Length + 1).Replace('\', '/') -replace '\.Tests\.ps1\z', '' }))

    $script:Results = @{}
    if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT -or
        [string]@(Get-Module -Name Pester)[0].Version -notin '6.2.0', '5.7.1') { return }

    $all = Get-Files $script:Names
    $broken = @{ 'lib/broken.ps1' = 'function Get-Broken {' }
    # aa and y are the files of share 3, a-b is one of share 2.
    $runs = @{
        'all'                  = @{ Files = $all; Known = @('b.gone') }
        'all with duplicate'   = @{ Files = (Get-Files $script:Names @{ 'a-b' = 'twice' }) }
        'duplicate 1/4'        = @{ Files = (Get-Files $script:Names @{ 'a-b' = 'twice' }); Words = '--part 1/4' }
        'duplicate 2/4'        = @{ Files = (Get-Files $script:Names @{ 'a-b' = 'twice' }); Words = '--part 2/4' }
        'broken 1/4'           = @{ Files = $all; Other = $broken; Words = '--part 1/4' }
        'broken 2/4'           = @{ Files = $all; Other = $broken; Words = '--part 2/4' }
        'new failure 1/4'      = @{ Files = (Get-Files $script:Names @{ 'a-b' = 'fail' }); Words = '--part 1/4' }
        'new failure 2/4'      = @{ Files = (Get-Files $script:Names @{ 'a-b' = 'fail' }); Words = '--part 2/4' }
        'listed 2/4'           = @{ Files = (Get-Files $script:Names @{ 'a-b' = 'fail' }); Known = @('a-b.fails'); Words = '--part 2/4' }
        'fixed 2/4'            = @{ Files = $all; Known = @('b.gone', 'x.gone'); Words = '--part 2/4' }
        'cleanup 1/4'          = @{ Files = (Get-Files $script:Names @{ 'a-b' = 'cleanup' }); Words = '--part 1/4' }
        'cleanup 2/4'          = @{ Files = (Get-Files $script:Names @{ 'a-b' = 'cleanup' }); Words = '--part 2/4' }
        'cannot load 2/4'      = @{ Files = (Get-Files $script:Names @{ 'a-b' = 'broken' }); Words = '--part 2/4' }
        'nothing passes 3/4'   = @{ Files = (Get-Files $script:Names @{ 'aa' = 'skip'; 'y' = 'skip' }); Words = '--part 3/4' }
        'every test 1/4'       = @{ Files = (Get-Files $script:Names @{ 'a-b' = 'fail' }); Known = @('a-b.fails'); Words = '--part 1/4'; Uname = 'MINGW64_NT-10.0' }
        'every test 2/4'       = @{ Files = (Get-Files $script:Names @{ 'a-b' = 'fail' }); Known = @('a-b.fails'); Words = '--part 2/4'; Uname = 'MINGW64_NT-10.0' }
    }
    foreach ($i in 1..4) {
        $runs["share $i"] = @{ Files = $all; Words = "--part $i/4" }
        $runs["real $i"] = @{ Files = (Get-Files $script:RealNames); Words = "--part $i/4" }
    }
    $wrong = @{
        '3/2' = '--part 3/2'; '0/4' = '--part 0/4'; '1/10' = '--part 1/10'; '1' = '--part 1'; 'a/b' = '--part a/b'
        '1/4/4' = '--part 1/4/4'; 'no value' = '--part'; 'a value alone' = '1/4'; 'a word more' = '--part 1/4 more'
        '9/9' = '--part 9/9'
    }
    foreach ($name in $wrong.Keys) { $runs["wrong $name"] = @{ Files = $all; Words = $wrong[$name] } }

    $atOnce = [Math]::Max(2, [System.Environment]::ProcessorCount)
    $waiting = New-Object System.Collections.Generic.Queue[string]
    foreach ($name in $runs.Keys) { $waiting.Enqueue($name) }
    while ($waiting.Count -gt 0) {
        $started = @{}
        while ($waiting.Count -gt 0 -and $started.Count -lt $atOnce) {
            $name = $waiting.Dequeue()
            $started[$name] = Start-Gate $runs[$name]
        }
        foreach ($name in $started.Keys) { $script:Results[$name] = Complete-Gate $started[$name] }
    }
}

Describe 'gate.sh without arguments' -Skip:(-not $script:CanRun) {
    It 'Runs every test file, the Go checks and the note on listed tests that pass now' {
        $run = Get-Run 'all'
        $run.Code | Should -Be 0 -Because $run.Text
        $run.Files -join ' ' | Should -BeExactly ($script:Names -join ' ')
        $run.Tools -join ' | ' | Should -BeExactly ('gofmt -l cmd | go vet ./cmd/... | go vet ./cmd/... | go test ./cmd/... | ' +
            'go build -o /dev/null ./cmd/analyze | go build -o /dev/null ./cmd/status | go build -o /dev/null ./cmd/sw')
        $run.Text | Should -Match 'b\.gone'
    }

    It 'Fails for two setup blocks in one block of a test file' {
        $run = Get-Run 'all with duplicate'
        $run.Code | Should -Not -Be 0 -Because $run.Text
    }
}

Describe 'gate.sh --part' -Skip:(-not $script:CanRun) {
    It 'Takes every fourth test file from the <I>. on with <I>/4, in ordinal order' -ForEach @(
        @{ I = 1 }, @{ I = 2 }, @{ I = 3 }, @{ I = 4 }
    ) {
        $run = Get-Run "share $I"
        $run.Code | Should -Be 0 -Because $run.Text
        $run.Files -join ' ' | Should -BeExactly $script:Shares[$I]
    }

    It 'Runs each test file of this repository in exactly one of the four shares' {
        $ran = @()
        foreach ($i in 1..4) {
            $run = Get-Run "real $i"
            $run.Code | Should -Be 0 -Because $run.Text
            $expected = @(for ($k = $i - 1; $k -lt $script:RealNames.Count; $k += 4) { $script:RealNames[$k] })
            $run.Files -join "`n" | Should -BeExactly ($expected -join "`n") -Because "share $i of $($script:RealNames.Count) files"
            $ran += $run.Files
        }
        (Get-Ordinal $ran) -join "`n" | Should -BeExactly ($script:RealNames -join "`n")
    }

    It 'Runs the Go checks in the first share only' {
        $run = Get-Run 'share 1'
        $run.Tools -join ' | ' | Should -BeExactly ((Get-Run 'all').Tools -join ' | ')
        foreach ($i in 2..4) {
            (Get-Run "share $i").Tools | Should -BeNullOrEmpty -Because "share $i has no Go check"
        }
    }

    It 'Parses every script in the first share and in no other' {
        $first = Get-Run 'broken 1/4'
        $first.Code | Should -Not -Be 0 -Because $first.Text
        $second = Get-Run 'broken 2/4'
        $second.Code | Should -Be 0 -Because $second.Text
        $second.Files -join ' ' | Should -BeExactly $script:Shares[2]
    }

    It 'Looks for two setup blocks in every test file, in the first share only' {
        $first = Get-Run 'duplicate 1/4'
        $first.Code | Should -Not -Be 0 -Because "the file of another share is looked at: $($first.Text)"
        $second = Get-Run 'duplicate 2/4'
        $second.Code | Should -Be 0 -Because $second.Text
        $second.Files -join ' ' | Should -BeExactly $script:Shares[2]
    }

    It 'Fails and runs nothing for <Case>' -ForEach @(
        @{ Case = '3/2' }, @{ Case = '0/4' }, @{ Case = '1/10' }, @{ Case = '1' }, @{ Case = 'a/b' }, @{ Case = '1/4/4' }
        @{ Case = 'no value' }, @{ Case = 'a value alone' }, @{ Case = 'a word more' }
    ) {
        $run = Get-Run "wrong $Case"
        $run.Code | Should -Not -Be 0 -Because $run.Text
        $run.Files | Should -BeNullOrEmpty
        $run.Tools | Should -BeNullOrEmpty
    }

    It 'Fails for a share without a test file' {
        $run = Get-Run 'wrong 9/9'
        $run.Code | Should -Not -Be 0 -Because $run.Text
        $run.Files | Should -BeNullOrEmpty
    }
}

Describe 'gate.sh --part: the rules of the gate in one share' -Skip:(-not $script:CanRun) {
    It 'Turns the share with a new failure red, and no other' {
        $own = Get-Run 'new failure 2/4'
        $own.Code | Should -Not -Be 0 -Because $own.Text
        $own.Text | Should -Match 'a-b\.fails'
        $other = Get-Run 'new failure 1/4'
        $other.Code | Should -Be 0 -Because $other.Text
        $other.Files -join ' ' | Should -BeExactly $script:Shares[1]
    }

    It 'Passes a share whose only failure is listed' {
        $run = Get-Run 'listed 2/4'
        $run.Code | Should -Be 0 -Because $run.Text
        $run.Files -join ' ' | Should -BeExactly $script:Shares[2]
    }

    It 'Gives no note on listed tests that pass now, as a share cannot tell for other files' {
        $run = Get-Run 'fixed 2/4'
        $run.Code | Should -Be 0 -Because $run.Text
        $run.Files -join ' ' | Should -BeExactly $script:Shares[2]
        $run.Text | Should -Not -Match 'b\.gone|x\.gone'
    }

    It 'Fails the share in which an AfterAll fails, and no other' {
        $own = Get-Run 'cleanup 2/4'
        $own.Code | Should -Not -Be 0 -Because $own.Text
        $other = Get-Run 'cleanup 1/4'
        $other.Code | Should -Be 0 -Because $other.Text
        $other.Files -join ' ' | Should -BeExactly $script:Shares[1]
    }

    It 'Fails the share with a test file that cannot be loaded' {
        $run = Get-Run 'cannot load 2/4'
        $run.Code | Should -Not -Be 0 -Because $run.Text
        $run.Files -join ' ' | Should -BeExactly 'x'
    }

    It 'Fails a share in which no test passed' {
        $run = Get-Run 'nothing passes 3/4'
        $run.Code | Should -Not -Be 0 -Because $run.Text
        $run.Files | Should -BeNullOrEmpty
    }

    It 'Takes no list where every test has to pass, in a share as well' {
        $own = Get-Run 'every test 2/4'
        $own.Code | Should -Not -Be 0 -Because $own.Text
        $other = Get-Run 'every test 1/4'
        $other.Code | Should -Be 0 -Because $other.Text
        $other.Files -join ' ' | Should -BeExactly $script:Shares[1]
    }
}
