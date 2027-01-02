# Sweepr - tests for the reading functions of lib\setup\recovery.ps1 (links, hashes, file list paths, the file list,
# which files of a program folder belong to Sweepr) and for the one function that removes an entry.
#
# Everything is built below TestDrive; nothing is mocked except where a test says so.
#
# Platform notes:
#   - Links to folders are junctions on Windows and symbolic links elsewhere. Links to files need rights on Windows, so
#     those tests run elsewhere only.
#   - Tests with -Skip ask for behavior that only Windows or only other hosts have.

BeforeDiscovery {
    $script:OnWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
    $script:ModesBind = (-not $script:OnWindows) -and ([System.Environment]::UserName -cne 'root')

    $script:Functions = @(
        @{ Name = 'Test-SwSetupUnlinked'; Parameters = @('Path') }
        @{ Name = 'Get-SwSetupHash'; Parameters = @('Path') }
        @{ Name = 'Test-SwSetupListPath'; Parameters = @('Path') }
        @{ Name = 'Read-SwSetupFileList'; Parameters = @('Path') }
        @{ Name = 'Get-SwSetupContent'; Parameters = @('Folder', 'FileList') }
        @{ Name = 'Remove-SwSetupEntry'; Parameters = @('Path') }
    )

    $script:GoodPaths = @(
        'sweepr.ps1', 'install.ps1', 'VERSION', 'LICENSE', 'NOTICE.md', 'README.md', 'README.de.md', 'sw.cmd', 'sweepr.cmd',
        'bin/clean.ps1', 'bin/analyze.exe', 'lib/core/base.ps1', 'lib/a/b/c/d.ps1', 'lib/x_y-z.1.ps1', 'lib/_x.ps1', 'lib/1.ps1',
        'lib/x.txt', 'lib/CONSOLE.ps1', 'lib/com10.ps1', 'lib/lpt.ps1', 'lib/nul_.ps1', 'lib/a.nul', 'lib/a..b'
    ) | ForEach-Object { @{ Path = $_ } }

    $script:BadPaths = @(
        '', ' ', '../a', '/a', 'C:/a', 'C:a', '\a', '//server/share', 'bin\a.ps1', 'lib/core\base.ps1', 'bin//a', 'bin/../a',
        'bin/./a', 'bin/..', 'lib/...', 'bin', 'lib', 'bin/', 'lib/core/', 'bin/a.', 'lib/a./b', 'bin/a ', 'bin/ a', 'bin/a b',
        'bin/.hidden', 'bin/-x', 'lib/a*.ps1', 'lib/a?.ps1', 'lib/[x].ps1', 'lib/~x', 'lib/PROGRA~1', 'lib/a$b', 'lib/a%b',
        'lib/a;b', 'bin/a.ps1:x', 'bin/nul.ps1', 'bin/nul.tar.gz', 'bin/CON', 'lib/prn.txt', 'lib/Aux/x.ps1', 'lib/com0',
        'lib/COM9.ps1', 'lib/lpt1.a.b', 'data/x', 'notizen.txt', 'kept-20270101-120000/a', '.sweepr-update/new/a',
        'sweepr-files.txt', 'sweepr.portable', './sweepr.ps1', ' sweepr.ps1', 'sweepr.ps1 ', 'x/sweepr.ps1',
        'Bin/a.ps1', 'LIB/a.ps1', 'Sweepr.ps1', 'version'
    ) | ForEach-Object { @{ Path = $_ } }

    $script:Hostile = @(
        @{ Label = 'a line feed at the end of a root name'; Path = "sweepr.ps1`n" }
        @{ Label = 'a line feed at the end'; Path = "bin/a`n" }
        @{ Label = 'a zero character'; Path = ('bin/a' + [char]0) }
        @{ Label = 'a letter outside ASCII'; Path = ('lib/' + [char]0x00E4 + '.ps1') }
        @{ Label = 'the Kelvin sign, which matches k without regard to case'; Path = ('lib/' + [char]0x212A + '.ps1') }
        @{ Label = 'a digit outside ASCII'; Path = ('lib/a' + [char]0x0661) }
    )

    # <00AD> is the invisible soft hyphen, <0130> a capital I with a dot, <212A> the Kelvin sign. Want is the one entry that
    # has to be named as foreign: a file, or a folder as a whole.
    $script:Lookalikes = @(foreach ($culture in 'en-US', 'tr-TR') {
            @{ Label = 'a file list with a soft hyphen'; Relative = 'sweepr-fi<00AD>les.txt'; Want = 'sweepr-fi<00AD>les.txt'; Culture = $culture }
            @{ Label = 'a work area with a soft hyphen'; Relative = '.sweepr-up<00AD>date/new/a.ps1'; Want = '.sweepr-up<00AD>date/'; Culture = $culture }
            @{ Label = 'a file with the name of the work area and a soft hyphen'; Relative = '.sweepr-up<00AD>date'; Want = '.sweepr-up<00AD>date'; Culture = $culture }
            @{ Label = 'a program with a soft hyphen'; Relative = 'bin/stat<00AD>us.exe'; Want = 'bin/stat<00AD>us.exe'; Culture = $culture }
            @{ Label = 'a listed name with the Kelvin sign'; Relative = 'lib/<212A>.ps1'; Want = 'lib/<212A>.ps1'; Culture = $culture }
            @{ Label = 'a listed name with a dotted capital I'; Relative = 'lib/<0130>nit.ps1'; Want = 'lib/<0130>nit.ps1'; Culture = $culture }
        })

    $hash = '0' * 64
    $entry = $hash + '  sweepr.ps1' + "`n"
    $script:BadLists = @(
        @{ Label = 'an empty file'; Text = '' }
        @{ Label = 'a hash in capital letters'; Text = ('A' * 64) + "  sweepr.ps1`n" }
        @{ Label = 'a hash of 63 characters'; Text = ('0' * 63) + "  sweepr.ps1`n" }
        @{ Label = 'a hash of 65 characters'; Text = ('0' * 65) + "  sweepr.ps1`n" }
        @{ Label = 'a hash that is not hex'; Text = ('g' * 64) + "  sweepr.ps1`n" }
        @{ Label = 'one space'; Text = $hash + " sweepr.ps1`n" }
        @{ Label = 'three spaces'; Text = $hash + "   sweepr.ps1`n" }
        @{ Label = 'a tab'; Text = $hash + "`t`tsweepr.ps1`n" }
        @{ Label = 'a space before the hash'; Text = ' ' + $entry }
        @{ Label = 'a space after the path'; Text = $hash + "  sweepr.ps1 `n" }
        @{ Label = 'CRLF line ends'; Text = $hash + "  sweepr.ps1`r`n" }
        @{ Label = 'CR line ends'; Text = $hash + "  sweepr.ps1`r" }
        @{ Label = 'no line end after the last line'; Text = $hash + '  sweepr.ps1' }
        @{ Label = 'an empty line between entries'; Text = $entry + "`n" + $hash + "  VERSION`n" }
        @{ Label = 'an empty line at the end'; Text = $entry + "`n" }
        @{ Label = 'a comment line'; Text = "# list`n" + $entry }
        @{ Label = 'a path above the folder'; Text = $entry + $hash + "  ../x`n" }
        @{ Label = 'an absolute path'; Text = $entry + $hash + "  /etc/x`n" }
        @{ Label = 'a path with a drive'; Text = $entry + $hash + "  C:/x`n" }
        @{ Label = 'a path that climbs out of bin'; Text = $entry + $hash + "  bin/../../x`n" }
        @{ Label = 'a path with backslashes'; Text = $entry + $hash + "  bin\a.ps1`n" }
        @{ Label = 'a path of a foreign name'; Text = $entry + $hash + "  notizen.txt`n" }
        @{ Label = 'a path twice'; Text = $entry + $hash + "  bin/a.ps1`n" + $hash + "  bin/a.ps1`n" }
        @{ Label = 'a path twice in another case'; Text = $entry + $hash + "  bin/a.ps1`n" + ('1' * 64) + "  bin/A.PS1`n" }
        @{ Label = 'no entry for sweepr.ps1'; Text = $hash + "  VERSION`n" }
        @{ Label = 'sweepr.ps1 only below lib'; Text = $hash + "  lib/sweepr.ps1`n" }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Module = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'recovery.ps1')
    if ([System.IO.File]::Exists($script:Module)) { . $script:Module }

    $script:OnWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT
    $script:Sep = [string][System.IO.Path]::DirectorySeparatorChar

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

    function script:Get-TextHash([string]$Text) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { return ([System.BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Text)))).Replace('-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
    }
    function script:Write-List([string]$Path, [string]$Text) {
        [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($false))
    }
    # The table that the file list gives, made by hand: every path with the hash of the default content.
    function script:New-Table([string[]]$Paths) {
        # Ordinal like the table that is read from a list: [ordered]@{} of Windows PowerShell 5.1 compares
        # by culture and finds a name with the Kelvin sign under K.
        $table = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($path in $Paths) { $table[$path] = Get-TextHash 'content' }
        return $table
    }
    function script:New-Installation {
        $root = New-Work
        $paths = @('VERSION', 'bin/analyze.exe', 'bin/clean.ps1', 'lib/core/base.ps1', 'sweepr.ps1')
        foreach ($path in $paths) { Add-File $root $path }
        $lines = foreach ($path in $paths) { (Get-TextHash 'content') + '  ' + $path + "`n" }
        Write-List (Join-Path $root 'sweepr-files.txt') ($lines -join '')
        return $root
    }
    function script:Get-Content2([string]$Root) {
        $list = Read-SwSetupFileList -Path (Join-Path $Root 'sweepr-files.txt')
        if ($null -eq $list) { throw 'the file list of the fixture was not read' }
        Get-SwSetupContent -Folder $Root -FileList $list
    }
    function script:Get-Sorted($Items) { @($Items | Sort-Object) }

    function script:New-Link([string]$Path, [string]$Target) {
        $type = 'SymbolicLink'
        if ($script:OnWindows -and [System.IO.Directory]::Exists($Target)) { $type = 'Junction' }
        $null = New-Item -ItemType $type -Path $Path -Target $Target -ErrorAction Stop
        $script:Links.Add($Path)
    }
    function script:Test-Entry([string]$Path) {
        # True also for a link that leads nowhere.
        try { $null = [System.IO.File]::GetAttributes($Path); return $true }
        catch { return $false }
    }

    function script:Get-Snapshot([string]$Root) {
        @([System.IO.Directory]::GetFileSystemEntries($Root, '*', [System.IO.SearchOption]::AllDirectories) | Sort-Object | ForEach-Object {
                $text = ''
                if ([System.IO.File]::Exists($_)) { $text = [System.IO.File]::ReadAllText($_) }
                $_ + '|' + $text
            })
    }

    $script:Links = [System.Collections.Generic.List[string]]::new()
    function script:Remove-Links {
        # Remove the links first, so that the cleanup of TestDrive never walks through one.
        foreach ($link in $script:Links) {
            if (-not (Test-Entry $link)) { continue }
            try { [System.IO.File]::Delete($link) }
            catch { [System.IO.Directory]::Delete($link) }
        }
        $script:Links.Clear()
    }
}

Describe 'Setup recovery: loading' {
    It 'prints nothing, loads no other module and leaves the variables of the caller alone when it is dot-sourced' {
        [System.IO.File]::Exists($script:Module) | Should -BeTrue
        $empty = New-Work
        $code = @"
`$ProgressPreference = 'SilentlyContinue'
Set-Location -LiteralPath '$($empty.Replace("'", "''"))'
`$Root = 'keep'
. '$($script:Module.Replace("'", "''"))'
'loaded ' + `$Root
foreach (`$name in 'Resolve-SwSafePath', 'Get-SwInstalledVersion', 'Read-SwRegistryKey', 'Write-SwDebug') {
    if (Get-Command `$name -ErrorAction SilentlyContinue) { 'unexpected ' + `$name }
}
"@
        $encoded = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($code))
        $output = @(& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded)
        $output | Should -Be @('loaded keep')
        @([System.IO.Directory]::GetFileSystemEntries($empty)).Count | Should -Be 0
    }

    It 'declares <Name> with its parameters' -ForEach $script:Functions {
        $command = Get-Command $Name -CommandType Function -ErrorAction Stop
        foreach ($parameter in $Parameters) { $command.Parameters.Keys | Should -Contain $parameter }
    }
}

Describe 'Setup recovery: links' {
    AfterEach { Remove-Links }

    It 'S-4 gives true for a folder and a file that are reached without a link' {
        $work = New-Work
        Add-File $work 'a/b.txt'
        Test-SwSetupUnlinked -Path (Get-Item2 $work 'a') | Should -BeTrue
        Test-SwSetupUnlinked -Path (Get-Item2 $work 'a/b.txt') | Should -BeTrue
    }

    It 'S-4 gives true for a path below a plain folder that does not exist' {
        Test-SwSetupUnlinked -Path (Get-Item2 (New-Work) 'not/there/yet') | Should -BeTrue
    }

    It 'S-4 gives false for a <Case>' -ForEach @(
        @{ Case = 'link'; Relative = 'link' }
        @{ Case = 'file below a link'; Relative = 'link/b.txt' }
        @{ Case = 'folder below a link'; Relative = 'link/sub' }
        @{ Case = 'missing path below a link'; Relative = 'link/not/there' }
    ) {
        $work = New-Work
        Add-File $work 'real/b.txt'
        $null = New-Folder (Get-Item2 $work 'real/sub')
        New-Link (Get-Item2 $work 'link') (Get-Item2 $work 'real')
        Test-SwSetupUnlinked -Path (Get-Item2 $work $Relative) | Should -BeFalse
    }

    It 'S-4 gives false for a link that is written with a trailing separator' {
        $work = New-Work
        $null = New-Folder (Get-Item2 $work 'real')
        New-Link (Get-Item2 $work 'link') (Get-Item2 $work 'real')
        Test-SwSetupUnlinked -Path ((Get-Item2 $work 'link') + $script:Sep) | Should -BeFalse
    }

    It 'S-4 gives false for a link that leads nowhere' {
        $work = New-Work
        $target = New-Folder (Get-Item2 $work 'gone')
        New-Link (Get-Item2 $work 'link') $target
        [System.IO.Directory]::Delete($target)
        Test-SwSetupUnlinked -Path (Get-Item2 $work 'link') | Should -BeFalse
        Test-SwSetupUnlinked -Path (Get-Item2 $work 'link/below') | Should -BeFalse
    }

    It 'S-4 gives false for a link to a file' -Skip:$script:OnWindows {
        $work = New-Work
        Add-File $work 'b.txt'
        New-Link (Get-Item2 $work 'link.txt') (Get-Item2 $work 'b.txt')
        Test-SwSetupUnlinked -Path (Get-Item2 $work 'link.txt') | Should -BeFalse
    }

    It 'S-4 gives false when the attributes cannot be read' {
        Test-SwSetupUnlinked -Path ((New-Work) + $script:Sep + 'a' + [char]0 + 'b') | Should -BeFalse
    }

    It 'S-4 never gives true for an empty path' {
        $null = Get-Command Test-SwSetupUnlinked -ErrorAction Stop
        $result = $null
        try { $result = Test-SwSetupUnlinked -Path '' }
        catch [System.Management.Automation.ParameterBindingException] { $result = $false }
        $result | Should -BeFalse
    }

    It 'S-4 gives false for a folder that cannot be searched' -Skip:(-not $script:ModesBind) {
        $work = New-Work
        $closed = New-Folder (Get-Item2 $work 'closed')
        Add-File $work 'closed/a.txt'
        & chmod 000 $closed
        try { Test-SwSetupUnlinked -Path (Get-Item2 $work 'closed/a.txt') | Should -BeFalse }
        finally { & chmod 755 $closed }
    }
}

Describe 'Setup recovery: hashes' {
    It 'LA-9 gives the SHA-256 of a file as 64 small hex characters' -ForEach @(
        @{ Text = 'abc'; Want = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad' }
        @{ Text = ''; Want = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855' }
    ) {
        $work = New-Work
        [System.IO.File]::WriteAllText((Join-Path $work 'a.txt'), $Text)
        Get-SwSetupHash -Path (Join-Path $work 'a.txt') | Should -BeExactly $Want
    }

    It 'LA-9 hashes the file with the literal name' {
        $work = New-Work
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($work, 'a[1].ps1'), 'first')
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($work, 'a1.ps1'), 'second')
        Get-SwSetupHash -Path ([System.IO.Path]::Combine($work, 'a[1].ps1')) | Should -BeExactly (Get-TextHash 'first')
    }

    It 'LA-9 hashes a file that another process holds open for reading' {
        $work = New-Work
        Add-File $work 'base.ps1'
        $held = [System.IO.File]::Open((Join-Path $work 'base.ps1'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        try { Get-SwSetupHash -Path (Join-Path $work 'base.ps1') | Should -BeExactly (Get-TextHash 'content') }
        finally { $held.Dispose() }
    }

    It 'LA-9 throws for <Label>' -ForEach @(
        @{ Label = 'a missing file'; Name = 'missing' }
        @{ Label = 'a folder'; Name = 'folder' }
        @{ Label = 'a file that is held without sharing'; Name = 'held' }
    ) {
        $null = Get-Command Get-SwSetupHash -ErrorAction Stop
        $work = New-Work
        $null = New-Folder (Join-Path $work 'folder')
        Add-File $work 'held'
        $held = [System.IO.File]::Open((Join-Path $work 'held'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        try { { Get-SwSetupHash -Path (Join-Path $work $Name) } | Should -Throw }
        finally { $held.Dispose() }
    }
}

Describe 'Setup recovery: file list paths' {
    It 'LA-8 allows <Path>' -ForEach $script:GoodPaths {
        $result = Test-SwSetupListPath -Path $Path
        $result | Should -BeOfType [bool]
        $result | Should -BeTrue
    }

    It 'LA-8 refuses "<Path>"' -ForEach $script:BadPaths {
        $result = Test-SwSetupListPath -Path $Path
        $result | Should -BeOfType [bool]
        $result | Should -BeFalse
    }

    It 'LA-8 refuses <Label>' -ForEach $script:Hostile {
        Test-SwSetupListPath -Path $Path | Should -BeFalse
    }

    It 'LA-8 allows 120 characters and refuses 121' {
        $fits = 'lib/' + ('a' * 116)
        Test-SwSetupListPath -Path $fits | Should -BeTrue
        Test-SwSetupListPath -Path ($fits + 'a') | Should -BeFalse
    }
}

Describe 'Setup recovery: reading the file list' {
    BeforeEach {
        $script:Work = New-Work
        $script:List = Join-Path $script:Work 'sweepr-files.txt'
    }
    AfterEach { Remove-Links }

    It 'LA-6 gives the paths and hashes in the order of the file, sorted or not' {
        Write-List $script:List (('1' * 64) + "  sweepr.ps1`n" + ('2' * 64) + "  bin/b.ps1`n" + ('3' * 64) + "  bin/a.ps1`n")
        $result = Read-SwSetupFileList -Path $script:List
        $result -is [System.Collections.IDictionary] | Should -BeTrue
        @($result.Keys) | Should -BeExactly @('sweepr.ps1', 'bin/b.ps1', 'bin/a.ps1')
        $result['sweepr.ps1'] | Should -BeExactly ('1' * 64)
        $result['bin/b.ps1'] | Should -BeExactly ('2' * 64)
        $result['bin/a.ps1'] | Should -BeExactly ('3' * 64)
    }

    It 'LA-6 reads a list that names only sweepr.ps1' {
        Write-List $script:List (('a' * 64) + "  sweepr.ps1`n")
        $result = Read-SwSetupFileList -Path $script:List
        $null -eq $result | Should -BeFalse
        @($result.Keys) | Should -Be @('sweepr.ps1')
    }

    It 'LA-6 refuses the whole list for <Label>' -ForEach $script:BadLists {
        Write-List $script:List $Text
        $result = Read-SwSetupFileList -Path $script:List
        $null -eq $result | Should -BeTrue
    }

    It 'LA-6 refuses a list with a byte order mark' {
        [System.IO.File]::WriteAllText($script:List, ('0' * 64) + "  sweepr.ps1`n", [System.Text.UTF8Encoding]::new($true))
        $null -eq (Read-SwSetupFileList -Path $script:List) | Should -BeTrue
    }

    It 'LA-6 refuses a list in UTF-16' {
        [System.IO.File]::WriteAllText($script:List, ('0' * 64) + "  sweepr.ps1`n", [System.Text.Encoding]::Unicode)
        $null -eq (Read-SwSetupFileList -Path $script:List) | Should -BeTrue
    }

    It 'LA-6 reads 2000 lines and refuses 2001' {
        $builder = [System.Text.StringBuilder]::new()
        $null = $builder.Append(('0' * 64) + "  sweepr.ps1`n")
        foreach ($number in 1..1999) { $null = $builder.Append(('0' * 64) + "  lib/f$number.ps1`n") }
        Write-List $script:List $builder.ToString()
        $result = Read-SwSetupFileList -Path $script:List
        $null -eq $result | Should -BeFalse
        $result.Count | Should -Be 2000
        $null = $builder.Append(('0' * 64) + "  lib/f2000.ps1`n")
        Write-List $script:List $builder.ToString()
        $null -eq (Read-SwSetupFileList -Path $script:List) | Should -BeTrue
    }

    It 'LA-6 refuses a file larger than 1 MiB' {
        Write-List $script:List ((('0' * 64) + "  sweepr.ps1`n") + ('x' * 1MB))
        $null -eq (Read-SwSetupFileList -Path $script:List) | Should -BeTrue
    }

    It 'LA-6 gives nothing for a missing file' {
        $null -eq (Read-SwSetupFileList -Path $script:List) | Should -BeTrue
    }

    It 'LA-6 gives nothing for a folder' {
        $null = New-Folder $script:List
        $null -eq (Read-SwSetupFileList -Path $script:List) | Should -BeTrue
    }

    It 'LA-6 gives nothing for a file that cannot be read' {
        Write-List $script:List (('0' * 64) + "  sweepr.ps1`n")
        $held = [System.IO.File]::Open($script:List, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        try { $null -eq (Read-SwSetupFileList -Path $script:List) | Should -BeTrue }
        finally { $held.Dispose() }
    }

    It 'LA-6 gives nothing for a link to a valid list' -Skip:$script:OnWindows {
        Write-List (Join-Path $script:Work 'real.txt') (('0' * 64) + "  sweepr.ps1`n")
        New-Link $script:List (Join-Path $script:Work 'real.txt')
        $null -eq (Read-SwSetupFileList -Path $script:List) | Should -BeTrue
    }
}

Describe 'Setup recovery: names of the file list under other cultures' {
    BeforeEach { $script:SavedCulture = [System.Threading.Thread]::CurrentThread.CurrentCulture }
    AfterEach { [System.Threading.Thread]::CurrentThread.CurrentCulture = $script:SavedCulture }

    It 'LA-8 refuses a path with the character <Code> under <Culture>' -ForEach @(
        foreach ($culture in 'en-US', 'tr-TR') {
            foreach ($code in '00AD', '0130', '212A') { @{ Code = $code; Culture = $culture } }
        }
    ) {
        $null = Get-Command Test-SwSetupListPath -ErrorAction Stop
        $made = [string][char][System.Convert]::ToInt32($Code, 16)
        [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::new($Culture)
        Test-SwSetupListPath -Path ('lib/a' + $made + '.ps1') | Should -BeFalse
        Test-SwSetupListPath -Path ('b' + $made + 'n/a.ps1') | Should -BeFalse
        Test-SwSetupListPath -Path ('sweepr' + $made + '.ps1') | Should -BeFalse
        $file = Join-Path (New-Work) 'sweepr-files.txt'
        Write-List $file (('0' * 64) + "  sweepr.ps1`n" + ('0' * 64) + '  lib/a' + $made + ".ps1`n")
        $null -eq (Read-SwSetupFileList -Path $file) | Should -BeTrue
    }

    It 'LA-6 takes two names that differ only in the case of an I for one path under <Culture>' -ForEach @(
        @{ Culture = 'en-US' }
        @{ Culture = 'tr-TR' }
    ) {
        $file = Join-Path (New-Work) 'sweepr-files.txt'
        [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::new($Culture)
        Write-List $file (('0' * 64) + "  sweepr.ps1`n" + ('0' * 64) + "  lib/i.ps1`n" + ('1' * 64) + "  lib/I.ps1`n")
        $null -eq (Read-SwSetupFileList -Path $file) | Should -BeTrue
    }
}

Describe 'Setup recovery: what belongs to Sweepr' {
    AfterEach { Remove-Links }

    It 'LA-9 names unchanged listed files and the file list as own' {
        $root = New-Installation
        $content = Get-Content2 $root
        Get-Sorted $content.Own | Should -Be (Get-Sorted @('VERSION', 'bin/analyze.exe', 'bin/clean.ps1', 'lib/core/base.ps1', 'sweepr-files.txt', 'sweepr.ps1'))
        @($content.Changed).Count | Should -Be 0
        @($content.Foreign).Count | Should -Be 0
        @($content.Missing).Count | Should -Be 0
        $content.Complete | Should -BeTrue
    }

    It 'LA-9 gives the four lists as arrays of text, also with one entry or none' {
        $root = New-Work
        Add-File $root 'sweepr.ps1'
        $content = Get-SwSetupContent -Folder $root -FileList (New-Table @('sweepr.ps1'))
        foreach ($name in 'Own', 'Changed', 'Foreign', 'Missing') {
            $content.$name -is [string[]] | Should -BeTrue -Because "$name is a list of paths"
        }
        $content.Complete | Should -BeOfType [bool]
    }

    It 'LA-9 names a listed file with other content as changed' {
        $root = New-Installation
        [System.IO.File]::AppendAllText((Get-Item2 $root 'bin/clean.ps1'), "`n# one line more")
        $content = Get-Content2 $root
        @($content.Changed) | Should -Be @('bin/clean.ps1')
        @($content.Own) | Should -Not -Contain 'bin/clean.ps1'
        @($content.Foreign) | Should -Not -Contain 'bin/clean.ps1'
    }

    It 'LA-9 names a listed file that is gone as missing' {
        $root = New-Installation
        [System.IO.File]::Delete((Get-Item2 $root 'lib/core/base.ps1'))
        $content = Get-Content2 $root
        @($content.Missing) | Should -Be @('lib/core/base.ps1')
        @($content.Own) | Should -Not -Contain 'lib/core/base.ps1'
    }

    It 'LA-9 names a file that is not listed as foreign' -ForEach @(
        @{ Relative = 'bin/mine.ps1' }
        @{ Relative = 'notes.txt' }
        @{ Relative = 'bin/.hidden' }
        @{ Relative = 'lib/core/extra.ps1' }
        @{ Relative = 'analyze.exe' }
        @{ Relative = 'lib/analyze.exe' }
        @{ Relative = 'bin/xanalyze.exe' }
        @{ Relative = 'lib/sweepr-files.txt' }
        @{ Relative = 'bin/.sweepr-analyze-0123456789abcdef0123456789abcde.download' }
        @{ Relative = 'bin/.sweepr-analyze-0123456789abcdef0123456789abcdeg.download' }
        @{ Relative = 'bin/.sweepr-other-0123456789abcdef0123456789abcdef.download' }
        @{ Relative = 'bin/.sweepr-status-0123456789abcdef0123456789abcdef.exe.bak' }
        @{ Relative = 'lib/.sweepr-status-0123456789abcdef0123456789abcdef.exe' }
    ) {
        $root = New-Installation
        Add-File $root $Relative
        $content = Get-Content2 $root
        # A folder without own files is one entry; lib/sweepr-files.txt and lib/analyze.exe lie beside own files.
        @($content.Foreign) | Should -Be @($Relative)
        @($content.Own) | Should -Not -Contain $Relative
    }

    It 'LA-9 names <Relative> as own by its name, listed or not' -ForEach @(
        @{ Relative = 'bin/analyze.exe' }
        @{ Relative = 'bin/status.exe' }
        @{ Relative = 'bin/.sweepr-analyze-0123456789abcdef0123456789abcdef.download' }
        @{ Relative = 'bin/.sweepr-status-0123456789abcdef0123456789abcdef.exe' }
    ) {
        $root = New-Installation
        Add-File $root $Relative 'downloaded or built later'
        $content = Get-Content2 $root
        @($content.Own) | Should -Contain $Relative
        @($content.Changed).Count | Should -Be 0
        @($content.Foreign).Count | Should -Be 0
    }

    It 'LA-9 names a folder without own and changed files as one foreign entry' {
        $root = New-Installation
        Add-File $root 'lib/mine/one.txt'
        Add-File $root 'lib/mine/two.txt'
        Add-File $root 'lib/mine/deeper/three.txt'
        Add-File $root 'data/config/whitelist.txt'
        Add-File $root 'kept-20270101-120000/bin/clean.ps1'
        $null = New-Folder (Get-Item2 $root 'empty')
        $content = Get-Content2 $root
        Get-Sorted $content.Foreign | Should -Be (Get-Sorted @('data/', 'empty/', 'kept-20270101-120000/', 'lib/mine/'))
    }

    It 'LA-9 names a folder with the name of a program as a foreign folder' {
        $root = New-Installation
        Add-File $root 'bin/status.exe/notes.txt'
        $content = Get-Content2 $root
        @($content.Foreign) | Should -Be @('bin/status.exe/')
        @($content.Own) | Should -Not -Contain 'bin/status.exe'
    }

    It 'LA-9 does not take a folder at the place of a listed file for that file' {
        $root = New-Installation
        [System.IO.File]::Delete((Get-Item2 $root 'bin/clean.ps1'))
        Add-File $root 'bin/clean.ps1/notes.txt'
        $content = Get-Content2 $root
        @($content.Foreign) | Should -Be @('bin/clean.ps1/')
        @($content.Own) | Should -Not -Contain 'bin/clean.ps1'
        @($content.Changed).Count | Should -Be 0
    }

    It 'LA-9 never names the work area, but a folder of the same name deeper down' {
        $root = New-Installation
        Add-File $root '.sweepr-update/old/bin/clean.ps1'
        Add-File $root '.sweepr-update/lock'
        Add-File $root 'lib/.sweepr-update/a.txt'
        $content = Get-Content2 $root
        @($content.Foreign) | Should -Be @('lib/.sweepr-update/')
        @(@($content.Own) + @($content.Changed) + @($content.Foreign) + @($content.Missing) | Where-Object { $_ -like '.sweepr-update*' }).Count | Should -Be 0
    }

    It 'S-4 names a linked folder as foreign and never enters it, also when its files match the list' {
        $root = New-Installation
        $elsewhere = New-Work
        Add-File $elsewhere 'base.ps1'
        Add-File $elsewhere 'other.txt'
        [System.IO.Directory]::Delete((Get-Item2 $root 'lib/core'), $true)
        New-Link (Get-Item2 $root 'lib/core') $elsewhere
        $content = Get-Content2 $root
        @(@($content.Foreign) | Where-Object { $_ -match '^lib/(core)?$' }).Count | Should -Be 1
        @(@($content.Own) + @($content.Changed) | Where-Object { $_ -like 'lib/*' }).Count | Should -Be 0
        @(@($content.Foreign) | Where-Object { $_ -like 'lib/core/?*' }).Count | Should -Be 0
    }

    It 'S-4 owns nothing below a linked bin folder, not even the programs' {
        $root = New-Installation
        $elsewhere = New-Work
        Add-File $elsewhere 'clean.ps1'
        Add-File $elsewhere 'analyze.exe'
        [System.IO.Directory]::Delete((Get-Item2 $root 'bin'), $true)
        New-Link (Get-Item2 $root 'bin') $elsewhere
        $content = Get-Content2 $root
        @(@($content.Foreign) | Where-Object { $_ -like 'bin*' }) | Should -BeExactly @('bin')
        @(@($content.Own) + @($content.Changed) | Where-Object { $_ -like 'bin*' }).Count | Should -Be 0
    }

    It 'LA-9 names a linked folder beside own files without a slash' {
        $root = New-Work
        $elsewhere = New-Work
        Add-File $elsewhere 'base.ps1'
        Add-File $root 'sweepr.ps1'
        Add-File $root 'lib/own.ps1'
        New-Link (Get-Item2 $root 'lib/core') $elsewhere
        $content = Get-SwSetupContent -Folder $root -FileList (New-Table @('lib/core/base.ps1', 'lib/own.ps1', 'sweepr.ps1'))
        @($content.Foreign) | Should -BeExactly @('lib/core')
        @($content.Missing) | Should -BeExactly @('lib/core/base.ps1')
        Get-Sorted $content.Own | Should -Be (Get-Sorted @('lib/own.ps1', 'sweepr.ps1'))
    }

    It 'LA-9 counts listed files behind the linked folder <Relative> as missing' -ForEach @(
        @{ Relative = 'bin'; Behind = @('bin/analyze.exe', 'bin/clean.ps1') }
        @{ Relative = 'lib/core'; Behind = @('lib/core/base.ps1') }
    ) {
        $root = New-Installation
        $moved = Join-Path (New-Work) 'moved'
        [System.IO.Directory]::Move((Get-Item2 $root $Relative), $moved)
        New-Link (Get-Item2 $root $Relative) $moved
        $content = Get-Content2 $root
        Get-Sorted $content.Missing | Should -Be (Get-Sorted $Behind)
        @(@($content.Own) + @($content.Changed) | Where-Object { $Behind -contains $_ }).Count | Should -Be 0
    }

    It 'S-4 names a link with the name of a program as foreign' {
        $root = New-Installation
        $elsewhere = New-Work
        New-Link (Get-Item2 $root 'bin/status.exe') $elsewhere
        $content = Get-Content2 $root
        @($content.Foreign) | Should -BeExactly @('bin/status.exe')
        @(@($content.Own) | Where-Object { $_ -like 'bin/status.exe*' }).Count | Should -Be 0
    }

    It 'S-4 names a linked listed file as foreign' -Skip:$script:OnWindows {
        $root = New-Installation
        $elsewhere = New-Work
        Add-File $elsewhere 'clean.ps1'
        [System.IO.File]::Delete((Get-Item2 $root 'bin/clean.ps1'))
        New-Link (Get-Item2 $root 'bin/clean.ps1') (Join-Path $elsewhere 'clean.ps1')
        $content = Get-Content2 $root
        @($content.Foreign) | Should -Be @('bin/clean.ps1')
        @($content.Own) | Should -Not -Contain 'bin/clean.ps1'
        @($content.Missing) | Should -Be @('bin/clean.ps1')
    }

    It 'LA-9 names a listed file that cannot be read as foreign and says that the answer is not complete' {
        $root = New-Installation
        $list = Read-SwSetupFileList -Path (Join-Path $root 'sweepr-files.txt')
        $held = [System.IO.File]::Open((Get-Item2 $root 'bin/clean.ps1'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        try { $content = Get-SwSetupContent -Folder $root -FileList $list }
        finally { $held.Dispose() }
        @($content.Foreign) | Should -Be @('bin/clean.ps1')
        @($content.Own) | Should -Not -Contain 'bin/clean.ps1'
        @($content.Changed).Count | Should -Be 0
        $content.Complete | Should -BeFalse
    }

    It 'LA-9 says that the answer is not complete for a folder that cannot be listed' -Skip:(-not $script:ModesBind) {
        $root = New-Installation
        $closed = New-Folder (Get-Item2 $root 'lib/closed')
        Add-File $root 'lib/closed/a.txt'
        & chmod 000 $closed
        try { $content = Get-Content2 $root }
        finally { & chmod 755 $closed }
        $content.Complete | Should -BeFalse
        @(@($content.Own) + @($content.Changed) | Where-Object { $_ -like 'lib/closed*' }).Count | Should -Be 0
    }

    It 'LA-9 says that the answer is not complete for a folder that the user may not list' -Skip:(-not $script:OnWindows) {
        $root = New-Installation
        $closed = New-Folder (Get-Item2 $root 'lib/closed')
        Add-File $root 'lib/closed/a.txt'
        $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $null = & icacls.exe $closed /deny ('*' + $sid + ':(RD)')
        try { $content = Get-Content2 $root }
        finally { $null = & icacls.exe $closed /remove:d ('*' + $sid) }
        $content.Complete | Should -BeFalse
        @(@($content.Own) + @($content.Changed) | Where-Object { $_ -like 'lib/closed*' }).Count | Should -Be 0
    }

    It 'LA-9 owns a listed file whose name differs in case, as Windows reads it' -Skip:(-not $script:OnWindows) {
        $root = New-Installation
        [System.IO.File]::Move((Get-Item2 $root 'bin/clean.ps1'), (Get-Item2 $root 'bin/Clean.ps1'))
        $content = Get-Content2 $root
        @($content.Own) | Should -Contain 'bin/clean.ps1'
        @($content.Foreign).Count | Should -Be 0
        @($content.Missing).Count | Should -Be 0
    }

    It 'LA-9 owns only the names it knows without a file list' {
        $root = New-Installation
        $content = Get-SwSetupContent -Folder $root -FileList $null
        Get-Sorted $content.Own | Should -Be (Get-Sorted @('bin/analyze.exe', 'sweepr-files.txt'))
        @($content.Changed).Count | Should -Be 0
        @($content.Missing).Count | Should -Be 0
        Get-Sorted $content.Foreign | Should -Be (Get-Sorted @('VERSION', 'bin/clean.ps1', 'lib/', 'sweepr.ps1'))
    }

    It 'S-2 never names a file outside the folder, also for a table that points there' {
        $root = New-Installation
        Add-File ([System.IO.Path]::GetDirectoryName($root)) 'outside.txt'
        $table = New-Table @('sweepr.ps1', '../outside.txt', 'bin/../../outside.txt')
        $content = Get-SwSetupContent -Folder $root -FileList $table
        @(@($content.Own) + @($content.Changed) + @($content.Foreign) | Where-Object { $_ -like '*outside*' }).Count | Should -Be 0
    }

    It 'LA-9 reads a folder with brackets in its name' {
        $root = New-Folder ([System.IO.Path]::Combine((New-Work), 'a[1]'))
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($root, 'sweepr.ps1'), 'content')
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($root, 'no[t]es.txt'), 'x')
        $content = Get-SwSetupContent -Folder $root -FileList (New-Table @('sweepr.ps1'))
        @($content.Own) | Should -Be @('sweepr.ps1')
        @($content.Foreign) | Should -Be @('no[t]es.txt')
    }

    It 'LA-9 names <Label> as foreign, not as a name that it looks like, under <Culture>' -ForEach $script:Lookalikes {
        $root = New-Installation
        Add-File $root 'lib/k.ps1'
        Add-File $root 'lib/init.ps1'
        $names = @{ Relative = $Relative; Want = $Want }
        foreach ($key in 'Relative', 'Want') {
            foreach ($code in 0x00AD, 0x0130, 0x212A) { $names[$key] = $names[$key].Replace(('<{0:X4}>' -f $code), [string][char]$code) }
        }
        Add-File $root $names.Relative
        $table = New-Table @('VERSION', 'bin/analyze.exe', 'bin/clean.ps1', 'lib/core/base.ps1', 'lib/init.ps1', 'lib/k.ps1', 'sweepr.ps1')
        $saved = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::new($Culture)
            $content = Get-SwSetupContent -Folder $root -FileList $table
        }
        finally { [System.Threading.Thread]::CurrentThread.CurrentCulture = $saved }
        @($content.Foreign).Count | Should -Be 1
        # The comparisons of Should skip invisible characters.
        [string]::Equals(@($content.Foreign)[0], $names.Want, [System.StringComparison]::Ordinal) | Should -BeTrue
        @($content.Own).Count | Should -Be 8
        @($content.Changed).Count | Should -Be 0
        @($content.Missing).Count | Should -Be 0
    }

    It 'LA-9 compares its own names without regard to case and culture in a process under <Culture>' -ForEach @(
        @{ Culture = 'en-US' }
        @{ Culture = 'de-DE' }
        @{ Culture = 'tr-TR' }
    ) {
        $null = Get-Command Get-SwSetupContent -ErrorAction Stop
        $root = New-Work
        $dotted = [string][char]0x0130
        Add-File $root 'sweepr.ps1'
        # Own, although written in capitals.
        Add-File $root 'BIN/ANALYZE.EXE'
        Add-File $root 'BIN/STATUS.EXE'
        Add-File $root 'BIN/.SWEEPR-STATUS-0123456789ABCDEF0123456789ABCDEF.DOWNLOAD'
        Write-List (Join-Path $root 'SWEEPR-FILES.TXT') ((Get-TextHash 'content') + "  sweepr.ps1`n")
        # Foreign, although a capital I with a dot looks like an I.
        Add-File $root ('sweepr-f' + $dotted + 'les.txt')
        Add-File $root ('b' + $dotted + 'n/analyze.exe')
        # A process of its own: a regular expression keeps the culture under which it was first used.
        $code = @"
`$ProgressPreference = 'SilentlyContinue'
[System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::new('$Culture')
. '$($script:Module.Replace("'", "''"))'
`$list = Read-SwSetupFileList -Path '$((Join-Path $root 'SWEEPR-FILES.TXT').Replace("'", "''"))'
`$content = Get-SwSetupContent -Folder '$($root.Replace("'", "''"))' -FileList `$list
'own=' + @(`$content.Own).Count
# Code points, so that the console encoding does not matter.
foreach (`$name in `$content.Foreign) { 'foreign ' + (@([int[]][char[]]`$name) -join ',') }
"@
        $encoded = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($code))
        $output = @(& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded)
        $expected = @(foreach ($name in ('sweepr-f' + $dotted + 'les.txt'), ('b' + $dotted + 'n/')) { 'foreign ' + (@([int[]][char[]]$name) -join ',') })
        @($output | Where-Object { $_ -like 'own=*' }) | Should -Be @('own=5')
        @($output | Where-Object { $_ -like 'foreign *' } | Sort-Object) | Should -Be @($expected | Sort-Object)
    }

    It 'S-1 changes nothing while it looks' {
        $root = New-Installation
        Add-File $root 'bin/mine.ps1'
        Add-File $root '.sweepr-update/new/sweepr.ps1'
        [System.IO.File]::AppendAllText((Get-Item2 $root 'sweepr.ps1'), 'changed')
        $before = Get-Snapshot $root
        $null = Get-Content2 $root
        Get-Snapshot $root | Should -Be $before
    }
}

Describe 'Setup recovery: removing one entry' {
    BeforeEach { $script:Work = New-Work }
    AfterEach { Remove-Links }

    It 'S-5 removes the one file and leaves its neighbors' {
        Add-File $script:Work 'a.txt'
        Add-File $script:Work 'b.txt'
        Remove-SwSetupEntry -Path (Join-Path $script:Work 'a.txt')
        Test-Entry (Join-Path $script:Work 'a.txt') | Should -BeFalse
        [System.IO.File]::ReadAllText((Join-Path $script:Work 'b.txt')) | Should -BeExactly 'content'
    }

    It 'S-5 writes nothing to the pipeline' {
        Add-File $script:Work 'a.txt'
        $output = @(Remove-SwSetupEntry -Path (Join-Path $script:Work 'a.txt'))
        $output.Count | Should -Be 0
    }

    It 'S-5 takes the name literally' -ForEach @(
        @{ Name = 'a[1].txt'; Neighbor = 'a1.txt' }
        @{ Name = 'x[ab]'; Neighbor = 'xa' }
    ) {
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($script:Work, $Name), 'x')
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($script:Work, $Neighbor), 'y')
        Remove-SwSetupEntry -Path ([System.IO.Path]::Combine($script:Work, $Name))
        [System.IO.File]::Exists([System.IO.Path]::Combine($script:Work, $Name)) | Should -BeFalse
        [System.IO.File]::Exists([System.IO.Path]::Combine($script:Work, $Neighbor)) | Should -BeTrue
    }

    It 'S-5 removes an empty folder' {
        $folder = New-Folder (Join-Path $script:Work 'empty')
        Remove-SwSetupEntry -Path $folder
        Test-Entry $folder | Should -BeFalse
    }

    It 'S-5 throws for a folder that holds <Label> and removes nothing' -ForEach @(
        @{ Label = 'a file'; Relative = 'folder/a.txt' }
        @{ Label = 'a hidden file'; Relative = 'folder/.a' }
        @{ Label = 'a deeper file'; Relative = 'folder/sub/a.txt' }
    ) {
        $null = Get-Command Remove-SwSetupEntry -ErrorAction Stop
        Add-File $script:Work $Relative
        { Remove-SwSetupEntry -Path (Join-Path $script:Work 'folder') } | Should -Throw
        [System.IO.File]::ReadAllText((Get-Item2 $script:Work $Relative)) | Should -BeExactly 'content'
    }

    It 'S-5 takes <Label> for done' -ForEach @(
        @{ Label = 'a file that is not there'; Relative = 'gone.txt' }
        @{ Label = 'an entry in a folder that is not there'; Relative = 'gone/deeper/a.txt' }
        @{ Label = 'a missing name with brackets that another name would match'; Relative = 'a[1].txt' }
    ) {
        Add-File $script:Work 'a1.txt'
        $output = @(Remove-SwSetupEntry -Path (Get-Item2 $script:Work $Relative))
        $output.Count | Should -Be 0
        @([System.IO.Directory]::GetFileSystemEntries($script:Work)).Count | Should -Be 1
        [System.IO.File]::ReadAllText((Join-Path $script:Work 'a1.txt')) | Should -BeExactly 'content'
    }

    It 'S-5 removes the same entry twice without an error' {
        Add-File $script:Work 'a.txt'
        Remove-SwSetupEntry -Path (Join-Path $script:Work 'a.txt')
        Remove-SwSetupEntry -Path (Join-Path $script:Work 'a.txt')
        Test-Entry (Join-Path $script:Work 'a.txt') | Should -BeFalse
    }

    It 'S-5 clears the write protection of a file before it removes it' {
        Add-File $script:Work 'a.txt'
        $file = Join-Path $script:Work 'a.txt'
        # A second name of the same file shows what happened to the attribute; elsewhere a removal would work without it.
        $second = Join-Path $script:Work 'second.txt'
        $null = New-Item -ItemType HardLink -Path $second -Target $file -ErrorAction Stop
        [System.IO.File]::SetAttributes($file, [System.IO.FileAttributes]::ReadOnly)
        try {
            Remove-SwSetupEntry -Path $file
            Test-Entry $file | Should -BeFalse
            ([System.IO.File]::GetAttributes($second) -band [System.IO.FileAttributes]::ReadOnly) | Should -Be 0
        }
        finally {
            [System.IO.File]::SetAttributes($second, [System.IO.FileAttributes]::Normal)
        }
    }

    It 'S-5 removes a write protected empty folder' -Skip:(-not $script:OnWindows) {
        $folder = New-Folder (Join-Path $script:Work 'protected')
        [System.IO.File]::SetAttributes($folder, [System.IO.FileAttributes]::ReadOnly -bor [System.IO.FileAttributes]::Directory)
        Remove-SwSetupEntry -Path $folder
        Test-Entry $folder | Should -BeFalse
    }

    It 'S-4 removes a link to a folder as a link and leaves the target' {
        Add-File $script:Work 'real/a.txt'
        $link = Join-Path $script:Work 'link'
        New-Link $link (Join-Path $script:Work 'real')
        Remove-SwSetupEntry -Path $link
        Test-Entry $link | Should -BeFalse
        [System.IO.File]::ReadAllText((Get-Item2 $script:Work 'real/a.txt')) | Should -BeExactly 'content'
    }

    It 'S-4 removes a link that leads nowhere' {
        $target = New-Folder (Join-Path $script:Work 'gone')
        $link = Join-Path $script:Work 'link'
        New-Link $link $target
        [System.IO.Directory]::Delete($target)
        Remove-SwSetupEntry -Path $link
        Test-Entry $link | Should -BeFalse
    }

    It 'S-4 removes a link to a write protected file and leaves the file as it is' -Skip:$script:OnWindows {
        Add-File $script:Work 'real.txt'
        $real = Join-Path $script:Work 'real.txt'
        [System.IO.File]::SetAttributes($real, [System.IO.FileAttributes]::ReadOnly)
        $link = Join-Path $script:Work 'link.txt'
        New-Link $link $real
        try {
            Remove-SwSetupEntry -Path $link
            Test-Entry $link | Should -BeFalse
            ([System.IO.File]::GetAttributes($real) -band [System.IO.FileAttributes]::ReadOnly) | Should -Not -Be 0
            [System.IO.File]::ReadAllText($real) | Should -BeExactly 'content'
        }
        finally {
            [System.IO.File]::SetAttributes($real, [System.IO.FileAttributes]::Normal)
        }
    }

    It 'S-4 never removes the target of a link that is written with a trailing separator' {
        $null = Get-Command Remove-SwSetupEntry -ErrorAction Stop
        $empty = New-Folder (Join-Path $script:Work 'empty')
        $link = Join-Path $script:Work 'link'
        New-Link $link $empty
        try { Remove-SwSetupEntry -Path ($link + $script:Sep) }
        catch { Write-Verbose ('refused: ' + $_.Exception.Message) }
        [System.IO.Directory]::Exists($empty) | Should -BeTrue
    }

    It 'S-5 throws for the relative path <Label> and removes nothing' -ForEach @(
        @{ Label = 'of a name'; Parts = @('a.txt') }
        @{ Label = 'from the current folder'; Parts = @('.', 'a.txt') }
        @{ Label = 'through the parent folder'; Parts = @('..', '<folder>', 'a.txt') }
        @{ Label = 'of a folder and a name'; Parts = @('sub', 'b.txt') }
        @{ Label = 'of nothing'; Parts = @('') }
        @{ Label = 'of the current folder'; Parts = @('.') }
    ) {
        $null = Get-Command Remove-SwSetupEntry -ErrorAction Stop
        Add-File $script:Work 'a.txt'
        Add-File $script:Work 'sub/b.txt'
        $relative = [System.IO.Path]::Combine([string[]]@($Parts | ForEach-Object { $_.Replace('<folder>', (Split-Path -Leaf $script:Work)) }))
        $saved = [System.Environment]::CurrentDirectory
        Push-Location -LiteralPath $script:Work
        try {
            [System.Environment]::CurrentDirectory = $script:Work
            { Remove-SwSetupEntry -Path $relative } | Should -Throw
        }
        finally {
            [System.Environment]::CurrentDirectory = $saved
            Pop-Location
        }
        Test-Entry (Join-Path $script:Work 'a.txt') | Should -BeTrue
        Test-Entry (Get-Item2 $script:Work 'sub/b.txt') | Should -BeTrue
    }

    It 'S-5 throws for a path <Label> and removes nothing' -Skip:(-not $script:OnWindows) -ForEach @(
        @{ Label = 'with a drive and no folder from its root'; Form = 'drive' }
        @{ Label = 'from the root of the current drive'; Form = 'root' }
    ) {
        $null = Get-Command Remove-SwSetupEntry -ErrorAction Stop
        Add-File $script:Work 'a.txt'
        $file = Join-Path $script:Work 'a.txt'
        # Both forms lead to this file while the process stands in its folder.
        if ($Form -eq 'drive') { $path = $file.Substring(0, 2) + 'a.txt' }
        else { $path = $file.Substring(2) }
        $saved = [System.Environment]::CurrentDirectory
        try {
            [System.Environment]::CurrentDirectory = $script:Work
            { Remove-SwSetupEntry -Path $path } | Should -Throw
        }
        finally { [System.Environment]::CurrentDirectory = $saved }
        [System.IO.File]::Exists($file) | Should -BeTrue
    }

    It 'S-5 keeps a file hidden and a system file when it cannot be removed' -Skip:(-not $script:OnWindows) {
        $null = Get-Command Remove-SwSetupEntry -ErrorAction Stop
        Add-File $script:Work 'a.txt'
        $file = Join-Path $script:Work 'a.txt'
        $marks = [System.IO.FileAttributes]::Hidden -bor [System.IO.FileAttributes]::System
        [System.IO.File]::SetAttributes($file, ($marks -bor [System.IO.FileAttributes]::ReadOnly))
        # Others may read the file, nobody may delete it.
        $held = [System.IO.File]::Open($file, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        try {
            { Remove-SwSetupEntry -Path $file } | Should -Throw
            ([System.IO.File]::GetAttributes($file) -band $marks) | Should -Be $marks
        }
        finally {
            $held.Dispose()
            [System.IO.File]::SetAttributes($file, [System.IO.FileAttributes]::Normal)
        }
    }

    It 'S-5 keeps a folder hidden and a system folder when it cannot be removed' -Skip:(-not $script:OnWindows) {
        $null = Get-Command Remove-SwSetupEntry -ErrorAction Stop
        Add-File $script:Work 'folder/a.txt'
        $folder = Join-Path $script:Work 'folder'
        $marks = [System.IO.FileAttributes]::Hidden -bor [System.IO.FileAttributes]::System
        [System.IO.File]::SetAttributes($folder, ($marks -bor [System.IO.FileAttributes]::ReadOnly -bor [System.IO.FileAttributes]::Directory))
        try {
            { Remove-SwSetupEntry -Path $folder } | Should -Throw
            ([System.IO.File]::GetAttributes($folder) -band $marks) | Should -Be $marks
        }
        finally { [System.IO.File]::SetAttributes($folder, [System.IO.FileAttributes]::Directory) }
    }

    It 'S-5 throws for a file that is in use' -Skip:(-not $script:OnWindows) {
        $null = Get-Command Remove-SwSetupEntry -ErrorAction Stop
        Add-File $script:Work 'a.txt'
        $file = Join-Path $script:Work 'a.txt'
        $held = [System.IO.File]::Open($file, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        try { { Remove-SwSetupEntry -Path $file } | Should -Throw }
        finally { $held.Dispose() }
        [System.IO.File]::Exists($file) | Should -BeTrue
    }
}
