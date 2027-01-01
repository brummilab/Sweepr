# Sweepr - tests for the addresses that lib\setup\release.ps1 may ask: Test-SwReleaseAddress and
# Get-SwReleaseContent, which follows redirects and turns failures into messages.
#
# Rule numbers in the test names (LE-, S-) number the rules and the safety invariants of the release
# download.
#
# Invoke-SwReleaseRequest is a mock that serves a table of fake answers and records each address.
# Nothing reaches the network.

BeforeDiscovery {
    $api = 'https://api.github.com/repos/brummilab/sweepr/releases'
    $file = 'https://github.com/brummilab/sweepr/releases/download/V1.0.0-windows/SHA256SUMS.txt'
    $assets = 'https://release-assets.githubusercontent.com/github-production-release-asset/1/abc?sig=x%2By&se=1'

    $script:AllowedStarts = @(
        @{ Address = $api }
        @{ Address = "$api`?per_page=100" }
        @{ Address = $file }
        @{ Address = 'HTTPS://GITHUB.COM/brummilab/sweepr/releases/download/V1.0.0-windows/SHA256SUMS.txt' }
        @{ Address = 'https://github.com:443/brummilab/sweepr/releases/download/V1.0.0-windows/SHA256SUMS.txt' }
        @{ Address = 'https://API.GitHub.com/repos/brummilab/sweepr/releases' }
        # The repository is registered as brummilab/Sweepr; GitHub does not tell the spellings apart.
        @{ Address = 'https://github.com/brummilab/Sweepr/releases/download/V1.0.0-windows/SHA256SUMS.txt' }
        @{ Address = 'https://github.com/BrummiLab/SWEEPR/releases/download/V1.0.0-windows/SHA256SUMS.txt' }
        @{ Address = 'https://api.github.com/repos/brummilab/Sweepr/releases' }
        @{ Address = 'https://api.github.com/repos/BRUMMILAB/SWEEPR/releases?per_page=100' }
    )

    $script:RefusedStarts = @(
        @{ Address = '' }
        @{ Address = 'SHA256SUMS.txt' }
        @{ Address = '/brummilab/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'http://github.com/brummilab/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'http://api.github.com/repos/brummilab/sweepr/releases' }
        @{ Address = 'ftp://github.com/brummilab/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'file:///brummilab/sweepr/releases/download/x' }
        @{ Address = 'https://github.com:8443/brummilab/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://github.com:80/brummilab/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://user@github.com/brummilab/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://user:secret@github.com/brummilab/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://github.com@evil.test/brummilab/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://github.com.evil.test/brummilab/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://github.com./brummilab/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://www.github.com/brummilab/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://githab.com/brummilab/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://github.co/brummilab/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://raw.githubusercontent.com/brummilab/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = $assets }
        @{ Address = 'https://github.com/brummilab/sweepr/releases/download/%2e%2e/x' }
        @{ Address = 'https://github.com/brummilab/sweepr/releases/download/..%2fx' }
        @{ Address = 'https://github.com/brummilab/sweepr/releases/download/V1.0.0-windows%2F..%2F..%2F..%2Fx' }
        @{ Address = 'https://github.com/brummilab/sweepr/releases/download/V1.0.0-windows/a%20b' }
        @{ Address = 'https://github.com/brummilab/sweepr/releases/download/../../../../evil/repo/releases/download/x' }
        @{ Address = 'https://github.com/brummilab/sweepr/releases/download/..\..\..\..\evil' }
        @{ Address = 'https://github.com/brummilab/sweepr-evil/releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://github.com/evil/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://github.com/evil/x/brummilab/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://github.com/brummilab/sweepr/releases/downloadx/V1.0.0-windows/x' }
        @{ Address = 'https://github.com/brummilab/sweepr/releases/latest/download/x' }
        @{ Address = 'https://github.com/brummilab/sweepr/archive/refs/heads/main.zip' }
        @{ Address = 'https://github.com/Evil/Sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://github.com/BRUMMILAB/SWEEPR/RELEASES/DOWNLOAD/V1.0.0-windows/x' }
        @{ Address = 'https://github.com/brummilab/sweepr/RELEASES/DOWNLOAD/V1.0.0-windows/x' }
        @{ Address = 'https://github.com/brummilab/sweepr/Releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://github.com/brummilab/sweepr/releases/Download/V1.0.0-windows/x' }
        @{ Address = 'https://github.com/brummilab/Sweepr-evil/releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://api.github.com/Repos/brummilab/sweepr/releases' }
        @{ Address = 'https://api.github.com/repos/brummilab/sweepr/Releases' }
        @{ Address = 'https://api.github.com/repos/brummilab/sweepr-evil/releases' }
        @{ Address = 'https://github.com/repos/brummilab/sweepr/releases' }
        @{ Address = 'https://api.github.com/repos/brummilab/sweepr/releases/latest' }
        @{ Address = 'https://api.github.com/repos/brummilab/sweepr/releasesx' }
        @{ Address = 'https://api.github.com/repos/brummilab/sweepr/releases/../../../evil/x/releases' }
        @{ Address = 'https://api.github.com/repos/evil/sweepr/releases' }
        @{ Address = 'https://api.github.com/brummilab/sweepr/releases/download/V1.0.0-windows/x' }
        @{ Address = 'https://api.github.com.evil.test/repos/brummilab/sweepr/releases' }
    )

    $script:Redirects = @(
        @{ Previous = $file; Address = $assets; Expected = $true }
        @{ Previous = $file; Address = 'https://Release-Assets.GitHubUserContent.com/a'; Expected = $true }
        @{ Previous = $file; Address = 'https://github.com/brummilab/sweepr/releases/download/V1.0.0-windows/other'; Expected = $true }
        @{ Previous = $assets; Address = 'https://release-assets.githubusercontent.com/other?sig=y'; Expected = $true }
        @{ Previous = $file; Address = 'https://github.com/brummilab/Sweepr/releases/download/V1.0.0-windows/SHA256SUMS.txt'; Expected = $true }
        @{ Previous = 'https://github.com/brummilab/Sweepr/releases/download/V1.0.0-windows/SHA256SUMS.txt'; Address = $assets; Expected = $true }
        @{ Previous = $file; Address = 'https://github.com/brummilab/Sweepr/RELEASES/DOWNLOAD/V1.0.0-windows/x'; Expected = $false }
        @{ Previous = $file; Address = 'https://github.com/brummilab/Sweepr-evil/releases/download/V1.0.0-windows/x'; Expected = $false }
        @{ Previous = $assets; Address = $file; Expected = $false }
        @{ Previous = $assets; Address = 'https://objects.githubusercontent.com/a'; Expected = $false }
        @{ Previous = $assets; Address = 'http://release-assets.githubusercontent.com/a'; Expected = $false }
        @{ Previous = $assets; Address = 'https://release-assets.githubusercontent.com:8443/a'; Expected = $false }
        @{ Previous = $file; Address = 'https://objects.githubusercontent.com/a'; Expected = $false }
        @{ Previous = $file; Address = 'https://raw.githubusercontent.com/a'; Expected = $false }
        @{ Previous = $file; Address = 'https://release-assets.githubusercontent.com.evil.test/a'; Expected = $false }
        @{ Previous = $file; Address = 'https://evil-release-assets.githubusercontent.com/a'; Expected = $false }
        @{ Previous = $file; Address = 'https://x.release-assets.githubusercontent.com/a'; Expected = $false }
        @{ Previous = $file; Address = 'https://release-assets.githubusercontent.com@evil.test/a'; Expected = $false }
        @{ Previous = $file; Address = 'https://user@release-assets.githubusercontent.com/a'; Expected = $false }
        @{ Previous = $file; Address = 'http://release-assets.githubusercontent.com/a'; Expected = $false }
        @{ Previous = $file; Address = 'https://github.com/evil/repo/releases/download/x'; Expected = $false }
        @{ Previous = $file; Address = 'https://api.github.com/repos/brummilab/sweepr/releases'; Expected = $false }
        @{ Previous = $api; Address = $api; Expected = $false }
        @{ Previous = $api; Address = $file; Expected = $false }
        @{ Previous = $api; Address = $assets; Expected = $false }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'release.ps1'))

    $script:Api = 'https://api.github.com/repos/brummilab/sweepr/releases?per_page=100'
    $script:File = 'https://github.com/brummilab/sweepr/releases/download/V1.0.0-windows/SHA256SUMS.txt'
    $script:Assets = 'https://release-assets.githubusercontent.com/asset/1'

    function script:Get-Key([string]$Address) { ([uri]$Address).AbsoluteUri }
    function script:Set-Answer {
        param([string]$Address, [int]$Status = 200, [string]$Location, [string]$RateRemaining, [byte[]]$Bytes = [byte[]](1, 2, 3))
        $answer = @{ Status = $Status; Location = $null; RateRemaining = $null; Bytes = $Bytes }
        if ($PSBoundParameters.ContainsKey('Location')) { $answer.Location = $Location }
        if ($PSBoundParameters.ContainsKey('RateRemaining')) { $answer.RateRemaining = $RateRemaining }
        $script:Net[(Get-Key $Address)] = $answer
    }
    # The text of the error, or '' when the call went through.
    function script:Get-ErrorText([string]$Address) {
        try { $null = Get-SwReleaseContent -Address $Address -MaximumBytes 1000 }
        catch { return [string]$_.Exception.Message }
        ''
    }
    function script:Get-Refusal([string]$Shown) {
        '^Download refused: ' + $Shown + ' is not an allowed address\. Nothing was changed\.$'
    }
}

Describe 'Test-SwReleaseAddress' {
    It 'LE-4 allows <Address> as a first request' -ForEach $script:AllowedStarts {
        Test-SwReleaseAddress -Address $Address | Should -BeTrue
    }

    It 'LE-4 S-8 refuses <Address> as a first request' -ForEach $script:RefusedStarts {
        Test-SwReleaseAddress -Address $Address | Should -BeFalse
    }

    It 'LE-4 refuses a host that only looks like github.com' {
        $cyrillic = 'https://githu' + [char]0x0432 + '.com/brummilab/sweepr/releases/download/V1.0.0-windows/x'
        $dotless = 'https://g' + [char]0x0131 + 'thub.com/brummilab/sweepr/releases/download/V1.0.0-windows/x'
        Test-SwReleaseAddress -Address $cyrillic | Should -BeFalse
        Test-SwReleaseAddress -Address $dotless | Should -BeFalse
    }

    It 'LE-4 compares the host code by code: github.com with U+<Code>' -ForEach @(
        @{ Code = '00AD' }, @{ Code = '200B' }, @{ Code = '200C' }, @{ Code = '2060' }, @{ Code = 'FEFF' }, @{ Code = '034F' }
    ) {
        $letter = [string][char][System.Convert]::ToInt32($Code, 16)
        foreach ($case in @(
                @{ Address = "https://git$($letter)hub.com/brummilab/sweepr/releases/download/V1.0.0-windows/x"; Host = 'github.com'; Previous = '' }
                @{ Address = "https://api.git$($letter)hub.com/repos/brummilab/sweepr/releases"; Host = 'api.github.com'; Previous = '' }
                @{ Address = "https://release-assets.githubusercontent$($letter).com/a"; Host = 'release-assets.githubusercontent.com'; Previous = $script:File }
            )) {
            # Where [uri] takes the character out, the address is the real one.
            $uri = $null
            $same = [uri]::TryCreate($case.Address, [System.UriKind]::Absolute, [ref]$uri) -and
                [string]::Equals($uri.Host, $case.Host, [System.StringComparison]::OrdinalIgnoreCase)
            if ($case.Previous) { Test-SwReleaseAddress -Address $case.Address -Previous $case.Previous | Should -Be $same }
            else { Test-SwReleaseAddress -Address $case.Address | Should -Be $same }
        }
    }

    It 'LE-4 tells the names apart in the same way in the culture tr-TR' {
        $child = @'
param($ReleaseFile)
[System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo('tr-TR')
. $ReleaseFile
$file = 'HTTPS://GITHUB.COM/BRUMMILAB/SWEEPR/releases/download/V1.0.0-windows/x'
Test-SwReleaseAddress -Address $file
Test-SwReleaseAddress -Address 'HTTPS://API.GITHUB.COM/repos/BRUMMILAB/SWEEPR/releases'
Test-SwReleaseAddress -Address 'HTTPS://RELEASE-ASSETS.GITHUBUSERCONTENT.COM/a' -Previous $file
Test-SwReleaseAddress -Address ('https://github.com/brumm' + [char]0x0130 + 'lab/sweepr/releases/download/V1.0.0-windows/x')
Test-SwReleaseAddress -Address ('https://api.github.com/repos/brumm' + [char]0x0131 + 'lab/sweepr/releases')
'@
        $script = [System.IO.Path]::Combine($TestDrive, 'culture-address.ps1')
        [System.IO.File]::WriteAllText($script, $child)
        $exe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        $release = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'release.ps1')
        $output = @(& $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $script $release)
        $output -join ' ' | Should -BeExactly 'True True True False False'
    }

    It 'LE-4 answers <Expected> for a redirect from <Previous> to <Address>' -ForEach $script:Redirects {
        Test-SwReleaseAddress -Address $Address -Previous $Previous | Should -Be $Expected
    }

    It 'LE-4 allows nothing as a redirect from an address that is not allowed' {
        Test-SwReleaseAddress -Address $script:Assets -Previous 'https://evil.test/x' | Should -BeFalse
        Test-SwReleaseAddress -Address $script:File -Previous 'https://evil.test/x' | Should -BeFalse
    }
}

Describe 'Get-SwReleaseContent' {
    BeforeEach {
        $script:Net = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::Ordinal)
        $script:Asked = New-Object System.Collections.Generic.List[string]
        $script:Limits = New-Object System.Collections.Generic.List[long]
        Mock Invoke-SwReleaseRequest {
            $key = Get-Key ([string]$Address)
            $script:Asked.Add($key)
            $script:Limits.Add([long]$MaximumBytes)
            if (-not $script:Net.ContainsKey($key)) { throw "unexpected request: $key" }
            $answer = $script:Net[$key]
            $bytes = $answer.Bytes
            if ($OutFile) {
                if ($answer.Status -eq 200) { [System.IO.File]::WriteAllBytes([string]$OutFile, $bytes) }
                $bytes = $null
            }
            [pscustomobject]@{ Status = $answer.Status; Location = $answer.Location; RateRemaining = $answer.RateRemaining; Bytes = $bytes }
        }
    }

    Context 'redirects' {
        It 'LE-4 follows a <Status> from github.com to the download host' -ForEach @(
            @{ Status = 301 }, @{ Status = 302 }, @{ Status = 303 }, @{ Status = 307 }, @{ Status = 308 }
        ) {
            Set-Answer $script:File -Status $Status -Location "$($script:Assets)?sig=a"
            Set-Answer "$($script:Assets)?sig=a" -Bytes ([byte[]](7, 8, 9))
            $out = [System.IO.Path]::Combine($TestDrive, 'out-' + [guid]::NewGuid().ToString('N'))
            $null = Get-SwReleaseContent -Address $script:File -MaximumBytes 4321 -OutFile $out
            $script:Asked -join ' ' | Should -BeExactly ((Get-Key $script:File) + ' ' + (Get-Key "$($script:Assets)?sig=a"))
            $script:Limits -join ' ' | Should -BeExactly '4321 4321'
            [System.IO.File]::ReadAllBytes($out) -join ',' | Should -BeExactly '7,8,9'
        }

        It 'LE-4 resolves the relative Location "<Location>" against the current address' -ForEach @(
            @{ Start = 'File'; Location = '/brummilab/sweepr/releases/download/V1.0.0-windows/b'; Target = 'https://github.com/brummilab/sweepr/releases/download/V1.0.0-windows/b' }
            @{ Start = 'File'; Location = 'b'; Target = 'https://github.com/brummilab/sweepr/releases/download/V1.0.0-windows/b' }
            @{ Start = 'Assets'; Location = '/second?sig=b'; Target = 'https://release-assets.githubusercontent.com/second?sig=b' }
        ) {
            if ($Start -eq 'File') {
                Set-Answer $script:File -Status 302 -Location $Location
            }
            else {
                Set-Answer $script:File -Status 302 -Location $script:Assets
                Set-Answer $script:Assets -Status 302 -Location $Location
            }
            Set-Answer $Target
            Get-ErrorText $script:File | Should -BeExactly ''
            $script:Asked[$script:Asked.Count - 1] | Should -BeExactly (Get-Key $Target)
        }

        It 'LE-4 S-8 refuses a redirect to <Location> and never asks it' -ForEach @(
            @{ Location = 'http://github.com/brummilab/sweepr/releases/download/V1.0.0-windows/x'; Shown = 'http://github\.com\S*' }
            @{ Location = 'https://github.com.evil.test/brummilab/sweepr/releases/download/x'; Shown = 'https://github\.com\.evil\.test/?' }
            @{ Location = 'https://github.com@evil.test/'; Shown = 'https://evil\.test/?' }
            @{ Location = 'https://github.com:8443/brummilab/sweepr/releases/download/x'; Shown = 'https://github\.com\S*' }
            @{ Location = 'https://raw.githubusercontent.com/brummilab/sweepr/main/x'; Shown = 'https://raw\.githubusercontent\.com/?' }
            @{ Location = 'https://github.com/brummilab/sweepr/RELEASES/DOWNLOAD/V1.0.0-windows/x'; Shown = 'https://github\.com\S*' }
            @{ Location = 'https://github.com/brummilab/Sweepr-evil/releases/download/V1.0.0-windows/x'; Shown = 'https://github\.com\S*' }
            @{ Location = 'https://github.com/brummilab/sweepr/releases/download/%2e%2e/x'; Shown = 'https://github\.com\S*' }
            @{ Location = 'https://github.com/brummilab/sweepr/releases/download/..%2fx'; Shown = 'https://github\.com\S*' }
            @{ Location = '//evil.test/brummilab/sweepr/releases/download/x'; Shown = 'https://evil\.test/?' }
            @{ Location = '../../../../../../evil'; Shown = 'https://github\.com/evil' }
            @{ Location = 'https://api.github.com/repos/brummilab/sweepr/releases'; Shown = 'https://api\.github\.com/?' }
        ) {
            Set-Answer $script:File -Status 302 -Location $Location
            Get-ErrorText $script:File | Should -Match (Get-Refusal $Shown)
            $script:Asked.Count | Should -Be 1
        }

        It 'LE-4 follows a redirect to the registered spelling of the repository and from there on' {
            $official = 'https://github.com/brummilab/Sweepr/releases/download/V1.0.0-windows/SHA256SUMS.txt'
            Set-Answer $script:File -Status 302 -Location $official
            Set-Answer $official -Status 302 -Location $script:Assets
            Set-Answer $script:Assets -Bytes ([byte[]](4, 5))
            $result = Get-SwReleaseContent -Address $script:File -MaximumBytes 1000
            $result -join ',' | Should -BeExactly '4,5'
            $script:Asked -join ' ' | Should -BeExactly ((Get-Key $script:File) + ' ' + (Get-Key $official) + ' ' + (Get-Key $script:Assets))
        }

        It 'LE-4 refuses a redirect from the download host to another host' {
            Set-Answer $script:File -Status 302 -Location $script:Assets
            Set-Answer $script:Assets -Status 302 -Location $script:File
            Get-ErrorText $script:File | Should -Match (Get-Refusal 'https://github\.com/brummilab/sweepr/releases/download/V1\.0\.0-windows/SHA256SUMS\.txt')
            $script:Asked.Count | Should -Be 2
        }

        It 'LE-4 refuses every redirect of the API, also to itself' {
            Set-Answer $script:Api -Status 302 -Location 'https://api.github.com/repos/brummilab/sweepr/releases?page=2'
            Get-ErrorText $script:Api | Should -Match (Get-Refusal 'https://api\.github\.com/?')
            $script:Asked.Count | Should -Be 1
        }

        It 'LE-4 S-8 asks nothing for a first address that is not allowed' {
            Get-ErrorText 'https://evil.test/brummilab/sweepr/releases/download/x' | Should -Match (Get-Refusal 'https://evil\.test/?')
            $script:Asked.Count | Should -Be 0
        }

        It 'LE-4 follows five redirects' {
            $previous = $script:File
            foreach ($i in 1..5) {
                Set-Answer $previous -Status 302 -Location "https://release-assets.githubusercontent.com/hop$i"
                $previous = "https://release-assets.githubusercontent.com/hop$i"
            }
            Set-Answer $previous
            Get-ErrorText $script:File | Should -BeExactly ''
            $script:Asked.Count | Should -Be 6
        }

        It 'LE-4 stops at the sixth redirect' {
            $previous = $script:File
            foreach ($i in 1..6) {
                Set-Answer $previous -Status 302 -Location "https://release-assets.githubusercontent.com/hop$i"
                $previous = "https://release-assets.githubusercontent.com/hop$i"
            }
            Set-Answer $previous
            Get-ErrorText $script:File | Should -Match (Get-Refusal 'https://release-assets\.githubusercontent\.com/?')
            $script:Asked.Count | Should -Be 6
        }

        It 'LE-4 fails on a redirect without a Location' {
            Set-Answer $script:File -Status 302
            Get-ErrorText $script:File | Should -Match 'Nothing was changed\.$'
            $script:Asked.Count | Should -Be 1
        }

        It 'LE-5 does not follow the Location of a <Status>' -ForEach @(
            @{ Status = 201 }, @{ Status = 300 }, @{ Status = 304 }, @{ Status = 305 }
        ) {
            Set-Answer $script:File -Status $Status -Location $script:Assets
            Get-ErrorText $script:File | Should -Match "^GitHub answered with status $Status for "
            $script:Asked.Count | Should -Be 1
        }

        It 'LE-4 shows no query and no user name of a refused address' {
            Set-Answer $script:File -Status 302 -Location 'https://user:secret@evil.test/a?sig=secret#secret'
            $text = Get-ErrorText $script:File
            $text | Should -Match '^Download refused: '
            $text | Should -Not -Match 'secret|user|sig='
        }
    }

    Context 'result' {
        It 'LE-1 returns the body as one byte array of <Count> bytes' -ForEach @(
            @{ Count = 0 }, @{ Count = 1 }, @{ Count = 300 }
        ) {
            $body = New-Object byte[] $Count
            if ($Count -gt 0) { $body[$Count - 1] = 200 }
            Set-Answer $script:File -Bytes $body
            $result = Get-SwReleaseContent -Address $script:File -MaximumBytes 1000
            , $result | Should -BeOfType [byte[]]
            $result.Length | Should -Be $Count
            [System.Convert]::ToBase64String($result) | Should -BeExactly ([System.Convert]::ToBase64String($body))
        }

        It 'LE-1 returns the bytes of the last address after a redirect' {
            Set-Answer $script:File -Status 302 -Location $script:Assets -Bytes ([byte[]](1, 1, 1))
            Set-Answer $script:Assets -Bytes ([byte[]](7, 8))
            $result = Get-SwReleaseContent -Address $script:File -MaximumBytes 1000
            , $result | Should -BeOfType [byte[]]
            $result -join ',' | Should -BeExactly '7,8'
        }

        It 'LE-1 returns nothing with -OutFile' {
            Set-Answer $script:File -Status 302 -Location $script:Assets
            Set-Answer $script:Assets
            $out = [System.IO.Path]::Combine($TestDrive, 'out-' + [guid]::NewGuid().ToString('N'))
            $result = @(Get-SwReleaseContent -Address $script:File -MaximumBytes 1000 -OutFile $out)
            $result.Count | Should -Be 0
            [System.IO.File]::Exists($out) | Should -BeTrue
        }
    }

    Context 'failures' {
        It 'LE-5 gives the rate limit message for a <Status> with "<Left>" requests left' -ForEach @(
            @{ Status = 429; Left = '0' }
            @{ Status = 429; Left = '12' }
            @{ Status = 403; Left = '0' }
        ) {
            Set-Answer $script:Api -Status $Status -RateRemaining $Left
            Get-ErrorText $script:Api | Should -BeExactly 'GitHub refuses requests from this address for now (rate limit). Try again in an hour. Nothing was changed.'
            $script:Asked.Count | Should -Be 1
        }

        It 'LE-5 gives the rate limit message for a 429 without that header' {
            Set-Answer $script:Api -Status 429
            Get-ErrorText $script:Api | Should -Match '\(rate limit\)'
        }

        It 'LE-5 names status <Status> and the API host' -ForEach @(
            @{ Status = 403; Left = $null }
            @{ Status = 403; Left = '5' }
            @{ Status = 404; Left = '0' }
            @{ Status = 500; Left = $null }
            @{ Status = 407; Left = $null }
            @{ Status = 206; Left = $null }
            @{ Status = 204; Left = $null }
        ) {
            if ($null -eq $Left) { Set-Answer $script:Api -Status $Status }
            else { Set-Answer $script:Api -Status $Status -RateRemaining $Left }
            Get-ErrorText $script:Api | Should -Match "^GitHub answered with status $Status for https://api\.github\.com/?\. Nothing was changed\.$"
            $script:Asked.Count | Should -Be 1
        }

        It 'LE-5 names the path for github.com' {
            Set-Answer $script:File -Status 404
            Get-ErrorText $script:File | Should -BeExactly "GitHub answered with status 404 for $($script:File). Nothing was changed."
        }

        It 'LE-4 shows no access key of the download host' {
            Set-Answer $script:File -Status 302 -Location "$($script:Assets)?sig=secret"
            Set-Answer "$($script:Assets)?sig=secret" -Status 403
            $text = Get-ErrorText $script:File
            $text | Should -Match '^GitHub answered with status 403 for https://release-assets\.githubusercontent\.com/?\. Nothing was changed\.$'
        }

        It 'LE-5 says that GitHub cannot be reached when the request throws' {
            Mock Invoke-SwReleaseRequest { throw 'The remote name could not be resolved' }
            Get-ErrorText $script:Api | Should -Match '^Cannot reach GitHub: .*The remote name could not be resolved.*\. Nothing was changed\.$'
            Should -Invoke Invoke-SwReleaseRequest -Times 1 -Exactly
        }

        It 'LE-5 puts no control characters into the message' {
            Mock Invoke-SwReleaseRequest { throw ("first`r`nsecond" + [char]27 + '[31mred') }
            $text = Get-ErrorText $script:Api
            $text | Should -Match '^Cannot reach GitHub: '
            $text | Should -Not -Match '[\x00-\x1F\x7F]'
        }

        It 'LE-5 writes no access key to any output' {
            Set-Answer $script:File -Status 302 -Location "$($script:Assets)?sig=secret"
            Set-Answer "$($script:Assets)?sig=secret"
            $script:Lines = New-Object System.Collections.Generic.List[string]
            function script:Write-SwDebug([string]$Message) { $script:Lines.Add($Message) }
            try {
                $out = [System.IO.Path]::Combine($TestDrive, 'out-' + [guid]::NewGuid().ToString('N'))
                $streams = @(& { $VerbosePreference = 'Continue'; $DebugPreference = 'Continue'; Get-SwReleaseContent -Address $script:File -MaximumBytes 1000 -OutFile $out } *>&1)
            }
            finally { Remove-Item -Path 'function:script:Write-SwDebug' -ErrorAction SilentlyContinue }
            $script:Asked.Count | Should -Be 2
            ((@($streams | ForEach-Object { [string]$_ }) + @($script:Lines)) -join "`n") | Should -Not -Match 'secret'
        }
    }
}
