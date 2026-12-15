# What dl clean may delete from the rom tool: working folders of dead jobs, leftover torrent staging, the debug
# page and rebuildable caches. A job that is not completed (running, orphaned, or failed and resumable) keeps
# its working folder and its torrent staging folder.

function Get-RomProtectedPath {
    # The working and staging folders of every rom job that is not completed.
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Job)

    $paths = @()
    foreach ($job in $Job) {
        if ($job.effectiveStatus -eq 'completed') { continue }
        $paths += (Get-RomWorkDir -JobId $job.id)
        if ($job.state.PSObject.Properties['savePath'] -and $job.state.savePath) { $paths += [string]$job.state.savePath }
    }
    return @($paths)
}

function Get-RomCleanTarget {
    [CmdletBinding()]
    param()

    $jobs = @(Get-DlJobList | Where-Object { $_.tool -eq 'rom' })
    $protected = @(Get-RomProtectedPath -Job $jobs)
    $targets = @()
    $workRoot = Join-Path (Get-DlDataRoot) 'rom-work'
    foreach ($item in @(if (Test-Path -LiteralPath $workRoot) { Get-ChildItem -LiteralPath $workRoot -Force })) {
        if ($protected -contains $item.FullName) { continue }
        $targets += [pscustomobject]@{ Kind = 'work'; Path = $item.FullName; Note = 'interrupted download or extraction working folder' }
    }
    $roots = @(Get-RomRoot) + @($jobs | ForEach-Object { Split-Path -Parent $_.destination }) | Where-Object { $_ } | Select-Object -Unique
    foreach ($root in $roots) {
        $staging = Join-Path $root $script:ROM_TORRENT_STAGING
        foreach ($item in @(if (Test-Path -LiteralPath $staging) { Get-ChildItem -LiteralPath $staging -Force })) {
            if ($protected -contains $item.FullName) { continue }
            $targets += [pscustomobject]@{ Kind = 'work'; Path = $item.FullName; Note = 'torrent staging leftover' }
        }
    }
    $debug = Join-Path (Get-DlDataRoot) 'rom-debug.html'
    if (Test-Path -LiteralPath $debug) { $targets += [pscustomobject]@{ Kind = 'work'; Path = $debug; Note = 'saved debug page' } }
    foreach ($name in 'ps2-index.json', 'ps2-gamedb.json') {
        $cache = Join-Path (Join-Path (Get-DlDataRoot) 'cache') $name
        if (Test-Path -LiteralPath $cache) { $targets += [pscustomobject]@{ Kind = 'cache'; Path = $cache; Note = 'rebuilt on demand' } }
    }
    return @($targets)
}

Register-DlCleaner -Tool 'rom' -Function 'Get-RomCleanTarget'
