#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <dirent.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <limits.h>
#include <time.h>
#include <ctype.h>
#include <systemd/sd-bus.h>
#include "qs-paths.h"

#define CACHE_DIR (qs_cache_dir())

// Garante assinatura do Hyprland para comunicação do hyprctl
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

static int read_int_file(const char *path) {
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    int val = -1;
    if (fscanf(f, "%d", &val) != 1) val = -1;
    fclose(f);
    return val;
}

static void ensure_cache_dir(void) {
    qs_ensure_cache_dir();
}

static int get_session_id(char *out_sid, size_t max_len) {
    FILE *f = fopen("/run/systemd/seats/seat0", "r");
    if (!f) return -1;
    char line[256];
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "ACTIVE=", 7) == 0) {
            char *p = line + 7;
            char *nl = strchr(p, '\n');
            if (nl) *nl = '\0';
            size_t plen = strlen(p);
            if (plen >= max_len) plen = max_len - 1;
            memcpy(out_sid, p, plen);
            out_sid[plen] = '\0';
            fclose(f);
            return 0;
        }
    }
    fclose(f);
    return -1;
}

static int query_external_brightness_pct(void) {
    char cmd[1024] = {0};
    snprintf(cmd, sizeof(cmd), "%s status 2>/dev/null", qs_tool_cpath("qs-brightness"));
    FILE *p = popen(cmd, "r");
    if (!p) return -1;

    char buf[512] = {0};
    size_t nr = fread(buf, 1, sizeof(buf) - 1, p);
    pclose(p);
    if (nr == 0) return -1;
    buf[nr] = '\0';

    const char *key = strstr(buf, "\"brightness\":");
    if (!key) return -1;
    key += 13;
    while (*key == ' ' || *key == '\t') key++;
    if (!isdigit((unsigned char)*key)) return -1;

    int val = atoi(key);
    if (val < 0 || val > 100) return -1;
    return val;
}

static int get_brightness_info(int *actual, int *max, int *pct) {
    char bl_name[128] = {0};
    if (qs_find_backlight(bl_name, sizeof(bl_name)) == 0) {
        char actual_path[256] = {0};
        char max_path[256] = {0};
        snprintf(actual_path, sizeof(actual_path), "/sys/class/backlight/%s/actual_brightness", bl_name);
        snprintf(max_path, sizeof(max_path), "/sys/class/backlight/%s/max_brightness", bl_name);
        *actual = read_int_file(actual_path);
        *max = read_int_file(max_path);
        if (*max > 0 && *actual >= 0) {
            *pct = (*actual * 100 + *max / 2) / *max;
            if (*pct < 0) *pct = 0;
            if (*pct > 100) *pct = 100;
            return 0;
        }
    }

    int cached = read_int_file(qs_cpath("brightness"));
    if (cached >= 0 && cached <= 100) {
        *actual = cached * 10;
        *max = 1000;
        *pct = cached;
        return 0;
    }

    int ext_pct = query_external_brightness_pct();
    if (ext_pct >= 0 && ext_pct <= 100) {
        *actual = ext_pct * 10;
        *max = 1000;
        *pct = ext_pct;
        return 0;
    }

    *actual = 1000;
    *max = 1000;
    *pct = 100;
    return -1;
}

static void save_brightness_cache(int pct) {
    ensure_cache_dir();
    FILE *f = fopen(qs_cpath("brightness"), "w");
    if (f) {
        fprintf(f, "%d\n", pct);
        fclose(f);
    }
}

static void set_brightness_pct(int pct) {
    if (pct < 0) pct = 0;
    if (pct > 100) pct = 100;

    save_brightness_cache(pct);

    // 1. Aplica brilho em monitores externos (HDMI/DP/USB-C) via DDC/CI hardware ou CTM fallback
    char ext_cmd[1024];
    snprintf(ext_cmd, sizeof(ext_cmd),
             "%s set %d >/dev/null 2>&1", qs_tool_cpath("qs-brightness"), pct);
    int ext_res = system(ext_cmd);
    (void)ext_res;

    // 2. Aplica brilho por hardware no painel interno (Intel/AMD/NVIDIA/ACPI) quando presente
    char bl_name[128] = {0};
    if (qs_find_backlight(bl_name, sizeof(bl_name)) == 0) {
        char max_path[256] = {0};
        snprintf(max_path, sizeof(max_path), "/sys/class/backlight/%s/max_brightness", bl_name);
        int max = read_int_file(max_path);
        if (max > 0) {
            // Mantém mínimo seguro de hardware = 1 para não apagar completamente o backlight do painel
            int target = (pct * max + 50) / 100;
            if (target < 1) target = 1;
            if (target > max) target = max;

            char sid[64] = "3";
            get_session_id(sid, sizeof(sid));

            char cmd[640];
            snprintf(cmd, sizeof(cmd),
                "busctl call org.freedesktop.login1 /org/freedesktop/login1/session/_3%s "
                "org.freedesktop.login1.Session SetBrightness ssu \"backlight\" \"%s\" %u >/dev/null 2>&1",
                sid, bl_name, (unsigned int)target);
            int res = system(cmd);
            (void)res;
        }
    }
}

static int get_rfkill_state(const char *target_type) {
    DIR *d = opendir("/sys/class/rfkill");
    if (!d) return 1;
    struct dirent *ent;
    int state = 1;
    while ((ent = readdir(d)) != NULL) {
        if (ent->d_name[0] == '.') continue;
        char type_path[512], state_path[512];
        snprintf(type_path, sizeof(type_path), "/sys/class/rfkill/%s/type", ent->d_name);
        snprintf(state_path, sizeof(state_path), "/sys/class/rfkill/%s/state", ent->d_name);

        FILE *tf = fopen(type_path, "r");
        if (tf) {
            char type_buf[64] = {0};
            if (fgets(type_buf, sizeof(type_buf), tf)) {
                char *nl = strchr(type_buf, '\n');
                if (nl) *nl = '\0';
                if (strcmp(type_buf, target_type) == 0) {
                    int st = read_int_file(state_path);
                    if (st == 0) state = 0; // Bloqueado/Desligado
                }
            }
            fclose(tf);
        }
    }
    closedir(d);
    return state;
}

static int is_bluetooth_powered(void) {
    if (get_rfkill_state("bluetooth") == 0) return 0;

    // Consulta direta ao BlueZ via sd-bus (~1ms, zero fork/popen/busctl)
    sd_bus *bus = NULL;
    if (sd_bus_open_system(&bus) >= 0 && bus) {
        int val = 0;
        int r = sd_bus_get_property_trivial(bus, "org.bluez", "/org/bluez/hci0",
                                            "org.bluez.Adapter1", "Powered", NULL, 'b', &val);
        sd_bus_unref(bus);
        bus = NULL;
        if (r >= 0) {
            return val ? 1 : 0;
        }
    }

    FILE *bfp = popen("bluetoothctl show 2>/dev/null", "r");
    if (!bfp) return 0;
    char line[256];
    int powered = 0;
    while (fgets(line, sizeof(line), bfp)) {
        char *p = line;
        while (*p && isspace((unsigned char)*p)) p++;
        if (strncmp(p, "Powered: yes", 12) == 0) {
            powered = 1;
            break;
        }
    }
    pclose(bfp);
    return powered;
}

static int get_dnd(void) {
    int v = read_int_file(qs_cpath("dnd"));
    return (v == 1) ? 1 : 0;
}

static void set_dnd(int enabled) {
    ensure_cache_dir();
    FILE *f = fopen(qs_cpath("dnd"), "w");
    if (f) {
        fprintf(f, "%d\n", enabled ? 1 : 0);
        fclose(f);
    }
}

static void toggle_dnd(void) {
    int current = get_dnd();
    set_dnd(current ? 0 : 1);
}

static int get_game_mode(void) {
    int v = read_int_file(qs_cpath("game_mode"));
    return (v == 1) ? 1 : 0;
}

static int get_touchpad_enabled(void) {
    int v = read_int_file(qs_cpath("touchpad_enabled"));
    return (v == 0) ? 0 : 1;
}

static int is_safe_device_name_char(unsigned char c) {
    return isalnum(c) || c == '-' || c == '_' || c == '.' || c == '/' || c == ':';
}

static void resolve_touchpad_device_name(char *out, size_t out_sz) {
    if (!out || out_sz == 0) return;
    snprintf(out, out_sz, "synaptics-tm3276-022");

    ensure_hyprland_signature();
    FILE *p = popen("hyprctl devices 2>/dev/null", "r");
    if (!p) return;

    char line[256] = {0};
    int in_mice = 0;
    while (fgets(line, sizeof(line), p)) {
        if (strncmp(line, "mice:", 5) == 0) {
            in_mice = 1;
            continue;
        }
        if (in_mice && line[0] != '\t' && line[0] != ' ' && line[0] != '\n') {
            break;
        }
        if (!in_mice) continue;

        char *s = line;
        while (*s && isspace((unsigned char)*s)) s++;
        if (strncmp(s, "Mouse at ", 9) == 0 || strncmp(s, "default ", 8) == 0 || strncmp(s, "scroll ", 7) == 0) {
            continue;
        }
        size_t len = strlen(s);
        while (len > 0 && isspace((unsigned char)s[len - 1])) s[--len] = '\0';
        if (len == 0 || len >= out_sz) continue;

        if (strstr(s, "synaptics") != NULL || strstr(s, "touchpad") != NULL || strstr(s, "elan") != NULL) {
            int safe = 1;
            for (size_t i = 0; i < len; i++) {
                if (!is_safe_device_name_char((unsigned char)s[i])) {
                    safe = 0;
                    break;
                }
            }
            if (safe) {
                snprintf(out, out_sz, "%s", s);
                break;
            }
        }
    }
    pclose(p);
}

static void apply_touchpad_enabled(int enabled) {
    ensure_cache_dir();
    ensure_hyprland_signature();

    int state = enabled ? 1 : 0;
    char tmp_path[PATH_MAX] = {0};
    snprintf(tmp_path, sizeof(tmp_path), "%s.tmp", qs_cpath("touchpad_enabled"));
    FILE *f = fopen(tmp_path, "w");
    if (f) {
        fprintf(f, "%d\n", state);
        fclose(f);
        rename(tmp_path, qs_cpath("touchpad_enabled"));
    }

    char dev_name[128] = {0};
    resolve_touchpad_device_name(dev_name, sizeof(dev_name));

    char cmd[512] = {0};
    int n = snprintf(cmd, sizeof(cmd),
                     "hyprctl eval \"hl.device({ name = '%.127s', enabled = %s })\" >/dev/null 2>&1",
                     dev_name, state ? "true" : "false");
    if (n > 0 && (size_t)n < sizeof(cmd)) {
        int r = system(cmd);
        (void)r;
    }
}

static void get_bt_device_name(const char *sink_id, char *out_name, size_t max_len) {
    char normalized_mac[32] = {0};
    const char *start = strstr(sink_id, "bluez_output.");
    if (start) {
        start += 13;
        size_t i = 0;
        while (start[i] && start[i] != '.' && i < 17) {
            normalized_mac[i] = (start[i] == '_') ? ':' : start[i];
            i++;
        }
        normalized_mac[i] = '\0';
    }

    FILE *f = fopen(qs_cpath("bluetooth_devices.cache"), "r");
    if (!f) return;
    char line[256];
    while (fgets(line, sizeof(line), f)) {
        char *p = line;
        while (*p && (*p == ' ' || *p == '\t')) p++;
        if (*p == '\0' || *p == '#') continue;
        char mac[32] = {0};
        if (sscanf(p, "%31s", mac) == 1) {
            if (normalized_mac[0] != '\0' && strcasecmp(mac, normalized_mac) != 0) {
                continue;
            }
            char *name_start = p + strlen(mac);
            while (*name_start && (*name_start == ' ' || *name_start == '\t')) name_start++;
            if (*name_start) {
                char *nl = strchr(name_start, '\n');
                if (nl) *nl = '\0';
                snprintf(out_name, max_len, "%s", name_start);
                fclose(f);
                return;
            }
        }
    }
    fclose(f);
}

typedef struct {
    char *const *argv;
    char *buf;
    size_t buf_sz;
    size_t len;
    int fd;
    pid_t pid;
} ParallelCmd;

// Executa múltiplos comandos em paralelo sem /bin/sh (pipe + fork + execvp + poll)
static void run_parallel_cmds(ParallelCmd *cmds, int count) {
    for (int i = 0; i < count; i++) {
        cmds[i].fd = -1;
        cmds[i].pid = -1;
        cmds[i].len = 0;
        if (cmds[i].buf && cmds[i].buf_sz > 0) cmds[i].buf[0] = '\0';

        int pfd[2];
        if (pipe(pfd) != 0) continue;

        pid_t pid = fork();
        if (pid == 0) {
            close(pfd[0]);
            dup2(pfd[1], STDOUT_FILENO);
            close(pfd[1]);
            int dn = open("/dev/null", O_WRONLY);
            if (dn >= 0) {
                dup2(dn, STDERR_FILENO);
                if (dn > 2) close(dn);
            }
            execvp(cmds[i].argv[0], cmds[i].argv);
            _exit(127);
        } else if (pid > 0) {
            close(pfd[1]);
            int fl = fcntl(pfd[0], F_GETFL, 0);
            if (fl >= 0) fcntl(pfd[0], F_SETFL, fl | O_NONBLOCK);
            cmds[i].fd = pfd[0];
            cmds[i].pid = pid;
        } else {
            close(pfd[0]);
            close(pfd[1]);
        }
    }

    int open_cnt = 0;
    for (int i = 0; i < count; i++) {
        if (cmds[i].fd >= 0) open_cnt++;
    }

    while (open_cnt > 0) {
        struct pollfd pfds[4];
        int map_idx[4];
        int nfds = 0;
        for (int i = 0; i < count && nfds < 4; i++) {
            if (cmds[i].fd >= 0) {
                pfds[nfds].fd = cmds[i].fd;
                pfds[nfds].events = POLLIN;
                pfds[nfds].revents = 0;
                map_idx[nfds] = i;
                nfds++;
            }
        }
        if (nfds == 0) break;

        int pr = poll(pfds, (nfds_t)nfds, 1500);
        if (pr <= 0) break;

        for (int k = 0; k < nfds; k++) {
            if (pfds[k].revents & (POLLIN | POLLHUP | POLLERR)) {
                int idx = map_idx[k];
                ParallelCmd *c = &cmds[idx];
                char tmp[256];
                ssize_t n = read(c->fd, tmp, sizeof(tmp));
                if (n > 0) {
                    if (c->buf && c->len + 1 < c->buf_sz) {
                        size_t avail = c->buf_sz - 1 - c->len;
                        size_t copy = ((size_t)n < avail) ? (size_t)n : avail;
                        memcpy(c->buf + c->len, tmp, copy);
                        c->len += copy;
                        c->buf[c->len] = '\0';
                    }
                } else if (n == 0) {
                    close(c->fd);
                    c->fd = -1;
                    open_cnt--;
                }
            }
        }
    }

    for (int i = 0; i < count; i++) {
        if (cmds[i].fd >= 0) {
            close(cmds[i].fd);
            cmds[i].fd = -1;
        }
        if (cmds[i].pid > 0) {
            waitpid(cmds[i].pid, NULL, 0);
            cmds[i].pid = -1;
        }
    }
}

static int get_volume(int *muted, char *sink_desc, size_t max_desc_len, int *is_bt) {
    *muted = 0;
    if (is_bt) *is_bt = 0;
    if (sink_desc && max_desc_len > 0) snprintf(sink_desc, max_desc_len, "Built-in Audio");
    int vol = -1;

    char vol_buf[256] = {0};
    char mute_buf[64] = {0};
    char sink_buf[128] = {0};

    char *argv_vol[]  = {"pactl", "get-sink-volume", "@DEFAULT_SINK@", NULL};
    char *argv_mute[] = {"pactl", "get-sink-mute", "@DEFAULT_SINK@", NULL};
    char *argv_sink[] = {"pactl", "get-default-sink", NULL};

    ParallelCmd cmds[3] = {
        {argv_vol,  vol_buf,  sizeof(vol_buf),  0, -1, -1},
        {argv_mute, mute_buf, sizeof(mute_buf), 0, -1, -1},
        {argv_sink, sink_buf, sizeof(sink_buf), 0, -1, -1}
    };
    int cmd_count = (sink_desc != NULL || is_bt != NULL) ? 3 : 2;
    run_parallel_cmds(cmds, cmd_count);

    if (vol_buf[0] != '\0') {
        char *p = strstr(vol_buf, "/");
        if (p) {
            vol = atoi(p + 1);
            if (vol > 100) vol = 100;
            if (vol < 0) vol = 0;
        }
    }

    if (mute_buf[0] != '\0' && strstr(mute_buf, "yes")) {
        *muted = 1;
    }

    if (cmd_count == 3 && strncmp(sink_buf, "bluez_output", 12) == 0) {
        if (is_bt) *is_bt = 1;
        char bt_name[128] = "Baseus Bass EP10 NC";
        get_bt_device_name(sink_buf, bt_name, sizeof(bt_name));
        if (sink_desc && max_desc_len > 0) {
            snprintf(sink_desc, max_desc_len, "%s", bt_name);
        }
    }

    if (vol < 0) {
        vol = read_int_file(qs_cpath("volume"));
        if (vol < 0) vol = 80;
        int m = read_int_file(qs_cpath("mute"));
        if (m > 0) *muted = 1;
    }

    return vol;
}

static int parse_bounded_int(const char *str, int fallback, int min_v, int max_v) {
    if (!str || str[0] == '\0') return fallback;
    errno = 0;
    char *end = NULL;
    long v = strtol(str, &end, 10);
    if (end == str || errno == ERANGE) return fallback;
    while (*end && isspace((unsigned char)*end)) end++;
    if (*end != '\0') return fallback;
    if (v < min_v) return min_v;
    if (v > max_v) return max_v;
    return (int)v;
}

static void set_pactl_volume(const char *pactl_subcmd, const char *target, int pct) {
    if (pct < 0) pct = 0;
    if (pct > 100) pct = 100;

    char cmd[192] = {0};
    int n = snprintf(cmd, sizeof(cmd), "pactl %s %s %d%% >/dev/null 2>&1", pactl_subcmd, target, pct);
    if (n < 0 || (size_t)n >= sizeof(cmd)) return;
    int r = system(cmd);
    (void)r;
}

static void set_volume_pct(int pct) {
    set_pactl_volume("set-sink-volume", "@DEFAULT_SINK@", pct);
}

// Calcula o próximo múltiplo fechado do passo (ex.: base 5 -> 0, 5, 10, ..., 100)
static int compute_step_target(int current, int delta_pct) {
    if (current < 0) current = 0;
    if (current > 100) current = 100;
    if (delta_pct == 0) return current;

    int step = (delta_pct > 0) ? delta_pct : -delta_pct;
    int target = 0;
    if (delta_pct > 0) {
        target = (current % step == 0)
            ? (current + step)
            : (((current / step) + 1) * step);
    } else {
        target = (current % step == 0)
            ? (current - step)
            : ((current / step) * step);
    }
    if (target < 0) target = 0;
    if (target > 100) target = 100;
    return target;
}

static int adjust_brightness(int delta_pct) {
    int actual = 0, max = 0, pct = 50;
    get_brightness_info(&actual, &max, &pct);
    int target = compute_step_target(pct, delta_pct);
    set_brightness_pct(target);
    return target;
}

static int adjust_volume(int delta_pct, int *out_muted) {
    int muted = 0;
    int vol = get_volume(&muted, NULL, 0, NULL);
    if (vol < 0) vol = 50;
    int target = compute_step_target(vol, delta_pct);
    set_volume_pct(target);
    if (out_muted) *out_muted = muted;
    return target;
}

static int get_power_profile(void) {
    int v = read_int_file(qs_cpath("power_profile"));
    if (v < 0 || v > 2) v = 1; // Padrão: 1 = Balanceado
    return v;
}

static const char *TMPFILES_CONFIG_CONTENT =
    "# Permissões de controle de energia para o Quickshell (Intel CPU P-State & Audio)\n"
    "z /sys/devices/system/cpu/intel_pstate/no_turbo 0666 - - -\n"
    "z /sys/devices/system/cpu/intel_pstate/max_perf_pct 0666 - - -\n"
    "z /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference 0666 - - -\n"
    "z /sys/module/snd_hda_intel/parameters/power_save 0666 - - -\n";

static void ensure_tmpfiles_template(void) {
    ensure_cache_dir();
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/quickshell-power.conf", CACHE_DIR);
    if (access(path, F_OK) != 0) {
        FILE *f = fopen(path, "w");
        if (f) {
            fputs(TMPFILES_CONFIG_CONTENT, f);
            fclose(f);
        }
    }
}

static int setup_power(void) {
    ensure_cache_dir();
    ensure_tmpfiles_template();

    if (getuid() == 0) {
        // Executando como ROOT
        FILE *f = fopen("/etc/tmpfiles.d/quickshell-power.conf", "w");
        if (!f) {
            perror("Erro ao criar /etc/tmpfiles.d/quickshell-power.conf");
            return 1;
        }
        fputs(TMPFILES_CONFIG_CONTENT, f);
        fclose(f);

        system("systemd-tmpfiles --create /etc/tmpfiles.d/quickshell-power.conf >/dev/null 2>&1");
        system("chmod 666 /sys/devices/system/cpu/intel_pstate/no_turbo "
               "/sys/devices/system/cpu/intel_pstate/max_perf_pct "
               "/sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference "
               "/sys/module/snd_hda_intel/parameters/power_save >/dev/null 2>&1");

        printf("\033[1;32m✓ Sucesso: Permissões de energia do kernel configuradas!\033[0m\n");
        printf("  Arquivo gerado: /etc/tmpfiles.d/quickshell-power.conf\n");
        printf("  Modos de energia (Economia, Balanceado, Desempenho) agora 100%% funcionais.\n");
        unlink(qs_cpath("power_perm_error"));
        return 0;
    }

    // Executando como usuário normal
    printf("\n\033[1;33m=== Configuração de Permissões de Energia - Quickshell ===\033[0m\n\n");
    printf("O controle dinâmico de CPU (Turbo Boost, EPP e teto de frequência)\n");
    printf("requer permissões de escrita nos nós do kernel em /sys/.\n\n");
    printf("O arquivo de modelo foi gerado em:\n");
    printf("  \033[1m%s/quickshell-power.conf\033[0m\n\n", CACHE_DIR);
    printf("\033[1mExecute o comando abaixo com privilégios de superusuário para aplicar:\033[0m\n\n");
    printf("   \033[1;32msudo qs-control setup-power\033[0m\n\n");
    printf("Ou manualmente:\n");
    printf("   \033[1;36msudo cp %s/quickshell-power.conf /etc/tmpfiles.d/\033[0m\n", CACHE_DIR);
    printf("   \033[1;36msudo systemd-tmpfiles --create /etc/tmpfiles.d/quickshell-power.conf\033[0m\n\n");
    return 1;
}

static void apply_power_profile(int profile) {
    ensure_cache_dir();
    ensure_hyprland_signature();

    if (profile < 0) profile = 0;
    if (profile > 2) profile = 2;

    // 1. Salva no cache centralizado
    FILE *f = fopen(qs_cpath("power_profile"), "w");
    if (f) {
        fprintf(f, "%d\n", profile);
        fclose(f);
    }

    // 2. Integração com power-profiles-daemon (se presente no sistema)
    const char *ppd_target = "balanced";
    if (profile == 0) ppd_target = "power-saver";
    else if (profile == 2) ppd_target = "performance";

    char ppd_cmd[128];
    snprintf(ppd_cmd, sizeof(ppd_cmd), "powerprofilesctl set %s >/dev/null 2>&1", ppd_target);
    int r = system(ppd_cmd);
    (void)r;

    // 3. Controle Direto do Kernel (Intel Core i5-8350U intel_pstate + HWP)
    const char *epp = "balance_performance";
    const char *no_turbo = "0";
    const char *max_perf = "100";

    if (profile == 0) { // ECONOMIA
        epp = "balance_power";
        no_turbo = "1";   // Desativa Turbo Boost (clock máx base 1.7GHz sem travar em 800MHz, corta pico de 25W para ~7W)
        max_perf = "100"; // Permite atingir o clock base não-turbo (1.7GHz) sob demanda ao abrir programas
    } else if (profile == 1) { // BALANCEADO
        epp = "balance_performance";
        no_turbo = "0";
        max_perf = "100";
    } else if (profile == 2) { // DESEMPENHO
        epp = "performance";
        no_turbo = "0";
        max_perf = "100";
    }

    // Grava no_turbo e max_perf_pct (apenas se intel_pstate / EPP existirem no kernel)
    int has_turbo = (access("/sys/devices/system/cpu/intel_pstate/no_turbo", F_OK) == 0);
    int has_epp = (access("/sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference", F_OK) == 0);
    int turbo_writable = (!has_turbo || access("/sys/devices/system/cpu/intel_pstate/no_turbo", W_OK) == 0);
    int epp_writable = (!has_epp || access("/sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference", W_OK) == 0);
    if (!turbo_writable || !epp_writable) {
        ensure_tmpfiles_template();

        time_t now = time(NULL);
        time_t last_notif = 0;
        FILE *fts = fopen(qs_cpath("power_notif_ts"), "r");
        if (fts) {
            if (fscanf(fts, "%ld", &last_notif) != 1) last_notif = 0;
            fclose(fts);
        }
        if (now - last_notif >= 120) {
            FILE *fw = fopen(qs_cpath("power_notif_ts"), "w");
            if (fw) {
                fprintf(fw, "%ld\n", now);
                fclose(fw);
            }
            system("notify-send -u normal -i preferences-system-power "
                   "\"Quickshell Energia\" "
                   "\"Permissões de hardware pendentes neste dispositivo.\\nExecute no terminal: sudo qs-control setup-power\" >/dev/null 2>&1 &");
        }
        FILE *fe = fopen(qs_cpath("power_perm_error"), "w");
        if (fe) {
            fprintf(fe, "EACCES: Execute 'sudo qs-control setup-power' ou 'sudo systemd-tmpfiles --create /etc/tmpfiles.d/quickshell-power.conf'\n");
            fclose(fe);
        }
    } else {
        unlink(qs_cpath("power_perm_error"));
    }

    FILE *fturbo = fopen("/sys/devices/system/cpu/intel_pstate/no_turbo", "w");
    if (fturbo) {
        fprintf(fturbo, "%s\n", no_turbo);
        fclose(fturbo);
    }

    FILE *fmax = fopen("/sys/devices/system/cpu/intel_pstate/max_perf_pct", "w");
    if (fmax) {
        fprintf(fmax, "%s\n", max_perf);
        fclose(fmax);
    }

    // Grava Energy Performance Preference em todos os núcleos (cpu0 .. cpu7)
    for (int i = 0; i < 16; i++) {
        char epp_path[256];
        snprintf(epp_path, sizeof(epp_path), "/sys/devices/system/cpu/cpu%d/cpufreq/energy_performance_preference", i);
        FILE *fepp = fopen(epp_path, "w");
        if (fepp) {
            fprintf(fepp, "%s\n", epp);
            fclose(fepp);
        }
    }

    // Grava power_save de áudio (desliga chip de áudio após 1s de silêncio)
    FILE *faudio = fopen("/sys/module/snd_hda_intel/parameters/power_save", "w");
    if (faudio) {
        fprintf(faudio, "%s\n", (profile == 0) ? "1" : "0");
        fclose(faudio);
    }

    // 4. Otimização do Compositor Wayland (Hyprland) + Bloqueio do modo Translucent no perfil Economia
    // No modo Economia (0), força o modo Sólido (sem blur na GPU Intel UHD 620) e preserva o estado anterior para restaurar ao sair
    if (!get_game_mode()) {
        ensure_hyprland_signature();
        if (profile == 0) {
            // Salva o estado anterior de bar_translucent apenas na primeira entrada em Economia
            if (access(qs_cpath("bar_translucent_prev"), F_OK) != 0) {
                int prev_trans = read_int_file(qs_cpath("bar_translucent"));
                if (prev_trans != 0 && prev_trans != 1) prev_trans = 1;
                FILE *fp = fopen(qs_cpath("bar_translucent_prev"), "w");
                if (fp) {
                    fprintf(fp, "%d", prev_trans);
                    fclose(fp);
                }
            }
            FILE *ft = fopen(qs_cpath("bar_translucent"), "w");
            if (ft) {
                fprintf(ft, "0");
                fclose(ft);
            }

            // Recarrega Hyprland em modo Sólido (sem blur) e sincroniza o Quickshell + SDDM em tempo real
            int r = system("hyprctl reload >/dev/null 2>&1; quickshell ipc call theme syncPowerSaverState true false >/dev/null 2>&1; command -v qs-sddm >/dev/null 2>&1 && qs-sddm sync >/dev/null 2>&1 || true &");
            (void)r;

            // Economia de Display: se brilho estiver alto (> 45%), reduz suavemente para 35%
            int act = 0, m = 0, pct = 50;
            if (get_brightness_info(&act, &m, &pct) == 0 && pct > 45) {
                set_brightness_pct(35);
            }
        } else {
            // Balanceado / Desempenho: restaura a preferência Translucent anterior (se salva antes da Economia)
            int target_trans = read_int_file(qs_cpath("bar_translucent"));
            if (target_trans != 0 && target_trans != 1) target_trans = 1;
            int prev_trans = read_int_file(qs_cpath("bar_translucent_prev"));
            if (prev_trans == 0 || prev_trans == 1) {
                target_trans = prev_trans;
                FILE *ft = fopen(qs_cpath("bar_translucent"), "w");
                if (ft) {
                    fprintf(ft, "%d", target_trans);
                    fclose(ft);
                }
                unlink(qs_cpath("bar_translucent_prev"));
            }

            const char *ipc_cmd = (target_trans == 1)
                ? "hyprctl reload >/dev/null 2>&1; quickshell ipc call theme syncPowerSaverState false true >/dev/null 2>&1; command -v qs-sddm >/dev/null 2>&1 && qs-sddm sync >/dev/null 2>&1 || true &"
                : "hyprctl reload >/dev/null 2>&1; quickshell ipc call theme syncPowerSaverState false false >/dev/null 2>&1; command -v qs-sddm >/dev/null 2>&1 && qs-sddm sync >/dev/null 2>&1 || true &";
            int r = system(ipc_cmd);
            (void)r;
        }
    }
}

static void apply_game_mode(int enabled) {
    ensure_cache_dir();
    ensure_hyprland_signature();

    int state = enabled ? 1 : 0;
    FILE *f = fopen(qs_cpath("game_mode"), "w");
    if (f) {
        fprintf(f, "%d\n", state);
        fclose(f);
    }

    if (state) {
        // Salva perfil de energia e DND anteriores apenas na entrada do Game Mode
        if (access(qs_cpath("game_mode_prev_power"), F_OK) != 0) {
            FILE *fp = fopen(qs_cpath("game_mode_prev_power"), "w");
            if (fp) {
                fprintf(fp, "%d\n", get_power_profile());
                fclose(fp);
            }
        }
        if (access(qs_cpath("game_mode_prev_dnd"), F_OK) != 0) {
            FILE *fd = fopen(qs_cpath("game_mode_prev_dnd"), "w");
            if (fd) {
                fprintf(fd, "%d\n", get_dnd());
                fclose(fd);
            }
        }

        // Ativa perfil de máximo desempenho na CPU e silencia notificações intrusivas
        apply_power_profile(2);
        set_dnd(1);

        // Desabilita animações, blur, sombras, wobble, cantos arredondados, gaps, FP16 e blur da hyprbars no Hyprland (alívio máximo em 1080p e 4K na Intel UHD 620)
        int r = system("hyprctl eval \"hl.config({ animations = { enabled = false }, decoration = { blur = { enabled = false }, shadow = { enabled = false }, wobble = { enabled = false }, rounding = 0 }, general = { gaps_in = 0, gaps_out = 0 }, render = { use_fp16 = 0 }, plugin = { hyprbars = { bar_blur = false } } })\" >/dev/null 2>&1");
        (void)r;
    } else {
        // Restaura DND anterior
        int prev_dnd = read_int_file(qs_cpath("game_mode_prev_dnd"));
        if (prev_dnd == 0 || prev_dnd == 1) {
            set_dnd(prev_dnd);
        }
        unlink(qs_cpath("game_mode_prev_dnd"));

        // Restaura perfil de energia anterior (padrão Balanceado = 1)
        int prev_power = read_int_file(qs_cpath("game_mode_prev_power"));
        unlink(qs_cpath("game_mode_prev_power"));
        if (prev_power < 0 || prev_power > 2) prev_power = 1;
        apply_power_profile(prev_power);

        // Recarrega hyprland.lua restaurando integralmente animações, blur, sombras, wobble, bordas e gaps
        int r = system("hyprctl reload >/dev/null 2>&1");
        (void)r;
    }
}

static void toggle_mute(void) {
    int r = system("pactl set-sink-mute @DEFAULT_SINK@ toggle >/dev/null 2>&1");
    (void)r;

    int m = read_int_file(qs_cpath("mute"));
    int next = (m == 1) ? 0 : 1;
    ensure_cache_dir();
    FILE *f = fopen(qs_cpath("mute"), "w");
    if (f) {
        fprintf(f, "%d\n", next);
        fclose(f);
    }
}

static int get_mic_volume(int *out_muted) {
    int muted = 0;
    int vol = -1;

    char vol_buf[256] = {0};
    char mute_buf[64] = {0};

    char *argv_vol[]  = {"pactl", "get-source-volume", "@DEFAULT_SOURCE@", NULL};
    char *argv_mute[] = {"pactl", "get-source-mute", "@DEFAULT_SOURCE@", NULL};

    ParallelCmd cmds[2] = {
        {argv_vol,  vol_buf,  sizeof(vol_buf),  0, -1, -1},
        {argv_mute, mute_buf, sizeof(mute_buf), 0, -1, -1}
    };
    run_parallel_cmds(cmds, 2);

    if (vol_buf[0] != '\0') {
        char *p = strchr(vol_buf, '/');
        if (p) {
            errno = 0;
            char *end = NULL;
            long parsed = strtol(p + 1, &end, 10);
            if (end != (p + 1) && errno != ERANGE) {
                if (parsed < 0) parsed = 0;
                if (parsed > 100) parsed = 100;
                vol = (int)parsed;
            }
        }
    }

    if (mute_buf[0] != '\0' && strstr(mute_buf, "yes")) {
        muted = 1;
    }

    if (out_muted) *out_muted = muted;
    return (vol >= 0) ? vol : 100;
}

static void set_mic_volume_pct(int pct) {
    set_pactl_volume("set-source-volume", "@DEFAULT_SOURCE@", pct);
}

static int adjust_mic_volume(int delta_pct, int *out_muted) {
    int muted = 0;
    int vol = get_mic_volume(&muted);
    int target = compute_step_target(vol, delta_pct);
    set_mic_volume_pct(target);
    if (out_muted) *out_muted = muted;
    return target;
}

static int get_mic_mute(void) {
    int muted = 0;
    (void)get_mic_volume(&muted);
    return muted;
}

static int toggle_mic_mute(void) {
    int r = system("pactl set-source-mute @DEFAULT_SOURCE@ toggle >/dev/null 2>&1");
    (void)r;
    return get_mic_mute();
}

static int is_dark_mode(void) {
    FILE *f = fopen(qs_wal_cpath("colors.json"), "r");
    if (!f) return 1;
    char buf[1024];
    int dark = 1;
    while (fgets(buf, sizeof(buf), f)) {
        if (strstr(buf, "\"background\":")) {
            char *p = strstr(buf, "#");
            if (p && strlen(p) >= 7) {
                unsigned int r = 0, g = 0, b = 0;
                if (sscanf(p + 1, "%02x%02x%02x", &r, &g, &b) == 3) {
                    double lum = (0.299 * r + 0.587 * g + 0.114 * b);
                    dark = (lum < 128.0) ? 1 : 0;
                }
            }
            break;
        }
    }
    fclose(f);
    return dark;
}

static void print_power_info(void) {
    int profile = get_power_profile();
    const char *pname = "Desconhecido";
    if (profile == 0) pname = "ECONOMIA (Power Saver)";
    else if (profile == 1) pname = "BALANCEADO (Balanced)";
    else if (profile == 2) pname = "DESEMPENHO (Performance)";

    int has_turbo = (access("/sys/devices/system/cpu/intel_pstate/no_turbo", F_OK) == 0);
    int turbo_writable = (!has_turbo || access("/sys/devices/system/cpu/intel_pstate/no_turbo", W_OK) == 0);
    int no_turbo = read_int_file("/sys/devices/system/cpu/intel_pstate/no_turbo");
    int max_perf = read_int_file("/sys/devices/system/cpu/intel_pstate/max_perf_pct");

    char epp[64] = "desconhecido";
    FILE *fepp = fopen("/sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference", "r");
    if (fepp) {
        if (fscanf(fepp, "%63s", epp) != 1) snprintf(epp, sizeof(epp), "erro");
        fclose(fepp);
    }

    double power_w = 0.0;
    int pnow = qs_read_battery_power_uw();
    if (pnow > 0) power_w = pnow / 1000000.0;

    printf("\n\033[1;36m=============================================================\033[0m\n");
    printf("\033[1;37m        DIAGNÓSTICO DE ENERGIA - CPU / Sistema\033[0m\n");
    printf("\033[1;36m=============================================================\033[0m\n");
    printf(" Perfil Ativo na UI:     \033[1;33m%s\033[0m\n", pname);

    if (turbo_writable) {
        printf(" Permissão no Kernel:    \033[1;32m✓ CONCEDIDA (Modos 100%% Funcionais)\033[0m\n");
    } else {
        printf(" Permissão no Kernel:    \033[1;31m✗ PENDENTE\033[0m\n");
    }

    printf(" Turbo Boost (Hardware): ");
    if (no_turbo == 1) {
        printf("\033[1;32mDESLIGADO (no_turbo = 1 - Economia Ativa)\033[0m\n");
    } else if (no_turbo == 0) {
        printf("\033[1;33mLIGADO (no_turbo = 0 - Frequência Total)\033[0m\n");
    } else {
        printf("Indisponível\n");
    }

    printf(" Política EPP da CPU:    \033[1;35m%s\033[0m\n", epp);
    printf(" Teto de Frequência:     \033[1;35m%d%%\033[0m\n", max_perf);
    if (power_w > 0.0) {
        printf(" Consumo da Bateria:     \033[1;32m%.2f Watts (Descarregando)\033[0m\n", power_w);
    } else {
        printf(" Consumo da Bateria:     Conectado à tomada / Em espera\n");
    }

    printf("\n\033[1m Frequências Atuais dos Núcleos (CPU Clocks):\033[0m\n");
    FILE *fcpu = fopen("/proc/cpuinfo", "r");
    if (fcpu) {
        char line[256];
        int core = 0;
        while (fgets(line, sizeof(line), fcpu) && core < 8) {
            if (strncmp(line, "cpu MHz", 7) == 0) {
                char *p = strchr(line, ':');
                if (p) {
                    double mhz = atof(p + 1);
                    printf("   Core %d: \033[1;33m%7.1f MHz\033[0m", core, mhz);
                    if (core % 2 == 1) printf("\n");
                    core++;
                }
            }
        }
        if (core % 2 != 0) printf("\n");
        fclose(fcpu);
    }

    if (!turbo_writable) {
        printf("\n\033[1;31m ⚠ ATENÇÃO: As permissões do kernel ainda não foram aplicadas neste dispositivo!\033[0m\n");
        printf(" Para configurar e ativar automaticamente o controle de hardware, execute:\n");
        printf("   \033[1;32msudo qs-control setup-power\033[0m\n");
        printf(" Ou manualmente:\n");
        printf("   \033[1;36msudo systemd-tmpfiles --create /etc/tmpfiles.d/quickshell-power.conf\033[0m\n");
    }
    printf("\033[1;36m=============================================================\033[0m\n\n");
}

static void print_status_json(void) {
    int actual = 0, max = 0, b_pct = 50;
    get_brightness_info(&actual, &max, &b_pct);

    int wifi_on = get_rfkill_state("wlan");
    int bt_on = is_bluetooth_powered();
    int dnd = get_dnd();
    int dark = is_dark_mode();
    int muted = 0;
    char sink_desc[128] = "Built-in Audio";
    int is_bt = 0;
    int vol = get_volume(&muted, sink_desc, sizeof(sink_desc), &is_bt);

    int wifi_connected = 0;
    FILE *wf = fopen("/sys/class/net/wlp3s0/operstate", "r");
    if (wf) {
        char st[32] = {0};
        if (fgets(st, sizeof(st), wf)) {
            if (strncmp(st, "up", 2) == 0) wifi_connected = 1;
        }
        fclose(wf);
    }

    int profile = get_power_profile();
    int game_mode = get_game_mode();
    int touchpad = get_touchpad_enabled();

    printf("{\"brightness\":%d,\"actual_brightness\":%d,\"max_brightness\":%d,"
           "\"wifi\":%d,\"wifi_connected\":%d,\"bluetooth\":%d,\"dnd\":%d,"
           "\"dark\":%d,\"volume\":%d,\"muted\":%d,\"sink_name\":\"",
           b_pct, actual, max, wifi_on, wifi_connected, bt_on, dnd, dark, vol, muted);
    for (char *c = sink_desc; *c; c++) {
        if (*c == '"' || *c == '\\') putchar('\\');
        putchar(*c);
    }
    printf("\",\"is_bt_sink\":%d,\"power_profile\":%d,\"game_mode\":%d,\"touchpad\":%d}\n",
           is_bt, profile, game_mode, touchpad);
}

int main(int argc, char *argv[]) {
    if (argc < 2 || strcmp(argv[1], "status") == 0) {
        print_status_json();
        return 0;
    }

    if (strcmp(argv[1], "setup-power") == 0 || strcmp(argv[1], "power-setup") == 0) {
        return setup_power();
    }

    if (strcmp(argv[1], "power-info") == 0 || strcmp(argv[1], "info") == 0 || strcmp(argv[1], "power-watch") == 0) {
        int watch_mode = (strcmp(argv[1], "power-watch") == 0);
        if (argc >= 3 && (strcmp(argv[2], "-w") == 0 || strcmp(argv[2], "--watch") == 0)) {
            watch_mode = 1;
        }

        if (watch_mode) {
            while (1) {
                printf("\033[H\033[2J\033[3J");
                print_power_info();
                printf(" Modo de monitoramento contínuo. Pressione Ctrl+C para encerrar.\n");
                fflush(stdout);
                sleep(1);
            }
        } else {
            print_power_info();
        }
        return 0;
    }

    if (strcmp(argv[1], "set-power-profile") == 0 && argc >= 3) {
        int p = atoi(argv[2]);
        int is_auto = (argc >= 4 && strcmp(argv[3], "--auto") == 0);
        if (!is_auto) {
            ensure_cache_dir();
            if (p != 0 && access(qs_cpath("auto_eco_prev"), F_OK) == 0) {
                // Usuário saiu manualmente da Economia automática (<30%): respeita até recarregar acima de 30%
                unlink(qs_cpath("auto_eco_prev"));
                FILE *fd = fopen(qs_cpath("auto_eco_dismissed"), "w");
                if (fd) {
                    fprintf(fd, "1\n");
                    fclose(fd);
                }
            } else if (p == 0) {
                unlink(qs_cpath("auto_eco_dismissed"));
            }
        }
        apply_power_profile(p);
        return 0;
    }

    if (strcmp(argv[1], "apply-power-profile") == 0) {
        apply_power_profile(get_power_profile());
        return 0;
    }

    if (strcmp(argv[1], "set-brightness") == 0 && argc >= 3) {
        int pct = atoi(argv[2]);
        set_brightness_pct(pct);
        return 0;
    }

    if (strcmp(argv[1], "brightness-up") == 0) {
        int delta = (argc >= 3) ? atoi(argv[2]) : 5;
        if (delta <= 0) delta = 5;
        int p = adjust_brightness(delta);
        printf("{\"brightness\":%d}\n", p);
        return 0;
    }

    if (strcmp(argv[1], "brightness-down") == 0) {
        int delta = (argc >= 3) ? atoi(argv[2]) : 5;
        if (delta <= 0) delta = 5;
        int p = adjust_brightness(-delta);
        printf("{\"brightness\":%d}\n", p);
        return 0;
    }

    if (strcmp(argv[1], "volume-up") == 0) {
        int delta = (argc >= 3) ? atoi(argv[2]) : 5;
        if (delta <= 0) delta = 5;
        int m = 0;
        int v = adjust_volume(delta, &m);
        printf("{\"volume\":%d,\"muted\":%d}\n", v, m);
        return 0;
    }

    if (strcmp(argv[1], "volume-down") == 0) {
        int delta = (argc >= 3) ? atoi(argv[2]) : 5;
        if (delta <= 0) delta = 5;
        int m = 0;
        int v = adjust_volume(-delta, &m);
        printf("{\"volume\":%d,\"muted\":%d}\n", v, m);
        return 0;
    }

    if (strcmp(argv[1], "toggle-wifi") == 0) {
        int r = system("qs-wifi toggle >/dev/null 2>&1");
        (void)r;
        return 0;
    }

    if (strcmp(argv[1], "toggle-bluetooth") == 0) {
        char cmd[1024];
        snprintf(cmd, sizeof(cmd), "%s toggle >/dev/null 2>&1", qs_tool_cpath("qs-bluetooth"));
        int r = system(cmd);
        (void)r;
        return 0;
    }

    if (strcmp(argv[1], "bluetooth-on") == 0) {
        char cmd[1024];
        snprintf(cmd, sizeof(cmd), "%s on >/dev/null 2>&1", qs_tool_cpath("qs-bluetooth"));
        int r = system(cmd);
        (void)r;
        return 0;
    }

    if (strcmp(argv[1], "bluetooth-off") == 0) {
        char cmd[1024];
        snprintf(cmd, sizeof(cmd), "%s off >/dev/null 2>&1", qs_tool_cpath("qs-bluetooth"));
        int r = system(cmd);
        (void)r;
        return 0;
    }

    if (strcmp(argv[1], "toggle-theme") == 0) {
        int r = system("wal-theme toggle >/dev/null 2>&1 &");
        (void)r;
        return 0;
    }

    if (strcmp(argv[1], "toggle-dnd") == 0) {
        toggle_dnd();
        return 0;
    }

    if (strcmp(argv[1], "touchpad-status") == 0) {
        printf("{\"touchpad\":%d}\n", get_touchpad_enabled());
        return 0;
    }

    if (strcmp(argv[1], "set-touchpad") == 0 && argc >= 3) {
        int tp = atoi(argv[2]) ? 1 : 0;
        apply_touchpad_enabled(tp);
        printf("{\"touchpad\":%d}\n", tp);
        return 0;
    }

    if (strcmp(argv[1], "toggle-touchpad") == 0) {
        int next = get_touchpad_enabled() ? 0 : 1;
        apply_touchpad_enabled(next);
        printf("{\"touchpad\":%d}\n", next);
        return 0;
    }

    if (strcmp(argv[1], "game-mode-status") == 0) {
        printf("{\"game_mode\":%d}\n", get_game_mode());
        return 0;
    }

    if (strcmp(argv[1], "set-game-mode") == 0 && argc >= 3) {
        int gm = atoi(argv[2]) ? 1 : 0;
        apply_game_mode(gm);
        printf("{\"game_mode\":%d}\n", gm);
        return 0;
    }

    if (strcmp(argv[1], "toggle-game-mode") == 0) {
        int next = get_game_mode() ? 0 : 1;
        apply_game_mode(next);
        printf("{\"game_mode\":%d}\n", next);
        return 0;
    }

    if (strcmp(argv[1], "apply-game-mode") == 0) {
        int gm = get_game_mode();
        if (gm == 1) {
            apply_game_mode(1);
        }
        printf("{\"game_mode\":%d}\n", gm);
        return 0;
    }

    if (strcmp(argv[1], "set-volume") == 0 && argc >= 3) {
        int pct = atoi(argv[2]);
        set_volume_pct(pct);
        return 0;
    }

    if (strcmp(argv[1], "toggle-mute") == 0) {
        toggle_mute();
        return 0;
    }

    if (strcmp(argv[1], "toggle-mic-mute") == 0) {
        (void)toggle_mic_mute();
        int m = 0;
        int v = get_mic_volume(&m);
        printf("{\"mic_muted\":%d,\"mic_volume\":%d}\n", m, v);
        return 0;
    }

    if (strcmp(argv[1], "mic-up") == 0) {
        int delta = (argc >= 3) ? parse_bounded_int(argv[2], 5, 1, 50) : 5;
        int m = 0;
        int v = adjust_mic_volume(delta, &m);
        printf("{\"mic_volume\":%d,\"mic_muted\":%d}\n", v, m);
        return 0;
    }

    if (strcmp(argv[1], "mic-down") == 0) {
        int delta = (argc >= 3) ? parse_bounded_int(argv[2], 5, 1, 50) : 5;
        int m = 0;
        int v = adjust_mic_volume(-delta, &m);
        printf("{\"mic_volume\":%d,\"mic_muted\":%d}\n", v, m);
        return 0;
    }

    if (strcmp(argv[1], "set-mic-volume") == 0 && argc >= 3) {
        int pct = parse_bounded_int(argv[2], 100, 0, 100);
        set_mic_volume_pct(pct);
        int m = get_mic_mute();
        printf("{\"mic_volume\":%d,\"mic_muted\":%d}\n", pct, m);
        return 0;
    }

    if (strcmp(argv[1], "mic-status") == 0) {
        int m = 0;
        int v = get_mic_volume(&m);
        printf("{\"mic_muted\":%d,\"mic_volume\":%d}\n", m, v);
        return 0;
    }

    print_status_json();
    return 0;
}
