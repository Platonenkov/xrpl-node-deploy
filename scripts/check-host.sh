#!/usr/bin/env bash
# Look at a machine before (or after) putting a mainnet node on it. Changes nothing.
#
#   bash scripts/check-host.sh                      # sized for 25,000 ledgers, like rippled-api.cfg
#   ONLINE_DELETE=2000 bash scripts/check-host.sh   # sized for rippled-light.cfg
#   DATA_DIR=/data/xrpld bash scripts/check-host.sh
#   FIO=1 bash scripts/check-host.sh                # also measure the disk: writes a 1 GB file for 30 s
#
# Exits 1 when something is likely to stop a node from staying in sync.
set -uo pipefail

DATA_DIR="${DATA_DIR:-/var/lib/xrpld}"
ONLINE_DELETE="${ONLINE_DELETE:-25000}"
FIO="${FIO:-0}"

# Measured on one mainnet node in 2026: about 1.03 MB of NuDB and 0.28 MB of SQLite per ledger.
# Both follow network activity and have been a quarter higher, so round up.
KB_PER_LEDGER_NUDB=1050
KB_PER_LEDGER_SQL=280
# The current ledger state has to fit whatever the history setting is.
MIN_NUDB_GB=15

fails=0
ok()   { echo "[ok]   $*"; }
warn() { echo "[warn] $*"; }
fail() { echo "[FAIL] $*"; fails=$((fails + 1)); }

# The data directory may not exist yet; its nearest existing parent is on the same filesystem.
dir="$DATA_DIR"
while [ ! -d "$dir" ]; do dir=$(dirname "$dir"); done

# --- memory
ram_gb=$(awk '/^MemTotal:/ { printf "%d", $2 / 1048576 + 0.5 }' /proc/meminfo)
if [ "$ram_gb" -ge 30 ]; then ok "RAM: ${ram_gb} GB"
elif [ "$ram_gb" -ge 15 ]; then warn "RAM: ${ram_gb} GB is the floor with little headroom; 32 GB is recommended"
else fail "RAM: ${ram_gb} GB is not enough for mainnet; 16 GB is the floor, 32 GB is recommended"
fi

# --- threads: node_size is capped at half of them when it is chosen automatically
threads=$(nproc)
if [ "$threads" -ge 8 ]; then ok "CPU threads: $threads"
elif [ "$threads" -ge 4 ]; then warn "CPU threads: $threads; 8 or more is recommended"
else fail "CPU threads: $threads; 4 is the minimum worth trying"
fi

# --- steal: time the hypervisor gave to somebody else
read_cpu() { awk '/^cpu / { t = 0; for (i = 2; i <= 9; i++) t += $i; print t, $9 }' /proc/stat; }
read -r total1 steal1 < <(read_cpu); sleep 5; read -r total2 steal2 < <(read_cpu)
steal=$(awk -v t=$((total2 - total1)) -v s=$((steal2 - steal1)) 'BEGIN { printf "%.1f", (t > 0 ? 100 * s / t : 0) }')
if awk -v s="$steal" 'BEGIN { exit !(s < 5) }'; then ok "CPU steal: ${steal}% over 5 s"
else warn "CPU steal: ${steal}% over 5 s; the host is oversubscribed, watch it for a few days"
fi

# --- disk type
src=$(df --output=source "$dir" | tail -1)
rota=$(lsblk -ndo ROTA "$src" 2>/dev/null | head -1 | tr -d ' ')
case "$rota" in
  0) ok "Disk under $dir: solid state ($src)" ;;
  1) fail "Disk under $dir: reported as rotational ($src); a node on a spinning disk does not stay in sync" ;;
  *) warn "Disk under $dir: cannot tell the type of $src" ;;
esac

# --- space: two online_delete windows of data, plus a second copy of NuDB during a rotation
need_gb=$(awk -v n="$ONLINE_DELETE" -v k="$KB_PER_LEDGER_NUDB" -v q="$KB_PER_LEDGER_SQL" -v m="$MIN_NUDB_GB" 'BEGIN {
  nudb = 2 * n * k / 1048576; if (nudb < m) nudb = m
  sql = 2 * n * q / 1048576
  printf "%d", (2 * nudb + sql) * 1.1 + 1 }')
free_gb=$(df --output=avail -k "$dir" | tail -1 | awk '{ printf "%d", $1 / 1048576 }')
used_gb=$(du -sk "$DATA_DIR" 2>/dev/null | awk '{ printf "%d", $1 / 1048576 }')
have_gb=$((free_gb + ${used_gb:-0}))
if [ "$have_gb" -ge "$need_gb" ]; then ok "Space: ${have_gb} GB available to the node, about ${need_gb} GB needed for online_delete=${ONLINE_DELETE}"
else fail "Space: ${have_gb} GB available to the node, about ${need_gb} GB needed for online_delete=${ONLINE_DELETE}"
fi

# --- disk speed
if [ "$FIO" = 1 ]; then
  if ! command -v fio >/dev/null || ! command -v jq >/dev/null; then
    warn "Disk speed: install fio and jq to measure it"
  elif [ ! -w "$dir" ]; then
    warn "Disk speed: $dir is not writable, run as root to measure it"
  else
    file="$dir/.check-host.fio"
    trap 'rm -f "$file"' EXIT
    # 4k random reads and writes at once, past the page cache: what a syncing node does.
    if json=$(fio --name=node --filename="$file" --size=1G --rw=randrw --rwmixread=70 --bs=4k \
          --iodepth=32 --ioengine=libaio --direct=1 --runtime=30 --time_based --output-format=json 2>/dev/null); then
      read -r iops p99 < <(printf '%s' "$json" | jq -r '.jobs[0] | "\((.read.iops + .write.iops) | floor) \(.write.clat_ns.percentile["99.000000"] / 1e6 * 100 | floor / 100)"')
      if [ "$iops" -ge 10000 ]; then ok "Disk speed: ${iops} IOPS, p99 write ${p99} ms"
      elif [ "$iops" -ge 5000 ]; then warn "Disk speed: ${iops} IOPS, p99 write ${p99} ms; 10,000 sustained is recommended"
      else fail "Disk speed: ${iops} IOPS, p99 write ${p99} ms; below about 5,000 a node may never sync"
      fi
      echo "       One good result proves little on shared hardware: watch disk latency for several days."
    else
      warn "Disk speed: fio could not run on $dir"
    fi
  fi
else
  echo "[skip] Disk speed: run with FIO=1 to measure it"
fi

[ "$fails" -eq 0 ] || { echo; echo "$fails problem(s) likely to keep a node out of sync."; exit 1; }
