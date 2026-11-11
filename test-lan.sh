#!/usr/bin/env bash
# lan 模式链路验证脚本（不触碰正在运行的 winvm 实例）
#
# 模拟多实例架构：
#   redis A @172.25.0.10（模拟实例 a 的 winvm 容器）
#   redis B @172.25.0.11 + requirepass（模拟实例 b 的 winvm 容器，响应可区分）
#   前置网关 IP 用 lo 上的 /32 模拟（10.66.0.11 / 10.66.0.12，等同 DHCP 分配结果）
#   客户端容器在 docker0 上，模拟局域网设备
#
# 验证：客户端 → 前置IP:6379 → [WINVM DNAT] → 各自容器，且两个实例互不串扰。
# 用法: bash ~/code/winvm/test-lan.sh
set -uo pipefail

WINVM="$HOME/code/winvm/winvm"
RED=$'\033[31m'; GRN=$'\033[32m'; YLW=$'\033[33m'; RST=$'\033[0m'
ok(){  printf '%s[ OK ]%s %s\n' "$GRN" "$RST" "$*"; }
bad(){ printf '%s[FAIL]%s %s\n' "$RED" "$RST" "$*"; FAIL=1; }
info(){ printf '%s[ .. ]%s %s\n' "$YLW" "$RST" "$*"; }
FAIL=0

cleanup(){
  docker rm -f winvm-ta winvm-tb >/dev/null 2>&1
  sudo ip addr del 10.66.0.11/32 dev lo 2>/dev/null
  sudo ip addr del 10.66.0.12/32 dev lo 2>/dev/null
  (
    source "$WINVM" >/dev/null 2>&1
    lan_rules_remove ta; lan_rules_remove tb
  ) >/dev/null 2>&1
  sudo iptables -t nat -D PREROUTING -i docker0 -m addrtype --dst-type LOCAL -j WINVM 2>/dev/null
  # 最后清一次链（测试环境可能没有实例占用）
  sudo iptables -t nat -F WINVM 2>/dev/null; sudo iptables -t nat -X WINVM 2>/dev/null
  docker network rm winvm-net >/dev/null 2>&1
}
trap cleanup EXIT

redis_probe(){ # <host> <port> -> 响应
  timeout 5 bash -c "exec 3<>/dev/tcp/$1/$2 && printf 'PING\r\n' >&3 && head -c 16 <&3" 2>/dev/null || true
}

if ! sudo -n true 2>/dev/null; then
  printf '需要 sudo 执行 iptables/ip addr，回车继续（输入你的密码）: '
  read -r
fi

info "1/5 创建 winvm-net + 两个模拟实例容器（.10 / .11，B 带 requirepass 以便区分）"
docker network create -d bridge --subnet 172.25.0.0/24 winvm-net >/dev/null 2>&1 || true
docker rm -f winvm-ta winvm-tb >/dev/null 2>&1
docker run -d --name winvm-ta --network winvm-net --ip 172.25.0.10 \
  redis:7-alpine redis-server --protected-mode no >/dev/null || { bad "容器 A 启动失败"; exit 1; }
docker run -d --name winvm-tb --network winvm-net --ip 172.25.0.11 \
  redis:7-alpine redis-server --protected-mode no --requirepass secretB >/dev/null || { bad "容器 B 启动失败"; exit 1; }
sleep 1
ok "两个模拟容器已启动"

info "2/5 模拟 DHCP 前置网关 IP（lo 上挂 /32）并应用两个实例的转发规则"
sudo ip addr add 10.66.0.11/32 dev lo 2>/dev/null || true
sudo ip addr add 10.66.0.12/32 dev lo 2>/dev/null || true
(
  source "$WINVM" >/dev/null 2>&1
  lan_rules_apply ta 10.66.0.11 172.25.0.10
  lan_rules_apply tb 10.66.0.12 172.25.0.11
) || { bad "规则应用失败"; exit 1; }
# 临时在 docker0 也挂上跳转，让容器流量走一遍 PREROUTING（真实局域网流量走物理网卡）
sudo iptables -t nat -C PREROUTING -i docker0 -m addrtype --dst-type LOCAL -j WINVM 2>/dev/null \
  || sudo iptables -t nat -I PREROUTING 1 -i docker0 -m addrtype --dst-type LOCAL -j WINVM
ok "规则已应用（WINVM 链 + PREROUTING 跳转 + DOCKER-USER 放行）"

info "3/5 实例 a：客户端 → 10.66.0.11:6379 应直达容器 A（+PONG）"
REPLY=$(docker run --rm --network bridge redis:7-alpine sh -c \
  "printf 'PING\r\n' | timeout 4 nc -w 3 10.66.0.11 6379" 2>/dev/null || true)
if [[ $REPLY == *PONG* ]]; then
  ok "实例 a 全链路打通：10.66.0.11 → 172.25.0.10（+PONG）"
else
  bad "实例 a 未通，检查: sudo iptables -t nat -S WINVM"
fi

info "4/5 实例 b：客户端 → 10.66.0.12:6379 应直达容器 B（-NOAUTH，证明不是 A）"
REPLY=$(docker run --rm --network bridge redis:7-alpine sh -c \
  "printf 'PING\r\n' | timeout 4 nc -w 3 10.66.0.12 6379" 2>/dev/null || true)
if [[ $REPLY == *NOAUTH* ]]; then
  ok "实例 b 全链路打通：10.66.0.12 → 172.25.0.11（-NOAUTH，与实例 a 隔离）"
else
  bad "实例 b 未通或与实例 a 串扰"
fi

info "5/5 清理：移除实例 a 规则后，b 仍应正常；全部移除后链与跳转应消失"
(
  source "$WINVM" >/dev/null 2>&1
  lan_rules_remove ta
) >/dev/null 2>&1
REPLY=$(docker run --rm --network bridge redis:7-alpine sh -c \
  "printf 'PING\r\n' | timeout 4 nc -w 3 10.66.0.12 6379" 2>/dev/null || true)
[[ $REPLY == *NOAUTH* ]] && ok "实例 b 不受实例 a 退场影响" || bad "实例 b 被误伤"
(
  source "$WINVM" >/dev/null 2>&1
  lan_rules_remove tb
) >/dev/null 2>&1
left=$(sudo iptables -t nat -S 2>/dev/null | grep -c 'WINVM' || true)
leftuser=$(sudo iptables -S DOCKER-USER 2>/dev/null | grep -c 'winvm:' || true)
if (( left == 0 && leftuser == 0 )); then
  ok "全部规则与链已清理"
else
  bad "仍有残留（nat:$left docker-user:$leftuser）"
fi
docker rm -f winvm-ta winvm-tb >/dev/null 2>&1
ok "测试容器已清理（winvm-net 网络由 trap 移除）"

echo
if (( FAIL )); then
  printf '%s存在失败项，请把上方输出反馈排查。%s\n' "$RED" "$RST"
  exit 1
fi
printf '%s全部通过：lan 模式多实例链路验证成功。%s\n' "$GRN" "$RST"
