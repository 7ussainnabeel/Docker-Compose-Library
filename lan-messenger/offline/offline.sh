#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUNDLE_DIR="$SCRIPT_DIR/bundle"

usage() {
  echo "Usage:"
  echo "  $0 prepare"
  echo "  $0 run docker"
  echo "  $0 run npm"
  exit 1
}

prepare() {
  mkdir -p "$BUNDLE_DIR"
  echo "[offline] Building frontend and installing dependencies..."
  (cd "$ROOT_DIR/frontend" && npm install && npm run build)
  (cd "$ROOT_DIR/backend" && npm install)

  echo "[offline] Packing npm tarballs..."
  mkdir -p "$BUNDLE_DIR/npm"
  cp -R "$ROOT_DIR/backend/node_modules" "$BUNDLE_DIR/npm/backend_node_modules"
  cp -R "$ROOT_DIR/frontend/dist" "$BUNDLE_DIR/frontend_dist"

  if command -v docker >/dev/null 2>&1; then
    echo "[offline] Building and saving Docker image..."
    docker build -t lan-messenger:offline "$ROOT_DIR"
    docker save lan-messenger:offline | gzip > "$BUNDLE_DIR/lan-messenger-image.tar.gz"
  else
    echo "[offline] Docker not found; skipped Docker image export."
  fi

  echo "[offline] Bundle ready in $BUNDLE_DIR"
}

run_docker() {
  local tar_file="$BUNDLE_DIR/lan-messenger-image.tar.gz"
  if [ ! -f "$tar_file" ]; then
    echo "Missing $tar_file. Run '$0 prepare' while online first."
    exit 1
  fi
  echo "[offline] Loading Docker image..."
  gunzip -c "$tar_file" | docker load
  docker run -d --name lan-messenger --restart unless-stopped \
    -p 3000:3000 \
    -v lan_messenger_data:/app/data \
    lan-messenger:offline
  echo "[offline] Running on http://localhost:3000"
}

run_npm() {
  if [ -d "$BUNDLE_DIR/frontend_dist" ]; then
    rm -rf "$ROOT_DIR/backend/public"
    cp -R "$BUNDLE_DIR/frontend_dist" "$ROOT_DIR/backend/public"
  fi
  if [ -d "$BUNDLE_DIR/npm/backend_node_modules" ] && [ ! -d "$ROOT_DIR/backend/node_modules" ]; then
    cp -R "$BUNDLE_DIR/npm/backend_node_modules" "$ROOT_DIR/backend/node_modules"
  fi
  echo "[offline] Starting backend in integrated mode..."
  cd "$ROOT_DIR/backend"
  exec npm start
}

CMD="${1:-}"
SUB="${2:-}"

case "$CMD" in
  prepare)
    prepare
    ;;
  run)
    case "$SUB" in
      docker) run_docker ;;
      npm) run_npm ;;
      *) usage ;;
    esac
    ;;
  *)
    usage
    ;;
esac

