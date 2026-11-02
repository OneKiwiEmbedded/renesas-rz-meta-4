#!/bin/sh
# NVP6324 arbiter test: why does channel 1..3 break the link?
# Starts streaming Cam1 (known good), then switches the NVP arbiter
# (Bank20 0x00) live and for each setting prints:
#   irq/2s  : CRU frame interrupts in 2 s (50 = 25 fps)
#   DLST/VCST0 : CSI-2 lane and VC0 status
#   WR/RD   : arbiter write/read frame counters for ch0..3 (delta in 2 s)
#             WR = decoder writes the channel memory, RD = MIPI reads it
# Usage: sh nvp_arbtest.sh

B=0x16000000
P=/sys/module/nvp6324/parameters
r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $(printf "0x%08x" $(($2))); }
nvw() { i2cset -f -y 6 0x31 0xFF $1; i2cset -f -y 6 0x31 $2 $3; }
nvr() { i2cset -f -y 6 0x31 0xFF $1; printf "%d" $(i2cget -f -y 6 0x31 $2); }
irq() { grep cru0 /proc/interrupts | head -n 1 | awk '{print $2}'; }
cnt() {	# frame counters ch0..3: WR RD
	i2cset -f -y 6 0x31 0xFF 0x20
	for c in 0 1 2 3; do
		a=$((0x50 + c * 4))
		wr=$(( $(i2cget -f -y 6 0x31 $a) * 256 + $(i2cget -f -y 6 0x31 $((a + 1))) ))
		rd=$(( $(i2cget -f -y 6 0x31 $((a + 2))) * 256 + $(i2cget -f -y 6 0x31 $((a + 3))) ))
		echo -n "$wr $rd "
	done
}

measure() {	# $1 label
	w $B+0x504 0xFFFFFFFF
	for o in 0x484 0x494 0x4A4 0x4B4; do w $B+$o 0xFFFFFFFF; done
	i0=$(irq); c0=$(cnt); sleep 2; i1=$(irq); c1=$(cnt)
	set -- "$1" $c0 $c1
	printf "%-26s irq/2s=%-3s DLST=%s/%s/%s/%s VCST0=%s WR/RD ch0..3: %s/%s %s/%s %s/%s %s/%s coli=%s/%s/%s/%s\n" \
		"$1" $((i1 - i0)) $(r $B+0x480) $(r $B+0x490) $(r $B+0x4A0) $(r $B+0x4B0) $(r $B+0x500) \
		$((${10} - $2)) $((${11} - $3)) $((${12} - $4)) $((${13} - $5)) \
		$((${14} - $6)) $((${15} - $7)) $((${16} - $8)) $((${17} - $9)) \
		$(nvr 0x20 0x68) $(nvr 0x20 0x69) $(nvr 0x20 0x6A) $(nvr 0x20 0x6B)
}

# $1 label $2 arbiter value $3 VC mode (0 auto / 1 manual VC0)
arb() {
	nvw 0x21 0x2E $3
	nvw 0x20 0x00 0x00
	nvw 0x20 0x40 0x01; nvw 0x20 0x40 0x00
	nvw 0x20 0x43 0x0F; nvw 0x20 0x43 0x00
	nvw 0x20 0x00 $2
	i2cset -f -y 6 0x31 0xFF 0x00
	sleep 0.5
	measure "$1"
}

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.3
echo 0 > $P/channel; echo N > $P/test_pattern
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100000 > /dev/null 2>&1 &
PID=$!
sleep 1.5

echo "=== VLOSS (bit n = Cam n+1 no video): $(i2cset -f -y 6 0x31 0xFF 0x00; i2cget -f -y 6 0x31 0xA0)"
echo "=== arbiter 0x3A NO_OPT=$(nvr 0x20 0x3A) 0x40=$(nvr 0x20 0x40) 0x0D=$(nvr 0x20 0x0D) 0x10/11=$(nvr 0x20 0x10)/$(nvr 0x20 0x11) 0x20/21=$(nvr 0x20 0x20)/$(nvr 0x20 0x21)"
measure "start ch0 (driver 0x11)"
arb "ch0 0x11 VC0"   0x11 1
arb "ch1 0x22 VC0"   0x22 1
arb "ch2 0x44 VC0"   0x44 1
arb "ch3 0x88 VC0"   0x88 1
arb "ch2 ARB2+MEM0 0x41" 0x41 1
arb "ch2 ARB0+MEM2 0x14" 0x14 1
arb "ch0+ch2 0x55 VC0" 0x55 1
arb "ch2 0x44 autoVC" 0x44 0
arb "ch0+ch2 0x55 autoVC" 0x55 0
arb "all 0xFF autoVC" 0xFF 0
arb "back ch0 0x11 VC0" 0x11 1

kill -9 $PID 2>/dev/null
sleep 0.5
echo "=== dmesg"; dmesg | grep -iE "nvp6324|csi2" | tail -n 4
