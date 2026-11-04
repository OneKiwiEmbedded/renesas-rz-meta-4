#!/bin/sh
# Step 3: show all 4 NVP6324 cameras at once (2x2 mosaic) on the Wayland
# display (Weston on HDMI / USB-HDMI). Ctrl+C to stop.
#   CRU multi-VC (svc_count=4) -> nvp_view4.py (mosaic 1920x1080 YUYV)
#   -> gst fdsrc ! rawvideoparse ! videoconvert ! waylandsink
# Usage: sh nvp_view4.sh [rotate180=0|1]
N=/sys/module/nvp6324/parameters
SVP=$(ls /sys/module/*/parameters/svc_count 2>/dev/null | head -n 1)
VCP=$(ls /sys/module/*/parameters/vc_select 2>/dev/null | head -n 1)
FBP=$(ls /sys/module/*/parameters/full_bypass 2>/dev/null | head -n 1)
[ -n "$SVP" ] || { echo "kernel has no svc_count"; exit 1; }
export XDG_RUNTIME_DIR=/run/user/0
[ -n "$WAYLAND_DISPLAY" ] || export WAYLAND_DISPLAY=wayland-0

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.3
echo Y > $N/vendor_vc; echo N > $N/test_pattern; echo 3 > $N/data_out_mode; echo 25 > $N/ahd_fps
[ -e $N/cam_fmt ] && echo ahd25,ahd25,ahd25,ahd25 > $N/cam_fmt
[ -n "$FBP" ] && echo Y > $FBP
echo 4 > $N/channel; echo 0 > $VCP; echo 4 > $SVP
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV > /dev/null

trap 'echo 1 > $SVP; echo 0 > $N/channel; echo 0 > $VCP' EXIT
python3 /home/root/nvp_view4.py ${1:-0} | gst-launch-1.0 fdsrc fd=0 blocksize=4147200 ! \
	rawvideoparse width=1920 height=1080 format=yuy2 framerate=25/1 ! \
	queue max-size-buffers=2 leaky=downstream ! videoconvert ! fpsdisplaysink video-sink=waylandsink sync=false text-overlay=false -v 2>&1 | \
	grep -E "nvp_view4|rendered|ERROR|WARN"
