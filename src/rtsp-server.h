#ifndef RTSP_SERVER_H
#define RTSP_SERVER_H
#include <glib.h>

// global loop
extern GMainLoop *loop;

// signal handler
void handle_sigint(int sig);
void gst_rtsp_server_run(int port, const char *mount_point);

#endif //RTSP_SERVER_H