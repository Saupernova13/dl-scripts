# Where comics land: <root>/<Series>/<file>, the series folder reused when it exists under a
# slightly different spelling.

$script:COMIC_DEFAULT_FOLDER = 'Comics'

function Get-ComicSeriesFolder {
    <#
    .SYNOPSIS
    The folder a series is filed in under -Root: an existing spelling of it, else <Root>/<series name>.
    .DESCRIPTION
    Falls back to the query's words, then to 'Comics', when the series name has nothing usable.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Series,
        [Parameter(Mandatory)][string]$Query
    )

    foreach ($name in @($Series, $Query, $script:COMIC_DEFAULT_FOLDER)) {
        try {
            return (Resolve-DlChildFolder -Parent $Root -Name $name)
        } catch {
            Write-DlLog -Level DEBUG -Message "'$name' is not usable as a folder name: $($_.Exception.Message)"
        }
    }
}
