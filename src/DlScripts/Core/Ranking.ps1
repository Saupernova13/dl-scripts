# Best-first ordering for the rankers. Sort-Object is not stable on Windows PowerShell 5.1, so items with
# the same score would come out shuffled; ties keep the site's order instead, so --pick numbers and the
# order candidates are tried in stay the same from run to run.

function Select-DlBestFirst {
    <#
    .SYNOPSIS
    Passes the piped items on, highest -Property first; items with equal values keep their input order.
    #>
    [CmdletBinding()]
    param(
        [Parameter(ValueFromPipeline)]$InputObject,
        [string]$Property = 'Score'
    )

    begin { $rows = New-Object System.Collections.ArrayList }
    process {
        if ($null -ne $InputObject) { [void]$rows.Add([pscustomobject]@{ Order = $rows.Count; Item = $InputObject }) }
    }
    end {
        $rows | Sort-Object -Property @{ Expression = { $_.Item.$Property }; Descending = $true }, Order | ForEach-Object { $_.Item }
    }
}
