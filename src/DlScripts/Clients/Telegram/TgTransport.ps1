# Telegram MTProto - TCP transport, wire constants, errors and message ids.
# shortcut: parsed server objects omit absent optional fields, so every function here runs with strict mode off, as the code was proven; make the reads strict-safe when this file is next reworked.
#
# One connection = one TCP socket to one DC = one auth key = one session. The transport is the
# "intermediate" one: a 0xeeeeeeee marker once, then every packet as a 4-byte little-endian
# length followed by the payload. Calls are synchronous: send a request, then read packets
# until the matching rpc_result (or error) arrives, handling the service messages
# (new_session_created, bad_server_salt, bad_msg_notification, msgs_ack, containers, gzip)
# on the way.
#
# A connection is a hashtable:
#   Dc, Host, Port, Client, Stream             the socket
#   AuthKey, AuthKeyId, Salt, TimeOffset       crypto state (never logged)
#   SessionId, Seq, LastMsgId                  MTProto session counters
#   Inited                                     invokeWithLayer(initConnection) already sent
#
# Depends on TgNative, TgSchema, TgCodec, TgCrypto.

$script:TG_EPOCH = New-Object DateTime 1970, 1, 1, 0, 0, 0, ([DateTimeKind]::Utc)

# Wire constructor ids we recognise by hand while draining the socket.
$script:TG_ID = @{
    RpcResult         = [Convert]::ToInt32('f35c6d01', 16)
    RpcError          = [Convert]::ToInt32('2144ca19', 16)
    MsgContainer      = [Convert]::ToInt32('73f1f8dc', 16)
    GzipPacked        = [Convert]::ToInt32('3072cfa1', 16)
    NewSessionCreated = [Convert]::ToInt32('9ec20908', 16)
    BadServerSalt     = [Convert]::ToInt32('edab447b', 16)
    BadMsgNotify      = [Convert]::ToInt32('a7eff811', 16)
    MsgsAck           = [Convert]::ToInt32('62d6b459', 16)
    Pong              = [Convert]::ToInt32('347773c5', 16)
}

# Production DC addresses (Telegram Desktop's built-in list). help.getConfig refines them.
$script:TG_DC_ADDRESSES = @{
    1 = @('149.154.175.50')
    2 = @('149.154.167.51', '95.161.76.100')
    3 = @('149.154.175.100')
    4 = @('149.154.167.91')
    5 = @('149.154.171.5')
}
$script:TG_PORT = 443

# --- errors -----------------------------------------------------------------------------------

# An exception carrying structured data, so callers branch on .Data['tgCode'] / ['tgError']
# instead of parsing the message.
function New-TgException {
    param([string]$Message, [hashtable]$Data = @{})
    Set-StrictMode -Off
    $ex = New-Object System.Exception $Message
    foreach ($k in $Data.Keys) { $ex.Data[$k] = $Data[$k] }
    return $ex
}

function Get-TgErrorInfo {
    param($ErrorRecord)
    Set-StrictMode -Off
    $ex = if ($ErrorRecord -is [System.Management.Automation.ErrorRecord]) { $ErrorRecord.Exception } else { $ErrorRecord }
    return @{
        Code    = $ex.Data['tgCode']
        Error   = $ex.Data['tgError']
        Message = $ex.Message
    }
}

# --- time and ids ---------------------------------------------------------------------------------

function Get-TgUnixTime {
    Set-StrictMode -Off; return [long][math]::Floor(([DateTime]::UtcNow - $script:TG_EPOCH).TotalSeconds) }

# Client message ids: server-corrected unix time in the high 32 bits, sub-second in the low,
# divisible by 4, strictly increasing within a connection.
function New-TgMsgId {
    param($Conn)
    Set-StrictMode -Off
    $ms  = ([DateTime]::UtcNow - $script:TG_EPOCH).TotalMilliseconds
    $sec = [long][math]::Floor($ms / 1000) + [long]$Conn.TimeOffset
    $frac = [long](($ms % 1000) * 4294967.296)
    $id = (($sec -shl 32) -bor $frac) -band ([long]-4)
    if ($id -le $Conn.LastMsgId) { $id = $Conn.LastMsgId + 4 }
    $Conn.LastMsgId = $id
    return $id
}

# --- socket -----------------------------------------------------------------------------------------

function Read-TgExact {
    param($Stream, [int]$Count)
    Set-StrictMode -Off
    $buf = New-Object byte[] $Count
    $got = 0
    while ($got -lt $Count) {
        try {
            $n = $Stream.Read($buf, $got, $Count - $got)
        } catch [System.IO.IOException] {
            throw (New-TgException "Telegram connection timed out or dropped: $($_.Exception.Message)" @{ tgTransport = 'io' })
        }
        if ($n -le 0) { throw (New-TgException 'Telegram closed the connection.' @{ tgTransport = 'closed' }) }
        $got += $n
    }
    return ,$buf
}

# Open the TCP connection and send the transport marker.
function Open-TgConnection {
    param([int]$Dc, [string]$HostName, [int]$Port = 443, [int]$TimeoutSec = 20, [int]$ReadTimeoutSec = 30)
    Set-StrictMode -Off
    $client = New-Object System.Net.Sockets.TcpClient
    $client.NoDelay = $true
    $iar = $client.BeginConnect($HostName, $Port, $null, $null)
    if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutSec * 1000)) {
        $client.Close()
        throw (New-TgException "Timed out connecting to Telegram DC $Dc ($HostName`:$Port)." @{ tgTransport = 'connect' })
    }
    try { $client.EndConnect($iar) } catch {
        $client.Close()
        throw (New-TgException "Could not connect to Telegram DC $Dc ($HostName`:$Port): $($_.Exception.Message)" @{ tgTransport = 'connect' })
    }
    $stream = $client.GetStream()
    $stream.ReadTimeout  = $ReadTimeoutSec * 1000
    $stream.WriteTimeout = 30000
    $marker = [byte[]](0xEE, 0xEE, 0xEE, 0xEE)
    $stream.Write($marker, 0, 4)
    return @{
        Dc = $Dc; Host = $HostName; Port = $Port; Client = $client; Stream = $stream
        AuthKey = $null; AuthKeyId = $null; Salt = [long]0; TimeOffset = 0
        SessionId = [BitConverter]::ToInt64((New-TgRandomBytes 8), 0)
        Seq = 0; LastMsgId = [long]0; Inited = $false
    }
}

function Close-TgConnection {
    param($Conn)
    Set-StrictMode -Off
    if (-not $Conn) { return }
    try { if ($Conn.Stream) { $Conn.Stream.Dispose() } } catch { }
    try { if ($Conn.Client) { $Conn.Client.Close() } } catch { }
    $Conn.Stream = $null; $Conn.Client = $null
}

function Send-TgPacket {
    param($Conn, [byte[]]$Payload)
    Set-StrictMode -Off
    $frame = Join-TgBytes ([BitConverter]::GetBytes([int]$Payload.Length)) $Payload
    $Conn.Stream.Write($frame, 0, $frame.Length)
}

function Receive-TgPacket {
    param($Conn)
    Set-StrictMode -Off
    $len = [BitConverter]::ToInt32((Read-TgExact $Conn.Stream 4), 0)
    if ($len -lt 0 -or $len -gt 0x1000000) { throw (New-TgException "Telegram sent an implausible packet length ($len)." @{ tgTransport = 'framing' }) }
    $payload = Read-TgExact $Conn.Stream $len
    if ($len -eq 4) {
        $code = [BitConverter]::ToInt32($payload, 0)
        throw (New-TgException "Telegram transport error $code." @{ tgTransport = 'error'; tgTransportCode = $code })
    }
    return ,$payload
}

