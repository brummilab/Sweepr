# Sweepr - Gate, PowerShell part: parse every script, lint test structure, run Pester.
# Called by scripts/gate.sh. Both scopes run the complete ./tests suite.
#   -Scope all       (Windows) every test must pass.
#   -Scope portable  (Linux/macOS) the failures must be a subset of
#                    tests/linux-known-failures.txt (tests that need real Windows:
#                    registry, powershell.exe, Appx, junctions). A failure that is not
#                    listed turns the gate red; a listed test that now passes is
#                    reported so the list can shrink.
#   -Part <i>/<n>    every n-th test file from the i-th on, in the order of scripts/test.ps1. The checks of
#                    the files themselves run in share 1 only, over all files.

#Requires -Version 5.1
param(
    [ValidateSet('all', 'portable')]
    [string]$Scope = 'portable',
    [ValidatePattern('\A[1-9]/[1-9]\z')]
    [string]$Part = '1/1'
)

$ErrorActionPreference = 'Stop'

$share, $shares = [int[]]$Part.Split('/')
$all = [string[]]@(Get-ChildItem -Path ./tests -Recurse -File -Force | Where-Object { $_.Name -match '\.Tests\.ps1\z' } | ForEach-Object { $_.FullName })
[System.Array]::Sort($all, [System.StringComparer]::Ordinal)
$testFiles = [string[]]@(for ($i = $share - 1; $i -lt $all.Count; $i += $shares) { $all[$i] })
if ($testFiles.Count -eq 0) { Write-Host "There is no test file for part $Part."; exit 1 }

if ($share -eq 1) {
    $parseErrors = 0
    foreach ($file in Get-ChildItem -Path . -Recurse -Filter *.ps1 -File | Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' }) {
        $tokens = $null; $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
        foreach ($e in @($errors)) {
            Write-Host "$($file.FullName):$($e.Extent.StartLineNumber): $($e.Message)"
            $parseErrors++
        }
    }
    if ($parseErrors -gt 0) { Write-Host "PowerShell parse errors: $parseErrors"; exit 1 }

    # Pester 5 runs only one BeforeAll/BeforeEach/AfterAll/AfterEach per block; a second
    # one is silently ignored. Flag any Describe/Context that directly holds more than one.
    $setupNames = @('BeforeAll', 'BeforeEach', 'AfterAll', 'AfterEach')
    $blockNames = @('Describe', 'Context')
    $dupes = 0
    foreach ($file in Get-ChildItem -Path ./tests -Filter *.Tests.ps1 -File) {
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
        $blocks = $ast.FindAll({
                param($n)
                $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -in $blockNames
            }, $true)
        foreach ($block in $blocks) {
            $body = $block.CommandElements |
                Where-Object { $_ -is [System.Management.Automation.Language.ScriptBlockExpressionAst] } |
                Select-Object -Last 1
            if (-not $body) { continue }
            $direct = @()
            foreach ($st in $body.ScriptBlock.EndBlock.Statements) {
                if ($st -is [System.Management.Automation.Language.PipelineAst] -and
                    $st.PipelineElements.Count -eq 1 -and
                    $st.PipelineElements[0] -is [System.Management.Automation.Language.CommandAst] -and
                    $st.PipelineElements[0].GetCommandName() -in $setupNames) {
                    $direct += $st.PipelineElements[0]
                }
            }
            foreach ($grp in @($direct | Group-Object { $_.GetCommandName() } | Where-Object { $_.Count -gt 1 })) {
                Write-Host "$($file.FullName):$($grp.Group[1].Extent.StartLineNumber): $($grp.Count) x $($grp.Name) directly in one $($block.GetCommandName()) block (Pester runs only one)"
                $dupes++
            }
        }
    }
    if ($dupes -gt 0) { Write-Host "Duplicate setup blocks: $dupes"; exit 1 }
}

# Pin the Pester version exactly like the "Install Pester" step of .github/workflows/test.yml:
# use 6.2.0; if it is not installed, try to install it; only if that fails fall back to 5.7.1.
# SWEEPR_GATE_PESTER=5.7.1 (or 6.2.0) forces one version, e.g. to check the gate with both.
$preferred = '6.2.0'
$fallback = '5.7.1'
function Test-PesterInstalled([string]$Version) {
    [bool](Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version.ToString() -eq $Version })
}
$pesterVersion = $null
if ($env:SWEEPR_GATE_PESTER) {
    if ($env:SWEEPR_GATE_PESTER -notin @($preferred, $fallback)) { Write-Host "SWEEPR_GATE_PESTER must be $preferred or $fallback."; exit 1 }
    if (-not (Test-PesterInstalled $env:SWEEPR_GATE_PESTER)) {
        Install-Module -Name Pester -RequiredVersion $env:SWEEPR_GATE_PESTER -Force -SkipPublisherCheck -Scope CurrentUser
    }
    $pesterVersion = $env:SWEEPR_GATE_PESTER
}
elseif (Test-PesterInstalled $preferred) { $pesterVersion = $preferred }
else {
    try {
        Install-Module -Name Pester -RequiredVersion $preferred -Force -SkipPublisherCheck -Scope CurrentUser -ErrorAction Stop
        $pesterVersion = $preferred
    }
    catch {
        Write-Host "Pester $preferred is unavailable; falling back to $fallback."
        if (-not (Test-PesterInstalled $fallback)) {
            Install-Module -Name Pester -RequiredVersion $fallback -Force -SkipPublisherCheck -Scope CurrentUser
        }
        $pesterVersion = $fallback
    }
}
Import-Module Pester -RequiredVersion $pesterVersion
Write-Host "Pester $pesterVersion"

# Linux sets no TEMP, which a number of tests take as the folder for their files.
if (-not $env:TEMP) { $env:TEMP = [System.IO.Path]::GetTempPath() }

$config = New-PesterConfiguration
$config.Run.Path = $testFiles
$config.Run.PassThru = $true
# ~300 expected failures would drown the log; the portable scope prints its own summary.
$config.Output.Verbosity = if ($Scope -eq 'all') { 'Normal' } else { 'None' }
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$result = Invoke-Pester -Configuration $config
Write-Host ("Pester: {0} passed, {1} failed, {2} skipped in {3:N0}s" -f $result.PassedCount, $result.FailedCount, $result.SkippedCount, $sw.Elapsed.TotalSeconds)

if ($Scope -eq 'all') {
    if ($result.FailedCount -gt 0 -or $result.Result -ne 'Passed') { exit 1 }
    exit 0
}

# portable: compare against the known Windows-only failures.
if ($result.PassedCount -eq 0) { Write-Host 'Pester ran no passing tests.'; exit 1 }
$knownPath = './tests/linux-known-failures.txt'
# Pester 6 renders a boolean -ForEach value as '$true', Pester 5 as 'True'; compare without the '$'.
function ConvertTo-TestKey([string]$Path) { $Path.Trim() -replace '\$(?=(true|false)\b)', '' }
$known = @(Get-Content -LiteralPath $knownPath | Where-Object { $_.Trim() -and -not $_.StartsWith('#') } | ForEach-Object { ConvertTo-TestKey $_ })
# A test that fails in BeforeEach/BeforeAll never gets its name expanded, so several -TestCases/-ForEach
# cases would share one key like "...when <State>". Expand the placeholders from the case data ourselves,
# so every case gets its own key (<_> is the value of a scalar -ForEach item).
function Get-FailedTestKey($Test) {
    $path = [string]$Test.ExpandedPath
    if ($path -notmatch '<[^<>]+>') { return ConvertTo-TestKey $path }
    $data = $Test.Data
    if ($data -is [System.Collections.IDictionary]) {
        foreach ($k in @($data.Keys)) { $path = $path.Replace("<$k>", [string]$data[$k]) }
    }
    elseif ($null -ne $data) {
        $path = $path.Replace('<_>', [string]$data)
    }
    ConvertTo-TestKey $path
}
$failed = @($result.Failed | ForEach-Object { Get-FailedTestKey $_ } | Sort-Object -Unique)
$unexpanded = @($failed | Where-Object { $_ -match '<[^<>]+>' })
if ($unexpanded.Count -gt 0) {
    Write-Host "Failed test(s) with unresolved name placeholders (cannot be listed uniquely): $($unexpanded.Count)"
    $unexpanded | ForEach-Object { Write-Host "  $_" }
    exit 1
}
$loadErrors = @($result.Containers | Where-Object { $_.Result -eq 'Failed' -and @($_.Blocks).Count -eq 0 })
$new = @($failed | Where-Object { $_ -notin $known })
$fixed = @($known | Where-Object { $_ -notin $failed })
# In a share most listed tests have not run.
if ($shares -eq 1 -and $fixed.Count -gt 0) {
    Write-Host "Note: $($fixed.Count) listed test(s) now pass; remove them from ${knownPath}:"
    $fixed | ForEach-Object { Write-Host "  $_" }
}
if ($loadErrors.Count -gt 0) {
    Write-Host "Test files failed to load: $(($loadErrors | ForEach-Object { $_.Item }) -join ', ')"
    exit 1
}
# An error around the tests, such as one in AfterAll, belongs to no test and so to no entry of the list.
if ($result.FailedBlocksCount -gt 0 -or $result.FailedContainersCount -gt 0) {
    Write-Host 'Failed outside of a single test:'
    @($result.FailedBlocks) + @($result.FailedContainers) | Where-Object { $_ } | ForEach-Object { Write-Host "  $_ $($_.ErrorRecord)" }
    exit 1
}
if ($new.Count -gt 0) {
    Write-Host "NEW failures not in ${knownPath}: $($new.Count)"
    $new | ForEach-Object { Write-Host "  $_" }
    exit 1
}
Write-Host "Pester gate: $($failed.Count) known Windows-only failure(s), no new ones."
