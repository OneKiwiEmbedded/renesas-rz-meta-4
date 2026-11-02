FILESEXTRAPATHS_prepend := "${THISDIR}/${PN}:"

# OneKiwi camera stack for RZ/V2H + MYIR MY-CAM004M (Nextchip NVP6324)
#  - nvp6324/        : V4L2 subdev driver + unmodified Nextchip vendor code
#  - rzg2l-csi2.c    : Renesas stock (IMX415 layer) + RX deskew off
#  - rzg2l-dma.c     : Renesas stock (IMX415 layer), CRU full bypass on V2H
SRC_URI_append = " \
    file://nvp6324 \
    file://onekiwi-rzv2h-4gb.dts \
    file://onekiwi-rzv2h-8gb.dts \
    file://rzg2l-csi2.c \
    file://rzg2l-dma.c \
"

do_configure_prepend() {
    rm -rf ${S}/drivers/media/i2c/nvp6324
    cp -r ${WORKDIR}/nvp6324 ${S}/drivers/media/i2c/nvp6324
    sed -i '/nvp6324/d' ${S}/drivers/media/i2c/Makefile
    echo 'obj-y += nvp6324/' >> ${S}/drivers/media/i2c/Makefile

    cp ${WORKDIR}/onekiwi-rzv2h-4gb.dts ${S}/arch/arm64/boot/dts/renesas/onekiwi-rzv2h-4gb.dts
    cp ${WORKDIR}/onekiwi-rzv2h-8gb.dts ${S}/arch/arm64/boot/dts/renesas/onekiwi-rzv2h-8gb.dts

    cp ${WORKDIR}/rzg2l-csi2.c ${S}/drivers/media/platform/rzg2l-cru/rzg2l-csi2.c
    cp ${WORKDIR}/rzg2l-dma.c ${S}/drivers/media/platform/rzg2l-cru/rzg2l-dma.c
}
