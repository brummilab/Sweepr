# Sweepr - text checks of the GitHub workflows: pinned actions, credentials, rights, concurrency, jobs and limits.
#
# The files are read with a small reader for the part of YAML that the workflows use. Nothing is run.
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
        $steps[0].Contains('continue-on-error') | Should -BeFalse
    }

    It 'Runs golangci-lint v2.12.2 over cmd for at most 5 minutes, as advice only (RG-4)' {
        $steps = @(Get-Steps $script:Lint | Where-Object { ([string]$_['uses'] + (Get-Run $_)) -match 'golangci-lint' })
        $steps.Count | Should -BeGreaterThan 0
        $text = ($steps | ForEach-Object {
                $with = ''
                if ($_['with']) { $with = Format-Map $_['with'] }
                "$(Get-Run $_) $with timeout-minutes=$($_['timeout-minutes']) continue-on-error=$($_['continue-on-error'])"
            }) -join "`n"
        ($text -match 'v2\.12\.2') | Should -BeTrue -Because 'the version is fixed'
        ($text -match '\./cmd/\.\.\.') | Should -BeTrue -Because 'it looks at ./cmd/...'
        ($text -match '--timeout[= ]5m\b|timeout-minutes=5\b') | Should -BeTrue -Because 'it has 5 minutes'
        ($text -match 'continue-on-error=true\b|--issues-exit-code[= ]0\b') | Should -BeTrue -Because 'its findings do not fail the job'
    }

    It 'Parses every script with Windows PowerShell 5.1 (RG-4)' {
        $steps = @(Get-Steps $script:Lint | Where-Object { (Get-Run $_) -match '\*\.ps1' -and (Get-Run $_) -match 'ParseFile|ParseInput|PSParser|ScriptBlock\]::Create' })
        $steps.Count | Should -Be 1
        # The default shell of a Windows runner is PowerShell 7, which reads a file without BOM as UTF-8.
        Get-Shell $script:Check $script:Lint $steps[0] | Should -BeExactly 'powershell'
        Test-Run $steps '\bexit\b|\bthrow\b' | Should -BeTrue -Because 'a syntax error fails the job'
        $steps[0].Contains('continue-on-error') | Should -BeFalse
    }
}

Describe 'Validation (RG-5)' {
    BeforeAll {
        $script:Validation = Get-Workflow 'test.yml'
        $script:TestsName = 'Tests (${{ matrix.shell }}, ${{ matrix.part }})'
    }

    It 'Has exactly the jobs Tests, Build, Security Checks and Gate (Linux) (RG-5)' {
        $names = [string[]]@($script:Validation['jobs'].Values | ForEach-Object { [string]$_['name'] })
        [System.Array]::Sort($names, [System.StringComparer]::Ordinal)
        $names -join ' | ' | Should -BeExactly ('Build | Gate (Linux) | Security Checks | ' + $script:TestsName)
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

    It 'Runs the gate on Linux for at most 50 minutes (RG-5)' {
        $job = Get-Job $script:Validation 'Gate (Linux)'
        [string]$job['runs-on'] | Should -Match '^ubuntu-'
        [string]$job['timeout-minutes'] | Should -BeExactly '50'
        (((Get-Steps $job | ForEach-Object { Get-Run $_ }) -join "`n") -match 'scripts/gate\.sh\b') | Should -BeTrue -Because 'the job runs the gate'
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
