// SPDX-License-Identifier: GPL-2.0-only
/*
 * tetris-shim: lets the stock bootloader (MediaTek LK) start a mainline kernel with its own
 * device tree.
 *
 * LK only boots a device tree it can patch: it applies the vendor overlays from dtbo_b and
 * then needs the vendor's nodes (SCP, modem, ...) in it, halting otherwise. So LK gets the
 * stock vendor device tree and this shim as its "kernel". The shim takes from LK's finished
 * tree what only LK knows (memory size, the reserved memory it set up, the command line and
 * the initramfs location, the KASLR seed), writes it into our mainline device tree and
 * starts the mainline kernel embedded behind it (start.S), as the arm64 boot protocol says:
 * MMU off, x0 = device tree.
 */
#include <libfdt.h>
#include <stdint.h>

#define SZ_2M		0x200000UL
#define DTB_SPACE	0x100000

/*
 * The top reset generator's non-reset register 2, which tells LK how the last boot ended:
 *   bits 0-3: the boot mode (3 = fastboot, as the reboot-mode node in mt6878.dtsi)
 *   bits 29-31: the stage that ran (3 = kernel), bit 11: the kernel is up
 * The vendor kernel (aee hangdet) sets stage 3 and bit 11 at boot and clears bit 11 on a
 * clean reboot; with stage 3 (set here, bit 11 clear) LK reports "rst from: kernel".
 */
#define RGU_NONRST_REG2		((volatile uint32_t *)0x1c00a024UL)
#define BOOT_FASTBOOT		3
#define NONRST2_KERNEL_UP	(1U << 11)
#define NONRST2_STAGE		(7U << 29)
#define NONRST2_STAGE_KERNEL	(3U << 29)

/*
 * The watchdog's mode register. LK leaves it in dual mode (0x7d: IRQ_EN, DUAL_EN), which
 * mtk_wdt keeps for a running watchdog (it only pings it, start() is never called). Every
 * reset, even PSCI's on a clean reboot, then comes as an interrupt first (ATF dumps the RGU
 * registers) and the preloader reports an abnormal boot (ram_console wdt_status 0x8401c6
 * instead of 0x2): LK drops the boot mode and the RAM and boots the test again, in a loop
 * (runs 30-33). Without the two bits the reboot into fastboot works (run 34).
 */
#define RGU_WDT_MODE		((volatile uint32_t *)0x1c00a000UL)
#define WDT_MODE_KEY		0x22000000U
#define WDT_MODE_IRQ_EN		(1U << 3)
#define WDT_MODE_DUAL_EN	(1U << 6)

/*
 * Progress marks in the other non-reset register (ATF prints it after a watchdog reset, see
 * boot73/lk-events.sh): 0x7e700000 + step. Not unused: the preloader takes a non-zero value
 * as the saved reset status and then sees an abnormal boot, so the test init clears it.
 */
#define RGU_NONRST_REG	((volatile uint32_t *)0x1c00a020UL)
#ifndef SHIM_HOST_TEST
#define MARK(step)	(*RGU_NONRST_REG = 0x7e700000U | (step))
#else
#define MARK(step)	do { } while (0)
#endif

/*
 * The display overlay engine (OVL0_2L) as LK leaves it: layer 0 scans out the splash
 * framebuffer (simpledrm draws there), layer 1 the buffer behind it, blended on top, with
 * LK's text ("Orange State ..."). No driver here knows that layer, so the text would stay on
 * the screen for good. It is switched off, and its buffer cleared (transparent) as well.
 */
#define OVL0_SRC_CON		((volatile uint32_t *)0x1400202cUL)
#define OVL0_L1_ADDR		((volatile uint32_t *)0x14002f60UL)
#define OVL_L1_EN		(1U << 1)
#define LK_TEXT_FB		0xfeac6000UL	/* 0xfe0d0000 + 1088 * 2400 * 4 */
#define LK_TEXT_FB_SIZE		(1080UL * 2400 * 4)

/* appended to LK's command line, set by the build (later parameters win) */
#ifndef SHIM_BOOTARGS
#define SHIM_BOOTARGS	""
#endif

extern char payload_image[], payload_image_end[], payload_dtb[];
void jump_to_kernel(void *entry, void *dtb) __attribute__((noreturn));

static uintptr_t align_up(uintptr_t v, uintptr_t a)
{
	return (v + a - 1) & ~(a - 1);
}

static void halt(void)
{
	MARK(0xbad);
	for (;;) {
#ifndef SHIM_HOST_TEST	/* built on the PC to test merge() */
		__asm__ volatile("wfi");
#endif
	}
}

/* copy a property from LK's node to ours, if LK has it */
static void copy_prop(const void *lk, int lk_node, void *fdt, int node, const char *name)
{
	int len;
	const void *v = fdt_getprop(lk, lk_node, name, &len);

	if (v)
		fdt_setprop(fdt, node, name, v, len);
}

static int find_memory(const void *fdt)
{
	int node = fdt_path_offset(fdt, "/memory");

	if (node >= 0)
		return node;
	return fdt_node_offset_by_prop_value(fdt, -1, "device_type", "memory", sizeof("memory"));
}

/* does our /reserved-memory already have a region starting at base? */
static int have_region(const void *fdt, int parent, uint64_t base)
{
	int child, len;

	fdt_for_each_subnode(child, fdt, parent) {
		const fdt64_t *reg = fdt_getprop(fdt, child, "reg", &len);
		const char *status = fdt_getprop(fdt, child, "status", NULL);

		if (status && strcmp(status, "okay") && strcmp(status, "ok"))
			continue;
		if (reg && len >= 16 && fdt64_ld(reg) == base)
			return 1;
	}
	return 0;
}

static int contains(const char *s, const char *part)
{
	size_t n = strlen(part);

	for (; s && *s; s++)
		if (!strncmp(s, part, n))
			return 1;
	return 0;
}

static int find_region(const void *fdt, int parent, const char *part)
{
	int child;

	fdt_for_each_subnode(child, fdt, parent)
		if (contains(fdt_get_name(fdt, child, NULL), part))
			return child;
	return -1;
}

/*
 * The GPU firmware's shared memory: LK allocates one block and picks the address. Our tree has
 * two nodes for it, the part shared with the kernel and the log area behind it.
 */
static void place_gpueb(const void *lk, int lk_parent, void *fdt, int parent)
{
	int lk_node = find_region(lk, lk_parent, "GPUEB_SHARED");
	int shared = find_region(fdt, parent, "gpueb@");
	int log = find_region(fdt, parent, "gpueb-log@");
	const fdt64_t *reg, *old;
	uint64_t base, size, used;
	fdt64_t val[2];
	int len;

	if (lk_node < 0 || shared < 0 || log < 0)
		return;
	reg = fdt_getprop(lk, lk_node, "reg", &len);
	if (!reg || len < 16)
		return;
	old = fdt_getprop(fdt, shared, "reg", &len);
	if (!old || len < 16)
		return;
	base = fdt64_ld(reg);
	size = fdt64_ld(reg + 1);
	used = fdt64_ld(old + 1);
	if (size <= used)
		return;
	/* same length as before: nothing in the tree moves, the offsets stay valid */
	fdt64_st(&val[0], base);
	fdt64_st(&val[1], used);
	fdt_setprop_inplace(fdt, shared, "reg", val, sizeof(val));
	fdt64_st(&val[0], base + used);
	fdt64_st(&val[1], size - used);
	fdt_setprop_inplace(fdt, log, "reg", val, sizeof(val));
}

static void merge(const void *lk, void *fdt)
{
	int lk_node, node, child;

	/* memory: LK knows the size */
	lk_node = find_memory(lk);
	node = find_memory(fdt);
	if (lk_node >= 0 && node >= 0)
		copy_prop(lk, lk_node, fdt, node, "reg");

	/* the reserved memory LK set up (TEE, modem, SCP, framebuffer, pstore, ...) */
	lk_node = fdt_path_offset(lk, "/reserved-memory");
	if (lk_node >= 0) {
		node = fdt_path_offset(fdt, "/reserved-memory");
		if (node < 0) {
			node = fdt_add_subnode(fdt, 0, "reserved-memory");
			fdt_setprop_u32(fdt, node, "#address-cells", 2);
			fdt_setprop_u32(fdt, node, "#size-cells", 2);
			fdt_setprop(fdt, node, "ranges", NULL, 0);
		}
		place_gpueb(lk, lk_node, fdt, node);
		fdt_for_each_subnode(child, lk, lk_node) {
			const char *name = fdt_get_name(lk, child, NULL);
			int len, n;
			const fdt64_t *reg = fdt_getprop(lk, child, "reg", &len);

			/* only fixed regions: dynamic ones are allocated by vendor drivers */
			if (!reg || len < 16)
				continue;
			/* our tree describes this one itself (the framebuffer, no-map) */
			if (have_region(fdt, node, fdt64_ld(reg)))
				continue;
			n = fdt_add_subnode(fdt, node, name);
			if (n < 0)
				continue;
			copy_prop(lk, child, fdt, n, "reg");
			copy_prop(lk, child, fdt, n, "no-map");
			copy_prop(lk, child, fdt, n, "reusable");
		}
	}

	/* command line, initramfs, KASLR seed */
	lk_node = fdt_path_offset(lk, "/chosen");
	node = fdt_path_offset(fdt, "/chosen");
	if (node < 0)
		node = fdt_add_subnode(fdt, 0, "chosen");
	if (lk_node >= 0 && node >= 0) {
		copy_prop(lk, lk_node, fdt, node, "bootargs");
		if (SHIM_BOOTARGS[0] && fdt_getprop(fdt, node, "bootargs", NULL)) {
			/* the property ends in a NUL: overwrite it with a space, then append */
			int len;
			char *v = fdt_getprop_w(fdt, node, "bootargs", &len);

			if (len > 0)
				v[len - 1] = ' ';
			fdt_appendprop_string(fdt, node, "bootargs", SHIM_BOOTARGS);
		}
		copy_prop(lk, lk_node, fdt, node, "linux,initrd-start");
		copy_prop(lk, lk_node, fdt, node, "linux,initrd-end");
		copy_prop(lk, lk_node, fdt, node, "kaslr-seed");
		copy_prop(lk, lk_node, fdt, node, "rng-seed");
	}
}

/*
 * The efuse data (thermal calibration, ...) as LK passes it: a word count, then the words, at
 * the efuse offsets. Our tree reads it from efuse_mem (nvmem-rmem).
 */
#define EFUSE_MEM		0xffffe000UL
#define EFUSE_MEM_SIZE		0x1000UL

static void copy_efuses(const void *lk)
{
	const uint32_t *tag;
	uint32_t bytes;
	int len;

	memset((void *)EFUSE_MEM, 0, EFUSE_MEM_SIZE);
	tag = fdt_getprop(lk, fdt_path_offset(lk, "/chosen"), "atag,devinfo", &len);
	if (!tag || len < 4)
		return;
	bytes = tag[0] * 4;		/* the tag is little endian */
	if (bytes > (uint32_t)len - 4)
		bytes = len - 4;
	if (bytes > EFUSE_MEM_SIZE)
		bytes = EFUSE_MEM_SIZE;
	memmove((void *)EFUSE_MEM, tag + 1, bytes);
}

static void hide_lk_text(void)
{
	if (!(*OVL0_SRC_CON & OVL_L1_EN) || *OVL0_L1_ADDR != LK_TEXT_FB)
		return;
	*OVL0_SRC_CON &= ~OVL_L1_EN;
	memset((void *)LK_TEXT_FB, 0, LK_TEXT_FB_SIZE);
}

void shim_main(void *lk_fdt)
{
	uintptr_t image = (uintptr_t)payload_image;
	uintptr_t size = payload_image_end - payload_image;
	uint64_t image_size = *(uint64_t *)(payload_image + 16);	/* arm64 Image header */
	uintptr_t kernel, dtb;

	MARK(1);
	if (fdt_check_header(lk_fdt)) {
		MARK(0xe1);
		halt();
	}
	if (fdt_check_header(payload_dtb)) {
		MARK(0xe2);
		halt();
	}

	/* the kernel wants a 2 MiB aligned base; move it up if LK loaded us elsewhere */
	kernel = align_up(image, SZ_2M);
	dtb = align_up(kernel + image_size + SZ_2M, SZ_2M);

	/* the dtb first: the kernel's .bss later covers where payload_dtb is now */
	MARK(2);
	if (fdt_open_into(payload_dtb, (void *)dtb, DTB_SPACE)) {
		MARK(0xe3);
		halt();
	}
	if (kernel != image)
		memmove((void *)kernel, (void *)image, size);
	MARK(3);
	merge(lk_fdt, (void *)dtb);
	fdt_pack((void *)dtb);
	hide_lk_text();
	copy_efuses(lk_fdt);
	MARK(4);
	*RGU_WDT_MODE = (*RGU_WDT_MODE & ~(WDT_MODE_IRQ_EN | WDT_MODE_DUAL_EN | 0xff000000U)) |
			WDT_MODE_KEY;
	*RGU_NONRST_REG2 = (*RGU_NONRST_REG2 & ~(NONRST2_STAGE | NONRST2_KERNEL_UP | 0xfU)) |
			   NONRST2_STAGE_KERNEL | BOOT_FASTBOOT;

	jump_to_kernel((void *)kernel, (void *)dtb);
}
