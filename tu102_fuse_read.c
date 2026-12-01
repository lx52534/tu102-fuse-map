// SPDX-License-Identifier: GPL-2.0
/*
 * tu102_fuse_read.ko - read-only dump of the NVIDIA TU102 (Turing) fuse array.
 * Works on every TU102 board: RTX 2080 Ti, Titan RTX, Quadro RTX 6000/8000,
 * CMP 50HX, Tesla/GRID TU102, engineering samples.
 *
 * WHAT IT DOES
 *   1. Finds the GPU at bdf=DDDD:BB:DD.F (must be NVIDIA).
 *   2. Maps the first 0x101000 bytes of BAR0 (fuse block, PTOP, and the one
 *      framebuffer register that reports the VRAM size).
 *   3. Reads ONLY the chip ID register (BOOT0) and stops right there unless
 *      the chip is a TU102. Then reads status registers and sweeps 0x021000-0x021FFC / 0x022400-0x0225FC
 *      (plain 32-bit reads; only non-zero, non-0xbadfxxxx values are printed).
 *   4. Reads the 256 fuse rows with the fuse controller's READ command, twice:
 *      pass 1 ascending, pass 2 descending (exposes any read lag).
 *   5. Reads the VRAM size/ECC register (0x100ce0, a plain read).
 *   6. Prints everything to the kernel log, restores FUSEADDR and unmaps.
 *      All work happens at load time; the scripts unload it right afterwards.
 *
 * THE ONLY GPU REGISTER WRITES IN THIS FILE (search iowrite32 - there are 2):
 *   set_addr(): FUSEADDR (0x021004) = row number 0..255, or its saved value
 *   cmd_read(): FUSECTRL (0x021000) = 0x00000001 (READ), a compile-time constant
 *
 * THE ONLY OTHER WRITE (search pci_write_config_word - there are 2):
 *   Only if NO driver is bound to the GPU, its PCI ID is a TU102 (10de:1e00-
 *   1e7f) and you pass enable_mem=1: the
 *   "memory space enable" bit of the PCI command register is set for the
 *   duration of the read and the original value is restored afterwards.
 *
 * A fuse burn needs FUSECTRL command 2 (WRITE) *and* data in FUSEWDATA.
 * This module never writes FUSEWDATA, cannot issue any command other than 1,
 * and never issues even that unless FUSEWDATA is 0 and the controller is idle.
 * On cards whose fuse write-lock differs from production cards, it reads the
 * status registers only, unless you explicitly pass allow_unlocked=1.
 */
#include <linux/module.h>
#include <linux/pci.h>
#include <linux/io.h>
#include <linux/delay.h>

static char *bdf = "";
module_param(bdf, charp, 0444);
MODULE_PARM_DESC(bdf, "PCI address of the GPU, e.g. 0000:01:00.0");
static char *tag = "0";
module_param(tag, charp, 0444);
MODULE_PARM_DESC(tag, "run tag printed on every line");
static int allow_unlocked;
module_param(allow_unlocked, int, 0444);
MODULE_PARM_DESC(allow_unlocked, "1 = also read rows if the fuse write-lock differs from production cards");
static int enable_mem;
module_param(enable_mem, int, 0444);
MODULE_PARM_DESC(enable_mem, "1 = if no driver is bound, temporarily enable PCI memory decoding");

#define MAP_LEN          0x101000
#define MEM_RANGE        0x100ce0    /* VRAM size + ECC mode, read only */
#define BOOT0            0x000000
#define FUSECTRL         0x021000
#define FUSEADDR         0x021004
#define FUSERDATA        0x021008
#define FUSEWDATA        0x02100C
#define FUSEWDATA_PLM    0x0210F4
#define WDATA_WR_SECURE  0x02148C

#define CMD_READ         0x00000001u /* the only value ever written to FUSECTRL */
#define CMD(v)           ((v) & 0x3)
#define STATE(v)         (((v) >> 16) & 0x1f)
#define STATE_IDLE       4
#define NROWS            256
#define POLL_MAX         100         /* x ~1 ms */

static void __iomem *bar;
static u32 rows1[NROWS], rows2[NROWS];

#define P(fmt, ...) pr_info("tu102fuse[%s]: " fmt "\n", tag, ##__VA_ARGS__)

static inline u32 rd(u32 off) { return ioread32(bar + off); }

/* ---- the two GPU register writes ---------------------------------------- */
static void set_addr(u32 row) { iowrite32(row, bar + FUSEADDR); }
static void cmd_read(void)    { iowrite32(CMD_READ, bar + FUSECTRL); }
/* -------------------------------------------------------------------------- */

static const u32 status_regs[] = {
	0x021c00, 0x021c14, 0x021c1c,                               /* L2 mask, FBIO, GPC */
	0x021c38, 0x021c3c, 0x021c40, 0x021c44, 0x021c48, 0x021c4c, /* TPC per GPC */
	0x021d38,                                                   /* FBP */
	0x021d70, 0x021d74, 0x021d78, 0x021d7c, 0x021d80, 0x021d84, /* ROP_L2 per FBP */
	0x021228, 0x0213f0,
	0x0210f4, 0x0210f8, 0x0210fc, 0x02148c,                     /* write locks */
	0x022438, 0x022450, 0x022458,                               /* PTOP counts */
};

static int wait_idle(void)
{
	int i;

	for (i = 0; i < POLL_MAX; i++) {
		if (STATE(rd(FUSECTRL)) == STATE_IDLE)
			return i;
		usleep_range(1000, 1200);
	}
	return -ETIMEDOUT;
}

/* One row: check idle, set address, verify it, READ, wait idle, fetch data. */
static int read_row(u32 row, u32 *out)
{
	if (STATE(rd(FUSECTRL)) != STATE_IDLE)
		return -EBUSY;
	if (rd(FUSEWDATA) != 0)
		return -EPERM;
	set_addr(row);
	if (rd(FUSEADDR) != row)
		return -ERANGE;
	cmd_read();
	udelay(5);
	if (wait_idle() < 0)
		return -ETIMEDOUT;
	*out = rd(FUSERDATA);
	if (rd(FUSEWDATA) != 0)
		return -EPERM;
	return 0;
}

static void dump_regs(void)
{
	u32 off, v;
	unsigned int i, n = 0;

	for (i = 0; i < ARRAY_SIZE(status_regs); i++)
		P("status %06x %08x", status_regs[i], rd(status_regs[i]));
	for (off = 0x021000; off < 0x022600; off += 4) {
		if (off == 0x022000)
			off = 0x022400;
		v = rd(off);
		if (v == 0 || (v >> 16) == 0xbadf)
			continue;
		P("reg %06x %08x", off, v);
		n++;
	}
	P("regs printed=%u", n);
}

static int do_dump(void)
{
	u32 boot0, ctrl, addr0, rdata0, wdata, wplm, wsec;
	int row, err = 0, ndiff = 0;
	bool prod_lock;

	/* First and only read until we know this is a TU102: the chip ID. */
	boot0  = rd(BOOT0);
	if (boot0 == 0xffffffff) {
		P("info boot0=%08x", boot0);
		P("abort gpu-not-responding (powered down or not accessible; nothing else read)");
		return -EIO;
	}
	if ((boot0 & 0x1ff00000) != 0x16200000) {
		P("info boot0=%08x", boot0);
		P("abort not-TU102 (only the chip ID was read)");
		return -ENODEV;
	}
	ctrl   = rd(FUSECTRL);
	addr0  = rd(FUSEADDR);
	rdata0 = rd(FUSERDATA);
	wdata  = rd(FUSEWDATA);
	wplm   = rd(FUSEWDATA_PLM);
	wsec   = rd(WDATA_WR_SECURE);
	P("info boot0=%08x ctrl=%08x addr=%08x rdata=%08x wdata=%08x wplm=%08x wsec=%08x",
	  boot0, ctrl, addr0, rdata0, wdata, wplm, wsec);

	dump_regs();                           /* reads only */

	/* Pre-flight for the row reads: anything unexpected -> no write at all. */
	if (STATE(ctrl) != STATE_IDLE || CMD(ctrl) != 0) { P("abort ctrl-not-idle"); return -EBUSY; }
	if (wdata != 0) { P("abort fusewdata-not-zero"); return -EPERM; }
	prod_lock = (wplm == 0xffffff8f && wsec == 1);
	P("lock %s", prod_lock ? "production" : "DIFFERENT");
	if (!prod_lock && !allow_unlocked) {
		P("mem range=%08x", rd(MEM_RANGE));
		P("abort lock-differs (status registers recorded, no writes made)");
		return -EPERM;
	}

	for (row = 0; row < NROWS && !err; row++)
		err = read_row(row, &rows1[row]);
	for (row = NROWS - 1; row >= 0 && !err; row--)
		err = read_row(row, &rows2[row]);

	set_addr(addr0);                       /* restore */
	wait_idle();

	if (err) {
		P("abort row-read-error err=%d (FUSEADDR restored)", err);
		return err;
	}
	for (row = 0; row < NROWS; row++) {
		P("row %3d %08x %08x", row, rows1[row], rows2[row]);
		if (rows1[row] != rows2[row])
			ndiff++;
	}
	P("end ctrl=%08x addr=%08x wdata=%08x rows=%d pass_diff=%d",
	  rd(FUSECTRL), rd(FUSEADDR), rd(FUSEWDATA), NROWS, ndiff);
	P("mem range=%08x", rd(MEM_RANGE));
	return 0;
}

static int __init tu102fuse_init(void)
{
	unsigned int dom, bus, dev, fn;
	struct pci_dev *pdev;
	u16 cmd;
	bool mem_enabled_by_us = false;
	int ret = -ENODEV;

	if (sscanf(bdf, "%x:%x:%x.%x", &dom, &bus, &dev, &fn) != 4) {
		P("abort bad-bdf (use bdf=DDDD:BB:DD.F)");
		return -EINVAL;
	}
	pdev = pci_get_domain_bus_and_slot(dom, bus, PCI_DEVFN(dev, fn));
	if (!pdev) {
		P("abort no-device");
		return -ENODEV;
	}
	P("start bdf=%s device=%04x:%04x subsys=%04x:%04x driver=%s", bdf,
	  pdev->vendor, pdev->device, pdev->subsystem_vendor, pdev->subsystem_device,
	  pdev->dev.driver ? pdev->dev.driver->name : "none");
	if (pdev->vendor != PCI_VENDOR_ID_NVIDIA) {
		P("abort not-nvidia");
		goto out_put;
	}
	if (pci_resource_len(pdev, 0) < MAP_LEN) {
		P("abort bar0-too-small");
		goto out_put;
	}
	pci_read_config_word(pdev, PCI_COMMAND, &cmd);
	if (!(cmd & PCI_COMMAND_MEMORY)) {
		if (pdev->dev.driver || !enable_mem) {
			P("abort bar0-not-enabled");
			goto out_put;
		}
		/* Never touch a card that is not a TU102 by its PCI ID
		 * (TU102 = 10de:1e00-1e7f; TU104 starts at 1e81). */
		if ((pdev->device & 0xff80) != 0x1e00) {
			P("abort not-TU102 (by PCI ID; registers switched off, nothing touched)");
			goto out_put;
		}
		pci_write_config_word(pdev, PCI_COMMAND, cmd | PCI_COMMAND_MEMORY);
		mem_enabled_by_us = true;
		P("note memory-decoding-enabled-temporarily");
	}

	bar = pci_iomap(pdev, 0, MAP_LEN);
	if (!bar) {
		P("abort iomap-failed");
	} else {
		ret = do_dump();
		pci_iounmap(pdev, bar);
	}
	if (mem_enabled_by_us) {
		pci_write_config_word(pdev, PCI_COMMAND, cmd);  /* restore original */
		P("note memory-decoding-restored");
	}
out_put:
	pci_dev_put(pdev);
	P("done ret=%d", ret);
	/* Always 0: the result is in the log. (An error return would make some
	 * insmod implementations retry, i.e. run the whole read twice.) */
	return 0;
}

static void __exit tu102fuse_exit(void) { }

module_init(tu102fuse_init);
module_exit(tu102fuse_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Read-only TU102 fuse array dump (FUSECTRL READ command only)");
