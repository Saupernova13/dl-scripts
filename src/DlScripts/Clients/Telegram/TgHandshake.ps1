# Telegram MTProto - the auth key handshake: unencrypted messages and the DH key exchange.
# shortcut: parsed server objects omit absent optional fields, so every function here runs with strict mode off, as the code was proven; make the reads strict-safe when this file is next reworked.
#
# Depends on TgNative, TgSchema, TgCodec, TgCrypto, TgTransport.

# --- unencrypted messages (key creation only) -----------------------------------------------------------

function Invoke-TgPlain {
    param($Conn, $Query)
    Set-StrictMode -Off
    $body = ConvertTo-TlBytes $Query
    $msg = Join-TgBytes (New-Object byte[] 8) ([BitConverter]::GetBytes((New-TgMsgId $Conn))) `
                        ([BitConverter]::GetBytes([int]$body.Length)) $body
    Send-TgPacket $Conn $msg
    $resp = Receive-TgPacket $Conn
    if ($resp.Length -lt 20) { throw (New-TgException 'Telegram sent a truncated handshake reply.') }
    $len = [BitConverter]::ToInt32($resp, 16)
    if ($len -lt 4 -or 20 + $len -gt $resp.Length) { throw (New-TgException 'Telegram sent a malformed handshake reply.') }
    return (ConvertFrom-TlBytes (Get-TgSlice $resp 20 $len))
}

# Create a fresh auth key on an open connection (req_pq_multi -> req_DH_params ->
# set_client_DH_params). Fills AuthKey / AuthKeyId / Salt / TimeOffset on $Conn.
function New-TgAuthKey {
    param($Conn, [int]$MaxAttempts = 3)
    Set-StrictMode -Off

    $lastError = $null
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try { return (Invoke-TgAuthKeyExchange $Conn) }
        catch {
            $lastError = $_
            # Only a dh_gen_retry is worth another go on the same socket; anything else is final.
            if ($_.Exception.Data['tgRetry']) { continue }
            throw
        }
    }
    throw $lastError
}

function Invoke-TgAuthKeyExchange {
    param($Conn)
    Set-StrictMode -Off
    Initialize-TgNative

    $nonce = New-TgRandomBytes 16
    $res = Invoke-TgPlain $Conn ([ordered]@{ _ = 'req_pq_multi'; nonce = $nonce })
    if ($res._ -ne 'resPQ' -or -not (Compare-TgBytes $res.nonce $nonce)) { throw (New-TgException 'Handshake: bad resPQ.') }
    $serverNonce = [byte[]]$res.server_nonce

    $key = $null
    $keys = Get-TgRsaKeys
    foreach ($fp in $res.server_public_key_fingerprints) {
        $key = $keys | Where-Object { $_.Fingerprint -eq $fp } | Select-Object -First 1
        if ($key) { break }
    }
    if (-not $key) { throw (New-TgException 'Handshake: the server offers no RSA key this client knows.') }

    $pf = Get-TgPqFactors ([byte[]]$res.pq)
    $newNonce = New-TgRandomBytes 32
    $innerBytes = ConvertTo-TlBytes ([ordered]@{
        _ = 'p_q_inner_data_dc'; pq = [byte[]]$res.pq; p = $pf.P; q = $pf.Q
        nonce = $nonce; server_nonce = $serverNonce; new_nonce = $newNonce; dc = $Conn.Dc
    })
    $dh = Invoke-TgPlain $Conn ([ordered]@{
        _ = 'req_DH_params'; nonce = $nonce; server_nonce = $serverNonce; p = $pf.P; q = $pf.Q
        public_key_fingerprint = $key.Fingerprint; encrypted_data = (Protect-TgRsaPad $innerBytes $key)
    })
    if ($dh._ -ne 'server_DH_params_ok') { throw (New-TgException "Handshake: server answered $($dh._).") }
    if (-not (Compare-TgBytes $dh.nonce $nonce) -or -not (Compare-TgBytes $dh.server_nonce $serverNonce)) {
        throw (New-TgException 'Handshake: nonce mismatch in server_DH_params.')
    }

    # tmp_aes_key = SHA1(new_nonce+server_nonce) + SHA1(server_nonce+new_nonce)[0..12]
    # tmp_aes_iv  = SHA1(server_nonce+new_nonce)[12..20] + SHA1(new_nonce+new_nonce) + new_nonce[0..4]
    $h1 = Get-TgSha1 $newNonce $serverNonce
    $h2 = Get-TgSha1 $serverNonce $newNonce
    $h3 = Get-TgSha1 $newNonce $newNonce
    $tmpKey = Join-TgBytes $h1 (Get-TgSlice $h2 0 12)
    $tmpIv  = Join-TgBytes (Get-TgSlice $h2 12 8) $h3 (Get-TgSlice $newNonce 0 4)

    $answer = Unprotect-TgIge ([byte[]]$dh.encrypted_answer) $tmpKey $tmpIv
    $answerData = Get-TgSlice $answer 20 ($answer.Length - 20)
    $reader = New-Object DlTg.TlReader (,$answerData)
    $inner = Read-TlValue $reader (Get-TlTypeInfo 'Object')
    if (-not (Compare-TgBytes (Get-TgSlice $answer 0 20) (Get-TgSha1 (Get-TgSlice $answerData 0 $reader.Position)))) {
        throw (New-TgException 'Handshake: server_DH_inner_data hash mismatch.')
    }
    if ($inner._ -ne 'server_DH_inner_data') { throw (New-TgException 'Handshake: unexpected inner data.') }
    if (-not (Compare-TgBytes $inner.nonce $nonce) -or -not (Compare-TgBytes $inner.server_nonce $serverNonce)) {
        throw (New-TgException 'Handshake: nonce mismatch in server_DH_inner_data.')
    }

    $pBytes = [byte[]]$inner.dh_prime
    $g = [int]$inner.g
    $p = ConvertTo-TgBigInt $pBytes
    if (-not (Test-TgSafePrime $pBytes)) { throw (New-TgException 'Handshake: dh_prime is not a 2048-bit safe prime.') }
    if (-not (Test-TgDhGenerator $g $p)) { throw (New-TgException 'Handshake: unusable DH generator.') }
    $gA = ConvertTo-TgBigInt ([byte[]]$inner.g_a)
    if (-not (Test-TgDhRange $gA $p)) { throw (New-TgException 'Handshake: g_a is out of range.') }

    $timeOffset = [int]([long]$inner.server_time - (Get-TgUnixTime))

    $b   = ConvertTo-TgBigInt (New-TgRandomBytes 256)
    $gB  = [System.Numerics.BigInteger]::ModPow($g, $b, $p)
    if (-not (Test-TgDhRange $gB $p)) { throw (New-TgException 'Handshake: g_b is out of range.') }
    $authKey = ConvertFrom-TgBigInt ([System.Numerics.BigInteger]::ModPow($gA, $b, $p)) 256

    $clientInner = ConvertTo-TlBytes ([ordered]@{
        _ = 'client_DH_inner_data'; nonce = $nonce; server_nonce = $serverNonce
        retry_id = [long]0; g_b = (ConvertFrom-TgBigInt $gB)
    })
    $withHash = Join-TgBytes (Get-TgSha1 $clientInner) $clientInner
    $padLen = (16 - ($withHash.Length % 16)) % 16
    if ($padLen) { $withHash = Join-TgBytes $withHash (New-TgRandomBytes $padLen) }
    $fin = Invoke-TgPlain $Conn ([ordered]@{
        _ = 'set_client_DH_params'; nonce = $nonce; server_nonce = $serverNonce
        encrypted_data = (Protect-TgIge $withHash $tmpKey $tmpIv)
    })

    $authSha = Get-TgSha1 $authKey
    if ($fin._ -eq 'dh_gen_retry') { throw (New-TgException 'Handshake: server asked to retry.' @{ tgRetry = $true }) }
    if ($fin._ -ne 'dh_gen_ok') { throw (New-TgException "Handshake: server answered $($fin._)." ) }
    $expect = Get-TgSlice (Get-TgSha1 $newNonce ([byte[]]@(1)) (Get-TgSlice $authSha 0 8)) 4 16
    if (-not (Compare-TgBytes $expect ([byte[]]$fin.new_nonce_hash1))) { throw (New-TgException 'Handshake: new_nonce_hash1 mismatch.') }

    $Conn.AuthKey    = $authKey
    $Conn.AuthKeyId  = Get-TgSlice $authSha 12 8
    $Conn.TimeOffset = $timeOffset
    $Conn.Salt       = [BitConverter]::ToInt64((Invoke-TgXor (Get-TgSlice $newNonce 0 8) (Get-TgSlice $serverNonce 0 8)), 0)
    return $Conn
}

