# In Windows PowerShell 5.1 a typed catch between the first and the last one can also take the errors of
# the clauses after it, once the code is compiled. Calls in a test rarely get that far, so this reads the source.

BeforeDiscovery {
    $root = Split-Path -Parent $PSScriptRoot
    $script:Sources = @(
        foreach ($folder in 'lib', 'bin', 'scripts') { Get-ChildItem -LiteralPath (Join-Path $root $folder) -Recurse -File -Filter '*.ps1' }
        Get-ChildItem -LiteralPath $root -File -Filter '*.ps1'
    ) | ForEach-Object { @{ Name = $_.FullName.Substring($root.Length + 1); Path = $_.FullName } }
}

Describe 'Catch clauses' {
    BeforeAll {
        function script:Get-RiskyLine([System.Management.Automation.Language.Ast]$Ast) {
            $tries = $Ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.TryStatementAst] }, $true)
            foreach ($try in $tries) {
                for ($i = 1; $i -lt $try.CatchClauses.Count - 1; $i++) { $try.CatchClauses[$i].Extent.StartLineNumber }
            }
        }
    }

    It 'Finds a typed clause between two others, and only that' {
        $text = "try { 1 } catch [System.IO.FileNotFoundException] { 2 }`ncatch [System.IO.IOException] { 3 }`ncatch { 4 }`ntry { 1 } catch [System.IO.IOException] { 2 } catch { 3 }"
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($text, [ref]$null, [ref]$null)
        @(Get-RiskyLine $ast) | Should -Be @(2)
    }

    It 'Has no typed clause between two others in <Name>' -ForEach $script:Sources {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
        @(Get-RiskyLine $ast) | Should -BeNullOrEmpty
    }
}
