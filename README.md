# Radxa E20C (RK3528) 官方 Debian ARM64 软路由固件构建工程

本仓库通过 **GitHub Actions** 在云端自动编译并打包适用于 **Radxa E20C** 的纯净 **Debian ARM64** 软路由与轻量服务器固件，本地不产生任何编译垃圾文件。

## 固件特性
- **底层引导**：主线 U-Boot（`radxa-e20c-rk3528_defconfig`）+ Rockchip `rkbin`（RK3528 DDR TPL + BL31）
- **定制内核**：主线 Linux LTS（默认 `linux-6.18.y`），基于实机提取的 [kernel-base.config](config/kernel-base.config) 叠加 [kernel-router.fragment](config/kernel-router.fragment)，开启：
  - 双千兆网口驱动（板载 `rk_gmac-dwmac` 固定为 `lan0`，PCIe `r8169` 固定为 `wan0`）
  - 为缺少 PCIe 支持的 6.18 内核回移 [RK3528 控制器](https://github.com/torvalds/linux/commit/263fac6b09b42a1b077c21354370d38758237ab0)和 [E20C 板级配置](https://github.com/torvalds/linux/commit/047bac0be317e68b89d0deed4f659f8e080df6e8)，构建时检查 GMAC、PCIe 和 PHY 均已启用
  - `nftables` + NAT + **Software Flow Offload** + TCP MSS Clamping
  - **TCP BBR + FQ** 拥塞控制
  - **PPPoE** 宽带拨号支持
  - **WireGuard + TUN/TAP** 内核模块与工具
  - **ZRAM (512 MiB LZ4)** 内存压缩交换
  - FAT32 默认码页 CP437、ISO-8859-1 和 UTF-8 支持
- **用户态系统**：直接通过 `mmdebstrap` 从 Debian 官方源拉取纯净 **Debian 13 (Trixie) ARM64**（可在 Actions 触发时切换为 `bookworm` / `testing`）
- **网卡与时钟** 安装 `firmware-realtek`，检查 RTL8111H 所需的 `rtl8168h-2.fw`，并启用 `systemd-timesyncd` 联网校时。
- **登录** 仅允许 root 通过 SSH 公钥登录。保留必要的系统服务账户，无普通登录用户。root 密码已锁定，TTL 串口可查看启动日志，无法用密码登录。
- **整卡自动扩容** 首次开机由 `firstboot-resize.service` 自动将 `/` 根分区扩容至可用空间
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
2. 点击 **Run workflow**，在 `root_ssh_public_key` 中填入一整行 OpenSSH 公钥（如 `ssh-ed25519 AAAA…`）。也可以在仓库 **Settings → Secrets and variables → Actions → Variables** 设置 `ROOT_SSH_PUBLIC_KEY`，供手动构建和标签构建使用。手动输入优先。只提供 `.pub` 文件内容，保管好对应私钥。缺少有效公钥时构建会停止。
3. 等待约 15–25 分钟编译完成，在任务底部的 **Artifacts** 中下载 `radxa-e20c-debian-trixie-firmware`（内含 `.img.xz` 与 `.sha256`）

每份镜像只授权构建时指定的公钥。不要将个人镜像当作通用固件分发。推送 `v*` 标签会自动创建 Release。

### 3. 烧录与首次开机
1. 使用 **BalenaEtcher**、**Raspberry Pi Imager** 或 **Rufus** 将 `.img.xz` 直接写入 64 GB TF 卡
2. 插入 Radxa E20C，网线接 **LAN 口**（丝印 LAN）到电脑，**WAN 口**（丝印 WAN）接光猫/上级路由，通电开机
3. 电脑自动获得 `192.168.1.x` 地址后，SSH 登录：
   ```powershell
   ssh root@192.168.1.1
   ```
   若 SSH 未自动选择正确的私钥，请用 `ssh -i <私钥路径> root@192.168.1.1`。重刷后主机密钥会重新生成，遇到指纹变化请先通过可信渠道核对。丢失登录私钥时，可离线替换 SD 卡根分区的 `/root/.ssh/authorized_keys`（属主 root，权限 0600）。
4. 验证整卡自动扩容和路由状态：
   ```bash
   df -h /
   nft list ruleset
   systemctl status nftables router-offload
   nft list flowtable inet router ft
   ethtool -i wan0
   timedatectl timesync-status
   ss -ti
   conntrack -S
   ip -br addr
   swapon --show
   ```

### 4. 配置 PPPoE 宽带拨号（如光猫已改桥接）
默认 `wan0` 使用 DHCP。需要拨号时，把下面的示例账号换成自己的账号，按提示输入密码。输入时不回显。再次运行会更新账号并重启拨号，不重启 LAN。
```bash
setup-pppoe 'account@example.com'
systemctl status pppoe-wan
```
账号和密码存放在 `/etc/ppp/peers/wan-pppoe`（root，0600）。为兼容旧脚本仍接受第二个密码参数，但可能在命令历史和进程参数中留下密码，建议用提示输入。

如需切回 WAN 口 DHCP：
```bash
setup-pppoe --disable
```
切回 DHCP 时会删除本脚本保存的拨号凭据和 WAN 覆盖配置，原有 `21-wan.network` 保持不变。

### 5. 网络启动与 IPv6

- 启动时只等 `lan0` 的 IPv4 地址，等待上限 10 秒。WAN 断线时电脑也能从 LAN 获取地址。如果上游同样使用 `192.168.1.0/24`，应先区分两个网段，并同步修改 LAN 地址、dnsmasq 地址池和防火墙中的 IPv4 源网段。
- `wan0` 或 `ppp0` 向上游申请 DHCPv6-PD。上游提供可用前缀和 IPv6 路由时，`lan0` 广播一个 /64，客户端可通过 SLAAC 获取地址。仅对 LAN 的 IPv4 流量执行地址转换，不启用 NAT66。DNS 由 dnsmasq 提供，转发服务器见 `/etc/dnsmasq.d/lan.conf`。
- 基础防火墙先启动。双网口尚未出现或加速规则加载失败时，`router-offload.service` 每 10 秒重试，不阻塞基础防火墙。可用 `journalctl -u router-offload -b` 查看原因。
