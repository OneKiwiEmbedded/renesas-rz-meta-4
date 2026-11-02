#!/bin/sh
# NVP6324: frames on ch1..3 come back all zero = CRU sees FS/FE on VC n but no
# line data. Guess: the NVP puts FS/FE on VC n but lines on the manual VC
# (Bank21 0x0E = 0). Test with auto VC (nvp6324 vendor_vc=Y) and manual VC = n.
# Saves 3 frames per case to /home/root/t4_<case>.yuyv; prints non-zero bytes.
# Usage: sh nvp_vctest4.sh

P=/sys/module/nvp6324/parameters
VCP=$(ls /sys/module/*/parameters/vc_select | head -n 1)
FBP=$(ls /sys/module/*/parameters/full_bypass | head -n 1)

media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV

# $1 name $2 channel $3 full_bypass $4 vendor_vc $5 data_out_mode
cap() {
	echo $2 > $P/channel; echo $2 > $VCP; echo $3 > $FBP
	echo $4 > $P/vendor_vc; echo $5 > $P/data_out_mode; echo N > $P/test_pattern
	OUT=/home/root/t4_$1.yuyv; rm -f $OUT
	v4l2-ctl -d /dev/video0 --stream-mmap --stream-skip=3 --stream-count=3 --stream-to=$OUT > /dev/null 2>&1 &
	PID=$!
	i=0; while kill -0 $PID 2>/dev/null && [ $i -lt 60 ]; do usleep 100000; i=$((i + 1)); done
	kill -9 $PID 2>/dev/null; wait $PID 2>/dev/null
	sz=$(stat -c %s $OUT 2>/dev/null || echo 0)
	nz=$(dd if=$OUT bs=4147200 skip=2 count=1 2>/dev/null | tr -d '\000' | wc -c)
	printf "%-14s ch%s bypass=%s vendor_vc=%s mode=%s  bytes=%-9s nonzero_in_last_frame=%s\n" $1 $2 $3 $4 $5 $sz $nz
	sleep 0.3
}

cap ch0_N_m0  0 N N 0
cap ch1_N_vvc 1 N Y 3
cap ch2_N_vvc 2 N Y 3
cap ch3_N_vvc 3 N Y 3
cap ch2_Y_vvc 2 Y Y 3
cap ch0_N_vvc 0 N Y 3

# restore defaults
echo 0 > $P/channel; echo 0 > $VCP; echo Y > $FBP; echo N > $P/vendor_vc; echo 3 > $P/data_out_mode
echo "=== dmesg"; dmesg | grep -iE "nvp6324|cru0" | tail -n 4
