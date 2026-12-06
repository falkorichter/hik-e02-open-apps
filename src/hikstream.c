// hikstream: read the HIKMICRO E02 UVC stream directly via libusb and
// serve it as MJPEG over HTTP (multipart/x-mixed-replace).
//
// Why: the camera always sends 240x320 JPEG frames regardless of the frame
// size it advertises, so macOS' UVC driver (UVCAssistant) rejects every frame.
// We bypass it, take the JPEG as-is and hand it to browsers / OBS / etc.
//
// Must run as root (detaching Apple's UVC driver requires it).
// Usage: sudo ./hikstream [port]   then open http://localhost:8765/

#include <libusb.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#define VID 0x2bdf
#define PID 0x017f
#define EP_IN 0x81
#define VS_IF 1
#define MAX_FRAME (2 << 20)

static volatile sig_atomic_t running = 1;

// Latest complete frame, shared with HTTP clients.
static pthread_mutex_t frame_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t frame_cv = PTHREAD_COND_INITIALIZER;
static unsigned char *frame_buf;
static size_t frame_len;
static unsigned long frame_seq;

extern const char index_html[];

static void on_signal(int s) { (void)s; running = 0; }

static void publish_frame(const unsigned char *d, size_t n) {
    if (n < 4 || d[0] != 0xFF || d[1] != 0xD8) return;  // not a JPEG
    pthread_mutex_lock(&frame_mu);
    memcpy(frame_buf, d, n);
    frame_len = n;
    frame_seq++;
    pthread_cond_broadcast(&frame_cv);
    pthread_mutex_unlock(&frame_mu);
}

static int write_all(int fd, const void *p, size_t n) {
    const char *c = p;
    while (n) {
        ssize_t w = send(fd, c, n, 0);
        if (w <= 0) return -1;
        c += w; n -= (size_t)w;
    }
    return 0;
}

static void *client_thread(void *arg) {
    int fd = (int)(intptr_t)arg;
    char req[2048];
    ssize_t r = recv(fd, req, sizeof req - 1, 0);
    if (r <= 0) { close(fd); return NULL; }
    req[r] = 0;
    char path[256] = "/";
    sscanf(req, "%*s %255s", path);
    char *q = strchr(path, '?');
    if (q) *q = 0;

    if (!strcmp(path, "/stream.mjpg")) {
        const char *hdr =
            "HTTP/1.0 200 OK\r\nCache-Control: no-cache\r\nPragma: no-cache\r\n"
            "Access-Control-Allow-Origin: *\r\n"
            "Content-Type: multipart/x-mixed-replace; boundary=frame\r\n\r\n";
        if (write_all(fd, hdr, strlen(hdr))) goto out;
        unsigned char *local = malloc(MAX_FRAME);
        unsigned long seen = 0;
        while (running) {
            pthread_mutex_lock(&frame_mu);
            while (frame_seq == seen && running) pthread_cond_wait(&frame_cv, &frame_mu);
            size_t n = frame_len;
            memcpy(local, frame_buf, n);
            seen = frame_seq;
            pthread_mutex_unlock(&frame_mu);
            char ph[128];
            int pl = snprintf(ph, sizeof ph, "--frame\r\nContent-Type: image/jpeg\r\nContent-Length: %zu\r\n\r\n", n);
            if (write_all(fd, ph, (size_t)pl) || write_all(fd, local, n) || write_all(fd, "\r\n", 2)) break;
        }
        free(local);
    } else if (!strcmp(path, "/snapshot.jpg")) {
        pthread_mutex_lock(&frame_mu);
        size_t n = frame_len;
        unsigned char *local = malloc(n ? n : 1);
        memcpy(local, frame_buf, n);
        pthread_mutex_unlock(&frame_mu);
        char h[256];
        int hl = snprintf(h, sizeof h, "HTTP/1.0 %s\r\nContent-Type: image/jpeg\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: %zu\r\n\r\n",
                          n ? "200 OK" : "503 Service Unavailable", n);
        write_all(fd, h, (size_t)hl);
        write_all(fd, local, n);
        free(local);
    } else if (!strcmp(path, "/")) {
        char h[256];
        int hl = snprintf(h, sizeof h, "HTTP/1.0 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: %zu\r\n\r\n", strlen(index_html));
        write_all(fd, h, (size_t)hl);
        write_all(fd, index_html, strlen(index_html));
    } else {
        const char *nf = "HTTP/1.0 404 Not Found\r\nContent-Length: 0\r\n\r\n";
        write_all(fd, nf, strlen(nf));
    }
out:
    close(fd);
    return NULL;
}

static void *http_thread(void *arg) {
    int port = (int)(intptr_t)arg;
    int s = socket(AF_INET, SOCK_STREAM, 0);
    int one = 1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in a = {0};
    a.sin_family = AF_INET;
    a.sin_port = htons((uint16_t)port);
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);  // localhost only
    if (bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 16)) {
        perror("http bind");
        running = 0;
        return NULL;
    }
    fprintf(stderr, "Serving on http://localhost:%d/  (stream: /stream.mjpg)\n", port);
    while (running) {
        int c = accept(s, NULL, NULL);
        if (c < 0) continue;
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
        pthread_t t;
        pthread_create(&t, NULL, client_thread, (void *)(intptr_t)c);
        pthread_detach(t);
    }
    close(s);
    return NULL;
}

// UVC PROBE/COMMIT for MJPEG (format 1). The camera ignores the frame size
// and always sends 240x320, so we just pick one.
static int uvc_commit(libusb_device_handle *h) {
    unsigned char p[34] = {0};
    p[0] = 1;            // bmHint: dwFrameInterval
    p[2] = 1;            // bFormatIndex: MJPEG
    p[3] = 5;            // bFrameIndex: 640x512
    unsigned iv = 333333; // 30 fps
    memcpy(p + 4, &iv, 4);
    int r = libusb_control_transfer(h, 0x21, 0x01, 0x0100, VS_IF, p, 26, 1000);
    if (r < 0) return r;
    int len = libusb_control_transfer(h, 0xA1, 0x81, 0x0100, VS_IF, p, 34, 1000);
    if (len < 0) return len;
    r = libusb_control_transfer(h, 0x21, 0x01, 0x0200, VS_IF, p, (uint16_t)len, 1000);
    if (r < 0) return r;
    unsigned maxp;
    memcpy(&maxp, p + 22, 4);
    return (int)maxp;
}

static void stream_loop(libusb_device_handle *h, unsigned maxp) {
    unsigned char *pkt = malloc(maxp);
    unsigned char *acc = malloc(MAX_FRAME);
    size_t acc_len = 0;
    int fid = -1, errs = 0;
    unsigned long frames = 0;
    while (running) {
        int got = 0;
        int r = libusb_bulk_transfer(h, EP_IN, pkt, (int)maxp, &got, 1000);
        if (r == LIBUSB_ERROR_TIMEOUT) continue;
        if (r) {
            fprintf(stderr, "bulk error: %s\n", libusb_error_name(r));
            if (r == LIBUSB_ERROR_NO_DEVICE || ++errs > 20) { running = 0; break; }
            continue;
        }
        errs = 0;
        if (got < 2) continue;
        int hl = pkt[0];
        if (hl < 2 || hl > got) continue;
        int f = pkt[1] & 0x01, eof = pkt[1] & 0x02, err = pkt[1] & 0x40;
        if (fid != -1 && f != fid && acc_len) {  // FID toggled without EOF
            publish_frame(acc, acc_len);
            acc_len = 0;
        }
        fid = f;
        size_t n = (size_t)(got - hl);
        if (acc_len + n <= MAX_FRAME) {
            memcpy(acc + acc_len, pkt + hl, n);
            acc_len += n;
        } else {
            acc_len = 0;
        }
        if (eof) {
            if (!err) publish_frame(acc, acc_len);
            acc_len = 0;
            fid = -1;
            if (++frames % 300 == 0) fprintf(stderr, "%lu frames\n", frames);
        }
    }
    free(pkt);
    free(acc);
}

int main(int argc, char **argv) {
    int port = argc > 1 ? atoi(argv[1]) : 8765;
    if (geteuid() != 0) {
        fprintf(stderr, "hikstream must run as root to detach the macOS UVC driver: sudo %s\n", argv[0]);
        return 1;
    }
    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    signal(SIGPIPE, SIG_IGN);
    frame_buf = malloc(MAX_FRAME);

    libusb_context *ctx;
    if (libusb_init(&ctx)) return 1;
    libusb_device_handle *h = libusb_open_device_with_vid_pid(ctx, VID, PID);
    if (!h) {
        fprintf(stderr, "HIKMICRO camera (%04x:%04x) not found. Is it in UVC mode and allowed to connect?\n", VID, PID);
        return 1;
    }
    for (int i = 0; i <= VS_IF; i++)
        if (libusb_kernel_driver_active(h, i) == 1) libusb_detach_kernel_driver(h, i);
    if (libusb_claim_interface(h, 0) || libusb_claim_interface(h, VS_IF)) {
        fprintf(stderr, "could not claim camera interfaces\n");
        return 1;
    }
    int maxp = uvc_commit(h);
    if (maxp < 0) {
        fprintf(stderr, "UVC probe/commit failed: %s\n", libusb_error_name(maxp));
        return 1;
    }
    if (maxp < 512) maxp = 16384;

    pthread_t ht;
    pthread_create(&ht, NULL, http_thread, (void *)(intptr_t)port);

    stream_loop(h, (unsigned)maxp);

    // Wake any waiting clients, give the camera back to macOS.
    pthread_mutex_lock(&frame_mu);
    pthread_cond_broadcast(&frame_cv);
    pthread_mutex_unlock(&frame_mu);
    libusb_release_interface(h, VS_IF);
    libusb_release_interface(h, 0);
    for (int i = 0; i <= VS_IF; i++) libusb_attach_kernel_driver(h, i);
    libusb_close(h);
    libusb_exit(ctx);
    fprintf(stderr, "stopped, camera returned to macOS\n");
    return 0;
}
