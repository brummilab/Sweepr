# Sweepr - setup: links, hashes, the file list, which files of a program folder came from Sweepr, and
# the recovery of an interrupted update
#
# Loads no other file and must stay able to run on its own, because an update keeps a copy of it that has
# to work while lib\ is half exchanged. Loading writes nothing and only defines functions and the script
# variables below, which are read at every use. Started directly it brings an interrupted update of the
# program folder SetupRoot to an end.

# Not named Root: a param block resets the variable of the same name in whoever loads the file.
param([string]$SetupRoot)

# Longest wait for a file that another program holds: for one step, and for a whole way back.
$script:SwSetupRetrySeconds = 5
$script:SwSetupUndoSeconds = 30
$script:SwSetupBusyMessage = 'Sweepr is being changed in another window. Try again in a moment.'

function Test-SwSetupUnlinked {
    # True when neither the path nor an existing folder above it is a reparse point. Whatever cannot be
    # read counts as linked.
    param([string]$Path)

    try {
        if (-not [System.IO.Path]::IsPathRooted($Path)) { return $false }
        $current = [System.IO.Path]::GetFullPath($Path)
        # With a closing separator the file system follows a link instead of naming it.
        if ($current.Length -gt [System.IO.Path]::GetPathRoot($current).Length) {
            $current = $current.TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
        }
        while (-not [string]::IsNullOrEmpty($current)) {
            try {
                if (([System.IO.File]::GetAttributes($current) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
            }
            catch [System.IO.FileNotFoundException] { $null = $_ }
            catch [System.IO.DirectoryNotFoundException] { $null = $_ }
            $current = [System.IO.Path]::GetDirectoryName($current)
        }
        return $true
    }
    catch { return $false }
}

function Get-SwSetupHash {
    # SHA-256 of a file as 64 small hex characters. Throws when the file cannot be read.
    param([string]$Path)

    $ErrorActionPreference = 'Stop'
    $stream = [System.IO.FileStream]::new($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    try {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { return [System.BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
    }
    finally { $stream.Dispose() }
}

function Test-SwSetupName {
    # True when the name matches the pattern, which is written in small letters, whatever the case of the
    # name. Names are never compared by culture: -match takes a dotted capital I for i, and -eq skips
    # invisible characters. Sweepr's own names are ASCII, so no other name ever matches.
    param([string]$Name, [string]$Pattern)

    return ($Name -cnotmatch '[^\x00-\x7F]' -and $Name.ToLowerInvariant() -cmatch $Pattern)
}

function Test-SwSetupOwnName {
    # Files that are from Sweepr whatever they hold, because Sweepr may load or build them again later. This
    # decides what is deleted, so it is said in one place.
    param([string]$Name)

    return Test-SwSetupName -Name $Name -Pattern '\A(sweepr-files\.txt|bin/(analyze\.exe|status\.exe|\.sweepr-(analyze|status)-[0-9a-f]{32}\.(download|exe)))\z'
}

function Test-SwSetupListPath {
    # True for a path that a file list may name. A name that was once accepted stays accepted, because
    # later versions must still recognize the files of earlier ones.
    param([string]$Path)

    $rootFiles = [string[]]@('sweepr.ps1', 'install.ps1', 'VERSION', 'LICENSE', 'NOTICE.md', 'README.md', 'README.de.md', 'sw.cmd', 'sweepr.cmd')
    if ([System.Array]::IndexOf($rootFiles, $Path) -ge 0) { return $true }
    if ($Path.Length -gt 120 -or $Path -cnotmatch '\A(bin|lib)(/[A-Za-z0-9_]([A-Za-z0-9._-]*[A-Za-z0-9_-])?)+\z') { return $false }
    # Windows opens a device for these names, with any extension.
    return -not (Test-SwSetupName -Name $Path -Pattern '/(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|/|\z)')
}

function Read-SwSetupFileList {
    # The file list as an ordered table of path and hash, or $null when it is missing, unreadable or
    # wrong in any line.
    param([string]$Path)

    try {
        $attributes = [System.IO.File]::GetAttributes($Path)
        if (($attributes -band ([System.IO.FileAttributes]::Directory -bor [System.IO.FileAttributes]::ReparsePoint)) -ne 0) { return $null }
        if ([System.IO.FileInfo]::new($Path).Length -gt 1MB) { return $null }
        # Every other byte, a byte order mark too, turns into a character that no line may hold.
        $text = [System.Text.Encoding]::ASCII.GetString([System.IO.File]::ReadAllBytes($Path))
        if (-not $text.EndsWith("`n", [System.StringComparison]::Ordinal)) { return $null }
        $lines = $text.Substring(0, $text.Length - 1).Split("`n")
        if ($lines.Count -gt 2000) { return $null }
        $table = [System.Collections.Specialized.OrderedDictionary]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($line in $lines) {
            if ($line -cnotmatch '\A([0-9a-f]{64})  (.+)\z') { return $null }
            $hash = $Matches[1]
            $name = $Matches[2]
            if (-not (Test-SwSetupListPath -Path $name) -or $table.Contains($name)) { return $null }
            $table.Add($name, $hash)
        }
        if (-not $table.Contains('sweepr.ps1')) { return $null }
        return $table
    }
    catch { return $null }
}

function Add-SwSetupContent {
    # Sorts what one folder holds into the result. True when something in it came from Sweepr.
    param([string]$Path, [string]$Prefix, [System.Collections.IDictionary]$FileList, [hashtable]$Result)

    try { $entries = [System.IO.Directory]::GetFileSystemEntries($Path) }
    catch {
        $Result.Complete = $false
        $Result.Unread.Add($Prefix)
        return $false
    }

    $found = $false
    foreach ($entry in $entries) {
        $name = $Prefix + [System.IO.Path]::GetFileName($entry)
        # The work area of an update is not part of the content.
        if ([string]::Equals($name, '.sweepr-update', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        try {
            $attributes = [System.IO.File]::GetAttributes($entry)
            # A link is never entered and never counts as a file of Sweepr.
            if (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                $Result.Foreign.Add($name)
            }
            elseif (($attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
                $mark = $Result.Foreign.Count
                if (Add-SwSetupContent -Path $entry -Prefix ($name + '/') -FileList $FileList -Result $Result) { $found = $true }
                else {
                    # Nothing of Sweepr inside: the folder as a whole is one foreign entry.
                    $Result.Foreign.RemoveRange($mark, $Result.Foreign.Count - $mark)
                    $Result.Foreign.Add($name + '/')
                }
            }
            else {
                $null = $Result.Seen.Add($name)
                if (Test-SwSetupOwnName -Name $name) {
                    $Result.Own.Add($name)
                    $found = $true
                }
                # A list names ASCII only. A table that compares by culture would also take a look-alike for one
                # of its names, such as the Kelvin sign for k.
                elseif ($null -ne $FileList -and $name -cnotmatch '[^\x00-\x7F]' -and $FileList.Contains($name)) {
                    if ((Get-SwSetupHash -Path $entry) -ceq $FileList[$name]) { $Result.Own.Add($name) }
                    else { $Result.Changed.Add($name) }
                    $found = $true
                }
                else { $Result.Foreign.Add($name) }
            }
        }
        catch {
            $Result.Complete = $false
            $Result.Unread.Add($name)
            $Result.Foreign.Add($name)
        }
    }
    return $found
}

function Get-SwSetupContent {
    # What a program folder holds: Own, Changed and Foreign name entries on disk (a foreign folder ends
    # with /), Missing names listed files that are not there. Unread names what could not be read (a folder
    # ends with /), and Complete is $false when there is any. Only reads.
    param([string]$Folder, [System.Collections.IDictionary]$FileList)

    $result = @{
        Own      = [System.Collections.Generic.List[string]]::new()
        Changed  = [System.Collections.Generic.List[string]]::new()
        Foreign  = [System.Collections.Generic.List[string]]::new()
        Unread   = [System.Collections.Generic.List[string]]::new()
        Seen     = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        Complete = $true
    }
    $null = Add-SwSetupContent -Path $Folder -Prefix '' -FileList $FileList -Result $result
    $missing = @()
    if ($null -ne $FileList) { $missing = @($FileList.Keys | Where-Object { -not $result.Seen.Contains($_) }) }
    return [pscustomobject]@{
        Own      = $result.Own.ToArray()
        Changed  = $result.Changed.ToArray()
        Foreign  = $result.Foreign.ToArray()
        Unread   = $result.Unread.ToArray()
        Missing  = [string[]]$missing
        Complete = $result.Complete
    }
}

function Remove-SwSetupEntry {
    # Removes exactly one file, link or empty folder, never recursively. A link goes, its target stays.
    # A missing entry is fine; everything else that goes wrong throws.
    param([string]$Path)

    $ErrorActionPreference = 'Stop'
    # A closing separator would name what a link points to.
    $entry = $Path.TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    # Anything but a full path (C:x, \x, a bare drive) would be completed from the state of the process.
    $full = '\A/'
    if ([System.IO.Path]::DirectorySeparatorChar -eq '\') { $full = '\A([A-Za-z]:[\\/]|[\\/]{2})' }
    if ($entry -cnotmatch $full -or [string]::IsNullOrEmpty([System.IO.Path]::GetDirectoryName($entry))) {
        throw "Not a full path to an entry: $Path"
    }
    try { $attributes = [System.IO.File]::GetAttributes($entry) }
    catch [System.IO.FileNotFoundException] { return }
    catch [System.IO.DirectoryNotFoundException] { return }

    # Write protection is not cleared on a link, because that would reach the target.
    $link = ($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0
    if (-not $link -and ($attributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
        # Only this attribute; Normal stands for "none left" and is ignored beside others.
        [System.IO.File]::SetAttributes($entry, ($attributes -bxor [System.IO.FileAttributes]::ReadOnly) -bor [System.IO.FileAttributes]::Normal)
    }
    if (($attributes -band [System.IO.FileAttributes]::Directory) -ne 0) { [System.IO.Directory]::Delete($entry, $false) }
    else { [System.IO.File]::Delete($entry) }
}

function Test-SwSetupEntry {
    # True when anything stands at the path, a link wherever it points. Errors other than "not there"
    # are thrown, so that nothing counts as missing that could not be looked at.
    param([string]$Path)

    try {
        $null = [System.IO.File]::GetAttributes($Path)
        return $true
    }
    catch [System.IO.FileNotFoundException] { return $false }
    catch [System.IO.DirectoryNotFoundException] { return $false }
}

function Test-SwSetupRealFolder {
    # True for a folder that is not a link.
    param([string]$Path)

    if (-not (Test-SwSetupEntry -Path $Path)) { return $false }
    $kind = [System.IO.File]::GetAttributes($Path) -band ([System.IO.FileAttributes]::Directory -bor [System.IO.FileAttributes]::ReparsePoint)
    return $kind -eq [System.IO.FileAttributes]::Directory
}

function Move-SwSetupEntry {
    # Renames a file, folder or link and creates the missing folders above the destination. A virus
    # scanner or a second window holds files for a moment, so a failed rename is tried again.
    param([string]$Source, [string]$Destination, [double]$Seconds)

    $ErrorActionPreference = 'Stop'
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        # Waiting would not free a destination that is taken.
        if (Test-SwSetupEntry -Path $Destination) { throw "Destination exists: $Destination" }
        try {
            $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Destination))
            if (([System.IO.File]::GetAttributes($Source) -band [System.IO.FileAttributes]::Directory) -ne 0) {
                [System.IO.Directory]::Move($Source, $Destination)
            }
            else { [System.IO.File]::Move($Source, $Destination) }
            return
        }
        catch { if ($watch.Elapsed.TotalSeconds -ge $Seconds) { throw } }
        Start-Sleep -Milliseconds 250
    }
}

function Initialize-SwSetupNative {
    # Declares the Windows call of Move-SwSetupFileOver. An update does this before it changes anything,
    # so that a failure cannot surprise it halfway.
    if ([System.Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT -or ('SweeprSetup.File' -as [type])) { return }
    Add-Type -Namespace SweeprSetup -Name File -MemberDefinition '[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern bool MoveFileExW(string source, string destination, int flags);'
}

function Move-SwSetupFileOver {
    # Puts the file Source in the place of Destination in one step, so that the destination is never
    # missing. File.Replace is not used: after some errors it leaves no destination behind.
    param([string]$Source, [string]$Destination, [double]$Seconds)

    $ErrorActionPreference = 'Stop'
    Initialize-SwSetupNative
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try {
            if (Test-SwSetupEntry -Path $Destination) {
                $attributes = [System.IO.File]::GetAttributes($Destination)
                if (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0 -and ($attributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
                    [System.IO.File]::SetAttributes($Destination, ($attributes -bxor [System.IO.FileAttributes]::ReadOnly) -bor [System.IO.FileAttributes]::Normal)
                }
            }
            if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) {
                # 1 replaces the destination, 8 writes through to the disk; copying is not allowed.
                if (-not [SweeprSetup.File]::MoveFileExW($Source, $Destination, 9)) {
                    $code = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
                    throw [System.ComponentModel.Win32Exception]::new($code)
                }
            }
            else { [System.IO.File]::Move($Source, $Destination, $true) }
            return
        }
        catch { if ($watch.Elapsed.TotalSeconds -ge $Seconds) { throw } }
        Start-Sleep -Milliseconds 250
    }
}

function Get-SwSetupException {
    # The exception of an error, without the wrapping that PowerShell puts around a .NET call.
    param([System.Management.Automation.ErrorRecord]$Problem)

    $exception = $Problem.Exception
    while ($exception -is [System.Management.Automation.MethodInvocationException]) { $exception = $exception.InnerException }
    return $exception
}

function Open-SwSetupLock {
    # The lock of a running setup: a file that is open without sharing and goes away when it is closed or
    # its process ends. $null while another run holds it.
    param([string]$Root)

    $ErrorActionPreference = 'Stop'
    $folder = [System.IO.Path]::Combine($Root, '.sweepr-update')
    $file = [System.IO.Path]::Combine($folder, 'lock')
    # The error of a file that is held: the sharing violation of Windows, EWOULDBLOCK elsewhere.
    $held = 11
    if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) { $held = -2147024864 }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try {
            $null = [System.IO.Directory]::CreateDirectory($folder)
            # Opening would follow a link, and DeleteOnClose would then delete what it points to. The
            # link stays: it is not from Sweepr.
            $other = 0
            try { $other = [System.IO.File]::GetAttributes($file) -band ([System.IO.FileAttributes]::Directory -bor [System.IO.FileAttributes]::ReparsePoint) }
            catch [System.IO.FileNotFoundException] { $null = $_ }
            if ($other -ne 0) { throw [System.UnauthorizedAccessException]::new("$file is a link or a folder where Sweepr needs its lock file. Remove it yourself") }
            return [System.IO.FileStream]::new($file, [System.IO.FileMode]::OpenOrCreate,
                [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None, 4096, [System.IO.FileOptions]::DeleteOnClose)
        }
        catch {
            $problem = Get-SwSetupException -Problem $_
            if ($problem -is [System.IO.IOException] -and $problem.HResult -eq $held) { return $null }
            # A run that is just closing its lock and clearing away causes these two for a moment.
            $passing = $problem -is [System.UnauthorizedAccessException] -or $problem -is [System.IO.DirectoryNotFoundException]
            if (-not $passing -or $watch.Elapsed.TotalSeconds -ge 1) { throw }
        }
        Start-Sleep -Milliseconds 100
    }
}

function Close-SwSetupLock {
    # Releases the lock, then takes away the work folder and, when asked, the program folder, each only if
    # it is empty. Nobody removes the lock file itself: Windows cannot delete an open file.
    param([System.IO.FileStream]$Lock, [string]$Root, [bool]$RemoveRoot)

    if ($Lock) { $Lock.Dispose() }
    $folders = @([System.IO.Path]::Combine($Root, '.sweepr-update'))
    if ($RemoveRoot) { $folders += $Root }
    foreach ($folder in $folders) {
        try { Remove-SwSetupEntry -Path $folder } catch { $null = $_ }
    }
}

function Remove-SwSetupTree {
    # Removes what is disposable in the work folder, entry by entry. A link goes itself and is not
    # entered. What cannot be removed stays; the caller looks whether that matters.
    param([string]$Path)

    try {
        if (Test-SwSetupRealFolder -Path $Path) {
            foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($Path)) { Remove-SwSetupTree -Path $entry }
        }
        Remove-SwSetupEntry -Path $Path
    }
    catch { $null = $_ }
}

function Clear-SwSetupWork {
    # What no way back needs while there is no journal.
    param([string]$Root)

    foreach ($name in 'new', 'copy', 'swap.tmp', 'recover.ps1') {
        Remove-SwSetupTree -Path ([System.IO.Path]::Combine($Root, '.sweepr-update', $name))
    }
}

function Remove-SwSetupEmptyFolder {
    # Removes the folders below Path, and Path, that hold nothing any more. Files stay.
    param([string]$Path)

    try {
        if (-not (Test-SwSetupRealFolder -Path $Path)) { return }
        foreach ($entry in [System.IO.Directory]::GetDirectories($Path)) { Remove-SwSetupEmptyFolder -Path $entry }
        if ([System.IO.Directory]::GetFileSystemEntries($Path).Count -eq 0) { Remove-SwSetupEntry -Path $Path }
    }
    catch { $null = $_ }
}

function Get-SwSetupKeptPath {
    # Where an entry goes in a kept folder of the program folder. Kept holds the folder of this run and the
    # paths of what went there; an earlier file there is never in the way.
    param([string]$Root, [string]$Relative, [hashtable]$Kept)

    $part = $Relative.Replace('/', [string][System.IO.Path]::DirectorySeparatorChar)
    $free = $false
    if ($Kept.Folder) {
        $place = [System.IO.Path]::Combine($Kept.Folder, $part)
        $free = -not (Test-SwSetupEntry -Path $place)
        # A file that was kept on the way would stop the move, and a link would lead it elsewhere.
        for ($above = [System.IO.Path]::GetDirectoryName($place); $free -and $above.Length -ge $Kept.Folder.Length; $above = [System.IO.Path]::GetDirectoryName($above)) {
            $free = -not (Test-SwSetupEntry -Path $above) -or (Test-SwSetupRealFolder -Path $above)
        }
    }
    if (-not $free) {
        $name = 'kept-' + [System.DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss', [System.Globalization.CultureInfo]::InvariantCulture)
        $Kept.Folder = [System.IO.Path]::Combine($Root, $name)
        for ($number = 2; Test-SwSetupEntry -Path $Kept.Folder; $number++) { $Kept.Folder = [System.IO.Path]::Combine($Root, "$name-$number") }
    }
    return [System.IO.Path]::Combine($Kept.Folder, $part)
}

function Move-SwSetupToKept {
    # Moves what Sweepr cannot prove to be its own into a kept folder.
    param([string]$Root, [string]$Source, [string]$Relative, [hashtable]$Kept, [double]$Seconds)

    $target = Get-SwSetupKeptPath -Root $Root -Relative $Relative -Kept $Kept
    # The topmost folder that this move creates.
    $fresh = $null
    for ($above = [System.IO.Path]::GetDirectoryName($target); $above.Length -ge $Kept.Folder.Length -and -not (Test-SwSetupEntry -Path $above); $above = [System.IO.Path]::GetDirectoryName($above)) {
        $fresh = $above
    }
    try { Move-SwSetupEntry -Source $Source -Destination $target -Seconds $Seconds }
    catch {
        # Empty kept folders would pile up with every start.
        if ($fresh) { Remove-SwSetupEmptyFolder -Path $fresh }
        throw
    }
    $Kept.Files.Add($target)
}

function Copy-SwSetupToKept {
    # Keeps a copy of a file that is about to be replaced. It is written under another name and renamed
    # when it is complete, so that a copy that was cut off never passes for the file.
    param([string]$Root, [string]$Source, [string]$Relative, [hashtable]$Kept, [double]$Seconds)

    $bytes = [System.IO.File]::ReadAllBytes($Source)
    $target = Get-SwSetupKeptPath -Root $Root -Relative $Relative -Kept $Kept
    $part = "$target.part"
    $fresh = -not (Test-SwSetupEntry -Path $Kept.Folder)
    $written = $false
    try {
        $null = [System.IO.Directory]::CreateDirectory($Kept.Folder)
        $stream = [System.IO.FileStream]::new($part, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write)
        $written = $true
        try {
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush($true)
        }
        finally { $stream.Dispose() }
        Move-SwSetupEntry -Source $part -Destination $target -Seconds $Seconds
    }
    catch {
        # A full disk must not leave another folder with half a file at every start.
        if ($written) { try { Remove-SwSetupEntry -Path $part } catch { $null = $_ } }
        if ($fresh) { Remove-SwSetupEmptyFolder -Path $Kept.Folder }
        throw
    }
    $Kept.Files.Add($target)
}

function Restore-SwSetupEntry {
    # Puts an entry that is not from Sweepr back to where it was below the program folder. A folder that is
    # there already takes the entries one by one; anything else in the way, and a link anywhere on the way,
    # sends the entry to the kept ones. The whole tidying waits at most Total seconds, counted by Watch.
    param([string]$Root, [string]$Source, [string]$Relative, [hashtable]$Kept, [System.Diagnostics.Stopwatch]$Watch, [double]$Total)

    $target = [System.IO.Path]::Combine($Root, $Relative.Replace('/', [string][System.IO.Path]::DirectorySeparatorChar))
    $direct = Test-SwSetupUnlinked -Path ([System.IO.Path]::GetDirectoryName($target))
    if ($direct -and -not (Test-SwSetupEntry -Path $target)) {
        Move-SwSetupEntry -Source $Source -Destination $target -Seconds (Get-SwSetupStepSeconds -Watch $Watch -Total $Total)
    }
    elseif ($direct -and (Test-SwSetupRealFolder -Path $Source) -and (Test-SwSetupRealFolder -Path $target)) {
        foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($Source)) {
            # What stays makes the removal of the folder below fail.
            try { Restore-SwSetupEntry -Root $Root -Source $entry -Relative ($Relative + '/' + [System.IO.Path]::GetFileName($entry)) -Kept $Kept -Watch $Watch -Total $Total }
            catch { $null = $_ }
        }
        Remove-SwSetupEntry -Path $Source
    }
    else { Move-SwSetupToKept -Root $Root -Source $Source -Relative $Relative -Kept $Kept -Seconds (Get-SwSetupStepSeconds -Watch $Watch -Total $Total) }
}

function Get-SwSetupLeaf {
    # Every file and link below a folder, as paths below it. Links are not entered.
    param([string]$Path, [string]$Prefix)

    foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($Path)) {
        $name = $Prefix + [System.IO.Path]::GetFileName($entry)
        if (Test-SwSetupRealFolder -Path $entry) { Get-SwSetupLeaf -Path $entry -Prefix ($name + '/') }
        else { $name }
    }
}

function Read-SwSetupJournal {
    # The journal of an update. Its name says which way the update goes; anything unexpected in it, or a
    # second journal beside it, makes it invalid, and nothing is done with an invalid one. One that cannot be
    # read now is not invalid: State follows its name and Problem says why.
    param([string]$Root)

    $journal = [pscustomobject]@{ State = 'None'; From = $null; To = $null; NewRoot = $false; Units = @(); Problem = $null }
    $work = [System.IO.Path]::Combine($Root, '.sweepr-update')
    $found = @(foreach ($state in 'Swap', 'Undo', 'Cleanup') {
            if (Test-SwSetupEntry -Path ([System.IO.Path]::Combine($work, $state.ToLowerInvariant() + '.txt'))) { $state }
        })
    if ($found.Count -eq 0) { return $journal }
    $journal.State = 'Invalid'
    if ($found.Count -gt 1) { return $journal }
    $file = [System.IO.Path]::Combine($work, $found[0].ToLowerInvariant() + '.txt')
    try { $text = [System.Text.Encoding]::ASCII.GetString([System.IO.File]::ReadAllBytes($file)) }
    catch {
        $journal.State = $found[0]
        $journal.Problem = Get-SwSetupReason -Problem $_
        return $journal
    }

    $version = '[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}(?:-[0-9A-Za-z.-]+)?'
    $form = "\Asweepr-swap 1\nfrom (?<from>-|unknown|$version)\nto (?<to>$version)\nroot (?<root>new|existing)\n" +
        '(?<units>(?:(?:replace|add|drop|over) [A-Za-z0-9.-]+\n)*(?:commit|first) sweepr\.ps1\n)\z'
    if ($text -cmatch $form) {
        $head = $Matches
        $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $units = @()
        foreach ($line in $head.units.TrimEnd("`n").Split("`n")) {
            $verb, $name = $line.Split(' ')
            # Only what an update exchanges in the program folder, each once.
            $known = [System.Array]::IndexOf([string[]]@('bin', 'lib', 'sweepr-files.txt'), $name) -ge 0 -or (Test-SwSetupListPath -Path $name)
            if (-not $known -or -not $names.Add($name)) { return $journal }
            $units += [pscustomobject]@{ Verb = $verb; Name = $name }
        }
        $journal.State = $found[0]
        $journal.From = $head.from
        $journal.To = $head.to
        $journal.NewRoot = [string]::Equals($head.root, 'new', [System.StringComparison]::Ordinal)
        $journal.Units = $units
    }
    return $journal
}

function Get-SwSetupRest {
    # The first path that is in the way of a new update, or $null. A journal, and anything in old\ or
    # back\, belongs to an update that has not ended.
    param([string]$Root)

    $work = [System.IO.Path]::Combine($Root, '.sweepr-update')
    foreach ($name in 'swap.txt', 'undo.txt', 'cleanup.txt') {
        $path = [System.IO.Path]::Combine($work, $name)
        if (Test-SwSetupEntry -Path $path) { return $path }
    }
    foreach ($name in 'old', 'back') {
        $path = [System.IO.Path]::Combine($work, $name)
        if (Test-SwSetupRealFolder -Path $path) {
            foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($path)) { return $entry }
        }
        elseif (Test-SwSetupEntry -Path $path) { return $path }
    }
    return $null
}

function Test-SwSetupInstalled {
    # True when every file of the list in the program folder is there with its content.
    param([string]$Root)

    $list = Read-SwSetupFileList -Path ([System.IO.Path]::Combine($Root, 'sweepr-files.txt'))
    if ($null -eq $list) { return $false }
    foreach ($name in $list.Keys) {
        try { $hash = Get-SwSetupHash -Path ([System.IO.Path]::Combine($Root, $name)) }
        catch { return $false }
        if ($hash -cne $list[$name]) { return $false }
    }
    return $true
}

function Get-SwSetupReason {
    # The text of an error, for the middle of a message.
    param([System.Management.Automation.ErrorRecord]$Problem)

    return ((Get-SwSetupException -Problem $Problem).Message -replace '\p{Cc}', ' ').TrimEnd([char[]]'. ')
}

function Get-SwSetupStuckMessage {
    param([string]$Root, [string]$Reason)

    $shown = $Root -replace '\p{Cc}', ' '
    return "The update failed and could not be undone yet: $Reason. Close other programs that use $shown and run sw again."
}

function Get-SwSetupBrokenMessage {
    param([string]$Root, [string]$Reason)

    $shown = $Root -replace '\p{Cc}', ' '
    return "Sweepr cannot repair an interrupted update in ${shown}: $Reason. Rename this folder, install again, " +
    'then copy your own files back. Look for them in .sweepr-update\old and kept-* too.'
}

function Get-SwSetupStepSeconds {
    # How long the next step may wait: one step, and no longer than the whole run, by default a way back,
    # has left.
    param([System.Diagnostics.Stopwatch]$Watch, [double]$Total = $script:SwSetupUndoSeconds)

    return [System.Math]::Max(0.0, [System.Math]::Min([double]$script:SwSetupRetrySeconds, $Total - $Watch.Elapsed.TotalSeconds))
}

function Get-SwSetupUndoProblem {
    # Why the way back cannot start, or $null. Before its first step every part of the previous version must
    # still be there; afterwards there is no other direction left.
    param([string]$Root, [psobject]$Journal)

    if ($journal.Problem) { throw $journal.Problem }
    if ($journal.State -eq 'Undo') { return $null }
    if ($journal.State -ne 'Swap') { return Get-SwSetupBrokenMessage -Root $Root -Reason 'its journal is not valid' }
    $work = [System.IO.Path]::Combine($Root, '.sweepr-update')
    foreach ($unit in $journal.Units) {
        $second = $null
        if ($unit.Verb -ceq 'replace') { $second = 'old' }
        elseif ($unit.Verb -ceq 'over' -or $unit.Verb -ceq 'commit') { $second = 'copy' }
        if ($second -and -not (Test-SwSetupEntry -Path ([System.IO.Path]::Combine($work, 'new', $unit.Name))) -and
            -not (Test-SwSetupEntry -Path ([System.IO.Path]::Combine($work, $second, $unit.Name)))) {
            return Get-SwSetupBrokenMessage -Root $Root -Reason "the previous $($unit.Name) is missing"
        }
    }
    return $null
}

function Test-SwSetupListHeld {
    # True for a file list that is there and cannot be read now, which is not the same as a wrong one. A
    # link is no list and is not opened.
    param([string]$Path)

    if (-not [System.IO.File]::Exists($Path) -or
        ([System.IO.File]::GetAttributes($Path) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
    try { [System.IO.File]::OpenRead($Path).Dispose() } catch { return $true }
    return $false
}

function Read-SwSetupNewList {
    # The file list of the version an update puts in place, wherever the way back has got to.
    param([string]$Work)

    $file = [System.IO.Path]::Combine($Work, 'back', 'sweepr-files.txt')
    if (-not (Test-SwSetupEntry -Path $file)) { $file = [System.IO.Path]::Combine($Work, 'new', 'sweepr-files.txt') }
    # Thrown, so that nothing is judged without a list that may be fine.
    if (Test-SwSetupListHeld -Path $file) { throw "$file cannot be read" }
    return Read-SwSetupFileList -Path $file
}

function Undo-SwSetupSwap {
    # The way back: renames and deletions, so it needs no free space, and every step may be interrupted
    # and repeated. It writes only to keep a copy of a router or launcher that was edited by hand, and
    # stops when that fails. The caller holds the lock.
    param([string]$Root)

    $ErrorActionPreference = 'Stop'
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $kept = @{ Folder = $null; Files = [System.Collections.Generic.List[string]]::new() }
    # Refused: the way back cannot start at all, as opposed to a step that failed.
    $result = [pscustomobject]@{ Success = $false; Message = $null; RouterReplaced = $false; Kept = [string[]]@(); Refused = $false }
    try {
        $work = [System.IO.Path]::Combine($Root, '.sweepr-update')
        $new = [System.IO.Path]::Combine($work, 'new')
        $old = [System.IO.Path]::Combine($work, 'old')
        $back = [System.IO.Path]::Combine($work, 'back')
        $copy = [System.IO.Path]::Combine($work, 'copy')
        $journal = Read-SwSetupJournal -Root $Root
        $result.Message = Get-SwSetupUndoProblem -Root $Root -Journal $journal
        if ($result.Message) {
            $result.Refused = $true
            return $result
        }

        # Read before the first step: is the router of the new version in place?
        $last = $journal.Units[-1]
        if (-not (Test-SwSetupEntry -Path ([System.IO.Path]::Combine($new, $last.Name)))) {
            $proof = [System.IO.Path]::Combine($copy, $last.Name)
            if ($last.Verb -ceq 'first') { $proof = [System.IO.Path]::Combine($Root, $last.Name) }
            $result.RouterReplaced = Test-SwSetupEntry -Path $proof
        }
        if ($journal.State -eq 'Swap') {
            Move-SwSetupEntry -Source ([System.IO.Path]::Combine($work, 'swap.txt')) -Destination ([System.IO.Path]::Combine($work, 'undo.txt')) -Seconds (Get-SwSetupStepSeconds -Watch $watch)
        }

        # First the renamed units from the end, then the launchers, the router last.
        $renamed = @($journal.Units | Where-Object { $_.Verb -ceq 'replace' -or $_.Verb -ceq 'add' -or $_.Verb -ceq 'drop' })
        [System.Array]::Reverse($renamed)
        $replaced = @($journal.Units | Where-Object { $_.Verb -ceq 'over' -or $_.Verb -ceq 'commit' -or $_.Verb -ceq 'first' })
        foreach ($unit in $renamed + $replaced) {
            $target = [System.IO.Path]::Combine($Root, $unit.Name)
            $staged = [System.IO.Path]::Combine($new, $unit.Name)
            $aside = [System.IO.Path]::Combine($old, $unit.Name)
            $taken = [System.IO.Path]::Combine($back, $unit.Name)
            if ($unit.Verb -ceq 'replace' -or $unit.Verb -ceq 'drop') {
                if (-not (Test-SwSetupEntry -Path $aside)) { continue }
                if (Test-SwSetupEntry -Path $target) {
                    if (Test-SwSetupEntry -Path $taken) {
                        Move-SwSetupToKept -Root $Root -Source $target -Relative $unit.Name -Kept $kept -Seconds (Get-SwSetupStepSeconds -Watch $watch)
                    }
                    else { Move-SwSetupEntry -Source $target -Destination $taken -Seconds (Get-SwSetupStepSeconds -Watch $watch) }
                }
                Move-SwSetupEntry -Source $aside -Destination $target -Seconds (Get-SwSetupStepSeconds -Watch $watch)
            }
            elseif ($unit.Verb -ceq 'add' -or $unit.Verb -ceq 'first') {
                if (-not (Test-SwSetupEntry -Path $staged) -and -not (Test-SwSetupEntry -Path $taken) -and (Test-SwSetupEntry -Path $target)) {
                    Move-SwSetupEntry -Source $target -Destination $taken -Seconds (Get-SwSetupStepSeconds -Watch $watch)
                }
            }
            else {
                $previous = [System.IO.Path]::Combine($copy, $unit.Name)
                if (-not (Test-SwSetupEntry -Path $staged) -and (Test-SwSetupEntry -Path $previous)) {
                    if (Test-SwSetupEntry -Path $target) {
                        # Anything but the file of the new version was edited by hand and would be lost.
                        $list = Read-SwSetupNewList -Work $work
                        if ($null -eq $list -or -not $list.Contains($unit.Name) -or (Get-SwSetupHash -Path $target) -cne $list[$unit.Name]) {
                            Copy-SwSetupToKept -Root $Root -Source $target -Relative $unit.Name -Kept $kept -Seconds (Get-SwSetupStepSeconds -Watch $watch)
                        }
                    }
                    Move-SwSetupFileOver -Source $previous -Destination $target -Seconds (Get-SwSetupStepSeconds -Watch $watch)
                }
            }
        }

        # Of what came out of the program folder, only unchanged files of the new version and files that are
        # from Sweepr by their name are deleted, and never a link.
        if (Test-SwSetupRealFolder -Path $back) {
            $list = $null
            $unread = $false
            try { $list = Read-SwSetupNewList -Work $work }
            catch { $unread = $true }
            # The list goes last, although it is one of those names: an interrupted run needs it again.
            $names = @(Get-SwSetupLeaf -Path $back -Prefix '' | Sort-Object { [string]::Equals($_, 'sweepr-files.txt', [System.StringComparison]::OrdinalIgnoreCase) })
            foreach ($name in $names) {
                $entry = [System.IO.Path]::Combine($back, $name)
                $own = $false
                if (([System.IO.File]::GetAttributes($entry) -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
                    $own = Test-SwSetupOwnName -Name $name
                    if (-not $own -and $null -ne $list -and $list.Contains($name)) { $own = (Get-SwSetupHash -Path $entry) -ceq $list[$name] }
                }
                # While the list cannot be read, it stays, and so does all that only it can judge.
                if ($unread -and (-not $own -or [string]::Equals($name, 'sweepr-files.txt', [System.StringComparison]::OrdinalIgnoreCase))) { continue }
                if ($own) { Remove-SwSetupEntry -Path $entry }
                else { Move-SwSetupToKept -Root $Root -Source $entry -Relative $name -Kept $kept -Seconds (Get-SwSetupStepSeconds -Watch $watch) }
            }
        }

        # Folders must be gone before the journal: anything left in back\ would stand in the way of the
        # next update.
        Remove-SwSetupEmptyFolder -Path $old
        Remove-SwSetupEmptyFolder -Path $back
        if ((Test-SwSetupRealFolder -Path $back) -and [System.IO.Directory]::GetFileSystemEntries($back).Count -gt 0) {
            throw "$back cannot be removed"
        }
        Remove-SwSetupEntry -Path ([System.IO.Path]::Combine($work, 'undo.txt'))
        Clear-SwSetupWork -Root $Root
        $result.Success = $true
    }
    catch { $result.Message = Get-SwSetupStuckMessage -Root $Root -Reason (Get-SwSetupReason -Problem $_) }
    finally { $result.Kept = [string[]]$kept.Files.ToArray() }
    return $result
}

function Complete-SwSetupSwap {
    # Tidies up after an update: unchanged files of the previous version are deleted, changed ones are kept
    # and everything else goes back. An entry that cannot be moved does not stop the rest. The caller holds
    # the lock. Does nothing unless the journal says that the update is complete. With NoWait every entry is
    # tried once.
    param([string]$Root, [switch]$NoWait)

    $ErrorActionPreference = 'Stop'
    $kept = @{ Folder = $null; Files = [System.Collections.Generic.List[string]]::new() }
    $result = [pscustomobject]@{ Finished = $false; Kept = [string[]]@(); Blocked = $null }
    if ((Read-SwSetupJournal -Root $Root).State -ne 'Cleanup') { return $result }

    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $total = $script:SwSetupRetrySeconds
    if ($NoWait) { $total = 0 }
    $separator = [string][System.IO.Path]::DirectorySeparatorChar
    $work = [System.IO.Path]::Combine($Root, '.sweepr-update')
    $old = [System.IO.Path]::Combine($work, 'old')
    $listFile = [System.IO.Path]::Combine($old, 'sweepr-files.txt')
    # A list that cannot be read now is not a wrong one: without it nothing can be judged yet.
    if (Test-SwSetupListHeld -Path $listFile) {
        $result.Blocked = $listFile
        return $result
    }
    $list = Read-SwSetupFileList -Path $listFile
    foreach ($folder in $old, [System.IO.Path]::Combine($work, 'copy')) {
        if (-not (Test-SwSetupRealFolder -Path $folder)) { continue }
        # Without a valid list nothing is known to be from Sweepr, so nothing is deleted.
        $own = @()
        $changed = @([System.IO.Directory]::GetFileSystemEntries($folder) | ForEach-Object { [System.IO.Path]::GetFileName($_) })
        $other = @()
        if ($null -ne $list) {
            $content = Get-SwSetupContent -Folder $folder -FileList $list
            # The list stays until everything it judges is gone.
            $own = @($content.Own | Where-Object { -not [string]::Equals($_, 'sweepr-files.txt', [System.StringComparison]::OrdinalIgnoreCase) })
            $changed = @($content.Changed)
            # What could not be read is not known to be foreign, nor is a folder that holds it. It stays.
            $other = @($content.Foreign | ForEach-Object { $_.TrimEnd([char]'/') } | Where-Object {
                    $above = $_ + '/'
                    @($content.Unread | Where-Object { ($_ + '/').StartsWith($above, [System.StringComparison]::Ordinal) }).Count -eq 0
                })
        }
        foreach ($name in $own) {
            $entry = $folder + $separator + $name.Replace('/', $separator)
            try { Remove-SwSetupEntry -Path $entry }
            catch { if (-not $result.Blocked) { $result.Blocked = $entry } }
        }
        foreach ($name in $changed) {
            $entry = $folder + $separator + $name.Replace('/', $separator)
            try { Move-SwSetupToKept -Root $Root -Source $entry -Relative $name -Kept $kept -Seconds (Get-SwSetupStepSeconds -Watch $watch -Total $total) }
            catch { if (-not $result.Blocked) { $result.Blocked = $entry } }
        }
        foreach ($name in $other) {
            $entry = $folder + $separator + $name.Replace('/', $separator)
            try { Restore-SwSetupEntry -Root $Root -Source $entry -Relative $name -Kept $kept -Watch $watch -Total $total }
            catch { if (-not $result.Blocked) { $result.Blocked = $entry } }
        }
        Remove-SwSetupEmptyFolder -Path $folder
    }
    $result.Kept = [string[]]$kept.Files.ToArray()

    # What is still there, apart from the list, is looked at again by the next run.
    foreach ($folder in $old, [System.IO.Path]::Combine($work, 'copy')) {
        if ($result.Blocked -or -not (Test-SwSetupEntry -Path $folder)) { continue }
        foreach ($entry in [System.IO.Directory]::GetFileSystemEntries($folder)) {
            if (-not [string]::Equals($entry, $listFile, [System.StringComparison]::OrdinalIgnoreCase)) { $result.Blocked = $entry }
        }
    }
    if ($result.Blocked) { return $result }
    foreach ($file in $listFile, [System.IO.Path]::Combine($work, 'cleanup.txt')) {
        try { Remove-SwSetupEntry -Path $file }
        catch {
            $result.Blocked = $file
            return $result
        }
    }
    Clear-SwSetupWork -Root $Root
    Remove-SwSetupEmptyFolder -Path $old
    $result.Finished = $true
    return $result
}

function Repair-SwSetup {
    # Brings an interrupted update to an end, forward or back. Takes the lock itself, never throws and
    # writes nothing. It does not ask for the kind of session: it only takes files of the program folder to
    # an earlier or complete state, and refusing would leave no way out. Continues is for a caller that
    # goes on after a way back, even when the router was replaced: it is told which version is active.
    # With NoWait the tidying after a complete update waits for nothing.
    param([string]$Root, [switch]$Continues, [switch]$NoWait)

    $ErrorActionPreference = 'Stop'
    $result = [pscustomobject]@{ State = 'Idle'; Message = $null; RouterReplaced = $false; Kept = [string[]]@() }
    $journal = $null
    $lock = $null
    $removeRoot = $false
    try {
        if ((Read-SwSetupJournal -Root $Root).State -eq 'None') { return $result }
        $work = [System.IO.Path]::Combine($Root, '.sweepr-update')
        $problem = $null
        # Looked at before the lock as well, so that nothing is created through a link.
        $linked = -not (Test-SwSetupUnlinked -Path $work)
        if (-not $linked) {
            try { $lock = Open-SwSetupLock -Root $Root }
            catch { $problem = Get-SwSetupReason -Problem $_ }
            $linked = -not (Test-SwSetupUnlinked -Path $work)
        }
        # Whatever was read before the lock may be out of date.
        $journal = Read-SwSetupJournal -Root $Root
        if ($journal.State -eq 'None') { return $result }
        if (-not $linked -and $null -eq $lock) {
            if ($journal.State -eq 'Cleanup') { $result.State = 'Pending' }
            elseif ($problem) {
                $result.State = 'Stuck'
                $result.Message = Get-SwSetupStuckMessage -Root $Root -Reason $problem
            }
            else {
                $result.State = 'Busy'
                $result.Message = $script:SwSetupBusyMessage
            }
            return $result
        }
        $reason = $null
        if ($linked) { $reason = 'the folder is reached through a link' }
        elseif ($journal.State -eq 'Invalid') { $reason = 'its journal is not valid' }
        else {
            # What these four hold is moved and deleted, so none of them may lead elsewhere.
            foreach ($name in 'new', 'old', 'back', 'copy') {
                $path = [System.IO.Path]::Combine($work, $name)
                if ((Test-SwSetupEntry -Path $path) -and -not (Test-SwSetupRealFolder -Path $path)) { $reason = ".sweepr-update\$name is not a folder of its own" }
            }
        }
        if ($reason) {
            $result.State = 'Blocked'
            $result.Message = Get-SwSetupBrokenMessage -Root $Root -Reason $reason
            return $result
        }
        if ($journal.Problem) {
            $result.State = 'Pending'
            if ($journal.State -ne 'Cleanup') {
                $result.State = 'Stuck'
                $result.Message = Get-SwSetupStuckMessage -Root $Root -Reason $journal.Problem
            }
            return $result
        }

        # A swap that had already replaced the router and passes the check only lacks its last step.
        $state = $journal.State
        if ($state -eq 'Swap' -and -not (Test-SwSetupEntry -Path ([System.IO.Path]::Combine($work, 'new', $journal.Units[-1].Name))) -and (Test-SwSetupInstalled -Root $Root)) {
            Move-SwSetupEntry -Source ([System.IO.Path]::Combine($work, 'swap.txt')) -Destination ([System.IO.Path]::Combine($work, 'cleanup.txt')) -Seconds $script:SwSetupRetrySeconds
            $state = 'Cleanup'
            $journal.State = $state
        }
        if ($state -eq 'Cleanup') {
            $done = Complete-SwSetupSwap -Root $Root -NoWait:$NoWait
            $result.Kept = $done.Kept
            $result.State = 'Pending'
            if ($done.Finished) { $result.State = 'Finished' }
            return $result
        }

        $undone = Undo-SwSetupSwap -Root $Root
        $result.Kept = $undone.Kept
        $result.RouterReplaced = $undone.RouterReplaced
        $result.Message = $undone.Message
        $result.State = 'Stuck'
        if ($undone.Refused) { $result.State = 'Blocked' }
        if ($undone.Success) {
            $result.State = 'Undone'
            $removeRoot = $journal.NewRoot
            # The running router is the one of the new version, so the command has to start again.
            if ($undone.RouterReplaced -and -not $Continues) { $result.Message = 'An interrupted update was undone. Run the command again.' }
            elseif (-not [string]::Equals($journal.From, '-', [System.StringComparison]::Ordinal)) {
                $result.Message = "An interrupted update was undone. Sweepr $($journal.From) is active."
            }
        }
    }
    catch {
        $result.State = 'Stuck'
        $result.Message = Get-SwSetupStuckMessage -Root $Root -Reason (Get-SwSetupReason -Problem $_)
        if ($journal -and $journal.State -eq 'Cleanup') {
            $result.State = 'Pending'
            $result.Message = $null
        }
    }
    finally { if ($lock) { Close-SwSetupLock -Lock $lock -Root $Root -RemoveRoot $removeRoot } }
    return $result
}

function Invoke-SwSetupRecovery {
    # Repairs, says what happened and returns the exit code: 1 when the command that was asked for must
    # not run now.
    param([string]$Root, [switch]$NoWait)

    $result = Repair-SwSetup -Root $Root -NoWait:$NoWait
    $lines = @()
    if ($result.Message) { $lines += $result.Message }
    foreach ($path in $result.Kept) {
        # The kept folder is the first one below the program folder.
        $cut = $path.IndexOf([char][System.IO.Path]::DirectorySeparatorChar, $Root.TrimEnd([char[]]@('\', '/')).Length + 1)
        $lines += 'Kept in ' + $path.Substring(0, $cut) + ': ' + $path.Substring($cut + 1)
    }
    foreach ($line in $lines) {
        $text = $line -replace '\p{Cc}', ' '
        # Standard output stays free for what the command writes, such as JSON.
        if ([System.Console]::IsOutputRedirected) { [System.Console]::Error.WriteLine($text) }
        else { Write-Host $text }
    }
    if ($result.State -eq 'Busy' -or $result.State -eq 'Stuck' -or $result.State -eq 'Blocked' -or
        ($result.State -eq 'Undone' -and $result.RouterReplaced)) { return 1 }
    return 0
}

if (-not [string]::Equals($MyInvocation.InvocationName, '.', [System.StringComparison]::Ordinal)) {
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    # The router starts the file before every command: what is held is tried again at the next start.
    exit (Invoke-SwSetupRecovery -Root $SetupRoot -NoWait)
}
