# dl clean: reclaim the disk the tools hold. Each tool registers a cleaner (Register-DlCleaner) naming what it
# leaves behind; --all also clears finished job records and logs. Never anything a running job uses.

$script:DL_CLEAN_FINISHED = @('completed', 'failed')

function Get-DlPathBytes {
    [CmdletBinding()]
    [OutputType([long])]
    param([Parameter(Mandatory)][string]$Path)

    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if (-not $item.PSIsContainer) { return [long]$item.Length }
        $total = [long]0
        foreach ($file in @(Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue)) { $total += $file.Length }
        return $total
    } catch {
        return 0
    }
}

function Get-DlTotalBytes {
    [CmdletBinding()]
    [OutputType([long])]
    param([object[]]$Target)

    $total = [long]0
    foreach ($entry in @($Target)) { $total += [long]$entry.bytes }
    return $total
}

function Get-DlCleanTarget {
    # What every registered cleaner offers, as tool, kind, path, bytes and note; a failing cleaner is a warning, not an abort.
    [CmdletBinding()]
    param([switch]$IncludeJobs)

    $targets = @()
    foreach ($cleaner in Get-DlCleanerList) {
        try {
            foreach ($entry in @(& $cleaner.Function)) {
                $targets += [pscustomobject]@{ tool = $cleaner.Tool; kind = [string]$entry.Kind; path = [string]$entry.Path; bytes = (Get-DlPathBytes -Path $entry.Path); note = [string]$entry.Note }
            }
        } catch {
            Write-DlLog -Level WARN -Message "The $($cleaner.Tool) cleaner failed: $($_.Exception.Message)"
        }
    }
    if ($IncludeJobs) {
        foreach ($job in @(Get-DlJobList | Where-Object { $script:DL_CLEAN_FINISHED -contains $_.effectiveStatus })) {
            foreach ($path in @((Get-DlJobPath -Id $job.id), (Get-DlJobLogPath -Id $job.id))) {
                if (Test-Path -LiteralPath $path) {
                    $targets += [pscustomobject]@{ tool = [string]$job.tool; kind = 'job'; path = $path; bytes = (Get-DlPathBytes -Path $path); note = "job record ($($job.effectiveStatus))" }
                }
            }
        }
    }
    return @($targets)
}

function Invoke-DlClean {
    <#
    .SYNOPSIS
    Deletes what the tools leave behind: interrupted downloads, working folders and rebuildable caches.
    .DESCRIPTION
    Never touches anything a running job uses. --list shows what would go and deletes nothing. --all also
    removes the records and logs of finished jobs of every tool.
    .PARAMETER All
    Also remove finished (completed or failed) job records and their logs.
    .PARAMETER List
    Show what would be removed and remove nothing.
    #>
    [CmdletBinding()]
    param([switch]$All, [switch]$List)

    $targets = @(Get-DlCleanTarget -IncludeJobs:$All)
    $bytes = Get-DlTotalBytes -Target $targets
    if ($List -or $targets.Count -eq 0) {
        $message = if ($targets.Count -eq 0) { 'Nothing to clean.' } else { "$($targets.Count) item(s), $(Format-DlBytes -Bytes $bytes) would be removed." }
        $items = @($targets | ForEach-Object { $_ | Add-Member -NotePropertyName label -NotePropertyValue ('{0,-9} {1,10}  {2}  {3}' -f $_.kind, (Format-DlBytes -Bytes $_.bytes), $_.path, $_.note) -PassThru })
        return (New-DlResult -Tool 'clean' -Status listed -Title 'Clean' -Message $message -Data @{ items = $items; bytes = $bytes })
    }
    $removed = @()
    $failed = @()
    foreach ($target in $targets) {
        try {
            Remove-Item -LiteralPath $target.path -Recurse -Force -ErrorAction Stop
            $removed += $target
        } catch {
            Write-DlLog -Level WARN -Message "Could not remove $($target.path): $($_.Exception.Message)"
            $failed += $target
        }
    }
    $freed = Get-DlTotalBytes -Target $removed
    $message = "Removed $($removed.Count) item(s), freed $(Format-DlBytes -Bytes $freed)."
    if ($failed.Count -gt 0) { $message += " $($failed.Count) could not be removed (in use?)." }
    return (New-DlResult -Tool 'clean' -Status saved -Title 'Clean' -Message $message -Data @{
            removed = @($removed | ForEach-Object { $_.path }); failed = @($failed | ForEach-Object { $_.path }); bytes = $freed })
}

Register-DlCommand -Name 'clean' -Function 'Invoke-DlClean' -Summary 'Delete interrupted downloads, working folders and caches'
