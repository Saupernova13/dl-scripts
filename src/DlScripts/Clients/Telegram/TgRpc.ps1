# Telegram MTProto - the encrypted RPC loop: send, read service messages, retry.
# shortcut: parsed server objects omit absent optional fields, so every function here runs with strict mode off, as the code was proven; make the reads strict-safe when this file is next reworked.
#
# Depends on TgNative, TgSchema, TgCodec, TgCrypto, TgTransport.

# --- encrypted messages ---------------------------------------------------------------------------------------

# Encrypt and send one message. Content-related messages (RPC calls) take an odd seq_no and
# advance the counter; service messages (acks) take an even one. Returns the msg_id.
function Send-TgEncrypted {
    param($Conn, [byte[]]$Body, [bool]$Content = $true)
    Set-StrictMode -Off
    $msgId = New-TgMsgId $Conn
    $seqNo = $Conn.Seq * 2
    if ($Content) { $seqNo += 1; $Conn.Seq++ }

    $head = Join-TgBytes ([BitConverter]::GetBytes([long]$Conn.Salt)) ([BitConverter]::GetBytes([long]$Conn.SessionId)) `
                         ([BitConverter]::GetBytes([long]$msgId)) ([BitConverter]::GetBytes([int]$seqNo)) `
                         ([BitConverter]::GetBytes([int]$Body.Length))
    $padLen = 12 + ((16 - ((32 + $Body.Length + 12) % 16)) % 16)
    $plain = Join-TgBytes $head $Body (New-TgRandomBytes $padLen)

    $msgKey = Get-TgMsgKey $Conn.AuthKey $plain 0
    $ki = Get-TgAesKeyIv $Conn.AuthKey $msgKey 0
    $enc = Protect-TgIge $plain $ki.Key $ki.Iv
    Send-TgPacket $Conn (Join-TgBytes $Conn.AuthKeyId $msgKey $enc)
    return $msgId
}

# Read one packet, verify and decrypt it. Returns @{ MsgId; SeqNo; Body } or $null for a message
# from some other session (stale, safe to skip).
function Receive-TgEncrypted {
    param($Conn)
    Set-StrictMode -Off
    $pkt = Receive-TgPacket $Conn
    if ($pkt.Length -lt 24 + 32 -or (($pkt.Length - 24) % 16) -ne 0) {
        throw (New-TgException 'Telegram sent a malformed encrypted packet.')
    }
    if (-not (Compare-TgBytes (Get-TgSlice $pkt 0 8) $Conn.AuthKeyId)) {
        throw (New-TgException 'Telegram answered with an unknown auth key.' @{ tgTransport = 'authkey' })
    }
    $msgKey = Get-TgSlice $pkt 8 16
    $ki = Get-TgAesKeyIv $Conn.AuthKey $msgKey 8
    $plain = Unprotect-TgIge (Get-TgSlice $pkt 24 ($pkt.Length - 24)) $ki.Key $ki.Iv
    if (-not (Compare-TgBytes (Get-TgMsgKey $Conn.AuthKey $plain 8) $msgKey)) {
        throw (New-TgException 'Telegram message failed its msg_key check.')
    }
    $sessionId = [BitConverter]::ToInt64($plain, 8)
    $msgId = [BitConverter]::ToInt64($plain, 16)
    $seqNo = [BitConverter]::ToInt32($plain, 24)
    $len   = [BitConverter]::ToInt32($plain, 28)
    if ($len -lt 0 -or 32 + $len -gt $plain.Length) { throw (New-TgException 'Telegram message has a bad length.') }
    if ($sessionId -ne $Conn.SessionId) { return $null }
    return @{ MsgId = $msgId; SeqNo = $seqNo; Body = (Get-TgSlice $plain 32 $len) }
}

# Tell the server we have these (content-related) messages, so it stops retransmitting them.
function Send-TgAcks {
    param($Conn, $MsgIds)
    Set-StrictMode -Off
    $ids = @($MsgIds)
    if ($ids.Count -eq 0) { return }
    $body = ConvertTo-TlBytes ([ordered]@{ _ = 'msgs_ack'; msg_ids = [long[]]$ids })
    try { [void](Send-TgEncrypted $Conn $body $false) } catch { Write-Verbose "ack failed: $($_.Exception.Message)" }
}

# --- reading the reply --------------------------------------------------------------------------------------------

# Interpret one server message (recursing into containers and gzip) and record in $State what
# it means for the call in flight:
#   State.Outcome = $null            keep reading
#                 = @{Kind='result'; Value}   the answer
#                 = @{Kind='error'; Code; Message}   rpc_error
#                 = @{Kind='resend'}   salt/time/seq fixed - send the request again
function Read-TgServerMessage {
    param($Conn, $State, [long]$MsgId, [int]$SeqNo, [byte[]]$Body)
    Set-StrictMode -Off
    Initialize-TgNative
    if ($Body.Length -lt 4) { return }
    if ($SeqNo -band 1) { [void]$State.Acks.Add($MsgId) }
    $id = [BitConverter]::ToInt32($Body, 0)
    $ids = $script:TG_ID

    if ($id -eq $ids.MsgContainer) {
        $r = New-Object DlTg.TlReader (,$Body)
        [void]$r.ReadInt()
        $count = $r.ReadInt()
        for ($i = 0; $i -lt $count; $i++) {
            $innerId  = $r.ReadLong()
            $innerSeq = $r.ReadInt()
            $innerLen = $r.ReadInt()
            Read-TgServerMessage $Conn $State $innerId $innerSeq ($r.ReadRaw($innerLen))
        }
    }
    elseif ($id -eq $ids.GzipPacked) {
        $r = New-Object DlTg.TlReader (,$Body)
        [void]$r.ReadInt()
        Read-TgServerMessage $Conn $State $MsgId ($SeqNo -band -2) (ConvertFrom-TlGzip $r.ReadBytes())  # acked above
    }
    elseif ($id -eq $ids.RpcResult) {
        $reqId = [BitConverter]::ToInt64($Body, 4)
        if ($reqId -ne $State.ReqMsgId) { return }       # an answer to something we stopped waiting for
        $result = Get-TgSlice $Body 12 ($Body.Length - 12)
        if ($result.Length -ge 4 -and [BitConverter]::ToInt32($result, 0) -eq $ids.GzipPacked) {
            $r = New-Object DlTg.TlReader (,$result)
            [void]$r.ReadInt()
            $result = ConvertFrom-TlGzip $r.ReadBytes()
        }
        if ($result.Length -ge 4 -and [BitConverter]::ToInt32($result, 0) -eq $ids.RpcError) {
            $r = New-Object DlTg.TlReader (,$result)
            [void]$r.ReadInt()
            $code = $r.ReadInt()
            $State.Outcome = @{ Kind = 'error'; Code = $code; Message = $r.ReadString() }
        } else {
            $State.Outcome = @{ Kind = 'result'; Value = (ConvertFrom-TlBytes $result -Type $State.ResultType -AllowTrailing) }
        }
    }
    elseif ($id -eq $ids.NewSessionCreated) {
        $Conn.Salt = [BitConverter]::ToInt64($Body, 20)
    }
    elseif ($id -eq $ids.BadServerSalt) {
        $badId = [BitConverter]::ToInt64($Body, 4)
        $Conn.Salt = [BitConverter]::ToInt64($Body, 20)
        if ($badId -eq $State.ReqMsgId) { $State.Outcome = @{ Kind = 'resend'; Why = 'bad_server_salt' } }
    }
    elseif ($id -eq $ids.BadMsgNotify) {
        $badId = [BitConverter]::ToInt64($Body, 4)
        $code  = [BitConverter]::ToInt32($Body, 16)
        if ($badId -ne $State.ReqMsgId) { return }
        switch ($code) {
            { $_ -in 16, 17 } {
                # msg_id too low/high: our clock is off. The server's own msg_id tells the time.
                $Conn.TimeOffset = [int](($MsgId -shr 32) - (Get-TgUnixTime))
                $State.Outcome = @{ Kind = 'resend'; Why = "bad_msg_notification $code" }
            }
            32 { $Conn.Seq += 64; $State.Outcome = @{ Kind = 'resend'; Why = 'seq_no too low' } }
            33 { $Conn.Seq = [math]::Max(0, $Conn.Seq - 16); $State.Outcome = @{ Kind = 'resend'; Why = 'seq_no too high' } }
            48 { $State.Outcome = @{ Kind = 'resend'; Why = 'bad salt' } }
            default {
                $State.Outcome = @{ Kind = 'error'; Code = 0; Message = "MTPROTO_BAD_MSG_$code" }
            }
        }
    }
    # msgs_ack, pong, msg_detailed_info, updates...: nothing to do for a synchronous caller.
}

# Wait for the answer to $ReqMsgId. Returns the Outcome hashtable.
function Wait-TgOutcome {
    param($Conn, [long]$ReqMsgId, [string]$ResultType, [int]$DeadlineSec = 90)
    Set-StrictMode -Off
    $state = @{ ReqMsgId = $ReqMsgId; ResultType = $ResultType; Outcome = $null; Acks = (New-Object System.Collections.ArrayList) }
    $deadline = [DateTime]::UtcNow.AddSeconds($DeadlineSec)
    while ($null -eq $state.Outcome) {
        if ([DateTime]::UtcNow -gt $deadline) { throw (New-TgException "Telegram did not answer within $DeadlineSec s." @{ tgTransport = 'timeout' }) }
        $m = Receive-TgEncrypted $Conn
        if ($null -eq $m) { continue }
        Read-TgServerMessage $Conn $state $m.MsgId $m.SeqNo $m.Body
    }
    Send-TgAcks $Conn $state.Acks
    return $state.Outcome
}

# --- RPC -------------------------------------------------------------------------------------------------------------

# Call one API method on a connection that already has an auth key. The first call on a
# connection is wrapped in invokeWithLayer(initConnection(...)). Throws on rpc_error with
# .Exception.Data['tgCode'] (int) and ['tgError'] (e.g. 'PHONE_MIGRATE_4').
function Invoke-TgRpc {
    param(
        [Parameter(Mandatory)]$Conn,
        [Parameter(Mandatory)]$Query,
        [string]$ResultType = '',
        [int]$DeadlineSec = 90,
        [int]$MaxResends = 6
    )
    Set-StrictMode -Off
    if (-not $Conn.AuthKey) { throw (New-TgException 'Connection has no auth key.') }
    if (-not $ResultType) {
        $c = Get-TlConstructor $Query._
        if (-not $c) { throw (New-TgException "Unknown API method '$($Query._)'.") }
        $ResultType = $c.Result
    }

    for ($attempt = 0; $attempt -le $MaxResends; $attempt++) {
        $payload = $Query
        $wrapped = -not $Conn.Inited
        if ($wrapped) { $payload = New-TgInitWrapper $Query }
        $reqId = Send-TgEncrypted $Conn (ConvertTo-TlBytes $payload) $true
        $out = Wait-TgOutcome $Conn $reqId $ResultType $DeadlineSec
        switch ($out.Kind) {
            'result' {
                if ($wrapped) { $Conn.Inited = $true }
                return ,$out.Value
            }
            'resend' { Write-Verbose "resend: $($out.Why)"; continue }
            'error' {
                if ($wrapped -and $out.Code -ne 0 -and $out.Message -notmatch 'CONNECTION_') { $Conn.Inited = $true }
                throw (New-TgException ("Telegram error {0}: {1}" -f $out.Code, $out.Message) @{ tgCode = $out.Code; tgError = $out.Message })
            }
        }
    }
    throw (New-TgException 'Telegram kept asking for a resend; giving up.')
}

# invokeWithLayer(layer, initConnection(api_id, device info, query)). api_id comes from
# $script:TG_API_ID, set by Set-TgCredentials.
function New-TgInitWrapper {
    param($Query)
    Set-StrictMode -Off
    if (-not $script:TG_API_ID) { throw (New-TgException 'Telegram api_id is not configured.') }
    $os = if (Test-DlWindows) { 'Windows' } else { 'Linux' }
    return [ordered]@{
        _ = 'invokeWithLayer'
        layer = (Initialize-TgSchema).Layer
        query = [ordered]@{
            _ = 'initConnection'
            api_id = [int]$script:TG_API_ID
            device_model = 'dlScripts'
            system_version = $os
            app_version = '1.0'
            system_lang_code = 'en'
            lang_pack = ''
            lang_code = 'en'
            query = $Query
        }
    }
}
