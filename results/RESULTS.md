# Results so far (8 dies: 5× RTX 2080 Ti, 2× Tesla T10, 1× Quadro RTX 6000)

Per-die unique rows (8–15, 42–95) are not published.

## Floorsweep vs. FF chain-1 bits

| Card | Disabled GPC / FBP | Disabled TPCs | Disabled L2 slice | `0x021c00` | Chain-1 bits found | Map check |
|---|---|---|---|---|---|---|
| **Quadro RTX 6000** (full chip) | none | none | none | `0x000` | *none* | MATCH |
| Tesla T10 16 GB #1 | GPC1 / FBP2, FBP3 | all of GPC1, GPC3 TPC0, GPC4 TPC5 | FBP2, FBP3 (both LTCs) | `0x000` | 23 bits | MATCH (+ new fields) |
| Tesla T10 16 GB #2 | GPC5 / FBP0, FBP1 | all of GPC5, GPC0 TPC0, GPC1 TPC0 | FBP0, FBP1 (both LTCs) | `0x000` | 23 bits | MATCH (+ new fields) |
| ZOTAC RTX 2080 Ti (stock) | none | GPC0 TPC3, GPC1 TPC0 | FBP5 LTC0 | `0xc00` | 137, 140, 230, 246, 247 | MATCH |
| MSI RTX 2080 Ti #1 | none | GPC0 TPC0, GPC1 TPC0 | FBP4 LTC0 | `0x300` | 134, 140, 228, 244, 245 | MATCH |
| MSI RTX 2080 Ti #2 | none | GPC0 TPC0, GPC1 TPC0 | FBP4 LTC1 | `0x300` | 134, 140, 229, 244, 245 | MATCH |
| MSI RTX 2080 Ti #3 | none | GPC0 TPC0, GPC3 TPC4 | FBP4 LTC0 | `0x300` | 134, 156, 228, 244, 245 | MATCH |
| MSI RTX 2080 Ti #4 | none | GPC0 TPC0, GPC5 TPC2 | FBP4 LTC1 | `0x300` | 134, 166, 229, 244, 245 | MATCH |

The hypothesis was built from the first two dies. It was then tested **out of sample** on MSI #1, #2 and #4, and 15/15 predicted bits matched. That test included two bit positions never seen before: 229 (LTC1) and 166 (GPC5 TPC2). No 2080 Ti has any chain-1 bit outside the three fields.

The two Tesla T10s were a second out-of-sample test on a different model: the TPC and L2 fields predicted all of their TPC and L2 bits. Their extra bits revealed the fields for whole GPCs and whole memory blocks (see the map below). The Quadro RTX 6000 has **no chain-1 records at all**, exactly as the map predicts for a full chip.

## Key finding: where the 2080 Ti's 12th memory channel is switched off

On every 2080 Ti, the cut that leaves 11 of 12 L2 slices lives in **exactly two 16-bit chain-1 records**:

| | chain 1, block 14 (L2 slice disabled) | chain 1, block 15 (`0x021c00` field, 2 bits per FBP) |
|---|---|---|
| MSI (cut in FBP4) | `0x0010` or `0x0020` | `0x0030` |
| ZOTAC (cut in FBP5) | `0x0040` | `0x00c0` |
| **Quadro RTX 6000 (full chip)** | **no record** | **no record** |

On the A100, [Kate's write-up](https://blog.kate.land/posts/using-voltage-glitching-to-unlock-the-a100/) describes that a later FF record replaces the earlier 16-bit block ("the later record wins"). TU102 uses the same record format, so two new records could in principle clear this cut in the fuse logic, and there are 40 blank rows (137–176) to hold them. **None of this is tested.** Burning is locked (same production lock on all 8 dies), it is irreversible and die-specific, the memory side would still need the 12th chip and a matching VBIOS/memory configuration, and it is unknown whether the switched-off slice on a given die is defective.

## Working map (FF chain 1 treated as one bit string, block N = bits 16·N … 16·N+15)

| Chain-1 bits | Meaning | Confidence |
|---|---|---|
| 134 + 6·GPC + TPC (134–169) | TPC disabled (`STATUS_OPT_TPC_GPC`, `0x021c38 + 4·gpc`) | very high |
| 220 + 2·FBP + LTC (220–231) | L2 slice disabled (`STATUS_OPT_ROP_L2_FBP`, `0x021d70 + 4·fbp`) | high |
| 236 + i (236–247) | bit i of `0x021c00`; 2 bits per FBP, both set whichever LTC is cut | medium-high (only FBP4/5 seen) |
| 50 + FBP (50–55) | whole FBP (memory block) disabled | high (T10: FBP 0, 1, 2, 3) |
| 66 + FBP (66–71) | FBIO (memory IO of that block) disabled | high (T10: FBP 0, 1, 2, 3) |
| 82 + GPC (82–87) | whole GPC disabled | high (T10: GPC 1, 5) |
| 170 + 3·GPC + i (170–187) | 3 bits per disabled GPC, most likely its 3 PES units | medium |
| 212 + FBP (212–217) | set for each whole disabled FBP; meaning unknown | medium |
| 45 | set on both T10s, on no 2080 Ti or Quadro; meaning unknown | low |

The FBP, FBIO and GPC fields each start at offset 2 of three consecutive 16-bit blocks (3, 4, 5). With all fields above, the map explains **every chain-1 bit on all 8 dies**. On the 2080 Ti only the L2 slice and the `0x021c00` field are set: the FBP itself and its memory IO stay enabled.

## Fuse array facts (identical structure on all 8 dies)

- **256 rows × 32 bit.** FUSEADDR wraps at 256.
- **Rows 0–39:** stored as identical pairs (row 2k = row 2k+1).
- **Rows 42–95:** per-die data (ID / calibration / key-like). Not published.
- **Rows 96–136:** FF records in the GA100 format (chain = bits 0–4, bit 5 = 0, block = bits 6–15, value = bits 16–31). Chains 1 and 2, no (chain, block) repeated within a die.
- **Rows 137–176:** blank on the 2080 Tis (the T10s and the Quadro have their FF records end at rows 130–144).
- **Rows 177–252:** (header, data) pairs that look like register writes. Header low 6 bits are `0x3d`. Identical on all 2080 Tis; the T10s and the Quadro have the same list minus one 8-word group (see below).
- **Burn lock:** identical on all eight dies: `FUSEWDATA_PLM = 0xffffff8f` (host cannot write burn data) and `WDATA_WR_SECURE = 1`.

## GeForce vs. professional cards (outside chain 1)

Differences that are identical on all five 2080 Tis but different on the Quadro RTX 6000 (and the T10s). Most likely product features rather than the memory channel:

- **Rows 6/7:** `0x04a00007` on GeForce, `0x24a80007` on Quadro and T10 (bits 19 and 29).
- **Chain 2, blocks 79 and 80:** block 79 `0x0040` exists only on GeForce; block 80 has one extra bit (`0x4a20` vs `0x4a00`).
- **Chain 2, blocks 27 and 28:** low nibble 1 on GeForce, `c` on the Quadro, `d` on the T10.
- **Register-write list (rows 177–252):** GeForce has one extra 8-word group (`012243fd 00139000 01226bfd 0001c000 01224bfd fc000fff 012263fd 00000001`).
- **Registers `0x021200`, `0x021228`, `0x021510`, `0x022400`:** set only on the professional cards. Probably professional features such as ECC: nvidia-smi reports ECC as "Disabled" (supported) on the Quadro and T10 but "N/A" on the 2080 Ti.
- **The PCI device ID comes from the fuses:** register `0x0214d8` reads `0x1e04` / `0x1e30` / `0x1e37`.

A **Titan RTX** dump would tell GeForce-brand bits apart from professional-feature bits.

## Observations (lower confidence)

- **All four MSI dies have their L2 cut in FBP4,** with LTC0 vs LTC1 varying, and all have **GPC0 TPC0** disabled. That would be a ~0.5 % coincidence if cuts were placed uniformly at random. It suggests a default cut position combined with factory test results.
- **Row 38 bit 0** is set only on the dies cut at FBP4 LTC0. It could be a separate factory test marker. Too few dies to tell.

## Contributors

Thank you to everyone who shares their data:

| Who | Card(s) | What it showed |
|---|---|---|
| **[hashms0a](https://github.com/hashms0a)** ([#2](https://github.com/lx52534/tu102-fuse-map/issues/2)) | Quadro RTX 6000 | The first full-chip reference: confirmed where the 12th channel is cut |
| **[pro100vald](https://github.com/pro100vald)** ([#3](https://github.com/lx52534/tu102-fuse-map/issues/3)) | 2× Tesla T10 16 GB | Whole memory blocks and GPCs switched off: 5 new fuse fields, plus notes on which memory pads are empty |
| lx52534 (project author) | 4× MSI RTX 2080 Ti, 1× ZOTAC RTX 2080 Ti | The starting map |

*Your name could be next.*
