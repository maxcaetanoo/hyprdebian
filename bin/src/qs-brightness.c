#define _GNU_SOURCE
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>
#include <wayland-client.h>

#include "hyprland-ctm-control-v1-client-protocol.h"
#include "qs-paths.h"

#define CACHE_DIR (qs_cache_dir())
#define BRIGHTNESS_CACHE_FILE (qs_cpath("brightness"))
#define LOCK_FILE (qs_cpath("brightness_daemon.lock"))
#define MAX_OUTPUTS 32

typedef struct {
    uint32_t global_name;
    struct wl_output *wl_out;
    char connector[64];
    bool name_known;
    bool is_external;
} output_entry_t;

typedef struct {
    struct wl_display *display;
    struct wl_registry *registry;
    struct hyprland_ctm_control_manager_v1 *ctm_mgr;
    bool ctm_blocked;
    int brightness_pct;
    output_entry_t outputs[MAX_OUTPUTS];
    int output_count;
} daemon_state_t;

static volatile sig_atomic_t g_running = 1;

static void handle_signal(int sig) {
    (void)sig;
    g_running = 0;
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
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    int val = -1;
    if (fscanf(f, "%d", &val) != 1) val = -1;
    fclose(f);
    return val;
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

static int load_initial_brightness(void) {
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

    return 100;
}

// Curva perceptualmente calibrada para CTM em monitores externos (~+1/3 sobre eDP-1):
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
    return true;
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
    if (!st || !st->ctm_mgr || st->ctm_blocked) return;

    double factor = pct_to_ctm_factor(st->brightness_pct);
    wl_fixed_t diag = wl_fixed_from_double(factor);
    wl_fixed_t zero = wl_fixed_from_int(0);

    // Pelo protocolo hyprland-ctm-control-v1, qualquer output sem set_ctm_for_output
    // antes de commit() retorna automaticamente para a matriz identidade (ex.: eDP-1).
    for (int i = 0; i < st->output_count; i++) {
        output_entry_t *out = &st->outputs[i];
        if (!out->wl_out || !out->name_known || !out->is_external) continue;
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
    apply_ctm_all(st);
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

    char resp[1024];
    if (strncmp(req, "SET ", 4) == 0) {
        int pct = clamp_pct(atoi(req + 4));
        st->brightness_pct = pct;
        save_brightness_cache(pct);
        apply_ctm_all(st);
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
        double factor = pct_to_ctm_factor(st->brightness_pct);
        int len = snprintf(resp, sizeof(resp),
                           "{\"brightness\":%d,\"factor\":%.3f,\"blocked\":%d,"
                           "\"external_count\":%d,\"external_outputs\":[%s]}\n",
                           st->brightness_pct, factor, st->ctm_blocked ? 1 : 0,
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
    st.brightness_pct = load_initial_brightness();

    st.display = wl_display_connect(NULL);
    if (!st.display) {
        close(lock_fd);
        return 1;
    }

    st.registry = wl_display_get_registry(st.display);
    wl_registry_add_listener(st.registry, &g_registry_listener, &st);

    // Dois roundtrips garantem descoberta do manager + nomes de todos os wl_outputs
    wl_display_roundtrip(st.display);
    wl_display_roundtrip(st.display);

    if (!st.ctm_mgr || st.ctm_blocked) {
        if (st.ctm_mgr) hyprland_ctm_control_manager_v1_destroy(st.ctm_mgr);
        for (int i = 0; i < st.output_count; i++) {
            if (st.outputs[i].wl_out) wl_output_destroy(st.outputs[i].wl_out);
        }
        wl_registry_destroy(st.registry);
        wl_display_disconnect(st.display);
        close(lock_fd);
        return 1;
    }

    apply_ctm_all(&st);

    char sock_path[256];
    get_socket_path(sock_path, sizeof(sock_path));
    int server_fd = create_server_socket(sock_path);
    if (server_fd < 0) {
        hyprland_ctm_control_manager_v1_destroy(st.ctm_mgr);
        for (int i = 0; i < st.output_count; i++) {
            if (st.outputs[i].wl_out) wl_output_destroy(st.outputs[i].wl_out);
        }
        wl_registry_destroy(st.registry);
        wl_display_disconnect(st.display);
        close(lock_fd);
        return 1;
    }

    int wl_fd = wl_display_get_fd(st.display);

    while (g_running && !st.ctm_blocked) {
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

        struct pollfd fds[2];
        fds[0].fd = wl_fd;
        fds[0].events = POLLIN;
        fds[0].revents = 0;
        fds[1].fd = server_fd;
        fds[1].events = POLLIN;
        fds[1].revents = 0;

        int ret = poll(fds, 2, -1);
        if (ret < 0) {
            wl_display_cancel_read(st.display);
            if (errno == EINTR) continue;
            break;
        }

        if (fds[0].revents & (POLLERR | POLLHUP | POLLNVAL)) {
            wl_display_cancel_read(st.display);
            break;
        }

        if (fds[0].revents & POLLIN) {
            if (wl_display_read_events(st.display) < 0) {
                break;
            }
            if (wl_display_dispatch_pending(st.display) < 0) {
                break;
            }
        } else {
            wl_display_cancel_read(st.display);
        }

        if (fds[1].revents & POLLIN) {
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
    wl_display_flush(st.display);
    wl_display_disconnect(st.display);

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
        fprintf(stderr, "Uso: %s <daemon|daemon-loop|set <1-100>|status>\n", argv[0]);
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
            int pct = load_initial_brightness();
            printf("{\"brightness\":%d,\"factor\":%.3f,\"blocked\":1,\"external_count\":0,\"external_outputs\":[]}\n",
                   pct, pct_to_ctm_factor(pct));
            return 0;
        }
        char reply[1024];
        if (send_ipc_command("STATUS\n", reply, sizeof(reply)) == 0 && reply[0] != '\0') {
            fputs(reply, stdout);
            return 0;
        }
        return 1;
    }

    fprintf(stderr, "Subcomando desconhecido: %s\n", argv[1]);
    return 1;
}
