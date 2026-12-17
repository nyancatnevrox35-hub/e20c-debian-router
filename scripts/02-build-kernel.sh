#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build"
ARTIFACTS_DIR="${BUILD_DIR}/artifacts"
KERNEL_BRANCH="${KERNEL_BRANCH:-linux-6.18.y}"

mkdir -p "${BUILD_DIR}" "${ARTIFACTS_DIR}"

verify_dtb() {
    local node
    for node in ethernet@ffbe0000 pcie@fe000000 phy@ffdc0000; do
        if [[ "$(fdtget -t s "$1" "/soc/$node" status)" != okay ]]; then
            echo "Missing or disabled E20C device: $node" >&2
            return 1
        fi
    done
}

if [[ -f "${ARTIFACTS_DIR}/Image" && -f "${ARTIFACTS_DIR}/kernel.config" && -f "${ARTIFACTS_DIR}/kernel.release" && -d "${ARTIFACTS_DIR}/modules/lib/modules" ]] &&
    grep -qxF 'CONFIG_NLS_CODEPAGE_437=y' "${ARTIFACTS_DIR}/kernel.config" &&
    grep -qxF 'CONFIG_NLS_UTF8=y' "${ARTIFACTS_DIR}/kernel.config" &&
    verify_dtb "${ARTIFACTS_DIR}/rk3528-radxa-e20c.dtb"; then
    echo "==> Using cached Linux kernel artifacts ($(cat "${ARTIFACTS_DIR}/kernel.release"))"
    exit 0
fi

echo "==> [1/4] Fetching mainline Linux kernel (${KERNEL_BRANCH})..."
if [[ ! -d "${BUILD_DIR}/linux" ]]; then
    git clone --depth=1 --branch "${KERNEL_BRANCH}" \
        https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git \
        "${BUILD_DIR}/linux"
fi

cd "${BUILD_DIR}/linux"
if [[ -n "${KERNEL_REV:-}" && "$(git rev-parse HEAD)" != "$KERNEL_REV" ]]; then
    echo "Kernel checkout differs from the resolved cache revision. Retry with a clean build." >&2
    exit 1
fi

# Backport the SoC controller first, then enable PCIe and its PHY on E20C.
dts=arch/arm64/boot/dts/rockchip
if ! grep -q 'pcie@fe000000' "$dts/rk3528.dtsi"; then
    git apply "${ROOT_DIR}/config/kernel-patches/263fac6b09b4.patch"
fi
if ! grep -q '^&pcie {' "$dts/rk3528-radxa-e20c.dts"; then
    git apply "${ROOT_DIR}/config/kernel-patches/047bac0be317.patch"
fi

echo "==> [2/4] Preparing kernel config (E20C reference + router fragment)..."
cp "${ROOT_DIR}/config/kernel-base.config" .config
ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
    ./scripts/kconfig/merge_config.sh -m .config "${ROOT_DIR}/config/kernel-router.fragment"
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig

echo "==> Verifying mandatory router & hardware Kconfig options..."
REQUIRED_KCONFIGS=(
    "CONFIG_ARCH_ROCKCHIP=y"
    "CONFIG_DWMAC_ROCKCHIP=y"
    "CONFIG_R8169=y"
    "CONFIG_FW_LOADER=y"
    "CONFIG_PCIE_ROCKCHIP_DW_HOST=y"
    "CONFIG_PHY_ROCKCHIP_NANENG_COMBO_PHY=y"
    "CONFIG_NETFILTER_INGRESS=y"
    "CONFIG_NF_TABLES=y"
    "CONFIG_NF_TABLES_INET=y"
    "CONFIG_NF_FLOW_TABLE=y"
    "CONFIG_NF_FLOW_TABLE_INET=y"
    "CONFIG_NFT_FLOW_OFFLOAD=y"
    "CONFIG_NFT_MASQ=y"
    "CONFIG_NFT_NAT=y"
    "CONFIG_NFT_CT=y"
    "CONFIG_NFT_TPROXY=y"
    "CONFIG_NF_CONNTRACK_MARK=y"
    "CONFIG_NF_CT_NETLINK=y"
    "CONFIG_INET_TCP_DIAG=y"
    "CONFIG_TCP_CONG_BBR=y"
    "CONFIG_DEFAULT_BBR=y"
    "CONFIG_IP_MULTIPLE_TABLES=y"
    "CONFIG_IPV6_MULTIPLE_TABLES=y"
    "CONFIG_WIREGUARD=m"
    "CONFIG_PPPOE=m"
    "CONFIG_TUN=y"
    "CONFIG_ZRAM=y"
    "CONFIG_VFAT_FS=y"
    "CONFIG_FAT_DEFAULT_CODEPAGE=437"
    "CONFIG_NLS_CODEPAGE_437=y"
    "CONFIG_NLS_ISO8859_1=y"
    "CONFIG_NLS_UTF8=y"
)
MISSING_COUNT=0
if grep -qxF 'CONFIG_FW_LOADER_USER_HELPER_FALLBACK=y' .config; then
    echo "ERROR: Forced userspace firmware fallback is still enabled." >&2
    exit 1
fi
for opt in "${REQUIRED_KCONFIGS[@]}"; do
    if ! grep -qxF "${opt}" .config; then
        echo "ERROR: Required kernel config missing after olddefconfig: ${opt}" >&2
        MISSING_COUNT=$((MISSING_COUNT + 1))
    fi
done
if (( MISSING_COUNT > 0 )); then
    echo "Aborting kernel build due to ${MISSING_COUNT} missing Kconfig option(s)." >&2
    exit 1
fi
echo "    All ${#REQUIRED_KCONFIGS[@]} required Kconfig options verified."

KERNEL_RELEASE="$(make -s ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- kernelrelease)"
echo "    Kernel release: ${KERNEL_RELEASE}"
echo "${KERNEL_RELEASE}" > "${ARTIFACTS_DIR}/kernel.release"

echo "==> [3/4] Compiling Image, modules, and rk3528-radxa-e20c.dtb..."
make -j"$(nproc)" \
    ARCH=arm64 \
    CROSS_COMPILE=aarch64-linux-gnu- \
    Image modules rockchip/rk3528-radxa-e20c.dtb
verify_dtb "${dts}/rk3528-radxa-e20c.dtb"

echo "==> [4/4] Staging kernel artifacts and modules..."
rm -rf "${ARTIFACTS_DIR}/modules"
mkdir -p "${ARTIFACTS_DIR}/modules"
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
    INSTALL_MOD_PATH="${ARTIFACTS_DIR}/modules" \
    INSTALL_MOD_STRIP=1 \
    modules_install

# Remove build/source symlinks that point to the build host
rm -f "${ARTIFACTS_DIR}/modules/lib/modules/${KERNEL_RELEASE}/build" \
      "${ARTIFACTS_DIR}/modules/lib/modules/${KERNEL_RELEASE}/source"

cp -v arch/arm64/boot/Image "${ARTIFACTS_DIR}/Image"
cp -v arch/arm64/boot/dts/rockchip/rk3528-radxa-e20c.dtb "${ARTIFACTS_DIR}/rk3528-radxa-e20c.dtb"
cp -v .config "${ARTIFACTS_DIR}/kernel.config"

echo "==> Kernel build complete."
