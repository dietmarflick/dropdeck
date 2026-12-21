#!/usr/bin/env bash
set -euo pipefail

# One-line installer and updater for the DropDeck backend (Linux arm64 / amd64 / armv7).
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/dietmarflick/dropdeck/main/deploy/install-latest.sh | sudo bash
# Optional env vars:
#   DROPDECK_REPO="dietmarflick/dropdeck"
#   DROPDECK_VERSION="latest"   # or e.g. "v0.2.0"

REPO="${DROPDECK_REPO:-dietmarflick/dropdeck}"
VERSION="${DROPDECK_VERSION:-latest}"
BINARY_DST="/usr/local/bin/dropdeck"
DATA_DIR="/var/lib/dropdeck"
ENV_DIR="/etc/dropdeck"
ENV_FILE="${ENV_DIR}/dropdeck.env"
SERVICE_DST="/etc/systemd/system/dropdeck.service"

if [[ "${EUID}" -ne 0 ]]; then
  echo "Error: please run as root (e.g. curl -fsSL ... | sudo bash)" >&2
  exit 1
fi

for cmd in curl sha256sum systemctl; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "Error: required command '${cmd}' not found." >&2
    exit 1
  fi
done

ARCH_RAW="$(uname -m)"
case "${ARCH_RAW}" in
  aarch64|arm64)
    ASSET_NAME="dropdeck-linux-arm64"
    ;;
  armv7l|armv7)
    ASSET_NAME="dropdeck-linux-armv7"
    ;;
  x86_64|amd64)
    ASSET_NAME="dropdeck-linux-amd64"
    ;;
  *)
    echo "Error: unsupported CPU architecture '${ARCH_RAW}' (supported: arm64/aarch64, armv7l/armv7, x86_64/amd64)." >&2
    exit 1
    ;;
esac

if [[ "${VERSION}" == "latest" ]]; then
  BASE_URL="https://github.com/${REPO}/releases/latest/download"
else
  BASE_URL="https://github.com/${REPO}/releases/download/${VERSION}"
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

echo "Downloading ${ASSET_NAME} (${VERSION}) from ${REPO}..."
curl -fsSL "${BASE_URL}/${ASSET_NAME}" -o "${TMP_DIR}/${ASSET_NAME}"

if curl -fsSL "${BASE_URL}/SHA256SUMS.txt" -o "${TMP_DIR}/SHA256SUMS.txt" 2>/dev/null; then
  echo "Verifying SHA-256 checksum..."
  (
    cd "${TMP_DIR}"
    grep -F " ${ASSET_NAME}" SHA256SUMS.txt | sha256sum -c -
  )
else
  echo "Warning: SHA256SUMS.txt not found for release ${VERSION}; skipping checksum verification."
fi

if ! id -u dropdeck >/dev/null 2>&1; then
  useradd --system --home-dir "${DATA_DIR}" --shell /usr/sbin/nologin dropdeck
fi
usermod -aG audio dropdeck || true
usermod -aG cdrom dropdeck || true

mkdir -p "${DATA_DIR}" "${ENV_DIR}"
chown -R dropdeck:dropdeck "${DATA_DIR}"
chmod 750 "${DATA_DIR}"

WAS_ACTIVE=false
if systemctl is-active --quiet dropdeck 2>/dev/null; then
  WAS_ACTIVE=true
  systemctl stop dropdeck
fi

install -m 755 "${TMP_DIR}/${ASSET_NAME}" "${BINARY_DST}"

cat > "${SERVICE_DST}" <<'EOF'
[Unit]
Description=DropDeck Remote Audio Player & Music Server
After=network-online.target sound.target
Wants=network-online.target

[Service]
Type=simple
User=dropdeck
Group=dropdeck
SupplementaryGroups=audio cdrom
EnvironmentFile=-/etc/dropdeck/dropdeck.env
WorkingDirectory=/var/lib/dropdeck
ExecStart=/usr/local/bin/dropdeck
Restart=on-failure
RestartSec=3

NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=/var/lib/dropdeck

[Install]
WantedBy=multi-user.target
EOF
chmod 644 "${SERVICE_DST}"

if [[ ! -f "${ENV_FILE}" ]]; then
  cat > "${ENV_FILE}" <<'EOF'
# DropDeck environment configuration
DROPDECK_ADDR=:8877
DROPDECK_DATA_DIR=/var/lib/dropdeck
DROPDECK_SAMPLE_RATE=44100
DROPDECK_ALSA_DEVICE=default
# DROPDECK_ALSA_MIXER=Master
DROPDECK_DISCOVERY_PORT=8877
DROPDECK_NOOP_PLAYER=false
DROPDECK_CD_DEVICE=auto
DROPDECK_FFMPEG_PATH=ffmpeg
DROPDECK_CD_IMPORT_FORMAT=opus
DROPDECK_CD_IMPORT_BITRATE=160
DROPDECK_CD_IMPORT_TAG=CD-Import
EOF
  chmod 644 "${ENV_FILE}"
  echo "Created ${ENV_FILE} with default settings (port 8877)."
else
  echo "Preserving existing ${ENV_FILE}."
fi

systemctl daemon-reload
systemctl enable dropdeck
if [[ "${WAS_ACTIVE}" == "true" ]]; then
  systemctl restart dropdeck
  echo "DropDeck updated and restarted."
else
  systemctl start dropdeck
  echo "DropDeck installed and started."
fi

echo "Check status: sudo systemctl status dropdeck"
echo "View logs:    sudo journalctl -u dropdeck -f"
