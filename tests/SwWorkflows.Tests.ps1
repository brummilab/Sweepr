# Sweepr - checks of the GitHub workflows: pinned actions, credentials, rights, concurrency, jobs and limits.
#
# The files are read with a small reader for the part of YAML that the workflows use. The commands of some steps
# are taken out and run in a folder below TestDrive, with stand-ins for what they call.
#
# The rule numbers in the test names (RG- and S-) number the rules of the workflows and of the release.

BeforeDiscovery {
    $folder = [System.IO.Path]::Combine((Split-Path -Parent $PSScriptRoot), '.github', 'workflows')
    $names = [string[]]@([System.IO.Directory]::GetFiles($folder) | Where-Object { $_ -match '\.ya?ml$' } |
            ForEach-Object { [System.IO.Path]::GetFileName($_) })
    [System.Array]::Sort($names, [System.StringComparer]::Ordinal)
    $script:Workflows = @($names | ForEach-Object { @{ File = $_ } })
}

BeforeAll {
    $script:Folder = [System.IO.Path]::Combine((Split-Path -Parent $PSScriptRoot), '.github', 'workflows')

    # ---------------------------------------------------------------- the reader
    # Block mappings and sequences, flow sequences, block scalars, quoted scalars and comments.

    function script:Get-Indent([string]$Line) { return $Line.Length - $Line.TrimStart(' ').Length }
    # Moves to the next line that is neither blank nor a comment.
    function script:Find-YamlLine($State) {
        while ($State.At -lt $State.Lines.Count -and $State.Lines[$State.At] -match '^\s*(#|$)') { $State.At++ }
        return ($State.At -lt $State.Lines.Count)
    }
    function script:Test-YamlItem($State, [int]$Indent) {
        if (-not (Find-YamlLine $State)) { return $false }
        $line = $State.Lines[$State.At]
        return ((Get-Indent $line) -eq $Indent -and $line.Substring($Indent) -match '^-(\s|$)')
    }
    function script:ConvertFrom-YamlScalar([string]$Text) {
        $Text = $Text.Trim()
        if ($Text -match '^"([^"]*)"\s*(#.*)?$' -or $Text -match '^''([^'']*)''\s*(#.*)?$') { return $Matches[1] }
        $Text = ($Text -replace '(^|\s+)#.*$', '').Trim()
        if ($Text -eq '{}') { return [ordered]@{} }
        if ($Text -match '^\[(.*)\]$') {
            return , @($Matches[1].Split(',') | Where-Object { $_.Trim() } | ForEach-Object { $_.Trim().Trim('"', "'") })
        }
        return $Text
    }
    function script:Read-YamlBlock($State, [int]$MinIndent) {
        if (-not (Find-YamlLine $State)) { return $null }
        $indent = Get-Indent $State.Lines[$State.At]
        if ($indent -lt $MinIndent) { return $null }
        if (Test-YamlItem $State $indent) { $node = Read-YamlSequence $State $indent }
        else { $node = Read-YamlMapping $State $indent }
        return , $node
    }
    function script:Read-YamlText($State, [int]$Indent) {
        $text = New-Object System.Collections.Generic.List[string]
        while ($State.At -lt $State.Lines.Count) {
            $line = $State.Lines[$State.At]
            if ($line.Trim() -and (Get-Indent $line) -le $Indent) { break }
            $text.Add($line.Trim())
            $State.At++
        }
        return ($text -join "`n").Trim()
    }
    function script:Read-YamlMapping($State, [int]$Indent) {
        $map = [ordered]@{}
        while (Find-YamlLine $State) {
            $line = $State.Lines[$State.At]
            if ((Get-Indent $line) -ne $Indent -or $line.Substring($Indent) -notmatch '^([^\s:\-][^:]*):(\s+(.*))?$') { break }
            $key = $Matches[1].Trim().Trim('"', "'")
            $value = ([string]$Matches[3]).Trim()
            $State.At++
            if ($value -match '^[|>][-+]?(\s+#.*)?$') { $map[$key] = Read-YamlText $State $Indent }
            elseif ($value -ne '' -and -not $value.StartsWith('#')) { $map[$key] = ConvertFrom-YamlScalar $value }
            # A sequence may stand at the indent of its key.
            elseif (Test-YamlItem $State $Indent) { $map[$key] = Read-YamlSequence $State $Indent }
            else { $map[$key] = Read-YamlBlock $State ($Indent + 1) }
        }
        return $map
    }
    function script:Read-YamlSequence($State, [int]$Indent) {
        $list = New-Object System.Collections.Generic.List[object]
        while (Test-YamlItem $State $Indent) {
            $line = $State.Lines[$State.At]
            [void]($line.Substring($Indent) -match '^-\s*')
            $at = $Indent + $Matches[0].Length
            $rest = $line.Substring($at)
            if ($rest -match '^[^\s"''\[\{#\-][^:]*:(\s|$)') {
                # A mapping that begins on the line of the dash.
                $State.Lines[$State.At] = (' ' * $at) + $rest
                $list.Add((Read-YamlMapping $State $at))
            }
            elseif ($rest) { $State.At++; $list.Add((ConvertFrom-YamlScalar $rest)) }
            else { $State.At++; $list.Add((Read-YamlBlock $State ($Indent + 1))) }
        }
        return , $list.ToArray()
    }
    function script:ConvertFrom-WorkflowText([string]$Text) {
        $state = @{ Lines = [string[]]($Text -split "`r?`n"); At = 0 }
        $node = Read-YamlBlock $state 0
        if (Find-YamlLine $state) { throw "the reader stops at line $($state.At + 1)" }
        return $node
    }

    # ---------------------------------------------------------------- the workflows

    function script:Get-WorkflowLines([string]$File) {
        return [System.IO.File]::ReadAllLines([System.IO.Path]::Combine($script:Folder, $File))
    }
    function script:Get-Workflow([string]$File) {
        return ConvertFrom-WorkflowText ((Get-WorkflowLines $File) -join "`n")
    }
    function script:Get-Steps($Job) { return @($Job['steps'] | Where-Object { $null -ne $_ }) }
    function script:Get-Job($Workflow, [string]$Name) {
        $found = @($Workflow['jobs'].Values | Where-Object { [string]$_['name'] -ceq $Name })
        if ($found.Count -ne 1) { throw "expected one job named $Name, found $($found.Count)" }
        return $found[0]
    }
    function script:Get-Run($Step) { return [string]$Step['run'] }
    function script:Test-Run($Steps, [string]$Pattern) {
        return ((($Steps | ForEach-Object { Get-Run $_ }) -join "`n") -match $Pattern)
    }
    # The shell a run step of a job is started with, as written.
    function script:Get-Shell($Workflow, $Job, $Step) {
        if ($Step['shell']) { return [string]$Step['shell'] }
        foreach ($owner in $Job, $Workflow) {
            if ($owner['defaults'] -and $owner['defaults']['run'] -and $owner['defaults']['run']['shell']) { return [string]$owner['defaults']['run']['shell'] }
        }
        return ''
    }
    # "key=value" of a mapping, ordinally sorted.
    function script:Format-Map($Map) {
        if ($null -eq $Map) { return '' }
        $pairs = [string[]]@($Map.Keys | ForEach-Object { '{0}={1}' -f $_, ($Map[$_] -join ',') })
        [System.Array]::Sort($pairs, [System.StringComparer]::Ordinal)
        return ($pairs -join ' ')
    }
}

# ---------------------------------------------------------------- the commands of a step, run here

BeforeAll {
    $script:OnWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT

    function script:Write-Text([string]$Path, [string]$Text) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Text)
    }
    function script:New-World {
        $world = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($world)
        return $world
    }
    function script:Get-Step([string]$File, [string]$Name) {
        $found = @(foreach ($job in (Get-Workflow $File)['jobs'].Values) { Get-Steps $job | Where-Object { [string]$_['name'] -like $Name } })
        if ($found.Count -ne 1) { throw "expected one step named $Name in $File, found $($found.Count)" }
        return $found[0]
    }
    # Runs the commands as a runner does for its PowerShell shells: they stop at the first error, and the exit
    # code of the last program is that of the step. Returns Code and Text.
    function script:Invoke-StepCommands([string]$Commands, [string]$World, [System.Collections.IDictionary]$Environment = @{}) {
        $lines = @('$ErrorActionPreference = ''stop''', $Commands, 'if ((Test-Path -LiteralPath variable:\LASTEXITCODE)) { exit $LASTEXITCODE }')
        # Not inside the folder: a step may look at every script below it.
        $file = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.ps1')
        Write-Text $file ($lines -join "`n")
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = (Get-Process -Id $PID).Path
        $info.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command ". ''' + $file.Replace("'", "''") + '''"'
        $info.WorkingDirectory = $World
        $info.UseShellExecute = $false
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.EnvironmentVariables.Remove('PESTER_PASSED')
        foreach ($name in $Environment.Keys) { $info.EnvironmentVariables[$name] = [string]$Environment[$name] }
        $process = [System.Diagnostics.Process]::Start($info)
        try {
            $process.StandardInput.Close()
            $out = $process.StandardOutput.ReadToEndAsync()
            $err = $process.StandardError.ReadToEndAsync()
            if (-not $process.WaitForExit(120000)) { $process.Kill(); throw 'the commands of the step did not end' }
            if (-not [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($out, $err), 30000)) { throw 'the output of the step did not end' }
            return [pscustomobject]@{ Code = $process.ExitCode; Text = $out.Result + $err.Result }
        }
        finally { $process.Dispose() }
    }
}

Describe 'The reader of these tests' {
    It 'reads mappings, sequences, flow sequences, block scalars and comments' {
        $read = ConvertFrom-WorkflowText (@(
                'name: Example   # a comment'
                'on:'
                '  push:'
                '    branches: [main]'
                'jobs:'
                '  one:'
                '    name: A (${{ matrix.part }})'
                '    strategy:'
                '      matrix:'
                '        part: [''1/2'', "2/2"]'
                '    steps:'
                '    - uses: a/b@c # v1'
                '      with:'
                '        persist-credentials: false'
                ''
                '    - name: Two lines'
                '      run: |'
                '        first: line'
                '        # kept'
                '  two:'
                '    runs-on: ubuntu-latest'
            ) -join "`n")
        $read['name'] | Should -BeExactly 'Example'
        $read['on']['push']['branches'] -join ' ' | Should -BeExactly 'main'
        $job = $read['jobs']['one']
        $job['name'] | Should -BeExactly 'A (${{ matrix.part }})'
        $job['strategy']['matrix']['part'] -join ' ' | Should -BeExactly '1/2 2/2'
        @($job['steps']).Count | Should -Be 2
        $job['steps'][0]['uses'] | Should -BeExactly 'a/b@c'
        $job['steps'][0]['with']['persist-credentials'] | Should -BeExactly 'false'
        $job['steps'][1]['run'] | Should -BeExactly "first: line`n# kept"
        $read['jobs']['two']['runs-on'] | Should -BeExactly 'ubuntu-latest'
    }
}

Describe 'Every workflow (RG-2)' {
    It 'Names every action of <File> by its full commit, with the version in a comment (RG-2)' -ForEach $script:Workflows {
        $lines = Get-WorkflowLines $File
        $wrong = @()
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -notmatch '^\s*(-\s+)?uses\s*:') { continue }
            if ($lines[$i] -cnotmatch '^\s*(-\s+)?uses:\s+[\w.-]+(/[\w.-]+)+@[0-9a-f]{40}\s+#\s*v\d+(\.\d+)*\s*$') { $wrong += "line $($i + 1)" }
        }
        $wrong -join ', ' | Should -BeExactly ''
    }

    It 'Lets no step or job of <File> fail without failing the run (RG-2)' -ForEach $script:Workflows {
        $lines = Get-WorkflowLines $File
        $wrong = @()
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match 'continue-on-error' -and $lines[$i] -notmatch '^\s*#') { $wrong += "line $($i + 1)" }
        }
        $wrong -join ', ' | Should -BeExactly ''
    }

    It 'Leaves no credentials behind after a checkout of <File> (RG-2, S-9)' -ForEach $script:Workflows {
        $written = @(Get-WorkflowLines $File | Where-Object { $_ -match '^\s*(-\s+)?uses:\s+actions/checkout@' }).Count
        $steps = @(foreach ($job in (Get-Workflow $File)['jobs'].Values) {
                Get-Steps $job | Where-Object { [string]$_['uses'] -like 'actions/checkout@*' }
            })
        $steps.Count | Should -Be $written -Because 'every checkout is looked at'
        foreach ($step in $steps) {
            $value = ''
            if ($step['with']) { $value = [string]$step['with']['persist-credentials'] }
            $value | Should -BeExactly 'false' -Because "a checkout of $File keeps nothing"
        }
    }
}

Describe 'Check and Validation (RG-2, RG-3)' {
    It 'Gives <File> the right to read the repository and no other (RG-2)' -ForEach @(@{ File = 'check.yml' }, @{ File = 'test.yml' }) {
        $workflow = Get-Workflow $File
        Format-Map $workflow['permissions'] | Should -BeExactly 'contents=read'
        foreach ($job in $workflow['jobs'].Values) {
            if ($job.Contains('permissions')) { Format-Map $job['permissions'] | Should -BeExactly 'contents=read' }
        }
    }

    It 'Starts <File> on a push and on a pull request to main (RG-4, RG-5)' -ForEach @(@{ File = 'check.yml' }, @{ File = 'test.yml' }) {
        $on = (Get-Workflow $File)['on']
        $events = [string[]]@($on.Keys)
        [System.Array]::Sort($events, [System.StringComparer]::Ordinal)
        $events -join ' ' | Should -BeExactly 'pull_request push'
        foreach ($name in $events) { Format-Map $on[$name] | Should -BeExactly 'branches=main' }
    }

    It 'Runs <File> once per ref and cancels the older run (RG-3)' -ForEach @(@{ File = 'check.yml' }, @{ File = 'test.yml' }) {
        $group = (Get-Workflow $File)['concurrency']
        [string]$group['group'] | Should -Match '\$\{\{\s*github\.ref\s*\}\}'
        [string]$group['cancel-in-progress'] | Should -BeExactly 'true'
    }

    It 'Keeps the groups of Check and Validation apart (RG-3)' {
        $groups = foreach ($file in 'check.yml', 'test.yml') {
            $workflow = Get-Workflow $file
            ([string]$workflow['concurrency']['group']) -replace '\$\{\{\s*github\.workflow\s*\}\}', [string]$workflow['name']
        }
        $groups[0] | Should -Not -BeExactly $groups[1]
    }
}

Describe 'Check (RG-4)' {
    BeforeAll {
        $script:Check = Get-Workflow 'check.yml'
        $script:Lint = @($script:Check['jobs'].Values)[0]
    }

    It 'Is the one job Format & Lint, on Windows, for at most 15 minutes (RG-4)' {
        $script:Check['jobs'].Count | Should -Be 1
        [string]$script:Lint['name'] | Should -BeExactly 'Format & Lint'
        [string]$script:Lint['runs-on'] | Should -Match '^windows-'
        [string]$script:Lint['timeout-minutes'] | Should -BeExactly '15'
    }

    It 'Fails when gofmt lists a file under cmd (RG-4)' {
        $steps = @(Get-Steps $script:Lint | Where-Object { (Get-Run $_) -cmatch 'gofmt -l cmd\b' })
        $steps.Count | Should -Be 1
        Test-Run $steps '\bexit 1\b|\bthrow\b' | Should -BeTrue -Because 'a listed file fails the job'
    }

    It 'Runs golangci-lint v2.12.2 over cmd for at most 5 minutes, as advice only (RG-4)' {
        $steps = @(Get-Steps $script:Lint | Where-Object { ([string]$_['uses'] + (Get-Run $_)) -match 'golangci-lint' })
        $steps.Count | Should -BeGreaterThan 0
        $text = ($steps | ForEach-Object {
                $with = ''
                if ($_['with']) { $with = Format-Map $_['with'] }
                "$(Get-Run $_) $with timeout-minutes=$($_['timeout-minutes'])"
            }) -join "`n"
        ($text -match 'v2\.12\.2') | Should -BeTrue -Because 'the version is fixed'
        ($text -match '\./cmd/\.\.\.') | Should -BeTrue -Because 'it looks at ./cmd/...'
        ($text -match '--timeout[= ]5m\b|timeout-minutes=5\b') | Should -BeTrue -Because 'it has 5 minutes'
        ($text -match '--issues-exit-code[= ]0\b') | Should -BeTrue -Because 'its findings do not fail the job'
    }

    It 'Parses every script with Windows PowerShell 5.1 (RG-4)' {
        $steps = @(Get-Steps $script:Lint | Where-Object { (Get-Run $_) -match '\*\.ps1' -and (Get-Run $_) -match 'ParseFile|ParseInput|PSParser|ScriptBlock\]::Create' })
        $steps.Count | Should -Be 1
        # The default shell of a Windows runner is PowerShell 7, which reads a file without BOM as UTF-8.
        Get-Shell $script:Check $script:Lint $steps[0] | Should -BeExactly 'powershell'
        Test-Run $steps '\bexit\b|\bthrow\b' | Should -BeTrue -Because 'a syntax error fails the job'
    }
}

Describe 'Validation (RG-5)' {
    BeforeAll {
        $script:Validation = Get-Workflow 'test.yml'
        $script:TestsName = 'Tests (${{ matrix.shell }}, ${{ matrix.part }})'
        $script:GateName = 'Gate (Linux, ${{ matrix.part }})'
    }

    It 'Has exactly the jobs Tests, Build, Security Checks and the gate on Linux (RG-5)' {
        $names = [string[]]@($script:Validation['jobs'].Values | ForEach-Object { [string]$_['name'] })
        [System.Array]::Sort($names, [System.StringComparer]::Ordinal)
        $names -join ' | ' | Should -BeExactly ('Build | ' + $script:GateName + ' | Security Checks | ' + $script:TestsName)
    }

    It 'Runs the tests on Windows in eight combinations, each for at most 45 minutes (RG-5)' {
        $job = Get-Job $script:Validation $script:TestsName
        [string]$job['runs-on'] | Should -Match '^windows-'
        [string]$job['timeout-minutes'] | Should -BeExactly '45'
        [string]$job['strategy']['fail-fast'] | Should -BeExactly 'false'
        $matrix = $job['strategy']['matrix']
        $matrix.Count | Should -Be 2
        @($matrix['shell']) -join ' ' | Should -BeExactly 'powershell pwsh'
        @($matrix['part']) -join ' ' | Should -BeExactly '1/4 2/4 3/4 4/4'
    }

    It 'Runs test.ps1 for its part, without Go, in the shell of the matrix (RG-5)' {
        $job = Get-Job $script:Validation $script:TestsName
        $steps = @(Get-Steps $job | Where-Object { (Get-Run $_) -match 'test\.ps1\b.*-NoGo\b' })
        $steps.Count | Should -Be 1
        $text = Get-Run $steps[0]
        if ($steps[0]['env']) { $text += ' ' + (Format-Map $steps[0]['env']) }
        ($text -match '-Part\b') | Should -BeTrue -Because 'each job runs its part'
        ($text -match 'matrix\.part') | Should -BeTrue -Because 'the part comes from the matrix'
        Get-Shell $script:Validation $job $steps[0] | Should -Match '^\$\{\{\s*matrix\.shell\s*\}\}$'
    }

    It 'Sets up Go 1.26.x for the tests (RG-5)' {
        $job = Get-Job $script:Validation $script:TestsName
        $go = @(Get-Steps $job | Where-Object { [string]$_['uses'] -like 'actions/setup-go@*' })
        $go.Count | Should -Be 1
        [string]$go[0]['with']['go-version'] | Should -BeExactly '1.26.x'
    }

    It 'Installs Pester 6.2.0, or 5.7.1 without it, and caches it for each shell (RG-5)' {
        $job = Get-Job $script:Validation $script:TestsName
        $text = (Get-Steps $job | ForEach-Object { (Get-Run $_) + ' ' + (Format-Map $_['env']) }) -join "`n"
        ($text -match '\b6\.2\.0\b') | Should -BeTrue -Because 'Pester 6.2.0 is used'
        ($text -match '\b5\.7\.1\b') | Should -BeTrue -Because 'Pester 5.7.1 is the fallback'
        $cache = @(Get-Steps $job | Where-Object { [string]$_['uses'] -like 'actions/cache@*' })
        $cache.Count | Should -Be 1
        [string]$cache[0]['with']['key'] | Should -Match 'matrix\.shell'
    }

    It 'Runs the Go tests in addition, in pwsh for part 1/4 (RG-5)' {
        $job = Get-Job $script:Validation $script:TestsName
        $steps = @(Get-Steps $job | Where-Object { (Get-Run $_) -match '\bgo test\b|test\.ps1\b.*-NoPester\b' })
        $steps.Count | Should -Be 1
        $condition = [string]$steps[0]['if']
        $condition | Should -Match "matrix\.shell\s*==\s*'pwsh'"
        $condition | Should -Match "matrix\.part\s*==\s*'1/4'"
        $condition | Should -Not -Match '\|\|'
    }

    It 'Notes that the Pester tests have passed, as the last command after test.ps1 (RG-5)' {
        $job = Get-Job $script:Validation $script:TestsName
        $step = @(Get-Steps $job | Where-Object { [string]$_['name'] -ceq 'Pester tests' })
        $step.Count | Should -Be 1
        $commands = @((Get-Run $step[0]) -split "`n" | Where-Object { $_.Trim() -and -not $_.StartsWith('#') })
        ($commands[-1] -match 'PESTER_PASSED=true\b' -and $commands[-1] -match '\$env:GITHUB_ENV\b' -and
            $commands[-1] -match '-Append\b|>>') | Should -BeTrue -Because 'the last command adds the note to GITHUB_ENV'
        @($commands | Where-Object { $_ -match 'PESTER_PASSED' }).Count | Should -Be 1
        # Nothing else gives the note.
        $written = @(Get-WorkflowLines 'test.yml' | Where-Object { $_ -match 'PESTER_PASSED=|\bPESTER_PASSED\s*:' })
        $written.Count | Should -Be 1
    }

    It 'Writes the note only when test.ps1 has run to its end and passed: <Case> (RG-5)' -ForEach @(
        @{ Case = 'it passes'; Behaviour = '0'; Noted = $true }
        @{ Case = 'it fails'; Behaviour = '1'; Noted = $false }
        @{ Case = 'a test ends the whole process with code 0'; Behaviour = 'end'; Noted = $false }
    ) {
        $world = New-World
        Write-Text ([System.IO.Path]::Combine($world, 'scripts', 'test.ps1')) (
            "if (`$env:SWEEPR_STANDIN -eq 'end') { [System.Environment]::Exit(0) }`nexit [int]`$env:SWEEPR_STANDIN`n")
        $notes = [System.IO.Path]::Combine($world, 'github-env')
        Write-Text $notes ''
        $pester = @(Get-Module -Name Pester)[0]
        $modules = Split-Path -Parent $pester.ModuleBase
        if ((Split-Path -Leaf $modules) -eq 'Pester') { $modules = Split-Path -Parent $modules }
        $run = Invoke-StepCommands (Get-Run (Get-Step 'test.yml' 'Pester tests')) $world @{
            SWEEPR_STANDIN = $Behaviour; GITHUB_ENV = $notes; PART = '1/4'; PESTER_VERSION = [string]$pester.Version
            PSModulePath = $modules + [System.IO.Path]::PathSeparator + $env:PSModulePath
        }
        ([System.IO.File]::ReadAllText($notes) -match 'PESTER_PASSED=true') | Should -Be $Noted -Because $run.Text
        if ($Behaviour -eq '1') { $run.Code | Should -Not -Be 0 }
    }

    It 'Fails in a step of its own when the note is missing (RG-5)' {
        $job = Get-Job $script:Validation $script:TestsName
        $steps = @(Get-Steps $job)
        $tests = @(0..($steps.Count - 1) | Where-Object { [string]$steps[$_]['name'] -ceq 'Pester tests' })
        $tests.Count | Should -Be 1
        $checks = @(foreach ($i in ($tests[0] + 1)..$steps.Count) {
                if ($i -lt $steps.Count -and (Get-Run $steps[$i]) -match '\$env:PESTER_PASSED\b') { $steps[$i] }
            })
        $checks.Count | Should -Be 1 -Because 'a step after the tests looks for the note'
        $checks[0].Contains('if') | Should -BeFalse
        $checks[0].Contains('continue-on-error') | Should -BeFalse
        Get-Shell $script:Validation $job $checks[0] | Should -Match '^\$\{\{\s*matrix\.shell\s*\}\}$'
        $without = Invoke-StepCommands (Get-Run $checks[0]) (New-World)
        $without.Code | Should -Not -Be 0 -Because $without.Text
        $with = Invoke-StepCommands (Get-Run $checks[0]) (New-World) @{ PESTER_PASSED = 'true' }
        $with.Code | Should -Be 0 -Because $with.Text
    }

    It 'Builds the programs and then checks them, on Windows within 15 minutes (RG-5)' {
        $job = Get-Job $script:Validation 'Build'
        [string]$job['runs-on'] | Should -Match '^windows-'
        [string]$job['timeout-minutes'] | Should -BeExactly '15'
        $runs = (Get-Steps $job | ForEach-Object { Get-Run $_ }) -join "`n"
        ($runs -match '(?<![\w-])build\.ps1\b') | Should -BeTrue -Because 'the job runs build.ps1'
        ($runs -match 'check-programs\.ps1\s+-Folder\s+[''"]?(\.[\\/])?bin\b') | Should -BeTrue -Because 'the job checks the programs in bin'
        [regex]::Match($runs, '(?<![\w-])build\.ps1\b').Index | Should -BeLessThan ([regex]::Match($runs, 'check-programs\.ps1').Index)
    }

    It 'Checks that the system folders are protected, on Windows within 10 minutes (RG-5)' {
        $job = Get-Job $script:Validation 'Security Checks'
        [string]$job['runs-on'] | Should -Match '^windows-'
        [string]$job['timeout-minutes'] | Should -BeExactly '10'
        $runs = (Get-Steps $job | ForEach-Object { Get-Run $_ }) -join "`n"
        ($runs -match 'lib[\\/]core[\\/]base\.ps1') | Should -BeTrue -Because 'the job loads base.ps1'
        ($runs -match 'file_ops\.ps1') | Should -BeTrue -Because 'the job loads file_ops.ps1'
        ($runs -match 'Test-SwProtectedPath') | Should -BeTrue -Because 'the job asks whether a path is protected'
        foreach ($folder in 'C:\Windows', 'C:\Windows\System32', 'C:\Program Files', 'C:\Program Files (x86)') {
            ($runs -match ('[''"]' + [regex]::Escape($folder) + '[''"]')) | Should -BeTrue -Because "$folder is asked about"
        }
        ($runs -match '\bexit 1\b|\bthrow\b') | Should -BeTrue -Because 'an unprotected folder fails the job'
        ($runs -match 'Remove-Item|password') | Should -BeFalse -Because 'searches that only print lines check nothing'
    }

    It 'Runs the gate on Linux in four parts, each for at most 30 minutes (RG-5)' {
        $job = Get-Job $script:Validation $script:GateName
        [string]$job['runs-on'] | Should -Match '^ubuntu-'
        [string]$job['timeout-minutes'] | Should -BeExactly '30'
        [string]$job['strategy']['fail-fast'] | Should -BeExactly 'false'
        $matrix = $job['strategy']['matrix']
        $matrix.Count | Should -Be 1
        @($matrix['part']) -join ' ' | Should -BeExactly '1/4 2/4 3/4 4/4'
        $job.Contains('if') | Should -BeFalse
    }

    It 'Runs gate.sh for the part of the matrix, in every job of the gate (RG-5)' {
        $job = Get-Job $script:Validation $script:GateName
        $steps = @(Get-Steps $job | Where-Object { (Get-Run $_) -match 'scripts/gate\.sh\b' })
        $steps.Count | Should -Be 1
        $steps[0].Contains('if') | Should -BeFalse
        $text = Get-Run $steps[0]
        ($text -match 'scripts/gate\.sh\s+--part\s') | Should -BeTrue -Because 'each job runs its part'
        if ($steps[0]['env']) { $text += ' ' + (Format-Map $steps[0]['env']) }
        ($text -match 'matrix\.part') | Should -BeTrue -Because 'the part comes from the matrix'
    }
}

Describe 'The gofmt step of Check, run with a stand-in for gofmt (RG-4)' {
    BeforeAll {
        # A gofmt that writes what it was asked, lists the files it is told to and ends as it is told.
        $script:Tools = New-World
        if ($script:OnWindows) {
            $text = "@echo off`r`n>>`"%SWEEPR_STANDIN_LOG%`" echo gofmt %*`r`nif not `"%SWEEPR_STANDIN_LISTS%`"==`"`" echo %SWEEPR_STANDIN_LISTS%`r`nexit /b %SWEEPR_STANDIN_CODE%`r`n"
            Write-Text ([System.IO.Path]::Combine($script:Tools, 'gofmt.cmd')) $text
        }
        else {
            $file = [System.IO.Path]::Combine($script:Tools, 'gofmt')
            Write-Text $file "#!/bin/sh`necho `"gofmt `$*`" >> `"`$SWEEPR_STANDIN_LOG`"`n[ -n `"`$SWEEPR_STANDIN_LISTS`" ] && echo `"`$SWEEPR_STANDIN_LISTS`"`nexit `"`$SWEEPR_STANDIN_CODE`"`n"
            & /bin/chmod +x $file
        }
        function script:Invoke-Gofmt([string]$Lists, [int]$Code) {
            $world = New-World
            $log = [System.IO.Path]::Combine($world, 'gofmt.log')
            $run = Invoke-StepCommands (Get-Run (Get-Step 'check.yml' 'gofmt')) $world @{
                PATH = $script:Tools + [System.IO.Path]::PathSeparator + $env:PATH
                SWEEPR_STANDIN_LOG = $log; SWEEPR_STANDIN_LISTS = $Lists; SWEEPR_STANDIN_CODE = $Code
            }
            $calls = @()
            if ([System.IO.File]::Exists($log)) { $calls = @([System.IO.File]::ReadAllLines($log)) }
            $run | Add-Member -NotePropertyName Calls -NotePropertyValue $calls
            return $run
        }
    }

    It 'Passes when gofmt -l cmd lists nothing (RG-4)' {
        $run = Invoke-Gofmt '' 0
        $run.Code | Should -Be 0 -Because $run.Text
        $run.Calls -join ', ' | Should -BeExactly 'gofmt -l cmd'
    }

    It 'Fails when <Case> (RG-4)' -ForEach @(
        @{ Case = 'gofmt lists a file'; Lists = 'cmd/analyze/main.go'; Code = 0 }
        @{ Case = 'gofmt fails'; Lists = ''; Code = 2 }
    ) {
        $run = Invoke-Gofmt $Lists $Code
        $run.Code | Should -Not -Be 0 -Because $run.Text
    }
}

Describe 'The syntax step of Check, run on a folder of its own (RG-4)' {
    BeforeAll {
        function script:Invoke-Parse([System.Collections.IDictionary]$Files) {
            $world = New-World
            foreach ($name in $Files.Keys) {
                Write-Text ([System.IO.Path]::Combine([string[]](@($world) + $name.Split('/')))) $Files[$name]
            }
            return Invoke-StepCommands (Get-Run (Get-Step 'check.yml' 'Parse all scripts*')) $world
        }
    }

    It 'Passes for scripts without a syntax error (RG-4)' {
        $run = Invoke-Parse @{ 'one.ps1' = '$a = 1'; 'lib/core/two.ps1' = 'function Get-Two { 2 }' }
        $run.Code | Should -Be 0 -Because $run.Text
    }

    It 'Fails for a script with a syntax error deep in the folder (RG-4)' {
        $run = Invoke-Parse @{ 'one.ps1' = '$a = 1'; 'lib/core/two.ps1' = 'function Get-Two { 2' }
        $run.Code | Should -Not -Be 0 -Because $run.Text
        $run.Text | Should -Match 'two\.ps1'
    }

    It 'Fails when it finds no script (RG-4)' {
        $run = Invoke-Parse @{ 'readme.txt' = 'no script here' }
        $run.Code | Should -Not -Be 0 -Because $run.Text
    }
}

Describe 'The protected folders step of Validation, run with a stand-in (RG-5)' {
    BeforeAll {
        # Test-SwProtectedPath answers as told for one folder and $true for all others.
        function script:Invoke-Protected([string]$Folder, [string]$Answer) {
            $world = New-World
            $log = [System.IO.Path]::Combine($world, 'asked.log')
            Write-Text ([System.IO.Path]::Combine($world, 'lib', 'core', 'base.ps1')) ''
            $standin = @(
                'function Test-SwProtectedPath {'
                '    param([string]$Path)'
                '    [System.IO.File]::AppendAllText($env:SWEEPR_STANDIN_LOG, $Path + "`n")'
                '    if ($Path -ne $env:SWEEPR_STANDIN_FOLDER) { return $true }'
                '    if ($env:SWEEPR_STANDIN_ANSWER -eq ''no'') { return $false }'
                '}'
            )
            Write-Text ([System.IO.Path]::Combine($world, 'lib', 'core', 'file_ops.ps1')) ($standin -join "`n")
            $run = Invoke-StepCommands (Get-Run (Get-Step 'test.yml' 'System folders are protected')) $world @{
                SWEEPR_STANDIN_LOG = $log; SWEEPR_STANDIN_FOLDER = $Folder; SWEEPR_STANDIN_ANSWER = $Answer
            }
            $asked = [string[]]@()
            if ([System.IO.File]::Exists($log)) { $asked = [string[]]@([System.IO.File]::ReadAllLines($log)) }
            [System.Array]::Sort($asked, [System.StringComparer]::Ordinal)
            $run | Add-Member -NotePropertyName Asked -NotePropertyValue $asked
            return $run
        }
    }

    It 'Asks about the four system folders and passes when all are protected (RG-5)' {
        $run = Invoke-Protected '' 'no'
        $run.Code | Should -Be 0 -Because $run.Text
        $run.Asked -join ', ' | Should -BeExactly 'C:\Program Files, C:\Program Files (x86), C:\Windows, C:\Windows\System32'
    }

    It 'Fails when <Folder> is not protected (RG-5)' -ForEach @(
        @{ Folder = 'C:\Windows' }
        @{ Folder = 'C:\Windows\System32' }
        @{ Folder = 'C:\Program Files' }
        @{ Folder = 'C:\Program Files (x86)' }
    ) {
        $run = Invoke-Protected $Folder 'no'
        $run.Code | Should -Not -Be 0 -Because $run.Text
    }

    It 'Fails when there is no answer for a folder (RG-5)' {
        $run = Invoke-Protected 'C:\Windows' 'none'
        $run.Code | Should -Not -Be 0 -Because $run.Text
    }
}

Describe 'Pages (RG-2)' {
    It 'Keeps its rights, its concurrency and its limits (RG-2)' {
        $pages = Get-Workflow 'pages.yml'
        Format-Map $pages['permissions'] | Should -BeExactly 'contents=read'
        Format-Map $pages['concurrency'] | Should -BeExactly 'cancel-in-progress=false group=pages'
        $pages['jobs'].Count | Should -Be 2
        $pages['jobs']['build'].Contains('permissions') | Should -BeFalse
        Format-Map $pages['jobs']['deploy']['permissions'] | Should -BeExactly 'id-token=write pages=write'
        foreach ($job in $pages['jobs'].Values) { [string]$job['timeout-minutes'] | Should -BeExactly '5' }
    }
}
