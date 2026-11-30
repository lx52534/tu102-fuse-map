#!/usr/bin/env bash
# tools/build_usb.sh - build the bootable USB stick image from Ubuntu 24.04 packages.
# Run as root on Ubuntu 24.04 (x86_64). Output in build/: tu102-fuse-usb.img(.xz) for Rufus /
# balenaEtcher, tu102-fuse-usb-files.zip (copy-to-stick alternative), SHA256SUMS.
# The stick contains: Ubuntu's kernel, busybox, Python, and the SAME tu102_fuse_read.c
# and analyze.py as tu102_fuse_dump.sh. Nothing else.
set -euo pipefail
cd "$(dirname "$0")/.."
REPO="$PWD"
KVER="${KVER:-6.8.0-151-generic}"
KPKG="${KVER%-generic}"
B="$REPO/build"; W="$B/work"; R="$W/rootfs"
rm -rf "$W"; mkdir -p "$W/debs" "$R"
VERSION="$(grep -m1 '^VERSION=' tools/head.sh | cut -d= -f2)"

echo "== packages"
apt-get install -y -qq dosfstools mtools zstd xz-utils fdisk systemd-ukify zip kmod cpio binutils "linux-headers-$KVER" >/dev/null
( cd "$W/debs" && apt-get download -qq "linux-image-$KVER" "linux-modules-$KVER" busybox-static systemd-boot-efi pci.ids )
for d in "$W"/debs/*.deb; do dpkg-deb -x "$d" "$W/x"; done
X="$W/x"; MODDIR="$X/lib/modules/$KVER"
depmod -b "$X" "$KVER"

echo "== build tu102_fuse_read.ko for $KVER"
mkdir -p "$W/mod" && cp tu102_fuse_read.c Makefile "$W/mod/"
make -s -C "$W/mod" KDIR="/usr/src/linux-headers-$KVER" 2>&1 | grep -v "compiler differs\|kernel was built\|You are using" || true
test -f "$W/mod/tu102_fuse_read.ko"
n=$(objdump -dr "$W/mod/tu102_fuse_read.ko" | grep -c "iowrite32\|pci_write_config_word")
[ "$n" = 5 ] || { echo "unexpected write sites: $n"; exit 1; }

echo "== rootfs"
mkdir -p "$R"/{bin,usr/bin,dev,proc,sys,tmp,mnt,etc,opt/tu102,lib/modules}
cp "$X/usr/bin/busybox" "$R/bin/busybox"
cp usb/init "$R/init"; chmod +x "$R/init"
echo "v$VERSION" > "$R/etc/tu102-version"
cp "$W/mod/tu102_fuse_read.ko" analyze.py "$R/opt/tu102/"
cp "$X/usr/share/misc/pci.ids" "$R/opt/tu102/pci.ids"
# kernel modules for USB storage, USB keyboards and FAT charsets (+ dependencies, in load order)
want="xhci-pci usb-storage uas usbhid hid-generic nls_iso8859-1"
python3 - "$MODDIR" $want > "$W/modlist" <<'PY'
import sys, os
moddir, want = sys.argv[1], sys.argv[2:]
dep = {}
for line in open(os.path.join(moddir, "modules.dep")):
    k, v = line.split(":", 1)
    dep[k] = v.split()
byname = {os.path.basename(k).split(".ko")[0].replace("_", "-"): k for k in dep}
order, seen = [], set()
def add(k):
    if k in seen: return
    seen.add(k)
    for d in reversed(dep[k]): add(d)
    order.append(k)
for w in want:
    add(byname[w.replace("_", "-")])
print("\n".join(order))
PY
: > "$R/etc/modules.load"
while read -r k; do
  out="${k##*/}"; out="${out%.zst}"
  zstd -q -d -f "$MODDIR/$k" -o "$R/lib/modules/$out"
  echo "$out" >> "$R/etc/modules.load"
done < "$W/modlist"
# Python (copied from this Ubuntu 24.04 host) + every shared library it needs
cp /usr/bin/python3.12 "$R/usr/bin/python3"
mkdir -p "$R/usr/lib/python3.12"
tar -C /usr/lib/python3.12 --exclude=test --exclude=idlelib --exclude=tkinter --exclude=turtledemo \
    --exclude=ensurepip --exclude=lib2to3 --exclude=pydoc_data --exclude=site-packages \
    --exclude=dist-packages --exclude=__pycache__ --exclude=config-3.12-x86_64-linux-gnu -cf - . \
    | tar -C "$R/usr/lib/python3.12" -xf -
mkdir -p "$R/lib/x86_64-linux-gnu" "$R/lib64"
for f in /usr/bin/python3.12 /usr/lib/python3.12/lib-dynload/*.so; do ldd "$f" 2>/dev/null; done \
  | awk '/=>/ {print $3}' | sort -u | while read -r lib; do
    [ -f "$lib" ] || continue
    base="${lib##*/}"
    src="$lib"; [ -f "/lib/x86_64-linux-gnu/$base" ] && src="/lib/x86_64-linux-gnu/$base"   # prefer distro copy
    cp -L "$src" "$R/lib/x86_64-linux-gnu/$base"
  done
cp -L /lib64/ld-linux-x86-64.so.2 "$R/lib64/"

echo "== initrd + UKI"
( cd "$R" && find . | cpio -o -H newc --quiet | zstd -q -19 -T0 ) > "$W/initrd.zst"
cat > "$W/os-release" <<OS
NAME="TU102 fuse reader"
ID=tu102fuse
VERSION_ID="$VERSION"
PRETTY_NAME="TU102 fuse reader v$VERSION"
OS
mk_uki() {  # $1 = cmdline, $2 = output
  ukify build --linux "$X/boot/vmlinuz-$KVER" --initrd "$W/initrd.zst" \
    --stub "$X/usr/lib/systemd/boot/efi/linuxx64.efi.stub" --os-release "@$W/os-release" \
    --cmdline "$1" --output "$2" >/dev/null
}
mk_uki "quiet loglevel=3 console=tty0" "$W/BOOTX64.EFI"
mk_uki "loglevel=3 console=tty0 console=ttyS0" "$W/BOOTX64-serial-test.EFI"

echo "== stick image (MBR, one FAT32 partition, label TU102FUSE)"
mk_img() {  # $1 = EFI file, $2 = output image
  local img="$2" part="$W/part.fat" sz=$((120*1024*1024))
  rm -f "$part"; truncate -s "$sz" "$part"; mkfs.vfat -F 32 -n TU102FUSE "$part" >/dev/null
  mmd -i "$part" ::/EFI ::/EFI/BOOT
  mcopy -i "$part" "$1" ::/EFI/BOOT/BOOTX64.EFI
  echo "TU102 fuse reader stick v$VERSION" > "$W/TU102FUSE.ID"; mcopy -i "$part" "$W/TU102FUSE.ID" ::/TU102FUSE.ID
  mcopy -i "$part" usb/README.txt ::/README.txt
  rm -f "$img"; truncate -s $((sz + 1024*1024)) "$img"
  echo 'label: dos
start=2048, type=c, bootable' | sfdisk -q "$img"
  dd if="$part" of="$img" bs=1M seek=1 conv=notrunc status=none
}
mkdir -p "$B"
mk_img "$W/BOOTX64.EFI" "$B/tu102-fuse-usb.img"
mk_img "$W/BOOTX64-serial-test.EFI" "$W/test-serial.img"
rm -rf "$W/zip" && mkdir -p "$W/zip/EFI/BOOT"
cp "$W/BOOTX64.EFI" "$W/zip/EFI/BOOT/"; cp "$W/TU102FUSE.ID" usb/README.txt "$W/zip/"
( cd "$W/zip" && rm -f "$B/tu102-fuse-usb-files.zip" && zip -qr "$B/tu102-fuse-usb-files.zip" . )
xz -T0 -9 -k -f "$B/tu102-fuse-usb.img"
cp tu102_fuse_dump.sh "$B/"
( cd "$B" && sha256sum tu102-fuse-usb.img.xz tu102-fuse-usb.img tu102-fuse-usb-files.zip tu102_fuse_dump.sh > SHA256SUMS )
ls -la "$B"; cat "$B/SHA256SUMS"
