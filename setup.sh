#!/usr/bin/env bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

cd "$PROJECT_ROOT"

echo
read -r -p "Is this a system-wide/service install (you plan to run BenchViz via systemd)? [y/N]: " INSTALL_AS_SERVICE
INSTALL_AS_SERVICE="${INSTALL_AS_SERVICE:-N}"

INSTALL_ROOT="$PROJECT_ROOT"

if [[ "$INSTALL_AS_SERVICE" =~ ^[Yy]$ ]]; then
  if [ "$EUID" -ne 0 ]; then
    echo "For a service install, please re-run this script with sudo so it can set up systemd cleanly:"
    echo "  sudo ./setup.sh"
    exit 1
  fi

  # Ask where BenchViz should be installed for the service
  DEFAULT_INSTALL_ROOT="/opt/benchviz"
  read -r -p "Target install path for BenchViz [${DEFAULT_INSTALL_ROOT}]: " INSTALL_ROOT
  INSTALL_ROOT="${INSTALL_ROOT:-$DEFAULT_INSTALL_ROOT}"
  SERVICE_USER="benchviz"

  # Runtime data (database, OpenBenchmarking cache, PTS clone) can live on a separate
  # volume from the application, e.g. /srv/hub-app/benchviz + /srv/hub-store/benchviz.
  DEFAULT_DATA_ROOT="${INSTALL_ROOT}/instance"
  read -r -p "Data directory for database + caches [${DEFAULT_DATA_ROOT}]: " DATA_ROOT
  DATA_ROOT="${DATA_ROOT:-$DEFAULT_DATA_ROOT}"
  export BENCHVIZ_DATA_DIR="$DATA_ROOT"

  if ! id -u "${SERVICE_USER}" >/dev/null 2>&1; then
    echo "Creating service user '${SERVICE_USER}'..."
    if command -v adduser >/dev/null 2>&1; then
      adduser --disabled-password --gecos "" "${SERVICE_USER}"
    else
      useradd -m -s /bin/bash "${SERVICE_USER}"
    fi
  fi

  echo "Installing BenchViz files to '$INSTALL_ROOT' (owner: ${SERVICE_USER})..."
  mkdir -p "$INSTALL_ROOT"
  chown "${SERVICE_USER}:${SERVICE_USER}" "$INSTALL_ROOT"

  if [ "$DATA_ROOT" != "${INSTALL_ROOT}/instance" ]; then
    echo "Preparing data directory '$DATA_ROOT' (owner: ${SERVICE_USER})..."
    mkdir -p "$DATA_ROOT"
    chown "${SERVICE_USER}:${SERVICE_USER}" "$DATA_ROOT"
  fi

  RSYNC_CHOWN=()
  if rsync --help 2>&1 | grep -q -- '--chown'; then
    RSYNC_CHOWN=(--chown="${SERVICE_USER}:${SERVICE_USER}")
  fi

  # With data on a separate volume, never carry the leftover in-tree instance/ dir over.
  RSYNC_EXCLUDES=(--exclude 'venv' --exclude '.git' --exclude 'instance/benchmarks.db' --exclude 'benchmarks/*.xml')
  if [ "$DATA_ROOT" != "${INSTALL_ROOT}/instance" ]; then
    RSYNC_EXCLUDES+=(--exclude 'instance')
  fi

  if command -v rsync >/dev/null 2>&1; then
    rsync -a "${RSYNC_CHOWN[@]}" "${RSYNC_EXCLUDES[@]}" \
      "$PROJECT_ROOT"/ "$INSTALL_ROOT"/
    if [ "${#RSYNC_CHOWN[@]}" -eq 0 ]; then
      chown -R "${SERVICE_USER}:${SERVICE_USER}" "$INSTALL_ROOT"
    fi
  else
    cp -a "$PROJECT_ROOT"/. "$INSTALL_ROOT"/
    rm -rf "$INSTALL_ROOT/venv" "$INSTALL_ROOT/.git"
    rm -f "$INSTALL_ROOT/instance/benchmarks.db" 2>/dev/null || true
    rm -f "$INSTALL_ROOT"/benchmarks/*.xml 2>/dev/null || true
    if [ "$DATA_ROOT" != "${INSTALL_ROOT}/instance" ]; then
      rm -rf "$INSTALL_ROOT/instance"
    fi
    chown -R "${SERVICE_USER}:${SERVICE_USER}" "$INSTALL_ROOT"
  fi

  PROJECT_ROOT="$INSTALL_ROOT"
  cd "$PROJECT_ROOT"
fi

# Ensure python3-pip is available
if ! command -v pip3 >/dev/null 2>&1; then
  echo "python3-pip is not installed."
  echo "Please install it, for example on Ubuntu/Debian:"
  echo "  sudo apt install python3-pip"
  exit 1
fi

# Ensure python3-venv is available
if ! python3 -m venv --help >/dev/null 2>&1; then
  echo "python3-venv is not installed or Python's venv module is unavailable."
  echo "Please install it, for example on Ubuntu/Debian:"
  echo "  sudo apt install python3-venv"
  exit 1
fi

if [ ! -d "venv" ]; then
  if [[ "${INSTALL_AS_SERVICE:-N}" =~ ^[Yy]$ ]]; then
    sudo -u "${SERVICE_USER}" python3 -m venv venv
  else
    python3 -m venv venv
  fi
fi

if [[ "${INSTALL_AS_SERVICE:-N}" =~ ^[Yy]$ ]]; then
  sudo -u "${SERVICE_USER}" "$PROJECT_ROOT/venv/bin/pip" install --upgrade pip
  sudo -u "${SERVICE_USER}" "$PROJECT_ROOT/venv/bin/pip" install -r requirements.txt
else
  source venv/bin/activate
  pip install --upgrade pip
  pip install -r requirements.txt
fi

echo "Environment ready. To run the app:"
echo "  cd \"$PROJECT_ROOT\""
echo "  source venv/bin/activate"
echo "  python app_main.py"

if [[ "$INSTALL_AS_SERVICE" =~ ^[Yy]$ ]]; then
  echo
  echo "=== System-wide service setup ==="

  # Runtime deps for Phoronix Test Suite ob-cache sync (git clone + phoronix-test-suite).
  if command -v apt-get >/dev/null 2>&1; then
    echo "Installing git and php-cli (OpenBenchmarking cache sync)..."
    apt-get install -y git php-cli
  else
    missing=()
    command -v git >/dev/null 2>&1 || missing+=("git")
    command -v php >/dev/null 2>&1 || missing+=("php-cli")
    if [ "${#missing[@]}" -gt 0 ]; then
      echo "Missing packages: ${missing[*]}"
      echo "Install them before continuing (e.g. on Debian/Ubuntu: sudo apt install git php-cli)."
      exit 1
    fi
  fi

  echo
  echo "Installing BenchViz as a systemd service..."
  if [ ! -x "./install_systemd_service.sh" ]; then
    echo "install_systemd_service.sh not found or not executable. Aborting service setup."
    exit 1
  fi

  BENCHVIZ_PROJECT_ROOT="$PROJECT_ROOT" \
    BENCHVIZ_DEFAULT_SERVICE_USER="$SERVICE_USER" \
    BENCHVIZ_DATA_DIR="$DATA_ROOT" \
    BENCHVIZ_NONINTERACTIVE=1 \
    BENCHVIZ_SKIP_OB_TIMER=1 \
    ./install_systemd_service.sh

  echo
  echo "Pausing benchviz.service briefly for data directory maintenance..."
  systemctl stop benchviz.service || true

  echo
  echo "Preparing data directory ownership..."
  # Prior failed runs may have left root-owned files in the data dir (git dubious ownership).
  mkdir -p "${DATA_ROOT}/pts-user"
  chown -R "${SERVICE_USER}:${SERVICE_USER}" "${DATA_ROOT}"
  # Remove PTS dirs from older BenchViz bug (PTS_USER_PATH_OVERRIDE missing trailing slash).
  for stale in \
    pts-useropenbenchmarking.org \
    pts-usertest-profiles \
    pts-usertest-suites \
    pts-userdownload-cache \
    pts-usermodules \
    pts-usermodules-data \
    pts-usercore.pt2so \
    pts-usergraph-config.json \
    pts-useruser-config.xml; do
    rm -rf "${DATA_ROOT}/${stale}" 2>/dev/null || true
  done

  echo
  echo "Starting benchviz.service (insights rebuild runs alongside it via SQLite WAL)..."
  systemctl start benchviz.service || true

  echo
  echo "Seeding OpenBenchmarking cache (git mirror + index; live OB fetch runs on compare/timer)..."
  if ! sudo -u "${SERVICE_USER}" bash -c "
    cd \"${PROJECT_ROOT}\" &&
    export FLASK_APP=\"${PROJECT_ROOT}/app_main.py\" &&
    export BENCHVIZ_DATA_DIR=\"${DATA_ROOT}\" &&
    \"${PROJECT_ROOT}/venv/bin/python\" -m flask sync-openbenchmarking-cache --skip-live-fetch
  "; then
    echo "Warning: OpenBenchmarking cache seed failed (check git/network/php)."
    echo "You can retry after setup with:"
    echo "  sudo -u ${SERVICE_USER} bash -c 'cd ${PROJECT_ROOT} && FLASK_APP=app_main.py venv/bin/python -m flask sync-openbenchmarking-cache --skip-live-fetch'"
  fi

  echo
  echo "Rebuilding performance insights (incremental; runs alongside benchviz.service)..."
  if ! sudo -u "${SERVICE_USER}" env BENCHVIZ_DATA_DIR="${DATA_ROOT}" nice -n 10 bash "${PROJECT_ROOT}/scripts/rebuild_insights.sh"; then
    echo "Warning: Insights rebuild failed (database may be empty, locked, or missing ML dependencies)."
    echo "Retry after uploads with:"
    echo "  sudo systemctl start benchviz-rebuild-insights.service"
    echo "Or: sudo -u ${SERVICE_USER} env BENCHVIZ_DATA_DIR=${DATA_ROOT} bash -c 'cd ${PROJECT_ROOT} && venv/bin/python -m flask rebuild-all-insights'"
    echo "Full rebuild: add --full or set BENCHVIZ_INSIGHTS_REBUILD_FULL=1"
  fi

  echo
  echo "Installing periodic OpenBenchmarking cache sync timer (every 24h)..."
  BENCHVIZ_PROJECT_ROOT="$PROJECT_ROOT" \
    BENCHVIZ_DEFAULT_SERVICE_USER="$SERVICE_USER" \
    BENCHVIZ_DATA_DIR="$DATA_ROOT" \
    BENCHVIZ_OB_SYNC_INTERVAL_HOURS="24" \
    ./install_systemd_ob_cache_timer.sh

  echo
  echo "Installing periodic insights rebuild timer (every 1h; safe while benchviz is running)..."
  BENCHVIZ_PROJECT_ROOT="$PROJECT_ROOT" \
    BENCHVIZ_DEFAULT_SERVICE_USER="$SERVICE_USER" \
    BENCHVIZ_DATA_DIR="$DATA_ROOT" \
    BENCHVIZ_INSIGHTS_REBUILD_INTERVAL_HOURS="1" \
    ./install_systemd_insights_timer.sh

  echo
  echo "Service setup complete."
  echo "  App directory:  ${PROJECT_ROOT}"
  echo "  Data directory: ${DATA_ROOT}"
  echo "  sudo systemctl status benchviz.service"
  echo "  sudo systemctl status benchviz-sync-ob-cache.timer"
  echo "  sudo systemctl status benchviz-rebuild-insights.timer"
  echo "  sudo systemctl start benchviz-sync-ob-cache.service      # manual OB refresh"
  echo "  sudo systemctl start benchviz-rebuild-insights.service   # manual insights rebuild"
else
  echo
  echo "Skipping systemd service installation."
fi

