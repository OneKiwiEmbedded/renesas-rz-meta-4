#!/bin/sh
# 4 lanes @ ~979 Mbps (clean link) + IVT fix, then apply NVP image settings one
# at a time and save one frame after each step to /home/root/img_<n>.raw:
#   0 baseline (vendor init)
#   1 motion detection OFF on all channels (Bank4 0x00/0x07/0x0E/0x15 = 0x01)
#   2 + DATA_OUT_MODE ch1 = normal Y 16-235 (Bank0 0x1C upper nibble = 0)
# Also dumps the NVP status / colour registers of channel 1.
# Usage: sh nvp_imgtune.sh

B=0x16000000
CPG_RST_12=0x10420930
N=/sys/module/nvp6324/parameters
C=/sys/module/rzg2l_csi2/parameters
LOG=/tmp/nvp_it.log
RAW=/tmp/nvp_it.raw
SIZE=4147200
r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $(printf "0x%08x" $(($2))); }
nw() { i2cset -f -y 6 0x31 0xFF $1; i2cset -f -y 6 0x31 $2 $3; }
nr() { i2cset -f -y 6 0x31 0xFF $1; i2cget -f -y 6 0x31 $2; }
save() {
	sleep 1.5
	tail -c $SIZE $RAW > /home/root/img_$1.raw
	echo "img_$1.raw: $(head -c 16 /home/root/img_$1.raw | od -An -tx1)"
}

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.5
rm -f /tmp/nvp_r4.raw /home/root/img_*.raw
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
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=400 --stream-to=$RAW > $LOG 2>&1 &
PID=$!
( while kill -0 $PID 2>/dev/null; do		# IVT write-end fix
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

# lane rate ~979 Mbps (NVP PLL 0x40=0x90), RX hs-settle 21, MCT2 for 979 Mbps
nw 0x21 0x40 0x90; nw 0x21 0x41 0x00
nw 0x21 0x44 0x00; nw 0x21 0x49 0xF3; nw 0x21 0x49 0xF0; nw 0x21 0x44 0x02
w $B+0x41C 0; w $B+0x418 $(( (8 << 16) | 4 )); w $B+0x81C $((21 << 8)); w $B+0x834 0x90
w $CPG_RST_12 0x00800000; usleep 2000; w $CPG_RST_12 0x00800080; usleep 1000
w $B+0x41C 1
sleep 0.5
w $B+0x504 0xFFFFFFFF; sleep 0.5
echo "link: DLST=$(r $B+0x480)/$(r $B+0x490)/$(r $B+0x4A0)/$(r $B+0x4B0) VCST0=$(r $B+0x500)"

echo "=== NVP ch1 registers"
echo "B0 0x08 (fmt det)=$(nr 0x00 0x08) 0x0C(bright)=$(nr 0x00 0x0C) 0x10(contrast)=$(nr 0x00 0x10) 0x18=$(nr 0x00 0x18) 0x1C(data_out)=$(nr 0x00 0x1C)"
echo "B0 0x3C(sat)=$(nr 0x00 0x3C) 0x40(hue)=$(nr 0x00 0x40) 0x44=$(nr 0x00 0x44) 0x48=$(nr 0x00 0x48) 0xA0(novid)=$(nr 0x00 0xA0) 0xF0=$(nr 0x00 0xF0)"
echo "B4 0x00(motion ch1)=$(nr 0x04 0x00) 0x07=$(nr 0x04 0x07) 0x0E=$(nr 0x04 0x0E) 0x15=$(nr 0x04 0x15)"

save 0
for o in 0x00 0x07 0x0E 0x15; do nw 0x04 $o 0x01; done
echo "motion OFF"
save 1
v=$(nr 0x00 0x1C); nw 0x00 0x1C $(( $v & 0x0F ))
echo "DATA_OUT_MODE ch1: $v -> $(nr 0x00 0x1C)"
save 2
i2cset -f -y 6 0x31 0xFF 0x00

kill $PATCHER 2>/dev/null
kill $PID 2>/dev/null; sleep 0.3; kill -9 $PID 2>/dev/null
echo "frames: $(tr -cd '<' < $LOG | wc -c)"
rm -f $RAW
ls -l /home/root/img_*.raw
