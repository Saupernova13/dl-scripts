# Choosing among what a source found: the Repo's search results and download links, and the
# Telegram bots' results. Soft on the Repo (always return something), strict on the bots.

function Select-VitaLinks {
    # Narrows a Vita game's links to the wanted build; when the page has none it hands everything back (a
    # build to convert beats no download).
    [CmdletBinding()]
    param([object[]]$Links, [string]$Build)

    if (@($Links).Count -eq 0) { return @() }
    if (-not $Build -or $Build -eq $script:VITA_BUILD_ANY) { return @($Links) }
    $wanted = @($Links | Where-Object { (Get-VitaLinkBuild -Label $_.Label) -eq $Build })
    if ($wanted.Count -gt 0) {
        Write-DlLog -Level INFO -Message "Vita: taking the $($script:VITA_BUILD_LABELS[$Build]) build."
        return $wanted
    }
    Write-DlLog -Level WARN -Message "Vita: this game has no $($script:VITA_BUILD_LABELS[$Build]) build on The Repo - falling back to what it does offer."
    return @($Links)
}

function Select-DownloadLinks {
    # The links to fetch: the Vita build, no demos, English and USA preferred, one link per disc of a set.
    [CmdletBinding()]
    param([object[]]$Links, [string]$PlatformSlug = '', [string]$VitaBuild = '')

    if (@($Links).Count -eq 0) { return @() }
    $candidates = if ($PlatformSlug -eq $script:VITA_SLUG) { @(Select-VitaLinks -Links $Links -Build $VitaBuild) } else { @($Links) }
    $filtered = @($candidates | Where-Object { $_.Label -notmatch $script:ROM_DEMO_RX })
    if ($filtered.Count -eq 0) {
        Write-DlLog -Level WARN -Message 'All links appear to be demos; taking the first link as a fallback.'
        return @($candidates[0])
    }
    $english = @($filtered | Where-Object { $_.Label -imatch $script:ROM_ENGLISH_RX })
    $working = if ($english.Count -gt 0) { $english } else { $filtered }
    $usa = @($working | Where-Object { $_.Label -imatch '(?i)\busa\b' })
    if ($usa.Count -gt 0) { $working = $usa }

    $discPattern = '(?i)\b(?:disc|disk|cd)\s*(\d+)\b'
    $discLinks = @($working | Where-Object { $_.Label -imatch $discPattern })
    if ($discLinks.Count -ge 2) {
        $groups = @{}
        foreach ($link in $discLinks) {
            if ($link.Label -imatch $discPattern -and -not $groups.ContainsKey($Matches[1])) { $groups[$Matches[1]] = $link }
        }
        if ($groups.Count -ge 2) {
            Write-DlLog -Level INFO -Message "Multi-disc: $($groups.Count) disc(s) queued"
            return @($groups.Keys | Sort-Object { [int]$_ } | ForEach-Object { $groups[$_] })
        }
    }
    return @($working | Select-Object -First 1)
}

function Get-RgtRegions {
    # Region codes for a Repo result; the region rides in the URL slug (...-fes-usa-2/).
    [CmdletBinding()]
    param([string]$Url, [string]$Title)

    $text = ("$Url $Title").ToLowerInvariant()
    $regions = @()
    if ($text -match '(^|[^a-z])usa([^a-z]|$)') { $regions += 'usa' }
    if ($text -match 'europe|europa|[-(]eur|\bpal\b') { $regions += 'europe' }
    if ($text -match 'japan|[-(]jpn') { $regions += 'japan' }
    if ($text -match '\bworld\b') { $regions += 'world' }
    if ($text -match 'korea') { $regions += 'korea' }
    return @($regions | Select-Object -Unique)
}

function Select-RgtResult {
    # The best Repo search result: a full query match, a base release over an edition, non-hack over hack, the
    # requested region - but always something (an edition beats no game).
    [CmdletBinding()]
    param([object[]]$Results, [string]$Query, [string]$Region)

    if (-not $Results -or @($Results).Count -eq 0) { return $null }
    if (@($Results).Count -eq 1) { return @($Results)[0] }
    $queryTokens = @(Get-RomTitleWords -Text $Query)
    $normQuery = ConvertTo-RomMatchText -Text $Query
    $requested = Resolve-RomRegion -Region $Region
    $position = 0
    $scored = foreach ($result in $Results) {
        $normTitle = ConvertTo-RomMatchText -Text $result.Title
        $titleTokens = @(Get-RomTitleWords -Text $result.Title)
        $missing = @($queryTokens | Where-Object { $titleTokens -notcontains $_ })
        $edition = 0
        foreach ($keyword in $script:ROM_EDITION_KW) {
            if ((Test-RomPhrase -NormText $normTitle -Phrase $keyword) -and -not (Test-RomPhrase -NormText $normQuery -Phrase $keyword)) { $edition = 1; break }
        }
        [pscustomobject]@{
            Result = $result; Index = $position++
            Demo = [int]($result.Title -match $script:ROM_DEMO_RX)
            Match = [int]($missing.Count -gt 0)
            Hack = [int](("$($result.Url) $($result.Title)") -match $script:ROM_HACK_RX)
            Edition = $edition
            RegionRank = (Get-RomRegionRank -Regions (Get-RgtRegions -Url $result.Url -Title $result.Title) -Requested $requested)
            Extra = @($titleTokens | Where-Object { $queryTokens -notcontains $_ }).Count
        }
    }
    return ($scored | Sort-Object Demo, Match, Hack, Edition, RegionRank, Extra, Index | Select-Object -First 1).Result
}

function Select-TgResult {
    # The bot result to take, or $null. The bots search fuzzily ("Halo 3" lists "Halo -Reach"), so every query
    # word must be in the title; a title the bot cut short needs half of them.
    [CmdletBinding()]
    param([object[]]$Results, [string]$Query, [string]$Region = '')

    $all = @($Results)
    if ($all.Count -eq 0) { return $null }
    $extras = '(?i)\b(update|dlc|patch|add-?on)\b'
    $pool = $all
    if ($Query -notmatch $extras) {
        $base = @($all | Where-Object { $_.Title -notmatch $extras })
        if ($base.Count -gt 0) { $pool = $base }
    }
    $queryTokens = @(Get-RomTitleWords -Text $Query)
    if ($queryTokens.Count -gt 0) {
        $pool = @($pool | Where-Object {
                $titleTokens = @(Get-RomTitleWords -Text $_.Title)
                $hits = @($queryTokens | Where-Object { $titleTokens -contains $_ }).Count
                ($hits -eq $queryTokens.Count) -or ($_.Truncated -and ($hits * 2) -ge $queryTokens.Count)
            })
        if ($pool.Count -eq 0) { return $null }
    }
    $pick = Select-RgtResult -Results $pool -Query $Query -Region $Region
    if ($pick) { return $pick }
    return $pool[0]
}

function Test-TgResultsCoverQuery {
    # Whether any result has every significant query word in its title.
    [CmdletBinding()]
    [OutputType([bool])]
    param([object[]]$Results, [string]$Query)

    $tokens = @(Get-RomTitleWords -Text $Query)
    if ($tokens.Count -eq 0) { return $true }
    foreach ($result in @($Results)) {
        $have = @(Get-RomTitleWords -Text $result.Title)
        if (@($tokens | Where-Object { $have -notcontains $_ }).Count -eq 0) { return $true }
    }
    return $false
}

function Get-RomFailureReason {
    # A reason code and human text for a Repo error message, so the command can say the real cause.
    [CmdletBinding()]
    param([string]$Message)

    if ($Message -match '(?i)\b(401|403)\b|forbidden|unauthor') {
        return @{ Code = 'rgt-forbidden'; Text = 'RetroGameTalk refused the request (403) - the site may have started gating The Repo.' }
    }
    if ($Message -match '(?i)\b429\b|too many requests') {
        return @{ Code = 'rgt-ratelimited'; Text = 'RetroGameTalk is rate-limiting this client; try again shortly.' }
    }
    if ($Message -match '(?i)\b50\d\b|service unavailable|bad gateway') {
        return @{ Code = 'rgt-server-error'; Text = 'RetroGameTalk returned a server error.' }
    }
    if ($Message -match '(?i)timed? ?out|timeout') {
        return @{ Code = 'rgt-timeout'; Text = 'RetroGameTalk did not respond in time.' }
    }
    if ($Message -match '(?i)resolve|no such host|connection|network') {
        return @{ Code = 'rgt-unreachable'; Text = 'Could not reach retrogametalk.com (network or DNS problem).' }
    }
    return @{ Code = 'search-error'; Text = $Message }
}
