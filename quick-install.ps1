# Sweepr - one-line installer
#
#   irm https://raw.githubusercontent.com/brummilab/Sweepr/main/quick-install.ps1 | iex
#   & ([scriptblock]::Create((irm <same address>))) -InstallDir D:\Tools\sweepr
#
# Fetches the latest release from GitHub, checks it and starts the install.ps1 in it, which installs,
# updates or repairs. The result is in $LASTEXITCODE.
#
# This text often runs in the window of the user, where it must not leave anything behind. Therefore it
# all runs in the scope of a throwaway module: a script block of its own would not be enough, because
# $script: variables would still be those of the session. There is no param block at the top either,
# which would empty a variable of the user with the same name.

$global:LASTEXITCODE = 1
try {
& (New-Module -ScriptBlock { }) {
[CmdletBinding(PositionalBinding = $false)]
param([string]$InstallDir)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The functions between the marks are those of lib/setup/release.ps1: this file has to work alone.
# <release-functions>

# Longest time for one download, in seconds.
$script:SwReleaseSeconds = 600

function Write-SwReleaseDebug {
    param([string]$Message)

    if (Test-Path -LiteralPath 'function:Write-SwDebug') { Write-SwDebug $Message }
}

function Format-SwReleaseReason {
    # A reason as part of a message: one line, without the closing dot.
    param([string]$Text)

    return ($Text -replace '\p{Cc}', ' ').TrimEnd('.', ' ')
}

function Format-SwReleaseUnusable {
    # The message for a file, folder or program that cannot be used.
    param([string]$Path, [string]$Reason)

    return ('Cannot use {0}: {1}. Nothing was changed.' -f ($Path -replace '\p{Cc}', ' '), (Format-SwReleaseReason $Reason))
}

function Test-SwReleaseWindows {
    return ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
}

function Get-SwReleaseToken {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
        return [pscustomobject]@{
            IsAdministrator = [bool]$principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
            Sid             = [string]$identity.User.Value
        }
    }
    finally { $identity.Dispose() }
}

function Read-SwReleaseRegistry {
    # A registry value as stored, or $null when the key or the value does not exist.
    param([string]$Hive, [string]$Path, [string]$Name)

    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]$Hive, [Microsoft.Win32.RegistryView]::Registry64)
    try {
        $key = $base.OpenSubKey($Path)
        if ($null -eq $key) { return $null }
        try { return $key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) }
        finally { $key.Dispose() }
    }
    finally { $base.Dispose() }
}

function Get-SwReleaseSession {
    # Normal, ElevatedByUac, ElevatedNoSplit or Unknown. Read from the role and the policy, because the
    # type of the token could only be asked with compiled code.
    try {
        $token = Get-SwReleaseToken
        if (-not $token.IsAdministrator) { return 'Normal' }
        $policy = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
        if ((Read-SwReleaseRegistry -Hive 'LocalMachine' -Path $policy -Name 'EnableLUA') -eq 0) { return 'ElevatedNoSplit' }
        # The built-in administrator has no second token unless this policy asks for one.
        if ($token.Sid -match '-500\z' -and (Read-SwReleaseRegistry -Hive 'LocalMachine' -Path $policy -Name 'FilterAdministratorToken') -ne 1) {
            return 'ElevatedNoSplit'
        }
        return 'ElevatedByUac'
    }
    catch { return 'Unknown' }
}

function Get-SwReleaseSystemFolder {
    return [System.Environment]::SystemDirectory
}

function Get-SwReleaseLocalFolder {
    # LocalAppData of the user as the registry names it, or $null. The process environment is never
    # asked, because any program of the user can set it.
    try {
        $absolute = '\A([A-Za-z]:[\\/]|\\\\)'
        if ([System.IO.Path]::DirectorySeparatorChar -eq '/') { $absolute = '\A([A-Za-z]:[\\/]|\\\\|/)' }
        $ignoreCase = [System.StringComparison]::OrdinalIgnoreCase

        $folder = Read-SwReleaseRegistry -Hive 'CurrentUser' -Path 'Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -Name 'Local AppData'
        if ($folder -isnot [string]) { return $null }
        if ($folder.StartsWith('%USERPROFILE%', $ignoreCase)) {
            $key = 'SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\' + (Get-SwReleaseToken).Sid
            $userProfile = Read-SwReleaseRegistry -Hive 'LocalMachine' -Path $key -Name 'ProfileImagePath'
            if ($userProfile -isnot [string]) { return $null }
            if ($userProfile.StartsWith('%SystemDrive%', $ignoreCase)) {
                $userProfile = [System.IO.Path]::GetPathRoot((Get-SwReleaseSystemFolder)).TrimEnd('\') + $userProfile.Substring('%SystemDrive%'.Length)
            }
            if ($userProfile -notmatch $absolute) { return $null }
            $folder = $userProfile + $folder.Substring('%USERPROFILE%'.Length)
        }
        if ($folder.Contains('%') -or $folder -notmatch $absolute) { return $null }
        return $folder
    }
    catch { return $null }
}

function Invoke-SwReleaseRequest {
    # One request without redirects, the only place that reaches the network. Throws on a network
    # error and when the time or the size limit is passed. A body is read for status 200 only.
    param([string]$Address, [long]$MaximumBytes, [string]$OutFile)

    $protocol = [System.Net.ServicePointManager]::SecurityProtocol
    $request = $null
    $response = $null
    $sink = $null
    $writing = $false
    try {
        # Windows PowerShell may be limited to protocols that GitHub refuses. 0 leaves the choice to Windows.
        if ([int]$protocol -ne 0) { [System.Net.ServicePointManager]::SecurityProtocol = $protocol -bor [System.Net.SecurityProtocolType]::Tls12 }

        $request = [System.Net.HttpWebRequest][System.Net.WebRequest]::Create($Address)
        $request.AllowAutoRedirect = $false
        $request.UserAgent = 'Sweepr-Setup'
        if ($request.RequestUri.Host -eq 'api.github.com') { $request.Accept = 'application/vnd.github+json' }
        $limit = [long]$script:SwReleaseSeconds * 1000
        $request.Timeout = [int][Math]::Min([long]30000, $limit)
        $clock = [System.Diagnostics.Stopwatch]::StartNew()
        try { $response = $request.GetResponse() }
        catch [System.Net.WebException] {
            # Some status codes arrive as an error that carries the response.
            $failure = $_.Exception
            if ($failure -isnot [System.Net.WebException]) { $failure = $failure.InnerException }
            $response = $failure.Response
            if ($null -eq $response) { throw }
        }

        $result = [pscustomobject]@{
            Status        = [int]$response.StatusCode
            Location      = $response.Headers['Location']
            RateRemaining = $response.Headers['X-RateLimit-Remaining']
            Bytes         = $null
        }
        if ($result.Status -ne 200) { return $result }

        $length = $response.ContentLength
        if ($length -gt $MaximumBytes) { throw 'the download is larger than allowed' }
        $source = $response.GetResponseStream()
        $writing = $true
        if ($OutFile) { $sink = [System.IO.File]::Open($OutFile, [System.IO.FileMode]::Create) }
        else { $sink = New-Object System.IO.MemoryStream }
        $writing = $false
        $buffer = New-Object byte[] 65536
        $received = [long]0
        while ($true) {
            # A read with its own wait, so that both limits hold in every .NET version.
            $wait = [Math]::Min([long]30000, $limit - $clock.ElapsedMilliseconds)
            if ($wait -le 0) { throw 'the download took too long' }
            $pending = $source.BeginRead($buffer, 0, $buffer.Length, $null, $null)
            if (-not $pending.AsyncWaitHandle.WaitOne([int]$wait)) { throw 'the download took too long' }
            $count = $source.EndRead($pending)
            if ($count -le 0) { break }
            $received += $count
            if ($received -gt $MaximumBytes) { throw 'the download is larger than allowed' }
            $writing = $true
            $sink.Write($buffer, 0, $count)
            $writing = $false
        }
        if ($length -ge 0 -and $received -ne $length) { throw 'the connection closed before the download was complete' }
        # A full disk may only show when the last bytes are written out.
        $writing = $true
        $sink.Flush()
        $writing = $false
        if (-not $OutFile) { $result.Bytes = $sink.ToArray() }
        return $result
    }
    catch {
        if (-not $writing) { throw }
        throw (Format-SwReleaseUnusable -Path $OutFile -Reason $_.Exception.GetBaseException().Message)
    }
    finally {
        # After a failed write, closing fails again and would hide the first error.
        if ($null -ne $sink) { try { $sink.Dispose() } catch { $null = $_ } }
        # Before Close, which would otherwise read the rest of an unwanted body.
        if ($null -ne $request) { $request.Abort() }
        if ($null -ne $response) { $response.Close() }
        if ([int]$protocol -ne 0) { [System.Net.ServicePointManager]::SecurityProtocol = $protocol }
    }
}

function Get-SwReleaseAddressKind {
    # Api, File or Assets for an address that may be asked, else nothing.
    param([string]$Address)

    $uri = $null
    if (-not [System.Uri]::TryCreate($Address, [System.UriKind]::Absolute, [ref]$uri)) { return }
    if ($uri.Scheme -ne 'https' -or -not $uri.IsDefaultPort -or $uri.UserInfo) { return }
    # Equals compares code by code; -eq would pass over characters that a culture ignores.
    $site = $uri.Host.ToLowerInvariant()
    $path = $uri.AbsolutePath
    $options = [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
    if ($site.Equals('api.github.com') -and [regex]::IsMatch($path, '\A/repos/(?i:brummilab/sweepr)/releases\z', $options)) { return 'Api' }
    if ($site.Equals('github.com') -and [regex]::IsMatch($path, '\A/(?i:brummilab/sweepr)/releases/download/[^%]*\z', $options)) { return 'File' }
    if ($site.Equals('release-assets.githubusercontent.com')) { return 'Assets' }
}

function Test-SwReleaseAddress {
    # True when Address may be asked, as the first request or as a redirect from Previous.
    param([string]$Address, [string]$Previous)

    $kind = [string](Get-SwReleaseAddressKind -Address $Address)
    if (-not $Previous) { return ($kind -eq 'Api' -or $kind -eq 'File') }
    switch ([string](Get-SwReleaseAddressKind -Address $Previous)) {
        'File' { return ($kind -eq 'File' -or $kind -eq 'Assets') }
        'Assets' { return ($kind -eq 'Assets') }
        default { return $false }
    }
}

function Format-SwReleaseAddress {
    # Scheme, host and for github.com the path: the rest of an address can hold access keys.
    param([string]$Address)

    $uri = $null
    if (-not [System.Uri]::TryCreate($Address, [System.UriKind]::Absolute, [ref]$uri)) { return 'the address' }
    $text = $uri.Scheme + '://' + $uri.Host
    if ($uri.Host -eq 'github.com') { $text += $uri.AbsolutePath }
    return $text
}

function Get-SwReleaseContent {
    # The bytes behind an allowed address, or with -OutFile the file. Follows allowed redirects only and
    # checks every address before it is asked.
    param([string]$Address, [long]$MaximumBytes, [string]$OutFile)

    try {
        $current = $Address
        $previous = ''
        for ($redirects = 0; $redirects -le 5; $redirects++) {
            if (-not (Test-SwReleaseAddress -Address $current -Previous $previous)) { break }
            $uri = [System.Uri]$current
            $clock = [System.Diagnostics.Stopwatch]::StartNew()
            try { $response = Invoke-SwReleaseRequest -Address $uri.AbsoluteUri -MaximumBytes $MaximumBytes -OutFile $OutFile }
            catch {
                $reason = $_.Exception.GetBaseException().Message
                # The request words a local write error itself.
                if ($reason.StartsWith('Cannot use ', [System.StringComparison]::Ordinal)) { throw $reason }
                throw ('Cannot reach GitHub: {0}. Nothing was changed.' -f (Format-SwReleaseReason $reason))
            }

            $status = [int]$response.Status
            Write-SwReleaseDebug ('GET {0}: status {1}, {2} ms' -f $uri.GetLeftPart([System.UriPartial]::Path), $status, $clock.ElapsedMilliseconds)
            if ($status -eq 200) {
                if ($OutFile) { return }
                return , [byte[]]$response.Bytes
            }
            if ($status -eq 429 -or ($status -eq 403 -and $response.RateRemaining -eq '0')) {
                throw 'GitHub refuses requests from this address for now (rate limit). Try again in an hour. Nothing was changed.'
            }
            $next = $null
            if (@(301, 302, 303, 307, 308) -notcontains $status -or -not $response.Location -or
                -not [System.Uri]::TryCreate($uri, [string]$response.Location, [ref]$next)) {
                throw ('GitHub answered with status {0} for {1}. Nothing was changed.' -f $status, (Format-SwReleaseAddress -Address $current))
            }
            $previous = $uri.AbsoluteUri
            $current = $next.AbsoluteUri
        }
        throw ('Download refused: {0} is not an allowed address. Nothing was changed.' -f (Format-SwReleaseAddress -Address $current))
    }
    catch { throw }
}

function Select-SwRelease {
    # The highest stable release of the list that the API returns, or $null when there is none.
    param([string]$Json)

    # An entry may lack any field, also when the caller runs in strict mode.
    Set-StrictMode -Off
    try {
        # Windows PowerShell and PowerShell 7 convert arrays differently, so the text says what it is.
        if (-not $Json.TrimStart().StartsWith('[', [System.StringComparison]::Ordinal)) { throw 'not a list' }
        $entries = ConvertFrom-Json -InputObject $Json -ErrorAction Stop
    }
    catch { throw 'Cannot reach GitHub: unexpected answer. Nothing was changed.' }

    $best = $null
    $highest = $null
    foreach ($entry in @($entries)) {
        if ($entry.draft -isnot [bool] -or $entry.draft -or $entry.prerelease -isnot [bool] -or $entry.prerelease -or $entry.tag_name -isnot [string]) { continue }
        $match = [regex]::Match($entry.tag_name, '\AV([0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5})-windows\z')
        if (-not $match.Success) { continue }
        $version = [version]$match.Groups[1].Value
        if ($null -ne $highest -and $version -le $highest) { continue }
        $highest = $version
        $best = [pscustomobject]@{
            Version = $match.Groups[1].Value
            Tag     = $entry.tag_name
            Assets  = [string[]]@(foreach ($asset in @($entry.assets)) { if ($asset.state -ceq 'uploaded') { $asset.name } })
        }
    }
    return $best
}

function Get-SwReleaseChecksum {
    # The one SHA-256 that the checksum file states for FileName, or $null when there is none or two.
    param([string]$Text, [string]$FileName)

    $pattern = '\A([0-9A-Fa-f]{64})[ \t]+\*?' + [regex]::Escape($FileName) + '\r?\z'
    $found = @(foreach ($line in $Text.Split("`n")) {
            $match = [regex]::Match($line, $pattern)
            if ($match.Success) { $match.Groups[1].Value.ToLowerInvariant() }
        })
    $hashes = @($found | Sort-Object -Unique)
    if ($hashes.Count -ne 1) { return $null }
    return $hashes[0]
}

function Get-SwReleaseArchiveProblem {
    # Why the archive must not be unpacked, or $null. Judges all entries before anything is written.
    param($Archive, [string]$Version)

    $entries = $Archive.Entries
    # $null where .NET threw while reading them.
    if ($null -eq $entries) { return 'its list of entries cannot be read' }
    if ($entries.Count -gt 2000) { return 'it has more than 2000 entries' }
    $ignoreCase = [System.StringComparer]::OrdinalIgnoreCase
    $names = New-Object 'System.Collections.Generic.HashSet[string]' ($ignoreCase)
    # Every path and the folders above it, and whether it is a file. Windows does not tell cases apart.
    $isFile = New-Object 'System.Collections.Generic.Dictionary[string,bool]' ($ignoreCase)
    $files = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::Ordinal)
    $total = [long]0
    foreach ($entry in $entries) {
        $name = $entry.FullName
        if ($name.Length -gt 200) { return 'an entry name is longer than 200 characters' }
        $folder = $name.EndsWith('/', [System.StringComparison]::Ordinal)
        $path = $name
        if ($folder) { $path = $name.Substring(0, $name.Length - 1) }
        $parts = $path.Split('/')
        foreach ($part in $parts) {
            # Case-sensitive, because [a-z] without case also matches letters outside ASCII.
            if ($part -cnotmatch '\A[A-Za-z0-9_]([A-Za-z0-9._-]*[A-Za-z0-9_-])?\z' -or
                $part -match '\A(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(\..*)?\z') { return 'an entry name is not allowed' }
        }
        if ($entry.PSObject.Properties['ExternalAttributes']) {
            # A link made on Unix (type in the upper half) or on Windows (reparse point).
            $attributes = [int]$entry.ExternalAttributes
            if ((($attributes -shr 16) -band 0xF000) -eq 0xA000 -or ($attributes -band 0x400) -ne 0) { return 'it holds a link' }
        }
        if ($entry.Length -lt 0) { return 'an entry has a negative length' }
        if ($folder -and $entry.Length -ne 0) { return 'a folder entry has content' }
        if (-not $names.Add($path)) { return 'two entries have the same name' }
        for ($depth = 1; $depth -le $parts.Count; $depth++) {
            $prefix = $parts[0..($depth - 1)] -join '/'
            $file = $depth -eq $parts.Count -and -not $folder
            if (-not $isFile.ContainsKey($prefix)) { $isFile.Add($prefix, $file) }
            elseif ($isFile[$prefix] -ne $file) { return 'a name is used for a file and a folder' }
        }
        if (-not $folder) { $files.Add($path, $entry) }
        $total += $entry.Length
        if ($total -gt 300MB) { return 'it unpacks to more than 300 MiB' }
    }

    foreach ($required in 'install.ps1', 'sweepr.ps1', 'VERSION', 'bin/analyze.exe', 'bin/status.exe', 'lib/setup/recovery.ps1', 'lib/setup/swap.ps1') {
        if (-not $files.ContainsKey($required)) { return "$required is missing" }
    }
    if ($names.Contains('sweepr.portable')) { return 'it is a portable package' }

    $buffer = New-Object byte[] 101
    $length = 0
    $stream = $files['VERSION'].Open()
    try {
        do {
            $count = $stream.Read($buffer, $length, $buffer.Length - $length)
            $length += $count
        } while ($count -gt 0)
    }
    finally { $stream.Dispose() }
    if ($length -gt 100 -or -not [System.Text.Encoding]::ASCII.GetString($buffer, 0, $length).Trim().Equals($Version)) {
        return 'VERSION does not match the release'
    }
    return $null
}

function Expand-SwReleaseArchive {
    # Writes the entries below Destination and enters every file and folder that it makes into Created.
    # Replaces nothing and writes no more of an entry than the archive states for it.
    param($Archive, [string]$Destination, $Created)

    try {
        $root = [System.IO.Path]::GetFullPath($Destination).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
        $buffer = New-Object byte[] 65536
        foreach ($entry in $Archive.Entries) {
            $target = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($root, $entry.FullName))
            if (-not $target.StartsWith($root, [System.StringComparison]::Ordinal)) { throw 'an entry leaves the folder' }

            # For the entry of a folder, which ends with a separator, this is the folder itself.
            $folder = [System.IO.Path]::GetDirectoryName($target)
            $missing = New-Object 'System.Collections.Generic.Stack[string]'
            while (-not [System.IO.Directory]::Exists($folder)) {
                $missing.Push($folder)
                $folder = [System.IO.Path]::GetDirectoryName($folder)
            }
            while ($missing.Count -gt 0) {
                $folder = $missing.Pop()
                $null = [System.IO.Directory]::CreateDirectory($folder)
                $Created.Add($folder)
            }
            if ($entry.FullName.EndsWith('/', [System.StringComparison]::Ordinal)) { continue }

            $source = $entry.Open()
            try {
                $sink = [System.IO.File]::Open($target, [System.IO.FileMode]::CreateNew)
                $Created.Add($target)
                try {
                    $written = [long]0
                    while (($count = $source.Read($buffer, 0, $buffer.Length)) -gt 0) {
                        $written += $count
                        if ($written -gt $entry.Length) { throw 'an entry is larger than stated' }
                        $sink.Write($buffer, 0, $count)
                    }
                    if ($written -ne $entry.Length) { throw 'an entry is smaller than stated' }
                }
                finally { $sink.Dispose() }
            }
            finally { $source.Dispose() }
        }
    }
    catch { throw ('The release archive was refused: {0}. Nothing was changed.' -f (Format-SwReleaseReason $_.Exception.GetBaseException().Message)) }
}

function Test-SwReleaseUnlinked {
    # True when neither the path nor an existing folder above it is a link. Whatever cannot be read
    # counts as linked.
    param([string]$Path)

    try {
        $current = [System.IO.Path]::GetFullPath($Path)
        while ($current) {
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

function Get-SwReleasePackage {
    # Downloads the archive of Release into a new folder, checks and unpacks it and returns the folder
    # with the files. Enters everything it makes into Created. Throws with the message for the user.
    param($Release, $Created)

    try {
        $zipName = 'sweepr-' + $Release.Version + '-x64.zip'
        $incomplete = 'Release {0} is incomplete: {1} is missing. Nothing was changed.'
        foreach ($name in 'SHA256SUMS.txt', $zipName) {
            if (@($Release.Assets) -cnotcontains $name) { throw ($incomplete -f $Release.Tag, $name) }
        }
        $address = 'https://github.com/brummilab/sweepr/releases/download/' + $Release.Tag + '/'
        $sums = [System.Text.Encoding]::UTF8.GetString((Get-SwReleaseContent -Address ($address + 'SHA256SUMS.txt') -MaximumBytes 64KB))
        $expected = Get-SwReleaseChecksum -Text $sums -FileName $zipName
        if (-not $expected) { throw ($incomplete -f $Release.Tag, "SHA256SUMS.txt ($zipName)") }

        # Below the profile, which other accounts cannot write; that is not certain for TEMP.
        $local = Get-SwReleaseLocalFolder
        if (-not $local) { throw (Format-SwReleaseUnusable -Path 'the Temp folder' -Reason 'Windows does not name LocalAppData for this user') }
        $temp = [System.IO.Path]::Combine($local, 'Temp')
        if (-not (Test-SwReleaseUnlinked -Path $temp)) { throw (Format-SwReleaseUnusable -Path $temp -Reason 'it is or lies below a linked folder') }
        $work = [System.IO.Path]::Combine($temp, 'sweepr-' + [guid]::NewGuid().ToString('N'))
        $files = [System.IO.Path]::Combine($work, 'files')
        try {
            if (Test-Path -LiteralPath $work) { throw 'it exists already' }
            foreach ($folder in $work, $files) {
                $null = [System.IO.Directory]::CreateDirectory($folder)
                $Created.Add($folder)
            }
        }
        catch { throw (Format-SwReleaseUnusable -Path $work -Reason $_.Exception.GetBaseException().Message) }

        # Made here, so that the removal never takes a file of this name that somebody else made.
        $zip = [System.IO.Path]::Combine($work, 'package.zip')
        try { [System.IO.File]::Open($zip, [System.IO.FileMode]::CreateNew).Dispose() }
        catch { throw (Format-SwReleaseUnusable -Path $zip -Reason $_.Exception.GetBaseException().Message) }
        $Created.Add($zip)
        $null = Get-SwReleaseContent -Address ($address + $zipName) -MaximumBytes 100MB -OutFile $zip

        # Nobody else may write while this is open, and what is unpacked is read from what was hashed.
        $stream = $null
        try {
            try {
                $stream = [System.IO.File]::Open($zip, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
                $sha = [System.Security.Cryptography.SHA256]::Create()
                try { $actual = [System.BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '').ToLowerInvariant() }
                finally { $sha.Dispose() }
            }
            catch { throw (Format-SwReleaseUnusable -Path $zip -Reason $_.Exception.GetBaseException().Message) }
            Write-SwReleaseDebug ('{0}: {1} bytes, SHA-256 {2}, published {3}' -f $zipName, $stream.Length, $actual, $expected)
            if ($actual -ne $expected) {
                $stream.Dispose()
                Remove-SwReleaseWork -Created @($zip)
                throw 'The download does not match the published checksum and was deleted. Nothing was changed.'
            }
            $stream.Position = 0

            Add-Type -AssemblyName System.IO.Compression
            try {
                $archive = New-Object System.IO.Compression.ZipArchive($stream, [System.IO.Compression.ZipArchiveMode]::Read)
                $problem = Get-SwReleaseArchiveProblem -Archive $archive -Version $Release.Version
            }
            catch { $problem = Format-SwReleaseReason $_.Exception.GetBaseException().Message }
            if ($problem) { throw ('The release archive was refused: {0}. Nothing was changed.' -f $problem) }
            Expand-SwReleaseArchive -Archive $archive -Destination $files -Created $Created
        }
        finally { if ($null -ne $stream) { $stream.Dispose() } }
        return $files
    }
    catch { throw }
}

function ConvertTo-SwReleaseArgument {
    # Value as one argument of a Windows command line.
    param([string]$Value)

    if ($Value -match '["\x00]') {
        throw (Format-SwReleaseUnusable -Path $Value -Reason 'it holds a quotation mark or a null character')
    }
    # Backslashes before the closing quote would otherwise escape it.
    return '"' + ($Value -replace '(\\+)\z', '$1$1') + '"'
}

function Start-SwReleaseProcess {
    # Runs a program in this console, waits for it and returns its exit code.
    param([string]$FilePath, [string]$CommandLine)

    $process = $null
    try {
        if (-not [System.IO.Path]::IsPathRooted($FilePath)) { throw (Format-SwReleaseUnusable -Path $FilePath -Reason 'it is not an absolute path') }
        $start = New-Object System.Diagnostics.ProcessStartInfo
        $start.FileName = $FilePath
        $start.Arguments = $CommandLine
        $start.UseShellExecute = $false
        $start.WorkingDirectory = Get-SwReleaseSystemFolder
        try {
            # Windows PowerShell would take over the module folders of PowerShell 7 and load the wrong modules.
            # Only there: in Windows PowerShell the path needs no change, and .NET Framework cannot list
            # variables that differ in case only, such as Path and PATH.
            if ($PSVersionTable.PSEdition -eq 'Core') { $start.EnvironmentVariables.Remove('PSModulePath') }
            $process = [System.Diagnostics.Process]::Start($start)
        }
        catch { throw (Format-SwReleaseUnusable -Path $FilePath -Reason $_.Exception.GetBaseException().Message) }
        # Also after Ctrl+C the installer ends before its files are removed.
        finally { if ($null -ne $process) { $process.WaitForExit() } }
        return $process.ExitCode
    }
    catch { throw }
}

function Start-SwReleaseInstaller {
    # Starts install.ps1 of Folder with the Windows PowerShell of the system folder.
    param([string]$Folder, [string[]]$Arguments)

    try {
        if (-not [System.IO.Path]::IsPathRooted($Folder)) { throw (Format-SwReleaseUnusable -Path $Folder -Reason 'it is not an absolute path') }
        # $null would become one empty argument.
        if ($null -eq $Arguments) { $Arguments = @() }
        $line = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File'
        foreach ($value in @([System.IO.Path]::Combine($Folder, 'install.ps1')) + $Arguments) {
            $line += ' ' + (ConvertTo-SwReleaseArgument -Value $value)
        }
        $program = [System.IO.Path]::Combine((Get-SwReleaseSystemFolder), 'WindowsPowerShell', 'v1.0', 'powershell.exe')
        return Start-SwReleaseProcess -FilePath $program -CommandLine $line
    }
    catch { throw }
}

function Remove-SwReleaseWork {
    # Removes what Created names, the last entry first, and folders only when empty. Never throws.
    param($Created)

    for ($index = $Created.Count - 1; $index -ge 0; $index--) {
        $path = $Created[$index]
        try {
            # With a link on the way this is no longer what was made here.
            if (-not (Test-SwReleaseUnlinked -Path $path)) { continue }
            if ([System.IO.Directory]::Exists($path)) { [System.IO.Directory]::Delete($path, $false) }
            else { [System.IO.File]::Delete($path) }
        }
        catch { Write-SwReleaseDebug ('left in place: {0}: {1}' -f $path, $_.Exception.Message) }
    }
}

# </release-functions>

$created = New-Object System.Collections.Generic.List[string]
try {
    if (-not (Test-SwReleaseWindows)) {
        Write-Host 'Sweepr runs only on Windows. Nothing was changed.'
        return
    }
    $dryRun = ([string]$env:SWEEPR_DRY_RUN).Trim()
    if ($dryRun.Length -gt 0 -and $dryRun -cne '0') {
        Write-Host 'SWEEPR_DRY_RUN is set: nothing was downloaded, installed or changed.'
        $global:LASTEXITCODE = 0
        return
    }
    switch (Get-SwReleaseSession) {
        'ElevatedByUac' {
            Write-Host 'Sweepr is installed per user and does not need administrator rights. Open a normal PowerShell window and run this again. Nothing was changed.'
            return
        }
        'Unknown' {
            Write-Host 'Sweepr could not determine whether this session is elevated. Nothing was changed.'
            return
        }
    }

    $arguments = @()
    if ($PSBoundParameters.ContainsKey('InstallDir')) {
        # Windows drops closing blanks, so a blank name would mean the current folder.
        if ([string]::IsNullOrWhiteSpace($InstallDir)) { throw (Format-SwReleaseUnusable -Path 'the folder of -InstallDir' -Reason 'it is blank') }
        # A relative path means one from where the user is, but the installer runs in the system folder.
        # It is only joined, not normalized: Windows would silently drop closing dots and spaces, which
        # the installer has to refuse. What names a drive, a share or ~ goes as typed, for the installer
        # to judge.
        $folder = $InstallDir
        if ($InstallDir -cnotmatch '\A(~|[^\\/]*:|[\\/]{2})') {
            $location = Get-Location
            if ($location.Provider.Name -cne 'FileSystem') { throw (Format-SwReleaseUnusable -Path $InstallDir -Reason 'the current location is not a folder') }
            $base = $location.ProviderPath
            if ($InstallDir -cmatch '\A[\\/]') { $base = [System.IO.Path]::GetPathRoot($base) }
            $folder = [System.IO.Path]::Combine($base, $InstallDir.TrimStart([char[]]@('\', '/')))
        }
        $arguments = '-InstallDir', $folder
    }

    $list = Get-SwReleaseContent -Address 'https://api.github.com/repos/brummilab/sweepr/releases?per_page=100' -MaximumBytes 5MB
    $release = Select-SwRelease -Json ([System.Text.Encoding]::UTF8.GetString($list))
    if ($null -eq $release) {
        Write-Host 'There is no Sweepr release yet. Nothing was installed. See https://github.com/brummilab/sweepr/releases'
        return
    }
    $files = Get-SwReleasePackage -Release $release -Created $created
    # The installer says itself what happened, also that it was cancelled.
    if ((Start-SwReleaseInstaller -Folder $files -Arguments $arguments) -eq 0) { $global:LASTEXITCODE = 0 }
}
catch {
    $reason = $_.Exception.GetBaseException().Message -replace '\p{Cc}', ' '
    # The messages of the release functions say themselves that nothing was changed.
    if (-not $reason.EndsWith('Nothing was changed.', [System.StringComparison]::Ordinal)) { $reason = "Sweepr was not installed: $reason" }
    Write-Host $reason
}
finally { Remove-SwReleaseWork -Created $created }
} @args
}
catch {
    # Arguments that do not fit end up here; nothing is thrown to the caller.
    Write-Host ('Sweepr was not installed: ' + ($_.Exception.Message -replace '\p{Cc}', ' '))
}

# Only when run as this file: anything else would close the window or end a script of the user.
if ($PSCommandPath -and [System.IO.Path]::GetFileName($PSCommandPath) -eq 'quick-install.ps1') { exit $global:LASTEXITCODE }
