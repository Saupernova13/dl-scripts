# The sources a rom request is tried against, in order, and starting a job for one pick.
#
#   rgt         The Repo (retrogametalk.com): search results, then the page's download links
#   ps2torrent  the PS2 Redump archive torrent, one file of it (only for PS2, when The Repo has nothing)
#   wiiarchive  the Wii Redump set on archive.org, one .zip of it (only for Wii, when The Repo has nothing)
#   telegram    the console's NSWTL bot: a torrent
#
# Each stage returns numbered options; the command lists them (--list) or starts one (--pick, else the default).

function Get-RomRoot {
    # The ROM library root: --dest, then destinations.rom, then EmuDeck's romsPath when that folder exists,
    # then the drive registry and the home fallback.
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Override)

    if (-not $Override -and -not (Get-DlConfig -Section 'destinations').rom) {
        $emuDeck = Get-RomEmuDeckSetting -Name 'romsPath'
        if ($emuDeck -and (Test-Path -LiteralPath $emuDeck -PathType Container)) { return $emuDeck }
    }
    return (Resolve-DlDestination -Media rom -Override $Override)
}

function Get-RomStageName {
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)]$Request)

    $plan = $Request.Plan
    if ($plan.Primary -eq $script:ROM_SOURCE_TELEGRAM) { return @('telegram') }
    $stages = @('rgt')
    if ($Request.Source -eq 'auto' -and $Request.Slug -eq 'ps2-iso' -and [bool](Get-DlConfig -Section 'rom').ps2TorrentEnabled) { $stages += 'ps2torrent' }
    if ($Request.Source -eq 'auto' -and $Request.Slug -eq 'wii-iso') { $stages += 'wiiarchive' }
    if ($plan.Fallback) { $stages += 'telegram' }
    return $stages
}

function New-RomOption {
    [CmdletBinding()]
    param([string]$Source, [string]$Title, [string]$Detail, $Raw)

    return [pscustomobject]@{ index = 0; source = $Source; title = $Title; detail = $Detail; picked = $false; Raw = $Raw }
}

function Get-RomRgtOption {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Request)

    $results = @(Search-RetroGameTalk -Query $Request.Query -PlatformSlug $Request.Slug -Region $Request.Region -Sort $Request.Sort)
    $shown = @($results | Select-Object -First $Request.MaxResults)
    $default = Select-RgtResult -Results $shown -Query $Request.Query -Region $Request.Region
    $options = @(foreach ($result in $shown) {
            $option = New-RomOption -Source 'rgt' -Title $result.Title -Detail $result.Url -Raw $result
            $option.picked = [bool]($default -and $result.Url -eq $default.Url)
            $option
        })
    return @{ Name = 'rgt'; Options = $options; Context = $null }
}

function Get-RomPs2Option {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Request)

    $index = Import-Ps2Index
    $match = Find-RedumpMatch -Index $index -Query $Request.Query -Region $Request.Region -PathRx $script:PS2_ARCHIVE_PATH_RX
    $options = @(foreach ($candidate in @($match.Candidates)) {
            $option = New-RomOption -Source 'ps2torrent' -Title $candidate.Title -Detail "$($candidate.Regions) | $(Format-DlBytes -Bytes $candidate.Length)" -Raw $candidate
            $option.picked = [bool]($match.Chosen -and $candidate.Index -eq $match.Chosen.Index)
            $option
        })
    return @{ Name = 'ps2torrent'; Options = $options; Context = @{ Index = $index } }
}

function Get-RomWiiOption {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Request)

    $match = Find-RedumpMatch -Index (Import-WiiIndex) -Query $Request.Query -Region $Request.Region -PathRx $script:WII_ARCHIVE_PATH_RX
    $options = @(foreach ($candidate in @($match.Candidates)) {
            $option = New-RomOption -Source 'wiiarchive' -Title $candidate.Title -Detail "$(Split-Path -Leaf $candidate.Path) | $(Format-DlBytes -Bytes $candidate.Length)" -Raw $candidate
            $option.picked = [bool]($match.Chosen -and $candidate.Index -eq $match.Chosen.Index)
            $option
        })
    return @{ Name = 'wiiarchive'; Options = $options; Context = $null }
}

function Get-RomTelegramOption {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Request, [switch]$All)

    $search = Search-RomTelegram -Query $Request.Query -Plan $Request.Plan -All:$All
    $shown = @($search.Results | Select-Object -First $Request.MaxResults)
    $default = Select-TgResult -Results $search.Results -Query $Request.Query -Region $Request.Region
    $options = @(foreach ($result in $shown) {
            $detail = (@($Request.Plan.Folder, $result.SizeText, $result.DownloadCmd) | Where-Object { $_ }) -join ' | '
            $option = New-RomOption -Source 'telegram' -Title $result.Title -Detail $detail -Raw $result
            $option.picked = [bool]($default -and $result.DownloadCmd -eq $default.DownloadCmd)
            $option
        })
    return @{ Name = 'telegram'; Options = $options; Context = $search.Context; Total = $search.Total }
}

function Get-RomStageOption {
    # The options one stage offers; $null (with a warning) when the source could not be asked, so the next one is tried.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Stage, [Parameter(Mandatory)]$Request, [switch]$All)

    try {
        switch ($Stage) {
            'rgt' { return (Get-RomRgtOption -Request $Request) }
            'ps2torrent' { return (Get-RomPs2Option -Request $Request) }
            'wiiarchive' { return (Get-RomWiiOption -Request $Request) }
            default { return (Get-RomTelegramOption -Request $Request -All:$All) }
        }
    } catch {
        $reason = if ($Stage -eq 'rgt') { (Get-RomFailureReason -Message $_.Exception.Message).Text } else { $_.Exception.Message }
        Write-DlLog -Level WARN -Message "$Stage failed: $reason"
        $script:ROM_LAST_FAILURE = $reason
        return $null
    }
}

function Save-RomDebugPage {
    # When a game page yields no links, keeps the page for a look (dl clean removes it).
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Url)

    try {
        Write-DlTextFile -Path (Join-Path (Get-DlDataRoot) 'rom-debug.html') -Content (Invoke-RgtWeb -Uri $Url -Referer $script:RGT_REPO_URL)
    } catch {
        Write-DlLog -Level DEBUG -Message "Could not save the debug page: $($_.Exception.Message)"
    }
}

function Start-RomWebJob {
    # Resolves the picked Repo page to its download links and starts the job; $null when no usable link exists.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Option, [Parameter(Mandatory)]$Request)

    $page = $Option.Raw
    $slug = if ($page.Platform) { [string]$page.Platform } else { $Request.Slug }
    $links = @(Get-RgtDownloadLinks -GamePageUrl $page.Url)
    if ($links.Count -eq 0) {
        Write-DlLog -Level WARN -Message "No download links on $($page.Url)"
        Save-RomDebugPage -Url $page.Url
        return $null
    }
    $selected = @(Select-DownloadLinks -Links $links -PlatformSlug $slug -VitaBuild $Request.VitaBuild)
    $folder = Get-RomFolder -Slug $slug -Platform $Request.Platform
    $build = Get-VitaLinksBuild -Links $selected
    $items = @($selected | ForEach-Object { @{ label = $_.Label; url = $_.Url; status = 'pending'; path = '' } })
    $state = @{
        kind = 'web'; query = $Request.Query; platform = $folder; region = $Request.Region; build = $build
        noExtract = ([bool]$Request.NoExtract -or $build -eq $script:VITA_BUILD_EMU); noSteam = [bool]$Request.NoSteam
        sourceUrl = $page.Url; items = $items; installed = @(); manualNote = ''; handoff = ''; step = $script:ROM_STEP_DOWNLOADING
    }
    $job = New-DlJob -Tool 'rom' -Title $page.Title -Destination (Join-Path $Request.Root $folder) -Unit bytes -State $state
    Start-DlJob -Job $job | Out-Null
    return $job
}

function Start-RomPs2Job {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Option, [Parameter(Mandatory)]$Request, [Parameter(Mandatory)]$Context)

    $candidate = $Option.Raw
    $state = @{
        kind = 'torrent'; query = $Request.Query; platform = 'ps2'; region = $Request.Region; build = ''
        noExtract = [bool]$Request.NoExtract; noSteam = [bool]$Request.NoSteam; torrentFile = (Get-Ps2TorrentPath)
        hash = [string]$Context.Index.infohash_v1; fileIndex = [int]$candidate.Index; filePath = [string]$candidate.Path
        savePath = (Get-RomStagingDir -Root $Request.Root -Folder 'ps2'); owned = $false
        installed = @(); manualNote = ''; handoff = ''; step = $script:ROM_STEP_DOWNLOADING
    }
    $job = New-DlJob -Tool 'rom' -Title $Option.title -Destination (Join-Path $Request.Root 'ps2') -Unit bytes -Total ([long]$candidate.Length) -State $state
    Start-DlJob -Job $job | Out-Null
    return $job
}

function Start-RomWiiJob {
    # One archive.org zip as a web job: the web worker downloads (resumable), unpacks and files it.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Option, [Parameter(Mandatory)]$Request)

    $candidate = $Option.Raw
    $url = Get-WiiArchiveUrl -Path $candidate.Path
    $state = @{
        kind = 'web'; query = $Request.Query; platform = 'wii'; region = $Request.Region; build = ''
        noExtract = [bool]$Request.NoExtract; noSteam = [bool]$Request.NoSteam; sourceUrl = $url; filePath = [string]$candidate.Path
        items = @(@{ label = (Split-Path -Leaf $candidate.Path); url = $url; status = 'pending'; path = '' })
        installed = @(); manualNote = ''; handoff = ''; step = $script:ROM_STEP_DOWNLOADING
    }
    $job = New-DlJob -Tool 'rom' -Title $Option.title -Destination (Join-Path $Request.Root 'wii') -Unit bytes -Total ([long]$candidate.Length) -State $state
    Start-DlJob -Job $job | Out-Null
    return $job
}

function Get-RomStateField {
    # A job state field, or $null when an old job lacks it.
    [CmdletBinding()]
    param($State, [Parameter(Mandatory)][string]$Name)

    $property = if ($State) { $State.PSObject.Properties[$Name] } else { $null }
    return $(if ($property) { $property.Value } else { $null })
}

function Find-RomOpenJob {
    # The unfinished job already downloading this option, or $null. Titles repeat, so each source is matched by what is unique to it.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Option, [Parameter(Mandatory)]$Request)

    $destination = Join-Path $Request.Root (Get-RomOptionFolder -Option $Option -Request $Request)
    foreach ($job in @(Get-DlOpenJob -Tool 'rom' -Destination $destination)) {
        $state = $job.state
        $kind = Get-RomStateField -State $state -Name 'kind'
        $same = switch ($Option.source) {
            'rgt' {
                $build = [string](Get-RomStateField -State $state -Name 'build')
                $kind -eq 'web' -and (Get-RomStateField -State $state -Name 'sourceUrl') -eq $Option.Raw.Url -and
                (-not $build -or $Request.VitaBuild -eq $script:VITA_BUILD_ANY -or $Request.VitaBuild -eq $build)
            }
            'ps2torrent' { $kind -eq 'torrent' -and (Get-RomStateField -State $state -Name 'filePath') -eq $Option.Raw.Path }
            'wiiarchive' { $kind -eq 'web' -and (Get-RomStateField -State $state -Name 'filePath') -eq $Option.Raw.Path }
            default { $kind -eq 'telegram' -and (Get-RomStateField -State $state -Name 'command') -eq $Option.Raw.DownloadCmd }
        }
        if ($same) { return $job }
    }
    return $null
}

function Start-RomOption {
    # Starts the job for one option, or returns the unfinished one that already has it; $null when the pick cannot be started (no links).
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Option, [Parameter(Mandatory)]$Request, $Context)

    $open = Find-RomOpenJob -Option $Option -Request $Request
    if ($open) {
        Join-DlOpenJob -Job $open
        return $open
    }
    $job = switch ($Option.source) {
        'rgt' { Start-RomWebJob -Option $Option -Request $Request }
        'ps2torrent' { Start-RomPs2Job -Option $Option -Request $Request -Context $Context }
        'wiiarchive' { Start-RomWiiJob -Option $Option -Request $Request }
        default { Start-RomTelegramJob -Result $Option.Raw -Context $Context -Request $Request }
    }
    if ($job) {
        Write-DlLog -Level SUCCESS -Message "Background job started: $($job.title)"
    }
    return $job
}

function Get-RomOptionFolder {
    # The console folder an option installs into.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$Option, [Parameter(Mandatory)]$Request)

    switch ($Option.source) {
        'ps2torrent' { return 'ps2' }
        'wiiarchive' { return 'wii' }
        'telegram' { return [string]$Request.Plan.Folder }
        default {
            $slug = if ($Option.Raw.Platform) { [string]$Option.Raw.Platform } else { $Request.Slug }
            return (Get-RomFolder -Slug $slug -Platform $Request.Platform)
        }
    }
}

function Find-RomInstalled {
    # The path of a ROM whose name is the title (region, disc and other bracketed tags ignored) in the console folder, or $null.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][string]$Title)

    if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { return $null }
    $want = ConvertTo-DlMatchKey -Text (Get-SafeRomName -Name ($Title -replace '\s*[\(\[][^\)\]]*[\)\]]', ''))
    if (-not $want) { return $null }
    foreach ($item in @(Get-ChildItem -LiteralPath $Folder -Force -ErrorAction SilentlyContinue)) {
        $stem = if ($item.PSIsContainer) { $item.Name } else { [System.IO.Path]::GetFileNameWithoutExtension($item.Name) }
        if ((ConvertTo-DlMatchKey -Text ($stem -replace '\s*[\(\[][^\)\]]*[\)\]]', '')) -eq $want) { return $item.FullName }
    }
    return $null
}
