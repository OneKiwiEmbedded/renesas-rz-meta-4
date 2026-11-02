#!/bin/sh
# NVP6324: check every camera channel, normal video and test pattern.
# For each case: capture 3 frames (5 s timeout), print bytes, CSI-2 link
# status and NVP video-loss bits. Then measure Cam1 fps without writing a file
# (writing 4 MB/frame to the SD card is slower than 25 fps).
# Usage: sh nvp_chcheck.sh

B=0x16000000
P=/sys/module/nvp6324/parameters
r() { busybox devmem $(printf "0x%08x" $(($1))); }
vloss() { i2cset -f -y 6 0x31 0xFF 0x00; i2cget -f -y 6 0x31 0xA0; }

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.3
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV

# $1 channel, $2 test_pattern Y/N
cap() {
	echo $1 > $P/channel; echo $2 > $P/test_pattern
	OUT=/home/root/nvp_ch$1$([ $2 = Y ] && echo _tp).yuyv
	rm -f $OUT
	v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=3 --stream-to=$OUT >/dev/null 2>&1 &
	PID=$!
	sleep 1; busybox devmem $B+0x504 32 0xFFFFFFFF
	for o in 0x484 0x494 0x4A4 0x4B4; do busybox devmem $B+$o 32 0xFFFFFFFF; done
	sleep 0.5
	st="DLST=$(r $B+0x480)/$(r $B+0x490)/$(r $B+0x4A0)/$(r $B+0x4B0) VCST0=$(r $B+0x500) VLOSS=$(vloss)"
	i=0; while kill -0 $PID 2>/dev/null && [ $i -lt 40 ]; do usleep 100000; i=$((i + 1)); done
	kill -9 $PID 2>/dev/null; wait $PID 2>/dev/null
	sz=$(stat -c %s $OUT 2>/dev/null || echo 0)
	printf "ch%s tp=%s  bytes=%-9s (%s/3 frames)  %s\n" $1 $2 $sz $((sz / 4147200)) "$st"
	sleep 0.3
}

echo "=== VLOSS bit n = 1: camera n has no video (Cam1 = bit0)"
for ch in 0 1 2 3; do cap $ch N; done
for ch in 0 1 2 3; do cap $ch Y; done
echo N > $P/test_pattern

echo "=== Cam1 fps, 100 frames, no file"
echo 0 > $P/channel
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100 2>&1 | tr '\r' '\n' | grep fps | tail -n 3 &
PID=$!
i=0; while kill -0 $PID 2>/dev/null && [ $i -lt 150 ]; do usleep 100000; i=$((i + 1)); done
killall -9 v4l2-ctl 2>/dev/null
echo "=== dmesg"; dmesg | grep -iE "nvp6324|csi2" | tail -n 6
