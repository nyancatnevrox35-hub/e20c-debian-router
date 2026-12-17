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
