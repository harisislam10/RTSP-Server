#ifndef RTSP_SERVER_H
#define RTSP_SERVER_H

#include <gst/gst.h>
#include <gst/app/gstappsrc.h>
#include <gst/app/gstappsink.h>

extern GMainLoop *loop;

void gst_rtsp_server_run(int port, const char *mount_point);
void handle_sigint(int sig);

#endif