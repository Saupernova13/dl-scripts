# Offline tests for the Telegram library-bot clients: NswtlBot.ps1 (reading bot replies) and
# TelegramBot.ps1 (the conversation: send, page, pick, receive the .torrent).
#
# Nothing touches the network. The reply parser runs against REAL bot messages captured live
# (tests/fixtures/telegram/; synthetic-truncated.txt is the one hand-made fixture, because no
# truncated title has been caught yet). The conversation runs through the real Telegram client
# against a fake server at Get-TgConnection / Invoke-TgRpc: a chat the test fills and a bot that
# reacts to what is sent. The live check is NswtlBot.Live.Tests.ps1.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    Publish-DlModuleFunction -Name '*Nswtl*', '*-TgRom*', 'ConvertTo-SafeTorrentName', 'Set-TgBotSendGap'
    Mock -ModuleName DlScripts Wait-DlDelay { }
    $script:Scratch = New-DlTestRoot

    function global:Get-Fixture { param([string]$Name) return (Get-DlFixture -Area telegram -Name $Name -Raw) }
    function global:Get-FixtureReply { param([string]$Name) return (Read-NswtlReply -Text (Get-Fixture $Name) -Platform 'psvita') }

    # An exception carrying a Telegram error name, the way the client throws them.
    function global:New-TgError { param([string]$Name) $e = New-Object System.Exception "Telegram error: $Name"; $e.Data['tgError'] = $Name; return $e }

    # A page-button row like the one under a real result list.
    function global:New-PageMarkup {
        param([int]$Current = 1, [int]$Count = 3, [string]$Tag = 'q')
        $buttons = @(1..$Count | ForEach-Object {
            $label = if ($_ -eq $Current) { "-$_-" } else { "$_" }
            @{ _ = 'keyboardInlineButton'; text = $label
               type = @{ _ = 'inlineButtonTypeCallback'; data = [System.Text.Encoding]::ASCII.GetBytes("${Tag}_&_1_&_$_") } }
        })
        return @{ _ = 'replyInlineMarkup'; rows = @(@{ _ = 'keyboardInlineButtonRow'; buttons = $buttons }) }
    }
    # A message as the client hands it to the bot readers.
    function global:New-BotMessage {
        param([int]$Id, [string]$Text, $Markup = $null, $Document = $null)
        return @{ id = $Id; out = $false; text = $Text; replyMarkup = $Markup; document = $Document; entities = @() }
    }
    # The same message as the server sends it.
    function global:New-ChatMessage {
        param([int]$Id, [string]$Text, $Markup = $null, $Document = $null)
        $media = if ($Document) { @{ _ = 'messageMediaDocument'; document = $Document } } else { $null }
        return @{ _ = 'message'; id = $Id; date = 0; out = $false; message = $Text; entities = @(); media = $media; reply_markup = $Markup }
    }
    # The fake server. OnSend (given the sent id) and OnPress are what the bot does in return.
    function global:Invoke-FakeBot {
        param($Query)
        switch ($Query._) {
            'contacts.resolveUsername' {
                return @{ peer = @{ _ = 'peerUser'; user_id = [long]5 }; users = @(@{ id = [long]5; access_hash = [long]6 }); chats = @() }
            }
            'messages.getHistory' {
                $rows = @($global:TgChat | Where-Object { $_.id -gt $Query.min_id } | Sort-Object { $_.id } -Descending | Select-Object -First $Query.limit)
                return @{ _ = 'messages.messages'; messages = $rows }
            }
            'messages.sendMessage' {
                $global:TgSent.Add($Query.message)
                $id = 100 * $global:TgSent.Count
                if ($global:TgOnSend) { & $global:TgOnSend $Query.message $id }
                if ($global:TgSilentSend) { return @{ _ = 'updates'; updates = @() } }
                return @{ _ = 'updateShortSentMessage'; id = $id }
            }
            'messages.getBotCallbackAnswer' {
                $global:TgPressed.Add([System.Text.Encoding]::ASCII.GetString([byte[]]$Query.data))
                if ($global:TgOnPress) { & $global:TgOnPress }
                throw (New-TgError $global:TgPressError)    # these bots edit the message and never answer
            }
            'upload.getFile' {
                $global:TgFetched.Add($Query.location.file_reference)
                if ($global:TgFileErrors.Count) { throw (New-TgError $global:TgFileErrors.Dequeue()) }
                return @{ _ = 'upload.file'; bytes = $global:TgFile }
            }
        }
        throw "The fake Telegram server does not know $($Query._)."
    }
    function global:Reset-FakeBot {
        $global:TgChat = New-Object System.Collections.Generic.List[object]
        $global:TgSent = New-Object System.Collections.Generic.List[string]
        $global:TgPressed = New-Object System.Collections.Generic.List[string]
        $global:TgFetched = New-Object System.Collections.Generic.List[object]
        $global:TgFileErrors = New-Object System.Collections.Generic.Queue[string]
        $global:TgFile = [byte[]](1..100)
        $global:TgPressError = 'BOT_RESPONSE_TIMEOUT'
        $global:TgOnSend = $null
        $global:TgOnPress = $null
        $global:TgSilentSend = $false
    }
    # What the bot posts after the first send.
    function global:Set-BotReply {
        param([object[]]$Message)
        $global:TgReply = $Message
        $global:TgOnSend = { param($text, $id) if ($global:TgSent.Count -eq 1) { $global:TgReply | ForEach-Object { $global:TgChat.Add($_) } } }
    }
}

AfterAll {
    Remove-DlTestRoot $script:Scratch
}

Describe 'NSWTL reply parser' {

    It 'reads a "Title [size]" list (PS Vita layout)' {
        $r = Get-FixtureReply 'results-danganronpa.txt'
        $r.Kind    | Should -Be 'results'
        $r.Total   | Should -Be 5
        $r.Results.Count | Should -Be 5
        $first = $r.Results[0]
        $first.Title       | Should -BeExactly 'Danganronpa - Trigger Happy Havoc'
        $first.SizeText    | Should -BeExactly '2.63 GB'
        $first.SizeBytes   | Should -Be ([long][Math]::Round(2.63 * 1GB))
        $first.DownloadCmd | Should -BeExactly '/download471'
        $first.CoverCmd    | Should -BeExactly '/cover471'
        $first.Id          | Should -BeExactly '471'
        $first.Truncated   | Should -BeFalse
        $first.Url         | Should -BeExactly '/download471'
        $first.Platform    | Should -BeExactly 'psvita'
    }

    It 'keeps every entry of a full first page and reports the total over all pages' {
        $r = Get-FixtureReply 'results-page1.txt'
        $r.Total | Should -Be 72
        $r.Results.Count | Should -Be 12
        $r.Results[0].Title | Should -BeExactly 'A Rose in the Twilight'
        $r.Results[11].Title | Should -BeExactly 'Berserk and the Band of the Hawk'
        # the footer ("Dont know what to play? ... /recommended") is not an entry
        @($r.Results | Where-Object { $_.Title -match 'recommend|Dont know' }).Count | Should -Be 0
    }

    It 'reads the edited second page the same way' {
        $r = Get-FixtureReply 'results-page2.txt'
        $r.Results[0].Title | Should -BeExactly 'Bloodstained - Curse of the Moon'
        $r.Results.Count | Should -Be 12
    }

    It 'reads the multi-line layout (Switch): title, note, Size:, Download:' {
        $r = Get-FixtureReply 'results-switch-page1.txt'
        $r.Kind  | Should -Be 'results'
        $r.Total | Should -Be 29
        $r.Results.Count | Should -Be 12
        $r.Results[0].Title | Should -BeExactly 'Arcade Archives Mario Bros, Arcade Archives VS SUPER MARIO BROS'
        $r.Results[0].Note  | Should -Match 'Arcade Archives Collection'
        $r.Results[0].SizeText | Should -BeExactly '26.05 GB'
        $r.Results[0].DownloadCmd | Should -BeExactly '/download165'
        $kart = $r.Results | Where-Object { $_.Title -eq 'Mario Kart 8 Deluxe' }
        $kart.SizeText | Should -BeExactly '8.08 GB'
        $kart.DownloadCmd | Should -BeExactly '/download1606'
    }

    It 'reads the size-less /rate layout (3DS)' {
        $r = Get-FixtureReply 'results-3ds.txt'
        $r.Kind  | Should -Be 'results'
        $r.Total | Should -Be 7
        $r.Results.Count | Should -Be 7
        $r.Results[0].Title | Should -BeExactly "Legend of Zelda - Majora's Mask 3D,The"
        $r.Results[0].SizeText | Should -BeNullOrEmpty
        $r.Results[0].SizeBytes | Should -Be 0
        $r.Results[0].DownloadCmd | Should -BeExactly '/download690'
        $r.Results[0].CoverCmd    | Should -BeExactly '/rate690'
    }

    It 'keeps non-Latin titles and same-titled entries apart' {
        $ps4 = Get-FixtureReply 'results-ps4.txt'
        $ps4.Results[0].Title | Should -Match '^Bloodborne - \S+ \S+$'
        $ps3 = Get-FixtureReply 'results-ps3.txt'
        $ascension = @($ps3.Results | Where-Object { $_.Title -eq 'God of War - Ascension' })
        $ascension.Count | Should -Be 3
        @($ascension.DownloadCmd | Select-Object -Unique).Count | Should -Be 3
    }

    It 'reads the header wording of December 2026 ("Torrents found: N")' {
        $r = Get-FixtureReply 'results-ps5-2026-12.txt'
        $r.Kind  | Should -Be 'results'
        $r.Total | Should -Be 2
        @($r.Results.Title)    | Should -Be @('Stray [FPKG]', 'Stray')
        @($r.Results.SizeText) | Should -Be @('7.02 GB', '6.32 GB')
        $none = Get-FixtureReply 'not-found-2026-12.txt'
        $none.Kind  | Should -Be 'notfound'
        $none.Total | Should -Be 0
    }

    It 'ignores the extra footer some bots add' {
        $r = Get-FixtureReply 'results-ps3.txt'      # ends with the "Bots may disappear ... /gui" notice
        $r.Results.Count | Should -Be 10
        @($r.Results | Where-Object { $_.Title -match 'Bots may disappear' }).Count | Should -Be 0
    }

    It 'flags a title the bot cut short' {
        $r = Get-FixtureReply 'synthetic-truncated.txt'
        $r.Results[0].Truncated | Should -BeTrue
        $r.Results[0].Title | Should -Match '\.\.\.$'
        $r.Results[0].SizeText | Should -BeExactly '6.38 GB'
        $r.Results[1].Truncated | Should -BeFalse
    }

    It 'flags a title cut with a single ellipsis character too' {
        $e = @(ConvertFrom-NswtlResults -Text ("A very long title" + [char]0x2026 + " [1 GB]`n/download1 /cover1`n"))
        $e[0].Truncated | Should -BeTrue
    }

    It 'recognises "nothing found" and returns no results' {
        $r = Get-FixtureReply 'not-found.txt'
        $r.Kind  | Should -Be 'notfound'
        $r.Total | Should -Be 0
        $r.Results.Count | Should -Be 0
    }

    It 'treats the "Your torrent is ready" message as unrelated to a search' {
        (Get-FixtureReply 'torrent-ready.txt').Kind | Should -Be 'other'
    }

    It 'does not mistake a weekly top-list broadcast for results' {
        $broadcast = "Top-15 most downloaded games this week:`n`n1. God of war Collection PS VITA [3.97 GB]`n/download91 /cover91`n2. Gravity Rush [2.79 GB]`n/download405 /cover405`n"
        (Read-NswtlReply -Text $broadcast).Kind | Should -Be 'other'
    }

    It 'numbered digest lines still parse if handed to the entry reader directly' {
        $e = @(ConvertFrom-NswtlResults -Text "1. Gravity Rush [2.79 GB]`n/download405 /cover405`n")
        $e[0].Title | Should -BeExactly 'Gravity Rush'
    }

    It 'classifies subscription gates and rate limits (heuristic: no live sample yet)' {
        (Read-NswtlReply -Text 'To use this bot you must subscribe to our channel @nswtl first.').Kind | Should -Be 'gate'
        (Read-NswtlReply -Text 'Too many requests. Please try again later.').Kind | Should -Be 'ratelimit'
        (Read-NswtlReply -Text 'No torrents found for your query').Kind | Should -Be 'notfound'
        (Read-NswtlReply -Text '').Kind | Should -Be 'other'
    }

    It 'recognises the request for a password, and its refusal' {
        (Get-FixtureReply 'password-required.txt').Kind | Should -Be 'password'
        (Get-FixtureReply 'password-incorrect.txt').Kind | Should -Be 'password'
    }

    It 'converts size text to bytes' {
        ConvertTo-NswtlSizeBytes '1 KB'    | Should -Be 1024
        ConvertTo-NswtlSizeBytes '27.8 MB' | Should -Be ([long][Math]::Round(27.8 * 1MB))
        ConvertTo-NswtlSizeBytes '2,5 GB'  | Should -Be ([long](2.5 * 1GB))
        ConvertTo-NswtlSizeBytes 'a lot'   | Should -Be 0
        ConvertTo-NswtlSizeBytes ''        | Should -Be 0
    }
}

Describe 'NSWTL message shapes' {

    It 'finds the numbered page buttons and which one is current' {
        $pages = @(Get-NswtlPageButtons (New-BotMessage 1 'x' (New-PageMarkup -Current 1 -Count 6)))
        $pages.Count | Should -Be 6
        ($pages | Where-Object Current).Page | Should -Be 1
        $pages[1].Page | Should -Be 2
        [System.Text.Encoding]::ASCII.GetString($pages[1].Data) | Should -Be 'q_&_1_&_2'
    }

    It 'reports no buttons for a single page or a message without markup' {
        @(Get-NswtlPageButtons (New-BotMessage 1 'x')).Count | Should -Be 0
        @(Get-NswtlPageButtons $null).Count | Should -Be 0
    }

    It 'recognises the torrent document by mime type or extension' {
        Test-NswtlTorrentMessage (New-BotMessage 1 'r' $null @{ mime = 'application/x-bittorrent'; file_name = 'a' }) | Should -BeTrue
        Test-NswtlTorrentMessage (New-BotMessage 1 'r' $null @{ mime = 'application/octet-stream'; file_name = 'Game.torrent' }) | Should -BeTrue
        Test-NswtlTorrentMessage (New-BotMessage 1 'r' $null @{ mime = 'image/png'; file_name = 'cover.png' }) | Should -BeFalse
        Test-NswtlTorrentMessage (New-BotMessage 1 'no document') | Should -BeFalse
    }
}


Describe 'Torrent file names' {

    It 'makes document names safe for both platforms' {
        ConvertTo-SafeTorrentName 'Danganronpa - Trigger Happy Havoc [NoNpDrm] [RUS, ENG].torrent' | Should -Be 'Danganronpa - Trigger Happy Havoc [NoNpDrm] [RUS, ENG].torrent'
        ConvertTo-SafeTorrentName 'a/b:c*d?.torrent' | Should -Be 'a_b_c_d_.torrent'
        ConvertTo-SafeTorrentName '..\..\evil' | Should -Be '.._.._evil.torrent'
        ConvertTo-SafeTorrentName '' | Should -Be 'download.torrent'
        (ConvertTo-SafeTorrentName ('x' * 400)).Length | Should -BeLessOrEqual 158
    }
}

Describe 'The conversation' {

    BeforeEach {
        Set-TgBotSendGap -Seconds 0
        $script:Peer   = @{ _ = 'inputPeerUser' }
        $script:Family = Get-NswtlBotFamily
        Reset-FakeBot
        Mock -ModuleName DlScripts Get-TgConnection { return @{ Dc = $Dc } }
        Mock -ModuleName DlScripts Invoke-TgRpc { Invoke-FakeBot -Query $Query }
        Mock -ModuleName DlScripts Start-Sleep { }
        InModuleScope DlScripts -Parameters @{ Path = (Join-Path $env:DL_DATA_HOME 'telegram') } {
            Set-TgDataDir -Path $Path
            Remove-TgSession
        }
    }
    AfterEach { Set-TgBotSendGap -Seconds 3 }

    Context 'Find-TgRomResults' {

        It 'sends the game name and returns the parsed list when it already covers the query' {
            $global:TgChat.Add((New-ChatMessage 90 (Get-Fixture 'results-ps3.txt')))     # old, before our send: must be ignored by id
            Set-BotReply @((New-ChatMessage 101 (Get-Fixture 'results-danganronpa.txt')))
            $s = Find-TgRomResults -Peer $script:Peer -Query 'Danganronpa' -Family $script:Family -Platform 'psvita' -TimeoutSec 5
            $global:TgSent | Should -Be @('Danganronpa')
            $s.Kind | Should -Be 'results'
            $s.Results.Count | Should -Be 5
            $s.Pages | Should -Be 1
        }

        It 'ignores unrelated bot messages while waiting (broadcasts, banners)' {
            Set-BotReply @(
                (New-ChatMessage 101 'Dear friends, good day! Please donate.'),
                (New-ChatMessage 102 (Get-Fixture 'torrent-ready.txt')),
                (New-ChatMessage 103 (Get-Fixture 'results-danganronpa.txt'))
            )
            (Find-TgRomResults -Peer $script:Peer -Query 'Danganronpa' -Family $script:Family -TimeoutSec 5).Results.Count | Should -Be 5
        }

        It 'reports "nothing found" without throwing' {
            Set-BotReply @((New-ChatMessage 101 (Get-Fixture 'not-found.txt')))
            $s = Find-TgRomResults -Peer $script:Peer -Query 'zzqxjkv' -Family $script:Family -TimeoutSec 5
            $s.Kind | Should -Be 'notfound'
            $s.Results.Count | Should -Be 0
        }

        It 'throws when the bot stays silent' {
            { Find-TgRomResults -Peer $script:Peer -Query 'x' -Family $script:Family -TimeoutSec 0 } | Should -Throw '*did not reply*'
        }

        It 'quotes a reply it does not recognise instead of calling it silence' {
            Set-BotReply @((New-ChatMessage 101 "Minimum request length - 3 characters.`nPlease try again"))
            { Find-TgRomResults -Peer $script:Peer -Query 'VR' -Family $script:Family -TimeoutSec 0 } |
                Should -Throw '*answered without results: Minimum request length - 3 characters. Please try again*'
        }

        It 'falls back to the chat''s newest id when the send does not report one' {
            $global:TgSilentSend = $true
            $global:TgChat.Add((New-ChatMessage 77 (Get-Fixture 'results-ps3.txt')))
            Set-BotReply @((New-ChatMessage 78 (Get-Fixture 'results-danganronpa.txt')))
            (Find-TgRomResults -Peer $script:Peer -Query 'Danganronpa' -Family $script:Family -TimeoutSec 5).Results.Count | Should -Be 5
        }

        It 'pages through the results until one covers the query, pressing the right button' {
            Set-BotReply @((New-ChatMessage 101 (Get-Fixture 'results-page1.txt') (New-PageMarkup -Current 1 -Count 6 -Tag 'the')))
            # After the press the bot edits message 101 in place.
            $global:TgPage2 = Get-Fixture 'results-page2.txt'
            $global:TgOnPress = { $global:TgChat[0] = New-ChatMessage 101 $global:TgPage2 (New-PageMarkup -Current 2 -Count 6 -Tag 'the') }
            # "Bloodstained" is only on page 2; page 1 does not cover the query.
            $s = Find-TgRomResults -Peer $script:Peer -Query 'Bloodstained Curse Moon' -Family $script:Family -TimeoutSec 5 -MaxPages 4 -EnoughResults { param($r) @($r | Where-Object { $_.Title -match 'Bloodstained' }).Count -gt 0 }
            $global:TgPressed.Count | Should -Be 1
            $global:TgPressed[0] | Should -Be 'the_&_1_&_2'
            $s.Pages | Should -Be 2
            $s.Results.Count | Should -Be 24
            $s.Total | Should -Be 72
            $s.Results.Title | Should -Contain 'Bloodstained - Curse of the Moon'
        }

        It 'does not press any button when page 1 already holds an answer' {
            Set-BotReply @((New-ChatMessage 101 (Get-Fixture 'results-page1.txt') (New-PageMarkup -Current 1 -Count 6)))
            $s = Find-TgRomResults -Peer $script:Peer -Query 'Rose Twilight' -Family $script:Family -TimeoutSec 5 -EnoughResults { param($r) @($r | Where-Object { $_.Title -match 'Rose' }).Count -gt 0 }
            $global:TgPressed.Count | Should -Be 0
            $s.Pages | Should -Be 1
        }

        It 'reads every page up to the cap with -AllPages (interactive picking)' {
            Set-BotReply @((New-ChatMessage 101 (Get-Fixture 'results-page1.txt') (New-PageMarkup -Current 1 -Count 6)))
            $global:TgPage1 = Get-Fixture 'results-page1.txt'; $global:TgPage2 = Get-Fixture 'results-page2.txt'
            $global:TgOnPress = {
                $n = $global:TgPressed.Count
                $text = if ($n % 2) { $global:TgPage2 } else { $global:TgPage1 }
                # distinct text per press so the "edit landed" check sees a change
                $global:TgChat[0] = New-ChatMessage 101 ($text + "`n#$n") (New-PageMarkup -Current ($n + 1) -Count 6)
            }
            $s = Find-TgRomResults -Peer $script:Peer -Query 'Rose' -Family $script:Family -TimeoutSec 5 -MaxPages 3 -AllPages
            $s.Pages | Should -Be 3
            $global:TgPressed.Count | Should -Be 2
        }

        It 'lets a real callback error through (only the bot''s missing answer is expected)' {
            Set-BotReply @((New-ChatMessage 101 (Get-Fixture 'results-page1.txt') (New-PageMarkup -Current 1 -Count 6)))
            $global:TgPressError = 'MESSAGE_ID_INVALID'
            { Find-TgRomResults -Peer $script:Peer -Query 'zzz nothing' -Family $script:Family -TimeoutSec 5 } | Should -Throw '*MESSAGE_ID_INVALID*'
        }
    }

    Context 'a bot that asks for a password' {

        BeforeEach {
            # Like the real bot: until it has heard the password, every message counts as an attempt.
            $global:TgUnlocked = $false
            $global:TgOnSend = {
                param($text, $id)
                $name = if ($global:TgUnlocked) { 'results-danganronpa.txt' }
                elseif ($global:TgSent.Count -eq 1) { 'password-required.txt' }
                else { 'password-incorrect.txt' }
                $reply = Get-Fixture $name
                if (-not $global:TgUnlocked -and $text -ceq 'open sesame') { $global:TgUnlocked = $true; $reply = "Authorization was successful.`nTo start your search, just enter your request" }
                $global:TgChat.Add((New-ChatMessage ($id + 1) $reply))
            }
        }

        It 'answers with the password, then asks the query again' {
            $s = Find-TgRomResults -Peer $script:Peer -Query 'Danganronpa' -Family $script:Family -TimeoutSec 5 -Password 'open sesame'
            $global:TgSent | Should -Be @('Danganronpa', 'open sesame', 'Danganronpa')
            $s.Kind | Should -Be 'results'
            $s.Results.Count | Should -Be 5
        }

        It 'stops after a wrong password instead of sending the query as another guess' {
            $s = Find-TgRomResults -Peer $script:Peer -Query 'Danganronpa' -Family $script:Family -TimeoutSec 5 -Password 'wrong'
            $global:TgSent | Should -Be @('Danganronpa', 'wrong')
            $s.Kind | Should -Be 'password'
        }

        It 'sends nothing more when no password is configured' {
            $s = Find-TgRomResults -Peer $script:Peer -Query 'Danganronpa' -Family $script:Family -TimeoutSec 5
            $global:TgSent | Should -Be @('Danganronpa')
            $s.Kind | Should -Be 'password'
        }
    }

    Context 'Search-RomTelegram' {

        BeforeEach {
            InModuleScope DlScripts { Set-DlCredential -Name telegram -UserName '4' -Secret (ConvertTo-SecureString 'h' -AsPlainText -Force) }
            $session = Join-Path (Join-Path $env:DL_DATA_HOME 'telegram') 'session.json'
            [System.IO.File]::WriteAllText($session, '{ "dcId": 2, "userId": "1" }')
            InModuleScope DlScripts -Parameters @{ Path = (Split-Path -Parent $session) } { Set-TgDataDir -Path $Path }
            $global:TgOnSend = {
                param($text, $id)
                $name = if ($global:TgSent.Count -eq 1) { 'password-required.txt' } else { 'password-incorrect.txt' }
                $global:TgChat.Add((New-ChatMessage ($id + 1) (Get-Fixture $name)))
            }
            $script:ConfigFile = Join-Path $env:DL_CONFIG_HOME 'config.json'
            New-Item -ItemType Directory -Path $env:DL_CONFIG_HOME -Force | Out-Null
            $script:Plan = @{ Bot = 'PSX_library_bot'; Folder = 'psx' }
        }
        AfterEach {
            Remove-Item -LiteralPath $script:ConfigFile -Force -ErrorAction SilentlyContinue
            InModuleScope DlScripts { Clear-DlConfigCache }
        }

        It 'passes rom.telegramBotPassword on, and says when the bot refuses it' {
            [System.IO.File]::WriteAllText($script:ConfigFile, '{ "rom": { "telegramBotPassword": "open sesame" } }')
            InModuleScope DlScripts { Clear-DlConfigCache }
            { InModuleScope DlScripts -Parameters @{ Plan = $script:Plan } { Search-RomTelegram -Query 'x' -Plan $Plan } } | Should -Throw '*PSX_library_bot refused the password in rom.telegramBotPassword*'
            $global:TgSent | Should -Be @('x', 'open sesame')
        }

        It 'names the setting when the bot asks and none is set' {
            [System.IO.File]::WriteAllText($script:ConfigFile, '{ "rom": { "telegramBotPassword": "" } }')
            InModuleScope DlScripts { Clear-DlConfigCache }
            { InModuleScope DlScripts -Parameters @{ Plan = $script:Plan } { Search-RomTelegram -Query 'x' -Plan $Plan } } | Should -Throw '*asks for a password and rom.telegramBotPassword is not set*'
            $global:TgSent | Should -Be @('x')
        }
    }

    Context 'Get-TgRomTorrent' {

        BeforeEach {
            $script:Result = [PSCustomObject]@{ Title = 'Danganronpa - Trigger Happy Havoc'; DownloadCmd = '/download471' }
            $script:Doc = @{ _ = 'document'; id = [long]1; access_hash = [long]2; file_reference = [byte[]](1, 2); dc_id = 2; size = [long]100
                             mime_type = 'application/x-bittorrent'
                             attributes = @(@{ _ = 'documentAttributeFilename'; file_name = 'Danganronpa - Trigger Happy Havoc [NoNpDrm] [RUS, ENG].torrent' }) }
        }

        It 'sends the command, waits for the document message and saves it' {
            Set-BotReply @(
                (New-ChatMessage 101 'Some ad'),
                (New-ChatMessage 102 (Get-Fixture 'torrent-ready.txt') $null $script:Doc)
            )
            $got = Get-TgRomTorrent -Peer $script:Peer -Result $script:Result -Family $script:Family -OutDir $script:Scratch -TimeoutSec 5
            # Exactly one hashtable: a stray pipeline value makes $got an array, and callers reading $got.Path under StrictMode throw.
            @($got).Count | Should -Be 1
            $got | Should -BeOfType [hashtable]
            $global:TgSent | Should -Be @('/download471')
            $got.FileName | Should -Be 'Danganronpa - Trigger Happy Havoc [NoNpDrm] [RUS, ENG].torrent'
            $got.Path | Should -Be (Join-Path $script:Scratch $got.FileName)
            [System.IO.File]::ReadAllBytes($got.Path) | Should -Be $global:TgFile
        }

        It 'renews a stale file reference once by re-reading the message' {
            Set-BotReply @((New-ChatMessage 102 'ready' $null $script:Doc))
            $global:TgFileErrors.Enqueue('FILE_REFERENCE_EXPIRED')
            $global:TgFresh = $script:Doc.Clone(); $global:TgFresh.file_reference = [byte[]](9, 9)
            # The re-read of the message carries a fresh reference.
            Mock -ModuleName DlScripts Invoke-TgRpc {
                if ($Query._ -eq 'upload.getFile' -and $global:TgFetched.Count -eq 0) { $global:TgChat[0] = New-ChatMessage 102 'ready' $null $global:TgFresh }
                Invoke-FakeBot -Query $Query
            }
            $null = Get-TgRomTorrent -Peer $script:Peer -Result $script:Result -Family $script:Family -OutDir $script:Scratch -TimeoutSec 5
            $global:TgFetched.Count | Should -Be 2
            $global:TgFetched[1] | Should -Be @(9, 9)
        }

        It 'does not swallow other download errors' {
            Set-BotReply @((New-ChatMessage 102 'ready' $null $script:Doc))
            $global:TgFileErrors.Enqueue('AUTH_KEY_UNREGISTERED')
            { Get-TgRomTorrent -Peer $script:Peer -Result $script:Result -Family $script:Family -OutDir $script:Scratch -TimeoutSec 5 } | Should -Throw '*AUTH_KEY*'
        }

        It 'reports a gate or rate limit in the bot''s own words' {
            Set-BotReply @((New-ChatMessage 102 'Too many requests. Try again later.'))
            { Get-TgRomTorrent -Peer $script:Peer -Result $script:Result -Family $script:Family -OutDir $script:Scratch -TimeoutSec 5 } | Should -Throw '*refused the download*Too many requests*'
        }

        It 'throws when no torrent arrives' {
            { Get-TgRomTorrent -Peer $script:Peer -Result $script:Result -Family $script:Family -OutDir $script:Scratch -TimeoutSec 0 } | Should -Throw '*no .torrent*'
        }
    }
}
