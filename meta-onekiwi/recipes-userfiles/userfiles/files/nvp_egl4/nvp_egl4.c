/*
 * nvp_egl4 - zero-copy 2x2 live view of the 4 NVP6324 cameras on RZ/V2H.
 *
 * CRU multi-VC (rzg2l_cru svc_count=4, nvp6324 channel=4): every V4L2 buffer
 * holds 4 frames 1920x1080 YUYV back to back (camera n at n * 4147200, pitch
 * 3840). Each buffer is exported as dmabuf (VIDIOC_EXPBUF) and every camera
 * region becomes its own EGLImage (DRM_FORMAT_YUYV, offset n * 4147200), bound
 * to a GL_TEXTURE_EXTERNAL_OES texture. The Mali GPU samples the camera memory
 * directly (YUV->RGB in the sampler); the CPU never touches the pixels.
 *
 * Format, media links and svc_count must be set first (nvp_egl4.sh does it).
 *
 * Usage: nvp_egl4 [width=960] [height=540] [rotate180=0|1] [fullscreen=0|1]
 * Prints fps to stderr every 50 frames. Ctrl+C to stop.
 *
 * Build (SDK /opt/poky/3.1.31): see build.sh
 */
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>
#include <linux/videodev2.h>

#include <wayland-client.h>
#include <wayland-egl.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>

#define CAM_W		1920
#define CAM_H		1080
#define CAM_PITCH	(CAM_W * 2)
#define CAM_BYTES	(CAM_PITCH * CAM_H)	/* 4147200 */
#define NCAM		4
/*
 * The CRU cycles 4 memory banks (one per V4L2 slot) and this program keeps
 * up to 2 buffers (shown + being drawn). With only 4 buffers a bank falls back
 * to the scratch buffer and 1 frame in 4 is lost (measured 18.75 = 25 * 3/4
 * fps at any window size), so ask for 4 + 2.
 */
#define NBUF		6

#ifndef DRM_FORMAT_YUYV
#define DRM_FORMAT_YUYV	(('Y') | ('U' << 8) | ('Y' << 16) | ((unsigned)'V' << 24))
#endif

static volatile sig_atomic_t quit;
static void on_sig(int s) { (void)s; quit = 1; }

static double now(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec + t.tv_nsec / 1e9;
}

/* ---------------------------------------------------------------- wayland */
static struct wl_compositor *compositor;
static struct wl_shell *shell;

static void reg_global(void *data, struct wl_registry *reg, uint32_t name,
		       const char *iface, uint32_t ver)
{
	(void)data; (void)ver;
	if (!strcmp(iface, wl_compositor_interface.name))
		compositor = wl_registry_bind(reg, name, &wl_compositor_interface, 1);
	else if (!strcmp(iface, wl_shell_interface.name))
		shell = wl_registry_bind(reg, name, &wl_shell_interface, 1);
}
static void reg_remove(void *d, struct wl_registry *r, uint32_t n) { (void)d; (void)r; (void)n; }
static const struct wl_registry_listener reg_listener = { reg_global, reg_remove };

static void ss_ping(void *d, struct wl_shell_surface *s, uint32_t serial)
{ (void)d; wl_shell_surface_pong(s, serial); }
static void ss_configure(void *d, struct wl_shell_surface *s, uint32_t e, int32_t w, int32_t h)
{ (void)d; (void)s; (void)e; (void)w; (void)h; }
static void ss_popup_done(void *d, struct wl_shell_surface *s) { (void)d; (void)s; }
static const struct wl_shell_surface_listener ss_listener = { ss_ping, ss_configure, ss_popup_done };

/* ---------------------------------------------------------------- GL */
static const char *vs_src =
	"attribute vec2 pos;\n"
	"attribute vec2 uv;\n"
	"varying vec2 v_uv;\n"
	"void main() { v_uv = uv; gl_Position = vec4(pos, 0.0, 1.0); }\n";
static const char *fs_src =
	"#extension GL_OES_EGL_image_external : require\n"
	"precision mediump float;\n"
	"varying vec2 v_uv;\n"
	"uniform samplerExternalOES tex;\n"
	"void main() { gl_FragColor = texture2D(tex, v_uv); }\n";

static GLuint compile(GLenum type, const char *src)
{
	GLuint s = glCreateShader(type);
	GLint ok = 0;
	char log[512];

	glShaderSource(s, 1, &src, NULL);
	glCompileShader(s);
	glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
	if (!ok) {
		glGetShaderInfoLog(s, sizeof(log), NULL, log);
		fprintf(stderr, "shader: %s\n", log);
		exit(1);
	}
	return s;
}

int main(int argc, char **argv)
{
	int win_w = argc > 1 ? atoi(argv[1]) : 960;
	int win_h = argc > 2 ? atoi(argv[2]) : 540;
	int rot = argc > 3 ? atoi(argv[3]) : 0;
	int full = argc > 4 ? atoi(argv[4]) : 0;
	int vfd, dfd[NBUF], i, c, nbuf, frames = 0, prev = -1;
	EGLImageKHR img[NBUF][NCAM];
	GLuint tex[NBUF][NCAM];
	double t0, tl;

	signal(SIGINT, on_sig);
	signal(SIGTERM, on_sig);

	/* --- V4L2: 4 MMAP buffers, exported as dmabuf --- */
	vfd = open("/dev/video0", O_RDWR | O_NONBLOCK);
	if (vfd < 0) { perror("/dev/video0"); return 1; }
	struct v4l2_requestbuffers req = { .count = NBUF,
		.type = V4L2_BUF_TYPE_VIDEO_CAPTURE, .memory = V4L2_MEMORY_MMAP };
	if (ioctl(vfd, VIDIOC_REQBUFS, &req) < 0) { perror("REQBUFS"); return 1; }
	nbuf = req.count < NBUF ? req.count : NBUF;
	for (i = 0; i < nbuf; i++) {
		struct v4l2_buffer b = { .index = i, .type = V4L2_BUF_TYPE_VIDEO_CAPTURE,
					 .memory = V4L2_MEMORY_MMAP };
		struct v4l2_exportbuffer e = { .type = V4L2_BUF_TYPE_VIDEO_CAPTURE,
					       .index = i, .flags = O_RDONLY | O_CLOEXEC };

		if (ioctl(vfd, VIDIOC_QUERYBUF, &b) < 0) { perror("QUERYBUF"); return 1; }
		if (b.length < NCAM * CAM_BYTES) {
			fprintf(stderr, "buffer %u bytes < 4 cameras (%u): set rzg2l_cru svc_count=4 before\n",
				b.length, NCAM * CAM_BYTES);
			return 1;
		}
		if (ioctl(vfd, VIDIOC_EXPBUF, &e) < 0) { perror("EXPBUF"); return 1; }
		dfd[i] = e.fd;
	}
	fprintf(stderr, "nvp_egl4: %d buffers exported as dmabuf\n", nbuf);

	/* --- Wayland window --- */
	struct wl_display *dpy = wl_display_connect(NULL);
	if (!dpy) { fprintf(stderr, "no wayland display (XDG_RUNTIME_DIR/WAYLAND_DISPLAY?)\n"); return 1; }
	struct wl_registry *reg = wl_display_get_registry(dpy);
	wl_registry_add_listener(reg, &reg_listener, NULL);
	wl_display_roundtrip(dpy);
	if (!compositor || !shell) { fprintf(stderr, "compositor/wl_shell missing\n"); return 1; }
	struct wl_surface *surf = wl_compositor_create_surface(compositor);
	struct wl_shell_surface *ss = wl_shell_get_shell_surface(shell, surf);
	wl_shell_surface_add_listener(ss, &ss_listener, NULL);
	if (full)
		wl_shell_surface_set_fullscreen(ss, WL_SHELL_SURFACE_FULLSCREEN_METHOD_DEFAULT, 0, NULL);
	else
		wl_shell_surface_set_toplevel(ss);
	wl_shell_surface_set_title(ss, "nvp_egl4");
	struct wl_egl_window *ew = wl_egl_window_create(surf, win_w, win_h);

	/* --- EGL / GLES2 --- */
	EGLDisplay ed = eglGetDisplay((EGLNativeDisplayType)dpy);
	EGLint maj, min, n;
	eglInitialize(ed, &maj, &min);
	eglBindAPI(EGL_OPENGL_ES_API);
	EGLint cattr[] = { EGL_SURFACE_TYPE, EGL_WINDOW_BIT, EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8,
			   EGL_BLUE_SIZE, 8, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT, EGL_NONE };
	EGLConfig cfg;
	if (!eglChooseConfig(ed, cattr, &cfg, 1, &n) || n < 1) { fprintf(stderr, "eglChooseConfig\n"); return 1; }
	EGLint ctxattr[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
	EGLContext ctx = eglCreateContext(ed, cfg, EGL_NO_CONTEXT, ctxattr);
	EGLSurface es = eglCreateWindowSurface(ed, cfg, (EGLNativeWindowType)ew, NULL);
	eglMakeCurrent(ed, es, es, ctx);
	eglSwapInterval(ed, 0);

	PFNEGLCREATEIMAGEKHRPROC create_image =
		(PFNEGLCREATEIMAGEKHRPROC)eglGetProcAddress("eglCreateImageKHR");
	PFNGLEGLIMAGETARGETTEXTURE2DOESPROC image_target =
		(PFNGLEGLIMAGETARGETTEXTURE2DOESPROC)eglGetProcAddress("glEGLImageTargetTexture2DOES");
	if (!create_image || !image_target) { fprintf(stderr, "EGL image extensions missing\n"); return 1; }

	/* one EGLImage + external texture per (buffer, camera) */
	for (i = 0; i < nbuf; i++) {
		for (c = 0; c < NCAM; c++) {
			EGLint a[] = {
				EGL_WIDTH, CAM_W, EGL_HEIGHT, CAM_H,
				EGL_LINUX_DRM_FOURCC_EXT, DRM_FORMAT_YUYV,
				EGL_DMA_BUF_PLANE0_FD_EXT, dfd[i],
				EGL_DMA_BUF_PLANE0_OFFSET_EXT, c * CAM_BYTES,
				EGL_DMA_BUF_PLANE0_PITCH_EXT, CAM_PITCH,
				EGL_YUV_COLOR_SPACE_HINT_EXT, EGL_ITU_REC601_EXT,
				EGL_SAMPLE_RANGE_HINT_EXT, EGL_YUV_NARROW_RANGE_EXT,
				EGL_NONE };

			img[i][c] = create_image(ed, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, NULL, a);
			if (img[i][c] == EGL_NO_IMAGE_KHR) {
				fprintf(stderr, "eglCreateImageKHR buf %d cam %d failed: 0x%x\n", i, c, eglGetError());
				return 1;
			}
			glGenTextures(1, &tex[i][c]);
			glBindTexture(GL_TEXTURE_EXTERNAL_OES, tex[i][c]);
			glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
			glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
			glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
			glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
			image_target(GL_TEXTURE_EXTERNAL_OES, (GLeglImageOES)img[i][c]);
		}
	}
	fprintf(stderr, "nvp_egl4: %d EGLImages (YUYV dmabuf) imported, window %dx%d%s\n",
		nbuf * NCAM, win_w, win_h, full ? " fullscreen" : "");

	GLuint prog = glCreateProgram();
	glAttachShader(prog, compile(GL_VERTEX_SHADER, vs_src));
	glAttachShader(prog, compile(GL_FRAGMENT_SHADER, fs_src));
	glBindAttribLocation(prog, 0, "pos");
	glBindAttribLocation(prog, 1, "uv");
	glLinkProgram(prog);
	glUseProgram(prog);
	glUniform1i(glGetUniformLocation(prog, "tex"), 0);
	glActiveTexture(GL_TEXTURE0);

	/* quad c: Cam1 top-left, Cam2 top-right, Cam3 bottom-left, Cam4 bottom-right */
	float quad[NCAM][4][4];
	for (c = 0; c < NCAM; c++) {
		float x0 = (c % 2) ? 0.0f : -1.0f, y1 = (c / 2) ? 0.0f : 1.0f;
		float u0 = rot ? 1.0f : 0.0f, u1 = 1.0f - u0, v0 = rot ? 1.0f : 0.0f, v1 = 1.0f - v0;
		float q[4][4] = {
			{ x0,        y1 - 1.0f, u0, v1 },
			{ x0 + 1.0f, y1 - 1.0f, u1, v1 },
			{ x0,        y1,        u0, v0 },
			{ x0 + 1.0f, y1,        u1, v0 } };
		memcpy(quad[c], q, sizeof(q));
	}
	glEnableVertexAttribArray(0);
	glEnableVertexAttribArray(1);

	/* --- stream --- */
	for (i = 0; i < nbuf; i++) {
		struct v4l2_buffer b = { .index = i, .type = V4L2_BUF_TYPE_VIDEO_CAPTURE,
					 .memory = V4L2_MEMORY_MMAP };
		ioctl(vfd, VIDIOC_QBUF, &b);
	}
	enum v4l2_buf_type type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
	if (ioctl(vfd, VIDIOC_STREAMON, &type) < 0) { perror("STREAMON"); return 1; }
	glViewport(0, 0, win_w, win_h);
	t0 = tl = now();

	while (!quit) {
		struct pollfd p = { .fd = vfd, .events = POLLIN };
		struct v4l2_buffer b = { .type = V4L2_BUF_TYPE_VIDEO_CAPTURE, .memory = V4L2_MEMORY_MMAP };

		if (poll(&p, 1, 2000) <= 0) {
			fprintf(stderr, "nvp_egl4: no frame for 2 s\n");
			continue;
		}
		if (ioctl(vfd, VIDIOC_DQBUF, &b) < 0) {
			if (errno == EAGAIN)
				continue;
			perror("DQBUF");
			break;
		}
		if (frames == 0)
			fprintf(stderr, "nvp_egl4: first buffer, bytesused %u (%u cameras)\n",
				b.bytesused, b.bytesused / CAM_BYTES);

		glClear(GL_COLOR_BUFFER_BIT);
		for (c = 0; c < NCAM; c++) {
			glBindTexture(GL_TEXTURE_EXTERNAL_OES, tex[b.index][c]);
			glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 16, &quad[c][0][0]);
			glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 16, &quad[c][0][2]);
			glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
		}
		eglSwapBuffers(ed, es);
		wl_display_dispatch_pending(dpy);

		/* give back the buffer shown last time (GPU is done with it now) */
		if (prev >= 0) {
			struct v4l2_buffer q = { .index = prev, .type = V4L2_BUF_TYPE_VIDEO_CAPTURE,
						 .memory = V4L2_MEMORY_MMAP };
			ioctl(vfd, VIDIOC_QBUF, &q);
		}
		prev = b.index;

		if (++frames % 50 == 0) {
			double t = now();
			fprintf(stderr, "nvp_egl4: %.2f fps (last 50), %.2f avg, seq %u\n",
				50.0 / (t - tl), frames / (t - t0), b.sequence);
			tl = t;
		}
	}

	ioctl(vfd, VIDIOC_STREAMOFF, &type);
	fprintf(stderr, "nvp_egl4: %d frames, %.2f fps\n", frames, frames / (now() - t0));
	for (i = 0; i < nbuf; i++)
		close(dfd[i]);
	close(vfd);
	return 0;
}
