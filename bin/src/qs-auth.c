#define _GNU_SOURCE
#include <ctype.h>
#include <dlfcn.h>
#include <errno.h>
#include <poll.h>
#include <pwd.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <systemd/sd-bus.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#define PAM_SUCCESS 0
#define PAM_PROMPT_ECHO_OFF 1
#define PAM_PROMPT_ECHO_ON 2
#define PAM_ERROR_MSG 3
#define PAM_TEXT_INFO 4
#define MAX_ENROLLED_FINGERS 192
#define MAX_LABEL_BYTES 96

struct pam_message {
    int msg_style;
    const char *msg;
};

struct pam_response {
    char *resp;
    int resp_retcode;
};

struct pam_conv {
    int (*conv)(int num_msg, const struct pam_message **msg, struct pam_response **resp, void *appdata_ptr);
    void *appdata_ptr;
};

typedef void *pam_handle_t;

typedef struct {
    char slot[64];
    char name[MAX_LABEL_BYTES];
} FingerLabelEntry;

typedef struct {
    int done;
    int64_t started_ms;
    char result[64];
    char matched_slot[64];
} FprintVerifyState;

typedef struct {
    int done;
    int stage;
    char result[64];
} FprintEnrollState;

static volatile sig_atomic_t g_stop_fprint = 0;

static void handle_fprint_signal(int sig) {
    (void)sig;
    g_stop_fprint = 1;
}

static int64_t monotonic_ms(void) {
    struct timespec ts = {0, 0};
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000L);
}

static void setup_fprint_process_signals(void) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    (void)prctl(PR_SET_PDEATHSIG, SIGTERM);

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_fprint_signal;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);
}

static void print_json_str(const char *s) {
    putchar('"');
    if (s) {
        for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
            if (*p == '"' || *p == '\\') {
                putchar('\\');
                putchar((int)*p);
            } else if (*p >= 0x20) {
                putchar((int)*p);
            }
        }
    }
    putchar('"');
}

static void sanitize_label(const char *raw, char out[MAX_LABEL_BYTES]) {
    out[0] = '\0';
    if (!raw) return;

    while (*raw && isspace((unsigned char)*raw)) {
        raw++;
    }

    size_t o = 0;
    for (size_t i = 0; raw[i] != '\0' && o + 1 < MAX_LABEL_BYTES; i++) {
        unsigned char c = (unsigned char)raw[i];
        if (c == '\t' || c == '\r' || c == '\n') {
            out[o++] = ' ';
        } else if (c >= 0x20) {
            out[o++] = (char)c;
        }
    }
    while (o > 0 && isspace((unsigned char)out[o - 1])) {
        o--;
    }
    out[o] = '\0';
}

static int resolve_map_paths(char dir_path[512], char map_path[576], char tmp_path[600]) {
    const char *home = getenv("HOME");
    if (!home || !home[0]) {
        struct passwd *pw = getpwuid(getuid());
        home = (pw && pw->pw_dir) ? pw->pw_dir : "";
    }
    if (!home || !home[0]) return -1;

    int n1 = snprintf(dir_path, 512, "%.460s/.cache/quickshell", home);
    if (n1 < 0 || n1 >= 512) return -1;
    int n2 = snprintf(map_path, 576, "%.510s/fingerprints.map", dir_path);
    if (n2 < 0 || n2 >= 576) return -1;
    int n3 = snprintf(tmp_path, 600, "%.570s.tmp.%d", map_path, (int)getpid());
    if (n3 < 0 || n3 >= 600) return -1;
    return 0;
}

static void ensure_cache_dir_exists(const char *dir_path) {
    char parent[512] = {0};
    const char *slash = strrchr(dir_path, '/');
    if (slash && slash > dir_path) {
        size_t plen = (size_t)(slash - dir_path);
        if (plen < sizeof(parent)) {
            memcpy(parent, dir_path, plen);
            parent[plen] = '\0';
            (void)mkdir(parent, 0700);
        }
    }
    (void)mkdir(dir_path, 0700);
}

static int load_label_map(FingerLabelEntry entries[MAX_ENROLLED_FINGERS]) {
    char dir_path[512] = {0};
    char map_path[576] = {0};
    char tmp_path[600] = {0};
    if (resolve_map_paths(dir_path, map_path, tmp_path) < 0) return 0;

    FILE *f = fopen(map_path, "r");
    if (!f) return 0;

    int count = 0;
    char line[256] = {0};
    while (count < MAX_ENROLLED_FINGERS && fgets(line, sizeof(line), f)) {
        char *tab = strchr(line, '\t');
        if (!tab) continue;
        *tab = '\0';
        char *val = tab + 1;
        size_t slen = strlen(line);
        if (slen == 0 || slen >= sizeof(entries[0].slot)) continue;

        snprintf(entries[count].slot, sizeof(entries[count].slot), "%.63s", line);
        sanitize_label(val, entries[count].name);
        count++;
    }
    fclose(f);
    return count;
}

static int save_label_map(const FingerLabelEntry *entries, int count) {
    if (count > 0 && !entries) return -1;
    char dir_path[512] = {0};
    char map_path[576] = {0};
    char tmp_path[600] = {0};
    if (resolve_map_paths(dir_path, map_path, tmp_path) < 0) return -1;

    ensure_cache_dir_exists(dir_path);
    FILE *f = fopen(tmp_path, "w");
    if (!f) return -1;

    for (int i = 0; i < count; i++) {
        if (!entries[i].slot[0]) continue;
        fprintf(f, "%s\t%s\n", entries[i].slot, entries[i].name);
    }
    if (fclose(f) != 0) {
        unlink(tmp_path);
        return -1;
    }
    if (rename(tmp_path, map_path) != 0) {
        unlink(tmp_path);
        return -1;
    }
    return 0;
}

static const char *lookup_slot_label(const FingerLabelEntry *entries, int count, const char *slot) {
    if (!entries || count <= 0 || !slot || !slot[0]) return "";
    for (int i = 0; i < count; i++) {
        if (strcmp(entries[i].slot, slot) == 0) {
            return entries[i].name;
        }
    }
    return "";
}

static void upsert_slot_label(const char *slot, const char *raw_name) {
    if (!slot || !slot[0]) return;
    FingerLabelEntry entries[MAX_ENROLLED_FINGERS];
    memset(entries, 0, sizeof(entries));
    int count = load_label_map(entries);

    char clean[MAX_LABEL_BYTES] = {0};
    sanitize_label(raw_name, clean);

    for (int i = 0; i < count; i++) {
        if (strcmp(entries[i].slot, slot) == 0) {
            snprintf(entries[i].name, sizeof(entries[i].name), "%.95s", clean);
            (void)save_label_map(entries, count);
            return;
        }
    }
    if (count < MAX_ENROLLED_FINGERS) {
        snprintf(entries[count].slot, sizeof(entries[count].slot), "%.63s", slot);
        snprintf(entries[count].name, sizeof(entries[count].name), "%.95s", clean);
        count++;
        (void)save_label_map(entries, count);
    }
}

static void remove_slot_label(const char *slot) {
    if (!slot || !slot[0]) return;
    FingerLabelEntry entries[MAX_ENROLLED_FINGERS];
    memset(entries, 0, sizeof(entries));
    int count = load_label_map(entries);
    int out = 0;
    for (int i = 0; i < count; i++) {
        if (strcmp(entries[i].slot, slot) != 0) {
            if (out != i) entries[out] = entries[i];
            out++;
        }
    }
    (void)save_label_map(entries, out);
}

static int is_valid_slot_id(const char *f) {
    static const char *const std_slots[] = {
        "right-index-finger",
        "right-thumb",
        "left-index-finger",
        "left-thumb",
        "right-middle-finger",
        "left-middle-finger",
        "right-ring-finger",
        "left-ring-finger",
        "right-little-finger",
        "left-little-finger",
        "WINBIO_FINGER_UNSPECIFIED_POS_01",
        "WINBIO_FINGER_UNSPECIFIED_POS_02",
        "WINBIO_FINGER_UNSPECIFIED_POS_03",
        "WINBIO_FINGER_UNSPECIFIED_POS_04",
        "WINBIO_FINGER_UNSPECIFIED_POS_05",
        "WINBIO_FINGER_UNSPECIFIED_POS_06",
        "WINBIO_FINGER_UNSPECIFIED_POS_07",
        "WINBIO_FINGER_UNSPECIFIED_POS_08",
        "WINBIO_FINGER_UNSPECIFIED_POS_09",
        "WINBIO_FINGER_UNSPECIFIED_POS_10"
    };
    if (!f || !f[0]) return 0;
    for (size_t i = 0; i < sizeof(std_slots) / sizeof(std_slots[0]); i++) {
        if (strcmp(f, std_slots[i]) == 0) return 1;
    }
    if (strncmp(f, "custom-", 7) == 0 && strlen(f) == 10 &&
        isdigit((unsigned char)f[7]) && isdigit((unsigned char)f[8]) && isdigit((unsigned char)f[9])) {
        int idx = (f[7] - '0') * 100 + (f[8] - '0') * 10 + (f[9] - '0');
        return idx >= 1 && idx <= 180;
    }
    return 0;
}

static int slot_in_list(const char existing[MAX_ENROLLED_FINGERS][64], int count, const char *candidate) {
    for (int i = 0; i < count; i++) {
        if (strcmp(existing[i], candidate) == 0) return 1;
    }
    return 0;
}

static int pick_next_free_slot(const char existing[MAX_ENROLLED_FINGERS][64], int existing_count, char out_slot[64]) {
    static const char *const preferred[] = {
        "right-index-finger",
        "right-thumb",
        "left-index-finger",
        "left-thumb",
        "right-middle-finger",
        "left-middle-finger",
        "right-ring-finger",
        "left-ring-finger",
        "right-little-finger",
        "left-little-finger",
        "WINBIO_FINGER_UNSPECIFIED_POS_01",
        "WINBIO_FINGER_UNSPECIFIED_POS_02",
        "WINBIO_FINGER_UNSPECIFIED_POS_03",
        "WINBIO_FINGER_UNSPECIFIED_POS_04",
        "WINBIO_FINGER_UNSPECIFIED_POS_05",
        "WINBIO_FINGER_UNSPECIFIED_POS_06",
        "WINBIO_FINGER_UNSPECIFIED_POS_07",
        "WINBIO_FINGER_UNSPECIFIED_POS_08",
        "WINBIO_FINGER_UNSPECIFIED_POS_09",
        "WINBIO_FINGER_UNSPECIFIED_POS_10"
    };
    for (size_t i = 0; i < sizeof(preferred) / sizeof(preferred[0]); i++) {
        if (!slot_in_list(existing, existing_count, preferred[i])) {
            snprintf(out_slot, 64, "%s", preferred[i]);
            return 0;
        }
    }
    for (int idx = 1; idx <= 180; idx++) {
        char cand[32] = {0};
        snprintf(cand, sizeof(cand), "custom-%03d", idx);
        if (!slot_in_list(existing, existing_count, cand)) {
            snprintf(out_slot, 64, "%s", cand);
            return 0;
        }
    }
    return -1;
}

static int open_default_fprint_device(sd_bus **out_bus, char dev_path[256]) {
    if (!out_bus || !dev_path) return -1;
    *out_bus = NULL;
    dev_path[0] = '\0';

    sd_bus *bus = NULL;
    sd_bus_message *reply = NULL;
    sd_bus_error err = SD_BUS_ERROR_NULL;

    if (sd_bus_open_system(&bus) < 0 || !bus) {
        return -1;
    }

    if (sd_bus_call_method(bus,
                           "net.reactivated.Fprint",
                           "/net/reactivated/Fprint/Manager",
                           "net.reactivated.Fprint.Manager",
                           "GetDefaultDevice",
                           &err, &reply, "") < 0) {
        sd_bus_error_free(&err);
        sd_bus_flush_close_unref(bus);
        return -1;
    }

    const char *raw_path = NULL;
    if (sd_bus_message_read(reply, "o", &raw_path) < 0 || !raw_path || !raw_path[0]) {
        sd_bus_message_unref(reply);
        sd_bus_error_free(&err);
        sd_bus_flush_close_unref(bus);
        return -1;
    }

    snprintf(dev_path, 256, "%.250s", raw_path);
    sd_bus_message_unref(reply);
    sd_bus_error_free(&err);
    *out_bus = bus;
    return 0;
}

static int query_enrolled_fingers(sd_bus *bus, const char *dev_path, const char *username,
                                  char fingers[MAX_ENROLLED_FINGERS][64], int *out_count) {
    if (!bus || !dev_path || !username || !out_count) return -1;
    *out_count = 0;

    sd_bus_message *reply = NULL;
    sd_bus_error err = SD_BUS_ERROR_NULL;
    int r = sd_bus_call_method(bus,
                               "net.reactivated.Fprint",
                               dev_path,
                               "net.reactivated.Fprint.Device",
                               "ListEnrolledFingers",
                               &err, &reply, "s", username);
    if (r < 0) {
        int no_prints = sd_bus_error_has_name(&err, "net.reactivated.Fprint.Error.NoEnrolledPrints");
        sd_bus_error_free(&err);
        if (reply) sd_bus_message_unref(reply);
        return no_prints ? 0 : -1;
    }

    int count = 0;
    if (sd_bus_message_enter_container(reply, 'a', "s") >= 0) {
        const char *f = NULL;
        while (count < MAX_ENROLLED_FINGERS && sd_bus_message_read(reply, "s", &f) > 0) {
            if (f && f[0]) {
                snprintf(fingers[count], 64, "%.63s", f);
                count++;
            }
        }
        (void)sd_bus_message_exit_container(reply);
    }

    sd_bus_message_unref(reply);
    sd_bus_error_free(&err);
    *out_count = count;
    return 0;
}

static int wait_bus_step(sd_bus *bus) {
    int fd = sd_bus_get_fd(bus);
    if (fd < 0) return -1;

    int ev = sd_bus_get_events(bus);
    uint64_t usec = 0;
    int timeout_ms = 250;
    if (sd_bus_get_timeout(bus, &usec) >= 0 && usec != UINT64_MAX) {
        uint64_t calc_ms = usec / 1000ULL;
        if (calc_ms < (uint64_t)timeout_ms) {
            timeout_ms = (int)calc_ms;
        }
    }

    struct pollfd pfd = {
        .fd = fd,
        .events = (short)(ev > 0 ? ev : POLLIN),
        .revents = 0
    };
    int pret = poll(&pfd, 1, timeout_ms);
    if (pret < 0 && errno != EINTR) {
        return -1;
    }
    return 0;
}

static int on_verify_finger_selected_signal(sd_bus_message *m, void *userdata, sd_bus_error *ret_error) {
    (void)ret_error;
    if (!m || !userdata) return 0;

    FprintVerifyState *st = (FprintVerifyState *)userdata;
    const char *slot = NULL;
    if (sd_bus_message_read(m, "s", &slot) >= 0 && slot && slot[0] && strcmp(slot, "any") != 0) {
        snprintf(st->matched_slot, sizeof(st->matched_slot), "%.63s", slot);
    }
    return 0;
}

static int on_verify_status_signal(sd_bus_message *m, void *userdata, sd_bus_error *ret_error) {
    (void)ret_error;
    if (!m || !userdata) return 0;

    FprintVerifyState *st = (FprintVerifyState *)userdata;
    const char *res = NULL;
    int done = 0;
    if (sd_bus_message_read(m, "sb", &res, &done) < 0) {
        return 0;
    }

    if (!done) {
        if (monotonic_ms() - st->started_ms >= 220) {
            printf("{\"status\":\"retry\",\"authenticated\":false,\"reason\":\"%.48s\"}\n", res ? res : "verify-retry-scan");
            fflush(stdout);
        }
    } else {
        snprintf(st->result, sizeof(st->result), "%.63s", res ? res : "");
        st->done = 1;
    }
    return 0;
}

static int on_enroll_status_signal(sd_bus_message *m, void *userdata, sd_bus_error *ret_error) {
    (void)ret_error;
    if (!m || !userdata) return 0;

    FprintEnrollState *st = (FprintEnrollState *)userdata;
    const char *res = NULL;
    int done = 0;
    if (sd_bus_message_read(m, "sb", &res, &done) < 0) {
        return 0;
    }

    const char *safe_res = res ? res : "";
    if (!done) {
        if (strcmp(safe_res, "enroll-stage-passed") == 0) {
            st->stage++;
            printf("{\"status\":\"stage\",\"stage\":%d}\n", st->stage);
            fflush(stdout);
        } else {
            printf("{\"status\":\"retry\",\"stage\":%d,\"reason\":\"%.48s\"}\n", st->stage, safe_res[0] ? safe_res : "enroll-retry-scan");
            fflush(stdout);
        }
    } else {
        snprintf(st->result, sizeof(st->result), "%.63s", safe_res);
        if (strcmp(safe_res, "enroll-completed") == 0) {
            st->stage++;
        }
        st->done = 1;
    }
    return 0;
}

static void sleep_interruptible_ms(int total_ms) {
    int waited = 0;
    while (!g_stop_fprint && waited < total_ms) {
        struct timespec ts = {0, 50L * 1000000L};
        nanosleep(&ts, NULL);
        waited += 50;
    }
}

static int run_fingerprint_status(void) {
    sd_bus *bus = NULL;
    char dev_path[256] = {0};
    char fingers[MAX_ENROLLED_FINGERS][64];
    int count = 0;

    struct passwd *pw = getpwuid(getuid());
    if (!pw || !pw->pw_name || !pw->pw_name[0]) {
        printf("{\"available\":false,\"count\":0,\"fingers\":[],\"items\":[]}\n");
        return 0;
    }

    if (open_default_fprint_device(&bus, dev_path) < 0) {
        printf("{\"available\":false,\"count\":0,\"fingers\":[],\"items\":[]}\n");
        return 0;
    }

    if (query_enrolled_fingers(bus, dev_path, pw->pw_name, fingers, &count) < 0) {
        sd_bus_flush_close_unref(bus);
        printf("{\"available\":false,\"count\":0,\"fingers\":[],\"items\":[]}\n");
        return 0;
    }

    FingerLabelEntry labels[MAX_ENROLLED_FINGERS];
    memset(labels, 0, sizeof(labels));
    int label_count = load_label_map(labels);

    printf("{\"available\":true,\"count\":%d,\"fingers\":[", count);
    for (int i = 0; i < count; i++) {
        if (i > 0) putchar(',');
        print_json_str(fingers[i]);
    }
    printf("],\"items\":[");
    for (int i = 0; i < count; i++) {
        if (i > 0) putchar(',');
        const char *nm = lookup_slot_label(labels, label_count, fingers[i]);
        printf("{\"slot\":");
        print_json_str(fingers[i]);
        printf(",\"name\":");
        print_json_str(nm);
        putchar('}');
    }
    printf("]}\n");

    sd_bus_flush_close_unref(bus);
    return 0;
}

static int run_fingerprint_rename(const char *slot, const char *new_name) {
    if (!is_valid_slot_id(slot)) {
        printf("{\"status\":\"error\"}\n");
        return 1;
    }
    upsert_slot_label(slot, new_name ? new_name : "");
    printf("{\"status\":\"renamed\"}\n");
    return 0;
}

static int run_fingerprint_delete_one(const char *slot) {
    if (!is_valid_slot_id(slot)) {
        printf("{\"status\":\"error\"}\n");
        return 1;
    }

    sd_bus *bus = NULL;
    sd_bus_error err = SD_BUS_ERROR_NULL;
    char dev_path[256] = {0};
    char existing[MAX_ENROLLED_FINGERS][64];
    int existing_count = 0;

    struct passwd *pw = getpwuid(getuid());
    if (!pw || !pw->pw_name || !pw->pw_name[0]) {
        printf("{\"status\":\"error\"}\n");
        return 1;
    }

    if (open_default_fprint_device(&bus, dev_path) < 0) {
        printf("{\"status\":\"unavailable\"}\n");
        return 1;
    }

    (void)query_enrolled_fingers(bus, dev_path, pw->pw_name, existing, &existing_count);

    int r = sd_bus_call_method(bus,
                               "net.reactivated.Fprint",
                               dev_path,
                               "net.reactivated.Fprint.Device",
                               "DeleteFinger",
                               &err, NULL, "ss", pw->pw_name, slot);
    if (r < 0 && existing_count == 1 && strcmp(existing[0], slot) == 0) {
        sd_bus_error_free(&err);
        r = sd_bus_call_method(bus,
                               "net.reactivated.Fprint",
                               dev_path,
                               "net.reactivated.Fprint.Device",
                               "DeleteEnrolledFingers",
                               &err, NULL, "s", pw->pw_name);
    }

    int unknown_method = sd_bus_error_has_name(&err, SD_BUS_ERROR_UNKNOWN_METHOD);
    sd_bus_error_free(&err);
    sd_bus_flush_close_unref(bus);

    if (r < 0) {
        printf("{\"status\":\"error\",\"reason\":\"%s\"}\n", unknown_method ? "driver-update-needed" : "dbus-error");
        return 1;
    }

    remove_slot_label(slot);
    printf("{\"status\":\"deleted\"}\n");
    return 0;
}

static int run_fingerprint_clear(void) {
    sd_bus *bus = NULL;
    sd_bus_error err = SD_BUS_ERROR_NULL;
    char dev_path[256] = {0};

    struct passwd *pw = getpwuid(getuid());
    if (!pw || !pw->pw_name || !pw->pw_name[0]) {
        printf("{\"status\":\"error\"}\n");
        return 1;
    }

    if (open_default_fprint_device(&bus, dev_path) < 0) {
        printf("{\"status\":\"unavailable\"}\n");
        return 1;
    }

    int r = sd_bus_call_method(bus,
                               "net.reactivated.Fprint",
                               dev_path,
                               "net.reactivated.Fprint.Device",
                               "DeleteEnrolledFingers",
                               &err, NULL, "s", pw->pw_name);
    int unknown_method = sd_bus_error_has_name(&err, SD_BUS_ERROR_UNKNOWN_METHOD);
    sd_bus_error_free(&err);
    sd_bus_flush_close_unref(bus);

    if (r < 0) {
        printf("{\"status\":\"error\",\"reason\":\"%s\"}\n", unknown_method ? "driver-update-needed" : "dbus-error");
        return 1;
    }

    (void)save_label_map(NULL, 0);

    printf("{\"status\":\"cleared\"}\n");
    return 0;
}

static int run_fingerprint_enroll(const char *arg_name, const char *arg_slot) {
    sd_bus *bus = NULL;
    sd_bus_slot *slot = NULL;
    sd_bus_error err = SD_BUS_ERROR_NULL;
    char dev_path[256] = {0};
    char existing[MAX_ENROLLED_FINGERS][64];
    int existing_count = 0;
    char target_slot[64] = {0};
    int claimed = 0;
    int enrolling = 0;
    int rc = 0;

    setup_fprint_process_signals();

    struct passwd *pw = getpwuid(getuid());
    if (!pw || !pw->pw_name || !pw->pw_name[0]) {
        printf("{\"status\":\"unavailable\"}\n");
        return 1;
    }

    if (open_default_fprint_device(&bus, dev_path) < 0) {
        printf("{\"status\":\"unavailable\"}\n");
        return 1;
    }

    if (query_enrolled_fingers(bus, dev_path, pw->pw_name, existing, &existing_count) < 0) {
        existing_count = 0;
    }

    if (arg_slot && is_valid_slot_id(arg_slot)) {
        snprintf(target_slot, sizeof(target_slot), "%.63s", arg_slot);
    } else if (arg_name && is_valid_slot_id(arg_name) && (!arg_slot || !arg_slot[0])) {
        snprintf(target_slot, sizeof(target_slot), "%.63s", arg_name);
        arg_name = "";
    } else if (pick_next_free_slot(existing, existing_count, target_slot) < 0) {
        printf("{\"status\":\"failed\",\"reason\":\"slots-full\"}\n");
        sd_bus_flush_close_unref(bus);
        return 1;
    }

    if (slot_in_list(existing, existing_count, target_slot)) {
        int del_r = sd_bus_call_method(bus,
                                       "net.reactivated.Fprint",
                                       dev_path,
                                       "net.reactivated.Fprint.Device",
                                       "DeleteFinger",
                                       NULL, NULL, "ss", pw->pw_name, target_slot);
        if (del_r < 0 && existing_count == 1) {
            (void)sd_bus_call_method(bus,
                                     "net.reactivated.Fprint",
                                     dev_path,
                                     "net.reactivated.Fprint.Device",
                                     "DeleteEnrolledFingers",
                                     NULL, NULL, "s", pw->pw_name);
        }
    }

    FprintEnrollState state;
    memset(&state, 0, sizeof(state));

    if (sd_bus_match_signal(bus, &slot,
                            "net.reactivated.Fprint",
                            dev_path,
                            "net.reactivated.Fprint.Device",
                            "EnrollStatus",
                            on_enroll_status_signal, &state) < 0) {
        printf("{\"status\":\"failed\",\"reason\":\"signal-error\"}\n");
        rc = 1;
        goto cleanup;
    }

    if (sd_bus_call_method(bus,
                           "net.reactivated.Fprint",
                           dev_path,
                           "net.reactivated.Fprint.Device",
                           "Claim",
                           &err, NULL, "s", pw->pw_name) < 0) {
        int is_busy = sd_bus_error_has_name(&err, "net.reactivated.Fprint.Error.AlreadyInUse");
        printf("{\"status\":\"%s\"}\n", is_busy ? "busy" : "failed");
        rc = 1;
        goto cleanup;
    }
    claimed = 1;
    sd_bus_error_free(&err);

    if (sd_bus_call_method(bus,
                           "net.reactivated.Fprint",
                           dev_path,
                           "net.reactivated.Fprint.Device",
                           "EnrollStart",
                           &err, NULL, "s", target_slot) < 0) {
        printf("{\"status\":\"failed\",\"reason\":\"start-error\"}\n");
        rc = 1;
        goto cleanup;
    }
    enrolling = 1;
    sd_bus_error_free(&err);

    printf("{\"status\":\"enrolling\",\"stage\":0,\"finger\":");
    print_json_str(target_slot);
    printf("}\n");
    fflush(stdout);

    while (!g_stop_fprint && !state.done) {
        int pr = sd_bus_process(bus, NULL);
        if (pr < 0) {
            enrolling = 0;
            rc = 1;
            goto cleanup;
        }
        if (pr > 0 || state.done) {
            continue;
        }
        if (wait_bus_step(bus) < 0) {
            break;
        }
    }

    if (g_stop_fprint) {
        printf("{\"status\":\"cancelled\"}\n");
        fflush(stdout);
        goto cleanup;
    }

    enrolling = 0;
    if (strcmp(state.result, "enroll-completed") == 0) {
        if (arg_name && arg_name[0]) {
            upsert_slot_label(target_slot, arg_name);
        }
        printf("{\"status\":\"completed\",\"stage\":%d,\"finger\":", state.stage);
        print_json_str(target_slot);
        printf("}\n");
        fflush(stdout);
    } else {
        printf("{\"status\":\"failed\",\"reason\":\"%.48s\"}\n", state.result[0] ? state.result : "enroll-failed");
        fflush(stdout);
        rc = 1;
    }

cleanup:
    sd_bus_error_free(&err);
    if (bus && dev_path[0]) {
        if (enrolling) {
            (void)sd_bus_call_method(bus,
                                     "net.reactivated.Fprint",
                                     dev_path,
                                     "net.reactivated.Fprint.Device",
                                     "EnrollStop",
                                     NULL, NULL, "");
        }
        if (claimed) {
            (void)sd_bus_call_method(bus,
                                     "net.reactivated.Fprint",
                                     dev_path,
                                     "net.reactivated.Fprint.Device",
                                     "Release",
                                     NULL, NULL, "");
        }
    }
    if (slot) sd_bus_slot_unref(slot);
    if (bus) sd_bus_flush_close_unref(bus);
    return rc;
}

static int run_fingerprint_verify_loop(int max_attempts) {
    sd_bus *bus = NULL;
    sd_bus_slot *slot_status = NULL;
    sd_bus_slot *slot_sel = NULL;
    sd_bus_error err = SD_BUS_ERROR_NULL;
    char dev_path[256] = {0};
    char fingers[MAX_ENROLLED_FINGERS][64];
    int finger_count = 0;
    int claimed = 0;
    int verifying = 0;
    int rc = 0;

    setup_fprint_process_signals();

    struct passwd *pw = getpwuid(getuid());
    if (!pw || !pw->pw_name || !pw->pw_name[0]) {
        printf("{\"status\":\"unavailable\",\"authenticated\":false}\n");
        return 0;
    }

    if (open_default_fprint_device(&bus, dev_path) < 0) {
        printf("{\"status\":\"unavailable\",\"authenticated\":false}\n");
        return 0;
    }

    if (query_enrolled_fingers(bus, dev_path, pw->pw_name, fingers, &finger_count) < 0 || finger_count <= 0) {
        printf("{\"status\":\"unavailable\",\"authenticated\":false,\"enrolled\":false}\n");
        goto cleanup;
    }

    FprintVerifyState state;
    memset(&state, 0, sizeof(state));

    if (sd_bus_match_signal(bus, &slot_status,
                            "net.reactivated.Fprint",
                            dev_path,
                            "net.reactivated.Fprint.Device",
                            "VerifyStatus",
                            on_verify_status_signal, &state) < 0) {
        printf("{\"status\":\"unavailable\",\"authenticated\":false}\n");
        goto cleanup;
    }
    (void)sd_bus_match_signal(bus, &slot_sel,
                              "net.reactivated.Fprint",
                              dev_path,
                              "net.reactivated.Fprint.Device",
                              "VerifyFingerSelected",
                              on_verify_finger_selected_signal, &state);

    if (sd_bus_call_method(bus,
                           "net.reactivated.Fprint",
                           dev_path,
                           "net.reactivated.Fprint.Device",
                           "Claim",
                           &err, NULL, "s", pw->pw_name) < 0) {
        int is_busy = sd_bus_error_has_name(&err, "net.reactivated.Fprint.Error.AlreadyInUse");
        printf("{\"status\":\"%s\",\"authenticated\":false}\n", is_busy ? "busy" : "unavailable");
        goto cleanup;
    }
    claimed = 1;
    sd_bus_error_free(&err);

    int stale_resets = 0;
    for (int attempt = 0; attempt < max_attempts && !g_stop_fprint; attempt++) {
        memset(&state, 0, sizeof(state));
        state.started_ms = monotonic_ms();

        if (sd_bus_call_method(bus,
                               "net.reactivated.Fprint",
                               dev_path,
                               "net.reactivated.Fprint.Device",
                               "VerifyStart",
                               &err, NULL, "s", "any") < 0) {
            sd_bus_error_free(&err);
            break;
        }
        verifying = 1;
        if (stale_resets == 0) {
            printf("{\"status\":\"listening\",\"authenticated\":false,\"attempt\":%d}\n", attempt + 1);
            fflush(stdout);
        }

        while (!g_stop_fprint && !state.done) {
            int pr = sd_bus_process(bus, NULL);
            if (pr < 0) {
                verifying = 0;
                goto cleanup;
            }
            if (pr > 0 || state.done) {
                continue;
            }
            if (wait_bus_step(bus) < 0) {
                break;
            }
        }

        if (g_stop_fprint) {
            break;
        }

        verifying = 0;
        if (strcmp(state.result, "verify-match") == 0) {
            if (!state.matched_slot[0]) {
                sd_bus_message *mrep = NULL;
                if (sd_bus_call_method(bus,
                                       "net.reactivated.Fprint",
                                       dev_path,
                                       "net.reactivated.Fprint.Device",
                                       "GetLastMatchedFinger",
                                       NULL, &mrep, "") >= 0 && mrep) {
                    const char *mslot = NULL;
                    if (sd_bus_message_read(mrep, "s", &mslot) >= 0 && mslot && mslot[0]) {
                        snprintf(state.matched_slot, sizeof(state.matched_slot), "%.63s", mslot);
                    }
                    sd_bus_message_unref(mrep);
                }
            }

            FingerLabelEntry labels[MAX_ENROLLED_FINGERS];
            memset(labels, 0, sizeof(labels));
            int lcnt = load_label_map(labels);
            const char *nm = lookup_slot_label(labels, lcnt, state.matched_slot);

            printf("{\"status\":\"ok\",\"authenticated\":true,\"method\":\"fingerprint\",\"user\":\"%.64s\",\"slot\":", pw->pw_name);
            print_json_str(state.matched_slot);
            printf(",\"name\":");
            print_json_str(nm);
            printf("}\n");
            fflush(stdout);
            rc = 0;
            goto cleanup;
        }

        if (attempt == 0 && stale_resets < 2 && (monotonic_ms() - state.started_ms) < 220) {
            stale_resets++;
            attempt--;
            struct timespec ts = {0, 80L * 1000000L};
            nanosleep(&ts, NULL);
            continue;
        }
        stale_resets = 0;

        if (attempt + 1 < max_attempts) {
            printf("{\"status\":\"no-match\",\"authenticated\":false,\"attempt\":%d}\n", attempt + 1);
            fflush(stdout);
            sleep_interruptible_ms(320);
        } else {
            printf("{\"status\":\"%s\",\"authenticated\":false}\n", max_attempts == 1 ? "no-match" : "exhausted");
            fflush(stdout);
        }
    }

cleanup:
    sd_bus_error_free(&err);
    if (bus && dev_path[0]) {
        if (verifying) {
            (void)sd_bus_call_method(bus,
                                     "net.reactivated.Fprint",
                                     dev_path,
                                     "net.reactivated.Fprint.Device",
                                     "VerifyStop",
                                     NULL, NULL, "");
        }
        if (claimed) {
            (void)sd_bus_call_method(bus,
                                     "net.reactivated.Fprint",
                                     dev_path,
                                     "net.reactivated.Fprint.Device",
                                     "Release",
                                     NULL, NULL, "");
        }
    }
    if (slot_sel) sd_bus_slot_unref(slot_sel);
    if (slot_status) sd_bus_slot_unref(slot_status);
    if (bus) sd_bus_flush_close_unref(bus);
    return rc;
}

static int append_plain_secret(sd_bus_message *m, const char *session_path, const char *secret, size_t secret_len) {
    if (!m || !session_path) return -1;
    if (sd_bus_message_open_container(m, 'r', "oayays") < 0) return -1;
    if (sd_bus_message_append_basic(m, 'o', session_path) < 0) return -1;
    if (sd_bus_message_append_array(m, 'y', NULL, 0) < 0) return -1;
    if (sd_bus_message_append_array(m, 'y', secret ? secret : "", secret_len) < 0) return -1;
    if (sd_bus_message_append_basic(m, 's', "text/plain") < 0) return -1;
    if (sd_bus_message_close_container(m) < 0) return -1;
    return 0;
}

static int read_password_for_keyring(char *buf, size_t cap) {
    if (!buf || cap < 2) return -1;
    memset(buf, 0, cap);

    if (isatty(STDIN_FILENO)) {
        struct termios saved;
        struct termios hidden;
        int has_tios = (tcgetattr(STDIN_FILENO, &saved) == 0);
        if (has_tios) {
            hidden = saved;
            hidden.c_lflag &= (tcflag_t)~(ECHO | ECHOE | ECHOK | ECHONL);
            (void)tcsetattr(STDIN_FILENO, TCSAFLUSH, &hidden);
        }
        fprintf(stderr, "Senha atual de login (para liberar chaveiros no boot via digital): ");
        fflush(stderr);
        char *ok = fgets(buf, (int)cap, stdin);
        if (has_tios) {
            (void)tcsetattr(STDIN_FILENO, TCSAFLUSH, &saved);
        }
        fprintf(stderr, "\n");
        if (!ok) return -1;
    } else {
        if (!fgets(buf, (int)cap, stdin)) return -1;
    }

    size_t len = strlen(buf);
    while (len > 0 && (buf[len - 1] == '\n' || buf[len - 1] == '\r')) {
        buf[--len] = '\0';
    }
    return 0;
}

static int change_collection_master_to_empty(sd_bus *bus, const char *col_path,
                                            const char *session_path, const char *password, size_t pw_len,
                                            char *err_out, size_t err_cap) {
    sd_bus_message *call = NULL;
    sd_bus_message *reply = NULL;
    sd_bus_error err = SD_BUS_ERROR_NULL;
    int rc = -1;

    if (sd_bus_message_new_method_call(bus, &call,
                                       "org.freedesktop.secrets",
                                       "/org/freedesktop/secrets",
                                       "org.gnome.keyring.InternalUnsupportedGuiltRiddenInterface",
                                       "ChangeWithMasterPassword") < 0) {
        goto cleanup;
    }
    if (sd_bus_message_append_basic(call, 'o', col_path) < 0) goto cleanup;
    if (append_plain_secret(call, session_path, password, pw_len) < 0) goto cleanup;
    if (append_plain_secret(call, session_path, "", 0) < 0) goto cleanup;

    if (sd_bus_call(bus, call, 15000000ULL, &err, &reply) < 0) {
        if (err_out && err_cap > 0) {
            snprintf(err_out, err_cap, "%.250s", err.message ? err.message : (err.name ? err.name : "dbus error"));
        }
        goto cleanup;
    }
    rc = 0;

cleanup:
    sd_bus_error_free(&err);
    if (reply) sd_bus_message_unref(reply);
    if (call) sd_bus_message_unref(call);
    return rc;
}

static int run_keyring_auto_unlock(void) {
    sd_bus *bus = NULL;
    sd_bus_message *sess_reply = NULL;
    sd_bus_message *cols_reply = NULL;
    sd_bus_error err = SD_BUS_ERROR_NULL;
    char password[512] = {0};
    char session_path[256] = {0};
    char cols[16][256];
    int col_count = 0;
    int updated = 0;
    int failed = 0;
    char last_err[256] = {0};
    int rc = 1;

    if (read_password_for_keyring(password, sizeof(password)) < 0) {
        printf("{\"status\":\"error\",\"message\":\"No password provided\"}\n");
        goto cleanup;
    }

    if (sd_bus_open_user(&bus) < 0 || !bus) {
        printf("{\"status\":\"error\",\"message\":\"Session bus unavailable\"}\n");
        goto cleanup;
    }

    if (sd_bus_call_method(bus,
                           "org.freedesktop.secrets",
                           "/org/freedesktop/secrets",
                           "org.freedesktop.Secret.Service",
                           "OpenSession",
                           &err, &sess_reply, "sv", "plain", "s", "") < 0) {
        printf("{\"status\":\"error\",\"message\":");
        print_json_str(err.message ? err.message : "OpenSession failed");
        printf("}\n");
        goto cleanup;
    }
    if (sd_bus_message_skip(sess_reply, "v") < 0) goto cleanup;
    const char *raw_sess = NULL;
    if (sd_bus_message_read(sess_reply, "o", &raw_sess) < 0 || !raw_sess || !raw_sess[0]) goto cleanup;
    snprintf(session_path, sizeof(session_path), "%.250s", raw_sess);

    sd_bus_error_free(&err);
    if (sd_bus_get_property(bus,
                            "org.freedesktop.secrets",
                            "/org/freedesktop/secrets",
                            "org.freedesktop.Secret.Service",
                            "Collections",
                            &err, &cols_reply, "ao") < 0) {
        printf("{\"status\":\"error\",\"message\":");
        print_json_str(err.message ? err.message : "Collections query failed");
        printf("}\n");
        goto cleanup;
    }

    if (sd_bus_message_enter_container(cols_reply, 'a', "o") >= 0) {
        const char *cp = NULL;
        while (col_count < 16 && sd_bus_message_read(cols_reply, "o", &cp) > 0) {
            if (!cp || !cp[0]) continue;
            if (strcmp(cp, "/org/freedesktop/secrets/collection/session") == 0) continue;
            snprintf(cols[col_count], 256, "%.250s", cp);
            col_count++;
        }
        (void)sd_bus_message_exit_container(cols_reply);
    }

    size_t pw_len = strlen(password);
    for (int i = 0; i < col_count; i++) {
        char cerr[256] = {0};
        if (change_collection_master_to_empty(bus, cols[i], session_path, password, pw_len, cerr, sizeof(cerr)) == 0) {
            updated++;
        } else {
            failed++;
            snprintf(last_err, sizeof(last_err), "%.250s", cerr);
        }
    }

    if (updated > 0 && failed == 0) {
        printf("{\"status\":\"ok\",\"updated\":%d}\n", updated);
        rc = 0;
    } else if (updated > 0) {
        printf("{\"status\":\"partial\",\"updated\":%d,\"failed\":%d,\"message\":", updated, failed);
        print_json_str(last_err);
        printf("}\n");
        rc = 0;
    } else if (col_count == 0) {
        printf("{\"status\":\"ok\",\"updated\":0}\n");
        rc = 0;
    } else {
        printf("{\"status\":\"error\",\"updated\":0,\"failed\":%d,\"message\":", failed);
        print_json_str(last_err[0] ? last_err : "Failed to update keyring");
        printf("}\n");
    }

cleanup:
    explicit_bzero(password, sizeof(password));
    sd_bus_error_free(&err);
    if (cols_reply) sd_bus_message_unref(cols_reply);
    if (sess_reply) sd_bus_message_unref(sess_reply);
    if (bus) sd_bus_flush_close_unref(bus);
    return rc;
}

static int converse(int num_msg, const struct pam_message **msg, struct pam_response **resp, void *appdata_ptr) {
    if (num_msg <= 0 || !resp || !msg) return 19;
    struct pam_response *reply = calloc((size_t)num_msg, sizeof(struct pam_response));
    if (!reply) return 19;

    for (int i = 0; i < num_msg; i++) {
        if (msg[i]->msg_style == PAM_PROMPT_ECHO_OFF || msg[i]->msg_style == PAM_PROMPT_ECHO_ON) {
            reply[i].resp = strdup((const char *)appdata_ptr);
        } else {
            reply[i].resp = NULL;
        }
        reply[i].resp_retcode = 0;
    }
    *resp = reply;
    return PAM_SUCCESS;
}

int main(int argc, char **argv) {
    if (argc > 1) {
        if (strcmp(argv[1], "fingerprint") == 0) {
            return run_fingerprint_verify_loop(5);
        }
        if (strcmp(argv[1], "fingerprint-test") == 0) {
            return run_fingerprint_verify_loop(3);
        }
        if (strcmp(argv[1], "fingerprint-status") == 0) {
            return run_fingerprint_status();
        }
        if (strcmp(argv[1], "fingerprint-enroll") == 0) {
            return run_fingerprint_enroll(argc > 2 ? argv[2] : "", argc > 3 ? argv[3] : "");
        }
        if (strcmp(argv[1], "fingerprint-rename") == 0 && argc > 3) {
            return run_fingerprint_rename(argv[2], argv[3]);
        }
        if (strcmp(argv[1], "fingerprint-delete") == 0 && argc > 2) {
            return run_fingerprint_delete_one(argv[2]);
        }
        if (strcmp(argv[1], "fingerprint-clear") == 0) {
            return run_fingerprint_clear();
        }
        if (strcmp(argv[1], "keyring-auto-unlock") == 0) {
            return run_keyring_auto_unlock();
        }
    }

    char password[512] = {0};
    if (fgets(password, sizeof(password), stdin) == NULL) {
        printf("{\"status\":\"error\",\"authenticated\":false,\"message\":\"No input provided\"}\n");
        return 1;
    }

    size_t len = strlen(password);
    while (len > 0 && (password[len - 1] == '\n' || password[len - 1] == '\r')) {
        password[len - 1] = '\0';
        len--;
    }

    void *handle = dlopen("libpam.so.0", RTLD_NOW);
    if (!handle) {
        handle = dlopen("/usr/lib/x86_64-linux-gnu/libpam.so.0", RTLD_NOW);
    }
    if (!handle) {
        handle = dlopen("/usr/lib64/libpam.so.0", RTLD_NOW);
    }
    if (!handle) {
        explicit_bzero(password, sizeof(password));
        printf("{\"status\":\"error\",\"authenticated\":false,\"message\":\"Failed to load libpam\"}\n");
        return 1;
    }

    int (*p_pam_start)(const char *, const char *, const struct pam_conv *, pam_handle_t *) = dlsym(handle, "pam_start");
    int (*p_pam_authenticate)(pam_handle_t, int) = dlsym(handle, "pam_authenticate");
    int (*p_pam_end)(pam_handle_t, int) = dlsym(handle, "pam_end");
    const char *(*p_pam_strerror)(pam_handle_t, int) = dlsym(handle, "pam_strerror");

    if (!p_pam_start || !p_pam_authenticate || !p_pam_end) {
        dlclose(handle);
        explicit_bzero(password, sizeof(password));
        printf("{\"status\":\"error\",\"authenticated\":false,\"message\":\"Failed to resolve pam symbols\"}\n");
        return 1;
    }

    struct passwd *pw = getpwuid(getuid());
    if (!pw) {
        dlclose(handle);
        explicit_bzero(password, sizeof(password));
        printf("{\"status\":\"error\",\"authenticated\":false,\"message\":\"Cannot determine current user\"}\n");
        return 1;
    }

    pam_handle_t pamh = NULL;
    struct pam_conv conv = { converse, password };

    // Usa /etc/pam.d/qs-auth (validação rápida de senha pura) se presente, garantindo 0 espera do pam_fprintd
    const char *default_svc = (access("/etc/pam.d/qs-auth", R_OK) == 0) ? "qs-auth" : "sddm";
    const char *service = (argc > 1 && strcmp(argv[1], "login") == 0) ? "login" : default_svc;
    int ret = p_pam_start(service, pw->pw_name, &conv, &pamh);
    if (ret != PAM_SUCCESS) {
        dlclose(handle);
        explicit_bzero(password, sizeof(password));
        printf("{\"status\":\"error\",\"authenticated\":false,\"message\":\"pam_start failed\"}\n");
        return 1;
    }

    ret = p_pam_authenticate(pamh, 0);

    char err_buf[256] = {0};
    if (ret != PAM_SUCCESS && p_pam_strerror) {
        const char *err = p_pam_strerror(pamh, ret);
        if (err) {
            snprintf(err_buf, sizeof(err_buf), "%s", err);
        }
    }

    p_pam_end(pamh, ret);
    dlclose(handle);
    explicit_bzero(password, sizeof(password));

    if (ret == PAM_SUCCESS) {
        printf("{\"status\":\"ok\",\"authenticated\":true,\"user\":\"%s\"}\n", pw->pw_name);
        return 0;
    } else {
        printf("{\"status\":\"error\",\"authenticated\":false,\"message\":\"%s\"}\n", err_buf[0] ? err_buf : "Authentication failed");
        return 1;
    }
}
