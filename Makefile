CC = gcc
CFLAGS = -Wall -g $(shell pkg-config --cflags gstreamer-1.0 gstreamer-rtsp-server-1.0 gstreamer-app-1.0)
LIBS = /usr/lib/libgstreamer-1.0.so.0 /usr/lib/libgstbase-1.0.so.0 $(shell pkg-config --libs gstreamer-1.0 gstreamer-rtsp-server-1.0 gstreamer-app-1.0)
LDFLAGS =
SRC = src/rtsp-server.c main.c
OBJ = $(SRC:.c=.o)
TARGET = gst-rtsp-server

all: $(TARGET)

$(TARGET): $(OBJ)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $^ $(LIBS)

%.o: %.c
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -f $(OBJ) $(TARGET)