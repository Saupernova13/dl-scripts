# The dl command: imports the module and hands it the raw arguments. There is no param block on
# purpose, so every token (--dry-run, --dest "D:\My TV", -x) arrives in $args verbatim.
Import-Module (Join-Path $PSScriptRoot 'src/DlScripts/DlScripts.psd1') -Force
exit (Invoke-DlCli -Arguments $args)
