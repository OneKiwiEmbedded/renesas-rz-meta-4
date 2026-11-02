#!/bin/sh
# NVP6324: 3 cameras transmitting at the same time (arbiter 0x77 = ch0..2)
# at the current 829 Mbps. The CRU still captures one VC at a time, so for
# each VC 0..2 this measures fps, link errors and arbiter collisions while all
# 3 cameras share the link, and saves 2 frames to /home/root/c3_cam<n>.yuyv.
# Usage: sh nvp_3cam.sh [arbiter mask, default 0x77]

ARB=${1:-0x77}
B=0x16000000
P=/sys/module/nvp6324/parameters
VCP=$(ls /sys/module/*/parameters/vc_select 2>/dev/null | head -n 1)
FBP=$(ls /sys/module/*/parameters/full_bypass 2>/dev/null | head -n 1)
[ -n "$VCP" ] || { echo "kernel has no vc_select"; exit 1; }
r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $(printf "0x%08x" $(($2))); }
nvw() { i2cset -f -y 6 0x31 0xFF $1; i2cset -f -y 6 0x31 $2 $3; }
nvr() { i2cset -f -y 6 0x31 0xFF $1; printf "%d" $(i2cget -f -y 6 0x31 $2); }
irq() { grep cru0 /proc/interrupts | head -n 1 | awk '{print $2}'; }

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.3
echo Y > $P/vendor_vc; echo N > $P/test_pattern; echo 3 > $P/data_out_mode
[ -n "$FBP" ] && echo Y > $FBP
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV

echo "=== arbiter $ARB, 829 Mbps; VLOSS=$(i2cset -f -y 6 0x31 0xFF 0x00; i2cget -f -y 6 0x31 0xA0)"
for vc in 0 1 2; do
	OUT=/home/root/c3_cam$((vc + 1)).yuyv; rm -f $OUT
	echo $vc > $P/channel; echo $vc > $VCP
	# skip 40 frames (time to switch the arbiter and measure), then save 2
	v4l2-ctl -d /dev/video0 --stream-mmap --stream-skip=40 --stream-count=2 --stream-to=$OUT > /dev/null 2>&1 &
	PID=$!
	sleep 1
	# all selected channels on, arbiter reset, clear collision counters
	nvw 0x20 0x00 0x00; nvw 0x20 0x40 0x01; nvw 0x20 0x40 0x00
	nvw 0x20 0x43 0x0F; nvw 0x20 0x43 0x00
	nvw 0x20 0x00 $ARB
	i2cset -f -y 6 0x31 0xFF 0x00
	sleep 0.3
	for o in 0x484 0x494 0x4A4 0x4B4 0x504 0x514 0x524 0x534; do w $B+$o 0xFFFFFFFF; done
	i0=$(irq); sleep 2; i1=$(irq)
	st="DLST=$(r $B+0x480)/$(r $B+0x490)/$(r $B+0x4A0)/$(r $B+0x4B0) VCST0..2=$(r $B+0x500)/$(r $B+0x510)/$(r $B+0x520)"
	coli="$(nvr 0x20 0x68)/$(nvr 0x20 0x69)/$(nvr 0x20 0x6A)/$(nvr 0x20 0x6B)"
	i=0; while kill -0 $PID 2>/dev/null && [ $i -lt 60 ]; do usleep 100000; i=$((i + 1)); done
	kill -9 $PID 2>/dev/null; wait $PID 2>/dev/null
	sz=$(stat -c %s $OUT 2>/dev/null || echo 0)
	echo "Cam$((vc + 1)) (VC$vc): fps=$(( (i1 - i0) / 2 )) file=$((sz / 4147200))/2 frames coli=$coli $st"
	sleep 0.5
done
echo 0 > $P/channel; echo 0 > $VCP
echo "fps 25 + VCST 0x03000040 + coli 0 = 3 cameras fit at 829 Mbps"
