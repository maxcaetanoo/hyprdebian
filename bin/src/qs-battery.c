#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/wait.h>
#include <systemd/sd-bus.h>
#include <time.h>
#include <unistd.h>

#include "qs-paths.h"

#define AUTO_ECO_THRESHOLD 30
#define MAX_SYS_CELLS 8
#define MAX_EXT_DEVICES 32

typedef struct {
    char id[64];
    char model[128];
    char status[32];
    int percent;
    int charging;
    int full;
} SysBatteryCell;

typedef struct {
    char id[96];
    char mac[32];
    char source[32];
    char kind[32];
    char name[128];
    char icon[64];
    char status[32];
    int percent;
    int has_percent;
    double watts;
    int charging;
    int full;
    int connected;
} ExtBatteryDevice;

static int read_int_file(const char *path) {
    if (!path) return -1;
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    int val = -1;
    if (fscanf(f, "%d", &val) != 1) val = -1;
    fclose(f);
    return val;
}

static int read_str_file(const char *path, char *out, size_t cap) {
    if (!path || !out || cap == 0) return -1;
    out[0] = '\0';
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    if (!fgets(out, (int)cap, f)) {
        fclose(f);
        out[0] = '\0';
        return -1;
    }
    fclose(f);
    size_t len = strlen(out);
    while (len > 0 && (out[len - 1] == '\n' || out[len - 1] == '\r' ||
                       isspace((unsigned char)out[len - 1]))) {
        out[--len] = '\0';
    }
    return 0;
}

static void write_int_file(const char *path, int val) {
    if (!path) return;
    FILE *f = fopen(path, "w");
    if (!f) return;
    fprintf(f, "%d\n", val);
    fclose(f);
}

static void print_json_escaped(const char *s) {
    if (!s) return;
    for (size_t i = 0; s[i] != '\0'; i++) {
        unsigned char c = (unsigned char)s[i];
        switch (c) {
            case '"': fputs("\\\"", stdout); break;
            case '\\': fputs("\\\\", stdout); break;
            case '\b': fputs("\\b", stdout); break;
            case '\f': fputs("\\f", stdout); break;
            case '\n': fputs("\\n", stdout); break;
            case '\r': fputs("\\r", stdout); break;
            case '\t': fputs("\\t", stdout); break;
            default:
                if (c < 0x20) {
                    fprintf(stdout, "\\u%04x", (unsigned int)c);
                } else {
                    putchar((int)c);
                }
                break;
        }
    }
}

static int str_contains_icase(const char *haystack, const char *needle) {
    if (!haystack || !needle || !needle[0]) return 0;
    size_t nlen = strlen(needle);
    for (size_t i = 0; haystack[i] != '\0'; i++) {
        if (strncasecmp(haystack + i, needle, nlen) == 0) {
            return 1;
        }
    }
    return 0;
}

static int extract_mac(const char *src, char *out, size_t cap) {
    if (!src || !out || cap < 18) return 0;
    out[0] = '\0';
    size_t len = strlen(src);
    if (len < 17) return 0;

    for (size_t i = 0; i + 17 <= len; i++) {
        int ok = 1;
        for (int p = 0; p < 17; p++) {
            char ch = src[i + (size_t)p];
            if ((p % 3) == 2) {
                if (ch != ':' && ch != '-' && ch != '_') {
                    ok = 0;
                    break;
                }
            } else {
                if (!isxdigit((unsigned char)ch)) {
                    ok = 0;
                    break;
                }
            }
        }
        if (ok) {
            for (int p = 0; p < 17; p++) {
                char ch = src[i + (size_t)p];
                if ((p % 3) == 2) {
                    out[p] = ':';
                } else {
                    out[p] = (char)toupper((unsigned char)ch);
                }
            }
            out[17] = '\0';
            return 1;
        }
    }
    return 0;
}

static void infer_kind_and_icon(const char *name, const char *raw_id, const char *hint_icon,
                                char *out_kind, size_t kind_cap,
                                char *out_icon, size_t icon_cap) {
    const char *k = "peripheral";
    const char *ic = (hint_icon && hint_icon[0]) ? hint_icon : "battery";

    if (str_contains_icase(name, "earbud") || str_contains_icase(name, "buds") ||
        str_contains_icase(name, "airpod") || str_contains_icase(name, "ep10") ||
        str_contains_icase(name, "tws") || str_contains_icase(name, "pods") ||
        str_contains_icase(name, "dots") || str_contains_icase(name, "bass")) {
        k = "earbuds";
        ic = "audio-headset";
    } else if (str_contains_icase(hint_icon, "speaker") || str_contains_icase(name, "speaker") ||
               str_contains_icase(name, "soundbar") || str_contains_icase(name, "jbl") ||
               str_contains_icase(name, "boombox") || str_contains_icase(name, "echo")) {
        k = "speaker";
        ic = "audio-speakers";
    } else if (str_contains_icase(hint_icon, "audio") || str_contains_icase(hint_icon, "headset") ||
               str_contains_icase(hint_icon, "headphone") || str_contains_icase(name, "headset") ||
               str_contains_icase(name, "headphone") || str_contains_icase(name, "fone") ||
               str_contains_icase(name, "xm4") || str_contains_icase(name, "xm5")) {
        k = "headset";
        ic = "audio-headset";
    } else if (str_contains_icase(hint_icon, "gaming") || str_contains_icase(name, "controller") ||
               str_contains_icase(name, "gamepad") || str_contains_icase(name, "dualsense") ||
               str_contains_icase(name, "dualshock") || str_contains_icase(name, "xbox") ||
               str_contains_icase(name, "joy-con") || str_contains_icase(name, "joycon") ||
               str_contains_icase(name, "8bitdo") || str_contains_icase(name, "joystick") ||
               str_contains_icase(raw_id, "sony_controller") || str_contains_icase(raw_id, "nintendo")) {
        k = "gamepad";
        ic = "input-gaming";
    } else if (str_contains_icase(raw_id, "ups") || str_contains_icase(name, "ups") ||
               str_contains_icase(name, "nobreak") || str_contains_icase(name, "powerbank") ||
               str_contains_icase(name, "power bank") || str_contains_icase(name, "magsafe") ||
               str_contains_icase(name, "battery pack") || str_contains_icase(name, "external")) {
        k = "powerbank";
        ic = "battery";
    } else if (str_contains_icase(hint_icon, "watch") || str_contains_icase(name, "watch") ||
               str_contains_icase(name, "mi band") || str_contains_icase(name, "garmin")) {
        k = "watch";
        ic = "battery";
    } else if (str_contains_icase(hint_icon, "mouse") || str_contains_icase(name, "mouse") ||
               str_contains_icase(raw_id, "mouse")) {
        k = "mouse";
        ic = "input-mouse";
    } else if (str_contains_icase(hint_icon, "keyboard") || str_contains_icase(name, "keyboard") ||
               str_contains_icase(name, "teclado") || str_contains_icase(name, "keychron") ||
               str_contains_icase(raw_id, "kbd")) {
        k = "keyboard";
        ic = "input-keyboard";
    } else if (str_contains_icase(hint_icon, "tablet") || str_contains_icase(name, "wacom") ||
               str_contains_icase(name, "stylus") || str_contains_icase(name, "pen") ||
               str_contains_icase(name, "ipad")) {
        k = "tablet";
        ic = "input-tablet";
    } else if (str_contains_icase(hint_icon, "phone") || str_contains_icase(name, "phone") ||
               str_contains_icase(name, "iphone") || str_contains_icase(name, "android") ||
               str_contains_icase(name, "pixel") || str_contains_icase(name, "galaxy")) {
        k = "phone";
        ic = "phone";
    }

    snprintf(out_kind, kind_cap, "%s", k);
    snprintf(out_icon, icon_cap, "%s", ic);
}

// Dispara qs-control set-power-profile <profile> --auto de forma desacoplada (double-fork, sem zumbis, sem segurar stdout)
static void spawn_power_profile_async(int target_profile) {
    char ctrl_bin[512] = {0};
    if (qs_bin_path(ctrl_bin, sizeof(ctrl_bin), "qs-control") != 0 || access(ctrl_bin, X_OK) != 0) {
        return;
    }

    char arg_prof[16] = {0};
    snprintf(arg_prof, sizeof(arg_prof), "%d", target_profile);

    pid_t pid = fork();
    if (pid < 0) {
        return;
    }
    if (pid == 0) {
        setsid();
        pid_t pid2 = fork();
        if (pid2 != 0) {
            _exit(0);
        }
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            if (devnull > STDERR_FILENO) {
                close(devnull);
            }
        }
        execl(ctrl_bin, "qs-control", "set-power-profile", arg_prof, "--auto", (char *)NULL);
        _exit(127);
    }

    // Recolhe imediatamente o filho intermediário (evita processo zumbi)
    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
    }
}

// Gerencia a transição automática de Economia de Energia (< 30% entra automaticamente; > 30% sai e restaura o perfil anterior)
static void handle_auto_power_saver(int pct, int has_battery) {
    if (!has_battery) return;

    qs_ensure_cache_dir();

    // Não interfere enquanto o Modo Jogo estiver ativo
    if (read_int_file(qs_cpath("game_mode")) == 1) return;

    const char *prev_path = qs_cpath("auto_eco_prev");
    const char *dismiss_path = qs_cpath("auto_eco_dismissed");
    const char *prof_path = qs_cpath("power_profile");

    int cur_prof = read_int_file(prof_path);
    if (cur_prof < 0 || cur_prof > 2) cur_prof = 1;

    if (pct < AUTO_ECO_THRESHOLD) {
        // Abaixo de 30%: entra automaticamente em Economia (0) preservando o perfil anterior
        if (access(prev_path, F_OK) == 0 || access(dismiss_path, F_OK) == 0) {
            return;
        }
        if (cur_prof != 0) {
            write_int_file(prev_path, cur_prof);
            spawn_power_profile_async(0);
        }
    } else if (pct > AUTO_ECO_THRESHOLD) {
        // Acima de 30%: rearma detecção e sai automaticamente da Economia se foi ativada por bateria baixa
        if (access(dismiss_path, F_OK) == 0) {
            unlink(dismiss_path);
        }
        int prev_prof = read_int_file(prev_path);
        if (prev_prof >= 0) {
            unlink(prev_path);
            if (prev_prof < 1 || prev_prof > 2) prev_prof = 1;
            if (cur_prof == 0) {
                spawn_power_profile_async(prev_prof);
            }
        }
    }
}

static int collect_bluez_devices(ExtBatteryDevice *out_devs, int max_devs) {
    if (!out_devs || max_devs <= 0) return 0;

    sd_bus *bus = NULL;
    sd_bus_error err = SD_BUS_ERROR_NULL;
    sd_bus_message *reply = NULL;
    int count = 0;

    if (sd_bus_open_system(&bus) < 0 || !bus) goto cleanup;

    if (sd_bus_call_method(bus, "org.bluez", "/",
                           "org.freedesktop.DBus.ObjectManager", "GetManagedObjects",
                           &err, &reply, "") < 0) {
        goto cleanup;
    }

    if (sd_bus_message_enter_container(reply, 'a', "{oa{sa{sv}}}") < 0) goto cleanup;

    while (sd_bus_message_enter_container(reply, 'e', "oa{sa{sv}}") > 0) {
        const char *obj_path = NULL;
        if (sd_bus_message_read(reply, "o", &obj_path) < 0) goto cleanup;

        int has_device = 0;
        int connected = 0;
        int dev_battery = -1;
        char mac[32] = {0};
        char alias[128] = {0};
        char name[128] = {0};
        char icon_hint[64] = {0};

        if (sd_bus_message_enter_container(reply, 'a', "{sa{sv}}") < 0) goto cleanup;

        while (sd_bus_message_enter_container(reply, 'e', "sa{sv}") > 0) {
            const char *iface = NULL;
            if (sd_bus_message_read(reply, "s", &iface) < 0) goto cleanup;

            if (strcmp(iface, "org.bluez.Device1") == 0) {
                has_device = 1;
                if (sd_bus_message_enter_container(reply, 'a', "{sv}") < 0) goto cleanup;
                while (sd_bus_message_enter_container(reply, 'e', "sv") > 0) {
                    const char *prop = NULL;
                    if (sd_bus_message_read(reply, "s", &prop) < 0) goto cleanup;

                    if (strcmp(prop, "Address") == 0) {
                        const char *s = NULL;
                        if (sd_bus_message_enter_container(reply, 'v', "s") >= 0) {
                            if (sd_bus_message_read(reply, "s", &s) >= 0 && s) {
                                snprintf(mac, sizeof(mac), "%s", s);
                            }
                            sd_bus_message_exit_container(reply);
                        }
                    } else if (strcmp(prop, "Alias") == 0) {
                        const char *s = NULL;
                        if (sd_bus_message_enter_container(reply, 'v', "s") >= 0) {
                            if (sd_bus_message_read(reply, "s", &s) >= 0 && s) {
                                snprintf(alias, sizeof(alias), "%s", s);
                            }
                            sd_bus_message_exit_container(reply);
                        }
                    } else if (strcmp(prop, "Name") == 0) {
                        const char *s = NULL;
                        if (sd_bus_message_enter_container(reply, 'v', "s") >= 0) {
                            if (sd_bus_message_read(reply, "s", &s) >= 0 && s) {
                                snprintf(name, sizeof(name), "%s", s);
                            }
                            sd_bus_message_exit_container(reply);
                        }
                    } else if (strcmp(prop, "Icon") == 0) {
                        const char *s = NULL;
                        if (sd_bus_message_enter_container(reply, 'v', "s") >= 0) {
                            if (sd_bus_message_read(reply, "s", &s) >= 0 && s && s[0] != '\0') {
                                snprintf(icon_hint, sizeof(icon_hint), "%s", s);
                            }
                            sd_bus_message_exit_container(reply);
                        }
                    } else if (strcmp(prop, "Connected") == 0) {
                        int b = 0;
                        if (sd_bus_message_enter_container(reply, 'v', "b") >= 0) {
                            sd_bus_message_read(reply, "b", &b);
                            sd_bus_message_exit_container(reply);
                            connected = b ? 1 : 0;
                        }
                    } else {
                        sd_bus_message_skip(reply, "v");
                    }
                    sd_bus_message_exit_container(reply);
                }
                sd_bus_message_exit_container(reply);
            } else if (strcmp(iface, "org.bluez.Battery1") == 0) {
                if (sd_bus_message_enter_container(reply, 'a', "{sv}") < 0) goto cleanup;
                while (sd_bus_message_enter_container(reply, 'e', "sv") > 0) {
                    const char *prop = NULL;
                    if (sd_bus_message_read(reply, "s", &prop) < 0) goto cleanup;
                    if (strcmp(prop, "Percentage") == 0) {
                        uint8_t pct = 0;
                        if (sd_bus_message_enter_container(reply, 'v', "y") >= 0) {
                            if (sd_bus_message_read(reply, "y", &pct) >= 0) {
                                dev_battery = (int)pct;
                            }
                            sd_bus_message_exit_container(reply);
                        }
                    } else {
                        sd_bus_message_skip(reply, "v");
                    }
                    sd_bus_message_exit_container(reply);
                }
                sd_bus_message_exit_container(reply);
            } else {
                sd_bus_message_skip(reply, "a{sv}");
            }

            sd_bus_message_exit_container(reply);
        }
        sd_bus_message_exit_container(reply);
        sd_bus_message_exit_container(reply);

        if (has_device && connected && dev_battery >= 0 && dev_battery <= 100 &&
            mac[0] != '\0' && count < max_devs) {
            ExtBatteryDevice *d = &out_devs[count];
            memset(d, 0, sizeof(*d));
            char norm_mac[32] = {0};
            if (!extract_mac(mac, norm_mac, sizeof(norm_mac))) {
                snprintf(norm_mac, sizeof(norm_mac), "%.31s", mac);
            }
            snprintf(d->mac, sizeof(d->mac), "%s", norm_mac);
            snprintf(d->id, sizeof(d->id), "bt:%s", norm_mac);
            snprintf(d->source, sizeof(d->source), "bluetooth");
            const char *friendly = (alias[0] != '\0') ? alias : ((name[0] != '\0') ? name : norm_mac);
            snprintf(d->name, sizeof(d->name), "%.127s", friendly);
            infer_kind_and_icon(d->name, norm_mac, icon_hint,
                                d->kind, sizeof(d->kind), d->icon, sizeof(d->icon));
            d->percent = dev_battery;
            d->has_percent = 1;
            d->charging = 0;
            d->full = 0;
            snprintf(d->status, sizeof(d->status), "Discharging");
            d->connected = 1;
            count++;
        }
    }
    sd_bus_message_exit_container(reply);

cleanup:
    if (reply) {
        sd_bus_message_unref(reply);
        reply = NULL;
    }
    sd_bus_error_free(&err);
    if (bus) {
        sd_bus_flush_close_unref(bus);
        bus = NULL;
    }
    return count;
}

static int descriptor_contains_bytes(const uint8_t *buf, size_t len, const uint8_t *needle, size_t nlen) {
    if (!buf || !needle || nlen == 0 || len < nlen) return 0;
    for (size_t i = 0; i <= len - nlen; i++) {
        if (memcmp(buf + i, needle, nlen) == 0) return 1;
    }
    return 0;
}

static int hidraw_supports_compx_08(const char *hid_sys_dir) {
    char desc_path[512] = {0};
    snprintf(desc_path, sizeof(desc_path), "%.460s/device/report_descriptor", hid_sys_dir);
    int fd = open(desc_path, O_RDONLY);
    if (fd < 0) return 0;

    uint8_t desc[2048] = {0};
    ssize_t n = read(fd, desc, sizeof(desc));
    close(fd);
    if (n <= 0) return 0;

    static const uint8_t usage_ff02[] = {0x06, 0x02, 0xFF};
    static const uint8_t rep_id_08[] = {0x85, 0x08};
    static const uint8_t rep_cnt_16[] = {0x95, 0x10};
    return descriptor_contains_bytes(desc, (size_t)n, usage_ff02, sizeof(usage_ff02)) &&
           descriptor_contains_bytes(desc, (size_t)n, rep_id_08, sizeof(rep_id_08)) &&
           descriptor_contains_bytes(desc, (size_t)n, rep_cnt_16, sizeof(rep_cnt_16));
}

static long long monotonic_ms(void) {
    struct timespec ts = {0};
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000LL + (long long)(ts.tv_nsec / 1000000LL);
}

static int query_compx_08_battery(const char *dev_path, int is_wired_capable,
                                  int *out_pct, int *out_charging, int *out_full) {
    int fd = open(dev_path, O_RDWR | O_NONBLOCK);
    if (fd < 0) return 0;

    // Drena quaisquer relatórios antigos pendentes antes da consulta
    uint8_t drain[64] = {0};
    while (read(fd, drain, sizeof(drain)) > 0) {}

    // Protocolo Compx 17 bytes: Report ID 0x08, Cmd 0x04, Checksum (0x55 - sum(0..15)) & 0xFF
    uint8_t req[17] = {0};
    req[0] = 0x08;
    req[1] = 0x04;
    uint8_t sum = 0;
    for (int i = 0; i < 16; i++) sum = (uint8_t)(sum + req[i]);
    req[16] = (uint8_t)(0x55 - sum);

    if (write(fd, req, sizeof(req)) != (ssize_t)sizeof(req)) {
        close(fd);
        return 0;
    }

    long long deadline = monotonic_ms() + 180;
    int found = 0;
    while (monotonic_ms() < deadline) {
        long long rem = deadline - monotonic_ms();
        if (rem <= 0) break;

        struct pollfd pfd = { .fd = fd, .events = POLLIN, .revents = 0 };
        int pr = poll(&pfd, 1, (int)rem);
        if (pr <= 0 || !(pfd.revents & POLLIN)) break;

        uint8_t resp[64] = {0};
        ssize_t rn = read(fd, resp, sizeof(resp));
        if (rn < 17) continue;
        if (resp[0] != 0x08 || resp[1] != 0x04) continue;

        uint8_t rsum = 0;
        for (int i = 0; i < 17; i++) rsum = (uint8_t)(rsum + resp[i]);
        if (rsum != 0x55) continue;

        int status = (int)resp[5];
        int pct = (int)resp[6];
        int chg = (resp[7] == 1) ? 1 : 0;
        int mv = ((int)resp[8] << 8) | (int)resp[9];

        if (pct < 1 || pct > 100) continue;
        if (status != 0x02 && !is_wired_capable && !chg && mv < 2000) continue;

        *out_pct = pct;
        *out_charging = chg;
        *out_full = (pct >= 100 && !chg && is_wired_capable) ? 1 : 0;
        found = 1;
        break;
    }

    close(fd);
    return found;
}

static int collect_hidraw_compx_devices(ExtBatteryDevice *out_devs, int start_count, int max_devs) {
    int count = start_count;
    DIR *dir = opendir("/sys/class/hidraw");
    if (!dir) return count;

    struct dirent *entry = NULL;
    while ((entry = readdir(dir)) != NULL && count < max_devs) {
        if (entry->d_name[0] == '.') continue;

        char sys_dir[320] = {0};
        snprintf(sys_dir, sizeof(sys_dir), "/sys/class/hidraw/%.64s", entry->d_name);

        char uevent_path[384] = {0};
        snprintf(uevent_path, sizeof(uevent_path), "%.300s/device/uevent", sys_dir);
        FILE *uf = fopen(uevent_path, "r");
        if (!uf) continue;

        char hid_id[64] = {0};
        char hid_name[128] = {0};
        char hid_phys[128] = {0};
        char line[256] = {0};
        while (fgets(line, sizeof(line), uf)) {
            size_t len = strlen(line);
            while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) line[--len] = '\0';
            if (strncmp(line, "HID_ID=", 7) == 0) {
                snprintf(hid_id, sizeof(hid_id), "%.63s", line + 7);
            } else if (strncmp(line, "HID_NAME=", 9) == 0) {
                snprintf(hid_name, sizeof(hid_name), "%.127s", line + 9);
            } else if (strncmp(line, "HID_PHYS=", 9) == 0) {
                snprintf(hid_phys, sizeof(hid_phys), "%.127s", line + 9);
            }
        }
        fclose(uf);

        // Vendor Compx (0x3554) com endpoint Report ID 0x08 (Usage Page 0xFF02)
        if (!str_contains_icase(hid_id, ":00003554:")) continue;
        if (!hidraw_supports_compx_08(sys_dir)) continue;

        int is_wired = str_contains_icase(hid_name, "3-Mode") ||
                       !str_contains_icase(hid_name, "Receiver");

        char dev_path[128] = {0};
        snprintf(dev_path, sizeof(dev_path), "/dev/%.64s", entry->d_name);

        int pct = -1, chg = 0, is_full = 0;
        if (!query_compx_08_battery(dev_path, is_wired, &pct, &chg, &is_full)) {
            continue;
        }

        // Evita duplicidade para o mesmo endpoint físico
        char dev_id[96] = {0};
        snprintf(dev_id, sizeof(dev_id), "hidraw:%.48s:%.32s",
                 hid_id[0] ? hid_id : "3554",
                 hid_phys[0] ? hid_phys : entry->d_name);

        int dup = 0;
        for (int i = 0; i < count; i++) {
            if (strcmp(out_devs[i].id, dev_id) == 0) {
                dup = 1;
                break;
            }
        }
        if (dup) continue;

        ExtBatteryDevice *d = &out_devs[count++];
        memset(d, 0, sizeof(*d));
        snprintf(d->id, sizeof(d->id), "%.95s", dev_id);
        snprintf(d->source, sizeof(d->source), "hid");
        if (hid_name[0] != '\0') {
            snprintf(d->name, sizeof(d->name), "%.127s", hid_name);
        } else {
            snprintf(d->name, sizeof(d->name), "Compx Mouse");
        }
        infer_kind_and_icon(d->name, hid_id, "input-mouse", d->kind, sizeof(d->kind), d->icon, sizeof(d->icon));
        d->percent = pct;
        d->has_percent = 1;
        d->charging = chg;
        d->full = is_full;
        snprintf(d->status, sizeof(d->status), "%s", is_full ? "Full" : (chg ? "Charging" : "Discharging"));
        d->connected = 1;
    }

    closedir(dir);
    return count;
}

// Detecta acessórios alimentados via porta USB-C no modo [source] (ex.: MagSafe / Power Bank via UCSI)
static double find_typec_source_watts(int port_idx) {
    DIR *ps_dir = opendir("/sys/class/power_supply");
    if (!ps_dir) return 0.0;

    char suffix[16] = {0};
    snprintf(suffix, sizeof(suffix), ":%03d", port_idx + 1);

    double watts = 0.0;
    struct dirent *ent = NULL;
    while ((ent = readdir(ps_dir)) != NULL) {
        if (strncmp(ent->d_name, "ucsi-source-psy-", 16) != 0) continue;
        size_t nlen = strlen(ent->d_name);
        size_t slen = strlen(suffix);
        if (nlen < slen || strcmp(ent->d_name + (nlen - slen), suffix) != 0) continue;

        char path[384] = {0};
        char st[32] = {0};
        snprintf(path, sizeof(path), "/sys/class/power_supply/%.128s/status", ent->d_name);
        read_str_file(path, st, sizeof(st));

        snprintf(path, sizeof(path), "/sys/class/power_supply/%.128s/online", ent->d_name);
        int online = read_int_file(path);
        if (online == 1 && strcmp(st, "Discharging") != 0) {
            break;
        }

        snprintf(path, sizeof(path), "/sys/class/power_supply/%.128s/voltage_now", ent->d_name);
        int uv = read_int_file(path);
        snprintf(path, sizeof(path), "/sys/class/power_supply/%.128s/current_now", ent->d_name);
        int ua = read_int_file(path);
        if (uv > 0 && ua > 0) {
            watts = ((double)uv / 1000000.0) * ((double)ua / 1000000.0);
        }
        break;
    }

    closedir(ps_dir);
    return watts;
}

static int collect_typec_source_devices(ExtBatteryDevice *out_devs, int start_count, int max_devs) {
    int count = start_count;
    DIR *dir = opendir("/sys/class/typec");
    if (!dir) return count;

    struct dirent *entry = NULL;
    while ((entry = readdir(dir)) != NULL && count < max_devs) {
        int port_idx = -1;
        if (sscanf(entry->d_name, "port%d", &port_idx) != 1 || port_idx < 0) continue;
        char expected_name[32] = {0};
        snprintf(expected_name, sizeof(expected_name), "port%d", port_idx);
        if (strcmp(entry->d_name, expected_name) != 0) continue;

        char partner_path[320] = {0};
        snprintf(partner_path, sizeof(partner_path), "/sys/class/typec/%s/%s-partner", expected_name, expected_name);
        if (access(partner_path, F_OK) != 0) continue;

        char role_path[320] = {0};
        char role_buf[64] = {0};
        snprintf(role_path, sizeof(role_path), "/sys/class/typec/%s/power_role", expected_name);
        read_str_file(role_path, role_buf, sizeof(role_buf));
        if (strstr(role_buf, "[source]") == NULL) continue;

        double watts = find_typec_source_watts(port_idx);

        ExtBatteryDevice *d = &out_devs[count++];
        memset(d, 0, sizeof(*d));
        snprintf(d->id, sizeof(d->id), "typec:%s", expected_name);
        snprintf(d->source, sizeof(d->source), "typec");
        snprintf(d->kind, sizeof(d->kind), "powerbank");
        snprintf(d->icon, sizeof(d->icon), "battery");
        snprintf(d->name, sizeof(d->name), "USB-C %d", port_idx + 1);
        d->percent = -1;
        d->has_percent = 0;
        d->watts = watts;
        d->charging = 1;
        d->full = 0;
        snprintf(d->status, sizeof(d->status), "Charging");
        d->connected = 1;
    }

    closedir(dir);
    return count;
}

static int find_device_by_mac(const ExtBatteryDevice *devs, int count, const char *mac) {
    if (!devs || !mac || mac[0] == '\0') return -1;
    for (int i = 0; i < count; i++) {
        if (devs[i].mac[0] != '\0' && strcasecmp(devs[i].mac, mac) == 0) {
            return i;
        }
    }
    return -1;
}

static int cmp_cells_by_id(const void *a, const void *b) {
    const SysBatteryCell *ca = (const SysBatteryCell *)a;
    const SysBatteryCell *cb = (const SysBatteryCell *)b;
    return strcmp(ca->id, cb->id);
}

static int cmd_devices(void) {
    SysBatteryCell cells[MAX_SYS_CELLS];
    int cell_count = 0;
    ExtBatteryDevice ext_devs[MAX_EXT_DEVICES];
    int ext_count = 0;

    long long now = 0, full = 0;
    int ac = 0;
    int any_bat_charging = 0;

    ext_count = collect_bluez_devices(ext_devs, MAX_EXT_DEVICES);
    ext_count = collect_hidraw_compx_devices(ext_devs, ext_count, MAX_EXT_DEVICES);
    ext_count = collect_typec_source_devices(ext_devs, ext_count, MAX_EXT_DEVICES);

    DIR *dir = opendir("/sys/class/power_supply");
    if (dir) {
        struct dirent *entry = NULL;
        while ((entry = readdir(dir)) != NULL) {
            if (entry->d_name[0] == '.') continue;

            char base[320] = {0};
            snprintf(base, sizeof(base), "/sys/class/power_supply/%.200s", entry->d_name);

            char type_buf[32] = {0};
            char scope_buf[32] = {0};
            char status_buf[32] = {0};
            char path[512] = {0};

            snprintf(path, sizeof(path), "%.300s/type", base);
            read_str_file(path, type_buf, sizeof(type_buf));

            snprintf(path, sizeof(path), "%.300s/scope", base);
            read_str_file(path, scope_buf, sizeof(scope_buf));

            // Adaptador de energia AC
            if (strcmp(type_buf, "Mains") == 0 ||
                strncmp(entry->d_name, "AC", 2) == 0 ||
                strncmp(entry->d_name, "Mains", 5) == 0 ||
                strcmp(entry->d_name, "ADP1") == 0 ||
                strcmp(entry->d_name, "A0") == 0) {
                snprintf(path, sizeof(path), "%.300s/online", base);
                if (read_int_file(path) == 1) {
                    ac = 1;
                }
                continue;
            }

            int is_bat_type = (strcmp(type_buf, "Battery") == 0 || strcmp(type_buf, "UPS") == 0);
            if (!is_bat_type) continue;

            snprintf(path, sizeof(path), "%.300s/present", base);
            int present = read_int_file(path);
            if (present == 0) continue;

            snprintf(path, sizeof(path), "%.300s/status", base);
            read_str_file(path, status_buf, sizeof(status_buf));
            if (status_buf[0] == '\0') snprintf(status_buf, sizeof(status_buf), "Unknown");

            int is_sys_bat = (strcmp(scope_buf, "System") == 0) ||
                             (strcmp(scope_buf, "Device") != 0 &&
                              (strncmp(entry->d_name, "BAT", 3) == 0 ||
                               strncmp(entry->d_name, "CMB", 3) == 0));

            if (is_sys_bat) {
                if (strcmp(status_buf, "Charging") == 0) {
                    any_bat_charging = 1;
                }
                snprintf(path, sizeof(path), "%.300s/energy_now", base);
                int en_now = read_int_file(path);
                snprintf(path, sizeof(path), "%.300s/energy_full", base);
                int en_full = read_int_file(path);

                int cell_pct = -1;
                if (en_now >= 0 && en_full > 0) {
                    now += en_now;
                    full += en_full;
                    cell_pct = (int)(((long long)en_now * 100 + en_full / 2) / en_full);
                } else {
                    snprintf(path, sizeof(path), "%.300s/charge_now", base);
                    int ch_now = read_int_file(path);
                    snprintf(path, sizeof(path), "%.300s/charge_full", base);
                    int ch_full = read_int_file(path);
                    if (ch_now >= 0 && ch_full > 0) {
                        now += ch_now;
                        full += ch_full;
                        cell_pct = (int)(((long long)ch_now * 100 + ch_full / 2) / ch_full);
                    }
                }

                snprintf(path, sizeof(path), "%.300s/capacity", base);
                int cap = read_int_file(path);
                if (cap >= 0 && cap <= 100) {
                    cell_pct = cap;
                }
                if (cell_pct < 0) cell_pct = 0;
                if (cell_pct > 100) cell_pct = 100;

                if (cell_count < MAX_SYS_CELLS) {
                    SysBatteryCell *c = &cells[cell_count++];
                    memset(c, 0, sizeof(*c));
                    snprintf(c->id, sizeof(c->id), "%.63s", entry->d_name);
                    snprintf(path, sizeof(path), "%.300s/model_name", base);
                    read_str_file(path, c->model, sizeof(c->model));
                    snprintf(c->status, sizeof(c->status), "%.31s", status_buf);
                    c->percent = cell_pct;
                    c->charging = (strcmp(status_buf, "Charging") == 0) ? 1 : 0;
                    c->full = (strcmp(status_buf, "Full") == 0 || (c->percent >= 100 && ac == 1 && !c->charging)) ? 1 : 0;
                }
            } else {
                // Dispositivo periférico (mouse, teclado, controle, headset USB/HID, UPS, etc.)
                snprintf(path, sizeof(path), "%.300s/capacity", base);
                int dev_pct = read_int_file(path);

                if (dev_pct < 0) {
                    snprintf(path, sizeof(path), "%.300s/energy_now", base);
                    int en_now = read_int_file(path);
                    snprintf(path, sizeof(path), "%.300s/energy_full", base);
                    int en_full = read_int_file(path);
                    if (en_now >= 0 && en_full > 0) {
                        dev_pct = (int)(((long long)en_now * 100 + en_full / 2) / en_full);
                    }
                }
                if (dev_pct < 0) {
                    snprintf(path, sizeof(path), "%.300s/charge_now", base);
                    int ch_now = read_int_file(path);
                    snprintf(path, sizeof(path), "%.300s/charge_full", base);
                    int ch_full = read_int_file(path);
                    if (ch_now >= 0 && ch_full > 0) {
                        dev_pct = (int)(((long long)ch_now * 100 + ch_full / 2) / ch_full);
                    }
                }

                if (dev_pct < 0 || dev_pct > 100) continue;
                if (dev_pct == 0 && strcmp(status_buf, "Unknown") == 0 && present <= 0) continue;

                char model[96] = {0};
                char mfr[64] = {0};
                char serial[64] = {0};
                char mac[32] = {0};

                snprintf(path, sizeof(path), "%.300s/model_name", base);
                read_str_file(path, model, sizeof(model));
                snprintf(path, sizeof(path), "%.300s/manufacturer", base);
                read_str_file(path, mfr, sizeof(mfr));
                snprintf(path, sizeof(path), "%.300s/serial_number", base);
                read_str_file(path, serial, sizeof(serial));

                if (!extract_mac(entry->d_name, mac, sizeof(mac))) {
                    extract_mac(serial, mac, sizeof(mac));
                }

                int dev_charging = (strcmp(status_buf, "Charging") == 0) ? 1 : 0;
                int dev_full = (strcmp(status_buf, "Full") == 0 || (dev_charging && dev_pct >= 100)) ? 1 : 0;

                int existing = find_device_by_mac(ext_devs, ext_count, mac);
                if (existing >= 0) {
                    ExtBatteryDevice *d = &ext_devs[existing];
                    if (dev_charging) d->charging = 1;
                    if (dev_full) d->full = 1;
                    snprintf(d->status, sizeof(d->status), "%.31s", status_buf);
                    if (dev_pct >= 0 && dev_pct <= 100) {
                        d->percent = dev_pct;
                    }
                    continue;
                }

                if (ext_count < MAX_EXT_DEVICES) {
                    ExtBatteryDevice *d = &ext_devs[ext_count++];
                    memset(d, 0, sizeof(*d));
                    snprintf(d->id, sizeof(d->id), "sysfs:%.88s", entry->d_name);
                    if (mac[0] != '\0') snprintf(d->mac, sizeof(d->mac), "%s", mac);
                    snprintf(d->source, sizeof(d->source),
                             (strcmp(type_buf, "UPS") == 0) ? "ups" : "hid");

                    if (model[0] != '\0' && mfr[0] != '\0' &&
                        !str_contains_icase(model, mfr)) {
                        snprintf(d->name, sizeof(d->name), "%.40s %.80s", mfr, model);
                    } else if (model[0] != '\0') {
                        snprintf(d->name, sizeof(d->name), "%.127s", model);
                    } else if (mfr[0] != '\0') {
                        snprintf(d->name, sizeof(d->name), "%.127s", mfr);
                    } else {
                        snprintf(d->name, sizeof(d->name), "%.127s", entry->d_name);
                    }

                    infer_kind_and_icon(d->name, entry->d_name,
                                        (strcmp(type_buf, "UPS") == 0) ? "battery" : "",
                                        d->kind, sizeof(d->kind), d->icon, sizeof(d->icon));
                    d->percent = dev_pct;
                    d->has_percent = 1;
                    d->charging = dev_charging;
                    d->full = dev_full;
                    snprintf(d->status, sizeof(d->status), "%.31s", status_buf);
                    d->connected = 1;
                }
            }
        }
        closedir(dir);
    }

    if (cell_count > 1) {
        qsort(cells, (size_t)cell_count, sizeof(SysBatteryCell), cmp_cells_by_id);
    }

    int has_battery = (full > 0 || cell_count > 0) ? 1 : 0;
    int pct = has_battery ? 100 : 0;
    if (full > 0) {
        pct = (int)((now * 100 + full / 2) / full);
    } else if (cell_count > 0) {
        int sum = 0;
        for (int i = 0; i < cell_count; i++) sum += cells[i].percent;
        pct = sum / cell_count;
    }
    if (pct > 100) pct = 100;
    if (pct < 0) pct = 0;

    int all_cells_full = (cell_count > 0) ? 1 : 0;
    for (int i = 0; i < cell_count; i++) {
        if (!cells[i].full && strcmp(cells[i].status, "Full") != 0 && cells[i].percent < 100) {
            all_cells_full = 0;
            break;
        }
    }

    int sys_full = 0;
    int sys_charging = 0;
    const char *sys_status = has_battery ? "Discharging" : "None";
    if (has_battery) {
        if (any_bat_charging) {
            sys_charging = 1;
            sys_status = "Charging";
        } else if (ac == 1) {
            if (pct >= 100 || all_cells_full) {
                sys_full = 1;
                sys_status = "Full";
            } else {
                sys_charging = 1;
                sys_status = "Charging";
            }
        } else if (all_cells_full && cell_count > 0 && pct >= 100) {
            sys_full = 1;
            sys_status = "Full";
        }
    }

    handle_auto_power_saver(pct, has_battery);

    printf("{\"system\":{\"id\":\"system\",\"kind\":\"laptop\",\"icon\":\"computer\",\"hasBattery\":%s,\"percent\":%d,\"charging\":%s,\"full\":%s,\"ac\":%s,\"status\":\"%s\",\"cells\":[",
           has_battery ? "true" : "false",
           pct,
           sys_charging ? "true" : "false",
           sys_full ? "true" : "false",
           ac ? "true" : "false",
           sys_status);

    for (int i = 0; i < cell_count; i++) {
        const SysBatteryCell *c = &cells[i];
        if (i > 0) putchar(',');
        printf("{\"id\":\"");
        print_json_escaped(c->id);
        printf("\",\"model\":\"");
        print_json_escaped(c->model);
        printf("\",\"percent\":%d,\"charging\":%s,\"full\":%s,\"status\":\"",
               c->percent,
               c->charging ? "true" : "false",
               c->full ? "true" : "false");
        print_json_escaped(c->status);
        printf("\"}");
    }

    printf("]},\"devices\":[");
    for (int i = 0; i < ext_count; i++) {
        const ExtBatteryDevice *d = &ext_devs[i];
        if (i > 0) putchar(',');
        printf("{\"id\":\"");
        print_json_escaped(d->id);
        printf("\",\"mac\":\"");
        print_json_escaped(d->mac);
        printf("\",\"source\":\"");
        print_json_escaped(d->source);
        printf("\",\"kind\":\"");
        print_json_escaped(d->kind);
        printf("\",\"name\":\"");
        print_json_escaped(d->name);
        printf("\",\"icon\":\"");
        print_json_escaped(d->icon);
        printf("\",\"percent\":%d,\"hasPercent\":%s,\"watts\":%.1f,\"charging\":%s,\"full\":%s,\"status\":\"",
               d->percent,
               d->has_percent ? "true" : "false",
               d->watts,
               d->charging ? "true" : "false",
               d->full ? "true" : "false");
        print_json_escaped(d->status);
        printf("\",\"connected\":%s}", d->connected ? "true" : "false");
    }
    printf("],\"count\":%d}\n", (has_battery ? 1 : 0) + ext_count);
    return 0;
}

int main(int argc, char **argv) {
    if (argc >= 2 && (strcmp(argv[1], "devices") == 0 || strcmp(argv[1], "all") == 0)) {
        return cmd_devices();
    }

    int simulate_pct = -1;
    if (argc >= 3 && strcmp(argv[1], "--simulate") == 0) {
        errno = 0;
        char *end = NULL;
        long v = strtol(argv[2], &end, 10);
        if (end != argv[2] && errno == 0 && v >= 0 && v <= 100) {
            simulate_pct = (int)v;
        }
    }

    long long now = 0, full = 0;
    int ac = 0;
    int is_charging = 0;

    // 1. Sondagem de Fontes de Alimentação (AC / Mains / Baterias)
    DIR *dir = opendir("/sys/class/power_supply");
    if (!dir) {
        if (simulate_pct >= 0) {
            handle_auto_power_saver(simulate_pct, 1);
            printf("{\"has_battery\":1,\"hasBattery\":true,\"percent\":%d,\"charging\":0,\"ac\":0,\"status\":\"Simulated\"}\n", simulate_pct);
        } else {
            printf("{\"has_battery\":0,\"hasBattery\":false,\"percent\":0,\"charging\":0,\"ac\":0,\"status\":\"None\"}\n");
        }
        return 0;
    }

    struct dirent *entry = NULL;
    int bat_count = 0;
    while ((entry = readdir(dir)) != NULL) {
        if (entry->d_name[0] == '.') continue;

        // Adaptador de Energia AC
        if (strncmp(entry->d_name, "AC", 2) == 0 ||
            strncmp(entry->d_name, "A", 1) == 0 ||
            strncmp(entry->d_name, "Mains", 5) == 0) {
            char path[512] = {0};
            snprintf(path, sizeof(path), "/sys/class/power_supply/%.200s/online", entry->d_name);
            int online = read_int_file(path);
            if (online == 1) ac = 1;
        }

        // Baterias (BAT0, BAT1, CMB0, etc.)
        if (strncmp(entry->d_name, "BAT", 3) == 0 || strncmp(entry->d_name, "CMB", 3) == 0) {
            char path[512] = {0};

            snprintf(path, sizeof(path), "/sys/class/power_supply/%.200s/present", entry->d_name);
            if (read_int_file(path) == 0) continue;

            bat_count++;

            // Status de carga
            snprintf(path, sizeof(path), "/sys/class/power_supply/%.200s/status", entry->d_name);
            FILE *fs = fopen(path, "r");
            if (fs) {
                char st[32] = {0};
                if (fgets(st, sizeof(st), fs)) {
                    if (strncmp(st, "Charging", 8) == 0) {
                        is_charging = 1;
                    }
                }
                fclose(fs);
            }

            // Energia em microwatt-hora (energy_now / energy_full)
            snprintf(path, sizeof(path), "/sys/class/power_supply/%.200s/energy_now", entry->d_name);
            int en_now = read_int_file(path);
            snprintf(path, sizeof(path), "/sys/class/power_supply/%.200s/energy_full", entry->d_name);
            int en_full = read_int_file(path);

            if (en_now >= 0 && en_full > 0) {
                now += en_now;
                full += en_full;
            } else {
                // Fallback para microampere-hora (charge_now / charge_full)
                snprintf(path, sizeof(path), "/sys/class/power_supply/%.200s/charge_now", entry->d_name);
                int ch_now = read_int_file(path);
                snprintf(path, sizeof(path), "/sys/class/power_supply/%.200s/charge_full", entry->d_name);
                int ch_full = read_int_file(path);
                if (ch_now >= 0 && ch_full > 0) {
                    now += ch_now;
                    full += ch_full;
                }
            }
        }
    }
    closedir(dir);

    int has_battery = (full > 0 || bat_count > 0) ? 1 : 0;
    int pct = 0;
    if (has_battery) {
        if (full > 0) {
            pct = (int)((now * 100 + full / 2) / full);
        } else {
            pct = 100;
        }
    }
    if (pct > 100) pct = 100;
    if (pct < 0) pct = 0;

    if (simulate_pct >= 0) {
        pct = simulate_pct;
        has_battery = 1;
    }

    // Conectado na tomada só marca carregamento quando há bateria física
    if (has_battery && ac == 1) is_charging = 1;
    if (!has_battery) is_charging = 0;

    handle_auto_power_saver(pct, has_battery);

    printf("{\"has_battery\":%d,\"hasBattery\":%s,\"percent\":%d,\"charging\":%d,\"ac\":%d,\"status\":\"%s\"}\n",
           has_battery,
           has_battery ? "true" : "false",
           pct,
           is_charging,
           ac,
           !has_battery ? "None" : (is_charging ? "Charging" : "Discharging"));
    return 0;
}
