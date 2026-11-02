#!/bin/sh
# Lower the NVP6324 MIPI lane rate (header-to-header wiring with a single GND
# may not carry 1242 Mbps HS). Scan Bank21 PLL reg 0x40/0x41, estimate the rate
# from the HS duty cycle (duty is inversely proportional to the lane rate),
# and for every rate <= 750 Mbps sweep the RX HS-settle and count frames.
# Usage: sh nvp_pllscan.sh

LOG=/tmp/nvp_pll.log
R=0x16000600
b21() { i2cset -f -y 6 0x31 0xFF 0x21; }
w() { i2cset -f -y 6 0x31 $1 $2; }
frames() { tr -cd '<' < $LOG | wc -c; }
clkreset() { w 0x44 0x00; w 0x49 0xF3; w 0x49 0xF0; w 0x44 0x02; }
hsduty() {	# 1/1000 of samples with data lanes NOT in LP-11
	n=0; hs=0
	while [ $n -lt 400 ]; do
		v=$(busybox devmem $R)
		[ $(( (v >> 16) & 0xF )) -ne 15 ] && hs=$((hs + 1))
		n=$((n + 1))
	done
	echo $((hs * 1000 / 400))
}
# Renesas V2H HS-settle table (rzg2l-csi2.c dphy_s_timctls)
hssettle_for() {
	set -- $1
	for e in 90:1 130:2 180:3 220:4 270:5 310:6 360:7 400:8 450:9 490:10 540:11 \
		 580:12 630:13 670:14 720:15 760:16 810:17 850:18 900:19 940:20; do
		[ $1 -le ${e%%:*} ] && { echo ${e##*:}; return; }
	done
	echo 21
}

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.5
echo 0 > /sys/module/nvp6324/parameters/channel
echo N > /sys/module/nvp6324/parameters/test_pattern
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=UYVY

rm -f $LOG
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=1000000 > $LOG 2>&1 &
PID=$!
sleep 1
kill -0 $PID 2>/dev/null || { echo "ERROR: v4l2-ctl could not stream (busy?)"; cat $LOG; exit 1; }

b21; w 0x08 0x40		# non-continuous clock
base=$(hsduty)
echo "reference 0x40=0xB4 0x41=0x00 (1242 Mbps): HS duty $base/1000"
[ $base -gt 0 ] || { echo "no HS activity at reference setting"; kill $PID; exit 1; }

for v41 in 0x00 0x10; do
	for v40 in 0xB4 0xA0 0x90 0x80 0x70 0x60 0x50 0x40 0xDC 0xC8; do
		b21; w 0x40 $v40; w 0x41 $v41; w 0x42 0x03; w 0x43 0x43; clkreset
		sleep 0.3
		d=$(hsduty)
		if [ $d -le 0 ] || [ $d -ge 990 ]; then
			echo "0x40=$v40 0x41=$v41: duty $d/1000 (no usable HS)"; continue
		fi
		rate=$((1242 * base / d))
		line="0x40=$v40 0x41=$v41: duty $d/1000 -> ~$rate Mbps"
		if [ $rate -gt 750 ] || [ $rate -lt 230 ]; then
			echo "$line (skip)"; continue
		fi
		hs0=$(hssettle_for $rate)
		best=""
		for hs in $((hs0 - 2)) $((hs0 - 1)) $hs0 $((hs0 + 1)) $((hs0 + 2)) $((hs0 + 4)); do
			[ $hs -lt 1 ] && continue
			busybox devmem 0x1600081C 32 $((hs << 8))
			before=$(frames); sleep 1; got=$(( $(frames) - before ))
			[ $got -gt 0 ] && best="$best hs=$hs:+$got"
		done
		echo "$line  hssettle~$hs0  frames:${best:- none}"
		[ -n "$best" ] && { echo "=== FOUND: 0x40=$v40 0x41=$v41 ~$rate Mbps"; FOUND=1; }
	done
done

busybox devmem 0x1600081C 32 $((27 << 8))
echo "=== total frames: $(frames)"
kill $PID; sleep 1; kill -9 $PID 2>/dev/null
i2cset -f -y 6 0x31 0xFF 0x00
