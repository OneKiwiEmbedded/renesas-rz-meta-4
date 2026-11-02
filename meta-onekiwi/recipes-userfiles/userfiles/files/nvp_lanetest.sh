#!/bin/sh
# Does the V2H CSI-2 receiver see the NVP6324 MIPI TX, lane by lane?
# 0x16000600 looks like a sticky (latched) per-lane status register:
# it is cleared (write-back of the read value, W1C style) before every
# step, then read after the NVP TX has been put into a given state.

R=0x16000600
w() { i2cset -f -y 6 0x31 0xFF 0x21; i2cset -f -y 6 0x31 $1 $2; }
clr() { busybox devmem $R 32 $(busybox devmem $R); }
show() {
	clr
	after_clr=$(busybox devmem $R)
	sleep 0.5
	printf "%-44s cleared=%s  after=%s  0x690=%s\n" "$1" \
		"$after_clr" "$(busybox devmem $R)" "$(busybox devmem 0x16000690)"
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

echo "start: 0x600=$(busybox devmem $R)"
show "1. driver config (TX on, continuous 0x48)"
w 0x08 0x40;  show "2. TX on, non-continuous (0x40)"
show "3. same, again"
w 0x07 0x00;  show "4. TX serial IF off (0x07=0x00)"
show "5. same, again"
w 0x07 0x0F;  show "6. TX back on, non-continuous"
w 0x08 0x48;  show "7. TX on, continuous (0x48)"
show "8. same, again"
w 0x07 0x80;  show "9. TX PHY power-down (0x07=0x80)"
w 0x07 0x0F;  show "10. TX on, continuous"

i2cset -f -y 6 0x31 0xFF 0x00
kill $PID; sleep 1; kill -9 $PID 2>/dev/null
