# Hailo-8 RTSP + HLS + Live Vehicle Counter

Real-time vehicle detection and counting on **i.MX8MP EVK** using a **Hailo-8** AI accelerator.

## What it does

- Reads a video file and runs **YOLOv5m** inference on the Hailo-8
- Streams the annotated video via **RTSP** (port 8554) and **HLS** (port 8080)
- Counts vehicles crossing a **user-defined line** using centroid tracking
- Shows a **live web dashboard** with video + cumulative counts

## Stack

| Component | Detail |
|---|---|
| Board | i.MX8MP EVK, Ubuntu 22.04 |
| AI accelerator | Hailo-8 |
| Runtime | HailoRT 4.23.0, TAPPAS 5.2.0 |
| GStreamer | 1.20.3 (vendor libs at `/usr/lib`) |
| Model | YOLOv5m (COCO 80-class) |
| Web server | nginx on port 8080 |

## Quick Start

```bash
git clone <repo-url>
cd rtsp-server
git checkout hailo-inference-counter
chmod +x setup.sh
./setup.sh         # builds binary, installs nginx, sets up directories

./run.sh           # starts everything
./stop.sh          # stops everything
```

Then open: `http://<board-ip>:8080`

## Repository Structure

```
rtsp-server/
├── src/
│   ├── rtsp-server.cpp     # GStreamer pipeline + Hailo inference + pad probe
│   └── rtsp-server.h       # Public API header (extern "C" guards)
├── scripts/
│   ├── live_counts.py      # Centroid tracker + line-crossing counter
│   └── line_server.py      # HTTP endpoint to save counting line position
├── web/
│   └── index.html          # Live dashboard (HLS video + counters)
├── nginx/
│   └── hailo-rtsp.conf     # nginx site config (port 8080)
├── main.c                  # Entry point
├── Makefile
├── setup.sh                # One-command install script
└── README.md
```

## Pipeline

```
filesrc → qtdemux → h264parse → v4l2h264dec
    → imxvideoconvert_g2d → videoconvert
    → hailonet (YOLOv5m inference)
    → hailofilter (post-process: NMS, bbox decode)
        └─[pad probe]─→ live_counts.py reads JSON → web dashboard
    → hailooverlay (draw bboxes on frame)
    → vpuenc_h264
    → tee
        ├─→ rtph264pay → udpsink:5000 → RTSP server (port 8554)
        └─→ hlssink2 → /var/www/html/hls/ → nginx (port 8080)
```

## Counting Line

The counting line is drawn on the web dashboard and can be repositioned interactively:

1. Click **✏️ SET LINE** — video pauses
2. **Drag** the yellow dashed line to the desired position
3. Click **✓ DONE** — video resumes, new position takes effect within ~2 seconds

The line position is saved in `localStorage` (persists across reloads) and written to `/var/www/html/api/line_config.json` via `line_server.py`.

## Key Paths

| Path | Purpose |
|---|---|
| `/home/user/hailo_lpr/models/yolov5m.hef` | Model file |
| `/home/user/hailo_lpr/images/vehical-video.mp4` | Input video |
| `/usr/lib/aarch64-linux-gnu/hailo/tappas/post_processes/libyolo_hailortpp_post.so` | YOLOv5 post-process |
| `/tmp/inference_results.json` | Per-frame detection output (rotates every 60 frames) |
| `/var/www/html/api/counts.json` | Live counts API (polled by dashboard) |
| `/var/www/html/hls/` | HLS stream segments |

## Tuning

Edit `scripts/live_counts.py`:

```python
CONF_THRESHOLD   = 0.45   # raise to reduce false counts, lower to catch more vehicles
MAX_DIST         = 120    # max pixels a vehicle moves between frames
COUNTING_LINE_Y  = 0.55   # default line position (overridden by web UI)
ALLOWED_CLASSES  = {'car', 'truck', 'bus', 'motorcycle', 'bicycle'}
```

## nginx config

The nginx config is in `nginx/hailo-rtsp.conf`. `setup.sh` installs it automatically.
To reinstall manually:

```bash
sudo cp nginx/hailo-rtsp.conf /etc/nginx/sites-available/hailo-rtsp
sudo ln -sf /etc/nginx/sites-available/hailo-rtsp /etc/nginx/sites-enabled/hailo-rtsp
sudo nginx -s reload
```

## Why C++?

`src/rtsp-server.cpp` is compiled as C++ (not C) because the TAPPAS headers
(`hailo_objects.hpp`, `hailo_common.hpp`, `gst_hailo_meta.hpp`) are C++ only.
The public functions use `extern "C"` guards so `main.c` links without changes.

## Branch History

| Branch | Description |
|---|---|
| `main` | Base GStreamer RTSP pipeline |
| `hailo-inference-hls-rtsp` | Added Hailo-8 inference + HLS output |
| `hailo-inference-counter` | Added vehicle counting + web dashboard |