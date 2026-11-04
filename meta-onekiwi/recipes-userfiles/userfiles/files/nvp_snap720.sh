#!/bin/sh
# NVP6324: snapshot one camera that sends AHD 720p25 (1280x720) while the
# capture path stays at 1920x1080. The CRU (full bypass) stores the bytes as
# received, so the 720p image should be in the first 1280*2*720 bytes.
# Usage: sh nvp_snap720.sh [ch=1] [fmt=ahd720p25] [WxH capture size=1920x1080]
# Output: /home/root/snap720_cam<ch+1>_<fmt>_<WxH>.yuyv (+ VLOSS / CSI status)

CH=${1:-1}
FMT=${2:-ahd720p25}
SZ=${3:-1920x1080}; W=${SZ%x*}; H=${SZ#*x}
B=0x16000000
P=/sys/module/nvp6324/parameters
VCP=$(ls /sys/module/*/parameters/vc_select 2>/dev/null | head -n 1)
FBP=$(ls /sys/module/*/parameters/full_bypass 2>/dev/null | head -n 1)
[ -e $P/cam_fmt ] || { echo "kernel has no nvp6324 cam_fmt parameter"; exit 1; }
r() { busybox devmem $(printf "0x%08x" $(($1))); }

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.3
echo Y > $P/vendor_vc; echo N > $P/test_pattern; echo 3 > $P/data_out_mode; echo 25 > $P/ahd_fps
[ -n "$FBP" ] && echo Y > $FBP
l=""; for c in 0 1 2 3; do [ $c = $CH ] && l="$l$FMT," || l="${l}ahd25,"; done
echo ${l%,} > $P/cam_fmt
echo $CH > $P/channel; echo $CH > $VCP

media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/${W}x${H} field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/${W}x${H} field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=$W,height=$H,pixelformat=YUYV
v4l2-ctl -d /dev/video0 --get-fmt-video | grep -E "Width|Bytes|Size"

OUT=/home/root/snap720_cam$((CH + 1))_${FMT}_${W}x${H}.yuyv
rm -f $OUT
irq() { grep cru0 /proc/interrupts | head -n 1 | awk '{print $2}'; }
i0=$(irq)
v4l2-ctl -d /dev/video0 --stream-mmap --stream-skip=10 --stream-count=1 --stream-to=$OUT > /dev/null 2>&1 &
PID=$!
sleep 1.5
for o in 0x504 0x514 0x524 0x534; do busybox devmem $(printf "0x%08x" $((B + o))) 32 0xFFFFFFFF; done
sleep 0.5
vc="$(r $B+0x500)/$(r $B+0x510)/$(r $B+0x520)/$(r $B+0x530)"
dl="$(r $B+0x480)/$(r $B+0x490)/$(r $B+0x4A0)/$(r $B+0x4B0)"
i=0; while kill -0 $PID 2>/dev/null && [ $i -lt 60 ]; do usleep 100000; i=$((i + 1)); done
kill -9 $PID 2>/dev/null; wait $PID 2>/dev/null
i1=$(irq)
i2cset -f -y 6 0x31 0xFF 0x00; vl=$(i2cget -f -y 6 0x31 0xA0)
echo "Cam$((CH + 1)) $FMT capture ${W}x${H}: VLOSS=$vl file=$(stat -c %s $OUT 2>/dev/null || echo 0) byte, cru irq=$((i1 - i0))"
echo "DLST0..3=$dl VCST0..3=$vc"
dmesg | grep -iE "nvp6324|csi2|cru" | tail -n 4
echo "cam_fmt left at: $(cat $P/cam_fmt)  (reset: echo ahd25,ahd25,ahd25,ahd25 > $P/cam_fmt)"
