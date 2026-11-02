#!/bin/sh
# IMX415 runs on this CSI0 at 720 Mbps; NVP6324 runs at 1242 Mbps and the link
# never syncs. One 1080p25 channel only needs ~216 Mbps/lane, so switch the
# NVP MIPI PLL to the vendor "720P" setting (lower rate), estimate the new
# rate from the HS duty cycle, then sweep the RX HS-settle for it.
# Usage: sh nvp_ratetest.sh

LOG=/tmp/nvp_rate.log
R=0x16000600
b21() { i2cset -f -y 6 0x31 0xFF 0x21; }
w() { i2cset -f -y 6 0x31 $1 $2; }
frames() { tr -cd '<' < $LOG | wc -c; }
hsduty() {	# percent of samples where data lanes are NOT in LP-11
	n=0; hs=0
	while [ $n -lt 300 ]; do
		v=$(busybox devmem $R)
		[ $(( (v >> 16) & 0xF )) -ne 15 ] && hs=$((hs + 1))
		n=$((n + 1))
	done
	echo $((hs * 100 / 300))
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
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100000 > $LOG 2>&1 &
PID=$!
sleep 1
kill -0 $PID 2>/dev/null || { echo "ERROR: v4l2-ctl could not stream (busy?)"; cat $LOG; exit 1; }

d1=$(hsduty)
echo "1242 Mbps PLL: HS duty ${d1}%"

# Vendor jaguar1_mipi.c "#else /* 720P */" MIPI PLL + timing
b21
w 0x40 0xDC; w 0x41 0x10; w 0x42 0x03; w 0x43 0x43
w 0x10 0x0C; w 0x11 0x05; w 0x12 0x07; w 0x13 0x0B; w 0x14 0x1C; w 0x15 0x04
w 0x16 0x07; w 0x17 0x01; w 0x18 0x0E; w 0x19 0x06; w 0x1A 0x0D; w 0x1B 0x0B
w 0x1C 0x09
w 0x44 0x00; w 0x49 0xF3; w 0x49 0xF0; w 0x44 0x02
w 0x08 0x40
sleep 0.5

d2=$(hsduty)
if [ $d2 -gt 0 ]; then
	est=$((1242 * d1 / d2))
	echo "vendor 720P PLL: HS duty ${d2}%  -> estimated rate ~${est} Mbps/lane"
else
	echo "vendor 720P PLL: no HS seen (duty 0%)"; est=0
fi

echo "=== HS-settle sweep at the new rate"
for hs in 4 6 8 10 11 12 13 14 15 16 17 18 20 22 25 27; do
	busybox devmem 0x1600081C 32 $((hs << 8))
	before=$(frames); sleep 1; got=$(( $(frames) - before ))
	i1=$(busybox devmem 0x1600000C); i2=$(busybox devmem 0x16000010)
	flag=""; [ $got -gt 0 ] && flag="  <== FRAMES"
	echo "hssettle=$hs frames +$got INTS1=$i1 INTS2=$i2$flag"
done

echo "=== total frames: $(frames)"
kill $PID; sleep 1; kill -9 $PID 2>/dev/null
i2cset -f -y 6 0x31 0xFF 0x00
