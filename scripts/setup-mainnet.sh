#!/usr/bin/env bash
# Install a mainnet xrpld from the XRP Ledger Foundation packages on a Debian or Ubuntu host.
#
#   sudo PROFILE=light bash scripts/setup-mainnet.sh
#   sudo CONFIG_URL=https://files.example.org/xrpl/rippled-light.cfg bash scripts/setup-mainnet.sh
#   sudo XRPLD_VERSION=3.5.0-1 bash scripts/setup-mainnet.sh
set -euo pipefail

# The script is also run from cloud-init and CI, where no one answers a debconf prompt.
export DEBIAN_FRONTEND="${DEBIAN_FRONTEND:-noninteractive}"

# Which file from configs/ to install: light, api, extended, full. Taken from this checkout, or
# downloaded from the repository when the script runs on its own, as the provider templates do.
PROFILE="${PROFILE:-}"
# Or a configuration of your own, by URL. With neither, the node keeps the configuration the
# package ships: a working node with a short history and no public port.
CONFIG_URL="${CONFIG_URL:-}"
# The branch, tag or commit PROFILE is downloaded from.
REPO_REF="${REPO_REF:-main}"
REPO_RAW="https://raw.githubusercontent.com/Platonenkov/xrpl-node-deploy"
# Empty installs whatever deb-stable holds today. Set it (e.g. 3.5.0-1) when several hosts must
# run the same build; docker/Dockerfile pins the same way.
XRPLD_VERSION="${XRPLD_VERSION:-}"

# Keep apt from upgrading the node on its own schedule. HOLD=0 leaves the package alone.
HOLD="${HOLD:-1}"

CONFIG_PATH="/etc/xrpld/xrpld.cfg"
KEYRING_PATH="/etc/apt/keyrings/xrplf.asc"
SOURCES_PATH="/etc/apt/sources.list.d/xrplf.list"
LOG_DIR="/var/log/xrpld"
KEY_URL="https://packages.xrplf.org/xrplf.asc"
KEY_FINGERPRINT="B655416741221F780FBCFBC9AA84D41A11D29FA9"
# The channel publishes a single suite, "any main", for every distribution. There is no codename
# suite: deb-stable/dists/<codename>/ does not exist, and a codename here makes apt update fail.
# check-channel.yml runs this script on a clean runner, which is what catches a wrong line.
SOURCES_LINE="deb [signed-by=${KEYRING_PATH}] https://packages.xrplf.org/repository/deb-stable any main"

echo "========================================"
echo " XRPL mainnet node setup"
echo " Configuration: ${CONFIG_URL:-${PROFILE:-packaged default}}"
echo " xrpld version: ${XRPLD_VERSION:-newest in deb-stable}"
echo "========================================"

if [ "$(id -u)" -ne 0 ]; then
  echo "[!] Run this script as root:"
  echo "    sudo bash setup-mainnet.sh"
  exit 1
fi

if [ -n "${PROFILE}" ] && [ -n "${CONFIG_URL}" ]; then
  echo "[!] Set PROFILE or CONFIG_URL, not both"
  exit 1
fi
case "${PROFILE}" in
  ""|light|api|extended|full) ;;
  validator)
    echo "[!] The validator profile needs your token first; see docs/profiles.md"
    exit 1 ;;
  *)
    echo "[!] Unknown PROFILE '${PROFILE}': use light, api, extended or full"
    exit 1 ;;
esac

echo "[*] Installing prerequisites"
apt-get update
apt-get install -y ca-certificates curl gnupg jq

echo "[*] Fetching the signing key"
install -m 0755 -d /etc/apt/keyrings
key_tmp=$(mktemp)
config_tmp=$(mktemp)
trap 'rm -f "${key_tmp}" "${config_tmp}"' EXIT
curl -fsSL "${KEY_URL}" -o "${key_tmp}"
# A key fetched over the same channel it signs proves nothing on its own; the pinned fingerprint
# is what makes the download meaningful. The keyring is always rewritten from the checked file,
# so a key left there earlier is not silently kept.
actual=$(gpg --show-keys --with-colons "${key_tmp}" 2>/dev/null | awk -F: '/^fpr:/ { print $10; exit }')
if [ "${actual}" != "${KEY_FINGERPRINT}" ]; then
  echo "[!] Signing key fingerprint mismatch"
  echo "    expected: ${KEY_FINGERPRINT}"
  echo "    got:      ${actual:-<none>}"
  exit 1
fi
install -m 0644 "${key_tmp}" "${KEYRING_PATH}"
echo "[+] Key ${KEY_FINGERPRINT} written to ${KEYRING_PATH}"

# Get the configuration before touching the node, so that a bad URL leaves a running one alone.
local_config="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)/../configs/rippled-${PROFILE}.cfg"
if [ -n "${PROFILE}" ] && [ -f "${local_config}" ]; then
  echo "[*] Using ${local_config}"
  cp "${local_config}" "${config_tmp}"
elif [ -n "${PROFILE}${CONFIG_URL}" ]; then
  url="${CONFIG_URL:-${REPO_RAW}/${REPO_REF}/configs/rippled-${PROFILE}.cfg}"
  echo "[*] Fetching the configuration from ${url}"
  if ! curl -fsSL "${url}" -o "${config_tmp}"; then
    echo "[!] Could not download the configuration from ${url}"
    exit 1
  fi
fi
# A link to a preview page downloads fine and leaves the node with a config full of markup.
if [ -n "${PROFILE}${CONFIG_URL}" ] && ! grep -q '^\[server\]' "${config_tmp}"; then
  echo "[!] That is not an xrpld configuration: it has no [server] section."
  echo "    The URL has to serve the file as plain text."
  exit 1
fi

# The node aborts with "state db error" when [node_db] path changes and the files stay behind.
node_db_path() { sed -n '/^\[node_db\]/,/^\[/ s/^path *= *//p' "$1" | head -n 1; }
if [ -s "${config_tmp}" ] && [ -f "${CONFIG_PATH}" ]; then
  old_path=$(node_db_path "${CONFIG_PATH}")
  new_path=$(node_db_path "${config_tmp}")
  if [ "${old_path}" != "${new_path}" ] && compgen -G "${old_path}/rippledb.*" >/dev/null; then
    echo "[!] This node has a database in ${old_path}, and the new configuration uses ${new_path}."
    echo "    The node would refuse to start. Nothing has been changed."
    echo "    See 'Reset the database' in docs/operations.md."
    exit 1
  fi
fi

echo "[*] Writing ${SOURCES_PATH}"
echo "${SOURCES_LINE}" > "${SOURCES_PATH}"
apt-get update

# Written before the package, whose installation starts the service.
echo "[*] Writing service settings"
install -m 0755 -d /etc/systemd/system/xrpld.service.d /etc/needrestart/conf.d
# A stop flushes the databases to disk and has been seen to take 3 to 4.5 minutes. The packaged
# limit is 5; past it systemd kills the node halfway through.
cat > /etc/systemd/system/xrpld.service.d/10-stop-timeout.conf <<'UNIT'
[Service]
TimeoutStopSec=10min
UNIT
# Ubuntu runs needrestart after unattended upgrades and restarts whatever uses an updated library.
# For a node that is 15 minutes or more out of sync at a time nobody chose.
cat > /etc/needrestart/conf.d/xrpld.conf <<'CONF'
# The node is restarted by its operator. It keeps the old libraries until then.
$nrconf{override_rc}->{qr(^xrpld\.service$)} = 0;
CONF
systemctl daemon-reload

# --allow-change-held-packages: a second run has to get past the hold set below.
echo "[*] Installing xrpld ${XRPLD_VERSION}"
apt-get install -y --allow-change-held-packages -o Dpkg::Options::="--force-confold" \
  "xrpld${XRPLD_VERSION:+=${XRPLD_VERSION}}"
if [ "${HOLD}" = 1 ]; then
  apt-mark hold xrpld
fi

# The package starts the service on install, and an upgrade leaves the old process running. Stop it
# either way, so that the start below runs the new binary with the new configuration.
echo "[*] Stopping xrpld (this can take minutes on a node with data)"
systemctl stop xrpld

if [ -s "${config_tmp}" ]; then
  if [ -f "${CONFIG_PATH}" ]; then
    backup="${CONFIG_PATH}.$(date -u +%Y%m%dT%H%M%SZ).bak"
    cp -p "${CONFIG_PATH}" "${backup}"
    echo "[+] Previous configuration kept as ${backup}"
  fi
  install -m 0644 "${config_tmp}" "${CONFIG_PATH}"
  echo "[+] Configuration written to ${CONFIG_PATH}"
else
  echo "[*] Keeping the configuration that is in place"
fi

mkdir -p "${LOG_DIR}"
chown xrpld:xrpld "${LOG_DIR}"

echo "[*] Enabling and starting xrpld"
systemctl enable xrpld
systemctl start xrpld

echo "[*] Waiting for the node to answer"
for _ in $(seq 1 30); do
  reply=$(xrpld server_info 2>/dev/null) || true
  if [[ "${reply}" == *'"build_version"'* ]]; then
    answered=1
    break
  fi
  sleep 2
done
if [ -z "${answered:-}" ]; then
  echo "[!] The node did not answer within a minute"
  systemctl status xrpld --no-pager || true
  tail -n 20 "${LOG_DIR}/debug.log" || true
  exit 1
fi

echo "========================================"
echo " Done. The node is syncing with mainnet."
echo " State:  xrpld server_info   (server_state reaches 'full')"
echo " Log:    ${LOG_DIR}/debug.log (the service writes nothing to journald)"
echo " The first sync takes from 5 minutes to about an hour, depending on the disk."
if [ "${HOLD}" = 1 ]; then
  echo " apt will not upgrade the node: watch for releases, see docs/operations.md."
fi
echo "========================================"
