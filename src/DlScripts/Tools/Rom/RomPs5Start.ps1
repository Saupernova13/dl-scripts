# dl rom --to ps5, the start: the PS5 takes the bot's .torrent itself, the release is checked there, and a job
# watches it (RomPs5Worker.ps1). A torrent the console already had is never touched.

function Get-RomPs5Destination {
    # What a PS5 job shows as its destination. Never 'PS5:', which Split-Path and Join-Path read as a drive.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Platform)

    if ($Platform -in 'ps4', 'ps5') { return 'PS5 home screen' }
    return "PS5 $Platform"
}

function Get-RomPs5Release {
    # The added torrent as the job needs it: checked, fitting on the console, its .pkg paths made safe.
    [CmdletBinding()]
    param([string]$BaseUrl, [string]$Hash, [string]$Platform, [string]$Title)

    $torrent = Get-TransmissionTorrent -BaseUrl $BaseUrl -Hash $Hash
    $plan = Get-RomPs5Plan -Platform $Platform -Title $Title -Files @($torrent.files)
    if ($plan.Reason) { throw $plan.Reason }
    $free = Get-TransmissionFreeSpace -BaseUrl $BaseUrl -Path $script:ROM_PS5_DOWNLOAD_DIR
    if ($free -lt $plan.NeedBytes) {
        throw "Not enough free space on the PS5: this release needs $(Format-DlBytes -Bytes $plan.NeedBytes) and $(Format-DlBytes -Bytes $free) is free."
    }
    $steps = @(Get-RomPs5Rename -Path @($torrent.files | ForEach-Object { [string]$_.name }))
    if ($steps.Count -gt 0) {
        foreach ($step in $steps) { Rename-TransmissionPath -BaseUrl $BaseUrl -Hash $Hash -Path $step.Path -Name $step.Name }
        $torrent = Get-TransmissionTorrent -BaseUrl $BaseUrl -Hash $Hash
        $plan = Get-RomPs5Plan -Platform $Platform -Title $Title -Files @($torrent.files)
    }
    return @{ Name = [string]$torrent.name; Size = [long]$torrent.sizeWhenDone; Items = @($plan.Items) }
}

function New-RomPs5Job {
    [CmdletBinding()]
    param($Result, $Request, [hashtable]$Release, [string]$Hash, [string]$TorrentFile)

    $platform = [string]$Request.Plan.Folder
    $state = @{
        kind = 'ps5'; query = $Request.Query; platform = $platform; region = $Request.Region; bot = $Request.Plan.Bot
        sizeText = [string]$Result.SizeText; command = [string]$Result.DownloadCmd; torrentFile = $TorrentFile; ps5Hash = $Hash
        torrentName = $Release.Name; items = @($Release.Items); verified = $false; installed = @(); manualNote = ''; handoff = ''; step = 'downloading'
    }
    return (New-DlJob -Tool 'rom' -Title $Result.Title -Destination (Get-RomPs5Destination -Platform $platform) -Unit bytes -Total $Release.Size -State $state)
}

function Start-RomPs5Job {
    # Adds the picked result's torrent to the PS5 and starts the worker. Anything that fails after the add takes
    # the torrent, and what it downloaded, off the console again.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Result, [Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Request)

    Import-DlPs5Tools
    $address = Get-DlPs5Address
    if (-not $address) { throw 'The PS5 does not answer. Turn it on and check that Transmission runs.' }
    $url = Get-DlPs5TransmissionUrl -Address $address
    $torrentFile = (Get-RomTorrentFile -Result $Result -Context $Context).Path
    $added = Add-TransmissionTorrent -BaseUrl $url -TorrentBytes ([System.IO.File]::ReadAllBytes($torrentFile)) -DownloadDir $script:ROM_PS5_DOWNLOAD_DIR
    if ($added.AlreadyPresent) {
        throw "The PS5 already has this download ($($added.Name)). Continue its job with dl resume, or delete it in Transmission first."
    }
    $job = $null
    try {
        $release = Get-RomPs5Release -BaseUrl $url -Hash $added.Hash -Platform $Request.Plan.Folder -Title $Result.Title
        $job = New-RomPs5Job -Result $Result -Request $Request -Release $release -Hash $added.Hash -TorrentFile $torrentFile
        Start-TransmissionTorrent -BaseUrl $url -Hash $added.Hash
        Start-DlJob -Job $job | Out-Null
    } catch {
        $failure = $_
        try { Remove-TransmissionTorrent -BaseUrl $url -Hash $added.Hash } catch { Write-DlLog -Level WARN -Message "Could not remove the download from the PS5: $($_.Exception.Message)" }
        if ($job) { Complete-DlJob -Job $job -Status failed -Message "Could not start: $($failure.Exception.Message)" }
        throw $failure
    }
    return $job
}
