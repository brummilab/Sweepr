# Sweepr - tests for the report of left behind folders in lib\uninstall\inventory.ps1: which folders it names, when a
# folder counts as left behind, and whether it may be measured and shown.
#
# Seams used with Mock: Get-SwUninstallEntryState, Get-SwUninstallOwnership, Get-SwUninstallProcessTable,
# Test-SwUninstallFolderName (TestDrive lies under AppData on Windows and would always be Unclear),
# Test-SwUninstallFixedDrive, Resolve-SwSafePath and Read-SwRegistryKey for the two tests with real ownership. The folders
# lie in TestDrive.
#
# Platform notes:
#   - Links are junctions on Windows and symbolic links elsewhere. A test that cannot create a link is skipped.

BeforeDiscovery {
    $script:GameFolders = @('roms', 'saves', 'states', 'bios', 'games', 'gog games', 'steamapps', 'Saves')
    $script:GameFiles = @('goggame-123456.info', 'galaxy-2.0.db', 'libraryfolder.vdf')
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'inventory.ps1'))
    $script:OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $script:WorkCounter = 0
    $script:Links = [System.Collections.Generic.List[string]]::new()
    $script:KeyRoot = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    $script:SavedContentSeconds = $script:SwUninstallContentSeconds

    function script:New-Work {
        $script:WorkCounter++
        $path = Join-Path $TestDrive ('w' + $script:WorkCounter)
        [void][System.IO.Directory]::CreateDirectory($path)
        $path
    }
    function script:New-File([string]$Path) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, 'x')
        $Path
    }
    # A folder as an uninstaller leaves it: the uninstaller and a log.
    function script:New-Left([string]$Name = 'App') {
        $folder = Join-Path (New-Work) $Name
        [void](New-File (Join-Path $folder 'uninstall.exe'))
        [void](New-File (Join-Path $folder 'log.txt'))
        $folder
    }
    function script:New-TestLink([string]$Link, [string]$Target) {
        try {
            if ($script:OnWindows -and [System.IO.Directory]::Exists($Target)) { [void](New-Item -ItemType Junction -Path $Link -Target $Target -ErrorAction Stop) }
            else { [void](New-Item -ItemType SymbolicLink -Path $Link -Target $Target -ErrorAction Stop) }
        }
        catch { return $false }
        $script:Links.Add($Link)
        $true
    }
    function script:Clear-TestLinks {
        foreach ($link in @($script:Links)) {
            try {
                if ($script:OnWindows -and [System.IO.Directory]::Exists($link)) { [System.IO.Directory]::Delete($link, $false) }
                else { [System.IO.File]::Delete($link) }
            }
            catch { $null = $_ }
        }
        $script:Links.Clear()
    }
    function script:New-Program {
        param([string]$KeyName = 'App', $Location, [bool]$OwnsFolder = $true, [string]$Source = 'Registry', [string[]]$ExtraKeys = @())
        $key = $script:KeyRoot + '\' + $KeyName
        [pscustomobject]@{ Id = 'registry:' + $key; Name = $KeyName; Version = '1.0'; Publisher = 'Contoso'; PublisherDisplay = $null; Source = $Source
            InstallLocation = $Location; SizeBytes = $null; RegistryKey = $key; KeyName = $KeyName; UninstallString = 'C:\Tools\uninstall.exe'
            QuietUninstallString = $null; WindowsInstaller = $false; PackageFullName = $null; MergedKeys = @(@($key) + $ExtraKeys); Selectable = $true; OwnsFolder = $OwnsFolder }
    }
    function script:New-Outcome($Program, [string]$Result = 'Removed', [bool]$Restart = $false) {
        $value = $null
        if ($Result) { $value = [pscustomobject]@{ Result = $Result; Detail = ''; ExitCode = 0; RestartNeeded = $Restart; StopReason = $null; Launch = $null } }
        [pscustomobject]@{ Program = $Program; Result = $value }
    }
    function script:New-Claim([string]$KeyPath, [string[]]$Folders = @(), [string[]]$Texts = @()) {
        [pscustomobject]@{ KeyPath = $KeyPath; Texts = @($Texts); Folders = @($Folders) }
    }
    function script:Get-Report([object[]]$Outcomes) { @(Get-SwUninstallFolderReport -Outcomes $Outcomes) }
    # The one row of the report for a single removed program with this folder.
    function script:Get-Row($Folder) { @(Get-Report @(New-Outcome (New-Program -Location $Folder))) }
    # An empty report arrives as $null, which @() alone would count as one row.
    function script:Assert-Check($Rows, [string]$Reason) {
        $list = @($Rows | Where-Object { $null -ne $_ })
        $list.Count | Should -Be 1
        $list[0].Status | Should -BeExactly 'CheckYourself'
        $list[0].Reason | Should -BeExactly $Reason
    }
    function script:Assert-Left($Rows) {
        $list = @($Rows | Where-Object { $null -ne $_ })
        $list.Count | Should -Be 1
        $list[0].Status | Should -BeExactly 'LeftBehind'
        $list[0].Reason | Should -BeExactly ''
    }
}

Describe 'Uninstall inventory: folder report' {
    BeforeEach {
        $script:Present = @()
        $script:Claims = @()
        $script:OwnershipComplete = $true
        $script:HasUnknown = $false
        $script:Processes = @([pscustomobject]@{ ProcessId = 1; ParentProcessId = 0; CreationDate = [datetime]::Now; Name = 'idle.exe'; ExecutablePath = 'C:\Windows\idle.exe' })
        $script:Classes = @{}
        $script:FinalPaths = @{}
        $script:Config = @{ ConfigPath = (Join-Path (New-Work) 'config'); CachePath = (Join-Path (New-Work) 'cache'); WhitelistFile = '' }
        $script:SwUninstallContentSeconds = $script:SavedContentSeconds
        Mock Get-SwUninstallEntryState { if ($script:Present -contains $KeyPath) { 'Present' } else { 'Gone' } }
        Mock Get-SwUninstallOwnership { [pscustomobject]@{ Complete = $script:OwnershipComplete; HasUnknownLocation = $script:HasUnknown; Entries = @($script:Claims) } }
        Mock Get-SwUninstallProcessTable { $script:Processes }
        Mock Test-SwUninstallFolderName { if ($script:Classes.ContainsKey($Path)) { $script:Classes[$Path] } else { 'Candidate' } }
        Mock Test-SwUninstallFixedDrive { $true }
        Mock Resolve-SwSafePath { if ($script:FinalPaths.ContainsKey($Path)) { $script:FinalPaths[$Path] } else { $Path } }
        Mock Measure-SwUninstallFolder { throw 'the report does not measure' }
    }
    AfterEach {
        Clear-TestLinks
        $script:SwUninstallContentSeconds = $script:SavedContentSeconds
    }

    Context 'which folders are named (UB-18)' {
        It 'UB-21 names a folder with only the uninstaller and a log as left behind' {
            $folder = New-Left
            $rows = @(Get-Row $folder)
            Assert-Left $rows
            $rows[0].Path | Should -BeExactly $folder
            @($rows[0].Names) | Should -Be @('App')
            $rows[0].Measurable | Should -BeTrue
            $rows[0].HasHiddenCharacters | Should -BeFalse
        }

        It 'UB-18 names the folder of an already removed program' {
            Assert-Left (Get-Report @(New-Outcome (New-Program -Location (New-Left)) 'AlreadyRemoved'))
        }

        It 'UB-18 names nothing for the result [<_>]' -ForEach @('StillInstalled', 'Failed', 'Unproven', 'TimedOut', 'Cancelled', 'Skipped', 'Preview', '') {
            @(Get-Report @(New-Outcome (New-Program -Location (New-Left)) $_)).Count | Should -Be 0
        }

        It 'UB-18 names nothing while one of the merged keys is still present' {
            $other = $script:KeyRoot + '\Second'
            $script:Present = @($other)
            @(Get-Report @(New-Outcome (New-Program -Location (New-Left) -ExtraKeys @($other)))).Count | Should -Be 0
        }

        It 'UB-18 names nothing for a store app' {
            @(Get-Report @(New-Outcome (New-Program -Location (New-Left) -Source 'WindowsStore'))).Count | Should -Be 0
        }

        It 'UB-18 names nothing for a program without an install folder' {
            @(Get-Report @(New-Outcome (New-Program -Location $null))).Count | Should -Be 0
        }

        It 'UB-18 names nothing when the folder is gone' {
            @(Get-Row (Join-Path $TestDrive 'gone')).Count | Should -Be 0
        }

        It 'UB-18 names nothing when a file lies at the place of the folder' {
            @(Get-Row (New-File (Join-Path (New-Work) 'file'))).Count | Should -Be 0
        }

        It 'UB-18 names a folder of two programs once with both names' {
            $folder = New-Left
            $rows = @(Get-Report @((New-Outcome (New-Program -KeyName 'One' -Location $folder)), (New-Outcome (New-Program -KeyName 'Two' -Location $folder))))
            Assert-Left $rows
            @($rows[0].Names | Sort-Object) | Should -Be @('One', 'Two')
        }

        It 'UB-18 names every folder of several programs' {
            $first = New-Left
            $second = New-Left
            $rows = @(Get-Report @((New-Outcome (New-Program -KeyName 'One' -Location $first)), (New-Outcome (New-Program -KeyName 'Two' -Location $second))))
            @($rows | ForEach-Object { $_.Path } | Sort-Object) | Should -Be @(@($first, $second) | Sort-Object)
        }
    }

    Context 'conditions 1 to 3' {
        It 'UB-21 (1) is CheckYourself for a folder of class <_>' -ForEach @('Unclear', 'Blocked') {
            $folder = New-Left
            $script:Classes[$folder] = $_
            Assert-Check (Get-Row $folder) 'folder class'
        }

        It 'UB-21 (2) is CheckYourself for a folder that is a link' {
            $link = Join-Path (New-Work) 'link'
            if (-not (New-TestLink $link (New-Left))) { Set-ItResult -Skipped -Because 'no link can be created'; return }
            $rows = @(Get-Row $link)
            Assert-Check $rows 'path not usable'
            $rows[0].Measurable | Should -BeFalse
        }

        It 'UB-21 (2) is CheckYourself and not measurable for a drive that is not fixed' {
            Mock Test-SwUninstallFixedDrive { $false }
            $rows = @(Get-Row (New-Left))
            Assert-Check $rows 'path not usable'
            $rows[0].Measurable | Should -BeFalse
        }

        It 'S-10 marks a path with a hidden character and does not measure it' {
            $folder = New-Left ('App' + [char]0x200B)
            $rows = @(Get-Row $folder)
            Assert-Check $rows 'path not usable'
            $rows[0].HasHiddenCharacters | Should -BeTrue
            $rows[0].Measurable | Should -BeFalse
        }

        It 'UB-21 (2) is CheckYourself and not measurable without a final spelling' {
            $folder = New-Left
            Mock Resolve-SwSafePath { $null }
            $rows = @(Get-Row $folder)
            Assert-Check $rows 'path not usable'
            $rows[0].Measurable | Should -BeFalse
        }

        It 'UB-21 (2) is CheckYourself when the final spelling is <_>' -ForEach @('Unclear', 'Blocked') {
            $folder = New-Left
            $final = Join-Path (New-Work) 'final'
            $script:FinalPaths[$folder] = $final
            $script:Classes[$final] = $_
            $rows = @(Get-Row $folder)
            Assert-Check $rows 'path not usable'
            $rows[0].Measurable | Should -Be ($_ -ne 'Blocked')
        }

        It 'UB-22 does not measure a folder that is Blocked' {
            $folder = New-Left
            $script:Classes[$folder] = 'Blocked'
            @(Get-Row $folder)[0].Measurable | Should -BeFalse
        }

        It 'UB-22 measures a folder that is Unclear' {
            $folder = New-Left
            $script:Classes[$folder] = 'Unclear'
            @(Get-Row $folder)[0].Measurable | Should -BeTrue
        }

        It 'UB-21 (3) is CheckYourself for the program folder of Sweepr' {
            Assert-Check (Get-Row $script:RepoRoot) 'sweepr folder'
        }

        It 'UB-21 (3) is CheckYourself for a folder <Label> the <Key>' -ForEach @(
            @{ Label = 'equal to'; Key = 'ConfigPath' }, @{ Label = 'under'; Key = 'ConfigPath' }, @{ Label = 'over'; Key = 'ConfigPath' }
            @{ Label = 'equal to'; Key = 'CachePath' }, @{ Label = 'under'; Key = 'CachePath' }, @{ Label = 'over'; Key = 'CachePath' }
        ) {
            $folder = New-Left
            if ($Label -eq 'equal to') { $script:Config[$Key] = $folder }
            elseif ($Label -eq 'over') { $script:Config[$Key] = Join-Path $folder 'data' }
            else {
                $script:Config[$Key] = $folder
                $folder = Join-Path $folder 'sub'
                [void](New-File (Join-Path $folder 'log.txt'))
            }
            Assert-Check (Get-Row $folder) 'sweepr folder'
        }
    }

    Context 'conditions 4 to 6' {
        It 'UB-21 (4) is CheckYourself when a program naming the folder needs a restart' {
            $folder = New-Left
            $rows = @(Get-Report @((New-Outcome (New-Program -KeyName 'One' -Location $folder)), (New-Outcome (New-Program -KeyName 'Two' -Location $folder) 'Removed' $true)))
            Assert-Check $rows 'restart pending'
        }

        It 'UB-21 (5) is CheckYourself unless every program naming the folder owns it' {
            $folder = New-Left
            $rows = @(Get-Report @((New-Outcome (New-Program -KeyName 'One' -Location $folder)), (New-Outcome (New-Program -KeyName 'Two' -Location $folder -OwnsFolder $false))))
            Assert-Check $rows 'ownership not proven'
        }

        It 'UB-21 (6) is CheckYourself when another installation of the run lies inside' {
            $folder = New-Left
            $inside = Join-Path $folder 'plugin'
            [void](New-File (Join-Path $inside 'log.txt'))
            $rows = @(Get-Report @((New-Outcome (New-Program -KeyName 'Outer' -Location $folder)), (New-Outcome (New-Program -KeyName 'Inner' -Location $inside) 'StillInstalled')))
            Assert-Check $rows 'another installation inside or above'
        }

        It 'UB-21 (6) is CheckYourself when another installation of the run lies above' {
            $folder = New-Left
            $rows = @(Get-Report @((New-Outcome (New-Program -KeyName 'Inner' -Location $folder)), (New-Outcome (New-Program -KeyName 'Outer' -Location (Split-Path -Parent $folder)) 'Failed')))
            Assert-Check $rows 'another installation inside or above'
        }

        It 'UB-21 (6) ignores a folder that only starts like this one' {
            $folder = New-Left
            $sibling = $folder + '2'
            [void](New-File (Join-Path $sibling 'log.txt'))
            $rows = @(Get-Report @((New-Outcome (New-Program -KeyName 'One' -Location $folder)), (New-Outcome (New-Program -KeyName 'Two' -Location $sibling) 'StillInstalled')))
            Assert-Left $rows
        }
    }

    Context 'condition 6 in both spellings' {
        BeforeEach {
            $script:Folder = New-Left
            # Another installation of the run, typed somewhere else.
            $script:Other = Join-Path (New-Work) 'OTHER~1'
            [void](New-File (Join-Path $script:Other 'log.txt'))
            function script:Get-PairReport($OtherLocation) {
                @(Get-Report @((New-Outcome (New-Program -KeyName 'One' -Location $script:Folder)), (New-Outcome (New-Program -KeyName 'Two' -Location $OtherLocation) 'StillInstalled')))
            }
        }

        It 'UB-21 (6) is CheckYourself when the final spelling of another installation lies inside' {
            $inside = Join-Path $script:Folder 'plugin'
            [void](New-File (Join-Path $inside 'log.txt'))
            $script:FinalPaths[$script:Other] = $inside
            Assert-Check (Get-PairReport $script:Other) 'another installation inside or above'
        }

        It 'UB-21 (6) is CheckYourself when the final spelling of another installation lies above' {
            $script:FinalPaths[$script:Other] = Split-Path -Parent $script:Folder
            Assert-Check (Get-PairReport $script:Other) 'another installation inside or above'
        }

        It 'UB-21 (6) is CheckYourself when another installation lies inside the final spelling of this folder' {
            $final = Join-Path (New-Work) 'final'
            $inside = Join-Path $final 'plugin'
            [void](New-File (Join-Path $inside 'log.txt'))
            $script:FinalPaths[$script:Folder] = $final
            Assert-Check (Get-PairReport $inside) 'another installation inside or above'
        }

        It 'UB-21 (6) is CheckYourself when the existing folder of another installation cannot be resolved' {
            $script:FinalPaths[$script:Other] = $null
            Assert-Check (Get-PairReport $script:Other) 'another installation inside or above'
        }

        It 'UB-21 (6) ignores another installation that does not exist and lies elsewhere' {
            Assert-Left (Get-PairReport (Join-Path (New-Work) 'gone'))
        }
    }

    Context 'condition 7' {
        BeforeEach { $script:Folder = New-Left }

        It 'UB-21 (7) is CheckYourself when the ownership is incomplete' {
            $script:OwnershipComplete = $false
            Assert-Check (Get-Row $script:Folder) 'ownership could not be verified'
        }

        It 'UB-21 (7) is CheckYourself when another entry has a folder <_> it' -ForEach @('equal to', 'below', 'above') {
            $other = $script:Folder
            if ($_ -eq 'below') { $other = Join-Path $script:Folder 'sub' }
            if ($_ -eq 'above') { $other = Split-Path -Parent $script:Folder }
            $script:Claims = @(New-Claim ($script:KeyRoot + '\Other') @($other))
            Assert-Check (Get-Row $script:Folder) 'claimed by another entry'
        }

        It 'UB-21 (7) is CheckYourself when <Key> claims the folder' -ForEach @(
            @{ Key = 'package:Contoso.App_1_x64__a' }, @{ Key = 'service:ContosoSvc' }
        ) {
            $script:Claims = @(New-Claim $Key @($script:Folder))
            Assert-Check (Get-Row $script:Folder) 'claimed by another entry'
        }

        It 'UB-21 (7) is CheckYourself when a command of another entry names the folder followed by <Label>' -ForEach @(
            @{ Label = 'a backslash'; Separator = '\' }, @{ Label = 'a slash'; Separator = '/' }
        ) {
            $text = 'host.exe --plugin ' + $script:Folder + $Separator + 'plugin.bin'
            $script:Claims = @(New-Claim ($script:KeyRoot + '\Other') @() @($text))
            Assert-Check (Get-Row $script:Folder) 'claimed by another entry'
        }

        It 'UB-21 (7) is CheckYourself when another entry claims the final spelling' {
            $final = Join-Path (New-Work) 'final'
            $script:FinalPaths[$script:Folder] = $final
            $script:Claims = @(New-Claim ($script:KeyRoot + '\Other') @($final))
            Assert-Check (Get-Row $script:Folder) 'claimed by another entry'
        }

        It 'UB-21 (7) compares a claimed folder <_> it without case' -ForEach @('equal to', 'below', 'above') {
            $other = $script:Folder
            if ($_ -eq 'below') { $other = Join-Path $script:Folder 'sub' }
            if ($_ -eq 'above') { $other = Split-Path -Parent $script:Folder }
            $script:Claims = @(New-Claim ($script:KeyRoot + '\Other') @($other.ToUpperInvariant()))
            Assert-Check (Get-Row $script:Folder) 'claimed by another entry'
        }

        It 'UB-21 (7) compares the folder named in a command of another entry without case' {
            $text = 'host.exe --plugin ' + $script:Folder.ToUpperInvariant() + '\plugin.bin'
            $script:Claims = @(New-Claim ($script:KeyRoot + '\Other') @() @($text))
            Assert-Check (Get-Row $script:Folder) 'claimed by another entry'
        }

        It 'UB-21 (7) compares a claim of the final spelling without case' {
            $final = Join-Path (New-Work) 'final'
            $script:FinalPaths[$script:Folder] = $final
            $script:Claims = @(New-Claim ($script:KeyRoot + '\Other') @($final.ToUpperInvariant()))
            Assert-Check (Get-Row $script:Folder) 'claimed by another entry'
        }

        It 'UB-21 (7) ignores a sibling folder that only starts like this one' {
            $script:Claims = @(New-Claim ($script:KeyRoot + '\Other') @($script:Folder + '2') @($script:Folder + '2\a.exe'))
            Assert-Left (Get-Row $script:Folder)
        }

        It 'UB-21 (7) ignores the entries of the removed programs themselves' {
            $second = $script:KeyRoot + '\Second'
            $script:Claims = @((New-Claim ($script:KeyRoot + '\App') @($script:Folder) @($script:Folder + '\uninstall.exe')), (New-Claim $second @($script:Folder)))
            Assert-Left (Get-Report @(New-Outcome (New-Program -Location $script:Folder -ExtraKeys @($second))))
        }
    }

    Context 'condition 8' {
        BeforeEach { $script:Folder = New-Left }

        It 'UB-21 (8) is CheckYourself when a process runs from the folder' {
            $script:Processes += [pscustomobject]@{ ProcessId = 2; ParentProcessId = 0; CreationDate = [datetime]::Now; Name = 'app.exe'; ExecutablePath = (Join-Path $script:Folder 'app.exe') }
            Assert-Check (Get-Row $script:Folder) 'in use'
        }

        It 'UB-21 (8) is CheckYourself when the process table fails' {
            Mock Get-SwUninstallProcessTable { $null }
            Assert-Check (Get-Row $script:Folder) 'in use'
        }

        It 'UB-21 (8) ignores a process in a sibling folder and one without a program path' {
            $script:Processes += [pscustomobject]@{ ProcessId = 2; ParentProcessId = 0; CreationDate = [datetime]::Now; Name = 'app.exe'; ExecutablePath = (Join-Path ($script:Folder + '2') 'app.exe') }
            $script:Processes += [pscustomobject]@{ ProcessId = 3; ParentProcessId = 0; CreationDate = $null; Name = 'system'; ExecutablePath = $null }
            Assert-Left (Get-Row $script:Folder)
        }
    }

    Context 'condition 9' {
        BeforeEach { $script:Folder = New-Left }

        It 'UB-21 (9) has a limit of 2 seconds for the content' {
            $script:SavedContentSeconds | Should -Be 2
        }

        It 'UB-21 (9) is CheckYourself for a folder <_> deep in the content' -ForEach $script:GameFolders {
            [void][System.IO.Directory]::CreateDirectory((Join-Path (Join-Path (Join-Path $script:Folder 'a') 'b') $_))
            Assert-Check (Get-Row $script:Folder) 'content not cleared'
        }

        It 'UB-21 (9) is CheckYourself for a file <_>' -ForEach $script:GameFiles {
            [void](New-File (Join-Path (Join-Path $script:Folder 'a') $_))
            Assert-Check (Get-Row $script:Folder) 'content not cleared'
        }

        It 'UB-21 (9) is CheckYourself for a link in the content' {
            if (-not (New-TestLink (Join-Path $script:Folder 'link') (New-Work))) { Set-ItResult -Skipped -Because 'no link can be created'; return }
            Assert-Check (Get-Row $script:Folder) 'content not cleared'
        }

        It 'UB-21 (9) is CheckYourself when the time limit is zero' {
            $script:SwUninstallContentSeconds = 0
            Assert-Check (Get-Row $script:Folder) 'content not cleared'
        }

        It 'UB-21 (9) is CheckYourself for more than 4096 entries' {
            for ($i = 0; $i -lt 4097; $i++) { [System.IO.File]::WriteAllText((Join-Path $script:Folder ('f' + $i + '.txt')), '') }
            $script:SwUninstallContentSeconds = 60
            Assert-Check (Get-Row $script:Folder) 'content not cleared'
        }

        It 'UB-21 (9) stays left behind with ordinary subfolders and files' {
            [void](New-File (Join-Path (Join-Path $script:Folder 'data') 'settings.ini'))
            [void](New-File (Join-Path $script:Folder 'goggame.txt'))
            Assert-Left (Get-Row $script:Folder)
        }

        It 'UB-21 (9) stays left behind with the file [<_>], which only begins like a game file' -ForEach @(
            'goggame-123456.info.bak', 'goggame-123456.information', 'goggame-123456.txt'
            'galaxy-2.0.db.bak', 'galaxy-2.0.db-old', 'galaxy-2.0.txt'
            'libraryfolder.vdf.bak', 'libraryfolder.vdfx', 'libraryfolder.txt'
        ) {
            [void](New-File (Join-Path $script:Folder $_))
            Assert-Left (Get-Row $script:Folder)
        }

        It 'UB-21 (9) stays left behind with the subfolder [<_>], which only begins like a game folder' -ForEach @(
            'roms-old', 'romsx', 'saves-old', 'savesx', 'states-old', 'statesx', 'bios-old', 'biosx'
            'games-old', 'gamesettings', 'gog games-old', 'gog gamesx', 'steamapps-old', 'steamappsx'
        ) {
            [void](New-File (Join-Path (Join-Path $script:Folder $_) 'readme.txt'))
            Assert-Left (Get-Row $script:Folder)
        }
    }

    Context 'condition 10' {
        BeforeEach {
            $script:Folder = New-Left
            $script:HasUnknown = $true
        }

        It 'UB-21 (10) is CheckYourself for <_> when an installation is unknown' -ForEach @('app.dll', 'app.exe', 'driver.sys', 'sub\app.dll', 'sub\uninstall.exe') {
            $path = $script:Folder
            foreach ($part in $_.Split('\')) { $path = Join-Path $path $part }
            [void](New-File $path)
            Assert-Check (Get-Row $script:Folder) 'unknown installations'
        }

        It 'UB-21 (10) allows the uninstaller files directly in the folder' {
            foreach ($name in 'unins000.exe', 'uninst.exe', 'uninstall.exe', 'uninstall.dll') { [void](New-File (Join-Path $script:Folder $name)) }
            Assert-Left (Get-Row $script:Folder)
        }

        It 'UB-21 (10) allows program files when every installation is known' {
            $script:HasUnknown = $false
            [void](New-File (Join-Path $script:Folder 'app.dll'))
            Assert-Left (Get-Row $script:Folder)
        }
    }

    Context 'first violated condition' {
        It 'UB-21 gives <Reason> for <Label>' -ForEach @(
            @{ Label = 'an unclear folder that also needs a restart'; Unclear = $true; Restart = $true; Owns = $true; Claimed = $false; Running = $false; Reason = 'folder class' }
            @{ Label = 'a restart without proof of ownership'; Unclear = $false; Restart = $true; Owns = $false; Claimed = $false; Running = $false; Reason = 'restart pending' }
            @{ Label = 'no proof of ownership and a claim'; Unclear = $false; Restart = $false; Owns = $false; Claimed = $true; Running = $false; Reason = 'ownership not proven' }
            @{ Label = 'a claim and a running process'; Unclear = $false; Restart = $false; Owns = $true; Claimed = $true; Running = $true; Reason = 'claimed by another entry' }
        ) {
            $folder = New-Left
            if ($Unclear) { $script:Classes[$folder] = 'Unclear' }
            if ($Claimed) { $script:Claims = @(New-Claim ($script:KeyRoot + '\Other') @($folder)) }
            if ($Running) { $script:Processes += [pscustomobject]@{ ProcessId = 2; ParentProcessId = 0; CreationDate = [datetime]::Now; Name = 'a'; ExecutablePath = (Join-Path $folder 'a.exe') } }
            Assert-Check (Get-Report @(New-Outcome (New-Program -Location $folder -OwnsFolder $Owns) 'Removed' $Restart)) $Reason
        }
    }
}

Describe 'Uninstall inventory: folder report with the real claims' {
    BeforeEach {
        $script:Config = @{ ConfigPath = (Join-Path (New-Work) 'config'); CachePath = (Join-Path (New-Work) 'cache'); WhitelistFile = '' }
        $script:Folder = New-Left
        [void](New-File (Join-Path $script:Folder 'app.dll'))
        $script:OtherValues = $null
        function script:Get-AppxPackage {
            [CmdletBinding()] param([Parameter(Position = 0)][string]$Name, [string]$Publisher, [switch]$AllUsers, [string]$User, $PackageTypeFilter, $Volume)
        }
        Mock Get-AppxPackage { }
        Mock Get-SwUninstallOtherUserEntries { [pscustomobject]@{ Entries = @(); Complete = $true; RootsRead = 0 } }
        Mock Get-SwUninstallServicePaths { }
        Mock Get-SwUninstallEntryState { 'Gone' }
        Mock Get-SwUninstallSystemFolder { 'C:\Windows\System32' }
        Mock Get-SwUninstallUserFolders { }
        Mock Get-SwUninstallProcessTable { [pscustomobject]@{ ProcessId = 1; ParentProcessId = 0; CreationDate = [datetime]::Now; Name = 'idle.exe'; ExecutablePath = 'C:\Windows\idle.exe' } }
        Mock Test-SwUninstallFolderName { 'Candidate' }
        Mock Test-SwUninstallFixedDrive { $true }
        Mock Resolve-SwSafePath { $Path }
        Mock Read-SwRegistryKey {
            if ($Hive -ne 'LocalMachine' -or $null -eq $script:OtherValues) { return $null }
            if ($Path -eq 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall') { return [pscustomobject]@{ Values = @(); SubKeyNames = @('Other') } }
            if ($Path -eq 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Other') {
                $list = @($script:OtherValues.Keys | ForEach-Object { [pscustomobject]@{ Name = $_; Kind = 'String'; Data = $script:OtherValues[$_] } })
                return [pscustomobject]@{ Values = $list; SubKeyNames = @() }
            }
            $null
        }
    }

    It 'UB-21 is left behind without other entries' {
        Assert-Left (Get-Report @(New-Outcome (New-Program -Location $script:Folder)))
    }

    It 'UB-21 (10) is CheckYourself with an MSI entry without an install folder and a program file in the folder' {
        $script:OtherValues = @{ DisplayName = 'Contoso Msi'; UninstallString = 'MsiExec.exe /X{11111111-2222-3333-4444-555555555555}' }
        Assert-Check (Get-Report @(New-Outcome (New-Program -Location $script:Folder))) 'unknown installations'
    }

    It 'UB-20 UB-21 (7) is CheckYourself when another entry names the folder through a second spelling in <_>' -ForEach @('InstallLocation', 'UninstallString') {
        # The second spelling exists, as an 8.3 name or a junction does.
        $script:Alias = Join-Path (New-Work) 'APP~1'
        [void](New-File (Join-Path $script:Alias 'unins.exe'))
        Mock Resolve-SwSafePath { if ($Path -eq $script:Alias) { $script:Folder } else { $Path } }
        $value = $script:Alias
        if ($_ -eq 'UninstallString') { $value = '"' + (Join-Path $script:Alias 'unins.exe') + '"' }
        $script:OtherValues = @{ DisplayName = 'Contoso Other'; $_ = $value }
        Assert-Check (Get-Report @(New-Outcome (New-Program -Location $script:Folder))) 'claimed by another entry'
    }

    It 'UB-20 UB-21 (7) is CheckYourself when the existing folder of another entry cannot be resolved' {
        $script:Alias = Join-Path (New-Work) 'APP~1'
        [void](New-File (Join-Path $script:Alias 'log.txt'))
        Mock Resolve-SwSafePath { if ($Path -ne $script:Alias) { $Path } }
        $script:OtherValues = @{ DisplayName = 'Contoso Other'; InstallLocation = $script:Alias }
        Assert-Check (Get-Report @(New-Outcome (New-Program -Location $script:Folder))) 'ownership could not be verified'
    }

    It 'UB-20 UB-1a is CheckYourself when only the <_> reading of another machine entry names the folder' -ForEach @('process', 'machine') {
        $saved = $env:windir
        try {
            $elsewhere = Join-Path (New-Work) 'elsewhere'
            $env:windir = $elsewhere
            $script:MachineWindir = $script:Folder
            if ($_ -eq 'process') { $env:windir = $script:Folder; $script:MachineWindir = $elsewhere }
            Mock Get-SwUninstallMachineVariable { if ($Name -eq 'windir') { $script:MachineWindir } }
            $script:OtherValues = @{ DisplayName = 'Contoso Other'; UninstallString = '%windir%' + [System.IO.Path]::DirectorySeparatorChar + 'other.exe' }
            Assert-Check (Get-Report @(New-Outcome (New-Program -Location $script:Folder))) 'claimed by another entry'
        }
        finally {
            if ($null -eq $saved) { $saved = [NullString]::Value }
            [System.Environment]::SetEnvironmentVariable('windir', $saved)
        }
    }

    It 'UB-21 (7) is CheckYourself for the folder another entry loads a library from' {
        $script:OtherValues = @{ DisplayName = 'Contoso Host'; UninstallString = 'rundll32 ' + (Join-Path $script:Folder 'un.dll') + ',Del' }
        Assert-Check (Get-Report @(New-Outcome (New-Program -Location $script:Folder))) 'claimed by another entry'
    }
}
