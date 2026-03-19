#include "src/rtsp-server.h"
#include <signal.h>


int main(int argc, char *argv[])
{
    int port = 8554;
    const char *mount_point = "/test";

    if (argc > 1){
        port = atoi(argv[1]); 
    }
    if(argc > 2){
        mount_point = argv[2];
    }
    signal(SIGINT, handle_sigint);
    gst_rtsp_server_run(port, mount_point);
    

    return 0;
}