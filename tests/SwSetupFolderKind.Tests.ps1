# Sweepr - tests for Get-SwSetupFolderKind in lib\setup\folder.ps1: what a folder holds, which decides what an
# installation, update or removal may do with it.
#
# Every folder is built below TestDrive. Nothing is mocked: the function only reads.
#
# Platform notes:
#   - Links are junctions on Windows and symbolic links elsewhere.
#   - The test with file modes runs only outside Windows and only for an account that the modes bind; the one with an
#     access rule runs only on Windows.

BeforeDiscovery {
    $script:OnWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
    $script:ModesBind = (-not $script:OnWindows) -and ([System.Environment]::UserName -cne 'root')

    # <00AD> is the invisible soft hyphen, <0130> a capital I with a dot, <212A> the Kelvin sign.
    $script:Lookalikes = @(foreach ($culture in 'en-US', 'tr-TR') {
            @{ Label = 'a work area with a soft hyphen'; Name = '.sweepr-up<00AD>date'; Folder = $true; Culture = $culture }
            @{ Label = 'a file list with a soft hyphen'; Name = 'sweepr-fi<00AD>les.txt'; Folder = $false; Culture = $culture }
            @{ Label = 'a file list with a dotted capital I'; Name = 'sweepr-f<0130>les.txt'; Folder = $false; Culture = $culture }
            @{ Label = 'a kept folder with the Kelvin sign'; Name = '<212A>ept-20270101-120000'; Folder = $true; Culture = $culture }
            @{ Label = 'a Git folder with a soft hyphen'; Name = '.g<00AD>it'; Folder = $true; Culture = $culture }
            @{ Label = 'a Git folder with a dotted capital I'; Name = '.g<0130>t'; Folder = $true; Culture = $culture }
        })

    $script:NotKept = @(
        @{ Name = 'kept-files' }
        @{ Name = 'kept-2027' }
        @{ Name = 'kept-20270101' }
        @{ Name = 'kept-20270101-120000x' }
        @{ Name = 'kept-20270101-120000-' }
        @{ Name = 'my-kept-20270101-120000' }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Module = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'folder.ps1')
    if ([System.IO.File]::Exists($script:Module)) { . $script:Module }

    $script:OnWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT

    function script:New-Folder([string]$Path) {
        $null = [System.IO.Directory]::CreateDirectory($Path)
        return $Path
    }
    function script:New-Work { New-Folder (Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))) }

    # Root plus a path with forward slashes.
    function script:Get-Item2([string]$Root, [string]$Relative) {
        return [System.IO.Path]::Combine([string[]](@($Root) + $Relative.Split('/')))
    }
    function script:Add-File([string]$Root, [string]$Relative, [string]$Text = 'content') {
        $path = Get-Item2 $Root $Relative
        $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($path))
        [System.IO.File]::WriteAllText($path, $Text)
    }
    function script:Add-Directory([string]$Root, [string]$Relative) { $null = New-Folder (Get-Item2 $Root $Relative) }

    function script:Get-TextHash([string]$Text) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { return ([System.BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Text)))).Replace('-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
    }
    # A file list that names the given paths with the hash of the default content.
    function script:Get-ListText([string[]]$Paths, [string]$LineEnd = "`n") {
        $lines = foreach ($path in $Paths) { (Get-TextHash 'content') + '  ' + $path + $LineEnd }
        return ($lines -join '')
    }
    function script:Add-Installation([string]$Root, [string[]]$Paths = @('lib/core/base.ps1', 'sweepr.ps1')) {
        foreach ($path in $Paths) { Add-File $Root $path }
        Add-File $Root 'sweepr-files.txt' (Get-ListText $Paths)
    }

    function script:New-Link([string]$Path, [string]$Target) {
        $type = 'SymbolicLink'
        if ($script:OnWindows) { $type = 'Junction' }
        $null = New-Item -ItemType $type -Path $Path -Target $Target -ErrorAction Stop
        $script:Links.Add($Path)
    }

    function script:Get-Snapshot([string]$Root) {
        @([System.IO.Directory]::GetFileSystemEntries($Root, '*', [System.IO.SearchOption]::AllDirectories) | Sort-Object | ForEach-Object {
                $text = ''
                if ([System.IO.File]::Exists($_)) { $text = [System.IO.File]::ReadAllText($_) }
                $_ + '|' + $text
            })
    }
}

Describe 'Setup folder kind' {
    BeforeAll {
        $script:Links = [System.Collections.Generic.List[string]]::new()
    }
    AfterEach {
        foreach ($link in $script:Links) {
            try { [System.IO.File]::Delete($link) }
            catch { [System.IO.Directory]::Delete($link) }
        }
        $script:Links.Clear()
    }

    Context 'missing and unknown' {
        It 'LA-5 gives Missing for a folder that is not there' {
            Get-SwSetupFolderKind -Path (Join-Path (New-Work) 'nothing') | Should -BeExactly 'Missing'
        }

        It 'LA-5 gives Missing before it looks at the names of a package manager' {
            $path = Get-Item2 (New-Work) 'scoop/apps/sweepr/current'
            Get-SwSetupFolderKind -Path $path | Should -BeExactly 'Missing'
        }

        It 'LA-5 gives Unknown for a file' {
            $work = New-Work
            Add-File $work 'program'
            Get-SwSetupFolderKind -Path (Join-Path $work 'program') | Should -BeExactly 'Unknown'
        }

        It 'LA-5 gives Unknown for a folder that cannot be listed' -Skip:(-not $script:ModesBind) {
            $work = New-Folder (Join-Path (New-Work) 'closed')
            Add-File $work 'notes.txt'
            & chmod 000 $work
            try { Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Unknown' }
            finally { & chmod 755 $work }
        }

        It 'LA-5 gives Unknown for a folder that the user may not list' -Skip:(-not $script:OnWindows) {
            $work = New-Folder (Join-Path (New-Work) 'closed')
            Add-File $work 'notes.txt'
            $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            $null = & icacls.exe $work /deny ('*' + $sid + ':(RD)')
            try { Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Unknown' }
            finally { $null = & icacls.exe $work /remove:d ('*' + $sid) }
        }
    }

    Context 'portable copies and package managers' {
        It 'LA-5 gives Portable for a folder with the marker file, also beside a Git folder and a file list' {
            $work = New-Work
            Add-Installation $work
            Add-Directory $work '.git'
            Add-File $work 'sweepr.portable' ''
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Portable'
        }

        It 'LA-5 gives Portable before it looks at the names of a package manager' {
            $work = Get-Item2 (New-Work) 'scoop/apps/sweepr/current'
            Add-File $work 'sweepr.portable' ''
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Portable'
        }

        It 'LA-5 does not count a folder with the name of the marker' {
            $work = New-Work
            Add-Directory $work 'sweepr.portable'
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Foreign'
            Add-Directory $work '.git'
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Clone'
        }

        It 'LA-5 gives winget for a package folder of winget' -ForEach @(
            @{ Relative = 'Microsoft/WinGet/Packages/brummilab.Sweepr_Fixture' }
            @{ Relative = 'microsoft/winget/packages/BRUMMILAB.SWEEPR_Fixture/app' }
        ) {
            $work = Get-Item2 (New-Work) $Relative
            Add-Installation $work
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'winget'
        }

        It 'LA-5 gives Scoop for a folder of Scoop, also with a Git folder in it' -ForEach @(
            @{ Relative = 'scoop/apps/sweepr/current' }
            @{ Relative = 'SCOOP/Apps/Sweepr/0.2.0' }
            @{ Relative = 'scoop/apps/sweepr' }
        ) {
            $work = Get-Item2 (New-Work) $Relative
            Add-Installation $work
            Add-Directory $work '.git'
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Scoop'
        }

        It 'LA-5 does not take another package name for a package folder' -ForEach @(
            @{ Relative = 'scoop/apps/sweepr-extra/current' }
            @{ Relative = 'Microsoft/WinGet/Packages/brummilab.SweeprExtra' }
        ) {
            $work = New-Folder (Get-Item2 (New-Work) $Relative)
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Empty'
        }
    }

    Context 'clones, installations and damaged copies' {
        It 'LA-5 gives Clone for a .git folder' {
            $work = New-Work
            Add-Directory $work '.git'
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Clone'
        }

        It 'LA-5 gives Clone for a .git file, also beside a valid file list' {
            $work = New-Work
            Add-Installation $work
            Add-File $work '.git' 'gitdir: elsewhere'
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Clone'
        }

        It 'LA-5 gives Installed for a valid file list and its files, also with own files of the user beside them' {
            $work = New-Work
            Add-Installation $work
            Add-File $work 'notes.txt'
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Installed'
        }

        It 'LA-5 gives Installed when only one listed file is left, changed or not' -ForEach @(
            @{ Text = 'content' }
            @{ Text = 'changed by hand' }
        ) {
            $work = New-Work
            Add-Installation $work
            [System.IO.File]::Delete((Get-Item2 $work 'sweepr.ps1'))
            Add-File $work 'lib/core/base.ps1' $Text
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Installed'
        }

        It 'LA-5 does not give Installed while the only listed file that exists lies behind a linked <Linked>' -ForEach @(
            @{ Linked = 'lib'; Relative = 'lib'; Below = 'core/base.ps1' }
            @{ Linked = 'lib/core'; Relative = 'lib/core'; Below = 'base.ps1' }
            @{ Linked = 'bin'; Relative = 'bin'; Below = 'clean.ps1' }
        ) {
            $work = New-Work
            $elsewhere = New-Work
            Add-File $elsewhere $Below
            if ($Relative.Contains('/')) { Add-Directory $work 'lib' }
            New-Link (Get-Item2 $work $Relative) $elsewhere
            Add-File $work 'sweepr-files.txt' (Get-ListText @(($Relative + '/' + $Below), 'sweepr.ps1'))
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Foreign'
        }

        It 'LA-5 does not give Installed while the only listed file that exists is a link' -Skip:$script:OnWindows {
            $work = New-Work
            $elsewhere = New-Work
            Add-File $elsewhere 'sweepr.ps1'
            New-Link (Get-Item2 $work 'sweepr.ps1') (Get-Item2 $elsewhere 'sweepr.ps1')
            Add-File $work 'sweepr-files.txt' (Get-ListText @('sweepr.ps1'))
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Foreign'
        }

        It 'LA-5 gives Installed for a listed file outside of a linked folder' {
            $work = New-Work
            $elsewhere = New-Work
            Add-File $elsewhere 'core/base.ps1'
            New-Link (Get-Item2 $work 'lib') $elsewhere
            Add-File $work 'sweepr.ps1'
            Add-File $work 'sweepr-files.txt' (Get-ListText @('lib/core/base.ps1', 'sweepr.ps1'))
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Installed'
        }

        It 'LA-5 gives Damaged for the program files without a file list' {
            $work = New-Work
            Add-File $work 'sweepr.ps1'
            Add-File $work 'lib/core/base.ps1'
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Damaged'
        }

        It 'LA-5 gives Damaged for the program files with an invalid file list' {
            $work = New-Work
            Add-Installation $work
            Add-File $work 'sweepr-files.txt' (Get-ListText @('lib/core/base.ps1', 'sweepr.ps1') "`r`n")
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Damaged'
        }

        It 'LA-5 gives Foreign for only one of the two program files without a file list' -ForEach @(
            @{ Relative = 'sweepr.ps1' }
            @{ Relative = 'lib/core/base.ps1' }
        ) {
            $work = New-Work
            Add-File $work $Relative
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Foreign'
        }

        It 'LA-5 does not give Installed for a file list whose files are all gone' {
            $work = New-Work
            Add-File $work 'sweepr-files.txt' (Get-ListText @('lib/core/base.ps1', 'sweepr.ps1'))
            Add-File $work 'notes.txt'
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Foreign'
        }
    }

    Context 'empty and foreign folders' {
        It 'LA-5 gives Empty for an empty folder' {
            Get-SwSetupFolderKind -Path (New-Work) | Should -BeExactly 'Empty'
        }

        It 'LA-5 gives Empty for a work area, kept folders and a left file list' {
            $work = New-Work
            Add-File $work '.sweepr-update/old/bin/own.ps1'
            Add-File $work 'kept-20270101-120000/bin/mine.ps1'
            Add-Directory $work 'kept-20270101-120000-2'
            Add-Directory $work 'kept-20270101-120000-13'
            Add-File $work 'sweepr-files.txt' (Get-ListText @('sweepr.ps1'))
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Empty'
        }

        It 'LA-5 gives Empty for a folder that holds only a kept folder' {
            $work = New-Work
            Add-Directory $work 'kept-20270101-120000'
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Empty'
        }

        It 'LA-5 gives Foreign for <Name>' -ForEach @(
            @{ Name = 'notes.txt' }
            @{ Name = '.notes' }
            @{ Name = 'install.ps1' }
        ) {
            $work = New-Work
            Add-File $work $Name
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Foreign'
        }

        It 'LA-5 gives Foreign for a hidden file' -Skip:(-not $script:OnWindows) {
            $work = New-Work
            Add-File $work 'hidden.txt'
            [System.IO.File]::SetAttributes((Join-Path $work 'hidden.txt'), [System.IO.FileAttributes]::Hidden)
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Foreign'
        }

        It 'LA-5 gives Foreign for an empty folder in it' {
            $work = New-Work
            Add-Directory $work 'data'
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Foreign'
        }

        It 'LA-5 does not take the folder <Name> for a kept folder' -ForEach $script:NotKept {
            $work = New-Work
            Add-Directory $work $Name
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Foreign'
        }

        It 'LA-5 gives Foreign for a <Label>' -ForEach @(
            @{ Label = 'file with the name of a kept folder'; Name = 'kept-20270101-120000'; Folder = $false }
            @{ Label = 'file with the name of the work area'; Name = '.sweepr-update'; Folder = $false }
            @{ Label = 'folder with the name of the file list'; Name = 'sweepr-files.txt'; Folder = $true }
        ) {
            $work = New-Work
            if ($Folder) { Add-Directory $work $Name } else { Add-File $work $Name }
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Foreign'
        }

        It 'LA-5 gives Foreign for a link with the name <Name>' -ForEach @(
            @{ Name = 'kept-20270101-120000' }
            @{ Name = '.sweepr-update' }
        ) {
            $work = New-Work
            $elsewhere = New-Work
            New-Link (Join-Path $work $Name) $elsewhere
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Foreign'
        }

        It 'LA-9 gives Foreign for <Label>, whose name only looks like one of Sweepr, under <Culture>' -ForEach $script:Lookalikes {
            $work = New-Work
            $made = $Name
            foreach ($code in 0x00AD, 0x0130, 0x212A) { $made = $made.Replace(('<{0:X4}>' -f $code), [string][char]$code) }
            if ($Folder) { Add-Directory $work $made }
            else { Add-File $work $made }
            $saved = [System.Threading.Thread]::CurrentThread.CurrentCulture
            try {
                [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::new($Culture)
                Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Foreign'
            }
            finally { [System.Threading.Thread]::CurrentThread.CurrentCulture = $saved }
        }

        It 'LA-5 reads a folder with brackets in its name, not another one that the brackets match' {
            $work = New-Work
            $real = New-Folder ([System.IO.Path]::Combine($work, 'a[1]'))
            $null = New-Folder ([System.IO.Path]::Combine($work, 'a1'))
            [System.IO.File]::WriteAllText([System.IO.Path]::Combine($real, 'notes.txt'), 'x')
            Get-SwSetupFolderKind -Path $real | Should -BeExactly 'Foreign'
        }

        It 'S-6 changes nothing while it looks at a folder' {
            $work = New-Work
            Add-Installation $work
            Add-File $work 'data/config/operations.log'
            Add-File $work '.sweepr-update/new/sweepr.ps1'
            $before = Get-Snapshot $work
            Get-SwSetupFolderKind -Path $work | Should -BeExactly 'Installed'
            Get-Snapshot $work | Should -Be $before
        }
    }
}
