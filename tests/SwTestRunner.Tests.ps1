# Sweepr - tests of scripts\test.ps1: which files a part takes, when a run has passed and how Go is run.
#
# Every run is a copy of the scripts in a small folder of its own below TestDrive, with made-up test files and a
# stand-in for go. The real tests of the repository are never run from here, and nothing is downloaded: the child
# process finds the Pester of this run. The runs are started together, as each one is a process of its own.
#
# The rule number in the test names (RG-1) numbers the rule of the test runner.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:OnWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
    $script:Shell = (Get-Process -Id $PID).Path

    $modules = Split-Path -Parent @(Get-Module -Name Pester)[0].ModuleBase
    if ((Split-Path -Leaf $modules) -eq 'Pester') { $modules = Split-Path -Parent $modules }
    $script:ModulePath = $modules + [System.IO.Path]::PathSeparator + $env:PSModulePath

    function script:Join-Parts([string]$Base, [string]$Relative) {
        return [System.IO.Path]::Combine([string[]](@($Base) + $Relative.Split('/')))
    }
    function script:Write-Text([string]$Path, [string]$Text) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Text)
    }

    # ---------------------------------------------------------------- the folder of one run

    # One made-up test file. A passing test notes in the log that its file ran.
    function script:Get-TestText([string]$Name, [string]$Kind) {
        $mark = "[System.IO.File]::AppendAllText(`$env:SWEEPR_RUNNER_LOG, `"file $Name oplog=`$env:SWEEPR_NO_OPLOG``n`")"
        switch -CaseSensitive ($Kind) {
            'pass' { return "Describe '$Name' { It 'runs' { $mark } }" }
            'pass and skip' { return "Describe '$Name' { It 'runs' { $mark }; It 'waits' -Skip { } }" }
            'fail' { return "Describe '$Name' { It 'fails' { $mark; throw 'made to fail' } }" }
            'skip' { return "Describe '$Name' { It 'waits' -Skip { } }" }
            'nothing' { return "Describe '$Name' { }" }
            'broken' { return "throw 'this file cannot be loaded'" }
            # Both end the file before its first test is found, without an error.
            'return' { return "return`nDescribe '$Name' { It 'runs' { $mark } }" }
            'exit' { return "exit 0`nDescribe '$Name' { It 'runs' { $mark } }" }
            'teardown' { return "Describe '$Name' { AfterAll { throw 'the cleanup failed' }; It 'runs' { $mark } }" }
        }
        throw "no such kind of test file: $Kind"
    }
    # A go that writes what it was asked, whether it runs where go.mod is, and then ends as it is told.
    function script:New-FakeGo([string]$Folder, [string]$Tag) {
        if ($script:OnWindows) {
            $lines = @(
                '@echo off'
                'if exist go.mod (set "MOD=yes") else (set "MOD=no")'
                ">>`"%SWEEPR_RUNNER_LOG%`" echo go[$Tag] %* mod=%MOD% oplog=%SWEEPR_NO_OPLOG%"
                'if "%~1"=="version" goto version'
                'exit /b %SWEEPR_GO_TEST_EXIT%'
                ':version'
                'echo go version go1.26.0 windows/amd64'
                'exit /b %SWEEPR_GO_VERSION_EXIT%'
            )
            Write-Text (Join-Parts $Folder 'go.cmd') (($lines -join "`r`n") + "`r`n")
            return
        }
        $lines = @(
            '#!/bin/sh'
            'mod=no; [ -f go.mod ] && mod=yes'
            "echo `"go[$Tag] `$* mod=`$mod oplog=`$SWEEPR_NO_OPLOG`" >> `"`$SWEEPR_RUNNER_LOG`""
            'if [ "$1" = version ]; then echo "go version go1.26.0 linux/amd64"; exit "$SWEEPR_GO_VERSION_EXIT"; fi'
            'exit "$SWEEPR_GO_TEST_EXIT"'
        )
        $file = Join-Parts $Folder 'go'
        Write-Text $file (($lines -join "`n") + "`n")
        & /bin/chmod +x $file
    }

    # ---------------------------------------------------------------- runs

    # Starts test.ps1 of a new folder. Go: the tags of the stand-ins on PATH, the first one first.
    function script:Start-Runner([System.Collections.IDictionary]$Spec) {
        $world = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $scripts = Join-Parts $world 'scripts'
        [void][System.IO.Directory]::CreateDirectory($scripts)
        foreach ($file in [System.IO.Directory]::GetFiles((Join-Parts $script:RepoRoot 'scripts'), '*.ps1')) {
            [System.IO.File]::Copy($file, [System.IO.Path]::Combine($scripts, [System.IO.Path]::GetFileName($file)))
        }
        Write-Text (Join-Parts $world 'go.mod') "module example.com/sweepr`n"
        [void][System.IO.Directory]::CreateDirectory((Join-Parts $world 'tests'))
        foreach ($name in $Spec.Files.Keys) {
            Write-Text (Join-Parts $world "tests/$name.Tests.ps1") (Get-TestText $name $Spec.Files[$name])
        }
        # Neither of these is a test file.
        Write-Text (Join-Parts $world 'tests/helper.ps1') (Get-TestText 'helper' 'pass')
        Write-Text (Join-Parts $world 'tests/old.Tests.ps1.bak') (Get-TestText 'old' 'pass')

        $search = @()
        $tags = @('go')
        if ($Spec.Contains('Go')) { $tags = @($Spec.Go) }
        foreach ($tag in $tags) {
            $folder = Join-Parts $world "path-$tag"
            New-FakeGo $folder $tag
            $search += $folder
        }
        # Only the stand-ins, so that a Go of this machine is never found.
        $empty = Join-Parts $world 'path-empty'
        [void][System.IO.Directory]::CreateDirectory($empty)
        $search += $empty
        if ($script:OnWindows) { $search += @((Join-Path $env:SystemRoot 'System32'), $env:SystemRoot) }

        $elsewhere = Join-Parts $world 'elsewhere'
        [void][System.IO.Directory]::CreateDirectory($elsewhere)
        $log = Join-Parts $world 'run.log'

        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = $script:Shell
        $words = ''
        if ($Spec.Contains('Words')) { $words = ' ' + $Spec.Words }
        $info.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (Join-Parts $scripts 'test.ps1') + '"' + $words
        $info.WorkingDirectory = $elsewhere
        $info.UseShellExecute = $false
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.EnvironmentVariables['PATH'] = $search -join [System.IO.Path]::PathSeparator
        $info.EnvironmentVariables['PSModulePath'] = $script:ModulePath
        # The run of these tests sets it itself; the script under test has to do so on its own.
        $info.EnvironmentVariables.Remove('SWEEPR_NO_OPLOG')
        $info.EnvironmentVariables['SWEEPR_RUNNER_LOG'] = $log
        $info.EnvironmentVariables['SWEEPR_GO_VERSION_EXIT'] = '0'
        $info.EnvironmentVariables['SWEEPR_GO_TEST_EXIT'] = '0'
        if ($Spec.Contains('GoVersionExit')) { $info.EnvironmentVariables['SWEEPR_GO_VERSION_EXIT'] = [string]$Spec.GoVersionExit }
        if ($Spec.Contains('GoTestExit')) { $info.EnvironmentVariables['SWEEPR_GO_TEST_EXIT'] = [string]$Spec.GoTestExit }

        $process = [System.Diagnostics.Process]::Start($info)
        $process.StandardInput.Close()
        return [pscustomobject]@{
            Process = $process; Log = $log
            Out = $process.StandardOutput.ReadToEndAsync(); Err = $process.StandardError.ReadToEndAsync()
        }
    }
    # Waits for a run and returns its exit code, its output, the test files that ran and the calls of go.
    function script:Complete-Runner($Started) {
        $process = $Started.Process
        try {
            if (-not $process.WaitForExit(180000)) {
                $process.Kill()
                return [pscustomobject]@{ Code = -1; Text = 'test.ps1 did not end'; Files = @(); Go = @(); Log = @() }
            }
            if (-not [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($Started.Out, $Started.Err), 30000)) {
                throw 'the output of the child process did not end'
            }
            $lines = @()
            if ([System.IO.File]::Exists($Started.Log)) { $lines = @([System.IO.File]::ReadAllLines($Started.Log)) }
            $files = [string[]]@($lines | Where-Object { $_ -clike 'file *' } | ForEach-Object { $_.Split(' ')[1] })
            [System.Array]::Sort($files, [System.StringComparer]::Ordinal)
            return [pscustomobject]@{
                Code = $process.ExitCode
                Text = [regex]::Replace($Started.Out.Result + $Started.Err.Result, '\x1b\[[0-9;]*m', '')
                Files = $files; Go = @($lines | Where-Object { $_ -clike 'go*' }); Log = $lines
            }
        }
        finally { $process.Dispose() }
    }
    function script:Get-Run([string]$Name) {
        if (-not $script:Results.ContainsKey($Name)) { throw "there is no run named $Name" }
        return $script:Results[$Name]
    }

    # Ordinal order of the full paths: Z, a-b, aa, sub\0, x. Other orders give other parts: a culture puts
    # aa before a-b and Z last, ignoring case puts Z last, and the file names alone put 0 first.
    $sample = @{ 'Z' = 'pass'; 'a-b' = 'pass'; 'aa' = 'pass and skip'; 'sub/0' = 'pass'; 'x' = 'pass' }
    $one = @{ 'a' = 'pass' }

    $runs = @{
        'all'              = @{ Files = $sample }
        '1/2'              = @{ Files = $sample; Words = '-NoGo -Part 1/2' }
        '2/2'              = @{ Files = $sample; Words = '-NoGo -Part 2/2' }
        '2/3'              = @{ Files = $sample; Words = '-NoGo -Part 2/3' }
        'part 3/2'         = @{ Files = $sample; Words = '-NoGo -Part 3/2' }
        'part 0/2'         = @{ Files = $sample; Words = '-NoGo -Part 0/2' }
        'part 9/9'         = @{ Files = $sample; Words = '-NoGo -Part 9/9' }
        'part 1/10'        = @{ Files = $sample; Words = '-NoGo -Part 1/10' }
        'part 1'           = @{ Files = $sample; Words = '-NoGo -Part 1' }
        'part a/b'         = @{ Files = $sample; Words = '-NoGo -Part a/b' }
        'empty part'       = @{ Files = $one; Words = '-NoGo -Part 2/2' }
        'with -Coverage'   = @{ Files = $one; Words = '-Coverage' }
        'with -Unknown'    = @{ Files = $one; Words = '-Unknown' }
        'a failed test'    = @{ Files = @{ 'a' = 'fail'; 'b' = 'pass' } }
        'only skipped'     = @{ Files = @{ 'a' = 'skip' }; Words = '-NoGo' }
        'no test file'     = @{ Files = @{}; Words = '-NoGo' }
        'no test'          = @{ Files = @{ 'a' = 'nothing' }; Words = '-NoGo' }
        'a broken file'    = @{ Files = @{ 'a' = 'pass'; 'b' = 'broken' }; Words = '-NoGo' }
        'a broken cleanup' = @{ Files = @{ 'a' = 'teardown' }; Words = '-NoGo' }
        'returns early'    = @{ Files = @{ 'a' = 'pass'; 'b' = 'return' }; Words = '-NoGo' }
        'exits early'      = @{ Files = @{ 'a' = 'pass'; 'b' = 'exit' }; Words = '-NoGo' }
        'empty beside'     = @{ Files = @{ 'a' = 'pass'; 'b' = 'nothing' }; Words = '-NoGo' }
        'skipped beside'   = @{ Files = @{ 'a' = 'pass'; 'b' = 'skip' }; Words = '-NoGo' }
        'go test fails'    = @{ Files = $one; GoTestExit = 1 }
        'go version fails' = @{ Files = $one; GoVersionExit = 1 }
        'no go'            = @{ Files = $one; Go = @() }
        'NoGo'             = @{ Files = $one; Go = @(); Words = '-NoGo' }
        'NoPester'         = @{ Files = @{ 'a' = 'fail' }; Words = '-NoPester' }
        'two go'           = @{ Files = $one; Go = @('first', 'second') }
    }

    $script:Results = @{}
    $atOnce = [Math]::Max(2, [System.Environment]::ProcessorCount)
    $waiting = New-Object System.Collections.Generic.Queue[string]
    foreach ($name in $runs.Keys) { $waiting.Enqueue($name) }
    while ($waiting.Count -gt 0) {
        $started = @{}
        while ($waiting.Count -gt 0 -and $started.Count -lt $atOnce) {
            $name = $waiting.Dequeue()
            $started[$name] = Start-Runner $runs[$name]
        }
        foreach ($name in $started.Keys) { $script:Results[$name] = Complete-Runner $started[$name] }
    }
}

Describe 'test.ps1 as a file (RG-1)' {
    It 'is ASCII so that Windows PowerShell 5.1 reads it (RG-1)' {
        $bytes = [System.IO.File]::ReadAllBytes((Join-Parts $script:RepoRoot 'scripts/test.ps1'))
        @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
}

Describe 'A complete run (RG-1)' {
    It 'Passes with passing and skipped tests and a passing Go, from any folder (RG-1)' {
        $run = Get-Run 'all'
        $run.Code | Should -Be 0 -Because $run.Text
    }

    It 'Runs every test file once, also in a subfolder, and no other file (RG-1)' {
        $run = Get-Run 'all'
        ($run.Files -join ' ') | Should -BeExactly 'Z a-b aa sub/0 x' -Because $run.Text
    }

    It 'Runs go test ./... in the repository after go version (RG-1)' {
        $run = Get-Run 'all'
        $run.Go.Count | Should -Be 2 -Because $run.Text
        $run.Go[0] | Should -BeLike 'go`[go`] version *'
        $run.Go[1] | Should -BeLike 'go`[go`] test ./... mod=yes *'
    }

    It 'Sets SWEEPR_NO_OPLOG=1 for the tests and for Go (RG-1)' {
        $run = Get-Run 'all'
        $run.Log.Count | Should -BeGreaterThan 5 -Because $run.Text
        @($run.Log | Where-Object { -not $_.EndsWith(' oplog=1') }) | Should -BeNullOrEmpty
    }
}

Describe '-Part (RG-1)' {
    It 'Takes every second file from the first on with 1/2, in ordinal order of the paths (RG-1)' {
        $run = Get-Run '1/2'
        $run.Code | Should -Be 0 -Because $run.Text
        ($run.Files -join ' ') | Should -BeExactly 'Z aa x'
    }

    It 'Takes the other files with 2/2, so that the parts run each file once (RG-1)' {
        $run = Get-Run '2/2'
        $run.Code | Should -Be 0 -Because $run.Text
        ($run.Files -join ' ') | Should -BeExactly 'a-b sub/0'
    }

    It 'Takes every third file from the second on with 2/3 (RG-1)' {
        $run = Get-Run '2/3'
        $run.Code | Should -Be 0 -Because $run.Text
        ($run.Files -join ' ') | Should -BeExactly 'a-b x'
    }

    It 'Fails and runs no test with -Part <Part>: <Why> (RG-1)' -ForEach @(
        @{ Part = '3/2'; Why = 'the part is above the number of parts' }
        @{ Part = '0/2'; Why = 'parts are counted from 1' }
        @{ Part = '9/9'; Why = 'five files leave this part empty' }
        @{ Part = '1/10'; Why = 'there are at most 9 parts' }
        @{ Part = '1'; Why = 'the number of parts is missing' }
        @{ Part = 'a/b'; Why = 'these are not numbers' }
    ) {
        $run = Get-Run "part $Part"
        $run.Code | Should -Be 1 -Because $run.Text
        $run.Files | Should -BeNullOrEmpty
    }

    It 'Fails with 2/2 when there is only one file (RG-1)' {
        $run = Get-Run 'empty part'
        $run.Code | Should -Be 1 -Because $run.Text
        $run.Files | Should -BeNullOrEmpty
    }

    It 'Treats the unknown parameter <Word> as an error and runs nothing (RG-1)' -ForEach @(
        @{ Word = '-Coverage' }
        @{ Word = '-Unknown' }
    ) {
        $run = Get-Run "with $Word"
        $run.Code | Should -Be 1 -Because $run.Text
        $run.Files | Should -BeNullOrEmpty
        $run.Go | Should -BeNullOrEmpty
    }
}

Describe 'When the tests have passed (RG-1)' {
    It 'Fails on a failed test and still runs the Go tests (RG-1)' {
        $run = Get-Run 'a failed test'
        $run.Code | Should -Be 1 -Because $run.Text
        ($run.Files -join ' ') | Should -BeExactly 'a b'
        @($run.Go | Where-Object { $_ -clike '* test ./... *' }).Count | Should -Be 1 -Because $run.Text
    }

    It 'Fails when <Case> (RG-1)' -ForEach @(
        @{ Case = 'only skipped'; Name = 'only skipped' }
        @{ Case = 'there is no test file'; Name = 'no test file' }
        @{ Case = 'a test file holds no test'; Name = 'no test' }
        @{ Case = 'a test file cannot be loaded beside a passing one'; Name = 'a broken file' }
        @{ Case = 'a cleanup fails after passing tests'; Name = 'a broken cleanup' }
    ) {
        $run = Get-Run $Name
        $run.Code | Should -Be 1 -Because $run.Text
    }

    It 'Fails when a test file <Case>, although another file passes (RG-1)' -ForEach @(
        @{ Case = 'returns before its first Describe'; Name = 'returns early' }
        @{ Case = 'calls exit before its first Describe'; Name = 'exits early' }
        @{ Case = 'has a Describe without a test'; Name = 'empty beside' }
    ) {
        $run = Get-Run $Name
        $run.Code | Should -Be 1 -Because $run.Text
        ($run.Files -join ' ') | Should -BeExactly 'a' -Because 'the other file has run'
    }

    It 'Passes with a file of only skipped tests beside a passing one (RG-1)' {
        $run = Get-Run 'skipped beside'
        $run.Code | Should -Be 0 -Because $run.Text
        ($run.Files -join ' ') | Should -BeExactly 'a'
    }
}

Describe 'The Go tests (RG-1)' {
    It 'Fails when go test fails, after the Pester tests (RG-1)' {
        $run = Get-Run 'go test fails'
        $run.Code | Should -Be 1 -Because $run.Text
        ($run.Files -join ' ') | Should -BeExactly 'a'
        @($run.Go | Where-Object { $_ -clike '* test ./... *' }).Count | Should -Be 1 -Because $run.Text
    }

    It 'Fails when go version fails (RG-1)' {
        $run = Get-Run 'go version fails'
        $run.Code | Should -Be 1 -Because $run.Text
        ($run.Files -join ' ') | Should -BeExactly 'a'
        @($run.Go | Where-Object { $_ -clike '* version *' }).Count | Should -BeGreaterThan 0 -Because $run.Text
    }

    It 'Fails when there is no Go (RG-1)' {
        $run = Get-Run 'no go'
        $run.Code | Should -Be 1 -Because $run.Text
        ($run.Files -join ' ') | Should -BeExactly 'a'
    }

    It 'Leaves Go out only with -NoGo, also where there is none (RG-1)' {
        $run = Get-Run 'NoGo'
        $run.Code | Should -Be 0 -Because $run.Text
        ($run.Files -join ' ') | Should -BeExactly 'a'
    }

    It 'Leaves Pester out with -NoPester and runs the Go tests (RG-1)' {
        $run = Get-Run 'NoPester'
        $run.Code | Should -Be 0 -Because $run.Text
        $run.Files | Should -BeNullOrEmpty
        @($run.Go | Where-Object { $_ -clike '* test ./... *' }).Count | Should -Be 1 -Because $run.Text
    }

    It 'Takes the first go of two on PATH (RG-1)' {
        $run = Get-Run 'two go'
        $run.Code | Should -Be 0 -Because $run.Text
        $run.Go.Count | Should -Be 2 -Because $run.Text
        @($run.Go | Where-Object { $_ -cnotlike 'go`[first`] *' }) | Should -BeNullOrEmpty
    }
}
