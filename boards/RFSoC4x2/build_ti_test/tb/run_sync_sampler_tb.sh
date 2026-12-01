#!/bin/bash
# Replay stage-2 ILA captures of the TI SYNC lane through sync_sampler + JLab's SyncDecode (xsim).
#   usage: run_sync_sampler_tb.sh <capture.csv> [more xsim --testplusarg args, e.g. PRE=1000 ALIGN=3000 HALF250PS=2002]
# Needs: Vivado settings sourced (xvlog/xvhdl/xelab/xsim), TI_SRC = rfsoc_tinode checkout
# (default ~/cameron/rfsoc_tinode; JLab's VHDL is not in this repo).
# The CSV is an ila_raw export with column raw_rxdata[39:20] (= gty_raw slice 1, SYNC lane).
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
TI_SRC=${TI_SRC:-$HOME/cameron/rfsoc_tinode}
CSV=$(realpath "$1"); shift
OUT=${SIM_DIR:-$(mktemp -d)}
cd "$OUT"
python3 -I - "$CSV" capture.mem <<'PY'
import csv, sys
r = csv.reader(open(sys.argv[1])); h = next(r); next(r)
c = h.index('raw_rxdata[39:20]')
rows = [x[c] for x in r]
open(sys.argv[2], 'w').write('\n'.join(rows) + '\n')
print(f"{len(rows)} words from {sys.argv[1]}")
PY
N=$(wc -l < capture.mem)
xvlog --nolog "$HERE/../rtl/sync_sampler.v" "$HERE/sync_sampler_tb.v" "$XILINX_VIVADO/data/verilog/src/glbl.v" > /dev/null
xvhdl --nolog "$TI_SRC/hdl/new/SigDelay.vhd" "$TI_SRC/hdl/new/SyncDecode.vhd" > /dev/null
xelab --nolog -debug off -L xpm -L unisim -L unisims_ver sync_sampler_tb glbl -s tb > /dev/null
ARGS=(--testplusarg MEM=capture.mem --testplusarg NWORDS=$N)
for a in "$@"; do ARGS+=(--testplusarg "$a"); done
xsim tb --nolog -R "${ARGS[@]}" | grep -E 'CODE|ready|e_lock|mute|END|clk250'
echo "(sim dir: $OUT)"
