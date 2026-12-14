@echo off
setlocal

set "DBG=0"
set "APP=raylib"

:parse
if "%~1"=="" goto build
if /i "%~1"=="-d" (
    set "DBG=1"
    shift
    goto parse
)
if /i "%~1"=="-a" (
    if "%~2"=="" (
        echo Error: -a requires an argument. 1>&2
        exit /b 1
    )
    set "APP=%~2"
    shift
    shift
    goto parse
)
echo Unknown option: %~1 1>&2
echo Usage: %~nx0 [-d] [-a name] 1>&2
exit /b 1

:build
set "FLAGS=-use-separate-modules"
if "%DBG%"=="1" (
    set "FLAGS=%FLAGS% -o:none -debug"
) else (
    set "FLAGS=%FLAGS% -o:speed"
)

odin build "src/entry/%APP%" %FLAGS% -out:runeboy.exe
exit /b %errorlevel%