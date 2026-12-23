#!/usr/bin/env bash
# Is this node healthy? Reads server_info and the data directory, changes nothing.
#
#   sudo bash scripts/check-node.sh
#   XRPLD="docker exec xrpl-mainnet xrpld" DATA_DIR=docker/data-mainnet LOG_FILE= bash scripts/check-node.sh
#
# Needs jq. Exits 1 on a problem, so it can be called from cron or a monitoring agent.
set -uo pipefail

# Deliberately split on spaces below, so that it can be a docker exec command.
XRPLD="${XRPLD:-xrpld}"
DATA_DIR="${DATA_DIR:-/var/lib/xrpld}"
LOG_FILE="${LOG_FILE-/var/log/xrpld/debug.log}"

fails=0
ok()   { echo "[ok]   $*"; }
warn() { echo "[warn] $*"; }
fail() { echo "[FAIL] $*"; fails=$((fails + 1)); }

command -v jq >/dev/null || { echo "[FAIL] jq is not installed"; exit 1; }

# shellcheck disable=SC2086
raw=$($XRPLD server_info 2>/dev/null)
# The command line prints a log line or two before the JSON on some builds.
info=$(printf '%s\n' "$raw" | sed -n '/^{/,$p' | jq -ce '.result.info // empty' 2>/dev/null)
if [ -z "$info" ]; then
  fail "the node does not answer server_info"
  exit 1
fi
get() { printf '%s' "$info" | jq -r "$1"; }

echo "xrpld $(get .build_version), up $(get '(.uptime // 0) / 3600 | floor') h, $(get '.peers // 0') peers"

# --- state now
state=$(get .server_state)
case "$state" in
  full|proposing|validating) ok "server_state: $state for $(get '(.server_state_duration_us // "0" | tonumber) / 60000000 | floor') min" ;;
  *) fail "server_state: $state for $(get '(.server_state_duration_us // "0" | tonumber) / 60000000 | floor') min" ;;
esac

[ "$(get '.amendment_blocked // false')" = false ] || fail "amendment_blocked: this version is too old for the network, upgrade it"

# --- how fresh the validated ledger is
age=$(get '.validated_ledger.age // -1')
if [ "$age" -lt 0 ]; then fail "no validated ledger yet"
elif [ "$age" -le 20 ]; then ok "validated ledger is ${age} s old"
else fail "validated ledger is ${age} s old; the network closes one every 3-5 s"
fi

# --- state over time. Uptime says nothing here: a node can be up for days and leave full hundreds
# of times. Time spent before the first sync is part of the total.
read -r share entries < <(get '.state_accounting // {} | (map(.duration_us | tonumber) | add // 0) as $t
  | "\(if $t > 0 then ((.full.duration_us // "0" | tonumber) * 1000 / $t | floor / 10) else 0 end) \(.full.transitions // "0")"')
case "$state" in
  full)
    # Five drops a day are allowed for; a node that flaps can still show a high share.
    if awk -v s="$share" -v n="$entries" -v h="$(get '(.uptime // 0) / 3600')" 'BEGIN { exit !(s >= 99 && n <= 5 + 5 * h / 24) }'; then ok "in full ${share}% of the time, entered it $entries time(s)"
    else warn "in full ${share}% of the time, entered it $entries time(s); normal soon after a start, otherwise see docs/troubleshooting.md"
    fi ;;
esac

# --- history without gaps. A gap also keeps online deletion waiting, so the disk keeps filling.
ranges=$(get '.complete_ledgers // "empty"')
case "$ranges" in
  empty) warn "complete_ledgers is empty: normal after a start until the node is full" ;;
  *,*) warn "complete_ledgers has gaps: $ranges" ;;
  *) ok "complete_ledgers: $ranges" ;;
esac

# --- room for the next rotation, which writes a second copy of the largest database directory
nudb="$DATA_DIR/db/nudb"
if [ -d "$nudb" ]; then
  read -r largest total < <(du -sk "$nudb"/*/ 2>/dev/null | awk '{ t += $1; if ($1 > m) m = $1 } END { print m + 0, t + 0 }')
  # During a rotation part of the copy is already on disk.
  need=$((largest - (total - largest)))
  free=$(df --output=avail -k "$nudb" | tail -1 | tr -d ' ')
  gb() { awk -v k="$1" 'BEGIN { printf "%.1f", k / 1048576 }'; }
  if [ "$free" -gt $((need * 12 / 10)) ]; then ok "room for a rotation: $(gb "$free") GB free, up to $(gb "$need") GB needed"
  else fail "no room for a rotation: $(gb "$free") GB free, up to $(gb "$need") GB needed; lower online_delete or add disk"
  fi
else
  warn "$nudb not found, cannot check the room for a rotation; set DATA_DIR"
fi

# --- log rotation. When the node is not told to reopen its log it keeps writing to the renamed file.
if [ -n "$LOG_FILE" ]; then
  if [ ! -e "$LOG_FILE" ]; then warn "$LOG_FILE not found; set LOG_FILE to the path in [debug_logfile]"
  elif [ -e "$LOG_FILE.1" ] && [ "$LOG_FILE.1" -nt "$LOG_FILE" ]; then fail "the node still writes to $LOG_FILE.1: rotation is broken, see docs/troubleshooting.md"
  else ok "log: $(du -h "$LOG_FILE" | cut -f1) in $LOG_FILE"
  fi
fi

[ "$fails" -eq 0 ]
