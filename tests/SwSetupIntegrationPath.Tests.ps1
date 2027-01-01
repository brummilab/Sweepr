# Sweepr - tests for the PATH side of lib\setup\integration.ps1: reading the user PATH, adding and removing one folder.
# The shortcut is tested in SwSetupIntegrationShortcut.
#
# The user PATH is never written: Set-SwSetupUserPath is mocked, and Get-SwSetupUserPath gets either a stand-in or a
# mocked Read-SwRegistryKey. The one exception runs only on Windows: there $script:SwSetupEnvironmentKey points both
# functions at a key of its own below HKCU, which is deleted again. Before any write the test checks that they use that
# variable, and that HKCU\Environment is the same afterwards.

BeforeDiscovery {
    $script:OnWindows = [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT

    $script:Functions = @(
        @{ Name = 'Get-SwSetupUserPath'; Parameters = @() }
        @{ Name = 'Set-SwSetupUserPath'; Parameters = @('Value', 'Kind') }
        @{ Name = 'Send-SwSetupEnvironmentChange'; Parameters = @() }
        @{ Name = 'Add-SwSetupPathEntry'; Parameters = @('Folder') }
        @{ Name = 'Remove-SwSetupPathEntry'; Parameters = @('Folder') }
        @{ Name = 'Get-SwSetupShortcut'; Parameters = @() }
        @{ Name = 'Write-SwSetupShortcutFile'; Parameters = @('Path', 'Target', 'Arguments', 'WorkingDirectory') }
        @{ Name = 'New-SwSetupShortcut'; Parameters = @('Folder') }
        @{ Name = 'Remove-SwSetupShortcut'; Parameters = @('Folder') }
    )
    $script:Appends = @(
        @{ Label = 'a value with variables and an empty entry'; Before = '%JAVA%\bin;;C:\x'; After = '%JAVA%\bin;;C:\x;D:\s' }
        @{ Label = 'a value that ends in a semicolon'; Before = 'C:\a;'; After = 'C:\a;D:\s' }
        @{ Label = 'an empty value'; Before = ''; After = 'D:\s' }
        @{ Label = 'a value with quotes and blanks'; Before = ' "C:\a b" ;C:\c\'; After = ' "C:\a b" ;C:\c\;D:\s' }
    )
    $script:Matching = @(
        @{ Entry = 'D:\s' }
        @{ Entry = 'd:\S' }
        @{ Entry = ' D:\s ' }
        @{ Entry = '"D:\s"' }
        @{ Entry = ' "D:\s\" ' }
        @{ Entry = 'D:\s\' }
        @{ Entry = 'D:\s\\' }
        @{ Entry = '%SWEEPR_TEST_DRIVE%\s' }
        @{ Entry = '"%SWEEPR_TEST_DRIVE%\s\"' }
    )
    $script:Different = @(
        @{ Entry = 'D:\st' }
        @{ Entry = 'D:\s2' }
        @{ Entry = 'D:\s\bin' }
        @{ Entry = 'D:\' }
        @{ Entry = 'E:\s' }
        @{ Entry = '%SWEEPR_TEST_UNDEFINED%\s' }
    )
    $script:Removals = @(
        @{ Label = 'a quoted entry between others'; Folder = 'D:\S\'; Before = 'C:\a;"D:\s";D:\st'; After = 'C:\a;D:\st' }
        @{ Label = 'the only entry'; Folder = 'D:\s'; Before = 'D:\s'; After = '' }
        @{ Label = 'the only entry with a semicolon'; Folder = 'D:\s'; Before = 'D:\s;'; After = '' }
        @{ Label = 'the first entry'; Folder = 'D:\s'; Before = 'D:\s;C:\a'; After = 'C:\a' }
        @{ Label = 'a middle entry'; Folder = 'D:\s'; Before = 'C:\a;D:\s;C:\b'; After = 'C:\a;C:\b' }
        @{ Label = 'the last entry before a semicolon'; Folder = 'D:\s'; Before = 'C:\a;D:\s;'; After = 'C:\a;' }
        @{ Label = 'every matching entry'; Folder = 'D:\s'; Before = 'D:\s;C:\a;d:\s\;"D:\S"'; After = 'C:\a' }
        @{ Label = 'entries beside empty ones'; Folder = 'D:\s'; Before = '%JAVA%\bin;;D:\s;;C:\x'; After = '%JAVA%\bin;;;C:\x' }
        @{ Label = 'an entry with a variable'; Folder = 'D:\s'; Before = '%SystemRoot%;%SWEEPR_TEST_DRIVE%\s;C:\a '; After = '%SystemRoot%;C:\a ' }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Module = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'integration.ps1')
    if ([System.IO.File]::Exists($script:Module)) { . $script:Module }

    $script:SavedTestDrive = [System.Environment]::GetEnvironmentVariable('SWEEPR_TEST_DRIVE')
    [System.Environment]::SetEnvironmentVariable('SWEEPR_TEST_DRIVE', 'D:')

    # Whether a function, with the functions of the module that it calls, takes the key from the variable, and whether
    # it also names the key Environment itself. The change notice names it for another purpose and is left out.
    function script:Get-KeyUse([string]$Name) {
        $null = Get-Command $Name -CommandType Function -ErrorAction Stop
        $use = [pscustomobject]@{ Reads = $false; Fixed = $false }
        $seen = @{}
        $queue = [System.Collections.Generic.Queue[string]]::new()
        $queue.Enqueue($Name)
        while ($queue.Count -gt 0) {
            $next = $queue.Dequeue()
            if ($seen.ContainsKey($next) -or $next -eq 'Send-SwSetupEnvironmentChange') { continue }
            $seen[$next] = $true
            $command = Get-Command $next -CommandType Function -ErrorAction SilentlyContinue
            if ($null -eq $command -or $command.ScriptBlock.File -ne $script:Module) { continue }
            foreach ($node in $command.ScriptBlock.Ast.FindAll({ param($n) $true }, $true)) {
                if ($node -is [System.Management.Automation.Language.VariableExpressionAst] -and $node.VariablePath.UserPath -match '(^|:)SwSetupEnvironmentKey$') { $use.Reads = $true }
                if ($node -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $node.Value -match '(^|\\)Environment\\?$') { $use.Fixed = $true }
                if ($node -is [System.Management.Automation.Language.CommandAst] -and $null -ne $node.GetCommandName()) { $queue.Enqueue($node.GetCommandName()) }
            }
        }
        return $use
    }
}

AfterAll {
    [System.Environment]::SetEnvironmentVariable('SWEEPR_TEST_DRIVE', $script:SavedTestDrive)
}

Describe 'Setup integration: loading' {
    It 'prints nothing and creates nothing when it is dot-sourced, and brings what it needs' {
        [System.IO.File]::Exists($script:Module) | Should -BeTrue
        $empty = Join-Path $TestDrive 'load'
        $null = [System.IO.Directory]::CreateDirectory($empty)
        $code = @"
`$ProgressPreference = 'SilentlyContinue'
Set-Location -LiteralPath '$($empty.Replace("'", "''"))'
. '$($script:Module.Replace("'", "''"))'
'loaded'
foreach (`$name in 'Get-SwSetupKnownFolder', 'Remove-SwSetupEntry', 'Test-SwSetupUnlinked', 'Read-SwRegistryKey') {
    if (-not (Get-Command `$name -ErrorAction SilentlyContinue)) { 'missing ' + `$name }
}
"@
        $encoded = [System.Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($code))
        $output = @(& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded)
        $output | Should -Be @('loaded')
        @([System.IO.Directory]::GetFileSystemEntries($empty)).Count | Should -Be 0
    }

    It 'declares <Name> with its parameters' -ForEach $script:Functions {
        $command = Get-Command $Name -CommandType Function -ErrorAction Stop
        foreach ($parameter in $Parameters) { $command.Parameters.Keys | Should -Contain $parameter }
    }
}

Describe 'Setup integration: reading the user PATH' {
    BeforeEach {
        $script:Key = @()
        Mock Read-SwRegistryKey {
            if ($Hive -cne 'CurrentUser' -or $Path -ne 'Environment') { throw "unexpected key $Hive $Path" }
            if ($null -eq $script:Key) { return $null }
            [pscustomobject]@{ Values = @($script:Key); SubKeyNames = [string[]]@() }
        }
    }

    It 'LC-5 reads the value unexpanded with the type <Kind>' -ForEach @(@{ Kind = 'ExpandString' }, @{ Kind = 'String' }) {
        $script:Key = @(
            [pscustomobject]@{ Name = 'TEMP'; Kind = 'String'; Data = 'C:\t' }
            [pscustomobject]@{ Name = 'Path'; Kind = $Kind; Data = '%JAVA%\bin;;C:\x' }
        )
        $result = Get-SwSetupUserPath
        $result.Value | Should -BeExactly '%JAVA%\bin;;C:\x'
        [string]$result.Kind | Should -BeExactly $Kind
    }

    It 'LC-5 finds the value whatever the case of its name' {
        $script:Key = @([pscustomobject]@{ Name = 'PATH'; Kind = 'String'; Data = 'C:\x' })
        (Get-SwSetupUserPath).Value | Should -BeExactly 'C:\x'
    }

    It 'LC-5 reports a value that is not there as Missing' {
        $script:Key = @([pscustomobject]@{ Name = 'TEMP'; Kind = 'String'; Data = 'C:\t' })
        $result = Get-SwSetupUserPath
        [string]$result.Kind | Should -BeExactly 'Missing'
        [string]$result.Value | Should -BeExactly ''
    }

    It 'LC-5 never reports a value for a key that is not there' {
        $null = Get-Command Get-SwSetupUserPath -ErrorAction Stop
        $script:Key = $null
        $result = $null
        try { $result = Get-SwSetupUserPath }
        catch { Write-Verbose ('refused: ' + $_.Exception.Message) }
        if ($null -ne $result) { [string]$result.Kind | Should -BeExactly 'Missing' }
    }

    It 'LC-5 throws for a value of the type <Kind>' -ForEach @(
        @{ Kind = 'DWord'; Data = 1 }
        @{ Kind = 'MultiString'; Data = @('C:\a', 'C:\b') }
        @{ Kind = 'Binary'; Data = [byte[]](1, 2) }
        @{ Kind = 'Unknown'; Data = 'x' }
    ) {
        $null = Get-Command Get-SwSetupUserPath -ErrorAction Stop
        $script:Key = @([pscustomobject]@{ Name = 'Path'; Kind = $Kind; Data = $Data })
        { Get-SwSetupUserPath } | Should -Throw
    }

    It 'LC-5 throws when the key cannot be read' {
        $null = Get-Command Get-SwSetupUserPath -ErrorAction Stop
        Mock Read-SwRegistryKey { throw 'access denied' }
        { Get-SwSetupUserPath } | Should -Throw
    }

    It 'LA-9 does not take a value whose name only looks like Path for the user PATH, under <Culture>' -ForEach @(
        @{ Culture = 'en-US' }
        @{ Culture = 'tr-TR' }
    ) {
        $script:Key = @(
            [pscustomobject]@{ Name = ('Pa' + [char]0x00AD + 'th'); Kind = 'String'; Data = 'C:\other' }
            [pscustomobject]@{ Name = 'Path'; Kind = 'ExpandString'; Data = 'C:\x' }
        )
        $saved = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::new($Culture)
            $result = Get-SwSetupUserPath
        }
        finally { [System.Threading.Thread]::CurrentThread.CurrentCulture = $saved }
        $result.Value | Should -BeExactly 'C:\x'
        $result.Kind | Should -BeExactly 'ExpandString'
    }
}

Describe 'Setup integration: the change notice' {
    It 'LC-5 never throws and writes nothing to the pipeline' {
        $output = @(Send-SwSetupEnvironmentChange)
        $output.Count | Should -Be 0
    }
}

Describe 'Setup integration: adding and removing a folder' {
    BeforeEach {
        $script:Value = ''
        $script:Kind = 'ExpandString'
        $script:Writes = [System.Collections.Generic.List[object]]::new()
        $script:Notices = 0
        Mock Get-SwSetupUserPath { [pscustomobject]@{ Value = $script:Value; Kind = $script:Kind } }
        Mock Set-SwSetupUserPath {
            $script:Writes.Add([pscustomobject]@{ Value = [string]$Value; Kind = [string]$Kind })
            $script:Value = [string]$Value
            $script:Kind = [string]$Kind
        }
        Mock Send-SwSetupEnvironmentChange { $script:Notices++ }
    }

    It 'LC-5 appends the folder to <Label>' -ForEach $script:Appends {
        $script:Value = $Before
        $result = @(Add-SwSetupPathEntry -Folder 'D:\s')
        $result | Should -BeExactly @('Added')
        $script:Writes.Count | Should -Be 1
        $script:Writes[0].Value | Should -BeExactly $After
        $script:Notices | Should -Be 1
    }

    It 'LC-5 keeps the type <Kind> of the value' -ForEach @(@{ Kind = 'String' }, @{ Kind = 'ExpandString' }) {
        $script:Value = 'C:\a'
        $script:Kind = $Kind
        $null = Add-SwSetupPathEntry -Folder 'D:\s'
        $script:Writes[0].Kind | Should -BeExactly $Kind
        $null = Remove-SwSetupPathEntry -Folder 'D:\s'
        $script:Writes[1].Kind | Should -BeExactly $Kind
    }

    It 'LC-5 creates a missing value as ExpandString' {
        $script:Kind = 'Missing'
        Add-SwSetupPathEntry -Folder 'D:\s' | Should -BeExactly 'Added'
        $script:Writes[0].Value | Should -BeExactly 'D:\s'
        $script:Writes[0].Kind | Should -BeExactly 'ExpandString'
    }

    It 'LC-5 leaves a value that already names the folder as <Entry>' -ForEach $script:Matching {
        $script:Value = 'C:\a;' + $Entry + ';C:\b'
        Add-SwSetupPathEntry -Folder 'D:\s' | Should -BeExactly 'Unchanged'
        $script:Writes.Count | Should -Be 0
        $script:Notices | Should -Be 0
    }

    It 'LC-5 removes the entry <Entry>' -ForEach $script:Matching {
        $script:Value = 'C:\a;' + $Entry + ';C:\b'
        Remove-SwSetupPathEntry -Folder 'D:\s' | Should -BeExactly 'Removed'
        $script:Value | Should -BeExactly 'C:\a;C:\b'
    }

    It 'LC-5 takes <Entry> for another folder' -ForEach $script:Different {
        $script:Value = 'C:\a;' + $Entry
        Remove-SwSetupPathEntry -Folder 'D:\s' | Should -BeExactly 'Unchanged'
        $script:Writes.Count | Should -Be 0
        Add-SwSetupPathEntry -Folder 'D:\s' | Should -BeExactly 'Added'
        $script:Value | Should -BeExactly ('C:\a;' + $Entry + ';D:\s')
    }

    It 'LC-5 finds the folder when it is given with a trailing separator' {
        $script:Value = 'D:\s'
        Add-SwSetupPathEntry -Folder 'D:\s\' | Should -BeExactly 'Unchanged'
        $script:Writes.Count | Should -Be 0
    }

    It 'LC-5 takes brackets in the folder name literally' {
        $script:Value = 'D:\s1'
        Remove-SwSetupPathEntry -Folder 'D:\s[1]' | Should -BeExactly 'Unchanged'
        Add-SwSetupPathEntry -Folder 'D:\s[1]' | Should -BeExactly 'Added'
        $script:Value | Should -BeExactly 'D:\s1;D:\s[1]'
        Remove-SwSetupPathEntry -Folder 'D:\s[1]' | Should -BeExactly 'Removed'
        $script:Value | Should -BeExactly 'D:\s1'
    }

    It 'LC-5 never removes a part of a quoted entry that holds a semicolon, <Label>' -ForEach @(
        @{ Label = 'the folder in its middle'; Quoted = '"D:\q;D:\s;D:\r"' }
        @{ Label = 'the folder at its start'; Quoted = '"D:\s;D:\r"' }
        @{ Label = 'the folder at its end'; Quoted = '"D:\q;D:\s"' }
    ) {
        $script:Value = 'C:\a;' + $Quoted + ';C:\b'
        Remove-SwSetupPathEntry -Folder 'D:\s' | Should -BeExactly 'Unchanged'
        $script:Writes.Count | Should -Be 0
        $script:Value = $Quoted + ';D:\s;C:\b'
        Remove-SwSetupPathEntry -Folder 'D:\s' | Should -BeExactly 'Removed'
        $script:Value | Should -BeExactly ($Quoted + ';C:\b')
    }

    It 'LC-5 does not take a part of a quoted entry for the folder' {
        $script:Value = '"D:\q;D:\s;D:\r"'
        Add-SwSetupPathEntry -Folder 'D:\s' | Should -BeExactly 'Added'
        $script:Value | Should -BeExactly '"D:\q;D:\s;D:\r";D:\s'
    }

    It 'LC-5 does not add a folder whose name holds a semicolon' {
        $script:Value = 'C:\a'
        $result = @(Add-SwSetupPathEntry -Folder 'D:\x;y')
        $result | Should -BeExactly @('Failed')
        $script:Writes.Count | Should -Be 0
        $script:Notices | Should -Be 0
        $script:Value | Should -BeExactly 'C:\a'
    }

    It 'LA-9 puts a semicolon before the folder when the value ends in <Label> after one, under <Culture>' -ForEach @(
        foreach ($culture in 'en-US', 'tr-TR') { @{ Label = 'a soft hyphen'; Code = 0x00AD; Culture = $culture } }
    ) {
        # The character is invisible, and a comparison that follows a culture would see the semicolon at the end.
        $script:Value = 'C:\a;' + [char]$Code
        $saved = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::new($Culture)
            Add-SwSetupPathEntry -Folder 'D:\s' | Should -BeExactly 'Added'
        }
        finally { [System.Threading.Thread]::CurrentThread.CurrentCulture = $saved }
        [string]::Equals($script:Value, ('C:\a;' + [char]$Code + ';D:\s'), [System.StringComparison]::Ordinal) | Should -BeTrue
    }

    It 'LA-9 does not take an entry that only looks like the folder for it: <Label>, under <Culture>' -ForEach @(
        foreach ($culture in 'en-US', 'tr-TR') {
            @{ Label = 'a dotted capital I'; Folder = 'D:\tools\init'; Entry = 'D:\tools\<0130>nit'; Culture = $culture }
            @{ Label = 'a soft hyphen'; Folder = 'D:\tools\init'; Entry = 'D:\tools\in<00AD>it'; Culture = $culture }
            @{ Label = 'a soft hyphen at its end'; Folder = 'D:\tools\init'; Entry = 'D:\tools\init<00AD>'; Culture = $culture }
            @{ Label = 'the Kelvin sign'; Folder = 'D:\kit'; Entry = 'D:\<212A>it'; Culture = $culture }
        }
    ) {
        $other = $Entry
        foreach ($code in 0x00AD, 0x0130, 0x212A) { $other = $other.Replace(('<{0:X4}>' -f $code), [string][char]$code) }
        $saved = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::new($Culture)
            $script:Value = $other
            Remove-SwSetupPathEntry -Folder $Folder | Should -BeExactly 'Unchanged'
            $script:Writes.Count | Should -Be 0
            Add-SwSetupPathEntry -Folder $Folder | Should -BeExactly 'Added'
        }
        finally { [System.Threading.Thread]::CurrentThread.CurrentCulture = $saved }
        [string]::Equals($script:Value, ($other + ';' + $Folder), [System.StringComparison]::Ordinal) | Should -BeTrue
    }

    It 'LA-9 knows the folder in capitals under a culture with another capital I' {
        $script:Value = 'C:\a;D:\TOOLS\INIT'
        $saved = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::new('tr-TR')
            Add-SwSetupPathEntry -Folder 'D:\tools\init' | Should -BeExactly 'Unchanged'
            Remove-SwSetupPathEntry -Folder 'D:\tools\init' | Should -BeExactly 'Removed'
        }
        finally { [System.Threading.Thread]::CurrentThread.CurrentCulture = $saved }
        $script:Value | Should -BeExactly 'C:\a'
    }

    It 'LC-5 removes <Label> and keeps every other character' -ForEach $script:Removals {
        $script:Value = $Before
        $result = @(Remove-SwSetupPathEntry -Folder $Folder)
        $result | Should -BeExactly @('Removed')
        $script:Writes.Count | Should -Be 1
        $script:Writes[0].Value | Should -BeExactly $After
        $script:Notices | Should -Be 1
    }

    It 'LC-5 removes only the entry of its own installation' {
        $script:Value = 'D:\one;D:\two'
        Remove-SwSetupPathEntry -Folder 'D:\one' | Should -BeExactly 'Removed'
        $script:Value | Should -BeExactly 'D:\two'
    }

    It 'LC-5 has nothing to remove from a missing value' {
        $script:Kind = 'Missing'
        Remove-SwSetupPathEntry -Folder 'D:\s' | Should -BeExactly 'Unchanged'
        $script:Writes.Count | Should -Be 0
    }

    It 'LC-5 never changes anything for an empty folder name' {
        $null = Get-Command Add-SwSetupPathEntry -ErrorAction Stop
        $script:Value = 'C:\a;;C:\b;'
        foreach ($name in 'Add-SwSetupPathEntry', 'Remove-SwSetupPathEntry') {
            try { $null = & $name -Folder '' }
            catch [System.Management.Automation.ParameterBindingException] { Write-Verbose 'refused' }
        }
        $script:Writes.Count | Should -Be 0
    }

    It 'LC-5 reads the value at every call' {
        $script:Value = 'C:\a'
        $null = Add-SwSetupPathEntry -Folder 'D:\s'
        $script:Value = 'C:\written\by\another\program'
        $null = Add-SwSetupPathEntry -Folder 'D:\t'
        $script:Value | Should -BeExactly 'C:\written\by\another\program;D:\t'
    }

    It 'LC-5 gives Failed and writes nothing when the value cannot be read' {
        Mock Get-SwSetupUserPath { throw 'access denied' }
        Add-SwSetupPathEntry -Folder 'D:\s' | Should -BeExactly 'Failed'
        Remove-SwSetupPathEntry -Folder 'D:\s' | Should -BeExactly 'Failed'
        $script:Writes.Count | Should -Be 0
        $script:Notices | Should -Be 0
    }

    It 'LC-5 gives Failed and sends no notice when the value cannot be written' {
        Mock Set-SwSetupUserPath { throw 'access denied' }
        $script:Value = 'C:\a'
        Add-SwSetupPathEntry -Folder 'D:\s' | Should -BeExactly 'Failed'
        $script:Value = 'C:\a;D:\s'
        Remove-SwSetupPathEntry -Folder 'D:\s' | Should -BeExactly 'Failed'
        $script:Notices | Should -Be 0
    }

    It 'LC-5 leaves the PATH of the running session as it is' {
        $upper = [System.Environment]::GetEnvironmentVariable('PATH')
        $mixed = [System.Environment]::GetEnvironmentVariable('Path')
        $script:Value = 'C:\a'
        $null = Add-SwSetupPathEntry -Folder 'D:\s'
        $null = Remove-SwSetupPathEntry -Folder 'D:\s'
        [System.Environment]::GetEnvironmentVariable('PATH') | Should -BeExactly $upper
        [System.Environment]::GetEnvironmentVariable('Path') | Should -BeExactly $mixed
    }
}

Describe 'Setup integration: the registry key of the PATH' {
    AfterEach { $script:SwSetupEnvironmentKey = 'Environment' }

    It 'LC-5 uses the key Environment unless the variable is changed' {
        $script:SwSetupEnvironmentKey | Should -BeExactly 'Environment'
    }

    It 'LC-5 reads the key that the variable names at the time of the call' {
        $script:Asked = [System.Collections.Generic.List[string]]::new()
        Mock Read-SwRegistryKey {
            $script:Asked.Add($Hive + '|' + $Path)
            [pscustomobject]@{ Values = @([pscustomobject]@{ Name = 'Path'; Kind = 'String'; Data = 'C:\x' }); SubKeyNames = [string[]]@() }
        }
        $script:SwSetupEnvironmentKey = 'Software\SweeprTest-first'
        $null = Get-SwSetupUserPath
        $script:SwSetupEnvironmentKey = 'Software\SweeprTest-second'
        $null = Get-SwSetupUserPath
        @($script:Asked) | Should -Be @('CurrentUser|Software\SweeprTest-first', 'CurrentUser|Software\SweeprTest-second')
    }

    It 'LC-5 takes the key of <Name> from the variable only' -ForEach @(@{ Name = 'Get-SwSetupUserPath' }, @{ Name = 'Set-SwSetupUserPath' }) {
        $use = Get-KeyUse $Name
        $use.Reads | Should -BeTrue
        $use.Fixed | Should -BeFalse
    }
}

Describe 'Setup integration: the PATH in a test key' {
    BeforeAll {
        function script:Get-UserHive { [Microsoft.Win32.Registry]::CurrentUser }

        # Every value of a key as one line with name, type and unexpanded data.
        function script:Read-RawKey([string]$KeyName) {
            $key = (Get-UserHive).OpenSubKey($KeyName)
            if ($null -eq $key) { return @() }
            try {
                @($key.GetValueNames() | Sort-Object | ForEach-Object {
                        $_ + '|' + $key.GetValueKind($_) + '|' + $key.GetValue($_, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                    })
            }
            finally { $key.Dispose() }
        }
        function script:Write-TestValue([string]$Data, [string]$Kind) {
            $key = (Get-UserHive).OpenSubKey($script:TestKey, $true)
            try { $key.SetValue('Path', $Data, [Microsoft.Win32.RegistryValueKind]$Kind) }
            finally { $key.Dispose() }
        }
        # Nothing is written before it is certain that the functions use the test key.
        function script:Assert-Redirected {
            foreach ($name in 'Get-SwSetupUserPath', 'Set-SwSetupUserPath') {
                $use = Get-KeyUse $name
                if (-not $use.Reads -or $use.Fixed) { throw "$name does not take the key from the variable only; nothing was called" }
            }
        }
    }
    BeforeEach {
        if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) {
            $script:TestKey = 'Software\SweeprTest-' + [guid]::NewGuid().ToString()
            (Get-UserHive).CreateSubKey($script:TestKey).Dispose()
            $script:Before = @(Read-RawKey 'Environment')
            $script:SwSetupEnvironmentKey = $script:TestKey
            Mock Send-SwSetupEnvironmentChange { }
        }
    }
    AfterEach {
        if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) {
            $script:SwSetupEnvironmentKey = 'Environment'
            (Get-UserHive).DeleteSubKeyTree($script:TestKey, $false)
            # Compared as a whole and without printing the values.
            $same = (@(Read-RawKey 'Environment') -join "`n") -ceq ($script:Before -join "`n")
            $same | Should -BeTrue -Because 'HKCU\Environment must be left as it was'
        }
    }

    It 'LC-5 writes a value of the type <Kind> and reads it back unexpanded' -Skip:(-not $script:OnWindows) -ForEach @(@{ Kind = 'String' }, @{ Kind = 'ExpandString' }) {
        Assert-Redirected
        Set-SwSetupUserPath -Value '%USERPROFILE%\bin;;C:\a' -Kind $Kind
        @(Read-RawKey $script:TestKey) | Should -BeExactly @('Path|' + $Kind + '|%USERPROFILE%\bin;;C:\a')
        $result = Get-SwSetupUserPath
        $result.Value | Should -BeExactly '%USERPROFILE%\bin;;C:\a'
        [string]$result.Kind | Should -BeExactly $Kind
    }

    It 'LC-5 adds and removes a folder in a value of the type <Kind> and keeps the other text' -Skip:(-not $script:OnWindows) -ForEach @(@{ Kind = 'String' }, @{ Kind = 'ExpandString' }) {
        Assert-Redirected
        Write-TestValue '%USERPROFILE%\bin;;C:\a' $Kind
        Add-SwSetupPathEntry -Folder 'C:\sweepr-test' | Should -BeExactly 'Added'
        @(Read-RawKey $script:TestKey) | Should -BeExactly @('Path|' + $Kind + '|%USERPROFILE%\bin;;C:\a;C:\sweepr-test')
        Remove-SwSetupPathEntry -Folder 'C:\sweepr-test' | Should -BeExactly 'Removed'
        @(Read-RawKey $script:TestKey) | Should -BeExactly @('Path|' + $Kind + '|%USERPROFILE%\bin;;C:\a')
    }

    It 'LC-5 creates a missing value as ExpandString and empties it without removing it' -Skip:(-not $script:OnWindows) {
        Assert-Redirected
        [string](Get-SwSetupUserPath).Kind | Should -BeExactly 'Missing'
        Add-SwSetupPathEntry -Folder 'C:\sweepr-test' | Should -BeExactly 'Added'
        @(Read-RawKey $script:TestKey) | Should -BeExactly @('Path|ExpandString|C:\sweepr-test')
        Remove-SwSetupPathEntry -Folder 'C:\sweepr-test' | Should -BeExactly 'Removed'
        @(Read-RawKey $script:TestKey) | Should -BeExactly @('Path|ExpandString|')
    }
}
