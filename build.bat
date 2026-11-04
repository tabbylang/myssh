@echo off
echo === myssh Build (Windows x64) ===

set TABBY_BIN=D:\GitHub\Tabby\bin
set PROJECT_DIR=%~dp0

echo Cleaning old .tbc files...
del /q "%PROJECT_DIR%.tbc\*.tbc" 2>nul

echo Packaging...
"%TABBY_BIN%\mk.exe" "%PROJECT_DIR%main.manifest"      || goto :err

echo === Build complete ===
dir /b "%PROJECT_DIR%*.t"
echo Run with: "%TABBY_BIN%\vm.exe" myssh_com.tabbyprojects.myssh_1.0.t user@server
goto :eof

:err
echo === BUILD FAILED ===
exit /b 1
