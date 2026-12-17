#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build"
ARTIFACTS_DIR="${BUILD_DIR}/artifacts"
ROOTFS_DIR="${BUILD_DIR}/rootfs"

DEBIAN_RELEASE="${DEBIAN_RELEASE:-trixie}"
DEBIAN_MIRROR="${DEBIAN_MIRROR:-http://deb.debian.org/debian}"
HOSTNAME_VAL="${HOSTNAME_VAL:-e20c}"
ROOT_KEY="$(bash "${ROOT_DIR}/scripts/root-public-key.sh")"
TIMEZONE="${TIMEZONE:-Asia/Shanghai}"

PACKAGES=(
    systemd
    systemd-sysv
    systemd-timesyncd
    firmware-realtek
    udev
    dbus
    openssh-server
    ca-certificates
    curl
    wget
    nano
    vim-tiny
    htop
    iproute2
    iputils-ping
    bind9-dnsutils
    ethtool
    tcpdump
    mtr-tiny
    iperf3
    kmod
    locales
    tzdata
    cloud-guest-utils
    e2fsprogs
    parted
    fdisk
    nftables
    conntrack
    dnsmasq
    ppp
    wireguard-tools
    iptables
)

INCLUDE_CSV="$(IFS=,; echo "${PACKAGES[*]}")"

echo "==> [1/4] Bootstrapping official Debian ARM64 (${DEBIAN_RELEASE}) via mmdebstrap..."
sudo rm -rf "${ROOTFS_DIR}"
mkdir -p "${ROOTFS_DIR}"

sudo mmdebstrap \
    --arch=arm64 \
    --variant=minbase \
    --components=main,non-free-firmware \
    --include="${INCLUDE_CSV}" \
    "${DEBIAN_RELEASE}" \
    "${ROOTFS_DIR}" \
    "${DEBIAN_MIRROR}"

echo "==> [2/4] Installing kernel modules and rootfs overlay..."
sudo cp -a --no-preserve=ownership "${ARTIFACTS_DIR}/modules/lib/modules" "${ROOTFS_DIR}/lib/"
sudo cp -a --no-preserve=ownership "${ROOT_DIR}/rootfs-overlay/." "${ROOTFS_DIR}/"
sudo chown 0:0 "${ROOTFS_DIR}"
sudo install -m 0755 "${ROOT_DIR}/scripts/firstboot-resize.sh" "${ROOTFS_DIR}/usr/local/sbin/firstboot-resize.sh"
sudo install -m 0755 "${ROOT_DIR}/scripts/wait-router-nics.sh" "${ROOTFS_DIR}/usr/local/sbin/wait-router-nics.sh"
sudo install -m 0755 "${ROOT_DIR}/scripts/setup-pppoe.sh" "${ROOTFS_DIR}/usr/local/sbin/setup-pppoe"

echo "==> [3/4] Configuring hostname, apt sources, SSH, fstab, and services..."
echo "${HOSTNAME_VAL}" | sudo tee "${ROOTFS_DIR}/etc/hostname" >/dev/null
cat <<EOF | sudo tee "${ROOTFS_DIR}/etc/hosts" >/dev/null
127.0.0.1   localhost
127.0.1.1   ${HOSTNAME_VAL}
::1         localhost ip6-localhost ip6-loopback
EOF

cat <<EOF | sudo tee "${ROOTFS_DIR}/etc/apt/sources.list" >/dev/null
deb ${DEBIAN_MIRROR} ${DEBIAN_RELEASE} main contrib non-free non-free-firmware
deb ${DEBIAN_MIRROR} ${DEBIAN_RELEASE}-updates main contrib non-free non-free-firmware
deb http://security.debian.org/debian-security ${DEBIAN_RELEASE}-security main contrib non-free non-free-firmware
EOF

sudo mkdir -p "${ROOTFS_DIR}/etc/ssh/sshd_config.d"
cat <<'EOF' | sudo tee "${ROOTFS_DIR}/etc/ssh/sshd_config.d/10-root-login.conf" >/dev/null
AllowUsers root
PermitRootLogin prohibit-password
PubkeyAuthentication yes
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
EOF
sudo install -d -m 0700 "${ROOTFS_DIR}/root/.ssh"
printf '%s\n' "$ROOT_KEY" | sudo install -m 0600 /dev/stdin "${ROOTFS_DIR}/root/.ssh/authorized_keys"

cat <<'EOF' | sudo tee "${ROOTFS_DIR}/etc/fstab" >/dev/null
PARTUUID=5452574f-02  /      ext4  defaults,noatime,commit=60,errors=remount-ro  0  1
PARTUUID=5452574f-01  /boot  ext4  defaults,noatime,nofail                       0  2
tmpfs                 /tmp   tmpfs defaults,nosuid,nodev,size=128M               0  0
EOF

# Point /etc/resolv.conf to local dnsmasq
sudo rm -f "${ROOTFS_DIR}/etc/resolv.conf"
cat <<'EOF' | sudo tee "${ROOTFS_DIR}/etc/resolv.conf" >/dev/null
nameserver 127.0.0.1
nameserver 223.5.5.5
EOF

echo "==> [4/4] Running in-chroot configuration..."
sudo chroot "${ROOTFS_DIR}" /bin/bash -euo pipefail -c "
    passwd -l root
    ln -sf /usr/share/zoneinfo/${TIMEZONE} /etc/localtime
    echo '${TIMEZONE}' > /etc/timezone
    sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
    locale-gen
    echo 'LANG=en_US.UTF-8' > /etc/default/locale

    systemctl enable systemd-networkd.service
    systemctl enable systemd-timesyncd.service
    systemctl enable ssh.service
    systemctl enable nftables.service
    systemctl enable router-offload.service
    systemctl enable dnsmasq.service
    systemctl enable zram-swap.service
    systemctl enable firstboot-resize.service
    systemctl disable systemd-resolved.service 2>/dev/null || true

    # Validate Debian's effective configuration before removing the temporary keys.
    install -d -m 0755 /run/sshd
    ssh-keygen -A
    /usr/sbin/sshd -T > /tmp/sshd-effective
    for setting in 'allowusers root' 'authenticationmethods publickey' 'passwordauthentication no' 'pubkeyauthentication yes' 'usepam yes'; do
        grep -qxF \"\$setting\" /tmp/sshd-effective
    done
    grep -qxE 'permitrootlogin (without-password|prohibit-password)' /tmp/sshd-effective

    # Regenerate SSH host keys on first boot instead of baking static keys
    rm -f /etc/ssh/ssh_host_*
    cat <<'EOS' > /etc/systemd/system/ssh-keygen-firstboot.service
[Unit]
Description=Generate SSH host keys on first boot
Before=ssh.service
ConditionPathExistsGlob=!/etc/ssh/ssh_host_*_key

[Service]
Type=oneshot
ExecStart=/usr/bin/ssh-keygen -A

[Install]
WantedBy=multi-user.target
EOS
    systemctl enable ssh-keygen-firstboot.service

    apt-get clean
    rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*
"

echo "==> Debian ARM64 rootfs build complete."
