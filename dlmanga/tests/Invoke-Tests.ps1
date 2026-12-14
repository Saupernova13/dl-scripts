# Test runner for dlmanga.
#
#   .\dlmanga\tests\Invoke-Tests.ps1           offline unit tests (a few seconds)
#
# Every test runs against fixtures captured from weebcentral.com and nyaa.si; nothing here
# touches the network. Exits non-zero when anything fails, so it can gate a commit.

[CmdletBinding()]
param(
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'

$pester = Get-Module -ListAvailable Pester |
          Where-Object { $_.Version -ge [version]'5.0.0' } |
          Sort-Object Version -Descending | Select-Object -First 1
if (-not $pester) {
    Write-Host "Pester 5+ is required. Install it with:" -ForegroundColor Yellow
    Write-Host "  Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser -Force -SkipPublisherCheck" -ForegroundColor Yellow
    exit 2
}
Import-Module $pester.Path -Force

$config = New-PesterConfiguration
$config.Run.Path      = $PSScriptRoot
$config.Run.PassThru  = $true
$config.Output.Verbosity = $(if ($Quiet) { 'Normal' } else { 'Detailed' })

$result = Invoke-Pester -Configuration $config

Write-Host ""
Write-Host ("{0} passed, {1} failed, {2} skipped" -f $result.PassedCount, $result.FailedCount, $result.SkippedCount) `
    -ForegroundColor $(if ($result.FailedCount -gt 0) { 'Red' } else { 'Green' })

exit $(if ($result.FailedCount -gt 0) { 1 } else { 0 })
