#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <dirent.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <limits.h>
#include <ctype.h>
#include <time.h>
#include "qs-paths.h"

#define CACHE_DIR (qs_cache_dir())
#define PRIMARY_FILE (qs_cpath("primary_monitor"))
#define MONITORS_CACHE_FILE (qs_cpath("monitors_cache.json"))
#define WORKSPACE_MONITORS_FILE (qs_cpath("workspace_monitors.json"))
#define DISPLAY_LAYOUTS_FILE (qs_cpath("display_layouts.json"))
#define MAX_CACHED_MONITORS 32
#define MAX_ACTIVE_MONITORS 16
#define MAX_WORKSPACES 10
#define MAX_LAYOUT_PROFILES 32

typedef struct {
    char key[160];
    char external_prefix[32];
    char arrangement[16];
    char primary_monitor[64];
    char primary_role[16];
    long updated_at;
} DisplayLayoutProfile;

typedef struct {
    char default_arrangement[16];
    char default_primary_role[16];
    int profile_count;
    DisplayLayoutProfile profiles[MAX_LAYOUT_PROFILES];
} DisplayLayoutsStore;

typedef struct {
    char name[64];
    char description[128];
    char make[64];
    char model[64];
    char serial[64];
    int width;
    int height;
    double refresh_rate;
    double scale;
    int is_internal;
    int is_primary;
    char preferred_mode[64];
    int x;
    int y;
    long first_seen;
    long last_seen;
} MonitorCacheEntry;

typedef struct {
    char name[64];
    char description[128];
    char make[64];
    char model[64];
    char serial[64];
    int width;
    int height;
    double refresh_rate;
    double scale;
    int is_internal;
    int is_known;
    char mirror_of[64];
    char preferred_mode[64];
    char available_modes[8192];
    int x;
    int y;
} ActiveMonitor;

static int is_headless_monitor(const char *name) {
    return (name && strncmp(name, "HEADLESS", 8) == 0);
}

static int is_safe_lua_single_quoted(const char *s) {
    if (!s || s[0] == '\0') return 0;
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        if (*p < 0x20 || *p == 0x7f) return 0;
        if (*p == '\'' || *p == '\"' || *p == '\\' || *p == '`' || *p == '$' || *p == ';') return 0;
    }
    return 1;
}

static void build_safe_monitor_output_selector(const char *name, const char *description, char *out, size_t out_sz) {
    if (!out || out_sz == 0) return;
    out[0] = '\0';
    if (description && description[0] != '\0' && is_safe_lua_single_quoted(description)) {
        int n = snprintf(out, out_sz, "desc:%.127s", description);
        if (n > 0 && (size_t)n < out_sz) return;
    }
    if (name && name[0] != '\0') {
        snprintf(out, out_sz, "%.63s", name);
    }
}

static double pick_smart_default_scale(int width, int height) {
    if (width >= 3200 || height >= 1800) return 2.0;
    if (width > 2560 && height > 1440) return 1.5;
    return 1.0;
}

static void parse_mode_dimensions(const char *mode, int fallback_w, int fallback_h, int *out_w, int *out_h) {
    int w = (fallback_w > 0) ? fallback_w : 1920;
    int h = (fallback_h > 0) ? fallback_h : 1080;
    if (mode && mode[0] != '\0' && strcmp(mode, "preferred") != 0) {
        int mw = 0, mh = 0;
        if (sscanf(mode, "%dx%d", &mw, &mh) == 2 && mw >= 320 && mh >= 240) {
            w = mw;
            h = mh;
        }
    }
    if (out_w) *out_w = w;
    if (out_h) *out_h = h;
}

// Verifica se um modo salvo (ex.: "1920x1080@74.97Hz") existe realmente em availableModes da tela ativa
static int is_mode_supported_by_active(const ActiveMonitor *am, const char *mode) {
    if (!mode || mode[0] == '\0' || strcmp(mode, "preferred") == 0) return 1;
    if (!am) return 0;

    int tw = 0, th = 0;
    double tr = 0.0;
    int parsed = sscanf(mode, "%dx%d@%lfHz", &tw, &th, &tr);
    if (parsed < 2 || tw < 320 || th < 240) return 0;

    if (am->available_modes[0] != '[') {
        // Sem lista disponível: só aceita se coincidir exatamente com o modo atual negociado pelo DRM
        if (am->width != tw || am->height != th) return 0;
        if (parsed >= 3 && tr > 1.0) {
            double dr = am->refresh_rate - tr;
            if (dr < 0) dr = -dr;
            if (dr > 0.6) return 0;
        }
        return 1;
    }

    const char *p = am->available_modes;
    while ((p = strchr(p, '"')) != NULL) {
        p++;
        const char *end = strchr(p, '"');
        if (!end) break;
        size_t len = (size_t)(end - p);
        if (len > 0 && len < 63) {
            char token[64] = {0};
            memcpy(token, p, len);
            token[len] = '\0';
            int aw = 0, ah = 0;
            double ar = 0.0;
            int ap = sscanf(token, "%dx%d@%lfHz", &aw, &ah, &ar);
            if (ap >= 2 && aw == tw && ah == th) {
                if (parsed < 3 || tr <= 1.0 || ap < 3) {
                    return 1;
                }
                double dr = ar - tr;
                if (dr < 0) dr = -dr;
                if (dr <= 0.6) {
                    return 1;
                }
            }
        }
        p = end + 1;
    }
    return 0;
}

// Em TVs/monitores 4K conectados via HDMI 1.4 (< 50 Hz, ex.: 3840x2160@30Hz na Intel UHD 620),
// seleciona automaticamente 1920x1080@60Hz (se disponível) no primeiro registro para evitar travamentos em 30 Hz.
static int pick_smooth_1080p_mode_if_4k_low_hz(const ActiveMonitor *am, char *out_mode, size_t out_sz) {
    if (!am || !out_mode || out_sz == 0) return 0;
    if (am->is_internal) return 0;
    if (am->width < 3200 && am->height < 1800) return 0;
    if (am->refresh_rate <= 1.0 || am->refresh_rate >= 50.0) return 0;
    if (am->available_modes[0] != '[') return 0;

    char best_token[64] = {0};
    double best_hz = 0.0;
    const char *p = am->available_modes;
    while ((p = strchr(p, '"')) != NULL) {
        p++;
        const char *end = strchr(p, '"');
        if (!end) break;
        size_t len = (size_t)(end - p);
        if (len > 0 && len < sizeof(best_token)) {
            char token[64] = {0};
            memcpy(token, p, len);
            token[len] = '\0';
            int aw = 0, ah = 0;
            double ar = 0.0;
            if (sscanf(token, "%dx%d@%lfHz", &aw, &ah, &ar) == 3 &&
                aw == 1920 && ah == 1080 && ar >= 59.0 && ar <= 76.0) {
                if (best_token[0] == '\0' || ar > best_hz) {
                    snprintf(best_token, sizeof(best_token), "%.63s", token);
                    best_hz = ar;
                }
            }
        }
        p = end + 1;
    }

    if (best_token[0] == '\0') return 0;
    int n = snprintf(out_mode, out_sz, "%.63s", best_token);
    return (n > 0 && (size_t)n < out_sz) ? 1 : 0;
}

// Garante assinatura da instância do Hyprland para comunicação do hyprctl
static void ensure_hyprland_signature(void) {
    if (getenv("HYPRLAND_INSTANCE_SIGNATURE") != NULL) {
        return;
    }

    const char *runtime_dir = getenv("XDG_RUNTIME_DIR");
    char path[PATH_MAX];
    if (runtime_dir && runtime_dir[0] != '\0') {
        snprintf(path, sizeof(path), "%s/hypr", runtime_dir);
    } else {
        snprintf(path, sizeof(path), "/run/user/%d/hypr", getuid());
    }

    DIR *dir = opendir(path);
    if (!dir) return;

    struct dirent *entry;
    while ((entry = readdir(dir)) != NULL) {
        if (entry->d_name[0] == '.') continue;
        char sock_path[PATH_MAX + 512];
        snprintf(sock_path, sizeof(sock_path), "%s/%s/.socket.sock", path, entry->d_name);
        if (access(sock_path, F_OK) == 0) {
            setenv("HYPRLAND_INSTANCE_SIGNATURE", entry->d_name, 1);
            break;
        }
    }
    closedir(dir);
}

static void ensure_cache_dir(void) {
    qs_ensure_cache_dir();
}

static int is_lid_closed(void) {
    FILE *f = fopen("/proc/acpi/button/lid/LID/state", "r");
    if (!f) return 0;
    char buf[128];
    int closed = 0;
    if (fgets(buf, sizeof(buf), f)) {
        if (strstr(buf, "closed") != NULL) {
            closed = 1;
        }
    }
    fclose(f);
    return closed;
}

static void get_saved_primary(char *dest, size_t dest_size) {
    if (!dest || dest_size == 0) return;
    FILE *f = fopen(PRIMARY_FILE, "r");
    if (f) {
        size_t len = 0;
        if (fgets(dest, (int)dest_size, f)) {
            len = strlen(dest);
            while (len > 0 && (dest[len - 1] == '\n' || dest[len - 1] == '\r' || isspace((unsigned char)dest[len - 1]))) {
                dest[--len] = '\0';
            }
        }
        fclose(f);
        f = NULL;
        if (len > 0) return;
    }
    snprintf(dest, dest_size, "eDP-1");
}

static int json_extract_str(const char *json_obj, const char *key, char *out, size_t max_len) {
    if (!json_obj || !key || !out || max_len == 0) return 0;
    out[0] = '\0';
    char search[128];
    snprintf(search, sizeof(search), "\"%s\"", key);
    const char *pos = strstr(json_obj, search);
    if (!pos) return 0;
    pos += strlen(search);
    while (*pos == ' ' || *pos == '\t' || *pos == ':') pos++;
    if (*pos != '\"') return 0;
    pos++;
    size_t i = 0;
    while (*pos && *pos != '\"' && i + 1 < max_len) {
        if (*pos == '\\' && *(pos + 1)) {
            pos++;
        }
        out[i++] = *pos++;
    }
    out[i] = '\0';
    return 1;
}

static int json_extract_int(const char *json_obj, const char *key, int *out) {
    if (!json_obj || !key || !out) return 0;
    char search[128];
    snprintf(search, sizeof(search), "\"%s\"", key);
    const char *pos = strstr(json_obj, search);
    if (!pos) return 0;
    pos += strlen(search);
    while (*pos == ' ' || *pos == '\t' || *pos == ':') pos++;
    *out = atoi(pos);
    return 1;
}

static int json_extract_double(const char *json_obj, const char *key, double *out) {
    if (!json_obj || !key || !out) return 0;
    char search[128];
    snprintf(search, sizeof(search), "\"%s\"", key);
    const char *pos = strstr(json_obj, search);
    if (!pos) return 0;
    pos += strlen(search);
    while (*pos == ' ' || *pos == '\t' || *pos == ':') pos++;
    *out = atof(pos);
    return 1;
}

static int json_extract_bool(const char *json_obj, const char *key, int *out) {
    if (!json_obj || !key || !out) return 0;
    char search[128];
    snprintf(search, sizeof(search), "\"%s\"", key);
    const char *pos = strstr(json_obj, search);
    if (!pos) return 0;
    pos += strlen(search);
    while (*pos == ' ' || *pos == '\t' || *pos == ':') pos++;
    if (strncmp(pos, "true", 4) == 0) {
        *out = 1;
        return 1;
    } else if (strncmp(pos, "false", 5) == 0) {
        *out = 0;
        return 1;
    }
    return 0;
}

static int json_extract_raw(const char *json_obj, const char *key, char *out, size_t max_len) {
    if (!json_obj || !key || !out || max_len == 0) return 0;
    out[0] = '\0';
    char search[128];
    snprintf(search, sizeof(search), "\"%s\"", key);
    const char *pos = strstr(json_obj, search);
    if (!pos) return 0;
    pos += strlen(search);
    while (*pos == ' ' || *pos == '\t' || *pos == ':') pos++;
    if (*pos == '[') {
        const char *start = pos;
        int depth = 0;
        while (*pos && (size_t)(pos - start + 1) < max_len) {
            if (*pos == '[') depth++;
            else if (*pos == ']') {
                depth--;
                if (depth == 0) {
                    pos++;
                    break;
                }
            }
            pos++;
        }
        size_t len = (size_t)(pos - start);
        if (len >= max_len) len = max_len - 1;
        memcpy(out, start, len);
        out[len] = '\0';
        return 1;
    }
    return 0;
}

static int load_monitors_cache(MonitorCacheEntry *entries, int max_entries) {
    FILE *f = fopen(MONITORS_CACHE_FILE, "r");
    if (!f) return 0;

    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 2 || sz > 1024 * 1024) {
        fclose(f);
        return 0;
    }

    char *buf = malloc((size_t)sz + 1);
    if (!buf) {
        fclose(f);
        return 0;
    }
    size_t r = fread(buf, 1, (size_t)sz, f);
    buf[r] = '\0';
    fclose(f);

    int count = 0;
    const char *ptr = buf;
    while ((ptr = strchr(ptr, '{')) != NULL && count < max_entries) {
        const char *obj_start = ptr;
        int depth = 0;
        const char *obj_end = NULL;
        for (const char *c = obj_start; *c; c++) {
            if (*c == '{') depth++;
            else if (*c == '}') {
                depth--;
                if (depth == 0) {
                    obj_end = c;
                    break;
                }
            }
        }
        if (!obj_end) break;

        size_t obj_len = (size_t)(obj_end - obj_start + 1);
        char *obj_buf = malloc(obj_len + 1);
        if (obj_buf) {
            memcpy(obj_buf, obj_start, obj_len);
            obj_buf[obj_len] = '\0';

            MonitorCacheEntry *e = &entries[count];
            memset(e, 0, sizeof(*e));

            json_extract_str(obj_buf, "name", e->name, sizeof(e->name));
            json_extract_str(obj_buf, "description", e->description, sizeof(e->description));
            json_extract_str(obj_buf, "make", e->make, sizeof(e->make));
            json_extract_str(obj_buf, "model", e->model, sizeof(e->model));
            json_extract_str(obj_buf, "serial", e->serial, sizeof(e->serial));
            json_extract_int(obj_buf, "width", &e->width);
            json_extract_int(obj_buf, "height", &e->height);
            json_extract_double(obj_buf, "refresh_rate", &e->refresh_rate);
            if (!json_extract_double(obj_buf, "scale", &e->scale) || e->scale <= 0.05) {
                e->scale = 1.0;
            }
            json_extract_int(obj_buf, "is_internal", &e->is_internal);
            json_extract_int(obj_buf, "is_primary", &e->is_primary);
            json_extract_str(obj_buf, "preferred_mode", e->preferred_mode, sizeof(e->preferred_mode));
            json_extract_int(obj_buf, "x", &e->x);
            json_extract_int(obj_buf, "y", &e->y);

            int fs = 0, ls = 0;
            if (json_extract_int(obj_buf, "first_seen", &fs)) e->first_seen = fs;
            if (json_extract_int(obj_buf, "last_seen", &ls)) e->last_seen = ls;

            if (e->name[0] != '\0' && !is_headless_monitor(e->name)) {
                count++;
            }
            free(obj_buf);
        }
        ptr = obj_end + 1;
    }

    free(buf);
    return count;
}

static void save_monitors_cache(const MonitorCacheEntry *entries, int count) {
    ensure_cache_dir();

    char tmp_path[PATH_MAX] = {0};
    int tn = snprintf(tmp_path, sizeof(tmp_path), "%s.tmp", MONITORS_CACHE_FILE);
    if (tn < 0 || (size_t)tn >= sizeof(tmp_path)) return;

    FILE *f = fopen(tmp_path, "w");
    if (!f) return;

    fprintf(f, "[\n");
    int written = 0;
    for (int i = 0; i < count; i++) {
        const MonitorCacheEntry *e = &entries[i];
        if (e->name[0] == '\0' || is_headless_monitor(e->name)) continue;
        if (written > 0) fprintf(f, ",\n");
        fprintf(f, "  {\n");
        fprintf(f, "    \"name\": \"%s\",\n", e->name);
        fprintf(f, "    \"description\": \"%s\",\n", e->description);
        fprintf(f, "    \"make\": \"%s\",\n", e->make);
        fprintf(f, "    \"model\": \"%s\",\n", e->model);
        fprintf(f, "    \"serial\": \"%s\",\n", e->serial);
        fprintf(f, "    \"width\": %d,\n", e->width);
        fprintf(f, "    \"height\": %d,\n", e->height);
        fprintf(f, "    \"refresh_rate\": %.2f,\n", e->refresh_rate);
        fprintf(f, "    \"scale\": %.2f,\n", (e->scale > 0.05) ? e->scale : 1.0);
        fprintf(f, "    \"is_internal\": %d,\n", e->is_internal);
        fprintf(f, "    \"is_primary\": %d,\n", e->is_primary);
        fprintf(f, "    \"preferred_mode\": \"%s\",\n", e->preferred_mode);
        fprintf(f, "    \"x\": %d,\n", e->x);
        fprintf(f, "    \"y\": %d,\n", e->y);
        fprintf(f, "    \"first_seen\": %ld,\n", e->first_seen);
        fprintf(f, "    \"last_seen\": %ld\n", e->last_seen);
        fprintf(f, "  }");
        written++;
    }
    fprintf(f, "\n]\n");
    fclose(f);
    rename(tmp_path, MONITORS_CACHE_FILE);
}

static void broadcast_effective_primary(const char *name) {
    if (!name || name[0] == '\0') return;
    ensure_hyprland_signature();

    // Aplica primeiro diretamente no Hyprland (100% funcional mesmo com Quickshell inativo)
    char cmd[512];
    snprintf(cmd, sizeof(cmd),
             "hyprctl eval \"if _G.setPrimaryScreen then _G.setPrimaryScreen('%.63s') end\" >/dev/null 2>&1 || true",
             name);
    if (system(cmd) == -1) {}

    // Sincroniza com o Quickshell somente se o processo estiver ativo
    snprintf(cmd, sizeof(cmd),
             "pgrep -x quickshell >/dev/null 2>&1 && quickshell ipc call bar setPrimaryScreen '%.63s' >/dev/null 2>&1 || true",
             name);
    if (system(cmd) == -1) {}
}

static void sync_hyprland_workspace_rules(void) {
    ensure_hyprland_signature();
    if (system("hyprctl eval \"if _G.reloadWorkspaceMonitorRules then _G.reloadWorkspaceMonitorRules() end\" >/dev/null 2>&1 || true") == -1) {}
}

static int mode_differs_from_active(const ActiveMonitor *am, const char *target_mode) {
    if (!am || !target_mode || target_mode[0] == '\0' || strcmp(target_mode, "preferred") == 0) {
        return 0;
    }
    int tw = 0, th = 0;
    double tr = 0.0;
    int parsed = sscanf(target_mode, "%dx%d@%lfHz", &tw, &th, &tr);
    if (parsed >= 2 && (am->width != tw || am->height != th)) {
        return 1;
    }
    if (parsed >= 3 && tr > 1.0) {
        double dr = am->refresh_rate - tr;
        if (dr < 0) dr = -dr;
        if (dr > 0.6) return 1;
    }
    return 0;
}

static void upsert_primary_preference(const char *primary_name);

static void set_primary_monitor(const char *name) {
    if (!name || name[0] == '\0') return;

    ensure_cache_dir();
    FILE *f = fopen(PRIMARY_FILE, "w");
    if (f) {
        fprintf(f, "%s\n", name);
        fclose(f);
    }

    MonitorCacheEntry cached[MAX_CACHED_MONITORS];
    int cached_count = load_monitors_cache(cached, MAX_CACHED_MONITORS);
    for (int i = 0; i < cached_count; i++) {
        cached[i].is_primary = (strcmp(cached[i].name, name) == 0);
    }
    save_monitors_cache(cached, cached_count);

    upsert_primary_preference(name);
    broadcast_effective_primary(name);

    printf("{\"success\":true,\"primary\":\"%s\"}\n", name);
}

static void toggle_mirror(void) {
    ensure_hyprland_signature();
    if (system("hyprctl eval \"if _G.toggleMirror then _G.toggleMirror() end\" >/dev/null 2>&1 || true") == -1) {}
    printf("{\"success\":true}\n");
}

static int query_active_monitors(ActiveMonitor *active, int max_active, int *out_is_mirrored);
static int find_active_monitor_by_name(const ActiveMonitor *active, int active_count, const char *name);
static int upsert_cached_monitor_for_active(MonitorCacheEntry *cached, int *cached_count, const ActiveMonitor *am, const char *primary_name, long now);

static void set_monitor_mode(const char *name, const char *mode) {
    if (!name || name[0] == '\0' || !mode || mode[0] == '\0') {
        printf("{\"error\":\"invalid_arguments\"}\n");
        return;
    }

    // Validação estrita de caracteres para segurança
    for (const char *p = name; *p; p++) {
        if (!isalnum((unsigned char)*p) && *p != '-' && *p != '_') {
            printf("{\"error\":\"invalid_name\"}\n");
            return;
        }
    }
    for (const char *p = mode; *p; p++) {
        if (!isalnum((unsigned char)*p) && *p != '@' && *p != '.' && *p != 'x' && *p != '-') {
            printf("{\"error\":\"invalid_mode\"}\n");
            return;
        }
    }

    ensure_hyprland_signature();

    ActiveMonitor active[MAX_ACTIVE_MONITORS];
    int is_mirrored = 0;
    int active_count = query_active_monitors(active, MAX_ACTIVE_MONITORS, &is_mirrored);
    int act_idx = find_active_monitor_by_name(active, active_count, name);

    const char *effective_mode = mode;
    if (act_idx >= 0 && !is_mode_supported_by_active(&active[act_idx], mode)) {
        effective_mode = "preferred";
    }

    // Atualiza cache persistente vinculado à identidade física (EDID) da tela ativa
    MonitorCacheEntry cached[MAX_CACHED_MONITORS];
    int cached_count = load_monitors_cache(cached, MAX_CACHED_MONITORS);
    int px = 0, py = 0;
    double sc = 1.0;
    char output_sel[192] = {0};

    if (act_idx >= 0) {
        ActiveMonitor *am = &active[act_idx];
        build_safe_monitor_output_selector(am->name, am->description, output_sel, sizeof(output_sel));
        int ci = upsert_cached_monitor_for_active(cached, &cached_count, am, NULL, (long)time(NULL));
        if (ci >= 0) {
            snprintf(cached[ci].preferred_mode, sizeof(cached[ci].preferred_mode), "%.63s", effective_mode);
            int w = 0, h = 0;
            double r = 0.0;
            if (sscanf(effective_mode, "%dx%d@%lfHz", &w, &h, &r) >= 2) {
                cached[ci].width = w;
                cached[ci].height = h;
                if (r > 0.0) cached[ci].refresh_rate = r;
            }
            px = cached[ci].x;
            py = cached[ci].y;
            sc = (cached[ci].scale > 0.2 && cached[ci].scale <= 5.0) ? cached[ci].scale : am->scale;
        } else {
            px = am->x;
            py = am->y;
            sc = (am->scale > 0.2 && am->scale <= 5.0) ? am->scale : 1.0;
        }
    } else {
        snprintf(output_sel, sizeof(output_sel), "%.63s", name);
        for (int i = 0; i < cached_count; i++) {
            if (strcmp(cached[i].name, name) == 0) {
                snprintf(cached[i].preferred_mode, sizeof(cached[i].preferred_mode), "%.63s", effective_mode);
                build_safe_monitor_output_selector(cached[i].name, cached[i].description, output_sel, sizeof(output_sel));
                px = cached[i].x;
                py = cached[i].y;
                if (cached[i].scale > 0.05) sc = cached[i].scale;
                break;
            }
        }
    }
    save_monitors_cache(cached, cached_count);

    char cmd[640] = {0};
    int n = snprintf(cmd, sizeof(cmd),
                     "hyprctl eval \"hl.monitor({ output = '%.160s', mode = '%.63s', position = '%dx%d', scale = '%.2f' })\" >/dev/null 2>&1 || true",
                     output_sel, effective_mode, px, py, sc);
    if (n > 0 && (size_t)n < sizeof(cmd)) {
        if (system(cmd) == -1) {}
    }

    printf("{\"success\":true,\"name\":\"%s\",\"mode\":\"%s\",\"scale\":%.2f}\n", name, effective_mode, sc);
}

static int is_valid_arrangement(const char *arr) {
    if (!arr) return 0;
    return strcmp(arr, "top") == 0
        || strcmp(arr, "bottom") == 0
        || strcmp(arr, "left") == 0
        || strcmp(arr, "right") == 0;
}

static void extract_connector_prefix(const char *mon_name, char *out, size_t out_sz) {
    if (!out || out_sz == 0) return;
    out[0] = '\0';
    if (!mon_name) return;

    size_t i = 0;
    while (mon_name[i] && isalpha((unsigned char)mon_name[i]) && i + 1 < out_sz) {
        out[i] = mon_name[i];
        i++;
    }
    out[i] = '\0';
}

static void build_pair_key(const char *a, const char *b, char *out, size_t out_sz) {
    if (!out || out_sz == 0) return;
    if (!a) a = "";
    if (!b) b = "";
    if (strcmp(a, b) <= 0) {
        snprintf(out, out_sz, "%.63s|%.63s", a, b);
    } else {
        snprintf(out, out_sz, "%.63s|%.63s", b, a);
    }
}

static const char *detect_arrangement_from_coords(int int_x, int int_y, int ext_x, int ext_y) {
    int dx = ext_x - int_x;
    int dy = ext_y - int_y;
    int adx = (dx < 0) ? -dx : dx;
    int ady = (dy < 0) ? -dy : dy;
    if (ady >= adx) {
        return (dy < 0) ? "top" : "bottom";
    }
    return (dx < 0) ? "left" : "right";
}

static int is_valid_primary_role(const char *role) {
    if (!role) return 0;
    return strcmp(role, "external") == 0 || strcmp(role, "internal") == 0;
}

static void load_display_layouts(DisplayLayoutsStore *store) {
    memset(store, 0, sizeof(*store));

    FILE *f = fopen(DISPLAY_LAYOUTS_FILE, "r");
    if (!f) return;

    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 2 || sz > 262144) {
        fclose(f);
        return;
    }

    char *buf = malloc((size_t)sz + 1);
    if (!buf) {
        fclose(f);
        return;
    }
    size_t rd = fread(buf, 1, (size_t)sz, f);
    buf[rd] = '\0';
    fclose(f);

    char def_arr[16] = {0};
    if (json_extract_str(buf, "default_arrangement", def_arr, sizeof(def_arr)) && is_valid_arrangement(def_arr)) {
        snprintf(store->default_arrangement, sizeof(store->default_arrangement), "%.15s", def_arr);
    }
    char def_role[16] = {0};
    if (json_extract_str(buf, "default_primary_role", def_role, sizeof(def_role)) && is_valid_primary_role(def_role)) {
        snprintf(store->default_primary_role, sizeof(store->default_primary_role), "%.15s", def_role);
    }

    const char *profiles_pos = strstr(buf, "\"profiles\"");
    if (profiles_pos) {
        const char *arr_start = strchr(profiles_pos, '[');
        if (arr_start) {
            const char *ptr = arr_start + 1;
            while ((ptr = strchr(ptr, '{')) != NULL && store->profile_count < MAX_LAYOUT_PROFILES) {
                const char *obj_start = ptr;
                int depth = 0;
                const char *obj_end = NULL;
                for (const char *c = obj_start; *c; c++) {
                    if (*c == '{') depth++;
                    else if (*c == '}') {
                        depth--;
                        if (depth == 0) {
                            obj_end = c;
                            break;
                        }
                    }
                }
                if (!obj_end) break;

                size_t obj_len = (size_t)(obj_end - obj_start + 1);
                char *obj_buf = malloc(obj_len + 1);
                if (obj_buf) {
                    memcpy(obj_buf, obj_start, obj_len);
                    obj_buf[obj_len] = '\0';

                    DisplayLayoutProfile *p = &store->profiles[store->profile_count];
                    memset(p, 0, sizeof(*p));
                    json_extract_str(obj_buf, "key", p->key, sizeof(p->key));
                    json_extract_str(obj_buf, "external_prefix", p->external_prefix, sizeof(p->external_prefix));
                    json_extract_str(obj_buf, "arrangement", p->arrangement, sizeof(p->arrangement));
                    json_extract_str(obj_buf, "primary_monitor", p->primary_monitor, sizeof(p->primary_monitor));
                    json_extract_str(obj_buf, "primary_role", p->primary_role, sizeof(p->primary_role));
                    if (!is_valid_primary_role(p->primary_role)) {
                        p->primary_role[0] = '\0';
                    }
                    int upd = 0;
                    if (json_extract_int(obj_buf, "updated_at", &upd)) {
                        p->updated_at = upd;
                    }

                    if (p->key[0] != '\0' && (is_valid_arrangement(p->arrangement) || is_valid_primary_role(p->primary_role))) {
                        store->profile_count++;
                    }
                    free(obj_buf);
                }
                ptr = obj_end + 1;
            }
        }
    }

    free(buf);
}

static void save_display_layouts(const DisplayLayoutsStore *store) {
    ensure_cache_dir();

    char tmp_path[PATH_MAX];
    snprintf(tmp_path, sizeof(tmp_path), "%s.tmp", DISPLAY_LAYOUTS_FILE);
    FILE *f = fopen(tmp_path, "w");
    if (!f) return;

    fprintf(f, "{\n");
    fprintf(f, "  \"default_arrangement\": \"%.15s\",\n",
            is_valid_arrangement(store->default_arrangement) ? store->default_arrangement : "");
    fprintf(f, "  \"default_primary_role\": \"%.15s\",\n",
            is_valid_primary_role(store->default_primary_role) ? store->default_primary_role : "");
    fprintf(f, "  \"profiles\": [\n");
    for (int i = 0; i < store->profile_count; i++) {
        const DisplayLayoutProfile *p = &store->profiles[i];
        fprintf(f, "    {\n");
        fprintf(f, "      \"key\": \"%.159s\",\n", p->key);
        fprintf(f, "      \"external_prefix\": \"%.31s\",\n", p->external_prefix);
        fprintf(f, "      \"arrangement\": \"%.15s\",\n", p->arrangement);
        fprintf(f, "      \"primary_monitor\": \"%.63s\",\n", p->primary_monitor);
        fprintf(f, "      \"primary_role\": \"%.15s\",\n", p->primary_role);
        fprintf(f, "      \"updated_at\": %ld\n", p->updated_at);
        fprintf(f, "    }%s\n", (i + 1 < store->profile_count) ? "," : "");
    }
    fprintf(f, "  ]\n");
    fprintf(f, "}\n");
    fclose(f);

    rename(tmp_path, DISPLAY_LAYOUTS_FILE);
}

static void upsert_layout_profile(const char *int_name, const char *ext_name, const char *arrangement) {
    if (!int_name || !ext_name || !is_valid_arrangement(arrangement)) return;

    DisplayLayoutsStore store;
    load_display_layouts(&store);

    snprintf(store.default_arrangement, sizeof(store.default_arrangement), "%.15s", arrangement);

    char key[160];
    build_pair_key(int_name, ext_name, key, sizeof(key));
    char ext_prefix[32];
    extract_connector_prefix(ext_name, ext_prefix, sizeof(ext_prefix));
    long now = (long)time(NULL);

    int target_idx = -1;
    for (int i = 0; i < store.profile_count; i++) {
        if (strcmp(store.profiles[i].key, key) == 0) {
            target_idx = i;
            break;
        }
    }

    if (target_idx < 0) {
        if (store.profile_count < MAX_LAYOUT_PROFILES) {
            target_idx = store.profile_count++;
        } else {
            target_idx = 0;
            for (int i = 1; i < store.profile_count; i++) {
                if (store.profiles[i].updated_at < store.profiles[target_idx].updated_at) {
                    target_idx = i;
                }
            }
        }
        memset(&store.profiles[target_idx], 0, sizeof(store.profiles[target_idx]));
    }

    DisplayLayoutProfile *p = &store.profiles[target_idx];
    snprintf(p->key, sizeof(p->key), "%.159s", key);
    snprintf(p->external_prefix, sizeof(p->external_prefix), "%.31s", ext_prefix);
    snprintf(p->arrangement, sizeof(p->arrangement), "%.15s", arrangement);
    p->updated_at = now;

    save_display_layouts(&store);
}

static int query_active_monitors(ActiveMonitor *active, int max_active, int *out_is_mirrored) {
    if (out_is_mirrored) *out_is_mirrored = 0;
    ensure_hyprland_signature();

    FILE *fp = popen("hyprctl monitors all -j 2>/dev/null", "r");
    if (!fp) return -1;

    char *json_buf = NULL;
    size_t buf_size = 0;
    size_t data_len = 0;
    char chunk[2048];

    size_t clen = 0;
    while ((clen = fread(chunk, 1, sizeof(chunk), fp)) > 0) {
        while (!json_buf || data_len + clen + 1 > buf_size) {
            size_t new_size = (buf_size == 0) ? 8192 : buf_size * 2;
            if (new_size <= buf_size || new_size > 16 * 1024 * 1024) {
                free(json_buf);
                pclose(fp);
                return -1;
            }
            char *new_buf = realloc(json_buf, new_size);
            if (!new_buf) {
                free(json_buf);
                pclose(fp);
                return -1;
            }
            json_buf = new_buf;
            buf_size = new_size;
        }
        memcpy(json_buf + data_len, chunk, clen);
        data_len += clen;
        json_buf[data_len] = '\0';
    }
    pclose(fp);

    int active_count = 0;
    if (json_buf && data_len > 0) {
        char *p = json_buf;
        while ((p = strstr(p, "\"mirrorOf\":")) != NULL) {
            p += 11;
            while (*p == ' ' || *p == '\t' || *p == '\"') p++;
            if (strncmp(p, "none", 4) != 0 && strncmp(p, "null", 4) != 0) {
                if (out_is_mirrored) *out_is_mirrored = 1;
                break;
            }
        }

        const char *scan = json_buf;
        while ((scan = strchr(scan, '{')) != NULL && active_count < max_active) {
            const char *obj_start = scan;
            int depth = 0;
            const char *obj_end = NULL;
            for (const char *c = obj_start; *c; c++) {
                if (*c == '{') depth++;
                else if (*c == '}') {
                    depth--;
                    if (depth == 0) {
                        obj_end = c;
                        break;
                    }
                }
            }
            if (!obj_end) break;

            size_t obj_len = (size_t)(obj_end - obj_start + 1);
            char *obj_buf = malloc(obj_len + 1);
            if (obj_buf) {
                memcpy(obj_buf, obj_start, obj_len);
                obj_buf[obj_len] = '\0';

                int disabled = 0;
                json_extract_bool(obj_buf, "disabled", &disabled);

                char name[64] = {0};
                json_extract_str(obj_buf, "name", name, sizeof(name));

                if (name[0] != '\0' && !disabled && !is_headless_monitor(name)) {
                    ActiveMonitor *am = &active[active_count];
                    memset(am, 0, sizeof(*am));
                    snprintf(am->name, sizeof(am->name), "%.63s", name);

                    json_extract_str(obj_buf, "description", am->description, sizeof(am->description));
                    json_extract_str(obj_buf, "make", am->make, sizeof(am->make));
                    json_extract_str(obj_buf, "model", am->model, sizeof(am->model));
                    json_extract_str(obj_buf, "serial", am->serial, sizeof(am->serial));
                    json_extract_int(obj_buf, "width", &am->width);
                    json_extract_int(obj_buf, "height", &am->height);
                    json_extract_double(obj_buf, "refreshRate", &am->refresh_rate);
                    json_extract_double(obj_buf, "scale", &am->scale);
                    if (am->scale <= 0.05) am->scale = 1.0;
                    json_extract_int(obj_buf, "x", &am->x);
                    json_extract_int(obj_buf, "y", &am->y);
                    json_extract_str(obj_buf, "mirrorOf", am->mirror_of, sizeof(am->mirror_of));
                    if (strcmp(am->mirror_of, "none") == 0 || strcmp(am->mirror_of, "null") == 0) {
                        am->mirror_of[0] = '\0';
                    }
                    am->is_internal = (strncmp(am->name, "eDP", 3) == 0);
                    if (!json_extract_raw(obj_buf, "availableModes", am->available_modes, sizeof(am->available_modes))) {
                        snprintf(am->available_modes, sizeof(am->available_modes), "[]");
                    }

                    active_count++;
                }
                free(obj_buf);
            }
            scan = obj_end + 1;
        }
    }

    free(json_buf);
    return active_count;
}

static int is_same_cached_monitor(const MonitorCacheEntry *c, const ActiveMonitor *am) {
    if (!c || !am) return 0;

    // 1. Identidade física primária via EDID description (permite múltiplos monitores/TVs na mesma porta HDMI/DP
    //    e reconhece o mesmo monitor mesmo se conectado em outra porta física)
    if (c->description[0] != '\0' && am->description[0] != '\0') {
        return strcmp(c->description, am->description) == 0;
    }

    // 2. Identidade por serial + model quando description não estiver disponível
    if (c->serial[0] != '\0' && am->serial[0] != '\0' && c->model[0] != '\0' && am->model[0] != '\0') {
        return strcmp(c->serial, am->serial) == 0 && strcmp(c->model, am->model) == 0;
    }

    // 3. Se um tem EDID real e o outro não tem, não são garantidamente a mesma tela
    if ((c->description[0] != '\0') != (am->description[0] != '\0')) {
        return 0;
    }
    if (c->model[0] != '\0' && am->model[0] != '\0' && strcmp(c->model, am->model) != 0) {
        return 0;
    }

    return strcmp(c->name, am->name) == 0;
}

static int find_cached_monitor_for_active(const MonitorCacheEntry *cached, int cached_count, const ActiveMonitor *am) {
    if (!cached || !am) return -1;
    for (int i = 0; i < cached_count; i++) {
        if (is_same_cached_monitor(&cached[i], am)) {
            return i;
        }
    }
    return -1;
}

static int upsert_cached_monitor_for_active(MonitorCacheEntry *cached, int *cached_count, const ActiveMonitor *am, const char *primary_name, long now) {
    if (!cached || !cached_count || !am || is_headless_monitor(am->name)) return -1;
    int idx = find_cached_monitor_for_active(cached, *cached_count, am);
    if (idx < 0) {
        if (*cached_count < MAX_CACHED_MONITORS) {
            idx = (*cached_count)++;
        } else {
            idx = 0;
            for (int i = 1; i < *cached_count; i++) {
                if (cached[i].last_seen < cached[idx].last_seen) idx = i;
            }
        }
        memset(&cached[idx], 0, sizeof(cached[idx]));
        cached[idx].first_seen = now;
        char smooth_mode[64] = {0};
        if (pick_smooth_1080p_mode_if_4k_low_hz(am, smooth_mode, sizeof(smooth_mode))) {
            cached[idx].scale = 1.0;
            snprintf(cached[idx].preferred_mode, sizeof(cached[idx].preferred_mode), "%.63s", smooth_mode);
        } else {
            cached[idx].scale = (am->scale > 0.2 && am->scale <= 5.0) ? am->scale : pick_smart_default_scale(am->width, am->height);
            snprintf(cached[idx].preferred_mode, sizeof(cached[idx].preferred_mode), "preferred");
        }
    }

    MonitorCacheEntry *e = &cached[idx];
    snprintf(e->name, sizeof(e->name), "%.63s", am->name);
    if (am->description[0] != '\0') snprintf(e->description, sizeof(e->description), "%.127s", am->description);
    if (am->make[0] != '\0') snprintf(e->make, sizeof(e->make), "%.63s", am->make);
    if (am->model[0] != '\0') snprintf(e->model, sizeof(e->model), "%.63s", am->model);
    if (am->serial[0] != '\0') snprintf(e->serial, sizeof(e->serial), "%.63s", am->serial);
    e->width = am->width;
    e->height = am->height;
    e->refresh_rate = am->refresh_rate;
    e->is_internal = am->is_internal;
    if (primary_name && primary_name[0] != '\0') {
        e->is_primary = (strcmp(am->name, primary_name) == 0);
    }
    e->x = am->x;
    e->y = am->y;
    e->last_seen = now;
    return idx;
}

static const char *resolve_saved_arrangement(const DisplayLayoutsStore *store, const char *int_name, const char *ext_name) {
    char pair_key[160];
    build_pair_key(int_name, ext_name, pair_key, sizeof(pair_key));

    // 1. Correspondência exata do par de conectores (ex.: HDMI-A-2|eDP-1)
    for (int i = 0; i < store->profile_count; i++) {
        if (strcmp(store->profiles[i].key, pair_key) == 0 && is_valid_arrangement(store->profiles[i].arrangement)) {
            return store->profiles[i].arrangement;
        }
    }

    // 2. Correspondência por família de conector semelhante (ex.: qualquer HDMI-* ou DP-*)
    char ext_prefix[32];
    extract_connector_prefix(ext_name, ext_prefix, sizeof(ext_prefix));
    int best_idx = -1;
    if (ext_prefix[0] != '\0') {
        for (int i = 0; i < store->profile_count; i++) {
            if (strcmp(store->profiles[i].external_prefix, ext_prefix) == 0
                && is_valid_arrangement(store->profiles[i].arrangement)) {
                if (best_idx < 0 || store->profiles[i].updated_at >= store->profiles[best_idx].updated_at) {
                    best_idx = i;
                }
            }
        }
    }
    if (best_idx >= 0) {
        return store->profiles[best_idx].arrangement;
    }

    // 3. Fallback global: última disposição preferida salva pelo usuário
    if (is_valid_arrangement(store->default_arrangement)) {
        return store->default_arrangement;
    }

    return NULL;
}

static int find_active_monitor_by_name(const ActiveMonitor *active, int active_count, const char *name) {
    if (!name || name[0] == '\0') return -1;
    for (int i = 0; i < active_count; i++) {
        if (strcmp(active[i].name, name) == 0) {
            return i;
        }
    }
    return -1;
}

static void resolve_effective_primary(const ActiveMonitor *active, int active_count, const char *saved_primary, char *out, size_t out_sz) {
    if (!out || out_sz == 0) return;
    out[0] = '\0';

    if (active_count <= 0) {
        snprintf(out, out_sz, "%.63s", (saved_primary && saved_primary[0] != '\0') ? saved_primary : "eDP-1");
        return;
    }

    // Regra obrigatória: com apenas 1 tela conectada, ela DEVE ser a principal
    if (active_count == 1) {
        snprintf(out, out_sz, "%.63s", active[0].name);
        return;
    }

    // Regra obrigatória em modo espelhado (mirror): a tela principal efetiva DEVE ser
    // a tela-fonte do espelhamento (nunca um output espelhado/escravo), evitando loop
    // infinito de recriação da DynamicBar/widgets/wallpaper no Quickshell.
    for (int i = 0; i < active_count; i++) {
        if (active[i].mirror_of[0] != '\0') {
            int src_idx = find_active_monitor_by_name(active, active_count, active[i].mirror_of);
            if (src_idx >= 0) {
                snprintf(out, out_sz, "%.63s", active[src_idx].name);
                return;
            }
            for (int j = 0; j < active_count; j++) {
                if (active[j].mirror_of[0] == '\0') {
                    snprintf(out, out_sz, "%.63s", active[j].name);
                    return;
                }
            }
            break;
        }
    }

    int int_idx = -1;
    int ext_idx = -1;
    for (int i = 0; i < active_count; i++) {
        if (active[i].is_internal && int_idx < 0) int_idx = i;
        else if (!active[i].is_internal && ext_idx < 0) ext_idx = i;
    }
    if (int_idx < 0) int_idx = 0;
    if (ext_idx < 0) ext_idx = (int_idx == 0) ? 1 : 0;

    const ActiveMonitor *im = &active[int_idx];
    const ActiveMonitor *em = &active[ext_idx];

    DisplayLayoutsStore store;
    load_display_layouts(&store);

    char pair_key[160];
    build_pair_key(im->name, em->name, pair_key, sizeof(pair_key));

    // 1. Perfil exato deste par de telas (lembra qual foi definida como principal nesta combinação)
    for (int i = 0; i < store.profile_count; i++) {
        if (strcmp(store.profiles[i].key, pair_key) == 0) {
            if (store.profiles[i].primary_monitor[0] != '\0'
                && find_active_monitor_by_name(active, active_count, store.profiles[i].primary_monitor) >= 0) {
                snprintf(out, out_sz, "%.63s", store.profiles[i].primary_monitor);
                return;
            }
            if (strcmp(store.profiles[i].primary_role, "external") == 0) {
                snprintf(out, out_sz, "%.63s", em->name);
                return;
            }
            if (strcmp(store.profiles[i].primary_role, "internal") == 0) {
                snprintf(out, out_sz, "%.63s", im->name);
                return;
            }
        }
    }

    // 2. Monitor principal salvo diretamente em primary_monitor está conectado
    if (saved_primary && saved_primary[0] != '\0'
        && find_active_monitor_by_name(active, active_count, saved_primary) >= 0) {
        snprintf(out, out_sz, "%.63s", saved_primary);
        return;
    }

    // 3. Tela semelhante (mesma família de conector, ex.: HDMI-A-1 quando salvou HDMI-A-2)
    char ext_prefix[32];
    extract_connector_prefix(em->name, ext_prefix, sizeof(ext_prefix));
    int best_idx = -1;
    if (ext_prefix[0] != '\0') {
        for (int i = 0; i < store.profile_count; i++) {
            if (strcmp(store.profiles[i].external_prefix, ext_prefix) == 0
                && is_valid_primary_role(store.profiles[i].primary_role)) {
                if (best_idx < 0 || store.profiles[i].updated_at >= store.profiles[best_idx].updated_at) {
                    best_idx = i;
                }
            }
        }
    }
    if (best_idx >= 0) {
        snprintf(out, out_sz, "%.63s",
                 (strcmp(store.profiles[best_idx].primary_role, "external") == 0) ? em->name : im->name);
        return;
    }

    // 4. Papel padrão salvo globalmente (external vs internal)
    if (strcmp(store.default_primary_role, "external") == 0) {
        snprintf(out, out_sz, "%.63s", em->name);
        return;
    }
    if (strcmp(store.default_primary_role, "internal") == 0) {
        snprintf(out, out_sz, "%.63s", im->name);
        return;
    }

    // 5. Se o primary_monitor salvo era uma tela externa (não-eDP), promove a externa recém-conectada
    if (saved_primary && saved_primary[0] != '\0' && strncmp(saved_primary, "eDP", 3) != 0) {
        snprintf(out, out_sz, "%.63s", em->name);
        return;
    }

    snprintf(out, out_sz, "%.63s", im->name);
}

static void upsert_primary_preference(const char *primary_name) {
    if (!primary_name || primary_name[0] == '\0') return;

    ActiveMonitor active[MAX_ACTIVE_MONITORS];
    int is_mirrored = 0;
    int active_count = query_active_monitors(active, MAX_ACTIVE_MONITORS, &is_mirrored);
    if (active_count < 2) {
        // Com apenas 1 monitor, não sobrescreve a preferência multi-monitor
        return;
    }

    int int_idx = -1;
    int ext_idx = -1;
    for (int i = 0; i < active_count; i++) {
        if (active[i].is_internal && int_idx < 0) int_idx = i;
        else if (!active[i].is_internal && ext_idx < 0) ext_idx = i;
    }
    if (int_idx < 0) int_idx = 0;
    if (ext_idx < 0) ext_idx = (int_idx == 0) ? 1 : 0;

    const char *int_name = active[int_idx].name;
    const char *ext_name = active[ext_idx].name;
    const char *role = (strcmp(primary_name, ext_name) == 0 || strncmp(primary_name, "eDP", 3) != 0)
        ? "external" : "internal";

    DisplayLayoutsStore store;
    load_display_layouts(&store);

    snprintf(store.default_primary_role, sizeof(store.default_primary_role), "%.15s", role);

    char key[160];
    build_pair_key(int_name, ext_name, key, sizeof(key));
    char ext_prefix[32];
    extract_connector_prefix(ext_name, ext_prefix, sizeof(ext_prefix));
    long now = (long)time(NULL);

    int target_idx = -1;
    for (int i = 0; i < store.profile_count; i++) {
        if (strcmp(store.profiles[i].key, key) == 0) {
            target_idx = i;
            break;
        }
    }

    if (target_idx < 0) {
        if (store.profile_count < MAX_LAYOUT_PROFILES) {
            target_idx = store.profile_count++;
        } else {
            target_idx = 0;
            for (int i = 1; i < store.profile_count; i++) {
                if (store.profiles[i].updated_at < store.profiles[target_idx].updated_at) {
                    target_idx = i;
                }
            }
        }
        memset(&store.profiles[target_idx], 0, sizeof(store.profiles[target_idx]));
        const char *arr = detect_arrangement_from_coords(
            active[int_idx].x, active[int_idx].y,
            active[ext_idx].x, active[ext_idx].y
        );
        snprintf(store.profiles[target_idx].arrangement, sizeof(store.profiles[target_idx].arrangement), "%.15s", arr);
    }

    DisplayLayoutProfile *p = &store.profiles[target_idx];
    snprintf(p->key, sizeof(p->key), "%.159s", key);
    snprintf(p->external_prefix, sizeof(p->external_prefix), "%.31s", ext_prefix);
    snprintf(p->primary_monitor, sizeof(p->primary_monitor), "%.63s", primary_name);
    snprintf(p->primary_role, sizeof(p->primary_role), "%.15s", role);
    p->updated_at = now;

    save_display_layouts(&store);
}

static void cmd_get_effective_primary(void) {
    char saved_primary[64];
    get_saved_primary(saved_primary, sizeof(saved_primary));

    ActiveMonitor active[MAX_ACTIVE_MONITORS];
    int is_mirrored = 0;
    int active_count = query_active_monitors(active, MAX_ACTIVE_MONITORS, &is_mirrored);

    char effective[64];
    resolve_effective_primary(active, active_count, saved_primary, effective, sizeof(effective));
    printf("%s\n", effective);
}

static void cmd_save_layout(void) {
    ActiveMonitor active[MAX_ACTIVE_MONITORS];
    int is_mirrored = 0;
    int active_count = query_active_monitors(active, MAX_ACTIVE_MONITORS, &is_mirrored);
    if (active_count < 2 || is_mirrored) {
        printf("{\"success\":false,\"reason\":\"requires_two_extended_monitors\"}\n");
        return;
    }

    int int_idx = -1;
    int ext_idx = -1;
    for (int i = 0; i < active_count; i++) {
        if (active[i].is_internal && int_idx < 0) int_idx = i;
        else if (!active[i].is_internal && ext_idx < 0) ext_idx = i;
    }
    if (int_idx < 0) int_idx = 0;
    if (ext_idx < 0) ext_idx = (int_idx == 0) ? 1 : 0;

    const char *arr = detect_arrangement_from_coords(
        active[int_idx].x, active[int_idx].y,
        active[ext_idx].x, active[ext_idx].y
    );
    upsert_layout_profile(active[int_idx].name, active[ext_idx].name, arr);

    char saved_primary[64];
    get_saved_primary(saved_primary, sizeof(saved_primary));
    if (find_active_monitor_by_name(active, active_count, saved_primary) >= 0) {
        upsert_primary_preference(saved_primary);
    }

    printf("{\"success\":true,\"internal\":\"%s\",\"external\":\"%s\",\"arrangement\":\"%s\"}\n",
           active[int_idx].name, active[ext_idx].name, arr);
}

static int is_valid_monitor_name(const char *name) {
    if (!name || name[0] == '\0' || strlen(name) >= 64) return 0;
    for (const char *p = name; *p; p++) {
        if (!isalnum((unsigned char)*p) && *p != '-' && *p != '_') {
            return 0;
        }
    }
    return 1;
}

typedef struct {
    const char *name;
    const char *mode;
    double scale;
    int cur_x;
    int cur_y;
    int cur_lw;
    int cur_lh;
    int tx;
    int ty;
    int new_lw;
    int new_lh;
    int needs_update;
} MonitorApplySpec;

static int boxes_overlap(int x1, int y1, int w1, int h1, int x2, int y2, int w2, int h2) {
    if (w1 <= 0 || h1 <= 0 || w2 <= 0 || h2 <= 0) return 0;
    return (x1 < x2 + w2 && x1 + w1 > x2 && y1 < y2 + h2 && y1 + h1 > y2);
}

static int format_hl_monitor_stmt(char *dst, size_t dst_size,
                                  const char *output_selector, const char *mode,
                                  int x, int y, double scale) {
    if (!dst || dst_size == 0 || !output_selector || output_selector[0] == '\0') return -1;
    int n = 0;
    if (mode && mode[0] != '\0') {
        n = snprintf(dst, dst_size,
                     "hl.monitor({ output = '%.160s', mode = '%.63s', position = '%dx%d', scale = '%.2f' })",
                     output_selector, mode, x, y, scale);
    } else {
        n = snprintf(dst, dst_size,
                     "hl.monitor({ output = '%.160s', position = '%dx%d', scale = '%.2f' })",
                     output_selector, x, y, scale);
    }
    if (n < 0 || (size_t)n >= dst_size) return -1;
    return n;
}

static void exec_hl_monitor_eval_batch(const char *s1, const char *s2, const char *s3) {
    char cmd[1536] = {0};
    int n = 0;
    if (s1 && s2 && s3) {
        n = snprintf(cmd, sizeof(cmd),
                     "hyprctl eval \"%s; %s; %s\" >/dev/null 2>&1 || true", s1, s2, s3);
    } else if (s1 && s2) {
        n = snprintf(cmd, sizeof(cmd),
                     "hyprctl eval \"%s; %s\" >/dev/null 2>&1 || true", s1, s2);
    } else if (s1) {
        n = snprintf(cmd, sizeof(cmd),
                     "hyprctl eval \"%s\" >/dev/null 2>&1 || true", s1);
    } else {
        return;
    }
    if (n > 0 && (size_t)n < sizeof(cmd)) {
        if (system(cmd) == -1) {}
    }
}

// Aplica transição de layout para 2 monitores garantindo zero sobreposição intermediária
// (evita alerta CMonitorLayoutController::checkOverlapsAndNotify do Hyprland).
static void apply_dual_monitor_layout_safe(const MonitorApplySpec *m0, const MonitorApplySpec *m1) {
    if (!m0 || !m1) return;
    if (!m0->needs_update && !m1->needs_update) return;

    char s1[384] = {0};
    char s2[384] = {0};
    char s3[384] = {0};

    if (m0->needs_update && !m1->needs_update) {
        if (format_hl_monitor_stmt(s1, sizeof(s1), m0->name, m0->mode, m0->tx, m0->ty, m0->scale) > 0) {
            exec_hl_monitor_eval_batch(s1, NULL, NULL);
        }
        return;
    }
    if (!m0->needs_update && m1->needs_update) {
        if (format_hl_monitor_stmt(s1, sizeof(s1), m1->name, m1->mode, m1->tx, m1->ty, m1->scale) > 0) {
            exec_hl_monitor_eval_batch(s1, NULL, NULL);
        }
        return;
    }

    int tgt0_hits_cur1 = boxes_overlap(
        m0->tx, m0->ty, m0->new_lw, m0->new_lh,
        m1->cur_x, m1->cur_y, m1->cur_lw, m1->cur_lh
    );
    int tgt1_hits_cur0 = boxes_overlap(
        m1->tx, m1->ty, m1->new_lw, m1->new_lh,
        m0->cur_x, m0->cur_y, m0->cur_lw, m0->cur_lh
    );

    if (!tgt0_hits_cur1) {
        if (format_hl_monitor_stmt(s1, sizeof(s1), m0->name, m0->mode, m0->tx, m0->ty, m0->scale) > 0 &&
            format_hl_monitor_stmt(s2, sizeof(s2), m1->name, m1->mode, m1->tx, m1->ty, m1->scale) > 0) {
            exec_hl_monitor_eval_batch(s1, s2, NULL);
        }
        return;
    }

    if (!tgt1_hits_cur0) {
        if (format_hl_monitor_stmt(s1, sizeof(s1), m1->name, m1->mode, m1->tx, m1->ty, m1->scale) > 0 &&
            format_hl_monitor_stmt(s2, sizeof(s2), m0->name, m0->mode, m0->tx, m0->ty, m0->scale) > 0) {
            exec_hl_monitor_eval_batch(s1, s2, NULL);
        }
        return;
    }

    // Troca direta (ex.: top <-> bottom ou left <-> right): ambos os alvos colidem com
    // as posições atuais do outro monitor. Move m0 primeiro para coordenada disjunta temporária.
    int max_right = m0->cur_x + m0->cur_lw;
    if (m1->cur_x + m1->cur_lw > max_right) max_right = m1->cur_x + m1->cur_lw;
    if (m0->tx + m0->new_lw > max_right) max_right = m0->tx + m0->new_lw;
    if (m1->tx + m1->new_lw > max_right) max_right = m1->tx + m1->new_lw;
    int stage_x = max_right + 64;
    int stage_y = 0;

    if (format_hl_monitor_stmt(s1, sizeof(s1), m0->name, m0->mode, stage_x, stage_y, m0->scale) > 0 &&
        format_hl_monitor_stmt(s2, sizeof(s2), m1->name, m1->mode, m1->tx, m1->ty, m1->scale) > 0 &&
        format_hl_monitor_stmt(s3, sizeof(s3), m0->name, m0->mode, m0->tx, m0->ty, m0->scale) > 0) {
        exec_hl_monitor_eval_batch(s1, s2, s3);
    }
}

static void cmd_apply_layout(void) {
    ActiveMonitor active[MAX_ACTIVE_MONITORS];
    int is_mirrored = 0;
    int active_count = query_active_monitors(active, MAX_ACTIVE_MONITORS, &is_mirrored);
    if (active_count <= 0) {
        printf("{\"success\":false,\"reason\":\"no_monitors\"}\n");
        return;
    }

    char saved_primary[64];
    get_saved_primary(saved_primary, sizeof(saved_primary));
    char effective_primary[64];
    resolve_effective_primary(active, active_count, saved_primary, effective_primary, sizeof(effective_primary));

    if (is_mirrored) {
        broadcast_effective_primary(effective_primary);
        printf("{\"success\":true,\"skipped\":\"mirrored\",\"primary\":\"%s\"}\n", effective_primary);
        return;
    }

    MonitorCacheEntry cached[MAX_CACHED_MONITORS];
    int cached_count = load_monitors_cache(cached, MAX_CACHED_MONITORS);

    if (active_count == 1) {
        ActiveMonitor *m = &active[0];
        double sc = (m->scale > 0.2) ? m->scale : pick_smart_default_scale(m->width, m->height);
        char mode[64] = "preferred";
        int found_idx = find_cached_monitor_for_active(cached, cached_count, m);
        if (found_idx >= 0) {
            if (cached[found_idx].scale > 0.2 && cached[found_idx].scale <= 5.0) sc = cached[found_idx].scale;
            if (cached[found_idx].preferred_mode[0] != '\0' && is_mode_supported_by_active(m, cached[found_idx].preferred_mode)) {
                snprintf(mode, sizeof(mode), "%.63s", cached[found_idx].preferred_mode);
            }
        }

        char output_sel[192] = {0};
        build_safe_monitor_output_selector(m->name, m->description, output_sel, sizeof(output_sel));

        double dsc = m->scale - sc;
        if (dsc < 0) dsc = -dsc;
        if (m->x != 0 || m->y != 0 || dsc > 0.02 || mode_differs_from_active(m, mode)) {
            char s1[384] = {0};
            if (format_hl_monitor_stmt(s1, sizeof(s1), output_sel, mode, 0, 0, sc) > 0) {
                exec_hl_monitor_eval_batch(s1, NULL, NULL);
            }
            if (found_idx >= 0) {
                cached[found_idx].x = 0;
                cached[found_idx].y = 0;
                cached[found_idx].scale = sc;
                save_monitors_cache(cached, cached_count);
            }
        }
        // Tela única deve obrigatoriamente assumir como principal (sem apagar preferência multi-monitor salva)
        broadcast_effective_primary(m->name);
        sync_hyprland_workspace_rules();
        printf("{\"success\":true,\"mode\":\"single\",\"monitor\":\"%s\",\"primary\":\"%s\"}\n", m->name, m->name);
        return;
    }

    int int_idx = -1;
    int ext_idx = -1;
    for (int i = 0; i < active_count; i++) {
        if (active[i].is_internal && int_idx < 0) int_idx = i;
        else if (!active[i].is_internal && ext_idx < 0) ext_idx = i;
    }
    if (int_idx < 0) int_idx = 0;
    if (ext_idx < 0) ext_idx = (int_idx == 0) ? 1 : 0;

    ActiveMonitor *im = &active[int_idx];
    ActiveMonitor *em = &active[ext_idx];

    DisplayLayoutsStore store;
    load_display_layouts(&store);
    const char *arr = resolve_saved_arrangement(&store, im->name, em->name);
    if (!arr) {
        // Primeiro uso: registra automaticamente a disposição atual em cache
        const char *detected = detect_arrangement_from_coords(im->x, im->y, em->x, em->y);
        upsert_layout_profile(im->name, em->name, detected);
        broadcast_effective_primary(effective_primary);
        printf("{\"success\":true,\"seeded\":\"%s\",\"primary\":\"%s\"}\n", detected, effective_primary);
        return;
    }

    long now = (long)time(NULL);
    double int_sc = (im->scale > 0.2) ? im->scale : pick_smart_default_scale(im->width, im->height);
    double ext_sc = pick_smart_default_scale(em->width, em->height);
    char int_mode[64] = "preferred";
    char ext_mode[64] = "preferred";
    int int_cache_idx = find_cached_monitor_for_active(cached, cached_count, im);
    int ext_cache_idx = find_cached_monitor_for_active(cached, cached_count, em);

    if (int_cache_idx >= 0) {
        if (cached[int_cache_idx].scale > 0.2 && cached[int_cache_idx].scale <= 5.0) int_sc = cached[int_cache_idx].scale;
        if (cached[int_cache_idx].preferred_mode[0] != '\0' && is_mode_supported_by_active(im, cached[int_cache_idx].preferred_mode)) {
            snprintf(int_mode, sizeof(int_mode), "%.63s", cached[int_cache_idx].preferred_mode);
        }
    }
    if (ext_cache_idx >= 0) {
        if (cached[ext_cache_idx].scale > 0.2 && cached[ext_cache_idx].scale <= 5.0) ext_sc = cached[ext_cache_idx].scale;
        if (cached[ext_cache_idx].preferred_mode[0] != '\0' && is_mode_supported_by_active(em, cached[ext_cache_idx].preferred_mode)) {
            snprintf(ext_mode, sizeof(ext_mode), "%.63s", cached[ext_cache_idx].preferred_mode);
        }
    } else {
        // Tela externa nova (ex.: TV 4K ou outro monitor): registra no cache próprio sem tocar nas telas antigas
        ext_cache_idx = upsert_cached_monitor_for_active(cached, &cached_count, em, effective_primary, now);
        if (ext_cache_idx >= 0) {
            cached[ext_cache_idx].scale = ext_sc;
            snprintf(cached[ext_cache_idx].preferred_mode, sizeof(cached[ext_cache_idx].preferred_mode), "preferred");
        }
    }

    int cur_int_w = (im->width > 0) ? im->width : 1920;
    int cur_int_h = (im->height > 0) ? im->height : 1080;
    int cur_ext_w = (em->width > 0) ? em->width : 1920;
    int cur_ext_h = (em->height > 0) ? em->height : 1080;

    int int_w = cur_int_w, int_h = cur_int_h;
    int ext_w = cur_ext_w, ext_h = cur_ext_h;
    parse_mode_dimensions(int_mode, cur_int_w, cur_int_h, &int_w, &int_h);
    parse_mode_dimensions(ext_mode, cur_ext_w, cur_ext_h, &ext_w, &ext_h);

    int int_lw = (int)((double)int_w / int_sc + 0.5);
    int int_lh = (int)((double)int_h / int_sc + 0.5);
    int ext_lw = (int)((double)ext_w / ext_sc + 0.5);
    int ext_lh = (int)((double)ext_h / ext_sc + 0.5);

    int int_x = 0, int_y = 0, ext_x = 0, ext_y = 0;
    if (strcmp(arr, "top") == 0) {
        ext_x = 0; ext_y = 0;
        int_x = 0; int_y = ext_lh;
    } else if (strcmp(arr, "bottom") == 0) {
        int_x = 0; int_y = 0;
        ext_x = 0; ext_y = int_lh;
    } else if (strcmp(arr, "left") == 0) {
        ext_x = 0; ext_y = 0;
        int_x = ext_lw; int_y = 0;
    } else {
        int_x = 0; int_y = 0;
        ext_x = int_lw; ext_y = 0;
    }

    double d_int_sc = im->scale - int_sc;
    if (d_int_sc < 0) d_int_sc = -d_int_sc;
    double d_ext_sc = em->scale - ext_sc;
    if (d_ext_sc < 0) d_ext_sc = -d_ext_sc;

    int needs_int = (im->x != int_x || im->y != int_y || d_int_sc > 0.02 || mode_differs_from_active(im, int_mode));
    int needs_ext = (em->x != ext_x || em->y != ext_y || d_ext_sc > 0.02 || mode_differs_from_active(em, ext_mode));

    char int_sel[192] = {0};
    char ext_sel[192] = {0};
    build_safe_monitor_output_selector(im->name, im->description, int_sel, sizeof(int_sel));
    build_safe_monitor_output_selector(em->name, em->description, ext_sel, sizeof(ext_sel));

    if (needs_int || needs_ext) {
        double cur_int_sc = (im->scale > 0.2) ? im->scale : 1.0;
        double cur_ext_sc = (em->scale > 0.2) ? em->scale : 1.0;
        MonitorApplySpec spec_ext = {
            .name = ext_sel,
            .mode = ext_mode,
            .scale = ext_sc,
            .cur_x = em->x,
            .cur_y = em->y,
            .cur_lw = (int)((double)cur_ext_w / cur_ext_sc + 0.5),
            .cur_lh = (int)((double)cur_ext_h / cur_ext_sc + 0.5),
            .tx = ext_x,
            .ty = ext_y,
            .new_lw = ext_lw,
            .new_lh = ext_lh,
            .needs_update = needs_ext
        };
        MonitorApplySpec spec_int = {
            .name = int_sel,
            .mode = int_mode,
            .scale = int_sc,
            .cur_x = im->x,
            .cur_y = im->y,
            .cur_lw = (int)((double)cur_int_w / cur_int_sc + 0.5),
            .cur_lh = (int)((double)cur_int_h / cur_int_sc + 0.5),
            .tx = int_x,
            .ty = int_y,
            .new_lw = int_lw,
            .new_lh = int_lh,
            .needs_update = needs_int
        };
        apply_dual_monitor_layout_safe(&spec_ext, &spec_int);

        if (int_cache_idx >= 0) {
            cached[int_cache_idx].x = int_x;
            cached[int_cache_idx].y = int_y;
            cached[int_cache_idx].scale = int_sc;
        }
        if (ext_cache_idx >= 0) {
            cached[ext_cache_idx].x = ext_x;
            cached[ext_cache_idx].y = ext_y;
            cached[ext_cache_idx].scale = ext_sc;
        }
        save_monitors_cache(cached, cached_count);
    } else if (ext_cache_idx >= 0) {
        save_monitors_cache(cached, cached_count);
    }

    // Restaura imediatamente a tela principal lembrada e reaplica regras de espaços de trabalho no Hyprland
    broadcast_effective_primary(effective_primary);
    sync_hyprland_workspace_rules();

    printf("{\"success\":true,\"arrangement\":\"%s\",\"internal\":\"%s@%dx%d\",\"external\":\"%s@%dx%d\",\"primary\":\"%s\",\"applied\":%s}\n",
           arr, im->name, int_x, int_y, em->name, ext_x, ext_y, effective_primary,
           (needs_int || needs_ext) ? "true" : "false");
}

static void set_monitor_scale(const char *name, double scale) {
    if (!name || name[0] == '\0' || scale <= 0.2 || scale > 5.0) {
        printf("{\"error\":\"invalid_arguments\"}\n");
        return;
    }

    for (const char *p = name; *p; p++) {
        if (!isalnum((unsigned char)*p) && *p != '-' && *p != '_') {
            printf("{\"error\":\"invalid_name\"}\n");
            return;
        }
    }

    ensure_hyprland_signature();

    ActiveMonitor active[MAX_ACTIVE_MONITORS];
    int is_mirrored = 0;
    int active_count = query_active_monitors(active, MAX_ACTIVE_MONITORS, &is_mirrored);
    int act_idx = find_active_monitor_by_name(active, active_count, name);

    MonitorCacheEntry cached[MAX_CACHED_MONITORS];
    int cached_count = load_monitors_cache(cached, MAX_CACHED_MONITORS);
    char mode[64] = "preferred";
    char output_sel[192] = {0};
    int px = 0, py = 0;
    long now = (long)time(NULL);

    if (act_idx >= 0) {
        ActiveMonitor *am = &active[act_idx];
        build_safe_monitor_output_selector(am->name, am->description, output_sel, sizeof(output_sel));
        int ci = upsert_cached_monitor_for_active(cached, &cached_count, am, NULL, now);
        if (ci >= 0) {
            cached[ci].scale = scale;
            px = cached[ci].x;
            py = cached[ci].y;
            if (cached[ci].preferred_mode[0] != '\0' && is_mode_supported_by_active(am, cached[ci].preferred_mode)) {
                snprintf(mode, sizeof(mode), "%.63s", cached[ci].preferred_mode);
            }
        }
    } else {
        snprintf(output_sel, sizeof(output_sel), "%.63s", name);
        for (int i = 0; i < cached_count; i++) {
            if (strcmp(cached[i].name, name) == 0) {
                cached[i].scale = scale;
                px = cached[i].x;
                py = cached[i].y;
                build_safe_monitor_output_selector(cached[i].name, cached[i].description, output_sel, sizeof(output_sel));
                if (cached[i].preferred_mode[0] != '\0') {
                    snprintf(mode, sizeof(mode), "%.63s", cached[i].preferred_mode);
                }
                break;
            }
        }
    }

    save_monitors_cache(cached, cached_count);

    // Reajusta encaixe entre monitores de forma segura (sem sobreposição intermediária)
    int applied_dual = 0;
    if (active_count >= 2 && !is_mirrored) {
        int int_idx = -1, ext_idx = -1;
        for (int i = 0; i < active_count; i++) {
            if (active[i].is_internal && int_idx < 0) int_idx = i;
            else if (!active[i].is_internal && ext_idx < 0) ext_idx = i;
        }
        if (int_idx < 0) int_idx = 0;
        if (ext_idx < 0) ext_idx = (int_idx == 0) ? 1 : 0;

        DisplayLayoutsStore store;
        load_display_layouts(&store);
        const char *arr = resolve_saved_arrangement(&store, active[int_idx].name, active[ext_idx].name);
        if (arr) {
            ActiveMonitor *im = &active[int_idx];
            ActiveMonitor *em = &active[ext_idx];
            int iw = (im->width > 0) ? im->width : 1920;
            int ih = (im->height > 0) ? im->height : 1080;
            int ew = (em->width > 0) ? em->width : 1920;
            int eh = (em->height > 0) ? em->height : 1080;

            double cur_isc = (im->scale > 0.2) ? im->scale : 1.0;
            double cur_esc = (em->scale > 0.2) ? em->scale : 1.0;
            double isc = (strcmp(im->name, name) == 0) ? scale : cur_isc;
            double esc = (strcmp(em->name, name) == 0) ? scale : cur_esc;
            int ilw = (int)((double)iw / isc + 0.5);
            int ilh = (int)((double)ih / isc + 0.5);
            int elw = (int)((double)ew / esc + 0.5);
            int elh = (int)((double)eh / esc + 0.5);

            int ix = 0, iy = 0, ex = 0, ey = 0;
            if (strcmp(arr, "top") == 0) { ex = 0; ey = 0; ix = 0; iy = elh; }
            else if (strcmp(arr, "bottom") == 0) { ix = 0; iy = 0; ex = 0; ey = ilh; }
            else if (strcmp(arr, "left") == 0) { ex = 0; ey = 0; ix = elw; iy = 0; }
            else { ix = 0; iy = 0; ex = ilw; ey = 0; }

            char imode[64] = "preferred", emode[64] = "preferred";
            int ici = find_cached_monitor_for_active(cached, cached_count, im);
            int eci = find_cached_monitor_for_active(cached, cached_count, em);
            if (ici >= 0) {
                cached[ici].x = ix; cached[ici].y = iy;
                if (cached[ici].preferred_mode[0] != '\0' && is_mode_supported_by_active(im, cached[ici].preferred_mode)) {
                    snprintf(imode, sizeof(imode), "%.63s", cached[ici].preferred_mode);
                }
            }
            if (eci >= 0) {
                cached[eci].x = ex; cached[eci].y = ey;
                if (cached[eci].preferred_mode[0] != '\0' && is_mode_supported_by_active(em, cached[eci].preferred_mode)) {
                    snprintf(emode, sizeof(emode), "%.63s", cached[eci].preferred_mode);
                }
            }
            save_monitors_cache(cached, cached_count);

            char isel[192] = {0}, esel[192] = {0};
            build_safe_monitor_output_selector(im->name, im->description, isel, sizeof(isel));
            build_safe_monitor_output_selector(em->name, em->description, esel, sizeof(esel));

            MonitorApplySpec spec_ext = {
                .name = esel,
                .mode = emode,
                .scale = esc,
                .cur_x = em->x,
                .cur_y = em->y,
                .cur_lw = (int)((double)ew / cur_esc + 0.5),
                .cur_lh = (int)((double)eh / cur_esc + 0.5),
                .tx = ex,
                .ty = ey,
                .new_lw = elw,
                .new_lh = elh,
                .needs_update = 1
            };
            MonitorApplySpec spec_int = {
                .name = isel,
                .mode = imode,
                .scale = isc,
                .cur_x = im->x,
                .cur_y = im->y,
                .cur_lw = (int)((double)iw / cur_isc + 0.5),
                .cur_lh = (int)((double)ih / cur_isc + 0.5),
                .tx = ix,
                .ty = iy,
                .new_lw = ilw,
                .new_lh = ilh,
                .needs_update = 1
            };
            apply_dual_monitor_layout_safe(&spec_ext, &spec_int);
            applied_dual = 1;
        }
    }

    if (!applied_dual) {
        char s1[384] = {0};
        if (format_hl_monitor_stmt(s1, sizeof(s1), output_sel, mode, px, py, scale) > 0) {
            exec_hl_monitor_eval_batch(s1, NULL, NULL);
        }
    }

    printf("{\"success\":true,\"name\":\"%s\",\"scale\":%.2f}\n", name, scale);
}

static void set_monitor_position(const char *name, const char *pos) {
    if (!name || name[0] == '\0' || !pos || pos[0] == '\0') {
        printf("{\"error\":\"invalid_arguments\"}\n");
        return;
    }

    for (const char *p = name; *p; p++) {
        if (!isalnum((unsigned char)*p) && *p != '-' && *p != '_') {
            printf("{\"error\":\"invalid_name\"}\n");
            return;
        }
    }
    for (const char *p = pos; *p; p++) {
        if (!isdigit((unsigned char)*p) && *p != 'x' && *p != '-') {
            printf("{\"error\":\"invalid_position\"}\n");
            return;
        }
    }

    int px = 0, py = 0;
    sscanf(pos, "%dx%d", &px, &py);

    ensure_hyprland_signature();

    ActiveMonitor active[MAX_ACTIVE_MONITORS];
    int is_mirrored = 0;
    int active_count = query_active_monitors(active, MAX_ACTIVE_MONITORS, &is_mirrored);
    int act_idx = find_active_monitor_by_name(active, active_count, name);

    MonitorCacheEntry cached[MAX_CACHED_MONITORS];
    int cached_count = load_monitors_cache(cached, MAX_CACHED_MONITORS);
    char mode[64] = "preferred";
    char output_sel[192] = {0};
    double sc = 1.0;

    if (act_idx >= 0) {
        ActiveMonitor *am = &active[act_idx];
        build_safe_monitor_output_selector(am->name, am->description, output_sel, sizeof(output_sel));
        sc = (am->scale > 0.2) ? am->scale : 1.0;
        int ci = upsert_cached_monitor_for_active(cached, &cached_count, am, NULL, (long)time(NULL));
        if (ci >= 0) {
            cached[ci].x = px;
            cached[ci].y = py;
            if (cached[ci].scale > 0.2 && cached[ci].scale <= 5.0) sc = cached[ci].scale;
            if (cached[ci].preferred_mode[0] != '\0' && is_mode_supported_by_active(am, cached[ci].preferred_mode)) {
                snprintf(mode, sizeof(mode), "%.63s", cached[ci].preferred_mode);
            }
        }
    } else {
        snprintf(output_sel, sizeof(output_sel), "%.63s", name);
        for (int i = 0; i < cached_count; i++) {
            if (strcmp(cached[i].name, name) == 0) {
                cached[i].x = px;
                cached[i].y = py;
                build_safe_monitor_output_selector(cached[i].name, cached[i].description, output_sel, sizeof(output_sel));
                if (cached[i].scale > 0.05) sc = cached[i].scale;
                if (cached[i].preferred_mode[0] != '\0') {
                    snprintf(mode, sizeof(mode), "%.63s", cached[i].preferred_mode);
                }
                break;
            }
        }
    }
    save_monitors_cache(cached, cached_count);

    char s1[384] = {0};
    if (format_hl_monitor_stmt(s1, sizeof(s1), output_sel, mode, px, py, sc) > 0) {
        exec_hl_monitor_eval_batch(s1, NULL, NULL);
    }

    printf("{\"success\":true,\"name\":\"%s\",\"position\":\"%s\"}\n", name, pos);
}

static void set_monitor_layout(int count, char **pairs) {
    if (count < 2 || count % 2 != 0) {
        printf("{\"error\":\"invalid_arguments\"}\n");
        return;
    }

    for (int i = 0; i < count; i += 2) {
        int tx = 0, ty = 0;
        if (!is_valid_monitor_name(pairs[i]) || !pairs[i + 1] || sscanf(pairs[i + 1], "%dx%d", &tx, &ty) != 2) {
            printf("{\"error\":\"invalid_arguments\"}\n");
            return;
        }
    }

    MonitorCacheEntry cached[MAX_CACHED_MONITORS];
    int cached_count = load_monitors_cache(cached, MAX_CACHED_MONITORS);

    ensure_hyprland_signature();

    ActiveMonitor active[MAX_ACTIVE_MONITORS];
    int is_mirrored = 0;
    int active_count = query_active_monitors(active, MAX_ACTIVE_MONITORS, &is_mirrored);

    if (count == 4) {
        const char *names[2] = { pairs[0], pairs[2] };
        char sels[2][192] = {{0}, {0}};
        int tx[2] = {0, 0};
        int ty[2] = {0, 0};
        char modes[2][64] = {"preferred", "preferred"};
        double scales[2] = {1.0, 1.0};
        int cur_x[2] = {0, 0};
        int cur_y[2] = {0, 0};
        int cur_lw[2] = {1920, 1920};
        int cur_lh[2] = {1080, 1080};
        int new_lw[2] = {1920, 1920};
        int new_lh[2] = {1080, 1080};
        int needs[2] = {1, 1};
        long now = (long)time(NULL);

        for (int k = 0; k < 2; k++) {
            sscanf(pairs[k * 2 + 1], "%dx%d", &tx[k], &ty[k]);
            int act_idx = find_active_monitor_by_name(active, active_count, names[k]);
            if (act_idx >= 0) {
                ActiveMonitor *am = &active[act_idx];
                build_safe_monitor_output_selector(am->name, am->description, sels[k], sizeof(sels[k]));
                double cur_sc = (am->scale > 0.2) ? am->scale : 1.0;
                int pw = (am->width > 0) ? am->width : 1920;
                int ph = (am->height > 0) ? am->height : 1080;
                scales[k] = cur_sc;
                cur_x[k] = am->x;
                cur_y[k] = am->y;
                cur_lw[k] = (int)((double)pw / cur_sc + 0.5);
                cur_lh[k] = (int)((double)ph / cur_sc + 0.5);

                int ci = upsert_cached_monitor_for_active(cached, &cached_count, am, NULL, now);
                if (ci >= 0) {
                    cached[ci].x = tx[k];
                    cached[ci].y = ty[k];
                    if (cached[ci].scale > 0.2 && cached[ci].scale <= 5.0) scales[k] = cached[ci].scale;
                    if (cached[ci].preferred_mode[0] != '\0' && is_mode_supported_by_active(am, cached[ci].preferred_mode)) {
                        snprintf(modes[k], sizeof(modes[k]), "%.63s", cached[ci].preferred_mode);
                    }
                }

                int tw = pw, th = ph;
                parse_mode_dimensions(modes[k], pw, ph, &tw, &th);
                new_lw[k] = (int)((double)tw / scales[k] + 0.5);
                new_lh[k] = (int)((double)th / scales[k] + 0.5);
                double dsc = am->scale - scales[k];
                if (dsc < 0) dsc = -dsc;
                needs[k] = (am->x != tx[k] || am->y != ty[k] || dsc > 0.02 ||
                            (modes[k][0] != '\0' && mode_differs_from_active(am, modes[k])));
            } else {
                snprintf(sels[k], sizeof(sels[k]), "%.63s", names[k]);
                cur_x[k] = tx[k];
                cur_y[k] = ty[k];
            }
        }

        MonitorApplySpec spec0 = {
            .name = sels[0],
            .mode = modes[0],
            .scale = scales[0],
            .cur_x = cur_x[0],
            .cur_y = cur_y[0],
            .cur_lw = cur_lw[0],
            .cur_lh = cur_lh[0],
            .tx = tx[0],
            .ty = ty[0],
            .new_lw = new_lw[0],
            .new_lh = new_lh[0],
            .needs_update = needs[0]
        };
        MonitorApplySpec spec1 = {
            .name = sels[1],
            .mode = modes[1],
            .scale = scales[1],
            .cur_x = cur_x[1],
            .cur_y = cur_y[1],
            .cur_lw = cur_lw[1],
            .cur_lh = cur_lh[1],
            .tx = tx[1],
            .ty = ty[1],
            .new_lw = new_lw[1],
            .new_lh = new_lh[1],
            .needs_update = needs[1]
        };
        apply_dual_monitor_layout_safe(&spec0, &spec1);
    } else {
        long now = (long)time(NULL);
        for (int i = 0; i < count; i += 2) {
            const char *name = pairs[i];
            const char *pos = pairs[i + 1];

            int px = 0, py = 0;
            sscanf(pos, "%dx%d", &px, &py);

            char mode[64] = "preferred";
            char sel[192] = {0};
            double sc = 1.0;
            int act_idx = find_active_monitor_by_name(active, active_count, name);
            if (act_idx >= 0) {
                ActiveMonitor *am = &active[act_idx];
                build_safe_monitor_output_selector(am->name, am->description, sel, sizeof(sel));
                sc = (am->scale > 0.2) ? am->scale : 1.0;
                int ci = upsert_cached_monitor_for_active(cached, &cached_count, am, NULL, now);
                if (ci >= 0) {
                    cached[ci].x = px;
                    cached[ci].y = py;
                    if (cached[ci].scale > 0.2 && cached[ci].scale <= 5.0) sc = cached[ci].scale;
                    if (cached[ci].preferred_mode[0] != '\0' && is_mode_supported_by_active(am, cached[ci].preferred_mode)) {
                        snprintf(mode, sizeof(mode), "%.63s", cached[ci].preferred_mode);
                    }
                }
            } else {
                snprintf(sel, sizeof(sel), "%.63s", name);
            }

            char s1[384] = {0};
            if (format_hl_monitor_stmt(s1, sizeof(s1), sel, mode, px, py, sc) > 0) {
                exec_hl_monitor_eval_batch(s1, NULL, NULL);
            }
        }
    }

    save_monitors_cache(cached, cached_count);

    // Persiste a disposição relativa (top/bottom/left/right) para restaurar automaticamente ao reconectar telas semelhantes
    if (count >= 4) {
        const char *n0 = pairs[0];
        const char *p0 = pairs[1];
        const char *n1 = pairs[2];
        const char *p1 = pairs[3];
        int x0 = 0, y0 = 0, x1 = 0, y1 = 0;
        sscanf(p0, "%dx%d", &x0, &y0);
        sscanf(p1, "%dx%d", &x1, &y1);

        int n0_is_int = (strncmp(n0, "eDP", 3) == 0);
        int n1_is_int = (strncmp(n1, "eDP", 3) == 0);
        const char *int_name = n1_is_int && !n0_is_int ? n1 : n0;
        const char *ext_name = n1_is_int && !n0_is_int ? n0 : n1;
        int ix = n1_is_int && !n0_is_int ? x1 : x0;
        int iy = n1_is_int && !n0_is_int ? y1 : y0;
        int ex = n1_is_int && !n0_is_int ? x0 : x1;
        int ey = n1_is_int && !n0_is_int ? y0 : y1;

        const char *arr = detect_arrangement_from_coords(ix, iy, ex, ey);
        upsert_layout_profile(int_name, ext_name, arr);
    }

    printf("{\"success\":true}\n");
}

static void load_workspace_assignments(char ws_assign[MAX_WORKSPACES + 1][64]) {
    for (int i = 0; i <= MAX_WORKSPACES; i++) {
        ws_assign[i][0] = '\0';
    }

    FILE *f = fopen(WORKSPACE_MONITORS_FILE, "r");
    if (!f) return;

    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 0 || sz > 65536) {
        fclose(f);
        return;
    }

    char *buf = malloc((size_t)sz + 1);
    if (!buf) {
        fclose(f);
        return;
    }
    size_t rd = fread(buf, 1, (size_t)sz, f);
    buf[rd] = '\0';
    fclose(f);

    for (int i = 1; i <= MAX_WORKSPACES; i++) {
        char key[16];
        snprintf(key, sizeof(key), "%d", i);
        char mon[64] = {0};
        if (json_extract_str(buf, key, mon, sizeof(mon)) && is_valid_monitor_name(mon)) {
            snprintf(ws_assign[i], sizeof(ws_assign[i]), "%.63s", mon);
        }
    }

    char special_mon[64] = {0};
    if (json_extract_str(buf, "special", special_mon, sizeof(special_mon)) && is_valid_monitor_name(special_mon)) {
        snprintf(ws_assign[0], sizeof(ws_assign[0]), "%.63s", special_mon);
    }

    free(buf);
}

static void save_workspace_assignments(char ws_assign[MAX_WORKSPACES + 1][64]) {
    ensure_cache_dir();

    char tmp_path[PATH_MAX];
    snprintf(tmp_path, sizeof(tmp_path), "%s.tmp", WORKSPACE_MONITORS_FILE);
    FILE *f = fopen(tmp_path, "w");
    if (!f) return;

    fputc('{', f);
    int first = 1;
    for (int i = 1; i <= MAX_WORKSPACES; i++) {
        if (ws_assign[i][0] != '\0' && is_valid_monitor_name(ws_assign[i])) {
            fprintf(f, "%s\"%d\":\"%.63s\"", first ? "" : ",", i, ws_assign[i]);
            first = 0;
        }
    }
    if (ws_assign[0][0] != '\0' && is_valid_monitor_name(ws_assign[0])) {
        fprintf(f, "%s\"special\":\"%.63s\"", first ? "" : ",", ws_assign[0]);
    }
    fputs("}\n", f);
    fclose(f);

    rename(tmp_path, WORKSPACE_MONITORS_FILE);
}

static void print_workspace_assignments_json(char ws_assign[MAX_WORKSPACES + 1][64]) {
    putchar('{');
    int first = 1;
    for (int i = 1; i <= MAX_WORKSPACES; i++) {
        if (ws_assign[i][0] != '\0' && is_valid_monitor_name(ws_assign[i])) {
            printf("%s\"%d\":\"%.63s\"", first ? "" : ",", i, ws_assign[i]);
            first = 0;
        }
    }
    if (ws_assign[0][0] != '\0' && is_valid_monitor_name(ws_assign[0])) {
        printf("%s\"special\":\"%.63s\"", first ? "" : ",", ws_assign[0]);
    }
    putchar('}');
}

static void assign_workspace_monitor(const char *ws_key, const char *monitor_name) {
    if (!ws_key || !monitor_name) {
        printf("{\"error\":\"invalid_arguments\"}\n");
        return;
    }

    int is_special = (strcmp(ws_key, "special") == 0 || strcmp(ws_key, "special:magic") == 0);
    int ws_idx = 0;
    if (!is_special) {
        ws_idx = atoi(ws_key);
        if (ws_idx < 1 || ws_idx > MAX_WORKSPACES) {
            printf("{\"error\":\"invalid_arguments\"}\n");
            return;
        }
    }

    int is_clear = (monitor_name[0] == '\0'
        || strcmp(monitor_name, "none") == 0
        || strcmp(monitor_name, "clear") == 0
        || strcmp(monitor_name, "null") == 0);

    if (!is_clear && !is_valid_monitor_name(monitor_name)) {
        printf("{\"error\":\"invalid_monitor_name\"}\n");
        return;
    }

    char ws_assign[MAX_WORKSPACES + 1][64];
    load_workspace_assignments(ws_assign);

    if (is_clear) {
        ws_assign[ws_idx][0] = '\0';
    } else {
        snprintf(ws_assign[ws_idx], sizeof(ws_assign[ws_idx]), "%.63s", monitor_name);
    }

    save_workspace_assignments(ws_assign);
    ensure_hyprland_signature();

    if (system("hyprctl eval \"if _G.reloadWorkspaceMonitorRules then _G.reloadWorkspaceMonitorRules() end\" >/dev/null 2>&1 || true") == -1) {}

    if (is_special) {
        printf("{\"success\":true,\"workspace\":\"special\",\"monitor\":\"%.63s\"}\n", ws_assign[0]);
    } else {
        printf("{\"success\":true,\"workspace\":%d,\"monitor\":\"%.63s\"}\n", ws_idx, ws_assign[ws_idx]);
    }
}

static void cmd_status(void) {
    ensure_hyprland_signature();

    char primary[64];
    get_saved_primary(primary, sizeof(primary));
    int lid = is_lid_closed();

    char ws_assign[MAX_WORKSPACES + 1][64];
    load_workspace_assignments(ws_assign);

    MonitorCacheEntry cached[MAX_CACHED_MONITORS];
    int cached_count = load_monitors_cache(cached, MAX_CACHED_MONITORS);
    long now = (long)time(NULL);

    // Lê saída JSON de hyprctl monitors all -j
    FILE *fp = popen("hyprctl monitors all -j 2>/dev/null", "r");
    if (!fp) {
        printf("{\"mirrored\":false,\"primary\":\"%s\",\"lid_closed\":%s,\"raw_monitors\":[],\"known_count\":%d,\"workspace_assignments\":",
               primary, lid ? "true" : "false", cached_count);
        print_workspace_assignments_json(ws_assign);
        printf("}\n");
        return;
    }

    char *json_buf = NULL;
    size_t buf_size = 0;
    size_t data_len = 0;
    char chunk[2048];

    size_t clen = 0;
    while ((clen = fread(chunk, 1, sizeof(chunk), fp)) > 0) {
        while (!json_buf || data_len + clen + 1 > buf_size) {
            size_t new_size = (buf_size == 0) ? 8192 : buf_size * 2;
            if (new_size <= buf_size || new_size > 16 * 1024 * 1024) {
                free(json_buf);
                pclose(fp);
                printf("{\"error\":\"out_of_memory\"}\n");
                return;
            }
            char *new_buf = realloc(json_buf, new_size);
            if (!new_buf) {
                free(json_buf);
                pclose(fp);
                printf("{\"error\":\"out_of_memory\"}\n");
                return;
            }
            json_buf = new_buf;
            buf_size = new_size;
        }
        memcpy(json_buf + data_len, chunk, clen);
        data_len += clen;
        json_buf[data_len] = '\0';
    }
    pclose(fp);

    int is_mirrored = 0;
    ActiveMonitor active[MAX_ACTIVE_MONITORS];
    int active_count = 0;

    if (json_buf && data_len > 0) {
        // Verifica se algum monitor tem mirrorOf diferente de "none"
        char *p = json_buf;
        while ((p = strstr(p, "\"mirrorOf\":")) != NULL) {
            p += 11;
            while (*p == ' ' || *p == '\t' || *p == '\"') p++;
            if (strncmp(p, "none", 4) != 0 && strncmp(p, "null", 4) != 0) {
                is_mirrored = 1;
                break;
            }
        }

        // Itera sobre os objetos de monitor retornados pelo Hyprland
        const char *scan = json_buf;
        while ((scan = strchr(scan, '{')) != NULL && active_count < MAX_ACTIVE_MONITORS) {
            const char *obj_start = scan;
            int depth = 0;
            const char *obj_end = NULL;
            for (const char *c = obj_start; *c; c++) {
                if (*c == '{') depth++;
                else if (*c == '}') {
                    depth--;
                    if (depth == 0) {
                        obj_end = c;
                        break;
                    }
                }
            }
            if (!obj_end) break;

            size_t obj_len = (size_t)(obj_end - obj_start + 1);
            char *obj_buf = malloc(obj_len + 1);
            if (obj_buf) {
                memcpy(obj_buf, obj_start, obj_len);
                obj_buf[obj_len] = '\0';

                int disabled = 0;
                json_extract_bool(obj_buf, "disabled", &disabled);

                char name[64] = {0};
                json_extract_str(obj_buf, "name", name, sizeof(name));

                // Apenas monitores conectados e NÃO desabilitados
                if (name[0] != '\0' && !disabled && !is_headless_monitor(name)) {
                    ActiveMonitor *am = &active[active_count];
                    memset(am, 0, sizeof(*am));
                    snprintf(am->name, sizeof(am->name), "%s", name);

                    json_extract_str(obj_buf, "description", am->description, sizeof(am->description));
                    json_extract_str(obj_buf, "make", am->make, sizeof(am->make));
                    json_extract_str(obj_buf, "model", am->model, sizeof(am->model));
                    json_extract_str(obj_buf, "serial", am->serial, sizeof(am->serial));
                    json_extract_int(obj_buf, "width", &am->width);
                    json_extract_int(obj_buf, "height", &am->height);
                    json_extract_double(obj_buf, "refreshRate", &am->refresh_rate);
                    json_extract_double(obj_buf, "scale", &am->scale);
                    if (am->scale <= 0.05) am->scale = 1.0;
                    json_extract_int(obj_buf, "x", &am->x);
                    json_extract_int(obj_buf, "y", &am->y);
                    json_extract_str(obj_buf, "mirrorOf", am->mirror_of, sizeof(am->mirror_of));
                    if (strcmp(am->mirror_of, "none") == 0 || strcmp(am->mirror_of, "null") == 0) {
                        am->mirror_of[0] = '\0';
                    }
                    am->is_internal = (strncmp(am->name, "eDP", 3) == 0);
                    if (!json_extract_raw(obj_buf, "availableModes", am->available_modes, sizeof(am->available_modes))) {
                        snprintf(am->available_modes, sizeof(am->available_modes), "[]");
                    }

                    // Procura no cache de telas conhecidas pela identidade física (EDID) — nunca mistura TV/monitor diferente na mesma porta
                    int found_idx = find_cached_monitor_for_active(cached, cached_count, am);

                    if (found_idx >= 0) {
                        // Tela física já conhecida no cache!
                        am->is_known = 1;
                        snprintf(cached[found_idx].name, sizeof(cached[found_idx].name), "%.63s", am->name);
                        cached[found_idx].last_seen = now;
                        cached[found_idx].width = am->width;
                        cached[found_idx].height = am->height;
                        cached[found_idx].refresh_rate = am->refresh_rate;
                        cached[found_idx].scale = am->scale;
                        cached[found_idx].x = am->x;
                        cached[found_idx].y = am->y;
                        if (cached[found_idx].preferred_mode[0] != '\0' && is_mode_supported_by_active(am, cached[found_idx].preferred_mode)) {
                            snprintf(am->preferred_mode, sizeof(am->preferred_mode), "%.63s", cached[found_idx].preferred_mode);
                        } else {
                            snprintf(am->preferred_mode, sizeof(am->preferred_mode), "preferred");
                            snprintf(cached[found_idx].preferred_mode, sizeof(cached[found_idx].preferred_mode), "preferred");
                        }
                        if (am->description[0] != '\0') {
                            snprintf(cached[found_idx].description, sizeof(cached[found_idx].description), "%.127s", am->description);
                        }
                        if (am->model[0] != '\0') {
                            snprintf(cached[found_idx].model, sizeof(cached[found_idx].model), "%.63s", am->model);
                        }
                        if (am->make[0] != '\0') {
                            snprintf(cached[found_idx].make, sizeof(cached[found_idx].make), "%.63s", am->make);
                        }
                        if (am->serial[0] != '\0') {
                            snprintf(cached[found_idx].serial, sizeof(cached[found_idx].serial), "%.63s", am->serial);
                        }
                    } else {
                        // Nova tela física conectada (ex.: TV 4K, projetor, outro monitor)! Registra separadamente no cache
                        am->is_known = 0;
                        int ni = upsert_cached_monitor_for_active(cached, &cached_count, am, primary, now);
                        if (ni >= 0) {
                            snprintf(am->preferred_mode, sizeof(am->preferred_mode), "%.63s", cached[ni].preferred_mode);
                        } else {
                            snprintf(am->preferred_mode, sizeof(am->preferred_mode), "preferred");
                        }
                    }

                    active_count++;
                }
                free(obj_buf);
            }
            scan = obj_end + 1;
        }
    }

    free(json_buf);

    // Salva o cache consolidado (nunca remove telas desconectadas!)
    save_monitors_cache(cached, cached_count);

    // Resolve o monitor principal efetivo (tela única é obrigatoriamente principal; múltiplas respeitam cache/família)
    char effective_primary[64];
    resolve_effective_primary(active, active_count, primary, effective_primary, sizeof(effective_primary));

    // Emite saída JSON consumível diretamente pelo QML com estritamente os monitores disponíveis
    printf("{\"mirrored\":%s,\"primary\":\"%s\",\"saved_primary\":\"%s\",\"lid_closed\":%s,\"known_count\":%d,\"raw_monitors\":[",
           is_mirrored ? "true" : "false",
           effective_primary,
           primary,
           lid ? "true" : "false",
           cached_count);

    for (int i = 0; i < active_count; i++) {
        ActiveMonitor *am = &active[i];
        printf("%s{\"name\":\"%s\",\"description\":\"%s\",\"make\":\"%s\",\"model\":\"%s\",\"serial\":\"%s\",\"width\":%d,\"height\":%d,\"refreshRate\":%.2f,\"scale\":%.2f,\"is_internal\":%s,\"is_known\":%s,\"preferred_mode\":\"%s\",\"availableModes\":%s,\"x\":%d,\"y\":%d}",
               (i > 0) ? "," : "",
               am->name,
               am->description,
               am->make,
               am->model,
               am->serial,
               am->width,
               am->height,
               am->refresh_rate,
               (am->scale > 0.05) ? am->scale : 1.0,
               am->is_internal ? "true" : "false",
               am->is_known ? "true" : "false",
               am->preferred_mode,
               (am->available_modes[0] == '[') ? am->available_modes : "[]",
               am->x,
               am->y);
    }
    printf("],\"workspace_assignments\":");
    print_workspace_assignments_json(ws_assign);
    printf("}\n");
}

int main(int argc, char *argv[]) {
    if (argc < 2 || strcmp(argv[1], "status") == 0) {
        cmd_status();
        return 0;
    }

    if (strcmp(argv[1], "toggle-mirror") == 0) {
        toggle_mirror();
        return 0;
    }

    if (strcmp(argv[1], "get-primary") == 0) {
        char primary[64];
        get_saved_primary(primary, sizeof(primary));
        printf("%s\n", primary);
        return 0;
    }

    if (strcmp(argv[1], "get-effective-primary") == 0) {
        cmd_get_effective_primary();
        return 0;
    }

    if (strcmp(argv[1], "set-primary") == 0) {
        if (argc < 3) {
            fprintf(stderr, "Usage: %s set-primary <monitor_name>\n", argv[0]);
            return 1;
        }
        set_primary_monitor(argv[2]);
        return 0;
    }

    if (strcmp(argv[1], "set-mode") == 0) {
        if (argc < 4) {
            fprintf(stderr, "Usage: %s set-mode <monitor_name> <mode>\n", argv[0]);
            return 1;
        }
        set_monitor_mode(argv[2], argv[3]);
        return 0;
    }

    if (strcmp(argv[1], "set-scale") == 0) {
        if (argc < 4) {
            fprintf(stderr, "Usage: %s set-scale <monitor_name> <scale>\n", argv[0]);
            return 1;
        }
        double sc = atof(argv[3]);
        set_monitor_scale(argv[2], sc);
        return 0;
    }

    if (strcmp(argv[1], "set-position") == 0) {
        if (argc < 4) {
            fprintf(stderr, "Usage: %s set-position <monitor_name> <XxY>\n", argv[0]);
            return 1;
        }
        set_monitor_position(argv[2], argv[3]);
        return 0;
    }

    if (strcmp(argv[1], "set-layout") == 0) {
        if (argc < 4) {
            fprintf(stderr, "Usage: %s set-layout <name1> <pos1> [<name2> <pos2> ...]\n", argv[0]);
            return 1;
        }
        set_monitor_layout(argc - 2, &argv[2]);
        return 0;
    }

    if (strcmp(argv[1], "apply-layout") == 0) {
        cmd_apply_layout();
        return 0;
    }

    if (strcmp(argv[1], "save-layout") == 0) {
        cmd_save_layout();
        return 0;
    }

    if (strcmp(argv[1], "assign-ws") == 0) {
        if (argc < 4) {
            fprintf(stderr, "Usage: %s assign-ws <1..10|special> <monitor_name|none>\n", argv[0]);
            return 1;
        }
        assign_workspace_monitor(argv[2], argv[3]);
        return 0;
    }

    if (strcmp(argv[1], "set-mirror") == 0) {
        if (argc < 3) {
            fprintf(stderr, "Usage: %s set-mirror <true|false>\n", argv[0]);
            return 1;
        }
        int want_mirror = (strcmp(argv[2], "true") == 0 || strcmp(argv[2], "1") == 0 || strcmp(argv[2], "on") == 0);

        FILE *fp = popen("hyprctl monitors all -j 2>/dev/null", "r");
        int curr_mirrored = 0;
        if (fp) {
            char chunk[2048];
            while (fgets(chunk, sizeof(chunk), fp)) {
                char *p = strstr(chunk, "\"mirrorOf\":");
                if (p) {
                    p += 11;
                    while (*p == ' ' || *p == '\t' || *p == '\"') p++;
                    if (strncmp(p, "none", 4) != 0 && strncmp(p, "null", 4) != 0) {
                        curr_mirrored = 1;
                        break;
                    }
                }
            }
            pclose(fp);
        }

        if (want_mirror != curr_mirrored) {
            toggle_mirror();
        } else {
            printf("{\"success\":true,\"mirrored\":%s}\n", want_mirror ? "true" : "false");
        }
        return 0;
    }

    fprintf(stderr, "Usage: %s [status | toggle-mirror | set-mirror <bool> | set-primary <name> | set-mode <name> <mode> | set-scale <name> <scale> | set-position <name> <XxY> | set-layout <n1> <p1> ... | apply-layout | save-layout | assign-ws <1..10> <monitor|none> | get-primary]\n", argv[0]);
    return 1;
}
