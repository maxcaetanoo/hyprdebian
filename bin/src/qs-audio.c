#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <unistd.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/wait.h>

#define MAX_DEVICES 32
#define BUFFER_SIZE (128 * 1024)

typedef struct {
    char id[160];
    char device[128];
    char port[64];
    char description[128];
    int volume;
    int muted;
    int is_active;
    char type[32];
    char icon[16];
} AudioDevice;

static void escape_json_print(const char *s) {
    if (!s) return;
    for (const char *p = s; *p; p++) {
        if (*p == '"') printf("\\\"");
        else if (*p == '\\') printf("\\\\");
        else if (*p == '\n') printf("\\n");
        else if (*p == '\r') printf("\\r");
        else if (*p == '\t') printf("\\t");
        else putchar(*p);
    }
}

static const char *find_json_value(const char *json_start, const char *key, char *out, size_t out_sz) {
    out[0] = '\0';
    char search[128];
    snprintf(search, sizeof(search), "\"%s\":", key);
    const char *pos = strstr(json_start, search);
    if (!pos) return NULL;
    pos += strlen(search);
    while (*pos && isspace((unsigned char)*pos)) pos++;

    if (*pos == '"') {
        pos++;
        size_t i = 0;
        while (*pos && *pos != '"' && i < out_sz - 1) {
            if (*pos == '\\' && *(pos + 1)) pos++;
            out[i++] = *pos++;
        }
        out[i] = '\0';
        return pos;
    } else if (strncmp(pos, "true", 4) == 0) {
        snprintf(out, out_sz, "true");
        return pos + 4;
    } else if (strncmp(pos, "false", 5) == 0) {
        snprintf(out, out_sz, "false");
        return pos + 5;
    } else if (isdigit((unsigned char)*pos) || *pos == '-') {
        size_t i = 0;
        while (*pos && (isdigit((unsigned char)*pos) || *pos == '.' || *pos == '-') && i < out_sz - 1) {
            out[i++] = *pos++;
        }
        out[i] = '\0';
        return pos;
    }
    return pos;
}

static int parse_ports_or_device(const char *obj_str, int is_source, const char *default_name,
                                 AudioDevice *devices, int count, int max_devs) {
    char name[128] = {0};
    char desc[128] = {0};
    char active_port[64] = {0};
    char mute_str[16] = {0};
    char icon_name[64] = {0};
    char form_factor[64] = {0};
    char dev_class[64] = {0};

    find_json_value(obj_str, "name", name, sizeof(name));
    find_json_value(obj_str, "description", desc, sizeof(desc));
    find_json_value(obj_str, "active_port", active_port, sizeof(active_port));
    find_json_value(obj_str, "mute", mute_str, sizeof(mute_str));
    find_json_value(obj_str, "device.icon_name", icon_name, sizeof(icon_name));
    find_json_value(obj_str, "device.form_factor", form_factor, sizeof(form_factor));
    find_json_value(obj_str, "device.class", dev_class, sizeof(dev_class));

    if (name[0] == '\0') return count;
    if (is_source && (strcmp(dev_class, "monitor") == 0 || strstr(name, ".monitor") != NULL)) {
        return count;
    }

    int muted = (strcmp(mute_str, "true") == 0);
    int is_default = (default_name && strcmp(name, default_name) == 0);

    // Extract volume
    int volume = 100;
    const char *vp = strstr(obj_str, "\"value_percent\":");
    if (vp) {
        vp += strlen("\"value_percent\":");
        while (*vp && (*vp == ' ' || *vp == '"')) vp++;
        volume = atoi(vp);
        if (volume < 0) volume = 0;
        if (volume > 100) volume = 100;
    }

    // Check for "ports": [
    const char *ports_start = strstr(obj_str, "\"ports\":");
    int has_ports_block = 0;
    if (ports_start) {
        const char *arr_start = strchr(ports_start, '[');
        const char *arr_end = arr_start ? strchr(arr_start, ']') : NULL;
        if (arr_start && arr_end && (arr_end > arr_start + 1)) {
            has_ports_block = 1;
            const char *p = arr_start + 1;
            while (p < arr_end && count < max_devs) {
                const char *p_obj_start = strchr(p, '{');
                if (!p_obj_start || p_obj_start > arr_end) break;
                const char *p_obj_end = strchr(p_obj_start, '}');
                if (!p_obj_end || p_obj_end > arr_end) break;

                size_t p_len = p_obj_end - p_obj_start + 1;
                char *p_str = malloc(p_len + 1);
                if (!p_str) break;
                memcpy(p_str, p_obj_start, p_len);
                p_str[p_len] = '\0';

                char port_name[64] = {0};
                char port_desc[64] = {0};
                char port_type[32] = {0};
                char port_avail[64] = {0};
                find_json_value(p_str, "name", port_name, sizeof(port_name));
                find_json_value(p_str, "description", port_desc, sizeof(port_desc));
                find_json_value(p_str, "type", port_type, sizeof(port_type));
                find_json_value(p_str, "availability", port_avail, sizeof(port_avail));
                free(p_str);

                int is_port_active = (is_default && strcmp(active_port, port_name) == 0);

                // FILTRO: Se o cabo não estiver conectado ("not available" / "no") e não for ativo, ignora!
                if (!is_port_active && (strcasecmp(port_avail, "not available") == 0 || strcasecmp(port_avail, "no") == 0)) {
                    p = p_obj_end + 1;
                    continue;
                }

                if (port_name[0] != '\0') {
                    AudioDevice *dev = &devices[count];
                    snprintf(dev->id, sizeof(dev->id), "%.95s:%.63s", name, port_name);
                    snprintf(dev->device, sizeof(dev->device), "%s", name);
                    snprintf(dev->port, sizeof(dev->port), "%s", port_name);
                    dev->volume = volume;
                    dev->muted = muted;
                    dev->is_active = is_port_active;

                    if (is_source) {
                        if (strncmp(name, "bluez_input", 11) == 0 && desc[0] != '\0') {
                            snprintf(dev->description, sizeof(dev->description), "%s", desc);
                            snprintf(dev->type, sizeof(dev->type), "headset_mic");
                            snprintf(dev->icon, sizeof(dev->icon), "󰍬");
                        } else if (strcasestr(port_name, "internal") || strcasestr(port_desc, "internal")) {
                            snprintf(dev->description, sizeof(dev->description), "Internal Microphone");
                            snprintf(dev->type, sizeof(dev->type), "mic");
                            snprintf(dev->icon, sizeof(dev->icon), "󰍬");
                        } else {
                            snprintf(dev->description, sizeof(dev->description), "%s", desc[0] ? desc : "Headset / External Mic");
                            snprintf(dev->type, sizeof(dev->type), "headset_mic");
                            snprintf(dev->icon, sizeof(dev->icon), "󰍬");
                        }
                    } else {
                        if (strncmp(name, "bluez_output", 12) == 0 && desc[0] != '\0') {
                            snprintf(dev->description, sizeof(dev->description), "%s", desc);
                            snprintf(dev->type, sizeof(dev->type), "headphones");
                            snprintf(dev->icon, sizeof(dev->icon), "󰋋");
                        } else if (strncmp(name, "alsa_output.usb", 15) == 0 && desc[0] != '\0') {
                            snprintf(dev->description, sizeof(dev->description), "%s", desc);
                            snprintf(dev->type, sizeof(dev->type), "headphones");
                            snprintf(dev->icon, sizeof(dev->icon), "󰋋");
                        } else if (strcasestr(port_name, "speaker") || strcasestr(port_desc, "speaker") || strcasecmp(port_type, "Speaker") == 0) {
                            snprintf(dev->description, sizeof(dev->description), "Speakers");
                            snprintf(dev->type, sizeof(dev->type), "speaker");
                            snprintf(dev->icon, sizeof(dev->icon), "󰕾");
                        } else if (strcasestr(port_name, "headphone") || strcasestr(port_desc, "headphone") || strcasecmp(port_type, "Headphones") == 0) {
                            snprintf(dev->description, sizeof(dev->description), "Headphones");
                            snprintf(dev->type, sizeof(dev->type), "headphones");
                            snprintf(dev->icon, sizeof(dev->icon), "󰋋");
                        } else {
                            snprintf(dev->description, sizeof(dev->description), "%s", desc[0] ? desc : (port_desc[0] ? port_desc : port_name));
                            snprintf(dev->type, sizeof(dev->type), "speaker");
                            snprintf(dev->icon, sizeof(dev->icon), "󰕾");
                        }
                    }
                    count++;
                }
                p = p_obj_end + 1;
            }
        }
    }

    if (!has_ports_block && count < max_devs) {
        AudioDevice *dev = &devices[count];
        snprintf(dev->id, sizeof(dev->id), "%s", name);
        snprintf(dev->device, sizeof(dev->device), "%s", name);
        dev->port[0] = '\0';
        snprintf(dev->description, sizeof(dev->description), "%s", desc[0] ? desc : name);
        dev->volume = volume;
        dev->muted = muted;
        dev->is_active = is_default;

        if (is_source) {
            snprintf(dev->type, sizeof(dev->type), "mic");
            snprintf(dev->icon, sizeof(dev->icon), "󰍬");
        } else {
            if (strstr(name, "bluez") || strstr(form_factor, "headset") || strstr(icon_name, "headphones")) {
                snprintf(dev->type, sizeof(dev->type), "headphones");
                snprintf(dev->icon, sizeof(dev->icon), "󰋋");
            } else if (strstr(name, "hdmi") || strstr(icon_name, "video-display")) {
                snprintf(dev->type, sizeof(dev->type), "hdmi");
                snprintf(dev->icon, sizeof(dev->icon), "󰡁");
            } else {
                snprintf(dev->type, sizeof(dev->type), "speaker");
                snprintf(dev->icon, sizeof(dev->icon), "󰕾");
            }
        }
        count++;
    }

    return count;
}

typedef struct {
    char *const *argv;
    char *buf;
    size_t buf_sz;
    size_t len;
    int fd;
    pid_t pid;
} AudioParallelCmd;

// Executa todas as consultas pactl em paralelo sem /bin/sh (4x mais rápido)
static void run_parallel_audio_cmds(AudioParallelCmd *cmds, int count) {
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

        int pr = poll(pfds, (nfds_t)nfds, 2000);
        if (pr <= 0) break;

        for (int k = 0; k < nfds; k++) {
            if (pfds[k].revents & (POLLIN | POLLHUP | POLLERR)) {
                int idx = map_idx[k];
                AudioParallelCmd *c = &cmds[idx];
                char tmp[4096];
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
        while (cmds[i].len > 0 && (cmds[i].buf[cmds[i].len - 1] == '\n' ||
                                   cmds[i].buf[cmds[i].len - 1] == '\r' ||
                                   cmds[i].buf[cmds[i].len - 1] == ' ')) {
            cmds[i].buf[--cmds[i].len] = '\0';
        }
    }
}

static void print_status_json(void) {
    char def_sink[128] = {0};
    char def_source[128] = {0};

    char *sinks_buf = malloc(BUFFER_SIZE);
    char *sources_buf = malloc(BUFFER_SIZE);
    if (!sinks_buf || !sources_buf) {
        if (sinks_buf) free(sinks_buf);
        if (sources_buf) free(sources_buf);
        printf("{\"default_sink\":\"\",\"default_source\":\"\",\"sinks\":[],\"sources\":[]}\n");
        return;
    }

    char *argv_dsink[]   = {"pactl", "get-default-sink", NULL};
    char *argv_dsrc[]    = {"pactl", "get-default-source", NULL};
    char *argv_sinks[]   = {"pactl", "-f", "json", "list", "sinks", NULL};
    char *argv_sources[] = {"pactl", "-f", "json", "list", "sources", NULL};

    AudioParallelCmd cmds[4] = {
        {argv_dsink,   def_sink,    sizeof(def_sink),   0, -1, -1},
        {argv_dsrc,    def_source,  sizeof(def_source), 0, -1, -1},
        {argv_sinks,   sinks_buf,   BUFFER_SIZE,        0, -1, -1},
        {argv_sources, sources_buf, BUFFER_SIZE,        0, -1, -1}
    };
    run_parallel_audio_cmds(cmds, 4);

    AudioDevice sinks[MAX_DEVICES];
    AudioDevice sources[MAX_DEVICES];
    int sink_count = 0;
    int source_count = 0;

    // Parse sinks
    const char *p = sinks_buf;
    while (*p && sink_count < MAX_DEVICES) {
        const char *obj_start = strchr(p, '{');
        if (!obj_start) break;
        int depth = 1;
        const char *obj_end = obj_start + 1;
        while (*obj_end && depth > 0) {
            if (*obj_end == '{') depth++;
            else if (*obj_end == '}') depth--;
            obj_end++;
        }
        size_t obj_len = obj_end - obj_start;
        char *obj_str = malloc(obj_len + 1);
        if (!obj_str) break;
        memcpy(obj_str, obj_start, obj_len);
        obj_str[obj_len] = '\0';

        sink_count = parse_ports_or_device(obj_str, 0, def_sink, sinks, sink_count, MAX_DEVICES);
        free(obj_str);
        p = obj_end;
    }

    // Parse sources
    p = sources_buf;
    while (*p && source_count < MAX_DEVICES) {
        const char *obj_start = strchr(p, '{');
        if (!obj_start) break;
        int depth = 1;
        const char *obj_end = obj_start + 1;
        while (*obj_end && depth > 0) {
            if (*obj_end == '{') depth++;
            else if (*obj_end == '}') depth--;
            obj_end++;
        }
        size_t obj_len = obj_end - obj_start;
        char *obj_str = malloc(obj_len + 1);
        if (!obj_str) break;
        memcpy(obj_str, obj_start, obj_len);
        obj_str[obj_len] = '\0';

        source_count = parse_ports_or_device(obj_str, 1, def_source, sources, source_count, MAX_DEVICES);
        free(obj_str);
        p = obj_end;
    }

    free(sinks_buf);
    free(sources_buf);

    printf("{\"default_sink\":\"");
    escape_json_print(def_sink);
    printf("\",\"default_source\":\"");
    escape_json_print(def_source);
    printf("\",\"sinks\":[");
    for (int i = 0; i < sink_count; i++) {
        if (i > 0) printf(",");
        printf("{\"id\":\"");
        escape_json_print(sinks[i].id);
        printf("\",\"device\":\"");
        escape_json_print(sinks[i].device);
        printf("\",\"port\":\"");
        escape_json_print(sinks[i].port);
        printf("\",\"description\":\"");
        escape_json_print(sinks[i].description);
        printf("\",\"volume\":%d,\"muted\":%d,\"is_active\":%d,\"type\":\"%s\",\"icon\":\"%s\"}",
               sinks[i].volume, sinks[i].muted, sinks[i].is_active, sinks[i].type, sinks[i].icon);
    }
    printf("],\"sources\":[");
    for (int i = 0; i < source_count; i++) {
        if (i > 0) printf(",");
        printf("{\"id\":\"");
        escape_json_print(sources[i].id);
        printf("\",\"device\":\"");
        escape_json_print(sources[i].device);
        printf("\",\"port\":\"");
        escape_json_print(sources[i].port);
        printf("\",\"description\":\"");
        escape_json_print(sources[i].description);
        printf("\",\"volume\":%d,\"muted\":%d,\"is_active\":%d,\"type\":\"%s\",\"icon\":\"%s\"}",
               sources[i].volume, sources[i].muted, sources[i].is_active, sources[i].type, sources[i].icon);
    }
    printf("]}\n");
}

int main(int argc, char *argv[]) {
    if (argc <= 1 || strcmp(argv[1], "status") == 0 || strcmp(argv[1], "list") == 0) {
        print_status_json();
        return 0;
    }

    // Subcomando: select-sink <device> [port]
    if (strcmp(argv[1], "select-sink") == 0) {
        if (argc < 3) return 1;
        char cmd[256];
        snprintf(cmd, sizeof(cmd), "pactl set-default-sink '%s' 2>/dev/null", argv[2]);
        system(cmd);
        if (argc >= 4 && argv[3][0] != '\0') {
            snprintf(cmd, sizeof(cmd), "pactl set-sink-port '%s' '%s' 2>/dev/null", argv[2], argv[3]);
            system(cmd);
        }
        return 0;
    }

    // Subcomando: select-source <device> [port]
    if (strcmp(argv[1], "select-source") == 0) {
        if (argc < 3) return 1;
        char cmd[256];
        snprintf(cmd, sizeof(cmd), "pactl set-default-source '%s' 2>/dev/null", argv[2]);
        system(cmd);
        if (argc >= 4 && argv[3][0] != '\0') {
            snprintf(cmd, sizeof(cmd), "pactl set-source-port '%s' '%s' 2>/dev/null", argv[2], argv[3]);
            system(cmd);
        }
        return 0;
    }

    // Subcomando: set-default-sink <name> (retrocompatibilidade)
    if (strcmp(argv[1], "set-default-sink") == 0) {
        if (argc < 3) return 1;
        char cmd[256];
        snprintf(cmd, sizeof(cmd), "pactl set-default-sink '%s' 2>/dev/null", argv[2]);
        system(cmd);
        return 0;
    }

    // Subcomando: set-default-source <name> (retrocompatibilidade)
    if (strcmp(argv[1], "set-default-source") == 0) {
        if (argc < 3) return 1;
        char cmd[256];
        snprintf(cmd, sizeof(cmd), "pactl set-default-source '%s' 2>/dev/null", argv[2]);
        system(cmd);
        return 0;
    }

    // Subcomando: set-sink-volume <name> <pct>
    if (strcmp(argv[1], "set-sink-volume") == 0) {
        if (argc < 4) return 1;
        int pct = atoi(argv[3]);
        if (pct < 0) pct = 0;
        if (pct > 100) pct = 100;
        char cmd[256];
        snprintf(cmd, sizeof(cmd), "pactl set-sink-volume '%s' %d%% 2>/dev/null", argv[2], pct);
        system(cmd);
        return 0;
    }

    // Subcomando: toggle-sink-mute <name>
    if (strcmp(argv[1], "toggle-sink-mute") == 0) {
        if (argc < 3) return 1;
        char cmd[256];
        snprintf(cmd, sizeof(cmd), "pactl set-sink-mute '%s' toggle 2>/dev/null", argv[2]);
        system(cmd);
        return 0;
    }

    // Subcomando: set-source-volume <name> <pct>
    if (strcmp(argv[1], "set-source-volume") == 0) {
        if (argc < 4) return 1;
        int pct = atoi(argv[3]);
        if (pct < 0) pct = 0;
        if (pct > 100) pct = 100;
        char cmd[256];
        snprintf(cmd, sizeof(cmd), "pactl set-source-volume '%s' %d%% 2>/dev/null", argv[2], pct);
        system(cmd);
        return 0;
    }

    // Subcomando: toggle-source-mute <name>
    if (strcmp(argv[1], "toggle-source-mute") == 0) {
        if (argc < 3) return 1;
        char cmd[256];
        snprintf(cmd, sizeof(cmd), "pactl set-source-mute '%s' toggle 2>/dev/null", argv[2]);
        system(cmd);
        return 0;
    }

    // Subcomando: test-sink <device> [port]
    if (strcmp(argv[1], "test-sink") == 0) {
        if (argc < 3) return 1;
        char cmd[512];
        if (argc >= 4 && argv[3][0] != '\0') {
            snprintf(cmd, sizeof(cmd), "pactl set-sink-port '%s' '%s' 2>/dev/null", argv[2], argv[3]);
            system(cmd);
        }
        snprintf(cmd, sizeof(cmd),
            "pw-play --target '%s' /usr/share/sounds/freedesktop/stereo/bell.oga 2>/dev/null || "
            "pw-play --target '%s' /usr/share/sounds/freedesktop/stereo/complete.oga 2>/dev/null",
            argv[2], argv[2]);
        system(cmd);
        return 0;
    }

    // Subcomando: test-source <device> [port]
    if (strcmp(argv[1], "test-source") == 0) {
        if (argc < 3) return 1;
        char cmd[512];
        if (argc >= 4 && argv[3][0] != '\0') {
            snprintf(cmd, sizeof(cmd), "pactl set-source-port '%s' '%s' 2>/dev/null", argv[2], argv[3]);
            system(cmd);
        }
        // Grava 2 segundos do microfone e reproduz de volta imediatamente
        snprintf(cmd, sizeof(cmd),
            "timeout 2 pw-record --target '%s' /tmp/qs_mic_test.wav 2>/dev/null && "
            "pw-play /tmp/qs_mic_test.wav 2>/dev/null; "
            "rm -f /tmp/qs_mic_test.wav 2>/dev/null",
            argv[2]);
        system(cmd);
        return 0;
    }

    return 0;
}
