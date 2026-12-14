# pixeldrain.com: a shared file's name and size, and the URI that downloads it.

$script:PIXELDRAIN_API = 'https://pixeldrain.com/api/file'
$script:PIXELDRAIN_PAGE_PATTERN = '^https?://(?:www\.)?pixeldrain\.com/u/([A-Za-z0-9]+)'

function Get-PixelDrainId {
    <#
    .SYNOPSIS
    The file id in a pixeldrain.com/u/<id> link, or $null for any other URI.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Uri)

    $match = [regex]::Match($Uri, $script:PIXELDRAIN_PAGE_PATTERN)
    if ($match.Success) {
        return $match.Groups[1].Value
    }
}

function Get-PixelDrainFile {
    <#
    .SYNOPSIS
    Reads a file's info: @{ Id; Name; Size; Uri } where Uri downloads it.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Id)

    $info = Invoke-DlHttp -Uri "$script:PIXELDRAIN_API/$Id/info" -As Json
    return [pscustomobject]@{
        Id   = $Id
        Name = [string]$info.name
        Size = [long]$info.size
        Uri  = "${script:PIXELDRAIN_API}/${Id}?download"
    }
}
