// qs-polkit.c — Agente de Autenticação Polkit nativo do Quickshell
// Registra-se no org.freedesktop.PolicyKit1.Authority e conversa com /run/polkit/agent-helper.socket.
// No modo dual-mode (/etc/pam.d/polkit-1 com sddm-empty-authtok + pam_qs_fprint.so socket-cancel),
// aceita digital OU senha simultaneamente com cancelamento instantâneo do leitor ao digitar/cancelar.

#define _GNU_SOURCE
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pwd.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <systemd/sd-bus.h>
#include <systemd/sd-login.h>
#include <time.h>
#include <unistd.h>

#define POLKIT_SERVICE        "org.freedesktop.PolicyKit1"
#define POLKIT_AUTH_PATH      "/org/freedesktop/PolicyKit1/Authority"
#define POLKIT_AUTH_IFACE     "org.freedesktop.PolicyKit1.Authority"
#define POLKIT_AGENT_PATH     "/org/quickshell/PolkitAgent"
#define POLKIT_AGENT_IFACE    "org.freedesktop.PolicyKit1.AuthenticationAgent"
#define HELPER_SOCKET_PATH    "/run/polkit/agent-helper.socket"
#define POLKIT_PAM_PATH       "/etc/pam.d/polkit-1"

#define LINE_BUF_MAX 4096
#define PW_MAX       512

typedef struct {
    int fd;
    char rx_buf[LINE_BUF_MAX];
    size_t rx_len;
    int sent_prompt_reply;
} HelperConn;

typedef struct {
    sd_bus *bus;
    sd_bus_slot *vtable_slot;
    char session_id[128];
    int is_registered;

    int is_active;
    int is_dual_mode;
    sd_bus_message *pending_call;
    char cookie[256];
    char user[128];
    char action_id[256];
    char message[512];
    char icon_name[128];

    HelperConn fp_conn;
    HelperConn pw_conn;
    int fp_match_pending;
    int64_t fp_match_deadline_ms;
    int has_pending_pw;
    char pending_pw[PW_MAX];

    char stdin_buf[LINE_BUF_MAX];
    size_t stdin_len;
} AgentState;

static int64_t monotonic_ms(void) {
    struct timespec ts = {0};
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
    return (int64_t)ts.tv_sec * 1000 + (int64_t)(ts.tv_nsec / 1000000L);
}

static volatile sig_atomic_t g_stop = 0;

static void handle_sig(int sig) {
    (void)sig;
    g_stop = 1;
}

static void print_json_str(const char *s) {
    putchar('"');
    if (s) {
        for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
            unsigned char c = *p;
            if (c == '"') fputs("\\\"", stdout);
            else if (c == '\\') fputs("\\\\", stdout);
            else if (c == '\b') fputs("\\b", stdout);
            else if (c == '\f') fputs("\\f", stdout);
            else if (c == '\n') fputs("\\n", stdout);
            else if (c == '\r') fputs("\\r", stdout);
            else if (c == '\t') fputs("\\t", stdout);
            else if (c < 0x20) fprintf(stdout, "\\u%04x", c);
            else putchar(c);
        }
    }
    putchar('"');
}

static int write_all_fd(int fd, const char *data, size_t len) {
    if (fd < 0 || !data) return -1;
    while (len > 0) {
        ssize_t w = send(fd, data, len, MSG_NOSIGNAL);
        if (w < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        data += w;
        len -= (size_t)w;
    }
    return 0;
}

static void conn_reset(HelperConn *c) {
    if (!c) return;
    if (c->fd >= 0) {
        shutdown(c->fd, SHUT_RDWR);
        close(c->fd);
    }
    c->fd = -1;
    memset(c->rx_buf, 0, sizeof(c->rx_buf));
    c->rx_len = 0;
    c->sent_prompt_reply = 0;
}

static void clear_active_request(AgentState *st) {
    conn_reset(&st->fp_conn);
    conn_reset(&st->pw_conn);
    explicit_bzero(st->pending_pw, sizeof(st->pending_pw));
    st->has_pending_pw = 0;
    if (st->pending_call) {
        sd_bus_message_unref(st->pending_call);
        st->pending_call = NULL;
    }
    st->is_active = 0;
    st->is_dual_mode = 0;
    st->fp_match_pending = 0;
    st->fp_match_deadline_ms = 0;
    st->cookie[0] = '\0';
    st->user[0] = '\0';
    st->action_id[0] = '\0';
    st->message[0] = '\0';
    st->icon_name[0] = '\0';
}

static int detect_dual_polkit_pam(void) {
    if (access("/usr/lib/sddm/sddm-empty-authtok", X_OK) != 0) return 0;
    FILE *f = fopen(POLKIT_PAM_PATH, "re");
    if (!f) return 0;
    char line[512] = {0};
    int has_helper = 0;
    int has_fprint = 0;
    while (fgets(line, sizeof(line), f)) {
        if (line[0] == '#') continue;
        if (strstr(line, "sddm-empty-authtok")) has_helper = 1;
        if (strstr(line, "pam_qs_fprint.so") && strstr(line, "socket-cancel")) has_fprint = 1;
    }
    fclose(f);
    return has_helper && has_fprint;
}

static int conn_open_helper(HelperConn *c, const char *user, const char *cookie) {
    if (!c || !user || !user[0] || !cookie || !cookie[0]) return -1;
    conn_reset(c);

    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if (fd < 0) return -1;

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", HELPER_SOCKET_PATH);

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0 && errno != EINPROGRESS) {
        close(fd);
        return -1;
    }

    char init_msg[512] = {0};
    int n = snprintf(init_msg, sizeof(init_msg), "%.120s\n%.250s\n", user, cookie);
    if (n <= 0 || (size_t)n >= sizeof(init_msg) || write_all_fd(fd, init_msg, (size_t)n) < 0) {
        close(fd);
        return -1;
    }

    c->fd = fd;
    return 0;
}

static void finish_request_reply(AgentState *st, int ok, const char *cancel_err) {
    if (!st->is_active) return;
    if (st->pending_call) {
        if (ok) {
            (void)sd_bus_reply_method_return(st->pending_call, "");
        } else {
            (void)sd_bus_reply_method_errorf(st->pending_call,
                                             "org.freedesktop.PolicyKit1.Error.Cancelled",
                                             "%s", cancel_err ? cancel_err : "Authentication cancelled");
        }
    }
    printf("{\"type\":\"done\",\"cookie\":");
    print_json_str(st->cookie);
    printf(",\"ok\":%s}\n", ok ? "true" : "false");
    fflush(stdout);
    clear_active_request(st);
}

static void emit_simple_event(const char *type, const char *cookie, const char *text, int retry) {
    printf("{\"type\":");
    print_json_str(type);
    printf(",\"cookie\":");
    print_json_str(cookie);
    if (text) {
        printf(",\"text\":");
        print_json_str(text);
    }
    if (retry >= 0) {
        printf(",\"retry\":%s", retry ? "true" : "false");
    }
    printf("}\n");
    fflush(stdout);
}

static void send_helper_line(HelperConn *c, const char *secret) {
    if (!c || c->fd < 0) return;
    char out[PW_MAX + 2] = {0};
    int n = snprintf(out, sizeof(out), "%s\n", secret ? secret : "");
    if (n > 0 && (size_t)n < sizeof(out)) {
        (void)write_all_fd(c->fd, out, (size_t)n);
    }
    explicit_bzero(out, sizeof(out));
    c->sent_prompt_reply = 1;
}

static void handle_helper_line(AgentState *st, int is_fp, const char *line) {
    if (!st->is_active || !line) return;
    HelperConn *c = is_fp ? &st->fp_conn : &st->pw_conn;

    if (strcmp(line, "SUCCESS") == 0) {
        if (is_fp && !st->fp_match_pending) {
            conn_reset(&st->fp_conn);
            conn_reset(&st->pw_conn);
            explicit_bzero(st->pending_pw, sizeof(st->pending_pw));
            st->has_pending_pw = 0;
            st->fp_match_pending = 1;
            st->fp_match_deadline_ms = monotonic_ms() + 1600;
            emit_simple_event("fp_match", st->cookie, "fingerprint_matched", -1);
            return;
        }
        finish_request_reply(st, 1, NULL);
        return;
    }

    if (strcmp(line, "FAILURE") == 0) {
        conn_reset(c);
        if (is_fp) {
            emit_simple_event("fp_stopped", st->cookie, "fingerprint_stopped", -1);
        } else {
            emit_simple_event("error", st->cookie, "Authentication failed", 1);
            if (st->is_dual_mode && st->fp_conn.fd < 0) {
                (void)conn_open_helper(&st->fp_conn, st->user, st->cookie);
            }
        }
        return;
    }

    if (strncmp(line, "PAM_PROMPT_ECHO_OFF", 19) == 0) {
        const char *msg = line + 19;
        while (*msg == ' ') msg++;
        if (is_fp) {
            send_helper_line(c, "");
        } else if (st->has_pending_pw) {
            send_helper_line(c, st->pending_pw);
            explicit_bzero(st->pending_pw, sizeof(st->pending_pw));
            st->has_pending_pw = 0;
        } else {
            emit_simple_event("prompt", st->cookie, msg, -1);
        }
        return;
    }

    if (strncmp(line, "PAM_PROMPT_ECHO_ON", 18) == 0) {
        const char *msg = line + 18;
        while (*msg == ' ') msg++;
        if (!is_fp) emit_simple_event("prompt_echo", st->cookie, msg, -1);
        return;
    }

    if (strncmp(line, "PAM_TEXT_INFO", 13) == 0) {
        const char *msg = line + 13;
        while (*msg == ' ') msg++;
        if (*msg) {
            if (is_fp && (strstr(msg, "not recognized") != NULL || strstr(msg, "não reconhecida") != NULL)) {
                emit_simple_event("fp_retry", st->cookie, msg, -1);
            } else {
                emit_simple_event("info", st->cookie, msg, -1);
            }
        }
        return;
    }

    if (strncmp(line, "PAM_ERROR_MSG", 13) == 0) {
        const char *msg = line + 13;
        while (*msg == ' ') msg++;
        if (*msg) {
            if (is_fp) emit_simple_event("fp_error", st->cookie, msg, -1);
            else emit_simple_event("error", st->cookie, msg, 1);
        }
    }
}

static void pump_helper_conn(AgentState *st, int is_fp) {
    HelperConn *c = is_fp ? &st->fp_conn : &st->pw_conn;
    if (c->fd < 0) return;

    for (;;) {
        if (c->rx_len >= sizeof(c->rx_buf) - 1) {
            c->rx_len = 0;
        }
        ssize_t r = recv(c->fd, c->rx_buf + c->rx_len, sizeof(c->rx_buf) - 1 - c->rx_len, 0);
        if (r < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK) break;
            if (errno == EINTR) continue;
            conn_reset(c);
            break;
        }
        if (r == 0) {
            int was_active = st->is_active;
            conn_reset(c);
            if (was_active) {
                if (is_fp) emit_simple_event("fp_stopped", st->cookie, "fingerprint_stopped", -1);
                else emit_simple_event("error", st->cookie, "Authentication helper closed", 1);
            }
            break;
        }
        c->rx_len += (size_t)r;
        c->rx_buf[c->rx_len] = '\0';

        char *start = c->rx_buf;
        char *nl = NULL;
        while (st->is_active && (nl = memchr(start, '\n', (size_t)(c->rx_buf + c->rx_len - start))) != NULL) {
            *nl = '\0';
            handle_helper_line(st, is_fp, start);
            start = nl + 1;
        }
        if (!st->is_active || c->fd < 0) break;
        size_t rem = (size_t)(c->rx_buf + c->rx_len - start);
        if (rem > 0 && start != c->rx_buf) memmove(c->rx_buf, start, rem);
        c->rx_len = rem;
        c->rx_buf[c->rx_len] = '\0';
    }
}

// Decodificador mínimo e seguro para strings JSON vindas do Quickshell
static int json_extract_string(const char *json, const char *key, char *out, size_t cap) {
    if (!json || !key || !out || cap == 0) return -1;
    out[0] = '\0';
    char pat[64] = {0};
    int pn = snprintf(pat, sizeof(pat), "\"%s\"", key);
    if (pn <= 0 || (size_t)pn >= sizeof(pat)) return -1;

    const char *p = strstr(json, pat);
    if (!p) return -1;
    p += pn;
    while (*p && isspace((unsigned char)*p)) p++;
    if (*p != ':') return -1;
    p++;
    while (*p && isspace((unsigned char)*p)) p++;
    if (*p != '"') return -1;
    p++;

    size_t idx = 0;
    while (*p && *p != '"') {
        if (*p == '\\' && p[1]) {
            p++;
            char ch = *p;
            if (ch == 'n') ch = '\n';
            else if (ch == 'r') ch = '\r';
            else if (ch == 't') ch = '\t';
            else if (ch == 'b') ch = '\b';
            else if (ch == 'f') ch = '\f';
            if (idx + 1 < cap) out[idx++] = ch;
            p++;
        } else {
            if (idx + 1 < cap) out[idx++] = *p;
            p++;
        }
    }
    out[idx] = '\0';
    return (*p == '"') ? 0 : -1;
}

static void handle_stdin_command(AgentState *st, const char *line) {
    if (!line || !line[0]) return;
    char cmd[32] = {0};
    char cookie[256] = {0};
    if (json_extract_string(line, "cmd", cmd, sizeof(cmd)) < 0) return;
    (void)json_extract_string(line, "cookie", cookie, sizeof(cookie));

    if (!st->is_active || (cookie[0] && strcmp(cookie, st->cookie) != 0)) return;

    if (strcmp(cmd, "finish_fp") == 0) {
        if (st->fp_match_pending) {
            finish_request_reply(st, 1, NULL);
        }
        return;
    }

    if (st->fp_match_pending) return;

    if (strcmp(cmd, "cancel") == 0) {
        finish_request_reply(st, 0, "Authentication cancelled by user");
        return;
    }

    if (strcmp(cmd, "retry_fp") == 0) {
        if (st->is_dual_mode && st->fp_conn.fd < 0) {
            (void)conn_open_helper(&st->fp_conn, st->user, st->cookie);
        }
        return;
    }

    if (strcmp(cmd, "submit") == 0) {
        char pw[PW_MAX] = {0};
        if (json_extract_string(line, "password", pw, sizeof(pw)) < 0) return;

        if (pw[0] == '\0' && st->is_dual_mode) {
            if (st->fp_conn.fd < 0) {
                (void)conn_open_helper(&st->fp_conn, st->user, st->cookie);
            }
            explicit_bzero(pw, sizeof(pw));
            return;
        }

        if (st->is_dual_mode) {
            // Cancela a escuta biométrica imediatamente ao submeter senha
            conn_reset(&st->fp_conn);
            explicit_bzero(st->pending_pw, sizeof(st->pending_pw));
            snprintf(st->pending_pw, sizeof(st->pending_pw), "%s", pw);
            st->has_pending_pw = 1;
            if (conn_open_helper(&st->pw_conn, st->user, st->cookie) < 0) {
                explicit_bzero(st->pending_pw, sizeof(st->pending_pw));
                st->has_pending_pw = 0;
                emit_simple_event("error", st->cookie, "Helper socket unavailable", 1);
            }
        } else if (st->pw_conn.fd >= 0 && !st->pw_conn.sent_prompt_reply) {
            send_helper_line(&st->pw_conn, pw);
        } else {
            explicit_bzero(st->pending_pw, sizeof(st->pending_pw));
            snprintf(st->pending_pw, sizeof(st->pending_pw), "%s", pw);
            st->has_pending_pw = 1;
            if (conn_open_helper(&st->pw_conn, st->user, st->cookie) < 0) {
                explicit_bzero(st->pending_pw, sizeof(st->pending_pw));
                st->has_pending_pw = 0;
                emit_simple_event("error", st->cookie, "Helper socket unavailable", 1);
            }
        }
        explicit_bzero(pw, sizeof(pw));
    }
}

static int resolve_identity_user(sd_bus_message *m, char out_user[128]) {
    uid_t self_uid = getuid();
    int found_self = 0;
    int has_first = 0;
    char first_user[128] = {0};

    if (sd_bus_message_enter_container(m, 'a', "(sa{sv})") < 0) return -1;
    while (sd_bus_message_enter_container(m, 'r', "sa{sv}") > 0) {
        const char *kind = NULL;
        if (sd_bus_message_read_basic(m, 's', &kind) < 0) break;
        if (sd_bus_message_enter_container(m, 'a', "{sv}") >= 0) {
            while (sd_bus_message_enter_container(m, 'e', "sv") > 0) {
                const char *key = NULL;
                if (sd_bus_message_read_basic(m, 's', &key) >= 0 && key) {
                    if (kind && strcmp(kind, "unix-user") == 0 && strcmp(key, "uid") == 0) {
                        uint32_t uid = 0;
                        if (sd_bus_message_enter_container(m, 'v', "u") >= 0) {
                            if (sd_bus_message_read_basic(m, 'u', &uid) >= 0) {
                                struct passwd *pw = getpwuid((uid_t)uid);
                                if (pw && pw->pw_name && pw->pw_name[0]) {
                                    if (uid == self_uid) {
                                        snprintf(out_user, 128, "%.120s", pw->pw_name);
                                        found_self = 1;
                                    } else if (!has_first) {
                                        snprintf(first_user, sizeof(first_user), "%.120s", pw->pw_name);
                                        has_first = 1;
                                    }
                                }
                            }
                            (void)sd_bus_message_exit_container(m);
                        }
                    } else {
                        (void)sd_bus_message_skip(m, "v");
                    }
                } else {
                    (void)sd_bus_message_skip(m, "v");
                }
                (void)sd_bus_message_exit_container(m);
            }
            (void)sd_bus_message_exit_container(m);
        }
        (void)sd_bus_message_exit_container(m);
    }
    (void)sd_bus_message_exit_container(m);

    if (found_self) return 0;
    if (has_first) {
        snprintf(out_user, 128, "%.120s", first_user);
        return 0;
    }
    struct passwd *pw = getpwuid(self_uid);
    snprintf(out_user, 128, "%.120s", (pw && pw->pw_name) ? pw->pw_name : "root");
    return 0;
}

static int on_begin_authentication(sd_bus_message *m, void *userdata, sd_bus_error *ret_error) {
    (void)ret_error;
    AgentState *st = userdata;
    const char *action_id = NULL;
    const char *message = NULL;
    const char *icon_name = NULL;
    const char *cookie = NULL;
    char user[128] = {0};

    if (sd_bus_message_read_basic(m, 's', &action_id) < 0) return -EINVAL;
    if (sd_bus_message_read_basic(m, 's', &message) < 0) return -EINVAL;
    if (sd_bus_message_read_basic(m, 's', &icon_name) < 0) return -EINVAL;
    if (sd_bus_message_skip(m, "a{ss}") < 0) return -EINVAL;
    if (sd_bus_message_read_basic(m, 's', &cookie) < 0) return -EINVAL;
    if (resolve_identity_user(m, user) < 0) return -EINVAL;

    if (st->is_active) {
        finish_request_reply(st, 0, "Superseded by newer authentication request");
    }

    st->is_active = 1;
    st->is_dual_mode = detect_dual_polkit_pam();
    st->pending_call = sd_bus_message_ref(m);
    snprintf(st->cookie, sizeof(st->cookie), "%.250s", cookie ? cookie : "");
    snprintf(st->user, sizeof(st->user), "%.120s", user);
    snprintf(st->action_id, sizeof(st->action_id), "%.250s", action_id ? action_id : "");
    snprintf(st->message, sizeof(st->message), "%.500s", message ? message : "");
    snprintf(st->icon_name, sizeof(st->icon_name), "%.120s", icon_name ? icon_name : "");

    printf("{\"type\":\"begin\",\"cookie\":");
    print_json_str(st->cookie);
    printf(",\"actionId\":");
    print_json_str(st->action_id);
    printf(",\"message\":");
    print_json_str(st->message);
    printf(",\"iconName\":");
    print_json_str(st->icon_name);
    printf(",\"user\":");
    print_json_str(st->user);
    printf(",\"dualMode\":%s}\n", st->is_dual_mode ? "true" : "false");
    fflush(stdout);

    if (st->is_dual_mode) {
        (void)conn_open_helper(&st->fp_conn, st->user, st->cookie);
    } else {
        (void)conn_open_helper(&st->pw_conn, st->user, st->cookie);
    }
    return 1;
}

static int on_cancel_authentication(sd_bus_message *m, void *userdata, sd_bus_error *ret_error) {
    (void)ret_error;
    AgentState *st = userdata;
    const char *cookie = NULL;
    if (sd_bus_message_read_basic(m, 's', &cookie) < 0) return -EINVAL;
    if (st->is_active && cookie && strcmp(cookie, st->cookie) == 0) {
        finish_request_reply(st, 0, "Authentication cancelled");
    }
    return sd_bus_reply_method_return(m, "");
}

static const sd_bus_vtable agent_vtable[] = {
    SD_BUS_VTABLE_START(0),
    SD_BUS_METHOD("BeginAuthentication", "sssa{ss}sa(sa{sv})", "", on_begin_authentication, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("CancelAuthentication", "s", "", on_cancel_authentication, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_VTABLE_END
};

static int resolve_current_session(char out[128]) {
    out[0] = '\0';
    char *sid = NULL;
    if (sd_pid_get_session(getpid(), &sid) >= 0 && sid && sid[0]) {
        snprintf(out, 128, "%.120s", sid);
        free(sid);
        return 0;
    }
    free(sid);
    sid = NULL;
    if (sd_uid_get_display(getuid(), &sid) >= 0 && sid && sid[0]) {
        snprintf(out, 128, "%.120s", sid);
        free(sid);
        return 0;
    }
    free(sid);
    const char *env_sid = getenv("XDG_SESSION_ID");
    if (env_sid && env_sid[0]) {
        snprintf(out, 128, "%.120s", env_sid);
        return 0;
    }
    return -1;
}

static int call_register_agent(sd_bus *bus, const char *session_id, const char *method) {
    sd_bus_message *m = NULL;
    sd_bus_error err = SD_BUS_ERROR_NULL;
    const char *loc = getenv("LANG");
    if (!loc || !loc[0]) loc = "en_US.UTF-8";

    int is_reg = (strcmp(method, "RegisterAuthenticationAgent") == 0);
    int r = sd_bus_message_new_method_call(bus, &m,
                                          POLKIT_SERVICE, POLKIT_AUTH_PATH, POLKIT_AUTH_IFACE,
                                          method);
    if (r < 0) goto cleanup;

    if (sd_bus_message_open_container(m, 'r', "sa{sv}") < 0) { r = -1; goto cleanup; }
    if (sd_bus_message_append_basic(m, 's', "unix-session") < 0) { r = -1; goto cleanup; }
    if (sd_bus_message_open_container(m, 'a', "{sv}") < 0) { r = -1; goto cleanup; }
    if (sd_bus_message_open_container(m, 'e', "sv") < 0) { r = -1; goto cleanup; }
    if (sd_bus_message_append_basic(m, 's', "session-id") < 0) { r = -1; goto cleanup; }
    if (sd_bus_message_open_container(m, 'v', "s") < 0) { r = -1; goto cleanup; }
    if (sd_bus_message_append_basic(m, 's', session_id) < 0) { r = -1; goto cleanup; }
    if (sd_bus_message_close_container(m) < 0) { r = -1; goto cleanup; }
    if (sd_bus_message_close_container(m) < 0) { r = -1; goto cleanup; }
    if (sd_bus_message_close_container(m) < 0) { r = -1; goto cleanup; }
    if (sd_bus_message_close_container(m) < 0) { r = -1; goto cleanup; }

    if (is_reg && sd_bus_message_append_basic(m, 's', loc) < 0) { r = -1; goto cleanup; }
    if (sd_bus_message_append_basic(m, 's', POLKIT_AGENT_PATH) < 0) { r = -1; goto cleanup; }

    r = sd_bus_call(bus, m, 10000000ULL, &err, NULL);
    if (r < 0 && is_reg) {
        fprintf(stderr, "qs-polkit: %s failed: %s\n", method, err.message ? err.message : strerror(-r));
    }

cleanup:
    sd_bus_error_free(&err);
    if (m) sd_bus_message_unref(m);
    return r;
}

int main(void) {
    AgentState st;
    memset(&st, 0, sizeof(st));
    st.fp_conn.fd = -1;
    st.pw_conn.fd = -1;

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_sig;
    sigemptyset(&sa.sa_mask);
    (void)sigaction(SIGINT, &sa, NULL);
    (void)sigaction(SIGTERM, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    if (resolve_current_session(st.session_id) < 0) {
        printf("{\"type\":\"error\",\"text\":\"No active login session\"}\n");
        return 1;
    }

    if (sd_bus_open_system(&st.bus) < 0 || !st.bus) {
        printf("{\"type\":\"error\",\"text\":\"System D-Bus unavailable\"}\n");
        return 1;
    }

    if (sd_bus_add_object_vtable(st.bus, &st.vtable_slot,
                                 POLKIT_AGENT_PATH, POLKIT_AGENT_IFACE,
                                 agent_vtable, &st) < 0) {
        printf("{\"type\":\"error\",\"text\":\"Failed to export Polkit agent vtable\"}\n");
        sd_bus_flush_close_unref(st.bus);
        return 1;
    }

    // Caso polkit-kde esteja encerrando durante reload, aguarda até 2.5s pelo registro exclusivo
    for (int attempt = 0; attempt < 10 && !g_stop; attempt++) {
        if (call_register_agent(st.bus, st.session_id, "RegisterAuthenticationAgent") >= 0) {
            st.is_registered = 1;
            break;
        }
        struct timespec ts = { 0, 250L * 1000000L };
        nanosleep(&ts, NULL);
    }

    if (!st.is_registered) {
        printf("{\"type\":\"busy\",\"text\":\"Another Polkit agent is registered\"}\n");
        fflush(stdout);
        sd_bus_slot_unref(st.vtable_slot);
        sd_bus_flush_close_unref(st.bus);
        return 2;
    }

    printf("{\"type\":\"ready\",\"dualMode\":%s,\"session\":", detect_dual_polkit_pam() ? "true" : "false");
    print_json_str(st.session_id);
    printf("}\n");
    fflush(stdout);

    int stdin_flags = fcntl(STDIN_FILENO, F_GETFL, 0);
    if (stdin_flags >= 0) (void)fcntl(STDIN_FILENO, F_SETFL, stdin_flags | O_NONBLOCK);

    while (!g_stop) {
        while (sd_bus_process(st.bus, NULL) > 0) {}

        struct pollfd pfds[4];
        memset(pfds, 0, sizeof(pfds));
        pfds[0].fd = sd_bus_get_fd(st.bus);
        int bev = sd_bus_get_events(st.bus);
        pfds[0].events = (short)(bev > 0 ? bev : POLLIN);

        pfds[1].fd = STDIN_FILENO;
        pfds[1].events = POLLIN | POLLHUP;

        nfds_t nfds = 2;
        int fp_idx = -1;
        int pw_idx = -1;
        if (st.fp_conn.fd >= 0) {
            fp_idx = (int)nfds;
            pfds[nfds].fd = st.fp_conn.fd;
            pfds[nfds].events = POLLIN | POLLHUP | POLLERR;
            nfds++;
        }
        if (st.pw_conn.fd >= 0) {
            pw_idx = (int)nfds;
            pfds[nfds].fd = st.pw_conn.fd;
            pfds[nfds].events = POLLIN | POLLHUP | POLLERR;
            nfds++;
        }

        int timeout_ms = 500;
        if (st.is_active && st.fp_match_pending) {
            int64_t rem_ms = st.fp_match_deadline_ms - monotonic_ms();
            if (rem_ms <= 0) {
                finish_request_reply(&st, 1, NULL);
                continue;
            }
            if (rem_ms < timeout_ms) timeout_ms = (int)rem_ms;
        }
        uint64_t usec = 0;
        if (sd_bus_get_timeout(st.bus, &usec) >= 0 && usec != UINT64_MAX) {
            uint64_t now_usec = 0;
            struct timespec ts = {0};
            if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) {
                now_usec = (uint64_t)ts.tv_sec * 1000000ULL + (uint64_t)(ts.tv_nsec / 1000ULL);
            }
            uint64_t wait_ms = usec > now_usec ? (usec - now_usec) / 1000ULL : 0;
            if (wait_ms < (uint64_t)timeout_ms) timeout_ms = (int)wait_ms;
        }

        int pr = poll(pfds, nfds, timeout_ms);
        if (pr < 0) {
            if (errno == EINTR) continue;
            break;
        }

        if (fp_idx >= 0 && pfds[fp_idx].revents) pump_helper_conn(&st, 1);
        if (pw_idx >= 0 && pfds[pw_idx].revents) pump_helper_conn(&st, 0);

        if (pfds[1].revents) {
            int eof = 0;
            for (;;) {
                if (st.stdin_len >= sizeof(st.stdin_buf) - 1) st.stdin_len = 0;
                ssize_t r = read(STDIN_FILENO, st.stdin_buf + st.stdin_len, sizeof(st.stdin_buf) - 1 - st.stdin_len);
                if (r < 0) {
                    if (errno == EAGAIN || errno == EWOULDBLOCK) break;
                    if (errno == EINTR) continue;
                    eof = 1;
                    break;
                }
                if (r == 0) {
                    eof = 1;
                    break;
                }
                st.stdin_len += (size_t)r;
                st.stdin_buf[st.stdin_len] = '\0';

                char *start = st.stdin_buf;
                char *nl = NULL;
                while ((nl = memchr(start, '\n', (size_t)(st.stdin_buf + st.stdin_len - start))) != NULL) {
                    *nl = '\0';
                    handle_stdin_command(&st, start);
                    start = nl + 1;
                }
                size_t rem = (size_t)(st.stdin_buf + st.stdin_len - start);
                if (rem > 0 && start != st.stdin_buf) memmove(st.stdin_buf, start, rem);
                st.stdin_len = rem;
                st.stdin_buf[st.stdin_len] = '\0';
            }
            if (eof) break;
        }
    }

    if (st.is_active) finish_request_reply(&st, 0, "Agent terminating");
    if (st.is_registered) (void)call_register_agent(st.bus, st.session_id, "UnregisterAuthenticationAgent");
    sd_bus_slot_unref(st.vtable_slot);
    sd_bus_flush_close_unref(st.bus);
    return 0;
}
