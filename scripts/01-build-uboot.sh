#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build"
ARTIFACTS_DIR="${BUILD_DIR}/artifacts"
UBOOT_VERSION="${UBOOT_VERSION:-v2025.10}"

mkdir -p "${BUILD_DIR}" "${ARTIFACTS_DIR}"

if [[ -f "${ARTIFACTS_DIR}/u-boot-rockchip.bin" ]]; then
    echo "==> Using cached U-Boot artifact: ${ARTIFACTS_DIR}/u-boot-rockchip.bin"
    exit 0
fi

echo "==> [1/3] Fetching Rockchip rkbin (RK3528 TPL + BL31)..."
if [[ ! -d "${BUILD_DIR}/rkbin" ]]; then
    git clone --depth=1 https://github.com/rockchip-linux/rkbin.git "${BUILD_DIR}/rkbin"
fi

ROCKCHIP_TPL="$(ls -1 "${BUILD_DIR}/rkbin"/bin/rk35/rk3528_ddr_1056MHz_v*.bin | sort -V | tail -n1)"
BL31="$(ls -1 "${BUILD_DIR}/rkbin"/bin/rk35/rk3528_bl31_v*.elf | sort -V | tail -n1)"
echo "    TPL : ${ROCKCHIP_TPL}"
echo "    BL31: ${BL31}"

echo "==> [2/3] Fetching mainline U-Boot (${UBOOT_VERSION})..."
if [[ ! -d "${BUILD_DIR}/u-boot" ]]; then
    git clone --depth=1 --branch "${UBOOT_VERSION}" https://github.com/u-boot/u-boot.git "${BUILD_DIR}/u-boot"
fi

echo "==> [3/3] Building U-Boot for Radxa E20C (radxa-e20c-rk3528_defconfig)..."
cd "${BUILD_DIR}/u-boot"
make CROSS_COMPILE=aarch64-linux-gnu- radxa-e20c-rk3528_defconfig
make -j"$(nproc)" \
    CROSS_COMPILE=aarch64-linux-gnu- \
    ROCKCHIP_TPL="${ROCKCHIP_TPL}" \
    BL31="${BL31}"

cp -v u-boot-rockchip.bin "${ARTIFACTS_DIR}/u-boot-rockchip.bin"
echo "==> U-Boot build complete."
