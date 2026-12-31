# Sweepr - tests for Invoke-SwUninstallMain of bin\uninstall.ps1: help, the order of the options, the dry-run
# state, the runs that change nothing, --list, the exit codes and unexpected errors.
#
# Rule numbers in the test names (UC-, UA-, S-) number the rules and safety invariants of the uninstall command.
# The inventory, the menu, the removal and the console are replaced; nothing is read from the machine or started.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'bin', 'uninstall.ps1'))

    $script:ProtectedText = 'Not listed: 3 protected (Windows components, Edge and WebView2, runtimes, drivers, programs Sweepr runs from)'
    $script:RegistryText = 'Some registry entries could not be read; the list may be incomplete.'
    $script:StoreText = 'Store apps could not be listed.'

    function script:New-TestProgram([string]$Name, [hashtable]$Set = @{}) {
        $key = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\' + $Name
        $program = [pscustomobject]@{
            Id = 'registry:' + $key; Name = $Name; Version = '1.0'; Publisher = 'Contoso'; PublisherDisplay = $null
            Source = 'Registry'; InstallLocation = $null; SizeBytes = [long]1048576; RegistryKey = $key; KeyName = $Name
            UninstallString = 'C:\Tools\' + $Name + '\uninstall.exe'; QuietUninstallString = $null; WindowsInstaller = $false; PackageFullName = $null
            MergedKeys = @($key); Selectable = $true; OwnsFolder = $false
        }
        foreach ($field in $Set.Keys) { $program.$field = $Set[$field] }
        $program
    }
    function script:New-TestInventory([object[]]$Programs = @(), [hashtable]$Set = @{}) {
        $inventory = [pscustomobject]@{ Programs = @($Programs); ProtectedCount = 0; RegistryComplete = $true; StoreComplete = $true; Available = $true; SessionType = 'Normal' }
        foreach ($field in $Set.Keys) { $inventory.$field = $Set[$field] }
        $inventory
    }
    function script:New-TestResult([string]$Result = 'Removed', $StopReason = $null) {
        [pscustomobject]@{ Result = $Result; Detail = 'detail of ' + $Result; ExitCode = 0; RestartNeeded = $false; StopReason = $StopReason; Launch = $null }
    }
    function script:Get-TestText { ($script:Lines -join "`n") -replace "$([char]27)\[[0-9;]*[A-Za-z]", '' }
    function script:Add-TestLine($Text) { $script:Lines.Add([string]$Text) }
    function script:Invoke-TestMain([hashtable]$Options = @{}) { @(Invoke-SwUninstallMain @Options) }
}

Describe 'Invoke-SwUninstallMain' {
    BeforeEach {
        $script:SavedEnv = $env:SWEEPR_DRY_RUN
        $env:SWEEPR_DRY_RUN = $null
        $script:SavedState = $script:SweeprDryRunMode
        $script:SweeprDryRunMode = $false
        $script:SwUninstallListJson = $null
        $script:Lines = New-Object System.Collections.Generic.List[string]
        $script:Diagnostics = New-Object System.Collections.Generic.List[string]
        $script:ErrorLines = New-Object System.Collections.Generic.List[string]
        $script:Frames = New-Object System.Collections.Generic.List[object]
        $script:Events = New-Object System.Collections.Generic.List[string]
        $script:Programs = @((New-TestProgram 'Contoso Editor'), (New-TestProgram 'Fabrikam Viewer'))
        $script:Inventory = New-TestInventory $script:Programs
        $script:Selection = @($script:Programs[0])
        $script:Interactive = $true
        $script:Redirected = $false
        $script:AsJson = $false
        $script:Answer = 'y'
        $script:ResultName = 'Removed'
        $script:StateSeen = @{}

        Mock Get-SwUninstallInventory {
            $script:Events.Add('inventory')
            $script:StateSeen['inventory'] = Test-SwDryRunMode
            $script:Inventory
        }
        Mock Select-SwUninstallPrograms {
            $script:Events.Add('select')
            $script:NoticesSeen = @($Notices)
            $script:Selection
        }
        Mock Get-SwUninstallLaunch {
            [pscustomobject]@{ FilePath = 'C:\Tools\' + $Program.Name + '\uninstall.exe'; Arguments = '/S'; Kind = 'nsis'; HandsOff = $false }
        }
        Mock Invoke-SwUninstallProgram {
            $script:Events.Add('invoke:' + $Program.Name)
            $script:StateSeen['invoke'] = Test-SwDryRunMode
            New-TestResult $script:ResultName
        }
        Mock Get-SwUninstallFolderReport { $script:StateSeen['report'] = Test-SwDryRunMode }
        Mock Get-SwUninstallProcessTable { [pscustomobject]@{ ProcessId = 4 }; [pscustomobject]@{ ProcessId = 8 } }
        Mock Test-SwUninstallStoreEligibility { 'Eligible' }
        Mock Invoke-SwUninstallProcess { throw 'nothing is started in this test' }
        Mock Start-SwUninstallNativeProcess { throw 'nothing is started in this test' }
        Mock Start-SwUninstallStoreRemoval { throw 'nothing is removed in this test' }
        Mock Write-SwOperation { $script:Events.Add('log') }
        Mock Test-SwInteractiveOutput { $script:Interactive }
        Mock Test-SwOutputRedirected { $script:Redirected }
        Mock Test-SwUninstallListAsJson { $script:AsJson }
        Mock ConvertTo-SwUninstallListJson { $script:JsonPrograms = @($Programs); '[json]' }
        Mock Read-SwUninstallKey { throw 'no key is given in this test' }
        Mock Clear-SwUninstallInputBuffer { }
        Mock Set-SwUninstallCtrlCInput { $script:CtrlCState = $Enabled }
        Mock Test-SwUninstallCtrlCPressed { $false }
        Mock Read-Host {
            $script:Events.Add('read')
            $script:StateSeen['read'] = Test-SwDryRunMode
            $script:Answer
        }
        Mock Clear-Host { $script:Events.Add('clear-host') }
        Mock Start-SwSpinner { $script:Events.Add('spinner') }
        Mock Stop-SwSpinner { $script:Events.Add('spinner-stop') }
        Mock Write-Host { Add-TestLine $Object }
        Mock Write-SwInfo { Add-TestLine $Message }
        Mock Write-SwSuccess { Add-TestLine $Message }
        Mock Write-SwWarning { Add-TestLine $Message }
        Mock Write-SwDryRun { Add-TestLine $Message }
        Mock Write-SwError { Add-TestLine $Message; $script:ErrorLines.Add([string]$Message) }
        Mock Write-SwDiagnosticLine { Add-TestLine $Message; $script:Diagnostics.Add([string]$Message) }
        Mock Show-SwResultFrame {
            $script:StateSeen['frame'] = Test-SwDryRunMode
            $script:Frames.Add([pscustomobject]@{ Heading = $Heading; Details = @($Details) })
        }
        Mock Get-SwConsoleSize { @{ Width = 80; Height = 24 } }
        Mock Enable-SwDebugMode { $script:Events.Add('debug') }
    }
    AfterEach {
        $env:SWEEPR_DRY_RUN = $script:SavedEnv
        $script:SweeprDryRunMode = $script:SavedState
    }

    Context 'help' {
        It 'UC-2 writes the help with its fixed texts and reads nothing' {
            $env:SWEEPR_DRY_RUN = 'yes'
            $code = Invoke-TestMain @{ ShowHelp = $true; List = $true; DryRun = $true }
            $code | Should -Be @(0)
            Should -Invoke Get-SwUninstallInventory -Times 0 -Exactly
            $env:SWEEPR_DRY_RUN | Should -BeExactly 'yes'
            $text = (Get-TestText) -replace '\s+', ' '
            foreach ($part in 'sw uninstall', '--dry-run', '--list', '--rescan', '--debug', '--help', 'does not delete or move folders',
                'Windows components', 'Edge and WebView2', 'runtimes', 'drivers') {
                $text | Should -Match ([regex]::Escape($part))
            }
        }

        It 'UC-2 turns debug mode on before anything else' {
            $null = Invoke-TestMain @{ DebugMode = $true; DryRun = $true }
            $script:Events[0] | Should -BeExactly 'debug'
        }
    }

    Context 'dry-run state and environment' {
        It 'UC-3 has the dry-run state on during the search, the question, the folder report and the summary, off during the removal' {
            $code = Invoke-TestMain
            $code | Should -Be @(0)
            $script:StateSeen['inventory'] | Should -BeTrue
            $script:StateSeen['read'] | Should -BeTrue
            $script:StateSeen['invoke'] | Should -BeFalse
            $script:StateSeen['report'] | Should -BeTrue
            $script:StateSeen['frame'] | Should -BeTrue
            Test-SwDryRunMode | Should -BeTrue
        }

        It 'SWEEPR_DRY_RUN "<Value>" makes the run a preview and becomes 1' -TestCases @(
            @{ Value = '1' }, @{ Value = 'true' }, @{ Value = 'no' }, @{ Value = ' 1 ' }
        ) {
            $env:SWEEPR_DRY_RUN = $Value
            $code = Invoke-TestMain
            $code | Should -Be @(0)
            $env:SWEEPR_DRY_RUN | Should -BeExactly '1'
            Should -Invoke Invoke-SwUninstallProgram -Times 0 -Exactly
            Should -Invoke Read-Host -Times 0 -Exactly
        }

        It 'SWEEPR_DRY_RUN "<Value>" leaves a real run, which sets 0' -TestCases @(
            @{ Value = '' }, @{ Value = '0' }, @{ Value = ' 0 ' }
        ) {
            $env:SWEEPR_DRY_RUN = $Value
            $null = Invoke-TestMain
            Should -Invoke Invoke-SwUninstallProgram -Times 1 -Exactly
            $env:SWEEPR_DRY_RUN | Should -BeExactly '0'
        }

        It 'sets SWEEPR_DRY_RUN to 1 without a console' {
            $script:Interactive = $false
            $null = Invoke-TestMain
            $env:SWEEPR_DRY_RUN | Should -BeExactly '1'
        }

        It 'leaves SWEEPR_DRY_RUN as it is for --list' {
            $env:SWEEPR_DRY_RUN = 'yes'
            $null = Invoke-TestMain @{ List = $true }
            $env:SWEEPR_DRY_RUN | Should -BeExactly 'yes'
        }

        It 'UC-3 lets the inventory write its size cache: <Label>' -TestCases @(
            @{ Label = 'yes in a real run'; Options = @{}; Variable = $null; Interactive = $true; NoWrite = $false }
            @{ Label = 'not with --dry-run'; Options = @{ DryRun = $true }; Variable = $null; Interactive = $true; NoWrite = $true }
            @{ Label = 'not with SWEEPR_DRY_RUN'; Options = @{}; Variable = '1'; Interactive = $true; NoWrite = $true }
            @{ Label = 'not without a console'; Options = @{}; Variable = $null; Interactive = $false; NoWrite = $true }
            @{ Label = 'yes with --list'; Options = @{ List = $true }; Variable = $null; Interactive = $false; NoWrite = $false }
            @{ Label = 'not with --list --dry-run'; Options = @{ List = $true; DryRun = $true }; Variable = $null; Interactive = $true; NoWrite = $true }
            @{ Label = 'not with --list and SWEEPR_DRY_RUN'; Options = @{ List = $true }; Variable = '1'; Interactive = $true; NoWrite = $true }
        ) {
            $env:SWEEPR_DRY_RUN = $Variable
            $script:Interactive = $Interactive
            $script:Expected = $NoWrite
            $null = Invoke-TestMain $Options
            Should -Invoke Get-SwUninstallInventory -Times 1 -Exactly
            Should -Invoke Get-SwUninstallInventory -Times 1 -Exactly -ParameterFilter { [bool]$NoCacheWrite -eq $script:Expected }
        }

        It 'passes --rescan on to the inventory: <Rescan>' -TestCases @(@{ Rescan = $true }, @{ Rescan = $false }) {
            $script:Expected = $Rescan
            $null = Invoke-TestMain @{ Rescan = $Rescan }
            Should -Invoke Get-SwUninstallInventory -Times 1 -Exactly -ParameterFilter { [bool]$Rescan -eq $script:Expected }
        }
    }

    Context 'runs that change nothing' {
        It 'S-3 UC-3 previews the selection with a console, asks nothing and exits 0' {
            $code = Invoke-TestMain @{ DryRun = $true }
            $code | Should -Be @(0)
            Should -Invoke Select-SwUninstallPrograms -Times 1 -Exactly
            Should -Invoke Read-Host -Times 0 -Exactly
            Should -Invoke Invoke-SwUninstallProgram -Times 0 -Exactly
            Should -Invoke Write-SwOperation -Times 0 -Exactly
            Should -Invoke Get-SwUninstallFolderReport -Times 0 -Exactly
            (Get-TestText) | Should -Match 'Contoso Editor'
            (Get-TestText) | Should -Not -Match 'Fabrikam Viewer'
        }

        It 'S-3 UC-3 previews every program without a console and reads no key' {
            $script:Interactive = $false
            $code = Invoke-TestMain @{ DryRun = $true }
            $code | Should -Be @(0)
            Should -Invoke Select-SwUninstallPrograms -Times 0 -Exactly
            Should -Invoke Read-SwUninstallKey -Times 0 -Exactly
            Should -Invoke Read-Host -Times 0 -Exactly
            Should -Invoke Invoke-SwUninstallProgram -Times 0 -Exactly
            (Get-TestText) | Should -Match 'Contoso Editor'
            (Get-TestText) | Should -Match 'Fabrikam Viewer'
            $script:Frames[0].Details | Should -Contain 'Would uninstall: 2'
        }

        It 'S-3 UC-3 lists without a console, names what is missing and exits 1' {
            $script:Interactive = $false
            $script:AsJson = $true
            $code = Invoke-TestMain
            $code | Should -Be @(1)
            $script:SwUninstallListJson | Should -BeNullOrEmpty
            Should -Invoke Select-SwUninstallPrograms -Times 0 -Exactly
            Should -Invoke Read-Host -Times 0 -Exactly
            Should -Invoke Invoke-SwUninstallProgram -Times 0 -Exactly
            (Get-TestText) | Should -Match 'Contoso Editor'
            (Get-TestText) | Should -Match 'Fabrikam Viewer'
            (Get-TestText) | Should -Match 'needs an interactive console to uninstall'
        }

        It 'UC-3 sends the missing console to the diagnostic channel when the output is redirected' {
            $script:Interactive = $false
            $script:Redirected = $true
            $null = Invoke-TestMain
            @($script:Diagnostics | Where-Object { $_ -match 'needs an interactive console to uninstall' }).Count | Should -Be 1
        }

        It 'exits 1 without a console also when nothing is found' {
            $script:Interactive = $false
            $script:Inventory = New-TestInventory
            (Invoke-TestMain) | Should -Be @(1)
        }

        It 'S-3 <Label> ends with exit 0 and starts nothing' -TestCases @(
            @{ Label = 'an empty selection'; Selected = $false; Answer = 'y'; Text = 'Nothing selected.' }
            @{ Label = 'the answer n'; Selected = $true; Answer = 'n'; Text = 'Cancelled.' }
        ) {
            if (-not $Selected) { $script:Selection = @() }
            $script:Answer = $Answer
            $code = Invoke-TestMain
            $code | Should -Be @(0)
            (Get-TestText) | Should -Match ([regex]::Escape($Text))
            Should -Invoke Invoke-SwUninstallProgram -Times 0 -Exactly
            Should -Invoke Write-SwOperation -Times 0 -Exactly
            Test-SwDryRunMode | Should -BeTrue
        }
    }

    Context 'no programs' {
        It 'UC-4 exits <Code> with "No programs found." when <Label>' -TestCases @(
            @{ Label = 'all was read'; Registry = $true; Store = $true; Options = @{}; Interactive = $true; Code = 0 }
            @{ Label = 'the registry is incomplete'; Registry = $false; Store = $true; Options = @{}; Interactive = $true; Code = 1 }
            @{ Label = 'the Store is incomplete'; Registry = $true; Store = $false; Options = @{}; Interactive = $true; Code = 1 }
            @{ Label = 'all was read, preview'; Registry = $true; Store = $true; Options = @{ DryRun = $true }; Interactive = $false; Code = 0 }
            @{ Label = 'the Store is incomplete, preview'; Registry = $true; Store = $false; Options = @{ DryRun = $true }; Interactive = $true; Code = 1 }
            @{ Label = 'the registry is incomplete, preview without a console'; Registry = $false; Store = $true; Options = @{ DryRun = $true }; Interactive = $false; Code = 1 }
        ) {
            $script:Interactive = $Interactive
            $script:Inventory = New-TestInventory @() @{ RegistryComplete = $Registry; StoreComplete = $Store; ProtectedCount = 3 }
            $code = Invoke-TestMain $Options
            $code | Should -Be @($Code)
            $text = Get-TestText
            $text | Should -Match 'No programs found\.'
            $text | Should -Match ([regex]::Escape($script:ProtectedText))
            if (-not $Registry) { $text | Should -Match ([regex]::Escape($script:RegistryText)) }
            if (-not $Store) { $text | Should -Match ([regex]::Escape($script:StoreText)) }
            Should -Invoke Select-SwUninstallPrograms -Times 0 -Exactly
        }

        It 'UA-3 exits 1 without a menu when neither the registry nor the Store can be read' {
            $script:Inventory = New-TestInventory @() @{ RegistryComplete = $false; StoreComplete = $false; Available = $false }
            $code = Invoke-TestMain
            $code | Should -Be @(1)
            (Get-TestText) | Should -Match ([regex]::Escape($script:RegistryText))
            (Get-TestText) | Should -Match ([regex]::Escape($script:StoreText))
            Should -Invoke Select-SwUninstallPrograms -Times 0 -Exactly
        }

        It 'UA-3 writes no JSON when neither source can be read' {
            $script:AsJson = $true
            $script:Inventory = New-TestInventory @() @{ RegistryComplete = $false; StoreComplete = $false; Available = $false }
            $code = Invoke-TestMain @{ List = $true }
            $code | Should -Be @(1)
            $script:SwUninstallListJson | Should -BeNullOrEmpty
        }
    }

    Context 'the menu' {
        It 'UC-4 shows the spinner during the search and stops it' {
            $null = Invoke-TestMain
            $at = $script:Events.IndexOf('inventory')
            $script:Events.IndexOf('spinner') | Should -BeGreaterThan -1
            $script:Events.IndexOf('spinner') | Should -BeLessThan $at
            $script:Events.IndexOf('spinner-stop') | Should -BeLessThan $script:Events.IndexOf('select')
        }

        It 'UC-4 hands the notices about incomplete sources to the menu' {
            $script:Inventory = New-TestInventory $script:Programs @{ RegistryComplete = $false; StoreComplete = $false; ProtectedCount = 3; SessionType = 'ElevatedByUac' }
            $null = Invoke-TestMain
            $script:NoticesSeen | Should -Contain $script:RegistryText
            $script:NoticesSeen | Should -Contain $script:StoreText
            Should -Invoke Select-SwUninstallPrograms -Times 1 -Exactly -ParameterFilter {
                @($Programs).Count -eq 2 -and $ProtectedCount -eq 3 -and $SessionType -ceq 'ElevatedByUac'
            }
        }
    }

    Context '--list' {
        It 'S-3 UA-19 writes the text list, starts nothing and asks nothing' {
            $code = Invoke-TestMain @{ List = $true }
            $code | Should -Be @(0)
            Should -Invoke Select-SwUninstallPrograms -Times 0 -Exactly
            Should -Invoke Read-Host -Times 0 -Exactly
            Should -Invoke Read-SwUninstallKey -Times 0 -Exactly
            Should -Invoke Clear-Host -Times 0 -Exactly
            Should -Invoke Invoke-SwUninstallProgram -Times 0 -Exactly
            Should -Invoke Write-SwOperation -Times 0 -Exactly
            $script:SwUninstallListJson | Should -BeNullOrEmpty
        }

        It 'UC-2 lists instead of showing a menu when --dry-run is given too' {
            $code = Invoke-TestMain @{ List = $true; DryRun = $true }
            $code | Should -Be @(0)
            Should -Invoke Select-SwUninstallPrograms -Times 0 -Exactly
            Should -Invoke Show-SwResultFrame -Times 0 -Exactly
            (Get-TestText) | Should -Match 'Fabrikam Viewer'
        }

        It 'UA-19 writes one row per program with its prefix, the count and the hints' {
            $locked = New-TestProgram 'Northwind Sync' @{ Selectable = $false }
            $script:Inventory = New-TestInventory @($script:Programs[0], $locked) @{ ProtectedCount = 3; SessionType = 'ElevatedByUac' }
            $null = Invoke-TestMain @{ List = $true }
            $lines = @($script:Lines | ForEach-Object { $_ -replace "$([char]27)\[[0-9;]*[A-Za-z]", '' })
            $lines | Should -Contain ('    ' + (Format-SwUninstallRow -Program $script:Programs[0] -Width 80))
            $lines | Should -Contain ('[-] ' + (Format-SwUninstallRow -Program $locked -Width 80))
            (Get-TestText) | Should -Match '(?m)^\s*2 programs\s*$'
            @($lines | Where-Object { $_ -match '^\[-\] .*run sw without administrator rights to remove this' }).Count | Should -Be 1
            (Get-TestText) | Should -Match ([regex]::Escape($script:ProtectedText))
        }

        It 'UA-19 names folder or id below programs that share name and version' {
            $first = New-TestProgram 'Contoso Editor' @{ InstallLocation = 'C:\Tools\EditorA' }
            $second = New-TestProgram 'Contoso Editor' @{ Id = 'registry:second-entry'; InstallLocation = $null }
            $script:Inventory = New-TestInventory @($first, $second)
            $null = Invoke-TestMain @{ List = $true }
            @($script:Lines | Where-Object { $_ -match '^\s+C:\\Tools\\EditorA\s*$' }).Count | Should -Be 1
            @($script:Lines | Where-Object { $_ -match '^\s+registry:second-entry\s*$' }).Count | Should -Be 1
        }

        It 'UA-19 adds no hint about administrator rights when all can be selected' {
            $null = Invoke-TestMain @{ List = $true }
            (Get-TestText) | Should -Not -Match '\[-\]'
            (Get-TestText) | Should -Not -Match 'Not listed'
        }

        It 'UA-19 names what could not be read and exits 0' {
            $script:Inventory = New-TestInventory @() @{ RegistryComplete = $false; StoreComplete = $false }
            $code = Invoke-TestMain @{ List = $true }
            $code | Should -Be @(0)
            (Get-TestText) | Should -Match 'No programs found\.'
            (Get-TestText) | Should -Match ([regex]::Escape($script:RegistryText))
            (Get-TestText) | Should -Match ([regex]::Escape($script:StoreText))
        }

        It 'S-3 leaves the JSON text for the script head and writes nothing else to the host' {
            $script:AsJson = $true
            $script:Redirected = $true
            $script:Inventory = New-TestInventory $script:Programs @{ RegistryComplete = $false; ProtectedCount = 3 }
            $code = Invoke-TestMain @{ List = $true }
            $code | Should -Be @(0)
            $script:SwUninstallListJson | Should -BeExactly '[json]'
            @($script:JsonPrograms).Count | Should -Be 2
            Should -Invoke Write-Host -Times 0 -Exactly
            Should -Invoke Start-SwSpinner -Times 0 -Exactly
            $script:Diagnostics | Should -Contain $script:RegistryText
            (Get-TestText) | Should -Not -Match 'Not listed'
        }

        It 'makes a JSON text for an empty list' {
            $script:AsJson = $true
            $script:Inventory = New-TestInventory
            $code = Invoke-TestMain @{ List = $true }
            $code | Should -Be @(0)
            $script:SwUninstallListJson | Should -BeExactly '[json]'
        }
    }

    Context 'exit codes after a run' {
        It 'exits 0 when the program is <Result>' -TestCases @(@{ Result = 'Removed' }, @{ Result = 'AlreadyRemoved' }) {
            $script:ResultName = $Result
            (Invoke-TestMain) | Should -Be @(0)
        }

        It 'exits 1 when the program is <Result>' -TestCases @(
            @{ Result = 'StillInstalled' }, @{ Result = 'Failed' }, @{ Result = 'Unproven' }, @{ Result = 'TimedOut' },
            @{ Result = 'Cancelled' }, @{ Result = 'Skipped' }
        ) {
            $script:ResultName = $Result
            (Invoke-TestMain) | Should -Be @(1)
        }

        It 'exits 1 when one of two programs is not removed' {
            $script:Selection = $script:Programs
            Mock Invoke-SwUninstallProgram {
                if ($Program.Name -eq 'Contoso Editor') { return New-TestResult 'StillInstalled' }
                New-TestResult 'Removed'
            }
            (Invoke-TestMain) | Should -Be @(1)
        }
    }

    Context 'unexpected errors' {
        It 'UC-15 gives 1 with one error line when the search fails, and never throws' {
            Mock Get-SwUninstallInventory { throw ('search failed' + [char]27 + '[2J') }
            $code = @(Invoke-SwUninstallMain)
            $code | Should -Be @(1)
            $script:ErrorLines.Count + @($script:Diagnostics | Where-Object { $_ -match 'search failed' }).Count | Should -Be 1
            (Get-TestText) | Should -Match 'search failed'
            ($script:Lines -join '') | Should -Not -Match ([string][char]27 + '\[2J')
            Test-SwDryRunMode | Should -BeTrue
        }

        It 'UC-15 gives 1 and no JSON when the list fails' {
            $script:AsJson = $true
            Mock ConvertTo-SwUninstallListJson { throw 'conversion failed' }
            $code = @(Invoke-SwUninstallMain -List $true)
            $code | Should -Be @(1)
            $script:SwUninstallListJson | Should -BeNullOrEmpty
            Should -Invoke Write-Host -Times 0 -Exactly
        }

        It 'UC-15 restores the dry-run state and Ctrl+C when something fails after the removal' {
            Mock Get-SwUninstallFolderReport { throw 'report failed' }
            $code = @(Invoke-SwUninstallMain)
            $code | Should -Be @(1)
            Test-SwDryRunMode | Should -BeTrue
            $script:CtrlCState | Should -BeFalse
        }

        It 'UC-15 gives 1 when the menu fails' {
            Mock Select-SwUninstallPrograms { throw 'menu failed' }
            (Invoke-TestMain) | Should -Be @(1)
            Should -Invoke Invoke-SwUninstallProgram -Times 0 -Exactly
            Test-SwDryRunMode | Should -BeTrue
        }
    }
}
