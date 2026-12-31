# Sweepr Windows - dry-run and accounting tests for uninstall and purge
# The command scripts are dot-sourced, so no menu or prompt runs.

BeforeAll {
    $script:WindowsDir = Split-Path -Parent $PSScriptRoot
    $script:LibDir = Join-Path $script:WindowsDir "lib"
    . "$script:LibDir\core\base.ps1"
    . "$script:LibDir\core\log.ps1"
    . "$script:LibDir\core\ui.ps1"
    . "$script:LibDir\core\file_ops.ps1"

    # Dot-sourcing a command defines its functions and loads its modules; it runs nothing.
    . (Join-Path (Join-Path $script:WindowsDir "bin") "uninstall.ps1")
    . (Join-Path (Join-Path $script:WindowsDir "bin") "purge.ps1")
}

AfterAll {
    Set-DryRunMode -Enabled $false
}

Describe "Uninstall preview" {
    BeforeEach {
        $script:SavedDryRun = $env:SWEEPR_DRY_RUN
        $script:SavedTerminal = $env:WT_SESSION
        $env:WT_SESSION = $null
        $script:Shown = New-Object System.Collections.Generic.List[string]
        $script:Frame = @()
        $script:AppFolder = Join-Path $TestDrive "App Folder"
        $script:SystemFolder = Join-Path $TestDrive "system"
        foreach ($folder in $script:AppFolder, $script:SystemFolder) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
        $script:Uninstaller = Join-Path $script:AppFolder "uninstall.exe"
        [IO.File]::WriteAllText($script:Uninstaller, "x")
        [IO.File]::WriteAllText((Join-Path $script:SystemFolder "msiexec.exe"), "x")

        function New-PreviewProgram {
            param([string]$Name, [hashtable]$Set)
            $program = [pscustomobject]@{
                Id = "registry:$Name"; Name = $Name; Version = "1.0"; Publisher = "Contoso"; PublisherDisplay = $null; Source = "Registry"
                InstallLocation = $null; SizeBytes = [long]1024; RegistryKey = "HKEY_LOCAL_MACHINE\SOFTWARE\Test\$Name"; KeyName = $Name
                UninstallString = $null; QuietUninstallString = $null; WindowsInstaller = $false; PackageFullName = $null
                MergedKeys = @("HKEY_LOCAL_MACHINE\SOFTWARE\Test\$Name"); Selectable = $true; OwnsFolder = $false
            }
            foreach ($field in $Set.Keys) { $program.$field = $Set[$field] }
            $program
        }
        $script:Programs = @(
            (New-PreviewProgram "Msi App" @{ UninstallString = "MsiExec.exe /X{11111111-2222-3333-4444-555555555555}"; InstallLocation = $script:AppFolder }),
            (New-PreviewProgram "Exe App" @{ UninstallString = "`"$($script:Uninstaller)`" --remove" }),
            (New-PreviewProgram "Store App" @{ Source = "WindowsStore"; PackageFullName = "Store.App_1.0_x64__abc"; RegistryKey = $null; MergedKeys = @() })
        )

        Mock Get-SwUninstallInventory {
            [pscustomobject]@{ Programs = $script:Programs; ProtectedCount = 0; RegistryComplete = $true; StoreComplete = $true; Available = $true; SessionType = "Normal" }
        }
        Mock Get-SwUninstallSystemFolder { $script:SystemFolder }
        Mock Test-SwUninstallFixedDrive { $true }
        Mock Test-SwUninstallStoreEligibility { "Eligible" }
        Mock Test-SwInteractiveOutput { $false }
        Mock Start-SwUninstallNativeProcess { throw "No program may start in a dry run" }
        Mock Start-SwUninstallStoreRemoval { throw "No package may be removed in a dry run" }
        Mock Write-SwOperation { }
        Mock Read-Host { throw "A dry run asks nothing" }
        Mock Start-SwSpinner { }
        Mock Stop-SwSpinner { }
        Mock Write-Host { $script:Shown.Add([string]$Object) }
        Mock Write-SwError { $script:Shown.Add([string]$Message) }
        Mock Show-SwResultFrame { $script:Frame = @($Details) }
    }

    AfterEach {
        $env:SWEEPR_DRY_RUN = $script:SavedDryRun
        $env:WT_SESSION = $script:SavedTerminal
    }

    It "Starts no uninstaller for MSI, EXE or Store apps" {
        Invoke-SwUninstallMain -DryRun $true | Should -Be 0

        $script:Frame | Should -Contain "Would uninstall: 3"
        Should -Invoke Start-SwUninstallNativeProcess -Times 0 -Exactly
        Should -Invoke Start-SwUninstallStoreRemoval -Times 0 -Exactly
        Should -Invoke Write-SwOperation -Times 0 -Exactly
        Test-Path -LiteralPath $script:Uninstaller | Should -BeTrue
    }

    It "Shows the command for MSI, EXE and Store apps" {
        Invoke-SwUninstallMain -DryRun $true | Should -Be 0

        $text = $script:Shown -join "`n"
        $text | Should -Match ([regex]::Escape("msiexec.exe /x {11111111-2222-3333-4444-555555555555} "))
        $text | Should -Match ([regex]::Escape("$($script:Uninstaller) --remove"))
        $text | Should -Match ([regex]::Escape("Remove-AppxPackage -Package Store.App_1.0_x64__abc"))
    }

    It "Refuses to start a program or remove a package while the dry-run state is on" {
        Set-SwDryRunMode -Enabled $true
        { Invoke-SwUninstallProcess -FilePath $script:Uninstaller -Arguments "" } | Should -Throw "*dry run*"
        (Invoke-SwUninstallProgram -Program $script:Programs[1] -ExpectedLaunch $null).Result | Should -Be "Preview"
        (Remove-SwUninstallStorePackage -PackageFullName "Store.App_1.0_x64__abc" -Name "Store App").Status | Should -Be "Preview"
    }
}

Describe "sw purge accounting" {
    It "Counts each removed artifact's size once" {
        # The identity of a path is a substitute object, as on every host other than Windows; the drive of
        # the test folder counts as a fixed local drive.
        Mock Get-SwPathSnapshot { if ([IO.Directory]::Exists($Path) -or [IO.File]::Exists($Path)) { [pscustomobject]@{ Path = $Path } } }
        Mock Test-SwPathSnapshot { $null -ne $Snapshot -and ([IO.Directory]::Exists([string]$Snapshot.Path) -or [IO.File]::Exists([string]$Snapshot.Path)) }
        Mock Get-SwPurgeDriveType { 'Fixed' }
        $root = Join-Path $TestDrive "accounting"
        $projectPath = Join-Path $root "project"
        $artifact = Join-Path $projectPath "node_modules"
        New-Item -ItemType Directory -Path $artifact -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $projectPath "package.json") -Value "{}"
        [IO.File]::WriteAllBytes((Join-Path $artifact "index.js"), (New-Object byte[] 8192))
        $preview = Get-SwPurgePreview -SearchPaths @($root)
        $chosen = @($preview.Projects | ForEach-Object { $_.Artifacts })
        $chosen.Count | Should -Be 1
        $chosen[0].SizeBytes | Should -Be 8192

        Set-SwDryRunMode -Enabled $false
        try { Remove-SwPurgeArtifacts -Artifacts $chosen -Projects @($preview.Projects) 6>$null }
        finally { Set-SwDryRunMode -Enabled $true }

        Test-Path -LiteralPath $artifact | Should -BeFalse
        (Get-SwCleanupStats).TotalSizeKB | Should -Be 8
        (Get-SwCleanupStats).FilesCleaned | Should -Be 1
    }
}
