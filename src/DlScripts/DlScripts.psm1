# Loads the module: Core, Clients, Tools, then Cli, so a file only ever finds the layers below
# it already defined. Files define functions and constants; the only top-level calls they make
# are Register-DlCommand and Register-DlConfigDefaults, which is why Core/Registry.ps1 loads first.

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$dlProtocols = [Net.SecurityProtocolType]::Tls12
if ([Enum]::GetNames([Net.SecurityProtocolType]) -contains 'Tls13') {
    $dlProtocols = $dlProtocols -bor [Net.SecurityProtocolType]::Tls13
}
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor $dlProtocols

Add-Type -AssemblyName System.Net.Http

$dlCore = Join-Path $PSScriptRoot 'Core'
$dlTools = Join-Path $PSScriptRoot 'Tools'
$dlLoadOrder = @(Join-Path $dlCore 'Registry.ps1')
$dlLoadOrder += @(Get-ChildItem -LiteralPath $dlCore -Filter '*.ps1' -File |
        Where-Object { $_.Name -ne 'Registry.ps1' } |
        Sort-Object -Property Name | ForEach-Object { $_.FullName })
$dlLoadOrder += @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'Clients') -Filter '*.ps1' -File -Recurse |
        Sort-Object -Property FullName | ForEach-Object { $_.FullName })
foreach ($dlSub in 'Shared', 'Builtin') {
    $dlLoadOrder += @(Get-ChildItem -LiteralPath (Join-Path $dlTools $dlSub) -Filter '*.ps1' -File -Recurse |
            Sort-Object -Property FullName | ForEach-Object { $_.FullName })
}
$dlLoadOrder += @(Get-ChildItem -LiteralPath $dlTools -Filter '*.ps1' -File -Recurse |
        Where-Object { $_.FullName -notmatch '[\\/]Tools[\\/](Shared|Builtin)[\\/]' } |
        Sort-Object -Property FullName | ForEach-Object { $_.FullName })
$dlLoadOrder += @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'Cli') -Filter '*.ps1' -File -Recurse |
        Sort-Object -Property FullName | ForEach-Object { $_.FullName })

foreach ($dlFile in $dlLoadOrder) {
    . $dlFile
}
