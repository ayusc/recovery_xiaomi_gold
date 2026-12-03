#!/usr/bin/env bash
#
# Copyright (C) 2025-2026 The AERA Recovery Project
# SPDX-License-Identifier: Apache-2.0
#

export LC_ALL="C"
export MAINTAINER=Ayus
export AERA_MAINTAINER=Ayus
export AERA_ENABLE_MOBILE_DATA=0
export AERA_ENABLE_WLAN=1
export AERA_ENABLE_ROOT_MANAGER=1
export AERA_ROOT_MODULE_KERNELS=6.6
export AERA_USE_BUSYBOX_BINARY=1
export OF_USE_BUSYBOX_BINARY=1
export AERA_REMOVE_BASH=1
export AERA_REMOVE_ZIP_BINARY=1
export AERA_COMPRESS_EXECUTABLES="/sbin"
export AERA_LOCAL_CALLBACK_SCRIPT="device/xiaomi/gold/ramdisk-trim.sh"

# Apply device-specific UI patches to bootable/recovery
PATCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/patches" && pwd)"
RECOVERY_DIR="bootable/recovery"

if [ -d "$PATCH_DIR" ] && [ -d "$RECOVERY_DIR" ]; then
    for patch in "$PATCH_DIR"/*.patch; do
        [ -f "$patch" ] || continue
        patch_name="$(basename "$patch")"
        if git -C "$RECOVERY_DIR" apply --reverse --check "$patch" >/dev/null 2>&1; then
            echo "vendorsetup: Already applied $patch_name"
        elif git -C "$RECOVERY_DIR" apply --check "$patch" >/dev/null 2>&1; then
            git -C "$RECOVERY_DIR" apply "$patch" && echo "vendorsetup: Applied $patch_name"
        else
            echo "vendorsetup: ERROR - failed clean git apply for $patch_name" >&2
            return 1 2>/dev/null || exit 1
        fi
    done
fi
