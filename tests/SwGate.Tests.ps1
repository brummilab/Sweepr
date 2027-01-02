# Sweepr - tests of scripts\gate-pester.ps1 in the portable scope: which failures outside of a single test turn
# the gate red.
#
# Every run is a copy of the script in a small folder of its own below TestDrive, with made-up test files and a
# list of known failures. The child process is told the Pester of this run, so that nothing is downloaded. The
# runs are started together, as each one is a process of its own.
#
# The rule: an error that a block or a test file reports of its own, as a failing AfterAll or BeforeAll does,
# turns the gate red. The list of known failures covers failed tests only.

BeforeDiscovery {
    # The gate knows these two versions and would try to install any other.
    $script:CanRun = [string]@(Get-Module -Name Pester)[0].Version -in '6.2.0', '5.7.1'
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot

    function script:Write-Text([string]$Path, [string]$Text) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Text)
    }

    # Starts the gate for a folder with the given test files and known failures.
    function script:Start-Gate([System.Collections.IDictionary]$Spec) {
        $world = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $gate = [System.IO.Path]::Combine($world, 'scripts', 'gate-pester.ps1')
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($gate))
        [System.IO.File]::Copy([System.IO.Path]::Combine($script:RepoRoot, 'scripts', 'gate-pester.ps1'), $gate)
        foreach ($name in $Spec.Files.Keys) {
            Write-Text ([System.IO.Path]::Combine($world, 'tests', "$name.Tests.ps1")) $Spec.Files[$name]
        }
        $known = @('# known failures')
        if ($Spec.Contains('Known')) { $known += $Spec.Known }
        Write-Text ([System.IO.Path]::Combine($world, 'tests', 'linux-known-failures.txt')) (($known -join "`n") + "`n")

        $pester = @(Get-Module -Name Pester)[0]
        $modules = Split-Path -Parent $pester.ModuleBase
        if ((Split-Path -Leaf $modules) -eq 'Pester') { $modules = Split-Path -Parent $modules }

        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = (Get-Process -Id $PID).Path
        $info.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $gate + '" -Scope portable'
        $info.WorkingDirectory = $world
        $info.UseShellExecute = $false
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.EnvironmentVariables['PSModulePath'] = $modules + [System.IO.Path]::PathSeparator + $env:PSModulePath
        $info.EnvironmentVariables['SWEEPR_GATE_PESTER'] = [string]$pester.Version
        $process = [System.Diagnostics.Process]::Start($info)
        $process.StandardInput.Close()
        return [pscustomobject]@{ Process = $process; Out = $process.StandardOutput.ReadToEndAsync(); Err = $process.StandardError.ReadToEndAsync() }
    }
    function script:Complete-Gate($Started) {
        $process = $Started.Process
        try {
            if (-not $process.WaitForExit(180000)) {
                $process.Kill()
                return [pscustomobject]@{ Code = -1; Text = 'the gate did not end' }
            }
            if (-not [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($Started.Out, $Started.Err), 30000)) {
                throw 'the output of the child process did not end'
            }
            return [pscustomobject]@{ Code = $process.ExitCode; Text = [regex]::Replace($Started.Out.Result + $Started.Err.Result, '\x1b\[[0-9;]*m', '') }
        }
        finally { $process.Dispose() }
    }
    function script:Get-Run([string]$Name) {
        if (-not $script:Results.ContainsKey($Name)) { throw "there is no run named $Name" }
        return $script:Results[$Name]
    }

    $good = "Describe 'Good' { It 'passes' { } }"
    $bad = "Describe 'Bad' { It 'fails' { throw 'made to fail' } }"

    $runs = @{
        'clean'                = @{ Files = @{ 'a' = $good } }
        'listed'               = @{ Files = @{ 'a' = $good; 'b' = $bad }; Known = @('Bad.fails') }
        'not listed'           = @{ Files = @{ 'a' = $good; 'b' = $bad } }
        'cannot load'          = @{ Files = @{ 'a' = $good; 'b' = "throw 'this file cannot be loaded'" } }
        'block cleanup'        = @{ Files = @{ 'a' = "Describe 'Tidy' { AfterAll { throw 'the cleanup failed' }; It 'passes' { } }" } }
        'file cleanup'         = @{ Files = @{ 'a' = "AfterAll { throw 'the cleanup failed' }`nDescribe 'Good' { It 'passes' { } }" } }
        'cleanup beside known' = @{
            Files = @{ 'a' = "Describe 'Mixed' { AfterAll { throw 'the cleanup failed' }; It 'passes' { }; It 'fails' { throw 'made to fail' } }" }
            Known = @('Mixed.fails')
        }
        'block setup listed'   = @{
            Files = @{ 'a' = $good; 'b' = "Describe 'Windows' { BeforeAll { throw 'no registry here' }; It 'one' { } }" }
            Known = @('Windows.one')
        }
    }

    $script:Results = @{}
    if ([string]@(Get-Module -Name Pester)[0].Version -notin '6.2.0', '5.7.1') { return }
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

Describe 'gate-pester.ps1 -Scope portable' -Skip:(-not $script:CanRun) {
    It 'Passes when <Case>' -ForEach @(
        @{ Case = 'every test passes'; Name = 'clean' }
        @{ Case = 'the only failure is listed'; Name = 'listed' }
    ) {
        $run = Get-Run $Name
        $run.Code | Should -Be 0 -Because $run.Text
    }

    It 'Fails when <Case>' -ForEach @(
        @{ Case = 'a failure is not listed'; Name = 'not listed' }
        @{ Case = 'a test file cannot be loaded'; Name = 'cannot load' }
        @{ Case = 'the AfterAll of a block fails after passing tests'; Name = 'block cleanup' }
        @{ Case = 'the AfterAll of a file fails after passing tests'; Name = 'file cleanup' }
        @{ Case = 'an AfterAll fails beside a listed failure and a passing test'; Name = 'cleanup beside known' }
        @{ Case = 'the BeforeAll of a block fails, although its test is listed'; Name = 'block setup listed' }
    ) {
        $run = Get-Run $Name
        $run.Code | Should -Be 1 -Because $run.Text
    }
}
