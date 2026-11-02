#!/bin/sh
# 4 lanes: lanes 2/3 have ErrSotHS, deskew fixes lane 2 -> lane-to-lane skew.
# Lower the NVP lane rate (longer bit time = more skew margin) and, for each
# rate, set the matching RX HS-settle / MCT2, pulse the D-PHY reset and read
# the per-lane errors (DLST) with and without RX deskew.
# Usage: sh nvp_rate4.sh

B=0x16000000
CPG_RST_12=0x10420930
N=/sys/module/nvp6324/parameters
C=/sys/module/rzg2l_csi2/parameters
LOG=/tmp/nvp_r4.log
SIZE=4147200
r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $(printf "0x%08x" $(($2))); }
nv() { i2cset -f -y 6 0x31 0xFF 0x21; i2cset -f -y 6 0x31 $1 $2; }
frames() { tr -cd '<' < $LOG | wc -c; }
hs_for() {	# HW manual Table 9.2-7
	for e in 90:1 130:2 180:3 220:4 270:5 310:6 360:7 400:8 450:9 490:10 540:11 580:12 630:13 \
		 670:14 720:15 760:16 810:17 850:18 900:19 940:20 990:21 1030:22 1080:23 1120:24 \
		 1170:25 1220:26 1260:27 1310:28; do
		[ $1 -le ${e%%:*} ] && { echo ${e##*:}; return; }
	done; echo 28
}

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

rm -f $LOG
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100000 --stream-to=/tmp/nvp_r4.raw > $LOG 2>&1 &
PID=$!
( while kill -0 $PID 2>/dev/null; do		# IVT write-end fix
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
vclk=314	# MHz - 1, as in rzg2l_csi2_start()

# $1 0x40, $2 0x41, $3 estimated rate (from nvp_pllscan duty), $4 deskew 0/1
try() {
	nv 0x40 $1; nv 0x41 $2; nv 0x42 0x03; nv 0x43 0x43
	nv 0x44 0x00; nv 0x49 0xF3; nv 0x49 0xF0; nv 0x44 0x02
	i2cset -f -y 6 0x31 0xFF 0x00
	hs=$(hs_for $3)
	skw=$(( (24 * vclk + $3 - 1) / $3 )); clk=$(( (12 * vclk + $3 - 1) / $3 ))
	w $B+0x41C 0; w $B+0x418 $(( (skw << 16) | clk ))
	w $B+0x81C $((hs << 8)); w $B+0x834 $(( $4 ? 0x92 : 0x90 ))
	w $CPG_RST_12 0x00800000; usleep 2000
	w $CPG_RST_12 0x00800080; usleep 1000
	w $B+0x41C 1; usleep 300000
	w $B+0x474 0xFFFFFFFF
	for o in 0x484 0x494 0x4A4 0x4B4; do w $B+$o 0xFFFFFFFF; done
	w $B+0x504 0xFFFFFFFF
	f0=$(frames); sleep 1; f1=$(frames)
	vc=$(r $B+0x500)
	printf "PLL %s/%s ~%4s Mbps hs=%-2s deskew=%s  DLST=%s/%s/%s/%s  [FS=%s FE=%s ECN=%s MLF=%s CRC=%s] frames+%s\n" \
		$1 $2 $3 $hs $4 $(r $B+0x480) $(r $B+0x490) $(r $B+0x4A0) $(r $B+0x4B0) \
		$(( ($vc>>24)&1 )) $(( ($vc>>25)&1 )) $(( ($vc>>6)&1 )) $(( $vc&1 )) $(( ($vc>>2)&1 )) $((f1 - f0))
}

for ds in 0 1; do
	try 0xB4 0x00 1242 $ds
	try 0xA0 0x00 1055 $ds
	try 0x90 0x00 979 $ds
	try 0x80 0x00 903 $ds
	try 0xDC 0x10 829 $ds
	try 0x70 0x00 710 $ds
	try 0xB4 0x10 616 $ds
	try 0x90 0x10 546 $ds
done

kill $PATCHER 2>/dev/null
kill $PID 2>/dev/null; sleep 0.3; kill -9 $PID 2>/dev/null
echo "total frames: $(frames)"
