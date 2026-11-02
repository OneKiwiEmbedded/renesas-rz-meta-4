#!/bin/sh
# Are the NVP6324 data lanes ever in HS (i.e. actually sending packets)?
# 0x16000600 bits 19:16 look like "data lane D0..D3 in LP-11 stop state".
# Sample it many times and print a histogram of the values seen.
# Usage: sh nvp_hscount.sh [samples]

N=${1:-300}
R=0x16000600

w() { i2cset -f -y 6 0x31 0xFF $1; i2cset -f -y 6 0x31 $2 $3; }
sample() {
	i=0
	while [ $i -lt $N ]; do
		busybox devmem $R
		i=$((i + 1))
	done | sort | uniq -c | sort -rn | sed "s/^/    /"
}

echo 0 > /sys/module/nvp6324/parameters/channel
echo N > /sys/module/nvp6324/parameters/test_pattern
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=UYVY

v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100000 > /dev/null 2>&1 &
PID=$!
sleep 1

echo "A. driver config: ch0 only, continuous clock ($N samples)"
sample
w 0x21 0x08 0x40
echo "B. ch0 only, non-continuous clock"
sample
w 0x20 0x00 0xFF
echo "C. all 4 channels in arbiter (more HS traffic), non-continuous"
sample
w 0x20 0x00 0x00
echo "D. arbiter OFF (no packets expected), non-continuous"
sample
echo "NVP: B0 0xA0(novid)=$(i2cset -f -y 6 0x31 0xFF 0x00; i2cget -f -y 6 0x31 0xA0)"

i2cset -f -y 6 0x31 0xFF 0x00
kill $PID; sleep 1; kill -9 $PID 2>/dev/null
