#!/bin/sh
# Built kernel (IVT fix in driver): measure delivered fps and CSI-2 errors for
# several NVP lane rates. For each rate: NVP PLL + RX HS-settle/MCT2, pulse the
# D-PHY reset, then count frames for 3 s and read VC0 error flags.
# Usage: sh nvp_fps.sh

B=0x16000000
CPG_RST_12=0x10420930
P=/sys/module/nvp6324/parameters
LOG=/tmp/nvp_fps.log
r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $(printf "0x%08x" $(($2))); }
nv() { i2cset -f -y 6 0x31 0xFF 0x21; i2cset -f -y 6 0x31 $1 $2; }
frames() { tr -cd '<' < $LOG | wc -c; }
hs_for() {
	for e in 540:11 580:12 630:13 670:14 720:15 760:16 810:17 850:18 900:19 940:20 990:21 \
		 1030:22 1080:23 1120:24 1170:25 1220:26 1260:27; do
		[ $1 -le ${e%%:*} ] && { echo ${e##*:}; return; }
	done; echo 27
}

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.5
echo 0 > $P/channel; echo N > $P/test_pattern
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV

rm -f $LOG
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100000 > $LOG 2>&1 &
PID=$!
sleep 1.5

measure() {	# $1 label
	w $B+0x504 0xFFFFFFFF
	for o in 0x484 0x494 0x4A4 0x4B4; do w $B+$o 0xFFFFFFFF; done
	f0=$(frames); sleep 3; f1=$(frames)
	vc=$(r $B+0x500)
	printf "%-30s fps=%-5s DLST=%s/%s/%s/%s VCST0=%s [CRC=%s FRS=%s FRD=%s ECC=%s WCE=%s]\n" "$1" \
		$(( (f1 - f0) / 3 )) $(r $B+0x480) $(r $B+0x490) $(r $B+0x4A0) $(r $B+0x4B0) $vc \
		$(( ($vc>>2)&1 )) $(( ($vc>>8)&1 )) $(( ($vc>>9)&1 )) $(( ($vc>>5)&1 )) $(( ($vc>>4)&1 ))
}

measure "driver default (0x90, ~979)"

# $1 0x40 $2 0x41 $3 rate
try() {
	nv 0x40 $1; nv 0x41 $2
	nv 0x44 0x00; nv 0x49 0xF3; nv 0x49 0xF0; nv 0x44 0x02
	i2cset -f -y 6 0x31 0xFF 0x00
	hs=$(hs_for $3)
	w $B+0x41C 0
	w $B+0x418 $(( (((24 * 314 + $3 - 1) / $3) << 16) | ((12 * 314 + $3 - 1) / $3) ))
	w $B+0x81C $((hs << 8))
	w $CPG_RST_12 0x00800000; usleep 2000; w $CPG_RST_12 0x00800080; usleep 1000
	w $B+0x41C 1
	sleep 0.5
	measure "PLL $1/$2 ~$3 Mbps hs=$hs"
}

try 0x90 0x00 979
try 0x80 0x00 903
try 0xDC 0x10 829
try 0x70 0x00 710
try 0xB4 0x10 616

kill $PID 2>/dev/null; sleep 0.3; kill -9 $PID 2>/dev/null
