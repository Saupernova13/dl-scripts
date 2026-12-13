# Add-Book.ps1
# Search Library Genesis for a book, download the best file and file it into the book library.
# Configuration sourced from %LOCALAPPDATA%\dlScripts\config.json (section "book").

param(
    [Parameter(Mandatory=$true)]
    [string]$Query,

    [Parameter(Mandatory=$false)]
    [string]$Destination = "",

    [Parameter(Mandatory=$false)]
    [int]$MaxResults = 0,

    [Parameter(Mandatory=$false)]
    [switch]$Interactive = $false,

    [Parameter(Mandatory=$false)]
    [switch]$DryRun = $false
)

$libDir = Join-Path (Split-Path -Parent $PSScriptRoot) "lib"
. (Join-Path $libDir "DriveResolver.ps1")
. (Join-Path $libDir "MediaFolders.ps1")
. (Join-Path $PSScriptRoot "LibGen.ps1")

$cfg = Initialize-DlConfig -Section "book" -Defaults ([PSCustomObject]@{
    destination      = (Join-DlPath (Get-DlHomeDir) "Books")
    useDriveMetadata = $true
    mirrors          = @("https://libgen.la", "https://libgen.li", "https://libgen.gl", "https://libgen.bz", "https://libgen.vg")
    language         = "English"
    novelFormats     = @("epub", "azw3", "mobi", "pdf")
    textbookFormats  = @("pdf", "epub", "djvu")
    maxResults       = 10
})
if ($MaxResults -eq 0) { $MaxResults = $cfg.maxResults }

# Resolve destination: -Destination CLI > drive-registry (when useDriveMetadata) > cfg.destination.
if ($Destination) {
    $destRoot = [System.IO.Path]::GetPathRoot($Destination)
    if ($destRoot -and -not (Test-Path $destRoot)) {
        Write-Log "Destination drive '$destRoot' is not connected. Refusing to save to a dead drive." "ERROR"
        exit 1
    }
} elseif ($cfg.useDriveMetadata) {
    $Destination = Resolve-MediaPath -MediaType 'book' -FallbackPath $cfg.destination
} else {
    $Destination = $cfg.destination
}

try {
    Write-Log "Searching Library Genesis for: $Query" "INFO"
    $search = Invoke-LibGenSearch -Mirrors @($cfg.mirrors) -Query $Query -Language $cfg.language
    Write-Log "$($search.Books.Count) row(s) from $($search.Mirror)" "DEBUG"

    $candidates = @(Select-LibGenBook -Books $search.Books -Query $Query -Language $cfg.language `
        -NovelFormats @($cfg.novelFormats) -TextbookFormats @($cfg.textbookFormats))
    if ($candidates.Count -eq 0) {
        Write-Log "No match for $Query" "ERROR"
        if ($search.Books.Count -gt 0) {
            $exts = @($search.Books | ForEach-Object { $_.Ext } | Sort-Object -Unique) -join ", "
            Write-Log "Rows were found but none in an allowed format. Formats seen: $exts" "ERROR"
        }
        exit 1
    }

    $shown = @($candidates | Select-Object -First $MaxResults)
    if ($DryRun -or $Interactive) {
        for ($i = 0; $i -lt $shown.Count; $i++) {
            $b = $shown[$i]
            Write-Host "[$($i+1)] " -NoNewline -ForegroundColor Yellow
            Write-Host "$($b.Title) - $(Format-BookAuthor $b.Author) ($($b.Year)) $($b.Ext) $($b.Size) [$($b.Kind)]" -ForegroundColor White
        }
    }

    $pick = 0
    if ($Interactive -and -not $DryRun -and $shown.Count -gt 1) {
        $pick = [int](Read-Host "Select book [1-$($shown.Count)] or 0 to cancel") - 1
        if ($pick -lt 0 -or $pick -ge $shown.Count) { Write-Log "User cancelled selection" "WARN"; exit 0 }
    }
    $ordered = @($shown[$pick]) + @($candidates | Where-Object { $_.Md5 -ne $shown[$pick].Md5 })
    $limit = if ($Interactive) { 1 } else { 3 }

    if ($DryRun) {
        Write-Log "[DRY RUN] Would save: $(Get-BookTargetPath -Root $Destination -Book $ordered[0])" "INFO"
        exit 0
    }

    $mirrors = @($search.Mirror) + @($cfg.mirrors | Where-Object { $_ -ne $search.Mirror })
    foreach ($book in ($ordered | Select-Object -First $limit)) {
        $target = Get-BookTargetPath -Root $Destination -Book $book
        if (Test-Path -LiteralPath $target) {
            Write-Log "Already in the library: $target" "SUCCESS"
            exit 0
        }
        Write-Log "Downloading: $($book.Title) ($($book.Ext), $($book.Size))" "INFO"
        New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force | Out-Null
        if (Save-LibGenBook -Book $book -Mirrors $mirrors -OutFile $target) {
            Write-Log "Saved: $target" "SUCCESS"
            exit 0
        }
        Write-Log "Could not download $($book.Title)" "WARN"
    }
    Write-Log "Download failed for every candidate tried" "ERROR"
    exit 1
} catch {
    Write-Log "Exception occurred: $($_.Exception.Message)" "ERROR"
    exit 1
}
