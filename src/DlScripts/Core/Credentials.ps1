# The per-user credential store (ADR 0009): named credentials (a user name and a secret) in
# <config root>/credentials/<name>.json. On Windows the secret is DPAPI-encrypted for the current user;
# on Linux it is stored as is in a file only the owner can read (mode 0600).

$script:DL_CREDENTIAL_NAME_PATTERN = '^[A-Za-z0-9-]+$'
$script:DL_CREDENTIAL_FOLDER = 'credentials'

function Assert-DlCredentialName {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Name)

    if ($Name -notmatch $script:DL_CREDENTIAL_NAME_PATTERN) {
        throw (New-DlUsageError -Message "Invalid credential name '$Name': use letters, digits and dashes only.")
    }
}

function Get-DlCredentialPath {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Name)

    Assert-DlCredentialName -Name $Name
    return (Join-Path (Join-Path (Get-DlConfigRoot) $script:DL_CREDENTIAL_FOLDER) "$Name.json")
}

function Set-DlUnixMode600 {
    # Mode 0600: SetUnixFileMode on pwsh 7.3+, else chmod.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $method = [System.IO.File].GetMethod('SetUnixFileMode', [Type[]]@([string], [System.IO.UnixFileMode]))
    if ($method) {
        [System.IO.File]::SetUnixFileMode($Path, [System.IO.UnixFileMode]'UserRead, UserWrite')
    } else {
        & chmod 600 $Path
    }
}

function Set-DlOwnerOnlyFile {
    # Does nothing on Windows (DPAPI protects the secret).
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-DlWindows)) {
        Set-DlUnixMode600 -Path $Path
    }
}

function Set-DlCredential {
    <#
    .SYNOPSIS
    Stores a named credential: the user name and the secret (encrypted for this user on Windows, in a 0600 file on Linux).
    .PARAMETER Name
    Letters, digits and dashes.
    .PARAMETER UserName
    The login name, email or API id.
    .PARAMETER Secret
    The password or key, as a SecureString.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$UserName,
        [Parameter(Mandatory)][securestring]$Secret
    )

    $path = Get-DlCredentialPath -Name $Name
    Initialize-DlDirectory -Path (Split-Path -Parent $path) | Out-Null
    $protected = Test-DlWindows
    $stored = if ($protected) {
        ConvertFrom-SecureString -SecureString $Secret
    } else {
        [System.Net.NetworkCredential]::new('', $Secret).Password
    }
    $json = [pscustomobject]@{ userName = $UserName; secret = $stored; protected = $protected } | ConvertTo-Json -Compress
    if (-not $protected) {
        # Create the file private first, so the secret is never readable by others.
        Write-DlTextFile -Path $path -Content ''
        Set-DlOwnerOnlyFile -Path $path
    }
    Write-DlTextFile -Path $path -Content $json
    return $path
}

function Get-DlCredential {
    <#
    .SYNOPSIS
    Returns a stored credential as Name, UserName and Secret (a SecureString); throws naming `dl credential set <name>` when there is none.
    .PARAMETER Name
    The credential's name.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    $path = Get-DlCredentialPath -Name $Name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "No credential named '$Name'. Run: dl credential set $Name"
    }
    $stored = [System.IO.File]::ReadAllText($path) | ConvertFrom-Json
    $secret = if ($stored.protected) {
        ConvertTo-SecureString -String $stored.secret
    } else {
        ConvertTo-SecureString -String $stored.secret -AsPlainText -Force
    }
    return [pscustomobject]@{ PSTypeName = 'DlScripts.Credential'; Name = $Name; UserName = [string]$stored.userName; Secret = $secret }
}

function ConvertFrom-DlSecret {
    <#
    .SYNOPSIS
    The plain text of a credential's secret, for the one place that must put it in an HTTP form. Never log it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][securestring]$Secret)

    return [System.Net.NetworkCredential]::new('', $Secret).Password
}

function Get-DlCredentialName {
    <#
    .SYNOPSIS
    Lists the stored credentials as Name and UserName; the secrets are never read.
    #>
    [CmdletBinding()]
    param()

    $folder = Join-Path (Get-DlConfigRoot) $script:DL_CREDENTIAL_FOLDER
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
        return @()
    }
    $rows = foreach ($file in (Get-ChildItem -LiteralPath $folder -Filter '*.json' -File | Sort-Object -Property Name)) {
        $stored = [System.IO.File]::ReadAllText($file.FullName) | ConvertFrom-Json
        [pscustomobject]@{ Name = $file.BaseName; UserName = [string]$stored.userName }
    }
    return @($rows)
}

function Remove-DlCredential {
    <#
    .SYNOPSIS
    Deletes a stored credential; returns $false when there was none.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Name)

    $path = Get-DlCredentialPath -Name $Name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return $false
    }
    Remove-Item -LiteralPath $path -Force
    return $true
}
