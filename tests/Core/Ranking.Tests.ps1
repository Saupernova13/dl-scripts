BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../TestHelpers.psm1') -Force
    Import-DlModuleForTest
}

Describe 'Select-DlBestFirst' {
    It 'puts the highest score first and keeps tied items in their input order' {
        # 40 items in three score bands: Sort-Object alone shuffles each band on Windows PowerShell.
        $items = 1..40 | ForEach-Object { [pscustomobject]@{ Id = $_; Score = $_ % 3 } }
        $sorted = @(InModuleScope DlScripts -Parameters @{ Items = $items } { $Items | Select-DlBestFirst })
        @($sorted | ForEach-Object { $_.Id }) | Should -Be @(
            @($items | Where-Object { $_.Score -eq 2 } | ForEach-Object { $_.Id }) +
            @($items | Where-Object { $_.Score -eq 1 } | ForEach-Object { $_.Id }) +
            @($items | Where-Object { $_.Score -eq 0 } | ForEach-Object { $_.Id }))
    }

    It 'sorts by another property and passes nothing on for no input' {
        $sorted = @(InModuleScope DlScripts { @([pscustomobject]@{ Rank = 1 }, [pscustomobject]@{ Rank = 5 }) | Select-DlBestFirst -Property Rank })
        @($sorted | ForEach-Object { $_.Rank }) | Should -Be @(5, 1)
        @(InModuleScope DlScripts { $null | Select-DlBestFirst }).Count | Should -Be 0
    }
}
