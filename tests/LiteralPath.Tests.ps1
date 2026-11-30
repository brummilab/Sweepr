# Sweepr - own data paths are literal paths (F-01h)
# With the portable/override modes the data folder can have any name, also with
# [ and ]. Those characters are wildcards for -Path, so every access to Sweepr's
# own folders and files has to use -LiteralPath.
# Platform neutral: only TestDrive, environment variables and AST-loaded functions.
# USERPROFILE and SWEEPR_DATA_DIR are restored afterwards.

BeforeAll {
    $script:ProjectRoot = Split-Path -Parent $PSScriptRoot
    $script:SavedProfile = $env:USERPROFILE
    $script:SavedDataDir = $env:SWEEPR_DATA_DIR
    $script:SavedConfig = $null
    if (Get-Variable -Name Config -Scope Script -ErrorAction SilentlyContinue) { $script:SavedConfig = $script:Config }

    function script:Get-Ast {
        param([string]$RelativePath)
        $file = Join-Path $script:ProjectRoot $RelativePath
        return [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$null)
    }

    function script:Get-FunctionAst {
        param($Ast, [string]$Name)
        return $Ast.Find({
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $Name
            }, $true)
    }

    # All commands with the given name below a node, with their parameter names.
    function script:Get-CommandUse {
        param($Node, [string[]]$Name)
        $commands = $Node.FindAll({
                param($n)
                $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -in $Name
            }, $true)
        foreach ($command in $commands) {
            $parameters = @($command.CommandElements |
                    Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] } |
                    ForEach-Object { $_.ParameterName })
            $literal = $false
            foreach ($p in $parameters) {
                if ($p.Length -ge 2 -and 'LiteralPath'.StartsWith($p, [StringComparison]::OrdinalIgnoreCase)) { $literal = $true }
            }
            [pscustomobject]@{
                Name       = $command.GetCommandName()
                Line       = $command.Extent.StartLineNumber
                Text       = $command.Extent.Text
                Parameters = $parameters
                Literal    = $literal
            }
        }
    }

    function script:Import-ScriptFunction {
        param([string]$RelativePath, [string]$Name)
        $definition = Get-FunctionAst -Ast (Get-Ast $RelativePath) -Name $Name
        $definition | Should -Not -BeNullOrEmpty
        . ([scriptblock]::Create($definition.Extent.Text))
        Set-Item -Path "function:script:$Name" -Value (Get-Item "function:$Name").ScriptBlock
    }

    function script:Reset-BaseWithDataDir {
        param([string]$DataDir)
        $env:SWEEPR_DATA_DIR = $DataDir
        $script:SWEEPR_BASE_LOADED = $false
        . (Join-Path $script:ProjectRoot 'lib\core\base.ps1')
    }

    $script:SWEEPR_BASE_LOADED = $false
    . (Join-Path $script:ProjectRoot 'lib\core\base.ps1')
}

AfterAll {
    $env:USERPROFILE = $script:SavedProfile
    $env:SWEEPR_DATA_DIR = $script:SavedDataDir
    $script:SWEEPR_BASE_LOADED = $false
    if ($null -ne $script:SavedConfig) { $script:Config = $script:SavedConfig }
}

Describe 'Get-ConfigPath and Get-CachePath with brackets in the data folder' {
    BeforeEach {
        $script:Case = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:UserHome = Join-Path $script:Case 'home'
        New-Item -ItemType Directory -Path $script:UserHome -Force | Out-Null
        $env:USERPROFILE = $script:UserHome
        $script:Data = Join-Path $script:Case 'Apps [x]'
        $script:Lookalike = Join-Path $script:Case 'Apps x'
    }

    AfterEach {
        $env:USERPROFILE = $script:SavedProfile
        $env:SWEEPR_DATA_DIR = $script:SavedDataDir
    }

    It 'Creates the config folder when the data folder has brackets' {
        Reset-BaseWithDataDir -DataDir $script:Data
        $path = Get-ConfigPath
        $path | Should -BeExactly $script:Config.ConfigPath
        Test-Path -LiteralPath $path -PathType Container | Should -BeTrue
    }

    It 'Creates the cache folder when the data folder has brackets' {
        Reset-BaseWithDataDir -DataDir $script:Data
        $path = Get-CachePath
        $path | Should -BeExactly $script:Config.CachePath
        Test-Path -LiteralPath $path -PathType Container | Should -BeTrue
    }

    It 'Still creates the config folder when a wildcard look-alike folder exists' {
        New-Item -ItemType Directory -Path (Join-Path $script:Lookalike 'config') -Force | Out-Null
        Reset-BaseWithDataDir -DataDir $script:Data
        Test-Path -LiteralPath $script:Config.ConfigPath | Should -BeFalse
        Get-ConfigPath | Out-Null
        Test-Path -LiteralPath $script:Config.ConfigPath -PathType Container | Should -BeTrue
    }

    It 'Still creates the cache folder when a wildcard look-alike folder exists' {
        New-Item -ItemType Directory -Path (Join-Path $script:Lookalike 'cache') -Force | Out-Null
        Reset-BaseWithDataDir -DataDir $script:Data
        Test-Path -LiteralPath $script:Config.CachePath | Should -BeFalse
        Get-CachePath | Out-Null
        Test-Path -LiteralPath $script:Config.CachePath -PathType Container | Should -BeTrue
    }

    It 'Does not write into the look-alike folder' {
        New-Item -ItemType Directory -Path (Join-Path $script:Lookalike 'config') -Force | Out-Null
        Reset-BaseWithDataDir -DataDir $script:Data
        Get-ConfigPath | Out-Null
        Get-CachePath | Out-Null
        @(Get-ChildItem -LiteralPath (Join-Path $script:Lookalike 'config') -Force).Count | Should -Be 0
        Test-Path -LiteralPath (Join-Path $script:Lookalike 'cache') | Should -BeFalse
    }
}

Describe 'purge_paths.txt in a data folder with brackets' {
    BeforeAll {
        # Dot-sourcing the command script defines its functions and runs nothing.
        . (Join-Path $script:ProjectRoot 'bin\purge.ps1')
    }

    AfterAll {
        # The modules were loaded inside this block; the next block loads them again for itself.
        foreach ($marker in 'SWEEPR_LOG_LOADED', 'SWEEPR_FILEOPS_LOADED', 'SWEEPR_CLEAN_PROJECTS_LOADED') {
            Set-Variable -Name $marker -Scope Script -Value $false
        }
    }

    BeforeEach {
        $script:Case = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:ConfigDir = Join-Path $script:Case 'Apps [x]/config'
        $script:LookalikeDir = Join-Path $script:Case 'Apps x/config'
        New-Item -ItemType Directory -Path $script:ConfigDir -Force | Out-Null
        $script:ConfigFile = Join-Path $script:ConfigDir 'purge_paths.txt'
        $script:PurgeSavedConfig = $script:Config
        $script:Config = @{ ConfigPath = $script:ConfigDir }
        $script:DefaultSearchPaths = @()
        Mock Start-Process {}
    }

    AfterEach {
        $script:Config = $script:PurgeSavedConfig
        Remove-Variable -Name DefaultSearchPaths -Scope Script -ErrorAction SilentlyContinue
    }

    It 'Creates purge_paths.txt in the bracket folder' {
        Edit-SwPurgePaths
        Test-Path -LiteralPath $script:ConfigFile -PathType Leaf | Should -BeTrue
        (Get-Content -LiteralPath $script:ConfigFile -Raw) | Should -Match 'Sweepr Purge - Custom Search Paths'
    }

    It 'Creates purge_paths.txt even when a look-alike folder has one' {
        New-Item -ItemType Directory -Path $script:LookalikeDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:LookalikeDir 'purge_paths.txt') -Value 'other'
        Edit-SwPurgePaths
        Test-Path -LiteralPath $script:ConfigFile -PathType Leaf | Should -BeTrue
        (Get-Content -LiteralPath (Join-Path $script:LookalikeDir 'purge_paths.txt') -Raw).Trim() | Should -BeExactly 'other'
    }

    It 'Creates the bracket data folder and leaves the look-alike data folder empty' {
        $missing = Join-Path $script:Case 'New [y]/config'
        $lookalike = Join-Path $script:Case 'New y/config'
        New-Item -ItemType Directory -Path $lookalike -Force | Out-Null
        $script:Config = @{ ConfigPath = $missing }
        Edit-SwPurgePaths
        Test-Path -LiteralPath (Join-Path $missing 'purge_paths.txt') -PathType Leaf | Should -BeTrue
        @(Get-ChildItem -LiteralPath $lookalike -Force).Count | Should -Be 0
    }

    It 'Keeps an existing purge_paths.txt untouched' {
        Set-Content -LiteralPath $script:ConfigFile -Value 'keep me'
        Edit-SwPurgePaths
        (Get-Content -LiteralPath $script:ConfigFile -Raw).Trim() | Should -BeExactly 'keep me'
    }

    It 'Reads the search paths from purge_paths.txt in the bracket folder' {
        $project = Join-Path $script:Case 'projects'
        New-Item -ItemType Directory -Path $project -Force | Out-Null
        Set-Content -LiteralPath $script:ConfigFile -Value @('# comment', $project)
        @(Get-SwPurgeSearchRoots) | Should -Be @($project)
    }

    It 'Ignores a look-alike purge_paths.txt when the real one is missing' {
        $other = Join-Path $script:Case 'other-projects'
        New-Item -ItemType Directory -Path $script:LookalikeDir, $other -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:LookalikeDir 'purge_paths.txt') -Value $other
        # The standard folders are replaced by an empty list here, so nothing is left to search.
        @(Get-SwPurgeSearchRoots).Count | Should -Be 0
    }

    It 'Does not change purge_paths.txt in a bracket folder by reading it' {
        $project = Join-Path $script:Case 'projects'
        New-Item -ItemType Directory -Path $project -Force | Out-Null
        Set-Content -LiteralPath $script:ConfigFile -Value @('# comment', $project)
        $before = [IO.File]::ReadAllBytes($script:ConfigFile)
        $time = [datetime]::Now.AddDays(-3)
        [IO.File]::SetLastWriteTime($script:ConfigFile, $time)
        $null = @(Get-SwPurgeSearchRoots)
        [Convert]::ToBase64String([IO.File]::ReadAllBytes($script:ConfigFile)) | Should -BeExactly ([Convert]::ToBase64String($before))
        [IO.File]::GetLastWriteTime($script:ConfigFile) | Should -Be $time
    }

    It 'Passes the purge_paths.txt path quoted to the editor (F-01k)' {
        Edit-SwPurgePaths
        $quoted = '"{0}"' -f $script:ConfigFile
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter { (@($ArgumentList) -join ' ') -ceq $quoted }
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter { ([string]$FilePath).EndsWith('notepad.exe', [StringComparison]::OrdinalIgnoreCase) }
    }

    It 'Passes a purge_paths.txt path with spaces and parentheses quoted to the editor (F-01k)' {
        $dir = Join-Path $script:Case 'Max Muster (old) [x]/config'
        $file = Join-Path $dir 'purge_paths.txt'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $script:Config = @{ ConfigPath = $dir }
        Edit-SwPurgePaths
        $quoted = '"{0}"' -f $file
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            @($ArgumentList).Count -eq 1 -and $ArgumentList[0] -ceq $quoted
        }
        $quoted | Should -Match '^".* \(old\) .*"$'
    }

    It 'Accepts a custom search path that has brackets in its name' {
        $project = Join-Path $script:Case 'Code [old]'
        New-Item -ItemType Directory -Path $project -Force | Out-Null
        Set-Content -LiteralPath $script:ConfigFile -Value $project
        @(Get-SwPurgeSearchRoots) | Should -Be @($project)
    }
}

Describe 'Own data paths use -LiteralPath in the source' {
    It 'Uses -LiteralPath for every path cmdlet in the purge command and its search' {
        foreach ($file in 'bin\purge.ps1', 'lib\clean\projects.ps1') {
            $ast = Get-Ast $file
            $uses = @(Get-CommandUse -Node $ast -Name 'Test-Path', 'Get-Item', 'Get-ChildItem', 'Get-Content', 'Set-Content', 'Add-Content', 'New-Item', 'Resolve-Path', 'Get-ItemProperty')
            foreach ($use in $uses) {
                $use.Literal | Should -BeTrue -Because "${file}:$($use.Line): $($use.Text)"
            }
        }
    }
}

Describe 'clean whitelist in a data folder with brackets (F-01j)' {
    BeforeAll {
        # Dot-sourcing the command script defines Edit-SwWhitelist and runs nothing.
        . (Join-Path $script:ProjectRoot 'bin\clean.ps1')
    }

    BeforeEach {
        $script:Case = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:ConfigDir = Join-Path $script:Case 'Apps [x]/config'
        $script:LookalikeDir = Join-Path $script:Case 'Apps x/config'
        $script:WhitelistFile = Join-Path $script:ConfigDir 'whitelist.txt'
        $script:Config = @{ WhitelistFile = $script:WhitelistFile }
        Mock Start-Process {}
    }

    AfterEach {
        if ($null -ne $script:SavedConfig) { $script:Config = $script:SavedConfig }
    }

    It 'Creates the config folder and whitelist.txt when the data folder has brackets' {
        Edit-SwWhitelist
        Test-Path -LiteralPath $script:ConfigDir -PathType Container | Should -BeTrue
        Test-Path -LiteralPath $script:WhitelistFile -PathType Leaf | Should -BeTrue
        (Get-Content -LiteralPath $script:WhitelistFile -Raw) | Should -Match 'Sweepr Whitelist'
    }

    It 'Creates whitelist.txt even when a look-alike folder has one' {
        New-Item -ItemType Directory -Path $script:LookalikeDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:LookalikeDir 'whitelist.txt') -Value 'other'
        Edit-SwWhitelist
        Test-Path -LiteralPath $script:WhitelistFile -PathType Leaf | Should -BeTrue
        (Get-Content -LiteralPath $script:WhitelistFile -Raw) | Should -Match 'Sweepr Whitelist'
    }

    It 'Does not overwrite the look-alike whitelist.txt' {
        New-Item -ItemType Directory -Path $script:ConfigDir, $script:LookalikeDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:LookalikeDir 'whitelist.txt') -Value 'other'
        Edit-SwWhitelist
        (Get-Content -LiteralPath (Join-Path $script:LookalikeDir 'whitelist.txt') -Raw).Trim() | Should -BeExactly 'other'
    }

    It 'Creates the config folder even when a look-alike config folder exists' {
        New-Item -ItemType Directory -Path $script:LookalikeDir -Force | Out-Null
        Edit-SwWhitelist
        Test-Path -LiteralPath $script:ConfigDir -PathType Container | Should -BeTrue
        @(Get-ChildItem -LiteralPath $script:LookalikeDir -Force).Count | Should -Be 0
    }

    It 'Keeps an existing whitelist.txt untouched' {
        New-Item -ItemType Directory -Path $script:ConfigDir -Force | Out-Null
        Set-Content -LiteralPath $script:WhitelistFile -Value 'keep me'
        Edit-SwWhitelist
        (Get-Content -LiteralPath $script:WhitelistFile -Raw).Trim() | Should -BeExactly 'keep me'
    }

    It 'Opens the real whitelist path in the editor, quoted' {
        Edit-SwWhitelist
        $quoted = '"{0}"' -f $script:WhitelistFile
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter { (@($ArgumentList) -join ' ') -ceq $quoted }
    }

    It 'Passes a whitelist path with spaces and parentheses quoted to the editor (F-01k)' {
        $dir = Join-Path $script:Case 'Max Muster (old) [x]/config'
        $file = Join-Path $dir 'whitelist.txt'
        $script:Config = @{ WhitelistFile = $file }
        Edit-SwWhitelist
        $quoted = '"{0}"' -f $file
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            @($ArgumentList).Count -eq 1 -and $ArgumentList[0] -ceq $quoted
        }
        $quoted | Should -Match '^".* \(old\) .*"$'
    }
}
