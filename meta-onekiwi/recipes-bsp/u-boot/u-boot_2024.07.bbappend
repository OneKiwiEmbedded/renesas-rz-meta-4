FILESEXTRAPATHS:prepend := "${THISDIR}/${PN}:"

# OneKiwi U-Boot 2024.07 (SDK 6.0): renesas-rz-uboot-4, same tree as the 4GB/8GB
# SDK 6.0 builds (onekiwi-rzv2h-8gb board + OpenCVA/Codec firmware load at
# 0xA8000000 / 0xAFD00000, matching the 8GB DTS reserved-memory).
UBOOT_URI = "git://github.com/OneKiwiEmbedded/renesas-rz-uboot-4.git;protocol=https"
UBOOT_BRANCH = "v2024.07/rz_dev_v2h"

# Tell bitbake to always fetch the latest commit from the custom branch
UBOOT_REV:rzv2h-family = "${AUTOREV}"
SRCREV = "${AUTOREV}"
