#!/usr/bin/env bash
# =============================================================================
#  tu102_fuse_dump.sh  -  ONE file, read-only fuse dump for ANY NVIDIA TU102 GPU
#  RTX 2080 Ti (all brands), Titan RTX, Quadro RTX 6000/8000, CMP 50HX,
#  Tesla/GRID TU102 and engineering samples. Other GPUs are not touched.
#
#  Usage:   sudo bash tu102_fuse_dump.sh            normal run (asks before acting)
#           sudo bash tu102_fuse_dump.sh --verify   only build + show every write
#           sudo bash tu102_fuse_dump.sh --yes      no questions (for scripted use)
#
#  What it does (every step is printed):
#   1. finds your NVIDIA GPUs            4. builds a tiny kernel module
#   2. checks Secure Boot / tools        5. self-checks the compiled module
#   3. installs missing build tools      6. reads the fuses (once per GPU)
#                                        7. writes ONE file for you to send
#  The module's only GPU register writes: FUSEADDR = row number, FUSECTRL = 1
#  (READ). It never writes the burn-data register and never runs unless that
#  register is zero. Unusual cards (fuse lock differs / no driver) are only
#  touched further after you say yes. Source: https://github.com/lx52534/tu102-fuse-map
#  License: GPL-2.0
# =============================================================================
set -euo pipefail
VERSION=4.1
MODE="run"; YES=0
for a in "$@"; do case "$a" in --verify) MODE="--verify";; --yes) YES=1;; *) echo "unknown option $a"; exit 1;; esac; done

b()   { printf '\n\033[1m%s\033[0m\n' "$*"; }
ok()  { printf '   \033[32mOK\033[0m  %s\n' "$*"; }
warn(){ printf '   \033[33m!!\033[0m  %s\n' "$*"; }
die() { printf '\n\033[31mSTOPPED: %s\033[0m\n\n' "$*"; exit 1; }
ask() { [[ $YES -eq 1 ]] && { echo "   $1 yes (--yes)"; return 0; }
        local a; read -r -p "   $1 [y/N] " a </dev/tty || true; [[ "$a" =~ ^[Yy] ]]; }

[[ $EUID -eq 0 ]] || die "please run it with sudo:   sudo bash $0"
[[ "$(uname -m)" == "x86_64" ]] || die "only x86_64 PCs are supported."
grep -qi microsoft /proc/version 2>/dev/null && die "this is WSL (Windows). WSL cannot load kernel modules.
   Please use the USB stick instead - see HOW_TO.md, part A."
WORK="$(mktemp -d /tmp/tu102fuse.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

# ---------------------------------------------------------------- 1. GPUs
b "1/7  Looking for NVIDIA GPUs"
command -v lspci >/dev/null 2>&1 || die "the 'lspci' command is missing. Install the package 'pciutils' and run again."
mapfile -t ALL < <(lspci -D -n -d 10de: 2>/dev/null | awk '$2 ~ /^030[0-2]/ {print $1}')
GPUS=(); OTHER=()
for g in "${ALL[@]}"; do
  id=$((16#$(cat "/sys/bus/pci/devices/$g/device" | sed 's/^0x//')))
  if (( (id & 0xff80) == 0x1e00 )); then   # TU102 = 10de:1e00-1e7f
    GPUS+=("$g"); ok "$(lspci -D -s "$g" | cut -c1-90)"
  else
    OTHER+=("$g"); echo "   --  $(lspci -D -s "$g" | cut -c1-80)"
    echo "         not a TU102 - this card will not be touched"
  fi
done
if [[ ${#GPUS[@]} -eq 0 ]]; then
  echo
  echo "   No TU102 GPU was found in this PC, so there is nothing to read."
  echo "   Nothing was installed or changed."
  echo "   This tool is for TU102 cards: RTX 2080 Ti, Titan RTX, Quadro RTX 6000/8000,"
  echo "   CMP 50HX, Tesla T10/T40. Thank you for wanting to help anyway!"
  echo
  echo "   If you think one of your cards IS a TU102 (for example an engineering sample),"
  echo "   please open an issue and paste this screen: https://github.com/lx52534/tu102-fuse-map/issues"
  echo
  exit 0
fi

# ---------------------------------------------------------------- 2. Secure Boot
b "2/7  Checking Secure Boot"
SB=0
if command -v mokutil >/dev/null 2>&1 && mokutil --sb-state 2>/dev/null | grep -qi 'SecureBoot enabled'; then SB=1; fi
if [[ $SB -eq 0 ]]; then
  f="$(ls /sys/firmware/efi/efivars/SecureBoot-* 2>/dev/null | head -1 || true)"
  if [[ -n "$f" ]] && [[ "$(od -An -t u1 -j4 -N1 "$f" 2>/dev/null | tr -d ' ')" == "1" ]]; then SB=1; fi
fi
SIGN_KEY=""; SIGN_CERT=""
if [[ $SB -eq 1 ]]; then
  # Secure Boot is on. Many systems that use the NVIDIA driver already have their own enrolled
  # signing key (DKMS / Ubuntu shim-signed / Fedora akmods). If so, we can sign our module with it.
  for pair in "/var/lib/dkms/mok.key /var/lib/dkms/mok.pub" \
              "/var/lib/shim-signed/mok/MOK.priv /var/lib/shim-signed/mok/MOK.der" \
              "/etc/pki/akmods/private/private_key.priv /etc/pki/akmods/certs/public_key.der"; do
    set -- $pair
    if [[ -r $1 && -r $2 ]] && command -v mokutil >/dev/null 2>&1 \
       && mokutil --test-key "$2" 2>/dev/null | grep -qi "already enrolled"; then
      SIGN_KEY=$1; SIGN_CERT=$2; break
    fi
  done
  if [[ -n "$SIGN_KEY" ]]; then
    warn "Secure Boot is ON, but this PC already trusts its own driver-signing key:"
    echo "      $SIGN_CERT  (used e.g. for the NVIDIA driver)"
    echo "      The tool can sign its small module with that key, so you don't need to change the BIOS."
    echo "      The key stays on this PC; it is only used to sign this one module."
    ask "Sign the module with your existing key?" || { SIGN_KEY=""; SIGN_CERT=""; }
  fi
  [[ -n "$SIGN_KEY" ]] || die "Secure Boot is ON, so Linux will refuse the module.
   Turn Secure Boot OFF in your BIOS/UEFI setup for this run (you can turn it back on afterwards),
   then run this script again. (Or use the USB stick - see HOW_TO.md, part A.)"
  ok "Secure Boot is on - the module will be signed with your enrolled key"
else
  if grep -qE '\[(integrity|confidentiality)\]' /sys/kernel/security/lockdown 2>/dev/null; then
    die "kernel lockdown is active, so Linux will refuse the module.
   Turn Secure Boot off in BIOS/UEFI and run again (or use the USB stick - see HOW_TO.md, part A)."
  fi
  ok "Secure Boot is off"
fi

# ---------------------------------------------------------------- 3. tools
b "3/7  Checking build tools"
KREL="$(uname -r)"
need=0
for t in gcc make python3 objdump; do command -v $t >/dev/null 2>&1 || need=1; done
[[ -d /lib/modules/$KREL/build ]] || need=1
if [[ $need -eq 1 ]]; then
  if   command -v apt-get >/dev/null; then CMD="apt-get update && apt-get install -y build-essential linux-headers-$KREL python3"
  elif command -v dnf     >/dev/null; then CMD="dnf install -y gcc make binutils python3 kernel-devel-$KREL"
  elif command -v pacman  >/dev/null; then CMD="pacman -S --needed --noconfirm base-devel linux-headers python"
  elif command -v zypper  >/dev/null; then CMD="zypper -n install gcc make binutils python3 kernel-default-devel"
  else die "please install: gcc, make, python3, binutils and the kernel headers for $KREL"; fi
  warn "missing tools. This will run:  $CMD"
  ask "Install them now?" || die "cancelled."
  bash -c "$CMD" || die "installing failed (no internet?)."
  [[ -d /lib/modules/$KREL/build ]] || die "kernel headers for $KREL are still missing. Try a reboot, then run again."
fi
ok "gcc, make, python3, objdump and kernel headers present"

# ---------------------------------------------------------------- 4. build
b "4/7  Building the module"
cat > "$WORK/tu102_fuse_read.c" <<'EOF_C'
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
EOF_C
cat > "$WORK/analyze.py" <<'EOF_PY'
#!/usr/bin/env python3
"""
analyze.py - turn the kernel-log output of tu102_fuse_read.ko into
  1) a FULL report (keep it private), and
  2) a SHARE report with per-die unique data removed, safe to post publicly.
Each SHARE report ends with one 'SUMMARY-JSON:' line that tools/aggregate.py reads.

Usage: python3 analyze.py <dmesg_log.txt> [--full] [--info FILE] [--pciids FILE]
  --full     do not redact anything in the SHARE report (only if you want to)
  --info     optional key=value file with card details collected by the script
  --pciids   optional pci.ids database, used to name the card
Pure Python 3, no dependencies, no network access.
"""
import hashlib
import json
import re
import sys

VERSION = 3
LINE = re.compile(r"tu102fuse\[[^\]]*\]: (\w+) ?(.*)$")

# Rows that differ per die and look like a die ID or key material.
REDACT_ROWS = set(range(8, 16)) | set(range(42, 96))
# Sweep registers that mirror those rows or look like per-die random data.
REDACT_REGS = ({0x021264, 0x021344, 0x021348, 0x0216bc}
               | set(range(0x0213cc, 0x0213ec, 4))
               | set(range(0x0216e0, 0x0216ec, 4))
               | set(range(0x021b00, 0x021b80, 4)))

# Working map (FF chain 1 as one bit string, block N = bits 16N..16N+15).
# Built on 2 dies, confirmed out-of-sample on 3 more (RTX 2080 Ti, 25/25 bits).
TPC_BASE, L2_BASE, FBPL2_BASE = 134, 220, 236
FIELDS = (set(range(TPC_BASE, TPC_BASE + 36)) | set(range(L2_BASE, L2_BASE + 12))
          | set(range(FBPL2_BASE, FBPL2_BASE + 12)))


def parse(path):
    d = {"info": {}, "status": {}, "reg": {}, "rows1": {}, "rows2": {}, "start": {},
         "end": "", "abort": [], "notes": [], "lock": None, "regs_printed": None, "done": None,
         "memrange": None}
    for line in open(path, errors="replace"):
        m = LINE.search(line)
        if not m:
            continue
        kind, rest = m.group(1), m.group(2).split()
        if kind == "info":
            d["info"] = {k: int(v, 16) for k, v in (kv.split("=") for kv in rest)}
        elif kind == "start":
            d["start"] = dict(kv.split("=", 1) for kv in rest if "=" in kv)
        elif kind == "status":
            d["status"][int(rest[0], 16)] = int(rest[1], 16)
        elif kind == "reg":
            d["reg"][int(rest[0], 16)] = int(rest[1], 16)
        elif kind == "regs":
            d["regs_printed"] = int(rest[0].split("=")[1])
        elif kind == "row":
            r = int(rest[0])
            d["rows1"][r], d["rows2"][r] = int(rest[1], 16), int(rest[2], 16)
        elif kind == "mem":
            d["memrange"] = int(rest[0].split("=")[1], 16)
        elif kind == "lock":
            d["lock"] = rest[0]
        elif kind == "note":
            d["notes"].append(rest[0])
        elif kind == "end":
            d["end"] = " ".join(rest)
        elif kind == "abort":
            d["abort"].append(" ".join(rest))
        elif kind == "done":
            d["done"] = int(rest[0].split("=")[1])
    return d


def pci_names(path, dev, subsys):
    """Look up 'vvvv:dddd' and subsystem 'ssss:ssss' in a pci.ids file."""
    if not path or not dev:
        return None, None, None
    v, d = dev.lower().split(":")
    sv, sd = (subsys or "0:0").lower().split(":")
    sv, sd = sv.zfill(4), sd.zfill(4)
    dev_name = sub_name = vendor_name = None
    cur_v = cur_d = None
    try:
        for line in open(path, errors="replace"):
            if not line.strip() or line.startswith("#"):
                continue
            if not line.startswith("\t"):
                cur_v, cur_d = line[:4].lower(), None
                if cur_v == sv:
                    vendor_name = line[4:].strip()
            elif not line.startswith("\t\t"):
                cur_d = line[1:5].lower()
                if cur_v == v and cur_d == d:
                    dev_name = line[5:].strip()
            elif cur_v == v and cur_d == d and line[2:11].lower() == f"{sv} {sd}":
                sub_name = line[11:].strip()
    except OSError:
        pass
    return dev_name, vendor_name, sub_name


def vram(memrange):
    """NV_PFB_PRI_MMU_LOCAL_MEMORY_RANGE: size = mag << scale MiB, ECC bit 30 (15/16 usable)."""
    if not memrange or memrange >> 16 == 0xbadf or memrange == 0xffffffff:
        return None, None
    scale, mag, ecc = memrange & 0xf, (memrange >> 4) & 0x3f, (memrange >> 30) & 1
    mib = mag << scale
    return (mib if mib else None), bool(ecc)


def ff_records(rows):
    recs, chains = [], {}
    for r in range(96, 177):
        v = rows.get(r, 0)
        if v == 0 or (v >> 5) & 1:
            continue
        c, b, val = v & 0x1F, (v >> 6) & 0x3FF, v >> 16
        recs.append((r, v, c, b, val))
        chains.setdefault(c, {})[b] = val          # later record wins
    return recs, chains


def chain_bits(blockmap):
    return {16 * b + i for b, val in blockmap.items() for i in range(16) if (val >> i) & 1}


def floorsweep(st):
    gpc_dis = st.get(0x021c1c, 0) & 0x3f
    fbp_dis = st.get(0x021d38, 0) & 0x3f
    fbio_dis = st.get(0x021c14, 0) & 0x3f
    tpc = [st.get(0x021c38 + 4 * g, 0) & 0x3f for g in range(6)]
    rop = [st.get(0x021d70 + 4 * f, 0) & 0x3 for f in range(6)]
    tpcs = sum(0 if gpc_dis >> g & 1 else 6 - bin(tpc[g]).count("1") for g in range(6))
    ltcs = sum(0 if fbp_dis >> f & 1 else 2 - bin(rop[f]).count("1") for f in range(6))
    return {
        "gpc_disabled": [g for g in range(6) if gpc_dis >> g & 1],
        "fbp_disabled": [f for f in range(6) if fbp_dis >> f & 1],
        "fbio_disabled": [f for f in range(6) if fbio_dis >> f & 1],
        "tpc_disabled": [f"GPC{g}.TPC{t}" for g in range(6) for t in range(6) if tpc[g] >> t & 1],
        "l2_disabled": [f"FBP{f}.LTC{l}" for f in range(6) for l in range(2) if rop[f] >> l & 1],
        "sm": 2 * tpcs, "l2_slices": ltcs, "bus_bits_estimate": 32 * ltcs,
        "reg_021c00": st.get(0x021c00, 0), "tpc": tpc, "rop": rop,
    }


def map_check(fs, chains):
    pred = set()
    for g in range(6):
        pred |= {TPC_BASE + 6 * g + t for t in range(6) if fs["tpc"][g] >> t & 1}
    for f in range(6):
        pred |= {L2_BASE + 2 * f + l for l in range(2) if fs["rop"][f] >> l & 1}
    pred |= {FBPL2_BASE + i for i in range(12) if fs["reg_021c00"] >> i & 1}
    actual = chain_bits(chains.get(1, {}))
    inside, outside = actual & FIELDS, sorted(actual - FIELDS)
    if pred == inside:
        result = "MATCH" if not outside else "MATCH + NEW BITS (unknown fields - new data!)"
    else:
        result = "MISMATCH"
        if fs["gpc_disabled"] or fs["fbp_disabled"]:
            result += " (card has whole GPCs/FBPs disabled - new territory for the map)"
    return {"pred": sorted(pred), "actual": sorted(inside), "outside": outside, "result": result}


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    args = sys.argv[1:]
    path, full = args[0], "--full" in args
    info_file = args[args.index("--info") + 1] if "--info" in args else None
    pciids = args[args.index("--pciids") + 1] if "--pciids" in args else None
    d = parse(path)
    card = {}
    if info_file:
        for line in open(info_file, errors="replace"):
            if "=" in line:
                k, v = line.rstrip("\n").split("=", 1)
                if v.strip():
                    card[k.strip()] = v.strip()
    dn, vn, sn = pci_names(pciids, d["start"].get("device"), d["start"].get("subsys"))
    if dn:
        card.setdefault("model_pci_ids", dn)
    if vn:
        card.setdefault("board_vendor", vn)
    if sn:
        card.setdefault("board_name_pci_ids", sn)
    mib, ecc = vram(d["memrange"])
    if mib:
        card["vram_from_gpu_register"] = f"{mib} MiB" + (" (ECC on)" if ecc else "")
    info, st = d["info"], d["status"]
    have_rows = len(d["rows1"]) == 256 and d["done"] == 0
    lock_only = any(a.startswith("lock-differs") for a in d["abort"]) and st
    if not have_rows and not lock_only:
        print("The dump did not complete:", d["abort"] or "missing rows / done line")
        return 1

    fs = floorsweep(st)
    rows = d["rows1"] if have_rows else {}
    pass_diff = [r for r in range(256) if have_rows and d["rows1"][r] != d["rows2"][r]]
    # FUSERDATA before the run holds the last row the controller read: row 255 after boot,
    # or row 0 if this tool already ran since boot (its last read is row 0).
    if not have_rows:
        consistency, cons_text = False, "n/a"
    elif info.get("rdata") == rows[info.get("addr", 0xff) & 0xff]:
        consistency, cons_text = True, "yes (matches the row it was left at, as after boot)"
    elif info.get("rdata") == rows[0]:
        consistency, cons_text = True, "yes (matches row 0, left by an earlier run of this tool)"
    else:
        consistency, cons_text = False, "NO - please report"
    regs_ok = d["regs_printed"] is not None and d["regs_printed"] == len(d["reg"])
    recs, chains = ff_records(rows) if have_rows else ([], {})
    mc = map_check(fs, chains) if have_rows else None
    fp = (hashlib.sha256(b"".join(rows[r].to_bytes(4, "little") for r in range(256))).hexdigest()[:16]
          if have_rows else "n/a")
    lock = "production" if (info.get("wplm") == 0xffffff8f and info.get("wsec") == 1) else "DIFFERENT"

    summary = {
        "v": VERSION, "fingerprint": fp, "card": card, "device": d["start"].get("device"),
        "subsys": d["start"].get("subsys"), "driver": d["start"].get("driver"),
        "boot0": f"{info.get('boot0', 0):08x}", "lock": lock,
        "wplm": f"{info.get('wplm', 0):08x}", "wsec": info.get("wsec"),
        "rows_read": have_rows, "pass_diff": len(pass_diff), "consistent": bool(consistency),
        "gpc_disabled": fs["gpc_disabled"], "fbp_disabled": fs["fbp_disabled"],
        "fbio_disabled": fs["fbio_disabled"], "tpc_disabled": fs["tpc_disabled"],
        "l2_disabled": fs["l2_disabled"], "sm": fs["sm"], "l2_slices": fs["l2_slices"],
        "bus_bits_estimate": fs["bus_bits_estimate"], "reg_021c00": f"{fs['reg_021c00']:#05x}",
        "chain1_bits": (mc["actual"] + mc["outside"]) if mc else None,
        "map": mc["result"] if mc else "not run (rows not read)",
    }

    def report(redact):
        out = []
        o = out.append
        o("# TU102 fuse dump report" + (" (SHARE version, per-die data redacted)" if redact else " (FULL, keep private)"))
        o(f"tool v{VERSION}   die fingerprint (truncated sha256 of all rows): {fp}")
        o("device: " + " ".join(f"{k}={v}" for k, v in d["start"].items()))
        for k, v in card.items():
            o(f"card.{k}: {v}")
        o(f"boot0={info.get('boot0', 0):08x}   burn lock: FUSEWDATA_PLM={info.get('wplm', 0):08x} "
          f"WDATA_WR_SECURE={info.get('wsec', 0):08x}  -> {lock}")
        if lock == "DIFFERENT":
            o("   *** The fuse write-lock differs from production cards. This is rare and very valuable data. ***")
        if d["notes"]:
            o("notes: " + ", ".join(d["notes"]))
        if have_rows:
            o(f"end: {d['end']}")
            o(f"checks: two passes (ascending/descending) differ in {len(pass_diff)} rows; "
              f"FUSERDATA before run matches a row: {cons_text}; register list complete: {regs_ok}")
        else:
            o("rows: NOT read (lock differs and the user did not allow row reads). Status registers only.")
        o("")
        o("## Factory configuration (normal for this model; from status registers)")
        o(f"disabled GPCs : {fs['gpc_disabled'] or 'none'}   disabled FBPs: {fs['fbp_disabled'] or 'none'}"
          f"   disabled FBIO: {fs['fbio_disabled'] or 'none'}")
        o(f"disabled TPCs : {', '.join(fs['tpc_disabled']) or 'none'}  -> {fs['sm']} SM")
        o(f"disabled L2   : {', '.join(fs['l2_disabled']) or 'none'}  -> {fs['l2_slices']} of 12 L2 slices"
          f" (bus estimate {fs['bus_bits_estimate']}-bit)")
        o(f"0x021c00      : {fs['reg_021c00']:#06x}")
        if mc:
            o("")
            o("## Map check (FF chain 1)")
            o(f"predicted bits : {mc['pred']}")
            o(f"actual bits    : {mc['actual']}")
            o(f"bits outside the 3 known fields: {mc['outside']}")
            o(f"RESULT: {mc['result']}")
        o("")
        o("## Status registers")
        for k in sorted(st):
            o(f"  {k:06x} {st[k]:08x}")
        if have_rows:
            o("")
            o("## FF records (rows 96-176, bit5 = 0): row raw chain block value")
            for r, v, c, b, val in recs:
                o(f"  {r:3d} {v:08x} chain={c:2d} block={b:4d} value={val:04x}")
            o("")
            o("## Fuse rows (row value)" + ("  [rows 8-15 and 42-95 redacted]" if redact else ""))
            for r in range(256):
                o(f"  {r:3d} " + ("REDACTED" if redact and r in REDACT_ROWS else f"{rows[r]:08x}"))
        o("")
        o("## Register sweep 0x021000-0x021FFC, 0x022400-0x0225FC (non-zero, non-0xbadfxxxx)"
          + ("  [per-die registers redacted]" if redact else ""))
        hidden = {rows[r] for r in REDACT_ROWS if have_rows and rows[r] not in (0, 0xffffffff)}
        for k in sorted(d["reg"]):
            v = d["reg"][k]
            if redact and (k in REDACT_REGS or v in hidden):
                o(f"  {k:06x} REDACTED")
            else:
                o(f"  {k:06x} {v:08x}")
        o("")
        o("SUMMARY-JSON: " + json.dumps(summary, separators=(",", ":")))
        return "\n".join(out) + "\n"

    base = path.rsplit("/", 1)[-1].replace("dmesg_", "").rsplit(".", 1)[0]
    outdir = path.rsplit("/", 1)[0] if "/" in path else "."
    open(f"{outdir}/report_FULL_{base}.txt", "w").write(report(False))
    open(f"{outdir}/SHARE_{base}.txt", "w").write(report(not full))

    print(f"Fuse rows read: {'yes, passes differ in %d rows (should be 0)' % len(pass_diff) if have_rows else 'NO (lock differs)'}")
    if card:
        print("Card: " + ", ".join(f"{v}" for k, v in card.items() if k in ("name", "model_pci_ids", "board_vendor", "vram_from_gpu_register", "memory_total")))
    print(f"Switched off at the factory: TPC {', '.join(fs['tpc_disabled']) or 'none'} ({fs['sm']} SM); "
          f"L2 {', '.join(fs['l2_disabled']) or 'none'} ({fs['l2_slices']}/12)")
    print(f"Fuse lock: {lock}" + ("   <- rare, very interesting!" if lock == "DIFFERENT" else ""))
    print(f"Map check: {summary['map']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
EOF_PY
cat > "$WORK/Makefile" <<'EOF_MK'
obj-m += tu102_fuse_read.o
all:
	$(MAKE) -C /lib/modules/$(shell uname -r)/build M=$(CURDIR) modules
EOF_MK
LLVM_FLAG=""; grep -qi clang /proc/version && LLVM_FLAG="LLVM=1"   # kernels built with clang need clang
( cd "$WORK" && make -s $LLVM_FLAG >build.log 2>&1 ) || { tail -20 "$WORK/build.log"; die "the module did not build (see above)."; }
ok "built. Source sha256: $(sha256sum "$WORK/tu102_fuse_read.c" | cut -c1-16)…  analyzer: $(sha256sum "$WORK/analyze.py" | cut -c1-16)…"

# ---------------------------------------------------------------- 5. self-check
b "5/7  Self-check: every register write the compiled module can make"
objdump -dr "$WORK/tu102_fuse_read.ko" > "$WORK/dis.txt"
mapfile -t CALLS < <(grep -n "iowrite32\|pci_write_config_word" "$WORK/dis.txt" | cut -d: -f1)
good=1; nio=0; ncfg=0; naddr=0; nctrl=0
for l in "${CALLS[@]}"; do
  ctx="$(sed -n "$((l-6)),$((l))p" "$WORK/dis.txt")"
  last="$(sed -n "${l}p" "$WORK/dis.txt")"
  if grep -q "pci_write_config_word" <<<"$last"; then
    ncfg=$((ncfg+1))
    if grep -q 'mov    \$0x4,%esi' <<<"$ctx"; then ok "PCI command register (only used if no driver is bound and you agree)"
    else warn "unrecognised config write:"; echo "$ctx"; good=0; fi
  else
    nio=$((nio+1))
    if   grep -q "0x21004" <<<"$ctx"; then naddr=$((naddr+1)); ok "write to 0x021004 FUSEADDR (row number / restore)"
    elif grep -q "0x21000" <<<"$ctx" && grep -q 'mov    \$0x1,%edi' <<<"$ctx"; then nctrl=$((nctrl+1)); ok "write of constant 1 to 0x021000 FUSECTRL (READ command)"
    else warn "unrecognised write site:"; echo "$ctx"; good=0; fi
  fi
done
# The source has 2 register writes (set_addr, cmd_read). The compiler may copy them into
# several places: 3 sites with most kernels, 4 seen with gcc on AlmaLinux 9 (kernel 5.14).
# Extra copies are fine because every site was recognised above. Fewer sites than this
# would mean a write the check cannot see, so that still fails.
if [[ $naddr -ge 2 && $nctrl -ge 1 && $nio -le 8 && $ncfg -eq 2 ]]; then
  ok "write sites: $naddr x FUSEADDR, $nctrl x FUSECTRL, $ncfg x PCI command (copies made by the compiler are normal)"
else
  warn "unexpected number of write sites: FUSEADDR $naddr (want 2 or more), FUSECTRL $nctrl (want 1 or more), total $nio (want 8 or fewer), PCI config $ncfg (want 2)"; good=0
fi
grep -qE "writel|outl|outb|iowrite(8|16)|pci_write_config_(byte|dword)" "$WORK/dis.txt" && { warn "other write calls found"; good=0; }
if [[ $good -eq 1 ]]; then ok "self-check passed: no other writes exist in the module"
else
  warn "the self-check could not confirm the writes (maybe an unusual compiler). Please report this."
  [[ "$MODE" == "--verify" ]] || ask "Continue anyway?" || die "cancelled, nothing was loaded."
fi
[[ "$MODE" == "--verify" ]] && { b "Verify only: nothing was loaded."; exit 0; }
if [[ -n "$SIGN_KEY" ]]; then
  "/lib/modules/$KREL/build/scripts/sign-file" sha256 "$SIGN_KEY" "$SIGN_CERT" "$WORK/tu102_fuse_read.ko" \
    || die "signing the module with your key failed."
  ok "module signed with $SIGN_CERT"
fi

# ---------------------------------------------------------------- 6. run
b "6/7  Reading the fuses"
echo "   For each TU102 GPU the module: reads status registers, reads the 256 fuse rows"
echo "   twice, restores the address register, and is unloaded again (about 1 second)."
[[ ${#OTHER[@]} -eq 0 ]] || echo "   Other NVIDIA GPUs (not TU102) are not touched at all."
echo "   Unusual cards (different fuse lock, or no driver loaded) are only touched further"
echo "   after you say yes."
echo
echo "   What will be saved in the file you send:"
echo "     - card model, board maker, memory size, VBIOS, PCIe link, driver/kernel version"
echo "     - which parts of the chip were switched off at the factory, and the fuse data"
echo "   Removed: the fuse rows unique to your chip (like a serial number)."
echo "   Not included: serial number, computer name, user name, IP address, your files."
echo
ask "Start?" || die "cancelled, nothing was loaded."
OUTDIR="${SUDO_USER:+$(getent passwd "$SUDO_USER" | cut -d: -f6)}"; OUTDIR="${OUTDIR:-$PWD}/tu102_fuse_results"
mkdir -p "$OUTDIR/private"
DONE=()
for g in "${GPUS[@]}"; do
  name="$(echo "$g" | tr ':' '_')"
  if command -v nvidia-smi >/dev/null 2>&1; then
    users="$(nvidia-smi --query-compute-apps=gpu_bus_id,pid,process_name --format=csv,noheader 2>/dev/null \
             | grep -i "${g#*:}" | awk -F', ' '{print $3" (pid "$2")"}' | sed 's#.*/##' | sort -u || true)"
    if [[ -n "$users" ]]; then
      warn "$g: these programs are using this GPU:"
      echo "$users" | sed 's/^/        /'
      echo "      Desktop apps and browsers are fine. The read takes about a second and does not"
      echo "      disturb them. Heavy AI / mining / rendering jobs are better closed first."
      ask "Read this GPU anyway?" || { warn "$g: skipped"; continue; }
    fi
  fi
  log="$OUTDIR/private/dmesg_${name}.txt"
  run_mod() {   # $@ = extra module parameters
    local tag; tag="$(date +%s)$RANDOM"
    insmod "$WORK/tu102_fuse_read.ko" bdf="$g" tag="$tag" "$@" 2>"$WORK/insmod.err" || true
    rmmod tu102_fuse_read 2>/dev/null || true      # all work happens at load time
    dmesg | grep "tu102fuse\[$tag\]" > "$log" || true
  }
  run_mod
  if grep -q "abort lock-differs" "$log"; then
    warn "$g: this card's fuse write-lock is DIFFERENT from normal production cards."
    echo "      That is rare and very valuable. Status registers were saved (reads only)."
    echo "      Reading the fuse rows is still only the READ command, exactly as on other cards."
    if [[ $YES -eq 0 ]] && ask "Also read the fuse rows on this card?"; then cp "$log" "$log.lockonly"; run_mod allow_unlocked=1
    elif [[ $YES -eq 1 && "${ALLOW_UNLOCKED:-0}" == 1 ]]; then cp "$log" "$log.lockonly"; run_mod allow_unlocked=1; fi
  fi
  if grep -q "abort bar0-not-enabled" "$log" && grep -q "driver=none" "$log"; then
    warn "$g: no driver is using this GPU, so its registers are switched off."
    echo "      The tool can switch register access on (PCI memory decoding) just for the read"
    echo "      and switch it back off afterwards."
    if [[ $YES -eq 0 ]] && ask "Do that?"; then run_mod enable_mem=1
    elif [[ $YES -eq 1 && "${ALLOW_ENABLE_MEM:-0}" == 1 ]]; then run_mod enable_mem=1; fi
  fi
  if grep -q "done ret=0" "$log"; then
    ok "$g: done"; DONE+=("$g")
  elif grep -q "abort lock-differs" "$log"; then
    ok "$g: status registers saved (fuse rows not read)"; DONE+=("$g")
  elif grep -q "abort not-TU102" "$log"; then
    ok "$g: not a TU102 after all - skipped (only the chip ID was read)"; rm -f "$log"
  elif grep -q "abort gpu-not-responding" "$log"; then
    warn "$g: the GPU did not answer (it may be powered down). Nothing was changed."
    echo "      Please run the tool again with a program using the GPU (e.g. nvidia-smi -l 1"
    echo "      in another window), or use the USB stick."
  elif [[ ! -s "$log" ]]; then
    warn "$g: the module did not run: $(head -c 300 "$WORK/insmod.err")"; dmesg | tail -3 | sed 's/^/      /'
  else
    warn "$g: stopped safely: $(grep -oE 'abort [^ ]+.*' "$log" | head -1)"
  fi
done
[[ ${#DONE[@]} -gt 0 ]] || die "no TU102 GPU could be read - see the messages above. Nothing was changed.
   If you want, open an issue with a photo or copy of this screen and I will help:
   https://github.com/lx52534/tu102-fuse-map/issues"

# ---------------------------------------------------------------- 7. results
b "7/7  Writing your results"
SEND="$OUTDIR/SEND_THIS_FILE.txt"; FULL="$OUTDIR/private/FULL_report_keep_private.txt"
{ echo "# tu102_fuse_dump v$VERSION  $(date -u +%F)  kernel $KREL"
  echo "# drivers: $(lsmod | awk '$1=="nvidia"||$1=="nouveau"{print $1}' | tr '\n' ' ')"
  if [[ -r /proc/driver/nvidia/version ]]; then echo "# $(head -1 /proc/driver/nvidia/version | cut -c1-80)"; fi
  for g in "${OTHER[@]}"; do echo "# not TU102, not touched: $g 10de:$(sed s/^0x// /sys/bus/pci/devices/$g/device)"; done
} > "$SEND"
cp "$SEND" "$FULL"
for g in "${DONE[@]}"; do
  name="$(echo "$g" | tr ':' '_')"; log="$OUTDIR/private/dmesg_${name}.txt"
  info="$OUTDIR/private/info_${name}.txt"
  { if command -v nvidia-smi >/dev/null 2>&1; then
      nvidia-smi -i "$g" --query-gpu=name,vbios_version,memory.total,ecc.mode.current --format=csv,noheader 2>/dev/null \
        | awk -F', ' 'NF>=3{print "name="$1; print "vbios="$2; print "memory_total="$3; print "ecc_mode="$4}' || true
    fi
    sp="/sys/bus/pci/devices/$g"
    if [[ -r "$sp/current_link_speed" ]]; then
      echo "pcie_link=$(cat "$sp/current_link_speed") x$(cat "$sp/current_link_width") (max $(cat "$sp/max_link_speed") x$(cat "$sp/max_link_width"))"
    fi
    echo "lspci_name=$(lspci -s "$g" 2>/dev/null | sed 's/^[^ ]* [^:]*: //')"
  } > "$info" 2>/dev/null || true
  PCIIDS=""; for f in /usr/share/misc/pci.ids /usr/share/hwdata/pci.ids /usr/share/pci.ids; do if [[ -r $f ]]; then PCIIDS=$f; break; fi; done
  echo "   $g:"; { python3 "$WORK/analyze.py" "$log" --info "$info" ${PCIIDS:+--pciids "$PCIIDS"} || true; } | sed 's/^/     /'
  [[ -f "$OUTDIR/private/SHARE_${name}.txt" ]] || continue
  vb="$(grep -m1 '^name=' "$info" 2>/dev/null | cut -d= -f2- || true)"
  { echo; echo "################ GPU $g  $(lspci -s "$g" | sed 's/^[^ ]* [^:]*: //' | cut -c1-80)  $vb"
    cat "$OUTDIR/private/SHARE_${name}.txt"; } >> "$SEND"
  { echo; echo "################ GPU $g  $vb"; cat "$OUTDIR/private/report_FULL_${name}.txt"; } >> "$FULL"
  rm -f "$OUTDIR/private/SHARE_${name}.txt" "$OUTDIR/private/report_FULL_${name}.txt"
done
[[ -n "${SUDO_USER:-}" ]] && chown -R "$SUDO_USER": "$OUTDIR" || true
b "Finished. Thank you!"
echo "   Please send this ONE file (per-die ID data already removed):"
printf '\n      \033[1;32m%s\033[0m\n\n' "$SEND"
echo "   Keep the 'private' folder to yourself."
echo
echo "   THANK YOU for helping! Every file makes the map better."
echo "   Send it as a GitHub issue: https://github.com/lx52534/tu102-fuse-map/issues/new/choose"
