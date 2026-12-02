#!/usr/bin/env bash
# issue_rate_check.sh - READ-ONLY test for one RTX 2080 Ti / Titan RTX / TU102 card.
#
#  1. Measures tensor speed: FP16 matmul with FP16 accumulate vs. with FP32 accumulate.
#     (GeForce Turing is known to run FP32 accumulate at half speed.)
#  2. While the card is busy, reads the SM issue-rate registers through BAR0:
#     0x409668 = effective speed select (fields IMLA0, FMLA16, DP, FMLA32, FFMA, IMLA1-4),
#     0x409650 = FECS feature-override lock (PLM), 0x409664 / 0x40966c = override words,
#     0x409660 = feature readout. Layout from the CMP 50HX (TU102) research.
#
# It writes NOTHING to the GPU: no register writes, no driver or setting changes.
# Needs: NVIDIA driver loaded, PyTorch with CUDA, sudo (only for the BAR0 read).
# Usage:  bash issue_rate_check.sh            (picks the least busy TU102 card)
#         bash issue_rate_check.sh 2          (use nvidia-smi GPU index 2)
#         PY=/path/to/python bash issue_rate_check.sh
set -u
OUT="$HOME/ISSUE_RATE_RESULT.txt"
T="$(mktemp -d /tmp/issue_rate.XXXXXX)"
say() { echo "$*" | tee -a "$OUT"; }
: > "$OUT"
say "# issue_rate_check v2 $(date -u +%Y-%m-%dT%H:%M:%SZ) (read-only)"

command -v nvidia-smi >/dev/null || { say "ERROR: nvidia-smi not found - the NVIDIA driver must be loaded."; exit 1; }
say "## GPUs"
nvidia-smi --query-gpu=index,pci.bus_id,name,memory.used,memory.total,utilization.gpu --format=csv,noheader | tee -a "$OUT"

# ---- pick a TU102 card (PCI device & 0xff80 == 0x1e00), least memory used
pick=""; best=-1
while IFS=, read -r idx bus name used total util; do
  idx=$(echo $idx); bus=$(echo $bus); used=${used//[^0-9]/}; total=${total//[^0-9]/}; util=${util//[^0-9]/}
  bdf="$(echo "${bus:4}" | tr 'A-F' 'a-f')"
  dev=$(cat "/sys/bus/pci/devices/$bdf/device" 2>/dev/null) || continue
  (( (dev & 0xff80) == 0x1e00 )) || continue
  [[ -n "${1:-}" && "$idx" != "$1" ]] && continue
  free=$((total-used))
  if (( free > best )); then best=$free; pick="$idx $bdf $util"; fi
done < <(nvidia-smi --query-gpu=index,pci.bus_id,name,memory.used,memory.total,utilization.gpu --format=csv,noheader,nounits)
[[ -n "$pick" ]] || { say "ERROR: no TU102 card found${1:+ with index $1}."; exit 1; }
read -r IDX BDF UTIL <<<"$pick"
say "## Chosen card: index $IDX, $BDF, free ${best} MiB, busy ${UTIL}%"
if (( best < 2000 )); then
  say "STOP: this card has less than 2 GB free memory (AI services are using it)."
  say "Stop them for the test:   systemctl --user stop comfyui.path comfyui comfyui2 vllm-daily"
  say "and start them again after: systemctl --user start comfyui.path comfyui comfyui2 vllm-daily"
  exit 1
fi
(( UTIL > 10 )) && say "NOTE: the card is ${UTIL}% busy - speeds will be lower, but the ratio and registers are still useful."

# ---- find a python with torch + CUDA
PYS=("${PY:-}" python3 "$HOME"/*/venv/bin/python "$HOME"/*/.venv/bin/python "$HOME"/*/*/venv/bin/python "$HOME"/*/*/.venv/bin/python "$HOME"/miniconda3/bin/python "$HOME"/anaconda3/bin/python "$HOME"/miniforge3/bin/python /opt/*/venv/bin/python)
PYT=""
for p in "${PYS[@]}"; do
  [[ -n "$p" && -x "$(command -v "$p" 2>/dev/null || echo "$p")" ]] || continue
  if timeout 120 "$p" -c "import torch,sys; sys.exit(0 if torch.cuda.is_available() else 1)" 2>/dev/null; then PYT="$p"; break; fi
done
[[ -n "$PYT" ]] || { say "ERROR: no Python with PyTorch+CUDA found. Run again with PY=/path/to/your/venv/bin/python"; exit 1; }
say "## Python: $PYT ($("$PYT" -c 'import torch;print("torch",torch.__version__,"cuda",torch.version.cuda)'))"

echo "sudo is needed only to READ the card's registers (BAR0). Enter your password if asked:"
sudo -v || { say "ERROR: sudo failed."; exit 1; }

# ---- benchmark (runs as you, not root)
cat > "$T/bench.py" <<'PYEOF'
import ctypes, json, subprocess, sys, threading, time, torch
mark, res, hold, bus = sys.argv[1], sys.argv[2], float(sys.argv[3]), sys.argv[4]
torch.backends.cuda.matmul.allow_fp16_reduced_precision_reduction = False
n = 8192
sms = torch.cuda.get_device_properties(0).multi_processor_count
a = torch.randn(n, n, device="cuda", dtype=torch.float16)
b = torch.randn(n, n, device="cuda", dtype=torch.float16)
c = torch.empty(n, n, device="cuda", dtype=torch.float16)
def clocks(stop, out):
    while not stop.is_set():
        try: out.append(int(subprocess.run(["nvidia-smi", "-i", bus, "--query-gpu=clocks.sm", "--format=csv,noheader,nounits"],
                                           capture_output=True, text=True, timeout=5).stdout.strip()))
        except Exception: pass
        time.sleep(0.2)
def measure(fn, seconds=3.0):
    for _ in range(3): fn()
    torch.cuda.synchronize()
    stop, mhz = threading.Event(), []
    th = threading.Thread(target=clocks, args=(stop, mhz)); th.start()
    t = time.perf_counter(); it = 0
    while time.perf_counter() - t < seconds:
        for _ in range(5): fn()
        it += 5; torch.cuda.synchronize()
    dt = time.perf_counter() - t; stop.set(); th.join()
    tf = 2 * n**3 * it / dt / 1e12
    f = sum(mhz) / len(mhz) if mhz else 0
    per = tf * 1e12 / (f * 1e6 * sms) if f else 0          # FLOP per clock per SM (full rate = 1024 at 100 %)
    return {"tflops": round(tf, 1), "sm_mhz": round(f), "flop_per_clk_per_sm": round(per)}
def kernels(fn):
    from torch.profiler import profile, ProfilerActivity
    with profile(activities=[ProfilerActivity.CUDA]) as p:
        fn(); fn(); torch.cuda.synchronize()
    return sorted({e.key for e in p.key_averages() if "gemm" in e.key.lower() or "1688" in e.key or "xmma" in e.key.lower()})[:3]
f32fn = lambda: torch.matmul(a, b, out=c)                 # PyTorch default = FP32 accumulate
f32fn(); torch.cuda.synchronize()                         # loads cuBLAS so it shows up in /proc/self/maps
lib = next(l.split()[-1] for l in open("/proc/self/maps") if "libcublas.so" in l and "libcublasLt" not in l)
cb = ctypes.CDLL(lib)
H = cb.cublasHgemm
H.argtypes = [ctypes.c_void_p] + [ctypes.c_int]*5 + [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int]
h = ctypes.c_void_p(torch.cuda.current_blas_handle())
one, zero = ctypes.c_uint16(0x3C00), ctypes.c_uint16(0)
def f16fn():                                               # cuBLAS Hgemm = FP16 accumulate
    s = H(h, 0, 0, n, n, n, ctypes.byref(one), ctypes.c_void_p(a.data_ptr()), n, ctypes.c_void_p(b.data_ptr()), n, ctypes.byref(zero), ctypes.c_void_p(c.data_ptr()), n)
    if s != 0: raise SystemExit(f"cublasHgemm status {s}")
r16, r32 = measure(f16fn), measure(f32fn)
try: k16, k32 = kernels(f16fn), kernels(f32fn)
except Exception as e: k16 = k32 = [f"profiler failed: {e}"]
json.dump({"gpu": torch.cuda.get_device_name(0), "sms": sms, "fp16_acc": r16, "fp32_acc": r32,
           "ratio": round(r16["tflops"] / r32["tflops"], 2), "kernels_fp16_acc": k16, "kernels_fp32_acc": k32}, open(res, "w"))
open(mark, "w").close()
t = time.perf_counter()
while time.perf_counter() - t < hold:
    torch.matmul(a, b, out=c)
torch.cuda.synchronize()
PYEOF

# ---- register read (root, read-only mapping, single aligned 32-bit reads)
cat > "$T/regs.py" <<'PYEOF'
import mmap, os, sys
bdf = sys.argv[1]
try:
    fd = os.open(f"/sys/bus/pci/devices/{bdf}/resource0", os.O_RDONLY | os.O_SYNC)
    m = mmap.mmap(fd, 0x1000000, mmap.MAP_SHARED, mmap.PROT_READ)
except OSError as e:
    print(f"  skipped: this kernel does not let user space map the card's registers while the NVIDIA driver owns it ({e.strerror}).")
    print("  Nothing was read. The tensor numbers above still answer the main question."); sys.exit(0)
mv = memoryview(m).cast("I")
rd = lambda off: mv[off // 4]
boot0 = rd(0)
if boot0 == 0xFFFFFFFF or (boot0 & 0x1FF00000) != 0x16200000:
    print(f"  ABORT boot0={boot0:08x} (not a TU102 or not responding) - nothing else read"); sys.exit(1)
names = {0x409650: "FECS feature-override PLM", 0x409658: "FEATURE_OVERRIDE_ECC", 0x409660: "FEATURE_READOUT",
         0x409664: "SM speed override word 0", 0x409668: "SM speed EFFECTIVE readout", 0x40966C: "SM speed override word 1"}
v = {}
for off, nm in names.items():
    v[off] = rd(off); print(f"  {off:06x} {v[off]:08x}  {nm}")
r = v[0x409668]
if (r >> 20) == 0xBAD:
    print("  readout is a BAD value - the graphics engine was asleep; run again"); sys.exit(0)
rates = {0: "full", 1: "1/2", 2: "1/4", 3: "1/8", 4: "1/16", 5: "1/32", 6: "1/64", 7: "?"}
fields = [("IMLA0", 0, 3), ("FMLA16 (tensor, FP16 accumulate)", 3, 3), ("DP (FP64)", 6, 1), ("FMLA32 (tensor, FP32 accumulate)", 7, 3),
          ("FFMA (FP32)", 10, 3), ("IMLA1", 13, 3), ("IMLA2", 16, 3), ("IMLA3", 19, 3), ("IMLA4", 22, 3)]
print("  decoded 0x409668 (0 = full speed):")
for nm, lo, w in fields:
    x = (r >> lo) & ((1 << w) - 1)
    print(f"    {nm:34s} {x}  {rates[x] if w == 3 else ('full' if x == 0 else '1/2')}")
PYEOF

rm -f "$T/mark" "$T/res.json"
say "## Running tensor test on card $IDX (about 1-2 minutes)..."
CUDA_DEVICE_ORDER=PCI_BUS_ID CUDA_VISIBLE_DEVICES="$IDX" "$PYT" "$T/bench.py" "$T/mark" "$T/res.json" 15 "$IDX" > "$T/bench.log" 2>&1 &
BP=$!
for _ in $(seq 1 600); do [[ -f "$T/mark" ]] && break; kill -0 $BP 2>/dev/null || break; sleep 0.5; done
if [[ ! -f "$T/mark" ]]; then wait $BP; say "ERROR: the benchmark failed:"; tail -5 "$T/bench.log" | tee -a "$OUT"; exit 1; fi
say "## Tensor speed"
"$PYT" - "$T/res.json" <<'PYEOF' | tee -a "$OUT"
import json, sys
d = json.load(open(sys.argv[1]))
print(f"  {d['gpu']} ({d['sms']} SMs)")
for k, lab in (("fp16_acc", "FP16 accumulate"), ("fp32_acc", "FP32 accumulate")):
    r = d[k]; v = r["flop_per_clk_per_sm"]
    verdict = "FULL rate" if v >= 700 else ("HALF rate" if 300 <= v <= 600 else "unclear")
    print(f"  {lab}: {r['tflops']} TFLOPS at {r['sm_mhz']} MHz = {v} FLOP/clock/SM  -> {verdict}  (full = 1024 at 100 %, half = 512)")
print(f"  ratio FP16/FP32 accumulate: {d['ratio']}x")
print(f"  kernels FP16 acc: {d['kernels_fp16_acc']}")
print(f"  kernels FP32 acc: {d['kernels_fp32_acc']}")
PYEOF
say "  clocks while busy: $(nvidia-smi -i "$IDX" --query-gpu=clocks.sm,clocks.mem,power.draw --format=csv,noheader)"
say "## Registers while busy ($BDF)"
sudo python3 "$T/regs.py" "$BDF" 2>&1 | tee -a "$OUT"
wait $BP
say "## Done. Nothing was written to the GPU. Result saved to $OUT - please send this file."
rm -rf "$T"
