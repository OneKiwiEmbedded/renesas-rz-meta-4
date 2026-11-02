#!/bin/sh
# The CSI-2 LINK is clean in 1-lane (and 2-lane hs=30) mode: VCST0 shows FS,
# FE, ECN and no error. Now find why the CRU still returns no frame.
# Usage: sh nvp_cruclean.sh [lanes] [hs_settle]   (default 1 lane, table hs)

L=${1:-1}
HS=${2:-0}
B=0x16000000
N=/sys/module/nvp6324/parameters
C=/sys/module/rzg2l_csi2/parameters
LOG=/tmp/nvp_cc.log
r() { busybox devmem $(printf "0x%08x" $(($1))); }
w() { busybox devmem $(printf "0x%08x" $(($1))) 32 $2; }
dump() {
	off=0
	while [ $off -lt 768 ]; do
		a=$(printf "0x%08x" $((0x16000000 + off)))
		echo "$a $(busybox devmem $a)"
		off=$((off + 4))
	done
}

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.5
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=UYVY
echo 0 > $N/channel; echo N > $N/test_pattern; echo N > $N/vendor_vc; echo N > $N/cont_clk
echo 0 > $C/lane_map; echo 0 > $C/timctl_low; echo 0 > $C/dphy_swap
echo $L > $C/data_lanes; echo $L > $N/mipi_lanes; echo $HS > $C/hs_settle

grep -E "cru0" /proc/interrupts > /tmp/irq0.txt
dmesg -c > /dev/null
rm -f $LOG
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100 --stream-to=/tmp/nvp_cc.raw > $LOG 2>&1 &
PID=$!
sleep 1
w $B+0x504 0xFFFFFFFF; sleep 0.5
echo "VCST0 = $(r $B+0x500)  (0x03000040 = FS+FE+ECN, clean)"
echo "=== CRU INTS sampled every 0.1 s (INTS1 / INTS2 / ICnMS@0x2D8)"
i=0
while [ $i -lt 10 ]; do
	echo "  $(r $B+0x0C) / $(r $B+0x10) / $(r $B+0x2D8)"
	i=$((i + 1)); usleep 100000
done
dump > /tmp/cc1.txt; sleep 1; dump > /tmp/cc2.txt
grep -E "cru0" /proc/interrupts > /tmp/irq1.txt
kill $PID 2>/dev/null; sleep 0.3; kill -9 $PID 2>/dev/null

echo "=== CRU regs that change (addr #1 #2)"
paste /tmp/cc1.txt /tmp/cc2.txt | awk '$2 != $4 { print $1, $2, $4 }'
echo "=== CRU key regs: CTRL=$(grep 0x16000000 /tmp/cc2.txt | cut -d' ' -f2) IE1=$(grep 0x16000004 /tmp/cc2.txt | cut -d' ' -f2) IE2=$(grep 0x16000008 /tmp/cc2.txt | cut -d' ' -f2) ICnEN=$(grep 0x16000200 /tmp/cc2.txt | cut -d' ' -f2)"
echo "=== cru0 interrupts before / after"
cat /tmp/irq0.txt /tmp/irq1.txt
echo "=== frames: $(tr -cd '<' < $LOG | wc -c)  bytes: $(stat -c %s /tmp/nvp_cc.raw 2>/dev/null || echo 0)"
echo "=== dmesg"; dmesg | tail -n 15

echo 0 > $C/data_lanes; echo 4 > $N/mipi_lanes; echo 0 > $C/hs_settle
