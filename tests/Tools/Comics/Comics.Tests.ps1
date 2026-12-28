BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../TestHelpers.psm1') -Force
    Import-DlModuleForTest
    function script:Invoke-Comics {
        param([hashtable]$Arguments = @{})
        if (-not $Arguments.ContainsKey('Query')) { $Arguments.Query = 'saga' }
        $Arguments.Dest = $script:Library
        InModuleScope DlScripts -Parameters @{ Arguments = $Arguments } { Invoke-DlComics @Arguments }
    }
    function script:New-Post {
        param([string]$Title, [string]$Url, [int]$Files = 1, [string]$Size = '300 MB')
        $items = @()
        for ($i = 1; $i -le $Files; $i++) { $items += [pscustomobject]@{ Label = "$Title part $i"; DlsUrl = "https://getcomics.org/dls/$($Url)$i"; SizeBytes = 100MB } }
        [pscustomobject]@{ Url = $Url; Title = $Title; Size = $Size; Items = $items }
    }
}

Describe 'Invoke-DlComics' {
    BeforeEach {
        $script:Root = New-DlTestRoot
        $script:Library = Join-Path $script:Root 'Comics'
        InModuleScope DlScripts { Clear-DlConfigCache; Set-DlLogOption -Quiet:$true }
        Mock -ModuleName DlScripts Write-DlLog { }
        $script:Posts = @{
            'https://getcomics.org/a/' = (New-Post 'Saga Vol. 1 (2012)' 'https://getcomics.org/a/' 2)
            'https://getcomics.org/b/' = (New-Post 'Saga Vol. 2 (2013)' 'https://getcomics.org/b/' 1)
            'https://getcomics.org/c/' = (New-Post 'Saga (Collection) (2012-2020)' 'https://getcomics.org/c/' 3)
            'https://getcomics.org/x/' = (New-Post 'Saga Fan-Made (2020)' 'https://getcomics.org/x/' 0)
        }
        Mock -ModuleName DlScripts Search-GetComics {
            [pscustomobject]@{ Results = @(
                    [pscustomobject]@{ Title = 'Saga Vol. 2 (2013)'; Url = 'https://getcomics.org/b/' }
                    [pscustomobject]@{ Title = 'Saga (Collection) (2012-2020)'; Url = 'https://getcomics.org/c/' }
                    [pscustomobject]@{ Title = 'Saga Vol. 1 (2012)'; Url = 'https://getcomics.org/a/' }); HasNext = $false }
        }
        Mock -ModuleName DlScripts Get-GetComicsPost { $script:Posts[$Url] }
        $script:Started = @{ Job = $null }
        Mock -ModuleName DlScripts Start-DlJob { $script:Started.Job = $Job; 4242 }
    }
    AfterEach { Remove-DlTestRoot -Root $script:Root }

    It 'is registered with a worker, and takes the query from position 0 as the remaining arguments' {
        $command = InModuleScope DlScripts { Get-DlCommand -Name 'comics' }
        $command.Summary | Should -Be 'Western comics from GetComics'
        $command.Worker | Should -Be 'Invoke-DlComicsJob'
        $parameter = InModuleScope DlScripts { (Get-Command Invoke-DlComics).Parameters['Query'].Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] } }
        $parameter.Position | Should -Be 0
        $parameter.ValueFromRemainingArguments | Should -BeTrue
        $help = InModuleScope DlScripts { Get-Help Invoke-DlComics -Full }
        foreach ($name in 'Query', 'Dest', 'All', 'List', 'Pick') {
            ($help.parameters.parameter | Where-Object { $_.name -eq $name }).description | Should -Not -BeNullOrEmpty
        }
    }

    It 'starts a job for the best post and returns the started shape' {
        $result = Invoke-Comics
        $result.status | Should -Be 'started'
        $result.post | Should -Be 'Saga (Collection) (2012-2020)'
        $result.files | Should -Be 3
        $result.bytes | Should -Be 300MB
        $result.size | Should -Be '300.0 MB'
        $result.destination | Should -Be (Join-Path $script:Library 'Saga')
        $result.jobId | Should -Match '^[0-9a-f]{12}$'
        $result.message | Should -Be "Check: dl status $($result.jobId)"
    }

    It 'saves the job with every file listed up front' {
        $result = Invoke-Comics
        $job = InModuleScope DlScripts -Parameters @{ Id = $result.jobId } { Get-DlJobRecord -Id $Id }
        $job.tool | Should -Be 'comics'
        $job.status | Should -Be 'pending'
        $job.progress.unit | Should -Be 'bytes'
        $job.progress.total | Should -Be 300MB
        $job.destination | Should -Be (Join-Path $script:Library 'Saga')
        @($job.state.items).Count | Should -Be 3
        $job.state.items[0].label | Should -Be 'Saga (Collection) (2012-2020) part 1'
        $job.state.items[0].dlsUrl | Should -Be 'https://getcomics.org/dls/https://getcomics.org/c/1'
        $job.state.items[0].sizeBytes | Should -Be 100MB
        $job.state.items[0].status | Should -Be 'pending'
        $script:Started.Job.id | Should -Be $result.jobId
    }

    It '--all fetches every post of the series, oldest first, in one job' {
        $result = Invoke-Comics @{ All = $true }
        $result.files | Should -Be 6
        $result.post | Should -Be 'Saga (3 posts)'
        $job = InModuleScope DlScripts -Parameters @{ Id = $result.jobId } { Get-DlJobRecord -Id $Id }
        @($job.state.posts) | Should -Be @('Saga Vol. 1 (2012)', 'Saga (Collection) (2012-2020)', 'Saga Vol. 2 (2013)')
        $job.state.items[0].label | Should -BeLike 'Saga Vol. 1 (2012) part 1'
    }

    It 'returns the unfinished job when the same post is asked for again' {
        $first = Invoke-Comics
        $again = Invoke-Comics
        $again.status | Should -Be 'started'
        $again.jobId | Should -Be $first.jobId
        $again.files | Should -Be 3
        Should -Invoke -ModuleName DlScripts Start-DlJob -Times 1 -Exactly
    }

    It 'starts a job for only the files no unfinished job has' {
        $first = Invoke-Comics @{ Pick = 2 }
        $second = Invoke-Comics @{ All = $true }
        $second.jobId | Should -Not -Be $first.jobId
        $second.files | Should -Be 5
        @($script:Started.Job.state.items.dlsUrl) | Should -Not -Contain 'https://getcomics.org/dls/https://getcomics.org/b/1'
    }

    It '--pick downloads candidate n of the ranking' {
        $result = Invoke-Comics @{ Pick = 2 }
        $result.post | Should -Be 'Saga Vol. 2 (2013)'
        $result.files | Should -Be 1
    }

    It 'rejects --pick outside the ranking with a usage error' {
        $failure = try { Invoke-Comics @{ Pick = 9 }; $null } catch { $_.Exception }
        $failure.Message | Should -BeLike '--pick must be between 1 and 3*'
        Should -Invoke -ModuleName DlScripts Start-DlJob -Times 0 -Exactly
    }

    It '--list shows numbered candidates with size and folder, marks the default and starts nothing' {
        $result = Invoke-Comics @{ List = $true }
        $result.status | Should -Be 'listed'
        $result.destination | Should -Be $script:Library
        @($result.items).Count | Should -Be 3
        $first = $result.items[0]
        $first.index | Should -Be 1
        $first.title | Should -Be 'Saga (Collection) (2012-2020)'
        $first.size | Should -Be '300 MB'
        $first.files | Should -Be 3
        $first.picked | Should -BeTrue
        $first.path | Should -Be (Join-Path $script:Library 'Saga')
        $first.label | Should -Be '[1] Saga (Collection) (2012-2020) (300 MB) <- chosen without --pick'
        $result.items[1].picked | Should -BeFalse
        $result.message | Should -Be '3 candidate(s). Download one with: dl comics "saga" --pick <n>'
        Should -Invoke -ModuleName DlScripts Start-DlJob -Times 0 -Exactly
    }

    It '--list --all shows the posts that would be fetched' {
        $result = Invoke-Comics @{ List = $true; All = $true }
        @($result.items.title) | Should -Be @('Saga Vol. 1 (2012)', 'Saga (Collection) (2012-2020)', 'Saga Vol. 2 (2013)')
        $result.items[0].index | Should -Be 1
        $result.message | Should -BeLike '3 post(s) of the series would be downloaded into *'
        Should -Invoke -ModuleName DlScripts Start-DlJob -Times 0 -Exactly
    }

    It 'files into an existing series folder spelled differently' {
        New-Item -ItemType Directory -Path (Join-Path $script:Library 'SAGA') -Force | Out-Null
        (Invoke-Comics).destination | Should -Be (Join-Path $script:Library 'SAGA')
    }

    It 'accepts a getcomics.org post url as the query' {
        Mock -ModuleName DlScripts Search-GetComics { throw 'must not search' }
        $result = Invoke-Comics @{ Query = 'https://getcomics.org/a/' }
        $result.post | Should -Be 'Saga Vol. 1 (2012)'
        $result.files | Should -Be 2
    }

    It 'returns notFound when nothing matches' {
        Mock -ModuleName DlScripts Search-GetComics { [pscustomobject]@{ Results = @(); HasNext = $false } }
        $result = Invoke-Comics @{ Query = 'zzqx' }
        $result.status | Should -Be 'notFound'
        $result.message | Should -Be 'Nothing found for zzqx on GetComics.'
    }

    It 'returns notFound when no candidate offers a direct download' {
        Mock -ModuleName DlScripts Get-GetComicsPost { New-Post 'External only' $Url 0 }
        $result = Invoke-Comics
        $result.status | Should -Be 'notFound'
        $result.message | Should -BeLike 'No direct download on https://getcomics.org/c/ (external hosts only).'
        Should -Invoke -ModuleName DlScripts Start-DlJob -Times 0 -Exactly
    }

    It 'names the picked candidate when it has no direct download' {
        $second = (Invoke-Comics @{ List = $true }).items[1].url
        Mock -ModuleName DlScripts Get-GetComicsPost { New-Post 'External only' $Url 0 }
        (Invoke-Comics @{ Pick = 2 }).message | Should -Be "No direct download on $second (external hosts only)."
    }

    It 'refuses a dead drive before searching' {
        Mock -ModuleName DlScripts Resolve-DlDestination { throw "Destination drive 'Q:\' is not connected" }
        { Invoke-Comics } | Should -Throw '*not connected*'
        Should -Invoke -ModuleName DlScripts Search-GetComics -Times 0 -Exactly
    }
}
