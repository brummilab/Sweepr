# Sweepr - tests for starting an uninstaller and waiting for it (Start-SwUninstallNativeProcess and
# Invoke-SwUninstallProcess in lib\uninstall\removal.ps1).
#
# Rule numbers in the test names (UB-, S-) number the rules and safety invariants of the uninstall command.
# The only programs that are started are small scripts below $TestDrive that write a marker file and end by
# themselves. Waiting on descendants is tested with a replaced process table; on Windows also with real processes.

BeforeDiscovery {
    $script:HostIsWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'removal.ps1'))
    $script:OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $script:Pwsh = (Get-Process -Id $PID).Path
    $script:Counter = 0

    function script:P {
        param([string]$Base, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Parts)
        $result = $Base
        foreach ($part in $Parts) { $result = [System.IO.Path]::Combine($result, $part) }
        $result
    }
    function script:New-TestDir([string]$Path) { [void][System.IO.Directory]::CreateDirectory($Path); $Path }
    # An executable script: the given shell lines on a Unix host, the batch lines on Windows.
    function script:New-TestScript([string]$Path, [string[]]$Sh, [string[]]$Cmd) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        if ($script:OnWindows) { [System.IO.File]::WriteAllText($Path, ((@('@echo off') + $Cmd) -join "`r`n") + "`r`n") }
        else {
            [System.IO.File]::WriteAllText($Path, ((@('#!/bin/sh') + $Sh) -join "`n") + "`n")
            $null = & /bin/chmod 755 $Path
        }
        $Path
    }
    function script:New-TestMarkerScript([string]$Path, [string]$Marker, [int]$DelaySeconds = 0) {
        $sh = @()
        $cmd = @()
        if ($DelaySeconds -gt 0) {
            $sh += "sleep $DelaySeconds"
            $cmd += 'ping -n ' + ($DelaySeconds + 1) + ' 127.0.0.1 >nul'
        }
        $sh += "printf ran > '$Marker'"
        $cmd += "echo ran> `"$Marker`""
        New-TestScript -Path $Path -Sh $sh -Cmd $cmd
    }
    function script:Wait-TestFile([string]$Path, [int]$Seconds = 20) {
        $end = [datetime]::Now.AddSeconds($Seconds)
        while (-not [System.IO.File]::Exists($Path) -and [datetime]::Now -lt $end) { Start-Sleep -Milliseconds 100 }
        [System.IO.File]::Exists($Path)
    }
    function script:Get-TestExceptionChain($ErrorRecord) {
        $exception = $ErrorRecord.Exception
        while ($null -ne $exception) { $exception; $exception = $exception.InnerException }
    }

    # A process object with the three members of the seam; it ends ExitAfter seconds after it was made.
    function script:New-TestProcess([double]$ExitAfter = 0, $ExitCode = 0, [int]$Id = 1000) {
        $process = [pscustomobject]@{ Id = $Id; ExitCode = $ExitCode; ExitAt = [datetime]::Now.AddSeconds($ExitAfter) }
        $process | Add-Member -MemberType ScriptProperty -Name HasExited -Value { [datetime]::Now -ge $this.ExitAt }
        $process | Add-Member -MemberType ScriptMethod -Name Kill -Value { $script:Killed++ }
        $process | Add-Member -MemberType ScriptMethod -Name Refresh -Value { }
        $process | Add-Member -MemberType ScriptMethod -Name Dispose -Value { }
        $process
    }
    function script:New-TestRow([int]$Id, [int]$Parent, $Created, [string]$Name) {
        [pscustomobject]@{ ProcessId = $Id; ParentProcessId = $Parent; CreationDate = $Created; Name = $Name; ExecutablePath = $null }
    }
    function script:Get-TestBaseRows {
        New-TestRow 4 0 ([datetime]'2020-01-01') 'System'
        New-TestRow 8 4 ([datetime]'2020-01-01') 'services.exe'
    }
    # Replaces the start: a fake process that ends after ExitAfter seconds; $script:StartTime is the time of the start.
    function script:Use-TestStart([double]$ExitAfter = 0, $ExitCode = 0) {
        $script:FakeExitAfter = $ExitAfter
        $script:FakeExitCode = $ExitCode
        Mock Start-SwUninstallNativeProcess {
            $script:StartTime = [datetime]::Now
            New-TestProcess -ExitAfter $script:FakeExitAfter -ExitCode $script:FakeExitCode
        }
    }
    function script:Get-TestElapsed { ([datetime]::Now - $script:StartTime).TotalSeconds }
    function script:Invoke-TestFake([hashtable]$Extra = @{}) {
        $splat = @{ FilePath = (P $script:Work 'un.exe'); Arguments = '/x' }
        foreach ($key in $Extra.Keys) { $splat[$key] = $Extra[$key] }
        Invoke-SwUninstallProcess @splat
    }
    function script:Get-TestWaitText($Call) { (@($Call) | ForEach-Object { @($_) -join ' ' }) -join ' ' }
}

Describe 'Starting and waiting' {
    BeforeEach {
        $script:Counter++
        $script:Work = New-TestDir (P $TestDrive ('p' + $script:Counter))
        $script:Sys = New-TestDir (P $script:Work 'win' 'System32')
        $script:Marker = P $script:Work 'marker.txt'
        $script:Killed = 0
        $script:StartTime = [datetime]::Now
        $script:SweeprDryRunMode = $false
        Mock Get-SwUninstallSystemFolder { $script:Sys }
        Mock Get-SwUninstallProcessTable { Get-TestBaseRows }
        Mock Test-SwUninstallCtrlCPressed { $false }
    }
    AfterEach { $script:SweeprDryRunMode = $true }

    Context 'dry run' {
        It 'S-2 Invoke-SwUninstallProcess throws in the dry-run state and starts nothing' {
            $file = New-TestMarkerScript (P $script:Work 'un.cmd') $script:Marker
            $script:SweeprDryRunMode = $true
            { Invoke-SwUninstallProcess -FilePath $file -Arguments '' } | Should -Throw
            Start-Sleep -Seconds 1
            [System.IO.File]::Exists($script:Marker) | Should -BeFalse
        }

        It 'S-2 counter-check: the same script runs when the dry-run state is off' {
            $file = New-TestMarkerScript (P $script:Work 'un.cmd') $script:Marker
            $result = Invoke-SwUninstallProcess -FilePath $file -Arguments ''
            $result.Outcome | Should -BeExactly 'Completed'
            Wait-TestFile $script:Marker | Should -BeTrue
        }

        It 'S-2 Start-SwUninstallNativeProcess throws in the dry-run state and starts nothing' {
            $file = New-TestMarkerScript (P $script:Work 'un.cmd') $script:Marker
            $script:SweeprDryRunMode = $true
            { Start-SwUninstallNativeProcess -FilePath $file -Arguments '' -WorkingDirectory $script:Sys } | Should -Throw
            Start-Sleep -Seconds 1
            [System.IO.File]::Exists($script:Marker) | Should -BeFalse
            $script:SweeprDryRunMode = $false
            $null = Start-SwUninstallNativeProcess -FilePath $file -Arguments '' -WorkingDirectory $script:Sys
            Wait-TestFile $script:Marker | Should -BeTrue
        }

        It 'S-2 counts an unknown dry-run state as a dry run' {
            $file = New-TestMarkerScript (P $script:Work 'un.cmd') $script:Marker
            $script:SweeprDryRunMode = $null
            { Invoke-SwUninstallProcess -FilePath $file -Arguments '' } | Should -Throw
            { Start-SwUninstallNativeProcess -FilePath $file -Arguments '' -WorkingDirectory $script:Sys } | Should -Throw
            Start-Sleep -Seconds 1
            [System.IO.File]::Exists($script:Marker) | Should -BeFalse
        }

        It 'S-2 Invoke-SwUninstallProcess does not reach the start in the dry-run state, also with -NoWait' {
            Use-TestStart
            $script:SweeprDryRunMode = $true
            { Invoke-TestFake } | Should -Throw
            { Invoke-TestFake @{ NoWait = $true } } | Should -Throw
            Should -Invoke Start-SwUninstallNativeProcess -Times 0 -Exactly
        }
    }

    Context 'start' {
        It 'UB-10 gives a process object with Id, HasExited and ExitCode' {
            $file = New-TestScript (P $script:Work 'seven.cmd') -Sh @('exit 7') -Cmd @('exit 7')
            $process = Start-SwUninstallNativeProcess -FilePath $file -Arguments '' -WorkingDirectory $script:Sys
            $process.Id | Should -BeGreaterThan 0
            $end = [datetime]::Now.AddSeconds(20)
            while (-not $process.HasExited -and [datetime]::Now -lt $end) { Start-Sleep -Milliseconds 100 }
            $process.HasExited | Should -BeTrue
            $process.ExitCode | Should -Be 7
        }

        It 'UB-10 runs exactly the file in a folder with brackets' {
            $wrong = P $script:Work 'wrong.txt'
            $file = New-TestMarkerScript (P $script:Work 'App [x]' 'un.cmd') $script:Marker
            $null = New-TestMarkerScript (P $script:Work 'App x' 'un.cmd') $wrong
            (Invoke-SwUninstallProcess -FilePath $file -Arguments '').Outcome | Should -BeExactly 'Completed'
            Wait-TestFile $script:Marker | Should -BeTrue
            [System.IO.File]::Exists($wrong) | Should -BeFalse
        }

        It 'UB-10 starts the program in the system folder' {
            # The script writes a file without a path, so it lands in the folder it was started in. No path text is
            # compared: the same folder can be spelled with a short and with a long name.
            $file = New-TestScript (P $script:Work 'where.cmd') -Sh @(': > started-here.txt') -Cmd @('echo x> started-here.txt')
            $null = Invoke-SwUninstallProcess -FilePath $file -Arguments ''
            Wait-TestFile (P $script:Sys 'started-here.txt') | Should -BeTrue
        }

        # Elsewhere the desktop opener takes the start and reports the missing file on its own.
        It 'UB-10 [W] throws when the start itself fails' -Skip:(-not $script:HostIsWindows) {
            $thrown = $null
            try { $null = Start-SwUninstallNativeProcess -FilePath (P $script:Work 'gone.exe') -Arguments '' -WorkingDirectory $script:Sys }
            catch { $thrown = $_ }
            $thrown | Should -Not -BeNullOrEmpty
            @(Get-TestExceptionChain $thrown | Where-Object { $_ -is [System.ComponentModel.Win32Exception] }).Count | Should -BeGreaterThan 0
        }

        It 'UB-10 hands file, arguments and the system folder to the start once' {
            Use-TestStart
            $null = Invoke-TestFake
            Should -Invoke Start-SwUninstallNativeProcess -Times 1 -Exactly -ParameterFilter {
                $FilePath -ceq (P $script:Work 'un.exe') -and $Arguments -ceq '/x' -and $WorkingDirectory -ceq $script:Sys
            }
        }
    }

    Context 'not started and not proven' {
        It 'UB-11 reports NotStarted for a start error with the native code <Code>' -TestCases @(
            @{ Code = 2 }, @{ Code = 3 }, @{ Code = 5 }, @{ Code = 193 }, @{ Code = 216 }, @{ Code = 225 }, @{ Code = 1223 }, @{ Code = 1260 }
        ) {
            $script:ErrorNumber = $Code
            Mock Start-SwUninstallNativeProcess { throw (New-Object System.ComponentModel.Win32Exception([int]$script:ErrorNumber)) }
            $result = Invoke-TestFake
            $result.Outcome | Should -BeExactly 'NotStarted'
            $result.ErrorCode | Should -Be $Code
            $result.Message | Should -Not -BeNullOrEmpty
        }

        It 'UB-11 finds the Win32 error inside a wrapping exception' {
            Mock Start-SwUninstallNativeProcess {
                $inner = New-Object System.ComponentModel.Win32Exception(5)
                throw (New-Object System.Management.Automation.MethodInvocationException('start failed', $inner))
            }
            $result = Invoke-TestFake
            $result.Outcome | Should -BeExactly 'NotStarted'
            $result.ErrorCode | Should -Be 5
        }

        It 'UB-11 reports Unproven for <Label>' -TestCases @(
            @{ Label = 'another native code'; Throw = { throw (New-Object System.ComponentModel.Win32Exception(87)) } }
            @{ Label = 'another exception'; Throw = { throw (New-Object System.InvalidOperationException('failed')) } }
            @{ Label = 'a message that reads like a refusal'; Throw = { throw (New-Object System.InvalidOperationException('The operation was canceled by the user')) } }
            @{ Label = 'no process object'; Throw = { return $null } }
        ) {
            $script:StartBlock = $Throw
            Mock Start-SwUninstallNativeProcess { & $script:StartBlock }
            (Invoke-TestFake).Outcome | Should -BeExactly 'Unproven'
        }

        It 'UB-11 reports Unproven when waiting fails' {
            Use-TestStart -ExitAfter 0
            Mock Get-SwUninstallProcessTable { throw 'query failed' }
            (Invoke-TestFake).Outcome | Should -BeExactly 'Unproven'
        }

        It 'UB-11 reports NotStarted with -NoWait when the start fails' {
            Mock Start-SwUninstallNativeProcess { throw (New-Object System.ComponentModel.Win32Exception(1223)) }
            (Invoke-TestFake @{ NoWait = $true }).Outcome | Should -BeExactly 'NotStarted'
        }

        It 'UB-12 does not wait with -NoWait and reports Unproven after the start' {
            Use-TestStart -ExitAfter 60
            $result = Invoke-TestFake @{ NoWait = $true }
            $result.Outcome | Should -BeExactly 'Unproven'
            Get-TestElapsed | Should -BeLessThan 10
            Should -Invoke Start-SwUninstallNativeProcess -Times 1 -Exactly
            $script:Killed | Should -Be 0
        }
    }

    Context 'waiting' {
        It 'UB-12 gives the exit code of a real process' {
            $file = New-TestScript (P $script:Work 'seven.cmd') -Sh @('exit 7') -Cmd @('exit 7')
            $result = Invoke-SwUninstallProcess -FilePath $file -Arguments ''
            $result.Outcome | Should -BeExactly 'Completed'
            $result.ExitCode | Should -Be 7
        }

        It 'UB-12 completes with no exit code when it cannot be read' {
            Use-TestStart -ExitCode $null
            $result = Invoke-TestFake
            $result.Outcome | Should -BeExactly 'Completed'
            $result.ExitCode | Should -BeNullOrEmpty
        }

        It 'UB-12 calls OnWait while the program runs' {
            $file = New-TestMarkerScript (P $script:Work 'slow.cmd') $script:Marker -DelaySeconds 3
            $script:Calls = 0
            $result = Invoke-SwUninstallProcess -FilePath $file -Arguments '' -OnWait { $script:Calls++ }
            $result.Outcome | Should -BeExactly 'Completed'
            $script:Calls | Should -BeGreaterThan 0
        }

        It 'UB-12 calls OnWait by position with the elapsed time and an empty name list while the start process runs' {
            Use-TestStart -ExitAfter 2.5
            $script:Seen = New-Object System.Collections.ArrayList
            $result = Invoke-TestFake @{ OnWait = { param($First, $Second)
                    $null = $script:Seen.Add(@{ Time = $First; Names = $Second; Extra = $args.Count; At = (Get-TestElapsed) }) } }
            $result.Outcome | Should -BeExactly 'Completed'
            $running = @($script:Seen | Where-Object { $_.At -lt 2.4 })
            $running.Count | Should -BeGreaterThan 0
            foreach ($call in $running) {
                $call.Extra | Should -Be 0
                $call.Time -is [timespan] | Should -BeTrue
                $call.Time.TotalSeconds | Should -BeGreaterThan 0
                $call.Time.TotalSeconds | Should -BeLessThan 30
                $call.Names -is [string[]] | Should -BeTrue
                $call.Names.Count | Should -Be 0
            }
        }

        It 'UB-12 gives OnWait one waiting descendant as a list of names' {
            Use-TestStart -ExitAfter 0.3
            Mock Get-SwUninstallProcessTable {
                Get-TestBaseRows
                if ((Get-TestElapsed) -lt 3.5) { New-TestRow 2000 1000 $script:StartTime 'child.exe' }
            }
            $script:Seen = New-Object System.Collections.ArrayList
            $null = Invoke-TestFake @{ OnWait = { param($First, $Second) $null = $script:Seen.Add(@{ Time = $First; Names = $Second }) } }
            $script:Seen.Count | Should -BeGreaterThan 0
            foreach ($call in $script:Seen) {
                $call.Time -is [timespan] | Should -BeTrue
                $call.Names -is [string[]] | Should -BeTrue
            }
            @($script:Seen | Where-Object { ($_.Names -join ',') -ceq 'child.exe' }).Count | Should -BeGreaterThan 0
        }

        It 'UB-12 ignores an exception of OnWait' {
            Use-TestStart -ExitAfter 2.5
            $script:Calls = 0
            $result = Invoke-TestFake @{ OnWait = { $script:Calls++; throw 'display failed' } }
            $result.Outcome | Should -BeExactly 'Completed'
            $script:Calls | Should -BeGreaterThan 0
        }

        It 'UB-12 waits for a child that runs after the start process has ended' {
            Use-TestStart -ExitAfter 0.3
            Mock Get-SwUninstallProcessTable {
                Get-TestBaseRows
                if ((Get-TestElapsed) -lt 3) { New-TestRow 2000 1000 $script:StartTime 'child.exe' }
            }
            $result = Invoke-TestFake
            $result.Outcome | Should -BeExactly 'Completed'
            Get-TestElapsed | Should -BeGreaterOrEqual 3
        }

        It 'UB-12 names the waiting descendants to OnWait only after the start process has ended' {
            Use-TestStart -ExitAfter 2.5
            Mock Get-SwUninstallProcessTable {
                Get-TestBaseRows
                if ((Get-TestElapsed) -lt 5) { New-TestRow 2000 1000 $script:StartTime 'child.exe' }
            }
            $script:Early = New-Object System.Collections.ArrayList
            $script:Late = New-Object System.Collections.ArrayList
            $result = Invoke-TestFake @{ OnWait = {
                    $text = Get-TestWaitText $args
                    if ((Get-TestElapsed) -lt 2.4) { $null = $script:Early.Add($text) }
                    elseif ((Get-TestElapsed) -gt 2.8) { $null = $script:Late.Add($text) }
                } }
            $result.Outcome | Should -BeExactly 'Completed'
            $script:Early.Count | Should -BeGreaterThan 0
            ($script:Early -join ' ') | Should -Not -Match 'child\.exe'
            ($script:Late -join ' ') | Should -Match 'child\.exe'
        }

        It 'UB-12 S-8 reads the process table again as soon as the start process has ended' {
            # The child is in the table only once the start process has been seen to have ended, which is on
            # the second look at it. A wait that reads the table only now and then misses the child.
            $script:Looks = 0
            $script:EndSeen = $null
            Mock Start-SwUninstallNativeProcess {
                $script:StartTime = [datetime]::Now
                $process = [pscustomobject]@{ Id = 1000; ExitCode = 0 }
                $process | Add-Member -MemberType ScriptProperty -Name HasExited -Value {
                    $script:Looks++
                    if ($script:Looks -lt 2) { return $false }
                    if ($null -eq $script:EndSeen) { $script:EndSeen = [datetime]::Now }
                    $true
                }
                $process
            }
            Mock Get-SwUninstallProcessTable {
                Get-TestBaseRows
                if ($null -ne $script:EndSeen -and ([datetime]::Now - $script:EndSeen).TotalSeconds -lt 1.5) {
                    New-TestRow 2000 1000 $script:StartTime 'child.exe'
                }
            }
            (Invoke-TestFake).Outcome | Should -BeExactly 'Completed'
            $script:EndSeen | Should -Not -BeNullOrEmpty
            ([datetime]::Now - $script:EndSeen).TotalSeconds | Should -BeGreaterOrEqual 1.5
        }

        It 'UB-12 waits for a grandchild whose parent is gone' {
            Use-TestStart -ExitAfter 0.3
            Mock Get-SwUninstallProcessTable {
                Get-TestBaseRows
                if ((Get-TestElapsed) -lt 1.5) { New-TestRow 2000 1000 $script:StartTime 'child.exe' }
                if ((Get-TestElapsed) -lt 3.5) { New-TestRow 3000 2000 $script:StartTime 'grandchild.exe' }
            }
            (Invoke-TestFake).Outcome | Should -BeExactly 'Completed'
            Get-TestElapsed | Should -BeGreaterOrEqual 3.5
        }

        It 'UB-12 does not count a process made after the end of its parent was seen' {
            Use-TestStart -ExitAfter 0
            Mock Get-SwUninstallProcessTable {
                Get-TestBaseRows
                New-TestRow 2000 1000 $script:StartTime.AddHours(1) 'stranger.exe'
            }
            (Invoke-TestFake @{ TimeoutMilliseconds = 8000 }).Outcome | Should -BeExactly 'Completed'
        }

        It 'UB-12 does not count a process made after the end of a collected descendant was seen' {
            Use-TestStart -ExitAfter 0.3
            Mock Get-SwUninstallProcessTable {
                Get-TestBaseRows
                if ((Get-TestElapsed) -lt 2.5) { New-TestRow 2000 1000 $script:StartTime 'child.exe' }
                else { New-TestRow 3000 2000 $script:StartTime.AddHours(1) 'stranger.exe' }
            }
            (Invoke-TestFake @{ TimeoutMilliseconds = 8000 }).Outcome | Should -BeExactly 'Completed'
            Get-TestElapsed | Should -BeGreaterOrEqual 2.5
        }

        It 'UB-12 does not count a process made more than a second before the start' {
            Use-TestStart -ExitAfter 0
            Mock Get-SwUninstallProcessTable {
                Get-TestBaseRows
                New-TestRow 2000 1000 $script:StartTime.AddMinutes(-10) 'older.exe'
            }
            (Invoke-TestFake @{ TimeoutMilliseconds = 8000 }).Outcome | Should -BeExactly 'Completed'
        }

        It 'UB-12 takes a process with the same id and another creation date for another process' {
            Use-TestStart -ExitAfter 0.3
            Mock Get-SwUninstallProcessTable {
                Get-TestBaseRows
                if ((Get-TestElapsed) -lt 2) { New-TestRow 2000 1000 $script:StartTime 'child.exe' }
                else { New-TestRow 2000 8 $script:StartTime.AddHours(1) 'other.exe' }
            }
            (Invoke-TestFake @{ TimeoutMilliseconds = 10000 }).Outcome | Should -BeExactly 'Completed'
        }

        It 'UB-12 reports Unproven at once when the process query gives nothing' {
            Use-TestStart -ExitAfter 60
            Mock Get-SwUninstallProcessTable { $null }
            (Invoke-TestFake @{ TimeoutMilliseconds = 30000 }).Outcome | Should -BeExactly 'Unproven'
            Get-TestElapsed | Should -BeLessThan 10
        }

        It 'UB-12 reports Unproven when a possible child has no creation date' {
            Use-TestStart -ExitAfter 0.3
            Mock Get-SwUninstallProcessTable {
                Get-TestBaseRows
                New-TestRow 2000 1000 $null 'child.exe'
            }
            (Invoke-TestFake @{ TimeoutMilliseconds = 15000 }).Outcome | Should -BeExactly 'Unproven'
        }

        It 'UB-12 reports TimedOut at the limit while <Label>' -TestCases @(
            @{ Label = 'the start process runs'; ExitAfter = 60 }
            @{ Label = 'a child runs'; ExitAfter = 0 }
        ) {
            Use-TestStart -ExitAfter $ExitAfter
            Mock Get-SwUninstallProcessTable {
                Get-TestBaseRows
                New-TestRow 2000 1000 $script:StartTime 'child.exe'
            }
            $result = Invoke-TestFake @{ TimeoutMilliseconds = 1500 }
            $result.Outcome | Should -BeExactly 'TimedOut'
            Get-TestElapsed | Should -BeGreaterOrEqual 1.3
            Get-TestElapsed | Should -BeLessThan 10
            $script:Killed | Should -Be 0
        }

        It 'UB-12 leaves a program running that passes the time limit' {
            $file = New-TestMarkerScript (P $script:Work 'slow.cmd') $script:Marker -DelaySeconds 3
            (Invoke-SwUninstallProcess -FilePath $file -Arguments '' -TimeoutMilliseconds 500).Outcome | Should -BeExactly 'TimedOut'
            [System.IO.File]::Exists($script:Marker) | Should -BeFalse
            Wait-TestFile $script:Marker | Should -BeTrue
        }

        It 'UB-12 reports Cancelled on Ctrl+C and leaves the program running' {
            $file = New-TestMarkerScript (P $script:Work 'slow.cmd') $script:Marker -DelaySeconds 3
            Mock Test-SwUninstallCtrlCPressed { $true }
            (Invoke-SwUninstallProcess -FilePath $file -Arguments '').Outcome | Should -BeExactly 'Cancelled'
            [System.IO.File]::Exists($script:Marker) | Should -BeFalse
            Wait-TestFile $script:Marker | Should -BeTrue
        }
    }
}

Describe 'Starting and waiting on real Windows' {
    BeforeEach {
        $script:Counter++
        $script:Work = New-TestDir (P $TestDrive ('w' + $script:Counter))
        $script:ChildFile = P $script:Work 'child.pid'
        $script:ParentFile = P $script:Work 'parent.pid'
        $script:GrandFile = P $script:Work 'grandchild.pid'
        $script:SweeprDryRunMode = $false
        Mock Test-SwUninstallCtrlCPressed { $false }

        # A parent that starts a child and either ends at once or stays.
        function script:Get-ParentArguments([bool]$Stays) {
            $text = '$c = Start-Process -FilePath ''' + $script:Pwsh + ''' -ArgumentList ''-NoProfile -NonInteractive -Command Start-Sleep -Seconds 60'' -WindowStyle Hidden -PassThru; ' +
                'Set-Content -LiteralPath ''' + $script:ChildFile + ''' -Value $c.Id; Set-Content -LiteralPath ''' + $script:ParentFile + ''' -Value $PID'
            if ($Stays) { $text += '; Start-Sleep -Seconds 60' }
            '-NoProfile -NonInteractive -EncodedCommand ' + [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($text))
        }
        function script:ConvertTo-TestEncoded([string]$Text) {
            '-NoProfile -NonInteractive -EncodedCommand ' + [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($Text))
        }
        # A parent that ends at once, a child that ends after a few seconds and a grandchild that stays.
        function script:Get-FamilyArguments {
            $start = '$c = Start-Process -FilePath ''' + $script:Pwsh + ''' -WindowStyle Hidden -PassThru -ArgumentList '''
            $child = $start + '-NoProfile -NonInteractive -Command Start-Sleep -Seconds 60''; Set-Content -LiteralPath ''' + $script:GrandFile + ''' -Value $c.Id; Start-Sleep -Seconds 8'
            $parent = $start + (ConvertTo-TestEncoded $child) + '''; Set-Content -LiteralPath ''' + $script:ChildFile + ''' -Value $c.Id'
            ConvertTo-TestEncoded $parent
        }
        function script:Get-TestProcess([string]$PidFile) {
            if (-not [System.IO.File]::Exists($PidFile)) { return $null }
            Get-Process -Id ([int](Get-Content -LiteralPath $PidFile)) -ErrorAction SilentlyContinue
        }
    }
    AfterEach {
        $script:SweeprDryRunMode = $true
        foreach ($file in @($script:ChildFile, $script:ParentFile, $script:GrandFile)) {
            if ($script:OnWindows) { $process = Get-TestProcess $file; if ($process) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue } }
        }
    }

    It 'UB-11 [W] reports NotStarted for a file that is no program' -Skip:(-not $script:HostIsWindows) {
        $bad = P $script:Work 'bad.exe'
        [System.IO.File]::WriteAllText($bad, 'not a program')
        $result = Invoke-SwUninstallProcess -FilePath $bad -Arguments ''
        $result.Outcome | Should -BeExactly 'NotStarted'
        # Windows reports either of the two for such a file.
        $result.ErrorCode | Should -BeIn @(193, 216)
    }

    It 'UB-12 [W] waits for the child of an ended parent until the limit and leaves it running' -Skip:(-not $script:HostIsWindows) {
        $result = Invoke-SwUninstallProcess -FilePath $script:Pwsh -Arguments (Get-ParentArguments $false) -TimeoutMilliseconds 15000
        $result.Outcome | Should -BeExactly 'TimedOut'
        Get-TestProcess $script:ParentFile | Should -BeNullOrEmpty
        Get-TestProcess $script:ChildFile | Should -Not -BeNullOrEmpty
    }

    It 'UB-12 [W] waits for a grandchild whose parent and grandparent have ended' -Skip:(-not $script:HostIsWindows) {
        $result = Invoke-SwUninstallProcess -FilePath $script:Pwsh -Arguments (Get-FamilyArguments) -TimeoutMilliseconds 30000
        $result.Outcome | Should -BeExactly 'TimedOut'
        Get-TestProcess $script:ChildFile | Should -BeNullOrEmpty
        Get-TestProcess $script:GrandFile | Should -Not -BeNullOrEmpty
    }

    It 'UB-12 [W] leaves parent and child running after Ctrl+C' -Skip:(-not $script:HostIsWindows) {
        Mock Test-SwUninstallCtrlCPressed { [System.IO.File]::Exists($script:ParentFile) }
        $result = Invoke-SwUninstallProcess -FilePath $script:Pwsh -Arguments (Get-ParentArguments $true) -TimeoutMilliseconds 60000
        $result.Outcome | Should -BeExactly 'Cancelled'
        Start-Sleep -Milliseconds 500
        Get-TestProcess $script:ParentFile | Should -Not -BeNullOrEmpty
        Get-TestProcess $script:ChildFile | Should -Not -BeNullOrEmpty
    }
}
