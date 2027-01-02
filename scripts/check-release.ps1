# Sweepr - checks what has to hold before a release
#
#   check-release.ps1                      the version and the form of the change lists, without network
#   check-release.ps1 -DraftNotes <file>   all conditions of a draft: commit, change lists, free tag and
#                                          green runs; then writes the release text into <file>
#
# Ends at the first condition that does not hold. With GITHUB_OUTPUT set, success adds version=<version>.

#Requires -Version 5.1
param([string]$DraftNotes)

$ErrorActionPreference = 'Stop'
if ($args.Count -gt 0) {
    Write-Host "Unknown parameter: $($args[0]). check-release.ps1 takes only -DraftNotes." -ForegroundColor Red
    exit 1
}

try {
    . ([System.IO.Path]::Combine($PSScriptRoot, 'release-functions.ps1'))
    $root = Split-Path -Parent $PSScriptRoot
    $draft = $PSBoundParameters.ContainsKey('DraftNotes')
    if ($draft -and -not $DraftNotes) { throw '-DraftNotes needs the path of a file' }

    $version = Get-SwBuildVersion -Root $root
    $commit = $env:GITHUB_SHA
    if ($draft) {
        if ($env:GITHUB_REF -cne 'refs/heads/main') { throw "A draft is made from main only. GITHUB_REF is '$env:GITHUB_REF'." }
        $head = Invoke-SwBuildTool -FilePath 'git' -ArgumentList @('rev-parse', 'HEAD') -WorkingDirectory $root -Environment (Get-SwBuildGitEnvironment)
        if ($head.ExitCode -ne 0 -or -not $commit -or $head.Output.Trim() -cne $commit) {
            throw "The checked out commit is not the one of the run. GITHUB_SHA is '$commit'."
        }
    }

    $english = [System.IO.File]::ReadAllText([System.IO.Path]::Combine($root, 'CHANGELOG.md'))
    $german = [System.IO.File]::ReadAllText([System.IO.Path]::Combine($root, 'CHANGELOG.de.md'))
    $first = ''
    if ($draft) { $first = $version }
    $problem = Get-SwBuildChangelogProblem -English $english -German $german -Version $first
    if ($problem) { throw $problem }

    if ($draft) {
        # The list holds every tag that begins like this one. Anything but a readable list is no answer.
        $tag = "v$version"
        $unreadable = "The tags could not be queried, so $tag does not count as free. Start Release again later."
        $answer = Invoke-SwBuildTool -FilePath 'gh' -ArgumentList @('api', "repos/brummilab/sweepr/git/matching-refs/tags/$tag") -WorkingDirectory $root
        if ($answer.ExitCode -ne 0 -or -not $answer.Output.TrimStart().StartsWith('[', [System.StringComparison]::Ordinal)) { throw $unreadable }
        try { $refs = ConvertFrom-Json -InputObject $answer.Output }
        catch { throw $unreadable }
        foreach ($entry in $refs) {
            if ($entry.ref -isnot [string]) { throw $unreadable }
            if ($entry.ref -ceq "refs/tags/$tag") { throw "The tag $tag exists already. Raise the version in VERSION." }
        }

        # Both runs are asked for once, and every one that is not green is named. Nothing waits.
        $open = foreach ($workflow in @(@{ Name = 'Check'; File = 'check.yml' }, @{ Name = 'Validation'; File = 'test.yml' })) {
            $address = "repos/brummilab/sweepr/actions/workflows/$($workflow.File)/runs?head_sha=$commit&event=push&branch=main&per_page=100"
            $answer = Invoke-SwBuildTool -FilePath 'gh' -ArgumentList @('api', $address) -WorkingDirectory $root
            $run = $null
            if ($answer.ExitCode -eq 0) {
                try { $run = Get-SwBuildRunState -Json $answer.Output -Sha $commit }
                catch { $run = $null }
            }
            if ($run.State -ceq 'Green') { continue }

            $hint = 'the state is unknown because it could not be read. Start Release again later.'
            if ($run.State -ceq 'Waiting') { $hint = 'still running. Start Release again later.' }
            elseif ($run.State -ceq 'Missing') { $hint = 'no run for this commit. Right after a push, start Release again later; otherwise the run is missing because of [skip ci].' }
            elseif ($run.State -ceq 'Failed') { $hint = 'failed. Fix or repeat the run, then start Release again.' }
            ("$($workflow.Name) ($($workflow.File)): $hint $($run.Url)").TrimEnd()
        }
        if ($open) { throw ($open -join "`n") }

        $section = Get-SwBuildChangelogSection -Text $english -Version $version
        [System.IO.File]::WriteAllText((Get-SwBuildPath $DraftNotes), (Get-SwBuildNotes -Section $section -Version $version),
            (New-Object System.Text.UTF8Encoding($false)))
    }

    if ($env:GITHUB_OUTPUT) { [System.IO.File]::AppendAllText($env:GITHUB_OUTPUT, "version=$version`n") }
    Write-Host "The conditions for $version hold."
    exit 0
}
catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
