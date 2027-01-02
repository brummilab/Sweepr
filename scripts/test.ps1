# Sweepr - runs the Pester tests and the Go tests
#
#   scripts\test.ps1 [-NoPester] [-NoGo] [-Part <i>/<n>]
#
# -Part 2/4 takes every fourth test file from the second on, so that CI can run the four shares side by
# side. The exit code is 0 only when everything that was asked for has run and passed.

#Requires -Version 5.1

# No param block: no error of argument binding may decide the exit code, which has to be 1 for a wrong
# call in every shell. The words are read here instead.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$failed = @()
$oplog = $env:SWEEPR_NO_OPLOG
$moved = $false
try {
    $noPester = $false
    $noGo = $false
    $part = $null
    for ($index = 0; $index -lt $args.Count; $index++) {
        $word = [string]$args[$index]
        if ($word -eq '-NoPester') { $noPester = $true }
        elseif ($word -eq '-NoGo') { $noGo = $true }
        elseif ($word -eq '-Part' -and $index + 1 -lt $args.Count) {
            $index++
            $part = [string]$args[$index]
        }
        else { throw "Unknown or incomplete argument: $word. Usage: test.ps1 [-NoPester] [-NoGo] [-Part <i>/<n>]" }
    }
    if ($noPester -and $noGo) { throw 'Nothing to run: -NoPester and -NoGo leave no test.' }
    $share = 1
    $shares = 1
    if ($null -ne $part) {
        if ($part -notmatch '\A([1-9])/([1-9])\z') { throw "-Part takes <i>/<n> with numbers from 1 to 9, not '$part'." }
        $share = [int]$Matches[1]
        $shares = [int]$Matches[2]
        if ($share -gt $shares) { throw "-Part $part names a share that does not exist." }
    }

    $env:SWEEPR_NO_OPLOG = '1'
    Push-Location -LiteralPath $root
    $moved = $true

    if (-not $noPester) {
        try {
            $all = [string[]]@([System.IO.Directory]::GetFiles([System.IO.Path]::Combine($root, 'tests'), '*', [System.IO.SearchOption]::AllDirectories) |
                    Where-Object { $_ -match '\.Tests\.ps1\z' })
            [System.Array]::Sort($all, [System.StringComparer]::Ordinal)
            $files = [string[]]@(for ($index = $share - 1; $index -lt $all.Count; $index += $shares) { $all[$index] })
            if ($files.Count -eq 0) { throw 'there is no test file to run' }

            # A Pester that the caller has loaded is the one it wants.
            if (@(Get-Module -Name Pester | Where-Object { $_.Version.Major -ge 5 }).Count -eq 0) {
                if (@(Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version.Major -ge 5 }).Count -eq 0) {
                    Write-Host 'Pester 5 or later is missing; installing it for this user...'
                    Install-Module -Name Pester -MinimumVersion 5.0 -Scope CurrentUser -Force -SkipPublisherCheck
                }
                Import-Module -Name Pester -MinimumVersion 5.0
            }
            $configuration = New-PesterConfiguration
            $configuration.Run.Path = $files
            $configuration.Run.PassThru = $true
            $configuration.Output.Verbosity = 'Normal'
            $result = Invoke-Pester -Configuration $configuration

            # Only an explicit pass counts. A run without a result, or with nothing but skipped tests, and a
            # file or block that failed around its tests are not one.
            if ($null -eq $result -or $result.Result -ne 'Passed' -or $result.PassedCount -lt 1 -or
                $result.FailedCount -ne 0 -or $result.FailedBlocksCount -ne 0 -or $result.FailedContainersCount -ne 0) {
                throw 'the run has not passed'
            }
            # A file that ends before its first test would otherwise be missing without a word.
            $empty = @($result.Containers | Where-Object { $_.TotalCount -eq 0 } | ForEach-Object { [string]$_.Item })
            if ($empty.Count -gt 0) { throw "no test in $($empty -join ', ')" }
        }
        catch {
            Write-Host "Pester: $($_.Exception.Message)" -ForegroundColor Red
            $failed += 'Pester'
        }
    }

    # Also after failed Pester tests, so that one run shows both.
    if (-not $noGo) {
        try {
            $go = @(Get-Command -Name go -CommandType Application -ErrorAction SilentlyContinue)
            if ($go.Count -eq 0) { throw 'go was not found in the search path' }
            # A program reports with its exit code; what it writes to the error output is no error by itself.
            $ErrorActionPreference = 'Continue'
            foreach ($words in @('version'), @('test', './...')) {
                $global:LASTEXITCODE = 1
                & $go[0].Source $words
                if ($LASTEXITCODE -ne 0) { throw "go $($words -join ' ') ended with exit code $LASTEXITCODE" }
            }
        }
        catch {
            Write-Host "Go: $($_.Exception.Message)" -ForegroundColor Red
            $failed += 'Go'
        }
    }
}
catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
finally {
    if ($moved) { Pop-Location }
    $env:SWEEPR_NO_OPLOG = $oplog
}

if ($failed.Count -gt 0) {
    Write-Host "Failed: $($failed -join ', ')" -ForegroundColor Red
    exit 1
}
exit 0
