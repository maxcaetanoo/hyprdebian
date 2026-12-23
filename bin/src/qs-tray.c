/*
 * qs-tray.c
 *
 * Servidor Daemon de Bandeja do Sistema (StatusNotifierWatcher) nativo em C.
 * Atua como uma bandeja persistente e invisível de backend garantindo que:
 * 1. O serviço org.kde.StatusNotifierWatcher permaneça vivo no DBus 24/7.
 * 2. Ao reiniciar ou matar o Quickshell (SUPER + R), o Spotify e demais apps
 *    NUNCA percam seu registro de bandeja nem sejam encerrados.
 * 3. O Spotify utilize sua minimização nativa para a bandeja (sem workspaces especiais).
 * 4. Ao fechar o Spotify pelo Hyprland (SUPER + Q), ele vá nativamente para a bandeja.
 * 5. A bandeja do Quickshell conecte como Host e abra/feche o Spotify com um clique.
 * 6. Suporte direto a comandos multimídia (play-pause, next, prev) via DBus MPRIS.
 *
 * Compilação: gcc -O2 -march=native -s -Wall -Wextra qs-tray.c -lsystemd -o qs-tray
 */

#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdbool.h>
#include <unistd.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <errno.h>
#include <systemd/sd-bus.h>

#define WATCHER_BUS_NAME "org.kde.StatusNotifierWatcher"
#define WATCHER_OBJECT_PATH "/StatusNotifierWatcher"
#define WATCHER_INTERFACE "org.kde.StatusNotifierWatcher"

#define SPOTIFY_DBUS_DEST "org.mpris.MediaPlayer2.spotify"
#define SPOTIFY_DBUS_PATH "/org/ayatana/NotificationItem/spotify_client/Menu"
#define SPOTIFY_DBUS_IFACE "com.canonical.dbusmenu"

#define MAX_ITEMS 64
#define MAX_HOSTS 16
#define HYPR_BUFFER_SIZE 65536

typedef struct {
    char service[256];
    char sender[64];
    sd_bus_slot *slot;
} TrayItem;

typedef struct {
    char sender[64];
    sd_bus_slot *slot;
} TrayHost;

static sd_bus *g_bus = NULL;
static TrayItem g_items[MAX_ITEMS];
static int g_item_count = 0;
static TrayHost g_hosts[MAX_HOSTS];
static int g_host_count = 0;
static volatile sig_atomic_t g_running = 1;

/* -------------------------------------------------------------------------
 * Hyprland Socket Helper
 * ------------------------------------------------------------------------- */
static int hypr_query(const char *cmd, char *out, size_t max_len) {
    const char *sig = getenv("HYPRLAND_INSTANCE_SIGNATURE");
    const char *xdg = getenv("XDG_RUNTIME_DIR");
    if (!sig) return -1;

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    snprintf(addr.sun_path, sizeof(addr.sun_path), "%s/hypr/%s/.socket.sock", xdg ? xdg : "/run/user/1000", sig);

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(fd);
        return -1;
    }

    if (write(fd, cmd, strlen(cmd)) < 0) {
        close(fd);
        return -1;
    }

    char dummy[512];
    char *resp = out ? out : dummy;
    size_t resp_len = out ? max_len : sizeof(dummy);

    size_t total = 0;
    while (total < resp_len - 1) {
        ssize_t n = read(fd, resp + total, resp_len - 1 - total);
        if (n <= 0) break;
        total += n;
    }
    resp[total] = '\0';

    close(fd);
    return 0;
}

/* -------------------------------------------------------------------------
 * StatusNotifierWatcher DBus Implementation
 * ------------------------------------------------------------------------- */
static void emit_item_registered(const char *service) {
    if (!g_bus) return;
    sd_bus_emit_signal(g_bus, WATCHER_OBJECT_PATH, WATCHER_INTERFACE,
                       "StatusNotifierItemRegistered", "s", service);
}

static void emit_item_unregistered(const char *service) {
    if (!g_bus) return;
    sd_bus_emit_signal(g_bus, WATCHER_OBJECT_PATH, WATCHER_INTERFACE,
                       "StatusNotifierItemUnregistered", "s", service);
}

static void emit_host_registered(void) {
    if (!g_bus) return;
    sd_bus_emit_signal(g_bus, WATCHER_OBJECT_PATH, WATCHER_INTERFACE,
                       "StatusNotifierHostRegistered", NULL);
}

static int on_name_owner_changed(sd_bus_message *m, void *userdata, sd_bus_error *ret_error) {
    (void)userdata; (void)ret_error;
    const char *name = NULL, *old_owner = NULL, *new_owner = NULL;
    int r = sd_bus_message_read(m, "sss", &name, &old_owner, &new_owner);
    if (r < 0) return 0;

    // Se o novo dono for vazio (""), o processo saiu do barramento
    if (new_owner && strlen(new_owner) == 0) {
        // Verifica se era um item registrado
        for (int i = 0; i < g_item_count; i++) {
            if (strcmp(g_items[i].sender, name) == 0 || strcmp(g_items[i].service, name) == 0) {
                char removed_svc[256];
                strncpy(removed_svc, g_items[i].service, sizeof(removed_svc) - 1);
                removed_svc[sizeof(removed_svc) - 1] = '\0';

                if (g_items[i].slot) {
                    sd_bus_slot_unref(g_items[i].slot);
                }

                for (int j = i; j < g_item_count - 1; j++) {
                    g_items[j] = g_items[j + 1];
                }
                g_item_count--;

                emit_item_unregistered(removed_svc);
                i--;
            }
        }

        // Verifica se era um host registrado
        for (int i = 0; i < g_host_count; i++) {
            if (strcmp(g_hosts[i].sender, name) == 0) {
                if (g_hosts[i].slot) {
                    sd_bus_slot_unref(g_hosts[i].slot);
                }
                for (int j = i; j < g_host_count - 1; j++) {
                    g_hosts[j] = g_hosts[j + 1];
                }
                g_host_count--;
                break;
            }
        }
    }

    return 0;
}

static int method_register_item(sd_bus_message *m, void *userdata, sd_bus_error *ret_error) {
    (void)userdata; (void)ret_error;
    const char *service = NULL;
    int r = sd_bus_message_read(m, "s", &service);
    if (r < 0) return r;

    const char *sender = sd_bus_message_get_sender(m);
    if (!sender) sender = "";

    char canonical[256];
    if (service[0] == '/') {
        snprintf(canonical, sizeof(canonical), "%s%s", sender, service);
    } else if (strchr(service, '/') == NULL) {
        snprintf(canonical, sizeof(canonical), "%s/StatusNotifierItem", service);
    } else {
        snprintf(canonical, sizeof(canonical), "%s", service);
    }

    // Verifica se já está registrado
    for (int i = 0; i < g_item_count; i++) {
        if (strcmp(g_items[i].service, canonical) == 0) {
            return sd_bus_reply_method_return(m, "");
        }
    }

    if (g_item_count < MAX_ITEMS) {
        TrayItem *item = &g_items[g_item_count++];
        snprintf(item->service, sizeof(item->service), "%s", canonical);
        snprintf(item->sender, sizeof(item->sender), "%s", sender);
        item->slot = NULL;

        // Monitora encerramento do cliente
        char match[256];
        snprintf(match, sizeof(match), "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0='%s'", sender);
        sd_bus_add_match(g_bus, &item->slot, match, on_name_owner_changed, NULL);

        emit_item_registered(canonical);
    }

    return sd_bus_reply_method_return(m, "");
}

static int method_register_host(sd_bus_message *m, void *userdata, sd_bus_error *ret_error) {
    (void)userdata; (void)ret_error;
    const char *service = NULL;
    int r = sd_bus_message_read(m, "s", &service);
    if (r < 0) return r;

    const char *sender = sd_bus_message_get_sender(m);
    if (!sender) sender = service;

    bool exists = false;
    for (int i = 0; i < g_host_count; i++) {
        if (strcmp(g_hosts[i].sender, sender) == 0) {
            exists = true;
            break;
        }
    }

    if (!exists && g_host_count < MAX_HOSTS) {
        TrayHost *host = &g_hosts[g_host_count++];
        snprintf(host->sender, sizeof(host->sender), "%s", sender);
        host->slot = NULL;

        char match[256];
        snprintf(match, sizeof(match), "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0='%s'", sender);
        sd_bus_add_match(g_bus, &host->slot, match, on_name_owner_changed, NULL);
    }

    emit_host_registered();
    return sd_bus_reply_method_return(m, "");
}

static int property_get_items(sd_bus *bus, const char *path, const char *interface,
                              const char *property, sd_bus_message *reply,
                              void *userdata, sd_bus_error *ret_error) {
    (void)bus; (void)path; (void)interface; (void)property; (void)userdata; (void)ret_error;
    int r = sd_bus_message_open_container(reply, 'a', "s");
    if (r < 0) return r;

    for (int i = 0; i < g_item_count; i++) {
        r = sd_bus_message_append(reply, "s", g_items[i].service);
        if (r < 0) return r;
    }

    return sd_bus_message_close_container(reply);
}

static int property_get_host_registered(sd_bus *bus, const char *path, const char *interface,
                                       const char *property, sd_bus_message *reply,
                                       void *userdata, sd_bus_error *ret_error) {
    (void)bus; (void)path; (void)interface; (void)property; (void)userdata; (void)ret_error;
    // O próprio qs-tray atua como bandeja guardiã persistente mesmo com a UI recarregando
    return sd_bus_message_append(reply, "b", 1);
}

static int property_get_version(sd_bus *bus, const char *path, const char *interface,
                               const char *property, sd_bus_message *reply,
                               void *userdata, sd_bus_error *ret_error) {
    (void)bus; (void)path; (void)interface; (void)property; (void)userdata; (void)ret_error;
    return sd_bus_message_append(reply, "i", 0);
}

static const sd_bus_vtable watcher_vtable[] = {
    SD_BUS_VTABLE_START(0),
    SD_BUS_PROPERTY("RegisteredStatusNotifierItems", "as", property_get_items, 0, SD_BUS_VTABLE_PROPERTY_EMITS_CHANGE),
    SD_BUS_PROPERTY("IsStatusNotifierHostRegistered", "b", property_get_host_registered, 0, SD_BUS_VTABLE_PROPERTY_EMITS_CHANGE),
    SD_BUS_PROPERTY("ProtocolVersion", "i", property_get_version, 0, SD_BUS_VTABLE_PROPERTY_CONST),
    SD_BUS_METHOD("RegisterStatusNotifierItem", "s", "", method_register_item, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("RegisterStatusNotifierHost", "s", "", method_register_host, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_SIGNAL("StatusNotifierItemRegistered", "s", 0),
    SD_BUS_SIGNAL("StatusNotifierItemUnregistered", "s", 0),
    SD_BUS_SIGNAL("StatusNotifierHostRegistered", "", 0),
    SD_BUS_SIGNAL("StatusNotifierHostUnregistered", "", 0),
    SD_BUS_VTABLE_END
};

static void sig_handler(int sig) {
    (void)sig;
    g_running = 0;
}

static int run_daemon(bool daemonize) {
    if (daemonize) {
        if (fork() > 0) exit(0);
        setsid();
        if (fork() > 0) exit(0);
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDOUT_FILENO);
            dup2(devnull, STDERR_FILENO);
            close(devnull);
        }
    }

    signal(SIGINT, sig_handler);
    signal(SIGTERM, sig_handler);
    signal(SIGHUP, SIG_IGN);

    int r = sd_bus_open_user(&g_bus);
    if (r < 0) {
        fprintf(stderr, "[qs-tray] Falha ao conectar ao user bus: %s\n", strerror(-r));
        return 1;
    }

    r = sd_bus_add_object_vtable(g_bus, NULL, WATCHER_OBJECT_PATH, WATCHER_INTERFACE, watcher_vtable, NULL);
    if (r < 0) {
        fprintf(stderr, "[qs-tray] Falha ao registrar vtable: %s\n", strerror(-r));
        sd_bus_unref(g_bus);
        return 1;
    }

    r = sd_bus_request_name(g_bus, WATCHER_BUS_NAME, SD_BUS_NAME_REPLACE_EXISTING);
    if (r < 0) {
        fprintf(stderr, "[qs-tray] Falha ao adquirir nome %s: %s\n", WATCHER_BUS_NAME, strerror(-r));
        sd_bus_unref(g_bus);
        return 1;
    }

    while (g_running) {
        r = sd_bus_process(g_bus, NULL);
        if (r < 0) break;
        if (r > 0) continue;
        r = sd_bus_wait(g_bus, (uint64_t) -1);
        if (r < 0 && r != -EINTR) break;
    }

    if (g_bus) {
        sd_bus_release_name(g_bus, WATCHER_BUS_NAME);
        sd_bus_unref(g_bus);
    }
    return 0;
}

/* -------------------------------------------------------------------------
 * Spotify & Media Operations
 * ------------------------------------------------------------------------- */
static bool spotify_is_running(void) {
    return (system("pgrep -x spotify >/dev/null 2>&1") == 0);
}

static bool spotify_is_visible(void) {
    char *buf = malloc(HYPR_BUFFER_SIZE);
    if (!buf) return false;
    memset(buf, 0, HYPR_BUFFER_SIZE);

    bool vis = false;
    if (hypr_query("j/clients", buf, HYPR_BUFFER_SIZE) == 0) {
        if (strstr(buf, "\"class\": \"Spotify\"") != NULL ||
            strstr(buf, "\"initialClass\": \"Spotify\"") != NULL) {
            vis = true;
        }
    }
    free(buf);
    return vis;
}

static int spotify_dbus_menu_event(int32_t item_id) {
    sd_bus *bus = NULL;
    int r = sd_bus_open_user(&bus);
    if (r < 0) return -1;

    sd_bus_error err = SD_BUS_ERROR_NULL;
    sd_bus_message *reply = NULL;
    r = sd_bus_call_method(bus,
                           SPOTIFY_DBUS_DEST,
                           SPOTIFY_DBUS_PATH,
                           SPOTIFY_DBUS_IFACE,
                           "Event",
                           &err,
                           &reply,
                           "isvu",
                           item_id, "clicked", "i", 0, (uint32_t)0);

    sd_bus_error_free(&err);
    sd_bus_message_unref(reply);
    sd_bus_unref(bus);
    return (r >= 0) ? 0 : -1;
}

static int spotify_dbus_mpris_call(const char *method) {
    sd_bus *bus = NULL;
    int r = sd_bus_open_user(&bus);
    if (r < 0) return -1;

    sd_bus_error err = SD_BUS_ERROR_NULL;
    sd_bus_message *reply = NULL;
    r = sd_bus_call_method(bus,
                           SPOTIFY_DBUS_DEST,
                           "/org/mpris/MediaPlayer2",
                           "org.mpris.MediaPlayer2.Player",
                           method,
                           &err,
                           &reply,
                           "");

    sd_bus_error_free(&err);
    sd_bus_message_unref(reply);
    sd_bus_unref(bus);
    return (r >= 0) ? 0 : -1;
}

static int spotify_show(void) {
    if (!spotify_is_running()) {
        system("nohup spotify </dev/null >/dev/null 2>&1 &");
        for (int i = 0; i < 60; i++) {
            usleep(150000);
            if (spotify_dbus_menu_event(3) == 0) {
                usleep(100000);
                hypr_query("dispatch hl.dsp.focus({ window = \"class:Spotify\" })", NULL, 0);
                return 0;
            }
        }
        return 1;
    }

    // Aciona "Show Spotify" (ID 3) no menu DBus nativo
    int r = spotify_dbus_menu_event(3);
    for (int i = 0; i < 10; i++) {
        usleep(50000);
        if (spotify_is_visible()) {
            hypr_query("dispatch hl.dsp.focus({ window = \"class:Spotify\" })", NULL, 0);
            break;
        }
    }
    return r;
}

static int spotify_hide(void) {
    if (!spotify_is_running()) return 0;

    // Aciona "Minimize to Tray" (ID 2) no menu DBus nativo
    return spotify_dbus_menu_event(2);
}

static int spotify_toggle(void) {
    if (!spotify_is_running()) {
        return spotify_show();
    }
    if (spotify_is_visible()) {
        return spotify_hide();
    } else {
        return spotify_show();
    }
}

static int spotify_start_hidden(void) {
    if (spotify_is_running()) {
        if (spotify_is_visible()) {
            return spotify_hide();
        }
        return 0;
    }

    system("nohup spotify </dev/null >/dev/null 2>&1 &");

    // Aguarda registro do menu DBus do Spotify e minimiza nativamente
    for (int i = 0; i < 80; i++) {
        usleep(150000);
        if (spotify_dbus_menu_event(2) == 0) {
            for (int j = 0; j < 10; j++) {
                usleep(150000);
                if (spotify_is_visible()) {
                    spotify_hide();
                } else {
                    return 0;
                }
            }
            return 0;
        }
    }
    return 1;
}

static int close_active(void) {
    char buf[4096];
    memset(buf, 0, sizeof(buf));

    if (hypr_query("j/activewindow", buf, sizeof(buf)) == 0) {
        if (strstr(buf, "\"class\": \"Spotify\"") != NULL ||
            strstr(buf, "\"initialClass\": \"Spotify\"") != NULL) {
            // É o Spotify: minimiza nativamente para a bandeja
            return spotify_hide();
        }
    }

    // Janela comum: fecha normalmente no Hyprland
    return hypr_query("dispatch hl.dsp.window.close()", NULL, 0);
}

static int media_play_pause(void) {
    return spotify_dbus_mpris_call("PlayPause");
}

static int media_next(void) {
    return spotify_dbus_mpris_call("Next");
}

static int media_prev(void) {
    return spotify_dbus_mpris_call("Previous");
}

static void print_json_escaped(const char *s) {
    for (; *s; s++) {
        if (*s == '\"' || *s == '\\') putchar('\\');
        if ((unsigned char)*s >= 0x20) putchar(*s);
    }
}

static int print_status(void) {
    bool running = spotify_is_running();
    bool visible = running ? spotify_is_visible() : false;

    char title[128] = "";
    char artist[128] = "";
    char status[32] = "Stopped";

    if (running) {
        FILE *fp = popen("busctl --user get-property " SPOTIFY_DBUS_DEST " /org/mpris/MediaPlayer2 org.mpris.MediaPlayer2.Player PlaybackStatus 2>/dev/null", "r");
        if (fp) {
            char line[128];
            if (fgets(line, sizeof(line), fp)) {
                if (strstr(line, "\"Playing\"")) snprintf(status, sizeof(status), "Playing");
                else if (strstr(line, "\"Paused\"")) snprintf(status, sizeof(status), "Paused");
            }
            pclose(fp);
        }

        fp = popen("busctl --user get-property " SPOTIFY_DBUS_DEST " /org/mpris/MediaPlayer2 org.mpris.MediaPlayer2.Player Metadata 2>/dev/null", "r");
        if (fp) {
            char meta[2048];
            size_t n = fread(meta, 1, sizeof(meta) - 1, fp);
            meta[n] = '\0';
            pclose(fp);

            char *t = strstr(meta, "\"xesam:title\" s \"");
            if (t) {
                t += 17;
                char *end = strchr(t, '\"');
                if (end) {
                    size_t l = (size_t)(end - t);
                    if (l >= sizeof(title)) l = sizeof(title) - 1;
                    strncpy(title, t, l);
                    title[l] = '\0';
                }
            }

            char *a = strstr(meta, "\"xesam:artist\" as ");
            if (a) {
                char *q = strchr(a + 18, '\"');
                if (q) {
                    q++;
                    char *end = strchr(q, '\"');
                    if (end) {
                        size_t l = (size_t)(end - q);
                        if (l >= sizeof(artist)) l = sizeof(artist) - 1;
                        strncpy(artist, q, l);
                        artist[l] = '\0';
                    }
                }
            }
        }
    }

    printf("{\"spotify\":{\"running\":%s,\"visible\":%s,\"status\":\"%s\",\"title\":\"",
           running ? "true" : "false",
           visible ? "true" : "false",
           status);
    print_json_escaped(title);
    printf("\",\"artist\":\"");
    print_json_escaped(artist);
    printf("\"}}\n");
    return 0;
}

int main(int argc, char *argv[]) {
    if (argc < 2) {
        return print_status();
    }

    const char *action = argv[1];

    if (strcmp(action, "daemon") == 0) {
        bool d = (argc > 2 && strcmp(argv[2], "-d") == 0);
        return run_daemon(d);
    } else if (strcmp(action, "status") == 0) {
        return print_status();
    } else if (strcmp(action, "start-hidden") == 0) {
        return spotify_start_hidden();
    } else if (strcmp(action, "toggle-spotify") == 0 || strcmp(action, "toggle") == 0) {
        return spotify_toggle();
    } else if (strcmp(action, "show-spotify") == 0 || strcmp(action, "show") == 0) {
        return spotify_show();
    } else if (strcmp(action, "hide-spotify") == 0 || strcmp(action, "hide") == 0) {
        return spotify_hide();
    } else if (strcmp(action, "close-active") == 0) {
        return close_active();
    } else if (strcmp(action, "play-pause") == 0) {
        return media_play_pause();
    } else if (strcmp(action, "next") == 0) {
        return media_next();
    } else if (strcmp(action, "prev") == 0 || strcmp(action, "previous") == 0) {
        return media_prev();
    } else {
        fprintf(stderr, "Uso: qs-tray [daemon [-d]|status|start-hidden|toggle|show|hide|close-active|play-pause|next|prev]\n");
        return 1;
    }
}
