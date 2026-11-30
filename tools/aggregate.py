#!/usr/bin/env python3
"""
aggregate.py - combine many SEND_THIS_FILE.txt submissions into one overview.

Usage: python3 tools/aggregate.py submissions/*.txt > results/ALL.md
Reads only the 'SUMMARY-JSON:' lines. No network access.
"""
import collections
import json
import sys


def main():
    cards, seen = [], {}
    for path in sys.argv[1:]:
        for line in open(path, errors="replace"):
            if line.startswith("SUMMARY-JSON: "):
                s = json.loads(line[len("SUMMARY-JSON: "):])
                s["file"] = path.rsplit("/", 1)[-1]
                fp = s.get("fingerprint")
                if fp and fp != "n/a" and fp in seen:
                    print(f"<!-- duplicate die {fp}: {s['file']} = {seen[fp]} (skipped) -->")
                    continue
                if fp and fp != "n/a":
                    seen[fp] = s["file"]
                cards.append(s)
    if not cards:
        print("no SUMMARY-JSON lines found")
        return 1

    print(f"# TU102 fuse survey: {len(cards)} dies\n")
    print("| # | card | VRAM | device | subsys | SM | L2 slices | disabled L2 | disabled TPCs | disabled GPC/FBP | lock | map | file |")
    print("|---|---|---|---|---|---|---|---|---|---|---|---|---|")
    for i, s in enumerate(cards, 1):
        gf = f"G{s['gpc_disabled']} F{s['fbp_disabled']}" if s["gpc_disabled"] or s["fbp_disabled"] else "-"
        c = s.get("card", {})
        name = c.get("name") or c.get("model_pci_ids") or "?"
        vr = c.get("memory_total") or c.get("vram_from_gpu_register") or "?"
        print(f"| {i} | {name} | {vr} | {s['device']} | {s['subsys']} | {s['sm']} | {s['l2_slices']} | "
              f"{' '.join(s['l2_disabled']) or '-'} | {' '.join(s['tpc_disabled']) or '-'} | {gf} | "
              f"{s['lock']} | {s['map']} | {s['file']} |")

    print("\n## Attention")
    flagged = False
    for s in cards:
        why = []
        if s["lock"] != "production":
            why.append(f"LOCK DIFFERENT (wplm={s['wplm']} wsec={s['wsec']})")
        if s["rows_read"] and not s["map"].startswith("MATCH"):
            why.append("map " + s["map"])
        if "NEW BITS" in s["map"]:
            why.append("new chain-1 bits " + str(s["chain1_bits"]))
        if s["rows_read"] and (s["pass_diff"] or not s["consistent"]):
            why.append(f"read consistency problem (pass_diff={s['pass_diff']}, consistent={s['consistent']})")
        if why:
            flagged = True
            print(f"- {s['file']} ({s['device']} {s['subsys']}): " + "; ".join(why))
    if not flagged:
        print("- nothing unusual")

    print("\n## Where NVIDIA cuts (count of dies)")
    l2 = collections.Counter(x for s in cards for x in s["l2_disabled"])
    tpc = collections.Counter(x for s in cards for x in s["tpc_disabled"])
    fbp = collections.Counter(x.split(".")[0] for s in cards for x in s["l2_disabled"])
    print("L2 slice : " + ", ".join(f"{k}={v}" for k, v in sorted(l2.items())))
    print("\nL2 by FBP: " + ", ".join(f"{k}={v}" for k, v in sorted(fbp.items())))
    print("\nTPC      : " + ", ".join(f"{k}={v}" for k, v in sorted(tpc.items(), key=lambda kv: -kv[1])))
    by_dev = collections.Counter(s["device"] for s in cards)
    print("\nDevices  : " + ", ".join(f"{k}={v}" for k, v in by_dev.items()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
