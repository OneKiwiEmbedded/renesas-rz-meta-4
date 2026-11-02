#!/bin/sh
# Live test of the CRU "write end" fix.
# AMnMADRSL stops at MBn + sizeimage - 0x20 (address of the last burst), but the
# driver sets the completion-event address AMnIVTnADDRL = MBn + sizeimage, which
# is never written -> no VDADRnWE interrupt -> no frame. Patch IVT1..4 to
# MBn + sizeimage - 0x20 while streaming (the driver rewrites them on every
# buffer refill, so keep patching) and count frames.
# Usage: sh nvp_ivtfix.sh [lanes] [hs_settle] [arb32] [back_off_bytes]
#   arb32: -1 = driver default, 0/1 = force NVP Bank20 0x0D (ARB_32BIT) after start
#   default: 1 0 -1 32

L=${1:-1}
HS=${2:-0}
ARB=${3:--1}
BACK=${4:-32}
SIZE=4147200
B=0x16000000
N=/sys/module/nvp6324/parameters
C=/sys/module/rzg2l_csi2/parameters
LOG=/tmp/nvp_ivt.log
RAW=/home/root/nvp_ivt_l${L}_hs${HS}_arb${ARB}.raw
r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $(printf "0x%08x" $(($2))); }

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.5
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=UYVY
echo 0 > $N/channel; echo N > $N/test_pattern; echo N > $N/vendor_vc; echo N > $N/cont_clk
echo 0 > $C/lane_map; echo 0 > $C/timctl_low; echo 0 > $C/dphy_swap
echo $L > $C/data_lanes; echo $L > $N/mipi_lanes; echo $HS > $C/hs_settle

patch() {
	i=1
	while [ $i -le 4 ]; do
		mb=$(r $((B + 0x40 + (i - 1) * 8)))		# AMnMBiADDRL
		[ $(($mb)) -ne 0 ] && w $((B + 0xB4 + i * 8)) $(($mb + SIZE - BACK))	# AMnIVTiADDRL
		i=$((i + 1))
	done
}

grep cru0 /proc/interrupts > /tmp/ivt_irq0.txt
rm -f $LOG $RAW
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=20 --stream-skip=5 --stream-to=$RAW > $LOG 2>&1 &
PID=$!
if [ "$ARB" != "-1" ]; then
	usleep 400000		# NVP init done (~250 ms after stream on)
	i2cset -f -y 6 0x31 0xFF 0x20
	i2cset -f -y 6 0x31 0x0D $ARB
	i2cset -f -y 6 0x31 0xFF 0x00
	echo "forced NVP ARB_32BIT=$ARB"
fi
k=0
while [ $k -lt 150 ] && kill -0 $PID 2>/dev/null; do	# ~3 s, patch every ~20 ms
	patch
	usleep 20000
	k=$((k + 1))
done
echo "IVT1..4 now: $(r $B+0xBC) $(r $B+0xC4) $(r $B+0xCC) $(r $B+0xD4)   MADRS=$(r $B+0x8C)"
kill $PID 2>/dev/null; sleep 0.3; kill -9 $PID 2>/dev/null
grep cru0 /proc/interrupts > /tmp/ivt_irq1.txt

echo "=== cru0 IRQ before / after"; cat /tmp/ivt_irq0.txt /tmp/ivt_irq1.txt
echo "=== frames: $(tr -cd '<' < $LOG | wc -c)   bytes: $(stat -c %s $RAW 2>/dev/null || echo 0)  (20 frames = 82944000)"
echo "=== dmesg"; dmesg | tail -n 8
echo 0 > $C/data_lanes; echo 4 > $N/mipi_lanes; echo 0 > $C/hs_settle
[ -s $RAW ] && { echo "saved $RAW"; echo "first 32 bytes of frame:"; head -c 32 $RAW | od -An -tx1; }
