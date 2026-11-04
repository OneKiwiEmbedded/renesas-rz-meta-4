#!/bin/sh
# NVP6324 step 2: capture all 4 cameras into ONE buffer (CRU multi-VC).
# nvp6324 channel=4 (ARB 0xFF, camera n on VC n) + rzg2l_cru svc_count=4:
# each V4L2 buffer = 4 x 1920x1080 YUYV (16588800 bytes), camera n at
# offset n * 4147200 (= rows 1080*n of a 1920x4320 picture).
#  1. fps: stream without a file, count CRU frame IRQs over T s (want ~25)
#  2. save F buffers to /home/root/cam4x.yuyv (split into 4 images on the PC)
# Needs a kernel with rzg2l_cru svc_count.
# Usage: sh nvp_4cam.sh [T seconds=10] [F buffers to save=3]

T=${1:-10}
F=${2:-3}
B=0x16000000
N=/sys/module/nvp6324/parameters
SVP=$(ls /sys/module/*/parameters/svc_count 2>/dev/null | head -n 1)
VCP=$(ls /sys/module/*/parameters/vc_select 2>/dev/null | head -n 1)
FBP=$(ls /sys/module/*/parameters/full_bypass 2>/dev/null | head -n 1)
[ -n "$SVP" ] || { echo "kernel has no svc_count parameter: build and flash first"; exit 1; }
r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $(printf "0x%08x" $(($2))); }
nvw() { i2cset -f -y 6 0x31 0xFF $1; i2cset -f -y 6 0x31 $2 $3; }
nvr() { i2cset -f -y 6 0x31 0xFF $1; printf "%d" $(i2cget -f -y 6 0x31 $2); }
irq() { grep cru0 /proc/interrupts | head -n 1 | awk '{s=0; for (i = 2; i <= NF && $i ~ /^[0-9]+$/; i++) s += $i; print s}'; }
now() { awk '{print $1}' /proc/uptime; }

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.3
echo Y > $N/vendor_vc; echo N > $N/test_pattern; echo 3 > $N/data_out_mode; echo 25 > $N/ahd_fps
[ -e $N/cam_fmt ] && echo ahd25,ahd25,ahd25,ahd25 > $N/cam_fmt
[ -e $N/mipi_pll ] && echo 0 > $N/mipi_pll
[ -e /sys/module/rzg2l_csi2/parameters/force_mbps ] && echo 0 > /sys/module/rzg2l_csi2/parameters/force_mbps
[ -n "$FBP" ] && echo Y > $FBP
echo 4 > $N/channel; echo 0 > $VCP; echo 4 > $SVP
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV > /dev/null

echo "=== 1) fps with 4 cameras in one buffer (${T}s, no file)"
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100000 > /tmp/nvp4.log 2>&1 &
PID=$!
sleep 2
nvw 0x20 0x43 0x0F; nvw 0x20 0x43 0x00
for o in 0x484 0x494 0x4A4 0x4B4 0x504 0x514 0x524 0x534; do w $B+$o 0xFFFFFFFF; done
t0=$(now); i0=$(irq)
sleep $T
t1=$(now); i1=$(irq)
echo "CRU buffers: $(awk -v n=$((i1 - i0)) -v a=$t0 -v b=$t1 'BEGIN { printf "%.2f", n / (b - a) }') /s ($((i1 - i0)) in ${T}s)"
echo "ICnSVCNUM=$(r $B+0x1F8) ICnSVC=$(r $B+0x1FC) SVCAOFL=$(r $B+0x9C) NIPDT_C0..3L=$(r $B+0x204)/$(r $B+0x264)/$(r $B+0x26C)/$(r $B+0x274) CRUnCTRL=$(r $B+0x0)"
echo "DLST0..3=$(r $B+0x480)/$(r $B+0x490)/$(r $B+0x4A0)/$(r $B+0x4B0) VCST0..3=$(r $B+0x500)/$(r $B+0x510)/$(r $B+0x520)/$(r $B+0x530) coll=$(nvr 0x20 0x68)/$(nvr 0x20 0x69)/$(nvr 0x20 0x6A)/$(nvr 0x20 0x6B)"
kill -9 $PID 2>/dev/null; wait $PID 2>/dev/null
i2cset -f -y 6 0x31 0xFF 0x00
dmesg | grep -iE "multi-VC|cru0|csi20|nvp6324" | tail -n 5

echo "=== 2) save $F buffers (skip 25) -> /home/root/cam4x.yuyv"
# v4l2-ctl --stream-to only writes height*bytesperline (1 frame): use nvp_cap.py
rm -f /home/root/cam4x.yuyv
python3 /home/root/nvp_cap.py /home/root/cam4x.yuyv 25 $F
sz=$(stat -c %s /home/root/cam4x.yuyv 2>/dev/null || echo 0)
echo "file=$sz bytes = $((sz / 4147200)) camera frames ($((sz / 16588800)) buffers of 4 cameras)"

echo 1 > $SVP; echo 0 > $N/channel; echo 0 > $VCP
echo "Done (svc_count back to 1, channel 0)."
