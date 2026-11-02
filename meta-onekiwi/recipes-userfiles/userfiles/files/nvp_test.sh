#!/bin/sh
# NVP6324 capture test for the meta-renesas-claude kernel
# (4 lanes ~829 Mbps, IVT fix, motion off, YUYV output, CRU VC select).
# Usage: sh nvp_test.sh [channel 0..3] [frames] [full_bypass Y/N]
#   N = CRU image processing path (needed for channel 1..3 if bypass only takes VC0)

CH=${1:-0}
FRAMES=${2:-5}	# SD card write ~6 MB/s: keep small, fps check = nvp_chcheck.sh
OUT=/home/root/nvp_ch${CH}.yuyv
B=0x16000000
P=/sys/module/nvp6324/parameters
r() { busybox devmem $(printf "0x%08x" $(($1))); }

echo "=== kernel: $(uname -v)"
[ -d $P ] || { echo "nvp6324 driver not loaded"; exit 1; }
killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null
echo "$CH" > $P/channel
# NVP6324 sends camera n on VC n: CRU must capture VC n
VCP=$(ls /sys/module/*/parameters/vc_select 2>/dev/null | head -n 1)
if [ -n "$VCP" ]; then echo "$CH" > $VCP; else echo "WARNING: kernel has no vc_select (old build): only channel 0 works"; fi
FBP=$(ls /sys/module/*/parameters/full_bypass 2>/dev/null | head -n 1)
if [ -n "$FBP" ]; then echo ${3:-Y} > $FBP; else echo "WARNING: kernel has no full_bypass param"; fi
echo N > $P/test_pattern
# Auto VC: camera n = VC n for FS/FE and lines (manual VC0 mode breaks ch1..3)
echo Y > $P/vendor_vc
# Byte order: full bypass stores raw bytes (NVP mode 3 = YUYV); image processing reorders (mode 0)
[ "${3:-Y}" = N ] && echo 0 > $P/data_out_mode || echo 3 > $P/data_out_mode
echo "channel=$(cat $P/channel) vc_select=$([ -n "$VCP" ] && cat $VCP) full_bypass=$([ -n "$FBP" ] && cat $FBP) data_out_mode=$(cat $P/data_out_mode) vendor_vc=$(cat $P/vendor_vc)"

media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV

rm -f "$OUT"
dmesg -c > /dev/null
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=$FRAMES --stream-to="$OUT" &
PID=$!
sleep 1
busybox devmem $B+0x504 32 0xFFFFFFFF
sleep 0.5
echo "=== link: DLST=$(r $B+0x480)/$(r $B+0x490)/$(r $B+0x4A0)/$(r $B+0x4B0) VCST0=$(r $B+0x500) (0x03000040 = FS+FE+ECN, clean)"
echo "=== VCST1..3=$(r $B+0x510)/$(r $B+0x520)/$(r $B+0x530) ICnSVC=$(r $B+0x1FC) CRUnCTRL=$(r $B+0x0) IPMC_C0=$(r $B+0x200) DMR=$(r $B+0x304)"
echo "=== S_TIMCTL=$(r $B+0x81C) MCT2=$(r $B+0x418) IVT1=$(r $B+0xBC) MB1=$(r $B+0x40)"

i=0
while kill -0 $PID 2>/dev/null && [ $i -lt 100 ]; do usleep 100000; i=$((i + 1)); done
kill -9 $PID 2>/dev/null

echo "=== result (expect $((FRAMES * 4147200)) bytes)"
ls -l "$OUT" 2>/dev/null || echo "no file"
grep cru0 /proc/interrupts
echo "=== dmesg"; dmesg | grep -iE "nvp6324|csi2|cru" | tail -n 10
echo
echo "PC: ffmpeg -f rawvideo -pix_fmt yuyv422 -s 1920x1080 -i $(basename $OUT) -frames:v 1 ch${CH}.png"
echo "Live: gst-launch-1.0 v4l2src device=/dev/video0 ! video/x-raw,format=YUY2,width=1920,height=1080 ! videoconvert ! waylandsink"
