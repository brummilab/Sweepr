# Sweepr - tests for lib\setup\release.ps1 as a file: what loading it does, its functions and their
# parameters, the block that quick-install.ps1 repeats, and rules that are checked on the syntax tree.
#
# Rule numbers in the test names (LE-, LF-, S-) number the rules and the safety invariants of the
# release download; LE- rules have further tests in the other SwRelease*.Tests.ps1 files.
#
# Nothing is started, nothing is downloaded, and only files below $TestDrive are written.

BeforeDiscovery {
    $script:Functions = @(
        @{ Name = 'Test-SwReleaseWindows'; Parameters = @() }
        @{ Name = 'Get-SwReleaseToken'; Parameters = @() }
        @{ Name = 'Read-SwReleaseRegistry'; Parameters = @('Hive', 'Path', 'Name') }
        @{ Name = 'Get-SwReleaseSession'; Parameters = @() }
        @{ Name = 'Get-SwReleaseLocalFolder'; Parameters = @() }
        @{ Name = 'Invoke-SwReleaseRequest'; Parameters = @('Address', 'MaximumBytes', 'OutFile') }
        @{ Name = 'Test-SwReleaseAddress'; Parameters = @('Address', 'Previous') }
        @{ Name = 'Get-SwReleaseContent'; Parameters = @('Address', 'MaximumBytes', 'OutFile') }
        @{ Name = 'Select-SwRelease'; Parameters = @('Json') }
        @{ Name = 'Get-SwReleaseChecksum'; Parameters = @('Text', 'FileName') }
        @{ Name = 'Get-SwReleaseArchiveProblem'; Parameters = @('Archive', 'Version') }
        @{ Name = 'Expand-SwReleaseArchive'; Parameters = @('Archive', 'Destination', 'Created') }
        @{ Name = 'Get-SwReleasePackage'; Parameters = @('Release', 'Created') }
        @{ Name = 'ConvertTo-SwReleaseArgument'; Parameters = @('Value') }
        @{ Name = 'Get-SwReleaseSystemFolder'; Parameters = @() }
        @{ Name = 'Start-SwReleaseProcess'; Parameters = @('FilePath', 'CommandLine') }
        @{ Name = 'Start-SwReleaseInstaller'; Parameters = @('Folder', 'Arguments') }
        @{ Name = 'Remove-SwReleaseWork'; Parameters = @('Created') }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:ReleaseFile = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'release.ps1')
    . $script:ReleaseFile

    $script:SourceText = [System.IO.File]::ReadAllText($script:ReleaseFile)
    $tokens = $null
    $errors = $null
    $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ReleaseFile, [ref]$tokens, [ref]$errors)
    $script:ParseErrors = @($errors)

    $script:Definitions = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true))
    $script:DefinedNames = @($script:Definitions | ForEach-Object { $_.Name })
    $script:Commands = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true))

    # The name of the function a node stands in, or '' at the top of the file.
    function script:Get-OwnerName($Node) {
        $current = $Node.Parent
        while ($null -ne $current) {
            if ($current -is [System.Management.Automation.Language.FunctionDefinitionAst]) { return $current.Name }
            $current = $current.Parent
        }
        ''
    }
    # The command behind a name, with aliases followed.
    function script:Resolve-CommandName([string]$Name) {
        $alias = @(Get-Alias -Name $Name -ErrorAction SilentlyContinue)
        if ($alias.Count -gt 0) { return [string]$alias[0].Definition }
        $Name
    }
    function script:Get-CommandPlaces([string[]]$Names) {
        foreach ($command in $script:Commands) {
            $name = $command.GetCommandName()
            if (-not $name) { continue }
            $resolved = Resolve-CommandName $name
            if ($Names -contains $resolved) {
                [pscustomobject]@{ Owner = (Get-OwnerName $command); Name = $resolved; Ast = $command; Line = $command.Extent.StartLineNumber }
            }
        }
    }
    # Every .NET type that the file names: [Type]::, [Type] casts and constraints, New-Object Type.
    function script:Get-TypePlaces {
        $nodes = $script:Ast.FindAll({
                param($n)
                $n -is [System.Management.Automation.Language.TypeExpressionAst] -or
                $n -is [System.Management.Automation.Language.TypeConstraintAst]
            }, $true)
        foreach ($node in $nodes) {
            [pscustomobject]@{ Owner = (Get-OwnerName $node); Name = [string]$node.TypeName.FullName; Line = $node.Extent.StartLineNumber }
        }
        foreach ($place in @(Get-CommandPlaces @('New-Object'))) {
            foreach ($element in @($place.Ast.CommandElements | Select-Object -Skip 1)) {
                if ($element -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                    [pscustomobject]@{ Owner = $place.Owner; Name = [string]$element.Value; Line = $place.Line }
                }
            }
        }
    }
    function script:Get-MemberCalls([string[]]$Names) {
        $nodes = $script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true)
        foreach ($node in $nodes) {
            if ($node.Member -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $Names -contains $node.Member.Value) {
                [pscustomobject]@{ Owner = (Get-OwnerName $node); Ast = $node; Line = $node.Extent.StartLineNumber }
            }
        }
    }
    function script:Format-Places($Places) {
        (@($Places | ForEach-Object { '{0} in "{1}" (line {2})' -f $_.Name, $_.Owner, $_.Line }) -join '; ')
    }
    function script:Get-ReleaseBlock {
        $text = $script:SourceText -replace "`r`n", "`n"
        $match = [regex]::Match($text, '(?ms)^# <release-functions>[ \t]*\n(.*?)^# </release-functions>[ \t]*$')
        if (-not $match.Success) { return $null }
        $match.Groups[1].Value
    }
    # Runs a script in a runspace of its own and returns everything it wrote on any stream.
    function script:Invoke-InFreshRunspace([string]$Script, [object[]]$Arguments) {
        $shell = [System.Management.Automation.PowerShell]::Create()
        try {
            $null = $shell.AddScript($Script)
            foreach ($argument in $Arguments) { $null = $shell.AddArgument($argument) }
            $output = @($shell.Invoke())
            [pscustomobject]@{
                Output   = $output
                Errors   = @($shell.Streams.Error)
                Warnings = @($shell.Streams.Warning)
                Verbose  = @($shell.Streams.Verbose)
                Debug    = @($shell.Streams.Debug)
                Info     = @($shell.Streams.Information)
            }
        }
        finally { $shell.Dispose() }
    }
}

Describe 'lib\setup\release.ps1' {
    BeforeEach {
        # What the file must not do says nothing about a file without the code.
        $script:DefinedNames | Should -Contain 'Get-SwReleasePackage'
    }

    Context 'loading' {
        It 'LE-1 parses without errors' {
            $script:ParseErrors.Count | Should -Be 0
        }

        It 'LE-1 writes nothing and makes no file when dot-sourced' {
            $folder = [System.IO.Path]::Combine($TestDrive, 'load')
            $null = [System.IO.Directory]::CreateDirectory($folder)
            $result = Invoke-InFreshRunspace 'param($File, $Folder) Set-Location -LiteralPath $Folder; . $File' @($script:ReleaseFile, $folder)
            $result.Errors.Count | Should -Be 0
            $result.Output.Count | Should -Be 0
            $result.Warnings.Count | Should -Be 0
            $result.Verbose.Count | Should -Be 0
            $result.Debug.Count | Should -Be 0
            $result.Info.Count | Should -Be 0
            @([System.IO.Directory]::GetFileSystemEntries($folder)).Count | Should -Be 0
        }

        It 'LE-1 holds only functions, variables of the script and assemblies at the top' {
            $top = @($script:Ast.EndBlock.Statements)
            $top.Count | Should -BeGreaterThan 0
            $other = @($top | Where-Object {
                    $statement = $_
                    -not (
                        $statement -is [System.Management.Automation.Language.FunctionDefinitionAst] -or
                        $statement -is [System.Management.Automation.Language.AssignmentStatementAst] -or
                        $statement.Extent.Text -match '^(\$null\s*=\s*)?Add-Type\s+-AssemblyName\s' )
                })
            @($other | ForEach-Object { $_.Extent.Text }) -join '; ' | Should -BeExactly ''
            $assigned = @($top | Where-Object { $_ -is [System.Management.Automation.Language.AssignmentStatementAst] } | ForEach-Object { $_.Left.Extent.Text })
            @($assigned | Where-Object { $_ -notmatch '^(\[[\w\.]+\])?\$(script:\w+|null)$' }) -join ', ' | Should -BeExactly ''
        }

        It 'LE-1 loads no other file' {
            $dots = @($script:Commands | Where-Object { $_.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot })
            $dots.Count | Should -Be 0
            @(Get-CommandPlaces @('Import-Module')).Count | Should -Be 0
        }

        It 'LE-5 starts with a limit of 600 seconds for a download' {
            $result = Invoke-InFreshRunspace 'param($File) . $File; $script:SwReleaseSeconds' @($script:ReleaseFile)
            $result.Output.Count | Should -Be 1
            $result.Output[0] | Should -Be 600
        }
    }

    Context 'functions' {
        It 'LE-1 defines <Name> with its parameters' -ForEach $script:Functions {
            $command = Get-Command -Name $Name -CommandType Function -ErrorAction Stop
            $common = @([System.Management.Automation.PSCmdlet]::CommonParameters) + @([System.Management.Automation.PSCmdlet]::OptionalCommonParameters)
            $own = @($command.Parameters.Keys | Where-Object { $common -notcontains $_ } | Sort-Object)
            ($own -join ',') | Should -Be ((@($Parameters) | Sort-Object) -join ',')
        }
    }

    Context 'the block that quick-install.ps1 repeats' {
        It 'LF-7 has one opening and one closing mark, in this order' {
            $open = @([regex]::Matches($script:SourceText, '(?m)^# <release-functions>[ \t]*\r?$'))
            $close = @([regex]::Matches($script:SourceText, '(?m)^# </release-functions>[ \t]*\r?$'))
            $open.Count | Should -Be 1
            $close.Count | Should -Be 1
            $open[0].Index | Should -BeLessThan $close[0].Index
        }

        It 'LF-7 holds every function of the file between the marks' {
            $start = $script:SourceText.IndexOf('# <release-functions>')
            $end = $script:SourceText.IndexOf('# </release-functions>')
            $start | Should -BeGreaterThan -1
            $outside = @($script:Definitions | Where-Object { $_.Extent.StartOffset -lt $start -or $_.Extent.EndOffset -gt $end })
            @($outside | ForEach-Object { $_.Name }) -join ', ' | Should -BeExactly ''
        }

        It 'LF-7 defines <Name> when only the block is loaded' -ForEach $script:Functions {
            $block = Get-ReleaseBlock
            $block | Should -Not -BeNullOrEmpty
            $result = Invoke-InFreshRunspace 'param($Block, $Name) . ([scriptblock]::Create($Block)); [bool](Get-Command -Name $Name -CommandType Function -ErrorAction SilentlyContinue)' @($block, $Name)
            $result.Output.Count | Should -Be 1
            $result.Output[0] | Should -BeTrue
        }

        It 'LF-7 sets the download limit inside the block' {
            $result = Invoke-InFreshRunspace 'param($Block) . ([scriptblock]::Create($Block)); $script:SwReleaseSeconds' @((Get-ReleaseBlock))
            $result.Output.Count | Should -Be 1
            $result.Output[0] | Should -Be 600
        }

        It 'LF-7 keeps the file ASCII, because quick-install.ps1 has to be' {
            $bytes = [System.IO.File]::ReadAllBytes($script:ReleaseFile)
            $start = 0
            if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $start = 3 }
            $high = 0
            for ($i = $start; $i -lt $bytes.Length; $i++) { if ($bytes[$i] -gt 127) { $high++ } }
            $bytes.Length | Should -BeGreaterThan 0
            $high | Should -Be 0
        }

        It 'LE-1 uses no syntax that Windows PowerShell 5.1 cannot read' {
            $newNodes = @($script:Ast.FindAll({ param($n) $n.GetType().Name -in @('TernaryExpressionAst', 'PipelineChainAst') }, $true))
            $newNodes.Count | Should -Be 0
            $tokens = $null
            $errors = $null
            $null = [System.Management.Automation.Language.Parser]::ParseFile($script:ReleaseFile, [ref]$tokens, [ref]$errors)
            $newTokens = @($tokens | Where-Object { [string]$_.Kind -in @('QuestionQuestion', 'QuestionQuestionEquals', 'QuestionDot', 'QuestionLBracket', 'AndAnd', 'OrOr') })
            $newTokens.Count | Should -Be 0
        }
    }

    Context 'what the code may call' {
        It 'S-10 runs only cmdlets and its own functions' {
            $bad = @(
                foreach ($command in $script:Commands) {
                    $name = $command.GetCommandName()
                    if (-not $name) {
                        # & and . are allowed in front of a script block only.
                        if ($command.CommandElements[0] -isnot [System.Management.Automation.Language.ScriptBlockExpressionAst]) {
                            'line {0}: {1}' -f $command.Extent.StartLineNumber, $command.Extent.Text
                        }
                        continue
                    }
                    if ($script:DefinedNames -contains $name) { continue }
                    # The debug line of the commands; it does not exist in the one-liner.
                    if ($name -eq 'Write-SwDebug') { continue }
                    $found = @(Get-Command -Name (Resolve-CommandName $name) -ErrorAction SilentlyContinue)
                    if ($found.Count -gt 0 -and ($found[0].CommandType -eq 'Cmdlet' -or
                            ($found[0].CommandType -eq 'Function' -and [string]$found[0].ModuleName -like 'Microsoft.PowerShell.*'))) { continue }
                    'line {0}: {1}' -f $command.Extent.StartLineNumber, $name
                }
            )
            $bad -join '; ' | Should -BeExactly ''
        }

        It 'S-10 S-15 calls no cmdlet that runs text, starts jobs or services, or ends processes' {
            $places = @(Get-CommandPlaces @('Invoke-Expression', 'Invoke-Command', 'Start-Job', 'Start-ThreadJob', 'Invoke-Item',
                    'Start-Process', 'Stop-Process', 'Restart-Computer', 'Stop-Computer', 'Register-ScheduledTask',
                    'New-Service', 'Start-Service', 'Stop-Service', 'Restart-Service', 'Invoke-CimMethod', 'Invoke-WmiMethod'))
            Format-Places $places | Should -BeExactly ''
            @(Get-MemberCalls @('Kill', 'InvokeScript', 'NewScriptBlock')).Count | Should -Be 0
        }

        It 'S-10 S-13 names the process types in Start-SwReleaseProcess only' {
            $places = @(Get-TypePlaces | Where-Object { $_.Name -match '(^|\.)Process(StartInfo)?$' })
            $places.Count | Should -BeGreaterThan 0
            Format-Places @($places | Where-Object { $_.Owner -ne 'Start-SwReleaseProcess' }) | Should -BeExactly ''
        }

        It 'S-8 reaches the network in Invoke-SwReleaseRequest only' {
            $network = '(^|\.)(WebClient|HttpClient|HttpClientHandler|HttpWebRequest|WebRequest|FtpWebRequest|TcpClient|UdpClient|Socket|Dns)$'
            $types = @(Get-TypePlaces | Where-Object { $_.Name -match $network })
            @($types | Where-Object { $_.Owner -eq 'Invoke-SwReleaseRequest' }).Count | Should -BeGreaterThan 0
            Format-Places @($types | Where-Object { $_.Owner -ne 'Invoke-SwReleaseRequest' }) | Should -BeExactly ''
            $cmdlets = @(Get-CommandPlaces @('Invoke-WebRequest', 'Invoke-RestMethod', 'Start-BitsTransfer', 'Test-Connection', 'Test-NetConnection'))
            Format-Places $cmdlets | Should -BeExactly ''
        }

        It 'LE-5 leaves the certificate check of Windows in place' {
            $script:SourceText | Should -Not -Match 'ServerCertificate|CertificatePolicy|SkipCertificateCheck|RemoteCertificateValidation'
        }

        It 'LE-2 compiles nothing: Add-Type is used with -AssemblyName only' {
            $bad = @(
                foreach ($place in @(Get-CommandPlaces @('Add-Type'))) {
                    $elements = @($place.Ast.CommandElements | Select-Object -Skip 1)
                    $parameters = @($elements | Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] } | ForEach-Object { $_.ParameterName })
                    $splatted = @($elements | Where-Object { $_ -is [System.Management.Automation.Language.VariableExpressionAst] -and $_.Splatted })
                    $named = @($parameters | Where-Object { 'AssemblyName'.StartsWith($_, [System.StringComparison]::OrdinalIgnoreCase) })
                    $others = @($parameters | Where-Object { $named -notcontains $_ -and $_ -ne 'ErrorAction' })
                    if ($named.Count -ne 1 -or $others.Count -gt 0 -or $splatted.Count -gt 0 -or
                        $elements[0] -isnot [System.Management.Automation.Language.CommandParameterAst]) {
                        'line {0}: {1}' -f $place.Line, $place.Ast.Extent.Text
                    }
                }
            )
            $bad -join '; ' | Should -BeExactly ''
            @(Get-TypePlaces | Where-Object { $_.Name -match 'CodeDom|Microsoft\.CSharp|Reflection\.Emit' }).Count | Should -Be 0
        }

        It 'S-3 takes nothing from an environment variable' {
            $variables = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] }, $true))
            $allowed = @('env:SWEEPR_DRY_RUN', 'env:SWEEPR_COMPONENTS', 'env:SWEEPR_DATA_DIR', 'env:SWEEPR_NO_OPLOG')
            $env = @($variables | Where-Object { $_.VariablePath.UserPath -match '^env:' -and $allowed -notcontains $_.VariablePath.UserPath })
            @($env | ForEach-Object { $_.Extent.Text }) -join ', ' | Should -BeExactly ''
            @($variables | Where-Object { $_.VariablePath.UserPath -eq 'HOME' }).Count | Should -Be 0
            @(Get-MemberCalls @('GetEnvironmentVariable', 'GetEnvironmentVariables', 'ExpandEnvironmentVariables', 'GetTempPath', 'GetTempFileName', 'GetFolderPath')).Count | Should -Be 0
            @(Get-CommandPlaces @('Get-SwBaseEnv', 'New-TemporaryFile')).Count | Should -Be 0
            $strings = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true))
            @($strings | Where-Object { $_.Value -match '^(env:|~($|[\\/]))' }).Count | Should -Be 0
        }

        It 'S-5 deletes in Remove-SwReleaseWork only' {
            $cmdlets = @(Get-CommandPlaces @('Remove-Item', 'Clear-Content', 'Clear-Item'))
            $members = @(Get-MemberCalls @('Delete', 'DeleteFile', 'DeleteDirectory'))
            @(@($cmdlets) + @($members) | Where-Object { $_.Owner -eq 'Remove-SwReleaseWork' }).Count | Should -BeGreaterThan 0
            $outside = @(@($cmdlets) + @($members) | Where-Object { $_.Owner -ne 'Remove-SwReleaseWork' })
            @($outside | ForEach-Object { 'line {0} in "{1}"' -f $_.Line, $_.Owner }) -join '; ' | Should -BeExactly ''
        }

        It 'S-5 never deletes recursively' {
            foreach ($place in @(Get-CommandPlaces @('Remove-Item'))) {
                $parameters = @($place.Ast.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] } | ForEach-Object { $_.ParameterName })
                @($parameters | Where-Object { 'Recurse'.StartsWith($_, [System.StringComparison]::OrdinalIgnoreCase) }) | Should -BeNullOrEmpty
                @($place.Ast.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.VariableExpressionAst] -and $_.Splatted }).Count | Should -Be 0
            }
            foreach ($call in @(Get-MemberCalls @('Delete', 'DeleteDirectory'))) {
                if ($call.Ast.Arguments.Count -ge 2) { $call.Ast.Arguments[1].Extent.Text | Should -BeExactly '$false' }
            }
        }

        It 'S-10 names no other source than the releases of the repository' {
            $strings = @($script:Ast.FindAll({
                        param($n)
                        $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
                        $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst]
                    }, $true) | ForEach-Object { [string]$_.Value })
            @($strings | Where-Object { $_ -match 'raw\.githubusercontent|codeload|/archive/|/zipball|/tarball|releases/latest|browser_download_url|\.git$' }) -join ', ' | Should -BeExactly ''
        }
    }
}
