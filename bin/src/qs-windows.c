/*
 * qs-windows.c
 *
 * Microserviço nativo em C para inspeção de janelas e espaços de trabalho do Hyprland
 * e salto direto por endereço/classe/título de janela.
 *
 * Compilação: gcc -O2 -march=native -s -Wall -Wextra qs-windows.c -o qs-windows
 */

#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <math.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
#include "qs-paths.h"

#define MAX_MONITORS 16
#define MAX_CLIENTS 256
#define MAX_WORKSPACES 64
#define MAX_APPS 384

typedef struct {
    int id;
    char name[64];
    int x;
    int y;
    int width;
    int height;
    bool focused;
    char active_ws[64];
    char special_ws[64];
} MonitorInfo;

typedef struct {
    char address[64];
    char stable_id[32];
    unsigned long long stable_num;
    char cls[128];
    char initial_cls[128];
    char title[512];
    char ws_name[64];
    int ws_id;
    int monitor_id;
    int x;
    int y;
    int w;
    int h;
    bool floating;
    bool pinned;
    bool xwayland;
    int fullscreen;
    int pid;
    bool mapped;
    bool active;
    int focus_id;
    double rx;
    double ry;
    double rw;
    double rh;
    char icon[512];
} ClientInfo;

typedef struct {
    char name[64];
    char label[64];
    int id;
    bool is_special;
    bool is_magic;
    bool is_active;
    double aspect;
    int client_indices[MAX_CLIENTS];
    int client_count;
} WorkspaceGroup;

typedef struct {
    char wm_class[128];
    char stem[128];
    char name[128];
    char icon[256];
} DesktopMapEntry;

static DesktopMapEntry g_apps[MAX_APPS];
static int g_app_count = 0;

/* -------------------------------------------------------------------------
 * Hyprland Socket Helper
 * ------------------------------------------------------------------------- */
static int find_hypr_socket_path(char *path_out, size_t max_len) {
    const char *xdg = getenv("XDG_RUNTIME_DIR");
    const char *sig = getenv("HYPRLAND_INSTANCE_SIGNATURE");
    char runtime_dir[128];
    if (xdg && xdg[0] != '\0') {
        snprintf(runtime_dir, sizeof(runtime_dir), "%.127s", xdg);
    } else {
        snprintf(runtime_dir, sizeof(runtime_dir), "/run/user/%d", (int)getuid());
    }

    if (sig && sig[0] != '\0') {
        int n = snprintf(path_out, max_len, "%s/hypr/%s/.socket.sock", runtime_dir, sig);
        if (n > 0 && (size_t)n < max_len && access(path_out, F_OK) == 0) return 0;
    }

    char hypr_root[160];
    snprintf(hypr_root, sizeof(hypr_root), "%s/hypr", runtime_dir);
    DIR *dir = opendir(hypr_root);
    if (!dir) return -1;

    struct dirent *ent;
    while ((ent = readdir(dir)) != NULL) {
        if (ent->d_name[0] == '.') continue;
        int n = snprintf(path_out, max_len, "%s/%.128s/.socket.sock", hypr_root, ent->d_name);
        if (n > 0 && (size_t)n < max_len && access(path_out, F_OK) == 0) {
            closedir(dir);
            return 0;
        }
    }
    closedir(dir);
    return -1;
}

static char *hypr_query_alloc(const char *cmd, size_t *out_len) {
    char sock_path[sizeof(((struct sockaddr_un *)0)->sun_path)];
    if (find_hypr_socket_path(sock_path, sizeof(sock_path)) != 0) return NULL;

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return NULL;

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    memcpy(addr.sun_path, sock_path, sizeof(addr.sun_path) - 1);

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(fd);
        return NULL;
    }

    size_t cmd_len = strlen(cmd);
    if (write(fd, cmd, cmd_len) < 0) {
        close(fd);
        return NULL;
    }

    size_t cap = 65536;
    size_t total = 0;
    char *buf = malloc(cap);
    if (!buf) {
        close(fd);
        return NULL;
    }

    while (1) {
        if (total + 4096 >= cap) {
            if (cap >= 4 * 1024 * 1024) break;
            cap *= 2;
            char *nbuf = realloc(buf, cap);
            if (!nbuf) break;
            buf = nbuf;
        }
        ssize_t n = read(fd, buf + total, cap - 1 - total);
        if (n <= 0) break;
        total += (size_t)n;
    }
    buf[total] = '\0';
    close(fd);
    if (out_len) *out_len = total;
    return buf;
}

static int hypr_dispatch(const char *cmd) {
    char *resp = hypr_query_alloc(cmd, NULL);
    if (!resp) return -1;
    bool ok = (strstr(resp, "ok") != NULL);
    free(resp);
    return ok ? 0 : -1;
}

/* -------------------------------------------------------------------------
 * JSON Escape-Aware Helpers
 * ------------------------------------------------------------------------- */
static void json_escape_print(const char *s) {
    if (!s) return;
    for (const char *p = s; *p; p++) {
        unsigned char c = (unsigned char)*p;
        if (c == '"') printf("\\\"");
        else if (c == '\\') printf("\\\\");
        else if (c == '\n') printf("\\n");
        else if (c == '\r') printf("\\r");
        else if (c == '\t') printf("\\t");
        else if (c >= 0x20) putchar(c);
    }
}

static const char *skip_ws(const char *p, const char *end) {
    while (p < end && isspace((unsigned char)*p)) p++;
    return p;
}

static const char *skip_json_string(const char *p, const char *end) {
    if (p >= end || *p != '"') return p;
    p++;
    while (p < end) {
        if (*p == '\\' && p + 1 < end) {
            p += 2;
        } else if (*p == '"') {
            return p + 1;
        } else {
            p++;
        }
    }
    return end;
}

static const char *find_matching_delim(const char *p, const char *end, char open_ch, char close_ch) {
    if (p >= end || *p != open_ch) return NULL;
    int depth = 0;
    while (p < end) {
        if (*p == '"') {
            p = skip_json_string(p, end);
            continue;
        }
        if (*p == open_ch) depth++;
        else if (*p == close_ch) {
            depth--;
            if (depth == 0) return p;
        }
        p++;
    }
    return NULL;
}

static const char *find_top_level_key(const char *obj_s, const char *obj_e, const char *key) {
    size_t klen = strlen(key);
    const char *p = obj_s;
    if (p < obj_e && *p == '{') p++;

    int depth = 0;
    while (p < obj_e) {
        if (*p == '"') {
            const char *ks = p + 1;
            const char *after = skip_json_string(p, obj_e);
            const char *ke = (after > ks) ? after - 1 : ks;
            const char *c = skip_ws(after, obj_e);
            if (depth == 0 && c < obj_e && *c == ':') {
                if ((size_t)(ke - ks) == klen && strncmp(ks, key, klen) == 0) {
                    return skip_ws(c + 1, obj_e);
                }
            }
            p = after;
            continue;
        }
        if (*p == '{' || *p == '[') depth++;
        else if (*p == '}' || *p == ']') depth--;
        p++;
    }
    return NULL;
}

static bool extract_json_string(const char *obj_s, const char *obj_e, const char *key, char *out, size_t max_len) {
    out[0] = '\0';
    const char *v = find_top_level_key(obj_s, obj_e, key);
    if (!v || v >= obj_e || *v != '"') return false;
    v++;
    size_t i = 0;
    while (v < obj_e && *v != '"') {
        if (*v == '\\' && v + 1 < obj_e) {
            char esc = v[1];
            char ch = esc;
            if (esc == 'n') ch = '\n';
            else if (esc == 'r') ch = '\r';
            else if (esc == 't') ch = '\t';
            else if (esc == '"') ch = '"';
            else if (esc == '\\') ch = '\\';
            else if (esc == '/') ch = '/';
            if (i + 1 < max_len) out[i++] = ch;
            v += 2;
        } else {
            if (i + 1 < max_len) out[i++] = *v;
            v++;
        }
    }
    out[i] = '\0';
    return true;
}

static bool extract_json_int(const char *obj_s, const char *obj_e, const char *key, int *val) {
    const char *v = find_top_level_key(obj_s, obj_e, key);
    if (!v || v >= obj_e) return false;
    if (*v != '-' && !isdigit((unsigned char)*v)) return false;
    *val = (int)strtol(v, NULL, 10);
    return true;
}

static bool extract_json_bool(const char *obj_s, const char *obj_e, const char *key, bool *val) {
    const char *v = find_top_level_key(obj_s, obj_e, key);
    if (!v || v >= obj_e) return false;
    if (strncmp(v, "true", 4) == 0) { *val = true; return true; }
    if (strncmp(v, "false", 5) == 0) { *val = false; return true; }
    return false;
}

static bool extract_json_pair(const char *obj_s, const char *obj_e, const char *key, int *a, int *b) {
    const char *v = find_top_level_key(obj_s, obj_e, key);
    if (!v || v >= obj_e || *v != '[') return false;
    char *end1 = NULL;
    *a = (int)strtol(v + 1, &end1, 10);
    if (!end1) return false;
    const char *comma = strchr(end1, ',');
    if (!comma || comma >= obj_e) return false;
    *b = (int)strtol(comma + 1, NULL, 10);
    return true;
}

static bool extract_json_object_range(const char *obj_s, const char *obj_e, const char *key, const char **sub_s, const char **sub_e) {
    const char *v = find_top_level_key(obj_s, obj_e, key);
    if (!v || v >= obj_e || *v != '{') return false;
    const char *close = find_matching_delim(v, obj_e, '{', '}');
    if (!close) return false;
    *sub_s = v;
    *sub_e = close + 1;
    return true;
}

/* -------------------------------------------------------------------------
 * Desktop & Slot Icon Resolution (mesma linha visual de qs-search.c)
 * ------------------------------------------------------------------------- */
static void resolve_icon_path(char *dest, size_t dest_size, const char *icon_name) {
    dest[0] = '\0';
    if (!icon_name || icon_name[0] == '\0') return;
    if (icon_name[0] == '/') {
        if (access(icon_name, R_OK) == 0) {
            snprintf(dest, dest_size, "%s", icon_name);
        }
        return;
    }

    const char *home = qs_get_home();

    int is_light = 0;
    char mode_path[512];
    snprintf(mode_path, sizeof(mode_path), "%s/.cache/quickshell/mode", home);
    FILE *mf = fopen(mode_path, "r");
    if (!mf) {
        snprintf(mode_path, sizeof(mode_path), "%s/.cache/wal/current_mode", home);
        mf = fopen(mode_path, "r");
    }
    if (mf) {
        char buf[32] = {0};
        if (fgets(buf, sizeof(buf), mf) && strstr(buf, "light")) {
            is_light = 1;
        }
        fclose(mf);
    }

    char family[64] = "slot";
    char fam_path[512];
    snprintf(fam_path, sizeof(fam_path), "%s/.cache/quickshell/icon_family", home);
    FILE *ff = fopen(fam_path, "r");
    if (ff) {
        char buf[64] = {0};
        if (fgets(buf, sizeof(buf), ff)) {
            buf[strcspn(buf, "\r\n ")] = '\0';
            if (buf[0] != '\0') snprintf(family, sizeof(family), "%s", buf);
        }
        fclose(ff);
    }

    const char *themes[3];
    if (strcmp(family, "papirus") == 0) {
        themes[0] = is_light ? "Papirus-Light" : "Papirus-Dark";
        themes[1] = "Papirus";
        themes[2] = is_light ? "Slot-Light-Icons" : "Slot-Dark-Icons";
    } else if (strcmp(family, "whitesur") == 0) {
        themes[0] = is_light ? "WhiteSur-light" : "WhiteSur-dark";
        themes[1] = "WhiteSur";
        themes[2] = is_light ? "Slot-Light-Icons" : "Slot-Dark-Icons";
    } else {
        themes[0] = is_light ? "Slot-Light-Icons" : "Slot-Dark-Icons";
        themes[1] = is_light ? "Slot-Dark-Icons" : "Slot-Light-Icons";
        themes[2] = "Papirus";
    }

    const char *subdirs[] = {
        "apps/scalable", "48x48/apps", "64x64/apps", "32x32/apps",
        "apps/48", "apps/32", "apps/64", "apps/24", "apps/16",
        "categories/22", "categories/32", "places/scalable", "48x48/places", "places/48"
    };
    char test_path[512];

    for (int t = 0; t < 3; t++) {
        for (size_t i = 0; i < sizeof(subdirs) / sizeof(subdirs[0]); i++) {
            snprintf(test_path, sizeof(test_path), "%s/.local/share/icons/%s/%s/%s.svg", home, themes[t], subdirs[i], icon_name);
            if (access(test_path, R_OK) == 0) { snprintf(dest, dest_size, "%s", test_path); return; }
            snprintf(test_path, sizeof(test_path), "%s/.local/share/icons/%s/%s/%s.png", home, themes[t], subdirs[i], icon_name);
            if (access(test_path, R_OK) == 0) { snprintf(dest, dest_size, "%s", test_path); return; }
        }
    }

    const char *sys_dirs[] = {
        "/usr/share/icons/hicolor/scalable/apps",
        "/usr/share/icons/hicolor/48x48/apps",
        "/usr/share/icons/hicolor/256x256/apps",
        "/usr/share/icons/hicolor/128x128/apps",
        "/usr/share/icons/hicolor/64x64/apps",
        "/usr/share/icons/hicolor/32x32/apps",
        "/usr/share/pixmaps"
    };
    for (size_t i = 0; i < sizeof(sys_dirs) / sizeof(sys_dirs[0]); i++) {
        snprintf(test_path, sizeof(test_path), "%s/%s.svg", sys_dirs[i], icon_name);
        if (access(test_path, R_OK) == 0) { snprintf(dest, dest_size, "%s", test_path); return; }
        snprintf(test_path, sizeof(test_path), "%s/%s.png", sys_dirs[i], icon_name);
        if (access(test_path, R_OK) == 0) { snprintf(dest, dest_size, "%s", test_path); return; }
    }
}

static void scan_desktop_dir(const char *dir_path) {
    DIR *dir = opendir(dir_path);
    if (!dir) return;

    struct dirent *ent;
    while ((ent = readdir(dir)) != NULL && g_app_count < MAX_APPS) {
        size_t len = strlen(ent->d_name);
        if (len < 9 || strcmp(ent->d_name + len - 8, ".desktop") != 0) continue;

        char full[512];
        snprintf(full, sizeof(full), "%s/%s", dir_path, ent->d_name);
        FILE *f = fopen(full, "r");
        if (!f) continue;

        DesktopMapEntry e;
        memset(&e, 0, sizeof(e));
        size_t stem_len = len - 8;
        if (stem_len >= sizeof(e.stem)) stem_len = sizeof(e.stem) - 1;
        strncpy(e.stem, ent->d_name, stem_len);
        e.stem[stem_len] = '\0';

        char line[512];
        bool in_entry = false;
        while (fgets(line, sizeof(line), f)) {
            size_t l = strlen(line);
            while (l > 0 && (line[l - 1] == '\n' || line[l - 1] == '\r')) line[--l] = '\0';
            if (line[0] == '[') {
                if (strcmp(line, "[Desktop Entry]") == 0) { in_entry = true; continue; }
                else if (in_entry) break;
                else continue;
            }
            if (!in_entry) continue;
            if (strncmp(line, "Name=", 5) == 0 && e.name[0] == '\0') {
                snprintf(e.name, sizeof(e.name), "%.*s", (int)(sizeof(e.name) - 1), line + 5);
            } else if (strncmp(line, "Icon=", 5) == 0 && e.icon[0] == '\0') {
                snprintf(e.icon, sizeof(e.icon), "%.*s", (int)(sizeof(e.icon) - 1), line + 5);
            } else if (strncmp(line, "StartupWMClass=", 15) == 0 && e.wm_class[0] == '\0') {
                snprintf(e.wm_class, sizeof(e.wm_class), "%.*s", (int)(sizeof(e.wm_class) - 1), line + 15);
            }
        }
        fclose(f);

        if (e.icon[0] != '\0') {
            g_apps[g_app_count++] = e;
        }
    }
    closedir(dir);
}

static void init_desktop_map(void) {
    const char *home = qs_get_home();
    char local_apps[512];
    snprintf(local_apps, sizeof(local_apps), "%s/.local/share/applications", home);
    scan_desktop_dir(local_apps);
    scan_desktop_dir("/usr/share/applications");
}

static void resolve_window_icon(const char *cls, const char *init_cls, char *out, size_t max_len) {
    out[0] = '\0';
    const char *candidates[2] = { cls, init_cls };

    for (int c = 0; c < 2; c++) {
        const char *target = candidates[c];
        if (!target || target[0] == '\0') continue;

        for (int i = 0; i < g_app_count; i++) {
            if ((g_apps[i].wm_class[0] != '\0' && strcasecmp(g_apps[i].wm_class, target) == 0) ||
                strcasecmp(g_apps[i].stem, target) == 0) {
                resolve_icon_path(out, max_len, g_apps[i].icon);
                if (out[0] != '\0') return;
            }
        }
    }

    for (int c = 0; c < 2; c++) {
        const char *target = candidates[c];
        if (!target || target[0] == '\0') continue;

        for (int i = 0; i < g_app_count; i++) {
            if (g_apps[i].name[0] != '\0' && strcasecmp(g_apps[i].name, target) == 0) {
                resolve_icon_path(out, max_len, g_apps[i].icon);
                if (out[0] != '\0') return;
            }
        }

        resolve_icon_path(out, max_len, target);
        if (out[0] != '\0') return;

        char lower[128];
        snprintf(lower, sizeof(lower), "%s", target);
        for (char *p = lower; *p; p++) *p = (char)tolower((unsigned char)*p);
        resolve_icon_path(out, max_len, lower);
        if (out[0] != '\0') return;

        // Suporte a wrappers tipo kitty/appimagekit ou chrome-webapps
        if (strcmp(lower, "kitty") == 0) {
            resolve_icon_path(out, max_len, "appimagekit-kitty");
            if (out[0] != '\0') return;
        } else if (strncmp(lower, "chrome-", 7) == 0) {
            resolve_icon_path(out, max_len, "google-chrome");
            if (out[0] != '\0') return;
        }
    }
}

/* -------------------------------------------------------------------------
 * Hyprland Data Parsing
 * ------------------------------------------------------------------------- */
static int parse_monitors(MonitorInfo *mons, int max_mons) {
    size_t len = 0;
    char *raw = hypr_query_alloc("j/monitors", &len);
    if (!raw) return 0;

    int count = 0;
    const char *p = raw;
    const char *end = raw + len;
    while (p < end && count < max_mons) {
        if (*p == '{') {
            const char *close = find_matching_delim(p, end, '{', '}');
            if (!close) break;
            const char *oe = close + 1;

            MonitorInfo m;
            memset(&m, 0, sizeof(m));
            m.width = 1920;
            m.height = 1080;
            extract_json_int(p, oe, "id", &m.id);
            extract_json_string(p, oe, "name", m.name, sizeof(m.name));
            extract_json_int(p, oe, "x", &m.x);
            extract_json_int(p, oe, "y", &m.y);
            extract_json_int(p, oe, "width", &m.width);
            extract_json_int(p, oe, "height", &m.height);
            extract_json_bool(p, oe, "focused", &m.focused);

            const char *ws_s = NULL, *ws_e = NULL;
            if (extract_json_object_range(p, oe, "activeWorkspace", &ws_s, &ws_e)) {
                extract_json_string(ws_s, ws_e, "name", m.active_ws, sizeof(m.active_ws));
            }
            if (extract_json_object_range(p, oe, "specialWorkspace", &ws_s, &ws_e)) {
                extract_json_string(ws_s, ws_e, "name", m.special_ws, sizeof(m.special_ws));
            }

            mons[count++] = m;
            p = oe;
        } else {
            p++;
        }
    }
    free(raw);
    return count;
}

static void get_active_window_addr(char *addr_out, size_t max_len) {
    addr_out[0] = '\0';
    size_t len = 0;
    char *raw = hypr_query_alloc("j/activewindow", &len);
    if (!raw) return;
    extract_json_string(raw, raw + len, "address", addr_out, max_len);
    free(raw);
}

static int parse_clients(ClientInfo *clients, int max_clients, const char *active_addr) {
    size_t len = 0;
    char *raw = hypr_query_alloc("j/clients", &len);
    if (!raw) return 0;

    int count = 0;
    const char *p = raw;
    const char *end = raw + len;
    while (p < end && count < max_clients) {
        if (*p == '{') {
            const char *close = find_matching_delim(p, end, '{', '}');
            if (!close) break;
            const char *oe = close + 1;

            ClientInfo c;
            memset(&c, 0, sizeof(c));
            extract_json_string(p, oe, "address", c.address, sizeof(c.address));
            extract_json_string(p, oe, "stableId", c.stable_id, sizeof(c.stable_id));
            c.stable_num = (c.stable_id[0] != '\0') ? strtoull(c.stable_id, NULL, 16) : 0ULL;
            extract_json_string(p, oe, "class", c.cls, sizeof(c.cls));
            extract_json_string(p, oe, "initialClass", c.initial_cls, sizeof(c.initial_cls));
            extract_json_string(p, oe, "title", c.title, sizeof(c.title));
            extract_json_pair(p, oe, "at", &c.x, &c.y);
            extract_json_pair(p, oe, "size", &c.w, &c.h);
            extract_json_bool(p, oe, "floating", &c.floating);
            extract_json_bool(p, oe, "pinned", &c.pinned);
            extract_json_bool(p, oe, "xwayland", &c.xwayland);
            extract_json_int(p, oe, "fullscreen", &c.fullscreen);
            extract_json_int(p, oe, "pid", &c.pid);
            extract_json_bool(p, oe, "mapped", &c.mapped);
            extract_json_int(p, oe, "monitor", &c.monitor_id);
            extract_json_int(p, oe, "focusHistoryID", &c.focus_id);

            const char *ws_s = NULL, *ws_e = NULL;
            if (extract_json_object_range(p, oe, "workspace", &ws_s, &ws_e)) {
                extract_json_string(ws_s, ws_e, "name", c.ws_name, sizeof(c.ws_name));
                if (!extract_json_int(ws_s, ws_e, "id", &c.ws_id)) {
                    c.ws_id = (strncmp(c.ws_name, "special:", 8) == 0) ? -99 : atoi(c.ws_name);
                }
            }

            if (c.cls[0] == '\0' && c.initial_cls[0] != '\0') {
                snprintf(c.cls, sizeof(c.cls), "%s", c.initial_cls);
            }
            if (c.title[0] == '\0') {
                snprintf(c.title, sizeof(c.title), "%s", c.cls);
            }

            c.active = (active_addr[0] != '\0' && strcmp(c.address, active_addr) == 0);

            if (c.mapped && c.address[0] != '\0' && c.w > 0 && c.h > 0 && c.ws_name[0] != '\0') {
                clients[count++] = c;
            }
            p = oe;
        } else {
            p++;
        }
    }
    free(raw);
    return count;
}

static double clamp_d(double v, double lo, double hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

/* -------------------------------------------------------------------------
 * Subcommand: status
 * ------------------------------------------------------------------------- */
static int cmd_status(void) {
    init_desktop_map();

    MonitorInfo mons[MAX_MONITORS];
    int mon_count = parse_monitors(mons, MAX_MONITORS);

    char active_addr[64] = {0};
    get_active_window_addr(active_addr, sizeof(active_addr));

    ClientInfo *clients = calloc(MAX_CLIENTS, sizeof(ClientInfo));
    WorkspaceGroup *groups = calloc(MAX_WORKSPACES, sizeof(WorkspaceGroup));
    if (!clients || !groups) {
        free(clients);
        free(groups);
        return 1;
    }

    int client_count = parse_clients(clients, MAX_CLIENTS, active_addr);

    // Identifica monitor focado e estado atual de workspaces
    const MonitorInfo *focused_mon = (mon_count > 0) ? &mons[0] : NULL;
    for (int i = 0; i < mon_count; i++) {
        if (mons[i].focused) {
            focused_mon = &mons[i];
            break;
        }
    }

    const char *active_ws = focused_mon ? focused_mon->active_ws : "1";
    const char *open_special = focused_mon ? focused_mon->special_ws : "";

    // Normaliza geometria e ícone de cada janela relativa ao seu monitor
    for (int i = 0; i < client_count; i++) {
        ClientInfo *c = &clients[i];
        int mx = 0, my = 0, mw = 1920, mh = 1080;
        for (int m = 0; m < mon_count; m++) {
            if (mons[m].id == c->monitor_id) {
                mx = mons[m].x;
                my = mons[m].y;
                mw = mons[m].width > 0 ? mons[m].width : 1920;
                mh = mons[m].height > 0 ? mons[m].height : 1080;
                break;
            }
        }
        c->rx = clamp_d((double)(c->x - mx) / (double)mw, 0.015, 0.84);
        c->ry = clamp_d((double)(c->y - my) / (double)mh, 0.02, 0.82);
        c->rw = clamp_d((double)c->w / (double)mw, 0.16, 1.0 - c->rx - 0.015);
        c->rh = clamp_d((double)c->h / (double)mh, 0.18, 1.0 - c->ry - 0.02);

        resolve_window_icon(c->cls, c->initial_cls, c->icon, sizeof(c->icon));
    }

    // 1..3 e Magic sempre presentes
    int group_count = 0;
    const char *base_names[4] = { "1", "2", "3", "special:magic" };
    const char *base_labels[4] = { "1", "2", "3", "Magic" };
    const int base_ids[4] = { 1, 2, 3, -98 };

    for (int b = 0; b < 4; b++) {
        WorkspaceGroup *g = &groups[group_count++];
        snprintf(g->name, sizeof(g->name), "%s", base_names[b]);
        snprintf(g->label, sizeof(g->label), "%s", base_labels[b]);
        g->id = base_ids[b];
        g->is_special = (b == 3);
        g->is_magic = (b == 3);
        g->aspect = (focused_mon && focused_mon->height > 0)
            ? ((double)focused_mon->width / (double)focused_mon->height) : (16.0 / 9.0);
        if (g->is_magic) {
            g->is_active = (strcmp(open_special, "special:magic") == 0);
        } else {
            g->is_active = (open_special[0] == '\0' && strcmp(active_ws, g->name) == 0);
        }
    }

    // Adiciona outros workspaces APENAS se possuírem janelas abertas (janelas minimizadas ficam exclusivamente no Alt+Tab)
    for (int i = 0; i < client_count; i++) {
        ClientInfo *c = &clients[i];
        if (strcmp(c->ws_name, "special:minimized") == 0) {
            continue;
        }
        int found = -1;
        for (int g = 0; g < group_count; g++) {
            if (strcmp(groups[g].name, c->ws_name) == 0) {
                found = g;
                break;
            }
        }
        if (found < 0 && group_count < MAX_WORKSPACES) {
            found = group_count++;
            WorkspaceGroup *g = &groups[found];
            snprintf(g->name, sizeof(g->name), "%s", c->ws_name);
            if (strncmp(c->ws_name, "special:", 8) == 0) {
                snprintf(g->label, sizeof(g->label), "%s", c->ws_name + 8);
                g->is_special = true;
            } else {
                snprintf(g->label, sizeof(g->label), "%s", c->ws_name);
                g->is_special = false;
            }
            g->id = c->ws_id;
            g->is_magic = false;
            g->aspect = (focused_mon && focused_mon->height > 0)
                ? ((double)focused_mon->width / (double)focused_mon->height) : (16.0 / 9.0);
            g->is_active = g->is_special
                ? (strcmp(open_special, g->name) == 0)
                : (open_special[0] == '\0' && strcmp(active_ws, g->name) == 0);
        }
        if (found >= 0 && groups[found].client_count < MAX_CLIENTS) {
            groups[found].client_indices[groups[found].client_count++] = i;
        }
    }

    // Ordena workspaces extras (>= índice 4) por id ascendente
    for (int i = 4; i < group_count; i++) {
        for (int j = i + 1; j < group_count; j++) {
            if (groups[j].id < groups[i].id) {
                WorkspaceGroup tmp = groups[i];
                groups[i] = groups[j];
                groups[j] = tmp;
            }
        }
    }

    // Ordena janelas dentro de cada workspace (fundo -> topo) e aplica leve cascata em sobreposições totais
    for (int g = 0; g < group_count; g++) {
        WorkspaceGroup *wg = &groups[g];
        for (int a = 0; a < wg->client_count; a++) {
            for (int b = a + 1; b < wg->client_count; b++) {
                ClientInfo *ca = &clients[wg->client_indices[a]];
                ClientInfo *cb = &clients[wg->client_indices[b]];
                bool swap = false;
                if (ca->floating && !cb->floating) swap = true;
                else if (ca->floating == cb->floating && ca->focus_id < cb->focus_id) swap = true;
                if (swap) {
                    int tmp = wg->client_indices[a];
                    wg->client_indices[a] = wg->client_indices[b];
                    wg->client_indices[b] = tmp;
                }
            }
        }

        // Se duas janelas ocupam praticamente o mesmo espaço (ex: tela cheia/empilhadas),
        // aplica cascata suave para ambas miniaturas e ícones permanecerem visíveis e clicáveis.
        int stack_hits = 0;
        for (int a = 0; a < wg->client_count; a++) {
            ClientInfo *ca = &clients[wg->client_indices[a]];
            for (int b = 0; b < a; b++) {
                ClientInfo *cb = &clients[wg->client_indices[b]];
                if (fabs(ca->rx - cb->rx) < 0.06 &&
                    fabs(ca->ry - cb->ry) < 0.06 &&
                    fabs(ca->rw - cb->rw) < 0.08 &&
                    fabs(ca->rh - cb->rh) < 0.08) {
                    stack_hits++;
                    double shift = 0.07 * stack_hits;
                    ca->rx = clamp_d(ca->rx + shift, 0.02, 0.65);
                    ca->ry = clamp_d(ca->ry + shift, 0.03, 0.62);
                    ca->rw = clamp_d(ca->rw * 0.86, 0.24, 1.0 - ca->rx - 0.02);
                    ca->rh = clamp_d(ca->rh * 0.86, 0.26, 1.0 - ca->ry - 0.02);
                    break;
                }
            }
        }
    }

    printf("{\"activeAddress\":\"");
    json_escape_print(active_addr);
    printf("\",\"activeWorkspace\":\"");
    json_escape_print(active_ws);
    printf("\",\"openSpecial\":\"");
    json_escape_print(open_special);
    printf("\",\"totalWindows\":%d,\"workspaces\":[", client_count);

    for (int g = 0; g < group_count; g++) {
        WorkspaceGroup *wg = &groups[g];
        printf("%s{\"name\":\"", (g > 0) ? "," : "");
        json_escape_print(wg->name);
        printf("\",\"label\":\"");
        json_escape_print(wg->label);
        printf("\",\"id\":%d,\"isSpecial\":%s,\"isMagic\":%s,\"isActive\":%s,\"aspect\":%.3f,\"windows\":[",
               wg->id,
               wg->is_special ? "true" : "false",
               wg->is_magic ? "true" : "false",
               wg->is_active ? "true" : "false",
               wg->aspect);

        for (int k = 0; k < wg->client_count; k++) {
            ClientInfo *c = &clients[wg->client_indices[k]];
            printf("%s{\"address\":\"", (k > 0) ? "," : "");
            json_escape_print(c->address);
            printf("\",\"class\":\"");
            json_escape_print(c->cls);
            printf("\",\"initialClass\":\"");
            json_escape_print(c->initial_cls);
            printf("\",\"title\":\"");
            json_escape_print(c->title);
            printf("\",\"floating\":%s,\"active\":%s,\"rx\":%.4f,\"ry\":%.4f,\"rw\":%.4f,\"rh\":%.4f,\"icon\":\"",
                   c->floating ? "true" : "false",
                   c->active ? "true" : "false",
                   c->rx, c->ry, c->rw, c->rh);
            json_escape_print(c->icon);
            printf("\"}");
        }
        printf("]}");
    }
    printf("]}\n");

    free(clients);
    free(groups);
    return 0;
}

/* -------------------------------------------------------------------------
 * Subcommands: focus & focus-ws
 * ------------------------------------------------------------------------- */
static bool is_safe_token(const char *s) {
    if (!s || s[0] == '\0') return false;
    for (const char *p = s; *p; p++) {
        if (!isalnum((unsigned char)*p) && *p != ':' && *p != '-' && *p != '_') {
            return false;
        }
    }
    return true;
}

static void sync_special_workspace_for_target(const char *target_ws, const char *open_special) {
    if (strncmp(target_ws, "special:", 8) == 0) {
        if (strcmp(open_special, target_ws) != 0) {
            if (open_special[0] != '\0' && strncmp(open_special, "special:", 8) == 0 && is_safe_token(open_special + 8)) {
                char close_cmd[256];
                snprintf(close_cmd, sizeof(close_cmd), "dispatch hl.dsp.workspace.toggle_special(\"%s\")", open_special + 8);
                hypr_dispatch(close_cmd);
            }
            if (is_safe_token(target_ws + 8)) {
                char open_cmd[256];
                snprintf(open_cmd, sizeof(open_cmd), "dispatch hl.dsp.workspace.toggle_special(\"%s\")", target_ws + 8);
                hypr_dispatch(open_cmd);
            }
        }
    } else if (open_special[0] != '\0' && strncmp(open_special, "special:", 8) == 0 && is_safe_token(open_special + 8)) {
        char close_cmd[256];
        snprintf(close_cmd, sizeof(close_cmd), "dispatch hl.dsp.workspace.toggle_special(\"%s\")", open_special + 8);
        hypr_dispatch(close_cmd);
    }
}

static void get_monitor_special_for_id(const MonitorInfo *mons, int mon_count, int mon_id, char *out, size_t max_len) {
    out[0] = '\0';
    for (int i = 0; i < mon_count; i++) {
        if (mons[i].id == mon_id) {
            snprintf(out, max_len, "%s", mons[i].special_ws);
            return;
        }
    }
    for (int i = 0; i < mon_count; i++) {
        if (mons[i].focused) {
            snprintf(out, max_len, "%s", mons[i].special_ws);
            return;
        }
    }
}

/* -------------------------------------------------------------------------
 * Cache de origem de janelas minimizadas (~/.cache/quickshell/minimized_windows)
 * Guarda o espaço de trabalho original de cada janela enviada a special:minimized
 * ------------------------------------------------------------------------- */
typedef struct {
    char address[64];
    char origin_ws[64];
} MinOrigin;

static void get_minimized_cache_path(char *out, size_t max_len) {
    const char *home = getenv("HOME");
    if (!home || home[0] == '\0') home = "/tmp";
    snprintf(out, max_len, "%s/.cache/quickshell/minimized_windows", home);
}

static int load_minimized_origins(MinOrigin *out, int max_items) {
    char path[512];
    get_minimized_cache_path(path, sizeof(path));
    FILE *f = fopen(path, "r");
    if (!f) return 0;

    int count = 0;
    char line[256];
    while (count < max_items && fgets(line, sizeof(line), f)) {
        line[strcspn(line, "\r\n")] = '\0';
        char *sep = strchr(line, '|');
        if (!sep) continue;
        *sep = '\0';
        const char *addr = line;
        const char *ws = sep + 1;
        if (!is_safe_token(addr) || !is_safe_token(ws)) continue;
        snprintf(out[count].address, sizeof(out[count].address), "%.63s", addr);
        snprintf(out[count].origin_ws, sizeof(out[count].origin_ws), "%.63s", ws);
        count++;
    }
    fclose(f);
    return count;
}

static void save_minimized_origins(const MinOrigin *items, int count) {
    const char *home = getenv("HOME");
    if (!home || home[0] == '\0') return;

    char dir[512];
    snprintf(dir, sizeof(dir), "%s/.cache/quickshell", home);
    mkdir(dir, 0755);

    char path[600], tmp_path[620];
    snprintf(path, sizeof(path), "%s/minimized_windows", dir);
    snprintf(tmp_path, sizeof(tmp_path), "%s/minimized_windows.tmp", dir);

    FILE *f = fopen(tmp_path, "w");
    if (!f) return;
    for (int i = 0; i < count; i++) {
        if (items[i].address[0] != '\0' && items[i].origin_ws[0] != '\0') {
            fprintf(f, "%s|%s\n", items[i].address, items[i].origin_ws);
        }
    }
    fclose(f);
    rename(tmp_path, path);
}

static const char *find_minimized_origin(const MinOrigin *items, int count, const char *addr) {
    for (int i = 0; i < count; i++) {
        if (strcmp(items[i].address, addr) == 0) {
            return items[i].origin_ws;
        }
    }
    return "";
}

static void remove_minimized_origin(const char *addr) {
    MinOrigin items[MAX_CLIENTS];
    int count = load_minimized_origins(items, MAX_CLIENTS);
    int out_count = 0;
    bool changed = false;
    for (int i = 0; i < count; i++) {
        if (strcmp(items[i].address, addr) == 0) {
            changed = true;
            continue;
        }
        items[out_count++] = items[i];
    }
    if (changed) {
        save_minimized_origins(items, out_count);
    }
}

static int cmd_minimize_window(const char *opt_addr) {
    char target_addr[64] = {0};
    if (opt_addr && opt_addr[0] != '\0') {
        if (!is_safe_token(opt_addr)) return 1;
        snprintf(target_addr, sizeof(target_addr), "%s", opt_addr);
    } else {
        get_active_window_addr(target_addr, sizeof(target_addr));
        if (target_addr[0] == '\0' || !is_safe_token(target_addr)) return 0;
    }

    MonitorInfo mons[MAX_MONITORS];
    int mon_count = parse_monitors(mons, MAX_MONITORS);

    ClientInfo *clients = calloc(MAX_CLIENTS, sizeof(ClientInfo));
    if (!clients) return 1;
    int client_count = parse_clients(clients, MAX_CLIENTS, target_addr);

    char origin_ws[64] = {0};
    int target_mon = 0;
    bool found = false;
    bool already_minimized = false;

    for (int i = 0; i < client_count; i++) {
        if (strcmp(clients[i].address, target_addr) == 0) {
            found = true;
            target_mon = clients[i].monitor_id;
            if (strcmp(clients[i].ws_name, "special:minimized") == 0) {
                already_minimized = true;
            } else if (strncmp(clients[i].ws_name, "special:", 8) != 0) {
                snprintf(origin_ws, sizeof(origin_ws), "%s", clients[i].ws_name);
            }
            break;
        }
    }

    if (!found || already_minimized) {
        free(clients);
        return 0;
    }

    if (origin_ws[0] == '\0') {
        for (int i = 0; i < mon_count; i++) {
            if (mons[i].id == target_mon && mons[i].active_ws[0] != '\0') {
                snprintf(origin_ws, sizeof(origin_ws), "%s", mons[i].active_ws);
                break;
            }
        }
    }
    if (origin_ws[0] == '\0') {
        snprintf(origin_ws, sizeof(origin_ws), "1");
    }

    // Salva origem removendo entradas obsoletas de janelas que não existem mais
    MinOrigin items[MAX_CLIENTS];
    int count = load_minimized_origins(items, MAX_CLIENTS);
    MinOrigin next[MAX_CLIENTS];
    int next_count = 0;

    for (int i = 0; i < count; i++) {
        if (strcmp(items[i].address, target_addr) == 0) continue;
        bool still_exists = false;
        for (int c = 0; c < client_count; c++) {
            if (strcmp(clients[c].address, items[i].address) == 0
                && strcmp(clients[c].ws_name, "special:minimized") == 0) {
                still_exists = true;
                break;
            }
        }
        if (still_exists && next_count < MAX_CLIENTS - 1) {
            next[next_count++] = items[i];
        }
    }
    if (next_count < MAX_CLIENTS) {
        snprintf(next[next_count].address, sizeof(next[next_count].address), "%s", target_addr);
        snprintf(next[next_count].origin_ws, sizeof(next[next_count].origin_ws), "%s", origin_ws);
        next_count++;
    }
    save_minimized_origins(next, next_count);
    free(clients);

    char cmd[256];
    snprintf(cmd, sizeof(cmd),
             "dispatch hl.dsp.window.move({ workspace = \"special:minimized\", window = \"address:%.48s\", follow = false })",
             target_addr);
    return hypr_dispatch(cmd);
}

static int cmd_focus_window(const char *addr) {
    if (!is_safe_token(addr)) return 1;

    MonitorInfo mons[MAX_MONITORS];
    int mon_count = parse_monitors(mons, MAX_MONITORS);
    ClientInfo *clients = calloc(MAX_CLIENTS, sizeof(ClientInfo));
    if (!clients) return 1;

    int client_count = parse_clients(clients, MAX_CLIENTS, "");
    char target_ws[64] = {0};
    int target_mon = 0;

    for (int i = 0; i < client_count; i++) {
        if (strcmp(clients[i].address, addr) == 0) {
            snprintf(target_ws, sizeof(target_ws), "%s", clients[i].ws_name);
            target_mon = clients[i].monitor_id;
            break;
        }
    }
    free(clients);

    if (target_ws[0] == '\0') return 1;

    // Se a janela estiver minimizada em special:minimized, restaura APENAS ela para seu espaço de trabalho original
    if (strcmp(target_ws, "special:minimized") == 0) {
        MinOrigin items[MAX_CLIENTS];
        int mcount = load_minimized_origins(items, MAX_CLIENTS);
        const char *saved_origin = find_minimized_origin(items, mcount, addr);
        char dest_ws[64] = {0};

        if (saved_origin[0] != '\0' && strncmp(saved_origin, "special:", 8) != 0 && is_safe_token(saved_origin)) {
            snprintf(dest_ws, sizeof(dest_ws), "%s", saved_origin);
        } else {
            for (int i = 0; i < mon_count; i++) {
                if (mons[i].focused && mons[i].active_ws[0] != '\0') {
                    snprintf(dest_ws, sizeof(dest_ws), "%s", mons[i].active_ws);
                    break;
                }
            }
            if (dest_ws[0] == '\0') snprintf(dest_ws, sizeof(dest_ws), "1");
        }

        char open_special[64] = {0};
        get_monitor_special_for_id(mons, mon_count, target_mon, open_special, sizeof(open_special));
        sync_special_workspace_for_target(dest_ws, open_special);

        char move_cmd[256];
        snprintf(move_cmd, sizeof(move_cmd),
                 "dispatch hl.dsp.window.move({ workspace = \"%.48s\", window = \"address:%.48s\" })",
                 dest_ws, addr);
        hypr_dispatch(move_cmd);

        char ws_cmd[256];
        snprintf(ws_cmd, sizeof(ws_cmd), "dispatch hl.dsp.focus({ workspace = \"%.48s\" })", dest_ws);
        hypr_dispatch(ws_cmd);

        remove_minimized_origin(addr);

        char win_cmd[256];
        snprintf(win_cmd, sizeof(win_cmd), "dispatch hl.dsp.focus({ window = \"address:%.48s\" })", addr);
        return hypr_dispatch(win_cmd);
    }

    char open_special[64] = {0};
    get_monitor_special_for_id(mons, mon_count, target_mon, open_special, sizeof(open_special));
    sync_special_workspace_for_target(target_ws, open_special);

    if (strncmp(target_ws, "special:", 8) != 0 && is_safe_token(target_ws)) {
        char ws_cmd[256];
        snprintf(ws_cmd, sizeof(ws_cmd), "dispatch hl.dsp.focus({ workspace = \"%s\" })", target_ws);
        hypr_dispatch(ws_cmd);
    }

    char win_cmd[256];
    snprintf(win_cmd, sizeof(win_cmd), "dispatch hl.dsp.focus({ window = \"address:%s\" })", addr);
    return hypr_dispatch(win_cmd);
}

static int cmd_focus_ws(const char *ws_name) {
    if (!is_safe_token(ws_name)) return 1;

    MonitorInfo mons[MAX_MONITORS];
    int mon_count = parse_monitors(mons, MAX_MONITORS);
    char open_special[64] = {0};
    for (int i = 0; i < mon_count; i++) {
        if (mons[i].focused || i == 0) {
            snprintf(open_special, sizeof(open_special), "%s", mons[i].special_ws);
            if (mons[i].focused) break;
        }
    }

    sync_special_workspace_for_target(ws_name, open_special);

    if (strncmp(ws_name, "special:", 8) != 0) {
        char cmd[256];
        snprintf(cmd, sizeof(cmd), "dispatch hl.dsp.focus({ workspace = \"%s\" })", ws_name);
        return hypr_dispatch(cmd);
    }
    return 0;
}

static int cmd_move_window(const char *addr, const char *target_ws) {
    if (!is_safe_token(addr) || !is_safe_token(target_ws)) return 1;
    char cmd[256];
    snprintf(cmd, sizeof(cmd),
             "dispatch hl.dsp.window.move({ workspace = \"%.48s\", window = \"address:%.48s\", follow = false })",
             target_ws, addr);
    return hypr_dispatch(cmd);
}

static int cmd_close_window(const char *addr) {
    if (!is_safe_token(addr)) return 1;
    remove_minimized_origin(addr);
    char cmd[256];
    snprintf(cmd, sizeof(cmd),
             "dispatch hl.dsp.window.close({ window = \"address:%.48s\" })",
             addr);
    return hypr_dispatch(cmd);
}

/* -------------------------------------------------------------------------
 * Subcommand: list (lista fixa ordenada por ordem de abertura: mais antiga -> mais recente)
 * ------------------------------------------------------------------------- */
static int compare_clients_creation_order(const void *a, const void *b) {
    const ClientInfo *ca = (const ClientInfo *)a;
    const ClientInfo *cb = (const ClientInfo *)b;

    if (ca->stable_num != cb->stable_num) {
        if (ca->stable_num == 0ULL) return 1;
        if (cb->stable_num == 0ULL) return -1;
        return (ca->stable_num < cb->stable_num) ? -1 : 1;
    }

    if (ca->pid != cb->pid) {
        return (ca->pid < cb->pid) ? -1 : 1;
    }

    return strcmp(ca->address, cb->address);
}

static const char *find_monitor_name(const MonitorInfo *mons, int mon_count, int mon_id) {
    for (int i = 0; i < mon_count; i++) {
        if (mons[i].id == mon_id) {
            return mons[i].name;
        }
    }
    return "";
}

static int cmd_list(void) {
    init_desktop_map();

    MonitorInfo mons[MAX_MONITORS];
    int mon_count = parse_monitors(mons, MAX_MONITORS);

    char active_addr[64] = {0};
    get_active_window_addr(active_addr, sizeof(active_addr));

    ClientInfo *clients = calloc(MAX_CLIENTS, sizeof(ClientInfo));
    if (!clients) return 1;

    int client_count = parse_clients(clients, MAX_CLIENTS, active_addr);

    for (int i = 0; i < client_count; i++) {
        resolve_window_icon(clients[i].cls, clients[i].initial_cls, clients[i].icon, sizeof(clients[i].icon));
    }

    if (client_count > 1) {
        qsort(clients, (size_t)client_count, sizeof(ClientInfo), compare_clients_creation_order);
    }

    MinOrigin min_origins[MAX_CLIENTS];
    int min_origin_count = load_minimized_origins(min_origins, MAX_CLIENTS);

    printf("{\"activeAddress\":\"");
    json_escape_print(active_addr);
    printf("\",\"count\":%d,\"windows\":[", client_count);

    for (int i = 0; i < client_count; i++) {
        const ClientInfo *c = &clients[i];
        bool is_special = (strncmp(c->ws_name, "special:", 8) == 0);
        bool is_magic = (strcmp(c->ws_name, "special:magic") == 0);
        bool is_minimized = (strcmp(c->ws_name, "special:minimized") == 0);
        const char *orig_ws = is_minimized ? find_minimized_origin(min_origins, min_origin_count, c->address) : "";
        const char *ws_label = is_minimized ? "Minimized" : (is_magic ? "Magic" : (is_special ? c->ws_name + 8 : c->ws_name));
        const char *mon_name = find_monitor_name(mons, mon_count, c->monitor_id);

        printf("%s{\"address\":\"", (i > 0) ? "," : "");
        json_escape_print(c->address);
        printf("\",\"class\":\"");
        json_escape_print(c->cls);
        printf("\",\"initialClass\":\"");
        json_escape_print(c->initial_cls);
        printf("\",\"title\":\"");
        json_escape_print(c->title);
        printf("\",\"workspace\":\"");
        json_escape_print(c->ws_name);
        printf("\",\"workspaceLabel\":\"");
        json_escape_print(ws_label);
        printf("\",\"originWorkspace\":\"");
        json_escape_print(orig_ws);
        printf("\",\"workspaceId\":%d,\"isSpecial\":%s,\"isMagic\":%s,\"isMinimized\":%s,\"monitor\":\"",
               c->ws_id,
               is_special ? "true" : "false",
               is_magic ? "true" : "false",
               is_minimized ? "true" : "false");
        json_escape_print(mon_name);
        printf("\",\"floating\":%s,\"pinned\":%s,\"xwayland\":%s,\"fullscreen\":%d,\"pid\":%d,\"focusHistoryID\":%d,\"active\":%s,\"icon\":\"",
               c->floating ? "true" : "false",
               c->pinned ? "true" : "false",
               c->xwayland ? "true" : "false",
               c->fullscreen,
               c->pid,
               c->focus_id,
               c->active ? "true" : "false");
        json_escape_print(c->icon);
        printf("\"}");
    }

    printf("]}\n");
    free(clients);
    return 0;
}

int main(int argc, char *argv[]) {
    if (argc < 2 || strcmp(argv[1], "status") == 0) {
        return cmd_status();
    }
    if (strcmp(argv[1], "list") == 0) {
        return cmd_list();
    }
    if (strcmp(argv[1], "focus") == 0 && argc >= 3) {
        return cmd_focus_window(argv[2]);
    }
    if (strcmp(argv[1], "focus-ws") == 0 && argc >= 3) {
        return cmd_focus_ws(argv[2]);
    }
    if (strcmp(argv[1], "move") == 0 && argc >= 4) {
        return cmd_move_window(argv[2], argv[3]);
    }
    if (strcmp(argv[1], "close") == 0 && argc >= 3) {
        return cmd_close_window(argv[2]);
    }
    if (strcmp(argv[1], "minimize") == 0) {
        return cmd_minimize_window(argc >= 3 ? argv[2] : NULL);
    }
    fprintf(stderr, "Uso: qs-windows [status|list|focus <address>|focus-ws <workspace>|move <address> <workspace>|close <address>|minimize [address]]\n");
    return 1;
}
