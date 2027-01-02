# Sweepr - text check of the workflow that makes a release, .github/workflows/release.yml, and of what no
# script and no workflow may do with a release.
#
# The workflow is read by a small reader for the part of YAML that workflows use.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:File = [System.IO.Path]::Combine($script:RepoRoot, '.github', 'workflows', 'release.yml')

    # Maps become ordered tables, lists become lists, everything else stays text.
    function script:ConvertFrom-WorkflowText([string]$Text) {
        $lines = [System.Collections.Generic.List[string]]::new()
        foreach ($line in $Text.Replace("`r`n", "`n").Split("`n")) { $lines.Add($line) }
        $at = @{ Line = 0 }
        return (Read-Node $lines $at 0)
    }

    function script:Get-NextLine($Lines, $At) {
        while ($At.Line -lt $Lines.Count -and $Lines[$At.Line] -match '\A\s*(#.*)?\z') { $At.Line++ }
        if ($At.Line -ge $Lines.Count) { return $null }
        $line = $Lines[$At.Line]
        return @{ Indent = $line.Length - $line.TrimStart(' ').Length; Text = $line.Trim() }
    }

    function script:ConvertFrom-Scalar([string]$Text) {
        $Text = $Text.Trim()
        if ($Text -match '\A"((?:[^"\\]|\\.)*)"\s*(#.*)?\z') { return $Matches[1] }
        if ($Text -match "\A'((?:[^']|'')*)'\s*(#.*)?\z") { return $Matches[1].Replace("''", "'") }
        return ($Text -replace '(\A|\s+)#.*\z', '')
    }

    function script:Read-Node($Lines, $At, [int]$Indent) {
        $next = Get-NextLine $Lines $At
        if ($null -eq $next -or $next.Indent -lt $Indent) { return $null }
        $own = $next.Indent
        if ($next.Text -match '\A-(\s|\z)') {
            $list = [System.Collections.Generic.List[object]]::new()
            while ($null -ne ($next = Get-NextLine $Lines $At) -and $next.Indent -eq $own -and $next.Text -match '\A-(\s|\z)') {
                $rest = $next.Text.Substring(1).TrimStart()
                if ($rest -match '\A([A-Za-z0-9_.-]+|"[^"]*"|''[^'']*''):(\s|\z)') {
                    # The first key of a map stands behind the dash; read it at its own column.
                    $Lines[$At.Line] = (' ' * ($own + $next.Text.Length - $rest.Length)) + $rest
                    $list.Add((Read-Node $Lines $At ($own + 1)))
                }
                elseif ($rest) { $At.Line++; $list.Add((ConvertFrom-Scalar $rest)) }
                else { $At.Line++; $list.Add((Read-Node $Lines $At ($own + 1))) }
            }
            return , $list
        }
        $map = [ordered]@{}
        while ($null -ne ($next = Get-NextLine $Lines $At) -and $next.Indent -eq $own) {
            if ($next.Text -notmatch '\A([A-Za-z0-9_.-]+|"[^"]*"|''[^'']*''):(\s+(.*))?\z') { throw "release.yml line $($At.Line + 1) is not understood: $($next.Text)" }
            $key = $Matches[1].Trim('"', "'")
            $value = "$($Matches[3])".Trim()
            if ($map.Contains($key)) { throw "release.yml line $($At.Line + 1) repeats the key $key" }
            $At.Line++
            if ($value -match '\A[|>][+-]?[0-9]?\s*(#.*)?\z') {
                $block = [System.Collections.Generic.List[string]]::new()
                while ($At.Line -lt $Lines.Count -and ($Lines[$At.Line] -match '\A\s*\z' -or
                        $Lines[$At.Line].Length - $Lines[$At.Line].TrimStart(' ').Length -gt $own)) {
                    $block.Add($Lines[$At.Line].Trim()); $At.Line++
                }
                $map[$key] = $block -join "`n"
            }
            elseif ($value -eq '' -or $value.StartsWith('#')) {
                $child = Get-NextLine $Lines $At
                if ($null -ne $child -and ($child.Indent -gt $own -or ($child.Indent -eq $own -and $child.Text -match '\A-(\s|\z)'))) {
                    $map[$key] = Read-Node $Lines $At $child.Indent
                }
                else { $map[$key] = '' }
            }
            elseif ($value -match '\A\{\s*\}\s*(#.*)?\z') { $map[$key] = [ordered]@{} }
            elseif ($value -match '\A\[(.*)\]\s*(#.*)?\z') {
                $list = [System.Collections.Generic.List[object]]::new()
                foreach ($item in $Matches[1].Split(',')) { if ($item.Trim()) { $list.Add((ConvertFrom-Scalar $item)) } }
                $map[$key] = $list
            }
            else {
                $scalar = ConvertFrom-Scalar $value
                # A value may go on in deeper lines.
                while ($null -ne ($more = Get-NextLine $Lines $At) -and $more.Indent -gt $own) { $scalar += " $($more.Text)"; $At.Line++ }
                $map[$key] = $scalar
            }
        }
        return $map
    }

    $script:Text = ''
    $script:Flow = $null
    if ([System.IO.File]::Exists($script:File)) {
        $script:Text = [System.IO.File]::ReadAllText($script:File)
        $script:Flow = ConvertFrom-WorkflowText $script:Text
    }

    function script:Get-FlowJob([string]$Name) {
        if ($null -eq $script:Flow) { throw '.github/workflows/release.yml is missing' }
        $job = $script:Flow['jobs'][$Name]
        if ($null -eq $job) { throw "release.yml has no job $Name" }
        return $job
    }

    function script:Get-Step([string]$Job) { return @((Get-FlowJob $Job)['steps']) }

    # The run commands of a job in one text, with continued lines joined.
    function script:Get-RunText([string]$Job) {
        $commands = @(Get-Step $Job | ForEach-Object { $_['run'] } | Where-Object { $_ }) -join "`n"
        return ($commands -replace '(\\|`)\r?\n\s*', ' ')
    }

    function script:Get-Used([string]$Job, [string]$Action) {
        return @(Get-Step $Job | Where-Object { "$($_['uses'])" -like "$Action@*" })
    }

    function script:Get-Map($Map) {
        if ($null -eq $Map -or $Map -isnot [System.Collections.IDictionary]) { return "$Map" }
        return @($Map.Keys | Sort-Object | ForEach-Object { "$_=$($Map[$_])" }) -join ', '
    }
}

Describe 'release.yml' {
    It 'RF-1 starts by hand only' {
        $script:Flow | Should -Not -BeNullOrEmpty -Because '.github/workflows/release.yml must exist'
        @($script:Flow['on'].Keys) -join ', ' | Should -BeExactly 'workflow_dispatch'
    }

    It 'RF-1 has one input, draft, a boolean that is off by default' {
        $script:Flow | Should -Not -BeNullOrEmpty
        $inputs = $script:Flow['on']['workflow_dispatch']['inputs']
        @($inputs.Keys) -join ', ' | Should -BeExactly 'draft'
        $inputs['draft']['type'] | Should -BeExactly 'boolean'
        $inputs['draft']['default'] | Should -BeExactly 'false'
        $inputs['draft']['description'] | Should -Match '(?i)draft'
        $inputs['draft']['description'] | Should -Not -Match '[^\x20-\x7E]'
    }

    It 'RF-2 grants no rights at the top' {
        $script:Flow | Should -Not -BeNullOrEmpty
        $script:Flow.Contains('permissions') | Should -BeTrue
        $script:Flow['permissions'] -is [System.Collections.IDictionary] | Should -BeTrue
        $script:Flow['permissions'].Count | Should -Be 0
    }

    It 'RF-2 has the jobs check, build, try and draft' {
        $script:Flow | Should -Not -BeNullOrEmpty
        @($script:Flow['jobs'].Keys) -join ', ' | Should -BeExactly 'check, build, try, draft'
    }

    It 'RF-2 runs <Job> after <Needs>, on <Runner>, for at most <Minutes> minutes' -ForEach @(
        @{ Job = 'check'; Needs = ''; Runner = 'ubuntu-latest'; Minutes = '10' }
        @{ Job = 'build'; Needs = 'check'; Runner = 'windows-latest'; Minutes = '20' }
        @{ Job = 'try'; Needs = 'build, check'; Runner = 'windows-latest'; Minutes = '30' }
        @{ Job = 'draft'; Needs = 'build, check, try'; Runner = 'ubuntu-latest'; Minutes = '10' }
    ) {
        $definition = Get-FlowJob $Job
        @($definition['needs'] | Where-Object { $_ } | Sort-Object) -join ', ' | Should -BeExactly $Needs
        $definition['runs-on'] | Should -BeExactly $Runner
        $definition['timeout-minutes'] | Should -BeExactly $Minutes
    }

    It 'S-3 gives <Job> the rights <Rights>' -ForEach @(
        @{ Job = 'check'; Rights = 'actions=read, contents=read' }
        @{ Job = 'build'; Rights = 'contents=read' }
        @{ Job = 'try'; Rights = 'contents=read' }
        @{ Job = 'draft'; Rights = 'actions=read, contents=write' }
    ) {
        Get-Map (Get-FlowJob $Job)['permissions'] | Should -BeExactly $Rights
    }

    It 'S-3 says contents: write exactly once and grants no other right to write' {
        $script:Text | Should -Not -BeNullOrEmpty
        $code = @($script:Text.Split("`n") | Where-Object { $_ -notmatch '\A\s*#' }) -join "`n"
        @([regex]::Matches($code, '\bcontents\s*:\s*[''"]?write\b')).Count | Should -Be 1
        @([regex]::Matches($code, ':\s*[''"]?write(-all)?[''"]?\s*([,}#\r\n]|\z)')).Count | Should -Be 1
    }

    It 'S-3 uses no action and no checkout in the job draft' {
        @(Get-Step 'draft' | Where-Object { $_.Contains('uses') }).Count | Should -Be 0
        (Get-FlowJob 'draft').Contains('uses') | Should -BeFalse
        Get-RunText 'draft' | Should -Not -Match '\bgit\s+(clone|fetch|checkout)\b|\brepo\s+clone\b|scripts[/\\]'
    }

    It 'RF-3 makes the job draft only with the input, and never after a job that failed' {
        $condition = "$((Get-FlowJob 'draft')['if'])"
        $condition | Should -Match "(?<![\w.!])(?<!!\s)inputs\.draft\b|github\.event\.inputs\.draft\s*==\s*'true'"
        $condition | Should -Not -Match '!\s*inputs\.draft|\|\||always\(|failure\(|cancelled\('
    }

    It 'RF-3 runs <Job> also without the input' -ForEach @(
        @{ Job = 'check' }
        @{ Job = 'build' }
        @{ Job = 'try' }
    ) {
        (Get-FlowJob $Job).Contains('if') | Should -BeFalse
    }

    It 'S-1 lets no failed step or job pass' {
        $script:Text | Should -Not -BeNullOrEmpty
        $script:Text | Should -Not -Match 'continue-on-error'
        $script:Text | Should -Not -Match '\|\|\s*true\b'
    }

    It 'RF-5 puts no expression into a command' {
        foreach ($name in 'check', 'build', 'try', 'draft') {
            foreach ($step in Get-Step $name) {
                "$($step['run'])" | Should -Not -Match '\$\{\{' -Because "a step of $name"
            }
        }
    }

    It 'RF-2 takes the shell of try from a matrix of powershell and pwsh that does not stop at the first failure' {
        $job = Get-FlowJob 'try'
        $matrix = $job['strategy']['matrix']
        @($matrix.Keys).Count | Should -Be 1
        $key = @($matrix.Keys)[0]
        @($matrix[$key] | Sort-Object) -join ', ' | Should -BeExactly 'powershell, pwsh'
        $job['strategy']['fail-fast'] | Should -BeExactly 'false'
        $job['defaults']['run']['shell'] -replace '\s' | Should -BeExactly ('${{matrix.' + $key + '}}')
        @(Get-Step 'try' | Where-Object { $_.Contains('shell') }).Count | Should -Be 0
    }

    It 'RF-2 starts one run at a time for a ref and cancels none' {
        $script:Flow | Should -Not -BeNullOrEmpty
        $concurrency = $script:Flow['concurrency']
        $concurrency['group'] | Should -Match 'github\.ref'
        "$($concurrency['cancel-in-progress'])" | Should -Not -Match '(?i)true'
    }

    It 'RF-2 checks the conditions in check, with -DraftNotes for a draft, and keeps the release text as notes' {
        $commands = Get-RunText 'check'
        $commands | Should -Match 'check-release\.ps1'
        $commands | Should -Match '-DraftNotes\b'
        @(Get-Used 'check' 'actions/checkout').Count | Should -Be 1
        $upload = @(Get-Used 'check' 'actions/upload-artifact')
        $upload.Count | Should -Be 1
        $upload[0]['with']['name'] | Should -BeExactly 'notes'
    }

    It 'RF-2 builds with Go 1.26 after govulncheck in a fixed version and keeps the files as release' {
        $go = @(Get-Used 'build' 'actions/setup-go')
        $go.Count | Should -Be 1
        $go[0]['with']['go-version'] | Should -BeExactly '1.26.x'
        $commands = Get-RunText 'build'
        $commands | Should -Match 'golang\.org/x/vuln/cmd/govulncheck@v[0-9]+\.[0-9]+\.[0-9]+'
        $commands | Should -Match 'govulncheck[^\r\n]*\./cmd/\.\.\.'
        $commands | Should -Match 'build-release\.ps1'
        $commands.IndexOf('govulncheck') | Should -BeLessThan $commands.IndexOf('build-release.ps1')
        $upload = @(Get-Used 'build' 'actions/upload-artifact')
        $upload.Count | Should -Be 1
        $upload[0]['with']['name'] | Should -BeExactly 'release'
    }

    It 'S-4 tries the files of the artifact release' {
        $download = @(Get-Used 'try' 'actions/download-artifact')
        $download.Count | Should -Be 1
        $download[0]['with']['name'] | Should -BeExactly 'release'
        Get-RunText 'try' | Should -Match 'try-release\.ps1[^\r\n]*-ReleaseFolder\b'
        Get-RunText 'try' | Should -Not -Match 'build-release\.ps1|\bgo\s+build\b'
    }

    It 'RF-2 keeps every artifact for one day and lets a repeated job replace it' {
        $uploads = @(Get-Used 'check' 'actions/upload-artifact') + @(Get-Used 'build' 'actions/upload-artifact')
        $uploads.Count | Should -Be 2
        foreach ($upload in $uploads) {
            $upload['with']['retention-days'] | Should -BeExactly '1'
            $upload['with']['overwrite'] | Should -BeExactly 'true'
        }
    }

    It 'replaces release-windows.yml' {
        Test-Path -LiteralPath $script:File | Should -BeTrue
        Test-Path -LiteralPath ([System.IO.Path]::Combine($script:RepoRoot, '.github', 'workflows', 'release-windows.yml')) | Should -BeFalse
    }
}

Describe 'what the scripts and workflows do with a release' {
    BeforeAll {
        # Every file below scripts and .github, with continued lines joined.
        $script:Sources = [ordered]@{}
        foreach ($folder in 'scripts', '.github') {
            foreach ($file in [System.IO.Directory]::GetFiles((Join-Path $script:RepoRoot $folder), '*', [System.IO.SearchOption]::AllDirectories)) {
                if ($file -match '\.pyc\z|__pycache__') { continue }
                $name = $file.Substring($script:RepoRoot.Length + 1).Replace('\', '/')
                $script:Sources[$name] = [System.IO.File]::ReadAllText($file) -replace '(\\|`)\r?\n\s*', ' '
            }
        }

        function script:Find-Line([string]$Pattern) {
            foreach ($name in $script:Sources.Keys) {
                foreach ($line in $script:Sources[$name].Split("`n")) {
                    if ($line -match $Pattern) { "${name}: $($line.Trim())" }
                }
            }
        }
    }

    It 'S-2 creates a release in one place only, as a draft' {
        $found = @(Find-Line 'release\s+create\b')
        $found.Count | Should -Be 1 -Because ($found -join "`n")
        $found[0] | Should -Match '\A\.github/workflows/release\.yml: '
        $found[0] | Should -Match '\s--draft(\s|\z)'
    }

    It 'S-2 has no <Label>' -ForEach @(
        @{ Label = 'release edit'; Pattern = 'release\s+edit\b' }
        @{ Label = 'release delete'; Pattern = 'release\s+delete\b' }
        @{ Label = 'release taken out of the draft state'; Pattern = '--draft[= ]false\b' }
        @{ Label = 'git push'; Pattern = '\bgit\s+push\b' }
        @{ Label = 'git tag'; Pattern = '\bgit\s+tag\b' }
        @{ Label = 'writing request to the API by hand'; Pattern = '(\s-X\s*|--method[= ]\s*)[''"]?(POST|PATCH|PUT|DELETE)\b' }
    ) {
        $found = @(Find-Line $Pattern)
        $found.Count | Should -Be 0 -Because ($found -join "`n")
    }
}
