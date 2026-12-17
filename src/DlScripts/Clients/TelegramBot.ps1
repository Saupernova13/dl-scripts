# The conversation with a Telegram library bot: send a query, page through its results, ask for
# one entry, receive its .torrent. What the bot says is read by a "bot family" record (see
# Get-NswtlBotFamily in NswtlBot.ps1); the MTProto client is Clients/Telegram/.
#
# Bots answer in the same chat, so every wait is "an incoming message after the one I sent that
# looks like what I expect". Broadcasts the bots push on their own (weekly top lists, donation
# appeals) and anything else that does not match are ignored, never mistaken for a reply.
#
# Which result to take, and what to do with the .torrent, is the tool's.

$script:TGBOT_LAST_SEND = [datetime]::MinValue
$script:TGBOT_MIN_GAP_SEC = 3.0

function Set-TgBotSendGap {
    <#
    .SYNOPSIS
    Sets the human pace: never two sends (or button presses) closer than this many seconds.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][double]$Seconds)

    $script:TGBOT_MIN_GAP_SEC = $Seconds
}

function Wait-TgSendGap {
    [CmdletBinding()]
    param()

    $elapsed = ([datetime]::UtcNow - $script:TGBOT_LAST_SEND).TotalSeconds
    if ($elapsed -lt $script:TGBOT_MIN_GAP_SEC) { Wait-DlDelay -Seconds ($script:TGBOT_MIN_GAP_SEC - $elapsed) }
    $script:TGBOT_LAST_SEND = [datetime]::UtcNow
}

function Get-TgLatestMessageId {
    # Id of the newest message in the chat, 0 for an empty one.
    [CmdletBinding()]
    param($Peer)

    $last = @(Get-TgHistory -Peer $Peer -Limit 1) | Select-Object -Last 1
    if ($last) { return [int]$last.id }
    return 0
}

function Get-TgMessageById {
    # One message by id (recent history only), or $null.
    [CmdletBinding()]
    param($Peer, [int]$Id)

    foreach ($m in @(Get-TgHistory -Peer $Peer -Limit 30 -MinId ($Id - 1))) {
        if ([int]$m.id -eq $Id) { return $m }
    }
    return $null
}

function Send-TgBotText {
    # Send text and return the id replies must exceed. Send-TgMessage can fail to learn the id of
    # its own message; the chat's newest id from just before the send is a safe floor then.
    [CmdletBinding()]
    param($Peer, [string]$Text)

    $baseline = Get-TgLatestMessageId $Peer
    Wait-TgSendGap
    $sent = Send-TgMessage -Peer $Peer -Text $Text
    if ($sent.Id -gt 0) { return [int]$sent.Id }
    return $baseline
}

function Invoke-TgBotCallback {
    # Press an inline button. These bots EDIT the message and never answer the callback, so the
    # BOT_RESPONSE_TIMEOUT Telegram reports after a few seconds is the normal outcome.
    [CmdletBinding()]
    param($Peer, [int]$MessageId, [byte[]]$Data)

    Wait-TgSendGap
    try {
        [void](Invoke-TgApi ([ordered]@{ _ = 'messages.getBotCallbackAnswer'; peer = $Peer; msg_id = $MessageId; data = $Data }))
    } catch {
        if ([string]$_.Exception.Data['tgError'] -ne 'BOT_RESPONSE_TIMEOUT') { throw }
    }
}

function Find-TgRomResults {
    <#
    .SYNOPSIS
    Searches one bot: returns Kind (results/notfound/password/gate/ratelimit), Total (announced, all pages), Results (gathered), Pages and Text; throws when the bot says nothing recognisable within the timeout.
    .PARAMETER Peer
    The bot's resolved peer (Resolve-TgPeer).
    .PARAMETER Query
    The words to send.
    .PARAMETER Family
    The bot family record (Get-NswtlBotFamily).
    .PARAMETER Platform
    Stamped on every result.
    .PARAMETER Password
    What to answer when the bot asks for its access password; the query is then sent again. Kind is 'password' when the bot asks and this is empty or wrong.
    .PARAMETER EnoughResults
    Called with the results gathered so far; returning true stops paging (an exact hit cannot be improved on by later pages). Without it every page up to -MaxPages is read.
    .PARAMETER AllPages
    Read every page up to -MaxPages even when -EnoughResults would stop.
    #>
    [CmdletBinding()]
    param(
        $Peer, [string]$Query, $Family, [string]$Platform = '',
        [int]$TimeoutSec = 30, [int]$MaxPages = 4, [switch]$AllPages, [scriptblock]$EnoughResults, [string]$Password = ''
    )

    $tgReader = $Family.Read
    $tgPlatform = $Platform

    $understood = { param($m) ((& $tgReader $m.text $tgPlatform).Kind -ne 'other') }

    $after = Send-TgBotText -Peer $Peer -Text $Query
    $msg = Wait-TgReply -Peer $Peer -AfterId $after -TimeoutSec $TimeoutSec -Predicate $understood
    if ($Password -and $msg -and (& $tgReader $msg.text $Platform).Kind -eq $script:NSWTL_KIND_PASSWORD) {
        Write-DlLog -Level INFO -Message 'The bot asked for its password; sending the configured one.'
        $after = Send-TgBotText -Peer $Peer -Text $Password
        $msg = Wait-TgReply -Peer $Peer -AfterId $after -TimeoutSec $TimeoutSec
        # Still asking means the password was wrong: stop there, the bot would read the query as another guess.
        if (-not $msg -or (& $tgReader $msg.text $Platform).Kind -ne $script:NSWTL_KIND_PASSWORD) {
            $after = Send-TgBotText -Peer $Peer -Text $Query
            $msg = Wait-TgReply -Peer $Peer -AfterId $after -TimeoutSec $TimeoutSec -Predicate $understood
        }
    }
    if (-not $msg) {
        # A reply the reader does not know (e.g. "Minimum request length - 3 characters.") is not silence: quote it.
        $said = @(Get-TgHistory -Peer $Peer -Limit 5 -MinId $after) | Where-Object { -not $_.out -and $_.id -gt $after } | Select-Object -First 1
        if ($said) { throw "The bot answered without results: $((([string]$said.text) -split "`n" | Where-Object { $_.Trim() } | Select-Object -First 2) -join ' ')" }
        throw "The bot did not reply within ${TimeoutSec}s."
    }

    $reply = & $tgReader $msg.text $Platform
    $out = [PSCustomObject]@{ Kind = $reply.Kind; Total = $reply.Total; Results = @(); Pages = 0; Text = $reply.Text; MessageId = $msg.id }
    if ($reply.Kind -ne $script:NSWTL_KIND_RESULTS) { return $out }

    $gathered = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    $addPage = {
        param($page)
        foreach ($r in @($page)) { if (-not $seen.ContainsKey($r.DownloadCmd)) { $seen[$r.DownloadCmd] = $true; $gathered.Add($r) } }
    }
    & $addPage $reply.Results
    $out.Pages = 1

    $current = $msg
    $pageNo = 1
    while ($out.Pages -lt $MaxPages -and $reply.Total -gt $gathered.Count) {
        if (-not $AllPages -and $EnoughResults -and (& $EnoughResults $gathered.ToArray())) { break }
        $next = @(& $Family.PageButtons $current) | Where-Object { $_.Page -eq ($pageNo + 1) } | Select-Object -First 1
        if (-not $next) { break }

        Invoke-TgBotCallback -Peer $Peer -MessageId $current.id -Data $next.Data
        # The edit lands a moment after the callback; wait for the text to change.
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSec)
        $edited = $null
        while ([DateTime]::UtcNow -lt $deadline) {
            $fresh = Get-TgMessageById -Peer $Peer -Id $current.id
            if ($fresh -and $fresh.text -ne $current.text) { $edited = $fresh; break }
            Wait-DlDelay -Seconds 1
        }
        if (-not $edited) { Write-DlLog -Level WARN -Message "The bot did not turn to page $($pageNo + 1); using what is loaded."; break }
        $current = $edited
        $pageNo++
        $out.Pages++
        & $addPage (& $tgReader $current.text $Platform).Results
    }
    $out.Results = $gathered.ToArray()
    return $out
}

function ConvertTo-SafeTorrentName {
    # A filename Windows and Linux both accept, whatever the bot called the document.
    [CmdletBinding()]
    param([string]$Name)

    $n = ([string]$Name) -replace '[<>:"/\\|?*\x00-\x1f]', '_'
    $n = $n.Trim().TrimEnd('.')
    if (-not $n) { $n = 'download' }
    if ($n.Length -gt 150) { $n = $n.Substring(0, 150) }
    if ($n -notlike '*.torrent') { $n += '.torrent' }
    return $n
}

function Get-TgRomTorrent {
    <#
    .SYNOPSIS
    Asks the bot for one entry's torrent and saves it; returns Path, FileName and MessageId, and throws with the bot's own words when it gates or rate-limits the download.
    .PARAMETER Peer
    The bot's resolved peer.
    .PARAMETER Result
    An entry from Find-TgRomResults.
    .PARAMETER Family
    The bot family record.
    .PARAMETER OutDir
    Folder for the .torrent; created when missing.
    #>
    [CmdletBinding()]
    param($Peer, $Result, $Family, [string]$OutDir, [int]$TimeoutSec = 30)

    $tgReader = $Family.Read
    $tgIsTorrent = $Family.IsTorrent
    $kGate = $script:NSWTL_KIND_GATE
    $kLimit = $script:NSWTL_KIND_RATELIMIT

    $after = Send-TgBotText -Peer $Peer -Text (& $Family.DownloadText $Result)
    $msg = Wait-TgReply -Peer $Peer -AfterId $after -TimeoutSec $TimeoutSec -Predicate {
        param($m)
        if (& $tgIsTorrent $m) { return $true }
        $k = (& $tgReader $m.text '').Kind
        return ($k -eq $kGate -or $k -eq $kLimit)
    }
    if (-not $msg) { throw "The bot sent no .torrent within ${TimeoutSec}s." }
    if (-not (& $tgIsTorrent $msg)) { throw "The bot refused the download: $(($msg.text -split "`n" | Where-Object { $_.Trim() } | Select-Object -First 2) -join ' ')" }

    [void](Initialize-DlDirectory -Path $OutDir)
    $name = ConvertTo-SafeTorrentName $msg.document.file_name
    $path = Join-Path $OutDir $name
    try {
        [void](Save-TgDocument -Document $msg.document -Path $path)
    } catch {
        # A file reference goes stale; the client does not renew it, so fetch the message again
        # (which carries a fresh one) and retry once.
        if ([string]$_.Exception.Data['tgError'] -notmatch 'FILE_REFERENCE') { throw }
        $fresh = Get-TgMessageById -Peer $Peer -Id $msg.id
        if (-not $fresh -or -not $fresh.document) { throw }
        [void](Save-TgDocument -Document $fresh.document -Path $path)
    }
    return @{ Path = $path; FileName = $name; MessageId = [int]$msg.id }
}
