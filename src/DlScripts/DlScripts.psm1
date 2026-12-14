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
Add-Type -AssemblyName System.Numerics

function Get-DlSourceFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Folder,
        [string]$Exclude = '^$'
    )

    $files = Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot $Folder) -Filter '*.ps1' -File -Recurse
    return @($files | Sort-Object -Property FullName | Where-Object { $_.FullName -notmatch $Exclude } | ForEach-Object { $_.FullName })
}

$dlLoadOrder = @(Join-Path $PSScriptRoot 'Core/Registry.ps1')
$dlLoadOrder += Get-DlSourceFile -Folder 'Core' -Exclude 'Registry\.ps1$'
$dlLoadOrder += Get-DlSourceFile -Folder 'Clients'
$dlLoadOrder += Get-DlSourceFile -Folder 'Tools/Shared'
$dlLoadOrder += Get-DlSourceFile -Folder 'Tools/Builtin'
$dlLoadOrder += Get-DlSourceFile -Folder 'Tools' -Exclude '[\\/]Tools[\\/](Shared|Builtin)[\\/]'
$dlLoadOrder += Get-DlSourceFile -Folder 'Cli'

foreach ($dlFile in $dlLoadOrder) {
    . $dlFile
}

# The loader's own leftovers are not module members.
Remove-Variable -Name dlProtocols, dlLoadOrder, dlFile -Scope Script
Remove-Item -LiteralPath Function:\Get-DlSourceFile
