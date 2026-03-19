#include <gst/gst.h>
#include <gst/rtsp-server/rtsp-server.h>
#include "rtsp-server.h"
#include <signal.h>

GMainLoop *loop = NULL;

void gst_rtsp_server_run(int port, const char *mount_point)
{
    GstRTSPServer *server;
    GstRTSPMountPoints *mounts;
    GstRTSPMediaFactory *factory;
    gchar *pipeline_desc;

    gst_init(NULL,NULL);

    loop = g_main_loop_new(NULL,FALSE);

    server = gst_rtsp_server_new();
    g_object_set(server, "service", g_strdup_printf("%d", port), NULL);
    mounts = gst_rtsp_server_get_mount_points(server);
    factory = gst_rtsp_media_factory_new();

/*     pipeline_desc = g_strdup_printf(
        // "(v4l2src ! videoconvert ! x264enc tune=zerolatency bitrate=500 speed-preset=superfast ! rtph264pay name=pay0 pt=96 )"
        "( videotestsrc ! x264enc ! rtph264pay name=pay0 pt=96 )" 
        // "(filesrc location=/home/haris/BSPs/rtsp-server/vehical-video.mp4 ! x264enc ! tune=zerolatency bitrate=500 speed-preset=superfast ! rtph264pay name=pay0 pt=96)"
    ); */

    pipeline_desc = g_strdup_printf(
        "(filesrc location=/home/haris/BSPs/rtsp-server/vehical-video.mp4 ! \
        decodebin ! videoconvert ! \
        videorate ! video/x-raw,framerate=30/1 ! \
        x264enc tune=zerolatency bitrate=500 speed-preset=superfast key-int-max=30 ! \
        rtph264pay name=pay0 pt=96 )"
        );

    gst_rtsp_media_factory_set_launch(factory,pipeline_desc);
    gst_rtsp_media_factory_set_shared(factory,TRUE);
    gst_rtsp_mount_points_add_factory(mounts, mount_point, factory);
    g_object_unref(mounts);
    gst_rtsp_server_attach(server,NULL);
    g_print("RTSP server is running at rtsp://localhost:%d%s\n",port,mount_point);
    g_main_loop_run(loop);
}

void handle_sigint(int sig) {
    g_print("\nCtrl+C pressed. Stopping RTSP server...\n");

    if (loop != NULL) {
        g_main_loop_quit(loop);
    }
}