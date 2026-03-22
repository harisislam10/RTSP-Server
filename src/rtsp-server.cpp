/*
 * rtsp-server.cpp  —  compiled as C++ (TAPPAS headers require it)
 *
 * Fixes applied vs previous version:
 *   1. GstHailoMeta field is 'main_roi' not 'roi' (TAPPAS 5.2 naming)
 *   2. goto crosses C++ initializations — moved vars into inner block
 *   3. extern "C" conflict with rtsp-server.h — wrap the #include instead
 */

#include <gst/gst.h>
#include <gst/rtsp-server/rtsp-server.h>

/* TAPPAS C++ headers — confirmed at /usr/include/hailo/tappas/ */
#include "hailo_objects.hpp"
#include "hailo_common.hpp"
#include "gst_hailo_meta.hpp"

/* rtsp-server.h now has proper __cplusplus guards */
#include "rtsp-server.h"

#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <pthread.h>

GMainLoop *loop = NULL;

/* ═══════════════════════════════════════════════════════════════════════════
 * JSON writer
 * ═══════════════════════════════════════════════════════════════════════════*/
#define JSON_OUTPUT_PATH    "/tmp/inference_results.json"
#define JSON_ROTATE_FRAMES   60
#define FRAME_WIDTH         640.0f
#define FRAME_HEIGHT        640.0f

typedef struct {
    FILE            *fp;
    pthread_mutex_t  lock;
    guint64          frame_count;
    gboolean         first_frame;
} JsonWriter;

static JsonWriter g_json;

static void json_open_file(void)
{
    if (g_json.fp) {
        fprintf(g_json.fp, "\n]\n");
        fclose(g_json.fp);
        g_json.fp = NULL;
    }
    g_json.fp = fopen(JSON_OUTPUT_PATH, "w");
    if (!g_json.fp) {
        g_printerr("JSON: cannot open %s: %m\n", JSON_OUTPUT_PATH);
        return;
    }
    fprintf(g_json.fp, "[\n");
    g_json.first_frame = TRUE;
    /* only log on first open to avoid console spam */
    if (g_json.frame_count == 0)
        g_print("JSON: writing to %s\n", JSON_OUTPUT_PATH);
}

static void json_write_string(FILE *fp, const char *s)
{
    fputc('"', fp);
    for (; s && *s; ++s) {
        switch (*s) {
            case '"':  fputs("\\\"", fp); break;
            case '\\': fputs("\\\\", fp); break;
            case '\n': fputs("\\n",  fp); break;
            case '\r': fputs("\\r",  fp); break;
            case '\t': fputs("\\t",  fp); break;
            default:
                if ((unsigned char)*s < 0x20)
                    fprintf(fp, "\\u%04x", (unsigned char)*s);
                else
                    fputc(*s, fp);
        }
    }
    fputc('"', fp);
}

/* ═══════════════════════════════════════════════════════════════════════════
 * Pad probe
 * ═══════════════════════════════════════════════════════════════════════════*/
static GstPadProbeReturn hailo_src_probe(GstPad          *pad,
                                          GstPadProbeInfo *info,
                                          gpointer         /*user_data*/)
{
    (void)pad;

    if (!(info->type & GST_PAD_PROBE_TYPE_BUFFER))
        return GST_PAD_PROBE_OK;

    GstBuffer *buf = GST_PAD_PROBE_INFO_BUFFER(info);
    if (!buf)
        return GST_PAD_PROBE_OK;

    pthread_mutex_lock(&g_json.lock);

    if (g_json.frame_count % JSON_ROTATE_FRAMES == 0)
        json_open_file();

    guint64 fno = g_json.frame_count++;

    if (!g_json.fp) {
        pthread_mutex_unlock(&g_json.lock);
        return GST_PAD_PROBE_OK;
    }

    /* ── all C++ variable declarations are inside this block ────────────
     * This avoids the "goto crosses initialization" error because there
     * is no longer any goto — early return is used instead.            */
    {
        struct timespec ts;
        clock_gettime(CLOCK_REALTIME, &ts);
        double ts_sec = (double)ts.tv_sec + (double)ts.tv_nsec * 1.0e-9;

        if (!g_json.first_frame)
            fprintf(g_json.fp, ",\n");
        g_json.first_frame = FALSE;

        fprintf(g_json.fp,
                "  {\"timestamp\":%.6f,\"frame\":%llu,\"detections\":[",
                ts_sec, (unsigned long long)fno);

        /* ── get HailoROI from the buffer ──
         *
         * GstHailoMeta has field 'main_object' (HailoMainObjectPtr), not 'roi'.
         * The helper get_hailo_main_roi() casts main_object to HailoROIPtr
         * for us — exactly what we need.
         * create_if_missing=false: returns nullptr if no meta attached yet.
         */
        HailoROIPtr roi = get_hailo_main_roi(buf, false);

        if (roi) {
            std::vector<HailoDetectionPtr> detections =
                hailo_common::get_hailo_detections(roi);

            bool first_det = true;
            for (auto &det : detections) {
                if (!det) continue;

                std::string label = det->get_label();
                float       conf  = det->get_confidence();
                HailoBBox   bbox  = det->get_bbox();

                int px_x = (int)(bbox.xmin()  * FRAME_WIDTH);
                int px_y = (int)(bbox.ymin()  * FRAME_HEIGHT);
                int px_w = (int)(bbox.width() * FRAME_WIDTH);
                int px_h = (int)(bbox.height()* FRAME_HEIGHT);

                if (!first_det) fputc(',', g_json.fp);
                first_det = false;

                fprintf(g_json.fp, "{\"label\":");
                json_write_string(g_json.fp,
                                  label.empty() ? "unknown" : label.c_str());
                fprintf(g_json.fp,
                        ",\"confidence\":%.4f"
                        ",\"bbox\":{\"x\":%d,\"y\":%d,\"w\":%d,\"h\":%d}}",
                        conf, px_x, px_y, px_w, px_h);
            }
        }

        fprintf(g_json.fp, "]}");
        fflush(g_json.fp);
    }

    pthread_mutex_unlock(&g_json.lock);
    return GST_PAD_PROBE_OK;
}

/* ═══════════════════════════════════════════════════════════════════════════
 * Public functions — C linkage comes from __cplusplus guards in rtsp-server.h
 * ═══════════════════════════════════════════════════════════════════════════*/
void gst_rtsp_server_run(int port, const char *mount_point)
{
    GError *err = NULL;

    gst_init(NULL, NULL);
    loop = g_main_loop_new(NULL, FALSE);

    memset(&g_json, 0, sizeof(g_json));
    pthread_mutex_init(&g_json.lock, NULL);

    /* Pipeline — only change: name=hailo_filter added to hailofilter */
    const gchar *main_pipe =
        "filesrc location=/home/user/hailo_lpr/images/vehical-video.mp4 ! "
        "qtdemux name=demux demux.video_0 ! "
        "h264parse ! v4l2h264dec capture-io-mode=4 ! "
        "videorate ! video/x-raw,framerate=30/1 ! "
        "imxvideoconvert_g2d ! "
        "video/x-raw,format=RGBA,width=640,height=640,framerate=30/1 ! "
        "videoconvert n-threads=4 ! "
        "video/x-raw,format=RGB,width=640,height=640,framerate=30/1 ! "
        "queue max-size-buffers=30 leaky=no ! "
        "hailonet hef-path=/home/user/hailo_lpr/models/yolov5m.hef "
            "batch-size=1 nms-score-threshold=0.70 nms-iou-threshold=0.45 ! "
        "queue max-size-buffers=30 leaky=no ! "
        "hailofilter name=hailo_filter "
            "so-path=/usr/lib/aarch64-linux-gnu/hailo/tappas/post_processes/libyolo_hailortpp_post.so "
            "function-name=filter qos=false ! "
        "hailooverlay qos=false ! "
        "videoconvert n-threads=4 ! "
        "video/x-raw,format=NV12,width=640,height=640,framerate=30/1 ! "
        "vpuenc_h264 bitrate=500 ! "
        "h264parse config-interval=-1 ! "
        "video/x-h264,stream-format=byte-stream,alignment=au ! "
        "identity sync=true ! "
        "tee name=t "
        "t. ! queue max-size-buffers=10 leaky=downstream ! "
            "rtph264pay config-interval=-1 pt=96 ! "
            "udpsink host=127.0.0.1 port=5000 sync=false async=false "
        "t. ! queue max-size-buffers=10 leaky=downstream ! "
            "hlssink2 "
                "playlist-location=/var/www/html/hls/stream.m3u8 "
                "location=/var/www/html/hls/segment%05d.ts "
                "target-duration=2 playlist-length=5 max-files=10";

    GstElement *main_pipeline = gst_parse_launch(main_pipe, &err);
    if (err) {
        g_printerr("Main pipeline error: %s\n", err->message);
        g_error_free(err);
        return;
    }

    /* Attach probe */
    GstElement *hf = gst_bin_get_by_name(GST_BIN(main_pipeline), "hailo_filter");
    if (!hf) {
        g_printerr("ERROR: element 'hailo_filter' not found\n");
    } else {
        GstPad *src_pad = gst_element_get_static_pad(hf, "src");
        if (src_pad) {
            gst_pad_add_probe(src_pad,
                              GST_PAD_PROBE_TYPE_BUFFER,
                              hailo_src_probe, NULL, NULL);
            gst_object_unref(src_pad);
            g_print("JSON: probe attached to hailofilter src pad\n");
        }
        gst_object_unref(hf);
    }

    pthread_mutex_lock(&g_json.lock);
    json_open_file();
    pthread_mutex_unlock(&g_json.lock);

    /* RTSP server — unchanged from your original */
    GstRTSPServer       *server  = gst_rtsp_server_new();
    GstRTSPMountPoints  *mounts  = gst_rtsp_server_get_mount_points(server);
    GstRTSPMediaFactory *factory = gst_rtsp_media_factory_new();

    gst_rtsp_media_factory_set_shared(factory, TRUE);
    gst_rtsp_media_factory_set_latency(factory, 200);
    gst_rtsp_media_factory_set_suspend_mode(factory, GST_RTSP_SUSPEND_MODE_NONE);

    gst_rtsp_media_factory_set_launch(factory,
        "( udpsrc port=5000 buffer-size=524288 "
        "  caps=\"application/x-rtp,media=video,clock-rate=90000,"
                "encoding-name=H264,payload=96\" ! "
        "  rtph264depay ! "
        "  h264parse config-interval=-1 ! "
        "  rtph264pay name=pay0 pt=96 config-interval=-1 )");

    g_object_set(server, "service", g_strdup_printf("%d", port), NULL);
    gst_rtsp_mount_points_add_factory(mounts, mount_point, factory);
    g_object_unref(mounts);

    guint id = gst_rtsp_server_attach(server, NULL);
    if (id == 0) {
        g_printerr("ERROR: gst_rtsp_server_attach failed!\n");
        return;
    }

    gst_element_set_state(main_pipeline, GST_STATE_PLAYING);

    g_print("RTSP server  : rtsp://localhost:%d%s\n", port, mount_point);
    g_print("HLS stream   : http://localhost:8080/hls/stream.m3u8\n");
    g_print("JSON output  : %s  (rotates every %d frames)\n",
            JSON_OUTPUT_PATH, JSON_ROTATE_FRAMES);

    g_main_loop_run(loop);

    gst_element_set_state(main_pipeline, GST_STATE_NULL);
    gst_object_unref(main_pipeline);
    gst_object_unref(server);

    pthread_mutex_lock(&g_json.lock);
    if (g_json.fp) {
        fprintf(g_json.fp, "\n]\n");
        fclose(g_json.fp);
        g_json.fp = NULL;
    }
    pthread_mutex_unlock(&g_json.lock);
    pthread_mutex_destroy(&g_json.lock);
}

void handle_sigint(int sig)
{
    (void)sig;
    g_print("\nCtrl+C pressed. Stopping...\n");
    if (loop != NULL)
        g_main_loop_quit(loop);
}