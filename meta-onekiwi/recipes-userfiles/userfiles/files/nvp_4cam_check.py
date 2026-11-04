#!/usr/bin/env python3
"""Check 4-camera buffers (svc_count=4) for broken lines, no file written.

Streams /dev/video0 (format + svc_count already set, e.g. by nvp_4cam.sh
setup) and every STEP buffers inspects all 4 frames: a row with more than
200 zero bytes is an unwritten / cut line (shows as a green line).
Prints per camera which rows were bad and how often, plus buffers/s.

Usage: python3 nvp_4cam_check.py [seconds=30] [step=25] [frame_bytes=4147200] [width_bytes=3840]
"""
import fcntl, mmap, os, struct, sys, time

SECS = float(sys.argv[1]) if len(sys.argv) > 1 else 30
STEP = int(sys.argv[2]) if len(sys.argv) > 2 else 25
FB = int(sys.argv[3]) if len(sys.argv) > 3 else 4147200
WB = int(sys.argv[4]) if len(sys.argv) > 4 else 3840
H = FB // WB

def _IOC(d, nr, size):
    return (d << 30) | (size << 16) | (ord('V') << 8) | nr
BUF_FMT = "5I4x16s16s2I8s3I4x"
VIDIOC_REQBUFS = _IOC(3, 8, 20); VIDIOC_QUERYBUF = _IOC(3, 9, 88)
VIDIOC_QBUF = _IOC(3, 15, 88); VIDIOC_DQBUF = _IOC(3, 17, 88)
VIDIOC_STREAMON = _IOC(1, 18, 4); VIDIOC_STREAMOFF = _IOC(1, 19, 4)
def buf(i=0):
    return bytearray(struct.pack(BUF_FMT, i, 1, 0, 0, 0, b"", b"", 0, 1, b"", 0, 0, 0))
def unpack(b):
    v = struct.unpack(BUF_FMT, b)
    return v[0], v[2], v[7], struct.unpack("I4x", v[9])[0], v[10]

fd = os.open("/dev/video0", os.O_RDWR)
req = bytearray(struct.pack("5I", 4, 1, 1, 0, 0)); fcntl.ioctl(fd, VIDIOC_REQBUFS, req)
maps = []
for i in range(struct.unpack("5I", req)[0]):
    b = buf(i); fcntl.ioctl(fd, VIDIOC_QUERYBUF, b)
    idx, used, seq, off, length = unpack(b)
    maps.append(mmap.mmap(fd, length, mmap.MAP_SHARED, mmap.PROT_READ, offset=off))
    fcntl.ioctl(fd, VIDIOC_QBUF, b)
ncam = 0
fcntl.ioctl(fd, VIDIOC_STREAMON, struct.pack("I", 1))
t0 = time.time(); n = 0; checked = 0
bad = [dict() for _ in range(4)]          # cam -> {row: count}
bufs_bad = [0, 0, 0, 0]
while time.time() - t0 < SECS:
    b = buf(); fcntl.ioctl(fd, VIDIOC_DQBUF, b)
    idx, used, seq, off, length = unpack(b)
    n += 1
    if n % STEP == 0:
        m = maps[idx]
        ncam = min(4, used // FB)
        checked += 1
        for c in range(ncam):
            base = c * FB
            hit = False
            for r in range(H):
                row = m[base + r * WB: base + (r + 1) * WB]
                if row.count(0) > 200:
                    bad[c][r] = bad[c].get(r, 0) + 1
                    hit = True
            bufs_bad[c] += hit
    fcntl.ioctl(fd, VIDIOC_QBUF, b)
dt = time.time() - t0
fcntl.ioctl(fd, VIDIOC_STREAMOFF, struct.pack("I", 1))
for mm in maps:
    mm.close()
fcntl.ioctl(fd, VIDIOC_REQBUFS, bytearray(struct.pack("5I", 0, 1, 1, 0, 0)))
os.close(fd)
print("%d buffers in %.1f s = %.2f /s, %d cameras per buffer, %d buffers checked" % (n, dt, n / dt, ncam, checked))
for c in range(ncam):
    rows = sorted(bad[c].items())
    print("Cam%d: %d/%d checked buffers with bad lines; rows(count): %s" %
          (c + 1, bufs_bad[c], checked, ", ".join("%d(%d)" % rc for rc in rows[:12]) + (" ..." if len(rows) > 12 else "")))
