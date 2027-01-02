# Sweepr - tests for the section runner of clean (Invoke-SweeprCleanSections in lib\clean\preview.ps1):
# which sections run, in which order and with which limits.
#
# The runner is the real one. Only the section functions and the administrator query are replaced; each
# replacement notes its call, so nothing is looked up or removed.

BeforeDiscovery {
    $script:RunCases = @(
        foreach ($system in $false, $true) {
            foreach ($media in $false, $true) {
                foreach ($shaders in $false, $true) {
                    foreach ($admin in $false, $true) {
                        @{ System = $system; Media = $media; Shaders = $shaders; Admin = $admin }
                    }
                }
            }
        }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'clean', 'preview.ps1'))

    function script:Get-ExpectedCalls([bool]$System, [bool]$Media, [bool]$Shaders, [bool]$Admin) {
        'User essentials, temp 7, logs 7'
        'Browser caches'
        if ($Shaders) { 'GPU shader caches' }
        'Application caches'
        'Developer tools'
        if ($Media) { 'Applications, game media older than 90' } else { 'Applications' }
        if ($System -and $Admin) { 'System cleanup' }
    }
}

Describe 'Clean section runner' {
    BeforeEach {
        $script:Calls = New-Object System.Collections.Generic.List[string]
        $script:IsAdmin = $false

        Mock Invoke-SwUserCleanup { $script:Calls.Add("User essentials, temp $TempDaysOld, logs $LogDaysOld") }
        Mock Clear-SwBrowserCaches { $script:Calls.Add('Browser caches') }
        Mock Clear-SwGpuShaderCaches { $script:Calls.Add('GPU shader caches') }
        Mock Clear-SwAppCaches { $script:Calls.Add('Application caches') }
        Mock Invoke-SwDevCleanup { $script:Calls.Add('Developer tools') }
        Mock Invoke-SwAppCleanup {
            if ($IncludeGameMedia) { $script:Calls.Add("Applications, game media older than $GameMediaDaysOld") }
            else { $script:Calls.Add('Applications') }
        }
        Mock Invoke-SwSystemCleanup { $script:Calls.Add('System cleanup') }
        Mock Test-SwAdmin { $script:IsAdmin }
    }

    It 'CL-13 runs every other section once and in the fixed order without switches' {
        Invoke-SweeprCleanSections
        @($script:Calls) | Should -Be @(
            'User essentials, temp 7, logs 7'
            'Browser caches'
            'Application caches'
            'Developer tools'
            'Applications'
        )
    }

    It 'CL-13 runs the sections for system=<System> gamemedia=<Media> shaders=<Shaders> admin=<Admin>' -ForEach $script:RunCases {
        $script:IsAdmin = $Admin
        Invoke-SweeprCleanSections -IncludeSystem $System -IncludeGameMedia $Media -IncludeGpuShaders $Shaders
        @($script:Calls) | Should -Be @(Get-ExpectedCalls -System $System -Media $Media -Shaders $Shaders -Admin $Admin)
    }
}
