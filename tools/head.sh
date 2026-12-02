#!/usr/bin/env bash
# =============================================================================
#  tu102_fuse_dump.sh  -  ONE file, read-only fuse dump for ANY NVIDIA TU102 GPU
#  RTX 2080 Ti (all brands), Titan RTX, Quadro RTX 6000/8000, CMP 50HX,
#  Tesla/GRID TU102 and engineering samples. Other GPUs are not touched.
#
#  Usage:   sudo bash tu102_fuse_dump.sh            normal run (asks before acting)
#           sudo bash tu102_fuse_dump.sh --verify   only build + show every write
#           sudo bash tu102_fuse_dump.sh --yes      no questions (for scripted use)
#
#  What it does (every step is printed):
#   1. finds your NVIDIA GPUs            4. builds a tiny kernel module
#   2. checks Secure Boot / tools        5. self-checks the compiled module
#   3. installs missing build tools      6. reads the fuses (once per GPU)
#                                        7. writes ONE file for you to send
#  The module's only GPU register writes: FUSEADDR = row number, FUSECTRL = 1
#  (READ). It never writes the burn-data register and never runs unless that
#  register is zero. Unusual cards (fuse lock differs / no driver) are only
#  touched further after you say yes. Source: https://github.com/lx52534/tu102-fuse-map
#  License: GPL-2.0
# =============================================================================
set -euo pipefail
VERSION=4.1
MODE="run"; YES=0
for a in "$@"; do case "$a" in --verify) MODE="--verify";; --yes) YES=1;; *) echo "unknown option $a"; exit 1;; esac; done

b()   { printf '\n\033[1m%s\033[0m\n' "$*"; }
ok()  { printf '   \033[32mOK\033[0m  %s\n' "$*"; }
warn(){ printf '   \033[33m!!\033[0m  %s\n' "$*"; }
die() { printf '\n\033[31mSTOPPED: %s\033[0m\n\n' "$*"; exit 1; }
ask() { [[ $YES -eq 1 ]] && { echo "   $1 yes (--yes)"; return 0; }
        local a; read -r -p "   $1 [y/N] " a </dev/tty || true; [[ "$a" =~ ^[Yy] ]]; }

[[ $EUID -eq 0 ]] || die "please run it with sudo:   sudo bash $0"
[[ "$(uname -m)" == "x86_64" ]] || die "only x86_64 PCs are supported."
grep -qi microsoft /proc/version 2>/dev/null && die "this is WSL (Windows). WSL cannot load kernel modules.
   Please use the USB stick instead - see HOW_TO.md, part A."
WORK="$(mktemp -d /tmp/tu102fuse.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

# ---------------------------------------------------------------- 1. GPUs
b "1/7  Looking for NVIDIA GPUs"
command -v lspci >/dev/null 2>&1 || die "the 'lspci' command is missing. Install the package 'pciutils' and run again."
mapfile -t ALL < <(lspci -D -n -d 10de: 2>/dev/null | awk '$2 ~ /^030[0-2]/ {print $1}')
GPUS=(); OTHER=()
for g in "${ALL[@]}"; do
  id=$((16#$(cat "/sys/bus/pci/devices/$g/device" | sed 's/^0x//')))
  if (( (id & 0xff80) == 0x1e00 )); then   # TU102 = 10de:1e00-1e7f
    GPUS+=("$g"); ok "$(lspci -D -s "$g" | cut -c1-90)"
  else
    OTHER+=("$g"); echo "   --  $(lspci -D -s "$g" | cut -c1-80)"
    echo "         not a TU102 - this card will not be touched"
  fi
done
if [[ ${#GPUS[@]} -eq 0 ]]; then
  echo
  echo "   No TU102 GPU was found in this PC, so there is nothing to read."
  echo "   Nothing was installed or changed."
  echo "   This tool is for TU102 cards: RTX 2080 Ti, Titan RTX, Quadro RTX 6000/8000,"
  echo "   CMP 50HX, Tesla T10/T40. Thank you for wanting to help anyway!"
  echo
  echo "   If you think one of your cards IS a TU102 (for example an engineering sample),"
  echo "   please open an issue and paste this screen: https://github.com/lx52534/tu102-fuse-map/issues"
  echo
  exit 0
fi

# ---------------------------------------------------------------- 2. Secure Boot
b "2/7  Checking Secure Boot"
SB=0
if command -v mokutil >/dev/null 2>&1 && mokutil --sb-state 2>/dev/null | grep -qi 'SecureBoot enabled'; then SB=1; fi
if [[ $SB -eq 0 ]]; then
  f="$(ls /sys/firmware/efi/efivars/SecureBoot-* 2>/dev/null | head -1 || true)"
  if [[ -n "$f" ]] && [[ "$(od -An -t u1 -j4 -N1 "$f" 2>/dev/null | tr -d ' ')" == "1" ]]; then SB=1; fi
fi
SIGN_KEY=""; SIGN_CERT=""
if [[ $SB -eq 1 ]]; then
  # Secure Boot is on. Many systems that use the NVIDIA driver already have their own enrolled
  # signing key (DKMS / Ubuntu shim-signed / Fedora akmods). If so, we can sign our module with it.
  for pair in "/var/lib/dkms/mok.key /var/lib/dkms/mok.pub" \
              "/var/lib/shim-signed/mok/MOK.priv /var/lib/shim-signed/mok/MOK.der" \
              "/etc/pki/akmods/private/private_key.priv /etc/pki/akmods/certs/public_key.der"; do
    set -- $pair
    if [[ -r $1 && -r $2 ]] && command -v mokutil >/dev/null 2>&1 \
       && mokutil --test-key "$2" 2>/dev/null | grep -qi "already enrolled"; then
      SIGN_KEY=$1; SIGN_CERT=$2; break
    fi
  done
  if [[ -n "$SIGN_KEY" ]]; then
    warn "Secure Boot is ON, but this PC already trusts its own driver-signing key:"
    echo "      $SIGN_CERT  (used e.g. for the NVIDIA driver)"
    echo "      The tool can sign its small module with that key, so you don't need to change the BIOS."
    echo "      The key stays on this PC; it is only used to sign this one module."
    ask "Sign the module with your existing key?" || { SIGN_KEY=""; SIGN_CERT=""; }
  fi
  [[ -n "$SIGN_KEY" ]] || die "Secure Boot is ON, so Linux will refuse the module.
   Turn Secure Boot OFF in your BIOS/UEFI setup for this run (you can turn it back on afterwards),
   then run this script again. (Or use the USB stick - see HOW_TO.md, part A.)"
  ok "Secure Boot is on - the module will be signed with your enrolled key"
else
  if grep -qE '\[(integrity|confidentiality)\]' /sys/kernel/security/lockdown 2>/dev/null; then
    die "kernel lockdown is active, so Linux will refuse the module.
   Turn Secure Boot off in BIOS/UEFI and run again (or use the USB stick - see HOW_TO.md, part A)."
  fi
  ok "Secure Boot is off"
fi

# ---------------------------------------------------------------- 3. tools
b "3/7  Checking build tools"
KREL="$(uname -r)"
need=0
for t in gcc make python3 objdump; do command -v $t >/dev/null 2>&1 || need=1; done
[[ -d /lib/modules/$KREL/build ]] || need=1
if [[ $need -eq 1 ]]; then
  if   command -v apt-get >/dev/null; then CMD="apt-get update && apt-get install -y build-essential linux-headers-$KREL python3"
  elif command -v dnf     >/dev/null; then CMD="dnf install -y gcc make binutils python3 kernel-devel-$KREL"
  elif command -v pacman  >/dev/null; then CMD="pacman -S --needed --noconfirm base-devel linux-headers python"
  elif command -v zypper  >/dev/null; then CMD="zypper -n install gcc make binutils python3 kernel-default-devel"
  else die "please install: gcc, make, python3, binutils and the kernel headers for $KREL"; fi
  warn "missing tools. This will run:  $CMD"
  ask "Install them now?" || die "cancelled."
  bash -c "$CMD" || die "installing failed (no internet?)."
  [[ -d /lib/modules/$KREL/build ]] || die "kernel headers for $KREL are still missing. Try a reboot, then run again."
fi
ok "gcc, make, python3, objdump and kernel headers present"

# ---------------------------------------------------------------- 4. build
b "4/7  Building the module"
