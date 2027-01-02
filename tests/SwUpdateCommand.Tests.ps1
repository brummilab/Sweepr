#Requires -Modules Pester
# sw update: the order of the checks, the kinds of folder, the choice of the release, the comparison
# of versions, the start of the new installer, the removal of the download and the debug output.
# Every request is answered by a mock and no program is started.

BeforeDiscovery {
    $script:HostIsWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:UpdateFile = [System.IO.Path]::Combine($script:RepoRoot, 'bin', 'update.ps1')
    $script:HostIsWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'

    # Why this file must not be loaded by a test, or ''. A file that fetches on its own would reach
    # the network and change the computer that runs the tests.
    function script:Get-SwUpdateProblem([string]$File) {
        if (-not [System.IO.File]::Exists($File)) { return 'is missing' }
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($File, [ref]$null, [ref]$errors)
        if (@($errors).Count) { return 'does not parse' }
        $main = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-SwUpdateMain' }, $true)
        if (-not $main) { return 'has no function Invoke-SwUpdateMain' }
        $foreign = $ast.Find({
                param($n)
                $n -is [System.Management.Automation.Language.CommandAst] -and
                $n.GetCommandName() -in 'Invoke-WebRequest', 'Invoke-RestMethod', 'iwr', 'irm', 'curl', 'wget', 'git', 'git.exe', 'Start-BitsTransfer', 'Start-Process', 'Invoke-Expression', 'iex'
            }, $true)
        if ($foreign) { return 'reaches the network or starts programs on its own' }
        ''
    }
    $problem = Get-SwUpdateProblem $script:UpdateFile
    if ($problem) { throw "bin/update.ps1 $problem, so no test loads it" }

    $script:Names = 'SWEEPR_DRY_RUN', 'SWEEPR_DEBUG', 'SWEEPR_DATA_DIR', 'SWEEPR_NO_OPLOG', 'SWEEPR_COMPONENTS', 'TEMP', 'TMP'
    $script:Saved = @{}
    foreach ($name in $script:Names) { $script:Saved[$name] = [System.Environment]::GetEnvironmentVariable($name) }
    [System.Environment]::SetEnvironmentVariable('SWEEPR_DRY_RUN', $null)
    [System.Environment]::SetEnvironmentVariable('SWEEPR_DEBUG', $null)
    [System.Environment]::SetEnvironmentVariable('SWEEPR_NO_OPLOG', '1')
    [System.Environment]::SetEnvironmentVariable('SWEEPR_DATA_DIR', [System.IO.Path]::Combine($TestDrive, 'data'))

    # Nothing here asks the network; should anything try, it meets a closed port.
    $script:Proxy = [System.Net.WebRequest]::DefaultWebProxy
    [System.Net.WebRequest]::DefaultWebProxy = New-Object System.Net.WebProxy('http://127.0.0.1:9')

    . $script:UpdateFile
    Add-Type -AssemblyName System.IO.Compression

    $script:Api = 'https://api.github.com/repos/brummilab/sweepr/releases?per_page=100'
    $script:M57 = 'If this happens again, install the new version with: irm https://raw.githubusercontent.com/brummilab/Sweepr/main/quick-install.ps1 | iex'
    $script:Assets = 'https://release-assets.githubusercontent.com/a'

    function script:P([string]$Base, [string]$Relative) {
        [System.IO.Path]::Combine($Base, $Relative.Replace('/', [System.IO.Path]::DirectorySeparatorChar))
    }
    function script:New-Dir([string]$Path) { $null = [System.IO.Directory]::CreateDirectory($Path); $Path }
    function script:Set-File([string]$Path, [string]$Text) {
        $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Text)
    }
    function script:Get-Sha([byte[]]$Bytes) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { ([System.BitConverter]::ToString($sha.ComputeHash($Bytes)) -replace '-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
    }
    function script:New-Link([string]$Link, [string]$Target) {
        $type = 'SymbolicLink'
        if ($script:HostIsWindows) { $type = 'Junction' }
        $null = New-Item -ItemType $type -Path $Link -Target $Target -ErrorAction Stop
    }

    # An installation as the installer leaves it; without Version there is no VERSION file.
    function script:New-Installation([string]$Root, [string]$Version) {
        $files = [ordered]@{ 'bin/update.ps1' = 'update'; 'lib/core/base.ps1' = 'base'; 'sweepr.ps1' = 'router' }
        if ($Version) { $files['VERSION'] = "$Version`n" }
        foreach ($name in $files.Keys) { Set-File (P $Root $name) $files[$name] }
        $sorted = [string[]]@($files.Keys)
        [System.Array]::Sort($sorted, [System.StringComparer]::Ordinal)
        $text = foreach ($name in $sorted) { (Get-Sha ([System.Text.Encoding]::UTF8.GetBytes($files[$name]))) + '  ' + $name + "`n" }
        [System.IO.File]::WriteAllText((P $Root 'sweepr-files.txt'), ($text -join ''))
    }

    # Every file and folder below a folder with its content.
    function script:Get-Tree([string]$Folder) {
        if ([System.IO.File]::Exists($Folder)) { return 'file ' + [System.IO.File]::ReadAllText($Folder) }
        if (-not [System.IO.Directory]::Exists($Folder)) { return 'missing' }
        $entries = @(Get-ChildItem -LiteralPath $Folder -Recurse -Force | Sort-Object FullName | ForEach-Object {
                $name = $_.FullName.Substring($Folder.Length)
                if ($_.PSIsContainer) { "$name/" } else { "$name=" + [System.IO.File]::ReadAllText($_.FullName) }
            })
        $entries -join "`n"
    }
    function script:Get-Left {
        @(Get-ChildItem -LiteralPath $script:Temp -Recurse -Force)
    }

    function script:New-ZipBytes([System.Collections.IDictionary]$Entries) {
        $memory = New-Object System.IO.MemoryStream
        $archive = New-Object System.IO.Compression.ZipArchive($memory, [System.IO.Compression.ZipArchiveMode]::Create, $true)
        try {
            foreach ($name in $Entries.Keys) {
                $data = [System.Text.Encoding]::ASCII.GetBytes([string]$Entries[$name])
                $stream = $archive.CreateEntry($name).Open()
                try { $stream.Write($data, 0, $data.Length) }
                finally { $stream.Dispose() }
            }
        }
        finally { $archive.Dispose() }
        , $memory.ToArray()
    }
    function script:Get-Entries([string]$Version) {
        [ordered]@{
            'install.ps1' = "new installer $Version"; 'sweepr.ps1' = 'new router'; 'VERSION' = "$Version`n"
            'bin/analyze.exe' = 'MZ analyze'; 'bin/status.exe' = 'MZ status'
            'lib/setup/recovery.ps1' = 'recovery'; 'lib/setup/swap.ps1' = 'swap'
        }
    }
    function script:Get-Address([string]$Version, [string]$Name) {
        "https://github.com/brummilab/sweepr/releases/download/v$Version/$Name"
    }
    function script:Set-Answer([string]$Address, [int]$Status = 200, $Bytes = $null, [string]$Location = '') {
        $script:Net[([uri]$Address).AbsoluteUri] = [pscustomobject]@{ Status = $Status; Bytes = $Bytes; Location = $Location; Throw = '' }
    }
    function script:Get-Json([string]$Version) {
        $zip = "sweepr-$Version-x64.zip"
        '[{"tag_name":"v' + $Version + '","draft":false,"prerelease":false,"assets":[{"name":"SHA256SUMS.txt","state":"uploaded"},{"name":"' + $zip + '","state":"uploaded"}]}]'
    }
    # A release that the mock serves: the list, the checksum file and the archive.
    function script:Publish([string]$Version, [System.Collections.IDictionary]$Entries, [string]$Sum) {
        if (-not $Entries) { $Entries = Get-Entries $Version }
        [byte[]]$zip = New-ZipBytes $Entries
        if (-not $Sum) { $Sum = Get-Sha $zip }
        $name = "sweepr-$Version-x64.zip"
        Set-Answer $script:Api -Bytes ([System.Text.Encoding]::UTF8.GetBytes((Get-Json $Version)))
        Set-Answer (Get-Address $Version 'SHA256SUMS.txt') -Bytes ([System.Text.Encoding]::ASCII.GetBytes("$Sum  $name`n"))
        Set-Answer (Get-Address $Version $name) -Bytes $zip
        $script:Zip = $zip
    }

    # Runs the command and collects everything it writes anywhere.
    function script:Invoke-Update([switch]$DebugMode, [switch]$ShowHelp) {
        $out = New-Object System.IO.StringWriter
        $err = New-Object System.IO.StringWriter
        $oldOut = [Console]::Out
        $oldErr = [Console]::Error
        try {
            [Console]::SetOut($out)
            [Console]::SetError($err)
            $all = @(Invoke-SwUpdateMain -Root $script:Root -DebugMode:$DebugMode -ShowHelp:$ShowHelp *>&1)
        }
        finally {
            [Console]::SetOut($oldOut)
            [Console]::SetError($oldErr)
        }
        $codes = @($all | Where-Object { $_ -is [int] })
        $text = (@($all | Where-Object { $_ -isnot [int] } | ForEach-Object { "$_" }) + $out.ToString() + $err.ToString()) -join "`n"
        $code = $null
        if ($codes.Count -eq 1) { $code = $codes[0] }
        [pscustomobject]@{ Code = $code; Text = ($text -replace '\x1B\[[0-9;]*[A-Za-z]', '' -replace "`r", '') }
    }
    # A line that ends with the message; a symbol or a label may stand in front of it.
    # One of several spellings may be given.
    function script:Said([string[]]$Message) {
        '(?m)(^|[^\w''])(' + (@($Message | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')[ \t]*$'
    }
    # The folder as given and in its final spelling: a short name in TEMP makes the two differ.
    function script:Get-Spellings([string]$Folder) { @($Folder, [string](Resolve-SwSafePath -Path $Folder)) | Where-Object { $_ } }
    function script:Journal([string]$Name) {
        $text = "sweepr-swap 1`nfrom 1.0.0`nto 2.0.0`nroot existing`ncommit sweepr.ps1`n"
        Set-File (P $script:Root ".sweepr-update/$Name") $text
    }
}

AfterAll {
    if ($script:Saved) {
        foreach ($name in $script:Names) { [System.Environment]::SetEnvironmentVariable($name, $script:Saved[$name]) }
        [System.Net.WebRequest]::DefaultWebProxy = $script:Proxy
    }
}

Describe 'sw update' {
    BeforeEach {
        # Short names: a program folder must not be longer than 100 characters.
        $script:Base = New-Dir ([System.IO.Path]::Combine($TestDrive, 't' + [guid]::NewGuid().ToString('N').Substring(0, 8)))
        $script:Root = P $script:Base 'i'
        $script:Temp = New-Dir (P $script:Base 'l/Temp')
        $script:SystemFolder = P $script:Base 'w/System32'
        $script:Known = @{
            Profile = New-Dir (P $script:Base 'u'); LocalAppData = P $script:Base 'l'; RoamingAppData = P $script:Base 'u/r'
            Desktop = P $script:Base 'u/d'; Documents = P $script:Base 'u/o'; StartMenuPrograms = P $script:Base 'u/m'
            System = $script:SystemFolder; Windows = New-Dir (P $script:Base 'w'); ProgramFiles = P $script:Base 'pf'
            ProgramFilesX86 = P $script:Base 'pf8'; ProgramData = P $script:Base 'pd'
        }
        New-Installation $script:Root '1.0.0'

        $script:Session = 'Normal'
        $script:Net = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::Ordinal)
        $script:Asked = New-Object System.Collections.Generic.List[string]
        $script:Limits = @{}
        $script:Starts = New-Object System.Collections.Generic.List[object]
        $script:InstallerCode = 0
        $script:InstallerAction = $null
        Publish '2.0.0'

        Mock Get-SwUninstallSessionType { $script:Session }
        Mock Get-SwSetupKnownFolder { $script:Known[[string]$Name] }
        Mock Get-SwReleaseLocalFolder { $script:Known['LocalAppData'] }
        Mock Get-SwReleaseSystemFolder { $script:SystemFolder }
        Mock Read-Host { throw 'sw update must not ask anything' }
        Mock Invoke-SwReleaseRequest {
            $script:Asked.Add([string]$Address)
            $key = ([uri]$Address).AbsoluteUri
            $script:Limits[$key] = [long]$MaximumBytes
            if (-not $script:Net.ContainsKey($key)) { throw "no answer is prepared for $key" }
            $answer = $script:Net[$key]
            if ($answer.Throw) { throw $answer.Throw }
            $bytes = $answer.Bytes
            if ($OutFile -and $answer.Status -eq 200) {
                [System.IO.File]::WriteAllBytes($OutFile, $bytes)
                $bytes = $null
            }
            $location = $null
            if ($answer.Location) { $location = $answer.Location }
            [pscustomobject]@{ Status = $answer.Status; Location = $location; RateRemaining = $null; Bytes = $bytes }
        }
        Mock Start-SwReleaseProcess {
            $installer = [regex]::Match($CommandLine, '-File "([^"]*)"').Groups[1].Value
            $script:Starts.Add([pscustomobject]@{
                    FilePath    = $FilePath
                    CommandLine = $CommandLine
                    Installer   = $installer
                    Content     = [System.IO.File]::ReadAllText($installer)
                    Components  = $env:SWEEPR_COMPONENTS
                })
            if ($script:InstallerAction) { & $script:InstallerAction }
            $script:InstallerCode
        }
    }

    AfterEach {
        [System.Environment]::SetEnvironmentVariable('SWEEPR_DRY_RUN', $null)
        [System.Environment]::SetEnvironmentVariable('SWEEPR_COMPONENTS', $null)
        [System.Environment]::SetEnvironmentVariable('SWEEPR_DEBUG', $null)
        if ($script:LogConfig) { $script:LogConfig.DebugEnabled = $false; $script:LogConfig.LogFile = $null }
    }

    Context 'the order of the checks' {
        It 'shows help before anything else' {
            $env:SWEEPR_DRY_RUN = '1'
            $script:Session = 'ElevatedByUac'
            $result = Invoke-Update -ShowHelp
            $result.Code | Should -Be 0
            $result.Text | Should -Match 'sw update'
            $result.Text | Should -Not -Match 'SWEEPR_DRY_RUN is set|administrator'
            $script:Asked.Count | Should -Be 0
        }

        It 'S-17 answers SWEEPR_DRY_RUN = <Value> with M-3 before the first request' -ForEach @(
            @{ Value = '1' }, @{ Value = 'vielleicht' }, @{ Value = ' 1 ' }, @{ Value = 'false' }
        ) {
            Journal 'swap.txt'
            Mock Repair-SwSetup { throw 'a dry run repairs nothing' }
            $before = Get-Tree $script:Base
            $env:SWEEPR_DRY_RUN = $Value
            $result = Invoke-Update
            $result.Code | Should -Be 0
            $result.Text | Should -Match (Said 'SWEEPR_DRY_RUN is set: nothing was downloaded, installed or changed.')
            $script:Asked.Count | Should -Be 0
            $script:Starts.Count | Should -Be 0
            Should -Invoke Repair-SwSetup -Times 0 -Exactly
            Get-Tree $script:Base | Should -BeExactly $before
        }

        It 'takes SWEEPR_DRY_RUN = "<Value>" as not set' -ForEach @(
            @{ Value = '0' }, @{ Value = ' 0 ' }, @{ Value = '' }, @{ Value = '   ' }
        ) {
            [System.Environment]::SetEnvironmentVariable('SWEEPR_DRY_RUN', $Value)
            $result = Invoke-Update
            $result.Code | Should -Be 0
            $script:Starts.Count | Should -Be 1
        }

        It 'answers a dry run with M-3 also in an elevated session and a portable folder' {
            Set-File (P $script:Root 'sweepr.portable') ''
            $script:Session = 'ElevatedByUac'
            $env:SWEEPR_DRY_RUN = '1'
            $result = Invoke-Update
            $result.Code | Should -Be 0
            $result.Text | Should -Match (Said 'SWEEPR_DRY_RUN is set: nothing was downloaded, installed or changed.')
            $result.Text | Should -Not -Match 'portable copy|administrator'
        }

        It 'S-14 refuses a session of type <Session>' -ForEach @(
            @{ Session = 'ElevatedByUac'; Message = 'Sweepr is installed per user and does not need administrator rights. Open a normal PowerShell window and run this again. Nothing was changed.' }
            @{ Session = 'Unknown'; Message = 'Sweepr could not determine whether this session is elevated. Nothing was changed.' }
        ) {
            $before = Get-Tree $script:Base
            $script:Session = $Session
            $result = Invoke-Update
            $result.Code | Should -Be 1
            $result.Text | Should -Match (Said $Message)
            $script:Asked.Count | Should -Be 0
            $script:Starts.Count | Should -Be 0
            Get-Tree $script:Base | Should -BeExactly $before
        }

        It 'LA-2 updates in an elevated session without a split token' {
            $script:Root = P $script:Known['Profile'] 'i'
            New-Installation $script:Root '1.0.0'
            $script:Session = 'ElevatedNoSplit'
            (Invoke-Update).Code | Should -Be 0
            $script:Starts.Count | Should -Be 1
        }

        It 'asks for the session before the kind of folder' {
            Set-File (P $script:Root 'sweepr.portable') ''
            $script:Session = 'ElevatedByUac'
            $result = Invoke-Update
            $result.Text | Should -Match 'does not need administrator rights'
            $result.Text | Should -Not -Match 'portable copy'
        }

        It 'names the package manager by the typed path before it looks at links' {
            $scoop = New-Dir (P $script:Base 'scoop/apps/sweepr')
            $version = New-Dir (P $script:Base 'scoop/apps/sweepr/1.0.0')
            New-Installation $version '1.0.0'
            $script:Root = P $scoop 'current'
            New-Link $script:Root $version
            try {
                $result = Invoke-Update
                $result.Code | Should -Be 1
                $result.Text | Should -Match (Said 'This copy of Sweepr is managed by a package manager. Run: scoop update sweepr')
                $result.Text | Should -Not -Match 'Cannot use'
                $script:Asked.Count | Should -Be 0
            }
            finally { [System.IO.Directory]::Delete($script:Root, $false) }
        }

        It 'LA-3 refuses an installation below a linked folder with M-29 and repairs nothing' {
            $real = New-Dir (P $script:Base 'real')
            $link = P $script:Base 'link'
            New-Link $link $real
            try {
                $script:Root = P $link 'i'
                New-Installation $script:Root '1.0.0'
                Journal 'swap.txt'
                Mock Repair-SwSetup { throw 'nothing may be repaired through a link' }
                $before = Get-Tree $real
                $result = Invoke-Update
                $result.Code | Should -Be 1
                $result.Text | Should -Match ('(?m)Cannot use .+: it is or lies below a linked folder\. Nothing was changed\.')
                $script:Asked.Count | Should -Be 0
                Should -Invoke Repair-SwSetup -Times 0 -Exactly
                Get-Tree $real | Should -BeExactly $before
            }
            finally { [System.IO.Directory]::Delete($link, $false) }
        }

        It 'LF-1 LA-4 refuses a folder that the installer would refuse, before the first request (<Label>)' -ForEach @(
            @{ Label = 'elevated without split token, outside the profile'; Session = 'ElevatedNoSplit'; Folder = 'i' }
            @{ Label = 'longer than 100 characters'; Session = 'Normal'; Folder = 'x' * 100 }
        ) {
            $script:Root = P $script:Base $Folder
            New-Installation $script:Root '1.0.0'
            $script:Session = $Session
            $before = Get-Tree $script:Root
            $result = Invoke-Update
            $result.Code | Should -Be 1
            $result.Text | Should -Match '(?m)Cannot use .+: .+\. Nothing was changed\.[ \t]*$'
            $script:Asked.Count | Should -Be 0
            $script:Starts.Count | Should -Be 0
            Get-Tree $script:Root | Should -BeExactly $before
        }

        It 'does not refuse a Git clone for its folder' {
            $real = New-Dir (P $script:Base 'real')
            $link = P $script:Base 'link'
            New-Link $link $real
            try {
                $script:Root = P $link 'clone'
                $null = New-Dir (P $script:Root '.git')
                Set-File (P $script:Root 'sweepr.ps1') 'router'
                $result = Invoke-Update
                $result.Code | Should -Be 1
                $result.Text | Should -Match 'is a Git clone\. Update it with git pull'
                $result.Text | Should -Not -Match 'Cannot use'
            }
            finally { [System.IO.Directory]::Delete($link, $false) }
        }
    }

    Context 'the kind of folder' {
        It 'LF-1 answers a folder of kind <Kind> with <Id> and changes nothing' -ForEach @(
            @{ Kind = 'Portable'; Id = 'M-34' }, @{ Kind = 'winget'; Id = 'M-36' }, @{ Kind = 'Scoop'; Id = 'M-36' }
            @{ Kind = 'Clone'; Id = 'M-33' }, @{ Kind = 'Damaged'; Id = 'M-31' }, @{ Kind = 'Empty'; Id = 'M-49' }
            @{ Kind = 'Foreign'; Id = 'M-49' }, @{ Kind = 'Missing'; Id = 'M-49' }, @{ Kind = 'Unknown'; Id = 'M-49' }
        ) {
            $script:Root = P $script:Base 'k'
            $command = ''
            switch ($Kind) {
                'Portable' { New-Installation $script:Root '1.0.0'; Set-File (P $script:Root 'sweepr.portable') '' }
                'winget' { $script:Root = P $script:Base 'Microsoft/WinGet/Packages/brummilab.Sweepr_x'; New-Installation $script:Root '1.0.0'; $command = 'winget upgrade brummilab.Sweepr' }
                'Scoop' { $script:Root = P $script:Base 'scoop/apps/sweepr/current'; New-Installation $script:Root '1.0.0'; $command = 'scoop update sweepr' }
                'Clone' { New-Installation $script:Root '1.0.0'; $null = New-Dir (P $script:Root '.git') }
                'Damaged' { Set-File (P $script:Root 'sweepr.ps1') 'router'; Set-File (P $script:Root 'lib/core/base.ps1') 'base' }
                'Empty' { $null = New-Dir $script:Root }
                'Foreign' { Set-File (P $script:Root 'notes.txt') 'mine' }
                'Unknown' { Set-File $script:Root 'a file' }
            }
            $message = switch ($Id) {
                'M-34' { 'This is a portable copy of Sweepr. Download sweepr-<version>-x64-portable.zip from https://github.com/brummilab/sweepr/releases, replace the program files and keep the folder data.' }
                'M-36' { "This copy of Sweepr is managed by a package manager. Run: $command" }
                'M-33' { "$($script:Root) is a Git clone. Update it with git pull, then run install.ps1 there. To use releases instead, rename the folder and install again. Nothing was changed." }
                'M-31' { "$($script:Root) contains Sweepr files without a valid file list (sweepr-files.txt). If you unpacked the ZIP there, run install.ps1 with another -InstallDir. Otherwise rename the folder, install again and copy your own files back. Nothing was changed." }
                'M-49' { "$($script:Root) contains no Sweepr installation. Nothing was changed." }
            }
            $before = Get-Tree $script:Root
            $messages = @(Get-Spellings $script:Root | ForEach-Object { $message.Replace($script:Root, $_) })
            $result = Invoke-Update
            $result.Code | Should -Be 1
            $result.Text | Should -Match (Said $messages)
            $script:Asked.Count | Should -Be 0
            $script:Starts.Count | Should -Be 0
            Get-Tree $script:Root | Should -BeExactly $before
        }
    }

    Context 'an interrupted update' {
        BeforeEach {
            $script:State = 'Swap'
            $script:After = 'None'
            $script:Repair = [pscustomobject]@{ State = 'Undone'; Message = 'An interrupted update was undone. Sweepr 1.0.0 is active.'; RouterReplaced = $false; Kept = [string[]]@() }
            $script:Repaired = New-Object System.Collections.Generic.List[string]
            $script:Continued = New-Object System.Collections.Generic.List[bool]
            Mock Read-SwSetupJournal { [pscustomobject]@{ State = $script:State; From = '1.0.0'; To = '2.0.0'; NewRoot = $false; Units = @() } }
            Mock Repair-SwSetup {
                $script:Repaired.Add([string]$Root)
                $script:Continued.Add([bool]$PesterBoundParameters['Continues'])
                if ($script:State -eq 'None') { return [pscustomobject]@{ State = 'Idle'; Message = $null; RouterReplaced = $false; Kept = [string[]]@() } }
                $script:State = $script:After
                # For a replaced router the repair asks to run the command again, unless it is told
                # that the caller goes on.
                if ($PesterBoundParameters['Continues'] -and $script:Repair.State -eq 'Undone') { $script:Repair.Message = 'An interrupted update was undone. Sweepr 1.0.0 is active.' }
                # Full paths below the folder that was asked about.
                $script:Repair.Kept = [string[]]@($script:KeptBelow | ForEach-Object { P ([string]$Root) $_ })
                $script:Repair
            }
            $script:KeptBelow = @()
        }

        It 'LB-9 repairs first and goes on when no journal remains (<State>, router replaced: <Router>)' -ForEach @(
            @{ State = 'Undone'; Router = $false; Message = 'An interrupted update was undone. Sweepr 1.0.0 is active.'; Shown = 'An interrupted update was undone. Sweepr 1.0.0 is active.' }
            @{ State = 'Undone'; Router = $true; Message = 'An interrupted update was undone. Run the command again.'; Shown = 'An interrupted update was undone. Sweepr 1.0.0 is active.' }
            @{ State = 'Finished'; Router = $false; Message = ''; Shown = '' }
            # Another run finished it in the meantime.
            @{ State = 'Idle'; Router = $false; Message = ''; Shown = '' }
        ) {
            $script:Repair.State = $State
            $script:Repair.RouterReplaced = $Router
            $script:Repair.Message = $null
            if ($Message) { $script:Repair.Message = $Message }
            $result = Invoke-Update
            $result.Code | Should -Be 0
            if ($Shown) { $result.Text | Should -Match (Said $Shown) }
            $result.Text | Should -Not -Match 'Run the command again'
            $script:Repaired[0] | Should -BeIn @(Get-Spellings $script:Root)
            $script:Continued[0] | Should -BeTrue
            $script:Starts.Count | Should -Be 1
        }

        It 'LB-9 ends with the message when the journal stays (<State>)' -ForEach @(
            @{ State = 'Busy'; Message = 'Sweepr is being changed in another window. Try again in a moment.' }
            @{ State = 'Stuck'; Message = 'The update failed and could not be undone yet: a file is held. Close other programs that use C:\Example and run sw again.' }
            @{ State = 'Blocked'; Message = 'Sweepr cannot repair an interrupted update in C:\Example: the journal is damaged. Rename this folder, install again, then copy your own files back. Look for them in .sweepr-update\old and kept-* too.' }
        ) {
            $script:Repair.State = $State
            $script:Repair.Message = $Message
            $script:After = 'Swap'
            $result = Invoke-Update
            $result.Code | Should -Be 1
            $result.Text | Should -Match (Said $Message)
            $script:Asked.Count | Should -Be 0
            $script:Starts.Count | Should -Be 0
        }

        It 'LB-9 names the path with M-52 while tidying up is still pending' {
            $script:State = 'Cleanup'
            $script:After = 'Cleanup'
            $script:Repair.State = 'Pending'
            $script:Repair.Message = $null
            Mock Get-SwSetupRest { 'C:\Example\old\bin\mine.ps1' }
            $result = Invoke-Update
            $result.Code | Should -Be 1
            $result.Text | Should -Match (Said 'A previous update could not be finished: C:\Example\old\bin\mine.ps1 cannot be moved or deleted. Close programs that use it, or move it elsewhere yourself, then try again. Nothing was changed.')
            $script:Asked.Count | Should -Be 0
        }

        It 'LB-8 names every kept file with M-26: the kept folder and the path below it' {
            $script:Repair.State = 'Finished'
            $script:Repair.Message = $null
            $script:KeptBelow = 'kept-20270101-120000/lib/core/a.ps1', 'kept-20270101-120000/b.txt'
            $result = Invoke-Update
            $result.Code | Should -Be 0
            foreach ($file in 'lib/core/a.ps1', 'b.txt') {
                $below = $file.Replace('/', [string][System.IO.Path]::DirectorySeparatorChar)
                $messages = @(Get-Spellings $script:Root | ForEach-Object { "Kept in $(P $_ 'kept-20270101-120000'): $below" })
                $result.Text | Should -Match (Said $messages)
            }
        }

        It 'repairs before it judges the kind of folder' {
            # Half swapped: no file list, so the folder looks damaged until it is repaired.
            [System.IO.File]::Move((P $script:Root 'sweepr-files.txt'), (P $script:Base 'list'))
            $script:Repair.Message = $null
            Mock Repair-SwSetup {
                [System.IO.File]::Move((P $script:Base 'list'), (P $script:Root 'sweepr-files.txt'))
                $script:State = 'None'
                $script:Repair
            }
            $result = Invoke-Update
            $result.Code | Should -Be 0
            $script:Starts.Count | Should -Be 1
        }
    }

    Context 'choosing the release' {
        It 'LE-3 LE-5 asks the release list first, with a limit of 5 MiB' {
            $null = Invoke-Update
            $script:Asked[0] | Should -BeExactly $script:Api
            $script:Limits[$script:Api] | Should -Be 5242880
        }

        It 'LF-1 says M-4 when there is no release' {
            Set-Answer $script:Api -Bytes ([System.Text.Encoding]::UTF8.GetBytes('[]'))
            $result = Invoke-Update
            $result.Code | Should -Be 1
            $result.Text | Should -Match (Said 'There is no Sweepr release yet. Nothing was installed. See https://github.com/brummilab/sweepr/releases')
            $script:Asked.Count | Should -Be 1
            @(Get-Left).Count | Should -Be 0
        }

        It 'LE-5 reports when <Label>' -ForEach @(
            @{ Label = 'GitHub cannot be reached'; Status = 0; Body = ''; Pattern = '(?m)Cannot reach GitHub: The connection was closed\. Nothing was changed\.' }
            @{ Label = 'the rate limit is used up'; Status = 429; Body = ''; Pattern = '(?m)GitHub refuses requests from this address for now \(rate limit\)\. Try again in an hour\. Nothing was changed\.' }
            @{ Label = 'GitHub answers with status 500'; Status = 500; Body = ''; Pattern = '(?m)GitHub answered with status 500 for https://api\.github\.com\S*\. Nothing was changed\.' }
            @{ Label = 'the answer is not a list'; Status = 200; Body = '{"message":"x"}'; Pattern = '(?m)Cannot reach GitHub: unexpected answer\. Nothing was changed\.' }
        ) {
            if ($Status) { Set-Answer $script:Api -Status $Status -Bytes ([System.Text.Encoding]::UTF8.GetBytes($Body)) }
            else { $script:Net[([uri]$script:Api).AbsoluteUri].Throw = 'The connection was closed' }
            $result = Invoke-Update
            $result.Code | Should -Be 1
            $result.Text | Should -Match $Pattern
            $result.Text | Should -Not -Match 'If this happens again|Updating Sweepr|Sweepr was not updated'
            $script:Starts.Count | Should -Be 0
            @(Get-Left).Count | Should -Be 0
        }

        It 'LE-3 says M-8 for an incomplete release and loads nothing' {
            $json = '[{"tag_name":"v2.0.0","draft":false,"prerelease":false,"assets":[{"name":"SHA256SUMS.txt","state":"uploaded"}]}]'
            Set-Answer $script:Api -Bytes ([System.Text.Encoding]::UTF8.GetBytes($json))
            $result = Invoke-Update
            $result.Code | Should -Be 1
            $result.Text | Should -Match (Said 'Release v2.0.0 is incomplete: sweepr-2.0.0-x64.zip is missing. Nothing was changed.')
            $script:Asked.Count | Should -Be 1
        }
    }

    Context 'the name of a release' {
        It 'RA-3 finds no release when the only one carries the old name' {
            $json = (Get-Json '2.0.0').Replace('"v2.0.0"', '"V2.0.0-windows"')
            Set-Answer $script:Api -Bytes ([System.Text.Encoding]::UTF8.GetBytes($json))
            $result = Invoke-Update
            $result.Code | Should -Be 1
            $result.Text | Should -Match (Said 'There is no Sweepr release yet. Nothing was installed. See https://github.com/brummilab/sweepr/releases')
            $script:Asked.Count | Should -Be 1
            $script:Starts.Count | Should -Be 0
            @(Get-Left).Count | Should -Be 0
        }
    }

    Context 'comparing versions' {
        It 'LF-2 says that <Installed> is up to date and loads nothing' -ForEach @(
            @{ Installed = '2.0.0' }, @{ Installed = '1.10.0' }
        ) {
            New-Installation $script:Root $Installed
            Publish $Installed
            $result = Invoke-Update
            $result.Code | Should -Be 0
            $result.Text | Should -Match (Said "Sweepr $Installed is up to date.")
            $script:Asked.Count | Should -Be 1
            $script:Starts.Count | Should -Be 0
            @(Get-Left).Count | Should -Be 0
        }

        It 'LF-2 keeps <Installed> when the latest release is <Latest>' -ForEach @(
            @{ Installed = '1.11.0'; Latest = '1.10.0' }, @{ Installed = '0.10.0'; Latest = '0.9.9' }
        ) {
            New-Installation $script:Root $Installed
            Publish $Latest
            $result = Invoke-Update
            $result.Code | Should -Be 0
            $result.Text | Should -Match (Said "Sweepr $Installed is newer than the latest release ($Latest). Nothing was changed.")
            $script:Asked.Count | Should -Be 1
            $script:Starts.Count | Should -Be 0
        }

        It 'LF-2 updates <From> to <Latest>' -ForEach @(
            @{ Installed = '1.9.0'; From = '1.9.0'; Latest = '1.10.0' }
            @{ Installed = '0.2.0-beta.1'; From = '0.2.0-beta.1'; Latest = '0.2.0' }
            @{ Installed = ''; From = 'unknown'; Latest = '0.2.0' }
            @{ Installed = '1.2.3'; From = '1.2.3'; Latest = '1.2.4' }
        ) {
            $script:Root = P $script:Base 'v'
            New-Installation $script:Root $Installed
            Publish $Latest
            $result = Invoke-Update
            $result.Code | Should -Be 0
            $result.Text | Should -Match (Said "Updating Sweepr from $From to $Latest...")
            $script:Starts.Count | Should -Be 1
            $script:Starts[0].Content | Should -BeExactly "new installer $Latest"
        }
    }

    Context 'the installer of the new version' {
        It 'LF-3 starts Windows PowerShell of the system folder with the install.ps1 of the download' {
            $null = Invoke-Update
            $script:Starts.Count | Should -Be 1
            $start = $script:Starts[0]
            $start.FilePath | Should -BeExactly ([System.IO.Path]::Combine($script:SystemFolder, 'WindowsPowerShell', 'v1.0', 'powershell.exe'))
            $start.Installer | Should -Match ('\A' + [regex]::Escape($script:Temp) + '[\\/]sweepr-[0-9a-f]{32}[\\/]files[\\/]install\.ps1\z')
            $start.Content | Should -BeExactly 'new installer 2.0.0'
        }

        It 'LF-3 passes exactly -InstallDir <root> -NoPrompt' {
            $null = Invoke-Update
            $line = $script:Starts[0].CommandLine
            $line | Should -MatchExactly '\A-NoLogo -NoProfile -ExecutionPolicy Bypass -File( "[^"]*"){4}\z'
            $words = @([regex]::Matches($line, '"([^"]*)"') | ForEach-Object { $_.Groups[1].Value })
            $words[1] | Should -BeExactly '-InstallDir'
            $words[2] | Should -BeIn @(Get-Spellings $script:Root)
            $words[3] | Should -BeExactly '-NoPrompt'
        }

        It 'LF-3 leaves SWEEPR_COMPONENTS for the installer' {
            $env:SWEEPR_COMPONENTS = 'path'
            $null = Invoke-Update
            $script:Starts[0].Components | Should -BeExactly 'path'
            $env:SWEEPR_COMPONENTS | Should -BeExactly 'path'
        }

        It 'LF-1 ends with <Expected> when the installer ends with <Code>' -ForEach @(
            @{ Code = 0; Expected = 0 }, @{ Code = 1; Expected = 1 }, @{ Code = 2; Expected = 1 }
            @{ Code = 3; Expected = 1 }, @{ Code = -1; Expected = 1 }, @{ Code = -1073741510; Expected = 1 }
        ) {
            $script:InstallerCode = $Code
            (Invoke-Update).Code | Should -Be $Expected
        }

        It 'LF-1 asks no question' {
            $null = Invoke-Update
            $script:Starts.Count | Should -Be 1
            Should -Invoke Read-Host -Times 0 -Exactly
        }

        It 'LF-1 leaves the installation to the installer' {
            $before = Get-Tree $script:Root
            $null = Invoke-Update
            $script:Starts.Count | Should -Be 1
            Get-Tree $script:Root | Should -BeExactly $before
        }

        It 'returns the exit code as its only result' {
            $result = @(Invoke-SwUpdateMain -Root $script:Root -DebugMode:$false -ShowHelp:$false 3>$null 6>$null)
            $result.Count | Should -Be 1
            $result[0] | Should -BeOfType [int]
        }
    }

    Context 'removing the download' {
        It 'LE-10 leaves nothing behind when <Label>' -ForEach @(
            @{ Label = 'the update succeeds'; Case = 'success'; Expected = 0 }
            @{ Label = 'the installer ends with 3'; Case = 'three'; Expected = 1 }
            @{ Label = 'the installer does not start'; Case = 'nostart'; Expected = 1 }
            @{ Label = 'the checksum does not match'; Case = 'checksum'; Expected = 1 }
            @{ Label = 'the archive is refused'; Case = 'archive'; Expected = 1 }
            @{ Label = 'the download of the archive fails'; Case = 'download'; Expected = 1 }
        ) {
            switch ($Case) {
                'three' { $script:InstallerCode = 3 }
                'nostart' { $script:InstallerAction = { throw 'Cannot use C:\Example\powershell.exe: it is not there. Nothing was changed.' } }
                'checksum' { Publish '2.0.0' -Sum ('0' * 64) }
                'archive' { $entries = Get-Entries '2.0.0'; $entries['../x'] = 'x'; Publish '2.0.0' -Entries $entries }
                'download' { $script:Net[([uri](Get-Address '2.0.0' 'sweepr-2.0.0-x64.zip')).AbsoluteUri].Throw = 'The connection was closed' }
            }
            $result = Invoke-Update
            $result.Code | Should -Be $Expected
            @(Get-Left).Count | Should -Be 0
        }

        It 'S-12 S-18 starts nothing and reports <Id> for <Label>' -ForEach @(
            @{ Id = 'M-9'; Label = 'a wrong checksum'; Case = 'checksum'; Pattern = '(?m)The download does not match the published checksum and was deleted\. Nothing was changed\.' }
            @{ Id = 'M-10'; Label = 'a bad entry'; Case = 'archive'; Pattern = '(?m)The release archive was refused: .+\. Nothing was changed\.' }
        ) {
            if ($Case -eq 'checksum') { Publish '2.0.0' -Sum ('0' * 64) }
            else { $entries = Get-Entries '2.0.0'; $entries['../x'] = 'x'; Publish '2.0.0' -Entries $entries }
            $result = Invoke-Update
            $result.Code | Should -Be 1
            $result.Text | Should -Match $Pattern
            $result.Text | Should -Not -Match 'Sweepr was not updated'
            $script:Starts.Count | Should -Be 0
        }

        It 'LF-1 says M-50 for an unexpected error <Label> and removes the download' -ForEach @(
            @{ Label = 'while unpacking'; Case = 'unpack' }
            @{ Label = 'while starting the installer'; Case = 'start' }
        ) {
            if ($Case -eq 'unpack') { Mock Expand-SwReleaseArchive { throw 'boom' } }
            else { $script:InstallerAction = { throw 'boom' } }
            $result = Invoke-Update
            $result.Code | Should -Be 1
            $result.Text | Should -Match (Said 'Sweepr was not updated: boom')
            $result.Text | Should -Not -Match 'up to date|Updated Sweepr|If this happens again'
            @(Get-Left).Count | Should -Be 0
        }

        It 'S-18 reports a program that does not start and does not claim success' {
            $script:InstallerAction = { throw 'Cannot use C:\Example\powershell.exe: it is not there. Nothing was changed.' }
            $result = Invoke-Update
            $result.Code | Should -Be 1
            $result.Text | Should -Match (Said 'Cannot use C:\Example\powershell.exe: it is not there. Nothing was changed.')
            $result.Text | Should -Not -Match 'up to date|Updated Sweepr|Sweepr was not updated'
        }

        It 'LE-8 creates nothing in the TEMP folder of the environment' {
            $trap = New-Dir (P $script:Base 'trap')
            $old = @($env:TEMP, $env:TMP)
            try {
                $env:TEMP = $trap
                $env:TMP = $trap
                $null = Invoke-Update
            }
            finally {
                [System.Environment]::SetEnvironmentVariable('TEMP', $old[0])
                [System.Environment]::SetEnvironmentVariable('TMP', $old[1])
            }
            $script:Starts[0].Installer.StartsWith($script:Temp, [System.StringComparison]::Ordinal) | Should -BeTrue
            @(Get-ChildItem -LiteralPath $trap -Force).Count | Should -Be 0
        }
    }

    Context 'an address that is not allowed' {
        It 'LF-1 S-8 says M-11 and then M-57 when <Label> leads to another host' -ForEach @(
            @{ Label = 'the release list'; Which = 'api' }
            @{ Label = 'the checksum file'; Which = 'sums' }
            @{ Label = 'the archive'; Which = 'zip' }
        ) {
            $address = switch ($Which) {
                'api' { $script:Api }
                'sums' { Get-Address '2.0.0' 'SHA256SUMS.txt' }
                'zip' { Get-Address '2.0.0' 'sweepr-2.0.0-x64.zip' }
            }
            Set-Answer $address -Status 302 -Location 'https://evil.test/x?sig=geheim'
            $result = Invoke-Update
            $result.Code | Should -Be 1
            $refused = $result.Text.IndexOf('Download refused: https://evil.test is not an allowed address. Nothing was changed.')
            $hint = $result.Text.IndexOf($script:M57)
            $refused | Should -BeGreaterOrEqual 0 -Because $result.Text
            $hint | Should -BeGreaterThan $refused -Because $result.Text
            $result.Text | Should -Not -Match 'geheim'
            @($script:Asked | Where-Object { $_ -like '*evil.test*' }).Count | Should -Be 0
            $script:Starts.Count | Should -Be 0
            @(Get-Left).Count | Should -Be 0
        }

        It 'LF-1 adds no M-57 after another failure' {
            Publish '2.0.0' -Sum ('0' * 64)
            $result = Invoke-Update
            $result.Text | Should -Match 'published checksum'
            $result.Text | Should -Not -Match 'If this happens again'
        }
    }

    Context 'debug output' {
        BeforeEach {
            $script:SweeprDebugLogFile = P $script:Base 'debug.log'
            $address = Get-Address '2.0.0' 'sweepr-2.0.0-x64.zip'
            Set-Answer ($script:Assets + '?sig=geheim') -Bytes $script:Zip
            Set-Answer $address -Status 302 -Location ($script:Assets + '?sig=geheim')
        }

        It 'LF-4 writes addresses, status, size, hash and duration with --debug' {
            $result = Invoke-Update -DebugMode
            $result.Code | Should -Be 0
            $debug = @($result.Text -split "`n" | Where-Object { $_ -match '\[DEBUG\]' }) -join "`n"
            $debug | Should -Match ([regex]::Escape('https://api.github.com/repos/brummilab/sweepr/releases'))
            $debug | Should -Match ([regex]::Escape((Get-Address '2.0.0' 'sweepr-2.0.0-x64.zip')))
            $debug | Should -Match ([regex]::Escape($script:Assets))
            $debug | Should -Match '302'
            $debug | Should -Match '200'
            $debug | Should -Match (Get-Sha $script:Zip)
            $debug | Should -Match ('\b' + $script:Zip.Length + '\b')
            $debug | Should -Match '\d ?(ms|s)\b'
        }

        It 'LF-4 writes no query part and no access key' {
            $result = Invoke-Update -DebugMode
            $result.Text | Should -Match '\[DEBUG\]'
            $result.Text | Should -Not -Match 'geheim|sig=|per_page'
            if ([System.IO.File]::Exists($script:SweeprDebugLogFile)) {
                [System.IO.File]::ReadAllText($script:SweeprDebugLogFile) | Should -Not -Match 'geheim|sig=|per_page'
            }
        }

        It 'LF-4 writes no debug lines without --debug' {
            $result = Invoke-Update
            $result.Code | Should -Be 0
            $result.Text | Should -Not -Match '\[DEBUG\]|geheim'
        }
    }
}
