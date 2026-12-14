# dl config: the effective config with where each value came from, or a starter file.

function Format-DlConfigValue {
    [CmdletBinding()]
    [OutputType([string])]
    param($Value)

    if ($null -eq $Value) {
        return '(unset)'
    }
    if ($Value -is [string]) {
        return $Value
    }
    return (ConvertTo-Json -InputObject $Value -Compress -Depth 5)
}

function ConvertTo-DlConfigItem {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Row)

    $label = '{0} = {1} ({2})' -f $Row.Key, (Format-DlConfigValue -Value $Row.Value), $Row.Source
    return (Add-Member -InputObject ($Row | Select-Object -Property Key, Value, Source) -NotePropertyName label -NotePropertyValue $label -PassThru)
}

function Invoke-DlConfig {
    <#
    .SYNOPSIS
    Shows the effective config and where each value comes from, or writes a starter config.json.
    .PARAMETER Init
    Write config.json with every default instead of showing the config.
    .PARAMETER Force
    With --init, overwrite an existing config.json.
    #>
    [CmdletBinding()]
    param(
        [switch]$Init,
        [switch]$Force
    )

    if ($Init) {
        $path = New-DlConfigFile -Force:$Force
        return (New-DlResult -Tool 'config' -Status saved -Title 'config.json' -Message "Wrote $path" -Data @{ paths = @($path) })
    }
    $items = @(Get-DlConfigReport | ForEach-Object { ConvertTo-DlConfigItem -Row $_ })
    return (New-DlResult -Tool 'config' -Status listed -Title 'Config' -Message "$($items.Count) settings" -Data @{ items = $items })
}

Register-DlCommand -Name 'config' -Function 'Invoke-DlConfig' -Summary 'Show the effective config, or write a starter config.json'
