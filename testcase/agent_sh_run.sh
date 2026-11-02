#!/bin/sh
# agent_sh_run.sh — test_agent_sh.tb 的 POSIX 侧运行器（本地回归，无需真实服务器）。
#
# 职责：
#   1) 建固定 fixture（/tmp/myssh_agent_fix）——请求帧里引用的路径必须与此一致；
#      hello.txt 恰为 12 字节（"hello agent\n"），是 STAT size / HASH sha256 的已知答案。
#   2) 把 stdin/stdout 透传给 agent.sh（由 test_agent_sh.tb 经 new_process 的管道驱动）。
#   3) 隔离 HOME 到临时目录（任务 pidfile/log 落此处），退出后连同 fixture 一并清理。
#
# 由 test_agent_sh.tb 拉起：Windows=WSL bash，Linux/macOS=原生 sh；agent.sh 统一用
# `sh agent.sh` 执行（WSL 下 sh=dash，贴近 Debian/Ubuntu 服务器的真实 sh）。
#
# 本文件必须 LF 行尾（见根 .gitattributes 的 `*.sh text eol=lf`）——CRLF 会让
# 远端/WSL 的 sh 在每行尾多出一个 \r 而报语法错误。

FIX=/tmp/myssh_agent_fix
rm -rf "$FIX"
mkdir -p "$FIX" || exit 9
printf 'hello agent\n' > "$FIX/hello.txt"   # 12 字节：STAT size / HASH 的已知答案
printf 'second\n' > "$FIX/b.txt"            # 第 2 个条目：LIST/SYNC_MANIFEST 应 ≥2 项

HOME=/tmp/myssh_agent_home_$$               # 任务 pidfile/log 落此，隔离真实 ~/.myssh-agent
export HOME

cd "$(dirname "$0")/.." || exit 9           # 到项目根（agent.sh 所在；本脚本在 testcase/ 下）

sh agent.sh                                 # stdin/stdout 即 new_process 的管道
_rc=$?

rm -rf "$FIX" "$HOME"
exit $_rc
