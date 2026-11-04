#!/bin/sh
# NVP6324 step 1 (4 cameras at once): sweep the MIPI link rate with the
# arbiter on all 4 channels (channel=4, ARB 0xFF, camera n -> VC n) and judge
# each rate by:
#   DLST0..3      lane errors (want 0x00000000)
#   VCST0..3      per-VC status (want 0x03000040 = FS+FE; CRC/ECC/MLF bits = errors)
#   RD ch0..3     NVP arbiter frames read out to MIPI in T s (want 25*T each)
#   WR ch0..3     frames written by the decoders (25*T each)
#   coll          NVP arbiter collision counters (want 0)
#   irq           CRU frames of VC <vc> captured in T s (want 25*T)
# Needs a kernel with nvp6324 mipi_pll and rzg2l_csi2 force_mbps/rx_deskew.
# Usage: sh nvp_link4.sh [T seconds=3] [deskew list="0 1"] [cont_clk=N] [vc=0]

T=${1:-3}
DSK=${2:-"0 1"}
CC=${3:-N}
VC=${4:-0}
B=0x16000000
N=/sys/module/nvp6324/parameters
C=/sys/module/rzg2l_csi2/parameters
VCP=$(ls /sys/module/*/parameters/vc_select 2>/dev/null | head -n 1)
FBP=$(ls /sys/module/*/parameters/full_bypass 2>/dev/null | head -n 1)
[ -e $N/mipi_pll ] && [ -e $C/force_mbps ] && [ -e $C/rx_deskew ] || {
	echo "kernel has no nvp6324 mipi_pll / rzg2l_csi2 force_mbps,rx_deskew: build and flash first"; exit 1; }

r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $(printf "0x%08x" $(($2))); }
nvw() { i2cset -f -y 6 0x31 0xFF $1; i2cset -f -y 6 0x31 $2 $3; }
nvr() { i2cset -f -y 6 0x31 0xFF $1; printf "%d" $(i2cget -f -y 6 0x31 $2); }
irq() { grep cru0 /proc/interrupts | head -n 1 | awk '{s=0; for (i = 2; i <= NF && $i ~ /^[0-9]+$/; i++) s += $i; print s}'; }
cnt() {	# arbiter frame counters ch0..3: WR RD (16 bit each)
	i2cset -f -y 6 0x31 0xFF 0x20
	for c in 0 1 2 3; do
		a=$((0x50 + c * 4))
		wr=$(( $(i2cget -f -y 6 0x31 $a) * 256 + $(i2cget -f -y 6 0x31 $((a + 1))) ))
		rd=$(( $(i2cget -f -y 6 0x31 $((a + 2))) * 256 + $(i2cget -f -y 6 0x31 $((a + 3))) ))
		echo -n "$wr $rd "
	done
}
d16() { echo $(( ($2 - $1 + 65536) % 65536 )); }

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.3
echo Y > $N/vendor_vc; echo N > $N/test_pattern; echo 3 > $N/data_out_mode; echo 25 > $N/ahd_fps
echo $CC > $N/cont_clk
[ -e $N/cam_fmt ] && echo ahd25,ahd25,ahd25,ahd25 > $N/cam_fmt
[ -n "$FBP" ] && echo Y > $FBP
echo 4 > $N/channel; echo $VC > $VCP
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV > /dev/null

echo "4 cameras on (ARB 0xFF), CRU captures VC$VC, T=${T}s, cont_clk=$CC. Want per ch: WR=RD=$((25 * T)), coll 0, DLST 0, VCST 0x03000040"
# PLL (0x40<<8|0x41) : Mbps
for e in 0xDC10:829 0x8000:883 0x8800:938 0x9000:994 0x9800:1049 0xA000:1104 0xA800:1159 0xB400:1242; do
	pll=${e%%:*}; mbps=${e##*:}
	for ds in $DSK; do
		echo $pll > $N/mipi_pll; echo $mbps > $C/force_mbps
		[ $ds = 1 ] && echo Y > $C/rx_deskew || echo N > $C/rx_deskew
		v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100000 > /dev/null 2>&1 &
		PID=$!
		sleep 1.5
		nvw 0x20 0x43 0x0F; nvw 0x20 0x43 0x00
		for o in 0x484 0x494 0x4A4 0x4B4 0x504 0x514 0x524 0x534; do w $B+$o 0xFFFFFFFF; done
		i0=$(irq); c0=$(cnt)
		sleep $T
		i1=$(irq); c1=$(cnt)
		dl="$(r $B+0x480)/$(r $B+0x490)/$(r $B+0x4A0)/$(r $B+0x4B0)"
		vc="$(r $B+0x500)/$(r $B+0x510)/$(r $B+0x520)/$(r $B+0x530)"
		co="$(nvr 0x20 0x68)/$(nvr 0x20 0x69)/$(nvr 0x20 0x6A)/$(nvr 0x20 0x6B)"
		kill -9 $PID 2>/dev/null; wait $PID 2>/dev/null
		i2cset -f -y 6 0x31 0xFF 0x00
		set -- $c0 $c1
		wrrd="$(d16 $1 $9)/$(d16 $2 ${10}) $(d16 $3 ${11})/$(d16 $4 ${12}) $(d16 $5 ${13})/$(d16 $6 ${14}) $(d16 $7 ${15})/$(d16 $8 ${16})"
		printf "%5s Mbps pll=%s dsk=%s | irq=%-3s WR/RD ch0..3: %s | coll=%s | DLST=%s | VCST=%s\n" \
			$mbps $pll $ds $((i1 - i0)) "$wrrd" $co "$dl" "$vc"
		sleep 0.5
	done
done
echo 0 > $N/mipi_pll; echo 0 > $C/force_mbps; echo N > $C/rx_deskew
echo 0 > $N/channel; echo 0 > $VCP
echo "Done. mipi_pll/force_mbps/rx_deskew reset to default (829 Mbps), channel 0."
dmesg | grep -iE "csi2|nvp6324" | tail -n 3
