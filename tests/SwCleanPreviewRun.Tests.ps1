# Sweepr - tests for a whole preview run of bin\clean.ps1 as its own process, with the real sections and
# an empty user profile of its own.
#
# The child gets a new environment: only what the system needs to start it, and folders in $TestDrive for
# every user and program folder. No variable of the real profile reaches it. The run is a preview only.
#
# Platform notes:
#   - Tests marked [W] need the Windows file API and are skipped elsewhere: without it no file is
#     offered for removal, so the preview names none.

BeforeDiscovery {
    $script:IsWindowsHost = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:IsWin = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
    $script:Pwsh = (Get-Process -Id $PID).Path

    function script:New-Dir([string]$Path) {
        [void][System.IO.Directory]::CreateDirectory($Path)
        return $Path
    }
    function script:New-TestFile([string]$Path, [string]$Text, [int]$AgeDays) {
        [System.IO.File]::WriteAllText($Path, $Text, [System.Text.Encoding]::ASCII)
        $time = (Get-Date).AddDays(-$AgeDays)
        if ($script:IsWin) { [System.IO.File]::SetCreationTime($Path, $time) }
        [System.IO.File]::SetLastWriteTime($Path, $time)
        return $Path
    }
    function script:Get-ChildStderr([string]$Text) {
        if ([string]::IsNullOrEmpty($Text)) { return '' }
        $clean = [regex]::Replace($Text, '(?s)<Obj S="progress".*?</Obj>', '')
        $clean = [regex]::Replace($clean, '<Objs[^>]*>|</Objs>|#< CLIXML', '')
        return $clean.Trim()
    }

    # Runs the script in a child whose environment is built from nothing.
    function script:Invoke-CleanPreview([string]$Work) {
        $userProfile = New-Dir (Join-Path $Work 'profile')
        $appData = New-Dir (Join-Path $userProfile 'AppData')
        $local = New-Dir (Join-Path $appData 'Local')
        $roaming = New-Dir (Join-Path $appData 'Roaming')
        $temp = New-Dir (Join-Path $local 'Temp')
        $programData = New-Dir (Join-Path $Work 'programdata')
        $programFiles = New-Dir (Join-Path $Work 'programfiles')
        $public = New-Dir (Join-Path $Work 'public')
        $data = New-Dir (Join-Path $Work 'data')

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:Pwsh
        $psi.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' +
            [System.IO.Path]::Combine($script:RepoRoot, 'bin', 'clean.ps1') + '" -DryRun'
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardInput = $true
        $psi.WorkingDirectory = $Work

        $kept = @{}
        foreach ($name in 'SystemRoot', 'windir', 'SystemDrive', 'ComSpec', 'PATHEXT', 'OS', 'NUMBER_OF_PROCESSORS', 'PROCESSOR_ARCHITECTURE') {
            $value = [System.Environment]::GetEnvironmentVariable($name)
            if ($value) { $kept[$name] = $value }
        }
        $psi.EnvironmentVariables.Clear()
        foreach ($name in $kept.Keys) { $psi.EnvironmentVariables[$name] = $kept[$name] }

        $searchPath = New-Dir (Join-Path $Work 'path')
        if ($script:IsWin) { $searchPath = [System.Environment]::SystemDirectory }
        $set = @{
            PATH                = $searchPath
            USERPROFILE         = $userProfile
            HOME                = $userProfile
            LOCALAPPDATA        = $local
            APPDATA             = $roaming
            TEMP                = $temp
            TMP                 = $temp
            TMPDIR              = $temp
            PROGRAMDATA         = $programData
            ALLUSERSPROFILE     = $programData
            PUBLIC              = $public
            ProgramFiles        = $programFiles
            'ProgramFiles(x86)' = $programFiles
            ProgramW6432        = $programFiles
            SWEEPR_DATA_DIR     = $data
            SWEEPR_NO_OPLOG     = '1'
        }
        if ($script:IsWin) {
            $set['HOMEDRIVE'] = [System.IO.Path]::GetPathRoot($userProfile).TrimEnd('\')
            $set['HOMEPATH'] = $userProfile.Substring($set['HOMEDRIVE'].Length)
        }
        foreach ($name in $set.Keys) { $psi.EnvironmentVariables[$name] = [string]$set[$name] }

        $old = New-TestFile (Join-Path $temp 'old-contoso.tmp') 'old temporary file' 40
        $fresh = New-TestFile (Join-Path $temp 'fresh-contoso.tmp') 'fresh temporary file' 0

        $process = [System.Diagnostics.Process]::Start($psi)
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(180000)) { $process.Kill(); throw 'child PowerShell timed out' }

        $listFile = [System.IO.Path]::Combine($data, 'config', 'clean-list.txt')
        $list = @()
        if ([System.IO.File]::Exists($listFile)) { $list = @([System.IO.File]::ReadAllLines($listFile)) }
        return [pscustomobject]@{
            ExitCode = $process.ExitCode
            Out      = $stdout.Result
            Err      = (Get-ChildStderr $stderr.Result)
            ListFile = $listFile
            List     = $list
            Old      = $old
            Fresh    = $fresh
        }
    }

    $script:Work = New-Dir (Join-Path $TestDrive 'preview')
    $script:Run = Invoke-CleanPreview $script:Work
    # The paths the list names: every line that is neither empty nor a comment.
    $script:Listed = @($script:Run.List | Where-Object { $_.Trim() -ne '' -and -not $_.StartsWith('#') } |
            ForEach-Object { [System.IO.Path]::GetFullPath($_.Trim()) })
}

Describe 'Clean preview run as its own process' {
    It 'CL-13 exits 0 and writes nothing to the error output' {
        $script:Run.Err | Should -BeExactly ''
        $script:Run.ExitCode | Should -Be 0
    }

    It 'K-4 ends with the heading of a preview' {
        $script:Run.Out | Should -Match 'Dry run complete - no changes made'
    }

    It 'CL-3 leaves the old temporary file and its content in place' {
        [System.IO.File]::Exists($script:Run.Old) | Should -BeTrue
        [System.IO.File]::ReadAllText($script:Run.Old) | Should -BeExactly 'old temporary file'
        [System.IO.File]::ReadAllText($script:Run.Fresh) | Should -BeExactly 'fresh temporary file'
    }

    It 'CL-9 writes the preview list into the data folder' {
        [System.IO.File]::Exists($script:Run.ListFile) | Should -BeTrue
        $script:Run.List[0] | Should -Match '^# Sweepr Cleanup Preview - '
    }

    It 'CL-9 names the old temporary file in the preview list [W]' -Skip:(-not $script:IsWindowsHost) {
        $old = [System.IO.Path]::GetFullPath($script:Run.Old)
        @($script:Listed | Where-Object { $_ -eq $old }).Count | Should -Be 1
        $script:Run.List | Should -Contain '# User temp files (>7d old)'
    }

    It 'CL-9 names nothing outside the folders of the run and no recent file' {
        $prefix = [System.IO.Path]::GetFullPath($script:Work) + [System.IO.Path]::DirectorySeparatorChar
        @($script:Listed | Where-Object { -not $_.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase) }).Count | Should -Be 0
        @($script:Listed | Where-Object { $_ -eq [System.IO.Path]::GetFullPath($script:Run.Fresh) }).Count | Should -Be 0
    }
}
