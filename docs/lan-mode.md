# winvm：lan 模式（多实例 DHCP 前置网关）与黄金镜像工程记录

> 2026-11-04 · 记录从"bridge 模式拿不到 Windows IP"到"多实例、DHCP 前置网关、黄金镜像秒级克隆"的完整设计、踩坑与最终形态。
> 相关代码：`~/code/winvm/winvm`；验证脚本：`~/code/winvm/test-lan.sh`；用户文档：`~/code/winvm/README.md`。

---

## 1. 背景与问题

winvm 基于 dockurr/windows（Docker 容器里跑 KVM + QEMU）管理多个 Windows 11 实例，最初的 **bridge 模式**把容器放进 macvlan，Windows 直接向局域网路由器 DHCP 拿 IP。问题：

- Windows 拿到什么 IP **宿主机无法预知**（路由器分配），只能靠**全网段扫描 8006 端口**（dockurr 的 noVNC 页面指纹 `noVNC|Windows|dockurr|QEMU`）去发现；
- 宿主机访问 macvlan 子网还必须创建 macvlan shim（`winvm-shim`）+ 手工 `/32` 路由，稍配错就会把默认网关导进 shim 导致断网（脚本里有大段防坑注释）；
- 局域网设备只能靠 Windows 自己的真实 IP 访问，IP 一变、所有连接串都得重配。

**用户原始提案**：用一个"桥接层"先 DHCP 拿一个**我们就知道**的地址，再用全量端口映射给内部（后来的关键点是：**这个 DHCP 地址有很多个，可以有很多实例**）。

## 2. 关键调查（设计的依据）

动手前读了 dockurr/windows 的源码（`network.sh` / `install.sh` / `environment.md`）和本机环境，得到决定性结论：

**2.1 dockurr 默认 NAT 模式内部本来就有一套"全端口转发"机制**

- 容器内建内部网桥（`docker`，BRIDGE 变量）+ 自带 dnsmasq 给 guest 分配固定 IP（`IP` 环境变量可以指定静态地址）；
- 用 iptables `QEMU_DNAT` 链把**除 8006/5900 等容器自保留端口外的所有端口 catch-all DNAT 进 guest**；
- FORWARD 链 + FORWARD 的 QEMU_DNAT 放行规则一并由容器内部配置好。

→ "全端口映射进 Windows"这一半 dockurr 已经造好了，我们只需要补"前半段"：**让局域网能够到这个容器，并且地址固定**。

**2.2 `DHCP: "Y"` = macvtap 模式**：Windows 自己上网要 IP，即旧 bridge 模式的来源，URL 里才不得不全网扫描。

**2.3 本机环境**

- `iptables v1.8.13 (nf_tables)`：iptables 是 nftables 前端，docker / ufw（`ufw.service` 实际在跑）/ winvm 的规则本质上是**同一套 nftables 内核对象**（`ip nat`、`ip filter`）；
- `nftables.service` 未启用；`/etc/nftables.conf` 是发行版模板（`destroy table inet filter`，且 `forward policy drop`——若启用会杀死一切 docker 转发，见 §6.6）；
- NetworkManager 1.58 active、nmcli 可用、默认路由有线 `enp2s0`（10.0.0.2），WiFi `wlp3s0`（10.0.0.43，同网段备用）；
- docker 占用子网 172.17–172.24，winvm-net 自动选取空闲的 **172.25.0.0/24**；
- btrfs，`/home` 空闲 ~650 GB；KVM (AMD Ryzen 7 8845HS)，30 GiB 内存；
- 已运行实例：`winvm-1/2`、`winvm-win2`、元数据在 `~/.local/share/winvm/instances/*/meta.env`。

**2.4 克隆判定树（黄金镜像可行性）**

dockurr 启动时的判定：`needsInstall` 为 false 当且仅当 `hasData && hasBootMarker`（或已有系统镜像）→ **跳过 ISO 下载与安装，直接开机**；即使缺 ISO 也不会误触重装（`windows.base` 比对不一致只走"忽略/备份"分支，最终由 `hasData && hasBootMarker` 兜底放行）。

→ 克隆一个**已安装完成**的实例存储 = 从黄金镜像直接开机，不需要下载不需要安装。

## 3. 架构演进（三代设计）

### 3.0 旧 bridge 模式（问题现场）

```
Windows(macvtap) ──DHCP──> 路由器(192.168.0.x / 10.0.0.x)   → 宿主机无解 → 全网扫 8006 发现
宿主机 ─ x ── macvlan 子网（需要 shim + /32 路由）
```

### 3.1 v1：宿主机 IP + 全端口 catch-all（单实例，已废弃）

```
LAN ──> 宿主机IP:任意端口（DHCP 地址，已知）
          │ iptables WINVM 链 1:1 DNAT（保留宿主机自身监听的 ~26 个端口）
          ▼
        winvm 容器 172.25.0.10（docker bridge winvm-net，固定）
          │ dockurr 内置 QEMU_DNAT catch-all
          ▼
        Windows 10.55.0.50
```

能用，但问题：**所有实例挤在宿主机唯一 IP 上，端口必然互抢**，且宿主机服务要靠"动态保留端口清单"才能不被误转发。

### 3.2 v2（最终）：每实例一个 DHCP 前置网关

**每个 lan 实例拥有专属前置 IP**，由宿主机上一张专属 macvlan 接口向路由器 DHCP 获取：

```
LAN ──> 前置IP-win2:*（专属，DHCP 分配，已知）── DNAT(-d 前置IP) ──> win2 容器 172.25.0.11 ─┐
     ──> 前置IP-win3:*（专属，DHCP 分配，已知）── DNAT(-d 前置IP) ──> win3 容器 172.25.0.10 ─┤ dockurr
     ──> 宿主机IP                    （完全不参与转发，服务原样保留）                          │ 内置
                                                                                  QEMU_DNAT
                                                                                  全端口
                                                                                  ▼
                                                                 Windows 10.55.0.50
```

要点：

- **前置网关 = NetworkManager 管理的 macvlan 接口**（`winvm-<实例名>`），用实例名派生稳定 MAC（`02:` 本管地址，md5 派生）→ 路由器按 MAC 续租，**重启后前置 IP 不变**；
- 关键路由安全设置：`never-default yes` / `ignore-auto-dns yes` / `route-metric 2048` / `ipv6.method disabled` → 宿主机默认路由/DNS 完全不受前置网关影响（验证过 `ip route show`）；
- 规则按 `-d 前置IP` 精确匹配，tag `winvm:<实例名>`；共享 `WINVM` 链 + 每实例独立增删，互不干扰；`PREROUTING -i <父网卡> -m addrtype --dst-type LOCAL -j WINVM` 为共享跳转；
- 容器 IP 在共享 `winvm-net` 内**粘性分配**（.10/.11/…），记录在实例 `meta.env` 的 `CTR_IP`；分配时以**运行中容器的实际 IP** 为准（防止 meta 被 save_meta 重写丢 CTR_IP 后撞 IP）；
- Windows 内部 IP 由 `IP` 变量固定（默认 `10.55.0.50`）；dockurr 内部 catch-all 负责最后一跳；
- 宿主机 → VM：直接访问容器 IP（如 `172.25.0.10:3389`），不走 DNAT；局域网 → VM：前置 IP（如 `http://10.0.0.123:8006`）；
- 多实例互不干扰、专属身份、无需端口保留清单、宿主机自身服务完全不动。

### 3.3 v3：黄金镜像（秒级克隆 Windows）

```
黄金镜像(master/) ──reflink 拷贝──> 新实例 storage/data.img
  耗时秒级（btrfs 共享 extents）+ 全新 MAC + 跳过 ISO 下载与安装 → 直接开机进 Windows
```

- `winvm snapshot <name>`：实例须停止；校验 `data.img` + `windows.boot`；`cp --reflink=auto` 复制（btrfs 下 0 独占空间）；不复制 `windows.mac`（克隆机获得随机 MAC）；
- `winvm clone <name>`：从母版克隆（reflink），继承 SID/计算机名/已装软件/激活状态（注意点见 §3.3 与 §6.10）；
- `winvm master`：查看母版信息。

## 4. 最终落地状态（2026-11-04 晚）

### 4.1 实例

| 实例 | 模式 | 容器 IP | 前置 IP（DHCP） | 状态 | 用途 |
|---|---|---|---|---|---|
| 1 | lan | 172.25.0.10 | 10.0.0.7 | **已停止**（给 win2 腾内存） | 早期测试；首个黄金镜像来源 |
| 2 | bridge（旧 macvlan） | macvlan 10.0.0.241 | — | Up 3 days | 原生 macvlan 体验 |
| win2 | lan | 172.25.0.11 | 10.0.0.3 | **已停止**——当前黄金母版（`winvm snapshot win2`，2026-11-04 19:35，8.6G） | 母版 |
| win3 | lan | 172.25.0.10（粘性复用） | **10.0.0.123** | Up（克隆自母版，`02:39:81:57:5d:dc`） | 黄金镜像克隆验证 |

### 4.2 网络与规则

```
winvm-net (docker bridge) 172.25.0.0/24     # 所有 lan 实例共享；docker 自动 MASQUERADE 出站
winvm-macvlan (macvlan)   10.0.0.0/24       # 旧 bridge 模式（实例 2）
WINVM (iptables nat 链)                      # 按 -d 前置IP 精确 DNAT，tag winvm:<实例名>
DOCKER-USER                                  # 每个实例一条 ACCEPT（tag 同上）
共享跳转： PREROUTING -i enp2s0 -m addrtype --dst-type LOCAL -j WINVM
```

`sudo iptables -t nat -S WINVM` 可查看；`sudo iptables -t nat -S | grep winvm:` 查看全部。

### 4.3 磁盘与母版

```
~/.local/share/winvm/master/            # 黄金镜像（SOURCE=win2，13G→8.6G）
~/.local/share/winvm/instances/<n>/storage/
~/.local/share/winvm/winvm              # 主脚本（新增 snapshot/clone/master/rules 命令）
```

### 4.4 验证状态（均为实测）

- `compose` 合法（`docker compose config -q`）；空闲网段自动选择；端口保留解析（旧版已弃用）；
- 宿主机 → 固定容器 IP 直连 redis（PONG）；双实例隔离转发（test-lan.sh：a/b 两个模拟实例 + requirepass 区分后端）；
- dockurr 内部 QEMU_DNAT catch-all（源码确认）+ Windows 内 Docker Desktop 发布端口随之可达（源码确认）；
- `lan_subnet` / `lan_alloc_ctr_ip`（粘性 + 运行中容器兜底）实测；`winvm-win3` DHCP 拿到 10.0.0.123 实测；
- 黄金镜像克隆出 `win3` 并开机实测（跳过下载安装）；reflink 共享 extents 实测（`btrfs filesystem du`：母版 0 独占）；
- 实例 1 的 Web UI：`http://172.25.0.10:8006` → HTTP 200；
- `winvm stop/remove` 在无 TTY / 无 sudo 环境下不再卡死（见 §6.3）。

## 5. 使用方式

### 5.1 常用命令

```bash
# 新机器（全新安装，首次需要下载 Windows ISO）
winvm create myvm --lan          # 或 --bridge / --nat
winvm launch myvm

# 黄金镜像：装一次，以后都是秒开
winvm snapshot myvm              # 停机后固化为母版（重复执行覆盖母版）
winvm clone myvm2                # 从母版秒建实例（跳过下载安装）
winvm master                     # 查看母版

winvm list / status / stop / remove
winvm rules                      # 宿主机重启或 docker 重启后恢复转发规则
winvm set-mode myvm lan          # 切换模式（重写 compose）
winvm resize myvm 96G            # 扩容数据盘（先 stop；只增不减；之后在 Windows 内扩展分区）
```

### 5.2 访问 Windows

```bash
# 本机（直连容器 IP，不走转发）
RDP 172.25.0.10:3389    Web http://172.25.0.10:8006
# 局域网（经该实例专属前置 IP）
RDP <前置IP>:3389       Web http://<前置IP>:8006
```

### 5.3 环境变量（均为可选）

| 变量 | 默认 | 说明 |
|---|---|---|
| `WINVM_SUBNET` | 自动选空闲 `172.x.0.0/24` | 共享容器网段 |
| `WINVM_GUEST_IP` | `10.55.0.50` | Windows 内部 IP |
| `WINVM_IFACES` | 默认路由网卡 | 前置网关/转发用的父网卡（推荐有线） |
| `WINVM_SNAT` | `N` | `Y` 时 Windows 主动外连也以自己的前置 IP 出现 |

### 5.4 典型运维

```bash
sudo iptables -t nat -S WINVM              # 看转发规则
sudo iptables -t nat -S | grep winvm:win2  # 只看某实例
docker logs winvm-win2                     # 看 dockurr 日志（ISO 下载/安装进度）
# 故障排查看 §9 排错清单
```

## 6. 遇到的问题与排错过程（完整记录）

### 6.1 网段拼写错误 → 容器创建失败

**现象**：`netip.ParsePrefix("172.25.0/24"): ParseAddr("172.25.0"): IPv4 address too short`，此前 compose 生成测试失败。
**根因**：`lan_subnet` 里 `"172.$n.0/24"` 少了最后一组八位组。
**修复**：改为 `"172.$n.0.0/24"`。顺手修了：`log` 走 stdout 污染 `$(lan_subnet)` 捕获（改 stderr）。

### 6.2 进程替换按空格拆词 → 旧规则删不干净

**现象**：`lan_rules_remove` 里 `for r in $(iptables -S PREROUTING ...)` 把规则行拆成单词逐个 `-D`，全部"Bad rule"。
**修复**：改 `While read -r r; do ... done < <(...)` 逐行；并把删除命令 `2>/dev/null`。

### 6.3 无 TTY / 无 sudo 时 stop/remove 卡死（中等严重）

**现象**：`winvm stop 1` 中 `lan_rules_remove`（`sudo iptables`）失败 → `set -e` 中断 → **容器都不停**；同理 `remove`。
**根因**：清理放在停止之前且失败即中止。
**修复**：**先停容器（docker compose 不需要 sudo），再清规则**；规则清理失败只告警。`remove` 同样重排顺序。

### 6.4 `syntax error near unexpected token '('`（用户实跑）

**现象**：`winvm launch win2`：容器启动成功后在 `[sudo]` 之后报 `bash: line 3: syntax error near unexpected token '('`。
**排查**：heredoc 第 3 行 = 第一条 DNAT 规则；括号只可能来自被插值的 shell 变量。追踪发现 `front_ip=$(lan_gw_ensure …)` 会把**函数 stdout 全部捕获**，而 `lan_gw_ensure` 里 `log "…（MAC …）"` 和 `nmcli con add` 的成功消息也打在 stdout → `front_ip` 变成含括号的多行文本。
**修复**：所有会被 `$(...)` 捕获的函数，日志/子命令输出一律改 stderr/丢弃；并增加双重校验 `前置 IP 必须匹配 IPv4 正则`。
**启示**：shell 里"stdout 既打日志又输出数据"是反复踩的坑（`lan_subnet` 已有一次同类错误）。

### 6.5 win2 容器秒退（Exited 16）——内存不足

**现象**：`docker logs winvm-win2` 反复 `ERROR: Windows 11 requires at least 2.0 GB of RAM, but only 1.1/1.3/1.4 GB can be allocated.`
**根因**：宿主机 30 GiB，29 GiB 被两个运行中的 VM（3.3+1.8 GiB）、IDE、多个 chromium 等占用，available ≈1.5 GiB < 2 GiB；swap 已用 26 GiB。
**修复**：用户决定停止实例 1（释放 ~3.3 G，available 4.8 G）→ win2 得以开机；同时修复 **"秒退空等 4 分钟"**：等待循环中检测容器退出 → 打印末尾 25 行日志 + 清理规则 + 提前返回。
**关联现象**：HTTP 8006 打不开 → 不是网络问题，是 VM 根本没启动；实例 1 的 `http://172.25.0.10:8006` → HTTP 200 佐证网络层无问题。

### 6.6 iptables 与 nftables 会不会打架

详见 §8。结论：**不会冲突，但要避开三颗雷**（store/flush 语法、forward 链 policy drop、ufw 共存）。

### 6.7 多实例粘性 IP 分配"跳号"（其实是生效了）

**现象**：测试实例 alloc 到 .11/.12 而不是 .10；还误以为粘性逻辑错。
**真相**：分配逻辑把**运行中容器的实际 IP 计入占用**——运行中的实例 1 占着 172.25.0.10，分配结果完全正确。顺带发现 `winvm-1` 已被用户以 lan 模式启动于 .10（即上代功能已被真实使用）。
**强化**：meta 可能被 `save_meta` 重写丢失 `CTR_IP` → 分配时再叠加"运行中容器实际 IP"兜底；粘性沿用保证重建实例 IP 不漂。

### 6.8 旧版规则与新实例冲突（catch-all 遮蔽）

**问题**：旧版 catch-all DNAT（不匹配目的地址）会罩住所有前置 IP；升级后老实例与二代规则共存时互相影响。
**修复**：`lan_rules_legacy_sweep` 清理**无实例标签的旧规则**（tag 不含 `:` 的 WINVM 规则、`--comment winvm ` 精确匹配的 DOCKER-USER），并在 `lan_rules_apply` / `lan_rules_remove` / `winvm rules` 入口幂等执行；新版规则全部带 `winvm:<name>` 标签，按实例精确删除，最后一个实例退场时才摘掉 PREROUTING 跳转并删链。

### 6.9 `Bad rule`（无害，已静默）

**现象**：升级后首次启动时 9 行 `iptables: Bad rule`。
**真相**：旧规则在**上一次**失败的 `win2` 启动（6.4）里已被 legacy sweep 删掉；本次 `-D` 删除空集报的错，`set +e` 放行。**无害**。但噪声误导用户 → `2>/dev/null`。

### 6.10 黄金镜像（snapshot 的设计与约束）

**做法决策**：

1. 实例必须**停止**（`docker ps` 有 winvm-<name> 则拒绝）——copying a live disk = 损坏；
2. 必须有 `data.img` + `windows.boot`（完成安装标志）——未装完的实例不能当母版；
3. `cp --reflink=auto`（btrfs）——克隆共享 extents；
4. **不复制 `windows.mac`** → 克隆机获得随机 MAC（否则同网段 MAC 撞车）；
5. 克隆机沿用母版 **SID / 计算机名 / 已装软件 / 激活状态**——局域网主机名重复需自行改；母版可随时 `winvm snapshot` 覆盖更新。

**验证**：母版 8.6G 全共享 extents（`btrfs filesystem du`：0 独占）；测试克隆 compose 合法并已删除；**win3 实测直进 Windows**——`docker logs winvm-win3`：`Booting Windows using QEMU` → `Windows Boot Manager` → `Windows started successfully`，全文 0 行下载/解压日志，从启动到开机仅数十秒。

**用户实测路径**：`winvm clone win3 && winvm launch win3` → 几分钟内进 Windows，无需联网下载镜像。

## 7. 最终架构一页纸

```
                    ┌────────────── LAN (10.0.0.0/24) ───────────────┐
                    │                                                 │
   前置IP-123(DHCP)─┤ 前置网关=winvm-win3(macvlan, 稳定MAC, 续租同IP)   │
                    │        │ iptables -d 10.0.0.123/32 -j DNAT      │
                    └────────┼─────────────────────────────────────────┘
                             ▼
                    DOCKER  172.25.0.10 (winvm-net /24)
                             │ dockurr: 内置 QEMU_DNAT catch-all
                             ▼
                    Windows 10.55.0.50 (内部 dnsmasq 固定租约)
                             └─ Docker Desktop 发布端口全部可达

出站：docker MASQUERADE（源地址 = 宿主机 IP；要独立身份可 WINVM_SNAT=Y）
```

## 8. iptables 与 nftables 的关系（排坑指南）

1. **`iptables` 就是 nftables**（v1.8.13，`iptables-nft` 后端）。docker、ufw、winvm 的规则全在同一套内核 netfilter 框架，"两套并存打架"不成立。
2. **你本机的主防火墙是 UFW**（`ufw.service` 在跑），ufw 同样由 iptables-nft 生成规则；`nftables.service` 是 **disabled**；`/etc/nftables.conf` 只是发行版模板。
3. **真正的雷**：
   - 别 `nft flush ruleset`、别删 `ip nat`/`ip filter` 表——会清空 docker/ufw/winvm 全部规则（容器断网、VM 从局域网消失、ufw 失效）；
   - `/etc/nftables.conf` 的 `chain forward policy drop` 一旦启用且不为 docker 放行（`ct state {established, related} accept` + 显式放行转发流量），**所有容器转发直接死掉**（任何 ACCEPT 都救不回来）；
   - ufw 改规则用 `sudo ufw allow/deny`，不要直接在他的表里手工插规则。
4. **winvm 的自包含**：全部规则在 `WINVM` 自定义链 + tag `winvm:<实例名>`，停止/删除实例时精确清理，不影响 ufw/docker。
5. **要纯 nftables 也行**，但 winvm 至少保留一条 iptables（docker 的容器 DROP 在 iptables FORWARD，nftables 的 ACCEPT 抵消不了），且 docker 端口映射本来就是 iptables 生成的——没有收益。
6. 查规则：`sudo iptables-save`（或 `sudo nft list ruleset`，同一份内容换皮）；winvm 专用：`sudo iptables -t nat -S WINVM`。

## 9. 排错清单（出事先看这里）

| 现象 | 原因 | 处理 |
|---|---|---|
| VM 秒退 / dockurr 报 2GB RAM | 内存不够 | 释放内存（停别的 VM/应用）；swap 已 26G 时别硬开 |
| `winvm stop` 卡住 / 无输出 | 无 sudo/无 TTY | 新版已修复；老环境先手动 `docker compose down`，再 `winvm rules` |
| http 打不开 | Windows 没启动 或 端口不对 | `docker logs winvm-<name>`；本机用 172.25.0.x，局域网用前置 IP |
| 前置 IP 连不上但容器 IP 可以 | 规则没应用 | `sudo iptables -t nat -S WINVM` 看是否有 `-d <前置IP>` 规则；`winvm rules` |
| `syntax error near unexpected token '('` | 旧版 bug（6.4），已修 | 更新 `~/.local/bin/winvm` 后重试 |
| docker 重启后 VM 不通 | DOCKER-USER 被重建 | `winvm rules` |
| 宿主机重启后规则丢失 | iptables 不持久 | `winvm rules`（NM 前置网关会自动拉起） |
| 实例重建后 IP 漂了 | CTR_IP 未粘住 | 新机制已粘性（meta `CTR_IP=`），再分配会复用/避开 |
| 克隆的机器不能用 | 母版没装完 / 没停机 | `win2` 这种全新下载路径；已装完的实例才能 snapshot |

## 10. 附录：关键文件与实现要点

- `~/code/winvm/winvm`：主脚本（lan 模式、snapshot/clone/master/rules、legacy sweep）；
- `~/.local/share/winvm/master/`：黄金镜像（`data.img` + `windows.{base,ver,rom,vars,boot}` + `master.env`）；
- `~/.local/share/winvm/instances/<name>/storage/`：每实例磁盘与状态标记（`data.img`、`windows.boot`=可启动标记、`windows.mac`=随机 MAC）；
- 前置网关：`winvm-<name>` macvlan（NetworkManager 连接同名），`802-3-ethernet.cloned-mac-address` 稳定 MAC，`route-metric 2048`，`ipv4.never-default`；
- 规则：`WINVM` 链（DNAT）+ `DOCKER-USER`（ACCEPT）+ `PREROUTING -i enp2s0 -m addrtype --dst-type LOCAL` 跳转；tag `winvm:<name>` 支持按实例精确清理；
- dockurr 决策入口（源码确认）：`needsInstall → bootWindows` 当 `hasData && hasBootMarker` 成立。

---

*本文由 winvm 项目维护者整理，最后更新：2026-11-04。*
