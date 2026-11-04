#!/usr/bin/env python3
"""4-camera live view: read svc_count=4 buffers (4 x 1920x1080 YUYV stacked),
downscale each camera to 960x540 (every 2nd line, every 2nd YUYV pixel pair)
and write a 2x2 mosaic 1920x1080 YUYV frame per buffer to stdout, for

  python3 nvp_view4.py | gst-launch-1.0 fdsrc ! rawvideoparse width=1920 \
      height=1080 format=yuy2 framerate=25/1 ! videoconvert ! waylandsink

Layout: Cam1 top-left, Cam2 top-right, Cam3 bottom-left, Cam4 bottom-right.
Format and svc_count must already be set (nvp_view4.sh). fps -> stderr.
Usage: python3 nvp_view4.py [rotate180=0|1]
"""
import fcntl, mmap, os, signal, struct, sys, time
import numpy as np

def _stop(signum, frame):
    raise KeyboardInterrupt
signal.signal(signal.SIGTERM, _stop)

ROT = len(sys.argv) > 1 and sys.argv[1] == "1"
W, H, FB = 1920, 1080, 4147200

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
    return v[0], v[2], struct.unpack("I4x", v[9])[0], v[10]

fd = os.open("/dev/video0", os.O_RDWR)
req = bytearray(struct.pack("5I", 4, 1, 1, 0, 0)); fcntl.ioctl(fd, VIDIOC_REQBUFS, req)
maps = []
for i in range(struct.unpack("5I", req)[0]):
    b = buf(i); fcntl.ioctl(fd, VIDIOC_QUERYBUF, b)
    idx, used, off, length = unpack(b)
    maps.append(mmap.mmap(fd, length, mmap.MAP_SHARED, mmap.PROT_READ, offset=off))
    fcntl.ioctl(fd, VIDIOC_QBUF, b)
fcntl.ioctl(fd, VIDIOC_STREAMON, struct.pack("I", 1))

out = sys.stdout.buffer
mosaic = np.empty((H, W // 2, 4), np.uint8)       # 1080 rows x 960 YUYV pairs
t0 = time.time(); n = 0
try:
    while True:
        b = buf(); fcntl.ioctl(fd, VIDIOC_DQBUF, b)
        idx, used, off, length = unpack(b)
        ncam = min(4, used // FB)
        a = np.frombuffer(maps[idx], np.uint8, count=ncam * FB).reshape(ncam, H, W // 2, 4)
        for c in range(4):
            y, x = (c // 2) * (H // 2), (c % 2) * (W // 4)
            if c < ncam:
                sub = a[c, ::2, ::2, :]               # 540 rows x 480 pairs
                if ROT:
                    sub = sub[::-1, ::-1, :][:, :, [2, 1, 0, 3]]   # swap Y0/Y1
                mosaic[y:y + H // 2, x:x + W // 4] = sub
            else:
                mosaic[y:y + H // 2, x:x + W // 4] = (16, 128, 16, 128)
        fcntl.ioctl(fd, VIDIOC_QBUF, b)
        out.write(mosaic.tobytes())
        n += 1
        if n % 25 == 0:
            sys.stderr.write("nvp_view4: %.2f fps (%d cameras/buffer)\n" % (n / (time.time() - t0), ncam))
except (BrokenPipeError, KeyboardInterrupt):
    pass
finally:
    fcntl.ioctl(fd, VIDIOC_STREAMOFF, struct.pack("I", 1))
    for m in maps:
        m.close()
    fcntl.ioctl(fd, VIDIOC_REQBUFS, bytearray(struct.pack("5I", 0, 1, 1, 0, 0)))
    os.close(fd)
