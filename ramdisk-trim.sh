#!/usr/bin/env bash
# Shrink statically-linked recovery tools safely using AERA's UPX binary.
ramdisk="$1"
stage="$2"

[ "$stage" = "--first-call" ] || exit 0
[ -d "$ramdisk" ] || exit 0

upx_bin="vendor/recovery/tools/upx"
if [ -x "$upx_bin" ] && [ -f "$ramdisk/system/bin/7za" ]; then
    chmod 0755 "$ramdisk/system/bin/7za"
    "$upx_bin" --lzma "$ramdisk/system/bin/7za" || true
fi
