# Sweepr - checks of the syntax tree of install.ps1: what the installer must not do itself.
#
# The file is only parsed, never run, and only when it has Invoke-SwSetupMain.

BeforeAll {
    $script:Installer = [System.IO.Path]::Combine((Split-Path -Parent $PSScriptRoot), 'install.ps1')
    $script:Ast = $null
    $script:Tokens = @()
    if ([System.IO.File]::Exists($script:Installer)) {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Installer, [ref]$tokens, [ref]$errors)
        $main = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-SwSetupMain' }, $true)
        if (@($errors).Count -eq 0 -and @($main).Count -eq 1) {
            $script:Ast = $ast
            $script:Tokens = @($tokens)
        }
    }

    function script:Find-Nodes([scriptblock]$Filter) { return @($script:Ast.FindAll($Filter, $true)) }
    function script:Get-CommandNames {
        return @(Find-Nodes { param($n) $n -is [System.Management.Automation.Language.CommandAst] } | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ })
    }
    function script:Get-MemberCalls {
        return @(Find-Nodes { param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] })
    }
    function script:Get-TypeNames {
        $types = @(Find-Nodes { param($n) $n -is [System.Management.Automation.Language.TypeExpressionAst] -or $n -is [System.Management.Automation.Language.TypeConstraintAst] } | ForEach-Object { $_.TypeName.FullName })
        $created = @(Find-Nodes { param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'New-Object' } | ForEach-Object { $_.Extent.Text })
        return @($types + $created)
    }
}

Describe 'Setup installer: the file' {
    BeforeEach {
        if ($null -eq $script:Ast) { throw 'install.ps1 is not the new installer: it is not checked' }
    }

    It 'LC-1 declares the parameters of the installer without positions' {
        $parameters = @{}
        foreach ($parameter in $script:Ast.ParamBlock.Parameters) { $parameters[$parameter.Name.VariablePath.UserPath] = $parameter.StaticType }
        @($parameters.Keys | Sort-Object) | Should -Be @('AddToPath', 'Components', 'InstallDir', 'NoPrompt', 'ShowHelp', 'Uninstall')
        $parameters['InstallDir'] | Should -Be ([string])
        $parameters['Components'] | Should -Be ([string[]])
        foreach ($name in 'AddToPath', 'NoPrompt', 'ShowHelp', 'Uninstall') { $parameters[$name] | Should -Be ([switch]) }
        $binding = @($script:Ast.ParamBlock.Attributes | Where-Object { $_.TypeName.Name -eq 'CmdletBinding' })
        $binding.Count | Should -Be 1
        $binding[0].NamedArguments.Extent.Text | Should -Match 'PositionalBinding\s*=\s*\$false'
    }

    It 'S-3 reads no environment variable but the ones of Sweepr' {
        $variables = @(Find-Nodes { param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] } | ForEach-Object { $_.VariablePath.UserPath })
        @($variables | Where-Object { $_ -eq 'HOME' -or ($_ -like 'env:*' -and $_ -notmatch '^env:(SWEEPR_DRY_RUN|SWEEPR_COMPONENTS|SWEEPR_DATA_DIR|SWEEPR_NO_OPLOG)$') }) | Should -BeNullOrEmpty
        $calls = @(Get-MemberCalls | Where-Object { [string]$_.Member.Value -match '^(GetEnvironmentVariables?|ExpandEnvironmentVariables|GetTempPath|GetFolderPath)$' } |
                Where-Object { [string]$_.Member.Value -ne 'GetEnvironmentVariable' -or $_.Extent.Text -notmatch "'(SWEEPR_DRY_RUN|SWEEPR_COMPONENTS|SWEEPR_DATA_DIR|SWEEPR_NO_OPLOG)'" } |
                ForEach-Object { $_.Extent.Text })
        $calls | Should -BeNullOrEmpty
        @(Find-Nodes { param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $n.Value -match '^(env:|~([\\/]|$))' }) | Should -BeNullOrEmpty
    }

    It 'S-5 has no call that deletes' {
        @(Get-CommandNames | Where-Object { $_ -match '^(Remove-Item|ri|rm|rmdir|rd|del|erase|Clear-Content)$' }) | Should -BeNullOrEmpty
        @(Get-MemberCalls | Where-Object { [string]$_.Member.Value -eq 'Delete' } | ForEach-Object { $_.Extent.Text }) | Should -BeNullOrEmpty
    }

    It 'S-8 opens no connection' {
        @(Get-CommandNames | Where-Object { $_ -match '^(Invoke-WebRequest|Invoke-RestMethod|iwr|irm|curl|wget|Start-BitsTransfer)(\.exe)?$' }) | Should -BeNullOrEmpty
        @(Get-TypeNames | Where-Object { $_ -match 'WebClient|HttpClient|HttpWebRequest|Net\.Sockets|WebRequest' }) | Should -BeNullOrEmpty
    }

    It 'S-10 starts no program, no Git and no shell' {
        @(Get-CommandNames | Where-Object { $_ -match '^(Start-Process|Start-Job|Invoke-Expression|iex|git|powershell|pwsh|cmd|reg|setx)(\.exe)?$' }) | Should -BeNullOrEmpty
        @(Get-TypeNames | Where-Object { $_ -match 'Diagnostics\.Process' }) | Should -BeNullOrEmpty
    }

    It 'S-15 ends no process and registers nothing' {
        @(Get-CommandNames | Where-Object { $_ -match '^(Stop-Process|kill|taskkill|Restart-Computer|Stop-Computer|Register-ScheduledTask|schtasks|New-Service|sc)(\.exe)?$' }) | Should -BeNullOrEmpty
        @(Get-MemberCalls | Where-Object { [string]$_.Member.Value -eq 'Kill' }) | Should -BeNullOrEmpty
    }

    It 'LC-5 leaves the registry to the integration module' {
        @(Get-CommandNames | Where-Object { $_ -match '^(Set-ItemProperty|New-ItemProperty|Remove-ItemProperty)$' }) | Should -BeNullOrEmpty
        @(Get-TypeNames | Where-Object { $_ -match 'Microsoft\.Win32\.Registry|^Registry(Key)?$' }) | Should -BeNullOrEmpty
        @(Get-MemberCalls | Where-Object { [string]$_.Member.Value -eq 'SetEnvironmentVariable' -and $_.Extent.Text -match "'User'|::User|'Machine'|::Machine" }) | Should -BeNullOrEmpty
    }

    It 'LC-1 has no syntax that Windows PowerShell 5.1 does not know' {
        @($script:Tokens | Where-Object { "$($_.Kind)" -match '^(QuestionQuestion|QuestionQuestionEquals|QuestionDot|QuestionLBracket|AndAnd|OrOr)$' }) | Should -BeNullOrEmpty
        @(Find-Nodes { param($n) $n.GetType().Name -match '^(TernaryExpressionAst|PipelineChainAst)$' }) | Should -BeNullOrEmpty
    }

    It 'LC-1 is ASCII or UTF-8 with a byte order mark' {
        $bytes = [System.IO.File]::ReadAllBytes($script:Installer)
        $marked = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
        ($marked -or @($bytes | Where-Object { $_ -gt 127 }).Count -eq 0) | Should -BeTrue
    }
}
