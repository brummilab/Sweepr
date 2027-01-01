# Sweepr - setup: the entry in the user PATH and the start menu shortcut
#
# Loading defines functions and loads folder.ps1, nothing else.

. ([System.IO.Path]::Combine($PSScriptRoot, 'folder.ps1'))

# Key below HKCU that holds the user PATH, read at every use.
$script:SwSetupEnvironmentKey = 'Environment'

function Get-SwSetupUserPath {
    # The user PATH as stored, variables unexpanded: Value and Kind (String, ExpandString or Missing).
    # Throws when it cannot be read or has another type, so that it is never overwritten.
    $key = Read-SwRegistryKey -Hive 'CurrentUser' -Path $script:SwSetupEnvironmentKey
    $found = @()
    if ($null -ne $key) { $found = @($key.Values | Where-Object { [string]::Equals($_.Name, 'Path', [System.StringComparison]::OrdinalIgnoreCase) }) }
    if ($found.Count -eq 0) { return [pscustomobject]@{ Value = ''; Kind = 'Missing' } }
    if ($found[0].Kind -notin 'String', 'ExpandString') { throw ('the user PATH has the type ' + $found[0].Kind) }
    return [pscustomobject]@{ Value = [string]$found[0].Data; Kind = [string]$found[0].Kind }
}

function Set-SwSetupUserPath {
    # Writes the user PATH with the given registry type. Throws when that fails.
    param(
        [string]$Value,
        [ValidateSet('String', 'ExpandString')][string]$Kind
    )

    $ErrorActionPreference = 'Stop'
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($script:SwSetupEnvironmentKey)
    try { $key.SetValue('Path', $Value, [Microsoft.Win32.RegistryValueKind]$Kind) }
    finally { $key.Dispose() }
}

function Send-SwSetupEnvironmentChange {
    # Tells Windows that environment variables changed, so that new terminals see the new PATH.
    try {
        if ($null -eq ('Sweepr.SetupNative' -as [type])) {
            Add-Type -Namespace 'Sweepr' -Name 'SetupNative' -MemberDefinition '[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessageTimeoutW(IntPtr window, uint message, UIntPtr wParam, string lParam, uint flags, uint timeout, out UIntPtr result);'
        }
        $result = [System.UIntPtr]::Zero
        # WM_SETTINGCHANGE to all windows; a hung one is skipped (SMTO_ABORTIFHUNG) after the timeout.
        $null = [Sweepr.SetupNative]::SendMessageTimeoutW([System.IntPtr]0xFFFF, 0x1A, [System.UIntPtr]::Zero, 'Environment', 2, 5000, [ref]$result)
    }
    catch { Write-SwDebug ('Windows was not told about the new PATH: ' + $_.Exception.Message) }
}

function Test-SwSetupPathEntry {
    # True when a PATH entry names the folder, however it is quoted or written with variables.
    param([string]$Entry, [string]$Folder)

    $text = $Entry.Trim()
    if ($text.Length -gt 1 -and $text.StartsWith('"', [System.StringComparison]::Ordinal) -and $text.EndsWith('"', [System.StringComparison]::Ordinal)) {
        $text = $text.Substring(1, $text.Length - 2)
    }
    $text = [System.Environment]::ExpandEnvironmentVariables($text).TrimEnd('\')
    return [string]::Equals($text, $Folder.TrimEnd('\'), [System.StringComparison]::OrdinalIgnoreCase)
}

function Split-SwSetupPath {
    # The entries of a PATH value. A semicolon between quotes belongs to its entry; a quote without a
    # partner is an ordinary character.
    param([string]$Value)

    return @([regex]::Matches($Value, '(?<![^;])(?:"[^"]*"|[^;])*') | ForEach-Object { $_.Value })
}

function Edit-SwSetupPath {
    # Adds or removes one folder; every other character of the value stays. The value is read right
    # before it is written, so that a change by another program is kept.
    param([string]$Folder, [switch]$Remove)

    # An empty name would match the empty entries of the value.
    if ($Folder.Trim().TrimEnd('\').Length -eq 0) { return 'Failed' }
    try {
        $current = Get-SwSetupUserPath
        $value = [string]$current.Value
        $entries = @(Split-SwSetupPath -Value $value)
        $others = @($entries | Where-Object { -not (Test-SwSetupPathEntry -Entry $_ -Folder $Folder) })
        if ($Remove) {
            if ($others.Count -eq $entries.Count) { return 'Unchanged' }
            $value = $others -join ';'
            $done = 'Removed'
        }
        else {
            if ($others.Count -lt $entries.Count) { return 'Unchanged' }
            # PATH would read it as two folders.
            if ($Folder.Contains(';')) { return 'Failed' }
            if ($value.Length -gt 0 -and -not $value.EndsWith(';', [System.StringComparison]::Ordinal)) { $value += ';' }
            $value += $Folder
            $done = 'Added'
        }
        $kind = [string]$current.Kind
        if ($kind -ceq 'Missing') { $kind = 'ExpandString' }
        Set-SwSetupUserPath -Value $value -Kind $kind
    }
    catch {
        Write-SwDebug ('the user PATH was not changed: ' + $_.Exception.Message)
        return 'Failed'
    }
    Send-SwSetupEnvironmentChange
    return $done
}

function Add-SwSetupPathEntry {
    # Added, Unchanged or Failed.
    param([string]$Folder)

    return Edit-SwSetupPath -Folder $Folder
}

function Remove-SwSetupPathEntry {
    # Removed, Unchanged or Failed.
    param([string]$Folder)

    return Edit-SwSetupPath -Folder $Folder -Remove
}

function Get-SwSetupShortcutPath {
    $programs = Get-SwSetupKnownFolder -Name StartMenuPrograms
    if ($null -ne $programs) { return [System.IO.Path]::Combine($programs, 'Sweepr CLI.lnk') }
}

function Get-SwSetupShortcut {
    # Path, Target and Arguments of the start menu shortcut, or $null. Throws when it cannot be read.
    $path = Get-SwSetupShortcutPath
    if ($null -eq $path -or -not [System.IO.File]::Exists($path)) { return $null }
    $shell = New-Object -ComObject WScript.Shell
    $link = $shell.CreateShortcut($path)
    # A damaged file may load as an empty shortcut instead of failing.
    if (-not $link.TargetPath) { throw "the shortcut names no target: $path" }
    return [pscustomobject]@{ Path = $path; Target = [string]$link.TargetPath; Arguments = [string]$link.Arguments }
}

function Write-SwSetupShortcutFile {
    param([string]$Path, [string]$Target, [string]$Arguments, [string]$WorkingDirectory)

    $shell = New-Object -ComObject WScript.Shell
    $link = $shell.CreateShortcut($Path)
    $link.TargetPath = $Target
    $link.Arguments = $Arguments
    $link.WorkingDirectory = $WorkingDirectory
    $link.Save()
}

function Test-SwSetupOwnShortcut {
    # True when the shortcut starts the program in Folder. The quotes keep a longer path from matching.
    param($Shortcut, [string]$Folder)

    if ($null -eq $Shortcut) { return $false }
    $start = '"' + [System.IO.Path]::Combine($Folder, 'sweepr.ps1') + '"'
    return ([string]$Shortcut.Arguments).IndexOf($start, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
}

function New-SwSetupShortcut {
    # Created, Unchanged or Failed. A shortcut of another folder is left as it is.
    param([Parameter(Mandatory = $true)][string]$Folder)

    try {
        $path = Get-SwSetupShortcutPath
        $system = Get-SwSetupKnownFolder -Name System
        $userProfile = Get-SwSetupKnownFolder -Name Profile
        if ($null -eq $path -or $null -eq $system -or $null -eq $userProfile) { return 'Failed' }
        if (-not (Test-SwSetupUnlinked -Path $path)) { return 'Failed' }
        $arguments = '-NoExit -ExecutionPolicy Bypass -File "' + [System.IO.Path]::Combine($Folder, 'sweepr.ps1') + '"'
        if ([System.IO.File]::Exists($path)) {
            $present = Get-SwSetupShortcut
            if (-not (Test-SwSetupOwnShortcut -Shortcut $present -Folder $Folder)) { return 'Failed' }
            if ([string]::Equals($present.Arguments, $arguments, [System.StringComparison]::OrdinalIgnoreCase)) { return 'Unchanged' }
        }
        $target = [System.IO.Path]::Combine($system, 'WindowsPowerShell', 'v1.0', 'powershell.exe')
        # The profile as working folder, so that the window does not hold the program folder open.
        Write-SwSetupShortcutFile -Path $path -Target $target -Arguments $arguments -WorkingDirectory $userProfile

        # Characters outside the code page of Windows are stored as others: such a shortcut is taken back. The
        # target is not compared, because Windows may spell it differently. A file that cannot be read right
        # after writing may well be correct and stays.
        $written = Get-SwSetupShortcut
        if ($null -eq $written) { return 'Failed' }
        if ([string]::Equals($written.Arguments, $arguments, [System.StringComparison]::OrdinalIgnoreCase)) { return 'Created' }
        Remove-SwSetupEntry -Path $path
        return 'Failed'
    }
    catch {
        Write-SwDebug ('the shortcut was not created: ' + $_.Exception.Message)
        return 'Failed'
    }
}

function Remove-SwSetupShortcut {
    # Removed, Unchanged or Failed. Only a shortcut that starts the program in Folder is removed.
    param([Parameter(Mandatory = $true)][string]$Folder)

    try {
        $path = Get-SwSetupShortcutPath
        if ($null -eq $path) { return 'Unchanged' }
        # Without these folders Windows is not answering as expected: nothing is touched.
        if ($null -eq (Get-SwSetupKnownFolder -Name System) -or $null -eq (Get-SwSetupKnownFolder -Name Profile)) { return 'Failed' }
        if (-not (Test-SwSetupUnlinked -Path $path)) { return 'Failed' }
        if (-not [System.IO.File]::Exists($path)) { return 'Unchanged' }
        if (-not (Test-SwSetupOwnShortcut -Shortcut (Get-SwSetupShortcut) -Folder $Folder)) { return 'Unchanged' }
        Remove-SwSetupEntry -Path $path
        return 'Removed'
    }
    catch {
        Write-SwDebug ('the shortcut was not removed: ' + $_.Exception.Message)
        return 'Failed'
    }
}
