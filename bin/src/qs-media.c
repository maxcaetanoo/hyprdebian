#define _GNU_SOURCE
#include <ctype.h>
#include <errno.h>
#include <inttypes.h>
#include <locale.h>
#include "qs-paths.h"
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <systemd/sd-bus.h>
#include <time.h>
#include <unistd.h>

#define SPOTIFY_BUS_NAME    "org.mpris.MediaPlayer2.spotify"
#define MPRIS_PREFIX        "org.mpris.MediaPlayer2."
#define MPRIS_ROOT_IFACE    "org.mpris.MediaPlayer2"
#define MPRIS_OBJ_PATH      "/org/mpris/MediaPlayer2"
#define MPRIS_PLAYER_IFACE  "org.mpris.MediaPlayer2.Player"
#define DBUS_SERVICE        "org.freedesktop.DBus"
#define DBUS_OBJ_PATH       "/org/freedesktop/DBus"
#define DBUS_IFACE          "org.freedesktop.DBus"
#define DBUS_PROPS_IFACE    "org.freedesktop.DBus.Properties"
#define MAX_BROWSER_PLAYERS 32
#define MAX_RECENT_ENTRIES  64

typedef struct {
    bool available;
    char playback_status[32];
    char title[512];
    char artist[512];
    char album[512];
    char art_url[1024];
    char track_id[512];
    int64_t length_ms;
    int64_t position_ms;
    bool can_next;
    bool can_prev;
    bool can_play;
    bool can_pause;
    bool can_seek;
    bool shuffle;
    char loop_status[32];
    double volume;
} spotify_state_t;

static volatile sig_atomic_t g_stop = 0;
static volatile sig_atomic_t g_dirty = 1;

static void handle_signal(int sig) {
    (void)sig;
    g_stop = 1;
}

static void state_init_empty(spotify_state_t *st) {
    memset(st, 0, sizeof(*st));
    st->available = false;
    snprintf(st->playback_status, sizeof(st->playback_status), "Stopped");
    snprintf(st->loop_status, sizeof(st->loop_status), "None");
    st->volume = 0.0;
}

static void safe_copy(char *dst, size_t dst_sz, const char *src) {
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

static void append_artist(char *dst, size_t dst_sz, const char *src) {
    if (!dst || dst_sz == 0 || !src || src[0] == '\0') return;
    size_t src_len = strlen(src);
    const char *p = dst;
    while ((p = strstr(p, src)) != NULL) {
        bool left_ok = (p == dst || (p - dst >= 2 && p[-2] == ',' && p[-1] == ' '));
        bool right_ok = (p[src_len] == '\0' || p[src_len] == ',');
        if (left_ok && right_ok) return;
        p += src_len;
    }
    size_t cur = strlen(dst);
    if (cur == 0) {
        safe_copy(dst, dst_sz, src);
    } else if (cur + 2 < dst_sz) {
        snprintf(dst + cur, dst_sz - cur, ", %s", src);
    }
}

static bool spotify_has_dbus_owner(sd_bus *bus) {
    sd_bus_error err = SD_BUS_ERROR_NULL;
    sd_bus_message *reply = NULL;
    int has_owner = 0;

    int r = sd_bus_call_method(bus,
                               DBUS_SERVICE,
                               DBUS_OBJ_PATH,
                               DBUS_IFACE,
                               "NameHasOwner",
                               &err,
                               &reply,
                               "s",
                               SPOTIFY_BUS_NAME);
    if (r >= 0 && reply) {
        sd_bus_message_read_basic(reply, 'b', &has_owner);
    }
    sd_bus_error_free(&err);
    sd_bus_message_unref(reply);
    return has_owner != 0;
}

static int parse_metadata_dict(sd_bus_message *m, spotify_state_t *st) {
    int r = sd_bus_message_enter_container(m, 'a', "{sv}");
    if (r < 0) return r;

    while ((r = sd_bus_message_enter_container(m, 'e', "sv")) > 0) {
        const char *key = NULL;
        r = sd_bus_message_read_basic(m, 's', &key);
        if (r < 0 || !key) {
            sd_bus_message_skip(m, "v");
            sd_bus_message_exit_container(m);
            continue;
        }

        char type = 0;
        const char *contents = NULL;
        if (sd_bus_message_peek_type(m, &type, &contents) <= 0 || type != 'v' || !contents) {
            sd_bus_message_skip(m, "v");
            sd_bus_message_exit_container(m);
            continue;
        }

        if (strcmp(key, "xesam:title") == 0 && strcmp(contents, "s") == 0) {
            const char *val = NULL;
            if (sd_bus_message_enter_container(m, 'v', "s") >= 0) {
                if (sd_bus_message_read_basic(m, 's', &val) >= 0) {
                    safe_copy(st->title, sizeof(st->title), val);
                }
                sd_bus_message_exit_container(m);
            }
        } else if (strcmp(key, "xesam:album") == 0 && strcmp(contents, "s") == 0) {
            const char *val = NULL;
            if (sd_bus_message_enter_container(m, 'v', "s") >= 0) {
                if (sd_bus_message_read_basic(m, 's', &val) >= 0) {
                    safe_copy(st->album, sizeof(st->album), val);
                }
                sd_bus_message_exit_container(m);
            }
        } else if (strcmp(key, "mpris:artUrl") == 0 && strcmp(contents, "s") == 0) {
            const char *val = NULL;
            if (sd_bus_message_enter_container(m, 'v', "s") >= 0) {
                if (sd_bus_message_read_basic(m, 's', &val) >= 0) {
                    safe_copy(st->art_url, sizeof(st->art_url), val);
                }
                sd_bus_message_exit_container(m);
            }
        } else if (strcmp(key, "mpris:trackid") == 0 &&
                   (strcmp(contents, "s") == 0 || strcmp(contents, "o") == 0)) {
            char vt = contents[0];
            const char *val = NULL;
            if (sd_bus_message_enter_container(m, 'v', contents) >= 0) {
                if (sd_bus_message_read_basic(m, vt, &val) >= 0) {
                    safe_copy(st->track_id, sizeof(st->track_id), val);
                }
                sd_bus_message_exit_container(m);
            }
        } else if (strcmp(key, "mpris:length") == 0 &&
                   (strcmp(contents, "t") == 0 || strcmp(contents, "x") == 0)) {
            if (sd_bus_message_enter_container(m, 'v', contents) >= 0) {
                if (contents[0] == 't') {
                    uint64_t len_us = 0;
                    if (sd_bus_message_read_basic(m, 't', &len_us) >= 0) {
                        st->length_ms = (int64_t)(len_us / 1000ULL);
                    }
                } else {
                    int64_t len_us = 0;
                    if (sd_bus_message_read_basic(m, 'x', &len_us) >= 0 && len_us > 0) {
                        st->length_ms = len_us / 1000LL;
                    }
                }
                sd_bus_message_exit_container(m);
            }
        } else if (strcmp(key, "xesam:artist") == 0 && strcmp(contents, "as") == 0) {
            if (sd_bus_message_enter_container(m, 'v', "as") >= 0) {
                if (sd_bus_message_enter_container(m, 'a', "s") >= 0) {
                    const char *art = NULL;
                    while (sd_bus_message_read_basic(m, 's', &art) > 0) {
                        append_artist(st->artist, sizeof(st->artist), art);
                    }
                    sd_bus_message_exit_container(m);
                }
                sd_bus_message_exit_container(m);
            }
        } else if (strcmp(key, "xesam:artist") == 0 && strcmp(contents, "s") == 0) {
            const char *art = NULL;
            if (sd_bus_message_enter_container(m, 'v', "s") >= 0) {
                if (sd_bus_message_read_basic(m, 's', &art) >= 0) {
                    append_artist(st->artist, sizeof(st->artist), art);
                }
                sd_bus_message_exit_container(m);
            }
        } else {
            sd_bus_message_skip(m, "v");
        }

        sd_bus_message_exit_container(m);
    }

    sd_bus_message_exit_container(m);
    return 0;
}

static bool query_spotify_state(sd_bus *bus, spotify_state_t *st) {
    state_init_empty(st);
    if (!bus || !spotify_has_dbus_owner(bus)) {
        return false;
    }

    sd_bus_error err = SD_BUS_ERROR_NULL;
    sd_bus_message *reply = NULL;
    int r = sd_bus_call_method(bus,
                               SPOTIFY_BUS_NAME,
                               MPRIS_OBJ_PATH,
                               DBUS_PROPS_IFACE,
                               "GetAll",
                               &err,
                               &reply,
                               "s",
                               MPRIS_PLAYER_IFACE);
    if (r < 0 || !reply) {
        sd_bus_error_free(&err);
        sd_bus_message_unref(reply);
        return false;
    }

    st->available = true;
    if (sd_bus_message_enter_container(reply, 'a', "{sv}") >= 0) {
        while (sd_bus_message_enter_container(reply, 'e', "sv") > 0) {
            const char *prop = NULL;
            if (sd_bus_message_read_basic(reply, 's', &prop) < 0 || !prop) {
                sd_bus_message_skip(reply, "v");
                sd_bus_message_exit_container(reply);
                continue;
            }

            char type = 0;
            const char *contents = NULL;
            if (sd_bus_message_peek_type(reply, &type, &contents) <= 0 || type != 'v' || !contents) {
                sd_bus_message_skip(reply, "v");
                sd_bus_message_exit_container(reply);
                continue;
            }

            if (strcmp(prop, "PlaybackStatus") == 0 && strcmp(contents, "s") == 0) {
                const char *s = NULL;
                if (sd_bus_message_enter_container(reply, 'v', "s") >= 0) {
                    if (sd_bus_message_read_basic(reply, 's', &s) >= 0) {
                        safe_copy(st->playback_status, sizeof(st->playback_status), s);
                    }
                    sd_bus_message_exit_container(reply);
                }
            } else if (strcmp(prop, "LoopStatus") == 0 && strcmp(contents, "s") == 0) {
                const char *s = NULL;
                if (sd_bus_message_enter_container(reply, 'v', "s") >= 0) {
                    if (sd_bus_message_read_basic(reply, 's', &s) >= 0) {
                        safe_copy(st->loop_status, sizeof(st->loop_status), s);
                    }
                    sd_bus_message_exit_container(reply);
                }
            } else if (strcmp(prop, "Position") == 0 && strcmp(contents, "x") == 0) {
                int64_t pos_us = 0;
                if (sd_bus_message_enter_container(reply, 'v', "x") >= 0) {
                    if (sd_bus_message_read_basic(reply, 'x', &pos_us) >= 0 && pos_us > 0) {
                        st->position_ms = pos_us / 1000LL;
                    }
                    sd_bus_message_exit_container(reply);
                }
            } else if (strcmp(prop, "Volume") == 0 && strcmp(contents, "d") == 0) {
                double vol = 0.0;
                if (sd_bus_message_enter_container(reply, 'v', "d") >= 0) {
                    if (sd_bus_message_read_basic(reply, 'd', &vol) >= 0 && isfinite(vol)) {
                        st->volume = vol;
                    }
                    sd_bus_message_exit_container(reply);
                }
            } else if (strcmp(prop, "Shuffle") == 0 && strcmp(contents, "b") == 0) {
                int b = 0;
                if (sd_bus_message_enter_container(reply, 'v', "b") >= 0) {
                    if (sd_bus_message_read_basic(reply, 'b', &b) >= 0) st->shuffle = (b != 0);
                    sd_bus_message_exit_container(reply);
                }
            } else if (strcmp(prop, "CanGoNext") == 0 && strcmp(contents, "b") == 0) {
                int b = 0;
                if (sd_bus_message_enter_container(reply, 'v', "b") >= 0) {
                    if (sd_bus_message_read_basic(reply, 'b', &b) >= 0) st->can_next = (b != 0);
                    sd_bus_message_exit_container(reply);
                }
            } else if (strcmp(prop, "CanGoPrevious") == 0 && strcmp(contents, "b") == 0) {
                int b = 0;
                if (sd_bus_message_enter_container(reply, 'v', "b") >= 0) {
                    if (sd_bus_message_read_basic(reply, 'b', &b) >= 0) st->can_prev = (b != 0);
                    sd_bus_message_exit_container(reply);
                }
            } else if (strcmp(prop, "CanPlay") == 0 && strcmp(contents, "b") == 0) {
                int b = 0;
                if (sd_bus_message_enter_container(reply, 'v', "b") >= 0) {
                    if (sd_bus_message_read_basic(reply, 'b', &b) >= 0) st->can_play = (b != 0);
                    sd_bus_message_exit_container(reply);
                }
            } else if (strcmp(prop, "CanPause") == 0 && strcmp(contents, "b") == 0) {
                int b = 0;
                if (sd_bus_message_enter_container(reply, 'v', "b") >= 0) {
                    if (sd_bus_message_read_basic(reply, 'b', &b) >= 0) st->can_pause = (b != 0);
                    sd_bus_message_exit_container(reply);
                }
            } else if (strcmp(prop, "CanSeek") == 0 && strcmp(contents, "b") == 0) {
                int b = 0;
                if (sd_bus_message_enter_container(reply, 'v', "b") >= 0) {
                    if (sd_bus_message_read_basic(reply, 'b', &b) >= 0) st->can_seek = (b != 0);
                    sd_bus_message_exit_container(reply);
                }
            } else if (strcmp(prop, "Metadata") == 0 && strcmp(contents, "a{sv}") == 0) {
                if (sd_bus_message_enter_container(reply, 'v', "a{sv}") >= 0) {
                    parse_metadata_dict(reply, st);
                    sd_bus_message_exit_container(reply);
                }
            } else {
                sd_bus_message_skip(reply, "v");
            }

            sd_bus_message_exit_container(reply);
        }
        sd_bus_message_exit_container(reply);
    }

    sd_bus_error_free(&err);
    sd_bus_message_unref(reply);

    if (st->length_ms > 0 && st->position_ms > st->length_ms) {
        st->position_ms = st->length_ms;
    }
    return true;
}

static void print_json_string(const char *s) {
    putchar('"');
    if (s) {
        for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
            unsigned char c = *p;
            if (c == '"') {
                fputs("\\\"", stdout);
            } else if (c == '\\') {
                fputs("\\\\", stdout);
            } else if (c == '\b') {
                fputs("\\b", stdout);
            } else if (c == '\f') {
                fputs("\\f", stdout);
            } else if (c == '\n') {
                fputs("\\n", stdout);
            } else if (c == '\r') {
                fputs("\\r", stdout);
            } else if (c == '\t') {
                fputs("\\t", stdout);
            } else if (c < 0x20) {
                printf("\\u%04x", c);
            } else {
                putchar(c);
            }
        }
    }
    putchar('"');
}

static void print_state_json(const spotify_state_t *st) {
    printf("{\"available\":%s,\"status\":", st->available ? "true" : "false");
    print_json_string(st->playback_status);
    fputs(",\"title\":", stdout);
    print_json_string(st->title);
    fputs(",\"artist\":", stdout);
    print_json_string(st->artist);
    fputs(",\"album\":", stdout);
    print_json_string(st->album);
    fputs(",\"artUrl\":", stdout);
    print_json_string(st->art_url);
    fputs(",\"trackId\":", stdout);
    print_json_string(st->track_id);
    printf(",\"lengthMs\":%lld,\"positionMs\":%lld,\"posMs\":%lld,"
           "\"canNext\":%s,\"canPrevious\":%s,\"canPlay\":%s,"
           "\"canPause\":%s,\"canSeek\":%s,\"shuffle\":%s,\"loopStatus\":",
           (long long)st->length_ms,
           (long long)st->position_ms,
           (long long)st->position_ms,
           st->can_next ? "true" : "false",
           st->can_prev ? "true" : "false",
           st->can_play ? "true" : "false",
           st->can_pause ? "true" : "false",
           st->can_seek ? "true" : "false",
           st->shuffle ? "true" : "false");
    print_json_string(st->loop_status);
    printf(",\"volume\":%.3f}\n", st->volume);
    fflush(stdout);
}

static int spotify_call_simple(sd_bus *bus, const char *method) {
    if (!spotify_has_dbus_owner(bus)) return 1;

    sd_bus_error err = SD_BUS_ERROR_NULL;
    sd_bus_message *reply = NULL;
    int r = sd_bus_call_method(bus,
                               SPOTIFY_BUS_NAME,
                               MPRIS_OBJ_PATH,
                               MPRIS_PLAYER_IFACE,
                               method,
                               &err,
                               &reply,
                               "");
    sd_bus_error_free(&err);
    sd_bus_message_unref(reply);
    return (r >= 0) ? 0 : 1;
}

static int spotify_seek_ms(sd_bus *bus, int64_t offset_ms) {
    if (!spotify_has_dbus_owner(bus)) return 1;

    sd_bus_error err = SD_BUS_ERROR_NULL;
    sd_bus_message *reply = NULL;
    int64_t offset_us = offset_ms * 1000LL;
    int r = sd_bus_call_method(bus,
                               SPOTIFY_BUS_NAME,
                               MPRIS_OBJ_PATH,
                               MPRIS_PLAYER_IFACE,
                               "Seek",
                               &err,
                               &reply,
                               "x",
                               offset_us);
    sd_bus_error_free(&err);
    sd_bus_message_unref(reply);
    return (r >= 0) ? 0 : 1;
}

static int spotify_set_position_ms(sd_bus *bus, int64_t pos_ms) {
    spotify_state_t st;
    if (!query_spotify_state(bus, &st) || !st.available || st.track_id[0] != '/') {
        return 1;
    }

    if (pos_ms < 0) pos_ms = 0;
    if (st.length_ms > 0 && pos_ms > st.length_ms) pos_ms = st.length_ms;

    sd_bus_error err = SD_BUS_ERROR_NULL;
    sd_bus_message *reply = NULL;
    int64_t pos_us = pos_ms * 1000LL;
    int r = sd_bus_call_method(bus,
                               SPOTIFY_BUS_NAME,
                               MPRIS_OBJ_PATH,
                               MPRIS_PLAYER_IFACE,
                               "SetPosition",
                               &err,
                               &reply,
                               "ox",
                               st.track_id,
                               pos_us);
    sd_bus_error_free(&err);
    sd_bus_message_unref(reply);
    return (r >= 0) ? 0 : 1;
}

static int spotify_toggle_shuffle(sd_bus *bus) {
    spotify_state_t st;
    if (!query_spotify_state(bus, &st) || !st.available) return 1;

    int next_val = st.shuffle ? 0 : 1;
    sd_bus_error err = SD_BUS_ERROR_NULL;
    int r = sd_bus_set_property(bus,
                                SPOTIFY_BUS_NAME,
                                MPRIS_OBJ_PATH,
                                MPRIS_PLAYER_IFACE,
                                "Shuffle",
                                &err,
                                "b",
                                next_val);
    sd_bus_error_free(&err);
    return (r >= 0) ? 0 : 1;
}

static int spotify_cycle_loop(sd_bus *bus) {
    spotify_state_t st;
    if (!query_spotify_state(bus, &st) || !st.available) return 1;

    const char *next_loop = "Playlist";
    if (strcmp(st.loop_status, "Playlist") == 0) {
        next_loop = "Track";
    } else if (strcmp(st.loop_status, "Track") == 0) {
        next_loop = "None";
    }

    sd_bus_error err = SD_BUS_ERROR_NULL;
    int r = sd_bus_set_property(bus,
                                SPOTIFY_BUS_NAME,
                                MPRIS_OBJ_PATH,
                                MPRIS_PLAYER_IFACE,
                                "LoopStatus",
                                &err,
                                "s",
                                next_loop);
    sd_bus_error_free(&err);
    return (r >= 0) ? 0 : 1;
}

static int on_dbus_event(sd_bus_message *m, void *userdata, sd_bus_error *ret_error) {
    (void)m;
    (void)userdata;
    (void)ret_error;
    g_dirty = 1;
    return 0;
}

typedef struct {
    int64_t ms;
    char text[512];
} lyric_line_t;

static int parse_synced_lyrics(const char *raw, lyric_line_t *lines, int max_lines) {
    int count = 0;
    const char *p = raw;
    while (*p && count < max_lines) {
        const char *open_brk = strchr(p, '[');
        if (!open_brk) break;
        const char *close_brk = strchr(open_brk, ']');
        if (!close_brk) break;

        int mm = 0;
        float ss = 0.0f;
        if (sscanf(open_brk + 1, "%d:%f", &mm, &ss) == 2) {
            int64_t ms = (int64_t)(mm * 60000 + (int)(ss * 1000.0f));
            lines[count].ms = ms;

            const char *txt_start = close_brk + 1;
            while (*txt_start == ' ' || *txt_start == '\t') txt_start++;

            const char *txt_end = txt_start;
            while (*txt_end && *txt_end != '\n' && *txt_end != '\r' && *txt_end != '"') {
                if (txt_end[0] == '\\' && txt_end[1] == 'n') break;
                txt_end++;
            }

            size_t len = txt_end - txt_start;
            if (len >= sizeof(lines[count].text)) len = sizeof(lines[count].text) - 1;
            memcpy(lines[count].text, txt_start, len);
            lines[count].text[len] = '\0';

            count++;
            if (txt_end[0] == '\\' && txt_end[1] == 'n') {
                p = txt_end + 2;
            } else if (*txt_end == '\n' || *txt_end == '\r') {
                p = txt_end + 1;
            } else {
                p = txt_end;
            }
        } else {
            p = close_brk + 1;
        }
    }
    return count;
}

static int parse_plain_lyrics(const char *raw, lyric_line_t *lines, int max_lines) {
    int count = 0;
    const char *p = raw;
    while (*p && count < max_lines) {
        while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
        if (!*p || *p == '"') break;

        const char *txt_end = p;
        while (*txt_end && *txt_end != '\n' && *txt_end != '\r' && *txt_end != '"') {
            if (txt_end[0] == '\\' && txt_end[1] == 'n') break;
            txt_end++;
        }

        size_t len = txt_end - p;
        if (len > 0) {
            if (len >= sizeof(lines[count].text)) len = sizeof(lines[count].text) - 1;
            memcpy(lines[count].text, p, len);
            lines[count].text[len] = '\0';
            lines[count].ms = -1;
            count++;
        }

        if (txt_end[0] == '\\' && txt_end[1] == 'n') {
            p = txt_end + 2;
        } else if (*txt_end == '\n' || *txt_end == '\r') {
            p = txt_end + 1;
        } else {
            p = txt_end;
        }
    }
    return count;
}

static void escape_json_print_str(FILE *out, const char *s) {
    if (!s) return;
    for (const char *c = s; *c; c++) {
        if (*c == '"') fputs("\\\"", out);
        else if (*c == '\\') fputs("\\\\", out);
        else if (*c == '\n') fputs("\\n", out);
        else if (*c == '\r') fputs("\\r", out);
        else if (*c == '\t') fputs("\\t", out);
        else fputc(*c, out);
    }
}

static int print_lyrics_json(sd_bus *bus, const char *arg_artist, const char *arg_title) {
    char artist[512] = {0};
    char title[512] = {0};

    if (arg_artist && arg_artist[0] && arg_title && arg_title[0]) {
        snprintf(artist, sizeof(artist), "%s", arg_artist);
        snprintf(title, sizeof(title), "%s", arg_title);
    } else {
        spotify_state_t st;
        query_spotify_state(bus, &st);
        if (!st.available || st.title[0] == '\0') {
            printf("{\"available\":false,\"error\":\"Spotify not playing\",\"lines\":[]}\n");
            return 0;
        }
        snprintf(artist, sizeof(artist), "%s", st.artist);
        snprintf(title, sizeof(title), "%s", st.title);
    }

    char clean_artist[256];
    snprintf(clean_artist, sizeof(clean_artist), "%s", artist);
    char *comma = strchr(clean_artist, ',');
    if (comma) *comma = '\0';

    uint64_t hash = 5381;
    for (const char *p = artist; *p; p++) hash = ((hash << 5) + hash) + (unsigned char)(tolower(*p));
    for (const char *p = title; *p; p++) hash = ((hash << 5) + hash) + (unsigned char)(tolower(*p));

    qs_ensure_cache_dir();
    char cache_dir[768];
    snprintf(cache_dir, sizeof(cache_dir), "%s", qs_cpath("lyrics"));
    mkdir(cache_dir, 0755);

    char cache_path[2048];
    snprintf(cache_path, sizeof(cache_path), "%s/%016llx.json", cache_dir, (unsigned long long)hash);

    FILE *c_fp = fopen(cache_path, "r");
    if (c_fp) {
        char c_buf[4096];
        size_t n;
        while ((n = fread(c_buf, 1, sizeof(c_buf), c_fp)) > 0) {
            fwrite(c_buf, 1, n, stdout);
        }
        fclose(c_fp);
        putchar('\n');
        return 0;
    }

    char cmd[2048];
    char s_art[512] = {0};
    char s_tit[512] = {0};
    size_t ai = 0;
    for (size_t i = 0; clean_artist[i] && ai < sizeof(s_art) - 2; i++) {
        if (clean_artist[i] == '\'' || clean_artist[i] == '"') continue;
        s_art[ai++] = clean_artist[i];
    }
    size_t ti = 0;
    for (size_t i = 0; title[i] && ti < sizeof(s_tit) - 2; i++) {
        if (title[i] == '\'' || title[i] == '"') continue;
        s_tit[ti++] = title[i];
    }

    snprintf(cmd, sizeof(cmd),
        "curl -s -m 5 --get 'https://lrclib.net/api/get' "
        "--user-agent 'Quickshell-Lyrics/1.0' "
        "--data-urlencode 'artist_name=%s' "
        "--data-urlencode 'track_name=%s'",
        s_art, s_tit);

    FILE *fp = popen(cmd, "r");
    if (!fp) {
        printf("{\"available\":false,\"error\":\"Failed to fetch lyrics\",\"lines\":[]}\n");
        return 1;
    }

    size_t cap = 128 * 1024;
    char *buf = malloc(cap);
    if (!buf) {
        pclose(fp);
        printf("{\"available\":false,\"error\":\"Out of memory\",\"lines\":[]}\n");
        return 1;
    }

    size_t total = fread(buf, 1, cap - 1, fp);
    pclose(fp);
    buf[total] = '\0';

    lyric_line_t *lines = malloc(sizeof(lyric_line_t) * 1024);
    if (!lines) {
        free(buf);
        printf("{\"available\":false,\"error\":\"Out of memory\",\"lines\":[]}\n");
        return 1;
    }

    int line_count = 0;
    bool has_synced = false;

    const char *synced_key = "\"syncedLyrics\":";
    const char *pos = strstr(buf, synced_key);
    if (pos) {
        pos += strlen(synced_key);
        while (*pos == ' ' || *pos == '\t') pos++;
        if (*pos == '"') {
            pos++;
            line_count = parse_synced_lyrics(pos, lines, 1024);
            if (line_count > 0) has_synced = true;
        }
    }

    if (line_count == 0) {
        const char *plain_key = "\"plainLyrics\":";
        pos = strstr(buf, plain_key);
        if (pos) {
            pos += strlen(plain_key);
            while (*pos == ' ' || *pos == '\t') pos++;
            if (*pos == '"') {
                pos++;
                line_count = parse_plain_lyrics(pos, lines, 1024);
            }
        }
    }

    free(buf);

    if (line_count == 0) {
        printf("{\"available\":false,\"error\":\"No lyrics found\",\"lines\":[]}\n");
        free(lines);
        return 0;
    }

    FILE *out_cache = fopen(cache_path, "w");

    printf("{\"available\":true,\"title\":\"");
    escape_json_print_str(stdout, title);
    printf("\",\"artist\":\"");
    escape_json_print_str(stdout, artist);
    printf("\",\"hasSynced\":%s,\"lines\":[", has_synced ? "true" : "false");

    if (out_cache) {
        fprintf(out_cache, "{\"available\":true,\"title\":\"");
        escape_json_print_str(out_cache, title);
        fprintf(out_cache, "\",\"artist\":\"");
        escape_json_print_str(out_cache, artist);
        fprintf(out_cache, "\",\"hasSynced\":%s,\"lines\":[", has_synced ? "true" : "false");
    }

    for (int i = 0; i < line_count; i++) {
        if (i > 0) {
            putchar(',');
            if (out_cache) fputc(',', out_cache);
        }
        printf("{\"ms\":%lld,\"text\":\"", (long long)lines[i].ms);
        escape_json_print_str(stdout, lines[i].text);
        printf("\"}");

        if (out_cache) {
            fprintf(out_cache, "{\"ms\":%lld,\"text\":\"", (long long)lines[i].ms);
            escape_json_print_str(out_cache, lines[i].text);
            fprintf(out_cache, "\"}");
        }
    }

    printf("]}\n");
    if (out_cache) {
        fprintf(out_cache, "]}\n");
        fclose(out_cache);
    }

    free(lines);
    return 0;
}

static int run_watch(sd_bus *bus, int events_only) {
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_signal;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = 0;
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    sd_bus_slot *s_props = NULL;
    sd_bus_slot *s_seek = NULL;
    sd_bus_slot *s_owner = NULL;

    sd_bus_add_match(bus, &s_props,
                     "type='signal',sender='" SPOTIFY_BUS_NAME "',path='" MPRIS_OBJ_PATH "',"
                     "interface='" DBUS_PROPS_IFACE "',member='PropertiesChanged'",
                     on_dbus_event, NULL);
    sd_bus_add_match(bus, &s_seek,
                     "type='signal',sender='" SPOTIFY_BUS_NAME "',path='" MPRIS_OBJ_PATH "',"
                     "interface='" MPRIS_PLAYER_IFACE "',member='Seeked'",
                     on_dbus_event, NULL);
    sd_bus_add_match(bus, &s_owner,
                     "type='signal',sender='" DBUS_SERVICE "',path='" DBUS_OBJ_PATH "',"
                     "interface='" DBUS_IFACE "',member='NameOwnerChanged',arg0='" SPOTIFY_BUS_NAME "'",
                     on_dbus_event, NULL);

    spotify_state_t cur_st;
    state_init_empty(&cur_st);

    while (!g_stop) {
        if (g_dirty) {
            g_dirty = 0;
            query_spotify_state(bus, &cur_st);
            print_state_json(&cur_st);
            if (ferror(stdout)) break;
        }

        int r = 0;
        while (!g_stop && (r = sd_bus_process(bus, NULL)) > 0) {
            // Drena sinais acumulados antes de consultar o estado final consolidado
        }
        if (r < 0 || g_stop) break;
        if (g_dirty) continue;

        int bfd = sd_bus_get_fd(bus);
        int bev = sd_bus_get_events(bus);
        if (bfd < 0) break;

        struct pollfd pfd[2];
        pfd[0].fd = bfd;
        pfd[0].events = (short)bev;
        pfd[0].revents = 0;
        pfd[1].fd = STDIN_FILENO;
        pfd[1].events = POLLERR | POLLHUP;
        pfd[1].revents = 0;

        // events_only (OSD) ou mídia pausada/parada: 100% orientado a eventos D-Bus (0 polls/s)
        // watch em reprodução (widget): atualiza posição a cada 1000ms (1 Hz, sem queimar CPU/GPU)
        int is_playing = (cur_st.available && strcmp(cur_st.playback_status, "Playing") == 0);
        int timeout_ms = (!events_only && is_playing) ? 1000 : -1;
        int pr = poll(pfd, 2, timeout_ms);
        if (pr < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (pfd[1].revents & (POLLERR | POLLHUP | POLLNVAL)) {
            break;
        }
        if (pr == 0 && !events_only && is_playing) {
            query_spotify_state(bus, &cur_st);
            print_state_json(&cur_st);
            if (ferror(stdout)) break;
        }
    }

    sd_bus_slot_unref(s_props);
    sd_bus_slot_unref(s_seek);
    sd_bus_slot_unref(s_owner);
    return 0;
}

/* ============================================================================
 * Controle de Mídias de Navegadores / Não-Spotify (Super + Shift + Space)
 * ============================================================================ */

typedef struct {
    char bus_name[256];
    char identity[128];
    char desktop_entry[128];
    char browser_key[32];
    char display_source[128];
    char playback_status[32];
    char title[512];
    char artist[512];
    char url[1024];
    char domain[128];
    char art_url[1024];
    int64_t length_ms;
    int64_t position_ms;
    bool can_next;
    bool can_prev;
    bool can_play;
    bool can_pause;
    int64_t recent_ts;
} browser_player_t;

typedef struct {
    int64_t ts_ms;
    char bus_name[256];
} recent_entry_t;

static int64_t now_epoch_ms(void) {
    struct timespec ts;
    memset(&ts, 0, sizeof(ts));
    clock_gettime(CLOCK_REALTIME, &ts);
    return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000L);
}

static bool is_non_spotify_mpris(const char *bus_name) {
    if (!bus_name) return false;
    size_t pfx_len = strlen(MPRIS_PREFIX);
    if (strncmp(bus_name, MPRIS_PREFIX, pfx_len) != 0) return false;
    const char *suffix = bus_name + pfx_len;
    if (suffix[0] == '\0') return false;
    if (strcasestr(suffix, "spotify") != NULL) return false;
    if (strcasecmp(suffix, "playerctld") == 0) return false;
    return true;
}

static int load_recent_entries(recent_entry_t *entries, int max_entries) {
    if (!entries || max_entries <= 0) return 0;
    FILE *f = fopen(qs_cpath("browser_media_recent.txt"), "r");
    if (!f) return 0;

    int count = 0;
    char line[384] = {0};
    while (count < max_entries && fgets(line, sizeof(line), f)) {
        int64_t ts = 0;
        char name[256] = {0};
        if (sscanf(line, "%" SCNd64 " %255s", &ts, name) == 2 && name[0] != '\0') {
            entries[count].ts_ms = ts;
            safe_copy(entries[count].bus_name, sizeof(entries[count].bus_name), name);
            count++;
        }
    }
    fclose(f);
    return count;
}

static int64_t find_recent_ts(const recent_entry_t *entries, int count, const char *bus_name) {
    if (!entries || !bus_name) return 0;
    for (int i = 0; i < count; i++) {
        if (strcmp(entries[i].bus_name, bus_name) == 0) {
            return entries[i].ts_ms;
        }
    }
    return 0;
}

static void touch_recent_bus(const char *bus_name) {
    if (!bus_name || bus_name[0] == '\0') return;
    qs_ensure_cache_dir();

    recent_entry_t entries[MAX_RECENT_ENTRIES];
    memset(entries, 0, sizeof(entries));
    int count = load_recent_entries(entries, MAX_RECENT_ENTRIES);

    int64_t ts = now_epoch_ms();
    int found_idx = -1;
    for (int i = 0; i < count; i++) {
        if (strcmp(entries[i].bus_name, bus_name) == 0) {
            found_idx = i;
            break;
        }
    }

    if (found_idx >= 0) {
        entries[found_idx].ts_ms = ts;
    } else if (count < MAX_RECENT_ENTRIES) {
        entries[count].ts_ms = ts;
        safe_copy(entries[count].bus_name, sizeof(entries[count].bus_name), bus_name);
        count++;
    } else {
        int oldest = 0;
        for (int i = 1; i < count; i++) {
            if (entries[i].ts_ms < entries[oldest].ts_ms) oldest = i;
        }
        entries[oldest].ts_ms = ts;
        safe_copy(entries[oldest].bus_name, sizeof(entries[oldest].bus_name), bus_name);
    }

    const char *final_path = qs_cpath("browser_media_recent.txt");
    char tmp_path[640] = {0};
    snprintf(tmp_path, sizeof(tmp_path), "%s.tmp.%d", final_path, (int)getpid());
    FILE *f = fopen(tmp_path, "w");
    if (!f) return;
    for (int i = 0; i < count; i++) {
        fprintf(f, "%" PRId64 " %s\n", entries[i].ts_ms, entries[i].bus_name);
    }
    fclose(f);
    rename(tmp_path, final_path);
}

static void extract_domain_from_url(const char *url, char *out, size_t out_sz) {
    if (!out || out_sz == 0) return;
    out[0] = '\0';
    if (!url || url[0] == '\0') return;

    const char *scheme = strstr(url, "://");
    if (!scheme) return;
    const char *host = scheme + 3;
    if (strncasecmp(host, "www.", 4) == 0) {
        host += 4;
    } else if (strncasecmp(host, "m.", 2) == 0) {
        host += 2;
    }

    size_t i = 0;
    while (host[i] != '\0' && host[i] != '/' && host[i] != ':' && host[i] != '?' &&
           host[i] != '#' && i + 1 < out_sz) {
        out[i] = (char)tolower((unsigned char)host[i]);
        i++;
    }
    out[i] = '\0';
}

static void classify_browser_source(browser_player_t *pl) {
    char combined[512] = {0};
    snprintf(combined, sizeof(combined), "%s %s %s", pl->bus_name, pl->desktop_entry, pl->identity);

    if (strcasestr(combined, "zen") != NULL) {
        safe_copy(pl->browser_key, sizeof(pl->browser_key), "zen");
        safe_copy(pl->display_source, sizeof(pl->display_source), "Zen");
    } else if (strcasestr(combined, "librewolf") != NULL) {
        safe_copy(pl->browser_key, sizeof(pl->browser_key), "firefox");
        safe_copy(pl->display_source, sizeof(pl->display_source), "LibreWolf");
    } else if (strcasestr(combined, "floorp") != NULL) {
        safe_copy(pl->browser_key, sizeof(pl->browser_key), "firefox");
        safe_copy(pl->display_source, sizeof(pl->display_source), "Floorp");
    } else if (strcasestr(combined, "firefox") != NULL) {
        safe_copy(pl->browser_key, sizeof(pl->browser_key), "firefox");
        safe_copy(pl->display_source, sizeof(pl->display_source), "Firefox");
    } else if (strcasestr(combined, "brave") != NULL) {
        safe_copy(pl->browser_key, sizeof(pl->browser_key), "brave");
        safe_copy(pl->display_source, sizeof(pl->display_source), "Brave");
    } else if (strcasestr(combined, "edge") != NULL) {
        safe_copy(pl->browser_key, sizeof(pl->browser_key), "edge");
        safe_copy(pl->display_source, sizeof(pl->display_source), "Edge");
    } else if (strcasestr(combined, "vivaldi") != NULL) {
        safe_copy(pl->browser_key, sizeof(pl->browser_key), "vivaldi");
        safe_copy(pl->display_source, sizeof(pl->display_source), "Vivaldi");
    } else if (strcasestr(combined, "opera") != NULL) {
        safe_copy(pl->browser_key, sizeof(pl->browser_key), "opera");
        safe_copy(pl->display_source, sizeof(pl->display_source), "Opera");
    } else if (strcasestr(combined, "chrome") != NULL) {
        safe_copy(pl->browser_key, sizeof(pl->browser_key), "chrome");
        safe_copy(pl->display_source, sizeof(pl->display_source), "Chrome");
    } else if (strcasestr(combined, "chromium") != NULL) {
        safe_copy(pl->browser_key, sizeof(pl->browser_key), "chromium");
        safe_copy(pl->display_source, sizeof(pl->display_source), "Chromium");
    } else {
        safe_copy(pl->browser_key, sizeof(pl->browser_key), "browser");
        if (pl->identity[0] != '\0') {
            safe_copy(pl->display_source, sizeof(pl->display_source), pl->identity);
        } else {
            const char *sfx = pl->bus_name + strlen(MPRIS_PREFIX);
            safe_copy(pl->display_source, sizeof(pl->display_source), sfx);
        }
    }
}

static int parse_browser_metadata_dict(sd_bus_message *m, browser_player_t *pl) {
    int r = sd_bus_message_enter_container(m, 'a', "{sv}");
    if (r < 0) return r;

    while ((r = sd_bus_message_enter_container(m, 'e', "sv")) > 0) {
        const char *key = NULL;
        r = sd_bus_message_read_basic(m, 's', &key);
        if (r < 0 || !key) {
            sd_bus_message_skip(m, "v");
            sd_bus_message_exit_container(m);
            continue;
        }

        char type = 0;
        const char *contents = NULL;
        if (sd_bus_message_peek_type(m, &type, &contents) <= 0 || type != 'v' || !contents) {
            sd_bus_message_skip(m, "v");
            sd_bus_message_exit_container(m);
            continue;
        }

        if (strcmp(key, "xesam:title") == 0 && strcmp(contents, "s") == 0) {
            const char *val = NULL;
            if (sd_bus_message_enter_container(m, 'v', "s") >= 0) {
                if (sd_bus_message_read_basic(m, 's', &val) >= 0) {
                    safe_copy(pl->title, sizeof(pl->title), val);
                }
                sd_bus_message_exit_container(m);
            }
        } else if (strcmp(key, "xesam:url") == 0 && strcmp(contents, "s") == 0) {
            const char *val = NULL;
            if (sd_bus_message_enter_container(m, 'v', "s") >= 0) {
                if (sd_bus_message_read_basic(m, 's', &val) >= 0) {
                    safe_copy(pl->url, sizeof(pl->url), val);
                }
                sd_bus_message_exit_container(m);
            }
        } else if (strcmp(key, "mpris:artUrl") == 0 && strcmp(contents, "s") == 0) {
            const char *val = NULL;
            if (sd_bus_message_enter_container(m, 'v', "s") >= 0) {
                if (sd_bus_message_read_basic(m, 's', &val) >= 0) {
                    safe_copy(pl->art_url, sizeof(pl->art_url), val);
                }
                sd_bus_message_exit_container(m);
            }
        } else if (strcmp(key, "mpris:length") == 0 &&
                   (strcmp(contents, "t") == 0 || strcmp(contents, "x") == 0)) {
            if (sd_bus_message_enter_container(m, 'v', contents) >= 0) {
                if (contents[0] == 't') {
                    uint64_t len_us = 0;
                    if (sd_bus_message_read_basic(m, 't', &len_us) >= 0) {
                        pl->length_ms = (int64_t)(len_us / 1000ULL);
                    }
                } else {
                    int64_t len_us = 0;
                    if (sd_bus_message_read_basic(m, 'x', &len_us) >= 0 && len_us > 0) {
                        pl->length_ms = len_us / 1000LL;
                    }
                }
                sd_bus_message_exit_container(m);
            }
        } else if (strcmp(key, "xesam:artist") == 0 && strcmp(contents, "as") == 0) {
            if (sd_bus_message_enter_container(m, 'v', "as") >= 0) {
                if (sd_bus_message_enter_container(m, 'a', "s") >= 0) {
                    const char *art = NULL;
                    while (sd_bus_message_read_basic(m, 's', &art) > 0) {
                        append_artist(pl->artist, sizeof(pl->artist), art);
                    }
                    sd_bus_message_exit_container(m);
                }
                sd_bus_message_exit_container(m);
            }
        } else if (strcmp(key, "xesam:artist") == 0 && strcmp(contents, "s") == 0) {
            const char *art = NULL;
            if (sd_bus_message_enter_container(m, 'v', "s") >= 0) {
                if (sd_bus_message_read_basic(m, 's', &art) >= 0) {
                    append_artist(pl->artist, sizeof(pl->artist), art);
                }
                sd_bus_message_exit_container(m);
            }
        } else {
            sd_bus_message_skip(m, "v");
        }

        sd_bus_message_exit_container(m);
    }

    sd_bus_message_exit_container(m);
    return 0;
}

static bool query_browser_player(sd_bus *bus, const char *bus_name, browser_player_t *pl) {
    memset(pl, 0, sizeof(*pl));
    safe_copy(pl->bus_name, sizeof(pl->bus_name), bus_name);
    safe_copy(pl->playback_status, sizeof(pl->playback_status), "Stopped");

    sd_bus_error err = SD_BUS_ERROR_NULL;
    sd_bus_message *reply = NULL;

    // 1. Consulta Identity e DesktopEntry em org.mpris.MediaPlayer2
    if (sd_bus_call_method(bus, bus_name, MPRIS_OBJ_PATH, DBUS_PROPS_IFACE,
                           "GetAll", &err, &reply, "s", MPRIS_ROOT_IFACE) >= 0 && reply) {
        if (sd_bus_message_enter_container(reply, 'a', "{sv}") >= 0) {
            while (sd_bus_message_enter_container(reply, 'e', "sv") > 0) {
                const char *prop = NULL;
                if (sd_bus_message_read_basic(reply, 's', &prop) < 0 || !prop) {
                    sd_bus_message_skip(reply, "v");
                    sd_bus_message_exit_container(reply);
                    continue;
                }
                char type = 0;
                const char *contents = NULL;
                if (sd_bus_message_peek_type(reply, &type, &contents) <= 0 || type != 'v' || !contents) {
                    sd_bus_message_skip(reply, "v");
                    sd_bus_message_exit_container(reply);
                    continue;
                }
                if (strcmp(prop, "Identity") == 0 && strcmp(contents, "s") == 0) {
                    const char *s = NULL;
                    if (sd_bus_message_enter_container(reply, 'v', "s") >= 0) {
                        if (sd_bus_message_read_basic(reply, 's', &s) >= 0) {
                            safe_copy(pl->identity, sizeof(pl->identity), s);
                        }
                        sd_bus_message_exit_container(reply);
                    }
                } else if (strcmp(prop, "DesktopEntry") == 0 && strcmp(contents, "s") == 0) {
                    const char *s = NULL;
                    if (sd_bus_message_enter_container(reply, 'v', "s") >= 0) {
                        if (sd_bus_message_read_basic(reply, 's', &s) >= 0) {
                            safe_copy(pl->desktop_entry, sizeof(pl->desktop_entry), s);
                        }
                        sd_bus_message_exit_container(reply);
                    }
                } else {
                    sd_bus_message_skip(reply, "v");
                }
                sd_bus_message_exit_container(reply);
            }
            sd_bus_message_exit_container(reply);
        }
    }
    sd_bus_error_free(&err);
    sd_bus_message_unref(reply);
    reply = NULL;

    // 2. Consulta estado e metadados em org.mpris.MediaPlayer2.Player
    if (sd_bus_call_method(bus, bus_name, MPRIS_OBJ_PATH, DBUS_PROPS_IFACE,
                           "GetAll", &err, &reply, "s", MPRIS_PLAYER_IFACE) < 0 || !reply) {
        sd_bus_error_free(&err);
        sd_bus_message_unref(reply);
        return false;
    }

    if (sd_bus_message_enter_container(reply, 'a', "{sv}") >= 0) {
        while (sd_bus_message_enter_container(reply, 'e', "sv") > 0) {
            const char *prop = NULL;
            if (sd_bus_message_read_basic(reply, 's', &prop) < 0 || !prop) {
                sd_bus_message_skip(reply, "v");
                sd_bus_message_exit_container(reply);
                continue;
            }
            char type = 0;
            const char *contents = NULL;
            if (sd_bus_message_peek_type(reply, &type, &contents) <= 0 || type != 'v' || !contents) {
                sd_bus_message_skip(reply, "v");
                sd_bus_message_exit_container(reply);
                continue;
            }

            if (strcmp(prop, "PlaybackStatus") == 0 && strcmp(contents, "s") == 0) {
                const char *s = NULL;
                if (sd_bus_message_enter_container(reply, 'v', "s") >= 0) {
                    if (sd_bus_message_read_basic(reply, 's', &s) >= 0) {
                        safe_copy(pl->playback_status, sizeof(pl->playback_status), s);
                    }
                    sd_bus_message_exit_container(reply);
                }
            } else if (strcmp(prop, "Position") == 0 && strcmp(contents, "x") == 0) {
                int64_t pos_us = 0;
                if (sd_bus_message_enter_container(reply, 'v', "x") >= 0) {
                    if (sd_bus_message_read_basic(reply, 'x', &pos_us) >= 0 && pos_us > 0) {
                        pl->position_ms = pos_us / 1000LL;
                    }
                    sd_bus_message_exit_container(reply);
                }
            } else if (strcmp(prop, "CanGoNext") == 0 && strcmp(contents, "b") == 0) {
                int b = 0;
                if (sd_bus_message_enter_container(reply, 'v', "b") >= 0) {
                    if (sd_bus_message_read_basic(reply, 'b', &b) >= 0) pl->can_next = (b != 0);
                    sd_bus_message_exit_container(reply);
                }
            } else if (strcmp(prop, "CanGoPrevious") == 0 && strcmp(contents, "b") == 0) {
                int b = 0;
                if (sd_bus_message_enter_container(reply, 'v', "b") >= 0) {
                    if (sd_bus_message_read_basic(reply, 'b', &b) >= 0) pl->can_prev = (b != 0);
                    sd_bus_message_exit_container(reply);
                }
            } else if (strcmp(prop, "CanPlay") == 0 && strcmp(contents, "b") == 0) {
                int b = 0;
                if (sd_bus_message_enter_container(reply, 'v', "b") >= 0) {
                    if (sd_bus_message_read_basic(reply, 'b', &b) >= 0) pl->can_play = (b != 0);
                    sd_bus_message_exit_container(reply);
                }
            } else if (strcmp(prop, "CanPause") == 0 && strcmp(contents, "b") == 0) {
                int b = 0;
                if (sd_bus_message_enter_container(reply, 'v', "b") >= 0) {
                    if (sd_bus_message_read_basic(reply, 'b', &b) >= 0) pl->can_pause = (b != 0);
                    sd_bus_message_exit_container(reply);
                }
            } else if (strcmp(prop, "Metadata") == 0 && strcmp(contents, "a{sv}") == 0) {
                if (sd_bus_message_enter_container(reply, 'v', "a{sv}") >= 0) {
                    parse_browser_metadata_dict(reply, pl);
                    sd_bus_message_exit_container(reply);
                }
            } else {
                sd_bus_message_skip(reply, "v");
            }
            sd_bus_message_exit_container(reply);
        }
        sd_bus_message_exit_container(reply);
    }

    sd_bus_error_free(&err);
    sd_bus_message_unref(reply);

    // Ignora stubs vazios sem mídia carregada (ex.: instância ociosa do Chrome em Stopped)
    bool has_meta = (pl->title[0] != '\0' || pl->artist[0] != '\0' ||
                     pl->url[0] != '\0' || pl->art_url[0] != '\0');
    if (strcmp(pl->playback_status, "Stopped") == 0 && !has_meta) {
        return false;
    }

    extract_domain_from_url(pl->url, pl->domain, sizeof(pl->domain));
    classify_browser_source(pl);
    if (pl->title[0] == '\0' && pl->domain[0] != '\0') {
        safe_copy(pl->title, sizeof(pl->title), pl->domain);
    }
    return true;
}

static int compare_browser_players(const void *a, const void *b) {
    const browser_player_t *pa = (const browser_player_t *)a;
    const browser_player_t *pb = (const browser_player_t *)b;

    int pa_playing = (strcmp(pa->playback_status, "Playing") == 0) ? 1 : 0;
    int pb_playing = (strcmp(pb->playback_status, "Playing") == 0) ? 1 : 0;
    if (pa_playing != pb_playing) return pb_playing - pa_playing;

    if (pa->recent_ts != pb->recent_ts) {
        return (pb->recent_ts > pa->recent_ts) ? 1 : -1;
    }

    int pa_paused = (strcmp(pa->playback_status, "Paused") == 0) ? 1 : 0;
    int pb_paused = (strcmp(pb->playback_status, "Paused") == 0) ? 1 : 0;
    if (pa_paused != pb_paused) return pb_paused - pa_paused;

    return strcmp(pa->bus_name, pb->bus_name);
}

static int list_browser_players(sd_bus *bus, browser_player_t *out, int max_out) {
    if (!bus || !out || max_out <= 0) return 0;

    recent_entry_t recents[MAX_RECENT_ENTRIES];
    memset(recents, 0, sizeof(recents));
    int recent_count = load_recent_entries(recents, MAX_RECENT_ENTRIES);

    sd_bus_error err = SD_BUS_ERROR_NULL;
    sd_bus_message *reply = NULL;
    int r = sd_bus_call_method(bus, DBUS_SERVICE, DBUS_OBJ_PATH, DBUS_IFACE,
                               "ListNames", &err, &reply, "");
    if (r < 0 || !reply) {
        sd_bus_error_free(&err);
        sd_bus_message_unref(reply);
        return 0;
    }

    char bus_names[MAX_BROWSER_PLAYERS][256];
    int name_count = 0;

    if (sd_bus_message_enter_container(reply, 'a', "s") >= 0) {
        const char *name = NULL;
        while (name_count < MAX_BROWSER_PLAYERS && sd_bus_message_read_basic(reply, 's', &name) > 0) {
            if (is_non_spotify_mpris(name)) {
                safe_copy(bus_names[name_count], sizeof(bus_names[name_count]), name);
                name_count++;
            }
        }
        sd_bus_message_exit_container(reply);
    }
    sd_bus_error_free(&err);
    sd_bus_message_unref(reply);

    int count = 0;
    for (int i = 0; i < name_count && count < max_out; i++) {
        browser_player_t pl;
        if (query_browser_player(bus, bus_names[i], &pl)) {
            pl.recent_ts = find_recent_ts(recents, recent_count, pl.bus_name);
            out[count++] = pl;
        }
    }

    if (count > 1) {
        qsort(out, (size_t)count, sizeof(browser_player_t), compare_browser_players);
    }
    return count;
}

static void print_browser_list_json(const browser_player_t *players, int count) {
    fputs("{\"players\":[", stdout);
    for (int i = 0; i < count; i++) {
        const browser_player_t *pl = &players[i];
        if (i > 0) putchar(',');
        fputs("{\"busName\":", stdout);
        print_json_string(pl->bus_name);
        fputs(",\"identity\":", stdout);
        print_json_string(pl->identity);
        fputs(",\"browserKey\":", stdout);
        print_json_string(pl->browser_key);
        fputs(",\"displaySource\":", stdout);
        print_json_string(pl->display_source);
        fputs(",\"status\":", stdout);
        print_json_string(pl->playback_status);
        fputs(",\"title\":", stdout);
        print_json_string(pl->title);
        fputs(",\"artist\":", stdout);
        print_json_string(pl->artist);
        fputs(",\"domain\":", stdout);
        print_json_string(pl->domain);
        fputs(",\"url\":", stdout);
        print_json_string(pl->url);
        fputs(",\"artUrl\":", stdout);
        print_json_string(pl->art_url);
        printf(",\"lengthMs\":%" PRId64 ",\"positionMs\":%" PRId64
               ",\"canPlay\":%s,\"canPause\":%s,\"canNext\":%s,\"canPrevious\":%s}",
               pl->length_ms,
               pl->position_ms,
               pl->can_play ? "true" : "false",
               pl->can_pause ? "true" : "false",
               pl->can_next ? "true" : "false",
               pl->can_prev ? "true" : "false");
    }
    fputs("],\"recentBus\":", stdout);
    print_json_string(count > 0 ? players[0].bus_name : "");
    fputs("}\n", stdout);
    fflush(stdout);
}

static int browser_call_action(sd_bus *bus, const char *target_bus, const char *method) {
    browser_player_t players[MAX_BROWSER_PLAYERS];
    int count = list_browser_players(bus, players, MAX_BROWSER_PLAYERS);
    if (count <= 0) return 1;

    const browser_player_t *chosen = NULL;
    if (target_bus && target_bus[0] != '\0') {
        if (!is_non_spotify_mpris(target_bus)) return 1;
        for (int i = 0; i < count; i++) {
            if (strcmp(players[i].bus_name, target_bus) == 0) {
                chosen = &players[i];
                break;
            }
        }
        if (!chosen) return 1;
    } else {
        chosen = &players[0];
    }

    sd_bus_error err = SD_BUS_ERROR_NULL;
    sd_bus_message *reply = NULL;
    int r = sd_bus_call_method(bus, chosen->bus_name, MPRIS_OBJ_PATH,
                               MPRIS_PLAYER_IFACE, method, &err, &reply, "");
    sd_bus_error_free(&err);
    sd_bus_message_unref(reply);

    if (r < 0 && strcmp(method, "PlayPause") == 0) {
        const char *fallback = (strcmp(chosen->playback_status, "Playing") == 0) ? "Pause" : "Play";
        err = SD_BUS_ERROR_NULL;
        reply = NULL;
        r = sd_bus_call_method(bus, chosen->bus_name, MPRIS_OBJ_PATH,
                               MPRIS_PLAYER_IFACE, fallback, &err, &reply, "");
        sd_bus_error_free(&err);
        sd_bus_message_unref(reply);
    }

    if (r >= 0) {
        touch_recent_bus(chosen->bus_name);
        return 0;
    }
    return 1;
}

static int run_browser_watch(sd_bus *bus) {
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_signal;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = 0;
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    sd_bus_slot *s_props = NULL;
    sd_bus_slot *s_owner = NULL;

    sd_bus_add_match(bus, &s_props,
                     "type='signal',path='" MPRIS_OBJ_PATH "',"
                     "interface='" DBUS_PROPS_IFACE "',member='PropertiesChanged'",
                     on_dbus_event, NULL);
    sd_bus_add_match(bus, &s_owner,
                     "type='signal',sender='" DBUS_SERVICE "',path='" DBUS_OBJ_PATH "',"
                     "interface='" DBUS_IFACE "',member='NameOwnerChanged',"
                     "arg0namespace='org.mpris.MediaPlayer2'",
                     on_dbus_event, NULL);

    char prev_playing_buses[MAX_BROWSER_PLAYERS][256];
    int prev_playing_count = 0;

    while (!g_stop) {
        if (g_dirty) {
            g_dirty = 0;
            browser_player_t players[MAX_BROWSER_PLAYERS];
            int count = list_browser_players(bus, players, MAX_BROWSER_PLAYERS);

            // Se algum player entrou em Playing agora, atualiza sua recência
            char cur_playing[MAX_BROWSER_PLAYERS][256];
            int cur_playing_count = 0;
            bool touched = false;
            for (int i = 0; i < count; i++) {
                if (strcmp(players[i].playback_status, "Playing") == 0) {
                    safe_copy(cur_playing[cur_playing_count], sizeof(cur_playing[cur_playing_count]), players[i].bus_name);
                    cur_playing_count++;

                    bool was_playing = false;
                    for (int j = 0; j < prev_playing_count; j++) {
                        if (strcmp(prev_playing_buses[j], players[i].bus_name) == 0) {
                            was_playing = true;
                            break;
                        }
                    }
                    if (!was_playing) {
                        touch_recent_bus(players[i].bus_name);
                        touched = true;
                    }
                }
            }
            prev_playing_count = cur_playing_count;
            for (int i = 0; i < cur_playing_count; i++) {
                safe_copy(prev_playing_buses[i], sizeof(prev_playing_buses[i]), cur_playing[i]);
            }
            if (touched) {
                count = list_browser_players(bus, players, MAX_BROWSER_PLAYERS);
            }

            print_browser_list_json(players, count);
            if (ferror(stdout)) break;
        }

        int r = 0;
        while (!g_stop && (r = sd_bus_process(bus, NULL)) > 0) {
        }
        if (r < 0 || g_stop) break;
        if (g_dirty) continue;

        int bfd = sd_bus_get_fd(bus);
        int bev = sd_bus_get_events(bus);
        if (bfd < 0) break;

        struct pollfd pfd[2];
        pfd[0].fd = bfd;
        pfd[0].events = (short)bev;
        pfd[0].revents = 0;
        pfd[1].fd = STDIN_FILENO;
        pfd[1].events = POLLERR | POLLHUP;
        pfd[1].revents = 0;

        int pr = poll(pfd, 2, -1);
        if (pr < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (pfd[1].revents & (POLLERR | POLLHUP | POLLNVAL)) {
            break;
        }
    }

    sd_bus_slot_unref(s_props);
    sd_bus_slot_unref(s_owner);
    return 0;
}

int main(int argc, char *argv[]) {
    setlocale(LC_ALL, "C.UTF-8");

    const char *action = (argc >= 2) ? argv[1] : "status";

    if (strcmp(action, "open-app") == 0) {
        char cmd[832];
        snprintf(cmd, sizeof(cmd), "%s show >/dev/null 2>&1", qs_tool_cpath("qs-tray"));
        return system(cmd) == 0 ? 0 : 1;
    }

    sd_bus *bus = NULL;
    if (sd_bus_open_user(&bus) < 0 || !bus) {
        spotify_state_t empty;
        state_init_empty(&empty);
        print_state_json(&empty);
        return 1;
    }

    int rc = 0;
    if (strcmp(action, "status") == 0) {
        spotify_state_t st;
        query_spotify_state(bus, &st);
        print_state_json(&st);
    } else if (strcmp(action, "watch") == 0) {
        rc = run_watch(bus, 0);
    } else if (strcmp(action, "watch-events") == 0) {
        rc = run_watch(bus, 1);
    } else if (strcmp(action, "play-pause") == 0) {
        rc = spotify_call_simple(bus, "PlayPause");
    } else if (strcmp(action, "play") == 0) {
        rc = spotify_call_simple(bus, "Play");
    } else if (strcmp(action, "pause") == 0) {
        rc = spotify_call_simple(bus, "Pause");
    } else if (strcmp(action, "next") == 0) {
        rc = spotify_call_simple(bus, "Next");
    } else if (strcmp(action, "prev") == 0 || strcmp(action, "previous") == 0) {
        rc = spotify_call_simple(bus, "Previous");
    } else if (strcmp(action, "seek") == 0 && argc >= 3) {
        rc = spotify_seek_ms(bus, strtoll(argv[2], NULL, 10));
    } else if (strcmp(action, "set-pos") == 0 && argc >= 3) {
        rc = spotify_set_position_ms(bus, strtoll(argv[2], NULL, 10));
    } else if (strcmp(action, "toggle-shuffle") == 0) {
        rc = spotify_toggle_shuffle(bus);
    } else if (strcmp(action, "cycle-loop") == 0) {
        rc = spotify_cycle_loop(bus);
    } else if (strcmp(action, "lyrics") == 0) {
        const char *art = (argc >= 4) ? argv[2] : NULL;
        const char *tit = (argc >= 4) ? argv[3] : NULL;
        rc = print_lyrics_json(bus, art, tit);
    } else if (strcmp(action, "browser-list") == 0) {
        browser_player_t players[MAX_BROWSER_PLAYERS];
        int count = list_browser_players(bus, players, MAX_BROWSER_PLAYERS);
        print_browser_list_json(players, count);
    } else if (strcmp(action, "browser-watch") == 0) {
        rc = run_browser_watch(bus);
    } else if (strcmp(action, "browser-play-pause") == 0) {
        const char *target = (argc >= 3) ? argv[2] : NULL;
        rc = browser_call_action(bus, target, "PlayPause");
    } else if (strcmp(action, "browser-next") == 0) {
        const char *target = (argc >= 3) ? argv[2] : NULL;
        rc = browser_call_action(bus, target, "Next");
    } else if (strcmp(action, "browser-prev") == 0 || strcmp(action, "browser-previous") == 0) {
        const char *target = (argc >= 3) ? argv[2] : NULL;
        rc = browser_call_action(bus, target, "Previous");
    } else {
        fprintf(stderr,
                "Uso: qs-media [status|watch|lyrics [artist] [title]|play-pause|play|pause|next|prev|seek <ms>|set-pos <ms>|toggle-shuffle|cycle-loop|open-app|browser-list|browser-watch|browser-play-pause [bus]|browser-next [bus]|browser-prev [bus]]\n");
        rc = 1;
    }

    sd_bus_unref(bus);
    return rc;
}
