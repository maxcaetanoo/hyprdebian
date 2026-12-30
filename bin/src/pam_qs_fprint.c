// pam_qs_fprint.so — Senha OU digital em paralelo para prompts de terminal (sudo, su, login...)
//
// Exibe um único prompt e escuta simultaneamente o teclado (/dev/tty, eco desligado) e o
// leitor biométrico (net.reactivated.Fprint via sd-bus) no mesmo laço poll(). O que chegar
// primeiro vence:
//   - Digital reconhecida      -> PAM_SUCCESS
//   - Senha digitada + Enter   -> grava PAM_AUTHTOK e retorna PAM_AUTHINFO_UNAVAIL para a
//                                 pilha validar com "pam_unix.so use_first_pass"
//   - Sem terminal, sem leitor, sem digitais cadastradas ou leitor ocupado -> PAM_IGNORE
//     (a pilha original segue intacta: pam_fprintd sequencial + pam_unix)
//   - Ctrl+C / Ctrl+D / tempo esgotado -> PAM_AUTH_ERR
//
// Argumentos do módulo: max-tries=N (1..10, padrão 3) e timeout=S (10..3600, padrão 300).

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <pwd.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#include <security/pam_ext.h>
#include <security/pam_modules.h>
#include <systemd/sd-bus.h>

#define QS_PAM_EXPORT __attribute__((visibility("default")))

#define FPRINT_SERVICE    "net.reactivated.Fprint"
#define FPRINT_MANAGER    "/net/reactivated/Fprint/Manager"
#define FPRINT_MANAGER_IF "net.reactivated.Fprint.Manager"
#define FPRINT_DEVICE_IF  "net.reactivated.Fprint.Device"

#define PASSWORD_MAX        512
#define MESSAGE_MAX         256
#define PROMPT_MAX          256
#define STALE_RESULT_MS     220
#define MAX_STALE_RESETS    2
#define RETRY_PAUSE_MS      320
#define POLL_SLICE_MS       250

typedef struct {
    int max_tries;
    int timeout_sec;
    int is_socket_cancel;
    int is_sddm;
} ModuleOptions;

typedef struct {
    int is_done;
    int has_retry_hint;
    char result[64];
} VerifyState;

typedef struct {
    sd_bus *bus;
    sd_bus_slot *status_slot;
    char dev_path[256];
    int is_claimed;
    int is_verifying;
    int is_active;
    int tries;
    int stale_resets;
    int64_t started_ms;
    VerifyState state;
} FingerprintSession;

typedef struct {
    int fd;
    int has_saved_termios;
    struct termios saved_termios;
} TerminalSession;

typedef struct {
    const char *prompt_fmt;
    const char *no_match;
    const char *retry;
    const char *matched;
    const char *exhausted;
    const char *rearmed;
    const char *sensor_error;
    const char *timed_out;
} Messages;

static const Messages MESSAGES_EN = {
    .prompt_fmt = "[%s] Password or fingerprint for %s: ",
    .no_match = "Fingerprint not recognized, try again (%d/%d).",
    .retry = "Swipe your finger again.",
    .matched = "Fingerprint recognized.",
    .exhausted = "Fingerprint attempts exhausted. Type your password (empty Enter retries the fingerprint).",
    .rearmed = "Fingerprint reader listening again.",
    .sensor_error = "Fingerprint reader unavailable. Type your password.",
    .timed_out = "Authentication timed out."
};

static const Messages MESSAGES_PT = {
    .prompt_fmt = "[%s] Senha ou digital para %s: ",
    .no_match = "Digital n\u00e3o reconhecida, tente novamente (%d/%d).",
    .retry = "Tente novamente com a digital.",
    .matched = "Digital reconhecida.",
    .exhausted = "Tentativas de digital esgotadas. Digite sua senha (Enter vazio reativa a digital).",
    .rearmed = "Leitor de digital ouvindo novamente.",
    .sensor_error = "Leitor de digital indispon\u00edvel. Digite sua senha.",
    .timed_out = "Tempo de autentica\u00e7\u00e3o esgotado."
};

static volatile sig_atomic_t g_pending_signal = 0;

static void handle_interrupt_signal(int signo) {
    g_pending_signal = signo;
}

static int64_t monotonic_ms(void) {
    struct timespec ts = {0};
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
    return (int64_t)ts.tv_sec * 1000 + (int64_t)(ts.tv_nsec / 1000000L);
}

static int parse_bounded_int(const char *text, int min_value, int max_value, int fallback) {
    if (!text || !text[0]) return fallback;
    errno = 0;
    char *end = NULL;
    long value = strtol(text, &end, 10);
    if (end == text || errno == ERANGE || *end != '\0') return fallback;
    if (value < min_value || value > max_value) return fallback;
    return (int)value;
}

static ModuleOptions parse_module_options(int argc, const char **argv) {
    ModuleOptions opts = { .max_tries = 3, .timeout_sec = 300, .is_socket_cancel = 0, .is_sddm = 0 };
    for (int i = 0; i < argc; i++) {
        if (!argv || !argv[i]) continue;
        if (strncmp(argv[i], "max-tries=", 10) == 0) {
            opts.max_tries = parse_bounded_int(argv[i] + 10, 1, 10, opts.max_tries);
        } else if (strncmp(argv[i], "timeout=", 8) == 0) {
            opts.timeout_sec = parse_bounded_int(argv[i] + 8, 10, 3600, opts.timeout_sec);
        } else if (strcmp(argv[i], "socket-cancel") == 0) {
            opts.is_socket_cancel = 1;
        } else if (strcmp(argv[i], "sddm") == 0) {
            opts.is_sddm = 1;
        }
    }
    return opts;
}

// Idioma: preferência do ecossistema (~/.cache/quickshell/locale do usuário alvo) e, na falta, o ambiente
static const Messages *resolve_messages(const char *username) {
    struct passwd *pw = username ? getpwnam(username) : NULL;
    if (pw && pw->pw_dir && pw->pw_dir[0]) {
        char path[PATH_MAX] = {0};
        int n = snprintf(path, sizeof(path), "%.3800s/.cache/quickshell/locale", pw->pw_dir);
        if (n > 0 && (size_t)n < sizeof(path)) {
            FILE *f = fopen(path, "re");
            if (f) {
                char loc[16] = {0};
                char *line = fgets(loc, sizeof(loc), f);
                fclose(f);
                if (line) return (strncmp(loc, "pt", 2) == 0) ? &MESSAGES_PT : &MESSAGES_EN;
            }
        }
    }
    const char *vars[] = { "LC_ALL", "LC_MESSAGES", "LANG" };
    for (size_t i = 0; i < sizeof(vars) / sizeof(vars[0]); i++) {
        const char *val = getenv(vars[i]);
        if (val && val[0]) return (strncmp(val, "pt", 2) == 0) ? &MESSAGES_PT : &MESSAGES_EN;
    }
    return &MESSAGES_EN;
}

static void write_all(int fd, const char *text) {
    if (fd < 0 || !text) return;
    size_t len = strlen(text);
    while (len > 0) {
        ssize_t w = write(fd, text, len);
        if (w < 0) {
            if (errno == EINTR) continue;
            return;
        }
        text += w;
        len -= (size_t)w;
    }
}

// Mostra uma mensagem na linha do prompt e reimprime o prompt logo abaixo
static void show_status_line(int fd, const char *message, const char *prompt) {
    if (fd < 0 || !message) return;
    char line[MESSAGE_MAX + PROMPT_MAX + 16] = {0};
    int n = snprintf(line, sizeof(line), "\r\033[K%.250s\n%.250s", message, prompt ? prompt : "");
    if (n < 0) return;
    write_all(fd, line);
}

static int terminal_open(TerminalSession *term) {
    if (!term) return -1;
    memset(term, 0, sizeof(*term));
    term->fd = -1;
    if (!isatty(STDIN_FILENO)) return -1;
    term->fd = open("/dev/tty", O_RDWR | O_NOCTTY | O_CLOEXEC);
    if (term->fd < 0) return -1;
    if (tcgetattr(term->fd, &term->saved_termios) != 0) {
        close(term->fd);
        term->fd = -1;
        return -1;
    }
    term->has_saved_termios = 1;
    return 0;
}

static int terminal_disable_echo(TerminalSession *term) {
    if (!term || term->fd < 0 || !term->has_saved_termios) return -1;
    struct termios silent = term->saved_termios;
    silent.c_lflag &= (tcflag_t)~(ECHO | ECHOE | ECHOK | ECHONL);
    silent.c_lflag |= ICANON | ISIG;
    return tcsetattr(term->fd, TCSAFLUSH, &silent);
}

static void terminal_close(TerminalSession *term) {
    if (!term) return;
    if (term->fd >= 0) {
        if (term->has_saved_termios) (void)tcsetattr(term->fd, TCSAFLUSH, &term->saved_termios);
        close(term->fd);
    }
    term->fd = -1;
    term->has_saved_termios = 0;
}

static int on_verify_status(sd_bus_message *m, void *userdata, sd_bus_error *ret_error) {
    (void)ret_error;
    FingerprintSession *fp = userdata;
    if (!m || !fp) return 0;
    const char *result = NULL;
    int done = 0;
    if (sd_bus_message_read(m, "sb", &result, &done) < 0 || !result) return 0;
    if (!done) {
        if ((monotonic_ms() - fp->started_ms) >= STALE_RESULT_MS) {
            fp->state.has_retry_hint = 1;
        }
        return 0;
    }
    snprintf(fp->state.result, sizeof(fp->state.result), "%.63s", result);
    fp->state.is_done = 1;
    return 0;
}

static int fingerprint_call(FingerprintSession *fp, const char *method, const char *types, const char *arg) {
    if (!fp || !fp->bus || !fp->dev_path[0] || !method) return -1;
    sd_bus_error err = SD_BUS_ERROR_NULL;
    int r = (types && arg)
        ? sd_bus_call_method(fp->bus, FPRINT_SERVICE, fp->dev_path, FPRINT_DEVICE_IF, method, &err, NULL, types, arg)
        : sd_bus_call_method(fp->bus, FPRINT_SERVICE, fp->dev_path, FPRINT_DEVICE_IF, method, &err, NULL, "");
    sd_bus_error_free(&err);
    return r < 0 ? -1 : 0;
}

static int fingerprint_has_enrolled(FingerprintSession *fp, const char *username) {
    sd_bus_message *reply = NULL;
    sd_bus_error err = SD_BUS_ERROR_NULL;
    int count = 0;
    int r = sd_bus_call_method(fp->bus, FPRINT_SERVICE, fp->dev_path, FPRINT_DEVICE_IF,
                               "ListEnrolledFingers", &err, &reply, "s", username);
    if (r >= 0 && reply && sd_bus_message_enter_container(reply, 'a', "s") >= 0) {
        const char *finger = NULL;
        while (sd_bus_message_read(reply, "s", &finger) > 0) {
            if (finger && finger[0]) count++;
        }
        (void)sd_bus_message_exit_container(reply);
    }
    if (reply) sd_bus_message_unref(reply);
    sd_bus_error_free(&err);
    return count > 0;
}

static int fingerprint_start_attempt(FingerprintSession *fp) {
    memset(&fp->state, 0, sizeof(fp->state));
    fp->started_ms = monotonic_ms();
    if (fingerprint_call(fp, "VerifyStart", "s", "any") < 0) return -1;
    fp->is_verifying = 1;
    return 0;
}

static void fingerprint_stop_attempt(FingerprintSession *fp) {
    if (!fp || !fp->is_verifying) return;
    (void)fingerprint_call(fp, "VerifyStop", NULL, NULL);
    fp->is_verifying = 0;
}

static int fingerprint_open(FingerprintSession *fp, const char *username) {
    memset(fp, 0, sizeof(*fp));
    sd_bus_message *reply = NULL;
    sd_bus_error err = SD_BUS_ERROR_NULL;
    int rc = -1;

    if (sd_bus_open_system(&fp->bus) < 0 || !fp->bus) goto cleanup;
    if (sd_bus_call_method(fp->bus, FPRINT_SERVICE, FPRINT_MANAGER, FPRINT_MANAGER_IF,
                           "GetDefaultDevice", &err, &reply, "") < 0) goto cleanup;

    const char *path = NULL;
    if (sd_bus_message_read(reply, "o", &path) < 0 || !path || !path[0]) goto cleanup;
    snprintf(fp->dev_path, sizeof(fp->dev_path), "%.250s", path);

    if (!fingerprint_has_enrolled(fp, username)) goto cleanup;
    if (sd_bus_match_signal(fp->bus, &fp->status_slot, FPRINT_SERVICE, fp->dev_path, FPRINT_DEVICE_IF,
                            "VerifyStatus", on_verify_status, fp) < 0) goto cleanup;
    if (fingerprint_call(fp, "Claim", "s", username) < 0) goto cleanup;
    fp->is_claimed = 1;
    if (fingerprint_start_attempt(fp) < 0) goto cleanup;
    fp->is_active = 1;
    rc = 0;

cleanup:
    if (reply) sd_bus_message_unref(reply);
    sd_bus_error_free(&err);
    return rc;
}

static void fingerprint_close(FingerprintSession *fp) {
    if (!fp) return;
    fingerprint_stop_attempt(fp);
    if (fp->is_claimed) (void)fingerprint_call(fp, "Release", NULL, NULL);
    fp->is_claimed = 0;
    if (fp->status_slot) fp->status_slot = sd_bus_slot_unref(fp->status_slot);
    if (fp->bus) fp->bus = sd_bus_flush_close_unref(fp->bus);
    fp->is_active = 0;
}

typedef enum {
    FP_EVENT_NONE = 0,
    FP_EVENT_MATCH,
    FP_EVENT_RETRY,
    FP_EVENT_EXHAUSTED,
    FP_EVENT_ERROR
} FingerprintEvent;

// Processa um resultado final do leitor e decide o próximo passo
static FingerprintEvent fingerprint_handle_result(FingerprintSession *fp, int max_tries) {
    if (!fp->state.is_done) return FP_EVENT_NONE;
    fp->is_verifying = 0;

    if (strcmp(fp->state.result, "verify-match") == 0) return FP_EVENT_MATCH;

    if (strcmp(fp->state.result, "verify-no-match") != 0) {
        fp->is_active = 0;
        return FP_EVENT_ERROR;
    }

    // Resultado instantâneo logo após o início = leitura residual do sensor; não conta como tentativa
    int is_stale = (monotonic_ms() - fp->started_ms) < STALE_RESULT_MS && fp->stale_resets < MAX_STALE_RESETS;
    if (is_stale) {
        fp->stale_resets++;
        return fingerprint_start_attempt(fp) == 0 ? FP_EVENT_NONE : FP_EVENT_ERROR;
    }
    fp->stale_resets = 0;
    fp->tries++;
    if (fp->tries >= max_tries) {
        fp->is_active = 0;
        return FP_EVENT_EXHAUSTED;
    }
    struct timespec pause = { 0, (long)RETRY_PAUSE_MS * 1000000L };
    nanosleep(&pause, NULL);
    if (fingerprint_start_attempt(fp) < 0) {
        fp->is_active = 0;
        return FP_EVENT_ERROR;
    }
    return FP_EVENT_RETRY;
}

static int compute_poll_timeout(FingerprintSession *fp, int64_t deadline_ms) {
    int64_t remaining = deadline_ms - monotonic_ms();
    int timeout = POLL_SLICE_MS;
    if (remaining < timeout) timeout = remaining > 0 ? (int)remaining : 0;
    uint64_t usec = 0;
    if (fp->is_active && fp->bus && sd_bus_get_timeout(fp->bus, &usec) >= 0 && usec != UINT64_MAX) {
        uint64_t now_usec = (uint64_t)monotonic_ms() * 1000ULL;
        uint64_t wait_ms = usec > now_usec ? (usec - now_usec) / 1000ULL : 0;
        if (wait_ms < (uint64_t)timeout) timeout = (int)wait_ms;
    }
    return timeout;
}

typedef enum {
    LINE_PENDING = 0,
    LINE_COMPLETE,
    LINE_EOF,
    LINE_ERROR
} LineStatus;

// Lê bytes do terminal (modo canônico) acumulando até a quebra de linha
static LineStatus read_password_chunk(int fd, char *buf, size_t cap, size_t *len) {
    if (!buf || !len || cap == 0 || *len >= cap) return LINE_ERROR;
    ssize_t r = read(fd, buf + *len, cap - 1 - *len);
    if (r < 0) return (errno == EINTR || errno == EAGAIN) ? LINE_PENDING : LINE_ERROR;
    if (r == 0) return LINE_EOF;
    *len += (size_t)r;
    buf[*len] = '\0';
    char *newline = memchr(buf, '\n', *len);
    if (newline) {
        *newline = '\0';
        *len = (size_t)(newline - buf);
        return LINE_COMPLETE;
    }
    return (*len >= cap - 1) ? LINE_COMPLETE : LINE_PENDING;
}

typedef struct {
    struct sigaction old_int;
    struct sigaction old_quit;
    struct sigaction old_term;
    struct sigaction old_hup;
    struct sigaction old_tstp;
} SavedSignals;

static void install_interrupt_handlers(SavedSignals *saved) {
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_interrupt_signal;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = 0;
    g_pending_signal = 0;
    (void)sigaction(SIGINT, &sa, &saved->old_int);
    (void)sigaction(SIGQUIT, &sa, &saved->old_quit);
    (void)sigaction(SIGTERM, &sa, &saved->old_term);
    (void)sigaction(SIGHUP, &sa, &saved->old_hup);
    (void)sigaction(SIGTSTP, &sa, &saved->old_tstp);
}

static void restore_interrupt_handlers(const SavedSignals *saved) {
    (void)sigaction(SIGINT, &saved->old_int, NULL);
    (void)sigaction(SIGQUIT, &saved->old_quit, NULL);
    (void)sigaction(SIGTERM, &saved->old_term, NULL);
    (void)sigaction(SIGHUP, &saved->old_hup, NULL);
    (void)sigaction(SIGTSTP, &saved->old_tstp, NULL);
}

static int build_prompt(pam_handle_t *pamh, const Messages *msg, const char *username, char *prompt, size_t cap) {
    const void *service_item = NULL;
    const char *service = "auth";
    if (pam_get_item(pamh, PAM_SERVICE, &service_item) == PAM_SUCCESS && service_item) {
        service = (const char *)service_item;
    }
    int n = snprintf(prompt, cap, msg->prompt_fmt, service, username);
    return (n < 0 || (size_t)n >= cap) ? -1 : 0;
}

static int is_socket_peer_closed(int fd, short revents) {
    if (revents & (POLLERR | POLLHUP | POLLRDHUP | POLLNVAL)) return 1;
    if (revents & POLLIN) {
        char probe = 0;
        ssize_t r = recv(fd, &probe, 1, MSG_PEEK | MSG_DONTWAIT);
        if (r == 0) return 1;
        if (r < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) return 1;
    }
    return 0;
}

// Modo não-interativo dedicado ao SDDM: descarta leituras residuais no boot e exibe
// confirmação biométrica verde antes de devolver PAM_SUCCESS ao greeter.
static int run_sddm_auth(pam_handle_t *pamh, const char *username,
                         const ModuleOptions *opts, const Messages *msg) {
    FingerprintSession fp;
    memset(&fp, 0, sizeof(fp));
    if (isatty(STDIN_FILENO)) return PAM_IGNORE;
    if (fingerprint_open(&fp, username) < 0) {
        fingerprint_close(&fp);
        (void)pam_info(pamh, "%s", msg->sensor_error);
        return PAM_AUTH_ERR;
    }

    int64_t deadline_ms = monotonic_ms() + (int64_t)opts->timeout_sec * 1000;
    int rc = PAM_AUTH_ERR;

    for (;;) {
        if (monotonic_ms() >= deadline_ms) {
            (void)pam_info(pamh, "%s", msg->timed_out);
            break;
        }

        struct pollfd pfd;
        memset(&pfd, 0, sizeof(pfd));
        nfds_t nfds = 0;
        if (fp.is_active && fp.bus) {
            int bus_fd = sd_bus_get_fd(fp.bus);
            int bus_events = sd_bus_get_events(fp.bus);
            if (bus_fd >= 0) {
                pfd.fd = bus_fd;
                pfd.events = (short)(bus_events > 0 ? bus_events : POLLIN);
                nfds = 1;
            }
        }

        int pr = poll(nfds > 0 ? &pfd : NULL, nfds, compute_poll_timeout(&fp, deadline_ms));
        if (pr < 0 && errno != EINTR) break;

        if (!fp.is_active || !fp.bus) break;
        while (sd_bus_process(fp.bus, NULL) > 0) {
            if (fp.state.is_done) break;
        }

        if (fp.state.has_retry_hint && !fp.state.is_done) {
            fp.state.has_retry_hint = 0;
            (void)pam_info(pamh, "%s", msg->retry);
            deadline_ms = monotonic_ms() + (int64_t)opts->timeout_sec * 1000;
        }

        char line[MESSAGE_MAX] = {0};
        FingerprintEvent ev = fingerprint_handle_result(&fp, opts->max_tries);
        if (ev == FP_EVENT_MATCH) {
            fingerprint_close(&fp);
            (void)pam_info(pamh, "%s", msg->matched);
            struct timespec confirm_delay = { 0, 900L * 1000000L };
            nanosleep(&confirm_delay, NULL);
            return PAM_SUCCESS;
        } else if (ev == FP_EVENT_RETRY) {
            snprintf(line, sizeof(line), msg->no_match, fp.tries, opts->max_tries);
            (void)pam_info(pamh, "%s", line);
            deadline_ms = monotonic_ms() + (int64_t)opts->timeout_sec * 1000;
        } else if (ev == FP_EVENT_EXHAUSTED) {
            (void)pam_info(pamh, "%s", msg->exhausted);
            break;
        } else if (ev == FP_EVENT_ERROR) {
            (void)pam_info(pamh, "%s", msg->sensor_error);
            break;
        }
    }

    fingerprint_close(&fp);
    return rc;
}

// Modo não-interativo cancelável por fechamento de socket (ex.: polkit-agent-helper-1)
static int run_socket_cancel_auth(pam_handle_t *pamh, const char *username,
                                  const ModuleOptions *opts, const Messages *msg) {
    FingerprintSession fp;
    memset(&fp, 0, sizeof(fp));
    if (isatty(STDIN_FILENO)) return PAM_IGNORE;
    if (fingerprint_open(&fp, username) < 0) {
        fingerprint_close(&fp);
        return PAM_IGNORE;
    }

    (void)pam_info(pamh, "%s", msg->rearmed);
    int64_t deadline_ms = monotonic_ms() + (int64_t)opts->timeout_sec * 1000;
    int rc = PAM_AUTH_ERR;

    for (;;) {
        if (monotonic_ms() >= deadline_ms) {
            (void)pam_error(pamh, "%s", msg->timed_out);
            break;
        }

        struct pollfd pfds[2];
        memset(pfds, 0, sizeof(pfds));
        pfds[0].fd = STDIN_FILENO;
        pfds[0].events = POLLIN | POLLHUP | POLLERR | POLLRDHUP;
        nfds_t nfds = 1;
        if (fp.is_active && fp.bus) {
            int bus_fd = sd_bus_get_fd(fp.bus);
            int bus_events = sd_bus_get_events(fp.bus);
            if (bus_fd >= 0) {
                pfds[1].fd = bus_fd;
                pfds[1].events = (short)(bus_events > 0 ? bus_events : POLLIN);
                nfds = 2;
            }
        }

        int pr = poll(pfds, nfds, compute_poll_timeout(&fp, deadline_ms));
        if (pr < 0 && errno != EINTR) break;

        if (pr > 0 && is_socket_peer_closed(STDIN_FILENO, pfds[0].revents)) {
            (void)pam_fail_delay(pamh, 0);
            break;
        }

        if (!fp.is_active || !fp.bus) continue;
        while (sd_bus_process(fp.bus, NULL) > 0) {
            if (fp.state.is_done) break;
        }

        char line[MESSAGE_MAX] = {0};
        FingerprintEvent ev = fingerprint_handle_result(&fp, opts->max_tries);
        if (ev == FP_EVENT_MATCH) {
            rc = PAM_SUCCESS;
            break;
        } else if (ev == FP_EVENT_RETRY) {
            snprintf(line, sizeof(line), msg->no_match, fp.tries, opts->max_tries);
            (void)pam_info(pamh, "%s", line);
        } else if (ev == FP_EVENT_EXHAUSTED) {
            (void)pam_error(pamh, "%s", msg->exhausted);
            break;
        } else if (ev == FP_EVENT_ERROR) {
            (void)pam_error(pamh, "%s", msg->sensor_error);
            break;
        }
    }

    fingerprint_close(&fp);
    return rc;
}

QS_PAM_EXPORT int pam_sm_authenticate(pam_handle_t *pamh, int flags, int argc, const char **argv) {
    (void)flags;
    const char *username = NULL;
    const void *existing_token = NULL;
    TerminalSession term;
    FingerprintSession fp;
    SavedSignals saved_signals;
    char prompt[PROMPT_MAX] = {0};
    char password[PASSWORD_MAX] = {0};
    size_t password_len = 0;
    int has_signals = 0;
    int rc = PAM_IGNORE;

    memset(&term, 0, sizeof(term));
    memset(&fp, 0, sizeof(fp));
    memset(&saved_signals, 0, sizeof(saved_signals));
    term.fd = -1;

    if (!pamh) return PAM_IGNORE;
    if (pam_get_user(pamh, &username, NULL) != PAM_SUCCESS || !username || !username[0]) return PAM_IGNORE;
    if (pam_get_item(pamh, PAM_AUTHTOK, &existing_token) == PAM_SUCCESS && existing_token
        && ((const char *)existing_token)[0] != '\0') {
        return PAM_IGNORE;
    }

    ModuleOptions opts = parse_module_options(argc, argv);
    const Messages *msg = resolve_messages(username);

    if (opts.is_sddm) {
        return run_sddm_auth(pamh, username, &opts, msg);
    }

    if (opts.is_socket_cancel) {
        return run_socket_cancel_auth(pamh, username, &opts, msg);
    }

    if (terminal_open(&term) < 0) goto cleanup;
    if (build_prompt(pamh, msg, username, prompt, sizeof(prompt)) < 0) goto cleanup;
    if (fingerprint_open(&fp, username) < 0) goto cleanup;
    if (terminal_disable_echo(&term) < 0) goto cleanup;

    install_interrupt_handlers(&saved_signals);
    has_signals = 1;
    write_all(term.fd, prompt);

    int64_t deadline_ms = monotonic_ms() + (int64_t)opts.timeout_sec * 1000;
    rc = PAM_AUTH_ERR;

    for (;;) {
        if (g_pending_signal) goto cleanup;
        if (monotonic_ms() >= deadline_ms) {
            show_status_line(term.fd, msg->timed_out, "");
            goto cleanup;
        }

        struct pollfd pfds[2];
        memset(pfds, 0, sizeof(pfds));
        nfds_t nfds = 1;
        pfds[0].fd = term.fd;
        pfds[0].events = POLLIN;
        if (fp.is_active && fp.bus) {
            int bus_fd = sd_bus_get_fd(fp.bus);
            int bus_events = sd_bus_get_events(fp.bus);
            if (bus_fd >= 0) {
                pfds[1].fd = bus_fd;
                pfds[1].events = (short)(bus_events > 0 ? bus_events : POLLIN);
                nfds = 2;
            }
        }

        int pr = poll(pfds, nfds, compute_poll_timeout(&fp, deadline_ms));
        if (pr < 0 && errno != EINTR) goto cleanup;

        if (pr > 0 && (pfds[0].revents & (POLLIN | POLLHUP | POLLERR))) {
            LineStatus ls = read_password_chunk(term.fd, password, sizeof(password), &password_len);
            if (ls == LINE_EOF || ls == LINE_ERROR) goto cleanup;
            if (ls == LINE_COMPLETE) {
                if (password_len == 0) {
                    if (!fp.is_active && fp.bus && fp.is_claimed && fingerprint_start_attempt(&fp) == 0) {
                        fp.is_active = 1;
                        fp.tries = 0;
                        show_status_line(term.fd, msg->rearmed, prompt);
                    } else {
                        write_all(term.fd, "\r\033[K");
                        write_all(term.fd, prompt);
                    }
                    continue;
                }
                write_all(term.fd, "\n");
                rc = (pam_set_item(pamh, PAM_AUTHTOK, password) == PAM_SUCCESS) ? PAM_AUTHINFO_UNAVAIL : PAM_AUTH_ERR;
                goto cleanup;
            }
        }

        if (!fp.is_active || !fp.bus) continue;
        while (sd_bus_process(fp.bus, NULL) > 0) {
            if (fp.state.is_done) break;
        }

        char line[MESSAGE_MAX] = {0};
        switch (fingerprint_handle_result(&fp, opts.max_tries)) {
            case FP_EVENT_MATCH:
                write_all(term.fd, "\n");
                rc = PAM_SUCCESS;
                goto cleanup;
            case FP_EVENT_RETRY:
                snprintf(line, sizeof(line), msg->no_match, fp.tries, opts.max_tries);
                show_status_line(term.fd, line, prompt);
                break;
            case FP_EVENT_EXHAUSTED:
                show_status_line(term.fd, msg->exhausted, prompt);
                break;
            case FP_EVENT_ERROR:
                show_status_line(term.fd, msg->sensor_error, prompt);
                break;
            case FP_EVENT_NONE:
            default:
                break;
        }
    }

cleanup:
    explicit_bzero(password, sizeof(password));
    password_len = 0;
    fingerprint_close(&fp);
    terminal_close(&term);
    if (has_signals) {
        int pending = (int)g_pending_signal;
        restore_interrupt_handlers(&saved_signals);
        g_pending_signal = 0;
        // Reencaminha Ctrl+C / Ctrl+Z ao comportamento original do processo (ex.: sudo aborta)
        if (pending) {
            write_all(STDERR_FILENO, "\n");
            (void)raise(pending);
            rc = PAM_AUTH_ERR;
        }
    }
    return rc;
}

QS_PAM_EXPORT int pam_sm_setcred(pam_handle_t *pamh, int flags, int argc, const char **argv) {
    (void)pamh;
    (void)flags;
    (void)argc;
    (void)argv;
    return PAM_SUCCESS;
}
