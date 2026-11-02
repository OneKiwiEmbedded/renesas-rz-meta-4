#!/bin/sh
# 4-lane mode: lanes 0/1 clean, lanes 2/3 ErrSotHS. Try D-PHY receiver settings
# the proper way (RZ/V2H HW manual Fig. 9.2-59): write the setting, then pulse
# the D-PHY reset CRU_0_S_RESETN (CPG_RST_12 bit 7) so it is applied at reset
# release, clear the LINK status, and read the per-lane errors.
# Frames are counted too (IVT write-end fix applied in the background).
# Usage: sh nvp_dphy4.sh

B=0x16000000
CPG_RST_12=0x10420930
N=/sys/module/nvp6324/parameters
C=/sys/module/rzg2l_csi2/parameters
LOG=/tmp/nvp_d4.log
SIZE=4147200
r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $(printf "0x%08x" $(($2))); }
frames() { tr -cd '<' < $LOG | wc -c; }

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.5
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=UYVY
echo 0 > $N/channel; echo N > $N/test_pattern; echo N > $N/vendor_vc; echo N > $N/cont_clk
echo 0 > $C/lane_map; echo 0 > $C/timctl_low; echo 0 > $C/dphy_swap
echo 0 > $C/data_lanes; echo 4 > $N/mipi_lanes; echo 0 > $C/hs_settle

dev=$(r 0x10430304)
echo "SYS_LSI_DEVID = $dev  -> DEV_ID[31:28] = $(( ($dev >> 28) & 15 ))  (0 => manual says DC control MUST be 1)"

rm -f $LOG
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100000 > $LOG 2>&1 &
PID=$!
( while kill -0 $PID 2>/dev/null; do		# IVT write-end fix, see nvp_ivtfix.sh
	i=1
	while [ $i -le 4 ]; do
		mb=$(r $((B + 0x40 + (i - 1) * 8)))
		[ $(($mb)) -ne 0 ] && w $((B + 0xB4 + i * 8)) $(($mb + SIZE - 32))
		i=$((i + 1))
	done
	usleep 20000
  done ) &
PATCHER=$!
sleep 1

# $1 label, $2 B_DPHYCTL_MSB, $3 S_DPHYCTL_MSB, $4 S_TIMCTL, $5 SWAPCTL
try() {
	w $B+0x824 $2; w $B+0x834 $3; w $B+0x81C $4; w $B+0x838 $5
	w $CPG_RST_12 0x00800000; usleep 2000		# assert CRU_0_S_RESETN
	w $CPG_RST_12 0x00800080; usleep 300000		# release, D-PHY re-inits
	w $B+0x474 0xFFFFFFFF
	for o in 0x484 0x494 0x4A4 0x4B4; do w $B+$o 0xFFFFFFFF; done
	w $B+0x504 0xFFFFFFFF
	f0=$(frames); sleep 1; f1=$(frames)
	vc=$(r $B+0x500)
	printf "%-26s DLST=%s/%s/%s/%s VCST0=%s [FS=%s FE=%s ECN=%s MLF=%s CRC=%s] frames+%s\n" "$1" \
		$(r $B+0x480) $(r $B+0x490) $(r $B+0x4A0) $(r $B+0x4B0) $vc \
		$(( ($vc>>24)&1 )) $(( ($vc>>25)&1 )) $(( ($vc>>6)&1 )) $(( $vc&1 )) $(( ($vc>>2)&1 )) $((f1 - f0))
}

T27=0x1B00
try "baseline (hs 27)"            0x000 0x90 $T27 0x00
try "DC control = 1"              0x100 0x90 $T27 0x00
for hs in 22 25 29 31 34; do
	try "DC=1 hs=$hs"         0x100 0x90 $((hs << 8)) 0x00
done
try "deskew ON"                   0x000 0x92 $T27 0x00
try "DC=1 + deskew"               0x100 0x92 $T27 0x00
try "swap DATA DP/DN (all)"       0x000 0x90 $T27 0x20
try "swap CLK DP/DN"              0x000 0x90 $T27 0x10
try "baseline again"              0x000 0x90 $T27 0x00

kill $PATCHER 2>/dev/null
kill $PID 2>/dev/null; sleep 0.3; kill -9 $PID 2>/dev/null
echo "total frames: $(frames)"
