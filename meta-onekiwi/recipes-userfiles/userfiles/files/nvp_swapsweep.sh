#!/bin/sh
# Needs the meta-renesas-claude kernel with rzg2l-csi2 params dphy_swap/lane_map.
# For every DP/DN swap setting and data lane order, RESTART the stream so the
# values are applied before the D-PHY reset is released, then count frames.
# Usage: sh nvp_swapsweep.sh            (stops at the first setting with frames)

LOG=/tmp/nvp_swap.log
CSI=$(dirname $(ls -d /sys/module/*/parameters/dphy_swap 2>/dev/null | head -n 1) 2>/dev/null)
[ -f "$CSI/dphy_swap" ] || { echo "kernel has no dphy_swap param (old kernel?)"; exit 1; }
echo "csi2 params: $CSI"

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.5
echo 0 > /sys/module/nvp6324/parameters/channel
echo N > /sys/module/nvp6324/parameters/test_pattern
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=UYVY

run() {
	rm -f $LOG
	v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=20 > $LOG 2>&1 &
	pid=$!
	sleep 1.5
	i1=$(busybox devmem 0x1600000C); i2=$(busybox devmem 0x16000010)
	kill $pid 2>/dev/null; sleep 0.3; kill -9 $pid 2>/dev/null
	got=$(tr -cd '<' < $LOG | wc -c)
	grep -qi "busy\|error" $LOG && { echo "ERROR: v4l2-ctl failed:"; cat $LOG; exit 1; }
	if [ $got -gt 0 ] || [ "$i1" != "0x00000000" ] || [ "$i2" != "0x00000000" ]; then
		echo "HIT  $1 frames=$got INTS1=$i1 INTS2=$i2"
		[ $got -gt 0 ] && return 0
	fi
	return 1
}

PERMS="0123 1032 3210 2301 0132 0213 0231 0312 0321 1023 1203 1230 1302 1320
2013 2031 2103 2130 2310 3012 3021 3102 3120 3201"

for sw in 0 32 16 48; do
	echo $sw > $CSI/dphy_swap
	for p in $PERMS; do
		map=$(printf "0x7654%s%s%s%s" $(echo $p | cut -c4) $(echo $p | cut -c3) \
			$(echo $p | cut -c2) $(echo $p | cut -c1))
		echo $((map)) > $CSI/lane_map
		run "dphy_swap=$(printf 0x%02x $sw) lane_map=$map" && {
			echo "=== FOUND. Keep: echo $sw > $CSI/dphy_swap; echo $((map)) > $CSI/lane_map"
			exit 0
		}
	done
	echo "dphy_swap=$(printf 0x%02x $sw): no frames (24 lane orders)"
done

echo 0 > $CSI/dphy_swap
echo 0 > $CSI/lane_map
echo "=== nothing found"
dmesg | grep -iE "csi2|nvp6324" | tail -n 4
