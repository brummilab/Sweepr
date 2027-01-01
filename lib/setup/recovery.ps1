# Sweepr - setup: links, hashes, the file list, which files of a program folder came from Sweepr, and
# the one function that removes an entry
#
# Loads no other file and must stay able to run on its own. Loading writes nothing and only defines
# functions and the script variables below, which are read at every use.

# Longest wait for a file that another program holds: for one step, and for a whole way back.
$script:SwSetupRetrySeconds = 5
$script:SwSetupUndoSeconds = 30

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

    $ownName = '\A(sweepr-files\.txt|bin/(analyze\.exe|status\.exe|\.sweepr-(analyze|status)-[0-9a-f]{32}\.(download|exe)))\z'
    try { $entries = [System.IO.Directory]::GetFileSystemEntries($Path) }
    catch {
        $Result.Complete = $false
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
                if (Test-SwSetupName -Name $name -Pattern $ownName) {
                    $Result.Own.Add($name)
                    $found = $true
                }
                elseif ($null -ne $FileList -and $FileList.Contains($name)) {
                    if ((Get-SwSetupHash -Path $entry) -ceq $FileList[$name]) { $Result.Own.Add($name) }
                    else { $Result.Changed.Add($name) }
                    $found = $true
                }
                else { $Result.Foreign.Add($name) }
            }
        }
        catch {
            $Result.Complete = $false
            $Result.Foreign.Add($name)
        }
    }
    return $found
}

function Get-SwSetupContent {
    # What a program folder holds: Own, Changed and Foreign name entries on disk (a foreign folder ends
    # with /), Missing names listed files that are not there. Complete is $false when something could not
    # be read. Only reads.
    param([string]$Folder, [System.Collections.IDictionary]$FileList)

    $result = @{
        Own      = [System.Collections.Generic.List[string]]::new()
        Changed  = [System.Collections.Generic.List[string]]::new()
        Foreign  = [System.Collections.Generic.List[string]]::new()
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
