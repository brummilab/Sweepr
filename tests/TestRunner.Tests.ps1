BeforeAll {
    $script:RunnerSource = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\test.ps1'
    $script:PowerShellExe = (Get-Process -Id $PID).Path

    function Invoke-FixtureRunner {
        param([string]$TestBody, [switch]$OnlyGo, [string]$GoBody, [switch]$TwoGo, [string]$Part, [int]$Copies = 1)
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $scripts = New-Item -ItemType Directory -Path (Join-Path $root 'scripts')
        $tests = New-Item -ItemType Directory -Path (Join-Path $root 'tests')
        $runner = Join-Path $scripts.FullName 'test.ps1'
        Copy-Item -LiteralPath $script:RunnerSource -Destination $runner
        if ($TestBody) {
            for ($i = 1; $i -le $Copies; $i++) {
                Set-Content -LiteralPath (Join-Path $tests.FullName "Fixture$i.Tests.ps1") -Value $TestBody -Encoding UTF8
            }
        }
        $share = @(if ($Part) { '-Part', $Part })
        $oldPath = $env:PATH
        # A failing child is the fixture result, not a failure of this helper.
        $ErrorActionPreference = 'Continue'
        try {
            if ($OnlyGo) {
                $env:PATH = $root
                if ($GoBody) {
                    Set-Content -LiteralPath (Join-Path $root 'go.cmd') -Value $GoBody -Encoding ASCII
                }
                if ($TwoGo) {
                    # A hosted runner can carry its preinstalled Go and the one setup-go added.
                    $second = New-Item -ItemType Directory -Path (Join-Path $root 'second')
                    Copy-Item -LiteralPath (Join-Path $root 'go.cmd') -Destination (Join-Path $second.FullName 'go.cmd')
                    $env:PATH = "$root;$($second.FullName)"
                }
                $output = & $script:PowerShellExe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $runner -NoPester 2>&1
            }
            else {
                $output = & $script:PowerShellExe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $runner -NoGo @share 2>&1
            }
            $code = $LASTEXITCODE
            [pscustomobject]@{ ExitCode = $code; Output = ($output | Out-String) }
        }
        finally {
            $env:PATH = $oldPath
        }
    }
}

Describe 'Test runner exit status' {
    It 'fails when an actual Pester assertion fails' {
        $result = Invoke-FixtureRunner -TestBody "Describe 'fixture' { It 'fails' { 1 | Should -Be 2 } }"
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Not -Match 'All Pester tests passed'
    }

    It 'passes when an actual Pester assertion passes' {
        $result = Invoke-FixtureRunner -TestBody "Describe 'fixture' { It 'passes' { 1 | Should -Be 1 } }"
        $result.ExitCode | Should -Be 0
        $result.Output | Should -Match 'All Pester tests passed'
    }

    It 'fails when Pester discovers no tests' {
        $result = Invoke-FixtureRunner
        $result.ExitCode | Should -Be 1
    }

    It 'does not count an entirely skipped Pester suite as passed' {
        $result = Invoke-FixtureRunner -TestBody "Describe 'fixture' { It 'skipped' -Skip { 1 | Should -Be 1 } }"
        $result.ExitCode | Should -Be 1
        $result.Output | Should -Not -Match 'All Pester tests passed'
    }

    It 'runs every test file in exactly one part' {
        $body = "Describe 'fixture' { It 'passes' { Write-Host ('ran:' + (Split-Path -Leaf `$PSCommandPath)); 1 | Should -Be 1 } }"
        $ran = @(foreach ($part in '1/2', '2/2') {
                $result = Invoke-FixtureRunner -TestBody $body -Copies 5 -Part $part
                $result.ExitCode | Should -Be 0
                [regex]::Matches($result.Output, 'ran:(Fixture\d)') | ForEach-Object { $_.Groups[1].Value }
            })
        @($ran | Sort-Object) -join ' ' | Should -BeExactly 'Fixture1 Fixture2 Fixture3 Fixture4 Fixture5'
    }

    It 'fails for the part <Part> that <Reason>' -TestCases @(
        @{ Part = '3/2'; Reason = 'does not exist' }, @{ Part = '2/2'; Reason = 'is empty' }, @{ Part = '0/2'; Reason = 'is no part' }
    ) {
        $result = Invoke-FixtureRunner -TestBody "Describe 'fixture' { It 'passes' { 1 | Should -Be 1 } }" -Part $Part
        $result.ExitCode | Should -Not -Be 0
        $result.Output | Should -Not -Match 'All Pester tests passed'
    }

    It 'fails when Go is unavailable unless NoGo was requested' {
        $result = Invoke-FixtureRunner -OnlyGo
        $result.ExitCode | Should -Be 1
    }

    It 'fails when the Go version probe exits unsuccessfully' {
        $result = Invoke-FixtureRunner -OnlyGo -GoBody "@echo off`r`nexit /b 7"
        $result.ExitCode | Should -Be 1
    }

    It 'preserves failure from native go test' {
        $result = Invoke-FixtureRunner -OnlyGo -GoBody "@echo off`r`nif `%1==version exit /b 0`r`nexit /b 7"
        $result.ExitCode | Should -Be 1
    }

    It 'passes when the native Go checks pass' {
        $result = Invoke-FixtureRunner -OnlyGo -GoBody "@echo off`r`nexit /b 0"
        $result.ExitCode | Should -Be 0
    }

    It 'passes when two Go installs are on PATH' {
        $result = Invoke-FixtureRunner -OnlyGo -TwoGo -GoBody "@echo off`r`nexit /b 0"
        $result.ExitCode | Should -Be 0
    }
}
