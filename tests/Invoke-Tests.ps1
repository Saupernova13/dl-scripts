<#
.SYNOPSIS
Runs the Pester tests: offline by default.
.DESCRIPTION
Run one area at a time (a file or a folder under tests/), never the whole suite in the
background or two runs at once. Exit code: 0 all passed, 1 a test failed, 2 Pester 5+ is missing.
.PARAMETER Path
A test file or folder. Defaults to the whole tests folder.
.PARAMETER Live
Also run the tests tagged Live, which touch the network.
.PARAMETER Quiet
Print only the one-line summary.
#>
[CmdletBinding()]
param(
    [string]$Path = $PSScriptRoot,
    [switch]$Live,
    [switch]$Quiet
)

$MINIMUM_PESTER_VERSION = [version]'5.0.0'
$pester = Get-Module -ListAvailable -Name Pester |
    Where-Object { $_.Version -ge $MINIMUM_PESTER_VERSION } |
    Sort-Object -Property Version -Descending | Select-Object -First 1
if (-not $pester) {
    [Console]::Error.WriteLine('Pester 5 or later is required: Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser -Force -SkipPublisherCheck')
    exit 2
}
Import-Module $pester -Force

$configuration = New-PesterConfiguration
$configuration.Run.Path = $Path
$configuration.Run.PassThru = $true
if (-not $Live) {
    $configuration.Filter.ExcludeTag = @('Live')
}
$configuration.Output.Verbosity = if ($Quiet) { 'None' } else { 'Normal' }

$result = Invoke-Pester -Configuration $configuration
Write-Output ('Passed: {0}  Failed: {1}  Skipped: {2}' -f $result.PassedCount, $result.FailedCount, $result.SkippedCount)
if ($result.Result -eq 'Passed') {
    exit 0
}
exit 1
