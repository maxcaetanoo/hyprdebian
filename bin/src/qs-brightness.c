#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/i2c-dev.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>

#include "hyprland-ctm-control-v1-client-protocol.h"
#include "qs-paths.h"

#define CACHE_DIR (qs_cache_dir())
#define BRIGHTNESS_CACHE_FILE (qs_cpath("brightness"))
#define LOCK_FILE (qs_cpath("brightness_daemon.lock"))
#define MAX_OUTPUTS 32
#define MAX_I2C_BUS_SCAN 32
#define DDC_MIN_INTERVAL_MS 45

typedef struct {
    uint32_t global_name;
    struct wl_output *wl_out;
    char connector[64];
    bool name_known;
    bool is_external;
    bool has_ddc;
} output_entry_t;

typedef struct {
    bool valid;
    int bus_num;
    char dev_path[64];
    char drm_name[64];
    uint8_t edid_hdr[16];
    bool has_edid_hdr;
    int cur_val;
    int max_val;
    int last_val;
} ddc_monitor_t;

typedef struct {
    char drm_name[64];
    uint8_t edid_hdr[16];
    bool has_edid_hdr;
    int direct_bus;
    bool matched;
} drm_ext_conn_t;

typedef struct {
    struct wl_display *display;
    struct wl_registry *registry;
    struct hyprland_ctm_control_manager_v1 *ctm_mgr;
    bool ctm_blocked;
    int brightness_pct;
    output_entry_t outputs[MAX_OUTPUTS];
    int output_count;
    ddc_monitor_t ddc_mons[MAX_OUTPUTS];
    int ddc_count;
    bool ddc_dirty;
    int64_t last_ddc_write_ms;
} daemon_state_t;

static volatile sig_atomic_t g_running = 1;

static void handle_signal(int sig) {
    (void)sig;
    g_running = 0;
}

static int64_t now_ms(void) {
    struct timespec ts;
    memset(&ts, 0, sizeof(ts));
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
    return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000LL);
}

static void ensure_cache_dir(void) {
    qs_ensure_cache_dir();
}

static int clamp_pct(int pct) {
    if (pct < 0) return 0;
    if (pct > 100) return 100;
    return pct;
}

static int read_int_file(const char *path) {
    if (!path) return -1;
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    int val = -1;
    if (fscanf(f, "%d", &val) != 1) val = -1;
    fclose(f);
    return val;
}

static int read_small_text(const char *path, char *buf, size_t sz) {
    if (!path || !buf || sz == 0) return -1;
    buf[0] = '\0';
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    size_t n = fread(buf, 1, sz - 1, f);
    fclose(f);
    buf[n] = '\0';
    while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r' || buf[n - 1] == ' ' || buf[n - 1] == '\t')) {
        buf[--n] = '\0';
    }
    return 0;
}

static void save_brightness_cache(int pct) {
    ensure_cache_dir();
    const char *cache_file = BRIGHTNESS_CACHE_FILE;
    char tmp_path[832];
    snprintf(tmp_path, sizeof(tmp_path), "%s.tmp.%d", cache_file, (int)getpid());
    FILE *f = fopen(tmp_path, "w");
    if (!f) return;
    fprintf(f, "%d\n", clamp_pct(pct));
    fclose(f);
    rename(tmp_path, cache_file);
}

// Curva perceptualmente calibrada para CTM em monitores externos sem DDC/CI (~+1/3 sobre eDP-1):
// 100% -> 1.000 (identidade exata, sem perda de cor)
// 20%  -> 0.598 (~+1/3 mais claro que a curva linear anterior, equiparando ao eDP-1)
// 0%   -> 0.220 (uso noturno mantendo boa legibilidade)
static double pct_to_ctm_factor(int pct) {
    int p = clamp_pct(pct);
    if (p >= 100) return 1.0;
    if (p <= 0) return 0.22;
    double norm = (double)p / 100.0;
    return 0.22 + 0.78 * pow(norm, 0.45);
}

static bool is_external_connector(const char *name) {
    if (!name || name[0] == '\0') return false;
    if (strncmp(name, "eDP", 3) == 0) return false;
    if (strncmp(name, "LVDS", 4) == 0) return false;
    if (strncmp(name, "DSI", 3) == 0) return false;
    if (strncmp(name, "HEADLESS", 8) == 0) return false;
    if (strncmp(name, "Writeback", 9) == 0) return false;
    return true;
}

static bool str_contains_ci(const char *hay, const char *needle) {
    if (!hay || !needle || needle[0] == '\0') return false;
    size_t nlen = strlen(needle);
    for (size_t i = 0; hay[i] != '\0'; i++) {
        size_t j = 0;
        while (j < nlen && hay[i + j] != '\0'
               && tolower((unsigned char)hay[i + j]) == tolower((unsigned char)needle[j])) {
            j++;
        }
        if (j == nlen) return true;
    }
    return false;
}

static bool is_display_i2c_name(const char *name) {
    if (!name || name[0] == '\0') return false;
    return str_contains_ci(name, "nvidia i2c")
        || str_contains_ci(name, "i915 gmbus")
        || str_contains_ci(name, "aux ")
        || str_contains_ci(name, "amdgpu")
        || str_contains_ci(name, "radeon")
        || str_contains_ci(name, "nouveau")
        || str_contains_ci(name, "dpddc");
}

static bool is_valid_edid_hdr(const uint8_t buf[16]) {
    static const uint8_t magic[8] = {0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00};
    return memcmp(buf, magic, sizeof(magic)) == 0;
}

static bool read_edid_file_16(const char *path, uint8_t out_hdr[16]) {
    if (!path || !out_hdr) return false;
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;
    ssize_t n = read(fd, out_hdr, 16);
    close(fd);
    return (n == 16 && is_valid_edid_hdr(out_hdr));
}

static int parse_bus_num_from_name(const char *name) {
    if (!name || strncmp(name, "i2c-", 4) != 0) return -1;
    char *end = NULL;
    errno = 0;
    long v = strtol(name + 4, &end, 10);
    if (end == name + 4 || errno == ERANGE || *end != '\0' || v < 0 || v > 255) {
        return -1;
    }
    return (int)v;
}

static int drm_read_direct_ddc_bus(const char *conn_dir) {
    char ddc_link[384] = {0};
    char resolved[PATH_MAX] = {0};
    snprintf(ddc_link, sizeof(ddc_link), "%.250s/ddc", conn_dir);
    ssize_t len = readlink(ddc_link, resolved, sizeof(resolved) - 1);
    if (len <= 0) return -1;
    resolved[len] = '\0';
    const char *base = strrchr(resolved, '/');
    base = base ? (base + 1) : resolved;
    return parse_bus_num_from_name(base);
}

static bool ddc_read_i2c_edid16(int fd, uint8_t out_hdr[16]) {
    if (fd < 0 || !out_hdr) return false;
    if (ioctl(fd, I2C_SLAVE, 0x50) < 0) return false;
    uint8_t offset = 0x00;
    if (write(fd, &offset, 1) != 1) return false;
    ssize_t n = read(fd, out_hdr, 16);
    return (n == 16 && is_valid_edid_hdr(out_hdr));
}

static bool ddc_get_vcp10(int fd, int *out_cur, int *out_max) {
    if (fd < 0 || !out_cur || !out_max) return false;
    if (ioctl(fd, I2C_SLAVE, 0x37) < 0) return false;

    uint8_t req[5] = {
        0x51, 0x82, 0x01, 0x10,
        (uint8_t)(0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x10)
    };

    for (int attempt = 0; attempt < 2; attempt++) {
        if (write(fd, req, sizeof(req)) != (ssize_t)sizeof(req)) {
            usleep(20000);
            continue;
        }
        usleep(45000);
        uint8_t resp[16];
        memset(resp, 0, sizeof(resp));
        ssize_t n = read(fd, resp, 12);
        if (n < 11) continue;
        if (resp[0] != 0x6E) continue;
        if ((resp[1] & 0x7F) < 8) continue;
        if (resp[2] != 0x02 || resp[3] != 0x00 || resp[4] != 0x10) continue;

        uint8_t chk = 0x50;
        for (int i = 0; i < 10; i++) {
            chk ^= resp[i];
        }
        if (chk != resp[10]) continue;

        int max_val = ((int)resp[6] << 8) | (int)resp[7];
        int cur_val = ((int)resp[8] << 8) | (int)resp[9];
        if (max_val <= 0) continue;

        *out_max = max_val;
        *out_cur = cur_val;
        return true;
    }

    return false;
}

static bool ddc_set_vcp10(int fd, int val) {
    if (fd < 0) return false;
    if (val < 0) val = 0;
    if (val > 65535) val = 65535;
    if (ioctl(fd, I2C_SLAVE, 0x37) < 0) return false;

    uint8_t hi = (uint8_t)((val >> 8) & 0xFF);
    uint8_t lo = (uint8_t)(val & 0xFF);
    uint8_t req[7] = {
        0x51, 0x84, 0x03, 0x10, hi, lo,
        (uint8_t)(0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ hi ^ lo)
    };
    return write(fd, req, sizeof(req)) == (ssize_t)sizeof(req);
}

static bool probe_bus_for_ddc(int bus_num, const char *drm_name, const uint8_t *expected_edid,
                              ddc_monitor_t *out_mon, bool require_edid_hdr) {
    if (bus_num < 0 || !out_mon) return false;
    char dev_path[64] = {0};
    snprintf(dev_path, sizeof(dev_path), "/dev/i2c-%d", bus_num);
    int fd = open(dev_path, O_RDWR | O_CLOEXEC);
    if (fd < 0) return false;

    uint8_t i2c_edid[16];
    memset(i2c_edid, 0, sizeof(i2c_edid));
    bool has_i2c_edid = ddc_read_i2c_edid16(fd, i2c_edid);
    if (require_edid_hdr && !has_i2c_edid) {
        close(fd);
        return false;
    }
    if (expected_edid && has_i2c_edid && memcmp(expected_edid, i2c_edid, 16) != 0) {
        close(fd);
        return false;
    }

    int cur_val = 0, max_val = 0;
    if (!ddc_get_vcp10(fd, &cur_val, &max_val)) {
        close(fd);
        return false;
    }
    close(fd);

    memset(out_mon, 0, sizeof(*out_mon));
    out_mon->valid = true;
    out_mon->bus_num = bus_num;
    snprintf(out_mon->dev_path, sizeof(out_mon->dev_path), "%.63s", dev_path);
    if (drm_name) {
        snprintf(out_mon->drm_name, sizeof(out_mon->drm_name), "%.63s", drm_name);
    }
    if (has_i2c_edid) {
        memcpy(out_mon->edid_hdr, i2c_edid, 16);
        out_mon->has_edid_hdr = true;
    } else if (expected_edid) {
        memcpy(out_mon->edid_hdr, expected_edid, 16);
        out_mon->has_edid_hdr = true;
    }
    out_mon->cur_val = cur_val;
    out_mon->max_val = max_val;
    out_mon->last_val = cur_val;
    return true;
}

static void sync_output_ddc_flags(daemon_state_t *st) {
    if (!st) return;
    for (int i = 0; i < st->output_count; i++) {
        output_entry_t *out = &st->outputs[i];
        out->has_ddc = false;
        if (!out->name_known || !out->is_external) continue;
        for (int d = 0; d < st->ddc_count; d++) {
            if (!st->ddc_mons[d].valid) continue;
            if (st->ddc_mons[d].drm_name[0] != '\0'
                && strcmp(st->ddc_mons[d].drm_name, out->connector) == 0) {
                out->has_ddc = true;
                break;
            }
        }
    }
}

static void refresh_ddc_monitors(daemon_state_t *st) {
    if (!st) return;

    drm_ext_conn_t ext_conns[MAX_OUTPUTS];
    int ext_count = 0;
    uint8_t internal_edids[MAX_OUTPUTS][16];
    int internal_edid_count = 0;
    int skip_buses[MAX_OUTPUTS];
    int skip_bus_count = 0;

    memset(ext_conns, 0, sizeof(ext_conns));
    memset(internal_edids, 0, sizeof(internal_edids));
    for (int i = 0; i < MAX_OUTPUTS; i++) skip_buses[i] = -1;

    DIR *drm_dir = opendir("/sys/class/drm");
    if (drm_dir) {
        struct dirent *ent = NULL;
        while ((ent = readdir(drm_dir)) != NULL) {
            if (strncmp(ent->d_name, "card", 4) != 0) continue;
            const char *dash = strchr(ent->d_name, '-');
            if (!dash || dash[1] == '\0') continue;
            const char *conn_short = dash + 1;

            char conn_path[320] = {0};
            char status_path[384] = {0};
            char status_val[32] = {0};
            snprintf(conn_path, sizeof(conn_path), "/sys/class/drm/%.200s", ent->d_name);
            snprintf(status_path, sizeof(status_path), "%.250s/status", conn_path);
            if (read_small_text(status_path, status_val, sizeof(status_val)) != 0) continue;
            if (strcmp(status_val, "connected") != 0) continue;

            char edid_path[384] = {0};
            snprintf(edid_path, sizeof(edid_path), "%.250s/edid", conn_path);

            if (!is_external_connector(conn_short)) {
                int bus = drm_read_direct_ddc_bus(conn_path);
                if (bus >= 0 && skip_bus_count < MAX_OUTPUTS) {
                    skip_buses[skip_bus_count++] = bus;
                }
                if (internal_edid_count < MAX_OUTPUTS
                    && read_edid_file_16(edid_path, internal_edids[internal_edid_count])) {
                    internal_edid_count++;
                }
                continue;
            }

            if (ext_count >= MAX_OUTPUTS) continue;
            drm_ext_conn_t *slot = &ext_conns[ext_count++];
            memset(slot, 0, sizeof(*slot));
            snprintf(slot->drm_name, sizeof(slot->drm_name), "%.63s", conn_short);
            slot->direct_bus = drm_read_direct_ddc_bus(conn_path);
            slot->has_edid_hdr = read_edid_file_16(edid_path, slot->edid_hdr);
        }
        closedir(drm_dir);
    }

    st->ddc_count = 0;
    if (ext_count == 0) {
        sync_output_ddc_flags(st);
        return;
    }

    bool bus_used[MAX_I2C_BUS_SCAN];
    memset(bus_used, 0, sizeof(bus_used));
    for (int i = 0; i < skip_bus_count; i++) {
        if (skip_buses[i] >= 0 && skip_buses[i] < MAX_I2C_BUS_SCAN) {
            bus_used[skip_buses[i]] = true;
        }
    }

    // 1. Conector DRM com symlink direto .../ddc -> i2c-N (Intel/AMD KMS)
    for (int i = 0; i < ext_count && st->ddc_count < MAX_OUTPUTS; i++) {
        int b = ext_conns[i].direct_bus;
        if (b < 0 || (b < MAX_I2C_BUS_SCAN && bus_used[b])) continue;
        ddc_monitor_t mon;
        if (probe_bus_for_ddc(b, ext_conns[i].drm_name,
                              ext_conns[i].has_edid_hdr ? ext_conns[i].edid_hdr : NULL,
                              &mon, false)) {
            st->ddc_mons[st->ddc_count++] = mon;
            ext_conns[i].matched = true;
            if (b < MAX_I2C_BUS_SCAN) bus_used[b] = true;
        }
    }

    // 2. Drivers proprietários/NVIDIA sem .../ddc direto: casa por EDID nos barramentos de vídeo
    bool any_unmatched = false;
    for (int i = 0; i < ext_count; i++) {
        if (!ext_conns[i].matched) {
            any_unmatched = true;
            break;
        }
    }

    if (any_unmatched && st->ddc_count < MAX_OUTPUTS) {
        for (int bus = 0; bus < MAX_I2C_BUS_SCAN && st->ddc_count < MAX_OUTPUTS; bus++) {
            if (bus_used[bus]) continue;

            char name_path[128] = {0};
            char bus_name[128] = {0};
            snprintf(name_path, sizeof(name_path), "/sys/bus/i2c/devices/i2c-%d/name", bus);
            if (read_small_text(name_path, bus_name, sizeof(bus_name)) != 0) continue;
            if (!is_display_i2c_name(bus_name)) continue;

            char dev_path[64] = {0};
            snprintf(dev_path, sizeof(dev_path), "/dev/i2c-%d", bus);
            int fd = open(dev_path, O_RDWR | O_CLOEXEC);
            if (fd < 0) continue;

            uint8_t edid[16];
            memset(edid, 0, sizeof(edid));
            bool has_edid = ddc_read_i2c_edid16(fd, edid);
            close(fd);
            if (!has_edid) continue;

            bool is_internal_edid = false;
            for (int k = 0; k < internal_edid_count; k++) {
                if (memcmp(edid, internal_edids[k], 16) == 0) {
                    is_internal_edid = true;
                    break;
                }
            }
            if (is_internal_edid) continue;

            int match_idx = -1;
            for (int i = 0; i < ext_count; i++) {
                if (ext_conns[i].matched) continue;
                if (ext_conns[i].has_edid_hdr && memcmp(edid, ext_conns[i].edid_hdr, 16) == 0) {
                    match_idx = i;
                    break;
                }
            }
            if (match_idx < 0) continue;

            ddc_monitor_t mon;
            if (probe_bus_for_ddc(bus, ext_conns[match_idx].drm_name, edid, &mon, true)) {
                st->ddc_mons[st->ddc_count++] = mon;
                ext_conns[match_idx].matched = true;
                bus_used[bus] = true;
            }
        }
    }

    sync_output_ddc_flags(st);
}

static int load_initial_brightness(const daemon_state_t *st) {
    int cached = read_int_file(BRIGHTNESS_CACHE_FILE);
    if (cached >= 0 && cached <= 100) {
        return cached;
    }

    char bl_name[128] = {0};
    if (qs_find_backlight(bl_name, sizeof(bl_name)) == 0) {
        char actual_path[256] = {0};
        char max_path[256] = {0};
        snprintf(actual_path, sizeof(actual_path), "/sys/class/backlight/%s/actual_brightness", bl_name);
        snprintf(max_path, sizeof(max_path), "/sys/class/backlight/%s/max_brightness", bl_name);
        int actual = read_int_file(actual_path);
        int max = read_int_file(max_path);
        if (max > 0 && actual >= 0) {
            int pct = (actual * 100 + max / 2) / max;
            return clamp_pct(pct);
        }
    }

    if (st && st->ddc_count > 0 && st->ddc_mons[0].max_val > 0) {
        int pct = (st->ddc_mons[0].cur_val * 100 + st->ddc_mons[0].max_val / 2) / st->ddc_mons[0].max_val;
        return clamp_pct(pct);
    }

    return 100;
}

static void get_socket_path(char *buf, size_t sz) {
    const char *runtime = getenv("XDG_RUNTIME_DIR");
    if (runtime && runtime[0] != '\0') {
        snprintf(buf, sz, "%.80s/qs-brightness.sock", runtime);
    } else {
        snprintf(buf, sz, "/run/user/%d/qs-brightness.sock", (int)getuid());
    }
}

static void ensure_wayland_display(void) {
    const char *wd = getenv("WAYLAND_DISPLAY");
    if (wd && wd[0] != '\0') return;

    const char *runtime = getenv("XDG_RUNTIME_DIR");
    char dir_path[256];
    if (runtime && runtime[0] != '\0') {
        snprintf(dir_path, sizeof(dir_path), "%.220s", runtime);
    } else {
        snprintf(dir_path, sizeof(dir_path), "/run/user/%d", (int)getuid());
    }

    for (int i = 0; i < 8; i++) {
        char candidate[32];
        char full[300];
        snprintf(candidate, sizeof(candidate), "wayland-%d", i);
        snprintf(full, sizeof(full), "%.220s/%s", dir_path, candidate);
        if (access(full, R_OK | W_OK) == 0) {
            setenv("WAYLAND_DISPLAY", candidate, 1);
            return;
        }
    }
}

static void apply_ctm_all(daemon_state_t *st) {
    if (!st || !st->ctm_mgr || st->ctm_blocked || !st->display) return;

    double factor = pct_to_ctm_factor(st->brightness_pct);
    wl_fixed_t diag = wl_fixed_from_double(factor);
    wl_fixed_t zero = wl_fixed_from_int(0);

    // Pelo protocolo hyprland-ctm-control-v1, outputs internos (eDP-1) e externos com
    // DDC/CI nativo permanecem em matriz identidade (1.0), aplicando CTM apenas em fallback.
    for (int i = 0; i < st->output_count; i++) {
        output_entry_t *out = &st->outputs[i];
        if (!out->wl_out || !out->name_known || !out->is_external || out->has_ddc) continue;
        if (st->brightness_pct >= 100) continue;

        hyprland_ctm_control_manager_v1_set_ctm_for_output(
            st->ctm_mgr, out->wl_out,
            diag, zero, zero,
            zero, diag, zero,
            zero, zero, diag
        );
    }

    hyprland_ctm_control_manager_v1_commit(st->ctm_mgr);
    wl_display_flush(st->display);
}

static void apply_ddc_all(daemon_state_t *st) {
    if (!st) return;
    st->ddc_dirty = false;
    if (st->ddc_count <= 0) return;

    int pct = clamp_pct(st->brightness_pct);
    for (int i = 0; i < st->ddc_count; i++) {
        ddc_monitor_t *mon = &st->ddc_mons[i];
        if (!mon->valid || mon->max_val <= 0) continue;

        int target = (pct * mon->max_val + 50) / 100;
        if (target < 0) target = 0;
        if (target > mon->max_val) target = mon->max_val;
        if (target == mon->last_val) continue;

        int fd = open(mon->dev_path, O_RDWR | O_CLOEXEC);
        if (fd < 0) continue;
        if (ddc_set_vcp10(fd, target)) {
            mon->last_val = target;
            mon->cur_val = target;
        }
        close(fd);
    }
    st->last_ddc_write_ms = now_ms();
}

/* ---- wl_output listener ---- */

static void output_handle_geometry(void *data, struct wl_output *wl_output,
                                   int32_t x, int32_t y, int32_t physical_width,
                                   int32_t physical_height, int32_t subpixel,
                                   const char *make, const char *model, int32_t transform) {
    (void)data; (void)wl_output; (void)x; (void)y;
    (void)physical_width; (void)physical_height; (void)subpixel;
    (void)make; (void)model; (void)transform;
}

static void output_handle_mode(void *data, struct wl_output *wl_output,
                               uint32_t flags, int32_t width, int32_t height, int32_t refresh) {
    (void)data; (void)wl_output; (void)flags; (void)width; (void)height; (void)refresh;
}

static void output_handle_scale(void *data, struct wl_output *wl_output, int32_t factor) {
    (void)data; (void)wl_output; (void)factor;
}

static void output_handle_description(void *data, struct wl_output *wl_output, const char *desc) {
    (void)data; (void)wl_output; (void)desc;
}

static void output_handle_name(void *data, struct wl_output *wl_output, const char *name) {
    daemon_state_t *st = (daemon_state_t *)data;
    if (!st || !name) return;

    for (int i = 0; i < st->output_count; i++) {
        if (st->outputs[i].wl_out == wl_output) {
            snprintf(st->outputs[i].connector, sizeof(st->outputs[i].connector), "%.63s", name);
            st->outputs[i].name_known = true;
            st->outputs[i].is_external = is_external_connector(name);
            break;
        }
    }
}

static void output_handle_done(void *data, struct wl_output *wl_output) {
    daemon_state_t *st = (daemon_state_t *)data;
    (void)wl_output;
    if (!st) return;
    refresh_ddc_monitors(st);
    apply_ctm_all(st);
    if (st->ddc_count > 0) {
        st->ddc_dirty = true;
    }
}

static const struct wl_output_listener g_output_listener = {
    .geometry = output_handle_geometry,
    .mode = output_handle_mode,
    .done = output_handle_done,
    .scale = output_handle_scale,
    .name = output_handle_name,
    .description = output_handle_description,
};

/* ---- hyprland_ctm_control_manager_v1 listener ---- */

static void ctm_handle_blocked(void *data, struct hyprland_ctm_control_manager_v1 *mgr) {
    daemon_state_t *st = (daemon_state_t *)data;
    (void)mgr;
    if (st) {
        st->ctm_blocked = true;
    }
}

static const struct hyprland_ctm_control_manager_v1_listener g_ctm_listener = {
    .blocked = ctm_handle_blocked,
};

/* ---- wl_registry listener ---- */

static void registry_handle_global(void *data, struct wl_registry *registry,
                                   uint32_t name, const char *interface, uint32_t version) {
    daemon_state_t *st = (daemon_state_t *)data;
    if (!st || !interface) return;

    if (strcmp(interface, hyprland_ctm_control_manager_v1_interface.name) == 0) {
        if (!st->ctm_mgr) {
            uint32_t bind_ver = (version >= 2) ? 2 : 1;
            st->ctm_mgr = wl_registry_bind(registry, name,
                                           &hyprland_ctm_control_manager_v1_interface, bind_ver);
            if (st->ctm_mgr && bind_ver >= 2) {
                hyprland_ctm_control_manager_v1_add_listener(st->ctm_mgr, &g_ctm_listener, st);
            }
        }
        return;
    }

    if (strcmp(interface, wl_output_interface.name) == 0) {
        if (st->output_count >= MAX_OUTPUTS) return;
        uint32_t bind_ver = (version >= 4) ? 4 : version;
        struct wl_output *out = wl_registry_bind(registry, name, &wl_output_interface, bind_ver);
        if (!out) return;

        output_entry_t *slot = &st->outputs[st->output_count++];
        memset(slot, 0, sizeof(*slot));
        slot->global_name = name;
        slot->wl_out = out;
        wl_output_add_listener(out, &g_output_listener, st);
    }
}

static void registry_handle_global_remove(void *data, struct wl_registry *registry, uint32_t name) {
    daemon_state_t *st = (daemon_state_t *)data;
    (void)registry;
    if (!st) return;

    for (int i = 0; i < st->output_count; i++) {
        if (st->outputs[i].global_name == name) {
            if (st->outputs[i].wl_out) {
                wl_output_destroy(st->outputs[i].wl_out);
            }
            for (int j = i; j < st->output_count - 1; j++) {
                st->outputs[j] = st->outputs[j + 1];
            }
            st->output_count--;
            refresh_ddc_monitors(st);
            apply_ctm_all(st);
            break;
        }
    }
}

static const struct wl_registry_listener g_registry_listener = {
    .global = registry_handle_global,
    .global_remove = registry_handle_global_remove,
};

/* ---- UNIX socket IPC ---- */

static int create_server_socket(const char *sock_path) {
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd < 0) return -1;

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%.107s", sock_path);

    unlink(sock_path);
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(fd);
        return -1;
    }

    chmod(sock_path, 0600);
    if (listen(fd, 16) < 0) {
        unlink(sock_path);
        close(fd);
        return -1;
    }

    return fd;
}

static void handle_ipc_client(daemon_state_t *st, int client_fd) {
    struct pollfd pfd = { .fd = client_fd, .events = POLLIN };
    if (poll(&pfd, 1, 200) <= 0) {
        return;
    }

    char req[128];
    ssize_t n = read(client_fd, req, sizeof(req) - 1);
    if (n <= 0) return;
    req[n] = '\0';

    char resp[1536];
    if (strncmp(req, "SET ", 4) == 0) {
        int pct = clamp_pct(atoi(req + 4));
        st->brightness_pct = pct;
        save_brightness_cache(pct);
        apply_ctm_all(st);
        if (st->ddc_count > 0) {
            st->ddc_dirty = true;
        }
        int len = snprintf(resp, sizeof(resp), "OK %d\n", pct);
        if (len > 0) {
            ssize_t wr = write(client_fd, resp, (size_t)len);
            (void)wr;
        }
    } else if (strncmp(req, "PING", 4) == 0) {
        ssize_t wr = write(client_fd, "PONG\n", 5);
        (void)wr;
    } else if (strncmp(req, "STATUS", 6) == 0) {
        int ext_count = 0;
        char outs[512] = "";
        size_t pos = 0;
        for (int i = 0; i < st->output_count; i++) {
            if (!st->outputs[i].name_known || !st->outputs[i].is_external) continue;
            int w = snprintf(outs + pos, sizeof(outs) - pos, "%s\"%s\"",
                             (ext_count > 0) ? "," : "", st->outputs[i].connector);
            if (w > 0 && pos + (size_t)w < sizeof(outs)) {
                pos += (size_t)w;
            }
            ext_count++;
        }

        char ddc_outs[512] = "";
        size_t dpos = 0;
        for (int i = 0; i < st->ddc_count; i++) {
            if (!st->ddc_mons[i].valid) continue;
            const char *lbl = (st->ddc_mons[i].drm_name[0] != '\0')
                ? st->ddc_mons[i].drm_name
                : st->ddc_mons[i].dev_path;
            int w = snprintf(ddc_outs + dpos, sizeof(ddc_outs) - dpos, "%s\"%s\"",
                             (i > 0) ? "," : "", lbl);
            if (w > 0 && dpos + (size_t)w < sizeof(ddc_outs)) {
                dpos += (size_t)w;
            }
        }

        double factor = pct_to_ctm_factor(st->brightness_pct);
        int len = snprintf(resp, sizeof(resp),
                           "{\"brightness\":%d,\"factor\":%.3f,\"blocked\":%d,"
                           "\"ddc_count\":%d,\"ddc_outputs\":[%s],"
                           "\"external_count\":%d,\"external_outputs\":[%s]}\n",
                           st->brightness_pct, factor, st->ctm_blocked ? 1 : 0,
                           st->ddc_count, ddc_outs,
                           ext_count, outs);
        if (len > 0) {
            ssize_t wr = write(client_fd, resp, (size_t)len);
            (void)wr;
        }
    }
}

static int run_daemon_loop(void) {
    ensure_cache_dir();
    ensure_wayland_display();

    int lock_fd = open(LOCK_FILE, O_CREAT | O_RDWR | O_CLOEXEC, 0644);
    if (lock_fd < 0) return 1;
    if (flock(lock_fd, LOCK_EX | LOCK_NB) != 0) {
        close(lock_fd);
        return 0; // Já existe instância ativa
    }

    char pid_buf[32];
    if (ftruncate(lock_fd, 0) == 0) {
        int plen = snprintf(pid_buf, sizeof(pid_buf), "%d\n", (int)getpid());
        if (plen > 0) {
            ssize_t wr = write(lock_fd, pid_buf, (size_t)plen);
            (void)wr;
        }
    }

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_signal;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    daemon_state_t st;
    memset(&st, 0, sizeof(st));
    refresh_ddc_monitors(&st);
    st.brightness_pct = load_initial_brightness(&st);

    st.display = wl_display_connect(NULL);
    if (st.display) {
        st.registry = wl_display_get_registry(st.display);
        wl_registry_add_listener(st.registry, &g_registry_listener, &st);

        // Dois roundtrips garantem descoberta do manager + nomes de todos os wl_outputs
        wl_display_roundtrip(st.display);
        wl_display_roundtrip(st.display);
        refresh_ddc_monitors(&st);
    }

    if ((!st.ctm_mgr || st.ctm_blocked) && st.ddc_count == 0 && !st.display) {
        close(lock_fd);
        return 1;
    }

    apply_ctm_all(&st);
    if (st.ddc_count > 0) {
        apply_ddc_all(&st);
    }

    char sock_path[256];
    get_socket_path(sock_path, sizeof(sock_path));
    int server_fd = create_server_socket(sock_path);
    if (server_fd < 0) {
        if (st.ctm_mgr) hyprland_ctm_control_manager_v1_destroy(st.ctm_mgr);
        for (int i = 0; i < st.output_count; i++) {
            if (st.outputs[i].wl_out) wl_output_destroy(st.outputs[i].wl_out);
        }
        if (st.registry) wl_registry_destroy(st.registry);
        if (st.display) wl_display_disconnect(st.display);
        close(lock_fd);
        return 1;
    }

    int wl_fd = st.display ? wl_display_get_fd(st.display) : -1;

    while (g_running) {
        if (st.display && wl_fd >= 0) {
            while (wl_display_prepare_read(st.display) != 0) {
                if (wl_display_dispatch_pending(st.display) < 0) {
                    g_running = 0;
                    break;
                }
            }
            if (!g_running) {
                wl_display_cancel_read(st.display);
                break;
            }
            if (wl_display_flush(st.display) < 0 && errno != EAGAIN) {
                wl_display_cancel_read(st.display);
                break;
            }
        }

        int timeout_ms = -1;
        if (st.ddc_dirty) {
            int64_t elapsed = now_ms() - st.last_ddc_write_ms;
            if (elapsed >= DDC_MIN_INTERVAL_MS) {
                timeout_ms = 0;
            } else {
                timeout_ms = (int)(DDC_MIN_INTERVAL_MS - elapsed);
            }
        }

        struct pollfd fds[2];
        nfds_t nfds = 0;
        int wl_idx = -1;
        int ipc_idx = -1;

        if (wl_fd >= 0) {
            wl_idx = (int)nfds;
            fds[nfds].fd = wl_fd;
            fds[nfds].events = POLLIN;
            fds[nfds].revents = 0;
            nfds++;
        }
        ipc_idx = (int)nfds;
        fds[nfds].fd = server_fd;
        fds[nfds].events = POLLIN;
        fds[nfds].revents = 0;
        nfds++;

        int ret = poll(fds, nfds, timeout_ms);
        if (ret < 0) {
            if (st.display && wl_fd >= 0) wl_display_cancel_read(st.display);
            if (errno == EINTR) continue;
            break;
        }

        if (wl_idx >= 0) {
            if (fds[wl_idx].revents & (POLLERR | POLLHUP | POLLNVAL)) {
                wl_display_cancel_read(st.display);
                break;
            }
            if (fds[wl_idx].revents & POLLIN) {
                if (wl_display_read_events(st.display) < 0) break;
                if (wl_display_dispatch_pending(st.display) < 0) break;
            } else {
                wl_display_cancel_read(st.display);
            }
        }

        if (ipc_idx >= 0 && (fds[ipc_idx].revents & POLLIN)) {
            for (;;) {
                int cfd = accept4(server_fd, NULL, NULL, SOCK_CLOEXEC);
                if (cfd < 0) {
                    if (errno == EAGAIN || errno == EWOULDBLOCK) break;
                    break;
                }
                handle_ipc_client(&st, cfd);
                close(cfd);
            }
        }

        if (st.ddc_dirty) {
            int64_t elapsed = now_ms() - st.last_ddc_write_ms;
            if (elapsed >= DDC_MIN_INTERVAL_MS) {
                apply_ddc_all(&st);
            }
        }
    }

    close(server_fd);
    unlink(sock_path);

    if (st.ctm_mgr) {
        hyprland_ctm_control_manager_v1_destroy(st.ctm_mgr);
    }
    for (int i = 0; i < st.output_count; i++) {
        if (st.outputs[i].wl_out) {
            wl_output_destroy(st.outputs[i].wl_out);
        }
    }
    if (st.registry) wl_registry_destroy(st.registry);
    if (st.display) {
        wl_display_flush(st.display);
        wl_display_disconnect(st.display);
    }

    close(lock_fd);
    return 0;
}

static int send_ipc_command(const char *cmd, char *reply_buf, size_t reply_sz) {
    char sock_path[256];
    get_socket_path(sock_path, sizeof(sock_path));

    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return -1;

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%.107s", sock_path);

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(fd);
        return -1;
    }

    size_t len = strlen(cmd);
    if (write(fd, cmd, len) != (ssize_t)len) {
        close(fd);
        return -1;
    }

    if (reply_buf && reply_sz > 0) {
        struct pollfd pfd = { .fd = fd, .events = POLLIN };
        if (poll(&pfd, 1, 500) > 0) {
            ssize_t n = read(fd, reply_buf, reply_sz - 1);
            if (n > 0) {
                reply_buf[n] = '\0';
            } else {
                reply_buf[0] = '\0';
            }
        } else {
            reply_buf[0] = '\0';
        }
    }

    close(fd);
    return 0;
}

static int spawn_daemon_detached(void) {
    pid_t pid = fork();
    if (pid < 0) return -1;

    if (pid == 0) {
        if (setsid() < 0) _exit(1);
        pid_t pid2 = fork();
        if (pid2 < 0) _exit(1);
        if (pid2 == 0) {
            int devnull = open("/dev/null", O_RDWR);
            if (devnull >= 0) {
                dup2(devnull, STDIN_FILENO);
                dup2(devnull, STDOUT_FILENO);
                dup2(devnull, STDERR_FILENO);
                if (devnull > 2) close(devnull);
            }
            execl(qs_bin_cpath("qs-brightness"),
                  "qs-brightness", "daemon-loop", (char *)NULL);
            _exit(127);
        }
        _exit(0);
    }

    waitpid(pid, NULL, 0);
    return 0;
}

static int ensure_daemon_running(void) {
    char reply[64];
    if (send_ipc_command("PING\n", reply, sizeof(reply)) == 0) {
        return 0;
    }

    if (spawn_daemon_detached() != 0) {
        return -1;
    }

    for (int i = 0; i < 30; i++) {
        usleep(15000);
        if (send_ipc_command("PING\n", reply, sizeof(reply)) == 0) {
            return 0;
        }
    }

    return -1;
}

int main(int argc, char *argv[]) {
    if (argc < 2) {
        fprintf(stderr, "Uso: %s <daemon|daemon-loop|set <0-100>|status>\n", argv[0]);
        return 1;
    }

    if (strcmp(argv[1], "daemon-loop") == 0) {
        return run_daemon_loop();
    }

    if (strcmp(argv[1], "daemon") == 0) {
        return (ensure_daemon_running() == 0) ? 0 : 1;
    }

    if (strcmp(argv[1], "set") == 0 && argc >= 3) {
        int pct = clamp_pct(atoi(argv[2]));
        save_brightness_cache(pct);
        if (ensure_daemon_running() != 0) {
            return 1;
        }
        char cmd[64];
        char reply[128];
        snprintf(cmd, sizeof(cmd), "SET %d\n", pct);
        return (send_ipc_command(cmd, reply, sizeof(reply)) == 0) ? 0 : 1;
    }

    if (strcmp(argv[1], "status") == 0) {
        if (ensure_daemon_running() != 0) {
            int pct = load_initial_brightness(NULL);
            printf("{\"brightness\":%d,\"factor\":%.3f,\"blocked\":1,\"ddc_count\":0,\"ddc_outputs\":[],\"external_count\":0,\"external_outputs\":[]}\n",
                   pct, pct_to_ctm_factor(pct));
            return 0;
        }
        char reply[1536];
        if (send_ipc_command("STATUS\n", reply, sizeof(reply)) == 0 && reply[0] != '\0') {
            fputs(reply, stdout);
            return 0;
        }
        return 1;
    }

    fprintf(stderr, "Subcomando desconhecido: %s\n", argv[0]);
    return 1;
}
