#!/bin/sh
# Where does the 4-camera live view lose its fps? Measures each stage alone:
#  A) python capture + 2x2 mosaic only (output to /dev/null)
#  B) raw buffer read speed from the CRU mmap (uncached?) in python
#  C) display path only: videotestsrc 1920x1080 YUY2 -> videoconvert -> waylandsink
#  D) display path with RGB16 (no colour conversion needed for the 16 bpp USB display)
# Usage: sh nvp_view4_diag.sh
# run a gst pipeline for 8 s, print the last fps line
gst8() { gst-launch-1.0 -v "$@" > /tmp/gst8.log 2>&1 & G=$!; sleep 8; kill -TERM $G; sleep 1; kill -9 $G 2>/dev/null; grep -E "rendered" /tmp/gst8.log | tail -n 1; grep -E "ERROR" /tmp/gst8.log | head -n 2; }
N=/sys/module/nvp6324/parameters
SVP=$(ls /sys/module/*/parameters/svc_count 2>/dev/null | head -n 1)
VCP=$(ls /sys/module/*/parameters/vc_select 2>/dev/null | head -n 1)
export XDG_RUNTIME_DIR=/run/user/0
[ -n "$WAYLAND_DISPLAY" ] || export WAYLAND_DISPLAY=wayland-0
killall -9 v4l2-ctl gst-launch-1.0 python3 2>/dev/null; sleep 0.3
echo Y > $N/vendor_vc; echo 3 > $N/data_out_mode; echo 4 > $N/channel; echo 0 > $VCP; echo 4 > $SVP
media-ctl -r
media-ctl -l "'nvp6324 6-0031':0 -> 'rzg2l_csi2 16000400.csi20':0 [1]"
media-ctl -l "'rzg2l_csi2 16000400.csi20':1 -> 'CRU output':0 [1]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':0 [fmt:UYVY8_2X8/1920x1080 field:none]"
media-ctl -V "'rzg2l_csi2 16000400.csi20':1 [fmt:UYVY8_2X8/1920x1080 field:none]"
v4l2-ctl -d /dev/video0 --set-fmt-video=width=1920,height=1080,pixelformat=YUYV > /dev/null

echo "=== A) capture + mosaic only, 8 s"
python3 /home/root/nvp_view4.py > /dev/null &
P=$!; sleep 8; kill -TERM $P; sleep 1; kill -9 $P 2>/dev/null

echo "=== B) read speed of one CRU buffer (16 MB) via mmap"
python3 - <<'PY'
import fcntl, mmap, os, struct, time
import numpy as np
def _IOC(d, nr, size): return (d << 30) | (size << 16) | (ord('V') << 8) | nr
F = "5I4x16s16s2I8s3I4x"
fd = os.open("/dev/video0", os.O_RDWR)
req = bytearray(struct.pack("5I", 2, 1, 1, 0, 0)); fcntl.ioctl(fd, _IOC(3, 8, 20), req)
b = bytearray(struct.pack(F, 0, 1, 0, 0, 0, b"", b"", 0, 1, b"", 0, 0, 0)); fcntl.ioctl(fd, _IOC(3, 9, 88), b)
v = struct.unpack(F, b); off = struct.unpack("I4x", v[9])[0]; ln = v[10]
m = mmap.mmap(fd, ln, mmap.MAP_SHARED, mmap.PROT_READ, offset=off)
a = np.frombuffer(m, np.uint8)
t = time.time(); s = a[: ln // 4].copy(); dt = time.time() - t
print("copy 4 MB from CRU buffer: %.1f ms = %.0f MB/s" % (dt * 1000, ln / 4 / dt / 1e6))
r = np.empty(ln // 4, np.uint8); t = time.time(); r2 = r.copy(); dt2 = time.time() - t
print("copy 4 MB normal RAM:      %.1f ms = %.0f MB/s" % (dt2 * 1000, ln / 4 / dt2 / 1e6))
m.close(); fcntl.ioctl(fd, _IOC(3, 8, 20), bytearray(struct.pack("5I", 0, 1, 1, 0, 0))); os.close(fd)
PY

echo "=== C) display only: 1920x1080 YUY2 -> videoconvert -> waylandsink, 8 s"
gst8 videotestsrc pattern=ball ! video/x-raw,format=YUY2,width=1920,height=1080,framerate=25/1 ! \
	videoconvert ! fpsdisplaysink video-sink=waylandsink sync=false text-overlay=false
echo "=== D) display only: 1920x1080 BGRx (no conversion) -> waylandsink, 8 s"
gst8 videotestsrc pattern=ball ! video/x-raw,format=BGRx,width=1920,height=1080,framerate=25/1 ! \
	fpsdisplaysink video-sink=waylandsink sync=false text-overlay=false
echo "=== E) display only: 960x540 BGRx -> waylandsink, 8 s"
gst8 videotestsrc pattern=ball ! video/x-raw,format=BGRx,width=960,height=540,framerate=25/1 ! \
	fpsdisplaysink video-sink=waylandsink sync=false text-overlay=false
echo 1 > $SVP; echo 0 > $N/channel; echo 0 > $VCP
