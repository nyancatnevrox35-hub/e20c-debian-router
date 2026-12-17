# Radxa E20C (RK3528) 官方 Debian ARM64 软路由固件构建工程

本仓库通过 **GitHub Actions** 在云端自动编译并打包适用于 **Radxa E20C** 的纯净 **Debian ARM64** 软路由与轻量服务器固件，本地不产生任何编译垃圾文件。

## 固件特性
- **底层引导**：主线 U-Boot（`radxa-e20c-rk3528_defconfig`）+ Rockchip `rkbin`（RK3528 DDR TPL + BL31）
- **定制内核**：主线 Linux LTS（默认 `linux-6.18.y`），基于实机提取的 [kernel-base.config](config/kernel-base.config) 叠加 [kernel-router.fragment](config/kernel-router.fragment)，开启：
  - 双千兆网口驱动（板载 `rk_gmac-dwmac` 固定为 `lan0`，PCIe `r8169` 固定为 `wan0`）
  - `nftables` + NAT + **Software Flow Offload** + TCP MSS Clamping
  - **TCP BBR + FQ** 拥塞控制
  - **PPPoE** 宽带拨号支持
  - **WireGuard + TUN/TAP** 内核模块与工具
  - **ZRAM (512 MiB LZ4)** 内存压缩交换
- **用户态系统**：直接通过 `mmdebstrap` 从 Debian 官方源拉取纯净 **Debian 13 (Trixie) ARM64**（可在 Actions 触发时切换为 `bookworm` / `testing`）
- **整卡自动扩容**：打包后的 `.img.xz` 仅约 300–500 MB，首次开机由 `firstboot-resize.service` 自动将 `/` 根分区扩容至整张 64 GB SD 卡
- **SD 卡写寿命优化**：`systemd-journald` 日志仅存内存（`Storage=volatile`）、`/tmp` 挂载 `tmpfs`、`noatime,commit=60` 挂载参数

## 使用方法

### 1. 推送到你的 GitHub 仓库
在本地目录初始化 Git 并推送到你在 GitHub 新建的空仓库（例如 `e20c-debian-router`）：

```powershell
git init -b main
git add .
git commit -m "Initial Radxa E20C Debian ARM64 router build"
git remote add origin https://github.com/<你的用户名>/<你的仓库名>.git
git push -u origin main
```

### 2. 在 GitHub Actions 触发云端编译
1. 打开你的 GitHub 仓库 → **Actions** → 选择 **Build Radxa E20C Debian ARM64 Firmware**
2. 点击右侧 **Run workflow**，按需修改参数（默认 Debian `trixie` + `linux-6.18.y` + 初始 root 密码 `root`）
3. 等待约 15–25 分钟编译完成，在任务底部的 **Artifacts** 中下载 `radxa-e20c-debian-trixie-firmware`（内含 `.img.xz` 与 `.sha256`）

### 3. 烧录与首次开机
1. 使用 **BalenaEtcher**、**Raspberry Pi Imager** 或 **Rufus** 将 `.img.xz` 直接写入 64 GB TF 卡
2. 插入 Radxa E20C，网线接 **LAN 口**（丝印 LAN）到电脑，**WAN 口**（丝印 WAN）接光猫/上级路由，通电开机
3. 电脑自动获得 `192.168.1.x` 地址后，SSH 登录：
   ```powershell
   ssh root@192.168.1.1
   ```
   默认密码为你在 Actions 里设置的密码（默认 `root`），登录后请立刻执行 `passwd` 修改密码。
4. 验证整卡自动扩容和路由状态：
   ```bash
   df -h /
   nft list ruleset
   ip -br addr
   swapon --show
   ```

### 4. 配置 PPPoE 宽带拨号（如光猫已改桥接）
默认 `wan0` 使用 DHCP 自动获取 IP。如果需要 PPPoE 拨号，登录设备后直接运行内置脚本（纯 `systemd` + `pppd`，无 `ifupdown` 冲突）：
```bash
setup-pppoe <宽带账号> <宽带密码>
```
如需切回 WAN 口 DHCP：
```bash
setup-pppoe --disable
```
（防火墙与 NAT 规则已预先放行 `ppp0`、DHCPv6 并开启 TCP MSS 钳制与 Flow Offload。）
