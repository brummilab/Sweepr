# Only entrypoint functions run here; all maintenance work is mocked.
BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    # The command script defines Invoke-SwCleanMain and Start-SwCleanRun; dot-sourcing it runs nothing.
    . (Join-Path $script:Root 'bin\clean.ps1')
    $script:SavedGuard = $script:SweeprCleanPathGuard
    # The option handling of sw optimize, taken from its script; the run itself is a stand-in.
    $optimizeAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Root 'bin\optimize.ps1'), [ref]$null, [ref]$null)
    $definition = $optimizeAst.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-SwOptimizeMain' }, $true)
    . ([scriptblock]::Create($definition.Extent.Text))
    Set-Item -Path function:script:Invoke-SwOptimizeMain -Value (Get-Item function:Invoke-SwOptimizeMain).ScriptBlock
    function script:Start-SwOptimizeRun { param([bool]$IsDryRun) throw 'Start-SwOptimizeRun must be mocked' }
}
Describe 'Environment dry-run at command entrypoints' {
    BeforeEach {
        $script:SavedDryRun=$env:SWEEPR_DRY_RUN
        $DebugMode=$false; $ShowHelp=$false; $Whitelist=$false; $System=$false; $GameMedia=$false; $GpuShaders=$false
        $script:Icons=@{DryRun='preview'}
        Mock Clear-Host {}
    }
    AfterEach { $env:SWEEPR_DRY_RUN=$script:SavedDryRun }
    AfterAll { $script:SweeprCleanPathGuard = $script:SavedGuard }
    It 'Keeps environment-only clean in preview mode' {
        $DryRun=$false; $env:SWEEPR_DRY_RUN='1'
        Mock Start-SwCleanRun {}
        Invoke-SwCleanMain -DryRun $DryRun -GpuShaders $GpuShaders
        Should -Invoke Start-SwCleanRun -Times 1 -Exactly -ParameterFilter { $IsDryRun }
        $env:SWEEPR_DRY_RUN | Should -Be '1'
    }
    It 'Keeps explicit clean preview when the environment says zero' {
        $DryRun=$true; $env:SWEEPR_DRY_RUN='0'
        Mock Start-SwCleanRun {}
        Invoke-SwCleanMain -DryRun $DryRun -GpuShaders $GpuShaders
        Should -Invoke Start-SwCleanRun -Times 1 -Exactly -ParameterFilter { $IsDryRun }
    }
    It 'Keeps ordinary clean outside preview' {
        $DryRun=$false; $env:SWEEPR_DRY_RUN=$null
        Mock Start-SwCleanRun {}
        Invoke-SwCleanMain -DryRun $DryRun -GpuShaders $GpuShaders
        Should -Invoke Start-SwCleanRun -Times 1 -Exactly -ParameterFilter { -not $IsDryRun }
    }
    It 'Passes GPU shader caches through only when asked' {
        $DryRun=$true; $env:SWEEPR_DRY_RUN=$null
        Mock Start-SwCleanRun {}
        Invoke-SwCleanMain -DryRun $DryRun -GpuShaders $GpuShaders
        Should -Invoke Start-SwCleanRun -Times 1 -Exactly -ParameterFilter { -not $IncludeGpuShaders }
        $GpuShaders=$true
        Invoke-SwCleanMain -DryRun $DryRun -GpuShaders $GpuShaders
        Should -Invoke Start-SwCleanRun -Times 1 -Exactly -ParameterFilter { $IncludeGpuShaders }
    }
    It 'Keeps environment-only optimize in preview mode' {
        $DryRun=$false; $env:SWEEPR_DRY_RUN='1'
        Mock Start-SwOptimizeRun { 0 }
        $code = Invoke-SwOptimizeMain -DryRun $DryRun -DebugMode $false -ShowHelp $false
        $code | Should -Be 0
        Should -Invoke Start-SwOptimizeRun -Times 1 -Exactly -ParameterFilter { $IsDryRun -eq $true }
        $env:SWEEPR_DRY_RUN | Should -Be '1'
    }
    It 'Keeps ordinary optimize outside preview when the environment says zero' {
        $DryRun=$false; $env:SWEEPR_DRY_RUN='0'
        Mock Start-SwOptimizeRun { 0 }
        $null = Invoke-SwOptimizeMain -DryRun $DryRun -DebugMode $false -ShowHelp $false
        Should -Invoke Start-SwOptimizeRun -Times 1 -Exactly -ParameterFilter { $IsDryRun -eq $false }
    }
}
Describe 'GPU shader caches wait for --gpu-shaders' {
    BeforeAll { $script:SavedDryRunMode = Test-SwDryRunMode }
    AfterAll {
        $script:SweeprCleanPathGuard = $script:SavedGuard
        Set-SwDryRunMode -Enabled $script:SavedDryRunMode
    }
    BeforeEach {
        Mock Clear-Host {}
        Mock Test-SwOutputRedirected { $false }
        Mock Get-SwWindowsVersion { @{ Name = 'Windows' } }
        Mock Show-SwCleanSummary {}
        Mock Clear-SwGpuShaderCaches {}
        Mock Invoke-SwUserCleanup {}
        Mock Clear-SwBrowserCaches {}
        Mock Clear-SwAppCaches {}
        Mock Invoke-SwDevCleanup {}
        Mock Invoke-SwAppCleanup {}
    }
    It 'Skips them in an ordinary clean and keeps the other sections' {
        Start-SwCleanRun -IsDryRun $false -IncludeSystem $false -IncludeGameMedia $false -IncludeGpuShaders $false 6>$null
        Should -Invoke Clear-SwGpuShaderCaches -Times 0 -Exactly
        Should -Invoke Invoke-SwUserCleanup -Times 1 -Exactly
        Should -Invoke Clear-SwAppCaches -Times 1 -Exactly
    }
    It 'Cleans them when asked' {
        Start-SwCleanRun -IsDryRun $false -IncludeSystem $false -IncludeGameMedia $false -IncludeGpuShaders $true 6>$null
        Should -Invoke Clear-SwGpuShaderCaches -Times 1 -Exactly
    }
}
