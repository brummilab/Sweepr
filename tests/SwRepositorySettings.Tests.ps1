# Sweepr - tests for the repository settings a clone depends on: the starters that install.ps1 writes
# into a clone stay out of Git, and the scripts come out of Git with the line endings they are run with.
#
# Git itself is asked (check-ignore, check-attr, ls-files), so the tests hold however the settings are
# written. The user's own ignore and attribute files are switched off for the questions.

BeforeDiscovery {
    $script:Starters = @('sw.cmd', 'sweepr.cmd')
    $script:NamedScripts = @('quick-install.ps1', 'lib/setup/release.ps1', 'install.ps1', 'sweepr.ps1')
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:NoSettings = Join-Path $TestDrive 'no-settings'
    [System.IO.File]::WriteAllText($script:NoSettings, '')

    function script:Invoke-Git([string[]]$Arguments) {
        $all = @('-C', $script:RepoRoot, '-c', "core.excludesFile=$($script:NoSettings)", '-c', "core.attributesFile=$($script:NoSettings)") + $Arguments
        $lines = @(& git @all)
        return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Lines = @($lines | ForEach-Object { [string]$_ }) }
    }
    # The value of one attribute for each path, as "path: attribute: value".
    function script:Get-AttributeLines([string]$Attribute, [string[]]$Paths) {
        return (Invoke-Git (@('check-attr', $Attribute, '--') + $Paths)).Lines
    }
}

Describe 'Repository settings' {
    It 'LC-4 keeps the starter <_> of a clone out of Git' -ForEach $script:Starters {
        (Invoke-Git @('ls-files', '--', $_)).Lines.Count | Should -Be 0
        $answer = Invoke-Git @('check-ignore', '--verbose', '--', $_)
        $answer.ExitCode | Should -Be 0
        $answer.Lines[0] | Should -Match '^\.gitignore:\d+:[^!]'
    }

    It 'LC-4 does not ignore <_>' -ForEach @('sweepr.ps1', 'install.ps1', 'scripts/example.cmd') {
        (Invoke-Git @('check-ignore', '--quiet', '--no-index', '--', $_)).ExitCode | Should -Be 1
    }

    It 'gives <_> LF line endings' -ForEach $script:NamedScripts {
        [System.IO.File]::Exists((Join-Path $script:RepoRoot $_)) | Should -BeTrue
        Get-AttributeLines 'eol' @($_) | Should -BeExactly ($_ + ': eol: lf')
        Get-AttributeLines 'text' @($_) | Should -Not -BeExactly ($_ + ': text: unset')
    }

    It 'gives every PowerShell file LF line endings' {
        # Filtered here: PowerShell on Linux expands a wildcard argument itself.
        $files = [string[]]@((Invoke-Git @('ls-files')).Lines | Where-Object { $_ -match '\.(ps1|psm1|psd1)$' })
        $files.Count | Should -BeGreaterThan 50
        @(Get-AttributeLines 'eol' $files | Where-Object { $_ -notlike '*: eol: lf' }) | Should -Be @()
        @(Get-AttributeLines 'text' $files | Where-Object { $_ -like '*: text: unset' }) | Should -Be @()
    }

    It 'holds every PowerShell file with LF line endings in the index' {
        $lines = @((Invoke-Git @('ls-files', '--eol')).Lines | Where-Object { $_ -match '\.(ps1|psm1|psd1)$' })
        $lines.Count | Should -BeGreaterThan 50
        @($lines | Where-Object { $_ -notmatch '^i/(lf|none)\s' }) | Should -Be @()
    }

    It 'gives the batch file <_> CRLF line endings' -ForEach @('sw.cmd', 'sweepr.cmd', 'scripts/example.cmd') {
        Get-AttributeLines 'eol' @($_) | Should -BeExactly ($_ + ': eol: crlf')
        Get-AttributeLines 'text' @($_) | Should -Not -BeExactly ($_ + ': text: unset')
    }
}
