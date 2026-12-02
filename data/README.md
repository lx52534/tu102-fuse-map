# Open dataset

Every `SEND_THIS_FILE.txt` shared with the project, exactly as it was sent. These are the SHARE versions: rows unique to a chip (8–15, 42–95) and per-die registers are already removed.

| File | Card(s) | From |
|---|---|---|
| `community/issue2_quadro_rtx_6000_hashms0a.txt` | Quadro RTX 6000 | [hashms0a](https://github.com/hashms0a), issue #2 |
| `community/issue3_tesla_t10_x2_pro100vald.txt` | 2× Tesla T10 16 GB | [pro100vald](https://github.com/pro100vald), issue #3 |
| `community/issue4_titan_rtx_x2_shrisha108.txt` | 2× Titan RTX | [shrisha108](https://github.com/shrisha108), issue #4 |
| `community/issue4_rtx2080ti_zotac_x2_shrisha108.txt` | 2× Zotac RTX 2080 Ti | [shrisha108](https://github.com/shrisha108), issue #4 |
| `community/lx52534_msi_rtx2080ti_x4.txt` | 4× MSI RTX 2080 Ti | project author |

To summarise them: `python3 tools/aggregate.py data/community/*.txt`
