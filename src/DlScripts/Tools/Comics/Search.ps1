# Finding the post (or posts) to download: paging through search results, picking the best
# candidate that has a direct download, and gathering a whole series for --all.

$script:COMIC_SEARCH_PAGES = 3
$script:COMIC_PICK_TRIES = 3
$script:COMIC_POST_URL_PATTERN = '^https?://(?:www\.)?getcomics\.org/\S+$'

function Test-ComicPostUrl {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Text)

    return ($Text -match $script:COMIC_POST_URL_PATTERN)
}

function Find-ComicResult {
    <#
    .SYNOPSIS
    Searches GetComics: up to three pages (newest first, not by relevance), duplicates dropped.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Query)

    $results = New-Object System.Collections.ArrayList
    $seen = @{}
    for ($page = 1; $page -le $script:COMIC_SEARCH_PAGES; $page++) {
        try {
            $found = Search-GetComics -Query $Query -Page $page
        } catch {
            if ($page -eq 1) {
                throw
            }
            Write-DlLog -Level WARN -Message "GetComics page $page failed: $($_.Exception.Message)"
            break
        }
        foreach ($result in $found.Results) {
            if (-not $seen.ContainsKey($result.Url)) {
                $seen[$result.Url] = $true
                [void]$results.Add($result)
            }
        }
        if (-not $found.HasNext) {
            break
        }
    }
    return @($results)
}

function Read-ComicPost {
    # A post, or $null (logged) when it cannot be read.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Url)

    try {
        return (Get-GetComicsPost -Url $Url)
    } catch {
        Write-DlLog -Level WARN -Message "Could not read ${Url}: $($_.Exception.Message)"
    }
}

function Get-ComicPick {
    <#
    .SYNOPSIS
    The best candidate whose post has a usable download: @{ Candidate; Post }, or $null when none of the top three has.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object[]]$Ranked)

    foreach ($candidate in @($Ranked | Select-Object -First $script:COMIC_PICK_TRIES)) {
        $post = Read-ComicPost -Url $candidate.Url
        if ($post -and @($post.Items).Count -gt 0) {
            return [pscustomobject]@{ Candidate = $candidate; Post = $post }
        }
        Write-DlLog -Level DEBUG -Message "No direct download on $($candidate.Url)"
    }
}

function Get-ComicSeriesPostList {
    <#
    .SYNOPSIS
    For --all: every post of the pick's series, oldest first, skipping ones that cannot be read or have no direct download.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Pick,
        [Parameter(Mandatory)][object[]]$Results
    )

    $posts = foreach ($result in @(Select-ComicSeriesPost -Results $Results -Series $Pick.Candidate.Series)) {
        if ($result.Url -eq $Pick.Post.Url) {
            $Pick.Post
            continue
        }
        $post = Read-ComicPost -Url $result.Url
        if ($post -and @($post.Items).Count -gt 0) {
            $post
        } elseif ($post) {
            Write-DlLog -Level WARN -Message "Skipping $($result.Title): no direct download"
        }
    }
    return @($posts)
}

function Get-ComicSelection {
    <#
    .SYNOPSIS
    Resolves the query to the candidates and the chosen post: @{ Ranked; Pick; Results } (Pick is $null when none offers a direct download).
    .DESCRIPTION
    A getcomics.org post URL as the query skips the search. -Pick n takes candidate n of the
    ranking instead of the first that has a download.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Query,
        [Nullable[int]]$Pick
    )

    if (Test-ComicPostUrl -Text $Query) {
        $post = Get-GetComicsPost -Url $Query
        $candidate = [pscustomobject]@{ Score = 0; Position = 1; Title = $post.Title; Url = $Query; Series = (Get-ComicSeriesName -Title $post.Title) }
        $chosen = if ($post.Title -and @($post.Items).Count -gt 0) { [pscustomobject]@{ Candidate = $candidate; Post = $post } }
        return [pscustomobject]@{ Ranked = $(if ($post.Title) { @($candidate) } else { @() }); Pick = $chosen; Results = @() }
    }
    $results = @(Find-ComicResult -Query $Query)
    $ranked = @(Select-ComicCandidate -Results $results -Query $Query)
    $chosen = $null
    if ($ranked.Count -gt 0) {
        $chosen = if ($null -ne $Pick) { Get-ComicPickedCandidate -Ranked $ranked -Pick $Pick } else { Get-ComicPick -Ranked $ranked }
    }
    return [pscustomobject]@{ Ranked = $ranked; Pick = $chosen; Results = $results }
}

function Get-ComicPickedCandidate {
    # --pick n: candidate n of the ranking; a number outside it is a usage error.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Ranked,
        [Parameter(Mandatory)][int]$Pick
    )

    if ($Pick -lt 1 -or $Pick -gt $Ranked.Count) {
        throw (New-DlUsageError -Message "--pick must be between 1 and $($Ranked.Count) (list the candidates with: dl comics ""<query>"" --list).")
    }
    $candidate = $Ranked[$Pick - 1]
    $post = Get-GetComicsPost -Url $candidate.Url
    if (@($post.Items).Count -eq 0) {
        return $null
    }
    return [pscustomobject]@{ Candidate = $candidate; Post = $post }
}
