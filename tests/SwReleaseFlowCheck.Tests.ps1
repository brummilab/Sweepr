# Sweepr - tests for scripts/check-release.ps1 run as a script in a process of its own: the probe, the
# conditions for a draft and the release text.
#
# The script runs from a copy in a repository below TestDrive. The copy of release-functions.ps1 gets a
# stand-in for Invoke-SwBuildTool appended, so that the later definition wins: gh is not started, its
# answers come from files and every call is written to a log. git is real.

BeforeDiscovery {
    $outcomes = @(
        @{ State = 'Waiting'; Status = 'in_progress'; Conclusion = $null; Text = $null; Code = 0 }
        @{ State = 'Missing'; Status = $null; Conclusion = $null; Text = '{"total_count":0,"workflow_runs":[]}'; Code = 0 }
        @{ State = 'Failed'; Status = 'completed'; Conclusion = 'failure'; Text = $null; Code = 0 }
        @{ State = 'unknown because the query failed'; Status = $null; Conclusion = $null; Text = '{"message":"Server Error"}'; Code = 1 }
        @{ State = 'unknown because the answer is no JSON'; Status = $null; Conclusion = $null; Text = '<html>busy</html>'; Code = 0 }
        @{ State = 'unknown because the answer is empty'; Status = $null; Conclusion = $null; Text = ''; Code = 0 }
    )
    $script:Stops = @(foreach ($workflow in 'check.yml', 'test.yml') {
            foreach ($outcome in $outcomes) {
                $case = @{ Workflow = $workflow }
                foreach ($key in $outcome.Keys) { $case[$key] = $outcome[$key] }
                $case
            }
        })
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Scripts = [System.IO.Path]::Combine($script:RepoRoot, 'scripts')
    $script:Shell = (Get-Process -Id $PID).Path
    $script:Section = "- Added $([char]0x00C4) things.`n`n### Fixed`n- Fixed it."
    $script:Unreleased = @{ en = '## Unreleased'; de = "## Unver$([char]0x00F6)ffentlicht" }
    $script:StandIn = @'
$script:SwFlowTool = ${function:Invoke-SwBuildTool}
function Invoke-SwBuildTool {
    param([string]$FilePath, [string[]]$ArgumentList, [string]$WorkingDirectory, [hashtable]$Environment)
    if ([System.IO.Path]::GetFileNameWithoutExtension($FilePath) -ne 'gh') { return & $script:SwFlowTool @PSBoundParameters }
    [System.IO.File]::AppendAllText($env:SWEEPR_GH_LOG, ($ArgumentList -join "`t") + "`n")
    $name = 'other'
    foreach ($word in $ArgumentList) {
        if ($word -match 'git/matching-refs/tags/') { $name = 'tag' }
        elseif ($word -match 'actions/workflows/([A-Za-z]+\.yml)/runs') { $name = $Matches[1] }
    }
    $answer = [System.IO.Path]::Combine($env:SWEEPR_GH_ANSWERS, $name)
    $code = 1
    $text = ''
    if ([System.IO.File]::Exists("$answer.json")) { $text = [System.IO.File]::ReadAllText("$answer.json"); $code = 0 }
    if ([System.IO.File]::Exists("$answer.code")) { $code = [int][System.IO.File]::ReadAllText("$answer.code") }
    return [pscustomobject]@{ ExitCode = $code; Output = $text }
}
'@

    function script:Write-Text([string]$Path, [string]$Text) {
        $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($false))
    }

    # A change list with the sections in the given order; 'Unreleased' stands for unreleased changes.
    function script:Get-ChangeList([string]$Language, [string[]]$Versions) {
        $text = "# Changelog`n`nAll changes for users.`n"
        $days = @{ '0.2.0' = '2027-01-15'; '0.1.0' = '2026-12-01' }
        foreach ($version in $Versions) {
            if ($version -eq 'Unreleased') { $text += "`n$($script:Unreleased[$Language])`n- Later.`n" }
            elseif ($version -eq '0.2.0' -and $Language -eq 'en') { $text += "`n## 0.2.0 - $($days[$version])`n$($script:Section)`n" }
            else { $text += "`n## $version - $($days[$version])`n- One change.`n" }
        }
        return $text
    }

    function script:Set-ChangeList([string[]]$Versions, [string[]]$German = $Versions) {
        Write-Text (Join-Path $script:Repo 'CHANGELOG.md') (Get-ChangeList 'en' $Versions)
        Write-Text (Join-Path $script:Repo 'CHANGELOG.de.md') (Get-ChangeList 'de' $German)
    }

    function script:Invoke-Git([string[]]$Words) {
        $options = @('-C', $script:Repo, '-c', 'core.autocrlf=false', '-c', 'core.safecrlf=false', '-c', 'user.name=Example',
            '-c', 'user.email=example@example.invalid', '-c', 'commit.gpgsign=false')
        $result = & git @options @Words
        if ($LASTEXITCODE -ne 0) { throw "git $($Words -join ' ') failed" }
        return $result
    }

    function script:Copy-Sources([string]$Root) {
        foreach ($file in 'release-functions.ps1', 'check-release.ps1') {
            $from = Join-Path $script:Scripts $file
            if ([System.IO.File]::Exists($from)) { Write-Text ([System.IO.Path]::Combine($Root, 'scripts', $file)) ([System.IO.File]::ReadAllText($from)) }
        }
        $functions = [System.IO.Path]::Combine($Root, 'scripts', 'release-functions.ps1')
        if ([System.IO.File]::Exists($functions)) { [System.IO.File]::AppendAllText($functions, "`r`n" + $script:StandIn + "`r`n") }
        $lib = Join-Path $script:RepoRoot 'lib'
        foreach ($file in [System.IO.Directory]::GetFiles($lib, '*.ps1', [System.IO.SearchOption]::AllDirectories)) {
            $to = Join-Path $Root ('lib' + $file.Substring($lib.Length))
            $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($to))
            [System.IO.File]::Copy($file, $to)
        }
    }

    $script:Work = [System.IO.Path]::GetFullPath((Join-Path $TestDrive 'work'))
    $script:Repo = Join-Path $script:Work 'release repository'
    Copy-Sources $script:Repo
    Write-Text (Join-Path $script:Repo 'VERSION') "0.2.0`n"
    Set-ChangeList '0.2.0', '0.1.0'
    $null = Invoke-Git 'init', '-q'
    $null = Invoke-Git 'add', '-A', '-f'
    $null = Invoke-Git 'commit', '-q', '-m', 'start'
    $script:Parent = [string](Invoke-Git 'rev-parse', 'HEAD')
    $null = Invoke-Git 'commit', '-q', '--allow-empty', '-m', 'next'
    $script:Head = [string](Invoke-Git 'rev-parse', 'HEAD')

    function script:Get-RunAnswer([string]$Workflow, [string]$Status = 'completed', $Conclusion = 'success') {
        $number = @{ 'check.yml' = 1001; 'test.yml' = 2002 }[$Workflow]
        $run = [ordered]@{
            id = $number; run_number = 7; run_attempt = 1; head_sha = $script:Head; event = 'push'; head_branch = 'main'
            status = $Status; conclusion = $Conclusion
            url = "https://api.github.com/repos/brummilab/sweepr/actions/runs/$number"
            html_url = "https://github.com/brummilab/sweepr/actions/runs/$number"
        }
        return ConvertTo-Json -InputObject ([ordered]@{ total_count = 1; workflow_runs = @($run) }) -Depth 5
    }

    function script:Set-Answer($Case, [string]$Name, [string]$Text, [int]$Code = 0) {
        Write-Text (Join-Path $Case.Answers "$Name.json") $Text
        Write-Text (Join-Path $Case.Answers "$Name.code") "$Code"
    }

    # The repository in the state of a release of 0.2.0, a free tag and two green runs.
    function script:New-Case {
        Write-Text (Join-Path $script:Repo 'VERSION') "0.2.0`n"
        Set-ChangeList '0.2.0', '0.1.0'
        $folder = Join-Path $script:Work ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $case = @{
            Folder = $folder
            Answers = (Join-Path $folder 'answers')
            Log = (Join-Path $folder 'gh.log')
            Notes = (Join-Path $folder 'release notes.md')
            Config = (Join-Path $folder 'gh config')
        }
        $null = [System.IO.Directory]::CreateDirectory($case.Config)
        Set-Answer $case 'tag' '[]'
        foreach ($workflow in 'check.yml', 'test.yml') { Set-Answer $case $workflow (Get-RunAnswer $workflow) }
        return $case
    }

    # A value of $null in Environment leaves the variable unset.
    function script:Invoke-Check($Case, [string]$Words = '', [hashtable]$Environment = @{}, [string]$Root = $script:Repo) {
        $file = [System.IO.Path]::Combine($Root, 'scripts', 'check-release.ps1')
        if (-not [System.IO.File]::Exists($file)) { throw 'scripts/check-release.ps1 is missing' }
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$null)
        $direct = $ast.Find({
                param($n)
                $n -is [System.Management.Automation.Language.CommandAst] -and
                $n.GetCommandName() -match '\A(gh(\.exe)?|Invoke-WebRequest|Invoke-RestMethod|iwr|irm)\z'
            }, $true)
        if ($direct) { throw "scripts/check-release.ps1 is not started, it goes around Invoke-SwBuildTool: $($direct.Extent.Text)" }

        $info = [System.Diagnostics.ProcessStartInfo]::new()
        $info.FileName = $script:Shell
        $info.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $file + '" ' + $Words
        $info.WorkingDirectory = $Case.Folder
        $info.UseShellExecute = $false
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        # A CI runner sets these itself, and gh must find neither a login nor a way out.
        foreach ($name in 'GITHUB_REF', 'GITHUB_SHA', 'GITHUB_OUTPUT', 'GITHUB_ACTIONS', 'GH_TOKEN', 'GITHUB_TOKEN', 'GH_ENTERPRISE_TOKEN',
            'GITHUB_ENTERPRISE_TOKEN', 'GH_HOST', 'GH_REPO', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE') {
            $info.EnvironmentVariables.Remove($name)
        }
        $values = @{
            SWEEPR_GH_LOG = $Case.Log; SWEEPR_GH_ANSWERS = $Case.Answers; GH_CONFIG_DIR = $Case.Config
            HTTPS_PROXY = 'http://127.0.0.1:9'; HTTP_PROXY = 'http://127.0.0.1:9'; GIT_CEILING_DIRECTORIES = $script:Work
        }
        foreach ($key in $Environment.Keys) { $values[$key] = $Environment[$key] }
        foreach ($key in $values.Keys) {
            if ($null -ne $values[$key]) { $info.EnvironmentVariables[$key] = $values[$key] }
        }
        $process = [System.Diagnostics.Process]::Start($info)
        $process.StandardInput.Close()
        $errorTask = $process.StandardError.ReadToEndAsync()
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        if (-not $process.WaitForExit(90000)) {
            $process.Kill()
            throw 'check-release.ps1 did not end'
        }
        $text = ($outputTask.Result + "`n" + $errorTask.Result) -replace '\x1B\[[0-9;]*[A-Za-z]', ''
        # Error views break long lines, so an address is also looked for in the joined text.
        $joined = $text -replace '(?m)^\s*\|\s?', '' -replace '\r?\n', ''
        return [pscustomobject]@{ Code = $process.ExitCode; Text = $text; All = "$text`n$joined" }
    }

    function script:Invoke-Draft($Case, [hashtable]$Environment = @{}, [string]$Root = $script:Repo) {
        $values = @{ GITHUB_REF = 'refs/heads/main'; GITHUB_SHA = $script:Head }
        foreach ($key in $Environment.Keys) { $values[$key] = $Environment[$key] }
        return Invoke-Check $Case ('-DraftNotes "' + $Case.Notes + '"') $values $Root
    }

    # The calls of gh as requests: method, path and the sorted parameters of the query.
    function script:Get-Request($Case) {
        if (-not [System.IO.File]::Exists($Case.Log)) { return }
        foreach ($line in [System.IO.File]::ReadAllText($Case.Log).TrimEnd("`n").Split("`n")) {
            $words = $line.Split("`t")
            $method = ''
            $path = ''
            $query = [System.Collections.Generic.List[string]]::new()
            $fields = 0
            for ($i = 0; $i -lt $words.Count; $i++) {
                $word = $words[$i]
                if ($word -cmatch '\A(-X|--method)\z') { $i++; $method = $words[$i] }
                elseif ($word -cmatch '\A(?:-X|--method=)(.+)\z') { $method = $Matches[1] }
                elseif ($word -cmatch '\A(-f|-F|--field|--raw-field)\z') { $i++; $query.Add($words[$i]); $fields++ }
                elseif ($word -like '*repos/*') {
                    $parts = $word.Split('?')
                    $path = $parts[0].TrimStart('/')
                    if ($parts.Count -gt 1) { foreach ($pair in $parts[1].Split('&')) { $query.Add($pair) } }
                }
            }
            if (-not $method) { $method = if ($fields) { 'POST' } else { 'GET' } }
            $sorted = [string[]]$query.ToArray()
            [System.Array]::Sort($sorted, [System.StringComparer]::Ordinal)
            [pscustomobject]@{ Command = $words[0]; Method = $method.ToUpperInvariant(); Path = $path; Query = ($sorted -join '&') }
        }
    }
    function script:Get-RunRequest($Case) { Get-Request $Case | Where-Object { $_.Path -like '*/actions/workflows/*' } }
    function script:Get-CallCount($Case) { return @(Get-Request $Case).Count }

    $script:Names = @{ 'check.yml' = 'check\.yml|\bCheck\b'; 'test.yml' = 'test\.yml|\bValidation\b' }
    $script:Addresses = @{
        'check.yml' = 'https://github.com/brummilab/sweepr/actions/runs/1001'
        'test.yml' = 'https://github.com/brummilab/sweepr/actions/runs/2002'
    }
}

AfterAll {
    # Git writes its objects read-only, and Windows does not delete such files with the test folder.
    foreach ($file in [System.IO.Directory]::GetFiles($script:Repo, '*', [System.IO.SearchOption]::AllDirectories)) {
        [System.IO.File]::SetAttributes($file, [System.IO.FileAttributes]::Normal)
    }
}

Describe 'check-release.ps1 in every run' {
    It 'is written in ASCII' {
        $file = Join-Path $script:Scripts 'check-release.ps1'
        [System.IO.File]::Exists($file) | Should -BeTrue
        @([System.IO.File]::ReadAllBytes($file) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }

    It 'refuses an unknown parameter' {
        $case = New-Case
        $result = Invoke-Check $case '-Publish' @{ GITHUB_REF = 'refs/heads/main'; GITHUB_SHA = $script:Head }
        $result.Code | Should -Be 1 -Because $result.Text
        Get-CallCount $case | Should -Be 0
    }

    It 'RA-1 ends with exit code 1 for the version "<Version>"' -ForEach @(
        @{ Version = '01.2.0' }
        @{ Version = '0.2' }
        @{ Version = '0.2.0-rc1' }
        @{ Version = '0.2.100000' }
    ) {
        $case = New-Case
        Write-Text (Join-Path $script:Repo 'VERSION') "$Version`n"
        $probe = Invoke-Check $case
        $probe.Code | Should -Be 1 -Because $probe.Text
        $draft = Invoke-Draft $case
        $draft.Code | Should -Be 1 -Because $draft.Text
        Get-CallCount $case | Should -Be 0
    }
}

Describe 'check-release.ps1 as a probe' {
    It 'RD ends with exit code 0 without a request, also off main and with unreleased changes' {
        $case = New-Case
        Set-ChangeList 'Unreleased', '0.2.0', '0.1.0'
        $result = Invoke-Check $case '' @{ GITHUB_REF = 'refs/heads/x'; GITHUB_SHA = ('0' * 40) }
        $result.Code | Should -Be 0 -Because $result.Text
        Get-CallCount $case | Should -Be 0
    }

    It 'RD does not ask for the version as the first section' {
        $case = New-Case
        Set-ChangeList '0.1.0'
        $result = Invoke-Check $case
        $result.Code | Should -Be 0 -Because $result.Text
    }

    It 'RD ends with exit code 1 for change lists that break a rule' {
        $case = New-Case
        Set-ChangeList '0.2.0', '0.1.0' -German '0.2.0'
        $result = Invoke-Check $case
        $result.Code | Should -Be 1 -Because $result.Text
        $result.Text | Should -Match '0\.1\.0'
        Get-CallCount $case | Should -Be 0
    }

    It 'RC-5 writes no release text without -DraftNotes' {
        $case = New-Case
        $before = @([System.IO.Directory]::GetFiles($case.Folder, '*', [System.IO.SearchOption]::AllDirectories)).Count
        $result = Invoke-Check $case
        $result.Code | Should -Be 0 -Because $result.Text
        @([System.IO.Directory]::GetFiles($case.Folder, '*', [System.IO.SearchOption]::AllDirectories)).Count | Should -Be $before
    }

    It 'RD appends the version to the file of GITHUB_OUTPUT' {
        $case = New-Case
        $output = Join-Path $case.Folder 'output'
        Write-Text $output "first=1`n"
        $result = Invoke-Check $case '' @{ GITHUB_OUTPUT = $output }
        $result.Code | Should -Be 0 -Because $result.Text
        $lines = [System.Text.Encoding]::ASCII.GetString([System.IO.File]::ReadAllBytes($output)).Split([string[]]@("`r`n", "`n"), [System.StringSplitOptions]::RemoveEmptyEntries)
        $lines -join '|' | Should -BeExactly 'first=1|version=0.2.0'
    }
}

Describe 'check-release.ps1 for a draft' {
    It 'RD-5 ends with exit code 0 after one query for the tag and one for each workflow' {
        $case = New-Case
        $result = Invoke-Draft $case
        $result.Code | Should -Be 0 -Because $result.Text
        Get-CallCount $case | Should -Be 3
        @(Get-RunRequest $case).Count | Should -Be 2
        @(Get-Request $case | ForEach-Object Command | Sort-Object -Unique) -join ', ' | Should -BeExactly 'api'
        @(Get-Request $case | ForEach-Object Method | Sort-Object -Unique) -join ', ' | Should -BeExactly 'GET'
    }

    It 'RD-3 asks for the refs that begin with the tag of the version' {
        $case = New-Case
        $result = Invoke-Draft $case
        $result.Code | Should -Be 0 -Because $result.Text
        $first = @(Get-Request $case)[0]
        $first.Path | Should -Match '\Arepos/brummilab/sweepr/git/matching-refs/tags/v0\.2\.0\z'
    }

    It 'RD-4 asks for the runs of <Workflow> for a push of this commit to main' -ForEach @(
        @{ Workflow = 'check.yml' }
        @{ Workflow = 'test.yml' }
    ) {
        $case = New-Case
        $result = Invoke-Draft $case
        $result.Code | Should -Be 0 -Because $result.Text
        $request = @(Get-RunRequest $case | Where-Object { $_.Path -like "*/$Workflow/runs" })
        $request.Count | Should -Be 1
        $request[0].Path | Should -Match "\Arepos/brummilab/sweepr/actions/workflows/$([regex]::Escape($Workflow))/runs\z"
        $request[0].Query | Should -BeExactly "branch=main&event=push&head_sha=$($script:Head)&per_page=100"
    }

    It 'RC-5 writes the release text in UTF-8 without a byte order mark, with LF, the section first' {
        $case = New-Case
        $result = Invoke-Draft $case
        $result.Code | Should -Be 0 -Because $result.Text
        $bytes = [System.IO.File]::ReadAllBytes($case.Notes)
        $bytes[0] | Should -Not -Be 0xEF
        $bytes -contains [byte]13 | Should -BeFalse
        $text = [System.Text.UTF8Encoding]::new($false, $true).GetString($bytes)
        $text.StartsWith($script:Section, [System.StringComparison]::Ordinal) | Should -BeTrue -Because $text
        $text | Should -Match ([regex]::Escape('https://github.com/brummilab/sweepr/blob/v0.2.0/CHANGELOG.de.md'))
        $text | Should -Match 'sw update'
        $text | Should -Match 'SHA256SUMS\.txt'
    }

    It 'RD appends the version to the file of GITHUB_OUTPUT' {
        $case = New-Case
        $output = Join-Path $case.Folder 'output'
        Write-Text $output "first=1`n"
        $result = Invoke-Draft $case @{ GITHUB_OUTPUT = $output }
        $result.Code | Should -Be 0 -Because $result.Text
        $lines = [System.Text.Encoding]::ASCII.GetString([System.IO.File]::ReadAllBytes($output)).Split([string[]]@("`r`n", "`n"), [System.StringSplitOptions]::RemoveEmptyEntries)
        $lines -join '|' | Should -BeExactly 'first=1|version=0.2.0'
    }

    It 'RD-1 stops before any request when GITHUB_REF is <Label>' -ForEach @(
        @{ Label = 'another branch'; Value = 'refs/heads/x' }
        @{ Label = 'a tag named main'; Value = 'refs/tags/main' }
        @{ Label = 'empty'; Value = '' }
        @{ Label = 'not set'; Value = $null }
        @{ Label = 'written with a capital'; Value = 'refs/heads/Main' }
        @{ Label = 'a branch that begins with main'; Value = 'refs/heads/main-2' }
    ) {
        $case = New-Case
        $result = Invoke-Draft $case @{ GITHUB_REF = $Value }
        $result.Code | Should -Be 1 -Because $result.Text
        Get-CallCount $case | Should -Be 0
        [System.IO.File]::Exists($case.Notes) | Should -BeFalse
    }

    It 'RD-1 stops before any request when GITHUB_SHA is <Label>' -ForEach @(
        @{ Label = 'not set'; Kind = 'unset' }
        @{ Label = 'another commit than HEAD'; Kind = 'parent' }
    ) {
        $case = New-Case
        $value = $null
        if ($Kind -eq 'parent') { $value = $script:Parent }
        $result = Invoke-Draft $case @{ GITHUB_SHA = $value }
        $result.Code | Should -Be 1 -Because $result.Text
        Get-CallCount $case | Should -Be 0
        [System.IO.File]::Exists($case.Notes) | Should -BeFalse
    }

    It 'RD-1 stops before any request when git fails' {
        $case = New-Case
        $bare = Join-Path $case.Folder 'no repository'
        Copy-Sources $bare
        Write-Text (Join-Path $bare 'VERSION') "0.2.0`n"
        foreach ($list in 'CHANGELOG.md', 'CHANGELOG.de.md') {
            Write-Text (Join-Path $bare $list) ([System.IO.File]::ReadAllText((Join-Path $script:Repo $list)))
        }
        $result = Invoke-Draft $case -Root $bare
        $result.Code | Should -Be 1 -Because $result.Text
        Get-CallCount $case | Should -Be 0
    }

    It 'RD-2 stops before any request for <Label>' -ForEach @(
        @{ Label = 'unreleased changes'; English = @('Unreleased', '0.2.0', '0.1.0'); German = @('Unreleased', '0.2.0', '0.1.0') }
        @{ Label = 'another version as the first section'; English = @('0.1.0'); German = @('0.1.0') }
        @{ Label = 'a section that one language lacks'; English = @('0.2.0', '0.1.0'); German = @('0.2.0') }
    ) {
        $case = New-Case
        Set-ChangeList $English -German $German
        $result = Invoke-Draft $case
        $result.Code | Should -Be 1 -Because $result.Text
        Get-CallCount $case | Should -Be 0
        [System.IO.File]::Exists($case.Notes) | Should -BeFalse
    }

    It 'RD-3 takes the tag as free when only <Ref> begins like it' -ForEach @(
        @{ Ref = 'refs/tags/v0.2.00' }
        @{ Ref = 'refs/tags/v0.2.0-old' }
    ) {
        $case = New-Case
        Set-Answer $case 'tag' "[{`"ref`":`"$Ref`"}]"
        $result = Invoke-Draft $case
        $result.Code | Should -Be 0 -Because $result.Text
    }

    It 'RD-3 stops and names the tag when it exists, <Label>' -ForEach @(
        @{ Label = 'alone'; Answer = '[{"ref":"refs/tags/v0.2.0"}]' }
        @{ Label = 'after another one'; Answer = '[{"ref":"refs/tags/v0.2.00"},{"ref":"refs/tags/v0.2.0"}]' }
    ) {
        $case = New-Case
        Set-Answer $case 'tag' $Answer
        $result = Invoke-Draft $case
        $result.Code | Should -Be 1 -Because $result.Text
        $result.All | Should -Match 'v0\.2\.0'
        $result.All | Should -Match '(?i)version'
        @(Get-RunRequest $case).Count | Should -Be 0
        [System.IO.File]::Exists($case.Notes) | Should -BeFalse
    }

    It 'RD-3 never takes the tag as free when <Label>' -ForEach @(
        @{ Label = 'gh fails with a message'; Answer = '{"message":"Not Found"}'; Code = 1 }
        @{ Label = 'gh fails although it prints an empty list'; Answer = '[]'; Code = 1 }
        @{ Label = 'the answer is empty'; Answer = ''; Code = 0 }
        @{ Label = 'the answer is no list'; Answer = '{"message":"x"}'; Code = 0 }
        @{ Label = 'the answer is no JSON'; Answer = 'busy'; Code = 0 }
    ) {
        $case = New-Case
        Set-Answer $case 'tag' $Answer $Code
        $result = Invoke-Draft $case
        $result.Code | Should -Be 1 -Because $result.Text
        Get-CallCount $case | Should -BeGreaterThan 0
        @(Get-RunRequest $case).Count | Should -Be 0
        [System.IO.File]::Exists($case.Notes) | Should -BeFalse
    }

    It 'RD-5 stops and names <Workflow> when its run is <State>' -ForEach $script:Stops {
        $case = New-Case
        $answer = $Text
        if ($null -eq $answer) { $answer = Get-RunAnswer $Workflow $Status $Conclusion }
        Set-Answer $case $Workflow $answer $Code
        $result = Invoke-Draft $case
        $result.Code | Should -Be 1 -Because $result.Text
        $result.All | Should -MatchExactly $script:Names[$Workflow]
        if ($null -ne $Status) { $result.All | Should -Match ([regex]::Escape($script:Addresses[$Workflow])) }
        @(Get-RunRequest $case).Count | Should -Be 2
        [System.IO.File]::Exists($case.Notes) | Should -BeFalse
    }

    It 'S-1 stops when gh fails although it prints a green run' {
        $case = New-Case
        Set-Answer $case 'test.yml' (Get-RunAnswer 'test.yml') 1
        $result = Invoke-Draft $case
        $result.Code | Should -Be 1 -Because $result.Text
        [System.IO.File]::Exists($case.Notes) | Should -BeFalse
    }

    It 'RD-5 names both workflows when Check is red and Validation still runs' {
        $case = New-Case
        Set-Answer $case 'check.yml' (Get-RunAnswer 'check.yml' 'completed' 'failure')
        Set-Answer $case 'test.yml' (Get-RunAnswer 'test.yml' 'queued' $null)
        $result = Invoke-Draft $case
        $result.Code | Should -Be 1 -Because $result.Text
        foreach ($workflow in 'check.yml', 'test.yml') {
            $result.All | Should -MatchExactly $script:Names[$workflow]
            $result.All | Should -Match ([regex]::Escape($script:Addresses[$workflow]))
        }
    }
}
