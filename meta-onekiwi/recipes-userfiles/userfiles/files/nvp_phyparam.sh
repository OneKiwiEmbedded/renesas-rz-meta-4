#!/bin/sh
# Software-only D-PHY receiver settings, applied at stream START (before the
# D-PHY reset is released) via rzg2l_csi2 params:
#  A. S_TIMCTL bits 7:0 (left 0 by the BSP; clock-lane settle on Renesas D-PHYs)
#  B. 1-lane and 2-lane links (one 1080p25 channel fits in 1 lane @1242 Mbps)
# Usage: sh nvp_phyparam.sh      (stops at the first setting with frames)

LOG=/tmp/nvp_phy.log
N=/sys/module/nvp6324/parameters
C=/sys/module/rzg2l_csi2/parameters

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.5
[ -f $C/timctl_low ] && [ -f $N/mipi_lanes ] || { echo "old kernel: missing timctl_low/mipi_lanes params"; exit 1; }

media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=UYVY

echo 0 > $N/channel; echo N > $N/vendor_vc; echo N > $N/cont_clk; echo N > $N/test_pattern

restore() {
	echo 0 > $C/timctl_low; echo 0 > $C/hs_settle; echo 0 > $C/data_lanes
	echo 4 > $N/mipi_lanes
}

run() {	# $1=timctl_low $2=hs_settle(0=table) $3=lanes
	echo $1 > $C/timctl_low; echo $2 > $C/hs_settle
	echo $3 > $C/data_lanes; echo $3 > $N/mipi_lanes
	rm -f $LOG
	v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=20 --stream-to=/tmp/nvp_phy.raw > $LOG 2>&1 &
	pid=$!
	sleep 2
	t=$(busybox devmem 0x1600081C); m=$(busybox devmem 0x16000410)
	i1=$(busybox devmem 0x1600000C); i2=$(busybox devmem 0x16000010)
	kill $pid 2>/dev/null; sleep 0.3; kill -9 $pid 2>/dev/null
	got=$(tr -cd '<' < $LOG | wc -c)
	grep -qi "busy" $LOG && { echo "ERROR: v4l2-ctl busy"; cat $LOG; restore; exit 1; }
	printf "lanes=%s timctl_low=0x%02x hs=%-2s : S_TIMCTL=%s MCT0=%s frames=%-3s INTS1=%s INTS2=%s\n" \
		$3 $1 $2 $t $m $got $i1 $i2
	if [ $got -gt 0 ]; then
		cp /tmp/nvp_phy.raw /home/root/nvp_ok_l$3_t$1_hs$2.raw
		echo "=== FOUND: lanes=$3 timctl_low=$1 hs_settle=$2"
		restore; exit 0
	fi
}

echo "=== A. 4 lanes, S_TIMCTL low byte sweep"
for t in 1 2 3 4 5 6 7 8 12 16 24 32 48 64 96 128 255; do
	run $t 0 4
done
for t in 2 4 8 16 32; do
	run $t 20 4
	run $t 34 4
done

echo "=== B. 1 lane / 2 lanes"
for l in 1 2; do
	for t in 0 2 8 32; do
		for hs in 0 20 34; do
			run $t $hs $l
		done
	done
done

restore
echo "=== nothing found"
