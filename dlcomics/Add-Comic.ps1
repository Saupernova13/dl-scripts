# Add-Comic.ps1
# Download a Western comic book from GetComics (a background job streaming the files into
# <root>\<Series>), for a Kavita "Comic" library.
# Configuration sourced from %LOCALAPPDATA%\dlScripts\config.json (section "comics").
#
# -JobFile is the background worker's own entry point.

param(
    [Parameter(Mandatory=$false)]
    [string]$Query = "",

    [Parameter(Mandatory=$false)]
    [string]$Destination = "",

    # Every post of the picked series, oldest first, instead of the single best post.
    [Parameter(Mandatory=$false)]
    [switch]$All = $false,

    # --list and --dry-run are the same here: show the ranked candidates, download nothing.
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

    # Internal: the worker spawned by a download.
    [Parameter(Mandatory=$false)]
    [string]$JobFile = ""
)

$libDir = Join-Path (Split-Path -Parent $PSScriptRoot) "lib"
. (Join-Path $libDir "DriveResolver.ps1")
. (Join-Path $libDir "Detach.ps1")
. (Join-Path $PSScriptRoot "Jobs.ps1")
. (Join-Path $PSScriptRoot "GetComics.ps1")

$cfg = Initialize-DlConfig -Section "comics" -Defaults ([PSCustomObject]@{
    destination      = (Join-DlPath (Get-DlHomeDir) "Comics")
    useDriveMetadata = $true
})

# --- Job modes: no query, no destination, no search ---------------------------

if ($JobFile) {
    if (-not (Test-Path -LiteralPath $JobFile)) { Write-Log "Worker: job file not found: $JobFile" 'ERROR'; exit 1 }
    $workerJob = Read-DlcomicsJobFile $JobFile
    if (-not $workerJob) { Write-Log "Worker: job file is unreadable: $JobFile" 'ERROR'; exit 1 }
    try { Invoke-DlcomicsWorker -Job $workerJob }
    catch {
        Write-Log "Worker crashed: $($_.Exception.Message)" 'ERROR'
        Write-Log "Stack trace: $($_.ScriptStackTrace)" 'DEBUG'
        Complete-DlcomicsJob -Job $workerJob -Message "worker crashed: $($_.Exception.Message)"
        exit 1
    }
    exit 0
}

if ($Jobs) {
    Remove-OldDlcomicsJobs
    Show-DlcomicsJobList -Json:$Json
    exit 0
}

if ($Status) {
    Remove-OldDlcomicsJobs
    # The function emits the JSON (with -Json) and then a success flag; collect, print all but
    # the flag, and test the flag.
    $statusOut = @(Show-DlcomicsJobStatus -JobId $Status -Json:$Json)
    $statusOut | Where-Object { $_ -isnot [bool] }
    if ($statusOut.Count -gt 0 -and $statusOut[-1] -eq $true) { exit 0 }
    exit 1
}

if (-not $Query -or -not $Query.Trim()) {
    Write-Log "A title or GetComics post URL is required (or use --jobs / --status ID)." 'ERROR'
    exit 1
}
$Query = $Query.Trim()

# Resolve destination: -Destination CLI > drive-registry (when useDriveMetadata) > cfg.destination.
if ($Destination) {
    $destRoot = [System.IO.Path]::GetPathRoot($Destination)
    if ($destRoot -and -not (Test-Path $destRoot)) {
        Write-Log "Destination drive '$destRoot' is not connected. Refusing to save to a dead drive." "ERROR"
        exit 1
    }
} elseif ($cfg.useDriveMetadata) {
    $Destination = Resolve-MediaPath -MediaType 'comic' -FallbackPath $cfg.destination
} else {
    $Destination = $cfg.destination
}

try {
    # --- Find the post ---------------------------------------------------------
    $ranked = @()
    $pick = $null
    if ($Query -match '^https?://(?:www\.)?getcomics\.org/\S+$') {
        Write-Log "Reading GetComics post: $Query" "INFO"
        $post = Get-GetComicsPost -Url $Query
        if (-not $post.Title) { Write-Log "No GetComics post found at $Query" "ERROR"; exit 1 }
        $cand = [PSCustomObject]@{ Score = 0; Position = 1; Title = $post.Title; Url = $Query; Series = (Get-ComicSeriesName $post.Title) }
        $ranked = @($cand)
        if ($post.Items.Count -gt 0) { $pick = [PSCustomObject]@{ Candidate = $cand; Post = $post } }
    } else {
        Write-Log "Searching GetComics for: $Query" "INFO"
        $results = @(Find-GetComicsResults -Query $Query)
        $ranked = @(Select-ComicCandidates -Results $results -Query $Query)
        if ($ranked.Count -eq 0) { Write-Log "Nothing found for $Query on GetComics" "ERROR"; exit 1 }
        $pick = Get-ComicPick -Ranked $ranked
    }
    if (-not $pick) {
        Write-Log "No direct download on $($ranked[0].Url) (external hosts only)" "ERROR"
        exit 1
    }

    # --- --all: every post of the pick's series, oldest first ------------------
    $posts = @($pick.Post)
    if ($All -and $results) {
        $posts = @()
        foreach ($r in @(Select-ComicSeriesPosts -Results $results -Series $pick.Candidate.Series)) {
            if ($r.Url -eq $pick.Post.Url) { $posts += $pick.Post; continue }
            try { $p = Get-GetComicsPost -Url $r.Url }
            catch { Write-Log "Skipping $($r.Title): $($_.Exception.Message)" "WARN"; continue }
            if ($p.Items.Count -eq 0) { Write-Log "Skipping $($r.Title): no direct download" "WARN"; continue }
            $posts += $p
        }
    }
    $items = @($posts | ForEach-Object { $_.Items })

    $seriesName = ConvertTo-ComicFolderName $pick.Candidate.Series
    if (-not $seriesName) { $seriesName = ConvertTo-ComicFolderName $Query }
    if (-not $seriesName) { $seriesName = 'Comics' }
    $target = Join-DlPath $Destination $seriesName

    # --- --list / --dry-run: show the ranking and the plan, download nothing ---
    if ($DryRun) {
        Write-Host ""
        $i = 0
        foreach ($c in @($ranked | Select-Object -First 15)) {
            $i++
            Write-Host ("[{0}] {1} | {2} | {3}" -f $i, $c.Score, $c.Title, $c.Url) -ForegroundColor White
        }
        Write-Host ""
        Write-Host "Pick: $($pick.Post.Title) ($($pick.Post.Url))" -ForegroundColor Cyan
        foreach ($p in $posts) {
            Write-Host "  $($p.Title) | Size: $($p.Size)" -ForegroundColor Cyan
            foreach ($it in $p.Items) { Write-Host "    - $($it.Label)" }
        }
        Write-Host ""
        Write-Log "[DRY RUN] would start a background job to download $($items.Count) files into $target" "INFO"
        exit 0
    }

    $jobTitle = if ($posts.Count -eq 1) { $posts[0].Title } else { "$seriesName ($($posts.Count) posts)" }
    Write-Host ""
    foreach ($p in $posts) { Write-Host "  Post:     $($p.Title)" -ForegroundColor White }
    Write-Host "  Series:   $seriesName" -ForegroundColor Cyan
    Write-Host "  Items:    $($items.Count)" -ForegroundColor Cyan
    Write-Host "  Size:     $((@($posts | ForEach-Object { $_.Size } | Where-Object { $_ })) -join ', ')" -ForegroundColor Cyan
    Write-Host "  Folder:   $target" -ForegroundColor Cyan
    Write-Host ""

    $job = New-DlcomicsJob -Title $jobTitle -SeriesName $seriesName -Destination $target `
                           -Posts @($posts | ForEach-Object { $_.Title }) -Items $items
    [void](Start-DlcomicsJob -Job $job -ScriptPath (Join-Path $PSScriptRoot 'Add-Comic.ps1'))
    Write-Log "Background job started: $jobTitle ($($items.Count) files)" "SUCCESS"
    Write-Host "  Job ID:   $($job.id)" -ForegroundColor Yellow
    Write-Host "  Check:    dlcomics --status $($job.id)"
    Write-Host ""
    exit 0
} catch {
    Write-Log "Exception occurred: $($_.Exception.Message)" "ERROR"
    exit 1
}
