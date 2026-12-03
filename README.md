# winvm — 用户侧 Windows VM（多实例）

> 完整的工程记录（设计演进 / 踩坑排错 / 最终架构 / 排错清单）见 [docs/lan-mode.md](docs/lan-mode.md)。

基于 dockurr/windows 的用户态封装。支持：
- 多实例（每个实例独立数据目录与容器）
- 干净启动（`--clean` 清空磁盘重新安装）
- 三种网络模式：`nat` / `bridge` / `lan`

## 安装
```
ln -s ~/code/winvm/winvm ~/.local/bin/winvm
```

## 使用
```
winvm create win1 --lan      # 或 --bridge / --nat
winvm snapshot win1          # 把已安装实例固化为黄金镜像（实例需先停止）
winvm clone win2             # 从黄金镜像秒建实例（跳过下载与安装）
winvm master                 # 查看黄金镜像信息
winvm launch win2
winvm launch win2 --clean
winvm list
winvm stop win2
winvm resize win2 96G        # 扩容数据盘（需先停机；+32G 也可）
winvm remove win2
winvm rules                  # 重启/换租约后恢复所有 lan 实例的转发规则
```

## 扩容数据盘

`DISK_SIZE` 只在**首次创建磁盘**时直接生效；已有实例用 `resize`，只增不减：

```
winvm stop win1
winvm resize win1 96G        # 绝对值；也可 winvm resize win1 +32G
winvm launch win1
```

- 宿主机侧只放大 `storage/data.img` 并同步 `meta.env` / `compose.yml`；**Windows 里的分区还要手动扩**：`diskpart → list volume → select volume C → extend`，或“磁盘管理 → 扩展卷”
- 默认预分配，扩容会真实占用宿主机空间（请先确认磁盘余量）；镜像本身是 raw，qcow2 需装 `qemu-img`
- 黄金镜像不会跟着变大；希望以后克隆也更大，扩容后重新 `winvm snapshot <实例>`

## 黄金镜像（不再重复下载安装 Windows）

dockurr 的判定逻辑是：**storage 中已有完整安装磁盘（`data.img` + `windows.boot` 标记）就跳过 ISO 下载和安装直接开机**。所以开一个机器之后：

```
winvm stop win1          # 停掉已安装好的实例（磁盘必须静止）
winvm snapshot win1      # 固化为黄金镜像（btrfs reflink 拷贝，秒级；磁盘 13G 也不占新空间）
winvm clone win2         # 克隆 → 新实例开机直接进 Windows，无下载无安装
winvm master             # 查看母版来源/大小
```

- 克隆机**不复制 `windows.mac`**，首次开机获得全新随机 MAC（同一局域网多实例不会 MAC 冲突）
- 磁盘用 `cp --reflink=auto`：btrfs 上克隆与母版共享 extents，写出差异前几乎零额外占用
- 克隆机沿用母版的磁盘内容：**SID、计算机名、已装软件、Windows 激活状态相同**——网段内主机名重复，需要时进系统里改
- 母版可随时用 `winvm snapshot <实例>` 更新（覆盖旧母版）
- `DISK_SIZE` 只对新建磁盘直接生效；克隆/已安装实例要扩容用 `winvm resize <name> <size>`（见上文）

## 网络模式

### nat（默认）
仅本机可用。容器端口映射到 `127.0.0.1`（Web 8006、RDP 3389/udp/tcp）。

### bridge
容器加入 macvlan 网络（`winvm-macvlan`），Windows 像真实 PC 一样向**局域网路由器** DHCP 要 IP。
- 优点：Windows 拥有完全独立的局域网身份（独立 IP/MAC）
- 缺点：IP 由路由器分配、**不可预知**，脚本需要扫描全网段 8006 端口来发现；宿主机访问还需 macvlan shim + 手工路由

### lan（推荐：专属 DHCP 前置网关 + 全端口转发，支持多实例）
每个实例在宿主机上创建一个专属的 macvlan "前置网关"接口（NetworkManager 托管，稳定 MAC 自动续租），
**向路由器 DHCP 要一个专属 IP**——地址我们当然知道，DHCP 池里有多少地址就能跑多少实例：

```
LAN ──> 前置IP-a:*（实例 a 专属，DHCP 分配，地址已知）── DNAT ──> 容器 a 172.25.0.10 ─┐
     ──> 前置IP-b:*（实例 b 专属，DHCP 分配，地址已知）── DNAT ──> 容器 b 172.25.0.11 ─┤ dockurr
                                                                          内置 QEMU_DNAT
                                                                          全端口 catch-all
                                                                          ▼
                                                                 Windows 10.55.0.50
                                                                 └─ 内部 Docker Desktop
                                                                    发布的端口全部可达
```

- 前置 IP 与宿主机自身 IP、其他实例互不干扰；规则按 `-d 前置IP` 精确匹配，无需端口保留清单
- 容器 IP 在 `winvm-net`（172.25.0.0/24）内粘性分配（.10、.11、…，记录在实例 meta 的 `CTR_IP`）
- Windows 内部 IP 由 `IP` 环境变量固定（默认 `10.55.0.50`），不再依赖扫描
- 访问方式：局域网设备 `前置IP:任意端口`；宿主机本机 `172.25.0.x:任意端口`
- 停止/删除实例自动清理对应规则与 NM 连接；`sudo iptables -t nat -S WINVM` 查看明细
- 宿主机重启后 NM 前置网关自动拉起并续租，但 iptables 规则不会自动恢复——执行 `winvm rules` 一键恢复

可调环境变量：
| 变量 | 默认 | 说明 |
|---|---|---|
| `WINVM_SUBNET` | 自动选空闲 `172.x.0.0/24` | 容器网段（winvm-net） |
| `WINVM_GUEST_IP` | `10.55.0.50` | Windows 内部 IP |
| `WINVM_IFACES` | 默认路由网卡 | 前置网关/转发规则使用的父网卡（建议有线） |
| `WINVM_SNAT` | `N` | `Y` 时 Windows 主动外出的流量也以自己的前置 IP 出现 |

限制与注意：
- 前置网关走 DHCP，父网卡为 **Wi-Fi 时多数 AP 会过滤陌生源 MAC** 导致拿不到地址——请用有线网卡
- 仅 IPv4；Windows 的主动外连默认表现为宿主机 IP（需要独立出口身份时设 `WINVM_SNAT=Y`）
- 全端口暴露 = Windows 防火墙是唯一屏障，请确保 guest 内防火墙/密码配置妥当
- docker 守护进程重启会丢 `DOCKER-USER` 放行规则，执行 `winvm rules` 恢复
- 从旧版"宿主机 IP catch-all"规则升级：新版会在下次 launch/stop/rules 时自动清理旧规则

## 验证
```
bash ~/code/winvm/test-lan.sh
```
用两个 redis 容器模拟两个 winvm 实例、两个 /32 地址模拟 DHCP 前置 IP、docker0 容器模拟局域网客户端，
完整验证多实例转发与隔离（需要 sudo 执行 iptables 部分）。
