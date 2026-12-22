@echo off
rem Gives the game its first settings file. Leaves an existing one alone.
rem common.sh runs this inside the sandbox.
set "dir=%USERPROFILE%\Documents\Criterion Games\Need For Speed(TM) Most Wanted"
if exist "%dir%\config.NFS13Save" exit /b 0
mkdir "%dir%"
copy "%~dp0default-settings.ini" "%dir%\config.NFS13Save"
