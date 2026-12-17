#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build"
ARTIFACTS_DIR="${BUILD_DIR}/artifacts"
ROOTFS_DIR="${BUILD_DIR}/rootfs"
OUT_DIR="${ROOT_DIR}/out"

DEBIAN_RELEASE="${DEBIAN_RELEASE:-trixie}"
KERNEL_RELEASE="$(cat "${ARTIFACTS_DIR}/kernel.release")"
BUILD_DATE="$(date +%Y%m%d)"
IMG_NAME="radxa-e20c-debian-${DEBIAN_RELEASE}-linux-${KERNEL_RELEASE}-${BUILD_DATE}.img"
IMG_PATH="${OUT_DIR}/${IMG_NAME}"

mkdir -p "${OUT_DIR}"

ROOTFS_MB="$(sudo du -sm "${ROOTFS_DIR}" | awk '{print $1}')"
# Layout: 32 MiB bootloader + 256 MiB /boot + (rootfs + 512 MiB headroom)
ROOT_PART_MB=$(( ROOTFS_MB + 512 ))
TOTAL_MB=$(( 32 + 256 + ROOT_PART_MB ))
if (( TOTAL_MB < 1536 )); then
    TOTAL_MB=1536
fi

echo "==> [1/5] Creating ${TOTAL_MB} MiB raw image: ${IMG_NAME}"
rm -f "${IMG_PATH}" "${IMG_PATH}.xz" "${IMG_PATH}.xz.sha256"
truncate -s "${TOTAL_MB}M" "${IMG_PATH}"

echo "==> [2/5] Writing MBR partition table (Disk ID 0x5452574f)..."
# 32 MiB = 65536 sectors, 256 MiB = 524288 sectors
sfdisk "${IMG_PATH}" <<'EOF'
label: dos
label-id: 0x5452574f
unit: sectors

start=65536,  size=524288, type=83, bootable
start=589824,              type=83
EOF

echo "==> [3/5] Writing U-Boot (u-boot-rockchip.bin at sector 64)..."
dd if="${ARTIFACTS_DIR}/u-boot-rockchip.bin" of="${IMG_PATH}" bs=512 seek=64 conv=fsync,notrunc

echo "==> [4/5] Formatting and populating /boot and / partitions..."
LOOP_DEV="$(sudo losetup --show -fP "${IMG_PATH}")"
BOOT_MNT="${BUILD_DIR}/mnt-boot"
ROOT_MNT="${BUILD_DIR}/mnt-root"

cleanup() {
    sudo umount -lf "${BOOT_MNT}" 2>/dev/null || true
    sudo umount -lf "${ROOT_MNT}" 2>/dev/null || true
    sudo losetup -d "${LOOP_DEV}" 2>/dev/null || true
}
trap cleanup EXIT

# Keep /boot readable by older U-Boot ext4 implementations.
sudo mkfs.ext4 -F -L boot -O ^metadata_csum,^orphan_file "${LOOP_DEV}p1"
sudo mkfs.ext4 -F -L rootfs "${LOOP_DEV}p2"

mkdir -p "${BOOT_MNT}" "${ROOT_MNT}"
sudo mount "${LOOP_DEV}p1" "${BOOT_MNT}"
sudo mount "${LOOP_DEV}p2" "${ROOT_MNT}"

# Populate /boot with Image, DTB, and extlinux.conf
sudo mkdir -p "${BOOT_MNT}/dtbs/rockchip" "${BOOT_MNT}/extlinux"
sudo cp -v "${ARTIFACTS_DIR}/Image" "${BOOT_MNT}/Image"
sudo cp -v "${ARTIFACTS_DIR}/rk3528-radxa-e20c.dtb" "${BOOT_MNT}/dtbs/rockchip/rk3528-radxa-e20c.dtb"
sudo cp -v "${ARTIFACTS_DIR}/kernel.config" "${BOOT_MNT}/config-${KERNEL_RELEASE}"

cat <<EOF | sudo tee "${BOOT_MNT}/extlinux/extlinux.conf" >/dev/null
default debian
timeout 10

label debian
    menu label Debian ARM64 (${DEBIAN_RELEASE}) - Linux ${KERNEL_RELEASE}
    kernel /Image
    fdt /dtbs/rockchip/rk3528-radxa-e20c.dtb
    append coherent_pool=2M console=tty1 console=ttyS0,1500000 earlycon=uart8250,mmio32,0xff9f0000 root=PARTUUID=5452574f-02 rw rootwait
EOF

# Populate /
sudo cp -a "${ROOTFS_DIR}/." "${ROOT_MNT}/"

echo "==> Running in-image static self-verification..."
for f in \
    "${BOOT_MNT}/Image" \
    "${BOOT_MNT}/dtbs/rockchip/rk3528-radxa-e20c.dtb" \
    "${BOOT_MNT}/extlinux/extlinux.conf" \
    "${BOOT_MNT}/config-${KERNEL_RELEASE}" \
    "${ROOT_MNT}/etc/nftables.conf" \
    "${ROOT_MNT}/etc/systemd/system/nftables.service" \
    "${ROOT_MNT}/etc/systemd/system/sysinit.target.wants/nftables.service" \
    "${ROOT_MNT}/etc/systemd/system/multi-user.target.wants/router-offload.service" \
    "${ROOT_MNT}/etc/nftables-offload.conf" \
    "${ROOT_MNT}/etc/systemd/system/multi-user.target.wants/zram-swap.service" \
    "${ROOT_MNT}/etc/systemd/system/multi-user.target.wants/firstboot-resize.service" \
    "${ROOT_MNT}/etc/systemd/system/systemd-networkd-wait-online.service.d/10-lan.conf" \
    "${ROOT_MNT}/etc/systemd/network/20-lan.network" \
    "${ROOT_MNT}/etc/systemd/network/21-wan.network" \
    "${ROOT_MNT}/etc/systemd/network/22-pppoe.network" \
    "${ROOT_MNT}/usr/local/sbin/setup-pppoe" \
    "${ROOT_MNT}/usr/local/sbin/firstboot-resize.sh"; do
    if [[ ! -e "${f}" && ! -L "${f}" ]]; then
        echo "ERROR: Missing expected file in image: ${f}" >&2
        exit 1
    fi
done
# Debian 12 and 13 resolve /lib through the image's merged /usr layout.
sudo chroot "${ROOT_MNT}" /usr/bin/test -s /lib/firmware/rtl_nic/rtl8168h-2.fw
sudo systemctl --root="${ROOT_MNT}" is-enabled --quiet systemd-timesyncd.service
for path in / /etc /etc/systemd/system /etc/nftables.conf /usr/lib/modules /root /root/.ssh /root/.ssh/authorized_keys; do
    if [[ "$(sudo stat -c '%u:%g' "${ROOT_MNT}$path")" != 0:0 ]]; then
        echo "Wrong owner in image: $path" >&2
        exit 1
    fi
done
[[ "$(sudo stat -c '%a' "${ROOT_MNT}/root/.ssh")" == 700 ]]
[[ "$(sudo stat -c '%a' "${ROOT_MNT}/root/.ssh/authorized_keys")" == 600 ]]
bash "${ROOT_DIR}/scripts/root-public-key.sh" | sudo cmp - "${ROOT_MNT}/root/.ssh/authorized_keys"
grep -qxF "CONFIG_NF_FLOW_TABLE=y" "${BOOT_MNT}/config-${KERNEL_RELEASE}"
grep -qxF "CONFIG_NFT_FLOW_OFFLOAD=y" "${BOOT_MNT}/config-${KERNEL_RELEASE}"
grep -qxF "CONFIG_NLS_CODEPAGE_437=y" "${BOOT_MNT}/config-${KERNEL_RELEASE}"
sync

cleanup
trap - EXIT

# Verify Rockchip U-Boot headers on raw image (avoid SIGPIPE under pipefail)
RK_MAGIC="$(dd if="${IMG_PATH}" bs=1 skip=$((64 * 512)) count=4 status=none)"
FDT_MAGIC="$(dd if="${IMG_PATH}" bs=1 skip=$((16384 * 512)) count=4 status=none | od -An -tx1 | tr -d ' \n')"
if [[ "${RK_MAGIC}" != "RKNS" || "${FDT_MAGIC}" != "d00dfeed" ]]; then
    echo "ERROR: Invalid U-Boot header (RK_MAGIC=${RK_MAGIC}, FDT_MAGIC=${FDT_MAGIC})" >&2
    exit 1
fi
echo "    U-Boot & partition static verification passed."

echo "==> [5/5] Compressing image (.img.xz) and generating SHA256..."
xz -T0 -6 -v "${IMG_PATH}"
xz -t "${IMG_PATH}.xz"
(
    cd "${OUT_DIR}"
    sha256sum "${IMG_NAME}.xz" > "${IMG_NAME}.xz.sha256"
)

ls -lh "${OUT_DIR}"
echo "==> Firmware image ready: ${IMG_PATH}.xz"
