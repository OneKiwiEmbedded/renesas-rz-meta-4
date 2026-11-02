#!/bin/sh
# Every setting below is applied at stream START (driver params), so CRU,
# CSI-2 and NVP registers are all programmed in the right order.
# Needs the meta-renesas-claude kernel with the socmanhinh rzg2l-dma.c.
# Usage: sh nvp_matrix.sh

LOG=/tmp/nvp_matrix.log
P=/sys/module/nvp6324/parameters

killall -9 v4l2-ctl gst-launch-1.0 2>/dev/null; sleep 0.5
[ -f $P/vendor_vc ] || { echo "kernel has no vendor_vc param (old kernel?)"; exit 1; }

media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=UYVY

run() {	# $1=channel $2=vendor_vc(Y/N) $3=cont_clk(Y/N) $4=test_pattern(Y/N)
	echo $1 > $P/channel; echo $2 > $P/vendor_vc; echo $3 > $P/cont_clk; echo $4 > $P/test_pattern
	rm -f $LOG
	v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=25 --stream-to=/tmp/nvp_matrix.raw > $LOG 2>&1 &
	pid=$!
	sleep 2.5
	i1=$(busybox devmem 0x1600000C); i2=$(busybox devmem 0x16000010)
	kill $pid 2>/dev/null; sleep 0.3; kill -9 $pid 2>/dev/null
	got=$(tr -cd '<' < $LOG | wc -c)
	sz=$(stat -c %s /tmp/nvp_matrix.raw 2>/dev/null || echo 0)
	printf "ch=%s vendor_vc=%s cont_clk=%s pattern=%s : frames=%-3s bytes=%-9s INTS1=%s INTS2=%s\n" \
		$1 $2 $3 $4 $got $sz $i1 $i2
	[ $got -gt 0 ] && cp /tmp/nvp_matrix.raw /home/root/nvp_ok_ch$1_vc$2_cc$3_p$4.raw
}

run 0 N N Y
run 0 N N N
run 0 Y N N
run 4 Y N N     # exactly the socmanhinh setup (4 ch, auto VC/WC, non-continuous)
run 0 N Y N
run 4 Y Y N

echo 0 > $P/channel; echo N > $P/vendor_vc; echo N > $P/cont_clk; echo N > $P/test_pattern
echo "=== dmesg"
dmesg | grep -iE "csi2|cru|nvp6324" | tail -n 12
ls -l /home/root/nvp_ok_*.raw 2>/dev/null
