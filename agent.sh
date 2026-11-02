#!/bin/sh
# agent.sh — myssh L3 扩展协议「哑执行器」（纯 POSIX sh，零运行时依赖）
#
# 设计依据：docs/03-扩展协议层设计.md §3/§6/§6.5/§7-§11。stdin/stdout 即 channel 数据流。
# 铁律（§3.2 / 00-R3）：绝不用 $(...) 捕获二进制；一切二进制经 base64 + od/printf 文本桥。
#   无 bashism（不用数组 / [[ ]] / local / ${v:o:l}）；IFS= read -r 读行；所有路径带引号。
# 生命周期：stdin EOF（channel 关闭）→ 清理自身 + 停轮询子进程；TASK_* 用户任务不杀（nohup 脱离，
#   下次连接凭 pidfile 认领，§8.2）。
#
# 帧格式（§5）：msg_type(1B) msg_id(4B BE) field_count(2B BE) fields；field = tag(1B) len(4B BE) value。
# 信封（§6）：F <fid> <part> <total> <b64>\n（b64 片 ≤1024 字符）。响应与 NTF 共用 stdout，按 fid 分桶。

LC_ALL=C
export LC_ALL

AGENT_VERSION="0.7.0-m7"
PROTO_VERSION=1

HOME_DIR="${HOME:-.}"
AGENT_DIR="$HOME_DIR/.myssh-agent"
TASK_DIR="$AGENT_DIR/tasks"

# ---- msg_type（§7）----
MSG_HELLO=1; MSG_NOOP=2; MSG_PING=3; MSG_PONG=4; MSG_STAT=5; MSG_HASH=6
MSG_LIST=7; MSG_READ_CHUNK=8; MSG_WRITE_CHUNK=9; MSG_TASK_START=10; MSG_TASK_LIST=11
MSG_TASK_STATUS=12; MSG_TASK_LOG=13; MSG_TASK_STOP=14; MSG_RPC=15
MSG_SYNC_MANIFEST=16; MSG_SYNC_DIFF=17; MSG_SYNC_APPLY=18; MSG_NTF=19; MSG_DIR_USAGE=20

# ---- tag（§5.2）----
TAG_PROTO_VER=1; TAG_AGENT_VER=2; TAG_CAPS=3; TAG_NONCE=4; TAG_PATH=5; TAG_SIZE=6
TAG_MTIME=7; TAG_MODE=8; TAG_HASH=9; TAG_DEPTH=10; TAG_OFFSET=11; TAG_LEN=12
TAG_DATA=13; TAG_TRUNCATE=14; TAG_OK=15; TAG_CMD=16; TAG_ARGS=17; TAG_PID=18
TAG_STATE=19; TAG_EXIT_CODE=20; TAG_LINES=21; TAG_GRACEFUL=22; TAG_CMD_ID=23
TAG_ARGV=24; TAG_CODE=25; TAG_STDOUT=26; TAG_OP=27; TAG_NAME=28; TAG_IS_DIR=29
TAG_SINCE=30; TAG_ENTRY=31; TAG_COUNT=32; TAG_DONE=33; TAG_ERROR=34; TAG_MSG=35

# ---- 会话状态 ----
SEND_FID=1          # 主循环响应帧号（轮询子进程改用高位段，避免碰撞）
PROTO_ERR=0         # 信封协议错误标志 → 断开
POLL_PID=""

# ==================== §3.4 工具探测 ====================

detect_base64() {
    BASE64_ENC=""; BASE64_DEC=""
    if printf 'x' | base64 >/dev/null 2>&1; then
        if printf 'x' | base64 -w0 >/dev/null 2>&1; then
            BASE64_ENC="base64 -w0"
        else
            BASE64_ENC="base64"
        fi
        if printf 'eA==' | base64 -d >/dev/null 2>&1; then
            BASE64_DEC="base64 -d"
        else
            BASE64_DEC="base64 -D"
        fi
    elif openssl enc -base64 -A </dev/null >/dev/null 2>&1; then
        BASE64_ENC="openssl enc -base64 -A"
        BASE64_DEC="openssl enc -base64 -d -A"
    fi
}

detect_sha256() {
    HAVE_SHA256=0; SHA256=""; SHA256_KIND=""
    if command -v sha256sum >/dev/null 2>&1; then
        SHA256="sha256sum"; SHA256_KIND="sum"; HAVE_SHA256=1
    elif command -v shasum >/dev/null 2>&1; then
        SHA256="shasum -a 256"; SHA256_KIND="sum"; HAVE_SHA256=1
    elif openssl dgst -sha256 </dev/null >/dev/null 2>&1; then
        SHA256="openssl dgst -sha256"; SHA256_KIND="openssl"; HAVE_SHA256=1
    fi
}

detect_stat() {
    STAT_STYLE="none"
    if stat -c '%s' "$HOME_DIR" >/dev/null 2>&1; then
        STAT_STYLE="gnu"
    elif stat -f '%z' "$HOME_DIR" >/dev/null 2>&1; then
        STAT_STYLE="bsd"
    fi
}

detect_tools() {
    detect_base64
    detect_sha256
    detect_stat
    OD="od -An -v -tu1"
    HAVE_FIND=0
    command -v find >/dev/null 2>&1 && HAVE_FIND=1
}

# ==================== §6.5 二进制↔文本桥 ====================

# text → 十进制字节文本（od 输出为 ASCII，$(...) 安全）
text_to_dec() {
    printf '%s' "$1" | $OD | tr -s ' \n' ' '
}

# 十进制字节文本 → text（printf 八进制转义；仅用于已校验的文本字段，无 NUL）
dec_to_text() {
    _fmt=""
    for _b in $1; do
        _fmt="$_fmt\\$(( _b / 64 % 8 ))$(( _b / 8 % 8 ))$(( _b % 8 ))"
    done
    printf "$_fmt"
}

# 十进制字节文本 → 单行 base64（分组 printf 八进制 → 管道 base64）
dec_to_b64() {
    {
        _fmt=""; _n=0
        for _b in $1; do
            _fmt="$_fmt\\$(( _b / 64 % 8 ))$(( _b / 8 % 8 ))$(( _b % 8 ))"
            _n=$(( _n + 1 ))
            if [ "$_n" -ge 2048 ]; then printf "$_fmt"; _fmt=""; _n=0; fi
        done
        if [ -n "$_fmt" ]; then printf "$_fmt"; fi
    } | $BASE64_ENC | tr -d '\n'
}

# base64（单行/多行）→ 十进制字节文本
b64_to_dec() {
    printf '%s' "$1" | $BASE64_DEC | $OD | tr -s ' \n' ' '
}

# ==================== 帧构建（发送侧 TLV）====================
# fb_* 追加字段到全局 FB（十进制字节文本）+ FC（字段计数）；send_frame 组头并发出。

fb_reset() { FB=""; FC=0; }

fb_add_bytes() {   # $1=tag $2=value 十进制字节文本
    _t="$1"; _v="$2"
    set -- $_v
    _len=$#
    FB="$FB $_t $(( _len / 16777216 % 256 )) $(( _len / 65536 % 256 )) $(( _len / 256 % 256 )) $(( _len % 256 )) $_v"
    FC=$(( FC + 1 ))
}

fb_add_str() {     # $1=tag $2=text
    fb_add_bytes "$1" "$(text_to_dec "$2")"
}

fb_add_u8() {      # $1=tag $2=值
    FB="$FB $1 0 0 0 1 $(( $2 % 256 ))"
    FC=$(( FC + 1 ))
}

fb_add_u32() {     # $1=tag $2=值
    _v="$2"
    FB="$FB $1 0 0 0 4 $(( _v / 16777216 % 256 )) $(( _v / 65536 % 256 )) $(( _v / 256 % 256 )) $(( _v % 256 ))"
    FC=$(( FC + 1 ))
}

fb_add_u64() {     # $1=tag $2=值
    _v="$2"
    FB="$FB $1 0 0 0 8 $(( _v / 72057594037927936 % 256 )) $(( _v / 281474976710656 % 256 )) $(( _v / 1099511627776 % 256 )) $(( _v / 4294967296 % 256 )) $(( _v / 16777216 % 256 )) $(( _v / 65536 % 256 )) $(( _v / 256 % 256 )) $(( _v % 256 ))"
    FC=$(( FC + 1 ))
}

fb_add_sub() {     # $1=tag $2=子 TLV 十进制字节文本（proto_encode_fields 同构）
    fb_add_bytes "$1" "$2"
}

# send_frame $1=type $2=msg_id：组帧头 + FB → base64 → 信封行 → stdout（逐行原子写）
send_frame() {
    _ty="$1"; _mid="$2"
    _hdr="$_ty $(( _mid / 16777216 % 256 )) $(( _mid / 65536 % 256 )) $(( _mid / 256 % 256 )) $(( _mid % 256 )) $(( FC / 256 % 256 )) $(( FC % 256 ))"
    _b64=$(dec_to_b64 "$_hdr $FB")
    _len=${#_b64}
    _total=$(( ( _len + 1023 ) / 1024 ))
    [ "$_total" -lt 1 ] && _total=1
    _part=0
    while [ "$_part" -lt "$_total" ]; do
        _seg=$(printf '%s' "$_b64" | cut -c "$(( _part * 1024 + 1 ))-$(( ( _part + 1 ) * 1024 ))")
        printf 'F %s %s %s %s\n' "$SEND_FID" "$_part" "$_total" "$_seg"
        _part=$(( _part + 1 ))
    done
    SEND_FID=$(( SEND_FID + 1 ))
}

# 组一个子 TLV 字段序列（用于 ENTRY / ARGS / CAPS）→ 回显十进制字节文本
sub_reset() { SUB=""; }
sub_add_bytes() {  # $1=tag $2=value dec bytes
    _t="$1"; _v="$2"
    set -- $_v
    _len=$#
    SUB="$SUB $_t $(( _len / 16777216 % 256 )) $(( _len / 65536 % 256 )) $(( _len / 256 % 256 )) $(( _len % 256 )) $_v"
}
sub_add_str() { sub_add_bytes "$1" "$(text_to_dec "$2")"; }
sub_add_u8() { SUB="$SUB $1 0 0 0 1 $(( $2 % 256 ))"; }
sub_add_u32() { _v="$2"; SUB="$SUB $1 0 0 0 4 $(( _v / 16777216 % 256 )) $(( _v / 65536 % 256 )) $(( _v / 256 % 256 )) $(( _v % 256 ))"; }
sub_add_u64() { _v="$2"; SUB="$SUB $1 0 0 0 8 $(( _v / 72057594037927936 % 256 )) $(( _v / 281474976710656 % 256 )) $(( _v / 1099511627776 % 256 )) $(( _v / 4294967296 % 256 )) $(( _v / 16777216 % 256 )) $(( _v / 65536 % 256 )) $(( _v / 256 % 256 )) $(( _v % 256 ))"; }

# ==================== 帧解析（接收侧 TLV）====================
# parse_frame $1=十进制字节文本 → 置 F_TYPE / F_MSGID / F_NFIELDS / FIELD_<tag>（value dec bytes）

parse_frame() {
    _t=1
    while [ "$_t" -le 40 ]; do eval "unset FIELD_${_t}"; _t=$(( _t + 1 )); done
    set -- $1
    F_TYPE="$1"
    F_MSGID=$(( ${2:-0} * 16777216 + ${3:-0} * 65536 + ${4:-0} * 256 + ${5:-0} ))
    F_NFIELDS=$(( ${6:-0} * 256 + ${7:-0} ))
    shift 7 2>/dev/null || shift "$#"
    _i=0
    while [ "$_i" -lt "$F_NFIELDS" ] && [ "$#" -ge 5 ]; do
        _tag="$1"
        _len=$(( $2 * 16777216 + $3 * 65536 + $4 * 256 + $5 ))
        shift 5
        _val=""
        _j=0
        while [ "$_j" -lt "$_len" ] && [ "$#" -ge 1 ]; do
            _val="$_val $1"
            shift
            _j=$(( _j + 1 ))
        done
        case "$_tag" in (*[!0-9]*|'') : ;; *) eval "FIELD_${_tag}=\"\$_val\"" ;; esac
        _i=$(( _i + 1 ))
    done
}

field_dec() { eval "printf '%s' \"\${FIELD_$1:-}\""; }
has_field() { _d=$(field_dec "$1"); [ -n "$_d" ]; }
field_str() { _d=$(field_dec "$1"); [ -n "$_d" ] && dec_to_text "$_d"; }
field_u8() { set -- $(field_dec "$1"); [ "$#" -ge 1 ] && printf '%s' "$1"; }
field_u32() { set -- $(field_dec "$1"); [ "$#" -ge 4 ] && printf '%s' "$(( $1 * 16777216 + $2 * 65536 + $3 * 256 + $4 ))"; }
field_u64() { set -- $(field_dec "$1"); [ "$#" -ge 8 ] && printf '%s' "$(( $1 * 72057594037927936 + $2 * 281474976710656 + $3 * 1099511627776 + $4 * 4294967296 + $5 * 16777216 + $6 * 65536 + $7 * 256 + $8 ))"; }

# 从子 TLV（dec bytes）取首个 tag 的 value → 置 SUB_VAL（dec bytes）
sub_field() {  # $1=子TLV dec bytes $2=tag
    SUB_VAL=""
    set -- $1
    _want="$2"
    while [ "$#" -ge 5 ]; do
        _t="$1"
        _l=$(( $2 * 16777216 + $3 * 65536 + $4 * 256 + $5 ))
        shift 5
        _v=""
        _j=0
        while [ "$_j" -lt "$_l" ] && [ "$#" -ge 1 ]; do _v="$_v $1"; shift; _j=$(( _j + 1 )); done
        if [ "$_t" = "$_want" ] && [ -z "$SUB_VAL" ]; then SUB_VAL="$_v"; fi
    done
}
sub_val_str() { [ -n "$SUB_VAL" ] && dec_to_text "$SUB_VAL"; }
sub_val_u32() { set -- $SUB_VAL; [ "$#" -ge 4 ] && printf '%s' "$(( $1 * 16777216 + $2 * 65536 + $3 * 256 + $4 ))"; }
sub_val_u8() { set -- $SUB_VAL; [ "$#" -ge 1 ] && printf '%s' "$1"; }

# ==================== §11.2 输入校验 ====================

valid_path() {  # $1=path → 0 合法 / 1 非法（非空、≤4096、无换行/CR/NUL）
    _p="$1"
    [ -n "$_p" ] || return 1
    [ "${#_p}" -le 4096 ] || return 1
    case "$_p" in
        *'
'*) return 1 ;;
    esac
    case "$_p" in
        *"$(printf '\015')"*) return 1 ;;
    esac
    return 0
}

# 参数错误响应（同 msg_type，OK=0 + ERROR 文本），不执行操作
send_err() {  # $1=type $2=msg_id $3=错误文本
    fb_reset
    fb_add_u8 "$TAG_OK" 0
    fb_add_str "$TAG_ERROR" "$3"
    send_frame "$1" "$2"
}

# ==================== stat/hash 抽象 ====================

stat_size() {
    if [ "$STAT_STYLE" = "gnu" ]; then stat -c '%s' "$1" 2>/dev/null
    elif [ "$STAT_STYLE" = "bsd" ]; then stat -f '%z' "$1" 2>/dev/null
    else wc -c < "$1" 2>/dev/null | tr -d ' '; fi
}
stat_mtime() {
    if [ "$STAT_STYLE" = "gnu" ]; then stat -c '%Y' "$1" 2>/dev/null
    elif [ "$STAT_STYLE" = "bsd" ]; then stat -f '%m' "$1" 2>/dev/null
    else printf '0'; fi
}
stat_mode() {
    if [ "$STAT_STYLE" = "gnu" ]; then stat -c '%a' "$1" 2>/dev/null
    elif [ "$STAT_STYLE" = "bsd" ]; then stat -f '%Lp' "$1" 2>/dev/null
    else printf '0'; fi
}
hash_file() {  # $1=path → 64-hex（无 sha256 工具则空）
    [ "$HAVE_SHA256" = "1" ] || return 0
    if [ "$SHA256_KIND" = "sum" ]; then $SHA256 "$1" 2>/dev/null | cut -d' ' -f1
    else $SHA256 "$1" 2>/dev/null | sed 's/^.*= //'; fi
}

# ==================== 消息处理 ====================

on_hello() { :; }   # client HELLO：agent 已在启动时主动发过，无需响应

on_ping() {
    _n=$(field_u32 "$TAG_NONCE")
    fb_reset
    fb_add_u32 "$TAG_NONCE" "${_n:-0}"
    send_frame "$MSG_PONG" "$F_MSGID"
}

on_stat() {
    _p=$(field_str "$TAG_PATH")
    if ! valid_path "$_p"; then send_err "$MSG_STAT" "$F_MSGID" "bad path"; return; fi
    if [ ! -e "$_p" ]; then send_err "$MSG_STAT" "$F_MSGID" "not found"; return; fi
    fb_reset
    fb_add_u64 "$TAG_SIZE" "$(stat_size "$_p")"
    fb_add_u64 "$TAG_MTIME" "$(stat_mtime "$_p")"
    fb_add_u32 "$TAG_MODE" "$(stat_mode "$_p")"
    send_frame "$MSG_STAT" "$F_MSGID"
}

on_hash() {
    _p=$(field_str "$TAG_PATH")
    if ! valid_path "$_p"; then send_err "$MSG_HASH" "$F_MSGID" "bad path"; return; fi
    if [ ! -f "$_p" ]; then send_err "$MSG_HASH" "$F_MSGID" "not a file"; return; fi
    _h=$(hash_file "$_p")
    fb_reset
    if [ -n "$_h" ]; then
        fb_add_str "$TAG_HASH" "$_h"
    else
        # 降级：无 sha256 工具 → size + mtime（client 侧 size_mtime 模式）
        fb_add_u64 "$TAG_SIZE" "$(stat_size "$_p")"
        fb_add_u64 "$TAG_MTIME" "$(stat_mtime "$_p")"
    fi
    send_frame "$MSG_HASH" "$F_MSGID"
}

# §7 扩展：只读目录用量。du -sk 递归字节（1024B 块 ×1024）+ find 后代计数；工具缺失则该项降级为 0。
#   复用既有 tag：PATH(入)/OK/SIZE(bytes)/COUNT(entries)，无需新增 tag。
on_dir_usage() {
    _p=$(field_str "$TAG_PATH")
    if ! valid_path "$_p"; then send_err "$MSG_DIR_USAGE" "$F_MSGID" "bad path"; return; fi
    if [ ! -d "$_p" ]; then send_err "$MSG_DIR_USAGE" "$F_MSGID" "not a directory"; return; fi
    # du -sk 首字段为 KB（GNU/busybox 均支持 -s -k）；set -- 按 IFS 拆分，兼容 tab/空格分隔
    _kb=$(du -sk "$_p" 2>/dev/null | head -1)
    set -- $_kb
    _kb="$1"
    case "$_kb" in (*[!0-9]*|'') _kb=0 ;; esac
    _sz=$(( _kb * 1024 ))
    # find 列出自身+后代，减 1 得后代数（不依赖 GNU 的 -mindepth）
    _n=0
    if [ "$HAVE_FIND" = "1" ]; then
        _n=$(find "$_p" 2>/dev/null | wc -l | tr -d '[:space:]')
        case "$_n" in (*[!0-9]*|'') _n=0 ;; esac
        [ "$_n" -gt 0 ] && _n=$(( _n - 1 ))
    fi
    fb_reset
    fb_add_u8 "$TAG_OK" 1
    fb_add_u64 "$TAG_SIZE" "$_sz"
    fb_add_u32 "$TAG_COUNT" "$_n"
    send_frame "$MSG_DIR_USAGE" "$F_MSGID"
}

# 目录清单（LIST / SYNC_MANIFEST 同构）：find + stat，逐项 ENTRY 子 TLV
emit_listing() {  # $1=type $2=msg_id $3=path $4=depth
    _ty="$1"; _mid="$2"; _base="$3"; _depth="$4"
    fb_reset
    if [ "$HAVE_FIND" = "1" ] && [ -d "$_base" ]; then
        [ "$_depth" -le 0 ] && _depth=1
        _tmp="$AGENT_DIR/.list.$$"
        find "$_base" -mindepth 1 -maxdepth "$_depth" > "$_tmp" 2>/dev/null
        while IFS= read -r _f; do
            [ -n "$_f" ] || continue
            _rel="${_f#$_base/}"
            valid_path "$_rel" || continue
            sub_reset
            sub_add_str "$TAG_NAME" "$_rel"
            if [ -d "$_f" ]; then
                sub_add_u8 "$TAG_IS_DIR" 1
                sub_add_u64 "$TAG_SIZE" 0
                sub_add_u64 "$TAG_MTIME" 0
            else
                sub_add_u8 "$TAG_IS_DIR" 0
                sub_add_u64 "$TAG_SIZE" "$(stat_size "$_f")"
                sub_add_u64 "$TAG_MTIME" "$(stat_mtime "$_f")"
            fi
            fb_add_sub "$TAG_ENTRY" "$SUB"
        done < "$_tmp"
        rm -f "$_tmp"
    fi
    fb_add_u8 "$TAG_DONE" 1
    send_frame "$_ty" "$_mid"
}

on_list() {
    _p=$(field_str "$TAG_PATH")
    _d=$(field_u8 "$TAG_DEPTH")
    if ! valid_path "$_p"; then send_err "$MSG_LIST" "$F_MSGID" "bad path"; return; fi
    emit_listing "$MSG_LIST" "$F_MSGID" "$_p" "${_d:-1}"
}

on_sync_manifest() {
    _p=$(field_str "$TAG_PATH")
    _d=$(field_u8 "$TAG_DEPTH")
    if ! valid_path "$_p"; then send_err "$MSG_SYNC_MANIFEST" "$F_MSGID" "bad path"; return; fi
    emit_listing "$MSG_SYNC_MANIFEST" "$F_MSGID" "$_p" "${_d:-1}"
}

on_read_chunk() {
    _p=$(field_str "$TAG_PATH")
    _off=$(field_u64 "$TAG_OFFSET")
    _len=$(field_u32 "$TAG_LEN")
    if ! valid_path "$_p"; then send_err "$MSG_READ_CHUNK" "$F_MSGID" "bad path"; return; fi
    [ -f "$_p" ] || { send_err "$MSG_READ_CHUNK" "$F_MSGID" "not a file"; return; }
    _off="${_off:-0}"; _len="${_len:-0}"
    [ "$_len" -gt 512 ] && _len=512
    _b64=$(dd if="$_p" bs=1 skip="$_off" count="$_len" 2>/dev/null | $BASE64_ENC | tr -d '\n')
    fb_reset
    fb_add_str "$TAG_DATA" "$_b64"
    send_frame "$MSG_READ_CHUNK" "$F_MSGID"
}

on_write_chunk() {
    _p=$(field_str "$TAG_PATH")
    _off=$(field_u64 "$TAG_OFFSET")
    _tr=$(field_u8 "$TAG_TRUNCATE")
    _d=$(field_dec "$TAG_DATA")
    if ! valid_path "$_p"; then send_err "$MSG_WRITE_CHUNK" "$F_MSGID" "bad path"; return; fi
    _b64=""; [ -n "$_d" ] && _b64=$(dec_to_text "$_d")
    _off="${_off:-0}"
    _tmpc="$AGENT_DIR/.wc.$$"
    printf '%s' "$_b64" | $BASE64_DEC > "$_tmpc" 2>/dev/null
    if [ "$_tr" = "1" ] && [ "$_off" = "0" ]; then
        cat "$_tmpc" > "$_p" 2>/dev/null
    elif [ "$_off" = "0" ]; then
        cat "$_tmpc" >> "$_p" 2>/dev/null
    else
        dd if="$_tmpc" of="$_p" bs=1 seek="$_off" conv=notrunc 2>/dev/null
    fi
    _rc=$?
    rm -f "$_tmpc"
    fb_reset
    if [ "$_rc" = "0" ]; then fb_add_u8 "$TAG_OK" 1; else fb_add_u8 "$TAG_OK" 0; fb_add_str "$TAG_ERROR" "write failed"; fi
    send_frame "$MSG_WRITE_CHUNK" "$F_MSGID"
}

# ---- §8 任务族 ----

on_task_start() {
    _c=$(field_str "$TAG_CMD")
    _a=$(field_dec "$TAG_ARGS")
    [ -n "$_c" ] || { send_err "$MSG_TASK_START" "$F_MSGID" "empty cmd"; return; }
    mkdir -p "$TASK_DIR" 2>/dev/null
    # 解析 args 子 TLV（多个 TAG_ARGV 文本）→ 空格拼接（v1：任务由用户在面板发起，等同手敲）
    _argline=""
    if [ -n "$_a" ]; then
        set -- $_a
        while [ "$#" -ge 5 ]; do
            _t="$1"; _l=$(( $2 * 16777216 + $3 * 65536 + $4 * 256 + $5 )); shift 5
            _v=""; _j=0
            while [ "$_j" -lt "$_l" ] && [ "$#" -ge 1 ]; do _v="$_v $1"; shift; _j=$(( _j + 1 )); done
            if [ "$_t" = "$TAG_ARGV" ]; then _argline="$_argline $(dec_to_text "$_v")"; fi
        done
    fi
    # 完整命令行（cmd + 空格拼接的 args；v1「等同手敲」简化）
    _full="$_c$_argline"
    # 包裹器：自身 $$ 即任务 pid，写 pidfile/cmd/log/exit（不依赖 wait，跨 fork 安全）。
    #   nohup exec 语义 → $! == 包裹器 $$；位置参：$0=占位 $1=TASK_DIR $2=命令行。
    nohup sh -c '
        _d="$1"; _cmd="$2"
        _me=$$
        printf "%s\n" "$_me" > "$_d/$_me.pid"
        printf "%s\n" "$_cmd" > "$_d/$_me.cmd"
        sh -c "$_cmd" > "$_d/$_me.log" 2>&1
        printf "%s\n" "$?" > "$_d/$_me.exit"
    ' agent "$TASK_DIR" "$_full" > /dev/null 2>&1 &
    _pid=$!
    fb_reset
    fb_add_u32 "$TAG_PID" "$_pid"
    send_frame "$MSG_TASK_START" "$F_MSGID"
}

on_task_list() {
    fb_reset
    for _pf in "$TASK_DIR"/*.pid; do
        [ -e "$_pf" ] || continue
        _pid=$(basename "$_pf" .pid)
        case "$_pid" in (*[!0-9]*|'') continue ;; esac
        _st=1
        [ -f "$TASK_DIR/$_pid.exit" ] && _st=0
        _cmd=""
        [ -f "$TASK_DIR/$_pid.cmd" ] && _cmd=$(cat "$TASK_DIR/$_pid.cmd" 2>/dev/null)
        sub_reset
        sub_add_u32 "$TAG_PID" "$_pid"
        sub_add_str "$TAG_CMD" "$_cmd"
        sub_add_u8 "$TAG_STATE" "$_st"
        fb_add_sub "$TAG_ENTRY" "$SUB"
    done
    fb_add_u8 "$TAG_DONE" 1
    send_frame "$MSG_TASK_LIST" "$F_MSGID"
}

on_task_log() {
    _pid=$(field_u32 "$TAG_PID")
    _since=$(field_u64 "$TAG_SINCE")
    case "$_pid" in (*[!0-9]*|'') send_err "$MSG_TASK_LOG" "$F_MSGID" "bad pid"; return ;; esac
    _since="${_since:-0}"
    _log="$TASK_DIR/$_pid.log"
    _b64=""
    if [ -f "$_log" ]; then
        _b64=$(tail -c "+$(( _since + 1 ))" "$_log" 2>/dev/null | $BASE64_ENC | tr -d '\n')
    fi
    fb_reset
    fb_add_u32 "$TAG_PID" "$_pid"
    fb_add_str "$TAG_LINES" "$_b64"
    send_frame "$MSG_TASK_LOG" "$F_MSGID"
}

on_task_stop() {
    _pid=$(field_u32 "$TAG_PID")
    _g=$(field_u8 "$TAG_GRACEFUL")
    case "$_pid" in (*[!0-9]*|'') send_err "$MSG_TASK_STOP" "$F_MSGID" "bad pid"; return ;; esac
    # §8.3：仅允许终止 pidfile 登记的 PID
    if [ ! -f "$TASK_DIR/$_pid.pid" ]; then send_err "$MSG_TASK_STOP" "$F_MSGID" "unregistered pid"; return; fi
    if [ "${_g:-1}" = "0" ]; then kill -9 "$_pid" 2>/dev/null; else kill "$_pid" 2>/dev/null; fi
    _rc=$?
    rm -f "$TASK_DIR/$_pid.pid"
    fb_reset
    if [ "$_rc" = "0" ]; then fb_add_u8 "$TAG_OK" 1; else fb_add_u8 "$TAG_OK" 0; fi
    send_frame "$MSG_TASK_STOP" "$F_MSGID"
}

# ---- §10 RPC 白名单 ----

rpc_run() {  # $1..=命令；输出（含 stderr）→ 全局 RPC_B64 + RPC_EC
    _t="$AGENT_DIR/.rpc.$$"
    "$@" > "$_t" 2>&1
    RPC_EC=$?
    RPC_B64=$($BASE64_ENC < "$_t" | tr -d '\n')
    rm -f "$_t"
}
rpc_sh() {  # $1=shell 片段
    _t="$AGENT_DIR/.rpc.$$"
    sh -c "$1" > "$_t" 2>&1
    RPC_EC=$?
    RPC_B64=$($BASE64_ENC < "$_t" | tr -d '\n')
    rm -f "$_t"
}

on_rpc() {
    _id=$(field_u8 "$TAG_CMD_ID")
    _av=$(field_dec "$TAG_ARGV")
    _a0=""
    if [ -n "$_av" ]; then
        sub_field "$_av" "$TAG_ARGV"
        _a0=$(sub_val_str)
    fi
    RPC_EC=0; RPC_B64=""
    case "$_id" in
        1) rpc_sh 'uname -a; echo; uptime' ;;
        2) if [ -n "$_a0" ]; then rpc_sh "df -P '$_a0'"; else rpc_sh 'df -P'; fi ;;
        3) rpc_sh 'free -m 2>/dev/null || cat /proc/meminfo' ;;
        4) rpc_sh 'netstat -tlnp 2>/dev/null || ss -tlnp 2>/dev/null || echo "no netstat/ss"' ;;
        5) rpc_sh 'ps aux 2>/dev/null | head -n 20 || ps -ef | head -n 20' ;;
        6) if ! valid_path "$_a0"; then RPC_EC=1; RPC_B64=$(printf '%s' "bad path" | $BASE64_ENC | tr -d '\n')
           elif [ -d "$_a0" ]; then RPC_EC=1; RPC_B64=$(printf '%s' "is a directory" | $BASE64_ENC | tr -d '\n')
           else rm -f -- "$_a0"; RPC_EC=$?; RPC_B64=$(printf '%s' "deleted" | $BASE64_ENC | tr -d '\n'); fi ;;
        *) RPC_EC=1; RPC_B64=$(printf '%s' "unknown cmd_id" | $BASE64_ENC | tr -d '\n') ;;
    esac
    fb_reset
    fb_add_u32 "$TAG_CODE" "$RPC_EC"
    fb_add_str "$TAG_STDOUT" "$RPC_B64"
    send_frame "$MSG_RPC" "$F_MSGID"
}

on_sync_apply() {
    _op=$(field_u8 "$TAG_OP")
    _p=$(field_str "$TAG_PATH")
    if ! valid_path "$_p"; then send_err "$MSG_SYNC_APPLY" "$F_MSGID" "bad path"; return; fi
    fb_reset
    if [ "${_op:-0}" = "1" ]; then
        if [ -d "$_p" ]; then
            fb_add_u8 "$TAG_OK" 0; fb_add_str "$TAG_ERROR" "is a directory"
        else
            rm -f -- "$_p"; _rc=$?
            if [ "$_rc" = "0" ]; then fb_add_u8 "$TAG_OK" 1; else fb_add_u8 "$TAG_OK" 0; fb_add_str "$TAG_ERROR" "delete failed"; fi
        fi
    else
        fb_add_u8 "$TAG_OK" 0; fb_add_str "$TAG_ERROR" "unsupported op"
    fi
    send_frame "$MSG_SYNC_APPLY" "$F_MSGID"
}

on_sync_diff() {  # §7：v1 client 单方计算，agent 仅回执（记日志）
    fb_reset
    fb_add_u8 "$TAG_OK" 1
    send_frame "$MSG_SYNC_DIFF" "$F_MSGID"
}

on_unknown() {
    send_err "$F_TYPE" "$F_MSGID" "unknown msg_type"
}

handle_frame() {  # $1=十进制字节文本
    parse_frame "$1"
    case "$F_TYPE" in
        1) on_hello ;;
        2) : ;;
        3) on_ping ;;
        5) on_stat ;;
        6) on_hash ;;
        7) on_list ;;
        8) on_read_chunk ;;
        9) on_write_chunk ;;
        10) on_task_start ;;
        11) on_task_list ;;
        13) on_task_log ;;
        14) on_task_stop ;;
        15) on_rpc ;;
        16) on_sync_manifest ;;
        17) on_sync_diff ;;
        18) on_sync_apply ;;
        20) on_dir_usage ;;
        *) on_unknown ;;
    esac
}

# ==================== §6 信封接收（分片重组）====================

assemble_frame() {  # $1=fid $2=total → 十进制字节文本
    _b64=""
    _i=0
    while [ "$_i" -lt "$2" ]; do
        eval "_seg=\${PART_$1_$_i:-}"
        _b64="$_b64$_seg"
        _i=$(( _i + 1 ))
    done
    b64_to_dec "$_b64"
}

unset_parts() {  # $1=fid $2=total
    _i=0
    while [ "$_i" -lt "$2" ]; do
        eval "unset PART_$1_$_i"
        _i=$(( _i + 1 ))
    done
    eval "unset GOT_$1"
}

handle_line() {  # $1=原始行
    case "$1" in
        F\ *) : ;;
        *) return 0 ;;   # 非 F 行首字母容错跳过（§6.4）
    esac
    set -- $1
    [ "$1" = "F" ] || return 0
    _fid="$2"; _part="$3"; _total="$4"; _chunk="$5"
    case "$_fid" in (*[!0-9]*|'') PROTO_ERR=1; return 0 ;; esac
    case "$_part" in (*[!0-9]*|'') PROTO_ERR=1; return 0 ;; esac
    case "$_total" in (*[!0-9]*|'') PROTO_ERR=1; return 0 ;; esac
    [ "$_total" -ge 1 ] || { PROTO_ERR=1; return 0; }
    [ "$_total" -le 4096 ] || { PROTO_ERR=1; return 0; }
    [ "$_part" -lt "$_total" ] || { PROTO_ERR=1; return 0; }
    [ "${#_chunk}" -le 1024 ] || { PROTO_ERR=1; return 0; }
    eval "_ex=\${PART_${_fid}_${_part}:-__U__}"
    if [ "$_ex" = "__U__" ]; then
        eval "PART_${_fid}_${_part}=\$_chunk"
        eval "GOT_${_fid}=\$(( \${GOT_${_fid}:-0} + 1 ))"
    fi
    eval "_got=\${GOT_${_fid}:-0}"
    if [ "$_got" -ge "$_total" ]; then
        _bytes=$(assemble_frame "$_fid" "$_total")
        unset_parts "$_fid" "$_total"
        handle_frame "$_bytes"
    fi
}

# ==================== 轮询子进程（§8.1：2s 探活 + NTF 推送）====================

poll_loop() {
    SEND_FID=1000000   # 与主循环响应帧号段隔离
    while :; do
        for _pf in "$TASK_DIR"/*.pid; do
            [ -e "$_pf" ] || continue
            _pid=$(basename "$_pf" .pid)
            case "$_pid" in (*[!0-9]*|'') continue ;; esac
            _nf="$TASK_DIR/$_pid.ntf"
            [ -f "$_nf" ] && continue
            _exitf="$TASK_DIR/$_pid.exit"
            _ec=""
            if [ -f "$_exitf" ]; then
                _ec=$(cat "$_exitf" 2>/dev/null)
            elif ! kill -0 "$_pid" 2>/dev/null; then
                _ec="-1"
            fi
            if [ -n "$_ec" ]; then
                # 收割残留 exit code（数字）→ NTF(TASK_STATUS)
                case "$_ec" in (*[!0-9-]*|'') _ec="-1" ;; esac
                sub_reset
                sub_add_u32 "$TAG_PID" "$_pid"
                sub_add_u8 "$TAG_STATE" 0
                sub_add_u32 "$TAG_EXIT_CODE" "$_ec"
                fb_reset
                fb_add_sub "$TAG_ENTRY" "$SUB"
                send_frame "$MSG_NTF" 0
                printf '1\n' > "$_nf"
            fi
        done
        sleep 2
    done
}

# ==================== 启动 / 主循环 / 退出 ====================

send_agent_hello() {
    sub_reset
    [ -n "$BASE64_ENC" ] && sub_add_str "$TAG_NAME" "base64"
    [ "$HAVE_SHA256" = "1" ] && sub_add_str "$TAG_NAME" "sha256"
    [ "$STAT_STYLE" != "none" ] && sub_add_str "$TAG_NAME" "stat_$STAT_STYLE"
    [ "$HAVE_FIND" = "1" ] && sub_add_str "$TAG_NAME" "find"
    # 功能族 caps（§7.2）：本 agent 恒支持三族，静态广播；client 据此 gate 面板可见性
    sub_add_str "$TAG_NAME" "sync"
    sub_add_str "$TAG_NAME" "task"
    sub_add_str "$TAG_NAME" "rpc"
    # RPC 命令 caps（§10.1）：与 on_rpc 的 case 白名单一一对应，client 据此过滤命令菜单
    sub_add_str "$TAG_NAME" "rpc.sys_info"
    sub_add_str "$TAG_NAME" "rpc.disk_usage"
    sub_add_str "$TAG_NAME" "rpc.mem_usage"
    sub_add_str "$TAG_NAME" "rpc.net_listen"
    sub_add_str "$TAG_NAME" "rpc.process_top"
    sub_add_str "$TAG_NAME" "rpc.file_delete"
    fb_reset
    fb_add_u8 "$TAG_PROTO_VER" "$PROTO_VERSION"
    fb_add_str "$TAG_AGENT_VER" "$AGENT_VERSION"
    fb_add_sub "$TAG_CAPS" "$SUB"
    send_frame "$MSG_HELLO" 0
}

cleanup() {
    [ -n "$POLL_PID" ] && kill "$POLL_PID" 2>/dev/null
    rm -f "$AGENT_DIR"/.list.$$ "$AGENT_DIR"/.wc.$$ "$AGENT_DIR"/.rpc.$$ 2>/dev/null
}

main() {
    detect_tools
    if [ -z "$BASE64_ENC" ] || [ -z "$BASE64_DEC" ]; then
        # 无 base64：无法通信（client 侧 HELLO 超时 → ABSENT 降级，§12.2）
        exit 1
    fi
    mkdir -p "$TASK_DIR" 2>/dev/null
    send_agent_hello
    poll_loop &
    POLL_PID=$!
    trap 'cleanup; exit 0' HUP TERM INT
    while IFS= read -r line; do
        handle_line "$line"
        if [ "$PROTO_ERR" = "1" ]; then
            # 信封协议违规（§6.4/§13）→ 断开会话
            cleanup
            exit 1
        fi
    done
    # stdin EOF（channel 关闭/连接断开）→ 仅清理自身；用户任务不杀（§3.1/§8.2）
    cleanup
    exit 0
}

main "$@"
