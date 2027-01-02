# Sweepr - asks built analyze.exe and status.exe for their JSON documents and checks the answers
#
#   scripts\check-programs.ps1 -Folder <folder with analyze.exe and status.exe>
#
# A build that compiles can still measure nothing or follow a junction. Windows only. The exit code is 0
# when both programs answer as they should.

#Requires -Version 5.1

# No param block: no error of argument binding may decide the exit code, which has to be 1 for a wrong
# call in every shell.
$ErrorActionPreference = 'Stop'
$work = $null
$exitCode = 1
try {
    if ($args.Count -ne 2 -or [string]$args[0] -ne '-Folder') { throw 'Usage: check-programs.ps1 -Folder <folder with analyze.exe and status.exe>' }
    $folder = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath([string]$args[1])
    . ([System.IO.Path]::Combine($PSScriptRoot, 'release-functions.ps1'))

    function Read-SwProgramDocument {
        # The JSON document of a program that ends with exit code 0 and has all the keys.
        param([string]$Name, [string[]]$ArgumentList, [string[]]$Key)

        $program = [System.IO.Path]::Combine($folder, $Name)
        if (-not [System.IO.File]::Exists($program)) { throw "$Name is missing in $folder" }
        # The variable would turn analyze to another folder than the one asked for.
        $run = Invoke-SwBuildTool -FilePath $program -ArgumentList $ArgumentList -WorkingDirectory $folder -Environment @{ SWEEPR_ANALYZE_PATH = $null }
        if ($run.ExitCode -ne 0) { throw "$Name ended with exit code $($run.ExitCode)" }
        $document = ConvertFrom-Json -InputObject $run.Output
        $present = @($document.PSObject.Properties | ForEach-Object { $_.Name })
        foreach ($wanted in $Key) {
            if ($present -cnotcontains $wanted) { throw "${Name}: the key $wanted is missing" }
        }
        return $document
    }

    $status = Read-SwProgramDocument -Name 'status.exe' -ArgumentList '--json' -Key @('collected_at', 'platform', 'uptime_seconds',
        'procs', 'cpu', 'memory', 'disks', 'disk_io', 'network', 'network_total', 'top_processes')
    foreach ($name in 'cpu', 'memory', 'disks') {
        if ($null -eq $status.$name) { throw "status.exe: $name was not measured" }
    }

    # A folder with known sizes and a junction back into it, which must not be counted twice.
    $work = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), 'sweepr-programs-' + [guid]::NewGuid().ToString('N'))
    $inner = [System.IO.Path]::Combine($work, 'folder')
    $null = [System.IO.Directory]::CreateDirectory($inner)
    [System.IO.File]::WriteAllBytes([System.IO.Path]::Combine($inner, 'data.bin'), (New-Object byte[] 2048))
    [System.IO.File]::WriteAllBytes([System.IO.Path]::Combine($work, 'top.bin'), (New-Object byte[] 512))
    $null = New-Item -ItemType Junction -Path ([System.IO.Path]::Combine($work, 'link')) -Value $inner

    $measured = Read-SwProgramDocument -Name 'analyze.exe' -ArgumentList '--json', $work -Key @('scan_status', 'path', 'overview',
        'entries', 'large_files', 'total_size', 'total_online_size', 'total_files')
    $entries = @{}
    foreach ($entry in @($measured.entries)) { $entries[[string]$entry.name] = $entry }
    foreach ($expected in @{ Name = 'folder'; Size = 2048 }, @{ Name = 'top.bin'; Size = 512 }, @{ Name = 'link'; Size = 0 }) {
        $entry = $entries[$expected.Name]
        if ($null -eq $entry) { throw "analyze.exe: the entry $($expected.Name) is missing" }
        if ($null -eq $entry.size -or $entry.size -ne $expected.Size) { throw "analyze.exe: $($expected.Name) has the size '$($entry.size)', not $($expected.Size)" }
    }
    if ($entries['link'].is_link -ne $true) { throw 'analyze.exe: the junction is not marked as a link' }
    if ($measured.total_size -ne 2560) { throw "analyze.exe: the total size is '$($measured.total_size)', not 2560" }

    Write-Host "The programs in $folder answer as expected."
    $exitCode = 0
}
catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
}
finally {
    # Only what was made here, one by one: the junction goes first and as a link, so nothing is followed.
    if ($work) {
        foreach ($relative in 'link', 'folder/data.bin', 'top.bin', 'folder', '') {
            $path = [System.IO.Path]::Combine($work, $relative)
            try {
                if ([System.IO.Directory]::Exists($path)) { [System.IO.Directory]::Delete($path, $false) }
                elseif ([System.IO.File]::Exists($path)) { [System.IO.File]::Delete($path) }
            }
            catch { Write-Host "Left behind: $path" }
        }
    }
}
exit $exitCode
