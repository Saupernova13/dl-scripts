<#
.SYNOPSIS
Runs PSScriptAnalyzer over the source with the repo's settings.
.DESCRIPTION
Exit code: 0 no findings, 1 findings, 2 PSScriptAnalyzer is not installed.
.PARAMETER Path
Files or folders to analyze. Defaults to the module source and dl.ps1.
#>
[CmdletBinding()]
param([string[]]$Path)

$repoRoot = Split-Path -Parent $PSScriptRoot
if (-not $Path) {
    $Path = @((Join-Path $repoRoot 'src'), (Join-Path $repoRoot 'dl.ps1'))
}
if (-not (Get-Module -ListAvailable -Name PSScriptAnalyzer)) {
    [Console]::Error.WriteLine('PSScriptAnalyzer is required: Install-Module PSScriptAnalyzer -Scope CurrentUser')
    exit 2
}
Import-Module PSScriptAnalyzer

$settings = Join-Path $repoRoot 'PSScriptAnalyzerSettings.psd1'
$findings = @(foreach ($target in $Path) {
        Invoke-ScriptAnalyzer -Path $target -Recurse -Settings $settings
    })
foreach ($finding in $findings) {
    Write-Output ('{0}:{1} [{2}] {3}: {4}' -f $finding.ScriptName, $finding.Line, $finding.Severity, $finding.RuleName, $finding.Message)
}
Write-Output ('{0} finding(s)' -f $findings.Count)
if ($findings.Count -gt 0) {
    exit 1
}
exit 0
