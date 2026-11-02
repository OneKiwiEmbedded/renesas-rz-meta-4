#!/bin/sh
# Dump CRU0 + CSI-2 link + D-PHY register space (0x16000000..0x16000FFF)
# twice while streaming and print registers that change between the two
# snapshots (counters / lane status), plus the full non-zero map.

dump() {
	off=0
	while [ $off -lt 4096 ]; do
		a=$(printf "0x%08x" $((0x16000000 + off)))
		echo "$a $(busybox devmem $a 2>/dev/null)"
		off=$((off + 4))
	done
}

echo 0 > /sys/module/nvp6324/parameters/channel
echo N > /sys/module/nvp6324/parameters/test_pattern
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=UYVY

v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100000 > /dev/null 2>&1 &
PID=$!
sleep 1
echo "dump #1 ..."; dump > /tmp/r_s1.txt
sleep 1
echo "dump #2 ..."; dump > /tmp/r_s2.txt
kill $PID; sleep 1; kill -9 $PID 2>/dev/null

echo "=== registers that CHANGE while streaming (addr  #1  #2):"
paste /tmp/r_s1.txt /tmp/r_s2.txt | awk '$2 != $4 { print $1, $2, $4 }'
echo "=== all non-zero (stream #2):"
awk '$2 != "0x00000000"' /tmp/r_s2.txt
