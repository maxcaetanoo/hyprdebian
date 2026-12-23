#define _GNU_SOURCE
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "qs-paths.h"

#define PPM_CACHE_PATH (qs_cpath("eyedropper_frame.ppm"))

static unsigned char *g_pixels = NULL;
static int g_width = 0;
static int g_height = 0;

static void free_frame(void) {
    free(g_pixels);
    g_pixels = NULL;
    g_width = 0;
    g_height = 0;
}

static int read_ppm_token(FILE *f, char *buf, size_t max_len) {
    int c;
    while ((c = fgetc(f)) != EOF) {
        if (c == '#') {
            while ((c = fgetc(f)) != EOF && c != '\n') {}
        } else if (!isspace(c)) {
            break;
        }
    }
    if (c == EOF) return 0;

    size_t i = 0;
    while (c != EOF && !isspace(c)) {
        if (i + 1 < max_len) buf[i++] = (char)c;
        c = fgetc(f);
    }
    buf[i] = '\0';
    return (i > 0);
}

static int load_ppm_stream(FILE *f, unsigned char **out_pixels, int *out_w, int *out_h) {
    char tok[64];
    if (!read_ppm_token(f, tok, sizeof(tok)) || strcmp(tok, "P6") != 0) return 0;
    if (!read_ppm_token(f, tok, sizeof(tok))) return 0;
    int w = atoi(tok);
    if (!read_ppm_token(f, tok, sizeof(tok))) return 0;
    int h = atoi(tok);
    if (!read_ppm_token(f, tok, sizeof(tok))) return 0;
    int maxv = atoi(tok);

    if (w <= 0 || h <= 0 || w > 16384 || h > 16384 || maxv <= 0 || maxv > 255) return 0;

    size_t total = (size_t)w * (size_t)h * 3;
    unsigned char *buf = malloc(total);
    if (!buf) return 0;

    size_t n = fread(buf, 1, total, f);
    if (n != total) {
        free(buf);
        return 0;
    }

    *out_pixels = buf;
    *out_w = w;
    *out_h = h;
    return 1;
}

static int sanitize_output_name(const char *src, char *dst, size_t dst_sz) {
    size_t j = 0;
    for (size_t i = 0; src[i] != '\0' && j + 1 < dst_sz; i++) {
        unsigned char c = (unsigned char)src[i];
        if (isalnum(c) || c == '-' || c == '_' || c == '.') {
            dst[j++] = (char)c;
        }
    }
    dst[j] = '\0';
    return (j > 0);
}

static void handle_capture(const char *output_name) {
    qs_ensure_cache_dir();

    char safe_out[128] = {0};
    char cmd[1024];
    const char *grim = qs_tool_cpath("grim");
    const char *ppm_path = PPM_CACHE_PATH;
    if (output_name && sanitize_output_name(output_name, safe_out, sizeof(safe_out))) {
        snprintf(cmd, sizeof(cmd),
                 "%s -o '%s' -t ppm '%s' 2>/dev/null",
                 grim, safe_out, ppm_path);
    } else {
        snprintf(cmd, sizeof(cmd),
                 "%s -t ppm '%s' 2>/dev/null",
                 grim, ppm_path);
    }

    int rc = system(cmd);
    if (rc != 0) {
        unlink(PPM_CACHE_PATH);
        printf("{\"type\":\"ready\",\"ok\":false}\n");
        return;
    }

    FILE *f = fopen(PPM_CACHE_PATH, "rb");
    if (!f) {
        unlink(PPM_CACHE_PATH);
        printf("{\"type\":\"ready\",\"ok\":false}\n");
        return;
    }

    unsigned char *new_pixels = NULL;
    int nw = 0, nh = 0;
    int ok = load_ppm_stream(f, &new_pixels, &nw, &nh);
    fclose(f);
    unlink(PPM_CACHE_PATH);

    if (!ok) {
        printf("{\"type\":\"ready\",\"ok\":false}\n");
        return;
    }

    free_frame();
    g_pixels = new_pixels;
    g_width = nw;
    g_height = nh;
    printf("{\"type\":\"ready\",\"ok\":true,\"w\":%d,\"h\":%d}\n", g_width, g_height);
}

static void handle_sample(int x, int y) {
    if (!g_pixels || g_width <= 0 || g_height <= 0) {
        printf("{\"type\":\"sample\",\"ok\":false}\n");
        return;
    }

    if (x < 0) x = 0;
    if (x >= g_width) x = g_width - 1;
    if (y < 0) y = 0;
    if (y >= g_height) y = g_height - 1;

    size_t idx = ((size_t)y * (size_t)g_width + (size_t)x) * 3;
    unsigned char r = g_pixels[idx];
    unsigned char g = g_pixels[idx + 1];
    unsigned char b = g_pixels[idx + 2];

    printf("{\"type\":\"sample\",\"ok\":true,\"hex\":\"#%02x%02x%02x\",\"grid\":[", r, g, b);

    int first = 1;
    for (int dy = -4; dy <= 4; dy++) {
        int sy = y + dy;
        if (sy < 0) sy = 0;
        if (sy >= g_height) sy = g_height - 1;
        for (int dx = -4; dx <= 4; dx++) {
            int sx = x + dx;
            if (sx < 0) sx = 0;
            if (sx >= g_width) sx = g_width - 1;
            size_t pidx = ((size_t)sy * (size_t)g_width + (size_t)sx) * 3;
            if (!first) putchar(',');
            first = 0;
            printf("\"#%02x%02x%02x\"", g_pixels[pidx], g_pixels[pidx + 1], g_pixels[pidx + 2]);
        }
    }
    printf("]}\n");
}

static int pick_live_pixel(int gx, int gy, unsigned char *r_out, unsigned char *g_out, unsigned char *b_out) {
    if (gx < 0) gx = 0;
    if (gy < 0) gy = 0;

    char cmd[1024];
    snprintf(cmd, sizeof(cmd),
             "%s -g '%d,%d 1x1' -t ppm - 2>/dev/null",
             qs_tool_cpath("grim"), gx, gy);
    FILE *fp = popen(cmd, "r");
    if (!fp) return 0;

    unsigned char *px = NULL;
    int w = 0, h = 0;
    int ok = load_ppm_stream(fp, &px, &w, &h);
    pclose(fp);

    if (!ok || !px) {
        free(px);
        return 0;
    }

    *r_out = px[0];
    *g_out = px[1];
    *b_out = px[2];
    free(px);
    return 1;
}

static void handle_pick(int gx, int gy, int lx, int ly) {
    unsigned char r = 0x89, g = 0xb4, b = 0xfa;
    if (pick_live_pixel(gx, gy, &r, &g, &b)) {
        printf("{\"type\":\"picked\",\"ok\":true,\"hex\":\"#%02x%02x%02x\"}\n", r, g, b);
        return;
    }

    // Fallback para o quadro em RAM caso o compositor recuse captura pontual
    if (g_pixels && g_width > 0 && g_height > 0) {
        if (lx < 0) lx = 0;
        if (lx >= g_width) lx = g_width - 1;
        if (ly < 0) ly = 0;
        if (ly >= g_height) ly = g_height - 1;
        size_t idx = ((size_t)ly * (size_t)g_width + (size_t)lx) * 3;
        r = g_pixels[idx];
        g = g_pixels[idx + 1];
        b = g_pixels[idx + 2];
        printf("{\"type\":\"picked\",\"ok\":true,\"hex\":\"#%02x%02x%02x\"}\n", r, g, b);
        return;
    }

    printf("{\"type\":\"picked\",\"ok\":false}\n");
}

int main(int argc, char *argv[]) {
    setvbuf(stdout, NULL, _IOLBF, 0);

    if (argc >= 4 && strcmp(argv[1], "pick") == 0) {
        int gx = atoi(argv[2]);
        int gy = atoi(argv[3]);
        handle_pick(gx, gy, gx, gy);
        return 0;
    }

    char line[512];
    while (fgets(line, sizeof(line), stdin)) {
        line[strcspn(line, "\r\n")] = '\0';
        if (line[0] == '\0') continue;

        if (strncmp(line, "capture", 7) == 0) {
            const char *arg = line + 7;
            while (*arg == ' ' || *arg == '\t') arg++;
            handle_capture(arg[0] ? arg : NULL);
        } else if (strncmp(line, "sample ", 7) == 0) {
            int x = 0, y = 0;
            if (sscanf(line + 7, "%d %d", &x, &y) == 2) {
                handle_sample(x, y);
            }
        } else if (strncmp(line, "pick ", 5) == 0) {
            int gx = 0, gy = 0, lx = 0, ly = 0;
            int n = sscanf(line + 5, "%d %d %d %d", &gx, &gy, &lx, &ly);
            if (n >= 2) {
                if (n < 4) { lx = gx; ly = gy; }
                handle_pick(gx, gy, lx, ly);
            }
        } else if (strcmp(line, "quit") == 0) {
            break;
        }
    }

    free_frame();
    unlink(PPM_CACHE_PATH);
    return 0;
}
