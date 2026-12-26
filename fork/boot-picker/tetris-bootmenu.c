// SPDX-License-Identifier: GPL-2.0-or-later
/*
 * tetris-bootmenu: on-screen kernel boot picker for the CMF Phone 1 (nothing-tetris).
 * Runs from the initramfs, draws a Tokyo Night menu on the display and reads the
 * volume / power keys:
 *
 *     Arch Linux 7.3 (Hyprland)
 *     Arch Linux 6.1 (nothing-de)
 *     Exherbo Linux 7.3
 *     Fastboot Mode
 *
 *   Vol+ / Vol-  move the selection (stops the countdown)
 *   Power        boot the selection
 *   no key       boot the running kernel after the countdown (4 s)
 *
 * Prints exactly one word on stdout: "7.3", "6.1", "exherbo", "fastboot", or the running kernel
 * when there is no display (then nothing is drawn and it returns at once, so boot
 * never waits or hangs). Status messages go to stderr and /dev/kmsg.
 *
 * Display: /dev/fb0 (simpledrm fbdev on 7.3). If there is no fbdev, or fbcon still owns
 * it, DRM dumb buffers on /dev/dri/card0..card3 (the vendor 6.1 kernel draws the
 * initramfs splash that way). The VT is switched to KD_GRAPHICS while the menu is up
 * so kernel messages do not paint over it.
 *
 *   tetris-bootmenu --current 7.3|6.1 [--timeout SEC]
 * Test / preview options (host builds):
 *   --fb FILE --size WxH [--bpp 32|16] [--stride BYTES] [--bgr]   draw into a raw file
 *   --render FILE       draw one frame (current selection, countdown running) and exit
 *   --keys FILE         scripted keys instead of /dev/input: "wait MS", "down CODE",
 *                       "up CODE", "nodes N" (input devices found), "fb 0|1"
 *   --dump-font         print the font metrics
 *
 * Freestanding on aarch64 (raw syscalls, no libc), like initramfs/tools; on the host it
 * builds with libc for the tests.
 */
#include <stdint.h>
#include <stddef.h>

#include "tetris-font.h"

#if defined(__aarch64__) && !defined(BOOTMENU_LIBC)
#define FREESTANDING 1
#endif

#ifdef FREESTANDING
#define SYS_ioctl 29
#define SYS_openat 56
#define SYS_close 57
#define SYS_read 63
#define SYS_write 64
#define SYS_ppoll 73
#define SYS_clock_gettime 113
#define SYS_kill 129
#define SYS_mmap 222
#define SYS_munmap 215
#define AT_FDCWD (-100)
#define O_RDONLY 0
#define O_RDWR 2
#define O_CREAT 0100
#define O_TRUNC 01000
#define O_NONBLOCK 04000
#define PROT_RW 3
#define MAP_SHARED 1
#define CLOCK_MONOTONIC 1

static long sc6(long n, long a, long b, long c, long d, long e, long f)
{
	register long x8 __asm__("x8") = n;
	register long x0 __asm__("x0") = a;
	register long x1 __asm__("x1") = b;
	register long x2 __asm__("x2") = c;
	register long x3 __asm__("x3") = d;
	register long x4 __asm__("x4") = e;
	register long x5 __asm__("x5") = f;

	__asm__ volatile("svc 0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5)
			 : "memory");
	return x0;
}
static long sc3(long n, long a, long b, long c) { return sc6(n, a, b, c, 0, 0, 0); }

void *memcpy(void *d, const void *s, size_t n)
{
	unsigned char *a = d;
	const unsigned char *b = s;
	while (n--)
		*a++ = *b++;
	return d;
}
void *memset(void *d, int c, size_t n)
{
	unsigned char *a = d;
	while (n--)
		*a++ = (unsigned char)c;
	return d;
}
void *memmove(void *d, const void *s, size_t n)
{
	unsigned char *a = d;
	const unsigned char *b = s;
	if (a < b) {
		while (n--)
			*a++ = *b++;
	} else {
		while (n--)
			a[n] = b[n];
	}
	return d;
}

struct ts { long sec, nsec; };
struct pollfd_ { int fd; short events, revents; };

static long x_open(const char *p, int flags) { return sc6(SYS_openat, AT_FDCWD, (long)p, flags, 0644, 0, 0); }
static long x_close(long fd) { return sc3(SYS_close, fd, 0, 0); }
static long x_read(long fd, void *b, size_t n) { return sc3(SYS_read, fd, (long)b, (long)n); }
static long x_write(long fd, const void *b, size_t n) { return sc3(SYS_write, fd, (long)b, (long)n); }
static long x_ioctl(long fd, unsigned long req, void *arg) { return sc3(SYS_ioctl, fd, (long)req, (long)arg); }
static void *x_mmap(size_t n, long fd, long off)
{
	long r = sc6(SYS_mmap, 0, (long)n, PROT_RW, MAP_SHARED, fd, off);
	if (r < 0 && r > -4096)
		return 0;
	return (void *)r;
}
static long now_ms(void)
{
	struct ts t = { 0, 0 };
	sc3(SYS_clock_gettime, CLOCK_MONOTONIC, (long)&t, 0);
	return t.sec * 1000 + t.nsec / 1000000;
}
static void wait_ms(long ms)
{
	struct ts t = { ms / 1000, (ms % 1000) * 1000000 };
	sc6(SYS_ppoll, 0, 0, (long)&t, 0, 0, 0);
}
static int poll_fds(struct pollfd_ *p, int n, long ms)
{
	struct ts t = { ms / 1000, (ms % 1000) * 1000000 };
	return (int)sc6(SYS_ppoll, (long)p, n, (long)&t, 0, 0, 0);
}
static void x_exit(int c) { sc3(93, c, 0, 0); for (;;) ; } __attribute__((unused))
#else
#define BOOTMENU_LIBC 1
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#define O_NONBLOCK_ O_NONBLOCK
struct pollfd_ { int fd; short events, revents; };
static long x_open(const char *p, int flags) { return open(p, flags, 0644); }
static long x_close(long fd) { return close((int)fd); }
static long x_read(long fd, void *b, size_t n) { return read((int)fd, b, n); }
static long x_write(long fd, const void *b, size_t n) { return write((int)fd, b, n); }
static long x_ioctl(long fd, unsigned long req, void *arg) { return ioctl((int)fd, req, arg); }
static void *x_mmap(size_t n, long fd, long off)
{
	void *r = mmap(0, n, PROT_READ | PROT_WRITE, MAP_SHARED, (int)fd, off);
	return r == MAP_FAILED ? 0 : r;
}
static long now_ms(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1000L + t.tv_nsec / 1000000;
}
static void wait_ms(long ms)
{
	struct timespec t = { ms / 1000, (ms % 1000) * 1000000 };
	nanosleep(&t, 0);
}
static int poll_fds(struct pollfd_ *p, int n, long ms)
{
	return poll((struct pollfd *)p, (nfds_t)n, (int)ms);
}

#endif

#ifndef O_NONBLOCK
#define O_NONBLOCK 04000
#endif
#ifndef O_CREAT
#define O_CREAT 0100
#define O_TRUNC 01000
#define O_RDWR 2
#define O_RDONLY 0
#endif

/* ---------------------------------------------------------------- strings */
static size_t slen(const char *s) { size_t n = 0; while (s[n]) n++; return n; }
static int seq(const char *a, const char *b)
{
	while (*a && *a == *b) { a++; b++; }
	return *a == *b;
}
static int snum(const char *s)
{
	int v = 0, neg = 0;
	if (*s == '-') { neg = 1; s++; }
	while (*s >= '0' && *s <= '9')
		v = v * 10 + (*s++ - '0');
	return neg ? -v : v;
}

static void msg(const char *s)
{
	static const char pre[] = "tetris-bootmenu: ";
	long k;
	x_write(2, pre, sizeof(pre) - 1);
	x_write(2, s, slen(s));
	x_write(2, "\n", 1);
	k = x_open("/dev/kmsg", 01);
	if (k >= 0) {
		x_write(k, "<6>", 3);
		x_write(k, pre, sizeof(pre) - 1);
		x_write(k, s, slen(s));
		x_write(k, "\n", 1);
		x_close(k);
	}
}

/* ---------------------------------------------------------------- menu model */
enum { ACT_73, ACT_61, ACT_EXHERBO, ACT_FASTBOOT };
struct entry { const char *title, *sub, *token; int action; };
static const struct entry entries[] = {
	{ "Arch Linux 7.3", "Hyprland", "7.3", ACT_73 },
	{ "Arch Linux 6.1", "nothing-de", "6.1", ACT_61 },
	{ "Exherbo Linux 7.3", "cave / paludis, on 7.3", "exherbo", ACT_EXHERBO },
	{ "Fastboot Mode", "Rescue over USB", "fastboot", ACT_FASTBOOT },
};
#define NENTRIES ((int)(sizeof(entries) / sizeof(entries[0])))

#define KEY_VOLUMEDOWN 114
#define KEY_VOLUMEUP 115
#define KEY_POWER 116

struct menu {
	int sel;
	int current;      /* index of the running kernel */
	int countdown;    /* 1 while the timer runs */
	int left_ms;      /* remaining countdown */
	int done;         /* 1 when a choice was made */
	int timeout_total;
	int moved;        /* any volume key seen */
	const char *reason; /* how the choice was made: timeout, key, limit */
};

static void menu_init(struct menu *m, int current, int timeout_ms)
{
	m->current = current;
	m->sel = current;
	m->countdown = timeout_ms > 0;
	m->left_ms = timeout_ms;
	m->done = timeout_ms <= 0;
	m->moved = 0;
	m->timeout_total = timeout_ms;
	m->reason = timeout_ms > 0 ? "timeout" : "key";
}

/* a key press (value 1). Returns 1 if the screen changed. */
static int menu_key(struct menu *m, int code)
{
	if (m->done)
		return 0;
	if (code == KEY_VOLUMEUP || code == KEY_VOLUMEDOWN) {
		m->countdown = 0;
		m->moved = 1;
		if (code == KEY_VOLUMEDOWN)
			m->sel = (m->sel + 1) % NENTRIES;
		else
			m->sel = (m->sel + NENTRIES - 1) % NENTRIES;
		return 1;
	}
	if (code == KEY_POWER) {
		m->done = 1;
		m->reason = "key";
		return 1;
	}
	return 0;
}

static int menu_tick(struct menu *m, int ms)
{
	if (m->done || !m->countdown)
		return 0;
	m->left_ms -= ms;
	if (m->left_ms <= 0) {
		m->left_ms = 0;
		m->done = 1;
	}
	return 1;
}

/* ---------------------------------------------------------------- drawing */
struct surface {
	unsigned char *mem;
	int w, h, bpp, stride;
	unsigned ro, rl, go, gl, bo, bl;
	int is_file;
	long fd;
	size_t maplen;
};

static uint32_t pack(const struct surface *s, uint32_t rgb)
{
	uint32_t r = (rgb >> 16) & 0xff, g = (rgb >> 8) & 0xff, b = rgb & 0xff;
	uint32_t v = 0;
	v |= (r >> (8 - s->rl)) << s->ro;
	v |= (g >> (8 - s->gl)) << s->go;
	v |= (b >> (8 - s->bl)) << s->bo;
	return v;
}

static void put(struct surface *s, int x, int y, uint32_t rgb)
{
	unsigned char *p;
	uint32_t v;
	if (x < 0 || y < 0 || x >= s->w || y >= s->h)
		return;
	p = s->mem + (size_t)y * s->stride;
	v = pack(s, rgb);
	if (s->bpp == 16) {
		p += x * 2;
		p[0] = (unsigned char)(v & 0xff);
		p[1] = (unsigned char)(v >> 8);
	} else if (s->bpp == 32) {
		p += x * 4;
		p[0] = (unsigned char)(v & 0xff);
		p[1] = (unsigned char)((v >> 8) & 0xff);
		p[2] = (unsigned char)((v >> 16) & 0xff);
		p[3] = (unsigned char)((v >> 24) | 0xff);
	} else if (s->bpp == 24) {
		p += x * 3;
		p[0] = (unsigned char)(v & 0xff);
		p[1] = (unsigned char)((v >> 8) & 0xff);
		p[2] = (unsigned char)((v >> 16) & 0xff);
	}
}

static void fill(struct surface *s, int x, int y, int w, int h, uint32_t c)
{
	for (int j = 0; j < h; j++)
		for (int i = 0; i < w; i++)
			put(s, x + i, y + j, c);
}

/* filled rounded rectangle */
static void rrect(struct surface *s, int x, int y, int w, int h, int r, uint32_t c)
{
	for (int j = 0; j < h; j++) {
		int inset = 0;
		int dy = j < r ? r - j : (j >= h - r ? j - (h - r - 1) : 0);
		if (dy > 0) {
			int k = r;
			while (k > 0 && k * k + dy * dy > r * r + r)
				k--;
			inset = r - k;
		}
		for (int i = inset; i < w - inset; i++)
			put(s, x + i, y + j, c);
	}
}

static void glyph(struct surface *s, int x, int y, char ch, int scale, uint32_t c)
{
	int idx = (unsigned char)ch - FONT_FIRST;
	int stride = (FONT_W + 7) / 8;
	if (idx < 0 || idx >= FONT_COUNT)
		idx = '?' - FONT_FIRST;
	for (int gy = 0; gy < FONT_H; gy++)
		for (int gx = 0; gx < FONT_W; gx++) {
			unsigned char b = font_bits[idx][gy][gx / 8];
			if (b & (0x80 >> (gx % 8)))
				fill(s, x + gx * scale, y + gy * scale, scale, scale, c);
			(void)stride;
		}
}

static int text_w(const char *t, int scale) { return (int)slen(t) * FONT_W * scale; }

static void text(struct surface *s, int x, int y, const char *t, int scale, uint32_t c)
{
	for (; *t; t++, x += FONT_W * scale)
		glyph(s, x, y, *t, scale, c);
}

static void text_center(struct surface *s, int cx, int y, const char *t, int scale, uint32_t c)
{
	text(s, cx - text_w(t, scale) / 2, y, t, scale, c);
}

/* Tokyo Night */
#define C_BG 0x1a1b26
#define C_BG2 0x16161e
#define C_FG 0xc0caf5
#define C_DIM 0x737aa2
#define C_BLUE 0x7aa2f7
#define C_PURPLE 0xbb9af7
#define C_CYAN 0x7dcfff
#define C_SELBG 0x283457
#define C_CARD 0x1f2335
#define C_GREEN 0x9ece6a
#define C_ORANGE 0xff9e64
#define C_BORDER 0x3b4261

static void draw_menu(struct surface *s, const struct menu *m)
{
	/* everything scales with the width, 1080 = 1.0 (font base 18x40) */
	int u = s->w;                  /* use u/1080 as scale */
	int cx = s->w / 2;
	int big = (u * 2 + 540) / 1080; /* title scale: 2 */
	int mid = (u * 2 + 540) / 1080;
	int small = (u * 3 / 2 + 540) / 1080;
	int margin, top, card_h, gap, y;
	if (big < 1) big = 1;
	if (mid < 1) mid = 1;
	if (small < 1) small = 1;

	fill(s, 0, 0, s->w, s->h, C_BG);

	/* header, below the punch-hole camera */
	top = s->h * 11 / 100;
	text_center(s, cx, top, "CMF Phone 1", big, C_FG);
	text_center(s, cx, top + FONT_H * big + s->h / 80, "Boot menu", small, C_PURPLE);
	{
		int ly = top + FONT_H * big + s->h / 80 + FONT_H * small + s->h / 50;
		int lw = s->w * 36 / 100;
		fill(s, cx - lw / 2, ly, lw, s->h / 600 + 2, C_BORDER);
		y = ly + s->h / 22;
	}

	margin = s->w * 6 / 100;
	card_h = FONT_H * mid + FONT_H * small + s->h * 5 / 100;
	gap = s->h * 25 / 1000;
	if (NENTRIES > 3) {
		/* four entries: slightly shorter cards and gaps, same layout otherwise */
		card_h = FONT_H * mid + FONT_H * small + s->h * 3 / 100;
		gap = s->h * 18 / 1000;
	}

	for (int i = 0; i < NENTRIES; i++) {
		int x = margin, w = s->w - 2 * margin;
		int sel = i == m->sel;
		int ty;
		uint32_t accent = entries[i].action == ACT_FASTBOOT ? C_ORANGE : C_BLUE;
		if (sel) {
			rrect(s, x - 6, y - 6, w + 12, card_h + 12, 40, accent);
			rrect(s, x, y, w, card_h, 36, C_SELBG);
		} else {
			rrect(s, x, y, w, card_h, 36, C_CARD);
		}
		/* accent bar on the left */
		rrect(s, x + s->w / 40, y + card_h / 5, s->w / 90 + 4, card_h * 3 / 5, 6,
		      sel ? accent : C_BORDER);
		ty = y + (card_h - (FONT_H * mid + FONT_H * small + s->h / 120)) / 2;
		text(s, x + s->w * 9 / 100, ty, entries[i].title, mid, sel ? 0xffffff : C_FG);
		text(s, x + s->w * 9 / 100, ty + FONT_H * mid + s->h / 120, entries[i].sub, small,
		     sel ? C_CYAN : C_DIM);
		if (i == m->current) {
			const char *tag = "running";
			int tw = text_w(tag, small);
			int px = x + w - tw - s->w * 8 / 100;
			int py = y + card_h / 2 - (FONT_H * small + s->h / 100) / 2;
			rrect(s, px - s->w / 60, py - s->h / 200, tw + s->w / 30,
			      FONT_H * small + s->h / 100, 18, sel ? 0x1a1b26 : C_BG);
			text(s, px, py, tag, small, C_GREEN);
		}
		y += card_h + gap;
	}

	/* countdown / status */
	y += s->h * 2 / 100;
	{
		char line[64];
		if (m->countdown) {
			int secs = (m->left_ms + 999) / 1000;
			const char *a = "Booting ";
			const char *b = entries[m->sel].title;
			int n = 0;
			while (*a) line[n++] = *a++;
			while (*b) line[n++] = *b++;
			line[n++] = ' ';
			line[n++] = 'i'; line[n++] = 'n'; line[n++] = ' ';
			line[n++] = (char)('0' + (secs > 9 ? 9 : secs));
			line[n++] = ' '; line[n++] = 's';
			line[n] = 0;
			text_center(s, cx, y, line, small, C_FG);
			/* progress bar */
			{
				int bw = s->w * 70 / 100, bh = s->h / 160 + 4;
				int by = y + FONT_H * small + s->h / 60;
				int total = 4000;
				int fw;
				(void)total;
				rrect(s, cx - bw / 2, by, bw, bh, bh / 2, C_CARD);
				fw = m->timeout_total > 0 ? (int)((long)bw * m->left_ms / m->timeout_total) : 0;
				if (fw > bh)
					rrect(s, cx - bw / 2, by, fw, bh, bh / 2, C_BLUE);
			}
		} else {
			text_center(s, cx, y, "Countdown stopped", small, C_ORANGE);
			text_center(s, cx, y + FONT_H * small + s->h / 90,
				    "Press Power to boot", small, C_DIM);
		}
	}

	/* key hints at the bottom */
	{
		int by = s->h * 90 / 100;
		text_center(s, cx, by, "Vol+ / Vol- : move", small, C_DIM);
		text_center(s, cx, by + FONT_H * small + s->h / 120, "Power : boot", small, C_DIM);
	}
}

/* ---------------------------------------------------------------- display */
struct fb_bitfield_ { uint32_t offset, length, msb_right; };
struct fb_var_ {
	uint32_t xres, yres, xres_virtual, yres_virtual, xoffset, yoffset;
	uint32_t bits_per_pixel, grayscale;
	struct fb_bitfield_ red, green, blue, transp;
	uint32_t nonstd, activate, height, width, accel_flags;
	uint32_t pixclock, left_margin, right_margin, upper_margin, lower_margin;
	uint32_t hsync_len, vsync_len, sync, vmode, rotate, colorspace;
	uint32_t reserved[4];
};
struct fb_fix_ {
	char id[16];
	unsigned long smem_start;
	uint32_t smem_len, type, type_aux, visual;
	uint16_t xpanstep, ypanstep, ywrapstep;
	uint32_t line_length;
	unsigned long mmio_start;
	uint32_t mmio_len, accel;
	uint16_t capabilities, reserved[2];
};
#define FBIOGET_VSCREENINFO 0x4600
#define FBIOGET_FSCREENINFO 0x4602
#define KDSETMODE 0x4B3A
#define KD_TEXT 0
#define KD_GRAPHICS 1

static long tty_fd = -1;

static void vt_graphics(int on)
{
	if (on) {
		tty_fd = x_open("/dev/tty0", O_RDWR);
		if (tty_fd >= 0)
			x_ioctl(tty_fd, KDSETMODE, (void *)(long)KD_GRAPHICS);
	} else if (tty_fd >= 0) {
		x_ioctl(tty_fd, KDSETMODE, (void *)(long)KD_TEXT);
		x_close(tty_fd);
		tty_fd = -1;
	}
}

static int open_fbdev(struct surface *s, const char *path)
{
	struct fb_var_ v;
	struct fb_fix_ f;
	long fd = x_open(path, O_RDWR);
	if (fd < 0)
		return -1;
	memset(&v, 0, sizeof v);
	memset(&f, 0, sizeof f);
	if (x_ioctl(fd, FBIOGET_VSCREENINFO, &v) || x_ioctl(fd, FBIOGET_FSCREENINFO, &f)) {
		x_close(fd);
		return -1;
	}
	if (v.xres < 200 || v.yres < 200 || (v.bits_per_pixel != 32 && v.bits_per_pixel != 24 &&
					   v.bits_per_pixel != 16)) {
		x_close(fd);
		return -1;
	}
	s->stride = (int)f.line_length;
	if (s->stride < (int)(v.xres * (v.bits_per_pixel / 8)))
		s->stride = (int)(v.xres * (v.bits_per_pixel / 8));
	s->maplen = (size_t)s->stride * v.yres;
	if (f.smem_len && s->maplen > f.smem_len)
		s->maplen = f.smem_len;
	s->mem = x_mmap(s->maplen, fd, 0);
	if (!s->mem) {
		x_close(fd);
		return -1;
	}
	s->fd = fd;
	s->w = (int)v.xres;
	s->h = (int)v.yres;
	s->bpp = (int)v.bits_per_pixel;
	s->ro = v.red.offset; s->rl = v.red.length ? v.red.length : 8;
	s->go = v.green.offset; s->gl = v.green.length ? v.green.length : 8;
	s->bo = v.blue.offset; s->bl = v.blue.length ? v.blue.length : 8;
	if (s->bpp == 16 && !v.red.length) {
		s->ro = 11; s->rl = 5; s->go = 5; s->gl = 6; s->bo = 0; s->bl = 5;
	}
	s->is_file = 0;
	return 0;
}

/* DRM dumb buffer, same sequence as initramfs/tools/tetris-splash.c */
struct drm_mode_modeinfo {
	uint32_t clock;
	uint16_t hdisplay, hsync_start, hsync_end, htotal, hskew;
	uint16_t vdisplay, vsync_start, vsync_end, vtotal, vscan;
	uint32_t vrefresh, flags, type;
	char name[32];
};
struct drm_mode_card_res {
	uint64_t fb_id_ptr, crtc_id_ptr, connector_id_ptr, encoder_id_ptr;
	uint32_t count_fbs, count_crtcs, count_connectors, count_encoders;
	uint32_t min_width, max_width, min_height, max_height;
};
struct drm_mode_get_connector {
	uint64_t encoders_ptr, modes_ptr, props_ptr, prop_values_ptr;
	uint32_t count_modes, count_props, count_encoders;
	uint32_t encoder_id, connector_id, connector_type, connector_type_id;
	uint32_t connection, mm_width, mm_height, subpixel, pad;
};
struct drm_mode_get_encoder {
	uint32_t encoder_id, encoder_type, crtc_id, possible_crtcs, possible_clones;
};
struct drm_mode_crtc {
	uint64_t set_connectors_ptr;
	uint32_t count_connectors, crtc_id, fb_id, x, y, gamma_size, mode_valid;
	struct drm_mode_modeinfo mode;
};
struct drm_mode_create_dumb { uint32_t height, width, bpp, flags, handle, pitch; uint64_t size; };
struct drm_mode_fb_cmd { uint32_t fb_id, width, height, pitch, bpp, depth, handle; };
struct drm_mode_map_dumb { uint32_t handle, pad; uint64_t offset; };
#define DRM_IOWR(nr, type) ((3u << 30) | ((uint32_t)sizeof(type) << 16) | ('d' << 8) | (nr))
#define DRM_IOCTL_SET_MASTER (('d' << 8) | 0x1e)
#define DRM_IOCTL_MODE_GETRESOURCES DRM_IOWR(0xA0, struct drm_mode_card_res)
#define DRM_IOCTL_MODE_SETCRTC      DRM_IOWR(0xA2, struct drm_mode_crtc)
#define DRM_IOCTL_MODE_GETENCODER   DRM_IOWR(0xA6, struct drm_mode_get_encoder)
#define DRM_IOCTL_MODE_GETCONNECTOR DRM_IOWR(0xA7, struct drm_mode_get_connector)
#define DRM_IOCTL_MODE_ADDFB        DRM_IOWR(0xAE, struct drm_mode_fb_cmd)
#define DRM_IOCTL_MODE_CREATE_DUMB  DRM_IOWR(0xB2, struct drm_mode_create_dumb)
#define DRM_IOCTL_MODE_MAP_DUMB     DRM_IOWR(0xB3, struct drm_mode_map_dumb)


static int open_drm_card(struct surface *s, const char *path)
{
	uint32_t crtcs[8], connectors[8], encoders[16], conn_enc[8];
	struct drm_mode_modeinfo modes[8];
	struct drm_mode_card_res res;
	struct drm_mode_get_connector conn;
	struct drm_mode_get_encoder enc;
	struct drm_mode_create_dumb dumb;
	struct drm_mode_fb_cmd fb;
	struct drm_mode_map_dumb map;
	struct drm_mode_crtc crtc;
	uint32_t connector_id = 0;
	long fd = x_open(path, O_RDWR);

	if (fd < 0)
		return -1;
	x_ioctl(fd, DRM_IOCTL_SET_MASTER, 0);
	memset(&res, 0, sizeof res);
	res.crtc_id_ptr = (uint64_t)(uintptr_t)crtcs;
	res.connector_id_ptr = (uint64_t)(uintptr_t)connectors;
	res.encoder_id_ptr = (uint64_t)(uintptr_t)encoders;
	res.count_crtcs = 8;
	res.count_connectors = 8;
	res.count_encoders = 16;
	if (x_ioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &res) || !res.count_connectors || !res.count_crtcs) {
		x_close(fd);
		return -1;
	}
	memset(&conn, 0, sizeof conn);
	for (uint32_t i = 0; i < res.count_connectors && i < 8 && !connector_id; i++) {
		struct drm_mode_get_connector c;
		memset(&c, 0, sizeof c);
		c.connector_id = connectors[i];
		c.modes_ptr = (uint64_t)(uintptr_t)modes;
		c.count_modes = 8;
		c.encoders_ptr = (uint64_t)(uintptr_t)conn_enc;
		c.count_encoders = 8;
		if (!x_ioctl(fd, DRM_IOCTL_MODE_GETCONNECTOR, &c) && c.connection == 1 && c.count_modes) {
			conn = c;
			connector_id = connectors[i];
		}
	}
	if (!connector_id || modes[0].hdisplay < 200 || modes[0].vdisplay < 200) {
		x_close(fd);
		return -1;
	}
	memset(&enc, 0, sizeof enc);
	enc.encoder_id = conn.encoder_id ? conn.encoder_id : conn_enc[0];
	if (x_ioctl(fd, DRM_IOCTL_MODE_GETENCODER, &enc)) {
		x_close(fd);
		return -1;
	}
	if (!enc.crtc_id) {
		for (uint32_t i = 0; i < res.count_crtcs && i < 8; i++)
			if (enc.possible_crtcs & (1u << i)) {
				enc.crtc_id = crtcs[i];
				break;
			}
	}
	if (!enc.crtc_id) {
		x_close(fd);
		return -1;
	}
	memset(&dumb, 0, sizeof dumb);
	dumb.width = modes[0].hdisplay;
	dumb.height = modes[0].vdisplay;
	dumb.bpp = 32;
	if (x_ioctl(fd, DRM_IOCTL_MODE_CREATE_DUMB, &dumb)) {
		x_close(fd);
		return -1;
	}
	memset(&fb, 0, sizeof fb);
	fb.width = dumb.width;
	fb.height = dumb.height;
	fb.pitch = dumb.pitch;
	fb.bpp = 32;
	fb.depth = 24;
	fb.handle = dumb.handle;
	if (x_ioctl(fd, DRM_IOCTL_MODE_ADDFB, &fb)) {
		x_close(fd);
		return -1;
	}
	memset(&map, 0, sizeof map);
	map.handle = dumb.handle;
	if (x_ioctl(fd, DRM_IOCTL_MODE_MAP_DUMB, &map)) {
		x_close(fd);
		return -1;
	}
	s->mem = x_mmap(dumb.size, fd, (long)map.offset);
	if (!s->mem) {
		x_close(fd);
		return -1;
	}
	s->w = (int)dumb.width;
	s->h = (int)dumb.height;
	s->bpp = 32;
	s->stride = (int)dumb.pitch;
	s->maplen = dumb.size;
	s->ro = 16; s->rl = 8; s->go = 8; s->gl = 8; s->bo = 0; s->bl = 8;
	s->is_file = 0;
	s->fd = fd;
	memset(s->mem, 0, s->maplen);

	memset(&crtc, 0, sizeof crtc);
	crtc.crtc_id = enc.crtc_id;
	crtc.fb_id = fb.fb_id;
	crtc.set_connectors_ptr = (uint64_t)(uintptr_t)&connector_id;
	crtc.count_connectors = 1;
	crtc.mode = modes[0];
	crtc.mode_valid = 1;
	if (x_ioctl(fd, DRM_IOCTL_MODE_SETCRTC, &crtc)) {
		x_close(fd);
		return -1;
	}
	/* fd stays open so DRM master and dumb fb persist until exit */
	return 0;
}

static int open_drm(struct surface *s)
{
	static const char *cards[] = { "/dev/dri/card0", "/dev/dri/card1", "/dev/dri/card2", "/dev/dri/card3" };
	for (int i = 0; i < 4; i++)
		if (!open_drm_card(s, cards[i]))
			return 0;
	return -1;
}

/* raw file for previews and tests */
static int open_file(struct surface *s, const char *path, int w, int h, int bpp, int stride, int bgr)
{
	long fd = x_open(path, O_RDWR | O_CREAT);
	if (fd < 0)
		return -1;
	s->w = w;
	s->h = h;
	s->bpp = bpp;
	s->stride = stride ? stride : w * (bpp / 8);
	s->maplen = (size_t)s->stride * h;
	s->mem = x_mmap(s->maplen, fd, 0);
	if (!s->mem) {
		/* not mmappable (or empty): use a heap buffer and write it back later */
#ifdef BOOTMENU_LIBC
		s->mem = calloc(1, s->maplen);
#endif
		if (!s->mem) {
			x_close(fd);
			return -1;
		}
		s->is_file = 2;
	} else {
		s->is_file = 1;
	}
	s->fd = fd;
	if (bgr) {
		s->ro = 0; s->bo = bpp == 16 ? 11 : 16;
	} else {
		s->ro = bpp == 16 ? 11 : 16; s->bo = 0;
	}
	s->go = bpp == 16 ? 5 : 8;
	s->rl = bpp == 16 ? 5 : 8;
	s->gl = bpp == 16 ? 6 : 8;
	s->bl = bpp == 16 ? 5 : 8;
	return 0;
}

static void close_surface(struct surface *s)
{
	if (s->is_file == 2) {
#ifdef BOOTMENU_LIBC
		if (x_write(s->fd, s->mem, s->maplen) < 0)
			msg("writing the preview file failed");
		free(s->mem);
#endif
	}
	if (s->fd >= 0)
		x_close(s->fd);
}

/* ---------------------------------------------------------------- keys */
struct input_event_ {
	long sec, usec;
	uint16_t type, code;
	int32_t value;
};
#define EV_KEY 1
#define MAX_KEYS 8

static long key_fds[MAX_KEYS];
static int n_key_fds;

static int read_file(const char *path, char *buf, size_t n)
{
	long fd = x_open(path, O_RDONLY), len = 0, r;
	if (fd < 0)
		return -1;
	while (len < (long)n - 1 && (r = x_read(fd, buf + len, n - 1 - (size_t)len)) > 0)
		len += r;
	x_close(fd);
	buf[len] = 0;
	return (int)len;
}

static int starts(const char *s, const char *p)
{
	while (*p) {
		if (*s++ != *p++)
			return 0;
	}
	return 1;
}

/* gpio-keys (volume) and mtk-pmic-keys (power), as the 6.1 initramfs looks for them */
static void open_keys(void)
{
	char path[64], name[64];
	n_key_fds = 0;
	for (int i = 0; i < 32 && n_key_fds < MAX_KEYS; i++) {
		char num[4];
		int n = 0, v = i;
		const char *pre = "/sys/class/input/event";
		char *p = path;
		while (*pre)
			*p++ = *pre++;
		if (v >= 10)
			num[n++] = (char)('0' + v / 10);
		num[n++] = (char)('0' + v % 10);
		for (int k = 0; k < n; k++)
			*p++ = num[k];
		*p = 0;
		{
			char *q = p;
			const char *suf = "/device/name";
			while (*suf)
				*q++ = *suf++;
			*q = 0;
		}
		if (read_file(path, name, sizeof name) < 0)
			continue;
		for (char *c = name; *c; c++)
			if (*c == '\n')
				*c = 0;
		if (!seq(name, "gpio-keys") && !seq(name, "mtk-pmic-keys"))
			continue;
		{
			char dev[32] = "/dev/input/event";
			int l = (int)slen(dev);
			for (int k = 0; k < n; k++)
				dev[l++] = num[k];
			dev[l] = 0;
			long fd = x_open(dev, O_RDONLY | O_NONBLOCK);
			if (fd >= 0)
				key_fds[n_key_fds++] = fd;
		}
	}
}

/* ---------------------------------------------------------------- scripted keys (tests) */
struct script_ev { long at; int kind; int code; };
#define MAX_SCRIPT 256
static struct script_ev script[MAX_SCRIPT];
static int n_script, script_pos, scripted, script_nodes = -1, script_fb = -1;

static int load_script(const char *path)
{
	static char buf[8192];
	long t = 0;
	int len = read_file(path, buf, sizeof buf);
	if (len < 0)
		return -1;
	scripted = 1;
	for (char *p = buf; *p;) {
		char *line = p;
		while (*p && *p != '\n')
			p++;
		if (*p)
			*p++ = 0;
		while (*line == ' ')
			line++;
		if (!*line || *line == '#')
			continue;
		if (starts(line, "wait ")) {
			t += snum(line + 5);
		} else if (starts(line, "down ") || starts(line, "up ")) {
			int down = line[0] == 'd';
			if (n_script < MAX_SCRIPT) {
				script[n_script].at = t;
				script[n_script].kind = down ? 1 : 0;
				script[n_script].code = snum(line + (down ? 5 : 3));
				n_script++;
			}
		} else if (starts(line, "nodes ")) {
			script_nodes = snum(line + 6);
		} else if (starts(line, "fb ")) {
			script_fb = snum(line + 3);
		}
	}
	return 0;
}

/* ---------------------------------------------------------------- main */
static int current_index(const char *cur)
{
	if (seq(cur, "6.1"))
		return 1;
	return 0;
}

static int run(int argc, char **argv)
{
	const char *cur = "7.3", *fbfile = 0, *render = 0, *keys = 0;
	int timeout = 4, w = 1080, h = 2400, bpp = 32, stride = 0, bgr = 0;
	struct surface s;
	struct menu m;
	int have_display = 0, used_drm = 0;

	for (int i = 1; i < argc; i++) {
		const char *a = argv[i];
		if (seq(a, "--current") && i + 1 < argc)
			cur = argv[++i];
		else if (seq(a, "--timeout") && i + 1 < argc)
			timeout = snum(argv[++i]);
		else if (seq(a, "--fb") && i + 1 < argc)
			fbfile = argv[++i];
		else if (seq(a, "--render") && i + 1 < argc)
			render = argv[++i];
		else if (seq(a, "--keys") && i + 1 < argc)
			keys = argv[++i];
		else if (seq(a, "--bpp") && i + 1 < argc)
			bpp = snum(argv[++i]);
		else if (seq(a, "--stride") && i + 1 < argc)
			stride = snum(argv[++i]);
		else if (seq(a, "--bgr"))
			bgr = 1;
		else if (seq(a, "--size") && i + 1 < argc) {
			const char *v = argv[++i];
			w = snum(v);
			while (*v && *v != 'x')
				v++;
			if (*v == 'x')
				h = snum(v + 1);
		}
	}
	if (timeout < 0 || timeout > 60)
		timeout = 4;
	menu_init(&m, current_index(cur), timeout * 1000);

	if (render) {
		if (open_file(&s, render, w, h, bpp, stride, bgr))
			return 1;
		draw_menu(&s, &m);
		close_surface(&s);
		return 0;
	}

	if (keys && load_script(keys))
		msg("cannot read the key script");

	memset(&s, 0, sizeof s);
	s.fd = -1;
	if (fbfile) {
		have_display = script_fb == 0 ? 0 : !open_file(&s, fbfile, w, h, bpp, stride, bgr);
	} else if (script_fb == 0) {
		have_display = 0;
	} else {
		vt_graphics(1);
		if (m.current == 1) {
			/* 6.1: the vendor kernel's initramfs splash draws through DRM, so use DRM
			 * first (tetris-bootpick stops the splash before starting the menu) */
			if (!open_drm(&s)) {
				have_display = 1;
				used_drm = 1;
			} else if (!open_fbdev(&s, "/dev/fb0")) {
				have_display = 1;
			}
		} else if (!open_fbdev(&s, "/dev/fb0")) {
			/* 7.3: simpledrm fbdev on the bootloader framebuffer */
			have_display = 1;
		} else if (!open_drm(&s)) {
			have_display = 1;
			used_drm = 1;
		}
	}

	if (!have_display) {
		vt_graphics(0);
		msg("no display available, booting the running kernel");
		msg("reason nodisplay");
		x_write(1, entries[m.current].token, slen(entries[m.current].token));
		x_write(1, "\n", 1);
		return 0;
	}

	if (!scripted)
		open_keys();
	else
		n_key_fds = script_nodes < 0 ? 1 : script_nodes;
	if (n_key_fds == 0)
		msg("no volume/power key input device found; the countdown still boots the running kernel");

	draw_menu(&s, &m);

	if (scripted) {
		long t = 0;
		while (!m.done && t < 10 * 60 * 1000) {
			long step = 100;
			while (script_pos < n_script && script[script_pos].at <= t) {
				if (script[script_pos].kind == 1)
					menu_key(&m, script[script_pos].code);
				script_pos++;
			}
			if (m.done)
				break;
			menu_tick(&m, (int)step);
			t += step;
		}
		if (!m.done)
			m.done = 1;
	} else {
		long last = now_ms();
		long deadline = last + (timeout + 2) * 1000L + 10 * 60 * 1000L; /* hard limit */
		while (!m.done) {
			struct pollfd_ p[MAX_KEYS];
			long now, dt;
			int changed = 0;
			for (int i = 0; i < n_key_fds; i++) {
				p[i].fd = (int)key_fds[i];
				p[i].events = 1; /* POLLIN */
				p[i].revents = 0;
			}
			poll_fds(p, n_key_fds, n_key_fds ? 100 : 100);
			if (!n_key_fds)
				wait_ms(0);
			for (int i = 0; i < n_key_fds; i++) {
				struct input_event_ ev;
				while (x_read(key_fds[i], &ev, sizeof ev) == (long)sizeof ev) {
					if (ev.type == EV_KEY && ev.value == 1)
						changed |= menu_key(&m, ev.code);
				}
			}
			now = now_ms();
			dt = now - last;
			last = now;
			if (dt > 0)
				changed |= menu_tick(&m, (int)dt);
			if (changed)
				draw_menu(&s, &m);
			if (now > deadline) {
				m.sel = m.current;
				m.done = 1;
				m.reason = "limit";
			}
		}
	}

	draw_menu(&s, &m);
	if (fbfile)
		close_surface(&s);
	/* Restore KD_TEXT before exit: leaving tty0 in KD_GRAPHICS stalls chvt 7 in
	 * tetris-phosh.service on 6.1. */
	vt_graphics(0);
	(void)used_drm;
	{
		/* stderr only: lets tetris-bootpick tell a countdown timeout from a Power press */
		char rb[48];
		const char *rp = "reason ";
		int rn = 0;
		while (*rp)
			rb[rn++] = *rp++;
		for (rp = m.reason; *rp && rn < 40; rp++)
			rb[rn++] = *rp;
		rb[rn] = 0;
		msg(rb);
	}
	x_write(1, entries[m.sel].token, slen(entries[m.sel].token));
	x_write(1, "\n", 1);
	return 0;
}

#ifdef FREESTANDING
void __attribute__((noreturn, used)) cstart(long *sp)
{
	x_exit(run((int)sp[0], (char **)(sp + 1)));
	for (;;)
		;
}
__asm__(".global _start\n_start:\n\tmov x0, sp\n\tb cstart\n");
#else
int main(int argc, char **argv)
{
	return run(argc, argv);
}
#endif
