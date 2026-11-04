#!/bin/sh
# How does the CRU move between memory banks with 4 unsynchronised VCs?
# Streams 4 cameras (svc_count=4, fast consumer v4l2-ctl), then samples
# AMnMADRSL (current DMA write address, 0x8C) through /dev/mem as fast as
# python can and maps every sample to (bank, camera/SVC, line):
#   bank = which AMnMBxADDR the address falls in, svc = offset / 4147200,
#   line = (offset % 4147200) / 3840.
# Prints the sequence of changes, so we can see whether the 4 cameras write
# interleaved into the same bank and when the bank advances. READ-ONLY.
# Usage: sh nvp_4cam_banks.sh
N=/sys/module/nvp6324/parameters
SVP=$(ls /sys/module/*/parameters/svc_count 2>/dev/null | head -n 1)
VCP=$(ls /sys/module/*/parameters/vc_select 2>/dev/null | head -n 1)
[ -n "$SVP" ] || { echo "kernel has no svc_count"; exit 1; }
killall -9 v4l2-ctl gst-launch-1.0 python3 2>/dev/null; sleep 0.3
echo Y > $N/vendor_vc; echo 3 > $N/data_out_mode; echo 4 > $N/channel; echo 0 > $VCP; echo 4 > $SVP
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV > /dev/null
v4l2-ctl -d /dev/video0 --stream-mmap --stream-count=100000 > /dev/null 2>&1 &
PID=$!
sleep 2
python3 - <<'PY'
import mmap, os, struct, time
FB, WB = 4147200, 3840
fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
m = mmap.mmap(fd, 0x1000, mmap.MAP_SHARED, mmap.PROT_READ, offset=0x16000000)
rd = lambda o: struct.unpack_from("<I", m, o)[0]
nb = bin(rd(0x48 - 0x48 + 0x8)).count("1") if False else 0
valid = rd(0x88) if False else None
banks = []
for i in range(8):
    lo, hi = rd(0x40 + i * 8), rd(0x44 + i * 8)
    banks.append((hi << 32) | lo)
print("MB1..8 =", " ".join("%x" % b for b in banks))
def where(a):
    for i, b in enumerate(banks):
        if b and b <= a < b + 4 * FB:
            off = a - b
            return (i + 1, off // FB, (off % FB) // WB)
    return (0, -1, -1)
seq = []; last = None; t0 = time.time(); n = 0
while time.time() - t0 < 0.25:
    lo = rd(0x8C); hi = rd(0x90); n += 1
    w = where((hi << 32) | lo)
    key = (w[0], w[1])
    if key != last:
        seq.append((round((time.time() - t0) * 1000, 2), w)); last = key
print("%d samples in 250 ms (%.1f us/sample)" % (n, 250000.0 / n))
print("changes (ms, (bank, svc, line)):")
for s in seq[:120]:
    print("  %7.2f ms  bank %d  cam %d  line %d" % (s[0], s[1][0], s[1][1] + 1, s[1][2]))
print("total changes:", len(seq))
PY
kill -9 $PID 2>/dev/null; wait $PID 2>/dev/null
echo 1 > $SVP; echo 0 > $N/channel; echo 0 > $VCP
