# Makefile for rtsp-server + Hailo JSON extraction

# ── Toolchain (SDK sets these; fall back to host for non-cross builds) ─────────
CXX     ?= g++
CC      ?= $(CXX)

TARGET  = gst-rtsp-server
OBJ     = src/rtsp-server.o main.o

# ── Detect build mode ──────────────────────────────────────────────────────────
# If SDK is sourced, PKG_CONFIG_PATH is already correct for the sysroot.
# If NOT sourced (native board build), pkg-config finds /usr/lib/pkgconfig itself.
# Either way: DO NOT override PKG_CONFIG_PATH here.

# ── GStreamer flags via pkg-config (uses whatever PKG_CONFIG_PATH is set) ──────
GST_PACKAGES = gstreamer-1.0 gstreamer-rtsp-server-1.0 gstreamer-app-1.0

GST_CFLAGS  := $(shell pkg-config --cflags $(GST_PACKAGES))
GST_LDFLAGS := $(shell pkg-config --libs   $(GST_PACKAGES))

# ── Hailo / Tappas ─────────────────────────────────────────────────────────────
# In SDK mode:  OECORE_TARGET_SYSROOT is set by environment-setup-*
# On board:     OECORE_TARGET_SYSROOT is empty, so this collapses to /usr
SYSROOT ?= $(OECORE_TARGET_SYSROOT)


TAPPAS_INC = \
    -I$(SYSROOT)/usr/include/hailo/tappas \
    -I$(SYSROOT)/usr/include/hailo/tappas/general \
    -I$(SYSROOT)/usr/include/gsthailometa \
    -I$(SYSROOT)/usr/include/gst-hailo \
    -I$(SYSROOT)/usr/include/hailo

TAPPAS_LIBS = \
    -L$(SYSROOT)/usr/lib \
    -lgsthailometa

# ── Compile & link flags ───────────────────────────────────────────────────────
CXXFLAGS = -std=c++17 -Wall -g \
           $(GST_CFLAGS) \
           $(TAPPAS_INC)

LIBS = \
    $(GST_LDFLAGS) \
    $(TAPPAS_LIBS) \
    -lpthread

# ── Targets ────────────────────────────────────────────────────────────────────
.PHONY: all clean run check-roi

all: $(TARGET)

$(TARGET): $(OBJ)
	$(CXX) $(CXXFLAGS) -o $@ $^ $(LIBS)

src/rtsp-server.o: src/rtsp-server.cpp
	$(CXX) $(CXXFLAGS) -c $< -o $@

main.o: main.c
	$(CXX) $(CXXFLAGS) -c $< -o $@

clean:
	rm -f $(OBJ) $(TARGET)

check-roi:
	@echo "=== GstHailoMeta struct fields ===" && \
	    grep -n "roi\|HailoROI\|main_roi" \
	    $(SYSROOT)/usr/include/hailo/tappas/gst_hailo_meta.hpp

run: all
	mkdir -p /var/www/html/hls && chmod 777 /var/www/html/hls
	./$(TARGET)