TU102 fuse reader - bootable USB stick
=======================================
Project: https://github.com/lx52534/tu102-fuse-map

1. Turn Secure Boot OFF in your BIOS/UEFI setup (you can turn it back on afterwards).
2. Boot the PC from this USB stick (boot menu: usually F8, F11 or F12).
3. It runs by itself, reads the GPU(s) and saves the result on this stick.
   Nothing on your disks is touched. The GPU is only read.
4. Put the stick back into your normal PC and send:

       tu102_fuse_results\SEND_THIS_FILE.txt

   Keep the "private" folder to yourself.
