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
info "Repo root: $REPO_DIR"

# ── 1. Build ──────────────────────────────────────────────────────────────────
info "Building gst-rtsp-server..."
cd "$REPO_DIR"
make clean && make || error "Build failed. Check compiler and library paths."
info "Build OK → $REPO_DIR/gst-rtsp-server"

# ── 2. Web files ──────────────────────────────────────────────────────────────
info "Deploying web files to /var/www/html..."
sudo mkdir -p /var/www/html/hls
sudo mkdir -p /var/www/html/api
sudo cp "$REPO_DIR/web/index.html" /var/www/html/index.html

# set permissions so our user can write HLS segments and API JSON
sudo chown -R "$USER:$USER" /var/www/html/hls
sudo chown -R "$USER:$USER" /var/www/html/api
sudo chmod 755 /var/www/html/hls /var/www/html/api
info "Web files deployed"

# ── 3. nginx config ───────────────────────────────────────────────────────────
info "Installing nginx config..."
NGINX_CONF="$REPO_DIR/nginx/hailo-rtsp.conf"
NGINX_AVAIL="/etc/nginx/sites-available/hailo-rtsp"
NGINX_ENABLED="/etc/nginx/sites-enabled/hailo-rtsp"

sudo cp "$NGINX_CONF" "$NGINX_AVAIL"

# disable default site if it conflicts on port 8080
if [ -f /etc/nginx/sites-enabled/default ]; then
    warn "Disabling default nginx site (conflicts on port 8080)"
    sudo rm -f /etc/nginx/sites-enabled/default
fi

# enable our site
sudo ln -sf "$NGINX_AVAIL" "$NGINX_ENABLED"

# test config before reloading
sudo nginx -t || error "nginx config test failed"
sudo nginx -s reload || sudo systemctl start nginx
info "nginx configured and running"

# ── 4. Scripts ────────────────────────────────────────────────────────────────
info "Setting script permissions..."
chmod +x "$REPO_DIR/scripts/live_counts.py"
chmod +x "$REPO_DIR/scripts/line_server.py"

# ── 5. Generate start/stop scripts ───────────────────────────────────────────
info "Generating run.sh and stop.sh..."

cat > "$REPO_DIR/run.sh" << EOF
#!/bin/bash
# Start all components: inference pipeline + counter + line server
cd "\$(dirname "\$0")"

echo "[run] Starting gst-rtsp-server..."
./gst-rtsp-server &
GST_PID=\$!
echo "  PID: \$GST_PID"

sleep 2   # wait for pipeline to produce first frames

echo "[run] Starting line_server.py (port 8081)..."
python3 scripts/line_server.py &
LS_PID=\$!
echo "  PID: \$LS_PID"

echo "[run] Starting live_counts.py..."
python3 scripts/live_counts.py &
LC_PID=\$!
echo "  PID: \$LC_PID"

echo ""
echo "  RTSP stream : rtsp://\$(hostname -I | awk '{print \$1}'):8554/test"
echo "  Web dashboard: http://\$(hostname -I | awk '{print \$1}'):8080"
echo "  JSON output : /tmp/inference_results.json"
echo "  API counts  : /var/www/html/api/counts.json"
echo ""
echo "  Stop with: ./stop.sh   or   Ctrl+C"

# save PIDs for stop.sh
echo "\$GST_PID \$LS_PID \$LC_PID" > /tmp/hailo_pids

# wait for gst-rtsp-server (main process)
wait \$GST_PID
EOF

cat > "$REPO_DIR/stop.sh" << EOF
#!/bin/bash
echo "[stop] Stopping all Hailo components..."
pkill -f gst-rtsp-server 2>/dev/null && echo "  gst-rtsp-server stopped" || true
pkill -f live_counts.py  2>/dev/null && echo "  live_counts.py stopped"  || true
pkill -f line_server.py  2>/dev/null && echo "  line_server.py stopped"  || true
rm -f /tmp/hailo_pids
echo "[stop] Done"
EOF

chmod +x "$REPO_DIR/run.sh" "$REPO_DIR/stop.sh"

# ── 6. Done ───────────────────────────────────────────────────────────────────
echo ""
echo -e "${GRN}╔══════════════════════════════════════════════════════╗${NC}"
echo -e "${GRN}║           Setup complete!                            ║${NC}"
echo -e "${GRN}╠══════════════════════════════════════════════════════╣${NC}"
echo -e "${GRN}║  Start:   ./run.sh                                   ║${NC}"
echo -e "${GRN}║  Stop:    ./stop.sh                                  ║${NC}"
echo -e "${GRN}║  Rebuild: make clean && make                         ║${NC}"
echo -e "${GRN}╚══════════════════════════════════════════════════════╝${NC}"
echo ""