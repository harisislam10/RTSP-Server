# Makefile for rtsp-server + Hailo JSON extraction
CC      = g++
TARGET  = gst-rtsp-server
OBJ     = src/rtsp-server.o main.o

TAPPAS_INC = -I/usr/include/hailo/tappas \
             -I/usr/include/hailo

TAPPAS_LIBS = -L/usr/lib/aarch64-linux-gnu \
              -lgsthailometa \
              -L/usr/lib/aarch64-linux-gnu/gstreamer-1.0 \
              -lgsthailotools

GST_CFLAGS  := $(shell PKG_CONFIG_PATH=/usr/lib/pkgconfig \
                  pkg-config --cflags \
                  gstreamer-1.0 gstreamer-rtsp-server-1.0 gstreamer-app-1.0)
GST_LDFLAGS := $(shell PKG_CONFIG_PATH=/usr/lib/pkgconfig \
                  pkg-config --libs \
                  gstreamer-1.0 gstreamer-rtsp-server-1.0 gstreamer-app-1.0)

CFLAGS  = -std=c++17 -Wall -g \
          $(GST_CFLAGS) \
          $(TAPPAS_INC)

LIBS    = /usr/lib/libgstreamer-1.0.so.0 \
          /usr/lib/libgstbase-1.0.so.0   \
          $(GST_LDFLAGS)                 \
          $(TAPPAS_LIBS)                 \
          -lpthread

LDFLAGS =

.PHONY: all clean run check-roi

all: $(TARGET)

$(TARGET): $(OBJ)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $^ $(LIBS)

src/rtsp-server.o: src/rtsp-server.cpp
	$(CC) $(CFLAGS) -c $< -o $@

main.o: main.c
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -f $(OBJ) $(TARGET)

# Helper: show the actual field name used in GstHailoMeta on this board
check-roi:
	@echo "=== GstHailoMeta struct fields ===" && \
	grep -n "roi\|HailoROI\|main_roi" /usr/include/hailo/tappas/gst_hailo_meta.hpp

run: all
	mkdir -p /var/www/html/hls && chmod 777 /var/www/html/hls
	./$(TARGET)