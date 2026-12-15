#!/usr/bin/env bash
set -euo pipefail

# Install or update DropDeck as a systemd service on Raspberry Pi / Debian Linux.
# Usage: sudo ./install.sh [/path/to/dropdeck-linux-arm64]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BINARY_SRC="${1:-}"
BINARY_DST="/usr/local/bin/dropdeck"
DATA_DIR="/var/lib/dropdeck"
ENV_DIR="/etc/dropdeck"
ENV_FILE="${ENV_DIR}/dropdeck.env"
SERVICE_DST="/etc/systemd/system/dropdeck.service"

if [[ "${EUID}" -ne 0 ]]; then
  echo "Error: please run as root (e.g. sudo $0 $*)" >&2
  exit 1
fi

if [[ -z "${BINARY_SRC}" ]]; then
  for candidate in \
    "${SCRIPT_DIR}/../../dist/dropdeck-linux-arm64" \
    "${SCRIPT_DIR}/../../backend/bin/dropdeck-linux-arm64" \
    "./dropdeck-linux-arm64" \
    "./dropdeck"; do
    if [[ -f "${candidate}" ]]; then
      BINARY_SRC="${candidate}"
      break
    fi
  done
fi

if [[ -z "${BINARY_SRC}" || ! -f "${BINARY_SRC}" ]]; then
  echo "Error: DropDeck binary not found. Pass its path as the first argument:" >&2
  echo "  sudo $0 /path/to/dropdeck-linux-arm64" >&2
  exit 1
fi

if ! id -u dropdeck >/dev/null 2>&1; then
  useradd --system --home-dir "${DATA_DIR}" --shell /usr/sbin/nologin dropdeck
fi
usermod -aG audio dropdeck
usermod -aG cdrom dropdeck || true

mkdir -p "${DATA_DIR}" "${ENV_DIR}"
chown -R dropdeck:dropdeck "${DATA_DIR}"
chmod 750 "${DATA_DIR}"

install -m 755 "${BINARY_SRC}" "${BINARY_DST}"
install -m 644 "${SCRIPT_DIR}/dropdeck.service" "${SERVICE_DST}"

if [[ ! -f "${ENV_FILE}" ]]; then
  install -m 644 "${SCRIPT_DIR}/dropdeck.env.example" "${ENV_FILE}"
  echo "Created ${ENV_FILE} from example. Edit it to customize port or ALSA device."
fi

systemctl daemon-reload
systemctl enable --now dropdeck

echo "DropDeck service installed and started."
echo "Check status: sudo systemctl status dropdeck"
echo "View logs:    sudo journalctl -u dropdeck -f"
