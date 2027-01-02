# Sweepr - tests for Get-SwBuildRunState: the state of the run of a workflow for one commit, read from the
# answer of the GitHub API.

BeforeAll {
    $script:Functions = [System.IO.Path]::Combine((Split-Path -Parent $PSScriptRoot), 'scripts', 'release-functions.ps1')
    if (-not [System.IO.File]::Exists($script:Functions)) { throw 'scripts/release-functions.ps1 is missing' }
    . $script:Functions
    $script:Sha = '1' * 40

    function script:New-Run {
        param([string]$Status = 'completed', $Conclusion = 'success', [int]$Number = 1, [int]$Attempt = 1,
            [string]$Sha = $script:Sha, [string]$Trigger = 'push', [string]$Branch = 'main')

        return [ordered]@{
            id = 1000 + $Number; run_number = $Number; run_attempt = $Attempt
            head_sha = $Sha; event = $Trigger; head_branch = $Branch; status = $Status; conclusion = $Conclusion
            url = "https://api.github.com/repos/brummilab/sweepr/actions/runs/$(1000 + $Number)"
            html_url = "https://github.com/brummilab/sweepr/actions/runs/$(1000 + $Number)"
        }
    }

    function script:Get-State([object[]]$Runs) {
        $json = ConvertTo-Json -InputObject ([ordered]@{ total_count = @($Runs).Count; workflow_runs = @($Runs) }) -Depth 5
        return Get-SwBuildRunState -Json $json -Sha $script:Sha
    }

    function script:Get-Address([int]$Number) { return "https://github.com/brummilab/sweepr/actions/runs/$(1000 + $Number)" }
}

Describe 'Get-SwBuildRunState' {
    It 'RD-4 is Missing without an entry' {
        $state = Get-State @()
        $state.State | Should -BeExactly 'Missing'
        $state.Url | Should -BeNullOrEmpty
    }

    It 'RD-4 is Waiting while the status is <Status>' -ForEach @(
        @{ Status = 'queued' }
        @{ Status = 'in_progress' }
        @{ Status = 'waiting' }
        @{ Status = 'pending' }
        @{ Status = 'requested' }
    ) {
        $state = Get-State @(New-Run -Status $Status -Conclusion $null)
        $state.State | Should -BeExactly 'Waiting'
        $state.Url | Should -BeExactly (Get-Address 1)
    }

    It 'RD-4 is Waiting for a run that is repeated, whatever its conclusion says' {
        (Get-State @(New-Run -Status 'in_progress' -Conclusion 'success' -Attempt 2)).State | Should -BeExactly 'Waiting'
    }

    It 'RD-4 is Green for a completed run with success, also in a later attempt' {
        $state = Get-State @(New-Run -Attempt 3)
        $state.State | Should -BeExactly 'Green'
        $state.Url | Should -BeExactly (Get-Address 1)
    }

    It 'RD-4 is Failed for a completed run with the conclusion <Label>' -ForEach @(
        @{ Label = 'failure'; Conclusion = 'failure' }
        @{ Label = 'cancelled'; Conclusion = 'cancelled' }
        @{ Label = 'timed_out'; Conclusion = 'timed_out' }
        @{ Label = 'skipped'; Conclusion = 'skipped' }
        @{ Label = 'neutral'; Conclusion = 'neutral' }
        @{ Label = 'startup_failure'; Conclusion = 'startup_failure' }
        @{ Label = 'null'; Conclusion = $null }
    ) {
        $state = Get-State @(New-Run -Conclusion $Conclusion)
        $state.State | Should -BeExactly 'Failed'
        $state.Url | Should -BeExactly (Get-Address 1)
    }

    It 'RD-4 does not count a run <Label>' -ForEach @(
        @{ Label = 'of another commit'; Other = @{ Sha = '2222222222222222222222222222222222222222' } }
        @{ Label = 'of a pull request'; Other = @{ Trigger = 'pull_request' } }
        @{ Label = 'started by hand'; Other = @{ Trigger = 'workflow_dispatch' } }
        @{ Label = 'of the branch x'; Other = @{ Branch = 'x' } }
    ) {
        (Get-State @(New-Run @Other)).State | Should -BeExactly 'Missing'
        # Also when it is newer than the run that counts.
        $state = Get-State @((New-Run -Number 2 -Conclusion 'failure' @Other), (New-Run -Number 1))
        $state.State | Should -BeExactly 'Green'
        $state.Url | Should -BeExactly (Get-Address 1)
    }

    It 'RD-4 takes the run with the highest number, <Label>' -ForEach @(
        @{ Label = 'a newer red one'; Old = 'success'; New = 'failure'; Expected = 'Failed' }
        @{ Label = 'a newer green one'; Old = 'failure'; New = 'success'; Expected = 'Green' }
    ) {
        $older = New-Run -Number 9 -Conclusion $Old
        $newer = New-Run -Number 10 -Conclusion $New
        foreach ($runs in @(@($newer, $older), @($older, $newer))) {
            $state = Get-State $runs
            $state.State | Should -BeExactly $Expected
            $state.Url | Should -BeExactly (Get-Address 10)
        }
    }

    It 'S-1 is never Green for <Label>' -ForEach @(
        @{ Label = 'an empty answer'; Json = '' }
        @{ Label = 'an answer that is no JSON'; Json = 'busy' }
        @{ Label = 'a message'; Json = '{"message":"x"}' }
        @{ Label = 'an empty list'; Json = '[]' }
    ) {
        $null = Get-Command Get-SwBuildRunState -ErrorAction Stop
        $state = try { (Get-SwBuildRunState -Json $Json -Sha $script:Sha).State } catch { 'refused' }
        $state | Should -Not -Be 'Green'
    }
}
