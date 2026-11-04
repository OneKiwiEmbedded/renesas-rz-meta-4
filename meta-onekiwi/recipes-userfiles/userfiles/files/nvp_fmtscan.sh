#!/bin/sh
# NVP6324: find the video standard of one camera input.
# Tries each standard on channel <ch> (others stay ahd25), starts a short
# stream so the driver programs the decoder, then reads VLOSS (bank0 0xA0)
# and the lock bytes bank0 0xD0/0xD4/0xD8 (+ch) that are 0x01 on the
# working AHD cameras and 0x00 on the unknown one.
# Needs a kernel with the cam_fmt parameter.
# Usage: sh nvp_fmtscan.sh <ch 0..3>   (ch 1 = Cam2)

CH=${1:-1}
P=/sys/module/nvp6324/parameters
VCP=$(ls /sys/module/*/parameters/vc_select 2>/dev/null | head -n 1)
[ -e $P/cam_fmt ] || { echo "kernel has no nvp6324 cam_fmt parameter: build and flash first"; exit 1; }

rd() { i2cset -f -y 6 0x31 0xFF $1; i2cget -f -y 6 0x31 $2; }

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.3
echo Y > $P/vendor_vc; echo N > $P/test_pattern; echo 3 > $P/data_out_mode; echo 25 > $P/ahd_fps
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV
echo $CH > $P/channel; [ -n "$VCP" ] && echo $CH > $VCP

for f in ahd25 ahd30 tvi25 tvi30 cvi25 cvi30 ahd720p25 ahd720p30 tvi720p25 tvi720p30 cvi720p25 cvi720p30 ahd720p25exb ahd720p30exb; do
	l=""; for c in 0 1 2 3; do [ $c = $CH ] && l="$l$f," || l="${l}ahd25,"; done
	echo ${l%,} > $P/cam_fmt
	v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100000 > /dev/null 2>&1 &
	PID=$!
	sleep 2.5
	vl=$(rd 0x00 0xA0)
	lk="$(rd 0x00 $((0xD0 + CH))) $(rd 0x00 $((0xD4 + CH))) $(rd 0x00 $((0xD8 + CH)))"
	e0=$(rd 0x00 $((0xE0 + CH)))
	kill -9 $PID 2>/dev/null; wait $PID 2>/dev/null
	sig=$(( (vl >> CH) & 1 ))
	printf "Cam%s %-10s VLOSS=%s -> %-8s lock(D0/D4/D8)=%s E0=%s\n" $((CH + 1)) $f $vl \
		"$([ $sig = 1 ] && echo no-video || echo VIDEO)" "$lk" $e0
	sleep 0.3
done
i2cset -f -y 6 0x31 0xFF 0x00
echo ahd25,ahd25,ahd25,ahd25 > $P/cam_fmt; echo 0 > $P/channel; [ -n "$VCP" ] && echo 0 > $VCP
echo "Done. cam_fmt reset to ahd25 for all channels."
