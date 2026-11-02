#!/bin/sh
# 4-lane mode: lanes 0/1 clean, lanes 2/3 show ErrSotHS (DLST.ESH) and VC0
# gets malformed packets. Re-test 4/2/1 lanes and HS-settle values while
# reading the CSI-2 LINK status (RZ/V2H HW manual 9.2.3.2) for each.
# Usage: sh nvp_lanestatus.sh

B=0x16000000
N=/sys/module/nvp6324/parameters
C=/sys/module/rzg2l_csi2/parameters
LOG=/tmp/nvp_ls.log
r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $2; }

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.5
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=UYVY
echo 0 > $N/channel; echo N > $N/test_pattern; echo N > $N/vendor_vc; echo N > $N/cont_clk
echo 0 > $C/lane_map; echo 0 > $C/timctl_low; echo 0 > $C/dphy_swap

run() {	# $1 = lanes, $2 = hs_settle (0 = table)
	L=$1; HS=$2
	echo $L > $C/data_lanes; echo $L > $N/mipi_lanes; echo $HS > $C/hs_settle
	rm -f $LOG
	v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=50 --stream-to=/tmp/nvp_ls.raw > $LOG 2>&1 &
	pid=$!
	sleep 1
	w $B+0x474 0xFFFFFFFF
	for o in 0x484 0x494 0x4A4 0x4B4; do w $B+$o 0xFFFFFFFF; done
	w $B+0x504 0xFFFFFFFF
	sleep 1
	rx=$(r $B+0x470); vc=$(r $B+0x500)
	d0=$(r $B+0x480); d1=$(r $B+0x490); d2=$(r $B+0x4A0); d3=$(r $B+0x4B0)
	t=$(r $B+0x81C); m=$(r $B+0x410)
	kill $pid 2>/dev/null; sleep 0.3; kill -9 $pid 2>/dev/null
	got=$(tr -cd '<' < $LOG | wc -c)
	printf "lanes=%s hs=%-2s MCT0=%s TIM=%s | RACTDET=%s DLST=%s/%s/%s/%s VCST0=%s [FS=%s FE=%s ECN=%s MLF=%s CRC=%s ECC=%s WCE=%s] frames=%s\n" \
		$L $HS $m $t $(( ($rx>>17)&1 )) $d0 $d1 $d2 $d3 $vc \
		$(( ($vc>>24)&1 )) $(( ($vc>>25)&1 )) $(( ($vc>>6)&1 )) $(( $vc&1 )) \
		$(( ($vc>>2)&1 )) $(( ($vc>>5)&1 )) $(( ($vc>>4)&1 )) $got
	[ $got -gt 0 ] && cp /tmp/nvp_ls.raw /home/root/nvp_ok_lanes$L.raw
}

echo "=== lane modes (table HS-settle)"
run 4 0
run 2 0
run 1 0
echo "=== 4 lanes, HS-settle sweep (watch DLST2/DLST3)"
for hs in 15 18 21 24 30 33 36 40; do run 4 $hs; done
echo "=== 2 lanes, HS-settle sweep"
for hs in 20 24 30 34; do run 2 $hs; done

echo 0 > $C/data_lanes; echo 4 > $N/mipi_lanes; echo 0 > $C/hs_settle
ls -l /home/root/nvp_ok_lanes*.raw 2>/dev/null
