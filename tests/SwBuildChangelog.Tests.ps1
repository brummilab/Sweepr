# Sweepr - tests for the two change lists: their form, the section of a version and the text of a release. Also
# checks the change lists of this repository.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'scripts', 'release-functions.ps1'))

    $script:Unreleased = 'Unver' + [char]0x00F6 + 'ffentlicht'
    $script:English = '(?i)English|CHANGELOG\.md|\bEN\b'
    $script:German = '(?i)German|Deutsch|CHANGELOG\.de\.md|\bDE\b'

    # A change list with one entry under each heading.
    function script:New-List([string[]]$Headings, [switch]$German) {
        $text = "# Changelog`n`nWhat changes for users.`n"
        foreach ($heading in $Headings) {
            if ($German -and $heading -ceq 'Unreleased') { $heading = $script:Unreleased }
            $text += "`n## $heading`n- Something changed.`n"
        }
        return $text
    }
    function script:Get-ListProblem([string[]]$Headings, [string]$Version) {
        $extra = @{}
        if ($Version) { $extra.Version = $Version }
        return Get-SwBuildChangelogProblem -English (New-List $Headings) -German (New-List $Headings -German) @extra
    }
}

Describe 'Get-SwBuildChangelogProblem' {
    It 'RC-2 accepts <Label>' -ForEach @(
        @{ Label = 'only the unreleased section'; Headings = @('Unreleased') }
        @{ Label = 'one version'; Headings = @('0.2.0 - 2027-01-15') }
        @{ Label = 'unreleased changes above versions'; Headings = @('Unreleased', '0.2.0 - 2027-01-15', '0.1.0 - 2026-12-01') }
        @{ Label = 'versions that descend as numbers, not as text'; Headings = @('1.0.0 - 2028-02-29', '0.10.0 - 2027-03-01', '0.9.0 - 2027-01-15') }
    ) {
        Get-ListProblem $Headings | Should -BeNullOrEmpty
    }

    It 'RC-2 accepts subheadings and CRLF line ends' {
        $english = "# Changelog`n`n## 0.2.0 - 2027-01-15`n### Added`n- A thing.`n`n### Fixed`n- Another one.`n"
        $german = $english.Replace('A thing', 'Etwas').Replace('Another one', 'Noch etwas')
        Get-SwBuildChangelogProblem -English $english -German $german | Should -BeNullOrEmpty
        Get-SwBuildChangelogProblem -English $english.Replace("`n", "`r`n") -German $german.Replace("`n", "`r`n") | Should -BeNullOrEmpty
    }

    It 'RC-2 refuses <Label> and names the section' -ForEach @(
        @{ Label = 'another second level heading'; Headings = @('Notes'); Named = 'Notes' }
        @{ Label = 'a version without a date'; Headings = @('0.2.0'); Named = '0\.2\.0' }
        @{ Label = 'a version of two numbers'; Headings = @('0.2 - 2027-01-15'); Named = '0\.2' }
        @{ Label = 'a leading zero'; Headings = @('01.0.0 - 2027-01-15'); Named = '01\.0\.0' }
        @{ Label = 'a prerelease'; Headings = @('0.2.0-beta.1 - 2027-01-15'); Named = '0\.2\.0' }
        @{ Label = 'a tag name'; Headings = @('v0.2.0 - 2027-01-15'); Named = '0\.2\.0' }
        @{ Label = 'text after the date'; Headings = @('0.2.0 - 2027-01-15 final'); Named = '0\.2\.0' }
        @{ Label = 'month 13'; Headings = @('0.2.0 - 2027-13-01'); Named = '0\.2\.0|2027-13-01' }
        @{ Label = 'the 30th of February'; Headings = @('0.2.0 - 2027-02-30'); Named = '0\.2\.0|2027-02-30' }
        @{ Label = 'a date in another order'; Headings = @('0.2.0 - 15.01.2027'); Named = '0\.2\.0|15\.01\.2027' }
        @{ Label = 'a date without leading zeros'; Headings = @('0.2.0 - 2027-1-5'); Named = '0\.2\.0|2027-1-5' }
        @{ Label = 'the unreleased section below a version'; Headings = @('0.2.0 - 2027-01-15', 'Unreleased'); Named = 'Unreleased|Unver' }
        @{ Label = 'two unreleased sections'; Headings = @('Unreleased', 'Unreleased'); Named = 'Unreleased|Unver' }
        @{ Label = 'a smaller version above a larger one'; Headings = @('0.2.0 - 2027-01-15', '0.10.0 - 2027-01-15'); Named = '0\.10\.0|0\.2\.0' }
        @{ Label = 'the same version twice'; Headings = @('0.2.0 - 2027-01-15', '0.2.0 - 2027-01-15'); Named = '0\.2\.0' }
    ) {
        $problem = Get-ListProblem $Headings
        $problem | Should -Not -BeNullOrEmpty
        $problem | Should -Match $Named
    }

    It 'RC-2 refuses a heading with <Label>' -ForEach @(
        @{ Label = 'a dash that is not a hyphen'; Heading = '0.2.0 ' + [char]0x2013 + ' 2027-01-15' }
        @{ Label = 'an invisible character'; Heading = 'Unre' + [char]0x00AD + 'leased' }
    ) {
        Get-SwBuildChangelogProblem -English (New-List @($Heading)) -German (New-List @($Heading) -German) | Should -Not -BeNullOrEmpty
    }

    It 'RC-2 refuses a section with <Label>' -ForEach @(
        @{ Label = 'nothing in it'; Body = '' }
        @{ Label = 'only a subheading'; Body = "### Added`n" }
        @{ Label = 'only a sentence'; Body = "Some changes.`n" }
        @{ Label = 'a dash without a space'; Body = "-Something changed.`n" }
    ) {
        $text = "# Changelog`n`n## 0.2.0 - 2027-01-15`n$Body`n## 0.1.0 - 2026-12-01`n- Start.`n"
        $problem = Get-SwBuildChangelogProblem -English $text -German $text
        $problem | Should -Not -BeNullOrEmpty
        $problem | Should -Match '0\.2\.0'
    }

    It 'RC-2 names <Language> and the section for a fault in one file' -ForEach @(
        @{ Language = 'English' }
        @{ Language = 'German' }
    ) {
        $good = New-List @('0.2.0 - 2027-01-15')
        $bad = $good.Replace('- Something changed.', 'Something changed.')
        if ($Language -eq 'English') {
            $problem = Get-SwBuildChangelogProblem -English $bad -German $good
            $problem | Should -Match $script:English
        }
        else {
            $problem = Get-SwBuildChangelogProblem -English $good -German $bad
            $problem | Should -Match $script:German
        }
        $problem | Should -Match '0\.2\.0'
    }

    It 'RC-2 takes the word for unreleased changes only in its own language' {
        $english = New-List @('Unreleased')
        $german = New-List @('Unreleased') -German
        $problem = Get-SwBuildChangelogProblem -English $english -German $english
        $problem | Should -Match $script:German
        $problem = Get-SwBuildChangelogProblem -English $german -German $german
        $problem | Should -Match $script:English
    }

    It 'RC-2 refuses two files where <Label>' -ForEach @(
        @{ Label = 'the German one lacks the newest version'; Left = @('0.3.0 - 2027-02-01', '0.2.0 - 2027-01-15'); Right = @('0.2.0 - 2027-01-15'); Named = '0\.3\.0' }
        @{ Label = 'the English one lacks the newest version'; Left = @('0.2.0 - 2027-01-15'); Right = @('0.3.0 - 2027-02-01', '0.2.0 - 2027-01-15'); Named = '0\.3\.0' }
        @{ Label = 'the German one lacks the oldest version'; Left = @('0.2.0 - 2027-01-15', '0.1.0 - 2026-12-01'); Right = @('0.2.0 - 2027-01-15'); Named = '0\.1\.0' }
        @{ Label = 'the dates differ'; Left = @('0.2.0 - 2027-01-15'); Right = @('0.2.0 - 2027-01-16'); Named = '0\.2\.0' }
        @{ Label = 'only the English one has unreleased changes'; Left = @('Unreleased', '0.2.0 - 2027-01-15'); Right = @('0.2.0 - 2027-01-15'); Named = 'Unreleased|Unver' }
        @{ Label = 'only the German one has unreleased changes'; Left = @('0.2.0 - 2027-01-15'); Right = @('Unreleased', '0.2.0 - 2027-01-15'); Named = 'Unreleased|Unver' }
    ) {
        $problem = Get-SwBuildChangelogProblem -English (New-List $Left) -German (New-List $Right -German)
        $problem | Should -Not -BeNullOrEmpty
        $problem | Should -Match $Named
    }

    It 'RC-3 accepts the version of the release as the first section' {
        Get-ListProblem @('0.2.0 - 2027-01-15', '0.1.0 - 2026-12-01') '0.2.0' | Should -BeNullOrEmpty
    }

    It 'RC-3 refuses a release of 0.2.0 when the first section is <First>' -ForEach @(
        @{ First = 'Unreleased'; Headings = @('Unreleased', '0.2.0 - 2027-01-15') }
        @{ First = '0.1.0'; Headings = @('0.1.0 - 2026-12-01') }
        @{ First = '10.2.0'; Headings = @('10.2.0 - 2027-01-15', '0.2.0 - 2027-01-15') }
    ) {
        Get-ListProblem $Headings '0.2.0' | Should -Not -BeNullOrEmpty
    }
}

Describe 'Get-SwBuildChangelogSection' {
    BeforeAll {
        $script:Text = "# Changelog`n`n## Unreleased`n- Next.`n`n## 0.2.0 - 2027-01-15`n`n### Added`n- A thing after 0.1.5.`n`n- A second one.`n`n`n## 0.1.0 - 2026-12-01`n- Start.`n"
    }

    It 'RC-4 returns the lines of the version without blank lines at its ends' {
        $section = Get-SwBuildChangelogSection -Text $script:Text -Version '0.2.0'
        @($section) -join "`n" | Should -BeExactly "### Added`n- A thing after 0.1.5.`n`n- A second one."
    }

    It 'RC-4 returns the last section up to the end of the file' {
        @(Get-SwBuildChangelogSection -Text $script:Text -Version '0.1.0') -join "`n" | Should -BeExactly '- Start.'
    }

    It 'RC-4 reads CRLF line ends like LF' {
        $section = Get-SwBuildChangelogSection -Text $script:Text.Replace("`n", "`r`n") -Version '0.2.0'
        (@($section) -join "`n").Replace("`r`n", "`n") | Should -BeExactly "### Added`n- A thing after 0.1.5.`n`n- A second one."
    }

    It 'RC-4 returns nothing for <Version>, which has no section of its own' -ForEach @(
        @{ Version = '0.2.0' }
        @{ Version = '0.2.1' }
        @{ Version = '0.1.5' }
    ) {
        $text = "# Changelog`n`n## 10.2.0 - 2027-01-15`n- Replaces 0.1.5.`n`n## 0.2.10 - 2027-01-01`n- Older.`n"
        $null -eq (Get-SwBuildChangelogSection -Text $text -Version $Version) | Should -BeTrue
    }
}

Describe 'Get-SwBuildNotes' {
    BeforeAll {
        $script:Section = "### Added`n- " + [char]0x00C4 + " new thing.`n`n- A second one."
        $script:Notes = @(Get-SwBuildNotes -Section $script:Section -Version '0.2.0') -join "`n"
    }

    It 'RC-5 starts with the section unchanged' {
        $script:Notes.StartsWith($script:Section, [System.StringComparison]::Ordinal) | Should -BeTrue -Because $script:Notes
    }

    It 'RC-5 says after it, in this order: German list, one-liner, sw update, checksums, no signature' {
        $rest = $script:Notes.Substring($script:Section.Length)
        $patterns = @(
            [regex]::Escape('https://github.com/brummilab/sweepr/blob/v0.2.0/CHANGELOG.de.md')
            [regex]::Escape('irm https://raw.githubusercontent.com/brummilab/sweepr/main/quick-install.ps1 | iex')
            'sw update'
            'SHA256SUMS\.txt'
            '\b(not (digitally |code[- ])?signed|unsigned)\b'
        )
        $last = -1
        foreach ($pattern in $patterns) {
            $found = [regex]::Match($rest, $pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
            $found.Success | Should -BeTrue -Because "$pattern is said in: $rest"
            $found.Index | Should -BeGreaterThan $last -Because "$pattern follows what came before"
            $last = $found.Index
        }
    }
}

Describe 'the change lists of this repository' {
    BeforeAll {
        function script:Read-List([string]$Name) {
            $bytes = [System.IO.File]::ReadAllBytes((Join-Path $script:RepoRoot $Name))
            # Throws for bytes that are not UTF-8.
            return [System.Text.UTF8Encoding]::new($false, $true).GetString($bytes)
        }
    }

    It 'RC-1 writes <Name> in UTF-8 without a byte order mark, with LF and a title' -ForEach @(
        @{ Name = 'CHANGELOG.md' }
        @{ Name = 'CHANGELOG.de.md' }
    ) {
        $text = Read-List $Name
        $text.Length | Should -BeGreaterThan 0
        [int]$text[0] | Should -Be ([int][char]'#')
        $text.StartsWith('# ', [System.StringComparison]::Ordinal) | Should -BeTrue
        $text.IndexOf([char]13) | Should -Be -1
    }

    It 'RC-2 has valid change lists with the same sections in both languages' {
        $problem = Get-SwBuildChangelogProblem -English (Read-List 'CHANGELOG.md') -German (Read-List 'CHANGELOG.de.md')
        $problem | Should -BeNullOrEmpty
    }
}
