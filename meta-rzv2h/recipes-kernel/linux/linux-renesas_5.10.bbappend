DESCRIPTION = "Linux kernel for the OneKiwi RZ/V2H based board"

COMPATIBLE_MACHINE_rzv2h = "(onekiwi-rzv2h-dev|onekiwi-rzv2h-4gb|onekiwi-rzv2h-8gb|onekiwi-rzv2h-16gb|rzv2h-dev|rzv2h-evk-alpha|rzv2h-evk-ver1)"

KERNEL_URL = "git://github.com/OneKiwiEmbedded/renesas-rz-linux.git"
BRANCH = "sdk-v5.20-rzv2h-5.10-cip17"
SRCREV = "da5b71c239adadc6e5720036c4788c806132807c"

LINUX_VERSION = "5.10.145-cip17"

SRC_URI_remove = " \
	file://0001-Fixed-an-issue-that-caused-flicker-when-outputting-t.patch \
"

FILESEXTRAPATHS_prepend := "${THISDIR}/${PN}/:"

# Camera stack (NVP6324 + CRU/CSI2 + DTS) lives in meta-onekiwi.
SRC_URI_append = " \
	file://0001-rollback-cru.patch \
	file://udl.cfg \
"

do_configure_append() {
    echo "CONFIG_DRM_UDL=y" >> ${B}/.config
    echo "CONFIG_DRM_FBDEV_EMULATION=y" >> ${B}/.config
    echo "CONFIG_DRM_KMS_FB_HELPER=y" >> ${B}/.config
}
