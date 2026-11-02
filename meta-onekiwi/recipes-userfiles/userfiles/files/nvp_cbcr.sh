#!/bin/sh
# Final live check before baking into the driver:
#  4 lanes @ ~979 Mbps, IVT fix, motion OFF, and DATA_OUT_MODE (Bank0 0x1C):
#    0x08 = normal (data arrives as Y V Y U)
#    0x38 = Cb/Cr change (expected Y U Y V = standard YUYV)
# Saves one frame-aligned frame per mode: /home/root/cbcr_08.raw, cbcr_38.raw
# Usage: sh nvp_cbcr.sh

B=0x16000000
CPG_RST_12=0x10420930
N=/sys/module/nvp6324/parameters
C=/sys/module/rzg2l_csi2/parameters
LOG=/tmp/nvp_cb.log
RAW=/tmp/nvp_cb.raw
SIZE=4147200
r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $(printf "0x%08x" $(($2))); }
nw() { i2cset -f -y 6 0x31 0xFF $1; i2cset -f -y 6 0x31 $2 $3; }
save() {	# last COMPLETE frame of the stream file
	sleep 1.5
	n=$(( $(stat -c %s $RAW) / SIZE ))
	dd if=$RAW of=/home/root/cbcr_$1.raw bs=$SIZE skip=$((n - 1)) count=1 2>/dev/null
	echo "cbcr_$1.raw (frame $n): $(head -c 16 /home/root/cbcr_$1.raw | od -An -tx1)"
}

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.5
rm -f /home/root/img_*.raw /home/root/cbcr_*.raw
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=UYVY
echo 0 > $N/channel; echo N > $N/test_pattern; echo N > $N/vendor_vc; echo N > $N/cont_clk
echo 0 > $C/lane_map; echo 0 > $C/timctl_low; echo 0 > $C/dphy_swap
echo 0 > $C/data_lanes; echo 4 > $N/mipi_lanes; echo 0 > $C/hs_settle

rm -f $LOG $RAW
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=300 --stream-to=$RAW > $LOG 2>&1 &
PID=$!
( while kill -0 $PID 2>/dev/null; do
	i=1
	while [ $i -le 4 ]; do
		mb=$(r $((B + 0x40 + (i - 1) * 8)))
		[ $(($mb)) -ne 0 ] && w $((B + 0xB4 + i * 8)) $(($mb + SIZE - 32))
		i=$((i + 1))
	done
	usleep 20000
  done ) &
PATCHER=$!
sleep 1

nw 0x21 0x40 0x90; nw 0x21 0x41 0x00
nw 0x21 0x44 0x00; nw 0x21 0x49 0xF3; nw 0x21 0x49 0xF0; nw 0x21 0x44 0x02
w $B+0x41C 0; w $B+0x418 $(( (8 << 16) | 4 )); w $B+0x81C $((21 << 8)); w $B+0x834 0x90
w $CPG_RST_12 0x00800000; usleep 2000; w $CPG_RST_12 0x00800080; usleep 1000
w $B+0x41C 1
for o in 0x00 0x07 0x0E 0x15; do nw 0x04 $o 0x01; done		# motion off

nw 0x00 0x1C 0x08; save 08
nw 0x00 0x1C 0x38; save 38
nw 0x00 0x1C 0x08
i2cset -f -y 6 0x31 0xFF 0x00

kill $PATCHER 2>/dev/null
kill $PID 2>/dev/null; sleep 0.3; kill -9 $PID 2>/dev/null
echo "frames: $(tr -cd '<' < $LOG | wc -c)"
rm -f $RAW
ls -l /home/root/cbcr_*.raw
