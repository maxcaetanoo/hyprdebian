#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <strings.h>
#include <ctype.h>
#include <unistd.h>
#include <time.h>
#include <math.h>
#include <signal.h>
#include <fcntl.h>
#include <errno.h>
#include <termios.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <sys/file.h>
#include <sys/select.h>
#include "qs-paths.h"

#define DEFAULT_CACHE_DIR   (qs_cache_dir())
#define LOCALE_CACHE_PATH   (qs_cpath("locale"))
#define DND_CACHE_PATH      (qs_cpath("dnd"))
#define BELL_WAV_PATH       (qs_cpath("kitchen_bell.wav"))
#define FINISH_WAV_PATH     (qs_cpath("kitchen_finish.wav"))

static char g_cache_dir[640]          = {0};
static char g_timers_json_path[768]   = {0};
static char g_state_json_path[768]    = {0};
static char g_recovery_json_path[768] = {0};
static char g_state_lock_path[768]    = {0};
static char g_daemon_lock_path[768]   = {0};
static int  g_paths_initialized       = 0;

#define CACHE_DIR           (g_cache_dir)
#define TIMERS_JSON_PATH    (g_timers_json_path)
#define STATE_JSON_PATH     (g_state_json_path)
#define RECOVERY_JSON_PATH  (g_recovery_json_path)
#define STATE_LOCK_PATH     (g_state_lock_path)
#define DAEMON_LOCK_PATH    (g_daemon_lock_path)

#define MAX_SAVED_TIMERS  64
#define MAX_ALARMS        64
#define MAX_LAPS          32
#define MAX_ACTIVE_TIMERS 16

typedef struct {
    char id[64];
    char name[128];
    char type[16]; // "task" or "simple"
    int total_seconds;
    int alert_seconds;
    int pause_seconds;
    int alert_start;
} SavedTimer;

typedef struct {
    char id[64];
    char name[128];
    char time_str[16]; // "HH:MM"
    int enabled;
    char last_triggered_date[16]; // "YYYY-MM-DD"
    int ringing;
    long ring_start_epoch;
    long snooze_until_epoch;
} AlarmItem;

typedef struct {
    SavedTimer timers[MAX_SAVED_TIMERS];
    int timer_count;
    AlarmItem alarms[MAX_ALARMS];
    int alarm_count;
} TimersConfig;

typedef struct {
    char id[64];
    int active;
    int running;
    int paused;
    int completed;
    int recovered;
    char type[16];   // "task" or "simple"
    char name[128];
    char phase[16];  // "work", "pause", "completed", "idle"
    int total_seconds;
    int alert_interval_seconds;
    int pause_duration_seconds;
    int elapsed_seconds;
    int alerts_triggered;
    int alert_offset;
    int total_alerts;
    int current_alert_elapsed;
    int current_pause_elapsed;
    int total_pause_elapsed_seconds;
    int total_pause_planned_seconds;
    long start_epoch;
    long end_epoch;
} TimerInstance;

typedef struct {
    int active;
    int running;
    int paused;
    int completed;
    int recovered;
    char type[16];   // "task" or "simple"
    char name[128];
    char phase[16];  // "work", "pause", "completed", "idle"
    int total_seconds;
    int alert_interval_seconds;
    int pause_duration_seconds;
    int elapsed_seconds;
    int alerts_triggered;
    int alert_offset;
    int total_alerts;
    int current_alert_elapsed;
    int current_pause_elapsed;
    int total_pause_elapsed_seconds;
    int total_pause_planned_seconds;
    long start_epoch;
    long end_epoch;
    long last_tick_epoch;
    int daemon_pid;

    TimerInstance instances[MAX_ACTIVE_TIMERS];
    int instance_count;

    // Stopwatch (Cronômetro)
    int sw_running;
    int sw_elapsed_seconds;
    long sw_start_epoch;
    int sw_laps[MAX_LAPS];
    int sw_lap_count;
} TimerState;

static volatile sig_atomic_t g_keep_running = 1;
static volatile sig_atomic_t g_wake_up = 0;

static void handle_sigterm(int sig) {
    (void)sig;
    g_keep_running = 0;
}

static void handle_sigusr1(int sig) {
    (void)sig;
    g_wake_up = 1;
}

static void ensure_cache_dir(void) {
    if (!g_paths_initialized) {
        const char *def_dir = DEFAULT_CACHE_DIR;
        const char *env_dir = getenv("QS_TIMER_CACHE_DIR");
        if (env_dir && strncmp(env_dir, def_dir, strlen(def_dir)) == 0) {
            snprintf(g_cache_dir, sizeof(g_cache_dir), "%s", env_dir);
        } else {
            snprintf(g_cache_dir, sizeof(g_cache_dir), "%s", def_dir);
        }
        snprintf(g_timers_json_path, sizeof(g_timers_json_path), "%s/timers.json", g_cache_dir);
        snprintf(g_state_json_path, sizeof(g_state_json_path), "%s/timer_state.json", g_cache_dir);
        snprintf(g_recovery_json_path, sizeof(g_recovery_json_path), "%s/timer_recovery.json", g_cache_dir);
        snprintf(g_state_lock_path, sizeof(g_state_lock_path), "%s/timer_state.lock", g_cache_dir);
        snprintf(g_daemon_lock_path, sizeof(g_daemon_lock_path), "%s/timer_daemon.lock", g_cache_dir);
        g_paths_initialized = 1;
    }
    qs_ensure_cache_dir();
    mkdir(CACHE_DIR, 0755);
}

static int acquire_state_lock(void) {
    ensure_cache_dir();
    int fd = open(STATE_LOCK_PATH, O_CREAT | O_RDWR, 0644);
    if (fd < 0) return -1;
    if (flock(fd, LOCK_EX) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static void release_state_lock(int fd) {
    if (fd >= 0) {
        flock(fd, LOCK_UN);
        close(fd);
    }
}

static int is_pt_br(void) {
    FILE *f = fopen(LOCALE_CACHE_PATH, "r");
    if (!f) return 0; // default en-US per GEMINI.md
    char buf[32] = {0};
    if (fgets(buf, sizeof(buf), f)) {
        if (strstr(buf, "pt-BR") != NULL) {
            fclose(f);
            return 1;
        }
    }
    fclose(f);
    return 0;
}

static int is_dnd_active(void) {
    FILE *f = fopen(DND_CACHE_PATH, "r");
    if (!f) return 0;
    char buf[16] = {0};
    int dnd = 0;
    if (fgets(buf, sizeof(buf), f)) {
        if (buf[0] == '1') dnd = 1;
    }
    fclose(f);
    return dnd;
}

static void format_hms(int total_sec, char *out, size_t out_sz) {
    if (total_sec < 0) total_sec = 0;
    int h = total_sec / 3600;
    int m = (total_sec % 3600) / 60;
    int s = total_sec % 60;
    snprintf(out, out_sz, "%02d:%02d:%02d", h, m, s);
}

static void format_epoch_hms(long epoch, char *out, size_t out_sz) {
    if (epoch <= 0) {
        snprintf(out, out_sz, "--:--:--");
        return;
    }
    time_t t = (time_t)epoch;
    struct tm tm_info;
    localtime_r(&t, &tm_info);
    strftime(out, out_sz, "%H:%M:%S", &tm_info);
}

// Interpreta strings de tempo como "1h", "3m", "1m", "1h30m", "01:00:00", "03:00", "90s", "180"
static int parse_duration_seconds(const char *str) {
    if (!str || !*str) return 0;
    while (*str && isspace((unsigned char)*str)) str++;
    if (!*str) return 0;

    // Formato HH:MM:SS ou MM:SS
    if (strchr(str, ':') != NULL) {
        int a = 0, b = 0, c = 0;
        int n = sscanf(str, "%d:%d:%d", &a, &b, &c);
        if (n == 3) return a * 3600 + b * 60 + c;
        if (n == 2) return a * 60 + b;
        return 0;
    }

    // Formato com unidades (ex: 1h, 3m, 1m, 45s, 1h20m)
    int total = 0;
    int has_unit = 0;
    const char *p = str;
    while (*p) {
        while (*p && isspace((unsigned char)*p)) p++;
        if (!*p) break;
        if (!isdigit((unsigned char)*p)) {
            p++;
            continue;
        }
        long val = strtol(p, (char **)&p, 10);
        while (*p && isspace((unsigned char)*p)) p++;
        if (*p == 'h' || *p == 'H') {
            total += (int)(val * 3600);
            has_unit = 1;
            while (*p && isalpha((unsigned char)*p)) p++;
        } else if (*p == 'm' || *p == 'M') {
            total += (int)(val * 60);
            has_unit = 1;
            while (*p && isalpha((unsigned char)*p)) p++;
        } else if (*p == 's' || *p == 'S') {
            total += (int)val;
            has_unit = 1;
            while (*p && isalpha((unsigned char)*p)) p++;
        } else {
            total += (int)val;
        }
    }
    (void)has_unit;
    return total < 0 ? 0 : total;
}

static int parse_signed_delta_seconds(const char *str) {
    if (!str || !*str) return 0;
    while (*str && isspace((unsigned char)*str)) str++;
    int sign = 1;
    if (*str == '-') {
        sign = -1;
        str++;
    } else if (*str == '+') {
        str++;
    }
    return sign * parse_duration_seconds(str);
}

static void json_escape(const char *src, char *dst, size_t dst_sz) {
    if (!src || dst_sz == 0) {
        if (dst_sz > 0) dst[0] = '\0';
        return;
    }
    size_t j = 0;
    for (size_t i = 0; src[i] && j + 2 < dst_sz; i++) {
        unsigned char c = (unsigned char)src[i];
        if (c == '"' || c == '\\') {
            if (j + 3 >= dst_sz) break;
            dst[j++] = '\\';
            dst[j++] = (char)c;
        } else if (c >= 32) {
            dst[j++] = (char)c;
        }
    }
    dst[j] = '\0';
}

// ============================================================================
// Síntese Nativa de Áudio: Sino Metálico de Timer de Cozinha (WAV 44.1kHz 16-bit)
// ============================================================================
static void generate_bell_wav_file(const char *filepath, int num_strikes, double strike_spacing, double duration_sec) {
    struct stat st;
    if (stat(filepath, &st) == 0 && st.st_size > 1000) {
        return; // Já gerado em cache
    }

    int sample_rate = 44100;
    int total_samples = (int)(sample_rate * duration_sec);
    int data_bytes = total_samples * 2; // mono 16-bit
    int file_bytes = 36 + data_bytes;

    FILE *f = fopen(filepath, "wb");
    if (!f) return;

    // Cabeçalho RIFF WAV
    fwrite("RIFF", 1, 4, f);
    uint32_t u32 = (uint32_t)file_bytes; fwrite(&u32, 4, 1, f);
    fwrite("WAVEfmt ", 1, 8, f);
    u32 = 16; fwrite(&u32, 4, 1, f); // Subchunk1Size
    uint16_t u16 = 1; fwrite(&u16, 2, 1, f); // AudioFormat = PCM
    u16 = 1; fwrite(&u16, 2, 1, f); // NumChannels = 1
    u32 = (uint32_t)sample_rate; fwrite(&u32, 4, 1, f);
    u32 = (uint32_t)(sample_rate * 2); fwrite(&u32, 4, 1, f); // ByteRate
    u16 = 2; fwrite(&u16, 2, 1, f); // BlockAlign
    u16 = 16; fwrite(&u16, 2, 1, f); // BitsPerSample
    fwrite("data", 1, 4, f);
    u32 = (uint32_t)data_bytes; fwrite(&u32, 4, 1, f);

    // Harmônicos metálicos inarmônicos típicos de um sino de timer de cozinha (C7 / D7)
    const double base_freq = 2217.46; // C#7 / sino metálico claro
    for (int i = 0; i < total_samples; i++) {
        double t = (double)i / (double)sample_rate;
        double sample = 0.0;

        for (int k = 0; k < num_strikes; k++) {
            double tk = t - (k * strike_spacing);
            if (tk < 0.0) continue;

            // Envelope de ataque percussivo rápido (martelo batendo na cúpula do sino)
            double attack = (tk < 0.004) ? (tk / 0.004) : 1.0;

            // Parciais de sino metálico com decaimentos exponenciais distintos
            double p1 = 0.48 * exp(-tk * 3.8)  * sin(2.0 * M_PI * (base_freq * 1.000) * tk);
            double p2 = 0.26 * exp(-tk * 6.2)  * sin(2.0 * M_PI * (base_freq * 1.506) * tk);
            double p3 = 0.16 * exp(-tk * 10.5) * sin(2.0 * M_PI * (base_freq * 2.000) * tk);
            double p4 = 0.08 * exp(-tk * 18.0) * sin(2.0 * M_PI * (base_freq * 2.563) * tk);
            double clapper = 0.12 * exp(-tk * 65.0) * sin(2.0 * M_PI * 5400.0 * tk);

            sample += attack * (p1 + p2 + p3 + p4 + clapper);
        }

        if (sample > 0.95) sample = 0.95;
        if (sample < -0.95) sample = -0.95;
        int16_t pcm = (int16_t)(sample * 32767.0);
        fwrite(&pcm, sizeof(int16_t), 1, f);
    }

    fclose(f);
}

static void ensure_bell_sounds(void) {
    ensure_cache_dir();
    // Alerta de intervalo: Duplo toque de sino ("Ding-Ding!")
    generate_bell_wav_file(BELL_WAV_PATH, 2, 0.24, 1.15);
    // Finalização do timer / Alarme: Toque triplo seguido de sino longo ("Ding-Ding-Ding-Diiiing!")
    generate_bell_wav_file(FINISH_WAV_PATH, 4, 0.18, 1.65);
}

static void play_sound_async(const char *wav_path) {
    ensure_bell_sounds();
    if (is_dnd_active()) return;

    char cmd[512];
    snprintf(cmd, sizeof(cmd), "pw-play \"%s\" >/dev/null 2>&1 &", wav_path);
    int r = system(cmd);
    (void)r;
}

static void stop_alarm_sound_async(void) {
    int r = system("pkill -f \"pw-play.*kitchen_finish.wav\" >/dev/null 2>&1 &");
    (void)r;
}

// ============================================================================
// Envio de Notificação com Retornos Completos (Requisito 7)
// ============================================================================
static void send_instance_notification(const TimerInstance *inst, int is_final, int is_pause_end) {
    ensure_bell_sounds();
    int pt = is_pt_br();

    char elapsed_str[32], total_str[32], pause_el_str[32], pause_tot_str[32];
    char start_str[32], end_str[32], pause_cur_str[32];
    format_hms(inst->elapsed_seconds, elapsed_str, sizeof(elapsed_str));
    format_hms(inst->total_seconds, total_str, sizeof(total_str));
    format_hms(inst->total_pause_elapsed_seconds, pause_el_str, sizeof(pause_el_str));
    format_hms(inst->total_pause_planned_seconds, pause_tot_str, sizeof(pause_tot_str));
    format_hms(inst->pause_duration_seconds, pause_cur_str, sizeof(pause_cur_str));
    format_epoch_hms(inst->start_epoch, start_str, sizeof(start_str));
    format_epoch_hms(inst->end_epoch, end_str, sizeof(end_str));

    int is_simple = (strcmp(inst->type, "simple") == 0);
    const char *timer_title_name = (inst->name[0] != '\0')
        ? inst->name
        : (is_simple
            ? (pt ? "Timer Simples" : "Simple Timer")
            : (pt ? "Timer de Tarefas" : "Task Timer"));

    char summary[256];
    char body[512];

    if (is_final && is_simple) {
        snprintf(summary, sizeof(summary), "🔔 %.240s", timer_title_name);
        if (pt) {
            snprintf(body, sizeof(body),
                "Início: %s  |  Término: %s",
                start_str, end_str);
        } else {
            snprintf(body, sizeof(body),
                "Start: %s  |  End: %s",
                start_str, end_str);
        }
    } else if (is_final) {
        if (pt) {
            snprintf(summary, sizeof(summary), "🔔 %s — Concluído!", timer_title_name);
            if (inst->total_pause_planned_seconds > 0) {
                snprintf(body, sizeof(body),
                    "Tempo decorrido: %s / %s\n"
                    "Alertas: %d / %d | Pausas: %s / %s\n"
                    "Início: %s | Término: %s",
                    elapsed_str, total_str,
                    inst->alerts_triggered, inst->total_alerts, pause_el_str, pause_tot_str,
                    start_str, end_str);
            } else {
                snprintf(body, sizeof(body),
                    "Tempo decorrido: %s / %s\n"
                    "Quantidade de alertas: %d / %d\n"
                    "Início: %s | Término: %s",
                    elapsed_str, total_str,
                    inst->alerts_triggered, inst->total_alerts,
                    start_str, end_str);
            }
        } else {
            snprintf(summary, sizeof(summary), "🔔 %s — Completed!", timer_title_name);
            if (inst->total_pause_planned_seconds > 0) {
                snprintf(body, sizeof(body),
                    "Elapsed: %s / %s\n"
                    "Alerts: %d / %d | Pauses: %s / %s\n"
                    "Start: %s | End: %s",
                    elapsed_str, total_str,
                    inst->alerts_triggered, inst->total_alerts, pause_el_str, pause_tot_str,
                    start_str, end_str);
            } else {
                snprintf(body, sizeof(body),
                    "Elapsed: %s / %s\n"
                    "Alerts: %d / %d\n"
                    "Start: %s | End: %s",
                    elapsed_str, total_str,
                    inst->alerts_triggered, inst->total_alerts,
                    start_str, end_str);
            }
        }
    } else if (is_pause_end) {
        if (pt) {
            snprintf(summary, sizeof(summary), "▶ %s — Fim da Pausa", timer_title_name);
            snprintf(body, sizeof(body),
                "Retomando contagem! Decorrido: %s / %s\n"
                "Alertas: %d / %d | Pausas: %s / %s\n"
                "Início: %s | Término: %s",
                elapsed_str, total_str,
                inst->alerts_triggered, inst->total_alerts, pause_el_str, pause_tot_str,
                start_str, end_str);
        } else {
            snprintf(summary, sizeof(summary), "▶ %s — Break Finished", timer_title_name);
            snprintf(body, sizeof(body),
                "Resuming task! Elapsed: %s / %s\n"
                "Alerts: %d / %d | Pauses: %s / %s\n"
                "Start: %s | End: %s",
                elapsed_str, total_str,
                inst->alerts_triggered, inst->total_alerts, pause_el_str, pause_tot_str,
                start_str, end_str);
        }
    } else {
        // Alerta de intervalo dentro do tempo total
        if (pt) {
            snprintf(summary, sizeof(summary), "🔔 %s — Alerta %d/%d",
                timer_title_name, inst->alerts_triggered, inst->total_alerts);
            if (inst->pause_duration_seconds > 0) {
                snprintf(body, sizeof(body),
                    "Tempo decorrido: %s / %s\n"
                    "Alertas: %d / %d | Pausa: +%s (Total: %s)\n"
                    "Início: %s | Término: %s",
                    elapsed_str, total_str,
                    inst->alerts_triggered, inst->total_alerts, pause_cur_str, pause_tot_str,
                    start_str, end_str);
            } else {
                snprintf(body, sizeof(body),
                    "Tempo decorrido: %s / %s\n"
                    "Quantidade de alertas: %d / %d\n"
                    "Início: %s | Término: %s",
                    elapsed_str, total_str,
                    inst->alerts_triggered, inst->total_alerts,
                    start_str, end_str);
            }
        } else {
            snprintf(summary, sizeof(summary), "🔔 %s — Alert %d/%d",
                timer_title_name, inst->alerts_triggered, inst->total_alerts);
            if (inst->pause_duration_seconds > 0) {
                snprintf(body, sizeof(body),
                    "Elapsed: %s / %s\n"
                    "Alerts: %d / %d | Break: +%s (Total: %s)\n"
                    "Start: %s | End: %s",
                    elapsed_str, total_str,
                    inst->alerts_triggered, inst->total_alerts, pause_cur_str, pause_tot_str,
                    start_str, end_str);
            } else {
                snprintf(body, sizeof(body),
                    "Elapsed: %s / %s\n"
                    "Alerts: %d / %d\n"
                    "Start: %s | End: %s",
                    elapsed_str, total_str,
                    inst->alerts_triggered, inst->total_alerts,
                    start_str, end_str);
            }
        }
    }

    const char *sound_file = is_final ? FINISH_WAV_PATH : BELL_WAV_PATH;

    // Toca o som metálico de sino / timer de cozinha diretamente via PipeWire
    play_sound_async(sound_file);

    // Dispara notificação no Quickshell (suprimindo som duplicado pois já tocamos o kitchen_bell.wav)
    char esc_sum[512], esc_body[1024], esc_id[128], esc_name[256];
    json_escape(summary, esc_sum, sizeof(esc_sum));
    json_escape(inst->id, esc_id, sizeof(esc_id));
    json_escape(timer_title_name, esc_name, sizeof(esc_name));
    // Para shell command, escapar aspas duplas mantendo quebras de linha reais
    size_t bi = 0;
    for (size_t i = 0; body[i] && bi + 3 < sizeof(esc_body); i++) {
        if (body[i] == '"' || body[i] == '\\' || body[i] == '$' || body[i] == '`') {
            esc_body[bi++] = '\\';
        }
        esc_body[bi++] = body[i];
    }
    esc_body[bi] = '\0';

    char extra_hints[640] = {0};
    const char *sync_key = (esc_id[0] != '\0') ? esc_id : esc_name;
    if (is_final) {
        if (esc_id[0] != '\0') {
            snprintf(extra_hints, sizeof(extra_hints),
                     "-t 0 -h string:timer-final:true -h string:timer-id:\"%s\" -h string:timer-name:\"%s\" -h string:x-canonical-private-synchronous:\"timer_%s\"",
                     esc_id, esc_name, sync_key);
        } else {
            snprintf(extra_hints, sizeof(extra_hints),
                     "-t 0 -h string:timer-final:true -h string:timer-name:\"%s\" -h string:x-canonical-private-synchronous:\"timer_%s\"",
                     esc_name, sync_key);
        }
    } else if (esc_id[0] != '\0') {
        snprintf(extra_hints, sizeof(extra_hints),
                 "-h string:timer-id:\"%s\" -h string:timer-name:\"%s\" -h string:x-canonical-private-synchronous:\"timer_%s\"",
                 esc_id, esc_name, sync_key);
    } else {
        snprintf(extra_hints, sizeof(extra_hints),
                 "-h string:timer-name:\"%s\" -h string:x-canonical-private-synchronous:\"timer_%s\"",
                 esc_name, sync_key);
    }

    char cmd[2200];
    const char *app_name = (strcmp(inst->type, "simple") == 0)
        ? (pt ? "Timer Simples" : "Simple Timer")
        : (pt ? "Timer de Tarefas" : "Task Timer");
    snprintf(cmd, sizeof(cmd),
        "notify-send -a \"%s\" -u %s %s -h boolean:suppress-sound:true -h string:sound-file:\"%s\" \"%s\" \"%s\" >/dev/null 2>&1 &",
        app_name,
        is_final ? "critical" : "normal",
        extra_hints,
        sound_file,
        esc_sum,
        esc_body);
    int r = system(cmd);
    (void)r;
}

static void send_timer_notification(const TimerState *st, int is_final, int is_pause_end) {
    TimerInstance tmp;
    memset(&tmp, 0, sizeof(tmp));
    snprintf(tmp.id, sizeof(tmp.id), "%s", (st->instance_count > 0 && st->instances[0].id[0]) ? st->instances[0].id : "inst_0");
    tmp.active = st->active;
    tmp.running = st->running;
    tmp.paused = st->paused;
    tmp.completed = st->completed;
    tmp.recovered = st->recovered;
    snprintf(tmp.type, sizeof(tmp.type), "%s", st->type);
    snprintf(tmp.name, sizeof(tmp.name), "%s", st->name);
    snprintf(tmp.phase, sizeof(tmp.phase), "%s", st->phase);
    tmp.total_seconds = st->total_seconds;
    tmp.alert_interval_seconds = st->alert_interval_seconds;
    tmp.pause_duration_seconds = st->pause_duration_seconds;
    tmp.elapsed_seconds = st->elapsed_seconds;
    tmp.alerts_triggered = st->alerts_triggered;
    tmp.total_alerts = st->total_alerts;
    tmp.current_alert_elapsed = st->current_alert_elapsed;
    tmp.current_pause_elapsed = st->current_pause_elapsed;
    tmp.total_pause_elapsed_seconds = st->total_pause_elapsed_seconds;
    tmp.total_pause_planned_seconds = st->total_pause_planned_seconds;
    tmp.start_epoch = st->start_epoch;
    tmp.end_epoch = st->end_epoch;
    send_instance_notification(&tmp, is_final, is_pause_end);
}

static void send_alarm_notification(const AlarmItem *al) {
    ensure_bell_sounds();
    int pt = is_pt_br();
    play_sound_async(FINISH_WAV_PATH);

    char summary[256], body[256];
    const char *label = (al->name[0] != '\0') ? al->name : (pt ? "Alarme" : "Alarm");
    if (pt) {
        snprintf(summary, sizeof(summary), "⏰ %s — %s", label, al->time_str);
        snprintf(body, sizeof(body), "Horário programado atingido (%s)!", al->time_str);
    } else {
        snprintf(summary, sizeof(summary), "⏰ %s — %s", label, al->time_str);
        snprintf(body, sizeof(body), "Scheduled alarm time reached (%s)!", al->time_str);
    }

    char esc_sum[512], esc_body[512], esc_id[128], esc_label[256];
    json_escape(summary, esc_sum, sizeof(esc_sum));
    json_escape(body, esc_body, sizeof(esc_body));
    json_escape(al->id[0] ? al->id : al->time_str, esc_id, sizeof(esc_id));
    json_escape(label, esc_label, sizeof(esc_label));

    char cmd[2048];
    snprintf(cmd, sizeof(cmd),
        "notify-send -a \"%s\" -u critical -t 0 "
        "-h boolean:suppress-sound:true "
        "-h string:sound-file:\"%s\" "
        "-h string:alarm-final:true "
        "-h string:alarm-id:\"%s\" "
        "-h string:timer-id:\"alarm_%s\" "
        "-h string:timer-name:\"%s\" "
        "-h string:x-canonical-private-synchronous:\"alarm_%s\" "
        "\"%s\" \"%s\" >/dev/null 2>&1 &",
        pt ? "Alarme" : "Alarm",
        FINISH_WAV_PATH,
        esc_id,
        esc_id,
        esc_label,
        esc_id,
        esc_sum,
        esc_body);
    int r = system(cmd);
    (void)r;
}

static void send_recovery_notification(const TimerState *st) {
    int pt = is_pt_br();
    char elapsed_str[32], total_str[32], end_str[32];
    format_hms(st->elapsed_seconds, elapsed_str, sizeof(elapsed_str));
    format_hms(st->total_seconds, total_str, sizeof(total_str));
    format_epoch_hms(st->end_epoch, end_str, sizeof(end_str));

    const char *name = (st->name[0] != '\0') ? st->name : (pt ? "Timer de Tarefas" : "Task Timer");
    char summary[256], body[512];
    if (pt) {
        snprintf(summary, sizeof(summary), "🔄 %s — Recuperado", name);
        snprintf(body, sizeof(body),
            "Retomado de onde parou: %s / %s (Alertas: %d/%d | Novo término: %s)",
            elapsed_str, total_str, st->alerts_triggered, st->total_alerts, end_str);
    } else {
        snprintf(summary, sizeof(summary), "🔄 %s — Recovered", name);
        snprintf(body, sizeof(body),
            "Resumed from where it stopped: %s / %s (Alerts: %d/%d | New end: %s)",
            elapsed_str, total_str, st->alerts_triggered, st->total_alerts, end_str);
    }

    char esc_sum[512], esc_body[512];
    json_escape(summary, esc_sum, sizeof(esc_sum));
    json_escape(body, esc_body, sizeof(esc_body));

    char cmd[1536];
    snprintf(cmd, sizeof(cmd),
        "notify-send -a \"%s\" -u normal \"%s\" \"%s\" >/dev/null 2>&1 &",
        pt ? "Timer de Tarefas" : "Task Timer",
        esc_sum,
        esc_body);
    int r = system(cmd);
    (void)r;
}

// ============================================================================
// Parser JSON Leve para timers.json e timer_state.json
// ============================================================================
static char *read_entire_file(const char *path) {
    FILE *f = fopen(path, "r");
    if (!f) return NULL;
    if (fseek(f, 0, SEEK_END) != 0) {
        fclose(f);
        return NULL;
    }
    long sz = ftell(f);
    if (sz <= 0 || sz > 1024 * 1024) {
        fclose(f);
        return NULL;
    }
    rewind(f);
    char *buf = calloc((size_t)sz + 1, 1);
    if (!buf) {
        fclose(f);
        return NULL;
    }
    size_t n = fread(buf, 1, (size_t)sz, f);
    buf[n] = '\0';
    fclose(f);
    return buf;
}

static int json_get_string(const char *obj, const char *obj_end, const char *key, char *out, size_t out_sz) {
    if (out_sz > 0) out[0] = '\0';
    char pat[128];
    snprintf(pat, sizeof(pat), "\"%s\"", key);
    const char *p = obj;
    while (p && p < obj_end) {
        const char *found = strstr(p, pat);
        if (!found || found >= obj_end) return 0;
        const char *colon = found + strlen(pat);
        while (colon < obj_end && isspace((unsigned char)*colon)) colon++;
        if (colon < obj_end && *colon == ':') {
            colon++;
            while (colon < obj_end && isspace((unsigned char)*colon)) colon++;
            if (colon < obj_end && *colon == '"') {
                colon++;
                size_t i = 0;
                while (colon < obj_end && *colon && *colon != '"' && i + 1 < out_sz) {
                    if (*colon == '\\' && colon + 1 < obj_end) colon++;
                    out[i++] = *colon++;
                }
                out[i] = '\0';
                return 1;
            }
        }
        p = found + strlen(pat);
    }
    return 0;
}

static long json_get_long(const char *obj, const char *obj_end, const char *key, long def_val) {
    char pat[128];
    snprintf(pat, sizeof(pat), "\"%s\"", key);
    const char *p = obj;
    while (p && p < obj_end) {
        const char *found = strstr(p, pat);
        if (!found || found >= obj_end) return def_val;
        const char *colon = found + strlen(pat);
        while (colon < obj_end && isspace((unsigned char)*colon)) colon++;
        if (colon < obj_end && *colon == ':') {
            colon++;
            while (colon < obj_end && isspace((unsigned char)*colon)) colon++;
            if (colon < obj_end) {
                if (strncmp(colon, "true", 4) == 0) return 1;
                if (strncmp(colon, "false", 5) == 0) return 0;
                if (isdigit((unsigned char)*colon) || *colon == '-') {
                    return strtol(colon, NULL, 10);
                }
            }
        }
        p = found + strlen(pat);
    }
    return def_val;
}

// ============================================================================
// Persistência de timers.json (Timers Salvos e Alarmes - Requisito 4)
// ============================================================================
static void save_timers_config(const TimersConfig *cfg) {
    ensure_cache_dir();
    char tmp_path[800];
    snprintf(tmp_path, sizeof(tmp_path), "%s.tmp", TIMERS_JSON_PATH);
    FILE *f = fopen(tmp_path, "w");
    if (!f) return;

    fprintf(f, "{\n  \"timers\": [\n");
    for (int i = 0; i < cfg->timer_count; i++) {
        const SavedTimer *t = &cfg->timers[i];
        char esc_id[128], esc_name[256], esc_type[32];
        char tot_hms[32], al_hms[32], pa_hms[32];
        json_escape(t->id, esc_id, sizeof(esc_id));
        json_escape(t->name, esc_name, sizeof(esc_name));
        json_escape(t->type[0] ? t->type : "task", esc_type, sizeof(esc_type));
        format_hms(t->total_seconds, tot_hms, sizeof(tot_hms));
        format_hms(t->alert_seconds, al_hms, sizeof(al_hms));
        format_hms(t->pause_seconds, pa_hms, sizeof(pa_hms));

        fprintf(f,
            "    {\n"
            "      \"id\": \"%s\",\n"
            "      \"name\": \"%s\",\n"
            "      \"type\": \"%s\",\n"
            "      \"total_seconds\": %d,\n"
            "      \"alert_seconds\": %d,\n"
            "      \"pause_seconds\": %d,\n"
            "      \"alert_start\": %d,\n"
            "      \"total\": \"%s\",\n"
            "      \"alert\": \"%s\",\n"
            "      \"pause\": \"%s\"\n"
            "    }%s\n",
            esc_id, esc_name, esc_type,
            t->total_seconds, t->alert_seconds, t->pause_seconds, t->alert_start,
            tot_hms, al_hms, pa_hms,
            (i + 1 < cfg->timer_count) ? "," : "");
    }
    fprintf(f, "  ],\n  \"alarms\": [\n");
    for (int i = 0; i < cfg->alarm_count; i++) {
        const AlarmItem *a = &cfg->alarms[i];
        char esc_id[128], esc_name[256], esc_time[32], esc_date[32];
        json_escape(a->id, esc_id, sizeof(esc_id));
        json_escape(a->name, esc_name, sizeof(esc_name));
        json_escape(a->time_str, esc_time, sizeof(esc_time));
        json_escape(a->last_triggered_date, esc_date, sizeof(esc_date));
        fprintf(f,
            "    {\n"
            "      \"id\": \"%s\",\n"
            "      \"name\": \"%s\",\n"
            "      \"time\": \"%s\",\n"
            "      \"enabled\": %d,\n"
            "      \"last_triggered_date\": \"%s\",\n"
            "      \"ringing\": %d,\n"
            "      \"ring_start_epoch\": %ld,\n"
            "      \"snooze_until_epoch\": %ld\n"
            "    }%s\n",
            esc_id, esc_name, esc_time, a->enabled ? 1 : 0, esc_date,
            a->ringing ? 1 : 0, a->ring_start_epoch, a->snooze_until_epoch,
            (i + 1 < cfg->alarm_count) ? "," : "");
    }
    fprintf(f, "  ]\n}\n");
    fflush(f);
    fsync(fileno(f));
    fclose(f);
    rename(tmp_path, TIMERS_JSON_PATH);
}

static void init_default_timers_config(TimersConfig *cfg) {
    memset(cfg, 0, sizeof(*cfg));

    // Predefinição 1: O exemplo exato pedido pelo usuário (1h total, 3m alerta, 1m pausa -> 20m extras)
    snprintf(cfg->timers[0].id, sizeof(cfg->timers[0].id), "preset_1h_3m_1m");
    snprintf(cfg->timers[0].name, sizeof(cfg->timers[0].name), "Tarefa 1h (Alerta 3m + Pausa 1m)");
    snprintf(cfg->timers[0].type, sizeof(cfg->timers[0].type), "task");
    cfg->timers[0].total_seconds = 3600;
    cfg->timers[0].alert_seconds = 180;
    cfg->timers[0].pause_seconds = 60;

    // Predefinição 2: 1h com alertas a cada 3m sem pausa
    snprintf(cfg->timers[1].id, sizeof(cfg->timers[1].id), "preset_1h_3m");
    snprintf(cfg->timers[1].name, sizeof(cfg->timers[1].name), "Foco 1h (Alerta 3m)");
    snprintf(cfg->timers[1].type, sizeof(cfg->timers[1].type), "task");
    cfg->timers[1].total_seconds = 3600;
    cfg->timers[1].alert_seconds = 180;
    cfg->timers[1].pause_seconds = 0;

    // Predefinição 3: Pomodoro / Sprint 30m (Alerta 10m + Pausa 2m)
    snprintf(cfg->timers[2].id, sizeof(cfg->timers[2].id), "preset_30m_10m_2m");
    snprintf(cfg->timers[2].name, sizeof(cfg->timers[2].name), "Sprint 30m (Alerta 10m + Pausa 2m)");
    snprintf(cfg->timers[2].type, sizeof(cfg->timers[2].type), "task");
    cfg->timers[2].total_seconds = 1800;
    cfg->timers[2].alert_seconds = 600;
    cfg->timers[2].pause_seconds = 120;

    // Predefinição 4: Timer Simples 10m
    snprintf(cfg->timers[3].id, sizeof(cfg->timers[3].id), "preset_simple_10m");
    snprintf(cfg->timers[3].name, sizeof(cfg->timers[3].name), "Timer Simples 10m");
    snprintf(cfg->timers[3].type, sizeof(cfg->timers[3].type), "simple");
    cfg->timers[3].total_seconds = 600;
    cfg->timers[3].alert_seconds = 0;
    cfg->timers[3].pause_seconds = 0;

    cfg->timer_count = 4;
    cfg->alarm_count = 0;
}

static void load_timers_config(TimersConfig *cfg) {
    memset(cfg, 0, sizeof(*cfg));
    char *content = read_entire_file(TIMERS_JSON_PATH);
    if (!content) {
        init_default_timers_config(cfg);
        save_timers_config(cfg);
        return;
    }

    const char *end = content + strlen(content);
    const char *timers_sec = strstr(content, "\"timers\"");
    const char *alarms_sec = strstr(content, "\"alarms\"");

    if (timers_sec) {
        const char *sec_end = alarms_sec ? alarms_sec : end;
        const char *p = strchr(timers_sec, '[');
        while (p && p < sec_end && cfg->timer_count < MAX_SAVED_TIMERS) {
            const char *obj_start = strchr(p, '{');
            if (!obj_start || obj_start >= sec_end) break;
            const char *obj_end = strchr(obj_start, '}');
            if (!obj_end || obj_end > sec_end) break;

            SavedTimer *t = &cfg->timers[cfg->timer_count];
            json_get_string(obj_start, obj_end, "id", t->id, sizeof(t->id));
            json_get_string(obj_start, obj_end, "name", t->name, sizeof(t->name));
            if (t->name[0] == '\0') {
                json_get_string(obj_start, obj_end, "nome", t->name, sizeof(t->name));
            }
            json_get_string(obj_start, obj_end, "type", t->type, sizeof(t->type));

            t->total_seconds = (int)json_get_long(obj_start, obj_end, "total_seconds", -1);
            if (t->total_seconds < 0) {
                char tmp[64];
                if (json_get_string(obj_start, obj_end, "total", tmp, sizeof(tmp)) ||
                    json_get_string(obj_start, obj_end, "tempo_total", tmp, sizeof(tmp))) {
                    t->total_seconds = parse_duration_seconds(tmp);
                } else {
                    t->total_seconds = 0;
                }
            }

            t->alert_seconds = (int)json_get_long(obj_start, obj_end, "alert_seconds", -1);
            if (t->alert_seconds < 0) {
                char tmp[64];
                if (json_get_string(obj_start, obj_end, "alert", tmp, sizeof(tmp)) ||
                    json_get_string(obj_start, obj_end, "alerta", tmp, sizeof(tmp))) {
                    t->alert_seconds = parse_duration_seconds(tmp);
                } else {
                    t->alert_seconds = 0;
                }
            }

            t->pause_seconds = (int)json_get_long(obj_start, obj_end, "pause_seconds", -1);
            if (t->pause_seconds < 0) {
                char tmp[64];
                if (json_get_string(obj_start, obj_end, "pause", tmp, sizeof(tmp)) ||
                    json_get_string(obj_start, obj_end, "pausa", tmp, sizeof(tmp))) {
                    t->pause_seconds = parse_duration_seconds(tmp);
                } else {
                    t->pause_seconds = 0;
                }
            }
            long raw_alert_start = json_get_long(obj_start, obj_end, "alert_start", 0);
            if (raw_alert_start < 0) raw_alert_start = 0;
            if (raw_alert_start > 1000000) raw_alert_start = 1000000;
            t->alert_start = (int)raw_alert_start;

            if (t->type[0] == '\0') {
                snprintf(t->type, sizeof(t->type), (t->alert_seconds > 0) ? "task" : "simple");
            }
            if (t->id[0] == '\0') {
                snprintf(t->id, sizeof(t->id), "timer_%d", cfg->timer_count + 1);
            }
            if (t->total_seconds > 0) {
                cfg->timer_count++;
            }
            p = obj_end + 1;
        }
    }

    if (alarms_sec) {
        const char *p = strchr(alarms_sec, '[');
        while (p && p < end && cfg->alarm_count < MAX_ALARMS) {
            const char *obj_start = strchr(p, '{');
            if (!obj_start || obj_start >= end) break;
            const char *obj_end = strchr(obj_start, '}');
            if (!obj_end || obj_end > end) break;

            AlarmItem *a = &cfg->alarms[cfg->alarm_count];
            json_get_string(obj_start, obj_end, "id", a->id, sizeof(a->id));
            json_get_string(obj_start, obj_end, "name", a->name, sizeof(a->name));
            json_get_string(obj_start, obj_end, "time", a->time_str, sizeof(a->time_str));
            a->enabled = (int)json_get_long(obj_start, obj_end, "enabled", 1);
            json_get_string(obj_start, obj_end, "last_triggered_date", a->last_triggered_date, sizeof(a->last_triggered_date));
            a->ringing = (int)json_get_long(obj_start, obj_end, "ringing", 0);
            a->ring_start_epoch = json_get_long(obj_start, obj_end, "ring_start_epoch", 0);
            a->snooze_until_epoch = json_get_long(obj_start, obj_end, "snooze_until_epoch", 0);
            if (a->id[0] == '\0') {
                snprintf(a->id, sizeof(a->id), "alarm_%d", cfg->alarm_count + 1);
            }
            if (a->time_str[0] != '\0') {
                cfg->alarm_count++;
            }
            p = obj_end + 1;
        }
    }

    free(content);
}

// ============================================================================
// Persistência de timer_state.json e timer_recovery.json (Requisito 5 + Multi-Timer)
// ============================================================================
static void recompute_instance_end_epoch(TimerInstance *inst, long now_epoch) {
    if (!inst->active || inst->completed) return;
    int rem_work = inst->total_seconds - inst->elapsed_seconds;
    if (rem_work < 0) rem_work = 0;
    int rem_pause = inst->total_pause_planned_seconds - inst->total_pause_elapsed_seconds;
    if (rem_pause < 0) rem_pause = 0;
    inst->end_epoch = now_epoch + rem_work + rem_pause;
}

static void compute_instance_totals(TimerInstance *inst) {
    if (inst->alert_interval_seconds > 0 && inst->alert_interval_seconds <= inst->total_seconds) {
        int intervals = inst->total_seconds / inst->alert_interval_seconds;
        int rem = inst->total_seconds % inst->alert_interval_seconds;
        inst->total_alerts = inst->alert_offset + intervals + (rem > 0 ? 1 : 0);
        inst->total_pause_planned_seconds = intervals * inst->pause_duration_seconds;
    } else {
        inst->total_alerts = inst->alert_offset + 1;
        inst->total_pause_planned_seconds = 0;
    }
    if (inst->total_alerts < inst->alerts_triggered) {
        inst->total_alerts = inst->alerts_triggered;
    }
    if (inst->total_alerts < 1) {
        inst->total_alerts = 1;
    }
}

static void sync_primary_from_instances(TimerState *st) {
    if (st->instance_count > 0) {
        int idx = 0;
        for (int i = 0; i < st->instance_count; i++) {
            if (st->instances[i].active && !st->instances[i].completed) {
                idx = i;
                break;
            }
        }
        const TimerInstance *p = &st->instances[idx];
        st->active = p->active;
        st->running = p->running;
        st->paused = p->paused;
        st->completed = p->completed;
        st->recovered = p->recovered;
        snprintf(st->type, sizeof(st->type), "%s", p->type[0] ? p->type : "task");
        snprintf(st->name, sizeof(st->name), "%s", p->name);
        snprintf(st->phase, sizeof(st->phase), "%s", p->phase[0] ? p->phase : "work");
        st->total_seconds = p->total_seconds;
        st->alert_interval_seconds = p->alert_interval_seconds;
        st->pause_duration_seconds = p->pause_duration_seconds;
        st->elapsed_seconds = p->elapsed_seconds;
        st->alerts_triggered = p->alerts_triggered;
        st->alert_offset = p->alert_offset;
        st->total_alerts = p->total_alerts;
        st->current_alert_elapsed = p->current_alert_elapsed;
        st->current_pause_elapsed = p->current_pause_elapsed;
        st->total_pause_elapsed_seconds = p->total_pause_elapsed_seconds;
        st->total_pause_planned_seconds = p->total_pause_planned_seconds;
        st->start_epoch = p->start_epoch;
        st->end_epoch = p->end_epoch;
    } else {
        st->active = 0;
        st->running = 0;
        st->paused = 0;
        st->completed = 0;
        st->recovered = 0;
        snprintf(st->phase, sizeof(st->phase), "idle");
    }
}

static void write_state_to_path(const TimerState *st, const char *target_path) {
    ensure_cache_dir();
    char tmp_path[600];
    snprintf(tmp_path, sizeof(tmp_path), "%s.tmp", target_path);
    FILE *f = fopen(tmp_path, "w");
    if (!f) return;

    char esc_name[256], esc_type[32], esc_phase[32];
    json_escape(st->name, esc_name, sizeof(esc_name));
    json_escape(st->type[0] ? st->type : "task", esc_type, sizeof(esc_type));
    json_escape(st->phase[0] ? st->phase : "idle", esc_phase, sizeof(esc_phase));

    fprintf(f,
        "{\n"
        "  \"active\": %d,\n"
        "  \"running\": %d,\n"
        "  \"paused\": %d,\n"
        "  \"completed\": %d,\n"
        "  \"recovered\": %d,\n"
        "  \"type\": \"%s\",\n"
        "  \"name\": \"%s\",\n"
        "  \"phase\": \"%s\",\n"
        "  \"total_seconds\": %d,\n"
        "  \"alert_interval_seconds\": %d,\n"
        "  \"pause_duration_seconds\": %d,\n"
        "  \"elapsed_seconds\": %d,\n"
        "  \"alerts_triggered\": %d,\n"
        "  \"alert_offset\": %d,\n"
        "  \"total_alerts\": %d,\n"
        "  \"current_alert_elapsed\": %d,\n"
        "  \"current_pause_elapsed\": %d,\n"
        "  \"total_pause_elapsed_seconds\": %d,\n"
        "  \"total_pause_planned_seconds\": %d,\n"
        "  \"start_epoch\": %ld,\n"
        "  \"end_epoch\": %ld,\n"
        "  \"last_tick_epoch\": %ld,\n"
        "  \"daemon_pid\": %d,\n"
        "  \"sw_running\": %d,\n"
        "  \"sw_elapsed_seconds\": %d,\n"
        "  \"sw_start_epoch\": %ld,\n"
        "  \"sw_lap_count\": %d,\n"
        "  \"sw_laps\": [",
        st->active, st->running, st->paused, st->completed, st->recovered,
        esc_type, esc_name, esc_phase,
        st->total_seconds, st->alert_interval_seconds, st->pause_duration_seconds,
        st->elapsed_seconds, st->alerts_triggered, st->alert_offset, st->total_alerts,
        st->current_alert_elapsed, st->current_pause_elapsed,
        st->total_pause_elapsed_seconds, st->total_pause_planned_seconds,
        st->start_epoch, st->end_epoch, st->last_tick_epoch, st->daemon_pid,
        st->sw_running, st->sw_elapsed_seconds, st->sw_start_epoch, st->sw_lap_count);

    for (int i = 0; i < st->sw_lap_count && i < MAX_LAPS; i++) {
        fprintf(f, "%d%s", st->sw_laps[i], (i + 1 < st->sw_lap_count) ? ", " : "");
    }
    fprintf(f, "],\n  \"instances\": [\n");
    for (int i = 0; i < st->instance_count && i < MAX_ACTIVE_TIMERS; i++) {
        const TimerInstance *inst = &st->instances[i];
        char iid[128], iname[256], itype[32], iphase[32];
        json_escape(inst->id, iid, sizeof(iid));
        json_escape(inst->name, iname, sizeof(iname));
        json_escape(inst->type[0] ? inst->type : "task", itype, sizeof(itype));
        json_escape(inst->phase[0] ? inst->phase : "work", iphase, sizeof(iphase));
        fprintf(f,
            "    {\n"
            "      \"id\": \"%s\",\n"
            "      \"active\": %d,\n"
            "      \"running\": %d,\n"
            "      \"paused\": %d,\n"
            "      \"completed\": %d,\n"
            "      \"recovered\": %d,\n"
            "      \"type\": \"%s\",\n"
            "      \"name\": \"%s\",\n"
            "      \"phase\": \"%s\",\n"
            "      \"total_seconds\": %d,\n"
            "      \"alert_interval_seconds\": %d,\n"
            "      \"pause_duration_seconds\": %d,\n"
            "      \"elapsed_seconds\": %d,\n"
            "      \"alerts_triggered\": %d,\n"
            "      \"alert_offset\": %d,\n"
            "      \"total_alerts\": %d,\n"
            "      \"current_alert_elapsed\": %d,\n"
            "      \"current_pause_elapsed\": %d,\n"
            "      \"total_pause_elapsed_seconds\": %d,\n"
            "      \"total_pause_planned_seconds\": %d,\n"
            "      \"start_epoch\": %ld,\n"
            "      \"end_epoch\": %ld\n"
            "    }%s\n",
            iid, inst->active, inst->running, inst->paused, inst->completed, inst->recovered,
            itype, iname, iphase,
            inst->total_seconds, inst->alert_interval_seconds, inst->pause_duration_seconds,
            inst->elapsed_seconds, inst->alerts_triggered, inst->alert_offset, inst->total_alerts,
            inst->current_alert_elapsed, inst->current_pause_elapsed,
            inst->total_pause_elapsed_seconds, inst->total_pause_planned_seconds,
            inst->start_epoch, inst->end_epoch,
            (i + 1 < st->instance_count) ? "," : "");
    }
    fprintf(f, "  ]\n}\n");

    fflush(f);
    fsync(fileno(f));
    fclose(f);
    rename(tmp_path, target_path);
}

static void save_state(TimerState *st) {
    sync_primary_from_instances(st);
    write_state_to_path(st, STATE_JSON_PATH);
    int has_incomplete = 0;
    for (int i = 0; i < st->instance_count; i++) {
        if (st->instances[i].active && !st->instances[i].completed && st->instances[i].total_seconds > 0) {
            has_incomplete = 1;
            break;
        }
    }
    if (has_incomplete) {
        write_state_to_path(st, RECOVERY_JSON_PATH);
    } else if (st->instance_count > 0 && st->completed) {
        unlink(RECOVERY_JSON_PATH);
    }
}

static int is_screen_or_lid_suspended(void) {
    // 1. Verifica DPMS do monitor principal (suspensão de tela via Hyprland/DPMS)
    FILE *f = fopen("/sys/class/drm/card0-eDP-1/dpms", "r");
    if (!f) {
        f = fopen("/sys/class/drm/card1-eDP-1/dpms", "r");
    }
    if (f) {
        char buf[32] = {0};
        if (fgets(buf, sizeof(buf), f)) {
            if (strncasecmp(buf, "Off", 3) == 0 ||
                strncasecmp(buf, "Suspend", 7) == 0 ||
                strncasecmp(buf, "Standby", 7) == 0) {
                fclose(f);
                return 1;
            }
        }
        fclose(f);
    }

    // 2. Verifica fechamento da tampa do notebook (Lid Switch)
    FILE *flid = fopen("/proc/acpi/button/lid/LID/state", "r");
    if (!flid) {
        flid = fopen("/proc/acpi/button/lid/LID0/state", "r");
    }
    if (flid) {
        char buf[64] = {0};
        if (fgets(buf, sizeof(buf), flid)) {
            if (strstr(buf, "closed") != NULL) {
                fclose(flid);
                return 1;
            }
        }
        fclose(flid);
    }

    return 0;
}

static int load_state_from_path(TimerState *st, const char *path) {
    memset(st, 0, sizeof(*st));
    snprintf(st->type, sizeof(st->type), "task");
    snprintf(st->phase, sizeof(st->phase), "idle");

    char *content = read_entire_file(path);
    if (!content) return 0;
    const char *end = content + strlen(content);
    const char *inst_sec = strstr(content, "\"instances\"");
    const char *top_end = inst_sec ? inst_sec : end;

    st->active = (int)json_get_long(content, top_end, "active", 0);
    st->running = (int)json_get_long(content, top_end, "running", 0);
    st->paused = (int)json_get_long(content, top_end, "paused", 0);
    st->completed = (int)json_get_long(content, top_end, "completed", 0);
    st->recovered = (int)json_get_long(content, top_end, "recovered", 0);
    json_get_string(content, top_end, "type", st->type, sizeof(st->type));
    json_get_string(content, top_end, "name", st->name, sizeof(st->name));
    json_get_string(content, top_end, "phase", st->phase, sizeof(st->phase));
    st->total_seconds = (int)json_get_long(content, top_end, "total_seconds", 0);
    st->alert_interval_seconds = (int)json_get_long(content, top_end, "alert_interval_seconds", 0);
    st->pause_duration_seconds = (int)json_get_long(content, top_end, "pause_duration_seconds", 0);
    st->elapsed_seconds = (int)json_get_long(content, top_end, "elapsed_seconds", 0);
    st->alerts_triggered = (int)json_get_long(content, top_end, "alerts_triggered", 0);
    st->alert_offset = (int)json_get_long(content, top_end, "alert_offset", 0);
    st->total_alerts = (int)json_get_long(content, top_end, "total_alerts", 0);
    st->current_alert_elapsed = (int)json_get_long(content, top_end, "current_alert_elapsed", 0);
    st->current_pause_elapsed = (int)json_get_long(content, top_end, "current_pause_elapsed", 0);
    st->total_pause_elapsed_seconds = (int)json_get_long(content, top_end, "total_pause_elapsed_seconds", 0);
    st->total_pause_planned_seconds = (int)json_get_long(content, top_end, "total_pause_planned_seconds", 0);
    st->start_epoch = json_get_long(content, top_end, "start_epoch", 0);
    st->end_epoch = json_get_long(content, top_end, "end_epoch", 0);
    st->last_tick_epoch = json_get_long(content, top_end, "last_tick_epoch", 0);
    st->daemon_pid = (int)json_get_long(content, top_end, "daemon_pid", 0);

    st->sw_running = (int)json_get_long(content, top_end, "sw_running", 0);
    st->sw_elapsed_seconds = (int)json_get_long(content, top_end, "sw_elapsed_seconds", 0);
    st->sw_start_epoch = json_get_long(content, top_end, "sw_start_epoch", 0);
    st->sw_lap_count = (int)json_get_long(content, top_end, "sw_lap_count", 0);
    if (st->sw_lap_count > MAX_LAPS) st->sw_lap_count = MAX_LAPS;

    const char *laps_p = strstr(content, "\"sw_laps\"");
    if (laps_p && laps_p < top_end) {
        const char *arr = strchr(laps_p, '[');
        const char *arr_end = arr ? strchr(arr, ']') : NULL;
        if (arr && arr_end) {
            const char *q = arr + 1;
            int idx = 0;
            while (q < arr_end && idx < st->sw_lap_count) {
                while (q < arr_end && !isdigit((unsigned char)*q)) q++;
                if (q >= arr_end) break;
                st->sw_laps[idx++] = (int)strtol(q, (char **)&q, 10);
            }
            st->sw_lap_count = idx;
        }
    }

    st->instance_count = 0;
    if (inst_sec) {
        const char *p = strchr(inst_sec, '[');
        while (p && p < end && st->instance_count < MAX_ACTIVE_TIMERS) {
            const char *obj_start = strchr(p, '{');
            if (!obj_start || obj_start >= end) break;
            const char *obj_end = strchr(obj_start, '}');
            if (!obj_end || obj_end > end) break;

            TimerInstance *inst = &st->instances[st->instance_count];
            memset(inst, 0, sizeof(*inst));
            json_get_string(obj_start, obj_end, "id", inst->id, sizeof(inst->id));
            inst->active = (int)json_get_long(obj_start, obj_end, "active", 1);
            inst->running = (int)json_get_long(obj_start, obj_end, "running", 0);
            inst->paused = (int)json_get_long(obj_start, obj_end, "paused", 0);
            inst->completed = (int)json_get_long(obj_start, obj_end, "completed", 0);
            inst->recovered = (int)json_get_long(obj_start, obj_end, "recovered", 0);
            json_get_string(obj_start, obj_end, "type", inst->type, sizeof(inst->type));
            json_get_string(obj_start, obj_end, "name", inst->name, sizeof(inst->name));
            json_get_string(obj_start, obj_end, "phase", inst->phase, sizeof(inst->phase));
            inst->total_seconds = (int)json_get_long(obj_start, obj_end, "total_seconds", 0);
            inst->alert_interval_seconds = (int)json_get_long(obj_start, obj_end, "alert_interval_seconds", 0);
            inst->pause_duration_seconds = (int)json_get_long(obj_start, obj_end, "pause_duration_seconds", 0);
            inst->elapsed_seconds = (int)json_get_long(obj_start, obj_end, "elapsed_seconds", 0);
            inst->alerts_triggered = (int)json_get_long(obj_start, obj_end, "alerts_triggered", 0);
            inst->alert_offset = (int)json_get_long(obj_start, obj_end, "alert_offset", 0);
            inst->total_alerts = (int)json_get_long(obj_start, obj_end, "total_alerts", 1);
            inst->current_alert_elapsed = (int)json_get_long(obj_start, obj_end, "current_alert_elapsed", 0);
            inst->current_pause_elapsed = (int)json_get_long(obj_start, obj_end, "current_pause_elapsed", 0);
            inst->total_pause_elapsed_seconds = (int)json_get_long(obj_start, obj_end, "total_pause_elapsed_seconds", 0);
            inst->total_pause_planned_seconds = (int)json_get_long(obj_start, obj_end, "total_pause_planned_seconds", 0);
            inst->start_epoch = json_get_long(obj_start, obj_end, "start_epoch", 0);
            inst->end_epoch = json_get_long(obj_start, obj_end, "end_epoch", 0);

            if (inst->id[0] == '\0') {
                snprintf(inst->id, sizeof(inst->id), "inst_%ld_%d",
                         inst->start_epoch > 0 ? inst->start_epoch : (long)time(NULL),
                         st->instance_count + 1);
            }
            if (inst->active && inst->total_seconds > 0) {
                st->instance_count++;
            }
            p = obj_end + 1;
        }
    } else if (st->active && st->total_seconds > 0) {
        TimerInstance *inst = &st->instances[0];
        memset(inst, 0, sizeof(*inst));
        snprintf(inst->id, sizeof(inst->id), "inst_%ld_1", st->start_epoch > 0 ? st->start_epoch : (long)time(NULL));
        inst->active = st->active;
        inst->running = st->running;
        inst->paused = st->paused;
        inst->completed = st->completed;
        inst->recovered = st->recovered;
        snprintf(inst->type, sizeof(inst->type), "%s", st->type);
        snprintf(inst->name, sizeof(inst->name), "%s", st->name);
        snprintf(inst->phase, sizeof(inst->phase), "%s", st->phase);
        inst->total_seconds = st->total_seconds;
        inst->alert_interval_seconds = st->alert_interval_seconds;
        inst->pause_duration_seconds = st->pause_duration_seconds;
        inst->elapsed_seconds = st->elapsed_seconds;
        inst->alerts_triggered = st->alerts_triggered;
        inst->alert_offset = st->alert_offset;
        inst->total_alerts = st->total_alerts;
        inst->current_alert_elapsed = st->current_alert_elapsed;
        inst->current_pause_elapsed = st->current_pause_elapsed;
        inst->total_pause_elapsed_seconds = st->total_pause_elapsed_seconds;
        inst->total_pause_planned_seconds = st->total_pause_planned_seconds;
        inst->start_epoch = st->start_epoch;
        inst->end_epoch = st->end_epoch;
        st->instance_count = 1;
    }

    sync_primary_from_instances(st);
    free(content);
    return 1;
}

static int load_state(TimerState *st) {
    int ok = load_state_from_path(st, STATE_JSON_PATH);
    if (!ok) {
        TimerState rec;
        if (load_state_from_path(&rec, RECOVERY_JSON_PATH) && rec.instance_count > 0) {
            *st = rec;
            return 1;
        }
    }
    return ok;
}

// Calcula hora prevista do final do timer com base no tempo restante da tarefa + pausas restantes
static void recompute_end_epoch(TimerState *st, long now_epoch) {
    for (int i = 0; i < st->instance_count; i++) {
        recompute_instance_end_epoch(&st->instances[i], now_epoch);
    }
    sync_primary_from_instances(st);
}

// ============================================================================
// Gerenciamento do Processo Daemon em Segundo Plano
// ============================================================================
static int is_daemon_alive(int pid) {
    if (pid <= 1) return 0;
    if (kill(pid, 0) == 0) return 1;
    return 0;
}

static void notify_or_spawn_daemon(void) {
    TimerState st;
    int lock_fd = acquire_state_lock();
    load_state(&st);
    int pid = st.daemon_pid;
    release_state_lock(lock_fd);

    if (is_daemon_alive(pid)) {
        kill(pid, SIGUSR1);
        return;
    }

    pid_t child = fork();
    if (child == 0) {
        setsid();
        signal(SIGHUP, SIG_IGN);
        pid_t grandchild = fork();
        if (grandchild > 0) {
            _exit(0);
        }
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            if (devnull > 2) close(devnull);
        }
        long max_fd = sysconf(_SC_OPEN_MAX);
        if (max_fd < 0 || max_fd > 4096) max_fd = 1024;
        for (int fd = 3; fd < (int)max_fd; fd++) {
            close(fd);
        }
        execl(qs_bin_cpath("qs-timer"), "qs-timer", "daemon-loop", NULL);
        _exit(0);
    } else if (child > 0) {
        waitpid(child, NULL, 0);
    }
}

// Loop Principal do Daemon (1 tick por segundo, blindado contra fechamento do Quickshell)
static int run_daemon_loop(void) {
    ensure_cache_dir();
    ensure_bell_sounds();

    int daemon_fd = open(DAEMON_LOCK_PATH, O_CREAT | O_RDWR, 0644);
    if (daemon_fd < 0) return 1;
    if (flock(daemon_fd, LOCK_EX | LOCK_NB) < 0) {
        // Já existe um daemon ativo
        close(daemon_fd);
        return 0;
    }

    // Ignora SIGHUP, SIGPIPE, SIGINT e SIGTERM para que o fechamento do Quickshell ou terminal jamais interrompa um timer ativo
    signal(SIGHUP, SIG_IGN);
    signal(SIGPIPE, SIG_IGN);
    signal(SIGTERM, SIG_IGN);
    signal(SIGINT, SIG_IGN);
    signal(SIGUSR1, handle_sigusr1);

    // Registra o inode/mtime atual do binário para hot-reload transparente (execv in-place)
    // sempre que o backend for recompilado, sem jamais interromper timers ativos
    struct stat init_bin_st;
    int has_init_bin = (stat(qs_bin_cpath("qs-timer"), &init_bin_st) == 0);

    // Na inicialização, retoma continuamente todos os timers ativos sem jamais interrompê-los
    {
        int lfd = acquire_state_lock();
        TimerState st;
        if (load_state(&st)) {
            st.daemon_pid = (int)getpid();
            long now = (long)time(NULL);
            recompute_end_epoch(&st, now);
            st.last_tick_epoch = now;
            save_state(&st);
        }
        release_state_lock(lfd);
    }

    long prev_loop_epoch = (long)time(NULL);

    while (g_keep_running) {
        // Espera de até 1 segundo (interrompível imediatamente por SIGUSR1)
        for (int slice = 0; slice < 5 && g_keep_running && !g_wake_up; slice++) {
            usleep(200000);
        }
        g_wake_up = 0;
        if (!g_keep_running) break;

        long now = (long)time(NULL);
        long delta = now - prev_loop_epoch;
        if (delta < 1) continue;
        prev_loop_epoch = now;

        // 1. Atualiza todos os Timers Ativos em paralelo e o Cronômetro
        int lfd = acquire_state_lock();
        TimerState st;
        load_state(&st);
        st.daemon_pid = (int)getpid();

        int was_suspended = (delta > 4 && st.last_tick_epoch > 0 && (now - st.last_tick_epoch) > 4);
        (void)is_screen_or_lid_suspended;

        int state_dirty = 0;
        for (int idx = 0; idx < st.instance_count; idx++) {
            TimerInstance *inst = &st.instances[idx];
            if (inst->active && inst->running && !inst->paused && !inst->completed) {
                int step = 1;
                state_dirty = 1;
                if (strcmp(inst->phase, "pause") == 0) {
                    inst->current_pause_elapsed += step;
                    inst->total_pause_elapsed_seconds += step;
                    recompute_instance_end_epoch(inst, now);

                    if (inst->current_pause_elapsed >= inst->pause_duration_seconds) {
                        inst->current_pause_elapsed = 0;
                        if (inst->elapsed_seconds >= inst->total_seconds) {
                            inst->completed = 1;
                            inst->running = 0;
                            snprintf(inst->phase, sizeof(inst->phase), "completed");
                            inst->end_epoch = now;
                            send_instance_notification(inst, 1, 0);
                        } else {
                            snprintf(inst->phase, sizeof(inst->phase), "work");
                            send_instance_notification(inst, 0, 1);
                        }
                    }
                } else {
                    snprintf(inst->phase, sizeof(inst->phase), "work");
                    inst->elapsed_seconds += step;
                    inst->current_alert_elapsed += step;
                    recompute_instance_end_epoch(inst, now);

                    int has_interval_alert = (inst->alert_interval_seconds > 0 &&
                                              inst->current_alert_elapsed >= inst->alert_interval_seconds);
                    int reached_total = (inst->elapsed_seconds >= inst->total_seconds);

                    if (has_interval_alert) {
                        inst->current_alert_elapsed = 0;
                        inst->alerts_triggered++;
                        if (inst->alerts_triggered > inst->total_alerts) {
                            inst->total_alerts = inst->alerts_triggered;
                        }

                        if (inst->pause_duration_seconds > 0) {
                            snprintf(inst->phase, sizeof(inst->phase), "pause");
                            inst->current_pause_elapsed = 0;
                            recompute_instance_end_epoch(inst, now);
                            send_instance_notification(inst, 0, 0);
                        } else if (reached_total) {
                            inst->completed = 1;
                            inst->running = 0;
                            snprintf(inst->phase, sizeof(inst->phase), "completed");
                            inst->end_epoch = now;
                            send_instance_notification(inst, 1, 0);
                        } else {
                            send_instance_notification(inst, 0, 0);
                        }
                    } else if (reached_total) {
                        inst->alerts_triggered = inst->total_alerts;
                        inst->completed = 1;
                        inst->running = 0;
                        snprintf(inst->phase, sizeof(inst->phase), "completed");
                        inst->end_epoch = now;
                        send_instance_notification(inst, 1, 0);
                    }
                }
            } else if (inst->active && inst->paused && !inst->completed) {
                recompute_instance_end_epoch(inst, now);
                state_dirty = 1;
            }
        }

        st.last_tick_epoch = now;

        // Atualiza Cronômetro (Stopwatch) se estiver rodando
        if (st.sw_running) {
            if (!was_suspended) {
                st.sw_elapsed_seconds += 1;
            }
            state_dirty = 1;
        }

        if (state_dirty) {
            save_state(&st);
        }

        // 2. Verifica Alarmes em Horários Específicos, Soneca (5 min) e Som em Loop por até 2 min (120s)
        TimersConfig cfg;
        load_timers_config(&cfg);
        if (cfg.alarm_count > 0) {
            time_t tnow = (time_t)now;
            struct tm tm_now;
            localtime_r(&tnow, &tm_now);
            char cur_hm[16], cur_date[16];
            strftime(cur_hm, sizeof(cur_hm), "%H:%M", &tm_now);
            strftime(cur_date, sizeof(cur_date), "%Y-%m-%d", &tm_now);

            int alarm_changed = 0;
            for (int i = 0; i < cfg.alarm_count; i++) {
                AlarmItem *al = &cfg.alarms[i];
                if (al->enabled && strcmp(al->time_str, cur_hm) == 0 &&
                    strcmp(al->last_triggered_date, cur_date) != 0) {
                    snprintf(al->last_triggered_date, sizeof(al->last_triggered_date), "%s", cur_date);
                    al->ringing = 1;
                    al->ring_start_epoch = now;
                    al->snooze_until_epoch = 0;
                    alarm_changed = 1;
                    send_alarm_notification(al);
                } else if (al->snooze_until_epoch > 0 && now >= al->snooze_until_epoch) {
                    al->snooze_until_epoch = 0;
                    al->ringing = 1;
                    al->ring_start_epoch = now;
                    alarm_changed = 1;
                    send_alarm_notification(al);
                } else if (al->ringing) {
                    long ring_elapsed = now - al->ring_start_epoch;
                    if (ring_elapsed >= 120) {
                        al->ringing = 0;
                        al->ring_start_epoch = 0;
                        alarm_changed = 1;
                    } else if (ring_elapsed > 0 && (ring_elapsed % 2) == 0) {
                        play_sound_async(FINISH_WAV_PATH);
                    }
                }
            }
            if (alarm_changed) {
                save_timers_config(&cfg);
            }
        }

        release_state_lock(lfd);

        // Hot-reload transparente se o binário ~/.local/bin/qs-timer foi atualizado em disco
        if (has_init_bin) {
            struct stat cur_bin_st;
            if (stat(qs_bin_cpath("qs-timer"), &cur_bin_st) == 0) {
                if (cur_bin_st.st_ino != init_bin_st.st_ino ||
                    cur_bin_st.st_mtime != init_bin_st.st_mtime) {
                    flock(daemon_fd, LOCK_UN);
                    close(daemon_fd);
                    execl(qs_bin_cpath("qs-timer"), "qs-timer", "daemon-loop", NULL);
                    return 0;
                }
            }
        }
    }

    flock(daemon_fd, LOCK_UN);
    close(daemon_fd);
    return 0;
}

// ============================================================================
// Saída JSON Completa para a UI do Quickshell (qs-timer json)
// ============================================================================
static void check_unclean_interruption(TimerState *st) {
    // Nunca interrompe um timer em andamento: se o daemon não estiver ativo (ex.: após reinicialização),
    // apenas atualiza a estimativa de término e garante o snapshot de segurança para retomada contínua.
    long now = (long)time(NULL);
    int has_running_inst = 0;
    for (int i = 0; i < st->instance_count; i++) {
        if (st->instances[i].active && !st->instances[i].completed && st->instances[i].total_seconds > 0) {
            has_running_inst = 1;
            break;
        }
    }
    if (has_running_inst) {
        int daemon_alive = is_daemon_alive(st->daemon_pid);
        if (!daemon_alive) {
            recompute_end_epoch(st, now);
            st->last_tick_epoch = now;
            save_state(st);
        }
    }
}

static void print_full_json(void) {
    int lfd = acquire_state_lock();
    TimerState st;
    load_state(&st);
    int any_active_running = 0;
    for (int i = 0; i < st.instance_count; i++) {
        if (st.instances[i].active && !st.instances[i].completed) {
            any_active_running = 1;
            break;
        }
    }
    int need_daemon = (any_active_running || st.sw_running) && !is_daemon_alive(st.daemon_pid);
    check_unclean_interruption(&st);
    TimerState rec;
    int has_rec = load_state_from_path(&rec, RECOVERY_JSON_PATH);
    TimersConfig cfg;
    load_timers_config(&cfg);
    for (int i = 0; i < cfg.alarm_count; i++) {
        if (cfg.alarms[i].enabled || cfg.alarms[i].ringing || cfg.alarms[i].snooze_until_epoch > 0) {
            if (!is_daemon_alive(st.daemon_pid)) {
                need_daemon = 1;
            }
            break;
        }
    }
    release_state_lock(lfd);

    if (need_daemon) {
        notify_or_spawn_daemon();
    }

    int rem_sec = st.total_seconds - st.elapsed_seconds;
    if (rem_sec < 0) rem_sec = 0;

    int cur_alert_rem = 0;
    if (st.alert_interval_seconds > 0) {
        cur_alert_rem = st.alert_interval_seconds - st.current_alert_elapsed;
        if (cur_alert_rem < 0) cur_alert_rem = 0;
    }

    int cur_pause_rem = 0;
    if (st.pause_duration_seconds > 0) {
        cur_pause_rem = st.pause_duration_seconds - st.current_pause_elapsed;
        if (cur_pause_rem < 0) cur_pause_rem = 0;
    }

    char el_hms[32], rem_hms[32], tot_hms[32], al_int_hms[32], al_rem_hms[32];
    char pa_dur_hms[32], pa_rem_hms[32], pa_el_hms[32], pa_tot_hms[32];
    char start_hms[32], end_hms[32], sw_hms[32];

    format_hms(st.elapsed_seconds, el_hms, sizeof(el_hms));
    format_hms(rem_sec, rem_hms, sizeof(rem_hms));
    format_hms(st.total_seconds, tot_hms, sizeof(tot_hms));
    format_hms(st.alert_interval_seconds, al_int_hms, sizeof(al_int_hms));
    format_hms(cur_alert_rem, al_rem_hms, sizeof(al_rem_hms));
    format_hms(st.pause_duration_seconds, pa_dur_hms, sizeof(pa_dur_hms));
    format_hms(cur_pause_rem, pa_rem_hms, sizeof(pa_rem_hms));
    format_hms(st.total_pause_elapsed_seconds, pa_el_hms, sizeof(pa_el_hms));
    format_hms(st.total_pause_planned_seconds, pa_tot_hms, sizeof(pa_tot_hms));
    format_epoch_hms(st.start_epoch, start_hms, sizeof(start_hms));
    format_epoch_hms(st.end_epoch, end_hms, sizeof(end_hms));
    format_hms(st.sw_elapsed_seconds, sw_hms, sizeof(sw_hms));

    char esc_name[256], esc_type[32], esc_phase[32];
    json_escape(st.name, esc_name, sizeof(esc_name));
    json_escape(st.type, esc_type, sizeof(esc_type));
    json_escape(st.phase, esc_phase, sizeof(esc_phase));

    printf("{");
    printf("\"active\":%d,\"running\":%d,\"paused\":%d,\"completed\":%d,\"recovered\":%d,",
           st.active, st.running, st.paused, st.completed, st.recovered);
    printf("\"type\":\"%s\",\"name\":\"%s\",\"phase\":\"%s\",",
           esc_type, esc_name, esc_phase);
    printf("\"total_seconds\":%d,\"elapsed_seconds\":%d,\"remaining_seconds\":%d,",
           st.total_seconds, st.elapsed_seconds, rem_sec);
    printf("\"alert_interval_seconds\":%d,\"current_alert_elapsed\":%d,\"current_alert_remaining\":%d,",
           st.alert_interval_seconds, st.current_alert_elapsed, cur_alert_rem);
    printf("\"alerts_triggered\":%d,\"alert_offset\":%d,\"total_alerts\":%d,",
           st.alerts_triggered, st.alert_offset, st.total_alerts);
    printf("\"pause_duration_seconds\":%d,\"current_pause_elapsed\":%d,\"current_pause_remaining\":%d,",
           st.pause_duration_seconds, st.current_pause_elapsed, cur_pause_rem);
    printf("\"total_pause_elapsed_seconds\":%d,\"total_pause_planned_seconds\":%d,",
           st.total_pause_elapsed_seconds, st.total_pause_planned_seconds);
    printf("\"start_epoch\":%ld,\"end_epoch\":%ld,", st.start_epoch, st.end_epoch);
    printf("\"elapsed_str\":\"%s\",\"remaining_str\":\"%s\",\"total_str\":\"%s\",",
           el_hms, rem_hms, tot_hms);
    printf("\"alert_interval_str\":\"%s\",\"next_alert_str\":\"%s\",",
           al_int_hms, al_rem_hms);
    printf("\"pause_duration_str\":\"%s\",\"current_pause_remaining_str\":\"%s\",",
           pa_dur_hms, pa_rem_hms);
    printf("\"total_pause_elapsed_str\":\"%s\",\"total_pause_planned_str\":\"%s\",",
           pa_el_hms, pa_tot_hms);
    printf("\"start_time_str\":\"%s\",\"end_time_str\":\"%s\",", start_hms, end_hms);

    // Lista de todos os timers ativos simultâneos
    printf("\"active_timers\":[");
    for (int i = 0; i < st.instance_count; i++) {
        const TimerInstance *inst = &st.instances[i];
        int irem = inst->total_seconds - inst->elapsed_seconds;
        if (irem < 0) irem = 0;
        int ial_rem = 0;
        if (inst->alert_interval_seconds > 0) {
            ial_rem = inst->alert_interval_seconds - inst->current_alert_elapsed;
            if (ial_rem < 0) ial_rem = 0;
        }
        int ipa_rem = 0;
        if (inst->pause_duration_seconds > 0) {
            ipa_rem = inst->pause_duration_seconds - inst->current_pause_elapsed;
            if (ipa_rem < 0) ipa_rem = 0;
        }
        char iel_hms[32], irem_hms[32], itot_hms[32], ial_int_hms[32], ial_rem_hms[32];
        char ipa_dur_hms[32], ipa_rem_hms[32], ipa_el_hms[32], ipa_tot_hms[32];
        char istart_hms[32], iend_hms[32];
        format_hms(inst->elapsed_seconds, iel_hms, sizeof(iel_hms));
        format_hms(irem, irem_hms, sizeof(irem_hms));
        format_hms(inst->total_seconds, itot_hms, sizeof(itot_hms));
        format_hms(inst->alert_interval_seconds, ial_int_hms, sizeof(ial_int_hms));
        format_hms(ial_rem, ial_rem_hms, sizeof(ial_rem_hms));
        format_hms(inst->pause_duration_seconds, ipa_dur_hms, sizeof(ipa_dur_hms));
        format_hms(ipa_rem, ipa_rem_hms, sizeof(ipa_rem_hms));
        format_hms(inst->total_pause_elapsed_seconds, ipa_el_hms, sizeof(ipa_el_hms));
        format_hms(inst->total_pause_planned_seconds, ipa_tot_hms, sizeof(ipa_tot_hms));
        format_epoch_hms(inst->start_epoch, istart_hms, sizeof(istart_hms));
        format_epoch_hms(inst->end_epoch, iend_hms, sizeof(iend_hms));

        char iid[128], iname[256], itype[32], iphase[32];
        json_escape(inst->id, iid, sizeof(iid));
        json_escape(inst->name, iname, sizeof(iname));
        json_escape(inst->type[0] ? inst->type : "task", itype, sizeof(itype));
        json_escape(inst->phase[0] ? inst->phase : "work", iphase, sizeof(iphase));

        printf("{\"id\":\"%s\",\"active\":%d,\"running\":%d,\"paused\":%d,\"completed\":%d,\"recovered\":%d,",
               iid, inst->active, inst->running, inst->paused, inst->completed, inst->recovered);
        printf("\"type\":\"%s\",\"name\":\"%s\",\"phase\":\"%s\",",
               itype, iname, iphase);
        printf("\"total_seconds\":%d,\"elapsed_seconds\":%d,\"remaining_seconds\":%d,",
               inst->total_seconds, inst->elapsed_seconds, irem);
        printf("\"alert_interval_seconds\":%d,\"current_alert_elapsed\":%d,\"current_alert_remaining\":%d,",
               inst->alert_interval_seconds, inst->current_alert_elapsed, ial_rem);
        printf("\"alerts_triggered\":%d,\"alert_offset\":%d,\"total_alerts\":%d,",
               inst->alerts_triggered, inst->alert_offset, inst->total_alerts);
        printf("\"pause_duration_seconds\":%d,\"current_pause_elapsed\":%d,\"current_pause_remaining\":%d,",
               inst->pause_duration_seconds, inst->current_pause_elapsed, ipa_rem);
        printf("\"total_pause_elapsed_seconds\":%d,\"total_pause_planned_seconds\":%d,",
               inst->total_pause_elapsed_seconds, inst->total_pause_planned_seconds);
        printf("\"start_epoch\":%ld,\"end_epoch\":%ld,", inst->start_epoch, inst->end_epoch);
        printf("\"elapsed_str\":\"%s\",\"remaining_str\":\"%s\",\"total_str\":\"%s\",",
               iel_hms, irem_hms, itot_hms);
        printf("\"alert_interval_str\":\"%s\",\"next_alert_str\":\"%s\",",
               ial_int_hms, ial_rem_hms);
        printf("\"pause_duration_str\":\"%s\",\"current_pause_remaining_str\":\"%s\",",
               ipa_dur_hms, ipa_rem_hms);
        printf("\"total_pause_elapsed_str\":\"%s\",\"total_pause_planned_str\":\"%s\",",
               ipa_el_hms, ipa_tot_hms);
        printf("\"start_time_str\":\"%s\",\"end_time_str\":\"%s\"}%s",
               istart_hms, iend_hms, (i + 1 < st.instance_count) ? "," : "");
    }
    printf("],");

    // Recuperação disponível
    int can_recover = (has_rec && rec.total_seconds > 0 && !rec.completed && rec.elapsed_seconds < rec.total_seconds);
    char rec_name[256] = {0}, rec_el[32] = {0}, rec_tot[32] = {0};
    if (can_recover) {
        json_escape(rec.name, rec_name, sizeof(rec_name));
        format_hms(rec.elapsed_seconds, rec_el, sizeof(rec_el));
        format_hms(rec.total_seconds, rec_tot, sizeof(rec_tot));
    }
    printf("\"can_recover\":%d,\"recover_name\":\"%s\",\"recover_elapsed_str\":\"%s\",\"recover_total_str\":\"%s\",",
           can_recover ? 1 : 0, rec_name, rec_el, rec_tot);

    // Cronômetro (Stopwatch)
    printf("\"sw_running\":%d,\"sw_elapsed_seconds\":%d,\"sw_elapsed_str\":\"%s\",\"sw_laps\":[",
           st.sw_running, st.sw_elapsed_seconds, sw_hms);
    for (int i = 0; i < st.sw_lap_count; i++) {
        char lap_hms[32];
        format_hms(st.sw_laps[i], lap_hms, sizeof(lap_hms));
        printf("{\"index\":%d,\"seconds\":%d,\"str\":\"%s\"}%s",
               i + 1, st.sw_laps[i], lap_hms, (i + 1 < st.sw_lap_count) ? "," : "");
    }
    printf("],");

    // Timers Salvos
    printf("\"saved_timers\":[");
    for (int i = 0; i < cfg.timer_count; i++) {
        const SavedTimer *t = &cfg.timers[i];
        char eid[128], ename[256], etype[32], thms[32], ahms[32], phms[32];
        json_escape(t->id, eid, sizeof(eid));
        json_escape(t->name, ename, sizeof(ename));
        json_escape(t->type, etype, sizeof(etype));
        format_hms(t->total_seconds, thms, sizeof(thms));
        format_hms(t->alert_seconds, ahms, sizeof(ahms));
        format_hms(t->pause_seconds, phms, sizeof(phms));
        printf("{\"id\":\"%s\",\"name\":\"%s\",\"type\":\"%s\",\"total_seconds\":%d,\"alert_seconds\":%d,\"pause_seconds\":%d,\"alert_start\":%d,\"total_str\":\"%s\",\"alert_str\":\"%s\",\"pause_str\":\"%s\"}%s",
               eid, ename, etype, t->total_seconds, t->alert_seconds, t->pause_seconds, t->alert_start,
               thms, ahms, phms, (i + 1 < cfg.timer_count) ? "," : "");
    }
    printf("],");

    // Alarmes
    printf("\"alarms\":[");
    for (int i = 0; i < cfg.alarm_count; i++) {
        const AlarmItem *a = &cfg.alarms[i];
        char eid[128], ename[256], etime[32];
        json_escape(a->id, eid, sizeof(eid));
        json_escape(a->name, ename, sizeof(ename));
        json_escape(a->time_str, etime, sizeof(etime));
        printf("{\"id\":\"%s\",\"name\":\"%s\",\"time\":\"%s\",\"enabled\":%d,\"ringing\":%d,\"snooze_until_epoch\":%ld}%s",
               eid, ename, etime, a->enabled ? 1 : 0, a->ringing ? 1 : 0, a->snooze_until_epoch,
               (i + 1 < cfg.alarm_count) ? "," : "");
    }
    printf("]}\n");
    fflush(stdout);
}

// ============================================================================
// Exibição Formatada para o Terminal (Requisito 6)
// ============================================================================
static void print_cli_status(int clear_screen, int show_watch_footer) {
    int lfd = acquire_state_lock();
    TimerState st;
    load_state(&st);
    check_unclean_interruption(&st);
    TimerState rec;
    int has_rec = load_state_from_path(&rec, RECOVERY_JSON_PATH);
    release_state_lock(lfd);

    int pt = is_pt_br();

    if (clear_screen) {
        printf("\033[2J\033[H");
    }

    printf("\033[1;36m╭──────────────────────────────────────────────────────────────╮\033[0m\n");
    if (pt) {
        printf("\033[1;36m│\033[0m  ⏱  \033[1;37mSISTEMA DE TIMER DE TAREFAS, CRONÔMETRO E ALARMES\033[0m        \033[1;36m│\033[0m\n");
    } else {
        printf("\033[1;36m│\033[0m  ⏱  \033[1;37mTASK TIMER, SIMPLE TIMER, STOPWATCH & ALARMS\033[0m             \033[1;36m│\033[0m\n");
    }
    printf("\033[1;36m╰──────────────────────────────────────────────────────────────╯\033[0m\n");

    if (st.instance_count > 0) {
        for (int idx = 0; idx < st.instance_count; idx++) {
            const TimerInstance *inst = &st.instances[idx];
            int rem_sec = inst->total_seconds - inst->elapsed_seconds;
            if (rem_sec < 0) rem_sec = 0;

            char el_hms[32], rem_hms[32], tot_hms[32], al_int_hms[32];
            char pa_dur_hms[32], pa_rem_hms[32], pa_el_hms[32], pa_tot_hms[32];
            char start_hms[32], end_hms[32];

            format_hms(inst->elapsed_seconds, el_hms, sizeof(el_hms));
            format_hms(rem_sec, rem_hms, sizeof(rem_hms));
            format_hms(inst->total_seconds, tot_hms, sizeof(tot_hms));
            format_hms(inst->alert_interval_seconds, al_int_hms, sizeof(al_int_hms));
            format_hms(inst->pause_duration_seconds, pa_dur_hms, sizeof(pa_dur_hms));
            format_hms(inst->pause_duration_seconds - inst->current_pause_elapsed, pa_rem_hms, sizeof(pa_rem_hms));
            format_hms(inst->total_pause_elapsed_seconds, pa_el_hms, sizeof(pa_el_hms));
            format_hms(inst->total_pause_planned_seconds, pa_tot_hms, sizeof(pa_tot_hms));
            format_epoch_hms(inst->start_epoch, start_hms, sizeof(start_hms));
            format_epoch_hms(inst->end_epoch, end_hms, sizeof(end_hms));

            const char *mode_label = (strcmp(inst->type, "simple") == 0)
                ? (pt ? "Timer Simples" : "Simple Timer")
                : (pt ? "Timer de Tarefas" : "Task Timer");

            const char *state_badge = "";
            if (inst->completed) {
                state_badge = pt ? "\033[1;32m[ CONCLUÍDO ]\033[0m" : "\033[1;32m[ COMPLETED ]\033[0m";
            } else if (inst->paused) {
                state_badge = pt ? "\033[1;33m[ PAUSADO MANUALMENTE ]\033[0m" : "\033[1;33m[ MANUALLY PAUSED ]\033[0m";
            } else if (strcmp(inst->phase, "pause") == 0) {
                state_badge = pt ? "\033[1;35m[ EM PAUSA PÓS-ALERTA ]\033[0m" : "\033[1;35m[ IN POST-ALERT BREAK ]\033[0m";
            } else {
                state_badge = pt ? "\033[1;32m[ EM ATIVIDADE ]\033[0m" : "\033[1;32m[ RUNNING ]\033[0m";
            }

            printf("\n  \033[1;37m%s:\033[0m \033[1;36m%s\033[0m \033[0;90m(%s)\033[0m %s%s\n",
                   mode_label,
                   inst->name[0] ? inst->name : (pt ? "Sem nome" : "Unnamed"),
                   inst->id,
                   state_badge,
                   inst->recovered ? (pt ? " \033[1;33m(Recuperado)\033[0m" : " \033[1;33m(Recovered)\033[0m") : "");

            // Barra de progresso no terminal
            int bar_width = 40;
            double ratio = (inst->total_seconds > 0) ? ((double)inst->elapsed_seconds / (double)inst->total_seconds) : 0.0;
            if (ratio > 1.0) ratio = 1.0;
            int filled = (int)(ratio * bar_width);
            printf("  [");
            for (int i = 0; i < bar_width; i++) {
                if (i < filled) printf("\033[1;36m█\033[0m");
                else printf("\033[0;90m░\033[0m");
            }
            printf("] \033[1;37m%3d%%\033[0m\n\n", (int)(ratio * 100.0));

            int is_simple = (strcmp(inst->type, "simple") == 0);
            if (is_simple) {
                if (pt) {
                    if (!inst->completed) {
                        printf("  • \033[1;37mTempo decorrido:\033[0m         \033[1;32m%s\033[0m / %s  (Restante: %s)\n",
                               el_hms, tot_hms, rem_hms);
                    }
                    printf("  • \033[1;37mHorário de início:\033[0m       \033[1;37m%s\033[0m\n", start_hms);
                    printf("  • \033[1;37mHora do final do timer:\033[0m  \033[1;36m%s\033[0m\n", end_hms);
                } else {
                    if (!inst->completed) {
                        printf("  • \033[1;37mElapsed time:\033[0m            \033[1;32m%s\033[0m / %s  (Remaining: %s)\n",
                               el_hms, tot_hms, rem_hms);
                    }
                    printf("  • \033[1;37mStart time:\033[0m              \033[1;37m%s\033[0m\n", start_hms);
                    printf("  • \033[1;37mEstimated end time:\033[0m      \033[1;36m%s\033[0m\n", end_hms);
                }
            } else if (pt) {
                printf("  • \033[1;37mTempo decorrido:\033[0m         \033[1;32m%s\033[0m / %s  (Restante: %s)\n",
                       el_hms, tot_hms, rem_hms);
                if (inst->alert_interval_seconds > 0) {
                    int next_al = inst->alert_interval_seconds - inst->current_alert_elapsed;
                    if (next_al < 0) next_al = 0;
                    char next_hms[32];
                    format_hms(next_al, next_hms, sizeof(next_hms));
                    printf("  • \033[1;37mQuantidade de alertas:\033[0m   \033[1;36m%d / %d\033[0m  (A cada %s — Próximo em %s)\n",
                           inst->alerts_triggered, inst->total_alerts, al_int_hms, next_hms);
                } else {
                    printf("  • \033[1;37mQuantidade de alertas:\033[0m   \033[1;36m%d / %d\033[0m  (Ao finalizar)\n",
                           inst->alerts_triggered, inst->total_alerts);
                }
                if (inst->pause_duration_seconds > 0) {
                    if (strcmp(inst->phase, "pause") == 0) {
                        printf("  • \033[1;37mTempo total de pausas:\033[0m   \033[1;35m%s / %s\033[0m  (Pausa atual restante: \033[1;35m%s\033[0m de %s)\n",
                               pa_el_hms, pa_tot_hms, pa_rem_hms, pa_dur_hms);
                    } else {
                        printf("  • \033[1;37mTempo total de pausas:\033[0m   \033[1;33m%s / %s\033[0m  (%s após cada alerta)\n",
                               pa_el_hms, pa_tot_hms, pa_dur_hms);
                    }
                } else {
                    printf("  • \033[1;37mTempo total de pausas:\033[0m   00:00:00  (Sem pausa pós-alerta)\n");
                }
                printf("  • \033[1;37mHorário de início:\033[0m       \033[1;37m%s\033[0m\n", start_hms);
                printf("  • \033[1;37mHora do final do timer:\033[0m  \033[1;36m%s\033[0m\n", end_hms);
            } else {
                printf("  • \033[1;37mElapsed time:\033[0m            \033[1;32m%s\033[0m / %s  (Remaining: %s)\n",
                       el_hms, tot_hms, rem_hms);
                if (inst->alert_interval_seconds > 0) {
                    int next_al = inst->alert_interval_seconds - inst->current_alert_elapsed;
                    if (next_al < 0) next_al = 0;
                    char next_hms[32];
                    format_hms(next_al, next_hms, sizeof(next_hms));
                    printf("  • \033[1;37mAlerts count:\033[0m            \033[1;36m%d / %d\033[0m  (Every %s — Next in %s)\n",
                           inst->alerts_triggered, inst->total_alerts, al_int_hms, next_hms);
                } else {
                    printf("  • \033[1;37mAlerts count:\033[0m            \033[1;36m%d / %d\033[0m  (On completion)\n",
                           inst->alerts_triggered, inst->total_alerts);
                }
                if (inst->pause_duration_seconds > 0) {
                    if (strcmp(inst->phase, "pause") == 0) {
                        printf("  • \033[1;37mTotal pause time:\033[0m        \033[1;35m%s / %s\033[0m  (Current break left: \033[1;35m%s\033[0m of %s)\n",
                               pa_el_hms, pa_tot_hms, pa_rem_hms, pa_dur_hms);
                    } else {
                        printf("  • \033[1;37mTotal pause time:\033[0m        \033[1;33m%s / %s\033[0m  (%s after each alert)\n",
                               pa_el_hms, pa_tot_hms, pa_dur_hms);
                    }
                } else {
                    printf("  • \033[1;37mTotal pause time:\033[0m        00:00:00  (No post-alert pause)\n");
                }
                printf("  • \033[1;37mStart time:\033[0m              \033[1;37m%s\033[0m\n", start_hms);
                printf("  • \033[1;37mEstimated end time:\033[0m      \033[1;36m%s\033[0m\n", end_hms);
            }
        }
    } else {
        if (pt) {
            printf("\n  Nenhum timer ativo no momento.\n");
            if (has_rec && rec.total_seconds > 0 && !rec.completed) {
                char rel[32], rtot[32];
                format_hms(rec.elapsed_seconds, rel, sizeof(rel));
                format_hms(rec.total_seconds, rtot, sizeof(rtot));
                printf("  \033[1;33m↺ Último timer recuperável:\033[0m \"%s\" (%s / %s) -> use \033[1;36mqs-timer recover\033[0m\n",
                       rec.name, rel, rtot);
            }
        } else {
            printf("\n  No active timer right now.\n");
            if (has_rec && rec.total_seconds > 0 && !rec.completed) {
                char rel[32], rtot[32];
                format_hms(rec.elapsed_seconds, rel, sizeof(rel));
                format_hms(rec.total_seconds, rtot, sizeof(rtot));
                printf("  \033[1;33m↺ Recoverable timer:\033[0m \"%s\" (%s / %s) -> run \033[1;36mqs-timer recover\033[0m\n",
                       rec.name, rel, rtot);
            }
        }
    }

    if (st.sw_running || st.sw_elapsed_seconds > 0) {
        char sw_hms[32];
        format_hms(st.sw_elapsed_seconds, sw_hms, sizeof(sw_hms));
        printf("\n  \033[1;37m%s:\033[0m \033[1;36m%s\033[0m (%s)\n",
               pt ? "Cronômetro" : "Stopwatch",
               sw_hms,
               st.sw_running ? (pt ? "Rodando" : "Running") : (pt ? "Pausado" : "Paused"));
    }

    if (show_watch_footer) {
        if (pt) {
            printf("\n  \033[0;90m[Espaço/P] Pausar/Retomar  [R] Reiniciar  [S] Parar  [Q/Ctrl+C] Sair do monitor (continua em 2º plano)\033[0m\n");
        } else {
            printf("\n  \033[0;90m[Space/P] Pause/Resume  [R] Reset  [S] Stop  [Q/Ctrl+C] Detach monitor (keeps running in background)\033[0m\n");
        }
    } else {
        printf("\n");
    }
    fflush(stdout);
}

// ============================================================================
// Ações de Controle do Timer, Cronômetro e Alarmes (Com Múltiplos Timers e +1)
// ============================================================================
static int is_instance_name_taken(const TimerState *st, const char *candidate) {
    for (int i = 0; i < st->instance_count; i++) {
        if (st->instances[i].active && strcasecmp(st->instances[i].name, candidate) == 0) {
            return 1;
        }
    }
    return 0;
}

static void make_unique_instance_name(const TimerState *st, const char *raw_name, char *out, size_t out_sz) {
    char base[112];
    snprintf(base, sizeof(base), "%s", (raw_name && *raw_name) ? raw_name : "Timer");

    // Se já termina com " +<digitos>", extrai o nome base para indexar de forma limpa
    size_t len = strlen(base);
    if (len > 3) {
        size_t p = len;
        while (p > 0 && isdigit((unsigned char)base[p - 1])) {
            p--;
        }
        if (p < len && p >= 2 && base[p - 1] == '+' && base[p - 2] == ' ') {
            base[p - 2] = '\0';
        }
    }

    if (!is_instance_name_taken(st, base)) {
        snprintf(out, out_sz, "%s", base);
        return;
    }

    for (int idx = 1; idx < 1000; idx++) {
        char candidate[128];
        snprintf(candidate, sizeof(candidate), "%s +%d", base, idx);
        if (!is_instance_name_taken(st, candidate)) {
            snprintf(out, out_sz, "%s", candidate);
            return;
        }
    }
    snprintf(out, out_sz, "%s +%d", base, st->instance_count + 1);
}

static int find_instance_index(const TimerState *st, const char *target_id) {
    if (st->instance_count <= 0) return -1;
    if (!target_id || !*target_id) return 0;

    for (int i = 0; i < st->instance_count; i++) {
        if (strcmp(st->instances[i].id, target_id) == 0) {
            return i;
        }
    }
    for (int i = 0; i < st->instance_count; i++) {
        if (strcasecmp(st->instances[i].name, target_id) == 0) {
            return i;
        }
    }
    return -1;
}

static int parse_nonneg_count(const char *str, int def_val) {
    if (!str || !*str) return def_val;
    errno = 0;
    char *end = NULL;
    long v = strtol(str, &end, 10);
    if (end == str || errno == ERANGE) return def_val;
    while (*end && isspace((unsigned char)*end)) end++;
    if (*end != '\0') return def_val;
    if (v < 0) v = 0;
    if (v > 1000000) v = 1000000;
    return (int)v;
}

static void cmd_start_timer(const char *type, const char *name, int total_sec, int alert_sec, int pause_sec, int start_alerts) {
    if (total_sec <= 0) total_sec = 60;
    if (alert_sec < 0) alert_sec = 0;
    if (pause_sec < 0) pause_sec = 0;
    if (start_alerts < 0) start_alerts = 0;
    if (start_alerts > 1000000) start_alerts = 1000000;

    int lfd = acquire_state_lock();
    TimerState st;
    load_state(&st);

    long now = (long)time(NULL);
    const char *resolved_type = (type && *type) ? type : (alert_sec > 0 ? "task" : "simple");
    const char *default_name = (strcmp(resolved_type, "simple") == 0)
        ? (is_pt_br() ? "Timer Simples" : "Simple Timer")
        : (is_pt_br() ? "Timer de Tarefas" : "Task Timer");
    const char *req_name = (name && *name) ? name : default_name;

    char unique_name[128];
    make_unique_instance_name(&st, req_name, unique_name, sizeof(unique_name));

    int slot = st.instance_count;
    if (slot >= MAX_ACTIVE_TIMERS) {
        // Se atingir o limite máximo, substitui o primeiro timer já concluído (ou o último slot)
        slot = MAX_ACTIVE_TIMERS - 1;
        for (int i = 0; i < MAX_ACTIVE_TIMERS; i++) {
            if (st.instances[i].completed) {
                slot = i;
                break;
            }
        }
    } else {
        st.instance_count++;
    }

    TimerInstance *inst = &st.instances[slot];
    memset(inst, 0, sizeof(*inst));

    // Gera ID único garantindo que nunca colida com instâncias existentes
    for (int seq = slot + 1; seq < 10000; seq++) {
        char cid[64];
        snprintf(cid, sizeof(cid), "inst_%ld_%d", now, seq);
        int taken = 0;
        for (int i = 0; i < st.instance_count; i++) {
            if (i != slot && strcmp(st.instances[i].id, cid) == 0) {
                taken = 1;
                break;
            }
        }
        if (!taken) {
            snprintf(inst->id, sizeof(inst->id), "%s", cid);
            break;
        }
    }

    inst->active = 1;
    inst->running = 1;
    inst->paused = 0;
    inst->completed = 0;
    inst->recovered = 0;
    snprintf(inst->type, sizeof(inst->type), "%s", resolved_type);
    snprintf(inst->name, sizeof(inst->name), "%s", unique_name);
    snprintf(inst->phase, sizeof(inst->phase), "work");
    inst->total_seconds = total_sec;
    inst->alert_interval_seconds = alert_sec;
    inst->pause_duration_seconds = (alert_sec > 0) ? pause_sec : 0;
    inst->elapsed_seconds = 0;
    inst->alert_offset = (alert_sec > 0) ? start_alerts : 0;
    inst->alerts_triggered = inst->alert_offset;
    inst->current_alert_elapsed = 0;
    inst->current_pause_elapsed = 0;
    inst->total_pause_elapsed_seconds = 0;

    compute_instance_totals(inst);
    inst->start_epoch = now;
    recompute_instance_end_epoch(inst, now);

    st.last_tick_epoch = now;
    save_state(&st);
    release_state_lock(lfd);

    notify_or_spawn_daemon();
}

static void cmd_toggle_pause(int force_mode, const char *target_id) {
    // force_mode: 0 = toggle, 1 = pause, 2 = resume
    int lfd = acquire_state_lock();
    TimerState st;
    load_state(&st);
    int idx = find_instance_index(&st, target_id);
    if (idx >= 0) {
        TimerInstance *inst = &st.instances[idx];
        if (inst->active && !inst->completed) {
            long now = (long)time(NULL);
            if (force_mode == 1) {
                inst->paused = 1;
                inst->running = 0;
            } else if (force_mode == 2) {
                inst->paused = 0;
                inst->running = 1;
            } else {
                inst->paused = !inst->paused;
                inst->running = !inst->paused;
            }
            recompute_instance_end_epoch(inst, now);
            st.last_tick_epoch = now;
            save_state(&st);
        }
    }
    release_state_lock(lfd);
    notify_or_spawn_daemon();
}

static void cmd_reset_timer(const char *target_id) {
    int lfd = acquire_state_lock();
    TimerState st;
    load_state(&st);
    int idx = find_instance_index(&st, target_id);
    if (idx >= 0) {
        TimerInstance *inst = &st.instances[idx];
        if (inst->total_seconds > 0) {
            long now = (long)time(NULL);
            inst->active = 1;
            inst->running = 1;
            inst->paused = 0;
            inst->completed = 0;
            inst->recovered = 0;
            snprintf(inst->phase, sizeof(inst->phase), "work");
            inst->elapsed_seconds = 0;
            if (inst->alert_offset < 0) {
                inst->alert_offset = 0;
            }
            inst->alerts_triggered = inst->alert_offset;
            inst->current_alert_elapsed = 0;
            inst->current_pause_elapsed = 0;
            inst->total_pause_elapsed_seconds = 0;
            compute_instance_totals(inst);
            inst->start_epoch = now;
            recompute_instance_end_epoch(inst, now);
            st.last_tick_epoch = now;
            save_state(&st);
        }
    }
    release_state_lock(lfd);
    notify_or_spawn_daemon();
}

static void cmd_stop_timer(const char *target_id) {
    int lfd = acquire_state_lock();
    TimerState st;
    load_state(&st);

    if (target_id && strcasecmp(target_id, "all") == 0) {
        st.instance_count = 0;
    } else if (st.instance_count > 0) {
        int idx = -1;
        if (!target_id || !*target_id) {
            // Se não especificou ID, prioriza encerrar um timer recém-concluído, ou o primeiro da lista
            for (int i = 0; i < st.instance_count; i++) {
                if (st.instances[i].completed) {
                    idx = i;
                    break;
                }
            }
            if (idx < 0) idx = 0;
        } else {
            idx = find_instance_index(&st, target_id);
        }

        if (idx >= 0 && idx < st.instance_count) {
            for (int i = idx; i + 1 < st.instance_count; i++) {
                st.instances[i] = st.instances[i + 1];
            }
            st.instance_count--;
        }
    }

    sync_primary_from_instances(&st);
    write_state_to_path(&st, STATE_JSON_PATH);

    // Atualiza ou remove o snapshot de recuperação
    int has_incomplete = 0;
    for (int i = 0; i < st.instance_count; i++) {
        if (st.instances[i].active && !st.instances[i].completed && st.instances[i].total_seconds > 0) {
            has_incomplete = 1;
            break;
        }
    }
    if (has_incomplete) {
        write_state_to_path(&st, RECOVERY_JSON_PATH);
    } else {
        unlink(RECOVERY_JSON_PATH);
    }

    release_state_lock(lfd);
    notify_or_spawn_daemon();
}

static void cmd_adjust_timer(int delta_sec, const char *target_id) {
    if (delta_sec == 0) return;
    int lfd = acquire_state_lock();
    TimerState st;
    load_state(&st);
    int idx = find_instance_index(&st, target_id);
    if (idx >= 0) {
        TimerInstance *inst = &st.instances[idx];
        if (inst->active && !inst->completed) {
            long now = (long)time(NULL);
            int new_total = inst->total_seconds + delta_sec;
            int min_allowed = inst->elapsed_seconds + 10;
            if (min_allowed < 60) min_allowed = 60;
            if (new_total < min_allowed) {
                new_total = min_allowed;
            }
            if (new_total > 86400 * 7) {
                new_total = 86400 * 7;
            }
            inst->total_seconds = new_total;
            compute_instance_totals(inst);
            if (inst->alerts_triggered > inst->total_alerts) {
                inst->total_alerts = inst->alerts_triggered;
            }
            recompute_instance_end_epoch(inst, now);
            st.last_tick_epoch = now;
            // Atualiza exclusivamente o timer em andamento (timer_state.json), mantendo intocado o preset em timers.json
            save_state(&st);
        }
    }
    release_state_lock(lfd);
    notify_or_spawn_daemon();
}

static void cmd_set_alert_count(const char *value_str, const char *target_id, int is_sync) {
    if (!value_str || !*value_str) return;
    while (*value_str && isspace((unsigned char)*value_str)) value_str++;
    if (!*value_str) return;

    int is_rel = (*value_str == '+' || *value_str == '-');
    errno = 0;
    char *end = NULL;
    long parsed = strtol(value_str, &end, 10);
    if (end == value_str || errno == ERANGE) return;
    while (*end && isspace((unsigned char)*end)) end++;
    if (*end != '\0') return;
    if (parsed < -1000000) parsed = -1000000;
    if (parsed > 1000000) parsed = 1000000;

    int lfd = acquire_state_lock();
    TimerState st;
    load_state(&st);
    int idx = find_instance_index(&st, target_id);
    if (idx >= 0) {
        TimerInstance *inst = &st.instances[idx];
        if (inst->active && !inst->completed) {
            long now = (long)time(NULL);
            long long candidate = is_rel
                ? ((long long)inst->alerts_triggered + (long long)parsed)
                : (long long)parsed;
            if (candidate < 0) candidate = 0;
            if (candidate > 1000000) candidate = 1000000;
            int new_count = (int)candidate;

            if (is_sync && inst->alert_interval_seconds > 0 && inst->total_seconds > 0) {
                int interval = inst->alert_interval_seconds;
                int intervals = inst->total_seconds / interval;
                int rem = inst->total_seconds % interval;
                int max_elapsed_alerts = (rem > 0) ? intervals : (intervals > 1 ? intervals - 1 : 0);
                int sync_step = (new_count <= max_elapsed_alerts) ? new_count : max_elapsed_alerts;

                long long synced_elapsed = (long long)sync_step * (long long)interval;
                if (synced_elapsed >= inst->total_seconds && inst->total_seconds > 10) {
                    synced_elapsed = inst->total_seconds - 10;
                }
                inst->elapsed_seconds = (int)synced_elapsed;
                inst->current_alert_elapsed = 0;
                inst->current_pause_elapsed = 0;
                snprintf(inst->phase, sizeof(inst->phase), "work");
                if (inst->pause_duration_seconds > 0) {
                    long long synced_pause = (long long)sync_step * (long long)inst->pause_duration_seconds;
                    if (synced_pause > 86400LL * 7LL) synced_pause = 86400LL * 7LL;
                    inst->total_pause_elapsed_seconds = (int)synced_pause;
                }
                inst->alert_offset = new_count - sync_step;
                inst->alerts_triggered = new_count;
                compute_instance_totals(inst);
                recompute_instance_end_epoch(inst, now);
            } else {
                int diff = new_count - inst->alerts_triggered;
                inst->alert_offset += diff;
                inst->alerts_triggered = new_count;
                compute_instance_totals(inst);
            }
            st.last_tick_epoch = now;
            save_state(&st);
        }
    }
    release_state_lock(lfd);
    notify_or_spawn_daemon();
}

static int cmd_recover_timer(void) {
    int lfd = acquire_state_lock();
    TimerState cur, rec;
    load_state(&cur);
    int ok = load_state_from_path(&rec, RECOVERY_JSON_PATH);
    if (!ok || rec.instance_count <= 0) {
        release_state_lock(lfd);
        return 0;
    }

    long now = (long)time(NULL);
    for (int i = 0; i < rec.instance_count; i++) {
        TimerInstance *rinst = &rec.instances[i];
        if (!rinst->active || rinst->completed || rinst->total_seconds <= 0) continue;
        if (cur.instance_count >= MAX_ACTIVE_TIMERS) break;

        char unique_name[128];
        make_unique_instance_name(&cur, rinst->name, unique_name, sizeof(unique_name));
        TimerInstance *dst = &cur.instances[cur.instance_count++];
        *dst = *rinst;
        snprintf(dst->name, sizeof(dst->name), "%s", unique_name);
        dst->active = 1;
        dst->running = 1;
        dst->paused = 0;
        dst->completed = 0;
        dst->recovered = 1;
        if (strcmp(dst->phase, "pause") != 0) {
            snprintf(dst->phase, sizeof(dst->phase), "work");
        }
        recompute_instance_end_epoch(dst, now);
    }

    cur.last_tick_epoch = now;
    save_state(&cur);
    // Remove da fila de recuperação pois agora está em execução ativa
    unlink(RECOVERY_JSON_PATH);
    release_state_lock(lfd);
    send_recovery_notification(&cur);
    notify_or_spawn_daemon();
    return 1;
}

static void cmd_save_preset(const char *name, int total_sec, int alert_sec, int pause_sec, int alert_start) {
    if (!name || !*name || total_sec <= 0) return;
    if (alert_start < 0) alert_start = 0;
    if (alert_start > 1000000) alert_start = 1000000;
    int lfd = acquire_state_lock();
    TimersConfig cfg;
    load_timers_config(&cfg);

    const char *target_type = (alert_sec > 0) ? "task" : "simple";

    // Verifica se já existe um timer do mesmo tipo e mesmo nome para atualizar
    int idx = -1;
    for (int i = 0; i < cfg.timer_count; i++) {
        const char *existing_type = (cfg.timers[i].type[0] != '\0')
            ? cfg.timers[i].type
            : ((cfg.timers[i].alert_seconds > 0) ? "task" : "simple");
        if (strcasecmp(cfg.timers[i].name, name) == 0 && strcmp(existing_type, target_type) == 0) {
            idx = i;
            break;
        }
    }
    if (idx < 0) {
        if (cfg.timer_count >= MAX_SAVED_TIMERS) {
            release_state_lock(lfd);
            return;
        }
        idx = cfg.timer_count++;
        snprintf(cfg.timers[idx].id, sizeof(cfg.timers[idx].id), "timer_%ld_%d", (long)time(NULL), idx + 1);
    }

    snprintf(cfg.timers[idx].name, sizeof(cfg.timers[idx].name), "%s", name);
    snprintf(cfg.timers[idx].type, sizeof(cfg.timers[idx].type), (alert_sec > 0) ? "task" : "simple");
    cfg.timers[idx].total_seconds = total_sec;
    cfg.timers[idx].alert_seconds = alert_sec > 0 ? alert_sec : 0;
    cfg.timers[idx].pause_seconds = (alert_sec > 0 && pause_sec > 0) ? pause_sec : 0;
    cfg.timers[idx].alert_start = (alert_sec > 0) ? alert_start : 0;

    save_timers_config(&cfg);
    release_state_lock(lfd);
}

static void cmd_delete_preset(const char *id_or_name) {
    if (!id_or_name || !*id_or_name) return;
    int lfd = acquire_state_lock();
    TimersConfig cfg;
    load_timers_config(&cfg);

    int out_idx = 0;
    for (int i = 0; i < cfg.timer_count; i++) {
        if (strcmp(cfg.timers[i].id, id_or_name) == 0 ||
            strcasecmp(cfg.timers[i].name, id_or_name) == 0) {
            continue;
        }
        if (out_idx != i) {
            cfg.timers[out_idx] = cfg.timers[i];
        }
        out_idx++;
    }
    cfg.timer_count = out_idx;
    save_timers_config(&cfg);
    release_state_lock(lfd);
}

static int cmd_load_preset(const char *id_or_name) {
    if (!id_or_name || !*id_or_name) return 0;
    int lfd = acquire_state_lock();
    TimersConfig cfg;
    load_timers_config(&cfg);

    SavedTimer found;
    int ok = 0;
    for (int i = 0; i < cfg.timer_count; i++) {
        if (strcmp(cfg.timers[i].id, id_or_name) == 0 ||
            strcasecmp(cfg.timers[i].name, id_or_name) == 0) {
            found = cfg.timers[i];
            ok = 1;
            break;
        }
    }
    release_state_lock(lfd);

    if (!ok) return 0;
    cmd_start_timer(found.type, found.name, found.total_seconds, found.alert_seconds, found.pause_seconds, found.alert_start);
    return 1;
}

// Controle do Cronômetro (Stopwatch)
static void cmd_stopwatch(const char *action) {
    int lfd = acquire_state_lock();
    TimerState st;
    load_state(&st);
    long now = (long)time(NULL);

    if (strcmp(action, "start") == 0) {
        st.sw_running = 1;
        if (st.sw_start_epoch == 0) st.sw_start_epoch = now;
    } else if (strcmp(action, "pause") == 0) {
        st.sw_running = 0;
    } else if (strcmp(action, "toggle") == 0) {
        st.sw_running = !st.sw_running;
        if (st.sw_running && st.sw_start_epoch == 0) st.sw_start_epoch = now;
    } else if (strcmp(action, "reset") == 0) {
        st.sw_running = 0;
        st.sw_elapsed_seconds = 0;
        st.sw_start_epoch = 0;
        st.sw_lap_count = 0;
    } else if (strcmp(action, "lap") == 0) {
        if (st.sw_elapsed_seconds > 0) {
            if (st.sw_lap_count < MAX_LAPS) {
                // Insere no topo (volta mais recente primeiro)
                for (int i = st.sw_lap_count; i > 0; i--) {
                    st.sw_laps[i] = st.sw_laps[i - 1];
                }
                st.sw_laps[0] = st.sw_elapsed_seconds;
                st.sw_lap_count++;
            }
        }
    }

    write_state_to_path(&st, STATE_JSON_PATH);
    release_state_lock(lfd);
    notify_or_spawn_daemon();
}

// Controle de Alarmes em Horários Específicos
static void cmd_alarm_add(const char *time_hm, const char *name) {
    if (!time_hm || !*time_hm) return;
    int h = 0, m = 0;
    if (sscanf(time_hm, "%d:%d", &h, &m) != 2) return;
    if (h < 0 || h > 23 || m < 0 || m > 59) return;

    int lfd = acquire_state_lock();
    TimersConfig cfg;
    load_timers_config(&cfg);
    if (cfg.alarm_count < MAX_ALARMS) {
        int idx = cfg.alarm_count++;
        snprintf(cfg.alarms[idx].id, sizeof(cfg.alarms[idx].id), "alarm_%ld_%d", (long)time(NULL), idx + 1);
        snprintf(cfg.alarms[idx].time_str, sizeof(cfg.alarms[idx].time_str), "%02d:%02d", h, m);
        snprintf(cfg.alarms[idx].name, sizeof(cfg.alarms[idx].name), "%s",
                 (name && *name) ? name : (is_pt_br() ? "Alarme" : "Alarm"));
        cfg.alarms[idx].enabled = 1;
        cfg.alarms[idx].last_triggered_date[0] = '\0';
        save_timers_config(&cfg);
    }
    release_state_lock(lfd);
    notify_or_spawn_daemon();
}

static void cmd_alarm_toggle(const char *id) {
    if (!id || !*id) return;
    int lfd = acquire_state_lock();
    TimersConfig cfg;
    load_timers_config(&cfg);
    for (int i = 0; i < cfg.alarm_count; i++) {
        if (strcmp(cfg.alarms[i].id, id) == 0 || strcmp(cfg.alarms[i].time_str, id) == 0) {
            cfg.alarms[i].enabled = !cfg.alarms[i].enabled;
            cfg.alarms[i].last_triggered_date[0] = '\0';
            if (!cfg.alarms[i].enabled) {
                cfg.alarms[i].ringing = 0;
                cfg.alarms[i].ring_start_epoch = 0;
                cfg.alarms[i].snooze_until_epoch = 0;
                stop_alarm_sound_async();
            }
            break;
        }
    }
    save_timers_config(&cfg);
    release_state_lock(lfd);
    notify_or_spawn_daemon();
}

static void cmd_alarm_delete(const char *id) {
    if (!id || !*id) return;
    int lfd = acquire_state_lock();
    TimersConfig cfg;
    load_timers_config(&cfg);
    int out_idx = 0;
    for (int i = 0; i < cfg.alarm_count; i++) {
        if (strcmp(cfg.alarms[i].id, id) == 0 || strcmp(cfg.alarms[i].time_str, id) == 0) {
            if (cfg.alarms[i].ringing) {
                stop_alarm_sound_async();
            }
            continue;
        }
        if (out_idx != i) {
            cfg.alarms[out_idx] = cfg.alarms[i];
        }
        out_idx++;
    }
    cfg.alarm_count = out_idx;
    save_timers_config(&cfg);
    release_state_lock(lfd);
}

static void cmd_alarm_stop(const char *id) {
    int lfd = acquire_state_lock();
    TimersConfig cfg;
    load_timers_config(&cfg);
    int changed = 0;
    for (int i = 0; i < cfg.alarm_count; i++) {
        int match = (!id || !*id ||
                     strcmp(cfg.alarms[i].id, id) == 0 ||
                     strcmp(cfg.alarms[i].time_str, id) == 0 ||
                     strcasecmp(cfg.alarms[i].name, id) == 0);
        if (match) {
            cfg.alarms[i].ringing = 0;
            cfg.alarms[i].ring_start_epoch = 0;
            cfg.alarms[i].snooze_until_epoch = 0;
            changed = 1;
        }
    }
    if (changed) {
        save_timers_config(&cfg);
    }
    release_state_lock(lfd);
    stop_alarm_sound_async();
    notify_or_spawn_daemon();
}

static void cmd_alarm_snooze(const char *id, int snooze_sec) {
    if (snooze_sec <= 0) snooze_sec = 300; // 5 minutos padrão
    int lfd = acquire_state_lock();
    TimersConfig cfg;
    load_timers_config(&cfg);
    long now = (long)time(NULL);
    int matched = 0;
    for (int i = 0; i < cfg.alarm_count; i++) {
        int match = 0;
        if (id && *id) {
            match = (strcmp(cfg.alarms[i].id, id) == 0 ||
                     strcmp(cfg.alarms[i].time_str, id) == 0 ||
                     strcasecmp(cfg.alarms[i].name, id) == 0);
        } else {
            match = (cfg.alarms[i].ringing != 0);
        }
        if (match) {
            cfg.alarms[i].ringing = 0;
            cfg.alarms[i].ring_start_epoch = 0;
            cfg.alarms[i].snooze_until_epoch = now + snooze_sec;
            matched = 1;
        }
    }
    if (!matched && cfg.alarm_count > 0 && (!id || !*id)) {
        cfg.alarms[0].ringing = 0;
        cfg.alarms[0].ring_start_epoch = 0;
        cfg.alarms[0].snooze_until_epoch = now + snooze_sec;
        matched = 1;
    }
    if (matched) {
        save_timers_config(&cfg);
    }
    release_state_lock(lfd);
    stop_alarm_sound_async();
    notify_or_spawn_daemon();
}

// ============================================================================
// Monitor Interativo em Tempo Real no Terminal (qs-timer watch)
// ============================================================================
static void run_terminal_watch(void) {
    notify_or_spawn_daemon();

    struct termios orig_term, raw_term;
    int is_tty = isatty(STDIN_FILENO);
    if (is_tty && tcgetattr(STDIN_FILENO, &orig_term) == 0) {
        raw_term = orig_term;
        raw_term.c_lflag &= ~(ICANON | ECHO);
        raw_term.c_cc[VMIN] = 0;
        raw_term.c_cc[VTIME] = 0;
        tcsetattr(STDIN_FILENO, TCSANOW, &raw_term);
    } else {
        is_tty = 0;
    }

    signal(SIGINT, handle_sigterm);
    signal(SIGTERM, handle_sigterm);

    while (g_keep_running) {
        print_cli_status(1, 1);

        for (int i = 0; i < 10 && g_keep_running; i++) {
            if (is_tty) {
                fd_set fds;
                FD_ZERO(&fds);
                FD_SET(STDIN_FILENO, &fds);
                struct timeval tv = {0, 100000}; // 100ms
                if (select(STDIN_FILENO + 1, &fds, NULL, NULL, &tv) > 0) {
                    char ch = 0;
                    if (read(STDIN_FILENO, &ch, 1) == 1) {
                        if (ch == 'q' || ch == 'Q' || ch == 27) {
                            g_keep_running = 0;
                            break;
                        } else if (ch == ' ' || ch == 'p' || ch == 'P') {
                            cmd_toggle_pause(0, NULL);
                            break;
                        } else if (ch == 'r' || ch == 'R') {
                            cmd_reset_timer(NULL);
                            break;
                        } else if (ch == 's' || ch == 'S') {
                            cmd_stop_timer(NULL);
                            break;
                        } else if (ch == '+' || ch == '=') {
                            cmd_adjust_timer(60, NULL);
                            break;
                        } else if (ch == '-' || ch == '_') {
                            cmd_adjust_timer(-60, NULL);
                            break;
                        } else if (ch == ']') {
                            cmd_adjust_timer(3600, NULL);
                            break;
                        } else if (ch == '[') {
                            cmd_adjust_timer(-3600, NULL);
                            break;
                        }
                    }
                }
            } else {
                usleep(100000);
            }
        }
    }

    if (is_tty) {
        tcsetattr(STDIN_FILENO, TCSANOW, &orig_term);
    }
    printf("\n");
}

static void print_saved_list(void) {
    int lfd = acquire_state_lock();
    TimersConfig cfg;
    load_timers_config(&cfg);
    release_state_lock(lfd);

    int pt = is_pt_br();
    printf("\n\033[1;36m=== %s (%s) ===\033[0m\n",
           pt ? "TIMERS SALVOS EM CACHE" : "SAVED TIMERS IN CACHE",
           TIMERS_JSON_PATH);
    for (int i = 0; i < cfg.timer_count; i++) {
        const SavedTimer *t = &cfg.timers[i];
        char thms[32], ahms[32], phms[32];
        format_hms(t->total_seconds, thms, sizeof(thms));
        format_hms(t->alert_seconds, ahms, sizeof(ahms));
        format_hms(t->pause_seconds, phms, sizeof(phms));
        printf("  %d. \033[1;37m%s\033[0m [ID: \033[0;36m%s\033[0m]\n"
               "     %s: %s | %s: %s | %s: %s\n",
               i + 1, t->name, t->id,
               pt ? "Total" : "Total", thms,
               pt ? "Alerta" : "Alert", ahms,
               pt ? "Pausa" : "Pause", phms);
    }

    printf("\n\033[1;36m=== %s ===\033[0m\n", pt ? "ALARMES PROGRAMADOS" : "SCHEDULED ALARMS");
    if (cfg.alarm_count == 0) {
        printf("  (%s)\n", pt ? "Nenhum alarme cadastrado" : "No alarms configured");
    }
    for (int i = 0; i < cfg.alarm_count; i++) {
        const AlarmItem *a = &cfg.alarms[i];
        printf("  %d. \033[1;37m%s\033[0m — %s [%s] (ID: %s)\n",
               i + 1, a->time_str, a->name,
               a->enabled ? (pt ? "\033[1;32mAtivo\033[0m" : "\033[1;32mEnabled\033[0m")
                          : (pt ? "\033[0;90mInativo\033[0m" : "\033[0;90mDisabled\033[0m"),
               a->id);
    }
    printf("\n");
}

static void print_help(void) {
    int pt = is_pt_br();
    if (pt) {
        printf(
            "\033[1;36mUso do qs-timer (Terminal & Quickshell):\033[0m\n"
            "  qs-timer status                             Exibe os retornos dos timers em atividade\n"
            "  qs-timer watch                              Monitor ao vivo no terminal (1s)\n"
            "  qs-timer task <nome> <total> <alerta> [pausa] [inicio] [--save] [--watch]\n"
            "                                              Inicia Timer de Tarefas (ex: qs-timer task \"Estudo\" 1h 3m 1m)\n"
            "  qs-timer simple <nome> <total> [--watch]    Inicia Timer Simples (ex: qs-timer simple \"Café\" 10m)\n"
            "  qs-timer save <nome> <total> [alerta] [pausa] [inicio]\n"
            "                                              Salva o timer no cache JSON (%s)\n"
            "  qs-timer load <nome_ou_id> [--watch]        Carrega e inicia um timer salvo do cache JSON\n"
            "  qs-timer delete <nome_ou_id>                Remove um timer salvo do cache JSON\n"
            "  qs-timer list                               Lista os timers e alarmes salvos em JSON\n"
            "  qs-timer pause | resume | toggle [id]       Pausa ou retoma o timer ativo\n"
            "  qs-timer reset | stop [id|all]              Reinicia ou encerra o timer ativo\n"
            "  qs-timer adjust <+min|-min> [id]            Ajusta em tempo real o timer ativo\n"
            "  qs-timer set-alerts [--sync] <n|+n|-n> [id] Define ou sincroniza a contagem de alertas do timer ativo\n"
            "  qs-timer recover                            Recupera o último timer exatamente de onde parou\n"
            "  qs-timer sw-start | sw-pause | sw-toggle | sw-lap | sw-reset\n"
            "                                              Comandos do Cronômetro\n"
            "  qs-timer alarm-add <HH:MM> [nome]           Adiciona alarme em horário específico\n"
            "  qs-timer alarm-toggle <id_ou_HH:MM>         Ativa/desativa um alarme\n"
            "  qs-timer alarm-delete <id_ou_HH:MM>         Remove um alarme\n"
            "  qs-timer test-sound                         Testa o som de sino/timer de cozinha e notificação\n"
            "  qs-timer json                               Retorna estado completo em JSON (usado pela UI)\n",
            TIMERS_JSON_PATH);
    } else {
        printf(
            "\033[1;36mqs-timer Usage (Terminal & Quickshell):\033[0m\n"
            "  qs-timer status                             Show active timer metrics (elapsed, alerts, pauses, start, end)\n"
            "  qs-timer watch                              Live interactive terminal dashboard (1s)\n"
            "  qs-timer task <name> <total> <alert> [pause] [start] [--save] [--watch]\n"
            "                                              Start a Task Timer (e.g. qs-timer task \"Study\" 1h 3m 1m)\n"
            "  qs-timer simple <name> <total> [--watch]    Start a Simple Timer (e.g. qs-timer simple \"Tea\" 10m)\n"
            "  qs-timer save <name> <total> [alert] [pause] [start]\n"
            "                                              Save timer preset to JSON cache (%s)\n"
            "  qs-timer load <name_or_id> [--watch]        Load and start a saved timer from JSON cache\n"
            "  qs-timer delete <name_or_id>                Delete a saved timer preset from JSON cache\n"
            "  qs-timer list                               List saved timers and alarms from JSON\n"
            "  qs-timer pause | resume | toggle [id]       Pause or resume active timer\n"
            "  qs-timer reset | stop [id|all]              Reset or stop active timer\n"
            "  qs-timer adjust <+min|-min> [id]            Adjust running timer in real time\n"
            "  qs-timer set-alerts [--sync] <n|+n|-n> [id] Set or sync current alert count for active timer\n"
            "  qs-timer recover                            Recover last interrupted timer from where it stopped\n"
            "  qs-timer sw-start | sw-pause | sw-toggle | sw-lap | sw-reset\n"
            "                                              Stopwatch controls\n"
            "  qs-timer alarm-add <HH:MM> [name]           Add alarm at specific time\n"
            "  qs-timer alarm-toggle <id_or_HH:MM>         Enable/disable an alarm\n"
            "  qs-timer alarm-delete <id_or_HH:MM>         Delete an alarm\n"
            "  qs-timer test-sound                         Test kitchen bell sound and notification\n"
            "  qs-timer json                               Output full JSON state for Quickshell UI\n",
            TIMERS_JSON_PATH);
    }
}

int main(int argc, char **argv) {
    ensure_cache_dir();

    if (argc < 2) {
        notify_or_spawn_daemon();
        print_cli_status(0, 0);
        return 0;
    }

    const char *cmd = argv[1];

    if (strcmp(cmd, "daemon-loop") == 0) {
        return run_daemon_loop();
    }
    if (strcmp(cmd, "daemon") == 0 || strcmp(cmd, "init") == 0) {
        ensure_bell_sounds();
        notify_or_spawn_daemon();
        return 0;
    }
    if (strcmp(cmd, "json") == 0 || strcmp(cmd, "--json") == 0) {
        notify_or_spawn_daemon();
        print_full_json();
        return 0;
    }
    if (strcmp(cmd, "status") == 0) {
        notify_or_spawn_daemon();
        print_cli_status(0, 0);
        return 0;
    }
    if (strcmp(cmd, "watch") == 0 || strcmp(cmd, "-w") == 0 || strcmp(cmd, "--watch") == 0) {
        run_terminal_watch();
        return 0;
    }
    if (strcmp(cmd, "list") == 0) {
        print_saved_list();
        return 0;
    }
    if (strcmp(cmd, "help") == 0 || strcmp(cmd, "-h") == 0 || strcmp(cmd, "--help") == 0) {
        print_help();
        return 0;
    }

    // Inicia Timer de Tarefas: qs-timer task <nome> <total> <alerta> [pausa] [inicio] [--save] [--watch]
    if (strcmp(cmd, "task") == 0 || strcmp(cmd, "start") == 0 || strcmp(cmd, "start-task") == 0) {
        const char *name = "Timer de Tarefas";
        int total_s = 3600;
        int alert_s = 180;
        int pause_s = 0;
        int start_alerts = 0;
        int do_save = 0;
        int do_watch = 0;

        int pos = 0;
        for (int i = 2; i < argc; i++) {
            if (strcmp(argv[i], "--save") == 0 || strcmp(argv[i], "-s") == 0) {
                do_save = 1;
            } else if (strcmp(argv[i], "--watch") == 0 || strcmp(argv[i], "-w") == 0) {
                do_watch = 1;
            } else if (strcmp(argv[i], "--name") == 0 && i + 1 < argc) {
                name = argv[++i];
            } else if (strcmp(argv[i], "--total") == 0 && i + 1 < argc) {
                total_s = parse_duration_seconds(argv[++i]);
            } else if (strcmp(argv[i], "--alert") == 0 && i + 1 < argc) {
                alert_s = parse_duration_seconds(argv[++i]);
            } else if (strcmp(argv[i], "--pause") == 0 && i + 1 < argc) {
                pause_s = parse_duration_seconds(argv[++i]);
            } else if ((strcmp(argv[i], "--start") == 0 || strcmp(argv[i], "--alert-start") == 0) && i + 1 < argc) {
                start_alerts = parse_nonneg_count(argv[++i], 0);
            } else {
                if (pos == 0) name = argv[i];
                else if (pos == 1) total_s = parse_duration_seconds(argv[i]);
                else if (pos == 2) alert_s = parse_duration_seconds(argv[i]);
                else if (pos == 3) pause_s = parse_duration_seconds(argv[i]);
                else if (pos == 4) start_alerts = parse_nonneg_count(argv[i], 0);
                pos++;
            }
        }

        if (do_save) {
            cmd_save_preset(name, total_s, alert_s, pause_s, start_alerts);
        }
        cmd_start_timer(alert_s > 0 ? "task" : "simple", name, total_s, alert_s, pause_s, start_alerts);
        if (do_watch) {
            run_terminal_watch();
        } else if (isatty(STDOUT_FILENO)) {
            print_cli_status(0, 0);
        }
        return 0;
    }

    // Inicia Timer Simples: qs-timer simple [nome] <total> [--watch]
    if (strcmp(cmd, "simple") == 0) {
        const char *name = is_pt_br() ? "Timer Simples" : "Simple Timer";
        int total_s = 600;
        int do_watch = 0;

        int pos = 0;
        const char *arg1 = NULL;
        const char *arg2 = NULL;
        for (int i = 2; i < argc; i++) {
            if (strcmp(argv[i], "--watch") == 0 || strcmp(argv[i], "-w") == 0) {
                do_watch = 1;
            } else if (pos == 0) {
                arg1 = argv[i];
                pos++;
            } else if (pos == 1) {
                arg2 = argv[i];
                pos++;
            }
        }
        if (pos == 1 && arg1) {
            total_s = parse_duration_seconds(arg1);
        } else if (pos >= 2 && arg1 && arg2) {
            name = arg1;
            total_s = parse_duration_seconds(arg2);
        }
        cmd_start_timer("simple", name, total_s, 0, 0, 0);
        if (do_watch) {
            run_terminal_watch();
        } else if (isatty(STDOUT_FILENO)) {
            print_cli_status(0, 0);
        }
        return 0;
    }

    // Salvar timer em cache JSON: qs-timer save <nome> <total> [alerta] [pausa] [inicio]
    if (strcmp(cmd, "save") == 0) {
        if (argc < 4) {
            print_help();
            return 1;
        }
        const char *name = argv[2];
        int total_s = parse_duration_seconds(argv[3]);
        int alert_s = (argc > 4) ? parse_duration_seconds(argv[4]) : 0;
        int pause_s = (argc > 5) ? parse_duration_seconds(argv[5]) : 0;
        int alert_start = (argc > 6) ? parse_nonneg_count(argv[6], 0) : 0;
        cmd_save_preset(name, total_s, alert_s, pause_s, alert_start);
        if (isatty(STDOUT_FILENO)) {
            print_saved_list();
        }
        return 0;
    }

    if (strcmp(cmd, "delete") == 0 && argc >= 3) {
        cmd_delete_preset(argv[2]);
        return 0;
    }

    if (strcmp(cmd, "load") == 0 && argc >= 3) {
        int do_watch = (argc >= 4 && (strcmp(argv[3], "--watch") == 0 || strcmp(argv[3], "-w") == 0));
        if (cmd_load_preset(argv[2])) {
            if (do_watch) run_terminal_watch();
            else if (isatty(STDOUT_FILENO)) print_cli_status(0, 0);
            return 0;
        }
        fprintf(stderr, "Timer '%s' not found in %s\n", argv[2], TIMERS_JSON_PATH);
        return 1;
    }

    if (strcmp(cmd, "pause") == 0) {
        cmd_toggle_pause(1, (argc >= 3) ? argv[2] : NULL);
        if (isatty(STDOUT_FILENO)) print_cli_status(0, 0);
        return 0;
    }
    if (strcmp(cmd, "resume") == 0) {
        cmd_toggle_pause(2, (argc >= 3) ? argv[2] : NULL);
        if (isatty(STDOUT_FILENO)) print_cli_status(0, 0);
        return 0;
    }
    if (strcmp(cmd, "toggle") == 0) {
        cmd_toggle_pause(0, (argc >= 3) ? argv[2] : NULL);
        if (isatty(STDOUT_FILENO)) print_cli_status(0, 0);
        return 0;
    }
    if (strcmp(cmd, "reset") == 0) {
        cmd_reset_timer((argc >= 3) ? argv[2] : NULL);
        if (isatty(STDOUT_FILENO)) print_cli_status(0, 0);
        return 0;
    }
    if (strcmp(cmd, "stop") == 0) {
        cmd_stop_timer((argc >= 3) ? argv[2] : NULL);
        if (isatty(STDOUT_FILENO)) print_cli_status(0, 0);
        return 0;
    }
    if (strcmp(cmd, "adjust") == 0 && argc >= 3) {
        int delta_s = parse_signed_delta_seconds(argv[2]);
        cmd_adjust_timer(delta_s, (argc >= 4) ? argv[3] : NULL);
        if (isatty(STDOUT_FILENO)) print_cli_status(0, 0);
        return 0;
    }
    if (strcmp(cmd, "set-alerts") == 0 && argc >= 3) {
        int is_sync = 0;
        const char *val_arg = NULL;
        const char *id_arg = NULL;
        for (int i = 2; i < argc; i++) {
            if (strcmp(argv[i], "--sync") == 0) {
                is_sync = 1;
            } else if (!val_arg) {
                val_arg = argv[i];
            } else if (!id_arg) {
                id_arg = argv[i];
            }
        }
        if (val_arg) {
            cmd_set_alert_count(val_arg, id_arg, is_sync);
        }
        if (isatty(STDOUT_FILENO)) print_cli_status(0, 0);
        return 0;
    }
    if (strcmp(cmd, "recover") == 0) {
        cmd_recover_timer();
        if (isatty(STDOUT_FILENO)) print_cli_status(0, 0);
        return 0;
    }

    // Comandos do Cronômetro
    if (strcmp(cmd, "sw-start") == 0) { cmd_stopwatch("start"); return 0; }
    if (strcmp(cmd, "sw-pause") == 0) { cmd_stopwatch("pause"); return 0; }
    if (strcmp(cmd, "sw-toggle") == 0) { cmd_stopwatch("toggle"); return 0; }
    if (strcmp(cmd, "sw-reset") == 0) { cmd_stopwatch("reset"); return 0; }
    if (strcmp(cmd, "sw-lap") == 0) { cmd_stopwatch("lap"); return 0; }

    // Comandos de Alarme
    if (strcmp(cmd, "alarm-add") == 0 && argc >= 3) {
        const char *al_name = (argc >= 4) ? argv[3] : "";
        cmd_alarm_add(argv[2], al_name);
        return 0;
    }
    if (strcmp(cmd, "alarm-toggle") == 0 && argc >= 3) {
        cmd_alarm_toggle(argv[2]);
        return 0;
    }
    if (strcmp(cmd, "alarm-delete") == 0 && argc >= 3) {
        cmd_alarm_delete(argv[2]);
        return 0;
    }
    if (strcmp(cmd, "alarm-stop") == 0) {
        cmd_alarm_stop((argc >= 3) ? argv[2] : NULL);
        return 0;
    }
    if (strcmp(cmd, "alarm-snooze") == 0) {
        const char *aid = (argc >= 3) ? argv[2] : NULL;
        int s_sec = (argc >= 4) ? parse_duration_seconds(argv[3]) : 300;
        cmd_alarm_snooze(aid, s_sec);
        return 0;
    }

    // Teste de som de sino / timer de cozinha
    if (strcmp(cmd, "test-sound") == 0) {
        ensure_bell_sounds();
        play_sound_async(BELL_WAV_PATH);
        TimerState dummy;
        memset(&dummy, 0, sizeof(dummy));
        snprintf(dummy.name, sizeof(dummy.name), is_pt_br() ? "Teste de Sino (Timer)" : "Kitchen Bell Test");
        dummy.total_seconds = 3600;
        dummy.elapsed_seconds = 180;
        dummy.alert_interval_seconds = 180;
        dummy.pause_duration_seconds = 60;
        dummy.alerts_triggered = 1;
        dummy.total_alerts = 20;
        dummy.total_pause_elapsed_seconds = 60;
        dummy.total_pause_planned_seconds = 1200;
        dummy.start_epoch = (long)time(NULL) - 180;
        dummy.end_epoch = dummy.start_epoch + 3600 + 1200;
        send_timer_notification(&dummy, 0, 0);
        return 0;
    }

    print_help();
    return 0;
}
