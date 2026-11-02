#!/bin/sh
# CRU internal test pattern generator: the CRU makes its own image (no CSI-2).
#  - frames > 0  -> CRU -> DMA -> DDR -> V4L2 path is fine, problem is CSI-2 only
#  - frames = 0  -> problem is in CRU / DMA / memory (4GB memory map?), NOT in CSI-2
# Also dumps the CRU register block twice to show which registers move.
# Usage: sh nvp_crupattern.sh

LOG=/tmp/nvp_crupat.log
RAW=/tmp/nvp_crupat.raw

CRUP=""
for f in /sys/module/*/parameters/test_pattern; do
	case $f in */nvp6324/*) continue ;; esac
	CRUP=$f
done
[ -n "$CRUP" ] || { echo "CRU test_pattern param not found"; exit 1; }
echo "CRU test_pattern param: $CRUP"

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

echo Y > $CRUP
dmesg -c > /dev/null
rm -f $LOG $RAW
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=10 --stream-to=$RAW > $LOG 2>&1 &
PID=$!
sleep 1
dump > /tmp/cru1.txt
sleep 1
dump > /tmp/cru2.txt
sleep 1
kill $PID 2>/dev/null; sleep 0.3; kill -9 $PID 2>/dev/null
echo N > $CRUP

echo "=== frames: $(tr -cd '<' < $LOG | wc -c)   file bytes: $(stat -c %s $RAW 2>/dev/null || echo 0)  (10 frames = 41472000)"
echo "=== CRU registers that CHANGE while running (addr  #1  #2):"
paste /tmp/cru1.txt /tmp/cru2.txt | awk '$2 != $4 { print $1, $2, $4 }'
echo "=== key regs (#2): CTRL=$(grep 0x16000000 /tmp/cru2.txt | cut -d' ' -f2) INTS1=$(grep 0x1600000c /tmp/cru2.txt | cut -d' ' -f2) INTS2=$(grep 0x16000010 /tmp/cru2.txt | cut -d' ' -f2)"
echo "=== v4l2-ctl:"; tail -c 300 $LOG; echo
echo "=== dmesg:"; dmesg | tail -n 15
[ -s $RAW ] && cp $RAW /home/root/cru_pattern.raw && echo "saved /home/root/cru_pattern.raw"
