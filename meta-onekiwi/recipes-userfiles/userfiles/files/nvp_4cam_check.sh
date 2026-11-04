#!/bin/sh
# Set up 4-camera multi-VC capture (channel=4, svc_count=4, 1920x1080 YUYV)
# and run nvp_4cam_check.py: per camera, which rows come out broken.
# svc=1 + vc=n: same 4 cameras on the link (ARB 0xFF) but the CRU takes only
# VC n (single-VC reference for the multi-VC broken-line comparison).
# Also prints CRU interrupt status 1/2 (FIFO overflow = INTS1 bit0).
# axilen: rzg2l_cru axilen (AXI burst), bypass: Y full bypass / N image processing
# Usage: sh nvp_4cam_check.sh [seconds=30] [step=25] [svc=4] [vc=0] [axilen=6] [bypass=Y]
N=/sys/module/nvp6324/parameters
SVP=$(ls /sys/module/*/parameters/svc_count 2>/dev/null | head -n 1)
VCP=$(ls /sys/module/*/parameters/vc_select 2>/dev/null | head -n 1)
FBP=$(ls /sys/module/*/parameters/full_bypass 2>/dev/null | head -n 1)
[ -n "$SVP" ] || { echo "kernel has no svc_count"; exit 1; }
killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.3
BYP=${6:-Y}; AXP=$(ls /sys/module/*/parameters/axilen 2>/dev/null | head -n 1)
[ -n "$AXP" ] && echo ${5:-6} > $AXP
echo Y > $N/vendor_vc; echo N > $N/test_pattern; echo 25 > $N/ahd_fps
[ $BYP = Y ] && echo 3 > $N/data_out_mode || echo 0 > $N/data_out_mode
[ -e $N/cam_fmt ] && echo ahd25,ahd25,ahd25,ahd25 > $N/cam_fmt
[ -n "$FBP" ] && echo $BYP > $FBP
echo 4 > $N/channel; echo ${4:-0} > $VCP; echo ${3:-4} > $SVP
echo "svc_count=${3:-4} vc_select=${4:-0} axilen=$([ -n "$AXP" ] && cat $AXP) full_bypass=$BYP (4 cameras on the link)"
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV > /dev/null
python3 /home/root/nvp_4cam_check.py ${1:-30} ${2:-25} &
PY=$!
B=0x16000000; fo=0; i=0
while kill -0 $PY 2>/dev/null; do
	s1=$(busybox devmem 0x1600000C)
	[ $(( s1 & 1 )) = 1 ] && fo=$((fo + 1))
	i=$((i + 1)); usleep 200000
done
wait $PY
echo "CRU INTS1 FIFO-overflow flag seen in $fo of $i polls"
echo 1 > $SVP; echo 0 > $N/channel; echo 0 > $VCP
[ -n "$AXP" ] && echo 6 > $AXP; [ -n "$FBP" ] && echo Y > $FBP; echo 3 > $N/data_out_mode
