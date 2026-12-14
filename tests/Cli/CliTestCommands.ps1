# Fake commands the CLI tests register inside the module. Dot-sourced by InModuleScope in BeforeAll.
function script:Invoke-CliTest {
    <#
    .SYNOPSIS
    Fake command for the CLI tests.
    .DESCRIPTION
    Echoes its parameters back as a saved result.
    .PARAMETER Query
    The words to search for.
    .PARAMETER Dest
    Where to save.
    .PARAMETER Quality
    How good.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Position = 0, ValueFromRemainingArguments)][string]$Query = '',
        [string]$Dest,
        [Alias('Srv')][string]$Server,
        [int]$Count = 1,
        [ValidateSet('low', 'high')][string]$Quality = 'low',
        [string[]]$Tag,
        [switch]$DryRun
    )

    Write-DlLog -Level INFO -Message 'chatter'
    Write-DlLog -Level DEBUG -Message 'detail'
    New-DlResult -Tool 'clitest' -Status saved -Title $Query -Message 'ok' -Data @{ paths = @("$Dest/one", "$Dest/two"); count = $Count; dryRun = [bool]$DryRun }
}

function script:Invoke-CliTestId {
    <#
    .SYNOPSIS
    Fake command with a required positional.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)][string]$Id)

    New-DlResult -Tool 'clitest-id' -Status notFound -Title $Id -Message "No $Id."
}

function script:Invoke-CliTestThrow {
    <#
    .SYNOPSIS
    Fake command that throws.
    #>
    [CmdletBinding()]
    param()

    throw 'it broke'
}

function script:Invoke-CliTestUsage {
    <#
    .SYNOPSIS
    Fake command that rejects its arguments.
    #>
    [CmdletBinding()]
    param()

    throw (New-DlUsageError -Message 'those flags cannot be combined')
}

function script:Invoke-CliTestNothing {
    <#
    .SYNOPSIS
    Fake command that returns no result.
    #>
    [CmdletBinding()]
    param()

    'stray output'
}

function script:Invoke-CliTestNoisy {
    <#
    .SYNOPSIS
    Fake command that prints stray output before its result.
    #>
    [CmdletBinding()]
    param()

    'stray output'
    New-DlResult -Tool 'clitest-noisy' -Status upToDate -Title 'Nothing new' -Message ''
}

Register-DlCommand -Name 'clitest' -Function 'Invoke-CliTest' -Summary 'A fake command'
Register-DlCommand -Name 'clitest-id' -Function 'Invoke-CliTestId' -Summary 'Needs an id'
Register-DlCommand -Name 'clitest-throw' -Function 'Invoke-CliTestThrow' -Summary 'Throws'
Register-DlCommand -Name 'clitest-usage' -Function 'Invoke-CliTestUsage' -Summary 'Rejects its flags'
Register-DlCommand -Name 'clitest-nothing' -Function 'Invoke-CliTestNothing' -Summary 'Returns nothing'
Register-DlCommand -Name 'clitest-noisy' -Function 'Invoke-CliTestNoisy' -Summary 'Prints stray output'
Register-DlCommand -Name 'clitest-hidden' -Function 'Invoke-CliTest' -Summary 'Secret' -Hidden
