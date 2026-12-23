#!/usr/bin/env bash
# Start every network profile on the pinned xrpld and check what reading the file cannot show.
#
#   bash scripts/test-profiles.sh [profile...]
#
# Each profile runs in its own container, in standalone mode and without a network, so nothing
# syncs. A profile passes when the node starts as the unprivileged service user, answers
# server_info, accepts `logrotate` on the port the command line picks (the packaged logrotate rule
# depends on it), and keeps its databases out of /etc.
set -euo pipefail
export MSYS_NO_PATHCONV=1 # Git Bash would rewrite the container paths.

cd "$(dirname "$0")/.."
root=$(pwd -W 2>/dev/null || pwd)
image="${IMAGE:-xrpld-local}"
[ $# -gt 0 ] || set -- light api extended full validator testnet devnet

docker image inspect "$image" >/dev/null 2>&1 || docker build -t "$image" docker

inner='
set -e
cp /src/configs/rippled-$P.cfg /etc/xrpld/xrpld.cfg
cp /src/configs/validators-*.txt /etc/xrpld/
if [ "$P" = validator ]; then
  # The node refuses the placeholder, so give it a real token made for this run only.
  validator-keys --keyfile /tmp/keys.json create_keys >/dev/null
  validator-keys --keyfile /tmp/keys.json create_token | sed "1,/^\[validator_token\]/d" > /tmp/token
  test -s /tmp/token
  sed -i -e "/^PASTE_THE_TOKEN_HERE$/r /tmp/token" -e "/^PASTE_THE_TOKEN_HERE$/d" /etc/xrpld/xrpld.cfg
fi
/usr/local/bin/entrypoint.sh -a --start --silent >/tmp/out 2>&1 &
pid=$!
up=0
for _ in $(seq 1 30); do
  if xrpld server_info 2>/dev/null | grep -q "\"build_version\""; then up=1; break; fi
  kill -0 $pid 2>/dev/null || break
  sleep 1
done
[ $up = 1 ] || { echo "the node did not start:"; tail -n 15 /tmp/out /var/log/xrpld/debug.log; exit 1; }
xrpld logrotate 2>/dev/null | grep -q "closed and reopened" || { echo "logrotate was refused: the first http port has no admin"; exit 1; }
[ ! -e /etc/xrpld/db ] || { echo "databases landed in /etc/xrpld/db: [database_path] is missing"; exit 1; }
[ -d /var/lib/xrpld/db/nudb ] || { echo "no NuDB store in /var/lib/xrpld/db/nudb"; exit 1; }
kill $pid; wait $pid || true
'

logs=$(mktemp -d)
trap 'rm -rf "$logs"' EXIT
pids=()
for p in "$@"; do
  timeout 90 docker run --rm --network none -e P="$p" -v "$root:/src:ro" \
    --entrypoint /bin/bash "$image" -c "$inner" > "$logs/$p" 2>&1 &
  pids+=($!)
done

failed=0
i=0
for p in "$@"; do
  if wait "${pids[$i]}"; then echo "[ok]   $p"
  else echo "[FAIL] $p"; sed 's/^/       /' "$logs/$p"; failed=1
  fi
  i=$((i + 1))
done
exit "$failed"
