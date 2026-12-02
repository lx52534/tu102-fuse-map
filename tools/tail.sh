cat > "$WORK/Makefile" <<'EOF_MK'
obj-m += tu102_fuse_read.o
all:
	$(MAKE) -C /lib/modules/$(shell uname -r)/build M=$(CURDIR) modules
EOF_MK
LLVM_FLAG=""; grep -qi clang /proc/version && LLVM_FLAG="LLVM=1"   # kernels built with clang need clang
( cd "$WORK" && make -s $LLVM_FLAG >build.log 2>&1 ) || { tail -20 "$WORK/build.log"; die "the module did not build (see above)."; }
ok "built. Source sha256: $(sha256sum "$WORK/tu102_fuse_read.c" | cut -c1-16)…  analyzer: $(sha256sum "$WORK/analyze.py" | cut -c1-16)…"

# ---------------------------------------------------------------- 5. self-check
b "5/7  Self-check: every register write the compiled module can make"
objdump -dr "$WORK/tu102_fuse_read.ko" > "$WORK/dis.txt"
mapfile -t CALLS < <(grep -n "iowrite32\|pci_write_config_word" "$WORK/dis.txt" | cut -d: -f1)
good=1; nio=0; ncfg=0; naddr=0; nctrl=0
for l in "${CALLS[@]}"; do
  ctx="$(sed -n "$((l-6)),$((l))p" "$WORK/dis.txt")"
  last="$(sed -n "${l}p" "$WORK/dis.txt")"
  if grep -q "pci_write_config_word" <<<"$last"; then
    ncfg=$((ncfg+1))
    if grep -q 'mov    \$0x4,%esi' <<<"$ctx"; then ok "PCI command register (only used if no driver is bound and you agree)"
    else warn "unrecognised config write:"; echo "$ctx"; good=0; fi
  else
    nio=$((nio+1))
    if   grep -q "0x21004" <<<"$ctx"; then naddr=$((naddr+1)); ok "write to 0x021004 FUSEADDR (row number / restore)"
    elif grep -q "0x21000" <<<"$ctx" && grep -q 'mov    \$0x1,%edi' <<<"$ctx"; then nctrl=$((nctrl+1)); ok "write of constant 1 to 0x021000 FUSECTRL (READ command)"
    else warn "unrecognised write site:"; echo "$ctx"; good=0; fi
  fi
done
# The source has 2 register writes (set_addr, cmd_read). The compiler may copy them into
# several places: 3 sites with most kernels, 4 seen with gcc on AlmaLinux 9 (kernel 5.14).
# Extra copies are fine because every site was recognised above. Fewer sites than this
# would mean a write the check cannot see, so that still fails.
if [[ $naddr -ge 2 && $nctrl -ge 1 && $nio -le 8 && $ncfg -eq 2 ]]; then
  ok "write sites: $naddr x FUSEADDR, $nctrl x FUSECTRL, $ncfg x PCI command (copies made by the compiler are normal)"
else
  warn "unexpected number of write sites: FUSEADDR $naddr (want 2 or more), FUSECTRL $nctrl (want 1 or more), total $nio (want 8 or fewer), PCI config $ncfg (want 2)"; good=0
fi
grep -qE "writel|outl|outb|iowrite(8|16)|pci_write_config_(byte|dword)" "$WORK/dis.txt" && { warn "other write calls found"; good=0; }
if [[ $good -eq 1 ]]; then ok "self-check passed: no other writes exist in the module"
else
  warn "the self-check could not confirm the writes (maybe an unusual compiler). Please report this."
  [[ "$MODE" == "--verify" ]] || ask "Continue anyway?" || die "cancelled, nothing was loaded."
fi
[[ "$MODE" == "--verify" ]] && { b "Verify only: nothing was loaded."; exit 0; }
if [[ -n "$SIGN_KEY" ]]; then
  "/lib/modules/$KREL/build/scripts/sign-file" sha256 "$SIGN_KEY" "$SIGN_CERT" "$WORK/tu102_fuse_read.ko" \
    || die "signing the module with your key failed."
  ok "module signed with $SIGN_CERT"
fi

# ---------------------------------------------------------------- 6. run
b "6/7  Reading the fuses"
echo "   For each TU102 GPU the module: reads status registers, reads the 256 fuse rows"
echo "   twice, restores the address register, and is unloaded again (about 1 second)."
[[ ${#OTHER[@]} -eq 0 ]] || echo "   Other NVIDIA GPUs (not TU102) are not touched at all."
echo "   Unusual cards (different fuse lock, or no driver loaded) are only touched further"
echo "   after you say yes."
echo
echo "   What will be saved in the file you send:"
echo "     - card model, board maker, memory size, VBIOS, PCIe link, driver/kernel version"
echo "     - which parts of the chip were switched off at the factory, and the fuse data"
echo "   Removed: the fuse rows unique to your chip (like a serial number)."
echo "   Not included: serial number, computer name, user name, IP address, your files."
echo
ask "Start?" || die "cancelled, nothing was loaded."
OUTDIR="${SUDO_USER:+$(getent passwd "$SUDO_USER" | cut -d: -f6)}"; OUTDIR="${OUTDIR:-$PWD}/tu102_fuse_results"
mkdir -p "$OUTDIR/private"
DONE=()
for g in "${GPUS[@]}"; do
  name="$(echo "$g" | tr ':' '_')"
  if command -v nvidia-smi >/dev/null 2>&1; then
    users="$(nvidia-smi --query-compute-apps=gpu_bus_id,pid,process_name --format=csv,noheader 2>/dev/null \
             | grep -i "${g#*:}" | awk -F', ' '{print $3" (pid "$2")"}' | sed 's#.*/##' | sort -u || true)"
    if [[ -n "$users" ]]; then
      warn "$g: these programs are using this GPU:"
      echo "$users" | sed 's/^/        /'
      echo "      Desktop apps and browsers are fine. The read takes about a second and does not"
      echo "      disturb them. Heavy AI / mining / rendering jobs are better closed first."
      ask "Read this GPU anyway?" || { warn "$g: skipped"; continue; }
    fi
  fi
  log="$OUTDIR/private/dmesg_${name}.txt"
  run_mod() {   # $@ = extra module parameters
    local tag; tag="$(date +%s)$RANDOM"
    insmod "$WORK/tu102_fuse_read.ko" bdf="$g" tag="$tag" "$@" 2>"$WORK/insmod.err" || true
    rmmod tu102_fuse_read 2>/dev/null || true      # all work happens at load time
    dmesg | grep "tu102fuse\[$tag\]" > "$log" || true
  }
  run_mod
  if grep -q "abort lock-differs" "$log"; then
    warn "$g: this card's fuse write-lock is DIFFERENT from normal production cards."
    echo "      That is rare and very valuable. Status registers were saved (reads only)."
    echo "      Reading the fuse rows is still only the READ command, exactly as on other cards."
    if [[ $YES -eq 0 ]] && ask "Also read the fuse rows on this card?"; then cp "$log" "$log.lockonly"; run_mod allow_unlocked=1
    elif [[ $YES -eq 1 && "${ALLOW_UNLOCKED:-0}" == 1 ]]; then cp "$log" "$log.lockonly"; run_mod allow_unlocked=1; fi
  fi
  if grep -q "abort bar0-not-enabled" "$log" && grep -q "driver=none" "$log"; then
    warn "$g: no driver is using this GPU, so its registers are switched off."
    echo "      The tool can switch register access on (PCI memory decoding) just for the read"
    echo "      and switch it back off afterwards."
    if [[ $YES -eq 0 ]] && ask "Do that?"; then run_mod enable_mem=1
    elif [[ $YES -eq 1 && "${ALLOW_ENABLE_MEM:-0}" == 1 ]]; then run_mod enable_mem=1; fi
  fi
  if grep -q "done ret=0" "$log"; then
    ok "$g: done"; DONE+=("$g")
  elif grep -q "abort lock-differs" "$log"; then
    ok "$g: status registers saved (fuse rows not read)"; DONE+=("$g")
  elif grep -q "abort not-TU102" "$log"; then
    ok "$g: not a TU102 after all - skipped (only the chip ID was read)"; rm -f "$log"
  elif grep -q "abort gpu-not-responding" "$log"; then
    warn "$g: the GPU did not answer (it may be powered down). Nothing was changed."
    echo "      Please run the tool again with a program using the GPU (e.g. nvidia-smi -l 1"
    echo "      in another window), or use the USB stick."
  elif [[ ! -s "$log" ]]; then
    warn "$g: the module did not run: $(head -c 300 "$WORK/insmod.err")"; dmesg | tail -3 | sed 's/^/      /'
  else
    warn "$g: stopped safely: $(grep -oE 'abort [^ ]+.*' "$log" | head -1)"
  fi
done
[[ ${#DONE[@]} -gt 0 ]] || die "no TU102 GPU could be read - see the messages above. Nothing was changed.
   If you want, open an issue with a photo or copy of this screen and I will help:
   https://github.com/lx52534/tu102-fuse-map/issues"

# ---------------------------------------------------------------- 7. results
b "7/7  Writing your results"
SEND="$OUTDIR/SEND_THIS_FILE.txt"; FULL="$OUTDIR/private/FULL_report_keep_private.txt"
{ echo "# tu102_fuse_dump v$VERSION  $(date -u +%F)  kernel $KREL"
  echo "# drivers: $(lsmod | awk '$1=="nvidia"||$1=="nouveau"{print $1}' | tr '\n' ' ')"
  if [[ -r /proc/driver/nvidia/version ]]; then echo "# $(head -1 /proc/driver/nvidia/version | cut -c1-80)"; fi
  for g in "${OTHER[@]}"; do echo "# not TU102, not touched: $g 10de:$(sed s/^0x// /sys/bus/pci/devices/$g/device)"; done
} > "$SEND"
cp "$SEND" "$FULL"
for g in "${DONE[@]}"; do
  name="$(echo "$g" | tr ':' '_')"; log="$OUTDIR/private/dmesg_${name}.txt"
  info="$OUTDIR/private/info_${name}.txt"
  { if command -v nvidia-smi >/dev/null 2>&1; then
      nvidia-smi -i "$g" --query-gpu=name,vbios_version,memory.total,ecc.mode.current --format=csv,noheader 2>/dev/null \
        | awk -F', ' 'NF>=3{print "name="$1; print "vbios="$2; print "memory_total="$3; print "ecc_mode="$4}' || true
    fi
    sp="/sys/bus/pci/devices/$g"
    if [[ -r "$sp/current_link_speed" ]]; then
      echo "pcie_link=$(cat "$sp/current_link_speed") x$(cat "$sp/current_link_width") (max $(cat "$sp/max_link_speed") x$(cat "$sp/max_link_width"))"
    fi
    echo "lspci_name=$(lspci -s "$g" 2>/dev/null | sed 's/^[^ ]* [^:]*: //')"
  } > "$info" 2>/dev/null || true
  PCIIDS=""; for f in /usr/share/misc/pci.ids /usr/share/hwdata/pci.ids /usr/share/pci.ids; do if [[ -r $f ]]; then PCIIDS=$f; break; fi; done
  echo "   $g:"; { python3 "$WORK/analyze.py" "$log" --info "$info" ${PCIIDS:+--pciids "$PCIIDS"} || true; } | sed 's/^/     /'
  [[ -f "$OUTDIR/private/SHARE_${name}.txt" ]] || continue
  vb="$(grep -m1 '^name=' "$info" 2>/dev/null | cut -d= -f2- || true)"
  { echo; echo "################ GPU $g  $(lspci -s "$g" | sed 's/^[^ ]* [^:]*: //' | cut -c1-80)  $vb"
    cat "$OUTDIR/private/SHARE_${name}.txt"; } >> "$SEND"
  { echo; echo "################ GPU $g  $vb"; cat "$OUTDIR/private/report_FULL_${name}.txt"; } >> "$FULL"
  rm -f "$OUTDIR/private/SHARE_${name}.txt" "$OUTDIR/private/report_FULL_${name}.txt"
done
[[ -n "${SUDO_USER:-}" ]] && chown -R "$SUDO_USER": "$OUTDIR" || true
b "Finished. Thank you!"
echo "   Please send this ONE file (per-die ID data already removed):"
printf '\n      \033[1;32m%s\033[0m\n\n' "$SEND"
echo "   Keep the 'private' folder to yourself."
echo
echo "   THANK YOU for helping! Every file makes the map better."
echo "   Send it as a GitHub issue: https://github.com/lx52534/tu102-fuse-map/issues/new/choose"
