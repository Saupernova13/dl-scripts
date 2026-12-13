@echo off
REM Quick book downloader from Library Genesis
REM Usage: dlbook "Title [author]" [destination] [--dry-run] [--interactive] [--max-results N]
REM Default destination: from config (%LOCALAPPDATA%\dlScripts\config.json)

REM No delayed expansion: it would strip the ! that titles often carry.
setlocal

set "SCRIPT=%~dp0dlbook\Add-Book.ps1"
if not exist "%SCRIPT%" (
    echo [ERROR] Script not found: %SCRIPT%
    echo Please ensure Add-Book.ps1 exists in the dlbook subfolder.
    exit /b 1
)

if "%~1"=="" ( call :usage & exit /b 1 )

REM Positional: 1 = title (and author), 2 = destination. Every flag, kebab or native, is
REM translated by the shared parser so all the launchers accept the same vocabulary.
call "%~dp0_dl-args.cmd" %*
if defined DL_ARGS_ERROR exit /b 1
if defined DL_ARGS_HELP ( call :usage & exit /b 0 )
if not defined DL_POS1 ( call :usage & exit /b 1 )

REM The title stays inside quotes on the command line itself, so & and ! in it survive.
set "PS_DEST="
if defined DL_POS2 set "PS_DEST= -Destination "%DL_POS2%""
powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" -Query "%DL_POS1%"%PS_DEST%%DL_FLAGS%
exit /b %ERRORLEVEL%

:usage
echo Usage: dlbook "Title [author]" [destination] [flags]
echo Example: dlbook "Gods and Generals Shaara"
echo Example: dlbook "Stewart Calculus Early Transcendentals" "E:\Books"
echo Example: dlbook "Dune" --dry-run
echo.
echo   --dry-run        show the matches and where the file would go, download nothing
echo   --list           same as --dry-run
echo   --interactive    pick from the results instead of auto-selecting
echo   --max-results N  cap how many results are listed
echo   --dest PATH      override the destination
echo.
echo Default destination: resolved from %LOCALAPPDATA%\dlScripts\config.json
goto :eof
