#!/bin/sh
# NVP6324 step 1b: confirm a link rate with all 4 cameras ON (ARB 0xFF).
# For each candidate rate and each VC 0..3 (CRU captures one VC at a time,
# the other 3 cameras keep streaming on the link):
#   - count CRU frames over T s  -> fps of that camera while 4 are on
#   - read DLST / VCST and the NVP collision counters
#   - save one frame to /home/root/l4_<mbps>_cam<n>.yuyv (check the image)
# Usage: sh nvp_link4long.sh [T seconds=10] [rates="0x9800:1049 0x9C00:1076 0xA000:1104"]

T=${1:-10}
RATES=${2:-"0x9800:1049 0x9C00:1076 0xA000:1104"}
B=0x16000000
N=/sys/module/nvp6324/parameters
C=/sys/module/rzg2l_csi2/parameters
VCP=$(ls /sys/module/*/parameters/vc_select 2>/dev/null | head -n 1)
FBP=$(ls /sys/module/*/parameters/full_bypass 2>/dev/null | head -n 1)
[ -e $N/mipi_pll ] && [ -e $C/force_mbps ] || { echo "kernel has no mipi_pll / force_mbps"; exit 1; }

r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $(printf "0x%08x" $(($2))); }
nvw() { i2cset -f -y 6 0x31 0xFF $1; i2cset -f -y 6 0x31 $2 $3; }
nvr() { i2cset -f -y 6 0x31 0xFF $1; printf "%d" $(i2cget -f -y 6 0x31 $2); }
irq() { grep cru0 /proc/interrupts | head -n 1 | awk '{s=0; for (i = 2; i <= NF && $i ~ /^[0-9]+$/; i++) s += $i; print s}'; }
now() { awk '{print $1}' /proc/uptime; }

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.3
echo Y > $N/vendor_vc; echo N > $N/test_pattern; echo 3 > $N/data_out_mode; echo 25 > $N/ahd_fps
echo N > $N/cont_clk; echo N > $C/rx_deskew
[ -e $N/cam_fmt ] && echo ahd25,ahd25,ahd25,ahd25 > $N/cam_fmt
[ -n "$FBP" ] && echo Y > $FBP
echo 4 > $N/channel
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV > /dev/null

echo "4 cameras on (ARB 0xFF), T=${T}s per camera. Want ~25.00 fps, coll 0, DLST 0"
for e in $RATES; do
	pll=${e%%:*}; mbps=${e##*:}
	echo $pll > $N/mipi_pll; echo $mbps > $C/force_mbps
	for vc in 0 1 2 3; do
		echo $vc > $VCP
		OUT=/home/root/l4_${mbps}_cam$((vc + 1)).yuyv
		rm -f $OUT
		# skip 2 s of frames, save 1, then keep streaming (no file) for the count
		v4l2-ctl -d /dev/video0 --stream-mmap --stream-skip=50 --stream-count=1 --stream-to=$OUT > /dev/null 2>&1
		v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100000 > /dev/null 2>&1 &
		PID=$!
		sleep 1.5
		nvw 0x20 0x43 0x0F; nvw 0x20 0x43 0x00
		for o in 0x484 0x494 0x4A4 0x4B4 0x504 0x514 0x524 0x534; do w $B+$o 0xFFFFFFFF; done
		t0=$(now); i0=$(irq)
		sleep $T
		t1=$(now); i1=$(irq)
		dl="$(r $B+0x480)/$(r $B+0x490)/$(r $B+0x4A0)/$(r $B+0x4B0)"
		vs=$(r $B+$((0x500 + vc * 0x10)))
		co="$(nvr 0x20 0x68)/$(nvr 0x20 0x69)/$(nvr 0x20 0x6A)/$(nvr 0x20 0x6B)"
		kill -9 $PID 2>/dev/null; wait $PID 2>/dev/null
		i2cset -f -y 6 0x31 0xFF 0x00
		fps=$(awk -v n=$((i1 - i0)) -v a=$t0 -v b=$t1 'BEGIN { printf "%.2f", n / (b - a) }')
		printf "%5s Mbps Cam%s (VC%s): %s fps | coll=%s | DLST=%s | VCST%s=%s | file=%s\n" \
			$mbps $((vc + 1)) $vc $fps $co "$dl" $vc $vs $(stat -c %s $OUT 2>/dev/null || echo 0)
		sleep 0.5
	done
done
echo 0 > $N/mipi_pll; echo 0 > $C/force_mbps
echo 0 > $N/channel; echo 0 > $VCP
echo "Done (defaults restored). Images: /home/root/l4_<mbps>_cam1..4.yuyv"
