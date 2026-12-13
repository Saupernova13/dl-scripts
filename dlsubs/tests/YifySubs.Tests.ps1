BeforeAll {
    . (Join-Path $PSScriptRoot '..\Srt.ps1')
    . (Join-Path $PSScriptRoot '..\OpenSubtitles.ps1')
    . (Join-Path $PSScriptRoot '..\YifySubs.ps1')
    $script:DlSubsMinGap = [TimeSpan]::Zero

    $script:page = @'
<table><tbody>
<tr data-id="321273" class="high-rating"> <td class="rating-cell"> <span class="label label-success">12</span> </td> <td class="flag-cell"> <span class="flag flag-gb"></span> <span class="sub-lang">English</span> </td> <td> <a href="/subtitles/spirited-2022-english-yify-461113"> <span class="text-muted">subtitle</span> Spirited.2022.720p/1080p.ATVP.WEB-DL.DDP5.1.Atmos.H.264-CMRG+EVO<br /> Spirited.2022.1080p.WEBRip.x264-RARBG<br /> Spirited.2022.720p/1080p.WEBRip.x264.AAC-[YTS.MX]</a> </td> <td class="uploader-cell">hadilan</td> <td class="download-cell"> <a href="/subtitles/spirited-2022-english-yify-461113" class="subtitle-download">download</a> </td> </tr>
<tr data-id="321274" class=""> <td class="rating-cell"> <span class="label ">-2</span> </td> <td class="flag-cell"> <span class="flag flag-sa"></span> <span class="sub-lang">Arabic</span> </td> <td> <a href="/subtitles/spirited-2022-arabic-yify-461114"> <span class="text-muted">subtitle</span> Spirited.2022.1080p.WEBRip.x264-RARBG</a> </td> <td class="uploader-cell">x</td> </tr>
</tbody></table>
'@
}

Describe 'Get-DlYifyCandidates' {
    It 'keeps only the wanted language and names the best-matching release' {
        Mock Invoke-WebRequest { [pscustomobject]@{ Content = $script:page } }
        $c = @(Get-DlYifyCandidates -ImdbId 'tt14308636' -VideoName 'Spirited.2022.1080p.WEBRip.x264-RARBG')
        $c.Count | Should -Be 1
        $c[0].Url | Should -Be 'https://subtitles.yts-subs.com/subtitles/spirited-2022-english-yify-461113.zip'
        $c[0].Source | Should -Be 'yify'
        $c[0].Name | Should -Be 'Spirited.2022.1080p.WEBRip.x264-RARBG'
        Should -Invoke Invoke-WebRequest -ParameterFilter { $Uri -eq 'https://yts-subs.com/movie-imdb/tt14308636' }
    }

    It 'pads a short IMDb id to seven digits' {
        Mock Invoke-WebRequest { [pscustomobject]@{ Content = '' } }
        @(Get-DlYifyCandidates -ImdbId '95705' -VideoName 'x').Count | Should -Be 0
        Should -Invoke Invoke-WebRequest -ParameterFilter { $Uri -eq 'https://yts-subs.com/movie-imdb/tt0095705' }
    }

    It 'gives no candidates when the site has no such film' {
        Mock Invoke-WebRequest { throw (New-Object Net.WebException('The remote server returned an error: (404) Not Found.')) }
        @(Get-DlYifyCandidates -ImdbId '1' -VideoName 'x').Count | Should -Be 0
    }
}

Describe 'Get-DlSubtitleText for a yify candidate' {
    BeforeAll {
        $script:cand = [pscustomobject]@{ Source = 'yify'; Url = 'https://subtitles.yts-subs.com/subtitles/a.zip' }
    }

    It 'returns the text of the srt inside the zip' {
        $zipPath = Join-Path $TestDrive 'a.zip'
        $fs = [IO.File]::Create($zipPath)
        $zip = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
        $w = New-Object IO.StreamWriter($zip.CreateEntry('a.srt').Open())
        $w.Write("1`r`n00:00:01,000 --> 00:00:02,000`r`nHello`r`n"); $w.Dispose(); $zip.Dispose(); $fs.Dispose()
        $script:zipPath = $zipPath
        Mock Invoke-WebRequest { Copy-Item -LiteralPath $script:zipPath -Destination $OutFile -Force }
        Get-DlSubtitleText $script:cand | Should -Match 'Hello'
    }

    It 'throws when the answer is not a zip' {
        Mock Invoke-WebRequest { [IO.File]::WriteAllText($OutFile, '<html>nope</html>') }
        { Get-DlSubtitleText $script:cand } | Should -Throw '*no subtitle archive*'
    }
}
