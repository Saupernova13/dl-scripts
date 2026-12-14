# Add-Manga.ps1
# Download a manga, manhwa or manhua: volume torrents from nyaa.si (handed to qBittorrent) or
# chapters from Weeb Central (a background job writing one .cbz per chapter).
# Configuration sourced from %LOCALAPPDATA%\dlScripts\config.json (section "manga").
#
# -JobFile is the background worker's own entry point.

param(
    [Parameter(Mandatory=$false)]
    [string]$Query = "",

    [Parameter(Mandatory=$false)]
    [string]$Destination = "",

    [Parameter(Mandatory=$false)]
    [string]$QbitHost = "",

    # Force Weeb Central chapters / nyaa volumes.
    [Parameter(Mandatory=$false)]
    [switch]$Chapters = $false,

    [Parameter(Mandatory=$false)]
    [switch]$Volumes = $false,

    # Chapter range (implies -Chapters).
    [Parameter(Mandatory=$false)]
    [string]$From = "",

    [Parameter(Mandatory=$false)]
    [string]$To = "",

    # manga | manhwa | webtoons: override the shelf picked from the Weeb Central type.
    [Parameter(Mandatory=$false)]
    [string]$Shelf = "",

    # Show the matches from both sources, download nothing.
    [Parameter(Mandatory=$false)]
    [switch]$List = $false,

    [Parameter(Mandatory=$false)]
    [switch]$DryRun = $false,

    # Show one job / list jobs.
    [Parameter(Mandatory=$false)]
    [string]$Status = "",

    [Parameter(Mandatory=$false)]
    [switch]$Jobs = $false,

    # With -Status / -Jobs: print only JSON.
    [Parameter(Mandatory=$false)]
    [switch]$Json = $false,

    # Internal: the worker spawned by a chapter download.
    [Parameter(Mandatory=$false)]
    [string]$JobFile = ""
)

$libDir = Join-Path (Split-Path -Parent $PSScriptRoot) "lib"
. (Join-Path $libDir "DriveResolver.ps1")
. (Join-Path $libDir "Detach.ps1")
. (Join-Path $libDir "MediaFolders.ps1")
. (Join-Path $PSScriptRoot "Jobs.ps1")
. (Join-Path $PSScriptRoot "WeebCentral.ps1")
. (Join-Path $PSScriptRoot "Nyaa.ps1")

$cfg = Initialize-DlConfig -Section "manga" -Defaults ([PSCustomObject]@{
    destination      = (Join-DlPath (Get-DlHomeDir) "Manga")
    useDriveMetadata = $true
    qbitHost         = "http://localhost:8080"
    minSeeds         = 5
    chapterDelayMs   = 500
})
if (-not $QbitHost) { $QbitHost = $cfg.qbitHost }

# --- Job modes: no query, no destination, no search ---------------------------

if ($JobFile) {
    if (-not (Test-Path -LiteralPath $JobFile)) { Write-Log "Worker: job file not found: $JobFile" 'ERROR'; exit 1 }
    $workerJob = Read-DlmangaJobFile $JobFile
    if (-not $workerJob) { Write-Log "Worker: job file is unreadable: $JobFile" 'ERROR'; exit 1 }
    try { Invoke-DlmangaWorker -Job $workerJob }
    catch {
        Write-Log "Worker crashed: $($_.Exception.Message)" 'ERROR'
        Write-Log "Stack trace: $($_.ScriptStackTrace)" 'DEBUG'
        Complete-DlmangaJob -Job $workerJob -Message "worker crashed: $($_.Exception.Message)"
        exit 1
    }
    exit 0
}

if ($Jobs) {
    Remove-OldDlmangaJobs
    Show-DlmangaJobList -Json:$Json
    exit 0
}

if ($Status) {
    Remove-OldDlmangaJobs
    # The function emits the JSON (with -Json) and then a success flag; collect, print all but
    # the flag, and test the flag.
    $statusOut = @(Show-DlmangaJobStatus -JobId $Status -Json:$Json)
    $statusOut | Where-Object { $_ -isnot [bool] }
    if ($statusOut.Count -gt 0 -and $statusOut[-1] -eq $true) { exit 0 }
    exit 1
}

if (-not $Query -or -not $Query.Trim()) {
    Write-Log "A title is required (or use --jobs / --status ID)." 'ERROR'
    exit 1
}

# --- Arguments ----------------------------------------------------------------

$inv = [Globalization.CultureInfo]::InvariantCulture
$fromNum = $null; $toNum = $null
foreach ($pair in @(@('--from', $From), @('--to', $To))) {
    if (-not $pair[1]) { continue }
    $n = 0.0
    if (-not [double]::TryParse($pair[1], [Globalization.NumberStyles]::Float, $inv, [ref]$n)) {
        Write-Log "$($pair[0]) expects a chapter number, got '$($pair[1])'" 'ERROR'
        exit 1
    }
    if ($pair[0] -eq '--from') { $fromNum = $n } else { $toNum = $n }
}
if ($Shelf -and $Shelf -inotin @('manga', 'manhwa', 'webtoons')) {
    Write-Log "--shelf must be manga, manhwa or webtoons, got '$Shelf'" 'ERROR'
    exit 1
}
$forceChapters = ($Chapters -or $null -ne $fromNum -or $null -ne $toNum)
if ($forceChapters -and $Volumes) {
    Write-Log "--chapters (or --from/--to) and --volumes cannot be combined." 'ERROR'
    exit 1
}

# Resolve destination: -Destination CLI > drive-registry (when useDriveMetadata) > cfg.destination.
if ($Destination) {
    $destRoot = [System.IO.Path]::GetPathRoot($Destination)
    if ($destRoot -and -not (Test-Path $destRoot)) {
        Write-Log "Destination drive '$destRoot' is not connected. Refusing to save to a dead drive." "ERROR"
        exit 1
    }
} elseif ($cfg.useDriveMetadata) {
    $Destination = Resolve-MediaPath -MediaType 'manga' -FallbackPath $cfg.destination
} else {
    $Destination = $cfg.destination
}

try {
    # --- Weeb Central: match and series info ----------------------------------
    $series = $null
    Write-Log "Searching Weeb Central for: $Query" "INFO"
    try {
        $hit = Find-WeebCentralSeries -Query $Query
        if ($hit) { $series = Get-WeebCentralSeries -Id $hit.Id }
    } catch {
        Write-Log "Weeb Central is not reachable: $($_.Exception.Message)" "WARN"
    }
    if ($series) { Write-Log "Weeb Central: $($series.Title) ($($series.Type), $($series.Status))" "INFO" }
    else         { Write-Log "No Weeb Central match for $Query" "INFO" }

    $shelf = Get-MangaShelf -Override $Shelf -Series $series
    $seriesName = ConvertTo-DlFolderName $(if ($series) { $series.Title } else { $Query })
    if (-not $seriesName) { $seriesName = $Query.Trim() }
    $target = Join-DlPath $Destination $shelf $seriesName

    # --- nyaa: only asked when the answer could use it ------------------------
    $candidates = @()
    $pick = $null
    $needNyaa = $List -or $Volumes -or (-not $forceChapters -and -not ($shelf -ne 'Manga' -and $series))
    if ($needNyaa) {
        Write-Log "Searching nyaa.si for: $Query" "INFO"
        try { $candidates = @(Get-NyaaCandidates -Query $Query) }
        catch { Write-Log "nyaa.si is not reachable: $($_.Exception.Message)" "WARN" }
        $pick = Select-NyaaPick -Candidates $candidates -MinSeeds $(if ($Volumes) { 1 } else { [int]$cfg.minSeeds })
    }

    # --- --list: show both sources, download nothing --------------------------
    if ($List) {
        Write-Host ""
        if ($series) {
            $chapterCount = @(Get-WeebCentralChapters -SeriesId $series.Id).Count
            Write-Host "Weeb Central: $($series.Title) | $($series.Type) | $($series.Status) | $chapterCount chapters | shelf $shelf" -ForegroundColor Cyan
        } else {
            Write-Host "Weeb Central: no match" -ForegroundColor DarkGray
        }
        Write-Host "nyaa.si: $($candidates.Count) candidate(s)" -ForegroundColor Cyan
        $i = 0
        foreach ($c in $candidates) {
            $i++
            $state = switch ($c.Verified) { $true { 'comic files' } $false { 'rejected: not comic files' } default { 'not checked' } }
            Write-Host ("[{0}] {1} | {2} seeders | {3} | {4}" -f $i, $c.Title, $c.Seeders, $c.Size, $state) -ForegroundColor White
        }
        Write-Host ""
        Write-Log "Would save to: $target" "INFO"
        exit 0
    }

    $mode = Get-MangaMode -ForceChapters:$forceChapters -ForceVolumes:$Volumes -Shelf $shelf `
                -HasWeebCentral ([bool]$series) -HasNyaa ([bool]$pick)
    switch ($mode) {
        'need-weebcentral' { Write-Log "Chapters need a Weeb Central match, and none was found for $Query" "ERROR"; exit 1 }
        'need-nyaa'        { Write-Log "No usable nyaa.si torrent with comic files and seeders for $Query" "ERROR"; exit 1 }
        'none'             { Write-Log "Nothing found for $Query on Weeb Central or nyaa.si" "ERROR"; exit 1 }
    }

    # --- Torrent mode ---------------------------------------------------------
    if ($mode -eq 'torrent') {
        Write-Host ""
        Write-Host "  Torrent:  $($pick.Title)" -ForegroundColor White
        Write-Host "  Seeders:  $($pick.Seeders)   Size: $($pick.Size)" -ForegroundColor Cyan
        Write-Host "  Shelf:    $shelf" -ForegroundColor Cyan
        Write-Host ""
        if ($DryRun) {
            Write-Log "[DRY RUN] Would add to qBittorrent at ${QbitHost}: $($pick.Title)" "INFO"
            Write-Log "[DRY RUN] Saving to: $target" "INFO"
            exit 0
        }
        if (-not (Add-MangaTorrent -QbitHost $QbitHost -Magnet $pick.Magnet -SavePath $target)) {
            Write-Log "qBittorrent did not accept the torrent" "ERROR"
            exit 1
        }
        Write-Log "Added to qBittorrent: $($pick.Title)" "SUCCESS"
        Write-Log "Saving to: $target" "INFO"
        exit 0
    }

    # --- Chapter mode ---------------------------------------------------------
    $all = @(Get-WeebCentralChapters -SeriesId $series.Id)
    $selected = @(Select-MangaChapters -Chapters $all -From $fromNum -To $toNum)
    if ($selected.Count -eq 0) {
        Write-Log "No chapters on Weeb Central for $($series.Title)$(if ($null -ne $fromNum -or $null -ne $toNum) { ' in that range' })" "ERROR"
        exit 1
    }
    $todo = @($selected | Where-Object {
        -not (Test-Path -LiteralPath (Get-MangaChapterPath -Dir $target -Series $seriesName -Chapter $_)) })
    if ($todo.Count -eq 0) {
        Write-Log "$($series.Title) is up to date: all $($selected.Count) chapters are already in $target" "SUCCESS"
        exit 0
    }

    $numbered = @($todo | Where-Object { -not $_.IsSpecial })
    $rangeText = if ($numbered.Count -gt 0) { "Ch.$($numbered[0].NumberText)-Ch.$($numbered[-1].NumberText)" } else { 'specials only' }
    if ($numbered.Count -eq 1) { $rangeText = "Ch.$($numbered[0].NumberText)" }
    Write-Host ""
    Write-Host "  Title:    $($series.Title)" -ForegroundColor White
    Write-Host "  Type:     $($series.Type)" -ForegroundColor Cyan
    Write-Host "  Status:   $($series.Status)" -ForegroundColor Cyan
    Write-Host "  Chapters: $($todo.Count) ($rangeText)" -ForegroundColor Cyan
    Write-Host "  Folder:   $target" -ForegroundColor Cyan
    Write-Host "  Source:   Weeb Central direct download (one .cbz per chapter)" -ForegroundColor Cyan
    Write-Host ""

    if ($DryRun) {
        Write-Log "[DRY RUN] would start a background job to download $($todo.Count) chapters" "INFO"
        exit 0
    }

    $job = New-DlmangaJob -Title $series.Title -SeriesName $seriesName -Shelf $shelf -Destination $target `
                          -Series $series -Chapters $todo -DelayMs ([int]$cfg.chapterDelayMs)
    [void](Start-DlmangaJob -Job $job -ScriptPath (Join-Path $PSScriptRoot 'Add-Manga.ps1'))
    Write-Log "Background job started: $($series.Title) ($($todo.Count) chapters)" "SUCCESS"
    Write-Host "  Job ID:   $($job.id)" -ForegroundColor Yellow
    Write-Host "  Check:    dlmanga --status $($job.id)"
    Write-Host ""
    exit 0
} catch {
    Write-Log "Exception occurred: $($_.Exception.Message)" "ERROR"
    exit 1
}
