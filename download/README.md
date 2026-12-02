# Downloads

| File | What it is |
|---|---|
| `tu102-fuse-usb.img.xz` | The bootable USB stick image (26 MB download, 121 MB unpacked; needs a USB stick of **256 MB or more**, which will be erased). Write it with Rufus or balenaEtcher; see [HOW_TO.md, part A](../HOW_TO.md#a-usb-stick-any-pc-recommended-for-windows-users). |
| `tu102-fuse-usb-files.zip` | The same stick as plain files, to unzip onto a FAT32 stick. |
| `SHA256SUMS` | Checksums of these files (and of `tu102_fuse_dump.sh`). |

The image is built reproducibly from Ubuntu 24.04 packages and this repo's source with [`tools/build_usb.sh`](../tools/build_usb.sh).
