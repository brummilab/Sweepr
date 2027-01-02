# Sweepr - tests for the choice of the release and of its checksum in lib\setup\release.ps1:
# Select-SwRelease and Get-SwReleaseChecksum. Both work on text; nothing is read or downloaded.
#
# Rule numbers in the test names (LE-, S-) number the rules and the safety invariants of the release
# download.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'release.ps1'))

    # One release as the API gives it. Assets: name -> state.
    function script:New-Entry {
        param([string]$Tag, $Draft = $false, $Prerelease = $false, [System.Collections.IDictionary]$Assets = [ordered]@{ 'SHA256SUMS.txt' = 'uploaded' },
            [string]$Published = '2027-01-01T00:00:00Z', [string]$Title = 'Release')
        [ordered]@{
            tag_name = $Tag; name = $Title; draft = $Draft; prerelease = $Prerelease; published_at = $Published
            assets   = @(foreach ($asset in $Assets.Keys) { [ordered]@{ name = $asset; state = $Assets[$asset]; browser_download_url = 'https://evil.test/' + $asset } })
        }
    }
    # A JSON array, also for one entry and for none.
    function script:ConvertTo-ReleaseJson([object[]]$Entries) {
        '[' + (@($Entries | ForEach-Object { ConvertTo-Json -InputObject $_ -Depth 6 -Compress }) -join ',') + ']'
    }
    function script:Select-Tags([string[]]$Tags) {
        Select-SwRelease -Json (ConvertTo-ReleaseJson @($Tags | ForEach-Object { New-Entry $_ }))
    }
    function script:Get-SelectError([string]$Json) {
        try { $null = Select-SwRelease -Json $Json }
        catch { return [string]$_.Exception.Message }
        ''
    }

    $script:Zip = 'sweepr-1.2.3-x64.zip'
    $script:HashA = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef'
    $script:HashB = 'fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210'
}

Describe 'Select-SwRelease' {
    Context 'the choice' {
        It 'LE-3 returns nothing for an empty list "<Json>"' -ForEach @(
            @{ Json = '[]' }, @{ Json = ' [ ] ' }, @{ Json = "`r`n[]`r`n" }
        ) {
            Select-SwRelease -Json $Json | Should -BeNullOrEmpty
        }

        It 'LE-3 finds a single release' {
            $release = Select-Tags @('v1.2.3')
            $release.Version | Should -BeExactly '1.2.3'
            $release.Tag | Should -BeExactly 'v1.2.3'
        }

        It 'LE-3 S-9 takes the highest stable version' {
            $json = ConvertTo-ReleaseJson @(
                New-Entry 'v1.9.0'
                New-Entry 'v1.10.0'
                New-Entry 'v2.0.0' -Draft $true
                New-Entry 'v3.0.0-beta.1'
                New-Entry 'V4.0.0'
                New-Entry 'v5.0.0-windows'
                New-Entry 'v6.0.0' -Prerelease $true
            )
            $release = Select-SwRelease -Json $json
            $release.Version | Should -BeExactly '1.10.0'
            $release.Tag | Should -BeExactly 'v1.10.0'
        }

        It 'LE-3 compares numbers, not text, in every place (<Lower> below <Higher>)' -ForEach @(
            @{ Lower = '1.2.9'; Higher = '1.2.10' }
            @{ Lower = '1.9.0'; Higher = '1.10.0' }
            @{ Lower = '9.9.9'; Higher = '10.0.0' }
            @{ Lower = '0.99999.99999'; Higher = '1.0.0' }
            @{ Lower = '1.0.99999'; Higher = '1.1.0' }
        ) {
            (Select-Tags @("v$Lower", "v$Higher")).Version | Should -BeExactly $Higher
            (Select-Tags @("v$Higher", "v$Lower")).Version | Should -BeExactly $Higher
        }

        It 'RA-3 takes 0.10.0 from a list with the old name and other forms of a tag' {
            $others = 'V0.9.0', 'V0.9.0-windows', 'v0.9.0-windows', 'v0.9.0-beta.1', 'v0.9'
            $release = Select-Tags ($others + @('v0.2.0', 'v0.10.0'))
            $release.Version | Should -BeExactly '0.10.0'
            $release.Tag | Should -BeExactly 'v0.10.0'
            Select-Tags $others | Should -BeNullOrEmpty
        }

        It 'LE-3 ignores order, date and title' {
            $json = ConvertTo-ReleaseJson @(
                New-Entry 'v1.0.0' -Published '2030-01-01T00:00:00Z' -Title 'v9.9.9'
                New-Entry 'v1.1.0' -Published '2020-01-01T00:00:00Z'
                New-Entry 'v0.9.0' -Published '2031-01-01T00:00:00Z'
            )
            (Select-SwRelease -Json $json).Version | Should -BeExactly '1.1.0'
        }

        It 'LE-3 S-9 does not count the tag "<Tag>"' -ForEach @(
            # The name with a capital V and -windows is not recognised any more.
            @{ Tag = 'V9.0.0-windows' }
            @{ Tag = 'v9.0.0-windows' }
            @{ Tag = 'v9.0.0-Windows' }
            @{ Tag = 'V9.0.0' }
            @{ Tag = 'v9.0' }
            @{ Tag = 'v9.0.0.0' }
            @{ Tag = 'v123456.0.0' }
            @{ Tag = 'v9.123456.0' }
            @{ Tag = 'v9.0.123456' }
            @{ Tag = 'v9.0.0 ' }
            @{ Tag = ' v9.0.0' }
            @{ Tag = "v9.0.0`n" }
            @{ Tag = 'v9.0.0-x' }
            @{ Tag = 'v9.0.0-beta.1' }
            @{ Tag = 'vv9.0.0' }
            @{ Tag = '9.0.0' }
            @{ Tag = 'v9.0.0/../x' }
            @{ Tag = '' }
        ) {
            (Select-Tags @($Tag, 'v1.0.0')).Tag | Should -BeExactly 'v1.0.0'
            Select-Tags @($Tag) | Should -BeNullOrEmpty
        }

        It 'LE-3 does not count digits of another script' {
            $tag = 'v' + [char]0x0669 + '.0.0'
            Select-Tags @($tag) | Should -BeNullOrEmpty
        }

        It 'LE-3 counts a release only with draft and prerelease set to false (<Label>)' -ForEach @(
            @{ Label = 'draft true'; Draft = $true; Prerelease = $false }
            @{ Label = 'prerelease true'; Draft = $false; Prerelease = $true }
            @{ Label = 'draft null'; Draft = $null; Prerelease = $false }
            @{ Label = 'prerelease null'; Draft = $false; Prerelease = $null }
        ) {
            $json = ConvertTo-ReleaseJson @(New-Entry 'v9.0.0' -Draft $Draft -Prerelease $Prerelease)
            Select-SwRelease -Json $json | Should -BeNullOrEmpty
        }

        It 'LE-3 passes over an entry without the field <Field>' -ForEach @(
            @{ Field = 'draft' }, @{ Field = 'prerelease' }, @{ Field = 'tag_name' }
        ) {
            $broken = New-Entry 'v9.0.0'
            $broken.Remove($Field)
            $json = ConvertTo-ReleaseJson @($broken, (New-Entry 'v1.0.0'))
            (Select-SwRelease -Json $json).Version | Should -BeExactly '1.0.0'
        }
    }

    Context 'strict mode' {
        It 'LE-3 takes entries that lack fields, also when the caller uses strict mode (<Field>)' -ForEach @(
            @{ Field = 'draft' }, @{ Field = 'prerelease' }, @{ Field = 'tag_name' }, @{ Field = 'assets' }
        ) {
            $broken = New-Entry 'v0.9.0'
            $broken.Remove($Field)
            $json = ConvertTo-ReleaseJson @($broken, (New-Entry 'v1.0.0'))
            Set-StrictMode -Version Latest
            (Select-SwRelease -Json $json).Version | Should -BeExactly '1.0.0'
        }

        It 'LE-1 passes over assets without state when the caller uses strict mode' {
            $json = '[null,{},{"tag_name":"v1.0.0","draft":false,"prerelease":false,"assets":[{},{"name":"x"},{"name":"SHA256SUMS.txt","state":"uploaded"}]}]'
            Set-StrictMode -Version Latest
            $release = Select-SwRelease -Json $json
            @($release.Assets) -join ',' | Should -BeExactly 'SHA256SUMS.txt'
        }
    }

    Context 'assets' {
        It 'LE-1 lists only the files whose state is uploaded' {
            $assets = [ordered]@{ 'SHA256SUMS.txt' = 'starter'; 'sweepr-1.0.0-x64.zip' = 'uploaded'; 'other.exe' = 'open'; 'notes.txt' = 'uploaded' }
            $release = Select-SwRelease -Json (ConvertTo-ReleaseJson @(New-Entry 'v1.0.0' -Assets $assets))
            @($release.Assets) -join ',' | Should -BeExactly 'sweepr-1.0.0-x64.zip,notes.txt'
        }

        It 'LE-1 gives the assets as an array of text, also for one file and for none' {
            $one = Select-SwRelease -Json (ConvertTo-ReleaseJson @(New-Entry 'v1.0.0'))
            , $one.Assets | Should -BeOfType [string[]]
            $one.Assets.Count | Should -Be 1
            $none = Select-SwRelease -Json (ConvertTo-ReleaseJson @(New-Entry 'v1.0.0' -Assets ([ordered]@{})))
            , $none.Assets | Should -BeOfType [string[]]
            $none.Assets.Count | Should -Be 0
        }

        It 'LE-3 S-9 keeps the highest release when its files are missing' {
            $json = ConvertTo-ReleaseJson @(
                (New-Entry 'v1.0.0' -Assets ([ordered]@{ 'SHA256SUMS.txt' = 'uploaded'; 'sweepr-1.0.0-x64.zip' = 'uploaded' }))
                (New-Entry 'v2.0.0' -Assets ([ordered]@{}))
            )
            $release = Select-SwRelease -Json $json
            $release.Tag | Should -BeExactly 'v2.0.0'
            @($release.Assets).Count | Should -Be 0
        }
    }

    Context 'unusable answers' {
        It 'LE-3 throws for the answer "<Json>"' -ForEach @(
            @{ Json = '{"message":"Not Found"}' }
            @{ Json = '{}' }
            @{ Json = '{"tag_name":"v1.0.0","draft":false,"prerelease":false,"assets":[]}' }
            @{ Json = 'null' }
            @{ Json = '' }
            @{ Json = '   ' }
            @{ Json = '"[]"' }
            @{ Json = '42' }
            @{ Json = '<html><body>[blocked]</body></html>' }
            @{ Json = '[{"tag_name":"v1.0.0",' }
            @{ Json = '[not json]' }
        ) {
            Get-SelectError $Json | Should -BeExactly 'Cannot reach GitHub: unexpected answer. Nothing was changed.'
        }
    }
}

Describe 'Get-SwReleaseChecksum' {
    It 'LE-6 reads the line of the file' {
        $text = "$($script:HashB)  sweepr-1.2.3-x64-portable.zip`n$($script:HashA)  $($script:Zip)`n$($script:HashB)  analyze-windows-x64.exe`n"
        Get-SwReleaseChecksum -Text $text -FileName $script:Zip | Should -BeExactly $script:HashA
    }

    It 'LE-6 accepts <Label>' -ForEach @(
        @{ Label = 'a line without a line break'; Format = '{0}  {1}' }
        @{ Label = 'one space'; Format = "{0} {1}`n" }
        @{ Label = 'a tab'; Format = "{0}`t{1}`n" }
        @{ Label = 'the binary mark'; Format = "{0} *{1}`n" }
        @{ Label = 'CRLF'; Format = "{0}  {1}`r`n" }
        @{ Label = 'the same line twice'; Format = "{0}  {1}`n{0}  {1}`n" }
        @{ Label = 'the same hash in both forms'; Format = "{0}  {1}`n{0} *{1}`n" }
    ) {
        $text = $Format -f $script:HashA, $script:Zip
        Get-SwReleaseChecksum -Text $text -FileName $script:Zip | Should -BeExactly $script:HashA
    }

    It 'LE-6 returns the hash in lower case, also when the file writes it in upper case' {
        $text = "$($script:HashA.ToUpperInvariant())  $($script:Zip)`n$($script:HashA)  $($script:Zip)`n"
        Get-SwReleaseChecksum -Text $text -FileName $script:Zip | Should -BeExactly $script:HashA
    }

    It 'LE-6 S-10 returns nothing for two different hashes of the file (<Label>)' -ForEach @(
        @{ Label = 'same form'; Second = '  ' }
        @{ Label = 'one with the binary mark'; Second = ' *' }
    ) {
        $text = "$($script:HashA)  $($script:Zip)`n$($script:HashB)$Second$($script:Zip)`n"
        Get-SwReleaseChecksum -Text $text -FileName $script:Zip | Should -BeNullOrEmpty
    }

    It 'LE-6 S-10 returns nothing when only the line of "<Name>" exists' -ForEach @(
        @{ Name = 'sweepr-1.2.3-x64-portable.zip' }
        @{ Name = 'sweepr-1.2.3-x64.zip.sig' }
        @{ Name = 'x-sweepr-1.2.3-x64.zip' }
        @{ Name = 'Sweepr-1.2.3-x64.zip' }
        @{ Name = 'sweepr-1.2.3-x64.ZIP' }
        @{ Name = 'sweepr-1x2x3-x64xzip' }
        @{ Name = './sweepr-1.2.3-x64.zip' }
        @{ Name = 'old/sweepr-1.2.3-x64.zip' }
        @{ Name = '**sweepr-1.2.3-x64.zip' }
        @{ Name = 'other sweepr-1.2.3-x64.zip' }
        @{ Name = 'sweepr-1.2.3-x64.zip other' }
    ) {
        Get-SwReleaseChecksum -Text "$($script:HashA)  $Name`n" -FileName $script:Zip | Should -BeNullOrEmpty
    }

    It 'LE-6 S-10 returns nothing for <Label>' -ForEach @(
        @{ Label = 'an empty file'; Line = '' }
        @{ Label = 'a hash of 63 digits'; Line = ('a' * 63) + '  sweepr-1.2.3-x64.zip' }
        @{ Label = 'a hash of 65 digits'; Line = ('a' * 65) + '  sweepr-1.2.3-x64.zip' }
        @{ Label = 'a hash with another letter'; Line = ('g' * 64) + '  sweepr-1.2.3-x64.zip' }
        @{ Label = 'no space before the name'; Line = ('a' * 64) + 'sweepr-1.2.3-x64.zip' }
        @{ Label = 'text before the hash'; Line = 'SHA256: ' + ('a' * 64) + '  sweepr-1.2.3-x64.zip' }
        @{ Label = 'the name before the hash'; Line = 'sweepr-1.2.3-x64.zip  ' + ('a' * 64) }
        @{ Label = 'hash and name on two lines'; Line = ('a' * 64) + "`nsweepr-1.2.3-x64.zip" }
    ) {
        Get-SwReleaseChecksum -Text $Line -FileName $script:Zip | Should -BeNullOrEmpty
    }
}
