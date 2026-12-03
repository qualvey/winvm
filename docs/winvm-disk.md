# winvm 扩容到另一块盘 — 工作记录 2026-12-03

## 目标
从 `nvme0n1 WD Blue SN570 1T` 拿 500G 给 winvm 用，隔离 IO，避免占满系统盘。

## 现状
- `nvme1n1 CT1000P3 931G` = Linux 系统盘 `btrfs+LUKS`，已用 418G / 剩 509G，`BASE=~/.local/share/winvm` 在此盘
- `nvme0n1 931G` = 另一块盘，原 `p4 929G ntfs` Windows 盘，Linux 下未挂载
- winvm 机制：`DISK_SIZE` 首次创建时 `fallocate` 预分配（`winvm:1175`），`snapshot` 为 `cp --reflink=auto data.img`（`winvm:1214`），`btrfs` 目录自动 `chattr +C + compression none`（`winvm:82`），`clone` 零拷贝

## 方案
- A. 压缩 NTFS 分 500G（保留双系统）
- B. 整盘格式化 btrfs 全给 VM（选 btrfs 为 reflink）
- C. 不动盘改 `WINVM_DIR` 配额
- 结论：不要 `create 500G` 再 `snapshot`，master 会直接 500G（`stat -c %s` 逻辑大小，`du -h` 实占），`instances 500G + master 500G = 1T` 会打爆 509G 剩余。正确：`create 64G -> snapshot -> clone -> resize 500G`，进 Windows 再 `diskpart extend`。

## 尝试 Linux 缩 NTFS
```bash
paru -S ntfsresize # 失败：Arch 2026.9.28 已拆包，ntfs-3g Optional Deps: ntfsprogs
paru -S ntfsprogs  # 正确，ntfsresize 在此包
sudo ntfsresize --info --force /dev/nvme0n1p4
# 报错：Cluster accounting failed: extra cluster in $Bitmap (51 mismatches)
# Filesystem check failed! Run chkdsk /f on Windows then reboot it TWICE!
```
判定 `$Bitmap` 不一致，需进 Windows `chkdsk C: /f` 重启两次，`ntfsfix` 无法修复。需关闭快速启动后真关机再操作。

## 改为扬盘重建（用户决策）
```bash
lsblk -o NAME,SIZE,MODEL
sudo wipefs -a /dev/nvme0n1
sudo sgdisk --zap-all /dev/nvme0n1
sudo parted /dev/nvme0n1 mklabel gpt
sudo parted -a optimal /dev/nvme0n1 mkpart primary btrfs 0% 100%
sudo parted /dev/nvme0n1 print
sudo mkfs.btrfs -L winvm -f /dev/nvme0n1p1
sudo blkid /dev/nvme0n1p1
sudo mkdir -p /mnt/winvm
# /etc/fstab: UUID=xxx /mnt/winvm btrfs defaults,noatime,compress=zstd 0 0
sudo mount -a; df -hT /mnt/winvm
sudo chown ryu:ryu /mnt/winvm
```

## 迁移事故
`rsync 3.5.2` 不支持 `--reflink=auto`：
```
rsync: --reflink=auto: unknown option (code 1) at main.c(1917)
```
未拷数据即执行 `mv ~/.local/share/winvm ~/.local/share/winvm.bak; ln -s /mnt/winvm ~/.local/share/winvm`，导致 `/mnt/winvm` 空（0B），`winvm list/master` 无镜像。数据留存于 `~/.local/share/winvm.bak`（48G instances + 20G master），`readlink -f ~/.local/share/winvm -> /mnt/winvm`。网络排查 `ip/nmcli/iw` 显示 `enp2s0+wlp3s0+winvm-win1/win3` 全 connected，WiFi `ImmortalWrt -19dBm 100%`，排除网络问题。

修复：
```bash
rsync -aHAX --exclude=winvm ~/.local/share/winvm.bak/ /mnt/winvm/
# 或 btrfs reflink：cp -a --reflink=auto ~/.local/share/winvm.bak/instances /mnt/winvm/
du -sh /mnt/winvm/* ~/.local/share/winvm.bak/*
winvm list; winvm master
```

## 当前状态
- 新盘 `/mnt/winvm 931G btrfs` 已挂载，`~/.local/share/winvm -> /mnt/winvm` 生效
- 待从 bak 回拷完成，bak 保留勿删，验证后可删
- 后续：黄金镜像保持 64G，新实例 `WINVM_DIR=/mnt/winvm winvm clone winX; winvm resize winX 500G`

## 教训
- Arch 2026 `ntfs-3g` 拆包，`ntfsresize` 在 `ntfsprogs`
- 缩 NTFS 前必 `chkdsk /f`，`ntfsfix` 不治本
- `rsync --reflink` 非所有版本可用，优先 `cp --reflink=auto`，迁移前先 `du -sh` 验证
