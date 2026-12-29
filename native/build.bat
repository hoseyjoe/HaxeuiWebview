@echo off
:: Puts webview.hdll (HashLink native extension) into build\heaps, where the apps take it from.
:: The source and what it needs to build are HaxeUI 3's: see its backends\haxeui-heaps\native\build.bat.
setlocal

:: The same checkout as in haxeui3.hxml
if "%HAXEUI3%"=="" set HAXEUI3=D:\_github\haxeui3-core\core

call "%HAXEUI3%\backends\haxeui-heaps\native\build.bat" || exit /b 1

if not exist "%~dp0..\build\heaps" mkdir "%~dp0..\build\heaps"
copy /Y "%HAXEUI3%\backends\haxeui-heaps\native\bin\webview.hdll" "%~dp0..\build\heaps\" > nul || exit /b 1
echo Copied to build\heaps\webview.hdll
