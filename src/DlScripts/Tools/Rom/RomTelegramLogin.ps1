# dl telegram: log the Telegram user account in or out and show its status. The account is what the rom tool
# uses to talk to the NSWTL bots. Never interactive: login is two steps an agent can drive.
#
#   dl telegram login --phone +27821234567     sends the code
#   dl telegram login --code 12345             signs in (add --password for 2FA)
#   dl telegram status                         who is logged in
#   dl telegram logout                         forget the session

function Initialize-RomTelegram {
    # Seeds the client's api_id and api_hash from the 'telegram' credential (user name = api id, secret = api hash).
    [CmdletBinding()]
    param()

    $credential = $null
    try {
        $credential = Get-DlCredential -Name 'telegram'
    } catch {
        throw 'Telegram is not set up. Create an app at https://my.telegram.org, then store its values with: dl credential set telegram (user name = API id, password = API hash).'
    }
    Set-TgCredentials -ApiId $credential.UserName -ApiHash (ConvertFrom-DlSecret -Secret $credential.Secret)
}

function Format-RomTelegramUser {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$User)

    $name = (@($User.firstName, $User.lastName) | Where-Object { $_ }) -join ' '
    $handle = if ($User.username) { " (@$($User.username))" } else { '' }
    return "$name$handle, id $($User.id)"
}

function Get-RomTelegramLoginResult {
    # The result of the code and password step: saved when logged in, a usage error naming --password when 2FA needs it.
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Outcome)

    if ($Outcome.PasswordNeeded -and -not $Outcome.LoggedIn) {
        throw (New-DlUsageError -Message 'This account has two-step verification: finish with dl telegram login --code <code> --password <password>.')
    }
    $user = $Outcome.User
    $data = @{ loggedIn = $true }
    $text = 'Logged in.'
    if ($user) {
        $data.id = [string]$user.id
        $data.username = [string]$user.username
        $data.firstName = [string]$user.first_name
        $data.lastName = [string]$user.last_name
        $text = 'Logged in as ' + (Format-RomTelegramUser -User @{ firstName = $user.first_name; lastName = $user.last_name; username = $user.username; id = $user.id })
    }
    return (New-DlResult -Tool 'telegram' -Status saved -Title 'Telegram login' -Message $text -Data $data)
}

function Invoke-RomTelegramLogin {
    [CmdletBinding()]
    param([string]$Phone, [string]$Code, [string]$Password)

    if ($Phone) {
        $sent = Send-TgLoginCode -Phone $Phone
        if ($sent.LoggedIn) { return (Invoke-RomTelegramStatus) }
        return (New-DlResult -Tool 'telegram' -Status saved -Title 'Telegram login' `
                -Message "Code sent to +$($sent.Phone) via $($sent.DeliveryType). Finish with: dl telegram login --code <code>" `
                -Data @{ phone = $sent.Phone; delivery = $sent.DeliveryType; codeLength = $sent.CodeLength; loggedIn = $false })
    }
    if ($Code -or $Password) {
        return (Get-RomTelegramLoginResult -Outcome (Complete-TgLogin -Code $Code -Password $Password))
    }
    if ((Get-TgSession).userId) { return (Invoke-RomTelegramStatus) }
    throw (New-DlUsageError -Message 'Give --phone +<number> to get a code, then --code <code> (and --password for two-step verification).')
}

function Invoke-RomTelegramStatus {
    [CmdletBinding()]
    param()

    $status = Get-TgStatus
    if ($status.loggedIn) {
        $text = 'Logged in as ' + (Format-RomTelegramUser -User $status) + ", phone +$($status.phone)"
        return (New-DlResult -Tool 'telegram' -Status listed -Title 'Telegram' -Message $text -Data @{
                loggedIn = $true; id = $status.id; username = $status.username; firstName = $status.firstName; lastName = $status.lastName; phone = $status.phone })
    }
    return (New-DlResult -Tool 'telegram' -Status notFound -Title 'Telegram' -Message "Not logged in ($($status.reason))." -Data @{ loggedIn = $false; reason = $status.reason })
}

function Invoke-DlTelegram {
    <#
    .SYNOPSIS
    Logs the Telegram account the rom tool uses in or out, or shows who is logged in.
    .DESCRIPTION
    login --phone sends a code; login --code finishes it (add --password for two-step verification);
    status shows the account (exit 2 when none); logout forgets the session. The API id and hash come from
    the 'telegram' credential: dl credential set telegram (user name = API id, password = API hash).
    .PARAMETER Action
    login, status or logout.
    .PARAMETER Phone
    The phone number in international format, to send the login code to.
    .PARAMETER Code
    The login code Telegram sent.
    .PARAMETER Password
    The two-step verification password, when the account has one.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][ValidateSet('login', 'status', 'logout')][string]$Action,
        [string]$Phone,
        [string]$Code,
        [string]$Password
    )

    # Without a session "not logged in" needs no configuration, so status does not demand the credential.
    try {
        Initialize-RomTelegram
    } catch {
        if ($Action -ne 'status' -or (Get-TgSession).userId) { throw }
    }
    switch ($Action) {
        'login' { return (Invoke-RomTelegramLogin -Phone $Phone -Code $Code -Password $Password) }
        'status' { return (Invoke-RomTelegramStatus) }
        default {
            $outcome = Invoke-TgLogout
            $text = if ($outcome.RemoteLogout) { 'Logged out and session deleted.' } else { 'Local session deleted.' }
            return (New-DlResult -Tool 'telegram' -Status saved -Title 'Telegram logout' -Message $text -Data @{ loggedIn = $false; remoteLogout = $outcome.RemoteLogout })
        }
    }
}

Register-DlCommand -Name 'telegram' -Function 'Invoke-DlTelegram' -Summary 'Log the Telegram account used by dl rom in or out'
