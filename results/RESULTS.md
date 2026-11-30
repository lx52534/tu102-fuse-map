# Results so far (5 dies, all RTX 2080 Ti / TU102)

Per-die unique rows (8–15, 42–95) are not published.

## Floorsweep vs. FF chain-1 bits

| Card | Disabled TPCs | Disabled L2 slice | `0x021c00` | Chain-1 bits found | Map check |
|---|---|---|---|---|---|
| ZOTAC RTX 2080 Ti (stock) | GPC0 TPC3, GPC1 TPC0 | FBP5 LTC0 | `0xc00` | 137, 140, 230, 246, 247 | MATCH |
| MSI RTX 2080 Ti #1 | GPC0 TPC0, GPC1 TPC0 | FBP4 LTC0 | `0x300` | 134, 140, 228, 244, 245 | MATCH |
| MSI RTX 2080 Ti #2 | GPC0 TPC0, GPC1 TPC0 | FBP4 LTC1 | `0x300` | 134, 140, 229, 244, 245 | MATCH |
| MSI RTX 2080 Ti #3 | GPC0 TPC0, GPC3 TPC4 | FBP4 LTC0 | `0x300` | 134, 156, 228, 244, 245 | MATCH |
| MSI RTX 2080 Ti #4 | GPC0 TPC0, GPC5 TPC2 | FBP4 LTC1 | `0x300` | 134, 166, 229, 244, 245 | MATCH |

The hypothesis was built from the first two dies. It was then tested **out of sample** on MSI #1, #2 and #4, and 15/15 predicted bits matched. That test included two bit positions never seen before: 229 (LTC1) and 166 (GPC5 TPC2). No die has any chain-1 bit outside the three fields.

## Working map (FF chain 1 treated as one bit string, block N = bits 16·N … 16·N+15)

| Chain-1 bits | Meaning | Confidence |
|---|---|---|
| 134 + 6·GPC + TPC (134–169) | TPC disabled (`STATUS_OPT_TPC_GPC`, `0x021c38 + 4·gpc`) | very high |
| 220 + 2·FBP + LTC (220–231) | L2 slice disabled (`STATUS_OPT_ROP_L2_FBP`, `0x021d70 + 4·fbp`) | high |
| 236 + i (236–247) | bit i of `0x021c00`; 2 bits per FBP, both set whichever LTC is cut | medium-high (only FBP4/5 seen) |

## Fuse array facts (identical structure on all 5 dies)

- **256 rows × 32 bit.** FUSEADDR wraps at 256.
- **Rows 0–39:** stored as identical pairs (row 2k = row 2k+1).
- **Rows 42–95:** per-die data (ID / calibration / key-like). Not published.
- **Rows 96–136:** FF records in the GA100 format (chain = bits 0–4, bit 5 = 0, block = bits 6–15, value = bits 16–31). Chains 1 and 2, no (chain, block) repeated within a die.
- **Rows 137–176:** blank on all five dies.
- **Rows 177–252:** (header, data) pairs that look like register writes. Header low 6 bits are `0x3d`. Identical on all five dies.
- **Burn lock:** identical on all five dies: `FUSEWDATA_PLM = 0xffffff8f` (host cannot write burn data) and `WDATA_WR_SECURE = 1`.

## Observations (lower confidence)

- **All four MSI dies have their L2 cut in FBP4,** with LTC0 vs LTC1 varying, and all have **GPC0 TPC0** disabled. That would be a ~0.5 % coincidence if cuts were placed uniformly at random. It suggests a default cut position combined with factory test results.
- **Row 38 bit 0** is set only on the dies cut at FBP4 LTC0. It could be a separate factory test marker. Too few dies to tell.

## Contributors

Thank you to everyone who shares their data:

- lx52534: 4× MSI RTX 2080 Ti, 1× ZOTAC RTX 2080 Ti (project author)
- *your name here*
