#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/file.h>
#include <sys/inotify.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>
#include <zlib.h>

#include "ext-data-control-v1-client-protocol.h"
#include "qs-paths.h"

#define MAX_HISTORY_ITEMS 1000
#define MAX_CAPTURE_BYTES (32U * 1024U * 1024U)
#define MAX_JSON_TEXT_BYTES 1536U
#define MAX_PREVIEW_BYTES 512U
#define MAX_OFFER_MIMES 64
#define INTERNAL_MARKER_MIME "application/x-qs-clipboard-internal"
#define CLIP_DIR_BUF  512
#define CLIP_PATH_BUF 1024
#define CLIP_TMP_BUF  2048

typedef enum {
    ITEM_TEXT = 0,
    ITEM_IMAGE = 1
} ClipType;

typedef struct {
    char id[65];
    ClipType type;
    char mime[96];
    int64_t timestamp;
    size_t size;
    int width;
    int height;
    char path[CLIP_PATH_BUF];
    char preview[768];
    char label[160];
    char *text;
    size_t text_len;
    char search_extra[256];
} ClipEntry;

typedef struct {
    ClipEntry *items;
    size_t count;
    size_t capacity;
} ClipHistory;

typedef struct PendingOffer {
    struct ext_data_control_offer_v1 *offer;
    char *mimes[MAX_OFFER_MIMES];
    size_t mime_count;
    struct PendingOffer *next;
} PendingOffer;

static char g_clip_dir[CLIP_DIR_BUF];
static char g_items_dir[CLIP_PATH_BUF];
static char g_history_path[CLIP_PATH_BUF];
static char g_favorites_path[CLIP_PATH_BUF];
static char g_texts_cache_path[CLIP_PATH_BUF];
static char g_lock_path[CLIP_PATH_BUF];
static char g_sock_path[104];

static volatile sig_atomic_t g_running = 1;
static int g_saw_initial_selection = 0;

static struct wl_display *g_display = NULL;
static struct wl_registry *g_registry = NULL;
static struct wl_seat *g_seat = NULL;
static struct ext_data_control_manager_v1 *g_dc_mgr = NULL;
static struct ext_data_control_device_v1 *g_dc_dev = NULL;
static PendingOffer *g_pending_offers = NULL;

static struct ext_data_control_source_v1 *g_active_source = NULL;
static uint8_t *g_active_data = NULL;
static size_t g_active_size = 0;
static ClipType g_active_type = ITEM_TEXT;
static char g_active_mime[96] = {0};
static char g_active_id[65] = {0};
static char g_last_selection_id[65] = {0};

static ClipHistory g_history = {NULL, 0, 0};
static ClipHistory g_favorites = {NULL, 0, 0};

static void on_sigterm(int sig) {
    (void)sig;
    g_running = 0;
}

static void init_paths(void) {
    const char *home = getenv("HOME");
    if (!home || !home[0]) {
        home = "/tmp";
    }
    snprintf(g_clip_dir, sizeof(g_clip_dir), "%.450s/.cache/quickshell/clipboard", home);
    snprintf(g_items_dir, sizeof(g_items_dir), "%.511s/items", g_clip_dir);
    snprintf(g_history_path, sizeof(g_history_path), "%.511s/history.json", g_clip_dir);
    snprintf(g_favorites_path, sizeof(g_favorites_path), "%.511s/favorites.json", g_clip_dir);
    snprintf(g_texts_cache_path, sizeof(g_texts_cache_path), "%.511s/texts.cache", g_clip_dir);
    snprintf(g_lock_path, sizeof(g_lock_path), "%.511s/daemon.lock", g_clip_dir);
    const char *xdg = getenv("XDG_RUNTIME_DIR");
    if (xdg && xdg[0] && strlen(xdg) < 76) {
        snprintf(g_sock_path, sizeof(g_sock_path), "%.75s/qs-clipboard.sock", xdg);
    } else if (strlen(g_clip_dir) < 90) {
        snprintf(g_sock_path, sizeof(g_sock_path), "%.89s/daemon.sock", g_clip_dir);
    } else {
        snprintf(g_sock_path, sizeof(g_sock_path), "/tmp/qs-clipboard-%u.sock", (unsigned)getuid());
    }
}

static int ensure_dir_recursive(const char *path) {
    char tmp[PATH_MAX];
    size_t len = strlen(path);
    if (len == 0 || len >= sizeof(tmp)) return -1;
    memcpy(tmp, path, len + 1);
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            if (mkdir(tmp, 0755) != 0 && errno != EEXIST) return -1;
            *p = '/';
        }
    }
    if (mkdir(tmp, 0755) != 0 && errno != EEXIST) return -1;
    return 0;
}

static void ensure_cache_dirs(void) {
    ensure_dir_recursive(g_items_dir);
}

/* =========================================================================
 * SHA-256 puro em C (deduplicação determinística)
 * ========================================================================= */
typedef struct {
    uint32_t state[8];
    uint64_t bitlen;
    uint8_t data[64];
    size_t datalen;
} Sha256Ctx;

static inline uint32_t rotr32(uint32_t x, uint32_t n) {
    return (x >> n) | (x << (32 - n));
}

static void sha256_transform(Sha256Ctx *ctx, const uint8_t data[64]) {
    static const uint32_t k[64] = {
        0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
        0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
        0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
        0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
        0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
        0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
        0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
        0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
    };
    uint32_t m[64];
    for (int i = 0; i < 16; i++) {
        m[i] = ((uint32_t)data[i * 4] << 24) | ((uint32_t)data[i * 4 + 1] << 16) |
               ((uint32_t)data[i * 4 + 2] << 8) | ((uint32_t)data[i * 4 + 3]);
    }
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = rotr32(m[i - 15], 7) ^ rotr32(m[i - 15], 18) ^ (m[i - 15] >> 3);
        uint32_t s1 = rotr32(m[i - 2], 17) ^ rotr32(m[i - 2], 19) ^ (m[i - 2] >> 10);
        m[i] = m[i - 16] + s0 + m[i - 7] + s1;
    }
    uint32_t a = ctx->state[0], b = ctx->state[1], c = ctx->state[2], d = ctx->state[3];
    uint32_t e = ctx->state[4], f = ctx->state[5], g = ctx->state[6], h = ctx->state[7];
    for (int i = 0; i < 64; i++) {
        uint32_t S1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25);
        uint32_t ch = (e & f) ^ ((~e) & g);
        uint32_t temp1 = h + S1 + ch + k[i] + m[i];
        uint32_t S0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22);
        uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t temp2 = S0 + maj;
        h = g; g = f; f = e; e = d + temp1;
        d = c; c = b; b = a; a = temp1 + temp2;
    }
    ctx->state[0] += a; ctx->state[1] += b; ctx->state[2] += c; ctx->state[3] += d;
    ctx->state[4] += e; ctx->state[5] += f; ctx->state[6] += g; ctx->state[7] += h;
}

static void sha256_init(Sha256Ctx *ctx) {
    ctx->datalen = 0;
    ctx->bitlen = 0;
    ctx->state[0] = 0x6a09e667; ctx->state[1] = 0xbb67ae85;
    ctx->state[2] = 0x3c6ef372; ctx->state[3] = 0xa54ff53a;
    ctx->state[4] = 0x510e527f; ctx->state[5] = 0x9b05688c;
    ctx->state[6] = 0x1f83d9ab; ctx->state[7] = 0x5be0cd19;
}

static void sha256_update(Sha256Ctx *ctx, const uint8_t *data, size_t len) {
    for (size_t i = 0; i < len; i++) {
        ctx->data[ctx->datalen++] = data[i];
        if (ctx->datalen == 64) {
            sha256_transform(ctx, ctx->data);
            ctx->bitlen += 512;
            ctx->datalen = 0;
        }
    }
}

static void sha256_final_hex(Sha256Ctx *ctx, char out_hex[65]) {
    size_t i = ctx->datalen;
    if (ctx->datalen < 56) {
        ctx->data[i++] = 0x80;
        while (i < 56) ctx->data[i++] = 0x00;
    } else {
        ctx->data[i++] = 0x80;
        while (i < 64) ctx->data[i++] = 0x00;
        sha256_transform(ctx, ctx->data);
        memset(ctx->data, 0, 56);
    }
    ctx->bitlen += (uint64_t)ctx->datalen * 8;
    for (int j = 0; j < 8; j++) {
        ctx->data[63 - j] = (uint8_t)((ctx->bitlen >> (j * 8)) & 0xffU);
    }
    sha256_transform(ctx, ctx->data);
    static const char hex[] = "0123456789abcdef";
    for (int j = 0; j < 8; j++) {
        uint32_t v = ctx->state[j];
        out_hex[j * 8 + 0] = hex[(v >> 28) & 0xf];
        out_hex[j * 8 + 1] = hex[(v >> 24) & 0xf];
        out_hex[j * 8 + 2] = hex[(v >> 20) & 0xf];
        out_hex[j * 8 + 3] = hex[(v >> 16) & 0xf];
        out_hex[j * 8 + 4] = hex[(v >> 12) & 0xf];
        out_hex[j * 8 + 5] = hex[(v >> 8) & 0xf];
        out_hex[j * 8 + 6] = hex[(v >> 4) & 0xf];
        out_hex[j * 8 + 7] = hex[v & 0xf];
    }
    out_hex[64] = '\0';
}

static void compute_id_hex(ClipType type, const uint8_t *data, size_t len, char out_hex[65]) {
    Sha256Ctx ctx;
    uint8_t prefix = (type == ITEM_IMAGE) ? 'I' : 'T';
    sha256_init(&ctx);
    sha256_update(&ctx, &prefix, 1);
    if (data && len > 0) sha256_update(&ctx, data, len);
    sha256_final_hex(&ctx, out_hex);
}

/* =========================================================================
 * Utilitários UTF-8, JSON e Metadados de Imagem
 * ========================================================================= */
static int utf8_seq_len(const uint8_t *s, size_t rem) {
    uint8_t b = s[0];
    if (b < 0x80) return (b == 0) ? -1 : 1;
    if ((b & 0xE0) == 0xC0) {
        if (rem < 2 || b < 0xC2 || (s[1] & 0xC0) != 0x80) return -1;
        return 2;
    }
    if ((b & 0xF0) == 0xE0) {
        if (rem < 3 || (s[1] & 0xC0) != 0x80 || (s[2] & 0xC0) != 0x80) return -1;
        if (b == 0xE0 && s[1] < 0xA0) return -1;
        if (b == 0xED && s[1] >= 0xA0) return -1;
        return 3;
    }
    if ((b & 0xF8) == 0xF0) {
        if (rem < 4 || (s[1] & 0xC0) != 0x80 || (s[2] & 0xC0) != 0x80 || (s[3] & 0xC0) != 0x80) return -1;
        if (b == 0xF0 && s[1] < 0x90) return -1;
        if (b == 0xF4 && s[1] > 0x8F) return -1;
        if (b > 0xF4) return -1;
        return 4;
    }
    return -1;
}

static char *sanitize_utf8_alloc(const uint8_t *src, size_t len, size_t max_out, size_t *out_len) {
    if (!src || len == 0) {
        if (out_len) *out_len = 0;
        char *empty = malloc(1);
        if (empty) empty[0] = '\0';
        return empty;
    }

    // Pula linhas vazias puras no início (CR/LF)
    size_t start = 0;
    while (start < len && (src[start] == '\r' || src[start] == '\n')) {
        start++;
    }

    // Trunca linhas vazias puras e bytes nulos no final
    size_t end = len;
    while (end > start && (src[end - 1] == '\r' || src[end - 1] == '\n' || src[end - 1] == '\0')) {
        end--;
    }
    if (start >= end) {
        if (out_len) *out_len = 0;
        char *empty = malloc(1);
        if (empty) empty[0] = '\0';
        return empty;
    }

    size_t cap = (end - start < max_out ? end - start : max_out) + 8;
    char *dst = malloc(cap);
    if (!dst) return NULL;

    size_t i = start, o = 0;
    while (i < end && o < max_out) {
        // Normalização CRLF -> LF (elimina \r redundante economizando espaço)
        if (src[i] == '\r') {
            if (i + 1 < end && src[i + 1] == '\n') {
                i++;
            }
            if (o + 1 > max_out) break;
            dst[o++] = '\n';
            i++;
            continue;
        }

        // Remove sequências ANSI Escape (ex.: \x1b[31m) comuns em terminais
        if (src[i] == 0x1b && i + 1 < end && src[i + 1] == '[') {
            size_t j = i + 2;
            while (j < end && ((src[j] >= '0' && src[j] <= '9') || src[j] == ';' || src[j] == '?')) {
                j++;
            }
            if (j < end && ((src[j] >= 'A' && src[j] <= 'Z') || (src[j] >= 'a' && src[j] <= 'z') || src[j] == 'm' || src[j] == 'K' || src[j] == 'H')) {
                i = j + 1;
                continue;
            }
        }

        // Ignora caracteres de controle ASCII < 32 (exceto tab e newline)
        if (src[i] < 32 && src[i] != '\t' && src[i] != '\n') {
            i++;
            continue;
        }

        int sl = utf8_seq_len(src + i, end - i);
        if (sl > 0) {
            if (o + (size_t)sl > max_out) break;
            memcpy(dst + o, src + i, (size_t)sl);
            o += (size_t)sl;
            i += (size_t)sl;
        } else {
            if (src[i] == 0) {
                i++;
                continue;
            }
            if (o + 1 > max_out) break;
            dst[o++] = '?';
            i++;
        }
    }
    dst[o] = '\0';
    if (out_len) *out_len = o;
    return dst;
}

static void make_utf8_preview(const char *src, char *dst, size_t dst_cap) {
    if (!src || dst_cap == 0) return;
    size_t src_len = strlen(src);
    size_t limit = dst_cap - 1;
    if (limit > MAX_PREVIEW_BYTES) limit = MAX_PREVIEW_BYTES;

    // Estratégia Cliphist: Pula todo whitespace/quebra inicial
    size_t i = 0;
    while (i < src_len && ((uint8_t)src[i] <= ' ' || src[i] == '\r' || src[i] == '\n')) {
        i++;
    }

    size_t o = 0;
    int consecutive_spaces = 0;
    int consecutive_newlines = 0;
    int total_lines = 1;
    const int max_preview_lines = 4;

    while (i < src_len && o < limit) {
        uint8_t c = (uint8_t)src[i];

        if (c == '\r') {
            i++;
            continue;
        }

        if (c == '\n') {
            consecutive_newlines++;
            consecutive_spaces = 0;
            i++;
            // Colapsa quebras consecutivas de linha (sem blocos vazios inúteis)
            if (consecutive_newlines > 1) {
                continue;
            }
            // Pula espaços/tabs redundantes no início da nova linha
            while (i < src_len && (src[i] == ' ' || src[i] == '\t')) {
                i++;
            }
            total_lines++;
            if (total_lines > max_preview_lines) break;
            if (o + 1 > limit) break;
            dst[o++] = '\n';
            continue;
        }

        consecutive_newlines = 0;

        if (c == ' ' || c == '\t') {
            consecutive_spaces++;
            i++;
            // Colapsa múltiplos espaços e tabs em um único espaço
            if (consecutive_spaces > 1) {
                continue;
            }
            if (o + 1 > limit) break;
            dst[o++] = ' ';
            continue;
        }

        consecutive_spaces = 0;

        int sl = utf8_seq_len((const uint8_t *)(src + i), src_len - i);
        if (sl <= 0) {
            dst[o++] = '?';
            i++;
            continue;
        }
        if (o + (size_t)sl > limit) break;
        memcpy(dst + o, src + i, (size_t)sl);
        o += (size_t)sl;
        i += (size_t)sl;
    }

    // Remove espaços residuais no fim do preview
    while (o > 0 && (dst[o - 1] == ' ' || dst[o - 1] == '\t' || dst[o - 1] == '\n')) {
        o--;
    }
    dst[o] = '\0';
}

static int is_whitespace_only(const uint8_t *data, size_t len) {
    for (size_t i = 0; i < len; i++) {
        uint8_t c = data[i];
        if (c != ' ' && c != '\t' && c != '\r' && c != '\n' && c != '\v' && c != '\f') {
            return 0;
        }
    }
    return 1;
}

static const char *ext_for_mime(const char *mime) {
    if (!mime) return "bin";
    if (strcasestr(mime, "png")) return "png";
    if (strcasestr(mime, "jpeg") || strcasestr(mime, "jpg")) return "jpg";
    if (strcasestr(mime, "webp")) return "webp";
    if (strcasestr(mime, "bmp")) return "bmp";
    if (strcasestr(mime, "gif")) return "gif";
    if (strcasestr(mime, "tiff")) return "tiff";
    return "img";
}

static const char *short_format_for_mime(const char *mime) {
    if (!mime) return "IMG";
    if (strcasestr(mime, "png")) return "PNG";
    if (strcasestr(mime, "jpeg") || strcasestr(mime, "jpg")) return "JPG";
    if (strcasestr(mime, "webp")) return "WEBP";
    if (strcasestr(mime, "bmp")) return "BMP";
    if (strcasestr(mime, "gif")) return "GIF";
    if (strcasestr(mime, "tiff")) return "TIFF";
    return "IMG";
}

static void format_size_str(size_t bytes, char *out, size_t cap) {
    if (bytes < 1024U) {
        snprintf(out, cap, "%zu B", bytes);
    } else if (bytes < 1024U * 1024U) {
        snprintf(out, cap, "%.1f KB", (double)bytes / 1024.0);
    } else {
        snprintf(out, cap, "%.1f MB", (double)bytes / (1024.0 * 1024.0));
    }
}

static void probe_image_dimensions(const uint8_t *buf, size_t len, const char *mime, int *out_w, int *out_h) {
    *out_w = 0;
    *out_h = 0;
    if (!buf || len < 16) return;

    /* PNG IHDR */
    if (len >= 24 && memcmp(buf, "\x89PNG\r\n\x1a\n", 8) == 0 && memcmp(buf + 12, "IHDR", 4) == 0) {
        uint32_t w = ((uint32_t)buf[16] << 24) | ((uint32_t)buf[17] << 16) | ((uint32_t)buf[18] << 8) | buf[19];
        uint32_t h = ((uint32_t)buf[20] << 24) | ((uint32_t)buf[21] << 16) | ((uint32_t)buf[22] << 8) | buf[23];
        if (w > 0 && h > 0 && w < 65536 && h < 65536) {
            *out_w = (int)w;
            *out_h = (int)h;
            return;
        }
    }
    /* BMP */
    if (len >= 26 && buf[0] == 'B' && buf[1] == 'M') {
        int32_t w = (int32_t)(buf[18] | (buf[19] << 8) | (buf[20] << 16) | (buf[21] << 24));
        int32_t h = (int32_t)(buf[22] | (buf[23] << 8) | (buf[24] << 16) | (buf[25] << 24));
        if (h < 0) h = -h;
        if (w > 0 && h > 0 && w < 65536 && h < 65536) {
            *out_w = (int)w;
            *out_h = (int)h;
            return;
        }
    }
    /* GIF */
    if (len >= 10 && (memcmp(buf, "GIF87a", 6) == 0 || memcmp(buf, "GIF89a", 6) == 0)) {
        *out_w = (int)(buf[6] | (buf[7] << 8));
        *out_h = (int)(buf[8] | (buf[9] << 8));
        return;
    }
    /* WEBP */
    if (len >= 30 && memcmp(buf, "RIFF", 4) == 0 && memcmp(buf + 8, "WEBP", 4) == 0) {
        if (memcmp(buf + 12, "VP8X", 4) == 0 && len >= 30) {
            *out_w = 1 + (int)(buf[24] | (buf[25] << 8) | (buf[26] << 16));
            *out_h = 1 + (int)(buf[27] | (buf[28] << 8) | (buf[29] << 16));
            return;
        } else if (memcmp(buf + 12, "VP8 ", 4) == 0 && len >= 30) {
            *out_w = (int)((buf[26] | (buf[27] << 8)) & 0x3fff);
            *out_h = (int)((buf[28] | (buf[29] << 8)) & 0x3fff);
            return;
        } else if (memcmp(buf + 12, "VP8L", 4) == 0 && len >= 25) {
            uint32_t bits = (uint32_t)(buf[21] | (buf[22] << 8) | (buf[23] << 16) | (buf[24] << 24));
            *out_w = 1 + (int)(bits & 0x3fffU);
            *out_h = 1 + (int)((bits >> 14) & 0x3fffU);
            return;
        }
    }
    /* JPEG SOF */
    if ((mime && strcasestr(mime, "jp")) || (len >= 4 && buf[0] == 0xFF && buf[1] == 0xD8)) {
        size_t pos = 2;
        while (pos + 4 < len) {
            if (buf[pos] != 0xFF) { pos++; continue; }
            while (pos < len && buf[pos] == 0xFF) pos++;
            if (pos >= len) break;
            uint8_t marker = buf[pos++];
            if (marker == 0xD8 || marker == 0xD9 || marker == 0x00 || (marker >= 0xD0 && marker <= 0xD7)) continue;
            if (pos + 2 > len) break;
            uint16_t seglen = ((uint16_t)buf[pos] << 8) | buf[pos + 1];
            if (seglen < 2 || pos + seglen > len) break;
            if (marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC) {
                if (pos + 7 <= len) {
                    *out_h = (int)(((uint16_t)buf[pos + 3] << 8) | buf[pos + 4]);
                    *out_w = (int)(((uint16_t)buf[pos + 5] << 8) | buf[pos + 6]);
                    return;
                }
            }
            pos += seglen;
        }
    }
}

/* =========================================================================
 * Serialização e Leitura Atômica do history.json
 * ========================================================================= */
static void fprint_json_escaped_n(FILE *fp, const char *s, size_t max_len) {
    fputc('"', fp);
    if (s) {
        size_t i = 0;
        const uint8_t *p = (const uint8_t *)s;
        while (p[i] && i < max_len) {
            switch (p[i]) {
                case '"':  fputs("\\\"", fp); break;
                case '\\': fputs("\\\\", fp); break;
                case '\b': fputs("\\b", fp); break;
                case '\f': fputs("\\f", fp); break;
                case '\n': fputs("\\n", fp); break;
                case '\r': fputs("\\r", fp); break;
                case '\t': fputs("\\t", fp); break;
                default:
                    if (p[i] < 0x20) {
                        fprintf(fp, "\\u%04x", (unsigned)p[i]);
                    } else {
                        fputc(p[i], fp);
                    }
                    break;
            }
            i++;
        }
    }
    fputc('"', fp);
}

static void fprint_json_escaped(FILE *fp, const char *s) {
    fprint_json_escaped_n(fp, s, s ? strlen(s) : 0);
}

static size_t utf8_safe_prefix_len(const char *s, size_t len, size_t limit) {
    if (!s || len == 0) return 0;
    if (len <= limit) return len;
    size_t i = 0;
    while (i < limit) {
        int sl = utf8_seq_len((const uint8_t *)(s + i), len - i);
        if (sl <= 0) {
            if (i + 1 > limit) break;
            i++;
        } else {
            if (i + (size_t)sl > limit) break;
            i += (size_t)sl;
        }
    }
    return i;
}

static int hex_nibble_val(uint8_t c) {
    if (c >= '0' && c <= '9') return (int)(c - '0');
    if (c >= 'a' && c <= 'f') return (int)(c - 'a' + 10);
    if (c >= 'A' && c <= 'F') return (int)(c - 'A' + 10);
    return -1;
}

static int is_ascii_scheme_char(uint8_t c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
           (c >= '0' && c <= '9') || c == '+' || c == '-' || c == '.';
}

static size_t match_url_scheme_len(const char *s, size_t rem) {
    if (rem >= 8 && strncasecmp(s, "https://", 8) == 0) return 8;
    if (rem >= 7 && strncasecmp(s, "http://", 7) == 0) return 7;
    if (rem >= 7 && strncasecmp(s, "ftps://", 7) == 0) return 7;
    if (rem >= 6 && strncasecmp(s, "ftp://", 6) == 0) return 6;
    if (rem >= 7 && strncasecmp(s, "file://", 7) == 0) return 7;
    return 0;
}

static int is_url_stop_byte(uint8_t c) {
    return c <= 0x20 || c == '<' || c == '>' || c == '"' || c == '\'' || c == '`';
}

static int is_unsafe_decoded_codepoint(const uint8_t *seq, int sl) {
    /* Bloqueia controles C1 e NBSP (U+0080..U+00A0 = 0xC2 0x80..0xA0) */
    if (sl == 2 && seq[0] == 0xC2 && seq[1] <= 0xA0) return 1;
    /* Bloqueia caracteres invisíveis / BiDi override (U+200B..U+200F, U+2028..U+202F, U+2060..U+206F, U+FEFF) */
    if (sl == 3 && seq[0] == 0xE2 && seq[1] == 0x80 &&
        ((seq[2] >= 0x8B && seq[2] <= 0x8F) || (seq[2] >= 0xA8 && seq[2] <= 0xAF))) {
        return 1;
    }
    if (sl == 3 && seq[0] == 0xE2 && seq[1] == 0x81 && (seq[2] >= 0xA0 && seq[2] <= 0xAF)) {
        return 1;
    }
    if (sl == 3 && seq[0] == 0xEF && seq[1] == 0xBB && seq[2] == 0xBF) {
        return 1;
    }
    return 0;
}

/* Decodifica sequências percent-encoded UTF-8 (>= 0x80, ex.: %C3%A1 -> á) estritamente dentro de URLs
 * para exibição legível (estilo barra de endereços RFC 3987 IRI), preservando intactos delimitadores ASCII (%2F, %26, %20)
 * e sem jamais alterar os bytes brutos salvos para colagem RFC 3986. */
static size_t decode_url_percent_utf8_n(const char *src, size_t src_len, char *dst, size_t dst_cap) {
    if (!dst || dst_cap == 0) return 0;
    if (!src || src_len == 0) {
        dst[0] = '\0';
        return 0;
    }

    size_t limit = dst_cap - 1;
    size_t i = 0;
    size_t o = 0;
    int in_url = 0;

    while (i < src_len && o < limit) {
        uint8_t ch = (uint8_t)src[i];

        if (!in_url) {
            int at_boundary = (i == 0) || !is_ascii_scheme_char((uint8_t)src[i - 1]);
            size_t sch_len = at_boundary ? match_url_scheme_len(src + i, src_len - i) : 0;
            if (sch_len > 0 && o + sch_len <= limit) {
                memcpy(dst + o, src + i, sch_len);
                o += sch_len;
                i += sch_len;
                in_url = 1;
                continue;
            }
        } else if (is_url_stop_byte(ch)) {
            in_url = 0;
        }

        if (in_url && ch == '%' && i + 2 < src_len) {
            int hi0 = hex_nibble_val((uint8_t)src[i + 1]);
            int lo0 = hex_nibble_val((uint8_t)src[i + 2]);
            if (hi0 >= 0 && lo0 >= 0) {
                uint8_t b0 = (uint8_t)((hi0 << 4) | lo0);
                int need = 0;
                if (b0 >= 0xC2 && b0 <= 0xDF) need = 2;
                else if (b0 >= 0xE0 && b0 <= 0xEF) need = 3;
                else if (b0 >= 0xF0 && b0 <= 0xF4) need = 4;

                if (need >= 2 && i + (size_t)need * 3U <= src_len) {
                    uint8_t seq[4] = {b0, 0, 0, 0};
                    int ok = 1;
                    for (int k = 1; k < need; k++) {
                        size_t p = i + (size_t)k * 3U;
                        if (src[p] != '%') { ok = 0; break; }
                        int hk = hex_nibble_val((uint8_t)src[p + 1]);
                        int lk = hex_nibble_val((uint8_t)src[p + 2]);
                        if (hk < 0 || lk < 0) { ok = 0; break; }
                        seq[k] = (uint8_t)((hk << 4) | lk);
                    }
                    if (ok && utf8_seq_len(seq, (size_t)need) == need && !is_unsafe_decoded_codepoint(seq, need)) {
                        if (o + (size_t)need > limit) break;
                        memcpy(dst + o, seq, (size_t)need);
                        o += (size_t)need;
                        i += (size_t)need * 3U;
                        continue;
                    }
                }
            }
        }

        int sl = utf8_seq_len((const uint8_t *)(src + i), src_len - i);
        if (sl > 1) {
            if (o + (size_t)sl > limit) break;
            memcpy(dst + o, src + i, (size_t)sl);
            o += (size_t)sl;
            i += (size_t)sl;
        } else {
            dst[o++] = (char)ch;
            i++;
        }
    }

    dst[o] = '\0';
    return o;
}

static void history_free(ClipHistory *h) {
    for (size_t i = 0; i < h->count; i++) {
        free(h->items[i].text);
    }
    free(h->items);
    h->items = NULL;
    h->count = 0;
    h->capacity = 0;
}

static int is_id_in_favorites(const ClipHistory *favs, const char *id) {
    if (!favs || !id || !id[0]) return 0;
    for (size_t i = 0; i < favs->count; i++) {
        if (strcmp(favs->items[i].id, id) == 0) return 1;
    }
    return 0;
}

static int is_path_in_favorites(const ClipHistory *favs, const char *path) {
    if (!favs || !path || !path[0]) return 0;
    for (size_t i = 0; i < favs->count; i++) {
        if (favs->items[i].path[0] && strcmp(favs->items[i].path, path) == 0) return 1;
    }
    return 0;
}

static void history_remove_at(ClipHistory *h, size_t idx, int unlink_file) {
    if (idx >= h->count) return;
    if (unlink_file && h->items[idx].path[0]) {
        int still_used = 0;
        for (size_t j = 0; j < h->count; j++) {
            if (j != idx && strcmp(h->items[j].path, h->items[idx].path) == 0) {
                still_used = 1;
                break;
            }
        }
        if (!still_used && !is_path_in_favorites(&g_favorites, h->items[idx].path)) {
            unlink(h->items[idx].path);
        }
    }
    free(h->items[idx].text);
    for (size_t j = idx; j + 1 < h->count; j++) {
        h->items[j] = h->items[j + 1];
    }
    h->count--;
}

/* =========================================================================
 * Armazenamento Único Compactado de Textos (zlib -> ~/.cache/quickshell/clipboard/texts.cache)
 * ========================================================================= */
static void wr_u16(uint8_t *p, uint16_t v) {
    p[0] = (uint8_t)(v & 0xffU);
    p[1] = (uint8_t)((v >> 8) & 0xffU);
}
static void wr_u32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xffU);
    p[1] = (uint8_t)((v >> 8) & 0xffU);
    p[2] = (uint8_t)((v >> 16) & 0xffU);
    p[3] = (uint8_t)((v >> 24) & 0xffU);
}
static void wr_u64(uint8_t *p, uint64_t v) {
    for (int i = 0; i < 8; i++) p[i] = (uint8_t)((v >> (i * 8)) & 0xffU);
}
static uint16_t rd_u16(const uint8_t *p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}
static uint32_t rd_u32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static uint64_t rd_u64(const uint8_t *p) {
    uint64_t v = 0;
    for (int i = 0; i < 8; i++) v |= ((uint64_t)p[i] << (i * 8));
    return v;
}

static int texts_cache_save_atomic(const ClipHistory *h) {
    ensure_cache_dirs();

    uint32_t text_count = 0;
    size_t raw_size = 8; /* magic "QCT1" + uint32 count */
    for (size_t i = 0; i < h->count; i++) {
        const ClipEntry *e = &h->items[i];
        if (e->type != ITEM_TEXT || !e->text) continue;
        size_t id_len = strlen(e->id);
        size_t mime_len = strlen(e->mime);
        size_t lbl_len = strlen(e->label);
        size_t prev_len = strlen(e->preview);
        size_t srch_len = strlen(e->search_extra);
        size_t tlen = e->text_len > 0 ? e->text_len : strlen(e->text);
        if (raw_size + 32 + id_len + mime_len + lbl_len + prev_len + srch_len + tlen > 128U * 1024U * 1024U) {
            break;
        }
        raw_size += 2 + id_len + 8 + 8 + 2 + mime_len + 2 + lbl_len + 2 + prev_len + 2 + srch_len + 4 + tlen;
        text_count++;
    }

    uint8_t *raw_buf = malloc(raw_size > 0 ? raw_size : 8);
    if (!raw_buf) return -1;

    size_t pos = 0;
    memcpy(raw_buf + pos, "QCT1", 4); pos += 4;
    wr_u32(raw_buf + pos, text_count); pos += 4;

    uint32_t written = 0;
    for (size_t i = 0; i < h->count && written < text_count; i++) {
        const ClipEntry *e = &h->items[i];
        if (e->type != ITEM_TEXT || !e->text) continue;
        uint16_t id_len = (uint16_t)strlen(e->id);
        uint16_t mime_len = (uint16_t)strlen(e->mime);
        uint16_t lbl_len = (uint16_t)strlen(e->label);
        uint16_t prev_len = (uint16_t)strlen(e->preview);
        uint16_t srch_len = (uint16_t)strlen(e->search_extra);
        uint32_t tlen = (uint32_t)(e->text_len > 0 ? e->text_len : strlen(e->text));

        wr_u16(raw_buf + pos, id_len); pos += 2;
        memcpy(raw_buf + pos, e->id, id_len); pos += id_len;
        wr_u64(raw_buf + pos, (uint64_t)e->timestamp); pos += 8;
        wr_u64(raw_buf + pos, (uint64_t)e->size); pos += 8;
        wr_u16(raw_buf + pos, mime_len); pos += 2;
        memcpy(raw_buf + pos, e->mime, mime_len); pos += mime_len;
        wr_u16(raw_buf + pos, lbl_len); pos += 2;
        memcpy(raw_buf + pos, e->label, lbl_len); pos += lbl_len;
        wr_u16(raw_buf + pos, prev_len); pos += 2;
        memcpy(raw_buf + pos, e->preview, prev_len); pos += prev_len;
        wr_u16(raw_buf + pos, srch_len); pos += 2;
        memcpy(raw_buf + pos, e->search_extra, srch_len); pos += srch_len;
        wr_u32(raw_buf + pos, tlen); pos += 4;
        if (tlen > 0) { memcpy(raw_buf + pos, e->text, tlen); pos += tlen; }
        written++;
    }

    uLongf comp_cap = compressBound((uLong)pos);
    uint8_t *comp_buf = malloc(16U + comp_cap);
    if (!comp_buf) { free(raw_buf); return -1; }

    uLongf comp_len = comp_cap;
    int zrc = compress2(comp_buf + 16, &comp_len, raw_buf, (uLong)pos, Z_BEST_COMPRESSION);
    free(raw_buf);
    if (zrc != Z_OK) { free(comp_buf); return -1; }

    memcpy(comp_buf, "QSCZ", 4);
    wr_u32(comp_buf + 4, 1U);
    wr_u64(comp_buf + 8, (uint64_t)pos);

    char tmp_path[CLIP_TMP_BUF];
    snprintf(tmp_path, sizeof(tmp_path), "%.1023s.tmp.%d", g_texts_cache_path, (int)getpid());
    int fd = open(tmp_path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) { free(comp_buf); return -1; }

    size_t total = 16U + (size_t)comp_len;
    size_t off = 0;
    while (off < total) {
        ssize_t w = write(fd, comp_buf + off, total - off);
        if (w < 0) {
            if (errno == EINTR) continue;
            close(fd);
            unlink(tmp_path);
            free(comp_buf);
            return -1;
        }
        off += (size_t)w;
    }
    fsync(fd);
    close(fd);
    free(comp_buf);

    if (rename(tmp_path, g_texts_cache_path) != 0) {
        unlink(tmp_path);
        return -1;
    }
    return 0;
}

static int texts_cache_load(ClipHistory *out) {
    history_free(out);
    FILE *fp = fopen(g_texts_cache_path, "rb");
    if (!fp) return 0;

    fseek(fp, 0, SEEK_END);
    long fsz = ftell(fp);
    if (fsz < 16 || fsz > 128L * 1024L * 1024L) {
        fclose(fp);
        return 0;
    }
    fseek(fp, 0, SEEK_SET);
    uint8_t *comp_buf = malloc((size_t)fsz);
    if (!comp_buf) { fclose(fp); return -1; }
    size_t nr = fread(comp_buf, 1, (size_t)fsz, fp);
    fclose(fp);

    if (nr < 16 || memcmp(comp_buf, "QSCZ", 4) != 0 || rd_u32(comp_buf + 4) != 1U) {
        free(comp_buf);
        return -1;
    }
    uint64_t raw_size_u64 = rd_u64(comp_buf + 8);
    if (raw_size_u64 < 8 || raw_size_u64 > 128ULL * 1024ULL * 1024ULL) {
        free(comp_buf);
        return -1;
    }

    size_t raw_size = (size_t)raw_size_u64;
    uint8_t *raw_buf = malloc(raw_size);
    if (!raw_buf) { free(comp_buf); return -1; }

    uLongf dest_len = (uLongf)raw_size;
    int zrc = uncompress(raw_buf, &dest_len, comp_buf + 16, (uLong)(nr - 16));
    free(comp_buf);
    if (zrc != Z_OK || dest_len < 8 || memcmp(raw_buf, "QCT1", 4) != 0) {
        free(raw_buf);
        return -1;
    }

    uint32_t count = rd_u32(raw_buf + 4);
    size_t pos = 8;
    for (uint32_t i = 0; i < count && pos < dest_len; i++) {
        ClipEntry e;
        memset(&e, 0, sizeof(e));
        e.type = ITEM_TEXT;

        if (pos + 2 > dest_len) break;
        uint16_t id_len = rd_u16(raw_buf + pos); pos += 2;
        if (pos + id_len + 16 > dest_len) break;
        size_t cid = id_len < sizeof(e.id) - 1 ? id_len : sizeof(e.id) - 1;
        memcpy(e.id, raw_buf + pos, cid); e.id[cid] = '\0';
        pos += id_len;

        e.timestamp = (int64_t)rd_u64(raw_buf + pos); pos += 8;
        e.size = (size_t)rd_u64(raw_buf + pos); pos += 8;

        if (pos + 2 > dest_len) break;
        uint16_t mime_len = rd_u16(raw_buf + pos); pos += 2;
        if (pos + mime_len > dest_len) break;
        size_t cm = mime_len < sizeof(e.mime) - 1 ? mime_len : sizeof(e.mime) - 1;
        memcpy(e.mime, raw_buf + pos, cm); e.mime[cm] = '\0';
        pos += mime_len;

        if (pos + 2 > dest_len) break;
        uint16_t lbl_len = rd_u16(raw_buf + pos); pos += 2;
        if (pos + lbl_len > dest_len) break;
        size_t cl = lbl_len < sizeof(e.label) - 1 ? lbl_len : sizeof(e.label) - 1;
        memcpy(e.label, raw_buf + pos, cl); e.label[cl] = '\0';
        pos += lbl_len;

        if (pos + 2 > dest_len) break;
        uint16_t prev_len = rd_u16(raw_buf + pos); pos += 2;
        if (pos + prev_len > dest_len) break;
        size_t cp = prev_len < sizeof(e.preview) - 1 ? prev_len : sizeof(e.preview) - 1;
        memcpy(e.preview, raw_buf + pos, cp); e.preview[cp] = '\0';
        pos += prev_len;

        if (pos + 2 > dest_len) break;
        uint16_t srch_len = rd_u16(raw_buf + pos); pos += 2;
        if (pos + srch_len > dest_len) break;
        size_t cs = srch_len < sizeof(e.search_extra) - 1 ? srch_len : sizeof(e.search_extra) - 1;
        memcpy(e.search_extra, raw_buf + pos, cs); e.search_extra[cs] = '\0';
        pos += srch_len;

        if (pos + 4 > dest_len) break;
        uint32_t tlen = rd_u32(raw_buf + pos); pos += 4;
        if (pos + tlen > dest_len) break;
        e.text = malloc((size_t)tlen + 1);
        if (!e.text) break;
        if (tlen > 0) memcpy(e.text, raw_buf + pos, tlen);
        e.text[tlen] = '\0';
        e.text_len = tlen;
        pos += tlen;

        if (out->count >= out->capacity) {
            size_t ncap = out->capacity == 0 ? 16 : out->capacity * 2;
            ClipEntry *ni = realloc(out->items, ncap * sizeof(ClipEntry));
            if (!ni) { free(e.text); break; }
            out->items = ni;
            out->capacity = ncap;
        }
        out->items[out->count++] = e;
    }

    free(raw_buf);
    return 0;
}

static int history_save_atomic(const ClipHistory *h) {
    ensure_cache_dirs();
    texts_cache_save_atomic(h);

    char tmp_path[CLIP_TMP_BUF];
    snprintf(tmp_path, sizeof(tmp_path), "%.1023s.tmp.%d", g_history_path, (int)getpid());
    FILE *fp = fopen(tmp_path, "w");
    if (!fp) return -1;

    fputs("{\"items\":[", fp);
    for (size_t i = 0; i < h->count; i++) {
        const ClipEntry *e = &h->items[i];
        if (i > 0) fputc(',', fp);
        fputc('{', fp);
        fputs("\"id\":", fp); fprint_json_escaped(fp, e->id);
        fputs(",\"type\":", fp); fprint_json_escaped(fp, e->type == ITEM_IMAGE ? "image" : "text");
        fputs(",\"mime\":", fp); fprint_json_escaped(fp, e->mime);
        fprintf(fp, ",\"timestamp\":%lld", (long long)e->timestamp);
        fprintf(fp, ",\"size\":%zu", e->size);
        if (e->type == ITEM_IMAGE) {
            fprintf(fp, ",\"width\":%d", e->width);
            fprintf(fp, ",\"height\":%d", e->height);
            fputs(",\"path\":", fp); fprint_json_escaped(fp, e->path);
        }
        fputs(",\"preview\":", fp); fprint_json_escaped(fp, e->preview);
        fputs(",\"label\":", fp); fprint_json_escaped(fp, e->label);
        fputs(",\"search\":", fp); fprint_json_escaped(fp, e->search_extra);
        fputc('}', fp);
    }
    fputs("]}\n", fp);
    fflush(fp);
    fsync(fileno(fp));
    fclose(fp);

    if (rename(tmp_path, g_history_path) != 0) {
        unlink(tmp_path);
        return -1;
    }
    return 0;
}

static int favorites_save_atomic(const ClipHistory *favs) {
    ensure_cache_dirs();

    char tmp_path[CLIP_TMP_BUF];
    snprintf(tmp_path, sizeof(tmp_path), "%.1023s.tmp.%d", g_favorites_path, (int)getpid());
    FILE *fp = fopen(tmp_path, "w");
    if (!fp) return -1;

    fputs("{\"items\":[", fp);
    for (size_t i = 0; i < favs->count; i++) {
        const ClipEntry *e = &favs->items[i];
        if (i > 0) fputc(',', fp);
        fputc('{', fp);
        fputs("\"id\":", fp); fprint_json_escaped(fp, e->id);
        fputs(",\"type\":", fp); fprint_json_escaped(fp, e->type == ITEM_IMAGE ? "image" : "text");
        fputs(",\"mime\":", fp); fprint_json_escaped(fp, e->mime);
        fprintf(fp, ",\"timestamp\":%lld", (long long)e->timestamp);
        fprintf(fp, ",\"size\":%zu", e->size);
        if (e->type == ITEM_IMAGE) {
            fprintf(fp, ",\"width\":%d", e->width);
            fprintf(fp, ",\"height\":%d", e->height);
            fputs(",\"path\":", fp); fprint_json_escaped(fp, e->path);
        } else {
            fputs(",\"text\":", fp);
            size_t tlen = e->text_len > 0 ? e->text_len : (e->text ? strlen(e->text) : 0);
            fprint_json_escaped_n(fp, e->text ? e->text : "", tlen);
        }
        fputs(",\"preview\":", fp); fprint_json_escaped(fp, e->preview);
        fputs(",\"label\":", fp); fprint_json_escaped(fp, e->label);
        fputs(",\"search\":", fp); fprint_json_escaped(fp, e->search_extra);
        fputc('}', fp);
    }
    fputs("]}\n", fp);
    fflush(fp);
    fsync(fileno(fp));
    fclose(fp);

    if (rename(tmp_path, g_favorites_path) != 0) {
        unlink(tmp_path);
        return -1;
    }
    return 0;
}

/* Parser JSON simples e seguro para o formato próprio de history.json */
static const char *skip_ws(const char *p) {
    while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
    return p;
}

static int parse_hex4(const char *p, uint32_t *out) {
    uint32_t v = 0;
    for (int i = 0; i < 4; i++) {
        char c = p[i];
        v <<= 4;
        if (c >= '0' && c <= '9') v |= (uint32_t)(c - '0');
        else if (c >= 'a' && c <= 'f') v |= (uint32_t)(c - 'a' + 10);
        else if (c >= 'A' && c <= 'F') v |= (uint32_t)(c - 'A' + 10);
        else return -1;
    }
    *out = v;
    return 0;
}

static size_t encode_utf8(uint32_t cp, char *out) {
    if (cp < 0x80) {
        out[0] = (char)cp;
        return 1;
    } else if (cp < 0x800) {
        out[0] = (char)(0xC0 | (cp >> 6));
        out[1] = (char)(0x80 | (cp & 0x3F));
        return 2;
    } else if (cp < 0x10000) {
        out[0] = (char)(0xE0 | (cp >> 12));
        out[1] = (char)(0x80 | ((cp >> 6) & 0x3F));
        out[2] = (char)(0x80 | (cp & 0x3F));
        return 3;
    } else {
        out[0] = (char)(0xF0 | (cp >> 18));
        out[1] = (char)(0x80 | ((cp >> 12) & 0x3F));
        out[2] = (char)(0x80 | ((cp >> 6) & 0x3F));
        out[3] = (char)(0x80 | (cp & 0x3F));
        return 4;
    }
}

static char *parse_json_str_alloc(const char **pp) {
    const char *p = skip_ws(*pp);
    if (*p != '"') return NULL;
    p++;
    size_t cap = 64, len = 0;
    char *buf = malloc(cap);
    if (!buf) return NULL;
    while (*p && *p != '"') {
        if (len + 8 >= cap) {
            cap *= 2;
            char *nb = realloc(buf, cap);
            if (!nb) { free(buf); return NULL; }
            buf = nb;
        }
        if (*p == '\\') {
            p++;
            if (!*p) break;
            switch (*p) {
                case '"':  buf[len++] = '"'; p++; break;
                case '\\': buf[len++] = '\\'; p++; break;
                case '/':  buf[len++] = '/'; p++; break;
                case 'b':  buf[len++] = '\b'; p++; break;
                case 'f':  buf[len++] = '\f'; p++; break;
                case 'n':  buf[len++] = '\n'; p++; break;
                case 'r':  buf[len++] = '\r'; p++; break;
                case 't':  buf[len++] = '\t'; p++; break;
                case 'u': {
                    uint32_t cp = 0;
                    if (parse_hex4(p + 1, &cp) == 0) {
                        p += 5;
                        len += encode_utf8(cp, buf + len);
                    } else {
                        buf[len++] = 'u';
                        p++;
                    }
                    break;
                }
                default: buf[len++] = *p++; break;
            }
        } else {
            buf[len++] = *p++;
        }
    }
    if (*p == '"') p++;
    buf[len] = '\0';
    *pp = p;
    return buf;
}

static long long parse_json_int(const char **pp) {
    const char *p = skip_ws(*pp);
    char *end = NULL;
    long long v = strtoll(p, &end, 10);
    *pp = end ? end : p;
    return v;
}

static const char *skip_json_value(const char *p) {
    p = skip_ws(p);
    if (*p == '"') {
        char *tmp = parse_json_str_alloc(&p);
        free(tmp);
        return p;
    }
    if (*p == '{') {
        p++;
        int depth = 1;
        while (*p && depth > 0) {
            if (*p == '"') {
                char *tmp = parse_json_str_alloc(&p);
                free(tmp);
                continue;
            }
            if (*p == '{') depth++;
            else if (*p == '}') depth--;
            p++;
        }
        return p;
    }
    if (*p == '[') {
        p++;
        int depth = 1;
        while (*p && depth > 0) {
            if (*p == '"') {
                char *tmp = parse_json_str_alloc(&p);
                free(tmp);
                continue;
            }
            if (*p == '[') depth++;
            else if (*p == ']') depth--;
            p++;
        }
        return p;
    }
    while (*p && *p != ',' && *p != '}' && *p != ']' && *p != ' ' && *p != '\n' && *p != '\r' && *p != '\t') p++;
    return p;
}

static int cmp_entry_desc(const void *a, const void *b) {
    const ClipEntry *ea = (const ClipEntry *)a;
    const ClipEntry *eb = (const ClipEntry *)b;
    if (eb->timestamp > ea->timestamp) return 1;
    if (eb->timestamp < ea->timestamp) return -1;
    return 0;
}

static int history_append_entry(ClipHistory *h, ClipEntry e) {
    if (h->count >= h->capacity) {
        size_t ncap = h->capacity == 0 ? 16 : h->capacity * 2;
        ClipEntry *ni = realloc(h->items, ncap * sizeof(ClipEntry));
        if (!ni) return -1;
        h->items = ni;
        h->capacity = ncap;
    }
    h->items[h->count++] = e;
    return 0;
}

static int history_load_from_path(const char *path, ClipHistory *h, int use_texts_cache) {
    history_free(h);

    ClipHistory cached_texts = {NULL, 0, 0};
    if (use_texts_cache) {
        texts_cache_load(&cached_texts);
    }

    FILE *fp = fopen(path, "r");
    int need_rebuild = 0;
    if (fp) {
        fseek(fp, 0, SEEK_END);
        long fsz = ftell(fp);
        if (fsz > 0 && fsz <= 64L * 1024L * 1024L) {
            fseek(fp, 0, SEEK_SET);
            char *raw = malloc((size_t)fsz + 1);
            if (raw) {
                size_t nr = fread(raw, 1, (size_t)fsz, fp);
                raw[nr] = '\0';
                const char *p = strstr(raw, "\"items\"");
                p = p ? strchr(p, '[') : NULL;
                if (p) {
                    p++;
                    while (*p) {
                        p = skip_ws(p);
                        if (*p == ']') break;
                        if (*p == ',') { p++; continue; }
                        if (*p != '{') break;
                        p++;

                        ClipEntry e;
                        memset(&e, 0, sizeof(e));

                        while (*p) {
                            p = skip_ws(p);
                            if (*p == '}') { p++; break; }
                            if (*p == ',') { p++; continue; }
                            if (*p != '"') { p++; continue; }

                            char *key = parse_json_str_alloc(&p);
                            if (!key) break;
                            p = skip_ws(p);
                            if (*p == ':') p++;
                            p = skip_ws(p);

                            if (strcmp(key, "id") == 0) {
                                char *v = parse_json_str_alloc(&p);
                                if (v) { snprintf(e.id, sizeof(e.id), "%s", v); free(v); }
                            } else if (strcmp(key, "type") == 0) {
                                char *v = parse_json_str_alloc(&p);
                                if (v) { e.type = (strcmp(v, "image") == 0) ? ITEM_IMAGE : ITEM_TEXT; free(v); }
                            } else if (strcmp(key, "mime") == 0) {
                                char *v = parse_json_str_alloc(&p);
                                if (v) { snprintf(e.mime, sizeof(e.mime), "%s", v); free(v); }
                            } else if (strcmp(key, "timestamp") == 0) {
                                e.timestamp = (int64_t)parse_json_int(&p);
                            } else if (strcmp(key, "size") == 0) {
                                e.size = (size_t)parse_json_int(&p);
                            } else if (strcmp(key, "width") == 0) {
                                e.width = (int)parse_json_int(&p);
                            } else if (strcmp(key, "height") == 0) {
                                e.height = (int)parse_json_int(&p);
                            } else if (strcmp(key, "path") == 0) {
                                char *v = parse_json_str_alloc(&p);
                                if (v) { snprintf(e.path, sizeof(e.path), "%s", v); free(v); }
                            } else if (strcmp(key, "preview") == 0) {
                                char *v = parse_json_str_alloc(&p);
                                if (v) { snprintf(e.preview, sizeof(e.preview), "%s", v); free(v); }
                            } else if (strcmp(key, "label") == 0) {
                                char *v = parse_json_str_alloc(&p);
                                if (v) { snprintf(e.label, sizeof(e.label), "%s", v); free(v); }
                            } else if (strcmp(key, "text") == 0) {
                                e.text = parse_json_str_alloc(&p);
                                if (e.text) e.text_len = strlen(e.text);
                            } else if (strcmp(key, "search") == 0) {
                                char *v = parse_json_str_alloc(&p);
                                if (v) { snprintf(e.search_extra, sizeof(e.search_extra), "%s", v); free(v); }
                            } else {
                                p = skip_json_value(p);
                            }
                            free(key);
                        }

                        int valid = 0;
                        if (e.id[0]) {
                            if (e.type == ITEM_IMAGE) {
                                valid = (e.path[0] && access(e.path, R_OK) == 0);
                            } else {
                                if (use_texts_cache) {
                                    for (size_t k = 0; k < cached_texts.count; k++) {
                                        if (cached_texts.items[k].text && strcmp(cached_texts.items[k].id, e.id) == 0) {
                                            free(e.text);
                                            e.text = cached_texts.items[k].text;
                                            e.text_len = cached_texts.items[k].text_len;
                                            cached_texts.items[k].text = NULL;
                                            cached_texts.items[k].text_len = 0;
                                            break;
                                        }
                                    }
                                }
                                if (!e.text && e.path[0] && access(e.path, R_OK) == 0) {
                                    FILE *tf = fopen(e.path, "rb");
                                    if (tf) {
                                        fseek(tf, 0, SEEK_END);
                                        long tsz = ftell(tf);
                                        if (tsz > 0 && (size_t)tsz <= MAX_CAPTURE_BYTES) {
                                            fseek(tf, 0, SEEK_SET);
                                            e.text = malloc((size_t)tsz + 1);
                                            if (e.text) {
                                                size_t tn = fread(e.text, 1, (size_t)tsz, tf);
                                                e.text[tn] = '\0';
                                                e.text_len = tn;
                                            }
                                        }
                                        fclose(tf);
                                    }
                                    unlink(e.path);
                                    e.path[0] = '\0';
                                    need_rebuild = 1;
                                }
                                valid = (e.text != NULL);
                            }
                        }

                        if (valid) {
                            if (history_append_entry(h, e) != 0) free(e.text);
                        } else {
                            free(e.text);
                        }
                    }
                }
                free(raw);
            }
        }
        fclose(fp);
    } else if (use_texts_cache && cached_texts.count > 0) {
        need_rebuild = 1;
    }

    if (use_texts_cache) {
        /* Recupera qualquer texto presente no texts.cache compactado que não estivesse em history.json */
        int recovered = 0;
        for (size_t k = 0; k < cached_texts.count; k++) {
            if (!cached_texts.items[k].text) continue;
            ClipEntry ce = cached_texts.items[k];
            cached_texts.items[k].text = NULL;
            if (history_append_entry(h, ce) == 0) {
                recovered = 1;
            } else {
                free(ce.text);
            }
        }
        history_free(&cached_texts);

        if (recovered && h->count > 1) {
            qsort(h->items, h->count, sizeof(ClipEntry), cmp_entry_desc);
        }
        if (need_rebuild || recovered) {
            history_save_atomic(h);
        }
    }
    return 0;
}

static int history_load(ClipHistory *h) {
    return history_load_from_path(g_history_path, h, 1);
}

static int favorites_load(ClipHistory *favs) {
    return history_load_from_path(g_favorites_path, favs, 0);
}

static int favorites_toggle(const char *id) {
    if (!id || !id[0]) return -1;
    ClipHistory favs = {NULL, 0, 0};
    favorites_load(&favs);

    ssize_t found_idx = -1;
    for (size_t i = 0; i < favs.count; i++) {
        if (strcmp(favs.items[i].id, id) == 0) {
            found_idx = (ssize_t)i;
            break;
        }
    }

    if (found_idx >= 0) {
        free(favs.items[found_idx].text);
        for (size_t j = (size_t)found_idx; j + 1 < favs.count; j++) {
            favs.items[j] = favs.items[j + 1];
        }
        favs.count--;
        favorites_save_atomic(&favs);
        history_free(&favs);
        return 0;
    }

    ClipHistory h = {NULL, 0, 0};
    history_load(&h);
    const ClipEntry *src_entry = NULL;
    for (size_t i = 0; i < h.count; i++) {
        if (strcmp(h.items[i].id, id) == 0) {
            src_entry = &h.items[i];
            break;
        }
    }

    if (!src_entry) {
        history_free(&h);
        history_free(&favs);
        return -1;
    }

    ClipEntry new_fav;
    memset(&new_fav, 0, sizeof(new_fav));
    snprintf(new_fav.id, sizeof(new_fav.id), "%s", src_entry->id);
    new_fav.type = src_entry->type;
    snprintf(new_fav.mime, sizeof(new_fav.mime), "%s", src_entry->mime);
    new_fav.timestamp = (int64_t)time(NULL);
    new_fav.size = src_entry->size;
    new_fav.width = src_entry->width;
    new_fav.height = src_entry->height;
    snprintf(new_fav.path, sizeof(new_fav.path), "%s", src_entry->path);
    snprintf(new_fav.preview, sizeof(new_fav.preview), "%s", src_entry->preview);
    snprintf(new_fav.label, sizeof(new_fav.label), "%s", src_entry->label);
    snprintf(new_fav.search_extra, sizeof(new_fav.search_extra), "%s", src_entry->search_extra);
    if (src_entry->text) {
        size_t tlen = src_entry->text_len > 0 ? src_entry->text_len : strlen(src_entry->text);
        new_fav.text = malloc(tlen + 1);
        if (new_fav.text) {
            memcpy(new_fav.text, src_entry->text, tlen);
            new_fav.text[tlen] = '\0';
            new_fav.text_len = tlen;
        }
    }

    if (favs.count >= favs.capacity) {
        size_t ncap = favs.capacity == 0 ? 16 : favs.capacity * 2;
        ClipEntry *ni = realloc(favs.items, ncap * sizeof(ClipEntry));
        if (!ni) {
            free(new_fav.text);
            history_free(&h);
            history_free(&favs);
            return -1;
        }
        favs.items = ni;
        favs.capacity = ncap;
    }
    for (size_t j = favs.count; j > 0; j--) {
        favs.items[j] = favs.items[j - 1];
    }
    favs.items[0] = new_fav;
    favs.count++;

    favorites_save_atomic(&favs);
    history_free(&h);
    history_free(&favs);
    return 1;
}

static int write_payload_atomic(const char *dest_path, const uint8_t *data, size_t len) {
    char tmp_path[CLIP_TMP_BUF];
    snprintf(tmp_path, sizeof(tmp_path), "%.1023s.tmp.%d", dest_path, (int)getpid());
    int fd = open(tmp_path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) return -1;

    size_t off = 0;
    while (off < len) {
        ssize_t w = write(fd, data + off, len - off);
        if (w < 0) {
            if (errno == EINTR) continue;
            close(fd);
            unlink(tmp_path);
            return -1;
        }
        off += (size_t)w;
    }
    fsync(fd);
    close(fd);
    if (rename(tmp_path, dest_path) != 0) {
        unlink(tmp_path);
        return -1;
    }
    return 0;
}

static int history_upsert(ClipHistory *h, ClipType type, const char *mime, const uint8_t *data, size_t len, char out_id[65]) {
    if (!data || len == 0 || len > MAX_CAPTURE_BYTES) return -1;
    if (type == ITEM_TEXT && is_whitespace_only(data, len)) return 1;

    ensure_cache_dirs();

    char *clean_text = NULL;
    size_t clean_len = 0;
    if (type == ITEM_TEXT) {
        clean_text = sanitize_utf8_alloc(data, len, MAX_CAPTURE_BYTES, &clean_len);
        if (!clean_text || clean_len == 0) {
            free(clean_text);
            return 1;
        }
    }

    char id[65];
    if (type == ITEM_TEXT) {
        compute_id_hex(type, (const uint8_t *)clean_text, clean_len, id);
    } else {
        compute_id_hex(type, data, len, id);
    }
    if (out_id) snprintf(out_id, 65, "%s", id);

    int64_t now = (int64_t)time(NULL);

    /* Se já existir, atualiza timestamp e move para o índice 0 (mais recente) */
    for (size_t i = 0; i < h->count; i++) {
        int exists_ok = (h->items[i].type == ITEM_IMAGE)
            ? (h->items[i].path[0] && access(h->items[i].path, R_OK) == 0)
            : (h->items[i].text != NULL);
        if (strcmp(h->items[i].id, id) == 0 && exists_ok) {
            ClipEntry existing = h->items[i];
            existing.timestamp = now;
            for (size_t j = i; j > 0; j--) {
                h->items[j] = h->items[j - 1];
            }
            h->items[0] = existing;
            free(clean_text);
            history_save_atomic(h);
            return 0;
        }
    }

    ClipEntry entry;
    memset(&entry, 0, sizeof(entry));
    snprintf(entry.id, sizeof(entry.id), "%s", id);
    entry.type = type;
    snprintf(entry.mime, sizeof(entry.mime), "%s", mime && mime[0] ? mime : (type == ITEM_IMAGE ? "image/png" : "text/plain;charset=utf-8"));
    entry.timestamp = now;
    entry.size = (type == ITEM_TEXT) ? clean_len : len;

    char size_str[32];
    format_size_str(entry.size, size_str, sizeof(size_str));

    if (type == ITEM_IMAGE) {
        const char *ext = ext_for_mime(entry.mime);
        snprintf(entry.path, sizeof(entry.path), "%.900s/%.24s.%.16s", g_items_dir, id, ext);
        if (write_payload_atomic(entry.path, data, len) != 0) {
            return -1;
        }
        probe_image_dimensions(data, len, entry.mime, &entry.width, &entry.height);
        const char *fmt = short_format_for_mime(entry.mime);
        if (entry.width > 0 && entry.height > 0) {
            snprintf(entry.preview, sizeof(entry.preview), "%s %dx%d", fmt, entry.width, entry.height);
            snprintf(entry.label, sizeof(entry.label), "%s • %dx%d • %s", fmt, entry.width, entry.height, size_str);
            snprintf(entry.search_extra, sizeof(entry.search_extra), "%s %dx%d %s image imagem", fmt, entry.width, entry.height, size_str);
        } else {
            snprintf(entry.preview, sizeof(entry.preview), "%s %s", fmt, size_str);
            snprintf(entry.label, sizeof(entry.label), "%s • %s", fmt, size_str);
            snprintf(entry.search_extra, sizeof(entry.search_extra), "%s %s image imagem", fmt, size_str);
        }
    } else {
        /* Textos não criam arquivos soltos em items/; ficam compactados juntos em texts.cache */
        entry.path[0] = '\0';
        entry.text = clean_text;
        entry.text_len = clean_len;
        make_utf8_preview(entry.text, entry.preview, sizeof(entry.preview));
        int lines = 1;
        for (size_t k = 0; k < clean_len; k++) {
            if (entry.text[k] == '\n') lines++;
        }
        snprintf(entry.label, sizeof(entry.label), "%dL • %s", lines, size_str);
        snprintf(entry.search_extra, sizeof(entry.search_extra), "text texto %s", size_str);
    }

    if (h->count >= h->capacity) {
        size_t ncap = h->capacity == 0 ? 16 : h->capacity * 2;
        ClipEntry *ni = realloc(h->items, ncap * sizeof(ClipEntry));
        if (!ni) { free(entry.text); return -1; }
        h->items = ni;
        h->capacity = ncap;
    }

    for (size_t j = h->count; j > 0; j--) {
        h->items[j] = h->items[j - 1];
    }
    h->items[0] = entry;
    h->count++;

    while (h->count > MAX_HISTORY_ITEMS) {
        history_remove_at(h, h->count - 1, 1);
    }

    history_save_atomic(h);
    return 0;
}

/* =========================================================================
 * Wayland ext-data-control-v1 Daemon & Seleção Persistente
 * ========================================================================= */
static void free_pending_offer(PendingOffer *po) {
    if (!po) return;
    for (size_t i = 0; i < po->mime_count; i++) free(po->mimes[i]);
    free(po);
}

static PendingOffer *detach_pending_offer(struct ext_data_control_offer_v1 *offer) {
    PendingOffer **curr = &g_pending_offers;
    while (*curr) {
        if ((*curr)->offer == offer) {
            PendingOffer *found = *curr;
            *curr = found->next;
            return found;
        }
        curr = &(*curr)->next;
    }
    return NULL;
}

static int offer_has_mime(const PendingOffer *po, const char *mime) {
    if (!po) return 0;
    for (size_t i = 0; i < po->mime_count; i++) {
        if (strcasecmp(po->mimes[i], mime) == 0) return 1;
    }
    return 0;
}

static const char *find_best_image_mime(const PendingOffer *po) {
    static const char *const img_prefs[] = {
        "image/png", "image/jpeg", "image/jpg", "image/webp", "image/bmp", "image/gif"
    };
    if (!po) return NULL;
    for (size_t p = 0; p < sizeof(img_prefs) / sizeof(img_prefs[0]); p++) {
        for (size_t i = 0; i < po->mime_count; i++) {
            if (strcasecmp(po->mimes[i], img_prefs[p]) == 0) return po->mimes[i];
        }
    }
    for (size_t i = 0; i < po->mime_count; i++) {
        if (strncasecmp(po->mimes[i], "image/", 6) == 0 && strcasecmp(po->mimes[i], "image/x-inkscape-svg") != 0) {
            return po->mimes[i];
        }
    }
    return NULL;
}

static const char *find_best_text_mime(const PendingOffer *po) {
    static const char *const txt_prefs[] = {
        "text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT"
    };
    if (!po) return NULL;
    for (size_t p = 0; p < sizeof(txt_prefs) / sizeof(txt_prefs[0]); p++) {
        for (size_t i = 0; i < po->mime_count; i++) {
            if (strcasecmp(po->mimes[i], txt_prefs[p]) == 0) return po->mimes[i];
        }
    }
    return NULL;
}

static void write_all_nonblock_timeout(int fd, const uint8_t *buf, size_t len) {
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    size_t off = 0;
    int retries = 0;
    while (off < len && retries < 200) {
        ssize_t w = write(fd, buf + off, len - off);
        if (w > 0) {
            off += (size_t)w;
            retries = 0;
        } else if (w < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) {
            struct pollfd pfd = {.fd = fd, .events = POLLOUT};
            int pr = poll(&pfd, 1, 20);
            if (pr <= 0) retries++;
        } else {
            break;
        }
    }
}

static void source_handle_send(void *data, struct ext_data_control_source_v1 *source, const char *mime_type, int32_t fd) {
    (void)source;
    (void)data;
    if (mime_type && strcmp(mime_type, INTERNAL_MARKER_MIME) == 0) {
        close(fd);
        return;
    }
    if (!g_active_data || g_active_size == 0) {
        close(fd);
        return;
    }
    if (g_active_size <= 65536U) {
        write_all_nonblock_timeout(fd, g_active_data, g_active_size);
        close(fd);
        return;
    }
    pid_t pid = fork();
    if (pid == 0) {
        size_t off = 0;
        int retries = 0;
        while (off < g_active_size && retries < 1000) {
            ssize_t w = write(fd, g_active_data + off, g_active_size - off);
            if (w > 0) {
                off += (size_t)w;
                retries = 0;
            } else if (w < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) {
                struct pollfd pfd = {.fd = fd, .events = POLLOUT};
                int pr = poll(&pfd, 1, 20);
                if (pr <= 0) retries++;
            } else {
                break;
            }
        }
        close(fd);
        _exit(0);
    }
    close(fd);
}

static void source_handle_cancelled(void *data, struct ext_data_control_source_v1 *source) {
    (void)data;
    if (g_active_source == source) {
        g_active_source = NULL;
    }
    ext_data_control_source_v1_destroy(source);
}

static const struct ext_data_control_source_v1_listener g_source_listener = {
    .send = source_handle_send,
    .cancelled = source_handle_cancelled
};

static uint8_t *read_offer_with_wayland_pump(struct ext_data_control_offer_v1 *offer, const char *mime, size_t *out_len) {
    *out_len = 0;
    int fds[2];
    if (pipe2(fds, O_CLOEXEC) != 0) return NULL;

    ext_data_control_offer_v1_receive(offer, mime, fds[1]);
    wl_display_flush(g_display);
    close(fds[1]);

    int flags = fcntl(fds[0], F_GETFL, 0);
    if (flags >= 0) fcntl(fds[0], F_SETFL, flags | O_NONBLOCK);

    size_t cap = 4096;
    size_t len = 0;
    uint8_t *buf = malloc(cap);
    if (!buf) { close(fds[0]); return NULL; }

    int wl_fd = wl_display_get_fd(g_display);
    struct timespec start_ts, now_ts;
    clock_gettime(CLOCK_MONOTONIC, &start_ts);

    while (1) {
        clock_gettime(CLOCK_MONOTONIC, &now_ts);
        long elapsed_ms = (now_ts.tv_sec - start_ts.tv_sec) * 1000L + (now_ts.tv_nsec - start_ts.tv_nsec) / 1000000L;
        if (elapsed_ms > 2500L) break;

        struct pollfd pfds[2] = {
            {.fd = fds[0], .events = POLLIN},
            {.fd = wl_fd,  .events = POLLIN}
        };
        int pr = poll(pfds, 2, 100);
        if (pr < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (pfds[1].revents & POLLIN) {
            if (wl_display_prepare_read(g_display) == 0) {
                wl_display_read_events(g_display);
            }
            wl_display_dispatch_pending(g_display);
            wl_display_flush(g_display);
        }
        if (pfds[0].revents & (POLLIN | POLLHUP | POLLERR)) {
            int done = 0;
            while (1) {
                if (len + 4096 > cap) {
                    size_t ncap = cap * 2;
                    if (ncap > MAX_CAPTURE_BYTES + 1) ncap = MAX_CAPTURE_BYTES + 1;
                    if (len >= MAX_CAPTURE_BYTES) { done = 1; break; }
                    uint8_t *nb = realloc(buf, ncap);
                    if (!nb) { done = 1; break; }
                    buf = nb;
                    cap = ncap;
                }
                ssize_t r = read(fds[0], buf + len, cap - len - 1);
                if (r > 0) {
                    len += (size_t)r;
                } else if (r == 0) {
                    done = 1;
                    break;
                } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
                    break;
                } else if (errno == EINTR) {
                    continue;
                } else {
                    done = 1;
                    break;
                }
            }
            if (done) break;
        }
    }

    close(fds[0]);
    buf[len] = '\0';
    *out_len = len;
    return buf;
}

static void offer_handle_offer(void *data, struct ext_data_control_offer_v1 *offer, const char *mime_type) {
    (void)offer;
    PendingOffer *po = (PendingOffer *)data;
    if (!po || !mime_type || !mime_type[0]) return;
    if (po->mime_count >= MAX_OFFER_MIMES) return;
    for (size_t i = 0; i < po->mime_count; i++) {
        if (strcmp(po->mimes[i], mime_type) == 0) return;
    }
    po->mimes[po->mime_count++] = strdup(mime_type);
}

static const struct ext_data_control_offer_v1_listener g_offer_listener = {
    .offer = offer_handle_offer
};

static void device_handle_data_offer(void *data, struct ext_data_control_device_v1 *dev, struct ext_data_control_offer_v1 *offer) {
    (void)data;
    (void)dev;
    if (!offer) return;
    PendingOffer *po = calloc(1, sizeof(PendingOffer));
    if (!po) {
        ext_data_control_offer_v1_destroy(offer);
        return;
    }
    po->offer = offer;
    po->next = g_pending_offers;
    g_pending_offers = po;
    ext_data_control_offer_v1_add_listener(offer, &g_offer_listener, po);
}

static void device_handle_selection(void *data, struct ext_data_control_device_v1 *dev, struct ext_data_control_offer_v1 *offer) {
    (void)data;
    (void)dev;
    if (!offer) return;
    g_saw_initial_selection = 1;

    PendingOffer *po = detach_pending_offer(offer);
    if (!po) {
        ext_data_control_offer_v1_destroy(offer);
        return;
    }

    if (offer_has_mime(po, INTERNAL_MARKER_MIME)) {
        free_pending_offer(po);
        ext_data_control_offer_v1_destroy(offer);
        return;
    }

    if (offer_has_mime(po, "x-kde-passwordManagerHint")) {
        size_t slen = 0;
        uint8_t *hint = read_offer_with_wayland_pump(offer, "x-kde-passwordManagerHint", &slen);
        int is_secret = (hint && slen >= 6 && strncmp((char *)hint, "secret", 6) == 0);
        free(hint);
        if (is_secret) {
            free_pending_offer(po);
            ext_data_control_offer_v1_destroy(offer);
            return;
        }
    }

    const char *img_mime = find_best_image_mime(po);
    const char *txt_mime = find_best_text_mime(po);
    char cap_id[65] = {0};

    if (img_mime && !txt_mime) {
        size_t dlen = 0;
        uint8_t *bytes = read_offer_with_wayland_pump(offer, img_mime, &dlen);
        if (bytes && dlen > 0) {
            if (history_upsert(&g_history, ITEM_IMAGE, img_mime, bytes, dlen, cap_id) == 0 && cap_id[0]) {
                snprintf(g_last_selection_id, sizeof(g_last_selection_id), "%s", cap_id);
            }
        }
        free(bytes);
    } else if (txt_mime) {
        size_t dlen = 0;
        uint8_t *bytes = read_offer_with_wayland_pump(offer, txt_mime, &dlen);
        if (bytes && dlen > 0 && !is_whitespace_only(bytes, dlen)) {
            if (history_upsert(&g_history, ITEM_TEXT, txt_mime, bytes, dlen, cap_id) == 0 && cap_id[0]) {
                snprintf(g_last_selection_id, sizeof(g_last_selection_id), "%s", cap_id);
            }
        } else if (img_mime) {
            free(bytes);
            dlen = 0;
            bytes = read_offer_with_wayland_pump(offer, img_mime, &dlen);
            if (bytes && dlen > 0) {
                if (history_upsert(&g_history, ITEM_IMAGE, img_mime, bytes, dlen, cap_id) == 0 && cap_id[0]) {
                    snprintf(g_last_selection_id, sizeof(g_last_selection_id), "%s", cap_id);
                }
            }
        }
        free(bytes);
    }

    free_pending_offer(po);
    ext_data_control_offer_v1_destroy(offer);
}

static void device_handle_finished(void *data, struct ext_data_control_device_v1 *dev) {
    (void)data;
    (void)dev;
    g_running = 0;
}

static void device_handle_primary_selection(void *data, struct ext_data_control_device_v1 *dev, struct ext_data_control_offer_v1 *offer) {
    (void)data;
    (void)dev;
    if (!offer) return;
    PendingOffer *po = detach_pending_offer(offer);
    free_pending_offer(po);
    ext_data_control_offer_v1_destroy(offer);
}

static const struct ext_data_control_device_v1_listener g_device_listener = {
    .data_offer = device_handle_data_offer,
    .selection = device_handle_selection,
    .finished = device_handle_finished,
    .primary_selection = device_handle_primary_selection
};

static void registry_handle_global(void *data, struct wl_registry *reg, uint32_t name, const char *iface, uint32_t ver) {
    (void)data;
    if (strcmp(iface, "wl_seat") == 0 && !g_seat) {
        uint32_t v = ver < 1 ? ver : 1;
        g_seat = wl_registry_bind(reg, name, &wl_seat_interface, v);
    } else if (strcmp(iface, ext_data_control_manager_v1_interface.name) == 0 && !g_dc_mgr) {
        uint32_t v = ver < 1 ? ver : 1;
        g_dc_mgr = wl_registry_bind(reg, name, &ext_data_control_manager_v1_interface, v);
    }
}

static void registry_handle_global_remove(void *data, struct wl_registry *reg, uint32_t name) {
    (void)data;
    (void)reg;
    (void)name;
}

static const struct wl_registry_listener g_registry_listener = {
    .global = registry_handle_global,
    .global_remove = registry_handle_global_remove
};

static int load_file_bytes(const char *path, uint8_t **out_buf, size_t *out_len) {
    *out_buf = NULL;
    *out_len = 0;
    FILE *fp = fopen(path, "rb");
    if (!fp) return -1;
    fseek(fp, 0, SEEK_END);
    long sz = ftell(fp);
    if (sz <= 0 || (size_t)sz > MAX_CAPTURE_BYTES) {
        fclose(fp);
        return -1;
    }
    fseek(fp, 0, SEEK_SET);
    uint8_t *buf = malloc((size_t)sz);
    if (!buf) { fclose(fp); return -1; }
    size_t nr = fread(buf, 1, (size_t)sz, fp);
    fclose(fp);
    if (nr != (size_t)sz) { free(buf); return -1; }
    *out_buf = buf;
    *out_len = nr;
    return 0;
}

static int activate_selection_internal(const char *id, int bump_to_top) {
    if (!g_dc_mgr || !g_dc_dev || !id || !id[0]) return -1;

    ssize_t found = -1;
    ClipEntry *target_entry = NULL;
    int is_in_favs = 0;

    for (size_t i = 0; i < g_history.count; i++) {
        if (strcmp(g_history.items[i].id, id) == 0) {
            found = (ssize_t)i;
            target_entry = &g_history.items[i];
            break;
        }
    }
    if (!target_entry) {
        history_load(&g_history);
        for (size_t i = 0; i < g_history.count; i++) {
            if (strcmp(g_history.items[i].id, id) == 0) {
                found = (ssize_t)i;
                target_entry = &g_history.items[i];
                break;
            }
        }
    }
    if (!target_entry) {
        favorites_load(&g_favorites);
        for (size_t i = 0; i < g_favorites.count; i++) {
            if (strcmp(g_favorites.items[i].id, id) == 0) {
                target_entry = &g_favorites.items[i];
                is_in_favs = 1;
                break;
            }
        }
    }
    if (!target_entry) return -1;

    uint8_t *buf = NULL;
    size_t len = 0;
    if (target_entry->type == ITEM_TEXT && target_entry->text) {
        len = target_entry->text_len > 0 ? target_entry->text_len : strlen(target_entry->text);
        if (len == 0) return -1;
        buf = malloc(len);
        if (!buf) return -1;
        memcpy(buf, target_entry->text, len);
    } else {
        if (load_file_bytes(target_entry->path, &buf, &len) != 0) return -1;
    }

    ClipType tp = target_entry->type;
    char mime[96];
    snprintf(mime, sizeof(mime), "%s", target_entry->mime);

    /* Move item selecionado para o topo quando copiado explicitamente */
    if (bump_to_top) {
        if (!is_in_favs && found >= 0) {
            ClipEntry picked = g_history.items[found];
            picked.timestamp = (int64_t)time(NULL);
            for (ssize_t j = found; j > 0; j--) {
                g_history.items[j] = g_history.items[j - 1];
            }
            g_history.items[0] = picked;
            history_save_atomic(&g_history);
        } else if (is_in_favs) {
            char out_id[65];
            history_upsert(&g_history, tp, mime, buf, len, out_id);
        }
    }

    free(g_active_data);
    g_active_data = buf;
    g_active_size = len;
    g_active_type = tp;
    snprintf(g_active_mime, sizeof(g_active_mime), "%s", mime);
    snprintf(g_active_id, sizeof(g_active_id), "%s", id);
    snprintf(g_last_selection_id, sizeof(g_last_selection_id), "%s", id);

    struct ext_data_control_source_v1 *src = ext_data_control_manager_v1_create_data_source(g_dc_mgr);
    if (!src) return -1;

    ext_data_control_source_v1_offer(src, INTERNAL_MARKER_MIME);
    if (tp == ITEM_TEXT) {
        ext_data_control_source_v1_offer(src, "text/plain;charset=utf-8");
        ext_data_control_source_v1_offer(src, "UTF8_STRING");
        ext_data_control_source_v1_offer(src, "text/plain");
        ext_data_control_source_v1_offer(src, "TEXT");
    } else {
        ext_data_control_source_v1_offer(src, g_active_mime[0] ? g_active_mime : "image/png");
    }
    ext_data_control_source_v1_add_listener(src, &g_source_listener, NULL);

    g_active_source = src;
    ext_data_control_device_v1_set_selection(g_dc_dev, src);
    wl_display_flush(g_display);
    return 0;
}

static int activate_selection_by_id(const char *id) {
    return activate_selection_internal(id, 1);
}

static void handle_socket_command(int cfd) {
    char cmd[256];
    ssize_t nr = read(cfd, cmd, sizeof(cmd) - 1);
    if (nr <= 0) {
        close(cfd);
        return;
    }
    cmd[nr] = '\0';
    char *nl = strpbrk(cmd, "\r\n");
    if (nl) *nl = '\0';

    if (strncmp(cmd, "COPY ", 5) == 0) {
        const char *id = cmd + 5;
        if (activate_selection_by_id(id) == 0) {
            (void)!write(cfd, "OK\n", 3);
        } else {
            (void)!write(cfd, "ERR\n", 4);
        }
    } else if (strncmp(cmd, "FAV TOGGLE ", 11) == 0) {
        const char *id = cmd + 11;
        int res = favorites_toggle(id);
        favorites_load(&g_favorites);
        if (res >= 0) {
            (void)!write(cfd, res == 1 ? "ADDED\n" : "REMOVED\n", res == 1 ? 6 : 8);
        } else {
            (void)!write(cfd, "ERR\n", 4);
        }
    } else if (strncmp(cmd, "DELETE ", 7) == 0) {
        const char *id = cmd + 7;
        for (size_t i = 0; i < g_history.count; i++) {
            if (strcmp(g_history.items[i].id, id) == 0) {
                history_remove_at(&g_history, i, 1);
                history_save_atomic(&g_history);
                break;
            }
        }
        for (size_t i = 0; i < g_favorites.count; i++) {
            if (strcmp(g_favorites.items[i].id, id) == 0) {
                history_remove_at(&g_favorites, i, 1);
                favorites_save_atomic(&g_favorites);
                break;
            }
        }
        if (strcmp(g_active_id, id) == 0 || strcmp(g_last_selection_id, id) == 0) {
            g_active_id[0] = '\0';
            g_last_selection_id[0] = '\0';
            free(g_active_data);
            g_active_data = NULL;
            g_active_size = 0;
            if (g_dc_dev) {
                ext_data_control_device_v1_set_selection(g_dc_dev, NULL);
                wl_display_flush(g_display);
            }
        }
        (void)!write(cfd, "OK\n", 3);
    } else if (strncmp(cmd, "CLEAR", 5) == 0) {
        const char *mode = (cmd[5] == ' ') ? (cmd + 6) : "all";
        int clear_sel = (strcmp(mode, "all") == 0);
        if (strcmp(mode, "text") == 0) {
            if (g_active_type == ITEM_TEXT && !is_id_in_favorites(&g_favorites, g_active_id)) clear_sel = 1;
            for (size_t i = g_history.count; i > 0; i--) {
                if (g_history.items[i - 1].type == ITEM_TEXT) {
                    history_remove_at(&g_history, i - 1, 1);
                }
            }
        } else if (strcmp(mode, "image") == 0) {
            if (g_active_type == ITEM_IMAGE && !is_id_in_favorites(&g_favorites, g_active_id)) clear_sel = 1;
            for (size_t i = g_history.count; i > 0; i--) {
                if (g_history.items[i - 1].type == ITEM_IMAGE) {
                    history_remove_at(&g_history, i - 1, 1);
                }
            }
        } else {
            if (!is_id_in_favorites(&g_favorites, g_active_id)) clear_sel = 1;
            while (g_history.count > 0) {
                history_remove_at(&g_history, g_history.count - 1, 1);
            }
        }
        if (clear_sel) {
            g_active_id[0] = '\0';
            g_last_selection_id[0] = '\0';
            free(g_active_data);
            g_active_data = NULL;
            g_active_size = 0;
            if (g_dc_dev) {
                ext_data_control_device_v1_set_selection(g_dc_dev, NULL);
                wl_display_flush(g_display);
            }
        }
        history_save_atomic(&g_history);
        (void)!write(cfd, "OK\n", 3);
    } else if (strcmp(cmd, "RELOAD") == 0) {
        history_load(&g_history);
        favorites_load(&g_favorites);
        (void)!write(cfd, "OK\n", 3);
    } else if (strcmp(cmd, "PING") == 0) {
        (void)!write(cfd, "PONG\n", 5);
    } else {
        (void)!write(cfd, "UNKNOWN\n", 8);
    }
    close(cfd);
}

static int run_daemon_loop(void) {
    ensure_cache_dirs();

    struct sigaction sa_chld;
    memset(&sa_chld, 0, sizeof(sa_chld));
    sa_chld.sa_handler = SIG_IGN;
    sa_chld.sa_flags = SA_NOCLDWAIT;
    sigaction(SIGCHLD, &sa_chld, NULL);
    signal(SIGPIPE, SIG_IGN);
    signal(SIGTERM, on_sigterm);
    signal(SIGINT, on_sigterm);

    int lock_fd = open(g_lock_path, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
    if (lock_fd < 0) return 1;
    if (flock(lock_fd, LOCK_EX | LOCK_NB) != 0) {
        close(lock_fd);
        return 0;
    }

    history_load(&g_history);
    favorites_load(&g_favorites);

    g_display = wl_display_connect(NULL);
    if (!g_display) {
        close(lock_fd);
        return 1;
    }

    g_registry = wl_display_get_registry(g_display);
    wl_registry_add_listener(g_registry, &g_registry_listener, NULL);
    wl_display_roundtrip(g_display);

    if (!g_seat || !g_dc_mgr) {
        wl_display_disconnect(g_display);
        close(lock_fd);
        return 1;
    }

    g_dc_dev = ext_data_control_manager_v1_get_data_device(g_dc_mgr, g_seat);
    ext_data_control_device_v1_add_listener(g_dc_dev, &g_device_listener, NULL);
    wl_display_roundtrip(g_display);

    /* Se o clipboard Wayland estiver vazio após boot/reinício, restaura o último item do cache */
    if (!g_saw_initial_selection && g_history.count > 0) {
        activate_selection_internal(g_history.items[0].id, 0);
    }

    unlink(g_sock_path);
    int srv_fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (srv_fd < 0) {
        wl_display_disconnect(g_display);
        close(lock_fd);
        return 1;
    }
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", g_sock_path);
    if (bind(srv_fd, (struct sockaddr *)&addr, sizeof(addr)) != 0 || listen(srv_fd, 16) != 0) {
        close(srv_fd);
        wl_display_disconnect(g_display);
        close(lock_fd);
        return 1;
    }
    chmod(g_sock_path, 0600);

    int wl_fd = wl_display_get_fd(g_display);
    while (g_running) {
        while (wl_display_prepare_read(g_display) != 0) {
            if (wl_display_dispatch_pending(g_display) < 0) {
                g_running = 0;
                break;
            }
        }
        if (!g_running) break;
        if (wl_display_flush(g_display) < 0 && errno != EAGAIN) {
            wl_display_cancel_read(g_display);
            break;
        }

        struct pollfd pfds[2] = {
            {.fd = wl_fd,  .events = POLLIN},
            {.fd = srv_fd, .events = POLLIN}
        };
        int pr = poll(pfds, 2, -1);
        if (pr < 0) {
            wl_display_cancel_read(g_display);
            if (errno == EINTR) continue;
            break;
        }

        if (pfds[0].revents & (POLLIN | POLLERR | POLLHUP)) {
            if (wl_display_read_events(g_display) < 0 || wl_display_dispatch_pending(g_display) < 0) {
                break;
            }
        } else {
            wl_display_cancel_read(g_display);
        }

        if (pfds[1].revents & POLLIN) {
            int cfd = accept4(srv_fd, NULL, NULL, SOCK_CLOEXEC);
            if (cfd >= 0) handle_socket_command(cfd);
        }
    }

    while (g_pending_offers) {
        PendingOffer *po = g_pending_offers;
        g_pending_offers = po->next;
        free_pending_offer(po);
    }
    free(g_active_data);
    history_free(&g_history);
    history_free(&g_favorites);
    unlink(g_sock_path);
    close(srv_fd);
    if (g_dc_dev) ext_data_control_device_v1_destroy(g_dc_dev);
    if (g_dc_mgr) ext_data_control_manager_v1_destroy(g_dc_mgr);
    if (g_seat) wl_seat_destroy(g_seat);
    if (g_registry) wl_registry_destroy(g_registry);
    wl_display_disconnect(g_display);
    close(lock_fd);
    return 0;
}

/* =========================================================================
 * Comandos CLI do Usuário e Integração com Quickshell
 * ========================================================================= */
static int send_socket_cmd(const char *cmd, char *resp, size_t resp_cap) {
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return -1;

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", g_sock_path);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return -1;
    }

    size_t clen = strlen(cmd);
    size_t off = 0;
    while (off < clen) {
        ssize_t w = write(fd, cmd + off, clen - off);
        if (w <= 0) {
            if (w < 0 && errno == EINTR) continue;
            close(fd);
            return -1;
        }
        off += (size_t)w;
    }

    if (resp && resp_cap > 0) {
        ssize_t r = read(fd, resp, resp_cap - 1);
        resp[r > 0 ? r : 0] = '\0';
    }
    close(fd);
    return 0;
}

static int is_daemon_running(void) {
    char resp[32] = {0};
    if (send_socket_cmd("PING\n", resp, sizeof(resp)) == 0 && strncmp(resp, "PONG", 4) == 0) {
        return 1;
    }
    int fd = open(g_lock_path, O_RDONLY | O_CLOEXEC);
    if (fd >= 0) {
        int busy = (flock(fd, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK);
        if (!busy) flock(fd, LOCK_UN);
        close(fd);
        return busy;
    }
    return 0;
}

static int ensure_daemon_running(void) {
    ensure_cache_dirs();
    if (is_daemon_running()) return 0;

    pid_t pid = fork();
    if (pid < 0) return -1;
    if (pid == 0) {
        setsid();
        pid_t pid2 = fork();
        if (pid2 < 0) _exit(1);
        if (pid2 > 0) _exit(0);

        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            if (devnull > 2) close(devnull);
        }
        execl(qs_bin_cpath("qs-clipboard"), "qs-clipboard", "daemon-loop", NULL);
        _exit(127);
    }

    for (int i = 0; i < 40; i++) {
        char resp[16] = {0};
        if (send_socket_cmd("PING\n", resp, sizeof(resp)) == 0) return 0;
        struct timespec ts = {0, 20000000L};
        nanosleep(&ts, NULL);
    }
    return 0;
}

static int cmd_list(const char *filter) {
    ClipHistory favs = {NULL, 0, 0};
    favorites_load(&favs);

    ClipHistory h = {NULL, 0, 0};
    history_load(&h);

    ClipHistory combined = {NULL, 0, 0};
    for (size_t i = 0; i < h.count; i++) {
        history_append_entry(&combined, h.items[i]);
    }
    h.items = NULL;
    h.count = 0;
    h.capacity = 0;

    for (size_t i = 0; i < favs.count; i++) {
        int in_hist = 0;
        for (size_t j = 0; j < combined.count; j++) {
            if (strcmp(combined.items[j].id, favs.items[i].id) == 0) {
                in_hist = 1;
                break;
            }
        }
        if (!in_hist) {
            ClipEntry ce = favs.items[i];
            if (ce.text) {
                size_t tl = ce.text_len > 0 ? ce.text_len : strlen(ce.text);
                ce.text = malloc(tl + 1);
                if (ce.text) {
                    memcpy(ce.text, favs.items[i].text, tl);
                    ce.text[tl] = '\0';
                    ce.text_len = tl;
                }
            }
            history_append_entry(&combined, ce);
        }
    }

    size_t count_all = combined.count;
    size_t count_favorite = 0;
    size_t count_text = 0;
    size_t count_image = 0;

    for (size_t i = 0; i < combined.count; i++) {
        int is_fav = is_id_in_favorites(&favs, combined.items[i].id);
        if (is_fav) count_favorite++;
        if (combined.items[i].type == ITEM_IMAGE) count_image++;
        else count_text++;
    }

    int want_fav = (filter && strcmp(filter, "favorite") == 0);
    int want_text = (!filter || strcmp(filter, "all") == 0 || strcmp(filter, "text") == 0);
    int want_image = (!filter || strcmp(filter, "all") == 0 || strcmp(filter, "image") == 0);
    int is_all = (!filter || strcmp(filter, "all") == 0);

    printf("{\"counts\":{\"all\":%zu,\"favorite\":%zu,\"text\":%zu,\"image\":%zu},\"items\":[",
           count_all, count_favorite, count_text, count_image);

    int first = 1;
    for (size_t i = 0; i < combined.count; i++) {
        const ClipEntry *e = &combined.items[i];
        int is_fav = is_id_in_favorites(&favs, e->id);

        if (want_fav && !is_fav) continue;
        if (!want_fav && !is_all) {
            if (e->type == ITEM_TEXT && !want_text) continue;
            if (e->type == ITEM_IMAGE && !want_image) continue;
        }

        if (!first) putchar(',');
        first = 0;
        putchar('{');
        fputs("\"id\":", stdout); fprint_json_escaped(stdout, e->id);
        fputs(",\"type\":", stdout); fprint_json_escaped(stdout, e->type == ITEM_IMAGE ? "image" : "text");
        fputs(",\"mime\":", stdout); fprint_json_escaped(stdout, e->mime);
        printf(",\"timestamp\":%lld", (long long)e->timestamp);
        printf(",\"size\":%zu", e->size);
        printf(",\"width\":%d", e->width);
        printf(",\"height\":%d", e->height);
        fputs(",\"favorite\":", stdout); fputs(is_fav ? "true" : "false", stdout);
        fputs(",\"path\":", stdout); fprint_json_escaped(stdout, e->path);
        char disp_preview[768];
        decode_url_percent_utf8_n(e->preview, strlen(e->preview), disp_preview, sizeof(disp_preview));
        fputs(",\"preview\":", stdout); fprint_json_escaped(stdout, disp_preview);
        fputs(",\"label\":", stdout); fprint_json_escaped(stdout, e->label);

        char disp_text[MAX_JSON_TEXT_BYTES + 1];
        size_t tjson = 0;
        size_t raw_tjson = 0;
        if (e->text) {
            size_t tfull = e->text_len > 0 ? e->text_len : strlen(e->text);
            size_t scan_lim = tfull < (MAX_JSON_TEXT_BYTES * 3U) ? tfull : (MAX_JSON_TEXT_BYTES * 3U);
            tjson = decode_url_percent_utf8_n(e->text, scan_lim, disp_text, sizeof(disp_text));
            raw_tjson = utf8_safe_prefix_len(e->text, tfull, MAX_PREVIEW_BYTES);
        } else {
            disp_text[0] = '\0';
        }
        fputs(",\"text\":", stdout); fprint_json_escaped_n(stdout, disp_text, tjson);
        if (e->text && strcmp(disp_preview, e->preview) != 0) {
            fputs(",\"rawPreview\":", stdout); fprint_json_escaped_n(stdout, e->text, raw_tjson);
        }
        fputs(",\"search\":", stdout); fprint_json_escaped(stdout, e->search_extra);
        putchar('}');
    }
    printf("]}\n");

    history_free(&combined);
    history_free(&favs);
    return 0;
}

static int cmd_stats(void) {
    ClipHistory h = {NULL, 0, 0};
    history_load(&h);
    size_t text_cnt = 0, img_cnt = 0, raw_text_bytes = 0;
    for (size_t i = 0; i < h.count; i++) {
        if (h.items[i].type == ITEM_TEXT) {
            text_cnt++;
            raw_text_bytes += h.items[i].size;
        } else {
            img_cnt++;
        }
    }
    struct stat st;
    size_t comp_bytes = (stat(g_texts_cache_path, &st) == 0) ? (size_t)st.st_size : 0;
    printf("{\"textCount\":%zu,\"imageCount\":%zu,\"rawTextBytes\":%zu,\"compressedTextsCacheBytes\":%zu}\n",
           text_cnt, img_cnt, raw_text_bytes, comp_bytes);
    history_free(&h);
    return 0;
}

static int cmd_watch(void) {
    ensure_cache_dirs();
    int ino = inotify_init1(IN_CLOEXEC);
    if (ino < 0) return 1;
    int wd = inotify_add_watch(ino, g_clip_dir, IN_MOVED_TO | IN_CLOSE_WRITE | IN_DELETE);
    if (wd < 0) { close(ino); return 1; }

    signal(SIGPIPE, SIG_DFL);
    uint8_t buf[4096];
    while (1) {
        ssize_t n = read(ino, buf, sizeof(buf));
        if (n < 0) {
            if (errno == EINTR) continue;
            break;
        }
        int hit = 0;
        for (ssize_t off = 0; off < n;) {
            const struct inotify_event *ev = (const struct inotify_event *)(buf + off);
            if (ev->len > 0 && (strcmp(ev->name, "history.json") == 0 || strcmp(ev->name, "favorites.json") == 0)) {
                hit = 1;
            }
            off += (ssize_t)(sizeof(struct inotify_event) + ev->len);
        }
        if (hit) {
            printf("update\n");
            fflush(stdout);
        }
    }
    close(ino);
    return 0;
}

static const char *detect_mime_from_file(const char *path, const uint8_t *buf, size_t len) {
    if (len >= 8 && memcmp(buf, "\x89PNG\r\n\x1a\n", 8) == 0) return "image/png";
    if (len >= 3 && buf[0] == 0xFF && buf[1] == 0xD8 && buf[2] == 0xFF) return "image/jpeg";
    if (len >= 12 && memcmp(buf, "RIFF", 4) == 0 && memcmp(buf + 8, "WEBP", 4) == 0) return "image/webp";
    if (len >= 2 && buf[0] == 'B' && buf[1] == 'M') return "image/bmp";
    if (len >= 6 && (memcmp(buf, "GIF87a", 6) == 0 || memcmp(buf, "GIF89a", 6) == 0)) return "image/gif";
    if (path) {
        const char *dot = strrchr(path, '.');
        if (dot) {
            if (strcasecmp(dot, ".png") == 0) return "image/png";
            if (strcasecmp(dot, ".jpg") == 0 || strcasecmp(dot, ".jpeg") == 0) return "image/jpeg";
            if (strcasecmp(dot, ".webp") == 0) return "image/webp";
        }
    }
    return "image/png";
}

int main(int argc, char **argv) {
    init_paths();
    if (argc < 2) {
        return cmd_list("all");
    }

    const char *sub = argv[1];
    if (strcmp(sub, "daemon-loop") == 0) {
        return run_daemon_loop();
    } else if (strcmp(sub, "daemon") == 0) {
        return ensure_daemon_running();
    } else if (strcmp(sub, "list") == 0) {
        ensure_daemon_running();
        return cmd_list(argc >= 3 ? argv[2] : "all");
    } else if (strcmp(sub, "fav") == 0) {
        if (argc >= 4 && strcmp(argv[2], "toggle") == 0) {
            char cmd[128], resp[32] = {0};
            snprintf(cmd, sizeof(cmd), "FAV TOGGLE %.64s\n", argv[3]);
            if (send_socket_cmd(cmd, resp, sizeof(resp)) == 0 && (strncmp(resp, "ADDED", 5) == 0 || strncmp(resp, "REMOVED", 7) == 0)) {
                printf("%s", resp);
                return 0;
            }
            int r = favorites_toggle(argv[3]);
            if (r >= 0) {
                printf("%s\n", r == 1 ? "ADDED" : "REMOVED");
                return 0;
            }
            return 1;
        } else if (argc >= 3 && strcmp(argv[2], "list") == 0) {
            return cmd_list("favorite");
        } else if (argc >= 3) {
            // "fav <id>" direto como atalho para toggle
            char cmd[128], resp[32] = {0};
            snprintf(cmd, sizeof(cmd), "FAV TOGGLE %.64s\n", argv[2]);
            if (send_socket_cmd(cmd, resp, sizeof(resp)) == 0 && (strncmp(resp, "ADDED", 5) == 0 || strncmp(resp, "REMOVED", 7) == 0)) {
                printf("%s", resp);
                return 0;
            }
            int r = favorites_toggle(argv[2]);
            if (r >= 0) {
                printf("%s\n", r == 1 ? "ADDED" : "REMOVED");
                return 0;
            }
            return 1;
        }
        return 1;
    } else if (strcmp(sub, "stats") == 0) {
        return cmd_stats();
    } else if (strcmp(sub, "watch") == 0) {
        return cmd_watch();
    } else if (strcmp(sub, "copy") == 0) {
        if (argc < 3) return 1;
        ensure_daemon_running();
        char cmd[128], resp[32] = {0};
        snprintf(cmd, sizeof(cmd), "COPY %.64s\n", argv[2]);
        if (send_socket_cmd(cmd, resp, sizeof(resp)) == 0 && strncmp(resp, "OK", 2) == 0) {
            return 0;
        }
        return 1;
    } else if (strcmp(sub, "delete") == 0) {
        if (argc < 3) return 1;
        char cmd[128], resp[32] = {0};
        snprintf(cmd, sizeof(cmd), "DELETE %.64s\n", argv[2]);
        if (send_socket_cmd(cmd, resp, sizeof(resp)) == 0) return 0;

        ClipHistory h = {NULL, 0, 0};
        history_load(&h);
        for (size_t i = 0; i < h.count; i++) {
            if (strcmp(h.items[i].id, argv[2]) == 0) {
                history_remove_at(&h, i, 1);
                history_save_atomic(&h);
                break;
            }
        }
        history_free(&h);

        ClipHistory favs = {NULL, 0, 0};
        favorites_load(&favs);
        for (size_t i = 0; i < favs.count; i++) {
            if (strcmp(favs.items[i].id, argv[2]) == 0) {
                history_remove_at(&favs, i, 1);
                favorites_save_atomic(&favs);
                break;
            }
        }
        history_free(&favs);
        return 0;
    } else if (strcmp(sub, "clear") == 0) {
        const char *mode = argc >= 3 ? argv[2] : "all";
        char cmd[64], resp[32] = {0};
        snprintf(cmd, sizeof(cmd), "CLEAR %.16s\n", mode);
        if (send_socket_cmd(cmd, resp, sizeof(resp)) == 0) return 0;

        ClipHistory h = {NULL, 0, 0};
        history_load(&h);
        if (strcmp(mode, "text") == 0) {
            for (size_t i = h.count; i > 0; i--) {
                if (h.items[i - 1].type == ITEM_TEXT) history_remove_at(&h, i - 1, 1);
            }
        } else if (strcmp(mode, "image") == 0) {
            for (size_t i = h.count; i > 0; i--) {
                if (h.items[i - 1].type == ITEM_IMAGE) history_remove_at(&h, i - 1, 1);
            }
        } else {
            while (h.count > 0) history_remove_at(&h, h.count - 1, 1);
        }
        history_save_atomic(&h);
        history_free(&h);
        return 0;
    } else if (strcmp(sub, "add-text") == 0) {
        if (argc < 3) return 1;
        ClipHistory h = {NULL, 0, 0};
        history_load(&h);
        char new_id[65] = {0};
        int r = history_upsert(&h, ITEM_TEXT, "text/plain;charset=utf-8", (const uint8_t *)argv[2], strlen(argv[2]), new_id);
        history_free(&h);
        if (r == 0) {
            char resp[16] = {0};
            send_socket_cmd("RELOAD\n", resp, sizeof(resp));
            printf("%s\n", new_id);
            return 0;
        }
        return 1;
    } else if (strcmp(sub, "add-image") == 0) {
        if (argc < 3) return 1;
        uint8_t *buf = NULL;
        size_t len = 0;
        if (load_file_bytes(argv[2], &buf, &len) != 0) return 1;
        const char *mime = detect_mime_from_file(argv[2], buf, len);
        ClipHistory h = {NULL, 0, 0};
        history_load(&h);
        char new_id[65] = {0};
        int r = history_upsert(&h, ITEM_IMAGE, mime, buf, len, new_id);
        free(buf);
        history_free(&h);
        if (r == 0) {
            char resp[16] = {0};
            send_socket_cmd("RELOAD\n", resp, sizeof(resp));
            printf("%s\n", new_id);
            return 0;
        }
        return 1;
    }

    return 1;
}
