# The only functions of this module a test may mock: each is one call to the outside world.
@{
    Functions = @(
        # clock
        'Get-DlUtcNow', 'Wait-DlDelay'
        # platform facts
        'Test-DlWindows', 'Get-DlHomeDir', 'Test-DlStderrInteractive', 'Get-DlKnownToolDirectory'
        # OS processes
        'Invoke-DlNativeTool', 'Start-DlDetachedProcess', 'Stop-DlProcessTree', 'Test-DlProcessAlive',
        'Get-DlProcessCommandLine', 'Get-DlProcessStartTime'
        # ffmpeg, run from SubSync.cs
        'Read-SubsAudioLevel'
        # file permissions
        'Set-DlUnixMode600'
        # network
        'New-DlHttpClientHandler'
        # Telegram server
        'Invoke-TgRpc', 'Get-TgConnection'
        # PS5Tools module
        'Import-DlPs5Tools'
    )
}
