# Sweepr - tests for what the program list means for the command in bin\uninstall.ps1: the text list and the JSON of --list,
# the hint about protected programs, an unavailable list, which runs write the size file and when no folder report follows.
#
# Seams used with Mock: Read-SwRegistryKey (a table of keys), Get-AppxPackage, the queries of the session, Write-Host,
# Write-SwDiagnosticLine, Format-SwUninstallRow, the console seams of the command and, for the runs, the functions that
# would uninstall. Nothing is started, removed or logged.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'bin', 'uninstall.ps1'))

    function script:Get-AppxPackage {
        [CmdletBinding()] param([Parameter(Position = 0)][string]$Name, [string]$Publisher, [switch]$AllUsers, [string]$User, $PackageTypeFilter, $Volume)
    }
    function script:Get-AppxPackageManifest {
        [CmdletBinding()] param([Parameter(Mandatory = $true, Position = 0)][string]$Package, [string]$User)
    }

    $script:RootPath = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    $script:WorkCounter = 0
    function script:New-Work {
        $script:WorkCounter++
        $path = Join-Path $TestDrive ('w' + $script:WorkCounter)
        [void][System.IO.Directory]::CreateDirectory($path)
        $path
    }
    function script:Add-App([string]$KeyName, [hashtable]$Extra = @{}, [string]$Hive = 'LocalMachine') {
        $values = [ordered]@{ DisplayName = $KeyName; UninstallString = ('C:\' + $KeyName + '\unins.exe'); EstimatedSize = 100; DisplayVersion = '1.0' }
        foreach ($name in $Extra.Keys) { $values[$name] = $Extra[$name] }
        $script:Entries[$Hive + '|' + $KeyName] = $values
    }
    function script:Read-Fake([string]$Hive, [string]$Path) {
        if ($Path -eq $script:RootPath) {
            $names = @($script:Entries.Keys | Where-Object { $_.StartsWith($Hive + '|') } | ForEach-Object { $_.Split('|')[1] })
            return [pscustomobject]@{ Values = @(); SubKeyNames = [string[]]$names }
        }
        if (-not $Path.StartsWith($script:RootPath + '\')) { return $null }
        $values = $script:Entries[$Hive + '|' + $Path.Substring($script:RootPath.Length + 1)]
        if ($null -eq $values) { return $null }
        $list = @()
        foreach ($name in $values.Keys) {
            $kind = 'String'
            if ($values[$name] -is [int]) { $kind = 'DWord' }
            $list += [pscustomobject]@{ Name = $name; Kind = $kind; Data = $values[$name] }
        }
        [pscustomobject]@{ Values = $list; SubKeyNames = [string[]]@() }
    }
    function script:Invoke-Main([switch]$DryRun, [switch]$List) {
        Invoke-SwUninstallMain -DryRun $DryRun.IsPresent -List $List.IsPresent -Rescan $false -DebugMode $false -ShowHelp $false
    }
    function script:Get-Lines { @($script:Lines | ForEach-Object { [regex]::Replace($_, "$([char]27)\[[0-9;]*[A-Za-z]", '') }) }
    function script:Get-AllText { ((@(Get-Lines) + @($script:Diagnostics)) -join "`n") }
    function script:Get-LineIndex([string]$Exact) {
        $lines = @(Get-Lines)
        for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i].TrimEnd() -ceq $Exact) { return $i } }
        -1
    }
    # The index of the line with this text, whatever its indentation.
    function script:Get-TextIndex([string]$Text) {
        $lines = @(Get-Lines)
        for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim() -ceq $Text) { return $i } }
        -1
    }
    function script:Get-CacheFile { Join-Path $script:Config.CachePath 'uninstall_sizes.json' }

    $script:T2 = 'Not listed: 1 protected (Windows components, Edge and WebView2, runtimes, drivers, programs Sweepr runs from)'
    $script:T3 = 'Some registry entries could not be read; the list may be incomplete.'
    $script:T4 = 'Store apps could not be listed.'
    $script:T5 = 'No programs found.'
    $script:T16 = 'run sw without administrator rights to remove this'
    $script:T28 = 'Sweepr could not determine the session type'
}

Describe 'Uninstall list' {
    BeforeEach {
        $script:Entries = [ordered]@{}
        $script:Lines = [System.Collections.Generic.List[string]]::new()
        $script:Diagnostics = [System.Collections.Generic.List[string]]::new()
        $script:Json = $false
        $script:Interactive = $true
        $script:ElevationType = 3
        $script:SwUninstallListJson = $null
        $script:Config = @{ ConfigPath = (Join-Path (New-Work) 'config'); CachePath = (Join-Path (New-Work) 'cache'); WhitelistFile = '' }
        $script:SavedDryRun = $env:SWEEPR_DRY_RUN
        $script:SavedNoLog = $env:SWEEPR_NO_OPLOG
        $env:SWEEPR_DRY_RUN = $null
        $env:SWEEPR_NO_OPLOG = '1'

        Mock Read-SwRegistryKey { Read-Fake -Hive $Hive -Path $Path }
        Mock Get-AppxPackage { }
        Mock Get-AppxPackageManifest { throw 'no manifest' }
        Mock Get-SwUninstallHostPaths { }
        Mock Get-SwUninstallTokenInfo { [pscustomobject]@{ ElevationType = $script:ElevationType; IsAdministrator = $false } }
        Mock Get-SwUninstallSystemFolder { Join-Path (Join-Path $TestDrive 'Windows') 'System32' }
        Mock Test-SwUninstallFolderName { 'Candidate' }
        Mock Measure-SwUninstallFolder { [pscustomobject]@{ Complete = $true; Bytes = [long]5000 } }

        Mock Write-Host { $script:Lines.Add([string]($Object -join ' ')) }
        Mock Write-SwDiagnosticLine { $script:Diagnostics.Add([string]$Message) }
        Mock Test-SwUninstallListAsJson { $script:Json }
        Mock Test-SwInteractiveOutput { $script:Interactive }
        Mock Test-SwOutputRedirected { $false }
        Mock Format-SwUninstallRow { 'ROW:' + $Program.Name }
        Mock Get-SwConsoleSize { [pscustomobject]@{ Width = 100; Height = 40 } }
        Mock Start-SwSpinner { }
        Mock Stop-SwSpinner { }
        Mock Read-Host { throw 'nothing may be asked' }
        Mock Clear-Host { }
        Mock Write-SwOperation { }
        Mock Read-SwUninstallKey { throw 'no key may be read' }
        Mock Clear-SwUninstallInputBuffer { }
        Mock Show-SwResultFrame { }
    }
    AfterEach {
        $env:SWEEPR_DRY_RUN = $script:SavedDryRun
        $env:SWEEPR_NO_OPLOG = $script:SavedNoLog
    }

    Context 'text list (UA-19)' {
        It 'UA-19 writes one row for each program behind four spaces, then the count, and exits 0' {
            Add-App 'Alpha' @{ EstimatedSize = 200 }
            Add-App 'Beta'
            Invoke-Main -List | Should -Be 0
            $first = Get-LineIndex '    ROW:Alpha'
            $second = Get-LineIndex '    ROW:Beta'
            $count = Get-TextIndex '2 programs'
            $first | Should -BeGreaterOrEqual 0
            $second | Should -BeGreaterThan $first
            $count | Should -BeGreaterThan $second
            $null -eq $script:SwUninstallListJson | Should -BeTrue
        }

        It 'UA-19 marks a program that cannot be selected and explains it below (<Want>)' -ForEach @(
            @{ Type = 2; Want = 'ElevatedByUac' }, @{ Type = 0; Want = 'Unknown' }
        ) {
            $script:ElevationType = $Type
            Add-App 'Machine' @{ EstimatedSize = 200 }
            Add-App 'User' -Hive 'CurrentUser'
            Invoke-Main -List | Should -Be 0
            Get-LineIndex '    ROW:Machine' | Should -BeGreaterOrEqual 0
            Get-LineIndex '[-] ROW:User' | Should -BeGreaterOrEqual 0
            $hint = $script:T16
            $other = $script:T28
            if ($Want -eq 'Unknown') { $hint = $script:T28; $other = $script:T16 }
            Get-TextIndex ('[-] ' + $hint) | Should -BeGreaterThan (Get-TextIndex '2 programs')
            Get-AllText | Should -Not -Match ([regex]::Escape($other))
        }

        It 'UA-19 writes no hint about selection when every program can be selected' {
            Add-App 'Machine'
            [void](Invoke-Main -List)
            Get-AllText | Should -Not -Match ([regex]::Escape($script:T16))
            Get-AllText | Should -Not -Match ([regex]::Escape($script:T28))
        }

        It 'UA-19 adds an indented folder or id line for programs that share name and version' {
            Add-App 'One' @{ DisplayName = 'Twin'; InstallLocation = 'D:\Tools\One'; EstimatedSize = 200 }
            Add-App 'Two' @{ DisplayName = 'Twin' }
            Add-App 'Solo' @{ InstallLocation = 'D:\Tools\Solo'; EstimatedSize = 50 }
            [void](Invoke-Main -List)
            $lines = @(Get-Lines)
            $rows = @(0..($lines.Count - 1) | Where-Object { $lines[$_].TrimEnd() -ceq '    ROW:Twin' })
            $rows.Count | Should -Be 2
            $lines[$rows[0] + 1] | Should -Match '^\s+D:\\Tools\\One\s*$'
            $lines[$rows[1] + 1] | Should -Match '^\s+registry:HKEY_LOCAL_MACHINE\\.+\\Uninstall\\Two\s*$'
            @($lines | Where-Object { $_ -match 'D:\\Tools\\Solo' }).Count | Should -Be 0
        }

        It 'UA-10 writes the line about protected programs (T-2)' {
            Add-App 'Alpha'
            Add-App 'Edge' @{ DisplayName = 'Microsoft Edge' }
            [void](Invoke-Main -List)
            Get-AllText | Should -Match ([regex]::Escape($script:T2))
        }

        It 'UA-10 writes no line about protected programs when there are none' {
            Add-App 'Alpha'
            [void](Invoke-Main -List)
            Get-AllText | Should -Not -Match 'Not listed:'
        }

        It 'UA-19 names what could not be read (T-3, T-4)' {
            Add-App 'Alpha'
            Mock Read-SwRegistryKey { if ($Hive -eq 'CurrentUser') { throw 'denied' } else { Read-Fake -Hive $Hive -Path $Path } }
            Mock Get-AppxPackage { throw 'store failed' }
            Invoke-Main -List | Should -Be 0
            Get-AllText | Should -Match ([regex]::Escape($script:T3))
            Get-AllText | Should -Match ([regex]::Escape($script:T4))
        }

        It 'UA-19 writes T-5 when there is no program and exits 0' {
            Invoke-Main -List | Should -Be 0
            Get-AllText | Should -Match ([regex]::Escape($script:T5))
        }

        It 'UA-19 starts nothing, asks nothing, keeps the screen and logs nothing' {
            Add-App 'Alpha'
            Mock Invoke-SwUninstallProgram { }
            Mock Start-SwUninstallStoreRemoval { }
            Mock Select-SwUninstallPrograms { }
            Invoke-Main -List | Should -Be 0
            Should -Invoke Invoke-SwUninstallProgram -Times 0 -Exactly
            Should -Invoke Start-SwUninstallStoreRemoval -Times 0 -Exactly
            Should -Invoke Select-SwUninstallPrograms -Times 0 -Exactly
            Should -Invoke Read-Host -Times 0 -Exactly
            Should -Invoke Read-SwUninstallKey -Times 0 -Exactly
            Should -Invoke Clear-Host -Times 0 -Exactly
            Should -Invoke Write-SwOperation -Times 0 -Exactly
        }
    }

    Context 'JSON list (UA-19)' {
        BeforeEach { $script:Json = $true }

        It 'UA-19 leaves a JSON array for the redirected output, writes nothing else to it and exits 0' {
            Add-App 'Alpha' @{ EstimatedSize = 200 }
            Add-App 'Edge' @{ DisplayName = 'Microsoft Edge' }
            Invoke-Main -List | Should -Be 0
            $parsed = [string]$script:SwUninstallListJson | ConvertFrom-Json
            @($parsed | ForEach-Object { $_.name }) | Should -Be @('Alpha')
            $script:SwUninstallListJson | Should -Not -Match 'Not listed'
            @($script:Lines).Count | Should -Be 0
        }

        It 'UA-19 leaves an empty array when there is no program' {
            Invoke-Main -List | Should -Be 0
            ([string]$script:SwUninstallListJson -replace '\s', '') | Should -BeExactly '[]'
        }

        It 'UA-19 writes the hints about unread sources as diagnostic lines only' {
            Add-App 'Alpha'
            Mock Read-SwRegistryKey { if ($Hive -eq 'CurrentUser') { throw 'denied' } else { Read-Fake -Hive $Hive -Path $Path } }
            Mock Get-AppxPackage { throw 'store failed' }
            Invoke-Main -List | Should -Be 0
            ($script:Diagnostics -join "`n") | Should -Match ([regex]::Escape($script:T3))
            ($script:Diagnostics -join "`n") | Should -Match ([regex]::Escape($script:T4))
            @($script:Lines).Count | Should -Be 0
        }
    }

    Context 'nothing readable (UA-3)' {
        BeforeEach {
            Mock Read-SwRegistryKey {
                if ($Hive -eq 'CurrentUser' -and $Path -like '*WOW6432Node*') { return $null }
                throw 'denied'
            }
            Mock Get-AppxPackage { throw 'store failed' }
            Mock Select-SwUninstallPrograms { }
        }

        It 'UA-3 exits 1 with T-3 and T-4 for the text list' {
            Invoke-Main -List | Should -Be 1
            Get-AllText | Should -Match ([regex]::Escape($script:T3))
            Get-AllText | Should -Match ([regex]::Escape($script:T4))
        }

        It 'UA-3 writes nothing to the redirected output and exits 1' {
            $script:Json = $true
            Invoke-Main -List | Should -Be 1
            $null -eq $script:SwUninstallListJson | Should -BeTrue
            @($script:Lines).Count | Should -Be 0
            ($script:Diagnostics -join "`n") | Should -Match ([regex]::Escape($script:T3))
            ($script:Diagnostics -join "`n") | Should -Match ([regex]::Escape($script:T4))
        }

        It 'UA-3 exits 1 without a selection in a run' {
            Invoke-Main | Should -Be 1
            Get-AllText | Should -Match ([regex]::Escape($script:T3))
            Get-AllText | Should -Match ([regex]::Escape($script:T4))
            Should -Invoke Select-SwUninstallPrograms -Times 0 -Exactly
        }
    }

    Context 'program list of the earlier version (UA-18)' {
        BeforeEach {
            # The file the earlier command kept its program list in. It names a program that is not
            # registered and gives the registered one another version and publisher.
            $entries = foreach ($name in 'Ghost Program', 'Alpha') {
                [ordered]@{ Name = $name; DisplayName = $name; Version = '77.7.7'; DisplayVersion = '77.7.7'; Publisher = 'Ghost Publisher'
                    InstallLocation = 'D:\Tools\Ghost'; UninstallString = 'D:\Tools\Ghost\unins.exe'; Source = 'Registry'; Type = 'Registry'
                    EstimatedSize = 999999; SizeKB = 999999; Size = '999 GB' }
            }
            [void][System.IO.Directory]::CreateDirectory($script:Config.CachePath)
            $script:OldList = Join-Path $script:Config.CachePath 'app_scan_cache_v6.json'
            [System.IO.File]::WriteAllText($script:OldList, (ConvertTo-Json -InputObject @($entries) -Depth 4), [System.Text.UTF8Encoding]::new($false))
            $script:OldBytes = [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($script:OldList))
            $script:Offered = [System.Collections.Generic.List[string]]::new()
            Mock Format-SwUninstallRow { 'ROW:' + $Program.Name + ' ' + $Program.Version + ' ' + $Program.Publisher }
            Mock Select-SwUninstallPrograms { foreach ($program in $Programs) { $script:Offered.Add($program.Name + ' ' + $program.Version + ' ' + $program.Publisher) } }
            Add-App 'Alpha'
        }

        It 'UA-18 takes nothing from it into the text list and leaves it as it is' {
            Invoke-Main -List | Should -Be 0
            Get-LineIndex '    ROW:Alpha 1.0' | Should -BeGreaterOrEqual 0
            Get-AllText | Should -Not -Match 'Ghost|77\.7\.7|999 GB'
            [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($script:OldList)) | Should -BeExactly $script:OldBytes
        }

        It 'UA-18 takes nothing from it into the JSON list and leaves it as it is' {
            $script:Json = $true
            Invoke-Main -List | Should -Be 0
            $parsed = [string]$script:SwUninstallListJson | ConvertFrom-Json
            @($parsed | ForEach-Object { $_.name }) | Should -Be @('Alpha')
            $script:SwUninstallListJson | Should -Not -Match 'Ghost|77\.7\.7|999 GB'
            [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($script:OldList)) | Should -BeExactly $script:OldBytes
        }

        It 'UA-18 takes nothing from it into the list to choose from (rescan=<_>) and leaves it as it is' -ForEach @($false, $true) {
            [void](Invoke-SwUninstallMain -DryRun $false -List $false -Rescan $_ -DebugMode $false -ShowHelp $false)
            @($script:Offered) | Should -Be @('Alpha 1.0 ')
            Get-AllText | Should -Not -Match 'Ghost|77\.7\.7'
            [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($script:OldList)) | Should -BeExactly $script:OldBytes
        }
    }

    Context 'writing the size file (UA-16)' {
        BeforeEach {
            $folder = Join-Path (New-Work) 'App'
            [void][System.IO.Directory]::CreateDirectory($folder)
            Add-App 'Alpha' @{ InstallLocation = $folder; EstimatedSize = 0 }
        }

        It 'UA-16 writes the size file for --list' {
            Invoke-Main -List | Should -Be 0
            [System.IO.File]::Exists((Get-CacheFile)) | Should -BeTrue
        }

        It 'UA-16 writes no size file for --list with --dry-run' {
            Invoke-Main -List -DryRun | Should -Be 0
            [System.IO.File]::Exists((Get-CacheFile)) | Should -BeFalse
        }

        It 'UA-16 writes no size file for a preview without a console' {
            $script:Interactive = $false
            Invoke-Main -DryRun | Should -Be 0
            [System.IO.File]::Exists((Get-CacheFile)) | Should -BeFalse
        }

        It 'UA-16 writes no size file for a run without a console' {
            $script:Interactive = $false
            Invoke-Main | Should -Be 1
            [System.IO.File]::Exists((Get-CacheFile)) | Should -BeFalse
        }
    }

    Context 'folder report after a run (UB-18)' {
        BeforeEach {
            Add-App 'Alpha'
            $script:Ran = $false
            $script:RunResult = 'Removed'
            $script:CtrlCAfterRun = $false
            Mock Select-SwUninstallPrograms { $Programs }
            Mock Read-Host { 'y' }
            Mock Get-SwUninstallLaunch { [pscustomobject]@{ FilePath = 'C:\Alpha\unins.exe'; Arguments = ''; Kind = 'registered'; HandsOff = $false } }
            Mock Get-SwUninstallProcessTable { [pscustomobject]@{ ProcessId = 1; ParentProcessId = 0; CreationDate = [datetime]::Now; Name = 'idle'; ExecutablePath = $null } }
            Mock Invoke-SwUninstallProgram {
                $script:Ran = $true
                $stop = $null
                if (@('TimedOut', 'Cancelled', 'Unproven') -contains $script:RunResult) { $stop = $script:RunResult }
                [pscustomobject]@{ Result = $script:RunResult; Detail = $script:RunResult; ExitCode = 0; RestartNeeded = $false; StopReason = $stop; Launch = $ExpectedLaunch }
            }
            Mock Set-SwUninstallCtrlCInput { }
            Mock Test-SwUninstallCtrlCPressed { $script:Ran -and $script:CtrlCAfterRun }
            Mock Get-SwUninstallFolderReport { }
        }

        It 'UB-18 asks for the folder report after a removed program' {
            Invoke-Main | Should -Be 0
            Should -Invoke Invoke-SwUninstallProgram -Times 1 -Exactly
            Should -Invoke Get-SwUninstallFolderReport -Times 1 -Exactly
        }

        It 'UB-18 does not ask for the folder report after <_>' -ForEach @('TimedOut', 'Cancelled', 'Unproven') {
            $script:RunResult = $_
            Invoke-Main | Should -Be 1
            Should -Invoke Invoke-SwUninstallProgram -Times 1 -Exactly
            Should -Invoke Get-SwUninstallFolderReport -Times 0 -Exactly
        }

        It 'UB-18 does not ask for the folder report after Ctrl+C between two programs' {
            Add-App 'Beta'
            $script:CtrlCAfterRun = $true
            Invoke-Main | Should -Be 1
            Should -Invoke Invoke-SwUninstallProgram -Times 1 -Exactly
            Should -Invoke Get-SwUninstallFolderReport -Times 0 -Exactly
        }

        It 'UB-18 does not ask for the folder report after Ctrl+C behind the last program' {
            $script:CtrlCAfterRun = $true
            Invoke-Main | Should -Be 0
            Should -Invoke Invoke-SwUninstallProgram -Times 1 -Exactly
            Should -Invoke Get-SwUninstallFolderReport -Times 0 -Exactly
        }
    }
}
