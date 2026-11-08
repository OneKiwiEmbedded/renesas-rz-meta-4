#!/bin/bash
# Build nvp_egl4 with the Yocto SDK (same toolchain as the surround_view app).
# Usage: SDK=/opt/poky/3.1.31 ./build.sh     (default SDK=/opt/poky/3.1.31)
set -e
SDK=${SDK:-/opt/poky/3.1.31}
CC=$SDK/sysroots/x86_64-pokysdk-linux/usr/bin/aarch64-poky-linux/aarch64-poky-linux-gcc
SYSROOT=$SDK/sysroots/aarch64-poky-linux
[ -x "$CC" ] || { echo "compiler not found: $CC (set SDK=...)"; exit 1; }
cd "$(dirname "$0")"
$CC --sysroot=$SYSROOT -O2 -Wall -DWL_EGL_PLATFORM=1 -DEGL_API_WL \
	nvp_egl4.c -o nvp_egl4 \
	-lwayland-client -lwayland-egl -lEGL -lGLESv2
file nvp_egl4 2>/dev/null || true
ls -l nvp_egl4
echo "OK. Copy to the board: scp nvp_egl4 root@<board>:/home/root/"
