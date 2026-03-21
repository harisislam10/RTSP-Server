#include <gst/gst.h>
#include <gst/rtsp-server/rtsp-server.h>
#include "rtsp-server.h"
#include <signal.h>
#include <glib.h>

GMainLoop *loop = NULL;

void gst_rtsp_server_run(int port, const char *mount_point)
{
    GError *err = NULL;

    gst_init(NULL, NULL);
    loop = g_main_loop_new(NULL, FALSE);

    /* ── Main pipeline ──────────────────────────────────────────────────
     * Single hailo inference pipeline with tee:
     *   branch 1 → rtph264pay → udpsink :5000  (feeds RTSP server)
     *   branch 2 → hlssink2                    (feeds nginx for web)
     * ──────────────────────────────────────────────────────────────────*/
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
            "batch-size=1 nms-score-threshold=0.55 nms-iou-threshold=0.45 ! "
        "queue max-size-buffers=30 leaky=no ! "
        "hailofilter "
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
        /* branch 1: RTP → UDP → RTSP server reads via udpsrc */
        "t. ! queue max-size-buffers=10 leaky=downstream ! "
            "rtph264pay config-interval=-1 pt=96 ! "
            "udpsink host=127.0.0.1 port=5000 sync=false async=false "
        /* branch 2: HLS for web browser */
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

    /* ── RTSP server ────────────────────────────────────────────────────
     * Reads RTP H264 from UDP port 5000 and serves it as RTSP.
     * The SDP is fully defined by caps — no dynamic negotiation needed.
     * ──────────────────────────────────────────────────────────────────*/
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

    /* Attach RTSP server */
    guint id = gst_rtsp_server_attach(server, NULL);
    if (id == 0) {
        g_printerr("ERROR: gst_rtsp_server_attach failed!\n");
        return;
    }

    /* Start main pipeline */
    gst_element_set_state(main_pipeline, GST_STATE_PLAYING);

    g_print("RTSP server  : rtsp://localhost:%d%s\n", port, mount_point);
    g_print("HLS stream   : http://localhost:8080/hls/stream.m3u8\n");
    g_print("Web player   : http://localhost:8080\n");

    g_main_loop_run(loop);

    gst_element_set_state(main_pipeline, GST_STATE_NULL);
    gst_object_unref(main_pipeline);
    gst_object_unref(server);
}

void handle_sigint(int sig)
{
    g_print("\nCtrl+C pressed. Stopping...\n");
    if (loop != NULL)
        g_main_loop_quit(loop);
}