#!/bin/bash
# =============================================================================
# setup.sh  —  One-command setup for Hailo-8 RTSP + HLS + Vehicle Counter
#
# Run after cloning:
#   git clone <repo-url>
#   cd rtsp-server
#   git checkout hailo-inference-counter
#   chmod +x setup.sh
#   ./setup.sh
#
# What this script does:
#   1. Builds the GStreamer pipeline binary (gst-rtsp-server)
#      - On x86_64 (dev machine): requires SDK sourced first
#      - On aarch64 (board):      builds natively
#   2. Copies web files to /var/www/html
#   3. Copies scripts to the project directory
#   4. Installs nginx config and reloads nginx
#   5. Creates HLS and API output directories with correct permissions
#   6. Creates systemd-style start/stop helper scripts
# =============================================================================

set -e   # exit on any error

RED='\033[0;31m'; GRN='\033[0;32m'; YLW='\033[1;33m'; NC='\033[0m'

info()  { echo -e "${GRN}[setup]${NC} $1"; }
warn()  { echo -e "${YLW}[warn]${NC}  $1"; }
error() { echo -e "${RED}[error]${NC} $1"; exit 1; }

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
ARCH="$(uname -m)"
info "Repo root: $REPO_DIR"
info "Architecture: $ARCH"

# ── 0. SDK check (dev machine only) ──────────────────────────────────────────
if [ "$ARCH" = "x86_64" ]; then
    if [ -z "$OECORE_TARGET_SYSROOT" ]; then
        error "SDK not sourced! Run:\n  source /opt/fsl-imx-xwayland/6.6-scarthgap/environment-setup-armv8a-poky-linux\nthen re-run setup.sh"
    fi
    info "SDK sysroot: $OECORE_TARGET_SYSROOT"
fi

# ── 1. Build ──────────────────────────────────────────────────────────────────
info "Building gst-rtsp-server..."
cd "$REPO_DIR"
make clean && make || error "Build failed. Check compiler and library paths."
info "Build OK → $REPO_DIR/gst-rtsp-server"

# ── 2. Web files ──────────────────────────────────────────────────────────────
# Only deploy web files when running on the board
if [ "$ARCH" = "aarch64" ]; then
    info "Deploying web files to /var/www/html..."
    sudo mkdir -p /var/www/html/hls
    sudo mkdir -p /var/www/html/api
    sudo cp "$REPO_DIR/web/index.html" /var/www/html/index.html

    # set permissions so our user can write HLS segments and API JSON
    sudo chown -R "$USER:$USER" /var/www/html/hls
    sudo chown -R "$USER:$USER" /var/www/html/api
    sudo chmod 755 /var/www/html/hls /var/www/html/api
    info "Web files deployed"
else
    warn "Skipping web file deploy (not on board — will deploy via rsync/deploy.sh)"
fi

# ── 3. nginx config ───────────────────────────────────────────────────────────
if [ "$ARCH" = "aarch64" ]; then
    info "Installing nginx config..."
    NGINX_CONF="$REPO_DIR/nginx/hailo-rtsp.conf"

    # Detect nginx layout: prefer conf.d (Yocto/imx-image-full), fall back to sites-available (Debian/Ubuntu)
    if [ -d /etc/nginx/conf.d ]; then
        # ── Yocto / conf.d style ──────────────────────────────────────────────
        info "  nginx layout: conf.d style"
        sudo cp "$NGINX_CONF" /etc/nginx/conf.d/hailo-rtsp.conf

    elif [ -d /etc/nginx/sites-available ]; then
        # ── Debian/Ubuntu sites-available style ──────────────────────────────
        info "  nginx layout: sites-available style"
        NGINX_AVAIL="/etc/nginx/sites-available/hailo-rtsp"
        NGINX_ENABLED="/etc/nginx/sites-enabled/hailo-rtsp"

        sudo cp "$NGINX_CONF" "$NGINX_AVAIL"

        # disable default site if it conflicts on port 8080
        if [ -f /etc/nginx/sites-enabled/default ]; then
            warn "  Disabling default nginx site (may conflict on port 8080)"
            sudo rm -f /etc/nginx/sites-enabled/default
        fi

        sudo ln -sf "$NGINX_AVAIL" "$NGINX_ENABLED"

    else
        # ── No nginx config dir found — create conf.d ─────────────────────────
        warn "  No nginx config dir found — creating /etc/nginx/conf.d/"
        sudo mkdir -p /etc/nginx/conf.d
        sudo cp "$NGINX_CONF" /etc/nginx/conf.d/hailo-rtsp.conf
    fi

    # test config before reloading
    sudo nginx -t || error "nginx config test failed — check $NGINX_CONF"

    # reload or start nginx
    if systemctl is-active --quiet nginx 2>/dev/null; then
        sudo systemctl reload nginx
    elif systemctl is-enabled --quiet nginx 2>/dev/null; then
        sudo systemctl start nginx
    else
        sudo nginx || warn "nginx start failed — start it manually with: sudo nginx"
    fi
    info "nginx configured and running"

else
    warn "Skipping nginx config install (not on board)"
    warn "  → nginx config will be deployed by deploy.sh or baked into the Yocto image"
fi

# ── 4. Scripts ────────────────────────────────────────────────────────────────
info "Setting script permissions..."
chmod +x "$REPO_DIR/scripts/live_counts.py"
chmod +x "$REPO_DIR/scripts/line_server.py"

# ── 5. Generate start/stop scripts ───────────────────────────────────────────
info "Generating run.sh and stop.sh..."

cat > "$REPO_DIR/run.sh" << 'EOF'
#!/bin/bash
# Start all components: inference pipeline + counter + line server
cd "$(dirname "$0")"

# ── Optional: accept model and source overrides ──────────────────────────────
# Usage: ./run.sh [model.hef] [rtsp://... or /path/to/video.mp4]
MODEL="${1:-models/yolov8s.hef}"
SOURCE="${2:-}"   # empty = use whatever is compiled into gst-rtsp-server default

export HAILO_MODEL="$MODEL"
[ -n "$SOURCE" ] && export HAILO_SOURCE="$SOURCE"

echo "[run] Model:  $MODEL"
[ -n "$SOURCE" ] && echo "[run] Source: $SOURCE"

echo "[run] Starting gst-rtsp-server..."
./gst-rtsp-server &
GST_PID=$!
echo "  PID: $GST_PID"

sleep 2   # wait for pipeline to produce first frames

echo "[run] Starting line_server.py (port 8081)..."
python3 scripts/line_server.py &
LS_PID=$!
echo "  PID: $LS_PID"

echo "[run] Starting live_counts.py..."
python3 scripts/live_counts.py &
LC_PID=$!
echo "  PID: $LC_PID"

BOARD_IP=$(hostname -I | awk '{print $1}')
echo ""
echo "  RTSP stream   : rtsp://${BOARD_IP}:8554/test"
echo "  Web dashboard : http://${BOARD_IP}:8080"
echo "  JSON output   : /tmp/inference_results.json"
echo "  API counts    : /var/www/html/api/counts.json"
echo ""
echo "  Stop with: ./stop.sh   or   Ctrl+C"

# save PIDs for stop.sh
echo "$GST_PID $LS_PID $LC_PID" > /tmp/hailo_pids

# wait for gst-rtsp-server (main process)
wait $GST_PID
EOF

cat > "$REPO_DIR/stop.sh" << 'EOF'
#!/bin/bash
echo "[stop] Stopping all Hailo components..."
pkill -f gst-rtsp-server 2>/dev/null && echo "  gst-rtsp-server stopped" || true
pkill -f live_counts.py  2>/dev/null && echo "  live_counts.py stopped"  || true
pkill -f line_server.py  2>/dev/null && echo "  line_server.py stopped"  || true
rm -f /tmp/hailo_pids
echo "[stop] Done"
EOF

chmod +x "$REPO_DIR/run.sh" "$REPO_DIR/stop.sh"

# ── 6. Deploy script (for dev machine use) ────────────────────────────────────
if [ "$ARCH" = "x86_64" ]; then
    cat > "$REPO_DIR/deploy.sh" << 'EOF'
#!/bin/bash
# deploy.sh — rsync cross-compiled binary + assets to the board
BOARD_IP="${1:-}"
if [ -z "$BOARD_IP" ]; then
    echo "Usage: ./deploy.sh <board-ip>"
    echo "  e.g: ./deploy.sh 192.168.1.100"
    exit 1
fi

DEPLOY_DIR=/opt/hailo-rtsp
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

echo "→ Deploying to root@${BOARD_IP}:${DEPLOY_DIR} ..."
ssh root@$BOARD_IP "mkdir -p ${DEPLOY_DIR}/{models,scripts,web,nginx,uploads}"


echo "→ Copying binary and scripts..."
scp "$SCRIPT_DIR/gst-rtsp-server"       root@$BOARD_IP:${DEPLOY_DIR}/
scp "$SCRIPT_DIR/run.sh"                root@$BOARD_IP:${DEPLOY_DIR}/
scp "$SCRIPT_DIR/stop.sh"               root@$BOARD_IP:${DEPLOY_DIR}/
scp "$SCRIPT_DIR/scripts/"*.py          root@$BOARD_IP:${DEPLOY_DIR}/scripts/
scp "$SCRIPT_DIR/web/index.html"        root@$BOARD_IP:${DEPLOY_DIR}/web/
scp "$SCRIPT_DIR/nginx/hailo-rtsp.conf" root@$BOARD_IP:${DEPLOY_DIR}/nginx/
scp "$SCRIPT_DIR/models/"*.hef          root@$BOARD_IP:${DEPLOY_DIR}/models/

# Also add the web root copy at the end:
ssh root@$BOARD_IP "cp ${DEPLOY_DIR}/web/index.html /var/www/html/index.html && \
    chown www:www /var/www/html/index.html && \
    chown -R www:www /var/www/html && \
    chmod 777 /var/www/html/hls /var/www/html/api"


echo "→ Setting permissions..."
ssh root@$BOARD_IP "chmod +x ${DEPLOY_DIR}/gst-rtsp-server ${DEPLOY_DIR}/run.sh ${DEPLOY_DIR}/stop.sh ${DEPLOY_DIR}/scripts/*.py"

echo "→ Installing nginx config on board..."
ssh root@$BOARD_IP "mkdir -p /etc/nginx/conf.d && cp ${DEPLOY_DIR}/nginx/hailo-rtsp.conf /etc/nginx/conf.d/hailo-rtsp.conf && nginx -t && (systemctl reload nginx || nginx -s reload)"

echo ""
echo "✓ Deploy complete!"
echo "  SSH in:  ssh root@${BOARD_IP}"
echo "  Run:     cd ${DEPLOY_DIR} && ./run.sh"
EOF
    chmod +x "$REPO_DIR/deploy.sh"
    info "Generated deploy.sh → use: ./deploy.sh <board-ip>"
fi

# ── 7. Done ───────────────────────────────────────────────────────────────────
echo ""
echo -e "${GRN}╔══════════════════════════════════════════════════════╗${NC}"
echo -e "${GRN}║           Setup complete!                            ║${NC}"
echo -e "${GRN}╠══════════════════════════════════════════════════════╣${NC}"
if [ "$ARCH" = "x86_64" ]; then
echo -e "${GRN}║  Binary built (cross-compiled for aarch64)           ║${NC}"
echo -e "${GRN}║  Deploy to board: ./deploy.sh <board-ip>             ║${NC}"
echo -e "${GRN}║  Then on board:   cd /opt/hailo-rtsp && ./run.sh     ║${NC}"
else
echo -e "${GRN}║  Start:   ./run.sh [model.hef] [source]              ║${NC}"
echo -e "${GRN}║  Stop:    ./stop.sh                                  ║${NC}"
fi
echo -e "${GRN}║  Rebuild: make clean && make                         ║${NC}"
echo -e "${GRN}╚══════════════════════════════════════════════════════╝${NC}"
echo ""