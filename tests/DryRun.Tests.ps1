# Sweepr Windows - dry-run and accounting tests for uninstall and purge
# The functions are lifted out of the command scripts so no menu or prompt runs.

BeforeAll {
    $script:WindowsDir = Split-Path -Parent $PSScriptRoot
    $script:LibDir = Join-Path $script:WindowsDir "lib"
    . "$script:LibDir\core\base.ps1"
    . "$script:LibDir\core\log.ps1"
    . "$script:LibDir\core\ui.ps1"
    . "$script:LibDir\core\file_ops.ps1"

    function Import-ScriptFunction {
        param([string]$Script, [string[]]$Names)
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Script, [ref]$null, [ref]$null)
        foreach ($name in $Names) {
            $definition = $ast.Find({
                    param($node)
                    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name
                }, $true)
            if (-not $definition) { throw "$name not found in $Script" }
            . ([scriptblock]::Create($definition.Extent.Text))
            Set-Item -Path "function:script:$name" -Value (Get-Item "function:$name").ScriptBlock
        }
    }

    Import-ScriptFunction -Script (Join-Path $script:WindowsDir "bin\uninstall.ps1") -Names @(
        "Get-UninstallMethodDescription", "Uninstall-SelectedApps", "Test-SweeprStoreRemovalAllowed", "Invoke-SweeprUninstallProcess", "Get-SweeprProperty", "Get-NormalizedFolderPath",
        "Test-SweeprInstallContentFree", "Test-SweeprInstallFolder", "Get-SweeprInstallOwners", "Test-SweeprLeftoverOwnership", "Test-UninstallEntryGone", "Get-MsiProductCode", "Split-UninstallCommand", "Test-InnoUninstaller",
        "Test-NsisUninstaller", "Test-SteamClientUninstaller", "Get-UninstallLaunch"
    )
    # Dot-sourcing the purge command defines its functions (and loads lib\clean\projects.ps1); it runs nothing.
    . (Join-Path $script:WindowsDir "bin\purge.ps1")
    $script:AppCacheFile = Join-Path $TestDrive "no-cache.json"
}

AfterAll {
    Set-DryRunMode -Enabled $false
}

Describe "sw uninstall --dry-run" {
    BeforeEach {
        Set-DryRunMode -Enabled $true
        Reset-CleanupStats
        Mock Get-SweeprInstallOwners { @{ Complete = $true; Owners = @() } }
        Mock Invoke-SweeprUninstallProcess { throw "Uninstaller must not run in a dry run" }
        Mock Remove-AppxPackage { throw "Remove-AppxPackage must not run in a dry run" }
        Mock Test-SweeprStoreRemovalAllowed { $true }
    }

    It "Runs no uninstaller for MSI, EXE or Store apps" {
        $leftover = Join-Path $TestDrive "App Folder"
        New-Item -ItemType Directory -Path $leftover -Force | Out-Null
        Set-Content -Path (Join-Path $leftover "app.dll") -Value "x"
        $apps = @(
            [pscustomobject]@{ Name = "Msi App"; Source = "Registry"; UninstallString = "MsiExec.exe /X{11111111-2222-3333-4444-555555555555}"; InstallLocation = $leftover; PackageFullName = $null },
            [pscustomobject]@{ Name = "Exe App"; Source = "Registry"; UninstallString = "C:\Program Files\Exe App\uninstall.exe"; InstallLocation = $null; PackageFullName = $null },
            [pscustomobject]@{ Name = "Store App"; Source = "WindowsStore"; UninstallString = $null; InstallLocation = $null; PackageFullName = "Store.App_1.0_x64__abc" }
        )

        { Uninstall-SelectedApps -Apps $apps 6>$null } | Should -Not -Throw

        Should -Invoke Invoke-SweeprUninstallProcess -Times 0
        Should -Invoke Remove-AppxPackage -Times 0
        Test-Path (Join-Path $leftover "app.dll") | Should -BeTrue
    }

    It "Describes the MSI product code it would remove" {
        $app = [pscustomobject]@{ Source = "Registry"; UninstallString = "MsiExec.exe /X{11111111-2222-3333-4444-555555555555}" }
        Get-UninstallMethodDescription -App $app | Should -Be "msiexec /x {11111111-2222-3333-4444-555555555555}"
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
