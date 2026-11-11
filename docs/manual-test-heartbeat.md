# 人工测试用例 — RDP 心跳保活（feat/rdp-heartbeat）

> 目标：验证不动一段时间必断的 `Broken pipe → Network disconnect` 已被心跳/自动重连缓解。

## 前置
- 分支：`feat/rdp-heartbeat`
- 依赖：`xfreerdp3` 3.32+, `bash`, `tcpdump`/`wireshark`（Linux 桌面同样是 `wireshark`，命令行用 `tshark`/`tcpdump`）
- 实例：`winvm launch <name> --lan` 或 `--nat` 均可

## 用例 1：默认开启 — 空闲不掉线
1. `winvm launch win-test --lan` 正常进桌面
2. 保持 RDP 窗口前台，不操作鼠标键盘，等待 15–30 分钟（原故障必现时长）
3. 预期：无 `transport_default_write: Broken pipe` 刷屏，无 `Network disconnect!`，`rdpsnd`/`xf_Pointer` 次生告警不出现
4. 验证：客户端侧 `ps aux | grep xfreerdp` 应包含 `+heartbeat +auto-reconnect /network:auto`

## 用例 2：自动重连生效
1. 保持 RDP 连接，宿主机执行 `sudo iptables -A INPUT -p tcp --dport 3389 -j DROP` 模拟 5 秒丢包后 `sudo iptables -D INPUT -p tcp --dport 3389 -j DROP`
2. 预期：`xfreerdp3` 日志出现 `AutoReconnect` 重试，最终会话恢复，无需手动重连
3. 清理：`sudo iptables -F`

## 用例 3：禁用开关
1. `WINVM_HEARTBEAT=0 winvm launch win-test --lan`
2. `ps aux | grep xfreerdp` 不应包含 `+heartbeat` / `+auto-reconnect`
3. 空闲等待同用例 1 时长，应复现旧故障（用于回归对照）
4. 恢复：去掉环境变量重测

## 用例 4：额外参数透传
1. `WINVM_RDP_ARGS="/log-level:DEBUG /timeout:30000" winvm launch win-test --lan`
2. 预期：`xfreerdp` 额外携带 `/log-level:DEBUG`，日志更详细；`ps` 可见拼接参数
3. `WINVM_HEARTBEAT=0 WINVM_RDP_ARGS="/log-level:DEBUG"` 时应完全无心跳参数（禁用优先级高于追加）

## 用例 5：三模式覆盖
- 分别在 `nat` / `bridge` / `lan` 各执行一次用例 1，确保 `winvm:724,829,848` 三处均生效

## 用例 6：抓包验证（Linux 桌面 / 命令行）
- Linux 桌面抓包同样用 Wireshark（`sudo pacman -S wireshark-qt`），命令行用 `tshark`/`tcpdump`（同为 libpcap）
1. `sudo tcpdump -i any port 3389 -w /tmp/rdp.pcap &`
2. 启动 RDP 并空闲 5 分钟后 `sudo pkill tcpdump`
3. `wireshark /tmp/rdp.pcap` 或 `tshark -r /tmp/rdp.pcap -Y rdp`
4. 预期：空闲期间仍有周期性 PSH/ACK（心跳 PDU），而非完全静默直至 RST；若开禁用则空闲期无流量后出现 RST/Broken pipe

## 通过标准
- `bash tests/test_rdp_heartbeat.sh` 全绿
- 用例 1、5 空闲 30 分钟无断开；用例 2 自动重连成功；用例 3 禁用可复现旧故障

## 回归
- `bash test-lan.sh` 仍通过（转发链路不受 RDP 参数影响）
