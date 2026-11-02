@echo off
echo === myssh Build (Windows x64) ===

set TABBY_BIN=D:\GitHub\Tabby\bin
set PROJECT_DIR=%~dp0

echo [1/3] Cleaning old .tbc files...
del /q "%PROJECT_DIR%.tbc\*.tbc" 2>nul

echo [2/3] Compiling modules...
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%main.tb"            || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%ssh_wire.tb"        || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%ssh_crypto.tb"      || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%ssh_transport.tb"   || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%ssh_keys.tb"        || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%ssh_auth.tb"        || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%ssh_channel.tb"     || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%ssh_conn.tb"        || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%ansi.tb"            || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%tui.tb"             || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%tasks.tb"           || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%config.tb"          || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%sftp.tb"            || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%scp.tb"             || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%fwd.tb"             || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%agent_proto.tb"     || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%agent_client.tb"    || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%view_shell.tb"      || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%view_files.tb"      || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%view_tasks.tb"      || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%view_ports.tb"      || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%view_agent.tb"      || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%agent_ui.tb"        || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%agent_panel_sync.tb" || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%agent_panel_task.tb" || goto :err
"%TABBY_BIN%\cl.exe" "%PROJECT_DIR%agent_panel_rpc.tb" || goto :err

echo [3/3] Packaging...
"%TABBY_BIN%\mk.exe" "%PROJECT_DIR%main.manifest"      || goto :err

echo === Build complete ===
dir /b "%PROJECT_DIR%*.t"
echo Run with: "%TABBY_BIN%\vm.exe" myssh_com.tabbyprojects.myssh_1.0.t user@server
goto :eof

:err
echo === BUILD FAILED ===
exit /b 1
