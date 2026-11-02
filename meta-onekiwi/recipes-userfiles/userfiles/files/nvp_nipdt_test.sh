#!/bin/sh
# Live test of the CRU NIPDT fix: stock Renesas table has dtype=0 for UYVY,
# so ICnNIPDT_C0L gets BIT(0) instead of BIT(0x1E). Patch it while streaming.
# Usage: sh nvp_nipdt_test.sh [channel 0..3]

CH=${1:-0}
P=/sys/module/nvp6324/parameters
LOG=/tmp/nvp_nipdt.log
NIPDT=0x16000204

frames() { tr -cd '<' < $LOG | wc -c; }
step() {
	before=$(frames); sleep 2; after=$(frames)
	printf "%-40s frames +%-4s NIPDT=%s INTS1=%s INTS2=%s\n" "$1" $((after - before)) \
		"$(busybox devmem $NIPDT)" "$(busybox devmem 0x1600000C)" "$(busybox devmem 0x16000010)"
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

step "1. as built (expect NIPDT=0x00000001)"

busybox devmem $NIPDT 32 0x40000000
step "2. NIPDT = BIT(0x1E)"

i2cset -f -y 6 0x31 0xFF 0x21; i2cset -f -y 6 0x31 0x08 0x40; i2cset -f -y 6 0x31 0xFF 0x00
step "3. + NVP non-continuous clock 0x40"

kill $PID 2>/dev/null; sleep 1; kill -9 $PID 2>/dev/null
echo "=== total frames: $(frames)"
dmesg | grep -iE "nvp6324|csi2|cru" | tail -n 10
