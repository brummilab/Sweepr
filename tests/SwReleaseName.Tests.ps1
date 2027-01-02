# Sweepr - test that no file of the product names releases by the old form, a capital V or a small one
# with -windows after the version. A release is named v<X.Y.Z> (rule RA-3).
#
# Reads the files that Git tracks. Not checked: the tests, the workflows, RELEASE.md and the scripts folder.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    # V<...> or V and a digit, then -windows within the same word. A slash ends the word, so that
    # download/v1.2.3/status-windows-x64.exe does not count.
    $script:OldName = '[Vv](?:<[^>\r\n]*>|[0-9])[^\s''"`/\\]*-windows'
}

Describe 'the name of a release in tracked files' {
    It 'RA-3 finds the old name "<Text>"' -ForEach @(
        @{ Text = 'releases/download/V1.2.3-windows/x' }
        @{ Text = 'releases/tag/V<version>-windows' }
        @{ Text = 'the tags V<X>.<Y>.<Z>-windows and then' }
        @{ Text = 'v<version>-windows' }
        @{ Text = 'V<neue Version>-windows' }
        @{ Text = 'V0.2.0-beta.1-windows' }
    ) {
        $Text | Should -Match $script:OldName
    }

    It 'RA-3 lets "<Text>" pass' -ForEach @(
        @{ Text = 'releases/download/v1.2.3/status-windows-x64.exe' }
        @{ Text = 'releases/download/v<version>/analyze-windows-x64.exe' }
        @{ Text = 'the tag v<version>' }
        @{ Text = 'Get-WindowsOptionalFeature' }
        @{ Text = 'sweepr-windows.zip' }
    ) {
        $Text | Should -Not -Match $script:OldName
    }

    It 'RA-3 has no tracked file with the old name' -Skip:(-not (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) '.git'))) {
        $listed = @(& git -C $script:RepoRoot -c core.quotepath=false ls-files)
        $LASTEXITCODE | Should -Be 0
        $names = @($listed | Where-Object { $_ -cnotmatch '^(tests/|\.github/|scripts/|RELEASE\.md$)' })
        $names | Should -Contain 'lib/setup/release.ps1'
        $found = foreach ($name in $names) {
            $path = [System.IO.Path]::Combine($script:RepoRoot, $name)
            if (-not [System.IO.File]::Exists($path)) { continue }
            $number = 0
            foreach ($line in [System.IO.File]::ReadAllLines($path)) {
                $number++
                if ($line -match $script:OldName) { "${name}:${number}: $($Matches[0])" }
            }
        }
        @($found) -join "`n" | Should -BeExactly ''
    }
}
