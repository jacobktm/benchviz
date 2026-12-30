#!/usr/bin/env bash
set -euo pipefail

# Simple helper to install a systemd service for BenchViz.
# Usage (from project root):
#   chmod +x install_systemd_service.sh
#   ./install_systemd_service.sh

PROJECT_ROOT_DEFAULT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -n "${BENCHVIZ_PROJECT_ROOT:-}" ]; then
  PROJECT_ROOT="$BENCHVIZ_PROJECT_ROOT"
else
  read -r -p "Path where BenchViz is installed [${PROJECT_ROOT_DEFAULT}]: " PROJECT_ROOT
  PROJECT_ROOT="${PROJECT_ROOT:-$PROJECT_ROOT_DEFAULT}"
fi

if [ ! -d "$PROJECT_ROOT" ]; then
  echo "Directory '$PROJECT_ROOT' does not exist. Creating it (you may be prompted for sudo)..."
  sudo mkdir -p "$PROJECT_ROOT"
fi

if [ ! -f "$PROJECT_ROOT/app_main.py" ]; then
  echo "No app_main.py found in '$PROJECT_ROOT'."
  echo "Please ensure BenchViz is installed there before installing the service."
  echo "Aborting."
  exit 1
fi
SERVICE_NAME="benchviz"

# Prefer benchviz for /opt/benchviz installs; else use directory owner.
DIR_OWNER="$(stat -c '%U' "$PROJECT_ROOT" 2>/dev/null || true)"
if [[ -n "${BENCHVIZ_DEFAULT_SERVICE_USER:-}" ]]; then
  DEFAULT_USER="${BENCHVIZ_DEFAULT_SERVICE_USER}"
elif [[ "$PROJECT_ROOT" == /opt/benchviz* && -n "${DIR_OWNER:-}" ]]; then
  DEFAULT_USER="${DIR_OWNER}"
elif [[ -n "${DIR_OWNER:-}" && "${DIR_OWNER}" != "root" ]]; then
  DEFAULT_USER="${DIR_OWNER}"
else
  DEFAULT_USER="benchviz"
fi

if [[ "${BENCHVIZ_NONINTERACTIVE:-}" == "1" ]]; then
  SERVICE_USER="${DEFAULT_USER}"
else
  read -r -p "System user to run BenchViz as [${DEFAULT_USER}]: " SERVICE_USER
  SERVICE_USER="${SERVICE_USER:-$DEFAULT_USER}"
fi

# Ensure the service user exists (print instructions if missing)
if ! id -u "${SERVICE_USER}" >/dev/null 2>&1; then
  echo "User '${SERVICE_USER}' does not exist."
  echo
  echo "Please create this user before installing the systemd service. For example:"
  if command -v adduser >/dev/null 2>&1; then
      echo "  sudo adduser --disabled-password --gecos \"\" ${SERVICE_USER}"
  else
      echo "  sudo useradd -m -s /bin/bash ${SERVICE_USER}"
  fi
  echo
  echo "Then re-run ./install_systemd_service.sh."
  exit 1
fi

if [[ -n "${DIR_OWNER:-}" && "${DIR_OWNER}" != "${SERVICE_USER}" ]]; then
  echo "Warning: '${PROJECT_ROOT}' is owned by '${DIR_OWNER}', not '${SERVICE_USER}'."
  echo "For service installs, run sudo ./setup.sh so files and PTS caches stay owned by benchviz."
fi

PYTHON_BIN="${PROJECT_ROOT}/venv/bin/python"
if [ ! -x "$PYTHON_BIN" ]; then
  echo "Expected virtualenv Python at ${PYTHON_BIN} but it was not found or not executable."
  echo "Run ./setup.sh first so the venv and dependencies are created."
  exit 1
fi

# Optional: keep runtime data (SQLite database, OpenBenchmarking cache, PTS clone,
# lock files) outside the application tree, e.g. /srv/hub-store/benchviz on a host
# where /srv/hub-app is the code volume.
DATA_DIR="${BENCHVIZ_DATA_DIR:-}"
if [ -z "$DATA_DIR" ] && [[ "${BENCHVIZ_NONINTERACTIVE:-}" != "1" ]]; then
  read -r -p "Data directory for database + caches [blank = ${PROJECT_ROOT}/instance]: " DATA_DIR
fi

EXTRA_UNIT_LINES=""
if [ -n "$DATA_DIR" ]; then
  mkdir -p "$DATA_DIR"
  chown "${SERVICE_USER}:${SERVICE_USER}" "$DATA_DIR"
  EXTRA_UNIT_LINES="RequiresMountsFor=${DATA_DIR}
Environment=BENCHVIZ_DATA_DIR=${DATA_DIR}"
fi

UNIT_FILE_CONTENT="[Unit]
Description=BenchViz Flask application
After=network.target
${EXTRA_UNIT_LINES}

[Service]
Type=simple
User=${SERVICE_USER}
WorkingDirectory=${PROJECT_ROOT}
ExecStart=${PYTHON_BIN} app_main.py
Restart=on-failure
RestartSec=5
Environment=PYTHONUNBUFFERED=1
Environment=BENCHVIZ_OB_LIVE_ON_COMPARE=0
Environment=BENCHVIZ_OB_LIVE_FETCH=0

[Install]
WantedBy=multi-user.target
"

echo "This script will write /etc/systemd/system/${SERVICE_NAME}.service and enable/start it."
if [ -n "$DATA_DIR" ]; then
  echo "Runtime data will live in '${DATA_DIR}' (owned by ${SERVICE_USER})."
fi
echo "You will be prompted for sudo privileges."

echo "$UNIT_FILE_CONTENT" | sudo tee "/etc/systemd/system/${SERVICE_NAME}.service" >/dev/null

sudo systemctl daemon-reload
sudo systemctl enable "${SERVICE_NAME}.service"
sudo systemctl restart "${SERVICE_NAME}.service"

echo
echo "BenchViz systemd service installed and (re)started."
echo "Check status with:"
echo "  sudo systemctl status ${SERVICE_NAME}.service"

if [[ "${BENCHVIZ_SKIP_OB_TIMER:-}" != "1" ]]; then
  echo
  read -r -p "Install periodic OpenBenchmarking cache sync timer? [Y/n]: " INSTALL_OB_TIMER
  INSTALL_OB_TIMER="${INSTALL_OB_TIMER:-Y}"
  if [[ "$INSTALL_OB_TIMER" =~ ^[Yy]?$|^$ ]]; then
    if [ -x "./install_systemd_ob_cache_timer.sh" ]; then
      BENCHVIZ_PROJECT_ROOT="${PROJECT_ROOT}" \
        BENCHVIZ_DEFAULT_SERVICE_USER="${SERVICE_USER}" \
        BENCHVIZ_OB_SYNC_INTERVAL_HOURS="24" \
        ./install_systemd_ob_cache_timer.sh
    else
      echo "install_systemd_ob_cache_timer.sh not found; skip timer or run it manually later."
    fi
  fi
fi

