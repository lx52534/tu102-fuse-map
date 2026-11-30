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
