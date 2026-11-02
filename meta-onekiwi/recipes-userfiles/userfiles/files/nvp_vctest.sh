#!/bin/sh
# NVP6324: in single-channel mode the NVP sends camera n on virtual channel n
# (manual VC0 insertion is ignored). Test: switch the arbiter to channel n,
# show which VC carries frames (VCST0..3), then point the CRU (ICnSVC.SVC0)
# at VC n and save 2 frames to /home/root/nvp_vc_ch<n>.yuyv.
# Usage: sh nvp_vctest.sh

B=0x16000000
P=/sys/module/nvp6324/parameters
r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $(printf "0x%08x" $(($2))); }
nvw() { i2cset -f -y 6 0x31 0xFF $1; i2cset -f -y 6 0x31 $2 $3; }
irq() { grep cru0 /proc/interrupts | head -n 1 | awk '{print $2}'; }
vcst() {
	for o in 0x504 0x514 0x524 0x534; do w $B+$o 0xFFFFFFFF; done
	sleep 0.5
	echo "VCST0..3=$(r $B+0x500)/$(r $B+0x510)/$(r $B+0x520)/$(r $B+0x530)"
}

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.3
echo 0 > $P/channel; echo N > $P/test_pattern
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV

# SVC0 = n, other SVCs get the remaining VCs (no duplicates allowed)
svc_for() { case $1 in 0) echo 0x3210;; 1) echo 0x3201;; 2) echo 0x3012;; 3) echo 0x0213;; esac; }

for ch in 0 1 2 3; do
	OUT=/home/root/nvp_vc_ch$ch.yuyv
	rm -f $OUT
	# skip 75 frames (3 s, time to switch) then save 2
	v4l2-ctl -d /dev/video0 --stream-mmap --stream-skip=75 --stream-count=2 --stream-to=$OUT > /dev/null 2>&1 &
	PID=$!
	sleep 1
	[ $ch = 0 ] && echo "=== CRUnCTRL=$(r $B+0x0) ICnSVCNUM=$(r $B+0x1F8) ICnSVC=$(r $B+0x1FC)"
	nvw 0x20 0x00 0x00; nvw 0x20 0x40 0x01; nvw 0x20 0x40 0x00
	nvw 0x20 0x00 $(printf "0x%02x" $((0x11 << ch)))
	i2cset -f -y 6 0x31 0xFF 0x00
	sleep 0.3
	a=$(vcst)
	i0=$(irq); sleep 1; i1=$(irq)
	w $B+0x1FC $(svc_for $ch)
	sleep 0.3
	i2=$(irq); sleep 1; i3=$(irq)
	i=0; while kill -0 $PID 2>/dev/null && [ $i -lt 60 ]; do usleep 100000; i=$((i + 1)); done
	kill -9 $PID 2>/dev/null; wait $PID 2>/dev/null
	sz=$(stat -c %s $OUT 2>/dev/null || echo 0)
	echo "ch$ch arb=$(printf 0x%02x $((0x11 << ch))) $a  irq/s SVC0=VC0: $((i1 - i0))  SVC0=VC$ch: $((i3 - i2)) (ICnSVC=$(r $B+0x1FC))  file=$sz ($((sz / 4147200))/2 frames)"
	sleep 0.5
done
echo "=== dmesg"; dmesg | grep -iE "nvp6324|csi2" | tail -n 3
