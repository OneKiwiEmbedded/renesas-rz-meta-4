#!/bin/sh
# HS bursts reach the V2H but the link never syncs. Sweep the NVP6324 TX
# clock/data phase (Bank21 0x45: BYTE_CLK_INV / DATA_CLK_INV / DATA_CLK_SEL,
# 0x44: SRC_CLK_INV) and the HS-prepare/zero timing, re-running the vendor
# MIPI clock reset sequence (0x44/0x49) after each change.
# Usage: sh nvp_txsweep.sh   (stops at the first setting that gives frames)

LOG=/tmp/nvp_tx.log
frames() { tr -cd '<' < $LOG | wc -c; }
b21() { i2cset -f -y 6 0x31 0xFF 0x21; }
w() { i2cset -f -y 6 0x31 $1 $2; }
clkreset() { w 0x44 0x00; w 0x49 0xF3; w 0x49 0xF0; w 0x44 $1; }
check() {
	before=$(frames); sleep 0.6; got=$(( $(frames) - before ))
	i1=$(busybox devmem 0x1600000C); i2=$(busybox devmem 0x16000010)
	if [ $got -gt 0 ] || [ "$i1" != "0x00000000" ] || [ "$i2" != "0x00000000" ]; then
		echo "HIT  $1 frames +$got INTS1=$i1 INTS2=$i2"
		[ $got -gt 0 ] && return 0
	fi
	return 1
}
finish() {
	echo "=== total frames: $(frames)"
	kill $PID; sleep 1; kill -9 $PID 2>/dev/null
	i2cset -f -y 6 0x31 0xFF 0x00
	exit 0
}

echo 0 > /sys/module/nvp6324/parameters/channel
echo N > /sys/module/nvp6324/parameters/test_pattern
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=UYVY

rm -f $LOG
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100000 > $LOG 2>&1 &
PID=$!
sleep 1

b21
echo "default B21: 0x44=$(i2cget -f -y 6 0x31 0x44) 0x45=$(i2cget -f -y 6 0x31 0x45) 0x08=$(i2cget -f -y 6 0x31 0x08)"
w 0x08 0x40		# non-continuous clock

echo "=== 1. sweep 0x45 (0x00..0xFF), 0x44=0x02"
v=0
while [ $v -lt 256 ]; do
	hx=$(printf "0x%02X" $v)
	b21; w 0x45 $hx; clkreset 0x02
	check "0x45=$hx 0x44=0x02" && finish
	v=$((v + 1))
done
echo "    done"

echo "=== 2. 0x44 (SRC_CLK_INV) variants with 0x45 default 0x02"
for v44 in 0x00 0x80 0x82 0x42 0x22; do
	b21; w 0x45 0x02; clkreset $v44
	check "0x44=$v44 0x45=0x02" && finish
done
echo "    done"

echo "=== 3. HS timing: longer HS-prepare / HS-zero (0x11 / 0x10)"
b21; w 0x45 0x02; clkreset 0x02
for prep in 0x06 0x08 0x0A 0x0C 0x0F; do
	for zero in 0x13 0x18 0x20 0x28 0x30; do
		b21; w 0x11 $prep; w 0x10 $zero
		check "HS_PREPARE=$prep HS_ZERO=$zero" && finish
	done
done
b21; w 0x11 0x08; w 0x10 0x13
echo "    done"

finish
