# Live Telegram test: a real handshake against a production DC. No account or login needed -
# it creates a throwaway auth key (the session file is not touched), then calls help.getConfig
# and help.getNearestDc, proving the TCP transport, RSA_PAD, DH, MTProto 2.0 encryption and the
# TL decoder end to end. Tagged 'Live' (network); run with: Invoke-Tests.ps1 -Live -Path <this file>

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest -RealNetwork
    Publish-DlModuleFunction -Name '*-Tg*', '*-Tl*'
}

Describe 'Telegram live handshake' -Tag 'Live' {
    BeforeAll {
        # help.getConfig needs an initConnection but accepts any api_id for an unauthenticated call.
        Set-TgCredentials -ApiId '1' -ApiHash 'x'
        $script:Conn = Open-TgConnection -Dc 2 -HostName '149.154.167.51'
        [void](New-TgAuthKey $script:Conn)
    }
    AfterAll { Close-TgConnection $script:Conn }

    It 'creates an auth key' {
        $script:Conn.AuthKey.Length | Should -Be 256
    }
    It 'answers help.getConfig over the encrypted channel' {
        $cfg = Invoke-TgRpc -Conn $script:Conn -Query ([ordered]@{ _ = 'help.getConfig' })
        $cfg._ | Should -Be 'config'
        $cfg.this_dc | Should -Be 2
        $cfg.dc_options.Count | Should -BeGreaterThan 4
    }
    It 'answers help.getNearestDc' {
        $r = Invoke-TgRpc -Conn $script:Conn -Query ([ordered]@{ _ = 'help.getNearestDc' })
        $r._ | Should -Be 'nearestDc'
        $r.nearest_dc | Should -BeIn 1, 2, 3, 4, 5
    }
}
