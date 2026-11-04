#!/bin/sh
# Quick GPU (zero-copy) live view of the NVP6324 cameras, no app build:
#   v4l2src io-mode=dmabuf -> glupload (GPU imports the CRU buffer)
#   -> glcolorconvert (YUYV->RGB on GPU) -> [glshader 2x2] -> glimagesink
# The CPU never reads the (uncached) camera buffers.
# Modes:
#   1cam  : one camera (vc_select=0), 1920x1080 - checks the dmabuf/GL path
#   stack : svc_count=4 buffer shown as 1920x4320 (4 cameras stacked)
#   quad  : svc_count=4, GPU shader rearranges into a 2x2 mosaic 1920x1080
#   bench : like quad but rendered to fakesink (camera + GPU fps without the
#           display; the USB-HDMI adapter itself tops out at ~12-14 fps)
# 1920x4320 (4 frames stacked) exceeds the 4096 limit (CRU format / GPU
# texture), so the same memory is read as 3840x2160: wide row k = stacked
# rows 2k (left half) and 2k+1 (right half); the shader undoes that.
#   debug1/debug4: 4 s with GST_DEBUG on glupload + v4l2 buffer pool, prints
#           why the upload path is chosen / fails (1 camera / 4 cameras)
#   vspm1 : 1 camera through the Renesas VSPM hardware (YUYV -> BGRx scale,
#           dmabuf in/out, no CPU copy) -> waylandsink
#   vspm4 : 4-camera buffer read as 1920x4320, VSPM scales to 480x1080
#           (4 cameras stacked) -> waylandsink
#   vspm4bench : as vspm4 but to fakesink (camera + VSPM fps, no display)
#   NOTE: VSPM rejects a 4320-line input ("code not implemented", black).
#   vspm4w / vspm4wbench: the 4-camera buffer read as 3840x2160 (within the
#           VSP limits); left half = even lines of the 4 stacked cameras,
#           right half = odd lines. VSPM scales to 960x540 -> waylandsink.
# NOTE: gst 1.16 glupload here rejects both dmabuf importers and falls back
# to "Raw Data" (CPU copy), so the GL modes are NOT zero-copy.
# Usage: sh nvp_gl4.sh [vspm4w|vspm4wbench|vspm1|vspm4|vspm4bench|quad|bench|stack|1cam|debug1|debug4] [rotate180=0|1]
# Prints rendered fps (fpsdisplaysink). Ctrl+C to stop.
MODE=${1:-quad}; ROT=${2:-0}
N=/sys/module/nvp6324/parameters
SVP=$(ls /sys/module/*/parameters/svc_count 2>/dev/null | head -n 1)
VCP=$(ls /sys/module/*/parameters/vc_select 2>/dev/null | head -n 1)
FBP=$(ls /sys/module/*/parameters/full_bypass 2>/dev/null | head -n 1)
export XDG_RUNTIME_DIR=/run/user/0
[ -n "$WAYLAND_DISPLAY" ] || export WAYLAND_DISPLAY=wayland-0

killall -9 v4l2-ctl gst-launch-1.0 python3 2>/dev/null; sleep 0.3
echo Y > $N/vendor_vc; echo N > $N/test_pattern; echo 3 > $N/data_out_mode; echo 25 > $N/ahd_fps
[ -e $N/cam_fmt ] && echo ahd25,ahd25,ahd25,ahd25 > $N/cam_fmt
[ -n "$FBP" ] && echo Y > $FBP
echo 0 > $VCP
if [ $MODE = 1cam ] || [ $MODE = debug1 ] || [ $MODE = vspm1 ]; then echo 0 > $N/channel; echo 1 > $SVP; H=1080
else echo 4 > $N/channel; echo 4 > $SVP; H=4320; fi
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV > /dev/null

# 2x2: output quadrant (qx,qy) shows camera c = qy*2+qx. Stacked row
# ty = c*1080 + y lives in the 3840x2160 texture at row ty/2, x + (ty%2)*1920.
if [ $ROT = 1 ]; then L="vec2 l = 1.0 - (v_texcoord * 2.0 - q);"; else L="vec2 l = v_texcoord * 2.0 - q;"; fi
FRAG="precision highp float; varying vec2 v_texcoord; uniform sampler2D tex; void main () { vec2 q = floor(v_texcoord * 2.0); $L float c = q.y * 2.0 + q.x; float ty = floor((c + l.y) * 1080.0); float wr = floor(ty * 0.5); float h = ty - wr * 2.0; gl_FragColor = texture2D(tex, vec2((l.x * 1920.0 + h * 1920.0) / 3840.0, (wr + 0.5) / 2160.0)); }"

trap 'echo 1 > $SVP; echo 0 > $N/channel; echo 0 > $VCP' EXIT
SRC="v4l2src device=/dev/video0 io-mode=dmabuf ! video/x-raw,format=YUY2,width=1920,height=1080"
SINK="fpsdisplaysink video-sink=glimagesink sync=false text-overlay=false"
dbg() {	# $1 = extra caps element or empty
	GST_DEBUG="glupload:6,gluploadelement:6,v4l2bufferpool:5,v4l2allocator:5,gldmabufbufferpool:5" 	gst-launch-1.0 $SRC $1 ! glupload ! glcolorconvert ! fakesink > /tmp/gldbg.log 2>&1 &
	G=$!; sleep 4; kill -TERM $G; sleep 1; kill -9 $G 2>/dev/null
	echo "=== log lines: $(wc -l < /tmp/gldbg.log)  (full log: /tmp/gldbg.log)"
	grep -iE "dmabuf|dma-buf|import|accept|size|fail|error|upload method|transfer|bytesused|length" /tmp/gldbg.log | 		sed 's/^.*\(gst[a-z0-9_]*\.c:[0-9]*:\)//' | sort | uniq -c | sort -rn | head -40
}
VSPM="vspmfilter dmabuf-use=true"
case $MODE in
vspm1)
	gst-launch-1.0 -v $SRC ! $VSPM ! video/x-raw,format=BGRx,width=1920,height=1080 ! 		fpsdisplaysink video-sink=waylandsink sync=false text-overlay=false 2>&1 ;;
vspm4)
	gst-launch-1.0 -v $SRC ! capssetter caps="video/x-raw,width=1920,height=4320" ! $VSPM ! 		video/x-raw,format=BGRx,width=480,height=1080 ! 		fpsdisplaysink video-sink=waylandsink sync=false text-overlay=false 2>&1 ;;
vspm4w)
	gst-launch-1.0 -v $SRC ! capssetter caps="video/x-raw,width=3840,height=2160" ! $VSPM ! 		video/x-raw,format=BGRx,width=960,height=540 ! 		fpsdisplaysink video-sink=waylandsink sync=false text-overlay=false 2>&1 ;;
vspm4wbench)
	gst-launch-1.0 -v $SRC ! capssetter caps="video/x-raw,width=3840,height=2160" ! $VSPM ! 		video/x-raw,format=BGRx,width=960,height=540 ! 		fpsdisplaysink video-sink=fakesink sync=false text-overlay=false 2>&1 ;;
vspm4bench)
	gst-launch-1.0 -v $SRC ! capssetter caps="video/x-raw,width=1920,height=4320" ! $VSPM ! 		video/x-raw,format=BGRx,width=480,height=1080 ! 		fpsdisplaysink video-sink=fakesink sync=false text-overlay=false 2>&1 ;;
debug1)
	dbg "" ; exit ;;
debug4)
	dbg "! capssetter caps=video/x-raw,width=3840,height=2160" ; exit ;;
1cam)
	gst-launch-1.0 -v $SRC ! glupload ! glcolorconvert ! $SINK 2>&1 ;;
stack)
	gst-launch-1.0 -v $SRC ! capssetter caps="video/x-raw,height=$H" ! glupload ! glcolorconvert ! $SINK 2>&1 ;;
*)
	gst-launch-1.0 -v $SRC ! capssetter caps="video/x-raw,height=$H" ! glupload ! glcolorconvert ! \
		glshader fragment="$FRAG" ! "video/x-raw(memory:GLMemory),width=1920,height=1080" ! $SINK 2>&1 ;;
esac | grep -E "rendered|ERROR|WARN|error|not-negotiated|dmabuf|DMABuf"
