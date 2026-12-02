# tu102-fuse-map: help unlock the RTX 2080 Ti's 12th memory chip

**The goal:** every RTX 2080 Ti has room for 12 memory chips but ships with 11. One memory channel and some compute units are switched off at the factory, inside the GPU chip, by fuses. I want to find out whether that 12th chip position, and the other switched-off parts, can be brought back.

This project was inspired by [Kate's A100 unlock](https://blog.kate.land/posts/using-voltage-glitching-to-unlock-the-a100/). On the A100, the same kind of fuses were mapped and switched-off memory was brought back.

**How you can help:** read the fuses of your TU102 card and send me one small file. More cards means a better chance of finding which fuses matter. Any help is genuinely appreciated, and everyone who contributes gets credited.

## Which cards?

All of these have the TU102 chip, and the tool supports all of them.

**1. Most wanted: the full chip.** Everything switched on: all 72 SMs and all 12 memory channels (12 memory chips). This is the reference I compare the 2080 Ti against.

| Card | Memory | Why |
|---|---|---|
| **Quadro RTX 8000** (also the passive server version) | 48 GB | full chip |
| **Quadro RTX 6000** (also the passive server version) | 24 GB | full chip, 12 × 2 GB: the exact layout of a 24 GB 2080 Ti |
| **Titan RTX** | 24 GB | full chip |
| **Tesla T40** | 24 GB | full chip (rare server card) |
| **RTX 2080 Ti / 2080 Ti SUPER engineering sample with 12 GB** | 12 GB | a 2080 Ti board with all 12 memory chips: the best possible reference |

**2. Very useful: cut in a different way.** The CMP 50HX and Tesla T10 have whole memory blocks (2 chips each) switched off instead of a single channel, and my own cards can't show how that is recorded. Engineering samples are often cut in unusual ways.

| Card | Memory |
|---|---|
| **CMP 50HX** | 10 GB, 320-bit (1 block off) |
| **Tesla T10 16 GB** (in cloud servers also called GRID RTX T10) | 16 GB, 256-bit (2 blocks off) |
| **any other 2080 Ti engineering sample** | |

**3. Always welcome: any RTX 2080 Ti.** Any brand, stock 11 GB or modded 22 GB. Every chip has its switched-off parts in slightly different places, so every card adds to the map and to the statistics.

**Not TU102, so the tool won't touch them:** RTX 2080 / 2080 SUPER / 2070 SUPER, RTX 2070 / 2060, GTX 16xx, Quadro RTX 5000 / 4000, Tesla T4, and all RTX 30, 40 and 50 cards. Having one of them in the same PC is fine: the tool only reads the TU102 cards.

**Not sure what you have?** Just run it. The tool recognises the chip itself and tells you. Engineering samples often show up as "Graphics Device" or "Engineering Sample". If the tool says "no TU102" but you think your card is one, please open an issue. I'd love to hear about it.

> Switching parts off is completely normal; it's how every GPU model is made and sold. Your card is fine. We only read how it was configured.

## How to help (pick one)

- **Windows or any PC: USB stick.** Download one file, write it to a USB stick (256 MB or larger; it will be erased) with Rufus, and boot from it. It runs by itself, and nothing is installed on your PC. **→ [HOW_TO.md, part A](HOW_TO.md#a-usb-stick-any-pc-recommended-for-windows-users)**
- **Linux:** two copy-paste lines. **→ [HOW_TO.md, part B](HOW_TO.md#b-linux-2-lines)**

Either way you get **one file, `SEND_THIS_FILE.txt`**. Post it as a [GitHub issue](https://github.com/lx52534/tu102-fuse-map/issues/new/choose) or in the thread where you found this.

## What the tool does, in plain words

1. It finds the NVIDIA cards in your PC. Cards that aren't TU102 are recognised by their PCI ID and not touched at all. If there is no TU102 card, it just says so and stops without installing or changing anything.
2. It **reads** the card's factory configuration: its fuses and a few status registers.
3. It writes a short report: card model, memory size, which parts are switched off, and the fuse data.
4. It removes the parts that are unique to your chip, a bit like a serial number.

## Is it safe?

- **It only reads.** Changing fuses is impossible with this tool. It never touches the register that would be needed for that, and it checks its own compiled code before running to prove it.
- **Nothing on your disks is touched.** The USB stick only writes its result to itself.
- **Turning the PC off in the middle is harmless.** You just wouldn't get a file.
- **It's open source and small.** Everything is in this repo, and [TECHNICAL.md](TECHNICAL.md) explains every detail.

## What I found so far

12 dies so far, details in [results/RESULTS.md](results/RESULTS.md):

- **The 2080 Ti stores its switched-off parts in the same kind of fuse records as the A100.**
- **I've mapped where they are recorded.** I built the map from 2 of my cards, and it then predicted every new 2080 Ti exactly (three separate tests so far).
- **First full-chip reference: a Quadro RTX 6000, thanks to [hashms0a](https://github.com/hashms0a).** It confirmed that the 2080 Ti's 12th memory channel is switched off by **exactly two fuse records**, and the full chip has neither of them.
- **Two Tesla T10s, thanks to [pro100vald](https://github.com/pro100vald),** showed how whole memory blocks and GPCs are switched off.
- **Two Titan RTXs and two Zotac 2080 Tis, thanks to [shrisha108](https://github.com/shrisha108).** The Titans split the differences into GeForce-family bits, 2080 Ti-only bits and professional-only bits (most likely ECC). The Zotacs were cut in a spot never seen before, and the map still predicted them exactly. The map now explains every fuse bit on all 12 dies.
- **Still wanted:** a **12 GB 2080 Ti engineering sample**, a **Quadro RTX 8000**, and 2080 Tis from **other brands** (EVGA, ASUS, Gigabyte…) to see where else the 12th channel gets cut.

**Honest note:** this is research, not a ready unlock. Even with a perfect map, there is still a hardware lock to understand. I will publish whatever comes out, including a "no".

## Thank you

This project only works because people are willing to share. Any help counts, and I'm grateful for all of it:

- sending a fuse file from your card;
- testing the stick or script on an unusual setup;
- reviewing the code;
- just passing this on to someone who owns a card from list 1 (Quadro RTX 8000/6000, Titan RTX, Tesla T40 or a 12 GB 2080 Ti engineering sample).

Everyone who contributes will be credited in the results and in any write-up. You choose how: your GitHub name, a nickname, or anonymously. You're not only helping me; you're helping the whole community understand what these cards can really do.

If anything doesn't work for you, open an issue and I'll help you sort it out.

---
Credits: Kate and the researchers behind the A100 fuse mapping. Analysis and code were developed with the help of an AI assistant (Claude). License: GPL-2.0.
