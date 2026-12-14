# Which KissKH episodes to fetch: the --episodes range, the released integer episodes of a drama,
# and the job items with their sizes pre-scanned.

function ConvertFrom-TvEpisodeRange {
    <#
    .SYNOPSIS
    Parses 3, 1-4 or 5- into @{ From; To }; an empty range is $null (every episode) and junk is a usage error.
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Range = '')

    $text = $Range.Trim()
    if (-not $text) {
        return $null
    }
    if ($text -match '^(\d+)$') {
        return [pscustomobject]@{ From = [int]$Matches[1]; To = [int]$Matches[1] }
    }
    if ($text -match '^(\d+)-(\d+)$') {
        if ([int]$Matches[2] -lt [int]$Matches[1]) {
            throw (New-DlUsageError -Message "Invalid --episodes '$Range': the end is before the start.")
        }
        return [pscustomobject]@{ From = [int]$Matches[1]; To = [int]$Matches[2] }
    }
    if ($text -match '^(\d+)-$') {
        return [pscustomobject]@{ From = [int]$Matches[1]; To = [int]::MaxValue }
    }
    throw (New-DlUsageError -Message "Invalid --episodes '$Range'. Use 3, 1-4 or 5-.")
}

function Select-TvEpisode {
    <#
    .SYNOPSIS
    Returns the integer episodes of a drama inside the range, ascending, and how many fractional ones (recaps, specials) were skipped.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Drama,
        [AllowEmptyString()][string]$Range = ''
    )

    $limits = ConvertFrom-TvEpisodeRange -Range $Range
    $keep = @()
    $skipped = 0
    foreach ($episode in @($Drama.episodes)) {
        $number = [double]$episode.number
        if ($number -ne [Math]::Floor($number)) {
            $skipped++
            continue
        }
        if ($limits -and ($number -lt $limits.From -or $number -gt $limits.To)) {
            continue
        }
        $keep += [pscustomobject]@{ Id = [long]$episode.id; Number = [int]$number }
    }
    return [pscustomobject]@{ Episodes = @($keep | Sort-Object -Property Number); Skipped = $skipped }
}

function New-TvEpisodeItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Episode,
        [Parameter(Mandatory)][long]$SizeBytes
    )

    return [pscustomobject]@{
        id        = [long]$Episode.Id
        number    = [int]$Episode.Number
        label     = ('E{0:D2}' -f $Episode.Number)
        sizeBytes = $SizeBytes
        status    = 'pending'
        error     = ''
    }
}

function Get-TvEpisodeScan {
    <#
    .SYNOPSIS
    Looks at every selected episode: finished files on disk are left out, unreleased ones are listed, the rest become job items with their size.
    .DESCRIPTION
    The size comes from the stream (a HEAD, or the byte ranges of its playlist) so the job knows its
    total up front; 0 means unknown. Returns @{ Items; OnDisk; NotReleased }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Episode,
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Folder,
        [string]$BaseUrl
    )

    $items = @()
    $onDisk = 0
    $notReleased = @()
    foreach ($entry in $Episode) {
        if (Find-TvEpisodeFile -Folder $Folder -Stem (Get-TvEpisodeStem -Title $Title -Number $entry.Number)) {
            $onDisk++
            continue
        }
        $size = [long]0
        try {
            $uri = Get-KissKHStreamUrl -EpisodeId $entry.Id -BaseUrl $BaseUrl
            if (-not $uri) {
                $notReleased += ('E{0:D2}' -f $entry.Number)
                continue
            }
            $found = Get-DlStreamSize -Uri $uri -Headers (Get-KissKHHeader -BaseUrl $BaseUrl)
            if ($found) {
                $size = [long]$found
            }
        } catch {
            Write-DlLog -Level DEBUG -Message ("E{0:D2} pre-scan failed: {1}" -f $entry.Number, $_.Exception.Message)
        }
        $items += New-TvEpisodeItem -Episode $entry -SizeBytes $size
    }
    return [pscustomobject]@{ Items = $items; OnDisk = $onDisk; NotReleased = $notReleased }
}
