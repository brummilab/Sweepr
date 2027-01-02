# Sweepr - tests for scripts/check-programs.ps1 with analyze.exe and status.exe built from this repository.
#
# Windows with Go only. A faulty program is a stand-in that runs the real one and changes its output or
# exit code by rules from a file beside it.

BeforeDiscovery {
    $script:CanBuild = [System.Environment]::OSVersion.Platform -eq 'Win32NT' -and [bool](Get-Command go -CommandType Application -ErrorAction SilentlyContinue)
}

Describe 'check-programs.ps1' -Skip:(-not $script:CanBuild) {
    BeforeAll {
        $script:RepoRoot = Split-Path -Parent $PSScriptRoot
        $script:Script = [System.IO.Path]::Combine($script:RepoRoot, 'scripts', 'check-programs.ps1')
        $script:Shell = (Get-Process -Id $PID).Path
        $script:Go = @(Get-Command go -CommandType Application)[0].Source
        $script:Base = [System.IO.Path]::GetFullPath((Join-Path $TestDrive 'programs'))
        $null = [System.IO.Directory]::CreateDirectory($script:Base)

        function script:Start-Program([string]$File, [string]$Arguments, [string]$Folder, [int]$Seconds = 120) {
            $info = [System.Diagnostics.ProcessStartInfo]::new()
            $info.FileName = $File
            $info.Arguments = $Arguments
            $info.WorkingDirectory = $Folder
            $info.UseShellExecute = $false
            $info.RedirectStandardInput = $true
            $info.RedirectStandardOutput = $true
            $info.RedirectStandardError = $true
            $info.EnvironmentVariables['GOTOOLCHAIN'] = 'local'
            $info.EnvironmentVariables['SWEEPR_NO_OPLOG'] = '1'
            $info.EnvironmentVariables['SWEEPR_DATA_DIR'] = (Join-Path $script:Base 'data')
            $process = [System.Diagnostics.Process]::Start($info)
            $process.StandardInput.Close()
            $errorTask = $process.StandardError.ReadToEndAsync()
            $outputTask = $process.StandardOutput.ReadToEndAsync()
            if (-not $process.WaitForExit($Seconds * 1000)) {
                $process.Kill()
                throw "$File did not end"
            }
            return [pscustomobject]@{ Code = $process.ExitCode; Text = ($outputTask.Result + "`n" + $errorTask.Result) }
        }

        $stand = @'
package main

import (
	"os"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
)

func main() {
	self, err := os.Executable()
	if err != nil {
		os.Exit(9)
	}
	data, err := os.ReadFile(self + ".rules")
	if err != nil {
		os.Exit(9)
	}
	lines := strings.Split(string(data), "\n")
	command := exec.Command(lines[0], os.Args[1:]...)
	command.Stderr = os.Stderr
	out, err := command.Output()
	code := 0
	if err != nil {
		code = 9
	}
	text := string(out)
	for _, line := range lines[1:] {
		parts := strings.SplitN(line, "\t", 2)
		if len(parts) != 2 {
			continue
		}
		if parts[0] == "exit" {
			code, _ = strconv.Atoi(parts[1])
			continue
		}
		text = regexp.MustCompile(parts[0]).ReplaceAllLiteralString(text, parts[1])
	}
	os.Stdout.WriteString(text)
	os.Exit(code)
}
'@
        $script:Real = Join-Path $script:Base 'real'
        $null = [System.IO.Directory]::CreateDirectory($script:Real)
        $source = Join-Path $script:Real 'stand.go'
        [System.IO.File]::WriteAllText($source, $stand)
        $builds = @(
            @{ Words = 'build -o "' + (Join-Path $script:Real 'stand.exe') + '" stand.go'; Folder = $script:Real }
            @{ Words = 'build -o "' + (Join-Path $script:Real 'analyze.exe') + '" ./cmd/analyze/'; Folder = $script:RepoRoot }
            @{ Words = 'build -o "' + (Join-Path $script:Real 'status.exe') + '" ./cmd/status/'; Folder = $script:RepoRoot }
        )
        foreach ($build in $builds) {
            $result = Start-Program $script:Go $build.Words $build.Folder 600
            if ($result.Code -ne 0) { throw "go $($build.Words) failed: $($result.Text)" }
        }

        function script:New-ProgramFolder {
            $folder = Join-Path $script:Base (([guid]::NewGuid().ToString('N').Substring(0, 8)) + ' programs')
            $null = [System.IO.Directory]::CreateDirectory($folder)
            foreach ($name in 'analyze.exe', 'status.exe') { [System.IO.File]::Copy((Join-Path $script:Real $name), (Join-Path $folder $name)) }
            return $folder
        }

        function script:Set-Rule([string]$Folder, [string]$Program, [string[]]$Rules) {
            $target = Join-Path $Folder $Program
            [System.IO.File]::Copy((Join-Path $script:Real 'stand.exe'), $target, $true)
            [System.IO.File]::WriteAllText("$target.rules", (@(Join-Path $script:Real $Program) + $Rules) -join "`n")
        }

        function script:Invoke-Programs([string]$Words, [string]$From = $script:Base) {
            if (-not [System.IO.File]::Exists($script:Script)) { throw 'scripts/check-programs.ps1 is missing' }
            return Start-Program $script:Shell ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $script:Script + '" ' + $Words) $From 180
        }
    }

    It 'is written in ASCII' {
        [System.IO.File]::Exists($script:Script) | Should -BeTrue
        @([System.IO.File]::ReadAllBytes($script:Script) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }

    It 'RE-5 accepts the programs of this repository in a folder with a space' {
        $result = Invoke-Programs ('-Folder "' + (New-ProgramFolder) + '"')
        $result.Code | Should -Be 0 -Because $result.Text
    }

    It 'RE-5 takes a folder relative to the current one' {
        $folder = New-ProgramFolder
        $result = Invoke-Programs ('-Folder "' + [System.IO.Path]::GetFileName($folder) + '"')
        $result.Code | Should -Be 0 -Because $result.Text
    }

    It 'RE-5 accepts a measurement without platform and network' {
        $folder = New-ProgramFolder
        Set-Rule $folder 'status.exe' @("`"platform`":\s*`"[^`"]*`"`t`"platform`":null", "`"network_total`":\s*\{`t`"network_total`":null,`"network_total_x`":{")
        $result = Invoke-Programs ('-Folder "' + $folder + '"')
        $result.Code | Should -Be 0 -Because $result.Text
    }

    It 'RE-5 refuses a status.exe with <Label>' -ForEach @(
        @{ Label = 'the exit code 1'; Rule = "exit`t1" }
        @{ Label = 'no collected_at'; Rule = "`"collected_at`"`t`"collected_at_x`"" }
        @{ Label = 'no top_processes'; Rule = "`"top_processes`"`t`"top_processes_x`"" }
        @{ Label = 'cpu null'; Rule = "`"cpu`":\s*\{`t`"cpu`":null,`"cpu_x`":{" }
        @{ Label = 'memory null'; Rule = "`"memory`":\s*\{`t`"memory`":null,`"memory_x`":{" }
        @{ Label = 'disks null'; Rule = "`"disks`":\s*\[`t`"disks`":null,`"disks_x`":[" }
    ) {
        $folder = New-ProgramFolder
        Set-Rule $folder 'status.exe' @($Rule)
        $result = Invoke-Programs ('-Folder "' + $folder + '"')
        $result.Code | Should -Be 1 -Because $result.Text
    }

    It 'RE-5 refuses an analyze.exe with <Label>' -ForEach @(
        @{ Label = 'the exit code 1'; Rule = "exit`t1" }
        @{ Label = 'no large_files'; Rule = "`"large_files`"`t`"large_files_x`"" }
        @{ Label = 'no total_online_size'; Rule = "`"total_online_size`"`t`"total_online_size_x`"" }
        @{ Label = 'another total size'; Rule = "`"total_size`":\s*2560\b`t`"total_size`": 2561" }
        @{ Label = 'another size than 2048'; Rule = "`"size`":\s*2048\b`t`"size`": 2047" }
        @{ Label = 'another size than 512'; Rule = "`"size`":\s*512\b`t`"size`": 513" }
        @{ Label = 'the junction not marked as a link'; Rule = "`"is_link`":\s*true`t`"is_link`": false" }
        @{ Label = 'a size for the junction'; Rule = "`"size`":\s*0\b`t`"size`": 2048" }
        @{ Label = 'no entry for the junction'; Rule = "`"name`":\s*`"link`"`t`"name`": `"other`"" }
    ) {
        $folder = New-ProgramFolder
        Set-Rule $folder 'analyze.exe' @($Rule)
        $result = Invoke-Programs ('-Folder "' + $folder + '"')
        $result.Code | Should -Be 1 -Because $result.Text
    }

    It 'RE-5 refuses a folder without <Name>' -ForEach @(
        @{ Name = 'analyze.exe' }
        @{ Name = 'status.exe' }
    ) {
        $folder = New-ProgramFolder
        [System.IO.File]::Delete((Join-Path $folder $Name))
        $result = Invoke-Programs ('-Folder "' + $folder + '"')
        $result.Code | Should -Be 1 -Because $result.Text
    }

    It 'refuses an unknown parameter' {
        $result = Invoke-Programs ('-Folder "' + (New-ProgramFolder) + '" -Quick')
        $result.Code | Should -Be 1 -Because $result.Text
    }
}
