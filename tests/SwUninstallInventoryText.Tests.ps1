# Sweepr - tests for the text and interface side of lib\uninstall\inventory.ps1: the JSON of the program list, the cleaning
# of text from data and the shape of the module when it is loaded.
#
# Platform notes:
#   - No test needs real Windows. Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:Replaced = @(0x00, 0x07, 0x09, 0x0A, 0x0D, 0x1B, 0x1F, 0x7F, 0x80, 0x9B, 0x9F, 0x200B, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
        0x2066, 0x2067, 0x2068, 0x2069, 0xFEFF) | ForEach-Object { @{ Code = $_; Hex = ('{0:X4}' -f $_) } }
    $script:Kept = @(0x20, 0x7E, 0xA0, 0xE9, 0x200A, 0x200C, 0x2029, 0x202F, 0x2065, 0x206A, 0x4E2D, 0xFF21) | ForEach-Object { @{ Code = $_; Hex = ('{0:X4}' -f $_) } }
    $script:Functions = @(
        @{ Name = 'Get-SwUninstallRegistryEntries'; Parameters = @() }
        @{ Name = 'Get-SwUninstallOtherUserEntries'; Parameters = @() }
        @{ Name = 'Get-SwUninstallServicePaths'; Parameters = @() }
        @{ Name = 'Get-SwUninstallStorePackages'; Parameters = @() }
        @{ Name = 'Get-SwUninstallTokenInfo'; Parameters = @() }
        @{ Name = 'Get-SwUninstallSessionType'; Parameters = @() }
        @{ Name = 'Get-SwUninstallProcessTable'; Parameters = @() }
        @{ Name = 'Get-SwUninstallHostPaths'; Parameters = @() }
        @{ Name = 'Get-SwUninstallSystemFolder'; Parameters = @() }
        @{ Name = 'Test-SwUninstallFixedDrive'; Parameters = @('Path') }
        @{ Name = 'Get-SwUninstallInventory'; Parameters = @('Rescan', 'NoCacheWrite') }
        @{ Name = 'Measure-SwUninstallFolder'; Parameters = @('Path', 'TimeoutSeconds') }
        @{ Name = 'Split-SwUninstallCommand'; Parameters = @('Command') }
        @{ Name = 'Get-SwUninstallEntryState'; Parameters = @('KeyPath') }
        @{ Name = 'Test-SwUninstallStoreEligibility'; Parameters = @('PackageFullName') }
        @{ Name = 'ConvertTo-SwUninstallListJson'; Parameters = @('Programs') }
        @{ Name = 'ConvertTo-SwUninstallText'; Parameters = @('Text') }
        @{ Name = 'Test-SwUninstallFolderName'; Parameters = @('Path') }
        @{ Name = 'Get-SwUninstallOwnership'; Parameters = @() }
        @{ Name = 'Get-SwUninstallUserFolders'; Parameters = @() }
        @{ Name = 'Get-SwUninstallFolderReport'; Parameters = @('Outcomes') }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:InventoryScript = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'inventory.ps1')
    . $script:InventoryScript
    $script:Pwsh = (Get-Process -Id $PID).Path
    $script:KeyRoot = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'

    function script:New-Program {
        param([string]$Name = 'Contoso Editor', [string]$Source = 'Registry', $Version = '1.0', $Publisher = 'Contoso', $Location = 'C:\Tools\Contoso', $Size = 2097152, [bool]$Selectable = $true)
        $id = 'registry:' + $script:KeyRoot + '\Contoso'
        if ($Source -eq 'WindowsStore') { $id = 'package:Contoso.App_1.0_x64__abc' }
        [pscustomobject]@{ Id = $id; Name = $Name; Version = $Version; Publisher = $Publisher; PublisherDisplay = $null; Source = $Source
            InstallLocation = $Location; SizeBytes = $Size; RegistryKey = $null; KeyName = 'Contoso'; UninstallString = $null; QuietUninstallString = $null
            WindowsInstaller = $false; PackageFullName = $null; MergedKeys = @(); Selectable = $Selectable; OwnsFolder = $false }
    }
    function script:ConvertFrom-List([string]$Json) {
        # Assigned first: Windows PowerShell 5.1 gives a JSON array as one object.
        $parsed = $Json | ConvertFrom-Json
        @($parsed)
    }
}

Describe 'Uninstall inventory: JSON list' {
    It 'UA-19 gives an empty array for an empty list' {
        $json = ConvertTo-SwUninstallListJson -Programs @()
        $json -is [string] | Should -BeTrue
        ($json -replace '\s', '') | Should -BeExactly '[]'
    }

    It 'UA-19 gives an array also for one program' {
        $json = ConvertTo-SwUninstallListJson -Programs @(New-Program)
        $json.Trim().StartsWith('[') | Should -BeTrue
        $json.Trim().EndsWith(']') | Should -BeTrue
        @(ConvertFrom-List $json).Count | Should -Be 1
    }

    It 'UA-19 writes exactly the nine keys in order' {
        $item = @(ConvertFrom-List (ConvertTo-SwUninstallListJson -Programs @(New-Program)))[0]
        @($item.PSObject.Properties.Name) -join ',' | Should -BeExactly 'name,id,source,version,publisher,path,size,size_bytes,selectable'
    }

    It 'UA-19 writes the values of a registry program' {
        $item = @(ConvertFrom-List (ConvertTo-SwUninstallListJson -Programs @(New-Program)))[0]
        $item.name | Should -BeExactly 'Contoso Editor'
        $item.id | Should -BeExactly ('registry:' + $script:KeyRoot + '\Contoso')
        $item.source | Should -BeExactly 'Registry'
        $item.version | Should -BeExactly '1.0'
        $item.publisher | Should -BeExactly 'Contoso'
        $item.path | Should -BeExactly 'C:\Tools\Contoso'
        $item.size | Should -BeExactly (Format-SwByteSize 2097152)
        $item.size_bytes | Should -Be 2097152
        $item.selectable | Should -BeTrue
    }

    It 'UA-19 writes null, an empty path and Unknown for what is not known' {
        $program = New-Program -Source 'WindowsStore' -Version $null -Publisher $null -Location $null -Size $null -Selectable $false
        $json = ConvertTo-SwUninstallListJson -Programs @($program)
        $item = @(ConvertFrom-List $json)[0]
        $item.id | Should -BeExactly 'package:Contoso.App_1.0_x64__abc'
        $item.source | Should -BeExactly 'WindowsStore'
        $null -eq $item.version | Should -BeTrue
        $null -eq $item.publisher | Should -BeTrue
        $item.path -is [string] | Should -BeTrue
        $item.path | Should -BeExactly ''
        $item.size | Should -BeExactly 'Unknown'
        $null -eq $item.size_bytes | Should -BeTrue
        $item.selectable | Should -BeFalse
        $json | Should -Match '"selectable"\s*:\s*false'
        $json | Should -Match '"size_bytes"\s*:\s*null'
    }

    It 'UA-19 writes a size of zero bytes as a number' {
        $item = @(ConvertFrom-List (ConvertTo-SwUninstallListJson -Programs @(New-Program -Size 0)))[0]
        $item.size_bytes | Should -Be 0
        $item.size | Should -BeExactly (Format-SwByteSize 0)
    }

    It 'UA-19 keeps the order of the programs' {
        $names = @(ConvertFrom-List (ConvertTo-SwUninstallListJson -Programs @((New-Program -Name 'Z'), (New-Program -Name 'A'), (New-Program -Name 'M'))) | ForEach-Object { $_.name })
        $names | Should -Be @('Z', 'A', 'M')
    }

    It 'UA-19 writes every character outside ASCII as an escape, one for each UTF-16 unit' {
        $name = 'Caf' + [char]0xE9 + ' ' + [char]0x4E2D + ' ' + [char]::ConvertFromUtf32(0x1F600) + ' ' + [char]0x202E + 'x'
        $json = ConvertTo-SwUninstallListJson -Programs @(New-Program -Name $name)
        $json | Should -Not -Match '[^\x09\x0A\x0D\x20-\x7E]'
        $json | Should -Match '(?i)Caf\\u00e9'
        $json | Should -Match '(?i)\\u4e2d'
        $json | Should -Match '(?i)\\ud83d\\ude00'
        $json | Should -Match '(?i)\\u202e'
        @(ConvertFrom-List $json)[0].name | Should -BeExactly $name
    }

    It 'UA-19 masks control characters, quotes and backslashes instead of replacing them' {
        $name = 'a' + [char]7 + 'b' + [char]0x7F + 'c' + [char]9 + '"d"\e'
        $json = ConvertTo-SwUninstallListJson -Programs @(New-Program -Name $name)
        $json | Should -Not -Match '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]'
        @(ConvertFrom-List $json)[0].name | Should -BeExactly $name
    }
}

Describe 'Uninstall inventory: text from data' {
    It 'S-14 UC-16 replaces U+<Hex> by a space' -ForEach $script:Replaced {
        ConvertTo-SwUninstallText -Text ('a' + [char]$Code + 'b') | Should -BeExactly 'a b'
    }

    It 'S-14 UC-16 keeps U+<Hex>' -ForEach $script:Kept {
        $text = 'a' + [char]$Code + 'b'
        ConvertTo-SwUninstallText -Text $text | Should -BeExactly $text
    }

    It 'S-14 UC-16 replaces each character by its own space' {
        ConvertTo-SwUninstallText -Text ('a' + [char]13 + [char]10 + [char]0x200B + 'b') | Should -BeExactly 'a   b'
    }

    It 'S-14 UC-16 gives an empty text for an empty text' {
        ConvertTo-SwUninstallText -Text '' | Should -BeExactly ''
    }
}

Describe 'Uninstall inventory: module shape' {
    It 'defines <Name> with its parameters' -ForEach $script:Functions {
        $command = Get-Command -Name $Name -CommandType Function -ErrorAction SilentlyContinue
        $null -ne $command | Should -BeTrue -Because "$Name must be defined after loading"
        foreach ($parameter in $Parameters) { $command.Parameters.ContainsKey($parameter) | Should -BeTrue -Because "$Name needs -$parameter" }
    }

    It 'has switches for Rescan and NoCacheWrite' {
        $command = Get-Command -Name Get-SwUninstallInventory
        $command.Parameters['Rescan'].ParameterType | Should -Be ([switch])
        $command.Parameters['NoCacheWrite'].ParameterType | Should -Be ([switch])
    }

    It 'loads from any working directory without output and without creating a folder' {
        $data = Join-Path $TestDrive 'data-on-load'
        $old = $env:SWEEPR_DATA_DIR
        Push-Location $TestDrive
        try {
            $env:SWEEPR_DATA_DIR = $data
            $literal = "'" + $script:InventoryScript.Replace("'", "''") + "'"
            $command = '$ErrorActionPreference = ''Stop''; . ' + $literal + '; if (-not (Get-Command Get-SwUninstallInventory -ErrorAction SilentlyContinue)) { exit 3 }'
            $output = @(& $script:Pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $command 2>&1)
            $code = $LASTEXITCODE
        }
        finally {
            Pop-Location
            $env:SWEEPR_DATA_DIR = $old
        }
        $code | Should -Be 0 -Because ($output -join "`n")
        $output.Count | Should -Be 0 -Because ($output -join "`n")
        [System.IO.Directory]::Exists($data) | Should -BeFalse
    }
}
