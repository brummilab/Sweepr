# Sweepr - tests for the removal of Store apps in lib\uninstall\removal.ps1 (Remove-SwUninstallStorePackage,
# Start-SwUninstallStoreRemoval and Invoke-SwUninstallProgram for a package).
#
# Rule numbers in the test names (UB-, S-) number the rules and safety invariants of the uninstall command.
# The package queries and the removal are replaced; no package is touched.

BeforeDiscovery {
    $script:HostIsWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'removal.ps1'))

    # Hosts without the Appx module get functions with the same parameters, so that Mock can replace them.
    if (-not (Get-Command -Name Get-AppxPackage -ErrorAction SilentlyContinue)) {
        function script:Get-AppxPackage { param([string]$Name, [string]$Publisher, [switch]$AllUsers, [string]$User, $PackageTypeFilter) }
    }
    if (-not (Get-Command -Name Get-AppxPackageManifest -ErrorAction SilentlyContinue)) {
        function script:Get-AppxPackageManifest { param([string]$Package, [string]$User) }
    }

    $script:Package = 'Contoso.Notes_1.2.0.0_x64__0123456789abc'

    function script:New-TestPackageObject {
        [pscustomobject]@{ Name = 'Contoso.Notes'; PackageFullName = $script:Package; Version = '1.2.0.0'; InstallLocation = $null
            Publisher = 'CN=Contoso'; IsFramework = $false; IsResourcePackage = $false; IsBundle = $false; SignatureKind = 'Store'; NonRemovable = $false }
    }
    # The object of a started removal: completed after Seconds, with the given error message.
    function script:New-TestRemoval([double]$Seconds = 0, $ErrorText = $null) {
        $removal = [pscustomobject]@{ Error = $ErrorText; DoneAt = [datetime]::Now.AddSeconds($Seconds) }
        $removal | Add-Member -MemberType ScriptProperty -Name IsCompleted -Value { [datetime]::Now -ge $this.DoneAt }
        $removal | Add-Member -MemberType ScriptMethod -Name Stop -Value { $script:Stopped++ }
        $removal | Add-Member -MemberType ScriptMethod -Name Dispose -Value { }
        $removal
    }
    function script:New-TestStoreProgram {
        [pscustomobject]@{
            Id = 'package:' + $script:Package; Name = 'Contoso Notes'; Version = '1.2.0.0'; Publisher = 'CN=Contoso'; PublisherDisplay = 'Contoso'
            Source = 'WindowsStore'; InstallLocation = $script:Location; SizeBytes = $null; RegistryKey = $null; KeyName = $null
            UninstallString = $null; QuietUninstallString = $null; WindowsInstaller = $false; PackageFullName = $script:Package
            MergedKeys = @(); Selectable = $true; OwnsFolder = $false
        }
    }
    function script:Get-TestActions { @($script:Ops | ForEach-Object { $_.Action }) -join ',' }
    function script:Remove-TestPackage([hashtable]$Extra = @{}) {
        $splat = @{ PackageFullName = $script:Package; Name = 'Contoso Notes' }
        foreach ($key in $Extra.Keys) { $splat[$key] = $Extra[$key] }
        Remove-SwUninstallStorePackage @splat
    }
}

Describe 'Store apps' {
    BeforeEach {
        $script:Location = [System.IO.Path]::Combine([string]$TestDrive, 'WindowsApps', 'Contoso.Notes')
        $script:Present = $true
        $script:Readable = $true
        $script:After = @{ Present = $false; Readable = $true; Error = $null; Seconds = 0 }
        $script:Removals = 0
        $script:Stopped = 0
        $script:Ops = New-Object System.Collections.Generic.List[object]
        $script:SavedTimeout = $script:SwUninstallTimeoutMilliseconds
        $script:SweeprDryRunMode = $false

        Mock Test-SwUninstallStoreEligibility {
            if (-not $script:Readable) { return 'Ineligible' }
            if ($script:Present) { return 'Eligible' }
            return 'Gone'
        }
        Mock Get-SwUninstallStorePackages {
            $packages = @()
            if ($script:Present -and $script:Readable) { $packages = @(New-TestPackageObject) }
            [pscustomobject]@{ Packages = $packages; Complete = $script:Readable }
        }
        Mock Get-AppxPackage {
            if (-not $script:Readable) { throw 'the package list cannot be read' }
            if ($script:Present) { New-TestPackageObject }
        }
        Mock Get-AppxPackageManifest { throw 'no manifest in this test' }
        Mock Start-SwUninstallStoreRemoval {
            $script:Removals++
            $script:Present = $script:After.Present
            $script:Readable = $script:After.Readable
            New-TestRemoval -Seconds $script:After.Seconds -ErrorText $script:After.Error
        }
        Mock Write-SwOperation { $script:Ops.Add([pscustomobject]@{ Action = $Action; Path = $Path; Detail = $Detail; Removals = $script:Removals }) }
        Mock Test-SwUninstallCtrlCPressed { $false }
        Mock Get-SwUninstallSessionType { 'Normal' }
        Mock Get-SwUninstallEntryState { 'Unknown' }
    }
    AfterEach {
        $script:SwUninstallTimeoutMilliseconds = $script:SavedTimeout
        $script:SweeprDryRunMode = $true
    }

    Context 'Remove-SwUninstallStorePackage' {
        It 'UB-15 gives <Status> without a start when the package is <Eligibility>' -TestCases @(
            @{ Eligibility = 'Gone'; Status = 'AlreadyRemoved' }
            @{ Eligibility = 'Ineligible'; Status = 'Ineligible' }
        ) {
            $script:Answer = $Eligibility
            Mock Test-SwUninstallStoreEligibility { $script:Answer }
            (Remove-TestPackage).Status | Should -BeExactly $Status
            Should -Invoke Start-SwUninstallStoreRemoval -Times 0 -Exactly
            $script:Ops.Count | Should -Be 0
        }

        It 'S-2 UB-15 gives Preview in the dry-run state without a start and a log line' {
            $script:SweeprDryRunMode = $true
            (Remove-TestPackage).Status | Should -BeExactly 'Preview'
            Should -Invoke Start-SwUninstallStoreRemoval -Times 0 -Exactly
            $script:Ops.Count | Should -Be 0
        }

        It 'S-2 UB-15 counts an unknown dry-run state as a dry run' {
            $script:SweeprDryRunMode = $null
            (Remove-TestPackage).Status | Should -BeExactly 'Preview'
            Should -Invoke Start-SwUninstallStoreRemoval -Times 0 -Exactly
        }

        It 'UB-15 writes STARTED with the display name and the package before the one start' {
            $null = Remove-TestPackage
            Get-TestActions | Should -BeExactly 'STARTED'
            $script:Ops[0].Path | Should -BeExactly 'Contoso Notes'
            $script:Ops[0].Detail | Should -BeExactly ('uninstall started; package ' + $script:Package)
            $script:Ops[0].Removals | Should -Be 0
            Should -Invoke Start-SwUninstallStoreRemoval -Times 1 -Exactly -ParameterFilter { $PackageFullName -ceq $script:Package }
        }

        It 'UB-15 gives <Status> when afterwards <Label>' -TestCases @(
            @{ Status = 'Removed'; Label = 'the package is gone'; Present = $false; Readable = $true; Message = $null }
            @{ Status = 'Removed'; Label = 'the package is gone although the removal reported an error'; Present = $false; Readable = $true; Message = 'some error' }
            @{ Status = 'StillInstalled'; Label = 'the package is there without an error'; Present = $true; Readable = $true; Message = $null }
            @{ Status = 'Failed'; Label = 'the package is there with an error'; Present = $true; Readable = $true; Message = 'deployment failed' }
            @{ Status = 'Unknown'; Label = 'the packages cannot be read'; Present = $true; Readable = $false; Message = $null }
        ) {
            $script:After = @{ Present = $Present; Readable = $Readable; Error = $Message; Seconds = 0 }
            $result = Remove-TestPackage
            $result.Status | Should -BeExactly $Status
            if ($Status -eq 'Failed') { $result.Message | Should -BeExactly 'deployment failed' }
        }

        It 'UB-15 waits until the removal is completed and calls OnWait meanwhile' {
            $script:After.Seconds = 2.5
            $script:Calls = 0
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            $result = Remove-TestPackage @{ OnWait = { $script:Calls++ } }
            $result.Status | Should -BeExactly 'Removed'
            $watch.Elapsed.TotalSeconds | Should -BeGreaterOrEqual 2.3
            $script:Calls | Should -BeGreaterThan 0
        }

        It 'UB-12 UB-15 calls OnWait by position with the elapsed time and an empty name list for a package' {
            $script:After.Seconds = 2.5
            $script:Seen = New-Object System.Collections.ArrayList
            $result = Remove-TestPackage @{ OnWait = { param($First, $Second) $null = $script:Seen.Add(@{ Time = $First; Names = $Second; Extra = $args.Count }) } }
            $result.Status | Should -BeExactly 'Removed'
            $script:Seen.Count | Should -BeGreaterThan 0
            foreach ($call in $script:Seen) {
                $call.Extra | Should -Be 0
                $call.Time -is [timespan] | Should -BeTrue
                $call.Time.TotalSeconds | Should -BeGreaterThan 0
                $call.Time.TotalSeconds | Should -BeLessThan 30
                $call.Names -is [string[]] | Should -BeTrue
                $call.Names.Count | Should -Be 0
            }
        }

        It 'UB-15 gives TimedOut at the limit and does not stop the removal' {
            $script:After.Seconds = 60
            $script:After.Present = $true
            $script:SwUninstallTimeoutMilliseconds = 1200
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            (Remove-TestPackage).Status | Should -BeExactly 'TimedOut'
            $watch.Elapsed.TotalSeconds | Should -BeLessThan 10
            $script:Stopped | Should -Be 0
        }

        It 'UB-15 gives Cancelled on Ctrl+C and does not stop the removal' {
            $script:After.Seconds = 60
            $script:After.Present = $true
            Mock Test-SwUninstallCtrlCPressed { $true }
            (Remove-TestPackage).Status | Should -BeExactly 'Cancelled'
            $script:Stopped | Should -Be 0
        }
    }

    Context 'Invoke-SwUninstallProgram for a package' {
        It 'UB-15 maps <Status> to <Result> (stop reason "<Reason>")' -TestCases @(
            @{ Status = 'Removed'; Result = 'Removed'; Reason = ''; Action = 'UNINSTALLED'; Text = 'Store package removed' }
            @{ Status = 'AlreadyRemoved'; Result = 'AlreadyRemoved'; Reason = ''; Action = 'SKIPPED'; Text = 'already removed' }
            @{ Status = 'Ineligible'; Result = 'Skipped'; Reason = ''; Action = 'SKIPPED'; Text = 'Store package no longer eligible' }
            @{ Status = 'StillInstalled'; Result = 'StillInstalled'; Reason = ''; Action = 'FAILED'; Text = 'still installed' }
            @{ Status = 'Failed'; Result = 'Failed'; Reason = ''; Action = 'FAILED'; Text = 'deployment failed' }
            @{ Status = 'Unknown'; Result = 'Unproven'; Reason = 'Unproven'; Action = 'FAILED'; Text = 'end of removal not confirmed' }
            @{ Status = 'TimedOut'; Result = 'TimedOut'; Reason = 'TimedOut'; Action = 'FAILED'; Text = 'timed out after 30 minutes, uninstaller still running' }
            @{ Status = 'Cancelled'; Result = 'Cancelled'; Reason = 'Cancelled'; Action = 'FAILED'; Text = 'stopped by Ctrl+C, uninstaller still running' }
        ) {
            $script:Answer = $Status
            Mock Remove-SwUninstallStorePackage { [pscustomobject]@{ Status = $script:Answer; Message = 'deployment failed' } }
            $answer = Invoke-SwUninstallProgram -Program (New-TestStoreProgram)
            $answer.Result | Should -BeExactly $Result
            [string]$answer.StopReason | Should -BeExactly $Reason
            Get-TestActions | Should -BeExactly $Action
            $script:Ops[0].Path | Should -BeExactly 'Contoso Notes'
            $answer.Detail | Should -BeExactly $Text
            $script:Ops[0].Detail | Should -BeExactly ($Text + '; location ' + $script:Location + '; package ' + $script:Package)
        }

        It 'UB-15 gives "still installed" without an exit code for a package that stays' {
            $script:After.Present = $true
            $answer = Invoke-SwUninstallProgram -Program (New-TestStoreProgram)
            $answer.Result | Should -BeExactly 'StillInstalled'
            $answer.Detail | Should -BeExactly 'still installed'
            $answer.ExitCode | Should -BeNullOrEmpty
            Get-TestActions | Should -BeExactly 'STARTED,FAILED'
            $script:Ops[1].Detail | Should -BeExactly ('still installed; location ' + $script:Location + '; package ' + $script:Package)
        }

        It 'UB-12 UB-15 passes OnWait on to the removal of a package' {
            Mock Remove-SwUninstallStorePackage {
                if ($OnWait) { & $OnWait ([timespan]::FromSeconds(3)) ([string[]]@()) }
                [pscustomobject]@{ Status = 'Removed'; Message = $null }
            }
            $script:Seen = New-Object System.Collections.ArrayList
            $null = Invoke-SwUninstallProgram -Program (New-TestStoreProgram) -OnWait { param($First, $Second) $null = $script:Seen.Add(@{ Time = $First; Names = $Second }) }
            $script:Seen.Count | Should -Be 1
            $script:Seen[0].Time | Should -Be ([timespan]::FromSeconds(3))
            $script:Seen[0].Names -is [string[]] | Should -BeTrue
            $script:Seen[0].Names.Count | Should -Be 0
        }

        It 'UB-15 writes exactly one STARTED and one result line for an eligible package' {
            $result = Invoke-SwUninstallProgram -Program (New-TestStoreProgram)
            $result.Result | Should -BeExactly 'Removed'
            Get-TestActions | Should -BeExactly 'STARTED,UNINSTALLED'
            $script:Removals | Should -Be 1
            Should -Invoke Get-SwUninstallEntryState -Times 0 -Exactly
        }

        It 'UB-15 writes no STARTED line for a package that is <Label>' -TestCases @(
            @{ Label = 'gone'; Present = $false; Readable = $true }
            @{ Label = 'not eligible'; Present = $true; Readable = $false }
        ) {
            $script:Present = $Present
            $script:Readable = $Readable
            $null = Invoke-SwUninstallProgram -Program (New-TestStoreProgram)
            Get-TestActions | Should -BeExactly 'SKIPPED'
            $script:Removals | Should -Be 0
        }

        It 'S-2 UB-8 does nothing for a package in the dry-run state' {
            $script:SweeprDryRunMode = $true
            (Invoke-SwUninstallProgram -Program (New-TestStoreProgram)).Result | Should -BeExactly 'Preview'
            $script:Removals | Should -Be 0
            $script:Ops.Count | Should -Be 0
        }

        It 'S-4 UB-8 skips a package that is not selectable' {
            $program = New-TestStoreProgram
            $program.Selectable = $false
            (Invoke-SwUninstallProgram -Program $program).Result | Should -BeExactly 'Skipped'
            $script:Removals | Should -Be 0
        }
    }
}

Describe 'Start-SwUninstallStoreRemoval' {
    BeforeEach { $script:SweeprDryRunMode = $false }
    AfterEach { $script:SweeprDryRunMode = $true }

    It 'S-2 throws in the dry-run state before a runspace is made (state <Label>)' -TestCases @(
        @{ Label = 'on'; State = $true }
        @{ Label = 'unknown'; State = $null }
    ) {
        $script:SweeprDryRunMode = $State
        $before = @(Get-Runspace).Count
        { Start-SwUninstallStoreRemoval -PackageFullName $script:Package } | Should -Throw
        @(Get-Runspace).Count | Should -Be $before
    }

    # Only where the Appx module does not exist: there the removal fails without touching anything.
    It 'UB-15 gives an object that completes and carries the message of the failed removal' -Skip:$script:HostIsWindows {
        $removal = Start-SwUninstallStoreRemoval -PackageFullName $script:Package
        $end = [datetime]::Now.AddSeconds(30)
        while (-not $removal.IsCompleted -and [datetime]::Now -lt $end) { Start-Sleep -Milliseconds 100 }
        $removal.IsCompleted | Should -BeTrue
        $removal.Error | Should -Match 'Remove-AppxPackage'
    }
}
