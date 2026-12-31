# Enforces docs/architecture.md: the layer rule, files that only define things, and text format.
# It parses the source and the tests with the PowerShell AST and never imports the module.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot 'TestHelpers.psm1') -Force
    $sourceRoot = Join-Path (Split-Path -Parent $PSScriptRoot) 'src/DlScripts'
    $script:LayerNames = @('Core', 'Clients', 'Tools', 'Cli')
    $script:ClientForbidden = @('Get-DlConfig*', '*-DlJob*', 'Resolve-DlDestination')
    $script:AllowedTopLevelCalls = @('Register-DlCommand', 'Register-DlConfigDefaults', 'Register-DlCleaner')

    function Get-LayerOf {
        param([string]$Path)
        $relative = $Path.Substring($sourceRoot.Length).TrimStart('\', '/')
        return $script:LayerNames.IndexOf(($relative -split '[\\/]')[0])
    }

    function Get-RelativePath {
        param([string]$Path)
        return $Path.Substring($sourceRoot.Length).TrimStart('\', '/').Replace('\', '/')
    }

    $script:Parsed = foreach ($file in (Get-ChildItem -LiteralPath $sourceRoot -Filter '*.ps1' -Recurse -File)) {
        $errors = $null
        $tokens = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
        [pscustomobject]@{
            Path     = Get-RelativePath -Path $file.FullName
            Layer    = Get-LayerOf -Path $file.FullName
            Ast      = $ast
            Errors   = @($errors)
        }
    }
    $script:FunctionLayer = @{}
    foreach ($entry in $script:Parsed) {
        $definitions = $entry.Ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
        foreach ($definition in $definitions) {
            if (-not $script:FunctionLayer.ContainsKey($definition.Name)) {
                $script:FunctionLayer[$definition.Name] = @()
            }
            $script:FunctionLayer[$definition.Name] += $entry
        }
    }

    function Get-CallSite {
        param($Entry)
        $calls = $Entry.Ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true)
        foreach ($call in $calls) {
            $name = $call.GetCommandName()
            if ($name) {
                [pscustomobject]@{ Name = $name; Line = $call.Extent.StartLineNumber; Entry = $Entry }
            }
        }
    }
}

Describe 'Architecture' {
    It 'has source files in every layer' {
        foreach ($layer in 0..3) {
            @($script:Parsed | Where-Object { $_.Layer -eq $layer }).Count | Should -BeGreaterThan 0 -Because "layer $($script:LayerNames[$layer]) has files"
        }
    }

    It 'parses every source file without errors' {
        $broken = @($script:Parsed | Where-Object { $_.Errors.Count -gt 0 } | ForEach-Object { "$($_.Path): $($_.Errors[0].Message)" })
        $broken | Should -BeNullOrEmpty
    }

    It 'never calls a function defined in a higher layer (Cli -> Tools -> Clients -> Core)' {
        $violations = foreach ($entry in $script:Parsed) {
            foreach ($call in (Get-CallSite -Entry $entry)) {
                if (-not $script:FunctionLayer.ContainsKey($call.Name)) { continue }
                $definedIn = @($script:FunctionLayer[$call.Name] | ForEach-Object { $_.Layer } | Sort-Object)[0]
                if ($definedIn -gt $entry.Layer) {
                    '{0}:{1} {2} calls {3}, defined in {4}' -f $entry.Path, $call.Line, $script:LayerNames[$entry.Layer], $call.Name, $script:LayerNames[$definedIn]
                }
            }
        }
        $violations | Should -BeNullOrEmpty
    }

    It 'keeps clients away from config, jobs and destinations' {
        $violations = foreach ($entry in @($script:Parsed | Where-Object { $_.Layer -eq 1 })) {
            foreach ($call in (Get-CallSite -Entry $entry)) {
                foreach ($pattern in $script:ClientForbidden) {
                    if ($call.Name -like $pattern) {
                        '{0}:{1} client calls {2}' -f $entry.Path, $call.Line, $call.Name
                    }
                }
            }
        }
        $violations | Should -BeNullOrEmpty
    }

    It 'defines every function once' {
        $duplicates = @($script:FunctionLayer.Keys | Where-Object { $script:FunctionLayer[$_].Count -gt 1 } |
                ForEach-Object { "$_ is defined in $(($script:FunctionLayer[$_] | ForEach-Object { $_.Path }) -join ', ')" })
        $duplicates | Should -BeNullOrEmpty
    }

    It 'lets files only define functions and constants, and register commands' {
        $violations = foreach ($entry in $script:Parsed) {
            foreach ($statement in $entry.Ast.EndBlock.Statements) {
                $isDefinition = $statement -is [System.Management.Automation.Language.FunctionDefinitionAst]
                $isConstant = $statement -is [System.Management.Automation.Language.AssignmentStatementAst]
                $isRegistration = $statement -is [System.Management.Automation.Language.PipelineAst] -and
                    $script:AllowedTopLevelCalls -contains $statement.PipelineElements[0].GetCommandName()
                if (-not ($isDefinition -or $isConstant -or $isRegistration)) {
                    '{0}:{1} top-level statement: {2}' -f $entry.Path, $statement.Extent.StartLineNumber, $statement.Extent.Text.Split("`n")[0].Trim()
                }
            }
        }
        $violations | Should -BeNullOrEmpty
    }

    It 'has no test that mocks an internal function' {
        $tests = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.Tests.ps1' -Recurse -File).FullName
        $violations = @(Get-DlTestMockViolation -Path $tests | ForEach-Object { '{0}:{1} mocks {2}' -f $_.File, $_.Line, $_.Command })
        $violations | Should -BeNullOrEmpty -Because "only tests/EdgeFunctions.psd1 and commands from outside the module may be mocked: $($violations -join '; ')"
    }

    It 'keeps every source file ASCII with CRLF line endings' {
        $sourceFiles = Get-ChildItem -Path (Join-Path $sourceRoot '*') -Recurse -File -Include '*.ps1', '*.psm1', '*.psd1', '*.cs'
        $violations = foreach ($file in $sourceFiles) {
            $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
            $text = [System.Text.Encoding]::GetEncoding(28591).GetString($bytes)
            $relative = Get-RelativePath -Path $file.FullName
            if ($bytes | Where-Object { $_ -gt 127 } | Select-Object -First 1) { "$relative has non-ASCII bytes" }
            if ([regex]::IsMatch($text, '(?<!\r)\n')) { "$relative has a bare LF" }
            if ([regex]::IsMatch($text, '\r(?!\n)')) { "$relative has a bare CR" }
        }
        $violations | Should -BeNullOrEmpty
    }
}
