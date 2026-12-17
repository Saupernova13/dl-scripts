# Telegram MTProto - the hot inner loops, in TgNative.cs, compiled once per process on first use.
#
# Pure PowerShell is the rule in this client; the exceptions are the loops where it is simply
# too slow: AES-IGE block chaining, the little-endian TL byte reader/writer, PBKDF2 (100000
# HMAC rounds for the 2FA password) and the Pollard-Brent factoring of the handshake's pq.
# Nothing in the C# knows about Telegram's schema or protocol - it is arithmetic and byte shuffling.
#
# The source must compile under the C# 5 compiler Windows PowerShell 5.1 ships and under
# pwsh 7. Importing the module never compiles it: the Telegram functions that need it call
# Initialize-TgNative first.

$script:TG_NATIVE_SOURCE = Join-Path $PSScriptRoot 'TgNative.cs'
$script:TG_NATIVE_TYPE = 'DlTg.TlWriter'

function Initialize-TgNative {
    [CmdletBinding()]
    param()

    if ($script:TG_NATIVE_TYPE -as [type]) {
        return
    }
    # PowerShell 7 references the whole framework by default; naming any assembly drops that default.
    $references = @{}
    if ($PSVersionTable.PSVersion.Major -lt 6) {
        Add-Type -AssemblyName System.Numerics
        $references.ReferencedAssemblies = @([System.Numerics.BigInteger].Assembly.Location)
    }
    Add-Type -Path $script:TG_NATIVE_SOURCE @references
}
