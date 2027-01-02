# Sweepr - uninstall inventory: the installed programs, their sizes, the session type, the folders that
# registrations claim and the folders that a removal left behind
#
# Everything here only reads. The one file it writes is the size cache uninstall_sizes.json, which changes
# nothing but the size that is shown and the order of the list.
#
# Loaded by dot-sourcing, by bin\uninstall.ps1 and by removal.ps1. Loading writes nothing, reads nothing
# and creates nothing.
#
# Script variables that callers read or replace (every function reads them at each call):
# SwUninstallRegistryRoots, SwUninstallMeasureSeconds, SwUninstallMeasureTotalSeconds and
# SwUninstallContentSeconds.

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. ([System.IO.Path]::Combine($PSScriptRoot, '..', 'core', 'base.ps1'))
. ([System.IO.Path]::Combine($PSScriptRoot, '..', 'core', 'log.ps1'))
. ([System.IO.Path]::Combine($PSScriptRoot, '..', 'core', 'health.ps1'))

$script:SwUninstallRegistryRoots = @(
    'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    'HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
    'HKEY_CURRENT_USER\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    'HKEY_CURRENT_USER\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
)
$script:SwUninstallMeasureSeconds = 15
$script:SwUninstallMeasureTotalSeconds = 60
$script:SwUninstallContentSeconds = 2

# Control characters, zero width space, direction marks and the byte order mark: text that holds one of
# them can rewrite the console or look like another text.
$script:SwUninstallHiddenText = '[\x00-\x1F\x7F-\x9F\u200B\u202A-\u202E\u2066-\u2069\uFEFF]'

# Windows parts, Edge and WebView2, runtimes and drivers. They are never offered.
$script:SwUninstallProtectedNames = @(
    'Microsoft Windows', 'Windows Feature Experience Pack', 'Windows Security', 'Microsoft Update Health Tools',
    'Microsoft Edge', 'Microsoft Edge WebView2*', 'Microsoft Edge Update',
    'Microsoft Visual C++ *', 'Microsoft .NET *', '.NET Desktop Runtime*', 'Microsoft Windows Desktop Runtime*',
    'Microsoft ASP.NET Core*', '*Windows App Runtime*', '*WinAppRuntime*',
    'NVIDIA Graphics Driver*', 'NVIDIA Grafiktreiber*', 'AMD Software*', 'AMD*Treiber*', 'Intel*Driver*',
    'Intel*Treiber*', 'Intel(R) Chipset Device Software*', 'Intel*Chipset*'
)

# ============================================================================
# Text and path helpers
# ============================================================================

function ConvertTo-SwUninstallText {
    <#
    .SYNOPSIS
        Text from data made safe for the console and the log: hidden characters become spaces.
    #>
    param([string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return '' }
    return [regex]::Replace($Text, $script:SwUninstallHiddenText, ' ')
}

function Get-SwUninstallText {
    # A registry value as trimmed text, or $null when it is missing or empty.
    param($Values, [string]$Name)

    $value = $Values[$Name]
    if ($null -eq $value) { return $null }
    $text = ([string]$value).Trim()
    if ($text.Length -eq 0) { return $null }
    return $text
}

function Get-SwUninstallNumber {
    # A registry value as a number. It may be stored as DWORD or text; anything else counts as 0.
    param($Values, [string]$Name)

    $value = $Values[$Name]
    if ($value -is [int] -or $value -is [long]) { return [long]$value }
    $number = [long]0
    if ([long]::TryParse(([string]$value).Trim(), [ref]$number)) { return $number }
    return [long]0
}

function Get-SwUninstallProperty {
    # A property of an object that may not have it, $null then.
    param($Object, [string]$Name)

    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Get-SwUninstallSegments {
    param([string]$Path)

    if ([string]::IsNullOrEmpty($Path)) { return }
    $Path.Split([char[]]@('\', '/'), [System.StringSplitOptions]::RemoveEmptyEntries)
}

function Test-SwUninstallUnder {
    # True when Path is Folder or lies below it. Whole segments are compared without regard to case.
    param([string]$Path, [string]$Folder)

    $inner = @(Get-SwUninstallSegments -Path $Path)
    $outer = @(Get-SwUninstallSegments -Path $Folder)
    if ($outer.Count -eq 0 -or $inner.Count -lt $outer.Count) { return $false }
    for ($i = 0; $i -lt $outer.Count; $i++) {
        if (-not [string]::Equals($inner[$i], $outer[$i], [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
    }
    return $true
}

function Test-SwUninstallSameFolder {
    param([string]$Left, [string]$Right)

    return ((Test-SwUninstallUnder -Path $Left -Folder $Right) -and (Test-SwUninstallUnder -Path $Right -Folder $Left))
}

function Get-SwUninstallParent {
    # The parent as plain text, so that a Windows path is split the same way on every host.
    param([string]$Path)

    $text = ([string]$Path).TrimEnd([char[]]@('\', '/'))
    $index = [System.Math]::Max($text.LastIndexOf('\'), $text.LastIndexOf('/'))
    if ($index -lt 0) { return '' }
    return $text.Substring(0, $index)
}

function Get-SwUninstallSpellings {
    # A path as written and, when it exists, where the file system really leads: 8.3 names and
    # junctions name one place in two ways.
    param([string]$Path)

    $Path
    if ([System.IO.Directory]::Exists($Path) -or [System.IO.File]::Exists($Path)) {
        $final = Resolve-SwSafePath -Path $Path
        if ($final -and -not [string]::Equals($final, $Path, [System.StringComparison]::OrdinalIgnoreCase)) { $final }
    }
}

function Test-SwUninstallPresent {
    # Directory.Exists also says no for a folder that may not be looked at; only "not found" means that
    # there is none.
    param([string]$Path)

    try {
        [void][System.IO.File]::GetAttributes($Path)
        return $true
    }
    # One clause for both types: as two, Windows PowerShell 5.1 can run the second one for any other error.
    catch [System.IO.FileNotFoundException], [System.IO.DirectoryNotFoundException] { return $false }
    catch { return $true }
}

function Resolve-SwUninstallFolder {
    # The final spelling of a folder, resolved once per report: a PC has hundreds of claimed folders.
    # The report and the ownership query each start with an empty store.
    param([string]$Path)

    if (-not $script:SwUninstallResolved.ContainsKey($Path)) { $script:SwUninstallResolved[$Path] = Resolve-SwSafePath -Path $Path }
    return $script:SwUninstallResolved[$Path]
}

function Get-SwUninstallValidFolder {
    # The folder in one spelling, or $null when it is no local folder that can be named without doubt:
    # no drive, a drive root, empty, "." or ".." segments, or segments that end in a space or a dot
    # (Windows would open another folder).
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    if ([System.IO.Path]::DirectorySeparatorChar -eq '/' -and $Path.StartsWith('/')) {
        $text = $Path.TrimEnd('/')
        if ($text.Length -eq 0) { return $null }
        return $text
    }
    $text = $Path.Replace('/', '\').TrimEnd('\')
    if ($text -notmatch '^[A-Za-z]:\\.') { return $null }
    foreach ($segment in $text.Substring(3).Split('\')) {
        if ($segment.Length -eq 0 -or $segment.EndsWith(' ') -or $segment.EndsWith('.')) { return $null }
    }
    return $text
}

function Expand-SwUninstallMachineText {
    # A text of a machine entry with only the Windows folders written out, with the values of Windows.
    # Other variables stay: a process without administrator rights can set them.
    param([string]$Text)

    foreach ($name in 'SystemRoot', 'windir', 'SystemDrive', 'ProgramFiles', 'ProgramFiles(x86)', 'ProgramW6432',
        'CommonProgramFiles', 'CommonProgramFiles(x86)', 'ProgramData') {
        $marker = '%' + $name + '%'
        if ($Text.IndexOf($marker, [System.StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
        $value = Get-SwUninstallMachineVariable -Name $name
        if ($value) { $Text = [regex]::Replace($Text, [regex]::Escape($marker), $value.Replace('$', '$$'), 'IgnoreCase, CultureInvariant') }
    }
    return $Text
}

function Get-SwUninstallReadings {
    # Both ways to write out a text of the machine, for claims: more of them is the safe side.
    param([string]$Text)

    $process = [System.Environment]::ExpandEnvironmentVariables($Text)
    $process
    $fixed = Expand-SwUninstallMachineText -Text $Text
    if (-not [string]::Equals($fixed, $process, [System.StringComparison]::Ordinal)) { $fixed }
}

function Get-SwUninstallValueText {
    # A registered path value with variables expanded and surrounding quotes removed, or ''.
    param([string]$Value)

    if ([string]::IsNullOrEmpty($Value)) { return '' }
    $text = [System.Environment]::ExpandEnvironmentVariables($Value).Trim()
    if ($text.Length -ge 2 -and $text.StartsWith('"') -and $text.EndsWith('"')) { $text = $text.Substring(1, $text.Length - 2).Trim() }
    return $text
}

function ConvertTo-SwUninstallInstallFolder {
    # InstallLocation as registered, cleaned, or $null when it names no usable folder. Machine: as in
    # Get-SwUninstallIconFile.
    param([string]$Value, [switch]$Machine)

    if ($Machine) {
        $Value = Expand-SwUninstallMachineText -Text $Value
        if ($Value -match '%[^%]+%') { return $null }
    }
    return (Get-SwUninstallValidFolder -Path (Get-SwUninstallValueText -Value $Value))
}

function Get-SwUninstallIconFile {
    # The file that DisplayIcon names, without the icon index and the quotes, or $null. Machine is for an
    # entry under HKEY_LOCAL_MACHINE; a variable that is left over there names nothing.
    param([string]$Value, [switch]$Machine)

    if ([string]::IsNullOrEmpty($Value)) { return $null }
    if ($Machine) {
        $text = (Expand-SwUninstallMachineText -Text $Value).Trim()
        if ($text -match '%[^%]+%') { return $null }
    }
    else { $text = [System.Environment]::ExpandEnvironmentVariables($Value).Trim() }
    if ($text -match '^(.*),\s*-?\d+$') { $text = $Matches[1].Trim() }
    if ($text.Length -ge 2 -and $text.StartsWith('"') -and $text.EndsWith('"')) { $text = $text.Substring(1, $text.Length - 2) }
    if ($text.Length -eq 0) { return $null }
    return $text
}

function Test-SwUninstallProtectedName {
    param([string]$Name)

    foreach ($pattern in $script:SwUninstallProtectedNames) {
        if ($Name -like $pattern) { return $true }
    }
    return $false
}

function Test-SwUninstallLink {
    # True for a link or another reparse point, $false for anything else and for a missing path. Throws
    # when the path cannot be examined.
    param([string]$Path)

    try { return (([System.IO.File]::GetAttributes($Path) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) }
    catch [System.IO.FileNotFoundException], [System.IO.DirectoryNotFoundException] { return $false }
}

# ============================================================================
# Registry, services and store
# ============================================================================

function Split-SwUninstallKeyPath {
    # Hive and path of a key text as Read-SwRegistryKey takes them, or $null.
    param([string]$KeyPath)

    if ($KeyPath -match '^HKEY_LOCAL_MACHINE\\(.+)$') { return [pscustomobject]@{ Hive = 'LocalMachine'; Path = $Matches[1] } }
    if ($KeyPath -match '^HKEY_CURRENT_USER\\(.+)$') { return [pscustomobject]@{ Hive = 'CurrentUser'; Path = $Matches[1] } }
    return $null
}

function Read-SwUninstallUsersKey {
    # Like Read-SwRegistryKey for a key below HKEY_USERS, which that function does not open.
    param([string]$Path)

    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::Users, [Microsoft.Win32.RegistryView]::Default)
    try {
        $key = $base.OpenSubKey($Path)
        if ($null -eq $key) { return $null }
        try {
            $values = @(foreach ($name in $key.GetValueNames()) {
                    [pscustomobject]@{ Name = [string]$name; Data = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames) }
                })
            return [pscustomobject]@{ Values = $values; SubKeyNames = [string[]]@($key.GetSubKeyNames()) }
        }
        finally { $key.Dispose() }
    }
    finally { $base.Dispose() }
}

function Read-SwUninstallHiveKey {
    param([string]$KeyPath)

    if ($KeyPath.StartsWith('HKEY_USERS\')) { return (Read-SwUninstallUsersKey -Path $KeyPath.Substring(11)) }
    $location = Split-SwUninstallKeyPath -KeyPath $KeyPath
    if ($null -eq $location) { throw ('unknown registry root: ' + $KeyPath) }
    return (Read-SwRegistryKey -Hive $location.Hive -Path $location.Path)
}

function Get-SwUninstallKeyEntries {
    # The entries below the given Uninstall keys. An unreadable key is left out and makes the result
    # incomplete; a missing root is empty.
    param([string[]]$Roots)

    $entries = [System.Collections.Generic.List[object]]::new()
    $seen = @{}
    $complete = $true
    $rootsRead = 0
    foreach ($root in @($Roots)) {
        try { $key = Read-SwUninstallHiveKey -KeyPath $root }
        catch { $complete = $false; continue }
        if ($null -eq $key) { continue }
        $rootsRead++
        $names = [string[]]@($key.SubKeyNames)
        [System.Array]::Sort($names, [System.StringComparer]::Ordinal)
        foreach ($name in $names) {
            $path = $root + '\' + $name
            if ($seen.ContainsKey($path)) { continue }
            try { $child = Read-SwUninstallHiveKey -KeyPath $path }
            catch { $complete = $false; continue }
            if ($null -eq $child) { continue }
            $values = @{}
            foreach ($value in @($child.Values)) { $values[[string]$value.Name] = $value.Data }
            $seen[$path] = $true
            $entries.Add([pscustomobject]@{ KeyPath = $path; KeyName = $name; Values = $values })
        }
    }
    return [pscustomobject]@{ Entries = $entries.ToArray(); Complete = $complete; RootsRead = $rootsRead }
}

function Get-SwUninstallRegistryEntries {
    <#
    .SYNOPSIS
        The entries of the Uninstall keys of this machine and the current user, values unexpanded.
    #>
    return (Get-SwUninstallKeyEntries -Roots @($script:SwUninstallRegistryRoots))
}

function Get-SwUninstallOtherUserEntries {
    <#
    .SYNOPSIS
        The Uninstall entries of the other users whose registry is loaded.
    #>
    $roots = [System.Collections.Generic.List[string]]::new()
    $complete = $true
    try {
        $own = [string][System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::Users, [Microsoft.Win32.RegistryView]::Default)
        try {
            foreach ($sid in $base.GetSubKeyNames()) {
                if ($sid -notmatch '^S-1-5-21-[\d-]+$' -or $sid -eq $own) { continue }
                $roots.Add('HKEY_USERS\' + $sid + '\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')
                $roots.Add('HKEY_USERS\' + $sid + '\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')
            }
        }
        finally { $base.Dispose() }
    }
    catch {
        Write-SwDebug ('the registry of other users cannot be listed: ' + $_.Exception.Message)
        $complete = $false
    }
    $result = Get-SwUninstallKeyEntries -Roots $roots.ToArray()
    if (-not $complete) { $result.Complete = $false }
    return $result
}

function Get-SwUninstallServicePaths {
    <#
    .SYNOPSIS
        Name and image path of every service whose key can be read.
    #>
    $root = 'SYSTEM\CurrentControlSet\Services'
    $services = Read-SwRegistryKey -Hive 'LocalMachine' -Path $root
    if ($null -eq $services) { return }
    foreach ($name in @($services.SubKeyNames)) {
        try { $key = Read-SwRegistryKey -Hive 'LocalMachine' -Path ($root + '\' + $name) }
        catch { continue }
        if ($null -eq $key) { continue }
        foreach ($value in @($key.Values)) {
            if ($value.Name -eq 'ImagePath') { [pscustomobject]@{ Name = [string]$name; ImagePath = [string]$value.Data } }
        }
    }
}

function Get-SwUninstallStorePackages {
    <#
    .SYNOPSIS
        The packages of the current user. Complete is $false when they cannot be listed.
    #>
    try { $packages = @(Get-AppxPackage -ErrorAction Stop) }
    catch {
        Write-SwDebug ('the store packages cannot be listed: ' + $_.Exception.Message)
        return [pscustomobject]@{ Packages = @(); Complete = $false }
    }
    return [pscustomobject]@{ Packages = $packages; Complete = $true }
}

function Get-SwUninstallManifest {
    param([string]$PackageFullName)

    try { return (Get-AppxPackageManifest -Package $PackageFullName -ErrorAction Stop) }
    catch {
        Write-SwDebug ('the manifest cannot be read: ' + $PackageFullName)
        return $null
    }
}

function Get-SwUninstallManifestText {
    # The text of a manifest property, matched by local name so that namespace prefixes do not matter.
    param($Manifest, [string]$Name)

    if ($null -eq $Manifest) { return $null }
    $node = $Manifest.SelectSingleNode("/*[local-name()='Package']/*[local-name()='Properties']/*[local-name()='" + $Name + "']")
    if ($null -eq $node) { return $null }
    $text = ([string]$node.InnerText).Trim()
    if ($text.Length -eq 0) { return $null }
    return $text
}

function Get-SwUninstallPackageClass {
    # Hidden (no program), Protected (counted, never offered) or Offered.
    param($Package, $Manifest, [string[]]$HostPaths, [string]$WindowsFolder)

    $name = [string](Get-SwUninstallProperty -Object $Package -Name 'Name')
    if ($name.Length -eq 0) { return 'Hidden' }
    foreach ($flag in 'IsFramework', 'IsResourcePackage', 'IsBundle') {
        if ([string](Get-SwUninstallProperty -Object $Package -Name $flag) -eq 'True') { return 'Hidden' }
    }
    # A package with external content belongs to a desktop program.
    $external = Get-SwUninstallManifestText -Manifest $Manifest -Name 'AllowExternalContent'
    if ($external -eq 'true' -or $external -eq '1') { return 'Hidden' }

    if ([string](Get-SwUninstallProperty -Object $Package -Name 'SignatureKind') -eq 'System') { return 'Protected' }
    if ([string](Get-SwUninstallProperty -Object $Package -Name 'NonRemovable') -eq 'True') { return 'Protected' }
    if ($name -like 'Microsoft.Windows.*' -or $name -like 'Microsoft.MicrosoftEdge*' -or $name -like 'Microsoft.LanguageExperiencePack*') { return 'Protected' }
    if ($name -in 'Microsoft.WindowsStore', 'Microsoft.StorePurchaseApp', 'Microsoft.DesktopAppInstaller', 'Microsoft.SecHealthUI',
        'Microsoft.GetHelp', 'Microsoft.XboxGamingOverlay') { return 'Protected' }
    if (Test-SwUninstallProtectedName -Name $name) { return 'Protected' }

    $folder = [string](Get-SwUninstallProperty -Object $Package -Name 'InstallLocation')
    if (Test-SwUninstallUnder -Path $folder -Folder $WindowsFolder) { return 'Protected' }
    foreach ($spelling in @(Get-SwUninstallSpellings -Path $folder)) {
        foreach ($path in @($HostPaths)) {
            if (Test-SwUninstallUnder -Path $path -Folder $spelling) { return 'Protected' }
        }
    }
    if ($env:WT_SESSION -and $name -like 'Microsoft.WindowsTerminal*') { return 'Protected' }
    return 'Offered'
}

function Test-SwUninstallStoreEligibility {
    <#
    .SYNOPSIS
        Whether this exact package may be removed now: Eligible, Gone or Ineligible.
    #>
    param([string]$PackageFullName)

    try {
        $end = $PackageFullName.IndexOf('_')
        if ($end -le 0) { return 'Ineligible' }
        $name = [System.Management.Automation.WildcardPattern]::Escape($PackageFullName.Substring(0, $end))
        $found = @(Get-AppxPackage -Name $name -ErrorAction Stop)
        if ($found.Count -eq 0) { return 'Gone' }
        if ($found.Count -ne 1 -or [string]$found[0].PackageFullName -cne $PackageFullName) { return 'Ineligible' }
        $manifest = Get-SwUninstallManifest -PackageFullName $PackageFullName
        if ($null -eq $manifest) { return 'Ineligible' }
        $windows = Get-SwUninstallParent -Path (Get-SwUninstallSystemFolder)
        $class = Get-SwUninstallPackageClass -Package $found[0] -Manifest $manifest -HostPaths @(Get-SwUninstallHostSpellings) -WindowsFolder $windows
        if ($class -eq 'Offered') { return 'Eligible' }
        return 'Ineligible'
    }
    catch {
        Write-SwDebug ('the package cannot be checked: ' + $_.Exception.Message)
        return 'Ineligible'
    }
}

function Get-SwUninstallEntryState {
    <#
    .SYNOPSIS
        Gone, Present or Unknown for one Uninstall entry.
    #>
    param([string]$KeyPath)

    try {
        $location = Split-SwUninstallKeyPath -KeyPath $KeyPath
        if ($null -eq $location) { return 'Unknown' }
        $key = Read-SwRegistryKey -Hive $location.Hive -Path $location.Path
        if ($null -eq $key) {
            # A missing key says something only while the Uninstall key above it can be read.
            $parent = Read-SwRegistryKey -Hive $location.Hive -Path (Get-SwUninstallParent -Path $location.Path)
            if ($null -eq $parent) { return 'Unknown' }
            return 'Gone'
        }
        $values = @{}
        foreach ($value in @($key.Values)) { $values[[string]$value.Name] = $value.Data }
        if ($null -eq (Get-SwUninstallText -Values $values -Name 'DisplayName')) { return 'Gone' }
        if ($null -eq (Get-SwUninstallText -Values $values -Name 'UninstallString') -and
            $null -eq (Get-SwUninstallText -Values $values -Name 'QuietUninstallString')) { return 'Gone' }
        return 'Present'
    }
    catch {
        Write-SwDebug ('the entry cannot be read: ' + $_.Exception.Message)
        return 'Unknown'
    }
}

# ============================================================================
# Session, processes and environment
# ============================================================================

function Get-SwUninstallTokenInfo {
    <#
    .SYNOPSIS
        Elevation type of the process token (1 default, 2 full, 3 limited) and whether the administrator
        role is active. Throws when it cannot be determined.
    #>
    if (-not ('SwUninstallTokenNative' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class SwUninstallTokenNative {
    [DllImport("advapi32.dll", SetLastError = true)]
    public static extern bool GetTokenInformation(IntPtr token, int informationClass, out int information, int length, out int returnLength);
}
'@
    }
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $type = 0
        $length = 0
        # 18 is TokenElevationType.
        if (-not [SwUninstallTokenNative]::GetTokenInformation($identity.Token, 18, [ref]$type, 4, [ref]$length)) {
            throw 'the token cannot be read'
        }
        $principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
        return [pscustomobject]@{
            ElevationType   = [int]$type
            IsAdministrator = [bool]$principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
        }
    }
    finally { $identity.Dispose() }
}

function Get-SwUninstallSessionType {
    <#
    .SYNOPSIS
        Normal, ElevatedByUac, ElevatedNoSplit or Unknown. Never throws.
    #>
    try {
        $token = Get-SwUninstallTokenInfo
        switch ([int]$token.ElevationType) {
            2 { return 'ElevatedByUac' }
            3 { return 'Normal' }
            1 {
                if ($token.IsAdministrator) { return 'ElevatedNoSplit' }
                return 'Normal'
            }
            default { return 'Unknown' }
        }
    }
    catch {
        Write-SwDebug ('the session type cannot be determined: ' + $_.Exception.Message)
        return 'Unknown'
    }
}

function Get-SwUninstallProcessTable {
    <#
    .SYNOPSIS
        All processes with their parents, or $null when the query fails.
    #>
    try {
        foreach ($process in @(Invoke-SwCimQuery -ClassName 'Win32_Process' -TimeoutSeconds 10)) {
            $created = $null
            if ($process.CreationDate -is [datetime]) { $created = $process.CreationDate }
            $path = $null
            if ($process.ExecutablePath) { $path = [string]$process.ExecutablePath }
            [pscustomobject]@{
                ProcessId       = [int]$process.ProcessId
                ParentProcessId = [int]$process.ParentProcessId
                CreationDate    = $created
                Name            = [string]$process.Name
                ExecutablePath  = $path
            }
        }
    }
    catch {
        Write-SwDebug ('the process table cannot be read: ' + $_.Exception.Message)
        return $null
    }
}

function Get-SwUninstallHostPaths {
    <#
    .SYNOPSIS
        The program folder of Sweepr and the program files of this process and its parents: what must
        not be removed while this runs.
    #>
    [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetDirectoryName($PSScriptRoot))
    try {
        $own = [string](Get-Process -Id $PID -ErrorAction Stop).Path
        if ($own) { $own }
    }
    catch { Write-SwDebug ('the own program file is unknown: ' + $_.Exception.Message) }

    $byId = @{}
    foreach ($row in @(Get-SwUninstallProcessTable)) {
        if ($null -ne $row) { $byId[[int]$row.ProcessId] = $row }
    }
    $seen = @{}
    $current = $byId[[int]$PID]
    while ($null -ne $current -and -not $seen.ContainsKey([int]$current.ProcessId)) {
        $seen[[int]$current.ProcessId] = $true
        if ($current.ExecutablePath) { [string]$current.ExecutablePath }
        $current = $byId[[int]$current.ParentProcessId]
    }
}

function Get-SwUninstallHostSpellings {
    # The own program file is listed twice, and a parent may run the same one.
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($path in @(Get-SwUninstallHostPaths)) {
        foreach ($spelling in @(Get-SwUninstallSpellings -Path $path)) {
            if ($seen.Add($spelling)) { $spelling }
        }
    }
}

function Get-SwUninstallSystemFolder {
    return [string][System.Environment]::SystemDirectory
}

function Get-SwUninstallProgramData {
    # The registered ProgramData folder, or nothing. GetFolderPath builds this one folder from variables
    # of the process.
    try {
        $key = Read-SwRegistryKey -Hive 'LocalMachine' -Path 'SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList'
        if ($null -eq $key) { return }
        $found = @($key.Values | Where-Object { $_.Name -eq 'ProgramData' -and $_.Kind -in 'String', 'ExpandString' })
        if ($found.Count -ne 1) { return }
        $text = [string]$found[0].Data
        $marker = '%SystemDrive%'
        $drive = Get-SwUninstallMachineVariable -Name 'SystemDrive'
        if ($drive -and $text.StartsWith($marker, [System.StringComparison]::OrdinalIgnoreCase)) { $text = $drive + $text.Substring($marker.Length) }
        if ($text -match '^[A-Za-z]:\\' -and $text.IndexOf('%') -lt 0) { return $text }
    }
    catch { Write-SwDebug ('the ProgramData folder cannot be read: ' + $_.Exception.Message) }
}

function Get-SwUninstallMachineVariable {
    <#
    .SYNOPSIS
        The folder that a Windows variable stands for, as Windows itself names it, or $null. The process
        environment is not asked: a user can override these variables there.
    #>
    param([string]$Name)

    $value = $null
    switch ($Name) {
        { $_ -in 'SystemRoot', 'windir' } { $value = Get-SwUninstallParent -Path (Get-SwUninstallSystemFolder) }
        'SystemDrive' {
            $segments = @(Get-SwUninstallSegments -Path (Get-SwUninstallSystemFolder))
            if ($segments.Count -gt 0 -and $segments[0] -match '^[A-Za-z]:$') { $value = $segments[0] }
        }
        'ProgramFiles' { $value = [System.Environment]::GetFolderPath('ProgramFiles') }
        'ProgramFiles(x86)' { $value = [System.Environment]::GetFolderPath('ProgramFilesX86') }
        # A 32 bit process is not told where the 64 bit programs lie.
        'ProgramW6432' { if ([System.Environment]::Is64BitProcess) { $value = [System.Environment]::GetFolderPath('ProgramFiles') } }
        'CommonProgramFiles' { $value = [System.Environment]::GetFolderPath('CommonProgramFiles') }
        'CommonProgramFiles(x86)' { $value = [System.Environment]::GetFolderPath('CommonProgramFilesX86') }
        'ProgramData' { $value = Get-SwUninstallProgramData }
    }
    if ([string]::IsNullOrEmpty($value)) { return $null }
    return $value
}

function Test-SwUninstallFixedDrive {
    <#
    .SYNOPSIS
        True when the path really lies on a fixed local drive. Hosts without drive letters give $true.
    #>
    param([string]$Path)

    if ([System.IO.Path]::DirectorySeparatorChar -eq '/') { return $true }
    try {
        $final = Resolve-SwSafePath -Path $Path
        if ($null -eq $final -or $final -notmatch '^[A-Za-z]:\\') { return $false }
        return ([System.IO.DriveInfo]::new($final.Substring(0, 3)).DriveType -eq [System.IO.DriveType]::Fixed)
    }
    catch { return $false }
}

# ============================================================================
# Commands
# ============================================================================

function Split-SwUninstallCommand {
    <#
    .SYNOPSIS
        Program and arguments of a registered command, or $null when it names no program that may be
        started without doubt.
    .DESCRIPTION
        Machine is for the command of an entry under HKEY_LOCAL_MACHINE: a process without administrator
        rights can set variables, so there only the Windows folders are written out, with the values of
        Windows.
    #>
    param([string]$Command, [switch]$Machine)

    if ([string]::IsNullOrWhiteSpace($Command)) { return $null }
    try {
        if ($Machine) { $text = (Expand-SwUninstallMachineText -Text $Command).Trim() }
        else { $text = [System.Environment]::ExpandEnvironmentVariables($Command).Trim() }
        $onHost = [System.IO.Path]::DirectorySeparatorChar -eq '/'
        if ($text.StartsWith('"')) {
            $end = $text.IndexOf('"', 1)
            if ($end -lt 0) { return $null }
            $program = $text.Substring(1, $end - 1)
            $rest = $text.Substring($end + 1)
        }
        elseif ($text -match '^[A-Za-z]:\\' -or ($onHost -and $text.StartsWith('/'))) {
            # Unquoted with spaces: exactly one reading may be an existing file.
            $found = @(for ($i = 1; $i -le $text.Length; $i++) {
                    if ($i -lt $text.Length -and $text[$i] -ne ' ') { continue }
                    $prefix = $text.Substring(0, $i)
                    if ($prefix.EndsWith(' ') -or $prefix.EndsWith('.')) { continue }
                    if ([System.IO.File]::Exists($prefix)) { $prefix }
                })
            if ($found.Count -ne 1) { return $null }
            $program = [string]$found[0]
            $rest = $text.Substring($program.Length)
        }
        else {
            if ($text -notmatch '^(\S+)([\s\S]*)$') { return $null }
            $program = $Matches[1]
            $rest = $Matches[2]
        }
        if ($program.Length -eq 0) { return $null }
        # A variable that is left over would name another program, or another argument, than the one meant.
        if ($Machine -and ($program -match '%[^%]+%' -or
                -not [string]::Equals([System.Environment]::ExpandEnvironmentVariables($rest), $rest, [System.StringComparison]::Ordinal))) { return $null }

        if ($program -notmatch '[\\/:]') {
            # A bare name is taken from the system or the Windows folder only, never from PATH.
            if ([System.IO.Path]::GetExtension($program).Length -eq 0) { $program += '.exe' }
            $system = Get-SwUninstallSystemFolder
            $full = $null
            foreach ($folder in @($system, (Get-SwUninstallParent -Path $system))) {
                if ([string]::IsNullOrEmpty($folder)) { continue }
                $candidate = [System.IO.Path]::Combine($folder, $program)
                if ([System.IO.File]::Exists($candidate)) { $full = $candidate; break }
            }
            if ($null -eq $full) { return $null }
        }
        elseif ($program -match '^[A-Za-z]:\\' -or ($onHost -and $program.StartsWith('/'))) { $full = $program }
        else { return $null }

        if ([System.IO.Path]::GetExtension($full) -notin '.exe', '.com', '.bat', '.cmd') { return $null }
        if (-not [System.IO.File]::Exists($full)) { return $null }
        if (-not (Test-SwUninstallFixedDrive -Path $full)) { return $null }
        return [pscustomobject]@{ FilePath = $full; Arguments = $rest.Trim() }
    }
    catch {
        Write-SwDebug ('the command cannot be read: ' + $_.Exception.Message)
        return $null
    }
}

# ============================================================================
# Sizes
# ============================================================================

function Measure-SwUninstallFolder {
    <#
    .SYNOPSIS
        The sum of the file sizes below a folder. A link, an unreadable entry or the time limit make it
        incomplete; there is never a partial value.
    #>
    param([string]$Path, [double]$TimeoutSeconds)

    $incomplete = [pscustomobject]@{ Complete = $false; Bytes = [long]0 }
    if ([string]::IsNullOrWhiteSpace($Path)) { return $incomplete }
    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $root = [System.IO.DirectoryInfo]::new($Path)
        if (-not $root.Exists -or ($root.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $incomplete }
        $bytes = [long]0
        $pending = [System.Collections.Generic.Stack[object]]::new()
        $pending.Push($root)
        while ($pending.Count -gt 0) {
            foreach ($item in $pending.Pop().EnumerateFileSystemInfos()) {
                if ($timer.Elapsed.TotalSeconds -ge $TimeoutSeconds) { return $incomplete }
                if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $incomplete }
                if ($item -is [System.IO.DirectoryInfo]) { $pending.Push($item) }
                else { $bytes += [long]$item.Length }
            }
        }
        if ($timer.Elapsed.TotalSeconds -ge $TimeoutSeconds) { return $incomplete }
        return [pscustomobject]@{ Complete = $true; Bytes = $bytes }
    }
    catch {
        Write-SwDebug ('the folder cannot be measured: ' + $_.Exception.Message)
        return $incomplete
    }
}

function Get-SwUninstallSizeKey {
    # Id and folder match without regard to case, the version exactly.
    param([string]$Id, [string]$Version, [string]$Path)

    return $Id.ToUpperInvariant() + "`n" + $Version + "`n" + $Path.ToUpperInvariant()
}

function Read-SwUninstallSizeFile {
    # The valid entries of the size file. A file that is missing, foreign or damaged counts as empty.
    try {
        $file = [System.IO.Path]::Combine([string]$script:Config.CachePath, 'uninstall_sizes.json')
        if (-not [System.IO.File]::Exists($file) -or (Test-SwUninstallLink -Path $file)) { return }
        if ([System.IO.FileInfo]::new($file).Length -gt 4MB) { return }
        $text = [System.IO.File]::ReadAllText($file)
        if (-not $text.TrimStart().StartsWith('{')) { return }
        $data = ConvertFrom-Json -InputObject $text
        $schema = Get-SwUninstallProperty -Object $data -Name 'schema'
        if (-not ($schema -is [int] -or $schema -is [long]) -or $schema -ne 1) { return }
        $property = $data.PSObject.Properties['sizes']
        if ($null -eq $property -or $property.Value -isnot [System.Array]) { return }
        foreach ($entry in $property.Value) {
            $id = Get-SwUninstallProperty -Object $entry -Name 'id'
            $version = Get-SwUninstallProperty -Object $entry -Name 'version'
            $path = Get-SwUninstallProperty -Object $entry -Name 'path'
            $bytes = Get-SwUninstallProperty -Object $entry -Name 'bytes'
            if ($id -isnot [string] -or $version -isnot [string] -or $path -isnot [string]) { continue }
            if (-not ($bytes -is [int] -or $bytes -is [long]) -or $bytes -lt 0 -or $bytes -gt 1125899906842624) { continue }
            [pscustomobject]@{ id = $id; version = $version; path = $path; bytes = [long]$bytes }
        }
    }
    catch { Write-SwDebug ('the size file is ignored: ' + $_.Exception.Message) }
}

function Write-SwUninstallSizeFile {
    param([object[]]$Entries)

    try {
        $folder = Get-SwCachePath
        $file = [System.IO.Path]::Combine($folder, 'uninstall_sizes.json')
        # Never write through a link.
        if ((Test-SwUninstallLink -Path $folder) -or (Test-SwUninstallLink -Path $file) -or [System.IO.Directory]::Exists($file)) { return }
        $data = [ordered]@{ schema = 1; sizes = @($Entries | Where-Object { $null -ne $_ }) }
        $text = ConvertTo-Json -InputObject $data -Depth 4 -Compress
        [System.IO.File]::WriteAllText($file, $text, [System.Text.UTF8Encoding]::new($false))
    }
    catch { Write-SwDebug ('the size file cannot be written: ' + $_.Exception.Message) }
}

function Get-SwUninstallMeasuredSize {
    # The size of the install folder of a program from the size file or a measurement within the limits,
    # or $null. State carries the stored sizes, the sizes to store and the time spent measuring.
    param($Program, $State)

    $version = [string]$Program.Version
    $key = Get-SwUninstallSizeKey -Id $Program.Id -Version $version -Path $Program.InstallLocation
    $bytes = $null
    if ($State.Stored.ContainsKey($key)) { $bytes = [long]$State.Stored[$key] }
    else {
        $left = [double]$script:SwUninstallMeasureTotalSeconds - $State.Spent
        if ($left -le 0) { return $null }
        $timer = [System.Diagnostics.Stopwatch]::StartNew()
        $result = Measure-SwUninstallFolder -Path $Program.InstallLocation -TimeoutSeconds ([System.Math]::Min([double]$script:SwUninstallMeasureSeconds, $left))
        $State.Spent += $timer.Elapsed.TotalSeconds
        if ($result.Complete) { $bytes = [long]$result.Bytes }
    }
    if ($null -ne $bytes) {
        $State.Measured.Add([pscustomobject]@{ id = $Program.Id; version = $version; path = $Program.InstallLocation; bytes = $bytes })
    }
    return $bytes
}

# ============================================================================
# Program list
# ============================================================================

function Test-SwUninstallOfferedEntry {
    # Whether an entry that is not protected is a program the user may remove.
    param($Values)

    if ($null -eq (Get-SwUninstallText -Values $Values -Name 'DisplayName')) { return $false }
    if ($null -eq (Get-SwUninstallText -Values $Values -Name 'UninstallString') -and
        $null -eq (Get-SwUninstallText -Values $Values -Name 'QuietUninstallString')) { return $false }
    if ((Get-SwUninstallNumber -Values $Values -Name 'SystemComponent') -ne 0) { return $false }
    if ((Get-SwUninstallNumber -Values $Values -Name 'NoRemove') -ne 0) { return $false }
    if (Test-SwUninstallPatchEntry -Values $Values) { return $false }
    return ([string](Get-SwUninstallText -Values $Values -Name '') -notmatch '^KB\d{6}')
}

function Test-SwUninstallPatchEntry {
    param($Values)

    if ($null -ne (Get-SwUninstallText -Values $Values -Name 'ParentKeyName')) { return $true }
    $release = [string](Get-SwUninstallText -Values $Values -Name 'ReleaseType')
    return ($release -like '*Update*' -or $release -like '*Hotfix*')
}

function Get-SwUninstallEstimatedKilobytes {
    param($Values)

    $value = $Values['EstimatedSize']
    $kilobytes = Get-SwUninstallNumber -Values $Values -Name 'EstimatedSize'
    # A DWORD above 2 GB arrives as a negative number.
    if ($value -is [int] -and $value -lt 0) { $kilobytes += 4294967296 }
    if ($kilobytes -lt 0 -or $kilobytes -gt 1099511627776) { return [long]0 }
    return [long]$kilobytes
}

function ConvertTo-SwUninstallCandidate {
    # The fields of an offered entry that merging and the program object need.
    param($Entry)

    $values = $Entry.Values
    $folder = ConvertTo-SwUninstallInstallFolder -Value (Get-SwUninstallText -Values $values -Name 'InstallLocation') `
        -Machine:($Entry.KeyPath -like 'HKEY_LOCAL_MACHINE\*')
    $kilobytes = Get-SwUninstallEstimatedKilobytes -Values $values
    $score = 0
    if ($null -ne $folder) { $score += 4 }
    if ($kilobytes -ge 1 -and $kilobytes -le 10485760) { $score += 2 }
    return [pscustomobject]@{
        Entry     = $Entry
        IsUser    = $Entry.KeyPath.StartsWith('HKEY_CURRENT_USER\', [System.StringComparison]::OrdinalIgnoreCase)
        Name      = Get-SwUninstallText -Values $values -Name 'DisplayName'
        Version   = Get-SwUninstallText -Values $values -Name 'DisplayVersion'
        Publisher = Get-SwUninstallText -Values $values -Name 'Publisher'
        Command   = Get-SwUninstallText -Values $values -Name 'UninstallString'
        Folder    = $folder
        Kilobytes = $kilobytes
        Score     = $score
    }
}

function Test-SwUninstallFolderConflict {
    param($Left, $Right)

    return ($null -ne $Left.Folder -and $null -ne $Right.Folder -and $Left.Folder -ne $Right.Folder)
}

function Test-SwUninstallSameProgram {
    # Whether two registry entries describe one installation.
    param($Left, $Right)

    if ($Left.IsUser -ne $Right.IsUser) { return $false }
    if (Test-SwUninstallFolderConflict -Left $Left -Right $Right) { return $false }
    if ($null -ne $Left.Folder -and $Left.Folder -eq $Right.Folder -and $Left.Name -eq $Right.Name) { return $true }
    if ($null -ne $Left.Command -and $Left.Command -eq $Right.Command) { return $true }
    return ($null -ne $Left.Version -and $null -ne $Left.Publisher -and
        $Left.Name -eq $Right.Name -and $Left.Version -eq $Right.Version -and $Left.Publisher -eq $Right.Publisher)
}

function Group-SwUninstallCandidates {
    # Each entry joins the first group that has a matching member and no member with another folder.
    # One object per group: the members in the order they were read.
    param([object[]]$Candidates)

    $groups = [System.Collections.Generic.List[object]]::new()
    foreach ($candidate in @($Candidates)) {
        $target = $null
        foreach ($group in $groups) {
            $matching = $false
            $conflict = $false
            foreach ($member in $group.Members) {
                if (Test-SwUninstallFolderConflict -Left $candidate -Right $member) { $conflict = $true; break }
                if (Test-SwUninstallSameProgram -Left $candidate -Right $member) { $matching = $true }
            }
            if ($matching -and -not $conflict) { $target = $group; break }
        }
        if ($null -eq $target) {
            $target = [pscustomobject]@{ Members = [System.Collections.Generic.List[object]]::new() }
            $groups.Add($target)
        }
        $target.Members.Add($candidate)
    }
    return $groups.ToArray()
}

function Test-SwUninstallOwnsFolder {
    # Proof that the folder belongs to the program: a command or the icon of the program itself names an
    # existing file in it. msiexec proves nothing.
    param([object[]]$Members, [string]$Folder)

    if ([string]::IsNullOrEmpty($Folder)) { return $false }
    foreach ($member in @($Members)) {
        $values = $member.Entry.Values
        $files = [System.Collections.Generic.List[string]]::new()
        $machine = $member.Entry.KeyPath -like 'HKEY_LOCAL_MACHINE\*'
        foreach ($name in 'UninstallString', 'QuietUninstallString') {
            $command = Split-SwUninstallCommand -Command (Get-SwUninstallText -Values $values -Name $name) -Machine:$machine
            if ($null -ne $command) { $files.Add($command.FilePath) }
        }
        $icon = Get-SwUninstallIconFile -Value (Get-SwUninstallText -Values $values -Name 'DisplayIcon') -Machine:$machine
        if ($null -ne $icon -and [System.IO.File]::Exists($icon)) { $files.Add($icon) }
        foreach ($file in $files) {
            $leaf = $file.Substring((Get-SwUninstallParent -Path $file).Length).TrimStart([char[]]@('\', '/'))
            if ($leaf -ne 'msiexec.exe' -and (Test-SwUninstallUnder -Path $file -Folder $Folder)) { return $true }
        }
    }
    return $false
}

function Test-SwUninstallHostsSweepr {
    # Whether Sweepr runs from the install folder or the icon folder of one of the entries. HostPaths
    # holds the host paths in all their spellings.
    param([object[]]$Members, [string[]]$HostPaths)

    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($member in @($Members)) {
        $folders = @($member.Folder)
        $icon = Get-SwUninstallIconFile -Value (Get-SwUninstallText -Values $member.Entry.Values -Name 'DisplayIcon') `
            -Machine:($member.Entry.KeyPath -like 'HKEY_LOCAL_MACHINE\*')
        if ($null -ne $icon) { $folders += Get-SwUninstallValidFolder -Path (Get-SwUninstallParent -Path $icon) }
        foreach ($folder in $folders) {
            if ([string]::IsNullOrEmpty($folder) -or -not $seen.Add($folder)) { continue }
            foreach ($spelling in @(Get-SwUninstallSpellings -Path $folder)) {
                # A blocked folder such as the system folder would claim the shell that lies below it.
                if ((Test-SwUninstallFolderName -Path $spelling) -eq 'Blocked') { continue }
                foreach ($path in @($HostPaths)) {
                    if (Test-SwUninstallUnder -Path $path -Folder $spelling) { return $true }
                }
            }
        }
    }
    return $false
}

function Test-SwUninstallRegistration {
    # Whether the entry of a registry program still reads as it did for the list and is still offered.
    param($Program)

    # Ordinal: the culture comparison of -eq passes over zero-width characters.
    $ordinal = [System.StringComparison]::Ordinal
    $found = @((Get-SwUninstallRegistryEntries).Entries |
            Where-Object { [string]::Equals($_.KeyPath, $Program.RegistryKey, [System.StringComparison]::OrdinalIgnoreCase) })
    if ($found.Count -ne 1) { return $false }
    $values = $found[0].Values
    $name = Get-SwUninstallText -Values $values -Name 'DisplayName'
    if (-not [string]::Equals($name, $Program.Name, $ordinal) -or (Test-SwUninstallProtectedName -Name $name) -or -not (Test-SwUninstallOfferedEntry -Values $values)) { return $false }
    foreach ($field in 'UninstallString', 'QuietUninstallString') {
        if (-not [string]::Equals((Get-SwUninstallText -Values $values -Name $field), $Program.$field, $ordinal)) { return $false }
    }
    $folder = ConvertTo-SwUninstallInstallFolder -Value (Get-SwUninstallText -Values $values -Name 'InstallLocation') `
        -Machine:($found[0].KeyPath -like 'HKEY_LOCAL_MACHINE\*')
    if (-not [string]::Equals($folder, $Program.InstallLocation, $ordinal)) { return $false }
    if (((Get-SwUninstallNumber -Values $values -Name 'WindowsInstaller') -ne 0) -ne $Program.WindowsInstaller) { return $false }
    $member = ConvertTo-SwUninstallCandidate -Entry $found[0]
    return (-not (Test-SwUninstallHostsSweepr -Members @($member) -HostPaths @(Get-SwUninstallHostSpellings)))
}

function Get-SwUninstallInventory {
    <#
    .SYNOPSIS
        The programs that can be offered, read fresh from the registry and the store.
    #>
    param([switch]$Rescan, [switch]$NoCacheWrite)

    $sessionType = Get-SwUninstallSessionType
    $registry = Get-SwUninstallRegistryEntries
    $store = Get-SwUninstallStorePackages
    $hostPaths = [string[]]@(Get-SwUninstallHostSpellings)
    $windows = Get-SwUninstallParent -Path (Get-SwUninstallSystemFolder)
    $programs = [System.Collections.Generic.List[object]]::new()
    $protected = @{}
    $excluded = 0

    $candidates = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in @($registry.Entries)) {
        $name = Get-SwUninstallText -Values $entry.Values -Name 'DisplayName'
        if ($null -eq $name) { continue }
        if (Test-SwUninstallProtectedName -Name $name) {
            $protected[$name + "`n" + (Get-SwUninstallText -Values $entry.Values -Name 'DisplayVersion')] = $true
            continue
        }
        if (Test-SwUninstallOfferedEntry -Values $entry.Values) { $candidates.Add((ConvertTo-SwUninstallCandidate -Entry $entry)) }
    }

    foreach ($group in @(Group-SwUninstallCandidates -Candidates $candidates.ToArray())) {
        $members = $group.Members.ToArray()
        if (Test-SwUninstallHostsSweepr -Members $members -HostPaths $hostPaths) { $excluded++; continue }
        $winner = $members[0]
        foreach ($member in $members) { if ($member.Score -gt $winner.Score) { $winner = $member } }
        $values = $winner.Entry.Values
        $selectable = -not ($winner.IsUser -and $sessionType -in 'ElevatedByUac', 'Unknown')
        $programs.Add([pscustomobject]@{
                Id                   = 'registry:' + $winner.Entry.KeyPath
                Name                 = $winner.Name
                Version              = $winner.Version
                Publisher            = $winner.Publisher
                PublisherDisplay     = $null
                Source               = 'Registry'
                InstallLocation      = $winner.Folder
                SizeBytes            = $null
                RegistryKey          = $winner.Entry.KeyPath
                KeyName              = $winner.Entry.KeyName
                UninstallString      = $winner.Command
                QuietUninstallString = Get-SwUninstallText -Values $values -Name 'QuietUninstallString'
                WindowsInstaller     = (Get-SwUninstallNumber -Values $values -Name 'WindowsInstaller') -ne 0
                PackageFullName      = $null
                MergedKeys           = [string[]]@($members | ForEach-Object { $_.Entry.KeyPath })
                Selectable           = $selectable
                OwnsFolder           = Test-SwUninstallOwnsFolder -Members $members -Folder $winner.Folder
                EstimatedKilobytes   = $winner.Kilobytes
            })
    }

    foreach ($package in @($store.Packages)) {
        $full = [string](Get-SwUninstallProperty -Object $package -Name 'PackageFullName')
        $manifest = $null
        if ((Get-SwUninstallPackageClass -Package $package -HostPaths $hostPaths -WindowsFolder $windows) -ne 'Hidden') {
            $manifest = Get-SwUninstallManifest -PackageFullName $full
        }
        $class = Get-SwUninstallPackageClass -Package $package -Manifest $manifest -HostPaths $hostPaths -WindowsFolder $windows
        if ($class -eq 'Protected') { $excluded++ }
        if ($class -ne 'Offered') { continue }
        $name = Get-SwUninstallManifestText -Manifest $manifest -Name 'DisplayName'
        if ($null -eq $name -or $name -like 'ms-resource:*') { $name = [string]$package.Name }
        $publisherName = Get-SwUninstallManifestText -Manifest $manifest -Name 'PublisherDisplayName'
        if ($publisherName -like 'ms-resource:*') { $publisherName = $null }
        $version = ([string](Get-SwUninstallProperty -Object $package -Name 'Version')).Trim()
        if ($version.Length -eq 0) { $version = $null }
        $publisher = ([string](Get-SwUninstallProperty -Object $package -Name 'Publisher')).Trim()
        if ($publisher.Length -eq 0) { $publisher = $null }
        $programs.Add([pscustomobject]@{
                Id                   = 'package:' + $full
                Name                 = $name
                Version              = $version
                Publisher            = $publisher
                PublisherDisplay     = $publisherName
                Source               = 'WindowsStore'
                InstallLocation      = ConvertTo-SwUninstallInstallFolder -Value ([string](Get-SwUninstallProperty -Object $package -Name 'InstallLocation'))
                SizeBytes            = $null
                RegistryKey          = $null
                KeyName              = $null
                UninstallString      = $null
                QuietUninstallString = $null
                WindowsInstaller     = $false
                PackageFullName      = $full
                MergedKeys           = [string[]]@()
                Selectable           = $true
                OwnsFolder           = $false
                EstimatedKilobytes   = [long]0
            })
    }

    # Rescan ignores the stored sizes. They are still read when a source is incomplete, so that writing
    # the file does not lose what is known about the programs that could not be listed.
    $old = @()
    if (-not $Rescan -or -not $registry.Complete -or -not $store.Complete) { $old = @(Read-SwUninstallSizeFile) }
    $state = [pscustomobject]@{
        Stored   = [System.Collections.Generic.Dictionary[string, long]]::new([System.StringComparer]::Ordinal)
        Measured = [System.Collections.Generic.List[object]]::new()
        Spent    = [double]0
    }
    if (-not $Rescan) {
        foreach ($entry in $old) { $state.Stored[(Get-SwUninstallSizeKey -Id $entry.id -Version $entry.version -Path $entry.path)] = $entry.bytes }
    }

    foreach ($program in $programs) {
        $measurable = $null -ne $program.InstallLocation
        if ($program.Source -eq 'WindowsStore') {
            if ($measurable) { $program.SizeBytes = Get-SwUninstallMeasuredSize -Program $program -State $state }
            continue
        }
        # A registered size up to 10 GB is taken as it is; above that it is often wrong by a factor.
        $registered = [long]$program.EstimatedKilobytes * 1024
        if ($program.EstimatedKilobytes -gt 0 -and $program.EstimatedKilobytes -le 10485760) {
            $program.SizeBytes = $registered
            continue
        }
        $measured = $null
        if ($measurable -and (Test-SwUninstallFolderName -Path $program.InstallLocation) -ne 'Blocked') {
            $measured = Get-SwUninstallMeasuredSize -Program $program -State $state
        }
        if ($registered -eq 0) { $program.SizeBytes = $measured }
        elseif ($null -ne $measured -and $measured * 10 -le $registered) { $program.SizeBytes = $measured }
        else { $program.SizeBytes = $registered }
    }

    if (-not $NoCacheWrite) {
        $known = @{}
        foreach ($entry in $state.Measured) { $known[[string]$entry.id] = $true }
        foreach ($entry in $old) {
            $unread = ($entry.id -like 'registry:*' -and -not $registry.Complete) -or ($entry.id -like 'package:*' -and -not $store.Complete)
            if ($unread -and -not $known.ContainsKey($entry.id)) { $state.Measured.Add($entry) }
        }
        Write-SwUninstallSizeFile -Entries $state.Measured.ToArray()
    }

    $sorted = [object[]]@($programs | Select-Object -Property * -ExcludeProperty EstimatedKilobytes)
    [System.Array]::Sort($sorted, [System.Comparison[object]] {
            param($a, $b)
            if (($null -eq $a.SizeBytes) -ne ($null -eq $b.SizeBytes)) {
                if ($null -eq $a.SizeBytes) { return 1 }
                return -1
            }
            $order = 0
            if ($null -ne $a.SizeBytes) { $order = ([long]$b.SizeBytes).CompareTo([long]$a.SizeBytes) }
            if ($order -eq 0) { $order = [string]::Compare($a.Name, $b.Name, [System.StringComparison]::OrdinalIgnoreCase) }
            if ($order -eq 0) { $order = [string]::Compare($a.Id, $b.Id, [System.StringComparison]::OrdinalIgnoreCase) }
            return $order
        })

    return [pscustomobject]@{
        Programs         = $sorted
        ProtectedCount   = $protected.Count + $excluded
        RegistryComplete = [bool]$registry.Complete
        StoreComplete    = [bool]$store.Complete
        Available        = -not ($registry.RootsRead -eq 0 -and -not $registry.Complete -and -not $store.Complete)
        SessionType      = $sessionType
    }
}

function ConvertTo-SwUninstallListJson {
    <#
    .SYNOPSIS
        The program list as a JSON array in plain ASCII.
    #>
    param([object[]]$Programs)

    $items = @(foreach ($program in @($Programs | Where-Object { $null -ne $_ })) {
            $size = 'Unknown'
            if ($null -ne $program.SizeBytes) { $size = [string](Format-SwByteSize -Bytes $program.SizeBytes) }
            $item = [ordered]@{
                name       = [string]$program.Name
                id         = [string]$program.Id
                source     = [string]$program.Source
                version    = $program.Version
                publisher  = $program.Publisher
                path       = [string]$program.InstallLocation
                size       = $size
                size_bytes = $program.SizeBytes
                selectable = [bool]$program.Selectable
            }
            ConvertTo-Json -InputObject $item -Compress
        })
    # \uXXXX for everything else, so that no console code page can change a name.
    return [regex]::Replace('[' + ($items -join ',') + ']', '[^\x00-\x7E]', { param($match) '\u{0:x4}' -f [int][char]$match.Value })
}

# ============================================================================
# Folders
# ============================================================================

function Get-SwUninstallUserFolders {
    <#
    .SYNOPSIS
        The folders that hold the files of the user, redirected ones included.
    #>
    $profileRoot = Get-SwBaseProfileRoot
    if ($profileRoot) { [System.IO.Path]::Combine($profileRoot, 'Downloads') }
    foreach ($special in 'MyDocuments', 'DesktopDirectory', 'MyPictures', 'MyMusic', 'MyVideos') {
        $folder = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]$special)
        if ($folder) { $folder }
    }
    foreach ($name in 'OneDrive', 'OneDriveConsumer', 'OneDriveCommercial') {
        $folder = [System.Environment]::GetEnvironmentVariable($name)
        if ($folder) { $folder }
    }
    try {
        $key = Read-SwRegistryKey -Hive 'CurrentUser' -Path 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
        if ($null -ne $key) {
            foreach ($value in @($key.Values)) {
                if ($value.Name -eq '{374DE290-123F-4565-9164-39C4925E467B}') { [System.Environment]::ExpandEnvironmentVariables([string]$value.Data) }
            }
        }
    }
    catch { Write-SwDebug ('the download folder cannot be read: ' + $_.Exception.Message) }
}

function Test-SwUninstallFolderName {
    <#
    .SYNOPSIS
        Judges a folder by its name alone: Blocked (a collection, system, profile or drive folder),
        Unclear (user data or shared places) or Candidate. The folder is not looked at.
    #>
    param([string]$Path)

    $folder = Get-SwUninstallValidFolder -Path $Path
    if ($null -eq $folder) { return 'Blocked' }
    $parts = @(Get-SwUninstallSegments -Path $folder)
    if ($parts.Count -gt 0 -and $parts[0] -match '^[A-Za-z]:$') { $parts = @($parts | Select-Object -Skip 1) }
    if ($parts.Count -eq 0) { return 'Blocked' }
    $leaf = $parts[$parts.Count - 1]
    # The Windows folder of another installation on any drive is as much a system folder as the running one.
    if ($parts[0] -eq 'Windows') { return 'Blocked' }

    if ($leaf -in 'Program Files', 'Program Files (x86)', 'ProgramData', 'AppData', 'Local', 'LocalLow', 'Roaming', 'Programs', 'Windows',
        'Package Cache', 'Installer', 'Common Files', 'Temp', 'WindowsApps', 'InstallShield Installation Information', 'Uninstall Information',
        'Downloaded Installations', 'Microsoft', 'Microsoft Games', 'Common', 'Clients', 'Downloads', 'Desktop', 'Documents', 'Pictures',
        'Music', 'Videos', 'Internet Explorer', 'Windows NT', 'Windows Defender', 'Windows Mail', 'Windows Media Player',
        'Windows Photo Viewer', 'Reference Assemblies', 'winsxs', 'DirectX', 'DirectXRedist') { return 'Blocked' }
    if (Test-SwUninstallUnder -Path $folder -Folder (Get-SwUninstallParent -Path (Get-SwUninstallSystemFolder))) { return 'Blocked' }
    foreach ($name in 'USERPROFILE', 'PUBLIC', 'APPDATA', 'LOCALAPPDATA', 'ProgramData', 'ProgramFiles', 'ProgramFiles(x86)', 'ProgramW6432',
        'CommonProgramFiles', 'CommonProgramFiles(x86)', 'windir', 'OneDrive', 'OneDriveConsumer', 'OneDriveCommercial') {
        if (Test-SwUninstallSameFolder -Left $folder -Right ([System.Environment]::GetEnvironmentVariable($name))) { return 'Blocked' }
    }
    $userFolders = @(Get-SwUninstallUserFolders)
    foreach ($userFolder in $userFolders) {
        if (Test-SwUninstallSameFolder -Left $folder -Right $userFolder) { return 'Blocked' }
    }
    $profileRoot = [System.Environment]::GetEnvironmentVariable('USERPROFILE')
    if ($parts[0] -eq 'Users') {
        if ($parts.Count -le 2) { return 'Blocked' }
        if (-not (Test-SwUninstallUnder -Path $folder -Folder $profileRoot)) { return 'Blocked' }
        if (Test-SwUninstallUnder -Path $folder -Folder ([System.Environment]::GetEnvironmentVariable('PUBLIC'))) { return 'Blocked' }
    }
    if ($leaf -in 'Favorites', 'Saved Games', 'Contacts', 'Links', 'Searches', '3D Objects' -and
        (Test-SwUninstallSameFolder -Left (Get-SwUninstallParent -Path $folder) -Right $profileRoot)) { return 'Blocked' }

    foreach ($userFolder in $userFolders) {
        if (Test-SwUninstallUnder -Path $folder -Folder $userFolder) { return 'Unclear' }
    }
    if (Test-SwUninstallUnder -Path $folder -Folder ([System.Environment]::GetEnvironmentVariable('ProgramData'))) { return 'Unclear' }
    for ($i = 0; $i -lt $parts.Count; $i++) {
        if ($parts[$i] -eq 'ProgramData') { return 'Unclear' }
        # Only a program below AppData\Local\Programs is installed like any other.
        if ($parts[$i] -eq 'AppData' -and -not ($parts.Count -gt $i + 3 -and $parts[$i + 1] -eq 'Local' -and $parts[$i + 2] -eq 'Programs')) { return 'Unclear' }
        if ($parts[$i] -eq 'steamapps' -and -not ($parts.Count -gt $i + 2 -and $parts[$i + 1] -eq 'common')) { return 'Unclear' }
    }
    return 'Candidate'
}

function Get-SwUninstallTextFolders {
    # Every folder that a command or an image path may mean: each reading of each path in it that exists
    # or ends like a program file.
    param([string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return }
    $pattern = '[A-Za-z]:[\\/]'
    if ([System.IO.Path]::DirectorySeparatorChar -eq '/') { $pattern += '|(?<=^|[\s",=])/' }
    foreach ($match in [regex]::Matches($Text, $pattern)) {
        $start = $match.Index
        $stop = $Text.IndexOf('"', $start)
        if ($stop -lt 0) { $stop = $Text.Length }
        for ($end = $start + 1; $end -le $stop; $end++) {
            if ($end -lt $stop -and $Text[$end] -ne ' ' -and $Text[$end] -ne ',') { continue }
            $candidate = $Text.Substring($start, $end - $start)
            # A second colon means that the reading runs into the next path.
            if ($candidate.Length -gt 2 -and $candidate.IndexOf(':', 2) -ge 0) { continue }
            $folder = $null
            try {
                if ([System.IO.Path]::GetExtension($candidate) -in '.exe', '.com', '.bat', '.cmd', '.dll', '.sys' -or
                    [System.IO.File]::Exists($candidate)) { $folder = Get-SwUninstallParent -Path $candidate }
                elseif ([System.IO.Directory]::Exists($candidate)) { $folder = $candidate }
            }
            catch { $folder = $null }
            $valid = Get-SwUninstallValidFolder -Path $folder
            if ($null -ne $valid) { $valid }
        }
    }
}

function Test-SwUninstallStrayLocation {
    # A location that says something but is no folder that can be compared. A network folder or a drive
    # root is understood and cannot be a program folder here.
    param([string]$Value)

    $location = Get-SwUninstallValueText -Value $Value
    return ($location.Length -gt 0 -and $null -eq (Get-SwUninstallValidFolder -Path $location) -and $location -notmatch '^([\\/]{2}|[A-Za-z]:[\\/]*$|/+$)')
}

function New-SwUninstallClaim {
    # What one registration claims: its texts and the folders, without the blocked ones. An existing
    # folder stands there in both spellings; Complete, where given, turns $false when the final one
    # cannot be told.
    param([string]$KeyPath, [string[]]$Texts, [string[]]$Folders, [ref]$Complete)

    $all = @($Folders) + @(foreach ($text in @($Texts)) { Get-SwUninstallTextFolders -Text $text })
    $kept = @(foreach ($folder in @($all | Where-Object { $_ } | Select-Object -Unique)) {
            $spellings = @($folder)
            $final = Resolve-SwUninstallFolder -Path $folder
            if ($null -eq $final) {
                if ($null -ne $Complete -and (Test-SwUninstallPresent -Path $folder) -and
                    (Test-SwUninstallFolderName -Path $folder) -ne 'Blocked') { $Complete.Value = $false }
            }
            elseif ($final -ne $folder -and [System.IO.Directory]::Exists($folder)) { $spellings += $final }
            $spellings | Where-Object { (Test-SwUninstallFolderName -Path $_) -ne 'Blocked' }
        })
    return [pscustomobject]@{ KeyPath = $KeyPath; Texts = [string[]]@($Texts); Folders = [string[]]@($kept | Select-Object -Unique) }
}

function Get-SwUninstallOwnership {
    <#
    .SYNOPSIS
        Which folders the registrations of all users, the packages and the services claim.
    #>
    $script:SwUninstallResolved = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $complete = $true
    $unknown = $false
    $claims = [System.Collections.Generic.List[object]]::new()

    $entries = [System.Collections.Generic.List[object]]::new()
    foreach ($source in @((Get-SwUninstallRegistryEntries), (Get-SwUninstallOtherUserEntries))) {
        if (-not $source.Complete) { $complete = $false }
        foreach ($entry in @($source.Entries)) { $entries.Add($entry) }
    }
    foreach ($entry in $entries) {
        $values = $entry.Values
        $machine = $entry.KeyPath -like 'HKEY_LOCAL_MACHINE\*'
        $texts = @(foreach ($name in 'UninstallString', 'QuietUninstallString', 'DisplayIcon') {
                $text = Get-SwUninstallText -Values $values -Name $name
                if ($null -eq $text) { continue }
                if ($machine) { Get-SwUninstallReadings -Text $text }
                else { [System.Environment]::ExpandEnvironmentVariables($text) }
            })
        $location = Get-SwUninstallText -Values $values -Name 'InstallLocation'
        if (Test-SwUninstallStrayLocation -Value $location) { $complete = $false }
        $folders = @(ConvertTo-SwUninstallInstallFolder -Value $location)
        if ($machine) { $folders += ConvertTo-SwUninstallInstallFolder -Value (Expand-SwUninstallMachineText -Text $location) }
        $claim = New-SwUninstallClaim -KeyPath $entry.KeyPath -Texts $texts -Folders $folders -Complete ([ref]$complete)
        $claims.Add($claim)
        $name = Get-SwUninstallText -Values $values -Name 'DisplayName'
        if ($claim.Folders.Count -eq 0 -and $null -ne $name -and
            -not (Test-SwUninstallProtectedName -Name $name) -and -not (Test-SwUninstallPatchEntry -Values $values)) { $unknown = $true }
    }

    $store = Get-SwUninstallStorePackages
    if (-not $store.Complete) { $complete = $false }
    foreach ($package in @($store.Packages)) {
        $location = [string](Get-SwUninstallProperty -Object $package -Name 'InstallLocation')
        if (Test-SwUninstallStrayLocation -Value $location) { $complete = $false }
        $folder = ConvertTo-SwUninstallInstallFolder -Value $location
        $full = [string](Get-SwUninstallProperty -Object $package -Name 'PackageFullName')
        # Windows registers this folder in its full spelling and may never let it be resolved.
        $claims.Add((New-SwUninstallClaim -KeyPath ('package:' + $full) -Texts @() -Folders @($folder)))
    }

    try {
        foreach ($service in @(Get-SwUninstallServicePaths)) {
            if ($null -eq $service) { continue }
            $images = @(Get-SwUninstallReadings -Text ([string]$service.ImagePath))
            $claims.Add((New-SwUninstallClaim -KeyPath ('service:' + $service.Name) -Texts $images -Folders @() -Complete ([ref]$complete)))
        }
    }
    catch {
        Write-SwDebug ('the services cannot be read: ' + $_.Exception.Message)
        $complete = $false
    }

    return [pscustomobject]@{ Complete = $complete; HasUnknownLocation = $unknown; Entries = $claims.ToArray() }
}

function Get-SwUninstallFolderContent {
    # A bounded walk through a left folder. Cleared is $false when anything speaks against it or it could
    # not be read completely; HasPrograms tells of program files other than the uninstaller.
    param([string]$Folder)

    $content = [pscustomobject]@{ Cleared = $false; HasPrograms = $false }
    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    $limit = [double]$script:SwUninstallContentSeconds
    $count = 0
    try {
        $pending = [System.Collections.Generic.Queue[object]]::new()
        $pending.Enqueue([System.IO.DirectoryInfo]::new($Folder))
        $top = $true
        while ($pending.Count -gt 0) {
            foreach ($item in $pending.Dequeue().EnumerateFileSystemInfos()) {
                $count++
                if ($count -gt 4096 -or $timer.Elapsed.TotalSeconds -ge $limit) { return $content }
                if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $content }
                if ($item -is [System.IO.DirectoryInfo]) {
                    # Game libraries and saved games.
                    if ($item.Name -in 'roms', 'saves', 'states', 'bios', 'games', 'gog games', 'steamapps') { return $content }
                    $pending.Enqueue($item)
                    continue
                }
                if ($item.Name -like 'goggame-*.info' -or $item.Name -in 'galaxy-2.0.db', 'libraryfolder.vdf') { return $content }
                if ($item.Extension -in '.exe', '.dll', '.sys' -and
                    -not ($top -and ($item.Name -like 'unins*' -or $item.Name -like 'uninst*' -or $item.Name -like 'uninstall*'))) {
                    $content.HasPrograms = $true
                }
            }
            $top = $false
        }
        if ($timer.Elapsed.TotalSeconds -ge $limit) { return $content }
        $content.Cleared = $true
    }
    catch { Write-SwDebug ('the folder cannot be read: ' + $_.Exception.Message) }
    return $content
}

function Test-SwUninstallClaimed {
    # Whether a registration that is not one of the removed ones claims one of the spellings of a folder.
    param($Ownership, [string[]]$Spellings, $OwnKeys)

    foreach ($claim in @($Ownership.Entries)) {
        if ($OwnKeys.ContainsKey([string]$claim.KeyPath)) { continue }
        foreach ($spelling in $Spellings) {
            foreach ($other in @($claim.Folders)) {
                if ((Test-SwUninstallUnder -Path $other -Folder $spelling) -or (Test-SwUninstallUnder -Path $spelling -Folder $other)) { return $true }
            }
            $inside = $spelling.Replace('/', '\').TrimEnd('\') + '\'
            foreach ($text in @($claim.Texts)) {
                if (([string]$text).Replace('/', '\').IndexOf($inside, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
            }
        }
    }
    return $false
}

function Get-SwUninstallFolderReport {
    <#
    .SYNOPSIS
        The install folders that removed programs left behind, each LeftBehind or CheckYourself.
    .DESCRIPTION
        LeftBehind only when every check passes; Reason names the first one that fails. Nothing is
        measured here and nothing is changed.
    #>
    param([object[]]$Outcomes)

    $removed = @(foreach ($outcome in @($Outcomes)) {
            if ($null -eq $outcome -or $null -eq $outcome.Result -or $outcome.Result.Result -notin 'Removed', 'AlreadyRemoved') { continue }
            $program = $outcome.Program
            if ($program.Source -ne 'Registry' -or -not $program.InstallLocation) { continue }
            $present = @(@($program.MergedKeys) | Where-Object { (Get-SwUninstallEntryState -KeyPath $_) -ne 'Gone' })
            if ($present.Count -eq 0 -and @($program.MergedKeys).Count -gt 0) { $outcome }
        })

    $folders = [ordered]@{}
    $ownKeys = @{}
    foreach ($outcome in $removed) {
        foreach ($key in @($outcome.Program.MergedKeys)) { $ownKeys[[string]$key] = $true }
        $folder = [string]$outcome.Program.InstallLocation
        if (-not [System.IO.Directory]::Exists($folder)) { continue }
        if (-not $folders.Contains($folder)) { $folders[$folder] = [System.Collections.Generic.List[object]]::new() }
        $folders[$folder].Add($outcome)
    }
    if ($folders.Count -eq 0) { return }

    $script:SwUninstallResolved = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $ownership = Get-SwUninstallOwnership
    $processes = @(Get-SwUninstallProcessTable | Where-Object { $null -ne $_ })
    $sweepr = @(
        [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetDirectoryName($PSScriptRoot))
        [string]$script:Config.ConfigPath
        [string]$script:Config.CachePath
    )

    foreach ($folder in @($folders.Keys)) {
        $naming = @($folders[$folder])
        $class = Test-SwUninstallFolderName -Path $folder
        $hidden = $folder -match $script:SwUninstallHiddenText
        $fixed = Test-SwUninstallFixedDrive -Path $folder
        try { $link = Test-SwUninstallLink -Path $folder }
        catch { $link = $true }
        $final = Resolve-SwUninstallFolder -Path $folder
        $finalClass = 'Blocked'
        if ($final) { $finalClass = Test-SwUninstallFolderName -Path $final }
        $spellings = [string[]]@(@($folder, $final) | Where-Object { $_ } | Select-Object -Unique)

        $reason = ''
        if ($class -ne 'Candidate') { $reason = 'folder class' }
        elseif ($link -or -not $fixed -or $hidden -or $finalClass -ne 'Candidate') { $reason = 'path not usable' }
        if (-not $reason) {
            foreach ($spelling in $spellings) {
                foreach ($own in $sweepr) {
                    if ($own -and ((Test-SwUninstallUnder -Path $spelling -Folder $own) -or (Test-SwUninstallUnder -Path $own -Folder $spelling))) { $reason = 'sweepr folder' }
                }
            }
        }
        if (-not $reason -and @($naming | Where-Object { $_.Result.RestartNeeded }).Count -gt 0) { $reason = 'restart pending' }
        if (-not $reason -and @($naming | Where-Object { -not $_.Program.OwnsFolder }).Count -gt 0) { $reason = 'ownership not proven' }
        if (-not $reason) {
            foreach ($outcome in @($Outcomes)) {
                $other = [string]$outcome.Program.InstallLocation
                if (-not $other -or (Test-SwUninstallSameFolder -Left $other -Right $folder)) { continue }
                $otherFinal = Resolve-SwUninstallFolder -Path $other
                # Windows may never let the folder of a store package be resolved; it then counts as typed.
                if ($null -eq $otherFinal -and $outcome.Program.Source -ne 'WindowsStore' -and (Test-SwUninstallPresent -Path $other)) {
                    $reason = 'another installation inside or above'
                }
                foreach ($theirs in @(@($other, $otherFinal) | Where-Object { $_ })) {
                    foreach ($spelling in $spellings) {
                        if ((Test-SwUninstallUnder -Path $theirs -Folder $spelling) -or (Test-SwUninstallUnder -Path $spelling -Folder $theirs)) {
                            $reason = 'another installation inside or above'
                        }
                    }
                }
            }
        }
        if (-not $reason -and -not $ownership.Complete) { $reason = 'ownership could not be verified' }
        if (-not $reason -and (Test-SwUninstallClaimed -Ownership $ownership -Spellings $spellings -OwnKeys $ownKeys)) { $reason = 'claimed by another entry' }
        if (-not $reason) {
            $inUse = $processes.Count -eq 0
            foreach ($process in $processes) {
                foreach ($spelling in $spellings) {
                    if ($process.ExecutablePath -and (Test-SwUninstallUnder -Path $process.ExecutablePath -Folder $spelling)) { $inUse = $true }
                }
            }
            if ($inUse) { $reason = 'in use' }
        }
        if (-not $reason) {
            $content = Get-SwUninstallFolderContent -Folder $folder
            if (-not $content.Cleared) { $reason = 'content not cleared' }
            elseif ($ownership.HasUnknownLocation -and $content.HasPrograms) { $reason = 'unknown installations' }
        }

        $status = 'CheckYourself'
        if (-not $reason) { $status = 'LeftBehind' }
        [pscustomobject]@{
            Path                = $folder
            Names               = [string[]]@($naming | ForEach-Object { $_.Program.Name })
            Status              = $status
            Measurable          = [bool]($class -ne 'Blocked' -and $finalClass -ne 'Blocked' -and -not $link -and $fixed -and -not $hidden)
            HasHiddenCharacters = [bool]$hidden
            Reason              = $reason
        }
    }
}
