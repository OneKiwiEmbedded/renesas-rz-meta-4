#!/bin/sh
# NVP6324: take one snapshot from each of the 4 cameras, one after another
# (driver captures one camera at a time). Files: /home/root/snap_cam1..4.yuyv
# Also prints which camera inputs have no video signal (NVP VLOSS).
# Usage: sh nvp_snap4.sh

P=/sys/module/nvp6324/parameters
VCP=$(ls /sys/module/*/parameters/vc_select 2>/dev/null | head -n 1)
FBP=$(ls /sys/module/*/parameters/full_bypass 2>/dev/null | head -n 1)
[ -n "$VCP" ] || { echo "kernel has no vc_select: only Cam1 can be captured"; exit 1; }

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.3
echo Y > $P/vendor_vc; echo N > $P/test_pattern; echo 3 > $P/data_out_mode
[ -n "$FBP" ] && echo Y > $FBP
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV

for ch in 0 1 2 3; do
	cam=$((ch + 1))
	OUT=/home/root/snap_cam$cam.yuyv
	rm -f $OUT
	echo $ch > $P/channel; echo $ch > $VCP
	# skip 5 frames (exposure settles), keep 1
	v4l2-ctl -d /dev/video0 --stream-mmap --stream-skip=5 --stream-count=1 --stream-to=$OUT > /dev/null 2>&1 &
	PID=$!
	i=0; while kill -0 $PID 2>/dev/null && [ $i -lt 50 ]; do usleep 100000; i=$((i + 1)); done
	kill -9 $PID 2>/dev/null; wait $PID 2>/dev/null
	i2cset -f -y 6 0x31 0xFF 0x00; vl=$(i2cget -f -y 6 0x31 0xA0)
	sig=$(( (vl >> ch) & 1 ))
	sz=$(stat -c %s $OUT 2>/dev/null || echo 0)
	printf "Cam%s (channel %s): %-8s file=%s byte  VLOSS=%s\n" $cam $ch \
		"$([ $sig = 1 ] && echo NO-VIDEO || echo video)" $sz $vl
	sleep 0.3
done
echo 0 > $P/channel; echo 0 > $VCP
echo "Files: /home/root/snap_cam1.yuyv .. snap_cam4.yuyv"
