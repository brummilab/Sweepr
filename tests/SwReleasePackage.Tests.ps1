# Sweepr - tests for Get-SwReleasePackage and Remove-SwReleaseWork in lib\setup\release.ps1: the work
# folder, the download, the checksum, the archive and the removal of what was made.
#
# Rule numbers in the test names (LE-, S-) number the rules and the safety invariants of the release
# download.
#
# Platform notes:
#   - Invoke-SwReleaseRequest is a mock that serves fake release files, Get-SwReleaseLocalFolder one
#     that names a folder below $TestDrive, and Start-SwReleaseProcess one that fails. Nothing reaches
#     the network, nothing from a download is started.
#   - Links are symbolic links, on Windows junctions.
#   - Tests marked [W] describe Windows and run on Windows only.

BeforeDiscovery {
    $script:HostIsWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
}

BeforeAll {
    Add-Type -AssemblyName System.IO.Compression
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:ReleaseFile = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'release.ps1')
    . $script:ReleaseFile

    $script:HostIsWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $script:Tag = 'V1.2.3-windows'
    $script:ZipName = 'sweepr-1.2.3-x64.zip'
    $script:DownloadRoot = 'https://github.com/brummilab/sweepr/releases/download/V1.2.3-windows'
    $script:SumsAddress = "$($script:DownloadRoot)/SHA256SUMS.txt"
    $script:ZipAddress = "$($script:DownloadRoot)/$($script:ZipName)"

    function script:P([string]$Base, [string]$Rest) {
        $result = $Base
        foreach ($part in $Rest.Split('/')) { $result = [System.IO.Path]::Combine($result, $part) }
        $result
    }
    function script:New-Dir([string]$Path) { [void][System.IO.Directory]::CreateDirectory($Path); $Path }
    function script:Get-Sha([byte[]]$Bytes) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { ([System.BitConverter]::ToString($sha.ComputeHash($Bytes)) -replace '-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
    }
    # Entries: name -> text.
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
    function script:Get-GoodEntries([string]$Marker = 'good') {
        [ordered]@{
            'install.ps1' = "install $Marker"; 'sweepr.ps1' = "sweepr $Marker"; 'VERSION' = "1.2.3`n"
            'bin/analyze.exe' = 'MZ analyze'; 'bin/status.exe' = 'MZ status'
            'lib/setup/recovery.ps1' = 'recovery'; 'lib/setup/swap.ps1' = 'swap'
        }
    }
    function script:Get-Key([string]$Address) { ([uri]$Address).AbsoluteUri }
    # Gives one entry a negative unpacked size, in a ZIP64 field of the central directory.
    function script:Set-NegativeSize([byte[]]$Bytes, [string]$Name, [long]$Size) {
        $end = $Bytes.Length - 22
        $position = [System.BitConverter]::ToUInt32($Bytes, $end + 16)
        while ($Bytes[$position] -eq 0x50 -and $Bytes[$position + 2] -eq 1 -and $Bytes[$position + 3] -eq 2) {
            $nameLength = [System.BitConverter]::ToUInt16($Bytes, $position + 28)
            $extraLength = [System.BitConverter]::ToUInt16($Bytes, $position + 30)
            $commentLength = [System.BitConverter]::ToUInt16($Bytes, $position + 32)
            if ([System.Text.Encoding]::UTF8.GetString($Bytes, $position + 46, $nameLength) -ceq $Name) {
                $field = [byte[]](@(1, 0, 8, 0) + [System.BitConverter]::GetBytes($Size))
                $at = $position + 46 + $nameLength
                $result = [byte[]](@($Bytes[0..($at - 1)]) + @($field) + @($Bytes[($at + $extraLength)..($Bytes.Length - 1)]))
                [System.Array]::Copy([byte[]](255, 255, 255, 255), 0, $result, $position + 24, 4)
                [System.Array]::Copy([System.BitConverter]::GetBytes([uint16]$field.Length), 0, $result, $position + 30, 2)
                $newEnd = $result.Length - 22
                $directory = [System.BitConverter]::ToUInt32($result, $newEnd + 12) + $field.Length - $extraLength
                [System.Array]::Copy([System.BitConverter]::GetBytes([uint32]$directory), 0, $result, $newEnd + 12, 4)
                return , $result
            }
            $position += 46 + $nameLength + $extraLength + $commentLength
        }
        throw "no entry $Name"
    }
    # Calls the module in a process of its own, from a script without any try: only there a caller that
    # goes on after errors shows where a check does not stop.
    function script:Invoke-SwCarelessCaller([string]$Case, [string]$Preamble) {
        $folder = New-Dir ([System.IO.Path]::Combine($TestDrive, 'c-' + [guid]::NewGuid().ToString('N')))
        $null = New-Dir (P $folder 'Local/Temp')
        [System.IO.File]::WriteAllBytes((P $folder 'good.zip'), (New-ZipBytes (Get-GoodEntries)))
        $bad = Get-GoodEntries
        $bad['../x'] = 'x'
        [System.IO.File]::WriteAllBytes((P $folder 'bad.zip'), (New-ZipBytes $bad))
        $child = @'
param($ReleaseFile, $Root, $Case)
__PREAMBLE__
. $ReleaseFile
# A function that is not there would look the same as one that stops.
foreach ($name in 'Get-SwReleasePackage', 'Get-SwReleaseContent', 'Start-SwReleaseInstaller', 'Remove-SwReleaseWork') {
    if (-not (Get-Command $name -CommandType Function -ErrorAction Ignore)) { "missing:$name"; return }
}
# Names that no function uses: the stubs see the variables of their callers.
$servedRoot = $Root
$servedCase = $Case
$script:asked = 0
$script:started = 0
function Get-SwReleaseLocalFolder { if ($servedCase -ne 'local') { [System.IO.Path]::Combine($servedRoot, 'Local') } }
function Start-SwReleaseProcess { param($FilePath, $CommandLine) $script:started++; 0 }
function Invoke-SwReleaseRequest {
    param($Address, $MaximumBytes, $OutFile)
    $script:asked++
    if ($servedCase -eq 'hop') {
        if ($script:asked -gt 1) { throw 'The connection was closed' }
        return New-Object PSObject -Property @{ Status = 302; Location = 'https://release-assets.githubusercontent.com/a'; RateRemaining = $null; Bytes = $null }
    }
    if ($servedCase -eq 'network') { throw 'The connection was closed' }
    $status = 200
    if ($servedCase -eq 'status') { $status = 404 }
    $archive = 'good.zip'
    if ($servedCase -eq 'refused') { $archive = 'bad.zip' }
    $bytes = [System.IO.File]::ReadAllBytes([System.IO.Path]::Combine($servedRoot, $archive))
    if ($servedCase -eq 'notzip') { $bytes = [System.Text.Encoding]::ASCII.GetBytes('<html>') }
    if ("$Address" -like '*SHA256SUMS.txt') {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $hash = ([System.BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').ToLowerInvariant()
        if ($servedCase -eq 'checksum') { $hash = '0' * 64 }
        if ($servedCase -eq 'noline') { $hash = 'x' }
        $bytes = [System.Text.Encoding]::ASCII.GetBytes("$hash  sweepr-1.2.3-x64.zip`n")
    }
    if ($OutFile) { [System.IO.File]::WriteAllBytes($OutFile, $bytes); $bytes = $null }
    New-Object PSObject -Property @{ Status = $status; Location = $null; RateRemaining = $null; Bytes = $bytes }
}
$created = New-Object System.Collections.Generic.List[string]
if ($Case -eq 'address') {
    $content = Get-SwReleaseContent -Address 'https://evil.test/x' -MaximumBytes 100
    'returned:' + $content
    'asked:' + $script:asked
}
elseif ($Case -eq 'hop') {
    $content = Get-SwReleaseContent -Address 'https://github.com/brummilab/sweepr/releases/download/V1.2.3-windows/SHA256SUMS.txt' -MaximumBytes 100
    'returned:' + $content
    'asked:' + $script:asked
}
elseif ($Case -eq 'quote' -or $Case -eq 'relative') {
    $folder = [System.IO.Path]::Combine($servedRoot, 'files')
    $arguments = @('-InstallDir', 'x" -Uninstall "')
    if ($Case -eq 'relative') { $folder = 'files'; $arguments = @() }
    $code = Start-SwReleaseInstaller -Folder $folder -Arguments $arguments
    'returned:' + $code
    'started:' + $script:started
}
else {
    $assets = [string[]]@('SHA256SUMS.txt', 'sweepr-1.2.3-x64.zip')
    if ($Case -eq 'asset') { $assets = [string[]]@('SHA256SUMS.txt') }
    $release = New-Object PSObject -Property @{ Version = '1.2.3'; Tag = 'V1.2.3-windows'; Assets = $assets }
    $files = Get-SwReleasePackage -Release $release -Created $created
    if ($files) { 'returned:files' } else { 'returned:' }
    'unpacked:' + @([System.IO.Directory]::GetFiles([System.IO.Path]::Combine($servedRoot, 'Local'), 'install.ps1', [System.IO.SearchOption]::AllDirectories)).Count
    Remove-SwReleaseWork -Created $created
    'left:' + @([System.IO.Directory]::GetFileSystemEntries([System.IO.Path]::Combine($servedRoot, 'Local', 'Temp'))).Count
}
'@
        $script = P $folder 'caller.ps1'
        [System.IO.File]::WriteAllText($script, $child.Replace('__PREAMBLE__', $Preamble))
        $exe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        @(& $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $script $script:ReleaseFile $folder $Case) -join ' '
    }
    function script:Set-Answer([string]$Address, [int]$Status = 200, [byte[]]$Bytes = (New-Object byte[] 0), [string]$Location) {
        $script:Net[(Get-Key $Address)] = @{ Status = $Status; Bytes = $Bytes; Location = $Location }
    }
    # Serves the checksum file and the archive. -Sums replaces the checksum file.
    function script:Publish([byte[]]$Zip, [string]$Sums) {
        if (-not $PSBoundParameters.ContainsKey('Sums')) { $Sums = (Get-Sha $Zip) + "  $($script:ZipName)`n" }
        Set-Answer $script:SumsAddress -Bytes ([System.Text.Encoding]::ASCII.GetBytes($Sums))
        Set-Answer $script:ZipAddress -Bytes $Zip
    }
    function script:New-Release([string[]]$Assets = @('SHA256SUMS.txt', 'sweepr-1.2.3-x64.zip')) {
        [pscustomobject]@{ Version = '1.2.3'; Tag = $script:Tag; Assets = $Assets }
    }
    function script:Get-Package($Release = (New-Release)) {
        try { [pscustomobject]@{ Path = (Get-SwReleasePackage -Release $Release -Created $script:Created); Error = '' } }
        catch { [pscustomobject]@{ Path = $null; Error = [string]$_.Exception.Message } }
    }
    function script:Get-Entries([string]$Folder) {
        if (-not [System.IO.Directory]::Exists($Folder)) { return @() }
        @([System.IO.Directory]::GetFileSystemEntries($Folder, '*', [System.IO.SearchOption]::AllDirectories) | Sort-Object)
    }
    function script:New-Link([string]$Path, [string]$Target) {
        $type = 'SymbolicLink'
        if ($script:HostIsWindows) { $type = 'Junction' }
        $null = New-Item -ItemType $type -Path $Path -Target $Target -ErrorAction Stop
    }
    function script:Remove-Link([string]$Path) {
        if ([System.IO.Directory]::Exists($Path)) { [System.IO.Directory]::Delete($Path) }
        elseif ([System.IO.File]::Exists($Path)) { [System.IO.File]::Delete($Path) }
    }
}

Describe 'Get-SwReleasePackage' {
    BeforeEach {
        $script:Root = New-Dir ([System.IO.Path]::Combine($TestDrive, 'p-' + [guid]::NewGuid().ToString('N')))
        $script:Local = New-Dir (P $script:Root 'Local')
        $script:Temp = New-Dir (P $script:Local 'Temp')
        $script:Created = New-Object System.Collections.Generic.List[string]
        $script:Net = @{}
        $script:Asked = New-Object System.Collections.Generic.List[string]
        $script:Limits = New-Object System.Collections.Generic.List[long]

        Mock Get-SwReleaseLocalFolder { $script:Local }
        Mock Start-SwReleaseProcess { throw 'nothing may be started' }
        Mock Invoke-SwReleaseRequest {
            $key = Get-Key ([string]$Address)
            $script:Asked.Add($key)
            $script:Limits.Add([long]$MaximumBytes)
            if (-not $script:Net.ContainsKey($key)) { throw 'The connection was closed' }
            $answer = $script:Net[$key]
            $bytes = $answer.Bytes
            if ($bytes.Length -gt $MaximumBytes) { throw 'too large' }
            if ($OutFile) {
                if ($answer.Status -eq 200) { [System.IO.File]::WriteAllBytes([string]$OutFile, $bytes) }
                $bytes = $null
            }
            [pscustomobject]@{ Status = $answer.Status; Location = $answer.Location; RateRemaining = $null; Bytes = $bytes }
        }
    }

    Context 'a release in order' {
        It 'LE-8 returns the files folder of a new work folder below the local Temp folder' {
            Publish (New-ZipBytes (Get-GoodEntries))
            $result = Get-Package
            $result.Error | Should -BeExactly ''
            $files = [System.IO.Path]::GetFullPath([string]$result.Path).TrimEnd('\', '/')
            [System.IO.Path]::GetFileName($files) | Should -BeExactly 'files'
            $work = [System.IO.Path]::GetDirectoryName($files)
            [System.IO.Path]::GetFileName($work) | Should -Match '^sweepr-[0-9a-fA-F]{32}$'
            [System.IO.Path]::GetDirectoryName($work) | Should -BeExactly ([System.IO.Path]::GetFullPath($script:Temp))
            [System.IO.File]::ReadAllText((P $files 'install.ps1')) | Should -BeExactly 'install good'
            [System.IO.File]::ReadAllText((P $files 'lib/setup/swap.ps1')) | Should -BeExactly 'swap'
        }

        It 'LE-3 S-8 asks for the checksum file, then the archive, at addresses it builds itself' {
            Publish (New-ZipBytes (Get-GoodEntries))
            (Get-Package).Error | Should -BeExactly ''
            $script:Asked -join ' ' | Should -BeExactly ((Get-Key $script:SumsAddress) + ' ' + (Get-Key $script:ZipAddress))
            $script:Limits -join ' ' | Should -BeExactly '65536 104857600'
        }

        It 'LE-4 follows the redirects of GitHub for both files' {
            $zip = New-ZipBytes (Get-GoodEntries)
            $sums = [System.Text.Encoding]::ASCII.GetBytes((Get-Sha $zip) + "  $($script:ZipName)`n")
            $host1 = 'https://release-assets.githubusercontent.com'
            Set-Answer $script:SumsAddress -Status 302 -Location "$host1/sums?sig=1"
            Set-Answer "$host1/sums?sig=1" -Bytes $sums
            Set-Answer $script:ZipAddress -Status 302 -Location "$host1/zip?sig=2"
            Set-Answer "$host1/zip?sig=2" -Bytes $zip
            (Get-Package).Error | Should -BeExactly ''
            $script:Asked.Count | Should -Be 4
        }

        It 'LE-8 makes a new folder each time' {
            Publish (New-ZipBytes (Get-GoodEntries))
            $first = (Get-Package).Path
            $second = (Get-Package).Path
            $second | Should -Not -BeExactly $first
            @([System.IO.Directory]::GetDirectories($script:Temp)).Count | Should -Be 2
        }

        It 'S-6 writes nothing outside the work folder' {
            [System.IO.File]::WriteAllText((P $script:Temp 'other.txt'), 'mine')
            $null = New-Dir (P $script:Local 'Sweepr')
            Publish (New-ZipBytes (Get-GoodEntries))
            $before = @(Get-Entries $script:Root)
            (Get-Package).Error | Should -BeExactly ''
            $new = @(Get-Entries $script:Root | Where-Object { $before -notcontains $_ })
            @($new | Where-Object { $_ -notmatch '[\\/]Local[\\/]Temp[\\/]sweepr-[0-9a-fA-F]{32}([\\/]|$)' }) -join ' ' | Should -BeExactly ''
            [System.IO.File]::ReadAllText((P $script:Temp 'other.txt')) | Should -BeExactly 'mine'
        }

        It 'LE-8 S-3 takes the folder from Windows, not from TEMP, TMP or LOCALAPPDATA' {
            $trap = New-Dir (P $script:Root 'trap')
            $names = @('TEMP', 'TMP', 'TMPDIR', 'LOCALAPPDATA')
            $saved = @{}
            foreach ($name in $names) { $saved[$name] = [System.Environment]::GetEnvironmentVariable($name) }
            Publish (New-ZipBytes (Get-GoodEntries))
            try {
                foreach ($name in $names) { [System.Environment]::SetEnvironmentVariable($name, $trap) }
                $result = Get-Package
            }
            finally {
                foreach ($name in $names) { [System.Environment]::SetEnvironmentVariable($name, $saved[$name]) }
            }
            $result.Error | Should -BeExactly ''
            [string]$result.Path | Should -BeLike (P $script:Temp '*')
            @(Get-Entries $trap).Count | Should -Be 0
        }

        It 'LE-10 enters everything it makes, so that nothing is left after the removal' {
            Publish (New-ZipBytes (Get-GoodEntries))
            (Get-Package).Error | Should -BeExactly ''
            Remove-SwReleaseWork -Created $script:Created
            @(Get-Entries $script:Temp).Count | Should -Be 0
            [System.IO.Directory]::Exists($script:Temp) | Should -BeTrue
        }

        It 'LE-10 enters a path only after it has made it' {
            Publish (New-ZipBytes (Get-GoodEntries))
            $script:Created = New-Object System.Collections.ObjectModel.ObservableCollection[string]
            $script:Early = New-Object System.Collections.Generic.List[string]
            $script:Created.add_CollectionChanged({
                    param($source, $change)
                    foreach ($path in $change.NewItems) {
                        if (-not ([System.IO.File]::Exists($path) -or [System.IO.Directory]::Exists($path))) { $script:Early.Add($path) }
                    }
                })
            (Get-Package).Error | Should -BeExactly ''
            @($script:Created | Where-Object { $_ -like '*package.zip' }).Count | Should -Be 1
            $script:Early -join ' ' | Should -BeExactly ''
        }

        It 'LE-10 S-1 leaves a <Label> named package.zip that it did not make' -ForEach @(
            @{ Label = 'file'; Kind = 'file' }
            @{ Label = 'folder'; Kind = 'folder' }
        ) {
            Publish (New-ZipBytes (Get-GoodEntries))
            # The list tells when the work folder is there; somebody else is quicker with package.zip.
            $script:Created = New-Object System.Collections.ObjectModel.ObservableCollection[string]
            $script:Foreign = $null
            $script:ForeignKind = $Kind
            $script:Created.add_CollectionChanged({
                    param($source, $change)
                    foreach ($path in $change.NewItems) {
                        if ($script:Foreign -or [System.IO.Path]::GetFileName($path) -notmatch '^sweepr-[0-9a-fA-F]{32}$') { continue }
                        $script:Foreign = [System.IO.Path]::Combine($path, 'package.zip')
                        if ($script:ForeignKind -eq 'file') { [System.IO.File]::WriteAllText($script:Foreign, 'foreign') }
                        else { $null = [System.IO.Directory]::CreateDirectory($script:Foreign) }
                    }
                })
            $result = Get-Package
            $script:Foreign | Should -Not -BeNullOrEmpty
            $result.Error | Should -Match ('^Cannot use ' + [regex]::Escape($script:Foreign) + ': .+\. Nothing was changed\.$')
            $script:Asked | Should -Not -Contain (Get-Key $script:ZipAddress)
            Remove-SwReleaseWork -Created $script:Created
            if ($Kind -eq 'file') { [System.IO.File]::ReadAllText($script:Foreign) | Should -BeExactly 'foreign' }
            else { [System.IO.Directory]::Exists($script:Foreign) | Should -BeTrue }
        }

        It 'LE-9 names package.zip when it cannot be opened after the download (<Label>)' -ForEach @(
            @{ Label = 'held by another program'; Then = 'hold' }
            @{ Label = 'removed by another program'; Then = 'delete' }
        ) {
            Publish (New-ZipBytes (Get-GoodEntries))
            $script:Then = $Then
            $script:Held = $null
            $script:Package = $null
            Mock Get-SwReleaseContent {
                if (-not $OutFile) {
                    return , [byte[]]$script:Net[(Get-Key ([string]$Address))].Bytes
                }
                $script:Package = [string]$OutFile
                [System.IO.File]::WriteAllBytes($script:Package, $script:Net[(Get-Key ([string]$Address))].Bytes)
                if ($script:Then -eq 'delete') { [System.IO.File]::Delete($script:Package) }
                else { $script:Held = [System.IO.File]::Open($script:Package, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None) }
            }
            try { $result = Get-Package }
            finally { if ($script:Held) { $script:Held.Dispose() } }
            $result.Error | Should -Match ('^Cannot use ' + [regex]::Escape($script:Package) + ': .+\. Nothing was changed\.$')
            Should -Invoke Start-SwReleaseProcess -Times 0 -Exactly
            Remove-SwReleaseWork -Created $script:Created
            @(Get-Entries $script:Temp).Count | Should -Be 0
        }

        It 'LE-6 unpacks from the file that it checked, also when the path is given other content' {
            Publish (New-ZipBytes (Get-GoodEntries))
            $script:OtherZip = New-ZipBytes (Get-GoodEntries 'swapped')
            Mock Get-SwReleaseArchiveProblem {
                $zip = @($script:Created | Where-Object { $_ -like '*package.zip' })[0]
                try {
                    [System.IO.File]::Delete($zip)
                    [System.IO.File]::WriteAllBytes($zip, $script:OtherZip)
                }
                catch { $null = $_ }
            }
            $result = Get-Package
            $result.Error | Should -BeExactly ''
            [System.IO.File]::ReadAllText((P $result.Path 'install.ps1')) | Should -BeExactly 'install good'
        }

        It 'LE-6 [W] lets nobody write the archive while it is checked and unpacked' -Skip:(-not $script:HostIsWindows) {
            Publish (New-ZipBytes (Get-GoodEntries))
            $script:Writable = $null
            Mock Expand-SwReleaseArchive {
                $zip = [System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($Destination.TrimEnd('\')), 'package.zip')
                try {
                    $stream = [System.IO.File]::Open($zip, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
                    $stream.Dispose()
                    $script:Writable = $true
                }
                catch [System.IO.IOException] { $script:Writable = $false }
            }
            (Get-Package).Error | Should -BeExactly ''
            $script:Writable | Should -BeFalse
        }
    }

    Context 'missing files' {
        It 'LE-3 asks nothing when <Missing> is not among the files of the release' -ForEach @(
            @{ Missing = 'SHA256SUMS.txt'; Assets = @('sweepr-1.2.3-x64.zip') }
            @{ Missing = 'sweepr-1.2.3-x64.zip'; Assets = @('SHA256SUMS.txt', 'sweepr-1.2.3-x64-portable.zip') }
            @{ Missing = 'SHA256SUMS.txt'; Assets = @() }
        ) {
            Publish (New-ZipBytes (Get-GoodEntries))
            $result = Get-Package (New-Release $Assets)
            if ($Assets.Count -gt 0) {
                $result.Error | Should -BeExactly "Release V1.2.3-windows is incomplete: $Missing is missing. Nothing was changed."
            }
            else { $result.Error | Should -Match '^Release V1\.2\.3-windows is incomplete: \S+ is missing\. Nothing was changed\.$' }
            $script:Asked.Count | Should -Be 0
            @(Get-Entries $script:Temp).Count | Should -Be 0
        }

        It 'LE-6 S-10 does not load the archive without one hash for it (<Label>)' -ForEach @(
            @{ Label = 'only the portable archive is listed'; Sums = (('a' * 64) + "  sweepr-1.2.3-x64-portable.zip`n") }
            @{ Label = 'two different hashes'; Sums = (('a' * 64) + "  sweepr-1.2.3-x64.zip`n" + ('b' * 64) + "  sweepr-1.2.3-x64.zip`n") }
            @{ Label = 'an empty checksum file'; Sums = '' }
        ) {
            Publish (New-ZipBytes (Get-GoodEntries)) -Sums $Sums
            $result = Get-Package
            $result.Error | Should -BeExactly 'Release V1.2.3-windows is incomplete: SHA256SUMS.txt (sweepr-1.2.3-x64.zip) is missing. Nothing was changed.'
            $script:Asked -join ' ' | Should -BeExactly (Get-Key $script:SumsAddress)
            Remove-SwReleaseWork -Created $script:Created
            @(Get-Entries $script:Temp).Count | Should -Be 0
        }

        It 'LE-6 reads the checksum file as the release build writes it' {
            $zip = New-ZipBytes (Get-GoodEntries)
            $sums = (('c' * 64) + "  sweepr-1.2.3-x64-portable.zip`n" + (Get-Sha $zip) + "  sweepr-1.2.3-x64.zip`n" + ('d' * 64) + "  status-windows-x64.exe`n")
            Publish $zip -Sums $sums
            (Get-Package).Error | Should -BeExactly ''
        }
    }

    Context 'a download that does not match' {
        It 'LE-6 S-12 deletes the archive and unpacks nothing when it is <Label>' -ForEach @(
            @{ Label = 'changed in one byte'; Change = 'flip' }
            @{ Label = 'too short'; Change = 'short' }
            @{ Label = 'too long'; Change = 'long' }
            @{ Label = 'empty'; Change = 'empty' }
        ) {
            $zip = New-ZipBytes (Get-GoodEntries)
            Publish $zip
            $served = [byte[]]$zip.Clone()
            switch ($Change) {
                'flip' { $served[40] = $served[40] -bxor 1 }
                'short' { $served = [byte[]]$zip[0..($zip.Length - 2)] }
                'long' { $served = [byte[]](@($zip) + @(0)) }
                'empty' { $served = New-Object byte[] 0 }
            }
            Set-Answer $script:ZipAddress -Bytes $served
            Mock Expand-SwReleaseArchive { }
            $result = Get-Package
            $result.Error | Should -BeExactly 'The download does not match the published checksum and was deleted. Nothing was changed.'
            Should -Invoke Expand-SwReleaseArchive -Times 0 -Exactly
            Should -Invoke Start-SwReleaseProcess -Times 0 -Exactly
            @(Get-Entries $script:Temp | Where-Object { $_ -like '*package.zip' -or $_ -like '*install.ps1' }).Count | Should -Be 0
            Remove-SwReleaseWork -Created $script:Created
            @(Get-Entries $script:Temp).Count | Should -Be 0
        }
    }

    Context 'an archive that is refused' {
        It 'LE-7 S-11 S-12 unpacks nothing when <Label>' -ForEach @(
            @{ Label = 'an entry leaves the folder'; Extra = @{ '../x' = 'x' } }
            @{ Label = 'an entry leaves a folder of the archive'; Extra = @{ 'a/../../x' = 'x' } }
            @{ Label = 'an entry is rooted'; Extra = @{ '/x' = 'x' } }
            @{ Label = 'an entry names a drive'; Extra = @{ 'C:/x' = 'x' } }
            @{ Label = 'an entry has backslashes'; Extra = @{ '..\x' = 'x' } }
            @{ Label = 'a segment ends in a dot'; Extra = @{ 'a./x' = 'x' } }
            @{ Label = 'an entry is a device name'; Extra = @{ 'NUL' = 'x' } }
            @{ Label = 'a name has a space'; Extra = @{ 'a b' = 'x' } }
            @{ Label = 'two names differ in case only'; Extra = @{ 'Install.ps1' = 'x' } }
            @{ Label = 'the portable marker is there'; Extra = @{ 'sweepr.portable' = '' } }
        ) {
            $entries = Get-GoodEntries
            foreach ($name in $Extra.Keys) {
                # [ordered] compares keys without case; a second spelling needs a dictionary that does not.
                $all = New-Object System.Collections.Specialized.OrderedDictionary([System.StringComparer]::Ordinal)
                foreach ($key in $entries.Keys) { $all.Add($key, $entries[$key]) }
                $all.Add($name, $Extra[$name])
            }
            Publish (New-ZipBytes $all)
            $result = Get-Package
            $result.Error | Should -Match '^The release archive was refused: .+\. Nothing was changed\.$'
            @(Get-Entries $script:Temp | Where-Object { [System.IO.File]::Exists($_) -and $_ -notlike '*package.zip' }).Count | Should -Be 0
            [System.IO.File]::Exists((P $script:Temp 'x')) | Should -BeFalse
            [System.IO.File]::Exists((P $script:Local 'x')) | Should -BeFalse
            Should -Invoke Start-SwReleaseProcess -Times 0 -Exactly
            Remove-SwReleaseWork -Created $script:Created
            @(Get-Entries $script:Temp).Count | Should -Be 0
        }

        It 'LE-7 S-11 writes no entry of an archive with the size <Size>' -ForEach @(
            @{ Size = [long]-1 }, @{ Size = [long]-16 }
        ) {
            $entries = Get-GoodEntries
            $entries['lib/neg'] = 'abc'
            Publish (Set-NegativeSize (New-ZipBytes $entries) 'lib/neg' $Size)
            Mock Expand-SwReleaseArchive { }
            $result = Get-Package
            $result.Error | Should -Match '^The release archive was refused: .+\. Nothing was changed\.$'
            Should -Invoke Expand-SwReleaseArchive -Times 0 -Exactly
            @(Get-Entries $script:Temp | Where-Object { [System.IO.File]::Exists($_) -and $_ -notlike '*package.zip' }).Count | Should -Be 0
            Should -Invoke Start-SwReleaseProcess -Times 0 -Exactly
        }

        It 'LE-7 S-12 refuses a release archive with another version' {
            $entries = Get-GoodEntries
            $entries['VERSION'] = '1.2.2'
            Publish (New-ZipBytes $entries)
            (Get-Package).Error | Should -Match '^The release archive was refused: '
        }

        It 'LE-7 refuses a file that is not a ZIP archive, although its checksum is right' {
            Publish ([System.Text.Encoding]::ASCII.GetBytes('<html>blocked</html>'))
            (Get-Package).Error | Should -Match '^The release archive was refused: .+\. Nothing was changed\.$'
            Should -Invoke Start-SwReleaseProcess -Times 0 -Exactly
            Remove-SwReleaseWork -Created $script:Created
            @(Get-Entries $script:Temp).Count | Should -Be 0
        }

        It 'LE-7 judges the archive before it unpacks and gives the reason' {
            Publish (New-ZipBytes (Get-GoodEntries))
            Mock Get-SwReleaseArchiveProblem { 'a reason from the check' }
            Mock Expand-SwReleaseArchive { }
            $result = Get-Package
            $result.Error | Should -BeExactly 'The release archive was refused: a reason from the check. Nothing was changed.'
            Should -Invoke Get-SwReleaseArchiveProblem -Times 1 -Exactly -ParameterFilter { $Version -eq '1.2.3' }
            Should -Invoke Expand-SwReleaseArchive -Times 0 -Exactly
        }
    }

    Context 'requests that fail' {
        It 'LE-5 reports status <Status> for <File>' -ForEach @(
            @{ Status = 404; File = 'SHA256SUMS.txt' }
            @{ Status = 500; File = 'sweepr-1.2.3-x64.zip' }
        ) {
            Publish (New-ZipBytes (Get-GoodEntries))
            Set-Answer "$($script:DownloadRoot)/$File" -Status $Status
            (Get-Package).Error | Should -BeExactly "GitHub answered with status $Status for $($script:DownloadRoot)/$File. Nothing was changed."
            Remove-SwReleaseWork -Created $script:Created
            @(Get-Entries $script:Temp).Count | Should -Be 0
        }

        It 'LE-5 reports a connection that fails for the archive' {
            Publish (New-ZipBytes (Get-GoodEntries))
            $script:Net.Remove((Get-Key $script:ZipAddress))
            (Get-Package).Error | Should -Match '^Cannot reach GitHub: .+ Nothing was changed\.$'
            Remove-SwReleaseWork -Created $script:Created
            @(Get-Entries $script:Temp).Count | Should -Be 0
        }

        It 'LE-4 S-8 refuses a redirect of the archive to another host' {
            Publish (New-ZipBytes (Get-GoodEntries))
            Set-Answer $script:ZipAddress -Status 302 -Location 'https://evil.test/sweepr.zip'
            (Get-Package).Error | Should -Match '^Download refused: https://evil\.test/? is not an allowed address\. Nothing was changed\.$'
            $script:Asked | Should -Not -Contain (Get-Key 'https://evil.test/sweepr.zip')
        }
    }

    Context 'the work folder' {
        It 'LE-8 stops when the local folder is not known' {
            Publish (New-ZipBytes (Get-GoodEntries))
            Mock Get-SwReleaseLocalFolder { }
            $before = @(Get-Entries $script:Root)
            $result = Get-Package
            $result.Error | Should -Match '^Cannot use .*: .+\. Nothing was changed\.$'
            $script:Asked | Should -Not -Contain (Get-Key $script:ZipAddress)
            @(Get-Entries $script:Root).Count | Should -Be $before.Count
        }

        It 'LE-8 S-4 writes nothing through a linked <Label>' -ForEach @(
            @{ Label = 'Temp folder'; Which = 'Temp' }
            @{ Label = 'local application data folder'; Which = 'Local' }
        ) {
            Publish (New-ZipBytes (Get-GoodEntries))
            $target = New-Dir (P $script:Root 'target')
            if ($Which -eq 'Temp') {
                $link = $script:Temp
                [System.IO.Directory]::Delete($link)
            }
            else {
                $null = New-Dir (P $target 'Temp')
                $link = P $script:Root 'LinkedLocal'
                $script:Local = $link
            }
            $before = @(Get-Entries $target)
            New-Link $link $target
            try {
                $result = Get-Package
                $result.Error | Should -Match '^Cannot use .+\. Nothing was changed\.$'
                @(Get-Entries $target).Count | Should -Be $before.Count
                $script:Asked | Should -Not -Contain (Get-Key $script:ZipAddress)
            }
            finally { Remove-Link $link }
        }
    }

    Context 'loaded from the block only' {
        It 'LF-7 fetches and removes a release in a new process that has nothing but the block' {
            $text = [System.IO.File]::ReadAllText($script:ReleaseFile) -replace "`r`n", "`n"
            $block = [regex]::Match($text, '(?ms)^# <release-functions>[ \t]*\n(.*?)^# </release-functions>[ \t]*$').Groups[1].Value
            $block | Should -Not -BeNullOrEmpty
            $zip = New-ZipBytes (Get-GoodEntries)
            [System.IO.File]::WriteAllBytes((P $script:Root 'served.zip'), $zip)
            $stubs = @'
# Names that no function uses: the stubs see the variables of their callers.
$servedRoot = $PSScriptRoot
$servedZip = [System.IO.File]::ReadAllBytes([System.IO.Path]::Combine($servedRoot, 'served.zip'))
$sha = [System.Security.Cryptography.SHA256]::Create()
$servedSums = ([System.BitConverter]::ToString($sha.ComputeHash($servedZip)) -replace '-', '').ToLowerInvariant() + "  sweepr-1.2.3-x64.zip`n"
function Get-SwReleaseLocalFolder { [System.IO.Path]::Combine($servedRoot, 'Local') }
function Invoke-SwReleaseRequest {
    param($Address, $MaximumBytes, $OutFile)
    $bytes = $servedZip
    if ("$Address" -like '*SHA256SUMS.txt') { $bytes = [System.Text.Encoding]::ASCII.GetBytes($servedSums) }
    if ($OutFile) { [System.IO.File]::WriteAllBytes($OutFile, $bytes); $bytes = $null }
    New-Object PSObject -Property @{ Status = 200; Location = $null; RateRemaining = $null; Bytes = $bytes }
}
$created = New-Object System.Collections.Generic.List[string]
try {
    $release = Select-SwRelease -Json '[{"tag_name":"V1.2.3-windows","draft":false,"prerelease":false,"assets":[{"name":"SHA256SUMS.txt","state":"uploaded"},{"name":"sweepr-1.2.3-x64.zip","state":"uploaded"}]}]'
    $files = Get-SwReleasePackage -Release $release -Created $created
    'content:' + [System.IO.File]::ReadAllText([System.IO.Path]::Combine($files, 'install.ps1'))
}
catch { 'error:' + $_.Exception.Message }
finally { Remove-SwReleaseWork -Created $created }
'@
            $script = P $script:Root 'alone.ps1'
            [System.IO.File]::WriteAllText($script, $block + "`n" + $stubs)
            $exe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
            $output = @(& $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $script)
            $output -join "`n" | Should -BeExactly 'content:install good'
            @(Get-Entries $script:Temp).Count | Should -Be 0
        }
    }
}

Describe 'a caller that goes on after errors or uses strict mode' {
    It 'S-12 fetches a release that is in order, with <Preamble>' -ForEach @(
        @{ Preamble = '$ErrorActionPreference = ''SilentlyContinue''' }
        @{ Preamble = 'Set-StrictMode -Version Latest; $ErrorActionPreference = ''Stop''' }
    ) {
        Invoke-SwCarelessCaller 'good' $Preamble | Should -BeExactly 'returned:files unpacked:1 left:0'
    }

    It 'S-12 returns no folder when <Label>' -ForEach @(
        @{ Label = 'a file is not among the files of the release'; Case = 'asset' }
        @{ Label = 'the checksum file has no line for the archive'; Case = 'noline' }
        @{ Label = 'the download does not match the checksum'; Case = 'checksum' }
        @{ Label = 'the archive is refused'; Case = 'refused' }
        @{ Label = 'the download is not a ZIP archive'; Case = 'notzip' }
        @{ Label = 'GitHub cannot be reached'; Case = 'network' }
        @{ Label = 'GitHub answers with an error'; Case = 'status' }
        @{ Label = 'the local folder is not known'; Case = 'local' }
    ) {
        Invoke-SwCarelessCaller $Case '$ErrorActionPreference = ''SilentlyContinue''' |
            Should -BeExactly 'returned: unpacked:0 left:0'
    }

    It 'S-8 asks no address that is not allowed' {
        Invoke-SwCarelessCaller 'address' '$ErrorActionPreference = ''SilentlyContinue''' |
            Should -BeExactly 'returned: asked:0'
    }

    It 'S-12 asks nothing more after a request that failed behind a redirect' {
        Invoke-SwCarelessCaller 'hop' '$ErrorActionPreference = ''SilentlyContinue''' |
            Should -BeExactly 'returned: asked:2'
    }

    It 'S-12 starts no installer for <Label>' -ForEach @(
        @{ Label = 'an argument with a quote'; Case = 'quote' }
        @{ Label = 'a folder without an absolute path'; Case = 'relative' }
    ) {
        Invoke-SwCarelessCaller $Case '$ErrorActionPreference = ''SilentlyContinue''' |
            Should -BeExactly 'returned: started:0'
    }
}

Describe 'Remove-SwReleaseWork' {
    BeforeEach {
        $script:Root = New-Dir ([System.IO.Path]::Combine($TestDrive, 'r-' + [guid]::NewGuid().ToString('N')))
        $script:Work = New-Dir (P $script:Root 'sweepr-00000000000000000000000000000000')
        $script:Files = New-Dir (P $script:Work 'files')
        $script:Lib = New-Dir (P $script:Files 'lib')
        $script:Zip = P $script:Work 'package.zip'
        $script:A = P $script:Files 'a.ps1'
        $script:B = P $script:Lib 'b.ps1'
        foreach ($file in @($script:Zip, $script:A, $script:B)) { [System.IO.File]::WriteAllText($file, 'x') }
        $script:Created = New-Object System.Collections.Generic.List[string]
        foreach ($path in @($script:Work, $script:Zip, $script:Files, $script:A, $script:Lib, $script:B)) { $script:Created.Add($path) }
    }

    It 'LE-10 removes what the list names, and nothing else' {
        [System.IO.File]::WriteAllText((P $script:Root 'beside.txt'), 'mine')
        $output = @(Remove-SwReleaseWork -Created $script:Created)
        $output.Count | Should -Be 0
        [System.IO.Directory]::Exists($script:Work) | Should -BeFalse
        [System.IO.File]::ReadAllText((P $script:Root 'beside.txt')) | Should -BeExactly 'mine'
    }

    It 'LE-10 S-5 keeps a file that appeared during the run, and its folders' {
        $foreign = P $script:Lib 'mine.txt'
        [System.IO.File]::WriteAllText($foreign, 'mine')
        { Remove-SwReleaseWork -Created $script:Created } | Should -Not -Throw
        [System.IO.File]::ReadAllText($foreign) | Should -BeExactly 'mine'
        [System.IO.File]::Exists($script:B) | Should -BeFalse
        [System.IO.File]::Exists($script:A) | Should -BeFalse
        [System.IO.File]::Exists($script:Zip) | Should -BeFalse
    }

    It 'LE-10 does not fail for entries that are gone already' {
        [System.IO.File]::Delete($script:A)
        $script:Created.Add((P $script:Work 'never-made'))
        { Remove-SwReleaseWork -Created $script:Created } | Should -Not -Throw
        [System.IO.Directory]::Exists($script:Work) | Should -BeFalse
    }

    It 'LE-10 does not fail for an empty list' {
        { Remove-SwReleaseWork -Created (New-Object System.Collections.Generic.List[string]) } | Should -Not -Throw
        [System.IO.File]::Exists($script:A) | Should -BeTrue
    }

    It 'S-4 deletes nothing through a folder that became a link' {
        $target = New-Dir (P $script:Root 'target')
        $outside = P $target 'b.ps1'
        [System.IO.File]::WriteAllText($outside, 'mine')
        [System.IO.File]::Delete($script:B)
        [System.IO.Directory]::Delete($script:Lib)
        New-Link $script:Lib $target
        try {
            { Remove-SwReleaseWork -Created $script:Created } | Should -Not -Throw
            [System.IO.File]::ReadAllText($outside) | Should -BeExactly 'mine'
        }
        finally { Remove-Link $script:Lib }
    }

    It 'S-4 deletes nothing when the work folder became a link' {
        $target = New-Dir (P $script:Root 'moved')
        [System.IO.Directory]::Delete($script:Work, $true)
        $null = New-Dir (P $target 'files/lib')
        foreach ($name in @('package.zip', 'files/a.ps1', 'files/lib/b.ps1')) { [System.IO.File]::WriteAllText((P $target $name), 'mine') }
        New-Link $script:Work $target
        try {
            { Remove-SwReleaseWork -Created $script:Created } | Should -Not -Throw
            @([System.IO.Directory]::GetFiles($target, '*', [System.IO.SearchOption]::AllDirectories)).Count | Should -Be 3
        }
        finally { Remove-Link $script:Work }
    }

    It 'LE-10 [W] goes on after a file that is open' -Skip:(-not $script:HostIsWindows) {
        $held = [System.IO.File]::Open($script:A, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        try {
            { Remove-SwReleaseWork -Created $script:Created } | Should -Not -Throw
            [System.IO.File]::Exists($script:B) | Should -BeFalse
            [System.IO.File]::Exists($script:Zip) | Should -BeFalse
        }
        finally { $held.Dispose() }
        [System.IO.File]::Exists($script:A) | Should -BeTrue
    }
}
