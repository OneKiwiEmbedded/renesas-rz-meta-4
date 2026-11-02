#!/bin/sh
# NVP6324 sends HS packets and the V2H D-PHY sees LP<->HS transitions,
# but the CSI-2 link never decodes a packet -> sweep HS-settle live.
# Counts frames (v4l2-ctl prints '<' per frame) for every setting.
# Usage: sh nvp_hssweep.sh

LOG=/tmp/nvp_hs.log
TIMCTL=0x1600081C
DPHYMSB=0x16000834

frames() { tr -cd '<' < $LOG | wc -c; }
try() {
	before=$(frames)
	sleep 1
	printf "%-34s frames +%-3s INTS1=%s INTS2=%s\n" "$1" $(( $(frames) - before )) \
		"$(busybox devmem 0x1600000C)" "$(busybox devmem 0x16000010)"
}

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

# non-continuous clock: every burst has a fresh SoT, easiest for the RX
i2cset -f -y 6 0x31 0xFF 0x21; i2cset -f -y 6 0x31 0x08 0x40; i2cset -f -y 6 0x31 0xFF 0x00

echo "=== HS-settle sweep (driver default 27), deskew off"
for hs in 27 4 8 12 16 20 23 25 29 31 34 38 42 46; do
	busybox devmem $TIMCTL 32 $((hs << 8))
	try "hssettle=$hs"
done

echo "=== deskew ON"
busybox devmem $DPHYMSB 32 $(( $(busybox devmem $DPHYMSB) | 0x2 ))
for hs in 27 20 34; do
	busybox devmem $TIMCTL 32 $((hs << 8))
	try "hssettle=$hs + deskew"
done
busybox devmem $DPHYMSB 32 $(( $(busybox devmem $DPHYMSB) & ~0x2 ))
busybox devmem $TIMCTL 32 $((27 << 8))

echo "=== total frames: $(frames)"
kill $PID; sleep 1; kill -9 $PID 2>/dev/null
i2cset -f -y 6 0x31 0xFF 0x00
