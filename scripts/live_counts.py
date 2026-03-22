#!/usr/bin/env python3
"""
live_counts.py  —  Line-crossing vehicle counter for i.MX8MP + Hailo-8

The counting line Y position is read from /var/www/html/api/line_config.json
so the web UI can update it without restarting this script.
"""

import json, os, time, math, collections
from datetime import datetime

# ═══════════════════════════════════════════════════════════════════
# CONFIG
# ═══════════════════════════════════════════════════════════════════
SRC_JSON         = "/tmp/inference_results.json"
OUT_JSON         = "/var/www/html/api/counts.json"
LINE_CFG         = "/var/www/html/api/line_config.json"
POLL_INTERVAL    = 0.3

FRAME_W          = 640
FRAME_H          = 640

COUNTING_LINE_Y  = 0.55         # default; overridden by LINE_CFG if present

ALLOWED_CLASSES  = {
    'car', 'truck', 'bus', 'motorcycle', 'bicycle',
}

CONF_THRESHOLD   = 0.45         # lower = catch more vehicles, more false positives
                                 # raise to 0.55 if you see phantom counts

MAX_DIST         = 120          # max px centroid moves between frames
                                 # increased for fast-moving vehicles
MAX_TRACK_AGE    = 10           # frames before lost track is removed
MIN_TRACK_FRAMES = 2            # min frames tracked before crossing counts
# ═══════════════════════════════════════════════════════════════════

os.makedirs(os.path.dirname(OUT_JSON), exist_ok=True)

counts        = collections.Counter()
start_time    = datetime.utcnow().isoformat() + "Z"
seen_frames   = set()
tracks        = {}
next_track_id = 1
recent_events = []

line_y_frac   = COUNTING_LINE_Y
line_y_px     = int(line_y_frac * FRAME_H)


def load_line_config():
    """Read line position from config file written by the web UI."""
    global line_y_frac, line_y_px
    try:
        with open(LINE_CFG) as f:
            cfg = json.load(f)
        new_frac = float(cfg.get("line_y_fraction", line_y_frac))
        if abs(new_frac - line_y_frac) > 0.001:
            line_y_frac = new_frac
            line_y_px   = int(line_y_frac * FRAME_H)
            print(f"  [config] line updated → Y={line_y_frac*100:.1f}% ({line_y_px}px)")
    except (FileNotFoundError, json.JSONDecodeError, ValueError):
        pass


def read_new_frames(path, already_seen):
    try:
        with open(path, "r") as f:
            raw = f.read()
    except FileNotFoundError:
        return []

    frames = []
    depth, obj_end = 0, None
    for i in range(len(raw) - 1, -1, -1):
        c = raw[i]
        if c == '}':
            if depth == 0: obj_end = i + 1
            depth += 1
        elif c == '{':
            depth -= 1
            if depth == 0 and obj_end is not None:
                try:
                    obj = json.loads(raw[i:obj_end])
                    if obj.get("frame", -1) not in already_seen:
                        frames.append(obj)
                except json.JSONDecodeError:
                    pass
                obj_end = None

    frames.sort(key=lambda f: f.get("frame", 0))
    return frames


def centre(det):
    b = det["bbox"]
    return b["x"] + b["w"] / 2.0, b["y"] + b["h"] / 2.0


def dist(a, b):
    return math.sqrt((a[0]-b[0])**2 + (a[1]-b[1])**2)


def update_tracks(detections):
    global next_track_id
    crossings = []

    valid = [d for d in detections
             if d.get("label") in ALLOWED_CLASSES
             and d.get("confidence", 0) >= CONF_THRESHOLD]

    centroids = [(centre(d), d["label"], d.get("confidence", 0))
                 for d in valid]

    for tid in list(tracks):
        tracks[tid]["age"] += 1
        if tracks[tid]["age"] > MAX_TRACK_AGE:
            del tracks[tid]

    available = list(range(len(centroids)))

    for tid, trk in tracks.items():
        if not available: break
        last = trk["positions"][-1]
        best_i, best_d = None, MAX_DIST + 1

        for i in available:
            (cx, cy), lbl, _ = centroids[i]
            if lbl != trk["label"]: continue
            d = dist((cx, cy), last)
            if d < best_d:
                best_d, best_i = d, i

        if best_i is None: continue

        (cx, cy), lbl, conf = centroids[best_i]
        prev_y = trk["positions"][-1][1]

        trk["positions"].append((cx, cy))
        if len(trk["positions"]) > 10: trk["positions"].pop(0)
        trk["age"]    = 0
        trk["frames"] += 1
        available.remove(best_i)

        # ── line crossing ──
        if trk["frames"] >= MIN_TRACK_FRAMES and not trk["counted"]:
            crossed_down = prev_y < line_y_px <= cy
            crossed_up   = prev_y > line_y_px >= cy
            if crossed_down or crossed_up:
                trk["counted"] = True
                counts[lbl] += 1
                direction = "down" if crossed_down else "up"
                crossings.append({
                    "label":     lbl,
                    "direction": direction,
                    "conf":      round(conf, 2),
                })

    for i in available:
        (cx, cy), lbl, conf = centroids[i]
        tracks[next_track_id] = {
            "label":     lbl,
            "positions": [(cx, cy)],
            "age":       0,
            "frames":    1,
            "counted":   False,
        }
        next_track_id += 1

    return crossings


def build_payload():
    classes = [
        {"label": lbl, "total": counts[lbl]}
        for lbl in sorted(counts, key=lambda l: -counts[l])
    ]
    return {
        "timestamp":        datetime.utcnow().isoformat() + "Z",
        "start_time":       start_time,
        "counting_method":  "line_crossing",
        "line_y_px":        line_y_px,
        "line_y_fraction":  line_y_frac,
        "total_crossings":  sum(counts.values()),
        "frames_processed": len(seen_frames),
        "active_tracks":    len([t for t in tracks.values() if t["age"] == 0]),
        "classes":          classes,
        "recent_events":    recent_events[-20:],
    }


def write_atomic(path, data):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(data, f, indent=2)
    os.replace(tmp, path)


print(f"Line-crossing counter started")
print(f"  Default line  : Y={COUNTING_LINE_Y*100:.0f}% ({int(COUNTING_LINE_Y*FRAME_H)}px)")
print(f"  Classes       : {', '.join(sorted(ALLOWED_CLASSES))}")
print(f"  Confidence min: {CONF_THRESHOLD}")
print(f"  Max dist/frame: {MAX_DIST}px")
print(f"  Output        : {OUT_JSON}")
print(f"  Line config   : {LINE_CFG}  (updated by web UI)")
print()

cfg_tick = 0

while True:
    # reload line position every ~2 seconds
    cfg_tick += 1
    if cfg_tick % 7 == 0:
        load_line_config()

    new_frames = read_new_frames(SRC_JSON, seen_frames)

    for frame in new_frames:
        fno = frame.get("frame", -1)
        seen_frames.add(fno)
        crossings = update_tracks(frame.get("detections", []))

        for ev in crossings:
            ts = datetime.utcnow().strftime("%H:%M:%S")
            recent_events.append({
                "time":      ts,
                "label":     ev["label"],
                "direction": ev["direction"],
                "conf":      ev["conf"],
            })
            if len(recent_events) > 200:
                recent_events.pop(0)
            print(f"  [{ts}]  {ev['label']:12s}  "
                  f"{ev['direction']:4s}  conf={ev['conf']:.2f}  "
                  f"total={counts[ev['label']]}")

    if new_frames:
        write_atomic(OUT_JSON, build_payload())

    time.sleep(POLL_INTERVAL)