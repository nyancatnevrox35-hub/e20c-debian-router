#!/bin/bash
set -euo pipefail

ROOT_DEV="$(findmnt -n -o SOURCE /)"
if [[ "${ROOT_DEV}" == "/dev/root" || ! -b "${ROOT_DEV}" ]]; then
    ROOT_DEV="$(blkid -t PARTUUID=5452574f-02 -o device | head -n1)"
fi
if [[ ! -b "${ROOT_DEV}" ]]; then
    echo "Could not resolve block device for root filesystem: ${ROOT_DEV}" >&2
    exit 1
fi

PARENT_NAME="$(lsblk -no pkname "${ROOT_DEV}" | head -n1)"
PART_NUM="$(cat "/sys/class/block/$(basename "${ROOT_DEV}")/partition")"
PARENT_DEV="/dev/${PARENT_NAME}"

echo "Expanding ${ROOT_DEV} (disk ${PARENT_DEV}, partition ${PART_NUM})..."

# growpart returns 1 when the partition is already at maximum size
growpart "${PARENT_DEV}" "${PART_NUM}" || { rc=$?; [[ "$rc" == 1 ]] || exit "$rc"; }
resize2fs "${ROOT_DEV}"

touch /etc/firstboot-resized
systemctl disable firstboot-resize.service || true
echo "Root filesystem expansion complete."
