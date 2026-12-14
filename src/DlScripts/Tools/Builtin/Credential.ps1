# dl credential: set, list or remove a stored credential (ADR 0009).

function Invoke-DlCredential {
    <#
    .SYNOPSIS
    Stores, lists or removes a named credential (appnetica, telegram, qbittorrent...).
    .DESCRIPTION
    set prompts for the user name and for the secret (hidden). This is a human-only setup command,
    so the rule that commands never prompt (ADR 0012) does not apply to it. list shows names and user
    names, never secrets. remove deletes one.
    .PARAMETER Action
    set, list or remove.
    .PARAMETER Name
    The credential's name: letters, digits and dashes. Not used by list.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][ValidateSet('set', 'list', 'remove')][string]$Action,
        [Parameter(Position = 1)][string]$Name
    )

    if ($Action -eq 'list') {
        $rows = @(Get-DlCredentialName)
        $items = @($rows | ForEach-Object { [pscustomobject]@{ name = $_.Name; userName = $_.UserName; label = "$($_.Name) ($($_.UserName))" } })
        return (New-DlResult -Tool 'credential' -Status listed -Title 'Credentials' -Message "$($items.Count) stored credential(s)" -Data @{ items = $items })
    }
    if (-not $Name) {
        throw (New-DlUsageError -Message "Missing the credential name: dl credential $Action <name>.")
    }
    Assert-DlCredentialName -Name $Name
    if ($Action -eq 'remove') {
        if (-not (Remove-DlCredential -Name $Name)) {
            return (New-DlResult -Tool 'credential' -Status notFound -Title $Name -Message "No credential named '$Name'.")
        }
        return (New-DlResult -Tool 'credential' -Status saved -Title $Name -Message "Removed the credential '$Name'.")
    }
    $user = Read-Host -Prompt "User name for $Name"
    $secret = Read-Host -Prompt "Secret for $Name" -AsSecureString
    if (-not $user -or $secret.Length -eq 0) {
        throw (New-DlUsageError -Message 'The user name and the secret cannot be empty.')
    }
    $path = Set-DlCredential -Name $Name -UserName $user -Secret $secret
    return (New-DlResult -Tool 'credential' -Status saved -Title $Name -Message "Stored the credential '$Name' for $user." -Data @{ paths = @($path) })
}

Register-DlCommand -Name 'credential' -Function 'Invoke-DlCredential' -Summary 'Store, list or remove a login or API key (dl credential set <name>)'
