# archive.org: an item's file list (metadata API) and a file's download URL. No account is needed;
# downloads redirect to a storage node that honours Range, so the HTTP engine resumes them.

$script:IA_BASE_URL = 'https://archive.org'

function Get-IaItemFile {
    # The uploaded (original) files of an item: @{ name; size }. Derived files (thumbnails, torrents) and entries
    # without a size (still being processed) are left out.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Identifier)

    $response = Invoke-DlHttp -Uri "$script:IA_BASE_URL/metadata/$Identifier/files" -As Json
    if (-not $response -or -not $response.PSObject.Properties['result']) { throw "archive.org has no file list for '$Identifier'." }
    return @($response.result | Where-Object { $_.source -eq 'original' -and $_.PSObject.Properties['size'] } | ForEach-Object { @{ name = [string]$_.name; size = [long]$_.size } })
}

function Get-IaDownloadUrl {
    # The download URL of one file of an item; each path segment is escaped (Redump names hold spaces, commas, brackets).
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Identifier, [Parameter(Mandatory)][string]$Name)

    $path = (($Name -split '/') | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
    return "$script:IA_BASE_URL/download/$Identifier/$path"
}
