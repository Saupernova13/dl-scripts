# dl game: a PC game from appnetica.com. The .torrent of the chosen Steam version goes to qBittorrent
# (ADR 0012: --list, --pick). Needs the stored appnetica login (dl credential set appnetica) to download.

Register-DlConfigDefaults -Section 'game' -Values @{
    maxResults = 10
    baseUrl    = 'https://appnetica.com'
}

function Get-GameListItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Candidate,
        [Parameter(Mandatory)][string]$Root
    )

    $index = 0
    foreach ($candidate in $Candidate) {
        $index++
        $default = $index -eq 1
        [pscustomobject]@{
            index = $index; title = $candidate.Title; type = $candidate.PublicationType; url = $candidate.Url
            path = $Root; picked = $default
            label = "[$index] $($candidate.Title) | $($candidate.PublicationType) | $($candidate.Url)" + $(if ($default) { ' <- chosen without --pick' } else { '' })
        }
    }
}

function Save-GameTorrentCopy {
    # When qBittorrent refuses the upload, keeps the .torrent in Downloads so it can be added by hand; returns its path.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][byte[]]$Bytes,
        [Parameter(Mandatory)][string]$Name
    )

    $folder = Initialize-DlDirectory -Path (Join-Path (Get-DlHomeDir) 'Downloads')
    $path = Join-Path $folder $Name
    [System.IO.File]::WriteAllBytes($path, $Bytes)
    return $path
}

function Start-GameTorrent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Candidate,
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$BaseUrl
    )

    $login = Get-DlCredential -Name 'appnetica'
    $session = Connect-Appnetica -Email $login.UserName -Password (ConvertFrom-DlSecret -Secret $login.Secret) -BaseUrl $BaseUrl
    $link = Get-AppneticaDownloadUrl -Session $session -GameUrl $Candidate.Url -BaseUrl $BaseUrl
    if (-not $link) {
        throw "No download link on $($Candidate.Url); the game may be unavailable."
    }
    $bytes = Get-AppneticaTorrent -Session $session -Url $link
    if (@($bytes).Count -eq 0) {
        throw "The torrent file for $($Candidate.Title) came back empty."
    }
    $name = "$($Candidate.Slug).torrent"
    try {
        return (Add-DlTorrent -Tool 'game' -Title $Candidate.Title -TorrentBytes $bytes -TorrentName $name -SavePath $Root -Data @{ url = $Candidate.Url; type = $Candidate.PublicationType })
    } catch {
        $saved = Save-GameTorrentCopy -Bytes $bytes -Name $name
        Write-DlLog -Level WARN -Message "Saved the torrent file to $saved so you can add it to qBittorrent by hand."
        throw
    }
}

function Invoke-DlGame {
    <#
    .SYNOPSIS
    A PC game from appnetica.com: the .torrent of its Steam folder version to qBittorrent.
    .DESCRIPTION
    Searches appnetica and keeps the Steam folder versions (repacks and other stores are skipped),
    then logs in with the stored appnetica credential and sends the chosen game's .torrent file to
    qBittorrent, which saves into the game library root. --list shows the numbered games and needs
    no login; --pick <n> takes one. Store the login once with: dl credential set appnetica
    .PARAMETER Query
    The game's title.
    .PARAMETER List
    Show the numbered games (the default marked) and download nothing.
    .PARAMETER Pick
    Download this game from the --list numbering instead of the first.
    .PARAMETER Dest
    The library root to save into; the default is the drive registry's choice for PC games.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromRemainingArguments)][string]$Query,
        [switch]$List,
        [int]$Pick,
        [string]$Dest
    )

    $text = $Query.Trim()
    $config = Get-DlConfig -Section 'game'
    $baseUrl = [string]$config.baseUrl
    $root = Resolve-DlDestination -Media game_pc -Override $Dest
    Write-DlLog -Level INFO -Message "Searching appnetica for $text"
    $found = @(Search-Appnetica -Session (New-DlHttpSession) -Query $text -BaseUrl $baseUrl)
    $candidates = @(Get-GameCandidate -Game $found -Max ([int]$config.maxResults))
    if ($candidates.Count -eq 0) {
        $why = if ($found.Count -gt 0) { 'only repacks or other stores' } else { 'no results' }
        return (New-DlResult -Tool 'game' -Status notFound -Title $text -Message "No Steam folder version of $text on appnetica ($why).")
    }
    if ($List) {
        $items = @(Get-GameListItem -Candidate $candidates -Root $root)
        $message = "$($items.Count) game(s). Download one with: dl game ""$text"" --pick <n>"
        return (New-DlResult -Tool 'game' -Status listed -Title $text -Message $message -Data @{ items = $items; destination = $root })
    }
    $number = 1
    if ($PSBoundParameters.ContainsKey('Pick')) {
        if ($Pick -lt 1 -or $Pick -gt $candidates.Count) {
            throw (New-DlUsageError -Message "--pick must be between 1 and $($candidates.Count) (see dl game ""$text"" --list).")
        }
        $number = $Pick
    }
    return (Start-GameTorrent -Candidate $candidates[$number - 1] -Root $root -BaseUrl $baseUrl)
}

Register-DlCommand -Name 'game' -Function 'Invoke-DlGame' -Summary 'PC games from appnetica.com'
