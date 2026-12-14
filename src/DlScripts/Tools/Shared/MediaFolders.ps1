# Naming drift must not split a library: "J R R Tolkien" and "J.R.R. Tolkien" are one author, so
# a tool asks these helpers for the folder or file that already exists before it makes a new one.

function Resolve-DlChildFolder {
    <#
    .SYNOPSIS
    Returns the folder for -Name under -Parent: an existing child whose match key equals the name's, else a new path.
    .DESCRIPTION
    Nothing is created. The new path is <Parent>/<safe name>; a name with nothing usable in it throws.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Parent,
        [Parameter(Mandatory)][string]$Name
    )

    $key = ConvertTo-DlMatchKey -Text $Name
    if ($key -and (Test-Path -LiteralPath $Parent -PathType Container)) {
        $existing = Get-ChildItem -LiteralPath $Parent -Directory | Sort-Object -Property Name |
            Where-Object { (ConvertTo-DlMatchKey -Text $_.Name) -eq $key } | Select-Object -First 1
        if ($existing) {
            return $existing.FullName
        }
    }
    return (Join-Path $Parent (ConvertTo-DlSafeName -Text $Name))
}

function Find-DlExistingFile {
    <#
    .SYNOPSIS
    Returns the file in -Folder with this extension whose base name matches -Name by match key, or $null.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Folder,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Extension
    )

    $key = ConvertTo-DlMatchKey -Text $Name
    if (-not $key -or -not (Test-Path -LiteralPath $Folder -PathType Container)) {
        return $null
    }
    $suffix = '.' + $Extension.TrimStart('.')
    return (Get-ChildItem -LiteralPath $Folder -File | Sort-Object -Property Name |
            Where-Object { $_.Extension -eq $suffix -and (ConvertTo-DlMatchKey -Text $_.BaseName) -eq $key } |
            Select-Object -First 1)
}
