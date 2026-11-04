#!/bin/sh
# NVP6324: measure the real frame rate of each camera, one after another.
# No file is written (SD card is too slow). For each channel: start streaming,
# wait 1.5 s, then count CRU frame interrupts over T seconds and read the
# CSI-2 lane/VC status. 25 fps camera -> ~25.0.
# Usage: sh nvp_fps4.sh [seconds=4]

T=${1:-4}
B=0x16000000
P=/sys/module/nvp6324/parameters
VCP=$(ls /sys/module/*/parameters/vc_select 2>/dev/null | head -n 1)
FBP=$(ls /sys/module/*/parameters/full_bypass 2>/dev/null | head -n 1)
[ -n "$VCP" ] || { echo "kernel has no vc_select"; exit 1; }
r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $(printf "0x%08x" $(($2))); }
irq() { grep cru0 /proc/interrupts | head -n 1 | awk '{s=0; for (i = 2; i <= NF && $i ~ /^[0-9]+$/; i++) s += $i; print s}'; }
now() { awk '{print $1}' /proc/uptime; }

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.3
echo Y > $P/vendor_vc; echo N > $P/test_pattern; echo 3 > $P/data_out_mode
[ -e $P/cam_fmt ] && echo ahd25,ahd25,ahd25,ahd25 > $P/cam_fmt
[ -n "$FBP" ] && echo Y > $FBP
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV > /dev/null

for ch in 0 1 2 3; do
	echo $ch > $P/channel; echo $ch > $VCP
	v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100000 > /dev/null 2>&1 &
	PID=$!
	sleep 1.5
	for o in 0x484 0x494 0x4A4 0x4B4 0x504 0x514 0x524 0x534; do w $B+$o 0xFFFFFFFF; done
	t0=$(now); i0=$(irq)
	sleep $T
	t1=$(now); i1=$(irq)
	dl="$(r $B+0x480)/$(r $B+0x490)/$(r $B+0x4A0)/$(r $B+0x4B0)"
	vc=$(r $B+$((0x500 + ch * 0x10)))
	kill -9 $PID 2>/dev/null; wait $PID 2>/dev/null
	i2cset -f -y 6 0x31 0xFF 0x00; vl=$(i2cget -f -y 6 0x31 0xA0)
	fps=$(awk -v n=$((i1 - i0)) -v a=$t0 -v b=$t1 'BEGIN { printf "%.2f", n / (b - a) }')
	printf "Cam%s (ch%s): %s fps  (%s frames / %ss)  VLOSS=%s  DLST0..3=%s  VCST%s=%s\n" \
		$((ch + 1)) $ch $fps $((i1 - i0)) $T $vl "$dl" $ch $vc
	sleep 0.5
done
echo 0 > $P/channel; echo 0 > $VCP
echo "Good: ~25.00 fps, DLST all 0x00000000, VCST 0x03000040 (FS+FE only)"
