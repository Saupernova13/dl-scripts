# The sources a rom request is tried against, and starting a job for one pick. A source is one record of
# $script:ROM_SOURCES, in the order they are tried:
#
#   rgt         The Repo (retrogametalk.com): search results, then the page's download links
#   ps2torrent  the PS2 Redump archive torrent, one file of it (only for PS2, when The Repo has nothing)
#   wiiarchive  the Wii Redump set on archive.org, one .zip of it (only for Wii, when The Repo has nothing)
#   telegram    the console's NSWTL bot: a torrent
#   ps5         the same bot, its torrent downloaded by the PS5 (--to ps5, the only source then)
#
# Each source returns numbered options; the command lists them (--list) or starts one (--pick, else the default).
# The scriptblocks of a record run in this module, so they may call its functions:
#
#   Shown                               the source name the command reports
#   AppliesTo($Request)                 whether to ask this source
#   GetOptions($Request, $All)          @{ Options; Context }
#   Destination($Option, $Request)      where the option's job puts the game
#   Installed($Option, $Request)        the path of a copy already there, or nothing
#   IsSameJob($Job, $Option, $Request)  whether an open job is already downloading the option
#   Start($Option, $Request, $Context)  the started job, or nothing when the pick has no usable download
#   PickFirstWhenUnmatched              take the first option when none matched the query (else report notFound)

$script:ROM_SOURCES = @(
    [pscustomobject]@{
        Name = 'rgt'; Shown = 'rgt'
        AppliesTo = { param($Request) $Request.Plan.Primary -ne $script:ROM_SOURCE_TELEGRAM }
        GetOptions = { param($Request) Get-RomRgtOption -Request $Request }
        Destination = {
            param($Option, $Request)
            $slug = if ($Option.Raw.Platform) { [string]$Option.Raw.Platform } else { $Request.Slug }
            Join-Path $Request.Root (Get-RomFolder -Slug $slug -Platform $Request.Platform)
        }
        Installed = { param($Option, $Request) Find-RomInLibrary -Option $Option -Request $Request }
        # Titles repeat, so each source matches a job by what is unique to it.
        IsSameJob = {
            param($Job, $Option, $Request)
            $build = [string](Get-DlJobStateValue -Job $Job -Name 'build')
            (Get-DlJobStateValue -Job $Job -Name 'kind') -eq 'web' -and (Get-DlJobStateValue -Job $Job -Name 'sourceUrl') -eq $Option.Raw.Url -and
            (-not $build -or $Request.VitaBuild -eq $script:VITA_BUILD_ANY -or $Request.VitaBuild -eq $build)
        }
        Start = { param($Option, $Request) Start-RomWebJob -Option $Option -Request $Request }
        PickFirstWhenUnmatched = $true
    }
    [pscustomobject]@{
        Name = 'ps2torrent'; Shown = 'ps2torrent'
        AppliesTo = { param($Request) (Test-RomArchiveWanted -Request $Request -Slug 'ps2-iso') -and [bool](Get-DlConfig -Section 'rom').ps2TorrentEnabled }
        GetOptions = { param($Request) Get-RomArchiveOption -Request $Request -Source 'ps2torrent' -Index (Import-Ps2Index) -PathRx $script:PS2_ARCHIVE_PATH_RX }
        Destination = { param($Option, $Request) Join-Path $Request.Root 'ps2' }
        Installed = { param($Option, $Request) Find-RomInLibrary -Option $Option -Request $Request }
        IsSameJob = { param($Job, $Option) Test-RomSameArchiveJob -Job $Job -Option $Option }
        Start = { param($Option, $Request, $Context) Start-RomPs2Job -Option $Option -Request $Request -Context $Context }
        PickFirstWhenUnmatched = $true
    }
    [pscustomobject]@{
        Name = 'wiiarchive'; Shown = 'wiiarchive'
        AppliesTo = { param($Request) Test-RomArchiveWanted -Request $Request -Slug 'wii-iso' }
        GetOptions = { param($Request) Get-RomArchiveOption -Request $Request -Source 'wiiarchive' -Index (Import-WiiIndex) -PathRx $script:WII_ARCHIVE_PATH_RX }
        Destination = { param($Option, $Request) Join-Path $Request.Root 'wii' }
        Installed = { param($Option, $Request) Find-RomInLibrary -Option $Option -Request $Request }
        IsSameJob = { param($Job, $Option) Test-RomSameArchiveJob -Job $Job -Option $Option }
        Start = { param($Option, $Request) Start-RomWiiJob -Option $Option -Request $Request }
        PickFirstWhenUnmatched = $true
    }
    [pscustomobject]@{
        Name = 'telegram'; Shown = 'telegram'
        AppliesTo = { param($Request) -not $Request.To -and ($Request.Plan.Primary -eq $script:ROM_SOURCE_TELEGRAM -or $Request.Plan.Fallback) }
        GetOptions = { param($Request, $All) Get-RomTelegramOption -Request $Request -All:$All }
        Destination = { param($Option, $Request) Join-Path $Request.Root ([string]$Request.Plan.Folder) }
        Installed = { param($Option, $Request) Find-RomInLibrary -Option $Option -Request $Request }
        IsSameJob = {
            param($Job, $Option)
            (Get-DlJobStateValue -Job $Job -Name 'kind') -eq 'telegram' -and (Get-DlJobStateValue -Job $Job -Name 'command') -eq $Option.Raw.DownloadCmd
        }
        Start = {
            param($Option, $Request, $Context)
            # Before the bot is asked: its download quota is not spent on a job that cannot start.
            Assert-RomQbitRunning
            Start-RomTelegramJob -Result $Option.Raw -Request $Request -TorrentFile (Get-RomTorrentFile -Result $Option.Raw -Context $Context).Path
        }
        PickFirstWhenUnmatched = $false
    }
    [pscustomobject]@{
        Name = 'ps5'; Shown = 'telegram'
        AppliesTo = { param($Request) [bool]$Request.To }
        # On the PS5 an installer file beats a game folder.
        GetOptions = { param($Request, $All) Get-RomTelegramOption -Request $Request -All:$All -Source 'ps5' -PreferTitle '\[(FPKG|PKG)\]' }
        Destination = { param($Option, $Request) $Request.Root }
        # What is on the console is not looked up: the job itself refuses to overwrite it.
        Installed = { }
        IsSameJob = {
            param($Job, $Option)
            (Get-DlJobStateValue -Job $Job -Name 'kind') -eq 'ps5' -and (Get-DlJobStateValue -Job $Job -Name 'command') -eq $Option.Raw.DownloadCmd
        }
        Start = {
            param($Option, $Request, $Context)
            # Before the bot is asked: its download quota is not spent on a console that is off.
            Import-DlPs5Tools
            Connect-RomPs5 -Link (New-RomPs5Link)
            Start-RomPs5Job -Result $Option.Raw -Request $Request -TorrentFile (Get-RomTorrentFile -Result $Option.Raw -Context $Context).Path
        }
        PickFirstWhenUnmatched = $false
    }
)

function Get-RomSource {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    $found = $script:ROM_SOURCES | Where-Object { $_.Name -eq $Name }
    if (-not $found) { throw "Unknown rom source '$Name'." }
    return $found
}

function Get-RomSourcesFor {
    # The sources to try for this request, in order.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Request)

    return @($script:ROM_SOURCES | Where-Object { & $_.AppliesTo $Request })
}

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

function New-RomOption {
    [CmdletBinding()]
    param([string]$Source, [string]$Title, [string]$Detail, $Raw)

    return [pscustomobject]@{ index = 0; source = $Source; title = $Title; detail = $Detail; picked = $false; Raw = $Raw }
}

function Get-RomRgtOption {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Request)

    try {
        $results = @(Search-RetroGameTalk -Query $Request.Query -PlatformSlug $Request.Slug -Region $Request.Region -Sort $Request.Sort)
    } catch {
        throw (Get-RomFailureReason -Message $_.Exception.Message).Text
    }
    $shown = @($results | Select-Object -First $Request.MaxResults)
    $default = Select-RgtResult -Results $shown -Query $Request.Query -Region $Request.Region
    $options = @(foreach ($result in $shown) {
            $option = New-RomOption -Source 'rgt' -Title $result.Title -Detail $result.Url -Raw $result
            $option.picked = [bool]($default -and $result.Url -eq $default.Url)
            $option
        })
    return @{ Options = $options; Context = $null }
}

function Test-RomArchiveWanted {
    # A Redump archive is only asked on auto, for its own console.
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)]$Request, [Parameter(Mandatory)][string]$Slug)

    return ($Request.Plan.Primary -ne $script:ROM_SOURCE_TELEGRAM -and $Request.Source -eq 'auto' -and $Request.Slug -eq $Slug)
}

function Get-RomArchiveOption {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Request, [Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)]$Index, [Parameter(Mandatory)][string]$PathRx)

    $match = Find-RedumpMatch -Index $Index -Query $Request.Query -Region $Request.Region -PathRx $PathRx
    $options = @(foreach ($candidate in @($match.Candidates)) {
            $option = New-RomOption -Source $Source -Title $candidate.Title -Detail "$(Split-Path -Leaf $candidate.Path) | $(Format-DlBytes -Bytes $candidate.Length)" -Raw $candidate
            $option.picked = [bool]($match.Chosen -and $candidate.Index -eq $match.Chosen.Index)
            $option
        })
    return @{ Options = $options; Context = @{ Index = $Index } }
}

function Get-RomTelegramOption {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Request, [switch]$All, [string]$Source = 'telegram', [string]$PreferTitle)

    $search = Search-RomTelegram -Query $Request.Query -Plan $Request.Plan -All:$All
    $shown = @($search.Results | Select-Object -First $Request.MaxResults)
    $default = $null
    if ($PreferTitle) {
        $default = Select-TgResult -Results @($shown | Where-Object { $_.Title -match $PreferTitle }) -Query $Request.Query -Region $Request.Region
    }
    if (-not $default) { $default = Select-TgResult -Results $search.Results -Query $Request.Query -Region $Request.Region }
    $options = @(foreach ($result in $shown) {
            $detail = (@($Request.Plan.Folder, $result.SizeText, $result.DownloadCmd) | Where-Object { $_ }) -join ' | '
            $option = New-RomOption -Source $Source -Title $result.Title -Detail $detail -Raw $result
            $option.picked = [bool]($default -and $result.DownloadCmd -eq $default.DownloadCmd)
            $option
        })
    return @{ Options = $options; Context = $search.Context }
}

function Get-RomSourceOption {
    # What one source offers; a source that could not be asked gives its reason in Error, so the next one is tried.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Source, [Parameter(Mandatory)]$Request, [switch]$All)

    try {
        $found = & $Source.GetOptions $Request $All
        return @{ Name = $Source.Shown; Options = $found.Options; Context = $found.Context; Error = '' }
    } catch {
        $reason = $_.Exception.Message
        Write-DlLog -Level WARN -Message "$($Source.Shown) failed: $reason"
        return @{ Name = $Source.Shown; Options = @(); Context = $null; Error = $reason }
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
    $state = New-RomJobState -Kind 'web' -Request $Request -Platform $folder -Build $build -Fields @{
        noExtract = ([bool]$Request.NoExtract -or $build -eq $script:VITA_BUILD_EMU); sourceUrl = $page.Url; items = $items
    }
    $job = New-DlJob -Tool 'rom' -Title $page.Title -Destination (Join-Path $Request.Root $folder) -Unit bytes -State $state
    Start-DlJob -Job $job | Out-Null
    return $job
}

function Start-RomPs2Job {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Option, [Parameter(Mandatory)]$Request, [Parameter(Mandatory)]$Context)

    $candidate = $Option.Raw
    $state = New-RomJobState -Kind 'torrent' -Request $Request -Platform 'ps2' -Fields @{
        torrentFile = (Get-Ps2TorrentPath); hash = [string]$Context.Index.infohash_v1; fileIndex = [int]$candidate.Index
        filePath = [string]$candidate.Path; savePath = (Get-RomStagingDir -Root $Request.Root -Folder 'ps2'); owned = $false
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
    $state = New-RomJobState -Kind 'web' -Request $Request -Platform 'wii' -Fields @{
        sourceUrl = $url; filePath = [string]$candidate.Path
        items = @(@{ label = (Split-Path -Leaf $candidate.Path); url = $url; status = 'pending'; path = '' })
    }
    $job = New-DlJob -Tool 'rom' -Title $Option.title -Destination (Join-Path $Request.Root 'wii') -Unit bytes -Total ([long]$candidate.Length) -State $state
    Start-DlJob -Job $job | Out-Null
    return $job
}

function Test-RomSameArchiveJob {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)]$Option)

    return ((Get-DlJobStateValue -Job $Job -Name 'filePath') -eq $Option.Raw.Path)
}

function Find-RomOpenJob {
    # The unfinished job already downloading this option, or $null.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Option, [Parameter(Mandatory)]$Request)

    $source = Get-RomSource -Name $Option.source
    $destination = Get-RomOptionDestination -Option $Option -Request $Request
    foreach ($job in @(Get-DlOpenJob -Tool 'rom' -Destination $destination)) {
        if (& $source.IsSameJob $job $Option $Request) { return $job }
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
    $job = & (Get-RomSource -Name $Option.source).Start $Option $Request $Context
    if ($job) {
        Write-DlLog -Level SUCCESS -Message "Background job started: $($job.title)"
    }
    return $job
}

function Get-RomOptionDestination {
    # Where an option's job puts the game.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$Option, [Parameter(Mandatory)]$Request)

    return (& (Get-RomSource -Name $Option.source).Destination $Option $Request)
}

function Find-RomInLibrary {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Option, [Parameter(Mandatory)]$Request)

    return (Find-RomInstalled -Folder (Get-RomOptionDestination -Option $Option -Request $Request) -Title $Option.title)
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
