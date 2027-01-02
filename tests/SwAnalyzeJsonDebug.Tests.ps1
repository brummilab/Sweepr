# Sweepr - tests for "sw analyze --json --debug": the output holds only what the program wrote, and the
# notes of the debug session go to the error output.
#
# Method: a fake installation in $TestDrive with the real sweepr.ps1, bin\analyze.ps1 and lib\core,
# except for tui_binaries.ps1, whose stand-in returns a program that prints one line of JSON (a shell
# script on Linux, a .cmd file on Windows). The program is run through the router in both forms of the
# launchers. Nothing real is touched: USERPROFILE and SWEEPR_DATA_DIR point into $TestDrive.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:IsWin = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
    $script:Pwsh = (Get-Process -Id $PID).Path
    $script:Utf8 = New-Object System.Text.UTF8Encoding($false)
    $script:Json = '{"path":"contoso","entries":[]}'

    function script:New-Dir([string]$Path) {
        [void][System.IO.Directory]::CreateDirectory($Path)
        return $Path
    }
    function script:Get-ChildStderr([string]$Text) {
        if ([string]::IsNullOrEmpty($Text)) { return '' }
        $clean = [regex]::Replace($Text, '(?s)<Obj S="progress".*?</Obj>', '')
        $clean = [regex]::Replace($clean, '<Objs[^>]*>|</Objs>|#< CLIXML', '')
        return $clean.Trim()
    }

    function script:New-Program([string]$Dir) {
        if ($script:IsWin) {
            $path = Join-Path $Dir 'prog.cmd'
            [System.IO.File]::WriteAllText($path, "@echo off`r`necho $($script:Json)`r`n", [System.Text.Encoding]::ASCII)
            return $path
        }
        $path = Join-Path $Dir 'prog'
        [System.IO.File]::WriteAllText($path, "#!/bin/sh`nprintf '%s\n' '$($script:Json)'`n", $script:Utf8)
        & chmod 755 $path
        return $path
    }

    function script:New-Install {
        $parent = New-Dir (Join-Path $TestDrive ('a-' + [guid]::NewGuid().ToString('N')))
        $root = New-Dir (Join-Path $parent 'sweepr')
        $bin = New-Dir (Join-Path $root 'bin')
        $core = New-Dir ([System.IO.Path]::Combine($root, 'lib', 'core'))
        Copy-Item -LiteralPath (Join-Path $script:RepoRoot 'sweepr.ps1') -Destination $root
        Copy-Item -LiteralPath ([System.IO.Path]::Combine($script:RepoRoot, 'bin', 'analyze.ps1')) -Destination $bin
        foreach ($file in Get-ChildItem -LiteralPath ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'core')) -File) {
            Copy-Item -LiteralPath $file.FullName -Destination $core
        }
        $program = New-Program $parent
        $standIn = "function Resolve-SwTuiBinary {`n    param([string]`$Name, [string]`$WindowsDir, [string]`$DestinationPath, [string]`$SourcePath)`n" +
            "    return '$($program.Replace("'", "''"))'`n}`n"
        [System.IO.File]::WriteAllText((Join-Path $core 'tui_binaries.ps1'), $standIn, $script:Utf8)
        [System.IO.File]::WriteAllText((Join-Path $root 'VERSION'), "9.8.7`n", $script:Utf8)
        return [pscustomobject]@{ Root = $root; Home = (New-Dir (Join-Path $parent 'home')); Data = (Join-Path $parent 'data') }
    }

    # sweepr.ps1 as the launchers start it: with -File, or as a command.
    function script:Invoke-Router($Install, [string]$Form, [string[]]$Words) {
        $router = Join-Path $Install.Root 'sweepr.ps1'
        $line = '-NoProfile -NonInteractive -ExecutionPolicy Bypass '
        if ($Form -eq 'File') {
            $line += '-File "' + $router + '" ' + ($Words -join ' ')
        }
        else {
            $literals = (@($Words | ForEach-Object { "'" + $_ + "'" }) -join ' ')
            $line += '-Command "& ''' + $router.Replace("'", "''") + ''' ' + $literals + '; exit $LASTEXITCODE"'
        }
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:Pwsh
        $psi.Arguments = $line
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardInput = $true
        $psi.WorkingDirectory = $Install.Home
        foreach ($name in 'SWEEPR_ANALYZE_PATH', 'SWEEPR_DEBUG', 'SWEEPR_DRY_RUN', '_SWEEPR_OPLOG_RUN_COMMAND', '_SWEEPR_OPLOG_RUN_ID') {
            if ($psi.EnvironmentVariables.ContainsKey($name)) { $psi.EnvironmentVariables.Remove($name) }
        }
        $psi.EnvironmentVariables['USERPROFILE'] = $Install.Home
        $psi.EnvironmentVariables['HOME'] = $Install.Home
        $psi.EnvironmentVariables['SWEEPR_DATA_DIR'] = $Install.Data
        $psi.EnvironmentVariables['SWEEPR_NO_OPLOG'] = '1'
        $process = [System.Diagnostics.Process]::Start($psi)
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(120000)) { $process.Kill(); throw 'child PowerShell timed out' }
        return [pscustomobject]@{ ExitCode = $process.ExitCode; Out = $stdout.Result; Err = (Get-ChildStderr $stderr.Result) }
    }
}

Describe 'Analyze with JSON output and debug' {
    Context 'in the <_> form of the launchers' -ForEach @('File', 'Command') {
        BeforeAll {
            $script:Install = New-Install
            $script:Run = Invoke-Router $script:Install $_ @('analyze', '--json', '--debug')
        }

        It 'RT-22 writes nothing but the output of the program to the standard output' {
            $script:Run.Out.Replace("`r`n", "`n").TrimEnd("`n") | Should -BeExactly $script:Json
            $script:Run.ExitCode | Should -Be 0
        }

        It 'LG-27 writes the notes of the debug session to the error output' {
            $script:Run.Err | Should -Match 'Debug log'
        }

        It 'LG-27 creates the debug file' {
            [System.IO.File]::Exists([System.IO.Path]::Combine($script:Install.Data, 'config', 'sweepr_debug_session.log')) | Should -BeTrue
        }
    }
}
