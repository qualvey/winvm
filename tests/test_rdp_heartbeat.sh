#!/usr/bin/env bash
# 单测：RDP 心跳保活机制
# 用法: bash tests/test_rdp_heartbeat.sh
set -uo pipefail

WINVM="$HOME/code/winvm/winvm"
RED=$'\033[31m'; GRN=$'\033[32m'; YLW=$'\033[33m'; RST=$'\033[0m'
FAIL=0
ok(){ printf '%s[ OK ]%s %s\n' "$GRN" "$RST" "$*"; }
bad(){ printf '%s[FAIL]%s %s\n' "$RED" "$RST" "$*"; FAIL=1; }
info(){ printf '%s[ .. ]%s %s\n' "$YLW" "$RST" "$*"; }

# 加载 winvm 函数（不执行 main case）
# 通过 source 并屏蔽 ensure_dirs 的副作用
set +e
# shellcheck disable=SC1090
source "$WINVM" >/dev/null 2>&1 || true
set -e

# 辅助：调用 winvm_rdp_heartbeat_args 并捕获输出
call_args() {
  # $1: WINVM_HEARTBEAT, $2: WINVM_RDP_ARGS
  WINVM_HEARTBEAT="$1" WINVM_RDP_ARGS="$2" winvm_rdp_heartbeat_args || true
}

info "1/7 默认开启时应包含 +heartbeat +auto-reconnect /network:auto"
out=$(call_args "1" "")
if [[ "$out" == *"+heartbeat"* && "$out" == *"+auto-reconnect"* && "$out" == *"/network:auto"* && "$out" == *"/auto-reconnect-max-retries:20"* ]]; then
  ok "默认心跳参数完整: $out"
else
  bad "默认参数缺失: got '$out'"
fi

info "2/7 未设置环境变量时也应默认开启（依赖 winvm 顶部默认值）"
# 重新 source 以测试默认值，单独子 shell
out2=$(bash -c 'source "'"$WINVM"'" >/dev/null 2>&1; winvm_rdp_heartbeat_args')
if [[ "$out2" == *"+heartbeat"* ]]; then
  ok "默认值生效: $out2"
else
  bad "默认值未生效: got '$out2'"
fi

info "3/7 WINVM_HEARTBEAT=0 应关闭心跳（输出为空）"
out=$(call_args "0" "")
if [[ -z "$out" ]]; then
  ok "WINVM_HEARTBEAT=0 正确关闭"
else
  bad "WINVM_HEARTBEAT=0 应为空，got '$out'"
fi

info "4/7 WINVM_HEARTBEAT=false / no / FALSE 大小写不敏感关闭"
for v in false no FALSE No; do
  out=$(call_args "$v" "")
  if [[ -n "$out" ]]; then bad "WINVM_HEARTBEAT=$v 应为空，got '$out'"; else ok "WINVM_HEARTBEAT=$v 正确关闭"; fi
done

info "5/7 WINVM_RDP_ARGS 追加参数应拼接到输出"
out=$(call_args "1" "/log-level:DEBUG /timeout:30000")
if [[ "$out" == *"/log-level:DEBUG"* && "$out" == *"/timeout:30000"* && "$out" == *"+heartbeat"* ]]; then
  ok "追加参数正确: $out"
else
  bad "追加参数失败: got '$out'"
fi

info "6/7 WINVM_HEARTBEAT=0 时即使有 WINVM_RDP_ARGS 也不应输出（完全禁用）"
out=$(call_args "0" "/log-level:DEBUG")
if [[ -z "$out" ]]; then
  ok "禁用时正确忽略额外参数"
else
  bad "禁用时应为空，got '$out'"
fi

info "7/7 三处 sdl-freerdp 调用均已注入心跳参数"
cnt=$(grep -c 'winvm_rdp_heartbeat_args' "$WINVM" || true)
# 期望 1 定义 + 3 调用 = 4 命中；仅调用应为 3
calls=$(grep -c '\$(winvm_rdp_heartbeat_args)' "$WINVM" || true)
if (( calls == 3 )); then
  ok "三处 RDP 调用均已注入 (calls=$calls)"
else
  bad "注入调用数异常: expected 3, got $calls (total grep=$cnt)"
fi

# 额外检查：确保旧的裸 sdl-freerdp 调用不存在（无心跳）
plain=$(grep 'sdl-freerdp3 /u:' "$WINVM" | grep -v 'winvm_rdp_heartbeat_args' | wc -l || true)
if (( plain == 0 )); then
  ok "无遗漏的裸 sdl-freerdp 调用"
else
  bad "仍有 $plain 处裸 sdl-freerdp 未注入心跳"
  grep 'sdl-freerdp3 /u:' "$WINVM" | grep -v 'winvm_rdp_heartbeat_args' || true
fi

# 检查函数定义存在
if grep -q 'winvm_rdp_heartbeat_args()' "$WINVM"; then
  ok "函数 winvm_rdp_heartbeat_args 已定义"
else
  bad "函数未定义"
fi

# 检查 bash -n 语法
if bash -n "$WINVM"; then
  ok "winvm 语法检查通过"
else
  bad "winvm 语法检查失败"
fi

echo
if (( FAIL )); then
  printf '%s单测存在失败项%s\n' "$RED" "$RST"
  exit 1
fi
printf '%s全部通过：RDP 心跳保活单测成功%s\n' "$GRN" "$RST"
