# The Telegram source of the rom tool: search a console's NSWTL bot, and for a pick fetch its .torrent and hand it
# to qBittorrent. The download itself is the job's (RomWorker.ps1); the account comes from the 'telegram'
# credential (RomTelegramLogin.ps1).

$script:ROM_TORRENT_STAGING = '.dl-rom-torrent'

function Search-RomTelegram {
    <#
    .SYNOPSIS
    Asks the platform's bot for the query; returns @{ Results; Total; Pages; Context } (empty Results when the bot has nothing).
    .DESCRIPTION
    Answers a bot that asks for its password with rom.telegramBotPassword. Throws when that is unset or
    refused, with the bot's own words when it wants a channel subscription or rate-limits the account, and
    when the account is not logged in (naming dl telegram login). Context carries what the pick needs
    later: the bot's peer and family. -All reads every page instead of stopping at the first that covers
    the query.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Query, [Parameter(Mandatory)]$Plan, [switch]$All)

    $config = Get-DlConfig -Section 'rom'
    Initialize-RomTelegram
    if (-not (Get-TgSession).userId) { throw 'Telegram is not logged in. Run: dl telegram login --phone +<number>' }
    Set-TgBotSendGap -Seconds ([double]$config.telegramMinSendGapSec)
    $family = Get-NswtlBotFamily
    Write-DlLog -Level INFO -Message "Searching @$($Plan.Bot) for: $Query"
    [void](Connect-Telegram)
    $peer = Resolve-TgPeer $Plan.Bot
    # A plain scriptblock: it finds $romQuery in this function's scope (a name no callee reuses).
    $romQuery = $Query
    $covers = { param($results) Test-TgResultsCoverQuery -Results $results -Query $romQuery }
    $search = Find-TgRomResults -Peer $peer -Query $Query -Family $family -Platform $Plan.Folder -TimeoutSec ([int]$config.telegramReplyTimeoutSec) `
        -MaxPages ([int]$config.telegramMaxPages) -AllPages:$All -EnoughResults $covers -Password ([string]$config.telegramBotPassword)
    $words = ($search.Text -split "`n" | Where-Object { $_.Trim() } | Select-Object -First 2) -join ' '
    if ($search.Kind -eq 'password') {
        $problem = if ($config.telegramBotPassword) { 'refused the password in rom.telegramBotPassword' } else { 'asks for a password and rom.telegramBotPassword is not set' }
        throw "@$($Plan.Bot) $problem. Set it in $(Get-DlConfigPath). The bot says: $($search.Text -replace '\s+', ' ')"
    }
    if ($search.Kind -eq 'gate') { throw "@$($Plan.Bot) wants a channel subscription before it will answer: $words" }
    if ($search.Kind -eq 'ratelimit') { throw "@$($Plan.Bot) is rate-limiting this account: $words" }
    $results = if ($search.Kind -eq 'results') { @($search.Results) } else { @() }
    return @{ Results = $results; Total = $search.Total; Pages = $search.Pages; Context = @{ Peer = $peer; Family = $family; Plan = $Plan } }
}

function Get-RomStagingDir {
    # Where a torrent downloads until it is filed: beside the ROMs, so the final move is a rename.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Folder)

    return (Join-Path (Join-Path $Root $script:ROM_TORRENT_STAGING) $Folder)
}

function Get-RomTorrentFile {
    # Asks the bot for the picked result's .torrent and saves it; returns what Get-TgRomTorrent does.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Result, [Parameter(Mandatory)]$Context)

    Write-DlLog -Level INFO -Message "Requesting the torrent for: $($Result.Title)"
    $torrentDir = Initialize-DlDirectory -Path (Join-Path (Join-Path (Get-DlDataRoot) 'telegram') 'torrents')
    return (Get-TgRomTorrent -Peer $Context.Peer -Result $Result -Family $Context.Family -OutDir $torrentDir -TimeoutSec ([int](Get-DlConfig -Section 'rom').telegramReplyTimeoutSec))
}

function Start-RomTelegramJob {
    # Fetches the picked result's .torrent, creates the job, hands the torrent to qBittorrent and starts the
    # worker. A torrent qBittorrent already had is recorded as such and never re-added.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Result,
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)]$Request
    )

    $baseUrl = Get-DlQBittorrentUrl
    if (-not (Test-QBittorrentRunning -BaseUrl $baseUrl)) {
        throw "qBittorrent's Web UI is not reachable at ${baseUrl}: start qBittorrent (and enable Tools > Options > Web UI), or set qbittorrent.url."
    }
    $plan = $Context.Plan
    $got = Get-RomTorrentFile -Result $Result -Context $Context
    $saveDir = Get-RomStagingDir -Root $Request.Root -Folder $plan.Folder
    $build = if ($plan.TgKey -eq 'vita') { $script:VITA_BUILD_CONSOLE } else { '' }
    $state = @{
        kind = 'telegram'; query = $Request.Query; platform = $plan.Folder; region = $Request.Region; build = $build
        noExtract = [bool]$Request.NoExtract; noSteam = [bool]$Request.NoSteam; bot = $plan.Bot; sizeText = [string]$Result.SizeText
        command = [string]$Result.DownloadCmd; torrentFile = $got.Path; savePath = $saveDir; hash = ''; owned = $false
        installed = @(); manualNote = ''; handoff = ''; step = 'downloading'
    }
    $job = New-DlJob -Tool 'rom' -Title $Result.Title -Destination (Join-Path $Request.Root $plan.Folder) -Unit bytes -State $state
    try {
        $added = Add-RomTorrent -TorrentPath $got.Path -SavePath $saveDir -JobId $job.id
    } catch {
        Complete-DlJob -Job $job -Status failed -Message "Could not add the torrent to qBittorrent: $($_.Exception.Message)"
        throw
    }
    $job.state.hash = $added.Hash
    $job.state.owned = -not $added.AlreadyPresent
    Save-DlJob -Job $job
    if ($added.AlreadyPresent) { Write-DlLog -Level WARN -Message "qBittorrent already has this torrent ($($added.Hash)); leaving it as it is." }
    Start-DlJob -Job $job | Out-Null
    return $job
}
