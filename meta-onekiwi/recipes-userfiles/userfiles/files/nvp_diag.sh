#!/bin/sh
# NVP6324 link diagnosis: while streaming, change one NVP setting at a time
# and count frames delivered by the CRU (v4l2-ctl prints '<' per frame).
# Usage: sh nvp_diag.sh [channel 0..3]

CH=${1:-0}
P=/sys/module/nvp6324/parameters
LOG=/tmp/nvp_diag.log

w() { i2cset -f -y 6 0x31 0xFF $1; i2cset -f -y 6 0x31 $2 $3; }
r() { i2cset -f -y 6 0x31 0xFF $1; i2cget -f -y 6 0x31 $2; }
frames() { tr -cd '<' < $LOG | wc -c; }

step() {
	before=$(frames)
	sleep 2
	after=$(frames)
	printf "%-48s frames +%-4s INTS1=%s INTS2=%s\n" "$1" $((after - before)) \
		"$(busybox devmem 0x1600000C)" "$(busybox devmem 0x16000010)"
}

echo "$CH" > $P/channel
echo N > $P/test_pattern

media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=UYVY

dmesg -c > /dev/null
rm -f $LOG
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100000 > $LOG 2>&1 &
PID=$!
sleep 1

echo "=== NVP before: B21 0x07=$(r 0x21 0x07) 0x08=$(r 0x21 0x08) B20 0x00=$(r 0x20 0x00) 0x01=$(r 0x20 0x01)"
step "A. driver config (continuous clock 0x48)"

w 0x21 0x08 0x40
step "B. non-continuous clock (0x08=0x40)"

# Restart MIPI TX PHY so the RX sees LP-11 -> SoT after it is ready
w 0x21 0x07 0x80; w 0x21 0x07 0x00; w 0x21 0x07 0x0F
step "C. B + TX PHY restart"

w 0x21 0x08 0x48
w 0x21 0x07 0x80; w 0x21 0x07 0x00; w 0x21 0x07 0x0F
step "D. continuous clock + TX PHY restart"

# Configuration that produced (interleaved) frames on 10/28
w 0x21 0x08 0x40
w 0x20 0x01 0x55; w 0x20 0x00 0xFF
step "E. 10/28 config: 4ch arb 0xFF, scale 0x55"

w 0x20 0x01 0x00; w 0x20 0x00 0x00
i2cset -f -y 6 0x31 0xFF 0x00
kill $PID 2>/dev/null; sleep 1; kill -9 $PID 2>/dev/null

echo "=== total frames: $(frames)"
echo "=== v4l2-ctl tail:"; tail -c 300 $LOG; echo
echo "=== dmesg:"; dmesg | grep -iE "nvp6324|csi2|cru" | tail -n 15
