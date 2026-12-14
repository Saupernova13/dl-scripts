# What the game tool makes of appnetica search results: only Steam folder versions (no repacks),
# in the site's order, so --pick numbers stay stable (ADR 0012).

$script:GAME_REPACK_PATTERN = '^(dec|fit|dodi|elamigos|r\.g\.|repack)'

function Test-GameSteamVersion {
    # True for a Steam folder version: a "steam" publication type or slug, and not a repack type.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowEmptyString()][string]$PublicationType = '',
        [AllowEmptyString()][string]$Slug = ''
    )

    if ($PublicationType -and $PublicationType -match $script:GAME_REPACK_PATTERN) {
        return $false
    }
    return ($PublicationType -match 'steam' -or $Slug -match 'steam')
}

function Get-GameCandidate {
    <#
    .SYNOPSIS
    Keeps the Steam folder versions of the search results, in the site's order, up to -Max.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Game,
        [Parameter(Mandatory)][int]$Max
    )

    $kept = @($Game | Where-Object { Test-GameSteamVersion -PublicationType $_.PublicationType -Slug $_.Slug })
    return @($kept | Select-Object -First $Max)
}
