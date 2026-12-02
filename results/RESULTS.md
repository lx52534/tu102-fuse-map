# Results so far (12 dies: 7× RTX 2080 Ti, 2× Titan RTX, 2× Tesla T10, 1× Quadro RTX 6000)

Per-die unique rows (8–15, 42–95) are not published.

## Floorsweep vs. FF chain-1 bits

| Card | Disabled GPC / FBP | Disabled TPCs | Disabled L2 slice | `0x021c00` | Chain-1 bits found | Map check |
|---|---|---|---|---|---|---|
| **Quadro RTX 6000** (full chip) | none | none | none | `0x000` | *none* | MATCH |
| **Titan RTX #1** (full chip) | none | none | none | `0x000` | *none* | MATCH |
| **Titan RTX #2** (full chip) | none | none | none | `0x000` | *none* | MATCH |
| Tesla T10 16 GB #1 | GPC1 / FBP2, FBP3 | all of GPC1, GPC3 TPC0, GPC4 TPC5 | FBP2, FBP3 (both LTCs) | `0x000` | 23 bits | MATCH (+ new fields) |
| Tesla T10 16 GB #2 | GPC5 / FBP0, FBP1 | all of GPC5, GPC0 TPC0, GPC1 TPC0 | FBP0, FBP1 (both LTCs) | `0x000` | 23 bits | MATCH (+ new fields) |
| ZOTAC RTX 2080 Ti (author) | none | GPC0 TPC3, GPC1 TPC0 | FBP5 LTC0 | `0xc00` | 137, 140, 230, 246, 247 | MATCH |
| Zotac RTX 2080 Ti #2 | none | GPC0 TPC0, GPC4 TPC4 | FBP5 LTC1 | `0xc00` | 134, 162, 231, 246, 247 | MATCH |
| Zotac RTX 2080 Ti #3 | none | GPC0 TPC0, GPC1 TPC0 | FBP5 LTC1 | `0xc00` | 134, 140, 231, 246, 247 | MATCH |
| MSI RTX 2080 Ti #1 | none | GPC0 TPC0, GPC1 TPC0 | FBP4 LTC0 | `0x300` | 134, 140, 228, 244, 245 | MATCH |
| MSI RTX 2080 Ti #2 | none | GPC0 TPC0, GPC1 TPC0 | FBP4 LTC1 | `0x300` | 134, 140, 229, 244, 245 | MATCH |
| MSI RTX 2080 Ti #3 | none | GPC0 TPC0, GPC3 TPC4 | FBP4 LTC0 | `0x300` | 134, 156, 228, 244, 245 | MATCH |
| MSI RTX 2080 Ti #4 | none | GPC0 TPC0, GPC5 TPC2 | FBP4 LTC1 | `0x300` | 134, 166, 229, 244, 245 | MATCH |

The hypothesis was built from the first two dies. It was then tested **out of sample** three times:

- **MSI #1, #2 and #4:** 15/15 predicted bits matched. Two of them were bit positions never seen before: 229 (LTC1) and 166 (GPC5 TPC2).
- **Two Tesla T10s (a different model):** the TPC and L2 fields predicted all of their TPC and L2 bits. Their extra bits revealed the fields for whole GPCs and whole memory blocks (see the map below).
- **The two Zotacs from issue #4:** 10/10 predicted bits matched. Two of them were new: 231 (FBP5 LTC1) and 162 (GPC4 TPC4).

No 2080 Ti has any chain-1 bit outside the three fields. The Quadro RTX 6000 and both Titan RTXs have **no chain-1 records at all**, exactly as the map predicts for a full chip.

## Key finding: where the 2080 Ti's 12th memory channel is switched off

On every 2080 Ti, the cut that leaves 11 of 12 L2 slices lives in **exactly two 16-bit chain-1 records**:

| | chain 1, block 14 (L2 slice disabled) | chain 1, block 15 (`0x021c00` field, 2 bits per FBP) |
|---|---|---|
| MSI ×4 (cut in FBP4) | `0x0010` (LTC0) or `0x0020` (LTC1) | `0x0030` |
| Zotac ×3 (cut in FBP5) | `0x0040` (LTC0) or `0x0080` (LTC1) | `0x00c0` |
| **Quadro RTX 6000, Titan RTX ×2 (full chips)** | **no record** | **no record** |

On the A100, [Kate's write-up](https://blog.kate.land/posts/using-voltage-glitching-to-unlock-the-a100/) describes that a later FF record replaces the earlier 16-bit block ("the later record wins"). TU102 uses the same record format, so two new records could in principle clear this cut in the fuse logic, and there are 40 blank rows (137–176) to hold them. **None of this is tested.** Burning is locked (the same production lock on all 12 dies). It is also irreversible and die-specific. The memory side would still need the 12th chip, and it is unknown whether the switched-off slice on a given die is defective.

Independent support that the channel is off inside the chip, not just unpopulated: in a [44 GB mod](https://www.tomshardware.com/news/geforce-rtx-2080-ti-gets-44gb-vram-through-user-mod) someone soldered chips onto all 24 memory pads of a 2080 Ti, and only 22 were detected.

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
| 45 | set on both T10s, on no other die; meaning unknown | low |

The FBP, FBIO and GPC fields each start at offset 2 of three consecutive 16-bit blocks (3, 4, 5). With all the fields above, the map explains **every chain-1 bit on all 12 dies**. On the 2080 Ti only the L2 slice and the `0x021c00` field are set: the FBP itself and its memory IO stay enabled.

## Fuse array facts (identical structure on all 12 dies)

- **256 rows × 32 bit.** FUSEADDR wraps at 256.
- **Rows 0–39:** stored as identical pairs (row 2k = row 2k+1).
- **Rows 42–95:** per-die data (ID / calibration / key-like). Not published.
- **Rows 96–136:** FF records in the GA100 format (chain = bits 0–4, bit 5 = 0, block = bits 6–15, value = bits 16–31). Chains 1 and 2, no (chain, block) repeated within a die.
- **Rows 137–176:** blank on the 2080 Tis (the other dies have their FF records end at rows 130–144).
- **Rows 177–252:** (header, data) pairs that look like register writes. Header low 6 bits are `0x3d`. Identical on all 2080 Tis and both Titans. The T10s and the Quadro have the same list minus one 8-word group (see below).
- **Burn lock:** identical on all twelve dies: `FUSEWDATA_PLM = 0xffffff8f` (host cannot write burn data) and `WDATA_WR_SECURE = 1`.

## GeForce vs. Titan vs. professional cards (outside chain 1)

The two Titan RTXs (issue #4) split the differences into three groups:

| Fuse / register | RTX 2080 Ti | Titan RTX | Quadro RTX 6000 | Tesla T10 | Reading |
|---|---|---|---|---|---|
| Rows 6/7 | `04a00007` | `04a00007` | `24a80007` | `24a80007` | **GeForce family** (bits 19, 29 differ) |
| Register-write list: extra 8-word group `012243fd 00139000 01226bfd 0001c000 01224bfd fc000fff 012263fd 00000001` | yes | yes | no | no | **GeForce family** |
| Registers `0x021200`, `0x021228`, `0x021510`, `0x022400` | 0 | 0 | set | set | **professional only**, most likely ECC (nvidia-smi: ECC "N/A" on 2080 Ti and Titan, "Disabled" (= supported) on Quadro and T10) |
| Register `0x021050` | `00ff00b1` | `00ff00b1` | `00ff00b9` | `00ff00b9` | professional only (bit 3) |
| Chain 2, block 79 | `0x0040` | no record | no record | no record | **2080 Ti only** |
| Chain 2, block 80 | `0x4a20` | `0x4a00` | `0x4a00` | `0x4a00` | **2080 Ti only** (bit 0x20) |
| Register `0x022470` | `0x9` | 0 | 0 | `0x3f` | set on the cut-down models only; meaning unknown |
| Chain 2, blocks 27 and 28, low nibble | 1 | 0 | `c` | `d` | looks like a **model code** |
| Row 41 | 0 | `0x400` | 0 | 0 | Titan only |
| Register `0x0214d8` (PCI device ID, from the fuses) | `0x1e04` | `0x1e02` | `0x1e30` | `0x1e37` | `0x02156c` = this + `0x40` |
| Register `0x021520` | `16480000` | `16480000` | `16480000` | `06600000` | T10 only |

**Hypothesis (low confidence, correlation only):** chain-2 blocks 79/80 together with `0x022470 = 0x9` are the records that set a 2080 Ti apart from a Titan outside chain 1. One known difference between the two products is half-rate FP32-accumulate tensor math on the 2080 Ti. Nothing here proves that link.

## VBIOS (checked 2026-12-02)

- **The VBIOS does not decide 11 vs 12 memory channels, nor which one is off.** A 12 GB engineering-sample VBIOS (which ran 12 channels) differs from normal 11 GB 2080 Ti VBIOS files only in version, PCI ID and board-SKU tables. An 11 GB EVGA VBIOS of the same board SKU has the same values at every one of those places. The memory tables compared are indexed by memory strap (memory type), not by channel. So after a fuse change, the stock VBIOS would most likely work. (It is signed, so this matters.)
- **NVLink on the T10 is disabled in its VBIOS** (`link_disable_mask = 0x3` in the NVLink config block of the BIT 'I' token); the 2080 Ti and Titan have 0.
- The 2080 Ti, Titan RTX and T10 share the PG150 board family (2080 Ti reference SKU 30, EVGA SKU 31/32, MSI SKU 32, Titan SKU 0, T10 SKU 215/220).

## Observations (lower confidence)

- **All seven dumped 2080 Tis have their L2 cut in FBP4 (the four MSI) or FBP5 (the three Zotac).** On the reference board these are the two top-row memory partitions. GPC0 TPC0 is disabled on 6 of the 7. This suggests a default cut position combined with factory test results. A 2080 Ti from another brand (EVGA, ASUS, Gigabyte…) would show whether other positions exist.
- **Corrected:** an earlier version of this page said row 38 bit 0 is set only on dies cut at FBP4 LTC0. The new dies disprove that: it is also set on both Titans (no cut), both Zotac FBP5 LTC1 dies and both T10s. It does not follow the cut position.

## Contributors

Thank you to everyone who shares their data:

| Who | Card(s) | What it showed |
|---|---|---|
| **[hashms0a](https://github.com/hashms0a)** ([#2](https://github.com/lx52534/tu102-fuse-map/issues/2)) | Quadro RTX 6000 | The first full-chip reference: confirmed where the 12th channel is cut |
| **[pro100vald](https://github.com/pro100vald)** ([#3](https://github.com/lx52534/tu102-fuse-map/issues/3)) | 2× Tesla T10 16 GB | Whole memory blocks and GPCs switched off: 5 new fuse fields, plus notes on which memory pads are empty |
| **[shrisha108](https://github.com/shrisha108)** ([#4](https://github.com/lx52534/tu102-fuse-map/issues/4)) | 2× Titan RTX, 2× Zotac RTX 2080 Ti | The Titan reference that separates GeForce-family, 2080 Ti-only and professional fuse bits; a third out-of-sample test of the map; and a bug report that improved the self-check |
| u/schaka (Reddit) | – | Reviewed the code |
| lx52534 (project author) | 4× MSI RTX 2080 Ti, 1× ZOTAC RTX 2080 Ti | The starting map |

*Your name could be next.*
