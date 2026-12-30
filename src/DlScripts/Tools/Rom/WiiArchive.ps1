# The Wii Redump set on archive.org: every verified Wii disc, one .zip per disc (the .iso inside), spread over six
# items. The file lists are read once into <data root>\cache\wii-index.json and matched like the PS2 archive.

$script:WII_ARCHIVE_ITEMS = @(1..6 | ForEach-Object { "Wii-Redump-2024-Individual-Games-Part$_" })
$script:WII_ARCHIVE_PATH_RX = '^Wii-Redump-2024-Individual-Games-Part\d+/'
$script:WII_INDEX_MAX_AGE_DAYS = 30

function Get-WiiIndexPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    return (Join-Path (Join-Path (Get-DlDataRoot) 'cache') 'wii-index.json')
}

function ConvertTo-WiiIndex {
    # The index document from each item's file list: @{ files = @(@{ index; path = '<item>/<name>'; length }) }, zips only.
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$ItemFiles)

    $files = New-Object System.Collections.Generic.List[object]
    foreach ($item in @($ItemFiles.Keys | Sort-Object)) {
        foreach ($file in @($ItemFiles[$item] | Where-Object { $_.name -match '(?i)\.zip$' })) {
            $files.Add([ordered]@{ index = $files.Count; path = "$item/$($file.name)"; length = [long]$file.size })
        }
    }
    return [ordered]@{ files = $files.ToArray() }
}

function Import-WiiIndex {
    # The cached index; rebuilt from archive.org when missing or older than a month (items get reorganised or pulled).
    [CmdletBinding()]
    param()

    $path = Get-WiiIndexPath
    $cache = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
    if (-not $cache -or $cache.LastWriteTime -lt (Get-Date).AddDays(-$script:WII_INDEX_MAX_AGE_DAYS)) {
        Write-DlLog -Level INFO -Message 'Reading the Wii archive file lists from archive.org.'
        try {
            $itemFiles = @{}
            foreach ($item in $script:WII_ARCHIVE_ITEMS) { $itemFiles[$item] = @(Get-IaItemFile -Identifier $item) }
            Write-DlTextFile -Path $path -Content (ConvertTo-Json -InputObject (ConvertTo-WiiIndex -ItemFiles $itemFiles) -Depth 5 -Compress)
        } catch {
            if (-not $cache) { throw }
            Write-DlLog -Level WARN -Message "Could not refresh the Wii archive index, using the old one: $($_.Exception.Message)"
        }
    }
    return ([System.IO.File]::ReadAllText($path) | ConvertFrom-Json)
}

function Get-WiiArchiveUrl {
    # The download URL of an index path ('<item>/<name>').
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    $item, $name = $Path -split '/', 2
    return (Get-IaDownloadUrl -Identifier $item -Name $name)
}
