#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build"
ARTIFACTS_DIR="${BUILD_DIR}/artifacts"
KERNEL_BRANCH="${KERNEL_BRANCH:-linux-6.18.y}"

mkdir -p "${BUILD_DIR}" "${ARTIFACTS_DIR}"

if [[ -f "${ARTIFACTS_DIR}/Image" && -f "${ARTIFACTS_DIR}/rk3528-radxa-e20c.dtb" && -f "${ARTIFACTS_DIR}/kernel.release" && -d "${ARTIFACTS_DIR}/modules/lib/modules" ]]; then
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
    "CONFIG_TCP_CONG_BBR=y"
    "CONFIG_DEFAULT_BBR=y"
    "CONFIG_IP_MULTIPLE_TABLES=y"
    "CONFIG_IPV6_MULTIPLE_TABLES=y"
    "CONFIG_WIREGUARD=m"
    "CONFIG_PPPOE=m"
    "CONFIG_TUN=y"
    "CONFIG_ZRAM=y"
)
MISSING_COUNT=0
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
