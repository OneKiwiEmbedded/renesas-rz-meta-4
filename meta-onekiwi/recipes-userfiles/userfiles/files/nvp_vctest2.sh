#!/bin/sh
# NVP6324: select camera n via CRU VC select, done with the image converter
# stopped (ICnEN=0 -> ICnSVC -> ICnEN=1). Saves 2 frames per camera to
# /home/root/nvp_vc_ch<n>.yuyv.
# Usage: sh nvp_vctest2.sh

B=0x16000000
P=/sys/module/nvp6324/parameters
r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $(printf "0x%08x" $(($2))); }
nvw() { i2cset -f -y 6 0x31 0xFF $1; i2cset -f -y 6 0x31 $2 $3; }
irq() { grep cru0 /proc/interrupts | head -n 1 | awk '{print $2}'; }
svc_for() { case $1 in 0) echo 0x3210;; 1) echo 0x3201;; 2) echo 0x3012;; 3) echo 0x0213;; esac; }

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.3
echo 0 > $P/channel; echo N > $P/test_pattern
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV

for ch in 1 2 3 0; do
	OUT=/home/root/nvp_vc_ch$ch.yuyv
	rm -f $OUT
	v4l2-ctl -d /dev/video0 --stream-mmap --stream-skip=50 --stream-count=2 --stream-to=$OUT > /dev/null 2>&1 &
	PID=$!
	sleep 1
	nvw 0x20 0x00 0x00; nvw 0x20 0x40 0x01; nvw 0x20 0x40 0x00
	nvw 0x20 0x00 $(printf "0x%02x" $((0x11 << ch)))
	i2cset -f -y 6 0x31 0xFF 0x00
	en=$(r $B+0x1F0)
	w $B+0x1F0 0
	usleep 50000
	w $B+0x1FC $(svc_for $ch)
	s1=$(r $B+0x1FC)
	w $B+0x1F0 $en
	sleep 0.3
	i0=$(irq); sleep 1; i1=$(irq)
	i=0; while kill -0 $PID 2>/dev/null && [ $i -lt 50 ]; do usleep 100000; i=$((i + 1)); done
	kill -9 $PID 2>/dev/null; wait $PID 2>/dev/null
	sz=$(stat -c %s $OUT 2>/dev/null || echo 0)
	echo "ch$ch ICnEN=$en ICnSVC written=$(svc_for $ch) read=$s1 now=$(r $B+0x1FC)  irq/s=$((i1 - i0))  file=$sz ($((sz / 4147200))/2 frames)"
	sleep 0.5
done
echo "=== dmesg"; dmesg | grep -iE "nvp6324|csi2|cru" | tail -n 4
