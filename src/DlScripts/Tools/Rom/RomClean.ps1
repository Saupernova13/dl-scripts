# What dl clean may delete from the rom tool: working folders of dead jobs, leftover torrent staging, saved bot
# .torrent files, the debug page and rebuildable caches. A job that is not completed (running, orphaned, or failed
# and resumable) keeps its working folder, its torrent staging folder and its .torrent (a resume re-adds from it).

function Get-RomProtectedPath {
    # The working and staging folders and the .torrent of every rom job that is not completed.
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Job)

    $paths = @()
    foreach ($job in $Job) {
        if ($job.effectiveStatus -eq 'completed') { continue }
        # A PS5 job's destination is not a folder here, so it has no working folder.
        if ((Get-DlJobStateValue -Job $job -Name 'kind') -ne 'ps5') { $paths += (Get-RomWorkDir -Job $job) }
        if ($job.state.PSObject.Properties['savePath'] -and $job.state.savePath) { $paths += [string]$job.state.savePath }
        if ($job.state.PSObject.Properties['torrentFile'] -and $job.state.torrentFile) { $paths += [string]$job.state.torrentFile }
    }
    return @($paths)
}

function Get-RomCleanTarget {
    [CmdletBinding()]
    param()

    $jobs = @(Get-DlJobList | Where-Object { $_.tool -eq 'rom' })
    $protected = @(Get-RomProtectedPath -Job $jobs)
    $targets = @()
    # Where downloads staged before they moved beside the ROMs: nothing there belongs to a job any more.
    $workRoot = Join-Path (Get-DlDataRoot) 'rom-work'
    foreach ($item in @(if (Test-Path -LiteralPath $workRoot) { Get-ChildItem -LiteralPath $workRoot -Force })) {
        $targets += [pscustomobject]@{ Kind = 'work'; Path = $item.FullName; Note = 'interrupted download or extraction working folder' }
    }
    $local = @($jobs | Where-Object { (Get-DlJobStateValue -Job $_ -Name 'kind') -ne 'ps5' })
    $roots = @(Get-RomRoot) + @($local | ForEach-Object { Split-Path -Parent $_.destination }) | Where-Object { $_ } | Select-Object -Unique
    foreach ($root in $roots) {
        $staging = Join-Path $root $script:ROM_TORRENT_STAGING
        foreach ($item in @(if (Test-Path -LiteralPath $staging) { Get-ChildItem -LiteralPath $staging -Force })) {
            if ($protected -contains $item.FullName) { continue }
            $targets += [pscustomobject]@{ Kind = 'work'; Path = $item.FullName; Note = 'torrent staging leftover' }
        }
    }
    $torrents = Join-Path (Join-Path (Get-DlDataRoot) 'telegram') 'torrents'
    foreach ($item in @(if (Test-Path -LiteralPath $torrents) { Get-ChildItem -LiteralPath $torrents -Filter '*.torrent' -File })) {
        if ($protected -contains $item.FullName) { continue }
        $targets += [pscustomobject]@{ Kind = 'work'; Path = $item.FullName; Note = 'bot .torrent of a finished download' }
    }
    $debug = Join-Path (Get-DlDataRoot) 'rom-debug.html'
    if (Test-Path -LiteralPath $debug) { $targets += [pscustomobject]@{ Kind = 'work'; Path = $debug; Note = 'saved debug page' } }
    foreach ($name in 'ps2-index.json', 'ps2-gamedb.json', 'wii-index.json') {
        $cache = Join-Path (Join-Path (Get-DlDataRoot) 'cache') $name
        if (Test-Path -LiteralPath $cache) { $targets += [pscustomobject]@{ Kind = 'cache'; Path = $cache; Note = 'rebuilt on demand' } }
    }
    return @($targets)
}

Register-DlCleaner -Tool 'rom' -Function 'Get-RomCleanTarget'
