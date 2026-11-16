#!/usr/bin/env bash
# Install a mainnet xrpld from the XRP Ledger Foundation packages on a Debian or Ubuntu host.
#
#   sudo bash scripts/setup-mainnet.sh
#   sudo CONFIG_URL=https://files.example.org/xrpl/rippled-light.cfg bash scripts/setup-mainnet.sh
#   sudo XRPLD_VERSION=3.4.1-2 bash scripts/setup-mainnet.sh
set -euo pipefail

# The script is also run from cloud-init and CI, where no one answers a debconf prompt.
export DEBIAN_FRONTEND="${DEBIAN_FRONTEND:-noninteractive}"

# Where to fetch the node configuration from. Leave it empty to keep the configuration the
# package ships, which is a working node that simply keeps more history than most deployments
# want. Publish one of the files from configs/ and point this at it.
CONFIG_URL="${CONFIG_URL:-}"
# Empty installs whatever deb-stable holds today. Set it (e.g. 3.4.1-2) when several hosts must
# run the same build; docker/Dockerfile pins the same way.
XRPLD_VERSION="${XRPLD_VERSION:-}"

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
echo " Config source: ${CONFIG_URL:-packaged default}"
echo " xrpld version: ${XRPLD_VERSION:-newest in deb-stable}"
echo "========================================"

if [ "$(id -u)" -ne 0 ]; then
  echo "[!] Run this script as root:"
  echo "    sudo bash setup-mainnet.sh"
  exit 1
fi

echo "[*] Installing prerequisites"
apt-get update
apt-get install -y ca-certificates curl gnupg

echo "[*] Fetching the signing key"
install -m 0755 -d /etc/apt/keyrings
key_tmp=$(mktemp)
trap 'rm -f "${key_tmp}"' EXIT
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

echo "[*] Writing ${SOURCES_PATH}"
echo "${SOURCES_LINE}" > "${SOURCES_PATH}"
apt-get update

if [ -n "${XRPLD_VERSION}" ]; then
  echo "[*] Installing xrpld ${XRPLD_VERSION}"
  apt-get install -y "xrpld=${XRPLD_VERSION}"
else
  echo "[*] Installing xrpld"
  apt-get install -y xrpld
fi

# The package starts the service on install; stop it so it does not sync with a configuration
# that is about to be replaced.
systemctl stop xrpld || true
mkdir -p /etc/xrpld

if [ -n "${CONFIG_URL}" ]; then
  echo "[*] Fetching the configuration from ${CONFIG_URL}"
  if ! curl -fsSL "${CONFIG_URL}" -o "${CONFIG_PATH}"; then
    echo "[!] Could not download the configuration from ${CONFIG_URL}"
    echo "    The URL has to serve the file as plain text over HTTPS."
    exit 1
  fi
  echo "[+] Configuration written to ${CONFIG_PATH}"
else
  echo "[*] No CONFIG_URL given, keeping the configuration the package installed"
fi

mkdir -p "${LOG_DIR}"
chown xrpld:xrpld "${LOG_DIR}"

echo "[*] Enabling and starting xrpld"
systemctl enable xrpld
systemctl start xrpld

sleep 5
systemctl status xrpld --no-pager || true

echo "[*] server_info:"
xrpld server_info || echo "[!] xrpld server_info failed; check the log: journalctl -u xrpld -f"

echo "========================================"
echo " Done. The node is syncing with mainnet."
echo " Admin RPC: http://127.0.0.1:5005 (local only in the shipped profiles)"
echo " WebSocket: ws://<server>:6006 (if the profile exposes it)"
echo " Log:       journalctl -u xrpld -f"
echo " Sync takes 15-20 minutes on the light profile; server_state reaches 'full'."
echo "========================================"
