# Sweepr Windows - Command Tests
# Pester tests for bin/ command scripts

BeforeAll {
    # Get the windows directory path (tests are in windows/tests/)
    $script:WindowsDir = Split-Path -Parent $PSScriptRoot
    $script:BinDir = Join-Path $script:WindowsDir "bin"
    $script:VisualDefaultsErrorPattern = 'property ''(Solid|Error)'' cannot be found|\u627E\u4E0D\u5230\u5C5E\u6027.?(Solid|Error)|VariableIsUndefined|\$script:Colors'
}

Describe "Clean Command" {
    Context "Help Display" {
        It "Should show help without error" {
            $result = & powershell -ExecutionPolicy Bypass -File "$script:BinDir\clean.ps1" -ShowHelp 2>&1
            $result | Should -Not -BeNullOrEmpty
            $LASTEXITCODE | Should -Be 0
        }
        
        It "Should mention dry-run in help" {
            $result = & powershell -ExecutionPolicy Bypass -File "$script:BinDir\clean.ps1" -ShowHelp 2>&1
            $result -join "`n" | Should -Match "(DryRun|dry-run)"
        }
    }
    
    Context "Dry Run Mode" {
        It "Completes a real dry run without deleting its candidate" {
            $profile = Join-Path $TestDrive "clean-profile"
            $temp = Join-Path $profile "AppData\Local\Temp"
            New-Item -ItemType Directory -Path $temp -Force | Out-Null
            $canary = Join-Path $temp "keep.tmp"
            Set-Content -LiteralPath $canary -Value "preview canary"
            (Get-Item -LiteralPath $canary).LastWriteTime = (Get-Date).AddDays(-30)
            $start = New-Object System.Diagnostics.ProcessStartInfo
            $start.FileName = (Get-Command powershell.exe -CommandType Application | Select-Object -First 1).Source
            $start.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $script:BinDir 'clean.ps1') + '" -DryRun'
            $start.UseShellExecute = $false
            $start.CreateNoWindow = $true
            $start.RedirectStandardOutput = $true
            $start.RedirectStandardError = $true
            $start.EnvironmentVariables['USERPROFILE'] = $profile
            $start.EnvironmentVariables['LOCALAPPDATA'] = (Join-Path $profile 'AppData\Local')
            $start.EnvironmentVariables['APPDATA'] = (Join-Path $profile 'AppData\Roaming')
            foreach ($name in @('TEMP', 'TMP', 'SystemTemp')) { $start.EnvironmentVariables[$name] = $temp }
            $process = [System.Diagnostics.Process]::Start($start)
            try {
                $stdout = $process.StandardOutput.ReadToEndAsync()
                $stderr = $process.StandardError.ReadToEndAsync()
                $process.WaitForExit(60000) | Should -BeTrue
                $process.ExitCode | Should -Be 0
                $output = $stdout.Result
                $output | Should -Match 'Dry run complete - no changes made'
                $output | Should -Not -Match $script:VisualDefaultsErrorPattern
                $stderr.Result | Should -BeNullOrEmpty
                Get-Content -LiteralPath $canary | Should -Be 'preview canary'
            }
            finally {
                if (-not $process.HasExited) { $process.Kill(); $process.WaitForExit() }
                $process.Dispose()
            }
        }

    }
}

Describe "Uninstall Command" {
    Context "Help Display" {
        It "Should show help without error" {
            $result = & powershell -ExecutionPolicy Bypass -File "$script:BinDir\uninstall.ps1" -ShowHelp 2>&1
            $result | Should -Not -BeNullOrEmpty
            $LASTEXITCODE | Should -Be 0
        }
    }
}

Describe "Optimize Command" {
    Context "Help Display" {
        It "Should show help without error" {
            $result = & powershell -ExecutionPolicy Bypass -File "$script:BinDir\optimize.ps1" -ShowHelp 2>&1
            $result | Should -Not -BeNullOrEmpty
            $LASTEXITCODE | Should -Be 0
        }
        
        It "Should mention optimization options in help" {
            $result = & powershell -ExecutionPolicy Bypass -File "$script:BinDir\optimize.ps1" -ShowHelp 2>&1
            $result -join "`n" | Should -Match "dry-run|Disk"
        }
    }
}

Describe "Purge Command" {
    Context "Help Display" {
        It "Should show help without error" {
            $result = & powershell -ExecutionPolicy Bypass -File "$script:BinDir\purge.ps1" -ShowHelp 2>&1
            $result | Should -Not -BeNullOrEmpty
            $LASTEXITCODE | Should -Be 0
        }
        
        It "Should list artifact types in help" {
            $result = & powershell -ExecutionPolicy Bypass -File "$script:BinDir\purge.ps1" -ShowHelp 2>&1
            $result -join "`n" | Should -Match "node_modules|vendor|venv"
        }
    }
}

Describe "Analyze Command" {
    Context "Help Display" {
        It "Should show help without error" {
            $result = & powershell -ExecutionPolicy Bypass -File "$script:BinDir\analyze.ps1" -ShowHelp 2>&1
            $result | Should -Not -BeNullOrEmpty
            $LASTEXITCODE | Should -Be 0
        }
        
        It "Should mention keybindings in help" {
            $result = & powershell -ExecutionPolicy Bypass -File "$script:BinDir\analyze.ps1" -ShowHelp 2>&1
            $result -join "`n" | Should -Match "Navigate|Enter|Quit"
        }
    }
}

Describe "Status Command" {
    Context "Help Display" {
        It "Should show help without error" {
            $result = & powershell -ExecutionPolicy Bypass -File "$script:BinDir\status.ps1" -ShowHelp 2>&1
            $result | Should -Not -BeNullOrEmpty
            $LASTEXITCODE | Should -Be 0
        }
        
        It "Should mention system metrics in help" {
            $result = & powershell -ExecutionPolicy Bypass -File "$script:BinDir\status.ps1" -ShowHelp 2>&1
            $result -join "`n" | Should -Match "CPU|Memory|Disk|health"
        }
    }
}

Describe "Main Entry Point" {
    Context "sweepr.ps1" {
        BeforeAll {
            $script:SweeprPath = Join-Path $script:WindowsDir "sweepr.ps1"
        }
        
        It "Should show help without error" {
            $result = & powershell -ExecutionPolicy Bypass -File $script:SweeprPath -ShowHelp 2>&1
            $result | Should -Not -BeNullOrEmpty
        }
        
        It "Should show version without error" {
            $result = & powershell -ExecutionPolicy Bypass -File $script:SweeprPath -Version 2>&1
            $result | Should -Not -BeNullOrEmpty
            $output = $result -join "`n"
            $output | Should -Not -Match $script:VisualDefaultsErrorPattern
            $output | Should -Match "Sweepr|v\d+\.\d+"
        }

        It "Renders the full menu before waiting for input" {
            # Receive-Job also inspects Workflow adapters on Windows PowerShell
            # 5.1, whose unrelated persistence store can fail before menu output.
            $start = New-Object System.Diagnostics.ProcessStartInfo
            $start.FileName = 'powershell.exe'
            $start.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $script:SweeprPath + '"'
            $start.UseShellExecute = $false
            $start.CreateNoWindow = $true
            $start.RedirectStandardOutput = $true
            $start.RedirectStandardError = $true
            $process = [Diagnostics.Process]::Start($start)
            try {
                $deadline = (Get-Date).AddSeconds(15)
                $output = ''
                $stderr = $process.StandardError.ReadToEndAsync()
                $line = $process.StandardOutput.ReadLineAsync()
                do {
                    if ($line.IsCompleted) {
                        if ($null -eq $line.Result) { break }
                        $output += $line.Result + "`n"
                        if ($output -match 'Q Quit') { break }
                        $line = $process.StandardOutput.ReadLineAsync()
                    }
                    else { Start-Sleep -Milliseconds 20 }
                } while ((Get-Date) -lt $deadline)
                $output | Should -Match 'Q Quit'
                $output | Should -Match 'Free up disk space'
                $output | Should -Not -Match $script:VisualDefaultsErrorPattern
            }
            finally {
                if (-not $process.HasExited) { $process.Kill() }
                $process.WaitForExit(5000) | Should -BeTrue
                if ($stderr.IsCompleted) { $stderr.Result | Should -Not -Match $script:VisualDefaultsErrorPattern }
                $process.Dispose()
            }
        }

        It "Should list available commands in help" {
            $result = & powershell -ExecutionPolicy Bypass -File $script:SweeprPath -ShowHelp 2>&1
            $helpText = $result -join "`n"
            $helpText | Should -Match "clean"
            $helpText | Should -Match "uninstall"
            $helpText | Should -Match "optimize"
            $helpText | Should -Match "purge"
            $helpText | Should -Match "analyze"
            $helpText | Should -Match "status"
            $helpText | Should -Match "update"
            $helpText | Should -Match "remove"
        }
    }
}

Describe "Source Install Hygiene" {
    Context ".gitattributes" {
        It "Should normalize tracked line endings for Windows source installs" {
            $source = Get-Content (Join-Path $script:WindowsDir ".gitattributes") -Raw
            $source | Should -Match '\* text=auto eol=lf'
            $source | Should -Match '\*\.ps1 text eol=lf'
            $source | Should -Match '\*\.cmd text eol=crlf'
        }
    }

    Context ".gitignore" {
        It "Should ignore generated launcher batch files" {
            $source = Get-Content (Join-Path $script:WindowsDir ".gitignore") -Raw
            $source | Should -Match '(?m)^sweepr\.cmd$'
            $source | Should -Match '(?m)^sw\.cmd$'
        }
    }
}
