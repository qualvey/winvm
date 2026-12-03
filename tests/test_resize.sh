#!/usr/bin/env bash
# 单测：winvm resize 数据盘扩容（不依赖真实虚拟机，使用临时 WINVM_DIR）
# 用法: bash tests/test_resize.sh
set -uo pipefail

WINVM="$(cd "$(dirname "$0")/.." && pwd)/winvm"
RED=$'\033[31m'; GRN=$'\033[32m'; YLW=$'\033[33m'; RST=$'\033[0m'
FAIL=0
ok(){ printf '%s[ OK ]%s %s\n' "$GRN" "$RST" "$*"; }
bad(){ printf '%s[FAIL]%s %s\n' "$RED" "$RST" "$*"; FAIL=1; }
info(){ printf '%s[ .. ]%s %s\n' "$YLW" "$RST" "$*"; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/winvm-resize-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

# 造一个假实例（nat 模式，1G raw 稀疏盘）
make_instance() {
  local name="$1" disk="${2:-1G}" with_disk="${3:-yes}" mode="${4:-nat}"
  mkdir -p "$TMP/instances/$name/storage"
  cat >"$TMP/instances/$name/meta.env" <<EOF
NAME=$name
RAM=4G
CORES=2
DISK=$disk
USER=docker
PASS=admin
TZ=UTC
MODE=$mode
WEB_PORT=8006
RDP_PORT=3389
CTR_IP=172.25.0.10
EOF
  if [[ $with_disk == yes ]]; then
    truncate -s "$disk" "$TMP/instances/$name/storage/data.img"
  fi
}
run(){ WINVM_DIR="$TMP" "$WINVM" "$@" 2>&1; }
img_size(){ stat -c %s "$TMP/instances/$1/storage/data.img"; }

info "1/12 绝对容量扩容 1G -> 2G"
make_instance t1 1G
out=$(run resize t1 2G) || bad "命令失败: $out"
[[ $(img_size t1) -eq $((2 * 1024 ** 3)) ]] && ok "镜像已扩到 2G" || bad "镜像大小不对: $(img_size t1)"
grep -qx 'DISK=2G' "$TMP/instances/t1/meta.env" && ok "meta 已更新" || bad "meta 未更新"
grep -q 'DISK_SIZE: "2G"' "$TMP/instances/t1/compose.yml" && ok "compose 已更新" || bad "compose 未更新"
grep -qx 'CTR_IP=172.25.0.10' "$TMP/instances/t1/meta.env" && ok "CTR_IP 未被覆盖" || bad "CTR_IP 丢失"

info "2/12 相对扩容 +1G"
out=$(run resize t1 +1G) || bad "命令失败: $out"
[[ $(img_size t1) -eq $((3 * 1024 ** 3)) ]] && ok "镜像已扩到 3G" || bad "镜像大小不对: $(img_size t1)"

info "3/12 相同容量应幂等"
out=$(run resize t1 3G) || bad "命令失败: $out"
[[ $out == *"无需扩容"* ]] && ok "提示无需扩容" || bad "输出异常: $out"

info "4/12 缩容必须拒绝"
out=$(run resize t1 1G); rc=$?
(( rc != 0 )) && [[ $out == *"不支持缩容"* ]] && ok "已拒绝缩容" || bad "未拒绝缩容: rc=$rc out=$out"
[[ $(img_size t1) -eq $((3 * 1024 ** 3)) ]] && ok "镜像未被改动" || bad "镜像被改动"

info "5/12 非法容量必须拒绝"
out=$(run resize t1 abc); rc=$?
(( rc != 0 )) && [[ $out == *"无法解析容量"* ]] && ok "已拒绝非法容量" || bad "未拒绝: rc=$rc out=$out"

info "6/12 未创建磁盘的实例只改配置"
make_instance t2 64G no
out=$(run resize t2 96G) || bad "命令失败: $out"
grep -qx 'DISK=96G' "$TMP/instances/t2/meta.env" && ok "meta 已设为 96G" || bad "meta 未更新"
grep -q 'DISK_SIZE: "96G"' "$TMP/instances/t2/compose.yml" && ok "compose 已设为 96G" || bad "compose 未更新"
[[ ! -e $TMP/instances/t2/storage/data.img ]] && ok "未提前创建磁盘" || bad "不应创建磁盘"

info "7/12 运行中的实例必须拒绝（模拟 docker ps 输出）"
mkdir -p "$TMP/bin"
cat >"$TMP/bin/docker" <<'EOF'
#!/usr/bin/env bash
if [[ $1 == ps ]]; then printf 'other\nwinvm-t1\n'; exit 0; fi
exit 1
EOF
chmod +x "$TMP/bin/docker"
out=$(PATH="$TMP/bin:$PATH" WINVM_DIR="$TMP" "$WINVM" resize t1 4G 2>&1); rc=$?
(( rc != 0 )) && [[ $out == *"正在运行"* ]] && ok "已拒绝运行中实例" || bad "未拒绝: rc=$rc out=$out"
[[ $(img_size t1) -eq $((3 * 1024 ** 3)) ]] && ok "镜像未被改动" || bad "镜像被改动"
# 清理 mock，避免影响后续测试
rm -rf "$TMP/bin"

info "8/12 0 容量必须拒绝（边界）"
out=$(run resize t1 0G); rc=$?
(( rc != 0 )) && ok "已拒绝 0G" || bad "未拒绝 0G: rc=$rc out=$out"
out=$(run resize t1 0); rc=$?
(( rc != 0 )) && ok "已拒绝 0" || bad "未拒绝 0: rc=$rc out=$out"
[[ $(img_size t1) -eq $((3 * 1024 ** 3)) ]] && ok "镜像未被改动" || bad "镜像被改动"

info "9/12 单位与小数解析（M/GiB/T/小写）"
make_instance t3 1G
out=$(run resize t3 1536M) || bad "1536M 失败: $out"
[[ $(img_size t3) -eq $((1536 * 1024 ** 2)) ]] && ok "1536M -> $(img_size t3)" || bad "1536M 大小不对"
out=$(run resize t3 2GiB) || bad "2GiB 失败: $out"
[[ $(img_size t3) -eq $((2 * 1024 ** 3)) ]] && ok "2GiB 幂等/已是2G" || bad "2GiB 不对"
# 小数扩容 +0.5G
out=$(run resize t3 +512M) || bad "+512M 失败: $out"
[[ $(img_size t3) -eq $(( (2 * 1024 ** 3) + 512 * 1024 ** 2 )) ]] && ok "+512M -> 2.5G" || bad "+512M 后大小不对: $(img_size t3)"
# 清理 t3
rm -rf "$TMP/instances/t3"

info "10/12 docker ps 失败应中止而非放行"
mkdir -p "$TMP/bin-fail"
cat >"$TMP/bin-fail/docker" <<'EOF'
#!/usr/bin/env bash
if [[ $1 == ps ]]; then echo "Cannot connect to the Docker daemon" >&2; exit 1; fi
exit 1
EOF
chmod +x "$TMP/bin-fail/docker"
out=$(PATH="$TMP/bin-fail:$PATH" WINVM_DIR="$TMP" "$WINVM" resize t1 4G 2>&1); rc=$?
(( rc != 0 )) && [[ $out == *"无法查询容器状态"* ]] && ok "docker 失败已中止" || bad "未正确处理 docker 失败: rc=$rc out=$out"
[[ $(img_size t1) -eq $((3 * 1024 ** 3)) ]] && ok "镜像未被改动" || bad "镜像被改动"
rm -rf "$TMP/bin-fail"

info "11/12 lan 模式 CTR_IP 粘性保留"
make_instance tLan 1G yes lan
# 模拟 lan_alloc: 已写入 CTR_IP=172.25.0.10，resize 不应覆盖
out=$(run resize tLan 2G) || bad "lan resize 失败: $out"
grep -qx 'CTR_IP=172.25.0.10' "$TMP/instances/tLan/meta.env" && ok "lan CTR_IP 保留" || bad "lan CTR_IP 丢失"
grep -q 'DISK_SIZE: "2G"' "$TMP/instances/tLan/compose.yml" && ok "lan compose 已更新" || bad "lan compose 未更新"

info "12/12 相对扩容 +0 应拒绝"
out=$(run resize t1 +0G); rc=$?
(( rc != 0 )) && ok "已拒绝 +0G" || bad "未拒绝 +0G: rc=$rc out=$out"

echo
if (( FAIL )); then
  printf '%s结果：有失败项%s\n' "$RED" "$RST"
  exit 1
fi
printf '%s结果：全部通过%s\n' "$GRN" "$RST"
