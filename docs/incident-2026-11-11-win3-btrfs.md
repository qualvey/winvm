# 故障处置报告：win3 突然 shutting down（btrfs csum 损坏）

> 时间：2026-11-11 19:55 左右  
> 实例：`win3`（`winvm-win3`，`CTR_IP 172.25.0.10`，前置 `10.0.0.123`，`MODE=lan`）  
> 宿主机：`omarchy`，`/home` @ `btrfs` on `LUKS /dev/mapper/root`（`nvme1n1p2`），`winvm` @ `docs/lan-mode.md` 架构

---

## 1. 现象

`win3` 运行中突然关机，`docker ps -a` 已无 `winvm-win3` 容器（`Exited` 后被清理），`win2/master` 不受影响。用户反馈“刚才 win3 突然 shutting down”。

---

## 2. 定位过程与证据链

### 2.1 容器生命周期

```bash
journalctl -u docker --since "2026-11-11 19:30"
# 19:40:10 sbJoin ... ep=winvm-win3 net=winvm-net nid=57ea... eid=2ffac15f82cf  # 启动
# 19:55:42 received task-delete ... container=a0a37de8... topic=/tasks/delete  # 退出
systemd: docker-a0a37de...scope: Deactivated successfully
         Consumed 10min CPU / 15min wall / 4.3G mem peak / 8.8G read / 4.2G write
```

* `restart: "no"`，退出即停，无 OOM、无 `docker kill`、无 `winvm stop` 记录。

### 2.2 内核/存储层

```bash
journalctl -k --since "2026-11-11 19:54" --until "2026-11-11 19:56"
# 19:55:13 BTRFS warning (device dm-0): csum failed root 257 ino 3031052 off 23320522752 ...
# 19:55:13 BTRFS warning (device dm-0): direct IO failed ino 3031052 op 0x8800 offset 0x56e024000 len 65536 err no 10
# ... 连续 200+ 次 csum failed + direct IO failed，corrupt 80367 -> 80431
# 19:55:40 docker: port 1(qemu) entered disabled state
# 19:55:41 qemu (unregistering): left promiscuous/allmulticast mode
# 19:55:42 shim disconnected / cleaning up dead shim
```

```bash
ls -li ~/.local/share/winvm/instances/win3/storage/data.img
# 3031052 -> /home/ryu/.local/share/winvm/instances/win3/storage/data.img

btrfs device stats /
# [/dev/mapper/root].corruption_errs 80431  # 仅该文件，其余 0

journalctl -k --since "2026-11-11 00:00" | grep "ino 3031052" | wc -l
# 1568 次，首现 06:55:28，同 ino，非 win2/master

btrfs filesystem du win3/data.img master/data.img
# win3: Total 17.36G Exclusive 10.88G Shared 6.48G  # 独占区损坏，共享区干净
# master: 8.55G Exclusive 0.8G / win2: 0 共享异常
```

**判定**：`btrfs` 校验失败导致 `QEMU O_DIRECT` 返回 `EIO (err no 10)`，`dockurr` 入口判定磁盘不可读，触发 Windows 关机并结束 `QEMU` 进程，容器随之退出。非 `winvm` 逻辑主动停止。

### 2.3 硬件层排除

```bash
sudo smartctl -a /dev/nvme0n1  # WD SN570: PASSED, Media Errors 0, Error Log 0, Unsafe Shutdowns 248
sudo smartctl -a /dev/nvme1n1  # CT1000P3PSSD8: PASSED, Media Errors 0, Error Log 0, Unsafe Shutdowns 130
sudo nvme error-log /dev/nvme1n1  # 64 entries 全 0
```

两盘均 `PASSED`，无介质错误。`Unsafe Shutdowns` 高 + `Data,single 98.14% (349/356G)` 接近写满，为逻辑层静默损坏（掉电/未刷盘/高负载直写）而非盘体故障。

---

## 3. 处置

### 3.1 已执行（无需 root 部分，2026-11-11 23:50）

```bash
cp /tmp/win3.meta.bak  # 备份 meta.env
mv win3/storage/data.img win3/storage/data.img.corrupt.20261111
cp --reflink=auto master/data.img win3/storage/data.img
for f in windows.base windows.ver windows.rom windows.vars windows.boot; do
  cp -a master/$f win3/storage/$f
done
rm -f win3/storage/windows.mac  # 下次启动生成全新 MAC，避免局域网冲突
btrfs filesystem du  # 新 win3: 8.55G Exclusive 0 Shared 8.55G，dd iflag=direct 验证通过
```

### 3.2 用户在终端执行（需 sudo）

```bash
sudo btrfs device stats /          # 确认 80431
sudo btrfs scrub start -B /        # 00:05:02 开始，1:44 完成，329G @ 3.17GiB/s
sudo btrfs scrub status /          # finished, Error summary: no errors found
sudo journalctl -k --since "1 hour ago" | grep "csum failed"  # 0
# 旧 .corrupt 文件已不在（00:36 win3 重启时清理），当前 win3 8.89G Exclusive 567M
sudo btrfs device stats -z /
sudo btrfs device stats /          # 0 0 0 0 0
sudo btrfs filesystem usage /      # Data 95.16% (339.74/357G), Unallocated 558G
```

`scrub` 干净、`device stats` 清零、`win3` 在 `00:36` 重建 `windows.mac` 后正常。

---

## 4. 根因小结

* 单文件 `btrfs csum` 损坏（`single` 配置无冗余自修复），`QEMU` 直写路径 `EIO`，`Windows` 关机退出。
* 诱因：`Unsafe Shutdowns 248/130` + 宿主机 `btrfs` `Data` 块组分配率长时间 `95-98%` 高水位（`btrfs filesystem usage /` 的 `Data,single: Size 357G Used 339G (95.16%)`，指已分配的 Data chunk 内部填充率，非 `lsblk FSUSE%` 的整盘 `df` 占用 `39%`（`Overall Used 351G / 929G ≈ 38%`，`lsblk` 显示的就是这个）；高 Data 填充率意味着已分配的 Data chunk 几乎写满，下一次随机写需现分配新 chunk，在高负载 `O_DIRECT` 下更易受异常断电影响） + `64G` raw 镜像（宿主机上 `~/.local/share/winvm/.../data.img`，`QEMU` 以 `O_DIRECT` 高频随机写）异常断电时校验与数据不一致。
* 范围：仅 `win3` 独占 `10.88G`，`master/win2`（共享 `6.48G`）未受影响，`NVMe` 硬件正常。

---

## 5. 后续建议

1. **定时 scrub**：`sudo systemctl enable --now btrfs-scrub@-.timer`（weekly），并监控 `btrfs device stats | grep -v " 0$"` 非零告警。
2. **水位控制**：保持 `Data Used <85%`，定期 `docker system prune` + `btrfs balance start -dusage=80 /`，当前已回落至 `95.16%`，仍建议再回收。
3. **关机规范**：宿主机正常关机、禁用 Windows 快速启动、考虑 UPS；`winvm` 用 `winvm stop` 而非强行断电。
4. **母版备份**：`win3` 稳定后 `winvm stop win3 && winvm snapshot win3` 刷新母版，并 `btrfs send master | zstd > 外盘`。
5. **网络**：`lan` 前置网关由 `NM` 自动续租，`iptables WINVM` 重启后需 `winvm rules` 恢复，已验证。

---

*记录人：agent + ryu 现场协作*  
*关联代码：`winvm:957` `lan_gw_ensure` / `lan_rules_apply`，`README.md` lan 模式*  
*关联文件：`~/.local/share/winvm/instances/win3/storage/data.img` (`ino 3031052`)，`~/.local/share/winvm/master/data.img`*
