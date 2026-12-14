@echo off
REM Manga, manhwa and manhua downloader: volume torrents from nyaa.si, chapters from Weeb Central
REM Usage: dlmanga "Title" [--chapters | --volumes] [--from N] [--to N] [--shelf manga|manhwa|webtoons]
REM        dlmanga "Title" --list | --dry-run
REM        dlmanga --jobs [--json] | dlmanga --status ID [--json]
REM Default destination: from config (%LOCALAPPDATA%\dlScripts\config.json)

REM No delayed expansion: it would strip ! from titles. The title is quoted on the
REM powershell line itself, so & in it cannot split the command.
setlocal

set "SCRIPT=%~dp0dlmanga\Add-Manga.ps1"
if not exist "%SCRIPT%" (
    echo [ERROR] Script not found: %SCRIPT%
    echo Please ensure Add-Manga.ps1 exists in the dlmanga subfolder.
    exit /b 1
)

if "%~1"=="" ( call :usage & exit /b 1 )

REM Positional: 1 = title, 2 = destination. --list is its own switch here (it shows both
REM sources), not an alias of --dry-run.
set "DL_LIST_PARAM=List"
call "%~dp0_dl-args.cmd" %*
if defined DL_ARGS_ERROR exit /b 1
if defined DL_ARGS_HELP ( call :usage & exit /b 0 )
REM A title is required unless the call only inspects jobs (--jobs, --status).
if defined DL_POS1 goto :have_query
if defined DL_JOB_MODE goto :have_query
call :usage
exit /b 1

:have_query
set "PS_DEST="
if defined DL_POS2 set "PS_DEST= -Destination "%DL_POS2%""
set "PS_QUERY="
if defined DL_POS1 set "PS_QUERY= -Query "%DL_POS1%""
powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%"%PS_QUERY%%PS_DEST%%DL_FLAGS%
exit /b %ERRORLEVEL%

:usage
echo Usage: dlmanga "Title" [destination] [flags]
echo Example: dlmanga "Berserk"
echo Example: dlmanga "Omniscient Reader" --from 300
echo Example: dlmanga "One Piece" --volumes
echo Example: dlmanga "Solo Leveling" --list
echo.
echo   --chapters       force Weeb Central chapters (one .cbz per chapter, background job)
echo   --volumes        force nyaa.si volume torrents (added to qBittorrent)
echo   --from N         first chapter to download (implies --chapters)
echo   --to N           last chapter to download (implies --chapters)
echo   --shelf NAME     manga, manhwa or webtoons: override the shelf picked from the Weeb Central type
echo   --list           show the matches from both sources, download nothing
echo   --dry-run        decide and print what would happen, start nothing
echo   --dest PATH      override the destination
echo   --qbit-host URL  qBittorrent Web UI (default http://localhost:8080)
echo   --jobs           list chapter download jobs
echo   --status ID      show one chapter download job
echo   --json           with --status or --jobs: print only JSON
echo.
echo Default: a webtoon (manhwa, manhua) downloads as chapters; a manga prefers a volume
echo torrent with enough seeders and falls back to chapters.
echo Default destination: resolved from %LOCALAPPDATA%\dlScripts\config.json
goto :eof
