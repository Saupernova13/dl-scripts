@echo off
REM Western comic book downloader: GetComics, into a Kavita Comic library
REM Usage: dlcomics "Title" [--all] [--list | --dry-run] [--dest PATH]
REM        dlcomics <getcomics post URL>
REM        dlcomics --jobs [--json] | dlcomics --status ID [--json]
REM Default destination: from config (%LOCALAPPDATA%\dlScripts\config.json)

REM No delayed expansion: it would strip ! from titles. The title is quoted on the
REM powershell line itself, so & in it cannot split the command.
setlocal

set "SCRIPT=%~dp0dlcomics\Add-Comic.ps1"
if not exist "%SCRIPT%" (
    echo [ERROR] Script not found: %SCRIPT%
    echo Please ensure Add-Comic.ps1 exists in the dlcomics subfolder.
    exit /b 1
)

if "%~1"=="" ( call :usage & exit /b 1 )

REM Positional: 1 = title or post URL, 2 = destination. --list is --dry-run here.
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
echo Usage: dlcomics "Title" [destination] [flags]
echo        dlcomics ^<getcomics post URL^>
echo Example: dlcomics "Watchmen"
echo Example: dlcomics "Batman Hush" --all
echo Example: dlcomics "Saga" --list
echo.
echo   --all            every post of the matched series, oldest first (default: the best post)
echo   --list           show the ranked matches and what would download, download nothing
echo   --dry-run        same as --list
echo   --dest PATH      override the destination
echo   --jobs           list comic download jobs
echo   --status ID      show one comic download job
echo   --json           with --status or --jobs: print only JSON
echo.
echo Default destination: resolved from %LOCALAPPDATA%\dlScripts\config.json
goto :eof
