FILESEXTRAPATHS:prepend := "${THISDIR}/${PN}:"

COMPATIBLE_MACHINE = "(rzv2h-evk|onekiwi-rzv2h-8gb|onekiwi-rzv2h-16gb|onekiwi-rzv2h-dev)"
COMPATIBLE_MACHINE:onekiwi-rzv2h-8gb = "onekiwi-rzv2h-8gb"
COMPATIBLE_MACHINE:onekiwi-rzv2h-16gb = "onekiwi-rzv2h-16gb"
COMPATIBLE_MACHINE:onekiwi-rzv2h-dev = "onekiwi-rzv2h-dev"

SRC_URI += " \
    file://onekiwi-rzv2h-8gb.dts \
    file://onekiwi-rzv2h-16gb.dts \
    file://onekiwi-rzv2h-dev.dts \
    file://udl.cfg \
    file://imx415.c \
    file://IMX415_drv.c \
    file://IMX415_seq.h \
    file://IMX415_config.h \
    file://isp_config_seq.h \
    file://patch_cru.py \
"

do_configure:prepend() {
    # Copy custom devicetrees into the kernel source tree
    cp ${WORKDIR}/onekiwi-*.dts ${S}/arch/arm64/boot/dts/renesas/

    # Inject them into the Makefile so the kernel build system knows about them
    if ! grep -q "onekiwi-rzv2h-8gb.dtb" ${S}/arch/arm64/boot/dts/renesas/Makefile; then
        echo "dtb-\$(CONFIG_ARCH_R9A09G057) += onekiwi-rzv2h-8gb.dtb" >> ${S}/arch/arm64/boot/dts/renesas/Makefile
        echo "dtb-\$(CONFIG_ARCH_R9A09G057) += onekiwi-rzv2h-16gb.dtb" >> ${S}/arch/arm64/boot/dts/renesas/Makefile
        echo "dtb-\$(CONFIG_ARCH_R9A09G057) += onekiwi-rzv2h-dev.dtb" >> ${S}/arch/arm64/boot/dts/renesas/Makefile
    fi

    # Dynamically patch CRU driver files to support IMX412 on top of Renesas ISP modifications
    python3 ${WORKDIR}/patch_cru.py ${S}

    # Override IMX415 sensor driver in kernel with IMX412 code
    cp ${WORKDIR}/imx415.c ${S}/drivers/media/i2c/imx415.c

    # Override ISP sensor driver wrapper in kernel with IMX412 configuration
    ISP_SENSOR_DIR=${S}/drivers/media/platform/renesas/rzv2h-isp/subdev/sensor/src/driver/sensor
    cp ${WORKDIR}/IMX415_drv.c ${ISP_SENSOR_DIR}/
    cp ${WORKDIR}/IMX415_seq.h ${ISP_SENSOR_DIR}/
    cp ${WORKDIR}/IMX415_config.h ${ISP_SENSOR_DIR}/

    # Fix ISP core input bit-length: IMX412 outputs 10-bit RAW, but the stock
    # isp_config_seq.h (shipped for IMX415) configures the ISP's settings_context
    # block for 12-bit input at register 0x18f98. Per Renesas R01AN8271EJ0100
    # (ISP Support Package Sensor Replacement Guide) sec.2.5, this must match the
    # sensor's actual output bit-length or the ISP core misparses the pixel stream.
    ISP_FWLIB_DIR=${S}/drivers/media/platform/renesas/rzv2h-isp/v4l2_dev/src/fw_lib
    cp ${WORKDIR}/isp_config_seq.h ${ISP_FWLIB_DIR}/
}
