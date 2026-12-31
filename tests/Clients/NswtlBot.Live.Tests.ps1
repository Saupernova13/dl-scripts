# Live check of the NSWTL bot client: a real search of two bots through the logged-in account
# (the stored 'telegram' credential and session). Two messages in all, human-paced; it never
# sends /download. Skipped with a note when there is no credential or session.
# Run with Invoke-Tests.ps1 -Live -Path <this file>.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest -RealNetwork
}

Describe 'NSWTL bot live search' -Tag 'Live' {
    BeforeAll {
        $script:Ready = InModuleScope DlScripts {
            try {
                $credential = Get-DlCredential -Name 'telegram'
                Set-TgCredentials -ApiId $credential.UserName -ApiHash (ConvertFrom-DlSecret -Secret $credential.Secret)
                [bool]((Get-TgSession).userId)
            } catch { $false }
        }
    }

    It 'finds Danganronpa on the PS Vita bot' {
        if (-not $script:Ready) { Set-ItResult -Skipped -Because 'no logged-in Telegram session'; return }
        $found = InModuleScope DlScripts {
            [void](Connect-Telegram)
            $peer = Resolve-TgPeer 'PSVita_library_bot'
            Find-TgRomResults -Peer $peer -Query 'Danganronpa' -Family (Get-NswtlBotFamily) -Platform 'psvita' -TimeoutSec 30
        }
        $found.Kind | Should -Be 'results'
        @($found.Results | Where-Object { $_.Title -match 'Danganronpa' -and $_.DownloadCmd -match '^/download\d+$' }).Count | Should -BeGreaterThan 0
    }
}
