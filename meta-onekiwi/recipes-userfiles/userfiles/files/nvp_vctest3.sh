#!/bin/sh
# NVP6324 (kernel with rzg2l vc_select): start the stream as camera 1
# (clean link start) with the CRU already listening on VC n, then switch the
# NVP arbiter live to camera n. Saves 2 frames to /home/root/nvp_vc_ch<n>.yuyv.
# Usage: sh nvp_vctest3.sh

B=0x16000000
P=/sys/module/nvp6324/parameters
VCP=$(ls /sys/module/*/parameters/vc_select 2>/dev/null | head -n 1)
[ -n "$VCP" ] || { echo "no vc_select in this kernel"; exit 1; }
r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $(printf "0x%08x" $(($2))); }
nvw() { i2cset -f -y 6 0x31 0xFF $1; i2cset -f -y 6 0x31 $2 $3; }
irq() { grep cru0 /proc/interrupts | head -n 1 | awk '{print $2}'; }

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.3
echo 0 > $P/channel; echo N > $P/test_pattern
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV

for ch in 1 2 3; do
	echo $ch > $VCP
	OUT=/home/root/nvp_vc_ch$ch.yuyv
	rm -f $OUT
	v4l2-ctl -d /dev/video0 --stream-mmap --stream-skip=25 --stream-count=2 --stream-to=$OUT > /dev/null 2>&1 &
	PID=$!
	sleep 1
	for o in 0x484 0x494 0x4A4 0x4B4; do w $B+$o 0xFFFFFFFF; done
	usleep 300000
	d0="$(r $B+0x480)/$(r $B+0x490)/$(r $B+0x4A0)/$(r $B+0x4B0)"
	nvw 0x20 0x00 0x00; nvw 0x20 0x40 0x01; nvw 0x20 0x40 0x00
	nvw 0x20 0x00 $(printf "0x%02x" $((0x11 << ch)))
	i2cset -f -y 6 0x31 0xFF 0x00
	for o in 0x484 0x494 0x4A4 0x4B4 0x504 0x514 0x524 0x534; do w $B+$o 0xFFFFFFFF; done
	i0=$(irq); sleep 1; i1=$(irq)
	st="DLST before=$d0 after=$(r $B+0x480)/$(r $B+0x490)/$(r $B+0x4A0)/$(r $B+0x4B0) VCST0..3=$(r $B+0x500)/$(r $B+0x510)/$(r $B+0x520)/$(r $B+0x530) ICnSVC=$(r $B+0x1FC)"
	i=0; while kill -0 $PID 2>/dev/null && [ $i -lt 50 ]; do usleep 100000; i=$((i + 1)); done
	kill -9 $PID 2>/dev/null; wait $PID 2>/dev/null
	sz=$(stat -c %s $OUT 2>/dev/null || echo 0)
	echo "ch$ch irq/s=$((i1 - i0)) file=$sz ($((sz / 4147200))/2 frames) $st"
	sleep 0.5
done
echo 0 > $VCP
echo "=== dmesg"; dmesg | grep -iE "nvp6324|csi2|ICnSVC" | tail -n 3
