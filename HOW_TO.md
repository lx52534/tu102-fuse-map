# How to read your TU102 fuses (about 10 minutes)

There are two ways. Both give you **one file to send: `SEND_THIS_FILE.txt`**.

- **A. USB stick:** any PC, nothing installed. Best if you use Windows.
- **B. Linux:** two copy-paste lines.

---

## A. USB stick (any PC, recommended for Windows users)

**You need:**
- **a USB stick of at least 256 MB.** Any size above that is fine (1, 8, 32, 64 GB...), and USB 2.0 is enough. **Everything on it will be erased**, so copy off anything you want to keep first.
- **Rufus** (free, https://rufus.ie).

> After writing, Windows shows the stick as only about **120 MB**, even if it's a 32 GB stick. That's normal: the image is 121 MB and the rest of the stick is simply left unused. When you're done, you can get the full size back by formatting the stick again (for example with Rufus, or *Disk Management* in Windows).

1. **Download** [`tu102-fuse-usb.img.xz`](https://github.com/lx52534/tu102-fuse-map/raw/main/download/tu102-fuse-usb.img.xz) (about 26 MB). It's in the [`download`](https://github.com/lx52534/tu102-fuse-map/tree/main/download) folder, together with its checksums (`SHA256SUMS`).
2. **Write it to the stick:**
   - Open Rufus, select your USB stick, and click **SELECT** to pick the downloaded file.
   - Click **START**. If Rufus asks about the write mode, choose **DD Image mode**.
3. **Turn Secure Boot off.** Restart the PC and enter the BIOS/UEFI setup (usually **Del** or **F2** during start-up). Find **Secure Boot** (in the *Boot* or *Security* tab), set it to **Disabled**, then save and exit. *You can switch it back on afterwards.*
4. **Boot from the stick.** During start-up, press the boot-menu key (usually **F8**, **F11** or **F12**) and choose the USB stick.
5. **Wait.** The stick shows what it will do, waits 15 seconds (press any key if you want to cancel), reads the GPU(s), and saves the result. This takes less than a minute.
6. **When it says DONE,** press a key and the PC switches off. Start Windows normally.
7. **Send the file.** Plug the stick into your PC and open it. Send the file
   **`tu102_fuse_results\SEND_THIS_FILE.txt`**.

Notes:

- **Nothing on your disks is touched.** Only the stick is written to.
- **Turning the PC off at any moment is harmless.** You'd just get no file.
- **Optional:** turn Secure Boot back on in the BIOS afterwards.

<details>
<summary>No Rufus? Use balenaEtcher, or copy files instead</summary>

- **balenaEtcher** (https://etcher.balena.io): choose *Flash from file*, pick `tu102-fuse-usb.img.xz`, pick your stick, then *Flash*.
- **Copy method:** format the stick as **FAT32**, then unzip [`tu102-fuse-usb-files.zip`](https://github.com/lx52534/tu102-fuse-map/raw/main/download/tu102-fuse-usb-files.zip) onto it. The `EFI` folder and `TU102FUSE.ID` must be at the top level of the stick.
</details>

---

## B. Linux (2 lines)

Close any program that uses the GPU for compute (AI, mining, rendering). A desktop on it is fine. Then open a terminal:

```bash
curl -fLO https://raw.githubusercontent.com/lx52534/tu102-fuse-map/main/tu102_fuse_dump.sh || wget https://raw.githubusercontent.com/lx52534/tu102-fuse-map/main/tu102_fuse_dump.sh
sudo bash tu102_fuse_dump.sh
```

- The first line downloads the script with `curl` (or `wget` if you don't have `curl`). If you have neither, install one first: `sudo apt install curl` on Ubuntu/Debian, `sudo dnf install curl` on Fedora.
- **Answer `y` when it asks.** It installs build tools if they are missing.
- **The file to send is `~/tu102_fuse_results/SEND_THIS_FILE.txt`.**
- **Secure Boot:** if it is on and your PC uses the NVIDIA driver, the script can usually sign its module with the key your system already trusts, and it asks first. Otherwise it tells you to turn Secure Boot off.
- **Mining OS such as HiveOS:** it may lack the needed tools. Use part A instead.

---

## Where to send it

- **GitHub:** https://github.com/lx52534/tu102-fuse-map/issues/new/choose (drag the file in)
- **or** the Reddit / Discord thread where you found this

Just attach the file; it already contains your card's details. If you like, say how you'd want to be credited (GitHub name, nickname, or anonymous).

Thank you, every file really helps.

## What is in the file

Both the stick and the script show this before they start, too.

- **Card details:** model, board maker, memory size, ECC mode, PCIe link. On Linux it also includes the VBIOS version and the driver/kernel version.
- **Factory configuration:** which parts are switched off, the status registers, and the fuse data.
- **Removed:** the rows that are unique to your chip (like a serial number). Only a short checksum stays, so duplicates can be spotted.
- **Not included:** no serial number, computer name, user name, IP address, or anything about your files or other hardware.

The `private` folder next to it holds the full, unredacted data. Keep it to yourself.

## If something goes wrong

| You see | What to do |
|---|---|
| The PC doesn't boot from the stick | Check that Secure Boot is **off** and that you picked the stick in the boot menu (often shown as "UEFI: <stick name>"). |
| `Could not find the stick's data partition` | It still runs, but the result is only shown on screen. Take a photo and send that. |
| `No NVIDIA GPU was found` | A list of devices is saved on the stick. Please send it; it helps fix detection. |
| `No TU102 GPU was found` | Your NVIDIA card has a different chip, so there is nothing to send. Thank you for trying! If you think it **is** a TU102 (for example an engineering sample), please open an issue. |
| The stick now shows only ~120 MB | Normal, see the note in part A. Format it again to get the full size back. |
| `fuse write-lock is DIFFERENT` | **Rare and very valuable!** The status is saved anyway. Press **Y** to also read the fuses (still read-only). |
| Linux: `Secure Boot is ON` / `kernel lockdown` | Your PC has no enrolled driver-signing key the script can use. Turn Secure Boot off (step A3) and run again, or use the USB stick. |
| Linux: `these programs are using this GPU` | Desktop apps and browsers are fine, so answer `y`. Close heavy AI/mining jobs first. |
| Linux: `kernel headers ... missing` | Run `sudo apt update && sudo apt upgrade`, reboot, and try again. |
| anything else | Send the last lines on the screen (a photo is fine). They contain no fuse data. |

## Why is there no Windows program?

Windows only allows this kind of hardware access through special signed drivers. The old universal driver that tools used (WinRing0) is now **blocked by Windows Defender** as unsafe. The new safe alternative (PawnIO) only runs modules approved by its author. A Windows version may come later. Until then, the USB stick does the same job without installing anything.
