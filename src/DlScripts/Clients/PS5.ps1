# A jailbroken PS5: where it answers, and the console operations, which the PS5Tools module owns. The wrappers
# silence that module's progress and host output so stdout stays the result; errors are thrown as they are.
#
# Mutable state: PS5_LAST_ADDRESS is the address that answered last.

$script:PS5_TOOLS_VERSION = '1.9.0'
$script:PS5_TRANSMISSION_PORT = 9091
$script:PS5_PROBE_TIMEOUT_SEC = 6
$script:PS5_LAST_ADDRESS = ''

function Import-DlPs5Tools {
    [CmdletBinding()]
    param()

    try {
        Import-Module -Name PS5Tools -MinimumVersion $script:PS5_TOOLS_VERSION -ErrorAction Stop -WarningAction SilentlyContinue
    } catch {
        throw "This needs the PS5Tools PowerShell module $($script:PS5_TOOLS_VERSION) or newer, which is missing or older: $($_.Exception.Message)"
    }
}

function Get-DlPs5TransmissionUrl {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Address)

    return "http://${Address}:$($script:PS5_TRANSMISSION_PORT)"
}

function Get-DlPs5Address {
    # The first of the console's addresses whose Transmission answers, or $null. The last good one is tried first.
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $hosts = @((Get-PS5Config).Hosts)
    $ordered = @(@($script:PS5_LAST_ADDRESS) + $hosts | Where-Object { $_ -and $hosts -contains $_ } | Select-Object -Unique)
    foreach ($address in $ordered) {
        try {
            [void](Invoke-TransmissionRpc -BaseUrl (Get-DlPs5TransmissionUrl -Address $address) -Method 'session-get' -TimeoutSec $script:PS5_PROBE_TIMEOUT_SEC)
            $script:PS5_LAST_ADDRESS = $address
            return $address
        } catch {
            Write-DlLog -Level DEBUG -Message "No answer from ${address}: $($_.Exception.Message)"
        }
    }
    return $null
}

function Invoke-DlPs5Quiet {
    # Write-Progress has no stream to redirect, and a module only sees the global preference.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Set and restored around one call into another module.')]
    [CmdletBinding()]
    param([Parameter(Mandatory)][scriptblock]$Call)

    $before = $global:ProgressPreference
    $global:ProgressPreference = 'SilentlyContinue'
    try { & $Call 3>$null 4>$null 6>$null } finally { $global:ProgressPreference = $before }
}

function Install-DlPs5Pkg {
    # Returns only when the packages are really installed: one object each (Kind, TitleId, InstalledPath, AlreadyInstalled).
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Address, [Parameter(Mandatory)][string[]]$Path, [Parameter(Mandatory)][string]$Name)

    Invoke-DlPs5Quiet { Install-PS5Pkg -Remote $Path -Name $Name -Force -ComputerName $Address }
}

function Move-DlPs5Item {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Address, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Destination)

    Invoke-DlPs5Quiet { [void](Move-PS5Item -Remote $Path -To $Destination -ComputerName $Address) }
}

function Expand-DlPs5Nsz {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Address, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Destination)

    Invoke-DlPs5Quiet { [void](Expand-PS5Nsz -Remote $Path -To $Destination -Force -ComputerName $Address) }
}

function Get-DlPs5ItemType {
    # Directory, File or Missing.
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Address, [Parameter(Mandatory)][string]$Path)

    Invoke-DlPs5Quiet { [string](Get-PS5Item -Remote $Path -ComputerName $Address).Type }
}

function New-DlPs5Directory {
    # With the missing parents; one that is there already is fine.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Address, [Parameter(Mandatory)][string]$Path)

    Invoke-DlPs5Quiet { [void](New-PS5Directory -Remote $Path -ComputerName $Address) }
}
