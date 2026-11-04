#!/usr/bin/env python3
"""Minimal V4L2 mmap capture that saves whole buffers (bytesused).

v4l2-ctl --stream-to writes only height * bytesperline of the format, so a
multi-VC buffer (svc_count=4: 4 frames back to back) is cut to 1 frame.
This tool writes the full payload. Format must already be set (media-ctl /
v4l2-ctl --set-fmt-video), and rzg2l_cru svc_count before running.

Usage: python3 nvp_cap.py [out=/home/root/cam4x.yuyv] [skip=25] [save=3] [dev=/dev/video0]
Prints buffers/s over the whole run and bytesused of the saved buffers.
"""
import fcntl
import mmap
import os
import struct
import sys
import time

OUT = sys.argv[1] if len(sys.argv) > 1 else "/home/root/cam4x.yuyv"
SKIP = int(sys.argv[2]) if len(sys.argv) > 2 else 25
SAVE = int(sys.argv[3]) if len(sys.argv) > 3 else 3
DEV = sys.argv[4] if len(sys.argv) > 4 else "/dev/video0"

def _IOC(d, nr, size):
    return (d << 30) | (size << 16) | (ord('V') << 8) | nr

BUF_TYPE_CAPTURE = 1
MEMORY_MMAP = 1
REQBUFS_FMT = "5I"                  # count type memory capabilities reserved
BUF_FMT = "5I4x16s16s2I8s3I4x"      # struct v4l2_buffer, 88 bytes on arm64
assert struct.calcsize(BUF_FMT) == 88
VIDIOC_REQBUFS = _IOC(3, 8, struct.calcsize(REQBUFS_FMT))
VIDIOC_QUERYBUF = _IOC(3, 9, 88)
VIDIOC_QBUF = _IOC(3, 15, 88)
VIDIOC_DQBUF = _IOC(3, 17, 88)
VIDIOC_STREAMON = _IOC(1, 18, 4)
VIDIOC_STREAMOFF = _IOC(1, 19, 4)

def buf(index=0):
    return bytearray(struct.pack(BUF_FMT, index, BUF_TYPE_CAPTURE, 0, 0, 0,
                                 b"", b"", 0, MEMORY_MMAP, b"", 0, 0, 0))

def unpack(b):
    v = struct.unpack(BUF_FMT, b)
    return {"index": v[0], "bytesused": v[2], "sequence": v[7],
            "offset": struct.unpack("I4x", v[9])[0], "length": v[10]}

fd = os.open(DEV, os.O_RDWR)
req = bytearray(struct.pack(REQBUFS_FMT, 4, BUF_TYPE_CAPTURE, MEMORY_MMAP, 0, 0))
fcntl.ioctl(fd, VIDIOC_REQBUFS, req)
count = struct.unpack(REQBUFS_FMT, req)[0]
maps = []
for i in range(count):
    b = buf(i)
    fcntl.ioctl(fd, VIDIOC_QUERYBUF, b)
    info = unpack(b)
    maps.append(mmap.mmap(fd, info["length"], mmap.MAP_SHARED,
                          mmap.PROT_READ | mmap.PROT_WRITE, offset=info["offset"]))
    fcntl.ioctl(fd, VIDIOC_QBUF, b)
print("buffers: %d x %d bytes" % (count, maps[0].size()))

fcntl.ioctl(fd, VIDIOC_STREAMON, struct.pack("I", BUF_TYPE_CAPTURE))
t0 = time.time()
saved = 0
seqs = []
with open(OUT, "wb") as f:
    n = 0
    while saved < SAVE:
        b = buf()
        fcntl.ioctl(fd, VIDIOC_DQBUF, b)
        info = unpack(b)
        n += 1
        seqs.append(info["sequence"])
        if n > SKIP:
            f.write(maps[info["index"]][:info["bytesused"]])
            print("saved buffer seq %d: bytesused %d" % (info["sequence"], info["bytesused"]))
            saved += 1
        fcntl.ioctl(fd, VIDIOC_QBUF, b)
dt = time.time() - t0
fcntl.ioctl(fd, VIDIOC_STREAMOFF, struct.pack("I", BUF_TYPE_CAPTURE))
print("%d buffers in %.2f s (incl. file writes), sequence %d..%d" % (n, dt, seqs[0], seqs[-1]))
for m in maps:
    m.close()
req = bytearray(struct.pack(REQBUFS_FMT, 0, BUF_TYPE_CAPTURE, MEMORY_MMAP, 0, 0))
fcntl.ioctl(fd, VIDIOC_REQBUFS, req)
os.close(fd)
print("file %s: %d bytes" % (OUT, os.path.getsize(OUT)))
