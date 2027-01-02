# Sweepr - tests for the release archive in lib\setup\release.ps1: Get-SwReleaseArchiveProblem, which
# judges all entries before anything is written, and Expand-SwReleaseArchive.
#
# Rule numbers in the test names (LE-, S-) number the rules and the safety invariants of the release
# download.
#
# Platform notes:
#   - The archives are built in memory, also with entry names and sizes that no packer writes.
#     Files are written below $TestDrive only.
#   - Tests marked [W] describe Windows and run on Windows only.

BeforeDiscovery {
    $script:HostIsWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    Add-Type -AssemblyName System.IO.Compression
    $script:HasAttributes = $null -ne [System.IO.Compression.ZipArchiveEntry].GetProperty('ExternalAttributes')

    $script:BadNames = @(
        @{ Name = '../x' }, @{ Name = 'a/../../x' }, @{ Name = 'lib/../x' }, @{ Name = '..' }, @{ Name = '.' }, @{ Name = './x' },
        @{ Name = '/x' }, @{ Name = '//server/share/x' }, @{ Name = 'C:/x' }, @{ Name = 'C:x' }, @{ Name = '\\?\C:\x' },
        @{ Name = '..\x' }, @{ Name = 'lib\x.ps1' }, @{ Name = 'lib/..\..\x' }, @{ Name = '\x' },
        @{ Name = 'a./x' }, @{ Name = 'x.' }, @{ Name = 'x ' }, @{ Name = 'lib /x' }, @{ Name = 'a b' }, @{ Name = 'a//b' },
        @{ Name = 'NUL' }, @{ Name = 'nul.txt' }, @{ Name = 'lib/con.ps1' }, @{ Name = 'Aux/x' }, @{ Name = 'PRN' },
        @{ Name = 'COM1' }, @{ Name = 'com0.log' }, @{ Name = 'LPT9.tar.gz' },
        @{ Name = 'a:b' }, @{ Name = 'lib/x.ps1:stream' }, @{ Name = 'x*' }, @{ Name = 'x?' }, @{ Name = 'x|y' }, @{ Name = 'x<y>' },
        @{ Name = '.git/config' }, @{ Name = 'lib/.hidden' }, @{ Name = '-x' }, @{ Name = '~/x' }, @{ Name = '%TEMP%/x' },
        @{ Name = "x`ty" }, @{ Name = "x`ny" }, @{ Name = "x`n" }, @{ Name = "lib/a.ps1`n" }, @{ Name = "lib/a.ps1`r`n" }, @{ Name = "lib`n/x" }, @{ Name = "x$([char]0x00E4)" }, @{ Name = "x$([char]0x202E)cod.exe" }
    )

    $script:Required = @(
        @{ Name = 'install.ps1' }, @{ Name = 'sweepr.ps1' }, @{ Name = 'VERSION' }, @{ Name = 'bin/analyze.exe' },
        @{ Name = 'bin/status.exe' }, @{ Name = 'lib/setup/recovery.ps1' }, @{ Name = 'lib/setup/swap.ps1' }
    )
}

BeforeAll {
    Add-Type -AssemblyName System.IO.Compression
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'release.ps1'))

    $script:Open = New-Object System.Collections.Generic.List[object]

    function script:New-Entry([string]$Name, $Data = 'x', $Attributes = $null, [switch]$Stored) {
        if ($Data -is [string]) { $Data = [System.Text.Encoding]::ASCII.GetBytes($Data) }
        @{ Name = $Name; Data = [byte[]]$Data; Attributes = $Attributes; Stored = [bool]$Stored }
    }
    # The entries of a release that is in order.
    function script:Get-GoodEntries([string]$Version = '1.2.3') {
        New-Entry 'install.ps1'
        New-Entry 'sweepr.ps1'
        New-Entry 'VERSION' "$Version`n"
        New-Entry 'LICENSE'
        New-Entry 'README.md'
        New-Entry 'README.de.md'
        New-Entry 'NOTICE.md'
        New-Entry 'bin/clean.ps1'
        New-Entry 'bin/analyze.exe' 'MZ'
        New-Entry 'bin/status.exe' 'MZ'
        New-Entry 'lib/core/base.ps1'
        New-Entry 'lib/setup/recovery.ps1'
        New-Entry 'lib/setup/swap.ps1'
        New-Entry 'sw.exe' 'MZ'
        New-Entry 'cmd/sw/main.go'
        New-Entry 'go.mod'
    }
    # Writes Name over the equally long name of the entry Placeholder, in both of its headers.
    function script:Set-EntryName([byte[]]$Bytes, [string]$Placeholder, [string]$Name) {
        $new = [System.Text.Encoding]::UTF8.GetBytes($Name)
        $position = [System.BitConverter]::ToUInt32($Bytes, $Bytes.Length - 22 + 16)
        while ($Bytes[$position] -eq 0x50 -and $Bytes[$position + 2] -eq 1 -and $Bytes[$position + 3] -eq 2) {
            $nameLength = [System.BitConverter]::ToUInt16($Bytes, $position + 28)
            if ([System.Text.Encoding]::UTF8.GetString($Bytes, $position + 46, $nameLength) -ceq $Placeholder) {
                $header = [System.BitConverter]::ToUInt32($Bytes, $position + 42)
                [System.Array]::Copy($new, 0, $Bytes, $position + 46, $new.Length)
                [System.Array]::Copy($new, 0, $Bytes, $header + 30, $new.Length)
                return , $Bytes
            }
            $position += 46 + $nameLength + [System.BitConverter]::ToUInt16($Bytes, $position + 30) + [System.BitConverter]::ToUInt16($Bytes, $position + 32)
        }
        throw "no entry $Placeholder"
    }
    function script:New-ZipBytes([object[]]$Entries) {
        # The .NET of Windows PowerShell does not create an entry with these characters in its name.
        # Such a name is written with # in their place and put right in the bytes afterwards.
        $forbidden = '[\x00-\x1F"<>|]'
        $renamed = @{}
        $memory = New-Object System.IO.MemoryStream
        $archive = New-Object System.IO.Compression.ZipArchive($memory, [System.IO.Compression.ZipArchiveMode]::Create, $true)
        try {
            foreach ($item in $Entries) {
                $level = [System.IO.Compression.CompressionLevel]::Fastest
                if ($item.Stored) { $level = [System.IO.Compression.CompressionLevel]::NoCompression }
                $name = $item.Name -replace $forbidden, '#'
                if ($name -cne $item.Name) { $renamed[$name] = $item.Name }
                $entry = $archive.CreateEntry($name, $level)
                if ($null -ne $item.Attributes) { $entry.ExternalAttributes = [int]$item.Attributes }
                if ($item.Data.Length -gt 0) {
                    $stream = $entry.Open()
                    try { $stream.Write($item.Data, 0, $item.Data.Length) }
                    finally { $stream.Dispose() }
                }
            }
        }
        finally { $archive.Dispose() }
        $bytes = $memory.ToArray()
        foreach ($name in @($renamed.Keys)) { $bytes = Set-EntryName $bytes $name $renamed[$name] }
        , $bytes
    }
    # Changes the unpacked size that the central directory states for one entry.
    function script:Set-DeclaredSize([byte[]]$Bytes, [string]$Name, [long]$Size) {
        $position = [System.BitConverter]::ToUInt32($Bytes, $Bytes.Length - 22 + 16)
        while ($Bytes[$position] -eq 0x50 -and $Bytes[$position + 2] -eq 1 -and $Bytes[$position + 3] -eq 2) {
            $nameLength = [System.BitConverter]::ToUInt16($Bytes, $position + 28)
            $found = [System.Text.Encoding]::UTF8.GetString($Bytes, $position + 46, $nameLength)
            if ($found -ceq $Name) {
                [System.Array]::Copy([System.BitConverter]::GetBytes([uint32]$Size), 0, $Bytes, $position + 24, 4)
                return , $Bytes
            }
            $position += 46 + $nameLength + [System.BitConverter]::ToUInt16($Bytes, $position + 30) + [System.BitConverter]::ToUInt16($Bytes, $position + 32)
        }
        throw "no entry $Name"
    }
    # Gives one entry a negative unpacked size, in a ZIP64 field of the central directory.
    function script:Set-NegativeSize([byte[]]$Bytes, [string]$Name, [long]$Size) {
        $end = $Bytes.Length - 22
        $position = [System.BitConverter]::ToUInt32($Bytes, $end + 16)
        while ($Bytes[$position] -eq 0x50 -and $Bytes[$position + 2] -eq 1 -and $Bytes[$position + 3] -eq 2) {
            $nameLength = [System.BitConverter]::ToUInt16($Bytes, $position + 28)
            $extraLength = [System.BitConverter]::ToUInt16($Bytes, $position + 30)
            $commentLength = [System.BitConverter]::ToUInt16($Bytes, $position + 32)
            if ([System.Text.Encoding]::UTF8.GetString($Bytes, $position + 46, $nameLength) -ceq $Name) {
                $field = [byte[]](@(1, 0, 8, 0) + [System.BitConverter]::GetBytes($Size))
                $at = $position + 46 + $nameLength
                $result = [byte[]](@($Bytes[0..($at - 1)]) + @($field) + @($Bytes[($at + $extraLength)..($Bytes.Length - 1)]))
                [System.Array]::Copy([byte[]](255, 255, 255, 255), 0, $result, $position + 24, 4)
                [System.Array]::Copy([System.BitConverter]::GetBytes([uint16]$field.Length), 0, $result, $position + 30, 2)
                $newEnd = $result.Length - 22
                $directory = [System.BitConverter]::ToUInt32($result, $newEnd + 12) + $field.Length - $extraLength
                [System.Array]::Copy([System.BitConverter]::GetBytes([uint32]$directory), 0, $result, $newEnd + 12, 4)
                return , $result
            }
            $position += 46 + $nameLength + $extraLength + $commentLength
        }
        throw "no entry $Name"
    }
    function script:Open-Zip([byte[]]$Bytes) {
        $archive = New-Object System.IO.Compression.ZipArchive((New-Object System.IO.MemoryStream(, $Bytes)), [System.IO.Compression.ZipArchiveMode]::Read)
        $script:Open.Add($archive)
        $archive
    }
    function script:Get-Problem([object[]]$Entries, [string]$Version = '1.2.3') {
        Get-SwReleaseArchiveProblem -Archive (Open-Zip (New-ZipBytes $Entries)) -Version $Version
    }
}

AfterAll {
    foreach ($archive in $script:Open) { $archive.Dispose() }
}

Describe 'Get-SwReleaseArchiveProblem' {
    Context 'archives in order' {
        It 'LE-7 finds nothing in a release with the files of the release build' {
            Get-Problem (Get-GoodEntries) | Should -BeNullOrEmpty
        }

        It 'LE-7 finds nothing for entries of folders' {
            $entries = @((New-Entry 'bin/' ''), (New-Entry 'lib/' ''), (New-Entry 'lib/setup/' '')) + @(Get-GoodEntries)
            Get-Problem $entries | Should -BeNullOrEmpty
        }

        It 'LE-7 accepts a name of 200 characters' {
            $name = 'lib/' + ('a' * 192) + '.ps1'
            $name.Length | Should -Be 200
            Get-Problem (@(Get-GoodEntries) + (New-Entry $name)) | Should -BeNullOrEmpty
        }

        It 'LE-7 accepts names that only resemble device names' {
            $entries = @(Get-GoodEntries) + (New-Entry 'lib/console.ps1') + (New-Entry 'lib/nul_1.ps1') + (New-Entry 'lib/com10.ps1') + (New-Entry 'lib/x.nul')
            Get-Problem $entries | Should -BeNullOrEmpty
        }

        It 'LE-7 accepts a VERSION with "<Text>" around the version of the tag' -ForEach @(
            @{ Text = "1.2.3" }, @{ Text = "1.2.3`r`n" }, @{ Text = "  1.2.3  `n`n" }
        ) {
            $entries = @(Get-GoodEntries | Where-Object { $_.Name -ne 'VERSION' }) + (New-Entry 'VERSION' $Text)
            Get-Problem $entries | Should -BeNullOrEmpty
        }
    }

    Context 'entry names' {
        It 'LE-7 S-11 refuses the entry "<Name>"' -ForEach $script:BadNames {
            $archive = Open-Zip (New-ZipBytes (@(Get-GoodEntries) + (New-Entry $Name)))
            # Windows PowerShell's .NET does not read some of these names; Entries is then $null.
            if ($null -ne $archive.Entries) { $archive.Entries[$archive.Entries.Count - 1].FullName | Should -BeExactly $Name }
            $problem = Get-SwReleaseArchiveProblem -Archive $archive -Version '1.2.3'
            $problem | Should -Not -BeNullOrEmpty
            $problem | Should -BeOfType [string]
        }

        It 'LE-7 S-11 refuses an archive whose list of entries cannot be read' {
            # What PowerShell makes of an exception while reading the list: Entries is $null.
            $null = Get-Command Get-SwReleaseArchiveProblem -CommandType Function -ErrorAction Stop
            $archive = New-Object PSObject
            Add-Member -InputObject $archive -MemberType ScriptProperty -Name Entries -Value { throw 'unreadable' }
            Set-StrictMode -Version Latest
            # A reason or an exception: Get-SwReleasePackage turns both into the refusal.
            $refused = $false
            try { $refused = [bool](Get-SwReleaseArchiveProblem -Archive $archive -Version '1.2.3') }
            catch { $refused = $true }
            $refused | Should -BeTrue
        }

        It 'LE-7 refuses a name of 201 characters' {
            $name = 'lib/' + ('a' * 193) + '.ps1'
            Get-Problem (@(Get-GoodEntries) + (New-Entry $name)) | Should -Not -BeNullOrEmpty
        }

        It 'LE-7 refuses a folder entry with content' {
            Get-Problem (@(Get-GoodEntries) + (New-Entry 'lib/data/' 'abc')) | Should -Not -BeNullOrEmpty
        }

        It 'LE-7 refuses <Label>' -ForEach @(
            @{ Label = 'the same name twice'; Names = @('lib/a.ps1', 'lib/a.ps1') }
            @{ Label = 'A and a'; Names = @('A', 'a') }
            @{ Label = 'two spellings of a file in a folder'; Names = @('lib/a.ps1', 'lib/A.ps1') }
            @{ Label = 'a second spelling of a required file'; Names = @('LIB/Setup/Recovery.ps1') }
            @{ Label = 'a second spelling of install.ps1'; Names = @('Install.ps1') }
            @{ Label = 'a name that is a file and a folder'; Names = @('lib/x', 'lib/x/y.ps1') }
            @{ Label = 'a folder before a file of its name'; Names = @('lib/x/y.ps1', 'lib/x') }
            @{ Label = 'a file and a folder in two spellings'; Names = @('Lib/Core', 'lib/core/a.ps1') }
            @{ Label = 'a folder entry and a file of one name'; Names = @('lib/z/', 'lib/z') }
        ) {
            $extra = @(foreach ($name in $Names) { if ($name.EndsWith('/')) { New-Entry $name '' } else { New-Entry $name } })
            Get-Problem (@(Get-GoodEntries) + $extra) | Should -Not -BeNullOrEmpty
        }
    }

    Context 'links' {
        It 'LE-7 refuses an entry with <Label>' -Skip:(-not $script:HasAttributes) -ForEach @(
            @{ Label = 'the Unix type of a symbolic link'; Attributes = 0xA1FF0000 }
            @{ Label = 'the Windows attribute of a reparse point'; Attributes = 0x400 }
            @{ Label = 'the reparse point attribute among others'; Attributes = 0x420 }
        ) {
            Get-Problem (@(Get-GoodEntries) + (New-Entry 'lib/link' '../../x' -Attributes $Attributes)) | Should -Not -BeNullOrEmpty
        }

        It 'LE-7 accepts the attributes of <Label>' -Skip:(-not $script:HasAttributes) -ForEach @(
            @{ Label = 'a Unix file'; Name = 'lib/x.ps1'; Attributes = 0x81A40000 }
            @{ Label = 'a Unix folder'; Name = 'lib/d/'; Attributes = 0x41ED0010 }
            @{ Label = 'a Windows file'; Name = 'lib/x.ps1'; Attributes = 0x20 }
        ) {
            $data = 'x'
            if ($Name.EndsWith('/')) { $data = '' }
            Get-Problem (@(Get-GoodEntries) + (New-Entry $Name $data -Attributes $Attributes)) | Should -BeNullOrEmpty
        }
    }

    Context 'limits' {
        It 'LE-7 accepts 2000 entries and refuses 2001' {
            $good = @(Get-GoodEntries)
            $extra = @(for ($i = $good.Count; $i -lt 2000; $i++) { New-Entry "lib/many/f$i.ps1" '' })
            Get-Problem ($good + $extra) | Should -BeNullOrEmpty
            Get-Problem ($good + $extra + (New-Entry 'lib/many/last.ps1' '')) | Should -Not -BeNullOrEmpty
        }

        It 'LE-7 accepts 300 MiB unpacked and refuses one byte more' {
            $entries = @(Get-GoodEntries) + (New-Entry 'lib/big1') + (New-Entry 'lib/big2')
            $bytes = New-ZipBytes $entries
            $rest = 0
            foreach ($entry in @(Get-GoodEntries)) { $rest += $entry.Data.Length }
            $half = [long](150 * 1MB)
            $bytes = Set-DeclaredSize $bytes 'lib/big1' $half
            $bytes = Set-DeclaredSize $bytes 'lib/big2' ($half - $rest)
            Get-SwReleaseArchiveProblem -Archive (Open-Zip $bytes) -Version '1.2.3' | Should -BeNullOrEmpty
            $bytes = Set-DeclaredSize $bytes 'lib/big2' ($half - $rest + 1)
            Get-SwReleaseArchiveProblem -Archive (Open-Zip $bytes) -Version '1.2.3' | Should -Not -BeNullOrEmpty
        }

        It 'LE-7 refuses sizes that add up beyond 32 bits' {
            $bytes = New-ZipBytes (@(Get-GoodEntries) + (New-Entry 'lib/big1') + (New-Entry 'lib/big2'))
            $bytes = Set-DeclaredSize $bytes 'lib/big1' 4000000000
            $bytes = Set-DeclaredSize $bytes 'lib/big2' 4000000000
            Get-SwReleaseArchiveProblem -Archive (Open-Zip $bytes) -Version '1.2.3' | Should -Not -BeNullOrEmpty
        }
    }

    Context 'negative sizes' {
        It 'LE-7 S-11 refuses an entry with the size <Size>' -ForEach @(
            @{ Size = [long]-1 }, @{ Size = [long]-16 }, @{ Size = [long]::MinValue }, @{ Size = [long](-400MB) }
        ) {
            $bytes = New-ZipBytes (@(Get-GoodEntries) + (New-Entry 'lib/neg' 'abc' -Stored))
            $archive = Open-Zip (Set-NegativeSize $bytes 'lib/neg' $Size)
            # Windows PowerShell's .NET does not read such a list; Entries is then $null.
            if ($null -ne $archive.Entries) { $archive.Entries[$archive.Entries.Count - 1].Length | Should -Be $Size }
            Get-SwReleaseArchiveProblem -Archive $archive -Version '1.2.3' | Should -Not -BeNullOrEmpty
        }
    }

    Context 'names in the culture of the user' {
        # PowerShell keeps the culture of the first use of a pattern, so each culture has its own process.
        It 'LE-7 judges names without regard to the culture <Culture>' -ForEach @(
            @{ Culture = 'en-US' }, @{ Culture = 'tr-TR' }
        ) {
            $child = @'
param($ReleaseFile, $Culture)
[System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo($Culture)
Add-Type -AssemblyName System.IO.Compression
. $ReleaseFile
function Test-Name([string]$Extra) {
    $memory = New-Object System.IO.MemoryStream
    $archive = New-Object System.IO.Compression.ZipArchive($memory, [System.IO.Compression.ZipArchiveMode]::Create, $true)
    foreach ($name in 'install.ps1', 'sweepr.ps1', 'VERSION', 'LICENSE', 'bin/analyze.exe', 'bin/status.exe', 'lib/setup/recovery.ps1', 'lib/setup/swap.ps1', $Extra) {
        $stream = $archive.CreateEntry($name).Open()
        if ($name -ceq 'VERSION') { $stream.Write([System.Text.Encoding]::ASCII.GetBytes('1.2.3'), 0, 5) }
        $stream.Dispose()
    }
    $archive.Dispose()
    $memory.Position = 0
    $archive = New-Object System.IO.Compression.ZipArchive($memory, [System.IO.Compression.ZipArchiveMode]::Read)
    if (Get-SwReleaseArchiveProblem -Archive $archive -Version '1.2.3') { 'refused' } else { 'accepted' }
    $archive.Dispose()
}
# KELVIN SIGN, I WITH DOT ABOVE, DOTLESS I and LONG S: letters that a comparison without case can take for ASCII.
foreach ($code in 0x212A, 0x0130, 0x0131, 0x017F) {
    $letter = [string][char]$code
    '{0:x4} {1} {2} {3}' -f $code, (Test-Name "lib/$letter.ps1"), (Test-Name "$letter/x"), (Test-Name "lib/x$letter")
}
'ascii {0} {1} {2}' -f (Test-Name 'lib/INDEX.ps1'), (Test-Name 'bin/UNINSTALL.ps1'), (Test-Name 'lib/k.ps1')
'@
            $script = [System.IO.Path]::Combine($TestDrive, "culture-$Culture.ps1")
            [System.IO.File]::WriteAllText($script, $child)
            $exe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
            $release = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'release.ps1')
            $output = @(& $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $script $release $Culture)
            $expected = @(
                '212a refused refused refused'
                '0130 refused refused refused'
                '0131 refused refused refused'
                '017f refused refused refused'
                'ascii accepted accepted accepted'
            )
            $output -join "`n" | Should -BeExactly ($expected -join "`n")
        }
    }

    Context 'content' {
        It 'LE-7 reads the whole of a long VERSION, not its start' {
            $entries = @(Get-GoodEntries | Where-Object { $_.Name -ne 'VERSION' }) + (New-Entry 'VERSION' ('1.2.3' + (' ' * 200) + '9'))
            Get-Problem $entries | Should -Not -BeNullOrEmpty
        }

        It 'LE-7 accepts a VERSION that is padded to 100 bytes' {
            $entries = @(Get-GoodEntries | Where-Object { $_.Name -ne 'VERSION' }) + (New-Entry 'VERSION' ('1.2.3' + (' ' * 95)))
            Get-Problem $entries | Should -BeNullOrEmpty
        }

        It 'LE-7 refuses an archive without <Name>' -ForEach $script:Required {
            $entries = @(Get-GoodEntries | Where-Object { $_.Name -cne $Name })
            Get-Problem $entries | Should -Not -BeNullOrEmpty
        }

        It 'LE-7 refuses a required file that lies in a folder of the archive only' {
            $entries = @(Get-GoodEntries | ForEach-Object { New-Entry ('sweepr-1.2.3/' + $_.Name) $_.Data })
            Get-Problem $entries | Should -Not -BeNullOrEmpty
        }

        It 'LE-7 refuses the portable marker <Name>' -ForEach @(
            @{ Name = 'sweepr.portable' }, @{ Name = 'Sweepr.Portable' }
        ) {
            Get-Problem (@(Get-GoodEntries) + (New-Entry $Name '')) | Should -Not -BeNullOrEmpty
        }

        It 'LE-7 S-9 refuses the VERSION "<Text>" for the tag of 1.2.3' -ForEach @(
            @{ Text = '1.2.4' }, @{ Text = '1.2.2' }, @{ Text = '1.2.30' }, @{ Text = '11.2.3' }, @{ Text = 'V1.2.3' },
            @{ Text = '1.2.3-beta.1' }, @{ Text = "1.2.3`n9.9.9" }, @{ Text = '' }
        ) {
            $entries = @(Get-GoodEntries | Where-Object { $_.Name -ne 'VERSION' }) + (New-Entry 'VERSION' $Text)
            Get-Problem $entries | Should -Not -BeNullOrEmpty
        }

        It 'LE-7 writes nothing' {
            $folder = [System.IO.Path]::Combine($TestDrive, 'judge', 'inner')
            $null = [System.IO.Directory]::CreateDirectory($folder)
            $saved = [System.Environment]::CurrentDirectory
            Push-Location -LiteralPath $folder
            try {
                [System.Environment]::CurrentDirectory = $folder
                $null = Get-Problem (@(Get-GoodEntries) + (New-Entry '../x'))
                $null = Get-Problem (Get-GoodEntries)
            }
            finally {
                [System.Environment]::CurrentDirectory = $saved
                Pop-Location
            }
            @([System.IO.Directory]::GetFileSystemEntries([System.IO.Path]::Combine($TestDrive, 'judge'), '*', [System.IO.SearchOption]::AllDirectories)).Count | Should -Be 1
        }
    }
}

Describe 'Expand-SwReleaseArchive' {
    BeforeEach {
        $script:Work = [System.IO.Path]::Combine($TestDrive, 'x-' + [guid]::NewGuid().ToString('N'))
        $script:Files = [System.IO.Path]::Combine($script:Work, 'files')
        $null = [System.IO.Directory]::CreateDirectory($script:Files)
        $script:Created = New-Object System.Collections.Generic.List[string]

        function script:Expand-Bytes([byte[]]$Bytes) {
            Expand-SwReleaseArchive -Archive (Open-Zip $Bytes) -Destination $script:Files -Created $script:Created
        }
        function script:Get-ExpandError([byte[]]$Bytes) {
            try { $null = Expand-Bytes $Bytes }
            catch { return [string]$_.Exception.Message }
            ''
        }
        # Everything below the work folder, relative to it, with /.
        function script:Get-Tree([string]$Folder) {
            @([System.IO.Directory]::GetFileSystemEntries($Folder, '*', [System.IO.SearchOption]::AllDirectories) |
                ForEach-Object { $_.Substring($Folder.Length + 1).Replace('\', '/') } | Sort-Object)
        }
    }

    It 'LE-8 writes every file byte for byte' {
        $binary = [byte[]](@(0..255) * 1000)
        $entries = @(
            New-Entry 'install.ps1' "line`r`nline`n"
            New-Entry 'bin/analyze.exe' $binary
            New-Entry 'lib/a/b/c.ps1' ([byte[]](0xEF, 0xBB, 0xBF, 0x61))
            New-Entry 'lib/empty.ps1' ''
        )
        Expand-Bytes (New-ZipBytes $entries)
        foreach ($entry in $entries) {
            $path = $script:Files
            foreach ($part in $entry.Name.Split('/')) { $path = [System.IO.Path]::Combine($path, $part) }
            [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($path)) | Should -BeExactly ([System.Convert]::ToBase64String($entry.Data))
        }
        (Get-Tree $script:Files) -join ' ' | Should -BeExactly 'bin bin/analyze.exe install.ps1 lib lib/a lib/a/b lib/a/b/c.ps1 lib/empty.ps1'
    }

    It 'LE-8 writes nothing to the output' {
        $output = @(Expand-Bytes (New-ZipBytes @((New-Entry 'bin/a.ps1'))))
        $output.Count | Should -Be 0
    }

    It 'LE-10 enters each file and folder that it makes, a folder before its content' {
        Expand-Bytes (New-ZipBytes @((New-Entry 'lib/a/b/c.ps1'), (New-Entry 'lib/d/' ''), (New-Entry 'lib/a/e.ps1'), (New-Entry 'f.ps1')))
        $made = @([System.IO.Directory]::GetFileSystemEntries($script:Files, '*', [System.IO.SearchOption]::AllDirectories))
        $full = @($script:Created | ForEach-Object { [System.IO.Path]::GetFullPath($_) })
        foreach ($path in $made) { $full | Should -Contain $path }
        foreach ($path in $full) {
            $parent = [System.IO.Path]::GetDirectoryName($path)
            if ($full -contains $parent) { [array]::IndexOf($full, $parent) | Should -BeLessThan ([array]::IndexOf($full, $path)) }
        }
        Remove-SwReleaseWork -Created $script:Created
        @([System.IO.Directory]::GetFileSystemEntries($script:Files)).Count | Should -Be 0
    }

    It 'LE-8 S-11 writes nothing outside the folder for "<Name>"' -ForEach @(
        @{ Name = '../escape.txt' }
        @{ Name = 'lib/../../escape.txt' }
        # A sibling whose path starts with the text of the folder.
        @{ Name = '../files-other/escape.txt' }
    ) {
        $text = Get-ExpandError (New-ZipBytes @((New-Entry $Name 'outside')))
        $text | Should -Match '^The release archive was refused: .+\. Nothing was changed\.$'
        @(Get-Tree $script:Work | Where-Object { $_ -ne 'files' -and $_ -notlike 'files/*' }) -join ' ' | Should -BeExactly ''
    }

    It 'LE-8 S-11 writes nothing outside the folder for an absolute name' {
        $target = [System.IO.Path]::Combine($script:Work, 'absolute.txt')
        $text = Get-ExpandError (New-ZipBytes @((New-Entry ($target.Replace('\', '/')) 'outside')))
        $text | Should -Match '^The release archive was refused: .+\. Nothing was changed\.$'
        [System.IO.File]::Exists($target) | Should -BeFalse
    }

    It 'LE-8 S-11 [W] writes nothing outside the folder for a name with backslashes' -Skip:(-not $script:HostIsWindows) {
        $text = Get-ExpandError (New-ZipBytes @((New-Entry '..\escape.txt' 'outside')))
        $text | Should -Match '^The release archive was refused: '
        [System.IO.File]::Exists([System.IO.Path]::Combine($script:Work, 'escape.txt')) | Should -BeFalse
    }

    It 'LE-8 never replaces a file that is there' {
        $null = Get-Command Expand-SwReleaseArchive -CommandType Function -ErrorAction Stop
        $path = [System.IO.Path]::Combine($script:Files, 'a.ps1')
        [System.IO.File]::WriteAllText($path, 'mine')
        Get-ExpandError (New-ZipBytes @((New-Entry 'a.ps1' 'theirs'))) | Should -Not -BeNullOrEmpty
        [System.IO.File]::ReadAllText($path) | Should -BeExactly 'mine'
    }

    # .NET 10 ends the stream of an entry at the stated size; older versions hand out all of a stored
    # entry. The checksum of the whole archive has been confirmed before, so both ways will do.
    It 'LE-8 never writes more of an entry than the archive states, and refuses it or cuts it off' {
        $bytes = New-ZipBytes @((New-Entry 'a.bin' (New-Object byte[] 300000) -Stored))
        $bytes = Set-DeclaredSize $bytes 'a.bin' 1000
        $text = Get-ExpandError $bytes
        $path = [System.IO.Path]::Combine($script:Files, 'a.bin')
        if ($text) { $text | Should -Match '^The release archive was refused: .+\. Nothing was changed\.$' }
        else { [System.IO.File]::Exists($path) | Should -BeTrue }
        if ([System.IO.File]::Exists($path)) {
            (New-Object System.IO.FileInfo($path)).Length | Should -BeLessOrEqual 1000
            @($script:Created | ForEach-Object { [System.IO.Path]::GetFullPath($_) }) | Should -Contain $path
        }
    }

    It 'LE-8 refuses an entry whose stream yields more bytes than it states' {
        # A stand-in, because not every .NET lets a real archive do this.
        $entry = New-Object PSObject -Property @{ FullName = 'a.bin'; Length = [long]1000 }
        Add-Member -InputObject $entry -MemberType ScriptMethod -Name Open -Value { New-Object System.IO.MemoryStream(, (New-Object byte[] 300000)) }
        $archive = New-Object PSObject -Property @{ Entries = @($entry) }
        { Expand-SwReleaseArchive -Archive $archive -Destination $script:Files -Created $script:Created } |
            Should -Throw 'The release archive was refused: *. Nothing was changed.'
        $path = [System.IO.Path]::Combine($script:Files, 'a.bin')
        if ([System.IO.File]::Exists($path)) { (New-Object System.IO.FileInfo($path)).Length | Should -BeLessOrEqual 1000 }
    }

    It 'LE-8 refuses an entry with fewer bytes than it states' {
        $bytes = New-ZipBytes @((New-Entry 'a.bin' (New-Object byte[] 1000) -Stored))
        $bytes = Set-DeclaredSize $bytes 'a.bin' 5000
        Get-ExpandError $bytes | Should -Match '^The release archive was refused: .+\. Nothing was changed\.$'
    }
}
