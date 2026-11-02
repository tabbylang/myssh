#!/bin/bash
# myssh 构建脚本（Linux x86-64 / WSL2）
# 三段式工具链：cl.exe 逐模块编译 → mk.exe 打包 → 单 .t 产物（零二进制附件）
set -e
echo "=== myssh Build (Linux x86-64) ==="

TABBY_BIN="${TABBY_BIN:-/mnt/d/GitHub/Tabby/bin}"
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"

echo "[1/3] Cleaning old .tbc files..."
rm -f "$PROJECT_DIR"/.tbc/*.tbc

echo "[2/3] Compiling modules..."
MODS="main ssh_wire ssh_crypto ssh_transport ssh_keys ssh_auth ssh_channel ssh_conn \
ansi tui tasks config sftp scp fwd agent_proto agent_client \
view_shell view_files view_tasks view_ports view_agent \
agent_ui agent_panel_sync agent_panel_task agent_panel_rpc"
for m in $MODS; do
    "$TABBY_BIN/cl.exe" "$PROJECT_DIR/$m.tb"
done

echo "[3/3] Packaging..."
"$TABBY_BIN/mk.exe" "$PROJECT_DIR/main.manifest"

echo "=== Build complete ==="
ls -1 "$PROJECT_DIR"/*.t
echo "Run with: $TABBY_BIN/vm.exe myssh_com.tabbyprojects.myssh_1.0.t user@server"
