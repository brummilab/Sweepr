# Sweepr - setup: the folders Windows names for the user, which folder may hold Sweepr, what a folder
# holds and which version it has
#
# Only reads. Loading defines functions and loads the modules below, nothing else.

. ([System.IO.Path]::Combine($PSScriptRoot, 'recovery.ps1'))
. ([System.IO.Path]::Combine($PSScriptRoot, '..', 'core', 'common.ps1'))
. ([System.IO.Path]::Combine($PSScriptRoot, '..', 'uninstall', 'inventory.ps1'))

function Get-SwSetupUserSid {
    # SID of the user of this process. Throws when it cannot be read.
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    try { return [string]$identity.User.Value }
    finally { $identity.Dispose() }
}

function Read-SwSetupFolderValue {
    # A folder as the registry holds it, its leading variable replaced; $null unless an absolute path
    # without any variable remains.
    param([string]$Hive, [string]$Key, [string]$Name, [string]$Variable, [string]$Replacement)

    $registry = Read-SwRegistryKey -Hive $Hive -Path $Key
    if ($null -eq $registry) { return $null }
    $found = @($registry.Values | Where-Object { [string]::Equals($_.Name, $Name, [System.StringComparison]::OrdinalIgnoreCase) -and $_.Kind -in 'String', 'ExpandString' })
    if ($found.Count -ne 1 -or $found[0].Data -isnot [string]) { return $null }
    $text = $found[0].Data
    if ($Replacement -and $text.StartsWith($Variable, [System.StringComparison]::OrdinalIgnoreCase)) {
        $text = $Replacement + $text.Substring($Variable.Length)
    }
    $absolute = '\A([A-Za-z]:[\\/]|\\\\)'
    if ([System.IO.Path]::DirectorySeparatorChar -eq '/') { $absolute = '\A([A-Za-z]:[\\/]|\\\\|/)' }
    if ($text.Contains('%') -or $text -cnotmatch $absolute) { return $null }
    return $text
}

function Get-SwSetupKnownFolder {
    # A user or system folder as Windows names it, or $null. The process environment is never asked,
    # because any program of the user can set it.
    param(
        [ValidateSet('Profile', 'LocalAppData', 'RoamingAppData', 'StartMenuPrograms', 'Desktop', 'Documents', 'System', 'Windows', 'ProgramFiles', 'ProgramFilesX86', 'ProgramData')]
        [string]$Name
    )

    try {
        $value = switch ($Name) {
            'System' { Get-SwUninstallSystemFolder }
            'Windows' { Get-SwUninstallMachineVariable -Name 'SystemRoot' }
            # From the 64 bit view: a 32 bit process is told the x86 folder for both.
            'ProgramFiles' { Read-SwSetupFolderValue -Hive 'LocalMachine' -Key 'SOFTWARE\Microsoft\Windows\CurrentVersion' -Name 'ProgramFilesDir' }
            'ProgramFilesX86' { Read-SwSetupFolderValue -Hive 'LocalMachine' -Key 'SOFTWARE\Microsoft\Windows\CurrentVersion' -Name 'ProgramFilesDir (x86)' }
            'ProgramData' { Get-SwUninstallMachineVariable -Name 'ProgramData' }
            'Profile' {
                $key = 'SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\' + (Get-SwSetupUserSid)
                Read-SwSetupFolderValue -Hive 'LocalMachine' -Key $key -Name 'ProfileImagePath' -Variable '%SystemDrive%' -Replacement (Get-SwUninstallMachineVariable -Name 'SystemDrive')
            }
            default {
                $names = @{ LocalAppData = 'Local AppData'; RoamingAppData = 'AppData'; StartMenuPrograms = 'Programs'; Desktop = 'Desktop'; Documents = 'Personal' }
                $key = 'Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
                Read-SwSetupFolderValue -Hive 'CurrentUser' -Key $key -Name $names[$Name] -Variable '%USERPROFILE%' -Replacement (Get-SwSetupKnownFolder -Name Profile)
            }
        }
        if ([string]::IsNullOrEmpty($value)) { return $null }
        return [string]$value
    }
    catch {
        Write-SwDebug ('the folder ' + $Name + ' cannot be determined: ' + $_.Exception.Message)
        return $null
    }
}

function Get-SwSetupRefusal {
    param([string]$Path, [string]$Reason)

    $shown = $Path -replace '\p{Cc}', ' '
    return [pscustomobject]@{ Path = $null; Problem = "Cannot use ${shown}: $Reason. Nothing was changed." }
}

function Get-SwSetupNameProblem {
    # Why a new program folder must not be written like this, or $null. Windows silently drops a closing
    # dot or space, so the text as typed is checked too.
    param([string]$Path)

    if (($Path -creplace '\A[A-Za-z]:', '') -cmatch '[;%"\[\]*?<>|:\p{Cc}]') { return 'it holds a character that Sweepr does not accept' }
    foreach ($name in $Path.Split([char[]]@('\', '/'))) {
        if ($name -cmatch '[. ]\z' -and $name -cnotmatch '\A\.\.?\z') { return 'a name in it ends with a dot or a space' }
    }
    return $null
}

function Test-SwSetupWithin {
    # True when Path is Folder or lies below it. Whole names, without regard to case.
    param([string]$Path, [string]$Folder)

    $inner = $Path.Replace('\', '/').TrimEnd('/') + '/'
    $outer = $Folder.Replace('\', '/').TrimEnd('/') + '/'
    return $inner.StartsWith($outer, [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-SwSetupSpelling {
    # A folder as named and, where that differs, in its final spelling. Nothing for no folder.
    param([string[]]$Folder)

    foreach ($item in $Folder) {
        if ([string]::IsNullOrEmpty($item)) { continue }
        $item
        # A share is not asked for its final spelling: a server that is gone would stall the run.
        if ($item -cmatch '\A[\\/]{2}') { continue }
        $final = Resolve-SwSafePath -Path $item
        if ($final -and -not [string]::Equals($final, $item, [System.StringComparison]::OrdinalIgnoreCase)) { $final }
    }
}

function Resolve-SwSetupTarget {
    # The folder a run may use as program folder: Path in its final spelling, or Problem. With
    # -ForRemoval the rules that only concern a new installation are left out.
    param([string]$Path, [switch]$ForRemoval)

    $separators = [char[]]@('\', '/')
    $onDrive = '\A/[^/]'
    $rooted = '\A/'
    if ([System.IO.Path]::DirectorySeparatorChar -eq '\') {
        $onDrive = '\A[A-Za-z]:\\.'
        $rooted = '\A([A-Za-z]:[\\/]|[\\/]{2})'
    }
    $shown = $Path
    try {
        if ([string]::IsNullOrEmpty($shown)) {
            $local = Get-SwSetupKnownFolder -Name LocalAppData
            if ($null -eq $local) { return Get-SwSetupRefusal 'the default folder' 'Windows does not name LocalAppData' }
            $shown = [System.IO.Path]::Combine($local, 'Programs', 'sweepr-cli')
        }
        # Windows drops closing blanks, so this would name the current folder.
        if ([string]::IsNullOrWhiteSpace($shown)) { return Get-SwSetupRefusal $shown 'it is blank' }
        if (-not $ForRemoval) {
            $reason = Get-SwSetupNameProblem -Path $shown
            if ($reason) { return Get-SwSetupRefusal $shown $reason }
        }

        $typed = $shown
        if ($typed -cnotmatch $rooted) {
            # Relative to where the user is, which is not the working folder of the process.
            if ($typed -cmatch '\A[A-Za-z]:') { return Get-SwSetupRefusal $shown 'it names a drive without a full path' }
            $location = Get-Location
            if ($location.Provider.Name -cne 'FileSystem') { return Get-SwSetupRefusal $shown 'the current location is not a folder' }
            $base = $location.ProviderPath
            if ($typed -cmatch '\A[\\/]') { $base = [System.IO.Path]::GetPathRoot($base) }
            $typed = [System.IO.Path]::Combine($base, $typed.TrimStart($separators))
        }
        $typed = [System.IO.Path]::GetFullPath($typed)
        if ($typed.Length -gt [System.IO.Path]::GetPathRoot($typed).Length) { $typed = $typed.TrimEnd($separators) }
        if ($typed -cnotmatch $onDrive) { return Get-SwSetupRefusal $shown 'it is not a folder on a local drive' }
        if (-not (Test-SwSetupUnlinked -Path $typed)) { return Get-SwSetupRefusal $shown 'it is or lies below a linked folder' }

        # Only now the final spelling (short names, mapped drives); before the link test it would hide links.
        $probe = $typed
        while ($probe -and -not [System.IO.Directory]::Exists($probe)) { $probe = [System.IO.Path]::GetDirectoryName($probe) }
        $target = $null
        if ($probe) { $target = Resolve-SwSafePath -Path $probe }
        if (-not $target) { return Get-SwSetupRefusal $shown 'its final spelling cannot be determined' }
        $rest = $typed.Substring($probe.Length).TrimStart($separators)
        if ($rest) { $target = [System.IO.Path]::Combine($target, $rest) }

        if ($target -cnotmatch $onDrive) { return Get-SwSetupRefusal $shown 'it is not a folder on a local drive' }
        if (-not $ForRemoval) {
            $reason = Get-SwSetupNameProblem -Path $target
            if ($reason) { return Get-SwSetupRefusal $shown $reason }
            if ($target.Length -gt 100) { return Get-SwSetupRefusal $shown 'it is longer than 100 characters' }
        }

        $known = @{}
        foreach ($name in 'Profile', 'LocalAppData', 'RoamingAppData', 'Desktop', 'Documents', 'Windows', 'ProgramFiles', 'ProgramFilesX86', 'ProgramData') {
            $known[$name] = Get-SwSetupKnownFolder -Name $name
        }
        foreach ($name in 'Profile', 'LocalAppData', 'Windows', 'ProgramFiles', 'ProgramData') {
            if ($null -eq $known[$name]) { return Get-SwSetupRefusal $shown 'Windows does not name all user and system folders' }
        }
        foreach ($name in 'Profile', 'LocalAppData') {
            if (-not (Test-SwSetupUnlinked -Path $known[$name])) { return Get-SwSetupRefusal $shown 'the user profile or LocalAppData is a linked folder' }
        }
        $userProfile = $known['Profile']
        $local = $known['LocalAppData']

        # Neither one of these folders nor a folder above one.
        $kept = @(Get-SwSetupSpelling -Folder $userProfile, $local, ([System.IO.Path]::Combine($local, 'Programs')),
            $known['RoamingAppData'], $known['Desktop'], $known['Documents'],
            ([System.IO.Path]::Combine($userProfile, '.config')), ([System.IO.Path]::Combine($userProfile, '.cache')))
        foreach ($folder in $kept) {
            if (Test-SwSetupWithin -Path $folder -Folder $target) { return Get-SwSetupRefusal $shown 'it is or contains a folder of the user' }
        }
        # Neither one of these folders nor a folder below one.
        $closed = @(Get-SwSetupSpelling -Folder $known['Windows'], $known['ProgramFiles'], $known['ProgramFilesX86'], $known['ProgramData'],
            ([System.IO.Path]::Combine($local, 'Sweepr')), ([System.IO.Path]::Combine($local, 'Temp')),
            ([System.IO.Path]::Combine($userProfile, '.config', 'sweepr')), ([System.IO.Path]::Combine($userProfile, '.cache', 'sweepr')))
        foreach ($folder in $closed) {
            if (Test-SwSetupWithin -Path $target -Folder $folder) { return Get-SwSetupRefusal $shown 'it lies in a folder of Windows, of programs or of data' }
        }
        # Without a split token every program of the user runs elevated, and others can often write outside the profile.
        if (-not $ForRemoval -and (Get-SwUninstallSessionType) -eq 'ElevatedNoSplit') {
            $inside = @(Get-SwSetupSpelling -Folder $userProfile | Where-Object { Test-SwSetupWithin -Path $target -Folder $_ })
            if ($inside.Count -eq 0) { return Get-SwSetupRefusal $shown 'an elevated session can only install below the user profile' }
        }
        return [pscustomobject]@{ Path = $target; Problem = $null }
    }
    catch {
        Write-SwDebug ('the folder cannot be checked: ' + $_.Exception.Message)
        return Get-SwSetupRefusal $shown 'it is not a valid path'
    }
}

function Get-SwSetupFolderKind {
    # Missing, Unknown, Portable, winget, Scoop, Clone, Installed, Damaged, Empty or Foreign: the first
    # that applies. It decides what an installation, update or removal may do with the folder.
    param([string]$Path)

    try {
        if (([System.IO.File]::GetAttributes($Path) -band [System.IO.FileAttributes]::Directory) -eq 0) { return 'Unknown' }
        $entries = [System.IO.Directory]::GetFileSystemEntries($Path)
    }
    # One clause for both types: as two, Windows PowerShell 5.1 can run the second one for any other error,
    # and a folder that cannot be read would count as missing.
    catch [System.IO.FileNotFoundException], [System.IO.DirectoryNotFoundException] { return 'Missing' }
    catch { return 'Unknown' }

    try {
        if (Test-SwPortable -RootDir $Path) { return 'Portable' }
        # The same package folders as the router recognizes.
        $text = $Path.Replace('/', '\').TrimEnd('\') + '\'
        if ($text.IndexOf('\Microsoft\WinGet\Packages\brummilab.Sweepr_', [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { return 'winget' }
        if ($text.IndexOf('\scoop\apps\sweepr\', [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { return 'Scoop' }
        foreach ($entry in $entries) {
            if ([string]::Equals([System.IO.Path]::GetFileName($entry), '.git', [System.StringComparison]::OrdinalIgnoreCase)) { return 'Clone' }
        }

        $list = Read-SwSetupFileList -Path ([System.IO.Path]::Combine($Path, 'sweepr-files.txt'))
        if ($null -ne $list) {
            foreach ($name in $list.Keys) {
                $file = [System.IO.Path]::Combine($Path, $name)
                if ([System.IO.File]::Exists($file) -and (Test-SwSetupUnlinked -Path $file)) { return 'Installed' }
            }
        }
        if ($null -eq $list -and
            [System.IO.File]::Exists([System.IO.Path]::Combine($Path, 'sweepr.ps1')) -and
            [System.IO.File]::Exists([System.IO.Path]::Combine($Path, 'lib', 'core', 'base.ps1'))) { return 'Damaged' }

        # Empty: only what an earlier installation may leave behind. A link is never that.
        foreach ($entry in $entries) {
            $name = [System.IO.Path]::GetFileName($entry)
            $attributes = [System.IO.File]::GetAttributes($entry)
            if (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return 'Foreign' }
            if (($attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
                if (-not (Test-SwSetupName -Name $name -Pattern '\A(\.sweepr-update|kept-[0-9]{8}-[0-9]{6}(-[0-9]+)?)\z')) { return 'Foreign' }
            }
            elseif (-not [string]::Equals($name, 'sweepr-files.txt', [System.StringComparison]::OrdinalIgnoreCase)) { return 'Foreign' }
        }
        return 'Empty'
    }
    catch { return 'Unknown' }
}

function Get-SwSetupVersion {
    # Version of the installation in Root, or 'unknown'.
    param([string]$Root)

    try {
        # Without an empty default a missing VERSION would give the version of the running copy.
        $text = [string](Get-SwInstalledVersion -RootDir $Root -DefaultVersion '')
        if ($text -cmatch '\A[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}(-[0-9A-Za-z.-]+)?\z') { return $text }
    }
    catch { Write-SwDebug ('the version cannot be read: ' + $_.Exception.Message) }
    return 'unknown'
}

function Compare-SwSetupVersion {
    # -1, 0 or 1, or $null when the two cannot be ordered. A suffix makes a version older than the same
    # numbers without one; two different suffixes have no order.
    param([string]$Left, [string]$Right)

    $form = '\A([0-9]{1,5})\.([0-9]{1,5})\.([0-9]{1,5})(-[0-9A-Za-z.-]+)?\z'
    $a = [regex]::Match($Left, $form)
    $b = [regex]::Match($Right, $form)
    if (-not $a.Success -or -not $b.Success) { return $null }
    foreach ($index in 1, 2, 3) {
        $x = [int]$a.Groups[$index].Value
        $y = [int]$b.Groups[$index].Value
        if ($x -lt $y) { return -1 }
        if ($x -gt $y) { return 1 }
    }
    $x = $a.Groups[4].Value
    $y = $b.Groups[4].Value
    if ($x -ceq $y) { return 0 }
    if ($x.Length -eq 0) { return 1 }
    if ($y.Length -eq 0) { return -1 }
    return $null
}

function Get-SwSetupSessionProblem {
    # $null when this session may install or remove, else the message to show.
    switch ([string](Get-SwUninstallSessionType)) {
        'Normal' { return $null }
        'ElevatedNoSplit' { return $null }
        'ElevatedByUac' { return 'Sweepr is installed per user and does not need administrator rights. Open a normal PowerShell window and run this again. Nothing was changed.' }
        default { return 'Sweepr could not determine whether this session is elevated. Nothing was changed.' }
    }
}

function Test-SwSetupDryRunVariable {
    # Any value of SWEEPR_DRY_RUN except nothing and 0 asks for no changes.
    $value = ([string]$env:SWEEPR_DRY_RUN).Trim()
    return ($value.Length -gt 0 -and -not [string]::Equals($value, '0', [System.StringComparison]::Ordinal))
}
