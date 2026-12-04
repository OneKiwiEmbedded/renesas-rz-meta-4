# OneKiwi RZ/V2H 4GB/8GB: enable the ISP nodes in the board device tree.
#
# Only parsed when meta-rz-isp is in bblayers.conf (BBFILES_DYNAMIC).
# meta-rz-isp builds the Mali-C55 ISP driver into the kernel. Its
# soc_sensor subdevice has no fwnode and must be bound by the ISP
# notifier, which only exists when the isp node is enabled. Without it
# the subdevice is matched against the CSI20 notifier (still waiting
# for IMX415) and the kernel oopses in match_fwnode() at boot.
#
# The board DTS come from the kernel git (renesas-rz-linux-4), so
# onekiwi-rzv2h-isp.dtsi is included at the end of the DTS in ${S}.
FILESEXTRAPATHS:prepend := "${THISDIR}/${PN}:"

SRC_URI:append:onekiwi-rzv2h-4gb = " file://onekiwi-rzv2h-isp.dtsi"
SRC_URI:append:onekiwi-rzv2h-8gb = " file://onekiwi-rzv2h-isp.dtsi"

ONEKIWI_ISP_DTS_DIR = "${S}/arch/arm64/boot/dts/renesas"
ONEKIWI_ISP_DTS_FILES = "onekiwi-rzv2h-4gb.dts onekiwi-rzv2h-8gb.dts"

do_onekiwi_isp_dts() {
    [ -f ${WORKDIR}/onekiwi-rzv2h-isp.dtsi ] || return 0
    install -m 0644 ${WORKDIR}/onekiwi-rzv2h-isp.dtsi ${ONEKIWI_ISP_DTS_DIR}/onekiwi-rzv2h-isp.dtsi
    for f in ${ONEKIWI_ISP_DTS_FILES}; do
        dts=${ONEKIWI_ISP_DTS_DIR}/$f
        [ -f $dts ] || continue
        if ! grep -q 'onekiwi-rzv2h-isp.dtsi' $dts; then
            printf '\n#include "onekiwi-rzv2h-isp.dtsi"\n' >> $dts
        fi
        bbnote "ISP: onekiwi-rzv2h-isp.dtsi included in $f"
    done
}
addtask onekiwi_isp_dts after do_configure before do_compile
do_onekiwi_isp_dts[dirs] = "${S}"
