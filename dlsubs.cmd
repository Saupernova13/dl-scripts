@echo off
REM Subtitles for films that have none, aligned to the film's own audio.
REM Usage: dlsubs "PATH" [--check] [--force] [--dry-run] [--imdb ID] [--lang CODE] [--json]

REM No delayed expansion: it would strip the ! that film titles often carry.
setlocal

set "SCRIPT=%~dp0dlsubs\Get-Subs.ps1"
if not exist "%SCRIPT%" (
    echo [ERROR] Script not found: %SCRIPT%
    exit /b 1
)

if "%~1"=="" ( call :usage & exit /b 1 )

call "%~dp0_dl-args.cmd" %*
if defined DL_ARGS_ERROR exit /b 1
if defined DL_ARGS_HELP ( call :usage & exit /b 0 )
if not defined DL_POS1 ( call :usage & exit /b 1 )

powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" -Path "%DL_POS1%"%DL_FLAGS%
exit /b %ERRORLEVEL%

:usage
echo Usage: dlsubs "PATH" [flags]
echo Example: dlsubs "D:\Movies"
echo Example: dlsubs "D:\Movies\Inception (2010)" --check
echo.
echo   PATH             a video file, or a folder searched recursively
echo   --check          also verify subtitles already there; retime or replace bad ones
echo   --force          fetch a new subtitle even when one exists
echo   --dry-run        list the candidates, write nothing
echo   --imdb ID        the film's IMDb id, when the name is ambiguous (one video only)
echo   --lang CODE      subtitle language, ISO 639-2 (default: eng)
echo   --json           print only a JSON summary
echo.
echo Subtitles come from OpenSubtitles and are only written once their timing is
echo confirmed against the audio. Needs ffmpeg and ffprobe.
goto :eof
