#include <arpa/inet.h>
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <systemd/sd-bus.h>
#include <time.h>
#include <unistd.h>

#include "qs-paths.h"

#define AUTO_ECO_THRESHOLD 30
#define LOW_WARN_PCT 12
#define LOW_WARN_UV 10500000LL
#define PRESUSPEND_PCT 9
#define PRESUSPEND_UV 10200000LL
#define EMERGENCY_SUSPEND_PCT 6
#define EMERGENCY_SUSPEND_UV 9900000LL
#define PRESUSPEND_GRACE_SEC 15
#define WAKE_COOLDOWN_SEC 90
#define POSTPONE_SEC 120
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

static long long read_ll_file(const char *path) {
    if (!path) return -1;
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    long long val = -1;
    if (fscanf(f, "%lld", &val) != 1) val = -1;
    fclose(f);
    return val;
}

static void write_ll_file(const char *path, long long val) {
    if (!path) return;
    FILE *f = fopen(path, "w");
    if (!f) return;
    fprintf(f, "%lld\n", val);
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

static int is_pt_locale(void) {
    char loc[32] = {0};
    if (read_str_file(qs_cpath("locale"), loc, sizeof(loc)) == 0) {
        if (strncmp(loc, "pt", 2) == 0) return 1;
    }
    return 0;
}

static void spawn_detached_shell(const char *cmd) {
    if (!cmd || cmd[0] == '\0') return;
    pid_t pid = fork();
    if (pid < 0) return;
    if (pid == 0) {
        setsid();
        pid_t pid2 = fork();
        if (pid2 != 0) _exit(0);
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            if (devnull > STDERR_FILENO) close(devnull);
        }
        execl("/bin/sh", "sh", "-c", cmd, (char *)NULL);
        _exit(127);
    }
    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
}

static void spawn_suspend_now(void) {
    spawn_detached_shell("systemctl suspend >/dev/null 2>&1");
}

static void spawn_warn_notification(int pct, int suspend_pct) {
    char cmd[768] = {0};
    if (is_pt_locale()) {
        snprintf(cmd, sizeof(cmd),
                 "notify-send -u normal -a Battery -i battery-caution "
                 "\"Bateria baixa (%d%%)\" "
                 "\"Conecte o carregador. Suspensão automática em %d%% para evitar perda de dados.\" >/dev/null 2>&1",
                 pct, suspend_pct);
    } else {
        snprintf(cmd, sizeof(cmd),
                 "notify-send -u normal -a Battery -i battery-caution "
                 "\"Low battery (%d%%)\" "
                 "\"Plug in charger. Auto-suspend triggers at %d%% to prevent data loss.\" >/dev/null 2>&1",
                 pct, suspend_pct);
    }
    spawn_detached_shell(cmd);
}

static void spawn_presuspend_notification(int pct, long long active_v_uv) {
    double volts = (active_v_uv > 0) ? ((double)active_v_uv / 1000000.0) : 0.0;
    char cmd[2048] = {0};
    const char *post_file = qs_cpath("battery_postpone_until");
    const char *pre_file = qs_cpath("battery_presuspend_ts");
    const char *last_file = qs_cpath("battery_last_suspend_ts");

    if (is_pt_locale()) {
        snprintf(cmd, sizeof(cmd),
                 "act=$(timeout 18 notify-send -u critical -a Battery -i battery-empty "
                 "\"Bateria crítica (%d%% · %.2fV)\" "
                 "\"Suspendendo em %ds para evitar desligamento abrupto.\" "
                 "-A \"postpone=Adiar 2 min\" -A \"suspend=Suspender agora\" 2>/dev/null); "
                 "if [ \"$act\" = \"postpone\" ]; then "
                 "printf '%%d\\n' $(( $(date +%%s) + %d )) > \"%s\" && rm -f \"%s\"; "
                 "elif [ \"$act\" = \"suspend\" ]; then "
                 "rm -f \"%s\" \"%s\" && date +%%s > \"%s\" && systemctl suspend >/dev/null 2>&1; fi",
                 pct, volts, PRESUSPEND_GRACE_SEC,
                 POSTPONE_SEC, post_file, pre_file,
                 pre_file, post_file, last_file);
    } else {
        snprintf(cmd, sizeof(cmd),
                 "act=$(timeout 18 notify-send -u critical -a Battery -i battery-empty "
                 "\"Critical battery (%d%% · %.2fV)\" "
                 "\"Suspending in %ds to prevent abrupt power-off.\" "
                 "-A \"postpone=Postpone 2m\" -A \"suspend=Suspend now\" 2>/dev/null); "
                 "if [ \"$act\" = \"postpone\" ]; then "
                 "printf '%%d\\n' $(( $(date +%%s) + %d )) > \"%s\" && rm -f \"%s\"; "
                 "elif [ \"$act\" = \"suspend\" ]; then "
                 "rm -f \"%s\" \"%s\" && date +%%s > \"%s\" && systemctl suspend >/dev/null 2>&1; fi",
                 pct, volts, PRESUSPEND_GRACE_SEC,
                 POSTPONE_SEC, post_file, pre_file,
                 pre_file, post_file, last_file);
    }
    spawn_detached_shell(cmd);
}

static void probe_system_power_fast(int *out_has_battery, int *out_pct, int *out_ac, long long *out_active_v_uv) {
    int has_bat = 0;
    int pct = 100;
    int ac = 0;
    long long min_disch_uv = -1;
    long long now_total = 0;
    long long full_total = 0;
    int bat_count = 0;

    DIR *dir = opendir("/sys/class/power_supply");
    if (dir) {
        struct dirent *entry = NULL;
        while ((entry = readdir(dir)) != NULL) {
            if (entry->d_name[0] == '.') continue;

            if (strncmp(entry->d_name, "AC", 2) == 0 ||
                strncmp(entry->d_name, "Mains", 5) == 0 ||
                strncmp(entry->d_name, "ucsi-source-psy-", 16) == 0) {
                char p[512] = {0};
                snprintf(p, sizeof(p), "/sys/class/power_supply/%.200s/online", entry->d_name);
                if (read_int_file(p) == 1) ac = 1;
                continue;
            }

            if (strncmp(entry->d_name, "BAT", 3) == 0 || strncmp(entry->d_name, "CMB", 3) == 0) {
                char base[320] = {0};
                char p[512] = {0};
                snprintf(base, sizeof(base), "/sys/class/power_supply/%.200s", entry->d_name);
                snprintf(p, sizeof(p), "%.300s/present", base);
                if (read_int_file(p) == 0) continue;
                bat_count++;

                char st[32] = {0};
                snprintf(p, sizeof(p), "%.300s/status", base);
                read_str_file(p, st, sizeof(st));

                snprintf(p, sizeof(p), "%.300s/voltage_now", base);
                long long v_uv = read_ll_file(p);
                if (strcmp(st, "Discharging") == 0 && v_uv > 0) {
                    if (min_disch_uv < 0 || v_uv < min_disch_uv) {
                        min_disch_uv = v_uv;
                    }
                }

                snprintf(p, sizeof(p), "%.300s/energy_now", base);
                long long en_now = read_ll_file(p);
                snprintf(p, sizeof(p), "%.300s/energy_full", base);
                long long en_full = read_ll_file(p);
                if (en_now >= 0 && en_full > 0) {
                    now_total += en_now;
                    full_total += en_full;
                } else {
                    snprintf(p, sizeof(p), "%.300s/charge_now", base);
                    long long ch_now = read_ll_file(p);
                    snprintf(p, sizeof(p), "%.300s/charge_full", base);
                    long long ch_full = read_ll_file(p);
                    if (ch_now >= 0 && ch_full > 0) {
                        now_total += ch_now;
                        full_total += ch_full;
                    }
                }
            }
        }
        closedir(dir);
    }

    has_bat = (full_total > 0 || bat_count > 0) ? 1 : 0;
    if (has_bat && full_total > 0) {
        pct = (int)((now_total * 100 + full_total / 2) / full_total);
        if (pct < 0) pct = 0;
        if (pct > 100) pct = 100;
    } else if (!has_bat) {
        pct = 0;
    }

    if (out_has_battery) *out_has_battery = has_bat;
    if (out_pct) *out_pct = pct;
    if (out_ac) *out_ac = ac;
    if (out_active_v_uv) *out_active_v_uv = min_disch_uv;
}

// Proteção em 3 estágios contra desligamento abrupto:
// 1) <=12% ou <=10.50V: Economia + alerta preventivo
// 2) <=9% ou <=10.20V: notificação crítica com contagem de 15s (com Adiar 2m / Suspender agora)
// 3) após 15s ou emergência <=6% / <=9.90V: suspende automaticamente em S3 deep sleep
static void evaluate_low_battery_protection(int pct, int has_battery, int ac_online, long long active_v_uv) {
    if (!has_battery) return;

    qs_ensure_cache_dir();

    int lock_fd = open(qs_cpath("battery_prot.lock"), O_CREAT | O_RDWR | O_CLOEXEC, 0644);
    if (lock_fd >= 0) {
        if (flock(lock_fd, LOCK_EX | LOCK_NB) != 0) {
            close(lock_fd);
            return;
        }
    }

    const char *warn_path = qs_cpath("battery_warn12_sent");
    const char *pre_path = qs_cpath("battery_presuspend_ts");
    const char *post_path = qs_cpath("battery_postpone_until");
    const char *last_susp_path = qs_cpath("battery_last_suspend_ts");
    long long now_epoch = (long long)time(NULL);

    if (ac_online) {
        unlink(warn_path);
        unlink(pre_path);
        unlink(post_path);
        unlink(last_susp_path);
        if (lock_fd >= 0) close(lock_fd);
        return;
    }

    if (pct >= 15 && (active_v_uv <= 0 || active_v_uv >= 10650000LL)) {
        unlink(warn_path);
        unlink(pre_path);
        unlink(post_path);
        if (lock_fd >= 0) close(lock_fd);
        return;
    }

    long long postpone_until = read_ll_file(post_path);
    int postponed = (postpone_until > now_epoch && (active_v_uv <= 0 || active_v_uv > 9550000LL));

    int stage1 = (pct <= LOW_WARN_PCT) || (active_v_uv > 0 && active_v_uv <= LOW_WARN_UV);
    int stage2 = (pct <= PRESUSPEND_PCT) || (active_v_uv > 0 && active_v_uv <= PRESUSPEND_UV);
    int emergency = (pct <= EMERGENCY_SUSPEND_PCT) || (active_v_uv > 0 && active_v_uv <= EMERGENCY_SUSPEND_UV);

    if (stage1) {
        if (read_int_file(qs_cpath("game_mode")) != 1 && read_int_file(qs_cpath("power_profile")) != 0) {
            spawn_power_profile_async(0);
        }
        if (access(warn_path, F_OK) != 0) {
            write_int_file(warn_path, 1);
            if (!stage2) {
                spawn_warn_notification(pct, PRESUSPEND_PCT);
            }
        }
    }

    if (!stage2 || postponed) {
        if (lock_fd >= 0) close(lock_fd);
        return;
    }

    long long last_susp = read_ll_file(last_susp_path);
    if (last_susp > 0 && now_epoch >= last_susp) {
        long long since_wake = now_epoch - last_susp;
        if (!emergency && since_wake < WAKE_COOLDOWN_SEC) {
            if (lock_fd >= 0) close(lock_fd);
            return;
        }
        if (emergency && since_wake < 25) {
            if (lock_fd >= 0) close(lock_fd);
            return;
        }
    }

    long long pre_ts = read_ll_file(pre_path);
    if (pre_ts <= 0 && !emergency) {
        write_ll_file(pre_path, now_epoch);
        spawn_presuspend_notification(pct, active_v_uv);
        if (lock_fd >= 0) close(lock_fd);
        return;
    }

    if (emergency || (pre_ts > 0 && (now_epoch - pre_ts) >= PRESUSPEND_GRACE_SEC)) {
        unlink(pre_path);
        unlink(post_path);
        write_ll_file(last_susp_path, now_epoch);
        spawn_suspend_now();
    }

    if (lock_fd >= 0) close(lock_fd);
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
    if (has_battery) {
        long long active_v_uv = -1;
        probe_system_power_fast(NULL, NULL, NULL, &active_v_uv);
        evaluate_low_battery_protection(pct, has_battery, ac, active_v_uv);
    }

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

typedef struct {
    char *data;
    size_t len;
    size_t cap;
    int failed;
} StrBuf;

static void sb_init(StrBuf *sb) {
    memset(sb, 0, sizeof(*sb));
    sb->cap = 4096;
    sb->data = malloc(sb->cap);
    if (!sb->data) {
        sb->cap = 0;
        sb->failed = 1;
        return;
    }
    sb->data[0] = '\0';
}

static void sb_free(StrBuf *sb) {
    if (sb && sb->data) {
        free(sb->data);
        sb->data = NULL;
    }
    if (sb) {
        sb->len = 0;
        sb->cap = 0;
    }
}

static void sb_ensure(StrBuf *sb, size_t extra) {
    if (!sb || sb->failed) return;
    size_t needed = 0;
    if (__builtin_add_overflow(sb->len, extra, &needed) || __builtin_add_overflow(needed, 1, &needed)) {
        sb->failed = 1;
        return;
    }
    if (needed <= sb->cap) return;
    size_t next_cap = sb->cap > 0 ? sb->cap : 4096;
    while (next_cap < needed) {
        if (__builtin_mul_overflow(next_cap, 2, &next_cap)) {
            sb->failed = 1;
            return;
        }
    }
    char *tmp = realloc(sb->data, next_cap);
    if (!tmp) {
        sb->failed = 1;
        return;
    }
    sb->data = tmp;
    sb->cap = next_cap;
}

static void sb_append_n(StrBuf *sb, const char *s, size_t n) {
    if (!sb || sb->failed || !s || n == 0) return;
    sb_ensure(sb, n);
    if (sb->failed) return;
    memcpy(sb->data + sb->len, s, n);
    sb->len += n;
    sb->data[sb->len] = '\0';
}

static void sb_appendf(StrBuf *sb, const char *fmt, ...) {
    if (!sb || sb->failed || !fmt) return;
    va_list ap;
    va_start(ap, fmt);
    va_list ap2;
    va_copy(ap2, ap);
    int req = vsnprintf(NULL, 0, fmt, ap);
    va_end(ap);
    if (req < 0) {
        va_end(ap2);
        sb->failed = 1;
        return;
    }
    sb_ensure(sb, (size_t)req);
    if (!sb->failed) {
        vsnprintf(sb->data + sb->len, sb->cap - sb->len, fmt, ap2);
        sb->len += (size_t)req;
    }
    va_end(ap2);
}

static void sb_append_json_str(StrBuf *sb, const char *s) {
    if (!sb || sb->failed) return;
    sb_append_n(sb, "\"", 1);
    if (s) {
        for (size_t i = 0; s[i] != '\0'; i++) {
            unsigned char c = (unsigned char)s[i];
            switch (c) {
                case '"': sb_append_n(sb, "\\\"", 2); break;
                case '\\': sb_append_n(sb, "\\\\", 2); break;
                case '\b': sb_append_n(sb, "\\b", 2); break;
                case '\f': sb_append_n(sb, "\\f", 2); break;
                case '\n': sb_append_n(sb, "\\n", 2); break;
                case '\r': sb_append_n(sb, "\\r", 2); break;
                case '\t': sb_append_n(sb, "\\t", 2); break;
                default:
                    if (c < 0x20) {
                        sb_appendf(sb, "\\u%04x", (unsigned int)c);
                    } else {
                        char ch = (char)c;
                        sb_append_n(sb, &ch, 1);
                    }
                    break;
            }
        }
    }
    sb_append_n(sb, "\"", 1);
}

typedef struct {
    char id[64];
    char manufacturer[64];
    char model[128];
    char serial[64];
    char status[32];
    char capacity_level[32];
    int percent;
    int cycle_count;
    long long energy_now_uwh;
    long long energy_full_uwh;
    long long energy_design_uwh;
    long long power_now_uw;
    long long voltage_now_uv;
    long long voltage_min_design_uv;
    int start_threshold;
    int end_threshold;
} TelBatteryCell;

static int cmp_tel_cells(const void *a, const void *b) {
    const TelBatteryCell *ca = (const TelBatteryCell *)a;
    const TelBatteryCell *cb = (const TelBatteryCell *)b;
    return strcmp(ca->id, cb->id);
}

static void build_telemetry_json(StrBuf *sb) {
    struct timespec ts;
    memset(&ts, 0, sizeof(ts));
    clock_gettime(CLOCK_REALTIME, &ts);
    long long ts_ms = (long long)ts.tv_sec * 1000LL + (long long)(ts.tv_nsec / 1000000LL);

    char model_name[128] = {0};
    char bios_ver[64] = {0};
    read_str_file("/sys/class/dmi/id/product_version", model_name, sizeof(model_name));
    if (model_name[0] == '\0') {
        read_str_file("/sys/class/dmi/id/product_name", model_name, sizeof(model_name));
    }
    read_str_file("/sys/class/dmi/id/bios_version", bios_ver, sizeof(bios_ver));

    TelBatteryCell cells[MAX_SYS_CELLS];
    memset(cells, 0, sizeof(cells));
    int cell_count = 0;
    int ac_online = 0;
    char ac_source[128] = "";

    DIR *dir = opendir("/sys/class/power_supply");
    if (dir) {
        struct dirent *entry = NULL;
        while ((entry = readdir(dir)) != NULL) {
            if (entry->d_name[0] == '.') continue;

            if (strncmp(entry->d_name, "AC", 2) == 0 ||
                strncmp(entry->d_name, "Mains", 5) == 0) {
                char p[512] = {0};
                snprintf(p, sizeof(p), "/sys/class/power_supply/%.200s/online", entry->d_name);
                if (read_int_file(p) == 1) {
                    ac_online = 1;
                }
                continue;
            }

            if (strncmp(entry->d_name, "ucsi-source-psy-", 16) == 0) {
                char p[512] = {0};
                snprintf(p, sizeof(p), "/sys/class/power_supply/%.200s/online", entry->d_name);
                if (read_int_file(p) == 1 && ac_source[0] == '\0') {
                    snprintf(ac_source, sizeof(ac_source), "%.127s", entry->d_name);
                    ac_online = 1;
                }
                continue;
            }

            if ((strncmp(entry->d_name, "BAT", 3) == 0 || strncmp(entry->d_name, "CMB", 3) == 0)
                && cell_count < MAX_SYS_CELLS) {
                char base[320] = {0};
                char p[512] = {0};
                snprintf(base, sizeof(base), "/sys/class/power_supply/%.200s", entry->d_name);

                snprintf(p, sizeof(p), "%.300s/present", base);
                if (read_int_file(p) == 0) continue;

                TelBatteryCell *c = &cells[cell_count++];
                memset(c, 0, sizeof(*c));
                snprintf(c->id, sizeof(c->id), "%.63s", entry->d_name);

                snprintf(p, sizeof(p), "%.300s/manufacturer", base);
                read_str_file(p, c->manufacturer, sizeof(c->manufacturer));

                snprintf(p, sizeof(p), "%.300s/model_name", base);
                read_str_file(p, c->model, sizeof(c->model));

                snprintf(p, sizeof(p), "%.300s/serial_number", base);
                read_str_file(p, c->serial, sizeof(c->serial));

                snprintf(p, sizeof(p), "%.300s/status", base);
                read_str_file(p, c->status, sizeof(c->status));

                snprintf(p, sizeof(p), "%.300s/capacity_level", base);
                read_str_file(p, c->capacity_level, sizeof(c->capacity_level));

                snprintf(p, sizeof(p), "%.300s/capacity", base);
                c->percent = read_int_file(p);

                snprintf(p, sizeof(p), "%.300s/cycle_count", base);
                c->cycle_count = read_int_file(p);

                snprintf(p, sizeof(p), "%.300s/voltage_now", base);
                c->voltage_now_uv = read_ll_file(p);

                snprintf(p, sizeof(p), "%.300s/voltage_min_design", base);
                c->voltage_min_design_uv = read_ll_file(p);

                snprintf(p, sizeof(p), "%.300s/energy_now", base);
                c->energy_now_uwh = read_ll_file(p);
                snprintf(p, sizeof(p), "%.300s/energy_full", base);
                c->energy_full_uwh = read_ll_file(p);
                snprintf(p, sizeof(p), "%.300s/energy_full_design", base);
                c->energy_design_uwh = read_ll_file(p);

                if (c->energy_full_uwh <= 0) {
                    long long vref = (c->voltage_min_design_uv > 0) ? c->voltage_min_design_uv : c->voltage_now_uv;
                    snprintf(p, sizeof(p), "%.300s/charge_now", base);
                    long long cn = read_ll_file(p);
                    snprintf(p, sizeof(p), "%.300s/charge_full", base);
                    long long cf = read_ll_file(p);
                    snprintf(p, sizeof(p), "%.300s/charge_full_design", base);
                    long long cd = read_ll_file(p);
                    if (vref > 0 && cf > 0) {
                        if (cn >= 0) c->energy_now_uwh = (cn * vref) / 1000000LL;
                        c->energy_full_uwh = (cf * vref) / 1000000LL;
                        if (cd > 0) c->energy_design_uwh = (cd * vref) / 1000000LL;
                    }
                }

                snprintf(p, sizeof(p), "%.300s/power_now", base);
                c->power_now_uw = read_ll_file(p);
                if (c->power_now_uw < 0) {
                    snprintf(p, sizeof(p), "%.300s/current_now", base);
                    long long cur = read_ll_file(p);
                    if (cur >= 0 && c->voltage_now_uv > 0) {
                        c->power_now_uw = (cur * c->voltage_now_uv) / 1000000LL;
                    }
                }

                snprintf(p, sizeof(p), "%.300s/charge_control_start_threshold", base);
                c->start_threshold = read_int_file(p);
                snprintf(p, sizeof(p), "%.300s/charge_control_end_threshold", base);
                c->end_threshold = read_int_file(p);
            }
        }
        closedir(dir);
    }

    if (cell_count > 1) {
        qsort(cells, (size_t)cell_count, sizeof(TelBatteryCell), cmp_tel_cells);
    }

    long long total_now = 0;
    long long total_full = 0;
    long long total_design = 0;
    long long total_power = 0;
    int any_charging = 0;
    int any_discharging = 0;

    for (int i = 0; i < cell_count; i++) {
        if (cells[i].energy_now_uwh > 0) total_now += cells[i].energy_now_uwh;
        if (cells[i].energy_full_uwh > 0) total_full += cells[i].energy_full_uwh;
        if (cells[i].energy_design_uwh > 0) total_design += cells[i].energy_design_uwh;
        if (cells[i].power_now_uw > 0) total_power += cells[i].power_now_uw;
        if (strcmp(cells[i].status, "Charging") == 0) any_charging = 1;
        if (strcmp(cells[i].status, "Discharging") == 0) any_discharging = 1;
    }

    int combined_pct = 0;
    if (total_full > 0) {
        combined_pct = (int)((total_now * 100 + total_full / 2) / total_full);
        if (combined_pct < 0) combined_pct = 0;
        if (combined_pct > 100) combined_pct = 100;
    }

    double combined_health = (total_design > 0) ? ((double)total_full * 100.0 / (double)total_design) : 0.0;

    sb_append_n(sb, "{", 1);
    sb_appendf(sb, "\"ts_ms\":%lld,", ts_ms);
    sb_append_n(sb, "\"model\":", 8);
    sb_append_json_str(sb, model_name);
    sb_append_n(sb, ",\"bios\":", 8);
    sb_append_json_str(sb, bios_ver);
    sb_appendf(sb, ",\"ac_online\":%s,", ac_online ? "true" : "false");
    sb_append_n(sb, "\"ac_source\":", 12);
    sb_append_json_str(sb, ac_source);
    sb_appendf(sb, ",\"charging\":%s,\"discharging\":%s,",
               any_charging ? "true" : "false",
               any_discharging ? "true" : "false");
    sb_appendf(sb, "\"combined_percent\":%d,\"combined_health_pct\":%.2f,", combined_pct, combined_health);
    sb_appendf(sb, "\"total_now_uwh\":%lld,\"total_full_uwh\":%lld,\"total_design_uwh\":%lld,\"total_power_uw\":%lld,",
               total_now, total_full, total_design, total_power);
    sb_append_n(sb, "\"cells\":[", 9);

    for (int i = 0; i < cell_count; i++) {
        const TelBatteryCell *c = &cells[i];
        double health = (c->energy_design_uwh > 0)
            ? ((double)c->energy_full_uwh * 100.0 / (double)c->energy_design_uwh)
            : 0.0;
        if (i > 0) sb_append_n(sb, ",", 1);
        sb_append_n(sb, "{\"id\":", 6);
        sb_append_json_str(sb, c->id);
        sb_append_n(sb, ",\"manufacturer\":", 16);
        sb_append_json_str(sb, c->manufacturer);
        sb_append_n(sb, ",\"model\":", 9);
        sb_append_json_str(sb, c->model);
        sb_append_n(sb, ",\"serial\":", 10);
        sb_append_json_str(sb, c->serial);
        sb_append_n(sb, ",\"status\":", 10);
        sb_append_json_str(sb, c->status);
        sb_append_n(sb, ",\"capacity_level\":", 18);
        sb_append_json_str(sb, c->capacity_level);
        sb_appendf(sb, ",\"percent\":%d,\"cycle_count\":%d,\"health_pct\":%.2f,",
                   c->percent, c->cycle_count, health);
        sb_appendf(sb, "\"energy_now_uwh\":%lld,\"energy_full_uwh\":%lld,\"energy_design_uwh\":%lld,",
                   c->energy_now_uwh, c->energy_full_uwh, c->energy_design_uwh);
        sb_appendf(sb, "\"power_now_uw\":%lld,\"voltage_now_uv\":%lld,\"voltage_min_design_uv\":%lld,",
                   c->power_now_uw, c->voltage_now_uv, c->voltage_min_design_uv);
        sb_appendf(sb, "\"start_threshold\":%d,\"end_threshold\":%d}",
                   c->start_threshold, c->end_threshold);
    }
    sb_append_n(sb, "]}\n", 3);
}

static int cmd_telemetry(void) {
    StrBuf sb;
    sb_init(&sb);
    build_telemetry_json(&sb);
    if (sb.failed || !sb.data) {
        sb_free(&sb);
        return 1;
    }
    fputs(sb.data, stdout);
    sb_free(&sb);
    return 0;
}

static volatile sig_atomic_t g_live_running = 1;

static void handle_live_sig(int sig) {
    (void)sig;
    g_live_running = 0;
}

static int write_all_fd(int fd, const char *buf, size_t len) {
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = write(fd, buf + sent, len - sent);
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        sent += (size_t)n;
    }
    return 0;
}

static void send_http_response(int cfd, const char *status, const char *ctype,
                               const char *body, size_t body_len) {
    char hdr[512];
    int hlen = snprintf(hdr, sizeof(hdr),
                        "HTTP/1.1 %s\r\n"
                        "Content-Type: %s\r\n"
                        "Content-Length: %zu\r\n"
                        "Cache-Control: no-store\r\n"
                        "Access-Control-Allow-Origin: *\r\n"
                        "Connection: close\r\n\r\n",
                        status, ctype, body_len);
    if (hlen > 0 && (size_t)hlen < sizeof(hdr)) {
        if (write_all_fd(cfd, hdr, (size_t)hlen) == 0 && body && body_len > 0) {
            write_all_fd(cfd, body, body_len);
        }
    }
}

static char *read_file_limited(const char *path, size_t max_bytes, size_t *out_len) {
    if (!path || !out_len) return NULL;
    *out_len = 0;
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    if (fseek(f, 0, SEEK_END) != 0) {
        fclose(f);
        return NULL;
    }
    long fsz = ftell(f);
    if (fsz < 0 || (size_t)fsz > max_bytes) {
        fclose(f);
        return NULL;
    }
    rewind(f);
    char *buf = malloc((size_t)fsz + 1);
    if (!buf) {
        fclose(f);
        return NULL;
    }
    size_t nr = fread(buf, 1, (size_t)fsz, f);
    fclose(f);
    buf[nr] = '\0';
    *out_len = nr;
    return buf;
}

static int cmd_live_serve(int port, const char *html_path) {
    if (port <= 0 || port > 65535 || !html_path || html_path[0] == '\0') {
        return 1;
    }

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_live_sig;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    int sfd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (sfd < 0) return 1;

    int opt = 1;
    setsockopt(sfd, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = htons((uint16_t)port);

    if (bind(sfd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(sfd);
        return 1;
    }
    if (listen(sfd, 16) < 0) {
        close(sfd);
        return 1;
    }

    while (g_live_running) {
        struct pollfd pfd = { .fd = sfd, .events = POLLIN, .revents = 0 };
        int pr = poll(&pfd, 1, 500);
        if (pr < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (pr == 0 || !(pfd.revents & POLLIN)) continue;

        int cfd = accept(sfd, NULL, NULL);
        if (cfd < 0) {
            if (errno == EINTR) continue;
            break;
        }

        struct pollfd cpfd = { .fd = cfd, .events = POLLIN, .revents = 0 };
        char req[1024];
        memset(req, 0, sizeof(req));
        if (poll(&cpfd, 1, 300) > 0) {
            ssize_t rn = read(cfd, req, sizeof(req) - 1);
            if (rn > 0) {
                req[rn] = '\0';
                if (strncmp(req, "GET /api/telemetry", 18) == 0) {
                    StrBuf sb;
                    sb_init(&sb);
                    build_telemetry_json(&sb);
                    if (!sb.failed && sb.data) {
                        send_http_response(cfd, "200 OK", "application/json; charset=utf-8", sb.data, sb.len);
                    } else {
                        const char *err = "{\"error\":\"telemetry_failed\"}";
                        send_http_response(cfd, "500 Internal Server Error", "application/json", err, strlen(err));
                    }
                    sb_free(&sb);
                } else if (strncmp(req, "POST /api/stop", 14) == 0 || strncmp(req, "GET /api/stop", 13) == 0) {
                    const char *ok = "{\"stopped\":true}\n";
                    send_http_response(cfd, "200 OK", "application/json", ok, strlen(ok));
                    g_live_running = 0;
                } else if (strncmp(req, "GET / ", 6) == 0 || strncmp(req, "GET /index.html", 15) == 0) {
                    size_t hlen = 0;
                    char *hbuf = read_file_limited(html_path, 2U * 1024U * 1024U, &hlen);
                    if (hbuf) {
                        send_http_response(cfd, "200 OK", "text/html; charset=utf-8", hbuf, hlen);
                        free(hbuf);
                    } else {
                        const char *nf = "HTML file not found";
                        send_http_response(cfd, "404 Not Found", "text/plain", nf, strlen(nf));
                    }
                } else {
                    const char *nf = "Not Found";
                    send_http_response(cfd, "404 Not Found", "text/plain", nf, strlen(nf));
                }
            }
        }
        close(cfd);
    }

    close(sfd);
    return 0;
}

static volatile sig_atomic_t g_bat_daemon_running = 1;

static void handle_bat_daemon_sig(int sig) {
    (void)sig;
    g_bat_daemon_running = 0;
}

static int run_battery_daemon_loop(void) {
    qs_ensure_cache_dir();

    int lock_fd = open(qs_cpath("battery_daemon.lock"), O_CREAT | O_RDWR | O_CLOEXEC, 0644);
    if (lock_fd < 0) return 1;
    if (flock(lock_fd, LOCK_EX | LOCK_NB) != 0) {
        close(lock_fd);
        return 0;
    }

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_bat_daemon_sig;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    while (g_bat_daemon_running) {
        int has_bat = 0;
        int pct = 100;
        int ac = 0;
        long long active_v_uv = -1;
        probe_system_power_fast(&has_bat, &pct, &ac, &active_v_uv);
        if (has_bat) {
            handle_auto_power_saver(pct, 1);
            evaluate_low_battery_protection(pct, 1, ac, active_v_uv);
        }

        int wait_sec = (access(qs_cpath("battery_presuspend_ts"), F_OK) == 0) ? 2 : 5;
        for (int s = 0; s < wait_sec && g_bat_daemon_running; s++) {
            sleep(1);
        }
    }

    close(lock_fd);
    return 0;
}

static int cmd_battery_daemon(void) {
    int test_fd = open(qs_cpath("battery_daemon.lock"), O_CREAT | O_RDWR | O_CLOEXEC, 0644);
    if (test_fd >= 0) {
        if (flock(test_fd, LOCK_EX | LOCK_NB) != 0) {
            close(test_fd);
            return 0;
        }
        close(test_fd);
    }

    pid_t pid = fork();
    if (pid < 0) return 1;
    if (pid == 0) {
        if (setsid() < 0) _exit(1);
        pid_t pid2 = fork();
        if (pid2 != 0) _exit(0);
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            if (devnull > STDERR_FILENO) close(devnull);
        }
        execl(qs_bin_cpath("qs-battery"), "qs-battery", "daemon-loop", (char *)NULL);
        _exit(127);
    }
    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    return 0;
}

int main(int argc, char **argv) {
    if (argc >= 2 && strcmp(argv[1], "daemon-loop") == 0) {
        return run_battery_daemon_loop();
    }
    if (argc >= 2 && strcmp(argv[1], "daemon") == 0) {
        return cmd_battery_daemon();
    }
    if (argc >= 2 && (strcmp(argv[1], "devices") == 0 || strcmp(argv[1], "all") == 0)) {
        return cmd_devices();
    }
    if (argc >= 2 && strcmp(argv[1], "telemetry") == 0) {
        return cmd_telemetry();
    }
    if (argc >= 4 && strcmp(argv[1], "live-serve") == 0) {
        errno = 0;
        char *end = NULL;
        long p = strtol(argv[2], &end, 10);
        if (end == argv[2] || errno == ERANGE || *end != '\0' || p <= 0 || p > 65535) {
            return 1;
        }
        return cmd_live_serve((int)p, argv[3]);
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
    if (has_battery && simulate_pct < 0) {
        long long active_v_uv = -1;
        probe_system_power_fast(NULL, NULL, NULL, &active_v_uv);
        evaluate_low_battery_protection(pct, has_battery, ac, active_v_uv);
    }

    printf("{\"has_battery\":%d,\"hasBattery\":%s,\"percent\":%d,\"charging\":%d,\"ac\":%d,\"status\":\"%s\"}\n",
           has_battery,
           has_battery ? "true" : "false",
           pct,
           is_charging,
           ac,
           !has_battery ? "None" : (is_charging ? "Charging" : "Discharging"));
    return 0;
}
