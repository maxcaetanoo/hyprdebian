/*
 * qs-calendar.c
 *
 * Backend nativo em C para Agenda e Calendário local com daemon autônomo
 * de alertas e recuperação de compromissos/tarefas atrasados caso o computador
 * tenha ficado desligado ou suspenso.
 *
 * Cache centralizado em: ~/.cache/quickshell/calendar/ (Regra 6)
 * Compilação: gcc -O2 -march=native -s -Wall -Wextra qs-calendar.c -o qs-calendar
 */

#define _GNU_SOURCE
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <limits.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include "qs-paths.h"

#define MAX_EVENTS 512
#define MAX_NOTIFIED 2048
#define MAX_TITLE_LEN 160
#define MAX_DESC_LEN 320
#define MAX_ID_LEN 128

#define CAL_DIR_REL "calendar"
#define DAEMON_POLL_SEC 30
#define MISSED_WINDOW_SEC (30L * 86400L)

typedef struct {
    char id[MAX_ID_LEN];
    char title[MAX_TITLE_LEN];
    char desc[MAX_DESC_LEN];
    char date[16];          // YYYY-MM-DD
    char start_time[8];     // HH:MM
    char end_time[8];       // HH:MM
    int all_day;
    char color[16];         // #RRGGBB
    int remind_min;
    int done;
    int64_t start_ts;
    int64_t end_ts;
    int64_t created_at;
} CalEvent;

typedef struct {
    char key[192];          // id|start_ts
    int64_t notified_at;
} NotifiedEntry;

static void copy_str(char *dst, size_t dst_sz, const char *src) {
    if (!dst || dst_sz == 0) return;
    if (!src) {
        dst[0] = '\0';
        return;
    }
    size_t len = strlen(src);
    if (len >= dst_sz) len = dst_sz - 1;
    memcpy(dst, src, len);
    dst[len] = '\0';
}

static void cal_path(const char *filename, char *out, size_t out_sz) {
    if (!out || out_sz == 0) return;
    int n = snprintf(out, out_sz, "%s/%s/%s", qs_cache_dir(), CAL_DIR_REL, filename ? filename : "");
    if (n < 0 || (size_t)n >= out_sz) {
        out[0] = '\0';
    }
}

static void ensure_cal_dir(void) {
    qs_ensure_cache_dir();
    char dir[PATH_MAX] = {0};
    int n = snprintf(dir, sizeof(dir), "%s/%s", qs_cache_dir(), CAL_DIR_REL);
    if (n > 0 && (size_t)n < sizeof(dir)) {
        mkdir(dir, 0755);
    }
}

static int is_pt_br_locale(void) {
    FILE *f = fopen(qs_cpath("locale"), "r");
    if (!f) return 0; // Padrão en-US (Regra 3)
    char buf[32] = {0};
    int is_pt = 0;
    if (fgets(buf, sizeof(buf), f)) {
        if (strncasecmp(buf, "pt", 2) == 0) is_pt = 1;
    }
    fclose(f);
    return is_pt;
}

static void normalize_color(const char *in, char *out, size_t out_sz) {
    if (!out || out_sz < 8) return;
    if (!in || in[0] == '\0') {
        snprintf(out, out_sz, "#039BE5");
        return;
    }
    while (*in && isspace((unsigned char)*in)) in++;
    if (in[0] == '#' && strlen(in) >= 7) {
        int ok = 1;
        for (int i = 1; i <= 6; i++) {
            if (!isxdigit((unsigned char)in[i])) {
                ok = 0;
                break;
            }
        }
        if (ok) {
            out[0] = '#';
            for (int i = 1; i <= 6; i++) {
                out[i] = (char)toupper((unsigned char)in[i]);
            }
            out[7] = '\0';
            return;
        }
    }
    snprintf(out, out_sz, "#039BE5");
}

static void json_write_escaped(FILE *f, const char *s) {
    if (!f) return;
    fputc('"', f);
    if (s) {
        for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
            switch (*p) {
                case '"':  fputs("\\\"", f); break;
                case '\\': fputs("\\\\", f); break;
                case '\n': fputs("\\n", f); break;
                case '\r': break;
                case '\t': fputs("\\t", f); break;
                default:
                    if (*p >= 0x20) fputc(*p, f);
                    break;
            }
        }
    }
    fputc('"', f);
}

static char *read_entire_file(const char *path) {
    if (!path || path[0] == '\0') return NULL;
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    if (fseek(f, 0, SEEK_END) != 0) {
        fclose(f);
        return NULL;
    }
    long sz = ftell(f);
    if (sz < 0 || sz > 16L * 1024L * 1024L) {
        fclose(f);
        return NULL;
    }
    rewind(f);
    char *buf = malloc((size_t)sz + 1);
    if (!buf) {
        fclose(f);
        return NULL;
    }
    size_t rd = fread(buf, 1, (size_t)sz, f);
    fclose(f);
    buf[rd] = '\0';
    return buf;
}

static const char *json_find_field(const char *obj, const char *key) {
    if (!obj || !key) return NULL;
    char pat[128] = {0};
    int n = snprintf(pat, sizeof(pat), "\"%s\"", key);
    if (n <= 0 || (size_t)n >= sizeof(pat)) return NULL;

    const char *p = obj;
    while ((p = strstr(p, pat)) != NULL) {
        const char *after = p + n;
        while (*after && isspace((unsigned char)*after)) after++;
        if (*after == ':') {
            after++;
            while (*after && isspace((unsigned char)*after)) after++;
            return after;
        }
        p += n;
    }
    return NULL;
}

static bool json_get_string(const char *obj, const char *key, char *out, size_t out_sz) {
    if (!out || out_sz == 0) return false;
    out[0] = '\0';
    const char *p = json_find_field(obj, key);
    if (!p || *p != '"') return false;
    p++;
    size_t i = 0;
    while (*p && *p != '"' && i + 1 < out_sz) {
        if (*p == '\\' && p[1]) {
            p++;
            switch (*p) {
                case 'n':  out[i++] = '\n'; break;
                case 't':  out[i++] = '\t'; break;
                case 'r':  break;
                case '"':  out[i++] = '"'; break;
                case '\\': out[i++] = '\\'; break;
                case '/':  out[i++] = '/'; break;
                default:   out[i++] = *p; break;
            }
            p++;
        } else {
            out[i++] = *p++;
        }
    }
    out[i] = '\0';
    return true;
}

static bool json_get_i64(const char *obj, const char *key, int64_t *out) {
    if (!out) return false;
    const char *p = json_find_field(obj, key);
    if (!p) return false;
    if (*p != '-' && !isdigit((unsigned char)*p)) return false;
    errno = 0;
    char *end = NULL;
    long long v = strtoll(p, &end, 10);
    if (end == p || errno == ERANGE) return false;
    *out = (int64_t)v;
    return true;
}

static const char *find_json_obj_end(const char *start) {
    if (!start || *start != '{') return NULL;
    int depth = 0;
    bool in_str = false;
    for (const char *p = start; *p; p++) {
        if (in_str) {
            if (*p == '\\' && p[1]) {
                p++;
            } else if (*p == '"') {
                in_str = false;
            }
        } else {
            if (*p == '"') {
                in_str = true;
            } else if (*p == '{') {
                depth++;
            } else if (*p == '}') {
                depth--;
                if (depth == 0) return p;
            }
        }
    }
    return NULL;
}

static int64_t make_local_timestamp(const char *date_str, const char *time_str, int all_day) {
    int y = 0, m = 0, d = 0, hh = 9, mm = 0;
    if (!date_str || sscanf(date_str, "%d-%d-%d", &y, &m, &d) != 3) return 0;
    if (!all_day && time_str && time_str[0] != '\0') {
        if (sscanf(time_str, "%d:%d", &hh, &mm) != 2) {
            hh = 9;
            mm = 0;
        }
    }
    if (y < 1970 || y > 2100 || m < 1 || m > 12 || d < 1 || d > 31) return 0;
    if (hh < 0 || hh > 23) hh = 0;
    if (mm < 0 || mm > 59) mm = 0;

    struct tm t;
    memset(&t, 0, sizeof(t));
    t.tm_year = y - 1900;
    t.tm_mon = m - 1;
    t.tm_mday = d;
    t.tm_hour = hh;
    t.tm_min = mm;
    t.tm_sec = 0;
    t.tm_isdst = -1;
    time_t res = mktime(&t);
    return (res == (time_t)-1) ? 0 : (int64_t)res;
}

/* -------------------------------------------------------------------------
 * Persistência de Eventos Locais
 * ------------------------------------------------------------------------- */
static int load_events(CalEvent *arr, int max_count) {
    char path[PATH_MAX] = {0};
    cal_path("events.json", path, sizeof(path));
    char *buf = read_entire_file(path);
    if (!buf) return 0;

    int count = 0;
    const char *p = strchr(buf, '[');
    if (p) {
        p++;
        while (*p && count < max_count) {
            const char *obj_s = strchr(p, '{');
            if (!obj_s) break;
            const char *obj_e = find_json_obj_end(obj_s);
            if (!obj_e) break;

            size_t len = (size_t)(obj_e - obj_s + 1);
            char *obj = malloc(len + 1);
            if (obj) {
                memcpy(obj, obj_s, len);
                obj[len] = '\0';

                CalEvent *ev = &arr[count];
                memset(ev, 0, sizeof(*ev));
                json_get_string(obj, "id", ev->id, sizeof(ev->id));
                json_get_string(obj, "title", ev->title, sizeof(ev->title));
                json_get_string(obj, "desc", ev->desc, sizeof(ev->desc));
                json_get_string(obj, "date", ev->date, sizeof(ev->date));
                json_get_string(obj, "start_time", ev->start_time, sizeof(ev->start_time));
                json_get_string(obj, "end_time", ev->end_time, sizeof(ev->end_time));
                json_get_string(obj, "color", ev->color, sizeof(ev->color));

                int64_t v = 0;
                if (json_get_i64(obj, "all_day", &v)) ev->all_day = (v != 0);
                if (json_get_i64(obj, "remind_min", &v)) ev->remind_min = (int)v;
                if (json_get_i64(obj, "done", &v)) ev->done = (v != 0);
                if (json_get_i64(obj, "start_ts", &v)) ev->start_ts = v;
                if (json_get_i64(obj, "end_ts", &v)) ev->end_ts = v;
                if (json_get_i64(obj, "created_at", &v)) ev->created_at = v;

                normalize_color(ev->color, ev->color, sizeof(ev->color));
                if (ev->start_ts <= 0 && ev->date[0] != '\0') {
                    ev->start_ts = make_local_timestamp(ev->date, ev->start_time, ev->all_day);
                }
                if (ev->id[0] != '\0' && ev->date[0] != '\0') {
                    count++;
                }
                free(obj);
            }
            p = obj_e + 1;
        }
    }

    free(buf);
    return count;
}

static bool save_events(const CalEvent *arr, int count) {
    ensure_cal_dir();
    char path[PATH_MAX] = {0};
    char tmp[PATH_MAX] = {0};
    cal_path("events.json", path, sizeof(path));
    int n = snprintf(tmp, sizeof(tmp), "%s.tmp", path);
    if (n <= 0 || (size_t)n >= sizeof(tmp)) return false;

    FILE *f = fopen(tmp, "w");
    if (!f) return false;

    fputs("[\n", f);
    for (int i = 0; i < count; i++) {
        const CalEvent *e = &arr[i];
        fputs("  {", f);
        fputs("\"id\":", f); json_write_escaped(f, e->id);
        fputs(",\"title\":", f); json_write_escaped(f, e->title);
        fputs(",\"desc\":", f); json_write_escaped(f, e->desc);
        fputs(",\"date\":", f); json_write_escaped(f, e->date);
        fputs(",\"start_time\":", f); json_write_escaped(f, e->start_time);
        fputs(",\"end_time\":", f); json_write_escaped(f, e->end_time);
        fprintf(f, ",\"all_day\":%d", e->all_day ? 1 : 0);
        fputs(",\"color\":", f); json_write_escaped(f, e->color);
        fprintf(f, ",\"remind_min\":%d,\"done\":%d,\"start_ts\":%" PRId64 ",\"end_ts\":%" PRId64 ",\"created_at\":%" PRId64 "}%s\n",
                e->remind_min, e->done ? 1 : 0, e->start_ts, e->end_ts, e->created_at,
                (i + 1 < count) ? "," : "");
    }
    fputs("]\n", f);
    fclose(f);
    return (rename(tmp, path) == 0);
}

/* -------------------------------------------------------------------------
 * Persistência de Alertas Já Disparados
 * ------------------------------------------------------------------------- */
static int load_notified(NotifiedEntry *arr, int max_count) {
    char path[PATH_MAX] = {0};
    cal_path("notified.json", path, sizeof(path));
    char *buf = read_entire_file(path);
    if (!buf) return 0;

    int count = 0;
    const char *p = strchr(buf, '[');
    if (p) {
        p++;
        while (*p && count < max_count) {
            const char *obj_s = strchr(p, '{');
            if (!obj_s) break;
            const char *obj_e = find_json_obj_end(obj_s);
            if (!obj_e) break;

            size_t len = (size_t)(obj_e - obj_s + 1);
            char *obj = malloc(len + 1);
            if (obj) {
                memcpy(obj, obj_s, len);
                obj[len] = '\0';
                NotifiedEntry *ne = &arr[count];
                memset(ne, 0, sizeof(*ne));
                json_get_string(obj, "key", ne->key, sizeof(ne->key));
                json_get_i64(obj, "at", &ne->notified_at);
                if (ne->key[0] != '\0') count++;
                free(obj);
            }
            p = obj_e + 1;
        }
    }
    free(buf);
    return count;
}

static bool save_notified(const NotifiedEntry *arr, int count) {
    ensure_cal_dir();
    char path[PATH_MAX] = {0};
    char tmp[PATH_MAX] = {0};
    cal_path("notified.json", path, sizeof(path));
    int n = snprintf(tmp, sizeof(tmp), "%s.tmp", path);
    if (n <= 0 || (size_t)n >= sizeof(tmp)) return false;

    int64_t cutoff = (int64_t)time(NULL) - 90L * 86400L;
    FILE *f = fopen(tmp, "w");
    if (!f) return false;
    fputs("[\n", f);
    int written = 0;
    for (int i = 0; i < count; i++) {
        if (arr[i].notified_at > 0 && arr[i].notified_at < cutoff) continue;
        if (written > 0) fputs(",\n", f);
        fputs("  {\"key\":", f);
        json_write_escaped(f, arr[i].key);
        fprintf(f, ",\"at\":%" PRId64 "}", arr[i].notified_at);
        written++;
    }
    fputs("\n]\n", f);
    fclose(f);
    return (rename(tmp, path) == 0);
}

static bool is_notified(const NotifiedEntry *arr, int count, const char *key) {
    for (int i = 0; i < count; i++) {
        if (strcmp(arr[i].key, key) == 0) return true;
    }
    return false;
}

static void mark_notified(NotifiedEntry *arr, int *count, int max_count, const char *key, int64_t now) {
    if (is_notified(arr, *count, key)) return;
    int idx = *count;
    if (idx >= max_count) {
        memmove(&arr[0], &arr[1], sizeof(NotifiedEntry) * (size_t)(max_count - 1));
        idx = max_count - 1;
    } else {
        (*count)++;
    }
    memset(&arr[idx], 0, sizeof(arr[idx]));
    copy_str(arr[idx].key, sizeof(arr[idx].key), key);
    arr[idx].notified_at = now;
}

/* -------------------------------------------------------------------------
 * Notificações e Recuperação de Alertas Perdidos (PC desligado / suspenso)
 * ------------------------------------------------------------------------- */
static void send_notification(const char *app_name, const char *urgency,
                              const char *summary, const char *body) {
    pid_t pid = fork();
    if (pid == 0) {
        int devnull = open("/dev/null", O_WRONLY);
        if (devnull >= 0) {
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            close(devnull);
        }
        char *argv[] = {
            "notify-send",
            "-a", (char *)(app_name ? app_name : "Calendar"),
            "-u", (char *)(urgency ? urgency : "normal"),
            "-i", "office-calendar",
            (char *)(summary ? summary : ""),
            (char *)(body ? body : ""),
            NULL
        };
        execvp("notify-send", argv);
        _exit(127);
    }
    if (pid > 0) {
        int st = 0;
        while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
    }

    const char *bell = qs_cpath("kitchen_bell.wav");
    if (access(bell, R_OK) == 0) {
        pid_t spid = fork();
        if (spid == 0) {
            setsid();
            int devnull = open("/dev/null", O_WRONLY);
            if (devnull >= 0) {
                dup2(devnull, STDOUT_FILENO);
                dup2(devnull, STDERR_FILENO);
                close(devnull);
            }
            char *sargv[] = { "pw-play", (char *)bell, NULL };
            execvp("pw-play", sargv);
            _exit(127);
        }
    }
}

static void format_elapsed_ago(int64_t diff_sec, int is_pt, char *out, size_t out_sz) {
    if (diff_sec < 60) {
        snprintf(out, out_sz, is_pt ? "agora há pouco" : "just now");
    } else if (diff_sec < 3600) {
        int m = (int)(diff_sec / 60);
        snprintf(out, out_sz, is_pt ? "há %d min" : "%d min ago", m);
    } else if (diff_sec < 86400) {
        int h = (int)(diff_sec / 3600);
        int m = (int)((diff_sec % 3600) / 60);
        if (m > 0) snprintf(out, out_sz, is_pt ? "há %dh %dmin" : "%dh %dm ago", h, m);
        else snprintf(out, out_sz, is_pt ? "há %dh" : "%dh ago", h);
    } else {
        int d = (int)(diff_sec / 86400);
        snprintf(out, out_sz, is_pt ? "há %d dia(s)" : "%d day(s) ago", d);
    }
}

static int check_and_fire_alerts(void) {
    CalEvent *evs = calloc(MAX_EVENTS, sizeof(CalEvent));
    NotifiedEntry *notified = calloc(MAX_NOTIFIED, sizeof(NotifiedEntry));
    if (!evs || !notified) {
        free(evs);
        free(notified);
        return 0;
    }

    int n = load_events(evs, MAX_EVENTS);
    int notif_n = load_notified(notified, MAX_NOTIFIED);

    int64_t now = (int64_t)time(NULL);
    int is_pt = is_pt_br_locale();
    int fired = 0;
    bool dirty = false;

    for (int i = 0; i < n; i++) {
        const CalEvent *e = &evs[i];
        if (e->done || e->start_ts <= 0) continue;

        int remind = (e->remind_min >= 0 && e->remind_min <= 1440) ? e->remind_min : 0;
        int64_t alert_ts = e->start_ts - (int64_t)remind * 60L;
        if (now < alert_ts) continue;

        char nkey[192] = {0};
        snprintf(nkey, sizeof(nkey), "%.140s|%" PRId64, e->id, e->start_ts);
        if (is_notified(notified, notif_n, nkey)) continue;

        int64_t age = now - e->start_ts;
        if (age > MISSED_WINDOW_SEC) {
            mark_notified(notified, &notif_n, MAX_NOTIFIED, nkey, now);
            dirty = true;
            continue;
        }

        bool is_missed = (now > e->start_ts + 120L);
        char summary[256] = {0};
        char body[512] = {0};
        const char *app = is_pt ? "Agenda" : "Calendar";

        if (is_missed) {
            char ago[64] = {0};
            format_elapsed_ago(now - e->start_ts, is_pt, ago, sizeof(ago));
            snprintf(summary, sizeof(summary), "%s: %.150s",
                     is_pt ? "⚠ Tarefa atrasada" : "⚠ Missed event", e->title);
            snprintf(body, sizeof(body), "%s %s (%s)%s%.180s",
                     e->date, e->all_day ? (is_pt ? "Dia inteiro" : "All day") : e->start_time,
                     ago, e->desc[0] ? " — " : "", e->desc);
            send_notification(app, "critical", summary, body);
        } else {
            int mins_left = (int)((e->start_ts - now + 30L) / 60L);
            snprintf(summary, sizeof(summary), "󰸗 %.150s", e->title);
            if (mins_left > 0) {
                snprintf(body, sizeof(body), is_pt ? "Em %d min (%s)%s%.180s" : "In %d min (%s)%s%.180s",
                         mins_left, e->start_time, e->desc[0] ? " — " : "", e->desc);
            } else {
                snprintf(body, sizeof(body), "%s%s%.180s",
                         e->all_day ? (is_pt ? "Hoje (dia inteiro)" : "Today (all day)") : e->start_time,
                         e->desc[0] ? " — " : "", e->desc);
            }
            send_notification(app, "normal", summary, body);
        }

        mark_notified(notified, &notif_n, MAX_NOTIFIED, nkey, now);
        dirty = true;
        fired++;
    }

    if (dirty) {
        save_notified(notified, notif_n);
    }

    free(evs);
    free(notified);
    return fired;
}

/* -------------------------------------------------------------------------
 * Saída JSON para CalendarScreen.qml
 * ------------------------------------------------------------------------- */
static int cmp_events(const void *a, const void *b) {
    const CalEvent *ea = (const CalEvent *)a;
    const CalEvent *eb = (const CalEvent *)b;
    if (ea->start_ts < eb->start_ts) return -1;
    if (ea->start_ts > eb->start_ts) return 1;
    return strcmp(ea->title, eb->title);
}

static int cmd_status(const char *ym_arg) {
    int64_t now = (int64_t)time(NULL);
    time_t now_t = (time_t)now;
    struct tm lt;
    memset(&lt, 0, sizeof(lt));
    localtime_r(&now_t, &lt);

    int year = lt.tm_year + 1900;
    int month = lt.tm_mon + 1;
    if (ym_arg && ym_arg[0] != '\0') {
        int py = 0, pm = 0;
        if (sscanf(ym_arg, "%d-%d", &py, &pm) == 2 && py >= 1970 && py <= 2100 && pm >= 1 && pm <= 12) {
            year = py;
            month = pm;
        }
    }

    char today_str[16] = {0};
    snprintf(today_str, sizeof(today_str), "%04u-%02u-%02u",
             (unsigned)(lt.tm_year + 1900) % 10000U,
             (unsigned)(lt.tm_mon + 1) % 100U,
             (unsigned)lt.tm_mday % 100U);

    CalEvent *evs = calloc(MAX_EVENTS, sizeof(CalEvent));
    CalEvent *filtered = calloc(MAX_EVENTS, sizeof(CalEvent));
    if (!evs || !filtered) {
        free(evs);
        free(filtered);
        return 1;
    }

    int n = load_events(evs, MAX_EVENTS);
    char ym_prefix[16] = {0};
    snprintf(ym_prefix, sizeof(ym_prefix), "%04u-%02u-",
             (unsigned)year % 10000U, (unsigned)month % 100U);

    int fn = 0;
    int month_count = 0;
    int overdue_count = 0;
    for (int i = 0; i < n; i++) {
        bool in_month = (strncmp(evs[i].date, ym_prefix, 8) == 0);
        bool is_overdue = (!evs[i].done && evs[i].start_ts > 0 &&
                           now > evs[i].start_ts + 120L &&
                           (now - evs[i].start_ts) <= MISSED_WINDOW_SEC);
        if (in_month) month_count++;
        if (is_overdue) overdue_count++;
        if (in_month || is_overdue) {
            filtered[fn++] = evs[i];
        }
    }
    if (fn > 1) qsort(filtered, (size_t)fn, sizeof(CalEvent), cmp_events);

    printf("{\"year\":%d,\"month\":%d,\"today\":\"%s\",\"now\":%" PRId64 ",\"month_count\":%d,\"overdue_count\":%d,\"events\":[",
           year, month, today_str, now, month_count, overdue_count);

    for (int i = 0; i < fn; i++) {
        const CalEvent *e = &filtered[i];
        bool is_overdue = (!e->done && e->start_ts > 0 && now > e->start_ts + 120L);
        if (i > 0) putchar(',');
        putchar('{');
        fputs("\"id\":", stdout); json_write_escaped(stdout, e->id);
        fputs(",\"title\":", stdout); json_write_escaped(stdout, e->title);
        fputs(",\"desc\":", stdout); json_write_escaped(stdout, e->desc);
        fputs(",\"date\":", stdout); json_write_escaped(stdout, e->date);
        fputs(",\"start_time\":", stdout); json_write_escaped(stdout, e->start_time);
        fputs(",\"end_time\":", stdout); json_write_escaped(stdout, e->end_time);
        printf(",\"all_day\":%s", e->all_day ? "true" : "false");
        fputs(",\"color\":", stdout); json_write_escaped(stdout, e->color);
        printf(",\"remind_min\":%d,\"done\":%s,\"overdue\":%s,\"start_ts\":%" PRId64 "}",
               e->remind_min, e->done ? "true" : "false", is_overdue ? "true" : "false", e->start_ts);
    }
    fputs("]}\n", stdout);

    free(evs);
    free(filtered);
    return 0;
}

/* -------------------------------------------------------------------------
 * Comandos CRUD
 * ------------------------------------------------------------------------- */
static int cmd_add_or_update(bool is_update, int argc, char *argv[]) {
    int off = is_update ? 3 : 2;
    if (argc < off + 7) {
        fprintf(stderr, "Uso: qs-calendar %s %s<title> <YYYY-MM-DD> <HH:MM> <HH:MM> <all_day 0|1> <color> <remind_min> [desc]\n",
                is_update ? "update" : "add", is_update ? "<id> " : "");
        return 1;
    }

    const char *edit_id = is_update ? argv[2] : NULL;
    const char *title = argv[off];
    const char *date = argv[off + 1];
    const char *start_t = argv[off + 2];
    const char *end_t = argv[off + 3];
    int all_day = atoi(argv[off + 4]) ? 1 : 0;
    const char *color = argv[off + 5];
    int remind = atoi(argv[off + 6]);
    const char *desc = (argc > off + 7) ? argv[off + 7] : "";

    if (!title || title[0] == '\0') return 1;
    int64_t sts = make_local_timestamp(date, start_t, all_day);
    if (sts <= 0) return 1;
    int64_t ets = make_local_timestamp(date, end_t, all_day);
    if (ets < sts) ets = sts + 3600;
    if (remind < 0) remind = 0;
    if (remind > 1440) remind = 1440;

    CalEvent *evs = calloc(MAX_EVENTS, sizeof(CalEvent));
    if (!evs) return 1;
    int n = load_events(evs, MAX_EVENTS);

    int idx = -1;
    if (is_update) {
        for (int i = 0; i < n; i++) {
            if (strcmp(evs[i].id, edit_id) == 0) {
                idx = i;
                break;
            }
        }
        if (idx < 0) {
            free(evs);
            return 1;
        }
    } else {
        if (n >= MAX_EVENTS) {
            free(evs);
            return 1;
        }
        idx = n++;
        memset(&evs[idx], 0, sizeof(evs[idx]));
        int64_t now = (int64_t)time(NULL);
        snprintf(evs[idx].id, sizeof(evs[idx].id), "ev_%" PRId64 "_%d", now, (int)getpid() % 10000);
        evs[idx].created_at = now;
    }

    CalEvent *e = &evs[idx];
    copy_str(e->title, sizeof(e->title), title);
    copy_str(e->desc, sizeof(e->desc), desc);
    copy_str(e->date, sizeof(e->date), date);
    copy_str(e->start_time, sizeof(e->start_time), all_day ? "09:00" : start_t);
    copy_str(e->end_time, sizeof(e->end_time), all_day ? "10:00" : end_t);
    e->all_day = all_day;
    normalize_color(color, e->color, sizeof(e->color));
    e->remind_min = remind;
    e->start_ts = sts;
    e->end_ts = ets;

    save_events(evs, n);
    printf("{\"status\":\"ok\",\"id\":");
    json_write_escaped(stdout, e->id);
    printf("}\n");

    free(evs);
    check_and_fire_alerts();
    return 0;
}

static int cmd_delete(const char *id) {
    if (!id || id[0] == '\0') return 1;
    CalEvent *evs = calloc(MAX_EVENTS, sizeof(CalEvent));
    if (!evs) return 1;
    int n = load_events(evs, MAX_EVENTS);
    int out_n = 0;
    for (int i = 0; i < n; i++) {
        if (strcmp(evs[i].id, id) != 0) {
            evs[out_n++] = evs[i];
        }
    }
    save_events(evs, out_n);
    free(evs);
    printf("{\"status\":\"ok\"}\n");
    return 0;
}

static int cmd_toggle_done(const char *id) {
    if (!id || id[0] == '\0') return 1;
    CalEvent *evs = calloc(MAX_EVENTS, sizeof(CalEvent));
    if (!evs) return 1;
    int n = load_events(evs, MAX_EVENTS);
    int found_done = 0;
    for (int i = 0; i < n; i++) {
        if (strcmp(evs[i].id, id) == 0) {
            evs[i].done = evs[i].done ? 0 : 1;
            found_done = evs[i].done;
            break;
        }
    }
    save_events(evs, n);
    free(evs);
    printf("{\"status\":\"ok\",\"done\":%s}\n", found_done ? "true" : "false");
    return 0;
}

/* -------------------------------------------------------------------------
 * Daemon Autônomo Singleton
 * ------------------------------------------------------------------------- */
static volatile sig_atomic_t g_keep_running = 1;
static void handle_sig(int sig) {
    (void)sig;
    g_keep_running = 0;
}

static int run_daemon_loop(void) {
    ensure_cal_dir();
    char lock_path[PATH_MAX] = {0};
    cal_path("daemon.lock", lock_path, sizeof(lock_path));
    int fd = open(lock_path, O_CREAT | O_RDWR, 0644);
    if (fd < 0) return 1;
    if (flock(fd, LOCK_EX | LOCK_NB) != 0) {
        close(fd);
        return 0;
    }
    if (ftruncate(fd, 0) == 0) {
        char pid_buf[32] = {0};
        int n = snprintf(pid_buf, sizeof(pid_buf), "%d\n", (int)getpid());
        if (n > 0) {
            ssize_t w = write(fd, pid_buf, (size_t)n);
            (void)w;
        }
    }

    signal(SIGTERM, handle_sig);
    signal(SIGINT, handle_sig);
    signal(SIGCHLD, SIG_IGN);

    sleep(3);

    while (g_keep_running) {
        check_and_fire_alerts();
        for (int s = 0; s < DAEMON_POLL_SEC && g_keep_running; s++) {
            sleep(1);
        }
    }

    flock(fd, LOCK_UN);
    close(fd);
    return 0;
}

static int cmd_daemon_start(void) {
    pid_t pid = fork();
    if (pid < 0) return 1;
    if (pid > 0) return 0;

    setsid();
    int devnull = open("/dev/null", O_RDWR);
    if (devnull >= 0) {
        dup2(devnull, STDIN_FILENO);
        dup2(devnull, STDOUT_FILENO);
        dup2(devnull, STDERR_FILENO);
        close(devnull);
    }
    char *argv[] = { (char *)qs_tool_cpath("qs-calendar"), "daemon-loop", NULL };
    execv(argv[0], argv);
    _exit(127);
}

int main(int argc, char *argv[]) {
    if (argc < 2 || strcmp(argv[1], "status") == 0) {
        return cmd_status(argc >= 3 ? argv[2] : NULL);
    }
    if (strcmp(argv[1], "add") == 0) {
        return cmd_add_or_update(false, argc, argv);
    }
    if (strcmp(argv[1], "update") == 0) {
        return cmd_add_or_update(true, argc, argv);
    }
    if (strcmp(argv[1], "delete") == 0 && argc >= 3) {
        return cmd_delete(argv[2]);
    }
    if (strcmp(argv[1], "toggle-done") == 0 && argc >= 3) {
        return cmd_toggle_done(argv[2]);
    }
    if (strcmp(argv[1], "check-alerts") == 0) {
        int fired = check_and_fire_alerts();
        printf("{\"status\":\"ok\",\"fired\":%d}\n", fired);
        return 0;
    }
    if (strcmp(argv[1], "daemon") == 0) {
        return cmd_daemon_start();
    }
    if (strcmp(argv[1], "daemon-loop") == 0) {
        return run_daemon_loop();
    }

    fprintf(stderr, "Uso: qs-calendar [status [YYYY-MM]|add|update|delete|toggle-done|check-alerts|daemon]\n");
    return 1;
}
