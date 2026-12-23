#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/mman.h>
#include <dirent.h>
#include <signal.h>
#include <time.h>
#include <ctype.h>
#include <fcntl.h>
#include <stdbool.h>
#include <png.h>
#include <wayland-client.h>
#include "hyprland-toplevel-export-v1-client-protocol.h"
#include "qs-paths.h"

#define CACHE_DIR (qs_cache_dir())
#define REC_STATE_FILE (qs_cpath("recording.json"))
#define SCREENSHOT_DIR (qs_hpath("Pictures/Screenshots"))
#define RECORD_DIR (qs_hpath("Videos/Recordings"))
#define SHUTTER_SOUND "/usr/share/sounds/freedesktop/stereo/camera-shutter.oga"

/* Símbolo exigido pelo protocolo toplevel-export v2 */
const struct wl_interface zwlr_foreign_toplevel_handle_v1_interface = {
    "zwlr_foreign_toplevel_handle_v1", 3, 0, NULL, 0, NULL
};

/* -------------------------------------------------------------------------
 * Estruturas de Estado
 * ------------------------------------------------------------------------- */
typedef struct {
    int active;
    int paused;
    pid_t pid;
    time_t start_time;
    int accumulated_sec;
    int segment_count;
    char file[512];
    char geom[128];
    char type[32];
    char target_addr[64];
    char orig_ws[64];
    char headless_name[64];
    int is_headless;
    int with_audio;
} RecState;

struct toplevel_capture_state {
    struct wl_display *display;
    struct wl_registry *registry;
    struct wl_shm *shm;
    struct hyprland_toplevel_export_manager_v1 *export_mgr;
    struct hyprland_toplevel_export_frame_v1 *frame;
    uint32_t shm_format;
    uint32_t width;
    uint32_t height;
    uint32_t stride;
    int buffer_done;
    int ready;
    int failed;
    void *shm_data;
    size_t shm_size;
    struct wl_buffer *wl_buf;
};

/* -------------------------------------------------------------------------
 * Funções Utilitárias Básicas
 * ------------------------------------------------------------------------- */
static void ensure_directories(void) {
    qs_ensure_cache_dir();
    mkdir(qs_hpath("Pictures"), 0755);
    mkdir(SCREENSHOT_DIR, 0755);
    mkdir(qs_hpath("Videos"), 0755);
    mkdir(RECORD_DIR, 0755);
}

static int is_pt_br(void) {
    FILE *fp = fopen(qs_cpath("locale"), "r");
    if (!fp) return 0;
    char buf[16] = {0};
    if (fgets(buf, sizeof(buf), fp)) {
        if (strncmp(buf, "pt-BR", 5) == 0) {
            fclose(fp);
            return 1;
        }
    }
    fclose(fp);
    return 0;
}

static void send_file_notification(const char *app, const char *title, const char *body,
                                   const char *thumb_file, const char *target_file) {
    int pt = is_pt_br();
    const char *act_open = pt ? "Abrir" : "Open";
    const char *act_dir = pt ? "Mostrar na Pasta" : "Show in Folder";

    pid_t pid = fork();
    if (pid == 0) {
        // Processo filho completamente desanexado do grupo do qs-screen
        setsid();
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            close(devnull);
        }

        char script[2048];
        snprintf(script, sizeof(script),
                 "ACT=$(notify-send -a \"%s\" -i \"%s\" -h string:image-path:\"%s\" "
                 "-A default=\"%s\" -A open_dir=\"%s\" \"%s\" \"%s\"); "
                 "if [ \"$ACT\" = \"default\" ] || [ \"$ACT\" = \"open_dir\" ]; then "
                 "dolphin --select \"%s\" 2>/dev/null || xdg-open \"$(dirname \"%s\")\" 2>/dev/null; fi",
                 app, thumb_file, thumb_file,
                 act_open, act_dir, title, body,
                 target_file, target_file);

        execl("/bin/sh", "sh", "-c", script, (char *)NULL);
        _exit(0);
    }
}

static void escape_json_print(const char *s) {
    if (!s) return;
    for (const char *p = s; *p; p++) {
        if (*p == '"') printf("\\\"");
        else if (*p == '\\') printf("\\\\");
        else if (*p == '\n') printf(" ");
        else if (*p == '\r') printf(" ");
        else if (*p == '\t') printf(" ");
        else putchar(*p);
    }
}

static void extract_quoted_value(const char *key, const char *block, char *out, size_t out_size) {
    out[0] = '\0';
    char search[64];
    snprintf(search, sizeof(search), "\"%s\":", key);
    const char *p = strstr(block, search);
    if (!p) return;
    p += strlen(search);
    while (*p && (*p == ' ' || *p == '\t')) p++;
    if (*p != '"') return;
    p++;
    size_t i = 0;
    while (*p && *p != '"' && i < out_size - 1) {
        if (*p == '\\' && *(p+1)) {
            p++;
        }
        out[i++] = *p++;
    }
    out[i] = '\0';
}

static void generate_timestamp_filename(const char *prefix, const char *ext, char *out, size_t out_size) {
    time_t now = time(NULL);
    struct tm *tm_info = localtime(&now);
    char buf[64];
    strftime(buf, sizeof(buf), "%Y-%m-%d_%H-%M-%S", tm_info);
    snprintf(out, out_size, "%s_%s.%s", prefix, buf, ext);
}

static void play_sound(const char *sound_path) {
    if (access(sound_path, R_OK) == 0) {
        char cmd[256];
        snprintf(cmd, sizeof(cmd), "pw-play %s >/dev/null 2>&1 &", sound_path);
        if (system(cmd) != 0) {
            // Ignore sound error
        }
    }
}

static void close_quickshell_menus(void) {
    if (system("quickshell ipc call controlCenter close >/dev/null 2>&1") != 0) {
        // Ignore IPC exit
    }
    if (system("quickshell ipc call widgetOverlay close >/dev/null 2>&1") != 0) {
        // Ignore IPC exit
    }
    usleep(220000); // 220ms para recolhimento suave da interface
}

/* -------------------------------------------------------------------------
 * Socket UNIX do Hyprland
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

static char *hypr_query_alloc(const char *cmd) {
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

    if (write(fd, cmd, strlen(cmd)) < 0) {
        close(fd);
        return NULL;
    }

    size_t cap = 32768;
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
    return buf;
}

static int hypr_dispatch(const char *cmd) {
    char *resp = hypr_query_alloc(cmd);
    if (!resp) return -1;
    bool ok = (strstr(resp, "ok") != NULL);
    free(resp);
    return ok ? 0 : -1;
}

/* -------------------------------------------------------------------------
 * Consultas de Clientes e Workspaces Ativos
 * ------------------------------------------------------------------------- */
static void get_active_workspaces(char *out_ws, size_t max_ws, char *out_special, size_t max_sp) {
    out_ws[0] = '\0';
    out_special[0] = '\0';

    // 1. Obtém workspace normal ativo via j/activeworkspace
    char *ws_buf = hypr_query_alloc("j/activeworkspace");
    if (ws_buf) {
        extract_quoted_value("name", ws_buf, out_ws, max_ws);
        free(ws_buf);
    }

    // 2. Obtém se há specialWorkspace aberto no monitor focado
    char *mon_buf = hypr_query_alloc("j/monitors");
    if (mon_buf) {
        const char *p = mon_buf;
        while (*p) {
            if (*p == '{') {
                const char *start = p;
                const char *close = p;
                int depth = 1;
                while (*close && depth > 0) {
                    close++;
                    if (*close == '{') depth++;
                    else if (*close == '}') depth--;
                }
                if (depth == 0) {
                    char block[4096];
                    size_t blen = close - start + 1;
                    if (blen >= sizeof(block)) blen = sizeof(block) - 1;
                    strncpy(block, start, blen);
                    block[blen] = '\0';

                    if (strstr(block, "\"focused\": true")) {
                        char *sp_ptr = strstr(block, "\"specialWorkspace\":");
                        if (sp_ptr) {
                            extract_quoted_value("name", sp_ptr, out_special, max_sp);
                        }
                        break;
                    }
                    p = close + 1;
                    continue;
                }
            }
            p++;
        }
        free(mon_buf);
    }
}

static int get_client_by_address(const char *target_addr, char *out_ws, size_t ws_len, char *out_geom, size_t geom_len) {
    out_ws[0] = '\0';
    out_geom[0] = '\0';

    char *buf = hypr_query_alloc("j/clients");
    if (!buf) return 0;

    int found = 0;
    const char *p = buf;
    while (*p) {
        if (*p == '{') {
            const char *start = p;
            const char *close = p;
            int depth = 1;
            while (*close && depth > 0) {
                close++;
                if (*close == '{') depth++;
                else if (*close == '}') depth--;
            }
            if (depth == 0) {
                char block[8192];
                size_t blen = close - start + 1;
                if (blen >= sizeof(block)) blen = sizeof(block) - 1;
                strncpy(block, start, blen);
                block[blen] = '\0';

                char addr[64] = {0};
                extract_quoted_value("address", block, addr, sizeof(addr));
                if (strcmp(addr, target_addr) == 0) {
                    char *ws_ptr = strstr(block, "\"workspace\":");
                    if (ws_ptr) {
                        extract_quoted_value("name", ws_ptr, out_ws, ws_len);
                    }
                    int x = 0, y = 0, w = 0, h = 0;
                    char *at_p = strstr(block, "\"at\":");
                    char *sz_p = strstr(block, "\"size\":");
                    if (at_p) {
                        while (*at_p && *at_p != '[') at_p++;
                        if (*at_p == '[') at_p++;
                        sscanf(at_p, "%d, %d", &x, &y);
                    }
                    if (sz_p) {
                        while (*sz_p && *sz_p != '[') sz_p++;
                        if (*sz_p == '[') sz_p++;
                        sscanf(sz_p, "%d, %d", &w, &h);
                    }
                    snprintf(out_geom, geom_len, "%d,%d %dx%d", x, y, w, h);
                    found = 1;
                    break;
                }
                p = close + 1;
                continue;
            }
        }
        p++;
    }
    free(buf);
    return found;
}

/* -------------------------------------------------------------------------
 * Pipeline Headless para Gravação Isolada de Janelas de Outros Workspaces
 * ------------------------------------------------------------------------- */
static void cleanup_orphaned_headless(void);

static int create_headless_output(char *out_name, size_t max_name, char *out_ws, size_t max_ws) {
    cleanup_orphaned_headless();
    out_name[0] = '\0';
    out_ws[0] = '\0';

    char *res = hypr_query_alloc("output create headless");
    if (!res) return 0;
    free(res);

    usleep(70000); // 70ms para o compositor registrar a nova tela

    char *mons = hypr_query_alloc("j/monitors");
    if (!mons) return 0;

    int found = 0;
    const char *p = mons;
    while (*p) {
        if (*p == '{') {
            const char *start = p;
            const char *close = p;
            int depth = 1;
            while (*close && depth > 0) {
                close++;
                if (*close == '{') depth++;
                else if (*close == '}') depth--;
            }
            if (depth == 0) {
                char block[8192];
                size_t blen = close - start + 1;
                if (blen >= sizeof(block)) blen = sizeof(block) - 1;
                strncpy(block, start, blen);
                block[blen] = '\0';

                char mname[64] = {0};
                extract_quoted_value("name", block, mname, sizeof(mname));
                if (strncmp(mname, "HEADLESS-", 9) == 0) {
                    snprintf(out_name, max_name, "%s", mname);
                    char *ws_ptr = strstr(block, "\"activeWorkspace\":");
                    if (ws_ptr) {
                        extract_quoted_value("name", ws_ptr, out_ws, max_ws);
                    }
                    found = 1;
                    break;
                }
                p = close + 1;
                continue;
            }
        }
        p++;
    }
    free(mons);
    return (found && out_name[0] != '\0' && out_ws[0] != '\0');
}

static int remove_headless_output(const char *name) {
    if (!name || name[0] == '\0') return 0;
    char cmd[128];
    snprintf(cmd, sizeof(cmd), "output remove %s", name);
    char *res = hypr_query_alloc(cmd);
    if (res) free(res);
    return 1;
}

static int move_window_to_workspace(const char *addr, const char *ws_name) {
    if (!addr || addr[0] == '\0' || !ws_name || ws_name[0] == '\0') return 0;
    char cmd[256];
    snprintf(cmd, sizeof(cmd),
             "dispatch hl.dsp.window.move({ workspace = \"%s\", window = \"address:%s\" })",
             ws_name, addr);
    return (hypr_dispatch(cmd) == 0);
}

static void cleanup_orphaned_headless(void) {
    char *mons = hypr_query_alloc("j/monitors");
    if (!mons) return;

    const char *p = mons;
    while (*p) {
        if (*p == '{') {
            const char *start = p;
            const char *close = p;
            int depth = 1;
            while (*close && depth > 0) {
                close++;
                if (*close == '{') depth++;
                else if (*close == '}') depth--;
            }
            if (depth == 0) {
                char block[8192];
                size_t blen = close - start + 1;
                if (blen >= sizeof(block)) blen = sizeof(block) - 1;
                strncpy(block, start, blen);
                block[blen] = '\0';

                char mname[64] = {0};
                extract_quoted_value("name", block, mname, sizeof(mname));
                if (strncmp(mname, "HEADLESS-", 9) == 0) {
                    remove_headless_output(mname);
                }
                p = close + 1;
                continue;
            }
        }
        p++;
    }
    free(mons);
}

/* -------------------------------------------------------------------------
 * Gravação de PNG Direta via libpng (BGR0 / XRGB8888 -> PNG RGB)
 * ------------------------------------------------------------------------- */
static int save_bgr0_to_png(const char *filename, uint32_t width, uint32_t height, uint32_t stride, const uint8_t *data) {
    FILE *fp = fopen(filename, "wb");
    if (!fp) return 0;
    png_structp png = png_create_write_struct(PNG_LIBPNG_VER_STRING, NULL, NULL, NULL);
    if (!png) { fclose(fp); return 0; }
    png_infop info = png_create_info_struct(png);
    if (!info) { png_destroy_write_struct(&png, NULL); fclose(fp); return 0; }
    if (setjmp(png_jmpbuf(png))) {
        png_destroy_write_struct(&png, &info);
        fclose(fp);
        return 0;
    }
    png_init_io(png, fp);
    png_set_IHDR(png, info, width, height, 8, PNG_COLOR_TYPE_RGB,
                 PNG_INTERLACE_NONE, PNG_COMPRESSION_TYPE_DEFAULT, PNG_FILTER_TYPE_DEFAULT);
    png_write_info(png, info);
    png_bytep row = malloc(width * 3);
    if (!row) {
        png_destroy_write_struct(&png, &info);
        fclose(fp);
        return 0;
    }
    for (uint32_t y = 0; y < height; y++) {
        const uint8_t *src = data + y * stride;
        for (uint32_t x = 0; x < width; x++) {
            row[x * 3 + 0] = src[x * 4 + 2]; // R
            row[x * 3 + 1] = src[x * 4 + 1]; // G
            row[x * 3 + 2] = src[x * 4 + 0]; // B
        }
        png_write_row(png, row);
    }
    png_write_end(png, NULL);
    free(row);
    png_destroy_write_struct(&png, &info);
    fclose(fp);
    return 1;
}

/* -------------------------------------------------------------------------
 * Captura Nativa de Janela via Protocolo hyprland_toplevel_export_v1
 * (Mesmo mecanismo usado pelo xdg-desktop-portal-hyprland para OBS Studio)
 * ------------------------------------------------------------------------- */
static void toplevel_frame_handle_buffer(void *data, struct hyprland_toplevel_export_frame_v1 *frame,
                                       uint32_t format, uint32_t width, uint32_t height, uint32_t stride) {
    (void)frame;
    struct toplevel_capture_state *st = data;
    st->shm_format = format;
    st->width = width;
    st->height = height;
    st->stride = stride;
}

static void toplevel_frame_handle_damage(void *data, struct hyprland_toplevel_export_frame_v1 *frame,
                                       uint32_t x, uint32_t y, uint32_t width, uint32_t height) {
    (void)data; (void)frame; (void)x; (void)y; (void)width; (void)height;
}

static void toplevel_frame_handle_flags(void *data, struct hyprland_toplevel_export_frame_v1 *frame, uint32_t flags) {
    (void)data; (void)frame; (void)flags;
}

static void toplevel_frame_handle_ready(void *data, struct hyprland_toplevel_export_frame_v1 *frame,
                                      uint32_t tv_sec_hi, uint32_t tv_sec_lo, uint32_t tv_nsec) {
    (void)frame; (void)tv_sec_hi; (void)tv_sec_lo; (void)tv_nsec;
    struct toplevel_capture_state *st = data;
    st->ready = 1;
}

static void toplevel_frame_handle_failed(void *data, struct hyprland_toplevel_export_frame_v1 *frame) {
    (void)frame;
    struct toplevel_capture_state *st = data;
    st->failed = 1;
}

static void toplevel_frame_handle_linux_dmabuf(void *data, struct hyprland_toplevel_export_frame_v1 *frame,
                                             uint32_t format, uint32_t width, uint32_t height) {
    (void)data; (void)frame; (void)format; (void)width; (void)height;
}

static void toplevel_frame_handle_buffer_done(void *data, struct hyprland_toplevel_export_frame_v1 *frame) {
    struct toplevel_capture_state *st = data;
    st->buffer_done = 1;

    size_t size = (size_t)st->stride * st->height;
    st->shm_size = size;

    int fd = memfd_create("toplevel-shm", MFD_CLOEXEC);
    if (fd < 0 || ftruncate(fd, size) < 0) {
        st->failed = 1;
        return;
    }

    st->shm_data = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    struct wl_shm_pool *pool = wl_shm_create_pool(st->shm, fd, size);
    st->wl_buf = wl_shm_pool_create_buffer(pool, 0, st->width, st->height, st->stride, st->shm_format);
    wl_shm_pool_destroy(pool);
    close(fd);

    hyprland_toplevel_export_frame_v1_copy(frame, st->wl_buf, 1);
}

static const struct hyprland_toplevel_export_frame_v1_listener toplevel_frame_listener = {
    .buffer = toplevel_frame_handle_buffer,
    .damage = toplevel_frame_handle_damage,
    .flags = toplevel_frame_handle_flags,
    .ready = toplevel_frame_handle_ready,
    .failed = toplevel_frame_handle_failed,
    .linux_dmabuf = toplevel_frame_handle_linux_dmabuf,
    .buffer_done = toplevel_frame_handle_buffer_done,
};

static void toplevel_registry_global(void *data, struct wl_registry *registry,
                                    uint32_t id, const char *interface, uint32_t version) {
    struct toplevel_capture_state *st = data;
    if (strcmp(interface, wl_shm_interface.name) == 0) {
        st->shm = wl_registry_bind(registry, id, &wl_shm_interface, 1);
    } else if (strcmp(interface, hyprland_toplevel_export_manager_v1_interface.name) == 0) {
        st->export_mgr = wl_registry_bind(registry, id, &hyprland_toplevel_export_manager_v1_interface, version < 2 ? version : 2);
    }
}

static void toplevel_registry_global_remove(void *data, struct wl_registry *registry, uint32_t id) {
    (void)data; (void)registry; (void)id;
}

static const struct wl_registry_listener toplevel_registry_listener = {
    .global = toplevel_registry_global,
    .global_remove = toplevel_registry_global_remove,
};

static int capture_window_toplevel_png(uint64_t addr, const char *filepath) {
    uint32_t handle = (uint32_t)addr;
    struct toplevel_capture_state st = {0};

    st.display = wl_display_connect(NULL);
    if (!st.display) return 0;

    st.registry = wl_display_get_registry(st.display);
    wl_registry_add_listener(st.registry, &toplevel_registry_listener, &st);
    wl_display_roundtrip(st.display);

    if (!st.shm || !st.export_mgr) {
        if (st.shm) wl_shm_destroy(st.shm);
        if (st.export_mgr) hyprland_toplevel_export_manager_v1_destroy(st.export_mgr);
        wl_registry_destroy(st.registry);
        wl_display_disconnect(st.display);
        return 0;
    }

    st.frame = hyprland_toplevel_export_manager_v1_capture_toplevel(st.export_mgr, 0, handle);
    hyprland_toplevel_export_frame_v1_add_listener(st.frame, &toplevel_frame_listener, &st);

    int loops = 0;
    while (!st.ready && !st.failed && loops < 160) {
        if (wl_display_dispatch(st.display) < 0) break;
        loops++;
    }

    int success = 0;
    if (st.ready && st.shm_data && st.width > 0 && st.height > 0) {
        success = save_bgr0_to_png(filepath, st.width, st.height, st.stride, (const uint8_t *)st.shm_data);
    }

    if (st.frame) hyprland_toplevel_export_frame_v1_destroy(st.frame);
    if (st.wl_buf) wl_buffer_destroy(st.wl_buf);
    if (st.shm_data) munmap(st.shm_data, st.shm_size);
    hyprland_toplevel_export_manager_v1_destroy(st.export_mgr);
    wl_shm_destroy(st.shm);
    wl_registry_destroy(st.registry);
    wl_display_disconnect(st.display);
    return success;
}

/* -------------------------------------------------------------------------
 * Verificação de Programas / Dependências
 * ------------------------------------------------------------------------- */
static int check_cmd(const char *name) {
    char check_cmd[128];
    snprintf(check_cmd, sizeof(check_cmd), "which %s >/dev/null 2>&1", name);
    return (system(check_cmd) == 0);
}

static void print_check_json(void) {
    int has_grim = check_cmd("grim");
    int has_slurp = check_cmd("slurp");
    int has_wf = check_cmd("wf-recorder");
    int has_clip = check_cmd("wl-copy");

    // Para screenshots de janela, agora usamos captura nativa hyprland-toplevel-export
    int all_ready = has_grim && has_slurp && has_wf && has_clip;
    int shot_ready = has_clip; // captura nativa não depende do grim
    int rec_ready = has_wf;

    printf("{\"ready\":%s,\"screenshotReady\":%s,\"recordReady\":%s,\"grim\":%s,\"slurp\":%s,\"wf_recorder\":%s,\"wl_copy\":%s,\"missing\":[",
           all_ready ? "true" : "false",
           shot_ready ? "true" : "false",
           rec_ready ? "true" : "false",
           has_grim ? "true" : "false",
           has_slurp ? "true" : "false",
           has_wf ? "true" : "false",
           has_clip ? "true" : "false");

    int first = 1;
    if (!has_grim) { printf("%s\"grim\"", first ? "" : ","); first = 0; }
    if (!has_slurp) { printf("%s\"slurp\"", first ? "" : ","); first = 0; }
    if (!has_wf) { printf("%s\"wf-recorder\"", first ? "" : ","); first = 0; }
    if (!has_clip) { printf("%s\"wl-clipboard\"", first ? "" : ","); first = 0; }
    printf("]}\n");
}

/* -------------------------------------------------------------------------
 * Listagem de Janelas Abertas
 * ------------------------------------------------------------------------- */
static void print_windows_json(void) {
    char *buf = hypr_query_alloc("j/clients");
    if (!buf) {
        printf("[]\n");
        return;
    }

    printf("[");
    int first = 1;
    const char *p = buf;
    while (*p) {
        if (*p == '{') {
            const char *start = p;
            const char *close = p;
            int depth = 1;
            while (*close && depth > 0) {
                close++;
                if (*close == '{') depth++;
                else if (*close == '}') depth--;
            }
            if (depth == 0) {
                char block[8192];
                size_t blen = close - start + 1;
                if (blen >= sizeof(block)) blen = sizeof(block) - 1;
                strncpy(block, start, blen);
                block[blen] = '\0';

                if (strstr(block, "\"mapped\": true") && !strstr(block, "\"hidden\": true")) {
                    char *at_p = strstr(block, "\"at\":");
                    char *sz_p = strstr(block, "\"size\":");

                    int x = 0, y = 0, w = 0, h = 0;
                    if (at_p) {
                        while (*at_p && *at_p != '[') at_p++;
                        if (*at_p == '[') at_p++;
                        sscanf(at_p, "%d, %d", &x, &y);
                    }
                    if (sz_p) {
                        while (*sz_p && *sz_p != '[') sz_p++;
                        if (*sz_p == '[') sz_p++;
                        sscanf(sz_p, "%d, %d", &w, &h);
                    }

                    char addr[64] = {0};
                    char cls[128] = {0};
                    char title[256] = {0};
                    char ws_name[64] = {0};

                    extract_quoted_value("address", block, addr, sizeof(addr));
                    extract_quoted_value("class", block, cls, sizeof(cls));
                    extract_quoted_value("title", block, title, sizeof(title));

                    char *ws_ptr = strstr(block, "\"workspace\":");
                    if (ws_ptr) {
                        extract_quoted_value("name", ws_ptr, ws_name, sizeof(ws_name));
                    }

                    if (w > 20 && h > 20 && cls[0] != '\0' && addr[0] != '\0') {
                        if (!first) printf(",");
                        first = 0;
                        printf("{\"address\":\"");
                        escape_json_print(addr);
                        printf("\",\"class\":\"");
                        escape_json_print(cls);
                        printf("\",\"title\":\"");
                        escape_json_print(title);
                        printf("\",\"workspace\":\"");
                        escape_json_print(ws_name);
                        printf("\",\"geom\":\"%d,%d %dx%d\"}", x, y, w, h);
                    }
                }
                p = close + 1;
                continue;
            }
        }
        p++;
    }
    printf("]\n");
    free(buf);
}

/* -------------------------------------------------------------------------
 * Slurp Interativo
 * ------------------------------------------------------------------------- */
static int get_window_boxes(char *out_boxes, size_t max_size) {
    out_boxes[0] = '\0';
    char *buf = hypr_query_alloc("j/clients");
    if (!buf) return 0;

    size_t out_len = 0;
    char *p = buf;
    while ((p = strstr(p, "\"at\":")) != NULL) {
        p += 5;
        while (*p && (*p == ' ' || *p == '[')) p++;
        int x = 0, y = 0, w = 0, h = 0;
        if (sscanf(p, "%d, %d", &x, &y) == 2) {
            char *size_ptr = strstr(p, "\"size\":");
            if (size_ptr && size_ptr - p < 400) {
                size_ptr += 7;
                while (*size_ptr && (*size_ptr == ' ' || *size_ptr == '[')) size_ptr++;
                if (sscanf(size_ptr, "%d, %d", &w, &h) == 2 && w > 20 && h > 20) {
                    char line[64];
                    int n = snprintf(line, sizeof(line), "%d,%d %dx%d\n", x, y, w, h);
                    if (n > 0 && out_len + (size_t)n < max_size - 1) {
                        memcpy(out_boxes + out_len, line, (size_t)n);
                        out_len += (size_t)n;
                        out_boxes[out_len] = '\0';
                    }
                }
            }
        }
    }
    free(buf);
    return (out_len > 0);
}

static int run_slurp_with_boxes(const char *boxes, char *geom, size_t geom_size) {
    int in_pipe[2];
    int out_pipe[2];
    if (pipe(in_pipe) != 0 || pipe(out_pipe) != 0) return 0;

    pid_t pid = fork();
    if (pid == 0) {
        close(in_pipe[1]);
        close(out_pipe[0]);
        dup2(in_pipe[0], STDIN_FILENO);
        dup2(out_pipe[1], STDOUT_FILENO);
        close(in_pipe[0]);
        close(out_pipe[1]);

        execlp("slurp", "slurp", "-f", "%x,%y %wx%h", NULL);
        _exit(1);
    }

    close(in_pipe[0]);
    close(out_pipe[1]);

    if (boxes && *boxes) {
        ssize_t written = write(in_pipe[1], boxes, strlen(boxes));
        (void)written;
    }
    close(in_pipe[1]);

    char buf[128] = {0};
    ssize_t n = read(out_pipe[0], buf, sizeof(buf) - 1);
    close(out_pipe[0]);

    int status = 0;
    waitpid(pid, &status, 0);

    if (WIFEXITED(status) && WEXITSTATUS(status) == 0 && n > 0) {
        buf[n] = '\0';
        size_t l = strlen(buf);
        while (l > 0 && (buf[l - 1] == '\n' || buf[l - 1] == '\r' || buf[l - 1] == ' ')) {
            buf[l - 1] = '\0';
            l--;
        }
        if (l > 0) {
            snprintf(geom, geom_size, "%s", buf);
            return 1;
        }
    }
    return 0;
}

static int run_slurp_for_window(char *geom, size_t geom_size) {
    char boxes[4096] = {0};
    if (get_window_boxes(boxes, sizeof(boxes)) && boxes[0] != '\0') {
        if (run_slurp_with_boxes(boxes, geom, geom_size)) {
            return 1;
        }
    }

    FILE *fp = popen("slurp -f \"%x,%y %wx%h\" 2>/dev/null", "r");
    if (!fp) return 0;

    geom[0] = '\0';
    if (fgets(geom, geom_size, fp)) {
        size_t l = strlen(geom);
        while (l > 0 && (geom[l - 1] == '\n' || geom[l - 1] == '\r' || geom[l - 1] == ' ')) {
            geom[l - 1] = '\0';
            l--;
        }
    }
    int status = pclose(fp);
    return (status == 0 && geom[0] != '\0');
}

static int run_slurp_for_area(char *geom, size_t geom_size) {
    FILE *fp = popen("slurp 2>/dev/null", "r");
    if (!fp) return 0;

    geom[0] = '\0';
    if (fgets(geom, geom_size, fp)) {
        size_t l = strlen(geom);
        while (l > 0 && (geom[l - 1] == '\n' || geom[l - 1] == '\r' || geom[l - 1] == ' ')) {
            geom[l - 1] = '\0';
            l--;
        }
    }
    int status = pclose(fp);
    return (status == 0 && geom[0] != '\0');
}

/* -------------------------------------------------------------------------
 * 1. CAPTURA DE TELA (SCREENSHOT)
 * ------------------------------------------------------------------------- */
static int do_screenshot(const char *type, const char *target_param, int delay_sec) {
    ensure_directories();

    char filename[128];
    generate_timestamp_filename("Screenshot", "png", filename, sizeof(filename));

    char filepath[512];
    snprintf(filepath, sizeof(filepath), "%s/%s", SCREENSHOT_DIR, filename);

    close_quickshell_menus();

    if (delay_sec > 0) {
        sleep(delay_sec);
    }

    // Caso 1: Captura de janela específica via endereço (0x...)
    // Utiliza o protocolo nativo hyprland_toplevel_export_v1 (mesmo do OBS)
    if (target_param && strncmp(target_param, "0x", 2) == 0) {
        uint64_t addr = strtoull(target_param, NULL, 16);
        if (capture_window_toplevel_png(addr, filepath)) {
            // Sucesso instantâneo sem mover janelas nem criar telas
            char clip_cmd[1024];
            snprintf(clip_cmd, sizeof(clip_cmd), "wl-copy < \"%s\" 2>/dev/null", filepath);
            if (system(clip_cmd) != 0) {}

            play_sound(SHUTTER_SOUND);

            int pt = is_pt_br();
            const char *title = pt ? "Captura de Tela" : "Screenshot";
            char body[512];
            snprintf(body, sizeof(body), pt
                ? "Salva em Imagens/Screenshots e copiada para a área de transferência"
                : "Saved in Pictures/Screenshots and copied to clipboard");

            send_file_notification("Screenshot", title, body, filepath, filepath);

            printf("{\"success\":true,\"type\":\"%s\",\"file\":\"", type);
            escape_json_print(filepath);
            printf("\"}\n");
            return 0;
        }
    }

    // Caso 2: Tela Cheia, Área ou Seleção Interativa por Clique
    char geom[128] = {0};
    if (target_param && (strchr(target_param, ',') || strchr(target_param, 'x'))) {
        snprintf(geom, sizeof(geom), "%s", target_param);
    } else if (strcmp(type, "window") == 0) {
        if (!run_slurp_for_window(geom, sizeof(geom))) {
            printf("{\"success\":false,\"cancelled\":true}\n");
            return 0;
        }
    } else if (strcmp(type, "area") == 0) {
        if (!run_slurp_for_area(geom, sizeof(geom))) {
            printf("{\"success\":false,\"cancelled\":true}\n");
            return 0;
        }
    }

    char grim_cmd[1024];
    if (geom[0] != '\0') {
        snprintf(grim_cmd, sizeof(grim_cmd), "grim -g \"%s\" \"%s\"", geom, filepath);
    } else {
        snprintf(grim_cmd, sizeof(grim_cmd), "grim \"%s\"", filepath);
    }

    int res = system(grim_cmd);
    if (res != 0 || access(filepath, R_OK) != 0) {
        printf("{\"success\":false,\"error\":\"capture_failed\"}\n");
        return 1;
    }

    char clip_cmd[1024];
    snprintf(clip_cmd, sizeof(clip_cmd), "wl-copy < \"%s\" 2>/dev/null", filepath);
    if (system(clip_cmd) != 0) {}

    play_sound(SHUTTER_SOUND);

    int pt = is_pt_br();
    const char *title = pt ? "Captura de Tela" : "Screenshot";
    char body[512];
    snprintf(body, sizeof(body), pt
        ? "Salva em Imagens/Screenshots e copiada para a área de transferência"
        : "Saved in Pictures/Screenshots and copied to clipboard");

    send_file_notification("Screenshot", title, body, filepath, filepath);

    printf("{\"success\":true,\"type\":\"%s\",\"file\":\"", type);
    escape_json_print(filepath);
    printf("\"}\n");
    return 0;
}

/* -------------------------------------------------------------------------
 * 2. GRAVAÇÃO DE TELA (SCREEN RECORDING)
 * ------------------------------------------------------------------------- */
static int load_rec_state(RecState *state) {
    memset(state, 0, sizeof(RecState));
    FILE *fp = fopen(REC_STATE_FILE, "r");
    if (!fp) return 0;

    char buf[4096];
    size_t n = fread(buf, 1, sizeof(buf) - 1, fp);
    buf[n] = '\0';
    fclose(fp);

    char *p;
    if ((p = strstr(buf, "\"paused\":")) != NULL) {
        state->paused = strncmp(p + 9, "true", 4) == 0;
    }
    if ((p = strstr(buf, "\"pid\":")) != NULL) {
        state->pid = atoi(p + 6);
    }
    if ((p = strstr(buf, "\"start\":")) != NULL) {
        state->start_time = atol(p + 8);
    }
    if ((p = strstr(buf, "\"accumulated\":")) != NULL) {
        state->accumulated_sec = atoi(p + 14);
    }
    if ((p = strstr(buf, "\"segments\":")) != NULL) {
        state->segment_count = atoi(p + 11);
    }
    if ((p = strstr(buf, "\"audio\":")) != NULL) {
        state->with_audio = strncmp(p + 8, "true", 4) == 0;
    }
    if ((p = strstr(buf, "\"is_headless\":")) != NULL) {
        state->is_headless = strncmp(p + 14, "true", 4) == 0;
    }
    extract_quoted_value("type", buf, state->type, sizeof(state->type));
    extract_quoted_value("target", buf, state->target_addr, sizeof(state->target_addr));
    extract_quoted_value("orig_ws", buf, state->orig_ws, sizeof(state->orig_ws));
    extract_quoted_value("headless", buf, state->headless_name, sizeof(state->headless_name));
    extract_quoted_value("geom", buf, state->geom, sizeof(state->geom));
    extract_quoted_value("file", buf, state->file, sizeof(state->file));

    // Se estiver em pausa, o processo wf-recorder está encerrado aguardando retomada
    if (state->paused) {
        state->active = 1;
        return 1;
    }

    // Se estiver em gravação ativa, o processo precisa estar em execução
    if (state->pid > 0 && kill(state->pid, 0) == 0) {
        state->active = 1;
        return 1;
    }

    // Processo morreu de forma inesperada (limpeza de resíduos)
    if (state->is_headless) {
        if (state->target_addr[0] && state->orig_ws[0]) {
            move_window_to_workspace(state->target_addr, state->orig_ws);
        }
        if (state->headless_name[0]) {
            remove_headless_output(state->headless_name);
        }
    }
    unlink(REC_STATE_FILE);
    memset(state, 0, sizeof(RecState));
    return 0;
}

static void save_rec_state(const RecState *state) {
    ensure_directories();
    FILE *fp = fopen(REC_STATE_FILE, "w");
    if (!fp) return;
    fprintf(fp, "{\"active\":%s,\"paused\":%s,\"pid\":%d,\"start\":%ld,\"accumulated\":%d,\"segments\":%d,\"audio\":%s,\"is_headless\":%s,\"type\":\"%s\",\"target\":\"%s\",\"orig_ws\":\"%s\",\"headless\":\"%s\",\"geom\":\"%s\",\"file\":\"",
            state->active ? "true" : "false",
            state->paused ? "true" : "false",
            state->pid, (long)state->start_time,
            state->accumulated_sec,
            state->segment_count,
            state->with_audio ? "true" : "false",
            state->is_headless ? "true" : "false",
            state->type,
            state->target_addr,
            state->orig_ws,
            state->headless_name,
            state->geom);
    for (const char *p = state->file; *p; p++) {
        if (*p == '"' || *p == '\\') fputc('\\', fp);
        fputc(*p, fp);
    }
    fprintf(fp, "\"}\n");
    fclose(fp);
}

static void print_rec_status_json(void) {
    RecState st;
    if (load_rec_state(&st) && st.active) {
        int duration = st.accumulated_sec;
        if (!st.paused) {
            time_t now = time(NULL);
            int cur = (int)(now - st.start_time);
            if (cur > 0) duration += cur;
        }
        int mins = duration / 60;
        int secs = duration % 60;
        printf("{\"recording\":true,\"paused\":%s,\"pid\":%d,\"duration\":%d,\"formatted\":\"%02d:%02d\",\"type\":\"%s\",\"target\":\"%s\",\"audio\":%s,\"file\":\"",
               st.paused ? "true" : "false",
               st.pid, duration, mins, secs, st.type, st.target_addr, st.with_audio ? "true" : "false");
        escape_json_print(st.file);
        printf("\"}\n");
    } else {
        printf("{\"recording\":false,\"paused\":false,\"duration\":0,\"formatted\":\"00:00\"}\n");
    }
}

static void cleanup_combined_audio_sink(void) {
    if (system("for mod in $(pactl list modules short 2>/dev/null | grep qs_screen_rec | cut -f1); do pactl unload-module \"$mod\" 2>/dev/null; done") != 0) {}
}

static int setup_combined_audio_sink(void) {
    cleanup_combined_audio_sink();

    // 1. Cria o sink nulo dedicado para gravação mista (microfone + sons do sistema)
    if (system("pactl load-module module-null-sink sink_name=qs_screen_rec sink_properties=device.description=QSScreenRecSink >/dev/null 2>&1") != 0) {
        return 0;
    }

    // 2. Loopback do microfone (default-source)
    if (system("DEF_SRC=$(pactl get-default-source 2>/dev/null); [ -n \"$DEF_SRC\" ] && pactl load-module module-loopback source=\"$DEF_SRC\" sink=qs_screen_rec latency_msec=20 >/dev/null 2>&1") != 0) {}

    // 3. Loopback dos sons do sistema/jogos/música (monitor do default-sink)
    if (system("DEF_SINK=$(pactl get-default-sink 2>/dev/null); [ -n \"$DEF_SINK\" ] && pactl load-module module-loopback source=\"${DEF_SINK}.monitor\" sink=qs_screen_rec latency_msec=20 >/dev/null 2>&1") != 0) {}

    // 4. Confirma existência do monitor de gravação combinado
    FILE *fp = popen("pactl list sources short 2>/dev/null | grep -q qs_screen_rec.monitor && echo 1 || echo 0", "r");
    if (!fp) return 0;
    char res[16] = {0};
    if (fgets(res, sizeof(res), fp) != NULL) {
        pclose(fp);
        return (res[0] == '1');
    }
    pclose(fp);
    return 0;
}

static pid_t launch_wf_recorder(const char *filepath, int with_audio, int is_headless, const char *h_name, const char *geom) {
    int has_combined = 0;
    if (with_audio) {
        FILE *fp = popen("pactl list sources short 2>/dev/null | grep -q qs_screen_rec.monitor && echo 1 || echo 0", "r");
        if (fp) {
            char res[16] = {0};
            if (fgets(res, sizeof(res), fp) != NULL && res[0] == '1') {
                has_combined = 1;
            }
            pclose(fp);
        }
    }

    pid_t pid = fork();
    if (pid == 0) {
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            close(devnull);
        }
        setsid();

        char *args[18];
        int idx = 0;
        args[idx++] = "wf-recorder";
        if (with_audio) {
            if (has_combined) {
                args[idx++] = "--audio=qs_screen_rec.monitor";
            } else {
                args[idx++] = "-a";
            }
        }
        if (is_headless) {
            args[idx++] = "-o";
            args[idx++] = (char*)h_name;
            args[idx++] = "-D"; // Gravação contínua no monitor virtual
        } else if (geom && geom[0] != '\0') {
            args[idx++] = "-g";
            args[idx++] = (char*)geom;
        }
        args[idx++] = "-f";
        args[idx++] = (char*)filepath;
        args[idx] = NULL;

        execvp("wf-recorder", args);
        _exit(1);
    }
    return pid;
}

static int start_recording(const char *type, const char *target_param, int with_audio) {
    RecState st;
    if (load_rec_state(&st) && st.active) {
        printf("{\"success\":false,\"error\":\"already_recording\"}\n");
        return 1;
    }

    ensure_directories();

    char seg_dir[256];
    snprintf(seg_dir, sizeof(seg_dir), "%s/rec_segments", CACHE_DIR);
    char prep_cmd[1024];
    snprintf(prep_cmd, sizeof(prep_cmd), "rm -rf \"%s\" && mkdir -p \"%s\"", seg_dir, seg_dir);
    if (system(prep_cmd) != 0) {}

    char filename[128];
    generate_timestamp_filename("Recording", "mp4", filename, sizeof(filename));

    char filepath[512];
    snprintf(filepath, sizeof(filepath), "%s/%s", RECORD_DIR, filename);

    close_quickshell_menus();

    char geom[128] = {0};
    char active_ws[64] = {0};
    char special_ws[64] = {0};
    char target_ws[64] = {0};

    int is_headless_record = 0;
    char h_name[64] = {0};
    char h_ws[64] = {0};

    if (target_param && strncmp(target_param, "0x", 2) == 0) {
        // Alvo é um endereço de janela (ex: 0x55cf381b5fc0)
        get_active_workspaces(active_ws, sizeof(active_ws), special_ws, sizeof(special_ws));
        if (get_client_by_address(target_param, target_ws, sizeof(target_ws), geom, sizeof(geom))) {
            bool is_on_another_ws = (target_ws[0] != '\0' && strcmp(target_ws, active_ws) != 0);
            bool is_special_open = (special_ws[0] != '\0');
            bool is_target_special = (strncmp(target_ws, "special:", 8) == 0);

            if (is_on_another_ws || is_target_special || (is_special_open && !is_target_special)) {
                if (create_headless_output(h_name, sizeof(h_name), h_ws, sizeof(h_ws))) {
                    is_headless_record = 1;
                    move_window_to_workspace(target_param, h_ws);
                    usleep(80000);
                }
            }
        }
    } else if (target_param && (strchr(target_param, ',') || strchr(target_param, 'x'))) {
        snprintf(geom, sizeof(geom), "%s", target_param);
    } else if (strcmp(type, "window") == 0) {
        if (!run_slurp_for_window(geom, sizeof(geom))) {
            printf("{\"success\":false,\"cancelled\":true}\n");
            return 0;
        }
    } else if (strcmp(type, "area") == 0) {
        if (!run_slurp_for_area(geom, sizeof(geom))) {
            printf("{\"success\":false,\"cancelled\":true}\n");
            return 0;
        }
    }

    if (with_audio) {
        setup_combined_audio_sink();
    }

    char first_seg[512];
    snprintf(first_seg, sizeof(first_seg), "%s/seg_0001.mp4", seg_dir);

    pid_t pid = launch_wf_recorder(first_seg, with_audio, is_headless_record, h_name, geom);
    if (pid <= 0) {
        if (with_audio) {
            cleanup_combined_audio_sink();
        }
        if (is_headless_record) {
            move_window_to_workspace(target_param, target_ws);
            remove_headless_output(h_name);
        }
        printf("{\"success\":false,\"error\":\"fork_failed\"}\n");
        return 1;
    }

    memset(&st, 0, sizeof(st));
    st.active = 1;
    st.paused = 0;
    st.pid = pid;
    st.start_time = time(NULL);
    st.accumulated_sec = 0;
    st.segment_count = 1;
    snprintf(st.file, sizeof(st.file), "%s", filepath);
    snprintf(st.type, sizeof(st.type), "%s", type);
    snprintf(st.geom, sizeof(st.geom), "%s", geom);
    if (target_param && strncmp(target_param, "0x", 2) == 0) {
        snprintf(st.target_addr, sizeof(st.target_addr), "%s", target_param);
    }
    st.is_headless = is_headless_record;
    if (is_headless_record) {
        snprintf(st.headless_name, sizeof(st.headless_name), "%s", h_name);
        snprintf(st.orig_ws, sizeof(st.orig_ws), "%s", target_ws);
    }
    st.with_audio = with_audio;
    save_rec_state(&st);

    int pt = is_pt_br();
    const char *title = pt ? "Gravação de Tela" : "Screen Recording";
    const char *body = pt
        ? (strcmp(type, "window") == 0 ? "Gravação de janela iniciada" : "Gravação de tela inteira iniciada")
        : (strcmp(type, "window") == 0 ? "Window recording started" : "Full screen recording started");

    char notif_cmd[1024];
    snprintf(notif_cmd, sizeof(notif_cmd),
             "notify-send -a \"ScreenRecord\" -i \"media-record\" \"%s\" \"%s\" >/dev/null 2>&1 &",
             title, body);
    if (system(notif_cmd) != 0) {}

    printf("{\"success\":true,\"recording\":true,\"pid\":%d,\"file\":\"", pid);
    escape_json_print(filepath);
    printf("\"}\n");
    return 0;
}

static int pause_recording(void) {
    RecState st;
    if (!load_rec_state(&st) || !st.active) {
        printf("{\"success\":false,\"error\":\"not_recording\"}\n");
        return 1;
    }
    if (st.paused) {
        printf("{\"success\":true,\"already_paused\":true,\"duration\":%d}\n", st.accumulated_sec);
        return 0;
    }

    if (st.pid > 0) {
        kill(st.pid, SIGINT);
        int alive = 1;
        for (int i = 0; i < 30; i++) {
            usleep(100000); // 100ms
            if (kill(st.pid, 0) != 0) {
                alive = 0;
                break;
            }
        }
        if (alive) {
            kill(st.pid, SIGTERM);
            usleep(50000);
            if (kill(st.pid, 0) == 0) {
                kill(st.pid, SIGKILL);
            }
        }
    }

    time_t now = time(NULL);
    int cur = (int)(now - st.start_time);
    if (cur > 0) st.accumulated_sec += cur;

    st.paused = 1;
    st.pid = 0;
    save_rec_state(&st);

    int pt = is_pt_br();
    const char *title = pt ? "Gravação Pausada" : "Recording Paused";
    const char *body = pt
        ? "Gravação em pausa. Clique em Continuar para retomar."
        : "Recording paused. Click Resume to continue.";

    char notif_cmd[1024];
    snprintf(notif_cmd, sizeof(notif_cmd),
             "notify-send -a \"ScreenRecord\" -i \"media-playback-pause\" \"%s\" \"%s\" >/dev/null 2>&1 &",
             title, body);
    if (system(notif_cmd) != 0) {}

    int mins = st.accumulated_sec / 60;
    int secs = st.accumulated_sec % 60;
    printf("{\"success\":true,\"paused\":true,\"duration\":%d,\"formatted\":\"%02d:%02d\"}\n",
           st.accumulated_sec, mins, secs);
    return 0;
}

static int resume_recording(void) {
    RecState st;
    if (!load_rec_state(&st) || !st.active) {
        printf("{\"success\":false,\"error\":\"not_recording\"}\n");
        return 1;
    }
    if (!st.paused) {
        time_t now = time(NULL);
        int duration = st.accumulated_sec + (int)(now - st.start_time);
        int mins = duration / 60;
        int secs = duration % 60;
        printf("{\"success\":true,\"already_running\":true,\"duration\":%d,\"formatted\":\"%02d:%02d\"}\n",
               duration, mins, secs);
        return 0;
    }

    if (st.with_audio) {
        FILE *fp = popen("pactl list sources short 2>/dev/null | grep -q qs_screen_rec.monitor && echo 1 || echo 0", "r");
        int has_sink = 0;
        if (fp) {
            char res[16] = {0};
            if (fgets(res, sizeof(res), fp) != NULL && res[0] == '1') has_sink = 1;
            pclose(fp);
        }
        if (!has_sink) {
            setup_combined_audio_sink();
        }
    }

    st.segment_count++;
    char seg_file[512];
    snprintf(seg_file, sizeof(seg_file), "%s/rec_segments/seg_%04d.mp4", CACHE_DIR, st.segment_count);

    pid_t pid = launch_wf_recorder(seg_file, st.with_audio, st.is_headless, st.headless_name, st.geom);
    if (pid <= 0) {
        printf("{\"success\":false,\"error\":\"fork_failed\"}\n");
        return 1;
    }

    st.pid = pid;
    st.start_time = time(NULL);
    st.paused = 0;
    save_rec_state(&st);

    int pt = is_pt_br();
    const char *title = pt ? "Gravação Retomada" : "Recording Resumed";
    const char *body = pt
        ? "Gravando novamente no mesmo arquivo de vídeo..."
        : "Recording resumed in the same video file...";

    char notif_cmd[1024];
    snprintf(notif_cmd, sizeof(notif_cmd),
             "notify-send -a \"ScreenRecord\" -i \"media-record\" \"%s\" \"%s\" >/dev/null 2>&1 &",
             title, body);
    if (system(notif_cmd) != 0) {}

    printf("{\"success\":true,\"resumed\":true,\"recording\":true,\"pid\":%d}\n", pid);
    return 0;
}

static int stop_recording(void) {
    RecState st;
    if (!load_rec_state(&st) || !st.active) {
        if (system("killall -INT wf-recorder 2>/dev/null") != 0) {}
        cleanup_combined_audio_sink();
        unlink(REC_STATE_FILE);
        cleanup_orphaned_headless();
        printf("{\"success\":true,\"stopped\":true,\"warning\":\"no_saved_state\"}\n");
        return 0;
    }

    if (!st.paused && st.pid > 0) {
        kill(st.pid, SIGINT);
        int alive = 1;
        for (int i = 0; i < 30; i++) {
            usleep(100000); // 100ms
            if (kill(st.pid, 0) != 0) {
                alive = 0;
                break;
            }
        }
        if (alive) {
            kill(st.pid, SIGTERM);
            usleep(50000);
            if (kill(st.pid, 0) == 0) {
                kill(st.pid, SIGKILL);
            }
        }
        time_t now = time(NULL);
        int cur = (int)(now - st.start_time);
        if (cur > 0) st.accumulated_sec += cur;
    }

    if (st.is_headless) {
        if (st.target_addr[0] && st.orig_ws[0]) {
            move_window_to_workspace(st.target_addr, st.orig_ws);
            usleep(30000);
        }
        if (st.headless_name[0]) {
            remove_headless_output(st.headless_name);
        }
    }

    // Unificação dos segmentos de vídeo gravados
    char seg_dir[256];
    snprintf(seg_dir, sizeof(seg_dir), "%s/rec_segments", CACHE_DIR);

    if (st.segment_count <= 1) {
        char seg_file[512];
        snprintf(seg_file, sizeof(seg_file), "%s/seg_0001.mp4", seg_dir);
        if (rename(seg_file, st.file) != 0) {
            char cp_cmd[1200];
            snprintf(cp_cmd, sizeof(cp_cmd), "cp -f \"%s\" \"%s\" 2>/dev/null", seg_file, st.file);
            if (system(cp_cmd) != 0) {}
        }
    } else {
        char concat_path[512];
        snprintf(concat_path, sizeof(concat_path), "%s/concat.txt", seg_dir);
        FILE *fconcat = fopen(concat_path, "w");
        if (fconcat) {
            for (int i = 1; i <= st.segment_count; i++) {
                fprintf(fconcat, "file '%s/seg_%04d.mp4'\n", seg_dir, i);
            }
            fclose(fconcat);

            char merge_cmd[1400];
            snprintf(merge_cmd, sizeof(merge_cmd),
                     "ffmpeg -y -f concat -safe 0 -i \"%s\" -c copy \"%s\" >/dev/null 2>&1",
                     concat_path, st.file);
            if (system(merge_cmd) != 0) {}
        }
    }

    char clean_cmd[600];
    snprintf(clean_cmd, sizeof(clean_cmd), "rm -rf \"%s\"", seg_dir);
    if (system(clean_cmd) != 0) {}

    cleanup_combined_audio_sink();
    unlink(REC_STATE_FILE);

    int pt = is_pt_br();
    const char *title = pt ? "Gravação Finalizada" : "Recording Finished";
    char body[512];
    snprintf(body, sizeof(body), pt
        ? "Vídeo salvo em Vídeos/Recordings"
        : "Video saved in Videos/Recordings");

    /* Extrai a primeira cena/frame do vídeo como miniatura */
    char thumb_dir[256];
    snprintf(thumb_dir, sizeof(thumb_dir), "%s/thumbs", CACHE_DIR);
    mkdir(thumb_dir, 0755);

    char thumb_path[512];
    snprintf(thumb_path, sizeof(thumb_path), "%s/thumbs/last_record.png", CACHE_DIR);

    char thumb_cmd[1600];
    snprintf(thumb_cmd, sizeof(thumb_cmd),
             "%s -y -ss 00:00:00.000 -i \"%s\" -vframes 1 -update 1 \"%s\" >/dev/null 2>&1",
             qs_tool_cpath("ffmpeg"), st.file, thumb_path);
    if (system(thumb_cmd) != 0) {}

    const char *icon_to_use = (access(thumb_path, R_OK) == 0) ? thumb_path : "video-x-generic";
    send_file_notification("ScreenRecord", title, body, icon_to_use, st.file);

    printf("{\"success\":true,\"stopped\":true,\"file\":\"");
    escape_json_print(st.file);
    printf("\"}\n");
    return 0;
}

/* -------------------------------------------------------------------------
 * Ponto de Entrada (CLI)
 * ------------------------------------------------------------------------- */
int main(int argc, char *argv[]) {
    if (argc < 2) {
        printf("{\"error\":\"missing_subcommand\"}\n");
        return 1;
    }

    // 0. Dependências e Listagens
    if (strcmp(argv[1], "check") == 0) {
        print_check_json();
        return 0;
    }

    if (strcmp(argv[1], "windows") == 0) {
        print_windows_json();
        return 0;
    }

    // 1. Captura de Tela
    if (strcmp(argv[1], "screenshot") == 0 || strcmp(argv[1], "shot") == 0) {
        const char *type = (argc >= 3) ? argv[2] : "full";
        const char *target = (argc >= 4) ? argv[3] : NULL;
        int delay = 0;
        if (argc >= 5) {
            delay = atoi(argv[4]);
        } else if (target && isdigit((unsigned char)target[0]) && !strchr(target, ',') && !strchr(target, 'x')) {
            delay = atoi(target);
            target = NULL;
        }
        return do_screenshot(type, target, delay);
    }

    // 2. Gravação de Tela
    if (strcmp(argv[1], "record") == 0) {
        if (argc >= 3 && strcmp(argv[2], "status") == 0) {
            print_rec_status_json();
            return 0;
        }
        if (argc >= 3 && strcmp(argv[2], "pause") == 0) {
            return pause_recording();
        }
        if (argc >= 3 && (strcmp(argv[2], "resume") == 0 || strcmp(argv[2], "play") == 0)) {
            return resume_recording();
        }
        if (argc >= 3 && strcmp(argv[2], "stop") == 0) {
            return stop_recording();
        }
        const char *type = (argc >= 3) ? argv[2] : "full";
        const char *target = (argc >= 4) ? argv[3] : NULL;
        int with_audio = 0;
        if (argc >= 5 && strcmp(argv[4], "audio") == 0) {
            with_audio = 1;
        } else if (target && strcmp(target, "audio") == 0) {
            with_audio = 1;
            target = NULL;
        }
        return start_recording(type, target, with_audio);
    }

    printf("{\"error\":\"unknown_command\"}\n");
    return 1;
}
