# tu102-fuse-map: help unlock the RTX 2080 Ti's 12th memory chip

**The goal:** every RTX 2080 Ti has room for 12 memory chips but ships with 11. One memory channel and some compute units are switched off at the factory, inside the GPU chip, by fuses. I want to find out whether that 12th chip position, and the other switched-off parts, can be brought back.

This project was inspired by [Kate's A100 unlock](https://blog.kate.land/posts/using-voltage-glitching-to-unlock-the-a100/). On the A100, the same kind of fuses were mapped and switched-off memory was brought back.

**How you can help:** read the fuses of your TU102 card and send me one small file. More cards means a better chance of finding which fuses matter. Any help is genuinely appreciated, and everyone who contributes gets credited.

## Which cards?

**Most useful:** these are the same TU102 chip with everything switched on, the reference to compare against:

- Quadro RTX 8000 (full chip, 12 channels, ECC, 48 GB)
- Quadro RTX 6000 (full chip, 12 × 2 GB, the exact layout of a 24 GB 2080 Ti)
- Titan RTX (full chip, 12 × 2 GB)

**Also very welcome:** any other TU102 card, such as an RTX 2080 Ti (any brand, stock or modded), CMP 50HX, Tesla/GRID TU102, or an engineering sample. They have parts switched off in different places, and every card makes the map better. Everything goes into an open dataset that anyone can use for their own research.

> Switching parts off is completely normal; it's how every GPU model is made and sold. Your card is fine. We only read how it was configured.

## How to help (pick one)

- **Windows or any PC: USB stick.** Download one file, write it to a USB stick with Rufus, and boot from it. It runs by itself, and nothing is installed on your PC. **→ [HOW_TO.md, part A](HOW_TO.md#a-usb-stick-any-pc-recommended-for-windows-users)**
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

From my own 5 RTX 2080 Ti cards, details in [results/RESULTS.md](results/RESULTS.md):

- **The 2080 Ti stores its switched-off parts in the same kind of fuse records as the A100.**
- **I've mapped where they are recorded.** I built the map from 2 cards, and it then predicted the other 3 cards exactly.
- **Still missing:** a full-chip reference (Quadro RTX 8000/6000) to compare against, and more cards.

**Honest note:** this is research, not a ready unlock. Even with a perfect map, there is still a hardware lock to understand. I will publish whatever comes out, including a "no".

## Thank you

This project only works because people are willing to share. Any help counts, and I'm grateful for all of it:

- sending a fuse file from your card;
- testing the stick or script on an unusual setup;
- reviewing the code;
- just passing this on to someone who owns a Quadro RTX 8000/6000 or Titan RTX.

Everyone who contributes will be credited in the results and in any write-up. You choose how: your GitHub name, a nickname, or anonymously. You're not only helping me; you're helping the whole community understand what these cards can really do.

If anything doesn't work for you, open an issue and I'll help you sort it out.

---
Credits: Kate and the researchers behind the A100 fuse mapping. Analysis and code were developed with the help of an AI assistant (Claude). License: GPL-2.0.
