# Sweepr - tests for Invoke-SwReleaseRequest in lib\setup\release.ps1, the one function that reaches
# the network, against a small server on 127.0.0.1.
#
# Rule numbers in the test names (LE-, S-) number the rules and the safety invariants of the release
# download.
#
# Platform notes:
#   - No request leaves this computer. The server listens on 127.0.0.1; the tests that name a GitHub
#     host set that server as the proxy, so the name is never resolved.
#   - The proxy of the process, the TLS setting and the time limit are set for a test and put back.
#   - Tests marked [W] describe Windows and run on Windows only.
#   - Two tests wait for the 30 second limit of a response.

BeforeDiscovery {
    $script:HostIsWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $script:IsDesktop = $PSVersionTable.PSVersion.Major -lt 6
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'release.ps1'))

    $script:OriginalProxy = [System.Net.WebRequest]::DefaultWebProxy

    # Each route: Head (status line and headers), Body (bytes) and Then: Close (default), Hold (keep the
    # connection open), Trickle (one byte every 200 ms) or Silent (send nothing at all).
    $script:ServerScript = {
        param($Listener, $State)
        while (-not $State.Stop) {
            if (-not $Listener.Pending()) { Start-Sleep -Milliseconds 10; continue }
            $client = $Listener.AcceptTcpClient()
            try {
                $stream = $client.GetStream()
                $stream.ReadTimeout = 5000
                $received = New-Object System.IO.MemoryStream
                $buffer = New-Object byte[] 4096
                while ($true) {
                    $count = $stream.Read($buffer, 0, $buffer.Length)
                    if ($count -le 0) { break }
                    $received.Write($buffer, 0, $count)
                    $bytes = $received.ToArray()
                    # A TLS handshake starts with 0x16.
                    if ($bytes[0] -eq 0x16 -and $bytes.Length -ge 11) { break }
                    if ($bytes[0] -ne 0x16 -and [System.Text.Encoding]::ASCII.GetString($bytes).Contains("`r`n`r`n")) { break }
                }
                $bytes = $received.ToArray()
                if ($bytes.Length -eq 0) { continue }
                if ($bytes[0] -eq 0x16) { $State.Hello = $bytes; continue }
                $text = [System.Text.Encoding]::ASCII.GetString($bytes)
                $null = $State.Requests.Add($text)
                $route = $State.Routes[($text -split ' ')[1]]
                if ($null -eq $route) { $route = @{ Head = "HTTP/1.1 404 Not Found`r`nContent-Length: 0`r`nConnection: close"; Body = New-Object byte[] 0 } }
                if ($route.Then -ne 'Silent') {
                    $head = [System.Text.Encoding]::ASCII.GetBytes($route.Head + "`r`n`r`n")
                    $stream.Write($head, 0, $head.Length)
                    if ($route.Body.Length -gt 0) { $stream.Write($route.Body, 0, $route.Body.Length) }
                    $stream.Flush()
                }
                $clock = [System.Diagnostics.Stopwatch]::StartNew()
                if ($route.Then -eq 'Hold' -or $route.Then -eq 'Silent') {
                    while (-not $State.Stop -and $clock.Elapsed.TotalSeconds -lt 50) { Start-Sleep -Milliseconds 50 }
                }
                elseif ($route.Then -eq 'Trickle') {
                    while (-not $State.Stop -and $clock.Elapsed.TotalSeconds -lt 30) {
                        $stream.WriteByte(97)
                        $stream.Flush()
                        Start-Sleep -Milliseconds 200
                    }
                }
            }
            catch { $null = $_ }
            finally { $client.Close() }
        }
    }

    function script:Get-Bytes([string]$Text) { , [System.Text.Encoding]::ASCII.GetBytes($Text) }
    # A response; -Length $null leaves Content-Length out, so the body ends when the server closes.
    function script:Set-Route {
        param([string]$Target, [int]$Status = 200, [string[]]$Headers = @(), [byte[]]$Body = (New-Object byte[] 0), $Length = -1, [string]$Then = 'Close')
        $head = "HTTP/1.1 $Status Test"
        if ($null -ne $Length) {
            if ($Length -eq -1) { $Length = $Body.Length }
            $head += "`r`nContent-Length: $Length"
        }
        foreach ($header in $Headers) { $head += "`r`n$header" }
        $head += "`r`nConnection: close"
        $script:State.Routes[$Target] = @{ Head = $head; Body = $Body; Then = $Then }
    }
    function script:Set-ChunkedRoute([string]$Target, [string]$Chunks) {
        $script:State.Routes[$Target] = @{
            Head = "HTTP/1.1 200 Test`r`nTransfer-Encoding: chunked`r`nConnection: close"
            Body = (Get-Bytes $Chunks); Then = 'Close'
        }
    }
    function script:Get-HeaderValue([string]$Request, [string]$Name) {
        foreach ($line in ($Request -split "`r`n")) {
            if ($line -match ('^' + [regex]::Escape($Name) + ':\s*(.*)$')) { return $Matches[1] }
        }
    }
    function script:Get-Failure([scriptblock]$Call) {
        try { $null = & $Call }
        # A function that is not there is not the failure that a test asks for.
        catch [System.Management.Automation.CommandNotFoundException] { throw }
        catch { return $_ }
        $null
    }
}

AfterAll {
    [System.Net.WebRequest]::DefaultWebProxy = $script:OriginalProxy
}

Describe 'Invoke-SwReleaseRequest' {
    BeforeEach {
        $script:State = [hashtable]::Synchronized(@{
                Stop     = $false
                Hello    = $null
                Routes   = [hashtable]::Synchronized(@{})
                Requests = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
            })
        $script:Listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
        $script:Listener.Start()
        $script:Port = $script:Listener.LocalEndpoint.Port
        $script:Base = "http://127.0.0.1:$($script:Port)"
        $script:Shell = [System.Management.Automation.PowerShell]::Create()
        $null = $script:Shell.AddScript($script:ServerScript.ToString()).AddArgument($script:Listener).AddArgument($script:State)
        $script:Running = $script:Shell.BeginInvoke()
        [System.Net.WebRequest]::DefaultWebProxy = New-Object System.Net.WebProxy
        $script:SwReleaseSeconds = 600
    }
    AfterEach {
        $script:State.Stop = $true
        $null = $script:Running.AsyncWaitHandle.WaitOne(10000)
        $script:Shell.Dispose()
        $script:Listener.Stop()
        [System.Net.WebRequest]::DefaultWebProxy = $script:OriginalProxy
        $script:SwReleaseSeconds = 600
    }

    Context 'answers' {
        It 'LE-1 returns status and bytes of a 200' {
            $body = [byte[]](0..255)
            Set-Route '/file' -Body $body
            $result = Invoke-SwReleaseRequest -Address "$($script:Base)/file" -MaximumBytes 1000
            $result.Status | Should -Be 200
            $result.Location | Should -BeNullOrEmpty
            $result.RateRemaining | Should -BeNullOrEmpty
            $result.Bytes.Length | Should -Be 256
            [System.Convert]::ToBase64String([byte[]]$result.Bytes) | Should -BeExactly ([System.Convert]::ToBase64String($body))
            $script:State.Requests.Count | Should -Be 1
        }

        It 'LE-1 writes the body to -OutFile and returns no bytes' {
            $body = [byte[]](@(0..255) * 300)
            Set-Route '/file' -Body $body
            $out = [System.IO.Path]::Combine($TestDrive, 'download-' + [guid]::NewGuid().ToString('N'))
            $result = Invoke-SwReleaseRequest -Address "$($script:Base)/file" -MaximumBytes 100000 -OutFile $out
            $result.Status | Should -Be 200
            $result.Bytes | Should -BeNullOrEmpty
            [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($out)) | Should -BeExactly ([System.Convert]::ToBase64String($body))
        }

        It 'LE-1 returns a <Status> with its Location and does not follow it' -ForEach @(
            @{ Status = 301 }, @{ Status = 302 }, @{ Status = 303 }, @{ Status = 307 }, @{ Status = 308 }
        ) {
            Set-Route '/from' -Status $Status -Headers @("Location: $($script:Base)/to?x=1")
            Set-Route '/to?x=1' -Body (Get-Bytes 'followed')
            $result = Invoke-SwReleaseRequest -Address "$($script:Base)/from" -MaximumBytes 1000
            $result.Status | Should -Be $Status
            $result.Location | Should -BeExactly "$($script:Base)/to?x=1"
            $script:State.Requests.Count | Should -Be 1
        }

        It 'LE-1 returns status <Status> without throwing' -ForEach @(
            @{ Status = 403 }, @{ Status = 404 }, @{ Status = 429 }, @{ Status = 500 }, @{ Status = 503 }
        ) {
            Set-Route '/x' -Status $Status -Body (Get-Bytes 'no')
            $result = Invoke-SwReleaseRequest -Address "$($script:Base)/x" -MaximumBytes 1000
            $result.Status | Should -Be $Status
            $script:State.Requests.Count | Should -Be 1
        }

        It 'LE-1 returns the rate limit that is left as text ("<Left>", status <Status>)' -ForEach @(
            @{ Status = 403; Left = '0' }
            @{ Status = 200; Left = '59' }
        ) {
            Set-Route '/x' -Status $Status -Headers @("X-RateLimit-Remaining: $Left")
            $result = Invoke-SwReleaseRequest -Address "$($script:Base)/x" -MaximumBytes 1000
            $result.RateRemaining | Should -BeExactly $Left
        }

        It 'LE-5 does not ask again after an error' {
            Set-Route '/x' -Status 503 -Headers @('Retry-After: 1')
            $null = Invoke-SwReleaseRequest -Address "$($script:Base)/x" -MaximumBytes 1000
            Start-Sleep -Milliseconds 200
            $script:State.Requests.Count | Should -Be 1
        }
    }

    Context 'the request' {
        It 'LE-5 sends the agent name and no credentials, cookies or referrer' {
            Set-Route '/x'
            $null = Invoke-SwReleaseRequest -Address "$($script:Base)/x" -MaximumBytes 1000
            $request = $script:State.Requests[0]
            $request | Should -Match '^GET /x HTTP/1\.1'
            Get-HeaderValue $request 'User-Agent' | Should -BeExactly 'Sweepr-Setup'
            Get-HeaderValue $request 'Authorization' | Should -BeNullOrEmpty
            Get-HeaderValue $request 'Proxy-Authorization' | Should -BeNullOrEmpty
            Get-HeaderValue $request 'Cookie' | Should -BeNullOrEmpty
            Get-HeaderValue $request 'Referer' | Should -BeNullOrEmpty
            $request | Should -Not -Match 'application/vnd\.github'
        }

        It 'LE-5 keeps no cookie from one request to the next' {
            Set-Route '/x' -Headers @('Set-Cookie: session=1; Path=/')
            $null = Invoke-SwReleaseRequest -Address "$($script:Base)/x" -MaximumBytes 1000
            $null = Invoke-SwReleaseRequest -Address "$($script:Base)/x" -MaximumBytes 1000
            $script:State.Requests.Count | Should -Be 2
            Get-HeaderValue $script:State.Requests[1] 'Cookie' | Should -BeNullOrEmpty
        }

        It 'LE-5 asks the API for its JSON type and goes through the proxy that is set' {
            [System.Net.WebRequest]::DefaultWebProxy = New-Object System.Net.WebProxy($script:Base)
            $address = 'http://api.github.com/repos/brummilab/sweepr/releases?per_page=100'
            Set-Route $address -Body (Get-Bytes '[]')
            $result = Invoke-SwReleaseRequest -Address $address -MaximumBytes 1000
            $result.Status | Should -Be 200
            $script:State.Requests.Count | Should -Be 1
            Get-HeaderValue $script:State.Requests[0] 'Accept' | Should -BeExactly 'application/vnd.github+json'
        }

        It 'LE-5 does not ask a download host for the JSON type of the API' {
            [System.Net.WebRequest]::DefaultWebProxy = New-Object System.Net.WebProxy($script:Base)
            $address = 'http://github.com/brummilab/sweepr/releases/download/V1.0.0-windows/SHA256SUMS.txt'
            Set-Route $address -Body (Get-Bytes 'x')
            $null = Invoke-SwReleaseRequest -Address $address -MaximumBytes 1000
            $script:State.Requests.Count | Should -Be 1
            $script:State.Requests[0] | Should -Not -Match 'application/vnd\.github'
        }

        It 'LE-5 [W] does not answer a request for the Windows sign-in (<Scheme>)' -Skip:(-not $script:HostIsWindows) -ForEach @(
            @{ Scheme = 'NTLM' }, @{ Scheme = 'Negotiate' }
        ) {
            Set-Route '/x' -Status 401 -Headers @("WWW-Authenticate: $Scheme")
            $result = Invoke-SwReleaseRequest -Address "$($script:Base)/x" -MaximumBytes 1000
            $result.Status | Should -Be 401
            $script:State.Requests.Count | Should -Be 1
            Get-HeaderValue $script:State.Requests[0] 'Authorization' | Should -BeNullOrEmpty
        }
    }

    Context 'size limit' {
        It 'LE-5 accepts a body of exactly the limit' {
            Set-Route '/x' -Body (New-Object byte[] 70000)
            $result = Invoke-SwReleaseRequest -Address "$($script:Base)/x" -MaximumBytes 70000
            $result.Bytes.Length | Should -Be 70000
        }

        It 'LE-5 throws for a body one byte over the limit (<Label>)' -ForEach @(
            @{ Label = 'announced'; Length = -1 }
            @{ Label = 'not announced'; Length = $null }
        ) {
            Set-Route '/x' -Body (New-Object byte[] 70001) -Length $Length
            Get-Failure { Invoke-SwReleaseRequest -Address "$($script:Base)/x" -MaximumBytes 70000 } | Should -Not -BeNullOrEmpty
            $script:State.Requests.Count | Should -Be 1
        }

        It 'LE-5 throws for a body over the limit with -OutFile (<Label>)' -ForEach @(
            @{ Label = 'announced'; Length = -1 }
            @{ Label = 'not announced'; Length = $null }
        ) {
            Set-Route '/x' -Body (New-Object byte[] 200000) -Length $Length
            $out = [System.IO.Path]::Combine($TestDrive, 'big-' + [guid]::NewGuid().ToString('N'))
            Get-Failure { Invoke-SwReleaseRequest -Address "$($script:Base)/x" -MaximumBytes 70000 -OutFile $out } | Should -Not -BeNullOrEmpty
            if ([System.IO.File]::Exists($out)) { (New-Object System.IO.FileInfo($out)).Length | Should -BeLessThan 200000 }
        }

        It 'LE-5 throws for chunks that add up to more than the limit' {
            $chunk = "40`r`n" + ('a' * 64) + "`r`n"
            Set-ChunkedRoute '/x' ($chunk + $chunk + $chunk + "0`r`n`r`n")
            Get-Failure { Invoke-SwReleaseRequest -Address "$($script:Base)/x" -MaximumBytes 100 } | Should -Not -BeNullOrEmpty
        }

        # The server sends three bytes and waits: only the announced length can end this early.
        It 'LE-5 refuses an announced length over the limit before it reads the body (<Label>)' -ForEach @(
            @{ Label = 'to memory'; ToFile = $false }
            @{ Label = 'to a file'; ToFile = $true }
        ) {
            Set-Route '/x' -Body (Get-Bytes 'abc') -Length 10000000000 -Then 'Hold'
            $arguments = @{ Address = "$($script:Base)/x"; MaximumBytes = 1000 }
            if ($ToFile) { $arguments.OutFile = [System.IO.Path]::Combine($TestDrive, 'announced-' + [guid]::NewGuid().ToString('N')) }
            $clock = [System.Diagnostics.Stopwatch]::StartNew()
            Get-Failure { Invoke-SwReleaseRequest @arguments } | Should -Not -BeNullOrEmpty
            $clock.Elapsed.TotalSeconds | Should -BeLessThan 10
        }
    }

    Context 'network errors and time limits' {
        It 'LE-5 throws for a body that ends early (<Label>)' -ForEach @(
            @{ Label = 'to memory'; ToFile = $false }
            @{ Label = 'to a file'; ToFile = $true }
        ) {
            Set-Route '/x' -Body (Get-Bytes 'abc') -Length 100
            $arguments = @{ Address = "$($script:Base)/x"; MaximumBytes = 1000 }
            if ($ToFile) { $arguments.OutFile = [System.IO.Path]::Combine($TestDrive, 'short-' + [guid]::NewGuid().ToString('N')) }
            Get-Failure { Invoke-SwReleaseRequest @arguments } | Should -Not -BeNullOrEmpty
        }

        It 'LE-5 throws for a chunked body that ends early' {
            Set-ChunkedRoute '/x' "10`r`nabc"
            Get-Failure { Invoke-SwReleaseRequest -Address "$($script:Base)/x" -MaximumBytes 1000 } | Should -Not -BeNullOrEmpty
        }

        It 'LE-5 throws when nothing listens' {
            $closed = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
            $closed.Start()
            $port = $closed.LocalEndpoint.Port
            $closed.Stop()
            Get-Failure { Invoke-SwReleaseRequest -Address "http://127.0.0.1:$port/x" -MaximumBytes 1000 } | Should -Not -BeNullOrEmpty
        }

        It 'LE-5 ends a download that runs longer than SwReleaseSeconds' {
            Set-Route '/x' -Length $null -Then 'Trickle'
            $script:SwReleaseSeconds = 3
            $clock = [System.Diagnostics.Stopwatch]::StartNew()
            $failure = Get-Failure { Invoke-SwReleaseRequest -Address "$($script:Base)/x" -MaximumBytes 1000000 }
            $clock.Stop()
            $failure | Should -Not -BeNullOrEmpty
            $clock.Elapsed.TotalSeconds | Should -BeGreaterThan 2
            $clock.Elapsed.TotalSeconds | Should -BeLessThan 15
        }

        It 'LE-5 gives up after 30 seconds without <Label>' -ForEach @(
            @{ Label = 'a response'; Then = 'Silent' }
            @{ Label = 'further bytes of the body'; Then = 'Hold' }
        ) {
            Set-Route '/x' -Body (Get-Bytes 'abc') -Length 100 -Then $Then
            $clock = [System.Diagnostics.Stopwatch]::StartNew()
            $failure = Get-Failure { Invoke-SwReleaseRequest -Address "$($script:Base)/x" -MaximumBytes 1000 }
            $clock.Stop()
            $failure | Should -Not -BeNullOrEmpty
            $clock.Elapsed.TotalSeconds | Should -BeLessThan 45
        }
    }

    # The real request behind Get-SwReleaseContent; only the check of the address lets the local server pass.
    Context 'a download that cannot be written' {
        BeforeEach {
            Mock Test-SwReleaseAddress { $true }
            Set-Route '/x' -Body (New-Object byte[] 200000)
        }

        It 'LE-9 names the file and not GitHub when <Label>' -ForEach @(
            @{ Label = 'a folder is in its place'; Case = 'folder' }
            @{ Label = 'its folder is not there'; Case = 'nofolder' }
            @{ Label = 'another program holds it'; Case = 'held' }
        ) {
            $out = [System.IO.Path]::Combine($TestDrive, 'w-' + [guid]::NewGuid().ToString('N'))
            $held = $null
            if ($Case -eq 'folder') { $null = [System.IO.Directory]::CreateDirectory($out) }
            if ($Case -eq 'nofolder') { $out = [System.IO.Path]::Combine($out, 'package.zip') }
            if ($Case -eq 'held') { $held = [System.IO.File]::Open($out, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None) }
            try { $failure = Get-Failure { Get-SwReleaseContent -Address "$($script:Base)/x" -MaximumBytes 1000000 -OutFile $out } }
            finally { if ($held) { $held.Dispose() } }
            $failure.Exception.Message | Should -Match ('^Cannot use ' + [regex]::Escape($out) + ': .+\. Nothing was changed\.$')
        }

        # /dev/full opens and refuses every write, like a full disk. The link keeps the device out of reach.
        It 'LE-9 names the file and not GitHub when the disk is full' -Skip:($script:HostIsWindows) {
            $out = [System.IO.Path]::Combine($TestDrive, 'full-' + [guid]::NewGuid().ToString('N'))
            $null = New-Item -ItemType SymbolicLink -Path $out -Target '/dev/full' -ErrorAction Stop
            try {
                $failure = Get-Failure { Get-SwReleaseContent -Address "$($script:Base)/x" -MaximumBytes 1000000 -OutFile $out }
            }
            finally { [System.IO.File]::Delete($out) }
            $failure.Exception.Message | Should -Match ('^Cannot use ' + [regex]::Escape($out) + ': .+\. Nothing was changed\.$')
        }

        It 'LE-5 still says that GitHub cannot be reached when the download ends early' {
            Set-Route '/short' -Body (Get-Bytes 'abc') -Length 100
            $out = [System.IO.Path]::Combine($TestDrive, 'w-' + [guid]::NewGuid().ToString('N'))
            $failure = Get-Failure { Get-SwReleaseContent -Address "$($script:Base)/short" -MaximumBytes 1000 -OutFile $out }
            $failure.Exception.Message | Should -Match '^Cannot reach GitHub: .+\. Nothing was changed\.$'
        }
    }

    Context 'TLS' {
        BeforeEach {
            $script:SavedProtocol = [System.Net.ServicePointManager]::SecurityProtocol
        }
        AfterEach {
            [System.Net.ServicePointManager]::SecurityProtocol = $script:SavedProtocol
        }

        It 'LE-5 [W] leaves the TLS setting <Setting> as it was, after an answer and after an error' -Skip:(-not $script:HostIsWindows) -ForEach @(
            @{ Setting = 'Tls11' }, @{ Setting = 'Tls12' }, @{ Setting = 'SystemDefault' }
        ) {
            $value = [System.Enum]::Parse([System.Net.SecurityProtocolType], $Setting)
            [System.Net.ServicePointManager]::SecurityProtocol = $value
            Set-Route '/x'
            $null = Invoke-SwReleaseRequest -Address "$($script:Base)/x" -MaximumBytes 1000
            [System.Net.ServicePointManager]::SecurityProtocol | Should -Be $value
            Set-Route '/short' -Body (Get-Bytes 'abc') -Length 100
            $null = Get-Failure { Invoke-SwReleaseRequest -Address "$($script:Base)/short" -MaximumBytes 1000 }
            [System.Net.ServicePointManager]::SecurityProtocol | Should -Be $value
        }

        It 'LE-5 [W] offers TLS 1.2 in Windows PowerShell 5.1 when older protocols are set' -Skip:(-not ($script:HostIsWindows -and $script:IsDesktop)) {
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls11
            $null = Get-Failure { Invoke-SwReleaseRequest -Address "https://127.0.0.1:$($script:Port)/x" -MaximumBytes 1000 }
            $script:State.Hello | Should -Not -BeNullOrEmpty
            # Bytes 9 and 10 of the ClientHello are the highest version the client offers.
            ('{0:x2}{1:x2}' -f $script:State.Hello[9], $script:State.Hello[10]) | Should -BeExactly '0303'
            [System.Net.ServicePointManager]::SecurityProtocol | Should -Be ([System.Net.SecurityProtocolType]::Tls11)
        }
    }
}
